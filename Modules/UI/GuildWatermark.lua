-- Guild crest watermark (AD-94, CDKP-094): the player's own guild tabard, drawn faintly behind Guild Mode content.
-- Built from the client's banner art and SetLargeGuildTabardTextures. Textures only: no mouse, no layout, no sync.
-- Whether a window shows guild content is read from win.cdkpIsPRM, which its context painter sets.
-- Load order: after Modules/UI/Widgets.lua (MinimapButton.lua stays directly after Widgets, H109).
local _, core = ...
local CommDKP = core.CommDKP

local GW = {}
CommDKP.GuildWatermark = GW

local type, pcall, ipairs = type, pcall, ipairs
local min, max, floor = math.min, math.max, math.floor

-- Blizzard's Guild Finder card banner: 140 x 96, emblem 74 tall and 15 above the centre.
local ART = {
	shield = "guildfinder-card-guildbanner-background",
	border = "guildfinder-card-guildbanner-border",
	aspect = 140 / 96, emblemH = 74 / 96, emblemY = 15 / 96,
}
-- UX §1: opacity by the luminance of the layer's own colour.
local DARK, LIGHT = 0.25, 0.60
local ALPHA = {
	shield = { dark = 0.45, mid = 0.16, light = 0.08 },
	border = { dark = 0.55, mid = 0.12, light = 0.07 },
	emblem = { dark = 0.55, mid = 0.12, light = 0.10 },
}
local MAX_SIZE, MIN_SIZE, WINDOW_SHARE = 280, 128, 0.72
local PREF = "GuildCrestWatermark"                         -- CommDKP_DB.__acct; absent = on

local surfaces = {}                                        -- { host, win, card, allow, onChange, crest, shown }

local function LayerAlpha(layer, color)
	local r, g, b = color:GetRGB()
	local lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
	return ALPHA[layer][(lum < DARK and "dark") or (lum > LIGHT and "light") or "mid"]
end
GW._LayerAlpha = LayerAlpha                                -- headless entry point

-- The crest's height; its width is height * ART.aspect.
local function CrestSize(w, h, card)
	local fit = (w - 8) / ART.aspect
	if card then return floor(min(MAX_SIZE, fit, h - 12)) end
	return floor(min(MAX_SIZE, max(MIN_SIZE, WINDOW_SHARE * min(w, h)), fit, h - 8))
end
GW._CrestSize = CrestSize                                  -- headless entry point

local function HasArt()
	local info = C_Texture and C_Texture.GetAtlasInfo
	return info ~= nil and type(SetLargeGuildTabardTextures) == "function"
		and info(ART.shield) ~= nil and info(ART.border) ~= nil
end

-- The guild's tabard, or nil: unguilded, no design, or not received yet.
local function ReadTabard()
	if not (IsInGuild and IsInGuild()) then return nil end
	local get = C_GuildInfo and C_GuildInfo.GetGuildTabardInfo
	local t = get and get("player")
	if type(t) ~= "table" or (t.emblemFileID or 0) == 0 or (t.emblemStyle or -1) < 0 then return nil end
	if not (t.backgroundColor and t.borderColor and t.emblemColor) then return nil end
	return t
end

function GW:IsEnabled()
	local prefs = CommDKP:GetAccountPrefs(false)
	return not (prefs and prefs[PREF] == false)
end

function GW:SetEnabled(on)
	local prefs = CommDKP:GetAccountPrefs(true)
	if prefs then prefs[PREF] = on and true or false end
	self:RefreshAll()
end

local function BuildCrest(host)
	local function Layer(sub)
		local t = host:CreateTexture(nil, "BACKGROUND", nil, sub)
		t:SetPoint("CENTER", host, "CENTER", 0, 0)
		return t
	end
	local c = { shield = Layer(3), border = Layer(4), emblem = Layer(5) }
	c.shield:SetAtlas(ART.shield)
	c.border:SetAtlas(ART.border)
	return c
end

local function PaintCrest(s, tabard, size)
	s.crest = s.crest or BuildCrest(s.host)
	local c = s.crest
	c.shield:SetSize(size * ART.aspect, size)
	c.border:SetSize(size * ART.aspect, size)
	c.emblem:SetHeight(size * ART.emblemH)                  -- the client helper derives the width from it
	c.emblem:SetPoint("CENTER", s.host, "CENTER", 0, size * ART.emblemY)
	SetLargeGuildTabardTextures("player", c.emblem, c.shield, c.border, tabard)
	c.shield:SetAlpha(LayerAlpha("shield", tabard.backgroundColor))
	c.border:SetAlpha(LayerAlpha("border", tabard.borderColor))
	c.emblem:SetAlpha(LayerAlpha("emblem", tabard.emblemColor))
end

local function RefreshSurface(s)
	local tabard, size
	-- cdkpIsPRM is nil until the window's context is known: that hides the crest too
	if s.win.cdkpIsPRM == false and GW:IsEnabled() and HasArt() and (not s.allow or s.allow() == true) then
		tabard = ReadTabard()
		size = CrestSize(s.host:GetWidth() or 0, s.host:GetHeight() or 0, s.card)
	end
	local shown = tabard ~= nil and size > 0
	if shown then PaintCrest(s, tabard, size) end
	if s.crest then
		s.crest.shield:SetShown(shown)
		s.crest.border:SetShown(shown)
		s.crest.emblem:SetShown(shown)
	end
	if s.shown ~= shown then
		s.shown = shown
		if s.onChange then s.onChange(shown) end
	end
end

-- opts = { win, card?, allow?, onChange? }
--   win: the window whose context decides (cdkpIsPRM)    card: size for a Bids card body instead of a window or list
--   allow(): extra content check, true to show            onChange(shown): the crest appeared or went away
function GW:Attach(host, opts)
	local s = { host = host, win = opts.win, card = opts.card, allow = opts.allow, onChange = opts.onChange, shown = false }
	surfaces[#surfaces + 1] = s
	host:HookScript("OnSizeChanged", function() RefreshSurface(s) end)
	RefreshSurface(s)
end

function GW:IsShown(host)
	for _, s in ipairs(surfaces) do
		if s.host == host then return s.shown end
	end
	return false
end

function GW:RefreshWindow(win)
	for _, s in ipairs(surfaces) do
		if s.win == win then RefreshSurface(s) end
	end
end

function GW:RefreshAll()
	for _, s in ipairs(surfaces) do RefreshSurface(s) end
end

-- One repaint, 1 s after the last guild event (the guild roster cache settles at 0.5 s).
if CreateFrame then
	local gen = 0
	local ev = CreateFrame("Frame")
	for _, name in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_GUILD_UPDATE", "GUILD_ROSTER_UPDATE", "GUILDTABARD_UPDATE" }) do
		pcall(ev.RegisterEvent, ev, name)
	end
	ev:SetScript("OnEvent", function()
		gen = gen + 1
		local mine = gen
		C_Timer.After(1, function() if mine == gen then GW:RefreshAll() end end)
	end)
end
