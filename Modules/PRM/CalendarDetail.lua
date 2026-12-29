--[[
	PRM Calendar Raid Detail panel (AD-78 §3, CDKP-075 chunk 78B). Source-agnostic: a docked panel beside the Blizzard
	Calendar that shows one raid team's schedule for a day (single view), or every team on a day (list view).
	Data comes only from the overlay's entries (`Overlay.DayList`) and the lazy handler registry
	(`Overlay.Handlers(source)`: describe / navState / open). Nothing here knows where an entry came from.

	Chunk 78B: panel shell, pure model (BuildDay), selection / toggle / swap-in-place, single + list + back views,
	visual tokens, WindowState, OpenMainOnTab8 and CTA painting + dispatch.
	Chunk 78C: Blizzard-frame hooks + HideBlizzardView, month-change re-resolve (OnPaint), RefreshTeamUI re-render,
	Escape keyboard handling and combat regen (no keyboard / propagation calls while InCombatLockdown()).

	Hard rules (AD-78 §1.2 / §8): scripts on our own frames use HookScript only, no guild-side module
	reference, anonymous panel frame (PRM-001), no backdrop API use, no Unicode arrows in FontStrings
	(the chevright atlas glyph is used), every string through LK(key, fallback) with the AD-78 §4 English text.
]]
local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.CalendarDetail = PRM.CalendarDetail or {}
local Detail = PRM.CalendarDetail
Detail.TOKENS = Detail.TOKENS or {}
local TOKENS = Detail.TOKENS

local type, tostring, pairs, ipairs, tonumber, pcall = type, tostring, pairs, ipairs, tonumber, pcall
local floor, max, min = math.floor, math.max, math.min
local concat = table.concat

local PANEL_W, CARD_W, INSET = 320, 298, 11
local MIN_H, MAX_H = 252, 400
local HEADER_H = 66
local HEADER_SUB_H = 82   -- header with a subtitle line under a title that shares the top row with Back
local SLOT_H = 32
local MAX_SLOTS, MAX_OFFICERS = 3, 5
local ROW_H, ROW_GAP = 40, 4
local POOL_ROWS = 8

------------------------------------------------
-- helpers
------------------------------------------------
local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

local function Safe(fn, ...)
	local a, b, c = ...
	local ok = xpcall(function() return fn(a, b, c) end, geterrorhandler and geterrorhandler() or function(e) return e end)
	return ok
end

local function Widgets() return CommDKP.Widgets end
local function Overlay() return PRM.CalendarOverlay end
local function TI() return PRM.TeamInfo end

local function Text(s)
	local W = Widgets()
	if W and W.SafeText then return W.SafeText(s) end
	return tostring(s == nil and "" or s)
end

local function InCombat() return InCombatLockdown and InCombatLockdown() and true or false end

local function Rgb(hex)
	return { tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255 }
end
local function Hexify(r, g, b)
	return ("|cff%02x%02x%02x"):format(floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5))
end
local function Paint(tex, c, a)
	if tex and c then tex:SetColorTexture(c[1], c[2], c[3], a or 1) end
end

------------------------------------------------
-- §3.6 tokens (UX §1). Community accent is read from Theme at render, never cached.
------------------------------------------------
local COMMON = { body = Rgb("F2E6CF"), muted = Rgb("B9A789"), disabled = Rgb("7E6F59"), warn = Rgb("F0A23B") }
local function Tok(name, t) t.common = COMMON; TOKENS[name] = t end

Tok("team", {
	bg0 = Rgb("0E1614"), bg1 = Rgb("131C1A"), bg2 = Rgb("1A2724"), bg3 = Rgb("223330"),
	line = Rgb("2E6B65"), rule = Rgb("24504B"),
	accent = function()
		local Theme = CommDKP.Theme
		local r, g, b = nil, nil, nil
		if Theme and Theme.Color then r, g, b = Theme:Color("prmHi") end
		if not r then r, g, b = 0.545, 0.859, 0.824 end
		return r, g, b
	end,
	accentHex = function()
		local Theme = CommDKP.Theme
		return (Theme and Theme.Hex and Theme:Hex("prmHi")) or "|cff8BDBD2"
	end,
})
Tok("guild", {
	bg0 = Rgb("120E0A"), bg1 = Rgb("1A140F"), bg2 = Rgb("241C14"), bg3 = Rgb("2F2519"),
	line = Rgb("5A4731"), rule = Rgb("3D3024"),
	pillFill = Rgb("4A3A12"), pillText = Rgb("FFE27A"), ctaText = Rgb("D9AD33"),
	accent = function() return 1, 0.82, 0 end,
	accentHex = function() return "|cffFFD100" end,
})
Tok("mixed", {
	bg0 = Rgb("101313"), bg1 = Rgb("171B1B"), bg2 = Rgb("1F2424"), bg3 = Rgb("2A3130"),
	line = Rgb("434B49"), rule = Rgb("2F3634"),
	accent = function() return 0.604, 0.541, 0.439 end,
	accentHex = function() return "|cff9A8A70" end,
})

local function KindOf(isGuild) return isGuild and "guild" or "team" end

