local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;
local W = CommDKP.Widgets

local lootTable = {};

  --[[["132744"] = "|cffa335ee|Hitem:12895::::::::60:::::|h[Breastplate of the Chromatic Flight]|h|r",
  ["132585"] = "|cffa335ee|Hitem:16862::::::::60:::::|h[Sabatons of Might]|h|r",
  ["133066"] = "|cffff8000|Hitem:17182::::::::60:::::|h[Sulfuras, Hand of Ragnaros]|h|r",
  ["133173"] = "|cffa335ee|Hitem:16963::::::::60:::::|h[Helm of Wrath]|h|r",
  ["135065"] = "|cffa335ee|Hitem:16961::::::::60:::::|h[Pauldrons of Wrath]|h|r",--]]

local width, height, numrows = 352, 18, 9   -- §12.4.2 Bids card: 9 x 18 px faux rows + the 20 px column strip
-- AD-22.8.3 (CDKP-015d, BR-084.3/084.4): Bids-table secondary text (rank, row number) = palette textMuted at
-- full alpha, read at call time so it follows core.Palette. File-local: no Widgets.lua / Core.lua change.
local MUTED_FALLBACK = { 0.725, 0.655, 0.537, 1 } -- #B9A789 = Core.lua TEXT_MUTED
local function MutedRGBA()
  local tm = (core.Palette and core.Palette.textMuted) or MUTED_FALLBACK
  return tm[1], tm[2], tm[3], 1 -- alpha forced to 1 (BR-084.4: never translucent)
end
local function ToByte(v)
  v = math.floor((tonumber(v) or 0) * 255 + 0.5)
  if v < 0 then return 0 elseif v > 255 then return 255 end
  return v
end
local function MutedHex() -- Forever/Legacy textMuted -> "|cffb9a789"
  local r, g, b = MutedRGBA()
  return string.format("|cff%02x%02x%02x", ToByte(r), ToByte(g), ToByte(b))
end

-- UX §12.4.2: one height helper. Full 556 in every mode (the Max Bid line lives in the Your Bid summary row, so no
-- per-mode delta); collapsed (no Bids card) 328. Replaces 556/528 and 283/255; layout constants only.
-- AD-42 §6.5 (36F): both add the team line and footer offer while shown.
-- AD-54 S-3: the accepted-bid strip grows the CONTENT (window and Your Bid card, top edge fixed), not a W.GrowWindow
-- slot (GrowWindow keeps Content's height constant), so the growth is a window-local term in BIDINT_HEIGHT.
-- AD-73 §10.1.2: the MS/OS selector row grows the content the same way (window-local term, +28).
local ACK_GROW, YOURBID_H = 28, 124   -- ACK_GROW is unused, but test_cdkp049 slices the source from this line
local SPEC_GROW = 28
local YOURBID_P1 = 118   -- AD-84 §9.4 (Δ-81.4): the `#P` Your Bid card (the selector is part of this layout)
local function BIDINT_HEIGHT(collapsed)
  local f = core.BidInterface
  local card = (f and f.cdkpPlus1) and YOURBID_P1 or (YOURBID_H + ((f and f.cdkpSpecGrow) or 0))
  local grown = W.GrownHeight(f) + ((f and f.cdkpAckGrow) or 0)
  return (collapsed and 328 or 556) - YOURBID_H + card + grown
end

local function CardBase(f) return f.cdkpPlus1 and YOURBID_P1 or (YOURBID_H + (f.cdkpSpecGrow or 0)) end

local function SetAckGrow(f, px)
  local old = f.cdkpAckGrow or 0
  if old == px then return end
  f.cdkpAckGrow = px
  f.YourBidCard:SetHeight(CardBase(f) + px)
  local left, top = f:GetLeft(), f:GetTop()
  if left and top then f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top) end   -- same re-anchor as W.GrowWindow
  f:SetHeight(f:GetHeight() + px - old)
end

-- AD-73 §10.1.2: the selector row pushes the action row (-64) and the ack strip (-92) down by `px`. These are the
-- only places that anchor them after creation.
local function SetSpecGrow(f, px)
  local old = f.cdkpSpecGrow or 0
  if old == px then return end
  if f.cdkpPlus1 then return end   -- AD-84 §9.4: the `#P` card is fixed (118); the selector sits at -34
  f.cdkpSpecGrow = px
  f.YourBidCard:SetHeight(YOURBID_H + px + (f.cdkpAckGrow or 0))
  local body = f.YourBidCard.Body
  if f.SubmitBid then f.SubmitBid:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, -64 - px) end
  local strip = f.BidAckStrip
  if strip then
    strip:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, -92 - px)
    strip:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, -92 - px)
  end
  local left, top = f:GetLeft(), f:GetTop()
  if left and top then f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top) end
  f:SetHeight(f:GetHeight() + px - old)
end

local RefreshSpecRow   -- forward: defined after AuctionIsRoll (AD-73 §10.1)

-- AD-91 §7.5: the context of a live Guest Team auction, else nil.
local function ForeignCtx(ctx)
  local PRM = CommDKP.PRM
  if PRM and PRM.IsForeign and ctx and ctx.mode == "PRM" and PRM.IsForeign(ctx.teamId) then return ctx end
end

-- AD-91 §7.5: code reached from the live window reads modes and roster from the auction's Guest Team, not from
-- the viewed one. Members (no foreign auction) keep the direct call.
function CommDKP:InAuctionCtx(fn, ...)
  local ctx = ForeignCtx(core.BidInterface and core.BidInterface.cdkpCtx)
  if ctx then return CommDKP.PRM:WithContext(ctx, fn, ...) end
  return fn(...)
end

local function InAuction(fn)
  return function(...) return CommDKP:InAuctionCtx(fn, ...) end
end
local OS_BRIGHT = { 0.788, 0.824, 0.875, 1 }   -- #C9D2DF (UX §1: selected OS text)

local function RGBA(c, fb)
  c = c or fb
  return { c.r or c[1] or fb[1], c.g or c[2] or fb[2], c.b or c[3] or fb[3], 1 }
end
local function Mix(a, b, t)
  return a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1
end

-- AD-97 §5.3: the strip moves between its accepted (shipped) look and the feedback looks.
local TEX_CHECK = "Interface\\Buttons\\UI-CheckBox-Check"

local function PaintStripLayout(strip, accepted, height)
  strip:SetHeight(height)
  strip.Lead:ClearAllPoints()
  strip.Lead:SetPoint("LEFT", strip.Check, "RIGHT", 6, 0)
  if accepted then
    strip.Amount:Show()
  else
    strip.Lead:SetPoint("RIGHT", strip, "TOPRIGHT", -8, -11)   -- same centre line as the glyph
    strip.Amount:Hide()
    if strip.Suffix then strip.Suffix:SetText(""); strip.Suffix:Hide() end
  end
end

local function PaintStripGlyph(strip, glyph, color)
  local dots = glyph == "dots"
  for _, dot in ipairs(strip.Dots) do
    if dots then dot:SetColorTexture(color[1], color[2], color[3], 1); dot:Show() else dot:Hide() end
  end
  if dots or not glyph then strip.Check:Hide(); return end
  strip.Check:SetTexture(glyph)
  strip.Check:SetDesaturated(glyph ~= TEX_CHECK)
  strip.Check:SetVertexColor(color[1], color[2], color[3], 1)
  strip.Check:Show()
end

