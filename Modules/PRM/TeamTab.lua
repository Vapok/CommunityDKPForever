--[[
	CDKP-035 (AD-41 §6): the Community Teams side of the Manage tab. The Roster | Team sub-nav, the Team pane and its
	card stack: the quarantine band container (filled by the quarantine review), the Join requests strip (Creator and
	Co-Leader) and the Team Code card (Creator and Co-Leader, active team; O-30.4). In Guild Mode the pills and the pane
	are hidden and the roster card sits at its original anchor. Insecure frames only (combat-safe).
	Theme painters read their `owner` argument only (weak-key rule, Theme.lua).
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L or {}
local W = CommDKP.Widgets

local TeamTab = {}
PRM.TeamTab = TeamTab

TeamTab.selected = nil                                         -- "roster" | "team"; session only (nil: by role)
TeamTab._resolved = {}                                         -- [teamId] = { [name] = { cl } }: "added" rows on show
TeamTab._listed = {}                                           -- [teamId] = { [name] = cl or false }: rows last drawn

local PANE_W, PANE_MIN_H, NAV_H = 548, 482, 30
local PILL_W, PILL_GAP = 90, 4
local CODE_CARD_H = 112
local STRIP_ROW_H, STRIP_CHROME_H = 26, W.CARD_HDR + 14
local BTN_W = 78
local RESOLVED_SECONDS = 2
local BUCKET = "0"

local max = math.max

-- The team being viewed: id, record, context; nil outside Community Teams or with no team.
local function ActiveTeam()
	if PRM.uiMode ~= "PRM" then return nil end
	local ctx = PRM:GetActiveContext()
	if not PRM:IsPRMContext(ctx) then return nil end
	local team = PRM:ResolveTeam(ctx.teamId)
	if not (team and type(team.meta) == "table") then return nil end
	return ctx.teamId, team, ctx
end

local function TeamName(team)
	return W.StripEscapes(team.meta.name)
end

local function OnRoster(team, name)
	local rows = team.mat and team.mat.DKPTable and team.mat.DKPTable[BUCKET]
	for _, row in pairs(rows or {}) do
		if type(row) == "table" and row.player == name then return true end
	end
	return false
end

------------------------------------------------
-- Sub-nav pills
------------------------------------------------
-- The selected pill stays in the kit's pressed paint (bg4 + trim).
local function SetPressed(b, pressed)
	if b.SetButtonState then b:SetButtonState(pressed and "PUSHED" or "NORMAL", pressed) end
	W.PaintButton(b)
end

local function Pill(nav, x, text, which)
	local b = W.CreateButton(nav, text, function() TeamTab:Select(which) end, { width = PILL_W })
	b:SetPoint("TOPLEFT", nav, "TOPLEFT", x, 0)
	return b
end

------------------------------------------------
-- Team Code card (AD-41 §6.3; the box is the one of the Create dialog, §4.4)
------------------------------------------------
local function BuildCodeCard(pane)
	local card = W.CreateCard(pane, L["CTEAM_CODE"] or "Team Code", PANE_W, CODE_CARD_H,
		{ note = L["CTEAM_CODE_NOTE"] or "always available here" })
	local body = card.Body
	local inner = CreateFrame("Frame", nil, body)
	inner:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, -10)
	inner:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", -W.PAD, 4)
	local hint = W.CreateText(inner, "caption", L["CTEAM_CODE_CTRLC"] or "(Ctrl+C)", "LEFT", "textMuted")
	hint:SetPoint("TOPLEFT", inner, "TOPLEFT", 0, -28)
	hint:SetPoint("TOPRIGHT", inner, "TOPRIGHT", 0, -28)
	local share = W.CreateText(inner, "caption",
		L["CTEAM_CODE_SHARE"] or "Share it in chat. Raiders in your raid are also asked to join.", "LEFT", "textMuted")
	share:SetPoint("TOPLEFT", inner, "TOPLEFT", 0, -46)
	share:SetPoint("TOPRIGHT", inner, "TOPRIGHT", 0, -46)
	card.Box = PRM.Dialogs.CreateCodeBox(inner, 0, hint)
	-- This box has no dialog to release it (AD-41 §12A 35A-R2): it must never keep the keyboard once out of sight.
	card:HookScript("OnHide", function(self) self.Box:ClearFocus() end)
	return card
end

------------------------------------------------
-- Join requests strip (AD-41 §6.4)
------------------------------------------------
local function ForgetResolved(teamId, name)
	local list = TeamTab._resolved[teamId]
	if list then list[name] = nil end
end

local function MarkResolved(teamId, name, cl)
	local list = TeamTab._resolved[teamId] or {}
	TeamTab._resolved[teamId] = list
	local entry = { cl = cl or nil }
	list[name] = entry
	C_Timer.After(RESOLVED_SECONDS, function()
		if list[name] ~= entry then return end
		list[name] = nil
		TeamTab:Refresh()
	end)
end

local function Failed(why)
	CommDKP:Print(string.format(L["CTEAM_ROLES_FAIL"] or "That change could not be made: %s.", tostring(why)))
end

local function Approve(row)
	local teamId, name, cl = row.teamId, row.player, row.cl
	if not (teamId and name) then return end
	MarkResolved(teamId, name, cl)                             -- before the call: it redraws the strip itself
	local ok, why = PRM.Join:Approve(teamId, name)
	if not ok then
		ForgetResolved(teamId, name)
		Failed(why)
	end
	TeamTab:Refresh()
end

local function Decline(row)
	if not (row.teamId and row.player) then return end
	local ok, why = PRM.Join:Decline(row.teamId, row.player)
	if not ok then Failed(why) end
	TeamTab:Refresh()
end

local function BuildStripRow(card, i)
	local row = CreateFrame("Frame", nil, card.Body)
	row:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -4 - (i - 1) * STRIP_ROW_H)
	row:SetPoint("TOPRIGHT", card.Body, "TOPRIGHT", -W.PAD, -4 - (i - 1) * STRIP_ROW_H)
	row:SetHeight(STRIP_ROW_H)
	row.Name = W.CreateText(row, "body", nil, "LEFT")
	row.Name:SetPoint("LEFT", row, "LEFT", 0, 0)
	row.Name:SetWidth(150)
	row.Wants = W.CreateText(row, "caption", nil, "LEFT", "textMuted")
	row.Wants:SetPoint("LEFT", row, "LEFT", 156, 0)
	row.Wants:SetWidth(520 - 156 - 2 * (BTN_W + W.GUT))
	for _, fs in ipairs({ row.Name, row.Wants }) do
		if fs.SetWordWrap then fs:SetWordWrap(false) end
	end
	row.Decline = W.CreateButton(row, L["CTEAM_DECLINE"] or "Decline", function() Decline(row) end, { width = BTN_W })
	row.Decline:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	row.Approve = W.CreateButton(row, L["CTEAM_APPROVE"] or "Approve", function() Approve(row) end,
		{ width = BTN_W, tone = "primary" })
	row.Approve:SetPoint("RIGHT", row.Decline, "LEFT", -W.GUT, 0)
	row.Added = W.CreateText(row, "caption", nil, "LEFT")
	row.Added:SetTextColor(W.Colour("positive"))
	row.Added:SetPoint("LEFT", row, "LEFT", 0, 0)
	row.Added:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	if row.Added.SetWordWrap then row.Added:SetWordWrap(false) end
	return row
