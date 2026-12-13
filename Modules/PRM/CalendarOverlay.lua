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

local installed = false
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

function Overlay.Collect()
	local out = { {}, {}, {}, {}, {}, {}, {} }
	byDay = out
	if not Enabled() then return out end
	local function add(e)
		if type(e) ~= "table" then return end
		local d = e.day
		if not (GoodNumber(d) and d >= 1 and d <= 7 and d == math.floor(d)) then return end
		if not GoodNumber(e.startMin) or type(e.teamName) ~= "string" then return end
		local list = out[d]
		list[#list + 1] = e
	end
	for _, name in ipairs(SOURCE_ORDER) do
		local fn = SOURCES[name]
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
	end)
	eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
end

local function HideChips(b)
	local chips = b.cdkpChips
	if not chips then return end
	for i = 1, MAX_CHIPS do
		local c = chips[i]
		if c then c.rail:Hide(); c.pill:Hide(); c.text:Hide() end
	end
	b.cdkpList = nil
end

local function MakeChips(b)
	local chips = {}
	for i = 1, MAX_CHIPS do
		local rail = b:CreateTexture(nil, "ARTWORK", nil, 6)
		local pill = b:CreateTexture(nil, "ARTWORK", nil, 5)
		local text = b:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		local r, g, bl = RGB("prmHi", 0.31, 0.72, 0.69)
		rail:SetColorTexture(r, g, bl, 1)   -- recoloured per entry by ShowChip
		pill:SetColorTexture(0.031, 0.055, 0.051, 0.84)
		text:SetJustifyH("LEFT")
		if text.SetWordWrap then text:SetWordWrap(false) end
		local y = (i == 1) and -20 or -35
		pill:SetPoint("TOPLEFT", b, "TOPLEFT", 4, y)
		rail:SetPoint("TOPLEFT", b, "TOPLEFT", 4, y)
		rail:SetSize(3, 13)
		text:SetPoint("TOPLEFT", b, "TOPLEFT", 9, y - 1)
		chips[i] = { rail = rail, pill = pill, text = text }
	end
	b.cdkpChips = chips
	return chips
end

local function SizeChip(b, c)
	local w = (b.GetWidth and b:GetWidth() or 100) - 8
	if w < 20 then w = 20 end
	c.pill:SetSize(w, 13)
	c.text:SetWidth(w - 7)
end

local function ShowChip(c, text, alpha, r, g, b)
	if r then c.rail:SetColorTexture(r, g, b, 1) end
	c.text:SetText(text)
	c.pill:Show(); c.rail:Show(); c.text:Show()
	c.pill:SetAlpha(alpha); c.rail:SetAlpha(alpha); c.text:SetAlpha(alpha)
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
	local hex = Hex()
	local combat = InCombatLockdown and InCombatLockdown()
	for i = 1, NUM_TILES do
		local b = _G["CalendarDayButton" .. i]
		if b then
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
					for k = 1, MAX_CHIPS do
						local c, e = chips[k], list[k]
						SizeChip(b, c)
						if k == MAX_CHIPS and #list > MAX_CHIPS then
							local mr, mg, mb = RGB("textMuted", 0.6, 0.6, 0.6)
							ShowChip(c, LK("CAL_MORE", "+%d more"):format(#list - 1), alpha, mr, mg, mb)
						elseif e then
							local r, g, bl, nameHex
							if e.isGuild then
								r, g, bl, nameHex = 1, 0.82, 0, GOLD_HEX
							else
								r, g, bl = RGB("prmHi", 0.31, 0.72, 0.69)
								nameHex = hex
							end
							ShowChip(c, TeamInfo.FormatClock(e.startMin) .. " " .. nameHex .. e.teamName .. "|r", alpha, r, g, bl)
						else
							c.rail:Hide(); c.pill:Hide(); c.text:Hide()
						end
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
end

------------------------------------------------
-- §6.4: tooltip
------------------------------------------------
function Overlay.OnEnter(self)
	local list = self.cdkpList
	if not list or #list == 0 or not Enabled() then return end
	local TeamInfo = TI()
	if not TeamInfo then return end
	local hex = Hex()
	local tip = GameTooltip
	if tip:GetOwner() ~= self then
		tip:SetOwner(self, "ANCHOR_RIGHT")
		tip:SetText(self.cdkpTitle or "")
		self.cdkpOwnTip = true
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
		local sv_text = TeamInfo.FormatClock(e.startMin)
		local timeText
		if offset ~= 0 then
			timeText = LK("CAL_TT_TIME_LOCAL", "%s server (%s local)"):format(sv_text, TeamInfo.FormatClock(e.startMin + offset))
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
		if mixed then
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
