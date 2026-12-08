--[[
	GuildSync snapshot wire / state machines (AD-60 §5/§6, CDKP-061).
	Chunk 60B-1: officer serving (§6): election, capture pass 1 (header), pass 2 (chunks), paced streaming.
	The requester state machine (§5), staging and commit arrive in chunks 60C-60D (stubs kept below).
	Load order: after Snapshot.lua, before Adapter.lua. No WoW API call at load time, no frames.
--]]

local _, core = ...
local CommDKP = core.CommDKP
CommDKP.GuildSync = CommDKP.GuildSync or {}
local GS = CommDKP.GuildSync
GS.SnapWire = GS.SnapWire or {}
local W = GS.SnapWire

W.C = GS.Snapshot.C
W.req = W.req or { state = "idle", fails = 0 }
W.serveNextAt = W.serveNextAt or 0
W.rounds = W.rounds or {}        -- GetTime() stamps of finished rounds (MAX_ROUNDS_HOUR)
W.lastReq = W.lastReq or {}      -- [canon] = GetTime() of the last honored SREQ (SREQ_MIN_GAP)
W.pend = W.pend or nil           -- { requesters = { [canon] = true }, q = rid }
W.round = W.round or nil         -- active officer round (session memory only)

local C = W.C
local S = GS.Snapshot
local ceil, max = math.ceil, math.max
local SEP = "\31"

local function Trace(fmt, ...)
	local PRM = CommDKP.PRM
	if PRM and PRM.Trace then PRM:Trace(fmt, ...) end
end

local function After(sec, fn) C_Timer.After(sec, GS.GM(fn)) end

local function Canon(name)
	local PRM = CommDKP.PRM
	return PRM and PRM.Store and PRM.Store.CanonicalName(name) or nil
end

local function Me() return Canon(CommDKP:GetPlayerName()) or "" end

-- Hash-fed fraction in [0,1): no shared PRNG draw (7a determinism)
local function Spread(key)
	local PRM = CommDKP.PRM
	local h = PRM and PRM.Hash and PRM.Hash.H32_SHA(key) or "0"
	return ((tonumber(h, 16) or 0) % 1000) / 1000
end

local idCounter = 0
local function NewId()
	idCounter = idCounter + 1
	local PRM = CommDKP.PRM
	local h = PRM and PRM.Hash and PRM.Hash.H32_SHA(Me() .. "|" .. tostring(GetTime()) .. "|" .. idCounter) or "0"
	return (tostring(h) .. "00000000"):sub(1, 8):lower()
end

local function Quiescent()
	local A, E = GS.Adapter, GS.Engine
	if A and (A.applyPending or 0) > 0 then return false end
	if E and (E.ingestPending or 0) > 0 then return false end
	if InCombatLockdown and InCombatLockdown() then return false end
	return true
end

