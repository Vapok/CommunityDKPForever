--[[
	PRM WoW Calendar overlay (AD-76 §6, CDKP-072 chunk 76I). Client-side only: draws each active Community Team's
	raid slots as small chips on the stock Calendar day tiles and appends them to the tile tooltip.
	Hard rules (§6.6): the only calendar API member used is the month-info getter; today's date and the server clock
	come from C_DateAndTime.GetCurrentCalendarTime; no script replacement on any frame, no forced addon load or addon
	enumeration, no write to a Blizzard global, no chat sends, and every hook body runs under
	xpcall(..., geterrorhandler()).
	Loads after TeamTab.lua. Session-only: nothing is saved.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.CalendarOverlay = PRM.CalendarOverlay or {}
local Overlay = PRM.CalendarOverlay

local type, tostring, pairs, ipairs, tonumber = type, tostring, pairs, ipairs, tonumber
local sort = table.sort

local NUM_TILES = 42
local MAX_CHIPS = 2
local DIM_ALPHA = 0.55
local CHIP_H, CHIP2_H, CHIP_GAP = 13, 28, 2
local CHIP_TOP = -20
local TWO_LINE_MIN_TILE = 84   -- AD-91 §8: a shorter day tile keeps every chip on one line
local ICON_W = 12

local installed = false
local detailEnsured = false   -- N1: file-local (no extra field on Blizzard's day buttons)
Overlay.broken = false
Overlay.pending = false
local byDay = {}            -- last Collect() result: byDay[1..7] = sorted entry lists
local calendarHooked = false

------------------------------------------------
-- helpers
------------------------------------------------
local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function GoodNumber(v)
	return type(v) == "number" and not IsSecret(v) and v == v
end

-- Optional entry fields any source may set: `sub` (second chip line, also used as the entry's kind tag) and
-- `glyph` (Widgets atlas glyph drawn before the time).
local function SubText(e)
	local s = e and e.sub
	if type(s) ~= "string" or IsSecret(s) or s == "" then return nil end
	return s
end

-- Runs fn(...) so that an overlay bug can never break the stock Calendar.
local function Safe(fn, ...)
	local a, b, c = ...
	local ok = xpcall(function() return fn(a, b, c) end, geterrorhandler and geterrorhandler() or function(e) return e end)
	return ok
end

local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

local function TI() return PRM.TeamInfo end

local function Trace(fmt, ...)
	if PRM.Trace then pcall(PRM.Trace, PRM, fmt, ...) end
end

local function Hex()
	local Theme = CommDKP.Theme
	return Theme and Theme.Hex and Theme:Hex("prmHi") or "|cff4FB8B0"
end

local GOLD_HEX = "|cffFFD100"
local function RGB(token, r, g, b)
	local Theme = CommDKP.Theme
	if Theme and Theme.Color then
		local cr, cg, cb = Theme:Color(token)
		if cr then return cr, cg, cb end
	end
	return r, g, b
end

local function Plain(s)
	local W = CommDKP.Widgets
	if W and W.StripEscapes then return W.StripEscapes(s) end
	return (tostring(s or ""):gsub("|", ""))
end

------------------------------------------------
-- §6.2: sources + Collect
------------------------------------------------
local SOURCES, SOURCE_ORDER = {}, {}

function Overlay.RegisterSource(name, fn)
	if type(name) ~= "string" or type(fn) ~= "function" then return false end
	if SOURCES[name] == nil then SOURCE_ORDER[#SOURCE_ORDER + 1] = name end
	SOURCES[name] = fn
	return true
end

local function MyEntry()
	local Store = PRM.Store
	if not Store or Store.readOnly then return nil end
	local key = Store:GetMyCharKey()
	if not key then return nil end
	return Store:GetCharEntry(key)
end

local function CollectTeams(add)
	local entry = MyEntry()
	local Store = PRM.Store
	local TeamInfo = TI()
	if not entry or not TeamInfo or type(entry.member) ~= "table" then return end
	for id, m in pairs(entry.member) do
		if type(m) == "table" and m.state == "active" then
			local team = Store:GetTeam(id)
			if team and type(team.meta) == "table" and team.meta.state == "active" then
				local sched = TeamInfo.Get(team).sched
				if type(sched) == "table" and type(sched.slots) == "table" then
					local name = Plain(team.meta.name)
					for _, slot in ipairs(sched.slots) do
						add({ day = slot.day, startMin = slot.startMin, durMin = slot.durMin, label = slot.label,
							teamName = name, teamId = id, isGuild = false })
					end
				end
			end
		end
	end
end

-- CDKP-073 D-73.8 / D-77.13: default ON, no PRM character entry required. readOnly / no char key silence only
-- the Community source (CollectTeams keeps its own MyEntry guard).
local function Enabled()
	local e = MyEntry()
	return not (e and type(e.prefs) == "table" and e.prefs.calendarOverlay == false)
end

-- AD-81 D-81.4: 12h / 24h is read at call time, never cached.
local function Clock12()
	local TeamInfo = TI()
	return TeamInfo ~= nil and TeamInfo.Use12h() or false
end

function Overlay.Use12h() return Clock12() end

function Overlay.FormatTime(min)
	local TeamInfo = TI()
	if not TeamInfo then return "" end
	return TeamInfo.FormatClockAs(min, Clock12())
end

function Overlay.ChipTime(min)
	local TeamInfo = TI()
	if not TeamInfo then return "" end
	return TeamInfo.FormatClockChipAs(min, Clock12())
end

function Overlay.Collect()
	local out = { {}, {}, {}, {}, {}, {}, {} }
	byDay = out
	if not Enabled() then return out end
	local srcName
	local function add(e)
		if type(e) ~= "table" then return end
		e.source = srcName   -- AD-78 §3.1: stamped by Collect, never by the source
		local d = e.day
		if not (GoodNumber(d) and d >= 1 and d <= 7 and d == math.floor(d)) then return end
		if not GoodNumber(e.startMin) or type(e.teamName) ~= "string" then return end
		local list = out[d]
		list[#list + 1] = e
	end
	for _, name in ipairs(SOURCE_ORDER) do
		local fn = SOURCES[name]
		srcName = name
		if fn then pcall(fn, add) end
	end
	for d = 1, 7 do
		sort(out[d], function(p, q)
			if p.startMin ~= q.startMin then return p.startMin < q.startMin end
			if p.teamName ~= q.teamName then return p.teamName < q.teamName end
			return tostring(p.teamId) < tostring(q.teamId)
		end)
	end
	return out
end

Overlay.RegisterSource("teams", CollectTeams)

-- AD-78 §3.1: handler registry (describe / navState / open), independent of RegisterSource so it is order-tolerant.
local HANDLERS = {}
function Overlay.RegisterHandlers(name, h)
	if type(name) ~= "string" or type(h) ~= "table" then return false end
	HANDLERS[name] = h
	return true
end
function Overlay.Handlers(name) return HANDLERS[name] end

function Overlay.DayList(wday) return byDay[wday] end

-- nil-safe lookup: CalendarDetail.lua is optional at runtime
local function Detail() return PRM.CalendarDetail end

-- AD-78 §3.1 Community handlers (PRM-only references).
local function CommunitySwitchNeeded(id)
	local ctx = PRM:GetActiveContext()
	return not (PRM.uiMode == "PRM" and type(ctx) == "table" and ctx.teamId == id)
end

local function CommunityNavState(id)
	local Store = PRM.Store
	local key = Store and Store:GetMyCharKey()
	local entry = key and Store:GetCharEntry(key)
	local m = entry and type(entry.member) == "table" and entry.member[id]
	local team = Store and Store:GetTeam(id)
	if not (type(m) == "table" and m.state == "active" and team and type(team.meta) == "table"
		and team.meta.state == "active") or Store:IsArchivedFor(key, id) then
		return "archived"
	end
	local D = Detail()
	local ws = D and D.WindowState and D.WindowState()
	local view = PRM.TeamTab and PRM.TeamTab.ViewMode(PRM:TeamContext(id)) or "overview"
	if ws then return ws, view end
	if PRM:IsContextLocked() and CommunitySwitchNeeded(id) then return "locked", view end
	return "ok", view
end

local function CommunityDescribe(id)
	local Store, TeamInfo = PRM.Store, TI()
	local team = Store and Store:GetTeam(id)
	if not (team and TeamInfo) then return nil end
	local sched = TeamInfo.Get(team).sched
	local out = { community = true }
	if type(sched) == "table" then
		out.note = sched.note
		if type(sched.a) == "string" and sched.a ~= "" then out.stamp = sched end
	end
	local TT, W = PRM.TeamTab, CommDKP.Widgets
	if TT and TT.Authority and type(team.roles) == "table" then
		local officers = {}
		for _, o in ipairs(TT.Authority(team)) do
			officers[#officers + 1] = { name = W.SafeText(o.name), role = o.role, roleText = TT.RoleWord(o.role) }
		end
		out.officers = officers
	end
	return out
end

local function CommunityOpen(id)
	local state = CommunityNavState(id)
	if state ~= "ok" then return false, state end
	if CommunitySwitchNeeded(id) then
		local ok, why = CommDKP:SetUIMode("PRM", { teamId = id, persist = true })
		if not ok and why ~= "same" then return false, why end
	end
	local D = Detail()
	if not (D and D.OpenMainOnTab8) then return false, "loading" end
	return D.OpenMainOnTab8()
end

Overlay.RegisterHandlers("teams", { describe = CommunityDescribe, navState = CommunityNavState, open = CommunityOpen })

------------------------------------------------
-- §6.3: paint
------------------------------------------------
local eventFrame

local function EnsureRegenWatcher()
	if eventFrame then
		eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
		return
	end
	eventFrame = CreateFrame("Frame")
	eventFrame:HookScript("OnEvent", function(self, event)
		Safe(Overlay.OnWatcherEvent, self, event)
	end)
	eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
end
function Overlay.OnWatcherEvent(self, event)
		if event == "PLAYER_REGEN_ENABLED" then
			self:UnregisterEvent("PLAYER_REGEN_ENABLED")
			if Overlay.pending then
				Overlay.pending = false
				Safe(Overlay.Refresh, Overlay)
			end
		elseif event == "ADDON_LOADED" then
			if installed then
				self:UnregisterEvent("ADDON_LOADED")
			elseif CalendarFrame ~= nil then
				Safe(Overlay.Install)
				if installed then self:UnregisterEvent("ADDON_LOADED") end
			end
		end
end

local function HideExtras(c)
	if c.sub then c.sub:Hide() end
	if c.icon then c.icon:Hide() end
end

local function HideChips(b)
	local chips = b.cdkpChips
	if not chips then return end
	for i = 1, MAX_CHIPS do
		local c = chips[i]
		if c then
			c.rail:Hide(); c.pill:Hide(); c.text:Hide(); c.glyph:Hide(); HideExtras(c)
			Overlay.ChipHover(c, false)
			c:Hide()
			c.entry, c.more, c.dateKey = nil, nil, nil
		end
	end
	b.cdkpList = nil
	b.cdkpWday, b.cdkpDateKey = nil, nil
end

-- AD-78 §2.4: chips must sit above every other child of the tile (Blizzard's OverlayFrame / DarkFrame art).
-- Reads Blizzard child levels, never sets them.
local function TopLevel(b)
	local lv = b.GetFrameLevel and b:GetFrameLevel() or 0
	if b.GetChildren then
		for _, c in ipairs({ b:GetChildren() }) do
			if not c.cdkpChip and c.GetFrameLevel then
				local l = c:GetFrameLevel()
				if type(l) == "number" and l > lv then lv = l end
			end
		end
	end
	return lv + 1
end

local function MakeEdges(chip, sub, outset, thick)
	local e = {}
	for i = 1, 4 do
		local t = chip:CreateTexture(nil, "OVERLAY", nil, sub)
		t:Hide()
		e[i] = t
	end
	e[1]:SetPoint("TOPLEFT", chip, "TOPLEFT", -outset, outset)
	e[1]:SetPoint("TOPRIGHT", chip, "TOPRIGHT", outset, outset)
	e[1]:SetHeight(thick)
	e[2]:SetPoint("BOTTOMLEFT", chip, "BOTTOMLEFT", -outset, -outset)
	e[2]:SetPoint("BOTTOMRIGHT", chip, "BOTTOMRIGHT", outset, -outset)
	e[2]:SetHeight(thick)
	e[3]:SetPoint("TOPLEFT", chip, "TOPLEFT", -outset, outset)
	e[3]:SetPoint("BOTTOMLEFT", chip, "BOTTOMLEFT", -outset, -outset)
	e[3]:SetWidth(thick)
	e[4]:SetPoint("TOPRIGHT", chip, "TOPRIGHT", outset, outset)
	e[4]:SetPoint("BOTTOMRIGHT", chip, "BOTTOMRIGHT", outset, -outset)
	e[4]:SetWidth(thick)
	return e
end

local function EdgesColor(e, r, g, bl, a)
	for i = 1, 4 do e[i]:SetColorTexture(r, g, bl, a) end
end

local function EdgesShow(e, on)
	for i = 1, 4 do
		if on then e[i]:Show() else e[i]:Hide() end
	end
end

-- Hover outline (UX §2): white @ 0.55 around the chip.
function Overlay.ChipHover(c, on)
	if c.hoverEdges then EdgesShow(c.hoverEdges, on and true or false) end
end

-- AD-78 §2.1: chips are child Button frames of the stock day button (out of combat only).
local function MakeChips(b)
	local chips = {}
	for i = 1, MAX_CHIPS do
		local chip = CreateFrame("Button", nil, b)
		local y = CHIP_TOP - (i - 1) * (CHIP_H + CHIP_GAP)
		chip:SetSize(((b.GetWidth and b:GetWidth()) or 100) - 8, CHIP_H)
		chip:SetPoint("TOPLEFT", b, "TOPLEFT", 4, y)
		chip:RegisterForClicks("LeftButtonUp")
		chip:EnableMouse(true)
		chip.tile, chip.k, chip.cdkpChip = b, i, true
		local pill = chip:CreateTexture(nil, "ARTWORK", nil, 5)
		local rail = chip:CreateTexture(nil, "ARTWORK", nil, 6)
		local text = chip:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		local glyph = chip:CreateTexture(nil, "ARTWORK", nil, 7)
		local r, g, bl = RGB("prmHi", 0.31, 0.72, 0.69)
		rail:SetColorTexture(r, g, bl, 1)   -- recoloured per entry by ShowChip
		pill:SetColorTexture(0.031, 0.055, 0.051, 0.84)
		pill:SetPoint("TOPLEFT", chip, "TOPLEFT", 0, 0)
		rail:SetPoint("TOPLEFT", chip, "TOPLEFT", 0, 0)
		rail:SetSize(3, CHIP_H)
		text:SetJustifyH("LEFT")
		if text.SetWordWrap then text:SetWordWrap(false) end
		text:SetPoint("TOPLEFT", chip, "TOPLEFT", 5, -1)
		glyph:SetSize(9, 9)
		glyph:SetPoint("RIGHT", chip, "RIGHT", -2, 0)
		local W = CommDKP.Widgets
		if W and W.SetGlyph then pcall(W.SetGlyph, glyph, "chevright") end
		glyph:Hide()
		chip.pill, chip.rail, chip.text, chip.glyph = pill, rail, text, glyph
		chip.textX = 5
		chip.hoverEdges = MakeEdges(chip, 1, 0, 1)
		EdgesColor(chip.hoverEdges, 1, 1, 1, 0.55)
		chip.selEdges = MakeEdges(chip, 2, 1, 1.5)
		EdgesColor(chip.selEdges, 1, 1, 1, 1)
		chip:HookScript("OnEnter", function(self) Safe(Overlay.OnChipEnter, self) end)
		chip:HookScript("OnLeave", function(self) Safe(Overlay.OnChipLeave, self) end)
		chip:HookScript("OnMouseDown", function(self) Safe(Overlay.OnChipPress, self, true) end)
		chip:HookScript("OnMouseUp", function(self) Safe(Overlay.OnChipPress, self, false) end)
		chip:HookScript("OnClick", function(self) Safe(Overlay.OnChipClick, self) end)
		chip:Hide()
		chips[i] = chip
	end
	b.cdkpChips = chips
	return chips
end

-- The second line and its glyph are built on the first entry that needs them: a stock chip gains no regions.
local function SubLine(c)
	if c.sub then return c.sub end
	local sub = c:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	sub:SetJustifyH("LEFT")
	if sub.SetWordWrap then sub:SetWordWrap(false) end
	sub:SetPoint("TOPLEFT", c.text, "BOTTOMLEFT", 0, -1)   -- follows the pressed offset of line 1
	sub:SetTextColor(RGB("textMuted", 0.6, 0.6, 0.6))
	c.sub = sub
	return sub
end

local function Icon(c)
	if c.icon then return c.icon end
	local icon = c:CreateTexture(nil, "ARTWORK", nil, 7)
	icon:SetSize(10, 10)
	icon:SetPoint("TOPLEFT", c, "TOPLEFT", 5, -2)
	c.icon = icon
	return icon
end

-- Places one chip at running offset `y` and returns its height. `e` is nil for the "+%d more" chip.
local function LayoutChip(b, c, e, y)
	local w = (b.GetWidth and b:GetWidth() or 100) - 8
	if w < 20 then w = 20 end
	local two = SubText(e) ~= nil and ((b.GetHeight and b:GetHeight()) or 0) >= TWO_LINE_MIN_TILE
	local h = two and CHIP2_H or CHIP_H
	local W = CommDKP.Widgets
	local glyph = e and type(e.glyph) == "string" and W and W.SetGlyph and W.GLYPH and W.GLYPH[e.glyph] and e.glyph
	HideExtras(c)
	if glyph then
		local icon = Icon(c)
		W.SetGlyph(icon, glyph)
		icon:SetVertexColor(RGB("prmHi", 0.31, 0.72, 0.69))
		icon:Show()
	end
	c.textX = glyph and (5 + ICON_W) or 5
	c:SetPoint("TOPLEFT", b, "TOPLEFT", 4, y)   -- same anchor point: replaces the previous offset
	c:SetSize(w, h)
	c.pill:SetSize(w, h)
	c.rail:SetSize(3, h)
	c.text:SetPoint("TOPLEFT", c, "TOPLEFT", c.textX, -1)
	c.text:SetWidth(w - c.textX - 9)
	if two then
		local sub = SubLine(c)
		sub:SetWidth(w - c.textX - 2)
		sub:SetText(Plain(e.sub))
		sub:Show()
	end
	return h
end

-- Alpha is applied per region (not on the frame) so the selected outline stays at full alpha (AD-78 §2.1).
local function ShowChip(c, text, alpha, r, g, b, more)
	if r then c.rail:SetColorTexture(r, g, b, 1) end
	c.text:SetText(text)
	c:Show()
	c.pill:Show(); c.rail:Show(); c.text:Show()
	if more then c.glyph:Show() else c.glyph:Hide() end
	c.pill:SetAlpha(alpha); c.rail:SetAlpha(alpha); c.text:SetAlpha(alpha); c.glyph:SetAlpha(alpha)
	if c.sub then c.sub:SetAlpha(alpha) end
	if c.icon then c.icon:SetAlpha(alpha) end
end

-- Click / hover / press (AD-78 §2.4). Chip hover forwards the day tooltip with the chip as owner.
function Overlay.OnChipEnter(chip)
	Overlay.OnEnter(chip.tile, chip)
	Overlay.ChipHover(chip, true)
end

function Overlay.OnChipLeave(chip)
	Overlay.OnLeave(chip)
	Overlay.ChipHover(chip, false)
	chip.pressed = nil
end

function Overlay.OnChipPress(chip, down)
	chip.pressed = down and true or nil
	if chip.text and chip.text.SetPoint then
		chip.text:SetPoint("TOPLEFT", chip, "TOPLEFT", chip.textX or 5, down and -2 or -1)
	end
end

function Overlay.OnChipClick(chip)
	local D = Detail()
	if D and D.OnChipClick then Safe(D.OnChipClick, D, chip) end
end

-- Selection outlines only (cheap); called by Paint and by CalendarDetail on every open / swap / close.
function Overlay.PaintSelection()
	local D = Detail()
	for i = 1, NUM_TILES do
		local b = _G["CalendarDayButton" .. i]
		local chips = b and b.cdkpChips
		if chips then
			for k = 1, MAX_CHIPS do
				local c = chips[k]
				if c and c.selEdges then
					local on = false
					if D and D.IsSelected and c:IsShown() then
						local ok, v = pcall(D.IsSelected, D, c)
						on = ok and v and true or false
					end
					if on then
						local e = c.entry
						local r, g, bl
						if e and e.isGuild then r, g, bl = 1, 0.82, 0 else r, g, bl = RGB("prmHi", 0.31, 0.72, 0.69) end
						EdgesColor(c.selEdges, r, g, bl, 1)
					end
					EdgesShow(c.selEdges, on)
				end
			end
		end
	end
end

local function ServerNow()
	local t = C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime and C_DateAndTime.GetCurrentCalendarTime()
	if type(t) ~= "table" then return nil end
	return t
end

local function DateTitle(wday, day)
	local TeamInfo = TI()
	local name = TeamInfo and TeamInfo.DayName and TeamInfo.DayName(wday)   -- D-9: same source as the cards
	if type(name) ~= "string" or name == "" then name = LK("CTEAM_DAY_" .. tostring(wday), "") end
	return name .. " " .. tostring(day)
end

function Overlay.Paint()
	if not installed or Overlay.broken then return end
	local TeamInfo = TI()
	if not TeamInfo or not (C_Calendar and C_Calendar.GetMonthInfo) then return end
	Overlay.Collect()
	local now = ServerNow()
	local monthCache = {}
	local m0 = C_Calendar.GetMonthInfo(0) or false
	monthCache[0] = m0
	local ym0
	if m0 and GoodNumber(m0.year) and GoodNumber(m0.month) then ym0 = m0.year * 100 + m0.month end
	local hex = Hex()
	local combat = InCombatLockdown and InCombatLockdown()
	for i = 1, NUM_TILES do
		local b = _G["CalendarDayButton" .. i]
		if b then
			b.cdkpYM0 = ym0   -- F1: displayed month, stamped before OnPaint
			local day, off = b.day, b.monthOffset
			local list
			if GoodNumber(day) and GoodNumber(off) then
				local m = monthCache[off]
				if m == nil then
					m = C_Calendar.GetMonthInfo(off) or false
					monthCache[off] = m
				end
				if m and GoodNumber(m.year) and GoodNumber(m.month) and m.month >= 1 and m.month <= 12 then
					local wday = TeamInfo.Weekday(m.year, m.month, day)
					list = byDay[wday]
					b.cdkpTitle = DateTitle(wday, day)
				end
			end
			if list and #list > 0 then
				local chips = b.cdkpChips
				if not chips then
					if combat then
						Overlay.pending = true
						EnsureRegenWatcher()
					else
						chips = MakeChips(b)
					end
				end
				if chips then
					local dim = off ~= 0
					local mm = monthCache[off]
					if not dim and now and mm and GoodNumber(now.year) and GoodNumber(now.month) and GoodNumber(now.monthDay)
						and (mm.year * 10000 + mm.month * 100 + day) < (now.year * 10000 + now.month * 100 + now.monthDay) then
						dim = true   -- full-date compare against server today (displayed month may not be the current one)
					end
					local alpha = dim and DIM_ALPHA or 1
					b.cdkpList = list
					local dateKey = (mm and mm.year * 10000 + mm.month * 100 + day) or 0
					b.cdkpWday, b.cdkpDateKey = TeamInfo.Weekday(mm.year, mm.month, day), dateKey
					local lvl = TopLevel(b)
					local y = CHIP_TOP
					for k = 1, MAX_CHIPS do
						local c, e = chips[k], list[k]
						local isMore = k == MAX_CHIPS and #list > MAX_CHIPS
						y = y - LayoutChip(b, c, not isMore and e or nil, y) - CHIP_GAP
						c:SetFrameLevel(lvl)   -- our chip only, recomputed on every paint (AD-78 §2.4)
						c.dateKey = dateKey
						c.entry, c.more = nil, false
						if isMore then
							local mr, mg, mb = RGB("textMuted", 0.6, 0.6, 0.6)
							c.more = true
							ShowChip(c, LK("CAL_MORE", "+%d more"):format(#list - 1), alpha, mr, mg, mb, true)
						elseif e then
							c.entry = e
							local r, g, bl, nameHex
							if e.isGuild then
								r, g, bl, nameHex = 1, 0.82, 0, GOLD_HEX
							else
								r, g, bl = RGB("prmHi", 0.31, 0.72, 0.69)
								nameHex = hex
							end
							ShowChip(c, Overlay.ChipTime(e.startMin) .. " " .. nameHex .. e.teamName .. "|r", alpha, r, g, bl, false)
						else
							c.rail:Hide(); c.pill:Hide(); c.text:Hide(); c.glyph:Hide(); HideExtras(c)
							Overlay.ChipHover(c, false)
							c:Hide()
						end
					end
					if not detailEnsured then
						local D = Detail()
						if D and D.Ensure then detailEnsured = true; Safe(D.Ensure, D) end
					end
				end
			else
				HideChips(b)
			end
			-- §6.4: hook once per button (a plain post-hook on the stock button; scripts are never replaced)
			if not b.cdkpHooked and not combat and b.HookScript then
				b.cdkpHooked = true
				b:HookScript("OnEnter", function(self) Safe(Overlay.OnEnter, self) end)
				b:HookScript("OnLeave", function(self) Safe(Overlay.OnLeave, self) end)
			end
		end
	end
	local D = Detail()
	if D and D.OnPaint then
		if ym0 then Safe(D.OnPaint, D, ym0) end
	end
	Overlay.PaintSelection()
end

------------------------------------------------
-- §6.4: tooltip
------------------------------------------------
-- owner is optional (AD-78 §2.4): the chip forwards the tile's list / title but owns the tooltip itself.
function Overlay.OnEnter(self, owner)
	owner = owner or self
	local list = self.cdkpList
	if not list or #list == 0 or not Enabled() then return end
	local TeamInfo = TI()
	if not TeamInfo then return end
	local hex = Hex()
	local tip = GameTooltip
	if tip:GetOwner() ~= owner then
		tip:SetOwner(owner, "ANCHOR_RIGHT")
		tip:SetText(self.cdkpTitle or "")
		owner.cdkpOwnTip = true
	else
		tip:AddLine(" ")
	end
	local nGuild = 0
	for _, e in ipairs(list) do if e.isGuild then nGuild = nGuild + 1 end end
	local mixed = nGuild > 0 and nGuild < #list
	local hr, hg, hb = RGB("prmHi", 0.31, 0.72, 0.69)
	if mixed then
		tip:AddLine(LK("CAL_TT_HEAD_MIXED", "Raid teams (%d)"):format(#list), 1, 1, 1)
	elseif nGuild > 0 then
		tip:AddLine(LK("CAL_TT_HEAD_GUILD", "Guild raid teams (%d)"):format(#list), 1, 0.82, 0)
	else
		tip:AddLine(LK("CAL_TT_HEAD", "Community Team raids (%d)"):format(#list), hr, hg, hb)
	end
	local offset = 0
	local sv = ServerNow()
	if sv and GoodNumber(sv.hour) and GoodNumber(sv.minute) then
		local lt = date("*t")
		offset = TeamInfo.LocalOffset(sv.hour, sv.minute, lt.hour, lt.min)
	end
	for _, e in ipairs(list) do
		local sv_text = Overlay.FormatTime(e.startMin)
		local timeText
		if offset ~= 0 then
			timeText = LK("CAL_TT_TIME_LOCAL", "%s server (%s local)"):format(sv_text, Overlay.FormatTime(e.startMin + offset))
		else
			timeText = LK("CAL_TT_TIME", "%s server"):format(sv_text)
		end
		local nr, ng, nb = 1, 0.82, 0
		if mixed and not e.isGuild then nr, ng, nb = hr, hg, hb end   -- D-73.4: Community names read prmHi on mixed days
		tip:AddDoubleLine(e.teamName, timeText, nr, ng, nb, 1, 1, 1)
		local parts = {}
		if e.durMin then parts[#parts + 1] = TeamInfo.FormatDur(e.durMin) end
		if type(e.label) == "string" and e.label ~= "" then parts[#parts + 1] = e.label end
		local detail = table.concat(parts, " · ")
		local sub = SubText(e)
		if sub then   -- AD-91 §8: the second line in full; it replaces the Guild / Community tag
			tip:AddLine("   " .. Plain(sub), 0.7, 0.7, 0.7)
		end
		if mixed and not sub then
			local kindHex = e.isGuild and GOLD_HEX or hex
			local tag = e.isGuild and LK("CAL_TT_KIND_GUILD", "Guild") or LK("CAL_TT_KIND_TEAM", "Community")
			detail = "   " .. kindHex .. tag .. "|r" .. (detail ~= "" and (" · " .. detail) or "")
			tip:AddLine(detail, 0.7, 0.7, 0.7)
		elseif detail ~= "" then
			tip:AddLine("   " .. detail, 0.7, 0.7, 0.7)
		end
	end
	tip:AddLine(LK("CAL_TT_FOOT", "CommunityDKP Forever"), 0.7, 0.7, 0.7)
	tip:Show()
end

function Overlay.OnLeave(self)
	if self.cdkpOwnTip and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
	self.cdkpOwnTip = nil
end

------------------------------------------------
-- §6.1: install
------------------------------------------------
function Overlay.Install()
	if installed or Overlay.broken or not CalendarFrame then return end
	for i = 1, NUM_TILES do
		if not _G["CalendarDayButton" .. i] then
			Overlay.broken = true
			Trace("calendar overlay: CalendarDayButton%d missing, overlay disabled", i)
			return
		end
	end
	if type(CalendarFrame_Update) == "function" then
		hooksecurefunc("CalendarFrame_Update", function() Safe(Overlay.Paint) end)
	elseif CalendarFrame.HookScript then
		CalendarFrame:HookScript("OnShow", function() Safe(Overlay.Paint) end)
		for _, nm in ipairs({ "CalendarPrevMonthButton", "CalendarNextMonthButton" }) do
			local btn = _G[nm]
			if btn and btn.HookScript then btn:HookScript("OnClick", function() Safe(Overlay.Paint) end) end
		end
	else
		Overlay.broken = true
		Trace("calendar overlay: no hook point, overlay disabled")
		return
	end
	installed = true
	if CalendarFrame.IsShown and CalendarFrame:IsShown() then Safe(Overlay.Paint) end
	local D = Detail()
	if D and D.OnInstall then Safe(D.OnInstall, D) end
end

function Overlay:IsInstalled()
	return installed and not Overlay.broken
end

-- false only when broken; true while still waiting for the Blizzard Calendar to load.
function Overlay:IsAvailable()
	return not Overlay.broken
end

------------------------------------------------
-- §6.5: refresh
------------------------------------------------
function Overlay:Refresh()
	if not installed or Overlay.broken then return end
	if CalendarFrame and CalendarFrame.IsShown and CalendarFrame:IsShown() then Overlay.Paint() end
end

local function Hooked(obj, name)
	if type(obj) == "table" and type(obj[name]) == "function" then
		hooksecurefunc(obj, name, function() Safe(Overlay.Refresh, Overlay) end)
	end
end

if not calendarHooked then
	calendarHooked = true
	Hooked(PRM.Store, "SetMembership")
	Hooked(PRM.Store, "DeleteLocalArchive")
end

------------------------------------------------
-- §6.1 triggers (all call the same idempotent Install)
------------------------------------------------
if CalendarFrame then Safe(Overlay.Install) end                                   -- 1. immediate
if not installed and EventUtil and EventUtil.ContinueOnAddOnLoaded then            -- 2. load-on-demand callback
	EventUtil.ContinueOnAddOnLoaded("Blizzard_Calendar", function() Safe(Overlay.Install) end)
end
if not installed then                                                              -- 3. any ADDON_LOADED
	if not eventFrame then
		EnsureRegenWatcher()
		eventFrame:UnregisterEvent("PLAYER_REGEN_ENABLED")                         -- armed only when a paint is deferred
	end
	eventFrame:RegisterEvent("ADDON_LOADED")
end
if type(ToggleCalendar) == "function" then                                         -- 4. post-hook
	hooksecurefunc("ToggleCalendar", function()
		if not installed and CalendarFrame then Safe(Overlay.Install) end
	end)
end
