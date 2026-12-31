-- RollRules.lua: shared roll-mode helper (AD-45 §5). Pure Lua 5.1: no frames, no core.DB reads, no globals.
-- Callers pass `modes` / `rolls` tables. Load order: immediately before Modules/Bidding.lua.
local _, core = ...
local CommDKP = core.CommDKP
local R = {}
CommDKP.RollRules = R
local floor = math.floor

-- Mode predicates. m = a modes table (core.DB.modes or a received copy); nil-safe.
function R.IsZeroSumRoll(m)
	return type(m) == "table" and m.mode == "Zero Sum"
		and m.ZeroSumBidType == "Static" and m.ZeroSumRoll == true
end

function R.IsRollCapture(m)
	return type(m) == "table" and (m.mode == "Roll Based Bidding" or R.IsZeroSumRoll(m))
end

-- AD-84: "MS > OS +1" (roll auction; IsRollCapture stays false: it means a DKP-derived roll range).
function R.IsPlusOne(m)
	return type(m) == "table" and m.mode == "MS > OS +1"
end

-- AD-86: "Loot Council" (no DKP, no roll capture by the auction engine).
function R.IsLootCouncil(m)
	return type(m) == "table" and m.mode == "Loot Council"
end

-- Modes that never spend or award DKP.
function R.IsNonDKP(m)
	return R.IsPlusOne(m) or R.IsLootCouncil(m)
end

function R.NonDKPKind(m) -- "p1" | "lc" | nil
	return (R.IsPlusOne(m) and "p1") or (R.IsLootCouncil(m) and "lc") or nil
end

-- Read-time default false; never written on read.
function R.LCTiebreak(m)
	return type(m) == "table" and m.LCTiebreak == true
end

-- Anything but "player" (nil, unknown) reads "auto"; never written on read.
function R.LCTiebreakMethod(m)
	return (type(m) == "table" and m.LCTiebreakMethod == "player") and "player" or "auto"
end

-- Read-time default false; never written on read.
function R.TrackOS(m)
	return type(m) == "table" and m.Plus1TrackOS == true
end

-- AD-98 §4.1: multi-copy (xN) options. Read-time defaults; never written on read.
local MULTI_PRICE = { lowest = true, losing = true, next = true, own = true }

-- Winner price. Unset or unknown follows Cost Auto Update: "First Bidder" reads "own", else "lowest".
function R.MultiPrice(m)
	if type(m) ~= "table" then return "lowest" end
	if MULTI_PRICE[m.MultiPrice] then return m.MultiPrice end
	return m.CostSelection == "First Bidder" and "own" or "lowest"
end

function R.MultiTier(m) -- "tier" | "shared"
	return (type(m) == "table" and m.MultiTier == "shared") and "shared" or "tier"
end

-- May one player win more than one copy. Default false.
function R.MultiDup(m)
	return type(m) == "table" and m.MultiDup == true
end

-- Drives the auction engine's roll capture.
function R.CapturesRolls(m)
	return R.IsRollCapture(m) or R.IsPlusOne(m)
end

function R.BidStyle(m) -- "roll" | "min" | "static"
	if R.IsRollCapture(m) or R.IsPlusOne(m) then return "roll" end
	if type(m) == "table" and (m.mode == "Minimum Bid Values"
		or (m.mode == "Zero Sum" and m.ZeroSumBidType == "Minimum Bid")) then
		return "min"
	end
	return "static"
end

-- Balance-based: the maximum depends on the balance.
function R.IsBalanceBased(rolls)
	return type(rolls) == "table" and (rolls.UsePerc == true or tonumber(rolls.max) == 0)
end

-- The one roll range. Integers, 1 <= lo <= hi.
function R.Range(rolls, dkp)
	rolls = type(rolls) == "table" and rolls or {}
	local d   = tonumber(dkp) or 0
	local mn  = tonumber(rolls.min) or 1
	local mx  = tonumber(rolls.max) or 100
	local add = tonumber(rolls.AddToMax) or 0
	local lo, hi
	if rolls.UsePerc then
		lo = (mn == 0 or mn == 1) and 1 or d * (mn / 100)
		hi = d * (mx / 100) + add
	else
		lo = mn
		hi = (mx == 0) and (d + add) or (mx + add)
	end
	lo, hi = floor(lo), floor(hi)
	if hi < 1 then hi = 1 end
	if lo < 1 then lo = 1 end
	if lo > hi then lo = hi end
	return lo, hi
end

-- A roll value as a number: 45, "45", "45 (1-100)" (Loot History) -> 45; else 0.
function R.RollValue(v)
	if type(v) == "number" then return v end
	return tonumber(v) or tonumber(tostring(v or ""):match("^%s*(%d+)")) or 0
end

-- Field-driven comparator for bid-list entries (independent of the local mode).
local function innerCompare(a, b)
	if a.roll ~= nil and b.roll ~= nil then return R.RollValue(a.roll) > R.RollValue(b.roll) end
	if a.bid ~= nil and b.bid ~= nil then return (tonumber(a.bid) or 0) > (tonumber(b.bid) or 0) end
	return (tonumber(a.dkp) or 0) > (tonumber(b.dkp) or 0)
end

-- Tier first (AD-73 §8.1: MS before OS), then the field-driven mode comparator.
function R.CompareEntries(a, b)
	return CommDKP.SpecTier.Compare(a, b, function(x, y)
		local px, py = tonumber(x.p1), tonumber(y.p1)
		if px and py and px ~= py then return px < py end -- AD-84: lowest +1 first (only #P auctions carry p1)
		return innerCompare(x, y)
	end)
end

-- Highest roll and how many entries share it (n >= 2 means a tie), within the best tier present
-- that has a roll (AD-73 §6.5, §8.2). AD-84 §8.2: inside that tier, only the lowest-p1 bracket counts.
function R.TopTie(list)
	local T = CommDKP.SpecTier
	local bestRank
	for _, e in ipairs(list or {}) do
		if e.roll ~= nil then
			local r = T.Rank(e)
			if bestRank == nil or r < bestRank then bestRank = r end
		end
	end
	local bestP1
	for _, e in ipairs(list or {}) do
		if e.roll ~= nil and T.Rank(e) == bestRank then
			local p = tonumber(e.p1)
			if p and (bestP1 == nil or p < bestP1) then bestP1 = p end
		end
	end
	local top, n = nil, 0
	for _, e in ipairs(list or {}) do
		local v = e.roll ~= nil and T.Rank(e) == bestRank
			and (bestP1 == nil or tonumber(e.p1) == bestP1) and R.RollValue(e.roll) or nil
		if v then
			if top == nil or v > top then top, n = v, 1 elseif v == top then n = n + 1 end
		end
	end
	return top, n
end
