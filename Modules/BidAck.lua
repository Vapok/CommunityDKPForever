-- [addon-developer] CDKP-049 (AD-54, chunk 54A): accepted-bid indicator core.
-- Display-only session state: no SavedVariables, no direct addon-message API calls (sends go through CommDKP.Sync:SendData / PRM.Raid:SendBidAck),
-- Secret-safe. Every cross-file call is resolved at call time, so the only load-order need is "before first use"
-- (.toc: directly after Modules/BidInterface.lua, before Modules/LootDrop/Model.lua).
local _, core = ...
local CommDKP = core.CommDKP
local L = core.L or {}
local BA = CommDKP.BidAck or {}
CommDKP.BidAck = BA

BA.WIRE_V, BA.MAX_VALUE, BA.PREFIX = 1, 10000000, "CommDKPBidAck"
BA.TIMEOUT, BA.TEXT_MAX = 5, 120   -- AD-97: seconds without a reply; bytes of the Loot Master's refusal text
BA.GREEN = { 0.424, 0.796, 0.373, 1 }   -- POSITIVE #6CCB5F
BA.auction = nil  -- bidder side: { cid, itemKey, by }   the auction my Submit Bid window shows
BA.current = nil  -- bidder side: { cid, itemKey, kind = "dkp"|"roll", amount, pct, lo, hi }
BA.own = nil      -- auctioneer side: { cid, itemKey, open = bool, outstanding = { [lower(name)] = name } }
BA.op = nil       -- AD-97 bidder side: feedback for the last click { phase, auction, req, val, ... }; never modified, only replaced
BA.seq = BA.seq or 0   -- AD-97: bumped by every BeginAuction

local function secret(v) return issecretvalue and issecretvalue(v) or false end
local function IsText(v) return type(v) == "string" and not secret(v) end
local function IsNum(v) return type(v) == "number" and not secret(v) and v == v and v >= -1e300 and v <= 1e300 end

local function Trace(fmt, ...)
	if core.CommTrace and CommDKP.CommTrace then CommDKP:CommTrace(fmt, ...) end
end

local function PRM() return CommDKP.PRM end

-- AD-73: resolved at call time (Modules/SpecTier.lua loads before first use).
local function NormSpec(v)
	local T = CommDKP.SpecTier
	if T and T.Norm then return T.Norm(v) end
	if v == "MS" or v == "OS" then return v end
	return nil
end

local function IsTeamCtx(ctx)
	local p = PRM()
	return p ~= nil and type(p.IsPRMContext) == "function" and p:IsPRMContext(ctx) and true or false
end

local function ExecIsTeam()
	local p = PRM()
	if not (p and p.GetExecContext) then return false, nil end
	local ctx = p:GetExecContext()
	return IsTeamCtx(ctx), ctx
end

local function ValidTeamId(id)
	if not IsText(id) or #id > 40 then return false end
	local p = PRM()
	local store = p and p.Store
	if store and store.IsValidTeamId then return store.IsValidTeamId(id) and true or false end
	return id:match("^[0-9a-z]+%.[0-9a-z]+%.[0-9a-z]+$") ~= nil
end

------------------------------------------------------------------ pure helpers

function BA.CidOf(ctx)
	if IsTeamCtx(ctx) and IsText(ctx.teamId) then return ctx.teamId end
	return "g"
end

function BA.ItemKeyOf(link)
	if not IsText(link) then return nil end
	return link:match("|Hitem:(%d+)")
end

local function EntryAckBase(entry, modes, cost)
	if entry.roll ~= nil then
		local lo, hi = tostring(entry.range or ""):match("(%d+)%-(%d+)")
		lo, hi = tonumber(lo), tonumber(hi)
		local amount = tonumber(entry.roll)
		if not (lo and hi and amount) then return nil end
		return { kind = "roll", amount = amount, lo = lo, hi = hi }
	end
	if entry.bid ~= nil then
		local amount = tonumber(entry.bid)
		if not amount then return nil end
		return { kind = "dkp", amount = amount }
	end
	if entry.dkp ~= nil then
		local amount = tonumber(cost)
		if not amount then return nil end
		return { kind = "dkp", amount = amount, pct = (type(modes) == "table" and modes.costvalue == "Percent") or nil }
	end
	return nil
