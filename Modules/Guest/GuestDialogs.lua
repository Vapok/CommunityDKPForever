--[[
	Guild Guest Pass, guest side dialogs (AD-91 §8, UX §2.2-§2.3 and §4, CDKP-091 chunk 91-33): Redeem Guild Guest
	Code, Accept Guest Invite, the "Guest Pass ended" / "Welcome to <guild>" notices and the Delete Guest Team confirm.
	All are built on first open and none opens in combat or an encounter: they are held and shown afterwards.
	A notice is a removed / joined entry of chars[me].note; it stays saved until one of its buttons is pressed.
	Loads after Guest.OfficerDialogs.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L
local Guest = CommDKP.Guest
local Store, Pull, Access = Guest.Store, Guest.Pull, Guest.Access
local W = CommDKP.Widgets

Guest.GuestDialogs = Guest.GuestDialogs or {}
local UI = Guest.GuestDialogs

local CODE_MAX = 255
local MARK_YES = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t  "
local MARK_NO = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:14|t  "

local offerQueue = {}                    -- offer keys waiting to be shown
local wanted = {}                        -- user-opened dialogs held by combat: { redeem = text } / { delete = gid }
local noAnswerAt = {}                    -- [token] = GetTime() when every officer stayed silent (Retry countdown)
local acked = setmetatable({}, { __mode = "k" })     -- notes acknowledged this session (a read-only store keeps them)

local function Locked() return InCombatLockdown() or CommDKP:IsMessagingRestricted() end
local function Safe(s) return W.SafeText(s or "") end
local function Shown(f) return f ~= nil and f:IsShown() end

local Flush

local TRAY_KIND = "guestinvite"
local parked = {}                        -- [offer key] = true: has a row in the toast tray

-- Drops the tray row of every invite that is no longer offered (answered, closed or never).
local function SyncInvites()
	local offers = Access:Offers()
	for key in pairs(parked) do
		if not offers[key] then
			parked[key] = nil
			PRM.Toasts:Withdraw(TRAY_KIND, key)
		end
	end
end

local function Window(name, width, height, title, opts)
	opts = opts or {}
	opts.style, opts.floater = "window", false
	local f = CommDKP:CreateForeverWindow(name, width, height, title, opts)
	f:SetFrameStrata("FULLSCREEN_DIALOG")
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
	-- next frame: never Show from inside OnHide
	f:HookScript("OnHide", function() C_Timer.After(0, function() Flush() end) end)
	return f
end

local function Line(f, role, y, colour, height)
	local fs = W.CreateText(f, role, nil, "LEFT", colour)
	fs:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
	fs:SetWidth(f:GetWidth() - 32)
	if height then
		fs:SetHeight(height)
		fs:SetJustifyV("TOP")
		if fs.SetWordWrap then fs:SetWordWrap(true) end
	end
	return fs
end

-- "team · <guild>" on one line, with the full names on hover when truncated (UX §0.1).
local function TeamLine(f, role, y)
	local hit = CreateFrame("Frame", nil, f)
	hit:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
	hit:SetSize(f:GetWidth() - 32, 16)
	hit.Text = W.CreateText(hit, role, nil, "LEFT", "text")
	hit.Text:SetPoint("LEFT", hit, "LEFT", 0, 0)
	hit:EnableMouse(true)
	hit:SetScript("OnEnter", function(self)
		if self.truncated then CommDKP:ShowGuestTeamTooltip(self, self.team, self.guild) end
	end)
	hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
	function hit:Set(team, guild)
		self.team, self.guild = team or "", guild or ""
		local _, truncated = CommDKP:GuestTeamLabel(self.team, self.guild, self:GetWidth(), self.Text)
		self.truncated = truncated
		self:Show()
	end
	return hit
end

local function OpenMode(mode, teamId)
	CommDKP:SetUIMode(mode, { teamId = teamId, persist = true })
	local ui = CommDKP:GetMainWindow()
	if ui and not ui:IsShown() then CommDKP:Toggle() end
end

------------------------------------------------
-- Redeem Guild Guest Code (UX §2.2)
------------------------------------------------
local function Whispers(names)
	local format = L["GUEST_WHISPERS_" .. #names]
	return format:format(Safe(names[1]), Safe(names[2]), Safe(names[3]))
end

-- what the box and the flow say: message, colour, button label, enabled, press
local function RedeemView(text)
	local none = { "", "textMuted", L.GUEST_REQUEST, false }
	if (text or ""):match("^%s*$") then return none end
	local code, why = Guest.ParseCode(text)
	if not code then
		if why == "team" then
			return { L.GUEST_IS_TEAM_CODE, "warning", L.GUEST_JOIN_TEAM, true, function()
				UI.redeem:Hide()
				PRM.Dialogs:OpenJoin()
				local join = _G.CommDKP_TeamJoin
				if join and join.Entry then join.Entry.Code:SetText(text) end
			end }
		end
		return { L.GUEST_NOT_CODE, "warning", L.GUEST_REQUEST, false }
	end

	local tok = code.tok
	local s = Access:State(tok)
	local state = s and s.state
	if state == "member" then
		return { L.GUEST_IS_MEMBER:format(Safe(s.guild)), "warning", L.GUEST_OPEN_GUILD, true, function()
			UI.redeem:Hide()
			OpenMode("GM")
		end }
	elseif (state == "have" or state == "granted") and s.gid and Store:Held(s.gid) then
		return { L.GUEST_ALREADY:format(Safe(s.team), Safe(s.guild)), "textMuted", L.GUEST_VIEW_TEAM, true, function()
			UI.redeem:Hide()
			OpenMode("PRM", s.gid)
		end }
	elseif state == "checking" then
		return { Whispers(code.names), "textMuted", L.GUEST_ASKING, false }
	elseif state == "asking" then
		-- s.prev outlives a Retry, so the officer's position decides
		local message = s.i > 1 and L.GUEST_ASKING_NEXT:format(Safe(s.prev), Safe(s.name), s.i, s.n) or Whispers(code.names)
		return { message, "textMuted", L.GUEST_ASKING, false }
	elseif state == "wait" then
		return { L.GUEST_WAITING_APPROVAL, "textMuted", L.GUEST_WAITING, false }
	elseif state == "declined" then
		return { L.GUEST_DECLINED, "negative", L.GUEST_REQUEST, false }
	elseif state == "noanswer" then
		local left = noAnswerAt[tok] and math.ceil(noAnswerAt[tok] + Access.RETRY_COOLDOWN - GetTime()) or 0
		local label = left > 0 and L.GUEST_RETRY_WAIT:format(math.floor(left / 60), left % 60) or L.GUEST_RETRY
		return { L.GUEST_NO_ANSWER, "warning", label, left <= 0, function() Access:Retry(tok) end, tick = left > 0 }
	end
	return { Whispers(code.names), "textMuted", L.GUEST_REQUEST, true, function() Access:Redeem(text) end }
end

local Render

local function Tick()
	local f = UI.redeem
	if f.ticking then return end
	f.ticking = true
	C_Timer.After(1, function()
		f.ticking = nil
		if f:IsShown() then Render() end
	end)
end

function Render()
	local f = UI.redeem
	if not f then return end
	local v = RedeemView(f.Code:GetText())
	f.Message:SetText(v[1])
	f.Message:SetTextColor(W.Colour(v[2]))
	f.Primary:SetText(v[3])
	f.Primary:SetEnabled(v[4])
	f.press = v[4] and v[5] or nil
	if v.tick then Tick() end
end

local function Press()
	local f = UI.redeem
	if f.press then f.press() end
	if f:IsShown() then Render() end
end

local function BuildRedeem()
	local f = Window("CommDKPGuestRedeem", 420, 200, L.GUEST_REDEEM_TITLE)
	Line(f, "label", -36, "text"):SetText(L.GUEST_REDEEM_INTRO)

	local eb = CreateFrame("EditBox", nil, f)
	eb:SetSize(388, 24)
	eb:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -54)
	eb:SetAutoFocus(false)
	eb:SetMaxLetters(CODE_MAX)
	W.StyleEditBox(eb, { placeholder = L.GUEST_REDEEM_PLACEHOLDER })
	eb:HookScript("OnTextChanged", Render)
	eb:SetScript("OnEnterPressed", Press)
	eb:SetScript("OnEscapePressed", function() f:Hide() end)
	f.Code = eb

	f.Message = Line(f, "caption", -86, "textMuted", 40)

	f.Close = W.CreateButton(f, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	f.Close:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	f.Primary = W.CreateButton(f, L.GUEST_REQUEST, Press, { width = 130, tone = "primary" })
	f.Primary:SetPoint("RIGHT", f.Close, "LEFT", -8, 0)
	return f
end

-- text is optional (the Join dialog passes the code it was given). true when the dialog is on screen.
function UI:OpenRedeem(text)
	if Locked() then
		wanted.redeem = text or ""
		return false
	end
	UI.redeem = UI.redeem or BuildRedeem()
	local f = UI.redeem
	f.Code:SetText(text or "")
	f:Show()
	f:Raise()
	Render()
	if (text or "") == "" then f.Code:SetFocus() else f.Code:ClearFocus() end
	return true
end

------------------------------------------------
-- Accept Guest Invite (UX §2.3)
------------------------------------------------
local function AcceptOffer()
	local f = UI.offer
	local o = Access:Offers()[f.key]
	f:Hide()
	if not o then return SyncInvites() end
	local ok, why = Access:Accept(o.key)
	SyncInvites()
	if not ok and why == "member" then CommDKP:Print(L.GUEST_OFFER_MEMBER:format(o.by)) end
end

local function NeverOffer()
	local f = UI.offer
	Access:Never(f.key)             -- emits nothing and drops every offer from that officer
	SyncInvites()
	f:Hide()
end

local function BuildOffer()
	local f = Window("CommDKPGuestOffer", 420, 248, L.GUEST_OFFER_TITLE)
	f.Team = TeamLine(f, "heading", -38)
	f.From = Line(f, "body", -62, "text")
	local y = -86
	for _, check in ipairs({ { MARK_YES, L.GUEST_OFFER_VIEW }, { MARK_YES, L.GUEST_OFFER_SCHEDULE },
		{ MARK_YES, L.GUEST_OFFER_BID }, { MARK_NO, L.GUEST_NO_OFFICER } }) do
		Line(f, "body", y, "textMuted"):SetText(check[1] .. check[2])
		y = y - 20
	end
	f.Accept = W.CreateButton(f, L.GUEST_ACCEPT, AcceptOffer, { width = 110, tone = "primary" })
	f.Accept:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 12)
	f.NotNow = W.CreateButton(f, L.GUEST_NOT_NOW, function() f:Hide() end, { width = 100 })
	f.NotNow:SetPoint("LEFT", f.Accept, "RIGHT", 8, 0)
	f.Never = W.CreateButton(f, "", NeverOffer, { width = 162 })
	f.Never:SetPoint("LEFT", f.NotNow, "RIGHT", 8, 0)
	return f
end

local function ShowOffer(o)
	UI.offer = UI.offer or BuildOffer()
	local f = UI.offer
	f.key = o.key
	f.Team:Set(o.team, o.guild)
	f.From:SetText(L.GUEST_OFFER_FROM:format(Safe(o.by)))
	f.Never:SetText(L.GUEST_NEVER:format(Safe(o.by)))
	f:Show()
	f:Raise()
end

local function Queue(key)
	for _, k in ipairs(offerQueue) do
		if k == key then return end
	end
	offerQueue[#offerQueue + 1] = key
end

-- The invite dialog for a pending offer (also the toast tray's way back after Not Now).
function UI:OpenOffer(key)
	if not Access:Offers()[key] then return false end
	Queue(key)
	Flush()
	return Shown(UI.offer) and UI.offer.key == key
end

------------------------------------------------
-- notices: removed from the roster, joined the guild (UX §4)
------------------------------------------------
local function Unread()
	local c = Store:Char()
	local out = {}
	for _, note in ipairs(c and type(c.note) == "table" and c.note or {}) do
		if type(note) == "table" and (note.k == "removed" or note.k == "joined") and not acked[note] then
			out[#out + 1] = note
		end
	end
	return out
end

local function Acknowledge(notes)
	local seen = {}
	for _, note in ipairs(notes) do seen[note], acked[note] = true, true end
	local c = Store:Char()
	if not c or Store.readOnly or type(c.note) ~= "table" then return end
	for i = #c.note, 1, -1 do
		if seen[c.note[i]] then table.remove(c.note, i) end
	end
end

local function Dismiss()
	local f = UI.notice
	Acknowledge(f.notes or {})
	f.notes = nil
	f:Hide()
end

local function BuildNotice()
	-- no close button and no Escape: only a button acknowledges it
	local f = Window("CommDKPGuestNotice", 318, 170, L.GUEST_ENDED_TITLE, { noClose = true, escape = false })
	f.Teams = {}
	f.Body = Line(f, "body", -58, "textMuted", 40)
	f.OK = W.CreateButton(f, L.GUEST_OK, Dismiss, { width = 90 })
	f.OK:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	f.Guild = W.CreateButton(f, L.GUEST_OPEN_GUILD, function()
		Dismiss()
		OpenMode("GM")
	end, { width = 130, tone = "primary" })
	f.Guild:SetPoint("RIGHT", f.OK, "LEFT", -8, 0)
	return f
end

-- One dialog per removed team; all joins of one guild share a dialog.
local function ShowNotice(unread)
	local first = unread[1]
	local joined = first.k == "joined"
	local notes = { first }
	if joined then
		for i = 2, #unread do
			if unread[i].k == "joined" and unread[i].guild == first.guild then notes[#notes + 1] = unread[i] end
		end
	end
	UI.notice = UI.notice or BuildNotice()
	local f = UI.notice
	f.notes = notes
	CommDKP:SetForeverTitle(f, joined and L.GUEST_JOINED_TITLE:format(Safe(first.guild)) or L.GUEST_ENDED_TITLE)
	for i = 1, math.max(#notes, #f.Teams) do
		if notes[i] then
			f.Teams[i] = f.Teams[i] or TeamLine(f, "label", -38 - (i - 1) * 16)
			f.Teams[i]:Set(notes[i].team, notes[i].guild)
		else
			f.Teams[i]:Hide()
		end
	end
	local extra = (#notes - 1) * 16
	f:SetHeight(170 + extra)
	f.Body:ClearAllPoints()
	f.Body:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -62 - extra)
	f.Body:SetText(joined and L.GUEST_JOINED_BODY or L.GUEST_ENDED_BODY)
	f.Guild:SetShown(joined)
	f:Show()
	f:Raise()
end

------------------------------------------------
-- Delete Guest Team (confirm)
------------------------------------------------
local function BuildDelete()
	local f = Window("CommDKPGuestDelete", 318, 170, L.GUEST_DELETE_TITLE)
	f.Team = TeamLine(f, "label", -38)
	f.Body = Line(f, "body", -62, "textMuted", 40)
	f.Body:SetText(L.GUEST_DELETE_BODY)
	f.Close = W.CreateButton(f, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	f.Close:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	f.Delete = W.CreateButton(f, L.GUEST_DELETE, function()
		if Locked() then
			wanted.delete = f.gid
		else
			Access:DeleteTeam(f.gid)
		end
		f:Hide()
	end, { width = 100, tone = "primary" })
	f.Delete:SetPoint("RIGHT", f.Close, "LEFT", -8, 0)
	return f
end

-- true when the confirm is on screen.
function UI:ConfirmDelete(gid)
	if not Store:Held(gid) then return false end
	if Locked() then
		wanted.delete = gid
		return false
	end
	local rec = Store:GetTeam(gid)
	UI.delete = UI.delete or BuildDelete()
	local f = UI.delete
	f.gid = gid
	f.Team:Set(rec.meta.name, rec.guild)
	f:Show()
	f:Raise()
	return true
end

------------------------------------------------
-- held dialogs
------------------------------------------------
function Flush()
	if Locked() then return end
	if wanted.delete then
		local gid = wanted.delete
		wanted.delete = nil
		UI:ConfirmDelete(gid)
	end
	if wanted.redeem then
		local text = wanted.redeem
		wanted.redeem = nil
		UI:OpenRedeem(text)
	end
	-- a notice and an invite never stack on each other
	if Shown(UI.notice) or Shown(UI.offer) then return end
	local unread = Unread()
	if unread[1] then return ShowNotice(unread) end
	while offerQueue[1] do
		local o = Access:Offers()[table.remove(offerQueue, 1)]
		if o then return ShowOffer(o) end
	end
end

local scheduled
-- next frame: several teams can be retired by one roster update
local function Schedule()
	if scheduled then return end
	scheduled = true
	C_Timer.After(0, function()
		scheduled = nil
		Flush()
	end)
end

Pull:OnNotice(Schedule)

-- true from a "state" event: the outcome is on screen, so Access prints no chat line.
Access:Subscribe(function(event, key, info)
	if event == "joined" then return Schedule() end
	if event == "offer" then
		Queue(key)
		return Flush()
	end
	if event ~= "state" then return end
	local state = info and info.state
	noAnswerAt[key] = state == "noanswer" and GetTime() or nil

	if Shown(UI.offer) and UI.offer.key == key and state == "closed" then UI.offer:Hide() end

	if not Shown(UI.redeem) then return end
	local code = Guest.ParseCode(UI.redeem.Code:GetText())
	if not (code and code.tok == key) then return end
	-- approved while the dialog is open: go to the team (UX §2.4)
	if state == "granted" then
		UI.redeem:Hide()
		C_Timer.After(0, function() OpenMode("PRM", info.gid) end)
		return true
	end
	Render()
	return state == "declined"
end)

------------------------------------------------
-- AD-91 §13 91-35a: the generic PRM hooks
------------------------------------------------
PRM.Dialogs.foreignRedirect.guest = function(text) UI:OpenRedeem(text) end
PRM.TeamProviderRedeem = function() UI:OpenRedeem() end
PRM.TeamProviderActive = function() return Store:GetActive() end
PRM.TeamProviderCancel = function(key) Access:CancelRequest(key) end

PRM.TeamProviderPending = function()
	local out = {}
	for _, p in ipairs(Access:Pending()) do
		out[#out + 1] = { key = p.key, officer = p.by or (p.off and p.off[1]), at = p.at }
	end
	return out
end

-- The invite's way back after Not Now.
PRM.Toasts:RegisterKind(TRAY_KIND, {
	row = function(o)
		local offer = Access:Offers()[o.id]
		return L.GUEST_OFFER_FROM:format(Safe(offer and offer.by)), nil, nil, L.GUEST_ACCEPT .. "…"
	end,
	open = function(o)
		if not Access:Offers()[o.id] then return "gone" end
		return UI:OpenOffer(o.id)
	end,
})

Access:Subscribe(function(event, key)
	if event == "offer" then
		parked[key] = true
		PRM.Toasts:Park({ kind = TRAY_KIND, id = key })
	end
	SyncInvites()
end)

if CreateFrame and not UI.events then
	local f = CreateFrame("Frame")
	UI.events = f
	f:RegisterEvent("PLAYER_REGEN_ENABLED")
	f:RegisterEvent("ENCOUNTER_END")
	f:SetScript("OnEvent", function() C_Timer.After(1, Flush) end)
end
