--[[
  Usage so far:  CommDKP.Sync:SendData(prefix, core.WorkingTable)  --sends table through comm channel for updates
--]]  

local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

CommDKP.Sync = LibStub("AceAddon-3.0"):NewAddon("CommDKP", "AceComm-3.0")

local LibAceSerializer = LibStub:GetLibrary("AceSerializer-3.0")
local LibDeflate = LibStub:GetLibrary("LibDeflate")
function CommDKP:ValidateSender(sender)                -- AD-55 §4.4.1 (CDKP-050): roster cache + per-sender memo
  local wl = CommDKP:GetTable(CommDKP_Whitelist)
  local PRM = CommDKP.PRM
  local memoOK = type(sender) == "string" and not (issecretvalue and issecretvalue(sender))
    and not (PRM and PRM.routing) and IsInGuild()
  if memoOK then
    local m = CommDKP:SenderMemo_Get(sender, wl)
    if m ~= nil then return m end
  end
  local who = CommDKP:ResolveRosterName(sender)        -- AD-10.3
  local rankIndex = CommDKP:GetGuildRankIndex(who)
  local result, definitive
  if rankIndex == 1 then
    result, definitive = true, true
  elseif not rankIndex then
    result, definitive = false, true   -- AD-91 §7.2 (BR-91.22): not a guild member, the whitelist cannot grant it
  elseif #wl > 0 then
    result, definitive = false, true
    for i = 1, #wl do if CommDKP:SamePlayer(wl[i], who) then result = true; break end end
  else
    local f = CommDKP:GetRankOfficerFlag(rankIndex)
    if f == nil then result, definitive = false, false  -- AD-34.4: unresolved fails closed, NOT memoized
    else result, definitive = f, true end
  end
  local R = CommDKP:GuildRoster_Get()
  if memoOK and definitive and R.built and R.count > 0 then CommDKP:SenderMemo_Put(sender, wl, result) end
  return result
end

-------------------------------------------------
-- Register Broadcast Prefixs
-------------------------------------------------

-- AD-37.7.2 (B-10): Guild Mode traffic that is still sent while a PRM context executes. It is built and sent under GM.
CommDKP.Sync.GM_ONLY_SEND = {}   -- AD-57: empty (Talents/Roles/Profile/Build/Seed/Query retired); the PRM branch of SendData indexes it

-- AD-57 §2. Keep in sync with Harness tests/qa_rules.py LEG_* sets (LEG-004 enforces).
CommDKP.Sync.JOURNALED = {            -- officer data: authored once into Guild Sync, never sent on the legacy wire
  CommDKPDKPDist = true, CommDKPDecay = true, CommDKPLootDist = true, CommDKPDelSync = true, CommDKPDelLoot = true,
  CommDKPAddUsers = true, CommDKPDelUsers = true, CommDKPSetPrice = true, CommDKPTeams = true,
  CommDKPDKPModes = true, CommDKPMinBid = true, CommDKPMaxBid = true,
}
CommDKP.Sync.RETIRED_META = {         -- storm / handshake prefixes: never sent, never decoded
  CommDKPSeed = true, CommDKPBuild = true, CommDKPQuery = true, CommDKPTalents = true, CommDKPRoles = true,
  CDKProfileSend = true, CommDKPCurTeam = true,
  CommDKPAllTabs = true, CommDKPMerge = true, CommDKPPreBroad = true,   -- AD-58 §6.2: bulk paths retired
}
CommDKP.Sync.RETIRED_PREFIXES = {}    -- JOURNALED ∪ RETIRED_META (22 entries)
for p in pairs(CommDKP.Sync.JOURNALED) do CommDKP.Sync.RETIRED_PREFIXES[p] = true end
for p in pairs(CommDKP.Sync.RETIRED_META) do CommDKP.Sync.RETIRED_PREFIXES[p] = true end
CommDKP.Sync.LEGACY_WIRE_MIN = "1.2.1-beta.3"

-- AD-38 §7.1: PRM send adapter map. op = logged op kind; live = CDKPF-Raid live code; nil entry = never sent in PRM.
CommDKP.Sync.PRM_SEND_MAP = {
  CommDKPDKPDist = { op = "AWARD" },   CommDKPDecay = { op = "DECAY" },     CommDKPLootDist = { op = "LOOT" },
  CommDKPDelSync = { op = "DEL_HIST" }, CommDKPDelLoot = { op = "DEL_LOOT" },
  CommDKPAddUsers = { op = "ROSTER_ADD" }, CommDKPDelUsers = { op = "ROSTER_DEL" }, CommDKPStand = { op = "STANDBY" },
  CommDKPDKPModes = { op = "SETTINGS", g = "modes" }, CommDKPMinBid = { op = "SETTINGS", g = "minbid" },
  CommDKPMaxBid = { op = "SETTINGS", g = "maxbid" },  CommDKPSetPrice = { op = "PRICE" },
  CommDKPCommand = { live = "CMD" },   CommDKPBidShare = { live = "BIDSHARE" },
  CommDKPBossLoot = { live = "BOSSLOOT" }, CommDKPBCastMsg = { live = "MSG" }, CommDKPBidder = { live = "BID" },
  CommDKPZSumBank = { live = "ZSUMBANK" },
  CommDKPLCouncil = { live = "LC" },   -- AD-86 §9: Loot Council session state
}
-- Not in the map (dropped in PRM, §2.8 "Disabled"; AllTabs/Merge/PreBroad retired by AD-58): CDKPWhitelist,
-- CommDKPTeams, CommDKPCurTeam. CommDKPRaidTime too (AD-42 §1.6): a Community Team timer goes out as LIVE RTIMER
-- (RaidTimer.lua), never in the v1.0.0 strings. GM_ONLY_SEND is empty since AD-57 (the meta prefixes are retired).