end

local function BuildStrip(pane)
	local card = W.CreateCard(pane, "", PANE_W, STRIP_CHROME_H + STRIP_ROW_H,
		{ note = L["CTEAM_REQ_NOTE"] or "this session · max 20" })
	card.rows = {}
	return card
end

local function PaintName(fs, name, cl)
	fs:SetText(W.SafeText(name))
	local colour = cl and type(RAID_CLASS_COLORS) == "table" and RAID_CLASS_COLORS[cl]
	if colour then
		fs:SetTextColor(colour.r, colour.g, colour.b)
	else
		fs:SetTextColor(W.Colour("textMuted"))
	end
end

-- The strip's rows: the officer's queue, oldest first, then the requests resolved in the last 2 s.
local function StripEntries(teamId, team)
	local queue = PRM.Join and PRM.Join:Queue(teamId) or {}
	local waiting = {}
	for _, q in ipairs(queue) do waiting[q.name] = q.cl or false end
	for name, cl in pairs(TeamTab._listed[teamId] or {}) do       -- gone because another officer added them
		if waiting[name] == nil and OnRoster(team, name) and not (TeamTab._resolved[teamId] or {})[name] then
			MarkResolved(teamId, name, cl)
		end
	end
	TeamTab._listed[teamId] = waiting

	local resolved = TeamTab._resolved[teamId] or {}
	local entries, done = {}, {}
	for _, q in ipairs(queue) do
		if not resolved[q.name] then entries[#entries + 1] = { name = q.name, cl = q.cl } end
	end
	local pending = #entries
	for name in pairs(resolved) do done[#done + 1] = name end
	table.sort(done)
	for _, name in ipairs(done) do
		entries[#entries + 1] = { name = name, cl = resolved[name].cl, added = true }
	end
	return entries, pending
end

-- Returns false when there is nothing to show.
local function FillStrip(card, teamId, team)
	local entries, pending = StripEntries(teamId, team)
	if #entries == 0 then return false end
	local teamName = TeamName(team)
	card:SetTitle(string.format(L["CTEAM_REQ_TITLE"] or "Join requests (%d)", pending))
	for i, e in ipairs(entries) do
		local row = card.rows[i]
		if not row then
			row = BuildStripRow(card, i)
			card.rows[i] = row
		end
		row.teamId, row.player, row.cl = teamId, e.name, e.cl
		local added = e.added == true
		PaintName(row.Name, e.name, e.cl)
		row.Wants:SetText(string.format(L["CTEAM_REQ_ROW"] or "wants to join %s", teamName))
		row.Added:SetText(added
			and string.format(L["CTEAM_REQ_ADDED"] or "%s added to %s.", W.SafeText(e.name), teamName) or "")
		row.Name:SetShown(not added)
		row.Wants:SetShown(not added)
		row.Approve:SetShown(not added)
		row.Decline:SetShown(not added)
		row.Added:SetShown(added)
		row:Show()
	end
	for i = #entries + 1, #card.rows do card.rows[i]:Hide() end
	card:SetHeight(STRIP_CHROME_H + #entries * STRIP_ROW_H)
	return true
end

------------------------------------------------
-- Pane
------------------------------------------------
local function Stack(pane, cards)
	local y = 0
	for _, card in ipairs(cards) do
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", pane, "TOPLEFT", 0, -y)
		card:Show()
		y = y + card:GetHeight() + W.GUT
	end
	return max(0, y - W.GUT)
end

-- Rebuilds the stack for the viewed team and my role in it. Reads with explicit contexts, so it may run anywhere.
local function FillPane(pane, teamId, team, ctx)
	local officer = CommDKP:CanManage("roster.edit", nil, ctx)     -- Creator or Co-Leader, active team and membership
	local cards = {}

	-- Quarantine band container: empty, and so not stacked, until the quarantine review fills it.
	if officer and pane.QuarantineBand:GetHeight() > 1 then cards[#cards + 1] = pane.QuarantineBand
	else pane.QuarantineBand:Hide() end

	if officer and FillStrip(pane.Strip, teamId, team) then cards[#cards + 1] = pane.Strip
	else pane.Strip:Hide() end

	local code = officer and PRM.Dialogs.CodeFor(teamId) or nil
	if code then
		local box = pane.CodeCard.Box
		if box.cdkpCode ~= code or box:GetText() ~= code then box:SetCode(code) end
		cards[#cards + 1] = pane.CodeCard
	else
		pane.CodeCard:Hide()
	end

	local height = Stack(pane, cards)
	pane:SetHeight(max(1, height))
	return height
end

local function BuildPane(tab)
	local pane = CreateFrame("Frame", nil, tab)
	pane:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, -NAV_H)
	pane:SetSize(PANE_W, 1)
	pane:Hide()
	pane.QuarantineBand = CreateFrame("Frame", nil, pane)
	pane.QuarantineBand:SetSize(PANE_W, 1)
	pane.QuarantineBand:Hide()
	pane.Strip = BuildStrip(pane)
	pane.Strip:Hide()
	pane.CodeCard = BuildCodeCard(pane)
	pane.CodeCard:Hide()
	pane:HookScript("OnHide", function(self) self.CodeCard.Box:ClearFocus() end)
	return pane
end

------------------------------------------------
-- AD-41 §6.2
------------------------------------------------
function TeamTab:Attach(tab)
	if not tab then return end
	if not tab.TeamPane then
		local nav = CreateFrame("Frame", nil, tab)
		nav:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, 0)
		nav:SetSize(2 * PILL_W + PILL_GAP, W.H)
		nav.Roster = Pill(nav, 0, L["CTEAM_SUB_ROSTER"] or "Roster", "roster")
		nav.Team = Pill(nav, PILL_W + PILL_GAP, L["CTEAM_SUB_TEAM"] or "Team", "team")
		nav:Hide()
		tab.SubNav = nav
		tab.TeamPane = BuildPane(tab)
		self.SubNav, self.TeamPane = nav, tab.TeamPane
	end
	self.tab = tab
	self:ApplySubNav()
end

-- Every roster card built on this tab moves with the sub-nav, so a rebuilt tab leaves no card behind.
local function PlaceRoster(tab, y, shown)
	tab.cdkpRosterCards = tab.cdkpRosterCards or {}
	if tab.AddEntriesCard then tab.cdkpRosterCards[tab.AddEntriesCard] = true end
	for card in pairs(tab.cdkpRosterCards) do
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, y)
		card:SetShown(shown)
	end
end

function TeamTab:ApplySubNav()
	local tab = self.tab
	if not (tab and tab.TeamPane) then return end
	local nav, pane = tab.SubNav, tab.TeamPane
	local teamId, team, ctx = ActiveTeam()
	if not teamId then
		-- Guild Mode (or no team): as without the sub-nav. A tab that never showed it is not touched.
		nav:Hide()
		pane:Hide()
		if tab.cdkpSubNav then
			PlaceRoster(tab, 0, true)
			if tab.LayoutWhitelistCard then tab.LayoutWhitelistCard() end     -- gives the tab its own height back
		elseif tab.AddEntriesCard then
			tab.cdkpRosterCards = tab.cdkpRosterCards or {}
			tab.cdkpRosterCards[tab.AddEntriesCard] = true
		end
		tab.cdkpSubNav = nil
		return
	end

	tab.cdkpSubNav = true
	local mayRoster = CommDKP:CanManage("any.officer", nil, ctx) and true or false     -- false for an archived team
	local which = mayRoster and (self.selected or "roster") or "team"
	nav:Show()
	nav.Roster:SetShown(mayRoster)
	SetPressed(nav.Roster, which == "roster")
	SetPressed(nav.Team, which == "team")
	PlaceRoster(tab, -NAV_H, which == "roster")

	if which == "team" then
		pane:Show()
		local height = FillPane(pane, teamId, team, ctx)
		tab:SetHeight(max(PANE_MIN_H, NAV_H + height))
	else
		pane:Hide()
		tab:SetHeight(PANE_MIN_H)
	end
end

function TeamTab:Select(which)
	if which ~= "roster" and which ~= "team" then return end
	self.selected = which
	self:ApplySubNav()
end

function TeamTab:Refresh()
	self:ApplySubNav()
end

------------------------------------------------
-- Redraw triggers
------------------------------------------------
local function Redraw()
	xpcall(function() TeamTab:Refresh() end, geterrorhandler())
end

local setMode = CommDKP.SetUIMode
function CommDKP:SetUIMode(mode, opts)
	local ok, why = setMode(self, mode, opts)
	local tab = TeamTab.tab
	if ok and tab then
		-- On an open Manage tab the Guild Leader controls must follow the mode too: their OnShow check runs again.
		local onShow = tab:IsVisible() and tab:GetScript("OnShow")
		if onShow then xpcall(function() onShow(tab) end, geterrorhandler()) end
		Redraw()
	end
	return ok, why
end

local refresh = PRM.RefreshTeamUI
function PRM:RefreshTeamUI(teamId)
	refresh(self, teamId)
	local ctx = PRM:GetActiveContext()
	if PRM:IsPRMContext(ctx) and ctx.teamId == teamId then Redraw() end
end

if PRM.Join and PRM.Join.listeners then
	PRM.Join.listeners[function(event, teamId)
		if event ~= "queue" then return end
		local ctx = PRM:GetActiveContext()
		if PRM:IsPRMContext(ctx) and ctx.teamId == teamId then Redraw() end
	end] = true
end
