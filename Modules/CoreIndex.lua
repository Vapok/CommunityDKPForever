--[[
  Modules/CoreIndex.lua  (AD-55 / CDKP-050, chunk 55A)
  Session-only indexes and caches: guild roster cache, rank-flag cache, ValidateSender memo,
  GetTable realm/guild key cache, per-bucket hash indexes. Nothing here is ever written to a SavedVariable.
  Load order: directly after Core.lua. Headless-loadable: no WoW API is touched at load time.
]]
local _, core = ...
local CommDKP = core.CommDKP

local ROSTER_DEBOUNCE = 0.5      -- s, trailing debounce for GUILD_ROSTER_UPDATE
local NAME_MEMO_CAP   = 4096     -- NormalizeName memo cap (the memo itself lives in Core.lua, AD-55 §3.1.5)
core.NameNormMemoCap = core.NameNormMemoCap or NAME_MEMO_CAP

local type, tostring, tonumber, ipairs, pairs, setmetatable, pcall = type, tostring, tonumber, ipairs, pairs, setmetatable, pcall

local function isSecret(v)
  return issecretvalue ~= nil and issecretvalue(v) and true or false
end

local function wipeMap(t) for k in pairs(t) do t[k] = nil end end

-------------------------------------------------
-- 3.1 Guild roster cache
-------------------------------------------------
local R = { built = false, dirty = true, dirtyAt = 0, gen = 0, rev = 0, count = 0,
            byName = {}, byLower = {}, byFirstLower = {} }

-- 3.2 rank flags (declared early: Rebuild invalidates them)
local flagCache, flagRev = {}, 0

function CommDKP:InvalidateRankFlags()
  wipeMap(flagCache)
  flagRev = flagRev + 1
end

local memo = { map = {}, rosterRev = nil, flagRev = nil, wlRef = nil, wlLen = 0, wlCopy = {} }

function CommDKP:InvalidateSenderCache()
  wipeMap(memo.map)
  memo.rosterRev, memo.flagRev, memo.wlRef = nil, nil, nil
end

local function wipeRoster()
  wipeMap(R.byName); wipeMap(R.byLower); wipeMap(R.byFirstLower)
  R.count = 0
end

local function Rebuild()
  wipeRoster()
  local n = GetNumGuildMembers() or 0
  local count = 0
  for i = 1, n do
    local name, rankName, rankIndex, _, _, _, _, _, online = GetGuildRosterInfo(i)
    if type(name) == "string" and not isSecret(name) then
      local k = CommDKP:NormalizeName(name)
      if k and k ~= "" then
        if isSecret(rankIndex) or type(rankIndex) ~= "number" then rankIndex = nil end
        if isSecret(rankName) or type(rankName) ~= "string" then rankName = nil end
        local isOnline = false
        if not isSecret(online) and online then isOnline = true end
        local first = k:match("^(%S+)") or k
        local entry = { fullName = k, firstName = first, rankIndex = rankIndex, rankName = rankName,
                        online = isOnline, rosterIndex = i }
        count = count + 1
        if R.byName[k] == nil then R.byName[k] = entry end
        local lk = k:lower()
        if R.byLower[lk] == nil then R.byLower[lk] = entry end
        local fl = first:lower()
        local cur = R.byFirstLower[fl]
        if cur == nil then R.byFirstLower[fl] = k
        elseif cur ~= k then R.byFirstLower[fl] = false end
      end
    end
  end
  R.count = count
  R.built = true
  R.dirty = false
  R.rev = R.rev + 1
  CommDKP:InvalidateRankFlags()
end

function CommDKP:GuildRoster_Get()
  if not IsInGuild() then return R end
  if not R.built then
    Rebuild()
  elseif R.count == 0 and (GetNumGuildMembers() or 0) > 0 then
    Rebuild()
  elseif R.dirty and GetTime() - R.dirtyAt >= ROSTER_DEBOUNCE then
    Rebuild()
  end
  return R
end

function CommDKP:GuildRoster_Lookup(name)
  local n = CommDKP:NormalizeName(name)
  if not n then return nil end
  return CommDKP:GuildRoster_Get().byName[n]
