-- LootDrop/Tracker.lua: auction, award & disenchant tracking + session lifetime (AD-48 §5, CDKP-044 chunk 48E).
-- Display-only: reads CommDKP_Loot / CommDKP_MinBids / CommDKP.BidTimer and writes ONLY LD.session. Legacy files are not edited:
-- post-wraps on CommDKP:StartBidTimer / LootHistory_Update / RefreshPriceTable call the original first and return its results unchanged.
-- Window/Filter/Chat are resolved at call time through CommDKP.LootDrop. Load order: after Modules/LootDrop/Announce.lua.
local _, core = ...
local CommDKP = core.CommDKP

local LD = CommDKP.LootDrop or {}
CommDKP.LootDrop = LD
local Model = LD.Model
LD.session = LD.session or (Model and Model.New and Model.New()) or nil

local Tracker = LD.Tracker or {}
LD.Tracker = Tracker

local pcall, type, pairs, ipairs, tonumber, tostring = pcall, type, pairs, ipairs, tonumber, tostring
local min = math.min

local function IsSecret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end
local function Now() return (GetTime and GetTime()) or 0 end

-- Errors in LootDrop work never interrupt the wrapped original (§5).
local function Safe(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok and geterrorhandler then pcall(geterrorhandler(), err) end
	return ok
end

-- M-48.2: last LD.Busy() value painted, so an external auction (BidInProgress/BiddingInProgress) repaints the buttons.
local paintedBusy = nil
local function CurrentBusy()
	if type(LD.Busy) ~= "function" then return nil end
	local ok, b = pcall(LD.Busy)
	if not ok then return nil end
	return b and true or false
end

local function RefreshWindow()
	local W = LD.Window
	paintedBusy = CurrentBusy()
	if W and W.Refresh then pcall(W.Refresh, W) end
end

local function HasLocalTest(s)
	for _, sec in ipairs(s.sections) do if sec.localTest then return true end end
	return false
end

-- True while some row (fixtures included, R-48.7) can still change state, or a bid is in progress (busy poll).
local function NeedsTicker(s)
	if CurrentBusy() == true then return true end
	for _, sec in ipairs(s.sections) do
		for _, row in ipairs(sec.rows) do
			if not LD.RESOLVED[row.state] then return true end
		end
	end
	return false
end

------------------------------------------------
-- 5.2 Award reconciliation (Guild table or the active team table)
------------------------------------------------
-- DB may not exist yet (login ordering) and GetTable may fail on a half-initialised context: treat both as "no table".
local function LootTable()
	if not core.DB then return nil end
	local ok, t = pcall(CommDKP.GetTable, CommDKP, CommDKP_Loot, true)
	return ok and type(t) == "table" and t or nil
end

local function SafeTable(sv)
	if not core.DB then return nil end
	local ok, t = pcall(CommDKP.GetTable, CommDKP, sv, true)
	return ok and type(t) == "table" and t or nil
end

-- Pre-session history never resolves rows: every index in the top 25 is marked seen without matching.
local function Seed(s, loot)
	loot = loot or LootTable()
	s.seenLoot = {}
	s.seeded = loot
	if loot then
		for i = 1, min(#loot, 25) do
			local e = loot[i]
			if type(e) == "table" and e.index ~= nil then s.seenLoot[e.index] = true end
		end
	end
end

local function EnsureSeeded(s)
	local loot = LootTable()
	if s.seeded ~= loot then Seed(s, loot) end
	return loot
end

local function ClassOf(player)
	if type(player) ~= "string" then return nil end
	local dkp = SafeTable(CommDKP_DKPTable)
	if not dkp then return nil end
	local found = CommDKP:Table_Search(dkp, player, "player")
	if type(found) == "table" and found[1] then
		local idx = found[1][1]
		local entry = type(idx) == "number" and dkp[idx] or nil
		return entry and entry.class or nil
	end
	return nil
end

function Tracker.Reconcile()
	local s = LD.session
	if not s then return end
	local loot = EnsureSeeded(s)
	local changed = false
	if loot then
		for i = 1, min(#loot, 25) do
			local e = loot[i]
			if type(e) == "table" and e.index ~= nil and not s.seenLoot[e.index] and e.reassigned ~= true then
				s.seenLoot[e.index] = true
				local link = e.loot
				if type(link) == "string" and not IsSecret(link) then
					local key = link:match("|Hitem:(%d+)")
					if key and Model.OnAward(s, key, e.player, e.cost, ClassOf(e.player)) then changed = true end
				end
			elseif type(e) == "table" and e.index ~= nil then
				s.seenLoot[e.index] = true
			end
		end
	end
	-- 5.3 Disenchants: the per-item counter rising above the value captured at bid start
	local minBids = SafeTable(CommDKP_MinBids)
	if minBids then
		for _, sec in ipairs(s.sections) do
			for _, row in ipairs(sec.rows) do
				if (row.state == LD.STATES.ACTIVE or row.state == LD.STATES.NOBIDS) and row.itemKey then
					local cur = tonumber((minBids[row.itemKey] or minBids[tonumber(row.itemKey)] or {}).disenchants) or 0
					if cur > (row.deBase or 0) and Model.OnDisenchant(s, row.itemKey) then changed = true end
				end
			end
		end
	end
	if changed then RefreshWindow() end
	return changed
end

------------------------------------------------
-- 5.4 Timer (single source = CommDKP.BidTimer) and ticker
------------------------------------------------
local function TimerRunning()
	local t = CommDKP.BidTimer
	return t ~= nil and t:IsShown() == true and t:GetScript("OnUpdate") ~= nil
end

-- Seconds left on the bid timer bar (extensions included), or nil when it is not running.
function Tracker.Remaining()
	local t = CommDKP.BidTimer
	if not t or not TimerRunning() then return nil end
	local _, mx = t:GetMinMaxValues()
	local v = t:GetValue()
	if type(mx) ~= "number" or type(v) ~= "number" then return nil end
	return mx - v
end

local ticker, tickN = nil, 0

function Tracker.Tick()
	local s = LD.session
	if not s then return end
	local rev = s.rev
	local active = Model.ActiveRow(s)
	if active and active.phase == "open" and not TimerRunning() then
		Model.OnBidEnd(s, Now())
	end
	tickN = tickN + 1
	if tickN % 5 == 0 then
		Tracker.Reconcile()
		Model.Tick(s, Now())
	end
	local W = LD.Window
	local busy = CurrentBusy()
	if paintedBusy == nil then paintedBusy = busy end
	if s.rev ~= rev or (paintedBusy ~= nil and busy ~= nil and busy ~= paintedBusy) then
		RefreshWindow()
	elseif W and W.UpdateTimer then
		pcall(W.UpdateTimer, W, Tracker.Remaining())
	end
	if not NeedsTicker(s) then Tracker.StopTicker() end
end

function Tracker.StartTicker()
	if ticker or not (C_Timer and C_Timer.NewTicker) then return end
	tickN = 0
	ticker = C_Timer.NewTicker(0.2, function() Safe(Tracker.Tick) end)
end

function Tracker.StopTicker()
	if ticker then ticker:Cancel(); ticker = nil end
end

function Tracker.HasTicker() return ticker ~= nil end

------------------------------------------------
-- 5.1 Bid start
------------------------------------------------
function Tracker.OnBidStart(title)
	local s = LD.session
	if not s or type(title) ~= "string" or IsSecret(title) then return end
	local key = title:match("|Hitem:(%d+)")
	if not key then return end
	local deBase = 0
	local minBids = SafeTable(CommDKP_MinBids)
	if minBids then
		deBase = tonumber((minBids[key] or minBids[tonumber(key)] or {}).disenchants) or 0
	end
	Model.OnBidStart(s, key, Now(), deBase)
	Tracker.StartTicker()                                    -- R-48.7: always, even for an unlisted/external auction (busy poll)
	RefreshWindow()
end

------------------------------------------------
-- 5.6 Session lifetime (G1-b, A-7)
------------------------------------------------
function Tracker.OnRosterUpdate()
	local s = LD.session
	if not s or IsInGroup() then return end
	if #s.sections == 0 and not (LD.Chat and LD.Chat.fifo and #LD.Chat.fifo > 0) then return end
	Model.Reset(s, true)                                     -- fixtures from /dkp loottest survive (A-7)
	Seed(s)
	if not NeedsTicker(s) then Tracker.StopTicker() end
	if LD.Filter and LD.Filter.Clear then pcall(LD.Filter.Clear) end
	if LD.Chat and LD.Chat.Clear then pcall(LD.Chat.Clear, LD.Chat) end
	local W = LD.Window
	if W and W.Hide and not HasLocalTest(s) then pcall(W.Hide, W) end
	RefreshWindow()
end

------------------------------------------------
-- Install (idempotent, once from PLAYER_LOGIN)
------------------------------------------------
local function PostWrap(owner, name, after)
	local orig = owner[name]
	if type(orig) ~= "function" then return end
	owner[name] = function(...)
		local a, b, c, d = orig(...)
		Safe(after, ...)
		return a, b, c, d
	end
end

function Tracker:Install()
	if Tracker.installed then return end
	Tracker.installed = true
	-- start bid (auctioneer local; Guild receivers via CommandReceived and Team receivers via PRM CMD both end in StartBidTimer)
	PostWrap(CommDKP, "StartBidTimer", function(_, _, title) Tracker.OnBidStart(title) end)
	-- latency-only award/disenchant triggers (the ticker is the guarantee)
	PostWrap(CommDKP, "LootHistory_Update", function() Tracker.Reconcile() end)
	PostWrap(CommDKP, "RefreshPriceTable", function() Tracker.Reconcile() end)
	-- a new section: seed first (so earlier awards stay history) and wake the ticker
	local origAdd = Model.AddSection
	Model.AddSection = function(sess, ...)
		if sess == LD.session then Safe(EnsureSeeded, sess) end
		local sec = origAdd(sess, ...)
		if sec and sess == LD.session then Tracker.StartTicker() end
		return sec
	end
end

if type(CreateFrame) == "function" then
	local f = CreateFrame("Frame")
	Tracker.frame = f
	f:RegisterEvent("PLAYER_LOGIN")
	f:RegisterEvent("GROUP_ROSTER_UPDATE")
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGIN" then
			Safe(Tracker.Install, Tracker)
		elseif event == "GROUP_ROSTER_UPDATE" then
			Safe(Tracker.OnRosterUpdate)
		end
	end)
end
