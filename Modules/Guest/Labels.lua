--[[
	Guild Guest Pass, the Guest Team identity label (AD-91 §8, UX §0.1, CDKP-091 chunk 91-29):
	"team · <guild>" for every place that names a Guest Team to the guest, and its hover tooltip. Team and guild are
	truncated independently, so neither is ever dropped. Display only: never key, sort or de-duplicate by the result
	or by the team name.
	Loads after Widgets; no frames are built at load.
--]]

local _, core = ...
local CommDKP = core.CommDKP
local L = core.L
local W = CommDKP.Widgets

local probe

local function Probe()
	if not probe then
		probe = UIParent:CreateFontString(nil, "OVERLAY")
		probe:SetFontObject(W.FONT.body)
		probe:Hide()
	end
	return probe
end

-- One UTF-8 character off the end.
local function Chop(s) return (s:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")) end

local function Names(team, guild)
	return W.StripEscapes(team), W.StripEscapes(guild)
end

-- text, truncated. `width` is the room for the whole label (nil or <= 0: never truncated). `fs` is the FontString
-- that will show it, so measuring uses its font; it is left holding the returned text. Without `fs`: the body font.
function CommDKP:GuestTeamLabel(team, guild, width, fs)
	team, guild = Names(team, guild)
	local format = L["GUEST_LABEL"] or "%s · <%s>"
	fs = fs or Probe()
	local function measure(s) fs:SetText(s); return W.NaturalWidth(fs) end

	local text, truncated = format:format(team, guild), false
	if width and width > 0 and measure(text) > width then
		-- The separator is what is left once the two measured parts, team and "<guild>", are taken out.
		local free = math.max(0, width - (measure(format:format("", "")) - measure("<>")))
		local function fit(name, max, wrap)
			local cut, out = name, name
			while measure(wrap:format(out)) > max do
				local shorter = Chop(cut)
				if shorter == "" then break end          -- one character always stays
				cut = shorter
				out = (cut:gsub("%s+$", "")) .. "…"
			end
			truncated = truncated or out ~= name
			return out
		end
		-- Half each; a shorter part gives its spare room to the other.
		local half = free / 2
		local a = fit(team, math.max(half, free - measure("<" .. guild .. ">")), "%s")
		local b = fit(guild, math.max(half, free - measure(a)), "<%s>")
		text = format:format(a, b)
	end
	fs:SetText(text)
	return text, truncated
end

-- "Guild Guest: team (guild)", both names in full.
function CommDKP:GuestTeamTooltipText(team, guild)
	return (L["GUEST_TT_LABEL"] or "Guild Guest: %s (%s)"):format(Names(team, guild))
end

-- For a truncated label (and markers that always explain themselves). The caller hides GameTooltip on leave.
function CommDKP:ShowGuestTeamTooltip(owner, team, guild, anchor)
	GameTooltip:SetOwner(owner, anchor or "ANCHOR_BOTTOM")
	GameTooltip:SetText(CommDKP:GuestTeamTooltipText(team, guild))
	GameTooltip:Show()
end
