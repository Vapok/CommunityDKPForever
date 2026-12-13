--[[
	CDKP-073 (AD-77 §5.3; UX §3): the Guild Mode `Team Overview` pane (ConfigTab8.GuildPane): a 28 px single-line gold
	team-name bar and the Raiding Schedule card (shared with Community via PRM.TeamInfoCards, fed by GS.TeamInfo).
	No scroll region (heights 223 / 176 / 98 < 482). Every write goes through GS.TeamInfo:Save. Insecure frames only.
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

function GT:Apply()
	local tab = CommDKP.ConfigTab8
	if not tab then return end
	if not GT.Visible() then
		if tab.GuildPane then tab.GuildPane:Hide() end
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

	tab:SetHeight(PANE_H)
	pane:Show()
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
