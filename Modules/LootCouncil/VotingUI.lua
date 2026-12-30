--[[
	Loot Council voting and award windows (AD-86 §5.4-5.5, §6.1, §6.3, §7, CDKP-084 chunk 86Q): LC:ShowVoting().
	Paints LC:Current() and acts through Session.lua. The award commits through CommDKP:GateCommit. No SavedVariables
	writes of its own. Frames are built on first show. Load order: after Modules/LootCouncil/ResponseUI.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local LC = CommDKP.LootCouncil
local W = CommDKP.Widgets
local DD = CommDKP.DD

local type, tostring, tonumber, pairs, ipairs, pcall, unpack = type, tostring, tonumber, pairs, ipairs, pcall, unpack
local ceil = math.ceil
local sort, concat = table.sort, table.concat

local WIDTH, HEIGHT, ROW_H, VISIBLE_ROWS, LIST_W = 850, 372, 34, 5, 812
local AWARD_W, AWARD_H = 420, 308
local DEFAULT_ICON = 134400
local TIMER_STEP = 0.2

-- key, x, width of the list columns
local COLUMNS = {
	{ "player", 8, 156, "LC_COL_PLAYER", "Player" },
	{ "response", 170, 72, "LC_COL_RESPONSE", "Response" },
	{ "note", 250, 146, "LC_COL_NOTE", "Note" },
	{ "equipped", 406, 56, "LC_COL_EQUIPPED", "Equipped" },
	{ "recent", 474, 54, "LC_COL_30D", "30d Loot" },
	{ "roll", 534, 40, "LC_COL_ROLL", "Roll" },
	{ "votes", 584, 120, "LC_COL_VOTES", "Votes" },
	{ "vote", 720, 80, "LC_COL_VOTE", "Vote" },
}

local REASONS = {
	{ "BiS", "LC_REASON_BIS", "BiS" }, { "Major", "LC_REASON_MAJOR", "Major" },
	{ "Minor", "LC_REASON_MINOR", "Minor" }, { "OS", "LC_REASON_OS", "Off Spec" },
	{ "Bank", "LC_REASON_BANK", "Bank" }, { "DE", "LC_REASON_DE", "Disenchant" },
}

local win, awardWin, paintPending, infoFrame, infoWaiting

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) and true or false
end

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

local function ClassName(name, class)
	local c = CommDKP:GetCColors(class)
	local hex = type(c) == "table" and c.hex or nil
	local text = W.SafeText(name)
	return hex and ("|c" .. hex .. text .. "|r") or text
end

local Paint

local function SchedulePaint()
	if paintPending or not ((win and win:IsShown()) or (awardWin and awardWin:IsShown())) then return end
	if not (C_Timer and C_Timer.After) then return Paint() end
	paintPending = true
	C_Timer.After(0, function()
		paintPending = false
		Paint()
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

-- equipLoc, icon
local function InstantInfo(link)
	local fn = C_Item and C_Item.GetItemInfoInstant
	if not fn then return nil end
	local ok, _, _, _, equipLoc, icon = pcall(fn, link)
	if not ok then return nil end
	return equipLoc, icon
end

local function Tooltip(owner)
	if not GameTooltip then return nil end
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	return GameTooltip
end

local function HideTooltip()
	if GameTooltip then GameTooltip:Hide() end
end

-- Icon plus clickable item link; returns the icon texture and the link text.
local function ItemHeader(owner, content, width)
	local icon = content:CreateTexture(nil, "ARTWORK")
	icon:SetSize(36, 36)
	icon:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	local text = W.CreateText(content, "title", nil, "LEFT")
	text:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8, -2)
	text:SetWidth(width - 44)
	if text.SetWordWrap then text:SetWordWrap(false) end
	local hit = CreateFrame("Button", nil, content)
	hit:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	hit:SetSize(width, 36)
	hit:SetScript("OnEnter", function(self)
		local tip = owner.link and Tooltip(self)
		if tip then tip:SetHyperlink(owner.link); tip:Show() end
	end)
	hit:SetScript("OnLeave", HideTooltip)
	hit:SetScript("OnClick", function()
		if owner.link and HandleModifiedItemClick then HandleModifiedItemClick(owner.link) end
	end)
	return icon, text
end

local function PaintItem(f, icon, text, s)
	f.link = s.link
	local _, instantIcon = InstantInfo(s.link)
	icon:SetTexture(s.icon or instantIcon or DEFAULT_ICON)
	text:SetText(W.SafeText(s.link))
end

------------------------------------------------
-- Data
------------------------------------------------
local function IsEnded(s)
	return not s or s.phase == "ended"
end

-- AD-91 §7.2 (BR-91.22): in Guild mode a vote row from outside the guild is neither counted nor listed (an older
-- owner can still relay one). An unread roster (nil) hides nothing.
local function VoteData(s, ctx)
	local guildOnly = not (ctx and ctx.mode == "PRM")
	local counts, voters, mine = {}, {}, nil
	for voter, cand in pairs(s.votes) do
		local self = CommDKP:IsSelf(voter)
		if self then mine = cand end
		if self or not (guildOnly and CommDKP:IsGuildMember(voter) == false) then
			counts[cand] = (counts[cand] or 0) + 1
			voters[cand] = voters[cand] or {}
			voters[cand][#voters[cand] + 1] = voter
		end
	end
	for _, list in pairs(voters) do sort(list) end
	return counts, voters, mine
end

-- Non-pass rows (votes, then roll, then response rank), the passed names, and the top vote count when it is shared.
local function Candidates(s, counts)
	local list, passed = {}, {}
	for name, row in pairs(s.rows) do
		if row.r == "pass" then passed[#passed + 1] = name else list[#list + 1] = row end
	end
	sort(passed)
	sort(list, function(a, b)
		local va, vb = counts[a.name] or 0, counts[b.name] or 0
		if va ~= vb then return va > vb end
		if s.tb then
			local ra, rb = s.rolls[a.name] or 0, s.rolls[b.name] or 0
			if ra ~= rb then return ra > rb end
		end
		local ka, kb = LC.RESPONSES[a.r].rank, LC.RESPONSES[b.r].rank
		if ka ~= kb then return ka < kb end
		return a.name < b.name
	end)
	local top, n = 0, 0
	for _, row in ipairs(list) do
		local v = counts[row.name] or 0
		if v > top then top, n = v, 1 elseif v == top then n = n + 1 end
	end
	return list, passed, (top > 0 and n > 1) and top or nil
end

------------------------------------------------
-- AD-91 §8: the `Guest` chip (#8BDBD2)
------------------------------------------------
local function IsGuest(name, s, ctx)
	local Host = CommDKP.Guest and CommDKP.Guest.HostLive
	if not (Host and name) or (ctx and ctx.mode == "PRM") then return false end   -- a team session has no guests
	return Host:Classify(name, s and s.team) == "guest"
end

local function GuestChip(parent)
	local r, g, b = HexRGB("8BDBD2")
	local chip = CreateFrame("Frame", nil, parent)
	chip:SetSize(40, 16)
	chip.cdkpNoTint = true
	chip.Edges = CommDKP:CreatePixelBorder(chip, { r, g, b, 1 })
	chip.Text = W.CreateText(chip, "caption", nil, "CENTER")
	chip.Text:SetPoint("CENTER")
	chip.Text:SetText(LK("GUEST_CHIP", "Guest"))
	chip.Text:SetTextColor(r, g, b, 1)
	chip:SetWidth((chip.Text:GetStringWidth() or 0) + 12)
	-- hover only: clicks still reach the row underneath
	chip:EnableMouse(false)
	if chip.SetMouseMotionEnabled then chip:SetMouseMotionEnabled(true) end
	chip:SetScript("OnEnter", function(self)
		local tip = self.player and Tooltip(self)
		if not tip then return end
		tip:SetText(W.SafeText(LK("GUEST_CHIP_TT", "Guest Pass: %s"):format(self.player)))
		tip:AddLine(LK("GUEST_CHIP_TT_SUB", "No officer rights."), 1, 1, 1)
		tip:Show()
	end)
	chip:SetScript("OnLeave", HideTooltip)
	chip:Hide()
	return chip
end

------------------------------------------------
-- Award window (§6.1)
------------------------------------------------
local function GroupMembers()
	local list = {}
	local function Add(name)
		if not name or IsSecret(name) or name == "" then return end
		for _, have in ipairs(list) do
			if CommDKP:SamePlayer(have, name) then return end
		end
		list[#list + 1] = name
	end
	Add(CommDKP:GetPlayerName())
	if IsInRaid and IsInRaid() then
		for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do Add(CommDKP:GetUnitFullName("raid" .. i)) end
	elseif IsInGroup and IsInGroup() then
		for i = 1, 4 do
			local unit = "party" .. i
			if UnitExists and UnitExists(unit) then Add(CommDKP:GetUnitFullName(unit)) end
		end
	end
	sort(list)
	return list
end

local function UsesRecipient(reason)
	return reason == "Bank" or reason == "DE"
end

local function ReasonLabel(reason)
	for _, def in ipairs(REASONS) do
		if def[1] == reason then return LK(def[2], def[3]) end
	end
	return ""
end

local function Winner(f)
	if UsesRecipient(f.reason) then return f.recipient end
	return f.winner
end

local function PaintAward()
	local f = awardWin
	local bank = UsesRecipient(f.reason)
	f.Winner:SetShown(not bank)
	f.Recipient:SetShown(bank)
	f.Winner:SetText(ClassName(f.winner, f.class))
	f.Guest.player = f.winner
	f.Guest:ClearAllPoints()
	f.Guest:SetPoint("LEFT", f.Winner, "LEFT", (f.Winner:GetStringWidth() or 0) + 6, 0)
	f.Guest:SetShown(not bank and IsGuest(f.winner, LC.session, f.cdkpCtx))
	DD:UIDropDownMenu_SetText(f.Recipient, W.SafeText(f.recipient or ""))
	DD:UIDropDownMenu_SetText(f.Reason, ReasonLabel(f.reason))
	f.Award:SetEnabled(Winner(f) ~= nil)
end

local function CommitAward()
	local f, s = awardWin, LC.session
	local winner, lcr = Winner(f), f.reason
	if not (s and s.cid == f.cid and winner and lcr) then return end
	local cid, loot, boss, zone = s.cid, s.link, f.boss, f.zone
	CommDKP:GateCommit{
		action = "loot.award",
		owner = f,
		describe = ("award %s to %s"):format(tostring(loot), tostring(winner)),
		commit = function()
			if not (LC.session and LC.session.cid == cid) then return end
			if CommDKP:AwardItemNonDKP(winner, boss, zone, loot, lcr) then LC:FinishAward(winner, lcr) end
		end,
	}
end

local function BuildAward()
	local f, content = CommDKP:CreateForeverWindow("CommDKP_LCAward", AWARD_W, AWARD_H,
		LK("LC_AWARD_TITLE", "Award Item"), { style = "window" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
	W.BindWindowTeam(f, function(self) return LC.CtxFor(self) end)
	f.Icon, f.ItemName = ItemHeader(f, content, AWARD_W - 24)

	local to = W.CreateText(content, "label", LK("LC_AWARD_TO", "Award to"), "LEFT")
	to:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -52)
	f.Winner = W.CreateText(content, "body", nil, "LEFT")
	f.Winner:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -70)
	f.Guest = GuestChip(content)
	f.Recipient = DD:Create_UIDropDownMenu("CommDKP_LCAwardRecipient", content)
	f.Recipient:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -66)
	DD:UIDropDownMenu_SetWidth(f.Recipient, 220)

	local why = W.CreateText(content, "label", LK("LC_REASON", "Award Reason"), "LEFT")
	why:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -104)
	f.Reason = DD:Create_UIDropDownMenu("CommDKP_LCAwardReason", content)
	f.Reason:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -118)
	DD:UIDropDownMenu_SetWidth(f.Reason, 220)

	DD:UIDropDownMenu_Initialize(f.Recipient, function()
		for _, name in ipairs(GroupMembers()) do
			local info = DD:UIDropDownMenu_CreateInfo()
			info.text, info.arg1, info.checked = name, name, name == f.recipient
			info.func = function(_, value) f.recipient = value; DD:CloseDropDownMenus(); PaintAward() end
			DD:UIDropDownMenu_AddButton(info)
		end
	end)
	DD:UIDropDownMenu_Initialize(f.Reason, function()
		for _, def in ipairs(REASONS) do
			local info = DD:UIDropDownMenu_CreateInfo()
			info.text, info.arg1, info.checked = ReasonLabel(def[1]), def[1], def[1] == f.reason
			info.func = function(_, value) f.reason = value; DD:CloseDropDownMenus(); PaintAward() end
			DD:UIDropDownMenu_AddButton(info)
		end
	end)

	local hint = W.CreateText(content, "caption", LK("LC_REASON_HINT", "Set from the response. Change if needed."),
		"LEFT", "textMuted")
	hint:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -150)
	local cost = W.CreateText(content, "caption", LK("LC_COST_NONE", "Cost: none. No DKP changes."), "LEFT", "textMuted")
	cost:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -168)

	local cancel = W.CreateButton(content, CANCEL or "Cancel", function() f:Hide() end, { width = 100, tone = "secondary" })
	cancel:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
	f.Award = W.CreateButton(content, LK("CARDAWARD", "Award"), CommitAward, { width = 120, tone = "primary" })
	f.Award:SetPoint("RIGHT", cancel, "LEFT", -8, 0)

	f:HookScript("OnHide", function(self)
		HideTooltip()
		DD:CloseDropDownMenus()
		if not self:IsShown() then CommDKP:CancelGate(self) end
	end)
	return f
