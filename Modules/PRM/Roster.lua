------------------------------------------------
-- CDKP-037 (AD-43 §2): the shared Community Team roster API.
-- Every roster change is an authored op (PRM.Ops:Append) sent to the team (PRM.Wire:Send "OP"); the materialized
-- tables are only read here. The whisper ring is session memory: never saved, never sent.
------------------------------------------------
local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L or {}
local W = CommDKP.Widgets

PRM.Roster = PRM.Roster or {}
local Roster = PRM.Roster

Roster.FLAG_ADDON = "addon"
Roster.FLAG_BID = "bid"

-- UX §15.4 glyph cells; a key somebody else defined is left alone
for key, cell in pairs({ bidwave = 6, check = 7, clock = 8, warning = 12 }) do
	if rawget(W.GLYPH, key) == nil then W.GLYPH[key] = cell end
end

local BUCKET = "0"
local WHISPER_RING = 20
local SUGGEST_MAX = 3
local MARK_RETRY = { 15, 30, 60 } -- AD-71 §4.3: seconds before each retry of a gated marker

local whispers = {}               -- unique canonical names, newest first

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

-- The canonical full name, or nil (secret, unreadable or not "First Last").
local function FullName(name)
	if IsSecret(name) then return nil end
	local n = PRM.Store.CanonicalName(name)
	if n and PRM.Store.IsFullName(n) then return n end
	return nil
end

-- The Join.ClassHint rule: a class token, or nil.
local function ClassToken(cl)
	if IsSecret(cl) or type(cl) ~= "string" or #cl > 12 or not cl:match("^[A-Z]+$") then return nil end
	if type(RAID_CLASS_COLORS) == "table" and not RAID_CLASS_COLORS[cl] then return nil end
	return cl
end

local function UnitToken(unit)
	local ok, token = pcall(function()
		local _, class = UnitClass(unit)
		return ClassToken(class)
	end)
	return ok and token or nil
end

------------------------------------------------
-- Reading the materialized roster
------------------------------------------------
local function Bucket(teamId, name)
	local team = PRM:ResolveTeam(teamId)
	local tbl = team and team.mat and team.mat[name]
	return tbl and tbl[BUCKET] or nil
end

local function FindPlayer(list, name)
	for _, row in pairs(list or {}) do
		if type(row) == "table" and row.player == name then return row end
	end
	return nil
end

function Roster.Flag(row)
	if type(row) == "table" and row.src == Roster.FLAG_BID then return Roster.FLAG_BID end
	return Roster.FLAG_ADDON                                     -- nil: written before CDKP-037
end

-- AD-71 §3.5: returns fn(row) -> "joined" | "bid" | "notjoined". Team, creator and self are resolved once, so build
-- one reader per paint pass.
function Roster:StateReader(teamId)
	local team = PRM:ResolveTeam(teamId)
	local creator = team and team.roles and team.roles.creator
	local me = CommDKP:GetPlayerName()
	return function(row)
		if type(row) ~= "table" then return "notjoined" end
		if row.jn == 1 then return "joined" end
		if row.player and ((me and CommDKP:SamePlayer(row.player, me))
			or (creator and CommDKP:SamePlayer(row.player, creator))) then
			return "joined"
		end
		if Roster.Flag(row) == Roster.FLAG_BID then return "bid" end
		return "notjoined"
	end
end

function Roster:StateOf(teamId, row)
	return self:StateReader(teamId)(row)
end

-- The active materialized row, or nil (unknown and archived names have none).
function Roster:Row(teamId, name)
	local n = FullName(name)
	if not n then return nil end
	return FindPlayer(Bucket(teamId, "DKPTable"), n)
end

function Roster:IsStandby(teamId, name)
	local n = FullName(name)
	if not n then return false end
	return FindPlayer(Bucket(teamId, "Standby"), n) ~= nil
end

------------------------------------------------
-- AD-43 §2: common rules for every mutator
------------------------------------------------
-- AD-64 (64D): done(value, why) is called exactly once; Finish also returns value, why.
local function Finish(done, value, why)
	if done then xpcall(done, geterrorhandler(), value, why) end
	return value, why
