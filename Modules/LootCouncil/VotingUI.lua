--[[
	Loot Council voting and award windows (AD-86 §5.4-5.5, §6.1, §6.3, §7, CDKP-084 chunk 86Q): LC:ShowVoting().
	Paints LC:Current() and acts through Session.lua. The award commits through CommDKP:GateCommit. No SavedVariables
	writes of its own. With 2+ copies (AD-98 §8.2) the owner picks winners, up to the count, and the multi Award window
	commits them through CommDKP:AwardItems. Frames are built on first show. Load order: after Modules/LootCouncil/ResponseUI.lua.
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
local MULTI_W, MULTI_ROW_H, CHIP_ROW_H = 560, 34, 22
local ITEM_W = 520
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

local win, awardWin, multiWin, paintPending, infoFrame, infoWaiting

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
	if paintPending or not ((win and win:IsShown()) or (awardWin and awardWin:IsShown())
		or (multiWin and multiWin:IsShown())) then return end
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

-- AD-98 / UX 098.1: the xN chip sits before the name, so truncation cannot drop it.
local function PaintCopyChip(f, icon, text, width, q)
	local UI = CommDKP.MultiDropUI
	if not UI then return end
	f.CopyChip = f.CopyChip or UI.CreateChip(icon:GetParent())
	f.CopyChip:SetPoint("LEFT", icon, "RIGHT", 8, 9)
	f.CopyChip:SetCount(q)
	local shift = q > 1 and 32 or 0
	text:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8 + shift, -2)
	text:SetWidth(width - 44 - shift)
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
-- AD-98 §8.2 Award window for 2+ copies: one row per pick
------------------------------------------------
local function Copies(s)
	return s and s.q or 1
end

local function PickSignature(s)
	return s.cid .. "\t" .. Copies(s) .. "\t" .. concat(s.picks or {}, "\t")
end

local function CopyWinner(it)
	if UsesRecipient(it.reason) then return it.recipient end
	return it.name
end

-- Players given 2+ copies, when duplicates are off. Bank and DE recipients never count.
local function Duplicates(items)
	local out, seen = {}, {}
	if CommDKP.RollRules.MultiDup(core.DB.modes) then return out end
	for _, it in ipairs(items) do
		if not UsesRecipient(it.reason) then
			local d = seen[it.name]
			if not d then d = { player = it.name, count = 0 }; seen[it.name] = d end
			d.count = d.count + 1
			if d.count == 2 then out[#out + 1] = d end
		end
	end
	return out
end

local function TickKey(d)
	return d.player .. "\t" .. d.count                          -- a changed count needs a new tick
end

local function EditSignature(f)
	local parts = {}
	for i, it in ipairs(f.items) do parts[i] = tostring(it.reason) .. ":" .. tostring(CopyWinner(it)) end
	return concat(parts, ",")
end

local PaintMulti

local function MultiRow(f, i)
	local row = f.rows[i]
	if row then return row end
	local content = f.Content
	row = CreateFrame("Frame", nil, content)
	row:SetSize(MULTI_W - 24, MULTI_ROW_H)
	row:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(68 + (i - 1) * MULTI_ROW_H))
	row.Name = W.CreateText(row, "body", nil, "LEFT")
	row.Name:SetPoint("LEFT", row, "LEFT", 0, 0)
	row.Name:SetWidth(170)
	if row.Name.SetWordWrap then row.Name:SetWordWrap(false) end
	row.Guest = GuestChip(row)
	row.Guest:SetPoint("LEFT", row, "LEFT", 172, 0)
	row.To = W.CreateText(row, "body", nil, "LEFT")
	row.To:SetPoint("LEFT", row, "LEFT", 222, 0)
	row.To:SetWidth(150)
	if row.To.SetWordWrap then row.To:SetWordWrap(false) end

	local function Dropdown(name, x, width)
		local dd = DD:Create_UIDropDownMenu(name .. i, row)
		dd:SetPoint("LEFT", row, "LEFT", x, -2)
		DD:UIDropDownMenu_SetWidth(dd, width)
		return dd
	end
	row.Recipient = Dropdown("CommDKP_LCMultiRecipient", 206, 130)
	row.Reason = Dropdown("CommDKP_LCMultiReason", 376, 120)

	local function Entry(text, value, checked, set)
		local info = DD:UIDropDownMenu_CreateInfo()
		info.text, info.arg1, info.checked = text, value, checked
		info.func = function(_, picked)
			set(picked)
			f.refused = nil
			DD:CloseDropDownMenus()
			PaintMulti()
		end
		DD:UIDropDownMenu_AddButton(info)
	end
	DD:UIDropDownMenu_Initialize(row.Recipient, function()
		local it = f.items[i]
		if not it then return end
		for _, name in ipairs(GroupMembers()) do
			Entry(name, name, name == it.recipient, function(v) it.recipient = v end)
		end
	end)
	DD:UIDropDownMenu_Initialize(row.Reason, function()
		local it = f.items[i]
		if not it then return end
		for _, def in ipairs(REASONS) do
			Entry(ReasonLabel(def[1]), def[1], def[1] == it.reason, function(v) it.reason = v end)
		end
	end)
	f.rows[i] = row
	return row
end

local function DupTick(f, i)
	local cb = W.CreateCheckbox(f.Content, nil, "", function(self)
		f.ticks[self.key] = self:GetChecked() and true or nil
		f.refused = nil
		PaintMulti()
	end)
	f.Ticks[i] = cb
	return cb
end

function PaintMulti()
	local f, s = multiWin, LC.session
	if not (f and s) then return end
	local ready = #f.items > 0
	for i, it in ipairs(f.items) do
		local row = MultiRow(f, i)
		local bank = UsesRecipient(it.reason)
		row.Name:SetText("#" .. i .. "  " .. ClassName(it.name, it.class))
		row.Guest.player = it.name
		row.Guest:SetShown(IsGuest(it.name, s, f.cdkpCtx))
		row.To:SetShown(not bank)
		row.To:SetText(ClassName(it.name, it.class))
		row.Recipient:SetShown(bank)
		DD:UIDropDownMenu_SetText(row.Recipient, W.SafeText(it.recipient or ""))
		DD:UIDropDownMenu_SetText(row.Reason, ReasonLabel(it.reason))
		row:Show()
		if not (it.reason and CopyWinner(it)) then ready = false end
	end
	for i = #f.items + 1, #f.rows do f.rows[i]:Hide() end

	local y = 68 + #f.items * MULTI_ROW_H + 4
	local dups = Duplicates(f.items)
	for i, d in ipairs(dups) do
		local cb = f.Ticks[i] or DupTick(f, i)
		cb.key = TickKey(d)
		cb.Text:SetText(LK("MULTI_DUP_ANYWAY", "Give %s %d copies anyway"):format(W.SafeText(d.player), d.count))
		cb:SetChecked(f.ticks[cb.key] and true or false)
		if not f.ticks[cb.key] then ready = false end
		cb:ClearAllPoints()
		cb:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, -y)
		cb:Show()
		y = y + 22
	end
	for i = #dups + 1, #f.Ticks do f.Ticks[i]:Hide() end

	f.Cost:ClearAllPoints()
	f.Cost:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, -y)
	y = y + 20

	if f.refused and f.refused.sig ~= EditSignature(f) then f.refused = nil end
	f.Refused:SetShown(f.refused ~= nil)
	if f.refused then
		f.Refused.Text:SetText(LK("MULTI_REFUSED", "Nothing was awarded: %s."):format(f.refused.text))
		f.Refused:ClearAllPoints()
		f.Refused:SetPoint("TOPLEFT", f.Content, "TOPLEFT", 0, -y)
		y = y + f.Refused:GetHeight() + 6
	end

	f.Award:SetText(LK("MULTI_AWARD_BTN", "Award %d Copies"):format(#f.items))
	f.Award:SetEnabled(ready)

	local h = 34 + y + 8 + W.H + (f.cdkpGrowH or 0)              -- 26 above and 8 below Content
	if f:GetHeight() ~= h then
		local left, top = f:GetLeft(), f:GetTop()
		if left and top then f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top) end
		f:SetHeight(h)
	end
end

local function CommitMulti()
	local f, s = multiWin, LC.session
	if not (s and PickSignature(s) == f.sig) then return end
	f.refused = nil
	PaintMulti()
	for _, d in ipairs(Duplicates(f.items)) do
		if not f.ticks[TickKey(d)] then return end
	end
	local copies = {}                                             -- the award as clicked (AD-40 §7.3)
	for i, it in ipairs(f.items) do
		local winner = CopyWinner(it)
		if not (it.reason and winner) then return end
		copies[i] = { player = winner, price = 0, lcr = it.reason }
	end
	local cid = s.cid
	local batch = { loot = s.link, boss = f.boss, zone = f.zone, ctx = s.ctx, n = s.q, copies = copies }
	CommDKP:GateCommit{
		action = "loot.award",
		owner = f,
		describe = ("award %d copies of %s"):format(#copies, tostring(batch.loot)),
		commit = function()
			if not (LC.session and LC.session.cid == cid) then return end
			local ok, _, text = CommDKP:AwardItems(batch)          -- records DE and ends the session itself
			if ok then
				f:Hide()
			else
				f.refused = { text = text, sig = EditSignature(f) }
				PaintMulti()
			end
		end,
	}
end

local function BuildMulti()
	local f, content = CommDKP:CreateForeverWindow("CommDKP_LCAwardMulti", MULTI_W, AWARD_H,
		LK("LC_AWARD_TITLE", "Award Item"), { style = "window" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
	W.BindWindowTeam(f, function(self) return LC.CtxFor(self) end)
	f.Icon, f.ItemName = ItemHeader(f, content, MULTI_W - 24)

	local function Head(key, fallback, x)
		local fs = W.CreateText(content, "label", LK(key, fallback), "LEFT")
		fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, -48)
	end
	Head("LC_COL_PLAYER", "Player", 0)
	Head("LC_AWARD_TO", "Award to", 222)
	Head("LC_REASON", "Award Reason", 392)

	f.rows, f.Ticks, f.items, f.ticks = {}, {}, {}, {}
	f.Cost = W.CreateText(content, "caption", LK("LC_COST_NONE", "Cost: none. No DKP changes."), "LEFT", "textMuted")
	f.Refused = CommDKP.MultiDropUI.CreateRefusedStrip(content, MULTI_W - 24)

	local cancel = W.CreateButton(content, CANCEL or "Cancel", function() f:Hide() end, { width = 100, tone = "secondary" })
	cancel:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0)
	f.Award = W.CreateButton(content, "", CommitMulti, { width = 150, tone = "primary" })
	f.Award:SetPoint("RIGHT", cancel, "LEFT", -8, 0)

	f:HookScript("OnHide", function(self)
		HideTooltip()
		DD:CloseDropDownMenus()
		if not self:IsShown() then CommDKP:CancelGate(self) end
	end)
	return f
end

local function ShowMulti()
	local s = LC.session
	if not (s and LC:IsOwner() and #s.picks > 0) then return end
	if awardWin then awardWin:Hide() end
	multiWin = multiWin or BuildMulti()
	local f = multiWin
	CommDKP:CancelGate(f)                                             -- a re-fill voids an open confirmation
	f.sig, f.cdkpCtx, f.refused, f.ticks, f.items = PickSignature(s), s.ctx, nil, {}, {}
	local me = CommDKP:GetPlayerName()
	for i, name in ipairs(s.picks) do
		local row = s.rows[name]
		-- D-98.16: a pick who now passes has no reason; Award stays disabled until the owner sets one
		f.items[i] = { name = name, class = row and row.cl, recipient = me,
			reason = row and LC.RESPONSES[row.r].lcr }
	end
	local args = core.DB.bossargs
	f.boss = (CommDKP.GetLootSourceName and CommDKP:GetLootSourceName()) or args.LastKilledBoss
	f.zone = args.CurrentRaidZone
	PaintItem(f, f.Icon, f.ItemName, s)
	PaintCopyChip(f, f.Icon, f.ItemName, MULTI_W - 24, Copies(s))
	if f:IsShown() then CommDKP:FocusWindow(f) else f:Show() end
	W.RepaintWindowTeam(f)
	PaintMulti()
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
	local ranks = view.ranks[name]                              -- AD-98: a rank chip replaces Vote on a picked row
	if ranks then
		row.Rank = row.Rank or Chip(row, COLUMNS[#COLUMNS][2])
		PaintChip(row.Rank, concat(ranks, " "), HexRGB("FFD100"))
		row.Vote:Hide()
	elseif row.Rank then
		row.Rank:Hide()
	end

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
	f.Award = Button(LK("LC_AWARD", "Award..."), 110, "primary", function()
		if Copies(LC.session) > 1 then ShowMulti() else ShowAward(f.selected) end
	end)
	f.AddWinner = Button(LK("MULTI_LC_ADD", "Add Winner"), 100, "secondary", function() LC:AddPick(f.selected) end)
	f.AddWinner:SetPoint("RIGHT", f.Award, "LEFT", -8, 0)
	f.AddWinner:Hide()
	if f.AddWinner.SetMotionScriptsWhileDisabled then f.AddWinner:SetMotionScriptsWhileDisabled(true) end
	f.AddWinner:HookScript("OnEnter", function(self)
		local s = LC.session
		local tip = s and #s.picks >= Copies(s) and Tooltip(self)
		if tip then
			tip:SetText(W.SafeText(LK("MULTI_LC_ALL_ASSIGNED", "All copies assigned. Remove one to change it.")), 1, 1, 1, 1, true)
			tip:Show()
		end
	end)
	f.AddWinner:HookScript("OnLeave", HideTooltip)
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

	f.Icon, f.ItemName = ItemHeader(f, content, ITEM_W)
	f.Index = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.Index:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -2)
	f.Timer = W.CreateText(content, "caption", nil, "RIGHT", "textMuted")
	f.Timer:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -20)
	f.Counts = W.CreateText(content, "caption", nil, "LEFT", "textMuted")
	f.Counts:SetPoint("TOPLEFT", content, "TOPLEFT", 44, -22)
	local UI = CommDKP.MultiDropUI
	if UI then                                                   -- UX 098.12 A: shown to the owner, at x1 too
		f.Copies = UI.CreateStepper(content, function(n) LC:SetCopies(n) end)
		f.Copies.ttKey = "MULTI_LC_COPIES_TT"
		f.Copies:SetPoint("LEFT", f.Counts, "RIGHT", 16, 0)
		f.Copies:SetFrameLevel((content:GetFrameLevel() or 0) + 5)   -- above the item header's hover button
		f.Copies:Hide()
	end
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

	-- AD-98: the owner's winner strip, between the list and the buttons
	f.PickLabel = W.CreateText(content, "label", nil, "LEFT")
	f.PickLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -(76 + ROW_H * VISIBLE_ROWS + 12))
	f.PickChips = {}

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

local function PickChip(i)
	local chip = win.PickChips[i]
	if chip then return chip end
	chip = CreateFrame("Button", nil, win.Content)
	chip:SetHeight(18)
	chip.Edges = CommDKP:CreatePixelBorder(chip, C("trimQuiet"))
	chip.Text = W.CreateText(chip, "caption", nil, "CENTER")
	chip.Text:SetPoint("CENTER")
	chip:SetScript("OnClick", function() LC:RemovePick(i) end)
	win.PickChips[i] = chip
	return chip
end

-- "Winners k/q" and one removable chip per pick, wrapping inside the list width. Amber: the pick now passes.
local function PaintPicks(s, picks, q)
	win.PickLabel:SetShown(q > 1)
	local count = 0
	if q > 1 then
		win.PickLabel:SetText(LK("MULTI_LC_WINNERS", "Winners %d/%d"):format(#picks, q))
		local left = (win.PickLabel:GetStringWidth() or 0) + 10
		local x, y = left, 76 + ROW_H * VISIBLE_ROWS + 9
		for i, name in ipairs(picks) do
			local chip, row = PickChip(i), s.rows[name]
			local passed = row ~= nil and row.r == "pass"
			chip.passed = passed
			chip.Text:SetText("#" .. i .. " " .. W.SafeText(name) .. "  x")
			Colour(chip.Text, passed and "warning" or "text")
			CommDKP:SetPixelBorderColor(chip.Edges, C(passed and "warning" or "trimQuiet"))
			local width = (chip.Text:GetStringWidth() or 0) + 12
			chip:SetWidth(width)
			if x > left and x + width > LIST_W then x, y = left, y + CHIP_ROW_H end
			chip:ClearAllPoints()
			chip:SetPoint("TOPLEFT", win.Content, "TOPLEFT", x, -y)
			chip:Show()
			x = x + width + 4
			count = i
		end
	end
	for i = count + 1, #win.PickChips do win.PickChips[i]:Hide() end
end

local function PaintFooter(s, view, selected)
	local owner = LC:IsOwner()
	local rolls = owner and s.tb and true or false
	win.Award:SetShown(owner)
	win.Skip:SetShown(owner)
	win.Roll:SetShown(rolls)
	win.Reroll:SetShown(rolls)
	win.Clear:SetShown(rolls)
	local q = owner and Copies(s) or 1
	local picks = s.picks or {}
	win.AddWinner:SetShown(q > 1)
	win.AddWinner:SetEnabled(selected and #picks < q)
	win.Skip:ClearAllPoints()
	win.Skip:SetPoint("RIGHT", q > 1 and win.AddWinner or win.Award, "LEFT", -8, 0)
	if q > 1 then
		win.Award:SetText(LK("MULTI_LC_AWARD", "Award %d..."):format(#picks))
		win.Award:SetEnabled(#picks > 0)
	else
		win.Award:SetText(LK("LC_AWARD", "Award..."))
		win.Award:SetEnabled(selected)
	end
	PaintPicks(s, picks, q)
	if win.Copies then
		win.Copies:SetShown(owner)
		local box = win.Copies.Box
		if owner and not (box.HasFocus and box:HasFocus()) then
			win.Copies:SetValue(Copies(s), true, s.found)
			win.Copies.Minus:SetEnabled(Copies(s) > math.max(1, #picks))
		end
	end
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
		council = LC:IsOwner() or LC:IsCouncil(nil, ctx, s.team), ranks = {},
	}
	if LC:IsOwner() and Copies(s) > 1 then
		for i, name in ipairs(s.picks) do
			view.ranks[name] = view.ranks[name] or {}
			view.ranks[name][#view.ranks[name] + 1] = "#" .. i
		end
	end

	PaintItem(win, win.Icon, win.ItemName, s)
	PaintCopyChip(win, win.Icon, win.ItemName, ITEM_W, Copies(s))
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
		if not (LC.session and LC.session.cid == awardWin.cid) or Copies(LC.session) > 1 then awardWin:Hide() end
	end
	if multiWin and multiWin:IsShown() then
		local session = LC.session
		if not (session and Copies(session) > 1 and PickSignature(session) == multiWin.sig) then multiWin:Hide() end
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
