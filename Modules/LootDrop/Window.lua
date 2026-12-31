-- LootDrop/Window.lua: the Loot Drops window (AD-48 §7, UX issue18 §2, CDKP-044 chunk 48F).
-- Display-only: reads LD.session and writes ONLY LD.session (Skip) and core.DB.defaults.lootwinpos (personal position).
-- Kit floater (CommDKP:CreateForeverWindow -> RegisterFloater), focused through CommDKP:FocusWindow (binding #2).
-- The only path to bidding authority is CommDKP:ToggleBidWindow behind core.IsOfficer (INV-48.2).
-- Load order: after Modules/LootDrop/Tracker.lua (Model/Announce/Tracker are resolved at call time through CommDKP.LootDrop).
local _, core = ...
local CommDKP = core.CommDKP
local L = core.L or {}

local LD = CommDKP.LootDrop or {}
CommDKP.LootDrop = LD
local Model = LD.Model
local Win = LD.Window or {}

-- AD-62 §9.1: one shared auto-close ticker (set once while armed, not a new closure per UpdateAutoClose).
local function AutoClose_OnUpdate(self, elapsed)
	self.acc = (self.acc or 0) + (elapsed or 0)
	if self.acc >= 0.1 then self.acc = 0; Win:Tick() end
end
LD.Window = Win

local GW = CommDKP.GuildWatermark                            -- AD-94; nil only where a headless suite loads this file alone

local pcall, type, pairs, ipairs, tonumber, tostring, unpack = pcall, type, pairs, ipairs, tonumber, tostring, unpack
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

------------------------------------------------
-- Geometry (AD-48 §7.3 / §7.4, amendment 2: 450 / 434)
------------------------------------------------
local ROW_H, ROW_PITCH, SEC_H, SEC_PITCH = 44, 46, 20, 22
local SEC_GAP = 4
local TITLE_BAND, SUB_H = 30, 18
local HEADER_H, FOOTER_H, SIDE = TITLE_BAND + SUB_H + 4, 36, 8   -- 52
local MAX_VISIBLE_ROWS = 8
local MAX_BODY_H = MAX_VISIBLE_ROWS * ROW_PITCH + 2 * (SEC_PITCH + SEC_GAP)
local BTN_RIGHT, OPEN_W, SKIP_W, BTN_H, BTN_GAP = 8, 96, 48, 22, 6
local BID_W, BID_H = 62, 24
local TEXT_LEFT = 47
local ACK_MIN_W = 40                                         -- AD-54: narrowest accepted-bid text that is still worth showing

local TEX_CHECK = "Interface\\Buttons\\UI-CheckBox-Check"

local function IsSecret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end
local function Now() return (GetTime and GetTime()) or 0 end
local function Str(key, fallback) local v = L[key]; if type(v) == "string" then return v end return fallback or key end

------------------------------------------------
-- Colours (warm Treasurer's Ledger palette, O-9; fixed accents from the UX sheet)
------------------------------------------------
local AMBER, GREEN, PURPLE, SLATE = { 0.941, 0.635, 0.231, 1 }, { 0.424, 0.796, 0.373, 1 }, { 0.784, 0.635, 0.941, 1 }, { 0.549, 0.592, 0.651, 1 }
local FALLBACK_PAL = {
	bg0 = { 0.08, 0.06, 0.05, 0.96 }, bg1 = { 0.13, 0.10, 0.08, 0.95 }, bg2 = { 0.18, 0.14, 0.11, 1 }, bg3 = { 0.24, 0.18, 0.13, 1 },
	bg4 = { 0.30, 0.22, 0.15, 1 }, trim = { 0.85, 0.68, 0.20, 1 }, trimQuiet = { 0.45, 0.36, 0.20, 1 }, line = { 0.35, 0.28, 0.20, 1 },
	rule = { 0.30, 0.24, 0.18, 1 }, textMuted = { 0.75, 0.68, 0.55, 1 }, textDisabled = { 0.49, 0.44, 0.35, 1 }, gold = { 1, 0.82, 0, 1 },
	text = { 0.95, 0.90, 0.81, 1 },
}
local f                       -- CommDKPLootWindow
-- G2-8: Community Teams surfaces (Guild path unchanged); state colours and item qualities never change.
local TEAM_TOKEN = {
	bg0 = "prmBgWindow", bg1 = "prmBgCard", bg2 = "prmBgBand", bg3 = "prmBgHover", bg4 = "prmBgPressed",
	trim = "prmHi", trimQuiet = "prm", line = "prmActive", rule = "prmActive", gold = "prmHi",
}
local function P(role)
	local tok = TEAM_TOKEN[role]
	local Theme = CommDKP.Theme
	if tok and f ~= nil and f.cdkpIsPRM == true and Theme and Theme.Color then
		local r, g, b, a = Theme:Color(tok)
		if r then return { r, g, b, a or 1 } end
	end
	local pal = core.Palette
	return (pal and pal[role]) or FALLBACK_PAL[role] or { 1, 1, 1, 1 }
end
local function Hex(c) return ("%02x%02x%02x"):format(floor((c[1] or 1) * 255 + 0.5), floor((c[2] or 1) * 255 + 0.5), floor((c[3] or 1) * 255 + 0.5)) end
local function Tint(c, text) return "|cff" .. Hex(c) .. tostring(text) .. "|r" end

local QUALITY = { [0] = { 0.62, 0.62, 0.62 }, [1] = { 1, 1, 1 }, [2] = { 0.12, 1, 0 }, [3] = { 0, 0.44, 0.87 }, [4] = { 0.64, 0.21, 0.93 }, [5] = { 1, 0.5, 0 } }
local function QualityColor(q)
	local c = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	if c and c.r then return { c.r, c.g, c.b, 1 } end
	local f = QUALITY[q] or QUALITY[1]
	return { f[1], f[2], f[3], 1 }
end

------------------------------------------------
-- Busy / role helpers
------------------------------------------------
-- F-2 / A-3: any ACTIVE row (open OR closed grace) or a bid in progress on this client or announced to it.
function LD.Busy()
	local s = LD.session
	return (s ~= nil and Model.HasActive(s)) or core.BidInProgress == true or core.BiddingInProgress == true
end

local function IsOfficer() return core.IsOfficer == true end

-- AD-91 §7.5: the section's context when it is a foreign one (a Guest Team), else nil.
local function ForeignCtx(sec)
	local C, PRM = LD.Ctx, CommDKP.PRM
	if not (C and sec and PRM and PRM.IsForeign) then return nil end
	local ctx = C.Resolve(sec)
	if ctx and ctx.mode == "PRM" and PRM.IsForeign(ctx.teamId) then return ctx end
	return nil
end

-- AD-86 §5.8
local function ReadLC()
	local RR = CommDKP.RollRules
	return RR ~= nil and RR.IsLootCouncil ~= nil and core.DB ~= nil and RR.IsLootCouncil(core.DB.modes) == true
end

-- A foreign section reads its own team's mode (AD-91 §7.5); every other section reads today's.
local function IsLC(sec)
	local ctx = ForeignCtx(sec)
	if not ctx then return ReadLC() end
	local ok, lc = LD.Ctx.In(ctx, ReadLC)
	return ok and lc == true
end

-- The modes and the MS/OS toggle of whichever context this runs in.
local function ReadModes()
	local ST = CommDKP.SpecTier
	return core.DB and core.DB.modes, ST ~= nil and ST.Enabled(core.DB and core.DB.modes)
end

-- AD-91 §7.5 / UX §5.1: like IsLC, the modes that drive a row's +1 chip, spec chip and cost text.
local function SecModes(sec)
	local ctx = ForeignCtx(sec)
	if not ctx then return ReadModes() end
	local ok, modes, msos = LD.Ctx.In(ctx, ReadModes)
	if not ok then return nil, false end
	return modes, msos
end

-- R-48.9 c.5: officer rights are per section (the section's attached context), fail closed on an unusable team.
local function SecOfficer(sec)
	if sec and sec.retired then return false end                -- R-48.10.5: read-only history, never any officer button
	local C = LD.Ctx
	if not (C and sec) then return IsOfficer() end
	local ctx, usable = C.Resolve(sec)
	if not usable or ForeignCtx(sec) then return false end     -- AD-91 §7.5: whatever my own guild rank says
	local PRM = CommDKP.PRM
	if not (PRM and ctx) or PRM:SameContext(ctx, PRM:GetExecContext()) then return IsOfficer() end
	return CommDKP:CanManage("any.officer", nil, ctx) == true
end

------------------------------------------------
-- R-48.10.6: the window renders ONE per-context bucket (Win.viewedCid); everything painted derives from it.
------------------------------------------------
local function ActiveKey() local C = LD.Ctx; return C and C.Key(C.Active()) or (LD.LEGACY_CID or "~") end

function Win:ViewKey()
	local s = LD.session
	local v = Win.viewedCid
	if s and v and Model.CountFor(s, v) > 0 then return v end
	local newest = s and s.sections[#s.sections]
	if newest then return Model.SecKey(newest) end
	return ActiveKey()
end

-- Theme / pill context of the view: the newest section of the viewed bucket, else the active context.
function Win:ViewCtx()
	local C = LD.Ctx
	if not C then local PRM = CommDKP.PRM; return PRM and PRM:GetActiveContext() or nil end
	local s = LD.session
	if s then
		local secs = Model.View(s, Win:ViewKey()).sections
		local sec = secs[#secs]
		if sec then return (C.Resolve(sec)) end
	end
	return C.Active()
end

local function View()
	local s = LD.session
	if not s then return { sections = {} } end
	return Model.View(s, Win:ViewKey())
end

-- AD-94: did the player's own guild announce this loot? A section with no raid claim resolves to the player's own
-- context even when an outsider announced it, so the context alone is not enough. Unread guild roster = no.
local function FromOwnGuild(sec)
	if not (sec and sec.announcer) then return false end
	return CommDKP:IsSelf(sec.announcer) or CommDKP:IsGuildMember(sec.announcer) == true
end

------------------------------------------------
-- Frame build (lazy)
------------------------------------------------
local fills = {}              -- static Fill textures, repainted by Win:ApplyTheme
local secPool, rowPool = {}, {}
local secUsed, rowUsed = 0, 0
local rowW = LD.ROW_W or 434

local function Fill(parent, layer, role)
	local t = parent:CreateTexture(nil, layer or "BACKGROUND")
	t:SetColorTexture(unpack(P(role)))
	t.cdkpRole = role
	fills[#fills + 1] = t
	return t
end

local function ShowTip(owner, title, body)
	if not GameTooltip then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:SetText(title, 1, 0.82, 0)
	if body then GameTooltip:AddLine(body, 0.75, 0.68, 0.55, true) end
	GameTooltip:Show()
end
local function HideTip() if GameTooltip then GameTooltip:Hide() end end

local function ItemName(row)
	if type(row.name) == "string" and row.name ~= "" then return row.name end
	if type(row.link) == "string" and not IsSecret(row.link) then return row.link:match("|h%[(.-)%]|h") or "" end
	return ""
end

-- AD-97 §6: cut to the slot width, on a UTF-8 character boundary.
local function SetCut(fs, text, color, width)
	fs:SetText(Tint(color, text))
	local n = #text
	while (fs:GetStringWidth() or 0) > width and n > 1 do
		n = n - 1
		while n > 1 and (text:byte(n + 1) or 0) >= 128 and text:byte(n + 1) < 192 do n = n - 1 end
		fs:SetText(Tint(color, text:sub(1, n) .. "..."))
	end
end

-- AD-97 §6: the item tooltip, then the lines of the bid state the row shows. Without a usable link the item name is the title.
local function ShowRowTip(rf)
	if not GameTooltip then return end
	local row = rf.data
	local link = row and row.link
	local usable = type(link) == "string" and not IsSecret(link) and link:find("|Hitem:", 1, true) ~= nil
	local BA = CommDKP.BidAck
	local d = rf.view and BA and BA.Describe and BA.Describe(rf.view)
	local won = rf.winnerLines
	if not (usable or d or won) then return end
	GameTooltip:SetOwner(rf, "ANCHOR_RIGHT")
	local S = CommDKP.Widgets.SafeText
	if usable then GameTooltip:SetHyperlink(link) else GameTooltip:SetText(S(ItemName(row)), 1, 0.82, 0) end
	for _, line in ipairs(won or {}) do GameTooltip:AddLine(line, 0.95, 0.90, 0.81) end
	if d then
		local c, m = d.line1Color or d.color, P("textMuted")
		GameTooltip:AddLine(S(d.line1), c[1], c[2], c[3], true)
		if d.line2 then GameTooltip:AddLine(S(d.line2), m[1], m[2], m[3], true) end
		if d.retry then GameTooltip:AddLine(Str("BIDFB_TRYAGAIN", "Click Bid to try again."), m[1], m[2], m[3], true) end
	end
	GameTooltip:Show()
end

local function SetLook(btn, enabled, role)
	btn:SetEnabled(enabled)
	local fs = btn.GetFontString and btn:GetFontString()
	if fs and fs.SetTextColor then fs:SetTextColor(unpack(enabled and P(role) or P("textDisabled"))) end
end

-- Binding #1 / #2: open BidInterface only when hidden, then raise it through the floater registry.
function Win.OnBid(sec)
	local bi = core.BidInterface
	if not (bi and bi:IsShown()) then CommDKP:BidInterface_Toggle() end
	bi = core.BidInterface
	if bi and bi:IsShown() then CommDKP:FocusWindow(bi) end
	if bi and sec then                                              -- AD-94: no guild crest on an outsider's loot
		bi.cdkpOutsiderLoot = not FromOwnGuild(sec)
		if GW then GW:RefreshWindow(bi) end
	end
	-- R-48.9: pre-auction only; a running auction's own cdkpCtx is never overwritten.
	local C = LD.Ctx
	if bi and sec and sec.cid ~= nil and C and core.BiddingInProgress ~= true and core.BidInProgress ~= true then
		local ctx, usable = C.Resolve(sec)
		if ctx and usable then
			bi.cdkpCtx = ctx
			local W = CommDKP.Widgets
			if W and W.RepaintWindowTeam then W.RepaintWindowTeam(bi) end
		end
	end
end

-- BR-44.19: the ONLY call is ToggleBidWindow; it never starts an auction (the officer presses Start in that window).
-- R-48.6: Open Bidding is local-only (also on /dkp loottest rows); it starts nothing and sends nothing.
function Win.OnOpenBidding(row, sec)
	local C = LD.Ctx
	if C then
		local ctx, usable = C.Resolve(sec)
		if not usable or not SecOfficer(sec) or LD.Busy() then return end
		local ok, why = true, nil
		if ctx then ok, why = C.SwitchTo(ctx) end                -- same entry point as the mismatch band's Switch
		if not ok then
			CommDKP:Print(why == "locked" and Str("MODELOCKED", "Finish the running auction/timer before switching modes.")
				or Str("NOPERMISSION", "No permission."))
			return
		end
	elseif not IsOfficer() or LD.Busy() then return end
	local T, s = LD.Tracker, LD.session                      -- R-48.11 D-1: stamp the DE baseline before the Bidding window opens
	if T and T.DEBase and s then pcall(Model.MarkOpened, s, row, T.DEBase(sec, row.itemKey)) end
	if sec and not sec.localTest then                        -- AD-51: label the auction with this row's source (context already switched)
		local n = sec.src or sec.name
		if type(n) == "string" and n ~= "" then CommDKP:SetLootSource(n) end
	end
	CommDKP:ToggleBidWindow(row.link, row.icon or LD.FALLBACK_ICON, ItemName(row))
end

-- BR-44.20: display-only Skip.
function Win.OnSkip(row)
	-- AD-86 Ruling 1: the council's own ended session (ACTIVE row, no longer live, no auction) passes the busy gate.
	local LC = CommDKP.LootCouncil
	local ended = row.state == "ACTIVE" and row.lc and LC and not LC:IsLive(row.itemKey)
		and not core.BidInProgress and not core.BiddingInProgress
	if LD.Busy() and not ended then return end
	local s = LD.session
	local sec, idx = Model.Locate(s, row)
	if not sec or not SecOfficer(sec) then return end
	-- AD-98 §7.2: every unresolved copy of the row, one shipped SKIP op per raw row
	local group
	for _, g in ipairs(Model.Groups(sec)) do
		for _, i in ipairs(g.idx) do
			if i == idx then group = g end
		end
	end
	local skipped = false
	for k, i in ipairs(group.idx) do
		local r = group.rows[k]
		if Model.OnSkip(s, sec.key, i, r.itemKey) then
			skipped = true
			if not sec.localTest and LD.Announce and LD.Announce.SendSkip then pcall(LD.Announce.SendSkip, sec, i, r) end
		end
	end
	if skipped then Win:Refresh() end
end

-- AD-94: row fills are opaque, so they let the crest through while it shows. Otherwise they are unchanged.
local ACTIVE_CREST_ALPHA = 0.55
local function PaintRowFill(rf)
	local active = rf.data ~= nil and rf.data.state == "ACTIVE"
	local c = P(active and "bg3" or "bg1")
	local alpha = c[4] or 1
	if GW and GW:IsShown(f.Body) then alpha = active and ACTIVE_CREST_ALPHA or 0 end
	rf.Fill:SetColorTexture(c[1], c[2], c[3], alpha)
end

local function BuildRow(n)
	local W = CommDKP.Widgets
	local rf = CreateFrame("Frame", "CommDKPLootRow" .. n, f.Child)
	rf:SetSize(rowW, ROW_H)
	rf.Fill = Fill(rf, "BACKGROUND", "bg1")
	rf.Fill:SetAllPoints()
	rf.Edges = CommDKP:CreatePixelBorder(rf, P("rule"))
	rf.Rail = Fill(rf, "ARTWORK", "trim")
	rf.Rail:SetPoint("TOPLEFT"); rf.Rail:SetPoint("BOTTOMLEFT"); rf.Rail:SetWidth(3)
	rf.Icon = rf:CreateTexture(nil, "ARTWORK")
	rf.Icon:SetSize(30, 30); rf.Icon:SetPoint("TOPLEFT", rf, "TOPLEFT", 9, -7)
	rf.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	rf.IconEdges = CommDKP:CreatePixelBorder(rf, P("trimQuiet"), rf.Icon)
	rf.Name = rf:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	rf.Name:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT, -7)
	rf.Name:SetJustifyH("LEFT"); rf.Name:SetWordWrap(false)
	rf.State = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	rf.State:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT, -25)
	rf.State:SetJustifyH("LEFT"); rf.State:SetWordWrap(false)
	-- AD-54 U-49.2: inline accepted-bid indicator after the state text (separator rule + check + text); hidden by default
	rf.AckSep = rf:CreateTexture(nil, "OVERLAY")
	rf.AckSep:SetSize(1, 9); rf.AckSep:Hide()
	rf.AckCheck = rf:CreateTexture(nil, "OVERLAY")
	rf.AckCheck:SetSize(10, 10); rf.AckCheck:SetTexture(TEX_CHECK); rf.AckCheck:SetVertexColor(unpack(GREEN)); rf.AckCheck:Hide()
	rf.AckDots = {}                                          -- AD-97: pending glyph; textures, not a font glyph
	for i = 1, 3 do
		local dot = rf:CreateTexture(nil, "OVERLAY")
		dot:SetSize(2, 2); dot:Hide()
		rf.AckDots[i] = dot
	end
	rf.Ack = rf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	rf.Ack:SetJustifyH("LEFT"); rf.Ack:SetWordWrap(false); rf.Ack:Hide()
	rf.Timer = rf:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	rf.Timer:SetJustifyH("RIGHT")
	rf.ProgressBack = Fill(rf, "ARTWORK", "rule")
	rf.ProgressBack:SetPoint("BOTTOMLEFT", rf, "BOTTOMLEFT", 0, 0); rf.ProgressBack:SetPoint("BOTTOMRIGHT", rf, "BOTTOMRIGHT", 0, 0); rf.ProgressBack:SetHeight(2)
	rf.ProgressRule = Fill(rf, "OVERLAY", "gold")
	rf.ProgressRule:SetPoint("BOTTOMLEFT", rf, "BOTTOMLEFT", 0, 0); rf.ProgressRule:SetHeight(2); rf.ProgressRule:SetWidth(1)
	rf.Check = rf:CreateTexture(nil, "OVERLAY")
	rf.Check:SetSize(12, 12); rf.Check:SetPoint("RIGHT", rf, "RIGHT", -12, 0)
	rf.Check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check"); rf.Check:SetVertexColor(unpack(GREEN))
	rf.Diamond = rf:CreateTexture(nil, "OVERLAY")
	rf.Diamond:SetSize(10, 10); rf.Diamond:SetPoint("RIGHT", rf, "RIGHT", -13, 0)
	rf.Diamond:SetColorTexture(unpack(PURPLE))
	if rf.Diamond.SetRotation then rf.Diamond:SetRotation(math.pi / 4) end
	rf.Dash = rf:CreateTexture(nil, "OVERLAY")
	rf.Dash:SetSize(13, 2); rf.Dash:SetPoint("RIGHT", rf, "RIGHT", -12, 0)
	rf.Dash:SetColorTexture(unpack(SLATE))
	-- hover / click on icon + name (tooltip via SetHyperlink, shift-click inserts the link)
	rf.Hit = CreateFrame("Button", nil, rf)
	rf.Hit:SetPoint("TOPLEFT", rf, "TOPLEFT", 9, -5); rf.Hit:SetSize(260, 36)
	rf.Hit:SetScript("OnEnter", function() ShowRowTip(rf) end)
	rf.Hit:SetScript("OnLeave", HideTip)
	rf.Hit:SetScript("OnClick", function()
		local link = rf.data and rf.data.link
		if type(link) == "string" and not IsSecret(link) and HandleModifiedItemClick then pcall(HandleModifiedItemClick, link) end
	end)
	-- Bid (always enabled on ACTIVE rows, G1-a)
	rf.BidButton = W.CreateButton(rf, Str("BID", "Bid"), function() Win.OnBid(rf.sec) end, { tone = "primary", width = BID_W })
	rf.BidButton:SetHeight(BID_H); rf.BidButton:SetPoint("RIGHT", rf, "RIGHT", -BTN_RIGHT, 0)
	rf.BidButton:HookScript("OnEnter", function(self) ShowTip(self, Str("BID", "Bid"), Str("LOOTWIN_BID_TT")) end)
	rf.BidButton:HookScript("OnLeave", HideTip)
	rf.Timer:SetPoint("RIGHT", rf.BidButton, "LEFT", -8, 0)
	return rf
end

-- Lazily created on the first officer paint (F-1); visibility is re-evaluated on every paint.
local function EnsureOfficerButtons(rf, wantOpen)
	local W = CommDKP.Widgets
	if not rf.SkipButton then
		rf.SkipButton = W.CreateButton(rf, Str("LOOTWIN_SKIP", "Skip"), function() if rf.data then Win.OnSkip(rf.data) end end, { width = SKIP_W })
		rf.SkipButton:SetHeight(BTN_H); rf.SkipButton:SetPoint("RIGHT", rf, "RIGHT", -BTN_RIGHT, 0)
		rf.SkipButton:HookScript("OnEnter", function(self)
			if not self:IsEnabled() then ShowTip(self, Str("LOOTWIN_SKIP", "Skip"), Str("LOOTWIN_BIDDING_BUSY")) end
		end)
		rf.SkipButton:HookScript("OnLeave", HideTip)
	end
	if wantOpen and not rf.OpenBiddingButton then
		rf.OpenBiddingButton = W.CreateButton(rf, Str("LOOTWIN_OPEN_BIDDING", "Open Bidding"),
			function() if rf.data then Win.OnOpenBidding(rf.data, rf.sec) end end, { width = OPEN_W })
		rf.OpenBiddingButton:SetHeight(BTN_H); rf.OpenBiddingButton:SetPoint("RIGHT", rf.SkipButton, "LEFT", -BTN_GAP, 0)
		rf.OpenBiddingButton:HookScript("OnEnter", function(self)
			if self:IsEnabled() then return end
			if rf.lcStart then ShowTip(self, Str("LC_START", "Start"), Str("LC_ONE_AT_A_TIME", "One item at a time"))
			else ShowTip(self, Str("LOOTWIN_OPEN_BIDDING", "Open Bidding"), Str("LOOTWIN_BIDDING_BUSY")) end
		end)
		rf.OpenBiddingButton:HookScript("OnLeave", HideTip)
	end
end

------------------------------------------------
-- AD-86 §5.8 Loot Council row pieces (all created on first use: other modes build none of them)
------------------------------------------------
local LC_COUNCIL_W, LC_COUNCIL_H = 108, 24
local REASON_COLOR = { Bank = { 0.878, 0.690, 0.478, 1 }, DE = { 0.780, 0.482, 1, 1 } }   -- §6.2 #E0B07A / #C77BFF

local function HexColor(hex)
	return { tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, 1 }
end

-- color, label of a stored award reason; nil for anything unknown. §5.1 colours come from LC.RESPONSES.
local function ReasonStyle(lcr)
	local LC = CommDKP.LootCouncil
	if not (LC and LC.LCR_VALUES and LC.LCR_VALUES[lcr]) then return nil end
	local color = REASON_COLOR[lcr]
	for _, def in pairs(LC.RESPONSES) do
		if def.lcr == lcr then color = HexColor(def.color) end
	end
	if not color then return nil end
	local fallback = (lcr == "OS" and "Off Spec") or (lcr == "DE" and "Disenchant") or lcr
	return color, Str("LC_REASON_" .. lcr:upper(), fallback)
end

local function PaintChip(rf, color, label)
	local chip = rf.LCChip
	if not chip then
		chip = CreateFrame("Frame", nil, rf)
		chip:SetSize(40, 13)
		chip.cdkpNoTint = true
		chip.Fill = chip:CreateTexture(nil, "BACKGROUND"); chip.Fill:SetAllPoints()
		chip.Edges = CommDKP:CreatePixelBorder(chip, color)
		chip.Text = chip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		chip.Text:SetPoint("CENTER", chip, "CENTER", 0, 0)
		rf.LCChip = chip
	end
	chip.Fill:SetColorTexture(color[1], color[2], color[3], 0.16)
	CommDKP:SetPixelBorderColor(chip.Edges, color)
	chip.Text:SetTextColor(color[1], color[2], color[3], 1)
	chip.Text:SetText(CommDKP.Widgets.SafeText(label))
	local w = max(28, ceil(chip.Text:GetStringWidth() or 0) + 10)
	chip:SetWidth(w)
	chip:ClearAllPoints(); chip:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT, -24)
	chip:Show()
	return w
end

-- ACTIVE row: "Voting" + Open Council for the council, own response + Change for everyone else. Returns the button.
local function PaintLCActive(rf, row)
	local LC, W = CommDKP.LootCouncil, CommDKP.Widgets
	local button
	if LC:IsCouncil(nil, ForeignCtx(rf.sec) or LC.CtxFor()) then   -- AD-91: never council in a foreign section
		if not rf.CouncilButton then
			rf.CouncilButton = W.CreateButton(rf, Str("LC_OPEN_COUNCIL", "Open Council"),
				function() if LC.ShowVoting then LC:ShowVoting() end end, { tone = "primary", width = LC_COUNCIL_W })
			rf.CouncilButton:SetHeight(LC_COUNCIL_H); rf.CouncilButton:SetPoint("RIGHT", rf, "RIGHT", -BTN_RIGHT, 0)
		end
		button = rf.CouncilButton
		rf.State:SetText("")
		PaintChip(rf, P("gold"), Str("LC_VOTING", "Voting"))
	else
		if not rf.ChangeButton then
			rf.ChangeButton = W.CreateButton(rf, Str("LC_CHANGE", "Change"),
				function() if LC.ShowResponse then LC:ShowResponse() end end, { width = BID_W })
			rf.ChangeButton:SetHeight(BID_H); rf.ChangeButton:SetPoint("RIGHT", rf, "RIGHT", -BTN_RIGHT, 0)
		end
		button = rf.ChangeButton
		local ra = LC.raider
		local mine = ra and type(ra.link) == "string" and not IsSecret(ra.link) and ra.link:match("item:(%d+)") == row.itemKey
		local r = mine and (ra.ack or ra.selected) or nil
		local def = r and LC.RESPONSES[r]
		if def then
			rf.State:SetText("")
			PaintChip(rf, HexColor(def.color), LC.ResponseLabel(r))
		else
			rf.State:SetText(Tint(P("textMuted"), Str("LC_VOTING", "Voting")))
		end
	end
	button:Show()
	return button
end

local function BuildSection(n)
	local sf = CreateFrame("Frame", "CommDKPLootSection" .. n, f.Child)
	sf:SetSize(rowW, SEC_H)
	sf.Fill = Fill(sf, "BACKGROUND", "bg2"); sf.Fill:SetAllPoints()
	sf.Rail = Fill(sf, "ARTWORK", "trimQuiet")
	sf.Rail:SetPoint("TOPLEFT"); sf.Rail:SetPoint("BOTTOMLEFT"); sf.Rail:SetWidth(3)
	sf.Count = sf:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	sf.Count:SetPoint("RIGHT", sf, "RIGHT", -8, 0); sf.Count:SetJustifyH("RIGHT")
	sf.Count:SetTextColor(unpack(P("textMuted")))
	sf.Name = sf:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	sf.Name:SetPoint("LEFT", sf, "LEFT", 10, 0); sf.Name:SetJustifyH("LEFT"); sf.Name:SetWordWrap(false)
	sf.Name:SetTextColor(unpack(P("gold")))
	return sf
end

local function Build()
	if f then return f end
	local W = CommDKP.Widgets
	local frame = CommDKP:CreateForeverWindow("CommDKPLootWindow", LD.WINDOW_W or 450, 200, Str("LOOTWIN_TITLE", "Loot Drops"))
	f = frame
	Win.frame = frame
	local pos = core.DB and core.DB.defaults and core.DB.defaults.lootwinpos
	CommDKP:PlaceSaved(frame, pos, { "TOPRIGHT", UIParent, "TOPRIGHT", -260, -180 })
	frame:SetScript("OnDragStart", function(self) self.isDragging = true; self:StartMoving() end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		self.isDragging = false
		local point, _, relativePoint, x, y = self:GetPoint(1)
		if core.DB and type(core.DB.defaults) == "table" then
			core.DB.defaults.lootwinpos = { point = point, relativePoint = relativePoint, x = x, y = y }   -- personal UI convenience, never synced
		end
		Win:Tick()                                                  -- an auto-close that waited for the drag fires now
	end)
	if W.BindWindowTeam then                                -- G2-8 / G2-9: team tint + context pill (before hooks; CloseButton is the kit X)
		W.BindWindowTeam(frame, function() return Win:ViewCtx() end,
			{ onPaint = function() Win:ApplyTheme() end })
	end

	local sub = CreateFrame("Frame", nil, frame)             -- G2-9: Master Looter bar below the title bar
	sub:SetPoint("TOPLEFT", frame, "TOPLEFT", SIDE, -TITLE_BAND)
	sub:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -SIDE, -TITLE_BAND)
	sub:SetHeight(SUB_H); sub:EnableMouse(false)
	local lvl = frame:GetFrameLevel()
	for _, r in ipairs({ frame.NineSlice, frame.TitleContainer }) do if r and r.GetFrameLevel then lvl = math.max(lvl, r:GetFrameLevel()) end end
	sub:SetFrameLevel(lvl + 2)
	sub.Fill = Fill(sub, "BACKGROUND", "bg2"); sub.Fill:SetAllPoints()
	sub.Rule = Fill(sub, "BORDER", "line"); sub.Rule:SetPoint("BOTTOMLEFT"); sub.Rule:SetPoint("BOTTOMRIGHT"); sub.Rule:SetHeight(1)
	frame.SubHeader = sub
	frame.Subtitle = sub:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.Subtitle:SetPoint("LEFT", sub, "LEFT", 8, 0); frame.Subtitle:SetPoint("RIGHT", sub, "RIGHT", -8, 0)
	frame.Subtitle:SetJustifyH("LEFT"); frame.Subtitle:SetWordWrap(false); frame.Subtitle:SetMaxLines(1)
	frame.Subtitle:SetTextColor(unpack(P("textMuted")))

	frame.Body = W.CreateScrollRegion(frame, { step = ROW_PITCH })
	frame.Body:SetPoint("TOPLEFT", frame, "TOPLEFT", SIDE, -HEADER_H)
	frame.Body:SetSize(LD.ROW_W or 434, 100)
	local rail = frame.Body.ScrollBar
	if rail then                                                    -- rail lives inside the body (rows shrink by 10, UX §2.1)
		rail:ClearAllPoints()
		rail:SetPoint("TOPRIGHT", frame.Body, "TOPRIGHT", 0, 0); rail:SetPoint("BOTTOMRIGHT", frame.Body, "BOTTOMRIGHT", 0, 0)
	end
	local panel = Fill(frame.Body, "BACKGROUND", "bg1")             -- AD-94: the rows' own colour, moved below the crest
	panel:SetAllPoints(); panel:Hide()
	frame.Body.Panel = panel
	if GW then
		CommDKP.GuildWatermark:Attach(frame.Body, {
			win = frame,
			allow = function() local secs = View().sections; return FromOwnGuild(secs[#secs]) end,
			onChange = function(shown)                              -- fills only: this can run inside Win:Refresh
				panel:SetShown(shown)
				for i = 1, rowUsed do PaintRowFill(rowPool[i]) end
			end,
		})
	end
	frame.Child = frame.Body.ScrollChild
	frame.Child:SetWidth(LD.ROW_W or 434)

	local foot = CreateFrame("Frame", nil, frame)
	frame.Footer = foot
	foot:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", SIDE, SIDE); foot:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -SIDE, SIDE); foot:SetHeight(FOOTER_H)
	foot.Fill = Fill(foot, "BACKGROUND", "bg2"); foot.Fill:SetAllPoints()
	foot.Rule = Fill(foot, "BORDER", "line")
	foot.Rule:SetPoint("TOPLEFT"); foot.Rule:SetPoint("TOPRIGHT"); foot.Rule:SetHeight(1)
	foot.Caption = foot:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	foot.Caption:SetPoint("LEFT", foot, "LEFT", 12, 0); foot.Caption:SetJustifyH("LEFT")
	frame.FooterClose = W.CreateButton(foot, Str("CLOSE", "Close"), function() Win:Hide() end, { tone = "normal", width = 74 })
	frame.FooterClose:SetHeight(BTN_H); frame.FooterClose:SetPoint("RIGHT", foot, "RIGHT", -12, 0)
	frame.AutoBar = Fill(foot, "OVERLAY", "trim")
	frame.AutoBar:SetPoint("TOPLEFT", foot, "TOPLEFT", 0, 0); frame.AutoBar:SetHeight(2); frame.AutoBar:SetWidth(1); frame.AutoBar:Hide()

	frame:HookScript("OnShow", function(self) if self.dirty then Win:Refresh() end end)
	frame:HookScript("OnHide", function(self)                       -- single choke point: Close / X / Esc / auto-close (G2-10)
		self.closeAt = nil
		self.isDragging = false
		self:SetScript("OnUpdate", nil)
		-- R-48.10.3: closing only hides; the last boss's loot stays reviewable until the next drop of its context.
	end)

	local LC = CommDKP.LootCouncil                                  -- AD-86: own response / session end repaint
	if LC and LC.OnChange then LC:OnChange(function() if frame:IsShown() then Win:Refresh() end end) end

	local info = CreateFrame("Frame")                               -- GET_ITEM_INFO_RECEIVED: one repaint while any row lacks data
	Win.infoFrame = info
	info:SetScript("OnEvent", function()
		info:UnregisterEvent("GET_ITEM_INFO_RECEIVED"); Win.waitingInfo = false
		local s = LD.session
		if s then
			for _, sec in ipairs(s.sections) do
				for _, row in ipairs(sec.rows) do
					local id = tonumber(row.itemKey)
					if id and row.icon == LD.FALLBACK_ICON and C_Item and C_Item.GetItemIconByID then
						local ok, icon = pcall(C_Item.GetItemIconByID, id)
						if ok and icon then row.icon = icon end
					end
				end
			end
		end
		Win:Refresh()
	end)
	return frame
end

------------------------------------------------
-- Paint
------------------------------------------------
-- AD-84 §9.9: count chip kind for an awarded row; nil outside MS > OS +1 or for rows without p1c.
local function PlusOneKind(row, modes)
	local RR = CommDKP.RollRules
	local c = row.winnerP1
	if (c ~= 0 and c ~= 1) or not (RR and RR.IsPlusOne and RR.IsPlusOne(modes)) then return nil end
	local os = row.winnerSpec == "OS"
	if c == 1 then return os and "OS+1" or "MS+1" end
	if os and not RR.TrackOS(modes) then return "OS" end
	return "Free"
end

------------------------------------------------
-- AD-98 §7.2 / UX §098.8: multi-copy rows. A group of one never reaches these.
------------------------------------------------
-- The raw row a group paints from: the active one, else the first unresolved (Open Bidding passes it), else the first.
local function Representative(g)
	if g.active then return g.active end
	for _, row in ipairs(g.rows) do
		if not LD.RESOLVED[row.state] then return row end
	end
	return g.rows[1]
end

-- Copies of the running auction shown on this active row: the Loot Master's session, else the bidder's BidInfo /
-- BidQty. nil when neither knows.
local function AuctionCopies(row)
	local MD = CommDKP.MultiDrop
	local s = MD and MD.state
	if s and s.started then return s.n end
	local BA = CommDKP.BidAck
	local a, bi = BA and BA.auction, core.BidInterface
	if a and bi and tostring(a.itemKey) == row.itemKey then return bi.cdkpQty end
	return nil
end

-- One winner of a group: full name, class colour, +1 kind or award reason (nil = priced), cost.
local function WinnerParts(row, modes, lcMode)
	local name = CommDKP.Widgets.StripEscapes(row.winner or "?")
	local rc = row.winnerClass and RAID_CLASS_COLORS and RAID_CLASS_COLORS[row.winnerClass]
	local color = rc and { rc.r, rc.g, rc.b } or { 1, 1, 1 }
	local reason
	if lcMode then reason = select(2, ReasonStyle(row.winnerLCR)) end
	return name, color, reason or PlusOneKind(row, modes), tostring(row.cost or 0)
end

local function TextWidth(fs)
	return (fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth()) or fs:GetStringWidth() or 0
end

-- `Winners A 80, B 80` / `1 left - A 10`; names that do not fit collapse into `+N more`.
local function SetWinners(fs, g, modes, lcMode, budget)
	local muted = P("textMuted")
	local parts = {}
	for _, row in ipairs(g.winners) do
		local name, color, kind, cost = WinnerParts(row, modes, lcMode)
		parts[#parts + 1] = Tint(color, name:match("^%S+") or name) .. " " .. Tint(muted, kind or cost)
	end
	if #parts == 0 then                                     -- the other copies were disenchanted or skipped
		for _, row in ipairs(g.rows) do
			if row.state == "DISENCHANTED" then parts = { Tint(PURPLE, Str("LOOTWIN_DE")) } break end
			if row.state == "SKIPPED" then parts = { Tint(SLATE, Str("LOOTWIN_SKIPPED")) } end
		end
	end
	local partly = g.state == "PARTLY"
	local template = partly and Str("MULTI_LD_LEFT", "%d left - %s") or Str("MULTI_LD_WINNERS", "Winners %s")
	local framed = partly and template:format(g.left, "\1") or template:format("\1")
	local pre, post = framed:match("^(.-)\1(.*)$")
	pre = Tint(partly and AMBER or muted, pre or "")
	fs:SetWidth(0)
	for k = #parts, 1, -1 do
		local list = table.concat(parts, Tint(muted, ", "), 1, k)
		if k < #parts then list = list .. " " .. Tint(muted, Str("MULTI_LD_MORE", "+%d more"):format(#parts - k)) end
		fs:SetText(pre .. list .. (post or ""))
		if TextWidth(fs) <= budget then break end
	end
end

-- Tooltip lines: rank, name, spec, price.
local function WinnerLines(g, modes, msos, lcMode)
	if #g.winners == 0 then return nil end
	local lines = {}
	for i, row in ipairs(g.winners) do
		local name, color, kind, cost = WinnerParts(row, modes, lcMode)
		local spec = msos and row.winnerSpec and ("  " .. row.winnerSpec) or ""
		lines[i] = ("%d. "):format(i) .. Tint(color, name) .. spec .. "  " .. (kind or (cost .. " " .. Str("DKP", "DKP")))
	end
	return lines
end

local function StateLine(row, isOfficer, reason, p1kind, st)
	local muted = P("textMuted")
	if st == "WAITING" then return Tint(muted, Str("LOOTWIN_WAITING")), muted end
	if st == "ACTIVE" then
		if row.phase == "closed" then return Tint(AMBER, Str("LOOTWIN_CLOSED")), AMBER end
		return Tint(P("gold"), Str("LOOTWIN_BIDDING")), P("gold")
	end
	if st == "WINNER" then
		local name = CommDKP.Widgets.StripEscapes(row.winner or "?")
		local rc = row.winnerClass and RAID_CLASS_COLORS and RAID_CLASS_COLORS[row.winnerClass]
		local ncol = rc and { rc.r, rc.g, rc.b } or { 1, 1, 1 }
		local head = Tint(muted, Str("LOOTWIN_WINNER") .. " ") .. Tint(ncol, name)
		if reason or p1kind then return head end    -- AD-84 §9.9 / AD-86 Δ84.14: a chip replaces the cost text
		return head .. Tint(muted, " " .. Str("LOOTWIN_COST"):format(tostring(row.cost or 0)))
	end
	if st == "DISENCHANTED" then return Tint(PURPLE, Str("LOOTWIN_DE")), PURPLE end
	if st == "NOBIDS" then
		local t = Tint(AMBER, Str("LOOTWIN_NOBIDS"))
		if not isOfficer then t = t .. " " .. Tint(P("textDisabled"), Str("LOOTWIN_REBID_HINT")) end   -- hint for non-officers only
		return t, AMBER
	end
	if st == "SKIPPED" then return Tint(SLATE, Str("LOOTWIN_SKIPPED")), SLATE end
	return "", muted
end

local function SetShown(w, shown) if w then if shown then w:Show() else w:Hide() end end end

local function PaintRow(rf, row, sec, isOfficer, busy, group)
	rf.data, rf.sec = row, sec
	rf.winnerLines, rf.group, rf.auctionN = nil, group, nil
	rf:SetSize(rowW, ROW_H)
	local st = group and group.state or row.state
	local active = (st == "ACTIVE")
	local open = active and row.phase ~= "closed"
	local qc = QualityColor(row.quality)
	rf.Icon:SetTexture(row.icon or LD.FALLBACK_ICON)
	rf.Icon:SetAlpha(st == "WAITING" and 0.78 or 1)
	CommDKP:SetPixelBorderColor(rf.IconEdges, qc)
	PaintRowFill(rf)
	local UI = CommDKP.MultiDropUI
	if group and not rf.CopyChip and UI and UI.CreateChip then        -- UX §098.1: on the icon's BOTTOMRIGHT
		rf.CopyChip = UI.CreateChip(rf)
		rf.CopyChip:SetPoint("BOTTOMRIGHT", rf.Icon, "BOTTOMRIGHT", 3, -3)
	end
	if rf.CopyChip then rf.CopyChip:SetCount(group and group.total or 1) end
	CommDKP:SetPixelBorderColor(rf.Edges, active and P("trim") or P("rule"))
	SetShown(rf.Rail, active)
	rf.Name:SetText(CommDKP.Widgets.SafeText(ItemName(row)))
	rf.Name:SetTextColor(unpack(qc))
	local lcMode = IsLC(sec)
	local reasonColor, reasonText
	if lcMode and st == "WINNER" and not group then reasonColor, reasonText = ReasonStyle(row.winnerLCR) end
	local lcActive = lcMode and active and row.lc and CommDKP.LootCouncil ~= nil
	local modes, msos = SecModes(sec)
	local p1kind = st == "WINNER" and not group and PlusOneKind(row, modes) or nil
	local listed = group ~= nil and (st == "WINNER" or st == "PARTLY")   -- painted below, once the budget is known
	local text = ""
	if not listed then text = StateLine(row, isOfficer, reasonColor, p1kind, st) end
	if group then
		rf.winnerLines = WinnerLines(group, modes, msos, lcMode)
		if st == "WAITING" then
			text = Tint(P("textMuted"), Str("MULTI_LD_WAITING", "Waiting - %d copies"):format(group.left))
		elseif st == "ACTIVE" then
			rf.auctionN = AuctionCopies(row)
			local n = rf.auctionN or group.left
			if row.phase ~= "closed" and n > 1 then
				text = Tint(P("gold"), Str("MULTI_LD_BIDDING", "Bidding - %d copies"):format(n))
			end
		end
	end
	rf.State:SetText(text)

	local unopened = st == "WAITING" or st == "NOBIDS" or st == "PARTLY"
	local showOpenBtn = isOfficer and unopened
	local showSkipBtn = isOfficer and unopened
	if showSkipBtn then EnsureOfficerButtons(rf, showOpenBtn) end
	if rf.SkipButton then
		SetShown(rf.SkipButton, showSkipBtn)
		if showSkipBtn then SetLook(rf.SkipButton, not busy, "text") end
	end
	if rf.OpenBiddingButton then
		SetShown(rf.OpenBiddingButton, showOpenBtn)
		if showOpenBtn then
			if (rf.lcStart or false) ~= lcMode then
				rf.lcStart = lcMode
				rf.OpenBiddingButton:SetText(lcMode and Str("LC_START", "Start") or Str("LOOTWIN_OPEN_BIDDING", "Open Bidding"))
			end
			SetLook(rf.OpenBiddingButton, not busy, "gold")
		end
	end
	local queued = lcMode and busy and showOpenBtn
	if queued then rf.State:SetText(Tint(P("textDisabled"), Str("LC_QUEUED", "Queued"))) end
	if rf.LCChip then rf.LCChip:Hide() end
	if rf.CouncilButton then rf.CouncilButton:Hide() end
	if rf.ChangeButton then rf.ChangeButton:Hide() end
	local lcButton = lcActive and PaintLCActive(rf, row) or nil
	if rf.timerAnchor ~= lcButton then                        -- the timer sits left of whichever button the row shows
		rf.timerAnchor = lcButton
		rf.Timer:ClearAllPoints(); rf.Timer:SetPoint("RIGHT", lcButton or rf.BidButton, "LEFT", -8, 0)
	end
	SetShown(rf.BidButton, open and not lcActive)
	SetShown(rf.Timer, open)
	SetShown(rf.ProgressBack, open)
	SetShown(rf.ProgressRule, open)
	SetShown(rf.Check, st == "WINNER")
	SetShown(rf.Diamond, st == "DISENCHANTED")
	SetShown(rf.Dash, st == "SKIPPED")
	-- name/state budget: 221 px on button rows (211 with the scrollbar), wider elsewhere (zero overlap)
	local budget
	if showSkipBtn then budget = rowW - TEXT_LEFT - 8 - OPEN_W - BTN_GAP - SKIP_W - BTN_RIGHT
	elseif lcActive then
		budget = rowW - TEXT_LEFT - 8 - (lcButton == rf.CouncilButton and LC_COUNCIL_W or BID_W) - BTN_RIGHT - (open and 52 or 0)
	elseif open then budget = rowW - TEXT_LEFT - 8 - BID_W - 8 - 44 - BTN_RIGHT
	else budget = rowW - TEXT_LEFT - 8 - 30 end
	rf.Name:SetWidth(budget)
	if listed and not queued then SetWinners(rf.State, group, modes, lcMode, budget) end
	rf.State:SetWidth(budget)
	-- AD-54 5.5.3 (S-4) / AD-97 §6: bid state, only on the open ACTIVE row; State is narrowed AFTER the budget call.
	-- row.fb (the last click) takes the slot, else row.ack (the accepted bid).
	local shownAck, rule, glyph, dots = false, false, false, false
	local BA = CommDKP.BidAck
	local bidRow = open and not lcActive
	local fb = bidRow and row.fb or nil
	local ack = bidRow and row.ack or nil
	rf.view = fb or (ack and { phase = "accepted", ack = ack }) or nil          -- hover
	local d = fb and BA and BA.Describe and BA.Describe(fb) or nil
	if d or (not fb and ack and BA and BA.Text) then
		local passed = d ~= nil and d.phase == "passed"
		local lead = passed and 12 or 26                          -- 12 gap (+ 10 glyph + 4)
		local stateW = ceil(rf.State:GetStringWidth() or 0)
		local ackW = budget - stateW - lead
		local fits = true                                    -- UX §098.8: a multi-copy row never cuts the bid state
		if stateW > 0 and ackW >= ACK_MIN_W then
			rf.State:SetWidth(stateW)
			local x = TEXT_LEFT + stateW
			rf.Ack:ClearAllPoints(); rf.Ack:SetPoint("TOPLEFT", rf, "TOPLEFT", x + lead, -25)
			rf.Ack:SetWidth(ackW)
			local tex, color = TEX_CHECK, GREEN
			if d then
				tex, color = d.glyph, d.color
				rf.Ack:SetText(Tint(color, d.short))
				fits = (rf.Ack:GetStringWidth() or 0) <= ackW
				SetCut(rf.Ack, d.short, color, ackW)
			else
				local _, value, suffix = BA.Text(ack)
				local head
				if ack.kind == "roll" then
					head, value = Str("BIDACK_ROLL_SHORT", "Roll:"), ("%d"):format(ack.amount or 0)
				else
					head = Str("BIDACK_BID_SHORT", "Bid:")
				end
				if not msos then suffix = "" end
				local valCol = P("gold")
				if suffix ~= "" and ack.spec == "OS" then valCol = { 0.788, 0.824, 0.875, 1 } end   -- #C9D2DF; MS keeps gold (prmHi in Team)
				local function Line(val)
					return Tint(GREEN, head) .. " " .. Tint(valCol, val) .. ((suffix ~= "" and (" " .. Tint(valCol, suffix))) or "")
				end
				rf.Ack:SetText(Line(value))
				fits = (rf.Ack:GetStringWidth() or 0) <= ackW
				local n = #value
				while (rf.Ack:GetStringWidth() or 0) > ackW and n > 1 do   -- truncate the amount; the suffix is kept
					n = n - 1
					rf.Ack:SetText(Line(value:sub(1, n) .. "..."))
				end
			end
			shownAck, rule = true, not passed
			dots, glyph = tex == "dots", tex ~= nil and tex ~= "dots"
			if group and not fits then shownAck, rule, dots, glyph = false, false, false, false end   -- tooltip only
			if rule then
				rf.AckSep:ClearAllPoints(); rf.AckSep:SetPoint("TOPLEFT", rf, "TOPLEFT", x + 5, -27)
				rf.AckSep:SetColorTexture(unpack(P("line")))
			end
			if glyph then                                             -- the texture is pooled: set all of it on every paint
				rf.AckCheck:ClearAllPoints(); rf.AckCheck:SetPoint("TOPLEFT", rf, "TOPLEFT", x + 12, -26)
				rf.AckCheck:SetTexture(tex)
				rf.AckCheck:SetDesaturated(tex ~= TEX_CHECK)
				rf.AckCheck:SetVertexColor(color[1], color[2], color[3], 1)
			end
			if dots then
				for i, dot in ipairs(rf.AckDots) do
					dot:ClearAllPoints(); dot:SetPoint("TOPLEFT", rf, "TOPLEFT", x + 12 + (i - 1) * 4, -30)
					dot:SetColorTexture(color[1], color[2], color[3], 1)
				end
			end
		end
	end
	SetShown(rf.AckSep, rule); SetShown(rf.AckCheck, glyph); SetShown(rf.Ack, shownAck)
	for _, dot in ipairs(rf.AckDots) do SetShown(dot, dots) end
	-- AD-73 U-69.4: winner's recorded spec chip at the end of the cost text + 7 px (WINNER rows only, toggle ON)
	local W, chip = CommDKP.Widgets, rf.WinnerSpec
	local specOn = st == "WINNER" and not group and not p1kind and not reasonColor
	if specOn and row.winnerSpec and msos and not chip and W.CreateSpecChip then
		chip = W.CreateSpecChip(rf, 22, 13)                       -- pooled with the row, created once on the first awarded paint
		rf.WinnerSpec = chip
	end
	if chip then
		if specOn and row.winnerSpec and msos then
			chip:ClearAllPoints()
			chip:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT + ceil(rf.State:GetStringWidth() or 0) + 7, -24)
			W.PaintSpecChip(chip, row.winnerSpec)
			chip:Show()
		else
			W.PaintSpecChip(chip, nil)
		end
	end
	-- AD-84 §9.9: count chip (MS+1 / OS+1 / OS / Free) at name end + 8; lazy-created (stubs may lack CreateCountChip); never truncated
	local cc = rf.WinnerCount
	if p1kind and not cc and W.CreateCountChip then
		cc = W.CreateCountChip(rf, 13)
		rf.WinnerCount = cc
	end
	if cc then
		if p1kind then
			W.PaintCountChip(cc, p1kind)
			local cw = ceil(cc:GetWidth() or 40)
			rf.State:SetWidth(max(40, budget - cw - 8))       -- the name line yields, the chip keeps its full width
			local sw = min(ceil(rf.State:GetStringWidth() or 0), max(40, budget - cw - 8))
			cc:ClearAllPoints()
			cc:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT + sw + 8, -24)
			cc:Show()
		else
			W.PaintCountChip(cc, nil)
		end
	end
	if reasonColor then
		local cw = PaintChip(rf, reasonColor, reasonText)
		local room = max(40, budget - cw - 8)                  -- the name line yields, the chip keeps its width
		rf.State:SetWidth(room)
		rf.LCChip:ClearAllPoints()
		rf.LCChip:SetPoint("TOPLEFT", rf, "TOPLEFT", TEXT_LEFT + min(ceil(rf.State:GetStringWidth() or 0), room) + 7, -24)
	end
	rf.Hit:SetWidth(min(260, budget + 30))
	if open then Win:UpdateTimer(Win.lastRemaining, rf) end
	rf:Show()
	return queued
end

local function PaintSection(sf, sec)
	sf:SetSize(rowW, SEC_H)
	local name = CommDKP.Widgets.StripEscapes(sec.name or "")
	sf.Name:SetText(name)
	sf.Name:SetWidth(max(40, rowW - 110))
	sf.Name:SetTextColor(unpack(P("gold")))                       -- G2-8: follows the Guild/Team palette on every paint
	local done, total = Model.Counts(sec)
	sf.Count:SetText(Str("LOOTWIN_RESOLVED_N"):format(done, total))
	sf:Show()
end

local function SubtitleText(v)
	local sec = v.sections[#v.sections]
	if not sec then return "" end
	local who = CommDKP:StripRealm(sec.announcer) or sec.announcer or "?"
	return Str("LOOTWIN_ML"):format(CommDKP.Widgets.StripEscapes(who))
end

local function AcquireRow()
	rowUsed = rowUsed + 1
	local rf = rowPool[rowUsed]
	if not rf then rf = BuildRow(rowUsed); rowPool[rowUsed] = rf end
	return rf
end
local function AcquireSection()
	secUsed = secUsed + 1
	local sf = secPool[secUsed]
	if not sf then sf = BuildSection(secUsed); secPool[secUsed] = sf end
	return sf
end

local function NeedsInfo(s)
	for _, sec in ipairs(s.sections) do
		for _, row in ipairs(sec.rows) do
			if row.icon == LD.FALLBACK_ICON and row.itemKey then return true end
		end
	end
	return false
end

------------------------------------------------
-- Footer & auto-close (D-44.2, U-4, §7.6)
------------------------------------------------
local function PaintFooter(v)
	local done, total = Model.Counts(v)
	local foot = f.Footer
	local armed = f.closeAt ~= nil
	if armed then
		local left = max(0, f.closeAt - Now())
		foot.Caption:SetText(Str("LOOTWIN_AUTOCLOSE"):format(max(1, ceil(left))))
		foot.Caption:SetTextColor(unpack(P("gold")))
		f.AutoBar:SetWidth(max(1, ((LD.WINDOW_W or 450) - 2) * min(1, left / LD.AUTO_CLOSE_SECONDS)))
		f.AutoBar:Show()
	elseif f.lcQueued then
		foot.Caption:SetText(Str("LC_ONE_AT_A_TIME", "One item at a time"))
		foot.Caption:SetTextColor(unpack(P("textMuted")))
		f.AutoBar:Hide()
	else
		foot.Caption:SetText(total > 0 and Str("LOOTWIN_FOOTER_N"):format(done, total) or "")
		foot.Caption:SetTextColor(unpack(P("textMuted")))
		f.AutoBar:Hide()
	end
	if f.closeTone ~= (armed and "primary" or "normal") then
		f.closeTone = armed and "primary" or "normal"
		CommDKP.Widgets.StyleButton(f.FooterClose, f.closeTone)
	end
end

-- Arms only when every row of every corpse section is WINNER/DISENCHANTED/SKIPPED (so no Open Bidding / Skip can be on screen).
local function UpdateAutoClose(v)
	if Model.AllResolved(v) then
		if f.closeAt == nil and v.resolvedRev ~= f.armedRev then
			f.closeAt = Now() + LD.AUTO_CLOSE_SECONDS
			f.armedRev = v.resolvedRev
		end
	else
		f.closeAt = nil                                             -- re-bid, new corpse, any unresolved row
	end
	if f.closeAt and f:IsShown() then
		if f:GetScript("OnUpdate") ~= AutoClose_OnUpdate then f:SetScript("OnUpdate", AutoClose_OnUpdate) end
	else
		f:SetScript("OnUpdate", nil)
	end
end

function Win:Tick()
	if not f or not f.closeAt then return end
	local left = f.closeAt - Now()
	if left <= 0 then
		if not Model.AllResolved(View()) then f.closeAt = nil; PaintFooter(View()); return end
		if f.isDragging then left = 0 else Win:Hide(); return end    -- waits for OnDragStop while dragging
	end
	PaintFooter(View())
end

------------------------------------------------
-- Public API
------------------------------------------------
function Win:Refresh()
	local s = LD.session
	if not f or not s then return end
	if not f:IsShown() then f.dirty = true; return end
	f.dirty = false
	local key = Win:ViewKey()
	local v = Model.View(s, key)
	if f.viewKey ~= key then                                        -- R-48.10.6: bucket change
		f.viewKey = key
		f.lastSections = #v.sections
		f.Body:SetVerticalScroll(0)
		if Model.AllResolved(v) then f.armedRev = s.resolvedRev; f.closeAt = nil end   -- switching to a finished bucket never auto-closes
	end
	local C = LD.Ctx                                                -- R-48.9: theme/pill follow the view's context
	local sig = C and C.Key(Win:ViewCtx()) or "~"
	if sig ~= f.ctxSig then
		f.ctxSig = sig
		if CommDKP.Widgets and CommDKP.Widgets.RepaintWindowTeam then CommDKP.Widgets.RepaintWindowTeam(f) end
	end
	if GW then GW:RefreshWindow(f) end                              -- AD-94: the newest announcer may have changed
	local busy = LD.Busy()
	local nSec, contentH = #v.sections, 0
	local groups = {}                                           -- AD-98 §7.2: one painted row per group
	for i, sec in ipairs(v.sections) do
		groups[i] = Model.Groups(sec)
		contentH = contentH + SEC_PITCH + #groups[i] * ROW_PITCH + SEC_GAP
	end
	local bodyH = min(contentH, MAX_BODY_H)
	local scrolls = contentH > MAX_BODY_H
	rowW = (LD.ROW_W or 434) - (scrolls and 10 or 0)
	local prevTop = f.Body:GetVerticalScroll() or 0
	local range = (f.Body.GetVerticalScrollRange and f.Body:GetVerticalScrollRange()) or 0
	local nearBottom = (range - prevTop) <= 20
	local grew = nSec > (f.lastSections or 0)
	f.lastSections = nSec

	secUsed, rowUsed = 0, 0
	local y, activeY = 0, nil
	f.lcQueued = false
	for si, sec in ipairs(v.sections) do
		local sf = AcquireSection()
		local secOfficer = SecOfficer(sec)                          -- re-read on every paint (F-1), per section
		sf:ClearAllPoints(); sf:SetPoint("TOPLEFT", f.Child, "TOPLEFT", 0, -y)
		PaintSection(sf, sec)
		y = y + SEC_PITCH
		for _, g in ipairs(groups[si]) do
			local group = g.total > 1 and g or nil
			local row = group and Representative(g) or g.rows[1]
			local rf = AcquireRow()
			rf:ClearAllPoints(); rf:SetPoint("TOPLEFT", f.Child, "TOPLEFT", 0, -y)
			if PaintRow(rf, row, sec, secOfficer, busy, group) then f.lcQueued = true end
			if row.state == "ACTIVE" and row.phase ~= "closed" then activeY = y end
			y = y + ROW_PITCH
		end
		y = y + SEC_GAP
	end
	for i = secUsed + 1, #secPool do secPool[i]:Hide() end
	for i = rowUsed + 1, #rowPool do rowPool[i]:Hide(); rowPool[i].data, rowPool[i].group = nil, nil end
	f.Child:SetWidth(rowW); f.Child:SetHeight(max(1, y))
	f.Body:SetHeight(max(1, bodyH))
	f:SetHeight(HEADER_H + bodyH + 4 + FOOTER_H + SIDE + 6)
	f.Body:SetWidth(LD.ROW_W or 434)
	f.Subtitle:SetText(SubtitleText(v))
	local first = v.sections[1] and v.sections[1].id
	if first ~= f.firstSecId then f.firstSecId = first; f.Body:SetVerticalScroll(0) end
	if f.Body.UpdateRail then f.Body:UpdateRail() end

	-- auto-scroll: a new corpse only when the user was within 20 px of the bottom; the active row when it is off-screen (§2.6)
	if scrolls then
		if grew and nearBottom then f.Body:SetVerticalScroll(max(0, contentH - bodyH))
		elseif activeY and (activeY < prevTop or activeY + ROW_H > prevTop + bodyH) then f.Body:SetVerticalScroll(max(0, min(activeY, contentH - bodyH))) end
	end

	if NeedsInfo(s) and not Win.waitingInfo and Win.infoFrame then
		Win.waitingInfo = true
		pcall(Win.infoFrame.RegisterEvent, Win.infoFrame, "GET_ITEM_INFO_RECEIVED")
	end
	UpdateAutoClose(v)
	PaintFooter(v)
end

-- Timer text + progress rule for the ACTIVE open row (Tracker calls this every 0.2 s; also from the paint).
function Win:UpdateTimer(remaining, only)
	if not f then return end
	Win.lastRemaining = remaining
	local stale = false
	for i = 1, rowUsed do
		local rf = rowPool[i]
		local d = rf and rf.data
		if d and d.state == "ACTIVE" and d.phase ~= "closed" and (only == nil or only == rf) then
			if type(remaining) == "number" then
				local txt, amber = Model.FormatTimer(remaining)
				rf.Timer:SetText(txt)
				rf.Timer:SetTextColor(unpack(amber and AMBER or P("gold")))
				local mx = 0
				local t = CommDKP.BidTimer
				if t and t.GetMinMaxValues then local ok, _, m = pcall(t.GetMinMaxValues, t); if ok and type(m) == "number" then mx = m end end
				local frac = (mx > 0) and max(0, min(1, 1 - remaining / mx)) or 0
				rf.ProgressRule:SetWidth(max(1, rowW * frac))
			else
				rf.Timer:SetText("")
			end
			if only == nil and rf.group and AuctionCopies(d) ~= rf.auctionN then stale = true end
		end
	end
	if stale then Win:Refresh() end
end

function Win:ApplyTheme()
	if not f then return end
	local Theme = CommDKP.Theme
	local sig = (f.cdkpIsPRM == true and "T" or "G") .. tostring(Theme and Theme.raw or "")
	if f.themeSig == sig then return end                          -- the 1 s poll calls onPaint every second: gate it
	f.themeSig = sig
	for _, t in ipairs(fills) do t:SetColorTexture(unpack(P(t.cdkpRole))) end
	f.dirty = true
	if f:IsShown() then Win:Refresh() end
end

function Win:Hide() if f then f:Hide() end end
function Win:IsShown() return f ~= nil and f:IsShown() == true end

-- §7.2 / F-8: show without stealing focus from the previously focused floater (BidInterface, Bidding window).
function Win:ShowPassive(cid)
	Build()
	local s = LD.session
	local newest = s and s.sections[#s.sections]
	Win.viewedCid = cid or (newest and Model.SecKey(newest)) or ActiveKey()   -- live path: the drop that triggered the show
	local prev = CommDKP.FocusedWindow
	f.dirty = true
	f:Show()
	if prev and prev ~= f and prev.IsShown and prev:IsShown() then CommDKP:FocusWindow(prev) end
end

-- Binding #3: Show() never runs inside the LOOT_OPENED event; hop one frame.
function Win:RequestShow()
	local After = C_Timer and C_Timer.After
	local function go() Win:ShowPassive(); Win:Refresh() end
	if After then After(0, go) else go() end
end

-- R-48.10.7: explicit reopen of the ACTIVE context's bucket (menu row / slash).
function Win:CountActive() local s = LD.session; return s and Model.CountFor(s, ActiveKey()) or 0 end

function Win:OpenActive()
	local s, key = LD.session, ActiveKey()
	if not s or Model.CountFor(s, key) == 0 then return false end
	Build()
	Win.viewedCid = key; f.closeAt = nil; f.armedRev = s.resolvedRev; f.dirty = true   -- reviewing a resolved bucket never re-arms the countdown
	f:Show(); Win:Refresh(); CommDKP:FocusWindow(f)
	return true
end

function Win:ToggleActive()
	local s, key = LD.session, ActiveKey()
	if not s or Model.CountFor(s, key) == 0 then return "empty" end
	if Win:IsShown() and Win:ViewKey() == key then Win:Hide(); return "closed" end
	Win:OpenActive(); return "opened"
end

function Win:SlashToggle()
	local r = Win:ToggleActive()
	if r == "empty" then CommDKP:Print(Str("LOOTDROPS_EMPTY", "No loot drops recorded yet.")) end
	return r
end
