-- PlusOneUI.lua: MS > OS +1 officer UI (AD-84 §8.8, §8.9, §9.5, §9.8; CDKP-081 chunk 84L).
-- Post +1s (with the lockdown queue), the 12 h new-raid prompt, the Reset +1s dialog and the Adjust +1s dialog.
-- Plain kit frames only (CreateForeverWindow, W.*, CreatePixelBorder, GameFont*), zero .tga (UI-001..005).
-- Every write goes through CommDKP.PlusOne.WriteEvent (GateCommit, hidden p1e rows). Officers only.
-- Entry points tolerate both `P1UI.Fn(x)` and `P1UI:Fn(x)` call styles.
local _, core = ...
local CommDKP = core.CommDKP
local P1 = CommDKP.PlusOne
local P1UI = CommDKP.PlusOneUI or {}
CommDKP.PlusOneUI = P1UI

local type, tostring, tonumber, pairs, ipairs = type, tostring, tonumber, pairs, ipairs
local tremove = table.remove
local floor, max = math.floor, math.max

P1.postQueue = P1.postQueue or {}     -- [teamKey] = { escaped chat lines } (latest post replaces older)
local shownPrompt = {}                -- session set: "<teamKey>|<lastT>"

local function T(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

local function W() return CommDKP.Widgets end

local function arg1(a, b)
	if a == P1UI then return b end
	return a
end

local function plain(v)
	return type(v) == "string" and v ~= "" and not (issecretvalue and issecretvalue(v))
end

local function isOfficer() return CommDKP:CanManage("loot.award") and true or false end
local function isTeamKey(key) return type(key) == "string" and key:sub(1, 2) == "t:" end
local function colour(token) return W().Colour(token) end
local function accent(key) return colour(isTeamKey(key) and "prmHi" or "gold") end

local function clean(s)
	local w = W()
	return (w and w.StripEscapes and w.StripEscapes(s)) or (plain(s) and s) or ""
end

local function trackOS()
	return CommDKP.RollRules.TrackOS(core.DB and core.DB.modes)
end

local function strip(key)
	local name = clean(P1.TeamName(key))
	if isTeamKey(key) then return T("PLUS1_TEAMSTRIP_TEAM", "Team: %s"):format(name) end
	return T("PLUS1_TEAMSTRIP_GUILD", "+1 counts: %s"):format(name)
end

local function ago(sec)
	sec = max(0, floor(tonumber(sec) or 0))
	if sec < 60 then return "<1 min" end
	if sec < 3600 then return floor(sec / 60) .. " min" end
	if sec < 86400 then return floor(sec / 3600) .. " h" end
	return floor(sec / 86400) .. " days"
end

local function text(parent, role, str, r, g, b)
	local fs = W().CreateText(parent, role, str, "LEFT")
	if r then fs:SetTextColor(r, g, b, 1) end
	return fs
end

local function setEnabled(btn, on)
	if on then btn:Enable() else btn:Disable() end
end

-- Hide a dialog when the active team changed under it; nothing is written (AD-42 §7.4 pattern).
local function teamChanged(f)
	if f.teamKey and P1.TeamKey() ~= f.teamKey then
		f:Hide()
		CommDKP:Print(T("PLUS1_TEAM_CHANGED", "Active team changed. Nothing was changed."))
		return true
	end
	return false
end

local function watch(f, onTick)
	f.cdkpAcc = 0
	f:HookScript("OnUpdate", function(self, elapsed)
		self.cdkpAcc = (self.cdkpAcc or 0) + elapsed
		if self.cdkpAcc < 0.5 then return end
		self.cdkpAcc = 0
		if not self:IsShown() then return end
		if teamChanged(self) then return end
		if onTick then onTick(self) end
	end)
end

------------------------------------------------
-- Post +1s (§8.8)
------------------------------------------------
local function sendQueued(key)
	local q = P1.postQueue[key]
	if not q then return true end
	while #q > 0 do
		if CommDKP:IsMessagingRestricted() then return false end
		CommDKP:SendChat(tremove(q, 1), "RAID")      -- lines are already `|`-escaped by PostLines
	end
	P1.postQueue[key] = nil
	return true
end

function P1UI.FlushPost()
	for key in pairs(P1.postQueue) do sendQueued(key) end
end

function P1UI.PostStandings(a)
	if a ~= nil and a ~= P1UI then return end
	if not isOfficer() then CommDKP:Print(T("PLUS1_OFFICERS_ONLY", "Officers only.")); return end
	local key = P1.TeamKey()
	local lines = P1.PostLines(key, trackOS(), P1.State(key), T("PLUS1_POST_HEAD", "+1s for %s (%d/%d): "))
	if #lines == 0 then
		CommDKP:Print(T("PLUS1_POST_NONE", "No +1s to post for %s."):format(clean(P1.TeamName(key))))
		return
	end
	P1.postQueue[key] = lines                      -- the latest post replaces an older queued one
	if not sendQueued(key) then
		CommDKP:Print(T("PLUS1_POST_DEFERRED", "+1s will be posted after the encounter."))
	end
end

local flusher = CreateFrame("Frame")
flusher:RegisterEvent("ENCOUNTER_END")
flusher:RegisterEvent("PLAYER_REGEN_ENABLED")
flusher:SetScript("OnEvent", function()
	if next(P1.postQueue) == nil then return end
	if C_Timer and C_Timer.After then C_Timer.After(0, P1UI.FlushPost) else P1UI.FlushPost() end   -- one frame later, re-checked
end)

------------------------------------------------
-- Reset +1s dialog (§9.8)
------------------------------------------------
local resetDlg

local function totals(state)
	local players, plus = #state.holders, 0
	for _, k in ipairs(state.holders) do plus = plus + (state.ms[k] or 0) + (state.os[k] or 0) end
	return players, plus
end

-- The roster +1 columns, chip and Adjust pane only repaint on a roster paint; repaint them after our own write (DEF-83.1 F2).
-- Loot History is refreshed by WriteEvent itself (LootHistory_Update, a no-op unless that tab is selected).
local function afterWrite()
	if CommDKP.DKPTable_Update then CommDKP:DKPTable_Update() end
	if CommDKP.PlusOnePane_Update then CommDKP:PlusOnePane_Update(true) end
end

local function failText(status)
	return T("PLUS1_FAIL", "+1s not changed: %s."):format(status == "denied" and "officers only" or tostring(status))
end

local function doReset(key)
	local players, plus = totals(P1.State(key))
	local ok, status = P1.WriteEvent(key, "R", { p1n = players, p1k = plus })
	if ok and status == "done" then
		CommDKP:Print(T("PLUS1_RESET_DONE", "Reset +1s for %s."):format(clean(P1.TeamName(key))))
		afterWrite()
	elseif not ok and status ~= "team-changed" then     -- "asking": the PRM popup is the answer; team-changed is printed by WriteEvent
		CommDKP:PrintAlways(failText(status))
	end
end

local function buildReset()
	local w = W()
	local f = CommDKP:CreateForeverWindow("CommDKP_PlusOneReset", 400, 258, T("PLUS1_RESET", "Reset +1s"), { style = "plaque" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)    -- an unanchored frame reports IsShown() but is never drawn
	local wr, wg, wb = colour("F0A23B")
	f.warn = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	f.warn:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -40)
	f.warn:SetText("!")
	f.warn:SetTextColor(wr, wg, wb, 1)
	f.title = text(f, "body", "", 1, 1, 1)
	f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 40, -40)
	f.team = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	f.team:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -2)
	f.team:SetWidth(344); f.team:SetJustifyH("LEFT"); f.team:SetWordWrap(false)
	local prev = f.team
	f.body = {}
	for i = 1, 3 do
		local fs = w.CreateText(f, "body", "", "LEFT", "textMuted")
		fs:SetWidth(368); fs:SetWordWrap(true)
		fs:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", i == 1 and -24 or 0, i == 1 and -12 or -4)
		f.body[i] = fs
		prev = fs
	end
	f.strip = w.CreateTeamStrip(f, 368, "")
	f.strip:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 52)
	f.confirm = w.CreateButton(f, T("PLUS1_RESET", "Reset +1s"), function()
		local key = f.teamKey
		if teamChanged(f) then return end
		f:Hide()
		doReset(key)
	end, { tone = "danger", width = 130 })
	f.confirm:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 16)
	f.cancel = w.CreateButton(f, T("CANCEL", "Cancel"), function() f:Hide() end, { tone = "primary", width = 110 })
	f.cancel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -16, 16)
	watch(f)
	return f