end

-- One op kind, authored and sent. true, nil, firstOp or false, why. Runs inside the team context. quiet: no chat line.
local function Author(job, kind, payload, quiet)
	local op, why, ops = PRM.Ops:Append(job.teamId, kind, payload)
	if not op then
		if not quiet then
			CommDKP:Print((L["ROSTER_FAIL"] or "That roster change could not be made: %s."):format(tostring(why)))
		end
		return false, why
	end
	job.wrote = true
	for _, built in ipairs(ops or { op }) do PRM.Wire:Send(job.teamId, "OP", built) end
	return true, nil, op
end

-- Checks permission, runs body(job) in the team context, then rebuilds and redraws if anything was appended.
-- AD-64 (64D): returns what body returns (value, why) when everything completed now, else nil, "queued"; done(value, why)
-- is called exactly once either way. A body that took over done sets job.delegated = true.
local function Mutate(teamId, needsStandby, body, done)
	local ctx = PRM:TeamContext(teamId)
	if not (ctx and PRM:ResolveTeam(teamId)) then return Finish(done, nil, "no_team") end
	if not CommDKP:CanManage("roster.edit", nil, ctx)
		or (needsStandby and not CommDKP:CanManage("standby.edit", nil, ctx)) then
		return Finish(done, nil, "not_allowed")
	end
	if PRM.Store.readOnly then return Finish(done, nil, "readonly") end

	-- decide against the settled op log; team and context are resolved again when this runs (I-64.5 / I-64.6)
	local ran, value, why = PRM.Ops:WhenSettled(teamId, function(drop)
		if drop then return Finish(done, nil, drop) end
		local rctx = PRM:TeamContext(teamId)
		if not (rctx and CommDKP:CanManage("roster.edit", nil, rctx)
			and (not needsStandby or CommDKP:CanManage("standby.edit", nil, rctx))) then
			return Finish(done, nil, "not_allowed")           -- roles may have changed while waiting
		end
		local job = { teamId = teamId }
		local v, w = body(job)                                -- already in the team context
		if job.delegated then return v, w end
		if not job.wrote then return Finish(done, v, w) end
		local now, v2, w2 = PRM.Ops:WhenSettled(teamId, function(drop2)
			if not drop2 and PRM:SameContext(PRM:GetActiveContext(), PRM:TeamContext(teamId)) and CommDKP.FilterDKPTable then
				CommDKP:FilterDKPTable(core.currentSort, "reset")
			end
			return Finish(done, v, w)
		end)
		if now then return v2, w2 end
		return nil, "queued"
	end)
	if ran then return value, why end
	return nil, "queued"
end

