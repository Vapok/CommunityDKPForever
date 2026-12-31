local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local CommDKPApi = core.CommDKPApi;
local L = core.L;
local W = CommDKP.Widgets
local LibDD = LibStub:GetLibrary("LibUIDropDownMenu-4.0");
local DD = CommDKP.DD                     -- AD-19.2 (012b): kit selector protocol for the Boss dropdown

local Bids_Submitted = {};
local rollDecl = {}   -- AD-73 §6.1: [lower(BidderName(name))] = "MS"|"OS"; session-only, reset by StartBidding / ClearBidWindow
local lastTie = nil   -- AD-45 §6.5: "top:n" of the tie last announced to the auctioneer; reset in ClearBidWindow
local upper = string.upper
local width, height, numrows = 352, 18, 13   -- §12.4.3 Bids card: 13 x 18 px rows (352 wide + the rail lane)
-- AD-22.8.3 (CDKP-015d, BR-084.3/084.4): Bids-table secondary text (rank, row number) = palette textMuted at
-- full alpha, read at call time so it follows core.Palette. File-local: no Widgets.lua / Core.lua change.
local MUTED_FALLBACK = { 0.725, 0.655, 0.537, 1 } -- #B9A789 = Core.lua TEXT_MUTED
local function MutedRGBA()
  local tm = (core.Palette and core.Palette.textMuted) or MUTED_FALLBACK
  return tm[1], tm[2], tm[3], 1 -- alpha forced to 1 (BR-084.4: never translucent)
end
local function ToByte(v)
  v = math.floor((tonumber(v) or 0) * 255 + 0.5)
  if v < 0 then return 0 elseif v > 255 then return 255 end
  return v
end
local function MutedHex() -- Forever/Legacy textMuted -> "|cffb9a789"
  local r, g, b = MutedRGBA()
  return string.format("|cff%02x%02x%02x", ToByte(r), ToByte(g), ToByte(b))
end
local CurrItemForBid;
local slotSeed   -- AD-95: prices painted before the item's data arrived
local CurrItemIcon;
local SelectedBidder = {}
local CurZone;
local Timer = 0;
local timerToggle = 0;
local mode;
local events = CreateFrame("Frame", "BiddingEventsFrame");
local menuFrame = LibDD:Create_UIDropDownMenu("CommDKPBidWindowMenuFrame", UIParent)
CommDKP.Widgets.RegisterContextMenu(menuFrame) -- CDKP-019 (AD-27.2.3)
local hookedSlots = {}

function CommDKPApi:SetPriceListApi(api)
  if api.GetItemPrice ~= nil then
    CommDKPApi.pricelist = api
    return true
  end
  return false
end

local function UpdateBidWindow()
  core.BiddingWindow.item:SetText(CurrItemForBid)
  core.BiddingWindow.itemIcon:SetTexture(CurrItemIcon)
end

-- AD-98 §2: copies in this auction; 1 = the shipped single-item paths.
local function Copies()
  local MD = CommDKP.MultiDrop
  return MD and MD:N() or 1
end

-- AD-98 §3.1: with 2+ copies BidInfo is always fully padded so the count is the 8th argument; x1 sends `shipped`.
local function BidInfoWire(shipped, n, item, value, icon, max, roll, msos, plus1)
  if n <= 1 then return shipped end
  return table.concat({ "BidInfo", item, value, icon, max, roll or "", msos or "", plus1 or "", n }, "#")
end

-- AD-19.2 (012b) / BR-12.10.2: open, new item and Clear Window all reset the Boss dropdown to the last kill.
-- Read-only: never writes bossargs / core.LastKilledBoss (PM-12.5).
-- AD-51: loot source first (session), then the boss cursor (bossargs persisted, core.* fallback); never writes either.
local function ResetBiddingBoss()
  local b = core.BiddingWindow and core.BiddingWindow.boss
  if not b then return end
  local args = core.DB and core.DB.bossargs or {}
  local boss = CommDKP:GetLootSourceName() or ((args.LastKilledBoss and args.LastKilledBoss ~= "") and args.LastKilledBoss) or core.LastKilledBoss
  local zone = (args.CurrentRaidZone and args.CurrentRaidZone ~= "") and args.CurrentRaidZone or core.CurrentRaidZone
  b.cdkpZone = zone or ""
  b:SetText(boss or "")
end

function CommDKP:BidsSubmitted_Get()
  return Bids_Submitted;
end

function CommDKP:BidsSubmitted_Clear()
  Bids_Submitted = {};
  rollDecl = {}                                   -- AD-73 §6.1: the award ends the auction's MS/OS state
  core.AuctionMsOs = nil
  core.AuctionPlus1 = nil                         -- AD-84 §8.1
end

-- CDKP-036 (AD-42 §4): the PRM namespace while a Community Team context executes, else nil (Guild Mode).
local function PRMExec()
  local PRM = CommDKP.PRM
  if PRM and PRM:IsPRMContext(PRM:GetExecContext()) then return PRM end
end

-- AD-42 §4.2: bidder identity. PRM uses the canonical name and never scans the guild roster (B-21).
local function BidderName(name)
  local PRM = PRMExec()
  if PRM then return PRM.Store.CanonicalName(name) or name end
  name = CommDKP:StripRealm(name) or name           -- AD-9.6: removes server name from name if exists
  return CommDKP:ResolveRosterName(name) or name    -- AD-13.3: multi-word Forever names
end

-- AD-63 §3.2 (D-63.1): O(1) roster row by the `player` field: exact, then case-insensitive. Never Table_Search.
local function RosterRow(rows, name)
  if type(rows) ~= "table" or type(name) ~= "string" then return nil end
  return CommDKP:Index_FindRow(rows, "player", name) or CommDKP:Index_FindRowCI(rows, "player", name)
end

core.BidProbe = core.BidProbe or {}   -- AD-63: session-only test probe, never read by addon logic

-- AD-54 D-54.3: the bidder's own entry in this auction's list as an ack value (nil = none), and the stored name.
local function OwnAck(name)
  local BA = CommDKP.BidAck
  if not BA then return nil, nil end
  name = BidderName(name)                                   -- the same normalization the handler uses (AD-42 §4.2)
  for i = 1, #Bids_Submitted do
    local e = Bids_Submitted[i]
    if e and CommDKP:SamePlayer(e.player, name) then
      local cost = core.BiddingWindow and core.BiddingWindow.cost and core.BiddingWindow.cost:GetNumber() or nil
      return BA.EntryAck(e, core.DB.modes, cost), e.player
    end
  end
  return nil, nil
end

-- AD-97: the ack value of name's standing entry (nil = none), for BidAck.lua.
function CommDKP:OwnBidAck(name) return (OwnAck(name)) end

-- AD-73 §3.1: the display tag for an announcement while the auction is MS/OS (G1-Q2): " (MS)" / " (OS)", else "".
local function SpecTag(spec)
  if not (core.AuctionMsOs and spec) then return "" end
  return " " .. (L["BIDACK_SPEC"]):format(L["MSOS_" .. spec])
end

-- AD-73 §8: the in-tier comparators the Best / BestInTier helpers take (strict, as alpha.5).
local function InnerBid(a, b) return (tonumber(a.bid) or 0) > (tonumber(b.bid) or 0) end
local function InnerDkp(a, b) return (tonumber(a.dkp) or 0) > (tonumber(b.dkp) or 0) end

-- AD-102 §4.2: a value in whole steps of DKP Rounding, rounded down (never CommDKP_round).
local function BidSteps(v, scale) return math.floor((tonumber(v) or 0) * scale + 1e-6) end

-- AD-102: true when `player` cannot bid more than `bid`: all of their DKP, or the item's Max Bid.
local function CappedOut(player, bid)
  local m, bw = core.DB.modes, core.BiddingWindow
  local max = bw.maxBid and bw.maxBid:GetNumber() or 0
  local limit = max > 0 and max or nil
  if m.SubZeroBidding ~= true then
    local dkp = tonumber(CommDKP:GetPlayerDKP(player))
    if not dkp then return false end
    if not limit or dkp < limit then limit = dkp end
  end
  if not limit then return false end
  local scale = 10 ^ (tonumber(m.rounding) or 0)
  local top = BidSteps(limit, scale)
  return top > 0 and BidSteps(bid, scale) >= top
end

-- AD-102 §4.8 (BR-102.8): the raid line for a bid accepted as an all-in tie. Same settings as the high-bid line.
local function AnnounceAllInTie(name, bid, rank)
  local m = core.DB.modes
  if not m.AnnounceBid then return end
  local line
  if m.AnnounceBidName then
    line = L["ALLINTIEBIDDER"]:format(name, tostring(bid))
  else
    line = L["ALLINTIEBID"]:format(tostring(bid))
  end
  CommDKP:SendChat(line..SpecTag(rank == 2 and "OS" or "MS"), m.AnnounceRaidWarning and "RAID_WARNING" or "RAID")
end

