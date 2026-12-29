--[[
	CDKP-072 (AD-76 §5.3, §5.4; UX §3, §4.2, §4.3; deltas D-1, D-3, D-4, D-9): the Message of the Day card and the
	Raiding Schedule card of the Team pane. One card serves both modes: read-only (Team Overview) and editable (Manage
	Team). The editors have a FIXED height (124 / 187), so typing, validation, Save and Clear never re-stack the pane.
	The pane (TeamTab.lua, chunk 76G) builds each card once (`Build*Card(pane)`) and fills it on every refresh
	(`Fill*(card, teamId, team, editable)`). Writes go only through `PRM.TeamInfo:Save` (never to `team.mat`).
	AD-86 §3.4 adds the shared Loot Council card (Teams and Guild panes; callers pass the data, D-77.11).
	Insecure frames only (combat-safe). Loads right before TeamTab.lua; TeamTab is resolved at call time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L or {}
local W = CommDKP.Widgets
local TeamInfo = PRM.TeamInfo

local Cards = {}
PRM.TeamInfoCards = Cards

local CARD_W = 548
local MOTD_H, SCHED_H = 124, 187
local MOTD_EMPTY_H, SCHED_EMPTY_H = 62, 62
local LINE_H = 14
local BTN_W, CLEAR_ARMED_W = 78, 112
local RESOLVED_SECONDS, REVOKE_SECONDS = 2, 3
local WARN_AT, MSG_W = 230, 270
local SLOT_ROWS = 3
local ALERT_ICON = "Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew"
local OK_ICON = "Interface\\RaidFrame\\ReadyCheck-Ready"
local BAD_ICON = "Interface\\RaidFrame\\ReadyCheck-NotReady"
local AMBER, RED, GREEN = "F0A23B", "E8574A", "6CCB5F"
local RED_EDGE = { 0.91, 0.34, 0.29, 1 }

local DAY_FALLBACK = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }

local function Lk(key, fallback) return L[key] or fallback end

-- D-9: CALENDAR_WEEKDAY_NAMES when it is a table of 7 strings, else the L keys (the WEEKDAY_* globals are not relied on).
local function DayName(i)
	local t = CALENDAR_WEEKDAY_NAMES
	if type(t) == "table" then
		local ok = #t >= 7
		for d = 1, 7 do if type(t[d]) ~= "string" then ok = false end end
		if ok then return W.SafeText(t[i]) end
	end
	return Lk("CTEAM_DAY_" .. i, DAY_FALLBACK[i])
end

TeamInfo.DayName = DayName   -- shared with CalendarOverlay (D-9)

local function Sanitize(s, chars, bytes) return TeamInfo.Sanitize(s, chars, bytes) end

-- true when s needs the live clean-up (an escape, a control byte, or past the char / byte cap).
-- The edit boxes use a generous SetMaxLetters so an over-length paste reaches here and Sanitize does the cut.
local function NeedsClean(s, maxBytes, maxChars)
	return s:find("|", 1, true) ~= nil or s:find("%c") ~= nil or #s > maxBytes
		or (maxChars ~= nil and TeamInfo.Utf8Len(s) > maxChars)
end

local function StampKey(stamp)
	if type(stamp) ~= "table" then return "-" end
	return tostring(stamp.a) .. ":" .. tostring(stamp.s)
end

-- N2: our op lost LWW to a foreign op when the winning stamp changed from the one current at Save time and is not ours.
local function LostLww(ls, stamp)
	return ls.base ~= nil and type(stamp) == "table" and StampKey(stamp) ~= ls.base and not CommDKP:IsSelf(stamp.a)
end

local function ScrollTo(card)
	local TT = PRM.TeamTab
	if TT and TT.ScrollIntoView then TT:ScrollIntoView(card) end   -- nil-guarded: lands in chunk 76G
end

local function Failed(why)
	CommDKP:Print(string.format(Lk("CTEAM_ROLES_FAIL", "That change could not be made: %s."), tostring(why)))
end

------------------------------------------------
-- Shared card chrome: dirty rail, message slot, Clear / Save, armed Clear
------------------------------------------------
-- kind: "ok" | "warn" | "err". Transient messages ("Saved.", "Cut to the limit") live in card.transient.
local function PaintMessage(card)
	local m = card.validation or card.transient
	if not m then
		card.MsgIcon:Hide(); card.MsgText:SetText("")
		return
	end
	card.MsgIcon:SetTexture(m.kind == "ok" and OK_ICON or (m.kind == "err" and BAD_ICON or ALERT_ICON))
	card.MsgIcon:Show()
	card.MsgText:SetText(W.SafeText(m.text))
	card.MsgText:SetTextColor(W.Colour(m.kind == "ok" and GREEN or (m.kind == "err" and RED or AMBER)))
end

local function SetTransient(card, kind, text, seconds)
	local token = {}
	card.transient = text and { kind = kind, text = text, token = token } or nil
	PaintMessage(card)
	if text and seconds then
		C_Timer.After(seconds, function()
			if card.transient and card.transient.token == token then
				card.transient = nil
				PaintMessage(card)
			end
		end)
	end
end

local function Disarm(card)
	if not card.armed then return end
	card.armed = nil
	card.BtnClear:SetText(Lk("CTEAM_CLEAR", "Clear"))
	card.BtnClear:SetWidth(BTN_W)
	card.BtnClear.cdkpTone = nil
	W.StyleButton(card.BtnClear)
end

local function Arm(card)
	local token = {}
	card.armed = token
	card.BtnClear:SetText(Lk("CTEAM_CLEAR_CONFIRM", "Confirm clear?"))
	card.BtnClear:SetWidth(CLEAR_ARMED_W)
	W.StyleButton(card.BtnClear, "caution")
	C_Timer.After(REVOKE_SECONDS, function()
		if card.armed == token then Disarm(card) end
	end)
end

local function BuildChrome(card, rowY, onClear, onSave)
	local body = card.Body
	local row = CreateFrame("Frame", nil, body)
	row:SetHeight(22)
	row:SetPoint("TOPLEFT", body, "TOPLEFT", W.PAD, -rowY)
	row:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, -rowY)
	card.Row = row

	card.BtnClear = W.CreateButton(row, Lk("CTEAM_CLEAR", "Clear"), onClear, { width = BTN_W })
	card.BtnClear:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	card.BtnSave = W.CreateButton(row, Lk("CTEAM_SAVE", "Save"), onSave, { width = BTN_W, tone = "primary" })
	card.BtnSave:SetPoint("RIGHT", card.BtnClear, "LEFT", -W.GUT, 0)

	card.MsgIcon = row:CreateTexture(nil, "ARTWORK")
	card.MsgIcon:SetSize(14, 14)
	card.MsgIcon:SetPoint("LEFT", row, "LEFT", 0, 0)
	card.MsgIcon:Hide()
	card.MsgText = W.CreateText(row, "caption", nil, "LEFT", "textMuted")
	card.MsgText:SetPoint("LEFT", card.MsgIcon, "RIGHT", 4, 0)
	card.MsgText:SetWidth(MSG_W)
	if card.MsgText.SetWordWrap then card.MsgText:SetWordWrap(false) end

	card.Rail = card:CreateTexture(nil, "OVERLAY")
	card.Rail:SetWidth(3)
	card.Rail:SetPoint("TOPLEFT", card, "TOPLEFT", 0, 0)
	card.Rail:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 0, 0)
	card.Rail:SetColorTexture(W.Colour(AMBER))
	card.Rail:Hide()
