--[[
	PRM team info (AD-76 §3.1, CDKP-072): the pure codec for the TEAMINFO op (team MOTD + raiding schedule).
	Chunk 76A: the frame-free, SavedVariables-free API (constants, UTF-8 helpers, text sanitising and wire validation,
	base-info validation / copy, schedule time helpers). Chunk 76D (§3.2, §3.3): authoring (Save, MarkSeen) and the
	local MOTD chat print (NoteFolded, CheckMotd, CheckAll). This file loads right after Wire.lua; Ops.lua resolves it
	at call time.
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
	LC_MAX = 64,                                   -- AD-86 §3.1: council records per team (on + off)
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
-- AD-86 §3.1: LCMEMBER payload. nil = ok.
------------------------------------------------
function TeamInfo.CheckLC(x)
	if type(x) ~= "table" then return "lc" end
	for k in pairs(x) do
		if k ~= "n" and k ~= "on" then return "lc_keys" end
	end
	if IsSecret(x.on) or type(x.on) ~= "boolean" then return "lc" end
	if not IsCleanText(x.n, C.NAME_MAX, C.NAME_MAX, false) then return "lc_name" end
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
		if k ~= "motd" and k ~= "sched" and k ~= "lc" then return false end
	end
	local lc = info.lc
	if lc ~= nil then
		if type(lc) ~= "table" then return false end
		local count = 0
		for name, rec in pairs(lc) do
			count = count + 1
			if count > C.LC_MAX or not IsCleanText(name, C.NAME_MAX, C.NAME_MAX, false) then return false end
			if type(rec) ~= "table" or type(rec.on) ~= "boolean" or not ValidStamp(rec) then return false end
		end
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
	if type(info.lc) == "table" then
		local lc = {}
		for name, r in pairs(info.lc) do
			lc[name] = { on = r.on, a = r.a, ts = r.ts, L = r.L, s = r.s }
		end
		out.lc = lc
	end
	return out
end

function TeamInfo.Get(team)
	return team and team.mat and team.mat.info or EMPTY
end

------------------------------------------------
-- AD-86 §3.1: Loot Council reads
------------------------------------------------
TeamInfo.lcRev = 0                                             -- bumped by Ops on every folded LCMEMBER
local councilCache = setmetatable({}, { __mode = "k" })        -- [mat.info] = { rev, list }

-- Sorted promoted names (on == true). The list is cached and shared: callers must not modify it.
function TeamInfo.CouncilList(team)
	local info = TeamInfo.Get(team)
	local hit = councilCache[info]
	if hit and hit.rev == TeamInfo.lcRev then return hit.list end
	local list = {}
	for name, rec in pairs(info.lc or EMPTY) do
		if rec.on then list[#list + 1] = name end
	end
	sort(list)
	councilCache[info] = { rev = TeamInfo.lcRev, list = list }
	return list
end
TeamInfo.Council = TeamInfo.CouncilList                        -- the AD-86 §3.1 name

function TeamInfo.IsPromoted(team, name)
	local n = PRM.Store.CanonicalName(name)
	local lc = TeamInfo.Get(team).lc
	local rec = n and lc and lc[n]
	return rec ~= nil and rec.on == true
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

-- AD-79: Length. "H:MM" (ParseHM rules) or hours "3" / "3." / "3.5" / ".5" (max 2 + 2 digits), half-up to the minute.
function TeamInfo.ParseDur(s)
	if type(s) ~= "string" or IsSecret(s) then return nil end
	if sfind(s, ":", 1, true) then return TeamInfo.ParseHM(s, true) end
	local whole, _, frac = s:match("^%s*(%d*)(%.?)(%d*)%s*$")
	if not whole or #whole > 2 or #frac > 2 or (whole == "" and frac == "") then return nil end
	local hund = (tonumber(whole) or 0) * 100 + (tonumber(frac) or 0) * (#frac == 1 and 10 or 1)
	local min = floor((hund * 60 + 50) / 100)
	if min < C.DUR_MIN or min > C.DUR_MAX then return nil end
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

------------------------------------------------
-- AD-81 §2: 12-hour / 24-hour display (display only; FormatClock / FormatHM / FormatRange stay 24h)
------------------------------------------------
TeamInfo.CAL_CLOCK12_DEFAULT = true          -- AD-81 D-81.2 (Q-78.1 = A)

-- AD-81: wraps to 0..1439 and returns min, hour 1..12, minute, isAM. Non-finite / non-number -> nil.
local function Split12(min)
	if type(min) ~= "number" or min ~= min or min == math.huge or min == -math.huge then return nil end
	min = floor(min) % 1440
	local h = floor(min / 60)
	local h12 = h % 12
	if h12 == 0 then h12 = 12 end
	return min, h12, min % 60, h < 12
end

function TeamInfo.FormatClock12(min)               -- "8:00 PM", no leading zero; "" for bad input
	local w, h12, m, am = Split12(min)
	if not w then return "" end
	return (am and LK("CAL_CLOCK_AM", "%d:%02d AM") or LK("CAL_CLOCK_PM", "%d:%02d PM")):format(h12, m)
end

function TeamInfo.FormatClock12Chip(min)           -- Q-78.2 = B: "8 PM" on the hour, else FormatClock12
	local w, h12, m, am = Split12(min)
	if not w then return "" end
	if m ~= 0 then return TeamInfo.FormatClock12(w) end
	return (am and LK("CAL_CLOCK_AM_H", "%d AM") or LK("CAL_CLOCK_PM_H", "%d PM")):format(h12)
end

function TeamInfo.FormatClockAs(min, use12h)
	if use12h then return TeamInfo.FormatClock12(min) end
	return TeamInfo.FormatClock(min)
end

function TeamInfo.FormatClockChipAs(min, use12h)
	if use12h then return TeamInfo.FormatClock12Chip(min) end
	return TeamInfo.FormatClock(min)
end

function TeamInfo.FormatRangeAs(startMin, durMin, use12h)
	if not use12h then return TeamInfo.FormatRange(startMin, durMin) end
	local from = TeamInfo.FormatClock12(startMin)
	if not durMin then return from end
	return from .. "-" .. TeamInfo.FormatClock12(startMin + durMin)
end

-- Pure pref resolver: prefs table (or nil) -> boolean.
function TeamInfo.CalClock12(prefs)
	if type(prefs) == "table" and prefs.calendarClock12 ~= nil then return prefs.calendarClock12 == true end
	return TeamInfo.CAL_CLOCK12_DEFAULT == true
end

-- This character's choice. No readOnly guard (a read). Missing Store / method / key / entry -> default.
function TeamInfo.Use12h()
	local Store = PRM.Store
	if not (Store and Store.GetMyCharKey and Store.GetCharEntry) then return TeamInfo.CalClock12(nil) end
	local key = Store:GetMyCharKey()
	local e = key and Store:GetCharEntry(key)
	return TeamInfo.CalClock12(e and e.prefs)
end

function TeamInfo.FormatDur(durMin)
	local h, m = floor(durMin / 60), durMin % 60
	if h > 0 and m > 0 then return LK("CTEAM_DUR_HM", "%d h %d min"):format(h, m) end
	if h > 0 then return LK("CTEAM_DUR_H", "%d h"):format(h) end
	return LK("CTEAM_DUR_M", "%d min"):format(m)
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
				dur = TeamInfo.ParseDur(lt)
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


------------------------------------------------
-- AD-76 §3.2: authoring
------------------------------------------------
local function MyEntry()
	local Store = PRM.Store
	if not Store or Store.readOnly then return nil end
	local key = Store:GetMyCharKey()
	if not key then return nil end
	return Store:GetCharEntry(key), key
end

-- Character-level "already shown" hash. Never touches the op log. Idempotent; nil-safe while the char is not ready.
function TeamInfo:MarkSeen(teamId, text)
	local entry = MyEntry()
	if not entry or type(teamId) ~= "string" or type(text) ~= "string" then return false end
	if type(entry.motdSeen) ~= "table" then entry.motdSeen = {} end
	entry.motdSeen[teamId] = TeamInfo.MotdHash(text)
	return true
end

-- fields = { motd = clean } or { sched = slots, note = clean }. done(ok, why) is called exactly once.
-- Returns true when the save ran now, false when it was queued behind a rebuild.
function TeamInfo:Save(teamId, fields, done)
	done = done or function() end
	local why = TeamInfo.CheckPayload(fields)
	if why then done(false, why); return true end
	if PRM.Store and PRM.Store.readOnly then done(false, "readonly"); return true end
	local ran = PRM.Ops:WhenSettled(teamId, function(refused)               -- RunBound: team context, fresh fold
		if refused then return done(false, refused) end                      -- "no_team" | "readonly" | "busy"
		if not CommDKP:CanManage("info.edit") then return done(false, "role") end
		local _, whyA, ops = PRM.Ops:Append(teamId, "TEAMINFO", fields)
		if not ops then return done(false, whyA or "append") end
		if fields.motd ~= nil then TeamInfo:MarkSeen(teamId, fields.motd) end   -- before Send: no echo print (D-6)
		for _, op in ipairs(ops) do PRM.Wire:Send(teamId, "OP", op) end
		return done(true)
	end)
	return ran
end

------------------------------------------------
-- AD-86 §3.1: Loot Council authoring
------------------------------------------------
-- "lc_full" or nil. Records (on + off) are capped for new names; promoted members are capped for re-promotion.
local function CouncilFull(team, name, on)
	local lc = TeamInfo.Get(team).lc or EMPTY
	local rec = lc[name]
	if rec and (rec.on or not on) then return nil end
	local records, promoted = 0, 0
	for _, r in pairs(lc) do
		records = records + 1
		if r.on then promoted = promoted + 1 end
	end
	if (not rec and records >= C.LC_MAX) or (on and promoted >= C.LC_MAX) then return "lc_full" end
	return nil
end

-- done(ok, why) is called exactly once. why: "lc" | "readonly" | "notready" | "role" | "roster" | "lc_full" |
-- "no_team" | "busy" | an append refusal. Returns true when it ran now, false when queued behind a rebuild.
function TeamInfo:SetCouncil(teamId, name, on, done)
	done = done or function() end
	if type(on) ~= "boolean" then done(false, "lc"); return true end
	if PRM.Store.readOnly then done(false, "readonly"); return true end
	if not PRM.Store:GetMyCharKey() then done(false, "notready"); return true end   -- full name not known yet
	local ran = PRM.Ops:WhenSettled(teamId, function(refused)               -- RunBound: team context, fresh fold
		if refused then return done(false, refused) end
		if not CommDKP:CanManage("lc.edit") then return done(false, "role") end
		local team = PRM:ResolveTeam(teamId)
		if not (team and team.mat and team.mat.DKPTable) then return done(false, "notready") end
		local canon = PRM.Store.CanonicalName(name)
		local rec = canon and (TeamInfo.Get(team).lc or EMPTY)[canon]
		-- AD-86 §15.2 (DEF-84.4): promotion needs a roster row; an existing record can be demoted without one
		if not (canon and (PRM.Roster:Row(teamId, canon) or (not on and rec))) then return done(false, "roster") end
		local full = CouncilFull(team, canon, on)
		if full then return done(false, full) end
		local _, why, ops = PRM.Ops:Append(teamId, "LCMEMBER", { n = canon, on = on })
		if not ops then return done(false, why or "append") end
		for _, op in ipairs(ops) do PRM.Wire:Send(teamId, "OP", op) end
		PRM.Ops:WhenSettled(teamId, function(drop)
			if drop then return done(false, drop) end
			return done(true)
		end)
	end)
	return ran
end

------------------------------------------------
-- AD-76 §3.3: fold notification and the local MOTD chat print
------------------------------------------------
-- Session-only state (never saved).
local winner = {}       -- [teamId] = "motdKey|schedKey" last seen
local settled = {}      -- [teamId] = true once this team's first check ran this session
local pending = {}      -- [teamId] = true, drained by one C_Timer.After(0)
local queued = false

local function Key(stamp)
	if type(stamp) ~= "table" then return "-" end
	return tostring(stamp.a) .. ":" .. tostring(stamp.s)
end

function TeamInfo.Print(line)                                -- seam: local chat only, never SendChatMessage
	if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then DEFAULT_CHAT_FRAME:AddMessage(line) end
end

local function Plain(s)
	local W = CommDKP.Widgets
	if W and W.StripEscapes then return W.StripEscapes(s) end
	return (tostring(s or ""):gsub("|", ""))
end

local function Flush()
	queued = false
	local ids = {}
	for id in pairs(pending) do ids[#ids + 1] = id end
	pending = {}
	sort(ids)
	for _, id in ipairs(ids) do pcall(TeamInfo.CheckMotd, TeamInfo, id) end
	local CO = PRM.CalendarOverlay
	if CO and CO.Refresh then pcall(CO.Refresh, CO) end
end

-- Called by Ops after every full Commit and every TEAMINFO Patch. Non-yielding; the work is deferred.
function TeamInfo:NoteFolded(teamId)
	if type(teamId) ~= "string" then return end
	local info = TeamInfo.Get(PRM.Store and PRM.Store:GetTeam(teamId))
	local k = Key(info.motd) .. "|" .. Key(info.sched)
	if winner[teamId] == k then return end
	winner[teamId] = k
	pending[teamId] = true
	if queued then return end
	queued = true
	C_Timer.After(0, Flush)
end

function TeamInfo:CheckMotd(teamId)
	local Store = PRM.Store
	if not Store or Store.readOnly then return false end
	local entry = MyEntry()
	if not entry or entry.mode ~= "PRM" then return false end             -- Guild Mode never shows MOTD UI (AC-72.8)
	local first = not settled[teamId]
	settled[teamId] = true
	if type(entry.prefs) == "table" and entry.prefs.motdChatPrint == false then return false end
	local member = type(entry.member) == "table" and entry.member[teamId]
	local team = Store:GetTeam(teamId)
	if not (type(member) == "table" and member.state == "active" and team and type(team.meta) == "table"
		and team.meta.state == "active") then return false end
	local motd = TeamInfo.Get(team).motd
	if type(motd) ~= "table" or type(motd.text) ~= "string" or motd.text == "" then return false end
	local hash = TeamInfo.MotdHash(motd.text)
	if type(entry.motdSeen) ~= "table" then entry.motdSeen = {} end
	if entry.motdSeen[teamId] == hash then return false end
	entry.motdSeen[teamId] = hash                                          -- first, so a re-entrant call cannot double print
	local head
	if first or CommDKP:IsSelf(motd.a) then
		head = LK("CTEAM_MOTD_CHAT", "MOTD:")
	else
		head = LK("CTEAM_MOTD_CHAT_BY", "MOTD updated by %s:"):format(Plain(motd.a))
	end
	local Theme = CommDKP.Theme
	local hex = Theme and Theme.Hex and Theme:Hex("prmHi") or "|cff4FB8B0"
	TeamInfo.Print(hex .. "[" .. Plain(team.meta.name) .. "]|r |cffFFD100" .. head .. "|r " .. motd.text)
	return true
end

-- Every active team of this character; also prunes motdSeen keys whose team record is gone.
function TeamInfo:CheckAll()
	local entry = MyEntry()
	if not entry or entry.mode ~= "PRM" then return end
	if type(entry.motdSeen) == "table" then
		for id in pairs(entry.motdSeen) do
			if PRM.Store:GetTeam(id) == nil then entry.motdSeen[id] = nil end
		end
	end
	local ids = {}
	for id, m in pairs(type(entry.member) == "table" and entry.member or EMPTY) do
		if type(m) == "table" and m.state == "active" then ids[#ids + 1] = id end
	end
	sort(ids)
	for _, id in ipairs(ids) do self:CheckMotd(id) end
end
