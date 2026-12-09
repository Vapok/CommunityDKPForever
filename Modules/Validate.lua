local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

local ValInProgress = false

function CommDKP_TableCompare(t1,t2) 		-- compares two tables. returns true if all keys and values match
	local ty1 = type(t1)
	local ty2 = type(t2)

	if ty1 ~= ty2 then
		return false
	end

	if ty1 ~= 'table' and ty2 ~= 'table' then
		return t1 == t2
	end

	for k1,v1 in pairs(t1) do
		local v2 = t2[k1]
		if v2 == nil or not TableCompare(v1,v2) then
			return false
		end
	end
	for k2,v2 in pairs(t2) do
		local v1 = t1[k2]
		if v1 == nil or not TableCompare(v1,v2) then
			return false
		end
	end
	return true
end

-- AD-56 §9: frame-free, time-sliced Validate job (stages S1..S5 driven by Slice_Run).
local function dupKey(v)
	local t = type(v)
	if t == "string" or t == "number" then return string.lower(tostring(v)) end
	return nil
end

-- Ensures the job state holds the buckets captured once at job start (R-56.11).
local function vstate(job)
	local st = job.state
	if not st.loot then
		st.loot = CommDKP:GetTable(CommDKP_Loot, true)
		st.hist = CommDKP:GetTable(CommDKP_DKPHistory, true)
		st.dkpt = CommDKP:GetTable(CommDKP_DKPTable, true)
		st.archive = CommDKP:GetTable(CommDKP_Archive, true)
		st.rectified = 0
	end
	return st
end

