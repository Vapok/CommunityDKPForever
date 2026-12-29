--[[
	Guild Guest Pass entry flows, officer side (AD-91 §6, CDKP-091 chunk 91-18): code requests, approve and decline,
	invites and their ack, accept, self-delete and retirement on joining the guild. Handles REQ, WDR, INVA, ACC, BYE.
	Pass.lua authors every record. Nothing here is saved; the ack wait is session only. A GRANT leaves only from a
	healthy officer, and a lost one is sent again when the guest retries or says HI with an older grant.
	Loads after Guest.Serve.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local GS = CommDKP.GuildSync
local Guest = CommDKP.Guest
local Pass, Wire, Serve = Guest.Pass, Guest.Wire, Guest.Serve

Guest.HostAccess = Guest.HostAccess or {}
local Host = Guest.HostAccess

Host.ACK_WAIT = 8
Host.HEARD_TTL = 600
Host.CODE_NAMES = 3                -- code, INV, GRANT
Host.VOUCH_NAMES = 10              -- REQA "wait"
Host.SWEEP_DELAY = 2

local awaiting = {}                -- [lower(name)] = an invite not yet acknowledged
local subscribers = {}

local function NOP() end

local function Full(name)
	local Store = CommDKP.PRM.Store
	local n = name and Store.CanonicalName(name)
	if n and Store.IsFullName(n) then return n end
	return nil
end

local function Me() return Full(CommDKP:GetPlayerName()) end

local function Officer()
	return core.Initialized and core.IsOfficer == true and Me() ~= nil and Pass:Ready() == true
end

-- This guild's Pass bucket, read only.
local function Bucket()
	local root = type(CommDKP_DB) == "table" and rawget(CommDKP_DB, "__gpass")
	local gk = GS.Journal:Key()
	local b = gk and type(root) == "table" and type(root.host) == "table" and root.host[gk]
	return type(b) == "table" and b or nil
end

local function MaxL()
	local b = Bucket()
	return b and b.maxL or 0
end

-- §5.3: healthy, and this officer has seen grant stamp g.
local function CanGrant(idx, g)
	return Pass:Healthy(idx) == true and MaxL() >= (g or 0)
end

local function HasRow(idx, name)
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true, idx)
	local want = name:lower()
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		local n = type(row) == "table" and Full(row.player)
		if n and n:lower() == want then return true end
	end
	return false
end

local function TeamName(idx) return GS.TeamInfo.TeamName(idx) end

local function Context(idx) return { gk = GS.Journal:Key(), idx = idx } end

local function OurGuild(env)
	local gk = GS.Journal:Key()
	return gk ~= nil and env.gh == Wire.GuildHash(gk)
end

-- fn(event, info). events: "undelivered" { name, idx, reason = "offline"|"noanswer" }, "answered" { name, idx, st }.
-- true from a handler means the outcome is on screen, so no chat line is needed.
function Host:Subscribe(fn) subscribers[#subscribers + 1] = fn end

local function Emit(event, info)
	local shown = false
	for _, fn in ipairs(subscribers) do
		local ok, result = pcall(fn, event, info)
		if not ok then geterrorhandler()(result) elseif result == true then shown = true end
	end
	return shown
end

------------------------------------------------
-- officer names
------------------------------------------------
-- Full names, this officer first, then online 2.1.0+ officers, at most `most`. With `all`, other officers fill the
-- rest (§13 91-17a); without it a peer must also have been heard within HEARD_TTL (§6).
local function Officers(most, all)
	local PS, peers = Guest.PassSync, GS.Engine.peers
	local me = Me()
	local able, rest = {}, {}
	for _, e in pairs(CommDKP:GuildRoster_Get().byName) do
		local n = Full(e.fullName)
		if n and n ~= me and CommDKP:ValidateSender(n) == true then
			local heard = peers[n] and GetTime() - (peers[n].at or 0) <= Host.HEARD_TTL
			local serves = PS:HasPass(n) and (all or heard) and CommDKP:IsGuildMemberOnline(n)
			local list = serves and able or rest
			list[#list + 1] = { n = n, ri = e.rankIndex or 99 }
		end
	end
	local out = { me }
	for _, list in ipairs({ able, all and rest or {} }) do
		table.sort(list, function(a, b)
			if a.ri ~= b.ri then return a.ri < b.ri end
			return a.n < b.n
		end)
		for _, o in ipairs(list) do
			if #out >= most then break end
			out[#out + 1] = o.n
		end
	end
	return out
end

local CodeText = GS.GM(function(idx)
	if not Officer() then return nil end
	local tok = Pass:Code(idx)
	if not tok then return nil end
	return "CDKPGUEST:" .. tok .. "@" .. table.concat(Officers(Host.CODE_NAMES), ",")
end)

-- "CDKPGUEST:XXXX-XXXX@Name1,Name2,Name3", or nil while this officer cannot hand one out.
function Host:CodeText(idx) return CodeText(idx) end

------------------------------------------------
-- sends
------------------------------------------------
local function Reply(name, k, d, ctx) return Serve:Send(name, k, d, ctx) end

-- The guest ignores it and asks the next officer; the request stays stored. No numeric `busy`: Pull backs off on it.
local function Defer(name, idx, st) Reply(name, "HIA", { st = st, ver = 1 }, Context(idx)) end

local function ReqReply(name, idx, r, st, off)
	local d = { r = r, st = st }
	if idx then
		d.team, d.guild = TeamName(idx), CommDKP:GetGuildName()
		d.gh, d.t = Wire.GuildHash(GS.Journal:Key()), idx
	end
	d.off = off
	Reply(name, "REQA", d, idx and Context(idx) or nil)
end

-- The roster row (0 DKP when new) and the GRANT for an ACT pass. true, or false + "state" | "unhealthy" | AddRow's.
local function Grant(idx, name)
	local p = Pass:Get(idx, name)
	if not (p and p.st == "ACT") then return false, "state" end
	if not CanGrant(idx, p.g) then return false, "unhealthy" end
	local had = HasRow(idx, p.n)
	local ok, why = Pass:AddRow(idx, p.n, p.cl)
	if not ok then return false, why end
	if not had then CommDKP:Print(L.GUEST_MSG_ADDED:format(p.n, TeamName(idx))) end
	Reply(p.n, "GRANT", { g = p.g, team = TeamName(idx), guild = CommDKP:GetGuildName(),
		off = Officers(Host.CODE_NAMES) }, Context(idx))
	return true
end

local function GrantOrDefer(idx, name)
	local ok, why = Grant(idx, name)
	if ok then return true end
	if why == "unhealthy" then Defer(name, idx, "unhealthy")
	elseif why == "notready" then Defer(name, idx, "busy") end
	return false, why
end

local function Joined(idx, name)
	local done
	Pass:RecordJoinedGuild(idx, name, function(ok) done = ok end)
	if done then awaiting[name:lower()] = nil end
	return done
end

------------------------------------------------
-- code requests
------------------------------------------------
local OnREQ = GS.GM(function(env, sender)
	if not Officer() or (env.gh ~= "" and not OurGuild(env)) then return end
	local d = env.d
	local idx = Pass:TeamOfCode(d.tok)
	if not idx then
		-- an officer who is behind may simply not have the code yet
		if Pass:Healthy() then ReqReply(sender, nil, d.r, "bad") end
		return
	end
	local prev = Pass:Request(idx, sender)
	local open = prev and prev.st == "REQ" and prev.g >= d.rt
	local ok, why
	Pass:RecordRequest(idx, sender, { g = d.rt, r = d.r, cl = d.cl, gn = d.gn }, function(a, b) ok, why = a, b end)
	if ok then
		if not open then CommDKP:Print(L.GUEST_MSG_REQUEST:format(sender, TeamName(idx))) end
		ReqReply(sender, idx, d.r, "wait", Officers(Host.VOUCH_NAMES, true))
	elseif why == "member" then
		ReqReply(sender, idx, d.r, "member")
	elseif why == "active" then
		GrantOrDefer(idx, sender)
	elseif why == "closed" then
		local q = Pass:Request(idx, sender)
		-- APP here means the Pass it approved is over
		if q and (q.st == "DEC" or q.st == "APP") then ReqReply(sender, idx, d.r, "dec") end
	elseif why == "full" or why == "notready" then
		Defer(sender, idx, "busy")
	end
end)

local OnWDR = GS.GM(function(env, sender)
	if not Officer() or (env.gh ~= "" and not OurGuild(env)) then return end
	local idx = Pass:TeamOfCode(env.d.tok)
	if idx then Pass:RecordWithdraw(idx, sender, env.d.rt) end
end)

-- The open request, or nil; a press that lost the race says who handled it.
local function OpenRequest(idx, name)
	local q = Pass:Request(idx, name)
	if q and q.st == "REQ" then return q end
	if q and (q.st == "APP" or q.st == "DEC") then CommDKP:Print(L.GUEST_MSG_HANDLED:format(q.n, q.a)) end
	return nil
end

local function Deferred()
	if CommDKP:IsMessagingRestricted() then CommDKP:Print(L.GUEST_MSG_DEFERRED) end
end

local approve = GS.GM(function(idx, name)
	if not Officer() then return false, "notready" end
	local q = OpenRequest(idx, name)
	if not q then return false, "state" end
	if not CanGrant(idx, q.g) then return false, "unhealthy" end
	local ok, why
	Pass:Approve(idx, q.n, function(a, b) ok, why = a, b end)
	if not ok then return false, why end
	CommDKP:Print(L.GUEST_MSG_APPROVED:format(q.n))
	-- the approval stands if this fails: the guest's next retry asks again
	local _, later = Grant(idx, q.n)
	Deferred()
	return true, later
end)

local decline = GS.GM(function(idx, name)
	if not Officer() then return false, "notready" end
	local q = OpenRequest(idx, name)
	if not q then return false, "state" end
	local ok, why
	Pass:Decline(idx, q.n, function(a, b) ok, why = a, b end)
	if not ok then return false, why end
	CommDKP:Print(L.GUEST_MSG_DECLINED:format(q.n))
	if q.r then ReqReply(q.n, tostring(idx), q.r, "dec") end
	return true
end)

------------------------------------------------
-- invites
------------------------------------------------
local function Undelivered(key, reason)
	local a = awaiting[key]
	if not a then return end
	awaiting[key] = nil
	if not Emit("undelivered", { name = a.name, idx = a.idx, reason = reason }) then
		local line = reason == "offline" and L.GUEST_UNDELIVERED_OFFLINE or L.GUEST_UNDELIVERED_NOANSWER
		CommDKP:Print(line:format(a.name))
	end
end

local function AwaitAck(key, a)
	C_Timer.After(Host.ACK_WAIT, function()
		if awaiting[key] ~= a then return end
		-- a deferred whisper has not left yet
		if CommDKP:IsMessagingRestricted() then return AwaitAck(key, a) end
		Undelivered(key, "noanswer")
	end)
end

local function SendInvite(idx, name)
	local p = Pass:Get(idx, name)
	if not p then return end
	local key = p.n:lower()
	local a = { name = p.n, idx = tostring(idx), g = p.g }
	awaiting[key] = a
	Reply(p.n, "INV", { g = p.g, team = TeamName(idx), guild = CommDKP:GetGuildName(),
		off = Officers(Host.CODE_NAMES) }, Context(a.idx))
	Deferred()
	AwaitAck(key, a)
end

-- Invite / Resend: Pass authors, then the INV leaves.
local function Inviting(method)
	return GS.GM(function(idx, name)
		if not Officer() then return false, "notready" end
		local ok, why
		Pass[method](Pass, idx, name, function(a, b) ok, why = a, b end)
		if not ok then return false, why end
		SendInvite(idx, name)
		return true
	end)
end

local invite, resend = Inviting("Invite"), Inviting("Resend")

local cancel = GS.GM(function(idx, name)
	if not Officer() then return false, "notready" end
	local ok, why
	Pass:Cancel(idx, name, function(a, b) ok, why = a, b end)
	if not ok then return false, why end
	local p = Pass:Get(idx, name)
	awaiting[p.n:lower()] = nil
	Reply(p.n, "CLOSED", { g = p.g }, Context(tostring(idx)))
	CommDKP:Print(L.GUEST_MSG_CANCELLED:format(p.n))
	return true
end)

local OnINVA = GS.GM(function(env, sender)
	if not Officer() or not OurGuild(env) then return end
	local key, d = sender:lower(), env.d
	local a = awaiting[key]
	if not (a and a.idx == env.t and a.g == d.g) then return end
	awaiting[key] = nil
	Emit("answered", { name = a.name, idx = a.idx, st = d.st })
	if d.st == "ok" then
		CommDKP:Print(L.GUEST_MSG_INVITED:format(a.name))
	elseif d.st == "member" then
		Joined(a.idx, a.name)
		CommDKP:Print(L.GUEST_INVITE_MEMBER:format(a.name, CommDKP:GetGuildName()))
	else
		CommDKP:Print(L.GUEST_INVITE_HAS_PASS:format(a.name))
	end
end)

local OnACC = GS.GM(function(env, sender)
	if not (core.Initialized and core.IsOfficer == true and OurGuild(env)) then return end
	local idx, g = env.t, env.d.g
	if not Officer() then return Defer(sender, idx, "busy") end
	local p = Pass:Get(idx, sender)
	-- an officer who has not seen this grant must not close it
	if not (p and p.g >= g and CanGrant(idx, g)) then return Defer(sender, idx, "unhealthy") end
	awaiting[sender:lower()] = nil
	local was, ok, why = p.st, nil, nil
	Pass:RecordAccept(idx, sender, g, env.d.cl, function(a, b) ok, why = a, b end)
	if ok then
		if was ~= "ACT" then CommDKP:Print(L.GUEST_MSG_ACCEPTED:format(p.n, TeamName(idx))) end
		GrantOrDefer(idx, sender)
	elseif why == "notready" then
		Defer(sender, idx, "busy")
	else
		if why == "member" then Joined(idx, sender) end
		Reply(sender, "CLOSED", { g = g }, Context(idx))
	end
end)

------------------------------------------------
-- self-delete
------------------------------------------------
local OnBYE = GS.GM(function(env, sender)
	if not Officer() or not OurGuild(env) then return end
	local idx, g = env.t, env.d.g
	local p = Pass:Get(idx, sender)
	-- no BYEA from an officer who is behind: the guest would stop telling the others
	if MaxL() < g or (p and (p.g < g or (p.g == g and p.st == "INV"))) or (not p and not Pass:Healthy(idx)) then return end
	local live = p ~= nil and p.st == "ACT" and p.g == g
	local ok
	Pass:RecordSelfDelete(idx, sender, g, function(a) ok = a end)
	if not ok then return end
	if live then CommDKP:Print(L.GUEST_MSG_SELF_DELETED:format(p.n, TeamName(idx))) end
	Reply(sender, "BYEA", { g = g }, Context(idx))
end)

------------------------------------------------
-- contact and roster
------------------------------------------------
-- A HI: the sender joined the guild, or holds an older grant than the live one (its GRANT was lost).
Serve:OnContact(function(sender, idx, g)
	if CommDKP:IsGuildMember(sender) == true then return Joined(idx, sender) end
	local p = Pass:Get(idx, sender)
	if p and p.st == "ACT" and g < p.g then Grant(idx, sender) end
end)

local sweep = GS.GM(function()
	if not Officer() then return end
	local b, found = Bucket(), {}
	for _, r in pairs(b and b.p or {}) do
		if (r.st == "INV" or r.st == "ACT") and CommDKP:IsGuildMember(r.n) == true then
			found[#found + 1] = { r.t, r.n }
		end
	end
	for _, f in ipairs(found) do Joined(f[1], f[2]) end
end)

-- Retires the Pass of every holder or invitee now on the guild roster.
function Host:SweepJoined() sweep() end

------------------------------------------------
-- public actions: done(ok, why) runs exactly once, synchronously
------------------------------------------------
local function Action(run)
	return function(_, idx, name, done)
		local ok, why = run(idx, name)
		;(done or NOP)(ok, why)
		return true
	end
end

Host.Approve = Action(approve)
Host.Decline = Action(decline)
Host.Invite = Action(invite)
Host.Resend = Action(resend)
Host.Cancel = Action(cancel)

-- forgets the session state, as a /reload does
function Host:Reset()
	for k in pairs(awaiting) do awaiting[k] = nil end
end

Wire:On("REQ", OnREQ)
Wire:On("WDR", OnWDR)
Wire:On("INVA", OnINVA)
Wire:On("ACC", OnACC)
Wire:On("BYE", OnBYE)

Wire:OnOffline(function(name)
	if type(name) == "string" then Undelivered(name:lower(), "offline") end
end)

if CreateFrame and not Host.frame then
	local queued = false
	local f = CreateFrame("Frame")
	Host.frame = f
	f:RegisterEvent("GUILD_ROSTER_UPDATE")
	f:RegisterEvent("PLAYER_ENTERING_WORLD")
	f:SetScript("OnEvent", function()
		if queued or not (core.Initialized and core.IsOfficer == true and C_Timer and C_Timer.After) then return end
		queued = true
		C_Timer.After(Host.SWEEP_DELAY, function()
			queued = false
			sweep()
		end)
	end)
end
