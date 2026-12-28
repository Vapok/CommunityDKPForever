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
local ceil, max, min = math.ceil, math.max, math.min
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

local function CombatOrRestricted()
	return (InCombatLockdown and InCombatLockdown()) or CommDKP:IsMessagingRestricted()
end

local function L_(key, fallback)
	local L = core.L
	return (L and L[key]) or fallback
end

local function Say(key, fallback, ...)
	local fmt = L_(key, fallback)
	if select("#", ...) > 0 then fmt = fmt:format(...) end
	CommDKP:Print(fmt)
end

local function Applying()
	local A, E = GS.Adapter, GS.Engine
	return (A and (A.applyPending or 0) > 0) or (E and (E.ingestPending or 0) > 0) or false
end

local function Quiescent()
	if Applying() then return false end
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

-- AD-89 §6.1: hard conditions keep this client silent.
local function HardOK()
	if core.IsOfficer ~= true then return false end
	local J = GS.Journal
	if not (J and J:Ready()) or J.readOnly then return false end
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return false end
	return J:Get() ~= nil
end

-- AD-89 §6.1: why an officer cannot serve right now (decline code), nil when free.
local function ServeBlock()
	if CombatOrRestricted() then return "busy" end
	local st = GS.Journal:Get()
	if st.div ~= nil then
		local by = st.div.by
		local ok = type(by) == "string" and GS.Trust:IsOfficer(by)
		if ok then
			local cb, cm = Canon(by), Canon(CommDKP:GetPlayerName())
			ok = cb ~= nil and cm ~= nil and cm < cb      -- D-60.6: the lower name serves
		end
		if not ok then return "self" end
	end
	local now = GetTime()
	if W.blocked and now < W.blocked.till then return "big" end
	if W.round or now < W.serveNextAt then return "queue" end
	PruneRounds(now)
	if #W.rounds >= C.MAX_ROUNDS_HOUR then return "queue" end
	return nil
end

function W:Eligible()
	return HardOK() and ServeBlock() == nil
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
-- AD-89 §4.1: one-part notice (I-89.3). Not in E.DROP, so CommGate holds it until a lockdown ends.
local function SendSnak(d)
	local E = GS.Engine
	local env = E:BuildEnvelope("SNAK", d)
	local text = env and E:Encode(env)
	if not text or #text > E.C.MAX_CTL then return false end
	return E:SendEncoded("SNAK", text, "NORMAL")
end

-- AD-89 §6.5: abandon code per Finish cause. No entry (complete, nowant, crossed, offer) sends nothing.
local ABANDON = {
	gap = "gap",
	hdr = "big", chains = "big", rowmax = "big", stagemax = "big", outmax = "big", encode = "big",
	writes = "chg", writes2 = "chg", mismatch = "chg",
	busy = "busy", hold = "busy",
	slow = "err", dgtimeout = "err", badid = "err", sendfail = "err", hdrsend = "err", err = "err",
}

------------------------------------------------
-- AD-89 §6.6 officer chat lines
------------------------------------------------
W.told = W.told or {}        -- [key] = printed this session
W.streak = W.streak or {}    -- [code] = Finish count with no complete in between

local LINES = {
	gap = { "GSYNC_SERVE_GAP", "Guild Sync: a player needs repair data, but you cannot send it because your own change history is missing entries. Type /reload while other officers and guild members are online to fetch them. If this message comes back, the missing entries may only be on the computer of someone who is offline." },
	big = { "GSYNC_SERVE_BIG", "Guild Sync: repair data for another player could not be sent because it is too large. Please report this on the CommunityDKP Forever CurseForge or GitHub page." },
	chg = { "GSYNC_SERVE_CHG", "Guild Sync: repairs for other players keep stopping because your DKP data is changing. If you can, pause awards and edits for a few minutes. The repair will be tried again automatically." },
	busy = { "GSYNC_SERVE_BUSY", "Guild Sync: repairs for other players keep stopping because you are in combat or a boss fight. They will be tried again automatically afterwards." },
	err = { "GSYNC_SERVE_ERR", "Guild Sync: repair data for other players could not be sent. Type /reload. If it keeps happening, report it on the CommunityDKP Forever CurseForge or GitHub page." },
}

local function Tell(key)
	if W.told[key] then return end
	W.told[key] = true
	Say(LINES[key][1], LINES[key][2])
end

local ScanGap                -- defined with GapFreeScan below

-- The gap line waits for a second scan: a hole normally fills within seconds. One recheck at a time.
local function NoteGap()
	if W.told.gap or W.gapPending then return end
	W.gapPending = true
	local function recheck()
		if not HardOK() then W.gapPending = nil; return end
		if Applying() then After(C.GAP_RECHECK, recheck); return end
		ScanGap(function(res)
			if res == "chg" then After(C.GAP_RECHECK, recheck); return end
			W.gapPending = nil
			if res == "gap" then Tell("gap") end
		end)
	end
	After(C.GAP_RECHECK, recheck)
end

-- Persistent causes print at once, repeating ones on the second time. "offer" sends nothing but counts as err.
local function OfficerLine(why, code)
	if why == "complete" then W.streak = {}; return end
	if why == "gap" then NoteGap(); return end
	if why == "demoted" then return end
	if why == "offer" then code = "err" end
	if code == "big" then Tell("big"); return end
	if not (code and LINES[code]) then return end
	W.streak[code] = (W.streak[code] or 0) + 1
	if W.streak[code] >= 2 then Tell(code) end
end

