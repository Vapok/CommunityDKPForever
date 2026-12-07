--[[
	CDKP-042 (AD-47 §3, chunk 47F): memory-only settings staging engine for the Looting Modes window and the DKP
	Options tab. GM-side module, deliberately outside Modules/PRM/ (PRM never references it).

	- The session lives in S.session only: never under core.DB or any SavedVariable.
	- No SendAddonMessage* here. Legacy sends (later chunks) go through CommDKP.Sync:SendData (CommGate-wrapped).
	- Pure helpers sit on S.Pure so the headless suite can load this file with a stub core: nothing touches a frame
	  at load time.
	- Load order: immediately after Modules/PRM/TeamTab.lua (AD-47 §8.1).
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L or {}

local S = {}
CommDKP.SettingsStaging = S
S.Pure = {}
local P = S.Pure

local type, pairs, ipairs, tostring, tonumber = type, pairs, ipairs, tostring, tonumber
local sort, concat = table.sort, table.concat

------------------------------------------------
-- §3.2 surfaces and owned leaves
------------------------------------------------
S.TABLES = { "modes", "DKPBonus", "MinBidBySlot", "MaxBidBySlot" }
S.SLOTS = { "Head", "Neck", "Shoulders", "Cloak", "Chest", "Bracers", "Hands", "Belt", "Legs", "Boots",
	"Ring", "Trinket", "OneHanded", "TwoHanded", "OffHand", "Range", "Other" }
S.DKP_BONUS = { "OnTimeBonus", "BossKillBonus", "CompletionBonus", "NewBossKillBonus", "UnexcusedAbsence",
	"DecayPercentage", "BidTimer" }
S.SURFACES = { "looting", "dkp" }

local SLOT_SET, BONUS_SET = {}, {}
for _, s in ipairs(S.SLOTS) do SLOT_SET[s] = true end
for _, k in ipairs(S.DKP_BONUS) do BONUS_SET[k] = true end

-- path = "tbl.k1.k2"; returns "looting" | "dkp" | nil (nil = not staged, never diffed or committed)
function P.Owner(path)
	if type(path) ~= "string" then return nil end
	local tbl, rest = path:match("^([^%.]+)%.(.+)$")
	if not tbl then return nil end
	if tbl == "modes" then
		local first = rest:match("^([^%.]+)")
		if first == "ZeroSumBank" then return nil end
		return "looting"
	elseif tbl == "DKPBonus" then
		if rest == "AutoIncStandby" then return "looting" end
		if BONUS_SET[rest] then return "dkp" end
		return nil
	elseif tbl == "MinBidBySlot" or tbl == "MaxBidBySlot" then
		if SLOT_SET[rest] then return "dkp" end
		return nil
	end
	return nil
end

------------------------------------------------
-- §3.4 pure helpers
------------------------------------------------
local function DeepCopy(t, skipZSB)
	local out = {}
	for k, v in pairs(t) do
		if not (skipZSB and k == "ZeroSumBank") then
			if type(v) == "table" then out[k] = DeepCopy(v) else out[k] = v end
		end
	end
	return out
end

function P.Copy(t, isModes)
	if type(t) ~= "table" then return {} end
	return DeepCopy(t, isModes)
end

local function CopyTbl(name, t) return P.Copy(t, name == "modes") end

local function FlattenInto(prefix, t, out)
	for k, v in pairs(t) do
		local p = prefix .. "." .. tostring(k)
		if type(v) == "table" then FlattenInto(p, v, out) else out[p] = v end
	end
end

-- Flatten(tbl, t) -> { ["tbl.a"]=v, ["tbl.b.c"]=v }; non-table leaves only
function P.Flatten(tbl, t)
	local out = {}
	if type(t) == "table" then FlattenInto(tbl, t, out) end
	return out
end

-- Same semantics as Ops.lua SameValue: a number and its string form are equal; nil equals only nil.
function P.Same(a, b)
	if a == b then return true end
	if type(a) == "table" or type(b) == "table" then
		if type(a) ~= "table" or type(b) ~= "table" then return false end
		for k, v in pairs(a) do if not P.Same(v, b[k]) then return false end end
		for k in pairs(b) do if a[k] == nil then return false end end
		return true
	end
	if a == nil or b == nil then return false end
	local n = tonumber(a)
	return n ~= nil and n == tonumber(b)
end

-- Row order
local ORDER_LIST = {
	"modes.mode",
	"modes.costvalue", "modes.rounding", "modes.CostSelection", "modes.Inflation", "modes.MaxBehavior",
	"modes.ZeroSumBidType", "modes.ZeroSumRoll", "modes.channels.whisper", "modes.channels.raid",
	"modes.channels.guild", "modes.AntiSnipe", "modes.SubZeroBidding", "modes.AllowNegativeBidders",
	"modes.RollMode", "modes.rolls.min", "modes.rolls.max", "modes.rolls.UsePerc", "modes.rolls.AddToMax",
	"modes.rolls.maxKarma",
	"modes.AutoAward", "DKPBonus.AutoIncStandby", "modes.AnnounceBid", "modes.AnnounceBidName",
	"modes.AnnounceRaidWarning", "modes.DeclineLowerBids", "modes.StandbyOptIn", "modes.AnnounceAward",
	"modes.BroadcastBids", "modes.StoreBids", "modes.OnlineOnly", "modes.SameZoneOnly",
}
for _, k in ipairs(S.DKP_BONUS) do ORDER_LIST[#ORDER_LIST + 1] = "DKPBonus." .. k end
for _, s in ipairs(S.SLOTS) do ORDER_LIST[#ORDER_LIST + 1] = "MinBidBySlot." .. s end
for _, s in ipairs(S.SLOTS) do ORDER_LIST[#ORDER_LIST + 1] = "MaxBidBySlot." .. s end
S.ORDER = {}
for i, p in ipairs(ORDER_LIST) do S.ORDER[p] = i end

local function OrderLess(a, b)
	local ia, ib = S.ORDER[a], S.ORDER[b]
	if ia and ib then return ia < ib end
	if ia then return true end
	if ib then return false end
	return a < b
end

-- Labels
local LABEL_KEY = {
	["modes.costvalue"] = "ITEMCOSTTYPES", ["modes.rounding"] = "DKPROUNDING",
	["modes.CostSelection"] = "COSTAUTOUPDATEVALUE", ["modes.Inflation"] = "INFLATION",
	["modes.MaxBehavior"] = "MAXBIDBEHAVIOR", ["modes.ZeroSumBidType"] = "BIDMETHOD",
	["modes.AntiSnipe"] = "ANTISNIPE", ["modes.SubZeroBidding"] = "SUBZEROBIDDING",
	["modes.AllowNegativeBidders"] = "ALLOWNEGATIVEBIDDERS", ["modes.RollMode"] = "ROLLSUBMODE",
	["modes.rolls.min"] = "MINIMUMROLL", ["modes.rolls.max"] = "MAXIMUMROLL",
	["modes.rolls.AddToMax"] = "ADDTOMAXROLL", ["modes.rolls.UsePerc"] = "USEPERCENTAGE",
	["modes.rolls.maxKarma"] = "STAGE_LBL_MAXKARMA", ["modes.mode"] = "STAGE_LBL_MODE",
	["modes.AutoAward"] = "AUTOAWARD", ["DKPBonus.AutoIncStandby"] = "INCLUDESTANDBY",
	["modes.AnnounceBid"] = "ANNOUNCEBID", ["modes.AnnounceBidName"] = "INCLUDENAME",
	["modes.AnnounceRaidWarning"] = "ANNOUNCEINRAIDWARNING", ["modes.DeclineLowerBids"] = "DECLINELOWBIDS",
	["modes.StandbyOptIn"] = "STANDBYOPTIN", ["modes.AnnounceAward"] = "ANNOUNCEAWARD",
	["modes.BroadcastBids"] = "BROADCASTBIDS", ["modes.StoreBids"] = "LOGBIDS",
	["modes.OnlineOnly"] = "ONLINEONLY", ["modes.SameZoneOnly"] = "INZONEONLY",
	["DKPBonus.OnTimeBonus"] = "ONTIMEBONUS", ["DKPBonus.BossKillBonus"] = "BOSSKILLBONUS",
	["DKPBonus.CompletionBonus"] = "RAIDCOMPLETIONBONUS", ["DKPBonus.NewBossKillBonus"] = "NEWBOSSKILLBONUS",
	["DKPBonus.UnexcusedAbsence"] = "UNEXCUSEDABSENCE", ["DKPBonus.DecayPercentage"] = "DECAYPERCENTAGE",
	["DKPBonus.BidTimer"] = "BIDTIMER",
}
local CHANNEL_KEY = { whisper = "WHISPER", raid = "RAID", guild = "GUILD" }

local function Lx(key, fallback) return L[key] or fallback or key end

function P.Label(path)
	if path == "modes.ZeroSumRoll" then return Lx("BIDMETHOD") .. " · " .. Lx("ROLL") end
	local ch = path:match("^modes%.channels%.([^%.]+)$")
	if ch and CHANNEL_KEY[ch] then
		return Lx("COMMANDCHANNELS") .. " · " .. Lx(CHANNEL_KEY[ch])
	end
	local minSlot = path:match("^MinBidBySlot%.(.+)$")
	if minSlot then return (L.STAGE_LBL_MINSLOT or "Min bid: %s"):format(minSlot) end
	local maxSlot = path:match("^MaxBidBySlot%.(.+)$")
	if maxSlot then return (L.STAGE_LBL_MAXSLOT or "Max bid: %s"):format(maxSlot) end
	local key = LABEL_KEY[path]
	if key then return Lx(key, path:match("([^%.]+)$")) end
	return path:match("([^%.]+)$") or path
end

local MODE_KEY = { "MINBIDVALUESHEAD", "STATICITEMVALUESHEAD", "ROLLBIDDINGHEAD", "ZEROSUMHEAD" }
local MODE_NAME = { ["Minimum Bid Values"] = 1, ["Static Item Values"] = 2, ["Roll Based Bidding"] = 3, ["Zero Sum"] = 4 }
local COSTSEL_KEY = { ["First Bidder"] = "FIRSTBIDDER", ["Second Bidder"] = "SECONDBIDDER",
	["Second Bidder or Min"] = "SECONDBIDDERORMIN" }
local MAXBEH_KEY = { ["Max DKP"] = "MAXBIDBEHAVIORMAXDKP", ["Max Item Value"] = "MAXBIDBEHAVIORMAXITEMVALUE",
	["Min Bid"] = "MAXBIDBEHAVIORMIN" }
local ZSTYPE_KEY = { ["Static"] = "STATIC", ["Minimum Bid"] = "MINIMUMBID" }

function P.Format(path, v)
	if v == nil then return "—" end
	if type(v) == "boolean" then return v and Lx("LOOTSTRIP_ON", "On") or Lx("LOOTSTRIP_OFF", "Off") end
	local key
	if path == "modes.mode" then
		key = MODE_KEY[MODE_NAME[v] or 0]
	elseif path == "modes.CostSelection" then
		key = COSTSEL_KEY[v]
	elseif path == "modes.MaxBehavior" then
		key = MAXBEH_KEY[v]
	elseif path == "modes.costvalue" then
		if type(v) == "string" then key = string.upper(v) end
	elseif path == "modes.ZeroSumBidType" then
		key = ZSTYPE_KEY[v]
	end
	if key and L[key] then return tostring(L[key]) end
	return tostring(v)
end

local function OwnedLeaves(base, work, surface)
	local leaves, seen = {}, {}
	for _, tbl in ipairs(S.TABLES) do
		for _, src in ipairs({ base, work }) do
			local flat = P.Flatten(tbl, src and src[tbl])
			for path in pairs(flat) do
				if not seen[path] and P.Owner(path) == surface then
					seen[path] = true
					leaves[#leaves + 1] = path
				end
			end
		end
	end
	sort(leaves, OrderLess)
	return leaves
end

local function GetPath(t, path)
	local cur = t
	local first = true
	for seg in path:gmatch("[^%.]+") do
		if type(cur) ~= "table" then return nil end
		-- numeric string keys (e.g. a slot name never numeric) are looked up as written, then as number
		local nxt = cur[seg]
		if nxt == nil and tonumber(seg) then nxt = cur[tonumber(seg)] end
		cur = nxt
		first = false
	end
	return cur
end

function P.Diff(base, work, surface)
	local rows = {}
	base, work = base or {}, work or {}
	for _, path in ipairs(OwnedLeaves(base, work, surface)) do
		local old, new = GetPath(base, path), GetPath(work, path)
		if not P.Same(old, new) then
			rows[#rows + 1] = {
				path = path, label = P.Label(path),
				oldStr = P.Format(path, old), newStr = P.Format(path, new),
				old = old, new = new,
			}
		end
	end
	return rows
end

function P.Count(base, work, surface) return #P.Diff(base, work, surface) end

-- t[tbl-prefixed path] is relative to the container t: "modes.rolls.min" writes t.modes.rolls.min.
-- v == nil clears the key (AD-45 §3.2 "true or absent").
function P.WritePath(t, path, v)
	local segs = {}
	for seg in path:gmatch("[^%.]+") do segs[#segs + 1] = seg end
	local cur = t
	for i = 1, #segs - 1 do
		local nxt = cur[segs[i]]
		if type(nxt) ~= "table" then
			if v == nil then return end
			nxt = {}
			cur[segs[i]] = nxt
		end
		cur = nxt
	end
	cur[segs[#segs]] = v
end

-- Three-way rebase, per owned leaf. base/work/saved are { modes=, DKPBonus=, MinBidBySlot=, MaxBidBySlot= }.
-- Mutates work (unedited leaves follow saved) and base (= Copy(saved)). Returns the number of leaves changed in work.
function P.Rebase(base, work, saved)
	local changed = 0
	local savedC = {}
	for _, tbl in ipairs(S.TABLES) do savedC[tbl] = CopyTbl(tbl, saved and saved[tbl]) end
	for _, surface in ipairs(S.SURFACES) do
		local paths = {}
		local seen = {}
		for _, src in ipairs({ base, work, savedC }) do
			for _, tbl in ipairs(S.TABLES) do
				for path in pairs(P.Flatten(tbl, src[tbl])) do
					if not seen[path] and P.Owner(path) == surface then seen[path] = true; paths[#paths + 1] = path end
				end
			end
		end
		for _, path in ipairs(paths) do
			local w, b, s = GetPath(work, path), GetPath(base, path), GetPath(savedC, path)
			if P.Same(w, b) and not P.Same(w, s) then
				local tbl = path:match("^([^%.]+)")
				work[tbl] = work[tbl] or {}
				P.WritePath(work, path, s)
				changed = changed + 1
			end
		end
	end
	for _, tbl in ipairs(S.TABLES) do base[tbl] = CopyTbl(tbl, savedC[tbl]) end
	return changed
end

------------------------------------------------
-- §3.3 session model
------------------------------------------------
S.session = nil
local flushers = { looting = {}, dkp = {} }
local listeners = {}

local function PRM() return CommDKP.PRM end

local function ActiveCtx()
	local prm = PRM()
	return prm and prm.GetActiveContext and prm:GetActiveContext() or nil
end

local function ExecCtx()
	local prm = PRM()
	return prm and prm.GetExecContext and prm:GetExecContext() or nil
end

local function SameCtx(a, b)
	local prm = PRM()
	if prm and prm.SameContext then return prm:SameContext(a, b) end
	return a == b
end

-- Runs fn with ctx as the execution context (when PRM exists); returns fn's results.
local function InCtx(ctx, fn)
	local prm = PRM()
	if prm and prm.WithContext and ctx then return prm:WithContext(ctx, fn) end
	return fn()
end

local function SavedTables(ctx)
	return InCtx(ctx, function()
		local db = core.DB
		return db, {
			modes = db and db.modes, DKPBonus = db and db.DKPBonus,
			MinBidBySlot = db and db.MinBidBySlot, MaxBidBySlot = db and db.MaxBidBySlot,
		}
	end)
end

local function CopyAll(src)
	local out = {}
	for _, tbl in ipairs(S.TABLES) do out[tbl] = CopyTbl(tbl, src and src[tbl]) end
	return out
end

function S:Begin()
	local ctx = ActiveCtx()
	local db, saved = SavedTables(ctx)
	self.session = { ctx = ctx, dbRef = db, base = CopyAll(saved), work = CopyAll(saved) }
	return self.session
end

function S:HasSession() return self.session ~= nil end

function S:Working(tbl)
	local sess = self.session
	if sess and not SameCtx(sess.ctx, ActiveCtx()) then
		self:End()
		sess = nil
	end
	if not sess then sess = self:Begin() end
	return sess.work[tbl]
end

function S:View(tbl)
	local sess = self.session
	if sess and SameCtx(ExecCtx(), sess.ctx) then return sess.work[tbl] end
	return core.DB and core.DB[tbl]
end

function S:End()
	self.session = nil
	self:Changed()
end

function S:Scope()
	local ctx = self.session and self.session.ctx or ActiveCtx()
	local prm = PRM()
	if prm and prm.IsPRMContext and ctx and prm:IsPRMContext(ctx) then
		local name = CommDKP.ContextTeamName and CommDKP:ContextTeamName(ctx) or (L.PRMTEAMFALLBACK or "Community Team")
		return { kind = "team", name = name, ctx = ctx }
	end
	local guild = GetGuildInfo and GetGuildInfo("player")
	return { kind = "guild", name = guild or L.GUILD or "Guild", ctx = ctx }
end

------------------------------------------------
-- §3.5 session API
------------------------------------------------
function S:RegisterFlusher(surface, fn)
	if flushers[surface] and type(fn) == "function" then
		local list = flushers[surface]
		list[#list + 1] = fn
	end
end

local function Flush(surface)
	local geh = geterrorhandler and geterrorhandler() or function(e) return e end
	for _, fn in ipairs(flushers[surface] or {}) do xpcall(fn, geh) end
end

function S:OnUIChange(fn)
	if type(fn) == "function" then listeners[#listeners + 1] = fn end
end

function S:Diff(surface, opts)
	local sess = self.session
	if not sess then return {} end
	if opts and opts.flush then Flush(surface) end
	return P.Diff(sess.base, sess.work, surface)
end

function S:Count(surface, opts)
	if not self.session then return 0 end
	return #self:Diff(surface, opts)
end

function S:Summary(surface)
	local rows = self:Diff(surface)
	local out, n = {}, #rows
	for i = 1, math.min(5, n) do out[i] = rows[i] end
	return { rows = out, more = n - #out, count = n }
end

-- Recompute counts and notify every UI listener (pills, Save/Discard/Broadcast states).
function S:Changed(surface)
	local counts = { looting = self:Count("looting"), dkp = self:Count("dkp") }
	local geh = geterrorhandler and geterrorhandler() or function(e) return e end
	for _, fn in ipairs(listeners) do xpcall(fn, geh, counts, surface) end
	return counts
end

local function ResetSurface(sess, surface)
	for _, path in ipairs(OwnedLeaves(sess.base, sess.work, surface)) do
		local tbl = path:match("^([^%.]+)")
		sess.work[tbl] = sess.work[tbl] or {}
		P.WritePath(sess.work, path, GetPath(sess.base, path))
	end
end

function S:Discard(surface)
	local sess = self.session
	if not sess then return end
	ResetSurface(sess, surface)
	self:Changed(surface)
	if surface == "looting" then
		if CommDKP.RefreshModesWindow then CommDKP:RefreshModesWindow() end
	elseif CommDKP.RefreshOptionsUI then
		CommDKP:RefreshOptionsUI()
	end
	if self.session and self:Count("looting") == 0 and self:Count("dkp") == 0 then self:End() end
end

function S:DiscardAll()
	local sess = self.session
	if not sess then return end
	for _, surface in ipairs(S.SURFACES) do ResetSurface(sess, surface) end
	self:End()
	if CommDKP.RefreshModesWindow then CommDKP:RefreshModesWindow() end
	if CommDKP.RefreshOptionsUI then CommDKP:RefreshOptionsUI() end
end

function S:CheckAuthority()
	local sess = self.session
	if not sess then return true end
	local can = CommDKP.CanManage and CommDKP:CanManage("settings.edit", nil, sess.ctx)
	local db = SavedTables(sess.ctx)
	if not can or db ~= sess.dbRef then
		self:DiscardAll()
		local win = core.ModesWindow
		if not can and win and win.IsShown and win:IsShown() then win:Hide() end
		return false
	end
	return true
end

function S:Rebase()
	local sess = self.session
	if not sess then return 0 end
	if not self:CheckAuthority() then return 0 end
	sess = self.session
	if not sess or not SameCtx(ExecCtx(), sess.ctx) then return 0 end
	Flush("looting"); Flush("dkp")
	local _, saved = SavedTables(sess.ctx)
	local n = P.Rebase(sess.base, sess.work, saved)
	self:Changed()
	return n
end