end

local function SetDirty(card, dirty, canSave)
	card.dirty = dirty and true or false
	card.Rail:SetShown(card.dirty)
	card.BtnSave:SetEnabled(card.dirty and canSave and not card.pending and true or false)
end

local function BuildReadOnlyText(card, role, color)
	local fs = W.CreateText(card.Body, role or "body", nil, "LEFT", color)
	fs:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -4)
	fs:SetWidth(CARD_W - 2 * W.PAD)
	if fs.SetWordWrap then fs:SetWordWrap(true) end
	if fs.SetJustifyV then fs:SetJustifyV("TOP") end
	return fs
end

-- Shared save plumbing. fields built by the card; onOk(card) runs after a successful Save.
-- card.opts (AD-77 §4.1, Schedule card only; nil for Community): save / msgs override the Community path.
local function DoSave(card, fields, onOk)
	if card.pending or not card.teamId then return end
	local teamId = card.teamId
	local opts = card.opts
	local msgs = opts and opts.msgs
	card.pending = true
	card.BtnSave:SetEnabled(false)
	local saver = opts and opts.save or function(id, f, done) return PRM.TeamInfo:Save(id, f, done) end
	local ran = saver(teamId, fields, function(ok, why)
		card.pending = false
		if card.teamId ~= teamId then return end
		if ok then
			onOk(card)
			SetTransient(card, "ok", (msgs and msgs.saved) or Lk("CTEAM_INFO_SAVED", "Saved. Sent to your team."), RESOLVED_SECONDS)
		else
			if msgs and why == "notready" and msgs.notready then
				SetTransient(card, "warn", msgs.notready)          -- amber, no timeout, draft kept (D-73.3)
			elseif why == "role" or why == "readonly" or why == "no_team"
				or (msgs and msgs.noedit and (why == "noguild" or why == "routing")) then
				SetTransient(card, "err", (msgs and msgs.noedit) or Lk("CTEAM_INFO_NOEDIT", "Could not save: you can no longer edit this team."))
			else
				Failed(why)
			end
		end
		if card.Recompute then card:Recompute() end
	end)
	if ran == false and card.pending then
		SetTransient(card, "warn", Lk("CTEAM_INFO_SAVING", "Saving…"))   -- queued behind a rebuild
	end
end

------------------------------------------------
-- MOTD card (AD-76 §5.3)
------------------------------------------------
local function MotdSaved(card, info)
	local ls = card.localSaved
	local text = info and info.motd and info.motd.text or ""
	if ls and ls.teamId == card.teamId then
		if text == ls.text or LostLww(ls, info and info.motd) then card.localSaved = nil
		else return ls.text end   -- fold pending: trust what we sent
	end
	return text
end

local function PaintCounter(fs, n, cap)
	fs:SetText(string.format("%d / %d", n, cap))
	if n >= cap then
		fs:SetFontObject(W.FONT.label); fs:SetTextColor(W.Colour(RED))
	elseif n >= WARN_AT then
		fs:SetFontObject(W.FONT.label); fs:SetTextColor(W.Colour(AMBER))
	else
		fs:SetFontObject(W.FONT.caption); fs:SetTextColor(W.Colour("textMuted"))
	end
end

local function MotdRecompute(card)
	if not card.editable then return end
	local text = Sanitize(card.Edit:GetText() or "", TeamInfo.C.MOTD_CHARS, TeamInfo.C.MOTD_BYTES)
	local saved = card.saved or ""
	PaintCounter(card.Counter, TeamInfo.Utf8Len(card.Edit:GetText() or ""), TeamInfo.C.MOTD_CHARS)
	SetDirty(card, text ~= saved, true)
	local hasAny = text ~= "" or saved ~= ""
	card.BtnClear:SetEnabled(hasAny and not card.pending and true or false)
	if card.dirty then
		card.draft = { teamId = card.teamId, text = card.Edit:GetText() }
	else
		card.draft = nil
	end
end

local function MotdClear(card)
	if card.pending then return end
	if (card.saved or "") == "" then
		Disarm(card)
		card.filling = true; card.Edit:SetText(""); card.filling = false
		card.draft = nil
		SetTransient(card, nil)
		card:Recompute()
		return
	end
	if not card.armed then Arm(card); return end
	Disarm(card)
	DoSave(card, { motd = "" }, function(c)
		c.localSaved = { teamId = c.teamId, text = "", base = c.baseKey }
		c.saved = ""
		c.filling = true; c.Edit:SetText(""); c.filling = false
		c.draft = nil
	end)
end

local function MotdSave(card)
	if not card.dirty then return end
	Disarm(card)
	local text = Sanitize(card.Edit:GetText() or "", TeamInfo.C.MOTD_CHARS, TeamInfo.C.MOTD_BYTES)
	DoSave(card, { motd = text }, function(c)
		c.localSaved = { teamId = c.teamId, text = text, base = c.baseKey }
		c.saved = text
		c.filling = true; c.Edit:SetText(text); c.filling = false
		c.draft = nil
	end)
end

