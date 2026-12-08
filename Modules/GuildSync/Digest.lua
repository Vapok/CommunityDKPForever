--[[
	GuildSync balance digest v2 (AD-59 §3, CDKP-057 chunk 59A).
	Order-independent 2 x 26-bit modular checksum of the per-team DKPTable balances (hundredths).
	Drift detector only (references are officer-authored); NOT a cryptographic hash.
	Every reduction is math.fmod on non-negative operands < 2^53 (no `%`, no bit library): bit-identical on Lua 5.1 / LuaJIT.
	Session-only cache + validity record; asynchronous all-team job on CommDKP:Slice_Run (key "gsync.digest").
	Load order: after Journal.lua, before Trust.lua. No WoW API call at load time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.Digest = GS.Digest or {}
local D = GS.Digest

local fmod, floor = math.fmod, math.floor
local sbyte, sformat = string.byte, string.format
local P1, P2 = 67108859, 67108837        -- primes 2^26-5, 2^26-27
local B1, B2 = 1000003, 999983           -- primes < P
local LIMB = 16777216                    -- 2^24
local CAP = 4503599627370496             -- 2^52
D.VERSION, D.TAG = 2, "v2"
D.TTL = 600                              -- C.DIGEST_TTL (AD-59 §3.3)
D.SLICE_ROWS = 32                        -- Slice_Expired check granularity

D.stats = D.stats or { computed = 0 }    -- session-only test probe
D.gen = D.gen or {}                      -- [team] = invalidation generation
D.genAll = D.genAll or 0
D.cache = D.cache or {}                  -- [team] = validity record (§3.3)
D.waiters = D.waiters or {}

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Now()
	return GetTime and GetTime() or 0
end

-- v1 hundredths, clamped, finite
local function H(v)
	local n = floor((tonumber(v) or 0) * 100 + 0.5)
	if n ~= n then return 0 end
	if n > CAP then n = CAP elseif n < -CAP then n = -CAP end
	return n
end

-- RowHash(player, dkp, gained, spent) -> r1, r2
local function RowHash(player, dkp, gained, spent)
	local h1, h2 = 0, 0
	h1 = fmod(h1 * B1 + 257, P1); h2 = fmod(h2 * B2 + 257, P2)
	for i = 1, #player do
		local v = sbyte(player, i) + 1
		h1 = fmod(h1 * B1 + v, P1); h2 = fmod(h2 * B2 + v, P2)
	end
	h1 = fmod(h1 * B1, P1); h2 = fmod(h2 * B2, P2)       -- feed(0)
	local vals = { H(dkp), H(gained), H(spent) }
	for i = 1, 3 do
		local n = vals[i]
		local neg = n < 0
		local a = neg and -n or n
		local hi = floor(a / LIMB)
		local lo = a - hi * LIMB
		local sign = neg and 3 or 1
		h1 = fmod(h1 * B1 + sign, P1); h2 = fmod(h2 * B2 + sign, P2)
		h1 = fmod(h1 * B1 + hi, P1); h2 = fmod(h2 * B2 + hi, P2)
		h1 = fmod(h1 * B1 + lo, P1); h2 = fmod(h2 * B2 + lo, P2)
	end
	return fmod(h1 * h1 + h2, P1), fmod(h2 * h2 + h1, P2)
end

function D.IsDigest(v)
	return type(v) == "string" and #v == 16 and v:match("^v2[0-9a-f]+$") ~= nil
end

function D.NewAcc()
	return { s1 = 0, s2 = 0, n = 0 }
end

function D.AddRow(acc, row)
	if type(row) ~= "table" then return end
	local p = row.player
	if type(p) ~= "string" or IsSecret(p) then return end
	local r1, r2 = RowHash(p, row.dkp, row.lifetime_gained, row.lifetime_spent)
	acc.s1 = fmod(acc.s1 + r1, P1)
	acc.s2 = fmod(acc.s2 + r2, P2)
	acc.n = acc.n + 1
end

function D.Finish(acc)
	local f1 = fmod(acc.s1 * B1 + acc.n, P1)
	local f2 = fmod(acc.s2 * B2 + acc.n, P2)
	return "v2" .. sformat("%07x%07x", f1, f2)
end

function D.RowsDigest(rows)
	local acc = D.NewAcc()
	if type(rows) == "table" then
		for i = 1, #rows do D.AddRow(acc, rows[i]) end
	end
	D.stats.computed = D.stats.computed + 1
	return D.Finish(acc)
end

-- Team keys, same set as v1 (tostring of GetGuildTeamList()[i][1]).
function D.TeamList()
	return GS.GM(function()
		local out = {}
		for _, team in ipairs(CommDKP:GetGuildTeamList()) do out[#out + 1] = tostring(team[1]) end
		return out
	end)()
end

local function GetRows(team)
	return GS.GM(function() return CommDKP:GetTable(CommDKP_DKPTable, true, team) end)()
end

------------------------------------------------
-- Invalidation + cache (§3.3)
------------------------------------------------
function D.Invalidate(team)
	team = tostring(team)
	D.gen[team] = (D.gen[team] or 0) + 1
end

function D.InvalidateAll()
	D.genAll = D.genAll + 1
end

local function Valid(team, e, rows)
	if not e then return false end
	if e.gen ~= (D.gen[team] or 0) or e.genAll ~= D.genAll then return false end
	if e.rows ~= rows then return false end
	local n = type(rows) == "table" and #rows or 0
	if e.n ~= n then return false end
	if type(rows) == "table" and (e.first ~= rows[1] or e.last ~= rows[n]) then return false end
	if e.rev ~= CommDKP:GetTableKeyRev() then return false end
	if Now() - e.at >= D.TTL then return false end
	return true
end

local function Store(team, v, rows)
	local n = type(rows) == "table" and #rows or 0
	D.cache[team] = {
		v = v, gen = D.gen[team] or 0, genAll = D.genAll,
		rows = rows, n = n, first = type(rows) == "table" and rows[1] or nil, last = type(rows) == "table" and rows[n] or nil,
		rev = CommDKP:GetTableKeyRev(), at = Now(),
	}
end

function D.Cached(team)
	team = tostring(team)
	local e = D.cache[team]
	if not e then return nil end
	if Valid(team, e, GetRows(team)) then return e.v end
	return nil
end

-- Synchronous, uncached, all teams. Tests and diagnostics only (J:LocalDigest).
function D.ComputeAllSync()
	return GS.GM(function()
		local dg = {}
		for _, team in ipairs(D.TeamList()) do
			dg[team] = D.RowsDigest(CommDKP:GetTable(CommDKP_DKPTable, true, team))
		end
		return dg
	end)()
end

------------------------------------------------
-- Asynchronous all-team job (§3.2)
------------------------------------------------
local function ResetTeam(st)
	st.rows, st.n, st.row, st.acc, st.started = nil, 0, 1, nil, false
end

local function Deliver()
	local st = D.active
	D.active = nil
	local ws = D.waiters
	D.waiters = {}
	if not st then return end
	for i = 1, #ws do
		local ok, err = pcall(ws[i], st.result)
		if not ok and geterrorhandler then geterrorhandler()(err) end
	end
end

local function Step(job, deadline)
	local st = job.state
	if not st.sync then
		local A, E = GS.Adapter, GS.Engine
		if (A and (A.applyPending or 0) > 0) or (E and (E.ingestPending or 0) > 0)
			or (InCombatLockdown and InCombatLockdown()) then
			return false                       -- data in flux / combat: no work this tick
		end
	end
	while st.ti <= #st.teams do
		local team = st.teams[st.ti]
		local rows = GetRows(team)
		local cached = (not st.fresh) and D.cache[team]
		if cached and Valid(team, cached, rows) then
			st.result[team] = cached.v
			st.ti = st.ti + 1; ResetTeam(st)
		else
			local n = type(rows) == "table" and #rows or 0
			local gen = D.gen[team] or 0
			if not st.started or st.rowsRef ~= rows or st.n ~= n or st.gen0 ~= gen or st.genAll0 ~= D.genAll then
				st.started, st.rowsRef, st.n, st.row, st.acc = true, rows, n, 1, D.NewAcc()
				st.gen0, st.genAll0 = gen, D.genAll
			end
			local i, acc, cnt = st.row, st.acc, 0
			while i <= n do
				D.AddRow(acc, rows[i])
				i = i + 1; cnt = cnt + 1
				if cnt >= D.SLICE_ROWS then
					cnt = 0
					if i <= n and CommDKP:Slice_Expired(deadline) then st.row = i; return false end
				end
			end
			local v = D.Finish(acc)
			D.stats.computed = D.stats.computed + 1
			Store(team, v, rows)
			st.result[team] = v
			st.ti = st.ti + 1; ResetTeam(st)
			if st.ti <= #st.teams and CommDKP:Slice_Expired(deadline) then return false end
		end
	end
	return true
end

-- cb(dg) with dg = { [team] = "v2..." }. Returns false (no-op) in combat; true otherwise.
function D.Request(cb, opts)
	if InCombatLockdown and InCombatLockdown() then return false end
	opts = opts or {}
	D.waiters[#D.waiters + 1] = cb
	local st = D.active
	if st then
		if opts.fresh and not st.fresh then            -- restart as a fresh job
			st.fresh, st.ti, st.result = true, 1, {}
			ResetTeam(st)
		end
		return true
	end
	st = { teams = D.TeamList(), ti = 1, result = {}, fresh = opts.fresh and true or false, sync = not CommDKP.Slice_Run }
	ResetTeam(st)
	D.active = st
	if CommDKP.Slice_Run then
		CommDKP:Slice_Run("gsync.digest", GS.GM(Step), {
			state = st, immediate = true, onDone = Deliver,
			onError = function() D.active = nil; D.waiters = {} end,
		})
	else
		Step({ state = st }, math.huge)
		Deliver()
	end
	return true
end
