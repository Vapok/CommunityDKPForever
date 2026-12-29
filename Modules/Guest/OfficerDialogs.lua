--[[
	Guild Guest Pass, officer side: "Invite as Guest" and "Guest invite not delivered" (AD-91 §8, UX §1.3 and §1.5,
	CDKP-091 chunk 91-31). Built on first open, officers only (checked at build and at every press). The invite goes
	through HostAccess; the fallback is one plain whisper of at most 255 bytes, sent only from its button, and never
	opens in combat or an encounter.
	Loads after Guest.OfficerUI.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local GS = CommDKP.GuildSync
local Guest = CommDKP.Guest
local Pass, Host, OfficerUI = Guest.Pass, Guest.HostAccess, Guest.OfficerUI
local W = CommDKP.Widgets

Guest.OfficerDialogs = Guest.OfficerDialogs or {}
local UI = Guest.OfficerDialogs

UI.MAX_BYTES = 255                  -- one chat message
local MIN_TEAM_CHARS = 3            -- a team name shortened below this says nothing: use the short form instead
local ELLIPSIS = "…"

local held = {}                     -- undelivered invites waiting: combat, lockdown or a dialog already open

local function Allowed() return OfficerUI:Available() end
local function Locked() return InCombatLockdown() or CommDKP:IsMessagingRestricted() end

-- no pipes: chat rejects a stray escape
local function TeamName(idx) return (W.StripEscapes(GS.TeamInfo.TeamName(idx)):gsub("|", "")) end

------------------------------------------------
-- the whisper (UX §1.5)
------------------------------------------------
-- At most n bytes of s, never splitting a character.
local function Utf8Cut(s, n)
	if #s <= n then return s end
	while n > 0 do
		local b = s:byte(n + 1)
		if b < 128 or b >= 192 then break end
		n = n - 1
	end
	return s:sub(1, n)
end

local function Chars(s) return select(2, s:gsub("[^\128-\191]", "")) end

-- The message for this team and Guest Code, or nil if it cannot fit. In order: shorten the team name, use the short
-- form, drop officer names from the end. The token and each remaining name are never cut.
function UI.Compose(team, code)
	local max = UI.MAX_BYTES
	local text = L.GUEST_WHISPER:format(team, code)
	if #text <= max then return text end

	local room = max - #L.GUEST_WHISPER:format("", code) - #ELLIPSIS
	if room > 0 then
		local cut = Utf8Cut(team, room):gsub("%s+$", "")
		if Chars(cut) >= MIN_TEAM_CHARS then return L.GUEST_WHISPER:format(cut .. ELLIPSIS, code) end
	end

	while code do
		text = L.GUEST_WHISPER_SHORT:format(code)
		if #text <= max then return text end
		code = code:match("^(.*),[^,]*$")
	end
	return nil
end

------------------------------------------------
-- shared
------------------------------------------------
local function Window(name, width, height, title)
	local f = CommDKP:CreateForeverWindow(name, width, height, title, { style = "window", floater = false })
	f:SetFrameStrata("FULLSCREEN_DIALOG")          -- above the Guest Access window
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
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

------------------------------------------------
-- Invite as Guest (UX §1.3)
------------------------------------------------
-- The player the typed text means for team idx: { note, warn, name }. name is set only if an invite may be sent.
local Judge = GS.GM(function(idx, text)
	local Store = CommDKP.PRM.Store
	local typed = Store.CanonicalName(text)
	if not typed then return {} end
	if CommDKP:IsSelf(typed) then return { note = L.GUEST_INVITE_SELF } end
	if not Store.IsFullName(typed) then return {} end
	if CommDKP:IsGuildMember(typed) == true then
		return { note = L.GUEST_INVITE_MEMBER:format(W.SafeText(typed), W.SafeText(CommDKP:GetGuildName())), warn = true }
	end
	local p = Pass:Get(idx, typed)
	if p and p.st == "ACT" then return { note = L.GUEST_INVITE_HAS_PASS:format(W.SafeText(p.n)) } end
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true, idx)
	local want = typed:lower()
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		local n = type(row) == "table" and Store.CanonicalName(row.player)
		if n and n:lower() == want then
			return { note = L.GUEST_INVITE_ON_ROSTER:format(TeamName(idx)), name = n }   -- the roster's spelling
		end
	end
	return { note = L.GUEST_INVITE_ADDS:format(TeamName(idx)), name = typed }
end)

local function Validate()
	local f = UI.invite
	local v = Judge(f.idx, f.Name:GetText() or "")
	f.Note:SetText(v.note or "")
	f.Note:SetTextColor(W.Colour(v.warn and "warning" or "textMuted"))
	f.Send:SetEnabled(v.name ~= nil)
	return v.name
end

local function SendInvite()
	local f = UI.invite
	if not Allowed() then return f:Hide() end
	local name = Validate()
	if not name then return end
	local ok, why
	Host:Invite(f.idx, name, function(a, b) ok, why = a, b end)
	if ok then return f:Hide() end
	if why == "notready" or why == "unhealthy" then CommDKP:Print(L.GUEST_SYNC_NOT_READY) end
	Validate()
end

local function BuildInvite()
	local f = Window("CommDKPGuestInvite", 420, 164, (L.GUEST_INVITE_AS:gsub(ELLIPSIS .. "$", "")))
	Line(f, "label", -36, "text"):SetText(L.GUEST_INVITE_FIELD)

	local eb = CreateFrame("EditBox", nil, f)
	eb:SetSize(388, 24)
	eb:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -54)
	eb:SetAutoFocus(false)
	eb:SetMaxLetters(64)
	W.StyleEditBox(eb)
	eb:HookScript("OnTextChanged", Validate)
	eb:SetScript("OnEnterPressed", SendInvite)
	eb:SetScript("OnEscapePressed", function() f:Hide() end)
	f.Name = eb

	f.Note = Line(f, "caption", -86, "textMuted", 28)

	f.Close = W.CreateButton(f, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	f.Close:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	f.Send = W.CreateButton(f, L.GUEST_SEND_INVITE, SendInvite, { width = 110, tone = "primary" })
	f.Send:SetPoint("RIGHT", f.Close, "LEFT", -8, 0)
	return f
end

-- name "" or nil: an empty box; otherwise pre-filled (roster menu). true when the dialog is on screen.
function UI:OpenInvite(idx, name)
	if not Allowed() then
		if core.IsOfficer == true then CommDKP:Print(L.GUEST_SYNC_NOT_READY) end
		return false
	end
	UI.invite = UI.invite or BuildInvite()
	local f = UI.invite
	f.idx = tostring(idx)
	f.Name:SetText(name or "")
	f:Show()
	f:Raise()
	Validate()
	if (name or "") == "" then f.Name:SetFocus() else f.Name:ClearFocus() end
	return true
end

------------------------------------------------
-- Guest invite not delivered (UX §1.5)
------------------------------------------------
local Flush

local function WhisperIt()
	local f = UI.undelivered
	if not Allowed() then return f:Hide() end
	if f.sent or f.info.reason == "offline" then return end
	-- false in an encounter: the button stays usable
	if not CommDKP:SendChat(f.message, "WHISPER", nil, f.info.name) then return end
	f.sent = true
	f.Whisper:SetText(L.GUEST_WHISPER_SENT)
	f.Whisper:SetEnabled(false)
end

local function BuildUndelivered()
	local f = Window("CommDKPGuestUndelivered", 440, 220, L.GUEST_UNDELIVERED_TITLE)
	f.Reason = Line(f, "body", -36, "warning")
	f.Help = Line(f, "caption", -58, "textMuted")
	f.Help:SetText(L.GUEST_UNDELIVERED_HELP)
	f.Preview = Line(f, "body", -78, "text", 96)
	f.Close = W.CreateButton(f, L.GUEST_CLOSE, function() f:Hide() end, { width = 90 })
	f.Close:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	f.Whisper = W.CreateButton(f, L.GUEST_WHISPER_BUTTON, WhisperIt, { width = 120, tone = "primary" })
	f.Whisper:SetPoint("RIGHT", f.Close, "LEFT", -8, 0)
	-- next frame: never Show from inside OnHide
	f:HookScript("OnHide", function() C_Timer.After(0, function() Flush() end) end)
	return f
end

-- "shown", "wait" (keep it for later) or "drop".
local Present = GS.GM(function(info)
	if not Allowed() then return "drop" end
	local p = Pass:Get(info.idx, info.name)
	if not (p and p.st == "INV") then return "drop" end
	if Locked() or (UI.undelivered and UI.undelivered:IsShown()) then return "wait" end
	local code = Host:CodeText(info.idx)
	local message = code and UI.Compose(TeamName(info.idx), code)
	if not message then return "drop" end
	UI.undelivered = UI.undelivered or BuildUndelivered()
	local f = UI.undelivered
	f.info, f.message, f.sent = info, message, false
	local reason = info.reason == "offline" and L.GUEST_UNDELIVERED_OFFLINE or L.GUEST_UNDELIVERED_NOANSWER
	f.Reason:SetText(reason:format(W.SafeText(info.name)))
	f.Preview:SetText(W.SafeText(message))
	f.Whisper:SetText(L.GUEST_WHISPER_BUTTON)
	f.Whisper:SetEnabled(info.reason ~= "offline")
	f:Show()
	f:Raise()
	return "shown"
end)

function Flush()
	while held[1] do
		local result = Present(held[1])
		if result == "wait" then return end
		table.remove(held, 1)
		if result == "shown" then return end
	end
end

-- Returns true only when the dialog is on screen, so HostAccess prints its chat line otherwise.
Host:Subscribe(function(event, info)
	if event ~= "undelivered" then return end
	for i = #held, 1, -1 do
		if held[i].name == info.name and held[i].idx == info.idx then table.remove(held, i) end
	end
	local result = Present(info)
	if result == "wait" then held[#held + 1] = info end
	return result == "shown"
end)

if CreateFrame and not UI.events then
	local ev = CreateFrame("Frame")
	UI.events = ev
	ev:RegisterEvent("PLAYER_REGEN_ENABLED")
	ev:RegisterEvent("ENCOUNTER_END")
	ev:SetScript("OnEvent", function()
		if held[1] then C_Timer.After(1, Flush) end
	end)
end
