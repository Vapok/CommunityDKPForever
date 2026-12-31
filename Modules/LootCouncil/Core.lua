--[[
	Loot Council core (AD-86 §4, §5.1-5.2, §6.3, CDKP-084 chunk 86M): equipped-slot map and token codec, response
	codes, wire codecs and strict validators, council membership adapters and the 30-day loot count.
	No frames, events, sends or SavedVariables writes at load. Membership writes go only through SetPromoted, which
	routes to PRM.TeamInfo / GS.TeamInfo. The live session engine is Session.lua.
	Load order: after Modules/LootDrop/LootTest.lua. Every other module is looked up at call time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.LootCouncil = CommDKP.LootCouncil or {}
local LC = CommDKP.LootCouncil

local type, tostring, tonumber, pairs, ipairs, select, pcall = type, tostring, tonumber, pairs, ipairs, select, pcall
local floor, ceil, max = math.floor, math.ceil, math.max
local sort = table.sort

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) and true or false
end

local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

------------------------------------------------
-- §5.1 responses. rank: table sort order (passes are listed apart). lcr: the stored award reason.
------------------------------------------------
LC.RESPONSE_ORDER = { "bis", "major", "minor", "os", "pass" }
LC.RESPONSES = {
	bis   = { key = "LC_RESP_BIS",   text = "BiS",      lcr = "BiS",   color = "FFD100", rank = 1 },
	major = { key = "LC_RESP_MAJOR", text = "Major",    lcr = "Major", color = "6CCB5F", rank = 2 },
	minor = { key = "LC_RESP_MINOR", text = "Minor",    lcr = "Minor", color = "40BFE6", rank = 3 },
	os    = { key = "LC_RESP_OS",    text = "Off Spec", lcr = "OS",    color = "8C97A6", rank = 4 },
	pass  = { key = "LC_RESP_PASS",  text = "Pass",                    color = "9A8A70" },
}
LC.LCR_VALUES = { BiS = true, Major = true, Minor = true, OS = true, Bank = true, DE = true }

function LC.ResponseLabel(r)
	local def = LC.RESPONSES[r]
	if not def then return "-" end
	return LK(def.key, def.text)
end

------------------------------------------------
-- §4.1 slot map (WoW Forever 1.60.1, probe-verified)
------------------------------------------------
LC.SLOT_FALLBACK = {
	HeadSlot = 1, NeckSlot = 2, ShoulderSlot = 3, ShirtSlot = 4, ChestSlot = 5, WaistSlot = 6, LegsSlot = 7,
	FeetSlot = 8, WristSlot = 9, HandsSlot = 10, Finger0Slot = 11, Finger1Slot = 12, Trinket0Slot = 13,
	Trinket1Slot = 14, BackSlot = 15, MainHandSlot = 16, SecondaryHandSlot = 17, RangedSlot = 18, TabardSlot = 19,
}

local SLOT_LABEL = {
	Finger0Slot = { "LC_SLOT_FINGER1", "Finger 1" },   Finger1Slot = { "LC_SLOT_FINGER2", "Finger 2" },
	Trinket0Slot = { "LC_SLOT_TRINKET1", "Trinket 1" }, Trinket1Slot = { "LC_SLOT_TRINKET2", "Trinket 2" },
	MainHandSlot = { "LC_SLOT_MAINHAND", "Main Hand" }, SecondaryHandSlot = { "LC_SLOT_OFFHAND", "Off Hand" },
	RangedSlot = { "LC_SLOT_RANGED", "Ranged" },
}

local RANGED = { "RangedSlot" }
LC.EQUIP_SLOTS = {
	INVTYPE_HEAD = { "HeadSlot" },       INVTYPE_NECK = { "NeckSlot" },      INVTYPE_SHOULDER = { "ShoulderSlot" },
	INVTYPE_BODY = { "ShirtSlot" },      INVTYPE_CHEST = { "ChestSlot" },    INVTYPE_ROBE = { "ChestSlot" },
	INVTYPE_WAIST = { "WaistSlot" },     INVTYPE_LEGS = { "LegsSlot" },      INVTYPE_FEET = { "FeetSlot" },
	INVTYPE_WRIST = { "WristSlot" },     INVTYPE_HAND = { "HandsSlot" },
	INVTYPE_FINGER = { "Finger0Slot", "Finger1Slot" },
	INVTYPE_TRINKET = { "Trinket0Slot", "Trinket1Slot" },
	INVTYPE_CLOAK = { "BackSlot" },
	INVTYPE_WEAPON = { "MainHandSlot", "SecondaryHandSlot" },
	INVTYPE_2HWEAPON = { "MainHandSlot", "SecondaryHandSlot" },     -- off hand only when occupied (Δ84.6)
	INVTYPE_WEAPONMAINHAND = { "MainHandSlot" },
	INVTYPE_WEAPONOFFHAND = { "SecondaryHandSlot" }, INVTYPE_SHIELD = { "SecondaryHandSlot" },
	INVTYPE_HOLDABLE = { "SecondaryHandSlot" },
	INVTYPE_RANGED = RANGED, INVTYPE_RANGEDRIGHT = RANGED, INVTYPE_THROWN = RANGED, INVTYPE_RELIC = RANGED,
	INVTYPE_TABARD = { "TabardSlot" },
}

local slotIds = {}

-- Slot id for a slot name, resolved once. RangedSlot gets no fallback when the client API rejects it.
function LC.SlotID(name)
	local hit = slotIds[name]
	if hit ~= nil then return hit or nil end
	local id
	if GetInventorySlotInfo then
		local ok, v = pcall(GetInventorySlotInfo, name)
		if ok and type(v) == "number" then id = v end
		if not id and name ~= "RangedSlot" then id = LC.SLOT_FALLBACK[name] end
	else
		id = LC.SLOT_FALLBACK[name]
	end
	slotIds[name] = id or false
	return id
end

function LC.SlotLabel(name)
	local def = SLOT_LABEL[name]
	if def then return LK(def[1], def[2]) end
	if type(name) ~= "string" then return "" end
	local stock = _G[name:upper()]                                 -- HEADSLOT, NECKSLOT, ...
	if type(stock) == "string" and stock ~= "" then return stock end
	return (name:gsub("Slot$", ""))
end

local function Occupied(slot)
	local link = slot and GetInventoryItemLink and GetInventoryItemLink("player", slot)
	return IsSecret(link) or link ~= nil
end

-- { { slot = id, name = slotName, label = text }, ... } for an equipLoc; empty for non-equippable items (Δ84.7).
function LC.SlotsFor(equipLoc)
	local out = {}
	if type(equipLoc) ~= "string" or IsSecret(equipLoc) then return out end
	for _, name in ipairs(LC.EQUIP_SLOTS[equipLoc] or {}) do
		local id = LC.SlotID(name)
		local skip = equipLoc == "INVTYPE_2HWEAPON" and name == "SecondaryHandSlot" and not Occupied(id)
		if id and not skip then out[#out + 1] = { slot = id, name = name, label = LC.SlotLabel(name) } end
	end
	return out
end

function LC.EquipSlots(link)
	local fn = C_Item and C_Item.GetItemInfoInstant
	if not fn or link == nil or IsSecret(link) then return {} end
	local ok, _, _, _, equipLoc = pcall(fn, link)
	if not ok then return {} end
	return LC.SlotsFor(equipLoc)
end

------------------------------------------------
-- §4.2 token codec: id[:enchant[:suffix]], "0" = empty, "-" = unavailable. Never a link.
------------------------------------------------
local TOKEN_MAX = 24

function LC.Token(slot)
	if not (slot and GetInventoryItemLink) then return "-" end
	local link = GetInventoryItemLink("player", slot)
	if IsSecret(link) then return "-" end                          -- before any compare or concat
	if link == nil then return "0" end
	if type(link) ~= "string" then return "-" end
	local s = link:match("Hitem:([%-%d:]+)")                       -- no leading pipe: tolerates the "|cnIQ...:" prefix
	if not s then return "-" end
	local f = { strsplit(":", s) }                                 -- id, ench, gem1-4, suffix, ...
	local id, ench, suf = tonumber(f[1]), tonumber(f[2]) or 0, tonumber(f[7]) or 0
	if not id or id <= 0 then return "-" end
	local tok = (suf ~= 0 and (id .. ":" .. ench .. ":" .. suf)) or (ench ~= 0 and (id .. ":" .. ench)) or tostring(id)
	return #tok <= TOKEN_MAX and tok or "-"
end

-- Receive grammar.
function LC.ValidToken(tok)
	if IsSecret(tok) or type(tok) ~= "string" or #tok > TOKEN_MAX then return false end
	if tok == "-" then return true end
	return (tok:match("^%d+$") or tok:match("^%d+:%d+$") or tok:match("^%d+:%d+:%-?%d+$")) ~= nil
end

-- id, enchant, suffix of an item token; nil for "0", "-" or bad grammar.
function LC.ParseToken(tok)
	if not LC.ValidToken(tok) then return nil end
	local a, b, c = strsplit(":", tok)
	local id = tonumber(a)
	if not id or id <= 0 then return nil end
	return id, tonumber(b) or 0, tonumber(c) or 0
end

-- Item string for GameTooltip:SetHyperlink. Fields 3-6 are the gems, so the suffix is field 7.
function LC.TokenLink(tok)
	local id, ench, suf = LC.ParseToken(tok)
	if not id then return nil end
	return "item:" .. id .. ":" .. ench .. ":0:0:0:0:" .. suf
end

------------------------------------------------
-- §5.2 field validators
------------------------------------------------
local CID_MAX, NAME_MAX, LINK_MAX, NOTE_CHARS, NOTE_BYTES, DATA_MAX = 16, 64, 255, 40, 80, 255
LC.DATA_MAX = DATA_MAX

local function IsText(s, maxBytes, allowEmpty)
	if IsSecret(s) or type(s) ~= "string" or #s > maxBytes then return false end
	if s == "" then return allowEmpty == true end
	return s:find("[%z\1-\31\127]") == nil
end

local function IsName(s, allowEmpty)
	return IsText(s, NAME_MAX, allowEmpty) and s:find("|", 1, true) == nil
end

local function IsNote(s)
	local TI = CommDKP.PRM and CommDKP.PRM.TeamInfo
	return TI ~= nil and TI.IsCleanText(s, NOTE_CHARS, NOTE_BYTES, true)   -- fail closed when missing
end

local function IsCid(s)
	return IsText(s, CID_MAX) and s:find("|", 1, true) == nil
end

local function IsResponse(r)
	return not IsSecret(r) and type(r) == "string" and LC.RESPONSES[r] ~= nil
end

local function IsInt(v, lo, hi)
	return not IsSecret(v) and type(v) == "number" and v >= lo and v <= hi and v == floor(v)
end

function LC.Cid(itemID)
	local now = GetServerTime and GetServerTime() or 0
	return (tostring(itemID or 0) .. "." .. (now % 1000000)):sub(1, CID_MAX)
end

------------------------------------------------
-- §5.2 raider / council -> owner: tab-separated text on CommDKPBidder
------------------------------------------------
function LC.EncodeResponse(cid, r, e1, e2, note)
	e2, note = e2 or "", note or ""
	if not (IsCid(cid) and IsResponse(r) and LC.ValidToken(e1) and (e2 == "" or LC.ValidToken(e2))) then return nil end
	local TI = CommDKP.PRM and CommDKP.PRM.TeamInfo
	if not TI or IsSecret(note) then return nil end
	note = (TI.Sanitize(note, NOTE_CHARS, NOTE_BYTES))
	return table.concat({ "LC1", cid, r, e1, e2, note }, "\t")
end

function LC.EncodeVote(cid, candidate)
	candidate = candidate or ""
	if not (IsCid(cid) and IsName(candidate, true)) then return nil end
	return table.concat({ "LCV", cid, candidate }, "\t")
end

function LC.EncodeResync(cid)
	if not IsCid(cid) then return nil end
	return "LCQ\t" .. cid
end

function LC.IsFrame(text)
	if IsSecret(text) or type(text) ~= "string" then return false end
	local head = text:match("^(LC[1VQ])\t")
	return head ~= nil
end

-- msg table, or nil and "other" (not an LC frame, e.g. an old client's numeric bid) / "bad".
function LC.DecodeBidder(text)
	if not LC.IsFrame(text) then return nil, "other" end
	if #text > DATA_MAX then return nil, "bad" end
	local f = {}
	for field in (text .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = field end
	local k, c = f[1], f[2]
	if not IsCid(c) then return nil, "bad" end
	if k == "LCQ" then
		if #f == 2 then return { k = k, c = c } end
	elseif k == "LCV" then
		if #f == 3 and IsName(f[3], true) then return { k = k, c = c, p = f[3] } end
	elseif k == "LC1" then
		if #f == 6 and IsResponse(f[3]) and LC.ValidToken(f[4]) and (f[5] == "" or LC.ValidToken(f[5])) and IsNote(f[6]) then
			return { k = k, c = c, r = f[3], e1 = f[4], e2 = f[5], o = f[6] }
		end
	end
	return nil, "bad"
end

------------------------------------------------
-- §5.2 / §9 owner -> group: tables on CommDKPLCouncil (Guild) / live code LC (Teams)
------------------------------------------------
local STATE = {
	S = function(d)
		if not (IsText(d.i, LINK_MAX) and d.i:find("item:", 1, true) and IsInt(d.n, 1, 999) and IsInt(d.t, 1, 999)
			and not IsSecret(d.tb) and type(d.tb) == "boolean" and IsName(d.o)) then return nil end
		if IsSecret(d.tm) or not (d.tm == nil or d.tm == "auto" or d.tm == "player") then return nil end
		-- AD-98 §3.1: q = copy count, 2..10. Anything else reads as absent; the frame is never rejected for it.
		local q = IsInt(d.q, 2, 10) and d.q or nil
		return { i = d.i, n = d.n, t = d.t, tb = d.tb, tm = d.tm, o = d.o, q = q }
	end,
	R = function(d)
		if not (IsName(d.p) and IsText(d.cl, 12) and d.cl:match("^%u+$") and IsResponse(d.r) and IsNote(d.o)
			and LC.ValidToken(d.e1) and not IsSecret(d.e2) and (d.e2 == "" or LC.ValidToken(d.e2))) then return nil end
		if IsSecret(d.g) or not (d.g == nil or d.g == 1) then return nil end
		return { p = d.p, cl = d.cl, r = d.r, o = d.o, e1 = d.e1, e2 = d.e2, g = d.g }
	end,
	V = function(d)
		if IsName(d.w) and IsName(d.p, true) then return { w = d.w, p = d.p } end
	end,
	T = function(d)
		if IsName(d.p) and IsInt(d.v, 1, 100) then return { p = d.p, v = d.v } end
	end,
	TC = function() return {} end,
	C = function() return {} end,
	X = function(d)
		if IsSecret(d.s) or not (d.s == "award" or d.s == "skip") then return nil end
		if not (d.w == nil or IsName(d.w, true)) then return nil end
		if IsSecret(d.r) or not (d.r == nil or d.r == "" or LC.LCR_VALUES[d.r]) then return nil end
		return { s = d.s, w = d.w, r = d.r }
	end,
}

-- A fresh copy holding only the known fields, or nil, why. Owner pinning (from == S.o) belongs to the session.
function LC.CheckState(data)
	if IsSecret(data) or type(data) ~= "table" then return nil, "type" end
	local k = data.k
	if IsSecret(k) or type(k) ~= "string" or not STATE[k] then return nil, "kind" end
	if not IsCid(data.c) then return nil, "cid" end
	local out = STATE[k](data)
	if not out then return nil, "field" end
	out.k, out.c = k, data.c
	return out
end

function LC.DataSize(data)
	return #LibStub:GetLibrary("AceSerializer-3.0"):Serialize(data)
end

-- The validated frame, fitted to DATA_MAX: an S link shrinks to its item string, an R note is cut. nil if it cannot.
function LC.EncodeState(data)
	local out, why = LC.CheckState(data)
	if not out then return nil, why end
	local size = LC.DataSize(out)
	if size <= DATA_MAX then return out end
	if out.k == "S" then
		local payload = out.i:match("Hitem:([%-%d:]+)")
		if payload then out.i = "item:" .. payload; size = LC.DataSize(out) end
	elseif out.k == "R" then
		local TI = CommDKP.PRM.TeamInfo
		while size > DATA_MAX and #out.o > 0 do
			out.o = (TI.Utf8Cut(out.o, NOTE_CHARS, max(0, #out.o - max(1, ceil((size - DATA_MAX) / 2)))))
			size = LC.DataSize(out)
		end
	end
	if size > DATA_MAX then return nil, "size" end
	return out
end

------------------------------------------------
-- D-86.6 council membership. ctx nil = the execution context.
------------------------------------------------
local function Ctx(ctx)
	local PRM = CommDKP.PRM
	return ctx or (PRM and PRM:GetExecContext()) or nil
end

local function IsTeamCtx(ctx)
	return ctx ~= nil and ctx.mode == "PRM"
end

-- AD-91 §7.3 / §7.5: nobody holds council authority in a Guest Team, whatever their guild rank or the record says.
local function IsForeignCtx(ctx)
	local PRM = CommDKP.PRM
	return IsTeamCtx(ctx) and PRM ~= nil and PRM.IsForeign ~= nil and PRM.IsForeign(ctx.teamId) == true
end

-- Runs fn under ctx; nil when the context is no longer valid.
local function InCtx(ctx, fn, ...)
	local PRM = CommDKP.PRM
	if PRM and ctx then return PRM:WithContext(ctx, fn, ...) end
	return fn(...)
end

local function GuildIdx()
	return InCtx(CommDKP.PRM and CommDKP.PRM.GM_CTX, function() return tostring(CommDKP:GetCurrentTeamIndex()) end)
end

local function IsPlayerArg(name)
	return not IsSecret(name) and type(name) == "string" and name ~= ""
end

-- Officers (Guild) / Leader, Co-Leader, Master Looter (Teams). They cannot be demoted from the roster menu.
function LC:IsAuto(name, ctx)
	name = name or CommDKP:GetPlayerName()
	if not IsPlayerArg(name) then return false end
	ctx = Ctx(ctx)
	if IsForeignCtx(ctx) then return false end
	return CommDKP:CanManage("any.officer", name, ctx) and true or false
end

function LC:CanPromote(ctx)
	return CommDKP:CanManage("lc.edit", nil, Ctx(ctx)) and true or false
end

-- team: Guild team index of the session; nil = the local one. Ignored in a team context.
function LC:IsPromoted(name, ctx, team)
	if not IsPlayerArg(name) then return false end
	ctx = Ctx(ctx)
	if IsForeignCtx(ctx) then return false end
	if IsTeamCtx(ctx) then
		local TI = CommDKP.PRM.TeamInfo
		local team = CommDKP.PRM:ResolveTeam(ctx.teamId)
		return (TI and team and TI.IsPromoted(team, name)) and true or false
	end
	local TI = CommDKP.GuildSync and CommDKP.GuildSync.TeamInfo
	local idx = TI and (team or GuildIdx())
	return (idx and TI.IsPromoted(idx, name)) and true or false
end

-- The record is on, whether or not the player is still in the guild (AD-91 §13). For display and the
-- add/remove choice only: never grants authority, that is IsPromoted.
function LC:IsListed(name, ctx)
	if not IsPlayerArg(name) then return false end
	ctx = Ctx(ctx)
	if IsTeamCtx(ctx) then return self:IsPromoted(name, ctx) end
	local TI = CommDKP.GuildSync and CommDKP.GuildSync.TeamInfo
	local idx = TI and GuildIdx()
	if not idx then return false end
	for _, listed in ipairs(TI.CouncilList(idx)) do
		if CommDKP:SamePlayer(listed, name) then return true end
	end
	return false
end

function LC:IsCouncil(who, ctx, team)
	ctx = Ctx(ctx)
	who = who or CommDKP:GetPlayerName()
	return self:IsAuto(who, ctx) or self:IsPromoted(who, ctx, team)
end

local function ReportFailure(why)
	if why == "guest" then return end                          -- TI:SetCouncil already printed it
	local text
	if why == "role" then text = LK("CTEAM_INFO_NOEDIT", "Could not save: you can no longer edit this team.")
	elseif why == "roster" then text = LK("LC_NOT_ROSTER", "Not on roster.")
	elseif why == "lc_full" then text = LK("LC_FULL", "Council is full.")
	elseif why == "notready" then text = LK("CTEAM_GSCHED_NOTREADY", "Guild sync is not ready yet. Try again in a moment.")
	else text = "Could not save: " .. tostring(why) end
	CommDKP:Print(text)
end

-- done(ok, why) is optional; a failure is printed either way.
function LC:SetPromoted(name, on, done, ctx)
	ctx = Ctx(ctx)
	local function Done(ok, why)
		if not ok then
			ReportFailure(why)
		elseif IsTeamCtx(ctx) then
			local tab = CommDKP.PRM.TeamTab
			if tab and tab.Refresh then tab:Refresh() end           -- Guild refreshes through TI:NoteChanged
		end
		if done then done(ok, why) end
	end
	if not IsPlayerArg(name) then return Done(false, "roster") end
	if IsTeamCtx(ctx) then
		local TI = CommDKP.PRM.TeamInfo
		if not TI then return Done(false, "notready") end
		return TI:SetCouncil(ctx.teamId, name, on, Done)
	end
	local TI = CommDKP.GuildSync and CommDKP.GuildSync.TeamInfo
	local idx = TI and GuildIdx()
	if not idx then return Done(false, "notready") end
	return TI:SetCouncil(idx, name, on, Done)
end

------------------------------------------------
-- §6.3 30-day count, from this client's own loot bucket. No wire cost.
------------------------------------------------
local RECENT_WINDOW, RECENT_LIST = 2592000, 5
local recentCache = setmetatable({}, { __mode = "k" })          -- [loot] = { ver, byName = { [name] = rec } }

local function Counts(e)
	return type(e) == "table" and not e.deletes and not e.deletedby and not e.hidden and e.p1e == nil
		and e.lcr ~= "Bank" and e.lcr ~= "DE"
end

local function ScanRecent(key)
	local loot = CommDKP:GetTable(CommDKP_Loot, true)
	if type(loot) ~= "table" then return 0, {} end
	local byPlayer, _, ver = CommDKP:HistIndex_Loot(loot)
	local cutoff = (GetServerTime and GetServerTime() or 0) - RECENT_WINDOW
	local cache = recentCache[loot]
	if not cache or cache.ver ~= ver then cache = { ver = ver, byName = {} }; recentCache[loot] = cache end
	local rec = cache.byName[key]
	if rec and (rec.oldest == nil or rec.oldest >= cutoff) then return rec.count, rec.newest end

	local rows, oldest = {}, nil
	for _, e in ipairs(byPlayer[key] or {}) do
		local date = Counts(e) and tonumber(e.date)
		if date and date >= cutoff then
			rows[#rows + 1] = { item = e.loot, date = date }
			if not oldest or date < oldest then oldest = date end
		end
	end
	sort(rows, function(a, b) return a.date > b.date end)
	local newest = {}
	for i = 1, RECENT_LIST do newest[i] = rows[i] end
	cache.byName[key] = { count = #rows, newest = newest, oldest = oldest }
	return #rows, newest
end

-- count, newest { { item, date }, ... } (at most 5, newest first). The list is cached: callers must not modify it.
function LC.Recent30(player, ctx)
	if not IsPlayerArg(player) then return 0, {} end
	local name = CommDKP:NormalizeName(player)
	if not name or name == "" then return 0, {} end
	local count, newest = InCtx(Ctx(ctx), ScanRecent, name:lower())
	return count or 0, newest or {}
end
