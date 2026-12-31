--[[
	PRM op log and materializer (AD-38 §6).
	team.log[author][seq] is the single source of truth: one hash chain per author, a Lamport clock for the total
	order, de-duplication by (author, seq). Materialize is a pure function of (team.base, team.log, team.roles) and
	rebuilds the team's tables in place. All DKP inside an op is integer hundredths.
	Loads before comm.lua: CommDKP.Sync is never referenced at load time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Ops = PRM.Ops or {}
local Ops = PRM.Ops

local LibDeflate = LibStub:GetLibrary("LibDeflate")

local floor, ceil, huge = math.floor, math.ceil, math.huge
local sort, concat = table.sort, table.concat

local MAX_NAME = 64
local MAX_STRING = 512
local MAX_PLAYERS = 80
local MAX_PLAYERS_STRING = MAX_PLAYERS * (MAX_NAME + 1)   -- the comma list is bounded per entry, not as one string
local MAX_DEPTH = 6                                       -- x itself is depth 1
local MAX_NODES = 4000
local MAX_INT = 4503599627370496                          -- 2^52: L + 1 and sums stay exact
local SLICE_MS = 7                                        -- yield early enough that one slice stays within 8 ms
local BUCKET = "0"
local OUTPUT_TABLES = { "DKPTable", "DKPHistory", "Loot", "Standby", "Archive", "MinBids", "MaxBids" }

------------------------------------------------
-- AD-38 §6.3: kinds, merge classes and authority. ROLES changes are not ops: they are a separate chain (§8.1).
------------------------------------------------
Ops.KINDS = {
	AWARD      = { class = "commutative", action = "any.officer" },
	ADJUST     = { class = "commutative", action = "dkp.adjust" },
	DECAY      = { class = "commutative", action = "dkp.decay" },
	LOOT       = { class = "commutative", action = "loot.award" },
	DEL_HIST   = { class = "commutative", action = "history.delete" },
	DEL_LOOT   = { class = "commutative", action = "history.delete" },
	ROSTER_ADD = { class = "state", action = "roster.edit" },
	ROSTER_DEL = { class = "state", action = "roster.edit" },
	STANDBY    = { class = "state", action = "standby.edit" },
	SETTINGS   = { class = "state", action = "settings.edit",
		groups = { modes = "settings.edit", minbid = "price.edit", maxbid = "price.edit", team = "settings.edit" } },
	PRICE      = { class = "state", action = "price.edit" },
	TEAMINFO   = { class = "state", action = "info.edit" },   -- AD-76 §2.1: Team MOTD / Raiding Schedule
	LCMEMBER   = { class = "state", action = "lc.edit" },     -- AD-86 §3.1: Loot Council membership
	CHECKPOINT = { class = "marker", action = "any.officer" },
	COMPACT    = { class = "marker", action = "team.compact" },   -- AD-65 D-65.1: Creator-only cut marker
}
local KINDS = Ops.KINDS

-- The permission action an op needs; SETTINGS depends on its group.
function Ops.ActionFor(op)
	local kind = KINDS[op.ok]
	if not kind then return nil end
	if kind.groups then return kind.groups[op.x.g] or kind.action end
	return kind.action
end

------------------------------------------------
-- Small helpers
------------------------------------------------
local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function IsFinite(v)
	return type(v) == "number" and v == v and v ~= huge and v ~= -huge
end

local function IsInt(v)
	return not IsSecret(v) and IsFinite(v) and v == floor(v) and v <= MAX_INT and v >= -MAX_INT
end

local function IsText(v, max)
	return not IsSecret(v) and type(v) == "string" and #v <= max
end

local function IsName(v)
	return IsText(v, MAX_NAME) and v ~= ""
end

local function IsHash(v)
	return IsText(v, 16) and #v == 16 and v:match("^%x+$") ~= nil
end

local function Copy(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, val in pairs(v) do out[k] = Copy(val) end
	return out
end

local function Wipe(t)
	for k in pairs(t) do t[k] = nil end
	return t
end

-- Numbers before strings, each ascending: a fixed order for any pairs() whose order could change a result.
local function KeyLess(a, b)
	local ta, tb = type(a), type(b)
	if ta ~= tb then return ta == "number" end
	return a < b
end

local function SortedKeys(t)
	local keys = {}
	for k in pairs(t) do
		local kt = type(k)
		if kt == "string" or kt == "number" then keys[#keys + 1] = k end
	end
	sort(keys, KeyLess)
	return keys
end

-- Array of names from either form of a player list: the legacy "A B,C D," string or an array.
local function PlayerList(players)
	if type(players) == "table" then return players end
	local out = {}
	if type(players) == "string" then
		for name in players:gmatch("[^,]+") do out[#out + 1] = name end
	end
	return out
end

local function NewestSeq(chain)
	local top = 0
	if chain then
		for s in pairs(chain) do
			if type(s) == "number" and s > top then top = s end
		end
	end
	return top
end

------------------------------------------------
-- AD-38 §6.2: DKP units (B-4)
------------------------------------------------
function Ops.ToHundredths(v)
	if IsSecret(v) or not IsFinite(v) then return nil end
	if v >= 0 then return floor(v * 100 + 0.5) end
	return -floor(-v * 100 + 0.5)
end

function Ops.FromHundredths(n)
	return n / 100
end
local FromHundredths = Ops.FromHundredths

------------------------------------------------
-- AD-38 §6.1: preimage and hash
------------------------------------------------
function Ops.CoreOf(op)
	return { a = op.a, s = op.s, p = op.p, L = op.L, ts = op.ts, rv = op.rv, ok = op.ok, x = op.x }
end

-- AD-64 R-11: session-only test instrumentation. Never read by addon logic, never persisted.
core.PRMProbe = core.PRMProbe or {}
local function Probe(key)
	local p = core.PRMProbe
	p[key] = (p[key] or 0) + 1
end

-- AD-65 §3.1: compaction constants. Tests may override fields; production never does.
Ops.C = {
	COMPACT_AT = 5000, MAX_TAIL = 4000, CUT_MIN_AGE = 86400, CUT_INTERVAL = 3600, MAX_SHARDS = 512,
	RAW_BUDGET = floor(((PRM.Wire and PRM.Wire.MAX_OP or 2000) - 16) * 3 / 4), SHARD_SLACK = 24,
	BASE_STAGE_TTL = 300, MAX_BASE_UNITS = 400000, CPOK_KEEP = 32,
}

-- AD-65 §3.4/§5.4: session-only, weak-keyed by team table
local topSeq = setmetatable({}, { __mode = "k" })             -- [team] = { [author] = highest stored s }

-- Deliberately not gated on base.v == 2: WalkChains skips every slot <= base.vv regardless of base.v, so BaseSeq,
-- Append, Ingest, Missing and NeedsBase must agree with it.
local function BaseSeq(team, a)
	local vv = type(team.base) == "table" and type(team.base.vv) == "table" and team.base.vv or nil
	local e = vv and vv[a]
	if type(e) == "table" and IsInt(e.s) then return e end
	return { s = 0, h = PRM.Hash.ZERO }
end

local function TopSeq(team, a)
	local t = topSeq[team]
	if not t then
		t = {}
		topSeq[team] = t
	end
	if t[a] == nil then t[a] = NewestSeq(team.log and team.log[a]) end   -- one scan per author per session
	return t[a]
end

local function NoteSeq(team, a, s)
	local t = topSeq[team]
	if t and t[a] ~= nil and s > t[a] then t[a] = s end
end

-- AD-65 §3.4/§6.3: session checkpoint index and floor, weak-keyed by team table
local cpIndex = setmetatable({}, { __mode = "k" })            -- [team] = index (see NewIndex)
local floorOf = setmetatable({}, { __mode = "k" })            -- [team] = { vv, key, source } | false (set by Run)
local floorStale = setmetatable({}, { __mode = "k" })         -- [team] = true once a COMPACT was stored (next Run recomputes)

-- Store paths only mark that something changed; the Run or Patch that follows is authoritative (I-65.5). O(1).
local function IndexStored(team, op)
	local idx = cpIndex[team]
	if idx then idx.dirty = true end
	if op.ok == "COMPACT" then floorStale[team] = true end
end

local RebuildNow   -- AD-64 §3.3: assigned in the slicer section; used by the Append clock-ceiling path
-- AD-64 §4.4/§4.6: assigned after the fold tables; used by Append and Ingest.
local TryPatch, FlushOwed
local batchDepth = 0                                       -- > 0 while ScheduleIngest runs a batch (R-10)
local legacyAuthoring = false                              -- R-4: set by Record (chunk 64C) around its Append call

-- AD-64 §7: the hash of an already encoded core (Ingest encodes once and reuses the string).
local function HashCore(teamId, raw)
	return PRM.Hash.H64(teamId .. "|" .. raw)
end

function Ops:HashOp(teamId, op)
	return HashCore(teamId, PRM.Hash.CanonicalEncode(Ops.CoreOf(op)))
end

------------------------------------------------
-- AD-38 §6.4: validation. Everything here is untrusted input.
------------------------------------------------
local function CheckTree(v, depth, budget, isRoot)
	if depth > MAX_DEPTH then return "depth" end
	for k, val in pairs(v) do
		budget.nodes = budget.nodes + 1
		if budget.nodes > MAX_NODES then return "nodes" end
		if IsSecret(k) or IsSecret(val) then return "secret" end
		if type(k) == "string" then
			if #k > MAX_STRING then return "string" end
			if k:sub(1, 1) == "_" then return "local_key" end     -- never sent, so it could not be re-verified
		elseif not IsFinite(k) then
			return "key"
		end
		local t = type(val)
		if t == "string" then
			local max = (isRoot and k == "players") and MAX_PLAYERS_STRING or MAX_STRING
			if #val > max then return "string" end
		elseif t == "number" then
			if not IsFinite(val) then return "number" end
		elseif t == "table" then
			local why = CheckTree(val, depth + 1, budget, false)
			if why then return why end
		elseif t ~= "boolean" then
			return "type"
		end
	end
	return nil
end

-- t is a table with keys exactly 1..n, n <= max (max nil: unbounded), every element accepted by check.
local function IsList(t, max, check)
	if type(t) ~= "table" then return false end
	local count = 0
	for _ in pairs(t) do count = count + 1 end
	if max and count > max then return false end
	for i = 1, count do
		if t[i] == nil or not check(t[i]) then return false end
	end
	return true
end

local function IsPlayers(players)
	if type(players) == "table" then return IsList(players, MAX_PLAYERS, IsName) end
	if type(players) ~= "string" then return false end
	local count = 0
	for name in players:gmatch("[^,]+") do
		count = count + 1
		if count > MAX_PLAYERS or #name > MAX_NAME then return false end
	end
	return true
end

local function IsTable(v) return type(v) == "table" end

local function IsPercent(v)
	return type(v) == "string" and v:match("^%-?%d*%.?%d+[eE%+%-%d]*%%$") ~= nil
end

local function CheckPerPlayer(x)
	if not IsPlayers(x.players) then return "players" end
	if x.dkp ~= nil or not IsList(x.dkpL, MAX_PLAYERS, IsInt) then return "dkp" end
	if #x.dkpL ~= #PlayerList(x.players) then return "dkp_align" end
	if x.pct ~= nil and not IsPercent(x.pct) then return "pct" end
	return nil
end

local function CheckAward(x)
	if not IsPlayers(x.players) then return "players" end
	if not IsInt(x.dkp) or x.dkpL ~= nil then return "dkp" end
	return nil
end

local function CheckLoot(x)
	if not IsName(x.player) then return "player" end
	if not IsInt(x.cost) then return "cost" end
	return nil
end

local PAYLOAD = {
	AWARD = CheckAward,
	ADJUST = CheckAward,
	DECAY = CheckPerPlayer,
	DEL_HIST = function(x)                     -- reversing a decay carries per-player amounts, anything else one
		if x.dkpL ~= nil then return CheckPerPlayer(x) end
		return CheckAward(x)
	end,
	LOOT = CheckLoot,
	DEL_LOOT = CheckLoot,
	ROSTER_ADD = function(x)
		local function IsRow(r)
			return type(r) == "table" and IsName(r.player) and (r.class == nil or type(r.class) == "string")
				and (r.src == nil or r.src == "addon" or r.src == "bid")
		end
		if not IsList(x.rows, MAX_PLAYERS, IsRow) then return "rows" end
		return nil
	end,
	ROSTER_DEL = function(x)
		if not IsList(x.pl, MAX_PLAYERS, IsName) then return "pl" end
		return nil
	end,
	STANDBY = function(x)
		if not IsList(x.list, nil, IsTable) then return "list" end
		return nil
	end,
	SETTINGS = function(x)
		if not KINDS.SETTINGS.groups[x.g or ""] then return "group" end
		if type(x.v) ~= "table" then return "value" end
		if x.g == "team" then                                 -- AD-41 §2.3 (BR-35.8)
			if type(x.v.dkpOthers) ~= "boolean" then return "value" end
			for k in pairs(x.v) do
				if k ~= "dkpOthers" then return "value" end
			end
		end
		return nil
	end,
	PRICE = function(x)
		if type(x.v) ~= "table" then return "value" end
		return nil
	end,
	TEAMINFO = function(x) return PRM.TeamInfo.CheckPayload(x) end,   -- AD-76 §2.1 (resolved at call time)
	LCMEMBER = function(x) return PRM.TeamInfo.CheckLC(x) end,        -- AD-86 §3.1
	COMPACT = function(x)                          -- AD-65 §3.2
		if not (IsHash(x.k) and IsName(x.ka) and IsInt(x.ks) and x.ks >= 1) then return "compact" end
		if not (IsInt(x.n) and x.n >= 1 and x.n <= Ops.C.MAX_SHARDS) then return "compact" end
		local k = x.key
		if type(k) ~= "table" or not (IsInt(k.L) and k.L >= 0 and IsText(k.a, MAX_NAME) and IsInt(k.s) and k.s >= 0) then
			return "compact"
		end
		return nil
	end,
	CHECKPOINT = function(x)
		if type(x.vv) ~= "table" or type(x.bal) ~= "table" then return "checkpoint" end
		if x.v == 2 then                              -- AD-65 §3.2: sharded v2 (no whole-state hash)
			if not (IsInt(x.i) and IsInt(x.n) and x.i >= 1 and x.i <= x.n and x.n <= Ops.C.MAX_SHARDS) then return "checkpoint" end
			local k = x.key
			if x.i == 1 then
				if type(k) ~= "table" or not (IsInt(k.L) and k.L >= 0 and IsText(k.a, MAX_NAME) and IsInt(k.s) and k.s >= 0) then
					return "checkpoint"
				end
			elseif k ~= nil then
				return "checkpoint"
			end
		elseif x.v ~= nil or not IsHash(x.sh) then          -- v1 (D-65.4): unchanged rule
			return "checkpoint"
		end
		for _, e in pairs(x.vv) do
			if type(e) ~= "table" or not IsInt(e.s) or not IsHash(e.h) then return "version_vector" end
		end
		for _, e in pairs(x.bal) do
			if type(e) ~= "table" or not (IsInt(e.dkp) and IsInt(e.lg) and IsInt(e.ls)) then return "bal" end
		end
		return nil
	end,
}

-- Standalone size of an op, measured the same way on every client: canonical bytes, compressed, print-safe
-- (the larger of the two codecs), so an accepted op always fits a page whichever codec a sender uses.
local function FitsWire(op, spare)
	local max = PRM.Wire.MAX_OP - (spare or 0)
	local raw = PRM.Hash.CanonicalEncode(Ops.CoreOf(op))
	if ceil(#raw * 4 / 3) + 16 <= max then return true end
	return #LibDeflate:EncodeForPrint(LibDeflate:CompressDeflate(raw, { level = 9 })) <= max
end

-- wire == true (AD-64 §7): a received op skips FitsWire; the author's Build already enforced it.
local function Shape(op, wire)
	if IsSecret(op) or type(op) ~= "table" then return "op" end
	local a = op.a
	if not IsName(a) or PRM.Store.CanonicalName(a) ~= a or not PRM.Store.IsFullName(a) then return "author" end
	if not (IsInt(op.s) and op.s >= 1) then return "s" end
	if not (IsInt(op.L) and op.L >= 1) then return "L" end
	if not (IsInt(op.ts) and op.ts >= 0) then return "ts" end
	if not (IsInt(op.rv) and op.rv >= 1) then return "rv" end
	if not IsHash(op.p) then return "p" end
	if not IsHash(op.h) then return "h" end
	if not IsText(op.ok, 16) or not rawget(KINDS, op.ok) then return "kind" end
	local x = op.x
	if IsSecret(x) or type(x) ~= "table" then return "x" end
	local why = CheckTree(x, 1, { nodes = 0 }, true) or PAYLOAD[op.ok](x)
	if why then return why end
	if wire ~= true and not FitsWire(op) then return "size" end
	return nil
end

-- ok, why. Shape, types and limits only; the hash needs the team id and is checked by Ingest.
function Ops:ValidateShape(op, wire)
	local ran, why = pcall(Shape, op, wire)
	if not ran then return false, "malformed" end
	if why then return false, why end
	return true
end

------------------------------------------------
-- AD-38 §6.5: append, ingest, de-duplication
------------------------------------------------
local function WritableTeam(teamId)
	if PRM.Store.readOnly then return nil, "readonly" end
	if IsSecret(teamId) or type(teamId) ~= "string" then return nil, "no_team" end
	if PRM.IsForeign(teamId) then return nil, "foreign" end      -- AD-91 §4.2: covers Append, Ingest, checkpoints, AdoptBase
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table" and type(team.roles) == "table") then return nil, "no_team" end
	return team
end

-- A hashed, validated, unstored op, or nil + why.
local function Build(teamId, a, s, p, L, ts, rv, ok, x)
	local op = { a = a, s = s, p = p, L = L, ts = ts, rv = rv, ok = ok, x = x, h = PRM.Hash.ZERO }
	local valid, why = Ops:ValidateShape(op)
	if not valid then return nil, why end
	op.h = Ops:HashOp(teamId, op)
	op._d = true
	return op
end

------------------------------------------------
-- AD-38 §6.8 R1: large payloads become several ops. A plan is { count = units, part = function(first, n, k) } where
-- part returns the payload of slice k holding units first .. first + n - 1. head: the first slice also carries
-- something that is not a unit (the by-slot defaults) and may carry nothing else.
------------------------------------------------
local function Shallow(t)
	local out = {}
	for k, v in pairs(t) do out[k] = v end
	return out
end

local function Range(list, first, n)
	local out = {}
	for i = 1, n do out[i] = list[first + i - 1] end
	return out
end

local function PlayerPlan(x, indexBase)
	if type(x.players) ~= "string" and type(x.players) ~= "table" then return nil end
	local names = PlayerList(x.players)
	if x.dkpL ~= nil and (type(x.dkpL) ~= "table" or #x.dkpL ~= #names) then return nil end
	local asString = type(x.players) == "string"
	local index = type(x.index) == "string" and x.index or indexBase
	return { count = #names, part = function(first, n, k)
		local part = Shallow(x)
		local slice = Range(names, first, n)
		part.players = asString and (concat(slice, ",") .. ",") or slice
		if x.dkpL ~= nil then part.dkpL = Range(x.dkpL, first, n) end
		part.index = index .. "#" .. k
		return part
	end }
end

local function ListPlan(field, appends)
	return function(x)
		local list = x[field]
		if type(list) ~= "table" then return nil end
		return { count = #list, part = function(first, n, k)
			local part = Shallow(x)
			part[field] = Range(list, first, n)
			if appends and k > 1 then part.more = true end
			return part
		end }
	end
end

-- Only this team's bucket is folded, so only its items are cut up; item keys are kept as they are.
local function PricePlan(x)
	local v = x.v
	if (x.g ~= "minbid" and x.g ~= "maxbid") or type(v) ~= "table" or type(v[2]) ~= "table" then return nil end
	local items
	for _, k in ipairs(SortedKeys(v[2])) do
		local info = v[2][k]
		if type(info) == "table" and tostring(info[1]) == BUCKET and type(info[2]) == "table" then
			items = info[2]
			break
		end
	end
	if not items then return nil end
	local keys = SortedKeys(items)
	local bySlot = type(v[1]) == "table" and v[1] or false
	return { count = #keys, head = bySlot ~= false, part = function(first, n, k)
		local slice = {}
		for i = first, first + n - 1 do slice[keys[i]] = items[keys[i]] end
		local part = Shallow(x)
		part.v = { k == 1 and bySlot, { { BUCKET, slice } } }
		return part
	end }
end

local PLANS = {
	AWARD = PlayerPlan,
	ADJUST = PlayerPlan,
	DECAY = PlayerPlan,
	DEL_HIST = PlayerPlan,
	ROSTER_ADD = ListPlan("rows"),
	ROSTER_DEL = ListPlan("pl"),
	STANDBY = ListPlan("list", true),
	SETTINGS = PricePlan,
}

local function TooLarge(why)
	return why == "size" or why == "nodes"
end

-- Consecutive slices of at most 80 units (fewer if a slice still does not fit). Nothing is stored here: all or none.
local function BuildSlices(teamId, a, s, p, L, ts, rv, ok, plan)
	local built, first, size = {}, 1, MAX_PLAYERS
	repeat
		local count = math.max(0, math.min(size, plan.count - first + 1))
		local n = #built
		local op, why = Build(teamId, a, s + n, n > 0 and built[n].h or p, L + n, ts, rv, ok, plan.part(first, count, n + 1))
		if op then
			built[n + 1] = op
			first = first + count
			if size == 0 then size = MAX_PLAYERS end
		elseif TooLarge(why) and count > 1 then
			size = floor(count / 2)
		elseif TooLarge(why) and count == 1 and n == 0 and plan.head then
			size = 0                                              -- the by-slot defaults go alone
		else
			return nil, why
		end
	until first > plan.count
	return built
end

-- The highest Lamport value in author a's stored chain.
local function TopL(team, a)
	local top = 0
	for _, op in pairs(a and team.log[a] or {}) do
		if type(op) == "table" and IsInt(op.L) and op.L > top then top = op.L end
	end
	return top
end

-- AD-64 §4.6: store and patch one slice at a time, so condition 8 holds per slice; any slice that is not patched
-- leaves one rebuild to schedule at the end. Shared by Append and the AD-65 sliced "author" job. Non-yielding.
local function StoreOps(self, team, teamId, a, built)
	local chain = team.log[a]
	if not chain then
		chain = {}
		team.log[a] = chain
	end
	local patching = not legacyAuthoring
	for _, op in ipairs(built) do
		if PRM.Store.IsV2Artifact(op) then                       -- AD-75 §3.3: the first stored v2 artifact upgrades the team
			local _, moved = PRM.Store:UpgradeTeam(team)
			if moved then self:InvalidateFold(teamId); patching = false end
		end
		chain[op.s] = op
		NoteSeq(team, a, op.s)
		if op.ok == "CHECKPOINT" or op.ok == "COMPACT" then IndexStored(team, op) end
		team.lamport = math.max(team.lamport or 0, op.L)
		if patching then patching = TryPatch(team, teamId, op) end
	end
	if not patching then self:ScheduleMaterialize(teamId) end
end

-- Appends a local op. Returns op, nil, ops (ops holds more than one only for a split payload) or nil, why.
function Ops:Append(teamId, ok, x)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return nil, whyTeam end
	if not PRM.Store:GetMyCharKey() then return nil, "not_ready" end
	local a = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	if not a or not PRM.Store.IsFullName(a) then return nil, "not_ready" end
	if type(x) ~= "table" or not rawget(KINDS, ok or "") then return nil, "kind" end
	local copied, own = pcall(PRM.Wire.StripLocal, x)       -- a private copy: the caller keeps mutating its table
	if not copied then return nil, "x" end

	-- AD-38 §15 MF-1: never behind my own chain; a clock at the ceiling is recomputed once before refusing
	local L = math.max(team.lamport or 0, TopL(team, a)) + 1
	if L > MAX_INT then
		RebuildNow(teamId)
		L = math.max(team.lamport or 0, TopL(team, a)) + 1
	end

	local chain = team.log[a]
	local bs = BaseSeq(team, a)                              -- AD-65 §5.3: never write under the base
	local top = math.max(NewestSeq(chain), bs.s)
	local s, p = top + 1, (chain and chain[top] and chain[top].h) or (top == bs.s and bs.s > 0 and bs.h) or PRM.Hash.ZERO
	local ts, rv = GetServerTime(), team.roles.rv

	local plan = PLANS[ok] and PLANS[ok](own, a .. "-" .. ts)
	local built, why
	if plan and plan.count > MAX_PLAYERS then                -- over the cap fails as "players"/"rows", not as "size"
		built, why = BuildSlices(teamId, a, s, p, L, ts, rv, ok, plan)
	else
		local op
		op, why = Build(teamId, a, s, p, L, ts, rv, ok, own)
		if op then
			built = { op }
		elseif TooLarge(why) and plan and (plan.count > 1 or (plan.head and plan.count == 1)) then
			built, why = BuildSlices(teamId, a, s, p, L, ts, rv, ok, plan)
		end
	end
	if not built then
		if TooLarge(why) then
			CommDKP:Print("Player-Ran: this change is too large to share and was not recorded (" .. ok .. ").")
			return nil, "op_too_large"
		end
		PRM:Trace("ops: append %s refused (%s)", tostring(ok), tostring(why))
		return nil, why
	end

	StoreOps(self, team, teamId, a, built)
	return built[1], nil, built
end

------------------------------------------------
-- AD-41 §2.3: pins. A roles entry (REVOKE, TRANSFER, QACCEPT, QREJECT) names the hash of one slot of an author's
-- chain; the stored ops that link down from it determine the slots below.
------------------------------------------------
local function PinsOf(team, a)
	local trust = PRM.Trust
	return trust and trust.PinsOf and trust:PinsOf(team, a) or {}
end

-- The genuine hash of slot s of author a, if the pins and stored ops determine it, else nil.
function Ops:Expected(team, a, s)
	local pin
	for _, candidate in ipairs(PinsOf(team, a)) do            -- sorted by s: the first at or above s is the nearest
		if candidate.s >= 1 and candidate.s >= s then
			pin = candidate
			break
		end
	end
	if not pin then return nil end
	local chain = team.log and team.log[a]
	local k, exp = pin.s, pin.h
	while k > s do
		local o = chain and chain[k]
		if not (o and o.h == exp) then return nil end
		k, exp = k - 1, o.p
	end
	if type(exp) ~= "string" then return nil end
	return exp
end

function Ops:PinVerified(team, op)
	local exp = self:Expected(team, op.a, op.s)
	return exp ~= nil and exp == op.h
end

-- { [s] = Expected(team, a, s) } for the slots that have one, in one pass over the stored ops; nil without pins.
local function ExpectedSlots(team, a, tick)
	local pins = PinsOf(team, a)
	if #pins == 0 then return nil end
	local chain = team.log and team.log[a] or {}
	local out, covered = {}, 0
	for _, pin in ipairs(pins) do                             -- each pin determines slots above the one before it
		if pin.s >= 1 and pin.s > covered then
			local k, exp = pin.s, pin.h
			while k > covered and type(exp) == "string" do
				out[k] = exp
				local o = chain[k]
				if not (o and o.h == exp) then break end
				k, exp = k - 1, o.p
				if tick then tick() end
			end
			covered = pin.s
		end
	end
	return out
end

-- "new"|"dup"|"equiv_kept"|"equiv_replaced"|"pinned"|"invalid", why. via = relaying officer, nil when direct from the
-- author.
function Ops:Ingest(teamId, op, via)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return "invalid", whyTeam end
	local valid, why = self:ValidateShape(op, true)       -- AD-64 §7: no FitsWire on a received op
	if not valid then return "invalid", why end
	local encoded, raw = pcall(function() return PRM.Hash.CanonicalEncode(Ops.CoreOf(op)) end)   -- one encode per op
	if not encoded then return "invalid", "hash" end
	local hashed, h = pcall(HashCore, teamId, raw)
	if not hashed or h ~= op.h then return "invalid", "hash" end

	-- only the hashed fields are taken: any local bookkeeping a sender attached is ignored
	local record = Copy(Ops.CoreOf(op))
	record.h = op.h
	record._d = via == nil
	record._via = via

	-- AD-65 D-65.12: a slot at or below the base lives in the base; nothing stored, no clock, no rebuild
	if op.s <= BaseSeq(team, op.a).s then return "below_base" end

	-- AD-41 §2.3: a slot the pins determine takes that op only, even into an empty slot; it never moves the clock
	local exp = self:Expected(team, op.a, op.s)
	if exp ~= nil and op.h ~= exp then
		team._pinned = (team._pinned or 0) + 1
		PRM:Trace("ops: %s:%d is not the pinned op, refused", op.a, op.s)
		return "pinned"
	end

	local chain = team.log[op.a]
	if not chain then
		chain = {}
		team.log[op.a] = chain
	end
	local have = chain[op.s]
	local result = "new"
	if have then
		if have.h == op.h then
			if via == nil and not have._d then have._d, have._via = true, nil end
			return "dup"
		end
		team._equiv = (team._equiv or 0) + 1
		if exp == nil then                                    -- otherwise this is the pinned op: it replaces
			PRM:Trace("ops: two different ops %s:%d, keeping the smaller hash", op.a, op.s)
			if not (op.h < have.h) then return "equiv_kept" end
		end
		result = "equiv_replaced"
	end
	local upMoved = false
	if PRM.Store.IsV2Artifact(record) then                   -- AD-75 §3.3: stored (not dup/equiv_kept/pinned) peer artifact
		local _, moved = PRM.Store:UpgradeTeam(team)
		if moved then self:InvalidateFold(teamId); upMoved = true end
	end
	chain[op.s] = record
	NoteSeq(team, op.a, op.s)
	if op.ok == "CHECKPOINT" or op.ok == "COMPACT" then IndexStored(team, op) end
	-- AD-38 §15 MF-1b: only a newly stored op that applies may move the clock. A dup schedules no rebuild, and a
	-- quarantined or rejected op is not part of the fold, so neither may leave a value behind.
	if self:Classify(team, record) == "apply" then
		team.lamport = math.max(team.lamport or 0, record.L)
	end
	if result == "new" and not upMoved and TryPatch(team, teamId, record) then return result end   -- AD-64 §4.6
	self:ScheduleMaterialize(teamId)
	return result
end

------------------------------------------------
-- AD-38 §6.6: Materialize
------------------------------------------------
local vvCache = setmetatable({}, { __mode = "k" })        -- [team] = vv (session only)
local rolesWait = setmetatable({}, { __mode = "k" })      -- [team] = true while an op is ahead of our roles
-- AD-64 §4.1: session-only fold cache, built by every full Commit; never persisted, never on the wire.
local fold = setmetatable({}, { __mode = "k" })           -- [team] = cache (see Commit)

-- AD-64 §4.1 / D-64.8: drop the cache (an out-of-band mutation happened) and rebuild from the log.
function Ops:InvalidateFold(teamId)
	if PRM.IsForeign(teamId) then return end                  -- AD-91 §4.2: no log, a rebuild would wipe mat
	local team = PRM:ResolveTeam(teamId)
	if team then fold[team] = nil end
	Probe("invalidate")
	return self:ScheduleMaterialize(teamId)
end

-- Enough shape to fold safely; SavedVariables may have been edited or damaged.
local function Usable(op)
	return type(op) == "table" and type(op.h) == "string" and type(op.p) == "string" and type(op.x) == "table"
		and type(op.L) == "number" and type(op.ts) == "number" and rawget(KINDS, op.ok or "") ~= nil
		and PAYLOAD[op.ok](op.x) == nil
end

-- Contiguous, correctly linked prefix per author, authors in byte order. visit(op) is called for each.
-- A prefix ends before a stored op that the pins show to be the wrong one; the second result names those authors
-- ({ [author] = true }, or nil).
local function WalkChains(team, visit, tick)
	Probe("logScan")                                          -- AD-65 AC-59.4: one whole-log sweep
	local base = type(team.base) == "table" and team.base or nil
	local baseVV = base and type(base.vv) == "table" and base.vv or {}
	local seen, authors = {}, {}
	for _, source in ipairs({ team.log or {}, baseVV }) do
		for a in pairs(source) do
			if type(a) == "string" and not seen[a] then
				seen[a] = true
				authors[#authors + 1] = a
			end
		end
	end
	sort(authors)
	local vv, repair = {}, nil
	for _, a in ipairs(authors) do
		local s, h = 0, PRM.Hash.ZERO
		if baseVV[a] then
			s, h = baseVV[a].s, baseVV[a].h
			vv[a] = { s = s, h = h }
		end
		local chain = team.log and team.log[a]
		local expected = ExpectedSlots(team, a, tick)
		local op = chain and chain[s + 1]
		while op do
			local exp = expected and expected[s + 1]
			if exp and op.h ~= exp then
				repair = repair or {}
				repair[a] = true
				break
			end
			if not (Usable(op) and op.a == a and op.s == s + 1 and op.p == h) then break end
			s, h = op.s, op.h
			vv[a] = { s = s, h = h }
			if visit then visit(op) end
			if tick then tick() end
			op = chain[s + 1]
		end
	end
	return vv, repair
end

-- Bottom-up merge sort that can yield between elements (table.sort cannot). less must be a strict total order.
local function SlicedSort(list, less, tick)
	Probe("slicedSort")
	local n = #list
	local src, dst = list, {}
	local width = 1
	while width < n do
		for lo = 1, n, width * 2 do
			local mid, hi = math.min(lo + width, n + 1), math.min(lo + width * 2, n + 1)
			local i, j = lo, mid
			for k = lo, hi - 1 do
				if i < mid and (j >= hi or not less(src[j], src[i])) then
					dst[k] = src[i]
					i = i + 1
				else
					dst[k] = src[j]
					j = j + 1
				end
				tick()
			end
		end
		src, dst = dst, src
		width = width * 2
	end
	return src
end

local function FoldOrder(p, q)
	if p.L ~= q.L then return p.L < q.L end
	if p.a ~= q.a then return p.a < q.a end
	return p.s < q.s
end

-- AD-65 §4.3: pure; exported for Trust (late-op rule). true when op sorts after key in fold order.
function Ops.FoldAfter(key, op)
	return FoldOrder(key, op)
end

local function KeyEq(p, q)
	return type(p) == "table" and type(q) == "table" and p.L == q.L and p.a == q.a and p.s == q.s
end

------------------------------------------------
-- AD-65 §6.3: checkpoint index. Built by every full Run from the ops it walks, kept exact by Patch; the store
-- paths only mark it dirty (IndexStored). Notes are O(1) (plus O(units) once, when a group completes); no log scans.
------------------------------------------------
local function NewIndex()
	return { groups = {}, slots = {}, pending = {}, cuts = {}, newest = nil, dirty = false }
end

-- Decide a group once all its shards are held: build the vv/bal unions (a duplicate key makes it malformed).
local function GroupFinish(index, team, g)
	if g.complete ~= nil or not g.head or g.have < g.n then return end
	local vv, bal = {}, {}
	for i = 1, g.n do
		local sh = g.shards[i]
		if not sh then return end
	end
	for i = 1, g.n do
		local x = g.shards[i].x
		for k, e in pairs(x.vv) do
			if vv[k] ~= nil then g.complete = false return end
			vv[k] = e
		end
		for k, e in pairs(x.bal) do
			if bal[k] ~= nil then g.complete = false return end
			bal[k] = e
		end
	end
	g.vv, g.bal, g.key, g.complete = vv, bal, g.head.x.key, true
	local head = g.head
	if not (team.cpOk and team.cpOk[head.h] ~= nil) then index.pending[head.h] = true end
	local cur = index.newest and index.groups[index.newest].head
	if not cur or head.L > cur.L or (head.L == cur.L and head.h < cur.h) then index.newest = head.h end
end

local function IndexNote(index, team, op)
	if op.ok == "COMPACT" then
		local cuts, at = index.cuts, #index.cuts + 1
		for i, c in ipairs(cuts) do
			if c == op then return end
			if FoldOrder(op, c) then at = i break end
		end
		table.insert(cuts, at, op)
		return
	end
	local x = op.x
	if op.ok ~= "CHECKPOINT" or x.v ~= 2 then return end   -- v1 checkpoints are never indexed (D-65.4)
	local s0 = op.s - x.i + 1
	if s0 < 1 then return end
	local gk = op.a .. ":" .. s0 .. ":" .. x.n
	local g = index.slots[gk]
	if not g then
		g = { a = op.a, s0 = s0, n = x.n, have = 0, shards = {} }
		index.slots[gk] = g
	end
	if g.shards[x.i] == nil then g.have = g.have + 1 end
	g.shards[x.i] = op
	if x.i == 1 then
		g.head = op
		index.groups[op.h] = g
	end
	GroupFinish(index, team, g)
end

local function AsTeam(t)
	if type(t) == "string" then return PRM:ResolveTeam(t) end
	return t
end

-- headH of the newest complete v2 group, then the group. O(1).
function Ops:NewestCheckpoint(t)
	local team = AsTeam(t)
	local idx = team and cpIndex[team]
	if not (idx and idx.newest) then return nil end
	return idx.newest, idx.groups[idx.newest]
end

-- AD-65 R-65G.1: { [headH] = group } of the session index (read-only: do not modify), nil without an index.
function Ops:CheckpointGroups(t)
	local team = AsTeam(t)
	local idx = team and cpIndex[team]
	return idx and idx.groups or nil
end

-- AD-65 R-65G.3: per-team count of finished full Commits (bumped by Run right after Commit; Commit itself is unchanged).
local commitGen = setmetatable({}, { __mode = "k" })
function Ops:CommitGen(t)
	local team = AsTeam(t)
	return team and commitGen[team] or 0
end

-- { [headH] = true }: complete groups whose result is not yet decided (session table: do not modify).
function Ops:PendingCheckpoints(t)
	local team = AsTeam(t)
	local idx = team and cpIndex[team]
	return idx and idx.pending or {}
end

function Ops:CheckpointGroup(t, headH)
	local team = AsTeam(t)
	local idx = team and cpIndex[team]
	return idx and idx.groups[headH] or nil
end

-- A copy of the last applied key of the committed fold, nil with no cache.
function Ops:LastKey(t)
	local team = AsTeam(t)
	local c = team and fold[team]
	local k = c and c.last
	return k and { L = k.L, a = k.a, s = k.s } or nil
end

-- Walked tail ops: sum over vvCache (O(authors), never TopSeq).
function Ops:TailCount(t)
	local team = AsTeam(t)
	local vv = team and vvCache[team]
	local n = 0
	if vv then
		for a, e in pairs(vv) do
			local d = e.s - BaseSeq(team, a).s
			if d > 0 then n = n + d end
		end
	end
	return n
end

-- AD-65 §4.1: O(1). { vv, key, source } or false. Falls back to the base alone before the first Run.
function Ops:FloorOf(t)
	local team = AsTeam(t)
	if not team then return false end
	local f = floorOf[team]
	if f ~= nil then return f end
	local b = team.base
	if type(b) == "table" and b.v == 2 and type(b.vv) == "table" and type(b.key) == "table" then
		return { vv = b.vv, key = b.key, source = "base" }
	end
	return false
end

-- AD-65 §3.2 valid COMPACT: the group it names is complete and walked, its head hash and shard-1 key match, and the
-- op classifies "apply" (so its author was the Creator at op.rv). Returns the group or nil.
local function ValidCut(team, index, op)
	local x = op.x
	local g = index.groups[x.k]
	if not (g and g.complete and g.a == x.ka and g.s0 == x.ks and g.n == x.n and KeyEq(g.key, x.key)) then return nil end
	if Ops:Classify(team, op) ~= "apply" then return nil end
	return g
end

-- Floor = the greater (FoldOrder) of team.base and the newest valid COMPACT. Called with floorOf[team] == false.
local function ComputeFloor(team, index)
	local best = false
	local b = team.base
	if type(b) == "table" and b.v == 2 and type(b.vv) == "table" and type(b.key) == "table" then
		best = { vv = b.vv, key = b.key, source = "base" }
	end
	for _, op in ipairs(index.cuts) do
		local g = ValidCut(team, index, op)
		if g and (not best or FoldOrder(best.key, op.x.key)) then
			best = { vv = g.vv, key = op.x.key, source = "cut", op = op }
		end
	end
	return best
end

local function NewestFirst(p, q)
	if p.date ~= q.date then return p.date > q.date end
	if p._L ~= q._L then return p._L > q._L end
	if p._a ~= q._a then return p._a < q._a end
	return p._s < q._s
end

-- AD-65 §5.1: linear merge of two lists sorted by less (a strict total order); tick() per element.
local function Merge(xs, ys, less, tick)
	if #xs == 0 then return ys end
	if #ys == 0 then return xs end
	local out, i, j, nx, ny = {}, 1, 1, #xs, #ys
	for k = 1, nx + ny do
		if i <= nx and (j > ny or not less(ys[j], xs[i])) then
			out[k] = xs[i]
			i = i + 1
		else
			out[k] = ys[j]
			j = j + 1
		end
		tick()
	end
	return out
end

-- Materialized view of a history or loot op: the legacy entry in display units plus the op fields.
local function Entry(op)
	Probe("entry")
	local x = op.x
	local e = Copy(x)
	if x.players ~= nil then
		local names = PlayerList(x.players)
		e.players = type(x.players) == "string" and x.players or (concat(names, ",") .. ",")
	end
	if type(x.dkpL) == "table" then
		local parts = {}
		for i = 1, #x.dkpL do parts[i] = tostring(FromHundredths(x.dkpL[i])) end
		-- the legacy decay format: one amount per player, then the percentage that marks it as a decay
		parts[#parts + 1] = x.pct or "-0%"
		e.dkp = concat(parts, ",")
		e.dkpL, e.pct = nil, nil
	elseif type(x.dkp) == "number" then              -- on loot, a "dkp" table is the legacy list of stored bids
		e.dkp = FromHundredths(x.dkp)
	end
	if type(x.cost) == "number" then e.cost = FromHundredths(x.cost) end
	e.date = IsFinite(x.date) and x.date or op.ts
	e.index = type(x.index) == "string" and x.index or (op.a .. "-" .. op.ts)
	e.deletedby = nil                                     -- derived from the delete ops below
	e._a, e._s, e._p, e._h, e._L, e._rv = op.a, op.s, op.p, op.h, op.L, op.rv
	return e
end

local function Balance(state, player)
	local b = state.balances[player]
	if not b then
		b = { dkp = 0, lg = 0, ls = 0 }
		state.balances[player] = b
	end
	return b
end

local function RosterEntry(state, player)
	local r = state.roster[player]
	if not r then
		r = { row = {} }
		state.roster[player] = r
	end
	return r
end

local function FoldEach(state, x, apply)
	local names = PlayerList(x.players)
	for i = 1, #names do
		apply(Balance(state, names[i]), x.dkpL and x.dkpL[i] or x.dkp)
	end
end

local function AddAward(b, d)
	b.dkp = b.dkp + d
	if d > 0 then b.lg = b.lg + d end
end

local function AddPlain(b, d)
	b.dkp = b.dkp + d
end

-- Reversal of a whole-amount entry, as DelSyncReceived applies it: a negative reversal also takes back lifetime.
local function AddReversal(b, d)
	b.dkp = b.dkp + d
	if d < 0 then b.lg = b.lg + d end
end

local function FoldAward(state, op)
	FoldEach(state, op.x, AddAward)
	state.history[#state.history + 1] = Entry(op)
end

local function ZeroNonDKP(x)           -- AD-84 D-84.7 / AD-86 D-86.10 (same rule as the guild-journal apply path)
	return x.cost == 0 and (x.p1c ~= nil or x.p1e ~= nil or x.lcr ~= nil)
end

local function FoldLoot(state, op)
	if not (ZeroNonDKP(op.x) and state.balances[op.x.player] == nil) then
		local b = Balance(state, op.x.player)
		b.dkp = b.dkp + op.x.cost
		b.ls = b.ls + op.x.cost
	end
	state.loot[#state.loot + 1] = Entry(op)
	if op.ok == "DEL_LOOT" and type(op.x.deletes) == "string" then
		state.lootDeletes[#state.lootDeletes + 1] = { target = op.x.deletes, by = state.loot[#state.loot].index,
			L = op.L, a = op.a, s = op.s }
	end
end

-- MinBidReceived semantics for this team's bucket: upsert by item id, keeping fields the sender did not give.
local function FoldMinBids(state, items)
	for _, k in ipairs(SortedKeys(items)) do
		local v = items[k]
		local id = type(v) == "table" and (v.itemID or (type(k) == "string" and k or nil)) or nil
		if id ~= nil then
			id = tostring(id)
			local row = state.minBids[id]
			if type(row) == "table" then
				row.minbid = v.minbid
				if v.link ~= nil then row.link = v.link end
				if v.icon ~= nil then row.icon = v.icon end
			else
				state.minBids[id] = Copy(v)
			end
		end
	end
end

-- MaxbidReceived semantics: array upsert by item.
local function FoldMaxBids(state, items)
	for _, k in ipairs(SortedKeys(items)) do
		local v = items[k]
		if type(v) == "table" and v.item ~= nil then
			local at = state.maxByItem[v.item]
			if at then
				state.maxBids[at].maxbid = v.maxbid
			else
				state.maxBids[#state.maxBids + 1] = Copy(v)
				state.maxByItem[v.item] = #state.maxBids
			end
		end
	end
end

-- AD-76 §2.5: LWW per field. Ops arrive in ascending FoldOrder, so the last one wins.
local function SortSlots(a, b) return a.day < b.day or (a.day == b.day and a.startMin < b.startMin) end

local function CopyInfo(info)                              -- TeamInfo.lua loads before Ops.lua; the guard keeps stripped test worlds working
	if PRM.TeamInfo then return PRM.TeamInfo.CopyInfo(info) end
	return {}
end

local function FoldTeamInfo(state, op)
	local x = op.x
	local info = state.info
	if not info then info = {}; state.info = info end
	if x.motd ~= nil then
		info.motd = { text = x.motd, a = op.a, ts = op.ts, L = op.L, s = op.s }
	end
	if x.sched ~= nil then
		local slots = {}
		for i, sl in ipairs(x.sched) do
			slots[i] = { day = sl.day, startMin = sl.startMin, durMin = sl.durMin, label = sl.label }
		end
		sort(slots, SortSlots)
		info.sched = { slots = slots, note = x.note, a = op.a, ts = op.ts, L = op.L, s = op.s }
	end
end

-- AD-86 §3.1: LWW per member (ascending FoldOrder). A promotion past LC_MAX promoted members (concurrent authors) is
-- ignored, so the compacted base always passes ValidBaseInfo; only "on" records count, so a base replay agrees.
local function FoldLCMember(state, op)
	local info = state.info
	if not info then info = {}; state.info = info end
	local lc = info.lc
	if not lc then lc = {}; info.lc = lc end
	local n, old = op.x.n, lc[op.x.n]
	if op.x.on and not (old and old.on) then
		local count = 0
		for _, rec in pairs(lc) do
			if rec.on then count = count + 1 end
		end
		if PRM.TeamInfo and count >= PRM.TeamInfo.C.LC_MAX then return end
	end
	lc[n] = { on = op.x.on, a = op.a, ts = op.ts, L = op.L, s = op.s }
	if PRM.TeamInfo then PRM.TeamInfo.lcRev = PRM.TeamInfo.lcRev + 1 end
end

local FOLD = {
	AWARD = FoldAward,
	ADJUST = FoldAward,
	DECAY = function(state, op)
		FoldEach(state, op.x, AddPlain)
		state.history[#state.history + 1] = Entry(op)
	end,
	DEL_HIST = function(state, op)
		FoldEach(state, op.x, op.x.dkpL and AddPlain or AddReversal)
		local e = Entry(op)
		state.history[#state.history + 1] = e
		if type(op.x.deletes) == "string" then
			state.histDeletes[#state.histDeletes + 1] = { target = op.x.deletes, by = e.index, L = op.L, a = op.a, s = op.s }
		end
	end,
	LOOT = FoldLoot,
	DEL_LOOT = FoldLoot,
	ROSTER_ADD = function(state, op)
		for _, row in ipairs(op.x.rows) do
			local r = RosterEntry(state, row.player)
			r.active, r.delTs = true, nil
			-- AD-43 §13.1: an existing entry whose src is "addon" or nil (reads as "addon") is never demoted to
			-- "!bid only". Decided before the copy: pairs() may write row.player ahead of src on a new entry.
			local keep = r.row.player ~= nil and r.row.src ~= "bid"
			for k, v in pairs(row) do
				if not (k == "src" and v == "bid" and keep) then r.row[k] = Copy(v) end
			end
		end
	end,
	ROSTER_DEL = function(state, op)
		local gone = {}
		for _, player in ipairs(op.x.pl) do
			local r = RosterEntry(state, player)
			r.active, r.delTs = false, op.ts
			gone[player] = true
		end
		local kept = {}                                   -- DelUsersReceived also takes them off standby
		for _, row in ipairs(state.standby) do
			if not gone[row.player] then kept[#kept + 1] = row end
		end
		state.standby = kept
	end,
	STANDBY = function(state, op)
		if op.x.more ~= true then
			state.standby = Copy(op.x.list)
			return
		end
		local at = {}                                         -- a later slice of a split list (§6.8 R1)
		for i, row in ipairs(state.standby) do
			if row.player ~= nil then at[row.player] = i end
		end
		for _, row in ipairs(op.x.list) do
			local i = row.player ~= nil and at[row.player] or #state.standby + 1
			state.standby[i] = Copy(row)
			if row.player ~= nil then at[row.player] = i end
		end
	end,
	SETTINGS = function(state, op)
		local g, v = op.x.g, op.x.v
		if g == "team" then
			state.allowDkpOthers = v.dkpOthers
			return
		end
		if g == "modes" then
			if type(v[1]) == "table" then state.db.modes = Copy(v[1]) end
			if type(v[2]) == "table" then state.db.DKPBonus = Copy(v[2]) end
			return
		end
		local isMax = g == "maxbid"
		if type(v[1]) == "table" then state.db[isMax and "MaxBidBySlot" or "MinBidBySlot"] = Copy(v[1]) end
		if type(v[2]) ~= "table" then return end
		for _, k in ipairs(SortedKeys(v[2])) do
			local info = v[2][k]
			if type(info) == "table" and tostring(info[1]) == BUCKET and type(info[2]) == "table" then
				if isMax then FoldMaxBids(state, info[2]) else FoldMinBids(state, info[2]) end
			end
		end
	end,
	PRICE = function(state, op)
		local v = op.x.v
		if type(v.link) ~= "string" then return end
		local id = v.link:match("item:(%d+)") or (v.itemID and tostring(v.itemID))
		if id then state.minBids[id] = Copy(v) end
	end,
	TEAMINFO = FoldTeamInfo,
	LCMEMBER = FoldLCMember,
	CHECKPOINT = function() end,                          -- a marker: never changes balances
	COMPACT = function() end,                             -- AD-65: a marker; the cut itself is applied by AdoptBase
}

function Ops:Classify(team, op)
	local trust = PRM.Trust
	if trust and trust.Classify then return trust:Classify(team, op) end
	return "apply"
end

------------------------------------------------
-- AD-65 §3.3: team.base v2 validator. Untrusted: SavedVariables may be damaged and a BASE transfer comes off the wire.
-- Optional fields may be absent (Run reads them with `or {}`) but never mistyped; vv and key are required.
------------------------------------------------
local validBase = setmetatable({}, { __mode = "k" })      -- [base table] = true|false (a base is never edited after adoption)

local function IsKey(k)
	return type(k) == "table" and IsInt(k.L) and k.L >= 0 and type(k.a) == "string" and IsInt(k.s) and k.s >= 0
end

local function IsEntry(e)                                  -- what Merge / NewestFirst / Link read
	return type(e) == "table" and IsFinite(e.date) and IsFinite(e._L) and type(e._a) == "string" and IsFinite(e._s)
		and type(e.index) == "string"
end

local function ValidBase(base, fresh)
	if type(base) ~= "table" then return false, "type" end
	if not fresh and validBase[base] ~= nil then
		if validBase[base] then return true end
		return false, "cached"
	end
	local function Verdict(ok, why)
		validBase[base] = ok
		return ok, why
	end
	if base.v ~= 2 then return Verdict(false, "version") end
	if type(base.vv) ~= "table" or not IsKey(base.key) then return Verdict(false, "base_vv_key") end
	for a, e in pairs(base.vv) do
		if type(a) ~= "string" or type(e) ~= "table" or not IsInt(e.s) or e.s < 0 or not IsHash(e.h) then
			return Verdict(false, "base_vv")
		end
	end
	if base.bal ~= nil then
		if type(base.bal) ~= "table" then return Verdict(false, "bal") end
		for p, b in pairs(base.bal) do
			if type(p) ~= "string" or type(b) ~= "table" or not (IsInt(b.dkp) and IsInt(b.lg) and IsInt(b.ls)) then
				return Verdict(false, "bal")
			end
		end
	end
	for _, field in ipairs({ "hby", "lby" }) do            -- {by, L, a, s} per target: LinkKeyed compares them by FoldOrder
		local m = base[field]
		if m ~= nil then
			if type(m) ~= "table" then return Verdict(false, field) end
			for target, rec in pairs(m) do
				if type(target) ~= "string" or type(rec) ~= "table" or type(rec.by) ~= "string" or not IsInt(rec.L)
					or type(rec.a) ~= "string" or not IsInt(rec.s) then
					return Verdict(false, field)
				end
			end
		end
	end
	for _, field in ipairs({ "hist", "loot" }) do
		local list = base[field]
		if list ~= nil then
			if type(list) ~= "table" then return Verdict(false, field) end
			for _, e in ipairs(list) do
				if not IsEntry(e) then return Verdict(false, field) end
			end
		end
	end
	for _, field in ipairs({ "roster", "sup", "standby", "minBids", "maxBids", "db" }) do
		if base[field] ~= nil and type(base[field]) ~= "table" then return Verdict(false, field) end
	end
	for _, row in pairs(base.roster or {}) do
		if type(row) ~= "table" or type(row.row) ~= "table" then return Verdict(false, "roster") end
	end
	if base.dkpOthers ~= nil and type(base.dkpOthers) ~= "boolean" then return Verdict(false, "dkpOthers") end
	if base.L ~= nil and not IsInt(base.L) then return Verdict(false, "L") end
	if base.info ~= nil and not (PRM.TeamInfo and PRM.TeamInfo.ValidBaseInfo(base.info)) then return Verdict(false, "info") end
	return Verdict(true)
end
Ops.ValidBase = ValidBase

-- AD-65 §5.1: the fold state seeded from a base with copies (never aliased). Shared by Run and BuildBase.
-- Returns state, baseHist, baseLoot, seedHby, seedLby, baseKey (the last four are empty/nil without a valid v2 base).
local function SeedState(base)
	local state = { balances = {}, roster = {}, history = {}, loot = {}, histDeletes = {}, lootDeletes = {},
		standby = {}, archive = {}, minBids = {}, maxBids = {}, maxByItem = {}, db = {}, supplied = {}, info = {} }
	if base and type(base.bal) == "table" then
		for player, b in pairs(base.bal) do state.balances[player] = { dkp = b.dkp, lg = b.lg, ls = b.ls } end
	end
	local baseHist, baseLoot, seedHby, seedLby, baseKey = {}, {}, nil, nil, nil
	if base and base.v == 2 then
		if ValidBase(base) then
			state.roster, state.supplied = Copy(base.roster or {}), Copy(base.sup or {})
			state.standby, state.minBids, state.maxBids = Copy(base.standby or {}), Copy(base.minBids or {}), Copy(base.maxBids or {})
			for i, row in ipairs(state.maxBids) do
				if type(row) == "table" and row.item ~= nil then state.maxByItem[row.item] = i end
			end
			state.db, state.allowDkpOthers = Copy(base.db or {}), base.dkpOthers
			state.info = CopyInfo(base.info)
			for i, e in ipairs(base.hist or {}) do baseHist[i] = Copy(e) end
			for i, e in ipairs(base.loot or {}) do baseLoot[i] = Copy(e) end
			seedHby, seedLby, baseKey = Copy(base.hby or {}), Copy(base.lby or {}), base.key
		else
			PRM:Trace("compact: team.base is not valid, only its balances are used")
		end
	end
	return state, baseHist, baseLoot, seedHby, seedLby, baseKey
end

-- What a walked ROSTER_ADD op supplied (read by Commit to tell supplied values from local ones).
local function NoteSupplied(state, op)
	for _, row in ipairs(op.x.rows) do
		local fields = state.supplied[row.player] or {}
		state.supplied[row.player] = fields
		for k, v in pairs(row) do
			if type(v) ~= "table" then
				fields[k] = fields[k] or {}
				fields[k][v] = true
			end
		end
	end
end

-- AD-65 §5.2: the delete that is last in fold order wins; seed carries the winners already folded into a base.
-- Sets deletedby on the entries and returns the keyed map { [target] = { by, L, a, s } } (mutating and returning seed).
local function LinkKeyed(entries, deletes, seed, tick)
	local by = seed or {}
	for _, d in ipairs(deletes) do
		local cur = by[d.target]
		if not cur or FoldOrder(cur, d) then by[d.target] = { by = d.by, L = d.L, a = d.a, s = d.s } end
		tick()
	end
	for _, e in ipairs(entries) do
		local rec = by[e.index]
		if rec then e.deletedby = rec.by end
		tick()
	end
	return by
end

-- The flat target -> index projection the fold cache (Patch) keeps.
local function Link(entries, deletes, seed, tick)
	local flat = {}
	for target, rec in pairs(LinkKeyed(entries, deletes, seed, tick)) do flat[target] = rec.by end
	return flat
end

local OWNED = { player = true, class = true, dkp = true, lifetime_gained = true, lifetime_spent = true }

local function RowDefaults()
	local L = core.L or {}
	return { previous_dkp = 0, rank = 10, rankName = "None", spec = L["NOSPECREPORTED"], role = L["NOROLEDETECTED"],
		version = "Unknown" }
end

local SettingsToKeep                                   -- defined with the settings comparison below (AD-44 §6.2)

-- Step 5. Runs without yielding: the tables are never visible half rebuilt.
local function Commit(team, state, rows, quarantine, vv, repair, waiting, last, histBy, lootBy)
	local mat = team.mat
	for _, name in ipairs(OUTPUT_TABLES) do
		mat[name] = mat[name] or {}
		mat[name][BUCKET] = mat[name][BUCKET] or {}
	end

	local previous = {}
	for _, row in pairs(mat.DKPTable[BUCKET]) do
		if type(row) == "table" and row.player ~= nil then previous[row.player] = row end
	end
	local defaults = RowDefaults()
	local dkpTable = Wipe(mat.DKPTable[BUCKET])
	local rowOf = {}
	for i, new in ipairs(rows) do
		-- The row object is reused. A field no op owns keeps its local value, unless that value is only a default or
		-- something an op once supplied: those are re-derived, so every delivery order ends in the same row.
		local row = previous[new.player] or {}
		local supplied = state.supplied[new.player] or {}
		for k, v in pairs(row) do
			if not OWNED[k] and supplied[k] and supplied[k][v] and new.fields[k] == nil then row[k] = nil end
		end
		for k, v in pairs(defaults) do
			if row[k] == nil then row[k] = v end
		end
		for k, v in pairs(new.fields) do
			if not OWNED[k] then
				local old = row[k]
				if old == nil or old == defaults[k] or (supplied[k] and supplied[k][old]) then row[k] = Copy(v) end
			end
		end
		row.player, row.class = new.player, new.class
		row.dkp, row.lifetime_gained, row.lifetime_spent = new.dkp, new.lg, new.ls
		dkpTable[i] = row
		rowOf[new.player] = row
	end

	local function Fill(name, source)
		local bucket = Wipe(mat[name][BUCKET])
		for k, v in pairs(source) do bucket[k] = v end
	end
	Fill("DKPHistory", state.history)
	Fill("Loot", state.loot)
	Fill("Standby", state.standby)
	Fill("Archive", state.archive)
	Fill("MinBids", state.minBids)
	Fill("MaxBids", state.maxBids)
	mat.info = state.info                                   -- AD-76 §2.5: the same table the fold cache keeps
	-- AD-64 D-64.4 / I-64.4: every refilled table is touched, so stamp-keyed caches (AD-61/62/63) never go stale.
	if CommDKP.Index_Touch then
		for _, name in ipairs(OUTPUT_TABLES) do CommDKP:Index_Touch(mat[name][BUCKET]) end
	end

	if type(team.db) == "table" then
		-- the zero-sum bank is live state, not part of a modes op (§6.8): a rebuild must not drop or rewind it
		local modes, old = state.db.modes, team.db.modes
		if modes and modes.ZeroSumBank == nil and type(old) == "table" then modes.ZeroSumBank = old.ZeroSumBank end
		local keep, base = SettingsToKeep(team, state.db)
		for key, value in pairs(state.db) do
			if not keep[key] then team.db[key] = value end
		end
		team._settingsBase = base                            -- local only: what the log last produced
		-- always written, so a rejected or withdrawn op falls back to the default (AD-41 §2.3)
		team.db.prm = team.db.prm or {}
		team.db.prm.allowDkpOthers = (state.allowDkpOthers ~= false)
	end
	team.quarantine = Wipe(team.quarantine or {})
	for i, q in ipairs(quarantine) do team.quarantine[i] = q end
	vvCache[team] = vv
	team._pinRepair = repair
	rolesWait[team] = waiting or nil

	-- AD-64 §4.1: fold cache for the incremental patch (64B-2). Scratch is built lazily by Patch.
	local hist, loot = mat.DKPHistory[BUCKET], mat.Loot[BUCKET]
	fold[team] = {
		rv = team.roles and team.roles.rv, pins = team.roles and team.roles.pins, base = team.base,
		last = last or { L = 0, a = "", s = 0 },
		bal = state.balances, rowOf = rowOf, rows = dkpTable, nRows = #dkpTable,
		hist = hist, nHist = #hist, hFirst = hist[1], hLast = hist[#hist],
		loot = loot, nLoot = #loot, lFirst = loot[1], lLast = loot[#loot],
		histBy = histBy, lootBy = lootBy,                   -- histIdx / lootIdx: built lazily by the first DEL_* patch
		standby = state.standby, minBids = state.minBids, maxBids = state.maxBids, maxByItem = state.maxByItem,
		roster = state.roster, db = state.db, supplied = state.supplied, info = state.info,
	}
end

-- Steps 1-5, as the body of a coroutine. tick() yields when the slice budget is spent.
local function Run(teamId, tick)
	if PRM.IsForeign(teamId) then return end                  -- AD-91 §4.2: the only path to Commit, guarded again
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.mat) == "table") or PRM.Store.readOnly then return end

	local base = type(team.base) == "table" and team.base or nil           -- 1. base
	-- AD-65 §5.1: a v2 base also seeds the rest of the state with copies; history/loot stay out and are merged later
	local state, baseHist, baseLoot, seedHby, seedLby, baseKey = SeedState(base)

	-- AD-65 §4.1: pass 1 walks and collects (and indexes checkpoints/cuts), the floor is resolved, pass 2 classifies
	local walked, apply, quarantine, waiting = {}, {}, {}, false
	local index = NewIndex()
	local vv, repair = WalkChains(team, function(op)                        -- 2
		if op.ok == "ROSTER_ADD" then NoteSupplied(state, op) end
		if op.ok == "CHECKPOINT" or op.ok == "COMPACT" then IndexNote(index, team, op) end
		walked[#walked + 1] = op
	end, tick)

	floorOf[team] = false                                                   -- cut validation classifies without a floor
	floorOf[team] = ComputeFloor(team, index)
	floorStale[team] = nil
	for _, op in ipairs(walked) do                                          -- 3
		local verdict = Ops:Classify(team, op)
		if verdict == "apply" then
			apply[#apply + 1] = op
		elseif verdict == "quarantine" then
			quarantine[#quarantine + 1] = { a = op.a, s = op.s, h = op.h, ok = op.ok, ts = op.ts }
		elseif verdict == "wait_roles" then
			waiting = true
		end
		tick()
	end

	apply = SlicedSort(apply, FoldOrder, tick)                              -- 4. fold in (L, a, s) order
	for _, op in ipairs(apply) do
		FOLD[op.ok](state, op)
		tick()
	end

	state.history = Merge(baseHist, SlicedSort(state.history, NewestFirst, tick), NewestFirst, tick)
	state.loot = Merge(baseLoot, SlicedSort(state.loot, NewestFirst, tick), NewestFirst, tick)
	local histBy = Link(state.history, state.histDeletes, seedHby, tick)     -- AD-65 §5.2 (shared with BuildBase)
	local lootBy = Link(state.loot, state.lootDeletes, seedLby, tick)

	local names, listed = {}, {}
	for _, source in ipairs({ state.balances, state.roster }) do
		for player in pairs(source) do
			if not listed[player] then
				listed[player] = true
				names[#names + 1] = player
			end
		end
	end
	sort(names)
	local rows = {}
	for _, player in ipairs(names) do
		local r = state.roster[player]
		local b = state.balances[player] or { dkp = 0, lg = 0, ls = 0 }
		if r and r.active == false then
			state.archive[player] = { dkp = FromHundredths(b.dkp), lifetime_gained = FromHundredths(b.lg),
				lifetime_spent = FromHundredths(b.ls), deleted = true, edited = r.delTs }
		else
			local fields = r and r.row or {}
			rows[#rows + 1] = { player = player, class = fields.class or "NONE", fields = fields,
				dkp = FromHundredths(b.dkp), lg = FromHundredths(b.lg), ls = FromHundredths(b.ls) }
		end
		tick()
	end

	coroutine.yield()                                                       -- the swap gets a frame of its own
	-- AD-38 §15 MF-1: the clock is assigned, not raised, so a bad saved value heals. apply is in ascending L order.
	team.lamport = math.max(apply[#apply] and apply[#apply].L or 0,
		TopL(team, PRM.Store.CanonicalName(CommDKP:GetPlayerName())),
		base and IsInt(base.L) and base.L or 0)
	local lastOp = apply[#apply]
	local lastOpKey = lastOp and { L = lastOp.L, a = lastOp.a, s = lastOp.s } or nil
	if baseKey and (not lastOpKey or FoldOrder(lastOpKey, baseKey)) then   -- AD-65 §5.1: c.last = MaxKey(B.key, last)
		lastOpKey = { L = baseKey.L, a = baseKey.a, s = baseKey.s }
	end
	Probe("fullRun")
	Commit(team, state, rows, quarantine, vv, repair, waiting,              -- 5
		lastOpKey, histBy, lootBy)
	commitGen[team] = (commitGen[team] or 0) + 1                            -- AD-65 R-65G.3
	cpIndex[team] = index                                                   -- AD-65 §6.3: the fresh index replaces the old
	if PRM.Meta and PRM.Meta.HydrateTeam then pcall(PRM.Meta.HydrateTeam, PRM.Meta, team) end   -- AD-53 D-53.5: fill-only, local display data
	if PRM.TeamInfo and PRM.TeamInfo.NoteFolded then pcall(PRM.TeamInfo.NoteFolded, PRM.TeamInfo, teamId) end   -- AD-76 §2.5
	if PRM.RefreshTeamUI then PRM:RefreshTeamUI(team.meta.id) end
end

------------------------------------------------
-- AD-38 §6.6: slicer. One queue, one hidden driver frame whose OnUpdate runs only while jobs exist.
------------------------------------------------
local jobs = {}
local driver
local sliceStart = 0

local function Clock()
	if debugprofilestop then return debugprofilestop() end
	return GetTime() * 1000
end

local function Tick()
	local elapsed = Clock() - sliceStart
	if elapsed > SLICE_MS or elapsed < 0 then coroutine.yield() end
end

local function NewCoroutine(job)
	return coroutine.create(function() job.body(Tick) end)
end

-- Resumes job once. true when it has finished (or failed).
local function Step(job)
	job.co = job.co or NewCoroutine(job)
	local co = job.co
	local ran, err = coroutine.resume(co)
	if not ran then
		PRM:Trace("ops: job failed (%s)", tostring(err))
		if geterrorhandler then geterrorhandler()(err) end
		if job.onError then pcall(job.onError, err) end                  -- AD-65 65D: a failed job still owes its done()
	end
	return job.co == co and coroutine.status(co) == "dead"
end

local function Remove(job)
	for i = 1, #jobs do
		if jobs[i] == job then
			table.remove(jobs, i)
			return
		end
	end
end

local OnUpdate
local function MaterializeJob(teamId)
	return { kind = "materialize", teamId = teamId, body = function(tick) Run(teamId, tick) end }
end

local waiters = {}                                        -- AD-64 §3.2: [teamId] = FIFO of { fn, team, seen }
local MAX_WAITERS = 32
local MAX_SEEN = 2                                       -- D-64.7 starvation bound

local function PendingMaterialize(teamId)
	for _, job in ipairs(jobs) do
		if job.kind == "materialize" and job.teamId == teamId then return job end
	end
	return nil
end

local function PendingSettle(teamId)
	for _, job in ipairs(jobs) do
		if job.kind == "settle" and job.teamId == teamId then return job end
	end
	return nil
end

local function Enqueue(job, front)
	if not driver then
		driver = CreateFrame("Frame")
		driver:SetScript("OnUpdate", OnUpdate)
	end
	if front then table.insert(jobs, 1, job) else jobs[#jobs + 1] = job end
	driver:Show()
end

local function ErrHandler(err)
	if geterrorhandler then return geterrorhandler()(err) end
	return err
end

------------------------------------------------
-- AD-64 §4.2-§4.6: incremental fold. A newly stored in-order op is applied onto the committed tables (P);
-- everything else takes a full rebuild (F).
------------------------------------------------
local FAST = { AWARD = true, ADJUST = true, DECAY = true, DEL_HIST = true, LOOT = true, DEL_LOOT = true,
	STANDBY = true, PRICE = true, CHECKPOINT = true, TEAMINFO = true,
	LCMEMBER = true }
local LOOT_KIND = { LOOT = true, DEL_LOOT = true }
local PLAYERS_KIND = { AWARD = true, ADJUST = true, DECAY = true, DEL_HIST = true }
local DUP = {}                                             -- sentinel: two entries share one index

-- { [index] = entry } for a bucket, or DUP where two entries share an index. Built lazily, kept by IdxAdd.
local function EnsureIdx(c, isLoot)
	local key = isLoot and "lootIdx" or "histIdx"
	local idx = c[key]
	if idx then return idx end
	idx = {}
	for _, e in ipairs(isLoot and c.loot or c.hist) do
		if type(e.index) == "string" then idx[e.index] = idx[e.index] == nil and e or DUP end
	end
	c[key] = idx
	return idx
end

local function IdxAdd(idx, e)
	if not idx or type(e.index) ~= "string" then return end
	idx[e.index] = idx[e.index] == nil and e or DUP
end

-- The players whose balances the op touches (names as the fold keys them).
local function TouchedPlayers(op, bal)
	local x = op.x
	if LOOT_KIND[op.ok] then
		-- AD-84 D-84.7 / AD-86: a zero-cost +1 / LC op for a player with no balance creates no balance / rowOf entry
		if bal and ZeroNonDKP(x) and bal[x.player] == nil then return {} end
		return { x.player }
	end
	if PLAYERS_KIND[op.ok] then return PlayerList(x.players) end
	return {}
end

-- First position at which e sorts before the entry there (list is sorted by less, a strict total order).
local function InsertPos(list, e, less)
	local lo, hi = 1, #list + 1
	while lo < hi do
		local mid = math.floor((lo + hi) / 2)
		if less(list[mid], e) then lo = mid + 1 else hi = mid end
	end
	return lo
end

-- §4.2: pure. true, or false, why. Conditions are checked in the spec's order.
local function CanPatch(team, teamId, op)
	local c = fold[team]
	if not c then return false, "nocache" end                                              -- 1
	if PendingMaterialize(teamId) ~= nil then return false, "pending" end                  -- 2
	if PRM.Store.readOnly then return false, "readonly" end                                -- 3
	local roles = team.roles
	if not (roles and c.rv == roles.rv and c.pins == roles.pins and c.base == team.base) then
		return false, "roles"                                                              -- 4
	end
	if rolesWait[team] or next(team._pinRepair or {}) ~= nil then return false, "waiting" end   -- 5
	if not (FAST[op.ok] and Usable(op)) then return false, "kind" end                      -- 6
	local vv = vvCache[team]
	local v = vv and vv[op.a]
	if op.s ~= (v and v.s or 0) + 1 or op.p ~= (v and v.h or PRM.Hash.ZERO) then return false, "gap" end   -- 7
	local chain = team.log and team.log[op.a]
	if not (chain and chain[op.s] == op and chain[op.s + 1] == nil) then return false, "chain" end          -- 8
	local exp = Ops:Expected(team, op.a, op.s)
	if exp ~= nil and exp ~= op.h then return false, "pinned" end                          -- 9
	if Ops:Classify(team, op) ~= "apply" then return false, "classify" end                 -- 10
	if not FoldOrder(c.last, op) then return false, "order" end                            -- 11
	for _, p in ipairs(TouchedPlayers(op, c.bal)) do                                       -- 12
		if not c.rowOf[p] then return false, "player" end
	end
	local mat = team.mat                                                                   -- 13
	if type(mat) ~= "table" then return false, "sentinel" end
	local rows, hist, loot = mat.DKPTable and mat.DKPTable[BUCKET], mat.DKPHistory and mat.DKPHistory[BUCKET],
		mat.Loot and mat.Loot[BUCKET]
	if rows ~= c.rows or #rows ~= c.nRows then return false, "sentinel" end
	if hist ~= c.hist or #hist ~= c.nHist or hist[1] ~= c.hFirst or hist[#hist] ~= c.hLast then return false, "sentinel" end
	if loot ~= c.loot or #loot ~= c.nLoot or loot[1] ~= c.lFirst or loot[#loot] ~= c.lLast then return false, "sentinel" end
	if not (mat.Standby and mat.Standby[BUCKET] and mat.MinBids and mat.MinBids[BUCKET]) then return false, "sentinel" end
	if mat.info ~= c.info then return false, "sentinel" end                                 -- AD-76 §2.5
	if (op.ok == "DEL_HIST" or op.ok == "DEL_LOOT") and type(op.x.deletes) == "string" then   -- 14
		if EnsureIdx(c, op.ok == "DEL_LOOT")[op.x.deletes] == DUP then return false, "dupdelete" end
	end
	return true
end

local function Refill(bucket, source)
	Wipe(bucket)
	for k, v in pairs(source) do bucket[k] = v end
	if CommDKP.Index_Touch then CommDKP:Index_Touch(bucket) end
end

-- Deletes first, then the new entries (the Link rule), sorted insert, indexes (§4.4 steps 1-2, I-64.4).
local function ApplyEntries(c, s, isLoot)
	local deletes, entries = isLoot and s.lootDeletes or s.histDeletes, isLoot and s.loot or s.history
	local by, list = isLoot and c.lootBy or c.histBy, isLoot and c.loot or c.hist
	local idx = isLoot and c.lootIdx or c.histIdx
	for _, d in ipairs(deletes) do
		by[d.target] = d.by
		local t = idx and idx[d.target]
		if t and t ~= DUP then t.deletedby = d.by end
	end
	for _, e in ipairs(entries) do
		if by[e.index] then e.deletedby = by[e.index] end
		local pos = InsertPos(list, e, NewestFirst)
		table.insert(list, pos, e)
		if CommDKP.Index_NoteInsert then CommDKP:Index_NoteInsert(list, e, pos) end
		IdxAdd(idx, e)
	end
	if isLoot then c.nLoot, c.lFirst, c.lLast = #list, list[1], list[#list]
	else c.nHist, c.hFirst, c.hLast = #list, list[1], list[#list] end
end

local owed = {}                                            -- [teamId] = true: a patch owes a RefreshTeamUI (R-10)

function FlushOwed()
	if next(owed) == nil then return end
	local list = {}
	for teamId in pairs(owed) do list[#list + 1] = teamId end
	for _, teamId in ipairs(list) do
		owed[teamId] = nil
		if PRM.RefreshTeamUI and PRM:ResolveTeam(teamId) then xpcall(function() PRM:RefreshTeamUI(teamId) end, ErrHandler) end
	end
end

local function Patch(team, teamId, op)
	local c = fold[team]
	local s = c.scratch
	if not s then
		s = { balances = c.bal, roster = c.roster, db = c.db, maxBids = c.maxBids, maxByItem = c.maxByItem,
			standby = c.standby, minBids = c.minBids, archive = {}, history = {}, loot = {}, histDeletes = {},
			lootDeletes = {}, supplied = c.supplied or {}, info = c.info }   -- AD-71: the live table, never a copy
		c.scratch = s
	end
	s.balances, s.standby, s.minBids, s.info = c.bal, c.standby, c.minBids, c.info
	FOLD[op.ok](s, op)                                                   -- the SAME fold function F uses
	ApplyEntries(c, s, false)
	ApplyEntries(c, s, true)
	for _, p in ipairs(TouchedPlayers(op, c.bal)) do                     -- balances onto existing rows (Commit assignment)
		local row, b = c.rowOf[p], c.bal[p]
		row.dkp, row.lifetime_gained, row.lifetime_spent = FromHundredths(b.dkp), FromHundredths(b.lg), FromHundredths(b.ls)
	end
	if op.ok == "STANDBY" then
		c.standby = s.standby
		Refill(team.mat.Standby[BUCKET], c.standby)
	elseif op.ok == "PRICE" then
		Refill(team.mat.MinBids[BUCKET], c.minBids)
	elseif op.ok == "TEAMINFO" or op.ok == "LCMEMBER" then
		team.mat.info = c.info                                -- same identity: a guard that keeps the field present
	end
	vvCache[team][op.a] = { s = op.s, h = op.h }
	if op.ok == "CHECKPOINT" and cpIndex[team] then IndexNote(cpIndex[team], team, op) end   -- AD-65 §6.3
	c.last ={ L = op.L, a = op.a, s = op.s }
	Wipe(s.history); Wipe(s.loot); Wipe(s.histDeletes); Wipe(s.lootDeletes)
	Probe("patch")
	if (op.ok == "TEAMINFO" or op.ok == "LCMEMBER") and PRM.TeamInfo and PRM.TeamInfo.NoteFolded then
		pcall(PRM.TeamInfo.NoteFolded, PRM.TeamInfo, teamId)       -- AD-76 §2.5 (non-yielding, defers its work)
	end
	owed[teamId] = true
end

-- §4.4: true when the op was applied in place; false leaves the caller to schedule a full rebuild.
function TryPatch(team, teamId, op)
	local can, why = CanPatch(team, teamId, op)
	if not can then
		Probe("fallback_" .. tostring(why))
		return false
	end
	local ok, err = pcall(Patch, team, teamId, op)
	if not ok then
		fold[team] = nil                                     -- the caller schedules the full rebuild that repairs it
		if geterrorhandler then geterrorhandler()(err) end
		return false
	end
	if batchDepth == 0 then FlushOwed() end
	return true
end

-- AD-64 §3.2 rule 3: resolve the team and its context at run time, never from the active context.
local function RunBound(teamId, team, fn)
	if PRM:ResolveTeam(teamId) ~= team or not PRM:TeamContext(teamId) then return fn("no_team") end
	if PRM.Store.readOnly then return fn("readonly") end
	return PRM:WithContext(PRM:TeamContext(teamId), fn, nil)
end

local function QueueSettle(teamId)
	if PendingSettle(teamId) then return end
	Enqueue({ kind = "settle", teamId = teamId, body = function(tick)
		while true do
			local list = waiters[teamId]
			local w = list and list[1]
			if not w then break end
			if PendingMaterialize(teamId) and w.seen < MAX_SEEN then break end   -- stay queued until the next commit
			table.remove(list, 1)
			local team = w.team
			xpcall(function() return RunBound(teamId, team, w.fn) end, ErrHandler)
			Probe("waitRun")
			tick()
		end
		if waiters[teamId] and not waiters[teamId][1] then waiters[teamId] = nil end
	end }, true)
end

-- AD-64 §3.1/§3.2: a materialize job ended (finished or failed). Owes at most one follow-up, then wakes waiters.
local function NoteCommit(teamId)
	local list = waiters[teamId]
	if not (list and list[1]) then return end
	for _, w in ipairs(list) do w.seen = w.seen + 1 end
	if PendingMaterialize(teamId) == nil or list[1].seen >= MAX_SEEN then QueueSettle(teamId) end
end

local function AfterJob(job)
	if job.kind ~= "materialize" then return end
	if job.again then Enqueue(MaterializeJob(job.teamId)); Probe("followup") end
	NoteCommit(job.teamId)
end

function OnUpdate()
	sliceStart = Clock()
	while jobs[1] do
		local job = jobs[1]
		if not Step(job) then break end                   -- budget spent, or waiting for its swap frame
		Remove(job)
		AfterJob(job)
		if Clock() - sliceStart > SLICE_MS then break end
	end
	-- AD-64 R-10 safety net: an ingest job that errored mid-batch must not strand a refresh or the depth counter.
	local ingesting = false
	for _, job in ipairs(jobs) do
		if job.kind == "ingest" then ingesting = true break end
	end
	if not ingesting then batchDepth = 0; FlushOwed() end
	if not jobs[1] then driver:Hide() end
end

-- AD-64 R-6: a queued rebuild has not read the log yet and absorbs the op; a running one keeps its progress and
-- owes exactly one follow-up. Never discards a coroutine (I-64.9).
function Ops:ScheduleMaterialize(teamId)
	if PRM.IsForeign(teamId) then return end                  -- AD-91 §4.2
	local job = PendingMaterialize(teamId)
	if job then
		if job.co ~= nil then job.again = true; Probe("again") end
		return
	end
	Enqueue(MaterializeJob(teamId))
end

function Ops:IsSettled(teamId) return PendingMaterialize(teamId) == nil end

-- Returns true, fn's results when fn ran now; false, "queued" otherwise (AD-64 R-7).
function Ops:WhenSettled(teamId, fn)
	-- AD-91 §4.2: nothing is ever rebuilt or queued; fn gets a refusal reason, as on "busy", so its caller finishes
	if PRM.IsForeign(teamId) then return true, fn("foreign") end
	local list = waiters[teamId]
	if PendingMaterialize(teamId) == nil and not (list and list[1]) then
		local team = PRM:ResolveTeam(teamId)
		return true, RunBound(teamId, team, fn)
	end
	if not list then list = {}; waiters[teamId] = list end
	if #list >= MAX_WAITERS then
		Probe("waitDropped")
		return true, fn("busy")
	end
	list[#list + 1] = { fn = fn, team = PRM:ResolveTeam(teamId), seen = 0 }
	Probe("waitQueued")
	if PendingMaterialize(teamId) == nil then QueueSettle(teamId) end
	return false, "queued"
end

-- Test helper / ceiling path: drops any pending rebuild and runs a fresh one to completion. Does not run waiters
-- synchronously; unless noNote, it wakes them through the driver like a finished job.
function RebuildNow(teamId, noNote)
	if PRM.IsForeign(teamId) then return end                  -- AD-91 §4.2
	local pending = PendingMaterialize(teamId)
	if pending then Remove(pending) end
	local job = MaterializeJob(teamId)
	repeat
		sliceStart = Clock()
	until Step(job)
	if not noNote then NoteCommit(teamId) end
end

-- AD-64 R-8: kept for the sims; also drains the team's waiters synchronously, FIFO and isolated.
function Ops:MaterializeNow(teamId)
	RebuildNow(teamId, true)
	local list = waiters[teamId]
	while list and list[1] do
		local w = table.remove(list, 1)
		xpcall(function() return RunBound(teamId, w.team, w.fn) end, ErrHandler)
		Probe("waitRun")
		if PendingMaterialize(teamId) then RebuildNow(teamId, true) end   -- the action appended an F op: settle before the next
	end
	waiters[teamId] = nil
end

-- AD-41 §2.3: a copy ordered by (author, seq descending), stable, so a pinned tip is stored before its ancestors and
-- they resolve in one pass. The elements are still unvalidated.
local function TipsFirst(ops)
	local list = {}
	for i = 1, #ops do
		local op = ops[i]
		local a, s = "", 0
		if not IsSecret(op) and type(op) == "table" then
			if not IsSecret(op.a) and type(op.a) == "string" then a = op.a end
			if IsInt(op.s) then s = op.s end
		end
		list[i] = { op = op, a = a, s = s, i = i }
	end
	sort(list, function(p, q)
		if p.a ~= q.a then return p.a < q.a end
		if p.s ~= q.s then return p.s > q.s end
		return p.i < q.i
	end)
	return list
end

-- Verifies and ingests received ops a slice at a time; done(counts) runs after the last one.
function Ops:ScheduleIngest(teamId, ops, via, done)
	if type(ops) ~= "table" then return end
	Enqueue({ kind = "ingest", teamId = teamId, body = function(tick)
		local counts = {}
		batchDepth = batchDepth + 1                        -- AD-64 R-10: one RefreshTeamUI per team per batch
		for _, entry in ipairs(TipsFirst(ops)) do
			local result = self:Ingest(teamId, entry.op, via)
			counts[result] = (counts[result] or 0) + 1
			tick()
		end
		batchDepth = math.max(0, batchDepth - 1)
		FlushOwed()
		if done then done(counts) end
	end })
end

function Ops:IsPending(teamId)
	for _, job in ipairs(jobs) do
		if job.teamId == teamId then return true end
	end
	return false
end

------------------------------------------------
-- AD-65 §6.1: sharded checkpoints. Sizes come from the CanonicalEncode grammar (Hash.lua), so no op is encoded or
-- Deflated to find out whether it fits: a shard whose canonical core stays within RAW_BUDGET takes FitsWire's first branch.
------------------------------------------------
local function PendingKind(teamId, kind)
	for _, job in ipairs(jobs) do
		if job.kind == kind and job.teamId == teamId then return job end
	end
	return nil
end

local function StrBytes(s) return 2 + #tostring(#s) + #s end                       -- "s" .. #s .. ":" .. s
local function IntBytes(n) if n == 0 then return 3 end return 2 + #string.format("%.0f", n) end   -- "i" .. n .. ";"
local K_S, K_H = StrBytes("s"), StrBytes("h")
local K_DKP, K_LG, K_LS = StrBytes("dkp"), StrBytes("lg"), StrBytes("ls")

-- Pure and deterministic: an array of CHECKPOINT v2 payloads covering vv and bal, or nil, why.
function Ops:CheckpointShards(teamId, vv, bal, key)
	if type(vv) ~= "table" or type(bal) ~= "table" or type(key) ~= "table" then return nil, "x" end
	local C = Ops.C
	local team = PRM:ResolveTeam(teamId)
	local me = PRM.Store.CanonicalName(CommDKP:GetPlayerName()) or "Player Name"
	-- one small encode, no Deflate: the fixed part of every shard (the key is counted for all of them, conservatively)
	local overhead = #PRM.Hash.CanonicalEncode({ a = me, s = 999999, p = PRM.Hash.ZERO, L = MAX_INT, ts = GetServerTime(),
		rv = team and team.roles and team.roles.rv or 1, ok = "CHECKPOINT",
		x = { v = 2, i = 999, n = 999, key = { L = key.L, a = key.a, s = key.s }, vv = {}, bal = {} } })

	local units = {}                                          -- vv units by author, then bal units by player
	for _, a in ipairs(SortedKeys(vv)) do
		local e = vv[a]
		if type(a) == "string" and type(e) == "table" then
			units[#units + 1] = { true, a, { s = e.s, h = e.h }, StrBytes(a) + 3 + K_S + IntBytes(e.s) + K_H + StrBytes(e.h) }
		end
	end
	for _, p in ipairs(SortedKeys(bal)) do
		local e = bal[p]
		if type(p) == "string" and type(e) == "table" then
			units[#units + 1] = { false, p, { dkp = e.dkp, lg = e.lg, ls = e.ls },
				StrBytes(p) + 3 + K_DKP + IntBytes(e.dkp) + K_LG + IntBytes(e.lg) + K_LS + IntBytes(e.ls) }
		end
	end

	local shards, cur, size = {}, nil, 0
	local function Open()
		cur = { vv = {}, bal = {} }
		size = overhead + C.SHARD_SLACK
		shards[#shards + 1] = cur
	end
	Open()
	for _, u in ipairs(units) do
		if (next(cur.vv) ~= nil or next(cur.bal) ~= nil) and size + u[4] > C.RAW_BUDGET then Open() end
		size = size + u[4]
		if u[1] then cur.vv[u[2]] = u[3] else cur.bal[u[2]] = u[3] end
	end
	local n = #shards
	if n > C.MAX_SHARDS then return nil, "op_too_large" end
	local out = {}
	for i, sh in ipairs(shards) do
		out[i] = { v = 2, i = i, n = n, key = i == 1 and { L = key.L, a = key.a, s = key.s } or nil, vv = sh.vv, bal = sh.bal }
	end
	return out
end

-- Authors the checkpoint group. One shard: stored now (patchable) and returned. Several: a sliced "author" job builds
-- one shard per tick, then stores all or none; returns nil, "queued". done(headOp) or done(nil, why) always runs.
function Ops:AppendCheckpoint(teamId, vv, bal, key, done)
	local function Fail(why)
		if done then done(nil, why) end
		return nil, why
	end
	local team, whyTeam = WritableTeam(teamId)
	if not team then return Fail(whyTeam) end
	if not PRM.Store:GetMyCharKey() then return Fail("not_ready") end
	local a = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	if not a or not PRM.Store.IsFullName(a) then return Fail("not_ready") end
	local xs, whyShards = self:CheckpointShards(teamId, vv, bal, key)
	if not xs then return Fail(whyShards) end
	if #xs == 1 then
		local op, why = self:Append(teamId, "CHECKPOINT", xs[1])
		if done then done(op, why) end
		return op, why
	end
	if PendingKind(teamId, "author") then return Fail("busy") end

	local finished = false
	local rawDone = done
	done = function(op, why) finished = true if rawDone then rawDone(op, why) end end
	Enqueue({ kind = "author", teamId = teamId, onError = function()
		if not finished then done(nil, "error") end
	end, body = function(tick)
		local chain = team.log[a]
		local bs = BaseSeq(team, a)
		local top = math.max(NewestSeq(chain), bs.s)
		local rv = team.roles.rv
		local prev = (chain and chain[top] and chain[top].h) or (top == bs.s and bs.s > 0 and bs.h) or PRM.Hash.ZERO
		local L0, ts = math.max(team.lamport or 0, TopL(team, a)) + 1, GetServerTime()
		if L0 + #xs > MAX_INT then return Fail("clock") end
		local built = {}
		for i, x in ipairs(xs) do
			local op, why = Build(teamId, a, top + i, prev, L0 + i - 1, ts, rv, "CHECKPOINT", x)
			if not op then return Fail(why) end
			built[i], prev = op, op.h
			tick()
		end
		-- one non-yielding step from here: nothing may have moved while the shards were being built
		local cur, whyCur = WritableTeam(teamId)
		if cur ~= team or legacyAuthoring or not cur.roles or cur.roles.rv ~= rv
			or math.max(NewestSeq(cur.log[a]), BaseSeq(cur, a).s) ~= top then
			PRM:Trace("compact: checkpoint authoring moved (%s)", tostring(whyCur))
			return Fail("moved")
		end
		StoreOps(self, cur, teamId, a, built)
		if done then done(built[1]) end
	end })
	return nil, "queued"
end

------------------------------------------------
-- AD-65 §7.2: BuildBase. A sliced partial fold of everything up to the checkpoint group K (a "compact" job).
-- done(base) or done(nil, why); why is one of no_team, readonly, no_group, busy, bad_base, not_held, pinned,
-- wait_roles, unsettled, classify, mismatch, moved, error.
------------------------------------------------
local function SameVV(a, b)
	for k, e in pairs(a) do
		local o = b[k]
		if type(o) ~= "table" or o.s ~= e.s or o.h ~= e.h then return false end
	end
	for k in pairs(b) do
		if a[k] == nil then return false end
	end
	return true
end

function Ops:BuildBase(teamId, K, cutOp, done)
	local finished = false
	local function Fin(base, why)
		finished = true
		if base then
			Probe("compactBuild")
		else
			Probe("compactAbort_" .. tostring(why))
			PRM:Trace("compact: build aborted (%s)", tostring(why))
		end
		if done then done(base, why) end
		return base
	end
	if PRM.IsForeign(teamId) then Fin(nil, "foreign") return false end   -- AD-91 §4.2
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table" and type(team.roles) == "table") then Fin(nil, "no_team") return false end
	if PRM.Store.readOnly then Fin(nil, "readonly") return false end
	if not (type(K) == "table" and K.complete == true and type(K.vv) == "table" and type(K.bal) == "table"
		and IsKey(K.key) and type(K.head) == "table" and type(K.a) == "string" and IsInt(K.s0) and IsInt(K.n)
		and IsInt(K.head.rv) and type(K.head.h) == "string") then
		Fin(nil, "no_group")
		return false
	end
	if PendingKind(teamId, "compact") then Fin(nil, "busy") return false end

	Enqueue({ kind = "compact", teamId = teamId, onError = function()
		if finished then return end
		Fin(nil, "error")                                -- Fin probes compactAbort_error
	end, body = function(tick)
		local B = team.base
		if B ~= nil and not (type(B) == "table" and B.v == 2 and ValidBase(B)) then return Fin(nil, "bad_base") end
		local state, baseHist, baseLoot, seedHby, seedLby, baseKey = SeedState(B)

		-- 2. walk each author from the base up to K.vv exactly
		local walked, vv, maxL = {}, {}, B and IsInt(B.L) and B.L or 0
		for a, e in pairs(B and B.vv or {}) do vv[a] = { s = e.s, h = e.h } end
		for _, a in ipairs(SortedKeys(K.vv)) do
			local target = K.vv[a]
			if type(a) ~= "string" then return Fin(nil, "mismatch") end
			local bs = BaseSeq(team, a)
			local s, h = bs.s, bs.h
			if target.s < s then return Fin(nil, "mismatch") end
			local chain = team.log[a]
			local expected = ExpectedSlots(team, a, tick)
			while s < target.s do
				local op = chain and chain[s + 1]
				if not op then return Fin(nil, "not_held") end
				local exp = expected and expected[s + 1]
				if exp and op.h ~= exp then return Fin(nil, "pinned") end
				if not (Usable(op) and op.a == a and op.s == s + 1 and op.p == h) then return Fin(nil, "not_held") end
				s, h = op.s, op.h
				walked[#walked + 1] = op
				if op.ok == "ROSTER_ADD" then NoteSupplied(state, op) end
				if op.L > maxL then maxL = op.L end
				tick()
			end
			if h ~= target.h then return Fin(nil, "mismatch") end
			vv[a] = { s = s, h = h }
		end

		-- 3. classify under the cut's own floor, set only around each (non-yielding) call: floorOf is not left changed
		local floorK = { vv = K.vv, key = K.key, source = "cut" }
		local apply = {}
		for _, op in ipairs(walked) do
			-- the floorOf[team] swap below must stay non-yielding and pcall-wrapped
			local saved = floorOf[team]
			floorOf[team] = floorK
			local ran, verdict = pcall(Ops.Classify, Ops, team, op)
			floorOf[team] = saved
			if not ran then return Fin(nil, "classify") end
			if verdict == "apply" then
				apply[#apply + 1] = op
			elseif verdict == "wait_roles" then
				return Fin(nil, "wait_roles")
			elseif verdict == "quarantine" then
				return Fin(nil, "unsettled")                 -- cannot happen under the clamp (defensive)
			end
			tick()
		end

		-- 4. fold in (L, a, s) order, merge entries, link deletes with their keys (the same code Run uses)
		apply = SlicedSort(apply, FoldOrder, tick)
		for _, op in ipairs(apply) do
			FOLD[op.ok](state, op)
			tick()
		end
		state.history = Merge(baseHist, SlicedSort(state.history, NewestFirst, tick), NewestFirst, tick)
		state.loot = Merge(baseLoot, SlicedSort(state.loot, NewestFirst, tick), NewestFirst, tick)
		local hby = LinkKeyed(state.history, state.histDeletes, seedHby, tick)  -- seed is a Copy of B.hby: never the fold cache's flat maps
		local lby = LinkKeyed(state.loot, state.lootDeletes, seedLby, tick)

		-- 5. verify against the checkpoint: cut key, balances, vv
		local key = baseKey and { L = baseKey.L, a = baseKey.a, s = baseKey.s } or { L = 0, a = "", s = 0 }
		local last = apply[#apply]
		if last and FoldOrder(key, last) then key = { L = last.L, a = last.a, s = last.s } end
		if not KeyEq(key, K.key) then return Fin(nil, "mismatch") end
		for p, b in pairs(state.balances) do
			local o = K.bal[p]
			if b.dkp ~= (o and o.dkp or 0) or b.lg ~= (o and o.lg or 0) or b.ls ~= (o and o.ls or 0) then
				return Fin(nil, "mismatch")
			end
			tick()
		end
		for p, o in pairs(K.bal) do
			local b = state.balances[p]
			if not b and (o.dkp ~= 0 or o.lg ~= 0 or o.ls ~= 0) then return Fin(nil, "mismatch") end
			tick()
		end
		if not SameVV(vv, K.vv) then return Fin(nil, "mismatch") end

		-- 6. the base, from fresh tables (never a reference to a group union or a shard op)
		local bal = {}
		for p, b in pairs(state.balances) do bal[p] = { dkp = b.dkp, lg = b.lg, ls = b.ls } end
		local info = CopyInfo(state.info)                       -- AD-76 §2.6 (fresh tables, never aliased)
		if info.lc then                                         -- AD-86 §3.1: the base keeps promoted members only
			for n, rec in pairs(info.lc) do
				if not rec.on then info.lc[n] = nil end
			end
			if next(info.lc) == nil then info.lc = nil end
		end
		local base = {
			v = 2,
			cut = cutOp and { a = cutOp.a, s = cutOp.s, h = cutOp.h } or nil,
			k = { a = K.a, s = K.s0, h = K.head.h, n = K.n },
			key = { L = K.key.L, a = K.key.a, s = K.key.s },
			rv = K.head.rv, L = maxL, vv = vv, bal = bal,
			roster = state.roster, sup = state.supplied, hist = state.history, loot = state.loot,
			hby = hby, lby = lby, standby = state.standby, minBids = state.minBids, maxBids = state.maxBids,
			db = state.db, dkpOthers = state.allowDkpOthers,
			info = info,
		}
		-- one non-yielding check: the team and its base are still the ones this fold started from
		if PRM:ResolveTeam(teamId) ~= team or team.base ~= B then return Fin(nil, "moved") end
		return Fin(base)
	end })
	return true
end

------------------------------------------------
-- AD-65 §7.3: AdoptBase. One frame for the swap, then a sliced prune of everything the base now holds.
------------------------------------------------
-- true, or false, why. team.base is written here and nowhere else (I-65.3).
function Ops:AdoptBase(teamId, base, compactOp)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return false, whyTeam end
	local valid, whyBase = ValidBase(base, true)
	if not valid then
		Probe("compactAbort_bad_base")
		PRM:Trace("compact: base refused (%s)", tostring(whyBase))
		return false, "bad_base"
	end
	if base.v == 2 then                                      -- AD-75 §3.3: move any v1 base aside before the v2 base lands
		local _, moved = PRM.Store:UpgradeTeam(team)
		if moved then self:InvalidateFold(teamId) end
	end
	local cur = type(team.base) == "table" and team.base or nil
	if cur and IsKey(cur.key) and not FoldOrder(cur.key, base.key) then return false, "stale" end
	if compactOp and base.cut == nil then base.cut = { a = compactOp.a, s = compactOp.s, h = compactOp.h } end

	-- 3. checkpoint results of groups the base now covers are no longer needed; the index is rebuilt by the next Run
	local idx = cpIndex[team]
	if idx and type(team.cpOk) == "table" then
		for headH, g in pairs(idx.groups) do
			local e = base.vv[g.a]
			if e and g.s0 <= e.s then team.cpOk[headH] = nil end
		end
	end
	cpIndex[team] = nil
	local f = floorOf[team]
	if not (f and IsKey(f.key) and FoldOrder(base.key, f.key)) then
		floorOf[team] = { vv = base.vv, key = base.key, source = "base" }
	end

	team.base = base                                         -- 1. a new table identity (CanPatch cond. 4 sees it too)
	self:InvalidateFold(teamId)                              -- 2. H-64.1
	Enqueue({ kind = "prune", teamId = teamId, body = function(tick)
		if PRM:ResolveTeam(teamId) ~= team then return end
		for _, a in ipairs(SortedKeys(base.vv)) do
			local chain = team.log[a]
			if chain then
				for s = 1, base.vv[a].s do
					chain[s] = nil                           -- an absent slot is a no-op
					tick()
				end
				if next(chain) == nil then
					team.log[a] = nil
					local t = topSeq[team]
					if t then t[a] = nil end
				end
			end
		end
		Probe("pruned")
		Ops:InvalidateFold(teamId)                           -- H-64.1: the prune edited team.log in place
	end })
	PRM:Trace("compact: base adopted at %s:%s", tostring(base.k and base.k.a), tostring(base.k and base.k.s))
	return true
end

------------------------------------------------
-- Version vector and gap queries
------------------------------------------------
-- { [author] = { s, h } }: the contiguous linked prefix as of the last rebuild. A copy.
-- An author whose chain holds an op the pins refute is reported as holding nothing, so the chain is fetched again.
-- AD-71 D-71.8. true: the value was supplied by a ROSTER_ADD op; false: it was not (a local write, e.g. Meta);
-- nil: no Commit has run this session for this team (the caller defers). Read-only.
function Ops:SuppliedValue(teamId, player, field, value)
	local team = PRM:ResolveTeam(teamId)
	local c = team and fold[team]
	local sup = c and c.supplied
	if not sup then return nil end
	local f = sup[player] and sup[player][field]
	return (f ~= nil and f[value] == true) or false
end

function Ops:GetVV(teamId)
	local team = PRM:ResolveTeam(teamId)
	if not team or PRM.IsForeign(teamId) then return {} end   -- AD-91 §4.2: the walk below writes _pinRepair
	local vv = vvCache[team]
	if not vv then
		local repair
		vv, repair = WalkChains(team)
		vvCache[team] = vv
		team._pinRepair = repair
	end
	local out = Copy(vv)
	for a in pairs(team._pinRepair or {}) do out[a] = { s = 0, h = PRM.Hash.ZERO } end
	return out
end

-- true if the last rebuild held back an op written under a newer roles version than ours.
function Ops:WaitingForRoles(teamId)
	local team = PRM:ResolveTeam(teamId)
	return team ~= nil and rolesWait[team] == true
end

-- Every stored op beyond vv, ordered by (a, s). The records are the stored ones: do not modify them.
-- AD-65 §5.4: slots at or below team.base.vv are never offered (they live in the base); authors only are sorted.
function Ops:Missing(teamId, vv)
	local out = {}
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table") then return out end
	for _, a in ipairs(SortedKeys(team.log)) do
		local have = type(vv) == "table" and type(vv[a]) == "table" and vv[a].s
		if not IsInt(have) then have = 0 end
		local chain, from = team.log[a], math.max(have, BaseSeq(team, a).s) + 1
		for s = from, TopSeq(team, a) do
			local op = chain[s]
			if op then out[#out + 1] = op end
		end
	end
	return out
end

-- AD-65 §5.4: true if vv lacks something only team.base holds.
function Ops:NeedsBase(teamId, vv)
	local team = PRM:ResolveTeam(teamId)
	local bvv = team and type(team.base) == "table" and type(team.base.vv) == "table" and team.base.vv
	if not bvv then return false end
	for a, e in pairs(bvv) do
		local have = type(vv) == "table" and type(vv[a]) == "table" and vv[a].s
		if not IsInt(have) then have = 0 end
		if type(e) == "table" and IsInt(e.s) and e.s > have then return true end
	end
	return false
end

------------------------------------------------
-- AD-38 §7.2: send adapter. What a Player-Ran context would send as Guild Mode traffic becomes ops or live messages.
-- The map keyed by the legacy names lives in comm.lua; only its op kinds and live codes are used here.
------------------------------------------------
local function CanonName(name)
	return PRM.Store.CanonicalName(name) or name
end

-- The list with canonical names, in the form (comma string or array) it came in; and the names as an array.
local function CanonPlayers(players)
	local names = {}
	for i, name in ipairs(PlayerList(players)) do names[i] = CanonName(name) end
	if type(players) ~= "string" then return names, names end
	return #names > 0 and (concat(names, ",") .. ",") or "", names
end

local function Tokens(text)
	local out = {}
	for token in text:gmatch("[^,]+") do out[#out + 1] = token end
	return out
end

-- "-10%", also from the "--10%" a negative decay input produces. nil if token is not a percentage.
local function Percent(token)
	local n = token and tonumber((token:match("^%s*%-*(.-)%%%s*$")))
	if not n then return nil end
	return "-" .. tostring(math.abs(n)) .. "%"
end

local function Hundredths(v)
	return Ops.ToHundredths(tonumber(v))
end

-- The per-player amounts (hundredths, times sign) and percentage of a legacy decay string for count players.
local function DecayAmounts(text, count, sign)
	if type(text) ~= "string" then return nil end
	local tokens = Tokens(text)
	local pct = Percent(tokens[#tokens])
	if not pct or #tokens ~= count + 1 then return nil end
	local amounts = {}
	for i = 1, count do
		local n = Hundredths(tokens[i])
		if not n then return nil end
		amounts[i] = sign * n
	end
	return amounts, pct
end

local function AwardPayload(data)
	local x = Shallow(data)
	x.players = CanonPlayers(data.players)
	x.dkp, x.deletedby = Hundredths(data.dkp), nil
	return x
end

local function LootPayload(data)
	local x = Shallow(data)
	x.player = CanonName(data.player)
	x.cost, x.deletedby = Hundredths(data.cost), nil
	return x
end

-- Bid prices apply to this team's bucket only: its entry is sent as "0" (§6.8 R4).
local function PricesPayload(data, m)
	local items = {}
	if type(data[2]) == "table" then
		for _, info in pairs(data[2]) do
			if type(info) == "table" and tostring(info[1]) == BUCKET and type(info[2]) == "table" then items = info[2] end
		end
	end
	return { g = m.g, v = { type(data[1]) == "table" and data[1] or false, { { BUCKET, items } } } }
end

-- Each returns x; or nil when there is nothing to record; or nil, why when the data cannot be recorded.
local PAYLOAD_FROM = {
	AWARD = AwardPayload,
	DECAY = function(data)
		local players, names = CanonPlayers(data.players)
		if #names == 0 then return nil end
		local amounts, pct = DecayAmounts(data.dkp, #names, 1)
		if not amounts then return nil, "decay_format" end
		local x = Shallow(data)
		x.players, x.dkp, x.dkpL, x.pct, x.deletedby = players, nil, amounts, pct, nil
		return x
	end,
	-- The reversal's own amount string can be misaligned, so the amounts come from the entry being deleted (R2).
	DEL_HIST = function(data, _, team)
		local history = team.mat and team.mat.DKPHistory and team.mat.DKPHistory[BUCKET]
		local target
		for _, e in pairs(history or {}) do
			if type(e) == "table" and data.deletes ~= nil and e.index == data.deletes then
				target = e
				break
			end
		end
		if not target then return nil, "no_target" end
		local players, names = CanonPlayers(target.players)
		local x = { players = players, index = data.index, date = data.date, reason = data.reason, deletes = data.deletes }
		if type(target.dkp) == "string" and target.dkp:find("%", 1, true) then
			x.dkpL, x.pct = DecayAmounts(target.dkp, #names, -1)
			if not x.dkpL then return nil, "decay_format" end
		else
			local n = Hundredths(target.dkp)
			if not n then return nil, "dkp" end
			x.dkp = -n
		end
		return x
	end,
	LOOT = LootPayload,
	DEL_LOOT = LootPayload,
	ROSTER_ADD = function(data)
		local rows = {}
		for i, entity in ipairs(data) do
			local row = Shallow(entity)
			row.player = CanonName(entity.player)
			-- balances come from the ops, never from a roster row
			row.dkp, row.previous_dkp, row.lifetime_gained, row.lifetime_spent = nil, nil, nil, nil
			rows[i] = row
		end
		if #rows == 0 then return nil end
		return { rows = rows }
	end,
	ROSTER_DEL = function(data)
		local names = {}
		for _, entry in ipairs(data) do
			if entry.deleted and entry.deleted ~= "Recovered" then names[#names + 1] = CanonName(entry.player) end
		end
		if #names == 0 then return nil end
		return { pl = names }
	end,
	STANDBY = function(data)
		local list = {}
		for i, entry in ipairs(data) do
			local row = Shallow(entry)
			row.player = CanonName(entry.player)
			list[i] = row
		end
		return { list = list }
	end,
	SETTINGS = function(data, m)
		if m.g ~= "modes" then return PricesPayload(data, m) end
		if type(data[1]) ~= "table" then return nil, "value" end
		local modes = Shallow(data[1])
		modes.ZeroSumBank = nil                              -- live state, sent on its own (§6.8): see Commit
		return { g = m.g, v = { modes, data[2] } }
	end,
	PRICE = function(data)
		if type(data) ~= "table" then return nil, "value" end
		return { v = data }
	end,
}

-- The local change the caller already made is undone by the next rebuild: say so.
local function ReportNotRecorded(op, why)
	PRM:Trace("ops: %s not recorded (%s)", op, tostring(why))
	CommDKP:Print("Player-Ran: this change could not be shared and was not recorded (" .. op .. ": " .. tostring(why) .. ").")
end

local function Record(teamId, m, data)
	Ops:InvalidateFold(teamId)                            -- AD-64 F2 / D-64.8: the legacy caller already wrote team.mat
	local team = PRM:ResolveTeam(teamId)
	local x, why, ops
	if not team then
		why = "no_team"
	elseif type(data) ~= "table" then                     -- every logged kind is sent as a table
		why = "payload"
	else
		local ran, built, whyBuild = pcall(PAYLOAD_FROM[m.op], data, m, team)
		if ran then x, why = built, whyBuild else why = "payload" end
	end
	if x then
		legacyAuthoring = true                            -- R-4: never patch an op the legacy path authored
		local okAppend, _, whyAppend, appended = pcall(Ops.Append, Ops, teamId, m.op, x)
		legacyAuthoring = false
		if not okAppend then error(_, 0) end
		ops, why = appended, whyAppend
	end
	if ops then
		-- no channel (solo) is fine: the op is logged and goes out with a later sync
		for _, op in ipairs(ops) do PRM.Wire:Send(teamId, "OP", op) end
	elseif why and why ~= "op_too_large" then                 -- Append has already reported "op_too_large"
		ReportNotRecorded(m.op, why)
	end
end

-- AD-98 §5.3: bytes a dry run keeps free. The compressed size moves with s, L and the previous hash, which differ for
-- every copy of a batch, so a row that only just fits now could be refused when it is appended.
local DRY_SPARE = 64

-- AD-98 §5.3: read-only. Can the op that Record would author from this row be built? Nothing is stored, sent or
-- printed. Returns true, or false, why ("op_too_large" when only its size refuses it). Kinds that Append may split
-- into several ops are not modelled ("kind").
function Ops:DryRun(teamId, ok, data)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return false, whyTeam end
	if not PRM.Store:GetMyCharKey() then return false, "not_ready" end
	local a = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	if not a or not PRM.Store.IsFullName(a) then return false, "not_ready" end
	local from = not PLANS[ok] and PAYLOAD_FROM[ok]
	if not from then return false, "kind" end
	if type(data) ~= "table" then return false, "payload" end
	local ran, x, why = pcall(from, data, { op = ok }, team)
	if not (ran and x) then return false, ran and why or "payload" end
	local copied, own = pcall(PRM.Wire.StripLocal, x)
	if not copied then return false, "x" end

	local L = math.min(math.max(team.lamport or 0, TopL(team, a)) + 1, MAX_INT)
	local s = math.max(NewestSeq(team.log[a]), BaseSeq(team, a).s) + 1
	local op, whyBuild = Build(teamId, a, s, PRM.Hash.ZERO, L, GetServerTime(), team.roles.rv, ok, own)
	if not op then return false, TooLarge(whyBuild) and "op_too_large" or whyBuild end
	if not FitsWire(op, DRY_SPARE) then return false, "op_too_large" end
	return true
end

------------------------------------------------
-- CDKP-038 D-38.7 (AD-44 §5): team rule edits made in place (DKP Modes, Options) are recorded as SETTINGS ops.
------------------------------------------------
-- { modes, DKPBonus, MinBidBySlot, MaxBidBySlot } as a rebuild would produce them from the log (a table no op ever
-- set is nil). nil for an unknown team. Derived, so it needs no session state.
function Ops:RecordedSettings(teamId)
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table" and type(team.roles) == "table") then return nil end
	local apply = {}
	WalkChains(team, function(op)
		if op.ok == "SETTINGS" and op.x.g ~= "team" and Ops:Classify(team, op) == "apply" then apply[#apply + 1] = op end
	end)
	sort(apply, FoldOrder)
	local state = { db = {} }
	local B = type(team.base) == "table" and team.base.v == 2 and type(team.base.db) == "table" and team.base.db or nil
	if B then                                                -- AD-65 §5.5: the base's folded settings seed the fold
		for _, k in ipairs({ "modes", "DKPBonus", "MinBidBySlot", "MaxBidBySlot" }) do
			if B[k] ~= nil then state.db[k] = Copy(B[k]) end
		end
	end
	for _, op in ipairs(apply) do
		local x = op.x
		if x.g ~= "modes" then x = { g = x.g, v = { x.v[1] } } end    -- slot defaults only: item prices are not compared
		FOLD.SETTINGS(state, { x = x })
	end
	return state.db
end

-- Deep equality; a number and its string form are the same value.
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

-- A settings table as an op would carry it. ZeroSumBank is live state, never part of a modes op (§6.8).
local function Recordable(t, isModes)
	if type(t) ~= "table" then return t end
	local out = PRM.Wire.StripLocal(t)
	if isModes then out.ZeroSumBank = nil end
	return out
end

-- What DKP Modes fills in for a key a new team does not have (AD-44 §6.2): only comparisons see these.
local MODE_DEFAULTS = { CostSelection = "Second Bidder", Inflation = 0, OnlineOnly = false, RollMode = "Default",
	SameZoneOnly = false, AnnounceLoot = false, AnnounceQuality = "EPIC", EnableMsOs = true, Plus1TrackOS = false,
	LCTiebreak = false, LCTiebreakMethod = "auto", MultiTier = "tier", MultiDup = false,
	AllowAllInTies = false }

local function Comparable(t, isModes)
	local out = Recordable(t, isModes)
	if isModes and type(out) == "table" then
		for k, v in pairs(MODE_DEFAULTS) do
			if out[k] == nil then out[k] = v end
		end
		-- AD-98 §4.2: the unset winner price follows CostSelection, so it is filled after the defaults above
		local RR = CommDKP.RollRules
		if out.MultiPrice == nil and RR and RR.MultiPrice then out.MultiPrice = RR.MultiPrice(out) end
	end
	return out
end

local function SameSetting(name, a, b)
	local isModes = name == "modes"
	return SameValue(Comparable(a, isModes), Comparable(b, isModes))
end

local SETTINGS_TABLES = { "modes", "DKPBonus", "MinBidBySlot", "MaxBidBySlot" }

-- Three-way comparison for a rebuild: an unrecorded edit by a settings.edit holder survives unless the log changed that
-- table too. Returns the names to leave alone and the new base (a copy: widgets mutate the tables team.db refers to).
function SettingsToKeep(team, rebuilt)
	local keep, base = {}, {}
	local old = type(team._settingsBase) == "table" and team._settingsBase or {}
	local ctx = team.meta and PRM:TeamContext(team.meta.id)
	local holder = ctx and CommDKP:CanManage("settings.edit", nil, ctx) and true or false
	for _, name in ipairs(SETTINGS_TABLES) do
		local was, mine = old[name], team.db[name]
		if holder and type(was) == "table" and type(mine) == "table"
			and SameSetting(name, rebuilt[name], was) and not SameSetting(name, mine, was) then
			keep[name] = true
		end
		base[name] = Copy(rebuilt[name])
	end
	return keep, base
end

local function SettingsChanges(db, base)
	local modes, bonus = Recordable(db.modes, true), Recordable(db.DKPBonus)
	local changes = {}
	if type(modes) == "table"
		and not (SameSetting("modes", modes, base.modes) and SameSetting("DKPBonus", bonus, base.DKPBonus)) then
		changes[#changes + 1] = { g = "modes", v = { modes, bonus } }
	end
	for _, group in ipairs({ { "minbid", "MinBidBySlot" }, { "maxbid", "MaxBidBySlot" } }) do
		local cur = Recordable(db[group[2]])
		if type(cur) == "table" and not SameValue(cur, base[group[2]]) then
			changes[#changes + 1] = { g = group[1], v = { cur, {} } }     -- {}: no item price is re-sent
		end
	end
	return changes
end

-- Records whatever differs between the team's settings and its log. Returns ok, number of changes recorded, why.
-- Nothing to do (not a team, no right to edit its settings, no change) is ok.
function Ops:RecordSettingsDiff(teamId)
	if PRM.IsForeign(teamId) then return true, 0 end          -- AD-91 §4.2: nothing of a foreign team is recorded
	local ctx = teamId and PRM:TeamContext(teamId)
	local team = ctx and PRM:ResolveTeam(teamId)
	if not (team and type(team.db) == "table" and PRM:IsPRMContext(ctx)
		and CommDKP:CanManage("settings.edit", nil, ctx)) then
		return true, 0
	end
	local base = self:RecordedSettings(teamId)
	if not base then return true, 0 end
	local changes = SettingsChanges(team.db, base)
	if #changes == 0 then return true, 0 end

	local n, failed = 0, nil
	PRM:WithContext(ctx, function()
		for _, x in ipairs(changes) do
			local _, why, ops = self:Append(teamId, "SETTINGS", x)
			if ops then
				n = n + 1
				for _, op in ipairs(ops) do PRM.Wire:Send(teamId, "OP", op) end   -- solo: goes out with a later sync
			elseif not failed or failed == "op_too_large" then
				failed = why or "unknown"
			end
		end
	end)
	if failed then
		if failed ~= "op_too_large" then ReportNotRecorded("SETTINGS", failed) end   -- Append reports that one
		return false, n, failed
	end
	return true, n
end

-- AD-47 §3.9: Teams SETTINGS ops are recorded only from a confirmed Save (SettingsStaging:Commit);
-- there is no close-time or team-leave recording.

-- Runs inside the Player-Ran exec context, from the PRM branch of SendData. Never emits Guild Mode traffic.
-- targetTeam and prio are unused: a context has one team and Wire picks the priority.
function Ops:AdaptSend(prefix, data, target, targetTeam, prio)
	local map = CommDKP.Sync.PRM_SEND_MAP
	local m = map and map[prefix]
	local teamId = PRM:GetExecContext().teamId
	if PRM.IsForeign(teamId) then                             -- AD-91 §4.2: only a bid leaves a foreign context
		if m and m.live == "BID" and PRM.ForeignSend then return PRM.ForeignSend(teamId, prefix, data, target) end
		PRM:Trace("ops: %s is not sent for a foreign team", tostring(prefix))
		return
	end
	if not m then
		PRM:Trace("ops: %s is not sent in Player-Ran Mode", tostring(prefix))
		return
	end
	if m.live == "BID" and core.BidInProgress and core.IsOfficer then     -- we are the auctioneer: our own bid
		CommDKP:BidderLocal(data)
		return
	end
	if m.op then
		Record(teamId, m, data)
		return
	end
	local d = { lk = m.live, x = data }
	if m.live == "MSG" and target ~= nil then
		PRM.Wire:Send(teamId, "LIVE", d, "WHISPER", target)
	else
		PRM.Wire:Send(teamId, "LIVE", d)
	end
end

------------------------------------------------
-- AD-65 §9.1: derived history/loot are not persisted. Logout empties them (O(1) per team); login rebuilds them.
------------------------------------------------
function Ops:StripDerivedForLogout()
	local S = PRM.Store
	if not S or S.readOnly then return end
	for _, id in ipairs(S:ListTeamIds()) do
		if not S.IsReservedKey(id) then
			local team = S:GetTeam(id)
			local mat = type(team) == "table" and rawget(team, "schema") == 2 and rawget(team, "mat")   -- AD-75 BR-71.3: only upgraded teams; raw: never materialize a default table at logout
			if type(mat) == "table" then
				if mat.DKPHistory ~= nil then mat.DKPHistory = { ["0"] = {} } end
				if mat.Loot ~= nil then mat.Loot = { ["0"] = {} } end
			end
		end
	end
end

-- false while MigratePRM has not run yet (it is deferred after ADDON_LOADED): the caller retries.
function Ops:HydrateAll()
	local S = PRM.Store
	if not S then return true end
	if type(CommDKP_DB) ~= "table" or type(rawget(CommDKP_DB, "__prm")) ~= "table" then return false end
	if S.readOnly then return true end
	local CB = PRM.ContextBar                                -- ContextBar loads after Ops: resolved lazily
	local active = CB and CB.DefaultTeam and CB:DefaultTeam()
	if active and not PRM.IsForeign(active) then self:ScheduleMaterialize(active) end
	for _, id in ipairs(S:ListTeamIds()) do
		if id ~= active and not S.IsReservedKey(id) then self:ScheduleMaterialize(id) end
	end
	return true
end

local function HydrateWhenReady(tries)
	if Ops:HydrateAll() == false and tries < 30 and C_Timer and C_Timer.After then
		C_Timer.After(1, function() HydrateWhenReady(tries + 1) end)
	end
end

if CreateFrame then
	local lifeFrame = CreateFrame("Frame")
	lifeFrame:RegisterEvent("PLAYER_LOGIN")
	lifeFrame:RegisterEvent("PLAYER_LOGOUT")
	lifeFrame:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGOUT" then
			Ops:StripDerivedForLogout()
		elseif C_Timer and C_Timer.After then
			C_Timer.After(0, function() HydrateWhenReady(0) end)   -- MigratePRM may still be pending: retry until __prm exists
		else
			HydrateWhenReady(0)
		end
	end)
end
