--[[
	Loot Council response window (AD-86 §4.2, §5.3, §7, CDKP-084 chunk 86O): LC:ShowResponse().
	Reads LC.raider and sends through LC:Respond (Session.lua). No SavedVariables writes, rolls or DKP calls.
	Frames are built on first show. Load order: after Modules/LootCouncil/Session.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local LC = CommDKP.LootCouncil
local W = CommDKP.Widgets

local type, tonumber, pairs, ipairs, pcall, unpack = type, tonumber, pairs, ipairs, pcall, unpack
local ceil = math.ceil

local WIDTH, HEIGHT, ROW_H, CARD_H, INNER_W = 440, 390, 30, 28, 416
local BUTTON_W, BUTTON_H, BUTTON_GAP = 78, 30, 6
local NOTE_CHARS, NOTE_BYTES = 40, 80
local DEFAULT_ICON = 134400
local TIMER_STEP = 0.2

local win, paintPending, infoFrame, infoWaiting

local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

local function C(role)
	local pal = core.Palette or core.Palettes.Forever
	return pal[role] or core.Palettes.Forever[role]
end

local function Colour(fs, role) fs:SetTextColor(unpack(C(role))) end

local function HexRGB(hex)
	return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, 1
end

local function QualityRGB(q)
	local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
	if c and c.r then return c.r, c.g, c.b, 1 end
	return unpack(C("text"))
end

local function CharCount(s)
	return strlenutf8 and strlenutf8(s) or #s
end

local Paint

local function SchedulePaint()
	if paintPending or not (win and win:IsShown()) then return end
	if not (C_Timer and C_Timer.After) then return Paint() end
	paintPending = true
	C_Timer.After(0, function()
		paintPending = false
		if win:IsShown() then Paint() end
	end)
end

-- One GET_ITEM_INFO_RECEIVED registration at a time; the next paint asks again if a name is still missing.
local function WaitForItem(id)
	if id and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
	if infoWaiting then return end
	if not infoFrame then
		infoFrame = CreateFrame("Frame")
		infoFrame:SetScript("OnEvent", function(self)
			self:UnregisterEvent("GET_ITEM_INFO_RECEIVED")
			infoWaiting = false
			SchedulePaint()
		end)
	end
	infoWaiting = pcall(infoFrame.RegisterEvent, infoFrame, "GET_ITEM_INFO_RECEIVED")
end

local function ItemInfo(link)
	local fn = C_Item and C_Item.GetItemInfo
	if not fn then return nil end
	local ok, name, _, quality = pcall(fn, link)
	if not ok then return nil end
	return name, quality
end

-- equipLoc, subType, icon
local function InstantInfo(link)
	local fn = C_Item and C_Item.GetItemInfoInstant
	if not fn then return nil end
	local ok, _, _, subType, equipLoc, icon = pcall(fn, link)
	if not ok then return nil end
	return equipLoc, subType, icon
end

local function ShowTooltip(owner, link, footer)
	if not (GameTooltip and link) then return end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:SetHyperlink(link)
	if footer then GameTooltip:AddLine(W.SafeText(footer), 1, 0.82, 0) end
	GameTooltip:Show()
end

local function HideTooltip()
	if GameTooltip then GameTooltip:Hide() end
end

------------------------------------------------
-- Build
------------------------------------------------
local function BuildHeader(f, content)
	local icon = content:CreateTexture(nil, "ARTWORK")
	icon:SetSize(36, 36)
	icon:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	f.Icon = icon
	local ring = CreateFrame("Frame", nil, content)
	ring:SetAllPoints(icon)
	f.IconEdges = CommDKP:CreatePixelBorder(ring, C("trimQuiet"))

	f.ItemName = W.CreateText(content, "title", nil, "LEFT")
	f.ItemName:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8, -2)
	f.ItemName:SetPoint("RIGHT", content, "RIGHT", 0, 0)
	if f.ItemName.SetWordWrap then f.ItemName:SetWordWrap(false) end

	f.SlotLine = W.CreateText(content, "caption", nil, "LEFT", "textMuted")
	f.SlotLine:SetPoint("TOPLEFT", f.ItemName, "BOTTOMLEFT", 0, -4)

	local hit = CreateFrame("Button", nil, content)
	hit:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	hit:SetSize(INNER_W, 36)
	hit:SetScript("OnEnter", function(self) ShowTooltip(self, f.link) end)
	hit:SetScript("OnLeave", HideTooltip)
	hit:SetScript("OnClick", function()
		if f.link and HandleModifiedItemClick then HandleModifiedItemClick(f.link) end
	end)
end

local function UpdateTimer(f)
	local T = CommDKP.LootDrop and CommDKP.LootDrop.Tracker
	local ra = LC.raider
	local left = ra and ra.phase == "open" and T and T.Remaining and T.Remaining() or nil
	if not left or left <= 0 then
		f.Timer:Hide(); f.TimerText:SetText("")
		return
	end
	if not f.timerTotal or left > f.timerTotal then f.timerTotal = left end
	f.Timer:SetMinMaxValues(0, f.timerTotal)
	f.Timer:SetValue(left)
	f.TimerText:SetText(("%ds"):format(ceil(left)))
	f.Timer:Show()
end

local function BuildTimer(f, content)
	local bar = CreateFrame("StatusBar", nil, content)
	bar:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -44)
	bar:SetSize(INNER_W - 40, 6)
	bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
	bar:SetStatusBarColor(unpack(C("trim")))
	bar:Hide()
	f.Timer = bar
	f.TimerText = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.TimerText:SetPoint("RIGHT", content, "TOPRIGHT", 0, -47)

	local waited = 0
	f:HookScript("OnUpdate", function(self, elapsed)
		waited = waited + (elapsed or 0)
		if waited < TIMER_STEP then return end
		waited = 0
		UpdateTimer(self)
	end)
