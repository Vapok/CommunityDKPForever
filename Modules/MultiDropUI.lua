-- MultiDropUI.lua: the multi-copy "xN" surfaces (CDKP-098, AD-98 §2, §6.3; UX §098.1, §098.3).
-- The xN chip and the Winners panel docked beside the Bidding window. Everything shown is read from
-- CommDKP.MultiDrop.state and every edit goes back through it; there is no second copy (AC-98.5). No sends and no
-- saved data. Load order: after Modules/Award.lua. Callers run UI.Refresh() after anything that changes the state.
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

-- Shows, repaints and docks the panel while the auction has 2 or more copies; hides it otherwise. Cheap and safe to
-- call at any time. `typing` is the price box that caused the call.
function UI.Refresh(typing)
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