end

function CommDKP:GuildRoster_Invalidate(reason, immediate)
  if immediate then
    wipeRoster()
    R.built = false
    R.dirty = true
    R.rev = R.rev + 1
    return
  end
  R.dirty = true
  R.dirtyAt = GetTime()
  R.gen = R.gen + 1
  if C_Timer and C_Timer.After then
    local gen = R.gen
    C_Timer.After(ROSTER_DEBOUNCE, function()
      if R.gen == gen and R.dirty and IsInGuild() then Rebuild() end
    end)
  end
end

function CommDKP:GuildRoster_GetRev() return R.rev end

-------------------------------------------------
-- 3.2 Rank flags + ValidateSender memo
-------------------------------------------------
function CommDKP:GetRankOfficerFlag(rankIndex1)
  if rankIndex1 == nil then return nil end
  local c = flagCache[rankIndex1]
  if c ~= nil then return c end
  local ok, flags = pcall(function()
    return C_GuildInfo and C_GuildInfo.GuildControlGetRankFlags and C_GuildInfo.GuildControlGetRankFlags(rankIndex1)
  end)
  if ok and type(flags) == "table" and flags[12] ~= nil then
    local v = flags[12] and true or false
    flagCache[rankIndex1] = v
    return v
  end
  return nil
end

local function memoValid(wl)
  if memo.rosterRev ~= R.rev or memo.flagRev ~= flagRev or memo.wlRef ~= wl then return false end
  local n = #wl
  if memo.wlLen ~= n then return false end
  local copy = memo.wlCopy
  for i = 1, n do
    if wl[i] ~= copy[i] then return false end
  end
  return true
end

function CommDKP:SenderMemo_Get(sender, wl)
  if type(wl) ~= "table" then return nil end
  if not memoValid(wl) then
    CommDKP:InvalidateSenderCache()
    return nil
  end
  return memo.map[sender]
end

function CommDKP:SenderMemo_Put(sender, wl, result)
  if type(wl) ~= "table" then return end
  if not memoValid(wl) then
    wipeMap(memo.map)
    wipeMap(memo.wlCopy)
    local n = #wl
    for i = 1, n do memo.wlCopy[i] = wl[i] end
    memo.wlRef, memo.wlLen = wl, n
    memo.rosterRev, memo.flagRev = R.rev, flagRev
  end
  memo.map[sender] = result and true or false
end

-------------------------------------------------
-- 3.3 Table key cache
-------------------------------------------------
core.TableKeyRev = core.TableKeyRev or 0

function CommDKP:GetTableKeys()
  local inG = IsInGuild() and true or false
  local tk = core.TableKeys
  if tk and tk.inGuild == inG then return tk.realm, tk.guild end
  local realm = CommDKP:GetRealmName()
  local guild = CommDKP:GetGuildName()
  local L = core.L
  local faction = core.FactionName
  if type(faction) == "string" and faction ~= "" and not (L and (guild == L["NOGUILD"] or guild == L["NOTINGUILD"])) then
    core.TableKeys = { realm = realm, guild = guild, inGuild = inG }
    core.TableKeyRev = core.TableKeyRev + 1
  end
  return realm, guild
end

function CommDKP:InvalidateTableKeys(reason)
  core.TableKeys = nil
  core.TableKeyRev = core.TableKeyRev + 1
end

function CommDKP:GetTableKeyRev() return core.TableKeyRev end

function CommDKP:GetTeamBuckets(teamIndex)
  return CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex),
         CommDKP:GetTable(CommDKP_Loot, true, teamIndex),
         CommDKP:GetTable(CommDKP_DKPHistory, true, teamIndex)
end

-------------------------------------------------
-- 3.4 Per-bucket hash indexes
-------------------------------------------------
local IDX = setmetatable({}, { __mode = "k" })   -- [rows] = { [field] = rec }
local epoch = 0
local STAMP = setmetatable({}, { __mode = "k" })   -- AD-61: [rows] = { epoch, n, first, last, ver }
local HIDX  = setmetatable({}, { __mode = "k" })   -- AD-61: [rows] = history index rec

