--[[
  CommGate.lua  (CDKP-003, AD-1 Layer A: application-level messaging gate)

  Wraps CommDKP.Sync:SendCommMessage once so every addon-comm call site (SendData and the
  raw SendCommMessage calls in comm.lua) is covered. While messaging is restricted (encounter
  lockdown), sends are deferred in a FIFO queue and flushed once the restriction clears.

  This is the main control: it lives in our code, so it still works when another addon has
  replaced our patched ChatThrottleLib with a different upstream copy.

  Bidding is NOT deferred here: bid open/submit/cancel/award check
  CommDKP:IsMessagingRestricted() before the user action and refuse with L["BIDDINGLOCKED"].
]]
local _, core = ...;
local CommDKP = core.CommDKP;

local Sync = CommDKP.Sync
local rawSend = Sync.SendCommMessage
-- AD-59 §6: FIFO ring { prefix, text, distribution, target, prio, cb, cbArg, teamKey } with head/tail
-- indexes, a live count and a collapse-key map (no scan, no table.remove).
local deferred, dHead, dTail, live = {}, 1, 0, 0
local byKey = {}               -- collapse key -> latest unsent snapshot entry
local draining = false         -- a sliced flush is in progress: new sends go behind the queue (I-59.6)
local flushTicker
local FLUSH_INTERVAL = 2

-- Prefixes whose payload is a complete snapshot, so a newer queued copy fully supersedes an
-- older one and earlier duplicates (same prefix + distribution + target + team key) can be dropped.
-- Every other prefix carries deltas (e.g. CommDKPDKPDist / CommDKPLootDist send a single new
-- history entry) and must be delivered in full, in order, or other officers lose data.
-- Final list per AD-5.1 (13). Deliberately NOT here:
--   CommDKPPreBroad        payload names the broadcast that follows (AllTabs vs Merge); key can't see it
--   CommDKPMinBid/MaxBid   receivers upsert and the two senders produce different shapes
local SNAPSHOT_PREFIXES = {
  CommDKPAllTabs  = true,   -- full table broadcast
  CommDKPMerge    = true,   -- full 2-week merge window
  CommDKPStand    = true,   -- whole standby table
  CDKPWhitelist   = true,   -- whole whitelist
  CommDKPBidShare = true,   -- whole Bids_Submitted table
  CommDKPBossLoot = true,   -- current boss loot table
  CommDKPBuild    = true,   -- addon build number
  CommDKPTalents  = true,   -- own spec
  CommDKPRoles    = true,   -- own role
  CDKProfileSend  = true,   -- own profile
  CommDKPTeams    = true,   -- TeamsReceived replaces the whole teams table
  CommDKPDKPModes = true,   -- DKPModesReceived replaces modes / DKPBonus / raiders
  CommDKPZSumBank = true,   -- ZSumBankReceived replaces modes.ZeroSumBank
}

-- Encounter / messaging lockdown. Guarded lookups: either API may be absent on 1.60.1.
-- Fallback order: C_ChatInfo.InChatMessagingLockdown -> IsEncounterInProgress -> core.InEncounter.
function CommDKP:IsMessagingRestricted()
  local C = C_ChatInfo
  if C and type(C.InChatMessagingLockdown) == "function" then
    if C.InChatMessagingLockdown() then return true end
  end
  if type(IsEncounterInProgress) == "function" then
    return IsEncounterInProgress() and true or false
  end
  return core.InEncounter == true
end

local function CollapseKey(prefix, distribution, target, teamKey)
  local t = type(target) == "string" and target:lower() or ""   -- at most 1 lower per Defer
  return prefix .. "\31" .. tostring(distribution) .. "\31" .. t .. "\31" .. tostring(teamKey)
end

local function StopTicker()
  if flushTicker then
    flushTicker:Cancel()
    flushTicker = nil
  end
end

local Flush

local function StartTicker()
  if not flushTicker and C_Timer and C_Timer.NewTicker then
    flushTicker = C_Timer.NewTicker(FLUSH_INTERVAL, function() Flush() end)
  end
end

local function ResetQueue()
  deferred, dHead, dTail, live = {}, 1, 0, 0
  byKey = {}
end