function CommDKP.Sync:OnEnable()
  -- AD-57 §3.10: retired prefixes only reach the one-line notice stub (no decode, no reply).
  for p in pairs(CommDKP.Sync.RETIRED_PREFIXES) do CommDKP.Sync:RegisterComm(p, "OnRetiredComm") end
  CommDKP.Sync:RegisterComm("CommDKPBCastMsg", CommDKP.Sync:OnCommReceived())      -- broadcasts a message that is printed as is
  CommDKP.Sync:RegisterComm("CommDKPCommand", CommDKP.Sync:OnCommReceived())      -- broadcasts a command (ex. timers, bid timers, stop all timers etc.)
  CommDKP.Sync:RegisterComm("CDKPWhitelist", CommDKP.Sync:OnCommReceived())      -- broadcasts whitelist
  CommDKP.Sync:RegisterComm("CommDKPStand", CommDKP.Sync:OnCommReceived())      -- broadcasts standby list
  CommDKP.Sync:RegisterComm("CommDKPRaidTime", CommDKP.Sync:OnCommReceived())      -- broadcasts Raid Timer Commands
  CommDKP.Sync:RegisterComm("CommDKPZSumBank", CommDKP.Sync:OnCommReceived())      -- broadcasts ZeroSum Bank
  CommDKP.Sync:RegisterComm("CommDKPBossLoot", CommDKP.Sync:OnCommReceived())      -- broadcast current loot table
  CommDKP.Sync:RegisterComm("CommDKPBidShare", CommDKP.Sync:OnCommReceived())      -- broadcast accepted bids
  CommDKP.Sync:RegisterComm("CommDKPBidder", CommDKP.Sync:OnCommReceived())      -- Submit bids
  CommDKP.Sync:RegisterComm("CommDKPBidAck", CommDKP.Sync:OnCommReceived())      -- AD-54: accepted-bid ack (WHISPER, auctioneer -> bidder)
  CommDKP.Sync:RegisterComm("CommDKPLCouncil", CommDKP.Sync:OnCommReceived())      -- AD-86 §9: Loot Council session state
  if CommDKP.PRM and CommDKP.PRM.Wire then CommDKP.PRM.Wire:RegisterPrefixes() end   -- AD-38 §4.2
  if CommDKP.GuildSync and CommDKP.GuildSync.Engine then CommDKP.GuildSync.Engine:RegisterPrefix() end   -- CDKP-041 §14.1
end

