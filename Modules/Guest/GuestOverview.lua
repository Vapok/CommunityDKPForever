--[[
	Guild Guest Pass, guest side Team Overview pane (AD-91 §8, UX §3.4-§3.5, CDKP-091 chunk 91-36): name strip,
	Raiding Schedule (the shared read-only card), Looting mode, Guild Officers (Request Sync, Whisper) and the
	Guest Team delete card. TeamTab reaches it through PRM.TeamProviderOverview(tab, gid); gid = nil hides it.
	No online state is ever shown: "Heard" only says a message arrived this session.
	Loads after Guest.GuestDialogs.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L
local Guest = CommDKP.Guest
local Store, Pull, Live, Dialogs = Guest.Store, Guest.Pull, Guest.Live, Guest.GuestDialogs
local W = CommDKP.Widgets

Guest.Overview = Guest.Overview or {}
local Overview = Guest.Overview

local PANE_W, PANE_MIN_H, GAP = 548, 482, 8
local STRIP_H, RAIL_W = 28, 3
local LOOT_H, TEAM_H = 58, 70
local OFFICERS_TOP, OFFICERS_BOTTOM, ROW_H = 36, 28, 30
local RESULT_SECONDS, HEARD_REFRESH = 5, 30

local heardAt = {}          -- [lower(name)] = GetTime() of their last message this session
local asks = {}             -- [lower(name)] = { gid, name, phase, behind, expires }
local shown                 -- the pane built last
local redrawQueued

local function Safe(s) return W.SafeText(s or "") end

------------------------------------------------
-- Request Sync
------------------------------------------------
local Fill

local function Redraw()
	if redrawQueued then return end
	redrawQueued = true
	C_Timer.After(0, function()
		redrawQueued = nil
		if shown and shown:IsVisible() then Fill(shown) end
	end)
end

local function Running(state) return state == "probing" or state == "receiving" end

local function Finish(a, ok)
	a.phase, a.behind = ok and "updated" or "noanswer", nil
	a.expires = GetTime() + RESULT_SECONDS
end

local function Asking(a)
	a.phase = "asking"
	a.try = (a.try or 0) + 1
	local try = a.try
	C_Timer.After(Pull.PROBE, function()
		-- a transfer under way is an answer: wait for its end
		if a.phase ~= "asking" or a.try ~= try or Pull:State(a.gid) == "receiving" then return end
		Finish(a, false)
		Redraw()
	end)
end

local function OnPull(gid)
	for _, a in pairs(asks) do
		if a.gid == gid and (a.phase == "asking" or a.phase == "queued") then
			local state = Pull:State(gid)
			if Running(state) then
				if a.phase == "queued" and not a.behind then Asking(a) end
			elseif a.behind and state then
				-- Pull keeps one round per team: ask this officer once the failed one is over
				a.behind = nil
				Asking(a)
				C_Timer.After(0, function() Pull:Request(a.gid, "queued", a.name) end)
			else
				Finish(a, state == nil)
			end
		end
	end
	Redraw()
end

local function RequestSync(gid, name)
	local key = name:lower()
	local behind = Running(Pull:State(gid))
	local busy = behind
	for _, id in ipairs(Store:ListHeld()) do busy = busy or Running(Pull:State(id)) end
	local a = { gid = gid, name = name, behind = behind or nil, phase = "queued" }
	asks[key] = a
	if not busy then Asking(a) end
	if not Pull:Request(gid, "request", name) then asks[key] = nil end
	if shown and shown:IsVisible() then Fill(shown) end
end

local function Whisper(name)
	local send = ChatFrameUtil and ChatFrameUtil.SendTell or ChatFrame_SendTell
	if send then send(name) end
end

------------------------------------------------
-- cards
------------------------------------------------
local function BuildStrip(pane)
	local strip = CreateFrame("Frame", nil, pane)
	strip:SetSize(PANE_W, STRIP_H)
	if CommDKP.ApplyBackdrop and core.Backdrops and core.Backdrops.Card then
		CommDKP:ApplyBackdrop(strip, "Card", "bg1", "trimQuiet")
	end
	strip.Rail = strip:CreateTexture(nil, "ARTWORK")
	strip.Rail:SetPoint("TOPLEFT", strip, "TOPLEFT", 0, 0)
	strip.Rail:SetPoint("BOTTOMLEFT", strip, "BOTTOMLEFT", 0, 0)
	strip.Rail:SetWidth(RAIL_W)
	strip.Rail:SetColorTexture(W.Colour("prmHi"))
	strip.Note = W.CreateText(strip, "caption", nil, "RIGHT", "textMuted")
	strip.Note:SetPoint("RIGHT", strip, "RIGHT", -12, 0)
	strip.Name = W.CreateText(strip, "heading", nil, "LEFT", "prmHi")
	strip.Name:SetPoint("LEFT", strip, "LEFT", 12, 0)
	strip.Name:SetPoint("RIGHT", strip.Note, "LEFT", -8, 0)
	if strip.Name.SetWordWrap then strip.Name:SetWordWrap(false) end
	return strip
end

local function BuildLoot(pane)
	local title = (L.LOOTSTRIP_PREFIX or "Looting:"):gsub("%s*:%s*$", "")
	local card = W.CreateCard(pane, title, PANE_W, LOOT_H)
	card.Mode = W.CreateText(card.Body, "body", nil, "LEFT", "text")
	card.Mode:SetPoint("LEFT", card.Body, "LEFT", W.PAD, 0)
	card.Mode:SetWidth(PANE_W - 2 * W.PAD - 6)
	if card.Mode.SetWordWrap then card.Mode:SetWordWrap(false) end
	return card
end

-- an invisible hover area, for the tooltips of plain text
local function Hover(row, x, width, onEnter)
	local hit = CreateFrame("Frame", nil, row)
	hit:SetPoint("LEFT", row, "LEFT", x, 0)
	hit:SetSize(width, ROW_H)
	hit:EnableMouse(true)
	hit:SetScript("OnEnter", onEnter)
	hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
	return hit
end

local function Tooltip(owner, text)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:SetText(text, 1, 0.82, 0, 1, true)
	GameTooltip:Show()
end

local function ButtonTooltip(b, text)
	b:HookScript("OnEnter", function(self) Tooltip(self, text) end)
	b:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

local function BuildRow(card)
	local row = CreateFrame("Frame", nil, card)
	row:SetSize(PANE_W, ROW_H)
	local function Text(x, width, role, colour)
		local fs = W.CreateText(row, role, nil, "LEFT", colour)
		fs:SetPoint("LEFT", row, "LEFT", x, 0)
		fs:SetWidth(width)
		if fs.SetWordWrap then fs:SetWordWrap(false) end
		return fs
	end
	row.Name = Text(12, 130, "body", "text")
	row.Rank = Text(150, 86, "caption", "textMuted")
	row.Heard = Text(242, 108, "caption", "textMuted")
	row.NameHit = Hover(row, 12, 130, function(self) Tooltip(self, Safe(row.officer)) end)
	row.HeardHit = Hover(row, 242, 108, function(self) Tooltip(self, L.GUEST_HEARD_TT) end)

	row.Sync = W.CreateButton(row, L.GUEST_REQUEST_SYNC, function() RequestSync(row.gid, row.officer) end,
		{ width = 104 })
	row.Sync:SetHeight(22)
	row.Sync:SetPoint("LEFT", row, "LEFT", 358, 0)
	ButtonTooltip(row.Sync, L.GUEST_REQUEST_SYNC_TT)
	row.Whisper = W.CreateButton(row, L.GUEST_WHISPER_OFFICER, function() Whisper(row.officer) end, { width = 68 })
	row.Whisper:SetHeight(22)
	row.Whisper:SetPoint("LEFT", row, "LEFT", 468, 0)
	ButtonTooltip(row.Whisper, L.GUEST_WHISPER_OFFICER_TT)
	return row
end

local function BuildOfficers(pane)
	local card = W.CreateCard(pane, L.GUEST_OFFICERS, PANE_W, OFFICERS_TOP + OFFICERS_BOTTOM)
	card.Rows = {}
	card.Empty = W.CreateText(card, "caption", nil, "LEFT", "textMuted")
	card.Empty:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -(OFFICERS_TOP + 8))
	card.Empty:SetText(L.GUEST_OFFICERS_EMPTY)
	card.Footer = W.CreateText(card, "caption", nil, "LEFT", "textMuted")
	card.Footer:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 12, 8)
	card.Footer:SetText(L.GUEST_OFFICERS_FOOTER)
	return card