function Cards.BuildMotdCard(pane)
	local card = W.CreateCard(pane, Lk("CTEAM_MOTD", "Message of the Day"), CARD_W, MOTD_H)
	card.kind = "motd"

	card.RoText = BuildReadOnlyText(card, "body", "text")
	card.RoEmpty = BuildReadOnlyText(card, "caption", "textMuted")
	card.RoEmpty:SetText(Lk("CTEAM_MOTD_EMPTY_RO", "Your officers have not set a message yet."))

	local eb = CreateFrame("EditBox", nil, card.Body)
	eb:SetMultiLine(true)
	eb:SetAutoFocus(false)
	eb:SetSize(CARD_W - 2 * W.PAD, 58)
	eb:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -4)
	eb:SetMaxLetters(1023)   -- generous editor limit: an over-length paste reaches Sanitize, which cuts and flags it (R1-F2)
	W.StyleEditBox(eb, { keepSize = true, placeholder = Lk("CTEAM_MOTD_PH", "Write a message for your team (up to 255 characters).") })
	if eb.SetTextInsets then eb:SetTextInsets(5, 5, 4, 4) end   -- after the kit, which resets them to (5,5,0,0) (R1-F3)
	local ph = eb.cdkpPlaceholder
	if ph then
		ph:ClearAllPoints()
		ph:SetPoint("TOPLEFT", eb, "TOPLEFT", 5, -4)
		ph:SetPoint("TOPRIGHT", eb, "TOPRIGHT", -5, -4)
	end
	eb:SetScript("OnEnterPressed", function() end)               -- single paragraph: the key is consumed
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnTextChanged", function(self, user)
		if card.filling then return end
		if user then
			local text = self:GetText() or ""
			if NeedsClean(text, TeamInfo.C.MOTD_BYTES, TeamInfo.C.MOTD_CHARS) then
				local clean, flags = Sanitize(text, TeamInfo.C.MOTD_CHARS, TeamInfo.C.MOTD_BYTES)
				card.filling = true
				self:SetText(clean)
				if self.SetCursorPosition then self:SetCursorPosition(#clean) end
				card.filling = false
				if flags.cut then
					SetTransient(card, "warn", Lk("CTEAM_INFO_CUT", "Cut to the limit; links and color codes removed."))
				elseif flags.codes then
					SetTransient(card, "warn", Lk("CTEAM_INFO_CODES", "Links and color codes were removed."))
				end
			else
				SetTransient(card, nil)
			end
			Disarm(card)
		end
		card:Recompute()
	end)
	eb:HookScript("OnEditFocusGained", function() ScrollTo(card) end)
	card.Edit = eb

	BuildChrome(card, 68, function() MotdClear(card) end, function() MotdSave(card) end)
	card.Counter = W.CreateText(card.Row, "caption", nil, "RIGHT", "textMuted")
	card.Counter:SetPoint("RIGHT", card.BtnSave, "LEFT", -W.GUT, 0)
	card.Counter:SetWidth(64)
	card.MsgText:SetWidth(MSG_W - 64)

	card.Recompute = MotdRecompute
	card:HookScript("OnHide", function(self)
		self.Edit:ClearFocus()
		Disarm(self)
	end)
	return card
end

function Cards.FillMotd(card, teamId, team, editable)
	if card.teamId ~= teamId then            -- a team change drops the draft, the armed Clear and any message
		card.teamId = teamId
		card.draft, card.localSaved, card.pending = nil, nil, false
		card.transient, card.validation = nil, nil
		Disarm(card)
		PaintMessage(card)
	end
	card.editable = editable and true or false
	local info = TeamInfo.Get(team)
	local stamp = info.motd
	local savedRaw = stamp and stamp.text or ""
	card.baseKey = StampKey(stamp)
	card.saved = MotdSaved(card, info)
	local setBy = savedRaw ~= "" and TeamInfo.SetByText(stamp) or nil

	card.RoText:Hide(); card.RoEmpty:Hide()
	if editable then
		card:SetNote(setBy or Lk("CTEAM_INFO_NOTSET", "not set"))
		card:SetHeight(MOTD_H)
		card.Edit:Show(); card.Row:Show()
		if not (card.draft and card.draft.teamId == teamId) then
			card.filling = true
			card.Edit:SetText(card.saved)
			card.filling = false
		end
		card:Recompute()
		return
	end
	card.Edit:Hide(); card.Row:Hide(); card.Rail:Hide()
	card.Edit:ClearFocus()
	Disarm(card)
	card:SetNote(setBy or "")
	if savedRaw == "" then
		card.RoEmpty:Show()
		card:SetHeight(MOTD_EMPTY_H)
		return
	end
	local fs = card.RoText
	if fs.SetMaxLines then fs:SetMaxLines(4) end
	fs:SetText(W.SafeText(savedRaw))
	fs:Show()
	local lines = math.ceil(((fs.GetStringHeight and fs:GetStringHeight()) or LINE_H) / LINE_H)
	lines = math.max(1, math.min(4, lines))
	card:SetHeight(36 + LINE_H * lines)
end

------------------------------------------------
-- Raiding Schedule card (AD-76 §5.4)
------------------------------------------------
local function SchedSig(slots, note)
	local out = {}
	for i, s in ipairs(slots or {}) do
		out[i] = table.concat({ s.day, s.startMin, s.durMin or "", s.label or "" }, "/")
	end
	return table.concat(out, ";") .. "#" .. (note or "")
end

local function SchedSaved(card, info)
	local sch = info and info.sched
	local slots, note = sch and sch.slots or {}, sch and sch.note or ""
	local ls = card.localSaved
	if ls and ls.teamId == card.teamId then
		if SchedSig(slots, note) == SchedSig(ls.slots, ls.note) or LostLww(ls, sch) then card.localSaved = nil
		else return ls.slots, ls.note end
	end
	return slots, note
end

local function ReadRows(card)
	local rows = {}
	for i, r in ipairs(card.Rows) do
		rows[i] = { day = r.day, startText = r.Start:GetText(), lenText = r.Len:GetText(), label = r.Label:GetText() }
	end
	return rows
end

local function SetInvalid(eb, bad)
	eb.cdkpInvalid = bad or nil
	if bad then CommDKP:SetPixelBorderColor(eb.cdkpEdges, RED_EDGE) else W.StyleEditBox(eb) end
end

local function HookInvalid(eb)                       -- the kit repaints the border on focus / hover: keep red when bad
	local function Keep(self) if self.cdkpInvalid then CommDKP:SetPixelBorderColor(self.cdkpEdges, RED_EDGE) end end
	for _, ev in ipairs({ "OnEditFocusGained", "OnEditFocusLost", "OnEnter", "OnLeave", "OnTextChanged" }) do
		eb:HookScript(ev, Keep)
	end
