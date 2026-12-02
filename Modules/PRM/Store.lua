--[[
	PRM store: schema, migration and per-character registration (AD-37 §5.1, §5.2).
	All PRM data lives under CommDKP_DB.__prm, a key inside an already declared SavedVariable.
	CommDKP_DB is read at call time because the global gets reassigned.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Store = PRM.Store or {}
local Store = PRM.Store

local SCHEMA = 1
local REGISTER_MAX_TRIES, REGISTER_RETRY_SECONDS = 15, 2      -- the BR-18.8 budget (30 s)

Store.readOnly = false   -- true once data written by a newer client is seen; nothing under __prm is touched then

-- Keys of CommDKP_DB starting "__" are not realm buckets; iterators over CommDKP_DB must skip them.
function Store.IsReservedKey(k)
	return type(k) == "string" and k:sub(1, 2) == "__"
end

local function TableOr(v)
	return type(v) == "table" and v or {}
end

------------------------------------------------
-- AD-37.5.1: schema v1
------------------------------------------------
-- db is the CommDKP_DB table. Idempotent: only missing containers are created, existing values are never reshaped.
function Store:MigratePRM(db)
	if type(db) ~= "table" then return false end
	local p = rawget(db, "__prm")
	if p ~= nil and type(p) ~= "table" then
		rawset(db, "__prmInvalid", p)                         -- preserve, never discard
		p = nil
	end
	if p == nil then
		p = {}
		rawset(db, "__prm", p)
	end
	if p.schema == nil then p.schema = SCHEMA end
	if type(p.schema) ~= "number" or p.schema > SCHEMA then
		self.readOnly = true                                  -- newer client's data: never touch
		return true
	end
	p.prefs = TableOr(p.prefs)
	p.chars = TableOr(p.chars)
	p.teams = TableOr(p.teams)
	if self.AttachDefaultsProxy then                          -- metatables are not saved (§5.5, chunk 31B-2)
		for _, team in pairs(p.teams) do self:AttachDefaultsProxy(team) end
	end
	return true
end

------------------------------------------------
-- AD-37.5.3: canonical identity (E-1). Unlike NormalizeName, only an empty or home-realm suffix is stripped.
------------------------------------------------
local function Trim(s)
	return (s:match("^%s*(.-)%s*$"))
end

function Store.CanonicalName(name)
	if type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return nil end
	local n = Trim(name):gsub("%s+", " ")
	if n == "" then return nil end
	if n:sub(-1) == "-" then
		n = Trim(n:sub(1, -2))
	else
		local base, sfx = n:match("^(.+)%-([^%-]+)$")
		local home = GetRealmName() or ""
		if base and home ~= "" and sfx:gsub("%s", ""):lower() == home:gsub("%s", ""):lower() then n = Trim(base) end
	end
	return n ~= "" and n or nil                               -- server casing preserved
end

------------------------------------------------
-- AD-37.5.2: per-character registration (E-2: never keyed by a bare first name)
------------------------------------------------
-- "<realm>-<faction>:First Last", or nil until both the full name and the faction are known.
function Store:GetMyCharKey()
	if not CommDKP:HasFullPlayerName() then return nil end
	local faction = UnitFactionGroup("player")
	if not faction or faction == "" then return nil end
	local name = self.CanonicalName(CommDKP:GetPlayerName())
	if not name then return nil end
	return CommDKP:GetRealmName() .. ":" .. name
end

-- Idempotent: fills only missing (or malformed) fields. e.active is left alone (nil = none).
function Store:EnsureCharEntry(key)
	if self.readOnly or type(key) ~= "string" then return nil end
	local p = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__prm")
	if type(p) ~= "table" or type(p.chars) ~= "table" then return nil end
	local e = TableOr(p.chars[key])
	p.chars[key] = e
	e.pending = TableOr(e.pending)
	if e.mode ~= "PRM" and e.mode ~= "GM" then e.mode = "GM" end
	e.member = TableOr(e.member)
	e.never = TableOr(e.never)
	e.block = TableOr(e.block)
	e.block.teams = TableOr(e.block.teams)
	e.block.players = TableOr(e.block.players)
	e.prefs = TableOr(e.prefs)
	if e.prefs.answerDiscovery == nil then e.prefs.answerDiscovery = true end
	if e.prefs.useLobby == nil then e.prefs.useLobby = true end
	if e.prefs.autoAcceptGuildmates == nil then e.prefs.autoAcceptGuildmates = false end
	return e
end

-- Runs in either mode, with or without a guild or team. The saved mode is not acted on here.
function Store:RegisterCharacterWhenReady(tries)
	if self.readOnly then return end
	tries = tries or 0
	local key = self:GetMyCharKey()
	if key then
		self:EnsureCharEntry(key)
	elseif tries < REGISTER_MAX_TRIES then
		C_Timer.After(REGISTER_RETRY_SECONDS, function() self:RegisterCharacterWhenReady(tries + 1) end)
	else
		PRM:Trace("store: character not registered, full name not ready")
	end
end
