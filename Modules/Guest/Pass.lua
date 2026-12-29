--[[
	Guild Guest Pass store (AD-91 §2.1-§2.3, CDKP-091 chunk 91-06).
	CommDKP_DB.__gpass: officer-only records of who holds a Pass, who asked for one and each team's Guest Join Code.
	Not journal ops. No wire here: PassSync (§3) replicates through Pass:Merge. The one roster write is AddRow.
	Every public function runs under Guild Mode, so core.IsOfficer and GetTable are the Guild Team's.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local GS = CommDKP.GuildSync

CommDKP.Guest = CommDKP.Guest or {}
CommDKP.Guest.Pass = CommDKP.Guest.Pass or {}
local Pass = CommDKP.Guest.Pass

Pass.SCHEMA = 1
Pass.readOnly = false      -- true while the stored root is newer than SCHEMA or malformed: nothing is written

local SEP = "\31"
local CLOCK_SKEW = 600
local RESEND_COOLDOWN = 60
local TOMBSTONE_TTL = 180 * 86400
local MAX_REQUESTS = 20       -- open requests per team
local MAX_NAME, MAX_GUILD, MAX_SHORT = 64, 64, 32
local ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
local CH = "[" .. ALPHABET .. "]"
local TOKEN_PATTERN = "^" .. CH:rep(4) .. "%-" .. CH:rep(4) .. "$"

local RANK = {
	p = { INV = 0, CAN = 1, ACT = 2, END = 3, REV = 3 },
	q = { REQ = 0, WDR = 1, DEC = 2, APP = 3 },
}
local TOMBSTONE = { CAN = true, END = true, REV = true, WDR = true, DEC = true, APP = true }
local STATUS = { INV = "invited", ACT = "active", CAN = "ended", END = "ended", REV = "ended" }
local WHY = { roster = true, self = true, joined = true }
local STAMPS = { "hg", "eg", "jg" }

local function NOP() end

local function Now()
	local t = GetServerTime and GetServerTime()
	return type(t) == "number" and math.floor(t) or 0
end

local function IsSecret(v)
	return issecretvalue ~= nil and issecretvalue(v)
end

local function IsText(v, max)
	return type(v) == "string" and not IsSecret(v) and v ~= "" and #v <= max
end

local function IsTime(v, limit)
	return type(v) == "number" and not IsSecret(v) and v >= 0 and v <= limit and v == math.floor(v)
end

local function IsIdx(v)
	return type(v) == "string" and not IsSecret(v) and v:find("^%d%d?%d?$") ~= nil
end

local function FullName(name)
	local Store = CommDKP.PRM.Store
	local n = Store.CanonicalName(name)
	if n and #n <= MAX_NAME and Store.IsFullName(n) and not n:find(SEP, 1, true) then return n end
	return nil
end

local function Key(idx, name)
	return idx .. SEP .. name:lower()
end

------------------------------------------------
-- §2.1 store
------------------------------------------------
local SUBTABLES = { "p", "q", "c", "alias", "due" }

local function Malformed()
	Pass.readOnly = true
	return nil
end

-- The current guild's bucket, or nil. Only create == true writes, and only the caller that passed Ready() sets it.
local function Bucket(create)
	Pass.readOnly = false
	if type(CommDKP_DB) ~= "table" then return nil end
	local root = rawget(CommDKP_DB, "__gpass")
	if root ~= nil then
		if type(root) ~= "table" or type(root.schema) ~= "number" or root.schema > Pass.SCHEMA
			or type(root.host) ~= "table" then
			return Malformed()
		end
	end
	local gk = GS.Journal:Key()
	if not gk then return nil end
	local b = root and root.host[gk]
	if b ~= nil then
		if type(b) ~= "table" or (b.maxL ~= nil and type(b.maxL) ~= "number") then return Malformed() end
		for _, k in ipairs(SUBTABLES) do
			if b[k] ~= nil and type(b[k]) ~= "table" then return Malformed() end
		end
	elseif not create then
		return nil
	end
	if create then
		if not root then
			root = { schema = Pass.SCHEMA, host = {} }
			rawset(CommDKP_DB, "__gpass", root)
		end
		if not b then
			b = {}
			root.host[gk] = b
		end
		b.maxL = b.maxL or 0
		for _, k in ipairs(SUBTABLES) do b[k] = b[k] or {} end
	end
	return b
end

local function Ready()
	if not (core.Initialized and core.IsOfficer == true and GS.Journal:Ready()) then return false end
	Bucket(false)
	return not Pass.readOnly
end

local function Records(kind)
	local b = Bucket(false)
	return b and b[kind] or nil
end

local function Find(kind, idx, name)
	local n = FullName(name)
	local t = Records(kind)
	if not (t and n) then return nil end
	return t[Key(tostring(idx), n)]
end

-- Hybrid logical clock (§2.2): above everything seen for this guild and never behind server time.
local function NextL()
	local b = Bucket(false)
	return math.max((b and b.maxL or 0) + 1, Now())
end

------------------------------------------------
-- notifications
------------------------------------------------
local subscribers = {}
local notifyPending = false

local function Flush()
	notifyPending = false
	for _, fn in ipairs(subscribers) do
		local ok, err = pcall(fn)
		if not ok and geterrorhandler then geterrorhandler()(err) end
	end
end

local function Notify()
	if notifyPending or #subscribers == 0 then return end
	if C_Timer and C_Timer.After then
		notifyPending = true
		C_Timer.After(0, Flush)
	else
		Flush()
	end
end

function Pass:Subscribe(fn)
	if type(fn) == "function" then subscribers[#subscribers + 1] = fn end
end

------------------------------------------------
-- §2.2 merge
------------------------------------------------
-- Higher (g, state rank, L, a) wins; equal is a no-op. kind is "p" (default) or "q".
function Pass.Beats(new, old, kind)
	if not old then return true end
	local rank = RANK[kind or (RANK.p[new.st] and "p" or "q")]
	if new.g ~= old.g then return new.g > old.g end
	local rn, ro = rank[new.st] or -1, rank[old.st] or -1
	if rn ~= ro then return rn > ro end
	if new.L ~= old.L then return new.L > old.L end
	return new.a > old.a
end

-- A validated copy holding only known fields, or nil.
local function Clean(rec, kind, limit)
	if not (IsIdx(rec.t) and IsTime(rec.L, limit) and IsText(rec.a, MAX_NAME)) then return nil end
	local n = FullName(rec.n)
	if not (n and IsText(rec.st, 3) and RANK[kind][rec.st] and IsTime(rec.g, limit) and IsTime(rec.ts, limit)) then
		return nil
	end
	local out = { n = n, t = rec.t, st = rec.st, g = rec.g, L = rec.L, a = rec.a, ts = rec.ts }
	if IsText(rec.cl, MAX_SHORT) then out.cl = rec.cl end
	if kind == "q" then
		if IsText(rec.gn, MAX_GUILD) then out.gn = rec.gn end
		if IsText(rec.r, MAX_SHORT) then out.r = rec.r end
		return out
	end
	if IsText(rec.by, MAX_NAME) then out.by = rec.by end
	if WHY[rec.why] then out.why = rec.why end
	for _, k in ipairs(STAMPS) do
		if rec[k] ~= nil then
			if not IsTime(rec[k], limit) then return nil end
			out[k] = rec[k]
		end
	end
	-- the state itself implies a stamp (ticket §5.3 Q-E)
	local set
	if out.st == "ACT" then set = "hg"
	elseif out.st == "REV" or (out.st == "END" and out.why ~= "joined") then set = "eg"
	elseif out.st == "END" then set = "jg" end
	if set then out[set] = math.max(out[set] or 0, out.g) end
	return out
end

local function MergeCode(rec, limit)
	if not (IsIdx(rec.t) and IsTime(rec.L, limit) and IsText(rec.a, MAX_NAME)
		and IsText(rec.tok, 9) and rec.tok:find(TOKEN_PATTERN)) then
		return false, "invalid"
	end
	local b = Bucket(true)
	b.maxL = math.max(b.maxL, rec.L)
	local changed = false
	local other = b.alias[rec.tok]
	if other == nil or tonumber(rec.t) < tonumber(other) then
		b.alias[rec.tok] = rec.t
		changed = true
	end
	-- two officers creating at once: the LOWER (L, a) wins (§9); the loser stays valid through alias
	local old = b.c[rec.t]
	if not old or rec.L < old.L or (rec.L == old.L and (rec.a < old.a or (rec.a == old.a and rec.tok < old.tok))) then
		b.c[rec.t] = { tok = rec.tok, L = rec.L, a = rec.a }
		changed = true
	end
	return changed
end

local function Merge(rec, kind)
	if not Ready() then return false, "notready" end
	if type(rec) ~= "table" then return false, "invalid" end
	local limit = Now() + CLOCK_SKEW
	if kind == "c" then
		local changed, why = MergeCode(rec, limit)
		if changed then Notify() end
		return changed, why
	end
	if kind ~= "p" and kind ~= "q" then return false, "invalid" end
	local new = Clean(rec, kind, limit)
	if not new then return false, "invalid" end

	local b = Bucket(true)
	local key = Key(new.t, new.n)
	local old = b[kind][key]
	b.maxL = math.max(b.maxL, new.L, new.g, new.hg or 0, new.eg or 0, new.jg or 0)

	local win = Pass.Beats(new, old, kind)
	local keep, changed = win and new or old, win
	if kind == "p" and old then
		-- each stamp is the maximum of both records, whichever won
		for _, k in ipairs(STAMPS) do
			local v = math.max(new[k] or 0, old[k] or 0)
			if v > 0 then
				if v > (old[k] or 0) then changed = true end
				keep[k] = v
			end
		end
	end
	if not changed then return false end
	b[kind][key] = keep
	Notify()
	return true
end

------------------------------------------------
-- §2.3 reads
------------------------------------------------
local function Refused(idx, name)
	local r = Find("p", idx, name)
	return r ~= nil and r.st ~= "ACT" and r.hg ~= nil and r.eg ~= nil and r.eg >= r.hg and r.hg > (r.jg or 0)
end

local function ByName(x, y)
	if x.n ~= y.n then return x.n < y.n end
	return x.t < y.t
end

local function Collect(kind, idx, want)
	local out = {}
	idx = idx ~= nil and tostring(idx) or nil
	for _, r in pairs(Records(kind) or {}) do
		if (idx == nil or r.t == idx) and want(r) then out[#out + 1] = r end
	end
	table.sort(out, ByName)
	return out
end

local function IsHolder(r)
	return (r.st == "ACT" or r.st == "INV") and CommDKP:IsGuildMember(r.n) ~= true
end

local function IsOpen(r)
	return r.st == "REQ"
end

local function RosterRow(idx, name)
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true, idx)
	local want = name:lower()
	for _, row in ipairs(type(rows) == "table" and rows or {}) do
		local n = type(row) == "table" and CommDKP.PRM.Store.CanonicalName(row.player)
		if n and n:lower() == want then return true, rows end
	end
	return false, rows
end

local function TeamOfCode(tok)
	local alias = Records("alias")
	if not (alias and type(tok) == "string" and not IsSecret(tok)) then return nil end
	return alias[tok:upper()]
end

------------------------------------------------
-- §2.2 officer events
------------------------------------------------
local function Me()
	return FullName(CommDKP:GetPlayerName())
end

-- Common guard: returns idx, name, me, or nil and the reason.
local function Actor(idx, name)
	if not Ready() then return nil, "notready" end
	idx = tostring(idx)
	local n, me = FullName(name), Me()
	if not (IsIdx(idx) and n) then return nil, "name" end
	if not me then return nil, "notready" end
	return idx, n, me
end

local function NotMember(name)
	local m = CommDKP:IsGuildMember(name)
	if m == nil then return false, "notready" end
	if m then return false, "member" end
	return true
end

local function Commit(rec, kind)
	local changed, why = Merge(rec, kind)
	if not changed then return false, why or "stale" end
	return true
end

-- A new record on top of the stored one: stamps and class carry over, L and ts are fresh.
local function Next(old, idx, name, me, st, g, L)
	local r = { n = name, t = idx, st = st, g = g, L = L, a = me, ts = Now() }
	if old then
		r.cl, r.by, r.hg, r.eg, r.jg = old.cl, old.by, old.hg, old.eg, old.jg
	end
	return r
end

local function Invite(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local ok, why = NotMember(n)
	if not ok then return false, why end
	local old = Find("p", i, n)
	if old and old.st == "ACT" then return false, "active" end
	local L = NextL()
	local r = Next(old, i, n, me, "INV", L, L)
	r.by = me
	return Commit(r, "p")
end

local function Resend(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local old = Find("p", i, n)
	if not (old and old.st == "INV") then return false, "state" end
	if Now() - old.ts < RESEND_COOLDOWN then return false, "cooldown" end
	return Commit(Next(old, i, n, me, "INV", old.g, NextL()), "p")
end

local function Cancel(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local old = Find("p", i, n)
	if not (old and old.st == "INV") then return false, "state" end
	return Commit(Next(old, i, n, me, "CAN", old.g, NextL()), "p")
end

local function Answer(i, n, me, req, st)
	local r = Next(req, i, n, me, st, req.g, NextL())
	r.gn, r.r = req.gn, req.r
	return Commit(r, "q")
end

local function Approve(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local req = Find("q", i, n)
	if not (req and req.st == "REQ") then return false, "state" end
	local ok, why = NotMember(n)
	if not ok then return false, why end
	local L = NextL()
	local r = Next(Find("p", i, n), i, n, me, "ACT", L, L)
	r.by, r.cl = me, req.cl or r.cl
	ok, why = Commit(r, "p")
	if not ok then return false, why end
	return Answer(i, n, me, req, "APP")
end

local function Decline(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local req = Find("q", i, n)
	if not (req and req.st == "REQ") then return false, "state" end
	return Answer(i, n, me, req, "DEC")
end

-- A guest's code request; g is the guest's stamp, the same on every retry. The record holds this request only.
local function Request(idx, name, req)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local ok, why = NotMember(n)
	if not ok then return false, why end
	local p = Find("p", i, n)
	if p and p.st == "ACT" then return false, "active" end
	if type(req) ~= "table" or type(req.g) ~= "number" then return false, "invalid" end
	local old = Find("q", i, n)
	if old and old.g >= req.g then
		if old.st == "REQ" then return true end
		return false, "closed"
	end
	if not (old and old.st == "REQ") and #Collect("q", i, IsOpen) >= MAX_REQUESTS then return false, "full" end
	local r = Next(nil, i, n, me, "REQ", req.g, NextL())
	r.r, r.cl, r.gn = req.r, req.cl, req.gn
	return Commit(r, "q")
end

-- The guest cancelled request g. true without a write when it is not the open one.
local function Withdraw(idx, name, g)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local req = Find("q", i, n)
	if not (req and req.st == "REQ" and req.g == g) then return true end
	return Answer(i, n, me, req, "WDR")
end

-- §2.4 (ticket §5.3 Q-A): an ACT holder whose roster row is already gone. Fails closed without Healthy().
local function EndPass(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local old = Find("p", i, n)
	if not (old and old.st == "ACT") then return false, "state" end
	if RosterRow(i, n) then return false, "rostered" end
	if not (Pass.Healthy and Pass:Healthy(i)) then return false, "unhealthy" end
	local L = NextL()
	local r = Next(old, i, n, me, "REV", L, L)
	r.why = "roster"
	return Commit(r, "p")
end

-- The guest accepted grant g. A retried ACC on an ACT pass writes nothing and succeeds.
local function Accept(idx, name, g, cl)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local old = Find("p", i, n)
	if not (old and old.g == g) then return false, "closed" end
	if old.st == "ACT" then return true end
	if old.st ~= "INV" then return false, "closed" end
	local ok, why = NotMember(n)
	if not ok then return false, why end
	local r = Next(old, i, n, me, "ACT", old.g, NextL())
	if IsText(cl, MAX_SHORT) then r.cl = cl end
	return Commit(r, "p")
end

-- The guest deleted their Guest Team. true without a write when grant g is not the live one (AC-91.36).
local function SelfDelete(idx, name, g)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local old = Find("p", i, n)
	if not (old and old.st == "ACT" and old.g == g) then return true end
	local r = Next(old, i, n, me, "END", old.g, NextL())
	r.why = "self"
	return Commit(r, "p")
end

local function JoinedGuild(idx, name)
	local i, n, me = Actor(idx, name)
	if not i then return false, n end
	local member = CommDKP:IsGuildMember(n)
	if member == nil then return false, "notready" end
	local old = Find("p", i, n)
	if not (member and old and (old.st == "INV" or old.st == "ACT")) then return false, "state" end
	local r = Next(old, i, n, me, "END", old.g, NextL())
	r.why = "joined"
	return Commit(r, "p")
end

------------------------------------------------
-- §2.4 roster paths
------------------------------------------------
-- Removals wait in b.due until guild membership is known. g is the stamp of the removal itself, so a grant made
-- after it still wins.
local function FlushDue()
	local due = Records("due")
	local me = Me()
	if not (due and me and next(due) and Ready()) then return end
	local keys = {}
	for key in pairs(due) do keys[#keys + 1] = key end
	table.sort(keys)
	for _, key in ipairs(keys) do
		local d = due[key]
		local n = type(d) == "table" and IsIdx(d.t) and IsTime(d.g, math.huge) and FullName(d.n)
		local member
		if n then member = CommDKP:IsGuildMember(n) end
		if not n or member ~= nil then
			due[key] = nil
			if n and member == false then
				local r = Next(Find("p", d.t, n), d.t, n, me, "REV", d.g, d.g)
				r.why = "roster"
				Merge(r, "p")
			end
		end
	end
end

local function RosterRemoved(idx, names)
	if not (core.Initialized and core.IsOfficer == true and type(names) == "table") then return end
	idx = tostring(idx)
	Bucket(false)
	if Pass.readOnly or not (IsIdx(idx) and GS.Journal:Key()) then return end
	local L = NextL()
	for _, name in ipairs(names) do
		local n = FullName(name)
		if n then
			local b = Bucket(true)
			b.due[Key(idx, n)] = { n = n, t = idx, g = L }
			b.maxL = math.max(b.maxL, L)
		end
	end
	FlushDue()
end

-- A granted player's roster row: 0 DKP, the archive entry untouched (ticket §5.3 Q-C). norecover travels in the
-- ROSTER_ADD, so every receiving client does the same. An existing row is never touched.
local function AddRow(idx, name, cl)
	local i, n = Actor(idx, name)
	if not i then return false, n end
	local teams = CommDKP:GetTable(CommDKP_DB, false).teams
	if not (teams and teams[i]) then return false, "team" end
	if RosterRow(i, n) then return true end
	local row = CommDKP:GetDefaultEntity()
	row.player, row.norecover = n, true
	if IsText(cl, MAX_SHORT) then row.class = cl end
	CommDKP:AddEntitiesToDKPTable({ CopyTable(row) }, i)
	CommDKP.Sync:SendData("CommDKPAddUsers", { row }, nil, i)
	return true
end

------------------------------------------------
-- join code
------------------------------------------------
local function NewToken(alias)
	for _ = 1, 16 do
		local c = {}
		for i = 1, 8 do
			local k = math.random(1, 32)
			c[i] = ALPHABET:sub(k, k)
		end
		local tok = table.concat(c, "", 1, 4) .. "-" .. table.concat(c, "", 5, 8)
		if not (alias and alias[tok]) then return tok end
	end
	return nil
end

local function Code(idx)
	idx = tostring(idx)
	if not IsIdx(idx) then return nil end
	local codes = Records("c")
	if codes and codes[idx] then return codes[idx].tok end
	local me = Me()
	if not (Ready() and me) then return nil end
	local tok = NewToken(Records("alias"))
	if not (tok and Merge({ t = idx, tok = tok, L = NextL(), a = me }, "c")) then return nil end
	return tok
end

------------------------------------------------
-- pruning (the caller runs this at the team's first Healthy(), with a complete roster)
------------------------------------------------
local function Prune(idx)
	if not Ready() then return 0 end
	local b = Bucket(false)
	if not b then return 0 end
	idx = tostring(idx)
	local cutoff, removed = Now() - TOMBSTONE_TTL, 0
	for _, kind in ipairs({ "p", "q" }) do
		local drop = {}
		for key, r in pairs(b[kind] or {}) do
			if r.t == idx and TOMBSTONE[r.st] and r.ts < cutoff then
				local keep = false
				if kind == "p" and Refused(idx, r.n) then
					local has, rows = RosterRow(idx, r.n)
					keep = has or type(rows) ~= "table" or #rows == 0      -- an empty roster proves nothing
				end
				if not keep then drop[#drop + 1] = key end
			end
		end
		for _, key in ipairs(drop) do b[kind][key] = nil end
		removed = removed + #drop
	end
	if removed > 0 then Notify() end
	return removed
end

------------------------------------------------
-- public API (all under Guild Mode)
------------------------------------------------
local GM = GS.GM
local ready = GM(Ready)
local get = GM(function(idx, name) return Find("p", idx, name) end)
local refused = GM(Refused)
local list = GM(function(idx) return Collect("p", tostring(idx), IsHolder) end)
local requests = GM(function(idx) return Collect("q", idx, IsOpen) end)
local teamOfCode = GM(TeamOfCode)
local request = GM(function(idx, name) return Find("q", idx, name) end)
local code = GM(Code)
local merge = GM(Merge)
local prune = GM(Prune)

function Pass:Ready() return ready() end
function Pass:Get(idx, name) return get(idx, name) end
function Pass:Status(idx, name)
	local r = get(idx, name)
	return r and STATUS[r.st] or "none"
end
function Pass:Refused(idx, name) return refused(idx, name) end
function Pass:List(idx) return list(idx) end
function Pass:Request(idx, name) return request(idx, name) end          -- any state
function Pass:Requests(idx) return requests(tostring(idx)) end
function Pass:RequestCount(idx) return #requests(tostring(idx)) end
function Pass:AnyRequests() return #requests(nil) > 0 end
function Pass:Code(idx) return code(idx) end
function Pass:TeamOfCode(tok) return teamOfCode(tok) end
function Pass:Merge(rec, kind) return merge(rec, kind) end
function Pass:Prune(idx) return prune(idx) end

local removed = GM(RosterRemoved)
local flushDue = GM(FlushDue)
local addRow = GM(AddRow)
function Pass:OnRosterRemoved(idx, names) removed(idx, names) end
function Pass:AddRow(idx, name, cl) return addRow(idx, name, cl) end

local accept = GM(Accept)
local selfDelete = GM(SelfDelete)
function Pass:RecordAccept(idx, name, g, cl, done)
	local ok, why = accept(idx, name, g, cl)
	;(done or NOP)(ok, why)
	return true
end
function Pass:RecordSelfDelete(idx, name, g, done)
	local ok, why = selfDelete(idx, name, g)
	;(done or NOP)(ok, why)
	return true
end

local recordRequest = GM(Request)
local withdraw = GM(Withdraw)
function Pass:RecordRequest(idx, name, req, done)
	local ok, why = recordRequest(idx, name, req)
	;(done or NOP)(ok, why)
	return true
end
function Pass:RecordWithdraw(idx, name, g, done)
	local ok, why = withdraw(idx, name, g)
	;(done or NOP)(ok, why)
	return true
end

-- done(ok, why) runs exactly once, synchronously, outside the Guild Mode wrapper.
local function Action(fn)
	local run = GM(fn)
	return function(_, idx, name, done)
		local ok, why = run(idx, name)
		;(done or NOP)(ok, why)
		return true
	end
end

Pass.Invite = Action(Invite)
Pass.Resend = Action(Resend)
Pass.Cancel = Action(Cancel)
Pass.Approve = Action(Approve)
Pass.Decline = Action(Decline)
Pass.EndPass = Action(EndPass)
Pass.RecordJoinedGuild = Action(JoinedGuild)

-- deferred removals: retry once the roster has settled (past CoreIndex's debounce)
if CreateFrame and not Pass.frame then
	local queued = false
	local f = CreateFrame("Frame")
	Pass.frame = f
	f:RegisterEvent("GUILD_ROSTER_UPDATE")
	f:RegisterEvent("PLAYER_ENTERING_WORLD")
	f:SetScript("OnEvent", function()
		if queued or not (core.Initialized and core.IsOfficer == true and C_Timer and C_Timer.After) then return end
		queued = true
		C_Timer.After(1, function()
			queued = false
			flushDue()
		end)
	end)
end
