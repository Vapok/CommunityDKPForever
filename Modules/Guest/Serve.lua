--[[
	Guild Guest Pass officer serving (AD-91 §5.3-§5.5, CDKP-091 chunk 91-15). Answers a guest's HI with HIA, REV
	or a snapshot (MAN, SEC, FIN). Reads saved data only; the sole record of a removal is a REV / END Pass record,
	so a missing record, team or row never removes anything on the guest.
	Transfer contract for Pull: every page is one envelope on a one-page Frames stream, sent one at a time in order.
	MAN may arrive in several parts (merge their `secs`; the manifest is whole at the first SEC or FIN). A section
	may arrive in several SEC parts (append `rows` until MAN's count; an empty section is one empty part). A row
	too large for one page comes as SEC parts { rows = {}, frag, k, of }: pieces of its AceSerializer string.
	Bulk pauses between pages in combat, lockdown and during an auction.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local GS = CommDKP.GuildSync
local Guest = CommDKP.Guest
local Pass, Snap, Wire = Guest.Pass, Guest.Snap, Guest.Wire

Guest.Serve = Guest.Serve or {}
local Serve = Guest.Serve

Serve.MAX_GUESTS = 2
Serve.FULL_INTERVAL = 60           -- one full service per guest
Serve.PAUSE_POLL = 2
Serve.RETRY = 1                    -- both outbound streams taken
Serve.RETRIES = 15
Serve.CACHE_TTL = 300              -- a backstop for writes that do not move writeSeq
Serve.BUILD_TRIES = 3
Serve.BIG_ROW = 3000               -- serialized bytes above which a loot row is test-encoded
Serve.FRAG_RAW = 3000              -- first piece size tried for a row above one page
Serve.MAX_FRAGS = 64

local MAN_PART = 40                -- manifest entries tried per MAN part

local active = {}                  -- [lower(name)] = service
local served = {}                  -- [lower(name)] = GetTime() of the last full service
local cache = {}                   -- [idx] = { key, at, snap, asOf }
local building = {}                -- [idx] = { waiting callbacks }
local contacts = {}
local held                         -- [pass key] = grant stamp of each ACT record; nil until the baseline
local heldGuild

local function Now() return math.floor(GetServerTime()) end

local function Full(name)
	local n = PRM.Store.CanonicalName(name)
	if n and PRM.Store.IsFullName(n) then return n end
	return nil
end

-- This guild's Pass bucket, read only.
local function Bucket()
	local root = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__gpass")
	local gk = GS.Journal:Key()
	local b = gk and type(root) == "table" and type(root.host) == "table" and root.host[gk]
	return type(b) == "table" and b or nil
end

local function Lamport()
	local st = GS.Journal:Get()
	return st and tonumber(st.lamport) or 0
end

------------------------------------------------
-- control sends
------------------------------------------------
-- A control message over one frame needs a free outbound stream; transfers can hold both. Retried until one frees.
function Serve:Send(target, k, d, ctx, tries)
	local ok, why = Wire:Send(target, k, d, ctx)
	tries = tries or 0
	if not ok and why == "busy" and tries < self.RETRIES then
		C_Timer.After(self.RETRY, GS.GM(function() Serve:Send(target, k, d, ctx, tries + 1) end))
		return true, "queued"
	end
	return ok, why
end

local function Answer(name, ctx, st, busy)
	Serve:Send(name, "HIA", { st = st, ver = 1, busy = busy }, ctx)
end

------------------------------------------------
-- source tables (read under Guild Mode, no copies: Snap.Build copies)
------------------------------------------------
local function Officers()
	local out, ranks = {}, {}
	local R = CommDKP:GuildRoster_Get()
	for _, e in pairs(R.byName) do
		local n = Full(e.fullName)
		if n then
			if e.rankIndex and e.rankName then ranks[e.rankIndex] = e.rankName end
			if CommDKP:ValidateSender(n) == true then
				local class = select(11, GetGuildRosterInfo(e.rosterIndex))
				out[#out + 1] = { n = n, cl = class, ri = e.rankIndex }
			end
		end
	end
	table.sort(out, function(a, b)
		if (a.ri or 99) ~= (b.ri or 99) then return (a.ri or 99) < (b.ri or 99) end
		return a.n < b.n
	end)
	return out, ranks
end

local function Source(idx)
	local TI = GS.TeamInfo
	local db = core.DB
	local officers, ranks = Officers()
	return {
		team = TI.TeamName(idx), guild = CommDKP:GetGuildName(),
		modes = db.modes, DKPBonus = db.DKPBonus, MinBidBySlot = db.MinBidBySlot, MaxBidBySlot = db.MaxBidBySlot,
		colors = core.CColors, sched = TI.Get(idx).sched,
		officers = officers, ranks = ranks,
		roster = CommDKP:GetTable(CommDKP_DKPTable, true, idx),
		minBids = CommDKP:GetTable(CommDKP_MinBids, true, idx),
		maxBids = CommDKP:GetTable(CommDKP_MaxBids, true, idx),
		hist = CommDKP:GetTable(CommDKP_DKPHistory, true, idx),
		loot = CommDKP:GetTable(CommDKP_Loot, true, idx),
		histLimit = db.defaults.DKPHistoryLimit, lootLimit = db.defaults.HistoryLimit,
	}
end

------------------------------------------------
-- page packing
------------------------------------------------
-- The most of items[from..] (at most `most`) whose envelope fits one page. text, taken; nil when one does not.
local function Fit(k, items, from, most, make, ctx)
	local count = math.min(most, #items - from + 1)
	while count >= 1 do
		local text = Wire:Encode(k, make(from, count), ctx)
		if text and #text <= Wire.MAX_PAGE then return text, count end
		count = math.floor(count / 2)
	end
	return nil
end

-- How many rows from `from` are worth trying: about Snap.PAGE_RAW serialized bytes.
local function Guess(rows, from)
	local Serializer = LibStub:GetLibrary("AceSerializer-3.0")
	local bytes, n = 0, 0
	for i = from, #rows do
		bytes, n = bytes + #Serializer:Serialize(rows[i]), n + 1
		if bytes >= Snap.PAGE_RAW then break end
	end
	return n
end

-- The pages of one row too large for a page, in order; nil when it needs more than MAX_FRAGS.
local function Fragments(id, row, ctx)
	local raw = LibStub:GetLibrary("AceSerializer-3.0"):Serialize(row)
	local size = Serve.FRAG_RAW
	while size >= 1 do
		local of = math.ceil(#raw / size)
		if of > Serve.MAX_FRAGS then return nil end
		local pages = {}
		for k = 1, of do
			local text = Wire:Encode("SEC", { id = id, rows = {}, frag = raw:sub((k - 1) * size + 1, k * size),
				k = k, of = of }, ctx)
			if not text or #text > Wire.MAX_PAGE then break end
			pages[k] = text
		end
		if #pages == of then return pages end
		size = math.floor(size / 2)
	end
	return nil
end

local BID_LISTS = { "bids", "rolls", "dkp", "dkplist" }

-- A row is never left out: a loot row too large for one page loses its stored bid lists (bl = 0).
local function ShrinkRows(snap, tick)
	local Serializer = LibStub:GetLibrary("AceSerializer-3.0")
	local G = GS.Snapshot
	for _, id in ipairs(snap.order) do
		if Snap.ParseId(id) == "L" then
			local sec, changed = snap.secs[id], false
			for i, row in ipairs(sec.rows) do
				if #Serializer:Serialize(row) > Serve.BIG_ROW then
					local text = Wire:Encode("SEC", { id = id, rows = { row } }, { gh = "00000000", idx = "0" })
					if not text or #text > Wire.MAX_PAGE then
						local out = {}
						for k, v in pairs(row) do out[k] = v end
						for _, k in ipairs(BID_LISTS) do out[k] = nil end
						sec.rows[i], changed, snap.bl = out, true, 0
					end
				end
				tick()
			end
			if changed then
				local acc = G.NewSecAcc()
				for _, row in ipairs(sec.rows) do G.SecAdd(acc, row) end
				sec.sum = G.SecFinish(acc)
			end
		end
	end
end

------------------------------------------------
-- snapshot, cached per writeSeq and built in slices
------------------------------------------------
local function CacheKey()
	return tostring(GS.Adapter.writeSeq) .. "|" .. tostring(CommDKP:GuildRoster_GetRev())
end

local Build

local function Built(idx, entry)
	local waiting = building[idx]
	building[idx] = nil
	for _, fn in ipairs(waiting or {}) do
		xpcall(function() fn(entry) end, geterrorhandler())
	end
end

Build = GS.GM(function(idx, tries)
	local key, src = CacheKey(), Source(idx)
	local co = coroutine.create(function(deadline)
		local function tick()
			if CommDKP:Slice_Expired(deadline) then deadline = coroutine.yield() end
		end
		local snap = Snap.Build(src, tick)
		ShrinkRows(snap, tick)
		return snap
	end)
	local result
	CommDKP:Slice_Run("guest.build." .. idx, function(_, deadline)
		local ok, out = coroutine.resume(co, deadline)
		if not ok then error(out, 0) end
		if coroutine.status(co) ~= "dead" then return false end
		result = out
		return true
	end, {
		onDone = GS.GM(function()
			if key == CacheKey() then
				cache[idx] = { key = key, at = GetTime(), snap = result, asOf = Now() }
				Built(idx, cache[idx])
			elseif tries < Serve.BUILD_TRIES then          -- the tables moved under the build
				Build(idx, tries + 1)
			else
				Built(idx, nil)
			end
		end),
		onError = function() Built(idx, nil) end,
	})
end)

local function GetSnapshot(idx, done)
	local c = cache[idx]
	if c and c.key == CacheKey() and GetTime() - c.at < Serve.CACHE_TTL then return done(c) end
	if building[idx] then
		table.insert(building[idx], done)
		return
	end
	building[idx] = { done }
	Build(idx, 1)
end

------------------------------------------------
-- transfer
------------------------------------------------
local function Release(s)
	if active[s.key] ~= s then return end
	active[s.key] = nil
	if s.stream then
		local stream = s.stream
		s.stream = nil
		PRM.Frames:Cancel(stream)
	end
end

local function Paused()
	if core.BidInProgress or CommDKP:IsMessagingRestricted() then return true end
	return InCombatLockdown ~= nil and InCombatLockdown() == true
end

local function Entitled(s)
	if not Pass:Ready() then return false end
	local p = Pass:Get(s.idx, s.name)
	return p ~= nil and p.st == "ACT"
end

local NextPage

-- The next page's text, or nil when the transfer is over (or cannot continue).
NextPage = function(s)
	if s.phase == "man" then
		local text, taken = Fit("MAN", s.ids, s.at, MAN_PART, function(from, count)
			local d = { secs = {} }
			for k, v in pairs(s.head) do d[k] = v end
			for i = from, from + count - 1 do d.secs[s.ids[i]] = s.man[s.ids[i]] end
			return d
		end, s.ctx)
		if not text then return nil end
		s.at = s.at + taken
		if s.at > #s.ids then s.phase, s.n, s.at = "sec", 1, 1 end
		return text
	end
	if s.phase == "sec" then
		if s.frags then
			local text = table.remove(s.frags, 1)
			if #s.frags == 0 then
				s.frags = nil
				s.at = s.at + 1
				if s.at > #s.secs[s.need[s.n]].rows then s.n, s.at = s.n + 1, 1 end
			end
			return text
		end
		local id = s.need[s.n]
		if id then
			local rows = s.secs[id].rows
			local text, taken
			if #rows == 0 then
				text, taken = Wire:Encode("SEC", { id = id, rows = {} }, s.ctx), 0
			else
				text, taken = Fit("SEC", rows, s.at, Guess(rows, s.at), function(from, count)
					local part = {}
					for i = 1, count do part[i] = rows[from + i - 1] end
					return { id = id, rows = part }
				end, s.ctx)
			end
			if not text and rows[s.at] then
				s.frags = Fragments(id, rows[s.at], s.ctx)
				if s.frags then return NextPage(s) end
			end
			if not text then
				PRM:Trace("guest: section %s not sendable", id)
				return nil
			end
			s.at = s.at + taken
			if s.at > #rows then s.n, s.at = s.n + 1, 1 end
			return text
		end
		s.phase = "done"
		return Wire:Encode("FIN", {}, s.ctx)
	end
	return nil
end

local Pump

local function Later(s, delay)
	C_Timer.After(delay, GS.GM(function() Pump(s) end))
end

Pump = function(s)
	if active[s.key] ~= s or s.stream then return end
	if not Entitled(s) then return Release(s) end
	if Paused() then return Later(s, Serve.PAUSE_POLL) end
	local text = s.pending or NextPage(s)
	if not text then return Release(s) end
	s.pending = text
	local page = text
	local stream, why = PRM.Frames:Open(Wire.PREFIX, s.name, function()
		local out = page
		page = nil
		return out
	end, { prio = "BULK", onDone = function(ok)
		if active[s.key] ~= s then return end
		s.stream = nil
		if not ok then return Release(s) end
		Later(s, 0)
	end })
	if not stream then
		if why == "busy" then return Later(s, Serve.RETRY) end
		return Release(s)
	end
	s.stream, s.pending = stream, nil
end

local function Start(s, entry, hi)
	if active[s.key] ~= s then return end
	if not entry then
		Release(s)
		return Answer(s.name, s.ctx, "busy", Serve.PAUSE_POLL)
	end
	if not Entitled(s) then return Release(s) end
	local snap = entry.snap
	local man = Snap.Manifest(snap)
	local need, changed = Snap.HiNeeds(man, hi, snap.floor)
	if #need == 0 and not changed then
		Release(s)
		return Answer(s.name, s.ctx, "same")
	end
	served[s.key] = GetTime()
	s.secs, s.man, s.need, s.ids = snap.secs, man, need, Snap.Order(man)
	s.head = { asL = Lamport(), floor = snap.floor, asOf = entry.asOf, n = snap.n, bl = snap.bl }
	s.phase, s.at = "man", 1
	Answer(s.name, s.ctx, "ok")
	Pump(s)
end

local function Serveable(name, idx, ctx, hi)
	local key = name:lower()
	if active[key] then return Answer(name, ctx, "busy") end
	local left = served[key] and served[key] + Serve.FULL_INTERVAL - GetTime() or 0
	if left > 0 then return Answer(name, ctx, "busy", math.ceil(left)) end
	local count = 0
	for _ in pairs(active) do count = count + 1 end
	if count >= Serve.MAX_GUESTS then return Answer(name, ctx, "busy") end
	local s = { key = key, name = name, idx = idx, ctx = ctx }
	active[key] = s
	GetSnapshot(idx, function(entry) Start(s, entry, hi) end)
end

------------------------------------------------
-- §5.4: the REV decision
------------------------------------------------
-- What a guest holding grant g is owed by record p: "rev", why | "serve" | "nopass" | "unknown" | "unhealthy".
-- Only a REV / END record removes; a record older than the guest's grant means this officer is behind.
function Serve.Decide(p, g)
	if not p then return "unknown" end
	if p.st == "REV" then
		if p.g > g then return "rev", "roster" end
		return "unhealthy"
	end
	if p.st == "END" then
		if p.g == g and (p.why == "self" or p.why == "joined") then return "rev", p.why end
		return p.g < g and "unhealthy" or "nopass"
	end
	if p.st ~= "ACT" then return "nopass" end
	if g > p.g then return "unhealthy" end
	return "serve"
end

------------------------------------------------
-- HI
------------------------------------------------
-- fn(sender, idx, g) for every HI of this guild that reaches a ready officer, before it is answered.
function Serve:OnContact(fn)
	contacts[#contacts + 1] = fn
end

local OnHI = GS.GM(function(env, sender)
	local gk = GS.Journal:Key()
	if not gk or env.gh ~= Wire.GuildHash(gk) then return end
	local idx, d = env.t, env.d
	local ctx = { gk = gk, idx = idx }
	if not (core.Initialized and core.IsOfficer == true and Pass:Ready()) then return Answer(sender, ctx, "unhealthy") end
	for _, fn in ipairs(contacts) do
		xpcall(function() fn(sender, idx, d.g) end, geterrorhandler())
	end
	local b = Bucket()
	if not Pass:Healthy(idx) or Lamport() < d.asL or (b and b.maxL or 0) < d.g then
		return Answer(sender, ctx, "unhealthy")
	end
	local what, why = Serve.Decide(Pass:Get(idx, sender), d.g)
	if what == "rev" then
		local p = Pass:Get(idx, sender)
		return Serve:Send(sender, "REV", { g = p.g, n = p.n, why = why }, ctx)
	end
	if what ~= "serve" then return Answer(sender, ctx, what) end
	Serveable(sender, idx, ctx, d)
end)

Wire:On("HI", OnHI)

Wire:OnOffline(function(name)
	local s = type(name) == "string" and active[name:lower()]
	if s then Release(s) end
end)

------------------------------------------------
-- §5.4: one immediate REV after a removal this officer authored
------------------------------------------------
local Track = GS.GM(function()
	if not (core.Initialized and core.IsOfficer == true and Pass:Ready()) then return end
	local gk = GS.Journal:Key()
	local b = Bucket()
	local me = Full(CommDKP:GetPlayerName())
	local before = heldGuild == gk and held or nil
	held, heldGuild = {}, gk
	for key, r in pairs(b and b.p or {}) do
		if r.st == "ACT" then
			held[key] = r.g
		elseif before and before[key] and r.a == me and r.why ~= "self" then
			local what, why = Serve.Decide(r, before[key])
			if what == "rev" and Pass:Healthy(r.t) then
				Serve:Send(r.n, "REV", { g = r.g, n = r.n, why = why }, { gk = gk, idx = r.t })
			end
		end
	end
end)

Pass:Subscribe(Track)

if CreateFrame and not Serve.frame then
	local f = CreateFrame("Frame")
	Serve.frame = f
	f:RegisterEvent("PLAYER_ENTERING_WORLD")
	f:SetScript("OnEvent", function() C_Timer.After(2, Track) end)
end
