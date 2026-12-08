--[[
	CDKP-046 (AD-53, chunk 53A): Community Team spec / role / version meta over RAID/PARTY.
	A teammate's spec, role and addon version travel as envelope kind META on CDKPF-Raid. It is not an op: no op
	kind, no op log entry, no hash, no version vector, no SavedVariables key of its own. The only persisted effect is
	a value in the existing spec / role / version fields of a team's materialized DKPTable rows, which already
	survive a rebuild (Ops.lua Commit keeps a field no op owns).
	Trust: a META changes only the row whose player is the channel sender, and never creates a row.
	PRM isolation: no legacy prefix strings, no raw addon-message sends (Wire:Send / CommGate only), Secret-safe.
	Loads directly after Raid.lua. Sending (Schedule / Flush / WriteSelf / OnSelfMeta) arrives with chunk 53B.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local Wire = PRM.Wire
local Store = PRM.Store
local Shell = PRM.Shell

PRM.Meta = PRM.Meta or {}
local Meta = PRM.Meta

------------------------------------------------
-- AD-53 §4.1: kind registration (an existing mapping is never overwritten)
------------------------------------------------
assert(rawget(Wire.KINDS, "META") == nil or Wire.KINDS.META == Wire.PREFIXES.RAID, "PRM wire kind already mapped: META")
Wire.KINDS.META = Wire.PREFIXES.RAID
Wire.DROP_IN_LOCKDOWN.META = true                              -- no stale queue: the next trigger re-sends

Meta.MAX_STR, Meta.MAX_VER, Meta.MAX_TEAMS = 48, 24, 4
Meta.DEBOUNCE, Meta.JITTER, Meta.FLOOR, Meta.LOCK_RETRY, Meta.LOCK_TRIES = 3, 2, 15, 5, 60
Meta.SEEN_CAP = 300
Meta.seen = Meta.seen or {}                                    -- [canonical name] = { s, rd, v, c, t }: session only
Meta.seenCount = Meta.seenCount or 0

local MAX_CLASS = 12

------------------------------------------------
-- Value checks
------------------------------------------------
local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function IsText(v)
	return not IsSecret(v) and type(v) == "string"
end

local function Placeholder(field, v)
	return CommDKP:IsPlaceholderMeta(field, v)
end

-- A spec / roleData string: bounded, no pipe, not a placeholder.
local function ValidSpec(v)
	return IsText(v) and v ~= "" and #v <= Meta.MAX_STR and not v:find("|", 1, true) and not Placeholder("spec", v)
end

local function ValidVersion(v)
	return IsText(v) and #v <= Meta.MAX_VER and v:match("^v%d+%.%d+%.%d+[%w%.%-]*$") ~= nil
end

local function ValidClass(v)
	return IsText(v) and #v <= MAX_CLASS and v:match("^%u+$") ~= nil
end

local function Trace(fmt, ...)
	PRM:Trace(fmt, ...)
end

------------------------------------------------
-- Pure helpers
------------------------------------------------
-- meta { s, rd, v, c, p } holding only valid fields, or nil + reason. Any bad field drops the whole message.
function Meta.Validate(d)
	if IsSecret(d) or type(d) ~= "table" then return nil, "payload" end
	local out = {}
	if not ValidVersion(d.v) then return nil, "version" end
	out.v = d.v
	if d.c ~= nil then
		if not ValidClass(d.c) then return nil, "class" end
		out.c = d.c
	end
	if d.s ~= nil then
		if not ValidSpec(d.s) then return nil, "spec" end
		out.s = d.s
	end
	if d.rd ~= nil then
		if not ValidSpec(d.rd) then return nil, "roledata" end
		if out.s then out.rd = d.rd end                      -- rd travels only with s
	end
	if d.p ~= nil then
		if not IsText(d.p) or d.p == "" or #d.p > 64 then return nil, "name" end
		out.p = d.p
	end
	return out
end

-- Payload `d` from { spec, roleData, version, class, name }; placeholders are omitted.
function Meta.Build(self)
	self = type(self) == "table" and self or {}
	local d = {}
	d.v = ValidVersion(self.version) and self.version or core.SemVer
	if ValidClass(self.class) then d.c = self.class end
	local spec = self.spec
	if IsText(spec) and #spec <= Meta.MAX_STR and not spec:find("|", 1, true)
		and (CommDKP:IsRealSpec(spec) or spec:find("^No Spec %(")) then
		d.s = spec
		if ValidSpec(self.roleData) then d.rd = self.roleData end
	end
	if IsText(self.name) and self.name ~= "" then d.p = self.name end
	return d
end

-- The class token to resolve a role with: the row's own, else the reported one.
local function ClassOf(row, class)
	local c = row.class
	if type(c) == "string" and c ~= "" and c ~= "NONE" then return c end
	return class
end

-- Reported values overwrite the row (player-reported). Placeholders never overwrite. OWNED fields are never written.
-- Returns true if anything changed.
function Meta.ApplyRow(row, meta, class)
	if type(row) ~= "table" or type(meta) ~= "table" then return false end
	local changed = false
	if meta.s and not Placeholder("spec", meta.s) and row.spec ~= meta.s then
		row.spec = meta.s
		changed = true
	end
	local rd = meta.rd or meta.s
	if rd then
		local role = CommDKP:ResolveRoleForClassAndSpec(ClassOf(row, class or meta.c), rd)
		if not Placeholder("role", role) and row.role ~= role then
			row.role = role
			changed = true
		end
	end
	if meta.v and not Placeholder("version", meta.v) and row.version ~= meta.v then
		row.version = meta.v
		changed = true
	end
	return changed
end

-- Fill-only variant: writes a field only where the row still holds a placeholder.
function Meta.FillRow(row, meta, class)
	if type(row) ~= "table" or type(meta) ~= "table" then return false end
	local changed = false
	if meta.s and not Placeholder("spec", meta.s) and Placeholder("spec", row.spec) then
		row.spec = meta.s
		changed = true
	end
	local rd = meta.rd or meta.s
	if rd and Placeholder("role", row.role) then
		local role = CommDKP:ResolveRoleForClassAndSpec(ClassOf(row, class or meta.c), rd)
		if not Placeholder("role", role) then
			row.role = role
			changed = true
		end
	end
	if meta.v and not Placeholder("version", meta.v) and Placeholder("version", row.version) then
		row.version = meta.v
		changed = true
	end
	return changed
end

------------------------------------------------
-- Team reads
------------------------------------------------
-- The rows of a team's materialized roster (never nil).
function Meta.RowsOf(team)
	local mat = type(team) == "table" and team.mat
	local bucket = type(mat) == "table" and type(mat.DKPTable) == "table" and mat.DKPTable["0"]
	return type(bucket) == "table" and bucket or {}
end

-- The row of `name` (canonical) in `team`, or nil. Never creates one.
function Meta.FindRow(team, name)
	if not name then return nil end
	for _, row in ipairs(Meta.RowsOf(team)) do
		if type(row) == "table" and Store.CanonicalName(row.player) == name then return row end
	end
	return nil
end

-- Teams I am an active member of, sorted by team id.
function Meta:MyActiveTeams()
	local out = {}
	local key = Store:GetMyCharKey()
	local entry = key and Store:GetCharEntry(key)
	local member = entry and type(entry.member) == "table" and entry.member
	if not member then return out end
	local ids = {}
	for id, m in pairs(member) do
		if type(m) == "table" and m.state == "active" then ids[#ids + 1] = id end
	end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local team = Store:GetTeam(id)
		if team then out[#out + 1] = team end
	end
	return out
end

------------------------------------------------
-- Session cache (oldest `t` evicted at SEEN_CAP)
------------------------------------------------
local function Now()
	return type(GetTime) == "function" and GetTime() or 0
end

function Meta:Remember(name, meta)
	if not name or type(meta) ~= "table" then return end
	local e = self.seen[name]
	if not e then
		if self.seenCount >= self.SEEN_CAP then
			local oldest, ot
			for k, v in pairs(self.seen) do
				if not ot or v.t < ot then oldest, ot = k, v.t end
			end
			if oldest then self.seen[oldest] = nil; self.seenCount = self.seenCount - 1 end
		end
		e = {}
		self.seen[name] = e
		self.seenCount = self.seenCount + 1
	end
	if meta.s then e.s = meta.s; e.rd = meta.rd end
	if meta.v then e.v = meta.v end
	if meta.c then e.c = meta.c end
	e.t = Now()
end

-- After every Commit (Ops.lua): fill placeholders of rows from the session cache and, for my own row, from the self
-- overlay. Fill-only, local display data; never sends.
function Meta:HydrateTeam(team)
	local changed = false
	local me = Store.CanonicalName(CommDKP:GetPlayerName())
	for _, row in ipairs(self.RowsOf(team)) do
		if type(row) == "table" then
			local name = Store.CanonicalName(row.player)
			local meta = name and self.seen[name]
			if name and me and name == me then
				meta = { s = core.LastTalBuildSent, rd = core.LastTalRoleSent, v = core.SemVer }
				if not (IsText(meta.s) and (CommDKP:IsRealSpec(meta.s) or meta.s:find("^No Spec %("))) then
					meta.s, meta.rd = nil, nil
				end
				if meta.rd ~= nil and not ValidSpec(meta.rd) then meta.rd = nil end
				if meta.v ~= nil and not ValidVersion(meta.v) then meta.v = nil end
			end
			if meta and self.FillRow(row, meta) then changed = true end
		end
	end
	if changed and CommDKP.QueueRosterRedraw then CommDKP:QueueRosterRedraw() end
	return changed
end

------------------------------------------------
-- Receive (AD-53 §4.1 Shell.HANDLERS.META). Shell has already checked: decoded, valid envelope, sender is not me,
-- I am an active member of env.t.
------------------------------------------------
local function Drop(team, from, why)
	local id = type(team) == "table" and type(team.meta) == "table" and team.meta.id or "?"
	Trace("RECV META team=%s from=%s DROPPED (%s)", tostring(id), tostring(from), why)
	return false
end

Shell.HANDLERS.META = function(team, env, from, dist)
	if dist ~= "RAID" and dist ~= "PARTY" then return Drop(team, from, "channel") end
	local meta, why = Meta.Validate(env and env.d)
	if not meta then return Drop(team, from, why or "payload") end
	if meta.p ~= nil and Store.CanonicalName(meta.p) ~= from then return Drop(team, from, "name mismatch") end
	local row = Meta.FindRow(team, from)
	if not row then return Drop(team, from, "not on roster") end
	local changed = Meta.ApplyRow(row, meta, meta.c)
	Meta:Remember(from, meta)
	Trace("RECV META team=%s from=%s applied", tostring(team.meta and team.meta.id), tostring(from))
	if changed and CommDKP.QueueRosterRedraw then CommDKP:QueueRosterRedraw() end
	return true
end
