-- PlusOne.lua: MS > OS +1 ledger core (AD-84 §2.2-§2.4, §8.8, §8.9; CDKP-081). Fold / keys / cache / chat helpers.
-- The fold, Chat, PostLines and prompt rule are pure Lua 5.1 (no WoW API). Load order: immediately before
-- Modules/SpecTier.lua, so SpecTier is resolved lazily at call time. Secret-safe: strings are type-checked only.
-- WriteEvent (84L) authors the hidden p1e R/A/Z rows; dialogs / prompt / Post queue live in PlusOneUI.lua.
local _, core = ...
local CommDKP = core.CommDKP
local P1 = {}
CommDKP.PlusOne = P1

local type, tonumber, tostring, pairs, ipairs = type, tonumber, tostring, pairs, ipairs
local max = math.max
local tsort, tconcat = table.sort, table.concat

P1.GAP = 43200       -- 12 h new-raid prompt gap (§8.9)
P1.LIMIT = 255       -- chat line budget, measured after `|` escaping
core.P1Probe = core.P1Probe or { folds = 0 }

-- Stored data: English constants, never localized (§2.2). Item-link-shaped on purpose (export arithmetic).
P1.EVENT_LINK = {
	R = "|cff9d9d9d|Hitem:0::|h[+1 Reset]|h|r",
	A = "|cff9d9d9d|Hitem:0::|h[+1 Adjust]|h|r",
	Z = "|cff9d9d9d|Hitem:0::|h[+1 Adjust]|h|r",
}

local function secret(v)
	return issecretvalue ~= nil and issecretvalue(v) or false
end

local function plainString(v)
	return type(v) == "string" and not secret(v) and v ~= ""
end

local function normSpec(v)
	local T = CommDKP.SpecTier
	return T and T.Norm(v) or nil
end

-- Sort key (§2.3): p1t, else date, else 0.
local function keyOf(r)
	local t = tonumber(r.p1t)
	if t == nil or t ~= t or t == math.huge or t == -math.huge then t = tonumber(r.date) or 0 end
	return t
end
P1.Key = keyOf

local function validTarget(r)
	if not plainString(r.p1p) or normSpec(r.p1s) == nil then return false end
	if r.p1e == "A" and r.p1d ~= 1 and r.p1d ~= -1 then return false end
	return true
end

local function add(state, spec, key, display, delta)
	local bucket = spec == "OS" and state.os or state.ms
	bucket[key] = max(0, (bucket[key] or 0) + delta)
	if state.names[key] == nil then state.names[key] = display end
end

local function set(state, spec, key, display, v)
	local bucket = spec == "OS" and state.os or state.ms
	bucket[key] = v
	if state.names[key] == nil then state.names[key] = display end
end

local function lessEv(a, b)
	local ka, kb = keyOf(a), keyOf(b)
	if ka ~= kb then return ka < kb end
	return tostring(a.index) < tostring(b.index)
end