-- AD-101: other players' bids in the same tier decide. Returns nil when `bid` can still win a copy, else the amount to
-- beat (the N-th best of them) and N.
local function LowBidFloor(rank, name, bid)
  local S, n = CommDKP.SpecTier, Copies()
  local above, tied, values = 0, {}, {}
  for i = 1, #Bids_Submitted do
    local e = Bids_Submitted[i]
    if e and S.Rank(e) == rank and not CommDKP:SamePlayer(e.player, name) then
      local v = tonumber(e.bid) or 0
      values[#values + 1] = v
      if v > bid then above = above + 1 elseif v == bid then tied[#tied + 1] = e end
    end
  end
  if above + #tied < n then return nil end
  if above < n and core.DB.modes.AllowAllInTies == true and CappedOut(name, bid) then   -- AD-102 §4.1
    local all = true
    for i = 1, #tied do
      if not CappedOut(tied[i].player, bid) then all = false; break end
    end
    if all then
      AnnounceAllInTie(name, bid, rank)   -- AD-102 §4.8
      return nil
    end
  end
  table.sort(values, function(a, b) return a > b end)
  return values[n], n
end

-- AD-84 §7.2: p1 snapshot on an entry of a `#P` auction (the latched team). OS with Track OFF: 0 + p1x (en dash).
local function StampP1(e)
  local a = core.AuctionPlus1
  if not (a and type(e) == "table") then return end
  if e.spec == "OS" and not a.track then
    e.p1, e.p1x = 0, true
  else
    e.p1, e.p1x = CommDKP.PlusOne.Count(a.key, e.player, e.spec == "OS" and "OS" or "MS"), nil
  end
end

-- AD-84 §7.2: re-stamp every entry when the team's ledger moved (O(B)). Returns true when it did.
local function RefreshP1()
  local a = core.AuctionPlus1
  if not a then return false end
  local ver = CommDKP.PlusOne.Version(a.key)
  if ver == a.ver then return false end
  a.ver = ver
  for i = 1, #Bids_Submitted do StampP1(Bids_Submitted[i]) end
  return true
end

-- AD-42 §4.2 (E-7) + AD-63 §3.5: bid list sharing, Guild and Community Teams alike: at most one per second (trailing,
-- latest state, in the context that scheduled it); final = true drops the pending flush and sends at once.
local pendingShare = nil                 -- { ctx = context the scheduled flush belongs to }

local function SendBidCopy()
  RefreshP1()                                              -- AD-84: raiders trust the officer's p1
  local copy = {}
  for i = 1, #Bids_Submitted do copy[i] = Bids_Submitted[i] end
  CommDKP.Sync:SendData("CommDKPBidShare", copy)
end

local function ShareBids(final)
  local PRM = CommDKP.PRM
  if final then
    pendingShare = nil
    SendBidCopy()
    return
  end
  local ctx = PRM and PRM:GetExecContext() or nil
  if pendingShare and (pendingShare.ctx == ctx or (PRM and PRM:SameContext(pendingShare.ctx, ctx))) then return end
  local token = { ctx = ctx }
  pendingShare = token
  C_Timer.After(1, function()
    if pendingShare ~= token then return end             -- cancelled by a final flush, or superseded
    pendingShare = nil
    if PRM and token.ctx then PRM:WithContext(token.ctx, SendBidCopy) else SendBidCopy() end
  end)
end

-- AD-63 §3.4 (BR-54.1 / AC-54.1): event-driven repaints are coalesced to one trailing paint per BID_PAINT_DELAY.
local BID_PAINT_DELAY = 1.0
local paint = { scope = 0, req = false, pending = false, dirty = false, gen = 0 }

local function PaintVisible()
  local bw, bi = core.BiddingWindow, core.BidInterface
  return (bw ~= nil and bw:IsShown()) or (bi ~= nil and bi:IsShown())
end

-- Request a paint (event paths). Hidden -> dirty mark only. Otherwise one trailing paint per BID_PAINT_DELAY.
function CommDKP:BidScrollFrame_Request()
  local bw = core.BiddingWindow
  if not (bw and bw.bidTable) then return end
  if not PaintVisible() then paint.dirty = true; return end
  if paint.pending then return end
  paint.pending = true
  paint.gen = paint.gen + 1
  local gen = paint.gen
  if C_Timer and C_Timer.After then
    C_Timer.After(BID_PAINT_DELAY, function()
      if paint.pending and paint.gen == gen then CommDKP:BidScrollFrame_Flush() end
    end)
  else
    CommDKP:BidScrollFrame_Flush()                               -- no timer API (sandbox): paint now
  end
end

-- Runs a pending or dirty paint now (I-63.5). No-op when nothing is owed.
function CommDKP:BidScrollFrame_Flush()
  if not (paint.pending or paint.dirty or paint.req) then return end
  paint.pending, paint.req = false, false
  local bw = core.BiddingWindow
  if bw and bw.bidTable and PaintVisible() then
    CommDKP:BidScrollFrame_Update()                            -- clears paint.dirty
  else
    paint.dirty = true
  end
end

-- AD-42 §4.1: the auction is over. Releases core.AuctionCtx and flushes the final bid list.
local function EndAuctionContext()
  CommDKP:BidScrollFrame_Flush()                               -- AD-63 §3.4.5 (I-63.5): the list is current at auction end
  local ctx = core.AuctionCtx
  core.AuctionCtx = nil
  local PRM = CommDKP.PRM
  if PRM and ctx and PRM:IsPRMContext(ctx) then
    PRM:WithContext(ctx, function()
      -- an award has already emptied the list: with nothing pending, raiders keep what they see (as in Guild Mode)
      if core.DB.modes.BroadcastBids and (pendingShare or #Bids_Submitted > 0) then ShareBids(true) end
    end)
  elseif pendingShare then                                      -- AD-63 §3.5: Guild, a coalesced share is owed
    if core.DB.modes.BroadcastBids then
      if PRM and ctx then PRM:WithContext(ctx, ShareBids, true) else ShareBids(true) end
    else
      pendingShare = nil
    end
  end
end

-- AD-63 §3.1 (BR-54.1): the roll pattern is built once per source string (locale string changes only on reload).
local rollSrc, rollPat
local function RollPattern()
  local src = (GetLocale() == 'deDE') and "%s w\195\188rfelt. Ergebnis: %d (%d-%d)" or RANDOM_ROLL_RESULT
  if src ~= rollSrc then
    local p = string.gsub(src, "[%(%)-]", "%%%1")
    p = string.gsub(p, "%%s", "(.+)")
    rollPat, rollSrc = string.gsub(p, "%%d", "%(%%d+%)"), src
  end
  return rollPat
end

-- AD-86 §2.2: the same pattern for the Loot Council Player `/roll` capture (Session.lua).
function CommDKP:GetRollPattern() return RollPattern() end

-- AD-84 §8.3: `#P` roll capture. Group members only, no roster check (PUGs), 1-100 = MS / 1-99 = OS, a `!bid`
-- declaration beats the range. Logic only: the paint is requested, never done here (AD-63).
local function Plus1_OnRoll(name, roll, low, high)
  local P1, RR = CommDKP.PlusOne, CommDKP.RollRules
  if not P1.InGroup(name) then return end                  -- silent: nearby /roll
  low, high = tonumber(low), tonumber(high)
  if low ~= 1 or (high ~= 100 and high ~= 99) then
    CommDKP:SendChat(P1.Chat(L["PLUS1_DECLINE"]:format(low or 0, high or 0)), "WHISPER", nil, name)
    return
  end
  local lname, dup = name:lower(), false
  for i = 1, #Bids_Submitted do
    local p = Bids_Submitted[i] and Bids_Submitted[i].player
    if type(p) == "string" and p:lower() == lname then dup = true; break end
  end
  if dup then
    CommDKP:SendChat(L["ONLYONEROLLWARN"], "WHISPER", nil, name)
    CommDKP:BidScrollFrame_Request()
    return
  end
  local spec = rollDecl[lname] or (high == 99 and "OS" or "MS")
  local r = tonumber(roll)
  RefreshP1()
  local entry = { player = name, roll = r, range = " ("..low.."-"..high..")", spec = spec }
  StampP1(entry)
  local best = CommDKP.SpecTier.Best(Bids_Submitted, RR.CompareEntries)
  local isTop = (not best) or RR.CompareEntries(entry, best)
  if core.DB.modes.AnnounceBid and isTop then
    local tag = entry.p1x and L["PLUS1_TAG_NOCOUNT"]:format(spec) or L["PLUS1_TAG"]:format(spec, entry.p1)
    local msgTarget = core.DB.modes.AnnounceRaidWarning and "RAID_WARNING" or "RAID"
    local line
    if core.DB.modes.AnnounceBidName then
      line = L["PLUS1_NEWHIGHROLLER"]:format(name, r, tag)
    else
      line = L["PLUS1_NEWHIGHROLL"]:format(r, tag)
    end
    CommDKP:SendChat(P1.Chat(line), msgTarget)
  end
  table.insert(Bids_Submitted, entry)
  local BA = CommDKP.BidAck
  if BA then BA:Sync(name, nil, (OwnAck(name))) end
  if core.DB.modes.BroadcastBids then ShareBids() end
  CommDKP:BidScrollFrame_Request()
end

-- AD-91 §7.6: the one check behind the three bidder entry points. True = a DKP mode refuses a bidder whose Guest Pass
-- ended (even with a roster row) and the bidder has been told. text = the bid message, nil for a captured /roll.
function CommDKP:ClassifyAndRefuse(name, text)
  local Host = CommDKP.Guest and CommDKP.Guest.HostLive
  if not (Host and core.BidInProgress) or type(name) ~= "string" then return false end
  if issecretvalue and (issecretvalue(name) or (text ~= nil and issecretvalue(text))) then return false end
  if core.AuctionPlus1 or CommDKP.RollRules.IsNonDKP(core.DB.modes) then return false end   -- AC-91.34: the PUG path
  if text ~= nil then
    if type(text) ~= "string" or text:find("!bid", 1, true) ~= 1 or not CommDKP:CanManage("bid.run") then return false end
    if CommDKP.SpecTier.ParseBid(text).kind == "cancel" then return false end   -- a withdrawal is not an entry
  end
  name = BidderName(name)
  if Host:Classify(name) ~= "ended" then return false end
  local BA = CommDKP.BidAck
  if BA and BA.ask then BA:NoteRefused(name) end          -- AD-97: answered even when only NAC is sent
  -- NotifyRefused (91-27b) returns true when it sent NAC; otherwise the shipped whisper
  if not (Host.NotifyRefused and Host:NotifyRefused(name, "ended")) then
    CommDKP:SendChat(L["INVALIDPLAYER"], "WHISPER", nil, name)
  end
  return true
end

local function Roll_OnEvent(self, event, arg1, ...)
  if event == "CHAT_MSG_SYSTEM" and core.BidInProgress then
    -- CDKP-003: system text can be a Secret Value in restricted contexts; never pattern-match it.
    if issecretvalue and issecretvalue(arg1) then return end

    -- corrects roll pattern for german clients (local copy: never write to Blizzard's global string, it taints it)
    local pattern = RollPattern()                      -- AD-63 §3.1

    for name, roll, low, high in string.gmatch(arg1, pattern) do
      name = BidderName(name)                          -- AD-13.3 / AD-42 §4.2
      if CommDKP:ClassifyAndRefuse(name) then return end   -- AD-91 §7.6
      if core.AuctionPlus1 then Plus1_OnRoll(name, roll, low, high); return end   -- AD-84 §8.3
      local tbl = CommDKP:GetTable(CommDKP_DKPTable, true)
      local row = RosterRow(tbl, name)                 -- AD-63 §3.2
      if not row then
        -- D-39.B: a non-roster roller is refused BEFORE any range maths indexes the roster row
        CommDKP:SendChat(L["NAMENOTFOUND"], "WHISPER", nil, name)
        -- AD-45 §6.1 / Q-45.4: a team auction also asks the officers about the unlisted roller
        local prm = CommDKP.PRM
        if core.AuctionCtx and core.AuctionCtx.teamId and prm and prm.Raid and prm.Raid.NoteNotOnRoster then
          prm.Raid:NoteNotOnRoster(core.AuctionCtx.teamId, name)
        end
        return
      end
      local dkp = row.dkp
      local lo, hi = CommDKP.RollRules.Range(core.DB.modes.rolls, dkp)      -- D-39.D: the one range
      if tonumber(low) > lo or tonumber(high) > hi then
        CommDKP:SendChat(L["ROLLDECLINED"].." "..lo.."-"..hi..".", "WHISPER", nil, name)
        return
      end

      if core.DB.modes.mode == "Roll Based Bidding" and core.BiddingWindow.cost:GetNumber() > dkp and not core.DB.modes.SubZeroBidding and core.DB.modes.costvalue ~= "Percent" then
        CommDKP:SendChat(L["ROLLNOTACCEPTED"].." "..dkp.." "..L["DKP"]..".", "WHISPER", nil, name)
        return
      end

      local lname, dup = name:lower(), false           -- AD-63 §3.2: O(B) CI scan on the `player` field
      for i = 1, #Bids_Submitted do
        local p = Bids_Submitted[i] and Bids_Submitted[i].player
        if type(p) == "string" and p:lower() == lname then dup = true; break end
      end
      if not dup then
        local r = tonumber(roll)                          -- D-39.A: store and compare numbers, never strings
        local rspec = core.AuctionMsOs and (rollDecl[lname] or "MS") or nil   -- AD-73 §6.3: plain /roll and roll-before-declaration = MS
        local newEntry = {player=name, roll=r, range=" ("..low.."-"..high..")", spec=rspec}
        local isTop                                       -- AD-73 §8.5: no entry outranks the new roll (no stale [1])
        if core.AuctionMsOs then
          local best = CommDKP.SpecTier.Best(Bids_Submitted, CommDKP.RollRules.CompareEntries)
          isTop = (not best) or CommDKP.RollRules.CompareEntries(newEntry, best)
        else
          isTop = not Bids_Submitted[1] or r > CommDKP.RollRules.RollValue(Bids_Submitted[1].roll)
        end
        if core.DB.modes.AnnounceBid and isTop then
          local msgTarget = "RAID";
          if core.DB.modes.AnnounceRaidWarning then
            msgTarget = "RAID_WARNING";
          end

          if not core.DB.modes.AnnounceBidName then
            CommDKP:SendChat(L["NEWHIGHROLL"].." "..r.." ("..low.."-"..high..")"..SpecTag(rspec), msgTarget)
          else
            CommDKP:SendChat(L["NEWHIGHROLLER"].." "..name..": "..r.." ("..low.."-"..high..")"..SpecTag(rspec), msgTarget)
          end
        end
        local entry = newEntry
        if CommDKP.RollRules.IsZeroSumRoll(core.DB.modes) then entry.dkp = dkp end   -- AD-45 §3.3.1
        table.insert(Bids_Submitted, entry)
        local BA = CommDKP.BidAck
        if BA then BA:Sync(name, nil, (OwnAck(name))) end           -- AD-54: roll accepted (Q-49.3)
        if core.DB.modes.BroadcastBids then
          ShareBids()
        end
      else
        CommDKP:SendChat(L["ONLYONEROLLWARN"], "WHISPER", nil, name)
      end
      CommDKP:BidScrollFrame_Request()                 -- AD-63 §3.4.4
    end
  end
end

-- AD-97 §3.2: every roll is answered, also one that changes nothing. A line that is not a roll sends no whisper.
do
  local inner = Roll_OnEvent
  Roll_OnEvent = function(self, event, arg1, ...)
    local BA = CommDKP.BidAck
    if event ~= "CHAT_MSG_SYSTEM" or not core.BidInProgress or not (BA and BA.Answering)
        or (issecretvalue and issecretvalue(arg1)) then return inner(self, event, arg1, ...) end
    return BA:Answering("roll", nil, nil, function() inner(self, event, arg1) end)
  end
end

local function BidCmd(...)
  local _, cmd = string.split(" ", ..., 2)

  if tonumber(cmd) then
    cmd = tonumber(cmd) -- converts it to a number if it's a valid numeric string
  elseif cmd then
    cmd = cmd:trim()
  end

  return cmd;
end

-- AD-84 §7.3: the `#P` `!bid` reply (any sender; no DKP roster gate). Outside the whisper body on purpose (§8.4).
local function Plus1RollReply(pb, name)
  if pb.kind ~= "spec" or not pb.spec then return L["PLUS1_HOWTO"] end
  local key, e = name:lower(), nil
  for i = 1, #Bids_Submitted do
    local p = Bids_Submitted[i] and Bids_Submitted[i].player
    if type(p) == "string" and p:lower() == key then e = Bids_Submitted[i]; break end
  end
  local declared = (L["PLUS1_DECLARED"]):format(L["MSOS_" .. pb.spec])
  if not e then
    rollDecl[key] = pb.spec
    return declared
  elseif pb.spec == (CommDKP.SpecTier.Rank(e) == 2 and "OS" or "MS") then
    return declared                                          -- idempotent
  elseif pb.spec == "OS" then
    e.spec = "OS"; rollDecl[key] = "OS"                      -- D-73.10: a captured roll may only drop MS -> OS
    StampP1(e)
    local BA = CommDKP.BidAck
    if BA then BA:Sync(e.player, nil, (OwnAck(e.player))) end
    if core.DB.modes.BroadcastBids then ShareBids() end
    CommDKP:BidScrollFrame_Request()
    return declared
  end
  return L["MSOS_ROLLLOCKED"]
end

function CommDKP_CHAT_MSG_WHISPER(text, ...)
  local name = ...;
  -- CDKP-003 (AC-3): refuse Secret Value text/sender before any string operation.
  if issecretvalue and (issecretvalue(text) or (name ~= nil and issecretvalue(name))) then
    if core.IsOfficer then CommDKP:Print(L["BIDDINGLOCKED"]) end
    return
  end
  local cmd;
  local dkp;
  local seconds;
  local response = L["ERRORPROCESSING"];
  
  mode = core.DB.modes.mode;

  -- AD-42 §4.2: a Community Team uses the canonical name and never scans the guild roster (B-21)
  local PRM = CommDKP.PRM
  local inTeam = PRM and PRM:IsPRMContext(PRM:GetExecContext())
  if inTeam then
    name = PRM.Store.CanonicalName(name) or name
  else
    name = CommDKP:StripRealm(name) or name   -- AD-9.6: removes server name from name if exists
    name = CommDKP:ResolveRosterName(name) or name   -- AD-13.3: multi-word Forever names
  end

  if string.find(text, "!bid") == 1 and CommDKP:CanManage("bid.run") then
    if core.BidInProgress then
      -- AD-45 §6.2 (Q-45.6): in a roll auction !bid never inserts or charges; it replies with the roll range
      local R = CommDKP.RollRules
      if R.CapturesRolls(core.DB.modes) then
        local reply
        local pb = CommDKP.SpecTier.ParseBid(text)        -- AD-73 §6.3
        if pb.kind == "cancel" then
          reply = L["ROLLNOCANCEL"]
        elseif core.AuctionPlus1 then
          reply = Plus1RollReply(pb, name)                -- AD-84 §7.3
        else
          local d = tonumber(CommDKP:GetPlayerDKP(name))
          if not d then
            reply = L["INVALIDPLAYER"]
          else
            local lo, hi = R.Range(core.DB.modes.rolls, d)
            if core.AuctionMsOs and pb.kind == "spec" and pb.spec then
              local key, e = name:lower(), nil
              for i = 1, #Bids_Submitted do               -- CI scan on `player`, as Roll_OnEvent
                local p = Bids_Submitted[i] and Bids_Submitted[i].player
                if type(p) == "string" and p:lower() == key then e = Bids_Submitted[i]; break end
              end
              local specLabel = L["MSOS_" .. pb.spec]
              if not e then
                rollDecl[key] = pb.spec
                reply = (L["MSOS_ROLLSPEC"]):format(specLabel, lo, hi)
              elseif pb.spec == (CommDKP.SpecTier.Rank(e) == 2 and "OS" or "MS") then
                reply = (L["MSOS_ROLLSPEC"]):format(specLabel, lo, hi)      -- idempotent
              elseif pb.spec == "OS" then
                e.spec = "OS"; rollDecl[key] = "OS"       -- D-73.10: a captured roll may only drop MS -> OS
                if core.DB.modes.BroadcastBids then ShareBids() end
                CommDKP:BidScrollFrame_Request()
                reply = (L["MSOS_ROLLSPEC"]):format(specLabel, lo, hi)
              else
                reply = L["MSOS_ROLLLOCKED"]              -- OS -> MS after rolling: refused
              end
            else
              reply = (L["ROLLUSERANDOM"]):format(lo, hi)
            end
          end
        end
        CommDKP:SendChat(reply, "WHISPER", nil, name)
        return
      end
      -- AD-73 §7.2: `!bid` grammar through SpecTier.ParseBid. Tier tokens are parsed and discarded when the auction is not #S (D-73.5).
      local pb = CommDKP.SpecTier.ParseBid(text)
      local isStatic = (mode == "Static Item Values") or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")
      local bidSpec = core.AuctionMsOs and (pb.spec or "MS") or nil
      local badTier = core.AuctionMsOs and pb.kind == "bad" and pb.sawSpec
      if pb.kind == "cancel" then
        cmd = "cancel"
      elseif pb.kind == "bad" then
        cmd = "invalid"                                  -- not a number: alpha.5's BIDDENIEDINVALID path (Min); Static ignores it
      else
        cmd = pb.amount
      end
      if isStatic and cmd ~= "cancel" then
        cmd = nil;
      end
      if cmd == "cancel" and core.DB.modes.mode ~= "Roll Based Bidding" then
        local flagCanceled = false
        for i=1, #Bids_Submitted do           -- !bid cancel will cancel their bid
          if Bids_Submitted[i] and CommDKP:SamePlayer(Bids_Submitted[i].player, name) then
            table.remove(Bids_Submitted, i)
            if core.DB.modes.BroadcastBids then
              ShareBids()
            end
            CommDKP:BidScrollFrame_Update()
            response = L["BIDCANCELLED"]
            flagCanceled = true
            --CommDKP:SendChat(response, "WHISPER", nil, name)
            --return;
          end
        end
        if not flagCanceled then
          response = L["NOTSUBMITTEDBID"]
        end
      elseif cmd == "cancel" and core.DB.modes.mode == "Roll Based Bidding" then
        response = L["CANTCANCELROLL"]
      end
      dkp = tonumber(CommDKP:GetPlayerDKP(name))
      if not dkp then    -- exits function if player is not on the DKP list
        -- AD-43 §6.1 (BR-37.3): officers are asked about an unlisted group member; may send NOROSTER, never an op
        if inTeam and cmd ~= "cancel" and PRM.Raid and core.AuctionCtx and PRM:IsPRMContext(core.AuctionCtx) then
          PRM.Raid:NoteNotOnRoster(core.AuctionCtx.teamId, name)
        end
        CommDKP:SendChat(L["INVALIDPLAYER"], "WHISPER", nil, name)
        return
      end
      if isStatic and badTier then                         -- AD-73 A-7: an ambiguous tier is refused, never guessed
        CommDKP:SendChat(L["BIDDENIEDINVALID"], "WHISPER", nil, name)
        return
      end

      if (tonumber(cmd) and (core.BiddingWindow.maxBid == nil or tonumber(cmd) <= core.BiddingWindow.maxBid:GetNumber() or core.BiddingWindow.maxBid:GetNumber() == 0)) or ((mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")) and not cmd) then
        if dkp then
          if (cmd and cmd <= dkp) or (core.DB.modes.SubZeroBidding == true and dkp >= 0) or (core.DB.modes.SubZeroBidding == true and core.DB.modes.AllowNegativeBidders == true) or (mode == "Static Item Values" and dkp > 0 and (dkp > core.BiddingWindow.cost:GetNumber() or core.DB.modes.SubZeroBidding == true or core.DB.modes.costvalue == "Percent")) or ((mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") and not cmd) then
            if (cmd and core.BiddingWindow.minBid and tonumber(core.BiddingWindow.minBid:GetNumber()) <= cmd) or mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid" and cmd >= core.BiddingWindow.minBid:GetNumber()) then
              local own, ownIdx                                   -- AD-73 §7.4: the player's single entry
              for i=1, #Bids_Submitted do
                if Bids_Submitted[i] and CommDKP:SamePlayer(Bids_Submitted[i].player, name) then own, ownIdx = Bids_Submitted[i], i; break end
              end
              local S = CommDKP.SpecTier
              local newRank = (bidSpec == "OS") and 2 or 1
              if not isStatic then
                if own and S.Rank(own) == newRank and (tonumber(own.bid) or 0) >= cmd then   -- same tier: alpha.5 "must be higher"
                  CommDKP:SendChat(L["BIDEQUALORLESS"], "WHISPER", nil, name)
                  return
                end
                local declined
                if core.DB.modes.DeclineLowerBids then       -- AD-101: declines a bid that cannot win a copy in its tier
                  local beat, copies = LowBidFloor(newRank, name, cmd)
                  if beat then
                    declined = true
                    response = copies > 1 and L["BIDDECLINED_COPIES"]:format(copies, tostring(beat)) or "Bid Declined! Current highest bid is "..beat;
                  end
                end
                if not declined then
                  if ownIdx then table.remove(Bids_Submitted, ownIdx) end   -- a different tier replaces at any valid amount (D-73.6)
                  local newEntry = {player=name, bid=cmd, spec=bidSpec}
                  local best = S.Best(Bids_Submitted, InnerBid)
                  if core.DB.modes.AnnounceBid and ((not best) or S.Compare(newEntry, best, InnerBid)) then
                    local msgTarget = "RAID";
                    if core.DB.modes.AnnounceRaidWarning then
                      msgTarget = "RAID_WARNING";
                    end

                    if not core.DB.modes.AnnounceBidName then
                      CommDKP:SendChat(L["NEWHIGHBID"].." "..cmd.." DKP"..SpecTag(bidSpec), msgTarget)
                    else
                      CommDKP:SendChat(L["NEWHIGHBIDDER"].." "..name.." ("..cmd.." DKP)"..SpecTag(bidSpec), msgTarget)
                    end
                  end
                  table.insert(Bids_Submitted, newEntry)
                  response = L["YOURBIDOF"].." "..cmd.." "..L["DKPWASACCEPTED"].."."
                end
                if core.DB.modes.BroadcastBids then
                  ShareBids()
                end
                if not declined and Timer ~= 0 and Timer > (core.BiddingWindow.bidTimer:GetText() - 10) and core.DB.modes.AntiSnipe > 0 then
                  seconds = core.BiddingWindow.bidTimer:GetText().."{"..core.DB.modes.AntiSnipe
                  if core.BiddingWindow.maxBid:GetNumber() ~= 0 then
                    CommDKP:BroadcastBidTimer(seconds, core.BiddingWindow.item:GetText().." Min Bid: "..core.BiddingWindow.minBid:GetText().." Max Bid: "..core.BiddingWindow.maxBid:GetText(), core.BiddingWindow.itemIcon:GetTexture());
                  else
                    CommDKP:BroadcastBidTimer(seconds, core.BiddingWindow.item:GetText().." Min Bid: "..core.BiddingWindow.minBid:GetText(), core.BiddingWindow.itemIcon:GetTexture());
                  end
                end
              else
                if own then                                  -- R-73-2: never a second entry; a tier change flips the one entry
                  if core.AuctionMsOs and own.spec ~= bidSpec then
                    own.spec = bidSpec
                    if core.DB.modes.BroadcastBids then ShareBids() end
                  end
                  response = L["BIDWASACCEPTED"]
                else
                  local newEntry = {player=name, dkp=dkp, spec=bidSpec}
                  local best = S.Best(Bids_Submitted, InnerDkp)
                  if core.DB.modes.AnnounceBid and ((not best) or S.Compare(newEntry, best, InnerDkp)) then
                    local msgTarget = "RAID";
                    if core.DB.modes.AnnounceRaidWarning then
                      msgTarget = "RAID_WARNING";
                    end

                    if not core.DB.modes.AnnounceBidName then
                      CommDKP:SendChat(L["NEWHIGHBID"].." "..dkp.." DKP"..SpecTag(bidSpec), msgTarget)
                    else
                      CommDKP:SendChat(L["NEWHIGHBIDDER"].." "..name.." ("..dkp.." DKP)"..SpecTag(bidSpec), msgTarget)
                    end
                  end
                  table.insert(Bids_Submitted, newEntry)
                  if core.DB.modes.BroadcastBids then
                    ShareBids()
                  end
                  response = L["BIDWASACCEPTED"]

                  if Timer ~= 0 and Timer > (core.BiddingWindow.bidTimer:GetText() - 10) and core.DB.modes.AntiSnipe > 0 then
                    seconds = core.BiddingWindow.bidTimer:GetText().."{"..core.DB.modes.AntiSnipe
                    CommDKP:BroadcastBidTimer(seconds, core.BiddingWindow.item:GetText().." Extended", core.BiddingWindow.itemIcon:GetTexture());
                  end
                end
              end
              CommDKP:BidScrollFrame_Update()
            else
              response = L["BIDDENIEDMINBID"].." "..core.BiddingWindow.minBid:GetNumber().."!"
            end
          elseif core.DB.modes.SubZeroBidding == true and dkp < 0 then
            response = L["BIDDENIEDNEGATIVE"].." ("..dkp.." "..L["DKP"]..")."
          else
            response = L["BIDDENIEDONLYHAVE"].." "..dkp.." "..L["DKP"]
          end
        end
      elseif not cmd and (mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid")) then
        response = L["BIDDENIEDNOVALUE"]
      elseif cmd ~= "cancel" and (tonumber(cmd) and tonumber(cmd) > core.BiddingWindow.maxBid:GetNumber()) then
        response = L["BIDDENIEDEXCEEDMAX"].." "..core.BiddingWindow.maxBid:GetNumber().." "..L["DKP"].."."
      else
        if cmd ~= "cancel" then
          response = L["BIDDENIEDINVALID"]
        end
      end
      CommDKP:SendChat(response, "WHISPER", nil, name)
    else
      CommDKP:SendChat(L["NOBIDINPROGRESS"], "WHISPER", nil, name)
    end
  elseif string.find(text, "!dkp") == 1 and CommDKP:CanManage("any.officer") then
    cmd = tostring(BidCmd(text))

    if cmd and cmd:gsub("%d+", "") == "" then
      return CommDKP_CHAT_MSG_WHISPER("!bid "..cmd, name)
    elseif cmd and strtrim(cmd) ~= "nil" and strtrim(cmd) ~= "" then    -- allows command if it has content
      cmd = strtrim(cmd)                                  -- AD-15.4(b): keep the inner First/Last space
      if not inTeam then cmd = CommDKP:ResolveRosterName(cmd) or cmd end   -- a team resolves on its own roster
      CommDKP:WhisperAvailableDKP(name, cmd);
      return;
    else
      CommDKP:WhisperAvailableDKP(name);
      return;
    end

    CommDKP:SendChat(response, "WHISPER", nil, name)
  end


end

-- AD-54 §5.1.2: accepted-bid acknowledgement around the handler above (installed once). The body is unchanged.
do
  local body = CommDKP_CHAT_MSG_WHISPER
  local depth = 0                                           -- `!dkp <n>` re-enters the global: one ack, from the outer call
  local function WithStack(e) return (debugstack and (tostring(e) .. "\n" .. debugstack(2))) or e end
  CommDKP_CHAT_MSG_WHISPER = function(text, ...)
    local sender, BA = ..., CommDKP.BidAck
    if depth > 0 or not (BA and core.BidInProgress and BA:IsOpen()) or type(text) ~= "string" or type(sender) ~= "string"
        or (issecretvalue and (issecretvalue(text) or issecretvalue(sender))) then
      return body(text, ...)
    end
    local n, args = select("#", ...), { ... }
    local before, beforeName = OwnAck(sender)
    depth = depth + 1
    local ok, err = xpcall(function() body(text, unpack(args, 1, n)) end, WithStack)
    depth = depth - 1
    if not ok then error(err, 0) end                        -- identical failure behaviour (F-54.2)
    local after, afterName = OwnAck(sender)
    BA:Sync(afterName or beforeName or BidderName(sender), before, after)
  end
end

-- AD-63 §3.4.3 (BR-54.1): one coalesced repaint per bid event. Wraps the AD-54 wrapper; neither it nor the body changes.
do
  local inner = CommDKP_CHAT_MSG_WHISPER
  local function WithStack(e) return (debugstack and (tostring(e) .. "\n" .. debugstack(2))) or e end
  CommDKP_CHAT_MSG_WHISPER = function(...)
    local n, args = select("#", ...), { ... }
    -- AD-91 §7.6: here, ahead of the ack wrapper, because the handler body is pinned; `!dkp <n>` re-enters through it
    if type(args[1]) == "string" and CommDKP:ClassifyAndRefuse(args[2], args[1]) then return end
    paint.scope = paint.scope + 1
    local ok, err = xpcall(function() return inner(unpack(args, 1, n)) end, WithStack)
    paint.scope = paint.scope - 1
    if paint.scope == 0 and paint.req then paint.req = false; CommDKP:BidScrollFrame_Request() end
    if not ok then error(err, 0) end
  end
end

-- AD-42 §4.2: a !dkp argument on the executing team's roster: exact name, else case-insensitive full name, else a
-- unique first word (E-2). nil when nothing (or more than one first name) matches.
local function FindTeamRow(arg)
  local want, oneWord = arg:lower(), not arg:find(" ", 1, true)
  local full, first, hits = nil, nil, 0
  for _, row in ipairs(CommDKP:GetTable(CommDKP_DKPTable, true)) do
    local player = type(row) == "table" and row.player
    if type(player) == "string" then
      if player == arg then return row end
      local lp = player:lower()
      if lp == want then full = full or row
      elseif oneWord and lp:match("^(%S+)") == want then first, hits = row, hits + 1 end
    end
  end
  if full then return full end
  if hits == 1 then return first end
end

-- The v1.0.0 Roll Based Bidding range text for a balance, from the executing context's roll settings.
local function RollRangeText(dkp)
  local rolls = core.DB.modes.rolls
  local perc = ""
  if rolls.UsePerc then perc = " ("..rolls.min.."% - "..rolls.max.."%)" end
  local lo, hi = CommDKP.RollRules.Range(rolls, dkp)   -- D-39.D: the range the capture enforces
  return L["USE"].." /random "..lo.."-"..hi.." "..L["TOBID"].." "..perc.."."
end

local function TeamLabel(team)
  local name = team and team.meta and team.meta.name
  return name and W.StripEscapes(name) or L.PRMTEAMFALLBACK or "Community Team"
end

local function SharesOthers(team)
  return not (team and team.db and team.db.prm and team.db.prm.allowDkpOthers == false)
end

local MAX_OTHER_TEAMS = 2

-- Up to MAX_OTHER_TEAMS rows from my other active teams where I am an officer, sorted by team name.
local function OtherTeamBalances(PRM, activeId, target, own)
  local found = {}
  for _, teamId in ipairs(PRM.Store:ListTeamIds()) do
    local ctx = teamId ~= activeId and PRM:TeamContext(teamId)
    if ctx and CommDKP:CanManage("any.officer", nil, ctx) then          -- false unless active and I am an officer
      local team = PRM:ResolveTeam(teamId)
      if own or SharesOthers(team) then
        local dkp = PRM:WithContext(ctx, function()
          local row = FindTeamRow(target)
          if row and row.player:lower() == target:lower() then return CommDKP_round(row.dkp, core.DB.modes.rounding) end
        end)
        if dkp then found[#found + 1] = { name = TeamLabel(team), id = teamId, dkp = dkp } end
      end
    end
  end
  table.sort(found, function(a, b)
    local x, y = a.name:lower(), b.name:lower()
    if x ~= y then return x < y end
    return a.id < b.id
  end)
  for i = #found, MAX_OTHER_TEAMS + 1, -1 do found[i] = nil end
  return found
end

-- AD-42 §4.3 (BR-36.5, AC-36.7): !dkp answered from the active Community Team. Guild data is never appended.
local function WhisperTeamDKP(PRM, name, cmd)
  local ctx = PRM:GetExecContext()
  local team = PRM:ResolveTeam(ctx.teamId)
  if not team then return end
  local asker = PRM.Store.CanonicalName(name) or name
  local target = PRM.Store.CanonicalName(cmd or asker) or cmd or asker
  local row = FindTeamRow(target)
  if row then target = row.player end
  local own = target:lower() == asker:lower()
  local function reply(line) CommDKP:SendChat(line, "WHISPER", nil, name) end

  if not own and not SharesOthers(team) then            -- the same line whether or not the target exists
    reply((L.PRMDKP_PRIVATE or "CommunityDKP: %s does not share other players' DKP."):format(TeamLabel(team)))
    return
  end
  if not row then
    reply("CommunityDKP: "..L["PLAYERNOTFOUND"])
    return
  end
  reply((L.PRMDKP_HAS or "CommunityDKP: %s has %s DKP in %s."):format(
    W.StripEscapes(row.player), tostring(CommDKP_round(row.dkp, core.DB.modes.rounding)), TeamLabel(team)))
  if own and CommDKP.RollRules.IsRollCapture(core.DB.modes) then
    reply("CommunityDKP: "..RollRangeText(row.dkp))
  end
  for _, other in ipairs(OtherTeamBalances(PRM, ctx.teamId, target, own)) do
    reply((L.PRMDKP_OTHERTEAM or "CommunityDKP: [%s] %s DKP."):format(other.name, tostring(other.dkp)))
  end
end

function CommDKP:WhisperAvailableDKP(name, cmd)
  if CommDKP.RollRules and CommDKP.RollRules.IsNonDKP(core.DB.modes) then   -- AD-85 §6/§9 (85H) / AD-86: no DKP
    CommDKP:SendChat(CommDKP:NonDKPBlockedText(), "WHISPER", nil, name)
    return
  end
  local PRM = CommDKP.PRM
  if PRM and PRM:IsPRMContext(PRM:GetExecContext()) then return WhisperTeamDKP(PRM, name, cmd) end
  local cmd = cmd or name;
  
  local teams = CommDKP:GetGuildTeamList(true);
  local response = "";
  local playerFound = false;
  local currentTeam = CommDKP:GetCurrentTeamIndex();

  for k, v in pairs(teams) do
    local teamIndex = tostring(v.index);
    local team = v
    local minimum;
    local maximum;
    local range = "";
    local perc = "";

    local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex), cmd, "player")

    if search and not playerFound then
      -- CommunityDKP: Kyliee
      local playerResponse = "CommunityDKP: "..CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex)[search[1][1]].player;
      CommDKP:SendChat(playerResponse, "WHISPER", nil, name)
      playerFound = true;
    end

    if CommDKP.RollRules.IsRollCapture(core.DB.modes) and search then
      local rolls = core.DB.modes.rolls
      if rolls.UsePerc then perc = " ("..rolls.min.."% - "..rolls.max.."%)" end
      local lo, hi = CommDKP.RollRules.Range(rolls, CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex)[search[1][1]].dkp)   -- D-39.D
      range = range.." "..L["USE"].." /random "..lo.."-"..hi.." "..L["TOBID"].." "..perc..".";
    end

    if search and playerFound then
      -- [Laughing Jester Tavern] 213 DKP Available
      -- [The Red Hand] 123 DKP Available
      response = "["..team.name.."] "..CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex)[search[1][1]].dkp.." "..L["DKPAVAILABLE"];
      CommDKP:SendChat(response, "WHISPER", nil, name)
      if teamIndex == currentTeam then
        if CommDKP:SamePlayer(name, cmd) then      -- AD-45 §2.7
          CommDKP:SendChat(range, "WHISPER", nil, name)
        end
      end
    end
  end
  if not playerFound then
    response = "CommunityDKP: "..L["PLAYERNOTFOUND"]
    CommDKP:SendChat(response, "WHISPER", nil, name)
  end
  return;
end

function CommDKP:GetItemPrice(itemLink)
  if CommDKPApi.pricelist == nil then
    return nil
  end

  return CommDKPApi.pricelist:GetItemPrice(itemLink)
end

function CommDKP:GetItemLocBid(from, itemLink)
  local _,_,_,_,_,_,_,_,loc = C_Item.GetItemInfo(itemLink);

  if loc == "INVTYPE_HEAD" then
    return from.Head
  elseif loc == "INVTYPE_NECK" then
    return from.Neck
  elseif loc == "INVTYPE_SHOULDER" then
    return from.Shoulders
  elseif loc == "INVTYPE_CLOAK" then
    return from.Cloak
  elseif loc == "INVTYPE_CHEST" or loc == "INVTYPE_ROBE" then
    return from.Chest
  elseif loc == "INVTYPE_WRIST" then
    return from.Bracers
  elseif loc == "INVTYPE_HAND" then
    return from.Hands
  elseif loc == "INVTYPE_WAIST" then
    return from.Belt
  elseif loc == "INVTYPE_LEGS" then
    return from.Legs
  elseif loc == "INVTYPE_FEET" then
    return from.Boots
  elseif loc == "INVTYPE_FINGER" then
    return from.Ring
  elseif loc == "INVTYPE_TRINKET" then
    return from.Trinket
  elseif loc == "INVTYPE_WEAPON" or loc == "INVTYPE_WEAPONMAINHAND" or loc == "INVTYPE_WEAPONOFFHAND" then
    return from.OneHanded
  elseif loc == "INVTYPE_2HWEAPON" then
    return from.TwoHanded
  elseif loc == "INVTYPE_HOLDABLE" or loc == "INVTYPE_SHIELD" then
    return from.OffHand
  elseif loc == "INVTYPE_RANGED" or loc == "INVTYPE_THROWN" or loc == "INVTYPE_RANGEDRIGHT" or loc == "INVTYPE_RELIC" then
    return from.Range
  else
    local BS = CommDKP.BidSlots                    -- AD-95: Recipes / Tier Tokens, else Other
    if BS then return BS.Value(from, (BS.Of(itemLink))) end
    return from.Other
  end
end

function CommDKP:GetMinBid(itemLink)
  local itemPrice = CommDKP:GetItemPrice(itemLink);
  if itemPrice then
    return itemPrice.minBid
  end

  return CommDKP:GetItemLocBid(core.DB.MinBidBySlot, itemLink)
end

function CommDKP:GetMaxBid(itemLink)
  local itemPrice = CommDKP:GetItemPrice(itemLink);
  if itemPrice then
    return itemPrice.maxBid
  end

  return CommDKP:GetItemLocBid(core.DB.MaxBidBySlot, itemLink)
end

-- AD-73 §10.2: MS/OS state of the Bidding window. A running auction reads its latch (core.AuctionMsOs); with no
-- auction (or once it ended and the list is still up) the live toggle decides.
local function WindowMsOs()
  if core.BidInProgress then return core.AuctionMsOs and true or false end
  if core.AuctionMsOs then return true end
  if CommDKP.RollRules.IsPlusOne(core.DB.modes) then return true end   -- AD-84 §9.4: #P always shows the Spec column
  return CommDKP.SpecTier.Enabled(core.DB.modes)
end

-- AD-84 §9.4: `#P` layout of the Bidding window. A running (or just ended) auction reads its latch, else the live mode.
local function WindowP1()
  if core.AuctionPlus1 then return true end
  if core.BidInProgress then return false end
  return CommDKP.RollRules.IsPlusOne(core.DB.modes) and true or false
end

local EN_DASH = "\226\128\147"

-- AD-73 §10.2 (U-69.3): pooled row cell widths for the Spec column. Only reached from ApplyBidHeaders when the layout key changes.
local function ApplyBidRowWidths(f, msos, style, p1)
  local rows = f and f.bidTable and f.bidTable.Rows
  if not rows then return end
  local wide = (style == "static")
  for i = 1, #rows do
    local r = rows[i]
    local s1, s2 = r.Strings[1], r.Strings[2]
    r.cdkpNameW = nil                                            -- AD-91: the widths below replace any chip-narrowed one
    s2:ClearAllPoints()
    r.Spec:ClearAllPoints()
    r.P1:ClearAllPoints()
    r.Strings[3]:SetShown(not p1)
    if p1 then                                                   -- AD-84 §9.4: Player 136 | Spec 34 | +1 52 | Roll 130
      s1:SetWidth(112)
      s2:SetWidth(130)
      s2:SetPoint("LEFT", r, "LEFT", 222, 0)
      r.Spec:SetPoint("CENTER", r, "LEFT", 153, 0)
      r.P1:SetPoint("CENTER", r, "LEFT", 196, 0)
    elseif msos then
      s2:SetWidth(width/4)
      s1:SetWidth(wide and 219 or 131)
      s2:SetPoint("LEFT", r, "LEFT", 175, 0)
      r.Spec:SetPoint("RIGHT", wide and r.Strings[3] or s2, "LEFT", -6, 0)
    else
      s2:SetWidth(width/4)
      s1:SetWidth((width/2)-10)                                  -- shipped geometry
      s2:SetPoint("LEFT", s1, "RIGHT", -9, 0)
    end
  end
end

-- AD-45 §6.6: header widths and labels follow the style of the current mode (roll / min / static). Re-run on every
-- window open so a switch between Static, Roll Based Bidding and Zero Sum Roll needs no reload.
local function ApplyBidHeaders(f)
  local hb = f and f.BidHeaderButtons
  if not hb then return end
  local style = CommDKP.RollRules.BidStyle(core.DB.modes)
  local wide = (style == "static")
  local msos = WindowMsOs()
  local p1 = WindowP1()
  local key = style .. (msos and "|S" or "") .. (p1 and "|P" or "")
  if f.cdkpLayoutKey ~= key then                                 -- AD-73: recompute only when msos or the style changes
    f.cdkpLayoutKey, f.cdkpLayoutMs, f.cdkpLayoutP1 = key, msos, p1
    if p1 then                                                   -- AD-84 §9.4: "plus1" layout key
      hb.player:SetSize(136, height)
      hb.bid:SetSize(52, height)
      hb.dkp:SetSize(130, height)
    elseif msos then
      hb.player:SetSize(wide and 229 or 141, height)
      hb.bid:SetSize(wide and 0 or 88, height)
      hb.dkp:SetSize(88, height)
    else
      hb.player:SetSize(wide and ((width*0.75)-1) or ((width/2)-1), height)
      hb.bid:SetSize(wide and 0 or ((width/4)-1), height)        -- hidden but still the dkp header's anchor: no width
      hb.dkp:SetSize((width/4)-1, height)
    end
    hb.bid:ClearAllPoints()
    hb.bid:SetPoint("LEFT", hb.player, "RIGHT", msos and 34 or 0, 0)
    if f.BidHeaderSpec then
      f.BidHeaderSpec:ClearAllPoints()
      f.BidHeaderSpec:SetPoint("CENTER", hb.player, "RIGHT", 17, 0)
      f.BidHeaderSpec:SetShown(msos)
    end
    if f.BidsCard and f.BidsCard.SetNote then                    -- AD-84 §9.4 / U-81.14: active team caption
      local a = core.AuctionPlus1
      local tk = a and a.key or (p1 and CommDKP.PlusOne.TeamKey(core.AuctionCtx) or nil)
      f.BidsCard:SetNote(p1 and tk and (L["PLUS1_TEAMSTRIP_TEAM"]):format(CommDKP.PlusOne.TeamName(tk)) or "")
    end
    ApplyBidRowWidths(f, msos, style, p1)
  end
  hb.bid:SetShown(not wide)
  if hb.bid.t then
    hb.bid.t:SetShown(not wide)
    if p1 then hb.bid.t:SetText(L["PLUS1_COL"])
    elseif style == "min" then hb.bid.t:SetText(L["BID"])
    elseif style == "roll" then hb.bid.t:SetText(L["PLAYERROLL"]) end
  end
  if hb.dkp.t then
    if p1 then hb.dkp.t:SetText(L["ROLL"])
    elseif style == "min" then hb.dkp.t:SetText(L["TOTALDKP"])
    elseif style == "roll" then hb.dkp.t:SetText(L["EXPECTEDROLL"])
    else hb.dkp.t:SetText(L["DKP"]) end
  end
end

-- AD-98 §6.4: the xN Bidding window. Everything is painted from MultiDrop.state; x1 shows only the Copies stepper.
local ApplyBidControls, PaintMultiFooter

-- Feeds the current bids into the proposal (once per bid paint), then repaints panel, Confirm and this window.
local function SyncMulti()
  local MD, UI, bw = CommDKP.MultiDrop, CommDKP.MultiDropUI, core.BiddingWindow
  if not (MD and UI and bw and bw.minBid) then return end
  if MD:N() > 1 then
    MD.Update(Bids_Submitted, UI.Options(bw.minBid:GetNumber(), bw.maxBid:GetNumber(), bw.cost:GetNumber()))
  end
  UI.Refresh()                                   -- calls CommDKP:PaintMultiBidding()
end

local function SetCopies(n)
  local MD = CommDKP.MultiDrop
  local s = MD and MD.state
  if s and not s.started and not core.BidInProgress then MD.SetN(n) end
  CommDKP:BidScrollFrame_Update()
end

local function PaintMultiHead(bw, n)
  local s = CommDKP.MultiDrop.state
  if bw.Copies then
    bw.Copies:SetValue(s and s.n or 1, s ~= nil and not s.started and not core.BidInProgress, s and s.found or 1)
  end
  if n > 1 then
    if not bw.CopyChip then
      bw.CopyChip = CommDKP.MultiDropUI.CreateChip(bw.item:GetParent())
      bw.CopyChip:SetPoint("LEFT", bw.itemIcon, "RIGHT", 8, 0)
    end
    bw.CopyChip:SetCount(n)
    bw.item:ClearAllPoints()
    bw.item:SetPoint("LEFT", bw.CopyChip, "RIGHT", 6, 0)
    bw.item:SetSize(268, 28)
    bw.StartBidding:SetText(L["MULTI_AWARD_BTN"]:format(n))
    bw.cdkpMultiHead = true
  elseif bw.cdkpMultiHead then
    bw.cdkpMultiHead = nil
    bw.CopyChip:Hide()
    bw.item:ClearAllPoints()
    bw.item:SetPoint("LEFT", bw.itemIcon, "RIGHT", 8, 0)
    bw.item:SetSize(300, 28)
    bw.StartBidding:SetText(L["AWARDITEM"])
  end
end

local function MultiTotalText(s)
  local filled, total = 0, 0
  for k = 1, s.n do
    local slot = s.slots[k]
    if slot then filled, total = filled + 1, total + (tonumber(slot.price) or 0) end
  end
  if filled == 0 and #Bids_Submitted == 0 then return L["MULTI_FOOT_NOBIDS"] end
  local key = filled < s.n and "MULTI_FOOT_SHORT" or "MULTI_FOOT_WINNERS"
  if s.opts.dkp == false then
    key = key.."_NODKP"
    if filled < s.n then return L[key]:format(filled, s.n) end
    return L[key]:format(filled)
  end
  local sum = tostring(total)
  if s.opts.style ~= "min" and core.DB.modes.costvalue == "Percent" then sum = sum.."%" end
  if filled < s.n then return L[key]:format(filled, s.n, sum) end
  return L[key]:format(filled, sum)
end

-- D-98.7: from Start on the winners total takes the Item Cost box's place (before Start the box is the price).
PaintMultiFooter = function(f)
  local MD = CommDKP.MultiDrop
  local s = MD and MD:N() > 1 and MD.state
  if s and s.started then
    if not f.MultiTotal then
      f.MultiTotal = W.CreateText(f.cdkpFt, "body", nil, "LEFT")
      f.MultiTotal:SetPoint("LEFT", f.cdkpFt, "LEFT", W.PAD, 0)
    end
    if f.CustomMinBid:GetParent() == f.cdkpFt and f.CustomMinBid:IsShown() then
      f.cdkpHidCustom = true
      f.CustomMinBid:Hide()
    end
    f.cost:Hide(); f.costHeader:Hide(); f.cost.perc:Hide()
    f.MultiTotal:SetText(MultiTotalText(s))
    f.MultiTotal:Show()
    f.cdkpMultiFoot = true
  elseif f.cdkpMultiFoot then
    f.cdkpMultiFoot = nil
    f.MultiTotal:Hide()
    if f.cdkpHidCustom and MD.state then f.CustomMinBid:Show() end   -- not after Clear Window
    f.cdkpHidCustom = nil
    ApplyBidControls(f)
  end
end

local TIE_AMBER = { 0.941, 0.635, 0.231 }        -- #f0a23b

local function RowMark(row)
  if row.Multi then return row.Multi end
  local m = {}
  m.Wash = row:CreateTexture(nil, "BACKGROUND", nil, 3)
  m.Wash:SetAllPoints(row)
  m.Rail = row:CreateTexture(nil, "OVERLAY")
  m.Rail:SetWidth(3)
  m.Rail:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
  m.Rail:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
  m.Chip = CommDKP.MultiDropUI.CreateChip(row)
  m.Chip:SetPoint("RIGHT", row, "RIGHT", -3, 0)
  row.Multi = m
  return m
end

-- Proposed winners: gold wash, rail and `#k`. A tie for the last place: amber wash and `TIE`, none preselected.
local function PaintMultiRows(bw, n)
  local s = n > 1 and CommDKP.MultiDrop.state or nil
  local rows = bw.bidTable and bw.bidTable.Rows
  if not rows then return end
  if s and SelectedBidder.player then              -- AD-98 §6.4: no single selection while N > 1
    SelectedBidder = {}
    for i = 1, numrows do W.SetRowSelected(rows[i], false) end
  end
  local openTie = false
  if s and s.tie then
    for k = s.tie.from, s.tie.to do
      if s.slots[k] == false then openTie = true end
    end
  end
  for i = 1, numrows do
    local row, rank, tied = rows[i], nil, false
    if s and row.player then
      for k = 1, s.n do
        if s.slots[k] and CommDKP:SamePlayer(s.slots[k].player, row.player) then rank = k; break end
      end
      if not rank and openTie then
        for _, name in ipairs(s.tie.names) do
          if CommDKP:SamePlayer(name, row.player) then tied = true; break end
        end
      end
    end
    if s then row.TieWash:Hide(); row.TieTag:Hide() end   -- the single-copy roll tie marks do not apply
    if rank or tied then
      local m = RowMark(row)
      local c = tied and TIE_AMBER or (core.Palette and core.Palette.gold) or { 1, 0.82, 0 }
      m.Wash:SetColorTexture(c[1], c[2], c[3], 0.17)
      m.Rail:SetColorTexture(c[1], c[2], c[3], 1)
      m.Chip:SetCount(n)                           -- paints and shows the chip; the text is this row's rank
      m.Chip.Text:SetText(tied and L["MULTI_TIE_CHIP"] or L["MULTI_RANK"]:format(rank))
      m.Wash:Show(); m.Rail:Show()
    elseif row.Multi then
      row.Multi.Wash:Hide(); row.Multi.Rail:Hide(); row.Multi.Chip:Hide()
    end
  end
end

-- Called by MultiDropUI.Refresh, so a panel or Confirm edit repaints the list and footer too.
function CommDKP:PaintMultiBidding()
  local bw = core.BiddingWindow
  if not (bw and bw.minBid and CommDKP.MultiDrop) then return end   -- officer-built frames only
  local n = CommDKP.MultiDrop:N()
  PaintMultiHead(bw, n)
  PaintMultiFooter(bw)
  PaintMultiRows(bw, n)
end

-- AD-45 §9.3.3 (D-39.1): idempotent show/hide/re-anchor of the mode-only controls. The widgets are always created
-- (CreateBidWindow); the live mode decides which are shown. Never touches OnClick, CustomMinBid's checked state, or
-- the text of minBid / maxBid / cost.
ApplyBidControls = function(f)
  if not (f and f.minBid and f.minBidHeader) then return end   -- non-officers get a bare frame (widgets are built under core.IsOfficer)
  mode = core.DB.modes.mode                                   -- refresh the module upvalue
  local isMin = CommDKP.RollRules.BidStyle(core.DB.modes) == "min"
  local ab, ft = f.cdkpAb, f.cdkpFt
  f.minBidHeader:SetText(isMin and L["MINIMUMBID"] or "")
  f.minBid:SetShown(isMin)
  f.maxBidHeader:SetShown(isMin)
  f.maxBid:SetShown(isMin)
  if not isMin then f.CustomMaxBid:Hide() end                 -- ToggleBidWindow shows it when an item is loaded
  f.CustomMinBid:ClearAllPoints()
  if isMin then
    f.CustomMinBid:SetParent(ab); f.CustomMinBid:SetPoint("LEFT", f.minBid, "RIGHT", 10, 0)
  else
    f.CustomMinBid:SetParent(ft); f.CustomMinBid:SetPoint("LEFT", f.cost, "RIGHT", 10, 0)
  end
  f.cost.perc:SetShown(core.DB.modes.costvalue == "Percent")
  -- AD-85 §6 (Δ5/Δ8, 85H): MS > OS +1 has no cost; hide the cost row and custom min/max boxes (DKP re-shows by the rules above)
  if WindowP1() then
    f.cost:Hide(); f.costHeader:Hide(); f.cost.perc:Hide()
    f.CustomMinBid:Hide(); f.CustomMaxBid:Hide()
  else
    f.cost:Show(); f.costHeader:Show()
  end
  PaintMultiFooter(f)                                          -- AD-98 §6.4: xN hides the cost row again
end

-- AD-85 §3: lazy registry (this file loads before CommunityDKP.lua, which defines the same table/method identically)
CommDKP.PlusOneView = CommDKP.PlusOneView or { appliers = {} }
if not CommDKP.PlusOneView.Register then function CommDKP.PlusOneView:Register(name, fn) self.appliers[name] = fn end end
if CommDKP.PlusOneView and CommDKP.PlusOneView.Register then
  CommDKP.PlusOneView:Register("bidding", function() if core.BiddingWindow then ApplyBidControls(core.BiddingWindow) end end)
end

function CommDKP:ToggleBidWindow(loot, lootIcon, itemName)
  -- AD-86 §2.2 (Δ84.16): Loot Council never opens the Bidding window.
  local RR = CommDKP.RollRules
  if RR and RR.IsLootCouncil and RR.IsLootCouncil(core.DB.modes) and CommDKP.LootCouncil then
    return CommDKP.LootCouncil:Start(loot, lootIcon, itemName)
  end

  local minBid, maxBid, itemID;

  mode = core.DB.modes.mode;

  if core.IsOfficer then
    
    if not core.BiddingWindow then
      core.BiddingWindow = CommDKP:CreateBidWindow();
      ResetBiddingBoss()                         -- AD-19.2 (012b): creation seeds the Boss dropdown (BR-12.10.2)
    end

    CommDKP:PlaceSaved(core.BiddingWindow, core.DB.bidpos)   -- AD-42 §17 (D-38.16)

    core.BiddingWindow:SetShown(true)
    core.BiddingWindow:SetFrameLevel(10)
    ApplyBidHeaders(core.BiddingWindow)           -- AD-45 §6.6: both the fresh and the reused window
    ApplyBidControls(core.BiddingWindow)          -- AD-45 §9.3 (D-39.1)

    if core.DB.modes.mode == "Zero Sum" then
      core.ZeroSumBank = core.ZeroSumBank or CommDKP:ZeroSumBank_Create()
      if not core.ZeroSumBank.userMoved then     -- UX §10.5: dock beside the Bidding window
        core.ZeroSumBank:ClearAllPoints()
        core.ZeroSumBank:SetPoint("TOPLEFT", core.BiddingWindow, "TOPRIGHT", 4, 0)
      end
      core.ZeroSumBank:SetShown(true)            -- OnShow -> group focus: Bidding + ZeroSum both FULLSCREEN

      CommDKP:ZeroSumBank_Update();
    end

    if core.ModesWindow then core.ModesWindow:SetFrameLevel(6) end
    if CommDKP.UIConfig then CommDKP.UIConfig:SetFrameLevel(2) end
    if CommDKP.FocusWindow then CommDKP:FocusWindow(core.BiddingWindow) end   -- UX §9.1.4: floaters -> MEDIUM

    if loot then
      local _, _, _, _, key = CommDKP:ParseItemLink(loot); itemID = key   -- AD-12.3: string MinBids key
       Bids_Submitted = {}
      if core.DB.modes.BroadcastBids then
        ShareBids()
      end

      CurrItemForBid = loot;
      CurrItemIcon = lootIcon
      CurZone = GetRealZoneText()
      local MD = CommDKP.MultiDrop                 -- AD-98 §2.1: new item, new session, prefilled from the loot
      if MD then
        local found = MD.Detect(loot)
        MD.Begin(found, found)
      end

      
      if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        
        -- Max bid values
        local maxBids = CommDKP:GetTable(CommDKP_MaxBids, true)   -- AD-63 §3.7
        local search_max = CommDKP:Table_Search(maxBids, itemName, "item", 1)
        if search_max then
          maxBid = maxBids[search_max[1][1]].maxbid
        else
          maxBid = CommDKP:GetMaxBid(CurrItemForBid)
        end
        
        -- search min bid value(item cost)
        local search_min = CommDKP:GetTable(CommDKP_MinBids, true)[itemID];
        if search_min then
          minBid = CommDKP:GetTable(CommDKP_MinBids, true)[itemID].minbid
        else
          minBid = CommDKP:GetMinBid(CurrItemForBid);
        end
      elseif mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
        
        -- search min bid value(item cost)
        local search_min = CommDKP:GetTable(CommDKP_MinBids, true)[itemID];
        if search_min then
          minBid = CommDKP:GetTable(CommDKP_MinBids, true)[itemID].minbid
        else
          minBid = CommDKP:GetMinBid(CurrItemForBid);
        end
      else
        minBid = CommDKP:GetMinBid(CurrItemForBid);
        maxBid = CommDKP:GetMaxBid(CurrItemForBid);
      end
      
      if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        core.BiddingWindow.CustomMinBid:Show();
        core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid)
        core.BiddingWindow.CustomMinBid:SetScript("OnClick", function(self)
          if self:GetChecked() == true then
            core.BiddingWindow.minBid:SetText(CommDKP_round(minBid, core.DB.modes.rounding))
          else
            core.BiddingWindow.minBid:SetText(CommDKP:GetMinBid(CurrItemForBid))
          end
          core.DB.defaults.CustomMinBid = self:GetChecked();
        end)

        core.BiddingWindow.CustomMaxBid:Show();
        core.BiddingWindow.CustomMaxBid:SetChecked(core.DB.defaults.CustomMaxBid)
        core.BiddingWindow.CustomMaxBid:SetScript("OnClick", function(self)
          if self:GetChecked() == true then
            core.BiddingWindow.maxBid:SetText(CommDKP_round(maxBid, core.DB.modes.rounding))
          else
            local behavior = core.DB.modes.MaxBehavior
            local dkpValue = 0;

            if behavior == "Max DKP" then
                dkpValue = "MAX";
            else
              dkpValue = CommDKP_round(CommDKP:GetMaxBid(CurrItemForBid), core.DB.modes.rounding);
            end
            core.BiddingWindow.maxBid:SetText(dkpValue);
          end
          core.DB.defaults.CustomMaxBid = self:GetChecked();
        end)
      elseif mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
        core.BiddingWindow.CustomMinBid:Show();
        core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid)
        core.BiddingWindow.CustomMinBid:SetScript("OnClick", function(self)
          if self:GetChecked() == true then
            core.BiddingWindow.cost:SetText(CommDKP_round(minBid, core.DB.modes.rounding))
          else
            core.BiddingWindow.cost:SetText(CommDKP:GetMinBid(CurrItemForBid))
          end
          core.DB.defaults.CustomMinBid = not core.DB.defaults.CustomMinBid;
        end)
      end

      if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
        core.BiddingWindow.minBid:SetText(CommDKP_round(minBid, core.DB.modes.rounding))

        local behavior = core.DB.modes.MaxBehavior
        local dkpValue = 0;

        if not core.DB.defaults.CustomMaxBid then
          if behavior == "Max DKP" then
              dkpValue = "MAX";
          else
            dkpValue = CommDKP_round(maxBid, core.DB.modes.rounding);
          end
          core.BiddingWindow.maxBid:SetText(dkpValue);
        else
          core.BiddingWindow.maxBid:SetText(CommDKP_round(maxBid, core.DB.modes.rounding))
        end
      end

      core.BiddingWindow.cost:SetText(CommDKP_round(minBid, core.DB.modes.rounding))
      core.BiddingWindow.itemName:SetText(itemName)
      core.BiddingWindow.bidTimer:SetText(core.DB.DKPBonus.BidTimer)
      ResetBiddingBoss()
      UpdateBidWindow()
      core.BiddingWindow.ItemTooltipButton:SetSize(core.BiddingWindow.itemIcon:GetWidth() + core.BiddingWindow.item:GetStringWidth() + 10, core.BiddingWindow.item:GetHeight());
      core.BiddingWindow.ItemTooltipButton:SetScript("OnEnter", function(self)
        CommDKP:ShowButtonGlow(core.BiddingWindow.ItemIconButton)
        GameTooltip:SetOwner(self:GetParent(), "ANCHOR_BOTTOMRIGHT", 0, 500);
        GameTooltip:SetHyperlink(CurrItemForBid)
      end)
      core.BiddingWindow.ItemTooltipButton:SetScript("OnLeave", function(self)
        CommDKP:HideButtonGlow(core.BiddingWindow.ItemIconButton)
        GameTooltip:Hide()
      end)

      -- AD-95 §3.2: repaint once the item is known to be a token. Typed text is never replaced.
      slotSeed = nil
      local BS = CommDKP.BidSlots
      if BS and not select(2, BS.Of(loot)) then
        local bw, db = core.BiddingWindow, core.DB
        local seed = { min = bw.minBid:GetText(), max = bw.maxBid:GetText(), cost = bw.cost:GetText() }
        local function swap(box, was, value)
          if box:GetText() == was then box:SetText(CommDKP_round(value, db.modes.rounding)) end
        end
        function seed.apply()
          if slotSeed ~= seed then return end                 -- cleared, or another item was loaded
          slotSeed = nil
          if core.BidInProgress or core.DB ~= db then return end
          if not CommDKP:GetTable(CommDKP_MinBids, true)[itemID] then
            minBid = CommDKP:GetMinBid(loot)
            if maxBid ~= nil then swap(bw.minBid, seed.min, minBid) end
            swap(bw.cost, seed.cost, minBid)
          end
          if maxBid ~= nil and not CommDKP:Table_Search(CommDKP:GetTable(CommDKP_MaxBids, true), itemName, "item", 1) then
            maxBid = CommDKP:GetMaxBid(loot)
            if seed.max ~= "MAX" then swap(bw.maxBid, seed.max, maxBid) end
          end
        end
        slotSeed = seed
        BS.WhenReady(loot, 10, seed.apply)
      end
    else
      UpdateBidWindow()
    end

    ApplyBidControls(core.BiddingWindow)          -- AD-85 85H: the loot branch above may re-show the custom boxes
    CommDKP:BidScrollFrame_Update()
  else
    CommDKP:Print(L["NOPERMISSION"])
  end
end

-- AD-87 D-87.2: loaded = not awarded, disenchanted or cleared yet (all three run ClearBidWindow).
function CommDKP:HasLoadedBidItem()
  local bw = core.BiddingWindow
  return (core.IsOfficer == true and bw and bw.minBid and type(CurrItemForBid) == "string" and CurrItemForBid ~= "") and true or false
end

-- AD-87 D-87.3: re-show only. Item, bids, selection and typed cost stay as they are.
function CommDKP:ShowLoadedBidWindow()
  if not CommDKP:HasLoadedBidItem() then return false end
  local bw = core.BiddingWindow
  if not bw:IsShown() then
    ApplyBidHeaders(bw)
    ApplyBidControls(bw)
    local bank = core.ZeroSumBank
    if core.DB.modes.mode == "Zero Sum" and bank and not bank:IsShown() then bank:Show() end   -- never created here
    bw:Show()                                    -- OnShow -> BidScrollFrame_Flush paints only what is owed
  end
  CommDKP:FocusWindow(bw)
  return true
end

local function StartBidding()
  local perc;
  mode = core.DB.modes.mode;
  core.AuctionCtx = CommDKP.PRM and CommDKP.PRM:GetActiveContext() or nil    -- AD-42 §4.1
  core.BidInProgress = true;
  rollDecl = {}                                                -- AD-73 §6.1: latch MS/OS for this auction (toggling mid-auction has no effect)
  core.AuctionMsOs = CommDKP.SpecTier.Enabled(core.DB.modes) or nil
  -- AD-84 §8.1: latch for the whole auction (a mode / Track change mid-auction has no effect)
  core.AuctionPlus1 = CommDKP.RollRules.IsPlusOne(core.DB.modes)
    and { key = CommDKP.PlusOne.TeamKey(core.AuctionCtx), track = CommDKP.RollRules.TrackOS(core.DB.modes), ver = nil } or nil
  if core.AuctionPlus1 then core.AuctionMsOs = true end
  local msosTok = core.AuctionMsOs and "S" or nil
  if CommDKP.BidAck then CommDKP.BidAck:StartOwn(core.AuctionCtx, CurrItemForBid) end   -- AD-54: my window's auction = my auction
  local session = CommDKP.MultiDrop and CommDKP.MultiDrop.state
  if session then session.started, session.ctx = true, core.AuctionCtx end     -- AD-98 §6.4
  local copies = Copies()
  local qty = copies > 1 and copies or nil

  if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
    core.BiddingWindow.cost:SetNumber(CommDKP_round(core.BiddingWindow.minBid:GetNumber(), core.DB.modes.rounding))
    if core.BiddingWindow.maxBid:GetNumber() ~= 0 then
      CommDKP:BroadcastBidTimer(core.BiddingWindow.bidTimer:GetText(), core.BiddingWindow.item:GetText().." Min Bid: "..core.BiddingWindow.minBid:GetText().." Max Bid: "..core.BiddingWindow.maxBid:GetText(), CurrItemIcon)
    else
      CommDKP:BroadcastBidTimer(core.BiddingWindow.bidTimer:GetText(), core.BiddingWindow.item:GetText().." Min Bid: "..core.BiddingWindow.minBid:GetText(), CurrItemIcon)
    end
    CommDKP.Sync:SendData("CommDKPCommand", BidInfoWire("BidInfo#"..core.BiddingWindow.item:GetText().."#"..core.BiddingWindow.minBid:GetText().."#"..CurrItemIcon.."#"..core.BiddingWindow.maxBid:GetText()..(msosTok and "##S" or ""),
      copies, core.BiddingWindow.item:GetText(), core.BiddingWindow.minBid:GetText(), CurrItemIcon, core.BiddingWindow.maxBid:GetText(), nil, msosTok))
    
    CommDKP:CurrItem_Set(core.BiddingWindow.item:GetText(), core.BiddingWindow.minBid:GetText(), CurrItemIcon, core.BiddingWindow.maxBid:GetText(), nil, msosTok, nil, qty)

    if core.DB.defaults.AutoOpenBid then  -- toggles bid window if option is set to
      CommDKP:BidInterface_Toggle()
    end
    local _, _, _, _, itemID = CommDKP:ParseItemLink(CurrItemForBid)   -- AD-13.4: string itemKey, cold-cache safe

    local search_min = CommDKP:GetTable(CommDKP_MinBids, true)[itemID];
    local val_min = CommDKP:GetMinBid(CurrItemForBid);
    local search_max = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_MaxBids, true), core.BiddingWindow.itemName:GetText(), "item")
    local val_max = CommDKP:GetMaxBid(CurrItemForBid);

    -- Min
    if not search_min and core.BiddingWindow.minBid:GetNumber() ~= tonumber(val_min) then
      CommDKP:GetTable(CommDKP_MinBids, true)[itemID] = {item=core.BiddingWindow.itemName:GetText(), minbid=core.BiddingWindow.minBid:GetNumber(), link=CurrItemForBid};
      core.BiddingWindow.CustomMinBid:SetShown(true);
      core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid);
    elseif search_min and core.BiddingWindow.minBid:GetNumber() ~= tonumber(val_min) and core.BiddingWindow.CustomMinBid:GetChecked() == true then
      if CommDKP:GetTable(CommDKP_MinBids, true)[itemID].minbid ~= core.BiddingWindow.minBid:GetNumber() then
        CommDKP:GetTable(CommDKP_MinBids, true)[itemID].minbid = core.BiddingWindow.minBid:GetNumber();
        core.BiddingWindow.CustomMinBid:SetShown(true);
        core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid);
      end
    end

    if search_min and core.BiddingWindow.CustomMinBid:GetChecked() == false then
      CommDKP:GetTable(CommDKP_MinBids, true)[itemID] = {}
      core.BiddingWindow.CustomMinBid:SetShown(false);
    end

    -- Max
    if not search_max and core.BiddingWindow.maxBid:GetNumber() ~= tonumber(val_max) then
      tinsert(CommDKP:GetTable(CommDKP_MaxBids, true), {item=core.BiddingWindow.itemName:GetText(), maxbid=core.BiddingWindow.maxBid:GetNumber()})
      core.BiddingWindow.CustomMaxBid:SetShown(true);
      core.BiddingWindow.CustomMaxBid:SetChecked(core.DB.defaults.CustomMaxBid);
    elseif search_max and core.BiddingWindow.maxBid:GetNumber() ~= tonumber(val_max) and core.BiddingWindow.CustomMaxBid:GetChecked() == true then
      if CommDKP:GetTable(CommDKP_MaxBids, true)[search_max[1][1]].maxbid ~= core.BiddingWindow.maxBid:GetNumber() then
        CommDKP:GetTable(CommDKP_MaxBids, true)[search_max[1][1]].maxbid = core.BiddingWindow.maxBid:GetNumber();
        core.BiddingWindow.CustomMaxBid:SetShown(true);
        core.BiddingWindow.CustomMaxBid:SetChecked(core.DB.defaults.CustomMaxBid);
      end
    end

    if search_max and core.BiddingWindow.CustomMaxBid:GetChecked() == false then
      table.remove(CommDKP:GetTable(CommDKP_MaxBids, true), search_max[1][1])
      core.BiddingWindow.CustomMaxBid:SetShown(false);
    end
  else
    if core.DB.modes.costvalue == "Percent" then perc = "%" else perc = " DKP" end;
    local isRoll = CommDKP.RollRules.CapturesRolls(core.DB.modes)   -- AD-45 §3.3.4: "#R" marks a roll auction (AD-84: incl. #P)
    if core.AuctionPlus1 then
      -- AD-84 §7.1: no cost in this mode: BidInfo#<item>#0#<icon>#0#R#S#P, title = the item text only
      CommDKP:BroadcastBidTimer(core.BiddingWindow.bidTimer:GetText(), core.BiddingWindow.item:GetText(), CurrItemIcon)
      CommDKP.Sync:SendData("CommDKPCommand", BidInfoWire("BidInfo#"..core.BiddingWindow.item:GetText().."#0#"..CurrItemIcon.."#0#R#S#P",
        copies, core.BiddingWindow.item:GetText(), "0", CurrItemIcon, "0", "R", "S", "P"))
    else
      CommDKP:BroadcastBidTimer(core.BiddingWindow.bidTimer:GetText(), core.BiddingWindow.item:GetText().." Cost: "..core.BiddingWindow.cost:GetNumber()..perc, CurrItemIcon)
      CommDKP.Sync:SendData("CommDKPCommand", BidInfoWire("BidInfo#"..core.BiddingWindow.item:GetText().."#"..core.BiddingWindow.cost:GetText()..perc.."#"..CurrItemIcon.."#0"..(isRoll and "#R" or "")..(msosTok and (isRoll and "#S" or "##S") or ""),
        copies, core.BiddingWindow.item:GetText(), core.BiddingWindow.cost:GetText()..perc, CurrItemIcon, "0", isRoll and "R" or nil, msosTok))
    end
    CommDKP:BidInterface_Toggle()
    
    CommDKP:CurrItem_Set(core.BiddingWindow.item:GetText(), core.AuctionPlus1 and "0" or (core.BiddingWindow.cost:GetText()..perc), CurrItemIcon, 0, isRoll and "R" or nil, msosTok, core.AuctionPlus1 and "P" or nil, qty)
  end

  if core.BidInterface then                    -- AD-42 §4.1 (36F): my own Bid Interface shows this auction's team
    core.BidInterface.cdkpCtx = core.AuctionCtx
    W.RepaintWindowTeam(core.BidInterface)
  end

  -- AD-84 §8.9: new-raid prompt (PlusOneUI, chunk 84L) when present; never blocks the auction
  local P1UI = core.AuctionPlus1 and CommDKP.PlusOneUI
  if P1UI and P1UI.MaybePrompt then P1UI:MaybePrompt(core.AuctionPlus1.key) end

  if CommDKP.RollRules.CapturesRolls(core.DB.modes) then
    events:RegisterEvent("CHAT_MSG_SYSTEM")
    events:SetScript("OnEvent", Roll_OnEvent);
  end

  if CurrItemForBid then
    local channels = {};
    local channelText = "";
    -- D-38.15 (BR-38.87): a team auction never invites Guild-chat bids
    local teamAuction = CommDKP.PRM and core.AuctionCtx and CommDKP.PRM:IsPRMContext(core.AuctionCtx)

    if core.DB.modes.channels.raid then table.insert(channels, "/raid") end
    if core.DB.modes.channels.guild and not teamAuction then table.insert(channels, "/guild") end
    if core.DB.modes.channels.whisper then table.insert(channels, "/whisper") end

    for i=1, #channels do
      if #channels == 1 then
        channelText = channels[i]
      else
        if i == 1 then
          channelText = channels[i];
        elseif i == #channels then
          channelText = channelText.." "..L["OR"].." "..channels[i]
        else
          channelText = channelText..", "..channels[i]
        end
      end
    end
    if teamAuction and channelText == "" then channelText = L["BIDCHANNEL_ADDON"] or "the CommunityDKP bid window" end

    -- AD-98 §9: with 2+ copies the first line names the count instead of the price; the how-to-bid lines stay.
    -- D-98.11: the xN line keeps the x1 line's parenthetical (`price`)
    local function Opening(shipped, price)
      price = price or ""
      if copies <= 1 then
        CommDKP:SendChat(shipped..price, "RAID_WARNING")
        return
      end
      local item = core.BiddingWindow.item:GetText()
      local head = { L["MULTI_CHAT_OPEN"]:format(copies, item, copies)..price,
        L["MULTI_CHAT_OPEN"]:format(copies, (CommDKP:ParseItemLink(item)) or item, copies)..price }
      for _, line in ipairs(CommDKP.MultiDrop.Lines(head)) do CommDKP:SendChat(line, "RAID_WARNING") end
    end

    if core.AuctionPlus1 then
      -- AD-84 §8.7: item link stays unescaped (a doubled `|` breaks the link); over-long links fall back to the name
      local item = core.BiddingWindow.item:GetText()
      local head = L["PLUS1_ROLLFOR"]:format(item)
      if #head > 255 then head = L["PLUS1_ROLLFOR"]:format((CommDKP:ParseItemLink(item)) or item) end
      Opening(head)
      CommDKP:SendChat(CommDKP.PlusOne.Chat(L["PLUS1_RULELINE"]), "RAID_WARNING")
    elseif CommDKP.RollRules.IsRollCapture(core.DB.modes) then
      Opening(L["ROLLFOR"].." "..core.BiddingWindow.item:GetText(), " ("..core.BiddingWindow.cost:GetText()..perc..")")
      CommDKP:SendChat(L["TOBIDROLLRANGE"].." "..channelText.." "..L["WITH"].." !dkp", "RAID_WARNING")
    elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
      if core.BiddingWindow.maxBid:GetNumber() ~= 0 then
        Opening(L["TAKINGBIDSON"].." "..core.BiddingWindow.item:GetText(), " ("..core.BiddingWindow.minBid:GetText().." "..L["DKPMINBID"].." "..core.BiddingWindow.maxBid:GetText().." "..L["DKPMAXBID"]..")")
      else
        Opening(L["TAKINGBIDSON"].." "..core.BiddingWindow.item:GetText(), " ("..core.BiddingWindow.minBid:GetText().." "..L["DKPMINBID"]..")")
      end
      CommDKP:SendChat(L["TOBIDUSE"].." "..channelText.." "..L["TOSEND"].." !bid <"..L["VALUE"].."> (ex: !bid "..core.BiddingWindow.minBid:GetText().."). "..L["OR"].." !bid cancel "..L["TOWITHDRAWBID"], "RAID_WARNING")
    elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
      Opening(L["TAKINGBIDSON"].." "..core.BiddingWindow.item:GetText(), " ("..core.BiddingWindow.cost:GetText()..perc..")")
      CommDKP:SendChat(L["TOBIDUSE"].." "..channelText.." "..L["TOSEND"].." !bid. "..L["OR"].." !bid cancel "..L["TOWITHDRAWBID"], "RAID_WARNING")
    end
  end
  SyncMulti()                                  -- AD-98: lock the stepper, show the footer total
end

-- CDKP-034 (AD-40 §7.3): may an auction start? A Guild auction needs a guild. A Community Team is refused when the
-- gate blocks; a state that would need confirming only prints its hint (the award itself asks).
local function AuctionStartAllowed()
  local PRM = CommDKP.PRM
  local ctx = PRM:GetActiveContext()
  if not PRM:IsPRMContext(ctx) then
    if CommDKP:GuildCommitAllowed() then return true end
    CommDKP:Print(L.GUILDLEFTAUCTION or "You are no longer in a guild. The auction was not started.")
    return false
  end

  local g = PRM:AwardGate(ctx, "bid.run")
  if g.decision == "BLOCK" then
    local team = PRM:ResolveTeam(ctx.teamId)
    local name = team and team.meta and team.meta.name
    name = name and W.StripEscapes(name) or L.PRMTEAMFALLBACK or "Community Team"
    local why
    if g.reason == "role" then why = L.PRMGATEBLOCKROLE or "your role can't do this."
    else why = L.PRMGATEBLOCKRO or "this team is read-only." end
    local describe = "start the auction for "..tostring(core.BiddingWindow.item:GetText())
    CommDKP:Print((L.PRMGATEBLOCKLINE or "%s: %s Nothing was changed: %s."):format(name, why, describe))
    return false
  end

  if g.decision == "CONFIRM" then
    if g.reason == "offline" then
      CommDKP:Print(L.PRMGATEOFFLINEHINT or "No teammates heard. Award from your saved data?")
    elseif g.reason == "behind" then
      CommDKP:Print((L.PRMGATEBEHIND or "Missing %d ops. Balances may be wrong."):format(g.missing or 0))
    else
      CommDKP:Print(L.PRMGATESYNCING or "Still receiving updates.")
    end
  end
  return true
end

-- CDKP-006 (AD-5.3): lets Award.lua / LootPriceTab.lua reset the auction toggle after an award or
-- disenchant. Resets this file's local timerToggle (they used to write an unrelated global) and never
-- rebinds OnClick (their old closures called ToggleTimerBtn, which is nil outside this file).
function CommDKP:ResetBidToggle()
  timerToggle = 0
  local btn = _G["CommDKPBiddingStartBiddingButton"]
  if btn then btn:SetText(L["STARTBIDDING"]) end
end

-- AD-98 §9: an xN auction that ends with no bids at all says so instead of the closing line.
local function AnnounceClosed()
  local MD = CommDKP.MultiDrop
  local n = MD and MD:N() or 1
  if n < 2 or #Bids_Submitted > 0 then
    CommDKP:SendChat(L["BIDDINGCLOSED"], "RAID_WARNING")
    return
  end
  local head = { L["MULTI_CHAT_NOWINNER"]:format(n, CurrItemForBid),
    L["MULTI_CHAT_NOWINNER"]:format(n, (CommDKP:ParseItemLink(CurrItemForBid)) or CurrItemForBid) }
  for _, line in ipairs(MD.Lines(head)) do CommDKP:SendChat(line, "RAID_WARNING") end
end

local function ToggleTimerBtn(self)
  ApplyBidControls(core.BiddingWindow)             -- AD-45 §9.3.2 case 3 (D-39.1): validate against the live mode's controls
  mode = core.DB.modes.mode;

  -- CDKP-003 (AD-1/BR-6): opening or closing an auction is refused, never deferred, during lockdown.
  if CommDKP:IsMessagingRestricted() then
    CommDKP:Print(L["BIDDINGLOCKED"])
    return false
  end

  if timerToggle == 0 then
    if slotSeed and select(2, CommDKP.BidSlots.Of(CurrItemForBid)) then slotSeed.apply() end   -- AD-95: data landed since the last poll
    --if not IsInRaid() then CommDKP:Print("You are not in a raid.") return false end
    if (mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid")) and (not core.BiddingWindow.item:GetText() or core.BiddingWindow.minBid:GetText() == "" or core.BiddingWindow.maxBid:GetText() == "") then CommDKP:Print(L["NOMINBIDORITEM"]) return false end
    if (mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid")) and ((core.BiddingWindow.maxBid:GetNumber() ~= 0) and (core.BiddingWindow.minBid:GetNumber() > core.BiddingWindow.maxBid:GetNumber())) then CommDKP:Print(L["MAXGTMIN"]) return false end
    if (mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")) and (not core.BiddingWindow.item:GetText() or core.BiddingWindow.cost:GetText() == "") then CommDKP:Print(L["NOITEMORITEMCOST"]) return false end
    if mode == "Roll Based Bidding" and (not core.BiddingWindow.item:GetText() or core.BiddingWindow.cost:GetText() == "") then CommDKP:Print(L["NOITEMORITEMCOST"]) return false end

    if not AuctionStartAllowed() then return false end

    timerToggle = 1;
    self:SetText(L["ENDBIDDING"])
    StartBidding()
    core.BidAuctioneer = true;
  else
    timerToggle = 0;
    core.BidInProgress = false;
    core.BidAuctioneer = false;
    self:SetText(L["STARTBIDDING"])
    AnnounceClosed()
    events:UnregisterEvent("CHAT_MSG_SYSTEM")
    CommDKP:BroadcastStopBidTimer()
  end
end

function CommDKP:ClearBidWindow()
  if CommDKP.BidAck then CommDKP.BidAck:WithdrawOutstanding(); CommDKP.BidAck:OnOwnEnd("cleared") end   -- AD-54
  CurrItemForBid = "";
  CurrItemIcon = "";
  Bids_Submitted = {}
  SelectedBidder = {}
  rollDecl = {}                                -- AD-73 §6.1
  core.AuctionMsOs = nil
  core.AuctionPlus1 = nil                      -- AD-84 §8.1
  lastTie = nil
  slotSeed = nil                               -- AD-95
  if CommDKP.MultiDrop then CommDKP.MultiDrop.End() end   -- AD-98 §2: no item, no session
  if core.DB.modes.BroadcastBids then
    ShareBids(true)
  end
  core.BiddingWindow.cost:SetText("")
  core.BiddingWindow.CustomMinBid:Hide();

  core.BiddingWindow.ItemTooltipButton:SetSize(0,0)
  CommDKP:BidScrollFrame_Update()
  UpdateBidWindow()
  core.BidInProgress = false;
  core.AuctionCtx = nil                        -- AD-42 §4.1 (the final bid share went out above)
  ResetBiddingBoss()                           -- BR-12.10.2: Clear Window resets to the last-killed boss
  _G["CommDKPBiddingStartBiddingButton"]:SetText(L["STARTBIDDING"])
  _G["CommDKPBiddingStartBiddingButton"]:SetScript("OnClick", function (self)
    local pass, err = pcall(ToggleTimerBtn, self)

    if core.BiddingWindow.bidTimer then core.BiddingWindow.bidTimer:ClearFocus(); end
    if core.BiddingWindow.minBid then core.BiddingWindow.minBid:ClearFocus(); end

    if core.BiddingWindow.minBid then core.BiddingWindow.minBid:ClearFocus(); end
    core.BiddingWindow.bidTimer:ClearFocus()
    core.BiddingWindow.cost:ClearFocus()
    if not pass then
      core.BiddingWindow:SetShown(false)
      StaticPopupDialogs["SUGGEST_RELOAD"] = {
        text = "|CFFFF0000"..L["WARNING"].."|r: "..L["MUSTRELOADUI"],
        button1 = L["YES"],
        button2 = L["NO"],
        OnAccept = function()
          ReloadUI();
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
      }
      CommDKP:ShowPopupOverFloaters("SUGGEST_RELOAD", core.BiddingWindow)
    end
  end)
  timerToggle = 0;
  if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
    core.BiddingWindow.minBid:SetText("")
    core.BiddingWindow.CustomMaxBid:Hide();
    core.BiddingWindow.maxBid:ClearFocus();
    core.BiddingWindow.maxBid:SetText("")
  end
  for i=1, numrows do
    W.SetRowSelected(core.BiddingWindow.bidTable.Rows[i], false)
  end
end

function CommDKP:BroadcastBidTimer(seconds, title, itemIcon)       -- broadcasts timer and starts it natively
  local title = title;
  -- AD-98 §3.1: prefixed here, never by a caller (the anti-snipe body is pinned). A council timer is not this auction.
  local copies = Copies()
  if copies > 1 and not (CommDKP.LootCouncil and CommDKP.LootCouncil.session) then title = ("x%d "):format(copies)..title end
  CommDKP.Sync:SendData("CommDKPCommand", "StartBidTimer#"..seconds.."#"..title.."#"..itemIcon)
  CommDKP:StartBidTimer(seconds, title, itemIcon)

  if strfind(seconds, "{") then
    CommDKP:Print("Bid timer extended by "..tonumber(strsub(seconds, strfind(seconds, "{")+1)).." seconds.")
  end
end

function CommDKP:BroadcastStopBidTimer()
  local timer = CommDKP.BidTimer
  if timer then                                               -- D-38.12 A1 (BR-38.73): no auction timer was ever created
    timer:SetScript("OnUpdate", nil)
    timer:Hide()
  end
  CommDKP.Sync:SendData("CommDKPCommand", "StopBidTimer")
  if CommDKP.BidAck then CommDKP.BidAck:OnOwnEnd("stopped") end   -- AD-54
  -- AD-42 §4.1: the End Bidding toggle, the award and the disenchant paths all end the auction through here
  if not core.BidInProgress then EndAuctionContext() end
end

function CommDKP:StartBidTimer(seconds, title, itemIcon)
  local duration, timer, timerText, modulo, timerMinute, expiring;
  local title = title;
  local alpha = 1;
  local messageSent = { false, false, false, false, false, false }
  local audioPlayed = false;
  local extend = false;

  if tonumber(seconds) then
    timer = 0
    duration = tonumber(seconds);
  else
    if seconds ~= "seconds" then
      timer = Timer - tonumber(strsub(seconds, strfind(seconds, "{")+1))
      duration = tonumber(strsub(seconds, 1, strfind(seconds, "{")-1))          --strsub("30{10", strfind("30{10", "{")+1)
      extend = true;
    end
  end
  
  CommDKP.BidTimer = CommDKP.BidTimer or CommDKP:CreateTimer();    -- recycles bid timer frame so multiple instances aren't created
  if not extend then CommDKP.BidTimer:SetShown(not CommDKP.BidTimer:IsShown()); end          -- shows if not shown
  if core.BidInterface and core.BidInterface:IsShown() == false then CommDKP.BidTimer.OpenBid:Show() end
  CommDKP.BidTimer:SetMinMaxValues(0, duration or 20)
  CommDKP.BidTimer.timerTitle:SetText(title)
  CommDKP.BidTimer.itemIcon:SetTexture(itemIcon)
    CommDKP.BidTimer:SetAlpha(1);
    CommDKP.BidTimer:SetScale(core.DB.defaults.BidTimerSize);
  CommDKP.BidTimer:SetScript("OnMouseDown", function(self, button)
      if button == "RightButton" then
        CommDKP.BidTimer:SetAlpha(0);
        CommDKP.BidTimer:SetScale(0.1);
      end
    end)
  if title ~= nil then
    PlaySound(8959);
  end

  -- AD-42 §17 (D-38.16): saved position on UIParent, else centered
  CommDKP:PlaceSaved(CommDKP.BidTimer, core.DB.timerpos, { "CENTER", UIParent, "CENTER", 0, 0 })

  local lastT10, tv                                              -- AD-63 §7: displayed tenth last painted, its value
  CommDKP.BidTimer:SetScript("OnUpdate", function(self, elapsed)
    timer = timer + elapsed
    Timer = timer;       -- stores external copy of timer for extending
    local t10 = math.floor((duration - timer) * 10 + 0.5)       -- once per frame (D-63.6); no string.format
    if t10 ~= lastT10 then
      lastT10, tv = t10, t10 / 10
      timerText = tv
      if tv > 60 then
        timerMinute = math.floor(tv / 60, 0);
        modulo = tv % 60;
        if modulo < 10 then modulo = "0"..modulo end
        CommDKP.BidTimer.timertext:SetText(timerMinute..":"..modulo)
      else
        CommDKP.BidTimer.timertext:SetText(timerText)
      end
      if tv == 10 and messageSent[1] == false then
        if audioPlayed == false then
              PlaySound(23639);
            end
        CommDKP:Print(L["TENSECONDSTOBID"])
        messageSent[1] = true;
      end
      if tv == 5 and messageSent[2] == false then
        CommDKP:Print("5")
        messageSent[2] = true;
      end
      if tv == 4 and messageSent[3] == false then
        CommDKP:Print("4")
        messageSent[3] = true;
      end
      if tv == 3 and messageSent[4] == false then
        CommDKP:Print("3")
        messageSent[4] = true;
      end
      if tv == 2 and messageSent[5] == false then
        CommDKP:Print("2")
        messageSent[5] = true;
      end
      if tv == 1 and messageSent[6] == false then
        CommDKP:Print("1")
        messageSent[6] = true;
      end
      local p = core.BidProbe; if p then p.timerText = (p.timerText or 0) + 1 end
    end
    if duration >= 120 then
      expiring = 30;
    else
      expiring = 10;
    end
    if tv < expiring then
      CommDKP.BidTimer:SetStatusBarColor(0.8, 0.1, 0, alpha)
      if alpha > 0 then
        alpha = alpha - 0.005
      elseif alpha <= 0 then
        alpha = 1
      end
    else
      CommDKP.BidTimer:SetStatusBarColor(0, 0.8, 0)
    end
    self:SetValue(timer)
    if timer >= duration then
      if CommDKP.BidAck then   -- AD-54 O-18: Bidding closed clears the indicator (every client)
        local BA = CommDKP.BidAck
        local key = BA.ItemKeyOf(title)
        BA:EndAuctionFor(key, "closed")
        if BA.own and BA.own.itemKey == key then BA:OnOwnEnd("closed") end
      end
      -- AD-86: a Loot Council session holds BidInProgress; its Release ends the context later
      if not (CommDKP.LootCouncil and CommDKP.LootCouncil.session) then
        if CurrItemForBid and core.BidInProgress then
          AnnounceClosed()
          events:UnregisterEvent("CHAT_MSG_SYSTEM")
        end
        core.BidInProgress = false;
        EndAuctionContext()                    -- AD-42 §4.1: timer end
      end
      if _G["CommDKPBiddingStartBiddingButton"] then
        _G["CommDKPBiddingStartBiddingButton"]:SetText(L["STARTBIDDING"])
        _G["CommDKPBiddingStartBiddingButton"]:SetScript("OnClick", function (self)
          local pass, err = pcall(ToggleTimerBtn, self)

          if core.BiddingWindow.minBid then core.BiddingWindow.minBid:ClearFocus(); end
          core.BiddingWindow.bidTimer:ClearFocus()
          core.BiddingWindow.cost:ClearFocus()
          if not pass then
            core.BiddingWindow:SetShown(false)
            StaticPopupDialogs["SUGGEST_RELOAD"] = {
              text = "|CFFFF0000"..L["WARNING"].."|r: "..L["MUSTRELOADUI"],
              button1 = L["YES"],
              button2 = L["NO"],
              OnAccept = function()
                ReloadUI();
              end,
              timeout = 0,
              whileDead = true,
              hideOnEscape = true,
              preferredIndex = 3,
            }
            CommDKP:ShowPopupOverFloaters("SUGGEST_RELOAD", core.BiddingWindow)
          end
        end)
        timerToggle = 0;
      end
      core.BiddingInProgress = false;
      CommDKP.BidTimer:SetScript("OnUpdate", nil)
      CommDKP.BidTimer:Hide();
      if core.BidInterface and core.BidInterface.LootTableButtons and #core.BidInterface.LootTableButtons > 0 then   -- AD-13.1
        for i=1, #core.BidInterface.LootTableButtons do
          CommDKP:HideButtonGlow(core.BidInterface.LootTableButtons[i])
        end
      end
      C_Timer.After(2, function()
        if core.BidInterface and core.BidInterface:IsShown() then
          core.BidInterface:Hide()
        end
      end)
    end
  end)
end

function CommDKP:CreateTimer()

  local f;

  f = CreateFrame("StatusBar", nil, UIParent, "BackdropTemplate")
 
  f:SetSize(300, 25)
  f:SetFrameStrata("DIALOG")
  f:SetFrameLevel(18)

  CommDKP:ApplyBackdrop(f, "StatusBg", "StatusBg")
  f:SetStatusBarTexture([[Interface\TargetingFrame\UI-TargetingFrame-BarFill]])
  f:SetMovable(true);
  f:EnableMouse(true);
  f:SetScale(core.DB.defaults.BidTimerSize)
  f:RegisterForDrag("LeftButton");
  f:SetScript("OnDragStart", f.StartMoving);
  f:SetScript("OnDragStop", function()
    f:StopMovingOrSizing();
    local point, _, relativePoint ,xOff,yOff = f:GetPoint(1)
    if not core.DB.timerpos then
      core.DB.timerpos = {}
    end
    core.DB.timerpos["point"] = point;
    core.DB.timerpos["relativePoint"] = relativePoint;
    core.DB.timerpos["x"] = xOff;
    core.DB.timerpos["y"] = yOff;
    CommDKP:PlaceSaved(f, core.DB.timerpos);   -- AD-42 §17 (D-38.16): never leave the live frame on the screen root
  end);

  f.border = CreateFrame("Frame", nil, f, "BackdropTemplate");
  
  f.border:SetPoint("CENTER", f, "CENTER");
  f.border:SetFrameStrata("DIALOG")
  f.border:SetFrameLevel(19)
  f.border:SetSize(300, 25);
  CommDKP:ApplyBackdrop(f.border, "Plaque", "Clear", "trimQuiet")   -- AD-16.3 (e) R3: edge only, bar stays visible
  f.timerTitle = W.CreateText(f, "bodyOutline", nil, "LEFT")
  f.timerTitle:SetWidth(270)
  f.timerTitle:SetHeight(25)
  f.timerTitle:SetTextColor(1, 1, 1, 1);
  f.timerTitle:SetPoint("LEFT", f, "LEFT", 3, 0);
  f.timerTitle:SetText(nil);

  f.timertext = W.CreateText(f, "bodyOutline", nil, "RIGHT")
  f.timertext:SetTextColor(1, 1, 1, 1);
  f.timertext:SetPoint("RIGHT", f, "RIGHT", -5, 0);
  f.timertext:SetText(nil);

  f.itemIcon = f:CreateTexture(nil, "OVERLAY", nil);   -- Title Bar Texture
  f.itemIcon:SetPoint("RIGHT", f, "LEFT", 0, 0);
  f.itemIcon:SetColorTexture(0, 0, 0, 1)
  f.itemIcon:SetSize(25, 25);

  f.OpenBid = CreateFrame("Button", nil, f, "CommunityDKPButtonTemplate")
  f.OpenBid:SetPoint("RIGHT", f.itemIcon, "LEFT", -5, 0);
  f.OpenBid:SetSize(40,25)
  f.OpenBid:SetText(L["BID"]);
  W.StyleButton(f.OpenBid)                               -- AD-16.1 (a): kit button only, no re-layout
  f.OpenBid:SetScript("OnClick", function()
    if CommDKP.BidRouter then CommDKP.BidRouter:OpenFromTimer() else CommDKP:BidInterface_Toggle() end
  end)
  f.OpenBid:Show()

  return f;
end

local function BidRow_OnClick(self)
  -- AD-13.3: never split the row label on " " (multi-word Forever names such as "Bank Robbers").
  local player = self.player or (Bids_Submitted[self.index] and Bids_Submitted[self.index].player)
  if not player then return end
  if Copies() > 1 then                             -- AD-98 §6.4: a click fills or empties a winner slot
    local MD = CommDKP.MultiDrop
    if MD:Toggle(player) == "full" then CommDKP:Print(L["MULTI_ALL_FILLED"]:format(MD:N())) end
    CommDKP.MultiDropUI.Refresh()
    return
  end
  if SelectedBidder.player == player then
    for i=1, numrows do
      W.SetRowSelected(core.BiddingWindow.bidTable.Rows[i], false)
    end
    SelectedBidder = {}
  else
    for i=1, numrows do
      W.SetRowSelected(core.BiddingWindow.bidTable.Rows[i], false)
    end
      W.SetRowSelected(self, true)

      if core.AuctionPlus1 then
        SelectedBidder = {player=player, bid=0}                -- AD-84 §8.5: no DKP row needed (PUG winners)
      elseif core.DB.modes.costvalue == "Percent" then
        SelectedBidder = {player=player, dkp=tonumber(self.Strings[3]:GetText())}
      else
        SelectedBidder = {player=player, bid=tonumber(self.Strings[2]:GetText())}
      end
      local se = Bids_Submitted[self.index]                 -- AD-73 §10.2: the clicked entry's tier (nil = legacy / OFF)
      SelectedBidder.spec = se and CommDKP.SpecTier.Norm(se.spec) or nil
    end
end

local function RightClickMenu(self)
  local menu;

  menu = {
    { text = L["REMOVEENTRY"], notCheckable = true, func = function()
      local who = Bids_Submitted[self.index].player
      local before = OwnAck(who)                                 -- AD-54
      if Bids_Submitted[self.index].bid then
        CommDKP:SendChat(L["YOURBIDOF"].." "..Bids_Submitted[self.index].bid.." "..L["DKP"].." "..L["MANUALLYDENIED"], "WHISPER", nil, Bids_Submitted[self.index].player)
      else
        CommDKP:SendChat(L["YOURBID"].." "..L["MANUALLYDENIED"], "WHISPER", nil, Bids_Submitted[self.index].player)
      end
      table.remove(Bids_Submitted, self.index)
      if CommDKP.BidAck then CommDKP.BidAck:Sync(who, before, (OwnAck(who))) end   -- AD-54: manual denial clears
      if core.DB.modes.BroadcastBids then
        ShareBids()
      end
      SelectedBidder = {}
      for i=1, #core.BiddingWindow.bidTable.Rows do
        W.SetRowSelected(core.BiddingWindow.bidTable.Rows[i], false)
      end
      CommDKP:BidScrollFrame_Update()
    end },
  }
  LibDD:EasyMenu(menu, menuFrame, "cursor", 0 , 0, "MENU", 1);
end

local function BidWindowCreateRow(parent, id) -- Create 3 buttons for each row in the list
    local f = CreateFrame("Button", "$parentLine"..id, parent)
    f.Strings = {}
    f:SetSize(width, height)
    W.StyleRow(f, id)                    -- §12.2.10 stripe + hover; selection via W.SetRowSelected
    f:SetScript("OnClick", BidRow_OnClick)
    for i=1, 3 do
        f.Strings[i] = W.CreateText(f, "body", nil, i == 1 and "LEFT" or "CENTER")
        f.Strings[i]:SetTextColor(1, 1, 1, 1);
    end
    f.Strings[1].rowCounter = W.CreateText(f, "caption", nil, "LEFT")
  f.Strings[1].rowCounter:SetTextColor(MutedRGBA()) -- AD-22.8.3 (BR-084.4): textMuted, alpha 1 (was white @ 0.3)
  f.Strings[1].rowCounter:SetPoint("LEFT", f, "LEFT", 3, -1);

    f.Strings[1]:SetWidth((width/2)-10)
    -- AD-22.8.2 (CDKP-015d, BR-084.1/084.2): the Player cell is one line and never wraps. With its fixed width the
    -- engine end-truncates with "...", so the rank (last in the string) is shortened and the name stays whole.
    if f.Strings[1].SetWordWrap then f.Strings[1]:SetWordWrap(false) end
    if f.Strings[1].SetNonSpaceWrap then f.Strings[1]:SetNonSpaceWrap(false) end
    if f.Strings[1].SetMaxLines then f.Strings[1]:SetMaxLines(1) end
    f.Strings[2]:SetWidth(width/4)
    f.Strings[3]:SetWidth(width/4)
    f.Strings[1]:SetPoint("LEFT", f, "LEFT", 20, 0)
    f.Strings[2]:SetPoint("LEFT", f.Strings[1], "RIGHT", -9, 0)
    f.Strings[3]:SetPoint("RIGHT", 0, 0)

    -- AD-73 §10.2 (U-69.3): pooled with the row, never created per bid. Anchored by ApplyBidRowWidths.
    f.Strings[4] = W.CreateSpecChip(f, 22, 14)
    f.Spec = f.Strings[4]
    f.Strings[4]:SetPoint("RIGHT", f.Strings[2], "LEFT", -6, 0)
    f.Strings[4]:Hide()
    f.TierRule = f:CreateTexture(nil, "OVERLAY")
    f.TierRule:SetHeight(1)
    f.TierRule:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.TierRule:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    f.TierRule:Hide()
    -- AD-84 §9.4: `#P` cells, pooled with the row (never created per bid). Anchored by ApplyBidRowWidths.
    f.BracketRule = f:CreateTexture(nil, "OVERLAY")
    f.BracketRule:SetHeight(1)
    f.BracketRule:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    f.BracketRule:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
    f.BracketRule:Hide()
    f.TieWash = f:CreateTexture(nil, "BACKGROUND", nil, 2)
    f.TieWash:SetAllPoints(f)
    f.TieWash:Hide()
    f.P1 = W.CreateText(f, "body", nil, "CENTER")
    f.P1:SetWidth(52)
    f.P1:Hide()
    f.TieTag = W.CreateText(f, "caption", L["PLUS1_TIE"] or "TIE", "RIGHT")
    f.TieTag:SetPoint("RIGHT", f, "RIGHT", -3, 0)
    f.TieTag:Hide()
    f.cdkpTierTheme = { row = f }
    CommDKP.Theme:Register(f.cdkpTierTheme, function(proxy)       -- same repaint hook the other kit surfaces use
      local r = proxy.row
      local pr, pg, pb, pa
      if W.InPRMWindow(r) then pr, pg, pb, pa = CommDKP.Theme:Color("prm") end
      if not pr then pr, pg, pb, pa = CommDKP.Theme:Color("trim") end
      if pr then r.TierRule:SetColorTexture(pr, pg, pb, 0.55) end
      local lr, lg, lb = CommDKP.Theme:Color("line")
      if lr then r.BracketRule:SetColorTexture(lr, lg, lb, 0.9) end
      local g = core.Palette and core.Palette.gold
      if g then
        r.TieWash:SetColorTexture(g[1], g[2], g[3], 0.13)
        r.TieTag:SetTextColor(g[1], g[2], g[3], g[4] or 1)
      end
    end)

    f:SetScript("OnMouseDown", function(self, button)
      if button == "RightButton" then
        RightClickMenu(self)
      end
    end)

    -- AD-24.3.1 (CDKP-017, BR-17.1/17.2): the shared Roster history tooltip. self.player is read at hover time (BR-17.5),
    -- never captured here. W.StyleRow's KeepHooks re-attaches the §12.2.10 hover fill after these SetScripts (F7).
    f:SetScript("OnEnter", function(self)
      if self.player and CommDKP.ShowPlayerHistoryTooltip then
        CommDKP:ShowPlayerHistoryTooltip(self, self.player)
      end
    end)
    f:SetScript("OnLeave", function(self)
      if GameTooltip:GetOwner() == self then GameTooltip:Hide() end   -- only if this row owns it (handoff, F11)
    end)

    return f
end

local function SortBidTable()             -- sorts the Loot History Table by date
  mode = core.DB.modes.mode;
  local R, T = CommDKP.RollRules, CommDKP.SpecTier
  local style = R.BidStyle(core.DB.modes)  -- AD-73 §8.1: once per sort
  local inner
  if style == "roll" then
    inner = R.CompareEntries                -- D-39.A: numeric
  elseif style == "min" then
    inner = function(a, b) return a["bid"] > b["bid"] end
  else
    inner = function(a, b) return a["dkp"] > b["dkp"] end
  end
  table.sort(Bids_Submitted, function(a, b) return T.Compare(a, b, inner) end)   -- MS tier first; all rank 1 = alpha.5
end

-- AD-63 §3.3 (BR-54.1, R-5): per-entry bidder meta, filled on the first paint after accept. Session-only, weak keys.
local BID_META = setmetatable({}, { __mode = "k" })
local GREY = { r = 0.67, g = 0.67, b = 0.67 }                 -- unprofiled bidder (was a new table per row)

-- sig = { rows, stamp, rrev, ctx }: computed once per update
local function MetaFor(entry, sig)
  local m = BID_META[entry]
  if m and m.rows == sig.rows and m.stamp == sig.stamp and m.rrev == sig.rrev and m.ctx == sig.ctx and m.player == entry.player then
    return m
  end
  m = m or {}
  m.rows, m.stamp, m.rrev, m.ctx, m.player = sig.rows, sig.stamp, sig.rrev, sig.ctx, entry.player
  m.row = RosterRow(sig.rows, entry.player) or false
  m.rank = CommDKP:GetDisplayRank(entry.player, core.AuctionCtx) or ""   -- verbatim expression (test_cdkp047 pin)
  BID_META[entry] = m
  local p = core.BidProbe; p.metaBuilds = (p.metaBuilds or 0) + 1
  return m
end

-- AD-91 §8: the `Guest` chip after a guest bidder's name. Pooled with the row, created on the first guest paint.
local GUEST_ACCENT = { 0x8B / 255, 0xDB / 255, 0xD2 / 255, 1 }   -- #8BDBD2
local CHIP_W, CHIP_GAP = 36, 4

local function GuestChip(row)
  local chip = row.GuestChip
  if chip then return chip end
  chip = CreateFrame("Frame", nil, row)
  chip:SetSize(CHIP_W, 14)
  chip.cdkpNoTint = true
  CommDKP:CreatePixelBorder(chip, GUEST_ACCENT)
  chip.Text = chip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  chip.Text:SetPoint("CENTER", chip, "CENTER", 0, 0)
  chip.Text:SetTextColor(GUEST_ACCENT[1], GUEST_ACCENT[2], GUEST_ACCENT[3], 1)
  chip.Text:SetText(L["GUEST_CHIP"])
  -- hover only: clicks still reach the row underneath
  chip:EnableMouse(false)
  if chip.SetMouseMotionEnabled then chip:SetMouseMotionEnabled(true) end
  chip:SetScript("OnEnter", function(self)
    if not row.player then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(L["GUEST_CHIP_TT"]:format(row.player))
    GameTooltip:AddLine(L["GUEST_CHIP_TT_SUB"], 1, 1, 1)
    GameTooltip:Show()
  end)
  chip:SetScript("OnLeave", function(self)
    if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
  end)
  row.GuestChip = chip
  return chip
end

-- The name cell gives up the chip's width while a guest is on the row, so a long name truncates before the chip.
local function PaintGuestChip(row, guest, defaultLayout)
  local s1 = row.Strings[1]
  if not guest then
    if row.cdkpNameW then s1:SetWidth(row.cdkpNameW); row.cdkpNameW = nil end
    if row.GuestChip then row.GuestChip:Hide() end
    return
  end
  if not row.cdkpNameW then
    row.cdkpNameW = s1:GetWidth()
    s1:SetWidth(row.cdkpNameW - CHIP_W - CHIP_GAP)
    if defaultLayout then                                      -- that column hangs off the name cell: keep it in place
      row.Strings[2]:ClearAllPoints()
      row.Strings[2]:SetPoint("LEFT", row, "LEFT", 20 + row.cdkpNameW - 9, 0)
    end
  end
  local chip = GuestChip(row)
  local text = (s1.GetStringWidth and s1:GetStringWidth()) or 0
  chip:ClearAllPoints()
  chip:SetPoint("LEFT", s1, "LEFT", math.min(text, row.cdkpNameW - CHIP_W - CHIP_GAP) + CHIP_GAP, 0)
  chip:Show()
end

function CommDKP:BidScrollFrame_Update()
  if paint.scope > 0 then paint.req = true; return end        -- AD-63 §3.4: inside a bid event, coalesced at scope exit
  paint.pending, paint.dirty, paint.req = false, false, false  -- any synchronous paint satisfies an owed one
  local p = core.BidProbe; p.paint = (p.paint or 0) + 1
  local numOptions = #Bids_Submitted;
  local dkpRows = CommDKP:GetTable(CommDKP_DKPTable, true)     -- AD-63 §3.3: hoisted (was per row)
  local sig = { rows = dkpRows, stamp = CommDKP:Index_Stamp(dkpRows),
                rrev = CommDKP.GuildRoster_GetRev and CommDKP:GuildRoster_GetRev() or 0, ctx = core.AuctionCtx }
  local index, row
    local offset = FauxScrollFrame_GetOffset(core.BiddingWindow.bidTable) or 0
    local rank;
    local showRows = #Bids_Submitted

    if #Bids_Submitted > numrows then
      showRows = numrows
    end

    if RefreshP1() and core.DB.modes.BroadcastBids and core.BidAuctioneer then ShareBids() end   -- AD-84 §7.2
    SortBidTable()
    -- AD-45 §6.5: tie for the highest roll -> gold roll cells + a one-line notice to the auctioneer only
    local R = CommDKP.RollRules
    local isRoll = R.IsRollCapture(core.DB.modes)
    local tieTop, tieN
    local tieRank = 1
    local T = CommDKP.SpecTier
    local msos = WindowMsOs()
    local bw = core.BiddingWindow
    local p1 = WindowP1()                                        -- AD-84 §9.4
    local Host = CommDKP.Guest and CommDKP.Guest.HostLive        -- AD-91: a team auction has no guests
    if Host and core.AuctionCtx and CommDKP.PRM:IsPRMContext(core.AuctionCtx) then Host = nil end
    if bw.cdkpLayoutMs ~= msos or (bw.cdkpLayoutP1 or false) ~= p1 then ApplyBidHeaders(bw) end   -- AD-73: relayout only on a change, never per paint
    local tieP1                                                  -- AD-84 §8.2: p1 of the top (rank, p1) bracket
    if isRoll then
      tieTop, tieN = R.TopTie(Bids_Submitted)
      -- AD-73 §8.2: only the top tier can glow (list is sorted tier-first)
      for _, e in ipairs(Bids_Submitted) do
        if e.roll ~= nil then tieRank = T.Rank(e); break end
      end
      if p1 then
        for _, e in ipairs(Bids_Submitted) do
          local v = e.roll ~= nil and T.Rank(e) == tieRank and tonumber(e.p1)
          if v and (tieP1 == nil or v < tieP1) then tieP1 = v end
        end
      end
      if tieN and tieN >= 2 then
        local key = tieTop..":"..tieN..(p1 and (":"..tieRank..":"..tostring(tieP1)) or "")
        if key ~= lastTie then
          lastTie = key
          local names = {}
          for _, e in ipairs(Bids_Submitted) do
            if e.roll ~= nil and T.Rank(e) == tieRank and R.RollValue(e.roll) == tieTop
               and (tieP1 == nil or tonumber(e.p1) == tieP1) then names[#names + 1] = e.player end
          end
          if core.AuctionPlus1 then
            CommDKP:Print((L["PLUS1_ROLLTIE"]):format(tieTop, tieRank == 1 and "MS" or "OS", tieP1 or 0, table.concat(names, ", ")))
          else
            CommDKP:Print((L["ROLLTIE"]):format(tieTop, table.concat(names, ", ")))
          end
        end
      else
        lastTie = nil
      end
    end
    local muted = MutedHex() -- AD-22.8.3: read once per refresh (BR-084.3)
    -- AD-24.3.3 (BR-17.5): remember which bidder row (if any) owns an open tooltip BEFORE the rows are hidden/repainted.
    local tipRow
    if GameTooltip:IsShown() then
      local tipOwner = GameTooltip:GetOwner()
      for i=1, numrows do
        if tipOwner and core.BiddingWindow.bidTable.Rows[i] == tipOwner then tipRow = tipOwner; break end
      end
    end
    for i=1, numrows do
      row = core.BiddingWindow.bidTable.Rows[i]
      row:Hide()
      row.player = nil                       -- AD-24.3.2: a hidden row never keeps a stale bidder
    end
    for i=1, showRows do
        row = core.BiddingWindow.bidTable.Rows[i]
        index = offset + i
        local entry = Bids_Submitted[index]    -- AD-13.3: always index by scrolled position
        if entry then
            local m = MetaFor(entry, sig)                              -- AD-63 §3.3
            local r = m.row
            local c = (r and CommDKP:GetCColors(r.class)) or GREY      -- live class colour via the cached row
            local playerDKP = r and r.dkp or 0                         -- live DKP
            rank = m.rank
            row:Show()
            row.index = index
            row.player = entry.player
            local guest = Host ~= nil and Host:Classify(entry.player) == "guest"
            row.Strings[1]:SetText(entry.player..(((p1 or guest) and rank == "") and "" or (" "..muted.."("..rank..")|r")))
            row.Strings[1]:SetTextColor(c.r, c.g, c.b, 1)
            row.Strings[1].rowCounter:SetText(index)
            PaintGuestChip(row, guest, not (p1 or msos))
            row.Strings[2]:SetTextColor(1, 1, 1, 1)
            if msos then                                               -- AD-73 §10.2: change-gated chip, pooled with the row
              p.specPaints = (p.specPaints or 0) + 1
              W.PaintSpecChip(row.Spec, T.Norm(entry.spec) or "MS")
              row.TierRule:SetShown(index > 1 and T.Rank(entry) == 2 and T.Rank(Bids_Submitted[index - 1]) == 1)
            else
              W.PaintSpecChip(row.Spec, nil)
              row.TierRule:Hide()
            end
            if p1 then                                                 -- AD-84 §9.4: badge, bracket rule, TIE (pooled cells)
              local prev = index > 1 and Bids_Submitted[index - 1] or nil
              local pv = tonumber(entry.p1)
              row.P1:SetText(entry.p1x and EN_DASH or (pv and ("+"..pv) or ""))
              if pv and pv > 0 then row.P1:SetTextColor(1, 1, 1, 1) else row.P1:SetTextColor(MutedRGBA()) end
              row.P1:Show()
              row.BracketRule:SetShown((prev and T.Rank(prev) == T.Rank(entry) and tonumber(prev.p1) ~= pv) and true or false)
              row.Strings[2]:SetText(tostring(entry.roll or "")..(entry.range or ""))
              local isTie = tieN and tieN >= 2 and entry.roll ~= nil and T.Rank(entry) == tieRank
                and tonumber(entry.p1) == tieP1 and R.RollValue(entry.roll) == tieTop
              row.TieWash:SetShown(isTie and true or false)
              row.TieTag:SetShown(isTie and true or false)
              row.cdkpP1 = true
            elseif row.cdkpP1 then                                     -- leaving `#P`: clear the pooled cells once
              row.cdkpP1 = nil
              row.P1:Hide(); row.BracketRule:Hide(); row.TieWash:Hide(); row.TieTag:Hide()
            end
            if p1 then
              -- painted above (no roll-range column, no DKP lookup)
            elseif isRoll then
              local minRoll, maxRoll = R.Range(core.DB.modes.rolls, playerDKP)   -- D-39.D
              row.Strings[2]:SetText(tostring(entry.roll or "")..(entry.range or ""))
              row.Strings[3]:SetText(minRoll.."-"..maxRoll)
              if tieN and tieN >= 2 and entry.roll ~= nil and T.Rank(entry) == tieRank and R.RollValue(entry.roll) == tieTop then
                local g = core.Palette and core.Palette.gold
                if g then row.Strings[2]:SetTextColor(g[1], g[2], g[3], g[4] or 1) end
              end
            elseif mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
              row.Strings[2]:SetText(entry.bid)
              row.Strings[3]:SetText(CommDKP_round(playerDKP, core.DB.modes.rounding))
            elseif mode == "Static Item Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
              row.Strings[3]:SetText(CommDKP_round(entry.dkp, core.DB.modes.rounding))
            end
        else
            row:Hide()
        end
    end
    if tipRow then                                             -- AD-24.3.3
      if tipRow:IsShown() and tipRow.player then
        CommDKP:ShowPlayerHistoryTooltip(tipRow, tipRow.player) -- re-render for whoever is NOW on this row
      else
        GameTooltip:Hide()                                     -- row emptied (removed / cleared / list shrank)
      end
    end
    if mode == "Minimum Bid Values" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid") then
      local costSel = core.DB.modes.CostSelection or "Second Bidder"   -- AD-42 §18 (D-38.17): read-time default, never written back
      -- AD-73 §8.3: the price rules apply inside the winner's tier; no spec anywhere = alpha.5
      local w, s2 = Bids_Submitted[1], Bids_Submitted[2]
      if w and s2 and CommDKP.SpecTier.Rank(s2) ~= CommDKP.SpecTier.Rank(w) then s2 = nil end
      if costSel == "First Bidder" and w then
        core.BiddingWindow.cost:SetText(w.bid)
      elseif costSel == "Second Bidder" then
        if s2 then
          core.BiddingWindow.cost:SetText(s2.bid)
        elseif w then
          core.BiddingWindow.cost:SetText(w.bid)
        end
      elseif costSel == "Second Bidder or Min" then
        if s2 then
          core.BiddingWindow.cost:SetText(s2.bid)
        else
          core.BiddingWindow.cost:SetText(core.BiddingWindow.minBid:GetText())
        end
      end
  end
    -- AD-14.2(c): BidShare skips self, so mirror our list into the auctioneer's own Submit Bid window.
    -- Shallow copy: Bids_Set stores the reference and BidInterface sorts it in place.
    if core.BidInterface and core.DB.modes.BroadcastBids then
      local copy = {}; for i = 1, #Bids_Submitted do copy[i] = Bids_Submitted[i] end
      CommDKP:Bids_Set(copy)
    end
    SyncMulti()                                   -- AD-98 §6.3: the proposal follows each bid paint
    --FauxScrollFrame_Update(core.BiddingWindow.bidTable, numOptions, numrows, height, nil, nil, nil, nil, nil, nil, true) -- alwaysShowScrollBar= true to stop frame from hiding
end

-- AD-42 §6.5 (36F): the window shows the auction's team while one runs, else the active one. The mismatch band sits
-- above the content and the held switch offer below it; each grows the window only while shown.
local function PaintRaidStrips(f, ctx)
  f.MismatchBand:Update(ctx)
  f.FooterOffer:Update()
  f.NotOnRoster:Update()                       -- after the footer: it sits on top of it
end

-- AD-43 §6.2: group members who sent !bid and are not on the auction team's roster. Shown only in a Community Team
-- auction, to a viewer who may edit that roster; it sits at the bottom of the window, above the held switch offer.
local NOR_H, NOR_GROW = 24, 28

local function NotOnRosterPending()
  local PRM, ctx = CommDKP.PRM, core.AuctionCtx
  if not (PRM and PRM.Raid and ctx and PRM:IsPRMContext(ctx)) then return nil end
  if not CommDKP:CanManage("roster.edit", nil, ctx) then return nil end
  local list = PRM.Raid:NotOnRoster(ctx.teamId)
  if #list == 0 then return nil end
  return list, ctx.teamId
end

local function PaintNotOnRoster(strip)
  local Theme = CommDKP.Theme
  strip.Fill:SetColorTexture(unpack(Theme:Kit("bg2", W.InPRMWindow(strip))))
  strip.Rail:SetColorTexture(Theme:Color("warning"))
  strip.Glyph:SetVertexColor(Theme:Color("warning"))
end

local function CreateNotOnRosterStrip(f)
  local strip = CreateFrame("Frame", nil, f)
  strip:SetHeight(NOR_H)
  local base = f.Content or f
  if strip.SetFrameLevel and base.GetFrameLevel then strip:SetFrameLevel((base:GetFrameLevel() or 0) + 8) end
  strip.cdkpNoTint = true
  strip.Fill = strip:CreateTexture(nil, "BACKGROUND")
  strip.Fill:SetAllPoints()
  strip.Rail = strip:CreateTexture(nil, "BORDER")
  strip.Rail:SetPoint("TOPLEFT")
  strip.Rail:SetPoint("BOTTOMLEFT")
  strip.Rail:SetWidth(3)
  strip.Glyph = strip:CreateTexture(nil, "ARTWORK")
  strip.Glyph:SetSize(12, 12)
  strip.Glyph:SetPoint("LEFT", strip, "LEFT", 8, 0)

  local function Single()                      -- the one pending entry the two buttons speak for
    local list, teamId = NotOnRosterPending()
    if list and #list == 1 then return list[1], teamId end
  end
  strip.Add = W.CreateButton(strip, L["NOROSTER_ADD"] or "Add to Roster", function()
    local entry, teamId = Single()
    if entry then CommDKP.PRM.Toasts:AddNotOnRoster(teamId, entry.name, entry.cl) end
    strip:Update()
  end, { tone = "primary", width = 96 })
  strip.Ignore = W.CreateButton(strip, L["NOROSTER_IGNORE"] or "Ignore", function()
    local entry, teamId = Single()
    if entry then CommDKP.PRM.Raid:IgnoreNotOnRoster(teamId, entry.name) end
    strip:Update()
  end, { width = 60 })
  strip.Review = W.CreateButton(strip, L["NOROSTER_REVIEW"] or "Review", function()
    local _, teamId = NotOnRosterPending()
    if teamId then CommDKP.PRM.Toasts:OpenNotOnRosterReview(strip, teamId) end
  end, { width = 70 })
  strip.Add:SetHeight(18)
  strip.Ignore:SetHeight(18)
  strip.Review:SetHeight(18)
  strip.Ignore:SetPoint("RIGHT", strip, "RIGHT", -6, 0)
  strip.Add:SetPoint("RIGHT", strip.Ignore, "LEFT", -4, 0)
  strip.Review:SetPoint("RIGHT", strip, "RIGHT", -6, 0)

  strip.Text = W.CreateText(strip, "caption", nil, "LEFT", "text")
  if strip.Text.SetWordWrap then strip.Text:SetWordWrap(false) end

  function strip:Update()
    local list = NotOnRosterPending()
    if not list then
      self:Hide()
      return W.GrowWindow(f, "notroster", 0, 0)
    end
    local footer = f.FooterOffer
    self:ClearAllPoints()
    if footer.cdkpShown then
      self:SetPoint("BOTTOMLEFT", footer, "TOPLEFT", 0, 4)
      self:SetPoint("BOTTOMRIGHT", footer, "TOPRIGHT", 0, 4)
    else
      self:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
      self:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 12)
    end
    local one = #list == 1
    self.Add:SetShown(one)
    self.Ignore:SetShown(one)
    self.Review:SetShown(not one)
    self.Text:ClearAllPoints()
    self.Text:SetPoint("LEFT", self.Glyph, "RIGHT", 5, 0)
    self.Text:SetPoint("RIGHT", one and self.Add or self.Review, "LEFT", -6, 0)
    local text
    if one then
      text = (L["NOROSTER_ONE"] or "%s bid via !bid (not on roster)"):format(W.StripEscapes(list[1].name))
    else
      text = (L["NOROSTER_MANY"] or "%d bidders not on roster"):format(#list)
    end
    self.Text:SetText(W.SafeText(text))
    W.SetGlyph(self.Glyph, "bidwave")
    PaintNotOnRoster(self)
    self:Show()
    W.GrowWindow(f, "notroster", 0, NOR_GROW)
  end
  strip:Hide()
  if CommDKP.Theme then
    CommDKP.Theme:Register(strip, function(self) if self:IsShown() then PaintNotOnRoster(self) end end)
  end
  return strip
end

local function BindRaidContext(f)
  f.MismatchBand = W.CreateMismatchBand(f)
  f.MismatchBand:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -30)
  f.MismatchBand:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -30)
  f.MismatchBand.onToggle = function(shown) W.GrowWindow(f, "band", shown and 26 or 0, 0) end
  f.FooterOffer = W.CreateFooterOffer(f)
  f.NotOnRoster = CreateNotOnRosterStrip(f)  -- AD-43 §6.2; the window's own Raid listener repaints it (onPaint)
  W.BindWindowTeam(f, function() return core.AuctionCtx end, { onPaint = PaintRaidStrips })
end

function CommDKP:CreateBidWindow()

  local f, content;

  -- UX §12.4.3 / AD-16.4: "window" chrome (floater, group "bidding"). Item card + Auction card + Bids card (with the
  -- Award footer), all anchored to f.Content (BR-9.4.4). Q9 short title. Height 616 (not 524): the officer table has no
  -- scrolling, so all 13 bidder rows stay visible (AC-9.10: no functional regression).
  f, content = CommDKP:CreateForeverWindow("CommDKP_BiddingWindow", 400, 616,
        "Bidding", { group = "bidding" })   -- no locale key exists

  mode = core.DB.modes.mode;

  BindRaidContext(f)                         -- AD-42 §6.5 (36F)

  f:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 300, -200);
  f:SetScript("OnDragStop", function()
    f:StopMovingOrSizing();
    local point, _, relativePoint ,xOff,yOff = f:GetPoint(1)
    if not core.DB.bidpos then
      core.DB.bidpos = {}
    end
    core.DB.bidpos.point = point;
    core.DB.bidpos.relativeTo = nil;   -- AD-42 §17 (D-38.16): no frame objects in SavedVariables
    core.DB.bidpos.relativePoint = relativePoint;
    core.DB.bidpos.x = xOff;
    core.DB.bidpos.y = yOff;
  end);
  -- HookScript (not SetScript): SetScript would wipe the floater registry hooks (§10.1.3).
  f:HookScript("OnShow", function() CommDKP:BidScrollFrame_Flush() end)   -- AD-63 §3.4.5
  f:HookScript("OnHide", function ()
    if core.BidInProgress then
      CommDKP:Print(L["CLOSEDBIDINPROGRESS"])
    end
  end)
  f:HookScript("OnMouseDown", function(self)
    self:SetFrameLevel(10)
    if core.ModesWindow then core.ModesWindow:SetFrameLevel(6) end
    if CommDKP.UIConfig then CommDKP.UIConfig:SetFrameLevel(2) end
  end)

  if core.IsOfficer then
    f.ItemCard = W.CreateCard(content, L["ITEM"], 376, 106)
    f.ItemCard:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
    f.AuctionCard = W.CreateCard(content, L["CARDAUCTION"], 376, 124)
    f.AuctionCard:SetPoint("TOPLEFT", f.ItemCard, "BOTTOMLEFT", 0, -8)
    f.BidsCard = W.CreateCard(content, L["BIDS"], 376, 328, { footer = 38 })
    f.BidsCard:SetPoint("TOPLEFT", f.AuctionCard, "BOTTOMLEFT", 0, -8)
    local ib, ab, bb, ft = f.ItemCard.Body, f.AuctionCard.Body, f.BidsCard.Body, f.BidsCard.Footer

    -- Item card, row 1: ItemIconButton 32 (trimQuiet ring) + the item link in quality color (GameFontNormalLarge)
    f.itemIcon = ib:CreateTexture(nil, "OVERLAY", nil);
    f.itemIcon:SetPoint("TOPLEFT", ib, "TOPLEFT", W.PAD, -8);
    f.itemIcon:SetColorTexture(0, 0, 0, 1)
    f.itemIcon:SetSize(32, 32);

    f.ItemIconButton = CreateFrame("Button", "CommDKPBiddingItemTooltipButtonButton", ib)
    f.ItemIconButton:SetPoint("TOPLEFT", f.itemIcon, "TOPLEFT", 0, 0);
    f.ItemIconButton:SetSize(32, 32);
    f.ItemIconButton.Edges = CommDKP:CreatePixelBorder(f.ItemIconButton, (core.Palette or core.Palettes.Forever).trimQuiet)

    f.item = W.CreateText(ib, "title", nil, "LEFT")
    f.item:SetPoint("LEFT", f.itemIcon, "RIGHT", 8, 0);
    f.item:SetSize(300, 28)
    if f.item.SetWordWrap then f.item:SetWordWrap(false) end

    f.ItemTooltipButton = CreateFrame("Button", "CommDKPBiddingItemTooltipButtonButton", ib)
    f.ItemTooltipButton:SetPoint("TOPLEFT", f.itemIcon, "TOPLEFT", 0, 0);

    f.itemName = W.CreateText(f, "body")       -- hidden itemName field

    -- Item card, row 2: Boss label + the Boss dropdown (shared Award Confirm menu, AD-19.2 012b), 200 wide
    f.bossHeader = W.CreateText(ib, "label", L["BOSS"], "LEFT")
    f.bossHeader:SetPoint("LEFT", ib, "TOPLEFT", W.PAD, -59);

    f.boss = DD:Create_UIDropDownMenu("CommDKPBiddingBossDropDown", ib)      -- kit Forever dropdown (has :SetText/:GetText)
    f.boss:SetPoint("TOPLEFT", ib, "TOPLEFT", 52, -48)                       -- same footprint as the EditBox (UX §13.6.2)
    DD:UIDropDownMenu_SetWidth(f.boss, 176)
    f.bossDropDown = f.boss                                                   -- UX §13.6.2 name alias
    do  -- AD-19 compat shim: plain SetText(v) keeps the checked mark in sync; the zone is left as is.
      local rawSetText = f.boss.SetText
      function f.boss:SetText(v) self.cdkpBoss = v or ""; return rawSetText(self, v or "") end
    end
    function f.boss.SetValue(_, newValue, zone)                               -- AD-11.4: never self
      f.boss.cdkpZone = zone or f.boss.cdkpZone
      f.boss:SetText(newValue); DD:CloseDropDownMenus()
    end
    DD:UIDropDownMenu_Initialize(f.boss, function(self, level, menuList)
      CommDKP:PopulateBossDropdown(self, level, menuList, f.boss.cdkpBoss, f.boss.cdkpZone)
    end)

    -- AD-98 §6.4: Copies stepper on the Boss row, shown at x1 too (the only way to raise the count)
    if CommDKP.MultiDropUI then
      f.Copies = CommDKP.MultiDropUI.CreateStepper(ib, SetCopies)
      f.Copies:SetPoint("RIGHT", ib, "TOPRIGHT", -W.PAD, -59)
      f.Copies:SetValue(1, false, 1)
    end

    -- Auction card, row 1: Minimum Bid (60, right) + Custom · at x 180: Maximum Bid (60) + Custom (labels above)
    f.minBidHeader = W.CreateText(ab, "label", nil, "LEFT")
    f.minBidHeader:SetPoint("TOPLEFT", ab, "TOPLEFT", W.PAD, -6);
    f.cdkpAb, f.cdkpFt = ab, ft                          -- AD-45 §9.3.3: ApplyBidControls re-parents against these

    do
      -- Min Bid (AD-45 §9.3 D-39.1: always created; ApplyBidControls shows it in min-bid styles only)
      f.minBid = CreateFrame("EditBox", nil, ab, "BackdropTemplate")

      f.minBid:SetPoint("TOPLEFT", ab, "TOPLEFT", W.PAD, -20)
      f.minBid:SetAutoFocus(false)
      f.minBid:SetMultiLine(false)
      f.minBid:SetSize(60, W.H)
      f.minBid:SetMaxLetters(8)
      f.minBid.tooltipText = L["MINIMUMBID"];
      f.minBid.tooltipDescription = L["MINBIDTTDESC"]
      f.minBid.tooltipWarning = L["MINBIDTTWARN"]
      f.minBid:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
        self:ClearFocus()
      end)
      f.minBid:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
        GameTooltip:SetText(L["MINIMUMBID"], 0.25, 0.75, 0.90, 1, true);
        GameTooltip:AddLine(L["MINBIDTTDESC"], 1.0, 1.0, 1.0, true);
        GameTooltip:AddLine(L["MINBIDTTWARN"], 1.0, 0, 0, true);
        GameTooltip:AddLine(L["MINBIDTTEXT"], 1.0, 0.5, 0, true);
        GameTooltip:Show();
      end)
      f.minBid:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
      end)
      W.StyleEditBox(f.minBid, { numeric = true })
      f.minBid:Hide()
    end

    f.CustomMinBid = W.CreateCheckbox(ab, nil, L["CUSTOM"]);
    f.CustomMinBid:SetChecked(true)
    f.CustomMinBid:Hide();
    f.CustomMinBid:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
      GameTooltip:SetText(L["CUSTOMMINBID"], 0.25, 0.75, 0.90, 1, true);
      GameTooltip:AddLine(L["CUSTOMMINBIDTTDESC"], 1.0, 1.0, 1.0, true);
      GameTooltip:AddLine(L["CUSTOMMINBIDTTWARN"], 1.0, 0, 0, true);
      GameTooltip:Show();
    end)
    f.CustomMinBid:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)

    -- Max Bid
    do
      f.maxBidHeader = W.CreateText(ab, "label", L["MAXIMUMBID"], "LEFT")
      f.maxBidHeader:SetPoint("TOPLEFT", ab, "TOPLEFT", 180, -6);

      f.maxBid = CreateFrame("EditBox", nil, ab, "BackdropTemplate")

      f.maxBid:SetPoint("TOPLEFT", ab, "TOPLEFT", 180, -20)
      f.maxBid:SetAutoFocus(false)
      f.maxBid:SetMultiLine(false)
      f.maxBid:SetSize(60, W.H)
      f.maxBid:SetMaxLetters(8)
      f.maxBid.tooltipText = L["MAXIMUMBID"];
      f.maxBid.tooltipDescription = L["MAXBIDTTDESC"]
      f.maxBid.tooltipWarning = L["MAXBIDTTWARN"]
      f.maxBid:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
        self:ClearFocus()
      end)
      f.maxBid:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
        GameTooltip:SetText(L["MAXIMUMBID"], 0.25, 0.75, 0.90, 1, true);
        GameTooltip:AddLine(L["MAXBIDTTDESC"], 1.0, 1.0, 1.0, true);
        GameTooltip:AddLine(L["MAXBIDTTWARN"], 1.0, 0, 0, true);
        GameTooltip:AddLine(L["MAXBIDTTEXT"], 1.0, 0.5, 0, true);
        GameTooltip:Show();
      end)
      f.maxBid:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
      end)
      W.StyleEditBox(f.maxBid, { numeric = true })
      f.maxBidHeader:Hide()
      f.maxBid:Hide()
    end

    f.CustomMaxBid = W.CreateCheckbox(ab, nil, L["CUSTOM"]);
    f.CustomMaxBid:SetPoint("LEFT", f.maxBid, "RIGHT", 10, 0);
    f.CustomMaxBid:SetChecked(core.DB.defaults.CustomMaxBid)
    f.CustomMaxBid:Hide();
    f.CustomMaxBid:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
      GameTooltip:SetText(L["CUSTOMMAXBID"], 0.25, 0.75, 0.90, 1, true);
      GameTooltip:AddLine(L["CUSTOMMAXBIDTTDESC"], 1.0, 1.0, 1.0, true);
      GameTooltip:AddLine(L["CUSTOMMAXBIDTTWARN"], 1.0, 0, 0, true);
      GameTooltip:Show();
    end)
    f.CustomMaxBid:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
    -- Auction card, row 2: Bid Timer label + bidTimer (60) + "Seconds" caption · Start Bidding (primary) · Clear Window
    f.bidTimerHeader = W.CreateText(ab, "label", L["BIDTIMER"], "LEFT")
    f.bidTimerHeader:SetPoint("TOPLEFT", ab, "TOPLEFT", W.PAD, -52);

    f.bidTimer = CreateFrame("EditBox", nil, ab, "BackdropTemplate")

    f.bidTimer:SetPoint("TOPLEFT", ab, "TOPLEFT", W.PAD, -66)
      f.bidTimer:SetAutoFocus(false)
      f.bidTimer:SetMultiLine(false)
      f.bidTimer:SetSize(60, W.H)
      f.bidTimer:SetMaxLetters(4)
      f.bidTimer.tooltipText = L["BIDTIMER"];
      f.bidTimer.tooltipDescription = L["BIDTIMERTTDESC"]
      f.bidTimer.tooltipWarning = L["BIDTIMERTTWARN"]
      f.bidTimer:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
        self:ClearFocus()
      end)
      f.bidTimer:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
        self:ClearFocus()
      end)
      f.bidTimer:SetScript("OnEnter", function(self)
      if (self.tooltipText) then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
        GameTooltip:SetText(self.tooltipText, 0.25, 0.75, 0.90, 1, true);
      end
      if (self.tooltipDescription) then
        GameTooltip:AddLine(self.tooltipDescription, 1.0, 1.0, 1.0, true);
        GameTooltip:Show();
      end
      if (self.tooltipWarning) then
        GameTooltip:AddLine(self.tooltipWarning, 1.0, 0, 0, true);
        GameTooltip:Show();
      end
    end)
    f.bidTimer:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
    W.StyleEditBox(f.bidTimer, { numeric = true })

    f.bidTimerFooter = W.CreateText(ab, "caption", L["SECONDS"], "LEFT", "textMuted")
    f.bidTimerFooter:SetPoint("LEFT", f.bidTimer, "RIGHT", 5, 0);

    -- B7: the global CommDKPBiddingStartBiddingButton stays the Start/End button; styled primary where it is created.
    f.StartBidding = CreateFrame("Button", "CommDKPBiddingStartBiddingButton", ab, "CommunityDKPButtonTemplate")
    f.StartBidding:SetPoint("TOPLEFT", ab, "TOPLEFT", 128, -66);
    f.StartBidding:SetSize(110, W.H);
    f.StartBidding:SetText(L["STARTBIDDING"]);
    W.StyleButton(f.StartBidding, "primary")
    f.StartBidding:SetScript("OnClick", function (self)
      local pass, err = pcall(ToggleTimerBtn, self)

      if f.minBid then f.minBid:ClearFocus(); end
      if f.maxBid then f.maxBid:ClearFocus(); end
      f.bidTimer:ClearFocus()
      f.cost:ClearFocus()
      if not pass then
        CommDKP:Print(err)
        core.BiddingWindow:SetShown(false)
        StaticPopupDialogs["SUGGEST_RELOAD"] = {
          text = "|CFFFF0000"..L["WARNING"].."|r: "..L["MUSTRELOADUI"],
          button1 = L["YES"],
          button2 = L["NO"],
          OnAccept = function()
            ReloadUI();
          end,
          timeout = 0,
          whileDead = true,
          hideOnEscape = true,
          preferredIndex = 3,
        }
        CommDKP:ShowPopupOverFloaters("SUGGEST_RELOAD", core.BiddingWindow)
      end
    end)
    f.StartBidding:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
      GameTooltip:SetText(L["STARTBIDDING"], 0.25, 0.75, 0.90, 1, true);
      GameTooltip:AddLine(L["STARTBIDDINGTTDESC"], 1.0, 1.0, 1.0, true);
      GameTooltip:AddLine(L["STARTBIDDINGTTWARN"], 1.0, 0, 0, true);
      GameTooltip:Show();
    end)
    f.StartBidding:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)

    f.ClearBidWindow = CommDKP:CreateButton("LEFT", f.StartBidding, "RIGHT", 6, 0, L["CLEARBIDWINDOW"]);
    f.ClearBidWindow:SetSize(110, W.H)
    f.ClearBidWindow:SetScript("OnClick", CommDKP.ClearBidWindow)
    f.ClearBidWindow:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
      GameTooltip:SetText(L["CLEARBIDWINDOW"], 0.25, 0.75, 0.90, 1, true);
      GameTooltip:AddLine(L["CLEARBIDWINDOWTTDESC"], 1.0, 1.0, 1.0, true);
      GameTooltip:Show();
    end)
    f.ClearBidWindow:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)


    --------------------------------------------------
    -- Bids card: column strip + the officer table (13 rows, kit rows/selection, region rail). The right-click bidder
    -- menu stays the stock LibDD CommDKPBidWindowMenuFrame (Q4).
    --------------------------------------------------
    f.bidTable = CreateFrame("ScrollFrame", "CommDKP_BidWindowTable", bb)

    f.bidTable:SetSize(width, height*numrows)
    f.bidTable.ScrollBar = FauxScrollFrame_GetChildFrames(f.bidTable)


      f.bidTable.Rows = {}
      for i=1, numrows do
          f.bidTable.Rows[i] = BidWindowCreateRow(f.bidTable, i)
          if i==1 then
            f.bidTable.Rows[i]:SetPoint("TOPLEFT", f.bidTable, "TOPLEFT", 0, 0)
          else
            f.bidTable.Rows[i]:SetPoint("TOPLEFT", f.bidTable.Rows[i-1], "BOTTOMLEFT")
          end
      end
      f.bidTable:SetScript("OnVerticalScroll", function(self, offset)
          FauxScrollFrame_OnVerticalScroll(self, offset, height, CommDKP.BidScrollFrame_Update)
      end)

    ---------------------------------------
    -- Header Buttons
    ---------------------------------------
    local headerButtons = {}
    mode = core.DB.modes.mode;

    W.CreateTableWell(bb)   -- D-38.11: Community Teams table fill; a body texture, so the strip and rows draw above it
    if CommDKP.GuildWatermark then CommDKP.GuildWatermark:Attach(bb, { win = f, card = true }) end   -- AD-94
    f.BidTable_Headers = W.CreateColumnStrip(bb, 20, "CommDKPDKPTableHeaders")
    f.BidTable_Headers:SetPoint("TOPLEFT", bb, "TOPLEFT", 0, 0)
    f.BidTable_Headers:SetPoint("TOPRIGHT", bb, "TOPRIGHT", 0, 0)
    f.bidTable:SetPoint("TOPLEFT", bb, "TOPLEFT", 4, -22)
    f.BidTable_Headers:Show()
    W.AttachRegionRail(f.bidTable, bb)

    headerButtons.player = CreateFrame("Button", "$ParentButtonPlayer", f.BidTable_Headers)
    headerButtons.bid = CreateFrame("Button", "$ParentButtonBid", f.BidTable_Headers)
    headerButtons.dkp = CreateFrame("Button", "$ParentSuttonDkp", f.BidTable_Headers)

    headerButtons.player:SetPoint("LEFT", f.BidTable_Headers, "LEFT", 4, 0)
    headerButtons.bid:SetPoint("LEFT", headerButtons.player, "RIGHT", 0, 0)
    headerButtons.dkp:SetPoint("LEFT", headerButtons.bid, "RIGHT", 0, 0)

    for _, v in pairs(headerButtons) do
      v:SetHighlightTexture("Interface\\BUTTONS\\BlueGrad64_faded.blp");
    end

    headerButtons.player.t = W.CreateText(headerButtons.player, "label", L["PLAYER"], "LEFT")
    headerButtons.player.t:SetPoint("LEFT", headerButtons.player, "LEFT", 20, 0);

    headerButtons.bid.t = W.CreateText(headerButtons.bid, "label", nil, "CENTER")
    headerButtons.bid.t:SetPoint("CENTER", headerButtons.bid, "CENTER", 0, 0);

    headerButtons.dkp.t = W.CreateText(headerButtons.dkp, "label", nil, "CENTER")
    headerButtons.dkp.t:SetPoint("CENTER", headerButtons.dkp, "CENTER", 0, 0);

    f.BidHeaderSpec = W.CreateText(f.BidTable_Headers, "label", L["MSOS_SPEC"], "CENTER")   -- AD-73: label, not a sort button
    f.BidHeaderSpec:SetWidth(34)
    f.BidHeaderSpec:Hide()

    f.BidHeaderButtons = headerButtons
    ApplyBidHeaders(f)                                 -- AD-45 §6.6

      ------------------------------------
      --  AWARD ITEM (Bids card footer: 38 px bg2 band, 1 px line rule)
      ------------------------------------

      f.cost = CreateFrame("EditBox", nil, ft, "BackdropTemplate")

    f.cost:SetPoint("LEFT", ft, "LEFT", 66, 0)
      f.cost:SetAutoFocus(false)
      f.cost:SetMultiLine(false)
      f.cost:SetSize(60, W.H)
      f.cost:SetMaxLetters(8)
      f.cost:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
        self:ClearFocus()
      end)
      f.cost:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
      GameTooltip:SetText(L["ITEMCOST"], 0.25, 0.75, 0.90, 1, true);
      GameTooltip:AddLine(L["ITEMCOSTTTDESC"], 1.0, 1.0, 1.0, true);
      GameTooltip:Show();
    end)
    f.cost:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
    W.StyleEditBox(f.cost, { numeric = true })

    f.costHeader = W.CreateText(ft, "label", L["ITEMCOST"], "LEFT")
    f.costHeader:SetPoint("LEFT", ft, "LEFT", W.PAD, 0);

    -- AD-45 §9.3 (D-39.1): always created, shown by ApplyBidControls when costvalue == "Percent"
    f.cost.perc = W.CreateText(f.cost, "caption", "%", "LEFT", "textMuted")
    f.cost.perc:SetPoint("LEFT", f.cost, "RIGHT", 3, 0);
    f.cost.perc:Hide()

    f.ItemDE = CommDKP:CreateButton("RIGHT", ft, "RIGHT", -W.PAD, 0, "DE");
    f.ItemDE:SetSize(34, W.H)
    f.ItemDE:SetScript("OnClick", function ()
      CommDKP:ProcessDisenchant(CurrItemForBid)
    end);

    -- B7: f.StartBidding (the table field only) becomes the Award Item button; styled primary where it is created.
    f.StartBidding = CommDKP:CreateButton("RIGHT", f.ItemDE, "LEFT", -6, 0, L["AWARDITEM"]);
    f.StartBidding:SetSize(120, W.H)
    W.StyleButton(f.StartBidding, "primary")
    f.StartBidding:SetScript("OnClick", function ()  -- confirmation dialog to remove user(s)
      -- CDKP-003 (AD-1/BR-6): awarding is refused, never deferred, during lockdown.
      if CommDKP:IsMessagingRestricted() then
        CommDKP:Print(L["BIDDINGLOCKED"])
        return
      end
      CommDKP:BidScrollFrame_Flush()                   -- AD-63 §3.4.5 (I-63.5): cost / row order current before they are read
      local multi = Copies() > 1                       -- AD-98 §6.4: winners come from the proposal, not a selection
      if multi or SelectedBidder["player"] then
        if strlen(strtrim(core.BiddingWindow.boss:GetText(), " ")) < 1 then       -- verifies there is a boss name
          StaticPopupDialogs["VALIDATE_BOSS"] = {
            text = L["INVALIDBOSSNAME"],
            button1 = L["OK"],
            timeout = 0,
            whileDead = true,
            hideOnEscape = true,
            preferredIndex = 3,
          }
          CommDKP:ShowPopupOverFloaters("VALIDATE_BOSS", core.BiddingWindow)
          return;
        end

        if multi then
          SyncMulti()                                  -- min / max boxes may have changed since the last paint
          CommDKP.MultiDropUI.OpenConfirm(CurrItemForBid, f.boss:GetText(), f.boss.cdkpZone or core.DB.bossargs.CurrentRaidZone)
          return
        end

        CommDKP:AwardConfirm(SelectedBidder["player"], core.AuctionPlus1 and 0 or tonumber(f.cost:GetText()), f.boss:GetText(), f.boss.cdkpZone or core.DB.bossargs.CurrentRaidZone, CurrItemForBid)   -- BR-12.10.3
      else
        local selected = L["PLAYERVALIDATE"];

        StaticPopupDialogs["CONFIRM_AWARD"] = {
          text = selected,
          button1 = L["OK"],
          timeout = 5,
          whileDead = true,
          hideOnEscape = true,
          preferredIndex = 3,
        }
        CommDKP:ShowPopupOverFloaters("CONFIRM_AWARD", core.BiddingWindow)
      end
    end);

    f:SetScript("OnMouseUp", function(self)    -- clears focus on esc
      local item,_,link = GetCursorInfo();

      if item == "item" then

        local itemName, _, itemIcon = CommDKP:ParseItemLink(link)   -- AD-13.4: cold-cache safe

        CurrItemForBid = link
        CurrItemIcon = itemIcon
        CommDKP:ToggleBidWindow(CurrItemForBid, CurrItemIcon, itemName)
        ClearCursor()
      end
      end)
  end

  ApplyBidControls(f)                                  -- AD-45 §9.3 (D-39.1): show/anchor the mode-only controls

  -- AD-45 §9.3.2 case 1: an open, idle Bid Window re-applies its controls when the context (team) switches.
  if not CommDKP.cdkpBidCtxHooked and CommDKP.PRM and CommDKP.PRM.SwitchContext then
    CommDKP.cdkpBidCtxHooked = true
    hooksecurefunc(CommDKP.PRM, "SwitchContext", function(self, newCtx, opts)
      local bw = core.BiddingWindow
      if bw and bw.minBid and bw:IsShown() and not core.BidInProgress then   -- bw.minBid: officer-built frames only
        ApplyBidControls(bw); ApplyBidHeaders(bw); CommDKP:BidScrollFrame_Update()
      elseif bw and bw.minBid and not core.BidInProgress then
        paint.dirty = true                         -- AD-87: hidden; repaint on the next show
      end
    end)
  end

  return f;
end
