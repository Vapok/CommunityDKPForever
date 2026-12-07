--[[
	GuildSync journal (AD-46 §11.1-11.3, chunk 46A): store schema, API skeleton, read-only accessors.
	Store: CommDKP_DB.__gsync["<realm>|<guild>"], created ONLY for guilded clients.
	Nothing here reads CommDKP_DB at load time; CommDKP_DB is read at call time because the global gets reassigned.
	Op canonicalization, hashing, validation, authoring and digests arrive in later chunks (46B+).
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.SCHEMA, GS.PREFIX, GS.MIN_BUILD = 1, "CDKPF-GSync", 10201
GS.Journal = GS.Journal or {}
local J = GS.Journal

J.readOnly = false      -- true once a store written by a newer schema is seen; no writes, sends or applies

local SEP = "\31"       -- unit separator joining composite keys

-- Wrap fn so it re-enters under GM when the PRM routing context is active (AD-46 §9.3).
function GS.GM(fn)
	return function(...)
		local PRM = CommDKP.PRM
		if PRM and PRM.routing and PRM.RunGM then
			return PRM:RunGM(fn, ...)
		end
		return fn(...)
	end
end

local function NonEmpty(v)
	return type(v) == "string" and v ~= ""
end

-- Guild key "<realm>|<guild>"; nil when unguilded or either part is missing.
function J:Key()
	if not (IsInGuild and IsInGuild()) then return nil end
	local realm = CommDKP:GetRealmName()
	local guild = CommDKP:GetGuildName()
	if not (NonEmpty(realm) and NonEmpty(guild)) then return nil end
	return realm .. "|" .. guild
end

local function NewStore()
	return {
		schema = GS.SCHEMA,
		epoch = 0,
		lamport = 0,
		me = {},
		log = {},
		vv = {},
		q = {},
		attest = {},
		applied = { o = {}, i = {} },
		lww = {},
		floor = {},
	}
end

-- Idempotent: only missing containers are created; unknown future keys are preserved untouched.
-- base, div, prevEpochAt stay nil until used.
local function FillStore(s)
	if type(s.schema) ~= "number" then s.schema = GS.SCHEMA end
	if type(s.epoch) ~= "number" then s.epoch = 0 end
	if type(s.lamport) ~= "number" then s.lamport = 0 end
	if type(s.me) ~= "table" then s.me = {} end
	if type(s.log) ~= "table" then s.log = {} end
	if type(s.vv) ~= "table" then s.vv = {} end
	if type(s.q) ~= "table" then s.q = {} end
	if type(s.attest) ~= "table" then s.attest = {} end
	if type(s.lww) ~= "table" then s.lww = {} end
	if type(s.floor) ~= "table" then s.floor = {} end
	if type(s.applied) ~= "table" then s.applied = {} end
	if type(s.applied.o) ~= "table" then s.applied.o = {} end
	if type(s.applied.i) ~= "table" then s.applied.i = {} end
end

-- The store for the current guild. Created lazily only for guilded clients once initialized.
function J:Get()
	if type(CommDKP_DB) ~= "table" then return nil end
	local gk = self:Key()
	if not gk then return nil end
	local root = rawget(CommDKP_DB, "__gsync")
	local s = type(root) == "table" and root[gk] or nil
	if type(s) == "table" then
		if type(s.schema) == "number" and s.schema > GS.SCHEMA then
			if not J.readOnly then
				J.readOnly = true
				local L = core.L
				print(L and L.GSYNC_READONLY or "GuildSync: data written by a newer version; sync is read-only.")
			end
			return s
		end
		FillStore(s)
		return s
	end
	if not core.Initialized or J.readOnly then return nil end
	if type(root) ~= "table" then
		if root ~= nil then rawset(CommDKP_DB, "__gsyncInvalid", root) end   -- preserve, never discard
		root = {}
		rawset(CommDKP_DB, "__gsync", root)
	end
	s = NewStore()
	root[gk] = s
	return s
end

function J:Ready()
	return self:Get() ~= nil and not J.readOnly
end

-- Read-only lookup: never creates anything.
local function Peek(self)
	if type(CommDKP_DB) ~= "table" then return nil end
	local gk = self:Key()
	local root = rawget(CommDKP_DB, "__gsync")
	if not gk or type(root) ~= "table" then return nil end
	local s = root[gk]
	return type(s) == "table" and s or nil
end

function J:Has(c, s)
	local st = Peek(self)
	local ch = st and type(st.log) == "table" and st.log[c]
	return type(ch) == "table" and ch[s] ~= nil
end

function J:Op(c, s)
	local st = Peek(self)
	local ch = st and type(st.log) == "table" and st.log[c]
	return type(ch) == "table" and ch[s] or nil
end

function J:IsApplied(op)
	local st = Peek(self)
	if not (st and type(op) == "table" and type(st.applied) == "table" and type(st.applied.o) == "table") then return false end
	return st.applied.o[tostring(op.c) .. SEP .. tostring(op.s)] == true
end

function J:HasIndex(team, index)
	local st = Peek(self)
	if not (st and type(st.applied) == "table" and type(st.applied.i) == "table") then return false end
	return st.applied.i[tostring(team) .. SEP .. tostring(index)] ~= nil
end

-- Contiguous verified vv per chain: { [c] = { s = n, h = hex } } (read copy).
function J:VV()
	local st = Peek(self)
	local out = {}
	if st and type(st.vv) == "table" then
		for c, e in pairs(st.vv) do
			if type(e) == "table" then out[c] = { s = e.s, h = e.h } end
		end
	end
	return out
end

function J:Observe(L)
	local st = self:Get()
	if st and not J.readOnly and type(L) == "number" and L > st.lamport then st.lamport = L end
end
