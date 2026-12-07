--[[
	GuildSync engine (AD-46 §14.1-14.4, §15, chunk 46C): CDKPF-GSync registration, codec, envelope,
	receive entry and the lockdown-aware send path. Handlers are stubs until chunk 46F.
	CDKPF-GSync is deliberately NOT part of PRM.Wire.PREFIXES. Never call SendAddonMessage* here:
	every send goes through CommDKP.Sync:SendCommMessage (CommGate defers it in lockdown).
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.Engine = GS.Engine or {}
local E = GS.Engine

local AceSerializer = LibStub:GetLibrary("AceSerializer-3.0")
local LibDeflate = LibStub:GetLibrary("LibDeflate")

-- §15 timings and constants (single table)
E.C = {
	HEAD_LOGIN_DELAY = 8, HEAD_DEBOUNCE = 5, HEAD_INTERVAL_OFFICER = 300,
	WINDOW = 4, NEED_SPREAD = 3, NEED_RETRIES = 2, PAGE_WAIT = 10,
	NEED_COOLDOWN = 30, MAX_NEEDS = 80, MAX_HINTS = 64,
	REFILL_BYTES = 254, MAX_PAGE = 2400, MAX_OP = 2000, MAX_CTL = 254, MAX_INBOUND = 65536,
	PAGE_BUDGET = 48, PAGE_BUDGET_WINDOW = 300,
	CP_DELAY = 60, CP_INTERVAL = 600,
	HEARD_SECONDS = 600, SYNC_SECONDS = 15,
	ATTEST_KEEP = 14 * 86400, QUARANTINE_KEEP = 14 * 86400, PREV_EPOCH_KEEP = 14 * 86400,
	MAX_LOG_OPS = 5000, PRUNE_TO = 4000,
	APPLY_SLICE = 25, RECHECK_SLICE = 500, PRUNE_SLICE = 200,
	DIGEST_WINDOW = 120, BOOTSTRAP_WAIT = 30, BOOTSTRAP_JITTER = 10,
	BASE_AFTER_FULL = 30, BULK_QUIET = 30, IMPORT_JITTER_MIN = 8, IMPORT_JITTER_MAX = 14,
}
local C = E.C
local ENVELOPE_VERSION = 1

E.DROP = { HEAD = true, NEED = true, BATCH = true, CP = true }     -- OP is never dropped (CommGate defers it)
E.PRIO = { HEAD = "NORMAL", NEED = "NORMAL", OP = "NORMAL", BATCH = "BULK", CP = "BULK" }
E.peers = E.peers or {}
E.hints = E.hints or {}
E.reannounce = false

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Trace(fmt, ...)
	local PRM = CommDKP.PRM
	if PRM and PRM.Trace then PRM:Trace(fmt, ...) end
end

------------------------------------------------
-- §14.1 registration
------------------------------------------------
GS.PrefixStatus = GS.PrefixStatus or {}

local function RegisterSucceeded(okApi, code)
	if not okApi then return false end
	if code == true or code == 0 or code == 1 then return true end
	local result = Enum and Enum.RegisterAddonMessagePrefixResult
	if not result or code == nil then return false end
	return code == result.Success or code == result.DuplicatePrefix
end

local warned = false

-- Idempotent. Called as the last line of CommDKP.Sync:OnEnable().
function E:RegisterPrefix()
	if GS.PrefixStatus.ok then return end
	local okApi, code = pcall(function() return C_ChatInfo.RegisterAddonMessagePrefix(GS.PREFIX) end)
	local okComm, commErr = pcall(function()
		CommDKP.Sync:RegisterComm(GS.PREFIX, function(p, m, d, s) E:OnReceive(p, m, d, s) end)
	end)
	local success = RegisterSucceeded(okApi, code)
	local err
	if not okApi then
		err, code = tostring(code), nil
	elseif not success then
		err = "prefix refused"
	end
	if not okComm then err = err or tostring(commErr) end
	local ok = (success and okComm) and true or false
	GS.PrefixStatus = { ok = ok, code = code, err = err }
	if not ok then
		Trace("gsync: prefix %s not registered (code %s, %s)", GS.PREFIX, tostring(code), tostring(err))
		if not warned then
			warned = true
			local fmt = core.L and rawget(core.L, "GSYNC_PREFIX_FAIL")
				or "Guild Sync: could not register %s (code %s). Run /dkp test."
			CommDKP:Print(fmt:format(GS.PREFIX, tostring(code)))
		end
	end
end

------------------------------------------------
-- §14.2 codec (local copy of PRM.Wire's)
------------------------------------------------
local function UsePrintSafe()
	local PRM = CommDKP.PRM
	return PRM and PRM.Wire and PRM.Wire:UsePrintSafe() or false
end

function E:Encode(env)
	local printSafe = UsePrintSafe()
	local ok, text = pcall(function()
		local compressed = LibDeflate:CompressDeflate(AceSerializer:Serialize(env), { level = 9 })
		if printSafe then return LibDeflate:EncodeForPrint(compressed) end
		return LibDeflate:EncodeForWoWAddonChannel(compressed)
	end)
	if not ok or type(text) ~= "string" then
		Trace("gsync: encode failed (%s)", tostring(text))
		return nil
	end
	if text:find("\0", 1, true) then
		Trace("gsync: encoded text contains NUL")
		return nil
	end
	return text
end

local function Inflate(decoded)
	if not decoded then return nil end
	return (LibDeflate:DecompressDeflate(decoded))
end

local function DecodeUnsafe(text)
	local raw = Inflate(LibDeflate:DecodeForWoWAddonChannel(text)) or Inflate(LibDeflate:DecodeForPrint(text))
	if not raw then return nil end
	local ok, env = AceSerializer:Deserialize(raw)
	if ok and type(env) == "table" then return env end
	return nil
end

function E:Decode(text)
	if type(text) ~= "string" or IsSecret(text) then return nil end
	local ok, env = pcall(DecodeUnsafe, text)
	if ok then return env end
	return nil
end

------------------------------------------------
-- §14.3 envelope and receive
------------------------------------------------
local function GuildHash()
	local J = GS.Journal
	local PRM = CommDKP.PRM
	local gk = J and J.Key and J:Key()
	if not (gk and PRM and PRM.Hash) then return nil end
	return PRM.Hash.H32_SHA(gk)
end

function E:BuildEnvelope(k, d)
	local g = GuildHash()
	if g == nil then return nil end
	return { v = ENVELOPE_VERSION, g = g, k = k, d = d }
end

-- Stub handlers; real bodies arrive in chunks 46F/46H.
E.H = E.H or {}
for _, k in ipairs({ "HEAD", "NEED", "OP", "BATCH", "CP" }) do
	E.H[k] = E.H[k] or function() end
end

function E:OnReceive(prefix, msg, dist, sender)
	if IsSecret(prefix) or IsSecret(msg) or IsSecret(dist) or IsSecret(sender) then return end
	if prefix ~= GS.PREFIX or dist ~= "GUILD" then return end
	if type(msg) ~= "string" or #msg > C.MAX_INBOUND then return end
	if type(sender) ~= "string" or CommDKP:IsSelf(sender) then return end
	local J = GS.Journal
	if not (J and J:Ready()) or not core.Initialized then return end
	local env = self:Decode(msg)
	if type(env) ~= "table" or env.v ~= ENVELOPE_VERSION then return end
	if env.g == nil or env.g ~= GuildHash() then return end
	local k = env.k
	local handler = type(k) == "string" and E.H[k]
	if not handler then return end
	local PRM = CommDKP.PRM
	local canon = PRM and PRM.Store and PRM.Store.CanonicalName(sender)
	if not canon then return end
	local d = env.d
	if k == "HEAD" and type(d) == "table" then
		E.peers[canon] = { at = GetTime(), b = d.b }
	end
	local ok, err = xpcall(function() handler(E, d, canon) end, function(e) return tostring(e) end)
	if not ok then Trace("gsync: handler %s failed: %s", tostring(k), tostring(err)) end
end
E.OnReceive = GS.GM(E.OnReceive)

------------------------------------------------
-- §14.4 send
------------------------------------------------
-- Returns true, or false + reason.
function E:Send(k, d, prio)
	if not E.PRIO[k] then return false, "bad_kind" end
	if CommDKP:IsMessagingRestricted() and E.DROP[k] then
		E.reannounce = true
		return false, "dropped_lockdown"
	end
	if not CommDKP:IsCommGateInstalled() then return false, "no_gate" end
	local env = self:BuildEnvelope(k, d)
	if not env then return false, "no_guild" end
	local text = self:Encode(env)
	if not text then return false, "encode" end
	CommDKP.Sync:SendCommMessage(GS.PREFIX, text, "GUILD", nil, prio or E.PRIO[k])
	return true
end
E.Send = GS.GM(E.Send)