-- The team's standby list as a new array; the rows themselves are copied unchanged by the op.
local function StandbyList(teamId)
	local list, listed = {}, {}
	for _, row in ipairs(Bucket(teamId, "Standby") or {}) do
		list[#list + 1] = row
		if type(row) == "table" and row.player ~= nil then listed[row.player] = true end
	end
	return list, listed
end

-- The names that have an active row, canonical and unique, with their rows.
local function ActiveNames(teamId, names)
	local found, seen = {}, {}
	for _, name in ipairs(type(names) == "table" and names or {}) do
		local n = FullName(name)
		local row = n and not seen[n] and Roster:Row(teamId, n)
		if row then
			seen[n] = true
			found[#found + 1] = { name = n, row = row }
		end
	end
	return found
end

------------------------------------------------
-- Mutators
------------------------------------------------
local function SourceOf(entry, name)
	local src = entry.src
	if not IsSecret(src) and (src == Roster.FLAG_ADDON or src == Roster.FLAG_BID) then return src end
	if (PRM.Raid and PRM.Raid.HasAddon and PRM.Raid:HasAddon(name)) or CommDKP:IsSelf(name) then
		return Roster.FLAG_ADDON
	end
	return Roster.FLAG_BID
end

-- entries = { { player, class?, src? } }; opts = { standby = boolean }
function Roster:Add(teamId, entries, opts, done)
	local standby = opts ~= nil and opts.standby == true
	local sent = {}                                              -- [name] = the src that was sent
	local function Recount(result, why)
		if result then
			-- AD-43 §13.2: the counts describe the settled rows, which may keep a flag other than the one sent
			local state = self:StateReader(teamId)
			for _, name in ipairs(result.names) do
				local row = self:Row(teamId, name)
				local src = row and Roster.Flag(row) or sent[name]
				result[src] = result[src] + 1
				if state(row or { player = name, src = src }) == "notjoined" then result.notjoined = result.notjoined + 1 end
			end
		end
		return Finish(done, result, why)
	end
	return Mutate(teamId, standby, function(job)
		local result = { added = 0, addon = 0, bid = 0, notjoined = 0, standby = 0, already = 0, invalid = 0, names = {} }
		local rows, seen = {}, {}
		for _, entry in ipairs(type(entries) == "table" and entries or {}) do
			local name = type(entry) == "table" and FullName(entry.player) or nil
			if not name then
				result.invalid = result.invalid + 1
			elseif seen[name] or self:Row(teamId, name) then
				result.already = result.already + 1
			else
				seen[name] = true
				local src = SourceOf(entry, name)
				-- AD-71 D-71.2: jn is a number; 0 also overwrites the stale 1 of a removed row. nil class keeps a known one.
				rows[#rows + 1] = { player = name, class = ClassToken(entry.class), src = src,
					jn = CommDKP:IsSelf(name) and 1 or 0 }
				result.names[#result.names + 1] = name
				result.added = result.added + 1
				sent[name] = src
			end
		end
		if #rows == 0 then return result end

		local ok, why = Author(job, "ROSTER_ADD", { rows = rows })
		if not ok then return nil, why end
		if standby then
			local list, listed = StandbyList(teamId)
			for _, row in ipairs(rows) do
				if not listed[row.player] then
					list[#list + 1] = { player = row.player, class = row.class }
					result.standby = result.standby + 1
				end
			end
			if result.standby > 0 then
				ok, why = Author(job, "STANDBY", { list = list })
				if not ok then return nil, why end
			end
		end
		return result
	end, Recount)
end

-- Everyone in the group who is not on the roster, added as active players.
function Roster:AddCurrentRaid(teamId, done)
	return Mutate(teamId, false, function(job)
		if not IsInGroup() then return nil, "no_group" end
		local inRaid = IsInRaid()
		local units = {}
		if inRaid then
			for i = 1, (GetNumGroupMembers() or 0) do units[#units + 1] = "raid" .. i end
		else
			units = { "player", "party1", "party2", "party3", "party4" }
		end

		local entries, unreadable = {}, 0
		for _, unit in ipairs(units) do
			local ok, name = pcall(function()
				local full = CommDKP:GetUnitFullName(unit)
				if IsSecret(full) then error("secret") end
				return full
			end)
			if ok and name then
				entries[#entries + 1] = { player = name, class = UnitToken(unit) }
			elseif not ok or inRaid or (UnitExists and UnitExists(unit) == true) then   -- else: an empty party slot
				unreadable = unreadable + 1
			end
		end

		job.delegated = true                                     -- Add's done reports the final result
		return self:Add(teamId, entries, { standby = false }, function(result, why)
			if result then result.invalid = result.invalid + unreadable end
			return Finish(done, result, why)
		end)
	end, done)
end

function Roster:SetStandby(teamId, names, on, done)
	return Mutate(teamId, true, function(job)
		local found = ActiveNames(teamId, names)
		local list, listed = StandbyList(teamId)
		local changed = false
		if on then
			for _, e in ipairs(found) do
				if not listed[e.name] then
					list[#list + 1] = { player = e.name, class = e.row.class }
					changed = true
				end
			end
		else
			local drop, kept = {}, {}
			for _, e in ipairs(found) do drop[e.name] = true end
			for _, row in ipairs(list) do
				if type(row) == "table" and drop[row.player] then changed = true
				else kept[#kept + 1] = row end
			end
			list = kept
		end
		if not changed then return true, "same" end
		local sent, whyNot = Author(job, "STANDBY", { list = list })
		if not sent then return nil, whyNot end
		return true
	end, done)
end

-- Archives the rows (and takes them off standby); balances are sums of ops and keep accruing.
function Roster:Remove(teamId, names, done)
	return Mutate(teamId, false, function(job)
		local pl = {}
		for _, e in ipairs(ActiveNames(teamId, names)) do pl[#pl + 1] = e.name end
		if #pl == 0 then return true, "same" end
		local sent, whyNot = Author(job, "ROSTER_DEL", { pl = pl })
		if not sent then return nil, whyNot end
		return true
	end, done)
end

-- Why a joined marker may not be authored right now (AD-71 D-71.4), or nil.
local function MarkGate(teamId)
	if PRM.Store.readOnly then return "readonly" end
	if CommDKP:IsMessagingRestricted() then return "restricted" end
	local state = PRM.Trust:State(teamId)
	if state == "BEHIND" or state == "SYNCING" then return "syncing" end
	return nil
end

local RETRYABLE = { readonly = true, restricted = true, syncing = true }

-- AD-71 D-71.12: whisper a marker once to a subject outside the group, who misses the group OP. Single-chunk only,
-- since AceComm multipart whispers can reorder; otherwise the subject catches up on its next pull.
local function Deliver(teamId, op, name)
	if CommDKP:IsPlayerInGroup(name) then return end
	local env = PRM.Wire:BuildEnvelope(teamId, "OP", op)      -- main has no Wire:EncodeFor (v1 only)
	local text = env and PRM.Wire:Encode(env)
	if not text or #text > PRM.Wire.MAX_CTL then
		PRM:Trace("roster: marker for %s not whispered (%s bytes)", name, tostring(text and #text))
		return
	end
	PRM.Wire:Send(teamId, "OP", op, "WHISPER", name)
end

-- AD-71 §4.3 (v2: async). One quiet marker op for those names that have an active row and are not marked yet. Never
-- re-adds a removed player. A gated call is retried, then dropped. done(marked, why) is called once, when the attempts
-- end. deliverTo (canonical name or nil) also gets the op by whisper (from the mutator body, after Author, with the op
-- in hand; never from done) when not in the group. Never MaterializeNow: Mutate settles through Ops:WhenSettled.
local function Mark(teamId, names, done, deliverTo, attempt)
	local function Ended(marked, why)
		if not marked and RETRYABLE[why] and MARK_RETRY[attempt + 1] and C_Timer then
			C_Timer.After(MARK_RETRY[attempt + 1], function() Mark(teamId, names, done, deliverTo, attempt + 1) end)
			return nil, why
		end
		if marked and #marked > 0 and PRM.Joined then PRM.Joined:OnMarked(teamId, marked) end
		return Finish(done, marked, why)
	end
	local gate = MarkGate(teamId)
	if gate then return Ended(nil, gate) end
	return Mutate(teamId, false, function(job)
		local blocked = MarkGate(teamId)                           -- the settle may have changed the trust state
		if blocked then return nil, blocked end
		local list, rows = {}, {}
		for _, e in ipairs(ActiveNames(teamId, names)) do          -- re-checked here: the settle may have folded a removal
			if e.row.jn ~= 1 then list[#list + 1] = e.name end
		end
		if #list == 0 then return list end
		table.sort(list, function(a, b) return a:lower() < b:lower() end)   -- deterministic op bytes
		for i, name in ipairs(list) do rows[i] = { player = name, jn = 1 } end   -- the fold keeps src and class
		local ok, whyNot, op = Author(job, "ROSTER_ADD", { rows = rows }, true)
		if not ok then return nil, whyNot end
		for _, name in ipairs(list) do
			if name == deliverTo then Deliver(teamId, op, name) end
		end
		return list
	end, Ended)
end

function Roster:MarkJoined(teamId, names, done, deliverTo)
	return Mark(teamId, names, done, deliverTo, 0)
end

-- A "!bid only" player was seen with the addon: flip the flag and fill in a missing class. The op, or nil.
function Roster:FlipToAddon(teamId, name, cl, done)
	local op = Mutate(teamId, false, function(job)
		local n = FullName(name)
		local row = n and self:Row(teamId, n)
		if not row then return nil end
		local class = (row.class == nil or row.class == "NONE") and ClassToken(cl) or nil
		if Roster.Flag(row) == Roster.FLAG_ADDON and not class then return nil end
		local ok, _, built = Author(job, "ROSTER_ADD", { rows = { { player = n, src = Roster.FLAG_ADDON, class = class } } })
		return ok and built or nil
	end, done)
	return op
end

------------------------------------------------
-- AD-43 §14.3: filling unknown classes from sightings
------------------------------------------------
local tried = {}   -- [teamId] = { [name] = true }; Lua session only, never saved or sent

-- sightings = { [canonicalName] = token }. At most one ROSTER_ADD per call. Silent: never prints.
function Roster:BackfillClasses(teamId, sightings, done)
	local ctx = PRM:TeamContext(teamId)
	if not ctx or PRM.Store.readOnly or InCombatLockdown() then return Finish(done, nil) end
	if not CommDKP:CanManage("roster.edit", nil, ctx) then return Finish(done, nil) end   -- cheap pre-check; Mutate checks again
	return (Mutate(teamId, false, function(job)
		local done, rows = tried[teamId] or {}, {}
		tried[teamId] = done
		for name, cl in pairs(sightings) do
			local n, token = FullName(name), ClassToken(cl)
			local row = n and token and not done[n] and self:Row(teamId, n)     -- active rows only: never resurrect
			if row and not CommDKP:IsKnownClass(row.class) then
				done[n] = true
				rows[#rows + 1] = { player = n, class = token }               -- no src: the flag is left alone
			end
		end
		if #rows == 0 then return nil end
		table.sort(rows, function(a, b) return a.player < b.player end)      -- deterministic op bytes
		local ok, _, built = Author(job, "ROSTER_ADD", { rows = rows }, true) -- quiet
		return ok and built or nil
	end, done))
end

-- The team ids to backfill: the active Community Team, plus the raid's resolved team.
function Roster:SightedTeams()
	local ids = {}
	local ctx = PRM:GetActiveContext()
	if ctx and ctx.mode == "PRM" then ids[1] = ctx.teamId end
	local res = PRM.Raid and PRM.Raid.result
	if res and res.state == "won" and res.target and res.target ~= "gm" and res.target ~= ids[1] then
		ids[#ids + 1] = res.target
	end
	return ids
end

------------------------------------------------
-- Autocomplete: raid, friends, recent whispers
------------------------------------------------
function Roster:NoteWhisper(name)
	local n = FullName(name)
	if not n then return end
	for i = #whispers, 1, -1 do
		if whispers[i] == n then table.remove(whispers, i) end
	end
	table.insert(whispers, 1, n)
	whispers[WHISPER_RING + 1] = nil
end

-- The class token for a friend's localized class name, or "NONE".
local function TokenFromLocalized(className)
	if IsSecret(className) or type(className) ~= "string" then return "NONE" end
	for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
		for token, localized in pairs(names) do
			if localized == className then return ClassToken(token) or "NONE" end
		end
	end
	return "NONE"
end

local function RaidCandidates(offer)
	local roster = PRM.Raid and PRM.Raid.roster or {}
	local names = {}
	for name in pairs(roster) do names[#names + 1] = name end
	table.sort(names)
	for _, name in ipairs(names) do
		local unit = roster[name].unit
		offer(name, "raid", unit and UnitToken(unit) or nil)
	end
end

local function FriendCandidates(offer)
	if not C_FriendList then return end
	local counted, count = pcall(C_FriendList.GetNumFriends)
	if not counted or IsSecret(count) or type(count) ~= "number" then return end
	for i = 1, count do
		pcall(function()
			local info = C_FriendList.GetFriendInfoByIndex(i)
			if IsSecret(info) or type(info) ~= "table" then return end
			offer(info.name, "friend", TokenFromLocalized(info.className))
		end)
	end
end

-- Up to max { name, source = "raid"|"friend"|"whisper", class = token|nil } whose name starts with prefix and who
-- are not on the active roster.
function Roster:Suggest(teamId, prefix, max)
	local out = {}
	max = max or SUGGEST_MAX
	if IsSecret(prefix) or type(prefix) ~= "string" or prefix == "" then return out end
	local want, seen = prefix:lower(), {}

	local function Offer(name, source, class)
		local n = FullName(name)
		if not n or #out >= max then return end
		local key = n:lower()
		if seen[key] or key:sub(1, #want) ~= want or self:Row(teamId, n) then return end
		seen[key] = true
		out[#out + 1] = { name = n, source = source, class = class }
	end

	RaidCandidates(Offer)
	FriendCandidates(Offer)
	for _, name in ipairs(whispers) do Offer(name, "whisper") end
	return out
end

------------------------------------------------
-- AD-43 §14.3: the class of one named player, from what this client can see or already holds. No ops.
------------------------------------------------
local function TargetSighting()   --> canonical name, class token; nil when unreadable or not a player
	local ok, name, token = pcall(function()
		local exists, isPlayer = UnitExists("target"), UnitIsPlayer("target")
		if IsSecret(exists) or IsSecret(isPlayer) or not (exists and isPlayer) then return nil end
		return FullName(CommDKP:GetUnitFullName("target")), UnitToken("target")
	end)
	if ok then return name, token end
	return nil
end

local function FriendClass(n)
	local found
	FriendCandidates(function(name, _, class)
		if not found and class ~= "NONE" and FullName(name) == n then found = ClassToken(class) end
	end)
	return found
end

-- A !bid / NOROSTER hint, else the class on an active row of another team this client has.
local function HeldClass(teamId, n)
	local nor = PRM.Raid and PRM.Raid.nor and PRM.Raid.nor[teamId]
	local info = nor and nor.info[n]
	local token = info and ClassToken(info.cl)
	if token and token ~= "NONE" then return token end
	for _, id in ipairs(PRM.Store:ListTeamIds()) do
		local row = id ~= teamId and FindPlayer(Bucket(id, "DKPTable"), n)
		if row and CommDKP:IsKnownClass(row.class) then
			token = ClassToken(row.class)
			if token then return token end
		end
	end
	return nil
end

-- A class token, or nil. The first source that knows wins: target, self, group, friends, held data.
function Roster:ClassFor(teamId, name)
	local n = FullName(name)
	if not n then return nil end
	local targetName, token = TargetSighting()
	if targetName == n and token then return token end
	if CommDKP:IsSelf(n) then
		token = UnitToken("player")
		if token then return token end
	end
	local member = PRM.Raid and PRM.Raid.roster and PRM.Raid.roster[n]
	token = member and member.unit and UnitToken(member.unit)
	if token then return token end
	return FriendClass(n) or HeldClass(teamId, n)
end

local function OnTargetChanged()
	if InCombatLockdown() then return end
	local name, token = TargetSighting()
	if not (name and token) then return end
	for _, teamId in ipairs(Roster:SightedTeams()) do
		Roster:BackfillClasses(teamId, { [name] = token })
	end
end

if CreateFrame then
	local frame = CreateFrame("Frame")
	frame:RegisterEvent("CHAT_MSG_WHISPER")
	frame:RegisterEvent("PLAYER_TARGET_CHANGED")
	frame:SetScript("OnEvent", function(_, event, _, sender)
		if event == "PLAYER_TARGET_CHANGED" then return OnTargetChanged() end
		if IsSecret(sender) then return end
		Roster:NoteWhisper(sender)
	end)
end