end

local function SetRowEnabled(row, on)
	for _, eb in ipairs({ row.Start, row.Len, row.Label }) do
		if eb.SetEnabled then eb:SetEnabled(on) end
		eb:SetAlpha(on and 1 or 0.5)
		if not on then eb:ClearFocus() end
	end
end

local function SetRowDay(row, day)
	row.day = day
	row.Day:SetText(day and DayName(day) or Lk("CTEAM_DAY_NONE", "Not used"))
	row.Day:SetSelection(day or 0)
	SetRowEnabled(row, day ~= nil)
end

local function ResetRow(card, row)
	card.filling = true
	SetRowDay(row, nil)
	row.Start:SetText(""); row.Len:SetText(""); row.Label:SetText("")
	card.filling = false
end

local function SchedRecompute(card)
	if not card.editable then return end
	local rows = ReadRows(card)
	local slots, why, i, j = TeamInfo.BuildSlots(rows)
	local note = Sanitize(card.Note:GetText() or "", TeamInfo.C.NOTE_CHARS, TeamInfo.C.NOTE_BYTES)
	PaintCounter(card.NoteCounter, TeamInfo.Utf8Len(card.Note:GetText() or ""), TeamInfo.C.NOTE_CHARS)

	for n, r in ipairs(card.Rows) do
		SetInvalid(r.Start, why == "start" and i == n)
		SetInvalid(r.Len, why == "len" and i == n)
		local bad = (why == "start" or why == "len") and i == n or (why == "dup" and (i == n or j == n))
		r.Num:SetTextColor(W.Colour(bad and RED or "textMuted"))
	end
	if why == "start" then
		card.validation = { kind = "err", text = string.format(Lk("CTEAM_INFO_BADSTART", "Slot %d: start must be a time like 20:00."), i) }
	elseif why == "len" then
		card.validation = { kind = "err", text = string.format(Lk("CTEAM_INFO_BADLEN", "Slot %d: length must be between 0:15 and 12:00."), i) }
	elseif why == "dup" then
		card.validation = { kind = "err", text = string.format(Lk("CTEAM_INFO_DUP", "Slots %d and %d have the same day and start."), i, j) }
	else
		card.validation = nil
	end
	PaintMessage(card)

	local savedSlots, savedNote = card.savedSlots or {}, card.savedNote or ""
	local dirty = (why ~= nil) or SchedSig(slots, note) ~= SchedSig(savedSlots, savedNote)
	SetDirty(card, dirty, why == nil)
	-- AD-79 §3.3: a Length that parses but is not yet "H:MM" is still being typed: hold the draft, dirty or not
	local used, pendingLen = false, false
	for _, r in ipairs(card.Rows) do
		if r.day then
			used = true
			local text = r.Len:GetText() or ""
			local min = TeamInfo.ParseDur(text)
			if min and TeamInfo.FormatHM(min) ~= text then pendingLen = true end
		end
	end
	local hasAny = used or note ~= "" or #savedSlots > 0 or savedNote ~= ""
	card.BtnClear:SetEnabled(hasAny and not card.pending and true or false)
	if card.dirty or pendingLen then
		card.draft = { teamId = card.teamId }
	else
		card.draft = nil
	end
end

local function LoadRows(card, slots, note)
	card.filling = true
	for n, r in ipairs(card.Rows) do
		local s = slots[n]
		if s then
			SetRowDay(r, s.day)
			r.Start:SetText(TeamInfo.FormatClock(s.startMin))
			r.Len:SetText(s.durMin and TeamInfo.FormatHM(s.durMin) or "")
			r.Label:SetText(s.label or "")
		else
			SetRowDay(r, nil)
			r.Start:SetText(""); r.Len:SetText(""); r.Label:SetText("")
		end
	end
	card.Note:SetText(note or "")
	card.filling = false
end

-- AD-79: canonical "H:MM" on commit. Invalid or empty text is left exactly as typed. Idempotent.
-- Never called from OnTextChanged: "3." must survive while the user types.
local function CommitLen(card, row)
	if card.filling or not card.editable or row.day == nil then return end
	local text = row.Len:GetText() or ""
	local min = TeamInfo.ParseDur(text)
	if not min then return end
	local canon = TeamInfo.FormatHM(min)
	if canon == text then return end
	card.filling = true
	row.Len:SetText(canon)
	card.filling = false
	card:Recompute()
end

local function SchedClear(card)
	if card.pending then return end
	local hadSaved = #(card.savedSlots or {}) > 0 or (card.savedNote or "") ~= ""
	if not hadSaved then
		Disarm(card)
		LoadRows(card, {}, "")
		card.draft = nil
		SetTransient(card, nil)
		card:Recompute()
		return
	end
	if not card.armed then Arm(card); return end
	Disarm(card)
	DoSave(card, { sched = {}, note = "" }, function(c)
		c.localSaved = { teamId = c.teamId, slots = {}, note = "", base = c.baseKey }
		c.savedSlots, c.savedNote = {}, ""
		LoadRows(c, {}, "")
		c.draft = nil
	end)
end

local function SchedSave(card)
	for _, r in ipairs(card.Rows) do CommitLen(card, r) end   -- AD-79: Save does not take focus from the box
	if not card.dirty then return end
	local slots = TeamInfo.BuildSlots(ReadRows(card))
	if not slots then return end
	Disarm(card)
	local note = Sanitize(card.Note:GetText() or "", TeamInfo.C.NOTE_CHARS, TeamInfo.C.NOTE_BYTES)
	DoSave(card, { sched = slots, note = note }, function(c)
		c.localSaved = { teamId = c.teamId, slots = slots, note = note, base = c.baseKey }
		c.savedSlots, c.savedNote = slots, note
		LoadRows(c, slots, note)
		c.draft = nil
	end)
end