end

local function Pick(r)
	LC:Respond(r, win.Note:GetText() or "")
end

local function BuildButtons(f, content)
	f.Buttons = {}
	for i, r in ipairs(LC.RESPONSE_ORDER) do
		local b = W.CreateButton(content, LC.ResponseLabel(r), function() Pick(r) end,
			{ width = BUTTON_W, tone = "secondary" })
		b:SetHeight(BUTTON_H)
		b:SetPoint("TOPLEFT", content, "TOPLEFT", (i - 1) * (BUTTON_W + BUTTON_GAP), -74)
		b.Underline = b:CreateTexture(nil, "ARTWORK")
		b.Underline:SetPoint("BOTTOMLEFT", b, "BOTTOMLEFT", 3, 2)
		b.Underline:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", -3, 2)
		b.Underline:SetHeight(2)
		b.Underline:SetColorTexture(HexRGB(LC.RESPONSES[r].color))
		b.Check = b:CreateTexture(nil, "OVERLAY")
		b.Check:SetSize(12, 12)
		b.Check:SetPoint("LEFT", b, "LEFT", 4, 0)
		b.Check:SetTexture(W.TEX.check)
		b.Check:Hide()
		f.Buttons[r] = b
	end
end

local function BuildNote(f, content)
	local label = W.CreateText(content, "label", LK("LC_NOTE", "Note (optional)"), "LEFT")
	label:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -114)
	f.Counter = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.Counter:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -114)

	local eb = CreateFrame("EditBox", nil, content)
	eb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -128)
	eb:SetSize(INNER_W, 22)
	eb:SetAutoFocus(false)
	eb:SetMaxLetters(NOTE_CHARS)
	if eb.SetMaxBytes then eb:SetMaxBytes(NOTE_BYTES + 1) end      -- the limit counts the terminator
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnTextChanged", function(self)
		f.Counter:SetText(("%d / %d"):format(CharCount(self:GetText() or ""), NOTE_CHARS))
	end)
	W.StyleEditBox(eb, { placeholder = LK("LC_NOTE_PH", "e.g. tank alt") })
	f.Note = eb
end

