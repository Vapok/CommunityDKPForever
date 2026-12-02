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
		groups = { modes = "settings.edit", minbid = "price.edit", maxbid = "price.edit" } },
	PRICE      = { class = "state", action = "price.edit" },
	CHECKPOINT = { class = "marker", action = "any.officer" },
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

function Ops:HashOp(teamId, op)
	local H = PRM.Hash
	return H.H64(teamId .. "|" .. H.CanonicalEncode(Ops.CoreOf(op)))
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
		return nil
	end,
	PRICE = function(x)
		if type(x.v) ~= "table" then return "value" end
		return nil
	end,
	CHECKPOINT = function(x)
		if type(x.vv) ~= "table" or type(x.bal) ~= "table" or not IsHash(x.sh) then return "checkpoint" end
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
local function FitsWire(op)
	local max = PRM.Wire.MAX_OP
	local raw = PRM.Hash.CanonicalEncode(Ops.CoreOf(op))
	if ceil(#raw * 4 / 3) + 16 <= max then return true end
	return #LibDeflate:EncodeForPrint(LibDeflate:CompressDeflate(raw, { level = 9 })) <= max
end

local function Shape(op)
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
	if not FitsWire(op) then return "size" end
	return nil
end

-- ok, why. Shape, types and limits only; the hash needs the team id and is checked by Ingest.
function Ops:ValidateShape(op)
	local ran, why = pcall(Shape, op)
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

-- AD-38 §6.7: consecutive slices of at most 80 players (fewer if a slice still does not fit), one op each.
local function BuildDecaySlices(teamId, a, s, p, L, ts, rv, x)
	local names = PlayerList(x.players)
	if type(x.dkpL) ~= "table" or #x.dkpL ~= #names then return nil, "dkp_align" end
	local asString = type(x.players) == "string"
	local index = x.index or (a .. "-" .. ts)
	local built, first, size = {}, 1, MAX_PLAYERS
	while first <= #names do
		local count = math.min(size, #names - first + 1)
		local slicePlayers, sliceDkp = {}, {}
		for i = 1, count do
			slicePlayers[i] = names[first + i - 1]
			sliceDkp[i] = x.dkpL[first + i - 1]
		end
		local part = {}
		for k, v in pairs(x) do part[k] = v end
		part.players = asString and (concat(slicePlayers, ",") .. ",") or slicePlayers
		part.dkpL = sliceDkp
		part.index = index .. "#" .. (#built + 1)
		local n = #built
		local op, why = Build(teamId, a, s + n, n > 0 and built[n].h or p, L + n, ts, rv, "DECAY", part)
		if op then
			built[n + 1] = op
			first = first + count
		elseif why == "size" and count > 1 then
			size = floor(count / 2)
		else
			return nil, why
		end
	end
	return built
end

-- Appends a local op. Returns op, nil, ops (ops holds more than one only for a split DECAY) or nil, why.
function Ops:Append(teamId, ok, x)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return nil, whyTeam end
	if not PRM.Store:GetMyCharKey() then return nil, "not_ready" end
	local a = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	if not a or not PRM.Store.IsFullName(a) then return nil, "not_ready" end
	if type(x) ~= "table" or not rawget(KINDS, ok or "") then return nil, "kind" end
	local copied, own = pcall(PRM.Wire.StripLocal, x)       -- a private copy: the caller keeps mutating its table
	if not copied then return nil, "x" end

	local chain = team.log[a]
	local top = NewestSeq(chain)
	local s, p = top + 1, top > 0 and chain[top].h or PRM.Hash.ZERO
	local L = (team.lamport or 0) + 1
	local ts, rv = GetServerTime(), team.roles.rv

	local built, why
	if ok == "DECAY" and own.players ~= nil and #PlayerList(own.players) > MAX_PLAYERS then
		built, why = BuildDecaySlices(teamId, a, s, p, L, ts, rv, own)
	else
		local op
		op, why = Build(teamId, a, s, p, L, ts, rv, ok, own)
		if op then
			built = { op }
		elseif why == "size" and ok == "DECAY" then
			built, why = BuildDecaySlices(teamId, a, s, p, L, ts, rv, own)
		end
	end
	if not built then
		if why == "size" then
			CommDKP:Print("Player-Ran: this change is too large to share and was not recorded (" .. ok .. ").")
			return nil, "op_too_large"
		end
		PRM:Trace("ops: append %s refused (%s)", tostring(ok), tostring(why))
		return nil, why
	end

	if not chain then
		chain = {}
		team.log[a] = chain
	end
	for _, op in ipairs(built) do
		chain[op.s] = op
		team.lamport = op.L
	end
	self:ScheduleMaterialize(teamId)
	return built[1], nil, built
end

-- "new"|"dup"|"equiv_kept"|"equiv_replaced"|"invalid", why. via = relaying officer, nil when direct from the author.
function Ops:Ingest(teamId, op, via)
	local team, whyTeam = WritableTeam(teamId)
	if not team then return "invalid", whyTeam end
	local valid, why = self:ValidateShape(op)
	if not valid then return "invalid", why end
	local hashed, h = pcall(self.HashOp, self, teamId, op)
	if not hashed or h ~= op.h then return "invalid", "hash" end

	team.lamport = math.max(team.lamport or 0, op.L)

	-- only the hashed fields are taken: any local bookkeeping a sender attached is ignored
	local record = Copy(Ops.CoreOf(op))
	record.h = op.h
	record._d = via == nil
	record._via = via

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
		PRM:Trace("ops: two different ops %s:%d, keeping the smaller hash", op.a, op.s)
		if not (op.h < have.h) then return "equiv_kept" end
		result = "equiv_replaced"
	end
	chain[op.s] = record
	self:ScheduleMaterialize(teamId)
	return result
end

------------------------------------------------
-- AD-38 §6.6: Materialize
------------------------------------------------
local vvCache = setmetatable({}, { __mode = "k" })        -- [team] = vv (session only)
local rolesWait = setmetatable({}, { __mode = "k" })      -- [team] = true while an op is ahead of our roles

-- Enough shape to fold safely; SavedVariables may have been edited or damaged.
local function Usable(op)
	return type(op) == "table" and type(op.h) == "string" and type(op.p) == "string" and type(op.x) == "table"
		and type(op.L) == "number" and type(op.ts) == "number" and rawget(KINDS, op.ok or "") ~= nil
		and PAYLOAD[op.ok](op.x) == nil
end

-- Contiguous, correctly linked prefix per author, authors in byte order. visit(op) is called for each.
local function WalkChains(team, visit, tick)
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
	local vv = {}
	for _, a in ipairs(authors) do
		local s, h = 0, PRM.Hash.ZERO
		if baseVV[a] then
			s, h = baseVV[a].s, baseVV[a].h
			vv[a] = { s = s, h = h }
		end
		local chain = team.log and team.log[a]
		local op = chain and chain[s + 1]
		while op and Usable(op) and op.a == a and op.s == s + 1 and op.p == h do
			s, h = op.s, op.h
			vv[a] = { s = s, h = h }
			if visit then visit(op) end
			if tick then tick() end
			op = chain[s + 1]
		end
	end
	return vv
end

-- Bottom-up merge sort that can yield between elements (table.sort cannot). less must be a strict total order.
local function SlicedSort(list, less, tick)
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

local function NewestFirst(p, q)
	if p.date ~= q.date then return p.date > q.date end
	if p._L ~= q._L then return p._L > q._L end
	if p._a ~= q._a then return p._a < q._a end
	return p._s < q._s
end

-- Materialized view of a history or loot op: the legacy entry in display units plus the op fields.
local function Entry(op)
	local x = op.x
	local e = Copy(x)
	if x.players ~= nil then
		local names = PlayerList(x.players)
		e.players = type(x.players) == "string" and x.players or (concat(names, ",") .. ",")
	end
	if x.dkpL ~= nil then
		local parts = {}
		for i = 1, #x.dkpL do parts[i] = tostring(FromHundredths(x.dkpL[i])) end
		-- the legacy decay format: one amount per player, then the percentage that marks it as a decay
		parts[#parts + 1] = x.pct or "-0%"
		e.dkp = concat(parts, ",")
		e.dkpL, e.pct = nil, nil
	elseif x.dkp ~= nil then
		e.dkp = FromHundredths(x.dkp)
	end
	if x.cost ~= nil then e.cost = FromHundredths(x.cost) end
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

local function FoldLoot(state, op)
	local b = Balance(state, op.x.player)
	b.dkp = b.dkp + op.x.cost
	b.ls = b.ls + op.x.cost
	state.loot[#state.loot + 1] = Entry(op)
	if op.ok == "DEL_LOOT" and type(op.x.deletes) == "string" then
		state.lootDeletes[#state.lootDeletes + 1] = { target = op.x.deletes, by = state.loot[#state.loot].index }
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
			state.histDeletes[#state.histDeletes + 1] = { target = op.x.deletes, by = e.index }
		end
	end,
	LOOT = FoldLoot,
	DEL_LOOT = FoldLoot,
	ROSTER_ADD = function(state, op)
		for _, row in ipairs(op.x.rows) do
			local r = RosterEntry(state, row.player)
			r.active, r.delTs = true, nil
			for k, v in pairs(row) do r.row[k] = Copy(v) end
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
		state.standby = Copy(op.x.list)
	end,
	SETTINGS = function(state, op)
		local g, v = op.x.g, op.x.v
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
	CHECKPOINT = function() end,                          -- a marker: never changes balances
}

function Ops:Classify(team, op)
	local trust = PRM.Trust
	if trust and trust.Classify then return trust:Classify(team, op) end
	return "apply"
end

local OWNED = { player = true, class = true, dkp = true, lifetime_gained = true, lifetime_spent = true }

local function RowDefaults()
	local L = core.L or {}
	return { previous_dkp = 0, rank = 10, rankName = "None", spec = L["NOSPECREPORTED"], role = L["NOROLEDETECTED"],
		version = "Unknown" }
end

-- Step 5. Runs without yielding: the tables are never visible half rebuilt.
local function Commit(team, state, rows, quarantine, vv, waiting)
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

	if type(team.db) == "table" then
		for key, value in pairs(state.db) do team.db[key] = value end
	end
	team.quarantine = Wipe(team.quarantine or {})
	for i, q in ipairs(quarantine) do team.quarantine[i] = q end
	vvCache[team] = vv
	rolesWait[team] = waiting or nil
end

-- Steps 1-5, as the body of a coroutine. tick() yields when the slice budget is spent.
local function Run(teamId, tick)
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.mat) == "table") or PRM.Store.readOnly then return end

	local state = { balances = {}, roster = {}, history = {}, loot = {}, histDeletes = {}, lootDeletes = {},
		standby = {}, archive = {}, minBids = {}, maxBids = {}, maxByItem = {}, db = {}, supplied = {} }

	local base = type(team.base) == "table" and team.base or nil           -- 1. base
	if base and type(base.bal) == "table" then
		for player, b in pairs(base.bal) do state.balances[player] = { dkp = b.dkp, lg = b.lg, ls = b.ls } end
	end

	local apply, quarantine, waiting = {}, {}, false
	local vv = WalkChains(team, function(op)                                -- 2 and 3
		if op.ok == "ROSTER_ADD" then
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
		local verdict = Ops:Classify(team, op)
		if verdict == "apply" then
			apply[#apply + 1] = op
		elseif verdict == "quarantine" then
			quarantine[#quarantine + 1] = { a = op.a, s = op.s, h = op.h, ok = op.ok, ts = op.ts }
		elseif verdict == "wait_roles" then
			waiting = true
		end
	end, tick)

	apply = SlicedSort(apply, FoldOrder, tick)                              -- 4. fold in (L, a, s) order
	for _, op in ipairs(apply) do
		FOLD[op.ok](state, op)
		tick()
	end

	state.history = SlicedSort(state.history, NewestFirst, tick)
	state.loot = SlicedSort(state.loot, NewestFirst, tick)
	local function Link(entries, deletes)
		local by = {}
		for _, d in ipairs(deletes) do
			by[d.target] = d.by
			tick()
		end
		for _, e in ipairs(entries) do
			if by[e.index] then e.deletedby = by[e.index] end
			tick()
		end
	end
	Link(state.history, state.histDeletes)
	Link(state.loot, state.lootDeletes)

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
	Commit(team, state, rows, quarantine, vv, waiting)                      -- 5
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

local function OnUpdate()
	sliceStart = Clock()
	while jobs[1] do
		local job = jobs[1]
		if not Step(job) then break end                   -- budget spent, or waiting for its swap frame
		Remove(job)
		if Clock() - sliceStart > SLICE_MS then break end
	end
	if not jobs[1] then driver:Hide() end
end

local function Enqueue(job)
	if not driver then
		driver = CreateFrame("Frame")
		driver:SetScript("OnUpdate", OnUpdate)
	end
	jobs[#jobs + 1] = job
	driver:Show()
end

local function PendingMaterialize(teamId)
	for _, job in ipairs(jobs) do
		if job.kind == "materialize" and job.teamId == teamId then return job end
	end
	return nil
end

local function MaterializeJob(teamId)
	return { kind = "materialize", teamId = teamId, body = function(tick) Run(teamId, tick) end }
end

-- Coalesced: a pending rebuild of the same team starts over instead of being queued twice.
function Ops:ScheduleMaterialize(teamId)
	local job = PendingMaterialize(teamId)
	if job then
		job.co = nil
		return
	end
	Enqueue(MaterializeJob(teamId))
end

function Ops:MaterializeNow(teamId)
	local pending = PendingMaterialize(teamId)
	if pending then Remove(pending) end
	local job = MaterializeJob(teamId)
	repeat
		sliceStart = Clock()
	until Step(job)
end

-- Verifies and ingests received ops a slice at a time; done(counts) runs after the last one.
function Ops:ScheduleIngest(teamId, ops, via, done)
	if type(ops) ~= "table" then return end
	Enqueue({ kind = "ingest", teamId = teamId, body = function(tick)
		local counts = {}
		for i = 1, #ops do
			local result = self:Ingest(teamId, ops[i], via)
			counts[result] = (counts[result] or 0) + 1
			tick()
		end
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
-- Version vector and gap queries
------------------------------------------------
-- { [author] = { s, h } }: the contiguous linked prefix as of the last rebuild. A copy.
function Ops:GetVV(teamId)
	local team = PRM:ResolveTeam(teamId)
	if not team then return {} end
	local vv = vvCache[team]
	if not vv then
		vv = WalkChains(team)
		vvCache[team] = vv
	end
	return Copy(vv)
end

-- true if the last rebuild held back an op written under a newer roles version than ours.
function Ops:WaitingForRoles(teamId)
	local team = PRM:ResolveTeam(teamId)
	return team ~= nil and rolesWait[team] == true
end

-- Every stored op beyond vv, ordered by (a, s). The records are the stored ones: do not modify them.
function Ops:Missing(teamId, vv)
	local out = {}
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.log) == "table") then return out end
	for _, a in ipairs(SortedKeys(team.log)) do
		local have = type(vv) == "table" and type(vv[a]) == "table" and vv[a].s
		if not IsInt(have) then have = 0 end
		for _, s in ipairs(SortedKeys(team.log[a])) do
			if type(s) == "number" and s > have then out[#out + 1] = team.log[a][s] end
		end
	end
	return out
end