end

function P1UI.OpenReset(a)
	if a ~= nil and a ~= P1UI then return end
	if not isOfficer() then CommDKP:Print(T("PLUS1_OFFICERS_ONLY", "Officers only.")); return end
	local key = P1.TeamKey()
	local state = P1.State(key)
	local players, plus = totals(state)
	local name = clean(P1.TeamName(key))
	if players == 0 then
		CommDKP:Print(T("PLUS1_RESET_NONE", "No +1s to reset for %s."):format(name))
		return
	end
	resetDlg = resetDlg or buildReset()
	local f = resetDlg
	f.teamKey = key
	f.cdkpIsPRM = isTeamKey(key)
	local r, g, b = accent(key)
	f.title:SetText(T("PLUS1_RESET_TITLE", "Reset all +1s for"))
	f.team:SetText(name)
	f.team:SetTextColor(r, g, b, 1)
	f.body[1]:SetText(T("PLUS1_RESET_BODY1", "Clears every MS and OS +1 for this team only."))
	f.body[2]:SetText(T("PLUS1_RESET_BODY2", "%d players, %d +1s. Other teams are kept."):format(players, plus))
	f.body[3]:SetText(T("PLUS1_RESET_BODY3", "Loot History is kept. Synced to the team."))
	f.strip.Text:SetText(strip(key))
	f.strip.Text:SetTextColor(r, g, b, 1)
	f:Show()