end

local function ShowAward(name)
	local s = LC.session
	local row = s and name and s.rows[name]
	if not (row and LC:IsOwner()) then return end
	awardWin = awardWin or BuildAward()
	local f = awardWin
	CommDKP:CancelGate(f)                                             -- a re-fill voids an open confirmation
	f.cid, f.cdkpCtx = s.cid, s.ctx
	f.winner, f.class, f.reason = row.name, row.cl, LC.RESPONSES[row.r].lcr
	f.recipient = CommDKP:GetPlayerName()                             -- O-84.2: self
	local args = core.DB.bossargs
	f.boss = (CommDKP.GetLootSourceName and CommDKP:GetLootSourceName()) or args.LastKilledBoss
	f.zone = args.CurrentRaidZone
	PaintItem(f, f.Icon, f.ItemName, s)
	if f:IsShown() then CommDKP:FocusWindow(f) else f:Show() end
	W.RepaintWindowTeam(f)
	PaintAward()
end

------------------------------------------------
-- Voting window: rows
------------------------------------------------
local function Select(name)
	win.selected = name
	Paint()
end

-- A hover area over one column; a click still selects the row.
local function Hot(row, col, onEnter)
	local b = CreateFrame("Button", nil, row)
	b:SetPoint("LEFT", row, "LEFT", col[2], 0)
	b:SetSize(col[3], ROW_H)
	b:SetScript("OnEnter", onEnter)
	b:SetScript("OnLeave", HideTooltip)
	b:SetScript("OnClick", function() Select(row.name) end)
	return b
