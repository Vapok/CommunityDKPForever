-- MultiDrop.lua: quantity-aware "xN" multi-drop auctions (CDKP-098, AD-98 §2, §6, §9).
-- Grouping key, detection, ranking, proposal, prices, warnings, chat lines and the Loot Master's session state.
-- Pure Lua 5.1: no frames, no sends, no SavedVariables, no globals, no player-facing text. Callers pass modes and
-- bid entries; other modules are looked up at call time. Load order: before Modules/Bidding.lua. It sits above
-- BidSlots / SpecTier / RollRules because nothing but LootSource may separate RollRules from Bidding (AD-51).
local _, core = ...
local CommDKP = core.CommDKP
local MD = {}
CommDKP.MultiDrop = MD

local type, tonumber, ipairs, pairs = type, tonumber, ipairs, pairs
local floor, min = math.floor, math.min
local sort, concat = table.sort, table.concat

MD.LIMIT = 10
MD.LINE_MAX = 255
-- LM only, session only; nil when no item is in the Bidding window.
-- { gen, n, found, started, ctx, slots = { [k] = { player, spec, price, counted } | false }, tie, edited, stale,
--   anyway, ranked, opts, sig, held, seen, changed }
MD.state = nil
local gen = 0

local function secret(v)
	return issecretvalue ~= nil and v ~= nil and issecretvalue(v) and true or false
end

local function text(v)
	if secret(v) or type(v) ~= "string" or v == "" then return nil end
	return v
end

local function num(v)
	if secret(v) then return 0 end
	return tonumber(v) or 0
end

local function tierOf(e) return CommDKP.SpecTier.Rank(e) end

local function samePlayer(a, b)
	if not text(a) or not text(b) then return false end
	if CommDKP.SamePlayer then return CommDKP:SamePlayer(a, b) and true or false end
	return a == b
end

local function clampN(n)
	n = floor(num(n))
	if n < 1 then return 1 end
	if n > MD.LIMIT then return MD.LIMIT end
	return n
end

function MD:N()
	local s = MD.state
	return s and s.n or 1
end