end

------------------------------------------------
-- Adjust +1s dialog (§9.5, O-81.3: immediate, logged, Close only)
------------------------------------------------
local adjDlg
local ROW_H, ROW_GAP = 30, 4

local function classColour(name)
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true)
	local row = rows and CommDKP:Index_FindRow(rows, "player", name)
	local c = row and CommDKP:GetCColors(row.class)
	if c and c.r then return c.r, c.g, c.b end
	return colour("text")
end

local function lastEvent(key, name)
	local rows = P1.Bucket(key)
	if type(rows) ~= "table" then return nil end
	local lower = name:lower()
	for i = 1, #rows do
		local r = rows[i]
		if type(r) == "table" and (r.p1e == "A" or r.p1e == "Z") and plain(r.p1p) and r.p1p:lower() == lower
			and r.deletes == nil and r.deletedby == nil then
			return r
		end
	end
end

local function lastText(key, name)
	local r = lastEvent(key, name)
	if not r then return nil end
	local what = r.p1e == "Z" and (tostring(r.p1s) .. " set 0") or (tostring(r.p1s) .. " " .. (r.p1d == 1 and "+1" or "-1"))
	local when = ago((GetServerTime and GetServerTime() or time()) - (tonumber(r.p1t) or tonumber(r.date) or 0))
	return ("Last: %s %s, %s ago"):format(clean(r.player), what, when)
end

local function refreshAdjust(f)
	local key, name = f.teamKey, f.player
	local ready = type(P1.Bucket(key)) == "table"
	local n = f.nRows
	for i = 1, 2 do
		local row = f.rows[i]
		row:SetShown(i <= n)
		if i <= n then
			local c = ready and P1.Count(key, name, row.spec) or 0
			row.count = c
			W().PaintPlusOne(row.badge, ready and c or nil)
			setEnabled(row.minus, ready and c > 0)
			setEnabled(row.plus, ready)
			setEnabled(row.zero, ready and c > 0)
		end
	end
	local last = f.sessionLast or lastText(key, name)
	f.last:SetText(last or "")
	f.last:SetShown(last ~= nil)
	f:SetHeight(34 + 28 + 30 + 34 * n + 30 + 40 + (last and 16 or 0))
	f.cdkpVer = ready and P1.Version(key) or nil
end

local function adjustClick(f, row, e, d)
	if teamChanged(f) then return end
	local old = row.count or 0
	local ok, status = P1.WriteEvent(f.teamKey, e, { p1p = f.player, p1s = row.spec, p1d = d })
	if ok and status == "done" then
		local new = e == "Z" and 0 or max(0, old + d)
		local what = e == "Z" and "set" or (d == 1 and "added" or "took")
		f.sessionLast = ("Last: %s %s %s +%d -> +%d now"):format(clean(CommDKP:GetPlayerName()), what, row.spec, old, new)
		afterWrite()
	elseif not ok and status ~= "team-changed" then
		CommDKP:PrintAlways(failText(status))
	end
	refreshAdjust(f)
