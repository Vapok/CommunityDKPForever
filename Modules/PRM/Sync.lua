--[[
	PRM in-raid sync (AD-38 §10), exported as PRM.SyncEngine (CommDKP.Sync is the AceComm object).
	Officers announce what they hold (HEAD), a member who is behind asks (NEED) unless someone else just asked for
	at least as much, and one officer answers with paged BATCHes that the whole group overhears. Officers also write
	CHECKPOINTs, which every client compares with its own fold.
	CDKP-065 (AD-70): officers serve a member's whispered PULL and the join push over PRM.Frames, and the group
	keeps a two-way heartbeat (HEAD from officers, HB from members).
	Adds its kinds to PRM.Shell.HANDLERS at load time. Loads before comm.lua: CommDKP's messaging functions are
	only referenced at call time. All state here is session only, apart from team.cpOk.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.SyncEngine = PRM.SyncEngine or {}
local Engine = PRM.SyncEngine

local floor, ceil, sqrt, max, min = math.floor, math.ceil, math.sqrt, math.max, math.min
local format, sort = string.format, table.sort

local HEAD_DEBOUNCE = 5
local HEAD_INTERVAL = 30           -- per team; the HEAD that follows a local change honours only the debounce
local NEED_SPREAD = 3              -- delay = 3 * sqrt(u): within 0-3 s, skewed late so few raiders fire together
local NEED_RETRIES = 2
local PAGE_WAIT = 10               -- no page this long after a NEED: ask again
local REFILL_BYTES = 254           -- one addon message per second per prefix
local SIZE_SLACK = 8               -- pacing headroom
local WINDOW = 4                   -- NEEDs collected before an officer answers
local NEED_COOLDOWN = 30           -- a served requester must show something new to be answered again sooner
local PEER_SECONDS = 60
local BUSY_RETRY = 0.5             -- tables are being rebuilt: look again shortly
local CP_INTERVAL = 600
local MAX_AUTHORS = 200
local MAX_NEEDS = 80
local MAX_NAME = 64
local PUSH_COOLDOWN = 60           -- per target
local MAX_PUSH_QUEUE = 5
local PUSH_HOLD = 5                -- a push waits out a messaging lockdown, looking again this often
local MAX_INT = 4503599627370496   -- 2^52
local RH_LENGTH = 8                -- enough of the roles tip hash to tell two branches apart, and keeps HEAD short
local PULL_REPEAT = 30             -- the same PULL again within this gets the same reply
local BASE_UNITS_WAIT = 0.5        -- a framed transfer looks again while the base is still being encoded
local HB_TICK = 15
local HB_INTERVAL = 240
local HB_JITTER = 30
local CATCHUP_MIN, CATCHUP_MAX = 2, 6
local KEY_WAIT, KEY_TRIES = 3, 30  -- login: the character key may not be readable yet
local BUCKET = "0"

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function IsTable(v)
	return not IsSecret(v) and type(v) == "table"
end

local function IsInt(v)
	return not IsSecret(v) and type(v) == "number" and v == floor(v) and v >= 0 and v <= MAX_INT
end

local function IsHex(v, length)
	return not IsSecret(v) and type(v) == "string" and #v == length and v:match("^%x+$") ~= nil
end

------------------------------------------------
-- Session state and timers
------------------------------------------------
-- [teamId] = { head, lastHead, peers, need, window, served, transfer, pushQueue, pushed, lastCheckpoint,
--              pulls, pulled, lastSent, hbSince, hbJitter, catchUp }
Engine._teams = Engine._teams or {}

local function State(teamId)
	local st = Engine._teams[teamId]
	if not st then
		st = { peers = {} }
		Engine._teams[teamId] = st
	end
	return st
end

local function Cancel(slot)
	if slot and slot.timer then
		slot.timer:Cancel()
		slot.timer = nil
	end
end

local function Arm(slot, delay, fn)
	Cancel(slot)
	slot.timer = C_Timer.NewTimer(delay, function()
		slot.timer = nil
		if not PRM.Store.readOnly then fn() end
	end)
end

local function Me()
	return PRM.Store.CanonicalName(CommDKP:GetPlayerName())
end

local function ActiveTeamId()
	local ctx = PRM:GetActiveContext()
	if ctx and PRM:IsPRMContext(ctx) then return ctx.teamId end
	return nil
end

-- Am I a current officer and active member of an active team?
local function IAmOfficer(teamId)
	if PRM.Store.readOnly then return false end
	local ctx = PRM:TeamContext(teamId)
	return ctx ~= nil and PRM:ResolveTeam(teamId) ~= nil and CommDKP:CanManage("any.officer", nil, ctx) == true
end

------------------------------------------------
-- Version vectors and roles branches
------------------------------------------------
local function ReadVV(vv)
	local out, count = {}, 0
	if not IsTable(vv) then return out end
	for a, e in pairs(vv) do
		if count >= MAX_AUTHORS then break end
		if not IsSecret(a) and type(a) == "string" and #a <= MAX_NAME and IsTable(e) and IsInt(e.s) then
			out[a] = { s = e.s, h = IsHex(e.h, 16) and e.h or nil }
			count = count + 1
		end
	end
	return out
end

local function Seq(vv, a)
	return vv[a] and vv[a].s or 0
end

-- Does vv x hold something y does not?
local function Ahead(x, y)
	for a, e in pairs(x) do
		if e.s > Seq(y, a) then return true end
	end
	return false
end

-- The short hash of my roles chain at version rv; nil for genesis (it cannot fork) or a version I do not have.
local function RolesHash(team, rv)
	local rop = rv >= 2 and rv <= team.roles.rv and team.roles.chain and team.roles.chain[rv]
	return rop and type(rop.h) == "string" and rop.h:sub(1, RH_LENGTH) or nil
end

-- Is the sender's roles tip (rv, rh) on a different branch from mine? Only decidable if I reach rv.
local function Forked(team, rv, rh)
	local mine = rh and RolesHash(team, rv)
	return mine ~= nil and mine ~= rh
end

-- A received HEAD or NEED: { vv, rv, rh, rf }
local function ReadSummary(env)
	local d = env.d
	return { vv = ReadVV(d.vv), rv = env.rv, rh = IsHex(d.rh, RH_LENGTH) and d.rh or nil,
		rf = not IsSecret(d.rf) and d.rf == true }
end

------------------------------------------------
-- AD-38 §10.2: HEAD (officers only)
------------------------------------------------
local SendHead

-- urgent: it follows a local change, so the 30 s interval does not hold it back.
function Engine:ScheduleHead(teamId, urgent)
	if not (IsInGroup() and IAmOfficer(teamId)) then return end
	local st = State(teamId)
	local head = st.head or {}
	st.head = head
	head.urgent = head.urgent or urgent == true
	local delay = HEAD_DEBOUNCE
	if not head.urgent and st.lastHead then delay = max(delay, st.lastHead + HEAD_INTERVAL - GetTime()) end
	Arm(head, delay, function() SendHead(teamId) end)
end

SendHead = function(teamId)
	local st = State(teamId)
	if not (IsInGroup() and IAmOfficer(teamId)) or CommDKP:IsMessagingRestricted() then
		st.head = nil
		return
	end
	if PRM.Ops:IsPending(teamId) then                       -- the version vector is about to change
		Arm(st.head, BUSY_RETRY, function() SendHead(teamId) end)
		return
	end
	st.head = nil
	local team = PRM:ResolveTeam(teamId)
	local H = PRM.Hash
	local vv = PRM.Ops:GetVV(teamId)
	local d = { vv = vv, hd = H.H32_SHA(H.CanonicalEncode(vv)), cp = PRM.Ops:NewestCheckpoint(team),   -- named field: drops the 2nd return (group)
		rh = RolesHash(team, team.roles.rv) }
	if PRM.Wire:Send(teamId, "HEAD", d) then st.lastHead = GetTime() end
end

-- Does peer's HEAD show at least everything I hold, on my roles branch?
local function Covers(team, peer, mine)
	if Ahead(mine, peer.vv) or peer.rv < team.roles.rv then return false end
	return peer.rv > team.roles.rv or not Forked(team, peer.rv, peer.rh)
end

------------------------------------------------
-- AD-38 §10.2: NEED
------------------------------------------------
-- What the officers' HEADs showed that I still lack: ops, roles versions, or their branch of the roles chain.
local function Lacking(teamId, team, target)
	if Ahead(target.vv, PRM.Ops:GetVV(teamId)) then return true end
	return target.rv > team.roles.rv or Forked(team, target.rv, target.rh)
end

local function DropNeed(st)
	Cancel(st.need)
	st.need = nil
end

local FireNeed

local function ArmNeed(teamId, need)
	need.waiting = false
	local u = math.random()
	Arm(need, NEED_SPREAD * sqrt(u), function() FireNeed(teamId) end)
end

-- A NEED is out (mine or one covering mine): ask again if no page arrives.
local function AwaitPages(teamId, need, seconds)
	need.waiting = true
	Arm(need, seconds, function()
		local st = State(teamId)
		local team = PRM:ResolveTeam(teamId)
		if team and need.tries < NEED_RETRIES and IsInGroup() and Lacking(teamId, team, need.target) then
			need.tries = need.tries + 1
			ArmNeed(teamId, need)
		else
			st.need = nil                                    -- the next HEAD starts over
		end
	end)
end

FireNeed = function(teamId)
	local st = State(teamId)
	local need = st.need
	local team = PRM:ResolveTeam(teamId)
	if not (need and team) then return end
	if PRM.Ops:IsPending(teamId) then
		Arm(need, BUSY_RETRY, function() FireNeed(teamId) end)
		return
	end
	if not (IsInGroup() and Lacking(teamId, team, need.target)) or CommDKP:IsMessagingRestricted() then
		st.need = nil
		return
	end
	local d = { vv = PRM.Ops:GetVV(teamId), rh = RolesHash(team, team.roles.rv) }
	if Forked(team, need.target.rv, need.target.rh) then d.rf = true end       -- send me the whole roles chain
	if not PRM.Wire:Send(teamId, "NEED", d) then
		st.need = nil
		return
	end
	st.lastSent = GetTime()
	PRM.Trust:Runtime(teamId).lastNeed = GetServerTime()
	AwaitPages(teamId, need, PAGE_WAIT)
end

-- Folds an officer's HEAD into what I am after.
local function Want(teamId, team, head)
	local st = State(teamId)
	local need = st.need
	local target = need and need.target or { vv = {}, rv = 1 }
	for a, e in pairs(head.vv) do
		if e.s > Seq(target.vv, a) then target.vv[a] = { s = e.s } end
	end
	if head.rv >= target.rv or Forked(team, head.rv, head.rh) then target.rv, target.rh = head.rv, head.rh end
	if need then return end                                  -- already scheduled or waiting
	need = { target = target, tries = 0 }
	st.need = need
	ArmNeed(teamId, need)
end

-- Will the answer to this overheard NEED carry everything mine would ask for?
local function Subsumes(teamId, team, other, need)
	local mine = PRM.Ops:GetVV(teamId)
	if Ahead(other.vv, mine) or other.rv > team.roles.rv then return false end
	local rolesWanted = need.target.rv > team.roles.rv or Forked(team, need.target.rv, need.target.rh)
	if not rolesWanted then return true end
	return other.rv < team.roles.rv or other.rh == RolesHash(team, team.roles.rv)
end

------------------------------------------------
-- AD-38 §10.2: BATCH build, paging and pacing
------------------------------------------------
local function Slice(list, first, n)
	local out = {}
	for i = 1, n do out[i] = list[first + i - 1] end
	return out
end

local PAGE_FILL, GROW_FILL, GROW_BELOW = 0.92, 0.98, 0.85
local WHOLE_SLACK = 1.35         -- a remainder up to this much over the estimate is probed whole first: Deflate is sublinear, so a small backlog usually still fits one page
local ENV_RAW, KEY_RAW = 96, 6       -- raw bytes for the envelope + data fields, and per list slot (^N<i>) -- estimates
local RHO0 = 0.10                    -- first-ever guess of (sent bytes / raw bytes) for a kind
local rho = {}                       -- [kind] = learned ratio, session only (survives across transfers)

-- Largest n >= 1 (<= remaining) with ENV_RAW + sum(len_i + KEY_RAW) <= budget, and that raw sum. Measures each item once.
local function Count(t, kind, list, first, budget)
	local lens = t.len[kind]
	local remaining = #list - first + 1
	local n, raw = 0, ENV_RAW
	while n < remaining do
		local i = first + n
		local l = lens[i]
		if not l then l = PRM.Wire:RawLen(list[i]) or PRM.Wire.MAX_PAGE * 4; lens[i] = l end
		if n >= 1 and raw + l + KEY_RAW > budget then break end
		raw, n = raw + l + KEY_RAW, n + 1
	end
	return n, raw
end

-- ENV_RAW + sum(len_i + KEY_RAW) for items first .. first + n - 1; all already measured (no RawLen call).
local function Prefix(t, kind, first, n)
	local lens, raw = t.len[kind], ENV_RAW
	for i = first, first + n - 1 do raw = raw + lens[i] + KEY_RAW end
	return raw
end

local function Learn(kind, text, raw)
	rho[kind] = max(0.05, min(2.0, #text / raw))
end

-- n, text  (text may exceed MAX_PAGE only when n == 1: a single oversized item)   or   nil, reason
local function FitPage(teamId, t, kind, list, first, data)
	local MAX = PRM.Wire.MAX_PAGE
	local remaining = #list - first + 1
	local budget = PAGE_FILL * MAX / (rho[kind] or RHO0)
	local n, raw = Count(t, kind, list, first, budget * WHOLE_SLACK)
	if n < remaining then n, raw = Count(t, kind, list, first, budget) end   -- measured lengths are cached
	local text, why = PRM.Wire:EncodePage(teamId, kind, data(n))          -- probe 1
	if not text then return nil, why end
	Learn(kind, text, raw)
	if #text <= MAX then
		if #text < GROW_BELOW * MAX and n < remaining then                -- under-filled: one grow probe
			local n2, raw2 = Count(t, kind, list, first, GROW_FILL * MAX / rho[kind])
			if n2 > n then
				local text2 = PRM.Wire:EncodePage(teamId, kind, data(n2))  -- probe 2
				if text2 and #text2 <= MAX then Learn(kind, text2, raw2); return n2, text2 end
			end
		end
		return n, text
	end
	-- over-filled: shrink. The first shrink uses the measured ratio; later ones (pathological input) halve.
	local shrinks = 0
	while n > 1 do
		local n2
		if shrinks == 0 then n2 = min(n - 1, (Count(t, kind, list, first, PAGE_FILL * MAX / rho[kind])))
		else n2 = max(1, floor(n / 2)) end
		shrinks = shrinks + 1
		text = PRM.Wire:EncodePage(teamId, kind, data(n2))
		if not text then return nil, "encode" end
		n = n2
		if #text <= MAX then Learn(kind, text, Prefix(t, kind, first, n2)); return n, text end
	end
	return 1, text                                                        -- single oversized item (I-66.3)
end

local SendPage, StartPush

-- Starts the next queued push once no transfer is running.
local function NextPush(teamId)
	local st = State(teamId)
	while not st.transfer and st.pushQueue and st.pushQueue[1] do
		StartPush(teamId, table.remove(st.pushQueue, 1))
	end
end

local function EndTransfer(teamId, completed)
	State(teamId).transfer = nil
	if completed then Engine:ScheduleHead(teamId) end
	NextPush(teamId)
end

-- The transfer's next page: kind, the list it comes from, its first index there, and its data for n items.
-- ROLES -> BASE -> BATCH (AD-65 §8.1); BASE only once t.baseUnits is resolved.
local function PageOf(t)
	local kind, list, first = "ROLES", t.rops, t.nextRop
	if first > #list then
		if t.base and t.baseUnits and t.nextBase <= #t.baseUnits then
			kind, list, first = "BASE", t.baseUnits, t.nextBase
		else
			kind, list, first = "BATCH", t.ops, t.nextOp
		end
	end
	local function Data(n)
		if kind == "ROLES" then return { chain = Slice(list, first, n) } end
		if kind == "BASE" then
			-- more is false only on the last BASE page of a transfer with no BATCH tail
			return { id = t.id, pg = t.pg, more = first + n - 1 < #list or #t.ops > 0,
				cut = t.base.cut, k = t.base.k, u = Slice(list, first, n) }
		end
		return { ops = Slice(list, first, n), more = first + n - 1 < #list, pg = t.pg, id = t.id }
	end
	return kind, list, first, Data
end

local function Taken(t, kind, first, n)
	if kind == "ROLES" then
		t.nextRop = first + n
	elseif kind == "BASE" then
		t.nextBase, t.pg = first + n, t.pg + 1
	else
		t.nextOp, t.pg = first + n, t.pg + 1
	end
end

-- A transfer is the group's (the answer to NEEDs) or, with t.target set, a push to one player by whisper.
SendPage = function(teamId)
	local st = State(teamId)
	local t = st.transfer
	if not t then return end
	if not ((t.target or IsInGroup()) and IAmOfficer(teamId)) then return EndTransfer(teamId) end
	if CommDKP:IsMessagingRestricted() then
		if not t.target then return EndTransfer(teamId) end      -- the HEAD after the lockdown starts over
		Arm(t, PUSH_HOLD, function() SendPage(teamId) end)       -- no HEAD reaches a joiner: keep the place
		return
	end
	local dist = t.target and "WHISPER" or nil
	if t.nextRop > #t.rops and t.base and not t.baseUnits then
		local units = PRM.Compact and PRM.Compact:BaseUnits(PRM:ResolveTeam(teamId))
		if units == false or not PRM.Compact then
			t.base = nil                                     -- nothing to serve: the BATCH tail goes alone
		elseif not units then
			Arm(t, BUSY_RETRY, function() SendPage(teamId) end)   -- the sliced BaseUnits job is still running
			return
		else
			t.baseUnits = units
		end
	end
	local kind, list, first, Data = PageOf(t)
	local n, text = FitPage(teamId, t, kind, list, first, Data)
	if not n then return EndTransfer(teamId) end             -- "encode" / unknown team
	local ok, why = PRM.Wire:SendText(teamId, kind, text, dist, t.target)
	if not ok and why ~= "too_large" then                    -- a single oversized item is skipped, not retried
		return EndTransfer(teamId)
	end
	local size = #text
	Taken(t, kind, first, n)
	if t.nextRop <= #t.rops or (t.base and (not t.baseUnits or t.nextBase <= #t.baseUnits)) or t.nextOp <= #t.ops then
		Arm(t, ceil((size + SIZE_SLACK) / REFILL_BYTES), function() SendPage(teamId) end)
	else
		EndTransfer(teamId, true)
	end
end

-- The roles chain from version fromRv (nil: none). A former Creator delivers no roles pages (AD-41 §1.5).
local function RolePages(team, fromRv)
	local rops = {}
	if not fromRv or PRM.Trust:IsFormerCreator(team, Me()) then return rops end
	for rv = max(fromRv, 2), team.roles.rv do
		if team.roles.chain and team.roles.chain[rv] then rops[#rops + 1] = team.roles.chain[rv] end
	end
	return rops
end

local function NewTransfer(st, rops, ops, target, base)
	st.serial = (st.serial or 0) + 1
	return { len = { ROLES = {}, BASE = {}, BATCH = {} }, rops = rops, ops = ops, nextRop = 1, nextOp = 1, nextBase = 1, pg = 1, target = target, base = base,
		id = format("%06x-%d", math.random(0, 16777215), st.serial) }
end

------------------------------------------------
-- AD-70 §4.3: framed transfer to one capable player
------------------------------------------------
-- PRM.Frames asks for one encoded page at a time and paces them itself. nil ends the stream.
local function NextPage(teamId, t)
	if not IAmOfficer(teamId) then return nil, "abort" end
	while true do
		local kind, list, first, Data = PageOf(t)
		if first > #list then return nil end                     -- BATCH exhausted
		local n, text = FitPage(teamId, t, kind, list, first, Data)
		if not n then return nil, "abort" end                    -- "encode" / unknown team
		Taken(t, kind, first, n)
		if #text <= PRM.Wire.MAX_PAGE and not text:find("\0", 1, true) then return text end
		PRM:Trace("sync: framed %s item skipped (%d)", kind, #text)   -- single oversized item, as SendPage
	end
end

local function OpenStream(teamId, t)
	local stream, why = PRM.Frames:Open(PRM.Wire.PREFIXES.SYNC, t.target,
		function() return NextPage(teamId, t) end,
		{ prio = "BULK", onDone = function(ok)
			if ok and PRM.Joined then PRM.Joined:Note(teamId, t.target, "push") end   -- AD-71: it only takes frames after accepting
			if State(teamId).transfer == t then EndTransfer(teamId, ok) end
		end })
	if stream then
		t.stream = stream
		return
	end
	-- no free send slot: this transfer ends unsent. It may have waited, so no caller is left to go on to the queue.
	PRM:Trace("sync: framed transfer not started (%s)", tostring(why))
	EndTransfer(teamId)
end

-- The producer cannot wait, so the BASE units are resolved before the stream opens.
local function OpenWhenReady(teamId, t)
	if t.base then
		local units = PRM.Compact and PRM.Compact:BaseUnits(PRM:ResolveTeam(teamId))
		if units == false or not PRM.Compact then
			t.base = nil                                         -- nothing to serve: the BATCH tail goes alone
		elseif not units then
			Arm(t, BASE_UNITS_WAIT, function()
				if State(teamId).transfer ~= t then return end
				local team = IAmOfficer(teamId) and PRM:ResolveTeam(teamId)
				if not (team and team.base == t.base) then return EndTransfer(teamId) end
				OpenWhenReady(teamId, t)
			end)
			return
		else
			t.baseUnits = units
		end
	end
	OpenStream(teamId, t)
end

------------------------------------------------
-- AD-41 §2.4: whisper push to a joiner
------------------------------------------------
-- entry = { target, vv, fromRv, framed }. What is sent is read when the push starts, not when it was queued.
StartPush = function(teamId, entry)
	local team = PRM:ResolveTeam(teamId)
	if not (team and IAmOfficer(teamId)) then return end
	local st = State(teamId)
	if not entry.framed then
		local rops, ops = RolePages(team, entry.fromRv), PRM.Ops:Missing(teamId, entry.vv or {})
		local base = type(team.base) == "table" and team.base or nil     -- a joiner holds nothing
		if #rops == 0 and #ops == 0 and not base then return end
		st.transfer = NewTransfer(st, rops, ops, entry.target, base)
		SendPage(teamId)
		return
	end
	-- Taken at once, so that Respond, NextPush and AnswerPull see it while the tables settle.
	local t = NewTransfer(st, {}, {}, entry.target, nil)
	t.framed = true
	st.transfer = t
	PRM.Ops:WhenSettled(teamId, function(drop)
		if st.transfer ~= t then return end
		if drop or not IAmOfficer(teamId) then return EndTransfer(teamId) end
		local settled = PRM:ResolveTeam(teamId)
		local vv = entry.vv or {}
		t.rops = RolePages(settled, entry.fromRv)
		t.ops = PRM.Ops:Missing(teamId, vv)
		t.base = PRM.Ops:NeedsBase(teamId, vv) and type(settled.base) == "table" and settled.base or nil
		if #t.rops == 0 and #t.ops == 0 and not t.base then return EndTransfer(teamId) end
		OpenWhenReady(teamId, t)
	end)
end

local function QueuedFor(st, name)
	for _, entry in ipairs(st.pushQueue or {}) do
		if entry.target == name then return true end
	end
	return false
end

-- Sends the roles chain (ROLES pages from rv 2, unless I am a former Creator) then every op I hold (BASE and BATCH
-- pages) to one player by WHISPER. Framed (PRM.Frames) if the target announced the capability, else the normal
-- pager and pacing (D-70.3). Officers only.
-- ok, why: "sent" | "queued" | "not_officer" | "throttled" | "bad_target"
function Engine:Push(teamId, target)
	if not IAmOfficer(teamId) then return false, "not_officer" end
	if IsSecret(target) or type(target) ~= "string" then return false, "bad_target" end
	local name = PRM.Store.CanonicalName(target)
	if not (name and PRM.Store.IsFullName(name)) or name == Me() then return false, "bad_target" end
	local st = State(teamId)
	local now = GetTime()
	st.pushed = st.pushed or {}
	st.pushQueue = st.pushQueue or {}
	if st.pushed[name] and now - st.pushed[name] < PUSH_COOLDOWN then return false, "throttled" end
	if QueuedFor(st, name) then return false, "throttled" end    -- still waiting for its turn
	local entry = { target = name, vv = {}, fromRv = 2,
		framed = PRM.Frames ~= nil and PRM.Frames:IsCapable(name) }
	if st.transfer then
		if #st.pushQueue >= MAX_PUSH_QUEUE then return false, "throttled" end
		st.pushed[name] = now
		st.pushQueue[#st.pushQueue + 1] = entry
		return true, "queued"
	end
	st.pushed[name] = now
	local held = CommDKP:IsMessagingRestricted()
	StartPush(teamId, entry)                                     -- in a lockdown it waits before the first page
	return true, held and "queued" or "sent"
end

------------------------------------------------
-- AD-38 §10.2: responder election
------------------------------------------------
-- Another officer answers instead of me if their recent HEAD covers mine and either they hold more, or their name
-- sorts first, or they never heard a HEAD from me (so they cannot be deferring to me). When the answer needs roles
-- pages, which a former Creator cannot send, he yields to any other such officer and nobody else defers to him.
local function Yields(teamId, team, mine, asking, rolesWanted)
	local st = State(teamId)
	local me, now = Me(), GetTime()
	local announced = st.lastHead ~= nil and now - st.lastHead <= PEER_SECONDS
	local meFormer = rolesWanted and PRM.Trust:IsFormerCreator(team, me)
	for name, peer in pairs(st.peers) do
		if name ~= me and not asking[name] and now - peer.at <= PEER_SECONDS and PRM.Trust:IsOfficerNow(team, name)
			and Covers(team, peer, mine) then
			local peerFormer = rolesWanted and PRM.Trust:IsFormerCreator(team, name)
			if meFormer and not peerFormer then return true end
			if meFormer or not peerFormer then
				if peer.rv > team.roles.rv or Ahead(peer.vv, mine) or not announced or name < me then return true end
			end
		end
	end
	return false
end

------------------------------------------------
-- AD-38 §15 MF-2: per-requester limit
------------------------------------------------
-- The roles version from which the answer to this NEED must carry the chain; nil if it needs no roles.
local function RolesFrom(team, need)
	if need.rf or Forked(team, need.rv, need.rh) then return 2 end
	if need.rv < team.roles.rv then return need.rv + 1 end
	return nil
end

-- Was from served within the cooldown, and does this NEED show no progress and ask for nothing more?
local function Throttled(st, team, from, need)
	local served = st.served and st.served[from]
	if not served or GetTime() - served.at >= NEED_COOLDOWN then return false end
	if Ahead(need.vv, served.vv) or need.rv > served.rv or (need.rf and not served.rf) then return false end
	local fromRv = RolesFrom(team, need)
	return not fromRv or (served.from ~= nil and fromRv >= served.from)
end

-- Remembers what each requester in a starting transfer asked for. Within the cooldown the marks only grow, so
-- alternating between two requests does not look new each time.
local function MarkServed(st, team, needs)
	local now = GetTime()
	st.served = st.served or {}
	for _, need in ipairs(needs) do
		local served = st.served[need.from]
		if not served or now - served.at >= NEED_COOLDOWN then
			served = { vv = {}, rv = 1, rf = false }
			st.served[need.from] = served
		end
		served.at = now
		for a, e in pairs(need.vv) do
			if e.s > Seq(served.vv, a) then served.vv[a] = { s = e.s } end
		end
		served.rv = max(served.rv, need.rv)
		served.rf = served.rf or need.rf
		local fromRv = RolesFrom(team, need)
		if fromRv and (not served.from or fromRv < served.from) then served.from = fromRv end
	end
end

local function Respond(teamId)
	local st = State(teamId)
	local window = st.window
	local team = PRM:ResolveTeam(teamId)
	if not (window and team) then return end
	if PRM.Ops:IsPending(teamId) then
		Arm(window, BUSY_RETRY, function() Respond(teamId) end)
		return
	end
	st.window = nil
	if st.transfer or not (IsInGroup() and IAmOfficer(teamId)) or CommDKP:IsMessagingRestricted() then return end

	local mine = PRM.Ops:GetVV(teamId)
	local fromRv
	for _, need in ipairs(window.needs) do
		local from = RolesFrom(team, need)
		if from and (not fromRv or from < fromRv) then fromRv = from end
	end
	if Yields(teamId, team, mine, window.asking, fromRv ~= nil) then return end

	local lowest = {}
	local function Lowest(a)
		for _, need in ipairs(window.needs) do
			local s = Seq(need.vv, a)
			if not lowest[a] or s < lowest[a].s then lowest[a] = { s = s } end
		end
	end
	local log = team.log or {}
	for a in pairs(log) do Lowest(a) end
	for a in pairs(type(team.base) == "table" and type(team.base.vv) == "table" and team.base.vv or {}) do Lowest(a) end
	local rops = RolePages(team, fromRv)
	local ops = PRM.Ops:Missing(teamId, lowest)
	local base = PRM.Ops:NeedsBase(teamId, lowest) and team.base or nil
	if #rops == 0 and #ops == 0 and not base then return end

	st.transfer = NewTransfer(st, rops, ops, nil, base)
	MarkServed(st, team, window.needs)
	SendPage(teamId)
end

local function Collect(teamId, team, from, summary)
	local st = State(teamId)
	if st.transfer or not IAmOfficer(teamId) then return end     -- stragglers are caught by the HEAD that follows
	if Throttled(st, team, from, summary) then return end
	summary.from = from
	local window = st.window
	if not window then
		window = { needs = {}, asking = {} }
		st.window = window
		Arm(window, WINDOW, function() Respond(teamId) end)
	end
	if #window.needs < MAX_NEEDS then
		window.needs[#window.needs + 1] = summary
		window.asking[from] = true
	end
end

------------------------------------------------
-- AD-38 §10.4: CHECKPOINT
------------------------------------------------
-- { [player] = { dkp, lg, ls } } in hundredths, from the tables the last rebuild produced.
local function Balances(team)
	local bal = {}
	local H = PRM.Ops.ToHundredths
	local function Add(player, row)
		if type(player) == "string" and type(row) == "table" then
			bal[player] = { dkp = H(row.dkp) or 0, lg = H(row.lifetime_gained) or 0, ls = H(row.lifetime_spent) or 0 }
		end
	end
	local mat = team.mat or {}
	for _, row in pairs(mat.DKPTable and mat.DKPTable[BUCKET] or {}) do
		if type(row) == "table" then Add(row.player, row) end
	end
	for player, row in pairs(mat.Archive and mat.Archive[BUCKET] or {}) do Add(player, row) end
	return bal
end

-- AD-65 §6.4: is my chain exactly the checkpoint group's, apart from later markers (which change no balance)?
-- "at" | "wait" (I lack something it covers) | "never" (a non-marker op sits above it: it can no longer match).
local function AtCheckpointV2(team, g, mine)
	for a, e in pairs(g.vv) do
		local have = Seq(mine, a)
		if have < e.s then return "wait" end
		local hash = mine[a].h
		if have > e.s then
			local op = team.log[a] and team.log[a][e.s]
			hash = op and op.h
		end
		if hash ~= e.h then return "never" end
	end
	for a, e in pairs(mine) do
		for s = Seq(g.vv, a) + 1, e.s do
			local op = team.log[a] and team.log[a][s]
			if not (op and (op.ok == "CHECKPOINT" or op.ok == "COMPACT")) then return "never" end
		end
	end
	return "at"
end

-- cpOk keeps the C.CPOK_KEEP newest verdicts (by head L; heads with no group rank lowest).
local function TrimCpOk(team)
	local keep, n = PRM.Ops.C.CPOK_KEEP, 0
	for _ in pairs(team.cpOk) do n = n + 1 end
	while n > keep do
		local worst, wl
		for h in pairs(team.cpOk) do
			local g = PRM.Ops:CheckpointGroup(team, h)
			local L = g and g.head and g.head.L or -1
			if not wl or L < wl or (L == wl and h > worst) then worst, wl = h, L end
		end
		team.cpOk[worst] = nil
		n = n - 1
	end
end

-- Records team.cpOk[h] for every pending checkpoint group my tables can be compared with right now. O(#pending).
-- Balances are never changed. Must run straight after a rebuild, or while none is pending.
function Engine:VerifyCheckpoints(teamId)
	if PRM.Store.readOnly then return end
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table" and type(team.roles) == "table") or PRM.Ops:WaitingForRoles(teamId) then
		return
	end
	local pending = PRM.Ops:PendingCheckpoints(team)
	if next(pending) ~= nil then
		local mine, bal
		for headH in pairs(pending) do
			local g = PRM.Ops:CheckpointGroup(team, headH)
			if not (g and g.complete) or (team.cpOk and team.cpOk[headH] ~= nil) then
				pending[headH] = nil
			else
				local ran, ok = pcall(function()
					-- another roles version may classify ops differently: nothing can be concluded
					if g.head.rv ~= team.roles.rv or PRM.Trust:Classify(team, g.head) ~= "apply" then return nil end
					mine = mine or PRM.Ops:GetVV(teamId)
					local probe = core.PRMProbe
					if probe then probe.cpExamined = (probe.cpExamined or 0) + 1 end   -- test instrumentation
					local at = AtCheckpointV2(team, g, mine)
					if at == "wait" then return nil end
					pending[headH] = nil                      -- decided, or unreachable (checked at compaction time)
					if at == "never" then return nil end
					bal = bal or Balances(team)
					for p, b in pairs(bal) do
						local o = g.bal[p]
						if b.dkp ~= (o and o.dkp or 0) or b.lg ~= (o and o.lg or 0) or b.ls ~= (o and o.ls or 0) then
							return false
						end
					end
					for p, o in pairs(g.bal) do
						if not bal[p] and (o.dkp ~= 0 or o.lg ~= 0 or o.ls ~= 0) then return false end
					end
					return true
				end)
				if ran and ok ~= nil then
					team.cpOk = team.cpOk or {}
					team.cpOk[headH] = ok
					TrimCpOk(team)
					if not ok then PRM:Trace("sync: checkpoint %s does not match my balances", headH) end
				end
			end
		end
	end
	if PRM.Compact then PRM.Compact:Consider(teamId) end
end

-- Officers only, at most once per 10 minutes per team. The op, or nil + why ("queued": several shards are authored
-- by a sliced job; the head is announced when it stores them).
function Engine:MakeCheckpoint(teamId)
	if not IAmOfficer(teamId) then return nil, "role" end
	local st = State(teamId)
	if st.lastCheckpoint and GetTime() - st.lastCheckpoint < CP_INTERVAL then return nil, "interval" end
	if st.cpQueued then return nil, "queued" end
	local function Body(drop)
		st.cpQueued = nil
		if drop then return nil, drop end
		if not IAmOfficer(teamId) then return nil, "role" end
		local team = PRM:ResolveTeam(teamId)
		if team._pinRepair and next(team._pinRepair) then return nil, "repair_pending" end   -- vv does not describe bal
		local vv, bal, key = PRM.Ops:GetVV(teamId), Balances(team), PRM.Ops:LastKey(teamId)
		if not key then return nil, "cold" end
		if next(vv) == nil or next(bal) == nil then return nil, "empty" end
		-- ScheduleHead wrapper (§6.2): this done() announces the head for both paths (the 1-shard path also passes
		-- through the PRM.Ops:Append hook below; ScheduleHead is idempotent within its debounce).
		return PRM.Ops:AppendCheckpoint(teamId, vv, bal, key, function(op)
			if op then
				st.lastCheckpoint = GetTime()
				Engine:ScheduleHead(teamId, true)
			end
		end)
	end
	st.cpQueued = true
	local ran, op, why = PRM.Ops:WhenSettled(teamId, Body)
	if ran then return op, why end
	return nil, "queued"
end

------------------------------------------------
-- Receive handlers (AD-38 §9.2 registry)
------------------------------------------------
local HANDLERS = PRM.Shell.HANDLERS

HANDLERS.HEAD = function(team, env, from, dist)
	if dist == "WHISPER" then return false end
	local teamId = env.t
	-- AD-41 §12A R1: a dissolve may be forged, so a dissolved team still asks a stored officer for another roles
	-- chain. Nothing else is taken from this HEAD: no attestation, no peer, no HEAD of mine.
	if team.meta.state == "dissolved" and PRM.Trust:MayRelayRoles(team, from) then
		local head = ReadSummary(env)
		if not (head.rv > team.roles.rv or Forked(team, head.rv, head.rh)) then return false end
		head.vv = {}
		Want(teamId, team, head)
		return true
	end
	if not PRM.Trust:IsOfficerNow(team, from) then return false end
	if PRM.Joined then PRM.Joined:Note(teamId, from, "head") end
	PRM.Trust:OnDirectHead(team, from, env.d.vv, env.rv)
	local head = ReadSummary(env)
	head.at = GetTime()
	local st = State(teamId)
	st.peers[from] = head

	local mine = PRM.Ops:GetVV(teamId)
	local busy = PRM.Ops:IsPending(teamId)
	if st.head and st.head.timer and not busy and Covers(team, head, mine) then
		Cancel(st.head)                                      -- they have just said all I was about to say
		st.head = nil
	end
	local forked = Forked(team, head.rv, head.rh)
	if Ahead(head.vv, mine) or head.rv > team.roles.rv or forked then Want(teamId, team, head) end
	if not busy and (Ahead(mine, head.vv) or head.rv < team.roles.rv or forked) then Engine:ScheduleHead(teamId) end
	return true
end

HANDLERS.NEED = function(team, env, from, dist)
	if dist == "WHISPER" then return false end
	local teamId = env.t
	local other = ReadSummary(env)
	local need = State(teamId).need
	if need and need.timer and not need.waiting and Subsumes(teamId, team, other, need) then
		AwaitPages(teamId, need, PAGE_WAIT)
	end
	Collect(teamId, team, from, other)
	return true
end

-- A BATCH or BASE page arrived (AD-65 §8.3): someone is answering. More pages follow, or the transfer is complete.
function Engine:OnTransferPage(teamId, more)
	local st = State(teamId)
	Cancel(st.window)                                        -- someone is already answering
	st.window = nil
	if more then
		if st.need then AwaitPages(teamId, st.need, PAGE_WAIT + ceil(PRM.Wire.MAX_PAGE / REFILL_BYTES)) end
	else
		DropNeed(st)
		PRM.Ops:ScheduleMaterialize(teamId)
		Engine:ScheduleHead(teamId)
	end
end

local shellBatch = HANDLERS.BATCH
HANDLERS.BATCH = function(team, env, from, dist)
	if not shellBatch(team, env, from, dist) then return false end
	Engine:OnTransferPage(env.t, not IsSecret(env.d.more) and env.d.more == true)
	return true
end

local shellRoles = HANDLERS.ROLES
HANDLERS.ROLES = function(team, env, from, dist)
	local result = shellRoles(team, env, from, dist)
	local need = State(env.t).need
	if need and not PRM.Ops:IsPending(env.t) and not Lacking(env.t, team, need.target) then DropNeed(State(env.t)) end
	return result
end

------------------------------------------------
-- AD-70 §4.2: PULL (a member asks me by whisper)
------------------------------------------------
-- The PULLR table sent, or nil if the send was refused.
local function Reply(teamId, team, from, r, status)
	local d = { r = r, fc = PRM.Frames.VERSION, st = status }
	if status ~= "busy" then
		d.vv, d.rh = PRM.Ops:GetVV(teamId), RolesHash(team, team.roles.rv)
	end
	if not PRM.Wire:Send(teamId, "PULLR", d, "WHISPER", from) then return nil end
	return d
end

-- Runs on settled tables only. No reply at all to a non-member: nothing confirms the team exists (AC-8).
local function AnswerPull(teamId, from, env)
	local team = PRM:ResolveTeam(teamId)
	if not (team and IAmOfficer(teamId)) then return false end
	if not PRM.Trust:IsVerifiedMember(team, from) then
		PRM:Trace("sync: pull from a non-member dropped")
		return false
	end
	if PRM.Joined then PRM.Joined:Note(teamId, from, "pull") end
	local d = env.d
	PRM.Trust:NoteHeard(teamId, from)
	if IsInt(d.fc) and d.fc >= 1 then PRM.Frames:NoteCap(from, d.fc) end
	if not PRM.Frames:IsCapable(from) then return false end       -- AC-13: nothing framed without the capability
	if CommDKP:IsMessagingRestricted() then return true end      -- the member moves on

	local st = State(teamId)
	local now = GetTime()
	local r = d.r
	st.pulled = st.pulled or {}
	st.pushQueue = st.pushQueue or {}
	local last = st.pulled[from]
	if last and last.d.r == r and now - last.at < PULL_REPEAT then
		PRM.Wire:Send(teamId, "PULLR", last.d, "WHISPER", from)
		return true
	end
	local function Answer(status)
		local sent = Reply(teamId, team, from, r, status)
		if sent then st.pulled[from] = { at = now, d = sent } end
		return sent ~= nil
	end

	local running = st.transfer ~= nil and st.transfer.target == from
	if running or QueuedFor(st, from) then
		Answer(running and "go" or "queued")
		return true
	end
	if (core.RaidInProgress == true and not CommDKP:IsPlayerInGroup(from))
		or (st.transfer and #st.pushQueue >= MAX_PUSH_QUEUE) then
		Answer("busy")
		return true
	end

	local vv = ReadVV(d.vv)
	local ops = PRM.Ops:Missing(teamId, vv)
	local fromRv = RolesFrom(team, { rv = env.rv, rh = IsHex(d.rh, RH_LENGTH) and d.rh or nil,
		rf = not IsSecret(d.rf) and d.rf == true })
	if #ops == 0 and #RolePages(team, fromRv) == 0 and not PRM.Ops:NeedsBase(teamId, vv) then
		Answer("up")
		return true
	end
	-- PULLR goes out before the first frame. If it is refused the member moves on, so nothing is started.
	if not Answer(st.transfer and "queued" or "go") then return true end
	local entry = { target = from, vv = vv, fromRv = fromRv, framed = true }
	if st.transfer then
		st.pushQueue[#st.pushQueue + 1] = entry
	else
		StartPush(teamId, entry)
	end
	return true
end

-- The roster may be mid-rebuild right after an Approve: the requester is judged once the tables have settled.
HANDLERS.PULL = function(_, env, from, dist)
	local teamId = env.t
	if dist ~= "WHISPER" or not IAmOfficer(teamId) then return false end
	local r = env.d.r
	if not (IsHex(r, 4) and r == r:lower()) then return false end
	local st = State(teamId)
	st.pulls = st.pulls or {}
	if st.pulls[from] then                                       -- newest wins while one waits
		st.pulls[from] = env
		return true
	end
	st.pulls[from] = env
	PRM.Ops:WhenSettled(teamId, function(drop)
		local waiting = st.pulls[from]
		st.pulls[from] = nil
		if drop or not waiting then return end                   -- "busy" / "no_team" / "readonly": no reply
		AnswerPull(teamId, from, waiting)
	end)
	return true
end

------------------------------------------------
-- AD-70 §6: group heartbeat and catch-up
------------------------------------------------
-- A member's sign of life. q: grouped officers, please send a HEAD.
local function SendHB(teamId, q)
	-- A left or archived team stays viewable, so it can be the active context (D-70.24).
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.meta) == "table" and team.meta.state == "active") then return end
	local key = PRM.Store:GetMyCharKey()
	local entry = key and PRM.Store:GetCharEntry(key)
	local membership = entry and entry.member and entry.member[teamId]
	if not (membership and membership.state == "active") then return end
	if PRM.Wire:Send(teamId, "HB", { q = q or nil }) then State(teamId).lastSent = GetTime() end
end

HANDLERS.HB = function(team, env, from, dist)
	if dist == "WHISPER" then return false end
	local teamId = env.t
	if not PRM.Trust:IsVerifiedMember(team, from) then return false end
	if PRM.Joined then PRM.Joined:Note(teamId, from, "hb") end
	PRM.Trust:NoteHeard(teamId, from)
	local q = env.d.q
	if not IsSecret(q) and q == true and IsInGroup() and IAmOfficer(teamId) then Engine:ScheduleHead(teamId) end
	return true
end

-- Officers announce; members ask the officers to.
function Engine:GroupCatchUp(teamId)
	if PRM.Store.readOnly or not (teamId and IsInGroup()) then return end
	if IAmOfficer(teamId) then return self:ScheduleHead(teamId) end
	local st = State(teamId)
	st.catchUp = st.catchUp or {}
	if st.catchUp.timer then return end                          -- one is already on its way
	Arm(st.catchUp, math.random(CATCHUP_MIN, CATCHUP_MAX), function()
		if IsInGroup() and not IAmOfficer(teamId) then SendHB(teamId, true) end
	end)
end

local function Beat()
	if PRM.Store.readOnly or not IsInGroup() then return end
	local teamId = ActiveTeamId()
	if not teamId then return end
	local st = State(teamId)
	st.hbJitter = st.hbJitter or math.random(0, HB_JITTER)
	local officer = IAmOfficer(teamId)
	local last
	if officer then last = st.lastHead else last = st.lastSent end
	st.hbSince = st.hbSince or GetTime()                         -- the clock starts at the first grouped beat
	if GetTime() - max(last or 0, st.hbSince) < HB_INTERVAL + st.hbJitter then return end
	if officer then Engine:ScheduleHead(teamId) else SendHB(teamId) end
end

-- Login or /reload while grouped.
local function CatchUpAfterLogin(tries)
	if PRM.Store.readOnly then return end
	if PRM.Store:GetMyCharKey() then
		Engine:GroupCatchUp(ActiveTeamId())
	elseif tries < KEY_TRIES then
		C_Timer.After(KEY_WAIT, function() CatchUpAfterLogin(tries + 1) end)
	end
end

------------------------------------------------
-- Hooks: local changes and rebuilds
------------------------------------------------
local append = PRM.Ops.Append
function PRM.Ops:Append(teamId, ok, x)
	local op, why, ops = append(self, teamId, ok, x)
	if op then Engine:ScheduleHead(teamId, true) end
	return op, why, ops
end

-- Trust calls this on every successful AuthorRoles / ApproveQuarantined / DiscardQuarantined, sync or async (AD-64).
function PRM.Trust:OnAuthored(teamId) Engine:ScheduleHead(teamId, true) end

-- Called by the materializer right after it swaps the tables in: they are a pure fold at this moment.
local refresh = PRM.RefreshTeamUI
function PRM:RefreshTeamUI(teamId)
	xpcall(function() Engine:VerifyCheckpoints(teamId) end, geterrorhandler())
	if PRM.Compact then xpcall(function() PRM.Compact:OnCut(teamId) end, geterrorhandler()) end
	-- A full copy ends the wait now: the next paint may come after the officer's attestation has gone stale.
	xpcall(function() PRM.Trust:ClearAwaitFull(teamId) end, geterrorhandler())
	return refresh(self, teamId)
end

------------------------------------------------
-- Events
------------------------------------------------
local wasInRaid, wasRaiding, raidTeam = false, false, nil
local wasGrouped = false

-- Leaving the group ends the group's traffic. Pushes go by whisper and carry on.
local function StopAll()
	for teamId, st in pairs(Engine._teams) do
		Cancel(st.head)
		Cancel(st.window)
		DropNeed(st)
		Cancel(st.catchUp)
		st.head, st.window, st.served, st.catchUp, st.hbSince = nil, nil, nil, nil, nil
		st.peers = {}
		if st.transfer and not st.transfer.target then
			Cancel(st.transfer)
			st.transfer = nil
			NextPush(teamId)
		end
	end
end

local function OnRoster()
	local teamId = ActiveTeamId()
	local inRaid, raiding = IsInRaid() and true or false, core.RaidInProgress == true
	local leftRaid, raidEnded = wasInRaid and not inRaid, wasRaiding and not raiding
	wasInRaid, wasRaiding = inRaid, raiding
	if (leftRaid or raidEnded) and (raidTeam or teamId) then Engine:MakeCheckpoint(raidTeam or teamId) end
	raidTeam = inRaid and teamId or nil
	local joined = not wasGrouped and IsInGroup() and true or false
	wasGrouped = IsInGroup() and true or false
	if not IsInGroup() then
		StopAll()
	elseif teamId then
		Engine:ScheduleHead(teamId)
		if joined then Engine:GroupCatchUp(teamId) end
	end
end

-- HEAD, NEED and BATCH are dropped during a lockdown: announce again once it is over.
local function OnLockdownMayHaveEnded()
	C_Timer.After(0, function()                              -- after every other handler of the same event
		local teamId = ActiveTeamId()
		if teamId and not CommDKP:IsMessagingRestricted() then Engine:ScheduleHead(teamId) end
	end)
end

if CreateFrame then
	local frame = CreateFrame("Frame")
	frame:RegisterEvent("GROUP_ROSTER_UPDATE")
	frame:RegisterEvent("ENCOUNTER_END")
	frame:RegisterEvent("PLAYER_REGEN_ENABLED")
	frame:RegisterEvent("PLAYER_LOGIN")
	frame:RegisterEvent("PLAYER_ENTERING_WORLD")
	frame:SetScript("OnEvent", function(_, event, isInitialLogin, isReloadingUi)
		if PRM.Store.readOnly then return end
		if event == "GROUP_ROSTER_UPDATE" then
			OnRoster()
		elseif event == "PLAYER_LOGIN" then
			Engine._ticker = Engine._ticker or C_Timer.NewTicker(HB_TICK, Beat)
		elseif event == "PLAYER_ENTERING_WORLD" then
			if isInitialLogin or isReloadingUi then C_Timer.After(0, function() CatchUpAfterLogin(1) end) end
		else
			OnLockdownMayHaveEnded()
		end
	end)
end
