--[[
	GuildSync snapshot wire / state machines (AD-60 §5/§6, CDKP-061).
	Chunk 60A: STUB only. Module table + constants alias + no-op entry points so Engine hooks (60B) are safe to call.
	Requester / officer state machines arrive in chunks 60B-60D.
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

-- Dispatch entry for SREQ / SOFF / SHDR / SACK / SCHK (no-op until 60C).
function W:On(kind, d, canon)
end

-- True while a snapshot repair owns the NEED path (§5.4). Stub: never holds.
function W:HoldNeed()
	return false
end

-- Arms the watcher and the first trigger check (§5.1). Stub: no-op.
function W:Start()
end
