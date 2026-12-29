--[[
	Guild Guest Pass, live raid bridge on the guest side (AD-91 §7.3, §7.4, CDKP-091 chunk 91-20).
	The Master Looter runs one normal Guild Mode auction. A guest decodes the same raid packets under the
	Guest Team's context, so nothing here reads or writes the guest's own guild data, officer state or modes.
	Handle returns false for anything that is not a verified host frame, which leaves the shipped path untouched.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local PRM = CommDKP.PRM
local Guest = CommDKP.Guest
local Store = Guest.Store

Guest.Live = Guest.Live or {}
local Live = Guest.Live

local BIDDER = "CommDKPBidder"

local auctioneer = {}       -- gid -> the officer whose auction this character last heard (session only)

local function Secret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

-- The readable guild of a group unit with that name, or nil.
local function UnitGuild(name)
	if not (IsInGroup and IsInGroup()) then return nil end
	local raid = IsInRaid()
	for i = 1, raid and 40 or 4 do
		local unit = (raid and "raid" or "party") .. i
		local ok, unitName = pcall(CommDKP.GetUnitFullName, CommDKP, unit)
		if ok and type(unitName) == "string" and not Secret(unitName) and CommDKP:SamePlayer(unitName, name) then
			local g = GetGuildInfo(unit)
			if type(g) == "string" and not Secret(g) and g ~= "" then return g end
			return nil
		end
	end
	return nil
end

local function Pinned(pass, name)
	local n = PRM.Store.CanonicalName(name)
	return n ~= nil and type(pass.pin) == "table" and pass.pin[n] == true
end

-- A host officer is never a member of my own guild. An unread roster counts as "may be".
local function Outsider(sender)
	return type(sender) == "string" and not Secret(sender) and not CommDKP:IsSelf(sender)
		and CommDKP:IsGuildMember(sender) == false
end

local function Index(v)
	if (type(v) ~= "string" and type(v) ~= "number") or Secret(v) then return nil end
	return tostring(v)
end

-- The newest complete copy among this character's Passes that match(pass, rec) accepts, plus the match count.
local function Best(match)
	local c = Store:Char()
	local gid, asOf, n = nil, nil, 0
	for _, id in ipairs(Store:ListHeld()) do
		local rec = Store:GetTeam(id)
		if match(c.pass[id], rec) then
			n = n + 1
			if not gid or (rec.asOf or 0) > asOf then gid, asOf = id, rec.asOf or 0 end
		end
	end
	return gid, n
end

------------------------------------------------
-- §7.3 receive
------------------------------------------------
local function Ignore() end

local function Command(obj, sender, _, gid)
	if type(obj.Data) ~= "string" then return end
	auctioneer[gid] = sender
	CommDKP:CommandReceived(obj, sender)
end

local ACTIONS = {
	CommDKPCommand = Command,
	CommDKPBidShare = function(obj) CommDKP:BidShareReceived(obj) end,
	CommDKPBossLoot = function(obj)
		if type(obj.Data) == "table" then CommDKP:BossLootReceived(obj) end
	end,
	CommDKPBCastMsg = function(obj)
		if type(obj.Data) == "string" then CommDKP:Print(obj.Data) end
	end,
	-- BidAck:OnLegacy refuses a team context, so the guild cid is renamed and applied directly
	CommDKPBidAck = function(obj, sender, dist, gid)
		if dist ~= "WHISPER" or type(obj.Data) ~= "table" or obj.Data.c ~= "g" or not CommDKP.BidAck then return end
		local x = {}
		for k, v in pairs(obj.Data) do x[k] = v end
		x.c = gid
		CommDKP.BidAck:Apply(x, sender, "guest")
	end,
	-- only session start, close, end and my own response reach storage: never others' responses, votes or ties
	CommDKPLCouncil = function(obj, sender, _, gid)
		local LC = CommDKP.LootCouncil
		if not (LC and LC.OnState and LC.CheckState) then return end
		local d = LC.CheckState(obj.Data)
		if not d then return end
		if d.k == "R" then
			if not CommDKP:SamePlayer(d.p, CommDKP:GetPlayerName()) then return end
		elseif d.k ~= "S" and d.k ~= "C" and d.k ~= "X" then
			return
		end
		if d.k == "S" then auctioneer[gid] = sender end
		LC:OnState(obj.Data, sender, obj.CurrentTeam)
	end,
	-- these change settings or the selected team
	CommDKPRaidTime = Ignore,
	CommDKPZSumBank = Ignore,
	CommDKPStand = Ignore,
	CDKPWhitelist = Ignore,
}

-- The Guest Team a host officer's frame belongs to, or nil.
local function Resolve(idx, sender)
	if not Outsider(sender) or not CommDKP:IsPlayerInGroup(sender) then return nil end
	local guild = UnitGuild(sender)
	return (Best(function(pass, rec)
		-- a readable guild decides between hosts and rejects an officer who has left (§5.4 negative check)
		return rec.idx == idx and Pinned(pass, sender) and (guild == nil or guild == rec.guild)
	end))
end

-- True when the frame is consumed: it came from a host officer of a Guest Team this character holds.
function Live:Handle(prefix, obj, sender, distribution)
	local action = ACTIONS[prefix]
	if not action or type(obj) ~= "table" then return false end
	local idx = Index(obj.CurrentTeam)
	if not idx or #Store:ListHeld() == 0 then return false end
	local gid = Resolve(idx, sender)
	if not gid then return false end

	local ran = false
	local ok, err = pcall(PRM.WithContext, PRM, PRM:TeamContext(gid), function()
		ran = true
		action(obj, sender, distribution, gid)
	end)
	if not ok then geterrorhandler()(err) end
	if not (ok and ran) and Guest.Pull then Guest.Pull:MarkMissed(gid) end   -- fetched again after combat
	return true
end

-- A Loot Drops announcement's context id. "g" / nil from a host announcer becomes the Guest Team id; t = the
-- sender's team index (nil from older senders: used only when exactly one Guest Team matches). Else x as sent.
function Live:MapCid(sender, x, t)
	if (x ~= nil and x ~= "g") or not Outsider(sender) or #Store:ListHeld() == 0 then return x end
	local idx = t ~= nil and Index(t) or nil
	if t ~= nil and not idx then return x end
	local guild = UnitGuild(sender)
	local gid, n = Best(function(pass, rec)
		if idx and rec.idx ~= idx then return false end
		if guild then return guild == rec.guild end
		return Pinned(pass, sender)
	end)
	if not gid or (not idx and n ~= 1) then return x end
	return gid
end

------------------------------------------------
-- §7.4 send
------------------------------------------------
local function Reachable(gid, pass)
	if auctioneer[gid] then return CommDKP:IsPlayerInGroup(auctioneer[gid]) end
	for name in pairs(pass.pin or {}) do
		if CommDKP:IsPlayerInGroup(name) then return true end
	end
	return false
end

-- A guest's bid or council answer: the legacy envelope for the host's team index, RAID / PARTY only.
-- true if it was sent (or queued by CommGate).
function Live:SendBidder(ctx, msg)
	local gid = type(ctx) == "table" and ctx.teamId or nil
	if not gid or type(msg) ~= "string" or not Store:Held(gid) then return false end
	local rec, pass = Store:GetTeam(gid), Store:Char().pass[gid]

	-- bids are refused during an encounter; only council messages are queued by CommGate
	local locked = CommDKP:IsMessagingRestricted()
	local council = msg:sub(1, 2) == "LC"
	if locked and not council then
		CommDKP:Print(L["BIDDINGLOCKED"])
		return false
	end
	local channel = CommDKP:GetGroupCommChannel(false)
	if not channel or not Reachable(gid, pass) then
		CommDKP:Print(L["GUEST_NOT_SENT"])
		return false
	end
	local packet = CommDKP.Sync:SerializeTableToString({ CurrentTeam = rec.idx, TargetTeam = rec.idx, Data = msg,
		Prefix = BIDDER })
	if not packet then return false end
	CommDKP.Sync:SendCommMessage(BIDDER, packet, channel)
	if locked and msg:sub(1, 3) ~= "LCQ" then CommDKP:Print(L["GUEST_MSG_DEFERRED"]) end
	return true
end

-- AD-91 §4.2: the one send a foreign context has (Ops:AdaptSend calls it, so PRM code never names this module)
PRM.ForeignSend = function(gid, prefix, data)
	if prefix ~= BIDDER then return end
	return Live:SendBidder(PRM:TeamContext(gid), data)
end
