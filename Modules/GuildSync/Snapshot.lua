--[[
	GuildSync snapshot data layer (AD-60 §3/§4.1/§7, CDKP-061 chunk 60A).
	Pure, headless-loadable helpers for the full-state repair path:
	  * section model + exact ordering (§3.2), row cursors that skip "__" keys and strip G (§3.3);
	  * s1 section checksum / t1 transport checksum (§7.4): math.fmod only (no `%`, no bit lib, no SHA), resumable;
	  * chunk codec (§4.1): one AceSerializer message per row, greedy packing, one-row-per-step decode;
	  * want-mask helpers (§4.1 SACK), CheckRow (§7.5), header validation (§7.1).
	Staging / commit / state machines live in later chunks and in SnapWire.lua.
	Load order: after Apply.lua (Journal, Digest already loaded), before SnapWire.lua. No WoW API call at load time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.Snapshot = GS.Snapshot or {}
local S = GS.Snapshot

local fmod = math.fmod
local sbyte, sformat = string.byte, string.format
local tsort = table.sort

-- §10 constants (single table, session-only state)
S.C = {
	REQ_JITTER = 10, REQ_COOLDOWN = 120, REQ_BACKOFF_MAX = 1800, OFFER_WAIT = 30, HDR_WAIT = 90, IDLE = 600,
	LOGIN_DELAY = 45, WATCH = 60, OFFER_TO_DELAY = 2, OFFER_DELAY = 6, OFFER_SPREAD = 4, SACK_WINDOW = 12,
	SACK_JITTER = 3, SREQ_MIN_GAP = 60, SERVE_COOLDOWN = 60, MAX_ROUNDS_HOUR = 6, CAPTURE_RETRIES = 2,
	HDR_BUILD_MAX = 60, CHUNK_RAW = 4096, ROW_MAX = 24000, ENC_LEVEL = 5, MAX_CHAINS = 256, HDR_MAX = 16000,
	OUT_MAX = 8388608, STAGE_MAX_BYTES = 16777216, STAGE_MAX_ROWS = 80000, PAGE_RESERVE = 8,
	TSUM_GROUPS = 512, ROWS_PER_CHECK = 32,
}
local C = S.C

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function IsInt(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v == math.floor(v)
end

local function IsFinite(v)
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-------------------------------------------------
-- 7.4 Checksums
-------------------------------------------------
local P1, P2, B1, B2 = 67108859, 67108837, 1000003, 999983   -- same primes as digest v2 (values only)

local function feed(h, v)
	h[1] = fmod(h[1] * B1 + v, P1)
	h[2] = fmod(h[2] * B2 + v, P2)
end

local function feedStr(h, s)
	feed(h, #s + 1)
	for i = 1, #s, 3 do
		local b1, b2, b3 = sbyte(s, i, i + 2)
		feed(h, b1 * 65536 + (b2 or 0) * 256 + (b3 or 0) + 1)
	end
end

local function IsReservedKey(k)
	return type(k) == "string" and k:sub(1, 1) == "_"
end

local function keyLess(a, b)
	local ta, tb = type(a), type(b)
	if ta ~= tb then return ta == "number" end
	return a < b
end

local function enc(h, v, depth)
	local t = type(v)
	if t == "boolean" then
		feed(h, v and 3 or 4)
	elseif t == "string" then
		feed(h, 1); feedStr(h, v)
	elseif t == "number" then
		feed(h, 2); feedStr(h, tostring(v))
	elseif t == "table" then
		if depth > 4 then feed(h, 7); return end
		local keys = {}
		for k in pairs(v) do
			local tk = type(k)
			if (tk == "number" or tk == "string") and not IsReservedKey(k) then keys[#keys + 1] = k end
		end
		tsort(keys, keyLess)
		feed(h, 5); feed(h, #keys + 1)
		for i = 1, #keys do
			local k = keys[i]
			enc(h, k, depth)
			enc(h, v[k], depth + 1)
		end
		feed(h, 6)
	else
		feed(h, 7)
	end
end

function S.RowSum(row)
	local h = { 0, 0 }
	feed(h, 257)
	enc(h, row, 1)
	return fmod(h[1] * h[1] + h[2], P1), fmod(h[2] * h[2] + h[1], P2)
end

function S.NewSecAcc()
	return { s1 = 0, s2 = 0, n = 0 }
end

function S.SecAdd(acc, row)
	local r1, r2 = S.RowSum(row)
	acc.s1 = fmod(acc.s1 + r1, P1)
	acc.s2 = fmod(acc.s2 + r2, P2)
	acc.n = acc.n + 1
end

function S.SecFinish(acc)
	return "s1" .. sformat("%07x%07x", fmod(acc.s1 * B1 + acc.n, P1), fmod(acc.s2 * B2 + acc.n, P2))
end

-- Resumable transport checksum. st = S.TSumNew(z); repeat until S.TSumStep(st, groups) == true; S.TSumFinish(st).
function S.TSumNew(z)
	local h = { 0, 0 }
	feed(h, 258)
	feed(h, #z + 1)
	return { h = h, z = z, pos = 1 }
end

-- Feeds up to `groups` 3-byte groups (default C.TSUM_GROUPS). Returns true when the whole string is consumed.
function S.TSumStep(st, groups)
	local h, z, pos = st.h, st.z, st.pos
	local n = #z
	local last = pos + (groups or C.TSUM_GROUPS) * 3 - 1
	if last > n then last = n end
	for i = pos, last, 3 do
		local b1, b2, b3 = sbyte(z, i, i + 2)
		feed(h, b1 * 65536 + (b2 or 0) * 256 + (b3 or 0) + 1)
	end
	st.pos = last + 1
	return st.pos > n
end

function S.TSumFinish(st)
	local h = st.h
	return "t1" .. sformat("%07x%07x", fmod(h[1] * h[1] + h[2], P1), fmod(h[2] * h[2] + h[1], P2))
end

function S.TSum(z)
	local st = S.TSumNew(z)
	S.TSumStep(st, #z + 1)
	return S.TSumFinish(st)
end

-------------------------------------------------
-- 3.2 / 3.3 Section model
-------------------------------------------------
S.TEAM_KINDS = { "R", "H", "L", "A", "M", "X" }
S.MAP_KIND = { A = true, M = true }

-- teams = array of team key strings (GS.Digest.TeamList() order). Returns ids in normative order.
function S.SectionIds(teams)
	local ids = { "G", "W" }
	for i = 1, #teams do
		local t = tostring(teams[i])
		for j = 1, #S.TEAM_KINDS do ids[#ids + 1] = t .. ":" .. S.TEAM_KINDS[j] end
	end
	return ids
end

-- id -> kind letter, team (nil for G / W); nil if the grammar is violated
function S.ParseId(id)
	if type(id) ~= "string" or #id > 40 then return nil end
	if id == "G" or id == "W" then return id, nil end
	local team, kind = id:match("^([%w_%-]+):([RHLAMX])$")
	if not team then return nil end
	return kind, team
end

local function StripModes(m)
	local out = {}
	if type(m) ~= "table" then return out end
	for k, v in pairs(m) do
		if k ~= "ZeroSumBank" and not IsReservedKey(k) then out[k] = GS.Journal.Copy(v) end
	end
	return out
end
S.StripModes = StripModes

-- The single G row from core.DB (§3.2). Fresh deep copy.
function S.BuildG(db)
	db = type(db) == "table" and db or {}
	local Copy = GS.Journal.Copy
	return {
		teams = Copy(db.teams) or {},
		modes = StripModes(db.modes),
		DKPBonus = Copy(db.DKPBonus) or {},
		raiders = Copy(db.raiders) or {},
		minSlots = Copy(db.MinBidBySlot) or {},
		maxSlots = Copy(db.MaxBidBySlot) or {},
	}
end

-- Row cursor over a section source. `src` is: for G the row itself; for map sections (A, M, W) a map;
-- for array sections (R, H, L, X) an array. Returns a function yielding one row per call (nil at the end).
-- Map rows are { k = key, v = value }; string keys starting with "__" are skipped (I-60.9).
function S.Cursor(kind, src)
	if kind == "G" then
		local done = false
		return function()
			if done or type(src) ~= "table" then return nil end
			done = true
			return src
		end
	end
	if kind == "A" or kind == "M" or kind == "W" then
		local k
		return function()
			if type(src) ~= "table" then return nil end
			while true do
				local v
				k, v = next(src, k)
				if k == nil then return nil end
				if not (type(k) == "string" and k:sub(1, 2) == "__") then
					return { k = k, v = v }
				end
			end
		end
	end
	local i = 0
	return function()
		if type(src) ~= "table" then return nil end
		i = i + 1
		return src[i]
	end
end

-------------------------------------------------
-- 4.1 Chunk codec
-------------------------------------------------
local function Ser()
	return LibStub:GetLibrary("AceSerializer-3.0")
end

-- -> serialized string, or nil, "size" when a single row exceeds ROW_MAX
function S.SerializeRow(row)
	local s = Ser():Serialize(row)
	if type(s) ~= "string" or #s > C.ROW_MAX then return nil, "size" end
	return s
end

function S.NewPacker()
	return { rows = {}, bytes = 0, n = 0 }
end

-- Returns true if appended; false when the part is full (caller flushes with PackTake, then re-adds).
-- A single row above CHUNK_RAW travels alone (always accepted into an empty part).
function S.PackAdd(p, s)
	if p.n > 0 and p.bytes + #s > C.CHUNK_RAW then return false end
	p.n = p.n + 1
	p.rows[p.n] = s
	p.bytes = p.bytes + #s
	return true
end

-- -> z (concatenated messages), row count; resets the packer
function S.PackTake(p)
	local z, n = table.concat(p.rows, "", 1, p.n), p.n
	p.rows, p.bytes, p.n = {}, 0, 0
	return z, n
end

-- Iterator: one serialized row message per call (AceSerializer escapes "^" inside strings).
function S.SplitRows(z)
	return z:gmatch("%^1.-%^%^")
end

-- One row per call. -> ok, row
function S.DecodeRow(s)
	return Ser():Deserialize(s)
end

-------------------------------------------------
-- SACK want mask (§4.1): bit i (1-based) = char ceil(i/4), value 2^((i-1)%4); lowercase hex, trailing zeros trimmed
-------------------------------------------------
-- want = set { [i] = true }; n = section count
function S.MaskEncode(want, n)
	local chars = {}
	local top = 0
	for i = 1, n do
		if want[i] then
			local c = math.floor((i - 1) / 4) + 1
			chars[c] = (chars[c] or 0) + 2 ^ ((i - 1) % 4)
			if c > top then top = c end
		end
	end
	local out = {}
	for c = 1, top do out[c] = sformat("%x", chars[c] or 0) end
	return table.concat(out)
end

-- -> set { [i] = true } or nil on a malformed mask (non-hex, or longer than n needs)
function S.MaskDecode(mask, n)
	if type(mask) ~= "string" or IsSecret(mask) then return nil end
	if #mask > math.ceil(n / 4) or mask:find("[^0-9a-f]") then return nil end
	local set = {}
	for c = 1, #mask do
		local v = tonumber(mask:sub(c, c), 16)
		for b = 0, 3 do
			if fmod(math.floor(v / 2 ^ b), 2) == 1 then
				local i = (c - 1) * 4 + b + 1
				if i > n then return nil end
				set[i] = true
			end
		end
	end
	return set
end

-- OR two decoded sets (returns a new set)
function S.MaskOr(a, b)
	local out = {}
	for i in pairs(a) do out[i] = true end
	for i in pairs(b) do out[i] = true end
	return out
end

-- true when set `a` contains every bit of set `b`
function S.MaskSuperset(a, b)
	for i in pairs(b) do if not a[i] then return false end end
	return true
end

-------------------------------------------------
-- 7.5 CheckRow
-------------------------------------------------
local MAX_DEPTH, MAX_NODES, MAX_STR = 4, 512, 16384

local function CheckValue(v, depth, budget)
	if IsSecret(v) then return false end
	local t = type(v)
	if t == "string" then return #v <= MAX_STR end
	if t == "number" then return IsFinite(v) end
	if t == "boolean" then return true end
	if t ~= "table" then return false end
	if depth > MAX_DEPTH then return false end
	for k, x in pairs(v) do
		budget.n = budget.n + 1
		if budget.n > MAX_NODES then return false end
		local tk = type(k)
		if IsSecret(k) then return false end
		if tk == "string" then
			if #k > MAX_STR then return false end
		elseif tk ~= "number" or not IsFinite(k) then
			return false
		end
		if not CheckValue(x, depth + 1, budget) then return false end
	end
	return true
end

local function NonEmptyStr(v, max)
	return type(v) == "string" and v ~= "" and #v <= max
end

local function NumOrNil(v)
	return v == nil or IsFinite(v)
end

-- kind: G W R H L A M X. -> true | false, reason
function S.CheckRow(kind, row)
	if type(row) ~= "table" or IsSecret(row) then return false, "type" end
	if not CheckValue(row, 1, { n = 0 }) then return false, "shape" end
	if kind == "R" then
		if not NonEmptyStr(row.player, 64) then return false, "player" end
		if not (NumOrNil(row.dkp) and NumOrNil(row.lifetime_gained) and NumOrNil(row.lifetime_spent)) then return false, "num" end
	elseif kind == "H" or kind == "L" then
		if not NonEmptyStr(row.index, 16384) then return false, "index" end
		if not IsFinite(row.date) then return false, "date" end
	elseif kind == "A" or kind == "M" then
		local k = row.k
		local tk = type(k)
		if not ((tk == "string" and k ~= "") or (tk == "number" and IsFinite(k))) then return false, "key" end
		if tk == "string" and k:sub(1, 2) == "__" then return false, "reserved" end
		if type(row.v) ~= "table" then return false, "value" end
	elseif kind == "X" then
		if row.item == nil then return false, "item" end
	elseif kind == "W" then
		if not NonEmptyStr(row.k, 160) then return false, "key" end
		local v = row.v
		if type(v) ~= "table" then return false, "value" end
		if not (IsInt(v.L) and IsInt(v.s)) then return false, "stamp" end
		local tc = type(v.c)
		if not (tc == "string" or (tc == "number" and IsFinite(v.c))) then return false, "stamp" end
	elseif kind == "G" then
		if type(row.teams) ~= "table" then return false, "teams" end
	else
		return false, "kind"
	end
	return true
end

-------------------------------------------------
-- 7.1 Header validation
-------------------------------------------------
local MAX_SECTIONS = 1 + 1 + 6 * 64

local function IsHex16(v)
	return type(v) == "string" and #v == 16 and v:match("^[0-9a-f]+$") ~= nil
end

-- h = SHDR payload; minEpoch = local st.epoch; sid = expected session id (optional).
-- -> true | false, reason
function S.ValidateHeader(h, minEpoch, sid)
	if type(h) ~= "table" then return false, "type" end
	if sid ~= nil and h.sid ~= sid then return false, "sid" end
	if not IsInt(h.e) or h.e < (minEpoch or 0) then return false, "epoch" end
	if h.L ~= nil and not IsInt(h.L) then return false, "lamport" end
	local vv = h.vv
	if type(vv) ~= "table" then return false, "chainmap" end
	local nv = 0
	for c, ref in pairs(vv) do
		nv = nv + 1
		if nv > C.MAX_CHAINS then return false, "chains" end
		if type(c) ~= "string" or c == "" or #c > 64 then return false, "chainmap" end
		if type(ref) ~= "table" or not IsInt(ref.s) or ref.s < 0 or not IsHex16(ref.h) then return false, "chainmap" end
	end
	local dg = h.dg
	if type(dg) ~= "table" then return false, "dg" end
	for t, d in pairs(dg) do
		if type(t) ~= "string" or not GS.Digest.IsDigest(d) then return false, "dg" end
	end
	local sec = h.sec
	if type(sec) ~= "table" or #sec > MAX_SECTIONS then return false, "sec" end
	local seen, g, w = {}, 0, 0
	for i = 1, #sec do
		local s = sec[i]
		if type(s) ~= "table" then return false, "sec" end
		local kind = S.ParseId(s.id)
		if not kind then return false, "sec" end
		if seen[s.id] then return false, "sec" end
		seen[s.id] = true
		if not IsInt(s.n) or s.n < 0 then return false, "sec" end
		if type(s.c) ~= "string" or not s.c:match("^s1[0-9a-f]+$") or #s.c ~= 16 then return false, "sec" end
		if kind == "G" then g = g + 1 elseif kind == "W" then w = w + 1 end
	end
	if g ~= 1 or w ~= 1 then return false, "sec" end
	return true
end
