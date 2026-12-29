--[[
	Guild Guest Pass, live raid bridge around the Master Looter (AD-91 §7.6, §7.7, CDKP-091 chunk 91-26):
	HostLive:Classify for the bidder entry points, the NAC refusal of an ended Guest Pass, the in-raid DLT balance
	updates (officer sends, guest applies) and the once-per-raid capability lines in both directions. Capability is whether the other side answers the
	CDKPF-Guest protocol, never a build number. Everything here is session state; the lines are advice only.
	Loads after Guest.Live. Loot Drops loads later, so it is hooked at login.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local PRM = CommDKP.PRM
local GS = CommDKP.GuildSync
local Guest = CommDKP.Guest
local Pass, Store, Wire, Snap, Serve, Pull, Live =
	Guest.Pass, Guest.Store, Guest.Wire, Guest.Snap, Guest.Serve, Guest.Pull, Guest.Live

Guest.HostLive = Guest.HostLive or {}
local Host = Guest.HostLive

Host.TICK = 1                      -- DLT debounce
Host.MAX_ROWS = 10                 -- more pending rows than this: the roster row only, the next pull brings the rest
Host.ANSWER_WAIT = 8
Host.RETRY_WAIT = 20
Host.NO_HI_WAIT = 60

local contact = {}                 -- officer: [lower(guest)] = a HI arrived this raid
local waiting = {}                 -- officer: [lower(guest)] = a 60 s check is running
local probes = {}                  -- guest: [lower(officer)] = an unanswered first HI
local outstanding = {}             -- guest: [lower(officer)] = a HI has no reply yet
local answered = {}                -- guest: [lower(officer)] = replied this raid
local said = {}                    -- [line key] = printed this raid
local hosting = false              -- this officer opened an auction or loot window this raid
local base, ticker                 -- DLT: rows already seen, and the 1 s ticker
local seenSeq, dirty, seq = nil, false, 0
local auctionItem = 0              -- officer: item id of the last BidInfo, for NAC

local function InGroup(name)
	return name ~= nil and IsInGroup and IsInGroup() and CommDKP:IsPlayerInGroup(name) == true
end

local function Officer()
	return core.Initialized and core.IsOfficer == true and Pass:Ready() == true
end

local function After(delay, fn)
	C_Timer.After(delay, function()
		local ok, err = pcall(fn)
		if not ok then geterrorhandler()(err) end
	end)
end

local function Once(key, line, name)
	if said[key] then return end
	said[key] = true
	CommDKP:Print(line:format(name))
end

------------------------------------------------
-- §7.6 classification
------------------------------------------------
local classify = GS.GM(function(name, idx)
	-- an unread roster counts as member: nobody is refused on missing data
	if CommDKP:IsGuildMember(name) ~= false then return "member" end
	idx = tostring(idx or CommDKP:GetCurrentTeamIndex())
	if Pass:Refused(idx, name) then return "ended" end
	local p = Pass:Get(idx, name)
	if p and p.st == "ACT" then return "guest" end
	return "none"
end)

-- "member" | "guest" | "ended" | "none" for a bidder of a Guild Mode auction. A team auction has no guests.
function Host:Classify(name, idx)
	if type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return "none" end
	if PRM:IsPRMContext(PRM:GetExecContext()) then return "none" end
	return classify(name, idx)
end

------------------------------------------------
-- DLT, officer side
------------------------------------------------
local function CurrentIdx() return tostring(CommDKP:GetCurrentTeamIndex()) end

local function GuestsInGroup(idx)
	local out = {}
	for _, r in ipairs(Pass:List(idx)) do
		if r.st == "ACT" and InGroup(r.n) then out[#out + 1] = r.n end
	end
	return out
end

local function Table(which, idx)
	local t = CommDKP:GetTable(which, true, idx)
	return type(t) == "table" and t or {}
end

-- The projected rows with an index not in `seen`, newest first as stored; marks them seen.
local function NewRows(kind, list, seen)
	local out = {}
	for _, row in ipairs(list) do
		local id = type(row) == "table" and row.index
		if type(id) == "string" and not seen[id] then
			seen[id] = true
			local copy = Snap.CopyRow(kind, row)
			if copy then out[#out + 1] = copy end
		end
	end
	return out
end

local function Baseline(idx)
	base = { idx = idx, L = {}, H = {} }
	NewRows("L", Table(CommDKP_Loot, idx), base.L)
	NewRows("H", Table(CommDKP_DKPHistory, idx), base.H)
end

-- The Master Looter sends; without one, the group leader or the officer who is running the windows.
local function Sends()
	local unit = CommDKP:GetMasterLooterUnit(IsInRaid())
	if unit then return UnitIsUnit(unit, "player") end
	return hosting or (UnitIsGroupLeader ~= nil and UnitIsGroupLeader("player") == true)
end

local flush = GS.GM(function()
	if not Officer() then return end
	local idx = CurrentIdx()
	if not base or base.idx ~= idx then return Baseline(idx) end
	local l = NewRows("L", Table(CommDKP_Loot, idx), base.L)
	local h = NewRows("H", Table(CommDKP_DKPHistory, idx), base.H)
	if not Sends() then return end
	local guests = GuestsInGroup(idx)
	if #guests == 0 then return end
	if #l + #h > Host.MAX_ROWS then l, h = {}, {} end

	local own = {}
	for _, row in ipairs(Table(CommDKP_DKPTable, idx)) do
		local n = type(row) == "table" and type(row.player) == "string" and PRM.Store.CanonicalName(row.player)
		if n then own[n:lower()] = row end
	end
	local st = GS.Journal:Get()
	local asL = st and tonumber(st.lamport) or 0
	local ctx = { gk = GS.Journal:Key(), idx = idx }
	for _, name in ipairs(guests) do
		local row = own[name:lower()]
		local r = row and Snap.CopyRow("R", row) or nil
		if r or #l > 0 or #h > 0 then
			seq = seq + 1
			Serve:Send(name, "DLT", { b = asL, seq = seq, r = r, l = #l > 0 and l or nil, h = #h > 0 and h or nil }, ctx)
		end
	end
end)

local function Tick()
	local now = GS.Adapter.writeSeq
	if now ~= seenSeq then
		seenSeq, dirty = now, true            -- still being written: wait for a quiet tick
		return
	end
	if dirty then
		dirty = false
		flush()
	end
end

local function Disarm()
	if ticker then ticker:Cancel() end
	ticker, base, dirty = nil, nil, false
end

local arm = GS.GM(function()
	if not (Officer() and IsInGroup and IsInGroup()) then return Disarm() end
	local idx = CurrentIdx()
	if #GuestsInGroup(idx) == 0 then return Disarm() end      -- a guild without guests does nothing
	if not base or base.idx ~= idx then Baseline(idx) end
	if not ticker then
		seenSeq = GS.Adapter.writeSeq
		ticker = C_Timer.NewTicker(Host.TICK, function()
			local ok, err = pcall(Tick)
			if not ok then geterrorhandler()(err) end
		end)
	end
end)

------------------------------------------------
-- DLT, guest side
------------------------------------------------
-- Adds the rows whose index is absent, keeping newest first. Returns the new list, or nil when nothing was new.
local function Insert(kind, list, rows)
	local have, out, added = {}, {}, false
	for i, row in ipairs(list or {}) do
		out[i] = row
		if row.index then have[row.index] = true end
	end
	for _, raw in ipairs(rows or {}) do
		local row = Snap.CopyRow(kind, raw)
		if row and row.index and not have[row.index] then
			local at = 1
			while out[at] and (out[at].date or 0) > row.date do at = at + 1 end
			table.insert(out, at, row)
			have[row.index], added = true, true
		end
	end
	while #out > Snap.HIST_CAP do table.remove(out) end
	return added and out or nil
end

local function Pinned(pass, sender)
	local n = PRM.Store.CanonicalName(sender)
	return n ~= nil and type(pass.pin) == "table" and pass.pin[n] == true
end

local function Apply(gid, rec, d)
	local mat, changed = rec.mat, false
	local r = d.r and Snap.CopyRow("R", d.r)
	if r and r.player and CommDKP:SamePlayer(r.player, CommDKP:GetPlayerName()) then
		local list, found = {}, false
		for i, row in ipairs(mat.DKPTable["0"] or {}) do
			local mine = not found and row.player and CommDKP:SamePlayer(row.player, r.player)
			list[i], found = mine and r or row, found or mine
		end
		if not found then list[#list + 1] = r end
		mat.DKPTable["0"], changed = list, true
	end
	for kind, part in pairs({ L = { "Loot", d.l }, H = { "DKPHistory", d.h } }) do
		local out = Insert(kind, mat[part[1]]["0"], part[2])
		if out then mat[part[1]]["0"], changed = out, true end
	end
	-- asOf and sums stay: the next pull reconciles these sections by checksum
	if not changed then return end
	CommDKP:Index_Touch(nil)
	PRM:RefreshTeamUI(gid)
end

local function OnDLT(env, sender)
	if Store.readOnly then return end
	for _, gid in ipairs(Store:ListHeld()) do
		local pass, rec = Store:Char().pass[gid], Store:GetTeam(gid)
		if rec.idx == env.t and env.gh == Wire.GuildHash(rec.gk) and Pinned(pass, sender) then
			-- only onto a complete copy that is not being swapped, and never a delta older than the copy
			if rec.asOf and Pull:State(gid) ~= "receiving" and env.d.b >= (rec.asL or 0) then Apply(gid, rec, env.d) end
			return
		end
	end
end

------------------------------------------------
-- §7.6 refusal
------------------------------------------------
-- True when NAC was sent. Only a guest heard on CDKPF-Guest this raid can read it; false = the caller whispers.
function Host:NotifyRefused(name, why)
	if type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return false end
	local full = PRM.Store.CanonicalName(name)
	if not (full and contact[full:lower()] and Officer()) then return false end
	local ctx = { gk = GS.Journal:Key(), idx = CurrentIdx() }
	return (Wire:Send(full, "NAC", { i = auctionItem, why = why }, ctx)) == true
end

-- A chat line only: removing a Guest Team is REV's job.
local function OnNAC(env, sender)
	if env.d.why ~= "ended" then return end
	for _, gid in ipairs(Store:ListHeld()) do
		local pass, rec = Store:Char().pass[gid], Store:GetTeam(gid)
		if rec.idx == env.t and env.gh == Wire.GuildHash(rec.gk) and Pinned(pass, sender) then
			CommDKP:Print(L["GUEST_REFUSED_ENDED"]:format(rec.meta.name, rec.guild))
			return
		end
	end
end

------------------------------------------------
-- §7.7 capability, guest to Master Looter
------------------------------------------------
local function MasterLooter()
	local unit = CommDKP:GetMasterLooterUnit(IsInRaid())
	return unit and CommDKP:GetUnitFullName(unit) or nil
end

local send = Wire.Send

local function Wait(p, delay, fn)
	After(delay, function()
		if probes[p.key] ~= p then return end
		if not InGroup(p.name) then probes[p.key] = nil return end
		if CommDKP:IsMessagingRestricted() then return Wait(p, delay, fn) end
		fn(p)
	end)
end

local function GiveUp(p)
	probes[p.key] = nil
	Once("ml:" .. p.key, L["GUEST_ML_OLD"], p.name)
end

local function Retry(p)
	send(Wire, p.name, "HI", p.d, p.ctx)
	Wait(p, Host.ANSWER_WAIT, GiveUp)
end

local function Probe(target, d, ctx)
	local name = PRM.Store.CanonicalName(target)
	if not name then return end
	local key = name:lower()
	outstanding[key] = true
	if probes[key] or answered[key] or said["ml:" .. key] or not InGroup(name) then return end
	local ml = MasterLooter()
	if ml and not CommDKP:SamePlayer(ml, name) then return end
	local p = { key = key, name = name, d = d, ctx = ctx }
	probes[key] = p
	Wait(p, Host.ANSWER_WAIT, function() Wait(p, Host.RETRY_WAIT, Retry) end)
end

function Wire:Send(target, k, d, ctx)
	local ok, why = send(self, target, k, d, ctx)
	if ok and k == "HI" then Probe(target, d, ctx) end
	if ok and k == "REV" then
		-- the guest may have wiped its pin and would ignore a NAC: whisper until it says HI again
		local full = PRM.Store.CanonicalName(target)
		if full then contact[full:lower()] = nil end
	end
	return ok, why
end

-- The held Guest Teams that pin this officer.
local function TeamsOf(name)
	local out = {}
	for _, gid in ipairs(Store:ListHeld()) do
		if Pinned(Store:Char().pass[gid], name) then out[#out + 1] = gid end
	end
	return out
end

local function Ask(name)
	for _, gid in ipairs(TeamsOf(name)) do Pull:Request(gid, "raid", name) end
end

-- Pull reports every HIA here. One with no HI behind it is the Master Looter's ping: answer it with a pull.
local noteHeard = Pull.NoteHeard
function Pull:NoteHeard(sender)
	local name = PRM.Store.CanonicalName(sender)
	if name then
		local key = name:lower()
		local reply = outstanding[key]
		probes[key], outstanding[key] = nil, nil
		if InGroup(name) then
			answered[key] = true
			if not reply then After(0, function() Ask(name) end) end
		end
	end
	return noteHeard(self, sender)
end

-- A Pass holder joining has Pull ask a Master Looter first.
local request = Pull.Request
function Pull:Request(gid, reason, officer)
	if reason == "raid" and not officer and Store:Held(gid) then
		local ml = MasterLooter()
		if ml and Pinned(Store:Char().pass[gid], ml) then officer = ml end
	end
	return request(self, gid, reason, officer)
end

-- the first live frame from a host officer
local handle = Live.Handle
function Live:Handle(prefix, obj, sender, distribution)
	local consumed = handle(self, prefix, obj, sender, distribution)
	if consumed then
		local name = PRM.Store.CanonicalName(sender)
		local key = name and name:lower()
		if key and not (answered[key] or outstanding[key] or said["ml:" .. key]) then Ask(name) end
	end
	return consumed
end

------------------------------------------------
-- §7.7 capability, Master Looter to guest
------------------------------------------------
Serve:OnContact(function(sender)
	contact[sender:lower()] = true
end)

local function Silent(name, key, mine, delay, fn)
	After(delay, function()
		if waiting[key] ~= mine then return end
		if contact[key] or not InGroup(name) then waiting[key] = nil return end
		if CommDKP:IsMessagingRestricted() then return Silent(name, key, mine, delay, fn) end
		fn()
	end)
end

local opened = GS.GM(function()
	if not (Officer() and IsInGroup and IsInGroup()) then return end
	hosting = true
	arm()
	local idx = CurrentIdx()
	local ctx = { gk = GS.Journal:Key(), idx = idx }
	for _, name in ipairs(GuestsInGroup(idx)) do
		local key = name:lower()
		if not (contact[key] or waiting[key] or said["guest:" .. key]) then
			local mine = {}
			waiting[key] = mine
			Silent(name, key, mine, Host.NO_HI_WAIT, function()
				Serve:Send(name, "HIA", { st = "ok", ver = 1 }, ctx)
				Silent(name, key, mine, Host.ANSWER_WAIT, function()
					waiting[key] = nil
					Once("guest:" .. key, L["GUEST_GUEST_OLD"], name)
				end)
			end)
		end
	end
end)

-- An auction or loot window this officer opened.
function Host:OnWindow() opened() end

-- Called by Sync:SendData (comm.lua) before it routes anything: a BidInfo sent outside a team context
function Host:OnSendData(prefix, data)
	if prefix == "CommDKPCommand" and type(data) == "string" and data:sub(1, 8) == "BidInfo#"
		and not PRM:IsPRMContext(PRM:GetExecContext()) then
		auctionItem = tonumber(data:match("|Hitem:(%d+)")) or 0
		local ok, err = pcall(opened)
		if not ok then geterrorhandler()(err) end
	end
end

local lootHooked = false
local function HookLoot()
	local announce = CommDKP.LootDrop and CommDKP.LootDrop.Announce
	if lootHooked or not (announce and announce.Produce) then return end
	lootHooked = true
	local produce = announce.Produce
	announce.Produce = function(...)
		local ok, err = pcall(opened)
		if not ok then geterrorhandler()(err) end
		return produce(...)
	end
end

------------------------------------------------
-- session
------------------------------------------------
-- forgets the raid: also what a /reload does
function Host:Reset()
	for _, t in ipairs({ contact, waiting, probes, outstanding, answered, said }) do
		for k in pairs(t) do t[k] = nil end
	end
	hosting = false
	Disarm()
end

Wire:On("DLT", OnDLT)
Wire:On("NAC", OnNAC)
Pass:Subscribe(function() arm() end)

if CreateFrame and not Host.frame then
	local f = CreateFrame("Frame")
	Host.frame = f
	f:RegisterEvent("PLAYER_LOGIN")
	f:RegisterEvent("PLAYER_ENTERING_WORLD")
	f:RegisterEvent("GROUP_ROSTER_UPDATE")
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGIN" then return HookLoot() end
		if not (IsInGroup and IsInGroup()) then return Host:Reset() end
		arm()
	end)
end