-- accent over bg1 at alpha 0.25 (Community pill fill follows the user's accent preset)
local function PillFill(T)
	if T.pillFill then return T.pillFill end
	local r, g, b = T.accent()
	return { T.bg1[1] * 0.75 + r * 0.25, T.bg1[2] * 0.75 + g * 0.25, T.bg1[3] * 0.75 + b * 0.25 }
end

local WHITE, MUTED_HEX = "|cffFFFFFF", Hexify(COMMON.muted[1], COMMON.muted[2], COMMON.muted[3])

------------------------------------------------
-- §3.3 pure model
------------------------------------------------
-- Groups the overlay's sorted entries by (source, teamId) in first-appearance order; one row per team.
function Detail.BuildDay(list)
	local rows, byKey = {}, {}
	if type(list) ~= "table" then return rows end
	for _, e in ipairs(list) do
		local key = tostring(e.source) .. "\0" .. tostring(e.teamId)
		local row = byKey[key]
		if not row then
			row = { source = e.source, teamId = e.teamId, teamName = e.teamName, isGuild = e.isGuild == true, slots = {} }
			byKey[key] = row
			rows[#rows + 1] = row
		end
		row.slots[#row.slots + 1] = e
	end
	return rows
end

local function FindRow(rows, source, teamId)
	for _, row in ipairs(rows) do
		if row.source == source and row.teamId == teamId then return row end
	end
end

function Detail:IsSelected(chip)
	local s = self.sel
	if not s or type(chip) ~= "table" or chip.dateKey ~= s.dateKey then return false end
	if chip.more then return s.fromMore == true end
	local e = chip.entry
	return (not s.fromMore) and e ~= nil and e.source == s.source and e.teamId == s.teamId
end

------------------------------------------------
-- §3.2 shared navigation helpers
------------------------------------------------
function Detail.WindowState()
	if CommDKP:GetMainWindow() then return nil end
	return InCombat() and "combat" or "loading"
end

function Detail.OpenMainOnTab8()                       -- precedent: Modules/SettingsPanel.lua
	if not CommDKP:GetMainWindow() then return false, "loading" end
	local ui = CommDKP.UIConfig
	if not (ui and ui:IsShown()) then CommDKP:Toggle()
	elseif CommDKP.FocusWindow then CommDKP:FocusWindow(ui) end
	local tab = ui and ui.SideTabs and ui.SideTabs[8]
	if not (tab and tab:IsShown()) then return false, "notab" end
	CommDKP:SelectSideTab(8, true)
	return true
end

local WHY_KEY = {
	archived = { "CAL_DETAIL_WHY_ARCHIVED", "This team is archived." },
	noguild  = { "CAL_DETAIL_WHY_NOGUILD", "You are no longer in this guild." },
	combat   = { "CAL_DETAIL_WHY_COMBAT", "Available after combat." },
	loading  = { "CAL_DETAIL_WHY_LOADING", "Available once CommunityDKP Forever has loaded." },
	locked   = { "CAL_DETAIL_WHY_LOCKED", "Not available during a bid or raid." },
	failed   = { "CAL_DETAIL_WHY_FAILED", "Could not open this team right now." },
}
local FAIL_STATE = { locked = "locked", unguilded = "noguild", not_member = "archived", invalid_ctx = "archived" }
local function WhyText(state)
	local k = WHY_KEY[state] or WHY_KEY.failed
	return LK(k[1], k[2])
end

------------------------------------------------
-- panel construction (out of combat only, anonymous frame)
------------------------------------------------
local function Card(parent)
	local W = Widgets()
	local c = CreateFrame("Frame", nil, parent)
	c.fill = c:CreateTexture(nil, "BACKGROUND")
	c.fill:SetAllPoints()
	c.edges = W.CreatePixelBorder(c, COMMON.muted)
	c:Hide()
	return c
end

local function FS(parent, role, justify)
	local W = Widgets()
	local fs = W.CreateText(parent, role, "", justify)
	if fs.SetWordWrap then fs:SetWordWrap(false) end
	return fs
end

local function BuildHeader(p)
	local W = Widgets()
	local h = CreateFrame("Frame", nil, p)
	h:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
	h:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, 0)
	h:SetHeight(HEADER_H)
	h.pill = h:CreateTexture(nil, "ARTWORK")
	h.pillText = FS(h, "label", "CENTER")
	h.name = FS(h, "title", "LEFT")
	h.name:SetWidth(276)
	h.name:SetPoint("TOPLEFT", h, "TOPLEFT", 14, -28)
	h.date = FS(h, "caption", "LEFT")
	h.date:SetPoint("TOPLEFT", h, "TOPLEFT", 14, -46)
	h.sub = FS(h, "caption", "LEFT")
	h.sub:SetWidth(276)
	h.sub:Hide()
	h.rule = h:CreateTexture(nil, "ARTWORK")
	h.rule:SetPoint("BOTTOMLEFT", h, "BOTTOMLEFT", 0, 0)
	h.rule:SetPoint("BOTTOMRIGHT", h, "BOTTOMRIGHT", 0, 0)
	h.rule:SetHeight(1)
	h.close = W.CreateCloseButton(h)
	h.close:SetSize(18, 18)
	h.close:SetPoint("TOPRIGHT", h, "TOPRIGHT", -8, -8)
	h.close:HookScript("OnClick", function() Safe(Detail.Close, Detail, "close") end)
	-- "<- All raids (N)" Back: bg2 fill, line border, flipped chevright glyph (no Unicode arrow)
	local back = CreateFrame("Button", nil, h)
	back:SetSize(100, 18)
	back:SetPoint("TOPLEFT", h, "TOPLEFT", INSET, -8)
	back.fill = back:CreateTexture(nil, "BACKGROUND")
	back.fill:SetAllPoints()
	back.edges = W.CreatePixelBorder(back, COMMON.muted)
	back.glyph = back:CreateTexture(nil, "ARTWORK")
	back.glyph:SetSize(10, 10)
	back.glyph:SetPoint("LEFT", back, "LEFT", 5, 0)
	pcall(W.SetGlyph, back.glyph, "chevright")
	local gi = W.GLYPH.chevright
	local gx, gy = (gi % 8) / 8, floor(gi / 8) / 8
	back.glyph:SetTexCoord(gx + 0.125, gx, gy, gy + 0.125)   -- horizontal flip: points left
	back.label = FS(back, "caption", "LEFT")
	back.label:SetPoint("LEFT", back.glyph, "RIGHT", 4, 0)
	back:HookScript("OnClick", function() Safe(Detail.OnBack, Detail) end)
	back:Hide()
	h.back = back
	return h
end

local function BuildSched(p)
	local c = Card(p)
	c.title = FS(c, "label", "LEFT")
	c.title:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -6)
	c.tz = FS(c, "label", "RIGHT")
	c.tz:SetPoint("TOPRIGHT", c, "TOPRIGHT", -8, -6)
	c.slots = {}
	for i = 1, MAX_SLOTS do
		local s = { sep = c:CreateTexture(nil, "ARTWORK"), l1 = FS(c, "body", "LEFT"), l2 = FS(c, "caption", "LEFT") }
		s.l1:SetWidth(CARD_W - 16)
		s.l2:SetWidth(CARD_W - 16)
		c.slots[i] = s
	end
	c.more = FS(c, "caption", "LEFT")
	c.note = FS(c, "caption", "LEFT")
	c.note:SetWidth(CARD_W - 16)
	if c.note.SetWordWrap then c.note:SetWordWrap(true) end
	if c.note.SetMaxLines then c.note:SetMaxLines(2) end
	if c.note.SetJustifyV then c.note:SetJustifyV("TOP") end
	c.setBy = FS(c, "caption", "LEFT")
	return c
end

local function BuildOfficers(p)
	local c = Card(p)
	c.title = FS(c, "label", "LEFT")
	c.title:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -6)
	c.cells = {}
	for i = 1, MAX_OFFICERS do
		c.cells[i] = { name = FS(c, "body", "LEFT"), role = FS(c, "caption", "RIGHT") }
		c.cells[i].name:SetWidth(84)
		c.cells[i].role:SetWidth(56)
	end
	c.more = FS(c, "caption", "LEFT")
	return c