local function keyOK(key)
  local t = type(key)
  if t == "string" then
    if isSecret(key) then return false end
    return key:sub(1, 2) ~= "__"
  end
  return t == "number" and not isSecret(key)
end

local function build(rows, field)
  core.IndexBuilds = (core.IndexBuilds or 0) + 1   -- D-58.2: session-only test probe
  local n = #rows
  local map, dup = {}, {}
  for i = 1, n do
    local row = rows[i]
    if type(row) == "table" then
      local key = row[field]
      if keyOK(key) then
        if map[key] == nil then map[key] = row else dup[key] = true end
      end
    end
  end
  local rec = { epoch = epoch, n = n, first = rows[1], last = rows[n], map = map, dup = dup }
  local per = IDX[rows]
  if not per then per = {}; IDX[rows] = per end
  per[field] = rec
  return rec
end

local function valid(rec, rows)
  local n = rec.n
  return rec.epoch == epoch and #rows == n and rows[1] == rec.first and rows[n] == rec.last
end

local function getRec(rows, field)
  local per = IDX[rows]
  local rec = per and per[field]
  if rec and valid(rec, rows) then return rec end
  return build(rows, field)
end

local function buildCI(rec, rows, field)
  local ci = {}
  for i = 1, rec.n do
    local row = rows[i]
    if type(row) == "table" then
      local key = row[field]
      if type(key) == "string" and keyOK(key) then
        local lk = key:lower()
        if ci[lk] == nil then ci[lk] = row end
      end
    end
  end
  rec.ci = ci
  return ci
end

local function fnAdd(fn, player)
  if player:find(" ", 1, true) then
    local fl = (player:match("^(%S+)") or player):lower()
    local cur = fn[fl]
    if cur == nil then fn[fl] = player elseif cur ~= player then fn[fl] = false end
  end
end

local function buildFN(rec, rows)
  local fn = {}
  for i = 1, rec.n do
    local row = rows[i]
    if type(row) == "table" then
      local p = row.player
      if type(p) == "string" and keyOK(p) then fnAdd(fn, p) end
    end
  end
  rec.fn = fn
  return fn
end

local function dropRec(rows, field)
  local per = IDX[rows]
  if per then per[field] = nil end
end

function CommDKP:Index_FindRow(rows, field, key, wantPos)
  if type(rows) ~= "table" or field == nil or not keyOK(key) then return nil end
  for attempt = 1, 2 do
    local rec = getRec(rows, field)
    local hit = rec.map[key]
    if hit == nil then return nil end
    if hit[field] == key then
      if not wantPos then return hit end
      local pos = rec.pos
      if not pos then
        pos = {}
        for i = 1, rec.n do
          local r = rows[i]
          if type(r) == "table" and pos[r] == nil then pos[r] = i end
        end
        rec.pos = pos
      end
      local p = pos[hit]
      if p and rows[p] == hit then return hit, p end
    end
    if attempt == 1 then dropRec(rows, field) end   -- in-place edit guard: rebuild once and retry
  end
  return nil
end

function CommDKP:Index_FindRowCI(rows, field, key)
  if type(rows) ~= "table" or field == nil or type(key) ~= "string" or isSecret(key) then return nil end
  local lk = key:lower()
  if lk:sub(1, 2) == "__" then return nil end
  for attempt = 1, 2 do
    local rec = getRec(rows, field)
    local ci = rec.ci or buildCI(rec, rows, field)
    local hit = ci[lk]
    if hit == nil then return nil end
    local v = hit[field]
    if type(v) == "string" and v:lower() == lk then return hit end
    if attempt == 1 then dropRec(rows, field) end
  end
  return nil
end

function CommDKP:Index_FindPlayer(rows, name)
  local n = CommDKP:NormalizeName(name)
  if not n then return nil end
  return CommDKP:Index_FindRow(rows, "player", n)
end

function CommDKP:Index_FindByIndex(rows, idx)
  return CommDKP:Index_FindRow(rows, "index", idx)