end

local function CellText(row, col, role, colorRole)
	local fs = W.CreateText(row, role, nil, "LEFT", colorRole)
	fs:SetPoint("LEFT", row, "LEFT", col[2], 0)
	fs:SetWidth(col[3])
	if fs.SetWordWrap then fs:SetWordWrap(false) end
	return fs
end

local function Chip(row, x)
	local chip = CreateFrame("Frame", nil, row)
	chip:SetSize(40, 16)
	chip:SetPoint("LEFT", row, "LEFT", x, 0)
	chip.Edges = CommDKP:CreatePixelBorder(chip, C("trimQuiet"))
	chip.Text = W.CreateText(chip, "caption", nil, "CENTER")
	chip.Text:SetPoint("CENTER")
	return chip
end

local function PaintChip(chip, text, r, g, b)
	chip.Text:SetText(W.SafeText(text))
	chip.Text:SetTextColor(r, g, b, 1)
	CommDKP:SetPixelBorderColor(chip.Edges, { r, g, b, 1 })
	chip:SetWidth((chip.Text:GetStringWidth() or 0) + 12)
	chip:Show()
end

local function EquipIcon(row, x)
	local b = CreateFrame("Button", nil, row)
	b:SetSize(24, 24)
	b:SetPoint("LEFT", row, "LEFT", x, 0)
	b.Icon = b:CreateTexture(nil, "ARTWORK")
	b.Icon:SetAllPoints()
	b.Edges = CommDKP:CreatePixelBorder(b, C("line"))
	b.Dash = W.CreateText(b, "body", LK("LC_NA", "-"), "CENTER", "textMuted")
	b.Dash:SetPoint("CENTER")
	b:SetScript("OnEnter", function(self)
		local tip = self.tip and Tooltip(self)
		if not tip then return end
		if self.link then
			tip:SetHyperlink(self.link)
			tip:AddLine(W.SafeText(self.tip), 1, 0.82, 0)
		else
			tip:SetText(W.SafeText(self.tip), 1, 0.82, 0)
		end
		tip:Show()
	end)
	b:SetScript("OnLeave", HideTooltip)
	b:SetScript("OnClick", function() Select(row.name) end)
	return b
