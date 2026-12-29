--[[
	Guild Guest Pass, guest side calendar (AD-91 §8, UX §3.6, CDKP-091 chunk 91-40): the "guest" source and its
	describe / navState / open handlers for the PRM Calendar overlay and Raid Detail. A schedule comes from the
	synced record (rec.info.sched), which carries no author or timestamps, so TeamInfo.ValidBaseInfo never applies.
	Loads after Guest.GuestOverview.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local PRM = CommDKP.PRM
local L = core.L
local Guest = CommDKP.Guest
local Store = Guest.Store
local W = CommDKP.Widgets
local Overlay = PRM.CalendarOverlay

local SOURCE = "guest"
local DAY_MIN = 1440

local function Plain(s)
	if type(s) ~= "string" or (issecretvalue and issecretvalue(s)) then return "" end
	return W.StripEscapes(s)
end

local function Within(v, low, high)
	return type(v) == "number" and not (issecretvalue and issecretvalue(v)) and v >= low and v <= high
end

local function Schedule(rec)
	local sched = type(rec.info) == "table" and rec.info.sched
	return type(sched) == "table" and sched or nil
end

local function Collect(add)
	for _, gid in ipairs(Store:ListHeld()) do
		local rec = Store:GetTeam(gid)
		local sched = Schedule(rec)
		if sched and type(sched.slots) == "table" then
			local name, sub = Plain(rec.meta.name), "<" .. Plain(rec.guild) .. ">"
			for _, slot in ipairs(sched.slots) do
				-- the officer's rows are only type checked on the way in: ranges are checked here
				if type(slot) == "table" and Within(slot.startMin, 0, DAY_MIN - 1) then
					add({ day = slot.day, startMin = slot.startMin,
						durMin = Within(slot.durMin, 1, DAY_MIN) and slot.durMin or nil, label = Plain(slot.label),
						teamName = name, teamId = gid, isGuild = false, sub = sub, glyph = "banner" })
				end
			end
		end
	end
end

local function Describe(gid)
	local rec = Store:Held(gid) and Store:GetTeam(gid)
	if not rec then return nil end
	local sched = Schedule(rec)
	return {
		note = sched and sched.note,
		subtitle = L.GUEST_CALENDAR:format(Plain(rec.guild)),
		ctaTip = L.CAL_DETAIL_CTA_TT_GUILD,
	}
end

local function SwitchNeeded(gid)
	return not (PRM.uiMode == "PRM" and PRM:GetActiveContext().teamId == gid)
end

local function NavState(gid)
	if not Store:Held(gid) then return "failed", "overview" end
	local Detail = PRM.CalendarDetail
	local state = Detail and Detail.WindowState()
	if state then return state, "overview" end
	if PRM:IsContextLocked() and SwitchNeeded(gid) then return "locked", "overview" end
	return "ok", "overview"
end

local function Open(gid)
	local state = NavState(gid)
	if state ~= "ok" then return false, state end
	if SwitchNeeded(gid) then
		local ok, why = CommDKP:SetUIMode("PRM", { teamId = gid, persist = true })
		if not ok and why ~= "same" then return false, why == "locked" and why or "failed" end
	end
	local Detail = PRM.CalendarDetail
	if not Detail then return false, "loading" end
	return Detail.OpenMainOnTab8()
end

Overlay.RegisterSource(SOURCE, Collect)
Overlay.RegisterHandlers(SOURCE, { describe = Describe, navState = NavState, open = Open })

-- a removed Pass takes its chips off an open Calendar (a new snapshot repaints from Pull)
hooksecurefunc(Store, "Wipe", function() Overlay:Refresh() end)
