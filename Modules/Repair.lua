local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

local ValInProgress = false

-- AD-56 §10: frame-free, time-sliced Repair job (stages R1..R4 driven by Slice_Run).
local function dupKey(v)
	local t = type(v)
	if t == "string" or t == "number" then return string.lower(tostring(v)) end
	return nil
end

local NILLOOT = {}   -- sentinel key for rows whose `loot` is nil (legacy compared with raw ==)
local DECAY = "%-%d*%.?%d+%%"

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

local function addTemp(st, player, dkp, gained, spent)
	local t = { player = player, dkp = dkp, lifetime_gained = gained, lifetime_spent = spent }
	st.temp[#st.temp + 1] = t
	local k = dupKey(player)
	if k then st.tempBy[k] = t end
	return t
end

-- R1: Loot single pass + one compaction
local function stageLoot(st, deadline)
	local rows = st.loot
	local s = st.r1
	if not s then
		s = { i = 1, n = #rows, first = rows[1], cbase = #st.consolidated, keep = {}, seen = {} }
		st.r1 = s
	elseif #rows ~= s.n or rows[1] ~= s.first then		-- B-1: bucket mutated between slices: restart (row edits are idempotent)
		for c = #st.consolidated, s.cbase + 1, -1 do st.consolidated[c] = nil end
		s.i, s.n, s.first, s.keep, s.seen = 1, #rows, rows[1], {}, {}
	end
	local keep, seen, n, i, cnt = s.keep, s.seen, s.n, s.i, 0
	local consolidated, officer = st.consolidated, st.officer
	while i <= n do
		local row = rows[i]
		local dk = dupKey(row.date)
		if row.deletedby or row.deletes then
			keep[i] = false
		else
			local lk = row.loot
			if lk == nil then lk = NILLOOT end
			local sd = dk and seen[dk]
			if sd and sd[lk] then
				keep[i] = false
			else
				row.index = officer.."-"..row.date
				if tonumber(row.cost) > 0 then
					row.cost = tonumber(row.cost) * -1
				end
				consolidated[#consolidated + 1] = row
				if dk then
					if not sd then sd = {}; seen[dk] = sd end
					sd[lk] = true
				end
				keep[i] = true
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
	st.r1 = nil
	return true
end

-- R2: History single pass + one compaction
local function stageHistory(st, deadline)
	local rows = st.hist
	local s = st.r2
	if not s then
		s = { i = 1, n = #rows, first = rows[1], cbase = #st.consolidated, keep = {}, seen = {}, deleted = 0 }
		st.r2 = s
	elseif #rows ~= s.n or rows[1] ~= s.first then		-- B-1: bucket mutated between slices: restart
		for c = #st.consolidated, s.cbase + 1, -1 do st.consolidated[c] = nil end
		s.i, s.n, s.first, s.keep, s.seen, s.deleted = 1, #rows, rows[1], {}, {}, 0
	end
	local keep, seen, n, i, cnt = s.keep, s.seen, s.n, s.i, 0
	local consolidated, officer = st.consolidated, st.officer
	while i <= n do
		local row = rows[i]
		local dk = dupKey(row.date)
		if dk and seen[dk] then
			keep[i] = false
			s.deleted = s.deleted + 1
		elseif row.deletes or row.deletedby or row.reason == "Migration Correction" then
			keep[i] = false
		else
			row.index = officer.."-"..row.date
			if not strfind(row.dkp, DECAY) then
				row.dkp = tonumber(row.dkp)
			end
			consolidated[#consolidated + 1] = row
			if dk then seen[dk] = true end
			keep[i] = true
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
	st.r2 = nil
	return true
end

-- R3: Consolidate (sorted oldest -> newest) into the temp table
local function stageConsolidate(st, deadline)
	local consolidated = st.consolidated
	local s = st.r3
	if not s then
		table.sort(consolidated, function(a, b) return a["date"] < b["date"] end)
		local byDate = {}
		local hist = st.hist
		for x = 1, #hist do
			local k = dupKey(hist[x].date)
			if k and byDate[k] == nil then byDate[k] = hist[x] end
		end
		s = { i = 1, byDate = byDate }
		st.r3 = s
	end
	local byDate, i, cnt = s.byDate, s.i, 0
	local n = #consolidated
	local tempBy = st.tempBy
	local rounding = core.DB.modes.rounding
	while i <= n do
		local row = consolidated[i]
		if row.loot then
			local k = dupKey(row.player)
			local t = k and tempBy[k]
			local cost = tonumber(row.cost)
			if t then
				t.dkp = t.dkp + cost
				t.lifetime_spent = t.lifetime_spent + cost
			else
				addTemp(st, row.player, cost, 0, cost)
			end
		elseif row.reason then
			local players = { strsplit(",", strsub(row.players, 1, -2)) }
			local f1, f2 = strfind(row.dkp, DECAY)
			if f1 then -- is a decay, calculate new values
				local pb, db = {}, {}
				local value = tonumber(strsub(row.dkp, f1 + 1, f2 - 1)) / 100
				for j = 1, #players do
					local t = tempBy[dupKey(players[j])]
					if t and t.dkp > 0 then
						local deduction = t.dkp * -value
						deduction = CommDKP_round(deduction, rounding)
						t.dkp = t.dkp + deduction
						pb[#pb + 1] = players[j]..","
						db[#db + 1] = deduction..","
					else
						pb[#pb + 1] = players[j]..","
						db[#db + 1] = "0,"
						if not t then addTemp(st, players[j], 0, 0, 0) end
					end
				end
				local perc = value * 100
				local entry = byDate[dupKey(row.date)]
				if entry then
					entry.players = table.concat(pb)
					entry.dkp = table.concat(db).."-"..perc.."%"
				end
			else
				local dkp = tonumber(row.dkp)
				for j = 1, #players do
					local t = tempBy[dupKey(players[j])]
					if t then
						t.dkp = t.dkp + dkp
						t.lifetime_gained = t.lifetime_gained + dkp
					elseif dkp > 0 then
						addTemp(st, players[j], dkp, dkp, 0)
					else
						addTemp(st, players[j], dkp, 0, 0)
					end
				end
			end
		end
		i = i + 1
		cnt = cnt + 1
		if cnt >= 32 then
			cnt = 0
			if i <= n and CommDKP:Slice_Expired(deadline) then s.i = i; return false end
		end
	end
	st.r3 = nil
	return true
end

-- R4: Finalize (one frame)
local function stageFinalize(st)
	local dkpt, hist, loot, archive = st.dkpt, st.hist, st.loot, st.archive
	local temp, tempBy = st.temp, st.tempBy
	local rounding = core.DB.modes.rounding
	if st.keepDKP then
		-- Create new DKPHistory entry compensating for difference between history and DKPTable
		local pb, db = {}, {}
		for i = 1, #dkpt do
			local row = dkpt[i]
			local t = tempBy[dupKey(row.player)]
			if t and row.dkp ~= t.dkp then
				local val = row.dkp - t.dkp
				val = CommDKP_round(val, rounding)
				pb[#pb + 1] = row.player..","
				db[#db + 1] = val..","
			end
		end
		if #db > 0 and #pb > 0 then
			local insert = {
				players = table.concat(pb),
				index 	= CommDKP:GetPlayerName().."-"..(time()-10),
				dkp 	= table.concat(db).."-1%",
				date 	= time(),
				reason	= "Migration Correction",
				hidden	= true,
			}
			table.insert(hist, insert)
		end
	else
		for i = 1, #dkpt do
			local row = dkpt[i]
			local t = tempBy[dupKey(row.player)]
			if t then
				row.dkp = t.dkp
				row.lifetime_spent = t.lifetime_spent
				row.lifetime_gained = t.lifetime_gained
			end
		end
	end

	local curTime = time();
	for i = 1, #temp do 	-- finds who had history but was deleted; adds them to archive if so
		local p = temp[i].player
		if not CommDKP:Index_FindRowCI(dkpt, "player", p) then
			archive[p] = { dkp=0, lifetime_spent=0, lifetime_gained=0, deleted=true, edited=curTime }
		end
	end

	table.sort(loot, function(a,b) return a["date"] > b["date"] end)
	table.sort(hist, function(a,b) return a["date"] > b["date"] end)
	if hist[1] then hist.seed = hist[1].index end
	if loot[1] then loot.seed = loot[1].index end
	CommDKP:Index_Touch(hist)
	CommDKP:Index_Touch(loot)
	CommDKP:FilterDKPTable(core.currentSort, "reset")
	ValInProgress = false
	CommDKP:Print(L["REPAIRCOMP"])
	return true
end

local function repairStep(job, deadline)
	local st = job.state
	st.stage = st.stage or 1
	while st.stage <= 4 do
		local done
		if st.stage == 1 then done = stageLoot(st, deadline)
		elseif st.stage == 2 then done = stageHistory(st, deadline)
		elseif st.stage == 3 then done = stageConsolidate(st, deadline)
		else done = stageFinalize(st) end
		if done then
			st.stage = st.stage + 1
		elseif CommDKP:Slice_Expired(deadline) then
			return false
		end
	end
	return true
end

function CommDKP:RepairTables(keepDKP)  -- Repair starts
	if CommDKP.PRM and CommDKP.PRM:IsPRMContext() then CommDKP:Print(L["VALIDATEGMONLY"]) return end
	if ValInProgress then
		CommDKP:Print(L["VALIDATEINPROG"])
		return
	end

	ValInProgress = true

	CommDKP:Print(L["REPAIRSTART"])

	if keepDKP then
		CommDKP:Print("Keep DKP: true")
	else
		CommDKP:Print("Keep DKP: false")
	end

	-- R-56.13: fresh job state per run; R-56.11: buckets captured once at start
	local state = {
		keepDKP = keepDKP and true or false,
		officer = CommDKP:GetPlayerName(),
		loot = CommDKP:GetTable(CommDKP_Loot, true),
		hist = CommDKP:GetTable(CommDKP_DKPHistory, true),
		dkpt = CommDKP:GetTable(CommDKP_DKPTable, true),
		archive = CommDKP:GetTable(CommDKP_Archive, true),
		consolidated = {},
		temp = {},
		tempBy = {},
	}
	CommDKP:Slice_Run("repair", repairStep, {
		immediate = false,
		state = state,
		onError = function() ValInProgress = false end,
	})
end