-- main functions that receives all communication via appropriate channels
function CommDKP.Sync:OnCommReceived(prefix, message, distribution, sender)
  -- AD-37.7.1: legacy traffic never touches a PRM context (router leak, §2.10). Re-enters under GM, where routing is false.
  local PRM = CommDKP.PRM
  if PRM and PRM.routing then
    return PRM:RunGM(CommDKP.Sync.OnCommReceived, self, prefix, message, distribution, sender)
  end

  -- AD-57 §3.10: retired prefixes never decode (defense in depth for direct calls and the Adapter wrapper).
  if CommDKP.Sync.RETIRED_PREFIXES[prefix] then
    return CommDKP.Sync:OnRetiredComm(prefix, message, distribution, sender)
  end

  if not core.Initialized or core.IsOfficer == nil then return end

  if prefix then
    if CommDKP:IsSelf(sender) then core.LastSelfEchoSender = sender end  -- AD-10.9: /dkp test telemetry
    local decoded = LibDeflate:DecodeForWoWAddonChannel(message);
    local decompressed = decoded and LibDeflate:DecompressDeflate(decoded) or nil;
    if decompressed == nil then
      local pDecoded = LibDeflate:DecodeForPrint(message)
      if pDecoded then decompressed = LibDeflate:DecompressDeflate(pDecoded) end
    end
    if decompressed == nil then
      local cDecoded = LibDeflate:DecodeForWoWChatChannel(message)
      if cDecoded then decompressed = LibDeflate:DecompressDeflate(cDecoded) end
    end

    
    if decompressed == nil then  -- not a decodable envelope (AD-57: the pre-r61 CommDKPBuild path is gone)
      CommDKP:Print("Unknown comm Received with prefix "..prefix.." from "..sender);
      return;
    end

    -- decompresed is not null meaning data is coming from 2.3.0 or CommunityDKP
    local success, _objReceived = LibAceSerializer:Deserialize(decompressed);   -- AD-15.5(b)
    
    --[[ 
      _objReceived = {
        Teams = {},
        CurrentTeam = "0",
        Data = string | {} | nil
      }
    --]]

    if success then
      -- AD-91 §7.3: frames of a Guest Team's host are consumed before the own-guild officer gate
      local G = CommDKP.Guest and CommDKP.Guest.Live
      if G and G:Handle(prefix, _objReceived, sender, distribution) then return end

      if prefix == "CommDKPBidder" then
        CommDKP:BidderReceived(_objReceived, sender, distribution);
        return;
      end

      ---
      -- OFFICER LEVEL DATA
      ---
      if CommDKP:ValidateSender(sender) then    -- validates sender as an officer. fail-safe to prevent addon alterations to manipulate DKP table
        if prefix == "CommDKPLCouncil" then   -- AD-86 §9: officer-gated; touches no indexed tables (OnState drops self)
          if CommDKP.LootCouncil and CommDKP.LootCouncil.OnState then CommDKP.LootCouncil:OnState(_objReceived.Data, sender, _objReceived.CurrentTeam) end
          return;
        end

        CommDKP:Index_Touch(nil)   -- AD-55 §3.4.4: officer data below may bulk-mutate indexed tables

        if (prefix == "CommDKPBCastMsg") and not CommDKP:IsSelf(sender) then
          CommDKP:Print(_objReceived.Data);
          return;
        elseif prefix == "CommDKPCommand" then
          CommDKP:CommandReceived(_objReceived, sender);
          return;
        elseif prefix == "CommDKPRaidTime" then
          CommDKP:RaidTimeReceived(_objReceived, sender);
          return;
        end

        if not CommDKP:IsSelf(sender) then
          if prefix == "CDKPWhitelist" then 
            CommDKP:WhiteListReceived(_objReceived);
            return;
          elseif prefix == "CommDKPStand" then
            CommDKP:StandByReceived(_objReceived);
            return;
          elseif prefix == "CommDKPZSumBank" then
            CommDKP:ZSumBankReceived(_objReceived);
            return;
          elseif prefix == "CommDKPBidShare" then
            CommDKP:BidShareReceived(_objReceived);
            return;
          elseif prefix == "CommDKPBossLoot" then
            CommDKP:BossLootReceived(_objReceived);
            return;
          elseif prefix == "CommDKPBidAck" then
            if CommDKP.BidAck then CommDKP.BidAck:OnLegacy(_objReceived, sender, distribution) end   -- AD-54
            return;
          end
        end
      end
    else -- success == false
      CommDKP:Print("OnCommReceived ERROR: "..prefix)  -- error reporting if string doesn't get deserialized correctly
    end
  end
end

-- AD-57 §3.10 (Q-55.1): no decode, no reply, no popup, no toast; at most one chat line per sender per session.
function CommDKP.Sync:OnRetiredComm(prefix, message, distribution, sender)
  if type(sender) ~= "string" or (issecretvalue and (issecretvalue(sender) or issecretvalue(prefix))) then return end
  if CommDKP:IsSelf(sender) then return end
  local key = (CommDKP:NormalizeName(sender) or sender):lower()
  core.LegacyPeerNoticed = core.LegacyPeerNoticed or {}          -- session only, never SavedVariables
  if core.LegacyPeerNoticed[key] then return end
  core.LegacyPeerNoticed[key] = true
  local ok, resolved = pcall(CommDKP.ResolveSenderName, CommDKP, sender)   -- may run before ADDON_LOADED / DKP tables
  local who = (ok and resolved) or CommDKP:StripRealm(sender) or sender
  CommDKP:PrintAlways(string.format(L["LEGACY_PEER_NOTICE"], who, CommDKP.Sync.LEGACY_WIRE_MIN))
  CommDKP:CommTrace("RECV %s from=%s retired (AD-57 notice)", tostring(prefix), tostring(sender))
end

-- AD-6.1: xpcall handler for SendData's dispatch. Appends the stack at the point of failure, so the
-- rethrown error still points at the *Send function that failed, not at SendData's rethrow line.
local function WithStack(e)
  return (debugstack and (tostring(e) .. "\n" .. debugstack(2))) or e
end