end

local function PaintEquip(b, tok, slotName)
	if not tok or tok == "" then b:Hide(); return end
	local id = LC.ParseToken(tok)
	local label = slotName and LC.SlotLabel(slotName) or ""
	b.link = LC.TokenLink(tok)
	local what = label
	if tok == "0" then what = label .. " (" .. LK("LC_EMPTY", "Empty") .. ")" end
	b.tip = LK("LC_TT_EQUIPPED", "Equipped: %s"):format(what)
	b.Dash:SetShown(tok == "-")
	if id then
		local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
		b.Icon:SetTexture(icon or DEFAULT_ICON)
		local get = C_Item and C_Item.GetItemInfo
		if get then
			local ok, name = pcall(get, b.link)
			if ok and not name then WaitForItem(id) end
		end
	else
		b.Icon:SetTexture(nil)
	end
	b:Show()
end

local function RecentTooltip(self)
	local row = self:GetParent()
	local tip = row.name and Tooltip(self)
	if not tip then return end
	local count, newest = LC.Recent30(row.name, LC.CtxFor())
	tip:SetText(W.SafeText(LK("LC_TT_30D", "Last 30 days: %d"):format(count)), 1, 0.82, 0)
	for _, e in ipairs(newest) do
		tip:AddDoubleLine(W.SafeText(e.item), date and date("%b %d", e.date) or "", 1, 1, 1, 0.7, 0.7, 0.7)
	end
	tip:Show()
