--[[
	Guild Guest Pass, guest side store (AD-91 §4.1, CDKP-091 chunk 91-11).
	CommDKP_DB.__guest: the Guest Teams this account's characters hold a Pass for. Outside __prm and every
	membership, so CanManage is false everywhere. A team record is shown through the PRM context hooks
	(PRM.TeamProvider*) and never has a log or base. Snapshot staging lives in __guest.stage[gid].
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM

CommDKP.Guest = CommDKP.Guest or {}
CommDKP.Guest.Store = CommDKP.Guest.Store or {}
local Guest = CommDKP.Guest
local Store = Guest.Store

Store.SCHEMA = 1
Store.readOnly = false     -- true while the stored root is newer than SCHEMA or malformed: nothing is written

local SETTLE_RETRY = 2
local MAX_NAME, MAX_TEXT = 64, 64

local loaded = setmetatable({}, { __mode = "k" })     -- roots already given their load pass, by table identity
local settling = {}                                    -- gid -> a Settle retry is scheduled

local function IsText(v, max)
	return type(v) == "string" and not (issecretvalue and issecretvalue(v)) and v ~= "" and #v <= max
end

local function IsLabel(v)
	return IsText(v, MAX_TEXT) and not v:find("|", 1, true)
end

local function MyKey()
	return PRM.Store:GetMyCharKey()
end

local function Referenced(root, gid)
	if type(root.chars) ~= "table" then return false end
	for _, c in pairs(root.chars) do
		if type(c) == "table" and type(c.pass) == "table" and c.pass[gid] ~= nil then return true end
	end
	return false
end

local function Drop(root, gid)
	root.teams[gid] = nil
	if type(root.stage) == "table" then root.stage[gid] = nil end
end

-- Once per loaded table: metatables are not saved, and a Wipe cut short by /reload leaves an unreferenced record.
local function OnLoad(root)
	local orphans = {}
	for gid, rec in pairs(root.teams) do
		if not Store.readOnly and not Referenced(root, gid) then
			orphans[#orphans + 1] = gid
		else
			PRM.Store:AttachDefaultsProxy(rec)
		end
	end
	for _, gid in ipairs(orphans) do Drop(root, gid) end
end

-- The saved root, or nil. Only create == true creates it.
local function Root(create)
	Store.readOnly = false
	if type(CommDKP_DB) ~= "table" then return nil end
	local root = rawget(CommDKP_DB, "__guest")
	if root == nil then
		if not create then return nil end
		root = { schema = Store.SCHEMA, teams = {}, chars = {}, stage = {} }
		rawset(CommDKP_DB, "__guest", root)
		loaded[root] = true
		return root
	end
	if type(root) ~= "table" then
		Store.readOnly = true
		return nil
	end
	if type(root.schema) ~= "number" or root.schema > Store.SCHEMA or type(root.teams) ~= "table"
		or type(root.chars) ~= "table" or (root.stage ~= nil and type(root.stage) ~= "table") then
		Store.readOnly = true
	end
	if type(root.teams) ~= "table" then return nil end
	if not loaded[root] then
		loaded[root] = true
		OnLoad(root)
	end
	return root
end

------------------------------------------------
-- identity and reads
------------------------------------------------
-- "gg.<guild hash>.<guild+team hash>": passes PRM.Store.IsValidTeamId, so every existing id check accepts it.
function Store.TeamId(gk, idx)
	local S = PRM.Store
	return "gg." .. S.B36(S.H32(gk)) .. "." .. S.B36(S.H32(gk .. "|" .. idx))
end

function Store:GetTeam(gid)
	local root = Root()
	local rec = root and gid ~= nil and root.teams[gid] or nil
	if type(rec) == "table" and type(rec.meta) == "table" and type(rec.db) == "table" and type(rec.mat) == "table" then
		return rec
	end
	return nil
end

function Guest.IsId(id)
	return type(id) == "string" and id:sub(1, 3) == "gg." and Store:GetTeam(id) ~= nil
end

-- This character's saved guest state { pass, req, bye, note, active }, or nil. charKey defaults to this character.
function Store:Char(charKey, create)
	charKey = charKey or MyKey()
	if not charKey then return nil end
	local root = Root(create)
	if not root or type(root.chars) ~= "table" then return nil end
	local c = root.chars[charKey]
	if create and not Store.readOnly then
		if type(c) ~= "table" then
			c = {}
			root.chars[charKey] = c
		end
		for _, k in ipairs({ "pass", "req", "bye", "note" }) do
			if type(c[k]) ~= "table" then c[k] = {} end
		end
	end
	return type(c) == "table" and c or nil
end

function Store:Held(gid, charKey)
	local c = self:Char(charKey)
	return c ~= nil and type(c.pass) == "table" and c.pass[gid] ~= nil and self:GetTeam(gid) ~= nil
end

-- Sorted ids of the Guest Teams this character holds a Pass for.
function Store:ListHeld(charKey)
	local c, ids = self:Char(charKey), {}
	for gid in pairs(c and type(c.pass) == "table" and c.pass or {}) do
		if self:GetTeam(gid) then ids[#ids + 1] = gid end
	end
	table.sort(ids)
	return ids
end

function Store:GetActive(charKey)
	local c = self:Char(charKey)
	local gid = c and c.active
	return gid and self:Held(gid, charKey) and gid or nil
end

-- gid = nil clears. Only a held team can be made active; a character without guest state gets none.
function Store:SetActive(gid, charKey)
	local c = self:Char(charKey)
	if not c or Store.readOnly then return false end
	if gid ~= nil and not self:Held(gid, charKey) then return false end
	c.active = gid
	return true
end

------------------------------------------------
-- grant
------------------------------------------------
local function NewRecord(gid, spec)
	local rec = {
		gid = gid, gk = spec.gk, idx = spec.idx,
		meta = { id = gid, name = spec.name, state = "active" },
		roles = { rv = 1 },                        -- no creator, no officers: RoleOf fails closed to RAIDER
		db = PRM.Store:SynthesizeTeamDB(spec.name, CommDKP:InitializeCommDKPDB({})),   -- never my guild's settings
		mat = PRM.Store:CreateMaterializedTables(),
		ranks = {}, off = {}, info = {}, sums = {}, asL = 0, fmt = 1,
	}
	if type(spec.modes) == "table" then
		for k, v in pairs(spec.modes) do
			rec.db.modes[k] = type(v) == "table" and CopyTable(v) or v
		end
	end
	PRM.Store:AttachDefaultsProxy(rec)
	return rec
end

local function Pins(names)
	local pin = {}
	for _, name in ipairs(type(names) == "table" and names or {}) do
		local n = PRM.Store.CanonicalName(name)
		if n and #n <= MAX_NAME and PRM.Store.IsFullName(n) then pin[n] = true end
	end
	return pin
end

-- Gives a character a Pass, creating the shared team record if needed.
-- spec = { gk, idx, name, guild, g, by, pin = { "First Last", ... }, modes }. Returns gid, or nil, reason
-- ("invalid" | "not_ready" | "readonly" | "collision" | "stale").
function Store:Grant(spec, charKey)
	charKey = charKey or MyKey()
	if not charKey then return nil, "not_ready" end
	if type(spec) ~= "table" or not IsText(spec.gk, 2 * MAX_TEXT) or not IsText(spec.idx, 3)
		or not spec.idx:find("^%d+$") or not IsLabel(spec.name) or not IsLabel(spec.guild)
		or type(spec.g) ~= "number" then
		return nil, "invalid"
	end
	local pin = Pins(spec.pin)
	if not next(pin) then return nil, "invalid" end

	local root = Root()
	if Store.readOnly then return nil, "readonly" end
	local gid = self.TeamId(spec.gk, spec.idx)
	local rec = root and root.teams[gid]
	if rec and (rec.gk ~= spec.gk or rec.idx ~= spec.idx) then
		PRM:Trace("guest: team id collision, record kept")
		return nil, "collision"
	end
	local c = self:Char(charKey)
	local old = c and type(c.pass) == "table" and c.pass[gid] or nil
	local bye = c and type(c.bye) == "table" and c.bye[gid] or nil
	if (bye and spec.g <= bye.g) or (old and spec.g < old.g) then return nil, "stale" end

	c = self:Char(charKey, true)
	root = Root()
	rec = root.teams[gid]
	if not rec then
		rec = NewRecord(gid, spec)
		root.teams[gid] = rec
	end
	rec.meta.name, rec.guild = spec.name, spec.guild
	if rec.db.teams and rec.db.teams["0"] then rec.db.teams["0"].name = spec.name end

	-- a repeated grant adds to the trusted officers, a newer one replaces them
	if old and old.g == spec.g then
		for n in pairs(old.pin or {}) do pin[n] = true end
	end
	c.pass[gid] = { g = spec.g, by = IsText(spec.by, MAX_NAME) and spec.by or nil, pin = pin }
	c.bye[gid] = nil
	return gid
end

------------------------------------------------
-- removal: Wipe is the only deletion path
------------------------------------------------
-- Leaves a view this character may no longer see, then deletes a record nobody references. false: try again later
-- (the context is locked or busy), so the active or executing context never points at a missing record.
local function Settle(gid)
	local root = Root()
	if not root or Store.readOnly then return true end
	if PRM:GetActiveContext().teamId == gid and not Store:Held(gid) then
		if not PRM:SwitchContext(PRM.GM_CTX) then return false end
	end
	if not root.teams[gid] or Referenced(root, gid) then return true end
	if PRM:GetExecContext().teamId == gid then return false end
	Drop(root, gid)
	if CommDKP.Index_Touch then CommDKP:Index_Touch(nil) end
	return true
end

local function SettleSoon(gid)
	if settling[gid] then return end
	settling[gid] = true
	C_Timer.After(SETTLE_RETRY, function()
		settling[gid] = nil
		if not Settle(gid) then SettleSoon(gid) end
	end)
end

-- Removes charKey's Pass at once. The record goes when no character references it and no context uses it.
-- true, or false + "readonly" | "not_ready" | "unknown".
function Store:Wipe(gid, charKey)
	charKey = charKey or MyKey()
	if not charKey then return false, "not_ready" end
	local root = Root()
	if Store.readOnly then return false, "readonly" end
	if not root or gid == nil then return false, "unknown" end
	local c = self:Char(charKey)
	local held = c ~= nil and type(c.pass) == "table" and c.pass[gid] ~= nil
	if not held and not root.teams[gid] then return false, "unknown" end
	if held then c.pass[gid] = nil end
	if c and c.active == gid then c.active = nil end
	if not Settle(gid) then SettleSoon(gid) end
	return true
end

------------------------------------------------
-- §4.2: PRM context hooks
------------------------------------------------
PRM.TeamProvider = function(id)
	if type(id) ~= "string" or id:sub(1, 3) ~= "gg." then return nil end
	return Store:GetTeam(id)
end

PRM.TeamProviderHeld = function(gid, charKey)
	return Store:Held(gid, charKey)
end

PRM.TeamProviderActivate = function(gid, charKey)
	Store:SetActive(gid, charKey)
end

PRM.TeamProviderList = function()
	return Store:ListHeld()
end