function CommDKP.Sync:SendData(prefix, data, target, targetTeam, prio)
  -- AD-91 §13 (91-28a): HostLive (loads later) notes an opened auction here instead of wrapping SendData (AD-57).
  local Host = CommDKP.Guest and CommDKP.Guest.HostLive
  if Host and Host.OnSendData then Host:OnSendData(prefix, data) end

  -- AD-37.7.2: in a PRM context only Guild Mode traffic leaves, built under GM; everything else fails closed (§2.7).
  local PRM = CommDKP.PRM
  if PRM and PRM.routing then
    if CommDKP.Sync.GM_ONLY_SEND[prefix] then
      return PRM:RunGM(CommDKP.Sync.SendData, CommDKP.Sync, prefix, data, target, targetTeam, prio)
    end
    if PRM.Ops and PRM.Ops.AdaptSend then return PRM.Ops:AdaptSend(prefix, data, target, targetTeam, prio) end
    PRM:Trace("SendData %s suppressed in PRM context (no adapter)", tostring(prefix))
    return
  end

  -- D-38.15 (BR-38.89): a team auction's traffic never takes the legacy path (whose solo fallback is GUILD).
  if PRM and (((prefix == "CommDKPCommand" or prefix == "CommDKPBidShare" or prefix == "CommDKPLCouncil") and core.AuctionCtx and PRM:IsPRMContext(core.AuctionCtx))
      or (prefix == "CommDKPBidder" and core.BidInterface and PRM:IsPRMContext(core.BidInterface.cdkpCtx))
      or (prefix == "CommDKPBidAck" and core.AuctionCtx and PRM:IsPRMContext(core.AuctionCtx))) then   -- AD-54
    PRM:Trace("SendData %s refused: team auction outside team routing", tostring(prefix))
    return
  end

  -- AD-57 §3.1: Guild Mode officer data is authored ONCE into Guild Sync; the legacy wire never carries it.
  if CommDKP.Sync.RETIRED_META[prefix] then CommDKP:CommTrace("SEND %s retired (AD-57)", prefix); return end
  if CommDKP.Sync.JOURNALED[prefix] then
    if target ~= nil then CommDKP:CommTrace("SEND %s to %s refused: journaled prefix (AD-57)", prefix, tostring(target)); return end
    local A = CommDKP.GuildSync and CommDKP.GuildSync.Adapter
    if A and A.AuthorOnce then
      local ok, err = pcall(A.AuthorOnce, A, prefix, data, targetTeam)
      if not ok then geterrorhandler()(err) end
    end
    return
  end

  -- 2.3.0 object being sent with almost everything?
  -- the idea is to envelope the old message into another object and then decode it on receiving end
  -- that way we won't have to do too much diging in the old code
  -- expect to send everything through SendData
  -- the only edge case is CommDKPBuild which for now stays the same as it was in 2.1.2

  targetTeam = targetTeam or CommDKP:GetCurrentTeamIndex();

  local _objToSend = {
    CurrentTeam = CommDKP:GetCurrentTeamIndex(),
    TargetTeam = targetTeam,
    Data = nil,
    Prefix = prefix
  };
  -- AD-58 §6.2: no envelope carries Teams any more (the AllTabs bulk path is retired).

  -- everything else but CommDKPBuild is getting compressed
  _objToSend.Data = data; -- if we send table everytime we have to serialize / deserialize anyway
  
  local _compressedObj = CommDKP.Sync:SerializeTableToString(_objToSend);

  if _compressedObj == nil then
    CommDKP:Print("prefix"..prefix.." ");
    CommDKP:Print("Compressing is fucked mate");
  end

  if data == nil or data == "" then data = " " end -- just in case, to prevent disconnects due to empty/nil string AddonMessages

  --AceComm Communication doesn't work if the prefix is longer than 15.  And if sucks if you try.
  if #prefix > 15 then
    CommDKP:Print("CommunityDKP Error: Prefix ["..prefix.."] is longer than 15. Please shorten.");
    return;
  end

  -- AD-14.2: we are the auctioneer; process our own bid locally, no network round trip.
  -- Runs before Dispatch so it works solo, in a party, in a raid, and guildless.
  if prefix == "CommDKPBidder" and core.BidInProgress and core.IsOfficer then
    CommDKP:BidderLocal(data)
    return;
  end

  -- at this point object is ready to be sent

  -- CDKP-003 F3-a (AD-5.1 change B): CommGate collapses deferred snapshots per team, but it only sees
  -- serialized text, so stamp the team key for the duration of this synchronous dispatch.
  -- Cleared on every exit (early returns inside Dispatch, and errors via pcall + rethrow).
  local function Dispatch()
  -- AD-54 D-54.2: accepted-bid ack, WHISPER to the one bidder (print-safe packet), never a broadcast.
  if prefix == "CommDKPBidAck" then
    if type(target) == "string" and target ~= "" then
      CommDKP.Sync:SendCommMessage(prefix, CommDKP.Sync:ToPrintSafePacket(_compressedObj), "WHISPER", target)
    end
    return
  end
  if IsInGuild() then
    if prefix == "CommDKPBidder" then -- bid submissions. AD-14.1: group-relative
      CommDKP:BidderSend(prefix, _compressedObj, "RAID");
      return;
    end

    if core.IsOfficer then
      if prefix == "CommDKPCommand" then
        CommDKP:CommandSend(prefix, _compressedObj, "RAID");
        return;
      end
  
      if prefix == "CommDKPLCouncil" then   -- AD-86 §9
        CommDKP:CommandSend(prefix, _compressedObj, "RAID");
        return;
      end

      if prefix == "CommDKPRaidTime" then
        CommDKP:RaidTimeSend(prefix, _compressedObj, "RAID");
        return;
      end
  
      if prefix == "CommDKPBCastMsg" then

        if target == nil then
          CommDKP:CastMsgSend(prefix, _compressedObj, target, nil, prio);
        else
          CommDKP:CastMsgSend(prefix, _compressedObj, "WHISPER", target, prio);
        end;
      
        return;
      end  
  
      if prefix == "CommDKPZSumBank" then
        CommDKP:ZSumBankSend(prefix, _compressedObj, "RAID");
        return;
      end  
  
      if prefix == "CommDKPBossLoot" then
        CommDKP:BossLootSend(prefix, _compressedObj, "RAID");
        return;
      end  
  
      if prefix == "CommDKPBidShare" then
        CommDKP:BidShareSend(prefix, _compressedObj, "RAID");
        return;
      end  
  
      -- what is being sent here?
      if target then
        CommDKP.Sync:SendCommMessage(prefix, CommDKP.Sync:ToPrintSafePacket(_compressedObj), "WHISPER", target)   -- AD-36.6.3 (BR-28.20)
      else
        CommDKP.Sync:SendCommMessage(prefix, _compressedObj, "GUILD")
      end
    end

  end
  end -- Dispatch

  -- Save/restore (not just clear), so a re-entrant SendData keeps the outer send's stamp.
  local prevTeamKey = CommDKP.Sync._gateTeamKey
  CommDKP.Sync._gateTeamKey = tostring(_objToSend.CurrentTeam) .. ":" .. tostring(targetTeam)
  local ok, err = xpcall(Dispatch, WithStack)   -- AD-6.1: keep the failing *Send frame in the error report
  CommDKP.Sync._gateTeamKey = prevTeamKey
  if not ok then error(err, 0) end             -- rethrow: legacy SendData let errors stop the caller
