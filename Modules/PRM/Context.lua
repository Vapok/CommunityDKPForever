--[[
	PRM context model and SavedVariables router (AD-37 §3).
	Loaded directly after Core.lua. Nothing here changes Guild Mode: init.lua only calls the router
	while PRM.routing is true, i.e. while the execution context is a PRM team.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.PRM = CommDKP.PRM or {}
local PRM = CommDKP.PRM

local function Frozen(ctx)
	return setmetatable(ctx, { __newindex = function() error("PRM context objects are read-only", 2) end })
end

------------------------------------------------
-- AD-37.3.1: context objects
------------------------------------------------
PRM.GM_CTX = Frozen({ mode = "GM" })
PRM._ctxCache = {}

-- Interned: the same teamId always yields the same table. nil for an invalid teamId.
function PRM:TeamContext(teamId)
	local validate = self.Store and self.Store.IsValidTeamId
	if validate then
		if not validate(teamId) then return nil end
	elseif type(teamId) ~= "string" or teamId == "" then
		return nil
	end
	local ctx = self._ctxCache[teamId]
	if not ctx then
		ctx = Frozen({ mode = "PRM", teamId = teamId })
		self._ctxCache[teamId] = ctx
	end
	return ctx
end

function PRM:IsPRMContext(ctx)
	ctx = ctx or self:GetExecContext()
	return ctx ~= nil and ctx.mode == "PRM"
end

function PRM:SameContext(a, b)
	if a == b then return true end
	if not a or not b or a.mode ~= b.mode then return false end
	return a.mode == "GM" or (a.mode == "PRM" and a.teamId == b.teamId)
end

------------------------------------------------
-- AD-37.3.2: active context (what the user views) vs execution context (what the running code uses)
------------------------------------------------
PRM._active = PRM.GM_CTX
PRM._stack = {}          -- WithContext frames; frame.ctx is the context of that scope
PRM.routing = false      -- fast field: true only while the execution context is PRM
core.UISuppressed = false

function PRM:GetActiveContext()
	return self._active
end

function PRM:GetExecContext()
	local frame = self._stack[#self._stack]
	if frame then return frame.ctx end
	return self:GetActiveContext()
end

function PRM:IsUIActiveContext()
	return self:SameContext(self:GetExecContext(), self:GetActiveContext())
end

function PRM:InPRMExec()
	return self.routing == true
end

------------------------------------------------
-- AD-37.3.3: GetTable/SetTable router
------------------------------------------------
PRM.SV_NAMES = { DKPTable="CommDKP_DKPTable", DKPHistory="CommDKP_DKPHistory", Loot="CommDKP_Loot",
	MinBids="CommDKP_MinBids", MaxBids="CommDKP_MaxBids", Standby="CommDKP_Standby", Archive="CommDKP_Archive",
	Profiles="CommDKP_Profiles", Whitelist="CommDKP_Whitelist", DB="CommDKP_DB" }
PRM.TEAM_MAT = { "DKPTable","DKPHistory","Loot","Standby","Archive","MinBids","MaxBids","Profiles" }

PRM.PASS = {}            -- "not routed": the caller falls through to the Guild Mode body

-- Short name of a SavedVariables table, by identity. Globals are read at call time because they get reassigned.
function PRM:SVNameOf(t)
	if t == nil then return nil end
	for name, global in pairs(self.SV_NAMES) do
		if _G[global] == t then return name end
	end
	return nil
end

function PRM:ResolveTeam(teamId)
	return self.Store and self.Store.GetTeam and self.Store:GetTeam(teamId) or nil
end

local function TeamIndex(teamIndex)
	if teamIndex == nil then return "0" end
	return tostring(teamIndex)
end

function PRM:RouteGet(dbTable, hasTeams, teamIndex)
	local name = self:SVNameOf(dbTable)
	if not name then return self.PASS end

	local ctx = self:GetExecContext()
	local team = self:ResolveTeam(ctx.teamId)
	if not team then
		self:Trace("route: no team")
		return {}
	end

	if name == "DB" then return team.db end
	if name == "Whitelist" then return {} end          -- Guild Mode concept; never persisted for a team
	if not hasTeams then return team.mat[name] end

	local idx = TeamIndex(teamIndex)
	if idx ~= "0" then
		self:Trace("route: %s has no team index %s", name, idx)
		return {}
	end
	local bucket = team.mat[name]
	if bucket["0"] == nil then bucket["0"] = {} end
	return bucket["0"]
end

function PRM:RouteSet(dbTable, hasTeams, value, teamIndex)
	local name = self:SVNameOf(dbTable)
	if not name then return self.PASS end

	local ctx = self:GetExecContext()
	local team = self:ResolveTeam(ctx.teamId)
	if not team then
		self:Trace("route: no team")
		return
	end

	if name == "DB" then
		team.db = value
		if self.Store and self.Store.AttachDefaultsProxy then self.Store:AttachDefaultsProxy(team) end
	elseif name == "Whitelist" then
		return
	elseif not hasTeams then
		team.mat[name] = value
	else
		local idx = TeamIndex(teamIndex)
		if idx ~= "0" then
			self:Trace("route: %s has no team index %s", name, idx)
			return
		end
		team.mat[name]["0"] = value
	end
end

------------------------------------------------
-- AD-37.3.4 / 3.5
------------------------------------------------
-- The Guild Mode core.DB reference, bound once by OnInitialize.
function PRM:BindGMDB(db)
	core.GMDB = db
end

function PRM:Trace(fmt, ...)
	if CommDKP.CommTrace then CommDKP:CommTrace(fmt, ...) end
end