local function EquipRow(f, i)
	local row = f.Rows[i]
	if row then return row end
	row = CreateFrame("Button", nil, f.Card.Body)
	row:SetHeight(ROW_H)
	row:SetPoint("TOPLEFT", f.Card.Body, "TOPLEFT", 0, -(i - 1) * ROW_H)
	row:SetPoint("TOPRIGHT", f.Card.Body, "TOPRIGHT", 0, -(i - 1) * ROW_H)

	row.Label = W.CreateText(row, "caption", nil, "LEFT", "textMuted")
	row.Label:SetPoint("LEFT", row, "LEFT", 8, 0)
	row.Icon = row:CreateTexture(nil, "ARTWORK")
	row.Icon:SetSize(24, 24)
	row.Icon:SetPoint("LEFT", row, "LEFT", 84, 0)
	local box = CreateFrame("Frame", nil, row)
	box:SetAllPoints(row.Icon)
	row.Edges = CommDKP:CreatePixelBorder(box, C("line"))
	row.Dash = W.CreateText(box, "body", LK("LC_NA", "-"), "CENTER", "textMuted")
	row.Dash:SetPoint("CENTER")
	row.Name = W.CreateText(row, "body", nil, "LEFT")
	row.Name:SetPoint("LEFT", row.Icon, "RIGHT", 8, 0)
	row.Name:SetPoint("RIGHT", row, "RIGHT", -8, 0)
	if row.Name.SetWordWrap then row.Name:SetWordWrap(false) end

	row:SetScript("OnEnter", function(self)
		ShowTooltip(self, self.link, LK("LC_TT_EQUIPPED", "Equipped: %s"):format(self.slotLabel or ""))
	end)
	row:SetScript("OnLeave", HideTooltip)
	f.Rows[i] = row
	return row
end

local function BuildAck(f, content)
	local ack = CreateFrame("Frame", nil, content)
	ack:SetSize(300, 26)
	ack:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 0, 0)
	ack.Rail = ack:CreateTexture(nil, "ARTWORK")
	ack.Rail:SetPoint("TOPLEFT"); ack.Rail:SetPoint("BOTTOMLEFT")
	ack.Rail:SetWidth(2)
	ack.Rail:SetColorTexture(unpack(C("positive")))
	ack.Check = ack:CreateTexture(nil, "ARTWORK")
	ack.Check:SetSize(14, 14)
	ack.Check:SetPoint("LEFT", ack, "LEFT", 8, 0)
	ack.Check:SetTexture(W.TEX.check)
	ack.Check:SetVertexColor(unpack(C("positive")))
	ack.Text = W.CreateText(ack, "caption", nil, "LEFT")
	ack.Text:SetPoint("RIGHT", ack, "RIGHT", 0, 0)
	if ack.Text.SetWordWrap then ack.Text:SetWordWrap(false) end
	f.Ack = ack

	local close = W.CreateButton(content, CLOSE or "Close", function() f:Hide() end, { width = 90, tone = "secondary" })
	close:SetHeight(24)
	close:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
end

local function Build()
	local f, content = CommDKP:CreateForeverWindow("CommDKP_LCResponse", WIDTH, HEIGHT,
		LK("LC_RESP_TITLE", "Loot Response"), { style = "window" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
	W.BindWindowTeam(f, function(self) return LC.CtxFor(self) end)
	if CommDKP.GuildWatermark then CommDKP.GuildWatermark:Attach(content, { win = f }) end   -- AD-94

	BuildHeader(f, content)
	BuildTimer(f, content)
	f.Status = W.CreateText(content, "caption", nil, "LEFT")
	f.Status:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -57)
	BuildButtons(f, content)
	BuildNote(f, content)
	f.Card = W.CreateCard(content, LK("LC_EQUIPPED", "Equipped"), INNER_W, CARD_H + ROW_H)
	f.Card:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -160)
	f.Rows = {}
	BuildAck(f, content)
	f:HookScript("OnHide", HideTooltip)
	return f
end

------------------------------------------------
-- Paint
------------------------------------------------
local function PaintItem(f, ra)
	local link = ra.link
	f.link = link
	if not link then return end
	local name, quality = ItemInfo(link)
	if not name then WaitForItem(tonumber(link:match("item:(%d+)"))) end
	local equipLoc, subType, icon = InstantInfo(link)
	f.Icon:SetTexture(ra.icon or icon or DEFAULT_ICON)
	-- a link without item data keeps its own colored text
	f.ItemName:SetText(W.SafeText(name or link))
	if name then
		f.ItemName:SetTextColor(QualityRGB(quality))
		CommDKP:SetPixelBorderColor(f.IconEdges, { QualityRGB(quality) })
	else
		Colour(f.ItemName, "text")
		CommDKP:SetPixelBorderColor(f.IconEdges, C("trimQuiet"))
	end
	local slot = equipLoc and _G[equipLoc]
	if type(slot) ~= "string" then slot = nil end
	if slot and subType and subType ~= "" then slot = slot .. "  ·  " .. subType end
	f.SlotLine:SetText(W.SafeText(slot or subType or ""))
end