end

local function BuildFooter(p)
	local W = Widgets()
	local f = CreateFrame("Frame", nil, p)
	f:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
	f:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", 0, 0)
	f.rule = f:CreateTexture(nil, "ARTWORK")
	f.rule:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
	f.rule:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
	f.rule:SetHeight(1)
	f.reason = FS(f, "caption", "CENTER")
	f.reason:SetWidth(CARD_W)
	local b = CreateFrame("Button", nil, f)
	b:SetSize(CARD_W, 24)
	b:SetPoint("BOTTOM", f, "BOTTOM", 0, 10)
	b:RegisterForClicks("LeftButtonUp")
	b.fill = b:CreateTexture(nil, "BACKGROUND")
	b.fill:SetAllPoints()
	b.edges = W.CreatePixelBorder(b, COMMON.muted)
	b.label = FS(b, "body", "CENTER")
	b.label:SetPoint("CENTER", b, "CENTER", 0, 0)
	b:HookScript("OnClick", function() Safe(Detail.OnCTAClick, Detail) end)
	b:HookScript("OnEnter", function(self) Safe(Detail.OnCTAEnter, Detail, self) end)
	b:HookScript("OnLeave", function() Safe(Detail.OnCTALeave, Detail) end)
	f.cta = b
	f:Hide()
	return f
end

local function BuildRow(list, i)
	local W = Widgets()
	local r = CreateFrame("Button", nil, list)
	r:SetSize(CARD_W, ROW_H)
	r:RegisterForClicks("LeftButtonUp")
	r.fill = r:CreateTexture(nil, "BACKGROUND")
	r.fill:SetAllPoints()
	r.edges = W.CreatePixelBorder(r, COMMON.muted)
	r.rail = r:CreateTexture(nil, "ARTWORK")
	r.rail:SetSize(3, ROW_H)
	r.rail:SetPoint("TOPLEFT", r, "TOPLEFT", 0, 0)
	r.l1 = FS(r, "body", "LEFT")
	r.l1:SetPoint("TOPLEFT", r, "TOPLEFT", 10, -6)
	r.l1:SetWidth(CARD_W - 40)
	r.l2 = FS(r, "caption", "LEFT")
	r.l2:SetPoint("TOPLEFT", r, "TOPLEFT", 10, -22)
	r.l2:SetWidth(CARD_W - 40)
	r.chev = r:CreateTexture(nil, "ARTWORK")
	r.chev:SetSize(12, 12)
	r.chev:SetPoint("RIGHT", r, "RIGHT", -8, 0)
	pcall(W.SetGlyph, r.chev, "chevright")
	r:HookScript("OnEnter", function(self) Safe(Detail.PaintRow, Detail, self, "hover") end)
	r:HookScript("OnLeave", function(self) Safe(Detail.PaintRow, Detail, self, nil) end)
	r:HookScript("OnMouseDown", function(self) Safe(Detail.PaintRow, Detail, self, "press") end)
	r:HookScript("OnMouseUp", function(self) Safe(Detail.PaintRow, Detail, self, self:IsMouseOver() and "hover" or nil) end)
	r:HookScript("OnClick", function(self) Safe(Detail.OnRowClick, Detail, self) end)
	r:Hide()
	return r
end

local function BuildList(p)
	local l = CreateFrame("Frame", nil, p)
	l:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -(HEADER_H + 6))
	l:SetPoint("TOPRIGHT", p, "TOPRIGHT", 0, -(HEADER_H + 6))
	l:SetHeight(POOL_ROWS * (ROW_H + ROW_GAP) + 24)
	l.rows = {}
	for i = 1, POOL_ROWS do l.rows[i] = BuildRow(l, i) end
	l.hint = FS(l, "caption", "LEFT")
	l.hint:SetWidth(CARD_W)
	l:Hide()
	return l
end

------------------------------------------------
-- §3.5 Escape / combat regen (HookScript only; zero keyboard calls while in combat)
------------------------------------------------
function Detail:OnCTALeave()
	if GameTooltip then GameTooltip:Hide() end
end

function Detail.OnPanelKeyDown(self, key)
	if InCombat() then return end
	if key == "ESCAPE" then
		self:SetPropagateKeyboardInput(false)
		Safe(Detail.Close, Detail, "escape")
	else
		self:SetPropagateKeyboardInput(true)
	end
end

function Detail.OnPanelShow(self)
	if InCombat() then return end
	self:SetPropagateKeyboardInput(true)
	self:EnableKeyboard(true)