end

local function buildAdjust()
	local w = W()
	local f = CommDKP:CreateForeverWindow("CommDKP_PlusOneAdjust", 340, 200, T("PLUS1_ADJUST", "Adjust +1s..."):gsub("%.%.%.$", ""), { style = "plaque" })
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
	f.strip = w.CreateTeamStrip(f, 316, "")
	f.strip:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -34)
	f.playerLabel = text(f, "body", "Player")
	f.playerLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -62)
	f.playerLabel:SetTextColor(colour("textMuted"))
	f.playerName = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	f.playerName:SetPoint("TOPLEFT", f, "TOPLEFT", 62, -62)
	f.playerName:SetJustifyH("LEFT")
	f.rows = {}
	for i = 1, 2 do
		local row = CreateFrame("Frame", nil, f)
		row:SetSize(316, ROW_H)
		row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -(88 + (i - 1) * (ROW_H + ROW_GAP)))
		row.fill = row:CreateTexture(nil, "BACKGROUND")
		row.fill:SetAllPoints()
		row.fill:SetColorTexture(colour("bg1"))
		row.edges = CommDKP:CreatePixelBorder(row, { colour("line") })
		row.label = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		row.label:SetPoint("LEFT", row, "LEFT", 8, 0)
		row.badge = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		row.badge:SetPoint("LEFT", row, "LEFT", 86, 0)
		row.minus = w.CreateButton(row, "-1", function() adjustClick(f, row, "A", -1) end, { width = 52 })
		row.minus:SetPoint("LEFT", row, "LEFT", 126, 0)
		row.plus = w.CreateButton(row, "+1", function() adjustClick(f, row, "A", 1) end, { width = 52 })
		row.plus:SetPoint("LEFT", row, "LEFT", 184, 0)
		row.zero = w.CreateButton(row, T("PLUS1_SET0", "Set to 0"), function() adjustClick(f, row, "Z") end, { width = 74 })
		row.zero:SetPoint("LEFT", row, "LEFT", 242, 0)
		f.rows[i] = row
	end
	f.note = w.CreateText(f, "body", T("PLUS1_ADJUST_NOTE", "Logged and synced to the team."), "LEFT", "textMuted")
	f.note:SetWidth(316); f.note:SetWordWrap(true)
	f.last = w.CreateText(f, "body", "", "LEFT")
	f.last:SetTextColor(colour("6CCB5F"))
	f.last:SetWidth(316); f.last:SetWordWrap(false)
	f.close = w.CreateButton(f, T("CLOSE", "Close"), function() f:Hide() end, { width = 90 })
	f.close:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
	watch(f, function(self)
		if self.cdkpVer ~= P1.Version(self.teamKey) then refreshAdjust(self) end   -- GuildSync / PRM rows landed
	end)
	return f
end

function P1UI.OpenAdjust(a, b)
	local name = arg1(a, b)
	if not plain(name) then return end
	if not isOfficer() then CommDKP:Print(T("PLUS1_OFFICERS_ONLY", "Officers only.")); return end
	adjDlg = adjDlg or buildAdjust()
	local f = adjDlg
	local key = P1.TeamKey()
	f.teamKey = key
	f.cdkpIsPRM = isTeamKey(key)
	f.player = P1.BidderName(name)
	f.sessionLast = nil
	local tos = trackOS()
	f.nRows = tos and 2 or 1
	local r, g, bl = accent(key)
	f.strip.Text:SetText(strip(key))
	f.strip.Text:SetTextColor(r, g, bl, 1)
	f.playerName:SetText(clean(f.player))
	f.playerName:SetTextColor(classColour(f.player))
	f.rows[1].spec = "MS"
	f.rows[1].label:SetText(tos and "MS +1" or "+1")
	f.rows[1].label:SetTextColor(r, g, bl, 1)
	f.rows[2].spec = "OS"
	f.rows[2].label:SetText("OS +1")
	f.rows[2].label:SetTextColor(colour("C9D2DF"))
	f.note:ClearAllPoints()
	f.note:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -(88 + 34 * f.nRows + 2))
	f.last:ClearAllPoints()
	f.last:SetPoint("TOPLEFT", f.note, "BOTTOMLEFT", 0, -4)
	refreshAdjust(f)
	f:Show()
