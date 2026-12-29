--[[
	Bid router (AD-87, CDKP-085 chunk 87B): the only copy of the mode and role routing that reopens a loot window,
	shared by /dkp bid, the timer bar Bid button and the minimap menu, which also gets the officers' Zero Sum Bank
	row (AD-88). View-only: no frames, events, sends or
	SavedVariables writes of its own. Every other module is looked up at call time.
	Load order: after Modules/LootCouncil/VotingUI.lua, before Modules/exportDKP.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L

local ipairs = ipairs

local BR = {}
CommDKP.BidRouter = BR

-- AD-87 §2.1: predicates

local function TimerRunning()                      -- bar shown AND ticking (Tracker is the single source)
	local T = CommDKP.LootDrop and CommDKP.LootDrop.Tracker
	return (T and T.Remaining and T.Remaining() ~= nil) and true or false
end

function BR.CouncilLive()
	local LC = CommDKP.LootCouncil
	if not LC then return false end
	if LC.session then return true end             -- I own it
	local ra = LC.raider
	if not ra or ra.phase == "ended" or ra.timedOut then return false end
	local timer = TimerRunning()
	if ra.cid == nil and not timer then return false end          -- BidInfo without its S frame: live only while the bar runs
	local BA = CommDKP.BidAck
	if BA and BA.auction and (timer or core.BidInProgress) then return false end   -- D-87.5
	return true
end

local function CanVote()
	local LC = CommDKP.LootCouncil
	if not BR.CouncilLive() then return false end
	if LC.session then return true end
	local v = LC.view
	return (v and v.phase ~= "ended" and not v.timedOut and LC:IsCouncil(nil, v.ctx, v.team)) and true or false
end

local function AuctionLoaded()                     -- never in Loot Council mode (BR-85.1)
	return not CommDKP.RollRules.IsLootCouncil(core.DB.modes)
		and CommDKP.HasLoadedBidItem ~= nil and CommDKP:HasLoadedBidItem()
end

local function CanOpenBank()                       -- AD-88: officers of the viewed context, Zero Sum only
	return core.DB.modes.mode == "Zero Sum" and CommDKP:CanManage("loot.award") == true
end

-- AD-91 §7.5: Guest Teams

local function Foreign(ctx)
	local PRM = CommDKP.PRM
	return (PRM and PRM.IsForeign and ctx and ctx.mode == "PRM" and PRM.IsForeign(ctx.teamId)) and true or false
end

-- While a timer or council item is live, routing reads modes and roles from that auction's context: the
-- council item's own, else the bid window's. Idle keeps the player's own context (Q-91.12).
local function InLive(fn, ...)
	local LC, live = CommDKP.LootCouncil, BR.CouncilLive()
	local ra = live and not LC.session and LC.raider
	if ra and Foreign(ra.ctx) and CommDKP.PRM:ValidateContext(ra.ctx) then return CommDKP.PRM:WithContext(ra.ctx, fn, ...) end
	if (live or TimerRunning()) and CommDKP.InAuctionCtx then return CommDKP:InAuctionCtx(fn, ...) end
	return fn(...)
end

local function InGuestCtx()                        -- routing is running under, or idle on, a Guest Team
	local PRM = CommDKP.PRM
	return PRM ~= nil and PRM.GetExecContext ~= nil and Foreign(PRM:GetExecContext())
end

-- AD-87 §2.2: routing

-- "council" | "response" | "auction" | "bid" | "idle" | nil (nothing to bid on)
local function Resolve(fromTimer)
	if BR.CouncilLive() then
		if fromTimer then return "response" end                   -- AC-85.7, owner included
		local LC = CommDKP.LootCouncil
		if LC.session then return "council" end
		return (LC.raider.phase == "closed" and CanVote()) and "council" or "response"
	end
	if fromTimer then return "bid" end
	local timer = TimerRunning()
	if AuctionLoaded() and (core.BidInProgress or not timer) then return "auction" end
	if timer then return "bid" end
	if InGuestCtx() or CommDKP.RollRules.IsNonDKP(core.DB.modes) then return nil end   -- AD-91: no idle window for a guest
	return "idle"
end

-- AD-87 §2.3: actions and menu rows

local function OpenBid()
	local bi = core.BidInterface
	if not (bi and bi:IsShown()) then
		local done = false
		local function go() CommDKP:BidInterface_Toggle(); done = true end
		local PRM, ctx = CommDKP.PRM, bi and bi.cdkpCtx
		if TimerRunning() and PRM and ctx then PRM:WithContext(ctx, go) else go() end   -- paint with the auction's own modes (§2.4)
		if not done then go() end                                 -- the team is gone: fall back to the viewed context
		bi = core.BidInterface
	end
	if bi and bi:IsShown() then CommDKP:FocusWindow(bi) end
end

local ACTIONS = {
	council  = function() CommDKP.LootCouncil:ShowVoting() end,
	response = function() CommDKP.LootCouncil:ShowResponse() end,
	auction  = function() CommDKP:ShowLoadedBidWindow() end,
	bid      = OpenBid,
	zsbank   = function() CommDKP:ZeroSumBank_Open() end,
	idle     = function()                                         -- moved from init.lua
		if core.IsOfficer and core.BidAuctioneer then CommDKP:ToggleBidWindow() else OpenBid() end
	end,
}

local function Go(id)
	if id then ACTIONS[id]() else CommDKP:PrintAlways(L.BID_NOTHING or "Nothing to bid on.") end
end

function BR:Open() InLive(function() Go(Resolve(false)) end) end
function BR:OpenFromTimer() InLive(function() Go(Resolve(true)) end) end

-- Fixed order, only useful rows. Pure: no frames, prints, sends or writes (the minimap menu model calls it).
local function Rows()
	local guest = InGuestCtx()                                     -- AD-91: never an officer row for a guest
	local rows = {}
	local live = BR.CouncilLive()
	if TimerRunning() and not live then
		local bi = core.BidInterface
		local p1 = (bi and bi.cdkpPlus1) or core.AuctionPlus1          -- the auction's marker, not the viewed mode
		rows[#rows + 1] = { id = "bid", text = p1 and (L.MENU_ROLL or "Roll Window") or (L.MENU_BID or "Bid Window") }
	end
	if not guest and AuctionLoaded() then rows[#rows + 1] = { id = "auction", text = L.MENU_AUCTION or "Auction Window" } end
	if live then rows[#rows + 1] = { id = "response", text = L.LC_RESP_TITLE or "Loot Response" } end
	if not guest and CanVote() then rows[#rows + 1] = { id = "council", text = L.LC_VOTE_TITLE or "Council Voting" } end
	if not guest and CanOpenBank() then rows[#rows + 1] = { id = "zsbank", text = L.ZEROSUMBANK or "Zero Sum Bank" } end
	return rows
end

local function RunRow(id)                                          -- re-checked: the menu may be stale
	for _, row in ipairs(Rows()) do
		if row.id == id then return Go(id) end
	end
	if id ~= "zsbank" then Go(nil) end                        -- AD-88 D-88.6: a stale bank row is a silent no-op
end

function BR:Rows() return InLive(Rows) end
function BR:RunRow(id) InLive(RunRow, id) end
