--[[
	Guild Guest Pass entry flows, guest side (AD-91 §6, CDKP-091 chunk 91-17): redeem a code, answer an invite,
	retry at login for 7 days, self-delete and retire on joining the guild. Handles REQA, INV, GRANT, CLOSED, BYEA.
	Saved: chars[me].req[key] (a code request under its token, or an accepted invite under "i:<gh>:<t>"),
	.bye[gid] and .note. Offers not yet accepted are session only. Loads after Guest.Pull.
	A code request's .vouch is the officer list a named officer sent with "wait" (§13, 91-17a).
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L
local Guest = CommDKP.Guest
local Store, Wire, Pull = Guest.Store, Guest.Wire, Guest.Pull

Guest.Access = Guest.Access or {}
local Access = Guest.Access

Access.PROBE = 15                        -- seconds per officer
Access.RETRY_COOLDOWN = 60               -- manual Retry
Access.LOGIN_DELAY = 20
Access.REQ_TTL = 7 * 86400
Access.BYE_TTL = 30 * 86400
Access.ROSTER_WAIT = 5
Access.PROMPT_GAP = 60                   -- invite prompts: per team
Access.PROMPT_WINDOW, Access.PROMPT_MAX = 300, 3

local CODE_PATTERN = "^[Cc][Dd][Kk][Pp][Gg][Uu][Ee][Ss][Tt]:([%w%-]+)@(.+)$"
local TOKEN_CHARS = "[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]"
local TOKEN_PATTERN = "^" .. TOKEN_CHARS:rep(4) .. "%-" .. TOKEN_CHARS:rep(4) .. "$"
local SWEEP_EVERY, RESUME_RETRY, RESUME_TRIES, NOTE_CAP = 3600, 5, 24, 10

local walks = {}                         -- [key] = { names, i, send, fail }: officers asked one at a time
local states = {}                        -- [key] = { state, name, prev, i, n, guild, team, gid }
local offers = {}                        -- [key] = invite not yet answered
local exhausted = {}                     -- [key] = GetTime() when every officer stayed silent
local promptedAt, promptTimes = {}, {}
local subscribers = {}

local function Now() return math.floor(GetServerTime()) end

local function Full(name)
	local n = name and PRM.Store.CanonicalName(name)
	if n and PRM.Store.IsFullName(n) and not n:find("|", 1, true) then return n end
	return nil
end

local function Ready() return Full(CommDKP:GetPlayerName()) ~= nil end

local function Restricted()
	return CommDKP:IsMessagingRestricted() or (InCombatLockdown ~= nil and InCombatLockdown() == true)
end

local function Index(list, name)
	local lower = name:lower()
	for i, n in ipairs(list or {}) do
		if n:lower() == lower then return i end
	end
	return nil
end

-- A code request only: an officer the named officers vouched for, answering for that same guild and team.
local function Vouched(e, env, sender)
	if e.g or type(e.vouch) ~= "table" then return false end
	return env.gh ~= "" and e.gh == env.gh and e.t == env.t and Index(e.vouch, sender) ~= nil
end

local function Pinned(pin, name)
	local lower = name:lower()
	for n in pairs(pin or {}) do
		if n:lower() == lower then return true end
	end
	return false
end

-- fn(event, key, info). events: "state", "offer", "granted", "joined". true from a "state" handler means the
-- outcome is on screen, so no chat line is needed.
function Access:Subscribe(fn) subscribers[#subscribers + 1] = fn end

local function Emit(event, key, info)
	local shown = false
	for _, fn in ipairs(subscribers) do
		local ok, result = pcall(fn, event, key, info)
		if not ok then geterrorhandler()(result) elseif result == true then shown = true end
	end
	return shown
end

local function SetState(key, state, more)
	local s = states[key] or {}
	states[key] = s
	s.state = state
	for k, v in pairs(more or {}) do s[k] = v end
	return Emit("state", key, s)
end

-- { state = "checking"|"asking"|"wait"|"noanswer"|"declined"|"member"|"bad"|"have"|"closed"|"granted", ... }
function Access:State(key) return states[key] end

-- Is one of these names on my own loaded guild roster? nil = the roster has not loaded yet.
local function AnyMember(names)
	local unknown = false
	for _, n in ipairs(names) do
		local m = CommDKP:IsGuildMember(n)
		if m == true then return true end
		if m == nil then unknown = true end
	end
	if unknown then return nil end
	return false
end

local function Char(create)
	if create and Store.readOnly then return nil end
	return Store:Char(nil, create)
end

local function Entry(key)
	local c = Char()
	local e = c and type(c.req) == "table" and c.req[key] or nil
	return type(e) == "table" and type(e.off) == "table" and e or nil
end

local function AddNote(c, note)
	if type(c.note) ~= "table" then c.note = {} end
	c.note[#c.note + 1] = note
	while #c.note > NOTE_CAP do table.remove(c.note, 1) end
end

------------------------------------------------
-- asking officers one at a time
------------------------------------------------
local function Step(key, w)
	if walks[key] ~= w then return end
	w.i = w.i + 1
	local name = w.names[w.i]
	if not name then
		walks[key] = nil
		if w.fail then w.fail() end
		return
	end
	if not w.send(name) then return Step(key, w) end
	if w.step then w.step(name, w.i, #w.names) end
	local mine = w.i
	local function Check()
		if walks[key] ~= w or w.i ~= mine then return end
		-- a deferred whisper has not left yet
		if Restricted() then return C_Timer.After(Access.PROBE, Check) end
		Step(key, w)
	end
	C_Timer.After(Access.PROBE, Check)
end

local function Walk(key, names, send, step, fail)
	local w = { names = names, i = 0, send = send, step = step, fail = fail }
	walks[key] = w
	Step(key, w)
end

Wire:OnOffline(function(name)
	if type(name) ~= "string" then return end
	local hit = {}
	for key, w in pairs(walks) do
		local current = w.names[w.i]
		if current and current:lower() == name:lower() then hit[#hit + 1] = { key, w } end
	end
	for _, h in ipairs(hit) do Step(h[1], h[2]) end
end)

------------------------------------------------
-- self-delete: BYE until BYEA
------------------------------------------------
local function SendBye(gid)
	local c = Char()
	local bye = c and type(c.bye) == "table" and c.bye[gid]
	if not bye or not bye.gh or walks["b:" .. gid] or not Ready() then return end
	local names = {}
	for n in pairs(bye.pin or {}) do names[#names + 1] = n end
	table.sort(names)
	Walk("b:" .. gid, names, function(name)
		return (Wire:Send(name, "BYE", { g = bye.g }, { gh = bye.gh, idx = bye.t }))
	end)
end

-- A message from an officer: a pending self-delete that names them is sent again.
local function Contact(sender)
	Pull:NoteHeard(sender)
	local c = Char()
	for gid, bye in pairs(c and type(c.bye) == "table" and c.bye or {}) do
		if Pinned(bye.pin, sender) then SendBye(gid) end
	end
end

-- Deletes this character's Guest Team. true, or false + "unknown" | "not_ready" | "readonly".
function Access:DeleteTeam(gid)
	if not Ready() then return false, "not_ready" end
	if not Store:Held(gid) then return false, "unknown" end
	if Store.readOnly then return false, "readonly" end
	local c, rec = Char(true), Store:GetTeam(gid)
	local pass = c.pass[gid]
	local pin = {}
	for n in pairs(pass.pin or {}) do pin[n] = true end
	-- written before the Wipe, so a /reload between the two still tells the officers
	c.bye[gid] = { g = pass.g, pin = pin, at = Now(), gh = Wire.GuildHash(rec.gk), t = rec.idx }
	local ok, why = Store:Wipe(gid)
	if not ok then return false, why end
	SendBye(gid)
	return true
end

------------------------------------------------
-- pending requests: code requests and accepted invites
------------------------------------------------
local function Ask(key)
	local e = Entry(key)
	if not e or walks[key] or not Ready() then return end
	exhausted[key] = nil
	local invite = e.g ~= nil
	local names = e.off
	if not invite and type(e.vouch) == "table" then
		names = {}
		for _, list in ipairs({ e.off, e.vouch }) do
			for _, n in ipairs(list) do
				if not Index(names, n) then names[#names + 1] = n end
			end
		end
	end
	Walk(key, names, function(name)
		if invite then
			return (Wire:Send(name, "ACC", { g = e.g, cl = select(2, UnitClass("player")) }, { gh = e.gh, idx = e.t }))
		end
		local guild = IsInGuild() and GetGuildInfo("player") or nil
		return (Wire:Send(name, "REQ", { tok = key, r = e.r, rt = e.at, cl = select(2, UnitClass("player")), gn = guild }))
	end, function(name, i, n)
		SetState(key, "asking", { name = name, prev = names[i - 1], i = i, n = n })
	end, function()
		exhausted[key] = GetTime()
		-- an officer who already answered "wait" still has the request
		SetState(key, e.st == "wait" and "wait" or "noanswer")
	end)
end

local function Forget(key)
	local c = Char()
	if c and type(c.req) == "table" and not Store.readOnly then c.req[key] = nil end
	walks[key], exhausted[key] = nil, nil
end

-- Sorted { key, off, at, by, team, guild, invite } for the picker rows.
function Access:Pending()
	local c, out = Char(), {}
	for key, e in pairs(c and type(c.req) == "table" and c.req or {}) do
		out[#out + 1] = { key = key, off = e.off, at = e.at, by = e.by, team = e.team, guild = e.guild, invite = e.g ~= nil }
	end
	table.sort(out, function(a, b)
		if a.at ~= b.at then return (a.at or 0) < (b.at or 0) end
		return a.key < b.key
	end)
	return out
end

-- "CDKPGUEST:XXXX-XXXX@Name1,Name2,Name3" -> { tok, names }, or nil, "team" | "bad".
function Guest.ParseCode(text)
	if type(text) ~= "string" or (issecretvalue and issecretvalue(text)) then return nil, "bad" end
	local code = text:match("^%s*(.-)%s*$")
	if code:find("^[Cc][Dd][Kk][Pp]:") then return nil, "team" end
	local tok, rest = code:match(CODE_PATTERN)
	tok = tok and tok:upper()
	if not (tok and tok:find(TOKEN_PATTERN)) then return nil, "bad" end
	local names, count = {}, 0
	for part in (rest .. ","):gmatch("([^,]*),") do
		local n = Full(part)
		count = count + 1
		if not n or count > 3 then return nil, "bad" end
		if not Index(names, n) then names[#names + 1] = n end
	end
	return { tok = tok, names = names }
end

local function Begin(tok, names)
	local c = Char(true)
	if not c then return SetState(tok, "bad") end
	local e = Entry(tok)
	if not e then
		e = { at = Now(), r = string.format("%08x", math.random(0, 2 ^ 30)) }
		c.req[tok] = e
	end
	e.off = names
	Ask(tok)
end

-- true, tok; or false + "team" | "bad" | "not_ready" | "readonly" | "member" (guild) | "cooldown" (seconds).
function Access:Redeem(text)
	local code, why = Guest.ParseCode(text)
	if not code then return false, why end
	if not Ready() then return false, "not_ready" end
	Store:Char()
	if Store.readOnly then return false, "readonly" end
	local tok, names = code.tok, code.names
	if walks[tok] or (states[tok] and states[tok].state == "checking") then return true, tok end
	local member = AnyMember(names)
	if member then
		local guild = CommDKP:GetGuildName()
		SetState(tok, "member", { guild = guild })
		return false, "member", guild
	end
	local left = exhausted[tok] and Entry(tok) and exhausted[tok] + self.RETRY_COOLDOWN - GetTime() or 0
	if left > 0 then return false, "cooldown", math.ceil(left) end
	if member == false then
		Begin(tok, names)
		return true, tok
	end
	SetState(tok, "checking")
	if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end
	local waited = 0
	local function Poll()
		local s = states[tok]
		if not (s and s.state == "checking") then return end
		waited = waited + 1
		local m = AnyMember(names)
		if m then return SetState(tok, "member", { guild = CommDKP:GetGuildName() }) end
		-- an officer's "member" answer is the backstop for a roster that never loads
		if m == false or waited >= Access.ROSTER_WAIT then return Begin(tok, names) end
		C_Timer.After(1, Poll)
	end
	C_Timer.After(1, Poll)
	return true, tok
end

-- true, or false + "unknown" | "not_ready" | "cooldown" (seconds).
function Access:Retry(key)
	if not Entry(key) then return false, "unknown" end
	if not Ready() then return false, "not_ready" end
	local left = exhausted[key] and exhausted[key] + self.RETRY_COOLDOWN - GetTime() or 0
	if left > 0 then return false, "cooldown", math.ceil(left) end
	Ask(key)
	return true
end

-- The guest withdraws a pending request. Officers who have it are told once.
function Access:CancelRequest(key)
	local e = Entry(key)
	if not e or Store.readOnly then return false end
	if not e.g and Ready() then
		for _, name in ipairs(e.by and { e.by } or e.off) do
			Wire:Send(name, "WDR", { tok = key, r = e.r, rt = e.at })
		end
	end
	Forget(key)
	states[key] = nil
	Emit("state", key)
	return true
end

------------------------------------------------
-- invites
------------------------------------------------
local function MyNever(create)
	local key = PRM.Store:GetMyCharKey()
	if not key then return nil end
	local entry
	if create then entry = PRM.Store:EnsureCharEntry(key) else entry = PRM.Store:GetCharEntry(key) end
	return entry and type(entry.never) == "table" and entry.never or nil
end

local function MayPrompt(key)
	local now = GetTime()
	if promptedAt[key] and now - promptedAt[key] < Access.PROMPT_GAP then return false end
	for i = #promptTimes, 1, -1 do
		if now - promptTimes[i] >= Access.PROMPT_WINDOW then table.remove(promptTimes, i) end
	end
	if #promptTimes >= Access.PROMPT_MAX then return false end
	promptTimes[#promptTimes + 1] = now
	promptedAt[key] = now
	return true
end

function Access:Offers() return offers end

-- "Not Now" needs no call: the offer stays. true, or false + "unknown" | "not_ready" | "readonly" | "member".
function Access:Accept(key)
	local o = offers[key]
	if not o then return false, "unknown" end
	if not Ready() then return false, "not_ready" end
	local c = Char(true)
	if not c then return false, "readonly" end
	if AnyMember(o.off) then
		offers[key] = nil
		SetState(key, "member", { guild = o.guild })
		return false, "member"
	end
	c.req[key] = { off = o.off, at = Now(), g = o.g, by = o.by, team = o.team, guild = o.guild, gh = o.gh, t = o.t }
	offers[key] = nil
	Ask(key)
	return true
end

-- "Never for %s": the existing per-character blocked list (Options > Unblock). Nothing is sent (BR-91.24).
function Access:Never(key)
	local o = offers[key]
	local never = o and MyNever(true)
	if not never then return false end
	never[o.by] = true
	for k, other in pairs(offers) do
		if other.by == o.by then offers[k] = nil end
	end
	return true
end

------------------------------------------------
-- receive
------------------------------------------------
-- The guild key behind an envelope, or nil when the guild name does not match its hash.
local function GuildKey(env)
	local gk = CommDKP:GetRealmName() .. "|" .. env.d.guild
	return Wire.GuildHash(gk) == env.gh and gk or nil
end

local function InThatGuild(gk, sender)
	if not IsInGuild() then return false end
	local mine = GetGuildInfo("player")
	return (mine ~= nil and CommDKP:GetRealmName() .. "|" .. mine == gk) or CommDKP:IsGuildMember(sender) == true
end

local function OnREQA(env, sender)
	Contact(sender)
	local d, c = env.d, Char()
	for key, e in pairs(c and type(c.req) == "table" and c.req or {}) do
		local named = not e.g and Index(e.off, sender) ~= nil
		if e.r == d.r and (named or Vouched(e, env, sender)) then
			if Store.readOnly then return end
			walks[key], exhausted[key] = nil, nil
			local held
			for _, gid in ipairs(Store:ListHeld()) do
				local rec = Store:GetTeam(gid)
				if rec.idx == env.t and env.gh == Wire.GuildHash(rec.gk) then held = gid end
			end
			local more = { name = sender, team = d.team, guild = d.guild, gid = held }
			if held and d.st == "wait" then
				Forget(key)
				SetState(key, "have", more)
			elseif d.st == "wait" then
				e.st, e.by, e.team, e.guild = "wait", sender, d.team, d.guild
				-- only a named officer binds the guild and team, or replaces the vouch list
				if named then e.gh, e.t, e.vouch = d.gh or env.gh, d.t or env.t, d.off end
				SetState(key, "wait", more)
			elseif d.st == "dec" then
				Forget(key)
				AddNote(c, { k = "declined", team = d.team, guild = d.guild, by = sender, said = true })
				if not SetState(key, "declined", more) then CommDKP:Print(L.GUEST_DECLINED_BY:format(sender)) end
			else
				Forget(key)
				SetState(key, d.st, more)
			end
			return
		end
	end
end

local function OnINV(env, sender)
	Contact(sender)
	local d = env.d
	local gk = GuildKey(env)
	if not (gk and Ready()) then return end
	Store:Char()
	if Store.readOnly then return end
	local gid = Store.TeamId(gk, env.t)
	local ctx = { gh = env.gh, idx = env.t }
	local member = InThatGuild(gk, sender)
	local have = Store:Held(gid) and Store:Char().pass[gid].g >= d.g
	Wire:Send(sender, "INVA", { g = d.g, st = member and "member" or have and "have" or "ok" }, ctx)
	if have then return end
	local never = MyNever()
	if never and never[sender] then return end
	local key = "i:" .. env.gh .. ":" .. env.t
	if not MayPrompt(key) then return end
	if member then
		CommDKP:Print(L.GUEST_OFFER_MEMBER:format(sender))
		return
	end
	local off = { sender }
	for _, n in ipairs(d.off) do
		if not Index(off, n) then off[#off + 1] = n end
	end
	offers[key] = { key = key, by = sender, off = off, g = d.g, team = d.team, guild = d.guild, gh = env.gh, t = env.t }
	Emit("offer", key, offers[key])
end

-- Consent for a GRANT: an accepted invite or a code request that names the sender, or a code request with the
-- sender on its vouch list. Returns the pins, or nil.
local function Consent(env, sender)
	local c, pin, keys = Char(), {}, {}
	for key, e in pairs(c and type(c.req) == "table" and c.req or {}) do
		local same = e.gh == env.gh and e.t == env.t
		local ok
		if e.g then
			ok = same and env.d.g >= e.g and Index(e.off, sender) ~= nil
			if ok then pin[#pin + 1] = e.by end
		else
			ok = ((same or e.gh == nil) and Index(e.off, sender) ~= nil) or Vouched(e, env, sender)
			if ok then
				for _, n in ipairs(e.off) do pin[#pin + 1] = n end
			end
		end
		if ok then keys[#keys + 1] = key end
	end
	if #keys == 0 then return nil end
	pin[#pin + 1] = sender
	return pin, keys
end

local function OnGRANT(env, sender)
	Contact(sender)
	local d = env.d
	local gk = GuildKey(env)
	if not (gk and Ready()) or InThatGuild(gk, sender) then return end
	Store:Char()
	if Store.readOnly then return end
	local gid = Store.TeamId(gk, env.t)
	local ctx = { gh = env.gh, idx = env.t }
	local held = Store:Held(gid) and Store:Char().pass[gid] or nil
	local pin, keys = Consent(env, sender)
	if held and held.g == d.g and (Pinned(held.pin, sender) or pin) then
		Wire:Send(sender, "GOK", { g = d.g }, ctx)                  -- the officer missed my first GOK
		for _, key in ipairs(keys or {}) do Forget(key) end
		return
	end
	-- a newer grant re-sent by an officer already trusted (my HI carried an older one): no request left, no notice
	if not pin and held and d.g > held.g and Pinned(held.pin, sender) then
		local names = {}
		for n in pairs(held.pin) do names[#names + 1] = n end
		local ok, why = Store:Grant({ gk = gk, idx = env.t, name = d.team, guild = d.guild, g = d.g, by = sender, pin = names })
		if ok then
			Wire:Send(sender, "GOK", { g = d.g }, ctx)
		else
			PRM:Trace("guest: GRANT refused (%s)", why)
		end
		return
	end
	if not pin then
		PRM:Trace("guest: GRANT without a request ignored")
		return
	end
	local ok, why = Store:Grant({ gk = gk, idx = env.t, name = d.team, guild = d.guild, g = d.g, by = sender, pin = pin })
	if not ok then
		PRM:Trace("guest: GRANT refused (%s)", why)
		return
	end
	for _, key in ipairs(keys) do
		Forget(key)
		offers[key] = nil
		SetState(key, "granted", { gid = ok, team = d.team, guild = d.guild })
	end
	offers["i:" .. env.gh .. ":" .. env.t] = nil
	Wire:Send(sender, "GOK", { g = d.g }, ctx)
	CommDKP:Print(L.GUEST_NOW:format(d.team, d.guild))
	Emit("granted", ok, Store:GetTeam(ok))
	Pull:Request(ok, "grant", sender)
	PRM:RefreshTeamUI(ok)
end

local function OnCLOSED(env, sender)
	Contact(sender)
	local key = "i:" .. env.gh .. ":" .. env.t
	local o = offers[key] or Entry(key)
	if not (o and o.g == env.d.g and Index(o.off, sender)) then return end
	offers[key] = nil
	Forget(key)
	if not SetState(key, "closed") then CommDKP:Print(L.GUEST_OFFER_CLOSED) end
end

local function OnBYEA(env, sender)
	Pull:NoteHeard(sender)
	local c = Char()
	if not c or Store.readOnly then return end
	for gid, bye in pairs(type(c.bye) == "table" and c.bye or {}) do
		if bye.g == env.d.g and bye.gh == env.gh and bye.t == env.t and Pinned(bye.pin, sender) then
			c.bye[gid] = nil
			walks["b:" .. gid] = nil
		end
	end
end

Wire:On("REQA", OnREQA)
Wire:On("INV", OnINV)
Wire:On("GRANT", OnGRANT)
Wire:On("CLOSED", OnCLOSED)
Wire:On("BYEA", OnBYEA)

------------------------------------------------
-- joining the guild retires its Guest Teams; nothing is sent
------------------------------------------------
function Access:CheckGuild()
	if not (IsInGuild() and Ready()) then return end
	local guild = GetGuildInfo("player")
	if not guild or guild == "" then return end
	local gk = CommDKP:GetRealmName() .. "|" .. guild
	local joined = {}
	for _, gid in ipairs(Store:ListHeld()) do
		if Store:GetTeam(gid).gk == gk then joined[#joined + 1] = gid end
	end
	if #joined == 0 or Store.readOnly then return end
	local c = Char(true)
	for _, gid in ipairs(joined) do
		local note = { k = "joined", team = Store:GetTeam(gid).meta.name, guild = guild }
		-- the note is written before the Wipe, so a /reload between the two still shows it
		AddNote(c, note)
		Store:Wipe(gid)
		Emit("joined", gid, note)
	end
	CommDKP:Print(L.GUEST_JOINED_TITLE:format(guild))
end

------------------------------------------------
-- login: expiry, retries
------------------------------------------------
function Access:Expire()
	local c = Char()
	if not c or Store.readOnly then return end
	local now, old = Now(), {}
	for key, e in pairs(type(c.req) == "table" and c.req or {}) do
		if now - (tonumber(e.at) or 0) >= self.REQ_TTL then old[#old + 1] = key end
	end
	for _, key in ipairs(old) do
		local e = c.req[key]
		Forget(key)
		states[key] = nil
		AddNote(c, { k = "expired", team = e.team, guild = e.guild, by = e.off and e.off[1], said = true })
		CommDKP:Print(L.GUEST_EXPIRED)
		Emit("state", key)
	end
	for gid, bye in pairs(type(c.bye) == "table" and c.bye or {}) do
		if now - (tonumber(bye.at) or 0) >= self.BYE_TTL then
			c.bye[gid] = nil
			walks["b:" .. gid] = nil
		end
	end
end

function Access:Resume()
	if not (core.Initialized and Ready()) then return false end
	self:CheckGuild()
	self:Expire()
	for _, p in ipairs(self:Pending()) do Ask(p.key) end
	local c = Char()
	for gid in pairs(c and type(c.bye) == "table" and c.bye or {}) do SendBye(gid) end
	return true
end

-- forgets the session state, as a /reload does
function Access:Reset()
	for _, t in ipairs({ walks, states, offers, exhausted, promptedAt, promptTimes }) do
		for k in pairs(t) do t[k] = nil end
	end
end

local function Sweep()
	Access:Expire()
	C_Timer.After(SWEEP_EVERY, Sweep)
end

local function Login(tries)
	if Access:Resume() then return C_Timer.After(SWEEP_EVERY, Sweep) end
	if tries < RESUME_TRIES then C_Timer.After(RESUME_RETRY, function() Login(tries + 1) end) end
end

local guildState = PRM.GuildState
if guildState and guildState.Joined then
	local joined = guildState.Joined
	guildState.Joined = function(...)
		joined(...)
		Access:CheckGuild()
	end
end

if CreateFrame and not Access.frame then
	local f = CreateFrame("Frame")
	Access.frame = f
	f:RegisterEvent("PLAYER_LOGIN")
	f:RegisterEvent("GUILD_ROSTER_UPDATE")
	f:SetScript("OnEvent", function(_, event)
		if event == "PLAYER_LOGIN" then
			C_Timer.After(Access.LOGIN_DELAY, function() Login(0) end)
		else
			Access:CheckGuild()
		end
	end)
end
