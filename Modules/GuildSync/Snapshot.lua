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
	TSUM_GROUPS = 512, ROWS_PER_CHECK = 32, SEND_FAILS = 5, SEND_WATCHDOG = 120,
	-- AD-89 §5.1 (repair resilience, CDKP-087)
	OFFICER_SEEN = 360, HDR_WAIT_NK = 180, CMP_MAX = 120, VERIFY_MAX = 300, WAIT_TICK = 5, CAPTURE_MAX = 80,
	SCAN_MAX = 15, HDR_SEND_MAX = 120, STREAM_HOLD_MAX = 1800, DECLINE_DELAY = 12, DECLINE_GAP = 30,
	AVOID_DELAY = 12, AVOID_TTL = 3600, AVOID_MAX = 3, GAP_RECHECK = 60, BLOCK_TTL = 1800,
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
	-- AD-60 60G: a W row wraps the value in its LWW stamp ({ k, v = { L, c, s, v = <value> } }), one table level deeper than
	-- every other row kind; the default `modes` value (an array of 3 settings tables) would otherwise exceed MAX_DEPTH.
	if not CheckValue(row, kind == "W" and 0 or 1, { n = 0 }) then return false, "shape" end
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

-------------------------------------------------
-- 7.2 Staging (receive side). Session memory only; nothing here touches SavedVariables (I-60.1).
-------------------------------------------------
local SEP = "\31"
local function IsPosInt(v) return IsInt(v) and v >= 1 and v <= 4503599627370496 end

-- header = validated SHDR payload; want = set { [sectionIndex] = true }
function S.NewStage(header, want, officer, sid)
	local stage = {
		sid = sid, officer = officer, header = header, want = want, secs = {}, nwant = 0, ncomplete = 0,
		bytes = 0, rows = 0, rxQ = {}, rxHead = 1, rxTail = 0, seen = {}, nrecv = 0,
	}
	for i = 1, #header.sec do
		if want[i] then
			local s = header.sec[i]
			local kind, team = S.ParseId(s.id)
			stage.secs[i] = {
				idx = i, id = s.id, kind = kind, team = team, n = s.n, c = s.c, rows = {}, acc = S.NewSecAcc(),
				dacc = kind == "R" and GS.Digest.NewAcc() or nil, recvK = 0, closed = false, complete = false,
			}
			stage.nwant = stage.nwant + 1
		end
	end
	return stage
end

