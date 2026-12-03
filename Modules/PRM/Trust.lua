--[[
	PRM trust (AD-38 §8): the roles chain, op authorization with revocation cutoffs, the Creator's quarantine
	decisions, the officer-direct trust states and the award gate.
	team.roles.chain is the source of truth for roles: rv, creator, officers, cutoffs and decisions are replayed from
	it. Ops are classified on every rebuild, so the outcome does not depend on the order ops and roles arrive in.
	Loads before comm.lua: CommDKP.Sync is never referenced at load time.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM
PRM.Trust = PRM.Trust or {}
local Trust = PRM.Trust

local floor = math.floor

local MAX_NAME = 64
local MAX_INT = 4503599627370496                          -- 2^52
local HEARD_SECONDS = 600                                 -- §8.5: an officer HEAD, or any member message, stays fresh
local SYNC_SECONDS = 15                                   -- §8.5: a NEED or a "more" page means a transfer is running

local OFFICER_ROLES = { CO_LEADER = true, MASTER_LOOTER = true }

-- The fields of each rop kind beyond the common ones. CLAIM is v1.2 and therefore unknown here.
local ROP_FIELDS = {
	GRANT = { "who", "role" },
	REVOKE = { "who", "cutoff" },
	TRANSFER = { "to", "oldCreatorBecomes" },
	DISSOLVE = {},
	QACCEPT = { "who", "upTo" },
	QREJECT = { "who", "upTo" },
}
local COMMON_FIELDS = { "rv", "a", "p", "ts", "op", "h" }
local AUTHORABLE = { GRANT = "roles.edit", REVOKE = "roles.edit", TRANSFER = "team.transfer", DISSOLVE = "team.dissolve" }

------------------------------------------------
-- Small helpers
------------------------------------------------
local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v) == true
end

local function IsInt(v, min)
	return not IsSecret(v) and type(v) == "number" and v == floor(v) and v >= min and v <= MAX_INT
end

local function IsHash(v)
	return not IsSecret(v) and type(v) == "string" and #v == 16 and v:match("^%x+$") ~= nil
end

local function IsPlayer(v)
	return not IsSecret(v) and type(v) == "string" and #v <= MAX_NAME and PRM.Store.CanonicalName(v) == v
		and PRM.Store.IsFullName(v)
end

local FIELD_OK = {
	who = IsPlayer,
	to = IsPlayer,
	role = function(v) return OFFICER_ROLES[v] == true end,
	oldCreatorBecomes = function(v) return OFFICER_ROLES[v] == true or v == "RAIDER" end,
	cutoff = function(v) return IsInt(v, 0) end,
	upTo = function(v) return IsInt(v, 1) end,
}

local function CopyMap(t)
	local out = {}
	for k, v in pairs(t) do out[k] = v end
	return out
end

------------------------------------------------
-- AD-38 §8.1: roles chain operations
------------------------------------------------
function Trust:HashRop(teamId, rop)
	local body = PRM.Wire.StripLocal(rop)
	body.h = nil
	local H = PRM.Hash
	return H.H64(teamId .. "|R|" .. H.CanonicalEncode(body))
end

-- A private copy of rop holding exactly its hashed fields and h, or nil + why. Position in the chain is not checked.
local function ReadRop(teamId, rop)
	if IsSecret(rop) or type(rop) ~= "table" then return nil, "rop" end
	local kind = rop.op
	if IsSecret(kind) or type(kind) ~= "string" or not rawget(ROP_FIELDS, kind) then return nil, "kind" end
	if not IsInt(rop.rv, 2) then return nil, "rv" end
	if not IsPlayer(rop.a) then return nil, "author" end
	if not IsInt(rop.ts, 0) then return nil, "ts" end
	if not IsHash(rop.p) or not IsHash(rop.h) then return nil, "hash" end
	local out, allowed = {}, {}
	for _, name in ipairs(COMMON_FIELDS) do
		out[name], allowed[name] = rop[name], true
	end
	for _, name in ipairs(ROP_FIELDS[kind]) do
		if not FIELD_OK[name](rop[name]) then return nil, name end
		out[name], allowed[name] = rop[name], true
	end
	for k in pairs(rop) do
		if not allowed[k] and not (type(k) == "string" and k:sub(1, 1) == "_") then return nil, "extra_field" end
	end
	local hashed, h = pcall(Trust.HashRop, Trust, teamId, out)
	if not hashed or h ~= out.h then return nil, "hash" end
	return out
end

-- Does rop follow the chain state at rv - 1?
local function Follows(state, rop)
	if state.dissolvedRv or rop.a ~= state.creator or rop.p ~= state.h then return false end
	if (rop.op == "GRANT" or rop.op == "REVOKE") and rop.who == state.creator then return false end
	if rop.op == "TRANSFER" and rop.to == state.creator then return false end
	return true
end

-- A role given back ends every revocation still open: ops written from this version on are no longer held. An
-- earlier regrant is kept, so a later role change never holds back what was already accepted.
local function Reinstate(cutoffs, who, rv)
	local c = cutoffs[who]
	if not c then return end
	for _, window in ipairs(c.prior or {}) do
		window.regrantRv = window.regrantRv or rv
	end
	c.regrantRv = c.regrantRv or rv
end

local APPLY = {
	GRANT = function(state, rop)
		state.officers[rop.who] = rop.role
		Reinstate(state.cutoffs, rop.who, rop.rv)
	end,
	REVOKE = function(state, rop)
		state.officers[rop.who] = nil
		-- earlier revocations stay in force: a later, higher cutoff must not release what they hold back
		local old, prior = state.cutoffs[rop.who], nil
		if old then
			prior = old.prior or {}
			prior[#prior + 1] = { rv = old.rv, s = old.s, regrantRv = old.regrantRv }
		end
		state.cutoffs[rop.who] = { rv = rop.rv, s = rop.cutoff, prior = prior }
	end,
	TRANSFER = function(state, rop)
		local old = state.creator
		state.officers[old] = rop.oldCreatorBecomes ~= "RAIDER" and rop.oldCreatorBecomes or nil
		state.creator = rop.to
		state.officers[rop.to] = nil
		Reinstate(state.cutoffs, rop.to, rop.rv)
		if rop.oldCreatorBecomes ~= "RAIDER" then Reinstate(state.cutoffs, old, rop.rv) end
	end,
	DISSOLVE = function(state, rop)
		state.dissolvedRv = rop.rv
	end,
}

-- One decision per QACCEPT / QREJECT, oldest first: a later one never overturns what an earlier one settled.
local function Decide(state, rop)
	local list = state.decisions[rop.who] or {}
	state.decisions[rop.who] = list
	list[#list + 1] = { rv = rop.rv, upTo = rop.upTo, accept = rop.op == "QACCEPT" }
end
APPLY.QACCEPT = Decide
APPLY.QREJECT = Decide

local function Snap(state)
	return { roles = { creator = state.creator, officers = CopyMap(state.officers) }, h = state.h,
		dissolvedRv = state.dissolvedRv }
end

-- Genesis plus the contiguous valid chain. Reads the team only. snaps[rv] is the state after version rv.
local function Replay(team)
	local state = { rv = 1, creator = team.meta.founder, officers = {}, cutoffs = {}, decisions = {},
		h = PRM.Hash.ZERO }
	local snaps = { Snap(state) }
	local chain = team.roles.chain or {}
	while true do
		local stored = chain[state.rv + 1]
		local rop = stored and ReadRop(team.meta.id, stored)
		if not (rop and rop.rv == state.rv + 1 and Follows(state, rop)) then break end
		state.rv, state.h = rop.rv, rop.h
		APPLY[rop.op](state, rop)
		snaps[state.rv] = Snap(state)
	end
	return state, snaps
end

local cache = setmetatable({}, { __mode = "k" })          -- [team] = { chain, rv, snaps } (session only)

local function Remember(team, snaps)
	local entry = { chain = team.roles.chain, rv = team.roles.rv, snaps = snaps }
	cache[team] = entry
	return entry
end

-- A team-shaped view { roles = { creator, officers } } of version rv, or nil if the chain does not reach it.
function Trust:Snapshot(team, rv)
	if type(team) ~= "table" or type(team.meta) ~= "table" or type(team.roles) ~= "table" then return nil end
	local entry = cache[team]
	if not entry or entry.chain ~= team.roles.chain or entry.rv ~= team.roles.rv then
		local _, snaps = Replay(team)                          -- after a reload nothing has been replayed yet
		entry = Remember(team, snaps)
	end
	return entry.snaps[rv]
end

-- My officer flag follows the new roles when the team whose roles changed is the one being worked in.
local function RefreshMyRole(teamId)
	local ctx = PRM:TeamContext(teamId)
	if not (ctx and PRM.routing and PRM:SameContext(ctx, PRM:GetExecContext())) then return end
	local was = core.IsOfficer
	core.IsOfficer = PRM:DeriveIsOfficer(ctx)
	if was ~= core.IsOfficer and #PRM._stack == 0 and CommDKP.RefreshRoleGatedUI then
		xpcall(function() CommDKP:RefreshRoleGatedUI() end, geterrorhandler())
	end
end

-- Replays the chain into team.roles (and meta.state), then rebuilds the tables: classification depends on roles.
function Trust:RebuildRoles(team)
	if PRM.Store.readOnly then return false, "readonly" end
	if type(team) ~= "table" or type(team.meta) ~= "table" or type(team.roles) ~= "table" then return false, "no_team" end
	local state, snaps = Replay(team)
	local roles = team.roles
	roles.chain = roles.chain or {}
	roles.rv, roles.creator, roles.officers = state.rv, state.creator, state.officers
	roles.cutoffs, roles.decisions = state.cutoffs, state.decisions
	if state.dissolvedRv then
		team.meta.state, team.meta.dissolvedRv = "dissolved", state.dissolvedRv
	elseif team.meta.dissolvedRv then                        -- the dissolve lost a fork
		team.meta.state, team.meta.dissolvedRv = "active", nil
	end
	Remember(team, snaps)
	RefreshMyRole(team.meta.id)
	PRM.Ops:ScheduleMaterialize(team.meta.id)
	return true
end

-- Stores the rop in its slot unless a rop that fits the chain better is already there. true if stored.
local function Place(team, rop)
	local chain = team.roles.chain
	local _, snaps = Replay(team)
	local before = snaps[rop.rv - 1]
	local have = chain[rop.rv]
	if have and have.h == rop.h then return false end
	if before then
		local state = { creator = before.roles.creator, h = before.h, dissolvedRv = before.dissolvedRv }
		if not Follows(state, rop) then return false end
		have = have and ReadRop(team.meta.id, have)
		if have and not Follows(state, have) then have = nil end       -- left over from the losing side of a fork
	end
	if have then
		PRM:Trace("roles: two different changes for version %d, keeping the smaller hash", rop.rv)
		if not (rop.h < have.h) then return false end
	end
	chain[rop.rv] = rop
	return true
end

-- Merges roles chain entries into the team (own or received; who may deliver them is the caller's check).
-- Returns the number stored. A fork keeps the smaller h, so every node settles on the same chain.
function Trust:IngestRolesChain(team, rops)
	if PRM.Store.readOnly or type(rops) ~= "table" then return 0 end
	if type(team) ~= "table" or type(team.meta) ~= "table" or type(team.roles) ~= "table" then return 0 end
	local list = {}
	for _, raw in pairs(rops) do
		local rop, why = ReadRop(team.meta.id, raw)
		if rop then list[#list + 1] = rop else PRM:Trace("roles: entry refused (%s)", tostring(why)) end
	end
	table.sort(list, function(a, b)
		if a.rv ~= b.rv then return a.rv < b.rv end
		return a.h < b.h
	end)
	team.roles.chain = team.roles.chain or {}
	local stored = 0
	for _, rop in ipairs(list) do
		if Place(team, rop) then stored = stored + 1 end
	end
	if stored > 0 then self:RebuildRoles(team) end
	return stored
end

------------------------------------------------
-- AD-38 §8.3: op classification
------------------------------------------------
-- The oldest revocation that holds this op back, or nil.
local function HeldBy(c, op)
	local function Holds(w)
		return op.s > w.s and not (w.regrantRv and op.rv >= w.regrantRv)
	end
	for _, w in ipairs(c.prior or {}) do
		if Holds(w) then return w end
	end
	if Holds(c) then return c end
	return nil
end

-- "apply" | "quarantine" | "reject" | "wait_roles"
function Trust:Classify(team, op)
	local roles = team.roles
	if op.rv > roles.rv then return "wait_roles" end
	local action = PRM.Ops.ActionFor(op)
	if not action or not PRM.Roles.Allows(PRM.Roles.RoleAt(team, op.a, op.rv), action) then return "reject" end
	local c = roles.cutoffs and roles.cutoffs[op.a]
	local window = c and HeldBy(c, op)
	if not window then return "apply" end
	for _, d in ipairs(roles.decisions and roles.decisions[op.a] or {}) do
		if d.rv > window.rv and op.s <= d.upTo then
			return d.accept and "apply" or "reject"
		end
	end
	return "quarantine"
end

------------------------------------------------
-- AD-38 §8.4: authoring primitives
------------------------------------------------
local function Author(teamId, kind, action, fields)
	if PRM.Store.readOnly then return false, "readonly" end
	local team = PRM:ResolveTeam(teamId)
	local ctx = team and PRM:TeamContext(teamId)
	if not (ctx and type(team.roles) == "table") then return false, "no_team" end
	if not CommDKP:CanManage(action, nil, ctx) then return false, "role" end

	local rv = team.roles.rv
	local _, snaps = Replay(team)
	if not snaps[rv] or snaps[rv + 1] then return false, "chain" end          -- team.roles is not what the chain says
	local rop = { rv = rv + 1, a = PRM.Store.CanonicalName(CommDKP:GetPlayerName()), p = snaps[rv].h,
		ts = GetServerTime(), op = kind }
	for _, name in ipairs(ROP_FIELDS[kind]) do
		local v = fields[name]
		if name == "who" or name == "to" then v = PRM.Store.CanonicalName(v) end
		if not FIELD_OK[name](v) then return false, name end
		rop[name] = v
	end
	rop.h = Trust:HashRop(teamId, rop)
	if not Follows({ creator = snaps[rv].roles.creator, h = snaps[rv].h }, rop) then return false, "invalid" end

	team.roles.chain = team.roles.chain or {}
	team.roles.chain[rop.rv] = rop
	Trust:RebuildRoles(team)
	PRM.Wire:Send(teamId, "ROLES", { chain = { rop } })        -- no channel is fine: the chain is synced later
	return true
end

-- ok, why. kind: GRANT {who, role} | REVOKE {who} | TRANSFER {to, oldCreatorBecomes} | DISSOLVE
function Trust:AuthorRoles(teamId, kind, fields)
	local action = AUTHORABLE[kind or ""]
	if not action then return false, "kind" end
	fields = CopyMap(fields or {})
	if kind == "REVOKE" then
		local team = PRM:ResolveTeam(teamId)
		local who = PRM.Store.CanonicalName(fields.who)
		if not (team and type(team.roles) == "table") then return false, "no_team" end
		if not (who and team.roles.officers[who]) then return false, "not_officer" end
		-- the cutoff is the highest op of theirs we have seen, including any still waiting for a rebuild
		if PRM.Ops:IsPending(teamId) then PRM.Ops:MaterializeNow(teamId) end
		local seen = PRM.Ops:GetVV(teamId)[who]
		fields.cutoff = seen and seen.s or 0
	end
	return Author(teamId, kind, action, fields)
end

local function Settle(teamId, kind, who, upTo)
	local team = PRM:ResolveTeam(teamId)
	if not (team and type(team.roles) == "table") then return false, "no_team" end
	local c = PRM.Store.CanonicalName(who)
	if not (c and team.roles.cutoffs and team.roles.cutoffs[c]) then return false, "no_cutoff" end
	return Author(teamId, kind, "roles.edit", { who = c, upTo = upTo })
end

function Trust:ApproveQuarantined(teamId, who, upTo)
	return Settle(teamId, "QACCEPT", who, upTo)
end

function Trust:DiscardQuarantined(teamId, who, upTo)
	return Settle(teamId, "QREJECT", who, upTo)
end

------------------------------------------------
-- AD-38 §8.5: trust states
------------------------------------------------
Trust._rt = Trust._rt or {}          -- [teamId] = { heard, lastNeed, lastMore, lastHead } server times, session only

function Trust:Runtime(teamId)
	local rt = self._rt[teamId]
	if not rt then
		rt = {}
		self._rt[teamId] = rt
	end
	return rt
end

local function Within(at, now, seconds)
	return type(at) == "number" and now - at <= seconds
end

-- How far the freshest officer HEADs are ahead of us: missing ops plus missing roles versions.
local function Shortfall(teamId, team, now)
	local me = PRM.Store.CanonicalName(CommDKP:GetPlayerName())
	local ours, ahead, rolesAhead = nil, {}, 0
	for officer, head in pairs(team.attest or {}) do
		if officer ~= me and type(head) == "table" and Within(head.at, now, HEARD_SECONDS)
			and PRM.Roles.Allows(PRM.Roles.RoleOf(team, officer), "any.officer") then
			ours = ours or PRM.Ops:GetVV(teamId)
			for a, e in pairs(type(head.vv) == "table" and head.vv or {}) do
				local theirs = type(e) == "table" and type(e.s) == "number" and e.s or 0
				local diff = theirs - (ours[a] and ours[a].s or 0)
				if diff > (ahead[a] or 0) then ahead[a] = diff end
			end
			if type(head.rv) == "number" and head.rv - team.roles.rv > rolesAhead then
				rolesAhead = head.rv - team.roles.rv
			end
		end
	end
	local missing = rolesAhead
	for _, diff in pairs(ahead) do missing = missing + diff end
	return missing
end

-- "BEHIND" | "SYNCING" | "OFFLINE" | "CONFIRMED" (strictest first), { missing = N|nil, heardAt = ts|nil }
function Trust:State(teamId)
	local team = PRM:ResolveTeam(teamId)
	local rt = self._rt[teamId] or {}
	local info = { heardAt = rt.heard }
	if not (team and type(team.roles) == "table") then return "OFFLINE", info end
	local now = GetServerTime()
	local missing = Shortfall(teamId, team, now)
	if missing > 0 then
		info.missing = missing
		return "BEHIND", info
	end
	if Within(rt.lastNeed, now, SYNC_SECONDS) or Within(rt.lastMore, now, SYNC_SECONDS) or PRM.Ops:IsPending(teamId) then
		return "SYNCING", info
	end
	if not Within(rt.heard, now, HEARD_SECONDS) then return "OFFLINE", info end
	return "CONFIRMED", info
end

------------------------------------------------
-- AD-38 §9.5: receive side
------------------------------------------------
local MAX_HEAD_AUTHORS = 200
local ATTEST_KEEP_SECONDS = 14 * 24 * 3600

-- Is name a current officer (Creator included) of an active team?
function Trust:IsOfficerNow(team, name)
	if type(team) ~= "table" or type(team.meta) ~= "table" or team.meta.state ~= "active" then return false end
	return PRM.Roles.Allows(PRM.Roles.RoleOf(team, name), "any.officer")
end

-- A valid message for this team arrived from another member.
function Trust:NoteHeard(teamId, name)
	local c = PRM.Store.CanonicalName(name)
	if not c or c == PRM.Store.CanonicalName(CommDKP:GetPlayerName()) then return end
	self:Runtime(teamId).heard = GetServerTime()
end

-- Someone's envelope named a newer roles version. Only a hint of what to ask for: any sender can claim it, so the
-- trust state moves on officer HEADs alone (§8.5).
function Trust:NoteRolesBehind(teamId, rv)
	if not IsInt(rv, 1) then return end
	local rt = self:Runtime(teamId)
	if rv > (rt.rolesSeen or 0) then rt.rolesSeen = rv end
end

-- A page of a longer transfer arrived.
function Trust:NoteMorePage(teamId)
	self:Runtime(teamId).lastMore = GetServerTime()
end

-- A private copy of the well-formed entries of a received version vector.
local function ReadVV(vv)
	local out, count = {}, 0
	if IsSecret(vv) or type(vv) ~= "table" then return out end
	for a, e in pairs(vv) do
		if count >= MAX_HEAD_AUTHORS then break end
		if IsPlayer(a) and not IsSecret(e) and type(e) == "table" and IsInt(e.s, 0) then
			out[a] = { s = e.s, h = IsHash(e.h) and e.h or nil }
			count = count + 1
		end
	end
	return out
end

-- The version vector an officer reported themselves. true if kept as their attestation.
function Trust:OnDirectHead(team, from, vv, rv)
	if PRM.Store.readOnly or not self:IsOfficerNow(team, from) or not IsInt(rv, 1) then return false end
	local who = PRM.Store.CanonicalName(from)
	local now = GetServerTime()
	team.attest = team.attest or {}
	for officer, head in pairs(team.attest) do
		if type(head) ~= "table" or type(head.at) ~= "number" or now - head.at > ATTEST_KEEP_SECONDS then
			team.attest[officer] = nil
		end
	end
	team.attest[who] = { at = now, rv = rv, vv = ReadVV(vv) }
	self:Runtime(team.meta.id).lastHead = now
	return true
end

------------------------------------------------
-- AD-38 §8.6: award gate
------------------------------------------------
local acked = {}                     -- [teamId] = true: "offline" confirmed for this raid session

function PRM:AckAwardGate(teamId)
	if teamId ~= nil then acked[teamId] = true end
end

local function Gate(decision, reason, once, missing)
	return { decision = decision, reason = reason, oncePerSession = once == true, missing = missing }
end

local function HasOtherOfficer(team, me)
	if team.roles.creator ~= me then return true end
	for name in pairs(team.roles.officers) do
		if name ~= me then return true end
	end
	return false
end

-- May this action go ahead in ctx (nil: the execution context)? { decision = "ALLOW"|"CONFIRM"|"BLOCK", reason,
-- oncePerSession, missing }. Guild Mode is never gated; only those whose role allows the action are state-gated.
function PRM:AwardGate(ctx, action)
	ctx = ctx or self:GetExecContext()
	action = action or "dkp.adjust"
	if not self:IsPRMContext(ctx) then return Gate("ALLOW", "guild_mode") end

	local team = self:ResolveTeam(ctx.teamId)
	local key = self.Store:GetMyCharKey()
	local entry = key and self.Store:GetCharEntry(key)
	local membership = entry and entry.member and entry.member[ctx.teamId]
	if self.Store.readOnly or not (team and type(team.meta) == "table" and team.meta.state == "active")
		or not (membership and membership.state == "active") then
		return Gate("BLOCK", "read_only")
	end
	if not CommDKP:CanManage(action, nil, ctx) then return Gate("BLOCK", "role") end

	local state, info = Trust:State(ctx.teamId)
	if state == "BEHIND" then return Gate("CONFIRM", "behind", false, info and info.missing) end
	if state == "SYNCING" then return Gate("CONFIRM", "syncing") end
	if state == "OFFLINE" then
		if not HasOtherOfficer(team, self.Store.CanonicalName(CommDKP:GetPlayerName())) then return Gate("ALLOW", "solo") end
		if not acked[ctx.teamId] then return Gate("CONFIRM", "offline", true) end
		return Gate("ALLOW", "offline_acked")
	end
	return Gate("ALLOW", "confirmed")
end

-- Leaving the group ends the raid session, and with it the acknowledgement.
if CreateFrame then
	local sessionFrame = CreateFrame("Frame")
	sessionFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
	sessionFrame:SetScript("OnEvent", function()
		if not IsInGroup() then
			for teamId in pairs(acked) do acked[teamId] = nil end
		end
	end)
end
