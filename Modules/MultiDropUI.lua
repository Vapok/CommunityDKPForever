-- MultiDropUI.lua: the multi-copy "xN" surfaces (CDKP-098, AD-98 §2, §6.3; UX §098.1, §098.3).
-- The xN chip, the Winners panel docked beside the Bidding window and the multi-winner Confirm window
-- (AD-98 §6.5, UX §098.4). Everything shown is read from
-- CommDKP.MultiDrop.state and every edit goes back through it; there is no second copy (AC-98.5). No sends and no
-- saved data (awarding is CommDKP:AwardItems, behind GateCommit). Load order: after Modules/Award.lua. Callers run UI.Refresh() after anything that changes the state.
local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local W = CommDKP.Widgets
local DD = CommDKP.DD
local UI = {}
CommDKP.MultiDropUI = UI

local type, tonumber, tostring, ipairs, unpack = type, tonumber, tostring, ipairs, unpack
local min = math.min
local sort = table.sort

UI.WIDTH, UI.ROW_H, UI.VISIBLE_ROWS, UI.GAP = 320, 30, 5, 4

local CHIP_EDGE = { 1, 0.82, 0, 1 }              -- #FFD100
local CHIP_FILL = { 0.290, 0.227, 0.078, 1 }     -- #4A3A14
local LIST_TOP = 44                              -- rule caption + column headers
local COL = { rank = 10, name = 28, nameW = 150, spec = 184, price = 212, priceW = 52, remove = 270, wide = 262 }

local function MD() return CommDKP.MultiDrop end

local function num(v)
	if issecretvalue and v ~= nil and issecretvalue(v) then return 0 end
	return tonumber(v) or 0
end

local function plain(v)
	if v == nil or (issecretvalue and issecretvalue(v)) then return nil end
	if type(v) ~= "string" or v == "" then return nil end
	return v
end

local function same(a, b) return CommDKP:SamePlayer(a, b) and true or false end

local function tier(spec) return spec == "OS" and "OS" or "MS" end

------------------------------------------------
-- 098.1 The xN chip
------------------------------------------------
local function PaintChip(chip)
	local fill, edge = CHIP_FILL, CHIP_EDGE
	if W.InPRMWindow(chip) and CommDKP.Theme then
		local r, g, b = CommDKP.Theme:Color("prmHi")
		local dr, dg, db = CommDKP.Theme:Color("prmDeep")
		if r and dr then edge, fill = { r, g, b, 1 }, { dr, dg, db, 1 } end
	end
	chip.Fill:SetColorTexture(unpack(fill))
	CommDKP:SetPixelBorderColor(chip.Edges, edge)
	chip.Text:SetTextColor(unpack(edge))
end

-- 26x15 "xN"; chip:SetCount(n) hides it below 2 (x1 is unchanged everywhere).
function UI.CreateChip(parent)
	local chip = CreateFrame("Frame", nil, parent)
	chip:SetSize(26, 15)
	chip:EnableMouse(false)
	chip.cdkpNoTint = true
	chip.Fill = chip:CreateTexture(nil, "BACKGROUND")
	chip.Fill:SetAllPoints()
	chip.Edges = CommDKP:CreatePixelBorder(chip, CHIP_EDGE)
	chip.Text = W.CreateText(chip, "caption", nil, "CENTER")
	chip.Text:SetPoint("CENTER", chip, "CENTER", 0, 0)
	function chip:SetCount(n)
		n = num(n)
		if n < 2 then self:Hide(); return end
		self.Text:SetText(L["MULTI_CHIP"]:format(n))
		PaintChip(self)
		self:Show()
	end
	if CommDKP.Theme and CommDKP.Theme.Register then
		chip.cdkpThemeProxy = { chip = chip }
		CommDKP.Theme:Register(chip.cdkpThemeProxy, function(proxy) PaintChip(proxy.chip) end)
	end
	chip:Hide()
	return chip
end

