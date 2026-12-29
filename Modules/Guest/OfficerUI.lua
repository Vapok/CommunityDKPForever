--[[
	Guild Guest Pass, officer side: the Guest Access window (AD-91 §8, UX §1.2, CDKP-091 chunk 91-30).
	Guest Code card, Requests tab and Pass holders tab for the selected Guild Team. Built on first open, officers only
	(checked at build and at every press). Reads Pass, acts through HostAccess; End Pass calls Pass:EndPass.
	Loads after Guest.Labels.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local GS = CommDKP.GuildSync
local Guest = CommDKP.Guest
local Pass, Host = Guest.Pass, Guest.HostAccess
local W = CommDKP.Widgets

Guest.OfficerUI = Guest.OfficerUI or {}
local UI = Guest.OfficerUI

local WIN_W, WIN_H = 480, 412
local LIST_W, LIST_H, ROW_H = 456, 232, 38
local RAIL_GAP = 16
local BTN_H = 22
local RESEND_COOLDOWN = 60          -- Pass.lua's own limit; here it only greys the button
local END_POPUP = "CDKP_GUEST_END_PASS"

local function Now() return math.floor(GetServerTime()) end

local Allowed = GS.GM(function()
	return core.Initialized == true and core.IsOfficer == true and Pass:Ready() == true and not GS.Journal.readOnly
end)

-- May this player use Guest Access right now?
function UI:Available() return Allowed() end

local function SelectedTeam() return tostring(CommDKP:GetCurrentTeamIndex()) end

local function TeamName(idx) return W.StripEscapes(GS.TeamInfo.TeamName(idx)) end

-- [lower(full name)] = roster row of team idx
local function RosterRows(idx)
	local out = {}
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true, idx)
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		local n = type(row) == "table" and CommDKP.PRM.Store.CanonicalName(row.player)
		if n then out[n:lower()] = row end
	end
	return out
end

-- Open requests of team idx, without players who have joined the guild since.
local Requests = GS.GM(function(idx)
	local out = {}
	for _, q in ipairs(Pass:Requests(idx)) do
		if CommDKP:IsGuildMember(q.n) ~= true then out[#out + 1] = q end
	end
	return out
end)

function UI:Requests(idx) return Requests(tostring(idx)) end

local function Age(since)
	local s = math.max(0, Now() - (since or 0))
	if s < 3600 then return math.max(1, math.floor(s / 60)) .. "m" end
	if s < 86400 then return math.floor(s / 3600) .. "h" end
	return math.floor(s / 86400) .. "d"
end

local function Day(at) return (date("%d %b", at):gsub("^0", "")) end

local function PaintName(fs, name, class)
	local c = class and CommDKP:GetCColors(class)
	if type(c) == "table" and c.hex then
		fs:SetText("|c" .. c.hex .. W.SafeText(name) .. "|r")
		fs:SetTextColor(1, 1, 1, 1)
	else
		fs:SetText(W.SafeText(name))
		fs:SetTextColor(W.Colour("textMuted"))
	end
end

-- A failed action. "state"/"cooldown" need no line: the redraw shows what is true now.
local function Report(ok, why, name)
	if ok then return end
	if why == "notready" or why == "unhealthy" then
		CommDKP:Print(L.GUEST_SYNC_NOT_READY)
	elseif why == "member" then
		CommDKP:Print(L.GUEST_INVITE_MEMBER:format(name, CommDKP:GetGuildName()))
	elseif why == "active" then
		CommDKP:Print(L.GUEST_INVITE_HAS_PASS:format(name))
	end
end

-- The officer gate of every press: a demoted officer's window just closes.
local function Gate()
	if Allowed() then return true end
	if UI.frame then UI.frame:Hide() end
	return false
end

local function Act(method, idx, name)
	if not Gate() then return end
	Host[method](Host, idx, name, function(ok, why) Report(ok, why, name) end)
	UI:Refresh()
end

------------------------------------------------
-- End Pass (§2.4, AC-91.42)
------------------------------------------------
local function EndPass(data)
	if not (data and Gate()) then return end
	Pass:EndPass(data.idx, data.name, function(ok, why)
		if ok then CommDKP:Print(L.GUEST_MSG_ENDED:format(data.name, TeamName(data.idx)))
		else Report(false, why, data.name) end
	end)
	UI:Refresh()
end

local function ConfirmEndPass(idx, name)
	if not Gate() then return end
	StaticPopupDialogs[END_POPUP] = StaticPopupDialogs[END_POPUP] or {
		text = "%s",                 -- names go in as an argument, never as part of a format string
		button1 = L.GUEST_END_PASS,
		button2 = CANCEL,
		OnAccept = function(self, data) EndPass(data or self.data) end,
		timeout = 0,
		whileDead = true,
		hideOnEscape = true,
		preferredIndex = 3,
	}
	StaticPopup_Show(END_POPUP, L.GUEST_END_PASS_TITLE .. "\n\n" .. L.GUEST_END_PASS_BODY:format(name, TeamName(idx)),
		nil, { idx = idx, name = name })
end

------------------------------------------------
-- rows
------------------------------------------------
local function RowButton(row, width, right, key)
	local b = W.CreateButton(row, "", function(self) if self.run then self.run() end end, { width = width })
	b:SetHeight(BTN_H)
	b:SetPoint("RIGHT", row, "RIGHT", right, 0)
	b:HookScript("OnEnter", function(self)
		if not (self.tip and GameTooltip) then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(self.tip)
		GameTooltip:Show()
	end)
	b:HookScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
	row[key] = b
	return b
end

local function BuildRow(list, i)
	local row = CreateFrame("Frame", nil, list)
	row:SetSize(LIST_W - RAIL_GAP, ROW_H)
	row:SetPoint("TOPLEFT", list, "TOPLEFT", 0, -(i - 1) * ROW_H)
	W.StyleRow(row, i)
	local function Line(key, role, y, colour)
		local fs = W.CreateText(row, role, nil, "LEFT", colour)
		fs:SetPoint("TOPLEFT", row, "TOPLEFT", 8, y)
		if fs.SetWordWrap then fs:SetWordWrap(false) end
		row[key] = fs
	end
	Line("Name", "body", -5)
	Line("Sub", "caption", -21, "textMuted")
	row.Icon = row:CreateTexture(nil, "ARTWORK")
	row.Icon:SetSize(10, 10)
	row.Icon:SetPoint("LEFT", row, "LEFT", 212, 0)
	row.Status = W.CreateText(row, "caption", nil, "LEFT")
	row.Status:SetPoint("LEFT", row, "LEFT", 226, 0)
	row.Note = W.CreateText(row, "caption", nil, "LEFT", "warning")
	row.Note:SetPoint("LEFT", row, "LEFT", 8, 0)
	RowButton(row, 70, -8, "Edge")
	RowButton(row, 70, -86, "Inner")
	return row
end

local function ResetRow(row)
	for _, fs in ipairs({ row.Name, row.Sub, row.Status, row.Note }) do fs:SetText("") end
	row.Icon:Hide()
	row.kind, row.rec = nil, nil
	for _, b in ipairs({ row.Edge, row.Inner }) do
		b.run, b.tip = nil, nil
		b:SetEnabled(true)
		b:Hide()
	end
end

local function SetButton(b, text, width, run, tone)
	b:SetText(text)
	b:SetWidth(width)
	b.cdkpTone = tone
	W.PaintButton(b)
	b.run = run
	b:Show()
end

local function FillRequest(row, idx, q, roster)
	row.kind, row.rec = "request", q
	local member = roster[q.n:lower()]
	PaintName(row.Name, q.n, q.cl or (member and member.class))
	local sub
	if q.gn then
		sub = (member and L.GUEST_REQ_ON_ROSTER or L.GUEST_REQ_ADDS):format(W.StripEscapes(q.gn), Age(q.g))
	else
		sub = (member and L.GUEST_REQ_NOGUILD_ON_ROSTER or L.GUEST_REQ_NOGUILD_ADDS):format(Age(q.g))
	end
	row.Sub:SetText(sub)
	row.Name:SetWidth(246)
	row.Sub:SetWidth(246)
	SetButton(row.Edge, L.GUEST_DECLINE, 70, function() Act("Decline", idx, q.n) end)
	SetButton(row.Inner, member and L.GUEST_APPROVE or L.GUEST_ADD_APPROVE, 104,
		function() Act("Approve", idx, q.n) end, "primary")
end

local function SetStatus(row, texture, text, colour)
	row.Icon:SetTexture(texture)
	row.Icon:SetVertexColor(W.Colour(colour))
	row.Icon:Show()
	row.Status:SetText(text)
	row.Status:SetTextColor(W.Colour(colour))
end

local function FillHolder(row, idx, p, roster)
	row.kind, row.rec = "holder", p
	local member = roster[p.n:lower()]
	PaintName(row.Name, p.n, p.cl or (member and member.class))
	row.Sub:SetText(L.GUEST_GRANTED_BY:format(W.StripEscapes(p.by or p.a), Day(p.g)))
	row.Name:SetWidth(184)
	row.Sub:SetWidth(184)
	if p.st == "INV" then
		SetStatus(row, W.TEX.pip, L.GUEST_INVITE_SENT, "warning")
		SetButton(row.Inner, L.GUEST_RESEND, 70, function() Act("Resend", idx, p.n) end)
		row.Inner:SetEnabled(Now() - p.ts >= RESEND_COOLDOWN)
		SetButton(row.Edge, L.GUEST_CANCEL, 70, function() Act("Cancel", idx, p.n) end)
		row.Edge.tip = L.GUEST_CANCEL_TT
	elseif member then
		SetStatus(row, W.TEX.check, L.GUEST_ACTIVE, "positive")
	else
		SetStatus(row, W.TEX.pip, L.GUEST_NOT_ON_ROSTER, "warning")
		SetButton(row.Edge, L.GUEST_END_PASS, 70, function() ConfirmEndPass(idx, p.n) end, "caution")
	end
end

-- Teams other than idx with pending requests, as { name, count }.
local function OtherTeams(idx)
	local out, ids = {}, {}
	for t in pairs(CommDKP:GetTable(CommDKP_DB, false).teams or {}) do
		if tostring(t) ~= idx then ids[#ids + 1] = tostring(t) end
	end
	table.sort(ids, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
	for _, t in ipairs(ids) do
		local n = #Requests(t)
		if n > 0 then out[#out + 1] = { name = TeamName(t), count = n } end
	end
	return out
end

------------------------------------------------
-- window
------------------------------------------------
local function SetTitle(f, text)
	if f.SetTitle then f:SetTitle(text) end
	if f.TitleLabel then f.TitleLabel:SetText(text) end
	CommDKP:SetForeverTitle(f, text)
end

local function SelectTab(tab)
	local f = UI.frame
	if not Gate() or UI.tab == tab then return end
	UI.tab = tab
	f.Scroll:SetVerticalScroll(0)
	UI:Refresh()
end

local function Build()
	local f = CommDKP:CreateForeverWindow("CommDKPGuestAccess", WIN_W, WIN_H, L.GUEST_ACCESS,
		{ style = "window", floater = false })
	f:SetFrameStrata("DIALOG")
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

	local card = W.CreateCard(f, nil, 456, 80, { noHeader = true })
	card:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -36)
	f.CodeCard = card
	local well = CreateFrame("Frame", nil, card)
	well:SetSize(436, 24)
	well:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -16)
	local caption = W.CreateText(card, "caption", L.GUEST_CODE_CAPTION, "LEFT", "textMuted")
	caption:SetPoint("TOPLEFT", well, "BOTTOMLEFT", 0, -10)
	f.CodeCaption = caption
	f.CodeBox = CommDKP.PRM.Dialogs.CreateCodeBox(well, 0, caption)

	local function TopButton(x, onClick)
		local b = W.CreateButton(f, "", onClick, { width = 128 })
		b:SetHeight(24)
		b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -124)
		return b
	end
	f.TabRequests = TopButton(12, function() SelectTab("requests") end)
	f.TabHolders = TopButton(144, function() SelectTab("holders") end)
	f.Invite = TopButton(340, function()
		if not Gate() then return end
		local d = Guest.OfficerDialogs
		if d and d.OpenInvite then d:OpenInvite(SelectedTeam(), "") end
	end)
	f.Invite:SetText(L.GUEST_INVITE_AS)

	local host = CreateFrame("Frame", nil, f)
	host:SetSize(LIST_W, LIST_H)
	host:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -147)
	f.Scroll = W.CreateScrollRegion(host, { step = ROW_H })
	f.Scroll:SetPoint("TOPLEFT", host, "TOPLEFT", 0, 0)
	f.Scroll:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -RAIL_GAP, 0)
	f.List = f.Scroll.ScrollChild
	f.List:SetSize(LIST_W - RAIL_GAP, 1)
	f.rows = {}
	f.Empty = W.CreateText(host, "body", nil, "CENTER", "textMuted")
	f.Empty:SetPoint("CENTER", host, "CENTER", 0, 0)

	f.Footer = W.CreateText(f, "caption", nil, "LEFT", "textMuted")
	f.Footer:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -387)
	f.Footer:SetWidth(450)
	if f.Footer.SetWordWrap then f.Footer:SetWordWrap(false) end

	f:HookScript("OnHide", function() StaticPopup_Hide(END_POPUP) end)
	return f