-- Synchronous SCHK admission (called from the E.H handler). maxZ = receive cap (MAX_OP_LARGE + 512, ruled 60B-1 #3).
-- -> "queued" | "dup" | "skip" (section not wanted) | nil, why ("check" | "size")
function S.Accept(stage, d, maxZ)
	if type(d) ~= "table" then return nil, "check" end
	local T, i, x, k = d.T, d.i, d.x, d.k
	if not (IsPosInt(T) and T <= C.STAGE_MAX_ROWS + 256 and IsPosInt(i) and i <= T and IsPosInt(x) and IsPosInt(k)) then return nil, "check" end
	if type(d.last) ~= "boolean" then return nil, "check" end
	if stage.T and stage.T ~= T then return nil, "check" end
	if stage.seen[i] then return "dup" end
	if type(d.ck) ~= "string" or #d.ck ~= 16 or not d.ck:match("^t1[0-9a-f]+$") then return nil, "check" end
	local z = d.z
	if type(z) ~= "string" or IsSecret(z) or #z > (maxZ or 24512) then return nil, "check" end
	stage.T = T
	local sx = stage.secs[x]
	stage.seen[i] = true
	stage.nrecv = stage.nrecv + 1
	if not sx then return "skip" end
	if sx.closed or k ~= sx.recvK + 1 then return nil, "check" end
	stage.bytes = stage.bytes + #z
	if stage.bytes > C.STAGE_MAX_BYTES then return nil, "size" end
	sx.recvK = k
	if d.last then sx.closed = true end
	stage.rxTail = stage.rxTail + 1
	stage.rxQ[stage.rxTail] = { x = x, k = k, last = d.last, ck = d.ck, z = z }
	return "queued"
end

-- One slice of the receive job. -> true (queue drained), false (more work / out of budget), nil, why (failure).
function S.RxStep(stage, deadline)
	local expired = CommDKP.Slice_Expired
	while true do
		local cur = stage.cur
		if not cur then
			if stage.rxHead > stage.rxTail then return true end
			local p = stage.rxQ[stage.rxHead]
			stage.rxQ[stage.rxHead] = nil
			stage.rxHead = stage.rxHead + 1
			cur = { p = p, phase = "tsum", ts = S.TSumNew(p.z) }
			stage.cur = cur
		end
		if cur.phase == "tsum" then
			if S.TSumStep(cur.ts, C.TSUM_GROUPS) then
				if S.TSumFinish(cur.ts) ~= cur.p.ck then return nil, "check" end
				cur.phase, cur.iter = "rows", S.SplitRows(cur.p.z)
			elseif expired(CommDKP, deadline) then
				return false
			end
		end
		if cur.phase == "rows" then
			local sx = stage.secs[cur.p.x]
			while true do
				local s = cur.iter()
				if not s then
					if cur.p.last then
						if #sx.rows ~= sx.n then return nil, "check" end
						sx.complete = true
						stage.ncomplete = stage.ncomplete + 1
					end
					stage.cur = nil
					break
				end
				stage.rows = stage.rows + 1
				if stage.rows > C.STAGE_MAX_ROWS then return nil, "size" end
				local nrows = #sx.rows
				if nrows >= sx.n then return nil, "check" end
				local ok, row = S.DecodeRow(s)                       -- D-60.8 (c): one row per step
				if not ok or not S.CheckRow(sx.kind, row) then return nil, "check" end
				sx.rows[nrows + 1] = row
				S.SecAdd(sx.acc, row)
				if sx.dacc then GS.Digest.AddRow(sx.dacc, row) end
				if expired(CommDKP, deadline) then return false end
			end
		end
	end
end

-------------------------------------------------
-- 7.3 Verification (verify-then-swap; any failure leaves live data and journal untouched)
-------------------------------------------------
local function VVEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	for c, e in pairs(a) do
		local o = b[c]
		if type(o) ~= "table" or o.s ~= e.s or o.h ~= e.h then return false end
	end
	for c in pairs(b) do if a[c] == nil then return false end end
	return true
end

local function CheckPhase(stage)
	local h, D, J = stage.header, GS.Digest, GS.Journal
	for i = 1, #h.sec do
		local sx = stage.secs[i]
		if sx then
			if not sx.complete or #sx.rows ~= sx.n then return "check" end             -- 1
			if S.SecFinish(sx.acc) ~= sx.c then return "check" end                     -- 2
			if sx.kind == "R" then                                                      -- 3
				local want = h.dg[sx.team]
				if not D.IsDigest(want) or D.Finish(sx.dacc) ~= want then return "check" end
			end
		end
	end
	if not GS.Trust:IsOfficer(stage.officer) then return "sender" end                  -- 4
	local st = J:Get()
	if not st or J.readOnly then return "check" end
	if not IsInt(h.e) or h.e < (st.epoch or 0) then return "check" end                 -- 5
	local b = st.base                                                                   -- 6
	if type(b) == "table" and b.e == h.e and VVEqual(b.vv, h.vv) and type(b.dg) == "table" then
		for t, d in pairs(h.dg) do
			if b.dg[t] ~= nil and b.dg[t] ~= d then return "check" end
		end
	end
	local PRM = CommDKP.PRM                                                             -- 7
	local me = PRM and PRM.Store and PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	local cme = me and type(st.me) == "table" and st.me[me]
	if type(cme) == "string" and type(h.vv[cme]) == "table" then
		local op = type(st.log[cme]) == "table" and st.log[cme][h.vv[cme].s]
		if type(op) == "table" and op.h ~= h.vv[cme].h then return "chain" end
	end
	return nil
end

local function IsPlaceholder(field, v)
	if CommDKP.IsPlaceholderMeta and CommDKP:IsPlaceholderMeta(field, v) then return true end
	if field == "class" then return v == nil or v == "NONE" or v == "None" end
	return v == nil
end

local META_FIELDS = { "class", "spec", "role", "version" }

-- -> true (ready to commit), false (come back next tick), nil, why (failure)
function S.VerifyStep(stage, deadline)
	local v = stage.v
	if not v then
		local why = CheckPhase(stage)
		if why then return nil, why end
		v = { phase = "meta", si = 1, ri = 1, cnt = 0, warm = {}, wi = 1, rlist = {} }
		stage.v = v
		for i = 1, #stage.header.sec do
			local sx = stage.secs[i]
			if sx and (sx.kind == "R" or sx.kind == "H" or sx.kind == "L") then v.warm[#v.warm + 1] = sx end
			if sx and sx.kind == "R" then v.rlist[#v.rlist + 1] = sx end
		end
		return false
	end
	if v.phase == "meta" then                                                           -- 8 (D-60.7, fill-only)
		while v.si <= #v.rlist do
			local sx = v.rlist[v.si]
			local live = CommDKP:GetGMTeamBucket(CommDKP_DKPTable, sx.team)
			while v.ri <= #sx.rows do
				local row = sx.rows[v.ri]
				v.ri = v.ri + 1
				local old = live and CommDKP:Index_FindPlayer(live, row.player)
				if type(old) == "table" then
					for f = 1, #META_FIELDS do
						local fld = META_FIELDS[f]
						if IsPlaceholder(fld, row[fld]) and not IsPlaceholder(fld, old[fld]) then row[fld] = old[fld] end
					end
				end
				v.cnt = v.cnt + 1
				if v.cnt >= C.ROWS_PER_CHECK then
					v.cnt = 0
					if CommDKP:Slice_Expired(deadline) then return false end
				end
			end
			v.si, v.ri = v.si + 1, 1
		end
		v.phase = "warm"
		return false
	end
	if v.phase == "warm" then                                                           -- 9 (D-60.8 d): one bucket per tick
		local sx = v.warm[v.wi]
		if sx then
			if sx.kind == "R" then CommDKP:Index_FindRow(sx.rows, "player", SEP)
			else CommDKP:Index_FindRow(sx.rows, "index", SEP) end
			v.wi = v.wi + 1
			return false
		end
		v.phase = "wait"
	end
	local A, E = GS.Adapter, GS.Engine                                                  -- 10
	if A and (A.applyPending or 0) > 0 then return false end
	if E and (E.ingestPending or 0) > 0 then return false end
	if InCombatLockdown and InCombatLockdown() then return false end
	if CommDKP:IsMessagingRestricted() then return false end
	return true
end

-------------------------------------------------
-- 8. Commit (AD-60 §8, chunk 60D): one tick, plain assignments only (I-60.2). Any failure before the first
-- assignment leaves live data and journal byte-identical (I-60.1).
-------------------------------------------------
local BUCKET_SV = {
	R = function() return CommDKP_DKPTable end, H = function() return CommDKP_DKPHistory end,
	L = function() return CommDKP_Loot end, A = function() return CommDKP_Archive end,
	M = function() return CommDKP_MinBids end, X = function() return CommDKP_MaxBids end,
}

local function ParentOf(sv)
	if type(sv) ~= "table" then return nil end
	local realm, guild = CommDKP:GetTableKeys()
	if not (realm and guild) then return nil end
	local r = sv[realm]
	if r == nil then r = {}; sv[realm] = r end
	if type(r) ~= "table" then return nil end
	local g = r[guild]
	if g == nil then g = {}; r[guild] = g end
	if type(g) ~= "table" then return nil end
	return g
end

local function MapOf(rows)
	local m = {}
	for i = 1, #rows do
		local row = rows[i]
		if type(row) == "table" and row.k ~= nil then m[row.k] = row.v end
	end
	return m
end

local function SnapSay(key, fallback, ...)
	local L = core.L
	local fmt = (L and rawget(L, key)) or fallback
	if select("#", ...) > 0 then fmt = fmt:format(...) end
	CommDKP:Print(fmt)
end

-- gsync.snap.gc: drop quarantined / below-floor ops covered by the adopted cut, 200 per tick.
local function StartGC(plan)
	local J = GS.Journal
	local st = J:Get()
	if not st then return end
	local keys = {}
	for key in pairs(st.q) do
		local c, sq = tostring(key):match("^(.-)" .. SEP .. "(%d+)$")
		if c and plan.gc[c] and (plan.forked[c] or tonumber(sq) <= plan.gc[c]) then keys[#keys + 1] = { c, tonumber(sq) } end
	end
	for c, top in pairs(plan.gc) do
		local ch = st.log[c]
		local fl = st.floor[c]
		local lim = type(fl) == "table" and type(fl.s) == "number" and fl.s or top
		if type(ch) == "table" and not plan.forked[c] then
			for sq in pairs(ch) do
				if type(sq) == "number" and sq <= lim then keys[#keys + 1] = { c, sq } end
			end
		end
	end
	if #keys == 0 then return end
	local i = 1
	CommDKP:Slice_Run("gsync.snap.gc", GS.GM(function(job, deadline)
		local st2 = J:Get()
		if not st2 then return true end
		local n = 0
		while i <= #keys do
			local c, sq = keys[i][1], keys[i][2]
			local ch = st2.log[c]
			if type(ch) == "table" then ch[sq] = nil end
			st2.q[c .. SEP .. sq] = nil
			i = i + 1
			n = n + 1
			if n >= 200 or CommDKP:Slice_Expired(deadline) then return i > #keys end
		end
		return true
	end), {})
end

-- -> true | false, why
-- AD-77 D-77.8: ordering of two LWW stamps (L, then c, then s); true when a strictly beats b
local function StampBeats(a, b)
	if a.L ~= b.L then return (a.L or 0) > (b.L or 0) end
	if tostring(a.c) ~= tostring(b.c) then return tostring(a.c) > tostring(b.c) end
	return (a.s or 0) > (b.s or 0)
end

function S.Commit(stage, header)
	local J, A = GS.Journal, GS.Adapter
	local st = J:Get()
	if type(stage) ~= "table" or type(header) ~= "table" or not st or J.readOnly or not A then return false, "check" end
	-- Prepare (no writes)
	local plan, err = J:PlanCut(header)
	if not plan then return false, err or "chain" end
	local wanted, parents = {}, {}
	for i = 1, #header.sec do
		local sx = stage.secs[i]
		if sx then
			wanted[#wanted + 1] = sx
			local mk = BUCKET_SV[sx.kind]
			if mk and not parents[sx.kind] then
				local par = ParentOf(mk())
				if not par then return false, "check" end
				parents[sx.kind] = par
			end
		end
	end
	-- Assign
	local olds = {}
	for c, f in pairs(plan.floor) do st.floor[c] = f end
	for c, v in pairs(plan.vv) do
		st.vv[c] = v
		if type(st.log[c]) ~= "table" then st.log[c] = {} end      -- HeldVV reads the vv head of an adopted chain
	end
	for c in pairs(plan.forked) do st.log[c] = {} end
	if type(header.e) == "number" and header.e > (st.epoch or 0) then st.epoch = header.e end
	if type(header.L) == "number" and header.L > (st.lamport or 0) then st.lamport = header.L end
	st.applied = { o = {}, i = {} }
	local gRow
	for k = 1, #wanted do
		local sx = wanted[k]
		if sx.kind == "W" then
			local old, new = st.lww, MapOf(sx.rows)
			if type(old) == "table" then
				for g, e in pairs(old) do                        -- AD-77 D-77.8 / AD-86 §3.2: LWW-register merge (tinfo:*, lcm:*; CRDT-safe)
					if type(g) == "string" and (g:sub(1, 6) == "tinfo:" or g:sub(1, 4) == "lcm:") and type(e) == "table" then
						local n = new[g]
						if type(n) ~= "table" or StampBeats(e, n) then new[g] = e end
					end
				end
			end
			st.lww = new
		elseif sx.kind == "G" then
			gRow = sx.rows[1]
		else
			local par = parents[sx.kind]
			local old = par[sx.team]
			if old ~= nil then olds[#olds + 1] = old end
			if S.MAP_KIND[sx.kind] then par[sx.team] = MapOf(sx.rows) else par[sx.team] = sx.rows end
		end
	end
	st.div = nil
	-- After assign
	local dirty = A.dirty
	if type(dirty) ~= "table" then dirty = {}; A.dirty = dirty end
	if gRow then
		local P = GS.Apply
		local ctx = { dirty = dirty, B = {}, rev = CommDKP:GetTableKeyRev() }
		local Copy = J.Copy
		local function run(fn, x)
			xpcall(fn, function(m) return m end, P, ctx, x, {})
		end
		local modes = Copy(gRow.modes) or {}
		local live = core.DB and core.DB.modes
		if live and live.ZeroSumBank ~= nil then modes.ZeroSumBank = Copy(live.ZeroSumBank) end
		run(P.SET_MODES, { d = { modes, Copy(gRow.DKPBonus) or {}, Copy(gRow.raiders) or {} } })
		run(P.SET_MIN, { d = { Copy(gRow.minSlots) or {}, {} } })
		run(P.SET_MAX, { d = { Copy(gRow.maxSlots) or {}, {} } })
		run(P.TEAMS, { tl = Copy(gRow.teams) or {} })
	end
	for i = 1, #olds do CommDKP:Index_Touch(olds[i]) end
	CommDKP:InvalidateTableKeys("snapshot")
	if GS.Digest and GS.Digest.InvalidateAll then GS.Digest.InvalidateAll() end
	if A.ResetDedupe then A:ResetDedupe() end
	A.writeSeq = (A.writeSeq or 0) + 1
	dirty.roster, dirty.classGraph, dirty.dkpHist, dirty.loot, dirty.pip = true, true, true, true, true
	StartGC(plan)
	if GS.TeamInfo and GS.TeamInfo.NoteChanged then GS.TeamInfo:NoteChanged() end   -- AD-77 §9.1 gate 5
	SnapSay("GSYNC_REPAIR_DONE", "Guild Sync: your DKP data was repaired from %s.",
		CommDKP:StripRealm(stage.officer) or tostring(stage.officer))
	-- Replay (BR-61.6), then ONE refresh (I-60.8), then resume the tail path
	local function After()
		local E = GS.Engine
		if E then
			if E.AnnounceHead then pcall(E.AnnounceHead, E, "repaired") end
			if E.CheckBehind then pcall(E.CheckBehind, E) end
		end
	end
	if #plan.R > 0 then
		A:ApplyVerified(plan.R, { replay = true, onDone = After })
	else
		A:FlushRefresh("snapshot")
		After()
	end
	return true
end