------------------------------------------------
-- 098.2 / 098.12 `Copies - [n] +` (Bidding window; Loot Council reuses it)
------------------------------------------------
-- onPick(n) asks for a count; the owner clamps it and calls :SetValue(n, enabled, found) with the result.
function UI.CreateStepper(parent, onPick)
	local f = CreateFrame("Frame", nil, parent)
	f:SetSize(122, W.H)
	f.value, f.found, f.on = 1, 1, false
	local function tooltip(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(L["MULTI_COPIES"], 0.25, 0.75, 0.90, 1, true)
		GameTooltip:AddLine(L[f.ttKey or "MULTI_COPIES_TT"]:format(f.found), 1.0, 1.0, 1.0, true)
		GameTooltip:Show()
	end
	local function hide() GameTooltip:Hide() end

	f.Plus = W.CreateButton(f, "+", function() onPick(f.value + 1) end, { width = 20 })
	f.Plus:SetPoint("RIGHT", f, "RIGHT", 0, 0)
	f.Box = CreateFrame("EditBox", nil, f, "BackdropTemplate")
	f.Box:SetSize(30, W.H)
	f.Box:SetPoint("RIGHT", f.Plus, "LEFT", -2, 0)
	f.Box:SetAutoFocus(false)
	f.Box:SetMaxLetters(2)
	f.Box:SetScript("OnEscapePressed", function(self) self:SetText(tostring(f.value)); self:ClearFocus() end)
	f.Box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	f.Box:SetScript("OnEditFocusLost", function(self)
		local v = tonumber(self:GetText())
		if f.on and v and v ~= f.value then onPick(v) else self:SetText(tostring(f.value)) end
	end)
	W.StyleEditBox(f.Box, { numeric = true })
	f.Minus = W.CreateButton(f, "-", function() onPick(f.value - 1) end, { width = 20 })
	f.Minus:SetPoint("RIGHT", f.Box, "LEFT", -2, 0)
	f.Label = W.CreateText(f, "label", L["MULTI_COPIES"], "RIGHT")
	f.Label:SetPoint("RIGHT", f.Minus, "LEFT", -4, 0)
	for _, b in ipairs({ f.Plus, f.Minus, f.Box }) do
		b:HookScript("OnEnter", tooltip)
		b:HookScript("OnLeave", hide)
	end

	function f:SetValue(n, enabled, found)
		self.value, self.found, self.on = n, found or n, enabled and true or false
		self.Box:SetText(tostring(n))
		self.Box:SetEnabled(self.on)
		self.Minus:SetEnabled(self.on and n > 1)
		self.Plus:SetEnabled(self.on and n < MD().LIMIT)
	end
	return f
end

local RED = { 0xE8 / 255, 0x57 / 255, 0x4A / 255, 1 }
local CROSS = "Interface\\RaidFrame\\ReadyCheck-NotReady"

-- 098.12 C: the red "Nothing was awarded" strip (strip.Text). Loot Council's Award window reuses it.
function UI.CreateRefusedStrip(parent, width)
	local strip = CreateFrame("Frame", nil, parent)
	strip:SetSize(width, 34)
	strip.cdkpNoTint = true
	strip.Fill = strip:CreateTexture(nil, "BACKGROUND")
	strip.Fill:SetAllPoints()
	strip.Fill:SetColorTexture(RED[1], RED[2], RED[3], 0.10)
	strip.Edges = CommDKP:CreatePixelBorder(strip, { RED[1], RED[2], RED[3], 0.55 })
	strip.Glyph = strip:CreateTexture(nil, "ARTWORK")
	strip.Glyph:SetSize(14, 14)
	strip.Glyph:SetPoint("LEFT", strip, "LEFT", 8, 0)
	strip.Glyph:SetTexture(CROSS)
	strip.Text = W.CreateText(strip, "caption", nil, "LEFT")
	strip.Text:SetPoint("LEFT", strip, "LEFT", 28, 0)
	strip.Text:SetPoint("RIGHT", strip, "RIGHT", -8, 0)
	strip.Text:SetTextColor(unpack(RED))
	if strip.Text.SetWordWrap then strip.Text:SetWordWrap(true) end
	if strip.Text.SetMaxLines then strip.Text:SetMaxLines(2) end
	strip:Hide()
	return strip
end

------------------------------------------------
-- Inputs shared with the Bidding window and the Confirm window
------------------------------------------------
local function DKPRow(name)
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true)
	return CommDKP:Index_FindRow(rows, "player", name) or CommDKP:Index_FindRowCI(rows, "player", name)
end

-- The options MD.Update takes. A percent Item Cost is not a DKP amount, so no balance check is offered for it.
function UI.Options(minBid, maxBid, cost)
	local m = core.DB.modes
	local o = MD().Options(m, minBid, cost)
	o.maxBid = num(maxBid)
	if CommDKP.RollRules.IsPlusOne(m) then o.msos = true end  -- AD-84: MS/OS is forced on in `MS > OS +1`
	if not (o.style ~= "min" and m.costvalue == "Percent") then
		o.balance = function(player)
			local row = DKPRow(player)
			return row and tonumber(row.dkp) or nil
		end
	end
	return o
end

-- The "+1 Counts" value of a slot: the officer's tick, else on, except OS while OS is not tracked.
function UI.Counted(slot)
	local P1 = core.AuctionPlus1
	local track = P1 and P1.track
	if not P1 then track = CommDKP.RollRules.TrackOS(core.DB.modes) end
	if tier(slot.spec) == "OS" and not track then return false end
	if slot.counted ~= nil then return slot.counted end
	return true
end

-- MS > OS +1: the "+a to +b" of copy k; earlier counted copies of the same player and tier count first.
function UI.PlusOneStep(s, k)
	local P1 = CommDKP.PlusOne
	local slot = s.slots[k]
	if not slot then return nil end
	local key = core.AuctionPlus1 and core.AuctionPlus1.key or P1.TeamKey(s.ctx)
	local a = P1.Count(key, slot.player, tier(slot.spec))
	for i = 1, k - 1 do
		local x = s.slots[i]
		if x and same(x.player, slot.player) and tier(x.spec) == tier(slot.spec) and UI.Counted(x) then a = a + 1 end
	end
	return a, UI.Counted(slot) and a + 1 or a
end