end


-- AD-34.2 (G-26.2, B6b): print-safe (6-bit) form of ONE addon-channel packet. Pure; no shared state.
-- Non-string input (headless sandboxes pass tables) or any decode failure returns the packet unchanged.
function CommDKP.Sync:ToPrintSafePacket(packet)
  if type(packet) ~= "string" then return packet end
  local raw = LibDeflate:DecodeForWoWAddonChannel(packet)
  if type(raw) ~= "string" then return packet end
  return LibDeflate:EncodeForPrint(raw) or packet
end

function CommDKP.Sync:SerializeTableToString(data)

  local serialized = nil;
  local packet = nil;

  if data then
    serialized = LibAceSerializer:Serialize(data); -- serializes tables to a string
  end
  
  local level = (serialized and #serialized < 2048) and 6 or 9   -- AD-57 §3.4
  local compressed = LibDeflate:CompressDeflate(serialized, {level = level})
    if compressed then
      packet = LibDeflate:EncodeForWoWAddonChannel(compressed)
    end
  return packet;
end


function CommDKP.Sync:DeserializeStringToTable(_string)

  if not _string == nil then

    local decoded = LibDeflate:DecompressDeflate(LibDeflate:DecodeForWoWAddonChannel(_string))
    local success, _obj  = LibAceSerializer:Deserialize(decoded);

    CommDKP:Print("success: "..success)  -- error reporting if string doesn't get deserialized correctly
    if not success then
      CommDKP:Print("_string: ".._string)  -- error reporting if string doesn't get deserialized correctly
      CommDKP:Print("decoded: "..decoded)  -- error reporting if string doesn't get deserialized correctly
    end

    return success, _obj;
  end

end


-- AD-19.2 (012g): ONE class + spec -> role rule (BR-12.14.4). Used by SendTalentsAndRole and the Guild Sync META receiver.
function CommDKP:ResolveRoleForClassAndSpec(classToken, specText)
  local data = type(specText) == "string" and specText or ""
  if classToken == "WARRIOR" then
    local _, _, c = strsplit("/", data)
    local legacyC = tonumber(c) and tonumber(strsub(c, 1, -2))      -- legacy expression, now nil-safe (R7)
    local tally3 = tonumber(strmatch(data, "/(%d+)%)%s*$") or "")   -- "(t1/t2/t3)" third tally (R7, PM-12.10)
    if strfind(data, "Protection") or (legacyC and legacyC > 15) or (tally3 and tally3 > 15) then return L["TANK"] end
    return L["MELEEDPS"]
  elseif classToken == "PALADIN" then
    if strfind(data, "Protection") then return L["TANK"] elseif strfind(data, "Holy") then return L["HEALER"] end
    return L["MELEEDPS"]
  elseif classToken == "HUNTER" then return L["RANGEDPS"]
  elseif classToken == "ROGUE" then return L["MELEEDPS"]
  elseif classToken == "PRIEST" then return strfind(data, "Shadow") and L["CASTERDPS"] or L["HEALER"]
  elseif classToken == "SHAMAN" then
    if strfind(data, "Restoration") then return L["HEALER"] elseif strfind(data, "Elemental") then return L["CASTERDPS"] end
    return L["MELEEDPS"]
  elseif classToken == "MAGE" or classToken == "WARLOCK" then return L["CASTERDPS"]
  elseif classToken == "DRUID" then
    if strfind(data, "Feral") then return L["TANK"] elseif strfind(data, "Balance") then return L["CASTERDPS"] end
    return L["HEALER"]
  end
  return L["NOROLEDETECTED"]
end

----------
-- CommDKPBidder message HANDLERS
----------

-- AD-14.1: the addon channel that actually reaches the current group.
-- guildFallback: true -> fall back to "GUILD" when solo; false/nil -> return nil (don't send).
function CommDKP:GetGroupCommChannel(guildFallback)
  if IsInRaid() then return "RAID" end
  if IsInGroup() then return "PARTY" end
  if guildFallback and IsInGuild() then return "GUILD" end
  return nil
end

-- Resolves a caller-supplied channel: nil/"RAID" are group-relative, anything else is honored verbatim.
local function ResolveGroupChannel(channel, guildFallback)
  if channel == nil or channel == "RAID" then return CommDKP:GetGroupCommChannel(guildFallback) end
  return channel
end

local function GuildChannelOpen()
  return (core.DB and core.DB.modes and core.DB.modes.channels and core.DB.modes.channels.guild) and true or false
end

function CommDKP:BidderSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, true);
  if not _channel then return end
  local _prefix = prefix or "CommDKPBidder";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end


-- AD-14.2: single bid-processing path for both network and local loopback.
local function ProcessBidderData(data, sender)
  -- AD-86 §5.3.4: an open Loot Council session consumes every frame
  if CommDKP.LootCouncil and CommDKP.LootCouncil.OnBidder and CommDKP.LootCouncil:OnBidder(data, sender) then return end
  if not (core.BidInProgress and core.IsOfficer) then return end
  if data == nil or data == "pass" then return end  -- TODO: surface passes to the auctioneer at some point.
  local function go()
    -- AD-91 §7.6: HostLive:Classify; an ended Guest Pass is refused in DKP modes (the bidder is told)
    if CommDKP.ClassifyAndRefuse and CommDKP:ClassifyAndRefuse(sender, data) then return end
    CommDKP_CHAT_MSG_WHISPER(data, sender);
  end
  -- AD-97 §3.2: every addon bid is answered, also one that changes nothing. In a roll auction !bid only declares a tier
  -- (the roll is what gets answered). Secret Values go straight to the handler, which refuses them.
  local BA = CommDKP.BidAck
  if not (BA and BA.Answering) or CommDKP.RollRules.CapturesRolls(core.DB.modes)
      or (issecretvalue and (issecretvalue(data) or issecretvalue(sender))) then return go() end
  BA:Answering("bid", sender, data, go)
end

function CommDKP:BidderReceived(commObject, sender, distribution)
  if CommDKP:IsSelf(sender) then return end        -- our own echo; already handled by loopback
  if not (core.BidInProgress and core.IsOfficer) then return end
  local PRM = CommDKP.PRM
  -- AD-42 §4.1: a bid heard outside a running team auction's context (legacy traffic, re-entered under GM) is dropped
  if PRM and core.AuctionCtx and PRM:IsPRMContext(core.AuctionCtx)
    and not PRM:SameContext(core.AuctionCtx, PRM:GetExecContext()) then return end
  if PRM and PRM:IsPRMContext(PRM:GetExecContext()) then
    sender = PRM.Store.CanonicalName(sender) or sender   -- AD-42 §4.2: no guild-roster scan (B-21)
  else
    sender = CommDKP:ResolveRosterName(sender) or CommDKP:NormalizeName(sender) or sender   -- AD-15.2 rule
  end
  -- AD-15.1: RAID/PARTY delivery is server-restricted to group members; only GUILD/WHISPER needs a roster check.
  local groupDist = distribution == "RAID" or distribution == "PARTY" or distribution == "INSTANCE_CHAT"
  if not groupDist and not GuildChannelOpen() and (IsInRaid() or IsInGroup()) then
    if not CommDKP:IsPlayerInGroup(sender) then return end
  end
  ProcessBidderData(commObject and commObject.Data, sender)
end

function CommDKP:BidderLocal(data)                    -- AD-14.2
  ProcessBidderData(data, CommDKP:GetPlayerName())  -- no raw unit-name fallback (NAME-002)
end

----------
-- CommDKPCommand message HANDLERS
----------

function CommDKP:CommandSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, GuildChannelOpen());  -- AD-14.1
  if not _channel then return end
  local _prefix = prefix or "CommDKPCommand";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end