local function Finish(round, why)
	if W.round ~= round then return end
	CommDKP:Slice_Cancel("gsync.snap.cap")
	W.round = nil
	round.state = "done"
	round.parts, round.out = nil, nil
	local now = GetTime()
	W.serveNextAt = now + C.SERVE_COOLDOWN
	if round.hdrSent then                        -- only these count toward MAX_ROUNDS_HOUR
		W.rounds[#W.rounds + 1] = now
		W.ended = { sid = round.sid, at = now, n = #round.ids, sacks = round.sacks, late = round.late }
	end
	if why == "hdr" or why == "chains" then W.blocked = { till = now + C.BLOCK_TTL } end
	Trace("snap: round %s ended (%s)", tostring(round.sid), tostring(why))
	local code = ABANDON[why]
	if why == "demoted" then code = core.IsOfficer ~= true and "role" or "err" end
	if code then SendSnak({ sid = round.sid, w = code }) end
	OfficerLine(why, code)
end

local function Live(round) return W.round == round and round.state ~= "done" end

-- Section source -> kind, team, row cursor (§3.2). Reads GM buckets only.
-- 60B-1 ruling #7: direct global references (resolved at call time, like Digest / Apply / Adapter), no string-keyed lookup.
local function SourceTable(kind)
	if kind == "R" then return CommDKP_DKPTable
	elseif kind == "H" then return CommDKP_DKPHistory
	elseif kind == "L" then return CommDKP_Loot
	elseif kind == "A" then return CommDKP_Archive
	elseif kind == "M" then return CommDKP_MinBids
	elseif kind == "X" then return CommDKP_MaxBids
	end
	return nil
end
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
		src = CommDKP:GetGMTeamBucket(SourceTable(kind), team) or {}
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

local function GapFreeScan(vv, st, deadline)
	local ist = GS.Journal:Get()
	local applied = ist.applied and ist.applied.o or {}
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

-- AD-89 §6.1: pre-offer hole scan. cb(nil | "gap" | "chg" | "err"); callers share a running scan.
local function ScanDone(res)
	local cbs = W.scanCbs or {}
	W.scanCbs = nil
	for i = 1, #cbs do cbs[i](res) end
end

local function ScanStep(job, deadline)
	local st = job.state
	if GetTime() - st.t0 > C.SCAN_MAX then st.res = "chg"; return true end
	if Applying() then return false end
	-- vv is read on every tick: a change applied between ticks must not look like a hole
	local r = GapFreeScan(GS.Journal:VV(), st, deadline)
	if r == "yield" then return false end
	st.res = r == "gap" and "gap" or nil
	return true
end

function ScanGap(cb)
	if W.scanCbs and CommDKP:Slice_IsRunning("gsync.snap.gap") then
		W.scanCbs[#W.scanCbs + 1] = cb
		return
	end
	W.scanCbs = { cb }
	CommDKP:Slice_Run("gsync.snap.gap", GS.GM(ScanStep), {
		state = { t0 = GetTime(), cnt = 0 },
		onDone = GS.GM(function(job) ScanDone(job.state.res) end),
		onError = GS.GM(function() ScanDone("err") end),
	})
end

-- AD-89 §6.3: a capture tick that only waits. True when the round was released.
local function CaptureExpired(round)
	if CombatOrRestricted() then round.sawCombat = true end
	if GetTime() - round.t0 <= C.CAPTURE_MAX then return false end
	Finish(round, round.sawCombat and "busy" or "slow")
	return true
end

-- AD-89 §6.4: the reply window runs from the moment the header has left this client. Idempotent.
local function OpenWindow(round)
	if not Live(round) or round.state ~= "window" or round.windowEnd then return end
	round.windowEnd = GetTime() + C.SACK_WINDOW
	After(C.SACK_WINDOW, function() W:StartPass2(round) end)
end

-- Bound for a send-complete signal that never arrives. Restricted time does not count.
local function WatchHeader(round, left)
	if not Live(round) or round.state ~= "window" or round.windowEnd then return end
	local step = min(left, C.WAIT_TICK)
	After(step, function()
		if not CommDKP:IsMessagingRestricted() then left = left - step end
		if left <= 0 then OpenWindow(round) else WatchHeader(round, left) end
	end)
end

local function Pass1Step(job, deadline)
	local round = job.state.round
	if not Live(round) then return true end
	if not StillServing() then Finish(round, "demoted"); return true end
	local st = round.p1
	local A, E, D, J = GS.Adapter, GS.Engine, GS.Digest, GS.Journal
	if st.phase ~= "quiesce" and A.writeSeq ~= round.seq0 then return RestartOrAbort(round) end
	if st.phase == "quiesce" then
		if not Quiescent() then return CaptureExpired(round) end
		local ist = J:Get()
		round.seq0 = A.writeSeq
		round.cut = { e = ist.epoch, L = ist.lamport, vv = J:VV() }
		local n = 0
		for _ in pairs(round.cut.vv) do n = n + 1 end
		if n > C.MAX_CHAINS then Finish(round, "chains"); return true end
		st.phase, st.key, st.cnt = "gapfree", nil, 0
	end
	if st.phase == "gapfree" then
		local r = GapFreeScan(round.cut.vv, st, deadline)
		if r == "gap" then Trace("snap: not gap-free"); Finish(round, "gap"); return true end
		if r == "yield" then return false end
		st.phase = "digest"
	end
	if st.phase == "digest" then
		if not st.dgAt then st.dgAt = GetTime() end
		if GetTime() - st.dgAt > C.HDR_BUILD_MAX then
			if CombatOrRestricted() then round.sawCombat = true end       -- same tick: this limit fires before CAPTURE_MAX
			Finish(round, round.sawCombat and "busy" or "dgtimeout")
			return true
		end
		if not st.dgReq then
			st.teams = D.TeamList()
			if D.Request(function(dg) if Live(round) and round.p1 == st then st.dg = dg end end, { fresh = true }) then
				st.dgReq = true
			end
			return CaptureExpired(round)
		end
		if not st.dg then return CaptureExpired(round) end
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
		round.state, round.windowEnd, round.hdrSent = "window", nil, true
		round.sacks, round.want, round.nsacks = {}, {}, 0
		round.late = { n = 0, told = {} }
		if not E:SendEncoded("SHDR", text, "BULK", GS.GM(function(_, sent, total)
			if Live(round) and sent >= total then OpenWindow(round) end
		end)) then
			round.hdrSent = nil                       -- nothing left: not counted, W.ended kept
			Finish(round, "hdrsend")
			return true
		end
		WatchHeader(round, C.HDR_SEND_MAX + ceil(#text / E.C.REFILL_BYTES))
		return true
	end
	return false
end

local function StartPass1(round)
	round.attempt, round.p1 = 0, { phase = "quiesce" }
	round.state = "capture"
	CommDKP:Slice_Run("gsync.snap.cap", GS.GM(Pass1Step), {
		state = { round = round }, onError = GS.GM(function() Finish(round, "err") end),
	})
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
			if CombatOrRestricted() then round.sawCombat = true end
			if GetTime() - st.t0 > C.HDR_BUILD_MAX then Finish(round, round.sawCombat and "busy" or "slow"); return true end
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
	round.parts, round.out, round.sawCombat = {}, {}, false
	round.p2 = { phase = "pack", want = want, wi = 1, bytes = 0, t0 = GetTime() }
	CommDKP:Slice_Run("gsync.snap.cap", GS.GM(Pass2Step), {
		state = { round = round }, onError = GS.GM(function() Finish(round, "err") end),
	})
end

------------------------------------------------
-- §6.4 streaming and pacing
------------------------------------------------
-- AD-89 §6.5: waiting on lockdown or page budget is bounded (long: both sides of a boss fight pause together).
local function Hold(round, now)
	round.holdAt = round.holdAt or now
	if now - round.holdAt > C.STREAM_HOLD_MAX then Finish(round, "hold"); return end
	After(5, function() W:Pump(round) end)
end

function W:Pump(round)
	if not Live(round) or round.state ~= "stream" then return end
	if not StillServing() then Finish(round, "demoted"); return end
	if round.inflight then return end
	local E = GS.Engine
	if round.i > round.T then Finish(round, "complete"); return end
	local now = GetTime()
	if CommDKP:IsMessagingRestricted() then Hold(round, now); return end
	if now < round.nextSend then After(round.nextSend - now, function() W:Pump(round) end); return end
	if E:PageBudgetLeft() < C.PAGE_RESERVE then Hold(round, now); return end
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
		if round.failSends >= C.SEND_FAILS then Finish(round, "sendfail"); return end      -- 60B-1 ruling #6
		After(5, function() W:Pump(round) end)
		return
	end
	round.failSends, round.holdAt = 0, nil       -- consecutive failures only
	E:NotePage()
	round.nextSend = now + gap
	round.i = i + 1
	After(C.SEND_WATCHDOG + gap, function()      -- watchdog: a completion callback that never fires
		if Live(round) and round.inflight == i then round.inflight = nil; W:Pump(round) end
	end)
end

------------------------------------------------
-- §6.1 election and dispatch
------------------------------------------------
-- AD-89 §6.2: at most one pending decline, sent after normal offers and before the player's limit.
local function QueueDecline(q, code, at)
	if W.decl or CommDKP:IsMessagingRestricted() then return end       -- never queued in lockdown
	local decl = { q = q }
	W.decl = decl
	local due = at + C.DECLINE_DELAY + Spread(Me() .. q .. "|n") * C.OFFER_SPREAD
	After(max(0, due - GetTime()), function()
		if W.decl ~= decl then return end            -- cancelled by an officer's SOFF or decline
		W.decl = nil
		if not HardOK() or CommDKP:IsMessagingRestricted() then return end
		local now = GetTime()
		if W.lastDecl and now - W.lastDecl < C.DECLINE_GAP then return end
		if SendSnak({ q = q, w = code }) then W.lastDecl = now end
	end)
end

-- Runs when both the offer timer has fired and the hole scan has answered.
local function Offer(pend)
	if W.pend ~= pend or not (pend.due and pend.scanned) then return end   -- or cancelled by an overheard SOFF
	W.pend = nil
	if not HardOK() then return end
	local code = ServeBlock() or pend.scan
	if code then QueueDecline(pend.q, code, pend.at); return end
	local E = GS.Engine
	local round = { sid = NewId(), state = "capture", requesters = pend.requesters, q = pend.q }
	W.round = round
	local env = E:BuildEnvelope("SOFF", { sid = round.sid, q = pend.q, nk = 1 })     -- nk: I send SNAK if I give up
	local text = env and E:Encode(env)
	if not text or #text > E.C.MAX_CTL or not E:SendEncoded("SOFF", text, "NORMAL") then
		Finish(round, "offer")
		return
	end
	W.decl = nil
	round.t0 = GetTime()                         -- never reset by a capture restart
	StartPass1(round)
end

-- d.no: officers that recently failed this player (at most AVOID_MAX read).
local function Avoided(no)
	if type(no) ~= "table" then return false end
	local me = CommDKP:GetPlayerName()
	for i = 1, C.AVOID_MAX do
		if type(no[i]) == "string" and CommDKP:SamePlayer(no[i], me) then return true end
	end
	return false
end

local function OnSREQ(d, canon)
	if type(d) ~= "table" or type(d.q) ~= "string" or #d.q > 16 or not d.q:match("^%x+$") then return end
	if d.r ~= "div" and d.r ~= "empty" then return end
	if not HardOK() then return end
	local now = GetTime()
	local code = ServeBlock()
	if code then QueueDecline(d.q, code, now); return end      -- W.lastReq stays: the retry is honored
	local last = W.lastReq[canon]
	if last and now - last < C.SREQ_MIN_GAP then return end
	local n = 0
	for k, t in pairs(W.lastReq) do
		if now - t > 3600 then W.lastReq[k] = nil else n = n + 1 end
	end
	if n > 512 then return end
	W.lastReq[canon] = now
	local pend = W.pend
	if pend then
		pend.requesters[canon] = true
		return
	end
	pend = { requesters = { [canon] = true }, q = d.q, at = now }
	W.pend = pend
	local delay
	local avoided = Avoided(d.no)
	if not avoided and type(d.to) == "string" and CommDKP:SamePlayer(d.to, CommDKP:GetPlayerName()) then
		delay = C.OFFER_TO_DELAY
	else
		delay = C.OFFER_DELAY + Spread(Me() .. d.q) * C.OFFER_SPREAD
		if avoided then delay = delay + C.AVOID_DELAY end
	end
	After(delay, function() pend.due = true; Offer(pend) end)
	ScanGap(function(res)
		if res == "gap" then NoteGap() end       -- whether or not a decline goes out
		pend.scanned, pend.scan = true, res
		Offer(pend)
	end)
end

local function OnSOFF(d, canon)
	if type(d) ~= "table" or not GS.Trust:IsOfficer(canon) then return end
	W.pend, W.decl = nil, nil                    -- any officer offer covers the requesters heard so far
	local round = W.round
	if round and round.state == "capture" then
		local me = Canon(CommDKP:GetPlayerName())
		if me and canon < me then Finish(round, "crossed") end      -- the lower name continues
	end
end

-- AD-89 §6.2: another officer declined the same request, so ours would add nothing.
local function OnSNAK(d, canon)
	if type(d) ~= "table" or not W.decl or d.q ~= W.decl.q or not GS.Trust:IsOfficer(canon) then return end
	if type(d.w) == "string" and #d.w <= 8 and d.w:match("^%l+$") then W.decl = nil end
end

-- AD-89 §6.4 (F9): tell a player whose reply missed the window, once per player and at most 8 per round.
local LATE_MAX = 8
local function TellLate(sid, late, canon)
	if late.told[canon] or late.n >= LATE_MAX then return end
	late.told[canon] = true
	late.n = late.n + 1
	SendSnak({ sid = sid, w = "late", to = canon })
end

local function OnSACK(d, canon)
	if type(d) ~= "table" or type(d.sid) ~= "string" then return end
	local round = W.round
	if round and d.sid == round.sid then
		if not round.hdrSent or round.sacks[canon] then return end
		local set = S.MaskDecode(d.w, #round.ids)
		if not set then return end
		if round.state == "window" and (not round.windowEnd or GetTime() <= round.windowEnd) then
			if round.nsacks >= 512 then return end
			round.sacks[canon] = true
			round.nsacks = round.nsacks + 1
			round.want = S.MaskOr(round.want, set)
			OpenWindow(round)                    -- a reply proves the header was delivered
		elseif not S.MaskSuperset(round.want, set) then   -- else the stream already covers this player
			TellLate(round.sid, round.late, canon)
		end
		return
	end
	local ended = W.ended
	if ended and d.sid == ended.sid and not ended.sacks[canon] and S.MaskDecode(d.w, ended.n) then
		TellLate(ended.sid, ended.late, canon)
	end
end

------------------------------------------------
-- §5 requester (CDKP-061 60C-1)
-- idle -> armed -> requested | joined -> offered -> comparing -> acked -> staging -> verifying -> committing -> idle
-- Session memory only. Nothing here writes SavedVariables or the journal before S.Commit (I-60.1).
------------------------------------------------
W.nextAt = W.nextAt or 0
W.lastSreq = W.lastSreq or 0
W.avoid = W.avoid or {}      -- AD-89 §7.5: [canon] = GetTime() of that officer's last failure toward me


local WHY = {
	timeout = { "GSYNC_REPAIR_WHY_TIMEOUT", "timed out" },
	check = { "GSYNC_REPAIR_WHY_CHECK", "the data check failed" },
	sender = { "GSYNC_REPAIR_WHY_SENDER", "the sender is no longer an officer" },
	size = { "GSYNC_REPAIR_WHY_SIZE", "too much data" },
	chain = { "GSYNC_REPAIR_WHY_CHAIN", "your journal did not line up" },
	silent = { "GSYNC_REPAIR_WHY_SILENT", "the officer stopped responding; they may be in a boss fight or offline" },
	cmp = { "GSYNC_REPAIR_WHY_CMP", "your data could not be checked in time" },
	-- AD-89 §8.2: officer notice codes (SNAK)
	gap = { "GSYNC_REPAIR_WHY_GAP", "the officer's own change history is incomplete" },
	chg = { "GSYNC_REPAIR_WHY_CHG", "the officer's data was changing" },
	busy = { "GSYNC_REPAIR_WHY_BUSY", "the officer is in combat" },
	self = { "GSYNC_REPAIR_WHY_SELF", "the officer's own data needs a repair" },
	queue = { "GSYNC_REPAIR_WHY_QUEUE", "the officer is busy with other repairs" },
	err = { "GSYNC_REPAIR_WHY_ERR", "the officer could not send the data" },
}
WHY.big, WHY.role, WHY.late = WHY.size, WHY.sender, WHY.cmp
local LATE_SILENT = 2          -- consecutive `late` results retried silently; later ones are ordinary failures
-- Failures that are the officer's doing (§7.5). Not `late`, `chain`, `cmp` or `send`.
local AVOIDS = { timeout = true, silent = true, check = true, sender = true, size = true,
	gap = true, big = true, chg = true, busy = true, self = true, queue = true, role = true, err = true }
local NOTICE = { gap = true, big = true, chg = true, busy = true, self = true, queue = true, role = true, err = true, late = true }
local SNAP_JOBS = { "gsync.snap.cmp", "gsync.snap.rx", "gsync.snap.verify" }

-- Back to idle. Drops the stage and every snapshot job; live tables and the journal are not touched (§8.4).
local function Drop(r)
	for i = 1, #SNAP_JOBS do CommDKP:Slice_Cancel(SNAP_JOBS[i]) end
	r.gen = (r.gen or 0) + 1
	r.state, r.rid, r.sid, r.officer, r.header, r.want, r.stage, r.reason, r.heard, r.cmp, r.recvPrinted, r.q, r.cap, r.decl, r.hdrAt = "idle"
end

-- Timer bound to the current generation: any Drop / transition that bumps r.gen cancels it.
local function Later(sec, fn)
	local r = W.req
	local gen = r.gen
	After(sec, function() if W.req == r and r.gen == gen then fn() end end)
end

local function Bump(r) r.gen = (r.gen or 0) + 1 end

-- AD-89 §7.1: bounded wait whose clock stops while paused(). Caller has already called Bump(r);
-- Later() binds to r.gen, so any transition cancels it.
local function Await(state, limit, paused, fn)
	local r, left = W.req, limit
	local function arm()
		local step = min(left, C.WAIT_TICK)
		Later(step, function()
			if r.state ~= state then return end
			if not paused() then left = left - step end
			if left <= 0 then fn() else arm() end
		end)
	end
	arm()
end

local function Restricted() return CommDKP:IsMessagingRestricted() end

-- A heard decline ends the attempt only here: another officer may still offer.
-- avoiding: the request carries `no`, so a listed officer answers AVOID_DELAY later.
local function AwaitOffer(r, state, avoiding)
	Await(state, C.OFFER_WAIT + (avoiding and C.AVOID_DELAY or 0), Restricted,
		function() W:Fail(r.decl and "declined" or "nooff") end)
end

-- Officers that failed me within AVOID_TTL, most recent first. Expired entries are removed.
local function LiveAvoid()
	local out, now = {}, GetTime()
	for name, at in pairs(W.avoid) do
		if now - at >= C.AVOID_TTL then W.avoid[name] = nil else out[#out + 1] = name end
	end
	table.sort(out, function(a, b)
		if W.avoid[a] ~= W.avoid[b] then return W.avoid[a] > W.avoid[b] end
		return a < b
	end)
	return out
end

-- True when an officer HEAD was heard within OFFICER_SEEN.
local function OfficerSeen()
	local E = GS.Engine
	local now = GetTime()
	for _, h in pairs(E and E.officerHeads or {}) do
		if now - h.at < C.OFFICER_SEEN then return true end
	end
	return false
end

local function SayDeclined(decl)
	W.declSaid = W.declSaid or {}
	local key = decl.officer .. "|" .. decl.code
	if W.declSaid[key] then return end
	W.declSaid[key] = true
	local info = WHY[decl.code]
	Say("GSYNC_REPAIR_DECLINED",
		"Guild Sync: %s is online but cannot send repair data right now (%s). Your data was not changed. It will retry automatically.",
		CommDKP:StripRealm(decl.officer) or decl.officer, L_(info[1], info[2]))
end

-- Failure path (§8.4, §5.3, §9.2; AD-89 §7.3).
-- why: nooff | declined | timeout | silent | cmp | check | sender | size | chain | late | send | SNAK code
function W:Fail(why)
	local r = self.req
	if r.state == "idle" then return end
	local officer, reason, decl = r.officer, r.reason, r.decl
	Drop(r)
	local now = GetTime()
	if why == "late" then
		r.lates = (r.lates or 0) + 1
		if r.lates <= LATE_SILENT then self.nextAt = now + 60; return end  -- silent, short retry, no backoff step
	else
		r.lates = 0
	end
	if why == "declined" then
		if decl then self.avoid[decl.officer] = now end
	elseif officer and AVOIDS[why] then
		self.avoid[officer] = now
	end
	r.fails = (r.fails or 0) + 1
	self.nextAt = now + min(C.REQ_COOLDOWN * 2 ^ (r.fails - 1), C.REQ_BACKOFF_MAX)
	r.lastFail = why
	r.declCode = why == "declined" and decl and decl.code or nil
	local info = WHY[why]
	if why == "declined" then
		if decl then SayDeclined(decl) end
	elseif officer and info then
		Say("GSYNC_REPAIR_FAIL",
			"Guild Sync: the repair from %s did not finish (%s). Your data was not changed. It will retry automatically when an officer is online.",
			CommDKP:StripRealm(officer) or officer, L_(info[1], info[2]))
	elseif why == "nooff" then
		r.nooffs = (r.nooffs or 0) + 1
		if reason == "div" and r.nooffs >= 2 and not self.waitPrinted and not OfficerSeen() then
			self.waitPrinted = true
			Say("GSYNC_REPAIR_WAIT",
				"Guild Sync: no officer is online to repair your DKP data. It will be repaired automatically when an officer is online.")
		end
	end
	Trace("snap: attempt failed (%s)", tostring(why))
end

-- Successful swap (called after S.Commit returned true).
function W:CommitDone()
	local r = self.req
	if r.officer then self.avoid[r.officer] = nil end
	Drop(r)
	r.fails, r.nooffs, r.lates, r.lastFail = 0, 0, 0, nil
	self.nextAt = GetTime() + C.REQ_COOLDOWN
	self.hadDiv, self.startPrinted = false, false
end

-- The headers agree: nothing to fetch (§5.2 step 5).
local function Equal(r)
	local reason = r.reason
	Drop(r)
	r.fails, r.nooffs, r.lates, r.lastFail = 0, 0, 0, nil
	W.nextAt = GetTime() + C.REQ_COOLDOWN
	if reason == "empty" then W.emptyDone = true end
end

------------------------------------------------
-- §5.1 triggers
------------------------------------------------
local function CurrentTablesEmpty()
	local db = core.DB
	local team = tostring(db and db.defaults and db.defaults.CurrentTeam or "0")
	local h = CommDKP:GetGMTeamBucket(CommDKP_DKPHistory, team)
	local l = CommDKP:GetGMTeamBucket(CommDKP_Loot, team)
	return #(h or {}) == 0 and #(l or {}) == 0
end

local function OfficerEpochHeard(st)
	if type(st.attest) == "table" then
		for _, a in pairs(st.attest) do
			if type(a) == "table" and type(a.e) == "number" and a.e >= 1 then return true end
		end
	end
	local E = GS.Engine
	if E and type(E.hints) == "table" then
		for _, h in pairs(E.hints) do
			if type(h) == "table" and h.officer and type(h.e) == "number" and h.e >= 1 then return true end
		end
	end
	return false
end

local function SendReq(r)
	local J, E = GS.Journal, GS.Engine
	local PRM = CommDKP.PRM
	local st = J:Get()
	if not st or J.readOnly or (PRM and PRM.routing) then Drop(r); return end
	local d = { q = r.rid, r = r.reason, e = st.epoch }
	local avoid = LiveAvoid()                           -- AD-89 §7.5
	if st.div and type(st.div.by) == "string" and GS.Trust:IsOfficer(st.div.by) then
		local to = Canon(st.div.by)
		if to and not W.avoid[to] then d.to = to end
	end
	if #avoid > 0 then d.no = { unpack(avoid, 1, min(#avoid, C.AVOID_MAX)) } end
	local function encode()
		local env = E:BuildEnvelope("SREQ", d)
		return env and E:Encode(env)
	end
	local text = encode()
	while text and #text > E.C.MAX_CTL and (d.no or d.to) do       -- oldest names go first, then `to`
		if d.no then
			table.remove(d.no)
			if #d.no == 0 then d.no = nil end
		else
			d.to = nil
		end
		text = encode()
	end
	if not text or #text > E.C.MAX_CTL or not E:SendEncoded("SREQ", text, "NORMAL") then W:Fail("send"); return end
	W.lastSreq = GetTime()
	r.state = "requested"
	r.q = r.rid
	Bump(r)
	AwaitOffer(r, "requested", d.no ~= nil)
end

function W:Arm(reason)
	local r = self.req
	r.state, r.reason, r.rid = "armed", reason, NewId()
	Bump(r)
	Later(Spread(Me() .. r.rid) * C.REQ_JITTER, function() if r.state == "armed" then SendReq(r) end end)
end

local function Join(r, d)
	local q = d.q
	r.state = "joined"
	r.q = type(q) == "string" and #q <= 16 and q:match("^%x+$") and q or nil
	Bump(r)
	AwaitOffer(r, "joined", type(d.no) == "table" and d.no[1] ~= nil)
end

function W:CheckTrigger(src)
	local r = self.req
	if r.state ~= "idle" then return end
	if not (IsInGuild and IsInGuild()) or not core.Initialized then return end
	local J = GS.Journal
	if not J:Ready() then return end
	local PRM = CommDKP.PRM
	if PRM and PRM.routing then return end
	local st = J:Get()
	if not st then return end
	if st.div == nil then self.hadDiv = false end
	local now = GetTime()
	if now < self.nextAt or now < self.lastSreq + C.REQ_COOLDOWN then return end
	local reason
	if st.div ~= nil then
		reason = "div"
	elseif not self.emptyDone and self.officerHeard and CurrentTablesEmpty() and OfficerEpochHeard(st) then
		reason = "empty"
	end
	if reason then self:Arm(reason) end
end

-- J:SetDiverged hook (deferred one frame by Journal).
function W:OnDiverged(why, by)
	local r = self.req
	if not self.hadDiv then                                   -- a new episode: backoff and per-episode prints restart
		self.hadDiv, self.startPrinted = true, false
		self.declSaid = nil
		r.fails, r.nooffs, r.lates = 0, 0, 0
		self.nextAt = min(self.nextAt, self.lastSreq + C.REQ_COOLDOWN)
	end
	self:CheckTrigger("div")
end

-- Arms the 60 s watcher and runs the first trigger check (§5.1).
function W:Start()
	if self.started then return end
	self.started = true
	self:CheckTrigger("login")
	local function watch()
		if not W.started then return end
		W:CheckTrigger("watch")
		After(C.WATCH, watch)
	end
	After(C.WATCH, watch)
end

-- An officer HEAD was heard (§5.3): the first one after a `nooff` (or a busy / queue decline, AD-89 §7.3)
-- shortens the wait, never below the cooldown.
function W:OnOfficerHeard()
	self.officerHeard = true
	local r = self.req
	local passing = r.lastFail == "declined" and (r.declCode == "busy" or r.declCode == "queue")
	if r.state == "idle" and (r.lastFail == "nooff" or passing) then
		r.lastFail = nil
		local delay = Spread(Me() .. "|hd") * C.REQ_JITTER
		local t = max(GetTime() + delay, self.lastSreq + C.REQ_COOLDOWN)
		if t < self.nextAt then
			self.nextAt = t
			After(max(0, t - GetTime()) + 0.1, function() W:CheckTrigger("officer") end)
		end
	end
end

-- True while a repair owns the NEED path (§5.4).
function W:HoldNeed()
	if self.req.state ~= "idle" then return true end
	local ok, st = pcall(GS.Journal.Get, GS.Journal)        -- never lets a store lookup break the NEED path
	return ok and st ~= nil and st.div ~= nil and st.div.why == "gap" or false
end

------------------------------------------------
-- §5.2 offer / header / compare / ack
------------------------------------------------
local function OnOffer(r, d, canon)
	-- AD-89 §7.6 crossed offers: the lower name continues (the officers' own rule), so follow it.
	local crossed = r.state == "offered" and canon < r.officer
	if not crossed and r.state ~= "armed" and r.state ~= "requested" and r.state ~= "joined" then return end
	if type(d) ~= "table" or type(d.sid) ~= "string" or #d.sid > 16 or not d.sid:match("^%x+$") then return end
	if not GS.Trust:IsOfficer(canon) then return end
	r.officer, r.sid, r.state = canon, d.sid, "offered"
	r.heard = nil                                       -- replies heard for another offer do not count
	r.cap = d.nk == 1                                   -- AD-89: this officer sends SNAK if it gives up
	Bump(r)
	Await("offered", r.cap and C.HDR_WAIT_NK or C.HDR_WAIT, CombatOrRestricted,
		function() W:Fail(r.cap and "silent" or "timeout") end)
end

-- AD-89 §4.2: a notice can only end or annotate the current attempt (I-89.2).
local function OnNotice(r, d, canon)
	if type(d) ~= "table" or type(d.w) ~= "string" or #d.w > 8 or not d.w:match("^%l+$") then return end
	if (d.sid == nil) == (d.q == nil) then return end
	local id = d.sid or d.q
	if type(id) ~= "string" or #id > 16 or not id:match("^%x+$") then return end
	local code = NOTICE[d.w] and d.w or "err"
	if d.q then                                                     -- decline
		if (r.state ~= "requested" and r.state ~= "joined") or d.q ~= r.q or not GS.Trust:IsOfficer(canon) then return end
		r.decl = { officer = canon, code = code == "late" and "err" or code }
		return
	end
	local st = r.state                                              -- abandon / late: bound officer and sid only
	if st ~= "offered" and st ~= "comparing" and st ~= "acked" and st ~= "staging" then return end
	if canon ~= r.officer or d.sid ~= r.sid then return end
	if code == "late" and (st ~= "staging" or type(d.to) ~= "string"
		or not CommDKP:SamePlayer(d.to, CommDKP:GetPlayerName())) then return end
	W:Fail(code)
end

local function CmpStep(job, deadline)
	local r = job.state.r
	if W.req ~= r or r.state ~= "comparing" then return true end
	local c, h = r.cmp, r.header
	if c.phase == "digest" then
		if not c.asked then
			if GS.Digest.Request(function(dg) if r.cmp == c then c.dg = dg end end, { fresh = true }) then c.asked = true end
			return false
		end
		if not c.dg then return false end
		c.phase, c.i, c.want, c.cnt = "sections", 1, {}, 0
	end
	while c.i <= #h.sec do
		local sec = h.sec[c.i]
		if not c.cur then
			local kind, team = S.ParseId(sec.id)
			c.kind, c.team = kind, team
			if kind ~= "R" then
				local _
				_, _, c.cur = OpenSection(sec.id)
				if not c.cur then W:Fail("check"); return true end
				c.acc = S.NewSecAcc()
			end
		end
		if c.kind == "R" then
			if c.dg[c.team] ~= h.dg[c.team] then c.want[c.i] = true end
		else
			while true do
				local row = c.cur()
				if row == nil then break end
				S.SecAdd(c.acc, row)
				c.cnt = c.cnt + 1
				if c.cnt >= C.ROWS_PER_CHECK then
					c.cnt = 0
					if CommDKP:Slice_Expired(deadline) then return false end
				end
			end
			if S.SecFinish(c.acc) ~= sec.c then c.want[c.i] = true end
		end
		c.cur = nil
		c.i = c.i + 1
		if c.i <= #h.sec and CommDKP:Slice_Expired(deadline) then return false end
	end
	W:Compared(c.want)
	return true
end

local function SendAck(r)
	if r.state ~= "acked" then return end
	local E = GS.Engine
	local n = #r.header.sec
	local skip = false
	for i = 1, #(r.heard or {}) do                                 -- superset suppression (§5.2 step 5)
		local set = S.MaskDecode(r.heard[i], n)
		if set and S.MaskSuperset(set, r.want) then skip = true; break end
	end
	-- AD-89 §7.7: a 2.0.0 officer sends no late notice; its window has closed unless others asked for enough.
	if not r.cap and GetTime() - r.hdrAt > C.SACK_WINDOW then
		local union = {}
		for i = 1, #(r.heard or {}) do
			local set = S.MaskDecode(r.heard[i], n)
			if set then union = S.MaskOr(union, set) end
		end
		if not S.MaskSuperset(union, r.want) then W:Fail("late"); return end
	end
	if not skip then
		local env = E:BuildEnvelope("SACK", { sid = r.sid, w = S.MaskEncode(r.want, n) })
		local text = env and E:Encode(env)
		if not text or #text > E.C.MAX_CTL or not E:SendEncoded("SACK", text, "NORMAL") then W:Fail("send"); return end
	end
	r.state = "staging"
	Bump(r)
	r.stage = S.NewStage(r.header, r.want, r.officer, r.sid)
	r.lastActive = GetTime()
	if not W.startPrinted then
		W.startPrinted = true
		Say("GSYNC_REPAIR_START",
			"Guild Sync: your DKP data is missing or does not match the guild's. It is being repaired automatically from an online officer.")
	end
	local function idle()                                           -- IDLE clock, paused while restricted (AC-61.7)
		if r.state ~= "staging" then return end
		local now = GetTime()
		if CommDKP:IsMessagingRestricted() or (InCombatLockdown and InCombatLockdown()) then
			r.lastActive = now
		elseif now - r.lastActive >= C.IDLE then
			W:Fail(r.cap and "silent" or "timeout"); return
		end
		Later(10, idle)
	end
	Later(10, idle)
end

function W:Compared(want)
	local r = self.req
	if r.state ~= "comparing" then return end
	if next(want) == nil then Equal(r); return end
	r.want, r.state = want, "acked"
	Bump(r)
	Later(Spread(Me() .. r.sid) * C.SACK_JITTER, function() SendAck(r) end)
end

local function OnHeader(r, d, canon)
	if r.state ~= "offered" or canon ~= r.officer or type(d) ~= "table" or d.sid ~= r.sid then return end
	local st = GS.Journal:Get()
	if not st or not S.ValidateHeader(d, st.epoch, r.sid) then W:Fail("check"); return end
	r.header, r.state, r.cmp = d, "comparing", { phase = "digest" }
	r.hdrAt = GetTime()
	Bump(r)
	Await("comparing", C.CMP_MAX, CombatOrRestricted, function() W:Fail("cmp") end)
	CommDKP:Slice_Run("gsync.snap.cmp", GS.GM(CmpStep), { state = { r = r }, onError = function() W:Fail("check") end })
end

local function OnAck(r, d, canon)
	if not r.sid or type(d) ~= "table" or d.sid ~= r.sid or type(d.w) ~= "string" or #d.w > 64 then return end
	if r.state ~= "offered" and r.state ~= "comparing" and r.state ~= "acked" then return end
	if CommDKP:IsSelf(canon) then return end
	r.heard = r.heard or {}
	if #r.heard < 64 then r.heard[#r.heard + 1] = d.w end
end

------------------------------------------------
-- §7.2 / §7.3 receive, verify (drivers; the data work is in Snapshot.lua)
------------------------------------------------
local function Commit(r)
	if W.req ~= r or r.state ~= "verifying" then return end
	r.state = "committing"
	if type(S.Commit) ~= "function" then                            -- 60D implements S.Commit(stage, header) -> true | false, why
		Trace("snap: no commit hook; stage dropped")
		Drop(r)
		W.nextAt = GetTime() + C.REQ_COOLDOWN
		return
	end
	local ok, res, why = pcall(S.Commit, r.stage, r.header)
	if not ok then Trace("snap: commit error %s", tostring(res)); W:Fail("check")
	elseif res == true then W:CommitDone()
	else W:Fail(why or "check") end
end

local function VerifyJob(job, deadline)
	local r = job.state.r
	if W.req ~= r or r.state ~= "verifying" then job.state.abort = true; return true end
	local ok, why = S.VerifyStep(r.stage, deadline)
	if ok == nil then job.state.abort = true; W:Fail(why); return true end
	return ok
end

local function StartVerify(r)
	r.state = "verifying"
	Bump(r)
	Await("verifying", C.VERIFY_MAX, CombatOrRestricted, function() W:Fail("cmp") end)
	CommDKP:Slice_Run("gsync.snap.verify", GS.GM(VerifyJob), {
		state = { r = r },
		onDone = function(job) if not job.state.abort then Commit(r) end end,
		onError = function() W:Fail("check") end,
	})
end

local function AfterRx(r)
	if W.req ~= r or r.state ~= "staging" then return end
	local st = r.stage
	if st.ncomplete == st.nwant then StartVerify(r); return end
	if st.T and st.nrecv >= st.T and st.rxHead > st.rxTail and not st.cur then W:Fail("late") end    -- my SACK was late
end

local function RxJob(job, deadline)
	local r = job.state.r
	if W.req ~= r or r.state ~= "staging" then return true end
	local res, why = S.RxStep(r.stage, deadline)
	if res == nil then W:Fail(why); return true end
	return res
end

local function OnChunk(r, d, canon)
	if r.state ~= "staging" or canon ~= r.officer or type(d) ~= "table" or d.sid ~= r.sid then return end
	local res, why = S.Accept(r.stage, d, GS.Engine.C.MAX_OP_LARGE + 512)
	if not res then W:Fail(why); return end
	if res == "dup" then return end
	r.lastActive = GetTime()
	if not r.recvPrinted then
		r.recvPrinted = true
		local mins = max(1, ceil((r.stage.T or 1) * 2400 / 254 / 60))
		Say("GSYNC_REPAIR_RECV", "Guild Sync: receiving repair data from %s (about %d min). You can keep playing.",
			CommDKP:StripRealm(r.officer) or r.officer, mins)
	end
	if res == "queued" then
		CommDKP:Slice_Run("gsync.snap.rx", GS.GM(RxJob), {
			state = { r = r }, onDone = function() AfterRx(r) end, onError = function() W:Fail("check") end,
		})
	else
		AfterRx(r)
	end
end

-- Dispatch entry for SREQ / SOFF / SHDR / SACK / SCHK / SNAK: officer side first, then the requester side.
function W:On(kind, d, canon)
	if type(canon) ~= "string" then return end
	if kind == "SREQ" then OnSREQ(d, canon)
	elseif kind == "SOFF" then OnSOFF(d, canon)
	elseif kind == "SACK" then OnSACK(d, canon)
	elseif kind == "SNAK" then OnSNAK(d, canon)
	end
	local r = self.req
	if kind == "SREQ" then
		if r.state == "armed" and not CommDKP:IsSelf(canon) and type(d) == "table" then Join(r, d) end
	elseif kind == "SOFF" then OnOffer(r, d, canon)
	elseif kind == "SHDR" then OnHeader(r, d, canon)
	elseif kind == "SACK" then OnAck(r, d, canon)
	elseif kind == "SCHK" then OnChunk(r, d, canon)
	elseif kind == "SNAK" then OnNotice(r, d, canon)
	end
end