end

function CommDKP:Index_FirstNameOwner(rows, firstLower)
  if type(rows) ~= "table" or type(firstLower) ~= "string" or isSecret(firstLower) then return nil end
  local rec = getRec(rows, "player")
  local fn = rec.fn or buildFN(rec, rows)
  return fn[firstLower]
end

function CommDKP:Index_Touch(rows)
  if rows ~= nil then IDX[rows] = nil; STAMP[rows] = nil; HIDX[rows] = nil else epoch = epoch + 1 end
end

function CommDKP:Index_NoteInsert(rows, row, pos)
  local per = type(rows) == "table" and IDX[rows]
  if not per then return end
  local n = #rows
  local appended = (pos == nil or pos == n)
  for field, rec in pairs(per) do
    if rec.epoch ~= epoch or rec.n + 1 ~= n then
      per[field] = nil
    else
      local ok = true
      local key = type(row) == "table" and row[field]
      if keyOK(key) then
        if rec.map[key] == nil then
          rec.map[key] = row
        elseif appended then
          rec.dup[key] = true
        else
          ok = false                      -- a non-append duplicate may displace the first-wins row
        end
        if ok and rec.ci and type(key) == "string" then
          local lk = key:lower()
          if rec.ci[lk] == nil then rec.ci[lk] = row elseif not appended then ok = false end
        end
        if ok and rec.fn and field == "player" and type(key) == "string" then fnAdd(rec.fn, key) end
      end
      if ok then
        rec.n, rec.first, rec.last, rec.pos = n, rows[1], rows[n], nil
      else
        per[field] = nil
      end
    end
  end
end

function CommDKP:Index_NoteRemove(rows, row)
  local per = type(rows) == "table" and IDX[rows]
  if not per then return end
  local n = #rows
  for field, rec in pairs(per) do
    if rec.epoch ~= epoch or rec.n - 1 ~= n then
      per[field] = nil
    else
      local key = type(row) == "table" and row[field]
      local drop = false
      if keyOK(key) then
        if rec.map[key] == row then
          if rec.dup[key] then drop = true else rec.map[key] = nil end
        end
        rec.ci, rec.fn = nil, nil
      end
      if drop then
        per[field] = nil
      else
        rec.n, rec.first, rec.last, rec.pos = n, rows[1], rows[n], nil
      end
    end
  end
end

local GROUP_FIELDS = { class = true, spec = true, rank = true, rankName = true, role = true }

