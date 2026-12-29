--[[
	GuildSync TeamInfo (AD-77 §2.6, §2.7, §3, CDKP-073 chunk 77B): the per-guild-team raiding schedule.
	Data side of the TEAM_INFO op: read model (Get / ValueOf), authoring (Save), team list and names, the refresh
	notification (NoteChanged) and the Guild source for the WoW Calendar overlay (CollectGuild).
	The register is the store (D-77.3): __gsync[<guild>].lww["tinfo:<idx>"]. Nothing here writes core.DB or teams[idx].
	Loads right after Adapter.lua. Headless-loadable: no frame, no WoW API call at load. No chat / addon-message
	sends here (sends go through Engine:BroadcastOp, CommGate-wrapped). No peer-version gate anywhere (D-77.9).
--]]

local _, core = ...
local CommDKP = core.CommDKP
local GS = CommDKP.GuildSync
GS.TeamInfo = GS.TeamInfo or {}
local TI = GS.TeamInfo

local type, tostring, tonumber, pairs, ipairs = type, tostring, tonumber, pairs, ipairs
local sort = table.sort

local NOP = function() end

local function Slots(v)
	return type(v) == "table" and v or {}
end

-- Fresh slot tables sorted by (day, startMin); never aliases the input.
local function SortedCopy(slots)
	local out = {}
	for i, sl in ipairs(Slots(slots)) do
		out[i] = { day = sl.day, startMin = sl.startMin, durMin = sl.durMin, label = sl.label }
	end
	sort(out, function(p, q) return p.day < q.day or (p.day == q.day and p.startMin < q.startMin) end)
	return out
end

local function PRMTI()
	local PRM = CommDKP.PRM
	return PRM and PRM.TeamInfo
end

local function Teams()
	if not (IsInGuild and IsInGuild()) then return nil end
	local db = CommDKP:GetTable(CommDKP_DB, false)
	local t = type(db) == "table" and db.teams
	return type(t) == "table" and t or nil
end

local function TeamRow(idx)
	local t = Teams()
	return t ~= nil and type(t[idx]) == "table"
end

------------------------------------------------
-- §2.6 read model
------------------------------------------------
function TI.G(idx)
	return "tinfo:" .. tostring(idx)
end

-- The register value of a TEAM_INFO op (fresh tables, slots sorted).
function TI.ValueOf(op)
	local d = op.x.d
	return { slots = SortedCopy(d.sched), note = d.note, a = op.a, ts = op.ts }
end

-- TeamInfo.Get-compatible read-only view, or TeamInfo.EMPTY. Never creates the __gsync store.
function TI.Get(idx)
	local P = PRMTI()
	local EMPTY = P and P.EMPTY or {}
	local st = GS.Journal:Peek()
	local e = st and type(st.lww) == "table" and st.lww[TI.G(idx)]
	local v = type(e) == "table" and e.v
	if type(v) ~= "table" then return EMPTY end
	local view = { sched = { slots = v.slots, note = v.note, a = v.a, ts = v.ts, L = e.L, s = e.s } }
	if not (P and P.ValidBaseInfo and P.ValidBaseInfo(view)) then return EMPTY end
	return view
end

------------------------------------------------
-- §3 names and team list
------------------------------------------------
local function Plain(s)
	local W = CommDKP.Widgets
	if W and W.StripEscapes then return W.StripEscapes(s) end
	return (tostring(s or ""):gsub("|", ""))
end

function TI.TeamName(idx)
	local name
	local t = Teams()
	local row = t and t[tostring(idx)]
	if type(row) == "table" and type(row.name) == "string" then name = Plain(row.name) end
	if name == nil or name == "" then
		local L = core.L
		local fmt = (L and L["CTEAM_GSTRIP_UNNAMED"]) or "Team %s"
		name = fmt:format(tostring(idx))
	end
	return name
end

