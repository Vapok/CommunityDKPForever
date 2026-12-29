--[[
	PRM wire layer: prefix registration, envelope, codec, send path, offline-whisper filter (AD-38 §4).
	Loads before comm.lua and CommGate.lua: CommDKP.Sync and the CommDKP messaging functions are only
	referenced at call time. Prefixes are derived from the message kind, so only the four below can be sent.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Wire = PRM.Wire or {}
local Wire = PRM.Wire

local AceSerializer = LibStub:GetLibrary("AceSerializer-3.0")
local LibDeflate = LibStub:GetLibrary("LibDeflate")

local WHISPER_WINDOW = 10
local MAX_INBOUND = 65536
local ENVELOPE_VERSION = 1

------------------------------------------------
-- AD-38 §4.1: constants
------------------------------------------------
Wire.PREFIXES = { CTL = "CDKPF-Ctl", OP = "CDKPF-Op", SYNC = "CDKPF-Sync", RAID = "CDKPF-Raid" }
local P = Wire.PREFIXES
local PREFIX_ORDER = { P.CTL, P.OP, P.SYNC, P.RAID }
Wire.PRIO = { [P.CTL] = "ALERT", [P.OP] = "NORMAL", [P.SYNC] = "BULK", [P.RAID] = "ALERT" }
Wire.KINDS = {                                              -- k -> prefix it may travel on
	HEAD = P.CTL, NEED = P.CTL, PRES = P.CTL,               -- PRES: reserved, no CDKP-032 sender
	OP = P.OP,
	BATCH = P.SYNC, ROLES = P.SYNC, BASE = P.SYNC,   -- AD-65: BASE added, CP retired
	LIVE = P.RAID,
	JOINREQ = P.CTL, JOINOK = P.CTL,                        -- AD-41 §5.1: join by code
	PULL = P.CTL, PULLR = P.CTL, HB = P.CTL,                -- AD-70: member pull, heartbeat
	INVITE = P.CTL, INVACK = P.CTL,                         -- AD-71 D-71.10: team invite (officer -> player) and its ack
}
-- INVACK may be built without a local team record (the invitee is pre-member); INVITE carries a team the officer holds
Wire.TEAMLESS = { JOINREQ = true, INVACK = true }
Wire.DROP_IN_LOCKDOWN = { PRES = true, HEAD = true, NEED = true, BATCH = true, BASE = true,    -- AC-32.6
	PULL = true, PULLR = true, HB = true, INVITE = true }
Wire.FRAMED_CTL = { PULL = true, PULLR = true, JOINOK = true }   -- AD-70 §3.8: framed when over MAX_CTL
Wire.MAX_PAGE = 2400          -- BR-32.12: one encoded BATCH/ROLES page
Wire.MAX_OP = 2000            -- one op, encoded standalone
Wire.MAX_CTL = 254            -- HEAD/NEED should stay single-chunk
Wire.GROUP_DIST = { RAID = true, PARTY = true, WHISPER = true }
local PAGED = { BATCH = true, ROLES = true, BASE = true }
local SHORT = { HEAD = true, NEED = true }

PRM.PrefixStatus = PRM.PrefixStatus or {}   -- [prefix] = { ok, code, err }
Wire.SendHook = nil                          -- tests only
Wire.secretDrops = 0

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

------------------------------------------------
-- AD-38 §4.2: registration
------------------------------------------------
local function RegisterSucceeded(okApi, code)
	if not okApi then return false end
	if code == true or code == 0 or code == 1 then return true end
	local result = Enum and Enum.RegisterAddonMessagePrefixResult
	if not result or code == nil then return false end
	return code == result.Success or code == result.DuplicatePrefix
end

local warned = false

-- Idempotent. Called as the last line of CommDKP.Sync:OnEnable().
function Wire:RegisterPrefixes()
	for _, prefix in ipairs(PREFIX_ORDER) do
		local previous = PRM.PrefixStatus[prefix]
		if not (previous and previous.ok) then
			-- called directly first: AceComm drops the return value
			local okApi, code = pcall(function() return C_ChatInfo.RegisterAddonMessagePrefix(prefix) end)
			local okComm, commErr = pcall(function()
				CommDKP.Sync:RegisterComm(prefix, function(p, msg, dist, sender) Wire:OnReceive(p, msg, dist, sender) end)
			end)
			local success = RegisterSucceeded(okApi, code)
			local err
			if not okApi then
				err, code = tostring(code), nil
			elseif not success then
				err = "prefix refused"
			end
			if not okComm then err = err or tostring(commErr) end
			local ok = success and okComm
			PRM.PrefixStatus[prefix] = { ok = ok, code = code, err = err }
			if not ok then
				PRM:Trace("wire: prefix %s not registered (code %s, %s)", prefix, tostring(code), tostring(err))
				if not warned then
					warned = true
					local fmt = core.L and rawget(core.L, "PRM_PREFIX_FAIL")
						or "Player-Ran: could not register %s (code %s). Type /reload. If it keeps happening, report it to the addon author."
					CommDKP:Print(fmt:format(prefix, tostring(code)))
				end
			end
		end
	end
end

-- allOk, "prefix(code), ..." for the ones that are missing or failed.
function Wire:PrefixesOk()
	local failed = {}
	for _, prefix in ipairs(PREFIX_ORDER) do
		local s = PRM.PrefixStatus[prefix]
		if not (s and s.ok) then
			failed[#failed + 1] = prefix .. "(" .. (s and tostring(s.code) or "unregistered") .. ")"
		end
	end
	return #failed == 0, table.concat(failed, ", ")
end

------------------------------------------------
-- AD-38 §4.3: envelope
------------------------------------------------
-- Copy of v without any field whose name starts with "_" (local bookkeeping never leaves the client).
function Wire.StripLocal(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, val in pairs(v) do
		if not (type(k) == "string" and k:sub(1, 1) == "_") then out[k] = Wire.StripLocal(val) end
	end
	return out
end

-- nil for an unknown team; nil, "foreign" for a provider-only id (AD-91 §4.2: no PRM packet names one, TEAMLESS kinds
-- included). `sig` is reserved and never set in v1.1.
function Wire:BuildEnvelope(teamId, k, d)
	if PRM.IsForeign(teamId) then return nil, "foreign" end
	local team = PRM:ResolveTeam(teamId)
	local rv
	if team and type(team.roles) == "table" then
		rv = team.roles.rv
	elseif not team and Wire.TEAMLESS[k] then
		rv = 1                                              -- the joiner holds no record yet
	else
		return nil
	end
	return { v = ENVELOPE_VERSION, t = teamId, k = k, rv = rv, d = Wire.StripLocal(d) }
end

------------------------------------------------
-- AD-38 §4.4: codec
------------------------------------------------
local function Prefs()
	local p = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__prm")
	return type(p) == "table" and type(p.prefs) == "table" and p.prefs or nil
end

function Wire:UsePrintSafe()
	if self.forcePrintSafe == true then return true end
	local prefs = Prefs()
	return prefs ~= nil and prefs.wirePrintSafe == true
end

function Wire:SetPrintSafe(on)
	if PRM.Store.readOnly then return end
	local prefs = Prefs()
	if prefs then prefs.wirePrintSafe = on and true or false end
end

Wire.PAGE_LEVEL = 6                                      -- R-66.2: BATCH / ROLES / BASE; everything else stays at 9

local function EncodeWith(env, printSafe, level)         -- level nil = 9
	local ok, text = pcall(function()
		local compressed = LibDeflate:CompressDeflate(AceSerializer:Serialize(env), { level = level or 9 })
		if printSafe then return LibDeflate:EncodeForPrint(compressed) end
		return LibDeflate:EncodeForWoWAddonChannel(compressed)
	end)
	if not ok or type(text) ~= "string" then
		PRM:Trace("wire: encode failed (%s)", tostring(text))
		return nil
	end
	if text:find("\0", 1, true) then
		PRM:Trace("wire: encoded text contains NUL")
		return nil
	end
	return text
end

function Wire:Encode(env)
	return EncodeWith(env, self:UsePrintSafe())
end

-- Raw (pre-Deflate) length of v as the envelope serializer writes it; nil if it does not serialize. No Deflate.
function Wire:RawLen(v)
	local ok, s = pcall(AceSerializer.Serialize, AceSerializer, v)
	return ok and type(s) == "string" and #s or nil
end

-- Sendable text of a PAGED kind for teamId, or nil, reason ("bad_kind" | "foreign" | "encode"). One Serialize + one
-- Deflate.
function Wire:EncodePage(teamId, k, d)
	if not PAGED[k] then return nil, "bad_kind" end
	local env, why = self:BuildEnvelope(teamId, k, d)
	local text = env and EncodeWith(env, self:UsePrintSafe(), Wire.PAGE_LEVEL)
	if not text then return nil, why or "encode" end
	return text
end

local function Inflate(decoded)
	if not decoded then return nil end
	return (LibDeflate:DecompressDeflate(decoded))
end

local function DecodeUnsafe(text)
	-- addon-channel codec first, print-safe fallback second (BR-32.10)
	local raw = Inflate(LibDeflate:DecodeForWoWAddonChannel(text)) or Inflate(LibDeflate:DecodeForPrint(text))
	if not raw then return nil end
	local ok, env = AceSerializer:Deserialize(raw)
	if ok and type(env) == "table" then return env end
	return nil
end

-- The envelope table, or nil for anything that does not decode.
function Wire:Decode(text)
	if type(text) ~= "string" or IsSecret(text) then return nil end
	local ok, env = pcall(DecodeUnsafe, text)
	if ok then return env end
	return nil
end

------------------------------------------------
-- AD-38 §4.6: offline-whisper filter
------------------------------------------------
Wire._whispered = {}          -- [lower(canonical)] = expiry (GetTime() based)

function Wire:NoteWhisper(canonical)
	if type(canonical) ~= "string" or IsSecret(canonical) then return end
	self._whispered[canonical:lower()] = GetTime() + WHISPER_WINDOW
end

local offlinePattern          -- nil: not built yet; false: no usable global string

local function OfflinePattern()
	if offlinePattern == nil then
		local fmt = ERR_CHAT_PLAYER_NOT_FOUND_S
		offlinePattern = false
		if type(fmt) == "string" then
			local escaped = fmt:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?]", "%%%0")
			local pattern, n = escaped:gsub("%%%%s", "(.+)")
			if n == 1 then offlinePattern = "^" .. pattern .. "$" end
		end
	end
	return offlinePattern
end

-- Chat message filter: true hides the line. Only the offline notice for a name the addon just whispered.
function Wire.SystemFilter(_, _, msg)
	local now = GetTime()
	local whispered = Wire._whispered
	for key, expiresAt in pairs(whispered) do
		if now > expiresAt then whispered[key] = nil end
	end
	if type(msg) ~= "string" or IsSecret(msg) then return false end
	local pattern = OfflinePattern()
	if not pattern then return false end
	local name = msg:match(pattern)
	name = name and PRM.Store.CanonicalName(name)
	if not name then return false end
	if whispered[name:lower()] == nil then return false end
	if Wire.onOffline then pcall(Wire.onOffline, name) end    -- AD-70 §3.8: told the canonical name of a hidden line
	return true
end

-- Idempotent.
function Wire:InstallSystemFilter()
	if self._filterInstalled then return end
	local add = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter) or ChatFrame_AddMessageEventFilter
	if type(add) ~= "function" then
		PRM:Trace("wire: no chat filter API")
		return
	end
	local ok, err = pcall(add, "CHAT_MSG_SYSTEM", Wire.SystemFilter)
	if ok then
		self._filterInstalled = true
	else
		PRM:Trace("wire: chat filter not installed (%s)", tostring(err))
	end
end

if CreateFrame then
	local loginFrame = CreateFrame("Frame")
	loginFrame:RegisterEvent("PLAYER_LOGIN")
	loginFrame:SetScript("OnEvent", function() Wire:InstallSystemFilter() end)
end

------------------------------------------------
-- AD-38 §4.5: send path
------------------------------------------------
-- The checks shared by Send and SendText (I-66.4: same reasons, same order).
-- prefix, dist, target, restricted   or   nil, reason
local function Gate(k, dist, target, textOnly)
	if PRM.Store.readOnly then return nil, "readonly" end
	local prefix = k ~= nil and Wire.KINDS[k] or nil
	if not prefix or (textOnly and not PAGED[k]) then return nil, "bad_kind" end
	if not (CommDKP.IsCommGateInstalled and CommDKP:IsCommGateInstalled()) then   -- BR-PR19: never bypass the gate
		PRM:Trace("wire: %s refused, CommGate not installed", k)
		return nil, "no_gate"
	end
	dist = dist or CommDKP:GetGroupCommChannel(false)
	if not (dist and Wire.GROUP_DIST[dist]) then return nil, "no_channel" end
	if dist == "WHISPER" then
		target = PRM.Store.CanonicalName(target)
		if not PRM.Store.IsFullName(target) then return nil, "not_full_name" end   -- E-2
	else
		target = nil
	end
	local restricted = CommDKP:IsMessagingRestricted()
	if restricted and Wire.DROP_IN_LOCKDOWN[k] then return nil, "dropped_lockdown" end
	return prefix, dist, target, restricted
end

local function Deliver(k, prefix, text, dist, target, restricted)
	if PAGED[k] and #text > Wire.MAX_PAGE then
		PRM:Trace("wire: %s page too large (%d)", k, #text)
		return false, "too_large"
	end
	if SHORT[k] and #text > Wire.MAX_CTL then PRM:Trace("wire: %s is multi-chunk (%d)", k, #text) end
	if dist == "WHISPER" and Wire.FRAMED_CTL[k] and #text > Wire.MAX_CTL
		and PRM.Frames and (k == "PULL" or PRM.Frames:IsCapable(target)) then   -- AD-70 §3.8 / D-70.3
		Wire:NoteWhisper(target)
		return PRM.Frames:SendOne(prefix, target, text, Wire.PRIO[prefix])
	end
	if dist == "WHISPER" then Wire:NoteWhisper(target) end
	local prio = Wire.PRIO[prefix]
	CommDKP.Sync:SendCommMessage(prefix, text, dist, target, prio)
	if Wire.SendHook then Wire.SendHook(prefix, text, dist, target, prio) end
	return true, restricted and "deferred" or "sent"
end

-- ok, reason: "sent"|"deferred"|"framed"|"dropped_lockdown"|"no_gate"|"no_channel"|"not_full_name"|"too_large"|
-- "bad_kind"|"readonly"|"foreign"|"encode" (a framed send can also return "busy", see Frames:SendOne)
function Wire:Send(teamId, k, d, dist, target)
	local prefix, dist2, target2, restricted = Gate(k, dist, target)
	if not prefix then return false, dist2 end
	local env, why = self:BuildEnvelope(teamId, k, d)
	local text = env and EncodeWith(env, self:UsePrintSafe(), PAGED[k] and Wire.PAGE_LEVEL or nil)   -- R-66.3
	if not text then return false, why or "encode" end
	return Deliver(k, prefix, text, dist2, target2, restricted)
end

-- A page whose text was already built by EncodePage. PAGED kinds only; no encode.
function Wire:SendText(teamId, k, text, dist, target)   -- the envelope is inside text; teamId is only checked
	if PRM.IsForeign(teamId) then return false, "foreign" end   -- AD-91 §4.2
	local prefix, dist2, target2, restricted = Gate(k, dist, target, true)
	if not prefix then return false, dist2 end
	if type(text) ~= "string" or text == "" or text:find("\0", 1, true) then return false, "encode" end
	return Deliver(k, prefix, text, dist2, target2, restricted)
end

-- AD-70 §14.3 (D-70.42): one raw frame by WHISPER, for PRM.Frames. target is already canonical and the
-- CommGate check was made when the stream was opened.
function Wire:SendFrame(prefix, target, text, prio)
	if PRM.Store.readOnly or not (prefix == P.SYNC or prefix == P.CTL)
		or type(text) ~= "string" or text == "" then return false end
	self:NoteWhisper(target)
	CommDKP.Sync:SendCommMessage(prefix, text, "WHISPER", target, prio)
	if Wire.SendHook then Wire.SendHook(prefix, text, "WHISPER", target, prio) end
	return true
end

------------------------------------------------
-- AD-38 §4.7 / 4.8: receive entry and names
------------------------------------------------
function Wire:OnReceive(prefix, msg, dist, sender)
	if IsSecret(prefix) or IsSecret(msg) or IsSecret(dist) or IsSecret(sender) then
		Wire.secretDrops = Wire.secretDrops + 1
		PRM:Trace("wire: secret value dropped (%d)", Wire.secretDrops)
		return
	end
	if type(msg) ~= "string" or #msg > MAX_INBOUND or not (dist and Wire.GROUP_DIST[dist]) then return end
	if dist == "WHISPER" and msg:byte(1) == 126 and PRM.Frames and PRM.Frames:OnRaw(prefix, msg, sender) then return end
	if PRM.Shell and PRM.Shell.OnReceive then
		PRM.Shell:OnReceive(prefix, msg, dist, sender)
	else
		PRM:Trace("wire: %s dropped, no receiver", tostring(prefix))
	end
end

-- Canonical full name of an inbound sender, or nil (BR-32.11).
function Wire.Sender(sender)
	local name = PRM.Store.CanonicalName(sender)
	if name and PRM.Store.IsFullName(name) then return name end
	return nil
end

------------------------------------------------
-- AD-38 §4.9: in-memory self test
------------------------------------------------
local function DeepEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then return a == b end
	for k, v in pairs(a) do
		if not DeepEqual(v, b[k]) then return false end
	end
	for k in pairs(b) do
		if a[k] == nil then return false end
	end
	return true
end

-- ok, detail
function Wire:RunSelfTest()
	local bytes = {}
	for i = 1, 255 do bytes[i] = string.char(i) end
	local env = { v = ENVELOPE_VERSION, t = "selftest", k = "OP", rv = 1,
		d = { probe = table.concat(bytes), n = 42, flag = true } }
	for _, printSafe in ipairs({ false, true }) do
		local label = printSafe and "print-safe" or "addon"
		local text = EncodeWith(env, printSafe)
		if not text then return false, label .. " encode failed" end
		if not DeepEqual(env, self:Decode(text)) then return false, label .. " round trip mismatch" end
	end
	return true, ""
end