end

function BA.EntryAck(entry, modes, cost)
	if type(entry) ~= "table" then return nil end
	local ack = EntryAckBase(entry, modes, cost)
	if ack then ack.spec = NormSpec(entry.spec) end
	return ack
end

function BA.SameAck(a, b)
	if a == nil and b == nil then return true end
	if a == nil or b == nil then return false end
	return a.kind == b.kind and a.amount == b.amount and a.pct == b.pct and a.lo == b.lo and a.hi == b.hi and a.spec == b.spec
end

function BA.Encode(val, cid, itemKey)
	if val == nil then return { v = BA.WIRE_V, c = cid, i = itemKey, k = "x" } end
	if val.kind == "roll" then
		return { v = BA.WIRE_V, c = cid, i = itemKey, k = "r", a = val.amount, lo = val.lo, hi = val.hi, s = val.spec }
	end
	return { v = BA.WIRE_V, c = cid, i = itemKey, k = "d", a = val.amount, p = val.pct or nil, s = val.spec }
end

local function IsInt(n) return n == math.floor(n) end

------------------------------------------------------------------ refusals (AD-97)

local CODES = { min = true, max = true, have = true, neg = true, noval = true, inv = true, other = true }
local NEEDS_NUM = { min = true, max = true, have = true }
-- the Loot Master's own refusal strings -> code (AD-97 §3.1)
local REASONS = {
	{ "BIDDENIEDMINBID", "min" }, { "BIDDENIEDEXCEEDMAX", "max" }, { "BIDDENIEDONLYHAVE", "have" }, { "ROLLNOTACCEPTED", "have" },
	{ "BIDDENIEDNEGATIVE", "neg" }, { "BIDDENIEDNOVALUE", "noval" }, { "BIDDENIEDINVALID", "inv" },
}

local function Utf8Cut(s, n)
	if #s <= n then return s end
	s = s:sub(1, n)
	local len = #s
	for i = len, math.max(len - 3, 1), -1 do
		local b = s:byte(i)
		if b >= 192 then
			local need = (b >= 240 and 4) or (b >= 224 and 3) or 2
			if len - i + 1 < need then s = s:sub(1, i - 1) end
			break
		elseif b < 128 then
			break
		end
	end
	return s
end

-- Escape-free, capped refusal text, or nil. Used by the sender and by the receiver.
local function CleanText(s)
	if not IsText(s) then return nil end
	local W = CommDKP.Widgets
	if W and W.StripEscapes then
		s = W.StripEscapes(s)
	else
		s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|", ""):gsub("[%z\1-\31]", "")
	end
	s = Utf8Cut(s, BA.TEXT_MAX)
	if s == "" then return nil end
	return s
end