function CommDKP:CommandReceived(commObject, sender)
  local command, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8 = strsplit("#", commObject.Data);
  if not CommDKP:IsSelf(sender) then
    if command == "StartTimer" then
      CommDKP:StartTimer(arg1, arg2)
    elseif command == "StartBidTimer" then
      CommDKP:StartBidTimer(arg1, arg2, arg3)
      core.BiddingInProgress = true;
      if strfind(arg1, "{") then
        CommDKP:Print("Bid timer extended by "..tonumber(strsub(arg1, strfind(arg1, "{")+1)).." seconds.")
      end
    elseif command == "StopBidTimer" then
      if CommDKP.BidAck then   -- AD-54: the auctioneer ended this auction
        CommDKP.BidAck:EndAuctionFrom(CommDKP.BidAck.CidOf(CommDKP.PRM and CommDKP.PRM:GetExecContext()), sender, "stopped")
      end
      if CommDKP.BidTimer then
        CommDKP.BidTimer:SetScript("OnUpdate", nil)
        CommDKP.BidTimer:Hide()
        core.BiddingInProgress = false;
      end
      if core.BidInterface and #core.BidInterface.LootTableButtons > 0 then
        for i=1, #core.BidInterface.LootTableButtons do
          CommDKP:HideButtonGlow(core.BidInterface.LootTableButtons[i])
        end
      end
      C_Timer.After(2, function()
        if core.BidInterface and core.BidInterface:IsShown() and not core.BiddingInProgress then
          core.BidInterface:Hide()
        end
      end)
    elseif command == "BidInfo" then
      if arg7 == "C" then   -- AD-86 §5.3.2: Loot Council; the Bid window is never created or toggled
        if core.BidInterface then
          core.BidInterface.cdkpCtx = CommDKP.PRM and CommDKP.PRM:GetExecContext() or nil   -- keeps the D-38.15 refusal consistent
        end
        if CommDKP.LootCouncil and CommDKP.LootCouncil.OnBidInfo then CommDKP.LootCouncil:OnBidInfo(arg1, arg3, sender) end
        return
      end
      if not core.BidInterface then
        core.BidInterface = core.BidInterface or CommDKP:BidInterface_Create()  -- initiates bid window if it hasn't been created
      end
      core.BidInterface.cdkpCtx = CommDKP.PRM and CommDKP.PRM:GetExecContext() or nil   -- AD-42 §4.1: whose auction
      if CommDKP.BidAck then CommDKP.BidAck:BeginAuction(CommDKP.BidAck.CidOf(core.BidInterface.cdkpCtx), arg1, sender) end   -- AD-54
      if core.DB.defaults.AutoOpenBid and not core.BidInterface:IsShown() then  -- toggles bid window if option is set to
        CommDKP:BidInterface_Toggle()
      end

      CommDKP:CurrItem_Set(arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8)  -- populates bid window (arg5 = optional "R" roll marker, AD-45 §3.3.4; arg6 = optional "S" MS/OS marker, AD-73 §4.6; absent = false; arg7 = optional "P" +1 marker, AD-84 §7.1; arg8 = optional copy count, AD-98 §3.1)
    elseif command == "BidQty" then   -- AD-98 §3.1: BidQty#<item>#<n>, a copy left a running xN auction
      CommDKP:BidQty_Set(arg1, arg2, sender)
    end
  end
