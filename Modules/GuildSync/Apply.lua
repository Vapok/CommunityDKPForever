--[[
	GuildSync direct appliers (AD-58 §3, CDKP-056 chunk 58A).
	Applies verified journal ops straight to the indexed tables. Mirrors the 12 legacy officer handlers of
	comm.lua (frozen in tests/fixtures/ad58_legacy_apply_ref.lua) without their per-op sort / filter / refresh work.

	Rules (I-58.2 .. I-58.6):
	  * No Table_Search, no upper-casing, no pairs/ipairs over a DKPTable / DKPHistory / Loot bucket.
	  * Every insert calls Index_NoteInsert, every removal Index_NoteRemove. Index_Touch is never called.
	  * Every applier works on Copy(x.d) / Copy(x.tl): journal ops are hashed and never mutated or aliased.
	  * No UI call. Appliers only set ctx.dirty flags; the Adapter's FlushRefresh repaints (AD-58 §5).
	Headless-loadable: no WoW API is called at load and no frame is created.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.Apply = GS.Apply or {}
local P = GS.Apply

local function Copy(v)
	return GS.Journal.Copy(v)
end

local function Dirty(ctx)
	local d = ctx.dirty
	if not d then d = {}; ctx.dirty = d end
	return d
end

-------------------------------------------------
-- 3.1 Batch context
-------------------------------------------------
-- ctx = { rev = CommDKP:GetTableKeyRev(), B = {}, dirty = {} }
function P.Buckets(ctx, team)
	team = tostring(team)
	local rev = CommDKP:GetTableKeyRev()
	if ctx.rev ~= rev then ctx.B = {}; ctx.rev = rev end
	local B = ctx.B
	if not B then B = {}; ctx.B = B end
	local b = B[team]
	if not b then
		local rows, loot, hist = CommDKP:GetTeamBuckets(team)
		b = { team = team, rows = rows, loot = loot, hist = hist }
		B[team] = b
	end
	return b
end

-- archive / profiles / standby are fetched lazily on first use (I-58.5)
local function Archive(b)
	local t = b.archive
	if not t then t = CommDKP:GetTable(CommDKP_Archive, true, b.team); b.archive = t end
	return t
end
local function Profiles(b)
	local t = b.profiles
	if not t then t = CommDKP:GetTable(CommDKP_Profiles, true, b.team); b.profiles = t end
	return t
end
local function Standby(b)
	local t = b.standby
	if not t then t = CommDKP:GetTable(CommDKP_Standby, true, b.team); b.standby = t end
	return t
end

-- Legacy predicate "archive[name] == nil or archive[name].deleted ~= true"
local function NotArchivedDeleted(b, name)
	local a = Archive(b)[name]
	return a == nil or a.deleted ~= true
end

-------------------------------------------------
-- 3.3 CreateRow: the indexed CommDKP_Profile_Create (Sync.lua @ 2a3d349)
-------------------------------------------------
function P.CreateRow(ctx, team, player, dkp, gained, spent)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	dkp, gained, spent = dkp or 0, gained or 0, spent or 0
	player = CommDKP:NormalizeName(player) or player

	local row
	local graph = false

	-- Guild branch
	local e = IsInGuild() and CommDKP:GuildRoster_Lookup(player)
	if e then
		local n, cls = GetGuildRosterInfo(e.rosterIndex)
		cls = select(11, GetGuildRosterInfo(e.rosterIndex))
		if not CommDKP:SamePlayer(CommDKP:StripRealm(n), player) then   -- stale snapshot: refresh once, retry once
			CommDKP:GuildRoster_Invalidate("apply", true)
			e = CommDKP:GuildRoster_Lookup(player)
			n, cls = nil, nil
			if e then n = GetGuildRosterInfo(e.rosterIndex); cls = select(11, GetGuildRosterInfo(e.rosterIndex)) end
		end
		if e and CommDKP:SamePlayer(CommDKP:StripRealm(n), player) then
			row = { player = player, lifetime_spent = spent, lifetime_gained = gained, class = cls, dkp = dkp, rank = 10,
				spec = L["NOSPECREPORTED"], role = L["NOROLEDETECTED"], rankName = "None", previous_dkp = 0, version = "Unknown", }
			graph = true
		end
	end

	-- Group branch (the caller already proved the case-insensitive roster miss)
	if not row and (IsInRaid() or IsInGroup()) then
		local inRaid = IsInRaid()
		local count = inRaid and (GetNumGroupMembers() or 0) or (GetNumSubgroupMembers() or 0)
		for i = 1, count do
			local tempName, tempClass
			if inRaid then
				tempName = GetRaidRosterInfo(i)
				tempClass = select(6, GetRaidRosterInfo(i))
			else
				tempName = CommDKP:GetUnitFullName("party" .. i)
				tempClass = tempName and select(2, UnitClass("party" .. i)) or nil
			end
			tempName = CommDKP:StripRealm(tempName)
			if tempName and CommDKP:SamePlayer(tempName, player) then
				row = { player = player, class = tempClass, dkp = dkp, previous_dkp = 0, lifetime_gained = gained, lifetime_spent = spent,
					rank = 10, rankName = "None", spec = L["NOSPECREPORTED"], role = L["NOROLEDETECTED"], version = "Unknown", }
				graph = true
				break
			end
		end
	end

	-- Plain literal
	if not row then
		row = { player = player, class = "NONE", dkp = dkp, previous_dkp = 0, lifetime_gained = gained, lifetime_spent = spent,
			rank = 10, rankName = "None", spec = L["NOSPECREPORTED"], role = L["NOROLEDETECTED"], version = "Unknown", }
	end

	CommDKP:HydratePlayerRow(row)
	local rows = b.rows
	tinsert(rows, row)
	CommDKP:Index_NoteInsert(rows, row)
	dirty.roster = true
	if graph then dirty.classGraph = true end
	return row
end

-------------------------------------------------
-- 3.2 Appliers: P[kind](P, ctx, x, op)
-------------------------------------------------
function P.AWARD(self, ctx, x, op)
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	if CommDKP:Index_FindByIndex(b.hist, d.index) then return end
	local players = { strsplit(",", strsub(d.players, 1, -2)) }
	local amt = tonumber(d.dkp)
	local pos = CommDKP:History_InsertPos(b.hist, d.date)   -- AD-61: live ops land at 1, catch-up ops sorted
	tinsert(b.hist, pos, d)
	CommDKP:Index_NoteInsert(b.hist, d, pos)
	for i = 1, #players do
		local name = players[i]
		local row = CommDKP:Index_FindRowCI(b.rows, "player", name)
		if row then
			row.dkp = row.dkp + amt
			if amt > 0 then row.lifetime_gained = row.lifetime_gained + amt end
		elseif NotArchivedDeleted(b, name) then
			P.CreateRow(ctx, team, name, amt, amt, nil)
		end
	end
	dirty.dkpHist, dirty.roster, dirty.pip = true, true, true
end

function P.DECAY(self, ctx, x, op)
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	if CommDKP:Index_FindByIndex(b.hist, d.index) then return end
	local players = { strsplit(",", strsub(d.players, 1, -2)) }
	local dkp = { strsplit(",", d.dkp) }
	local pos = CommDKP:History_InsertPos(b.hist, d.date)   -- AD-61: live ops land at 1, catch-up ops sorted
	tinsert(b.hist, pos, d)
	CommDKP:Index_NoteInsert(b.hist, d, pos)
	for i = 1, #players do
		local name = players[i]
		local row = CommDKP:Index_FindRowCI(b.rows, "player", name)
		if row then
			row.dkp = row.dkp + tonumber(dkp[i])
		elseif NotArchivedDeleted(b, name) then
			P.CreateRow(ctx, team, name, tonumber(dkp[i]), nil, nil)
		end
	end
	dirty.dkpHist, dirty.roster, dirty.pip = true, true, true
end

-- Refund / charge the looter of a loot row (shared by LOOT and DEL_LOOT, which apply the same effect)
local function ApplyLootCost(ctx, b, team, d)
	local row = CommDKP:Index_FindRowCI(b.rows, "player", d.player)
	if row then
		row.dkp = row.dkp + d.cost
		row.lifetime_spent = row.lifetime_spent + d.cost
	elseif NotArchivedDeleted(b, d.player) then
		P.CreateRow(ctx, team, d.player, d.cost, 0, d.cost)
	end
end

-- AD-84 D-84.7 / AD-86 D-86.10: a zero-cost +1 or Loot Council row never touches (or creates) a DKP row
local function ZeroNonDKP(d)
	return (tonumber(d.cost) or 0) == 0 and (d.p1c ~= nil or d.p1e ~= nil or d.lcr ~= nil)
end

function P.LOOT(self, ctx, x, op)
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	if CommDKP:Index_FindByIndex(b.loot, d.index) then return end
	if not ZeroNonDKP(d) then ApplyLootCost(ctx, b, team, d) end
	local pos = CommDKP:History_InsertPos(b.loot, d.date)   -- AD-61: live ops land at 1, catch-up ops sorted
	tinsert(b.loot, pos, d)
	CommDKP:Index_NoteInsert(b.loot, d, pos)
	dirty.loot, dirty.roster, dirty.pip = true, true, true
end

-- D-58.4: the loot table is newest-first; find the first position whose date is older than d.date (binary search)
local function SortedPos(loot, date)
	local key = tonumber(date) or -1
	local lo, hi = 1, #loot + 1
	while lo < hi do
		local mid = math.floor((lo + hi) / 2)
		if (tonumber(loot[mid].date) or -1) < key then hi = mid else lo = mid + 1 end
	end
	return lo
end

function P.DEL_LOOT(self, ctx, x, op)
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	if CommDKP:Index_FindByIndex(b.loot, d.index) then return end
	local t = CommDKP:Index_FindByIndex(b.loot, d.deletes)
	if t then t.deletedby = d.index end
	if not ZeroNonDKP(d) then ApplyLootCost(ctx, b, team, d) end
	local pos = SortedPos(b.loot, d.date)
	tinsert(b.loot, pos, d)
	CommDKP:Index_NoteInsert(b.loot, d, pos)
	dirty.loot, dirty.roster, dirty.pip = true, true, true
end

function P.DEL_HIST(self, ctx, x, op)
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	if CommDKP:Index_FindByIndex(b.hist, d.index) then return end
	local t = CommDKP:Index_FindByIndex(b.hist, d.deletes)    -- before the player loop, as legacy does
	local players = { strsplit(",", strsub(d.players, 1, -2)) }
	local perc = strfind(d.dkp, "%-%d*%.?%d+%%") ~= nil
	if perc then
		local dkp = { strsplit(",", d.dkp) }
		for i = 1, #players do
			local name = players[i]
			local row = CommDKP:Index_FindRowCI(b.rows, "player", name)
			if row then
				row.dkp = row.dkp + tonumber(dkp[i])
			elseif NotArchivedDeleted(b, name) then
				P.CreateRow(ctx, team, name, tonumber(dkp[i]), nil, nil)
			end
		end
	else
		local amt = tonumber(d.dkp)
		for i = 1, #players do
			local name = players[i]
			local row = CommDKP:Index_FindRowCI(b.rows, "player", name)
			if row then
				row.dkp = row.dkp + amt
				if amt < 0 then row.lifetime_gained = row.lifetime_gained + amt end
			elseif NotArchivedDeleted(b, name) then
				P.CreateRow(ctx, team, name, amt, (amt < 0) and amt or 0, nil)
			end
		end
	end
	if t then t.deletedby = d.index end
	local pos = CommDKP:History_InsertPos(b.hist, d.date)   -- AD-61: live ops land at 1, catch-up ops sorted
	tinsert(b.hist, pos, d)
	CommDKP:Index_NoteInsert(b.hist, d, pos)
	dirty.dkpHist, dirty.roster, dirty.pip = true, true, true
end

function P.ROSTER_ADD(self, ctx, x, op)
	if CommDKP:IsSelf(op.a) and not (ctx.replayOps and ctx.replayOps[op]) then return end
	local d = Copy(x.d)
	core.LastOfficerSender = op.a
	CommDKP:AddEntitiesToDKPTable(d, x.tt, { quiet = true, dirty = Dirty(ctx) })
end

function P.ROSTER_DEL(self, ctx, x, op)
	if CommDKP:IsSelf(op.a) and not (ctx.replayOps and ctx.replayOps[op]) then return end
	local d = Copy(x.d)
	local team = tostring(x.ct)
	local b = P.Buckets(ctx, team)
	local dirty = Dirty(ctx)
	local rows = b.rows
	local numPlayers = 0
	local removedUsers = ""
	for i = 1, #d do
		local e = d[i]
		local row, pos = CommDKP:Index_FindRow(rows, "player", e.player, true)
		if not row then
			row = CommDKP:Index_FindRowCI(rows, "player", e.player)
			if row then pos = select(2, CommDKP:Index_FindRow(rows, "player", row.player, true)) end
		end
		if row and e.deleted and e.deleted ~= "Recovered" then
			if e.edited == nil then e.edited = time() end
			local arch = Archive(b)
			local a = arch[e.player]
			if (a and e.deleted) or (a and a.edited < e.edited) or (not a) then
				local function val(k) return tonumber(e[k]) or tonumber(row[k]) or 0 end
				if not a then
					arch[e.player] = { dkp = val("dkp"), lifetime_spent = val("lifetime_spent"), lifetime_gained = val("lifetime_gained"),
						deleted = e.deleted, edited = e.edited }
				else
					a.deleted = e.deleted
					a.edited = e.edited
					a.dkp, a.lifetime_spent, a.lifetime_gained = val("dkp"), val("lifetime_spent"), val("lifetime_gained")
				end
				local c = CommDKP:GetCColors(row.class)      -- D-58.5: local, not a global
				if i == 1 then
					removedUsers = "|c" .. c.hex .. row.player .. "|r"
				else
					removedUsers = removedUsers .. ", |c" .. c.hex .. row.player .. "|r"
				end
				numPlayers = numPlayers + 1
				if pos then
					tremove(rows, pos)
					CommDKP:Index_NoteRemove(rows, row)
				end
				Profiles(b)[e.player] = nil
				local sb = Standby(b)
				local s, spos = CommDKP:Index_FindRow(sb, "player", e.player, true)
				if not s then
					s = CommDKP:Index_FindRowCI(sb, "player", e.player)
					if s then spos = select(2, CommDKP:Index_FindRow(sb, "player", s.player, true)) end
				end
				if s and spos then
					tremove(sb, spos)
					CommDKP:Index_NoteRemove(sb, s)
				end
			end
		elseif not row and e.deleted == "Recovered" then
			local a = Archive(b)[e.player]
			if a and (a.edited == nil or a.edited < e.edited) then
				P.CreateRow(ctx, team, e.player, nil, nil, nil)
				a.deleted = "Recovered"
				a.edited = e.edited
			end
		end
	end
	if numPlayers > 0 then
		CommDKP:Print("[" .. CommDKP:GetTeamName(team) .. "] " .. "Removed " .. numPlayers .. " player(s): " .. removedUsers)
		dirty.roster = true
	end
end

function P.SET_MODES(self, ctx, x, op)
	local d = Copy(x.d)
	local RR = CommDKP.RollRules
	local cur = core.DB.modes
	if (cur.mode ~= d[1].mode) or (cur.MaxBehavior ~= d[1].MaxBehavior)
		or (RR and RR.BidStyle(cur) ~= RR.BidStyle(d[1])) then
		CommDKP:Print(L["RECOMMENDRELOAD"])
	end
	core.DB.modes = d[1]
	core.DB.DKPBonus = d[2]
	core.DB.raiders = d[3]
	local dirty = Dirty(ctx)
	dirty.options, dirty.modes = true, true
end

-- Upsert `list` ({ { team, items }, ... }) into the MinBids / MaxBids buckets.
local function UpsertMin(list)
	for _, bidInfo in ipairs(list) do
		local bidTeam = type(bidInfo) == "table" and bidInfo[1] or nil
		local bidItems = type(bidInfo) == "table" and bidInfo[2] or nil
		if (type(bidTeam) == "string" or type(bidTeam) == "number") and type(bidItems) == "table" then
			local dest = CommDKP:GetTable(CommDKP_MinBids, true, tostring(bidTeam))
			for k, v in pairs(bidItems) do   -- a payload, not a bucket
				local id = type(v) == "table" and (v.itemID or (type(k) == "string" and k or nil)) or nil
				if id ~= nil then
					id = tostring(id)
					local row = dest[id]
					if type(row) == "table" then
						row.minbid = v.minbid
						if v.link ~= nil then row.link = v.link end
						if v.icon ~= nil then row.icon = v.icon end
					else
						dest[id] = v
					end
				end
			end
		end
	end
end

local function UpsertMax(list)
	for _, bidInfo in ipairs(list) do
		local bidTeam = type(bidInfo) == "table" and bidInfo[1] or nil
		local bidItems = type(bidInfo) == "table" and bidInfo[2] or nil
		if (type(bidTeam) == "string" or type(bidTeam) == "number") and type(bidItems) == "table" then
			local dest = CommDKP:GetTable(CommDKP_MaxBids, true, tostring(bidTeam))
			for _, v in pairs(bidItems) do   -- a payload, not a bucket
				if type(v) == "table" and v.item ~= nil then
					local hit = CommDKP:Index_FindRowCI(dest, "item", v.item)   -- D-58.6: field-scoped
					if hit then
						hit.maxbid = v.maxbid
					else
						tinsert(dest, v)
						CommDKP:Index_NoteInsert(dest, v)
					end
				end
			end
		end
	end
end

function P.SET_MIN(self, ctx, x, op)
	local d = Copy(x.d)
	if type(d) ~= "table" then return end
	core.DB.MinBidBySlot = d[1]
	if type(d[2]) == "table" then UpsertMin(d[2]) end
	Dirty(ctx).options = true
end

function P.SET_MAX(self, ctx, x, op)
	local d = Copy(x.d)
	if type(d) ~= "table" then return end
	core.DB.MaxBidBySlot = d[1]
	if type(d[2]) == "table" then UpsertMax(d[2]) end
	Dirty(ctx).options = true
end

-- PRICES: x.g == "min" | "max"; x.d is the filtered { team, items } list (slots unchanged)
function P.PRICES(self, ctx, x, op)
	local d = Copy(x.d)
	if type(d) ~= "table" then return end
	if x.g == "max" then UpsertMax(d) else UpsertMin(d) end
	Dirty(ctx).options = true
end

function P.PRICE(self, ctx, x, op)
	local d = Copy(x.d)
	if type(d) ~= "table" or not d.link then return end
	local itemID = select(5, CommDKP:ParseItemLink(d.link))
	itemID = itemID or (d.itemID and tostring(d.itemID))
	if not itemID then return end
	CommDKP:GetTable(CommDKP_MinBids, true, tostring(x.ct))[itemID] = d
	Dirty(ctx).prices = true
end

function P.TEAMS(self, ctx, x, op)
	CommDKP:GetTable(CommDKP_DB, false).teams = Copy(x.tl)
	Dirty(ctx).teams = true
end

-- AD-77 §2.5: the per-team LWW register is the store (J:SetLWW runs right after in ApplyOne); the applier only flags
-- the dirty set. Never writes teams[idx].info and never touches P.TEAMS' whole-table replace.
function P.TEAM_INFO(self, ctx, x, op)
	Dirty(ctx).teamInfo = true
end

-- AD-86 §3.2: same shape as TEAM_INFO. The "lcm:*" register is written by ApplyOne; no DKP table is touched.
function P.LC_MEMBER(self, ctx, x, op)
	Dirty(ctx).teamInfo = true
end

-------------------------------------------------
-- 4.3 Large unit helper (used by the Adapter's slice queue)
-------------------------------------------------
local LARGE_PLAYERS = 200
P.LARGE_PLAYERS = LARGE_PLAYERS

function P.IsLargeUnit(op)
	if type(op) ~= "table" then return false end
	local x = op.x
	local k = (op.k == "IMPORT" and type(x) == "table") and x.ik or op.k
	if k == "ROSTER_ADD" or k == "ROSTER_DEL" then return true end
	if k == "AWARD" or k == "DECAY" then
		local s = type(x) == "table" and type(x.d) == "table" and x.d.players
		if type(s) == "string" then
			return select(2, s:gsub(",", "")) > LARGE_PLAYERS
		end
	end
	return false
end