-- Drains FIFO until empty, restricted (pause) or the slice deadline expires.
local function FlushStep(job, deadline)
  while dHead <= dTail do
    if CommDKP:IsMessagingRestricted() then
      draining = false
      StartTicker()
      return true            -- pause: remaining entries stay queued
    end
    local e = deferred[dHead]
    deferred[dHead] = nil
    dHead = dHead + 1
    if e and not e.dead then
      live = live - 1
      if e.key and byKey[e.key] == e then byKey[e.key] = nil end
      local ok, err = pcall(rawSend, Sync, e[1], e[2], e[3], e[4], e[5], e[6], e[7])
      if not ok then geterrorhandler()(err) end
    end
    if dHead <= dTail and CommDKP.Slice_Expired and CommDKP:Slice_Expired(deadline) then
      return false
    end
  end
  ResetQueue()
  return true
end

Flush = function()
  if draining then return end
  if live <= 0 then
    ResetQueue()
    StopTicker()
    return
  end
  if CommDKP:IsMessagingRestricted() then return end
  StopTicker()
  draining = true
  if type(CommDKP.Slice_Run) == "function" then
    CommDKP:Slice_Run("commgate.flush", FlushStep, {
      immediate = true,
      onDone = function() draining = false end,
      onError = function() draining = false; StartTicker() end,
    })
  else
    FlushStep(nil, math.huge)
    draining = false
  end
end

local function Defer(prefix, text, distribution, target, prio, cb, cbArg)
  -- AD-5.1 change B: team key stamped by CommDKP.Sync:SendData. Raw SendCommMessage calls carry no
  -- stamp and are never collapsed (fail safe).
  local teamKey = Sync._gateTeamKey
  local e = { prefix, text, distribution, target, prio, cb, cbArg, teamKey }
  if SNAPSHOT_PREFIXES[prefix] and teamKey then
    local k = CollapseKey(prefix, distribution, target, teamKey)
    local old = byKey[k]
    if old and not old.dead then
      old.dead = true
      live = live - 1
      -- AD-5.1 change C: a collapsed entry is never sent; report it finished so progress UI clears.
      if old[6] then
        local ok, err = pcall(old[6], old[7], 0, 0)
        if not ok then geterrorhandler()(err) end
      end
    end
    byKey[k] = e
    e.key = k
  end
  dTail = dTail + 1
  deferred[dTail] = e
  live = live + 1
  StartTicker()
end

local function GatedSendCommMessage(self, prefix, text, distribution, target, prio, cb, cbArg)
  if CommDKP:IsMessagingRestricted() or draining then
    if draining and not (CommDKP.Slice_IsRunning and CommDKP:Slice_IsRunning("commgate.flush")) then
      -- error path: the job died without clearing the flag; recover and fall through to a normal flush
      draining = false
      Defer(prefix, text, distribution, target, prio, cb, cbArg)
      Flush()
      return
    end
    Defer(prefix, text, distribution, target, prio, cb, cbArg)
    return
  end
  return rawSend(self, prefix, text, distribution, target, prio, cb, cbArg)
end

-- (Re)install the wrapper. A newer AceComm-3.0 loaded by another addon re-embeds itself into
-- every target and would silently overwrite our wrapper; re-wrapping keeps the gate in place.
local function InstallGate()
  if Sync.SendCommMessage ~= GatedSendCommMessage then
    rawSend = Sync.SendCommMessage
    Sync.SendCommMessage = GatedSendCommMessage
  end
end
InstallGate()

function CommDKP:GetDeferredCommCount()
  return live
end

-- CDKP-006 F6-a (AD-7.1): lets /dkp test confirm the wrapper is still in place.
function CommDKP:IsCommGateInstalled()
  return CommDKP.Sync.SendCommMessage == GatedSendCommMessage
end

-- Flush triggers. ENCOUNTER_END is deferred one frame so the engine's encounter state (and
-- init.lua's core.InEncounter) has settled before we re-check the restriction.
local gate = CreateFrame("Frame")
gate:RegisterEvent("ENCOUNTER_END")
gate:RegisterEvent("PLAYER_REGEN_ENABLED")
gate:RegisterEvent("ZONE_CHANGED_NEW_AREA")
gate:RegisterEvent("PLAYER_LOGIN")
gate:SetScript("OnEvent", function(self, event)
  if event == "PLAYER_LOGIN" then
    InstallGate()   -- all non-LoD addons (and any newer AceComm) have loaded by now
    return
  end
  if live <= 0 then return end
  C_Timer.After(0, Flush)
end)
