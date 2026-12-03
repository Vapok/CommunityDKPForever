--[[
	CDKP-035 (AD-41 §3, §4): Community Teams dialogs. The shared tinted dialog factory (Esc and focus release, one
	dialog at a time), the team code helpers, the Create Community Team dialog and Transfer Leadership (§7.4). Insecure
	frames only (combat-safe).
	Theme painters read their `owner` argument only (weak-key rule, Theme.lua). The Join dialog (§5.7) drives
	PRM.Join and shows only what this client knows: a request is never reported as having arrived.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L or {}
local W = CommDKP.Widgets

PRM.Dialogs = PRM.Dialogs or {}
local Dialogs = PRM.Dialogs

local NAME_MIN, NAME_MAX, NAME_MAX_BYTES, NAME_MAX_LETTERS = 3, 24, 96, 64
local NOTE_MAX = 80
local LED_CAP, MEMBER_CAP = 5, 10
local COPIED_SECONDS = 2
local LABEL_MAX_W = 200
local NO_ANSWER_SECONDS = 15
local CODE_MAX_LETTERS = 128
local TRANSFER_WORD = "TRANSFER"                               -- typed to confirm; deliberately not localized
local BUCKET = "0"

------------------------------------------------
-- Text helpers
------------------------------------------------
local function Trim(s)
	return (s:match("^%s*(.-)%s*$"))
end

local function Length(s)                                       -- UTF-8 characters, not bytes
	local _, continuation = s:gsub("[\128-\191]", "")
	return #s - continuation
end

local function Cut(s, max)
	local chars = 0
	for i = 1, #s do
		local b = s:byte(i)
		if b < 128 or b > 191 then
			chars = chars + 1
			if chars > max then return s:sub(1, i - 1) end
		end
	end
	return s
end

-- Escape-free, trimmed, single-spaced. "" for anything that is not a plain string.
local function Plain(text)
	if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return "" end
	return Trim((W.StripEscapes(text):gsub("%s+", " ")))
end

------------------------------------------------
-- AD-41 §3.3: common helpers
------------------------------------------------
Dialogs.CODE_PATTERN = "^[Cc][Dd][Kk][Pp]:([0-9a-z]+%.[0-9a-z]+%.[0-9a-z]+)@(.+)$"
Dialogs.BARE_PATTERN = "^[Cc][Dd][Kk][Pp]:([0-9a-z]+%.[0-9a-z]+%.[0-9a-z]+)$"

-- teamId, contact|nil; or nil, nil, "notcode".
function Dialogs.ParseCode(text)
	if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return nil, nil, "notcode" end
	local code = Trim(text)
	local id, rest = code:match(Dialogs.CODE_PATTERN)
	if id then
		local contact = PRM.Store.CanonicalName(rest)
		if PRM.Store.IsValidTeamId(id) and PRM.Store.IsFullName(contact) and not contact:find("|", 1, true) then
			return id, contact
		end
		return nil, nil, "notcode"
	end
	id = code:match(Dialogs.BARE_PATTERN)
	if id and PRM.Store.IsValidTeamId(id) then return id, nil end
	return nil, nil, "notcode"
end

-- "CDKP:<teamId>@<First Last>" with my own name as the contact (O-30.7), or nil until that name is known.
function Dialogs.CodeFor(teamId)
	local me = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	if not (PRM.Store.IsValidTeamId(teamId) and PRM.Store.IsFullName(me)) then return nil end
	return "CDKP:" .. teamId .. "@" .. me
end

-- The storable team name (3..24 characters), or nil.
function Dialogs.CleanName(text)
	local name = Plain(text)
	local length = Length(name)
	if length < NAME_MIN or length > NAME_MAX or #name > NAME_MAX_BYTES then return nil end
	return name
end

-- This character's active teams (team and membership active): { id, team }.
local function ActiveTeams()
	local entry = PRM.ContextBar:Entry()
	local list = {}
	for id, member in pairs(entry and type(entry.member) == "table" and entry.member or {}) do
		local team = PRM:ResolveTeam(id)
		if team and type(team.meta) == "table" and team.meta.state == "active"
			and type(member) == "table" and member.state == "active" then
			list[#list + 1] = { id = id, team = team }
		end
	end
	return list
end

local function Leads(team)
	return PRM.Roles.RoleOf(team, CommDKP:GetPlayerName()) == "CREATOR"
end

function Dialogs.Counts()
	local counts = { led = 0, member = 0 }
	for _, t in ipairs(ActiveTeams()) do
		counts.member = counts.member + 1
		if Leads(t.team) then counts.led = counts.led + 1 end
	end
	return counts
end

local function LeadsNamed(name)
	local wanted = name:lower()
	for _, t in ipairs(ActiveTeams()) do
		if Leads(t.team) and W.StripEscapes(t.team.meta.name):lower() == wanted then return true end
	end
	return false
end

-- Redraws what depends on my role or the team's state, when teamId is the context being viewed.
function Dialogs:RefreshMainUI(teamId)
	local ctx = PRM:GetActiveContext()
	if not (PRM:IsPRMContext(ctx) and ctx.teamId == teamId) then return end
	core.IsOfficer = PRM:DeriveIsOfficer(ctx)
	if CommDKP.UpdateGuildUIState then CommDKP:UpdateGuildUIState() end
	if PRM.ContextBar then PRM.ContextBar:Refresh() end
	if PRM.TeamTab and PRM.TeamTab.Refresh then PRM.TeamTab:Refresh() end
end

------------------------------------------------
-- AD-41 §3.1: dialog factory
------------------------------------------------
local built = {}                                               -- [global frame name] = dialog

local function ReleaseFocus(f)
	for _, eb in ipairs(f.cdkpInputs) do eb:ClearFocus() end
end

local function PaintTeamLabel(label, Theme)
	label:SetTextColor(Theme:Color("prmHi"))
end

local function SetTeamLabel(f, text)
	local label = f.TeamLabel
	label:SetWidth(0)                                          -- measure unconstrained, then cap
	label:SetText(W.SafeText(text))
	local width = (label.GetStringWidth and label:GetStringWidth()) or 0
	label:SetWidth(width > 0 and math.min(width + 2, LABEL_MAX_W) or LABEL_MAX_W)
end

-- Built once, hidden. name: global frame name.
local function Build(name, w, h, titleKey, titleFallback)
	if built[name] then return built[name] end
	local f = CommDKP:CreateForeverWindow(name, w, h, L[titleKey] or titleFallback, { style = "window" })
	f.cdkpIsPRM = true                                         -- kit buttons paint Community Teams surfaces
	f.cdkpInputs = {}
	f.PRMBg = f:CreateTexture(nil, "BACKGROUND", nil, 1)       -- same overlays as the main window
	if f.Bg then f.PRMBg:SetAllPoints(f.Bg) else f.PRMBg:SetPoint("TOPLEFT", 4, -4); f.PRMBg:SetPoint("BOTTOMRIGHT", -4, 4) end
	f.PRMTitle = f:CreateTexture(nil, "BACKGROUND", nil, 2)
	f.PRMTitle:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -1); f.PRMTitle:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -1); f.PRMTitle:SetHeight(22)
	CommDKP.Theme:Register(f, CommDKP.PaintMainWindow)

	f.TeamLabel = W.CreateText(f.TitleContainer or f.Header or f, "label", nil, "RIGHT")
	if f.TeamLabel.SetWordWrap then f.TeamLabel:SetWordWrap(false) end
	f.TeamLabel:SetPoint("RIGHT", f.CloseButton, "LEFT", -6, 0)
	CommDKP.Theme:Register(f.TeamLabel, PaintTeamLabel)

	f:SetPoint("CENTER", UIParent, "CENTER", 0, 60)
	f:HookScript("OnShow", function(self) CommDKP.PaintMainWindow(self, CommDKP.Theme) end)   -- widgets built since
	f:HookScript("OnHide", ReleaseFocus)
	built[name] = f
	return f
end

-- Shows f alone: the other team dialogs are hidden.
local function Present(f)
	for _, other in pairs(built) do
		if other ~= f then other:Hide() end
	end
	f:Show()
	CommDKP.PaintMainWindow(f, CommDKP.Theme)
end

local function Panel(f)
	local p = CreateFrame("Frame", nil, f.Content)
	p:SetAllPoints(f.Content)
	return p
end

local function Text(parent, y, role, colorRole, text, lines)
	local fs = W.CreateText(parent, role, text, "LEFT", colorRole)
	fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
	fs:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, y)
	if fs.SetWordWrap then fs:SetWordWrap((lines or 1) > 1) end
	if fs.SetMaxLines then fs:SetMaxLines(lines or 1) end
	return fs