end

function Detail.WirePanel(p)
	p:HookScript("OnKeyDown", function(self, key) Safe(Detail.OnPanelKeyDown, self, key) end)
	p:HookScript("OnShow", function(self) Safe(Detail.OnPanelShow, self) end)
	if not Detail.eventFrame then
		local ef = CreateFrame("Frame")
		ef:RegisterEvent("PLAYER_REGEN_DISABLED")
		ef:RegisterEvent("PLAYER_REGEN_ENABLED")
		ef:HookScript("OnEvent", function(_, event)
			Safe(Detail.OnRegen, Detail, event)
		end)
		Detail.eventFrame = ef
	end
end

function Detail:OnRegen(event)
	local p = self.panel
	if not p then return end
	if event == "PLAYER_REGEN_DISABLED" then
		p:EnableKeyboard(false)                       -- allowed in combat: releases keyboard capture
	elseif event == "PLAYER_REGEN_ENABLED" and p:IsShown() then
		p:SetPropagateKeyboardInput(true)
		p:EnableKeyboard(true)
		self:PaintCTA()
	end
end

-- Built lazily, only when CalendarFrame exists and we are out of combat (D-78.8). One panel per session.
function Detail:Ensure()
	if self.panel then return self.panel end
	local W = Widgets()
	local ov = Overlay()
	if not CalendarFrame or not W or not W.CreatePixelBorder or not W.CreateText or InCombat() then return nil end
	if ov and ov.broken then return nil end
	local p = CreateFrame("Frame", nil, CalendarFrame)                       -- anonymous (PRM-001)
	p:SetClampedToScreen(true)
	p:EnableMouse(true)
	p:SetSize(PANEL_W, MIN_H)
	p:SetPoint("TOPLEFT", CalendarFrame, "TOPRIGHT", 0, -24)                  -- probe H
	p:SetFrameLevel(CalendarFrame:GetFrameLevel() + 20)
	p.bg = p:CreateTexture(nil, "BACKGROUND")
	p.bg:SetAllPoints()
	p.edges = W.CreatePixelBorder(p, COMMON.muted)
	p.rail = p:CreateTexture(nil, "BORDER")
	p.rail:SetWidth(3)
	p.rail:SetPoint("TOPLEFT", p, "TOPLEFT", 0, 0)
	p.rail:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 0, 0)
	p.Header = BuildHeader(p)
	p.Sched = BuildSched(p)
	p.Officers = BuildOfficers(p)
	p.Footer = BuildFooter(p)
	p.List = BuildList(p)
	p:Hide()
	self.panel = p
	Detail.WirePanel(p)
	return p
end

------------------------------------------------
-- rendering
------------------------------------------------
local function ServerNow()
	local t = C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime and C_DateAndTime.GetCurrentCalendarTime()
	if type(t) ~= "table" then return nil end
	return t
end

local function LocalOffset()
	local TeamInfo, sv = TI(), ServerNow()
	if not (TeamInfo and sv and tonumber(sv.hour) and tonumber(sv.minute)) then return 0 end
	local lt = date("*t")
	return TeamInfo.LocalOffset(sv.hour, sv.minute, lt.hour, lt.min)
end

local MONTHS = { "January", "February", "March", "April", "May", "June", "July", "August", "September", "October",
	"November", "December" }
local DAYS = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

local function DateText(sel)
	local TeamInfo = TI()
	local dn = TeamInfo and TeamInfo.DayName and TeamInfo.DayName(sel.wday)
	if type(dn) ~= "string" or dn == "" then dn = LK("CTEAM_DAY_" .. tostring(sel.wday), DAYS[sel.wday] or "") end
	local mn = LK("CAL_MONTH_" .. tostring(sel.m), MONTHS[sel.m] or "")
	return LK("CAL_DETAIL_DATE", "%s, %s %d, %d"):format(dn, mn, sel.d, sel.y)
end

-- AD-81: the overlay owns the 12h / 24h choice; it is optional at runtime, so fall back to 24h.
local function Clock(min)
	local O = Overlay()
	if O and O.FormatTime then return O.FormatTime(min) end
	local TeamInfo = TI()
	return TeamInfo and TeamInfo.FormatClock(min) or ""
end

local function SlotLine1(e, offset)
	local sv = Clock(e.startMin)
	if offset ~= 0 then
		return MUTED_HEX .. LK("CAL_TT_TIME_LOCAL", "%s server (%s local)"):format(
			WHITE .. sv .. "|r" .. MUTED_HEX, WHITE .. Clock(e.startMin + offset) .. "|r" .. MUTED_HEX) .. "|r"
	end
	return MUTED_HEX .. LK("CAL_TT_TIME", "%s server"):format(WHITE .. sv .. "|r" .. MUTED_HEX) .. "|r"
end