end

-- Greys a Resend again once its cooldown is over.
local function Wake(delay)
	if UI.waking then return end
	UI.waking = true
	C_Timer.After(delay, function()
		UI.waking = false
		UI:Refresh()
	end)
end

local Draw = GS.GM(function(f)
	local idx = SelectedTeam()
	if UI.team ~= idx then
		UI.team = idx
		f.Scroll:SetVerticalScroll(0)
		StaticPopup_Hide(END_POPUP)
	end
	local name = TeamName(idx)
	SetTitle(f, L.GUEST_ACCESS_TITLE:format(name))
	f.CodeBox:SetCode(Host:CodeText(idx) or "")

	local requests, holders, roster = Requests(idx), Pass:List(idx), RosterRows(idx)
	f.TabRequests:SetText(L.GUEST_TAB_REQUESTS:format(#requests))
	f.TabHolders:SetText(L.GUEST_TAB_HOLDERS:format(#holders))
	local onRequests = UI.tab ~= "holders"
	for b, on in pairs({ [f.TabRequests] = onRequests, [f.TabHolders] = not onRequests }) do
		b.cdkpTone = on and "primary" or nil
		W.PaintButton(b)
	end

	local n = 0
	local function NextRow()
		n = n + 1
		local row = f.rows[n]
		if not row then
			row = BuildRow(f.List, n)
			f.rows[n] = row
		end
		ResetRow(row)
		row:Show()
		return row
	end

	if onRequests then
		for _, q in ipairs(requests) do FillRequest(NextRow(), idx, q, roster) end
		for _, t in ipairs(OtherTeams(idx)) do
			local row = NextRow()
			row.kind = "other"
			row.Note:SetText(L.GUEST_REQ_OTHER_TEAM:format(t.name, t.count))
		end
		f.Empty:SetText(L.GUEST_REQ_EMPTY)
		f.Empty:SetShown(#requests == 0)
		f.Footer:SetText(L.GUEST_REQ_FOOTER)
	else
		local wait
		for _, p in ipairs(holders) do
			FillHolder(NextRow(), idx, p, roster)
			local left = p.st == "INV" and RESEND_COOLDOWN - (Now() - p.ts) or 0
			if left > 0 and (not wait or left < wait) then wait = left end
		end
		if wait then Wake(wait + 1) end
		f.Empty:SetText(L.GUEST_HOLDERS_EMPTY)
		f.Empty:SetShown(#holders == 0)
		f.Footer:SetText(L.GUEST_HOLDERS_FOOTER:format(name))
	end
	for i = n + 1, #f.rows do f.rows[i]:Hide() end
	f.List:SetHeight(math.max(1, n * ROW_H))
	f.Scroll:UpdateRail()
end)

-- Redraws an open window; closes it once this player may no longer use it.
function UI:Refresh()
	local f = UI.frame
	if not (f and f:IsShown() and Gate()) then return end
	Draw(f)
end

-- true when the window is on screen.
function UI:Open()
	if not Allowed() then
		if core.IsOfficer == true then CommDKP:Print(L.GUEST_SYNC_NOT_READY) end
		return false
	end
	if not UI.frame then
		UI.frame = Build()
		UI.tab = "requests"
	end
	UI.frame:Show()
	UI:Refresh()
	return true
end

function UI:Toggle()
	if UI.frame and UI.frame:IsShown() then
		UI.frame:Hide()
		return false
	end
	return UI:Open()
end

------------------------------------------------
-- following changes
------------------------------------------------
local function Follow() xpcall(function() UI:Refresh() end, geterrorhandler()) end

Pass:Subscribe(Follow)
Host:Subscribe(function(event)
	-- never claims the outcome: the chat line (or the chunk 91-31 dialog) still reports it
	if event == "undelivered" or event == "answered" then Follow() end
end)
if hooksecurefunc and type(CommDKP.SetCurrentTeam) == "function" then
	hooksecurefunc(CommDKP, "SetCurrentTeam", Follow)
end

if CreateFrame and not UI.events then
	local queued = false
	local ev = CreateFrame("Frame")
	UI.events = ev
	ev:RegisterEvent("GUILD_ROSTER_UPDATE")
	ev:SetScript("OnEvent", function()
		if queued or not (UI.frame and UI.frame:IsShown()) then return end
		queued = true
		C_Timer.After(1, function()
			queued = false
			Follow()
		end)
	end)
end
