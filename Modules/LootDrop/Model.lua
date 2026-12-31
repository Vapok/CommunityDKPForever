-- LootDrop/Model.lua: pure Loot Drop session state model (AD-48 §3, CDKP-044 chunk 48B).
-- Pure Lua 5.1: no frames, no events, no globals, no SavedVariables, no wire. `now` is always injected.
-- Load order: after Modules/BidInterface.lua (the other LootDrop files call into CommDKP.LootDrop at call time).
local _, core = ...
local CommDKP = core.CommDKP

local LD = CommDKP.LootDrop or {}
CommDKP.LootDrop = LD
local Model = LD.Model or {}
LD.Model = Model

local floor, ceil, max = math.floor, math.ceil, math.max
local sort, concat = table.sort, table.concat

------------------------------------------------
-- 3.1 Constants
------------------------------------------------
LD.STATES = { WAITING = "WAITING", ACTIVE = "ACTIVE", WINNER = "WINNER", DISENCHANTED = "DISENCHANTED", NOBIDS = "NOBIDS", SKIPPED = "SKIPPED" }
-- BR-44.8 / D-44.1 (amended) / A-1: ONLY these three are terminal. NOBIDS, WAITING, ACTIVE (open AND closed) are unresolved.
LD.RESOLVED = { WINNER = true, DISENCHANTED = true, SKIPPED = true }
LD.WINDOW_W = 450
LD.ROW_W = 434
LD.AUTO_CLOSE_SECONDS = 10
LD.CLOSED_GRACE_SECONDS = 90
LD.DEDUP_WINDOW_SECONDS = 300
LD.MAX_ITEMS = 16
LD.MAX_SECTIONS = 40
LD.MAX_NAME = 64
LD.MAX_HEADER = 96
LD.MAX_LINK = 255
LD.MAX_WIRE = 4096
LD.CHAT_MAX = 255
LD.CHAT_ITEM_FMT = "%d. %s"
LD.QUALITY_MIN = { EPIC = 4, RARE = 3, ALL = 0 }
LD.FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"
LD.WIRE_VERSION = 1

local STATES, RESOLVED = LD.STATES, LD.RESOLVED

local function IsSecret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end

local function StripEsc(s)
	local W = CommDKP.Widgets
	if W and W.StripEscapes then return W.StripEscapes(s) end
	if type(s) ~= "string" then return "" end
	s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""):gsub("|A.-|a", "")
		:gsub("|H.-|h", ""):gsub("|h", ""):gsub("|K.-|k", ""):gsub("|n", ""):gsub("|", "")
	return (s:gsub("[%z\1-\31]", ""))
end

------------------------------------------------
-- Session
------------------------------------------------
function Model.New()
	return { sections = {}, seenCorpse = {}, seenFallback = {}, ledger = {}, rev = 0, resolvedRev = 0, nextId = 0 }
end

local function Bump(s) s.rev = (s.rev or 0) + 1 end

local function Resolve(s, row, state)
	row.state = state
	row.phase = nil
	row.closedAt = nil
	row.ack = nil                         -- AD-54: any exit from open ACTIVE drops the accepted-bid indicator
	row.fb = nil                          -- AD-97: and the bid feedback
	Bump(s)
	s.resolvedRev = s.rev                 -- only WINNER / DISENCHANTED / SKIPPED ever reach here (never NOBIDS)
	return row
end

-- Iterates rows in display order (oldest section first, row order). Fixture rows (localTest) are included (R-48.7 supersedes A-8).
local function EachRow(s)
	local si, ri = 1, 0
	return function()
		while s.sections[si] do
			ri = ri + 1
			local row = s.sections[si].rows[ri]
			if row then return row, s.sections[si], ri end
			si, ri = si + 1, 0
		end
	end
end

function Model.ActiveRow(s)
	for row, sec in EachRow(s) do
		if row.state == STATES.ACTIVE then return row, sec end
	end
	return nil
end

function Model.HasActive(s) return Model.ActiveRow(s) ~= nil end