end

local function VotesTooltip(self)
	local row = self:GetParent()
	local tip = row.voters and Tooltip(self)
	if not tip then return end
	tip:SetText(W.SafeText(LK("LC_VOTES", "Votes: %d"):format(#row.voters)), 1, 0.82, 0)
	for _, voter in ipairs(row.voters) do
		local text = voter
		if CommDKP:IsSelf(voter) then text = text .. " (" .. LK("LC_YOU", "you") .. ")" end
		tip:AddLine(W.SafeText(text), 1, 1, 1)
	end
	tip:Show()
end

local function RowAt(i)
	local row = win.Rows[i]
	if row then return row end
	local child = win.List.ScrollChild
	row = CreateFrame("Button", nil, child)
	row:SetSize(LIST_W, ROW_H)
	row:SetPoint("TOPLEFT", child, "TOPLEFT", 0, -(i - 1) * ROW_H)
	row:SetScript("OnClick", function(self) Select(self.name) end)
	W.StyleRow(row, i)

	local col = {}
	for _, c in ipairs(COLUMNS) do col[c[1]] = c end
	row.Player = CellText(row, col.player, "body")
	row.Pug = Chip(row, col.player[2])
	row.Response = Chip(row, col.response[2])
	row.Note = CellText(row, col.note, "caption", "textMuted")
	row.NoteHit = Hot(row, col.note, function(self)
		local tip = row.note ~= "" and Tooltip(self)
		if tip then tip:SetText(W.SafeText(row.note), 1, 1, 1, 1, true); tip:Show() end
	end)
	row.Equip = { EquipIcon(row, col.equipped[2]), EquipIcon(row, col.equipped[2] + 28) }
	row.Recent = CellText(row, col.recent, "body")
	Hot(row, col.recent, RecentTooltip)
	row.Roll = CellText(row, col.roll, "body")
	row.Votes = CellText(row, col.votes, "body")
	Hot(row, col.votes, VotesTooltip)
	row.Vote = W.CreateButton(row, LK("LC_VOTE", "Vote"), function()
		LC:Vote(row.voted and "" or row.name)
	end, { width = col.vote[3], tone = "secondary" })
	row.Vote:SetHeight(22)
	row.Vote:SetPoint("LEFT", row, "LEFT", col.vote[2], 0)
	win.Rows[i] = row
	return row
end

local function PaintRow(row, data, s, view)
	local name = data.name
	row.name, row.note, row.voters = name, data.o or "", view.voters[name]
	row.voted = view.mine == name

	row.Player:SetWidth(0)
	row.Player:SetText(ClassName(name, data.cl))
	local guest = IsGuest(name, s, view.ctx)                 -- one chip after the name: Guest wins over PUG
	local room = guest and 108 or data.g == 1 and 116 or 156
	local width = row.Player:GetStringWidth() or 0
	if width <= 0 or width > room then width = room end
	row.Player:SetWidth(width)
	if guest then
		row.GuestChip = row.GuestChip or GuestChip(row)
		row.GuestChip.player = name
		row.GuestChip:ClearAllPoints()
		row.GuestChip:SetPoint("LEFT", row, "LEFT", COLUMNS[1][2] + width + 4, 0)
		row.GuestChip:Show()
	elseif row.GuestChip then
		row.GuestChip:Hide()
	end
	if data.g == 1 and not guest then
		row.Pug:ClearAllPoints()
		row.Pug:SetPoint("LEFT", row, "LEFT", COLUMNS[1][2] + width + 4, 0)
		PaintChip(row.Pug, LK("LC_PUG", "PUG"), HexRGB("9A8A70"))
	else
		row.Pug:Hide()
	end

	PaintChip(row.Response, LC.ResponseLabel(data.r), HexRGB(LC.RESPONSES[data.r].color))
	row.Note:SetText(W.SafeText(row.note))
	PaintEquip(row.Equip[1], data.e1, view.slots[1])
	PaintEquip(row.Equip[2], data.e2, view.slots[2])
	row.Recent:SetText(tostring((LC.Recent30(name, view.ctx))))
	row.Roll:SetShown(s.tb and true or false)
	row.Roll:SetText(s.tb and tostring(s.rolls[name] or "-") or "")

	local n = view.counts[name] or 0
	local tied = view.tied == n
	row.Votes:SetText(tied and (n .. "  " .. LK("LC_TIE", "Tie")) or tostring(n))
	Colour(row.Votes, tied and "warning" or "text")

	row.Vote:SetShown(view.council)
	row.Vote:SetText(row.voted and LK("LC_VOTED", "Voted") or LK("LC_VOTE", "Vote"))
	W.StyleButton(row.Vote, row.voted and "primary" or "secondary")
	row.Vote:SetEnabled(not s.timedOut)

	W.SetRowSelected(row, win.selected == name)
	row:Show()
end

------------------------------------------------
-- Voting window: build and paint
------------------------------------------------
local function UpdateTimer(f)
	local s = LC:Current()
	if IsEnded(s) then f.Timer:SetText(""); return end
	if s.phase ~= "open" then
		f.Timer:SetText(W.SafeText(LK("LC_CLOSED", "Closed. Council is voting.")))
		Colour(f.Timer, "warning")
		return
	end
	local T = CommDKP.LootDrop and CommDKP.LootDrop.Tracker
	local left = T and T.Remaining and T.Remaining()
	f.Timer:SetText(left and left > 0 and ("%ds"):format(ceil(left)) or "")
	Colour(f.Timer, "textMuted")
end

local function BuildFooter(f, content)
	local function Button(text, width, tone, onClick)
		return W.CreateButton(content, text, onClick, { width = width, tone = tone })
	end
	f.Award = Button(LK("LC_AWARD", "Award..."), 110, "primary", function() ShowAward(f.selected) end)
	f.Skip = Button(LK("LC_SKIP", "Skip Item"), 100, "secondary", function() LC:SkipItem() end)
	f.Clear = Button(LK("LC_CLEAR", "Clear"), 64, "secondary", function() LC:TieClear() end)
	f.Reroll = Button(LK("LC_REROLL", "Re-roll"), 80, "secondary", function() LC:TieReroll() end)
	f.Roll = Button(LK("LC_ROLL", "Roll"), 80, "secondary", function() LC:TieRoll() end)
	f.Award:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
	f.Skip:SetPoint("RIGHT", f.Award, "LEFT", -8, 0)
	f.Clear:SetPoint("RIGHT", f.Skip, "LEFT", -8, 0)
	f.Reroll:SetPoint("RIGHT", f.Clear, "LEFT", -8, 0)
	f.Roll:SetPoint("RIGHT", f.Reroll, "LEFT", -8, 0)

	f.Strip = W.CreateText(content, "caption", nil, "LEFT", "textMuted")
	f.Strip:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 0, 6)
end

local function Build()
	local f, content = CommDKP:CreateForeverWindow("CommDKP_LCVoting", WIDTH, HEIGHT,
		LK("LC_VOTE_TITLE", "Council Voting"), { style = "window" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
	W.BindWindowTeam(f, function(self) return LC.CtxFor(self) end)
	if CommDKP.GuildWatermark then CommDKP.GuildWatermark:Attach(content, { win = f }) end   -- AD-94

	f.Icon, f.ItemName = ItemHeader(f, content, 520)
	f.Index = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.Index:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -2)
	f.Timer = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.Timer:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -20)
	f.Counts = W.CreateText(content, "caption", nil, "LEFT", "textMuted")
	f.Counts:SetPoint("TOPLEFT", content, "TOPLEFT", 44, -22)
	f.Passed = W.CreateText(content, "caption", nil, "LEFT", "textMuted")
	f.Passed:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -42)
	f.Passed:SetWidth(WIDTH - 24)
	if f.Passed.SetWordWrap then f.Passed:SetWordWrap(false) end

	f.Heads = {}
	for _, col in ipairs(COLUMNS) do
		local fs = W.CreateText(content, "label", LK(col[4], col[5]), "LEFT")
		fs:SetPoint("TOPLEFT", content, "TOPLEFT", col[2], -60)
		f.Heads[col[1]] = fs
	end
	f.List = W.CreateScrollRegion(content, { step = ROW_H, fades = false })
	f.List:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -76)
	f.List:SetSize(LIST_W, ROW_H * VISIBLE_ROWS)
	f.List.ScrollChild:SetSize(LIST_W, 1)
	f.Rows = {}
	f.Empty = W.CreateText(content, "body", LK("LC_NO_RESP", "No responses yet."), "CENTER", "textMuted")
	f.Empty:SetPoint("CENTER", f.List, "CENTER", 0, 0)

	BuildFooter(f, content)

	local waited = 0
	f:HookScript("OnUpdate", function(self, elapsed)
		waited = waited + (elapsed or 0)
		if waited < TIMER_STEP then return end
		waited = 0
		UpdateTimer(self)
	end)
	f:HookScript("OnHide", HideTooltip)
	return f