local function PaintEquipRow(row, def)
	local tok = LC.Token(def.slot)
	local id = LC.ParseToken(tok)
	row.slotLabel = def.label
	row.link = LC.TokenLink(tok)
	row.Label:SetText(W.SafeText(def.label))
	row.Dash:SetShown(tok == "-")
	if not id then
		row.Icon:SetTexture(nil)
		CommDKP:SetPixelBorderColor(row.Edges, C("line"))
		row.Name:SetText(tok == "0" and LK("LC_EMPTY", "Empty") or "")
		Colour(row.Name, "textDisabled")
		return
	end
	row.Icon:SetTexture(C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id) or DEFAULT_ICON)
	local name, quality = ItemInfo(row.link)
	if not name then WaitForItem(id) end
	row.Name:SetText(W.SafeText(name or "..."))
	row.Name:SetTextColor(QualityRGB(quality))
	CommDKP:SetPixelBorderColor(row.Edges, { QualityRGB(quality) })
end

local function PaintEquipped(f, ra)
	local slots = ra.link and LC.EquipSlots(ra.link) or {}
	local n = #slots
	for i, def in ipairs(slots) do
		local row = EquipRow(f, i)
		PaintEquipRow(row, def)
		row:Show()
	end
	for i = n + 1, #f.Rows do f.Rows[i]:Hide() end
	f.Card:SetNote(n == 0 and LK("LC_NA", "-") or "")
	f.Card:SetHeight(CARD_H + ROW_H * n)
	f:SetHeight(HEIGHT + ROW_H * (n - 1))
end

local function PaintButtons(f, ra)
	local enabled = ra.cid ~= nil and ra.phase == "open" and not ra.timedOut
	for r, b in pairs(f.Buttons) do
		local selected = ra.selected == r
		b:SetEnabled(enabled)
		W.StyleButton(b, selected and "primary" or "secondary")
		b.Check:SetShown(selected)
		b.Underline:SetShown(enabled and not selected)
	end
end

local function PaintStatus(f, ra)
	if ra.phase == "closed" or ra.timedOut then
		f.Status:SetText(W.SafeText(LK("LC_CLOSED", "Closed. Council is voting.")))
		Colour(f.Status, "warning")
	else
		f.Status:SetText(W.SafeText(LK("LC_RESP_HINT", "Council decides. Pick one.")))
		Colour(f.Status, "textMuted")
	end

	-- only the owner's R echo counts as sent
	local ack = f.Ack
	local sent = ra.ack ~= nil
	ack.Rail:SetShown(sent)
	ack.Check:SetShown(sent)
	ack.Text:ClearAllPoints()
	ack.Text:SetPoint("LEFT", ack, "LEFT", sent and 28 or 0, 0)
	ack.Text:SetPoint("RIGHT", ack, "RIGHT", 0, 0)
	if sent then
		local text = LK("LC_SENT", "Sent: %s."):format(LC.ResponseLabel(ra.ack))
		if ra.phase == "open" then text = text .. "  " .. LK("LC_SENT_HINT", "Click another to change.") end
		ack.Text:SetText(W.SafeText(text))
		Colour(ack.Text, "positive")
	else
		ack.Text:SetText(ra.phase == "open" and W.SafeText(LK("LC_RESP_PICK", "Click a response to send.")) or "")
		Colour(ack.Text, "textMuted")
	end
end

function Paint()
	local ra = LC.raider
	if not ra or ra.phase == "ended" then win:Hide(); return end
	if win.raider ~= ra then                                       -- another item: start clean
		win.raider, win.timerTotal = ra, nil
		win.Note:SetText(ra.note or "")
		win.Note:ClearFocus()
		win.Counter:SetText(("%d / %d"):format(CharCount(ra.note or ""), NOTE_CHARS))
		if W.RepaintWindowTeam then W.RepaintWindowTeam(win) end
	end
	PaintItem(win, ra)
	PaintEquipped(win, ra)
	PaintButtons(win, ra)
	PaintStatus(win, ra)
	UpdateTimer(win)
end

function LC:ShowResponse()
	local ra = self.raider
	if not ra or ra.phase == "ended" then return end
	CommDKP:SyncBidInterfaceCtx(ra.ctx)
	win = win or Build()
	if win:IsShown() then
		if CommDKP.FocusWindow then CommDKP:FocusWindow(win) end
	else
		win:Show()                                                 -- the floater registry focuses it
	end
	Paint()
end

LC:OnChange(SchedulePaint)