-- Pure fold of one team's loot bucket (§2.3). Rows with no p1c / p1e are invisible.
function P1.Fold(rows)
	local evs = {}
	if type(rows) == "table" then
		for i = 1, #rows do
			local r = rows[i]
			if type(r) == "table" and r.deletes == nil and r.deletedby == nil then
				local e = r.p1e
				if e == "R" or ((e == "A" or e == "Z") and validTarget(r))
					or (e == nil and (r.p1c == 1 or r.p1c == 0)) then
					evs[#evs + 1] = r
				end
			end
		end
	end
	tsort(evs, lessEv)
	local j = 0
	for i = #evs, 1, -1 do
		if evs[i].p1e == "R" then j = i; break end
	end
	local state = { ms = {}, os = {}, names = {}, holders = {}, lastT = nil, resetRow = evs[j] }
	for i = j + 1, #evs do
		local r = evs[i]
		local e = r.p1e
		if e == nil then
			if r.p1c == 1 and plainString(r.player) then
				add(state, normSpec(r.spec) or "MS", r.player:lower(), r.player, 1)
				state.lastT = max(state.lastT or 0, keyOf(r))
			end
		elseif e == "A" then
			add(state, normSpec(r.p1s), r.p1p:lower(), r.p1p, r.p1d)
		elseif e == "Z" then
			set(state, normSpec(r.p1s), r.p1p:lower(), r.p1p, 0)
		end
	end
	local seen = {}
	for _, bucket in ipairs({ state.ms, state.os }) do
		for k, c in pairs(bucket) do
			if c > 0 and not seen[k] then seen[k] = true; state.holders[#state.holders + 1] = k end
		end
	end
	tsort(state.holders)
	return state
end

-- Team keys, buckets, cache (§2.4) ---------------------------------------------------------------

-- PRM context -> "t:<teamId>"; else "g:<teamIndex>". ctx defaults to the active context.
function P1.TeamKey(ctx)
	local PRM = CommDKP.PRM
	if ctx == nil and PRM and PRM.GetActiveContext then ctx = PRM:GetActiveContext() end
	if type(ctx) == "table" and ctx.mode == "PRM" and ctx.teamId ~= nil then
		return "t:" .. tostring(ctx.teamId)
	end
	return "g:" .. tostring(CommDKP:GetCurrentTeamIndex())
end

local function splitKey(teamKey)
	if type(teamKey) ~= "string" then return nil end
	local kind, id = teamKey:match("^([gt]):(.+)$")
	return kind, id
end

-- Exactly one team's loot bucket, or nil when unresolved.
function P1.Bucket(teamKey)
	local kind, id = splitKey(teamKey)
	if kind == "g" then
		return CommDKP:GetGMTeamBucket(CommDKP_Loot, id, false)
	elseif kind == "t" then
		local PRM = CommDKP.PRM
		local ctx = PRM and PRM:TeamContext(id)
		if not ctx then return nil end
		return PRM:WithContext(ctx, function() return CommDKP:GetTable(CommDKP_Loot, true) end)
	end
	return nil
end

local cache = setmetatable({}, { __mode = "k" })
local EMPTY = P1.Fold(nil)

-- Cached fold; recomputed only when the bucket's Index_Stamp moves. nil bucket -> shared empty state.
function P1.State(teamKey)
	local bucket = P1.Bucket(teamKey)
	if type(bucket) ~= "table" then return EMPTY, 0 end
	local stamp = CommDKP:Index_Stamp(bucket)
	local c = cache[bucket]
	if c and c.stamp == stamp then return c.state, stamp end
	local state = P1.Fold(bucket)
	state.version = stamp
	cache[bucket] = { stamp = stamp, state = state }
	core.P1Probe.folds = (core.P1Probe.folds or 0) + 1
	return state, stamp
end

function P1.Count(teamKey, name, spec)
	if not plainString(name) then return 0 end
	local s = P1.State(teamKey)
	return s[spec == "OS" and "os" or "ms"][name:lower()] or 0
end

function P1.Version(teamKey)
	local _, stamp = P1.State(teamKey)
	return stamp
end

function P1.TeamName(teamKey)
	local kind, id = splitKey(teamKey)
	local name
	if kind == "g" then
		local ok, v = pcall(CommDKP.GetTeamName, CommDKP, id)
		name = ok and v or nil
	elseif kind == "t" then
		local team = CommDKP.PRM and CommDKP.PRM:ResolveTeam(id)   -- AD-91: Guest Teams too
		name = team and team.meta and team.meta.name
	end
	local W = CommDKP.Widgets
	if W and W.StripEscapes then return W.StripEscapes(name) end
	return type(name) == "string" and not secret(name) and name or ""
end

-- Is `name` a member of the player's group? Solo -> true (officer may test alone). O(40).
function P1.InGroup(name)
	if not plainString(name) then return false end
	local function same(n)
		if not plainString(n) then return false end
		return CommDKP:SamePlayer(CommDKP:StripRealm(n), name)
	end
	if IsInRaid and IsInRaid() then
		for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do
			local n = GetRaidRosterInfo(i)
			if same(n) then return true end
		end
		return false
	end
	if IsInGroup and IsInGroup() then
		if same(CommDKP:GetPlayerName()) then return true end
		for i = 1, 4 do
			local u = "party" .. i
			if UnitExists and UnitExists(u) and same(CommDKP:GetUnitFullName(u)) then return true end
		end
		return false
	end
	return true
end

-- Authoring (AD-84 §2.5, I-84.3) -------------------------------------------------------------------

local eventSeq = 0   -- session counter: unique index even within one second

-- Same normalisation as Bidding's BidderName (PRM canonical name, else roster-resolved; never a realm split).
local function bidderName(name)
	local PRM = CommDKP.PRM
	if PRM and PRM:IsPRMContext(PRM:GetExecContext()) then
		return PRM.Store.CanonicalName(name) or name
	end
	name = CommDKP:StripRealm(name) or name
	return CommDKP:ResolveRosterName(name) or name
end

P1.BidderName = bidderName

-- e = "R" | "A" | "Z"; officers only. R: fields {p1n, p1k}. A: {p1p, p1s, p1d}. Z: {p1p, p1s}.
-- Returns ok, status ("done" | "asking" | reason). Writes nothing on any refusal.
function P1.WriteEvent(teamKey, e, fields)
	if e ~= "R" and e ~= "A" and e ~= "Z" then return false, "bad-event" end
	fields = type(fields) == "table" and fields or {}
	if not CommDKP:CanManage("loot.award") then return false, "denied" end
	if P1.TeamKey() ~= teamKey then
		CommDKP:Print((core.L or {})["PLUS1_TEAM_CHANGED"] or "Active team changed. Nothing was changed.")
		return false, "team-changed"
	end
	local target, spec, delta
	if e ~= "R" then
		if not plainString(fields.p1p) then return false, "bad-target" end
		spec = normSpec(fields.p1s)
		if spec == nil then return false, "bad-spec" end
		target = bidderName(fields.p1p)
		if not plainString(target) then return false, "bad-target" end
		if e == "A" then
			delta = fields.p1d
			if delta ~= 1 and delta ~= -1 then return false, "bad-delta" end
		end
		-- Never below 0: refuse -1 / Set to 0 at 0 (the UI disables them too).
		if (e == "Z" or delta == -1) and P1.Count(teamKey, target, spec) <= 0 then return false, "at-zero" end
	end
	local officer = CommDKP:GetPlayerName()
	if not plainString(officer) then return false, "no-officer" end
	local now = time()
	local stamp = GetServerTime and GetServerTime() or now
	if e == "R" then                                  -- DEF-83.1 F4: a Reset sorts strictly after every counted award, even in the same second
		stamp = max(stamp, (tonumber(P1.State(teamKey).lastT) or 0) + 1)
	end
	eventSeq = eventSeq + 1
	local seq = eventSeq
	local describe
	if e == "R" then describe = "reset +1s for " .. P1.TeamName(teamKey)
	elseif e == "A" then describe = ("adjust %s %s %+d"):format(target, spec, delta)
	else describe = ("set %s %s +1s to 0"):format(target, spec) end

	local committed = false
	local result = CommDKP:GateCommit({
		action = "loot.award",
		describe = describe,
		commit = function()
			local loots = CommDKP:GetTable(CommDKP_Loot, true)
			local row = {
				player = officer, loot = P1.EVENT_LINK[e], zone = "", boss = "", date = now, cost = 0,
				index = officer .. "-" .. now .. "-P" .. seq,
				hidden = true, p1e = e, p1t = stamp,
			}
			if e == "R" then
				row.p1n = tonumber(fields.p1n)
				row.p1k = tonumber(fields.p1k)
			else
				row.p1p, row.p1s = target, spec
				if e == "A" then row.p1d = delta end
			end
			table.insert(loots, 1, row)
			CommDKP:Index_NoteInsert(loots, row, 1)
			CommDKP.Sync:SendData("CommDKPLootDist", row)
			committed = true
			CommDKP:LootHistory_Reset()
			CommDKP:LootHistory_Update((core.L or {})["NOFILTER"])
		end,
	})
	if committed then return true, "done" end
	if result == "asking" then return true, "asking" end
	return false, result or "refused"
end

-- Chat helpers (§8.7, §8.8) -----------------------------------------------------------------------

function P1.Chat(s)
	if type(s) ~= "string" then return s end
	return (s:gsub("|", "||"))
end

-- Holder lines for Post +1s. Pure. `head` is a format with (team, i, total) (PLUS1_POST_HEAD).
function P1.PostLines(teamKey, trackOS, state, head)
	state = state or P1.State(teamKey)
	local L = CommDKP.L or core.L or {}
	head = head or L["PLUS1_POST_HEAD"] or "+1s for %s (%d/%d): "
	local team = P1.TeamName(teamKey)
	local rows = {}
	for _, k in ipairs(state.holders or {}) do
		local ms, os = state.ms[k] or 0, state.os[k] or 0
		if not trackOS then os = 0 end
		if ms + os > 0 then rows[#rows + 1] = { name = state.names[k] or k, ms = ms, os = os, key = k } end
	end
	tsort(rows, function(a, b)
		local ta, tb = a.ms + a.os, b.ms + b.os
		if ta ~= tb then return ta > tb end
		return a.name:lower() < b.name:lower()
	end)
	local entries = {}
	for _, r in ipairs(rows) do
		local t
		if r.ms > 0 and r.os > 0 then t = ("%s MS +%d, OS +%d"):format(r.name, r.ms, r.os)
		elseif r.ms > 0 then t = ("%s MS +%d"):format(r.name, r.ms)
		else t = ("%s OS +%d"):format(r.name, r.os) end
		entries[#entries + 1] = t
	end
	if #entries == 0 then return {} end
	-- Greedy split: every escaped line (head + body) stays within the budget. Head carries i/total,
	-- so pack with a worst-case head first, then render the real one.
	local worst = P1.Chat(head:format(team, 99, 99))
	local groups, cur, curLen = {}, {}, #worst
	for _, e in ipairs(entries) do
		local add = #P1.Chat(e) + (#cur > 0 and 4 or 0)  -- " | " escapes to " || "
		if #cur > 0 and curLen + add > P1.LIMIT then
			groups[#groups + 1] = cur; cur, curLen = {}, #worst; add = #P1.Chat(e)
		end
		cur[#cur + 1] = e; curLen = curLen + add
	end
	groups[#groups + 1] = cur
	local lines = {}
	for i, g in ipairs(groups) do
		lines[i] = P1.Chat(head:format(team, i, #groups) .. tconcat(g, " | "))
	end
	return lines
end

-- New-raid prompt rule (§8.9). Pure. snooze = Plus1Snooze table; shown = session set keyed "<key>|<lastT>".
function P1.ShouldPrompt(teamKey, now, snooze, shown, state)
	state = state or P1.State(teamKey)
	if #state.holders == 0 or not state.lastT then return false end
	if (tonumber(now) or 0) - state.lastT < P1.GAP then return false end
	if type(snooze) == "table" and snooze[teamKey] == state.lastT then return false end
	if type(shown) == "table" and shown[teamKey .. "|" .. tostring(state.lastT)] then return false end
	return true
end