end

local function PaintFooter(s, view, selected)
	local owner = LC:IsOwner()
	local rolls = owner and s.tb and true or false
	win.Award:SetShown(owner)
	win.Skip:SetShown(owner)
	win.Roll:SetShown(rolls)
	win.Reroll:SetShown(rolls)
	win.Clear:SetShown(rolls)
	win.Award:SetEnabled(selected)
	if rolls then
		local set, tie = LC:TieState()
		win.Roll:SetEnabled(set ~= nil and tie == nil)
		win.Reroll:SetEnabled(set ~= nil and tie ~= nil)
		win.Clear:SetEnabled(tie ~= nil)
	end

	-- promoted members only: officers who do not own the session get neither buttons nor strip
	local strip = not owner and view.council and not LC:IsAuto(nil, view.ctx)
	win.Strip:SetShown(strip)
	if strip then
		local text = LK("LC_ML_AWARDS", "Master Looter awards.")
		if view.mine then
			text = LK("LC_YOU_VOTED", "You voted: %s. Click again to remove."):format(view.mine) .. "  " .. text
		end
		win.Strip:SetText(W.SafeText(text))
	end
end

local function PaintVoting(s)
	if win.cid ~= s.cid then                                          -- another item: start clean
		win.cid, win.selected = s.cid, nil
		win.List:SetVerticalScroll(0)
		W.RepaintWindowTeam(win)
	end
	local ctx = LC.CtxFor()
	local counts, voters, mine = VoteData(s, ctx)
	local list, passed, tied = Candidates(s, counts)
	local equipLoc = InstantInfo(s.link)
	local view = {
		ctx = ctx, counts = counts, voters = voters, mine = mine, tied = tied,
		slots = LC.EQUIP_SLOTS[equipLoc or ""] or {},
		council = LC:IsOwner() or LC:IsCouncil(nil, ctx, s.team),
	}

	PaintItem(win, win.Icon, win.ItemName, s)
	win.Index:SetText((s.n and s.t) and LK("LC_ITEM_OF", "Item %d of %d"):format(s.n, s.t) or "")
	win.Counts:SetText(W.SafeText(LK("LC_COUNTS", "Replies: %d. Passed: %d."):format(#list + #passed, #passed)))
	win.Passed:SetText(#passed > 0 and W.SafeText(LK("LC_PASSED", "Passed: %s"):format(concat(passed, ", "))) or "")
	win.Heads.roll:SetShown(s.tb and true or false)

	local selected = false
	for i, data in ipairs(list) do
		PaintRow(RowAt(i), data, s, view)
		if data.name == win.selected then selected = true end
	end
	for i = #list + 1, #win.Rows do win.Rows[i]:Hide() end
	if not selected then win.selected = nil end
	win.Empty:SetShown(#list == 0)
	win.List.ScrollChild:SetHeight(math.max(1, #list * ROW_H))
	win.List:UpdateRail()

	PaintFooter(s, view, selected)
	UpdateTimer(win)
end

function Paint()
	local s = LC:Current()
	if awardWin and awardWin:IsShown() then
		if not (LC.session and LC.session.cid == awardWin.cid) then awardWin:Hide() end
	end
	if not (win and win:IsShown()) then return end
	if IsEnded(s) then win:Hide(); return end
	PaintVoting(s)
end

function LC:ShowVoting()
	local s = self:Current()
	if IsEnded(s) then return end
	win = win or Build()
	if win:IsShown() then
		CommDKP:FocusWindow(win)
	else
		win:Show()                                                    -- the floater registry focuses it
	end
	Paint()
end

LC:OnChange(SchedulePaint)