end

-- A kit edit box of dialog f: Esc closes the dialog, and hiding the dialog releases its focus.
local function Input(f, parent, y, maxLetters, onText, placeholder)
	local eb = CreateFrame("EditBox", nil, parent)
	eb:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
	eb:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, y)
	eb:SetHeight(W.H)
	eb:SetAutoFocus(false)
	if maxLetters then eb:SetMaxLetters(maxLetters) end
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus(); if f then f:Hide() end end)
	if onText then eb:SetScript("OnTextChanged", onText) end
	W.StyleEditBox(eb, { placeholder = placeholder })
	if f then f.cdkpInputs[#f.cdkpInputs + 1] = eb end
	return eb
end

------------------------------------------------
-- AD-41 §4.4: read-only code box (shared with the Team Code card)
------------------------------------------------
-- hint (optional FontString) confirms Ctrl+C for 2 s. box:SetCode(code).
local function CodeBox(f, parent, y, hint)
	local eb
	eb = Input(f, parent, y, nil, function(self, user)
		if user then self:SetText(self.cdkpCode or ""); self:HighlightText() end
	end)
	local function Highlight(self) self:HighlightText() end
	eb:HookScript("OnShow", Highlight)
	eb:HookScript("OnMouseUp", Highlight)
	eb:HookScript("OnEditFocusGained", Highlight)
	local idle, copy = nil, 0
	eb:SetScript("OnKeyUp", function(_, key)                   -- focused box only; key-down hooks are barred (AD-17.2)
		if not (hint and key == "C" and IsControlKeyDown and IsControlKeyDown()) then return end
		idle = idle or hint:GetText()
		copy = copy + 1
		local mine = copy
		hint:SetText(L["CTEAM_CODE_COPIED"] or "Press Ctrl+C — copied")
		hint:SetTextColor(W.Colour("positive"))
		C_Timer.After(COPIED_SECONDS, function()
			if mine ~= copy then return end                    -- a later copy restarted the 2 s
			hint:SetText(idle or "")
			hint:SetTextColor(W.Colour("textMuted"))
		end)
	end)
	function eb:SetCode(code)
		self.cdkpCode = code or ""
		self:SetText(self.cdkpCode)
		if self.SetCursorPosition then self:SetCursorPosition(0) end
		self:HighlightText()
	end
	return eb
end

-- The same box outside a dialog: spans parent at offset y; Esc only releases focus.
function Dialogs.CreateCodeBox(parent, y, hint)
	return CodeBox(nil, parent, y, hint)
end

------------------------------------------------
-- AD-41 §4.2: create
------------------------------------------------
-- A deep copy of a price table. A minimum bid keyed by a numeric item id carries that id, or the op fold drops it.
local function CopyItems(items, byItemId)
	local out = {}
	for k, v in pairs(type(items) == "table" and items or {}) do
		if type(v) == "table" then
			local row = CopyTable(v)
			if byItemId and row.itemID == nil and type(k) == "number" then row.itemID = k end
			out[k] = row
		end
	end
	return out
end

local function GuildAvailable()
	return IsInGuild() and GetGuildInfo("player") ~= nil
end

-- settings DB, minimum bid items, maximum bid items of the chosen template; or nil. Reads only.
local function ReadSource(source)
	if source == nil or source == "defaults" then
		return CommDKP:InitializeCommDKPDB({}), {}, {}
	elseif source == "guild" then
		if not GuildAvailable() then return nil end
		local db = PRM:RunGM(function() return core.DB end)
		if type(db) ~= "table" then return nil end
		local mins, maxs = PRM:RunGM(function()
			return CommDKP:GetTable(CommDKP_MinBids, true), CommDKP:GetTable(CommDKP_MaxBids, true)
		end)
		return db, CopyItems(mins, true), CopyItems(maxs)
	end
	local team = type(source) == "table" and PRM:ResolveTeam(source.teamId)
	if not (team and type(team.db) == "table") then return nil end
	local mat = type(team.mat) == "table" and team.mat or {}
	return team.db, CopyItems(mat.MinBids and mat.MinBids[BUCKET], true), CopyItems(mat.MaxBids and mat.MaxBids[BUCKET])
end

-- The first ops of a new team: its settings, so every member converges on the Creator's, not on their own guild's.
local function AppendGenesis(id, db, mins, maxs)
	local modes = {}
	for k, v in pairs(db.modes) do
		if k ~= "ZeroSumBank" then modes[k] = v end            -- live state, never part of a modes op
	end
	local changes = {
		{ g = "modes", v = { modes, db.DKPBonus } },
		{ g = "minbid", v = { db.MinBidBySlot, { { BUCKET, mins } } } },
		{ g = "maxbid", v = { db.MaxBidBySlot, { { BUCKET, maxs } } } },
	}
	PRM:WithContext(PRM:TeamContext(id), function()
		for _, x in ipairs(changes) do
			local _, why, ops = PRM.Ops:Append(id, "SETTINGS", x)
			if not ops then PRM:Trace("dialogs: genesis %s not recorded (%s)", x.g, tostring(why)) end
			for _, op in ipairs(ops or {}) do PRM.Wire:Send(id, "OP", op) end   -- solo: goes out with a later sync
		end
	end)
end

-- opts = { name, note, source = "defaults" | { teamId = id } | "guild" }. teamId, or nil + why:
-- "readonly"|"not_ready"|"name"|"cap_led"|"cap_member"|"source"|a Store reason.
function Dialogs:CreateTeam(opts)
	opts = opts or {}
	local Store = PRM.Store
	if Store.readOnly then return nil, "readonly" end
	local key = Store:GetMyCharKey()
	if not key then return nil, "not_ready" end
	local name = Dialogs.CleanName(opts.name)
	if not name then return nil, "name" end
	local counts = Dialogs.Counts()
	if counts.led >= LED_CAP then return nil, "cap_led" end
	if counts.member >= MEMBER_CAP then return nil, "cap_member" end
	local srcDB, mins, maxs = ReadSource(opts.source)          -- every read comes before the first write
	if not srcDB then return nil, "source" end

	local rec, why = Store:CreateTeamRecord(name, CommDKP:GetPlayerName())
	if not rec then return nil, why end
	rec.meta.note = Cut(Plain(opts.note), NOTE_MAX)
	rec.meta.name0 = rec.meta.name
	Store:CloneSettingsFromTeam(rec, srcDB)
	rec.db.modes.ZeroSumBank = { balance = 0 }                 -- the bank is history: never cloned
	local inserted, whyInsert = Store:InsertTeam(rec)
	if not inserted then return nil, whyInsert end
	local id = rec.meta.id
	Store:SetMembership(key, id, "active")
	AppendGenesis(id, rec.db, mins, maxs)
	CommDKP:SetUIMode("PRM", { teamId = id, persist = true })
	return id
end

------------------------------------------------
-- AD-41 §4.1 / §4.3: the Create dialog (prm_04)
------------------------------------------------
local function DefaultsLabel()
	return L["CTEAM_TEMPLATE_DEFAULTS"] or "Addon Defaults"
end

local function GuildLabel()
	return string.format(L["CTEAM_TEMPLATE_GUILD"] or "%s (Guild · settings)", W.StripEscapes(CommDKP:GetGuildName()))
end

local function InitTemplate(dd, level)
	local DD = CommDKP.DD
	local function Add(text, source)
		local info = DD:UIDropDownMenu_CreateInfo()
		info.text, info.arg1 = text, source
		info.checked = source == dd.cdkpSource
			or (type(source) == "table" and type(dd.cdkpSource) == "table" and source.teamId == dd.cdkpSource.teamId)
		info.func = function()
			dd.cdkpSource = source
			dd:SetText(text)
		end
		DD:UIDropDownMenu_AddButton(info, level)
	end
	if (level or 1) == 1 then
		Add(DefaultsLabel(), "defaults")
		local info = DD:UIDropDownMenu_CreateInfo()
		info.text = L["CTEAM_TEMPLATE_CLONE"] or "Clone from existing team ▸"
		info.hasArrow, info.notCheckable, info.menuList = true, true, "clone"
		info.disabled = #PRM.ContextBar.Rows() == 0 and not GuildAvailable()
		DD:UIDropDownMenu_AddButton(info, 1)
		return
	end
	for _, row in ipairs(PRM.ContextBar.Rows()) do
		Add(row.suffix and (row.name .. " " .. row.suffix) or row.name, { teamId = row.id })
	end
	if GuildAvailable() then Add(GuildLabel(), "guild") end
end

-- The cap line (nil: none), and whether the caps forbid creating.
local function CapState()
	local counts = Dialogs.Counts()
	if counts.led >= LED_CAP then
		return L["PICKERCREATECAP"] or "You already lead 5 teams (5/5). Dissolve or transfer one to create another.", true
	end
	if counts.member >= MEMBER_CAP then
		return L["CTEAM_MEMBER_CAP_CREATE"] or "You're a member of 10 teams, the most allowed. Leave one to create another.", true
	end
	if counts.led == LED_CAP - 1 then return L["CTEAM_CAP_NEXT"] or "This will be your 5th team, the most you can lead.", false end
	return nil, false
end

local function Validate(f)
	local form = f.Form
	local text = form.Name:GetText() or ""
	local plain, name = Plain(text), Dialogs.CleanName(text)
	form.Count:SetText(string.format(L["CTEAM_NAME_COUNT"] or "%d / 24 · colour codes are stripped", Length(plain)))
	local status, colour = nil, "warning"
	if not name then
		if text ~= "" then status = L["CTEAM_NAME_INVALID"] or "Team names need 3–24 characters." end
	elseif LeadsNamed(name) then
		status = L["CTEAM_NAME_DUP"] or "You already lead a team with this name."
	end
	form.Status:SetText(status or "")
	form.Status:SetTextColor(W.Colour(colour))
	form.Status:SetShown(status ~= nil)
	local cap, blocked = CapState()
	form.Cap:SetText(cap or "")
	form.Cap:SetShown(cap ~= nil)
	local ready = name ~= nil and not blocked
	form.Create:SetEnabled(ready)
	return ready
end

local function ShowCreated(f, id)
	local done, team = f.Done, PRM:ResolveTeam(id)
	local name = W.StripEscapes(team.meta.name)
	f.teamId = id
	ReleaseFocus(f)
	f.Form:Hide()
	SetTeamLabel(f, string.format(L["CTEAM_PILL"] or "Community: %s", name))
	done.Created:SetText(string.format(L["CTEAM_CREATED"] or "\"%s\" created. You are the Leader.", name))
	done.Hint:SetText(L["CTEAM_CODE_COPY"] or "Press Ctrl+C to copy, then paste it in chat, Discord or a whisper.")
	done.Hint:SetTextColor(W.Colour("textMuted"))
	done:Show()
	done.Code:SetCode(Dialogs.CodeFor(id))
end

local function Submit(f)
	if not Validate(f) then return end
	local form = f.Form
	local id, why = Dialogs:CreateTeam({ name = form.Name:GetText(), note = form.Note:GetText(), source = form.Template.cdkpSource })
	if not id then
		CommDKP:Print(string.format(L["CTEAM_CREATE_FAIL"] or "The team could not be created: %s.", tostring(why)))
		return
	end
	ShowCreated(f, id)
end

local function OpenTeamSettings(f)
	local id = f.teamId
	f:Hide()
	local ctx = PRM:GetActiveContext()
	if not (PRM:IsPRMContext(ctx) and ctx.teamId == id) then
		if not CommDKP:SetUIMode("PRM", { teamId = id, persist = true }) then return end   -- never another team's options
	end
	if CommDKP.UIConfig then
		CommDKP.UIConfig:Show()
		CommDKP:SelectSideTab(4, true)                         -- ShowConfigPane(4), expanded and titled
	end
end

local function BuildForm(f)
	local form = Panel(f)
	f.Form = form
	Text(form, 0, "label", "text", L["CTEAM_NAME"] or "Team Name")
	form.Count = W.CreateText(form, "caption", nil, "RIGHT", "textMuted")
	form.Count:SetPoint("TOPRIGHT", form, "TOPRIGHT", 0, 0)
	form.Name = Input(f, form, -14, NAME_MAX_LETTERS, function() Validate(f) end)
	form.Name:SetScript("OnEnterPressed", function() Submit(f) end)
	form.Status = Text(form, -39, "caption", "warning")

	Text(form, -54, "label", "text", L["CTEAM_NOTE"] or "Note (optional)")
	form.Note = Input(f, form, -68, NOTE_MAX, nil, L["CTEAM_NOTE_HINT"] or "Schedule, loot rules… (optional)")

	Text(form, -97, "label", "text", L["CTEAM_TEMPLATE"] or "Settings template")
	form.Template = W.CreateDropdown(form, { width = 260 })
	form.Template:SetPoint("TOPLEFT", form, "TOPLEFT", 0, -111)
	CommDKP.DD:UIDropDownMenu_Initialize(form.Template, InitTemplate)
	Text(form, -137, "caption", "textMuted",
		L["CTEAM_TEMPLATE_CAPTION"] or "Copies DKP rules and price table. Rosters and history are never copied.", 2)
	Text(form, -166, "caption", "textMuted",
		L["CTEAM_NOPASSWORD"] or "Anyone you add, or who joins your raid and you accept, can join. No password needed.", 2)
	form.Cap = Text(form, -196, "caption", "warning", nil, 2)

	form.Cancel = W.CreateButton(form, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	form.Cancel:SetPoint("BOTTOMRIGHT", form, "BOTTOMRIGHT", 0, 0)
	form.Create = W.CreateButton(form, L["CTEAM_CREATE_BTN"] or "Create Team", function() Submit(f) end,
		{ width = 120, tone = "primary" })
	form.Create:SetPoint("RIGHT", form.Cancel, "LEFT", -W.GUT, 0)
end

local function BuildDone(f)
	local done = Panel(f)
	f.Done = done
	done:Hide()
	done.Created = Text(done, 0, "heading", nil, nil, 2)
	Text(done, -34, "label", "text", L["CTEAM_CODE"] or "Team Code")
	done.Hint = Text(done, -76, "caption", "textMuted", nil, 2)
	done.Code = CodeBox(f, done, -48, done.Hint)
	Text(done, -104, "caption", "textMuted",
		L["CTEAM_CODE_RAID"] or "Raiders running the addon are also asked to join when they enter your raid.", 2)
	Text(done, -134, "caption", "textMuted", L["CTEAM_CODE_CONTACT"] or "The name after @ is the officer who copied the code.", 2)
	Text(done, -164, "caption", "textMuted", L["CTEAM_CODE_FIND"] or "Always find it again in Manage → Team.")

	done.Close = W.CreateButton(done, L["CTEAM_DONE"] or "Done", function() f:Hide() end, { width = 90 })
	done.Close:SetPoint("BOTTOMRIGHT", done, "BOTTOMRIGHT", 0, 0)
	done.Settings = W.CreateButton(done, L["CTEAM_OPEN_SETTINGS"] or "Open Team Settings", function() OpenTeamSettings(f) end,
		{ width = 150, tone = "primary" })
	done.Settings:SetPoint("RIGHT", done.Close, "LEFT", -W.GUT, 0)
end

function Dialogs:OpenCreate()
	local f = Build("CommDKP_TeamCreate", 400, 300, "CTEAM_CREATE_TITLE", "Create a Raid Team")
	if not f.Form then
		BuildForm(f)
		BuildDone(f)
	end
	local form = f.Form
	f.teamId = nil
	f.Done:Hide()
	form:Show()
	SetTeamLabel(f, L["CTEAM_PILL_NEW"] or "Community: new")
	form.Name:SetText("")
	form.Note:SetText("")
	form.Template.cdkpSource = "defaults"
	form.Template:SetText(DefaultsLabel())
	Validate(f)
	Present(f)
	form.Name:SetFocus()
end

------------------------------------------------
-- AD-41 §5.7: the Join dialog (prm_05)
------------------------------------------------
local function MemberOf(teamId)
	local entry = PRM.ContextBar:Entry()
	local member = entry and type(entry.member) == "table" and entry.member[teamId]
	return type(member) == "table" and member.state == "active"
end

local function SetLine(fs, text, colorRole)
	fs:SetText(text or "")
	if colorRole then fs:SetTextColor(W.Colour(colorRole)) end
	fs:SetShown(text ~= nil)
end

local function JoinLabel()
	return L["CTEAM_JOIN_BTN"] or "Join"
end

-- States A-D, I and J: what the typed code allows right now. ready, teamId, contact.
local function CheckCode(f)
	local form = f.Entry
	local text = Trim(form.Code:GetText() or "")
	local id, contact, err = Dialogs.ParseCode(text)
	local status, colour = nil, "warning"
	local caption = L["CTEAM_JOIN_CAPTION"]
		or "Paste the code your raid leader sent. The code is not a password: an officer approves each join."
	local bareNote = L["CTEAM_JOIN_BARE_NOTE"] or "A code without @Contact only works while you are in their group."
	local ready, label = false, JoinLabel()
	local member = id ~= nil and MemberOf(id)
	if text ~= "" and err then
		status = L["CTEAM_JOIN_NOTCODE"] or "That isn't a team code. It looks like CDKP:<teamId>@<ContactName>."
	elseif member then
		ready = true                                           -- Join simply opens the team
	elseif id and not contact and not IsInGroup() then
		status, caption = L["CTEAM_JOIN_BARE"] or "Ask for a full team code, or join their raid.", bareNote
	elseif id then
		local left = PRM.Join:RateLeft(id)
		if left > 0 then
			status = L["CTEAM_JOIN_RATE"] or "One request per team every 60 seconds."
			label = string.format(L["CTEAM_JOIN_RATE_BTN"] or "Join (%d:%02d)", math.floor(left / 60), left % 60)
		else
			ready = true
			if contact then
				status, colour = string.format(L["CTEAM_JOIN_VALID"]
					or "Contact: %s. Sent over raid/party if grouped, else by whisper.", W.SafeText(contact)), "positive"
			else
				caption = bareNote
			end
		end
	end
	if not member and Dialogs.Counts().member >= MEMBER_CAP then
		status, colour, ready = L["CTEAM_MEMBER_CAP"]
			or "You're a member of 10 teams, the most allowed. Leave one to join another.", "warning", false
	end
	SetLine(form.Status, status, colour)
	form.Caption:SetText(caption)
	form.Join:SetText(label)
	form.Join:SetEnabled(ready)
	return ready, id, contact
end

local function ShowEntry(f)
	f.waitId, f.state = nil, nil
	f.Reply:Hide()
	f.Entry:Show()
	CheckCode(f)
end

-- state: "sent"|"noanswer"|"declined"|"ok". f.waitId names the team the dialog is waiting on.
local function ShowReply(f, state, info)
	local reply = f.Reply
	f.state = state
	ReleaseFocus(f)
	f.Entry:Hide()
	reply:Show()
	reply.Retry:SetShown(state == "noanswer")
	reply.Open:SetShown(state == "ok")
	local first, second, third
	if state == "sent" then
		if f.where == "group" then
			first = L["CTEAM_JOIN_SENT_GROUP"] or "Request sent to your group."
		else
			first = string.format(L["CTEAM_JOIN_SENT"] or "Request sent to %s.", W.SafeText(f.teamCode.contact))
		end
		second = L["CTEAM_JOIN_WAIT"] or "You'll be added when an officer approves. You can close this window."
		third = L["CTEAM_JOIN_WAITING"] or "Waiting…"
	elseif state == "noanswer" then
		first = L["CTEAM_JOIN_NOANSWER"] or "No officer answered. Your request will retry next login, or join their raid."
		second = L["CTEAM_JOIN_PENDINGNOTE"] or "Kept as pending for 7 days; retried at most once per login."
		local left = PRM.Join:RateLeft(f.waitId)
		if left > 0 then third = L["CTEAM_JOIN_RATE"] or "One request per team every 60 seconds." end
		reply.Retry:SetEnabled(left == 0)
	elseif state == "declined" then
		first = L["CTEAM_JOIN_DECLINED"] or "Your request was declined."
		second = L["CTEAM_JOIN_DECLINED_NOTE"] or "Nothing was stored. Talk to the raid leader before asking again."
	else
		local name = W.StripEscapes(info.name)
		first = string.format(L["CTEAM_JOIN_OK"] or "You joined %s.", name)
		if info.auto then
			second = L["CTEAM_JOIN_OK_AUTO"] or "Already on the roster: an online officer replied automatically."
		end
		SetTeamLabel(f, string.format(L["CTEAM_PILL"] or "Community: %s", name))
	end
	SetLine(reply.First, first)
	SetLine(reply.Second, second)
	SetLine(reply.Third, third)
end

local function OpenJoined(f, teamId)
	if CommDKP:SetUIMode("PRM", { teamId = teamId, persist = true }) then f:Hide() end
end

-- Sends the request for the code in f.teamCode. AC-35.5: after 15 s without a reply the dialog says only that.
local function SendRequest(f)
	local id, contact = f.teamCode.id, f.teamCode.contact
	local ok, why, where = PRM.Join:Request(id, contact)
	if not ok then
		if why == "already" then
			OpenJoined(f, id)
		elseif why == "rate" or why == "cap" or why == "bare_ungrouped" then
			ShowEntry(f)                                       -- the entry state explains each of these
		else
			CommDKP:Print(string.format(L["CTEAM_ROLES_FAIL"] or "That change could not be made: %s.", tostring(why)))
		end
		return
	end
	f.waitId, f.where = id, where
	f.attempt = (f.attempt or 0) + 1
	local attempt = f.attempt
	ShowReply(f, "sent")
	C_Timer.After(NO_ANSWER_SECONDS, function()
		if f.attempt == attempt and f.state == "sent" and f:IsShown() then ShowReply(f, "noanswer") end
	end)
end

local function SubmitCode(f)
	local ready, id, contact = CheckCode(f)
	if not ready then return end
	f.teamCode = { id = id, contact = contact }
	SendRequest(f)
end

-- The 1 s ticker behind both countdowns; it ends with the showing that started it.
local function Tick(f, serial)
	if f.serial ~= serial or not f:IsShown() then return end
	if f.Entry:IsShown() then
		CheckCode(f)
	elseif f.state == "noanswer" then
		ShowReply(f, "noanswer")
	end
	C_Timer.After(1, function() Tick(f, serial) end)
end

local function BuildEntry(f)
	local form = Panel(f)
	f.Entry = form
	Text(form, 0, "label", "text", L["CTEAM_CODE"] or "Team Code")
	form.Code = Input(f, form, -14, CODE_MAX_LETTERS, function() CheckCode(f) end,
		L["CTEAM_JOIN_HINT"] or "CDKP:<teamId>@<ContactName>")
	form.Code:SetScript("OnEnterPressed", function() SubmitCode(f) end)
	form.Status = Text(form, -40, "caption", "warning", nil, 2)
	form.Caption = Text(form, -70, "caption", "textMuted", nil, 2)

	form.Cancel = W.CreateButton(form, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	form.Cancel:SetPoint("BOTTOMRIGHT", form, "BOTTOMRIGHT", 0, 0)
	form.Join = W.CreateButton(form, JoinLabel(), function() SubmitCode(f) end, { width = 110, tone = "primary" })
	form.Join:SetPoint("RIGHT", form.Cancel, "LEFT", -W.GUT, 0)
end

local function BuildReply(f)
	local reply = Panel(f)
	f.Reply = reply
	reply:Hide()
	reply.First = Text(reply, 0, "heading", nil, nil, 2)
	reply.Second = Text(reply, -36, "caption", "textMuted", nil, 2)
	reply.Third = Text(reply, -68, "caption", "textMuted", nil, 2)

	reply.Close = W.CreateButton(reply, CLOSE or "Close", function() f:Hide() end, { width = 90 })
	reply.Close:SetPoint("BOTTOMRIGHT", reply, "BOTTOMRIGHT", 0, 0)
	reply.Retry = W.CreateButton(reply, L["CTEAM_RETRY"] or "Retry", function() SendRequest(f) end,
		{ width = 100, tone = "primary" })
	reply.Retry:SetPoint("RIGHT", reply.Close, "LEFT", -W.GUT, 0)
	reply.Open = W.CreateButton(reply, L["CTEAM_OPEN_TEAM"] or "Open Team", function() OpenJoined(f, f.waitId) end,
		{ width = 120, tone = "primary" })
	reply.Open:SetPoint("RIGHT", reply.Close, "LEFT", -W.GUT, 0)
end

-- true while the open Join dialog is waiting on teamId, so its answer is shown there and not in chat.
function Dialogs:IsJoinWatching(teamId)
	local f = built["CommDKP_TeamJoin"]
	return f ~= nil and f:IsShown() and f.waitId == teamId
end

function Dialogs:OpenJoin()
	local f = Build("CommDKP_TeamJoin", 400, 190, "CTEAM_JOIN_TITLE", "Join via Team Code")
	if not f.Entry then
		BuildEntry(f)
		BuildReply(f)
		PRM.Join.listeners[function(event, teamId, info)
			if (event == "ok" or event == "declined") and Dialogs:IsJoinWatching(teamId) then ShowReply(f, event, info) end
		end] = true
	end
	f.teamCode = nil
	SetTeamLabel(f, L["CTEAM_PILL_JOIN"] or "Community: join")
	f.Entry.Code:SetText("")
	ShowEntry(f)
	Present(f)
	f.serial = (f.serial or 0) + 1
	Tick(f, f.serial)
	f.Entry.Code:SetFocus()
end

------------------------------------------------
-- AD-41 §7.4: Transfer Leadership (prm_08 A-C)
------------------------------------------------
local function CoLeaders(team)
	local list = {}
	for name, role in pairs(type(team.roles.officers) == "table" and team.roles.officers or {}) do
		if role == "CO_LEADER" then list[#list + 1] = name end
	end
	table.sort(list)
	return list
end

local function MayTransfer(teamId)
	return CommDKP:CanManage("team.transfer", nil, PRM:TeamContext(teamId)) and true or false
end

local function TransferTyped(f)
	return Trim(f.Transfer.Typed:GetText() or "") == TRANSFER_WORD
end

local function ValidateTransfer(f)
	f.Transfer.Commit:SetEnabled(TransferTyped(f))
end

-- Every line that names the candidate. Choosing one asks for the word again.
local function SetCandidate(f, candidate)
	local form, team = f.Transfer, PRM:ResolveTeam(f.teamId)
	if not team then return end
	f.candidate = candidate
	local who, me = W.SafeText(candidate), W.SafeText(CommDKP:GetPlayerName())
	local name = W.StripEscapes(team.meta.name)
	form.Question:SetText(string.format(L["CTEAM_TRANSFER_Q"] or "Make %s the new Leader of %s (Community Team)?", who, name))
	form.Sub:SetText(string.format(L["CTEAM_TRANSFER_SUB"] or "\"%s\" · only Co-Leaders can be chosen", name))
	form.Candidate:SetText(who)
	form.B1:SetText(string.format(L["CTEAM_TRANSFER_B1"]
		or "• %s becomes the Creator and owns officers, settings and the team's lifecycle.", who))
	form.B2:SetText(string.format(L["CTEAM_TRANSFER_B2"] or "• You (%s) become a Co-Leader.", me))
	form.B3:SetText(string.format(L["CTEAM_TRANSFER_B3"] or "• This is announced to the team and can only be undone by %s.", who))
	form.Typed:SetText("")
	ValidateTransfer(f)
end

-- The right to transfer and the candidate's role are checked again: both may have changed while the dialog was open.
local function CommitTransfer(f)
	if not TransferTyped(f) then return end
	if InCombatLockdown() then
		CommDKP:Print(L["CTEAM_COMBAT"] or "Not during combat. Try again after combat.")
		return
	end
	local id, candidate = f.teamId, f.candidate
	local team = PRM:ResolveTeam(id)
	local ok, why = false, "no_team"
	if team then
		if not MayTransfer(id) then
			why = "not_allowed"
		elseif team.roles.officers[candidate] ~= "CO_LEADER" then
			why = "not_co_leader"
		else
			ok, why = PRM.Trust:AuthorRoles(id, "TRANSFER", { to = candidate })
		end
	end
	if not ok then
		CommDKP:Print(string.format(L["CTEAM_ROLES_FAIL"] or "That change could not be made: %s.", tostring(why)))
		return
	end
	f:Hide()
	Dialogs:RefreshMainUI(id)
end

local function InitCandidates(f, level)
	local team = f.teamId and PRM:ResolveTeam(f.teamId)
	if not team then return end
	local DD = CommDKP.DD
	for _, name in ipairs(CoLeaders(team)) do
		local info = DD:UIDropDownMenu_CreateInfo()
		info.text, info.checked = W.SafeText(name), name == f.candidate
		info.func = function() SetCandidate(f, name) end
		DD:UIDropDownMenu_AddButton(info, level)
	end
end

local function BuildTransfer(f)
	local form = Panel(f)
	f.Transfer = form
	form.Question = Text(form, 0, "heading", nil, nil, 2)
	form.Sub = Text(form, -34, "caption", "textMuted")
	form.Candidate = W.CreateDropdown(form, { width = 220 })
	form.Candidate:SetPoint("TOPLEFT", form, "TOPLEFT", 0, -49)
	CommDKP.DD:UIDropDownMenu_Initialize(form.Candidate, function(_, level) InitCandidates(f, level) end)
	form.B1 = Text(form, -77, "caption", "text", nil, 2)
	form.B2 = Text(form, -105, "caption", "text")
	form.B3 = Text(form, -121, "caption", "text", nil, 2)
	Text(form, -151, "label", "text", L["CTEAM_TYPE_TRANSFER"] or "Type  TRANSFER  to confirm:")
	form.Typed = Input(f, form, -166, 16, function() ValidateTransfer(f) end)
	form.Typed:SetScript("OnEnterPressed", function() CommitTransfer(f) end)

	form.Cancel = W.CreateButton(form, CANCEL or "Cancel", function() f:Hide() end, { width = 90 })
	form.Cancel:SetPoint("BOTTOMRIGHT", form, "BOTTOMRIGHT", 0, 0)
	form.Commit = W.CreateButton(form, L["CTEAM_TRANSFER_BTN2"] or "Transfer", function() CommitTransfer(f) end,
		{ width = 110, tone = "caution" })
	form.Commit:SetPoint("RIGHT", form.Cancel, "LEFT", -W.GUT, 0)
end

-- candidate (optional): the Co-Leader whose row was used; otherwise the first one by name. Creator only.
function Dialogs:OpenTransfer(teamId, candidate)
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.roles) == "table" and MayTransfer(teamId)) then return end
	local list = CoLeaders(team)
	if #list == 0 then
		CommDKP:Print(L["CTEAM_NEED_COLEADER"] or "Grant a Co-Leader first.")
		return
	end
	if team.roles.officers[candidate] ~= "CO_LEADER" then candidate = list[1] end
	local f = Build("CommDKP_TeamTransfer", 440, 270, "CTEAM_TRANSFER_TITLE", "Transfer Leadership")
	if not f.Transfer then BuildTransfer(f) end
	f.teamId = teamId
	SetTeamLabel(f, string.format(L["CTEAM_PILL"] or "Community: %s", W.StripEscapes(team.meta.name)))
	SetCandidate(f, candidate)
	Present(f)
	f.Transfer.Typed:SetFocus()
end
