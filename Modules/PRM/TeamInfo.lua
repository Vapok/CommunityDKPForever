--[[
	PRM team info (AD-76 §3.1, CDKP-072): the pure codec for the TEAMINFO op (team MOTD + raiding schedule).
	Chunk 76A holds only the frame-free, SavedVariables-free API: constants, UTF-8 helpers, text sanitising and wire
	validation, base-info validation / copy, and the schedule time helpers. Authoring (Save) and the MOTD chat print
	arrive in chunk 76D; this file loads right after Wire.lua and Ops.lua resolves it at call time.
	Received ops are VALIDATED, never sanitised (sanitising would change a hashed op); the author sanitises first.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.TeamInfo = PRM.TeamInfo or {}
local TeamInfo = PRM.TeamInfo

local type, tostring, tonumber, pairs, ipairs, next = type, tostring, tonumber, pairs, ipairs, next
local floor, ceil = math.floor, math.ceil
local sort = table.sort
local sfmt, sbyte, schar, ssub, sfind, sgsub = string.format, string.byte, string.char, string.sub, string.find, string.gsub

------------------------------------------------
-- AD-76 §2.3: constants (read-only by convention)
------------------------------------------------
TeamInfo.C = {
	MOTD_CHARS = 255, MOTD_BYTES = 510,
	NOTE_CHARS = 120, NOTE_BYTES = 240,
	LABEL_CHARS = 24, LABEL_BYTES = 48,
	MAX_SLOTS = 3,
	DUR_MIN = 15, DUR_MAX = 720,
	NAME_MAX = 64,
}
local C = TeamInfo.C

local EMPTY = {}
TeamInfo.EMPTY = EMPTY

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

-- Same rule as Ops IsInt: finite, whole, not secret.
local function IsInt(v)
	if type(v) ~= "number" or IsSecret(v) then return false end
	return v == v and v > -math.huge and v < math.huge and v == floor(v)
end

------------------------------------------------
-- UTF-8
------------------------------------------------
-- Length (1..4) of the strictly valid code point that starts at byte i, or nil (stray / overlong / surrogate / > U+10FFFF).
local function CharLen(s, i)
	local b1 = sbyte(s, i)
	if not b1 then return nil end
	if b1 < 0x80 then return 1 end
	if b1 < 0xC2 then return nil end
	local function cont(k)
		local b = sbyte(s, i + k)
		return b ~= nil and b >= 0x80 and b <= 0xBF, b
	end
	if b1 < 0xE0 then
		return (cont(1)) and 2 or nil
	elseif b1 < 0xF0 then
		local ok1, b2 = cont(1)
		if not ok1 or not (cont(2)) then return nil end
		if b1 == 0xE0 and b2 < 0xA0 then return nil end      -- overlong
		if b1 == 0xED and b2 > 0x9F then return nil end      -- surrogates
		return 3
	elseif b1 < 0xF5 then
		local ok1, b2 = cont(1)
		if not ok1 or not (cont(2)) or not (cont(3)) then return nil end
		if b1 == 0xF0 and b2 < 0x90 then return nil end      -- overlong
		if b1 == 0xF4 and b2 > 0x8F then return nil end      -- > U+10FFFF
		return 4
	end
	return nil
end

local function IsValidUtf8(s)
	local i, n = 1, #s
	while i <= n do
		local l = CharLen(s, i)
		if not l then return false end
		i = i + l
	end
	return true
end

-- Number of valid code points; invalid bytes count as dropped (they add nothing).
function TeamInfo.Utf8Len(s)
	if type(s) ~= "string" then return 0 end
	local i, n, count = 1, #s, 0
	while i <= n do
		local l = CharLen(s, i)
		if l then count = count + 1; i = i + l else i = i + 1 end
	end
	return count
end
local Utf8Len = TeamInfo.Utf8Len

-- Copies valid code points only (invalid bytes dropped), stopping before the (maxChars + 1)th character or
-- the byte that would exceed maxBytes. Returns the text and whether anything valid was cut off.
function TeamInfo.Utf8Cut(s, maxChars, maxBytes)
	if type(s) ~= "string" then return "", false end
	local out, nOut, chars, bytes, i, n = {}, 0, 0, 0, 1, #s
	while i <= n do
		local l = CharLen(s, i)
		if l then
			if chars + 1 > maxChars or bytes + l > maxBytes then return table.concat(out), true end
			nOut = nOut + 1; out[nOut] = ssub(s, i, i + l - 1)
			chars = chars + 1; bytes = bytes + l; i = i + l
		else
			i = i + 1
		end
	end
	return table.concat(out), false
end

------------------------------------------------
-- AD-76 §2.3: wire rule + author-side sanitiser
------------------------------------------------
function TeamInfo.IsCleanText(s, maxChars, maxBytes, allowEmpty)
	if type(s) ~= "string" or IsSecret(s) then return false end
	if #s > maxBytes then return false end
	if s == "" then return allowEmpty and true or false end
	if sfind(s, "[%z\1-\31\127|]") then return false end
	if not IsValidUtf8(s) then return false end
	return Utf8Len(s) <= maxChars
end
local IsCleanText = TeamInfo.IsCleanText

function TeamInfo.Sanitize(s, maxChars, maxBytes)
	local flags = { codes = false, cut = false }
	if type(s) ~= "string" or IsSecret(s) then return "", flags end
	local before = s
	s = sgsub(s, "|H.-|h(.-)|h", "%1")
	s = sgsub(s, "|c%x%x%x%x%x%x%x%x", "")
	s = sgsub(s, "|r", "")
	s = sgsub(s, "|T.-|t", "")
	s = sgsub(s, "|A.-|a", "")
	s = sgsub(s, "|K.-|k", "")
	s = sgsub(s, "|n", " ")
	s = sgsub(s, "|", "")
	if s ~= before then flags.codes = true end
	s = sgsub(s, "[%z\1-\31\127]", " ")
	-- drop invalid UTF-8 (a full re-copy; the cut below does it as well, but must see the pre-cut length)
	local whole = TeamInfo.Utf8Cut(s, math.huge, math.huge)
	s = whole
	s = sgsub(s, " +", " ")
	s = sgsub(s, "^ ", "")
	s = sgsub(s, " $", "")
	local cut, was = TeamInfo.Utf8Cut(s, maxChars, maxBytes)
	if was then
		flags.cut = true
		cut = sgsub(cut, " +$", "")
	end
	return cut, flags
end

------------------------------------------------
-- AD-76 §2.2 / §2.3: payload validation
------------------------------------------------
local function CheckSlot(sl)
	if type(sl) ~= "table" then return false end
	for k in pairs(sl) do
		if k ~= "day" and k ~= "startMin" and k ~= "durMin" and k ~= "label" then return false end
	end
	if not (IsInt(sl.day) and sl.day >= 1 and sl.day <= 7) then return false end
	if not (IsInt(sl.startMin) and sl.startMin >= 0 and sl.startMin <= 1439) then return false end
	if sl.durMin ~= nil and not (IsInt(sl.durMin) and sl.durMin >= C.DUR_MIN and sl.durMin <= C.DUR_MAX) then return false end
	if sl.label ~= nil and not IsCleanText(sl.label, C.LABEL_CHARS, C.LABEL_BYTES, false) then return false end
	return true
end

-- Keys exactly 1..n (n <= max), no holes, no extras.
local function IsList(t, max)
	if type(t) ~= "table" then return false end
	local n = 0
	for k in pairs(t) do
		if not (IsInt(k) and k >= 1) then return false end
		n = n + 1
	end
	if n > max then return false end
	for i = 1, n do if t[i] == nil then return false end end
	return true, n
end

-- Returns "slot" / "dup_slot" / "sched" or nil.
local function CheckSlots(slots)
	local isList, n = IsList(slots, C.MAX_SLOTS)
	if not isList then return "sched" end
	local seen = {}
	for i = 1, n do
		if not CheckSlot(slots[i]) then return "slot" end
		local key = slots[i].day * 2048 + slots[i].startMin
		if seen[key] then return "dup_slot" end
		seen[key] = true
	end
	return nil
end

function TeamInfo.CheckPayload(x)
	if type(x) ~= "table" then return "info_keys" end
	for k in pairs(x) do
		if k ~= "motd" and k ~= "sched" and k ~= "note" then return "info_keys" end
	end
	if x.motd == nil and x.sched == nil then return "info_empty" end
	if x.motd ~= nil and not IsCleanText(x.motd, C.MOTD_CHARS, C.MOTD_BYTES, true) then return "motd" end
	if (x.note ~= nil) ~= (x.sched ~= nil) then return "note" end
	if x.sched ~= nil then
		local why = CheckSlots(x.sched)
		if why then return why end
		if not IsCleanText(x.note, C.NOTE_CHARS, C.NOTE_BYTES, true) then return "note" end
	end
	return nil
end

------------------------------------------------
-- AD-76 §2.6: compaction base info
------------------------------------------------
local function ValidStamp(t)
	return type(t.a) == "string" and not IsSecret(t.a) and t.a ~= "" and #t.a <= C.NAME_MAX
		and IsInt(t.ts) and t.ts >= 0 and IsInt(t.L) and t.L >= 0 and IsInt(t.s) and t.s >= 0
end

function TeamInfo.ValidBaseInfo(info)
	if type(info) ~= "table" then return false end
	for k in pairs(info) do
		if k ~= "motd" and k ~= "sched" then return false end
	end
	local m = info.motd
	if m ~= nil then
		if type(m) ~= "table" or not IsCleanText(m.text, C.MOTD_CHARS, C.MOTD_BYTES, true) or not ValidStamp(m) then return false end
	end
	local s = info.sched
	if s ~= nil then
		if type(s) ~= "table" or not ValidStamp(s) then return false end
		if CheckSlots(s.slots) then return false end
		if not IsCleanText(s.note, C.NOTE_CHARS, C.NOTE_BYTES, true) then return false end
	end
	return true
end

-- Deep copy of a (valid) base info; fresh tables, never aliased. nil -> {}.
function TeamInfo.CopyInfo(info)
	local out = {}
	if type(info) ~= "table" then return out end
	local m = info.motd
	if type(m) == "table" then
		out.motd = { text = m.text, a = m.a, ts = m.ts, L = m.L, s = m.s }
	end
	local s = info.sched
	if type(s) == "table" then
		local slots = {}
		for i, sl in ipairs(s.slots or EMPTY) do
			slots[i] = { day = sl.day, startMin = sl.startMin, durMin = sl.durMin, label = sl.label }
		end
		out.sched = { slots = slots, note = s.note, a = s.a, ts = s.ts, L = s.L, s = s.s }
	end
	return out
end

function TeamInfo.Get(team)
	return team and team.mat and team.mat.info or EMPTY
end

-- Resolved at call time: Hash loads before this file, but the lookup keeps the pure helpers independent of load order.
function TeamInfo.MotdHash(text)
	return PRM.Hash.H64(text)
end

------------------------------------------------
-- AD-76 §3.1: time helpers
------------------------------------------------
-- "H:MM" / "HH:MM", surrounding spaces trimmed. allowLong == true: 0:15..12:00 (Length); otherwise 0:00..23:59 (Start).
function TeamInfo.ParseHM(s, allowLong)
	if type(s) ~= "string" or IsSecret(s) then return nil end
	local h, m = s:match("^%s*(%d%d?):(%d%d)%s*$")
	if not h then return nil end
	h, m = tonumber(h), tonumber(m)
	if m > 59 then return nil end
	local min = h * 60 + m
	if allowLong then
		if min < C.DUR_MIN or min > C.DUR_MAX then return nil end
	elseif h > 23 then
		return nil
	end
	return min
end

function TeamInfo.FormatClock(min)                 -- Start: "%02d:%02d"
	min = floor(min) % 1440
	return sfmt("%02d:%02d", floor(min / 60), min % 60)
end

function TeamInfo.FormatHM(min)                    -- Length: "%d:%02d"
	min = floor(min)
	return sfmt("%d:%02d", floor(min / 60), min % 60)
end

function TeamInfo.FormatRange(startMin, durMin)
	local from = TeamInfo.FormatClock(startMin)
	if not durMin then return from end
	return from .. "-" .. TeamInfo.FormatClock(startMin + durMin)
end

local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

function TeamInfo.FormatDur(durMin)
	local h, m = floor(durMin / 60), durMin % 60
	if h > 0 and m > 0 then return LK("CTEAM_INFO_DUR_HM", "%d h %d min"):format(h, m) end
	if h > 0 then return LK("CTEAM_INFO_DUR_H", "%d h"):format(h) end
	return LK("CTEAM_INFO_DUR_M", "%d min"):format(m)
end

-- 1 = Sunday .. 7 = Saturday (Sakamoto), same as date("*t").wday.
local SAKAMOTO = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }
function TeamInfo.Weekday(y, m, d)
	if m < 3 then y = y - 1 end
	return (y + floor(y / 4) - floor(y / 100) + floor(y / 400) + SAKAMOTO[m] + d) % 7 + 1
end

-- local - server in minutes, normalised to [-720, 720] and rounded to 15.
function TeamInfo.LocalOffset(serverH, serverM, localH, localM)
	local diff = (localH * 60 + localM) - (serverH * 60 + serverM)
	diff = ((diff + 720) % 1440) - 720
	return floor(diff / 15 + 0.5) * 15
end

------------------------------------------------
-- AD-76 §3.1 BuildSlots: UI rows -> slots (first error wins, UX §4.3 order)
------------------------------------------------
-- rows[i] = { day, startText, lenText, label }. Rows with day == nil are skipped.
-- Returns slots (sorted), or nil, "start" | "len" | "dup", i [, j].
function TeamInfo.BuildSlots(rows)
	local slots, src = {}, {}
	for i, r in ipairs(rows or EMPTY) do
		if r.day ~= nil then
			local start = TeamInfo.ParseHM(r.startText, false)
			if not start then return nil, "start", i end
			local dur
			local lt = r.lenText
			if lt ~= nil and not (type(lt) == "string" and lt:match("^%s*$")) then
				dur = TeamInfo.ParseHM(lt, true)
				if not dur then return nil, "len", i end
			end
			local label
			if type(r.label) == "string" and not r.label:match("^%s*$") then
				label = (TeamInfo.Sanitize(r.label, C.LABEL_CHARS, C.LABEL_BYTES))
				if label == "" then label = nil end
			end
			slots[#slots + 1] = { day = r.day, startMin = start, durMin = dur, label = label }
			src[#slots] = i
		end
	end
	for a = 1, #slots do
		for b = a + 1, #slots do
			if slots[a].day == slots[b].day and slots[a].startMin == slots[b].startMin then
				return nil, "dup", src[a], src[b]
			end
		end
	end
	sort(slots, function(p, q) return p.day < q.day or (p.day == q.day and p.startMin < q.startMin) end)
	return slots
end

------------------------------------------------
-- AD-76 §3.1 SetByText
------------------------------------------------
function TeamInfo.SetByText(stamp)
	if type(stamp) ~= "table" then return nil end
	local W = CommDKP.Widgets
	local who = W and W.SafeText and W.SafeText(stamp.a) or tostring(stamp.a or "")
	local ts = tonumber(stamp.ts) or 0
	local dayMon = tonumber(date("%d", ts)) .. " " .. date("%b", ts)
	return LK("CTEAM_INFO_SETBY", "set by %s · %s"):format(who, dayMon)
end
