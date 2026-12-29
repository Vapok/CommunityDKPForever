--[[
	Guild Guest Pass wire (AD-91 §5.1, §5.2, CDKP-091 chunk 91-13): one WHISPER-only prefix, envelope, codec,
	validation, inbound limits and the offline-line chain. Flows register their handlers with Wire:On; nothing
	here touches saved data. Messages over MAX_DIRECT bytes use PRM.Frames on the same prefix.
	Loads after PRM.Pull / PRM.Invite, so the onOffline chain below wraps theirs.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM

CommDKP.Guest = CommDKP.Guest or {}
CommDKP.Guest.Wire = CommDKP.Guest.Wire or {}
local Wire = CommDKP.Guest.Wire

local AceSerializer = LibStub:GetLibrary("AceSerializer-3.0")
local LibDeflate = LibStub:GetLibrary("LibDeflate")

Wire.PREFIX = "CDKPF-Guest"
Wire.VERSION = 1
Wire.GP = 1
Wire.LEVEL = 6
Wire.MAX_DIRECT = 254          -- bytes of one unframed message, both directions
Wire.MAX_PAGE = PRM.Wire.MAX_PAGE
Wire.CTL_MAX, Wire.CTL_WINDOW = 6, 10       -- control messages per sender
Wire.REQ_WINDOW = 60                        -- one REQ per sender

-- Bulk and data kinds: not counted as control messages (Frames' stream pools bound the framed ones).
local BULK = { MAN = true, SEC = true, FIN = true, DLT = true }
local PRIO = { MAN = "BULK", SEC = "BULK", FIN = "BULK", DLT = "NORMAL" }        -- every other kind: ALERT

local CLOCK_SKEW = 600
local MAX_EXACT = 9007199254740992
local MAX_NAME, MAX_LABEL, MAX_SHORT = 64, 64, 32
local MAX_SUMS, MAX_DLT_ROWS = 1024, 10
local MAX_BLOCKS = 64
local TOKEN_CHARS = "[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]"
local TOKEN_PATTERN = "^" .. TOKEN_CHARS:rep(4) .. "%-" .. TOKEN_CHARS:rep(4) .. "$"

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function Trace(...)
	PRM:Trace(...)
end

------------------------------------------------
-- §5.2: field validators. Each returns the value to keep, or nil when invalid.
------------------------------------------------
local function Text(max)
	return function(v)
		if type(v) == "string" and not IsSecret(v) and v ~= "" and #v <= max then return v end
	end
end

local function Int(v)
	if type(v) == "number" and not IsSecret(v) and v >= 0 and v <= MAX_EXACT and v == math.floor(v) then return v end
end

local function Stamp(v)                                       -- a server-time based stamp (g, rt, asOf)
	v = Int(v)
	if v and v <= (GetServerTime and GetServerTime() or 0) + CLOCK_SKEW then return v end
end

local function Number(v)                                      -- a balance: any finite number
	if type(v) == "number" and not IsSecret(v) and v == v and v > -MAX_EXACT and v < MAX_EXACT then return v end
end

local function Label(v)
	v = Text(MAX_LABEL)(v)
	if v and not v:find("|", 1, true) then return v end
end

local function Name(v)
	v = Text(MAX_NAME)(v)
	local n = v and PRM.Store.CanonicalName(v)
	if n and PRM.Store.IsFullName(n) and not n:find("|", 1, true) then return n end
end

local function Token(v)
	v = Text(9)(v)
	if v and v:find(TOKEN_PATTERN) then return v end
end

local function Class(v)
	v = Text(MAX_SHORT)(v)
	if v and v:find("^%u+$") then return v end
end

local function Idx(v)
	v = Text(3)(v)
	if v and v:find("^%d+$") then return v end
end

local function GuildHashText(v)
	v = Text(8)(v)
	if v and #v == 8 and not v:find("[^0-9a-f]") then return v end
end

local function OneOf(...)
	local set = {}
	for i = 1, select("#", ...) do set[(select(i, ...))] = true end
	return function(v)
		if not IsSecret(v) and set[v] then return v end
	end
end

local function Flag(v)                                        -- "1 or nil"
	if v == 1 then return v end
end

local function Busy(v)
	if type(v) == "boolean" then return v end
	return Int(v)
end

local function Table(v)
	if type(v) == "table" then return v end
end

local function NameList(max)                                 -- 1 to max full names
	return function(v)
		if type(v) ~= "table" or #v < 1 or #v > max then return nil end
		local out = {}
		for i = 1, #v do
			out[i] = Name(v[i])
			if not out[i] then return nil end
		end
		return out
	end
end

local Officers = NameList(3)                                  -- INV / GRANT
local Vouched = NameList(10)                                  -- REQA "wait" (AD-91 §13, 91-17a)

local function SectionId(v)
	v = Text(12)(v)
	if v and (v:find("^[MORP]$") or v:find("^[HL]%d+$")) then return v end
end

local function Sums(v)
	if type(v) ~= "table" then return nil end
	local out, n = {}, 0
	for id, sum in pairs(v) do
		n = n + 1
		if n > MAX_SUMS or not SectionId(id) or not Text(16)(sum) then return nil end
		out[id] = sum
	end
	return out
end

local function Digests(v)                                     -- { [26-week block] = 8 hex }
	if type(v) ~= "table" then return nil end
	local out, n = {}, 0
	for block, hash in pairs(v) do
		n = n + 1
		if n > MAX_BLOCKS or not Int(block) or not GuildHashText(hash) then return nil end
		out[block] = hash
	end
	return out
end

local function Sections(v)
	if type(v) ~= "table" then return nil end
	local out, n = {}, 0
	for id, s in pairs(v) do
		n = n + 1
		if n > MAX_SUMS or not SectionId(id) or type(s) ~= "table" or not Text(16)(s.sum) or not Int(s.rows) then
			return nil
		end
		out[id] = { sum = s.sum, rows = s.rows }
	end
	return out
end

local function Rows(v)
	if type(v) ~= "table" or #v > MAX_DLT_ROWS then return nil end
	for _, row in pairs(v) do
		if type(row) ~= "table" then return nil end
	end
	return v
end

local function ItemRef(v)
	return Int(v) or Text(MAX_LABEL)(v)
end

-- kind -> { required = {field = validator}, optional = {...} }. Unknown fields are dropped.
local KINDS = {
	REQ = { req = { tok = Token, r = Text(MAX_SHORT), rt = Stamp }, opt = { cl = Class, gn = Label } },
	REQA = { req = { r = Text(MAX_SHORT), st = OneOf("wait", "dec", "member", "bad") },
		opt = { team = Label, guild = Label, gh = GuildHashText, t = Idx, off = Vouched } },
	WDR = { req = { tok = Token, r = Text(MAX_SHORT), rt = Stamp } },
	INV = { req = { g = Stamp, team = Label, guild = Label, off = Officers } },
	INVA = { req = { g = Stamp, st = OneOf("ok", "member", "have") } },
	ACC = { req = { g = Stamp }, opt = { cl = Class } },
	GRANT = { req = { g = Stamp, team = Label, guild = Label, off = Officers } },
	GOK = { req = { g = Stamp } },
	CLOSED = { req = { g = Stamp } },
	HI = { req = { g = Stamp, asL = Int, fmt = Int }, opt = { sums = Sums, live = Flag, cut = Int, lo = Int, old = Digests } },
	HIA = { req = { st = OneOf("ok", "same", "busy", "unhealthy", "unknown", "nopass") },
		opt = { ver = Int, busy = Busy } },
	MAN = { req = { secs = Sections, asL = Int }, opt = { floor = Int, asOf = Stamp, n = Int, bl = Int } },
	-- SEC keeps its other fields: Snap / Pull check every row against the section whitelist.
	SEC = { req = { id = SectionId, rows = Table }, keep = true },
	FIN = { req = {}, keep = true },
	REV = { req = { g = Stamp, n = Name, why = OneOf("roster", "self", "joined") } },
	BYE = { req = { g = Stamp } },
	BYEA = { req = { g = Stamp } },
	DLT = { req = { b = Int, seq = Int }, opt = { r = Table, l = Rows, h = Rows } },
	NAC = { req = { i = ItemRef, why = OneOf("ended", "lock") } },
}
Wire.KINDS = KINDS

-- Sent before the sender knows the team: t and gh may be empty (resolved by token).
local TEAMLESS = { REQ = true, WDR = true, REQA = true }

-- A validated copy of a kind's payload, or nil.
function Wire.Clean(k, d)
	local spec = k ~= nil and KINDS[k] or nil
	if not spec or type(d) ~= "table" then return nil end
	local out = {}
	if spec.keep then
		for key, v in pairs(d) do out[key] = v end
	end
	for key, check in pairs(spec.req) do
		local v = check(d[key])
		if v == nil then return nil end
		out[key] = v
	end
	for key, check in pairs(spec.opt or {}) do
		if d[key] ~= nil then
			local v = check(d[key])
			if v == nil then return nil end
			out[key] = v
		end
	end
	return out
end

-- A validated envelope { k, gh, t, d }, or nil.
local function CleanEnvelope(env)
	if type(env) ~= "table" or env.v ~= Wire.VERSION or env.gp ~= Wire.GP then return nil end
	local k, gh, t = env.k, env.gh, env.t
	if type(k) ~= "string" or not KINDS[k] then return nil end
	local teamless = TEAMLESS[k] and gh == "" and t == ""
	if not teamless and not (GuildHashText(gh) and Idx(t)) then return nil end
	local d = Wire.Clean(k, env.d)
	if not d then return nil end
	return { v = Wire.VERSION, gp = Wire.GP, k = k, gh = gh, t = t, d = d }
end

------------------------------------------------
-- codec
------------------------------------------------
function Wire.GuildHash(gk)
	return type(gk) == "string" and gk ~= "" and PRM.Hash.H32_SHA(gk) or ""
end

-- Sendable text, or nil, "invalid" | "encode". ctx = { gk = guild key | gh = hash, idx = "1" }; nil for a code request.
function Wire:Encode(k, d, ctx)
	ctx = ctx or {}
	local env = CleanEnvelope({ v = self.VERSION, gp = self.GP, k = k, gh = ctx.gh or self.GuildHash(ctx.gk),
		t = ctx.idx and tostring(ctx.idx) or "", d = d })
	if not env then return nil, "invalid" end
	local ok, text = pcall(function()
		local compressed = LibDeflate:CompressDeflate(AceSerializer:Serialize(env), { level = self.LEVEL })
		if PRM.Wire:UsePrintSafe() then return LibDeflate:EncodeForPrint(compressed) end
		return LibDeflate:EncodeForWoWAddonChannel(compressed)
	end)
	if not ok or type(text) ~= "string" or text:find("\0", 1, true) then return nil, "encode" end
	return text
end

-- The raw envelope table (not yet validated), or nil. Same two codecs as PRM.
function Wire:Decode(text)
	return PRM.Wire:Decode(text)
end

------------------------------------------------
-- send
------------------------------------------------
-- One raw message or frame. Every send of this prefix ends here: WHISPER, offline line noted, CommGate-wrapped.
local function Transmit(prefix, target, text, prio)
	PRM.Wire:NoteWhisper(target)
	CommDKP.Sync:SendCommMessage(prefix, text, "WHISPER", target, prio)
end

-- true, "sent" | "deferred" | "framed", or false, "invalid" | "encode" | "not_full_name" | "no_gate" | "too_large" |
-- "busy" (no free outbound stream)
function Wire:Send(target, k, d, ctx)
	local name = Name(target)
	if not name then return false, "not_full_name" end
	if not (CommDKP.IsCommGateInstalled and CommDKP:IsCommGateInstalled()) then return false, "no_gate" end
	local text, why = self:Encode(k, d, ctx)
	if not text then
		Trace("guest: %s not sent (%s)", tostring(k), why)
		return false, why
	end
	local prio = PRIO[k] or "ALERT"
	if #text > self.MAX_DIRECT then
		return PRM.Frames:SendOne(self.PREFIX, name, text, prio)
	end
	Transmit(self.PREFIX, name, text, prio)
	return true, CommDKP:IsMessagingRestricted() and "deferred" or "sent"
end

------------------------------------------------
-- inbound limits
------------------------------------------------
local control, requested = {}, {}          -- [lower(sender)] = times / last REQ
local nextSweep = 0

local function Sweep(now)
	if now < nextSweep then return end
	nextSweep = now + Wire.REQ_WINDOW
	for key, times in pairs(control) do
		if now - times[#times] >= Wire.CTL_WINDOW then control[key] = nil end
	end
	for key, at in pairs(requested) do
		if now - at >= Wire.REQ_WINDOW then requested[key] = nil end
	end
end

local function Allowed(sender, k)
	if BULK[k] then return true end
	local now, key = GetTime(), sender:lower()
	Sweep(now)
	if k == "REQ" and requested[key] and now - requested[key] < Wire.REQ_WINDOW then return false end
	local times = control[key] or {}
	for i = #times, 1, -1 do
		if now - times[i] >= Wire.CTL_WINDOW then table.remove(times, i) end
	end
	if #times >= Wire.CTL_MAX then return false end
	times[#times + 1] = now
	control[key] = times
	if k == "REQ" then requested[key] = now end
	return true
end

------------------------------------------------
-- receive
------------------------------------------------
local handlers, offline = {}, {}
Wire.stats = Wire.stats or { invalid = 0, limited = 0, delivered = 0 }

-- One handler per kind: fn(envelope, sender). sender is the canonical full name.
function Wire:On(k, fn)
	if KINDS[k] then handlers[k] = fn end
end

local function Dispatch(env, sender)
	local from = Name(sender)
	if not from or CommDKP:IsSelf(from) then return end
	local clean = CleanEnvelope(env)
	if not clean then
		Wire.stats.invalid = Wire.stats.invalid + 1
		Trace("guest: invalid message dropped")
		return
	end
	if not Allowed(from, clean.k) then
		Wire.stats.limited = Wire.stats.limited + 1
		Trace("guest: %s over the rate limit", clean.k)
		return
	end
	Wire.stats.delivered = Wire.stats.delivered + 1
	local fn = handlers[clean.k]
	if fn then xpcall(function() fn(clean, from) end, geterrorhandler()) end
end

function Wire:OnReceive(prefix, msg, dist, sender)
	if IsSecret(prefix) or IsSecret(msg) or IsSecret(dist) or IsSecret(sender) then return end
	if prefix ~= self.PREFIX or dist ~= "WHISPER" or type(msg) ~= "string" then return end
	if msg:byte(1) == 126 and PRM.Frames:OnRaw(prefix, msg, sender) then return end
	if #msg > self.MAX_DIRECT then
		self.stats.invalid = self.stats.invalid + 1
		return
	end
	Dispatch(self:Decode(msg), sender)
end

------------------------------------------------
-- offline-line chain: chained, never overwritten
------------------------------------------------
-- fn(canonicalName) for every offline line the PRM filter hides, whoever whispered.
function Wire:OnOffline(fn)
	offline[#offline + 1] = fn
end

local previous = PRM.Wire.onOffline
PRM.Wire.onOffline = function(name)
	if previous then xpcall(function() previous(name) end, geterrorhandler()) end
	for _, fn in ipairs(offline) do
		xpcall(function() fn(name) end, geterrorhandler())
	end
end

------------------------------------------------
-- registration
------------------------------------------------
PRM.Frames.RegisterChannel(Wire.PREFIX, {
	send = Transmit,
	decode = function(text) return Wire:Decode(text) end,
	deliver = Dispatch,
	maxTx = 2, maxRx = 2, maxPage = Wire.MAX_PAGE,
	-- one unannounced single-page stream per sender: the long control kinds. More pages need Frames:Expect.
	needExpect = function() return false end,
})

local registered = false

-- Idempotent. AceComm drops the client's return value, so the client API is called directly first.
function Wire:RegisterPrefix()
	if registered then return end
	local okApi = pcall(function() C_ChatInfo.RegisterAddonMessagePrefix(self.PREFIX) end)
	local okComm = pcall(function()
		CommDKP.Sync:RegisterComm(self.PREFIX, function(p, m, d, s) Wire:OnReceive(p, m, d, s) end)
	end)
	registered = okApi and okComm
	if not registered then Trace("guest: prefix not registered") end
end

if CreateFrame then
	local loginFrame = CreateFrame("Frame")
	loginFrame:RegisterEvent("PLAYER_LOGIN")
	loginFrame:SetScript("OnEvent", function() Wire:RegisterPrefix() end)
end