------------------------------------------------
-- 2.1 Grouping key and detection
------------------------------------------------
-- The item string with fields 8 (unique ID), 9 (player level) and 10 (specialization) blanked, so only real
-- differences (random suffix, enchant, bonus ids) separate two drops. nil for Secret or non-item input.
function MD.GroupKey(link)
	link = text(link)
	if not link then return nil end
	local body = link:match("|Hitem:([^|]*)") or link:match("^item:([^|]*)$")
	if not body then return nil end
	local fields = {}
	for f in (body .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = f end
	if not tonumber(fields[1]) then return nil end
	for i = 8, 10 do
		if fields[i] then fields[i] = "" end
	end
	while fields[#fields] == "" do fields[#fields] = nil end
	return "item:" .. concat(fields, ":")
end

local function countKey(sec, key, resolved)
	local n, opened = 0, false
	for _, row in ipairs(sec.rows or {}) do
		if MD.GroupKey(row.link) == key and not (resolved and resolved[row.state]) then
			n = n + 1
			if row.opened then opened = true end
		end
	end
	return n, opened
end

-- Copies of `link` found: the unresolved ones in the Loot Drops section that was opened (the row last opened with
-- Open Bidding first), else the count in the last announced loot list, else 1. Clamped to 1..MD.LIMIT.
function MD.Detect(link)
	local key = MD.GroupKey(link)
	local LD = CommDKP.LootDrop
	local sections = LD and LD.session and LD.session.sections
	if not key or not sections then return 1 end
	local resolved = LD.RESOLVED or {}
	local last = LD.session.lastOpened
	local lastSec = last and LD.Model.Locate(LD.session, last)
	if lastSec and not lastSec.retired and MD.GroupKey(last.link) == key then
		local n = countKey(lastSec, key, resolved)
		if n > 0 then return clampN(n) end
	end
	for i = #sections, 1, -1 do
		local sec = sections[i]
		if not sec.retired then
			local n, opened = countKey(sec, key, resolved)
			if opened then return clampN(n) end
		end
	end
	for i = #sections, 1, -1 do
		local sec = sections[i]
		if not sec.retired and not sec.localTest then return clampN((countKey(sec, key))) end
	end
	return 1
end

------------------------------------------------
-- 6.1 Ranking and proposal
------------------------------------------------
local function equal(a, b)
	local cmp = CommDKP.RollRules.CompareEntries
	return not cmp(a, b) and not cmp(b, a)
end

-- A new list in award order: RollRules.CompareEntries (tier, +1, then roll / bid / balance), name as the last key.
-- One entry per player (the best one); Secret or nameless entries are left out. `entries` is not modified.
function MD.Rank(entries)
	local all = {}
	for _, e in ipairs(entries or {}) do
		if type(e) == "table" and text(e.player) then all[#all + 1] = e end
	end
	local cmp = CommDKP.RollRules.CompareEntries
	sort(all, function(a, b)
		if cmp(a, b) then return true end
		if cmp(b, a) then return false end
		return a.player < b.player
	end)
	local out = {}
	for _, e in ipairs(all) do
		local dup = false
		for _, x in ipairs(out) do
			if samePlayer(x.player, e.player) then dup = true break end
		end
		if not dup then out[#out + 1] = e end
	end
	return out
end

local function valueOf(e)
	if e.roll ~= nil then return CommDKP.RollRules.RollValue(e.roll) end
	if e.bid ~= nil then return num(e.bid) end
	return num(e.dkp)
end

-- The first n ranked entries. When places n and n+1 compare equal, every entry equal to them leaves the proposal.
-- Returns picks ([1..n] = entry or false) and tie ({ from, to, names, value }) or nil.
function MD.Propose(ranked, n)
	local picks = {}
	for k = 1, n do picks[k] = ranked[k] or false end
	local last, nxt = ranked[n], ranked[n + 1]
	if not (last and nxt and equal(last, nxt)) then return picks, nil end
	local from, names = nil, {}
	for i, e in ipairs(ranked) do
		if equal(e, last) then
			names[#names + 1] = e.player
			if i <= n then
				from = from or i
				picks[i] = false
			end
		end
	end
	return picks, { from = from, to = n, names = names, value = valueOf(last) }
end

------------------------------------------------
-- 6.2 Prices
------------------------------------------------
-- o = { style, price, tier, orMin, minBid, maxBid, cost, dkp, msos, dup, balance(player) }. price / tier / dup come
-- from the RollRules getters. A percent Item Cost is resolved at commit time, not here.
function MD.Options(m, minBid, cost)
	local R = CommDKP.RollRules
	local dkp = not R.IsNonDKP(m)
	return {
		style = R.BidStyle(m),
		price = R.MultiPrice and R.MultiPrice(m) or nil,
		tier = R.MultiTier and R.MultiTier(m) or nil,
		dup = R.MultiDup and R.MultiDup(m) or false,
		orMin = type(m) == "table" and m.CostSelection == "Second Bidder or Min",
		msos = CommDKP.SpecTier.Enabled(m),
		dkp = dkp,
		minBid = num(minBid),
		cost = dkp and num(cost) or 0,
	}
end

-- ranked: entries in rank order; among equal entries the chosen winners come first.
-- won[e] = true for a chosen winner. An empty tied slot counts its first tied entry as won (all tied bids are equal).
function MD.Price(e, ranked, won, o)
	if not e or e.bid == nil then return o.minBid end          -- picked by the LM without a bid
	local own = num(e.bid)
	if o.price == "own" then return own end
	local low, losing, nxt, seen
	for _, x in ipairs(ranked) do
		if x.bid ~= nil and (o.tier == "shared" or tierOf(x) == tierOf(e)) then
			local v = num(x.bid)
			if won[x] then low = min(low or v, v) elseif losing == nil then losing = v end
			if seen and nxt == nil then nxt = v end
			if x == e then seen = true end
		end
	end
	low = low or own
	local p
	if o.price == "losing" then p = losing and min(losing, low)
	elseif o.price == "next" then p = nxt
	else p = low end                                           -- "lowest"
	if p == nil then p = o.orMin and o.minBid or low end       -- orMin: CostSelection == "Second Bidder or Min"
	return min(own, p)                                         -- never above the winner's own bid
end

local function entryFor(ranked, player)
	for _, e in ipairs(ranked) do
		if samePlayer(e.player, player) then return e end
	end
	return nil
end

-- The won set of the current slots, and `ranked` with the winners first inside each run of equal entries.
local function winners(s)
	local ranked, won = s.ranked, {}
	for k = 1, s.n do
		local slot = s.slots[k]
		local e = slot and entryFor(ranked, slot.player)
		if e then won[e] = true end
	end
	local tie = s.tie
	if tie then
		local next_ = 1
		for k = tie.from, tie.to do
			if k <= s.n and not s.slots[k] then
				while tie.names[next_] do
					local e = entryFor(ranked, tie.names[next_])
					next_ = next_ + 1
					if e and not won[e] then won[e] = true break end
				end
			end
		end
	end
	local out, i = {}, 1
	while ranked[i] do
		local j = i
		while ranked[j + 1] and equal(ranked[i], ranked[j + 1]) do j = j + 1 end
		for k = i, j do if won[ranked[k]] then out[#out + 1] = ranked[k] end end
		for k = i, j do if not won[ranked[k]] then out[#out + 1] = ranked[k] end end
		i = j + 1
	end
	return won, out
end

-- The starting price of one slot. The price option applies only where today's price comes from bids.
local function slotPrice(s, e, won, ordered)
	local o = s.opts
	if o.dkp == false then return 0 end
	if o.style ~= "min" then return o.cost or 0 end
	return MD.Price(e, ordered, won, o)
end

------------------------------------------------
-- 6.3 Session state and editing
------------------------------------------------
local function signature(ranked)
	local parts = {}
	for i, e in ipairs(ranked) do
		parts[i] = concat({ e.player, tostring(num(e.bid)), tostring(e.roll ~= nil and valueOf(e) or ""),
			tostring(num(e.dkp)), tostring(tierOf(e)), tostring(num(e.p1)) }, "\1")
	end
	return concat(parts, "\2")
end

local function emptySlots(n)
	local t = {}
	for k = 1, n do t[k] = false end
	return t
end

-- A new item was put in the Bidding window. gen changes, so an open Confirm can tell.
function MD.Begin(n, found, ctx)
	gen = gen + 1
	n = clampN(n)
	MD.state = { gen = gen, n = n, found = clampN(found or n), started = false, ctx = ctx,
		slots = emptySlots(n), tie = nil, edited = false, stale = false, anyway = false,
		ranked = {}, opts = { minBid = 0, cost = 0 }, sig = "" }
	return MD.state
end

function MD.End() MD.state = nil end

local function propose(s)
	local picks, tie = MD.Propose(s.ranked, s.n)
	s.tie, s.anyway = tie, false
	s.slots = emptySlots(s.n)
	for k = 1, s.n do
		local e = picks[k]
		if e then s.slots[k] = { player = e.player, spec = e.spec } end
	end
	local won, ordered = winners(s)
	for k = 1, s.n do
		local slot = s.slots[k]
		if slot then slot.price = slotPrice(s, picks[k], won, ordered) end
	end
end

-- Call once per coalesced bid paint. Until the first manual change the proposal follows the bids; after it the slots
-- are frozen and a changed bid list only sets `stale`.
function MD.Update(entries, o)
	local s = MD.state
	if not s then return end
	s.ranked, s.opts = MD.Rank(entries), o
	local sig = signature(s.ranked)
	if s.held and sig ~= s.seen then s.changed = true end
	if s.edited then
		if sig ~= s.sig then s.stale = true end
	elseif not s.held then
		s.sig = sig
		propose(s)
	end
end

-- The Confirm window freezes winners and prices while it is open; `changed` records that the bids moved since.
function MD.Hold()
	local s = MD.state
	if not s then return end
	s.held, s.changed, s.seen = true, false, signature(s.ranked)
end

-- Returns true when the bids moved while held. An untouched proposal then follows them again; an edited one is
-- kept and marked `stale` (D-98.15).
function MD.Release()
	local s = MD.state
	if not (s and s.held) then return false end
	local changed = s.changed
	s.held, s.changed, s.seen = false, false, nil
	if changed then
		if s.edited then
			s.stale = true
		else
			s.sig = signature(s.ranked)
			propose(s)
		end
	end
	return changed and true or false
end

function MD.Reset()
	local s = MD.state
	if not s then return end
	s.edited, s.stale = false, false
	s.sig = signature(s.ranked)
	propose(s)
end

local function touch(s, winnersChanged)
	s.edited = true
	if winnersChanged then s.anyway = false end
end

-- Changing the count keeps a frozen proposal; empty slots are dropped before filled ones.
function MD.SetN(n)
	local s = MD.state
	if not s then return end
	n = clampN(n)
	if n == s.n then return end
	if not s.edited then
		s.n = n
		propose(s)
		return
	end
	local drop = s.n - n
	for k = s.n, 1, -1 do
		if drop <= 0 then break end
		if not s.slots[k] then table.remove(s.slots, k); drop = drop - 1 end
	end
	while #s.slots > n do table.remove(s.slots) end
	while #s.slots < n do s.slots[#s.slots + 1] = false end
	s.n, s.anyway = n, false
	if s.tie then
		s.tie.to = min(s.tie.to, n)
		if s.tie.from > n then s.tie = nil end
	end
end

-- Pick `player` for slot k (nil empties it). Only that slot is priced, against the current winners.
function MD.SetPlayer(k, player)
	local s = MD.state
	if not s or s.slots[k] == nil then return false end
	touch(s, true)
	if not text(player) then
		s.slots[k] = false
		return true
	end
	local e = entryFor(s.ranked, player)
	-- 98H ruling: with MS/OS on, a pick without a bid spec is MS from the start
	s.slots[k] = { player = e and e.player or player, spec = e and e.spec or (s.opts.msos and "MS" or nil) }
	local won, ordered = winners(s)
	s.slots[k].price = slotPrice(s, e, won, ordered)
	return true
end

function MD.Remove(k) return MD.SetPlayer(k, nil) end

-- A click on a bid row: "added" | "removed" | "full" | nil (no auction or no name).
function MD:Toggle(player)
	local s = MD.state
	if not s or not text(player) then return nil end
	local removed, free = false, nil
	for k = 1, s.n do
		local slot = s.slots[k]
		if slot and samePlayer(slot.player, player) then
			MD.Remove(k)
			removed = true
		elseif not slot then
			free = free or k
		end
	end
	if removed then return "removed" end
	if not free then return "full" end
	MD.SetPlayer(free, player)
	return "added"
end

local function setField(k, field, value)
	local s = MD.state
	local slot = s and s.slots[k]
	if not slot then return false end
	slot[field] = value
	touch(s, false)
	return true
end

function MD.SetPrice(k, price) return setField(k, "price", num(price)) end
function MD.SetSpec(k, spec) return setField(k, "spec", CommDKP.SpecTier.Norm(spec)) end
function MD.SetCounted(k, counted) return setField(k, "counted", counted and true or false) end

-- Players holding more than one copy, in slot order: { { player, count, total } }, and every player in the same shape.
local function byPlayer(s)
	local all = {}
	for k = 1, s.n do
		local slot = s.slots[k]
		if slot then
			local found
			for _, p in ipairs(all) do
				if samePlayer(p.player, slot.player) then found = p break end
			end
			if not found then
				found = { player = slot.player, count = 0, total = 0 }
				all[#all + 1] = found
			end
			found.count = found.count + 1
			found.total = found.total + num(slot.price)
		end
	end
	local dups = {}
	for _, p in ipairs(all) do
		if p.count > 1 then dups[#dups + 1] = p end
	end
	return dups, all
end

function MD.Duplicates(s)
	if not s then return {} end
	return (byPlayer(s))
end

-- Warning codes for the panel and Confirm (UX §098.3); none of them blocks. Text is the caller's.
function MD.Warnings(s, o)
	local out = {}
	if not s then return out end
	o = o or s.opts
	local empty = 0
	for k = 1, s.n do
		if not s.slots[k] then
			empty = empty + 1
			if s.tie and k >= s.tie.from and k <= s.tie.to then
				out[#out + 1] = { code = "tie", slot = k, value = s.tie.value }
			end
		end
	end
	if empty > 0 then out[#out + 1] = { code = "empty", count = empty } end
	local dups, all = byPlayer(s)
	if o.dkp ~= false then
		for k = 1, s.n do
			local slot = s.slots[k]
			if slot and o.style == "min" then
				local p = num(slot.price)
				if num(o.maxBid) > 0 and p > num(o.maxBid) then
					out[#out + 1] = { code = "aboveMax", slot = k, player = slot.player, price = p, limit = num(o.maxBid) }
				end
				if p < num(o.minBid) then
					out[#out + 1] = { code = "belowMin", slot = k, player = slot.player, price = p, limit = num(o.minBid) }
				end
			end
		end
		if o.balance then
			for _, p in ipairs(all) do
				local have = o.balance(p.player)
				if have ~= nil and p.total > num(have) then
					out[#out + 1] = { code = "aboveBalance", player = p.player, price = p.total, limit = num(have) }
				end
			end
		end
	end
	if o.msos then
		local os
		for k = 1, s.n do
			local slot = s.slots[k]
			if slot and slot.spec == "OS" then os = slot.player break end
		end
		if os then
			for _, e in ipairs(s.ranked) do
				local has = false
				for _, p in ipairs(all) do
					if samePlayer(p.player, e.player) then has = true break end
				end
				if tierOf(e) == 1 and not has then
					out[#out + 1] = { code = "osOverMs", player = os, other = e.player }
					break
				end
			end
		end
	end
	if not o.dup then
		for _, p in ipairs(dups) do out[#out + 1] = { code = "dup", player = p.player, count = p.count } end
	end
	return out
end

------------------------------------------------
-- 9 Chat lines
------------------------------------------------
-- Length on the wire: chat doubles every "|".
local function wireLen(s)
	local _, pipes = s:gsub("|", "")
	return #s + pipes
end

-- Last resort for one piece longer than a whole line: cut on a UTF-8 boundary.
local function cut(s, limit)
	while wireLen(s) > limit do
		local i = #s
		while i > 1 and s:byte(i) >= 128 and s:byte(i) < 192 do i = i - 1 end
		s = s:sub(1, i - 1)
	end
	return s
end

-- head .. part1 .. ", " .. part2 ... .. tail, as lines of at most `limit` bytes. Splits only between winners.
-- head may be { withLink, withName }: the name form is used when the link form does not fit.
function MD.Lines(head, parts, tail, limit)
	limit = limit or MD.LINE_MAX
	if type(head) == "table" then
		local full = text(head[1])
		head = (full and wireLen(full) <= limit) and full or head[2]
	end
	head = text(head)
	if not head then return {} end
	tail = text(tail) or ""
	local units = {}
	for _, p in ipairs(parts or {}) do
		if text(p) then units[#units + 1] = p end
	end
	if #units == 0 then
		units[1] = tail
	elseif wireLen(units[#units] .. tail) <= limit then
		units[#units] = units[#units] .. tail
	else
		units[#units + 1] = (tail:gsub("^[%.%s]+", ""))
	end
	local lines, cur, sep = {}, head, ""
	local function push(s)
		s = s:gsub("%s+$", "")
		if s ~= "" then lines[#lines + 1] = cut(s, limit) end
	end
	for _, u in ipairs(units) do
		if wireLen(cur .. sep .. u) <= limit then
			cur = cur .. sep .. u
		else
			push(cur)
			cur = u
		end
		sep = ", "
	end
	push(cur)
	return lines
end
