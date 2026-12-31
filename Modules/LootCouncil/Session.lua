--[[
	Loot Council live session (AD-86 §5.3-5.7, §9, CDKP-084 chunk 86N): the owner engine, the raider / council view,
	the tiebreak engine with Players /roll capture and the whisper fallback. Everything here is session only: no
	SavedVariables writes. Codecs, validators and council membership are in Core.lua.

	State for the UI (read only):
	  LC.session  the session this client owns: cid, link, itemKey, icon, ctx, owner, phase ("open"|"closed"), n, t,
	              rows[name] = { name, cl, r, o, e1, e2, g }, votes[voter] = candidate, rolls[name] = 1..100,
	              tie = { set, open } | nil, tb, tm, q (copies, 1..10), found, picks = { name, ... } (owner only)
	  LC.view     another officer's session as heard: the same rows / votes / rolls / tb / tm, o (owner),
	              phase ("open"|"closed"|"ended"), result = { s, w, r }, timedOut, q
	  LC.raider   this client's own response: cid (nil until the S frame), link, icon, ctx, phase, selected, note,
	              ack, timedOut
	UI hooks: LC:OnChange(fn) (coalesced repaint), LC:ShowResponse() / LC:ShowVoting() (called when defined).
	Load order: after Modules/LootCouncil/Core.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local LC = CommDKP.LootCouncil

local type, tostring, tonumber, pairs, ipairs, pcall = type, tostring, tonumber, pairs, ipairs, pcall
local sort, concat = table.sort, table.concat
local random, floor, max, min = math.random, math.floor, math.max, math.min

local OWNER_TICK, VIEW_TICK = 0.2, 5
local VIEW_TIMEOUT, RESYNC_EVERY = 120, 10
local CHAT_MAX = 255
local DEFAULT_ICON = 134400
local NOTE_CHARS, NOTE_BYTES = 40, 80

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) and true or false
end

local function LK(key, fallback)
	local L = core.L
	local v = L and L[key]
	if type(v) == "string" and v ~= "" then return v end
	return fallback
end

local function Trace(fmt, ...)
	if CommDKP.CommTrace then CommDKP:CommTrace(fmt, ...) end
end

local function Now()
	return GetTime and GetTime() or 0
end

local function Me()
	return CommDKP:GetPlayerName()
end

local function InGroup()
	return ((IsInRaid and IsInRaid()) or (IsInGroup and IsInGroup())) and true or false
end

local function ExecContext()
	local PRM = CommDKP.PRM
	return PRM and PRM:GetExecContext() or nil
end

-- Runs fn under ctx; nil when the context is no longer valid.
local function InCtx(ctx, fn, ...)
	local PRM = CommDKP.PRM
	if PRM and ctx then return PRM:WithContext(ctx, fn, ...) end
	return fn(...)
end

------------------------------------------------
-- UI notify: coalesced, so a burst of frames repaints once
------------------------------------------------
local listeners, notifyPending = {}, false

local function FireListeners()
	notifyPending = false
	for _, fn in ipairs(listeners) do
		local ok, err = pcall(fn)
		if not ok and geterrorhandler then geterrorhandler()(err) end
	end
end

function LC:OnChange(fn)
	if type(fn) == "function" then listeners[#listeners + 1] = fn end
end

function LC:Notify()
	if notifyPending then return end
	notifyPending = true
	if C_Timer and C_Timer.After then C_Timer.After(0, FireListeners) else FireListeners() end
end

local function Open(method)
	local fn = LC[method]                                          -- ResponseUI (86O) / VotingUI (86Q) may be absent
	if not fn then return end
	local ok, err = pcall(fn, LC)
	if not ok and geterrorhandler then geterrorhandler()(err) end
end

------------------------------------------------
-- Accessors
------------------------------------------------
function LC:IsOwner()
	local s = self.session
	return s ~= nil and CommDKP:IsSelf(s.owner) and true or false
end

-- The table the council window paints: my own session, else the one I am hearing.
function LC:Current()
	return self.session or self.view
end

function LC.CtxFor(_)
	local s = LC.session or LC.raider or LC.view
	return (s and s.ctx) or ExecContext()
end

-- Model.Tick: a closed Loot Drops row stays ACTIVE while its session is live on this client.
function LC:IsLive(itemKey)
	if itemKey == nil then return false end
	itemKey = tostring(itemKey)
	local s = self.session
	if s then return s.itemKey == itemKey end
	local v = self.view
	return v ~= nil and v.phase ~= "ended" and not v.timedOut and v.itemKey == itemKey
end

local function ItemKey(link)
	local _, _, _, _, key = CommDKP:ParseItemLink(link)
	return key or (type(link) == "string" and link:match("item:(%d+)")) or nil
end

------------------------------------------------
-- Sends
------------------------------------------------
-- Owner -> group: validated and size-fitted by Core.lua.
local function Broadcast(s, data)
	data.c = s.cid
	local out, why = LC.EncodeState(data)
	if not out then Trace("lc: %s frame not sent (%s)", tostring(data.k), tostring(why)); return false end
	InCtx(s.ctx, CommDKP.Sync.SendData, CommDKP.Sync, "CommDKPLCouncil", out)
	return true
end

-- Raider / council -> owner.
local function SendBidder(ctx, text)
	InCtx(ctx, CommDKP.Sync.SendData, CommDKP.Sync, "CommDKPBidder", text)
end

local function RaidLine(ctx, line)
	InCtx(ctx, CommDKP.SendChat, CommDKP, line, "RAID")
end

local function Escape(text)
	return (text:gsub("|", "||"))
end

local function Whisper(ctx, target, text)
	InCtx(ctx, CommDKP.SendChat, CommDKP, text, "WHISPER", nil, target)
end

------------------------------------------------
-- Candidate identity (read only: never creates a roster row, AD-86 §5.7)
------------------------------------------------
local function CanonName(sender)
	local PRM = CommDKP.PRM
	if PRM and PRM:IsPRMContext(PRM:GetExecContext()) then
		return PRM.Store.CanonicalName(sender) or sender
	end
	return CommDKP:ResolveRosterName(sender) or CommDKP:NormalizeName(sender) or sender
end

local function RosterRow(name)
	local tbl = CommDKP:GetTable(CommDKP_DKPTable, true)
	if type(tbl) ~= "table" then return nil end
	return CommDKP:Index_FindRowCI(tbl, "player", name)
end

local function GroupClass(name)
	local prefix, count = "party", 4
	if IsInRaid and IsInRaid() then prefix, count = "raid", 40
	elseif CommDKP:IsSelf(name) then
		local _, class = UnitClass("player")
		return class
	end
	for i = 1, count do
		local unit = prefix .. i
		local full = CommDKP:GetUnitFullName(unit)
		if full and not IsSecret(full) and CommDKP:SamePlayer(full, name) then
			local _, class = UnitClass(unit)
			return class
		end
	end
	return nil
end

local function ClassToken(class)
	if not IsSecret(class) and type(class) == "string" and #class <= 12 and class:match("^%u+$") then return class end
	return nil
end

-- The key of name in a map keyed by player name.
local function FindName(map, name)
	if map[name] ~= nil then return name end
	for key in pairs(map) do
		if CommDKP:SamePlayer(key, name) then return key end
	end
	return nil
end

------------------------------------------------
-- §5.5 tiebreak (owner)
------------------------------------------------
-- Non-pass candidates sharing the top vote count (at least 2), sorted; nil when there is no tie.
local function TopSet(s)
	local counts, top = {}, 0
	local guildOnly = not (s.ctx and s.ctx.mode == "PRM")           -- same voters as the window's VoteData
	for voter, cand in pairs(s.votes) do
		local row = s.rows[cand]
		if row and row.r ~= "pass"
			and (CommDKP:IsSelf(voter) or not (guildOnly and CommDKP:IsGuildMember(voter) == false)) then
			counts[cand] = (counts[cand] or 0) + 1
			if counts[cand] > top then top = counts[cand] end
		end
	end
	local set = {}
	for cand, n in pairs(counts) do
		if n == top then set[#set + 1] = cand end
	end
	if #set < 2 then return nil end
	sort(set)
	return set
end

local function SameSet(a, b)
	if not a or not b or #a ~= #b then return false end
	for i = 1, #a do
		if a[i] ~= b[i] then return false end
	end
	return true
end

local captureFrame

local function StopCapture()
	if captureFrame then captureFrame:UnregisterEvent("CHAT_MSG_SYSTEM") end
end

local function ClearRolls(s)
	StopCapture()
	s.tie, s.rolls = nil, {}
	Broadcast(s, { k = "TC" })
end

-- Shown rolls always belong to the current tie.
local function CheckTie(s)
	if s.tie and not SameSet(s.tie.set, TopSet(s)) then ClearRolls(s) end
end

local function TieLine(s)
	local head = LK("LC_TIE_LINE", "Tiebreak: %s.")
	local function Line(parts) return Escape(head:format(concat(parts, ", "))) end
	local parts = {}
	for _, name in ipairs(s.tie.set) do
		local entry = name .. " " .. tostring(s.rolls[name] or "-")
		parts[#parts + 1] = entry
		if #parts > 1 and #Line(parts) > CHAT_MAX then
			parts[#parts] = nil
			RaidLine(s.ctx, Line(parts))
			parts = { entry }
		end
	end
	if #parts > 0 then RaidLine(s.ctx, Line(parts)) end
end

local function StoreRoll(s, name, v)
	s.rolls[name] = v
	Broadcast(s, { k = "T", p = name, v = v })
end

local function OnSystemText(text)
	local s = LC.session
	if not (s and s.tie and s.tie.open) then return end
	if IsSecret(text) or type(text) ~= "string" then return end     -- before any match
	for name, roll, low, high in string.gmatch(text, CommDKP:GetRollPattern()) do
		local v = tonumber(roll)
		if tonumber(low) == 1 and tonumber(high) == 100 and v and v >= 1 and v <= 100 then
			for _, cand in ipairs(s.tie.set) do
				if s.rolls[cand] == nil and CommDKP:SamePlayer(cand, name) then
					StoreRoll(s, cand, v)
					local done = true
					for _, other in ipairs(s.tie.set) do
						if s.rolls[other] == nil then done = false end
					end
					if done then
						StopCapture()
						s.tie.open = false
						TieLine(s)
					end
					LC:Notify()
					return
				end
			end
		end
	end
end

local function StartCapture()
	if not captureFrame then
		captureFrame = CreateFrame("Frame")
		captureFrame:SetScript("OnEvent", function(_, _, text) OnSystemText(text) end)
	end
	captureFrame:RegisterEvent("CHAT_MSG_SYSTEM")
end

local function StartRound(s, set)
	s.rolls = {}
	s.tie = { set = set, open = s.tm == "player" }
	if s.tie.open then
		StartCapture()
		local line = Escape(LK("LC_TIE_CALL", "Tie: %s. /roll 100."):format(concat(set, ", ")))
		if #line > CHAT_MAX then line = Escape(LK("LC_TIE_CALL_SHORT", "Tie. Tied players: /roll 100.")) end
		RaidLine(s.ctx, line)
	else
		for _, name in ipairs(set) do StoreRoll(s, name, random(1, 100)) end
		TieLine(s)
	end
end

-- Owner-only in logic as well as in UI.
local function TieSession()
	local s = LC.session
	if s and s.tb and CommDKP:IsSelf(s.owner) then return s end
	return nil
end

-- tie set (or nil), current round (or nil): drives the Roll / Re-roll / Clear enable rules.
function LC:TieState()
	local s = self.session
	if not s then return nil, nil end
	return TopSet(s), s.tie
end

function LC:TieRoll()
	local s = TieSession()
	if not s or s.tie then return false end
	local set = TopSet(s)
	if not set then return false end
	StartRound(s, set)
	self:Notify()
	return true
end

function LC:TieReroll()
	local s = TieSession()
	if not (s and s.tie) then return false end
	local set = TopSet(s)
	if not set then return false end
	ClearRolls(s)
	StartRound(s, set)
	self:Notify()
	return true
end

function LC:TieClear()
	local s = TieSession()
	if not (s and s.tie) then return false end
	ClearRolls(s)
	self:Notify()
	return true
end

------------------------------------------------
-- §5.3 owner: responses, votes, resync
------------------------------------------------
local function ResponseFrame(row)
	return { k = "R", p = row.name, cl = row.cl, r = row.r, o = row.o, e1 = row.e1, e2 = row.e2, g = row.g }
end

local function AckSelf(name, r, note)
	local ra = LC.raider
	if ra and CommDKP:IsSelf(name) then ra.ack, ra.ackNote, ra.selected = r, note, r end
end

local function HandleResponse(s, sender, msg)
	if s.phase ~= "open" then return false end                      -- Δ84.11: late responses are dropped
	local name = CanonName(sender)
	local roster = RosterRow(name)
	if roster and type(roster.player) == "string" then name = roster.player end
	name = FindName(s.rows, name) or name
	local row = {
		name = name, r = msg.r, o = msg.o, e1 = msg.e1, e2 = msg.e2,
		cl = ClassToken(GroupClass(name)) or ClassToken(roster and roster.class) or "UNKNOWN",
		g = (not roster) and 1 or nil,
	}
	if not Broadcast(s, ResponseFrame(row)) then return false end   -- rejects an unusable name
	s.rows[name] = row
	AckSelf(name, row.r, row.o)
	if row.r == "pass" then                                        -- a passed candidate holds no votes
		for voter, cand in pairs(s.votes) do
			if cand == name then
				s.votes[voter] = nil
				Broadcast(s, { k = "V", w = voter, p = "" })
			end
		end
	end
	CheckTie(s)
	LC:Notify()
	return true
end

-- AD-91 §7.2 (BR-91.22): in Guild mode only a guild member holds a council vote, whatever the role or record says.
-- Community Teams are cross-guild, so the rule does not apply there.
local function MayVote(voter, ctx)
	if not (ctx and ctx.mode == "PRM") and CommDKP:IsGuildMember(voter) ~= true then return false end
	return LC:IsCouncil(voter, ctx)
end

local function HandleVote(s, sender, candidate)
	local voter = CanonName(sender)
	if not (CommDKP:IsSelf(voter) or MayVote(voter, s.ctx)) then
		Trace("lc: vote from %s dropped (not council)", tostring(voter))
		return false
	end
	voter = FindName(s.votes, voter) or voter
	local cand
	if candidate ~= "" then
		cand = FindName(s.rows, candidate)
		if not cand or s.rows[cand].r == "pass" then return false end
	end
	if s.votes[voter] == cand then return true end
	if not Broadcast(s, { k = "V", w = voter, p = cand or "" }) then return false end
	s.votes[voter] = cand
	CheckTie(s)
	LC:Notify()
	return true
end

local function StartFrame(s)
	return { k = "S", i = s.link, n = s.n, t = s.t, tb = s.tb, tm = s.tb and s.tm or nil, o = s.owner,
		q = (s.q or 1) > 1 and s.q or nil }
end

local function Replay(s)
	if s.lastReplay and Now() - s.lastReplay < RESYNC_EVERY then return end
	s.lastReplay = Now()
	Broadcast(s, StartFrame(s))
	for _, row in pairs(s.rows) do Broadcast(s, ResponseFrame(row)) end
	for voter, cand in pairs(s.votes) do Broadcast(s, { k = "V", w = voter, p = cand }) end
	for name, v in pairs(s.rolls) do Broadcast(s, { k = "T", p = name, v = v }) end
	if s.phase == "closed" then Broadcast(s, { k = "C" }) end       -- the late client must not show it open
end

-- comm.lua ProcessBidderData. true = consumed (every frame while a session is open); second value = accepted.
function LC:OnBidder(data, sender)
	local s = self.session
	if not s then return false end
	if data == nil or IsSecret(data) or IsSecret(sender) or type(sender) ~= "string" then return true, false end
	local accepted = InCtx(s.ctx, function()
		local msg, why = LC.DecodeBidder(data)
		if not msg then
			if why == "other" then                                  -- an old client's numeric bid
				local key = (CommDKP:NormalizeName(sender) or sender):lower()
				if not s.warned[key] then
					s.warned[key] = true
					Whisper(s.ctx, sender, LK("LC_WHISPER_BAD",
						"Use: !lc bis, major, minor, os or pass, plus a short note."))
				end
			else
				Trace("lc: bad frame from %s dropped", sender)
			end
			return false
		end
		if msg.c ~= s.cid then return false end
		if msg.k == "LC1" then return HandleResponse(s, sender, msg) end
		if msg.k == "LCV" then return HandleVote(s, sender, msg.p) end
		Replay(s)
		return true
	end)
	return true, accepted == true
end

------------------------------------------------
-- AD-98 §8.2 owner: copy count and winner picks
------------------------------------------------
local function OwnSession()
	local s = LC.session
	if s and CommDKP:IsSelf(s.owner) then return s end
	return nil
end

-- Clamped to max(1, picks)..MultiDrop.LIMIT. A change re-sends S; receivers update only the count.
function LC:SetCopies(n)
	local s = OwnSession()
	local MD = CommDKP.MultiDrop
	n = tonumber(n)
	if not (s and MD and n) then return false end
	n = max(1, #s.picks, min(MD.LIMIT, floor(n)))
	if n ~= s.q then
		s.q = n
		Broadcast(s, StartFrame(s))
		-- a viewer that timed out, or never saw the session, reads S as open
		if s.phase == "closed" then Broadcast(s, { k = "C" }) end
	end
	self:Notify()                                                  -- repaints a rejected typed value too
	return true
end

-- Picks are local to the owner. The same candidate may hold several copies (the Award window asks first).
function LC:AddPick(name)
	local s = OwnSession()
	if not (s and name and s.rows[name] and s.q > 1 and #s.picks < s.q) then return false end
	s.picks[#s.picks + 1] = name
	self:Notify()
	return true
end

function LC:RemovePick(i)
	local s = OwnSession()
	if not (s and s.picks[i]) then return false end
	table.remove(s.picks, i)
	self:Notify()
	return true
end

------------------------------------------------
-- §5.6 whisper fallback (init.lua CHAT_MSG_WHISPER, before the bid dispatch)
------------------------------------------------
local WHISPER_WORDS = { bis = "bis", major = "major", minor = "minor", os = "os", offspec = "os", pass = "pass" }

function LC:OnWhisper(text, sender)
	local s = self.session
	if not s or IsSecret(text) or IsSecret(sender) or type(text) ~= "string" or type(sender) ~= "string" then
		return false
	end
	local cmd = text:match("^!(%a+)%f[%z%s]")
	cmd = cmd and cmd:lower()
	if cmd ~= "lc" and cmd ~= "bid" then return false end

	local word, note = text:match("^!%a+%s+(%a+)%s*(.*)$")
	local r = word and WHISPER_WORDS[word:lower()]
	if not r then
		Whisper(s.ctx, sender, LK("LC_WHISPER_BAD", "Use: !lc bis, major, minor, os or pass, plus a short note."))
		return true
	end
	if s.phase ~= "open" then
		Whisper(s.ctx, sender, LK("LC_LATE", "Too late."))
		return true
	end
	local TI = CommDKP.PRM and CommDKP.PRM.TeamInfo
	note = TI and (TI.Sanitize(note, NOTE_CHARS, NOTE_BYTES)) or ""
	local frame = LC.EncodeResponse(s.cid, r, "-", "", note)
	local _, accepted = self:OnBidder(frame, sender)
	if accepted then
		Whisper(s.ctx, sender, LK("LC_WHISPER_REPLY", "Loot Council: %s. Note: %s.")
			:format(LC.ResponseLabel(r), note ~= "" and note or "-"))
	end
	return true
end

------------------------------------------------
-- §5.3 owner: start, close, end
------------------------------------------------
local ownerTicker

local function StopOwnerTicker()
	if ownerTicker then ownerTicker:Cancel(); ownerTicker = nil end
end

local function TimerRemaining()
	local LD = CommDKP.LootDrop
	local T = LD and LD.Tracker
	if not (T and T.Remaining) then return false end               -- unknown: never close on a missing module
	return true, T.Remaining()
end

function LC:OwnerTick()
	local s = self.session
	if not s then StopOwnerTicker(); return end
	if s.inGroup and not InGroup() then return self:Drop() end
	s.inGroup = s.inGroup or InGroup()
	-- Bidding.lua's timer expiry releases both; the session holds them until Award or Skip (D-86.11).
	core.BidInProgress = true
	if not core.AuctionCtx then core.AuctionCtx = s.ctx end
	if s.phase == "open" then
		local known, left = TimerRemaining()
		if known and left == nil then
			s.phase = "closed"
			if self.raider and self.raider.cid == s.cid then self.raider.phase = "closed" end
			Broadcast(s, { k = "C" })
			self:Notify()
		end
	end
end

local function StartOwnerTicker()
	StopOwnerTicker()
	if C_Timer and C_Timer.NewTicker then
		ownerTicker = C_Timer.NewTicker(OWNER_TICK, function() LC:OwnerTick() end)
	end
end

-- Row position in its Loot Drops section: index, total.
local function SectionPosition(itemKey)
	local LD = CommDKP.LootDrop
	if LD and LD.session and LD.Model and LD.Model.FindPending and itemKey then
		local row, sec = LD.Model.FindPending(LD.session, itemKey)
		if row and sec then
			for i, other in ipairs(sec.rows) do
				if other == row and #sec.rows <= 999 then return i, #sec.rows end
			end
		end
	end
	return 1, 1
end

function LC:Start(link, icon, name)
	local PRM = CommDKP.PRM
	local ctx = PRM and PRM:GetActiveContext() or nil
	if not CommDKP:CanManage("bid.run", nil, ctx) then
		CommDKP:Print(LK("NOPERMISSION", "You do not have permission to access that feature."))
		return false
	end
	local LD = CommDKP.LootDrop
	if self.session or core.BidInProgress == true or (LD and LD.Busy and LD.Busy()) then
		CommDKP:Print(LK("MODELOCKED", "Finish the running auction/timer before switching modes."))
		return false
	end
	local me = Me()
	if not me or IsSecret(link) or type(link) ~= "string" or not link:find("item:", 1, true) then return false end
	icon = icon or DEFAULT_ICON

	return InCtx(ctx, function()
		local modes, R = core.DB.modes, CommDKP.RollRules
		local itemKey = ItemKey(link)
		local n, t = SectionPosition(itemKey)
		local found = CommDKP.MultiDrop and CommDKP.MultiDrop.Detect(link) or 1
		local s = {
			cid = LC.Cid(itemKey), link = link, itemKey = itemKey, icon = icon, name = name, ctx = ctx, owner = me,
			phase = "open", n = n, t = t, rows = {}, votes = {}, rolls = {}, tie = nil, warned = {},
			tb = R.LCTiebreak(modes), tm = R.LCTiebreakMethod(modes), inGroup = InGroup(),
			q = found, found = found, picks = {},
		}
		core.AuctionCtx = ctx
		core.BidInProgress = true
		self.session, self.view = s, nil
		self.raider = { cid = s.cid, link = link, icon = icon, ctx = ctx, owner = me, phase = "open" }

		local seconds = (core.DB.DKPBonus and tonumber(core.DB.DKPBonus.BidTimer)) or 30
		CommDKP:BroadcastBidTimer(seconds, link, icon)
		CommDKP.Sync:SendData("CommDKPCommand", "BidInfo#" .. link .. "#0#" .. tostring(icon) .. "#0###C")
		Broadcast(s, StartFrame(s))
		StartOwnerTicker()

		Open("ShowResponse")
		Open("ShowVoting")                                          -- last: the council window takes focus
		self:Notify()
		return true
	end) == true
end

-- Releases the auction: timer bar, context, capture and the session itself.
local function Release(s)
	StopCapture()
	StopOwnerTicker()
	core.BidInProgress = false
	InCtx(s.ctx, CommDKP.BroadcastStopBidTimer, CommDKP)
	core.AuctionCtx = nil
	LC.session = nil
	if LC.raider and LC.raider.cid == s.cid then LC.raider.phase = "ended" end
end

local function End(result, winner, lcr)
	local s = LC.session
	if not (s and CommDKP:IsSelf(s.owner)) then return false end
	Release(s)
	Broadcast(s, { k = "X", s = result, w = winner, r = lcr })
	LC:Notify()
	return true
end

-- The owner left the group: nobody is left to tell (council views time out).
function LC:Drop()
	local s = self.session
	if not s then return false end
	Release(s)
	self:Notify()
	return true
end

-- Called by the award path once the loot row is committed.
function LC:FinishAward(winner, lcr)
	return End("award", winner, lcr)
end

function LC:SkipItem()
	local s = self.session
	if not s then return false end
	local LD = CommDKP.LootDrop
	local row = LD and LD.session and LD.Model and LD.Model.ActiveRow(LD.session)
	if row and row.itemKey ~= s.itemKey then row = nil end
	if not End("skip") then return false end
	if row and LD.Window and LD.Window.OnSkip then
		local ok, err = pcall(LD.Window.OnSkip, row)
		if not ok and geterrorhandler then geterrorhandler()(err) end
	end
	return true
end

------------------------------------------------
-- §5.3 raider and council actions
------------------------------------------------
-- Equipped tokens are read now, at click time. The ack arrives with the owner's R frame (Δ84.12).
function LC:Respond(r, note)
	local ra = self.raider
	if not (ra and ra.cid and ra.phase == "open" and not ra.timedOut and LC.RESPONSES[r]) then return false end
	local slots = LC.EquipSlots(ra.link)
	local e1 = slots[1] and LC.Token(slots[1].slot) or "-"
	local e2 = slots[2] and LC.Token(slots[2].slot) or ""
	local text = LC.EncodeResponse(ra.cid, r, e1, e2, note)
	if not text then return false end
	ra.selected, ra.note = r, note
	SendBidder(ra.ctx, text)
	self:Notify()
	return true
end

-- candidate "" or nil clears my vote.
function LC:Vote(candidate)
	candidate = candidate or ""
	local me = Me()
	if not me then return false end
	local s = self.session
	if s then
		return InCtx(s.ctx, HandleVote, s, me, candidate) == true
	end
	local v = self.view
	if not (v and v.phase ~= "ended" and not v.timedOut) then return false end
	local text = LC.EncodeVote(v.cid, candidate)
	if not text then return false end
	SendBidder(v.ctx, text)
	return true
end

-- LCQ for the current view, or for a session I only know by the cid of a later frame (after /reload).
function LC:RequestSync()
	if self.session then return false end
	local v = self.view
	local cid, ctx = v and v.cid, v and v.ctx
	if self.unknown then cid, ctx = self.unknown.cid, self.unknown.ctx end
	if not cid or (self.lastSync and Now() - self.lastSync < RESYNC_EVERY) then return false end
	local text = LC.EncodeResync(cid)
	if not text then return false end
	self.lastSync = Now()
	SendBidder(ctx, text)
	return true
end

------------------------------------------------
-- §5.3.2 / §9 receive (never the owner)
------------------------------------------------
local viewTicker

local function StopViewTicker()
	if viewTicker then viewTicker:Cancel(); viewTicker = nil end
end

function LC:ViewTick()
	local v = self.view
	if not v or v.phase == "ended" or v.timedOut then StopViewTicker(); return end
	-- a running bid timer proves the session is alive even while nobody answers
	if core.BiddingInProgress == true or Now() - v.last < VIEW_TIMEOUT then return end
	v.timedOut, v.phase = true, "closed"
	if self.raider and self.raider.cid == v.cid then self.raider.timedOut, self.raider.phase = true, "closed" end
	StopViewTicker()
	self:Notify()
end

local function StartViewTicker()
	if not viewTicker and C_Timer and C_Timer.NewTicker then
		viewTicker = C_Timer.NewTicker(VIEW_TICK, function() LC:ViewTick() end)
	end
end

-- BidInfo with the "C" marker. The Bid window is neither created nor toggled.
function LC:OnBidInfo(link, icon, sender)
	if self.session or IsSecret(link) or type(link) ~= "string" then return end
	local ctx = ExecContext()
	if core.BidInterface then core.BidInterface.cdkpCtx = ctx end
	local ra = self.raider
	if ra and ra.cid and not ra.fromBidInfo and ra.phase == "open" and ItemKey(ra.link) == ItemKey(link) then
		ra.link, ra.icon, ra.fromBidInfo = link, icon, true         -- the S frame came first
	else
		self.raider = { link = link, icon = icon, ctx = ctx, owner = sender, phase = "open", fromBidInfo = true }
	end
	Open("ShowResponse")
	self:Notify()
end

local function OnStart(d, from, team)
	if not CommDKP:SamePlayer(from, d.o) then Trace("lc: S from %s naming another owner dropped", from); return end
	local v = LC.view
	if v and v.cid == d.c then                                      -- resync replay: keep what is already here
		if not CommDKP:SamePlayer(from, v.o) or v.phase == "ended" then return end
		v.last = Now()
		v.q = d.q or 1
		if v.timedOut then v.timedOut, v.phase = nil, "open"; StartViewTicker() end
		return true
	end
	local ctx = ExecContext()
	v = {
		cid = d.c, link = d.i, itemKey = ItemKey(d.i), ctx = ctx, o = d.o, owner = d.o, phase = "open", n = d.n,
		t = d.t, tb = d.tb, tm = d.tm, q = d.q or 1, team = team, rows = {}, votes = {}, rolls = {}, last = Now(),
	}
	LC.view, LC.unknown = v, nil
	local ra = LC.raider
	if ra and ((ra.cid == nil and ItemKey(ra.link) == v.itemKey) or ra.cid == d.c) then
		ra.cid, ra.owner, ra.timedOut = d.c, d.o, nil
	else
		LC.raider = { cid = d.c, link = d.i, ctx = ctx, owner = d.o, phase = "open" }
	end
	v.icon = LC.raider.icon
	StartViewTicker()
	if LC:IsCouncil(Me(), ctx, team) then Open("ShowVoting") end
	return true
end

local APPLY = {
	R = function(v, d)
		v.rows[d.p] = { name = d.p, cl = d.cl, r = d.r, o = d.o, e1 = d.e1, e2 = d.e2, g = d.g }
		if LC.raider and LC.raider.cid == v.cid then AckSelf(d.p, d.r, d.o) end
	end,
	V = function(v, d) v.votes[d.w] = d.p ~= "" and d.p or nil end,
	T = function(v, d) v.rolls[d.p] = d.v end,
	TC = function(v) v.rolls = {} end,
	C = function(v)
		v.phase = "closed"
		if LC.raider and LC.raider.cid == v.cid then LC.raider.phase = "closed" end
	end,
	X = function(v, d)
		v.phase, v.result = "ended", { s = d.s, w = d.w, r = d.r }
		if LC.raider and LC.raider.cid == v.cid then LC.raider.phase = "ended" end
		StopViewTicker()
	end,
}

-- The sender's Guild team index, as the string GuildIdx() would give; anything else is ignored.
local function TeamIdx(team)
	if IsSecret(team) or (type(team) ~= "string" and type(team) ~= "number") then return nil end
	team = tostring(team)
	return team:match("^%d%d?%d?$") and team or nil
end

-- comm.lua (Guild) and the PRM live code LC. The sender is already officer-gated.
function LC:OnState(data, from, team)
	if self.session or IsSecret(from) or type(from) ~= "string" or CommDKP:IsSelf(from) then return false end
	local d, why = LC.CheckState(data)
	if not d then Trace("lc: state frame from %s dropped (%s)", from, tostring(why)); return false end
	team = TeamIdx(team)
	if d.k == "S" then
		if not OnStart(d, from, team) then return false end
		self:Notify()
		return true
	end
	local v = self.view
	if not v or v.cid ~= d.c then
		-- joined late: a council client asks the owner for this cid; later frames retry (RequestSync throttles)
		if d.k ~= "X" and self:IsCouncil(Me(), nil, team) then
			if not (self.unknown and self.unknown.cid == d.c) then
				self.unknown = { cid = d.c, ctx = ExecContext() }
				self.lastSync = nil
			end
			self:RequestSync()
		end
		return false
	end
	if not CommDKP:SamePlayer(from, v.o) then Trace("lc: %s from %s is not the owner; dropped", d.k, from); return false end
	if v.phase == "ended" then return false end
	v.last = Now()
	if v.timedOut then                                              -- the owner is still there
		v.timedOut, v.phase = nil, "closed"
		if self.raider and self.raider.cid == v.cid then self.raider.timedOut = nil end
		StartViewTicker()
	end
	APPLY[d.k](v, d)
	self:Notify()
	return true
end

------------------------------------------------
-- §9 Community Teams live code (Shell checks the active team and that the sender is a current officer)
------------------------------------------------
local PRM = CommDKP.PRM
if PRM and PRM.Shell and PRM.Shell.LIVE then
	PRM.Shell.LIVE.LC = {
		function(x) return not IsSecret(x) and type(x) == "table" end,
		function(obj, from) LC:OnState(obj.Data, from) end,
	}
end