-- Loot Master side: this client's refusal whisper -> code [, the number it shows].
function BA.ReasonOf(text)
	if not IsText(text) then return "other", nil end
	for _, r in ipairs(REASONS) do
		local prefix = L[r[1]]
		if type(prefix) == "string" and prefix ~= "" and text:find(prefix, 1, true) == 1 then
			local num
			if NEEDS_NUM[r[2]] then num = tonumber(text:sub(#prefix + 1):match("%-?%d+%.?%d*")) end
			return r[2], num
		end
	end
	return "other", nil
end

-- k = "n" payload. own = the bidder's ack that still counts (BA.EntryAck shape) or nil.
function BA.EncodeRefusal(cid, itemKey, code, num, text, cancel, own)
	if not CODES[code] or (NEEDS_NUM[code] and not IsNum(num)) then code = "other" end
	local x = { v = BA.WIRE_V, c = cid, i = itemKey, k = "n", r = code }
	if NEEDS_NUM[code] then x.a = num end
	if code == "other" then x.t = CleanText(text) end
	if cancel then x.q = "c" end
	if own then
		local o = BA.Encode(own, cid, itemKey)
		o.v, o.c, o.i = nil, nil, nil
		x.o = o
	end
	return x
end

local function ValidateRefusal(t, c, i)
	local r, a, text, q, o = t.r, t.a, t.t, t.q, t.o
	if secret(r) or secret(a) or secret(text) or secret(q) or secret(o) then return nil, "secret" end
	if type(o) == "table" then
		for _, f in pairs(o) do
			if secret(f) then return nil, "secret" end
		end
	end
	local code = (IsText(r) and CODES[r]) and r or "other"
	local num = (IsNum(a) and math.abs(a) <= BA.MAX_VALUE) and a or nil
	if NEEDS_NUM[code] and not num then code = "other" end
	if not NEEDS_NUM[code] then num = nil end
	local own
	if type(o) == "table" and (o.k == "d" or o.k == "r") then
		own = BA.Validate({ v = BA.WIRE_V, c = c, i = i, k = o.k, a = o.a, p = o.p, lo = o.lo, hi = o.hi, s = o.s })
	end
	return { cid = c, itemKey = i, refused = true, code = code, num = num, text = CleanText(text), cancel = (q == "c"), own = own }
end

function BA.Validate(t)
	if type(t) ~= "table" or secret(t) then return nil, "type" end
	local v, c, i, k, a, p, lo, hi, s = t.v, t.c, t.i, t.k, t.a, t.p, t.lo, t.hi, t.s
	for _, f in ipairs({ v, c, i, k, a, p, lo, hi, s }) do
		if secret(f) then return nil, "secret" end
	end
	local spec = IsText(s) and NormSpec(s) or nil   -- unknown values are dropped, never rejected
	if v ~= BA.WIRE_V then return nil, "version" end
	if not (c == "g" or ValidTeamId(c)) then return nil, "ctx" end
	if not (IsText(i) and #i <= 10 and i:match("^%d+$")) then return nil, "item" end
	if k == "n" then return ValidateRefusal(t, c, i) end
	if p ~= nil and type(p) ~= "boolean" then return nil, "pct" end
	if k == "x" then
		return { cid = c, itemKey = i, clear = true }
	elseif k == "d" then
		if not (IsNum(a) and a >= 0 and a <= BA.MAX_VALUE) then return nil, "amount" end
		return { cid = c, itemKey = i, clear = false, kind = "dkp", amount = a, pct = (p == true) or nil, spec = spec }
	elseif k == "r" then
		if not (IsNum(a) and IsNum(lo) and IsNum(hi)) then return nil, "roll" end
		if not (IsInt(a) and IsInt(lo) and IsInt(hi)) then return nil, "roll" end
		if lo < 0 or hi > BA.MAX_VALUE or lo > hi or a < lo or a > hi then return nil, "roll" end
		return { cid = c, itemKey = i, clear = false, kind = "roll", amount = a, lo = lo, hi = hi, spec = spec }
	end
	return nil, "kind"
end

function BA.FormatAmount(a, pct)
	local s
	if type(a) ~= "number" then
		s = tostring(a)
	elseif a == math.floor(a) then
		s = ("%d"):format(a)
	else
		local round = _G.CommDKP_round
		local dec = core.DB and core.DB.modes and core.DB.modes.rounding
		if round and dec then s = tostring(round(a, dec)) else s = tostring(a) end
	end
	if pct then s = s .. "%" end
	return s
end

function BA.Text(val)
	if type(val) ~= "table" then return "", "", "" end
	local spec = NormSpec(val.spec)
	local suffix = spec and (L.BIDACK_SPEC or "(%s)"):format(L["MSOS_" .. spec] or spec) or ""
	if val.kind == "roll" then
		return L.BIDACK_ROLL or "Roll accepted:",
			(L.BIDACK_ROLLVAL or "%d (%d-%d)"):format(val.amount or 0, val.lo or 0, val.hi or 0), suffix
	end
	return L.BIDACK_BID or "Bid accepted:",
		(L.BIDACK_DKP or "%s DKP"):format(BA.FormatAmount(val.amount, val.pct)), suffix
end

------------------------------------------------------------------ bidder side

function BA:Get()
	local a, c = self.auction, self.current
	if a and c and c.cid == a.cid and c.itemKey == a.itemKey then return c end
	return nil
end

------------------------------------------------------------------ bidder state (AD-97)

local function IsPending(op) return op ~= nil and (op.phase == "send" or op.phase == "withdraw") end

local function CurrentOp(self)
	local op = self.op
	if op and op.auction == self.auction then return op end
	return nil
end

local function NewOp(self, phase, fields)
	fields = fields or {}
	fields.phase, fields.auction = phase, self.auction
	self.op = fields
	return fields
end

function BA:View()
	local op = CurrentOp(self)
	if op then return op end
	local c = self:Get()
	if not c then return nil end
	local v = self.accepted
	if not (v and v.ack == c and v.auction == self.auction) then
		v = { phase = "accepted", auction = self.auction, ack = c }
		self.accepted = v
	end
	return v
end

-- Does the standing accepted bid equal what was asked?
local function Stands(cur, op)
	if not cur then return false end
	local val = op.val or {}
	if op.req == "roll" then return cur.kind == "roll" end
	if op.req ~= "bid" or cur.kind ~= "dkp" or cur.spec ~= val.spec then return false end
	return val.static == true or cur.amount == tonumber(val.amount)
end

local function OnTimeout(self, mine)
	if self.op ~= mine then return end
	if Stands(self:Get(), mine) then
		self.op = nil
	else
		NewOp(self, "unconfirmed", { req = mine.req, val = mine.val })
	end
	self:Notify()
end

-- what: "bid" { amount, static, spec } | "roll" { lo, hi, spec } | "cancel". Call BEFORE the send.
function BA:Begin(what, val)
	local mine = NewOp(self, what == "cancel" and "withdraw" or "send", { req = what, val = val })
	if C_Timer and C_Timer.After then
		C_Timer.After(BA.TIMEOUT, function() OnTimeout(self, mine) end)
	end
	self:Notify()
end

function BA:RejectLocal(text)
	NewOp(self, "rejected", { code = "other", text = CleanText(text), own = self:Get() })
	self:Notify()
end

function BA:Locked(label)
	NewOp(self, "locked", { label = label })
	self:Notify()
end

-- The send was refused locally: applies only while its own request is still pending.
function BA:Unsent(text)
	local op = CurrentOp(self)
	if not IsPending(op) then return end
	NewOp(self, "unsent", { req = op.req, val = op.val, text = CleanText(text) })
	self:Notify()
end

-- Bid box edited: clears a result, never a pending state.
function BA:Dismiss()
	local op = self.op
	if not op or IsPending(op) then return end
	self.op = nil
	self:Notify()
end

function BA:Pass()
	local op = CurrentOp(self)
	if IsPending(op) then return end
	if self:Get() then
		if not self.op then return end
		self.op = nil
	else
		NewOp(self, "passed")
	end
	self:Notify()
end

-- One validated reply for the auction shown: update current and the pending / shown feedback.
local function OnReply(self, v)
	local src
	if v.refused then src = v.own elseif not v.clear then src = v end
	local ack = src and { cid = src.cid, itemKey = src.itemKey, kind = src.kind, amount = src.amount, pct = src.pct,
		lo = src.lo, hi = src.hi, spec = src.spec } or nil
	self.current = ack

	local op = CurrentOp(self)
	local answersCancel = (v.clear or (v.refused and v.cancel)) and true or false
	-- while pending, a reply of the other kind only updates current
	if IsPending(op) and answersCancel ~= (op.req == "cancel") then return end

	if v.refused then
		NewOp(self, "rejected", { req = op and op.req, val = op and op.val, code = v.code, num = v.num, text = v.text, own = ack })
	elseif v.clear and op and op.req == "cancel" and (op.phase == "withdraw" or op.phase == "unconfirmed") then
		NewOp(self, "withdrawn", { req = "cancel" })
	else
		self.op = nil
	end
end

------------------------------------------------------------------ texts and looks (AD-97 §4.1, §4.2)

local function Str(key, fallback)
	local s = L[key]
	if type(s) == "string" then return s end
	return fallback
end

local TEX_CHECK = "Interface\\Buttons\\UI-CheckBox-Check"
local TEX_CROSS = "Interface\\RaidFrame\\ReadyCheck-NotReady"
local TEX_WAIT = "Interface\\RaidFrame\\ReadyCheck-Waiting"
local TEX_WARN = "Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew"

local function RGB(r, g, b) return { r / 255, g / 255, b / 255, 1 } end
local GOLD, RED, ORANGE = RGB(0xFF, 0xD1, 0x00), RGB(0xE8, 0x57, 0x4A), RGB(0xF0, 0xA2, 0x3B)
local TAN, CREAM = RGB(0xB9, 0xA7, 0x89), RGB(0xF2, 0xE6, 0xCF)

local REASON = {   -- code -> strip key, English, row key, English
	min   = { "BIDFB_R_MIN", "below the minimum of %s DKP.", "BIDFB_S_MIN", "Below min %s" },
	max   = { "BIDFB_R_MAX", "above the maximum of %s DKP.", "BIDFB_S_MAX", "Over max %s" },
	have  = { "BIDFB_R_HAVE", "you only have %s DKP.", "BIDFB_S_HAVE", "Only %s DKP" },
	neg   = { "BIDFB_R_NEG", "your DKP is negative.", "BIDFB_S_NEG", "DKP negative" },
	noval = { "BIDFB_R_NOVAL", "no value was given.", "BIDFB_S_NOVAL", "No value given" },
	inv   = { "BIDFB_R_INV", "invalid bid.", "BIDFB_S_INV", "Invalid bid" },
	other = { "BIDFB_R_OTHER", "refused. See chat.", "BIDFB_S_OTHER", "Refused" },
}

local function WarnGlyph()
	local W = CommDKP.Widgets
	return (W and W.WARN_GLYPH) or TEX_WARN
end

-- Display only: the strip already says the bid was rejected, so one leading "Bid Denied!" is dropped. nil when nothing is left.
local function WithoutDenied(text)
	if not text then return nil end
	local prefix = Str("BIDDENIEDFILTER", "Bid Denied!")
	if prefix ~= "" and text:sub(1, #prefix) == prefix then text = text:sub(#prefix + 1):gsub("^ +", "") end
	if text == "" then return nil end
	return text
end

-- The only place that builds the feedback texts. glyph: "dots", a stock texture path, or nil.
function BA.Describe(view)
	if type(view) ~= "table" then return nil end
	local phase, val = view.phase, view.val or {}
	local d = { phase = phase, retry = false }

	if phase == "accepted" then
		local ack = view.ack or {}
		local lead, value, suffix = BA.Text(ack)
		d.glyph, d.color = TEX_CHECK, BA.GREEN
		d.line1 = lead .. " " .. value .. (suffix ~= "" and (" " .. suffix) or "")
		if ack.kind == "roll" then
			d.short = Str("BIDACK_ROLL_SHORT", "Roll:") .. " " .. ("%d"):format(ack.amount or 0)
		else
			d.short = Str("BIDACK_BID_SHORT", "Bid:") .. " " .. Str("BIDACK_DKP", "%s DKP"):format(BA.FormatAmount(ack.amount, ack.pct))
		end
	elseif phase == "send" then
		d.glyph, d.color = "dots", GOLD
		if view.req == "roll" then
			d.line1 = Str("BIDFB_SENDING_ROLL", "Sending roll (%d-%d)..."):format(tonumber(val.lo) or 0, tonumber(val.hi) or 0)
		else
			d.line1 = Str("BIDFB_SENDING_BID", "Sending bid: %s DKP..."):format(BA.FormatAmount(val.amount))
		end
		d.short = Str("BIDFB_S_SENDING", "Sending...")
	elseif phase == "withdraw" then
		d.glyph, d.color = "dots", GOLD
		d.line1 = Str("BIDFB_WITHDRAWING", "Withdrawing your bid...")
		d.short = Str("BIDFB_S_WITHDRAWING", "Withdrawing...")
	elseif phase == "withdrawn" then
		d.glyph, d.color = TEX_CHECK, BA.GREEN
		d.line1 = Str("BIDFB_WITHDRAWN", "Bid withdrawn.")
		d.short = Str("BIDFB_S_WITHDRAWN", "Withdrawn")
	elseif phase == "rejected" then
		local r = REASON[view.code] or REASON.other
		local amount = view.num and BA.FormatAmount(view.num) or ""
		local reason = r == REASON.other and WithoutDenied(view.text) or Str(r[1], r[2]):format(amount)
		d.glyph, d.color, d.retry = TEX_CROSS, RED, true
		d.line1 = Str("BIDFB_REJECTED", "Bid rejected: %s"):format(reason)
		d.short = Str(r[3], r[4]):format(amount)
		local own = view.own
		if own and own.kind == "roll" then
			d.line2 = Str("BIDFB_EARLIER_ROLL", "Your earlier roll of %d still counts."):format(own.amount)
		elseif own then
			d.line2 = Str("BIDFB_EARLIER", "Your earlier %s DKP bid still counts."):format(BA.FormatAmount(own.amount, own.pct))
		end
	elseif phase == "locked" then
		d.glyph, d.color, d.retry = WarnGlyph(), ORANGE, true
		d.line1 = Str("BIDFB_LOCKED", "Not sent: locked during an encounter.")
		d.line2 = Str("BIDFB_LOCKED_D", "Click %s again after the fight."):format(view.label or "")
		d.short = Str("BIDFB_S_NOTSENT", "Not sent")
	elseif phase == "unsent" then
		d.glyph, d.color, d.retry = WarnGlyph(), ORANGE, true
		d.line1 = view.text or Str("GUEST_NOT_SENT", "Not sent: Master Looter unreachable.")
		d.short = Str("BIDFB_S_NOTSENT", "Not sent")
	elseif phase == "unconfirmed" then
		d.glyph, d.color, d.line1Color, d.retry = TEX_WAIT, TAN, CREAM, true
		d.line1 = Str("BIDFB_UNCONF", "Not confirmed: no answer from the Loot Master.")
		if view.req == "cancel" then
			d.line2 = Str("BIDFB_UNCONF_CANCEL", "Your bid may still count.")
		else
			d.line2 = Str("BIDFB_UNCONF_D", "It may not have counted. Check chat or try again.")
		end
		d.short = Str("BIDFB_S_UNCONF", "Not confirmed")
	elseif phase == "passed" then
		local P = core.Palette
		d.color = (P and P.textMuted) or { 0.6, 0.6, 0.6, 1 }
		d.line1 = Str("BIDFB_S_PASSED", "Passed")
		d.short = d.line1
	else
		return nil
	end
	return d
end

function BA:Notify()
	local eh = geterrorhandler and geterrorhandler() or print
	if type(CommDKP.BidInterface_SetAck) == "function" then
		local ok, err = pcall(CommDKP.BidInterface_SetAck, CommDKP)
		if not ok then eh(err) end
	end
	local LD = CommDKP.LootDrop
	local tracker = LD and LD.Tracker
	if tracker and type(tracker.SyncAck) == "function" then
		local ok, err = pcall(tracker.SyncAck)
		if not ok then eh(err) end
	end
end

function BA:BeginAuction(cid, link, by)
	local key = BA.ItemKeyOf(link)
	self.auction = key and { cid = cid, itemKey = key, by = by } or nil
	self.current, self.op = nil, nil
	self.seq = (self.seq or 0) + 1
	self:Notify()
end

function BA:EndAuctionFrom(cid, by, why)
	local a = self.auction
	if not (a and cid == a.cid and CommDKP:SamePlayer(by, a.by)) then return end
	self.auction, self.current, self.op = nil, nil, nil
	self:Notify()
end

function BA:EndAuctionFor(itemKey, why)
	local a = self.auction
	if not a then return end
	if itemKey ~= nil and itemKey ~= a.itemKey then return end
	self.auction, self.current, self.op = nil, nil, nil
	self:Notify()
end

function BA:Clear(why)
	self.current = nil
	self:Notify()
end

function BA:Apply(t, from, source)
	local v, why = BA.Validate(t)
	if not v then
		Trace("RECV BIDACK from=%s DROPPED (%s)", tostring(from), "invalid:" .. tostring(why))
		return false
	end
	local a = self.auction
	local reason
	if not a then reason = "no_auction"
	elseif v.cid ~= a.cid then reason = "ctx"
	elseif v.itemKey ~= a.itemKey then reason = "item"
	elseif not CommDKP:SamePlayer(from, a.by) then reason = "sender" end
	if reason then
		Trace("RECV BIDACK from=%s DROPPED (%s)", tostring(from), reason)
		return false
	end
	OnReply(self, v)
	self:Notify()
	Trace("RECV BIDACK from=%s applied k=%s", tostring(from), v.refused and "n" or v.clear and "x" or (v.kind == "roll" and "r" or "d"))
	return true
end

function BA:OnLegacy(obj, sender, dist)
	local reason
	local isTeam = ExecIsTeam()
	if dist ~= "WHISPER" then reason = "dist"
	elseif type(obj) ~= "table" or type(obj.Data) ~= "table" then reason = "invalid:type"
	elseif isTeam or obj.Data.c ~= "g" then reason = "transport" end
	if reason then
		Trace("RECV BIDACK from=%s DROPPED (%s)", tostring(sender), reason)
		return false
	end
	return self:Apply(obj.Data, sender, "guild")
end

function CommDKP:ApplyRemoteBidAck(x, from, dist)
	local isTeam, ctx = ExecIsTeam()
	local reason
	if dist ~= "WHISPER" then reason = "dist"
	elseif type(x) ~= "table" then reason = "invalid:type"
	elseif not (isTeam and type(ctx) == "table" and ctx.teamId == x.c) then reason = "ctx" end
	if reason then
		Trace("RECV BIDACK from=%s DROPPED (%s)", tostring(from), reason)
		return false
	end
	return BA:Apply(x, from, "team")
end

------------------------------------------------------------------ auctioneer side

function BA:StartOwn(ctx, link)
	local cid = BA.CidOf(ctx)
	self.own = { cid = cid, itemKey = BA.ItemKeyOf(link), open = true, outstanding = {} }
	self:BeginAuction(cid, link, CommDKP:GetPlayerName())
end

function BA:IsOpen()
	local o = self.own
	return o ~= nil and o.open == true and o.itemKey ~= nil
end

function BA:Sync(name, before, after)
	if not self:IsOpen() or BA.SameAck(before, after) then return end
	self:Send(name, after)
end

-- The one transport for a reply. Marks the request being handled as answered when it belongs to that player.
local function Deliver(self, name, x)
	local own, ask = self.own, self.ask
	if ask and (ask.name == nil or CommDKP:SamePlayer(ask.name, name)) then ask.name, ask.sent = name, true end
	local via
	if CommDKP:IsSelf(name) then
		via = "local"
		self:Apply(x, CommDKP:GetPlayerName(), "local")
	elseif own.cid ~= "g" then
		via = "team"
		local p = PRM()
		local raid = p and p.Raid
		if raid and raid.SendBidAck then raid:SendBidAck(own.cid, name, x) end
	else
		via = "guild"
		local function go() CommDKP.Sync:SendData(BA.PREFIX, x, name) end
		local p = PRM()
		if p and p.routing and p.RunGM then p:RunGM(go) else go() end
	end
	Trace("SEND BIDACK to=%s k=%s via=%s", name, x.k, via)
end

function BA:Send(name, val)
	local own = self.own
	if not own or type(name) ~= "string" or name == "" then return false end
	local x = BA.Encode(val, own.cid, own.itemKey)
	local key = name:lower()
	if val == nil then own.outstanding[key] = nil else own.outstanding[key] = name end
	Deliver(self, name, x)
	return true
end

function BA:WithdrawOutstanding()
	if not self:IsOpen() then return end
	local list = {}
	for _, n in pairs(self.own.outstanding) do list[#list + 1] = n end
	for _, n in ipairs(list) do self:Send(n, nil) end
end

function BA:OnOwnEnd(why)
	if not self.own then return end
	local cid = self.own.cid
	self.own = nil
	self:EndAuctionFrom(cid, CommDKP:GetPlayerName(), why)
end

------------------------------------------------------------------ one request being handled (AD-97 §3.1)

local function WithStack(e) return (debugstack and (tostring(e) .. "\n" .. debugstack(2))) or e end

-- Runs fn (the handler of one addon bid or one roll) and answers the player when fn changed nothing for them.
-- kind: "bid" (name known) or "roll" (name = nil until NoteWhisper / NoteRefused / Deliver learns it).
function BA:Answering(kind, name, data, fn)
	if not self:IsOpen() then return fn() end
	local prev, ask = self.ask, { kind = kind, name = name, data = data }
	self.ask = ask
	local ok, err = xpcall(fn, WithStack)
	self.ask = prev
	if not ok then error(err, 0) end                        -- same failure behaviour as without the wrapper
	if self:IsOpen() and ask.name and not ask.sent then self:AnswerUnchanged(ask) end
end

-- The request being handled, when it is name's (learns the name if still unknown).
local function AskFor(self, name)
	local ask = self.ask
	if not (ask and IsText(name)) then return nil end
	if ask.name == nil then ask.name = name elseif not CommDKP:SamePlayer(ask.name, name) then return nil end
	return ask
end

-- CommDKP:SendChat, for every whisper while a request is being handled: the last one wins.
function BA:NoteWhisper(text, target)
	local ask = AskFor(self, target)
	if ask and IsText(text) then ask.text = text end
end

-- CommDKP:ClassifyAndRefuse (ended Guest Pass): refused, with or without a whisper.
function BA:NoteRefused(name)
	local ask = AskFor(self, name)
	if ask then ask.refused = true end
end

local function Matches(after, pb)
	if not (after and after.kind == "dkp") then return false end
	local RR = CommDKP.RollRules
	if not (RR and RR.BidStyle(core.DB.modes) == "static") and after.amount ~= pb.amount then return false end
	local spec
	if core.AuctionMsOs then spec = pb.spec or "MS" end
	return after.spec == spec
end

-- The handler sent no reply: say what stands (AD-97 §3.1 table, in order).
function BA:AnswerUnchanged(ask)
	local name = ask.name
	local after = CommDKP:OwnBidAck(name)
	local code, num = BA.ReasonOf(ask.text)
	local roll = ask.kind == "roll"
	local pb = not roll and CommDKP.SpecTier.ParseBid(ask.data) or nil
	local cancel = pb ~= nil and pb.kind == "cancel"
	if cancel and after == nil then
		self:Send(name, nil)
	elseif pb and not ask.refused and code == "other" and Matches(after, pb) then
		self:Send(name, after)
	elseif roll and not ask.refused and after and ask.text ~= nil and ask.text == L["ONLYONEROLLWARN"] then
		self:Send(name, after)
	elseif roll and not (CommDKP:IsSelf(name) or CommDKP.PlusOne.InGroup(name)) then
		return                                              -- a stranger rolling nearby
	else
		local own = self.own
		Deliver(self, name, BA.EncodeRefusal(own.cid, own.itemKey, code, num, ask.text, cancel, after))
	end
end

------------------------------------------------------------------ roster lifecycle
-- Grouped -> solo transition drops the auction (idempotent, same pattern as LootDrop Tracker.OnRosterUpdate).
if CreateFrame then
	local wasGrouped = IsInGroup and IsInGroup() or false
	local f = CreateFrame("Frame")
	f:RegisterEvent("GROUP_ROSTER_UPDATE")
	f:SetScript("OnEvent", function()
		local grouped = IsInGroup and IsInGroup() or false
		if wasGrouped and not grouped and (BA.auction or BA.current or BA.op) then
			BA.auction, BA.current, BA.op = nil, nil, nil
			BA:Notify()
		end
		wasGrouped = grouped
	end)
	BA.rosterFrame = f
end