-- Sorted { idx, name } list for every table row of the current guild's teams.
function TI.Teams()
	local out = {}
	local t = Teams()
	if not t then return out end
	for idx, row in pairs(t) do
		if type(row) == "table" then out[#out + 1] = { idx = tostring(idx), name = TI.TeamName(idx) } end
	end
	sort(out, function(p, q)
		local a, b = tonumber(p.idx), tonumber(q.idx)
		if a and b and a ~= b then return a < b end
		return p.idx < q.idx
	end)
	return out
end

------------------------------------------------
-- §2.7 authoring
------------------------------------------------
-- fields = { sched = slots, note = clean }. done(ok, why) runs exactly once, synchronously. Returns true.
function TI:Save(idx, fields, done)
	done = done or NOP
	idx = tostring(idx)
	local PRM, J, A, E = CommDKP.PRM, GS.Journal, GS.Adapter, GS.Engine
	if PRM and PRM.routing then done(false, "routing"); return true end
	if not (IsInGuild and IsInGuild()) then done(false, "noguild"); return true end
	if core.IsOfficer ~= true then done(false, "role"); return true end
	if J.readOnly then done(false, "readonly"); return true end
	if not J:Ready() then done(false, "notready"); return true end
	local ok, key = A:CanPublishSettings("save")             -- AD-68 gate, non-printing variant (no build / peer gate)
	if not ok then done(false, key == "GSYNC_PUB_NOTOFFICER" and "role" or "notready"); return true end
	if type(fields) ~= "table" or fields.motd ~= nil or fields.sched == nil then done(false, "info_keys"); return true end
	local P = PRMTI()
	local why
	if P then why = P.CheckPayload(fields) else why = "info_keys" end
	if why then done(false, why); return true end
	if not TeamRow(idx) then done(false, "no_team"); return true end
	local x = { ct = idx, tt = idx, d = { sched = SortedCopy(fields.sched), note = fields.note } }
	local op, whyA, text = J:Author("TEAM_INFO", idx, x, { hlc = true })
	if not op then done(false, whyA or "author"); return true end
	J:SetLWW(TI.G(idx), op, TI.ValueOf(op))
	A.writeSeq = (A.writeSeq or 0) + 1
	if E and E.BroadcastOp then E:BroadcastOp(op, text) end
	if E and E.ScheduleHead then E:ScheduleHead("authored") end
	TI:NoteChanged()
	done(true)
	return true
end

------------------------------------------------
-- AD-86 §3.2: Loot Council membership (read model + authoring). The "lcm:<idx>:<name>" registers are the store.
------------------------------------------------
local lcRev = 0                                                -- bumped by NoteChanged
local councilCache = {}                                        -- [idx] = { rev, lww, list }

-- Sorted promoted names (on == true). The list is cached and shared: callers must not modify it.
-- Never creates the __gsync store.
function TI.CouncilList(idx)
	idx = tostring(idx)
	local st = GS.Journal:Peek()
	local lww = st and type(st.lww) == "table" and st.lww or nil
	local hit = councilCache[idx]
	if hit and hit.rev == lcRev and hit.lww == lww then return hit.list end
	local list = {}
	if lww then
		local prefix = "lcm:" .. idx .. ":"
		for g, e in pairs(lww) do
			if type(g) == "string" and g:sub(1, #prefix) == prefix then
				local v = type(e) == "table" and e.v
				if type(v) == "table" and v.on == true and type(v.n) == "string" then list[#list + 1] = v.n end
			end
		end
		sort(list)
	end
	councilCache[idx] = { rev = lcRev, lww = lww, list = list }
	return list
end
TI.Council = TI.CouncilList                                    -- the AD-86 §3.2 name

local function CouncilRecord(idx, name)
	local st = GS.Journal:Peek()
	local e = st and type(st.lww) == "table" and st.lww[GS.Adapter.CouncilGroup(idx, name)]
	local v = type(e) == "table" and e.v
	return type(v) == "table" and v or nil
end

local function Canonical(name)
	local Store = CommDKP.PRM and CommDKP.PRM.Store
	return Store and Store.CanonicalName(name) or nil
end

-- AD-91 §7.2 (BR-91.22): a record only counts while the name is on the guild roster (unloaded roster = no).
function TI.IsPromoted(idx, name)
	local n = Canonical(name)
	local rec = n and CouncilRecord(idx, n)
	return rec ~= nil and rec.on == true and CommDKP:IsGuildMember(n) == true
end

-- The guild team's roster row for name (case-insensitive fallback), or nil.
function TI.RosterRow(idx, name)
	local n = Canonical(name)
	if not n then return nil end
	local rows = CommDKP:GetGMTeamBucket(CommDKP_DKPTable, tostring(idx))
	if not rows then return nil end
	return CommDKP:Index_FindPlayer(rows, n) or CommDKP:Index_FindRowCI(rows, "player", n)
end

-- done(ok, why) runs exactly once, synchronously. Returns true. Promote needs the name on the team roster; demote
-- also accepts an existing record, so a member who left the roster can still be removed. Promote also needs a guild
-- member (AD-91 §7.2: "guest", or "notready" while the roster is loading); demote never does.
function TI:SetCouncil(idx, name, on, done)
	done = done or NOP
	idx = tostring(idx)
	if type(on) ~= "boolean" then done(false, "lc"); return true end
	if not (IsInGuild and IsInGuild()) then done(false, "noguild"); return true end
	if core.IsOfficer ~= true then done(false, "role"); return true end
	if not TeamRow(idx) then done(false, "no_team"); return true end
	local row = TI.RosterRow(idx, name)
	local canon = Canonical(row and row.player or name)
	local rec = not on and canon and CouncilRecord(idx, canon)
	if not (canon and (row or rec)) then done(false, "roster"); return true end
	if rec then canon = rec.n or canon end
	if on then
		local member = CommDKP:IsGuildMember(canon)
		if member == nil then done(false, "notready"); return true end
		if not member then
			local L = core.L
			CommDKP:Print(((L and L["GUEST_IS_GUEST"]) or "%s is a guest. <%s> members only.")
				:format(Plain(canon), Plain(GetGuildInfo("player") or "")))
			done(false, "guest")
			return true
		end
	end
	local ok, why = GS.Adapter:AuthorCouncil(idx, canon, on)
	done(ok == true, why)
	return true
end

------------------------------------------------
-- §3 refresh notification (coalesced: one per frame)
------------------------------------------------
local queued = false
local function Flush()
	queued = false
	local CO = CommDKP.PRM and CommDKP.PRM.CalendarOverlay
	if CO and CO.Refresh then pcall(CO.Refresh, CO) end
	local GT = CommDKP.GuildTeamOverview
	if GT and GT.Apply then pcall(GT.Apply, GT) end
end

function TI:NoteChanged()
	lcRev = lcRev + 1                                          -- before the coalesce: readers see it at once
	if queued then return end
	queued = true
	if C_Timer and C_Timer.After then
		C_Timer.After(0, Flush)
	else
		Flush()
	end
end

------------------------------------------------
-- §4.2 Calendar source (current guild only, BR-73.6)
------------------------------------------------
function TI.CollectGuild(add)
	if not (IsInGuild and IsInGuild()) then return end
	for _, e in ipairs(TI.Teams()) do
		local sched = TI.Get(e.idx).sched
		if type(sched) == "table" and type(sched.slots) == "table" then
			for _, slot in ipairs(sched.slots) do
				add({ day = slot.day, startMin = slot.startMin, durMin = slot.durMin, label = slot.label,
					teamName = e.name, teamId = "g:" .. e.idx, isGuild = true })
			end
		end
	end
end

local CO = CommDKP.PRM and CommDKP.PRM.CalendarOverlay
if CO and CO.RegisterSource then CO.RegisterSource("guild", TI.CollectGuild) end
