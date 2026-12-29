--[[
	Guild Guest Pass pull (AD-91 §5.4, §5.5, CDKP-091 chunk 91-16). Guest side: asks pinned officers one at a time,
	stages the sections received (persisted in __guest.stage, so a /reload keeps them), swaps them in one frame and
	accepts REV. Silence, busy, unhealthy, unknown and nopass never remove anything.
	FIN ends a transfer. Frames onDone is not used: a framed control message can end a stream during a transfer.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local Guest = CommDKP.Guest
local Store, Snap, Wire = Guest.Store, Guest.Snap, Guest.Wire

Guest.Pull = Guest.Pull or {}
local Pull = Guest.Pull

Pull.PROBE = 15                  -- seconds for an officer's first answer
Pull.STALL = 300                 -- seconds without a frame mid-transfer (the officer pauses in combat and auctions)
Pull.COOLDOWN = 30               -- shared by Sync Now and Request Sync
Pull.BACKOFF = { 300, 900, 1800, 3600 }
Pull.LOGIN_DELAY = 8
Pull.SEND_RETRIES = 10
Pull.MAX_FRAGS = 64              -- pieces of one row above a page
Pull.HEARD = 600                 -- seconds an officer counts as heard

local MANUAL = { manual = true, request = true }
local OUTCOME = { unreachable = "NO_OFFICER", cut = "CUT_OFF" }
local BACKED_OFF = { view = true, retry = true }     -- every other trigger brings something new

local round                      -- the one running pull
local queue = {}                 -- { { gid, reason, officer } }
local heard = {}                 -- [lower(name)] = GetTime()
local status = {}                -- [gid] = { state, fails, nextAt, retry, outcome, outcomeAt }
local behind = {}                -- [gid] = true: an officer offered newer data and no round has completed since
local missed, present = {}, {}
local subscribers, notices = {}, {}
local manualAt, noticeOwed

local function Secret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Full(name)
	local n = name and PRM.Store.CanonicalName(name)
	if n and PRM.Store.IsFullName(n) and not n:find("|", 1, true) then return n end
	return nil
end

local function Label(v)
	if type(v) == "string" and v ~= "" and #v <= 64 and not v:find("|", 1, true) then return v end
end

local function Safe(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then geterrorhandler()(err) end
end

local function Status(gid)
	local s = status[gid]
	if not s then
		s = { fails = 0 }
		status[gid] = s
	end
	return s
end

local function Notify(gid)
	for _, fn in ipairs(subscribers) do Safe(fn, gid) end
end

-- this character's Pass for gid, the team record and the character state; nil when not held
local function Held(gid)
	if not (gid and Store:Held(gid)) then return nil end
	local c = Store:Char()
	return c.pass[gid], Store:GetTeam(gid), c
end

local function Pinned(pass, name)
	local lower = name:lower()
	for n in pairs(pass.pin or {}) do
		if n:lower() == lower then return n end
	end
	return nil
end

------------------------------------------------
-- staging: __guest.stage[gid] = { got = { [id] = { sum, rows } } }
------------------------------------------------
local function Root()
	local root = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__guest")
	return type(root) == "table" and root or nil
end

local function Staged(gid, create)
	local root = Root()
	if not root or Store.readOnly then return nil end
	if type(root.stage) ~= "table" then
		if not create then return nil end
		root.stage = {}
	end
	local s = root.stage[gid]
	if type(s) ~= "table" or type(s.got) ~= "table" then
		if not create then return nil end
		s = { got = {} }
		root.stage[gid] = s
	end
	return s
end

local function ClearStage(gid)
	local root = Root()
	if root and not Store.readOnly and type(root.stage) == "table" then root.stage[gid] = nil end
end

-- The sums for HI: rec.sums plus the staged ones, so the officer does not resend what is staged. Returns them
-- and whether anything was overlaid. The usable staged section with the fewest rows stays out: with only FIN
-- lost the officer would say "same" and the stage would never be swapped. rec.sums is never written.
local function Resume(gid, sums)
	local held, usable = {}, {}
	for id, sum in pairs(sums or {}) do held[id] = sum end
	local stage = Staged(gid)
	for id, entry in pairs(stage and stage.got or {}) do
		if not (Snap.ParseId(id) and type(entry) == "table" and type(entry.sum) == "string"
			and type(entry.rows) == "table") then
			stage.got[id] = nil
		elseif entry.sum ~= held[id] then
			usable[id] = entry
		end
	end
	local out
	for _, id in ipairs(Snap.Order(usable)) do
		if not out or #usable[id].rows <= #usable[out].rows then out = id end
	end
	local overlaid = false
	for id, entry in pairs(usable) do
		if id ~= out then held[id], overlaid = entry.sum, true end
	end
	return held, overlaid
end

------------------------------------------------
-- candidates: last server, group members, heard this session, then by name. Pinned officers only.
------------------------------------------------
function Pull:Candidates(gid, first)
	local pass = Held(gid)
	if not pass then return {} end
	local list = {}
	for name in pairs(pass.pin or {}) do
		local rank = 4
		if first and name:lower() == first:lower() then rank = 0
		elseif name == pass.last then rank = 1
		elseif CommDKP:IsPlayerInGroup(name) then rank = 2
		elseif heard[name:lower()] then rank = 3 end
		list[#list + 1] = { name, rank }
	end
	table.sort(list, function(a, b)
		if a[2] ~= b[2] then return a[2] < b[2] end
		return a[1] < b[1]
	end)
	for i, e in ipairs(list) do list[i] = e[1] end
	return list
end

------------------------------------------------
-- rounds
------------------------------------------------
local TryNext, StartQueued

local function Close(r)
	if r.peer then PRM.Frames:Unexpect(r.peer, Wire.PREFIX) end
	r.peer, r.man, r.buf, r.frag, r.phase = nil, nil, nil, nil, nil
	r.try = r.try + 1                                 -- every pending timer of this try is now void
end

local function EndRound(r, state, delay)
	if round ~= r then return end
	Close(r)
	round = nil
	local s = Status(r.gid)
	s.state = state
	s.retry = (s.retry or 0) + 1
	if r.done then behind[r.gid] = nil end
	local outcome = MANUAL[r.reason] and (r.done and "UP_TO_DATE" or OUTCOME[state]) or nil
	if outcome then s.outcome, s.outcomeAt = outcome, GetTime() end
	if state then
		s.fails = s.fails + 1
		local wait = delay or Pull.BACKOFF[math.min(s.fails, #Pull.BACKOFF)]
		s.nextAt = GetTime() + wait
		local mine, gid = s.retry, r.gid
		C_Timer.After(wait, function()
			if Status(gid).retry == mine then Pull:Request(gid, "retry") end
		end)
		if MANUAL[r.reason] and state == "unreachable" then CommDKP:Print(core.L.GUEST_SYNC_UNREACHABLE) end
	else
		s.fails, s.nextAt = 0, nil
		missed[r.gid] = nil
	end
	Notify(r.gid)
	StartQueued()
end

-- A busy officer says how long to wait; that replaces the first backoff steps only.
local function Exhausted(r)
	local delay = r.busy and Status(r.gid).fails < 2 and r.busy + 1 or nil
	EndRound(r, r.received and "cut" or "unreachable", delay)
end

local function Watch(r)
	local try = r.try
	local function Check()
		if round ~= r or r.try ~= try then return end
		if CommDKP:IsMessagingRestricted() or (InCombatLockdown and InCombatLockdown()) then r.lastAt = GetTime() end
		local limit = r.phase == "recv" and Pull.STALL or Pull.PROBE
		local left = r.lastAt + limit - GetTime()
		if left <= 0 then return TryNext(r) end
		C_Timer.After(math.min(left, Pull.PROBE), Check)
	end
	C_Timer.After(Pull.PROBE, Check)
end

local function Progress(r)
	r.lastAt = GetTime()
	local try = r.try
	PRM.Frames:Expect(r.peer, Wire.PREFIX, { ttl = Pull.STALL, onProgress = function()
		if round == r and r.try == try then r.lastAt = GetTime() end
	end })
end

local function SendHI(r, try, count)
	if round ~= r or r.try ~= try then return end
	local pass, rec = Held(r.gid)
	if not pass then return EndRound(r) end
	local h = r.hi
	local ok, why = Wire:Send(r.peer, "HI", { g = pass.g, asL = rec.asL or 0, fmt = Snap.FMT, sums = h.sums,
		cut = h.cut, lo = h.lo, old = h.old, live = Guest.Live and 1 or nil }, { gk = rec.gk, idx = rec.idx })
	if ok then return end
	if why == "busy" and count < Pull.SEND_RETRIES then
		C_Timer.After(1, function() SendHI(r, try, count + 1) end)
	else
		TryNext(r)
	end
end

TryNext = function(r)
	if round ~= r then return end
	Close(r)
	local pass, rec = Held(r.gid)
	if not pass then return EndRound(r) end
	r.at = r.at + 1
	local name = r.list[r.at]
	if not name then return Exhausted(r) end
	if not Pinned(pass, name) then return TryNext(r) end
	r.peer, r.phase, r.buf = name, "probe", {}
	local held
	held, r.overlaid = Resume(r.gid, rec.sums)
	r.hi = Snap.HiSums(held, rec.floor)
	r.lastAt = GetTime()
	Status(r.gid).state = "probing"
	Watch(r)
	Notify(r.gid)
	SendHI(r, r.try, 0)
end

local function Start(gid, reason, officer)
	local list = Pull:Candidates(gid, officer)
	round = { gid = gid, reason = reason, list = list, at = 0, try = 0 }
	TryNext(round)
end

StartQueued = function()
	while not round and queue[1] do
		local q = table.remove(queue, 1)
		if Held(q.gid) then Start(q.gid, q.reason, q.officer) end
	end
end

-- reason: "grant" | "login" | "view" | "manual" | "request" | "raid" | "combat" | "retry".
-- true, or false + "unknown" | "not_ready" | "readonly" | "cooldown" (with the seconds left) | "backoff".
function Pull:Request(gid, reason, officer)
	if not Held(gid) then return false, "unknown" end
	if Store.readOnly then return false, "readonly" end
	if not Full(CommDKP:GetPlayerName()) then return false, "not_ready" end
	if MANUAL[reason] then
		local left = self:CooldownLeft()
		if left > 0 then return false, "cooldown", left end
		manualAt = GetTime()
		local s = Status(gid)
		s.outcome, s.outcomeAt = nil, nil
	elseif BACKED_OFF[reason] then
		local at = Status(gid).nextAt
		if at and GetTime() < at - 0.5 then return false, "backoff" end
	end
	-- a manual request takes over a running or queued round, and no later trigger takes it back
	if round and round.gid == gid then
		if MANUAL[reason] then round.reason = reason end
		return true
	end
	for _, q in ipairs(queue) do
		if q.gid == gid then
			if MANUAL[reason] or not MANUAL[q.reason] then q.reason = reason end
			q.officer = officer or q.officer
			return true
		end
	end
	queue[#queue + 1] = { gid = gid, reason = reason, officer = officer }
	StartQueued()
	return true
end

function Pull:CooldownLeft()
	local left = manualAt and manualAt + self.COOLDOWN - GetTime() or 0
	return left > 0 and math.ceil(left) or 0
end

-- "probing" | "receiving" | "unreachable" | "cut" | nil
function Pull:State(gid)
	local s = status[gid]
	return s and s.state or nil
end

-- The sync pip and Sync Now button of a Guest Team (PRM.TeamProviderSync, ContextBar). Reads only, never sends.
function Pull:UIState(gid)
	local manual, auto, officer = nil, false, nil
	if round and round.gid == gid then
		officer = round.peer
		if MANUAL[round.reason] then manual = "updating" else auto = round.phase == "recv" end
	end
	for _, q in ipairs(queue) do
		if q.gid == gid and MANUAL[q.reason] then manual = "updating" end
	end
	local s, pass, isHeard = status[gid], Held(gid), false
	for name in pairs(pass and pass.pin or {}) do
		local at = heard[name:lower()]
		isHeard = isHeard or (at ~= nil and GetTime() - at < Pull.HEARD)
	end
	return { manual = manual, auto = auto, officer = officer, outcome = s and s.outcome,
		outcomeAt = s and s.outcomeAt, cooldownLeft = self:CooldownLeft(), behind = behind[gid] == true,
		heard = isHeard }
end

function Pull:Subscribe(fn) subscribers[#subscribers + 1] = fn end

-- fn(note) out of combat, after a Guest Team was removed; the note stays in chars[me].note until a dialog clears it.
function Pull:OnNotice(fn) notices[#notices + 1] = fn end

function Pull:NoteHeard(name)
	local n = Full(name)
	if n then heard[n:lower()] = GetTime() end
end

function Pull:MarkMissed(gid) missed[gid] = true end

-- forgets the session state, as a /reload does
function Pull:Reset()
	if round then Close(round) end
	round, manualAt, noticeOwed = nil, nil, nil
	for i = #queue, 1, -1 do queue[i] = nil end
	for _, t in ipairs({ heard, status, behind, missed, present }) do
		for k in pairs(t) do t[k] = nil end
	end
end

------------------------------------------------
-- verify-then-swap
------------------------------------------------
local function Recopy(id, entry)
	local kind, week = Snap.ParseId(id)
	if not kind or type(entry) ~= "table" or type(entry.rows) ~= "table" then return nil end
	local out = {}
	for i = 1, #entry.rows do
		local row = Snap.CopyRow(kind, entry.rows[i])
		if not row or (week and Snap.Week(row.date) ~= week) then return nil end
		out[i] = row
	end
	return out
end

local function Overlaid(base, host)
	for k, v in pairs(host or {}) do base[k] = v end
	return base
end

local function Merged(kind, list, got, stale)
	local drop, weeks, changed = {}, {}, false
	for _, id in ipairs(stale) do
		if Snap.ParseId(id) == kind then drop[id], changed = true, true end
	end
	for id, rows in pairs(got) do
		if Snap.ParseId(id) == kind then drop[id], weeks[id], changed = true, rows, true end
	end
	if not changed then return list end
	for _, row in ipairs(list or {}) do
		local id = kind .. Snap.Week(row.date)
		if not drop[id] then
			weeks[id] = weeks[id] or {}
			table.insert(weeks[id], row)
		end
	end
	return Snap.History(kind, weeks, Snap.HIST_CAP)
end

local function PinFromOfficers(pass, rec)
	local pin = {}
	for _, o in ipairs(rec.off or {}) do
		local n = Full(o.n)
		if n then pin[n] = true end
	end
	if next(pin) then pass.pin = pin end
end

-- Builds every new table first and only then assigns, so a failure keeps the previous data.
local function Swap(gid, man, stage, ver)
	local pass, rec = Held(gid)
	local got = {}
	for id, entry in pairs(stage) do
		local rows = Recopy(id, entry)
		if not rows then return false end
		got[id] = rows
	end
	local stale = Snap.Stale(man.secs, rec.sums, man.floor)
	local set, mat = {}, {}

	local m = got.M and got.M[1]
	if m then
		local name = Label(m.team) or rec.meta.name
		local fresh = PRM.Store:SynthesizeTeamDB(name, CommDKP:InitializeCommDKPDB({}))
		set.name, set.guild = name, Label(m.guild) or rec.guild
		set.db = {}
		for _, k in ipairs({ "modes", "DKPBonus", "MinBidBySlot", "MaxBidBySlot" }) do
			set.db[k] = Overlaid(fresh[k] or {}, m[k])
		end
		set.info = { sched = m.sched, colors = m.colors }
	end
	if got.O then
		set.off, set.ranks = {}, {}
		for _, row in ipairs(got.O) do
			if row.n then
				local n = Full(row.n)
				if n then set.off[#set.off + 1] = { n = n, cl = row.cl, ri = row.ri } end
			elseif Label(row.rank) then
				set.ranks[row.ri] = row.rank
			end
		end
	end
	if got.P then mat.MinBids, mat.MaxBids = Snap.PriceTables(got.P) end
	if got.R then mat.DKPTable = got.R end
	mat.DKPHistory = Merged("H", rec.mat.DKPHistory["0"], got, stale)
	mat.Loot = Merged("L", rec.mat.Loot["0"], got, stale)

	local sums = {}
	for id, sum in pairs(rec.sums or {}) do sums[id] = sum end
	for _, id in ipairs(stale) do sums[id] = nil end
	for id in pairs(got) do sums[id] = man.secs[id].sum end

	-- assignment only from here on
	if set.name then
		rec.meta.name, rec.guild, rec.info = set.name, set.guild, set.info
		if rec.db.teams and rec.db.teams["0"] then rec.db.teams["0"].name = set.name end
		for k, v in pairs(set.db) do rec.db[k] = v end
	end
	if set.off then rec.off, rec.ranks = set.off, set.ranks end
	for name, t in pairs(mat) do rec.mat[name]["0"] = t end
	rec.sums, rec.floor, rec.asL = sums, man.floor, man.asL
	rec.asOf = man.asOf or rec.asOf
	rec.fmt = ver or Snap.FMT
	rec.newer = rec.fmt > Snap.FMT or nil
	PinFromOfficers(pass, rec)
	ClearStage(gid)

	CommDKP:Index_Touch(nil)
	Safe(PRM.RefreshTeamUI, PRM, gid)
	local overlay = PRM.CalendarOverlay
	if overlay and overlay.Refresh then Safe(overlay.Refresh, overlay) end
	return true
end

------------------------------------------------
-- receive
------------------------------------------------
-- The running round, when env is from the officer being asked and names its team.
local function Current(env, sender)
	local r = round
	if not (r and r.peer and CommDKP:SamePlayer(r.peer, sender)) then return nil end
	local pass, rec = Held(r.gid)
	if not (pass and Pinned(pass, sender)) then return nil end
	if env.gh ~= Wire.GuildHash(rec.gk) or env.t ~= rec.idx then return nil end
	return r, pass, rec
end

local function Receiving(r)
	r.phase = "recv"
	Progress(r)
	if Status(r.gid).state ~= "receiving" then
		Status(r.gid).state = "receiving"
		Notify(r.gid)
	end
end

local function OnHIA(env, sender)
	Pull:NoteHeard(sender)
	local r, pass, rec = Current(env, sender)
	if not r or r.phase ~= "probe" then return end
	local d = env.d
	r.ver = d.ver
	if d.st == "ok" then
		behind[r.gid] = true
		Receiving(r)
	elseif d.st == "same" then
		ClearStage(r.gid)
		if r.overlaid then                    -- not proof of up to date: ask this officer again with a plain HI
			r.at = r.at - 1
			return TryNext(r)
		end
		rec.fmt = d.ver or rec.fmt
		rec.newer = (rec.fmt or Snap.FMT) > Snap.FMT or nil
		pass.last = sender
		PinFromOfficers(pass, rec)
		r.done = true
		EndRound(r)
	else
		if type(d.busy) == "number" then r.busy = math.min(r.busy or d.busy, d.busy) end
		TryNext(r)
	end
end

local function OnMAN(env, sender)
	local r = Current(env, sender)
	if not r or (r.man and r.man.need) then return end
	Receiving(r)
	local d = env.d
	r.man = r.man or { secs = {} }
	for id, s in pairs(d.secs) do r.man.secs[id] = s end
	r.man.floor, r.man.asL, r.man.asOf, r.man.n = d.floor, d.asL, d.asOf, d.n
end

-- The manifest is whole at the first SEC or FIN: what the officer sends, and which staged sections still count.
-- nil unless its row counts add up to the officer's total: a lost MAN part must not read as removed weeks.
local function CloseManifest(r, rec)
	local man = r.man
	if not man then return nil end
	if not man.need then
		local rows = 0
		for _, e in pairs(man.secs) do rows = rows + e.rows end
		if rows ~= man.n then return nil end
		man.need = Snap.HiNeeds(man.secs, r.hi, man.floor)
		local stage = Staged(r.gid)
		for id, entry in pairs(stage and stage.got or {}) do
			local e = man.secs[id]
			if not e or type(entry) ~= "table" or entry.sum ~= e.sum or (rec.sums or {})[id] == e.sum then
				stage.got[id] = nil
			end
		end
	end
	return man
end

-- One piece of a row too large for a page. false when it does not follow the previous one; otherwise true, and
-- the row on the last piece. The pieces live in the round only, never in the stage.
local function Piece(r, d)
	local f = r.frag or { id = d.id, of = d.of, parts = {} }
	if type(d.frag) ~= "string" or type(f.of) ~= "number" or f.of > Pull.MAX_FRAGS or d.of ~= f.of
		or d.id ~= f.id or d.k ~= #f.parts + 1 or d.k > f.of then return false end
	f.parts[d.k] = d.frag
	if d.k < f.of then
		r.frag = f
		return true
	end
	r.frag = nil
	local ok, row = LibStub:GetLibrary("AceSerializer-3.0"):Deserialize(table.concat(f.parts))
	return true, ok and type(row) == "table" and row or nil
end

local function OnSEC(env, sender)
	local r, _, rec = Current(env, sender)
	if not r then return end
	Receiving(r)
	local man = CloseManifest(r, rec)
	local id = env.d.id
	local expect = man and man.secs[id]
	if not expect then return TryNext(r) end
	local rows = r.buf[id] or {}
	r.buf[id] = rows
	if env.d.frag ~= nil then
		local ok, row = Piece(r, env.d)
		if not ok then return TryNext(r) end
		rows[#rows + 1] = row
	elseif r.frag then
		return TryNext(r)                      -- a piece was lost
	else
		for i = 1, #env.d.rows do rows[#rows + 1] = env.d.rows[i] end
	end
	if #rows < expect.rows then return end
	r.buf[id] = nil
	local out = Snap.CheckSection(id, rows, expect)
	if not out then
		PRM:Trace("guest: section %s refused", id)
		return TryNext(r)
	end
	local stage = Staged(r.gid, true)
	if not stage then return EndRound(r) end
	stage.got[id] = { sum = expect.sum, rows = out }
	r.received = true
end

local function OnFIN(env, sender)
	local r, pass, rec = Current(env, sender)
	if not r then return end
	local man = CloseManifest(r, rec)
	if not man then
		r.received = true
		return TryNext(r)
	end
	local stage = Staged(r.gid, true)
	if not stage then return EndRound(r) end
	for _, id in ipairs(man.need) do
		local e = stage.got[id]
		if not (e and man.secs[id] and e.sum == man.secs[id].sum) then
			PRM:Trace("guest: transfer incomplete at %s", id)
			r.received = true
			return TryNext(r)
		end
	end
	if not Swap(r.gid, man, stage.got, r.ver) then
		ClearStage(r.gid)
		r.received = true
		return TryNext(r)
	end
	pass.last = sender
	r.done = true
	EndRound(r)
end

------------------------------------------------
-- §5.4: REV
------------------------------------------------
-- A group unit of that name whose guild is readable and is not the team's guild.
local function OtherGuild(sender, guild)
	if not (IsInGroup and IsInGroup()) then return false end
	local raid = IsInRaid()
	for i = 1, raid and 40 or 4 do
		local unit = (raid and "raid" or "party") .. i
		local ok, name = pcall(CommDKP.GetUnitFullName, CommDKP, unit)
		if ok and type(name) == "string" and not Secret(name) and CommDKP:SamePlayer(name, sender) then
			local g = GetGuildInfo(unit)
			return type(g) == "string" and not Secret(g) and g ~= "" and g ~= guild
		end
	end
	return false
end

local function ShowNotices()
	if InCombatLockdown and InCombatLockdown() then
		noticeOwed = true
		return
	end
	noticeOwed = nil
	local c = Store:Char()
	for _, note in ipairs(c and c.note or {}) do
		for _, fn in ipairs(notices) do Safe(fn, note) end
	end
end

local function Removal(gid, rec, c, why, sender)
	local team, guild = rec.meta.name, rec.guild
	-- the notice is written before the Wipe, so a /reload between the two still shows it
	c.note = c.note or {}
	c.note[#c.note + 1] = { k = why == "joined" and "joined" or "removed", team = team, guild = guild, by = sender }
	if not Store:Wipe(gid) then return end
	status[gid], behind[gid], missed[gid], present[gid] = nil, nil, nil, nil
	for i = #queue, 1, -1 do
		if queue[i].gid == gid then table.remove(queue, i) end
	end
	if why == "joined" then
		CommDKP:Print(core.L.GUEST_JOINED_TITLE:format(guild))
	else
		CommDKP:Print(core.L.GUEST_MSG_ENDED:format(team, guild))
	end
	if round and round.gid == gid then
		Close(round)
		round = nil
	end
	Notify(gid)
	ShowNotices()
	StartQueued()
end

local function OnREV(env, sender)
	Pull:NoteHeard(sender)
	local d = env.d
	local me = Full(CommDKP:GetPlayerName())
	if not me or d.n:lower() ~= me:lower() then return end
	for _, gid in ipairs(Store:ListHeld()) do
		local pass, rec, c = Held(gid)
		if pass and rec.idx == env.t and env.gh == Wire.GuildHash(rec.gk) then
			local newer
			if d.why == "roster" then newer = d.g > pass.g else newer = d.g == pass.g end
			if Store.readOnly or not Pinned(pass, sender) or not newer or OtherGuild(sender, rec.guild) then
				PRM:Trace("guest: REV ignored")
				return
			end
			return Removal(gid, rec, c, d.why, sender)
		end
	end
end

Wire:On("HIA", OnHIA)
Wire:On("MAN", OnMAN)
Wire:On("SEC", OnSEC)
Wire:On("FIN", OnFIN)
Wire:On("REV", OnREV)

Wire:OnOffline(function(name)
	local r = round
	if r and r.peer and type(name) == "string" and r.peer:lower() == name:lower() then TryNext(r) end
end)

PRM.TeamProviderSync = function(gid) return Pull:UIState(gid) end
PRM.TeamProviderSyncNow = function(gid) return Pull:Request(gid, "manual") end

------------------------------------------------
-- triggers (grant and Sync Now call Request from their own flows)
------------------------------------------------
local activate = PRM.TeamProviderActivate
PRM.TeamProviderActivate = function(gid, charKey)
	if activate then activate(gid, charKey) end
	if gid and Store:Held(gid) then C_Timer.After(0, function() Pull:Request(gid, "view") end) end
end

local function RequestAll(reason)
	for _, gid in ipairs(Store:ListHeld()) do Pull:Request(gid, reason) end
end

-- a raid starting with a pinned officer
local function CheckGroup()
	for _, gid in ipairs(Store:ListHeld()) do
		local pass = Held(gid)
		local with = false
		if pass and IsInRaid() then
			for name in pairs(pass.pin or {}) do
				with = with or CommDKP:IsPlayerInGroup(name) == true
			end
		end
		local was = present[gid]
		present[gid] = with or nil
		if with and not was then Pull:Request(gid, "raid") end
	end
end

local function CombatEnded()
	if noticeOwed then ShowNotices() end
	for gid in pairs(missed) do Pull:Request(gid, "combat") end
end

if CreateFrame and not Pull.frame then
	local f = CreateFrame("Frame")
	Pull.frame = f
	f:RegisterEvent("PLAYER_LOGIN")
	f:RegisterEvent("GROUP_ROSTER_UPDATE")
	f:RegisterEvent("PLAYER_REGEN_ENABLED")
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGIN" then
			C_Timer.After(Pull.LOGIN_DELAY, function()
				RequestAll("login")
				ShowNotices()
			end)
		elseif event == "GROUP_ROSTER_UPDATE" then
			Safe(CheckGroup)
		else
			Safe(CombatEnded)
		end
	end)
end