end


----------
-- CommDKPRaidTime message HANDLERS
----------

function CommDKP:RaidTimeSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, false);  -- AD-14.1
  if not _channel then return end
  local _prefix = prefix or "CommDKPRaidTime";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end


function CommDKP:RaidTimeReceived(commObject, sender)
  if CommDKP:IsSelf(sender) or type(commObject) ~= "table" or type(commObject.Data) ~= "string" then return end
  local command, args = strsplit(",", commObject.Data);
  -- AD-42 §5.2: a validated Guild officer's start / stop is a raid claim (session memory only, no side effect here)
  if CommDKP.PRM and CommDKP.PRM.Raid and (command == "start" or command == "stop") and CommDKP:ValidateSender(sender) then
    CommDKP.PRM.Raid:NoteGMClaim(sender, command)
  end
  local isSync = type(command) == "string" and strfind(command, "sync", 1) ~= nil
  -- AD-36.5.4 (BR-28.15): "start" (also resume) always moves the receiver to the raid's team, officers and raiders alike
  -- (ruling 1); "sync" only when it differs (ruling 2 / CM-22: no per-minute redraw or meta burst); nothing else switches.
  local function follow(always)
    if always or tostring(commObject.CurrentTeam) ~= tostring(CommDKP:GetCurrentTeamIndex()) then
      CommDKP:SetCurrentTeam(commObject.CurrentTeam)
    end
  end

  if core.IsOfficer and CommDKP.ConfigTab2 then
    if command == "start" then
      follow(true)
      local arg1, arg2, arg3, arg4, arg5, arg6 = strsplit(" ", args, 6)

      if arg1 == "true" then arg1 = true else arg1 = false end
      if arg4 == "true" then arg4 = true else arg4 = false end
      if arg5 == "true" then arg5 = true else arg5 = false end
      if arg6 == "true" then arg6 = true else arg6 = false end

      if arg2 ~= nil then
        CommDKP.ConfigTab2.RaidTimerContainer.interval:SetNumber(tonumber(arg2));
        core.DB.modes.increment = tonumber(arg2);
      end
      if arg3 ~= nil then
        CommDKP.ConfigTab2.RaidTimerContainer.bonusvalue:SetNumber(tonumber(arg3));
        core.DB.DKPBonus.IntervalBonus = tonumber(arg3);
      end
      if arg4 ~= nil then
        CommDKP.ConfigTab2.RaidTimerContainer.StartBonus:SetChecked(arg4);
        core.DB.DKPBonus.GiveRaidStart = arg4;
      end
      if arg5 ~= nil then
        CommDKP.ConfigTab2.RaidTimerContainer.EndRaidBonus:SetChecked(arg5);
        core.DB.DKPBonus.GiveRaidEnd = arg5;
      end
      if arg6 ~= nil then
        CommDKP.ConfigTab2.RaidTimerContainer.StandbyInclude:SetChecked(arg6);
        core.DB.DKPBonus.IncStandby = arg6;
      end

      CommDKP:StartRaidTimer(arg1, nil, nil, nil, nil, true)    -- AD-42 §2.3: mirrored, never this client's claim
    elseif command == "stop" then
      CommDKP:StopRaidTimer(true)
    elseif isSync then
      local _, syncTimer, syncSecondCount, syncMinuteCount, syncAward = strsplit(" ", command, 5)
      CommDKP:StartRaidTimer(nil, syncTimer, syncSecondCount, syncMinuteCount, syncAward)
      follow(false)
      core.RaidInProgress = true
    end
  elseif command == "start" then
    follow(true)
  elseif isSync then
    follow(false)
  end
