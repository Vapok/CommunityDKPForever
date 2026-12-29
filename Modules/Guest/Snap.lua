--[[
	Guild Guest Pass snapshot (AD-91 §5.5, CDKP-091 chunk 91-14). Pure: the caller (Serve) passes the source
	tables and the caller (Pull) passes received rows; nothing here reads or writes saved data.
	Sections: M (team), O (officers, rank names), P (prices), R (roster), H<w> / L<w> (history by week).
	Every row is built field by field from a whitelist, on both ends: officer notes and any other key never leave.
	Sums are GuildSync.Snapshot s1 sums. A sum proves the rows arrived whole; it is not authentication.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM

CommDKP.Guest = CommDKP.Guest or {}
CommDKP.Guest.Snap = CommDKP.Guest.Snap or {}
local Snap = CommDKP.Guest.Snap

Snap.FMT = 1
Snap.WEEK = 604800
Snap.HIST_CAP = 2500                       -- the shipped row cap, applied by the guest to its own copy
Snap.MAX_ENCODED = 3 * 1024 * 1024         -- per team; above it stored bid lists are left out, never rows
Snap.PAGE_RAW = 6000                       -- raw bytes per compressed page when measuring
Snap.HI_MAX = 104                          -- sections listed one by one in HI (it has to fit one page)
Snap.BLOCK_WEEKS = 26                      -- older history goes in HI as one digest per block

local floor, sort, concat = math.floor, table.sort, table.concat
local MAX_STR, MAX_DEPTH, MAX_NODES = 16384, 6, 4096
local BID_LISTS = { "bids", "rolls", "dkp", "dkplist" }

local function GSS()
	return CommDKP.GuildSync.Snapshot
end

------------------------------------------------
-- field validators: each returns the value to keep, or nil
------------------------------------------------
local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Str(v)
	if type(v) == "string" and not IsSecret(v) and #v <= MAX_STR then return v end
end

local function Num(v)
	if type(v) == "number" and not IsSecret(v) and v == v and v ~= math.huge and v ~= -math.huge then return v end
end

local function Bool(v)
	if type(v) == "boolean" and not IsSecret(v) then return v end
end

local function Scalar(v)                   -- a value stored as number, text or flag, depending on its writer
	local x = Num(v)
	if x ~= nil then return x end
	x = Str(v)
	if x ~= nil then return x end
	return Bool(v)
end

-- A bounded deep copy of a settings table. Reserved "__" keys and anything that is not plain data are dropped.
local function Deep(v, depth, budget)
	if type(v) ~= "table" then return Scalar(v) end
	if IsSecret(v) or depth > MAX_DEPTH then return nil end
	local out = {}
	for k, x in pairs(v) do
		budget.n = budget.n + 1
		if budget.n > MAX_NODES then break end
		if (Num(k) ~= nil or Str(k) ~= nil) and not (type(k) == "string" and k:sub(1, 2) == "__") then
			out[k] = Deep(x, depth + 1, budget)
		end
	end
	return out
end

local function Settings(v)
	if type(v) == "table" then return Deep(v, 1, { n = 0 }) end
end

-- A copy of src holding only the fields of spec, or nil when src is not a table.
local function Pick(src, spec)
	if type(src) ~= "table" or IsSecret(src) then return nil end
	local out = {}
	for key, check in pairs(spec) do
		local v = src[key]
		if v ~= nil then out[key] = check(v) end
	end
	return out
end

local function List(spec)
	return function(v)
		if type(v) ~= "table" or IsSecret(v) then return nil end
		local out = {}
		for i = 1, #v do
			local e = Pick(v[i], spec)
			if e then out[#out + 1] = e end
		end
		return out
	end
end

------------------------------------------------
-- §5.5 whitelists
------------------------------------------------
local SLOT = { day = Num, startMin = Num, durMin = Num, label = Str }
local SCHED = { slots = List(SLOT), note = Str }
local COLOR = { r = Num, g = Num, b = Num, hex = Str }

local META = {
	team = Str, guild = Str, DKPBonus = Settings, MinBidBySlot = Settings, MaxBidBySlot = Settings,
	modes = function(v)
		if type(v) == "table" then return Settings(GSS().StripModes(v)) end
	end,
	colors = function(v)
		if type(v) ~= "table" then return nil end
		local out = {}
		for class, c in pairs(v) do
			if Str(class) then out[class] = Pick(c, COLOR) end
		end
		return out
	end,
	sched = function(v) return Pick(v, SCHED) end,
}

local OFFICER = { n = Str, cl = Str, ri = Num }
local RANK = { ri = Num, rank = Str }

local PRICE = {
	k = Str, id = Str, item = Str, itemID = Scalar, link = Str, icon = Scalar,
	minbid = Scalar, maxbid = Scalar, lastbid = Scalar, disenchants = Scalar,
}

local ROSTER = {
	player = Str, class = Str, spec = Str, role = Str, dkp = Num, previous_dkp = Num,
	lifetime_gained = Num, lifetime_spent = Num, version = Scalar,
}

local HIST = {
	players = Str, dkp = Scalar, reason = Str, date = Num, index = Str, deletes = Str, deletedby = Str,
}

local BID = { bidder = Str, bid = Scalar, roll = Scalar, dkp = Scalar, spec = Str }

local LOOT = {
	player = Str, loot = Str, zone = Str, date = Num, boss = Str, cost = Scalar, index = Str, spec = Str,
	deletes = Str, deletedby = Str, reassigned = Bool, hidden = Bool, de = Scalar, lcr = Scalar,
	p1c = Num, p1t = Num, p1e = Str, p1p = Str, p1s = Str, p1d = Num, p1n = Num, p1k = Num,
	bids = List(BID), rolls = List(BID), dkp = List(BID), dkplist = List(BID),
}

------------------------------------------------
-- sections
------------------------------------------------
function Snap.Week(date)
	return floor(date / Snap.WEEK)
end

-- "M" | "O" | "R" | "P" | "H" | "L" (with the week), or nil.
function Snap.ParseId(id)
	if type(id) ~= "string" or IsSecret(id) or #id > 12 then return nil end
	if id == "M" or id == "O" or id == "R" or id == "P" then return id end
	local kind, week = id:match("^([HL])(%d+)$")
	if kind then return kind, tonumber(week) end
end

local RANKED = { M = 1, O = 2, R = 3, P = 4, H = 5, L = 6 }

-- The ids of a { [id] = anything } map in send order: M O R P, then history newest first.
function Snap.Order(secs)
	local ids = {}
	for id in pairs(secs) do
		if Snap.ParseId(id) then ids[#ids + 1] = id end
	end
	sort(ids, function(a, b)
		local ka, wa = Snap.ParseId(a)
		local kb, wb = Snap.ParseId(b)
		if wa and wb then
			if wa ~= wb then return wa > wb end
		end
		return RANKED[ka] < RANKED[kb]
	end)
	return ids
end

local function HasLists(row)
	for _, k in ipairs(BID_LISTS) do
		if row[k] ~= nil then return true end
	end
	return false
end

local function WithoutLists(row)
	local out = {}
	for k, v in pairs(row) do out[k] = v end
	for _, k in ipairs(BID_LISTS) do out[k] = nil end
	return out
end

local function HistoryRow(kind, row)
	if not GSS().CheckRow(kind, row) then return false end
	return Num(row.date) ~= nil and row.date >= 0
end

-- The projected copy of one row of a section kind, or nil when the row cannot be part of a snapshot.
function Snap.CopyRow(kind, row)
	if kind == "M" then
		return Pick(row, META)
	elseif kind == "O" then
		if type(row) ~= "table" then return nil end
		if row.n ~= nil then
			local out = Pick(row, OFFICER)
			return out and out.n and out.n ~= "" and out or nil
		end
		local out = Pick(row, RANK)
		return out and out.ri and out.rank and out or nil
	elseif kind == "P" then
		local out = Pick(row, PRICE)
		if not out or (out.k ~= "min" and out.k ~= "max") or (out.item == nil and out.id == nil) then return nil end
		return out
	elseif kind == "R" then
		local out = Pick(row, ROSTER)
		return out and GSS().CheckRow("R", out) and out or nil
	elseif kind == "H" then
		local out = Pick(row, HIST)
		return out and HistoryRow("H", out) and out or nil
	elseif kind == "L" then
		local out = Pick(row, LOOT)
		if not out then return nil end
		-- a row too large to check keeps everything but its bid lists: rows are never left out
		if not GSS().CheckRow("L", out) and HasLists(out) then out = WithoutLists(out) end
		return HistoryRow("L", out) and out or nil
	end
	return nil
end

local function SumOf(rows, tick)
	local S = GSS()
	local acc = S.NewSecAcc()
	for i = 1, #rows do
		S.SecAdd(acc, rows[i])
		if tick then tick() end
	end
	return S.SecFinish(acc)
end

------------------------------------------------
-- build (officer)
------------------------------------------------
local function ArrayOf(v)
	return type(v) == "table" and v or {}
end

-- The first complete week of a history table that is at the officer's limit, or nil.
local function FloorOf(rows, limit)
	rows, limit = ArrayOf(rows), tonumber(limit)
	if not limit or limit <= 0 or #rows < limit then return nil end
	local oldest
	for i = 1, #rows do
		local date = type(rows[i]) == "table" and Num(rows[i].date)
		if date and (not oldest or date < oldest) then oldest = date end
	end
	return oldest and Snap.Week(oldest) + 1 or nil
end

local function PriceRows(src, add)
	local function Each(map, k)
		local keys = {}
		for key, row in pairs(ArrayOf(map)) do
			if type(row) == "table" and not (type(key) == "string" and key:sub(1, 2) == "__") then keys[#keys + 1] = key end
		end
		sort(keys, function(a, b)
			if type(a) == type(b) then return a < b end
			return type(a) == "number"
		end)
		for _, key in ipairs(keys) do
			local row = Pick(map[key], PRICE)
			row.k, row.id = k, type(key) == "string" and key or nil
			add("P", "P", row)
		end
	end
	Each(src.minBids, "min")
	Each(src.maxBids, "max")
end

local function OfficerRows(src, add)
	for _, o in ipairs(ArrayOf(src.officers)) do add("O", "O", o) end
	local ranks = {}
	for ri in pairs(ArrayOf(src.ranks)) do
		if type(ri) == "number" then ranks[#ranks + 1] = ri end
	end
	sort(ranks)
	for _, ri in ipairs(ranks) do add("O", "O", { ri = ri, rank = src.ranks[ri] }) end
end

-- Compressed and channel-encoded bytes of the whole snapshot, page by page, and the raw serialized bytes.
-- Below `skipBelow` raw bytes nothing is compressed (deflate cannot make it that much bigger) and raw is returned.
function Snap.EncodedSize(secs, skipBelow, tick)
	local Serializer = LibStub:GetLibrary("AceSerializer-3.0")
	local LibDeflate = LibStub:GetLibrary("LibDeflate")
	local pages, parts, bytes, raw = {}, {}, 0, 0
	local function Flush()
		if #parts > 0 then pages[#pages + 1] = concat(parts) end
		parts, bytes = {}, 0
	end
	for _, id in ipairs(Snap.Order(secs)) do
		for _, row in ipairs(secs[id].rows) do
			local text = Serializer:Serialize(row)
			parts[#parts + 1] = text
			bytes, raw = bytes + #text, raw + #text
			if bytes >= Snap.PAGE_RAW then Flush() end
			if tick then tick() end
		end
		Flush()
	end
	if raw <= (skipBelow or 0) then return raw, raw end
	local total = 0
	local level = { level = 6 }
	for i = 1, #pages do
		total = total + #LibDeflate:EncodeForWoWAddonChannel(LibDeflate:CompressDeflate(pages[i], level))
		if tick then tick() end
	end
	return total, raw
end

--[[
	src = { team, guild, modes, DKPBonus, MinBidBySlot, MaxBidBySlot, colors, sched,
		officers = { { n, cl, ri } }, ranks = { [ri] = name }, roster, minBids, maxBids, hist, loot,
		histLimit, lootLimit }
	tick (optional) is called between units of work, so the caller may yield there.
	Returns { fmt, secs = { [id] = { rows = {...}, sum } }, order, floor|nil, n = rows, bl = 0|nil, skipped = n }.
--]]
function Snap.Build(src, tick)
	src = ArrayOf(src)
	local secs, n, skipped = {}, 0, 0

	local function Section(id)
		local s = secs[id]
		if not s then
			s = { rows = {} }
			secs[id] = s
		end
		return s.rows
	end
	local function add(kind, id, row)
		local copy = Snap.CopyRow(kind, row)
		if copy then
			local rows = Section(id)
			rows[#rows + 1] = copy
			n = n + 1
		else
			skipped = skipped + 1
		end
		if tick then tick() end
	end
	local function history(kind, list)
		for _, row in ipairs(ArrayOf(list)) do
			local date = type(row) == "table" and Num(row.date)
			if date and date >= 0 then
				add(kind, kind .. Snap.Week(date), row)
			else
				skipped = skipped + 1
			end
		end
	end

	-- the four fixed sections always exist, so an emptied one replaces the guest's copy
	for _, id in ipairs({ "M", "O", "R", "P" }) do Section(id) end
	add("M", "M", src)
	OfficerRows(src, add)
	for _, row in ipairs(ArrayOf(src.roster)) do add("R", "R", row) end
	PriceRows(src, add)
	history("H", src.hist)
	history("L", src.loot)

	local bl
	if Snap.EncodedSize(secs, Snap.MAX_ENCODED * 0.9, tick) > Snap.MAX_ENCODED then
		bl = 0
		for id, s in pairs(secs) do
			if Snap.ParseId(id) == "L" then
				for i = 1, #s.rows do s.rows[i] = WithoutLists(s.rows[i]) end
			end
		end
	end
	for _, s in pairs(secs) do s.sum = SumOf(s.rows, tick) end

	local f1, f2 = FloorOf(src.hist, src.histLimit), FloorOf(src.loot, src.lootLimit)
	local floorWeek = (f1 or f2) and math.max(f1 or 0, f2 or 0) or nil

	return { fmt = Snap.FMT, secs = secs, order = Snap.Order(secs), floor = floorWeek, n = n, bl = bl, skipped = skipped }
end

-- The MAN `secs` field: { [id] = { sum, rows = count } }.
function Snap.Manifest(snap)
	local out = {}
	for id, s in pairs(snap.secs) do out[id] = { sum = s.sum, rows = #s.rows } end
	return out
end

------------------------------------------------
-- what differs, and the floor (both ends)
------------------------------------------------
-- A history week below the officer's floor: the officer's table may be cut short there.
local function Below(id, floorWeek)
	local _, week = Snap.ParseId(id)
	return week ~= nil and floorWeek ~= nil and week < floorWeek
end

-- The section ids to send, in send order. secs = { [id] = { sum } }, held = the guest's { [id] = sum }.
-- A week below the floor is sent only to a guest who has no copy of it, so two limits cause no resend loop.
function Snap.Needs(secs, held, floorWeek)
	local out = {}
	held = ArrayOf(held)
	for _, id in ipairs(Snap.Order(secs)) do
		if held[id] == nil or (held[id] ~= secs[id].sum and not Below(id, floorWeek)) then out[#out + 1] = id end
	end
	return out
end

-- The held section ids the officer no longer has and the guest must remove, sorted in send order.
function Snap.Stale(secs, held, floorWeek)
	local gone = {}
	for id in pairs(ArrayOf(held)) do
		if secs[id] == nil and not Below(id, floorWeek) then gone[id] = true end
	end
	return Snap.Order(gone)
end

------------------------------------------------
-- HI: the newest sections one by one, older history as block digests (both ends)
------------------------------------------------
local function Block(week)
	return floor(week / Snap.BLOCK_WEEKS)
end

-- { [block] = { ids in send order } } for the history weeks below `cut`. A block whose weeks are all below
-- `from` is there with no ids.
local function Blocks(secs, from, cut)
	local out = {}
	for _, id in ipairs(Snap.Order(secs)) do
		local _, week = Snap.ParseId(id)
		if week and week < cut then
			local b = Block(week)
			out[b] = out[b] or {}
			if week >= from then out[b][#out[b] + 1] = id end
		end
	end
	return out
end

local function Digest(ids, sumOf)
	local parts = {}
	for i, id in ipairs(ids) do parts[i] = id .. "=" .. tostring(sumOf(id)) .. ";" end
	return PRM.Hash.H32_SHA(concat(parts))
end

-- The HI fields for the guest's held { [id] = sum } and stored floor: { sums, cut, lo, old }.
-- cut, lo and old are nil when every section fits in sums.
function Snap.HiSums(held, floorWeek)
	held = ArrayOf(held)
	local order, sums, count, cut = Snap.Order(held), {}, 0, nil
	local i, over = 1, false
	while i <= #order and not over do
		local _, week = Snap.ParseId(order[i])
		local last = i
		while week and order[last + 1] and select(2, Snap.ParseId(order[last + 1])) == week do last = last + 1 end
		if count + last - i + 1 > Snap.HI_MAX then
			over = true                        -- a week is never split
		else
			for j = i, last do sums[order[j]] = held[order[j]] end
			count, cut, i = count + last - i + 1, week or cut, last + 1
		end
	end
	if not over then return { sums = sums } end

	local lo, old = floorWeek or 0, {}
	for b, ids in pairs(Blocks(held, lo, cut)) do
		old[b] = Digest(ids, function(id) return held[id] end)
	end
	return { sums = sums, cut = cut, lo = lo, old = old }
end

-- What the officer sends for a HI: need (ids in send order), changed (the guest holds something the officer
-- does not: a stale listed id, or a block whose digest differs). "Same" needs neither.
function Snap.HiNeeds(secs, hi, floorWeek)
	hi = ArrayOf(hi)
	local held, cut = ArrayOf(hi.sums), hi.cut
	if not cut then
		return Snap.Needs(secs, held, floorWeek), #Snap.Stale(secs, held, floorWeek) > 0
	end

	local function Listed(map)                 -- the fixed sections and the weeks from cut on
		local out = {}
		for id, v in pairs(map) do
			local _, week = Snap.ParseId(id)
			if not week or week >= cut then out[id] = v end
		end
		return out
	end
	local newer, listed = Listed(secs), Listed(held)
	local send = {}
	for _, id in ipairs(Snap.Needs(newer, listed, floorWeek)) do send[id] = true end
	local changed = #Snap.Stale(newer, listed, floorWeek) > 0

	local from = math.max(hi.lo or 0, floorWeek or 0)
	local old = ArrayOf(hi.old)
	local mine, all = Blocks(secs, from, cut), Blocks(secs, 0, cut)
	local function Compare(b)
		local ids = mine[b] or {}
		if old[b] ~= Digest(ids, function(id) return secs[id].sum end) then
			changed = true
			for _, id in ipairs(ids) do send[id] = true end
		end
	end
	for b, ids in pairs(all) do
		if old[b] == nil then                  -- the guest holds nothing of this block
			for _, id in ipairs(ids) do send[id] = true end
		else
			Compare(b)
		end
	end
	for b in pairs(old) do
		if not all[b] and (b + 1) * Snap.BLOCK_WEEKS > from then Compare(b) end
	end
	return Snap.Order(send), changed
end

------------------------------------------------
-- verify (guest)
------------------------------------------------
-- The projected rows of one received section, or nil, "id" | "count" | "row" | "sum".
-- expect = its MAN entry { sum, rows }. The sum is taken over the rows as received, so a newer officer's extra
-- field does not fail the transfer; it is still dropped from what is returned.
function Snap.CheckSection(id, rows, expect, tick)
	local kind, week = Snap.ParseId(id)
	if not kind or type(rows) ~= "table" or type(expect) ~= "table" then return nil, "id" end
	local count = 0
	for _ in pairs(rows) do count = count + 1 end
	if count ~= #rows or count ~= expect.rows or (kind == "M" and count ~= 1) then return nil, "count" end

	local S = GSS()
	local acc, out = S.NewSecAcc(), {}
	for i = 1, count do
		local row = rows[i]
		if type(row) ~= "table" then return nil, "row" end
		local copy = Snap.CopyRow(kind, row)
		if not copy or (week and Snap.Week(copy.date) ~= week) then return nil, "row" end
		out[i] = copy
		S.SecAdd(acc, row)
		if tick then tick() end
	end
	if S.SecFinish(acc) ~= expect.sum then return nil, "sum" end
	return out
end

-- Every id of `need` must be present and whole. { [id] = rows }, or nil, reason, id.
function Snap.Verify(secs, need, got, tick)
	local out = {}
	for _, id in ipairs(need) do
		if not got[id] then return nil, "missing", id end
		local rows, why = Snap.CheckSection(id, got[id], secs[id], tick)
		if not rows then
			PRM:Trace("guest: section %s refused (%s)", tostring(id), why)
			return nil, why, id
		end
		out[id] = rows
	end
	return out
end

-- P rows back into the two saved price tables.
function Snap.PriceTables(rows)
	local mins, maxes = {}, {}
	for _, row in ipairs(ArrayOf(rows)) do
		local out = {}
		for k, v in pairs(row) do
			if k ~= "k" and k ~= "id" then out[k] = v end
		end
		local t = row.k == "max" and maxes or mins
		if row.id then t[row.id] = out else t[#t + 1] = out end
	end
	return mins, maxes
end

-- One newest-first history list from the verified week sections of a kind, cut to the row cap.
function Snap.History(kind, sections, cap)
	local out = {}
	cap = cap or Snap.HIST_CAP
	for _, id in ipairs(Snap.Order(sections)) do
		if Snap.ParseId(id) == kind then
			for _, row in ipairs(sections[id]) do
				if #out >= cap then return out end
				out[#out + 1] = row
			end
		end
	end
	return out
end
