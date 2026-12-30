--[[
	CDKP-095 (AD-95): the Recipes and Tier Tokens bid slots. Classification and the "unset uses Other" read rule.
	Read only: never writes core.DB, never sends. Loads before Modules/SpecTier.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP

local B = {}
CommDKP.BidSlots = B
B.INHERITS = { Recipes = true, TierTokens = true }           -- unset = the table's Other value

local CLASS_RECIPE, CLASS_MISC, SUB_JUNK, EPIC = 9, 15, 0, 4
local NOT_EQUIPPABLE = "INVTYPE_NON_EQUIP_IGNORE"
local POLL = 0.25

local function IsSecret(v)
	return issecretvalue ~= nil and v ~= nil and issecretvalue(v) and true or false
end

-- What slot key costs in t (a MinBidBySlot / MaxBidBySlot table). key nil = Other. 0 is a value; only nil falls back.
function B.Value(t, key)
	local v
	if key then v = t[key] end
	if v == nil and (key == nil or B.INHERITS[key]) then v = t.Other end
	return v
end

-- { { name, token }, ... }, longest name first ("Demon Hunter" is taken before "Hunter")
local classNames
local function ClassNames()
	if classNames then return classNames end
	local out = {}
	for _, names in ipairs({ LOCALIZED_CLASS_NAMES_MALE or {}, LOCALIZED_CLASS_NAMES_FEMALE or {} }) do
		for token, name in pairs(names) do
			if type(name) == "string" and name ~= "" then out[#out + 1] = { name, token } end
		end
	end
	if #out == 0 then return out end
	table.sort(out, function(a, b)
		if #a[1] ~= #b[1] then return #a[1] > #b[1] end
		if a[1] ~= b[1] then return a[1] < b[1] end
		return a[2] < b[2]
	end)
	classNames = out
	return out
end

local function CountClasses(list)
	local seen, n = {}, 0
	for _, c in ipairs(ClassNames()) do
		local from, to = list:find(c[1], 1, true)
		if from then
			list = list:sub(1, from - 1) .. "\1" .. list:sub(to + 1)
			if not seen[c[2]] then
				seen[c[2]] = true
				n = n + 1
			end
		end
	end
	return n
end

-- Number of classes on the item's "Classes: ..." line, or nil when there is no readable line (yet).
local function RestrictedClasses(id)
	local fmt = ITEM_CLASSES_ALLOWED                         -- "Classes: %s" in the client's language
	local api = C_TooltipInfo and C_TooltipInfo.GetItemByID
	if type(fmt) ~= "string" or not api then return nil end
	local head, tail = fmt:match("^(.-)%%%d*%$?s(.*)$")
	if not head or head .. tail == "" then return nil end
	local ok, data = pcall(api, id)
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
	for _, line in ipairs(data.lines) do
		local text = line.leftText
		if not IsSecret(text) and type(text) == "string" then
			text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:]*:", ""):gsub("|r", "")
			if #text > #head + #tail and text:sub(1, #head) == head and (tail == "" or text:sub(-#tail) == tail) then
				local n = CountClasses(text:sub(#head + 1, #text - #tail))
				return n > 0 and n or nil
			end
		end
	end
	return nil
end

local known = {}                                             -- [itemID] = slot key, or false (no special slot); session only

-- Slot key ("Recipes" | "TierTokens") or nil, and whether that answer is final. Not final: item data is still loading.
function B.Of(item)
	local instant = C_Item and C_Item.GetItemInfoInstant
	if item == nil or IsSecret(item) or not instant then return nil, true end
	local id, _, _, equipLoc, _, classID, subClassID = instant(item)   -- client data: works for an uncached item
	if not id or not classID then return nil, true end
	local hit = known[id]
	if hit ~= nil then return hit or nil, true end

	local slot = false
	if classID == CLASS_RECIPE then
		slot = "Recipes"
	elseif classID == CLASS_MISC and subClassID == SUB_JUNK and equipLoc == NOT_EQUIPPABLE then
		local _, _, quality = C_Item.GetItemInfo(id)         -- nil while uncached; the call also requests the data
		if quality == nil then return nil, false end
		if quality == EPIC then
			local n = RestrictedClasses(id)
			if not n then return nil, false end              -- no class line (yet): Other for now, asked again next time
			if n >= 2 then slot = "TierTokens" end
		end
	end
	known[id] = slot
	return slot or nil, true
end

-- Runs fn exactly once: now if the item's slot is final, else as soon as it is, else after `seconds`.
function B.WhenReady(item, seconds, fn)
	local left = math.floor(seconds / POLL)
	local function try()
		local _, ready = B.Of(item)
		if ready or left <= 0 then return fn() end
		left = left - 1
		C_Timer.After(POLL, try)
	end
	try()
end
