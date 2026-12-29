--[[
	Guild Guest Pass officer replication and health (AD-91 §3, §5.3, CDKP-091 chunk 91-07).
	Two extra CDKPF-GSync envelope kinds, GUILD only, officer to officer: GPH (a checksum of every record) and
	GPS (records). v2.0.x has no handler for either and drops them. Nothing here is a journal op, and nothing
	enters the digest or a snapshot section. Sends go through Engine:Send (CommGate-wrapped).
	Jitter is hashed, never math.random: no shared PRNG draw.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local GS = CommDKP.GuildSync
local E = GS.Engine
local Pass = CommDKP.Guest.Pass

CommDKP.Guest.PassSync = CommDKP.Guest.PassSync or {}
local PS = CommDKP.Guest.PassSync

PS.C = {
	LOGIN_DELAY = 10, LOGIN_JITTER = 5, LOGIN_RETRIES = 6,
	HEAD_INTERVAL = 60,
	FULL_JITTER_MIN = 1, FULL_JITTER_MAX = 6, FULL_INTERVAL = 120, ANSWERED_TTL = 600,
	PAGE_RECORDS = 40, MAX_INBOUND_RECORDS = 40,
	SETTLE = 30, HEALTH_RETRY = 60,
	TOMBSTONE_KINDS = { "p", "q" },
}
local C = PS.C
local SEP = "\31"

PS.peers = PS.peers or {}        -- officers heard with gp = 1 this session
local answered = {}              -- sender -> { pair, at }: one full send per distinct mismatch
local behind = {}                -- sender -> time: we may lack its records until then
local known                      -- key -> line of what has been sent or received; nil until the baseline
local knownGuild
local pruned = {}                -- team idx -> true (once per session)
local startedAt, compared = nil, false
local lastHeadAt, lastFullAt = -1000, -1000
local headTimer, fullToken, fullPending = false, 0, false

E.PRIO.GPH, E.PRIO.GPS = "NORMAL", "NORMAL"
E.DROP.GPH = true                -- GPS is deferred by CommGate

local function After(sec, fn) C_Timer.After(sec, GS.GM(fn)) end

local function Officer()
	return core.Initialized and core.IsOfficer == true and Pass:Ready() == true
end

local function Jitter(tag)       -- [0, 1)
	local me = CommDKP.PRM.Store.CanonicalName(CommDKP:GetPlayerName()) or ""
	return (tonumber(CommDKP.PRM.Hash.H32_SHA(me .. tag .. tostring(GetTime())), 16) or 0) / 4294967296
end

------------------------------------------------
-- records and checksum
------------------------------------------------
local function Bucket()
	local root = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__gpass")
	local gk = GS.Journal:Key()
	local b = gk and type(root) == "table" and type(root.host) == "table" and root.host[gk]
	return type(b) == "table" and b or nil
end

local P_FIELDS = { "t", "st", "g", "L", "a", "ts", "cl", "by", "why", "hg", "eg", "jg" }
local Q_FIELDS = { "t", "st", "g", "L", "a", "ts", "cl", "gn", "r" }

local function Line(fields, r, head)
	local out = { head }
	for _, f in ipairs(fields) do out[#out + 1] = tostring(r[f]) end
	return table.concat(out, SEP)
end

-- Every record as { kind, key, line, rec }, sorted by key. A code that lost a race travels as a code record
-- with a later L than the winner, so a receiver only aliases it.
local function Records()
	local out, b = {}, Bucket()
	if not b then return out end
	local function add(kind, key, line, rec) out[#out + 1] = { kind = kind, key = key, line = line, rec = rec } end
	for kind, fields in pairs({ p = P_FIELDS, q = Q_FIELDS }) do
		for k, r in pairs(b[kind] or {}) do
			local key = kind .. SEP .. k
			add(kind, key, Line(fields, r, key), r)
		end
	end
	for idx, r in pairs(b.c or {}) do
		local key = "c" .. SEP .. idx
		add("c", key, Line({ "tok", "L", "a" }, r, key), { t = idx, tok = r.tok, L = r.L, a = r.a })
	end
	for tok, idx in pairs(b.alias or {}) do
		local win = b.c and b.c[idx]
		if win and win.tok ~= tok then
			local key = "d" .. SEP .. tok          -- "d" sorts after "c": the winner is sent first
			add("c", key, key .. SEP .. idx, { t = idx, tok = tok, L = win.L + 1, a = win.a })
		end
	end
	table.sort(out, function(x, y) return x.key < y.key end)
	return out
end

-- 16-hex sum of all records, stamps included (ticket §5.3 Q-E). Returns sum, count.
local function Sum(list)
	list = list or Records()
	local lines = {}
	for i, r in ipairs(list) do lines[i] = r.line end
	return CommDKP.PRM.Hash.H64(table.concat(lines, "\30")), #list
end

local SumGM = GS.GM(Sum)
function PS:Sum() return (SumGM()) end

------------------------------------------------
-- send
------------------------------------------------
-- Returns false when a page could not be queued.
local function SendRecords(list, full, prio)
	for i = 1, #list, C.PAGE_RECORDS do
		local d = { p = {}, q = {}, c = {}, f = full and 1 or nil }
		for k = i, math.min(#list, i + C.PAGE_RECORDS - 1) do
			local t = d[list[k].kind]
			t[#t + 1] = list[k].rec
		end
		if not E:Send("GPS", d, prio) then return false end
	end
	return true
end

local function SendHead(prio)
	local s, n = Sum()
	local b = Bucket()
	local ok, why = E:Send("GPH", { gp = 1, n = n, s = s, L = b and b.maxL or 0 }, prio)
	if ok then lastHeadAt = GetTime() end
	return ok, why
end

-- At most one HEAD per HEAD_INTERVAL after changes; a lockdown drop is tried again.
local function ScheduleHead()
	if headTimer then return end
	headTimer = true
	After(math.max(1, C.HEAD_INTERVAL - (GetTime() - lastHeadAt)), function()
		headTimer = false
		if not Officer() then return end
		local ok, why = SendHead()
		if not ok and why == "dropped_lockdown" then
			lastHeadAt = GetTime()
			ScheduleHead()
		end
	end)
end

local function ScheduleFull(sender, pair)
	if fullPending then return end
	fullPending = true
	fullToken = fullToken + 1
	local token = fullToken
	local wait = C.FULL_JITTER_MIN + (C.FULL_JITTER_MAX - C.FULL_JITTER_MIN) * Jitter("full")
	wait = math.max(wait, C.FULL_INTERVAL - (GetTime() - lastFullAt))
	After(wait, function()
		if token ~= fullToken then return end      -- another officer sent first
		fullPending = false
		if not Officer() then return end
		local list = Records()
		if #list > 0 then
			if not SendRecords(list, true, "BULK") then return end
			lastFullAt = GetTime()
		end
		answered[sender] = { pair = pair, at = GetTime() }
		-- our own sum follows on the same priority, so the receiver can tell whether it holds more than we do
		SendHead("BULK")
	end)
end

------------------------------------------------
-- local changes
------------------------------------------------
local function Baseline()
	local gk = GS.Journal:Key()
	if known and knownGuild == gk then return false end
	known, knownGuild = {}, gk
	for _, r in ipairs(Records()) do known[r.key] = r.line end
	return true
end

local OnChange = GS.GM(function()
	if not Officer() then return end
	if Baseline() then return ScheduleHead() end      -- nothing to diff against: the checksum reconciles
	local changed = {}
	for _, r in ipairs(Records()) do
		if known[r.key] ~= r.line then
			known[r.key] = r.line
			changed[#changed + 1] = r
		end
	end
	if #changed == 0 then return end
	SendRecords(changed, false, "NORMAL")
	ScheduleHead()
end)

Pass:Subscribe(OnChange)

------------------------------------------------
-- receive
------------------------------------------------
local function FromOfficer(sender)
	return core.IsOfficer == true and GS.Trust:IsOfficer(sender) and Pass:Ready() == true
end

E.H.GPH = function(_, d, sender)
	if type(d) ~= "table" or d.gp ~= 1 or type(d.s) ~= "string" or not FromOfficer(sender) then return end
	PS.peers[sender] = true
	E.peers[sender] = E.peers[sender] or { at = GetTime() }
	E.peers[sender].gp = 1
	compared = true
	local mine = Sum()
	if mine == d.s then
		answered[sender], behind[sender] = nil, nil
		return
	end
	local pair, prev = mine .. d.s, answered[sender]
	if prev and prev.pair == pair and GetTime() - prev.at < C.ANSWERED_TTL then return end      -- cannot converge
	behind[sender] = GetTime() + C.SETTLE
	ScheduleFull(sender, pair)
end

E.H.GPS = function(_, d, sender)
	if type(d) ~= "table" or not FromOfficer(sender) then return end
	if d.f == 1 then
		behind[sender] = GetTime() + C.SETTLE
		if fullPending then fullPending, fullToken = false, fullToken + 1 end
	end
	Baseline()
	local got, n = {}, 0
	for _, kind in ipairs({ "p", "q", "c" }) do
		for _, rec in ipairs(type(d[kind]) == "table" and d[kind] or {}) do
			n = n + 1
			if n > C.MAX_INBOUND_RECORDS then break end
			if Pass:Merge(rec, kind) then
				if kind == "c" then
					got["c" .. SEP .. rec.t], got["d" .. SEP .. rec.tok] = true, true
				else
					local name = CommDKP.PRM.Store.CanonicalName(rec.n)
					got[kind .. SEP .. rec.t .. SEP .. name:lower()] = true
				end
			end
		end
	end
	if next(got) == nil then return end
	for _, r in ipairs(Records()) do
		if got[r.key] then known[r.key] = r.line end      -- never echoed back
	end
end

-- Engine replaces E.peers[canon] on every HEAD: put the capability flag back.
local head = E.H.HEAD
E.H.HEAD = function(self, d, sender, ...)
	if PS.peers[sender] and E.peers[sender] then E.peers[sender].gp = 1 end
	return head(self, d, sender, ...)
end

function PS:HasPass(name) return PS.peers[name] == true end

------------------------------------------------
-- §5.3 health
------------------------------------------------
local function HasRow(idx)
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true, idx)
	return type(rows) == "table" and #rows > 0
end

-- Everything in §5.3 that does not depend on the team.
local function CommonHealth()
	if not Officer() then return false end
	local J = GS.Journal
	if not J:Ready() or J.readOnly then return false end
	local st = J:Get()
	if st.div ~= nil or J:QCount() ~= 0 or J:HasGap() then return false end
	if (E:Missing()) ~= 0 then return false end
	local R = CommDKP:GuildRoster_Get()
	if not (R.built and R.count > 0) then return false end
	for _, untilAt in pairs(behind) do
		if untilAt > GetTime() then return false end
	end
	if compared then return true end
	return startedAt ~= nil and GetTime() - startedAt >= C.SETTLE and next(PS.peers) == nil
end

local function RecordTeams()
	local b, set = Bucket(), {}
	for _, kind in ipairs(C.TOMBSTONE_KINDS) do
		for _, r in pairs(b and b[kind] or {}) do set[r.t] = true end
	end
	return set
end

-- §2.1: Prune(idx) once per session, at the team's first pass with a roster to check against.
local function PruneTeams()
	for idx in pairs(RecordTeams()) do
		if not pruned[idx] and HasRow(idx) then
			pruned[idx] = true
			Pass:Prune(idx)
		end
	end
end

local function Healthy(idx)
	if not CommonHealth() then return false end
	PruneTeams()
	if idx ~= nil then return HasRow(tostring(idx)) end
	-- no team named: every team holding records needs its roster
	local teams = RecordTeams()
	if next(teams) == nil then return HasRow(CommDKP:GetCurrentTeamIndex()) end
	for t in pairs(teams) do
		if not HasRow(t) then return false end
	end
	return true
end

local HealthyGM = GS.GM(Healthy)
function Pass:Healthy(idx) return HealthyGM(idx) end

------------------------------------------------
-- login
------------------------------------------------
local function LoginHead(tries)
	if Officer() then
		Baseline()
		local ok, why = SendHead()
		if ok or why ~= "dropped_lockdown" then return end
	end
	if tries < C.LOGIN_RETRIES then
		After(C.LOGIN_DELAY, function() LoginHead(tries + 1) end)
	end
end

local function HealthTick(tries)
	if CommonHealth() then return PruneTeams() end
	-- a plain member gives up; an officer keeps trying until the first pass
	if core.IsOfficer == true or tries < C.LOGIN_RETRIES then
		After(C.HEALTH_RETRY, function() HealthTick(tries + 1) end)
	end
end

if CreateFrame and not PS.frame then
	local f = CreateFrame("Frame")
	PS.frame = f
	f:RegisterEvent("PLAYER_ENTERING_WORLD")
	f:SetScript("OnEvent", GS.GM(function()
		if startedAt then return end
		startedAt = GetTime()
		After(2, function() if Officer() then Baseline() end end)
		After(C.LOGIN_DELAY + C.LOGIN_JITTER * Jitter("login"), function() LoginHead(0) end)
		After(C.SETTLE + 1, function() HealthTick(0) end)
	end))
end
