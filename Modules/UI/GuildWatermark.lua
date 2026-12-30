-- Guild crest watermark (AD-94, CDKP-094): the player's own guild tabard, drawn faintly behind Guild Mode content.
-- Built from our heater shield textures and the emblem from SetLargeGuildTabardTextures.
-- Textures only: no mouse, no layout, no sync.
-- Whether a window shows guild content is read from win.cdkpIsPRM, which its context painter sets.
-- Load order: after Modules/UI/Widgets.lua (MinimapButton.lua stays directly after Widgets, H109).
local _, core = ...
local CommDKP = core.CommDKP

local GW = {}
CommDKP.GuildWatermark = GW

local type, pcall, ipairs = type, pcall, ipairs
local min, max, floor = math.min, math.max, math.floor

-- AD-94 §12: our heater shield (white, shape in alpha, square canvas). Sizes are shares of the crest's side.
local MEDIA = "Interface\\AddOns\\CommunityDKPForever\\Media\\Textures\\"
local ART = {
	shield = MEDIA .. "cdkp-guild-shield-fill",
	border = MEDIA .. "cdkp-guild-shield-border",
	emblemW = 0.525, emblemH = 0.60, emblemY = 0.02,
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

-- The side of the square crest canvas.
local function CrestSize(w, h, card)
	if card then return floor(min(MAX_SIZE, w - 8, h - 12)) end
	return floor(min(MAX_SIZE, max(MIN_SIZE, WINDOW_SHARE * min(w, h)), w - 8, h - 8))
end
GW._CrestSize = CrestSize                                  -- headless entry point

local function HasArt()
	return type(SetLargeGuildTabardTextures) == "function"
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
	c.shield:SetTexture(ART.shield)
	c.border:SetTexture(ART.border)
	return c
end

-- False when the client helper raised: the surface then stays hidden.
local function PaintCrest(s, tabard, size)
	s.crest = s.crest or BuildCrest(s.host)
	local c = s.crest
	c.shield:SetSize(size, size)
	c.border:SetSize(size, size)
	c.emblem:SetHeight(size * ART.emblemH)                  -- set before the helper, which reads it
	c.emblem:SetPoint("CENTER", s.host, "CENTER", 0, size * ART.emblemY)
	-- nil, nil: the helper must never touch our shield and border
	if not pcall(SetLargeGuildTabardTextures, "player", c.emblem, nil, nil, tabard) then return false end
	c.emblem:SetSize(size * ART.emblemW, size * ART.emblemH)
	c.shield:SetVertexColor(tabard.backgroundColor:GetRGB())
	c.border:SetVertexColor(tabard.borderColor:GetRGB())
	c.emblem:SetVertexColor(tabard.emblemColor:GetRGB())
	c.shield:SetAlpha(LayerAlpha("shield", tabard.backgroundColor))   -- alpha after the vertex colour
	c.border:SetAlpha(LayerAlpha("border", tabard.borderColor))
	c.emblem:SetAlpha(LayerAlpha("emblem", tabard.emblemColor))
	return true
end

local function RefreshSurface(s)
	local tabard, size
	-- cdkpIsPRM is nil until the window's context is known: that hides the crest too
	if s.win.cdkpIsPRM == false and GW:IsEnabled() and HasArt() and (not s.allow or s.allow() == true) then
		tabard = ReadTabard()
		size = CrestSize(s.host:GetWidth() or 0, s.host:GetHeight() or 0, s.card)
	end
	local shown = tabard ~= nil and size > 0
	if shown then shown = PaintCrest(s, tabard, size) end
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