end

------------------------------------------------
-- New-raid prompt toast (§8.9, §9.8): non-modal, no focus, no ESC, no timeout
------------------------------------------------
local toast

local function buildToast()
	local w = W()
	local f = CreateFrame("Frame", "CommDKP_PlusOnePrompt", UIParent)
	f:SetSize(400, 96)
	f:SetFrameStrata("FULLSCREEN_DIALOG")             -- above UIConfig (DIALOG)
	f:SetPoint("TOP", UIParent, "TOP", 0, -140)
	f:EnableMouse(false)
	f.fill = f:CreateTexture(nil, "BACKGROUND")
	f.fill:SetAllPoints()
	f.fill:SetColorTexture(colour("bg1"))
	f.edges = CommDKP:CreatePixelBorder(f, { colour("trim") })
	f.rail = f:CreateTexture(nil, "ARTWORK")
	f.rail:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
	f.rail:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 0, 0)
	f.rail:SetWidth(3)
	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
	f.title:SetWidth(376); f.title:SetJustifyH("LEFT"); f.title:SetWordWrap(false)
	f.body = w.CreateText(f, "body", "", "LEFT")
	f.body:SetPoint("TOPLEFT", f.title, "BOTTOMLEFT", 0, -4)
	f.body:SetWidth(376); f.body:SetWordWrap(false)
	f.note = w.CreateText(f, "body", T("PLUS1_PROMPT_NOTE", "Officers only. Never resets on its own."), "LEFT", "textMuted")
	f.note:SetPoint("TOPLEFT", f.body, "BOTTOMLEFT", 0, -2)
	f.note:SetWidth(376); f.note:SetWordWrap(false)
	f.reset = w.CreateButton(f, T("PLUS1_PROMPT_RESET", "Reset Now"), function()
		local key = f.teamKey
		f:Hide()
		if P1.TeamKey() ~= key then
			CommDKP:Print(T("PLUS1_TEAM_CHANGED", "Active team changed. Nothing was changed."))
			return
		end
		doReset(key)                                  -- the prompt names the team and is the confirmation (O-81.6)
	end, { tone = "danger", width = 110 })
	f.reset:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 8)
	f.keep = w.CreateButton(f, T("PLUS1_PROMPT_KEEP", "Keep Current"), function()
		local db = core.GMDB or core.DB
		if db and type(db.defaults) == "table" and f.teamKey and f.lastT then
			db.defaults.Plus1Snooze = type(db.defaults.Plus1Snooze) == "table" and db.defaults.Plus1Snooze or {}
			db.defaults.Plus1Snooze[f.teamKey] = f.lastT
		end
		f:Hide()
	end, { width = 110 })
	f.keep:SetPoint("LEFT", f.reset, "RIGHT", 8, 0)
	f:Hide()
	return f
end

function P1UI.MaybePrompt(a, b)
	local key = arg1(a, b)
	if type(key) ~= "string" or not isOfficer() then return end
	local state = P1.State(key)
	local db = core.GMDB or core.DB
	local snooze = db and db.defaults and db.defaults.Plus1Snooze
	local now = GetServerTime and GetServerTime() or time()
	if not P1.ShouldPrompt(key, now, snooze, shownPrompt, state) then return end
	shownPrompt[key .. "|" .. tostring(state.lastT)] = true
	toast = toast or buildToast()
	local f = toast
	f.teamKey, f.lastT = key, state.lastT
	local r, g, bl = accent(key)
	f.rail:SetColorTexture(r, g, bl, 1)
	f.title:SetText(T("PLUS1_PROMPT_TITLE", "New raid?") .. "  " .. clean(P1.TeamName(key)))
	f.title:SetTextColor(r, g, bl, 1)
	f.body:SetText(T("PLUS1_PROMPT_BODY", "Last +1 was %s ago. %d players hold +1s."):format(ago(now - state.lastT), #state.holders))
	f:Raise()
	f:Show()
end