local function SlotLine2(e)
	local TeamInfo = TI()
	local parts = {}
	if e.durMin then parts[#parts + 1] = TeamInfo.FormatDur(e.durMin) end
	if type(e.label) == "string" and e.label ~= "" then parts[#parts + 1] = Text(e.label) end
	return concat(parts, " · ")
end

local function Color(fs, c, a)
	if fs and c then fs:SetTextColor(c[1], c[2], c[3], a or 1) end
end

local function Edges(edges, c)
	local W = Widgets()
	if edges and c then W.SetPixelBorderColor(edges, { c[1], c[2], c[3], 1 }) end
end

local function Chrome(p, T)
	Paint(p.bg, T.bg0, 1)
	Edges(p.edges, T.line)
	local r, g, b = T.accent()
	p.rail:SetColorTexture(r, g, b, 1)
	Paint(p.Header.rule, T.rule, 1)
	Paint(p.Footer.rule, T.rule, 1)
end

local function StyleCard(c, T)
	Paint(c.fill, T.bg1, 1)
	Edges(c.edges, T.rule)
	local r, g, b = T.accent()
	Color(c.title, { r, g, b })
end

-- Header: kind pill (single only), name, date, optional Back (single opened from the list).
local function RenderHeader(p, T, sel, o)
	local h = p.Header
	local r, g, b = T.accent()
	h.pill:ClearAllPoints()
	if o.pill then
		local x = sel.back and (INSET + 100 + 6) or 14
		local label = o.pill
		h.pillText:SetText(label)
		local w = ((h.pillText.GetStringWidth and h.pillText:GetStringWidth()) or 90) + 14
		h.pill:SetPoint("TOPLEFT", h, "TOPLEFT", x, -10)
		h.pill:SetSize(w, 14)
		Paint(h.pill, PillFill(T), 1)
		h.pillText:ClearAllPoints()
		h.pillText:SetPoint("CENTER", h.pill, "CENTER", 0, 0)
		if T.pillText then Color(h.pillText, T.pillText) else Color(h.pillText, { r, g, b }) end
		h.pill:Show(); h.pillText:Show()
	else
		h.pill:Hide(); h.pillText:Hide()
	end
	h.name:SetText(o.name)
	Color(h.name, { r, g, b })
	-- A subtitle takes the pill's place: the title moves up unless Back holds the top row.
	local showBack = sel.back and o.backCount and true or false
	local nameY, dateY, height = -28, -46, HEADER_H
	if o.subtitle then
		if showBack then dateY, height = -62, HEADER_SUB_H else nameY = -10 end
		h.sub:ClearAllPoints()
		h.sub:SetPoint("TOPLEFT", h, "TOPLEFT", 14, nameY - 18)
		h.sub:SetText(o.subtitle)
		Color(h.sub, COMMON.body)
		h.sub:Show()
	else
		h.sub:Hide()
	end
	h.name:ClearAllPoints()
	h.name:SetPoint("TOPLEFT", h, "TOPLEFT", 14, nameY)
	h.date:ClearAllPoints()
	h.date:SetPoint("TOPLEFT", h, "TOPLEFT", 14, dateY)
	h:SetHeight(height)
	p.headerH = height
	h.date:SetText(DateText(sel))
	Color(h.date, COMMON.muted)
	local back = h.back
	if showBack then
		back.label:SetText(LK("CAL_DETAIL_BACK", "All raids (%d)"):format(o.backCount))
		Paint(back.fill, T.bg2, 1)
		Edges(back.edges, T.line)
		Color(back.label, COMMON.body)
		back.glyph:SetVertexColor(COMMON.muted[1], COMMON.muted[2], COMMON.muted[3])
		back:Show()
	else
		back:Hide()
	end
end

local function HideBody(p)
	p.Sched:Hide(); p.Officers:Hide(); p.Footer:Hide(); p.List:Hide()
end

local function Resize(p, h)
	p:SetHeight(max(MIN_H, min(MAX_H, h)))
end

local function Describe(row)
	local ov = Overlay()
	local h = ov and ov.Handlers and ov.Handlers(row.source)
	if not (h and h.describe) then return nil end
	local ok, d = pcall(h.describe, row.teamId)
	if ok and type(d) == "table" then return d end
end

local function RenderSched(p, T, row, d)
	local c = p.Sched
	StyleCard(c, T)
	local TeamInfo = TI()
	local offset = LocalOffset()
	c.title:SetText(LK("CAL_DETAIL_SCHED", "RAID SCHEDULE"))
	c.tz:SetText(offset ~= 0 and LK("CAL_DETAIL_TZ_BOTH", "server · local") or LK("CAL_DETAIL_TZ_SERVER", "server time"))
	Color(c.tz, COMMON.disabled)
	local y = 22
	local shown = min(#row.slots, MAX_SLOTS)
	for i, s in ipairs(c.slots) do
		local e = row.slots[i]
		if e and i <= shown then
			s.sep:ClearAllPoints(); s.l1:ClearAllPoints(); s.l2:ClearAllPoints()
			if i > 1 then
				s.sep:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -(y - 2))
				s.sep:SetSize(CARD_W - 16, 1)
				Paint(s.sep, T.rule, 1)
				s.sep:Show()
			else
				s.sep:Hide()
			end
			s.l1:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -y)
			s.l1:SetText(SlotLine1(e, offset)); Color(s.l1, COMMON.body)
			s.l1:Show()
			local l2 = SlotLine2(e)
			if l2 ~= "" then
				s.l2:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -(y + 14))
				s.l2:SetText(l2); Color(s.l2, COMMON.muted)
				s.l2:Show()
			else
				s.l2:Hide()
			end
			y = y + SLOT_H
		else
			s.sep:Hide(); s.l1:Hide(); s.l2:Hide()
		end
	end
	c.more:ClearAllPoints()
	if #row.slots > MAX_SLOTS then
		c.more:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -y)
		c.more:SetText(LK("CAL_DETAIL_MORE_SLOTS", "+%d more slots"):format(#row.slots - MAX_SLOTS))
		Color(c.more, COMMON.muted)
		c.more:Show()
		y = y + 14
	else
		c.more:Hide()
	end
	local note = d and type(d.note) == "string" and d.note ~= "" and Text(d.note) or nil
	c.note:ClearAllPoints()
	if note then
		if not c.note.SetMaxLines and TeamInfo and TeamInfo.Utf8Cut and TeamInfo.Utf8Len(note) > 80 then
			note = TeamInfo.Utf8Cut(note, 79) .. "…"
		end
		c.note:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -(y + 2))
		c.note:SetText(note); Color(c.note, COMMON.muted)
		c.note:Show()
		y = y + 30
	else
		c.note:Hide()
	end
	local by = d and d.stamp and TeamInfo and TeamInfo.SetByText and TeamInfo.SetByText(d.stamp)
	c.setBy:ClearAllPoints()
	if by then
		c.setBy:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -y)
		c.setBy:SetText(by); Color(c.setBy, COMMON.muted, 0.85)
		c.setBy:Show()
		y = y + 16
	else
		c.setBy:Hide()
	end
	y = y + 6
	c:ClearAllPoints()
	c:SetPoint("TOPLEFT", p, "TOPLEFT", INSET, -((p.headerH or HEADER_H) + 6))
	c:SetSize(CARD_W, y)
	c:Show()
	return y