-- Returns the per-stage cursor table, restarting it when the bucket changed between slices.
local function stageState(st, name, rows, init)
	local s = st[name]
	if s and (s.n ~= #rows or s.first ~= rows[1]) then s = nil end
	if not s then
		s = { n = #rows, first = rows[1], i = 1 }
		if init then init(s) end
		st[name] = s
	end
	return s
end

local function compact(rows, keep, n)
	local w = 0
	for r = 1, n do
		if keep[r] then
			w = w + 1
			if w ~= r then rows[w] = rows[r] end
		end
	end
	for r = w + 1, n do rows[r] = nil end
	return w
end

-- S1: Loot dedupe by index (single scan + one compaction)
function CommDKP:ValidateLootDedupe(job, deadline)
	local st = vstate(job)
	local rows = st.loot
	local s = stageState(st, "s1", rows, function(s) s.seen = {}; s.keep = {} end)
	local seen, keep, n, i, cnt = s.seen, s.keep, s.n, s.i, 0
	while i <= n do
		local k = dupKey(rows[i].index)
		if k == nil then keep[i] = true
		elseif seen[k] then keep[i] = false
		else seen[k] = true; keep[i] = true end
		i = i + 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
		end
	end
	local w = compact(rows, keep, n)
	CommDKP:Index_Touch(rows)
	CommDKP:Print("Loot Table Validated. "..(n - w).." entries deleted.")
	st.s1 = nil
	return true
end

-- S2: History dedupe + deletedby (pass A first-wins map, pass B drop + deletedby, one compaction)
function CommDKP:ValidateDKPHistory(job, deadline)
	local st = vstate(job)
	local rows = st.hist
	local s = stageState(st, "s2", rows, function(s) s.firstBy = {}; s.keep = {}; s.phase = "A"; s.deleted = 0 end)
	local firstBy, keep, n, i, cnt = s.firstBy, s.keep, s.n, s.i, 0
	if s.phase == "A" then
		while i <= n do
			local row = rows[i]
			local k = dupKey(row.index)
			if k ~= nil and firstBy[k] == nil then firstBy[k] = row end
			i = i + 1
			cnt = cnt + 1
			if cnt >= 32 then
				cnt = 0
				if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
			end
		end
		s.phase = "B"; i = 1; s.i = 1
	end
	while i <= n do
		local row = rows[i]
		local k = dupKey(row.index)
		if k ~= nil and firstBy[k] ~= row then
			keep[i] = false
			s.deleted = s.deleted + 1
		else
			keep[i] = true
			if row.deletes then
				local dk = dupKey(row.deletes)
				local t = dk and firstBy[dk]
				if t and not t.deletedby then t.deletedby = row.index end
			end
		end
		i = i + 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
		end
	end
	compact(rows, keep, n)
	CommDKP:Index_Touch(rows)
	CommDKP:Print("History Table Validated. "..s.deleted.." entries deleted.")
	st.s2 = nil
	return true
end

-- S3: temp table from loot
function CommDKP:ValidateDKPTable_Loot(job, deadline)
	local st = vstate(job)
	local rows = st.loot
	if not st.printed3 then
		st.printed3 = true
		CommDKP:Print("Building Validation Temp Table...")
	end
	local s = stageState(st, "s3", rows, function() st.temp, st.tempBy = {}, {} end)
	local temp, tempBy, n, i, cnt = st.temp, st.tempBy, s.n, s.i, 0
	while i <= n do
		local row = rows[i]
		local k = dupKey(row.player)
		local t = k and tempBy[k]
		local cost = tonumber(row.cost)
		if t then
			t.dkp = t.dkp + cost
			t.lifetime_spent = t.lifetime_spent + cost
		else
			t = { player = row.player, dkp = cost, lifetime_gained = 0, lifetime_spent = cost }
			temp[#temp + 1] = t
			if k then tempBy[k] = t end
		end
		i = i + 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
		end
	end
	st.s3 = nil
	return true
end

-- S4: temp table from history; (i, j) cursor spans slices
function CommDKP:ValidateDKPTable_DKP(job, deadline)
	local st = vstate(job)
	local rows = st.hist
	local s = st.s4
	if s and (s.n ~= #rows or s.first ~= rows[1]) then
		-- history changed under us: rebuild the temp table from loot, then redo this stage
		st.s4, st.s3, st.temp, st.tempBy = nil, nil, nil, nil
		st.stage = 3
		return false
	end
	if not s then s = { n = #rows, first = rows[1], i = 1, j = 1 }; st.s4 = s end
	local temp, tempBy, n, i, j, cnt = st.temp, st.tempBy, s.n, s.i, s.j, 0
	while i <= n do
		local row = rows[i]
		if not s.players then
			local players = { strsplit(",", strsub(row.players, 1, -2)) }
			local dkp = { strsplit(",", row.dkp) }
			if #dkp == 1 then
				for x = 1, #players do dkp[x] = tonumber(dkp[1]) end
			else
				for x = 1, #dkp do dkp[x] = tonumber(dkp[x]) end
			end
			s.players, s.dkp = players, dkp
			s.isDecay = strfind(row.dkp, "%-%d*%.?%d+%%") ~= nil
		end
		local players, dkp, isDecay = s.players, s.dkp, s.isDecay
		local deletes = row.deletes
		while j <= #players do
			local name = players[j]
			local d = tonumber(dkp[j])
			local k = dupKey(name)
			local t = k and tempBy[k]
			local gained = ((d > 0 and not deletes) or (d < 0 and deletes)) and not isDecay
			if t then
				t.dkp = t.dkp + d
				if gained then t.lifetime_gained = t.lifetime_gained + d end
			else
				t = { player = name, dkp = d, lifetime_gained = gained and d or 0, lifetime_spent = 0 }
				temp[#temp + 1] = t
				if k then tempBy[k] = t end
			end
			j = j + 1
			cnt = cnt + 1
			if cnt >= 32 then
				cnt = 0
				if CommDKP:Slice_Expired(deadline) then s.i, s.j = i, j; return false end
			end
		end
		s.players, s.dkp, s.isDecay = nil, nil, nil
		i = i + 1
		j = 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i, s.j = i, 1; return false end
		end
	end
	st.s4 = nil
	CommDKP:Print("Validation Temp Table built.")
	return true
end

-- S5: compare temp totals against the profiles and fix mismatches
function CommDKP:ValidateDKPTable_Final(job, deadline)
	local st = vstate(job)
	local temp, dkpt, archive = st.temp, st.dkpt, st.archive
	local s = st.s5
	if not s then
		s = { i = 1 }
		st.s5 = s
		CommDKP:Print("Validating Profiles...")
	end
	local n, i, cnt = #temp, s.i, 0
	local rounding = core.DB.modes.rounding
	while i <= n do
		local t = temp[i]
		local flag = false
		local row = CommDKP:Index_FindRowCI(dkpt, "player", t.player)
		if row then
			local a = archive[t.player]
			if a then
				t.dkp = t.dkp + tonumber(a.dkp)
				t.lifetime_gained = t.lifetime_gained + tonumber(a.lifetime_gained)
				t.lifetime_spent = t.lifetime_spent + tonumber(a.lifetime_spent)
			end
			if CommDKP_round(tonumber(t.dkp), rounding) ~= CommDKP_round(tonumber(row.dkp), rounding) then
				row.dkp = tonumber(t.dkp)
				flag = true
			end
			if CommDKP_round(tonumber(t.lifetime_gained), rounding) ~= CommDKP_round(tonumber(row.lifetime_gained), rounding) then
				row.lifetime_gained = tonumber(t.lifetime_gained)
				flag = true
			end
			if CommDKP_round(tonumber(t.lifetime_spent), rounding) ~= CommDKP_round(tonumber(row.lifetime_spent), rounding) then
				row.lifetime_spent = tonumber(t.lifetime_spent)
				flag = true
			end
		end
		if flag then
			st.rectified = st.rectified + 1
			CommDKP:Print("DKP Profile for "..t.player.." adjusted.")
		end
		i = i + 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
		end
	end
	if st.rectified == 0 then
		CommDKP:Print(L["VALIDATIONCOMPLETE1"])
	else
		CommDKP:Print(string.format(L["VALIDATIONCOMPLETE2"], st.rectified))
	end
	ValInProgress = false
	table.wipe(temp)
	CommDKP:FilterDKPTable(core.currentSort, "reset")
	st.s5 = nil
	return true
end

local STAGES = {
	"ValidateLootDedupe", "ValidateDKPHistory", "ValidateDKPTable_Loot",
	"ValidateDKPTable_DKP", "ValidateDKPTable_Final",
}

local function validateStep(job, deadline)
	local st = vstate(job)
	st.stage = st.stage or 1
	while st.stage <= #STAGES do
		local done = CommDKP[STAGES[st.stage]](CommDKP, job, deadline)
		if done then
			st.stage = st.stage + 1
		elseif CommDKP:Slice_Expired(deadline) then
			return false
		end
	end
	return true
end

function CommDKP:ValidateLootTable()  -- validation starts here
	if CommDKP.PRM and CommDKP.PRM:IsPRMContext() then CommDKP:Print(L["VALIDATEGMONLY"]) return end
	if ValInProgress then
		CommDKP:Print(L["VALIDATEINPROG"])
		return
	end
	ValInProgress = true
	CommDKP:Print(L["VALIDATINGTABLES"])
	CommDKP:Slice_Run("validate", validateStep, {
		immediate = false,
		state = {},
		onError = function() ValInProgress = false end,
	})
end