-- AD-54 U-49.1 / AD-97: paints only from BidAck:View() (re-validated on every show, D-54.9).
local function PaintBidAck(f)
  local strip = f and f.BidAckStrip
  if not strip then return end
  local BA = CommDKP.BidAck
  local view = BA and BA:View() or nil
  local phase = view and view.phase
  local pending = phase == "send" or phase == "withdraw"
  if f.SubmitBid then f.SubmitBid:SetEnabled(not pending) end
  if f.CancelBid then f.CancelBid:SetEnabled(not pending) end
  if not view or phase == "passed" then
    strip:Hide(); SetAckGrow(f, 0)
    if RefreshSpecRow then RefreshSpecRow(f) end
    return
  end
  local d = BA.Describe(view)
  local accepted = phase == "accepted"
  local prm = W.InPRMWindow(f)
  local accent = prm and { CommDKP.Theme:Color("prmHi") } or RGBA(core.Palette and core.Palette.gold, { 1, 0.82, 0 })
  local card = prm and { CommDKP.Theme:Color("prmBgCard") } or RGBA(core.Palette and core.Palette.bg1, { 0.13, 0.10, 0.08 })
  local color = d.color
  local height = d.line2 and 36 or 22
  strip.Fill:SetColorTexture(Mix(card, color, accepted and 0.14 or 0.13))
  strip.Rail:SetColorTexture(color[1], color[2], color[3], 1)
  CommDKP:SetPixelBorderColor(strip.Edges, { color[1], color[2], color[3], 0.55 })
  PaintStripLayout(strip, accepted, height)
  PaintStripGlyph(strip, d.glyph, color)
  if d.line2 then
    strip.Detail:SetText(W.SafeText(d.line2)); strip.Detail:Show()
  else
    strip.Detail:SetText(""); strip.Detail:Hide()
  end
  if accepted then
    local ack = view.ack
    local lead, value, suffix = BA.Text(ack)
    strip.Lead:SetText(W.SafeText(lead)); strip.Lead:SetTextColor(unpack(BA.GREEN))
    strip.Amount:SetText(W.SafeText(value)); strip.Amount:SetTextColor(accent[1], accent[2], accent[3], 1)
    -- AD-73 §10.1.7: tier suffix right of the amount (accent for MS, #C9D2DF for OS; empty = hidden).
    strip.Amount:ClearAllPoints()
    strip.Amount:SetPoint("LEFT", strip.Lead, "RIGHT", 4, 0)
    if suffix and suffix ~= "" and strip.Suffix then
      strip.Suffix:SetText(W.SafeText(suffix))
      if ack.spec == "OS" then strip.Suffix:SetTextColor(OS_BRIGHT[1], OS_BRIGHT[2], OS_BRIGHT[3], 1)
      else strip.Suffix:SetTextColor(accent[1], accent[2], accent[3], 1) end
      strip.Suffix:Show()
    else
      strip.Amount:SetPoint("RIGHT", strip, "RIGHT", -8, 0)   -- shipped (alpha.5) anchors
      if strip.Suffix then strip.Suffix:SetText(""); strip.Suffix:Hide() end
    end
  else
    local tc = d.line1Color or color
    strip.Lead:SetText(W.SafeText(d.line1)); strip.Lead:SetTextColor(tc[1], tc[2], tc[3], 1)
  end
  strip:Show()
  SetAckGrow(f, height + 6)   -- 28 / 42
  if RefreshSpecRow then RefreshSpecRow(f) end
end

function CommDKP:BidInterface_SetAck() PaintBidAck(core.BidInterface) end   -- called by BidAck:Notify

-- AD-42 §6.5 (36F): Community Team auctions are named in a header line above the content.
local function PaintTeamLine(line)
  local r, g, b = CommDKP.Theme:Color("prmHi")
  line.Glyph:SetVertexColor(r, g, b)
  line.Text:SetTextColor(r, g, b)
end

-- AD-91 UX §0.1: "Guest · team · <guild>". When too wide each name gets half, a shorter one gives its spare room to
-- the other; neither is dropped and the ellipsis stays inside the brackets.
local function Chop(s) return (s:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")) end

local function SetGuestLine(line, team, guild)
  local format = (L["GUEST_CHIP"] or "Guest") .. " · " .. (L["GUEST_LABEL"] or "%s · <%s>")
  local text = line.Text
  local function width(s) text:SetText(W.SafeText(s)); return text:GetStringWidth() or 0 end
  local function fit(name, max)
    local cut, out = name, name
    while cut ~= "" and width(out) > max do
      cut = Chop(cut)
      out = cut .. "…"
    end
    return out
  end
  local room = line:GetWidth() or 0
  if room <= 0 then room = 376 end                          -- window 400 less the 12 px insets
  room = room - 23                                          -- glyph and padding
  local a, b = team, guild
  if width(format:format(a, b)) > room then
    local free = math.max(0, room - width(format:format("", "")))
    local wa, wb = width(a), width(b)
    a = fit(a, math.max(free / 2, free - wb))
    b = fit(b, math.max(free / 2, free - math.min(wa, width(a))))
  end
  text:SetText(W.SafeText(format:format(a, b)))
end

local function TeamLine_OnEnter(self)
  if not self.cdkpGuest then return end
  GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
  GameTooltip:SetText(W.SafeText((L["GUEST_TT_LABEL"] or "Guild Guest: %s (%s)"):format(unpack(self.cdkpGuest))))
  GameTooltip:Show()
end

local function PaintRaidStrips(f, ctx)
  local PRM = CommDKP.PRM
  local isPRM = PRM:IsPRMContext(ctx) and true or false
  local line = f.TeamLine
  if isPRM then
    local team = PRM:ResolveTeam(ctx.teamId)
    local name = team and team.meta and team.meta.name
    name = name and W.StripEscapes(name) or L["PRMTEAMFALLBACK"] or "Community Team"
    line.cdkpGuest = ForeignCtx(ctx) and { name, W.StripEscapes(team and team.guild or "") } or nil
    if line.cdkpGuest then SetGuestLine(line, line.cdkpGuest[1], line.cdkpGuest[2])
    else line.Text:SetText(W.SafeText((L["BIDINT_TEAMLINE"] or "Bidding in %s"):format(name))) end
    PaintTeamLine(line)
  end
  line:EnableMouse(isPRM and line.cdkpGuest ~= nil)
  line:SetShown(isPRM)
  W.GrowWindow(f, "teamline", isPRM and 20 or 0, 0)
  f.FooterOffer:Update()
  PaintBidAck(f)
end

local function BindRaidContext(f)
  local line = CreateFrame("Frame", nil, f)
  line:SetHeight(18)
  line:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -29)
  line:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -29)
  line:SetFrameLevel(((f.Content or f):GetFrameLevel() or 0) + 8)
  line.cdkpNoTint = true
  line:SetScript("OnEnter", TeamLine_OnEnter)
  line:SetScript("OnLeave", function() GameTooltip:Hide() end)
  line.Glyph = line:CreateTexture(nil, "ARTWORK")
  line.Glyph:SetSize(14, 14)
  line.Glyph:SetPoint("LEFT", line, "LEFT", 2, 0)
  W.SetGlyph(line.Glyph, "banner")
  line.Text = W.CreateText(line, "label", nil, "LEFT")
  line.Text:SetPoint("LEFT", line.Glyph, "RIGHT", 5, 0)
  line.Text:SetPoint("RIGHT", line, "RIGHT", -2, 0)
  if line.Text.SetWordWrap then line.Text:SetWordWrap(false) end
  line:Hide()
  if CommDKP.Theme then CommDKP.Theme:Register(line, PaintTeamLine) end
  f.TeamLine = line
  f.FooterOffer = W.CreateFooterOffer(f)
  W.BindWindowTeam(f, function(self) return self.cdkpCtx end, { onPaint = PaintRaidStrips })
end

-- AD-86 §5.3.2: in Loot Council this window is never shown, but its context must still name the live auction
-- (D-38.15 refusal in SendData).
function CommDKP:SyncBidInterfaceCtx(ctx)
  if core.BidInterface and ctx then core.BidInterface.cdkpCtx = ctx end
end

local Bids_Submitted = {};
local CurrItemForBid, CurrItemIcon;

-- Broadcast should set LootTable_Set when loot is opened. Starting an auction will update through CurrItem_Set
-- When bid received it will be broadcasted and handled with Bids_Set(). If bid broadcasting is off, window will be reduced in size and scrollframe removed.

function CommDKP:LootTable_Set(lootList)
  -- AD-57 §3.9: same reference is a no-op. No content comparison: callers pass a fresh table that fills asynchronously.
  if lootList == lootTable then return end
  lootTable = lootList
end

-- CDKP-003 (AD-1/BR-6): bid submit/cancel/pass are refused, never deferred, during lockdown.
-- Returns true when the action must be refused.
local function BiddingLocked()
  if CommDKP:IsMessagingRestricted() then
    CommDKP:Print(L["BIDDINGLOCKED"])
    return true
  end
  return false
end

-- D-38.15 (BR-38.89): a bid belongs to the auction the window shows, not to the viewed context.
local function SendBidder(msg)
  local PRM, ctx = CommDKP.PRM, core.BidInterface and core.BidInterface.cdkpCtx
  if PRM and PRM:IsPRMContext(ctx) then
    return PRM:WithContext(ctx, CommDKP.Sync.SendData, CommDKP.Sync, "CommDKPBidder", msg)   -- refused ctx: nothing sent
  end
  return CommDKP.Sync:SendData("CommDKPBidder", msg)
end

-- AD-97 §5.2: a locked click also says so in the strip, naming the clicked button.
local function ClickLocked(button)
  if not BiddingLocked() then return false end
  if CommDKP.BidAck then CommDKP.BidAck:Locked(button and button:GetText() or "") end
  return true
end

-- AD-97: `false` (exactly) means the send was refused locally (Guest Pass, Loot Master unreachable).
local function SendTracked(msg)
  if SendBidder(msg) == false and CommDKP.BidAck then CommDKP.BidAck:Unsent(L["GUEST_NOT_SENT"]) end
end

-- AD-13.5: single send path shared by BidInterface_Create and CurrItem_Set.
local CancelBid_OnClick = InAuction(function()
  local bi = core.BidInterface
  if bi and bi.Bid then bi.Bid:ClearFocus() end
  if ClickLocked(bi and bi.CancelBid) then return end
  if CommDKP.BidAck then CommDKP.BidAck:Begin("cancel") end   -- AD-97: before the send
  SendTracked("!bid cancel")
end)

-- AD-45 §6.4: roll layout/behaviour. The auctioneer's "#R" marker wins; otherwise the legacy v1.1.0 fallback
-- (a v1.1.0 Roll Based Bidding auctioneer sends no marker).
local function AuctionIsRoll()
  if core.BidInterface and core.BidInterface.cdkpRoll then return true end
  return core.DB.modes.mode == "Roll Based Bidding"
end

local function SortBidTable()
  mode = core.DB.modes.mode;
  -- AD-73 §8.1: tier first (SpecTier.Compare), then the unchanged mode comparator. A missing spec ranks as MS.
  local function inner(a, b)
      if AuctionIsRoll() then
        return CommDKP.RollRules.CompareEntries(a, b)
      elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        return a["bid"] > b["bid"]
      elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
        return a["dkp"] > b["dkp"]
      end
      return false
  end
  local T = CommDKP.SpecTier
  table.sort(Bids_Submitted, function(a, b) return T.Compare(a, b, inner) end)
end

-- AD-73 §10.1 items 1, 3, 8, 9: one place decides the selector row's visibility, growth, lock and note.
-- The caption stays hidden unless the amber "unsent" note or the roll-lock note is active (Gate 1 ruling).
-- AD-84 §9.4: `#P` Your Bid card. Your +1s at -14, selector -34, Roll -62 + live range hint, ack strip -90; the DKP rows
-- and bid buttons are hidden. Layout is applied on a marker change only; text refreshes every call.
local function PaintPlus1Card(f)
  local on = f.cdkpPlus1 and true or false
  local body = f.YourBidCard.Body
  if on ~= (f.cdkpP1Laid or false) then
    f.cdkpP1Laid = on
    local sg = on and 0 or (f.cdkpSpecGrow or 0)
    f.SpecRow:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, on and -34 or -64)
    f.SubmitBid:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, (on and -62 or -64) - sg)
    local strip = f.BidAckStrip
    if strip then
      local y = (on and -90 or -92) - sg
      strip:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, y)
      strip:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, y)
    end
    f.MinBidHeader:SetShown(not on); f.MinBid:SetShown(not on); f.BidHeader:SetShown(not on)
    if on then f.MaxBidHeader:Hide(); f.MaxBid:Hide(); f.Bid:Hide(); f.CancelBid:Hide(); f.Pass:Hide() end
    f.Plus1Yours:SetShown(on); f.Plus1Hint:SetShown(on)
    f.YourBidCard:SetHeight(CardBase(f) + (f.cdkpAckGrow or 0))
  end
  if not on then return end
  local P1 = CommDKP.PlusOne
  local key = P1 and P1.TeamKey(f.cdkpCtx)
  local me = CommDKP:GetPlayerName()
  local ms, os = (key and P1.Count(key, me, "MS")) or 0, (key and P1.Count(key, me, "OS")) or 0
  f.Plus1Yours:SetText(W.SafeText((L["PLUS1_YOURS"] or "Your +1s:") .. " MS +" .. ms .. (os > 0 and ("  OS +" .. os) or "")))
  local sel = f.SpecSel:GetSpec()
  f.Plus1Hint:SetText(W.SafeText(sel == "OS" and (L["PLUS1_ROLLS_OS"] or "1-99 OS") or (L["PLUS1_ROLLS_MS"] or "1-100 MS")))
end

