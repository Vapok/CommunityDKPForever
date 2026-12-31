--[[
	CDKP-097 (AD-96): reliable `!dkp` whispers. Parses the request, decides who answers, and queues whisper requests
	that arrive during a messaging lockdown. Creates no frame, writes no SavedVariables, adds no wire traffic.
	PRM, CanManage and CommDKP_CHAT_MSG_WHISPER are looked up at call time. Loads after Modules/Bidding.lua.
--]]

local _, core = ...
local CommDKP = core.CommDKP

local DW = {}
CommDKP.DkpWhisper = DW

local FULLWIDTH = "\239\188\129"	-- U+FF01 in UTF-8
local CAP, PER_TICK = 40, 5

local queue, queued = {}, {}		-- session only: FIFO of { key, low, sender } and the set of its keys
local ticker

local function IsSecret(v)
	return issecretvalue ~= nil and v ~= nil and issecretvalue(v) and true or false
end

-- low, isBid for a `!dkp` request, else nil. isBid: `!dkp <number>`, the `!bid` alias.
function DW.Parse(text)
	if IsSecret(text) or type(text) ~= "string" then return nil end
	local low = strlower(text):gsub("%s+$", "")
	if low:sub(1, 3) == FULLWIDTH then low = "!" .. low:sub(4) end
	if low:sub(1, 4) ~= "!dkp" then return nil end
	local arg = low:match("^[^ ]* (.*)$")		-- same split as BidCmd
	local n = arg and tonumber(arg)
	return low, (n ~= nil and tostring(n):match("^%d+$") ~= nil)
end

local function ChannelOn(db)
	local c = db and db.modes and db.modes.channels
	return c and c.whisper and true or false
end

-- A team is viewed, but this client is a Guild officer with the Guild whisper channel on and no auction running.
local function GuildOpen()
	local PRM = CommDKP.PRM
	return PRM ~= nil and PRM:IsPRMContext(PRM:GetExecContext()) and core.GMIsOfficer == true
		and ChannelOn(core.GMDB) and not core.BidInProgress
end

-- "active", "guild" or nil.
function DW:Route()
	if core.DB == nil then return nil end
	if CommDKP:CanManage("any.officer") and ChannelOn(core.DB) then return "active" end
	return GuildOpen() and "guild" or nil
end

function DW:ActiveOn() return ChannelOn(core.DB) end
function DW:Listening() return ChannelOn(core.DB) or GuildOpen() end

local function Key(low, sender)
	return strlower(CommDKP:NormalizeName(sender) or sender) .. "\31" .. low
end

local function Answer(route, low, sender)
	if route == "guild" then
		CommDKP.PRM:RunGM(CommDKP_CHAT_MSG_WHISPER, low, sender)
	else
		CommDKP_CHAT_MSG_WHISPER(low, sender)
	end
end

local function AnswerQueued(e)
	local route = DW:Route()
	if route then Answer(route, e.low, e.sender) end
end

local function Flush()
	if core.DB == nil or CommDKP:IsMessagingRestricted() then return end
	CommDKP:CheckOfficer()
	for _ = 1, PER_TICK do
		if #queue == 0 or CommDKP:IsMessagingRestricted() then break end
		local e = table.remove(queue, 1)
		queued[e.key] = nil
		local ok, err = pcall(AnswerQueued, e)
		if not ok then geterrorhandler()(err) end
	end
	if #queue == 0 and ticker then
		ticker:Cancel()
		ticker = nil
	end
end

local function Enqueue(key, low, sender)
	if #queue >= CAP then return end
	queue[#queue + 1] = { key = key, low = low, sender = sender }
	queued[key] = true
	if not ticker then ticker = C_Timer.NewTicker(1, Flush) end
end

-- true when the request is handled here; false leaves it to the existing whisper path.
function DW:Take(low, isBid, sender)
	if IsSecret(sender) or type(sender) ~= "string" then return true end	-- nobody to answer
	local key = Key(low, sender)
	if queued[key] then return true end							-- already owed one answer
	local route = self:Route()
	if not route then return false end
	if isBid then
		if route == "active" then return false end				-- the existing bid path handles it
		if CommDKP:IsMessagingRestricted() then return true end	-- D-96.3: never queued, never hidden
	elseif CommDKP:IsMessagingRestricted() then
		Enqueue(key, low, sender)								-- no-op when full
		return true
	end
	Answer(route, low, sender)
	return true
end

-- Pure read for the chat filter: true only if this request is queued, or would be answered or queued now.
function DW:WillAnswer(msg, sender)
	local low, isBid = DW.Parse(msg)
	if not low or IsSecret(sender) or type(sender) ~= "string" then return false end
	if queued[Key(low, sender)] then return true end
	if not self:Route() then return false end
	if not CommDKP:IsMessagingRestricted() then return true end
	return not isBid and #queue < CAP
end