end

local function BuildTeam(pane)
	local card = W.CreateCard(pane, L.GUEST_TEAM_CARD, PANE_W, TEAM_H)
	card.Text = W.CreateText(card.Body, "body", nil, "LEFT", "textMuted")
	card.Text:SetPoint("LEFT", card.Body, "LEFT", W.PAD, 0)
	card.Text:SetText(L.GUEST_TEAM_CARD_BODY)
	card.Delete = W.CreateButton(card.Body, L.GUEST_DELETE_BUTTON, function() Dialogs:ConfirmDelete(pane.gid) end,
		{ width = 160, tone = "caution" })
	card.Delete:SetHeight(24)
	card.Delete:SetPoint("RIGHT", card.Body, "RIGHT", -W.PAD, 0)
	return card
end

------------------------------------------------
-- fill
------------------------------------------------
-- heard most recently, then rank, then name
local function Officers(gid, rec)
	local out = {}
	for _, o in ipairs(rec.off or {}) do
		out[#out + 1] = { n = o.n, cl = o.cl, ri = o.ri, rank = rec.ranks and rec.ranks[o.ri],
			at = heardAt[o.n:lower()] }
	end
	local empty = out[1] == nil
	if empty then
		local pass = Store:Char().pass[gid]
		if pass.by then out[1] = { n = pass.by, at = heardAt[pass.by:lower()] } end
	end
	table.sort(out, function(a, b)
		if a.at ~= b.at then return (a.at or -math.huge) > (b.at or -math.huge) end
		if a.ri ~= b.ri then return (a.ri or math.huge) < (b.ri or math.huge) end
		return a.n < b.n
	end)
	return out, empty
