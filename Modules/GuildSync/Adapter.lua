--[[
	GuildSync adapter (AD-46 §13.1-13.3, §13.5; AD-58): authors officer mutations into the journal, dedupes,
	and applies verified journal ops directly through GS.Apply (AD-58), time-sliced on the shared Slice_Run
	queue, with one coalesced UI refresh per batch (FlushRefresh).
	Never call SendAddonMessage* here; the journal broadcast goes through GS.Engine (CommGate).
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.Adapter = GS.Adapter or {}
local A = GS.Adapter

local SEP = "\31"

A.MAP = {
	CommDKPDKPDist = "AWARD", CommDKPDecay = "DECAY", CommDKPLootDist = "LOOT", CommDKPDelSync = "DEL_HIST",
	CommDKPDelLoot = "DEL_LOOT", CommDKPAddUsers = "ROSTER_ADD", CommDKPDelUsers = "ROSTER_DEL",
	CommDKPSetPrice = "PRICE", CommDKPTeams = "TEAMS",
}
A.SETTINGS_PREFIX = { CommDKPDKPModes = "modes", CommDKPMinBid = "min", CommDKPMaxBid = "max" }

-- Index-keyed kinds and the legacy table that holds their rows (full-table dedupe fallback).
local INDEX_TABLE = { AWARD = "DKPHistory", DECAY = "DKPHistory", DEL_HIST = "DKPHistory", LOOT = "Loot", DEL_LOOT = "Loot" }

A.digests = A.digests or {}
A.replay = A.replay or setmetatable({}, { __mode = "k" })   -- AD-60 §8.3: ops being replayed above a snapshot cut (never a field on the op)

function A:ResetDedupe() self.digests = {} end
A.restore = A.restore or setmetatable({}, { __mode = "k" })   -- AD-90 §4.5: ops queued by RestoreUnapplied
A.restored = A.restored or 0                                  -- restored ops that actually changed data
A.lastOwn = A.lastOwn or {}
A.lastNotice = A.lastNotice or {}
A.dirty = A.dirty or {}
A.queue, A.qHead, A.qTail = A.queue or {}, A.qHead or 1, A.qTail or 0       -- session only (AD-58 §4.3)

local function Trace(fmt, ...)
	local PRM = CommDKP.PRM
	if PRM and PRM.Trace then PRM:Trace(fmt, ...) end
end

local function C()
	return GS.Engine and GS.Engine.C or {}
end

local function Copy(v)
	return GS.Journal.Copy(v)
end

------------------------------------------------
-- §13.3 dedupe
------------------------------------------------
-- Returns key, info. info = { kind, ct, index } for index keys (full-table fallback), nil otherwise.
function A:DedupeKey(k, x)
	if type(x) ~= "table" then return nil end
	if k == "TEAM_INFO" then return nil end                  -- AD-77 D-77.6: LWW is the only dedupe (A -> B -> A re-save)
	if k == "LC_MEMBER" then return nil end                  -- AD-86 §3.2: same (promote -> demote -> promote)
	local H = CommDKP.PRM and CommDKP.PRM.Hash
	if INDEX_TABLE[k] then
		local d = x.d
		if type(d) ~= "table" or d.index == nil or x.ct == nil then return nil end
		return "i:" .. tostring(x.ct) .. SEP .. tostring(d.index), { kind = k, ct = tostring(x.ct), index = d.index }
	end
	if not H then return nil end
	local payload = x.d
	if payload == nil then payload = x.tl end
	if payload == nil then return nil end
	local t
	if k == "TEAMS" then t = "*"
	elseif k == "ROSTER_ADD" then t = tostring(x.tt or x.ct)
	else t = tostring(x.ct) end
	return "d:" .. H.H64(k .. SEP .. t .. SEP .. H.CanonicalEncode(payload))
end

local function IndexSeenInTable(info, ctx)
	local P = GS.Apply
	local b
	if ctx and P and P.Buckets then
		b = P.Buckets(ctx, info.ct)
	else
		local rows, loot, hist = CommDKP:GetTeamBuckets(info.ct)
		b = { rows = rows, loot = loot, hist = hist }
	end
	local tbl = (INDEX_TABLE[info.kind] == "Loot") and b.loot or b.hist
	if type(tbl) ~= "table" then return false end
	return CommDKP:Index_FindByIndex(tbl, info.index) ~= nil     -- whole table (D-58.7), no Table_Search
end

function A:Seen(key, info, ctx)
	if type(key) ~= "string" then return false end
	if key:sub(1, 2) == "i:" then
		if info and GS.Journal:HasIndex(info.ct, info.index) then return true end
		return info ~= nil and IndexSeenInTable(info, ctx)
	end
	local at = self.digests[key]
	if not at then return false end
	if GetTime() - at <= (C().DIGEST_WINDOW or 120) then return true end
	self.digests[key] = nil
	return false
end

function A:Mark(key, info)
	if type(key) ~= "string" then return end
	if key:sub(1, 2) == "i:" then
		if info then GS.Journal:MarkIndex(info.ct, info.index) end
		return
	end
	self.digests[key] = GetTime()
end

-- AD-77: nil-guarded refresh hook (Calendar + Guild Team Overview); the module may not be loaded.
local function NoteTeamInfoChanged()
	local TI = GS.TeamInfo
	if TI and TI.NoteChanged then TI:NoteChanged() end
end

-- Marks the dedupe key of a journal op (author side and apply side).
function A:MarkKey(op)
	local k = op.k == "IMPORT" and op.x.ik or op.k
	local key, info = self:DedupeKey(k, op.x)
	if key then self:Mark(key, info) end
	return key
end

------------------------------------------------
-- AD-74 §2 (CDKP-070): Static / Zero Sum Static StoreBids rows carry x.d.dkp = { {bidder, dkp}, ... }, which the
-- shipped validator rejects ("amount": dkp is an AMOUNT_KEY). On the wire the list travels as x.d.dkplist, sorted,
-- capped and size-fitted; the apply seam maps it back so CommDKP_Loot keeps its dkp = {...} shape.
------------------------------------------------
A.LOOT_LIST_KEY = "dkplist"
A.LOOT_LIST_MAX = 80
A.LOOT_FIT_MAX = GS.MAX_OP or 2000

-- AD-74 §4.3: deep copy + total order (value desc, bidder asc, spec asc), capped at LOOT_LIST_MAX.
local function SortedCopy(list)
	local out = {}
	for _, e in ipairs(list) do
		if type(e) == "table" then out[#out + 1] = Copy(e) end
	end
	table.sort(out, function(a, b)
		local va, vb = tonumber(a.dkp) or 0, tonumber(b.dkp) or 0
		if va ~= vb then return va > vb end
		local ba, bb = tostring(a.bidder), tostring(b.bidder)
		if ba ~= bb then return ba < bb end
		return tostring(a.spec) < tostring(b.spec)
	end)
	for i = #out, A.LOOT_LIST_MAX + 1, -1 do out[i] = nil end
	return out
end

-- AD-74 §4.4: largest prefix of list whose print-safe OP envelope fits A.LOOT_FIT_MAX; nil when 0 entries fit.
local function FitList(k, x, list)
	if #list == 0 then return nil end
	local LS = LibStub
	local Ser = LS and LS("AceSerializer-3.0", true)
	local LD = LS and LS("LibDeflate", true)
	if not (Ser and LD) then return list end
	local budget = A.LOOT_FIT_MAX - 48     -- slack: the real hash / ts bytes deflate slightly differently from the placeholders
	local PRM = CommDKP.PRM
	local me = PRM and PRM.Store and PRM.Store.CanonicalName(CommDKP:GetPlayerName()) or ""
	local d = x.d
	local function probe(n)
		local saved = d[A.LOOT_LIST_KEY]
		local part
		if n > 0 then
			part = {}
			for i = 1, n do part[i] = list[i] end
		end
		d[A.LOOT_LIST_KEY] = part
		-- Header placeholders are worst-case LENGTH and high-entropy (real hashes are incompressible; "ffff..." deflates to almost nothing
		-- and under-counted the real op by up to ~40 print-safe bytes).
		local env = { v = 1, g = "9e3779b9", k = "OP", d = { op = {
			a = me, c = me .. "#c2b2", s = 2147483647, p = "7f4a7c15d1b54a32", h = "c2b2ae3d27d4eb4f",
			L = 2147483647, ts = 2147483647, e = 2147483647, k = k, t = x.ct or "*", x = x } } }
		local ok, size = pcall(function()
			return #LD:EncodeForPrint(LD:CompressDeflate(Ser:Serialize(env), { level = 9 }))
		end)
		d[A.LOOT_LIST_KEY] = saved
		return ok and size <= budget
	end
	if probe(#list) then return list end
	if not probe(0) then return nil end
	local lo, hi = 0, #list - 1           -- lo is known-good
	while lo < hi do
		local mid = math.floor((lo + hi + 1) / 2)
		if probe(mid) then lo = mid else hi = mid - 1 end
	end
	if lo == 0 then return nil end
	for i = #list, lo + 1, -1 do list[i] = nil end
	return list
end

-- AD-74 §2.2: x must be the caller's own copy (never the local row, never op.x). Identity unless k is LOOT/DEL_LOOT
-- and x.d.dkp is a table (such an op cannot pass today's validator, so every other op stays byte-identical).
function A.LootToWire(k, x)
	if k ~= "LOOT" and k ~= "DEL_LOOT" then return x end
	local d = type(x) == "table" and x.d or nil
	if type(d) ~= "table" or type(d.dkp) ~= "table" then return x end
	local list = SortedCopy(d.dkp)
	d.dkp = nil
	d[A.LOOT_LIST_KEY] = nil
	d[A.LOOT_LIST_KEY] = FitList(k, x, list)
	return x
end

-- AD-74 §2.3: apply seam, on the already-copied payload only. Idempotent.
function A.LootFromWire(d)
	if type(d) == "table" and d.dkp == nil and type(d[A.LOOT_LIST_KEY]) == "table" then
		d.dkp, d[A.LOOT_LIST_KEY] = d[A.LOOT_LIST_KEY], nil
	end
	return d
end

-- AD-74 §2.2.1: J:Author with a deterministic final fallback (journal the bare row without the list).
local FIT_WHY = { size = true, nodes = true, depth = true, string = true }
local function AuthorLoot(k, t, x)
	local J = GS.Journal
	local op, why, text = J:Author(k, t, x)
	if not op and FIT_WHY[why] and type(x.d) == "table" and x.d[A.LOOT_LIST_KEY] ~= nil then
		x.d[A.LOOT_LIST_KEY] = nil
		Trace("gsync: %s bid list dropped (%s)", tostring(k), tostring(why))
		op, why, text = J:Author(k, t, x)
	end
	return op, why, text
end

------------------------------------------------
-- §13.2 author side (AD-57: author once)
------------------------------------------------
-- AD-60 §11.3: bumped on every local table write (applied op, authored op) so an officer snapshot cut can detect change.
A.writeSeq = A.writeSeq or 0

local RecordedFail   -- forward declaration; defined with the other authoring helpers below

-- AD-98 §5.3: read-only. Would AuthorOnce record a Guild change right now? Returns true, or false, "role" | "notready".
function A:CanAuthorNow()
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return false, "notready" end
	if not (IsInGuild and IsInGuild() and core.IsOfficer == true) then return false, "role" end
	if not GS.Journal:Ready() then return false, "notready" end
	return true
end

-- AD-57 §3.1: Guild Mode officer data is authored once into the journal. SendData routes JOURNALED prefixes here.
function A:AuthorOnce(prefix, data, targetTeam)
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return end
	if not (IsInGuild and IsInGuild() and core.IsOfficer == true) then return end
	local J = GS.Journal
	local k = self.MAP[prefix]
	if not (k or self.SETTINGS_PREFIX[prefix]) then return end
	self.writeSeq = self.writeSeq + 1
	if not J:Ready() then RecordedFail(k or "SETTINGS", "notready"); return end
	local ct = tostring(CommDKP:GetCurrentTeamIndex())
	local tt = tostring(targetTeam or ct)
	if self.SETTINGS_PREFIX[prefix] then
		if self.RecordSettingsDiff then
			self:RecordSettingsDiff{ scope = "guild", source = "broadcast",
				tables = { [self.SETTINGS_PREFIX[prefix]] = true },
				force = true,                                -- AD-68 D-68.3: Broadcast/Save re-asserts
				items = (prefix ~= "CommDKPDKPModes") and type(data) == "table" and data[2] or nil }
		end
		return
	end
	local D = GS.Digest
	if D then                                            -- AD-59 §3.4: digest cache invalidation before authoring
		if k == "TEAMS" then D.InvalidateAll()
		elseif k == "ROSTER_ADD" then D.Invalidate(tt)
		else D.Invalidate(ct) end
	end
	local x = { d = Copy(data), ct = ct, tt = tt }
	if k == "TEAMS" then
		x.tl = Copy(CommDKP:GetTable(CommDKP_DB, false).teams)
		x.d = nil
	end
	local t = (k == "TEAMS") and "*" or ((k == "ROSTER_ADD") and tt or ct)
	if k == "ROSTER_ADD" or k == "ROSTER_DEL" then
		if type(data) == "table" and self.AuthorRows then self:AuthorRows(k, t, Copy(data), ct, tt) end
		return
	end
	local op, why, text
	if k == "LOOT" or k == "DEL_LOOT" then
		op, why, text = AuthorLoot(k, t, A.LootToWire(k, x))     -- AD-74 §2.2
	else
		op, why, text = J:Author(k, t, x)
	end
	if not op then RecordedFail(k, why); return end
	self:MarkKey(op)
	local E = GS.Engine
	if E and E.BroadcastOp then E:BroadcastOp(op, text) end
	if E and E.ScheduleHead then E:ScheduleHead("authored") end
	if k == "TEAMS" then NoteTeamInfoChanged() end           -- AD-77 D-73.7: local rename / add repaints names
end

------------------------------------------------
-- AD-86 §3.2 Loot Council membership: one LWW register per team per member; the register is the store
------------------------------------------------
function A.CouncilGroup(idx, name)
	return "lcm:" .. tostring(idx) .. ":" .. name:lower()
end

-- The register value of an LC_MEMBER op.
function A.CouncilValue(op)
	local d = op.x.d
	return { on = d.on, n = d.n, a = op.a, ts = op.ts }
end

-- Authors one promote (on = true) / demote (on = false) for guild team idx. Returns true, or false, why.
-- name is the canonical member name; the roster check belongs to the caller.
function A:AuthorCouncil(idx, name, on)
	local PRM, J, E = CommDKP.PRM, GS.Journal, GS.Engine
	if PRM and PRM.routing then return false, "routing" end
	if not (IsInGuild and IsInGuild()) then return false, "noguild" end
	if core.IsOfficer ~= true then return false, "role" end
	if J.readOnly then return false, "readonly" end
	if not J:Ready() then return false, "notready" end
	local ok, key = self:CanPublishSettings("save")          -- AD-68 gate, non-printing variant
	if not ok then return false, key == "GSYNC_PUB_NOTOFFICER" and "role" or "notready" end
	idx = tostring(idx)
	local x = { ct = idx, tt = idx, d = { n = name, on = on } }
	local op, why, text = J:Author("LC_MEMBER", idx, x, { hlc = true })
	if not op then return false, why or "author" end
	J:SetLWW(A.CouncilGroup(idx, op.x.d.n), op, A.CouncilValue(op))
	self.writeSeq = (self.writeSeq or 0) + 1
	if E and E.BroadcastOp then E:BroadcastOp(op, text) end
	if E and E.ScheduleHead then E:ScheduleHead("authored") end
	NoteTeamInfoChanged()
	return true
end

------------------------------------------------
-- §13.5 receiver side
------------------------------------------------
local reported = {}

local function GroupName(g)
	local L = core.L
	return L and rawget(L, "GSYNC_GRP_" .. g:upper()) or g
end

-- Tells an officer whose very recent edit of group g just lost; at most once per group per 60 s.
function A:LoserNotice(g, op)
	if core.IsOfficer ~= true then return end
	local own = self.lastOwn[g]
	if not own or own.L < op.L - 50 or GetTime() - own.at > 60 then return end
	local last = self.lastNotice[g]
	if last and GetTime() - last < 60 then return end
	self.lastNotice[g] = GetTime()
	local L = core.L
	local fmt = L and rawget(L, "GSYNC_LWW_LOST") or "Guild Sync: your %s change was superseded by %s."
	CommDKP:Print(fmt:format(GroupName(g), tostring(op.a)))
end

local function ItemId(group, team, v, k)
	if type(v) ~= "table" then return nil end
	local id
	if group == "min" then id = v.itemID or (type(k) == "string" and k or nil) else id = v.item end
	if id == nil then return nil end
	return "p" .. group .. ":" .. tostring(team) .. SEP .. tostring(id)
end

-- PRICES: x.d = { { team, items }, ... } (legacy data[2] shape). Drops items losing per-item LWW; returns kept count.
local function FilterPrices(op)
	local J = GS.Journal
	local group = op.x.g
	local kept, groups = 0, {}
	local list = type(op.x.d) == "table" and op.x.d or {}
	for _, info in ipairs(list) do
		local team = type(info) == "table" and info[1] or nil
		local items = type(info) == "table" and info[2] or nil
		if team ~= nil and type(items) == "table" then
			local out = {}
			for k, v in pairs(items) do
				local gid = ItemId(group, team, v, k)
				if gid and J:LWWBeats(gid, op) then
					out[k] = v
					groups[#groups + 1] = { gid, v }
					kept = kept + 1
				end
			end
			info[2] = out
		end
	end
	return kept, groups
end

local function FilterRoster(op)
	local J = GS.Journal
	local team = op.k == "ROSTER_ADD" and (op.x.tt or op.x.ct) or op.x.ct
	local out, groups = {}, {}
	for _, row in ipairs(type(op.x.d) == "table" and op.x.d or {}) do
		local player = type(row) == "table" and row.player or nil
		if type(player) == "string" then
			local gid = "r:" .. tostring(team) .. SEP .. player
			if J:LWWBeats(gid, op) then
				out[#out + 1] = row
				groups[#groups + 1] = gid
			end
		end
	end
	return out, groups
end

local function ApplyOne(op, ctx)
	local J = GS.Journal
	local mine = A.restore[op]; A.restore[op] = nil       -- AD-90 §4.5
	if J:IsApplied(op) then return end
	J:Observe(op.L)
	local k = op.k == "IMPORT" and op.x.ik or op.k
	if op.k == "BASE" then
		local adopted = J.AdoptBase and J:AdoptBase(op)
		J:MarkApplied(op)
		if adopted then A:CheckBase(op) end
		return
	end
	local key, info = A:DedupeKey(k, op.x)
	local isSetting = (k == "SET_MODES" or k == "SET_MIN" or k == "SET_MAX" or k == "TEAM_INFO" or k == "LC_MEMBER")
	if key and not isSetting and A:Seen(key, info, ctx) then   -- settings: LWW is the only dedupe (R-46T3-1)
		J:MarkApplied(op)                                -- already applied (IMPORT + original op, or a repeat)
		return
	end
	local P = GS.Apply
	local fn = P and P[k]
	if type(fn) ~= "function" then
		J:MarkApplied(op)
		return
	end
	local x = op.x
	local d, tl = Copy(x.d), Copy(x.tl)
	if k == "LOOT" or k == "DEL_LOOT" then A.LootFromWire(d) end     -- AD-74 §2.3: on the copy only, spec kept verbatim
	local lwwSet = {}                                    -- { group, value } applied after the applier ran
	if k == "SET_MODES" then
		if not J:LWWBeats("modes", op) then J:MarkApplied(op); return end
		if type(d) == "table" and type(d[1]) == "table" then
			d[1].ZeroSumBank = Copy(core.DB and core.DB.modes and core.DB.modes.ZeroSumBank)   -- live state is never replaced
		end
		A:LoserNotice("modes", op)
		lwwSet[1] = { "modes", x.d }
	elseif k == "SET_MIN" or k == "SET_MAX" then
		local g = k == "SET_MIN" and "min" or "max"
		if not J:LWWBeats(g, op) then J:MarkApplied(op); return end
		A:LoserNotice(g, op)
		lwwSet[1] = { g, x.d }
	elseif k == "PRICES" then
		local g = x.g
		local kept, groups = FilterPrices({ x = { g = g, d = d }, L = op.L, c = op.c, s = op.s })
		if kept == 0 then J:MarkApplied(op); return end
		for _, g2 in ipairs(groups) do lwwSet[#lwwSet + 1] = { g2[1], g2[2] } end     -- per-item value: PriceChanges sees it unchanged
	elseif k == "PRICE" then
		local link = type(d) == "table" and d.link
		local id = link and select(5, CommDKP:ParseItemLink(link)) or (type(d) == "table" and d.itemID)
		if id ~= nil then
			local gid = "pmin:" .. tostring(x.ct) .. SEP .. tostring(id)
			if not J:LWWBeats(gid, op) then J:MarkApplied(op); return end
			lwwSet[1] = { gid, nil }
		end
	elseif k == "TEAMS" then
		if not J:LWWBeats("teams", op) then J:MarkApplied(op); return end
		lwwSet[1] = { "teams", x.tl }
	elseif k == "TEAM_INFO" then                         -- AD-77 §2.5: one LWW register per team; the register is the store
		local g = "tinfo:" .. tostring(x.ct)
		if not J:LWWBeats(g, op) then J:MarkApplied(op); return end
		lwwSet[1] = { g, GS.TeamInfo and GS.TeamInfo.ValueOf and GS.TeamInfo.ValueOf(op) or nil }
	elseif k == "LC_MEMBER" then                         -- AD-86 §3.2: per-member LWW; never touches DKP tables
		local g = A.CouncilGroup(x.ct, x.d.n)
		if not J:LWWBeats(g, op) then J:MarkApplied(op); return end
		lwwSet[1] = { g, A.CouncilValue(op) }
	elseif k == "ROSTER_ADD" or k == "ROSTER_DEL" then
		local rows, groups = FilterRoster({ k = k, x = { d = d, ct = x.ct, tt = x.tt }, L = op.L, c = op.c, s = op.s })
		if #rows == 0 then J:MarkApplied(op); return end
		d = rows
		for _, gid in ipairs(groups) do lwwSet[#lwwSet + 1] = { gid, nil } end
	end

	local x2 = { ct = x.ct, tt = x.tt, tl = tl, g = x.g, d = d }
	local all, fresh = ctx.dirty, nil                   -- AD-90 §4.5: a restore counts only what its applier changed
	if mine then fresh = {}; ctx.dirty = fresh end
	local ok, err = xpcall(fn, geterrorhandler(), P, ctx, x2, op)
	if fresh then
		ctx.dirty = all
		for f, v in pairs(fresh) do all[f] = v end
		local changed
		if k == "ROSTER_ADD" then changed = fresh.classGraph else changed = next(fresh) ~= nil end   -- roster alone: row existed
		if ok and changed then A.restored = A.restored + 1 end
	end
	if not ok and not reported[k] then
		reported[k] = true
		Trace("gsync: apply %s failed: %s", tostring(k), tostring(err))
	end
	A.writeSeq = A.writeSeq + 1
	local D = GS.Digest                                    -- AD-59 §3.4: invalidate after the applier ran (ok or not)
	if D then
		if k == "TEAMS" then D.InvalidateAll()
		elseif k == "ROSTER_ADD" then D.Invalidate(tostring(x.tt or x.ct))
		elseif k == "AWARD" or k == "DECAY" or k == "LOOT" or k == "DEL_HIST" or k == "DEL_LOOT" or k == "ROSTER_DEL" then
			D.Invalidate(tostring(x.ct))
		end
	end
	for _, e in ipairs(lwwSet) do J:SetLWW(e[1], op, e[2]) end
	if key then A:Mark(key, info) end
	J:MarkApplied(op)
	if k == "TEAM_INFO" or k == "TEAMS" or k == "LC_MEMBER" then NoteTeamInfoChanged() end
end

------------------------------------------------
-- AD-58 §4.3: time-sliced apply queue on the shared Slice_Run runner
------------------------------------------------
local function NewCtx()
	return { rev = CommDKP:GetTableKeyRev(), B = {}, dirty = A.dirty }
end

local function Step(job, deadline)
	local ctx = job.state.ctx
	if not ctx then ctx = NewCtx(); job.state.ctx = ctx end
	ctx.replayOps = A.replay
	ctx.dirty = A.dirty                     -- FlushRefresh swaps A.dirty; never write to a stale set
	ctx.B, ctx.rev = {}, CommDKP:GetTableKeyRev()   -- AD-59 F-58.R2: fresh bucket cache per tick
	local did = 0
	local P = GS.Apply
	while A.qHead <= A.qTail do
		local op = A.queue[A.qHead]
		if did > 0 and P and P.IsLargeUnit(op) then return false end        -- a large unit always starts a fresh tick
		local ok, err = pcall(ApplyOne, op, ctx)
		if not ok then
			pcall(GS.Journal.MarkApplied, GS.Journal, op)
			Trace("gsync: ApplyOne failed: %s", tostring(err))
		end
		A.replay[op] = nil                      -- 60D-2: st.log keeps ops alive past the weak key; never leak a replay mark
		A.queue[A.qHead] = nil
		A.qHead = A.qHead + 1
		did = did + 1
		A.applyPending = A.qTail - A.qHead + 1
		if CommDKP:Slice_Expired(deadline) then return false end
	end
	A.queue, A.qHead, A.qTail, A.applyPending = {}, 1, 0, 0
	return true
end

-- list: verified ops. Applied in (L, c, s) order within each call; calls drain from one FIFO queue (D-58.9).
function A:ApplyVerified(list, opts)
	if type(list) ~= "table" or #list == 0 then return end
	local ops = {}
	local replay = type(opts) == "table" and opts.replay
	for i, op in ipairs(list) do
		ops[i] = op
		if replay then A.replay[op] = true end
	end
	table.sort(ops, function(a, b)
		if a.L ~= b.L then return a.L < b.L end
		if a.c ~= b.c then return a.c < b.c end
		return a.s < b.s
	end)
	if type(opts) == "table" and type(opts.onDone) == "function" then
		A.doneCbs = A.doneCbs or {}
		A.doneCbs[#A.doneCbs + 1] = opts.onDone
	end
	local q = A.queue
	for i = 1, #ops do q[A.qTail + i] = ops[i] end
	A.qTail = A.qTail + #ops
	A.applyPending = A.qTail - A.qHead + 1     -- R-46R-1 M-3: read by Engine:State priority 3
	CommDKP:Slice_Run("gsync.apply", GS.GM(Step), {
		onDone = function()
			A:FlushRefresh("batch")
			local cbs = A.doneCbs
			A.doneCbs = nil
			if cbs then for i = 1, #cbs do pcall(cbs[i]) end end   -- the shared job may predate this call's opts
		end,
		onError = function()
			A.queue, A.qHead, A.qTail, A.applyPending = {}, 1, 0, 0
			for k in pairs(A.replay) do A.replay[k] = nil end
			local cbs = A.doneCbs
			A.doneCbs = nil
			if cbs then for i = 1, #cbs do pcall(cbs[i]) end end
		end,
	})
end

------------------------------------------------
-- AD-90 §4.4-4.5: replay held changes that are missing from the tables (login restore)
------------------------------------------------
-- Returns the number queued (not the number that changes anything).
function A:RestoreUnapplied()
	local J = GS.Journal
	if not J:Ready() then return 0 end
	local held = J:Unapplied()
	if #held == 0 then return 0 end
	-- Changes already queued, or received this session, are on the normal apply path: not missing from the data.
	local queued = {}
	for i = self.qHead, self.qTail do
		local op = self.queue[i]
		if op then queued[tostring(op.c) .. SEP .. tostring(op.s)] = true end
	end
	local list = {}
	for _, op in ipairs(held) do
		local key = tostring(op.c) .. SEP .. tostring(op.s)
		if not queued[key] and not J.arrived[key] then list[#list + 1] = op end
	end
	if #list == 0 then return 0 end
	Trace("gsync: restoring %d held change(s) missing from the tables", #list)
	for _, op in ipairs(list) do self.restore[op] = true end
	self:ApplyVerified(list, { replay = true, onDone = function() A:RestoreNotice() end })
	return #list
end

-- Officer-only, at most once per session, and only when a restored change altered data.
function A:RestoreNotice()
	local n = self.restored
	self.restored = 0
	if n == 0 or self.restoreNoticed then return end
	local PRM, officer = CommDKP.PRM, nil
	if PRM and PRM.routing then officer = core.GMIsOfficer else officer = core.IsOfficer end
	if officer ~= true then return end
	self.restoreNoticed = true
	local L = core.L
	local fmt = L and rawget(L, "GSYNC_RESTORED") or "Guild Sync: restored %d change(s) that were missing from your data."
	CommDKP:Print(fmt:format(n))
end

------------------------------------------------
-- AD-58 §5: coalesced, deferred UI refresh
------------------------------------------------
local function Guard(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		local h = geterrorhandler and geterrorhandler()
		if h then h(err) end
	end
end

function A:FlushRefresh(reason)
	local d = self.dirty
	if next(d) == nil then return end
	if (InCombatLockdown and InCombatLockdown()) or CommDKP:IsMessagingRestricted() then return end   -- stays dirty
	local ui = CommDKP.UIConfig
	if not (ui and ui:IsShown()) then
		if ui and self.showHooked ~= ui and ui.HookScript then
			self.showHooked = ui
			ui:HookScript("OnShow", function() C_Timer.After(0, function() A:FlushRefresh("show") end) end)
		end
		if d.modes and core.ModesWindow and core.ModesWindow:IsShown() and CommDKP.RefreshModesWindow then
			Guard(CommDKP.RefreshModesWindow, CommDKP); d.modes = nil   -- separate floater; no sort/filter
		end
		return
	end
	self.dirty = {}
	local L = core.L
	if d.loot then
		Guard(function() CommDKP:LootHistory_Reset(); CommDKP:LootHistory_Update(L["NOFILTER"]) end)
	end
	if d.dkpHist and CommDKP.ConfigTab6 and CommDKP.ConfigTab6.history and CommDKP.ConfigTab6:IsShown() then
		Guard(CommDKP.DKPHistory_Update, CommDKP, true)
	end
	if d.roster then Guard(CommDKP.FilterDKPTable, CommDKP, core.currentSort, "reset") end
	if d.classGraph then
		if core.ClassGraph then Guard(CommDKP.ClassGraph_Update, CommDKP) else Guard(CommDKP.ClassGraph, CommDKP) end
	end
	if d.options and CommDKP.RefreshOptionsUI then Guard(CommDKP.RefreshOptionsUI, CommDKP) end
	if d.modes and CommDKP.RefreshModesWindow then Guard(CommDKP.RefreshModesWindow, CommDKP) end
	if d.prices and CommDKP.RefreshPriceTable then Guard(CommDKP.RefreshPriceTable, CommDKP) end
	if d.teams then
		local teams = CommDKP:GetTable(CommDKP_DB, false).teams
		if ui.TeamViewChangerDropDown and CommDKP.DD and type(teams) == "table"
			and type(teams[CommDKP:GetCurrentTeamIndex()]) == "table" then
			Guard(function() CommDKP.DD:UIDropDownMenu_SetText(ui.TeamViewChangerDropDown, CommDKP:GetCurrentTeamName()) end)
		end
	end
	if (d.roster or d.loot or d.dkpHist or d.pip) and CommDKP.StatusVerify_Update then
		Guard(CommDKP.StatusVerify_Update, CommDKP)
	end
end
A.FlushRefresh = GS.GM(A.FlushRefresh)

------------------------------------------------
-- §13.4 settings diff (chunk 46G) and the AD-47 commit seam
------------------------------------------------
local function SameValue(a, b)
	if a == b then return true end
	if type(a) == "table" or type(b) == "table" then
		if type(a) ~= "table" or type(b) ~= "table" then return false end
		for k, v in pairs(a) do
			if not SameValue(v, b[k]) then return false end
		end
		for k in pairs(b) do
			if a[k] == nil then return false end
		end
		return true
	end
	local n = tonumber(a)
	return n ~= nil and n == tonumber(b)
end

local function StripModes(m)
	local out = {}
	if type(m) ~= "table" then return out end
	for k, v in pairs(m) do
		if k ~= "ZeroSumBank" and not (type(k) == "string" and k:sub(1, 1) == "_") then out[k] = Copy(v) end
	end
	return out
end

function RecordedFail(k, why)
	local L = core.L
	local fmt = L and rawget(L, "GSYNC_NOTRECORDED") or "Guild Sync: this change was saved only on your client and was not shared with the guild (%s: %s). Make the change again; an automatic repair can undo changes that were not shared."
	CommDKP:Print(fmt:format(k, tostring(why)))
end

-- AD-57 §3.3(a): ROSTER_ADD / ROSTER_DEL rows are chunked by the author; each chunk is its own op (per-row LWW on apply).
function A:AuthorRows(k, t, rows, ct, tt)
	local J, E = GS.Journal, GS.Engine
	local sent = 0
	self.writeSeq = self.writeSeq + 1
	if GS.Digest then GS.Digest.Invalidate(k == "ROSTER_ADD" and tt or ct) end    -- AD-59 §3.4
	local function Go(from, to)
		local part = rows
		if from ~= 1 or to ~= #rows then
			part = {}
			for i = from, to do part[#part + 1] = rows[i] end
		end
		local op, why, text = J:Author(k, t, { d = part, ct = ct, tt = tt })
		if op then
			self:MarkKey(op)
			if E and E.BroadcastOp then E:BroadcastOp(op, text) end
			sent = sent + 1
		elseif (why == "size" or why == "nodes") and to > from then
			local m = from + math.floor((to - from + 1) / 2) - 1
			Go(from, m)
			Go(m + 1, to)
		else
			RecordedFail(k, why)
		end
	end
	-- Start from <= ROW_CHUNK rows so a 1,000-row roster never hashes / encodes a ~100 KB op just to be refused;
	-- a chunk that is still too big for MAX_OP / MAX_NODES keeps halving (the spec's split rule).
	local ROW_CHUNK = 64
	for from = 1, #rows, ROW_CHUNK do Go(from, math.min(#rows, from + ROW_CHUNK - 1)) end
	if sent > 0 and E and E.ScheduleHead then E:ScheduleHead("authored") end
	return sent
end

local function ValueSize(v)
	local H = CommDKP.PRM and CommDKP.PRM.Hash
	local ok, s = pcall(H.CanonicalEncode, v)
	return ok and type(s) == "string" and #s or 256
end

-- Changed price items of group g ("min"|"max") per team vs the per-item LWW value.
-- Returns { { team = "1", items = { { gid, key, v }, ... } }, ... }, items sorted by gid.
local function PriceChanges(g, list, force)
	local st = GS.Journal:Get()
	local lww = st and st.lww or {}
	local teams = {}
	if type(list) ~= "table" then return teams end
	for _, info in ipairs(list) do
		local team = type(info) == "table" and info[1] or nil
		local items = type(info) == "table" and info[2] or nil
		if (type(team) == "string" or type(team) == "number") and type(items) == "table" then
			local ts = tostring(team)
			local rows = {}
			for k, v in pairs(items) do
				local gid = ItemId(g, ts, v, k)
				if gid then
					local key = g == "min" and tostring(v.itemID ~= nil and v.itemID or k) or nil
					local e = lww[gid]
					if force or not (type(e) == "table" and e.v ~= nil and SameValue(v, e.v)) then
						rows[#rows + 1] = { gid = gid, key = key, v = v }
					end
				end
			end
			if #rows > 0 then
				table.sort(rows, function(a, b) return a.gid < b.gid end)
				teams[#teams + 1] = { team = ts, items = rows }
			end
		end
	end
	return teams
end

-- Packs changed items into PRICES ops under the MAX_OP budget. Every items table is built fresh from the
-- sorted rows (contiguous array for max, string-keyed map for min): never a filtered copy of a sparse table.
function A:RecordPrices(g, list, ct, opts)
	local J, E = GS.Journal, GS.Engine
	local teams = PriceChanges(g, list, type(opts) == "table" and opts.force or false)
	if #teams == 0 then return 0 end
	local budget = (C().MAX_OP or 2000) - 700
	local n = 0
	local d, meta, size, count, items, curTeam

	local function Flush()
		if d and count > 0 then
			local op, why, text = J:Author("PRICES", ct, { g = g, d = d, ct = ct, tt = ct }, { hlc = type(opts) == "table" and opts.hlc or false })
			if not op then
				RecordedFail("PRICES", why)
			else
				for _, r in ipairs(meta) do J:SetLWW(r.gid, op, r.v) end
				if E and E.BroadcastOp then E:BroadcastOp(op, text) end
				n = n + 1
			end
		end
		d, meta, size, count, items, curTeam = nil, nil, 0, 0, nil, nil
	end
	Flush()

	for _, tm in ipairs(teams) do
		for _, r in ipairs(tm.items) do
			local sz = ValueSize(r.v) + #(r.key or "") + 12
			if count > 0 and size + sz > budget then Flush() end
			if not d then d, meta = {}, {} end
			if curTeam ~= tm.team then
				items = {}
				d[#d + 1] = { tm.team, items }
				curTeam = tm.team
				size = size + 24
			end
			if g == "max" then items[#items + 1] = Copy(r.v) else items[r.key] = Copy(r.v) end
			meta[#meta + 1] = r
			count = count + 1
			size = size + sz
		end
		curTeam = nil          -- the next team opens its own { team, items } entry
	end
	Flush()
	return n
end

-- AD-68 D-68.4 publish gate. kind = "save" | "broadcast". Returns true, or false, reasonKey, arg.
local PUB_PEER_WINDOW = 120
function A:CanPublishSettings(kind)
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return true end
	local inGuild = IsInGuild and IsInGuild()
	if kind == "broadcast" and not inGuild then return false, "GSYNC_PUB_NOGUILD" end
	if not CommDKP:CanManage("settings.edit") then return false, "GSYNC_PUB_NOTOFFICER" end
	if inGuild and not GS.Journal:Ready() then return false, "GSYNC_PUB_NOTREADY" end
	if inGuild then
		local E = GS.Engine
		local missing = E and E.Missing and E:Missing() or 0
		if type(missing) == "number" and missing > 0 and E.peers then
			local now = GetTime()
			for _, p in pairs(E.peers) do
				if type(p) == "table" and type(p.at) == "number" and now - p.at <= PUB_PEER_WINDOW then
					return false, "GSYNC_PUB_CATCHUP", missing
				end
			end
		end
	end
	if type(A.applyPending) == "number" and A.applyPending > 0 then
		return false, "GSYNC_PUB_CATCHUP", A.applyPending
	end
	return true
end

local PUB_FALLBACK = {
	GSYNC_PUB_NOGUILD = "Guild settings were not sent: you are not in a guild.",
	GSYNC_PUB_NOTOFFICER = "Guild settings were not sent: only officers can publish guild settings.",
	GSYNC_PUB_NOTREADY = "Guild settings were not sent: Guild Sync is not ready yet. Try again in a moment.",
	GSYNC_PUB_CATCHUP = "Guild settings were not sent: Guild Sync is still catching up (%d changes). Your edits are kept; try again in a moment.",
}
function CommDKP:CanPublishGuildSettings(kind)
	if not (GS and A.CanPublishSettings) then return true end
	local ok, key, arg = A:CanPublishSettings(kind)
	if ok then return true end
	local L = core.L
	local msg = (L and rawget(L, key)) or PUB_FALLBACK[key] or key
	if arg ~= nil and msg:find("%%d") then msg = msg:format(arg) end
	self:Print(msg)
	return false
end

-- ev = { scope, source, tables, items, force }. Idempotent unless force: one op per changed group (nothing changed -> 0 ops).
function A:RecordSettingsDiff(ev)
	ev = type(ev) == "table" and ev or {}
	local J, E = GS.Journal, GS.Engine
	local PRM = CommDKP.PRM
	if not (IsInGuild and IsInGuild() and core.IsOfficer == true and J:Ready() and not (PRM and PRM.routing)) then
		return true, 0
	end
	local t = ev.tables
	local want = {
		modes = t == nil or t.modes or t.DKPBonus or false,
		min = t == nil or t.MinBidBySlot or t.min or false,
		max = t == nil or t.MaxBidBySlot or t.max or false,
	}
	local ct = tostring(CommDKP:GetCurrentTeamIndex())
	local st = J:Get()
	local n = 0
	for _, g in ipairs({ "modes", "min", "max" }) do
		if want[g] then
			local cur
			if g == "modes" then
				local db = core.DB or {}
				cur = { StripModes(db.modes), Copy(db.DKPBonus), Copy(db.raiders) }
			else
				cur = { Copy(core.DB and core.DB[g == "min" and "MinBidBySlot" or "MaxBidBySlot"]) or {}, {} }
			end
			local e = st and st.lww and st.lww[g]
			if ev.force or not (type(e) == "table" and e.v ~= nil and SameValue(cur, e.v)) then
				local k = g == "modes" and "SET_MODES" or (g == "min" and "SET_MIN" or "SET_MAX")
				local op, why, text = J:Author(k, "*", { d = cur, ct = ct, tt = ct }, { hlc = ev.source ~= "bootstrap" })
				if not op then
					RecordedFail(k, why)
				else
					Trace("gsync: settings %s authored L=%d force=%s src=%s", g, op.L, tostring(ev.force), tostring(ev.source))
					J:SetLWW(g, op, cur)           -- same value shape the receiver stores (x.d)
					self.lastOwn[g] = { L = op.L, at = GetTime() }
					if E and E.BroadcastOp then E:BroadcastOp(op, text) end
					self.writeSeq = self.writeSeq + 1
					n = n + 1
				end
			end
		end
	end
	if ev.items ~= nil then
		for _, g in ipairs({ "min", "max" }) do
			if want[g] then n = n + self:RecordPrices(g, ev.items, ct, { force = ev.force, hlc = ev.source ~= "bootstrap" }) end
		end
	end
	if n > 0 and E and E.ScheduleHead then E:ScheduleHead("authored") end
	return true, n
end

------------------------------------------------
-- 46H: BASE epochs (§11.8, §13.7), bootstrap, digest checks (§11.9)
------------------------------------------------
local function IsHex16(v)
	return type(v) == "string" and #v == 16 and v:match("^[0-9a-f]+$") ~= nil
end

local function AfterGM(sec, fn) C_Timer.After(sec, GS.GM(fn)) end

-- AD-59 §3.6: per-client first-run jitter 0..8.0 s (0.1 steps), deterministic per player name (no PRNG draw).
local function Jitter()
	if A.jitter then return A.jitter end
	local name = tostring(CommDKP:GetPlayerName() or "")
	local h = 0
	for i = 1, #name do h = math.fmod(h * 1000003 + name:byte(i) + 1, 67108859) end
	A.jitter = math.fmod(h, (GS.Engine and GS.Engine.C and GS.Engine.C.DIGEST_JITTER or 8) * 10 + 1) / 10
	return A.jitter
end
A.Jitter = Jitter

-- Authors BASE{ e }; on "size" retries with the lower half of the chains dropped from the reference.
local function AuthorBase(e, vv, dg)
	local J = GS.Journal
	local op, why, text
	for _ = 1, 6 do
		op, why, text = J:Author("BASE", "*", { d = { e = e, vv = vv, dg = dg } })
		if op or why ~= "size" then break end
		local names = {}
		for c in pairs(vv) do names[#names + 1] = c end
		if #names <= 1 then break end
		table.sort(names, function(a, b) return vv[a].s < vv[b].s end)
		for i = 1, math.ceil(#names / 2) do vv[names[i]] = nil end
	end
	return op, why, text
end

-- One pending timer; a newer call replaces it.
function A:ScheduleBase(reason, delay)
	local token = (self.baseToken or 0) + 1
	self.baseToken = token
	AfterGM(delay or 0, function() A:FireBase(token, reason, 0) end)
end

function A:FireBase(token, reason, tries)
	if token ~= self.baseToken then return end
	local J, E = GS.Journal, GS.Engine
	local PRM = CommDKP.PRM
	if not (IsInGuild and IsInGuild() and core.IsOfficer == true and J:Ready()) or (PRM and PRM.routing) then return end
	local accepted = GS.Digest.Request(GS.GM(function(dg)    -- AD-59 §3.6: async digest
		if token ~= A.baseToken then return end
		if not (IsInGuild and IsInGuild() and core.IsOfficer == true and J:Ready()) or (PRM and PRM.routing) then return end
		local st2 = J:Get()
		if not st2 then return end
		local op, why, text = AuthorBase(st2.epoch + 1, J:VV(), dg)
		if not op then RecordedFail("BASE", why); return end
		if E and E.BroadcastOp then E:BroadcastOp(op, text) end
		if J:AdoptBase(op) then self:CheckBase(op) end
		if E and E.ScheduleHead then E:ScheduleHead("authored") end
	end))
	if not accepted then                               -- combat: the digest is deferred
		if tries < 20 then AfterGM(15, function() A:FireBase(token, reason, tries + 1) end) end
	end
end

-- §11.8 rule 1: an officer at epoch 0 that heard no HEAD with e >= 1 publishes the settings, then BASE{ e = 1 }.
function A:Bootstrap()
	local J, E = GS.Journal, GS.Engine
	local PRM = CommDKP.PRM
	if not (IsInGuild and IsInGuild() and core.IsOfficer == true and J:Ready()) or (PRM and PRM.routing) then return end
	local st = J:Get()
	if st.epoch ~= 0 or st.base ~= nil or self.bootstrapped then return end
	for _, a in pairs(st.attest) do
		if type(a) == "table" and type(a.e) == "number" and a.e >= 1 then return end
	end
	for _, h in pairs(E and E.hints or {}) do
		if type(h.e) == "number" and h.e >= 1 then return end
	end
	-- R-46T2A-1: relayed guild state (any chain not mine, verified or quarantined) is existing guild state.
	-- Return without setting self.bootstrapped so a later call can still run.
	if type(st.q) == "table" and next(st.q) ~= nil then return end
	local me = PRM and PRM.Store and PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	local mine = type(me) == "string" and me ~= "" and (me .. "#") or nil
	for c, ch in pairs(type(st.log) == "table" and st.log or {}) do
		if type(ch) == "table" and next(ch) ~= nil and not (mine and type(c) == "string" and c:sub(1, #mine) == mine) then return end
	end
	self.bootstrapped = true
	local ct = tostring(CommDKP:GetCurrentTeamIndex())
	self:RecordSettingsDiff{ scope = "guild", source = "bootstrap", tables = { modes = true, min = true, max = true } }
	local teams = CommDKP:GetTable(CommDKP_DB, false).teams
	if type(teams) == "table" then
		local op, why, text = J:Author("TEAMS", "*", { tl = Copy(teams), ct = ct, tt = ct })
		if op then
			J:SetLWW("teams", op, op.x.tl)
			self:MarkKey(op)
			if E and E.BroadcastOp then E:BroadcastOp(op, text) end
		else
			RecordedFail("TEAMS", why)
		end
	end
	for _, g in ipairs({ "min", "max" }) do
		-- same { team, items } shape as BuildBidBroadcastData, without its GetGuildTeamList(true) write of team.index
		local list = {}
		for _, tm in ipairs(CommDKP:GetGuildTeamList()) do
			local idx = tostring(tm[1])
			list[#list + 1] = { idx, CommDKP:GetTable(g == "max" and CommDKP_MaxBids or CommDKP_MinBids, true, idx) }
		end
		self:RecordPrices(g, list, ct)
	end
	self:ScheduleBase("bootstrap", 1)
end

-- Reference check for an adopted BASE: its own (c, s) is not part of x.d.vv.
function A:CheckBase(op)
	local d = type(op.x) == "table" and op.x.d
	if type(d) ~= "table" then return end
	self:ScheduleDigestCheck(d.vv, d.dg, op.a, d.e, op)
end

-- F-59.R1: where the local vv stands against a clean reference. -> "past" | "behind" | "fork" | "equal"
local function Position(cleanVV, base)
	local cur = GS.Journal:VV()
	local behind = false
	for c, r in pairs(cleanVV) do
		local have = cur[c] and cur[c].s or 0
		local adj = base ~= nil and c == base.c and cur[c] ~= nil and cur[c].s == base.s
		if adj then have = base.s - 1 end
		if have > r.s then return "past" end
		if have < r.s then
			behind = true
		elseif not adj and r.h and cur[c] and cur[c].h ~= r.h then
			return "fork"
		end
	end
	return behind and "behind" or "equal"
end

-- ref = { [c] = { s, h|nil } }, dg = { [team] = hex }. Runs when the local vv equals ref and no bulk legacy
-- stream is active (retired); retried every 15 s (max 20); dropped once the local vv moves past ref.
function A:ScheduleDigestCheck(ref, dg, by, e, base)
	if type(ref) ~= "table" or type(dg) ~= "table" then return end
	local clean, cleanVV = {}, {}
	for team, hex in pairs(dg) do
		if type(team) == "string" and #team <= 8 and GS.Digest.IsDigest(hex) then clean[team] = hex end
	end
	for c, v in pairs(ref) do
		if type(c) == "string" and type(v) == "table" and type(v.s) == "number" then
			cleanVV[c] = { s = v.s, h = IsHex16(v.h) and v.h or nil }
		end
	end
	if next(clean) == nil then return end
	local token = (self.checkToken or 0) + 1
	self.checkToken = token                            -- the newest reference replaces older ones
	local tries = 0
	local Run
	local function Retry()
		tries = tries + 1
		if tries <= 20 then AfterGM(15, Run) end
	end
	Run = function()
		if token ~= A.checkToken then return end
		local J = GS.Journal
		local st = J:Get()
		if not (st and J:Ready()) then return end
		if e ~= nil and e ~= st.epoch then return end  -- a different epoch's reference
		local pos = Position(cleanVV, base)
		if pos == "past" then return end               -- moved past: the next CP covers it
		if pos == "fork" then J:SetDiverged("fork", by); return end
		if pos == "behind" then return Retry() end
		local function Mismatch(dg)
			for team, hex in pairs(clean) do
				if dg[team] ~= hex then return true end
			end
			return false
		end
		local function cb2(fresh)                       -- I-59.2: SetDiverged only after a fresh compute
			if token ~= A.checkToken then return end
			if Position(cleanVV, base) ~= "equal" then return end   -- F-59.R1: local vv moved during the compute
			if Mismatch(fresh) then
				if J:HasGap() then return end              -- AD-90 I-90.3: my extra changes explain it; the next CP re-checks
				J:SetDiverged(base and "base" or "cp", by)
			else
				J:ClearDiverged()
			end
		end
		local function cb(mine)
			if token ~= A.checkToken then return end
			if Position(cleanVV, base) ~= "equal" then return end   -- F-59.R1
			if not Mismatch(mine) then J:ClearDiverged(); return end
			if not GS.Digest.Request(GS.GM(cb2), { fresh = true }) then Retry() end
		end
		if not GS.Digest.Request(GS.GM(cb)) then return Retry() end    -- combat
	end
	AfterGM(2 + Jitter(), Run)
end

if CommDKP.RegisterSettingsCommitListener and not A.listener then
	A.listener = GS.GM(function(ev)
		if type(ev) == "table" and ev.scope == "guild" then A:RecordSettingsDiff(ev) end
	end)
	CommDKP.RegisterSettingsCommitListener(A.listener)
end