end

----------
-- CommDKPBCastMsg message HANDLERS
----------

function CommDKP:CastMsgSend(prefix, commObject, channel, player, prio)
  local _prefix = prefix or "CommDKPBCastMsg";
  local _prio = prio or "NORMAL";

  if player == nil then
    local _channel = ResolveGroupChannel(channel, true);  -- AD-36.6.2 (BR-28.19, CM-19): RAID / PARTY when grouped, else GUILD
    if not _channel then return end
    CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel, nil, _prio, nil, nil);
  else
    -- AD-36.6.3 (BR-28.20, CM-20): WHISPER is print-safe (AD-34.2)
    CommDKP.Sync:SendCommMessage(_prefix, CommDKP.Sync:ToPrintSafePacket(commObject), "WHISPER", player, _prio, nil, nil);
  end;
end


----------
-- CommDKPZSumBank message HANDLERS
----------

function CommDKP:ZSumBankSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, false);  -- AD-14.1
  if not _channel then return end
  local _prefix = prefix or "CommDKPZSumBank";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end


function CommDKP:ZSumBankReceived(commObject)
  if core.IsOfficer then
    core.DB.modes.ZeroSumBank = commObject.Data;
    if core.ZeroSumBank then
      if commObject.Data.balance == 0 then
        core.ZeroSumBank.LootFrame.LootList:SetText("")
      end
      CommDKP:ZeroSumBank_Update()
    end
  end
end

----------
-- CommDKPBossLoot message HANDLERS
----------

function CommDKP:BossLootSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, false);  -- AD-14.1
  if not _channel then return end
  local _prefix = prefix or "CommDKPBossLoot";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end


local bossLootSeq = 0

function CommDKP:BossLootReceived(commObject)

  -- AD-42 §4.4 (B-9): item loads can finish after a team's replay scope has closed
  local PRM = CommDKP.PRM
  local teamCtx = PRM and PRM:IsPRMContext(PRM:GetExecContext()) and PRM:GetExecContext() or nil
  bossLootSeq = bossLootSeq + 1
  local seq = bossLootSeq

  local lootList = {};
  -- AD-51 D-51.7: record the loot source (session, per context); never overwrite the persisted boss cursor (B-1)
  local lootBoss = commObject.Data and commObject.Data.boss
  if type(lootBoss) == "string" and not (issecretvalue and issecretvalue(lootBoss)) and lootBoss ~= "" then CommDKP:SetLootSource(lootBoss) end

  for i=1, #commObject.Data do
    local item = Item:CreateFromItemLink(commObject.Data[i]);
    item:ContinueOnItemLoad(function()
      local icon = item:GetItemIcon()
      table.insert(lootList, {icon=icon, link=item:GetItemLink()})
      if teamCtx and seq == bossLootSeq then PRM:WithContext(teamCtx, CommDKP.LootTable_Set, CommDKP, lootList) end
    end);
  end
  CommDKP:LootTable_Set(lootList)
end

----------
-- CommDKPBidShare message HANDLERS
----------

function CommDKP:BidShareSend(prefix, commObject, channel)
  local _channel = ResolveGroupChannel(channel, GuildChannelOpen());  -- AD-14.1
  if not _channel then return end
  local _prefix = prefix or "CommDKPBidShare";
  CommDKP.Sync:SendCommMessage(_prefix, commObject, _channel);
end

function CommDKP:BidShareReceived(commObject)
  if core.BidInterface then
    CommDKP:Bids_Set(commObject.Data)
  end
  return
end

----------
-- CDKPWhitelist message HANDLERS
----------

function CommDKP:WhiteListReceived(commObject)
  if not CommDKP:IsPlayerGuildLeader() then -- only applies if not GM (AD-9.2.7: roster-independent)
    CommDKP:SetTable(CommDKP_Whitelist, false, commObject.Data, commObject.CurrentTeam);
  end
end

----------
-- CommDKPStand message HANDLERS
----------

function CommDKP:StandByReceived(commObject)
  CommDKP:SetTable(CommDKP_Standby, true, commObject.Data, commObject.CurrentTeam); -- issues/153
  CommDKP:FilterDKPTable(core.currentSort, "reset")   -- AD-36.7 (BR-28.21a): no-op without the main window
end

----------
-- TODO message HANDLERS
----------