local function PaintSpecRow(f)
  if not (f and f.SpecRow and f.SpecSel) then return end
  local on = f.cdkpMsOs and true or false
  f.SpecRow:SetShown(on)
  if f.Plus1Yours then PaintPlus1Card(f) end
  SetSpecGrow(f, on and SPEC_GROW or 0)
  local cap, icon = f.SpecCaption, f.SpecWarnIcon
  local function hideNote() cap:Hide(); cap:SetText(""); icon:Hide() end
  if not on then
    f.SpecSel:SetEnabled(true)
    hideNote()
    return
  end
  local BA = CommDKP.BidAck
  local ack = BA and BA:Get() or nil
  if ack and ack.kind == "roll" then
    f.SpecSel:SetSpec(ack.spec or "MS")      -- D-73.9: locked to the rolled tier
    f.SpecSel:SetEnabled(false)
    icon:Hide()
    cap:ClearAllPoints(); cap:SetPoint("LEFT", f.SpecRow, "LEFT", 160, 0)
    cap:SetTextColor(MutedRGBA())
    cap:SetText(W.SafeText(L["MSOS_LOCKED_ROLL"]))
    cap:Show()
    return
  end
  f.SpecSel:SetEnabled(true)
  local sel = f.SpecSel:GetSpec()
  if ack and ack.spec and sel and ack.spec ~= sel and not AuctionIsRoll() then
    local w = (core.Palette and core.Palette.warning) or { 0.941, 0.635, 0.231, 1 }
    local wr, wg, wb = w[1] or w.r or 1, w[2] or w.g or 1, w[3] or w.b or 1
    icon:SetVertexColor(wr, wg, wb, 1)
    icon:Show()
    cap:ClearAllPoints(); cap:SetPoint("LEFT", f.SpecRow, "LEFT", 176, 0)
    cap:SetWidth(170)
    cap:SetTextColor(wr, wg, wb, 1)
    cap:SetText(W.SafeText((L["MSOS_UNSENT"] or "Press Submit Bid to send %s"):format(L["MSOS_" .. sel] or sel)))
    cap:Show()
  else
    hideNote()
  end
end

RefreshSpecRow = InAuction(PaintSpecRow)

-- D-39.C/D: returns lo, hi from the shared RollRules.Range, or nil when the player is not on the roster.
local function RollMinMax_Get()
  local tbl = CommDKP:GetTable(CommDKP_DKPTable, true)
  local search = CommDKP:Table_Search(tbl, CommDKP:GetPlayerName())
  if not search or not search[1] or not tbl[search[1][1]] then return nil end
  return CommDKP.RollRules.Range(core.DB.modes.rolls, tbl[search[1][1]].dkp)
end

-- AD-63 §4.3 (P2-L-4): one handler pair per loot button, set once; the link is read at hover time.
local function LootBtn_OnEnter(self)
  local link = self.cdkpLink
  if not link then return end
  GameTooltip:SetOwner(self:GetParent(), "ANCHOR_BOTTOMRIGHT", 0, 500);
  GameTooltip:SetHyperlink(link)
end
local function LootBtn_OnLeave(self) GameTooltip:Hide(); end

-- AD-98 §8.1 (UX §098.7): xN chip before the item and the copies caption. At x1 nothing is created or moved.
local function PaintCopies(f)
  local n = f.cdkpQty or 1
  local MDUI = CommDKP.MultiDropUI
  if n > 1 and MDUI then
    local cur = f.CurrentItemCard.Body
    if not f.CopyChip then
      f.CopyChip = MDUI.CreateChip(cur)
      f.CopyChip:SetPoint("TOPLEFT", f.itemIcon, "TOPRIGHT", 8, -3)
    end
    f.CopyChip:SetCount(n)
    f.item:ClearAllPoints()
    f.item:SetPoint("TOPLEFT", f.itemIcon, "TOPRIGHT", 40, -2)
    f.item:SetPoint("RIGHT", cur, "RIGHT", -W.PAD, 0)
    f.Boss:ClearAllPoints()
    f.Boss:SetPoint("TOPLEFT", f.CopyChip, "BOTTOMLEFT", 0, -4)
    local boss = f.cdkpBoss
    if not (issecretvalue and boss ~= nil and issecretvalue(boss)) then
      local caption = L["MULTI_BID_CAPTION"]:format(boss or "", n)
      if not boss or boss == "" then caption = caption:gsub("^%s*%-%s*", "") end
      f.Boss:SetText(W.SafeText(caption))
    end
    f.cdkpMultiHead = true
  elseif f.cdkpMultiHead then
    f.cdkpMultiHead = nil
    f.CopyChip:Hide()
    f.item:ClearAllPoints()
    f.item:SetPoint("TOPLEFT", f.itemIcon, "TOPRIGHT", 8, -2)
    f.item:SetPoint("RIGHT", f.CurrentItemCard.Body, "RIGHT", -W.PAD, 0)
    f.Boss:ClearAllPoints()
    f.Boss:SetPoint("TOPLEFT", f.item, "BOTTOMLEFT", 0, -4)
    f.Boss:SetText(f.cdkpBoss)
  end
end

local function UpdateBidderWindow()
	local i = 1;
	local mode = core.DB.modes.mode;
	local _, link, icon = CommDKP:ParseItemLink(CurrItemForBid)   -- AD-13.4: cold-cache safe
	icon = icon or tonumber(CurrItemIcon)

	if not core.BidInterface then
		core.BidInterface = core.BidInterface or CommDKP:BidInterface_Create()
	end

	for j=2, 10 do
		core.BidInterface.LootTableIcons[j]:Hide()
		core.BidInterface.LootTableButtons[j]:Hide();
	end
	core.BidInterface.lootContainer:SetSize(28, 28)

	for j = 1, 10 do core.BidInterface.LootTableButtons[j].cdkpLink = nil end
	for k,v in pairs(lootTable) do
		core.BidInterface.LootTableIcons[i]:SetTexture(tonumber(v.icon))
		core.BidInterface.LootTableIcons[i]:Show()
		core.BidInterface.LootTableButtons[i]:Show();
		core.BidInterface.LootTableButtons[i].cdkpLink = v.link   -- AD-63 §4.3: handlers are static, link read at hover
		if tonumber(v.icon) == tonumber(icon) and v.link == link then
			CommDKP:ShowButtonGlow(core.BidInterface.LootTableButtons[i])
		else
			CommDKP:HideButtonGlow(core.BidInterface.LootTableButtons[i])
		end
		i = i+1
	end

	if i==1 then
		core.BidInterface.lootContainer:SetSize(28, 28)
	else
		i = i-1
		core.BidInterface.lootContainer:SetSize(34*i - 6, 28)   -- §12.4.2: 28 px icons, 6 px apart
	end

	if AuctionIsRoll() then
		core.BidInterface.MinBidHeader:SetText(L["ITEMCOST"]..":")
		core.BidInterface.SubmitBid:SetText(L["ROLL"])
		core.BidInterface.Bid:Hide();
		core.BidInterface.CancelBid:Hide();
		core.BidInterface.Pass:Hide();
		core.BidInterface.MaxBidHeader:Hide();
		core.BidInterface.MaxBid:Hide();
	elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
		core.BidInterface.MinBidHeader:SetText(L["MINIMUMBID"]..":")
		core.BidInterface.SubmitBid:SetText(L["SUBMITBID"])
		core.BidInterface.Bid:Show();
		core.BidInterface.CancelBid:Show();
		core.BidInterface.Pass:Show();
		core.BidInterface.MaxBidHeader:Show();
		core.BidInterface.MaxBid:Show();
	else
		core.BidInterface.MinBidHeader:SetText(L["ITEMCOST"]..":")
		core.BidInterface.SubmitBid:SetText(L["SUBMITBID"])
		core.BidInterface.MaxBidHeader:Hide();
		core.BidInterface.MaxBid:Hide();
		core.BidInterface.Bid:Hide();
		core.BidInterface.CancelBid:Show();
		core.BidInterface.Pass:Show();
	end


	core.BidInterface.item:SetText(CurrItemForBid)
	core.BidInterface.itemIcon:SetTexture(icon)              -- §12.4.2 row 2 item icon (display only)
	core.BidInterface.cdkpBoss = CommDKP:GetLootSourceName() or core.DB.bossargs.LastKilledBoss  -- AD-51 §4.7: loot source first, cursor fallback
	core.BidInterface.Boss:SetText(core.BidInterface.cdkpBoss)
	PaintCopies(core.BidInterface)
end

-- AD-63 §4.1 (BR-54.2, R-3): bidder row + rank from the AD-55 index / roster cache, memoised per name per signature.
core.BidProbe = core.BidProbe or {}
local BI_META, biSig = {}, { rows = nil, stamp = nil, rrev = nil, ctx = nil }
local GREY = { r = 0.67, g = 0.67, b = 0.67 }

-- AD-63 §4.2 (BR-54.2 / AC-54.2): unknown bidders are queued by the render and created out of combat only.
local profileQ, profileN, profileFrame, profileTimer = {}, 0, nil, false

local function InCombat() return InCombatLockdown ~= nil and InCombatLockdown() and true or false end

local function FlushProfiles()
  profileTimer = false
  if profileN == 0 or InCombat() then return end
  local q = profileQ
  profileQ, profileN = {}, 0
  local PRM, created = CommDKP.PRM, false
  for _, item in pairs(q) do
    local function create()
      local rows = CommDKP:GetTable(CommDKP_DKPTable, true)
      if CommDKP:Index_FindRowCI(rows, "player", item.name) then return end      -- created meanwhile
      if CommDKP_Profile_Create and CommDKP_Profile_Create(item.name) then created = true end
    end
    if PRM and item.ctx then PRM:WithContext(item.ctx, create) else create() end
  end
  if profileFrame then profileFrame:UnregisterEvent("PLAYER_REGEN_ENABLED") end
  if created and core.BidInterface then pcall(CommDKP_BidInterface_Update) end   -- recolour once
end

local function QueueProfile(name)
  local key = name:lower()
  if profileQ[key] then return end
  local PRM = CommDKP.PRM
  profileQ[key] = { name = name, ctx = PRM and PRM:GetExecContext() or nil }   -- the context the legacy render ran in
  profileN = profileN + 1
  local p = core.BidProbe; if p then p.profileQueued = (p.profileQueued or 0) + 1 end
  if InCombat() then
    if not profileFrame and CreateFrame then
      profileFrame = CreateFrame("Frame")
      profileFrame:SetScript("OnEvent", FlushProfiles)
    end
    if profileFrame then profileFrame:RegisterEvent("PLAYER_REGEN_ENABLED") end
  elseif not profileTimer and C_Timer and C_Timer.After then
    profileTimer = true
    C_Timer.After(0, FlushProfiles)
  end
end

-- AD-73 §10.1.6: Spec 34 px beside the Player cell in an #S auction; the shipped layout otherwise.
local SPEC_COL = 34
local function ApplyRowLayout(row, msos)
  row.cdkpMsOsLayout = msos
  row.Strings[1]:SetWidth((width / 2) - 10 - (msos and SPEC_COL or 0))
  row.Strings[2]:ClearAllPoints()
  row.Strings[2]:SetPoint("LEFT", row.Strings[1], "RIGHT", msos and (SPEC_COL - 9) or -9, 0)
end