local function GroupNames()
	local out = {}
	local function add(n)
		n = plain(n)
		if not n then return end
		out[#out + 1] = plain(CommDKP:StripRealm(n)) or n
	end
	if IsInRaid and IsInRaid() then
		for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do add((GetRaidRosterInfo(i))) end
	elseif IsInGroup and IsInGroup() then
		add(CommDKP:GetPlayerName())
		for i = 1, 4 do
			local u = "party" .. i
			if UnitExists and UnitExists(u) then add(CommDKP:GetUnitFullName(u)) end
		end
	end
	sort(out)
	return out
end

-- Winner choices for slot k: tied players first on a tied slot, then bidders in rank order, then the rest of the group.
function UI.PickList(k)
	local s = MD().state
	local out = {}
	if not s then return out end
	local function add(name)
		if not plain(name) then return end
		for _, x in ipairs(out) do
			if same(x, name) then return end
		end
		out[#out + 1] = name
	end
	if s.tie and k >= s.tie.from and k <= s.tie.to and not s.slots[k] then
		for _, name in ipairs(s.tie.names) do add(name) end
	end
	for _, e in ipairs(s.ranked) do add(e.player) end
	for _, name in ipairs(GroupNames()) do add(name) end
	return out
end

local function ClassName(name)
	return "|c" .. CommDKP:ClassHexFor(name) .. W.StripEscapes(name) .. "|r"
end

------------------------------------------------
-- Panel texts
------------------------------------------------
local RULES = { lowest = "MULTI_RULE_LOWEST", losing = "MULTI_RULE_LOSING", next = "MULTI_RULE_NEXT",
	own = "MULTI_RULE_OWN" }

-- "Second Bidder or Min" with no losing bid left: every winner is at the minimum.
local function AtMinimum(s, o)
	if not o.orMin or (o.price ~= "losing" and o.price ~= "next") or #s.ranked > s.n then return false end
	local any = false
	for k = 1, s.n do
		local slot = s.slots[k]
		if slot then
			if num(slot.price) ~= num(o.minBid) then return false end
			any = true
		end
	end
	return any
end

function UI.RuleText(s)
	local m, o = core.DB.modes, s.opts
	if CommDKP.RollRules.IsNonDKP(m) then return L["MULTI_RULE_PLUS1"] end
	if o.style == "roll" then return L["MULTI_RULE_ROLL"] end
	if o.style ~= "min" then return L["MULTI_RULE_STATIC"] end
	if AtMinimum(s, o) then return L["MULTI_RULE_ORMIN"] end
	local text = L[RULES[o.price] or "MULTI_RULE_LOWEST"]
	if o.msos and o.price ~= "own" and o.tier == "tier" then text = L["MULTI_RULE_BYTIER"]:format(text) end
	return text
end

function UI.WarningTexts(s)
	local out, tied = {}, 0
	for _, w in ipairs(MD().Warnings(s)) do
		if w.code == "tie" then
			tied = tied + 1
			out[#out + 1] = L["MULTI_WARN_TIE"]:format(w.slot)
		elseif w.code == "empty" then
			local n = w.count - tied                      -- a tied slot already has its own line
			if n > 0 then out[#out + 1] = L[n == 1 and "MULTI_WARN_EMPTY_1" or "MULTI_WARN_EMPTY_N"]:format(n) end
		elseif w.code == "aboveMax" then
			out[#out + 1] = L["MULTI_WARN_ABOVEMAX"]:format(w.slot, tostring(w.price), tostring(w.limit))
		elseif w.code == "belowMin" then
			out[#out + 1] = L["MULTI_WARN_BELOWMIN"]:format(w.slot, tostring(w.price), tostring(w.limit))
		elseif w.code == "aboveBalance" then
			out[#out + 1] = L["MULTI_WARN_BALANCE"]:format(W.StripEscapes(w.player), tostring(w.price), tostring(w.limit))
		elseif w.code == "osOverMs" then
			out[#out + 1] = L["MULTI_WARN_OS"]:format(W.StripEscapes(w.player), W.StripEscapes(w.other))
		elseif w.code == "dup" then
			out[#out + 1] = L["MULTI_WARN_DUP"]:format(W.StripEscapes(w.player), w.count)
		end
	end
	return out
end

function UI.TotalText(s)
	local filled, total = 0, 0
	for k = 1, s.n do
		local slot = s.slots[k]
		if slot then filled, total = filled + 1, total + num(slot.price) end
	end
	if s.opts.dkp == false then return L["MULTI_TOTAL_NODKP"]:format(filled, s.n) end
	local sum = tostring(total)
	if s.opts.style ~= "min" and core.DB.modes.costvalue == "Percent" then sum = sum .. "%" end
	return L["MULTI_TOTAL"]:format(filled, s.n, sum)
end

local function EmptyText(s, k)
	if s.tie and k >= s.tie.from and k <= s.tie.to then
		return L["MULTI_PICK_TIE"]:format(tostring(s.tie.value)), true
	end
	if #s.ranked == 0 then return L["MULTI_PICK"] end
	for _, e in ipairs(s.ranked) do
		local won = false
		for i = 1, s.n do
			if s.slots[i] and same(s.slots[i].player, e.player) then won = true break end
		end
		if not won then return L["MULTI_PICK"] end
	end
	return L["MULTI_PICK_NOBID"]
end

------------------------------------------------
-- 098.3 Winners panel
------------------------------------------------
local function CreateRow(panel, k)
	local row = CreateFrame("Frame", nil, panel.List.ScrollChild)
	row:SetSize(COL.remove + 20, UI.ROW_H)
	row:SetPoint("TOPLEFT", panel.List.ScrollChild, "TOPLEFT", 0, -(k - 1) * UI.ROW_H)

	row.Rank = W.CreateText(row, "label", tostring(k), "LEFT", "gold")
	row.Rank:SetPoint("LEFT", row, "LEFT", COL.rank, 0)

	row.Name = DD:Create_UIDropDownMenu(nil, row)
	row.Name:SetPoint("LEFT", row, "LEFT", COL.name, 0)
	DD:UIDropDownMenu_Initialize(row.Name, function()
		for _, name in ipairs(UI.PickList(k)) do
			local info = DD:UIDropDownMenu_CreateInfo()
			local slot = MD().state and MD().state.slots[k]
			info.text, info.arg1 = ClassName(name), name
			info.checked = slot and same(slot.player, name) or false
			info.func = function(_, picked)
				MD().SetPlayer(k, picked)
				DD:CloseDropDownMenus()
				UI.Refresh()
			end
			DD:UIDropDownMenu_AddButton(info)
		end
	end)

	row.Spec = CreateFrame("Button", nil, row)
	row.Spec:SetSize(22, 14)
	row.Spec:SetPoint("LEFT", row, "LEFT", COL.spec, 0)
	row.Spec.Chip = W.CreateSpecChip(row.Spec, 22, 14)
	row.Spec.Chip:SetPoint("CENTER")
	row.Spec:SetScript("OnClick", function()
		local s = MD().state
		local slot = s and s.slots[k]
		if not slot then return end
		MD().SetSpec(k, slot.spec == "MS" and "OS" or "MS")
		UI.Refresh()
	end)

	row.Price = CreateFrame("EditBox", nil, row, "BackdropTemplate")
	row.Price:SetPoint("LEFT", row, "LEFT", COL.price, 0)
	row.Price:SetSize(COL.priceW, W.H)
	row.Price:SetAutoFocus(false)
	row.Price:SetMaxLetters(8)
	row.Price:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	row.Price:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	row.Price:SetScript("OnTextChanged", function(self, userInput)
		if not userInput then return end
		MD().SetPrice(k, self:GetText())
		UI.Refresh(self)                                        -- never rewrite the box being typed in
	end)
	W.StyleEditBox(row.Price, { align = "RIGHT" })

	row.Plus1 = W.CreateText(row, "body", nil, "RIGHT")
	row.Plus1:SetPoint("RIGHT", row, "LEFT", COL.price + COL.priceW, 0)

	row.Remove = W.CreateButton(row, "x", function()
		MD().Remove(k)
		UI.Refresh()
	end, { width = 20 })
	row.Remove:SetPoint("LEFT", row, "LEFT", COL.remove, 0)
	return row
end

local function FlipsLeft(bw)
	local right = bw.GetRight and bw:GetRight()
	if not right then return false end
	local scale = (bw.GetEffectiveScale and bw:GetEffectiveScale()) or 1
	local screen = (UIParent:GetWidth() or 0) * ((UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()) or 1)
	return screen > 0 and (right + UI.GAP + UI.WIDTH) * scale > screen
end

-- UX §098.3 / AD-98 §6.4: the Zero Sum bank sits on the panel's outer edge while the panel is shown, unless the
-- officer has moved it, and returns to the window afterwards. Only a bank this file moved is moved back.
local function DockBank(panel)
	local bank = core.ZeroSumBank
	if not bank or bank.userMoved then return end
	if panel then
		bank:ClearAllPoints()
		if panel.cdkpLeft then
			bank:SetPoint("TOPRIGHT", panel, "TOPLEFT", -UI.GAP, 0)
		else
			bank:SetPoint("TOPLEFT", panel, "TOPRIGHT", UI.GAP, 0)
		end
		bank.cdkpPanelDock = true
	elseif bank.cdkpPanelDock then
		bank:ClearAllPoints()
		bank:SetPoint("TOPLEFT", core.BiddingWindow, "TOPRIGHT", UI.GAP, 0)
		bank.cdkpPanelDock = nil
	end
end

function UI.Dock()
	local panel, bw = UI.panel, core.BiddingWindow
	if not (panel and bw and panel:IsShown()) then return end
	panel.cdkpLeft = FlipsLeft(bw)
	panel:ClearAllPoints()
	if panel.cdkpLeft then
		panel:SetPoint("TOPRIGHT", bw, "TOPLEFT", -UI.GAP, 0)
	else
		panel:SetPoint("TOPLEFT", bw, "TOPRIGHT", UI.GAP, 0)
	end
	DockBank(panel)
end

local function CreatePanel(bw)
	local panel = W.CreateCard(bw, L["MULTI_WINNERS"], UI.WIDTH, 200, { footer = 30 })
	panel:Hide()
	panel:EnableMouse(true)
	local header, body, footer = panel.Header, panel.Body, panel.Footer

	panel.Chip = UI.CreateChip(header)
	panel.Chip:SetPoint("LEFT", header.Title, "RIGHT", 8, 0)
	panel.Edited = W.CreateText(header, "caption", L["MULTI_EDITED"], "LEFT", "warning")
	panel.Edited:SetPoint("LEFT", panel.Chip, "RIGHT", 8, 0)
	panel.Reset = W.CreateButton(header, L["MULTI_RESET"], function()
		MD().Reset()
		UI.Refresh()
	end)
	panel.Reset:SetHeight(18)
	panel.Reset:SetPoint("RIGHT", header, "RIGHT", -4, 0)

	panel.Rule = W.CreateText(body, "caption", nil, "LEFT", "textMuted")
	panel.Rule:SetPoint("TOPLEFT", body, "TOPLEFT", COL.rank, -8)
	local function column(key, x)
		local fs = W.CreateText(body, "label", L[key], "LEFT")
		fs:SetPoint("TOPLEFT", body, "TOPLEFT", x, -26)
		return fs
	end
	panel.PlayerHeader = column("PLAYER", COL.name)
	panel.SpecHeader = column("SPEC", COL.spec)
	panel.PriceHeader = column("DKPPRICE", COL.price)

	panel.List = W.CreateScrollRegion(body, { step = UI.ROW_H, fades = false })
	panel.List:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -LIST_TOP)

	panel.rows, panel.notes = {}, {}
	panel.Stale = W.CreateText(body, "caption", L["MULTI_STALE"], "LEFT", "textMuted")

	panel.Total = W.CreateText(footer, "body", nil, "LEFT")
	panel.Total:SetPoint("TOPLEFT", footer, "TOPLEFT", COL.rank, -9)
	panel.BankNote = W.CreateText(footer, "caption", L["MULTI_ZEROSUM_NOTE"], "LEFT", "textMuted")
	panel.BankNote:SetPoint("TOPLEFT", footer, "TOPLEFT", COL.rank, -27)

	panel:SetScript("OnShow", function() UI.Dock() end)
	panel:SetScript("OnHide", function() DockBank(nil) end)
	bw:HookScript("OnDragStop", function() UI.Dock() end)
	return panel
end

local function PaintRow(panel, s, k, typing)
	local row = panel.rows[k]
	if not row then
		row = CreateRow(panel, k)
		panel.rows[k] = row
	end
	local slot, o = s.slots[k], s.opts
	local nodkp = o.dkp == false
	row:Show()
	if slot then
		row.Name:SetWidth(COL.nameW)
		row.Name:SetText(ClassName(slot.player))
	else
		local text, tied = EmptyText(s, k)
		row.Name:SetWidth(COL.wide)
		row.Name:SetText(tied and ("|cfff0a23b" .. text .. "|r") or text)
	end
	row.Spec:SetShown(slot and o.msos and true or false)
	W.PaintSpecChip(row.Spec.Chip, slot and o.msos and slot.spec or nil)
	row.Price:SetShown(slot and not nodkp and true or false)
	if slot and not nodkp and row.Price ~= typing then row.Price:SetText(tostring(num(slot.price))) end
	local step
	if slot and CommDKP.RollRules.IsPlusOne(core.DB.modes) then
		local a, b = UI.PlusOneStep(s, k)
		step = L["MULTI_PLUS1_STEP"]:format(a, b)
	end
	row.Plus1:SetText(step or "")
	row.Plus1:SetShown(step ~= nil)
	row.Remove:SetShown(slot and true or false)
end

local function Paint(panel, s, typing)
	panel.Chip:SetCount(s.n)
	panel.Edited:SetShown(s.edited)
	panel.Reset:SetShown(s.edited)
	panel.Rule:SetText(UI.RuleText(s))
	panel.SpecHeader:SetShown(s.opts.msos and true or false)
	panel.PriceHeader:SetShown(s.opts.dkp ~= false)

	for k = 1, s.n do PaintRow(panel, s, k, typing) end
	for k = s.n + 1, #panel.rows do panel.rows[k]:Hide() end
	local listH = min(s.n, UI.VISIBLE_ROWS) * UI.ROW_H
	local innerW = UI.WIDTH - 6
	panel.List:SetSize(s.n > UI.VISIBLE_ROWS and innerW - 12 or innerW, listH)
	panel.List.ScrollChild:SetSize(COL.remove + 20, s.n * UI.ROW_H)
	panel.List:UpdateRail()

	local y = LIST_TOP + listH + 4
	local texts = UI.WarningTexts(s)
	for i, text in ipairs(texts) do
		local note = panel.notes[i]
		if not note then
			note = W.CreateWarnNote(panel.Body, "")
			panel.notes[i] = note
		end
		note:ClearAllPoints()
		note:SetPoint("TOPLEFT", panel.Body, "TOPLEFT", 6, -y)
		note:SetWidth(innerW - 12)
		note.Text:SetText(text)
		note:Fit()
		note:Show()
		y = y + note:GetHeight() + 4
	end
	for i = #texts + 1, #panel.notes do panel.notes[i]:Hide() end

	panel.Stale:SetShown(s.stale)
	if s.stale then
		panel.Stale:ClearAllPoints()
		panel.Stale:SetPoint("TOPLEFT", panel.Body, "TOPLEFT", COL.rank, -y - 2)
		y = y + 18
	end

	panel.Total:SetText(UI.TotalText(s))
	local bank = core.DB.modes.mode == "Zero Sum"
	panel.BankNote:SetShown(bank)
	local footH = bank and 44 or 30
	panel.Footer:SetHeight(footH)
	panel:SetHeight(3 + W.CARD_HDR + y + 4 + footH + 3)
end

------------------------------------------------
-- 098.4 Multi-winner Confirm (AD-98 §6.5)
------------------------------------------------
local CF = { W = 460, CARD = 444, ROW_H = 28, ROWS_Y = 66, COL_W = 132,
	name = 28, nameW = 146, spec = 180, count = 252, price = 62 }

-- Filled slots in rank order: { k = slot index, slot }.
local function Filled(s)
	local out = {}
	for k = 1, s.n do
		if s.slots[k] then out[#out + 1] = { k = k, slot = s.slots[k] } end
	end
	return out
end

-- Everything an edit can change. A refusal stays on screen only while this is unchanged.
local function Signature(s)
	local parts = {}
	for k = 1, s.n do
		local x = s.slots[k]
		parts[k] = x and (x.player .. "\1" .. tostring(x.price) .. "\1" .. tostring(x.spec) .. "\1" .. tostring(x.counted)) or "-"
	end
	return table.concat(parts, "\2")
end

local function Winners(s)
	local parts = {}
	for k = 1, s.n do parts[k] = s.slots[k] and s.slots[k].player or "-" end
	return table.concat(parts, "\2")
end

local function PriceTotal(s, list)
	local total = 0
	for _, it in ipairs(list) do total = total + num(it.slot.price) end
	local sum = tostring(total)
	if s.opts.style ~= "min" and core.DB.modes.costvalue == "Percent" then sum = sum .. "%" end
	return sum
end

local function ConfirmRow(f, i)
	local body = f.AwardCard.Body
	local row = CreateFrame("Frame", nil, body)
	row:SetSize(CF.CARD - 6, CF.ROW_H)
	row:SetPoint("TOPLEFT", body, "TOPLEFT", 0, -(CF.ROWS_Y + (i - 1) * CF.ROW_H))

	row.Rank = W.CreateText(row, "label", nil, "LEFT", "gold")
	row.Rank:SetPoint("LEFT", row, "LEFT", W.PAD, 0)
	row.Name = W.CreateText(row, "body", nil, "LEFT")
	row.Name:SetPoint("LEFT", row, "LEFT", CF.name, 0)
	row.Name:SetWidth(CF.nameW)
	if row.Name.SetWordWrap then row.Name:SetWordWrap(false) end

	row.Spec = W.CreateSpecSelector(row, nil, function(spec)
		MD().SetSpec(row.slot, spec)
		UI.Refresh()
	end)
	row.Spec:SetPoint("LEFT", row, "LEFT", CF.spec, 0)

	row.Count = W.CreateCheckbox(row, nil, "", function(self)
		MD().SetCounted(row.slot, self:GetChecked())
		UI.Refresh()
	end)
	row.Count:SetPoint("LEFT", row, "LEFT", CF.count, 0)
	row.Step = W.CreateText(row, "body", nil, "LEFT")
	row.Step:SetPoint("LEFT", row, "LEFT", CF.count + 22, 0)

	row.Price = CreateFrame("EditBox", nil, row, "BackdropTemplate")
	row.Price:SetPoint("RIGHT", row, "RIGHT", -W.PAD, 0)
	row.Price:SetSize(CF.price, W.H)
	row.Price:SetAutoFocus(false)
	row.Price:SetMaxLetters(8)
	row.Price:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	row.Price:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	row.Price:SetScript("OnTextChanged", function(self, userInput)
		if not userInput then return end
		MD().SetPrice(row.slot, self:GetText())
		UI.Refresh(self)
	end)
	W.StyleEditBox(row.Price, { align = "RIGHT" })
	return row
end

-- One "Give %s %d copies anyway" tick per duplicate winner; the gate opens when all are ticked.
local function DupCheck(f, i)
	local cb = W.CreateCheckbox(f.AwardCard.Body, nil, "", function(self)
		local s = MD().state
		if not s then return end
		f.cdkpTicks[self.player] = self:GetChecked() and true or nil
		local all = true
		for _, d in ipairs(MD().Duplicates(s)) do
			if not f.cdkpTicks[d.player] then all = false end
		end
		s.anyway, f.cdkpRefused = all, nil
		UI.Refresh()
	end)
	f.DupChecks[i] = cb
	return cb
end

local function PaintConfirm(f, typing)
	local s = MD().state
	local list = Filled(s)
	local plus1, dkp = f.cdkpPlus1, s.opts.dkp ~= false
	local msos = (s.opts.msos or plus1) and true or false

	-- AD-98 §6.3: `anyway` (and with it the ticks) is cleared whenever the winners change
	local who = Winners(s)
	if who ~= f.cdkpWinners then f.cdkpWinners, f.cdkpTicks = who, {} end

	f.AwardCard:SetNote(L["MULTI_CONFIRM_COPIES"]:format(s.n))
	f.Chip:SetCount(s.n)
	f.SpecHeader:SetShown(msos)
	f.CountHeader:SetShown(plus1)
	f.PriceHeader:SetShown(dkp)

	for i, it in ipairs(list) do
		local row = f.rows[i]
		if not row then
			row = ConfirmRow(f, i)
			f.rows[i] = row
		end
		local slot = it.slot
		row.slot = it.k
		row:Show()
		row.Rank:SetText(tostring(it.k))
		row.Name:SetText(ClassName(slot.player))
		row.Spec:SetShown(msos)
		row.Spec:SetSpec(slot.spec or "MS")
		row.Count:SetShown(plus1)
		row.Step:SetShown(plus1)
		if plus1 then
			local free = tier(slot.spec) == "OS" and not f.cdkpTrack     -- O-81.4: no OS counter exists
			row.Count:SetChecked(UI.Counted(slot))
			if free then row.Count:Disable() else row.Count:Enable() end
			row.Step:SetText(L["MULTI_PLUS1_STEP"]:format(UI.PlusOneStep(s, it.k)))
		end
		row.Price:SetShown(dkp)
		if dkp and row.Price ~= typing then row.Price:SetText(tostring(num(slot.price))) end
	end
	for i = #list + 1, #f.rows do f.rows[i]:Hide() end
	local y = CF.ROWS_Y + #list * CF.ROW_H + 4
	local function place(region, height)
		region:ClearAllPoints()
		region:SetPoint("TOPLEFT", f.AwardCard.Body, "TOPLEFT", W.PAD, -y)
		y = y + height
	end

	local short = s.n - #list
	f.ShortNote:SetShown(short > 0)
	if short > 0 then
		f.ShortNote:SetText(L[short == 1 and "MULTI_UNAWARDED_NOTE_1" or "MULTI_UNAWARDED_NOTE_N"]:format(short))
		place(f.ShortNote, 18)
	end

	local dups = s.opts.dup and {} or MD().Duplicates(s)
	f.DupNote:SetShown(#dups > 0)
	if #dups > 0 then place(f.DupNote, 18) end
	local gated = false
	for i, d in ipairs(dups) do
		local cb = f.DupChecks[i] or DupCheck(f, i)
		local ticked = (s.anyway or f.cdkpTicks[d.player]) and true or false
		cb.player = d.player
		if ticked then f.cdkpTicks[d.player] = true else gated = true end
		cb.Text:SetText(L["MULTI_DUP_ANYWAY"]:format(W.StripEscapes(d.player), d.count))
		cb:SetChecked(ticked)
		place(cb, 22)
		cb:Show()
	end
	for i = #dups + 1, #f.DupChecks do f.DupChecks[i]:Hide() end

	f.StaleNote:SetShown(s.changed and true or false)
	if s.changed then place(f.StaleNote, 18) end

	local cardH = 3 + W.CARD_HDR + y + 4 + 3
	f.AwardCard:SetHeight(cardH)

	-- under the cards: refusal strip, total, buttons
	local below = cardH + 8 + f.DetailsCard:GetHeight() + 8
	local refused = f.cdkpRefused
	if refused and refused.sig ~= Signature(s) then refused, f.cdkpRefused = nil, nil end
	f.Refused:SetShown(refused ~= nil)
	if refused then
		f.Refused.Text:SetText(L["MULTI_REFUSED"]:format(refused.text))
		f.Refused:ClearAllPoints()
		f.Refused:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, -below)
		below = below + f.Refused:GetHeight() + 6
	end

	local setPrice = f.cdkpSetPrice
	local n, key = #list, "MULTI_CONFIRM_TOTAL"
	if n < s.n then key = key .. "_SHORT" end
	if not dkp then key = key .. "_NODKP" end
	if n < s.n then
		f.Total:SetText(L[key]:format(n, s.n, PriceTotal(s, list)))
	else
		f.Total:SetText(L[key]:format(n, PriceTotal(s, list)))
	end
	-- with Set Price the three buttons fill the row, so the total takes its own line
	f.Total:ClearAllPoints()
	f.Total:SetPoint("TOPLEFT", f.Content, "TOPLEFT", W.PAD, -(below + (setPrice and 0 or 5)))
	if setPrice then below = below + 20 end

	f.yesButton:ClearAllPoints()
	if setPrice then
		f.yesButton:SetPoint("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 0, 0)
	else
		f.yesButton:SetPoint("BOTTOMRIGHT", f.noButton, "BOTTOMLEFT", -8, 0)
	end
	f.yesButton:SetEnabled(n > 0 and not gated)
	f.setPriceButton:SetShown(setPrice)
	local equalPrices = n > 0
	for _, it in ipairs(list) do
		if num(it.slot.price) ~= num(list[1].slot.price) then equalPrices = false end
	end
	f.setPriceButton:SetEnabled(equalPrices)

	local h = 34 + below + W.H + (f.cdkpGrowH or 0)             -- 26 above and 8 below Content
	if f:GetHeight() ~= h then
		local left, top = f:GetLeft(), f:GetTop()
		if left and top then f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top) end
		f:SetHeight(h)
	end
end

-- The award as clicked (AD-40 §7.3): later edits never change a commit that is waiting at the gate.
local function Snapshot(f, s)
	local msos = s.opts.msos or f.cdkpPlus1
	local copies = {}
	for _, it in ipairs(Filled(s)) do
		local slot = it.slot
		local c = { player = slot.player, price = slot.price, spec = msos and (slot.spec or "MS") or nil }
		if f.cdkpPlus1 then c.p1c, c.price = UI.Counted(slot) and 1 or 0, 0 end
		copies[#copies + 1] = c
	end
	return { gen = s.gen, loot = f.cdkpLoot, boss = f.cdkpBoss, zone = f.cdkpZone,
		ctx = s.ctx or core.AuctionCtx, copies = copies }
end

local function OnConfirm(f)
	PlaySound(851)
	local s = MD().state
	if not s or s.gen ~= f.cdkpGen then f:Hide(); return end
	if not s.opts.dup and not s.anyway and #MD().Duplicates(s) > 0 then return end
	local batch = Snapshot(f, s)
	if #batch.copies == 0 then return end
	f.cdkpRefused = nil
	PaintConfirm(f)
	CommDKP:GateCommit{
		action = "loot.award",
		owner = f,
		describe = ("award %d copies of %s"):format(#batch.copies, tostring(batch.loot)),
		commit = function()
			local ok, _, text = CommDKP:AwardItems(batch)
			if ok then
				f:Hide()
			elseif MD().state then
				f.cdkpRefused = { text = text, sig = Signature(MD().state) }
			end
			UI.Refresh()
		end,
	}
end

local function CreateConfirm()
	local f, content = CommDKP:CreateForeverWindow("CommDKP_AwardWindowMulti", CF.W, 300, L["MULTI_CONFIRM_TITLE"],
		{ style = "plaque" })
	f:SetPoint("TOP", UIParent, "TOP", 0, -200)
	f:HookScript("OnHide", function(self)                     -- AD-40 §9A C15
		if self:IsShown() then return end
		CommDKP:CancelGate(self)
		if MD().Release() then UI.Refresh() end
	end)
	if f.CloseButton then f.CloseButton:HookScript("OnClick", function() PlaySound(851) end) end

	local award = W.CreateCard(content, L["CARDAWARD"], CF.CARD, 140)
	award:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	local details = W.CreateCard(content, L["CARDDETAILS"], CF.CARD, 84)
	details:SetPoint("TOPLEFT", award, "BOTTOMLEFT", 0, -8)
	f.AwardCard, f.DetailsCard = award, details
	local a, d = award.Body, details.Body

	f.lootIcon = a:CreateTexture(nil, "OVERLAY")
	f.lootIcon:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -8)
	f.lootIcon:SetSize(32, 32)
	f.Chip = UI.CreateChip(a)
	f.Chip:SetPoint("LEFT", f.lootIcon, "RIGHT", 8, 0)
	f.loot = W.CreateText(a, "title", nil, "LEFT")
	f.loot:SetPoint("LEFT", f.Chip, "RIGHT", 6, 0)
	f.loot:SetPoint("RIGHT", a, "RIGHT", -W.PAD, 0)
	if f.loot.SetWordWrap then f.loot:SetWordWrap(false) end

	local function column(text, x)
		local fs = W.CreateText(a, "label", text, "LEFT")
		fs:SetPoint("TOPLEFT", a, "TOPLEFT", x, -48)
		return fs
	end
	f.PlayerHeader = column(L["PLAYER"], CF.name)
	f.SpecHeader = column(L["SPEC"], CF.spec)
	f.CountHeader = column("+1", CF.count)
	f.PriceHeader = column(L["DKPPRICE"], CF.CARD - 6 - W.PAD - CF.price)

	f.rows, f.DupChecks = {}, {}
	f.ShortNote = W.CreateText(a, "caption", nil, "LEFT", "textMuted")
	f.DupNote = W.CreateText(a, "caption", L["MULTI_DUP_OFF_NOTE"], "LEFT", "warning")
	f.StaleNote = W.CreateText(a, "caption", L["MULTI_CONFIRM_STALE"], "LEFT", "warning")

	local function selector(key, name, i)
		local x = W.PAD + (i - 1) * (CF.COL_W + 8)
		local header = W.CreateText(d, "label", L[key], "LEFT")
		header:SetPoint("TOPLEFT", d, "TOPLEFT", x, -8)
		local dd = DD:Create_UIDropDownMenu(name, d)
		dd:SetPoint("TOPLEFT", d, "TOPLEFT", x, -22)
		DD:UIDropDownMenu_SetWidth(dd, CF.COL_W)
		DD:UIDropDownMenu_JustifyText(dd, "LEFT")
		return dd
	end
	f.team = selector("TEAM", "CommDKPAwardMultiTeamDropDown", 1)
	f.bossDropDown = selector("BOSS", "CommDKPAwardMultiBossDropDown", 2)
	f.zoneDropDown = selector("ZONE", "CommDKPAwardMultiZoneDropDown", 3)

	f.Refused = UI.CreateRefusedStrip(content, CF.CARD)

	f.Total = W.CreateText(content, "body", nil, "LEFT")

	local function button(text, point, x)
		local b = CommDKP:CreateButton(point, content, point, x, 0, text)
		b:SetSize(110, W.H)
		return b
	end
	f.yesButton = button(L["CONFIRM"], "BOTTOMLEFT", 0)
	W.StyleButton(f.yesButton, "primary")
	f.setPriceButton = button("Set Price", "BOTTOMLEFT", 118)
	f.noButton = button(L["CANCEL"], "BOTTOMRIGHT", 0)

	f.yesButton:SetScript("OnClick", function() OnConfirm(f) end)
	f.noButton:SetScript("OnClick", function() PlaySound(851); f:Hide() end)   -- every edit stays in MD.state
	f.setPriceButton:SetScript("OnClick", function()
		local s = MD().state
		local first = s and Filled(s)[1]
		if first then CommDKP:SetAwardItemPrice(num(first.slot.price), f.cdkpLoot) end
		PlaySound(851)
		f:Hide()
	end)

	-- AD-42 §6.4: the team-mismatch band of the single-award window
	f.MismatchBand = W.CreateMismatchBand(f)
	f.MismatchBand:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -26)
	f.MismatchBand:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -26)
	f.MismatchBand.onToggle = function(shown) W.GrowWindow(f, "band", shown and 26 or 0, 0) end
	W.BindWindowTeam(f, function(self) return self.cdkpCtx end,
		{ onPaint = function(self, ctx) self.MismatchBand:Update(ctx) end })
	return f
end

-- Team / Boss / Zone selectors, filled per open.
local function FillDetails(f)
	local function SetBossText() DD:UIDropDownMenu_SetText(f.bossDropDown, f.cdkpBoss or "") end
	local function SetZoneText() DD:UIDropDownMenu_SetText(f.zoneDropDown, f.cdkpZone or "") end
	SetBossText(); SetZoneText()

	DD:UIDropDownMenu_Initialize(f.team, function()
		local info = DD:UIDropDownMenu_CreateInfo()
		local teams = CommDKP:GetGuildTeamList()
		for i = 1, #teams do
			info.disabled, info.isNotRadio = true, true
			info.text, info.arg1, info.arg2 = teams[i][2], teams[i][2], teams[i][1]
			info.checked = teams[i][1] == tonumber(CommDKP:GetCurrentTeamIndex())
			DD:UIDropDownMenu_AddButton(info)
		end
	end)
	DD:UIDropDownMenu_SetText(f.team, CommDKP:GetCurrentTeamName())

	DD:UIDropDownMenu_Initialize(f.bossDropDown, function(dd, level, menuList)
		CommDKP:PopulateBossDropdown(dd, level, menuList, f.cdkpBoss, f.cdkpZone)
	end)
	DD:UIDropDownMenu_Initialize(f.zoneDropDown, function(dd)
		local info = DD:UIDropDownMenu_CreateInfo()
		info.func, info.isNotRadio = dd.SetValue, true
		local extra = { f.cdkpZone, core.CurrentRaidZone }
		for _, z in pairs(core.RecentZones or {}) do extra[#extra + 1] = z end
		for _, z in ipairs(CommDKP:GetAwardZoneNames(extra)) do
			info.text, info.arg1, info.checked = z, z, z == f.cdkpZone
			DD:UIDropDownMenu_AddButton(info)
		end
	end)

	-- AD-11.4: SetValue never uses self (buttons call it with the button as self)
	function f.bossDropDown:SetValue(boss, zone)
		f.cdkpBoss = boss
		if zone and zone ~= f.cdkpZone then f.cdkpZone = zone; SetZoneText() end
		SetBossText(); DD:CloseDropDownMenus()
	end
	function f.zoneDropDown:SetValue(zone)
		f.cdkpZone = zone
		local names, seen = CommDKP:GetZoneBossNames(zone)
		if #names > 0 and not (f.cdkpBoss and seen[f.cdkpBoss]) then f.cdkpBoss = names[1]; SetBossText() end
		SetZoneText(); DD:CloseDropDownMenus()
	end
end

-- Opens (or re-fills) the Confirm window for the current proposal. Returns the window, or nil when refused.
function UI.OpenConfirm(loot, boss, zone)
	local s = MD().state
	if not s or s.n < 2 then return nil end
	if not CommDKP:GuildCommitAllowed() then
		CommDKP:Print((L.GUILDLEFTREFUSED or "You are no longer in a guild. Guild DKP was not changed: %s."):format("award " .. tostring(loot)))
		return nil
	end
	local RR = CommDKP.RollRules
	if RR.IsLootCouncil(core.DB.modes) then
		CommDKP:Print(CommDKP:NonDKPBlockedText())
		return nil
	end
	local f = UI.confirm
	if f then CommDKP:CancelGate(f) else f = CreateConfirm(); UI.confirm = f end

	local mode = core.DB.modes.mode
	f.cdkpGen, f.cdkpLoot, f.cdkpBoss, f.cdkpZone = s.gen, loot, boss, zone
	f.cdkpPlus1, f.cdkpTrack = RR.IsPlusOne(core.DB.modes), RR.TrackOS(core.DB.modes)        -- AD-84: latched on open
	f.cdkpSetPrice = not RR.IsNonDKP(core.DB.modes) and (mode == "Static Item Values" or mode == "Roll Based Bidding"
		or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")) and true or false
	f.cdkpRefused, f.cdkpWinners, f.cdkpTicks, f.cdkpN = nil, nil, {}, s.n

	local _, _, icon = CommDKP:ParseItemLink(loot)
	f.lootIcon:SetTexture(icon)
	f.loot:SetText(loot)
	FillDetails(f)

	PlaySound(850)
	MD().Release()                                                -- re-filling an open window takes a new snapshot
	MD().Hold()
	f.cdkpCtx = CommDKP.PRM:GetActiveContext()
	f:Show()
	W.RepaintWindowTeam(f)
	PaintConfirm(f)
	return f
end

-- Repaints an open Confirm; closes it when its auction is gone (AD-98 §6.5: gen change) or the copy count changed
-- (D-98.14).
local function SyncConfirm(typing)
	local f = UI.confirm
	if not (f and f:IsShown()) then return end
	local s = MD() and MD().state
	if not s or s.gen ~= f.cdkpGen or s.n ~= f.cdkpN then
		f:Hide()
		return
	end
	PaintConfirm(f, typing)
end

-- Shows, repaints and docks the panel while the auction has 2 or more copies; hides it otherwise. Cheap and safe to
-- call at any time. `typing` is the price box that caused the call.
function UI.Refresh(typing)
	SyncConfirm(typing)
	if CommDKP.PaintMultiBidding then CommDKP:PaintMultiBidding() end   -- list marks and footer (Bidding.lua)
	local bw, md = core.BiddingWindow, MD()
	local s = md and md.state
	if not (bw and s and s.n > 1) then
		if UI.panel and UI.panel:IsShown() then UI.panel:Hide() end
		DockBank(nil)
		return
	end
	local panel = UI.panel
	if not panel then
		panel = CreatePanel(bw)
		UI.panel = panel
	end
	Paint(panel, s, typing)
	panel:Show()
	UI.Dock()
end
