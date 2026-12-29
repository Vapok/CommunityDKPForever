--[[
	CDKP-073 (AD-77 §5.3; UX §3): the Guild Mode `Team Overview` pane (ConfigTab8.GuildPane): a 28 px single-line gold
	team-name bar and the Raiding Schedule card (shared with Community via PRM.TeamInfoCards, fed by GS.TeamInfo).
	In Loot Council mode the shared Council card sits under it (AD-86 §3.4).
	No scroll region (the pane is fixed at 482). Writes go through GS.TeamInfo:Save / SetCouncil. Insecure frames only.
	CDKP-091 (AD-91 §8, UX §1.1): officers also get the Guest Access button, its pending-request badge and the
	side-tab dot. The window itself is Guest.OfficerUI.
	Loads after Modules/GuildSync/TeamInfo.lua (and after PRM/TeamInfoCards.lua, TeamTab.lua); the hooks below are
	post-hooks with no new wrap of PRM.SwitchContext / CommDKP:SetUIMode.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local GS = CommDKP.GuildSync
local L = core.L or {}
local W = CommDKP.Widgets

local GT = {}
CommDKP.GuildTeamOverview = GT

local PANE_W, PANE_H = 548, 482
local STRIP_H, STRIP_GAP, RAIL_W = 28, 8, 3
local NAME_X = 15
local GOLD = "FFD100"
local DISCARD_SECONDS = 4
local COUNCIL_ROWS = 5                                         -- AD-86 §3.4: then "+%d more" (the pane does not scroll)
local GUEST_W, GUEST_H = 132, 22
local KEY_GLYPH = "|TInterface\\Icons\\INV_Misc_Key_03:12:12|t "

local function Lk(key, fallback) return L[key] or fallback end

local function MainWindow()
	return CommDKP.GetMainWindow and CommDKP:GetMainWindow() or nil
end

function GT.Visible()
	if not (IsInGuild and IsInGuild()) then return false end
	if PRM and PRM.uiMode == "PRM" then return false end
	local f = MainWindow()
	return f ~= nil and f.cdkpEmpty ~= true
end

local function BuildStrip(pane)
	local strip = CreateFrame("Frame", nil, pane)
	strip:SetSize(PANE_W, STRIP_H)
	strip:SetPoint("TOPLEFT", pane, "TOPLEFT", 0, 0)
	if CommDKP.ApplyBackdrop and core.Backdrops and core.Backdrops.Card then
		CommDKP:ApplyBackdrop(strip, "Card", "bg1", "trimQuiet")
	end
	strip.Rail = strip:CreateTexture(nil, "ARTWORK")
	strip.Rail:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
	strip.Rail:SetPoint("BOTTOMLEFT", strip, "BOTTOMLEFT", 0, 0)
	strip.Rail:SetWidth(RAIL_W)
	strip.Rail:SetColorTexture(W.Colour(GOLD))
	strip.Name = W.CreateText(strip, "heading", nil, "LEFT")
	local path = strip.Name.GetFont and strip.Name:GetFont()
	if path and strip.Name.SetFont then strip.Name:SetFont(path, 13, "") end
	strip.Name:SetTextColor(W.Colour(GOLD))
	strip.Name:SetPoint("LEFT", strip, "LEFT", NAME_X, 0)
	strip.Name:SetPoint("RIGHT", strip, "RIGHT", -NAME_X, 0)
	if strip.Name.SetWordWrap then strip.Name:SetWordWrap(false) end
	if strip.Name.SetMaxLines then strip.Name:SetMaxLines(1) end
	return strip
end

------------------------------------------------
-- CDKP-091: Guest Access entry point (UX §1.1). Guild Mode, officers only.
------------------------------------------------
local function GuestUI()
	local Guest = CommDKP.Guest
	return Guest and Guest.OfficerUI
end

local function BuildGuestButton(strip)
	local b = W.CreateButton(strip, "", function()
		local UI = GuestUI()
		if UI then UI:Toggle() end
	end, { width = GUEST_W })
	b:SetHeight(GUEST_H)
	b:SetPoint("RIGHT", strip, "RIGHT", -6, 0)
	b:SetText(KEY_GLYPH .. Lk("GUEST_ACCESS", "Guest Access"))
	if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
	b:HookScript("OnEnter", function(self)
		if self:IsEnabled() or not GameTooltip then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText(Lk("GUEST_SYNC_NOT_READY", "Guild sync isn't ready."))
		GameTooltip:Show()
	end)
	b:HookScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

	local badge = CreateFrame("Frame", nil, b)
	badge:SetSize(18, 16)
	badge:SetPoint("TOPRIGHT", b, "TOPRIGHT", 8, 5)
	badge.Fill = badge:CreateTexture(nil, "BACKGROUND")
	badge.Fill:SetAllPoints()
	badge.Fill:SetColorTexture(W.Colour("warning"))
	badge.Text = W.CreateText(badge, "caption", nil, "CENTER")
	badge.Text:SetPoint("CENTER", badge, "CENTER", 0, 0)
	badge.Text:SetTextColor(0, 0, 0, 1)
	badge:Hide()
	b.Badge = badge
	return b
end

local function AnyPending(UI)
	for t in pairs(CommDKP:GetTable(CommDKP_DB, false).teams or {}) do
		if #UI:Requests(t) > 0 then return true end
	end
	return false
end

local function ApplyDot(show)
	local f = MainWindow()
	local side = f and f.SideTabs and f.SideTabs[8]
	if not side then return end
	local dot = side.cdkpGuestDot
	if not dot then
		if not show then return end
		dot = side:CreateTexture(nil, "OVERLAY", nil, 7)
		dot:SetSize(6, 6)
		dot:SetPoint("TOPRIGHT", side, "TOPRIGHT", -3, -3)
		dot:SetTexture(W.TEX.pip)
		dot:SetVertexColor(W.Colour("warning"))
		side.cdkpGuestDot = dot
	end
	dot:SetShown(show)
end

-- Button, badge and dot only: safe to call often, never touches the cards or their drafts.
function GT:ApplyGuest()
	local UI = GuestUI()
	local officer = UI ~= nil and core.IsOfficer == true and IsInGuild() and not (PRM and PRM.uiMode == "PRM")
	local ready = officer and UI:Available() == true
	ApplyDot(ready and AnyPending(UI) or false)

	local tab = CommDKP.ConfigTab8
	local strip = tab and tab.GuildPane and tab.GuildPane.Strip
	if not strip then return end
	local b = strip.Guest
	if not officer then
		if b then b:Hide() end
		strip.Name:SetPoint("RIGHT", strip, "RIGHT", -NAME_X, 0)
		return
	end
	if not b then
		b = BuildGuestButton(strip)
		strip.Guest = b
	end
	strip.Name:SetPoint("RIGHT", b, "LEFT", -8, 0)
	local n = ready and #UI:Requests(CommDKP:GetCurrentTeamIndex()) or 0
	b:SetEnabled(ready)
	b.cdkpTone = n > 0 and "primary" or nil
	W.StyleButton(b)                                           -- adds the primary wash on first use, then repaints
	b.Badge.Text:SetText(n > 9 and "9+" or tostring(n))
	b.Badge:SetShown(n > 0)
	b:Show()
end

local function FollowGuest() xpcall(function() GT:ApplyGuest() end, geterrorhandler()) end

function GT:Build(tab)
	if tab.GuildPane then return tab.GuildPane end
	local pane = CreateFrame("Frame", nil, tab)
	pane:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, 0)
	pane:SetSize(PANE_W, PANE_H)
	pane:Hide()
	pane.Strip = BuildStrip(pane)
	local Cards = PRM and PRM.TeamInfoCards
	if Cards then
		pane.Schedule = Cards.BuildScheduleCard(pane)
		pane.Schedule:ClearAllPoints()
		pane.Schedule:SetPoint("TOPLEFT", pane.Strip, "BOTTOMLEFT", 0, -STRIP_GAP)
	end
	pane:SetScript("OnShow", FollowGuest)
	pane:SetScript("OnHide", function(self)
		local card = self.Schedule
		if not card then return end
		if card.Note then card.Note:ClearFocus() end
		for _, r in ipairs(card.Rows or {}) do
			r.Start:ClearFocus(); r.Len:ClearFocus(); r.Label:ClearFocus()
		end
	end)
	tab.GuildPane = pane
	return pane
end

-- AD-86 §3.4: the Loot Council card under Raiding Schedule, only in Loot Council mode. The card is the shared
-- PRM.TeamInfoCards one; officers are the automatic members, so only promoted names are listed.
local function ApplyCouncil(pane, idx, TI, Cards)
	local RR = CommDKP.RollRules
	local on = RR and RR.IsLootCouncil and core.DB and RR.IsLootCouncil(core.DB.modes)
	if not (on and Cards.BuildCouncilCard and Cards.FillCouncil) then
		if pane.Council then pane.Council:Hide() end
		return
	end
	local card = pane.Council
	if not card then
		card = Cards.BuildCouncilCard(pane)
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", pane.Schedule, "BOTTOMLEFT", 0, -STRIP_GAP)
		pane.Council = card
	end
	local promoted = {}
	for i, name in ipairs(TI.CouncilList(idx)) do
		local row = TI.RosterRow(idx, name)
		promoted[i] = { name = name, class = row and row.class,
			ignored = CommDKP:IsGuildMember(name) == false }      -- CDKP-091: nil (roster not loaded) is not ignored
	end
	local model = { auto = {}, autoLine = Lk("LC_GUILD_AUTO", "Guild officers (auto)"), promoted = promoted }
	local opts = {
		canEdit = core.IsOfficer == true and not (GS.Journal and GS.Journal.readOnly),
		maxRows = COUNCIL_ROWS,
		onPromote = function(name, done) return TI:SetCouncil(idx, name, true, done) end,
		onDemote = function(name, done) return TI:SetCouncil(idx, name, false, done) end,
		resolve = function(name)
			local row = TI.RosterRow(idx, name)
			return row and row.player or nil
		end,
	}
	card:Show()
	Cards.FillCouncil(card, "g:" .. idx, model, opts)
end

function GT:Apply()
	local tab = CommDKP.ConfigTab8
	if not tab then return end
	if not GT.Visible() then
		if tab.GuildPane then tab.GuildPane:Hide() end
		GT:ApplyGuest()                                        -- the side-tab dot lives outside the pane
		return
	end
	local TI = GS and GS.TeamInfo
	local Cards = PRM and PRM.TeamInfoCards
	if not (TI and Cards) then return end
	local pane = self:Build(tab)
	local card = pane.Schedule
	if not card then return end

	local idx = tostring(CommDKP:GetCurrentTeamIndex())
	local name = TI.TeamName(idx)
	pane.Strip.Name:SetText(W.SafeText(name))

	local newId = "g:" .. idx
	local prevId, prevName = card.teamId, GT.lastName
	local wasDirty = card.dirty and card.draft ~= nil
	local editable = core.IsOfficer == true and not (GS.Journal and GS.Journal.readOnly)
	local opts = {
		info = TI.Get(idx),
		save = function(_, fields, done) return TI:Save(idx, fields, done) end,
		msgs = {
			saved = Lk("CTEAM_GSCHED_SAVED_GUILD", "Saved. Sent to your guild."),
			noedit = Lk("CTEAM_GSCHED_NOTOFFICER", "Could not save: you are no longer a guild officer."),
			notready = Lk("CTEAM_GSCHED_NOTREADY", "Guild sync is not ready yet. Try again in a moment."),
		},
		timeRole = "gold",
		setByReadOnly = true,
	}
	Cards.FillSchedule(card, newId, nil, editable, opts)
	if prevId and prevId ~= newId and wasDirty then
		local fmt = Lk("CTEAM_GSCHED_DISCARDED", "Unsaved changes to %s were discarded.")
		Cards.Notify(card, "warn", fmt:format(prevName or ""), DISCARD_SECONDS)
	end
	GT.lastName = name
	ApplyCouncil(pane, idx, TI, Cards)

	tab:SetHeight(PANE_H)
	pane:Show()
	self:ApplyGuest()
end

function GT:OnTeamChanged()
	self:Apply()
end

function GT:OnGuildState(inGuild)
	self:Apply()
	if inGuild ~= GT.lastInGuild then
		GT.lastInGuild = inGuild
		local CO = PRM and PRM.CalendarOverlay
		if CO and CO.Refresh then CO:Refresh() end
	end
end

function GT:Refresh()
	self:Apply()
end

------------------------------------------------
-- Post-hooks (AD-77 §5.3): no new wrap of SwitchContext / SetUIMode
------------------------------------------------
local function Safe(fn)
	return function() xpcall(fn, geterrorhandler()) end
end

if hooksecurefunc and type(CommDKP.SetCurrentTeam) == "function" then
	hooksecurefunc(CommDKP, "SetCurrentTeam", Safe(function() GT:OnTeamChanged() end))
end
if hooksecurefunc and PRM and PRM.TeamTab and type(PRM.TeamTab.Apply) == "function" then
	hooksecurefunc(PRM.TeamTab, "Apply", Safe(function() GT:Apply() end))
end

-- AD-86: re-fill when the looting mode enters or leaves Loot Council (same lazy registry as CommunityDKP.lua)
CommDKP.PlusOneView = CommDKP.PlusOneView or { appliers = {} }
if not CommDKP.PlusOneView.Register then function CommDKP.PlusOneView:Register(name, fn) self.appliers[name] = fn end end
CommDKP.PlusOneView:Register("guildcouncil", Safe(function() GT:Apply() end))

-- CDKP-091: requests arrive and end without a team change; a requester may also join the guild
local Guest = CommDKP.Guest
if Guest and Guest.Pass then Guest.Pass:Subscribe(FollowGuest) end
if CreateFrame then
	local queued = false
	local ev = CreateFrame("Frame")
	ev:RegisterEvent("GUILD_ROSTER_UPDATE")
	ev:SetScript("OnEvent", function()
		if queued then return end
		queued = true
		C_Timer.After(1, function()
			queued = false
			FollowGuest()
		end)
	end)
end

------------------------------------------------
-- Calendar detail handlers (AD-78 §3.1): no community / officers / motd for Guild teams
------------------------------------------------
GT.CalendarHandlers = {
	describe = function(id)
		local TI = GS and GS.TeamInfo
		if not (TI and type(id) == "string") then return nil end
		local s = TI.Get(id:sub(3)).sched
		local out = {}
		if type(s) == "table" then
			out.note = s.note
			if type(s.a) == "string" and s.a ~= "" then out.stamp = s end
		end
		return out
	end,
	navState = function(id)
		local TI = GS and GS.TeamInfo
		local idx = type(id) == "string" and id:sub(3) or ""
		local GState = PRM and PRM.GuildState
		if not (IsInGuild and IsInGuild()) or (GState and GState:IsGuildLocked()) then return "noguild", "overview" end
		local found = false
		for _, row in ipairs(TI and TI.Teams() or {}) do
			if row.idx == idx then found = true; break end
		end
		if not found then return "noguild", "overview" end
		local D = PRM.CalendarDetail
		local ws = D and D.WindowState and D.WindowState()
		if ws then return ws, "overview" end
		if PRM:IsContextLocked() and (PRM.uiMode ~= "GM" or tostring(CommDKP:GetCurrentTeamIndex()) ~= idx) then
			return "locked", "overview"
		end
		return "ok", "overview"
	end,
	open = function(id)
		local state = GT.CalendarHandlers.navState(id)
		if state ~= "ok" then return false, state end
		local idx = id:sub(3)
		if PRM.uiMode ~= "GM" then
			local ok, why = CommDKP:SetUIMode("GM", { persist = true })
			if not ok and why ~= "same" then return false, why end
		end
		-- SetCurrentTeam stores tostring(index); team keys are strings, so the string idx is passed as is.
		if tostring(CommDKP:GetCurrentTeamIndex()) ~= idx then CommDKP:SetCurrentTeam(idx) end
		local D = PRM.CalendarDetail
		if not (D and D.OpenMainOnTab8) then return false, "loading" end
		return D.OpenMainOnTab8()
	end,
}

local CO = PRM and PRM.CalendarOverlay
if CO and CO.RegisterHandlers then CO.RegisterHandlers("guild", GT.CalendarHandlers) end