local function BIMetaFor(entry, rows, stamp, rrev, ctx)
  if biSig.rows ~= rows or biSig.stamp ~= stamp or biSig.rrev ~= rrev or biSig.ctx ~= ctx then
    for k in pairs(BI_META) do BI_META[k] = nil end
    biSig.rows, biSig.stamp, biSig.rrev, biSig.ctx = rows, stamp, rrev, ctx
  end
  local name = entry.player
  if type(name) ~= "string" then return nil end
  local key = name:lower()
  local m = BI_META[key]
  if m then return m end
  local row = CommDKP:Index_FindRow(rows, "player", name) or CommDKP:Index_FindRowCI(rows, "player", name)
  m = { row = row or false,
        rank = CommDKP:GetDisplayRank(entry.player, core.BidInterface and core.BidInterface.cdkpCtx) or "" }   -- verbatim (test_cdkp047 pin)
  BI_META[key] = m
  return m
end

local function Ordinal(i)
  local last, key = i % 10, "TH"
  if i % 100 < 11 or i % 100 > 13 then
    key = (last == 1 and "ST") or (last == 2 and "ND") or (last == 3 and "RD") or "TH"
  end
  return L["MULTI_ORDINAL_" .. key]:format(i)
end

-- Rank among the shared bids by MD.Rank, with the tie rule for the last copy. "" before the player bids.
local function StandingText(n)
  local MD = CommDKP.MultiDrop
  if not MD then return "" end
  local ranked = MD.Rank(Bids_Submitted)
  local mine
  for i, e in ipairs(ranked) do
    if CommDKP:IsSelf(e.player) then mine = i break end
  end
  if not mine then return "" end
  local _, tie = MD.Propose(ranked, n)
  if tie then
    for _, name in ipairs(tie.names) do
      if CommDKP:IsSelf(name) then
        return L["MULTI_STANDING_TIED"]:format(Ordinal(tie.from), #ranked)   -- tied players share one place
      end
    end
  end
  return L[mine <= n and "MULTI_STANDING_WINNING" or "MULTI_STANDING_OUT"]:format(Ordinal(mine), #ranked)
end

-- AD-98 §8.1 (UX §098.7): Standing in the Bids card header, gold wash and rail on the top N rows and a rule under
-- row N. Only with shared bids (the card follows the table). No price is shown.
local function PaintStanding(f)
  local n = f.cdkpQty or 1
  local shared = n > 1 and f.bidTable:IsShown() and true or false
  if not shared and not f.cdkpStanding then return end
  f.cdkpStanding = shared or nil
  f.BidsCard:SetNote(shared and StandingText(n) or "")
  local offset = FauxScrollFrame_GetOffset(f.bidTable) or 0
  local gold = RGBA(core.Palette and core.Palette.gold, { 1, 0.82, 0 })
  for i = 1, numrows do
    local row, index = f.bidTable.Rows[i], offset + i
    local won = shared and row:IsShown() and index <= n and true or false
    local mark = row.Standing
    if won and not mark then
      mark = {}
      mark.Wash = row:CreateTexture(nil, "BACKGROUND", nil, 3)
      mark.Wash:SetAllPoints(row)
      mark.Rail = row:CreateTexture(nil, "OVERLAY")
      mark.Rail:SetWidth(3)
      mark.Rail:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
      mark.Rail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
      mark.Rule = row:CreateTexture(nil, "OVERLAY")
      mark.Rule:SetHeight(1)
      mark.Rule:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
      mark.Rule:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
      row.Standing = mark
    end
    if mark then
      if won then
        mark.Wash:SetColorTexture(gold[1], gold[2], gold[3], 0.17)
        mark.Rail:SetColorTexture(gold[1], gold[2], gold[3], 1)
        mark.Rule:SetColorTexture(gold[1], gold[2], gold[3], 1)
      end
      mark.Wash:SetShown(won)
      mark.Rail:SetShown(won)
      mark.Rule:SetShown(won and index == n)
    end
  end
end

function CommDKP_BidInterface_Update()
  local numOptions = #Bids_Submitted;
  local index, row
    local offset = FauxScrollFrame_GetOffset(core.BidInterface.bidTable) or 0
    local rank;
    local showRows = #Bids_Submitted

    if #Bids_Submitted > numrows then
      showRows = numrows
    end

  if not core.BidInterface.bidTable:IsShown() then return end

    local rows = CommDKP:GetTable(CommDKP_DKPTable, true)
    local stamp = CommDKP:Index_Stamp(rows)
    local rrev = CommDKP.GuildRoster_GetRev and CommDKP:GuildRoster_GetRev() or 0
    local ctx = core.BidInterface.cdkpCtx
    SortBidTable()
    local muted = MutedHex() -- AD-22.8.3: read once per refresh (BR-084.3)
    local isRoll = AuctionIsRoll()
    local tieTop, tieN = CommDKP.RollRules.TopTie(Bids_Submitted)
    tieN = tieN or 0
    local msos = core.BidInterface.cdkpMsOs and true or false   -- AD-73 §10.1.6: the auction's #S, never the local setting
    local p1 = core.BidInterface.cdkpPlus1 and true or false     -- AD-84: the auction's #P
    local T = CommDKP.SpecTier
    for i=1, numrows do
      row = core.BidInterface.bidTable.Rows[i]
      row:Hide()
    end    
  if Bids_Submitted[1] and Bids_Submitted[1].bid and core.BidInterface.bidTable:IsShown() and
    not core.BidInterface.cdkpBidTouched and not (core.BidInterface.Bid.HasFocus and core.BidInterface.Bid:HasFocus()) and
    (core.BidInterface.Bid:GetNumber() == nil or tonumber(core.BidInterface.Bid:GetNumber()) == nil or Bids_Submitted[1].bid > tonumber(core.BidInterface.Bid:GetNumber())) then
    core.BidInterface.Bid:SetNumber(Bids_Submitted[1].bid)
  end
    for i=1, showRows do
        row = core.BidInterface.bidTable.Rows[i]
        index = offset + i
        local entry = Bids_Submitted[index]    -- AD-13.3: always index by scrolled position
        if entry then
            local m = BIMetaFor(entry, rows, stamp, rrev, ctx)
            local r = m and m.row
            if not r and type(entry.player) == "string" and not ForeignCtx(ctx) then QueueProfile(entry.player) end   -- AD-63 §4.2: never created here
            local c = (r and CommDKP:GetCColors(r.class)) or GREY
            local playerDKP = r and r.dkp or 0
            local noBalance = not r and ForeignCtx(ctx) ~= nil   -- AD-91 UX §5.2: a guest's copy with no roster row yet
            rank = m and m.rank or ""
            row:Show()
            if row.cdkpMsOsLayout ~= msos then ApplyRowLayout(row, msos) end
            W.PaintSpecChip(row.Spec, msos and (T.Norm(entry.spec) or "MS") or nil)   -- AC-69.10: missing = MS
            if msos and index > 1 and T.Rank(entry) == 2 and T.Rank(Bids_Submitted[index - 1]) == 1 then
              local tr = (core.Palette and core.Palette.trim) or { 1, 0.82, 0 }
              local r2, g2, b2 = tr[1] or tr.r or 1, tr[2] or tr.g or 1, tr[3] or tr.b or 1
              if W.InPRMWindow(row) and CommDKP.Theme and CommDKP.Theme.Color then
                local pr, pg, pb = CommDKP.Theme:Color("prm")
                if pr then r2, g2, b2 = pr, pg, pb end
              end
              row.TierRule:SetColorTexture(r2, g2, b2, 0.55)
              row.TierRule:Show()
            else
              row.TierRule:Hide()
            end
            row.index = index
            row.player = entry.player
            row.Strings[1].rowCounter:SetText(index)
            row.Strings[1]:SetText(entry.player.." "..muted.."("..rank..")|r")
            row.Strings[1]:SetTextColor(c.r, c.g, c.b, 1)
            if isRoll then
              local minRoll, maxRoll = CommDKP.RollRules.Range(core.DB.modes.rolls, playerDKP)

              row.Strings[2]:SetText((entry.roll or "")..(entry.range or ""))
              if p1 then   -- AD-84 §9.4: +N badge (en dash for OS with Track OFF), muted at +0; bracket rule between p1 groups
                local pv, prev = tonumber(entry.p1), index > 1 and Bids_Submitted[index - 1] or nil
                row.Strings[3]:SetText(entry.p1x and "\226\128\147" or (pv and ("+" .. pv) or ""))
                if pv and pv > 0 then row.Strings[3]:SetTextColor(1, 1, 1, 1) else row.Strings[3]:SetTextColor(MutedRGBA()) end
                local show = prev and T.Rank(prev) == T.Rank(entry) and tonumber(prev.p1) ~= pv
                if show then
                  local lr, lg, lb = CommDKP.Theme:Color("line")
                  row.BracketRule:SetColorTexture(lr or 0.4, lg or 0.4, lb or 0.4, 0.9)
                end
                row.BracketRule:SetShown(show and true or false)
              else
                row.Strings[3]:SetText(noBalance and "\226\128\147" or (minRoll.."-"..maxRoll))
                row.Strings[3]:SetTextColor(1, 1, 1, 1)
                row.BracketRule:Hide()
              end
              -- AD-45 §6.5: tied top rolls in gold (palette read at paint time)
              local tc = core.Palette and core.Palette.gold
              if tieN >= 2 and tc and CommDKP.RollRules.RollValue(entry.roll) == tieTop then
                row.Strings[2]:SetTextColor(tc.r or tc[1] or 1, tc.g or tc[2] or 1, tc.b or tc[3] or 1, tc.a or tc[4] or 1)
              else
                row.Strings[2]:SetTextColor(1, 1, 1, 1)
              end
            elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
              row.Strings[2]:SetText(entry.bid)
              row.Strings[3]:SetText(noBalance and "\226\128\147" or CommDKP_round(playerDKP, core.DB.modes.rounding))
            elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
              row.Strings[3]:SetText(CommDKP_round(entry.dkp, core.DB.modes.rounding))
            end
        else
            row:Hide()
        end
    end
    FauxScrollFrame_Update(core.BidInterface.bidTable, numOptions, numrows, height, nil, nil, nil, nil, nil, nil, true) -- alwaysShowScrollBar= true to stop frame from hiding
    PaintStanding(core.BidInterface)
end

CommDKP_BidInterface_Update = InAuction(CommDKP_BidInterface_Update)   -- AD-91: also the faux scroll handler

-- AD-45 §6.4 / CDKP-039 F-1: raider bid-window column headers follow the *current* auction (roll vs static/min).
-- Called from BidInterface_Toggle and from CurrItem_Set right after the "#R" marker is updated.
local function ApplyRaiderHeaders(f)
  local mode = core.DB.modes.mode;
  if not (f and f.headerButtons) then return end
  if not core.DB.modes.BroadcastBids or (core.BiddingWindow and core.BiddingWindow:IsShown()) then return end
  local msos = f.cdkpMsOs and true or false   -- AD-73 §10.1.6
  local pcut = msos and SPEC_COL or 0
  for k, v in pairs(f.headerButtons) do
    v:SetHighlightTexture("Interface\\BUTTONS\\BlueGrad64_faded.blp");
    if k == "player" then
      if AuctionIsRoll() or mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        v:SetSize((width/2)-1-pcut, height)
        v:Show()
      elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
        v:SetSize((width*0.75)-1-pcut, height)
        v:Show()
      end
    else
      if AuctionIsRoll() or mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        v:SetSize((width/4)-1, height)
        v:Show();
      elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
        if k == "bid" then
          v:Hide()
        else
          v:SetSize((width/4)-1, height)
          v:Show();
        end
      end
    end
  end

  f.headerButtons.bid:ClearAllPoints()
  f.headerButtons.bid:SetPoint("LEFT", f.headerButtons.player, "RIGHT", pcut, 0)
  if f.SpecHeader then f.SpecHeader:SetShown(msos) end

  if AuctionIsRoll() then
    f.headerButtons.bid.t:SetText(L["PLAYERROLL"])
    f.headerButtons.bid.t:Show()
  elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
    f.headerButtons.bid.t:SetText(L["BID"]);
    f.headerButtons.bid.t:Show();
  elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
    f.headerButtons.bid.t:Hide(); 
  end

  if AuctionIsRoll() then
    f.headerButtons.dkp.t:SetText(f.cdkpPlus1 and (L["PLUS1_COL"] or "+1") or L["EXPECTEDROLL"])   -- AD-84: +1 badge column
    f.headerButtons.dkp.t:Show();
  elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
    f.headerButtons.dkp.t:SetText(L["TOTALDKP"]);
    f.headerButtons.dkp.t:Show();
  elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
    f.headerButtons.dkp.t:SetText(L["DKP"]);
    f.headerButtons.dkp.t:Show()
  end
end

local function ToggleBidInterface()
  if CommDKP.BidScrollFrame_Flush then CommDKP:BidScrollFrame_Flush() end   -- AD-63 §4.4 (I-63.5)
  core.BidInterface = core.BidInterface or CommDKP:BidInterface_Create()
  local f = core.BidInterface;
  local mode = core.DB.modes.mode;

  local saved = core.DB
  if ForeignCtx(f.cdkpCtx) and core.GMDB then saved = core.GMDB end   -- AD-91: my own window position
  CommDKP:PlaceSaved(core.BidInterface, saved.bidintpos)   -- AD-42 §17 (D-38.16)

  if core.BidInterface:IsShown() then core.BidInterface:Hide(); end
  if CommDKP.BidTimer.OpenBid and CommDKP.BidTimer.OpenBid:IsShown() then CommDKP.BidTimer.OpenBid:Hide() end
  if core.DB.modes.BroadcastBids and not (core.BiddingWindow and core.BiddingWindow:IsShown()) then
    core.BidInterface:SetHeight(BIDINT_HEIGHT(false));
    core.BidInterface.bidTable:Show();
    ApplyRaiderHeaders(f)
  end

  if core.DB.modes.BroadcastBids then
    local pass, err = pcall(CommDKP_BidInterface_Update)

    if not pass then
      print(err)
      local ui = CommDKP:GetMainWindow(); if ui then ui:SetShown(false) end
      StaticPopupDialogs["SUGGEST_RELOAD"] = {
        text = "|CFFFF0000"..L["WARNING"].."|r: "..L["MUSTRELOADUI"],
        button1 = L["YES"],
        button2 = L["NO"],
        OnAccept = function()
          ReloadUI();
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
      }
      CommDKP:ShowPopupOverFloaters("SUGGEST_RELOAD", core.BidInterface)
    end
  end

  if not core.DB.modes.BroadcastBids or (core.BiddingWindow and core.BiddingWindow:IsShown()) then
    core.BidInterface:SetHeight(BIDINT_HEIGHT(true));
    core.BidInterface.bidTable:Hide();
  else
    core.BidInterface:SetHeight(BIDINT_HEIGHT(false));
    core.BidInterface.bidTable:Show();
  end  

  core.BidInterface:SetShown(true)
end

function CommDKP:BidInterface_Toggle()
  local BR = CommDKP.BidRouter                   -- AD-87 BR-85.5: never for a live council item
  if BR and BR.CouncilLive() then return CommDKP.LootCouncil:ShowResponse() end
  return CommDKP:InAuctionCtx(ToggleBidInterface)
end

local function BidWindowCreateRow(parent, id) -- Create 3 buttons for each row in the list

  local f;

  f = CreateFrame("Button", "$parentLine"..id, parent)

  f.Strings = {}
  f:SetSize(width, height)
  W.StyleRow(f, id)                    -- §12.2.10 stripe + hover (replaces ListBox-Highlight / talent-blue-glow)
  for i=1, 3 do
      f.Strings[i] = W.CreateText(f, "body", nil, i == 1 and "LEFT" or "CENTER")
      f.Strings[i]:SetTextColor(1, 1, 1, 1);
  end

  -- AD-73 §10.1.6: pooled with the row (no frame per bid); shown only in an #S auction (paint).
  f.Spec = W.CreateSpecChip(f, 22, 14)
  f.Spec:Hide()
  f.TierRule = f:CreateTexture(nil, "OVERLAY")
  f.TierRule:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  f.TierRule:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  f.TierRule:SetHeight(1)
  f.TierRule:Hide()
  f.BracketRule = f:CreateTexture(nil, "OVERLAY")   -- AD-84 §9.4: `#P` bracket separator, pooled with the row
  f.BracketRule:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
  f.BracketRule:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  f.BracketRule:SetHeight(1)
  f.BracketRule:Hide()

  f.Strings[1].rowCounter = W.CreateText(f, "caption", nil, "LEFT")
  f.Strings[1].rowCounter:SetTextColor(MutedRGBA()) -- AD-22.8.3 (BR-084.4): textMuted, alpha 1 (was white @ 0.3)
  f.Strings[1].rowCounter:SetPoint("LEFT", f, "LEFT", 3, -1);

    f.Strings[1]:SetWidth((width/2)-10)
    -- AD-22.8.2 (CDKP-015d, BR-084.1/084.2): the Player cell is one line and never wraps. With its fixed width the
    -- engine end-truncates with "...", so the rank (last in the string) is shortened and the name stays whole.
    if f.Strings[1].SetWordWrap then f.Strings[1]:SetWordWrap(false) end
    if f.Strings[1].SetNonSpaceWrap then f.Strings[1]:SetNonSpaceWrap(false) end
    if f.Strings[1].SetMaxLines then f.Strings[1]:SetMaxLines(1) end
    f.Strings[2]:SetWidth(width/4)
    f.Strings[3]:SetWidth(width/4)
    f.Strings[1]:SetPoint("LEFT", f, "LEFT", 20, 0)
    f.Strings[2]:SetPoint("LEFT", f.Strings[1], "RIGHT", -9, 0)
    f.Strings[3]:SetPoint("RIGHT", 0, 0)
    f.Spec:SetPoint("LEFT", f.Strings[1], "RIGHT", 1, 0)   -- first px of the 34 px Spec column; Strings[2] is offset by ApplyRowLayout
    f.cdkpMsOsLayout = false

    return f
end

-- AD-97 §5.1: the touched flag lives until the next auction (BidAck bumps seq in BeginAuction).
local function SyncBidSeq(f)
  local BA = CommDKP.BidAck
  local seq = BA and BA.seq
  if f and f.cdkpBidSeq ~= seq then f.cdkpBidSeq, f.cdkpBidTouched = seq, nil end
end

-- The player typed or used a step button: never overwrite the box again for this auction.
local function TouchBid(f)
  f.cdkpBidTouched = true
  if CommDKP.BidAck then CommDKP.BidAck:Dismiss() end
end

-- AD-98 §3.1: the number of copies is an integer 2..10; anything else is 1.
local function CopyCount(v)
  local n = tonumber(v)
  if n and n >= 2 and n <= 10 and n == math.floor(n) then return n end
  return 1
end

-- AD-98 §3.1: applied only when the sender started the auction shown and the item matches. The count is also
-- kept on that auction, so a pending cold-cache re-run of CurrItem_Set cannot restore the older one.
function CommDKP:BidQty_Set(item, qty, sender)
  local f, BA = core.BidInterface, CommDKP.BidAck
  local a = BA and BA.auction
  if not (f and a) then return end
  if a.cid ~= BA.CidOf(CommDKP.PRM and CommDKP.PRM:GetExecContext()) then return end
  if not CommDKP:SamePlayer(sender, a.by) or BA.ItemKeyOf(item) ~= a.itemKey then return end
  a.qty = CopyCount(qty)
  f.cdkpQty = a.qty
  CommDKP:InAuctionCtx(function() PaintCopies(f); PaintStanding(f) end)
end

-- populate bid window
function CommDKP:CurrItem_Set(item, value, icon, value2, rollFlag, msosFlag, plus1Flag, qty)
  CurrItemForBid = item;
  CurrItemIcon = icon;
  SyncBidSeq(core.BidInterface)   -- AD-97: before the cold-cache return, so a re-run keeps what was typed since

  

  ----------------------------------------------------------------------
  -- Check if item is in the item list
  -- If not then we have out of kill bid
  -- Overwrite the list to contain only the item
  -- Thank you to lantisnt of EssentialDKP for the assist on this.
  -- https://github.com/lantisnt/EssentialDKP/pull/26/files#diff-c2e2b9359e4bbfc335111a2a4472c9c6

  -- AD-13.4: cold-cache safe; ParseItemLink already returns the raw hyperlink when the cache is cold.
  local _, tmpLink, tmpIcon = CommDKP:ParseItemLink(item)
  tmpIcon = tmpIcon or tonumber(icon)
  local currItemInLoot = false

  if tmpLink == nil then
    local function again() CommDKP:CurrItem_Set(item, value, icon, value2, rollFlag, msosFlag, plus1Flag, qty) end
    local PRM = CommDKP.PRM
    if PRM and ForeignCtx(PRM:GetExecContext()) then again = PRM:CaptureContext(again) end   -- AD-91: a guest's re-run
    -- CDKP-004 (BR-2): uncached item; re-run once the client has loaded it.
    if type(item) == "string" and item:find("|Hitem:") then
      local itemObj = Item:CreateFromItemLink(item)
      if not itemObj:IsItemEmpty() then
        itemObj:ContinueOnItemLoad(again)
        return;
      end
    end
    C_Timer.After(0.5, again);  -- not a link (legacy path): poll as before
    return;
  end

  for _,_i in pairs(lootTable) do
    if _i.link == tmpLink then currItemInLoot = true end
  end

  if not currItemInLoot then
    CommDKP:LootTable_Set({{icon=tmpIcon, link=tmpLink}})
  end
  ----------------------------------------------------------------------
  
  core.BidInterface = core.BidInterface or CommDKP:BidInterface_Create()
  SyncBidSeq(core.BidInterface)
  core.BidInterface.cdkpRoll = (rollFlag == "R") or nil   -- AD-45 §6.4: every BidInfo resets the marker
  core.BidInterface.cdkpPlus1 = (plus1Flag == "P") or nil   -- AD-84 §7.1: "#P" MS > OS +1 auction; reset on every BidInfo
  do   -- AD-98 §3.1: copies on offer, reset on every BidInfo (a later BidQty for this auction wins)
    local a = CommDKP.BidAck and CommDKP.BidAck.auction
    core.BidInterface.cdkpQty = a and a.qty or CopyCount(qty)
  end
  do   -- AD-73 §4.6 / §10.1.4: the auction's "#S" marker (absent = false); the selection resets only when the auction key changes
    local f, BA = core.BidInterface, CommDKP.BidAck
    f.cdkpMsOs = (msosFlag == "S") or nil
    local a = BA and BA.auction
    local key = a and (tostring(a.cid) .. ":" .. tostring(a.itemKey)) or nil
    if key == nil or f.cdkpSpecKey ~= key then
      f.cdkpSpecKey = key
      f.cdkpDeclared = nil
      if f.SpecSel then f.SpecSel:SetSpec("MS"); f.SpecSel:SetEnabled(true) end
    end
  end
  ApplyRaiderHeaders(core.BidInterface)                   -- CDKP-039 F-1: headers follow the new marker immediately
  UpdateBidderWindow()

  if not strfind(value, "%%") and not strfind(value, "DKP") then
    core.BidInterface.MinBid:SetText(value.." DKP");
  else
    core.BidInterface.MinBid:SetText(value);
  end
  
  if core.BidInterface.MaxBid and CommDKP.RollRules.BidStyle(core.DB.modes) == "min" and value2 then
    if not strfind(value2, "%%") and not strfind(value2, "DKP") then
      if value2 == "MAX" then
        local dkpValue = 0;

        local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetPlayerName(), "player")
        if search then
          dkpValue = CommDKP:GetTable(CommDKP_DKPTable, true)[search[1][1]].dkp;
        end
        core.BidInterface.MaxBid:SetText(dkpValue.." DKP");
      else
        core.BidInterface.MaxBid:SetText(value2.." DKP");
      end
    else
      core.BidInterface.MaxBid:SetText(value2);
    end
  end
  
  if core.BidInterface.Bid:IsShown() and not core.BidInterface.cdkpBidTouched then
    core.BidInterface.Bid:SetNumber(value);
  end

  if not AuctionIsRoll() then
    core.BidInterface.SubmitBid:SetScript("OnClick", InAuction(function()
      local bi = core.BidInterface
      if ClickLocked(bi.SubmitBid) then return end
      local message, amount;

      -- AD-73 §4.1: MS sends the alpha.5 bytes; OS adds the token. A selector change alone never sends.
      local isOS = bi.cdkpMsOs and bi.SpecSel and bi.SpecSel:GetSpec() == "OS"
      local boxed = bi.Bid:IsShown()
      if boxed then
        amount = CommDKP_round(bi.Bid:GetNumber(), core.DB.modes.rounding)
        message = "!bid "..(isOS and "os " or "")..amount
      else
        message = isOS and "!bid os" or "!bid";
      end
      if CommDKP.BidAck then   -- AD-97: pending before the send (the LM's own bid is answered inside it)
        local val = { spec = bi.cdkpMsOs and (isOS and "OS" or "MS") or nil }
        if boxed then val.amount = amount
        else val.amount, val.static = (tostring(bi.MinBid:GetText() or ""):gsub("%s*DKP$", "")), true end
        CommDKP.BidAck:Begin("bid", val)
      end
      SendTracked(tostring(message))
      bi.Bid:ClearFocus();
    end))

    core.BidInterface.CancelBid:SetScript("OnClick", CancelBid_OnClick)
  else
    core.BidInterface.SubmitBid:SetScript("OnClick", InAuction(function()
      local pbi = core.BidInterface
      if ClickLocked(pbi.SubmitBid) then return end   -- AD-97: no roll in lockdown, on either path
      local BA = CommDKP.BidAck
      if pbi.cdkpPlus1 then   -- AD-84 Δ-81.14 / D-84.10: MS 1-100, OS 1-99; no roster check, no declaration whisper
        local spec = (pbi.SpecSel and pbi.SpecSel:GetSpec() == "OS") and "OS" or "MS"
        local hi = spec == "OS" and 99 or 100
        if BA then BA:Begin("roll", { lo = 1, hi = hi, spec = spec }) end
        RandomRoll(1, hi)
        return
      end
      local min, max = RollMinMax_Get()
      if not min then
        print(L["NAMENOTFOUND"])   -- D-39.C: not on the roster; never call RandomRoll
        if BA then BA:RejectLocal(L["NAMENOTFOUND"]) end
        return
      end

      -- AD-73 §6.2 / §10.1.9: declare the tier before rolling, only when one is owed (OS, or a switch after declaring).
      local sel = pbi.cdkpMsOs and pbi.SpecSel and (pbi.SpecSel:GetSpec() or "MS") or nil
      if BA then BA:Begin("roll", { lo = min, hi = max, spec = sel }) end
      if sel and (sel == "OS" or pbi.cdkpDeclared ~= nil) then
        SendBidder("!bid " .. sel:lower())
        pbi.cdkpDeclared = sel
      end
      RandomRoll(min, max);
    end))
  end
  RefreshSpecRow(core.BidInterface)   -- AD-73: visibility, growth, lock and note follow the auction just set

  if not core.DB.modes.BroadcastBids or core.BidInProgress then
    core.BidInterface:SetHeight(BIDINT_HEIGHT(true));
    core.BidInterface.bidTable:Hide();
  else
    core.BidInterface:SetHeight(BIDINT_HEIGHT(false));
    core.BidInterface.bidTable:Show();
  end
  PaintStanding(core.BidInterface)             -- AD-98: a new count or a hidden Bids card
  W.RepaintWindowTeam(core.BidInterface)       -- AD-42 §4.1 (36F): the auction's team may have changed while open
end

function CommDKP:Bids_Set(entry)
  Bids_Submitted = entry;
  
  local pass, err = pcall(CommDKP_BidInterface_Update)

  if not pass then
    print(err)
    local ui = CommDKP:GetMainWindow(); if ui then ui:SetShown(false) end
    StaticPopupDialogs["SUGGEST_RELOAD"] = {
      text = "|CFFFF0000"..L["WARNING"].."|r: "..L["MUSTRELOADUI"],
      button1 = L["YES"],
      button2 = L["NO"],
      OnAccept = function()
        ReloadUI();
      end,
      timeout = 0,
      whileDead = true,
      hideOnEscape = true,
      preferredIndex = 3,
    }
    CommDKP:ShowPopupOverFloaters("SUGGEST_RELOAD", core.BidInterface)
  end
end

function CommDKP:BidInterface_Create()
  -- UX §12.4.2 / AD-16.4: "window" chrome (400 x 556 / collapsed 328, floater group "bidding"). Current Item card +
  -- Your Bid card + Bids card (only while bid broadcasting is on, as today), all anchored to f.Content (BR-9.4.4).
  local f, content = CommDKP:CreateForeverWindow("CommDKP_BidderWindow", 400, BIDINT_HEIGHT(false),
        L["SUBMITBID"], { group = "bidding" })   -- AD-13.5; Q9 short title
  f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 700, -200);
  f:SetScript("OnDragStop", function()
    f:StopMovingOrSizing();
    local point, _, relativePoint, xOff, yOff = f:GetPoint(1)
    if not core.DB.bidintpos then
      core.DB.bidintpos = {}
    end
    core.DB.bidintpos.point = point;
    core.DB.bidintpos.relativeTo = nil;   -- AD-42 §17 (D-38.16): no frame objects in SavedVariables
    core.DB.bidintpos.relativePoint = relativePoint;
    core.DB.bidintpos.x = xOff;
    core.DB.bidintpos.y = yOff;
  end);
  -- HookScript (not SetScript): SetScript would wipe the floater registry hooks (§10.1.3).
  f:HookScript("OnMouseDown", function(self)
    self:SetFrameLevel(10)
    if core.ModesWindow then core.ModesWindow:SetFrameLevel(6) end
    if CommDKP.UIConfig then CommDKP.UIConfig:SetFrameLevel(2) end
  end)

  f.CurrentItemCard = W.CreateCard(content, L["CARDCURRENTITEM"], 376, 122)
  f.CurrentItemCard:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
  f.YourBidCard = W.CreateCard(content, L["CARDYOURBID"], 376, 124)
  f.YourBidCard:SetPoint("TOPLEFT", f.CurrentItemCard, "BOTTOMLEFT", 0, -8)
  local cur, yb = f.CurrentItemCard.Body, f.YourBidCard.Body

  f.LootTableIcons = {}
  f.LootTableButtons = {}

  -- UX §10.3: parented to f (was UIParent, which leaked a stray frame outliving f's hide/scale). It is only the
  -- centering anchor of row 1; the icons themselves draw on the card body.
  f.lootContainer = CreateFrame("Frame", "CommDKP_LootContainer", f, "BackdropTemplate");

  f.lootContainer:SetPoint("TOP", cur, "TOP", 0, -6);
  f.lootContainer:SetSize(28, 28)

  -- Row 1: boss loot icons at 28 x 28, 6 px apart (clicks/tooltips unchanged)
  for i=1, 10 do
    f.LootTableIcons[i] = cur:CreateTexture(nil, "OVERLAY", nil);
    f.LootTableIcons[i]:SetColorTexture(0, 0, 0, 1)
    f.LootTableIcons[i]:SetSize(28, 28);
    f.LootTableIcons[i]:Hide();
    f.LootTableButtons[i] = CreateFrame("Button", "CommDKPBidderLootTableButton", cur)
    f.LootTableButtons[i]:SetPoint("TOPLEFT", f.LootTableIcons[i], "TOPLEFT", 0, 0);
    f.LootTableButtons[i]:SetSize(28, 28);
    f.LootTableButtons[i]:SetScript("OnEnter", LootBtn_OnEnter)
    f.LootTableButtons[i]:SetScript("OnLeave", LootBtn_OnLeave)
    f.LootTableButtons[i]:Hide()

    if i==1 then
      f.LootTableIcons[i]:SetPoint("LEFT", f.lootContainer, "LEFT", 0, 0);
    else
      f.LootTableIcons[i]:SetPoint("LEFT", f.LootTableIcons[i-1], "RIGHT", 6, 0);
    end
  end

  -- 1 px rule between the loot row and the current item
  f.itemRule = cur:CreateTexture(nil, "BORDER")
  f.itemRule:SetPoint("TOPLEFT", cur, "TOPLEFT", W.PAD, -40)
  f.itemRule:SetPoint("TOPRIGHT", cur, "TOPRIGHT", -W.PAD, -40)
  f.itemRule:SetHeight(1)
  f.itemRule:SetColorTexture(unpack((core.Palette or core.Palettes.Forever).rule))

  -- Row 2: item icon 36 (trimQuiet ring) + the link in quality color, normal case (GameFontNormalLarge) + boss caption
  f.itemIcon = cur:CreateTexture(nil, "ARTWORK", nil);
  f.itemIcon:SetPoint("TOPLEFT", cur, "TOPLEFT", W.PAD, -48);
  f.itemIcon:SetSize(36, 36);
  f.itemIconFrame = CreateFrame("Frame", nil, cur)
  f.itemIconFrame:SetAllPoints(f.itemIcon)
  f.itemIconFrame.Edges = CommDKP:CreatePixelBorder(f.itemIconFrame, (core.Palette or core.Palettes.Forever).trimQuiet)

  f.item = W.CreateText(cur, "title", nil, "LEFT")
  f.item:SetPoint("TOPLEFT", f.itemIcon, "TOPRIGHT", 8, -2);
  f.item:SetPoint("RIGHT", cur, "RIGHT", -W.PAD, 0);
  if f.item.SetWordWrap then f.item:SetWordWrap(false) end

  f.Boss = W.CreateText(cur, "caption", nil, "LEFT", "textMuted")
  f.Boss:SetPoint("TOPLEFT", f.item, "BOTTOMLEFT", 0, -4)

  -- Your Bid card, summary row: Minimum Bid (or Item Cost) + Maximum Bid at x 180 (min-bid modes only, as today)
  f.MinBidHeader = W.CreateText(yb, "label", L["MINIMUMBID"]..":", "LEFT")
  f.MinBidHeader:SetPoint("LEFT", yb, "TOPLEFT", W.PAD, -14);

  f.MinBid = W.CreateText(yb, "body", nil, "LEFT")
  f.MinBid:SetPoint("LEFT", f.MinBidHeader, "RIGHT", 6, 0);

  -- D-39.1 (AD-45 §9.3.3): always created, shown only by UpdateBidderWindow in "min" style.
  f.MaxBidHeader = W.CreateText(yb, "label", L["MAXIMUMBID"]..":", "LEFT")
  f.MaxBidHeader:SetPoint("LEFT", yb, "TOPLEFT", 180, -14);
  f.MaxBidHeader:Hide()

  f.MaxBid = W.CreateText(yb, "body", nil, "LEFT")
  f.MaxBid:SetPoint("LEFT", f.MaxBidHeader, "RIGHT", 6, 0);
  f.MaxBid:Hide()

  -- Action row 1: Bid label + the always-boxed Bid input (76, right-aligned) + +1 / +5 / HALF / MAX (52 each, 6 gap)
  f.BidHeader = W.CreateText(yb, "label", L["BID"], "LEFT")
  f.BidHeader:SetPoint("LEFT", yb, "TOPLEFT", W.PAD, -45);

  f.Bid = CreateFrame("EditBox", nil, yb, "BackdropTemplate")
  f.Bid:SetPoint("TOPLEFT", yb, "TOPLEFT", 40, -34)
  f.Bid:SetAutoFocus(false)
  f.Bid:SetMultiLine(false)
  f.Bid:SetSize(76, W.H)
  f.Bid:SetMaxLetters(8)
  f.Bid:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
    self:ClearFocus()
  end)
  W.StyleEditBox(f.Bid, { numeric = true })
  f.Bid:HookScript("OnTextChanged", function(_, user) if user then TouchBid(f) end end)   -- AD-97 §5.1

  -- The step buttons stay children of f.Bid (they hide with it in Roll / Static modes, as today).
  f.BidPlusOne = CreateFrame("Button", nil, f.Bid, "CommunityDKPButtonTemplate")
  f.BidPlusOne:SetPoint("LEFT", f.Bid, "RIGHT", 8, 0);
  f.BidPlusOne:SetSize(52, W.H)
  f.BidPlusOne:SetText("+1");
  W.StyleButton(f.BidPlusOne)
  f.BidPlusOne:SetScript("OnClick", function()
    f.Bid:SetNumber(f.Bid:GetNumber() + 1);
  end)

  f.BidPlusFive = CreateFrame("Button", nil, f.Bid, "CommunityDKPButtonTemplate")
  f.BidPlusFive:SetPoint("LEFT", f.BidPlusOne, "RIGHT", 6, 0);
  f.BidPlusFive:SetSize(52, W.H)
  f.BidPlusFive:SetText("+5");
  W.StyleButton(f.BidPlusFive)
  f.BidPlusFive:SetScript("OnClick", function()
    f.Bid:SetNumber(f.Bid:GetNumber() + 5);
  end)

  f.BidMax = CreateFrame("Button", nil, f.BidPlusFive, "CommunityDKPButtonTemplate")
  f.BidMax:SetPoint("LEFT", f.BidPlusFive, "RIGHT", 64, 0);
  f.BidMax:SetSize(52, W.H)
  f.BidMax:SetText("MAX");
  W.StyleButton(f.BidMax)
  f.BidMax:SetScript("OnClick", InAuction(function()
    local behavior = core.DB.modes.MaxBehavior
    local itemValue = 0
    if CommDKP.RollRules.BidStyle(core.DB.modes) == "min" then
      local value, text = strsplit(" ", f.MaxBid:GetText())
      itemValue = tonumber(value)
    else
      behavior = "Max DKP"
    end

    local dkp = 0
    local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetPlayerName(), "player")
    if search then
      dkp = CommDKP:GetTable(CommDKP_DKPTable, true)[search[1][1]].dkp;
    end

    if behavior == "Max DKP" or itemValue == 0  then
      f.Bid:SetNumber(dkp);
    elseif behavior == "Max Item Value" then
      f.Bid:SetNumber(itemValue);
    elseif behavior == "Min(Max DKP, Max Item Value)" then
      if dkp < itemValue then
        f.Bid:SetNumber(dkp)
      else
        f.Bid:SetNumber(itemValue);
      end
    else
      f.Bid:SetNumber(dkp);
    end
  end))

  f.BidHalf = CreateFrame("Button", nil, f.BidPlusOne, "CommunityDKPButtonTemplate")
  f.BidHalf:SetPoint("LEFT", f.BidPlusFive, "RIGHT", 6, 0);
  f.BidHalf:SetSize(52, W.H)
  f.BidHalf:SetText("HALF");
  W.StyleButton(f.BidHalf)
  f.BidHalf:SetScript("OnClick", InAuction(function()
    local behavior = core.DB.modes.MaxBehavior
    local itemValue = 0
    if CommDKP.RollRules.BidStyle(core.DB.modes) == "min" then
      local value, text = strsplit(" ", f.MaxBid:GetText())
      itemValue = tonumber(value)
    else
      behavior = "Max DKP"
    end

    local dkp = 0
    local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetPlayerName(), "player")
    if search then
      dkp = CommDKP:GetTable(CommDKP_DKPTable, true)[search[1][1]].dkp;
    end

    if behavior == "Max DKP" or itemValue == 0  then
      f.Bid:SetNumber(dkp/2);
    elseif behavior == "Max Item Value" then
      f.Bid:SetNumber(itemValue/2);
    elseif behavior == "Min(Max DKP, Max Item Value)" then
      if dkp < itemValue then
        f.Bid:SetNumber(dkp/2)
      else
        f.Bid:SetNumber(itemValue/2);
      end
    else
      f.Bid:SetNumber(dkp/2)
    end
  end))

  for _, step in ipairs({ f.BidPlusOne, f.BidPlusFive, f.BidHalf, f.BidMax }) do
    step:HookScript("OnClick", function() TouchBid(f) end)   -- AD-97 §5.1
  end

  -- Action row 2: Submit (primary) · Cancel · Pass, three equal widths on one baseline and style (AC-9.9)
    f.SubmitBid = CreateFrame("Button", nil, yb, "CommunityDKPButtonTemplate")
  f.SubmitBid:SetPoint("TOPLEFT", yb, "TOPLEFT", W.PAD, -64);
  f.SubmitBid:SetSize(110, W.H)
  f.SubmitBid:SetText(L["SUBMITBID"]);
  W.StyleButton(f.SubmitBid, "primary")

  f.CancelBid = CreateFrame("Button", nil, yb, "CommunityDKPButtonTemplate")
  f.CancelBid:SetPoint("LEFT", f.SubmitBid, "RIGHT", 6, 0);
  f.CancelBid:SetSize(110, W.H)
  f.CancelBid:SetText(L["CANCELBID"]);
  W.StyleButton(f.CancelBid)
  f.CancelBid:SetScript("OnClick", CancelBid_OnClick)   -- AD-13.5

  f.Pass = CreateFrame("Button", nil, yb, "CommunityDKPButtonTemplate")
  f.Pass:SetPoint("LEFT", f.CancelBid, "RIGHT", 6, 0);
  f.Pass:SetSize(110, W.H)
  f.Pass:SetText(L["PASS"]);
  W.StyleButton(f.Pass)
  f.Pass:SetScript("OnClick", InAuction(function()
    if ClickLocked(f.Pass) then return end   -- AD-97: locked keeps the window open
    f.Bid:ClearFocus();
    SendBidder("pass")
    if CommDKP.BidAck then CommDKP.BidAck:Pass() end   -- AD-54 A-3: Pass never withdraws at the auctioneer
    core.BidInterface:Hide()
  end))

  -- AD-73 §10.1.1 (U-69.2): MS/OS selector row; hidden (and no growth) unless the auction carries "#S".
  f.SpecRow = CreateFrame("Frame", nil, yb)
  f.SpecRow:SetPoint("TOPLEFT", yb, "TOPLEFT", W.PAD, -64)
  f.SpecRow:SetSize(346, 22)
  f.SpecRow.cdkpNoTint = true
  f.SpecSel = W.CreateSpecSelector(f.SpecRow, L["MSOS_BIDAS"], function() RefreshSpecRow(f) end)
  f.SpecSel:SetPoint("LEFT", f.SpecRow, "LEFT", 0, 0)
  f.SpecSel:SetSpec("MS")
  f.SpecWarnIcon = f.SpecRow:CreateTexture(nil, "OVERLAY")   -- W.GLYPH has no triangle cell: same alert texture Widgets.lua uses
  f.SpecWarnIcon:SetSize(12, 12)
  f.SpecWarnIcon:SetPoint("LEFT", f.SpecRow, "LEFT", 160, 0)
  f.SpecWarnIcon:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
  f.SpecWarnIcon:Hide()
  f.SpecCaption = W.CreateText(f.SpecRow, "caption", nil, "LEFT", "textMuted")
  f.SpecCaption:SetPoint("LEFT", f.SpecRow, "LEFT", 160, 0)
  f.SpecCaption:SetWidth(186)
  if f.SpecCaption.SetWordWrap then f.SpecCaption:SetWordWrap(false) end
  if f.SpecCaption.SetMaxLines then f.SpecCaption:SetMaxLines(1) end
  f.SpecCaption:Hide()   -- Gate 1: hidden by default (no "MS bids outrank OS bids" caption)
  f.SpecRow:Hide()

  -- AD-84 §9.4: `#P` card cells (pooled with the window; shown only in a `#P` auction by PaintPlus1Card)
  f.Plus1Yours = W.CreateText(yb, "label", nil, "LEFT")
  f.Plus1Yours:SetPoint("LEFT", yb, "TOPLEFT", W.PAD, -14)
  f.Plus1Yours:Hide()
  f.Plus1Hint = W.CreateText(yb, "caption", nil, "LEFT", "textMuted")
  f.Plus1Hint:SetPoint("LEFT", f.SubmitBid, "RIGHT", 8, 0)
  f.Plus1Hint:Hide()

  -- AD-54 U-49.1: accepted-bid strip inside the Your Bid card (textures only; hidden until BidAck:Get() has a value)
  local strip = CreateFrame("Frame", nil, yb)
  strip:SetPoint("TOPLEFT", yb, "TOPLEFT", W.PAD, -92)
  strip:SetPoint("TOPRIGHT", yb, "TOPRIGHT", -W.PAD, -92)
  strip:SetHeight(22)
  strip:EnableMouse(false)
  strip.cdkpNoTint = true
  strip.Fill = strip:CreateTexture(nil, "BACKGROUND")
  strip.Fill:SetAllPoints(strip)
  strip.Edges = CommDKP:CreatePixelBorder(strip, { 0.424, 0.796, 0.373, 0.55 })
  strip.Rail = strip:CreateTexture(nil, "ARTWORK")
  strip.Rail:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
  strip.Rail:SetPoint("BOTTOMLEFT", strip, "BOTTOMLEFT", 0, 0)
  strip.Rail:SetWidth(3)
  strip.Rail:SetColorTexture(0.424, 0.796, 0.373, 1)
  strip.Check = strip:CreateTexture(nil, "OVERLAY")
  strip.Check:SetSize(12, 12)
  strip.Check:SetPoint("TOPLEFT", strip, "TOPLEFT", 10, -5)   -- AD-97: fixed from the top, both strip heights
  strip.Check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
  strip.Check:SetVertexColor(0.424, 0.796, 0.373, 1)
  strip.Lead = W.CreateText(strip, "body", nil, "LEFT")
  strip.Lead:SetPoint("LEFT", strip.Check, "RIGHT", 6, 0)
  if strip.Lead.SetWordWrap then strip.Lead:SetWordWrap(false) end
  strip.Amount = W.CreateText(strip, "heading", nil, "LEFT")
  strip.Amount:SetPoint("LEFT", strip.Lead, "RIGHT", 4, 0)
  strip.Amount:SetPoint("RIGHT", strip, "RIGHT", -8, 0)
  if strip.Amount.SetWordWrap then strip.Amount:SetWordWrap(false) end
  strip.Suffix = W.CreateText(strip, "heading", nil, "LEFT")   -- AD-73 §10.1.7: "(MS)" / "(OS)" right of the amount
  strip.Suffix:SetPoint("LEFT", strip.Amount, "RIGHT", 4, 0)
  strip.Suffix:Hide()
  strip.Dots = {}   -- AD-97: pending glyph; textures, not a font glyph
  for i = 1, 3 do
    local dot = strip:CreateTexture(nil, "OVERLAY")
    dot:SetSize(2, 2)
    dot:SetPoint("TOPLEFT", strip, "TOPLEFT", 11 + (i - 1) * 4, -10)
    dot:Hide()
    strip.Dots[i] = dot
  end
  strip.Detail = W.CreateText(strip, "caption", nil, "LEFT", "textMuted")
  strip.Detail:SetPoint("TOPLEFT", strip, "TOPLEFT", 28, -19)
  strip.Detail:SetPoint("TOPRIGHT", strip, "TOPRIGHT", -8, -19)
  if strip.Detail.SetWordWrap then strip.Detail:SetWordWrap(false) end
  strip.Detail:Hide()
  strip:Hide()
  if CommDKP.Theme then CommDKP.Theme:Register(strip, function() PaintBidAck(f) end) end
  f.BidAckStrip = strip

  if core.DB.defaults.AutoOpenBid == nil then
    core.DB.defaults.AutoOpenBid = true
  end

  -- Footer: Auto Open Bid Window at BOTTOMLEFT of the content area
  f.AutoOpenCheckbox = W.CreateCheckbox(content, nil, L["AUTOOPEN"]);
  f.AutoOpenCheckbox:SetChecked(core.DB.defaults.AutoOpenBid)
  f.AutoOpenCheckbox:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 0, 2)
  f.AutoOpenCheckbox:SetScript("OnClick", function(self)
    core.DB.defaults.AutoOpenBid = self:GetChecked()
  end)
  f.AutoOpenCheckbox:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT");
    GameTooltip:SetText(L["AUTOOPEN"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["AUTOOPENTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.AutoOpenCheckbox:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)


  --------------------------------------------------
  -- Bids card (y 262, to -44 from the frame bottom): column strip + faux rows + thin rail
  --------------------------------------------------
  f.BidsCard = W.CreateCard(content, L["BIDS"], 376, 220)
  f.BidsCard:SetPoint("TOPLEFT", f.YourBidCard, "BOTTOMLEFT", 0, -8)
  local bc = f.BidsCard.Body

  f.bidTable = CreateFrame("ScrollFrame", "CommDKP_BiderWindowTable", bc, "FauxScrollFrameTemplate")
  f.bidTable:SetSize(width, height*numrows)


  f.bidTable.ScrollBar = FauxScrollFrame_GetChildFrames(f.bidTable)
  f.bidTable.Rows = {}
  for i=1, numrows do
      f.bidTable.Rows[i] = BidWindowCreateRow(f.bidTable, i)
      if i==1 then
        f.bidTable.Rows[i]:SetPoint("TOPLEFT", f.bidTable, "TOPLEFT", 0, 0)
      else
        f.bidTable.Rows[i]:SetPoint("TOPLEFT", f.bidTable.Rows[i-1], "BOTTOMLEFT")
      end
  end
  f.bidTable:SetScript("OnVerticalScroll", function(self, offset)
    FauxScrollFrame_OnVerticalScroll(self, offset, height, CommDKP_BidInterface_Update)
  end)

  -- The Bids card follows the table's visibility (bid broadcasting on/off, BidInProgress), which the logic drives
  -- through bidTable:Show/Hide/SetShown; bidTable:IsShown() keeps its own meaning.
  local function SyncBidsCard() f.BidsCard:SetShown(f.bidTable:IsShown()) end
  hooksecurefunc(f.bidTable, "Show", SyncBidsCard)
  hooksecurefunc(f.bidTable, "Hide", SyncBidsCard)
  hooksecurefunc(f.bidTable, "SetShown", SyncBidsCard)

  ---------------------------------------
  -- Header Buttons
  ---------------------------------------
  f.headerButtons = {}

  W.CreateTableWell(bc)   -- D-38.11: Community Teams table fill; a body texture, so the strip and rows draw above it
  -- AD-94: cdkpOutsiderLoot is set by Loot Drops when this window was opened from loot an outsider announced
  if CommDKP.GuildWatermark then
    CommDKP.GuildWatermark:Attach(bc, { win = f, card = true, allow = function() return not f.cdkpOutsiderLoot end })
  end
  f:HookScript("OnHide", function() f.cdkpOutsiderLoot = nil end)
  f.BidTable_Headers = W.CreateColumnStrip(bc, 20, "CommDKPBidderTableHeaders")
  f.BidTable_Headers:SetPoint("TOPLEFT", bc, "TOPLEFT", 0, 0)
  f.BidTable_Headers:SetPoint("TOPRIGHT", bc, "TOPRIGHT", 0, 0)
  f.bidTable:SetPoint("TOPLEFT", bc, "TOPLEFT", 4, -22)
  f.BidTable_Headers:Show()
  W.AttachFauxRail(f.bidTable, bc)

  f.headerButtons.player = CreateFrame("Button", "$ParentButtonPlayer", f.BidTable_Headers)
  f.headerButtons.bid = CreateFrame("Button", "$ParentButtonBid", f.BidTable_Headers)
  f.headerButtons.dkp = CreateFrame("Button", "$ParentSuttonDkp", f.BidTable_Headers)

  f.headerButtons.player:SetPoint("LEFT", f.BidTable_Headers, "LEFT", 4, 0)
  f.headerButtons.bid:SetPoint("LEFT", f.headerButtons.player, "RIGHT", 0, 0)
  f.headerButtons.dkp:SetPoint("LEFT", f.headerButtons.bid, "RIGHT", 0, 0)

  f.headerButtons.player.t = W.CreateText(f.headerButtons.player, "label", L["PLAYER"], "LEFT")
  f.headerButtons.player.t:SetPoint("LEFT", f.headerButtons.player, "LEFT", 20, 0);

  f.headerButtons.bid.t = W.CreateText(f.headerButtons.bid, "label", nil, "CENTER")
  f.headerButtons.bid.t:SetPoint("CENTER", f.headerButtons.bid, "CENTER", 0, 0);

  f.SpecHeader = W.CreateText(f.BidTable_Headers, "label", L["MSOS_SPEC"], "CENTER")   -- non-sortable label (UX §3)
  f.SpecHeader:SetPoint("LEFT", f.headerButtons.player, "RIGHT", 0, 0)
  f.SpecHeader:SetWidth(SPEC_COL)
  f.SpecHeader:Hide()

  f.headerButtons.dkp.t = W.CreateText(f.headerButtons.dkp, "label", nil, "CENTER")
  f.headerButtons.dkp.t:SetPoint("CENTER", f.headerButtons.dkp, "CENTER", 0, 0);

  if not core.DB.modes.BroadcastBids then
    f.bidTable:Hide();
    f:SetHeight(BIDINT_HEIGHT(true));
  end;     --hides table if broadcasting is set to false.
  SyncBidsCard()

  f:Hide();

  f:HookScript("OnHide", function ()   -- HookScript: keeps the floater registry hooks (§10.1.3)
    if core.BiddingInProgress then
      CommDKP:Print(L["CLOSEDBIDINPROGRESS"])
    end
    if CommDKP.BidTimer:IsShown() then
      CommDKP.BidTimer.OpenBid:Show()
    end
  end)

  BindRaidContext(f)                           -- AD-42 §6.5 (36F): after the heights above, which carry no extras

  return f;
end