-- AD-79 §4: Tab / Shift+Tab over the used rows' boxes (Start, Length, Label), then the note box, wrapping.
local function TabFrom(card, eb)
	if eb.cdkpCommit then eb.cdkpCommit() end
	local list = {}
	for _, r in ipairs(card.Rows) do
		if r.day ~= nil then
			list[#list + 1] = r.Start; list[#list + 1] = r.Len; list[#list + 1] = r.Label
		end
	end
	list[#list + 1] = card.Note
	local step = IsShiftKeyDown() and -1 or 1
	for i, box in ipairs(list) do
		if box == eb then
			local target = list[(i - 1 + step) % #list + 1]
			if target ~= eb then target:SetFocus() end
			return
		end
	end
end

-- A single-line box whose text is cleaned live (escapes, control bytes, byte cap).
local function LiveBox(card, eb, chars, bytes)
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnEnterPressed", function(self)
		if self.cdkpCommit then self.cdkpCommit() end
		self:ClearFocus()
	end)
	eb:SetScript("OnTabPressed", function(self) TabFrom(card, self) end)
	eb:SetScript("OnTextChanged", function(self, user)
		if card.filling then return end
		if user then
			local text = self:GetText() or ""
			if NeedsClean(text, bytes, chars) then
				local clean, flags = Sanitize(text, chars, bytes)
				card.filling = true
				self:SetText(clean)
				if self.SetCursorPosition then self:SetCursorPosition(#clean) end
				card.filling = false
				if flags.cut then
					SetTransient(card, "warn", Lk("CTEAM_INFO_CUT", "Cut to the limit; links and color codes removed."))
				elseif flags.codes then
					SetTransient(card, "warn", Lk("CTEAM_INFO_CODES", "Links and color codes were removed."))
				end
			else
				SetTransient(card, nil)
			end
			Disarm(card)
		end
		card:Recompute()
	end)
	eb:HookScript("OnEditFocusGained", function() ScrollTo(card) end)
end

local function BuildSlotRow(card, n)
	local row = { day = nil }
	local body = card.Body
	local y = 20 + (n - 1) * 26
	local x0 = W.PAD
	local function At(w, x, f)
		f:SetPoint("TOPLEFT", body, "TOPLEFT", x0 + x, -y)
		f:SetSize(w, 22)
	end

	row.Num = W.CreateText(body, "caption", tostring(n), "LEFT", "textMuted")
	row.Num:SetPoint("TOPLEFT", body, "TOPLEFT", x0, -(y + 4))

	row.Day = W.CreateDropdown(body, { width = 112 })
	At(112, 24, row.Day)
	CommDKP.DD:UIDropDownMenu_Initialize(row.Day, function(_, level)
		local DD = CommDKP.DD
		for d = 0, 7 do
			local info = DD:UIDropDownMenu_CreateInfo()
			info.text = d == 0 and Lk("CTEAM_DAY_NONE", "Not used") or DayName(d)
			info.checked = (row.day or 0) == d
			info.func = function()
				if d == 0 then ResetRow(card, row) else SetRowDay(row, d) end
				Disarm(card); SetTransient(card, nil)
				card:Recompute()
				if d ~= 0 then row.Start:SetFocus() end   -- AD-80: user pick only; the list is already closed (Row_OnClick)
			end
			DD:UIDropDownMenu_AddButton(info, level)
		end
	end)

	local function Box(w, x, maxLetters, placeholder, align)
		local eb = CreateFrame("EditBox", nil, body)
		eb:SetAutoFocus(false)
		At(w, x, eb)
		eb:SetMaxLetters(maxLetters > 5 and 128 or maxLetters)   -- Label gets a generous limit; Start / Length stay 5
		W.StyleEditBox(eb, { placeholder = placeholder, align = align })
		HookInvalid(eb)
		return eb
	end
	row.Start = Box(60, 144, 5, "20:00")
	row.Len = Box(60, 212, 5, "3:00")
	row.Label = Box(214, 280, TeamInfo.C.LABEL_CHARS, "Karazhan")
	LiveBox(card, row.Start, 5, 5)
	LiveBox(card, row.Len, 5, 5)
	LiveBox(card, row.Label, TeamInfo.C.LABEL_CHARS, TeamInfo.C.LABEL_BYTES)
	row.Len.cdkpCommit = function() CommitLen(card, row) end
	row.Len:HookScript("OnEditFocusLost", row.Len.cdkpCommit)   -- Hook: the kit and HookInvalid use this event too

	row.Clear = W.CreateIconButton(body, W.TEX.close, Lk("CTEAM_DAY_NONE", "Not used"), function()
		ResetRow(card, row); Disarm(card); SetTransient(card, nil); card:Recompute()
	end)
	row.Clear:SetPoint("TOPLEFT", body, "TOPLEFT", x0 + 502, -y)
	row.Clear:SetSize(22, 22)
	SetRowDay(row, nil)
	return row
end

local function BuildReadOnlyRows(card)
	card.RoRows = {}
	for n = 1, SLOT_ROWS do
		local r = {}
		r.Day = W.CreateText(card.Body, "label", nil, "LEFT", "text")
		r.Day:SetFontObject(W.FONT.heading)
		r.Time = W.CreateText(card.Body, "body", nil, "LEFT", "prmHi")
		r.Label = W.CreateText(card.Body, "caption", nil, "LEFT", "textMuted")
		local y = 4 + (n - 1) * 22
		r.Day:SetPoint("TOPLEFT", card.Body, "TOPLEFT", 12, -y); r.Day:SetWidth(96)
		r.Time:SetPoint("TOPLEFT", card.Body, "TOPLEFT", 120, -y); r.Time:SetWidth(140)
		r.Label:SetPoint("TOPLEFT", card.Body, "TOPLEFT", 272, -y); r.Label:SetWidth(264)
		for _, fs in ipairs({ r.Day, r.Time, r.Label }) do
			if fs.SetWordWrap then fs:SetWordWrap(false) end
		end
		card.RoRows[n] = r
	end
	card.RoNote = W.CreateText(card.Body, "caption", nil, "LEFT", "textMuted")
	card.RoNote:SetWidth(CARD_W - 2 * W.PAD)
	if card.RoNote.SetWordWrap then card.RoNote:SetWordWrap(true) end
	if card.RoNote.SetJustifyV then card.RoNote:SetJustifyV("TOP") end
	card.RoEmpty = BuildReadOnlyText(card, "caption", "textMuted")
	card.RoEmpty:SetText(Lk("CTEAM_SCHED_EMPTY", "No raid days scheduled."))
end

Cards.Notify = SetTransient   -- AD-77 §4.1: the Guild pane's team-switch discard notice (D-73.9)

function Cards.BuildScheduleCard(pane)
	local card = W.CreateCard(pane, Lk("CTEAM_SCHED", "Raiding Schedule"), CARD_W, SCHED_H)
	card.kind = "schedule"

	BuildReadOnlyRows(card)

	-- Editable: column header (y 14), 3 rows (y 20 / 46 / 72), note row (y 104), footer row (y 134)
	card.EditParts = {}
	local function Caption(x, text)
		local fs = W.CreateText(card.Body, "caption", text, "LEFT", "textMuted")
		fs:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD + x, -2)
		card.EditParts[#card.EditParts + 1] = fs
	end
	Caption(0, "#")
	Caption(24, Lk("CTEAM_SCHED_COL_DAY", "Day"))
	Caption(144, Lk("CTEAM_SCHED_COL_START", "Start"))
	Caption(212, Lk("CTEAM_SCHED_COL_LEN", "Length"))
	Caption(280, Lk("CTEAM_SCHED_COL_LABEL", "Label"))

	card.Rows = {}
	for n = 1, SLOT_ROWS do card.Rows[n] = BuildSlotRow(card, n) end

	local note = CreateFrame("EditBox", nil, card.Body)
	note:SetAutoFocus(false)
	note:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -104)
	note:SetSize(CARD_W - 2 * W.PAD - 70, 22)
	note:SetMaxLetters(512)
	W.StyleEditBox(note, { placeholder = Lk("CTEAM_SCHED_NOTE_PH", "Optional note (up to 120 characters)") })
	LiveBox(card, note, TeamInfo.C.NOTE_CHARS, TeamInfo.C.NOTE_BYTES)
	card.Note = note
	card.NoteCounter = W.CreateText(card.Body, "caption", nil, "RIGHT", "textMuted")
	card.NoteCounter:SetPoint("TOPRIGHT", card.Body, "TOPRIGHT", -W.PAD, -108)
	card.NoteCounter:SetWidth(64)

	BuildChrome(card, 134, function() SchedClear(card) end, function() SchedSave(card) end)
	card.Recompute = SchedRecompute
	card:HookScript("OnHide", function(self)
		self.Note:ClearFocus()
		for _, r in ipairs(self.Rows) do
			r.Start:ClearFocus(); r.Len:ClearFocus(); r.Label:ClearFocus()
		end
		Disarm(self)
	end)
	return card
end

local function ShowEditable(card, on)
	for _, fs in ipairs(card.EditParts) do fs:SetShown(on) end
	for _, r in ipairs(card.Rows) do
		for _, f in ipairs({ r.Num, r.Day, r.Start, r.Len, r.Label, r.Clear }) do f:SetShown(on) end
	end
	card.Note:SetShown(on)
	card.NoteCounter:SetShown(on)
	card.Row:SetShown(on)
	if not on then card.Rail:Hide() end
end

-- opts (AD-77 §4.1; nil = Community, behaviour unchanged): info, save, msgs, timeRole, setByReadOnly.
function Cards.FillSchedule(card, teamId, team, editable, opts)
	card.opts = opts
	if card.teamId ~= teamId then
		card.teamId = teamId
		card.draft, card.localSaved, card.pending = nil, nil, false
		card.transient, card.validation = nil, nil
		Disarm(card)
		PaintMessage(card)
	end
	card.editable = editable and true or false
	local info = opts and opts.info or TeamInfo.Get(team)
	local stamp = info.sched
	card.baseKey = StampKey(stamp)
	card.savedSlots, card.savedNote = SchedSaved(card, info)
	local servertime = Lk("CTEAM_SERVERTIME", "server time")
	local setBy = stamp and TeamInfo.SetByText(stamp)
	if opts and opts.timeRole then
		for _, r in ipairs(card.RoRows) do r.Time:SetTextColor(W.Colour(opts.timeRole)) end
	end

	for _, r in ipairs(card.RoRows) do r.Day:Hide(); r.Time:Hide(); r.Label:Hide() end
	card.RoNote:Hide(); card.RoEmpty:Hide()

	if editable then
		card:SetNote(setBy and (servertime .. " · " .. setBy) or servertime)
		card:SetHeight(SCHED_H)
		ShowEditable(card, true)
		if not (card.draft and card.draft.teamId == teamId) then
			LoadRows(card, card.savedSlots, card.savedNote)
		end
		card:Recompute()
		return
	end

	ShowEditable(card, false)
	Disarm(card)
	card:SetNote((opts and opts.setByReadOnly and setBy) and (servertime .. " · " .. setBy) or servertime)
	local slots, note = card.savedSlots, card.savedNote or ""
	local n = math.min(#slots, SLOT_ROWS)
	if n == 0 and note == "" then
		card.RoEmpty:Show()
		card:SetHeight(SCHED_EMPTY_H)
		return
	end
	local use12 = TeamInfo.Use12h()
	for i = 1, n do
		local s, r = slots[i], card.RoRows[i]
		r.Day:SetText(DayName(s.day))
		r.Time:SetText(TeamInfo.FormatRangeAs(s.startMin, s.durMin, use12))
		r.Label:SetText(W.SafeText(s.label or ""))
		r.Day:Show(); r.Time:Show(); r.Label:Show()
	end
	local h = 36 + 4 + 22 * n
	if note ~= "" then
		local fs = card.RoNote
		if fs.SetMaxLines then fs:SetMaxLines(2) end
		fs:SetText(W.SafeText(note))
		fs:ClearAllPoints()
		fs:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -(4 + 22 * n + 6))
		fs:Show()
		local lines = math.ceil(((fs.GetStringHeight and fs:GetStringHeight()) or LINE_H) / LINE_H)
		h = h + 6 + LINE_H * math.max(1, math.min(2, lines))
	end
	card:SetHeight(h)
end

------------------------------------------------
-- Loot Council card (AD-86 §3.4; UX U-84.4)
------------------------------------------------
local COUNCIL_ROW_H, COUNCIL_LINE_H = 22, 18
local COUNCIL_EDIT_W, COUNCIL_MSG_SECONDS = 232, 3
local COUNCIL_DIM = 0.5
local ROLE_X, CHIP_X, CHIP_W, CHIP_H = 206, 366, 58, 14

local function PaintClassName(fs, name, class)
	fs:SetText(W.SafeText(name))
	local c = class and type(RAID_CLASS_COLORS) == "table" and RAID_CLASS_COLORS[class]
	if c then fs:SetTextColor(c.r, c.g, c.b) else fs:SetTextColor(W.Colour("text")) end
end

local function CouncilButtons(card)
	local idle = not card.pending
	card.Promote:SetEnabled(idle and (card.Edit:GetText() or ""):match("%S") ~= nil)
	for _, row in ipairs(card.CouncilRows) do row.Demote:SetEnabled(idle) end
end

local function CouncilFailed(card, why)
	if why == "guest" then
		SetTransient(card, nil)                                -- already printed; drops a queued "Saving…"
	elseif why == "role" then
		SetTransient(card, "err", Lk("CTEAM_INFO_NOEDIT", "Could not save: you can no longer edit this team."))
	elseif why == "roster" then
		SetTransient(card, "warn", Lk("LC_NOT_ROSTER", "Not on roster."), COUNCIL_MSG_SECONDS)
	elseif why == "lc_full" then
		SetTransient(card, "warn", Lk("LC_FULL", "Council is full."), COUNCIL_MSG_SECONDS)
	elseif why == "notready" then
		SetTransient(card, "warn", Lk("CTEAM_GSCHED_NOTREADY", "Guild sync is not ready yet. Try again in a moment."))
	else
		Failed(why)
	end
end

-- send(name, done) is opts.onPromote / onDemote; done may run later (queued behind a rebuild).
local function CouncilSend(card, send, name, onOk)
	if card.pending or not send then return end
	local token = {}
	card.pending = token
	SetTransient(card, nil)
	CouncilButtons(card)
	local ran = send(name, function(ok, why)
		if card.pending ~= token then return end               -- another team is on the card now
		card.pending = nil
		if ok then
			if onOk then onOk() end
		else
			CouncilFailed(card, why)
		end
		CouncilButtons(card)
	end)
	if ran == false and card.pending == token then
		SetTransient(card, "warn", Lk("CTEAM_INFO_SAVING", "Saving…"))
	end
end

-- The completion offered by opts.complete (roster autocomplete), drawn as ghost text after the typed part.
local function CouncilGhost(card)
	local text = card.Edit:GetText() or ""
	local complete = card.opts and card.opts.complete
	local full = complete and complete(text) or nil
	card.completion = full
	if not full then card.Ghost:SetText(""); return end
	card.Measure:SetText(W.SafeText(text))
	local width = (card.Measure.GetStringWidth and card.Measure:GetStringWidth()) or 0
	card.Ghost:ClearAllPoints()
	card.Ghost:SetPoint("LEFT", card.Edit, "LEFT", 5 + width, 0)
	card.Ghost:SetText(W.SafeText(full:sub(#text + 1)))
end

local function CouncilAccept(card)
	local full = card.completion
	if not full then return end
	card.Edit:SetText(full)
	if card.Edit.SetCursorPosition then card.Edit:SetCursorPosition(#full) end
	CouncilGhost(card)
end

local function CouncilPromote(card)
	local opts = card.opts
	local text = (card.Edit:GetText() or ""):match("^%s*(.-)%s*$")
	if not (opts and opts.canEdit) or text == "" then return end
	local name = text
	if opts.resolve then name = opts.resolve(text) end
	if not name then CouncilFailed(card, "roster"); return end
	CouncilSend(card, opts.onPromote, name, function()
		card.Edit:SetText("")
		card.Edit:ClearFocus()
		CouncilGhost(card)
	end)
end

local function CouncilRow(card, i)
	local row = card.CouncilRows[i]
	if row then return row end
	row = CreateFrame("Frame", nil, card.Body)
	row:SetSize(CARD_W - 2 * W.PAD, COUNCIL_ROW_H)
	row.Name = W.CreateText(row, "body", nil, "LEFT")
	row.Name:SetPoint("LEFT", row, "LEFT", 0, 0)
	row.Name:SetWidth(ROLE_X - 6)
	row.Role = W.CreateText(row, "caption", nil, "LEFT", "textMuted")
	row.Role:SetPoint("LEFT", row, "LEFT", ROLE_X, 0)
	row.Role:SetWidth(CHIP_X - ROLE_X - 6)
	for _, fs in ipairs({ row.Name, row.Role }) do
		if fs.SetWordWrap then fs:SetWordWrap(false) end
	end
	local r, g, b = W.Colour("FFD100")
	row.Chip = CreateFrame("Frame", nil, row)
	row.Chip:SetSize(CHIP_W, CHIP_H)
	row.Chip:SetPoint("LEFT", row, "LEFT", CHIP_X, 0)
	row.Chip.Wash = row.Chip:CreateTexture(nil, "BACKGROUND")
	row.Chip.Wash:SetAllPoints()
	row.Chip.Wash:SetColorTexture(r, g, b, 0.18)
	row.Chip.Text = W.CreateText(row.Chip, "caption", Lk("LC_COUNCIL_CHIP", "Council"), "CENTER")
	row.Chip.Text:SetPoint("CENTER", row.Chip, "CENTER", 0, 0)
	row.Chip.Text:SetTextColor(r, g, b)
	row.Demote = W.CreateButton(row, Lk("LC_DEMOTE", "Demote"), function()
		local opts = card.opts
		if opts and opts.canEdit and row.player then CouncilSend(card, opts.onDemote, row.player) end
	end, { width = 72, tone = "danger" })
	row.Demote:SetHeight(COUNCIL_LINE_H)
	row.Demote:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	card.CouncilRows[i] = row
	return row
end

-- "+%d more": the hidden names are in its tooltip.
local function BuildCouncilMore(parent)
	local more = CreateFrame("Frame", nil, parent)
	more:SetSize(120, COUNCIL_LINE_H)
	more:EnableMouse(true)
	more.Text = W.CreateText(more, "caption", nil, "LEFT", "textMuted")
	more.Text:SetPoint("LEFT", more, "LEFT", 0, 0)
	more:SetScript("OnEnter", function(self)
		if not (GameTooltip and self.names) then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(Lk("LC_COUNCIL_CARD", "Loot Council"), 1, 0.82, 0)
		for _, m in ipairs(self.names) do
			local c = m.class and type(RAID_CLASS_COLORS) == "table" and RAID_CLASS_COLORS[m.class]
			GameTooltip:AddLine(W.SafeText(m.name), c and c.r or 1, c and c.g or 1, c and c.b or 1)
		end
		GameTooltip:Show()
	end)
	more:SetScript("OnLeave", function(self)
		if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(self) then GameTooltip:Hide() end
	end)
	return more
end

function Cards.BuildCouncilCard(pane)
	local card = W.CreateCard(pane, Lk("LC_COUNCIL_CARD", "Loot Council"), CARD_W, 100)
	card.kind = "council"
	card.CouncilRows = {}
	card.AutoLine = W.CreateText(card.Body, "caption", nil, "LEFT", "textMuted")
	card.Empty = W.CreateText(card.Body, "caption", Lk("LC_NO_ONE", "No one yet."), "LEFT", "textMuted")
	card.More = BuildCouncilMore(card.Body)

	local foot = CreateFrame("Frame", nil, card.Body)
	foot:SetSize(CARD_W - 2 * W.PAD, 22)
	card.Foot = foot
	foot.Rule = foot:CreateTexture(nil, "BORDER")
	foot.Rule:SetPoint("BOTTOMLEFT", foot, "TOPLEFT", 0, 4)
	foot.Rule:SetPoint("BOTTOMRIGHT", foot, "TOPRIGHT", 0, 4)
	foot.Rule:SetHeight(1)
	foot.Rule:SetColorTexture(W.Colour("5A5046"))

	local eb = CreateFrame("EditBox", nil, foot)
	card.Edit = eb
	eb:SetPoint("LEFT", foot, "LEFT", 0, 0)
	eb:SetSize(COUNCIL_EDIT_W, 22)
	eb:SetAutoFocus(false)
	eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	eb:SetScript("OnTextChanged", function(_, user)
		if user then SetTransient(card, nil) end
		CouncilGhost(card)
		CouncilButtons(card)
	end)
	eb:SetScript("OnTabPressed", function() CouncilAccept(card) end)
	eb:SetScript("OnEnterPressed", function() CouncilAccept(card); CouncilPromote(card) end)
	W.StyleEditBox(eb, { placeholder = Lk("CTEAM_GRANT_HINT", "Name (roster autocomplete)") })
	eb:HookScript("OnEditFocusGained", function() ScrollTo(card) end)
	card.Ghost = W.CreateText(eb, "body", nil, "LEFT", "textMuted")
	card.Measure = W.CreateText(eb, "body", nil, "LEFT")
	card.Measure:Hide()

	card.Promote = W.CreateButton(foot, Lk("LC_PROMOTE", "Promote"), function() CouncilPromote(card) end,
		{ width = BTN_W, tone = "primary" })
	card.Promote:SetPoint("LEFT", eb, "RIGHT", W.GUT, 0)

	card.MsgIcon = foot:CreateTexture(nil, "ARTWORK")           -- the shared message slot (PaintMessage)
	card.MsgIcon:SetSize(14, 14)
	card.MsgIcon:SetPoint("LEFT", card.Promote, "RIGHT", W.GUT, 0)
	card.MsgIcon:Hide()
	card.MsgText = W.CreateText(foot, "caption", nil, "LEFT", "textMuted")
	card.MsgText:SetPoint("LEFT", card.MsgIcon, "RIGHT", 4, 0)
	card.MsgText:SetPoint("RIGHT", foot, "RIGHT", 0, 0)

	card:HookScript("OnHide", function(self) self.Edit:ClearFocus() end)
	return card
end

-- model: { auto = { { name, class, roleText } }, autoLine, promoted = { { name, class, ignored } } }
-- opts: { canEdit, maxRows, onPromote(name, done), onDemote(name, done), resolve(name), complete(text) (optional) }
function Cards.FillCouncil(card, key, model, opts)
	if card.key ~= key then                      -- a team change drops the typed name and any message
		card.key, card.pending, card.transient = key, nil, nil
		card.Edit:SetText("")
		PaintMessage(card)
	end
	card.opts = opts
	local canEdit = opts.canEdit and true or false

	local auto, isAuto, promoted = model.auto or {}, {}, {}
	for _, m in ipairs(auto) do isAuto[m.name] = true end
	for _, m in ipairs(model.promoted or {}) do
		if not isAuto[m.name] then promoted[#promoted + 1] = m end   -- officers are members already: no Demote
	end
	local count = #auto + #promoted
	-- with an auto line the officers are unnamed, so a zero count would be wrong
	card:SetNote((model.autoLine and count == 0) and "" or string.format(Lk("LC_COUNCIL_COUNT", "%d members"), count))

	local y, used = 4, 0
	local function Place(frame, h)
		frame:ClearAllPoints()
		frame:SetPoint("TOPLEFT", card.Body, "TOPLEFT", W.PAD, -y)
		frame:Show()
		y = y + h
	end
	local function AddRow(m, roleText, isPromoted)
		used = used + 1
		local row = CouncilRow(card, used)
		row.player = m.name
		PaintClassName(row.Name, m.name, m.class)
		row.Role:SetText(roleText)
		local alpha = m.ignored and isPromoted and COUNCIL_DIM or 1
		row.Name:SetAlpha(alpha)
		row.Role:SetAlpha(alpha)
		row.Chip:SetAlpha(alpha)
		row.Chip:SetShown(isPromoted)
		row.Demote:SetShown(isPromoted and canEdit)
		Place(row, COUNCIL_ROW_H)
	end

	if model.autoLine then
		card.AutoLine:SetText(model.autoLine)
		Place(card.AutoLine, COUNCIL_LINE_H)
	else
		card.AutoLine:Hide()
	end
	local autoTag = canEdit and ("  (" .. Lk("LC_AUTO", "auto") .. ")") or ""
	for _, m in ipairs(auto) do AddRow(m, W.SafeText(m.roleText or "") .. autoTag, false) end
	local shown = opts.maxRows and math.min(#promoted, opts.maxRows) or #promoted
	for i = 1, shown do
		local m = promoted[i]
		AddRow(m, m.ignored and Lk("GUEST_IGNORED", "Guild Guest · ignored") or "", true)
	end
	for i = used + 1, #card.CouncilRows do card.CouncilRows[i]:Hide() end

	if #promoted > shown then
		local hidden = {}
		for i = shown + 1, #promoted do hidden[#hidden + 1] = promoted[i] end
		card.More.names = hidden
		card.More.Text:SetText(string.format(Lk("LC_MORE", "+%d more"), #hidden))
		Place(card.More, COUNCIL_LINE_H)
	else
		card.More.names = nil
		card.More:Hide()
	end
	if #promoted == 0 then Place(card.Empty, COUNCIL_LINE_H) else card.Empty:Hide() end

	if canEdit then
		y = y + 8
		Place(card.Foot, 22)
		CouncilGhost(card)
	else
		card.Edit:ClearFocus()
		card.Foot:Hide()
	end
	CouncilButtons(card)
	card:SetHeight(W.CARD_HDR + 14 + y)
end