function CommDKP:Index_BuildGroups(rows, field)
  local groups = {}
  if type(rows) ~= "table" or not GROUP_FIELDS[field] then return groups end
  for i = 1, #rows do
    local row = rows[i]
    if type(row) == "table" then
      local v = row[field]
      if v ~= nil and not isSecret(v) and keyOK(v) then
        local g = groups[v]
        if not g then g = {}; groups[v] = g end
        g[#g + 1] = row
      end
    end
  end
  return groups
end

-------------------------------------------------
-- 3.6 Row-set stamps + history indexes (AD-61 / CDKP-052)
-- Session-only. Weak-keyed by row-set identity; Index_Touch clears STAMP + HIDX (I-61.5/I-61.6).
-------------------------------------------------
local stampSeq = 0
core.HistProbe = core.HistProbe or {}   -- session-only test probes (never persisted, never read by addon logic)

-- O(1). Changes whenever epoch, #rows, rows[1] or rows[#rows] changed, or Index_Touch(rows) ran.
function CommDKP:Index_Stamp(rows)
  if type(rows) ~= "table" then return 0 end
  local n = #rows
  local s = STAMP[rows]
  if s and s.epoch == epoch and s.n == n and s.first == rows[1] and s.last == rows[n] then return s.ver end
  stampSeq = stampSeq + 1
  if not s then s = {}; STAMP[rows] = s end
  s.epoch, s.n, s.first, s.last, s.ver = epoch, n, rows[1], rows[n], stampSeq
  return stampSeq
end

-- Class colour hex via the AD-55 CI `player` index (D-61.1: matches the `player` field only).
function CommDKP:ClassHexFor(name, rows)
  if type(name) ~= "string" or isSecret(name) then return "ff444444" end
  rows = rows or CommDKP:GetTable(CommDKP_DKPTable, true)
  local row = CommDKP:Index_FindRowCI(rows, "player", name)
  local c = row and CommDKP:GetCColors(row.class)
  return (type(c) == "table" and c.hex) or "ff444444"
end

local function addTo(map, key, e)
  local arr = map[key]
  if not arr then arr = {}; map[key] = arr end
  if arr[#arr] ~= e then arr[#arr + 1] = e end   -- at most once per key per entry
end

local function indexEntry(rec, e)
  if type(e) ~= "table" then return end
  if rec.kind == "dkp" then
    local players = e.players
    if type(players) == "string" and not isSecret(players) then
      for tok in players:gmatch("([^,]*),") do
        if tok ~= "" and keyOK(tok) then addTo(rec.byPlayer, tok:lower(), e) end
      end
    end
  else
    local p, it = e.player, e.loot
    if type(p) == "string" and keyOK(p) then addTo(rec.byPlayer, p:lower(), e) end
    if type(it) == "string" and keyOK(it) then addTo(rec.byItem, it, e) end
  end
end

-- Returns a valid rec for rows (validity, prepend catch-up, or rebuild).
local function histRec(rows, kind)
  local ver = CommDKP:Index_Stamp(rows)
  local rec = HIDX[rows]
  if rec and rec.kind == kind then
    if rec.ver == ver then return rec end
    local n = #rows
    local k = n - rec.n
    if rec.epoch == epoch and k > 0 and rows[k + 1] == rec.first and rows[n] == rec.last then
      for i = k, 1, -1 do indexEntry(rec, rows[i]) end
      rec.n, rec.first, rec.last, rec.ver = n, rows[1], rows[n], ver
      core.HistProbe.idxCatchup = (core.HistProbe.idxCatchup or 0) + 1
      return rec
    end
  end
  local n = #rows
  rec = { kind = kind, epoch = epoch, n = n, first = rows[1], last = rows[n], ver = ver, byPlayer = {} }
  if kind == "loot" then rec.byItem = {} end
  for i = n, 1, -1 do indexEntry(rec, rows[i]) end   -- RTO: oldest-in-table first
  HIDX[rows] = rec
  core.HistProbe.idxBuild = (core.HistProbe.idxBuild or 0) + 1
  return rec
end

function CommDKP:HistIndex_DKP(hist)
  if type(hist) ~= "table" then return {}, 0 end
  local rec = histRec(hist, "dkp")
  return rec.byPlayer, rec.ver
end

function CommDKP:HistIndex_Loot(loot)
  if type(loot) ~= "table" then return {}, {}, 0 end
  local rec = histRec(loot, "loot")
  return rec.byPlayer, rec.byItem, rec.ver
end

-- Newest-first insert position: 1 when date >= head (live ops), else first row strictly older.
function CommDKP:History_InsertPos(rows, date)
  local key = tonumber(date) or -1
  local n = #rows
  if n == 0 or key >= (tonumber(rows[1].date) or -1) then return 1 end
  local lo, hi = 2, n + 1
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    if (tonumber(rows[mid].date) or -1) < key then hi = mid else lo = mid + 1 end
  end
  return lo
end

local function NewestFirst(a, b) return (tonumber(a.date) or -1) > (tonumber(b.date) or -1) end

-- Linear newest-first check; sorts only on an inversion. Returns true when it sorted.
function CommDKP:History_EnsureSorted(rows)
  if type(rows) ~= "table" then return false end
  local prev = math.huge
  for i = 1, #rows do
    local r = rows[i]
    local d = type(r) == "table" and (tonumber(r.date) or -1) or -1
    if d > prev then
      table.sort(rows, NewestFirst)
      CommDKP:Index_Touch(rows)   -- I-61.5
      core.HistProbe.sorts = (core.HistProbe.sorts or 0) + 1
      return true
    end
    prev = d
  end
  return false
end

-------------------------------------------------
-- 3.5 Shared time-slice runner (AD-56 / CDKP-051 §3)
-- No frames; driven by C_Timer.After(0, tick). Headless-safe: with no C_Timer or no
-- debugprofilestop() every job runs to completion synchronously.
-------------------------------------------------
local SLICE_MS = 6                 -- per-frame budget (ms) shared by all running jobs
local JOBS, ORDER = {}, {}         -- [key] = job ; ORDER = jobs in start order
local tickPending = false

local function sliceHandler(e)
  if debug and debug.traceback then return debug.traceback(tostring(e), 2) end
  return e
end

local function sliceReport(err)
  local h = geterrorhandler and geterrorhandler()
  if h then h(err) end
end

function CommDKP:Slice_Deadline()
  if type(debugprofilestop) ~= "function" then return math.huge end
  return debugprofilestop() + SLICE_MS
end

function CommDKP:Slice_Expired(deadline)
  return deadline ~= math.huge and type(debugprofilestop) == "function" and debugprofilestop() >= deadline
end

function CommDKP:Slice_IsRunning(key)
  local job = JOBS[key]
  return job ~= nil and job.running == true
end

function CommDKP:Slice_Cancel(key)
  local job = JOBS[key]
  if job then job.running = false; JOBS[key] = nil end
end

local function runJob(job, deadline)
  local ok, done = xpcall(function() return job.step(job, deadline) end, sliceHandler)
  if not ok then
    job.running = false
    if job.onError then pcall(job.onError, job, done) end
    sliceReport(done)
  elseif done then
    job.running = false
    if job.onDone then
      local ok2, err = xpcall(function() job.onDone(job) end, sliceHandler)
      if not ok2 then sliceReport(err) end
    end
  end
end

local function sliceCompact()
  local keep = {}
  for i = 1, #ORDER do
    local job = ORDER[i]
    if job.running then keep[#keep + 1] = job
    elseif JOBS[job.key] == job then JOBS[job.key] = nil end
  end
  for i = 1, #ORDER do ORDER[i] = nil end
  for i = 1, #keep do ORDER[i] = keep[i] end
end

local tick
local function schedule()
  if #ORDER == 0 then return end
  if C_Timer and C_Timer.After then
    if not tickPending then tickPending = true; C_Timer.After(0, tick) end
  else
    while #ORDER > 0 do tick() end   -- no timer: finish synchronously
  end
end

tick = function()
  tickPending = false
  local deadline = CommDKP:Slice_Deadline()
  local i = 1
  while i <= #ORDER and not CommDKP:Slice_Expired(deadline) do
    local job = ORDER[i]
    if job.running then runJob(job, deadline) end
    i = i + 1
  end
  sliceCompact()
  if #ORDER > 0 and C_Timer and C_Timer.After and not tickPending then
    tickPending = true
    C_Timer.After(0, tick)
  end
end

function CommDKP:Slice_Run(key, step, opts)
  local cur = JOBS[key]
  if cur and cur.running then return cur, false end
  opts = opts or {}
  local job = { key = key, step = step, state = opts.state or {}, onDone = opts.onDone,
                onError = opts.onError, running = true }
  JOBS[key] = job
  ORDER[#ORDER + 1] = job
  if opts.immediate then
    runJob(job, CommDKP:Slice_Deadline())
    sliceCompact()
  end
  schedule()
  return job, true
end

-------------------------------------------------
-- AD-56 §4.2: direct GM team bucket read (bypasses PRM routing)
-------------------------------------------------
function CommDKP:GetGMTeamBucket(sv, team, create)
  if type(sv) ~= "table" then return nil end
  if not IsInGuild() then return sv[core.defaultTable] end
  local realm, guild = CommDKP:GetTableKeys()
  local r = sv[realm]
  local g = type(r) == "table" and r[guild]
  if type(g) ~= "table" then return nil end
  local b = g[team]
  if b == nil and create then b = {}; g[team] = b end
  return type(b) == "table" and b or nil
end