end

local function FillSync(row, cooldown)
	local key = row.officer:lower()
	local a = asks[key]
	if a and a.expires and GetTime() >= a.expires - 0.05 then a, asks[key] = nil, nil end
	if a and a.gid ~= row.gid then a = nil end
	local label, enabled = L.GUEST_REQUEST_SYNC, true
	if a then
		local labels = { asking = L.GUEST_ASKING, queued = L.GUEST_QUEUED, updated = L.GUEST_UPDATED,
			noanswer = L.GUEST_SYNC_NO_ANSWER }
		label, enabled = labels[a.phase], false
	elseif cooldown > 0 then
		label, enabled = L.GUEST_SYNC_WAIT:format(cooldown), false
	end
	row.Sync:SetText(label)
	row.Sync:SetEnabled(enabled)
	return a ~= nil and a.expires ~= nil
end

-- true while a label is counting down
local function FillOfficers(card, gid, rec)
	local list, empty = Officers(gid, rec)
	card:SetNote(rec.asOf and L.GUEST_OFFICERS_NOTE:format(date("%H:%M", rec.asOf)) or "")
	card.Empty:SetShown(empty)
	local top = OFFICERS_TOP + (empty and ROW_H or 0)
	local cooldown, counting = Pull:CooldownLeft(), false
	for i, o in ipairs(list) do
		local row = card.Rows[i] or BuildRow(card)
		card.Rows[i] = row
		row.gid, row.officer = gid, o.n
		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", card, "TOPLEFT", 0, -(top + (i - 1) * ROW_H))
		row.Name:SetText(Safe(o.n))
		local colour = o.cl and type(RAID_CLASS_COLORS) == "table" and RAID_CLASS_COLORS[o.cl]
		if colour then
			row.Name:SetTextColor(colour.r, colour.g, colour.b)
		else
			row.Name:SetTextColor(W.Colour("text"))
		end
		row.Rank:SetText(Safe(o.rank))
		row.Heard:SetText(o.at and L.GUEST_HEARD:format(math.floor((GetTime() - o.at) / 60)) or "")
		row.HeardHit:SetShown(o.at ~= nil)
		counting = FillSync(row, cooldown) or counting
		row:Show()
	end
	for i = #list + 1, #card.Rows do card.Rows[i]:Hide() end
	card:SetHeight(top + #list * ROW_H + OFFICERS_BOTTOM)
	return counting or cooldown > 0
end

local function Tick(pane, delay)
	pane.tick = (pane.tick or 0) + 1
	local tick = pane.tick
	C_Timer.After(delay, function()
		if pane.tick == tick and pane:IsVisible() then Fill(pane) end
	end)
end

function Fill(pane)
	local gid, tab = pane.gid, pane:GetParent()
	local rec = Store:Held(gid) and Store:GetTeam(gid)
	if not rec then return pane:Hide() end

	pane.Strip.Name:SetText(Safe(rec.meta.name))
	pane.Strip.Note:SetText(L.GUEST_BADGE:format(Safe(rec.guild)))
	local cards = { pane.Strip }

	local Cards = PRM.TeamInfoCards
	if pane.Schedule then
		Cards.FillSchedule(pane.Schedule, gid, nil, false, { info = rec.info or {} })
		cards[#cards + 1] = pane.Schedule
	end

	-- before the first sync the stored modes are only defaults
	local d = CommDKP.LootMode:Describe({ modes = rec.asOf and rec.db.modes or nil, scope = "guild" })
	pane.Loot.Mode:SetText(d.full .. (d.suffix or ""))
	cards[#cards + 1] = pane.Loot

	local counting = FillOfficers(pane.Officers, gid, rec)
	cards[#cards + 1] = pane.Officers
	cards[#cards + 1] = pane.Team

	local height = 0
	for i, card in ipairs(cards) do
		height = height + (i > 1 and GAP or 0)
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", pane, "TOPLEFT", 0, -height)
		card:Show()
		height = height + card:GetHeight()
	end
	pane:SetHeight(height)

	-- the tab is the scroll child: a refresh keeps the offset
	local sf = tab.cdkpPaneHost
	local mine = sf and sf.GetScrollChild and sf:GetScrollChild() == tab
	local offset = mine and (sf:GetVerticalScroll() or 0) or 0
	tab:SetHeight(math.max(PANE_MIN_H, height))
	if mine then
		sf:SetVerticalScroll(math.min(offset, math.max(0, tab:GetHeight() - (sf:GetHeight() or 0))))
		if sf.UpdateRail then sf:UpdateRail() end
	end

	Tick(pane, counting and 1 or HEARD_REFRESH)
end

local function BuildPane(tab)
	local pane = CreateFrame("Frame", nil, tab)
	pane:SetPoint("TOPLEFT", tab, "TOPLEFT", 0, 0)
	pane:SetSize(PANE_W, 1)
	pane.Strip = BuildStrip(pane)
	if PRM.TeamInfoCards then pane.Schedule = PRM.TeamInfoCards.BuildScheduleCard(pane) end
	pane.Loot = BuildLoot(pane)
	pane.Officers = BuildOfficers(pane)
	pane.Team = BuildTeam(pane)
	pane:HookScript("OnShow", Redraw)
	return pane
end

-- The pane's height, or nil when gid is not a Guest Team held by this character (the pane is then hidden).
function Overview:Apply(tab, gid)
	if not tab then return nil end
	local pane = tab.GuestPane
	if not (gid and Store:Held(gid)) then
		if pane then pane:Hide() end
		return nil
	end
	pane = pane or BuildPane(tab)
	tab.GuestPane, shown = pane, pane
	pane.gid = gid
	pane:Show()
	Fill(pane)
	return pane:GetHeight()
end

PRM.TeamProviderOverview = function(tab, gid)
	return Overview:Apply(tab, gid)
end

------------------------------------------------
-- what was heard, and when a request ends
------------------------------------------------
local function Heard(sender)
	local name = sender and PRM.Store.CanonicalName(sender)
	if name then
		heardAt[name:lower()] = GetTime()
		Redraw()
	end
end

local noteHeard = Pull.NoteHeard
function Pull:NoteHeard(sender)
	Heard(sender)
	return noteHeard(self, sender)
end

-- raid frames from an officer count too
local handle = Live.Handle
function Live:Handle(prefix, obj, sender, distribution)
	local consumed = handle(self, prefix, obj, sender, distribution)
	if consumed then Heard(sender) end
	return consumed
end

local reset = Pull.Reset
function Pull:Reset()
	for _, t in ipairs({ heardAt, asks }) do
		for k in pairs(t) do t[k] = nil end
	end
	return reset(self)
end

Pull:Subscribe(OnPull)