function Model.Reset(s, keepLocalTest)
	local keep = {}
	if keepLocalTest then
		for _, sec in ipairs(s.sections) do if sec.localTest then keep[#keep + 1] = sec end end
	end
	s.sections = keep
	s.seenCorpse, s.seenFallback, s.ledger = {}, {}, {}
	s.lastOpened = nil
	for _, sec in ipairs(keep) do if sec.key then s.seenCorpse[sec.key] = true end end
	Bump(s)
	s.resolvedRev = s.rev
	return s
end

local function IsResolvedSection(sec)
	if #sec.rows == 0 then return false end
	for _, row in ipairs(sec.rows) do if not RESOLVED[row.state] then return false end end
	return true
end

LD.LEGACY_CID = "~"
-- R-48.10.1: bucket key of a section ("g", a teamId, or "~" for a legacy / PRM-absent section).
function Model.SecKey(sec) return (sec and sec.cid) or LD.LEGACY_CID end

-- A view table that Counts / AllResolved accept: { sections = <that bucket, order kept>, resolvedRev = s.resolvedRev }.
function Model.View(s, key)
	local v = { sections = {}, resolvedRev = s.resolvedRev }
	for _, sec in ipairs(s.sections) do
		if Model.SecKey(sec) == key then v.sections[#v.sections + 1] = sec end
	end
	return v
end

function Model.CountFor(s, key) return #Model.View(s, key).sections end

-- R-48.10.5: leaving the group retires every unresolved real section (read-only history). Returns the number retired.
function Model.Park(s)
	local n = 0
	for _, sec in ipairs(s.sections) do
		if not sec.localTest and not sec.retired and not IsResolvedSection(sec) then
			sec.retired = true
			n = n + 1
			for _, row in ipairs(sec.rows) do
				if row.state == STATES.ACTIVE then row.state = (row.phase == "closed") and STATES.NOBIDS or STATES.WAITING end
				row.phase = nil
				row.closedAt = nil
				row.opened = nil
				row.ack = nil
				row.fb = nil
			end
		end
	end
	if n > 0 then Bump(s) end                              -- never resolvedRev
	return n
end

-- G2-10 / R-48.10.2: next-boss clear. key == nil: legacy global form (drops every section of a fully resolved session).
-- key == string: scoped to that bucket only; drops its retired sections, and all of it when the non-retired ones are all resolved.
-- Keeps the dedup memory (seenCorpse / seenFallback / ledger); never touches resolvedRev. Returns true when it cleared.
function Model.ClearResolved(s, key)
	if key == nil then
		if not Model.AllResolved(s) then return false end
		s.sections = {}
		Bump(s)
		return true
	end
	local mine, live, any = {}, {}, false
	for _, sec in ipairs(s.sections) do
		if Model.SecKey(sec) == key then
			mine[sec] = true; any = true
			if not sec.retired then live[#live + 1] = sec end
		end
	end
	if not any then return false end
	local dropAll = (#live == 0) or Model.AllResolved({ sections = live })
	local keep, removed = {}, false
	for _, sec in ipairs(s.sections) do
		if mine[sec] and (dropAll or sec.retired) then removed = true else keep[#keep + 1] = sec end
	end
	if removed then s.sections = keep; Bump(s) end
	return removed
end

------------------------------------------------
-- 3.3 State machine
------------------------------------------------
-- First row in display order matching itemKey and one of the states (a set); fixtures included (R-48.7).
-- R-48.9: optional scope = { [sectionTable] = true } restricts the match to those sections (nil = all sections).
local function FindRow(s, itemKey, states, scope)
	for row, sec in EachRow(s) do
		if row.itemKey == itemKey and states[row.state] and not sec.retired and (scope == nil or scope[sec]) then return row end
	end
end

local WAIT_OR_NOBIDS = { WAITING = true, NOBIDS = true }

function Model.FindSection(s, key)
	if type(key) ~= "string" then return nil end
	for _, sec in ipairs(s.sections) do
		if sec.key == key then return sec end
	end
	return nil
end

-- First WAITING / NOBIDS row in display order (the row Model.OnBidStart picks): row, section.
function Model.FindPending(s, itemKey)
	itemKey = itemKey ~= nil and tostring(itemKey) or nil
	if not itemKey then return nil end
	for row, sec in EachRow(s) do
		if row.itemKey == itemKey and WAIT_OR_NOBIDS[row.state] and not sec.retired then return row, sec end
	end
	return nil
end

function Model.OnBidStart(s, itemKey, now, deBase)
	itemKey = itemKey ~= nil and tostring(itemKey) or nil
	if not itemKey then return nil end
	local active = Model.ActiveRow(s)
	if active and active.itemKey == itemKey then          -- timer extension / re-start
		active.phase = "open"
		active.closedAt = nil
		Bump(s)
		return active
	end
	local target = FindRow(s, itemKey, WAIT_OR_NOBIDS)
	if not target then return nil end
	if active then                                        -- the officer moved on
		active.state = (active.phase == "closed") and STATES.NOBIDS or STATES.WAITING
		active.phase = nil
		active.closedAt = nil
		active.ack = nil
		active.fb = nil
	end
	target.state = STATES.ACTIVE
	target.phase = "open"
	target.deBase = tonumber(deBase) or 0
	target.opened = nil
	target.closedAt = nil
	target.ack = nil
	target.fb = nil
	local RR = CommDKP.RollRules
	target.lc = (RR and RR.IsLootCouncil and core.DB and RR.IsLootCouncil(core.DB.modes)) or nil   -- AD-86 §5.8
	Bump(s)
	return target
end

function Model.OnBidEnd(s, now)
	local row = Model.ActiveRow(s)
	if not row or row.phase ~= "open" then return nil end
	row.phase = "closed"
	row.closedAt = now
	row.ack = nil                                         -- AD-54 O-18: Bidding closed
	row.fb = nil
	Bump(s)
	return row
end

function Model.OnAward(s, itemKey, winner, cost, class, scope, spec, p1c, lcr)
	itemKey = itemKey ~= nil and tostring(itemKey) or nil
	if not itemKey then return nil end
	local row = FindRow(s, itemKey, { ACTIVE = true }, scope) or FindRow(s, itemKey, { NOBIDS = true }, scope) or FindRow(s, itemKey, { WAITING = true }, scope)
	if not row then return nil end
	row.winner = (type(winner) == "string" and (CommDKP:StripRealm(winner) or winner)) or winner
	row.winnerClass = class
	row.cost = math.abs(tonumber(cost) or 0)
	local ST = CommDKP.SpecTier
	row.winnerSpec = ST and ST.Norm(spec) or nil          -- AD-73 10.6: session-only display field
	row.winnerP1 = (p1c == 0 or p1c == 1) and p1c or nil  -- AD-84 §9.9: session-only; nil outside MS > OS +1 / legacy rows
	row.winnerLCR = lcr                                   -- AD-86 §5.8: session-only; nil outside Loot Council
	return Resolve(s, row, STATES.WINNER)
end

function Model.OnDisenchant(s, itemKey, scope)
	itemKey = itemKey ~= nil and tostring(itemKey) or nil
	if not itemKey then return nil end
	local row = FindRow(s, itemKey, { ACTIVE = true }, scope) or FindRow(s, itemKey, { NOBIDS = true }, scope)
	if not row then                                       -- R-48.11 D-1: a WAITING row the officer opened (no Start Bid)
		for r, sec in EachRow(s) do
			if r.itemKey == itemKey and r.state == STATES.WAITING and r.opened == true and not sec.retired
				and (scope == nil or scope[sec]) then row = r; break end
		end
	end
	if not row then return nil end
	return Resolve(s, row, STATES.DISENCHANTED)
end

-- R-48.11 D-1: Open Bidding (no Start Bid yet) stamps the row's DE baseline. WAITING / NOBIDS, non-retired rows only.
function Model.MarkOpened(s, row, deBase)
	if type(row) ~= "table" or not (row.state == STATES.WAITING or row.state == STATES.NOBIDS) then return nil end
	local sec = Model.Locate(s, row)
	if not sec or sec.retired then return nil end
	row.opened = true
	row.deBase = tonumber(deBase) or 0
	s.lastOpened = row                                    -- CDKP-098: MultiDrop.Detect counts this row's section
	return row                                            -- no Bump: nothing visible changes
end

-- CDKP-098 (AD-98 §7.3): the item's disenchant counter, applied once per group. delta = counter - highest deBase in
-- the group rows are resolved: waiting first, then no-bids, the active one last. Returns whether any row changed.
function Model.OnGroupDisenchant(s, group, counter)
	local base, eligible = 0, false
	for _, row in ipairs(group.rows) do
		base = max(base, row.deBase or 0)
		if row.state == STATES.ACTIVE or row.state == STATES.NOBIDS or (row.state == STATES.WAITING and row.opened) then
			eligible = true
		end
	end
	local delta = (tonumber(counter) or 0) - base
	if not eligible or delta <= 0 then return false end
	local changed = false
	for _, state in ipairs({ STATES.WAITING, STATES.NOBIDS, STATES.ACTIVE }) do
		for _, row in ipairs(group.rows) do
			if delta > 0 and row.state == state then
				Resolve(s, row, STATES.DISENCHANTED)
				delta, changed = delta - 1, true
			end
		end
	end
	for _, row in ipairs(group.rows) do
		row.deBase = counter
		if row.state == STATES.WAITING then row.opened = true end   -- the group stays open for the next disenchant
	end
	return changed
end

------------------------------------------------
-- CDKP-098 (AD-98 §7.1): display-only grouping of identical drops. sec.rows stays one raw row per drop, in wire order.
------------------------------------------------
local function GroupState(g, has)
	if g.active then return STATES.ACTIVE end
	if g.left > 0 and g.left < g.total then return "PARTLY" end
	if has[STATES.NOBIDS] then return STATES.NOBIDS end
	if g.left > 0 then return STATES.WAITING end
	if has[STATES.WINNER] then return STATES.WINNER end
	if has[STATES.DISENCHANTED] then return STATES.DISENCHANTED end
	return STATES.SKIPPED
end

-- Groups in order of first appearance: { key, rows, idx (raw indices), total, left, winners, state, active }.
-- A row without a usable link (key == nil) is a group of its own.
function Model.Groups(sec)
	local MD = CommDKP.MultiDrop
	local out, byKey, has = {}, {}, {}
	for i, row in ipairs(sec.rows) do
		local key = MD and MD.GroupKey(row.link) or nil
		local g = key and byKey[key]
		if not g then
			g = { key = key, rows = {}, idx = {}, total = 0, left = 0, winners = {} }
			out[#out + 1] = g
			has[g] = {}
			if key then byKey[key] = g end
		end
		g.total = g.total + 1
		g.rows[g.total], g.idx[g.total] = row, i
		if not RESOLVED[row.state] then g.left = g.left + 1 end
		if row.state == STATES.WINNER then g.winners[#g.winners + 1] = row end
		if row.state == STATES.ACTIVE then g.active = g.active or row end
		has[g][row.state] = true
	end
	for _, g in ipairs(out) do g.state = GroupState(g, has[g]) end
	return out
end

function Model.Tick(s, now)
	local LC = CommDKP.LootCouncil
	for row in EachRow(s) do
		if row.state == STATES.ACTIVE and row.phase == "closed" and type(row.closedAt) == "number"
			and now - row.closedAt >= LD.CLOSED_GRACE_SECONDS
			and not (row.lc and LC and LC:IsLive(row.itemKey)) then   -- AD-86 §5.8: the council is still voting
			row.state = STATES.NOBIDS
			row.phase = nil
			row.closedAt = nil
			row.ack = nil
			row.fb = nil
			Bump(s)                                           -- NOT resolvedRev: NOBIDS never arms auto-close
			return row
		end
	end
	return nil
end

function Model.OnSkip(s, sectionKey, rowIdx, itemKey)
	if type(sectionKey) ~= "string" or type(rowIdx) ~= "number" then return nil end
	itemKey = itemKey ~= nil and tostring(itemKey) or nil
	for _, sec in ipairs(s.sections) do
		if sec.key == sectionKey and not sec.retired then
			local row = sec.rows[rowIdx]
			-- AD-86 Ruling 1: an ACTIVE Loot Council row is skippable. No IsLive test: a SKIP op can arrive before X.
			if row and row.itemKey == itemKey and (WAIT_OR_NOBIDS[row.state] or (row.state == STATES.ACTIVE and row.lc)) then
				return Resolve(s, row, STATES.SKIPPED)
			end
			return nil
		end
	end
	return nil
end

-- AD-54 5.5.1: mirror one accepted-bid ack onto the FIRST open ACTIVE row whose itemKey matches ack.itemKey and
-- whose section passes match(sec); every other row's ack is dropped. ack == nil clears all. Returns changed.
local function AckEq(a, b)
	if a == nil or b == nil then return a == b end
	return a.kind == b.kind and a.amount == b.amount and a.pct == b.pct and a.lo == b.lo and a.hi == b.hi and a.spec == b.spec
end

function Model.SetAck(s, ack, match)
	local changed, placed = false, false
	for row, sec in EachRow(s) do
		local want
		if ack ~= nil and not placed and row.state == STATES.ACTIVE and row.phase == "open" and not sec.retired
			and row.itemKey == tostring(ack.itemKey) and type(match) == "function" and match(sec) == true then
			placed = true
			want = { kind = ack.kind, amount = ack.amount, pct = ack.pct, lo = ack.lo, hi = ack.hi, spec = ack.spec }
		end
		if not AckEq(row.ack, want) then row.ack = want; changed = true end
	end
	if changed then Bump(s) end                           -- never resolvedRev
	return changed
end

-- AD-97 §6: the pending / result feedback of the last click, on the same row SetAck would pick. view is a BidAck op
-- table, never modified after creation, so it is compared by reference. view == nil clears all. Returns changed.
function Model.SetFeedback(s, view, key, match)
	local changed, placed = false, false
	for row, sec in EachRow(s) do
		local want
		if view ~= nil and not placed and row.state == STATES.ACTIVE and row.phase == "open" and not sec.retired
			and row.itemKey == tostring(key) and type(match) == "function" and match(sec) == true then
			placed = true
			want = view
		end
		if row.fb ~= want then row.fb = want; changed = true end
	end
	if changed then Bump(s) end                           -- never resolvedRev
	return changed
end

function Model.Locate(s, row)
	if type(row) ~= "table" then return nil end
	for _, sec in ipairs(s.sections) do
		for i, r in ipairs(sec.rows) do
			if r == row then return sec, i end
		end
	end
	return nil
end

-- CDKP-098 (AD-98 §7.2): counts groups; a group is done once every copy is resolved.
function Model.Counts(x)
	local done, total = 0, 0
	local function scan(sec)
		for _, g in ipairs(Model.Groups(sec)) do
			total = total + 1
			if g.left == 0 then done = done + 1 end
		end
	end
	if x.sections then for _, sec in ipairs(x.sections) do scan(sec) end else scan(x) end
	return done, total
end

function Model.AllResolved(s)
	local any = false
	for _, sec in ipairs(s.sections or { s }) do
		for _, row in ipairs(sec.rows) do
			if not RESOLVED[row.state] then return false end
			any = true
		end
	end
	return any
end

------------------------------------------------
-- 3.4 Quality filter
------------------------------------------------
function Model.QualityPasses(quality, setting)
	return type(quality) == "number" and quality >= (LD.QUALITY_MIN[setting or "EPIC"] or LD.QUALITY_MIN.EPIC)
end

------------------------------------------------
-- 3.5 Section add + dedup
------------------------------------------------
local function MakeRow(item)
	local link = item.link
	local name = item.name
	if type(name) ~= "string" and type(link) == "string" then name = link:match("|h%[(.-)%]|h") end
	return {
		link = link, itemKey = item.itemKey ~= nil and tostring(item.itemKey) or (type(link) == "string" and link:match("|Hitem:(%d+)")) or nil,
		icon = item.icon or LD.FALLBACK_ICON, quality = type(item.quality) == "number" and item.quality or 1, name = name,
		state = STATES.WAITING, deBase = 0,
	}
end

local MAX_CID = 40
-- R-48.9: pure shape check of a raid context id ("g" = Guild, else a team id); the authoritative check is Ctx.FromId.
function Model.ValidCid(x)
	if type(x) ~= "string" or IsSecret(x) then return false end
	return x == "g" or (#x <= MAX_CID and x:match("^[0-9a-z]+%.[0-9a-z]+%.[0-9a-z]+$") ~= nil)
end

local MAX_KEY = 200                               -- == ValidateWire t.k cap
local function CapKey(key)                        -- P-2: deterministic, opaque, <= 159 bytes when capped
	if #key <= MAX_KEY then return key end
	local h = 5381
	for i = 1, #key do h = (h * 33 + key:byte(i)) % 2147483629 end   -- no bit library; span < 2^31
	return key:sub(1, 150) .. "#" .. ("%x"):format(h)
end

function Model.AddSection(s, src, now)
	if type(src) ~= "table" or type(src.items) ~= "table" then return nil end
	now = now or 0
	local items, markCorpse, markFallback, key = {}, nil, nil, nil

	if type(src.key) == "string" then                          -- wire receiver / fixture: producer's key
		key = src.key
		if s.seenCorpse[key] then return nil end
		markCorpse = { key }
		for _, it in ipairs(src.items) do items[#items + 1] = it end
	else
		local guidMode = false
		for _, it in ipairs(src.items) do
			if type(it.guid) == "string" and not IsSecret(it.guid) then guidMode = true break end
		end
		if guidMode then
			local guids, seenHere = {}, {}
			for _, it in ipairs(src.items) do
				local g = (type(it.guid) == "string" and not IsSecret(it.guid)) and it.guid or nil
				if not (g and s.seenCorpse[g]) then
					items[#items + 1] = it
					if g and not seenHere[g] then seenHere[g] = true; guids[#guids + 1] = g end
				end
			end
			sort(guids)
			key = CapKey(concat(guids, ","))
			markCorpse = guids
			if key == "" then key = (src.name or "?") .. "|" .. now end
		else
			local keys = {}
			for _, it in ipairs(src.items) do
				items[#items + 1] = it
				keys[#keys + 1] = tostring(it.itemKey or (type(it.link) == "string" and it.link:match("|Hitem:(%d+)")) or "?")
			end
			sort(keys)
			key = CapKey(tostring(src.name or "") .. "|" .. concat(keys, ","))
			local seen = s.seenFallback[key]
			if seen and now - seen < LD.DEDUP_WINDOW_SECONDS then return nil end
			markFallback = key
		end
	end

	while #items > LD.MAX_ITEMS do items[#items] = nil end
	if #items == 0 then return nil end

	local cid = Model.ValidCid(src.cid) and src.cid or nil
	Model.ClearResolved(s, cid or LD.LEGACY_CID)               -- R-48.10.2: only the incoming section's bucket is cleared

	if #s.sections >= LD.MAX_SECTIONS then                     -- evict the oldest fully resolved section, else drop the new one
		local evict
		for i, sec in ipairs(s.sections) do
			if IsResolvedSection(sec) then evict = i break end
		end
		if not evict then return nil end
		table.remove(s.sections, evict)
	end

	if markCorpse then for _, g in ipairs(markCorpse) do s.seenCorpse[g] = true end end
	if markFallback then s.seenFallback[markFallback] = now end

	s.nextId = (s.nextId or 0) + 1
	local sec = {
		id = s.nextId, key = key, name = src.name,
		src = (type(src.src) == "string" and src.src ~= "") and src.src or nil,   -- AD-51: clean primary mob name
		announcer = src.announcer, kind = src.kind or "ML", at = now,
		rows = {}, localTest = (src.localTest == true) or nil,
		cid = cid,
	}
	for _, it in ipairs(items) do sec.rows[#sec.rows + 1] = MakeRow(it) end
	s.sections[#s.sections + 1] = sec
	Bump(s)
	return sec
end

------------------------------------------------
-- 3.6 Chat batching
------------------------------------------------
function Model.BuildChatLines(header, links)
	local lines, cur = {}, header
	for i, link in ipairs(links) do
		local entry = LD.CHAT_ITEM_FMT:format(i, link)
		if #entry <= LD.CHAT_MAX then
			if #cur + 1 + #entry <= LD.CHAT_MAX then cur = cur .. " " .. entry
			else lines[#lines + 1] = cur; cur = entry end
		end
	end
	lines[#lines + 1] = cur
	return lines
end

------------------------------------------------
-- 3.7 Fingerprint
------------------------------------------------
function Model.Fingerprint(msg)
	if type(msg) ~= "string" or IsSecret(msg) then return "" end
	local f = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|cn[^:]*:", ""):gsub("|r", "")
	f = f:gsub("|Hitem:(%d+)[^|]*|h%[.-%]|h", "#%1")
	f = f:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	return f
end

------------------------------------------------
-- 3.8 Wire validation
------------------------------------------------
local function IsStr(v, minLen, maxLen)
	return type(v) == "string" and not IsSecret(v) and #v >= minLen and #v <= maxLen
end

function Model.ValidateSkip(t)
	if type(t) ~= "table" then return nil, "type" end
	if t.v ~= LD.WIRE_VERSION then return nil, "version" end
	if not IsStr(t.k, 1, 200) then return nil, "key" end
	if type(t.r) ~= "number" or t.r ~= floor(t.r) or t.r < 1 or t.r > LD.MAX_ITEMS then return nil, "row" end
	if not IsStr(t.i, 1, 10) or not t.i:match("^%d+$") then return nil, "item" end
	return { op = "SKIP", v = t.v, k = t.k, r = t.r, i = t.i }
end

function Model.ValidateWire(t)
	if type(t) ~= "table" then return nil, "type" end
	if t.op ~= nil then
		if t.op == "SKIP" then return Model.ValidateSkip(t) end
		return nil, "op"
	end
	if t.v ~= LD.WIRE_VERSION then return nil, "version" end
	if not IsStr(t.k, 1, 200) then return nil, "key" end
	if not IsStr(t.n, 0, 4 * LD.MAX_NAME + 64) or t.n:find("|H", 1, true) then return nil, "name" end
	local name = StripEsc(t.n)
	if #name > LD.MAX_NAME then return nil, "name" end
	if not IsStr(t.h, 0, LD.MAX_HEADER) or t.h:find("|H", 1, true) or t.h:find("\n", 1, true) then return nil, "header" end
	if t.a ~= "ML" and t.a ~= "RL" and t.a ~= "PL" then return nil, "kind" end
	if type(t.i) ~= "table" then return nil, "items" end
	local n, items = 0, {}
	for k in pairs(t.i) do
		if type(k) ~= "number" then return nil, "items" end
		n = n + 1
	end
	if n < 1 or n > LD.MAX_ITEMS then return nil, "items" end
	for i = 1, n do
		local link = t.i[i]
		if not IsStr(link, 1, LD.MAX_LINK) or link:find("\n", 1, true) then return nil, "link" end
		local _, count = link:gsub("|Hitem:%d+", "")
		if count ~= 1 then return nil, "link" end
		items[i] = link
	end
	-- AD-51 W-1: optional primary-source field; an invalid value drops the field only, never the message
	local s = (IsStr(t.s, 1, 4 * LD.MAX_NAME + 64) and not t.s:find("|H", 1, true)) and StripEsc(t.s) or nil
	if s and (#s > LD.MAX_NAME or s == "") then s = nil end
	-- AD-91 §7.3: optional sender team index for guests; same rule, an invalid value drops the field only
	local team = (IsStr(t.t, 1, 3) and t.t:match("^%d+$")) and t.t or nil
	return { v = t.v, k = t.k, n = name, h = t.h, a = t.a, i = items, x = Model.ValidCid(t.x) and t.x or nil, s = s, t = team }
end

------------------------------------------------
-- 3.9 Timer text
------------------------------------------------
function Model.FormatTimer(sec)
	sec = tonumber(sec) or 0
	local amber = sec <= 10
	if sec >= 60 then return ("%d:%02d"):format(floor(sec / 60), floor(sec % 60)), amber end
	return ("%ds"):format(max(0, ceil(sec))), amber
end
