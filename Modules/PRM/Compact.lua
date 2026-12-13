--[[
	PRM log compaction policy and BASE transfer (AD-65 §7.1, §8.2, §8.3).
	Consider / OnCut decide when a cut is authored or adopted (the mechanics are Ops:BuildBase / Ops:AdoptBase).
	BaseUnits / HANDLERS.BASE move a team.base between clients as arrays of tagged units (arrays, so
	Wire.StripLocal keeps them). Loads after Sync.lua. All state here is session only; nothing is written to the
	SavedVariables before Ops:AdoptBase. This file never sends: Sync.lua serves BASE pages through Wire.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Compact = PRM.Compact or {}
local Compact = PRM.Compact

local floor, huge = math.floor, math.huge
local sort = table.sort

local MAX_NAME = 64
local MAX_STRING = 512
local MAX_PLAYERS_STRING = 80 * (MAX_NAME + 1)
local MAX_DEPTH = 6
local MAX_NODES = 4000
local MAX_INT = 4503599627370496
local MAX_PAGE_UNITS = 1000
local SLICE_MS = 7
local IGNORE_SECONDS = 120

local function Ops() return PRM.Ops end
local function C() return PRM.Ops.C end

local function IsSecret(v) return issecretvalue ~= nil and issecretvalue(v) == true end
local function IsFinite(v) return type(v) == "number" and v == v and v ~= huge and v ~= -huge end
local function IsInt(v) return not IsSecret(v) and IsFinite(v) and v == floor(v) and v <= MAX_INT and v >= -MAX_INT end
local function IsText(v, max) return not IsSecret(v) and type(v) == "string" and #v <= max end
local function IsName(v) return IsText(v, MAX_NAME) and v ~= "" end
local function IsHash(v) return IsText(v, 16) and #v == 16 and v:match("^%x+$") ~= nil end
local function IsKey(k)
	return type(k) == "table" and IsInt(k.L) and k.L >= 0 and IsText(k.a, MAX_NAME) and IsInt(k.s) and k.s >= 0
end
local function KeyEq(p, q)
	return type(p) == "table" and type(q) == "table" and p.L == q.L and p.a == q.a and p.s == q.s
end
local function Less(p, q) return PRM.Ops.FoldAfter(p, q) end         -- p sorts before q in fold order
local function Me() return PRM.Store.CanonicalName(CommDKP:GetPlayerName()) end
local function Now() return GetServerTime() end
local function Probe(key)
	local p = core.PRMProbe
	if p then p[key] = (p[key] or 0) + 1 end
end

------------------------------------------------
-- A small sliced runner (the Ops queue is private to Ops.lua): one coroutine job at a time per call, 7 ms slices.
------------------------------------------------
local jobs, driver, sliceStart = {}, nil, 0

local function Clock()
	if debugprofilestop then return debugprofilestop() end
	return GetTime() * 1000
end

local function Tick()
	local e = Clock() - sliceStart
	if e > SLICE_MS or e < 0 then coroutine.yield() end
end

local function OnUpdate()
	sliceStart = Clock()
	while jobs[1] do
		local job = jobs[1]
		local ran, a, b = coroutine.resume(job.co)
		if not ran then
			table.remove(jobs, 1)
			PRM:Trace("compact: job failed (%s)", tostring(a))
			if geterrorhandler then geterrorhandler()(a) end
			if job.onError then pcall(job.onError, a) end
		elseif coroutine.status(job.co) == "dead" then
			table.remove(jobs, 1)
			local okDone, err = pcall(job.onDone, a, b)
			if not okDone and geterrorhandler then geterrorhandler()(err) end
		else
			break                                                  -- budget spent
		end
		if Clock() - sliceStart > SLICE_MS then break end
	end
	if not jobs[1] and driver then driver:Hide() end
end

local function Run(body, onDone, onError)
	if not driver then
		driver = CreateFrame("Frame")
		driver:SetScript("OnUpdate", OnUpdate)
	end
	jobs[#jobs + 1] = { co = coroutine.create(function() return body(Tick) end), onDone = onDone, onError = onError }
	driver:Show()
end

------------------------------------------------
-- §7.1 policy
------------------------------------------------
local weak = { __mode = "k" }
local cutTried = setmetatable({}, weak)       -- [team] = { [compactH or "K:"..headH] = reason }
local lastCut = setmetatable({}, weak)        -- [team] = server time of my last COMPACT
local building = setmetatable({}, weak)       -- [team] = true while a BuildBase for it is in flight
local lastGen = setmetatable({}, weak)        -- [team] = fullRun counter seen
local lastScan = setmetatable({}, weak)       -- [team] = { t = server time, gen = CommitGen } of the last group scan

local RETRYABLE = { not_held = true, wait_roles = true }
local TRANSIENT = { busy = true, moved = true }

-- not_held / wait_roles are retried after the next full Commit: Run bumps the per-team CommitGen (R-65G.3).
local function Refresh(team)
	local gen = Ops():CommitGen(team)
	if lastGen[team] == gen then return end
	lastGen[team] = gen
	local t = cutTried[team]
	if t then
		for k, why in pairs(t) do
			if RETRYABLE[why] then t[k] = nil end
		end
	end
end

local function Record(team, tag, why)
	if TRANSIENT[why] then return end                        -- retried on the next call
	cutTried[team] = cutTried[team] or {}
	cutTried[team][tag] = why or "error"
end

local function Covers(vv, K)
	if type(vv) ~= "table" then return false end
	for a, e in pairs(K.vv) do
		local o = vv[a]
		if type(o) ~= "table" or not IsInt(o.s) or o.s < e.s then return false end
		if o.s == e.s and o.h ~= nil and o.h ~= e.h then return false end
	end
	return true
end

-- AD-65 §7.1 checks 1-4 against current state.
local function Eligible(teamId, team, K, now)
	if type(K) ~= "table" or K.complete ~= true or type(K.head) ~= "table" or type(K.head.ts) ~= "number" then return false end
	if now - K.head.ts < C().CUT_MIN_AGE then return false end
	local f = Ops():FloorOf(team)
	if f and not Less(f.key, K.key) then return false end
	local me = Me()
	for officer, head in pairs(type(team.attest) == "table" and team.attest or {}) do
		if officer ~= me and PRM.Roles.Allows(PRM.Roles.RoleOf(team, officer), "any.officer") then
			if type(head) ~= "table" or type(head.at) ~= "number" or head.at < K.head.ts or not Covers(head.vv, K) then
				return false
			end
		end
	end
	for _, q in ipairs(type(team.quarantine) == "table" and team.quarantine or {}) do
		local e = K.vv[q.a]
		if e and IsInt(q.s) and q.s <= e.s then return false end
	end
	if Ops():WaitingForRoles(teamId) then return false end
	if type(team._pinRepair) == "table" and next(team._pinRepair) ~= nil then return false end
	return true
end

function Compact:Consider(teamId)
	local team = PRM:ResolveTeam(teamId)
	if not (team and not PRM.Store.readOnly and type(team.log) == "table" and type(team.roles) == "table") then return false end
	if team.roles.creator ~= Me() or building[team] then return false end
	Refresh(team)
	if Ops():TailCount(team) <= C().COMPACT_AT then return false end
	local now = Now()
	if lastCut[team] and now - lastCut[team] < C().CUT_INTERVAL then return false end
	if not Ops():IsSettled(teamId) then return false end
	-- R-65G.1: newest eligible complete group (head.L desc, then lowest head.h); scan throttled to 1/60 s per team
	local gen = Ops():CommitGen(team)
	local ls = lastScan[team]
	if ls and ls.gen == gen and now - ls.t < 60 then return false end
	lastScan[team] = { t = now, gen = gen }
	local groups = Ops():CheckpointGroups(team)
	if not groups then return false end
	local list = {}
	for headH, g in pairs(groups) do
		if type(g) == "table" and g.complete == true and type(g.head) == "table" and not (cutTried[team] and cutTried[team]["K:" .. headH]) then
			list[#list + 1] = { h = headH, g = g, L = IsInt(g.head.L) and g.head.L or 0 }
		end
	end
	sort(list, function(p, q)
		if p.L ~= q.L then return p.L > q.L end
		return tostring(p.h) < tostring(q.h)
	end)
	local headH, K
	for _, e in ipairs(list) do
		if Eligible(teamId, team, e.g, now) then headH, K = e.h, e.g break end
	end
	if not K then return false end
	lastScan[team] = nil
	local tag = "K:" .. headH

	local B = team.base
	local before = Ops():TailCount(team)
	building[team] = true
	-- done runs for every outcome, including the synchronous early refusals: failures are recorded only there
	Ops():BuildBase(teamId, K, nil, function(base, why)
		building[team] = nil
		if not base then Record(team, tag, why) return end
		local t2 = PRM:ResolveTeam(teamId)
		local K2 = t2 == team and Ops():CheckpointGroup(team, headH)
		local now2 = Now()
		if not (K2 and K2.complete and Ops():IsSettled(teamId) and team.roles.creator == Me()
			and Eligible(teamId, team, K2, now2)) then
			return                                           -- the situation moved while the base was built: ask again later
		end
		local op = Ops():Append(teamId, "COMPACT", { k = K2.head.h, ka = K2.a, ks = K2.s0, n = K2.n, key = K2.key })
		if not op then return end
		lastCut[team] = now2
		local covered = 0
		for a, e in pairs(K2.vv) do
			local bs = type(B) == "table" and type(B.vv) == "table" and B.vv[a] and B.vv[a].s or 0
			covered = covered + math.max(0, e.s - bs)
		end
		local ok, why2 = Ops():AdoptBase(teamId, base, op)
		if ok then
			PRM:Trace("compact: cut at %s:%d (%d ops kept)", tostring(K2.a), K2.s0, math.max(0, before - covered))
		else
			Record(team, tag, why2)
		end
	end)
	return true
end

-- Called after every full rebuild (RefreshTeamUI): adopt a base for a valid COMPACT beyond my base.
function Compact:OnCut(teamId)
	local team = PRM:ResolveTeam(teamId)
	if not (team and not PRM.Store.readOnly and type(team.log) == "table") then return false end
	Refresh(team)
	self:TryAdoptStaged(teamId)
	local f = Ops():FloorOf(team)
	if not (f and f.source == "cut" and IsKey(f.key)) or building[team] then return false end
	local B = team.base
	if type(B) == "table" and B.v == 2 and IsKey(B.key) and not Less(B.key, f.key) then return false end
	local cutOp = f.op
	if type(cutOp) ~= "table" or type(cutOp.x) ~= "table" or (cutTried[team] and cutTried[team][cutOp.h]) then return false end
	local K = Ops():CheckpointGroup(team, cutOp.x.k)
	if not (K and K.complete) then return false end
	building[team] = true
	Ops():BuildBase(teamId, K, cutOp, function(base, why)
		building[team] = nil
		if not base then Record(team, cutOp.h, why) return end
		local ok, why2 = Ops():AdoptBase(teamId, base, cutOp)
		if not ok then Record(team, cutOp.h, why2) end
	end)
	return true
end

------------------------------------------------
-- §8.2 base unit codec
------------------------------------------------
local function SortedKeys(t)
	local keys = {}
	for k in pairs(t) do keys[#keys + 1] = k end
	sort(keys, function(a, b)
		local ta, tb = type(a), type(b)
		if ta ~= tb then return ta == "number" end
		if ta == "number" or ta == "string" then return a < b end
		return tostring(a) < tostring(b)
	end)
	return keys
end

local function Plain(v) return PRM.Wire.StripLocal(v) end            -- a fresh copy without _ keys

local function EntryUnit(tag, e)
	return { tag, Plain(e), { e._a, e._s, e._p, e._h, e._L, e._rv } }
end

-- units array for a valid team.base, or nil, why. Runs inside a sliced job.
local function Encode(base, tick)
	local u = {}
	local function Add(unit) u[#u + 1] = unit end
	Add({ "m", base.L or 0, base.rv or 0, key = { L = base.key.L, a = base.key.a, s = base.key.s } })
	for _, a in ipairs(SortedKeys(base.vv or {})) do Add({ "v", a, base.vv[a].s, base.vv[a].h }) end
	tick()
	for _, p in ipairs(SortedKeys(base.bal or {})) do
		local b = base.bal[p]
		Add({ "b", p, b.dkp, b.lg, b.ls })
	end
	for _, p in ipairs(SortedKeys(base.roster or {})) do
		local r = base.roster[p]
		Add({ "r", p, r.active == true, r.delTs or false, Plain(r.row or {}) })
	end
	tick()
	for _, p in ipairs(SortedKeys(base.sup or {})) do
		for _, field in ipairs(SortedKeys(base.sup[p])) do
			for _, value in ipairs(SortedKeys(base.sup[p][field])) do Add({ "u", p, field, value }) end
		end
		tick()
	end
	for _, e in ipairs(base.hist or {}) do Add(EntryUnit("h", e)); tick() end
	for _, e in ipairs(base.loot or {}) do Add(EntryUnit("l", e)); tick() end
	for _, pair in ipairs({ { "h", base.hby }, { "l", base.lby } }) do
		for _, target in ipairs(SortedKeys(pair[2] or {})) do
			local r = pair[2][target]
			Add({ "x", pair[1], target, r.by, r.L, r.a, r.s })
		end
		tick()
	end
	for _, row in ipairs(base.standby or {}) do Add({ "s", Plain(row) }) end
	for _, row in ipairs(base.maxBids or {}) do Add({ "q", Plain(row) }) end
	for _, id in ipairs(SortedKeys(base.minBids or {})) do Add({ "p", id, Plain(base.minBids[id]) }) end
	tick()
	for _, name in ipairs(SortedKeys(base.db or {})) do Add({ "g", name, Plain(base.db[name]) }) end
	if base.dkpOthers ~= nil then Add({ "o", base.dkpOthers == true }) end
	if base.info ~= nil and next(base.info) ~= nil then Add({ "i", Plain(base.info) }) end   -- AD-76 §2.6
	return u
end

local units = setmetatable({}, weak)          -- [team.base] = array | false
local encoding = setmetatable({}, weak)       -- [team.base] = true while the job runs

-- AD-65 §8.2: nil while the sliced job runs (started by the first call), false when there is nothing to send
-- (or the encoder failed), else the array of units. Cached on the base table's identity.
function Compact:BaseUnits(team)
	if not team or type(team.base) ~= "table" or team.base.v ~= 2 then return false end
	local base = team.base
	local cached = units[base]
	if cached ~= nil then return cached end
	if encoding[base] then return nil end
	encoding[base] = true
	Run(function(tick) return Encode(base, tick) end, function(u)
		encoding[base] = nil
		units[base] = (type(u) == "table" and #u > 0) and u or false      -- never an empty BASE page
	end, function()
		encoding[base] = nil
		units[base] = false                                               -- Sync must not loop on BUSY_RETRY
	end)
	return nil
end

-- Per-page validation: every unit an array with a known tag and typed fields; trees bounded.
local function TreeOk(v, depth, budget, key)
	if depth > MAX_DEPTH then return false end
	for k, val in pairs(v) do
		budget.n = budget.n + 1
		if budget.n > MAX_NODES or IsSecret(k) or IsSecret(val) then return false end
		if type(k) == "string" then
			if #k > MAX_STRING or k:sub(1, 1) == "_" then return false end
		elseif not IsFinite(k) then
			return false
		end
		local t = type(val)
		if t == "string" then
			if #val > ((k == "players") and MAX_PLAYERS_STRING or MAX_STRING) then return false end
		elseif t == "number" then
			if not IsFinite(val) then return false end
		elseif t == "table" then
			if not TreeOk(val, depth + 1, budget, k) then return false end
		elseif t ~= "boolean" then
			return false
		end
	end
	return true
end

local function Tree(v, budget) return type(v) == "table" and TreeOk(v, 1, budget) end
local function Scalar(v) return (type(v) == "string" and #v <= MAX_STRING) or IsFinite(v) end
local function EntryOk(e) return type(e) == "table" and IsFinite(e.date) and type(e.index) == "string" end

local CHECK = {
	m = function(u) return IsInt(u[2]) and u[2] >= 0 and IsInt(u[3]) and u[3] >= 0 and IsKey(u.key) end,
	v = function(u) return IsName(u[2]) and IsInt(u[3]) and u[3] >= 0 and IsHash(u[4]) end,
	b = function(u) return IsName(u[2]) and IsInt(u[3]) and IsInt(u[4]) and IsInt(u[5]) end,
	r = function(u, bd)
		return IsName(u[2]) and type(u[3]) == "boolean" and (u[4] == false or IsInt(u[4])) and Tree(u[5], bd)
	end,
	u = function(u) return IsName(u[2]) and IsText(u[3], MAX_STRING) and u[3] ~= "" and Scalar(u[4]) end,
	h = function(u, bd)
		local m = u[3]
		return Tree(u[2], bd) and EntryOk(u[2]) and type(m) == "table" and IsName(m[1]) and IsInt(m[2]) and IsHash(m[3])
			and IsHash(m[4]) and IsInt(m[5]) and IsInt(m[6])
	end,
	x = function(u)
		return (u[2] == "h" or u[2] == "l") and IsText(u[3], MAX_STRING) and u[3] ~= "" and IsText(u[4], MAX_STRING)
			and IsInt(u[5]) and IsText(u[6], MAX_NAME) and IsInt(u[7])
	end,
	s = function(u, bd) return Tree(u[2], bd) end,
	q = function(u, bd) return Tree(u[2], bd) end,
	p = function(u, bd) return Scalar(u[2]) and Tree(u[3], bd) end,
	g = function(u, bd)
		return IsText(u[2], MAX_NAME) and u[2] ~= "" and (Scalar(u[3]) or Tree(u[3], bd))
	end,
	o = function(u) return type(u[2]) == "boolean" end,
	i = function(u, bd) return Tree(u[2], bd) and PRM.TeamInfo ~= nil and PRM.TeamInfo.ValidBaseInfo(u[2]) end,   -- AD-76 §2.6
}
CHECK.l = CHECK.h

local function PageOk(list)
	if type(list) ~= "table" then return false end
	local n = 0
	for _ in pairs(list) do n = n + 1 end
	if n == 0 or n > MAX_PAGE_UNITS or #list ~= n then return false end
	local budget = { n = 0 }
	for i = 1, n do
		local unit = list[i]
		if type(unit) ~= "table" or IsSecret(unit) then return false end
		local check = type(unit[1]) == "string" and CHECK[unit[1]]
		if not check or not check(unit, budget) then return false end
	end
	return true
end

-- Assemble a team.base from staged units (pages already validated). base or nil, why.
local function Decode(list, d, tick)
	local first = list[1]
	if not (first and first[1] == "m") then return nil, "no_meta" end
	local base = { v = 2, cut = { a = d.cut.a, s = d.cut.s, h = d.cut.h }, k = { a = d.k.a, s = d.k.s, h = d.k.h, n = d.k.n },
		key = { L = first.key.L, a = first.key.a, s = first.key.s }, rv = first[3], L = first[2],
		vv = {}, bal = {}, roster = {}, sup = {}, hist = {}, loot = {}, hby = {}, lby = {}, standby = {},
		minBids = {}, maxBids = {}, db = {} }
	for i = 2, #list do
		local u = list[i]
		local tag = u[1]
		if tag == "m" then return nil, "dup_meta"
		elseif tag == "v" then
			if base.vv[u[2]] then return nil, "dup" end
			base.vv[u[2]] = { s = u[3], h = u[4] }
		elseif tag == "b" then
			if base.bal[u[2]] then return nil, "dup" end
			base.bal[u[2]] = { dkp = u[3], lg = u[4], ls = u[5] }
		elseif tag == "r" then
			if base.roster[u[2]] then return nil, "dup" end
			base.roster[u[2]] = { row = u[5], active = u[3], delTs = u[4] or nil }
		elseif tag == "u" then
			local p = base.sup[u[2]]
			if not p then p = {}; base.sup[u[2]] = p end
			p[u[3]] = p[u[3]] or {}
			p[u[3]][u[4]] = true
		elseif tag == "h" or tag == "l" then
			local e, m = u[2], u[3]
			e._a, e._s, e._p, e._h, e._L, e._rv = m[1], m[2], m[3], m[4], m[5], m[6]
			local dest = base[tag == "h" and "hist" or "loot"]
			dest[#dest + 1] = e
		elseif tag == "x" then
			local dest = base[u[2] == "h" and "hby" or "lby"]
			if dest[u[3]] then return nil, "dup" end
			dest[u[3]] = { by = u[4], L = u[5], a = u[6], s = u[7] }
		elseif tag == "s" then base.standby[#base.standby + 1] = u[2]
		elseif tag == "q" then base.maxBids[#base.maxBids + 1] = u[2]
		elseif tag == "p" then base.minBids[u[2]] = u[3]
		elseif tag == "g" then base.db[u[2]] = u[3]
		elseif tag == "o" then base.dkpOthers = u[2]
		elseif tag == "i" then
			if base.info then return nil, "dup" end
			base.info = u[2]
		else return nil, "tag" end
		if i % 200 == 0 then tick() end
	end
	return base
end
Compact.Decode = Decode                                   -- exported for the tests
Compact.PageOk = PageOk                                   -- exported for the tests (AD-76 T72-10)

------------------------------------------------
-- §8.3 receiving, staging, adoption
------------------------------------------------
local staged = {}                                          -- [teamId] = { from, id, nextPg, units, at, cut, k, complete }
local ignored = {}                                         -- [teamId] = { [from] = expiry }

local function Drop(teamId, why)
	if staged[teamId] then staged[teamId] = nil end
	if why then
		Probe("baseRejected_" .. why)
		PRM:Trace("compact: staged base dropped (%s)", tostring(why))
	end
end

local function Reject(teamId, st, why)
	if staged[teamId] == st then staged[teamId] = nil end
	if st and st.from then
		ignored[teamId] = ignored[teamId] or {}
		ignored[teamId][st.from] = Now() + IGNORE_SECONDS
	end
	Probe("baseRejected_" .. why)
	PRM:Trace("compact: base from %s rejected (%s)", tostring(st and st.from), tostring(why))
end

local function IsIgnored(teamId, from)
	local t = ignored[teamId]
	local e = t and t[from]
	if not e then return false end
	if Now() >= e then t[from] = nil return false end
	return true
end

local function CutRef(c) return type(c) == "table" and IsName(c.a) and IsInt(c.s) and c.s >= 1 and IsHash(c.h) end
local function KRef(k) return CutRef(k) and IsInt(k.n) and k.n >= 1 end

-- Do I still need a base for this transfer?
local function Needed(teamId, team, d)
	local cutOp = type(team.log) == "table" and type(team.log[d.cut.a]) == "table" and team.log[d.cut.a][d.cut.s] or nil
	local b = team.base
	if type(b) == "table" and type(b.cut) == "table" and b.cut.a == d.cut.a and b.cut.s == d.cut.s and b.cut.h == d.cut.h then
		return false
	end
	if type(cutOp) == "table" and cutOp.h == d.cut.h and cutOp.ok == "COMPACT" and type(cutOp.x) == "table" then
		if type(b) == "table" and IsKey(b.key) and not Less(b.key, cutOp.x.key) then return false end
		local g = Ops():CheckpointGroup(team, cutOp.x.k)
		if g and g.complete then
			local vv, held = Ops():GetVV(teamId), true
			for a, e in pairs(g.vv) do
				if not (vv[a] and vv[a].s >= e.s) then held = false break end
			end
			if held then return false end                 -- I compact locally (§7.2)
		end
	end
	return true
end

local function Expire(teamId, st)
	if C_Timer and C_Timer.After then
		C_Timer.After(C().BASE_STAGE_TTL + 1, function()
			if staged[teamId] == st and Now() - st.at >= C().BASE_STAGE_TTL then Drop(teamId, "ttl") end
		end)
	end
end

local function Noop() end

-- R-65G.5 (AD-65 §8.4): build the checkpoint group from the HELD shards of the COMPACT op (no walk needed).
-- Same shape and union rule as Ops' GroupFinish. Returns { head, shards, vv, bal, key } or nil, "group".
local function AssembleHeld(team, op, tick)
	tick = tick or Noop
	local x = op and op.x
	if type(x) ~= "table" or not IsName(x.ka) or not IsInt(x.ks) or not IsInt(x.n) or x.n < 1 then return nil, "group" end
	local chain = type(team.log) == "table" and team.log[x.ka]
	if type(chain) ~= "table" then return nil, "group" end
	local shards, vv, bal = {}, {}, {}
	for i = 1, x.n do
		local sh = chain[x.ks + i - 1]
		if type(sh) ~= "table" or sh.ok ~= "CHECKPOINT" or sh.a ~= x.ka or sh.s ~= x.ks + i - 1
			or type(sh.x) ~= "table" or sh.x.v ~= 2 or sh.x.i ~= i or sh.x.n ~= x.n
			or type(sh.x.vv) ~= "table" or type(sh.x.bal) ~= "table" or not Ops():ValidateShape(sh, false) then
			return nil, "group"
		end
		if i > 1 and sh.p ~= shards[i - 1].h then return nil, "group" end
		shards[i] = sh
		for k, e in pairs(sh.x.vv) do
			if vv[k] ~= nil then return nil, "group" end
			vv[k] = e
		end
		for k, e in pairs(sh.x.bal) do
			if bal[k] ~= nil then return nil, "group" end
			bal[k] = e
		end
		tick()
	end
	local head = shards[1]
	if head.h ~= x.k or not KeyEq(head.x.key, x.key) then return nil, "group" end
	return { head = head, shards = shards, vv = vv, bal = bal, key = head.x.key }
end
Compact.AssembleHeld = AssembleHeld

-- Chain proof from the staged base (WalkChains' linking rules): true, or nil, "group" / "wait".
local function ProveChain(team, base, op, tick)
	local x = op.x
	local need = { [x.ka] = x.ks + x.n - 1 }
	if op.a == x.ka then
		need[x.ka] = math.max(need[x.ka], op.s)
	else
		need[op.a] = op.s
	end
	if (base.vv[x.ka] and base.vv[x.ka].s or 0) >= x.ks then return nil, "group" end
	if (base.vv[op.a] and base.vv[op.a].s or 0) >= op.s then return nil, "group" end
	for a, top in pairs(need) do
		local e = base.vv[a] or { s = 0, h = PRM.Hash.ZERO }
		local prev = e.h
		local chain = type(team.log) == "table" and team.log[a]
		for s = e.s + 1, top do
			local o = type(chain) == "table" and chain[s]
			if not (type(o) == "table" and o.a == a and o.s == s and o.p == prev and Ops():ValidateShape(o, false)) then return nil, "wait" end
			local exp = Ops():Expected(team, a, s)
			if exp ~= nil and exp ~= o.h then return nil, "wait" end
			prev = o.h
			tick()
		end
	end
	return true
end

function Compact:TryAdoptStaged(teamId)
	local st = staged[teamId]
	if not st then return false end
	if Now() - st.at > C().BASE_STAGE_TTL then Drop(teamId, "ttl") return false end
	if not st.complete or st.verifying then return false end
	local team = PRM:ResolveTeam(teamId)
	if not team or PRM.Store.readOnly then Drop(teamId, "no_team") return false end
	local cut = st.cut
	local op = type(team.log) == "table" and type(team.log[cut.a]) == "table" and team.log[cut.a][cut.s] or nil
	if not (type(op) == "table" and op.h == cut.h and op.ok == "COMPACT" and type(op.x) == "table" and Ops():ValidateShape(op, false)) then return false end
	local x = op.x
	if not (st.k.a == x.ka and st.k.s == x.ks and st.k.h == x.k and st.k.n == x.n) then Reject(teamId, st, "anchor") return false end
	local verdict = Ops():Classify(team, op)
	if verdict == "wait_roles" then return false end
	if verdict ~= "apply" then Reject(teamId, st, "classify") return false end
	local kchain = type(team.log[x.ka]) == "table" and team.log[x.ka] or nil
	if not kchain then return false end
	for i = 1, x.n do
		if type(kchain[x.ks + i - 1]) ~= "table" then return false end   -- tail not held yet
	end
	st.verifying = true
	local cur = type(team.base) == "table" and team.base or nil
	local g
	Run(function(tick)
		local base, why = Decode(st.units, st, tick)
		if not base then return nil, why end
		local gerr
		g, gerr = AssembleHeld(team, op, tick)
		if not g then return nil, gerr end
		if not KeyEq(base.key, x.key) then return nil, "key" end
		if base.rv ~= g.head.rv then return nil, "rv" end
		for a, e in pairs(g.vv) do
			local o = base.vv[a]
			if not (o and o.s == e.s and o.h == e.h) then return nil, "base_vv" end
		end
		for a in pairs(base.vv) do
			if g.vv[a] == nil then return nil, "base_vv" end
		end
		tick()
		for p, b in pairs(base.bal) do
			local o = g.bal[p]
			if b.dkp ~= (o and o.dkp or 0) or b.lg ~= (o and o.lg or 0) or b.ls ~= (o and o.ls or 0) then return nil, "bal" end
		end
		for p, o in pairs(g.bal) do
			local b = base.bal[p]
			if not b and (o.dkp ~= 0 or o.lg ~= 0 or o.ls ~= 0) then return nil, "bal" end
		end
		if cur and IsKey(cur.key) and not Less(cur.key, base.key) then return nil, "stale" end
		local ok, perr = ProveChain(team, base, op, tick)
		if not ok then return nil, perr end
		return base
	end, function(base, why)
		if staged[teamId] ~= st then return end
		st.verifying = nil
		if not base then
			if why == "wait" then Probe("baseWait") return end       -- keep the stage; not a contradiction
			Reject(teamId, st, why or "verify")
			return
		end
		if PRM:ResolveTeam(teamId) ~= team then Reject(teamId, st, "moved") return end
		-- slot identities unchanged since the job began (ingest / prune may have run between slices)
		local same = team.log[cut.a] and team.log[cut.a][cut.s] == op
		for i = 1, x.n do
			if not (team.log[x.ka] and team.log[x.ka][x.ks + i - 1] == g.shards[i]) then same = false end
		end
		if not same or Ops():Classify(team, op) ~= "apply" then Probe("baseWait") return end
		local ok, why2 = Ops():AdoptBase(teamId, base, op)
		if ok then
			staged[teamId] = nil
			Probe("baseAdopted")
			PRM:Trace("compact: base adopted from %s", tostring(st.from))
		else
			Reject(teamId, st, why2 or "adopt")
		end
	end, function()
		if staged[teamId] == st then st.verifying = nil; Reject(teamId, st, "error") end
	end)
	return true
end

local HANDLERS = PRM.Shell.HANDLERS

HANDLERS.BASE = function(team, env, from)
	local teamId = env.t
	if not PRM.Trust:IsOfficerNow(team, from) then return false end
	local d = env.d
	if IsSecret(d) or type(d) ~= "table" then return false end
	if IsSecret(d.id) or IsSecret(d.pg) or IsSecret(d.more) or IsSecret(d.cut) or IsSecret(d.k) or IsSecret(d.u) then return false end
	if not (IsText(d.id, 64) and d.id ~= "" and IsInt(d.pg) and d.pg >= 1 and type(d.more) == "boolean"
		and CutRef(d.cut) and KRef(d.k)) then
		return false
	end
	if IsIgnored(teamId, from) then return false end
	if not Needed(teamId, team, d) then return false end    -- an overheard page I do not need
	local st = staged[teamId]
	if st and Now() - st.at > C().BASE_STAGE_TTL then Drop(teamId, "ttl"); st = nil end
	if st and (st.from ~= from or st.id ~= d.id) then
		if d.pg ~= 1 then return false end                  -- a page of another transfer: only a first page replaces
		staged[teamId] = nil
		st = nil
	end
	if st then
		if st.complete or d.pg ~= st.nextPg or not (st.cut.a == d.cut.a and st.cut.s == d.cut.s and st.cut.h == d.cut.h
			and st.k.a == d.k.a and st.k.s == d.k.s and st.k.h == d.k.h and st.k.n == d.k.n) then
			Reject(teamId, st, "sequence")
			return false
		end
	else
		if d.pg ~= 1 then return false end
		st = { from = from, id = d.id, nextPg = 1, units = {}, at = Now(), cut = { a = d.cut.a, s = d.cut.s, h = d.cut.h },
			k = { a = d.k.a, s = d.k.s, h = d.k.h, n = d.k.n } }
		staged[teamId] = st
		Expire(teamId, st)
	end
	if not PageOk(d.u) then Reject(teamId, st, "page") return false end
	if #st.units + #d.u > C().MAX_BASE_UNITS then Reject(teamId, st, "too_big") return false end
	for i = 1, #d.u do st.units[#st.units + 1] = d.u[i] end
	st.nextPg, st.at = st.nextPg + 1, Now()
	if not d.more then
		st.complete = true
		Probe("baseStaged")
	end
	PRM.SyncEngine:OnTransferPage(teamId, d.more)
	if st.complete then Compact:TryAdoptStaged(teamId) end
	return true
end

-- The BASE pages end where the BATCH tail of the same transfer begins (BASE's `more` stays true then).
local prevBatch = HANDLERS.BATCH
HANDLERS.BATCH = function(team, env, from, dist)
	local ok = prevBatch(team, env, from, dist)                  -- R-65G.4: mark complete only if the batch was accepted
	local st = staged[env.t]
	local d = env.d
	if ok and st and not st.complete and not IsSecret(from) and from == st.from and type(d) == "table"
		and not IsSecret(d.id) and not IsSecret(d.pg) and d.id == st.id and d.pg == st.nextPg then
		st.complete, st.at = true, Now()
		Probe("baseStaged")
	end
	return ok
end

-- Every ingest batch of the team may have brought the COMPACT and its group (the tail above the base).
local scheduleIngest = PRM.Ops.ScheduleIngest
function PRM.Ops:ScheduleIngest(teamId, ops, via, done)
	return scheduleIngest(self, teamId, ops, via, function(counts)
		if done then done(counts) end
		if staged[teamId] then
			local ok, err = pcall(Compact.TryAdoptStaged, Compact, teamId)
			if not ok and geterrorhandler then geterrorhandler()(err) end
		end
	end)
end
