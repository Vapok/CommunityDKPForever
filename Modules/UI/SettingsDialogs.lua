--[[
	CDKP-042 (AD-47 §4, chunk 47I): modal dialogs and staged-state widgets for the Looting Modes window / DKP Options tab.
	This chunk: SD.Pure (ButtonRow, Truncate) and the §4.1 Save confirmation modal (SD:Confirm).
	Later chunks add SD:Leave, SD.CreatePill, SD.StyleSave and SD.GateBroadcast to this same table.

	- Plain frames only (no templates). Backdrops only through the kit (CreateForeverWindow / CreatePixelBorder).
	- Pure helpers sit on SD.Pure and touch no frame, so the headless suite can load this file with a stub core.
	- Load order: immediately after Modules/SettingsStaging.lua (AD-47 §8.1).
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L or {}

local SD = CommDKP.SettingsDialogs or {}
CommDKP.SettingsDialogs = SD
SD.Pure = SD.Pure or {}
local P = SD.Pure

local type, ipairs, tostring = type, ipairs, tostring
local floor, max, min = math.floor, math.max, math.min

------------------------------------------------
-- §4 pure sizing helpers
------------------------------------------------
-- labels: { {textW=, minW=}, ... }; inner: available row width. Returns widths[], rowW, needW.
-- needW > inner means the caller should widen the dialog to min(maxW, needW + 2*pad).
function P.ButtonRow(labels, inner, gap)
	gap = gap or 6
	local n = #labels
	local widths, floors = {}, {}
	local sum = 0
	for i, l in ipairs(labels) do
		local tw, mw = l.textW or 0, l.minW or 0
		widths[i] = max(mw, tw + 24)
		floors[i] = tw + 12
		sum = sum + widths[i]
	end
	local gaps = gap * max(n - 1, 0)
	if sum + gaps <= inner then
		return widths, sum + gaps, sum + gaps
	end
	-- pass 2: shrink towards textW + 12, spreading the overflow over the shrinkable slack
	local over = sum + gaps - inner
	local slack = 0
	for i = 1, n do slack = slack + (widths[i] - floors[i]) end
	if slack >= over then
		local left = over
		for i = 1, n do
			local share = floor(over * (widths[i] - floors[i]) / slack + 0.5)
			share = min(share, widths[i] - floors[i], left)
			widths[i] = widths[i] - share
			left = left - share
		end
		-- rounding remainder: take it from whichever button can still give
		for i = 1, n do
			if left <= 0 then break end
			local give = min(left, widths[i] - floors[i])
			widths[i] = widths[i] - give
			left = left - give
		end
		sum = 0
		for i = 1, n do sum = sum + widths[i] end
		return widths, sum + gaps, sum + gaps
	end
	-- pass 3: still too wide at the floor widths
	sum = 0
	for i = 1, n do widths[i] = floors[i]; sum = sum + floors[i] end
	return widths, sum + gaps, sum + gaps
end

-- Truncates single-line text to maxW including the fixed suffix. UTF-8 safe (code-point boundaries only);
-- appends "..." before the suffix. measure(s) -> px. Returns text, truncated(bool).
function P.Truncate(s, suffix, maxW, measure)
	s = s == nil and "" or tostring(s)
	suffix = suffix or ""
	if measure(s .. suffix) <= maxW then return s .. suffix, false end
	local cps = {}
	for cp in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do cps[#cps + 1] = cp end
	for keep = #cps - 1, 1, -1 do
		local cand = table.concat(cps, "", 1, keep) .. "..." .. suffix
		if measure(cand) <= maxW then return cand, true end
	end
	return "..." .. suffix, true
end

------------------------------------------------
-- frame helpers
------------------------------------------------
local W = CommDKP.Widgets

local meas
local function Measure(s)
	if not meas then
		meas = UIParent:CreateFontString(nil, "OVERLAY")
		meas:SetFontObject(W.FONT.body)
		meas:Hide()
	end
	meas:SetText(s)
	return (meas.GetUnboundedStringWidth and meas:GetUnboundedStringWidth()) or meas:GetStringWidth() or 0
end

local function Col(token, alpha)
	local r, g, b, a = W.Colour(token)
	return r, g, b, alpha or a or 1
end

local function Opener()
	local o = core.ModesWindow
	if o and o.IsShown and o:IsShown() then return o end
	return CommDKP.UIConfig or UIParent
end

local ROW_H, MAX_ROWS = 18, 5
local confirm   -- built once, re-filled on each open

local function Dismiss(s, which)
	local cb = s[which]
	s.onApply, s.onCancel = nil, nil
	s.f:Hide()
	if cb then cb() end
end

local function Build()
	local f = CommDKP:CreateForeverWindow("CommDKP_StageConfirm", 440, 200, L.STAGE_CONFIRM_TITLE_LOOT or "",
		{ style = "plaque", escape = false, floater = false, movable = false })
	f:SetFrameStrata("FULLSCREEN_DIALOG")
	f:SetToplevel(true)
	local s = { f = f }

	local blocker = CreateFrame("Frame", nil, UIParent)
	blocker:SetAllPoints(UIParent)
	blocker:SetFrameStrata("FULLSCREEN_DIALOG")
	blocker:EnableMouse(true)
	local bt = blocker:CreateTexture(nil, "BACKGROUND")
	bt:SetAllPoints()
	bt:SetColorTexture(0, 0, 0, 0.25)
	blocker:Hide()
	s.blocker = blocker

	s.scope1 = W.CreateText(f, "body", "", "LEFT")
	s.scope1:SetWordWrap(true)
	s.scopeName = W.CreateText(f, "body", "", "LEFT")
	s.scopeName:SetWordWrap(false)
	s.caption = W.CreateText(f, "body", "", "LEFT", "textMuted")
	s.caption:SetWordWrap(true)

	s.tip = CreateFrame("Frame", nil, f)
	s.tip:EnableMouse(true)
	s.tip:SetScript("OnEnter", function(self)
		if self.full and GameTooltip then
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText(self.full)
			GameTooltip:Show()
		end
	end)
	s.tip:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)

	s.box = CreateFrame("Frame", nil, f)
	s.boxFill = s.box:CreateTexture(nil, "BACKGROUND")
	s.boxFill:SetAllPoints()
	s.boxFill:SetColorTexture(Col("bg1"))
	s.boxEdges = CommDKP:CreatePixelBorder(s.box, { Col("line") })

	s.rows = {}
	for i = 1, MAX_ROWS do
		local r = CreateFrame("Frame", nil, s.box)
		r:SetHeight(ROW_H)
		r.stripe = r:CreateTexture(nil, "BACKGROUND")
		r.stripe:SetAllPoints()
		r.stripe:SetColorTexture(Col("bg2", 0.6))
		r.stripe:SetShown(i % 2 == 1)
		r.label = W.CreateText(r, "body", "", "LEFT", "textMuted")
		r.old = W.CreateText(r, "body", "", "LEFT", "textMuted")
		r.arrow = W.CreateText(r, "body", "\226\134\146", "LEFT", "gold")
		r.new = W.CreateText(r, "body", "", "LEFT", "text")
		for _, fs in ipairs({ r.label, r.old, r.arrow, r.new }) do fs:SetWordWrap(false) end
		r.label:SetWidth(120)
		r.old:SetWidth(96)
		r.label:SetPoint("LEFT", r, "LEFT", 20, 0)
		r.old:SetPoint("LEFT", r, "LEFT", 150, 0)
		r.arrow:SetPoint("LEFT", r, "LEFT", 250, 0)
		r.new:SetPoint("LEFT", r, "LEFT", 266, 0)
		s.rows[i] = r
	end
	s.more = W.CreateText(s.box, "body", "", "LEFT", "textMuted")
	s.more:SetWordWrap(false)

	s.apply = W.CreateButton(f, L.STAGE_APPLY or "Save & Apply", function() Dismiss(s, "onApply") end, { tone = "primary" })
	s.cancel = W.CreateButton(f, L.CANCEL or "Cancel", function() Dismiss(s, "onCancel") end)
	s.ring = CreateFrame("Frame", nil, f)
	s.ring:SetPoint("TOPLEFT", s.apply, "TOPLEFT", -2, 2)
	s.ring:SetPoint("BOTTOMRIGHT", s.apply, "BOTTOMRIGHT", 2, -2)
	s.ringEdges = CommDKP:CreatePixelBorder(s.ring, { Col("trim", 0.55) })

	if f.CloseButton then f.CloseButton:SetScript("OnClick", function() Dismiss(s, "onCancel") end) end

	-- No SetPropagateKeyboardInput: the modal swallows every key while shown.
	f:SetScript("OnKeyDown", function(_, key)
		if key == "ESCAPE" then Dismiss(s, "onCancel")
		elseif key == "ENTER" or key == "NUMPADENTER" then Dismiss(s, "onApply") end
	end)
	f:HookScript("OnShow", function(self)
		self:EnableKeyboard(true)
		blocker:Show()
	end)
	f:HookScript("OnHide", function(self)
		self:EnableKeyboard(false)
		blocker:Hide()
	end)
	return s
end

-- Lays the modal out for column width colW / window width; returns the total height (§4.1 Height).
local function Layout(s, sum, colW, width)
	local f = s.f
	s.scope1:SetWidth(colW)
	s.scopeName:SetWidth(colW)
	s.caption:SetWidth(colW)
	s.scope1:ClearAllPoints()
	s.scope1:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -(23 + 18))
	local h1 = s.scope1:GetStringHeight()
	s.scopeName:ClearAllPoints()
	s.scopeName:SetPoint("TOPLEFT", s.scope1, "BOTTOMLEFT", 0, 0)
	local h2 = s.scopeName:GetStringHeight()
	s.caption:ClearAllPoints()
	s.caption:SetPoint("TOPLEFT", s.scopeName, "BOTTOMLEFT", 0, -6)
	local hc = s.caption:GetStringHeight()

	s.tip:ClearAllPoints()
	s.tip:SetPoint("TOPLEFT", s.scope1, "TOPLEFT", 0, 0)
	s.tip:SetPoint("BOTTOMRIGHT", s.scopeName, "BOTTOMRIGHT", 0, 0)

	local nrows = #sum.rows
	local boxH = nrows * ROW_H + 8 + (sum.more > 0 and 20 or 0)
	s.box:ClearAllPoints()
	s.box:SetPoint("TOPLEFT", s.caption, "BOTTOMLEFT", -4, -8)
	s.box:SetSize(width - 24, boxH)
	local extra = (width - 24) - 416
	for i, r in ipairs(s.rows) do
		r:ClearAllPoints()
		if i <= nrows then
			r:SetPoint("TOPLEFT", s.box, "TOPLEFT", 0, -(4 + (i - 1) * ROW_H))
			r:SetPoint("TOPRIGHT", s.box, "TOPRIGHT", 0, -(4 + (i - 1) * ROW_H))
			r.new:SetWidth(150 + extra)
			r:Show()
		else
			r:Hide()
		end
	end
	s.more:ClearAllPoints()
	if sum.more > 0 then
		s.more:SetPoint("TOPLEFT", s.box, "TOPLEFT", 20, -(4 + nrows * ROW_H + 2))
		s.more:SetText(sum.more == 1 and (L.STAGE_MORE_ONE or "") or (L.STAGE_MORE or "%d"):format(sum.more))
		s.more:Show()
	else
		s.more:Hide()
	end

	return 23 + 18 + (h1 + h2) + 6 + hc + 8 + boxH + 14 + 22 + 14
end

-- surface: "looting" | "dkp". onApply / onCancel run after the modal is hidden. Edits stay pending on Cancel.
function SD:Confirm(surface, onApply, onCancel)
	local S = CommDKP.SettingsStaging
	if not (S and W and CreateFrame) then return end
	confirm = confirm or Build()
	local s, f = confirm, confirm.f
	local isLoot = surface ~= "dkp"

	local sum = S:Summary(surface)
	local scope = S:Scope()
	s.onApply, s.onCancel = onApply, onCancel

	local title = isLoot and L.STAGE_CONFIRM_TITLE_LOOT or L.STAGE_CONFIRM_TITLE_DKP
	if f.SetTitle then f:SetTitle(title) end
	if f.TitleLabel then f.TitleLabel:SetText(title) end
	s.scope1:SetText(isLoot and L.STAGE_CONFIRM_SCOPE_LOOT or L.STAGE_CONFIRM_SCOPE_DKP)

	local count = sum.count
	local changes = count == 1 and L.STAGE_CHANGES_ONE or (L.STAGE_CHANGES_N or "%d changes:"):format(count)
	local capFmt = scope.kind == "team" and L.STAGE_CONFIRM_CAPTION_TEAM or L.STAGE_CONFIRM_CAPTION_GUILD
	s.caption:SetText((capFmt or "%s"):format(changes))

	for i, r in ipairs(s.rows) do
		local row = sum.rows[i]
		if row then
			r.label:SetText(row.label or "")
			r.old:SetText(row.oldStr or "")
			r.new:SetText(row.newStr or "")
		end
	end

	-- Buttons first: an overflow widens the dialog (up to 520).
	local applyTxt, cancelTxt = L.STAGE_APPLY or "Save & Apply", L.CANCEL or "Cancel"
	s.apply:SetText(applyTxt)
	s.cancel:SetText(cancelTxt)
	local labels = {
		{ textW = Measure(applyTxt), minW = 132 },
		{ textW = Measure(cancelTxt), minW = 90 },
	}
	local widths, _, needW = P.ButtonRow(labels, 416, 6)
	local width = 440
	if needW > 416 then
		width = min(520, needW + 24)
		widths = P.ButtonRow(labels, width - 24, 6)
	end
	local colW = width - 32

	-- Scope name: gold, single line, full-name tooltip only when truncated.
	local shown, truncated = P.Truncate(scope.name, "?", colW, Measure)
	s.scopeName:SetText("|cffFFD100" .. shown .. "|r")
	s.tip.full = truncated and tostring(scope.name) or nil

	f:SetWidth(width)
	f:SetHeight(Layout(s, sum, colW, width))

	s.apply:SetSize(widths[1], 22)
	s.cancel:SetSize(widths[2], 22)
	s.cancel:ClearAllPoints()
	s.cancel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 14)
	s.apply:ClearAllPoints()
	s.apply:SetPoint("RIGHT", s.cancel, "LEFT", -6, 0)

	f:ClearAllPoints()
	f:SetPoint("CENTER", Opener(), "CENTER", 0, 0)
	f:SetFrameStrata("FULLSCREEN_DIALOG")
	s.blocker:SetFrameLevel(max(0, f:GetFrameLevel() - 1))
	f:Show()
	f:Raise()
end
