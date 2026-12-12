-- SpecTier.lua: MS/OS tier helper and `!bid` parser (AD-73 §3.1, §7, §8, §11.2). Pure Lua 5.1:
-- no frames, no core.DB reads, no globals. Secret-safe. Load order: immediately before Modules/RollRules.lua.
local _, core = ...
local CommDKP = core.CommDKP
local T = {}
CommDKP.SpecTier = T

local type, tonumber = type, tonumber
local huge = math.huge

local function secret(v)
	return issecretvalue ~= nil and issecretvalue(v) or false
end

-- "MS" | "OS" for the two canonical strings; nil for anything else (Secret, other types, other casing).
function T.Norm(v)
	if type(v) ~= "string" or secret(v) then return nil end
	if v == "MS" or v == "OS" then return v end
	return nil
end

-- 1 = MS (and nil / legacy / non-canonical), 2 = OS.
function T.Rank(e)
	return (type(e) == "table" and T.Norm(e.spec) == "OS") and 2 or 1
end

-- Looting Modes toggle, read-time default ON.
function T.Enabled(modes)
	return type(modes) == "table" and modes.EnableMsOs ~= false
end

-- Tier first, then the unchanged mode comparator `inner(a, b)`.
function T.Compare(a, b, inner)
	local ra, rb = T.Rank(a), T.Rank(b)
	if ra ~= rb then return ra < rb end
	return inner(a, b)
end

local function isExcept(e, exceptName)
	if exceptName == nil then return false end
	if CommDKP.SamePlayer then return CommDKP:SamePlayer(e.player, exceptName) and true or false end
	return e.player == exceptName
end

-- Best entry under Compare, skipping the entry for exceptName. O(B).
function T.Best(list, inner, exceptName)
	local best
	for _, e in ipairs(list or {}) do
		if type(e) == "table" and not isExcept(e, exceptName)
			and (best == nil or T.Compare(e, best, inner)) then
			best = e
		end
	end
	return best
end

-- Same, restricted to one rank.
function T.BestInTier(list, inner, rank, exceptName)
	local best
	for _, e in ipairs(list or {}) do
		if type(e) == "table" and T.Rank(e) == rank and not isExcept(e, exceptName)
			and (best == nil or T.Compare(e, best, inner)) then
			best = e
		end
	end
	return best
end

-- `!bid` grammar (AD-73 §7.1). The caller checks the "!bid" prefix; `rest` follows the first space.
-- Returns { kind = plain|amount|spec|specamount|cancel|bad, amount, spec, sawSpec, why }.
function T.ParseBid(text)
	local p = { kind = "bad", sawSpec = false }
	if type(text) ~= "string" then p.why = "unknown"; return p end
	if secret(text) then p.why = "secret"; return p end
	local sp = text:find(" ", 1, true)
	local rest = sp and text:sub(sp + 1) or nil
	local amount, spec, cancel, nTok, why
	if rest then
		for tok in rest:gmatch("%S+") do
			nTok = (nTok or 0) + 1
			local l = tok:lower()
			if l == "ms" or l == "os" then
				p.sawSpec = true
				if spec then why = why or "dup_spec" else spec = l:upper() end
			elseif l == "cancel" then
				if cancel then why = why or "unknown" end
				cancel = true
			else
				local n = tonumber(tok)
				if n == nil or n ~= n or n == huge or n == -huge then
					why = why or "unknown"
				elseif amount ~= nil then
					why = why or "dup_amount"
				else
					amount = n
				end
			end
		end
	end
	if cancel and (nTok or 0) > 1 then why = why or "cancel_mixed" end
	if why then p.why = why; return p end
	if cancel then p.kind = "cancel"; return p end
	p.amount, p.spec = amount, spec
	if amount and spec then p.kind = "specamount"
	elseif amount then p.kind = "amount"
	elseif spec then p.kind = "spec"
	else p.kind = "plain" end
	return p
end