end

-- AD-78 §3.1: Community only. Double guard: entry.isGuild ~= true AND describe().community == true.
local function RenderOfficers(p, T, row, d, top)
	local c = p.Officers
	local list = d and d.community == true and row.isGuild ~= true and row.slots[1].isGuild ~= true
		and type(d.officers) == "table" and d.officers or nil
	if not list or #list == 0 then c:Hide(); return 0 end
	StyleCard(c, T)
	c.title:SetText(LK("CAL_DETAIL_OFFICERS", "TEAM OFFICERS (%d)"):format(#list))
	local r, g, b = T.accent()
	local n = min(#list, MAX_OFFICERS)
	for i, cell in ipairs(c.cells) do
		local o = list[i]
		if o and i <= n then
			local col, rw = (i - 1) % 2, floor((i - 1) / 2)
			local x, y = 8 + col * 146, 22 + rw * 16
			cell.name:ClearAllPoints(); cell.role:ClearAllPoints()
			cell.name:SetPoint("TOPLEFT", c, "TOPLEFT", x, -y)
			cell.role:SetPoint("TOPLEFT", c, "TOPLEFT", x + 86, -y)
			cell.name:SetText(Text(o.name)); Color(cell.name, COMMON.body)
			cell.role:SetText(Text(o.roleText))
			if o.role == "CREATOR" then Color(cell.role, { r, g, b }) else Color(cell.role, COMMON.muted) end
			cell.name:Show(); cell.role:Show()
		else
			cell.name:Hide(); cell.role:Hide()
		end
	end
	local h = 22 + math.ceil(n / 2) * 16
	c.more:ClearAllPoints()
	if #list > MAX_OFFICERS then
		c.more:SetPoint("TOPLEFT", c, "TOPLEFT", 8, -h)
		c.more:SetText(LK("CAL_DETAIL_MORE_OFFICERS", "+%d more officers"):format(#list - MAX_OFFICERS))
		Color(c.more, COMMON.muted)
		c.more:Show()
		h = h + 14
	else
		c.more:Hide()
	end
	h = h + 6
	c:ClearAllPoints()
	c:SetPoint("TOPLEFT", p, "TOPLEFT", INSET, -top)
	c:SetSize(CARD_W, h)
	c:Show()
	return h + 6
end

------------------------------------------------
-- CTA (AD-78 §3.1 navState, §3.2 open failures)
------------------------------------------------
local function PaintCTA(f, T, enabled, reason, view, isGuild, tip)
	local b = f.cta
	b.cdkpEnabled = enabled
	b.cdkpTip = tip or isGuild and LK("CAL_DETAIL_CTA_TT_GUILD", "Opens Team Overview")
		or (view == "manage" and LK("CAL_DETAIL_CTA_TT_MANAGE", "Opens Manage Team")
		or LK("CAL_DETAIL_CTA_TT_OVERVIEW", "Opens the read-only Team Overview"))
	b.label:SetText(LK("CAL_DETAIL_CTA", "Open Team Overview"))
	if enabled then
		Paint(b.fill, T.bg3, 1)
		Edges(b.edges, T.line)
		local r, g, bl = T.accent()
		if T.ctaText then r, g, bl = T.ctaText[1], T.ctaText[2], T.ctaText[3] end
		b.label:SetTextColor(r, g, bl, 1)
	else
		Paint(b.fill, T.bg2, 1)
		Edges(b.edges, T.rule)
		Color(b.label, COMMON.disabled)
	end
	if reason then
		f.reason:SetText(reason); Color(f.reason, COMMON.warn)
		f.reason:ClearAllPoints()
		f.reason:SetPoint("BOTTOM", b, "TOP", 0, 6)
		f.reason:Show()
		f:SetHeight(62)
	else
		f.reason:Hide()
		f:SetHeight(44)
	end
	f:Show()
end

-- Re-evaluates the CTA for the open single view. Also called by chunk 78C on PLAYER_REGEN_ENABLED.
function Detail:PaintCTA()
	local p, s = self.panel, self.sel
	if not (p and s and s.view == "single") then return end
	local ov = Overlay()
	local h = ov and ov.Handlers and ov.Handlers(s.source)
	local f = p.Footer
	if not (h and h.open) then f:Hide(); return end              -- no handler: no CTA (§3.1)
	local T = TOKENS[s.kind or "team"]
	local state, view = "ok", "overview"
	if h.navState then
		local ok, st, vw = pcall(h.navState, s.teamId)
		if ok and type(st) == "string" then state = st end
		if ok and type(vw) == "string" then view = vw end
	end
	local reason
	if state ~= "ok" then reason = WhyText(state)
	elseif self.openFail then reason = WhyText(FAIL_STATE[self.openFail] or "failed") end
	PaintCTA(f, T, state == "ok", reason, view, s.kind == "guild", s.ctaTip)
end

function Detail:OnCTAEnter(btn)
	if not (GameTooltip and btn.cdkpTip) then return end
	GameTooltip:SetOwner(btn, "ANCHOR_TOP")
	GameTooltip:SetText(Text(btn.cdkpTip), 1, 1, 1)
	GameTooltip:Show()
end

function Detail:OnCTAClick()
	local s = self.sel
	if not (s and s.view == "single" and self.panel and self.panel.Footer.cta.cdkpEnabled) then return end
	local ov = Overlay()
	local h = ov and ov.Handlers and ov.Handlers(s.source)
	if not (h and h.open) then return end
	if h.navState then                                              -- re-check: state may have changed since paint
		local ok, st = pcall(h.navState, s.teamId)
		if ok and type(st) == "string" and st ~= "ok" then self.openFail = nil; return self:PaintCTA() end
	end
	local ok, okOpen, why = pcall(h.open, s.teamId)
	if not ok then self.openFail = "failed"
	elseif okOpen then self.openFail = nil
	else self.openFail = why or "failed" end
	self:PaintCTA()
end

------------------------------------------------
-- views
------------------------------------------------
function Detail:RenderSingle(row)
	local p, s = self.panel, self.sel
	local kind = KindOf(row.isGuild)
	local T = TOKENS[kind]
	s.kind = kind
	HideBody(p)
	Chrome(p, T)
	local d = Describe(row)
	local backCount = s.back and self.listCount or nil
	-- Optional describe() fields: `subtitle` (replaces the kind pill) and `ctaTip`.
	local subtitle = d and type(d.subtitle) == "string" and d.subtitle ~= "" and Text(d.subtitle) or nil
	s.ctaTip = d and type(d.ctaTip) == "string" and d.ctaTip ~= "" and d.ctaTip or nil
	local pill = not subtitle and (kind == "guild" and LK("CAL_DETAIL_KIND_GUILD", "GUILD RAID TEAM")
		or LK("CAL_DETAIL_KIND_TEAM", "COMMUNITY TEAM")) or nil
	RenderHeader(p, T, s, { pill = pill, subtitle = subtitle, name = Text(row.teamName), backCount = backCount })
	local y = p.headerH + 6
	y = y + RenderSched(p, T, row, d) + 6
	y = y + RenderOfficers(p, T, row, d, y)
	self:PaintCTA()
	local fh = p.Footer:IsShown() and p.Footer:GetHeight() or 0
	Resize(p, y + fh)
end

function Detail:RenderList(rows)
	local p, s = self.panel, self.sel
	local T = TOKENS.mixed
	s.kind = "mixed"
	self.listCount = #rows
	HideBody(p)
	Chrome(p, T)
	RenderHeader(p, T, s, { name = LK("CAL_DETAIL_LIST_HEAD", "%d scheduled raids"):format(#rows) })
	Color(p.Header.name, { 0.91, 0.878, 0.8 })
	local L = p.List
	local n = 0
	for i, row in ipairs(rows) do
		local r = L.rows[i]
		if not r and not InCombat() then r = BuildRow(L, i); L.rows[i] = r end
		if not r then break end
		n = i
		local e = row.slots[1]
		local KT = TOKENS[KindOf(row.isGuild)]
		local ar, ag, ab = KT.accent()
		local accHex = KT.accentHex()
		r.cdkpRow = row
		r.cdkpKey = tostring(row.source) .. "\0" .. tostring(row.teamId)
		r:ClearAllPoints()
		r:SetPoint("TOPLEFT", L, "TOPLEFT", INSET, -((i - 1) * (ROW_H + ROW_GAP)))
		r.rail:SetColorTexture(ar, ag, ab, 1)
		r.l1:SetText(WHITE .. Clock(e.startMin) .. "|r " .. MUTED_HEX .. "·|r " .. accHex .. Text(row.teamName) .. "|r")
		local tag = type(e.sub) == "string" and e.sub ~= "" and Text(e.sub)
			or (row.isGuild and LK("CAL_DETAIL_TAG_GUILD", "GUILD") or LK("CAL_DETAIL_TAG_TEAM", "COMMUNITY"))
		local parts = { accHex .. tag .. "|r" }
		local l2 = SlotLine2(e)
		if l2 ~= "" then parts[#parts + 1] = MUTED_HEX .. l2 .. "|r" end
		if #row.slots > 1 then
			local k = #row.slots - 1
			parts[#parts + 1] = MUTED_HEX .. (k == 1 and LK("CAL_DETAIL_PLUS_SLOT", "+%d slot") or LK("CAL_DETAIL_PLUS_SLOTS", "+%d slots")):format(k) .. "|r"
		end
		r.l2:SetText(concat(parts, " " .. MUTED_HEX .. "·|r "))
		r:Show()
		self:PaintRow(r, (self.focusKey == r.cdkpKey) and "hover" or nil)
	end
	for i = n + 1, #L.rows do L.rows[i]:Hide() end
	L.hint:ClearAllPoints()
	L.hint:SetPoint("TOPLEFT", L, "TOPLEFT", INSET, -(n * (ROW_H + ROW_GAP) + 4))
	L.hint:SetText(LK("CAL_DETAIL_LIST_HINT", "Select a raid for details."))
	Color(L.hint, COMMON.muted)
	L:Show()
	Resize(p, HEADER_H + 6 + n * (ROW_H + ROW_GAP) + 28)
end

function Detail:PaintRow(r, state)
	local T = TOKENS.mixed
	local fill = (state == "press" and T.bg0) or (state == "hover" and T.bg3) or T.bg1
	Paint(r.fill, fill, 1)
	Edges(r.edges, state == "hover" and T.line or T.rule)
	if state == "hover" then r.chev:SetVertexColor(1, 1, 1) else r.chev:SetVertexColor(COMMON.muted[1], COMMON.muted[2], COMMON.muted[3]) end
end

-- Resolves sel against the current overlay data and paints the matching view.
function Detail:Render()
	local s = self.sel
	local p = self.panel
	if not (s and p) then return end
	local ov = Overlay()
	local rows = Detail.BuildDay(ov and ov.DayList and ov.DayList(s.wday))
	if s.view == "list" then
		if #rows == 0 then return self:Close("gone") end
		self:RenderList(rows)
	else
		local row = FindRow(rows, s.source, s.teamId)
		if not row then return self:Close("gone") end
		if s.back then self.listCount = #rows end
		self:RenderSingle(row)
	end
	if not p:IsShown() then p:Show() end
	if ov and ov.PaintSelection then ov.PaintSelection() end
end

------------------------------------------------
-- §3.3 toggle / swap in place
------------------------------------------------
local function NewSel(chip)
	local tile = chip.tile
	local dk = chip.dateKey
	if not (tile and tile.cdkpWday and type(dk) == "number" and dk > 0) then return nil end
	local ym = tile.cdkpYM0   -- F1: displayed month (adjacent-month tiles keep the grid's month)
	if type(ym) ~= "number" then ym = floor(dk / 100) end
	return { dateKey = dk, wday = tile.cdkpWday, ym = ym, y = floor(dk / 10000),
		m = floor(dk / 100) % 100, d = dk % 100 }
end

function Detail:Open(sel)
	local p = self:Ensure()
	if not p then self.sel = nil; return false end
	Safe(Detail.HideBlizzardView)
	self.openFail = nil
	self.sel = sel
	self:Render()
	return true
end

function Detail:OnChipClick(chip)
	if type(chip) ~= "table" then return end
	local cur = self.sel
	local sel = NewSel(chip)
	if not sel then return end
	if chip.more then
		if cur and cur.dateKey == sel.dateKey and cur.fromMore then return self:Close("toggle") end
		local ov = Overlay()
		local rows = Detail.BuildDay(ov and ov.DayList and ov.DayList(sel.wday))
		if #rows == 0 then return end
		sel.fromMore, sel.back = true, false
		if #rows >= 2 then
			sel.view = "list"
		else
			sel.view, sel.source, sel.teamId = "single", rows[1].source, rows[1].teamId
		end
		return self:Open(sel)
	end
	local e = chip.entry
	if not e then return end
	if cur and cur.dateKey == sel.dateKey and not cur.fromMore and cur.source == e.source and cur.teamId == e.teamId then
		return self:Close("toggle")
	end
	sel.view, sel.source, sel.teamId, sel.fromMore, sel.back = "single", e.source, e.teamId, false, false
	return self:Open(sel)
end

function Detail:OnRowClick(r)
	local s, row = self.sel, r and r.cdkpRow
	if not (s and s.view == "list" and row) then return end
	self.focusKey = r.cdkpKey
	s.view, s.source, s.teamId, s.back, s.fromMore = "single", row.source, row.teamId, true, true
	self.openFail = nil
	self:Render()
end

function Detail:OnBack()
	local s = self.sel
	if not (s and s.view == "single" and s.back) then return end
	s.view, s.back = "list", false
	self.openFail = nil
	self:Render()
end

function Detail:Close(reason)
	if not self.sel and not (self.panel and self.panel:IsShown()) then return end
	self.sel = nil
	self.focusKey = nil
	self.openFail = nil
	if self.panel then self.panel:Hide() end
	local ov = Overlay()
	if ov and ov.PaintSelection then ov.PaintSelection() end
end

------------------------------------------------
-- §3.4 Blizzard-frame interplay (probe H2: f:Hide() only; never CalendarFrame_* calls)
------------------------------------------------
local VIEW = { "CalendarViewHolidayFrame", "CalendarViewEventFrame", "CalendarViewRaidFrame" }
local EDIT = { "CalendarCreateEventFrame", "CalendarEventPickerFrame", "CalendarTexturePickerFrame", "CalendarMassInviteFrame" }

function Detail.HideBlizzardView()
	if InCombat() then return end
	for _, name in ipairs(VIEW) do
		local f = _G[name]
		if f and f.IsShown and f:IsShown() and not (f.IsProtected and f:IsProtected()) then f:Hide() end
	end
end

local hooked = setmetatable({}, { __mode = "k" })
local postHooked = false

local function CloseFor(reason)
	return function() Safe(Detail.Close, Detail, reason) end
end

function Detail:OnTeamUI(teamId)
	local s = self.sel
	if s and self.panel and self.panel:IsShown() and s.source == "teams" and s.teamId == teamId then
		Safe(Detail.Render, self)
	end
end

function Detail:OnInstall()
	for _, list in ipairs({ VIEW, EDIT }) do
		for _, name in ipairs(list) do
			local f = _G[name]
			if f and f.HookScript and not hooked[f] then
				hooked[f] = true
				f:HookScript("OnShow", CloseFor("blizzard"))
			end
		end
	end
	if not postHooked and type(CalendarFrame_ShowEventFrame) == "function" then
		postHooked = true
		hooksecurefunc("CalendarFrame_ShowEventFrame", CloseFor("blizzard"))
	end
	if CalendarFrame and CalendarFrame.HookScript and not hooked[CalendarFrame] then
		hooked[CalendarFrame] = true
		CalendarFrame:HookScript("OnHide", CloseFor("calendar"))
	end
	if PRM and PRM.RefreshTeamUI and not hooked[PRM] then
		hooked[PRM] = true
		hooksecurefunc(PRM, "RefreshTeamUI", function(_, teamId) Safe(Detail.OnTeamUI, Detail, teamId) end)
	end
end

-- Called by the overlay on every paint with the displayed month (y*100+m). Re-resolves the open selection.
function Detail:OnPaint(ym0)
	local s = self.sel
	if not s then return end
	if ym0 ~= s.ym then return self:Close("month") end
	local ov = Overlay()
	local rows = Detail.BuildDay(ov and ov.DayList and ov.DayList(s.wday))
	if s.view == "single" then
		if FindRow(rows, s.source, s.teamId) then return self:Render() end
		if s.fromMore and #rows >= 2 then
			s.view, s.source, s.teamId, s.back = "list", nil, nil, false
		elseif #rows == 1 then
			s.view, s.source, s.teamId, s.back = "single", rows[1].source, rows[1].teamId, false
		else
			return self:Close("gone")
		end
		return self:Render()
	end
	if #rows == 0 then return self:Close("gone") end
	if #rows == 1 then
		s.view, s.source, s.teamId, s.back = "single", rows[1].source, rows[1].teamId, false
	end
	return self:Render()
end

if PRM.CalendarOverlay and PRM.CalendarOverlay.IsInstalled and PRM.CalendarOverlay:IsInstalled() then
	Safe(Detail.OnInstall, Detail)
end