------------------------------------------------
-- §6.1 eligibility
------------------------------------------------
local function PruneRounds(now)
	local keep = {}
	for _, t in ipairs(W.rounds) do if now - t < 3600 then keep[#keep + 1] = t end end
	W.rounds = keep
end

function W:Eligible()
	if core.IsOfficer ~= true then return false end
	local J = GS.Journal
	if not (J and J:Ready()) or J.readOnly then return false end
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return false end
	local st = J:Get()
	if not st then return false end
	if st.div ~= nil then
		local by = st.div.by
		local ok = type(by) == "string" and GS.Trust:IsOfficer(by)
		if ok then
			local cb, cm = Canon(by), Canon(CommDKP:GetPlayerName())
			ok = cb ~= nil and cm ~= nil and cm < cb      -- D-60.6: the lower name serves
		end
		if not ok then return false end
	end
	if self.round then return false end
	local now = GetTime()
	if now < self.serveNextAt then return false end
	PruneRounds(now)
	if #self.rounds >= C.MAX_ROUNDS_HOUR then return false end
	return true
end

-- Still allowed to run the active round? (demotion / routing / read-only)
local function StillServing()
	if core.IsOfficer ~= true then return false end
	local J = GS.Journal
	if not (J and J:Ready()) or J.readOnly then return false end
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return false end
	return true
end

------------------------------------------------
-- round lifecycle
------------------------------------------------
local function Finish(round, why)
	if W.round ~= round then return end
	CommDKP:Slice_Cancel("gsync.snap.cap")
	W.round = nil
	round.state = "done"
	round.parts, round.out = nil, nil
	local now = GetTime()
	W.serveNextAt = now + C.SERVE_COOLDOWN
	W.rounds[#W.rounds + 1] = now
	Trace("snap: round %s ended (%s)", tostring(round.sid), tostring(why))
end

local function Live(round) return W.round == round and round.state ~= "done" end

-- Section source -> kind, team, row cursor (§3.2). Reads GM buckets only.
local SV = { R = "CommDKP_DKPTable", H = "CommDKP_DKPHistory", L = "CommDKP_Loot", A = "CommDKP_Archive", M = "CommDKP_MinBids", X = "CommDKP_MaxBids" }
local function OpenSection(id)
	local kind, team = S.ParseId(id)
	if not kind then return nil end
	local src
	if kind == "G" then
		src = S.BuildG(core.DB)
	elseif kind == "W" then
		local st = GS.Journal:Get()
		src = st and st.lww or {}
	else
		src = CommDKP:GetGMTeamBucket(_G[SV[kind]], team) or {}
	end
	return kind, team, S.Cursor(kind, src)
end

------------------------------------------------
-- §6.2 capture pass 1: header
------------------------------------------------
local function RestartOrAbort(round)
	round.attempt = round.attempt + 1
	if round.attempt > C.CAPTURE_RETRIES then Finish(round, "writes"); return true end
	round.p1 = { phase = "quiesce" }
	return false
end

local function GapFreeScan(round, st, deadline)
	local ist = GS.Journal:Get()
	local applied = ist.applied and ist.applied.o or {}
	local vv = round.cut.vv
	local ok, err = pcall(function()
		local k = st.key
		while true do
			k = next(applied, k)
			if k == nil then break end
			local c, sq = tostring(k):match("^(.*)" .. SEP .. "(%d+)$")
			local top = c and vv[c] and vv[c].s or 0
			if not c or tonumber(sq) > top then error("gap", 0) end
			st.key = k
			st.cnt = st.cnt + 1
			if st.cnt >= 256 then
				st.cnt = 0
				if CommDKP:Slice_Expired(deadline) then error("yield", 0) end
			end
		end
	end)
	if ok then return "done" end
	if err == "yield" then return "yield" end
	if err == "gap" then return "gap" end
	st.key, st.cnt = nil, 0           -- table changed under the iterator: rescan
	return "yield"
end

local function Pass1Step(job, deadline)
	local round = job.state.round
	if not Live(round) then return true end
	if not StillServing() then Finish(round, "demoted"); return true end
	local st = round.p1
	local A, E, D, J = GS.Adapter, GS.Engine, GS.Digest, GS.Journal
	if st.phase ~= "quiesce" and A.writeSeq ~= round.seq0 then return RestartOrAbort(round) end
	if st.phase == "quiesce" then
		if not Quiescent() then return false end
		local ist = J:Get()
		round.seq0 = A.writeSeq
		round.cut = { e = ist.epoch, L = ist.lamport, vv = J:VV() }
		local n = 0
		for _ in pairs(round.cut.vv) do n = n + 1 end
		if n > C.MAX_CHAINS then Finish(round, "chains"); return true end
		st.phase, st.key, st.cnt = "gapfree", nil, 0
	end
	if st.phase == "gapfree" then
		local r = GapFreeScan(round, st, deadline)
		if r == "gap" then Trace("snap: not gap-free"); Finish(round, "gap"); return true end
		if r == "yield" then return false end
		st.phase = "digest"
	end
	if st.phase == "digest" then
		if not st.dgAt then st.dgAt = GetTime() end
		if GetTime() - st.dgAt > C.HDR_BUILD_MAX then Finish(round, "dgtimeout"); return true end
		if not st.dgReq then
			st.teams = D.TeamList()
			if D.Request(function(dg) if Live(round) and round.p1 == st then st.dg = dg end end, { fresh = true }) then
				st.dgReq = true
			end
			return false
		end
		if not st.dg then return false end
		round.dg, round.teams = st.dg, st.teams
		round.ids = S.SectionIds(st.teams)
		round.sec = {}
		st.phase, st.si = "sections", 1
	end
	if st.phase == "sections" then
		local ids = round.ids
		while st.si <= #ids do
			if not st.cur then
				st.kind, st.team, st.cur = OpenSection(ids[st.si])
				if not st.cur then Finish(round, "badid"); return true end
				st.acc, st.cnt = S.NewSecAcc(), 0
			end
			while true do
				local row = st.cur()
				if row == nil then break end
				S.SecAdd(st.acc, row)
				st.cnt = st.cnt + 1
				if st.cnt >= C.ROWS_PER_CHECK then
					st.cnt = 0
					if CommDKP:Slice_Expired(deadline) then return false end
				end
			end
			round.sec[st.si] = { id = ids[st.si], n = st.acc.n, c = S.SecFinish(st.acc) }
			st.cur = nil
			st.si = st.si + 1
			if st.si <= #ids and CommDKP:Slice_Expired(deadline) then return false end
		end
		if A.writeSeq ~= round.seq0 then return RestartOrAbort(round) end
		st.phase = "send"
	end
	if st.phase == "send" then
		local cut = round.cut
		local vv = {}
		for c, ref in pairs(cut.vv) do vv[c] = { s = ref.s, h = ref.h } end
		local env = E:BuildEnvelope("SHDR", { sid = round.sid, e = cut.e, L = cut.L, vv = vv, dg = round.dg, sec = round.sec })
		local text = env and E:Encode(env)
		if not text or #text > C.HDR_MAX then Finish(round, "hdr"); return true end
		round.p1 = nil
		round.state = "window"
		round.sacks, round.want, round.nsacks = {}, {}, 0
		round.windowEnd = GetTime() + C.SACK_WINDOW
		if not E:SendEncoded("SHDR", text, "BULK") then Finish(round, "hdrsend"); return true end
		After(C.SACK_WINDOW, function() W:StartPass2(round) end)
		return true
	end
	return false
end

local function StartPass1(round)
	round.attempt, round.p1 = 0, { phase = "quiesce" }
	round.state = "capture"
	CommDKP:Slice_Run("gsync.snap.cap", GS.GM(Pass1Step), { state = { round = round } })
end

------------------------------------------------
-- §6.3 capture pass 2: chunks
------------------------------------------------
local function Pass2Pack(round, st, deadline)
	local D = GS.Digest
	local want = st.want
	while st.wi <= #want do
		local idx = want[st.wi]
		if not st.cur then
			st.kind, st.team, st.cur = OpenSection(round.ids[idx])
			if not st.cur then Finish(round, "badid"); return true end
			st.acc, st.pk, st.k, st.cnt = S.NewSecAcc(), S.NewPacker(), 0, 0
			st.dacc = st.kind == "R" and D.NewAcc() or nil
		end
		local function Flush(last)
			local z = S.PackTake(st.pk)
			st.k = st.k + 1
			st.bytes = st.bytes + #z
			if st.bytes > C.STAGE_MAX_BYTES then return false end
			round.parts[#round.parts + 1] = { x = idx, k = st.k, last = last, z = z, ck = S.TSum(z) }
			return true
		end
		while true do
			local row = st.cur()
			if row == nil then break end
			local z, why = S.SerializeRow(row)
			if not z then Trace("snap: row too large (%s)", tostring(why)); Finish(round, "rowmax"); return true end
			S.SecAdd(st.acc, row)
			if st.dacc then D.AddRow(st.dacc, row) end
			if not S.PackAdd(st.pk, z) then
				if not Flush(false) then Finish(round, "stagemax"); return true end
				S.PackAdd(st.pk, z)
			end
			st.cnt = st.cnt + 1
			if st.cnt >= C.ROWS_PER_CHECK then
				st.cnt = 0
				if CommDKP:Slice_Expired(deadline) then return false end
			end
		end
		local sec = round.sec[idx]
		if st.acc.n ~= sec.n or S.SecFinish(st.acc) ~= sec.c
			or (st.dacc and D.Finish(st.dacc) ~= round.dg[st.team]) then
			Trace("snap: section %s changed since the header", tostring(sec.id))
			Finish(round, "mismatch"); return true
		end
		if not Flush(true) then Finish(round, "stagemax"); return true end
		st.cur = nil
		st.wi = st.wi + 1
		if st.wi <= #want and CommDKP:Slice_Expired(deadline) then return false end
	end
	round.T = #round.parts
	st.phase, st.ei, st.outBytes = "encode", 1, 0
	return false
end

local function Pass2Step(job, deadline)
	local round = job.state.round
	if not Live(round) then return true end
	if not StillServing() then Finish(round, "demoted"); return true end
	local A, E = GS.Adapter, GS.Engine
	local st = round.p2
	if not st.ready then
		if not Quiescent() then
			if GetTime() - st.t0 > C.HDR_BUILD_MAX then Finish(round, "p2wait"); return true end
			return false
		end
		st.ready = true
	end
	if A.writeSeq ~= round.seq0 then Finish(round, "writes2"); return true end      -- I-60.5
	if st.phase == "pack" then return Pass2Pack(round, st, deadline) end
	if st.phase == "encode" then
		local p = round.parts[st.ei]
		if p then
			local env = E:BuildEnvelope("SCHK", { sid = round.sid, i = st.ei, T = round.T, x = p.x, k = p.k, last = p.last, ck = p.ck, z = p.z })
			local text = env and E:Encode(env, C.ENC_LEVEL)           -- one encode per tick (D-60.8 b)
			if not text or #text > E.C.MAX_OP_LARGE + 512 then Finish(round, "encode"); return true end
			st.outBytes = st.outBytes + #text
			if st.outBytes > C.OUT_MAX then Finish(round, "outmax"); return true end
			round.out[st.ei] = text
			p.z = nil
			st.ei = st.ei + 1
			return false
		end
		round.parts, round.p2 = nil, nil
		round.state, round.i, round.nextSend, round.failSends = "stream", 1, 0, 0
		After(0, function() W:Pump(round) end)
		return true
	end
	return true
end

function W:StartPass2(round)
	if not Live(round) or round.state ~= "window" then return end
	if not StillServing() then Finish(round, "demoted"); return end
	local want = {}
	for i = 1, #round.ids do if round.want[i] then want[#want + 1] = i end end
	if #want == 0 then Finish(round, "nowant"); return end
	round.state = "build"
	round.parts, round.out = {}, {}
	round.p2 = { phase = "pack", want = want, wi = 1, bytes = 0, t0 = GetTime() }
	CommDKP:Slice_Run("gsync.snap.cap", GS.GM(Pass2Step), { state = { round = round } })
end

------------------------------------------------
-- §6.4 streaming and pacing
------------------------------------------------
function W:Pump(round)
	if not Live(round) or round.state ~= "stream" then return end
	if not StillServing() then Finish(round, "demoted"); return end
	if round.inflight then return end
	local E = GS.Engine
	if round.i > round.T then Finish(round, "complete"); return end
	local now = GetTime()
	if CommDKP:IsMessagingRestricted() then After(5, function() W:Pump(round) end); return end
	if now < round.nextSend then After(round.nextSend - now, function() W:Pump(round) end); return end
	if E:PageBudgetLeft() < C.PAGE_RESERVE then After(5, function() W:Pump(round) end); return end
	local i = round.i
	local text = round.out[i]
	local gap = ceil(#text / E.C.REFILL_BYTES)
	round.inflight, round.lastSend = i, now
	local ok = E:SendEncoded("SCHK", text, "BULK", GS.GM(function(arg, sent, total)
		if not Live(round) or arg ~= i or round.inflight ~= i then return end
		if sent >= total then
			round.inflight = nil
			round.nextSend = max(GetTime(), round.lastSend + gap)
			After(0, function() W:Pump(round) end)
		end
	end), i)
	if not ok then
		round.inflight = nil
		round.failSends = round.failSends + 1
		if round.failSends > 12 then Finish(round, "sendfail"); return end
		After(5, function() W:Pump(round) end)
		return
	end
	E:NotePage()
	round.nextSend = now + gap
	round.i = i + 1
	After(120 + gap, function()      -- watchdog: a completion callback that never fires
		if Live(round) and round.inflight == i then round.inflight = nil; W:Pump(round) end
	end)
end

------------------------------------------------
-- §6.1 election and dispatch
------------------------------------------------
local function Offer(pend)
	if W.pend ~= pend then return end            -- cancelled by an overheard SOFF
	W.pend = nil
	if not W:Eligible() then return end
	local E = GS.Engine
	local round = { sid = NewId(), state = "capture", requesters = pend.requesters, q = pend.q }
	W.round = round
	local env = E:BuildEnvelope("SOFF", { sid = round.sid, q = pend.q })
	local text = env and E:Encode(env)
	if not text or #text > E.C.MAX_CTL or not E:SendEncoded("SOFF", text, "NORMAL") then
		Finish(round, "offer")
		return
	end
	StartPass1(round)
end

local function OnSREQ(d, canon)
	if type(d) ~= "table" or type(d.q) ~= "string" or #d.q > 16 or not d.q:match("^%x+$") then return end
	if d.r ~= "div" and d.r ~= "empty" then return end
	if not W:Eligible() then return end
	local now = GetTime()
	local last = W.lastReq[canon]
	if last and now - last < C.SREQ_MIN_GAP then return end
	local n = 0
	for k, t in pairs(W.lastReq) do
		if now - t > 3600 then W.lastReq[k] = nil else n = n + 1 end
	end
	if n > 512 then return end
	W.lastReq[canon] = now
	local pend = W.pend
	if not pend then
		pend = { requesters = {}, q = d.q }
		W.pend = pend
		local delay
		if type(d.to) == "string" and CommDKP:SamePlayer(d.to, CommDKP:GetPlayerName()) then
			delay = C.OFFER_TO_DELAY
		else
			delay = C.OFFER_DELAY + Spread(Me() .. d.q) * C.OFFER_SPREAD
		end
		After(delay, function() Offer(pend) end)
	end
	pend.requesters[canon] = true
end

local function OnSOFF(d, canon)
	if type(d) ~= "table" or not GS.Trust:IsOfficer(canon) then return end
	W.pend = nil                                 -- any officer offer covers the requesters heard so far
	local round = W.round
	if round and round.state == "capture" then
		local me = Canon(CommDKP:GetPlayerName())
		if me and canon < me then Finish(round, "crossed") end      -- the lower name continues
	end
end

local function OnSACK(d, canon)
	local round = W.round
	if not round or round.state ~= "window" or type(d) ~= "table" or d.sid ~= round.sid then return end
	if GetTime() > round.windowEnd or round.sacks[canon] or round.nsacks >= 512 then return end
	local set = S.MaskDecode(d.w, #round.ids)
	if not set then return end
	round.sacks[canon] = true
	round.nsacks = round.nsacks + 1
	round.want = S.MaskOr(round.want, set)
end

-- Dispatch entry for SREQ / SOFF / SHDR / SACK / SCHK. Officer side here; the requester side (SHDR/SCHK) arrives in 60C.
function W:On(kind, d, canon)
	if type(canon) ~= "string" then return end
	if kind == "SREQ" then OnSREQ(d, canon)
	elseif kind == "SOFF" then OnSOFF(d, canon)
	elseif kind == "SACK" then OnSACK(d, canon)
	end
	if self.RequesterOn then self:RequesterOn(kind, d, canon) end
end

-- True while a snapshot repair owns the NEED path (§5.4). Stub: never holds (60C).
function W:HoldNeed()
	return false
end

-- Arms the watcher and the first trigger check (§5.1). Stub: no-op (60C).
function W:Start()
end
