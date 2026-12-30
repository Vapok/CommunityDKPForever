local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;
local LibDD = LibStub:GetLibrary("LibUIDropDownMenu-4.0");   -- the roster right-click menuFrame stays on LibDD (Q4)
local W = CommDKP.Widgets

local SelectedRow = 0;        -- sets the row that is being clicked

-- UX §12.2.10: stripe / hover come from W.StyleRow; selection is W.SetRowSelected (bg3 fill + 1 px trim edge).
-- The row keeps a transparent normal texture because DKPTable_Update still raises its alpha for the player's own
-- row (GetNormalTexture():SetAlpha(0.8)); that faint bronze "self" band is unchanged.
local ROW_FILL = "Interface\\Buttons\\WHITE8X8"
local TEX_PIPS = "Interface\\AddOns\\CommunityDKPForever\\Media\\Textures\\cdkp-pip-states"

-- AD-40 §6.3: Community Teams tints the stripe and hover fills. A row never painted that way is left untouched.
local function PaintRowKit(row)
	local f, Theme = CommDKP.UIConfig, CommDKP.Theme
	local prm = f ~= nil and f.cdkpIsPRM == true
	if not (Theme and row.cdkpStripe and (prm or row.cdkpPRMRow)) then return end
	row.cdkpStripe:SetColorTexture(unpack(Theme:Kit(prm and "prmBgRowAlt" or "stripe", false)))
	row.cdkpHover:SetColorTexture(unpack(Theme:Kit(prm and "prmBgRowHover" or "bg3", false)))
	row.cdkpPRMRow = prm or nil
end

-- AD-43 §5.1 (CDKP-037): the row's addon / "!bid only" glyph tint; the accent colour is read at paint time.
local function PaintFlagTint(row)
	if not (row.Flag and row.cdkpState) then return end
	if row.cdkpState == "joined" then
		row.Flag:SetVertexColor(CommDKP.Theme:Color("prm"))
	else
		row.Flag:SetVertexColor(W.Colour(row.cdkpState == "bid" and "textMuted" or "warning"))
	end
end

-- Theme painter (reads `owner` only): the Community Teams table fill, created on first use, and the rows.
local function PaintTableKit(owner, Theme)
	local f = CommDKP.UIConfig
	local prm = f ~= nil and f.cdkpIsPRM == true
	if prm and not owner.cdkpPRMBg then
		owner.cdkpPRMBg = owner:CreateTexture(nil, "BACKGROUND")
		owner.cdkpPRMBg:SetAllPoints()
	end
	if owner.cdkpPRMBg then
		if prm then owner.cdkpPRMBg:SetColorTexture(unpack(Theme:Kit("prmBgTable", true))) end
		owner.cdkpPRMBg:SetShown(prm)
	end
	for _, row in ipairs(owner.Rows or {}) do
		PaintRowKit(row)
		PaintFlagTint(row)
	end
end

local function PaintRow(row, selected)
	local P = core.Palette or core.Palettes.Forever
	row:SetNormalTexture(ROW_FILL)
	local t = row:GetNormalTexture()
	t:SetVertexColor(P.line[1], P.line[2], P.line[3])
	t:SetAlpha(0)
	W.SetRowSelected(row, selected)
	PaintRowKit(row)
end
local menuFrame = LibDD:Create_UIDropDownMenu("CommDKPDKPTableMenuFrame", UIParent)
CommDKP.Widgets.RegisterContextMenu(menuFrame)   -- CDKP-019 (AD-27.2.3)
local ConvToRaidEvent = CreateFrame("Frame", "CommDKPConvToRaidEventsFrame");
local InvCount;
local LastSelection = 0;

function CommDKPSelectionCount_Update()
	if #core.SelectedData == 0 then
		CommDKP.DKPTable.counter.s:SetText("");    -- updates "Entries Shown" at bottom of DKPTable
	else
		if #core.SelectedData == 1 then
			CommDKP.DKPTable.counter.s:SetText("("..#core.SelectedData.." "..L["ENTRYSELECTED"]..")");
		else
			CommDKP.DKPTable.counter.s:SetText("("..#core.SelectedData.." "..L["ENTRIESSELECTED"]..")");
		end
	end
end

local function CountDown(time)
	if time then CooldownTimer = time end
	if CooldownTimer > 0 then
		C_Timer.After(1, function()
			CooldownTimer = CooldownTimer - 1
			CountDown()
		end)
	end
end

local function DKPTable_OnClick(self)
	if self.cdkpP1Only or self.cdkpP1Divider then return end   -- CDKP-081 84K: display-only rows are never selectable
	--   
	local offset = FauxScrollFrame_GetOffset(CommDKP.DKPTable) or 0
	local index, TempSearch;
	SelectedRow = self.index

	-- AD-43 §15 (D-38.18): close only; toggling reopens another menu without its menuList
	if L_UIDROPDOWNMENU_OPEN_MENU then
		LibDD:CloseDropDownMenus()
	end
	
	if IsShiftKeyDown() then
		if LastSelection < SelectedRow then
			for i=LastSelection+1, SelectedRow do
				TempSearch = CommDKP:Table_Search(core.SelectedData, core.WorkingTable[i].player);
				
				if not TempSearch then
					tinsert(core.SelectedData, core.WorkingTable[i])
				end
			end
		else
			for i=SelectedRow, LastSelection-1 do
				TempSearch = CommDKP:Table_Search(core.SelectedData, core.WorkingTable[i].player);
				
				if not TempSearch then
					tinsert(core.SelectedData, core.WorkingTable[i])
				end
			end
		end

		if CommDKP.ConfigTab2.selectAll:GetChecked() then
			CommDKP.ConfigTab2.selectAll:SetChecked(false)
		end
	elseif IsControlKeyDown() then
		LastSelection = SelectedRow;
		TempSearch = CommDKP:Table_Search(core.SelectedData, core.WorkingTable[SelectedRow].player);
		if TempSearch == false then
			tinsert(core.SelectedData, core.WorkingTable[SelectedRow]);
			PlaySound(808)
		else
			tremove(core.SelectedData, TempSearch[1][1])
			PlaySound(868)
		end
	else
		LastSelection = SelectedRow;
		for i=1, core.TableNumRows do
			TempSearch = CommDKP:Table_Search(core.SelectedData, core.WorkingTable[SelectedRow].player);
			if CommDKP.ConfigTab2.selectAll:GetChecked() then
				CommDKP.ConfigTab2.selectAll:SetChecked(false)
			end
			if (TempSearch == false) then
				tinsert(core.SelectedData, core.WorkingTable[SelectedRow]);
				PlaySound(808)
			else
				core.SelectedData = {}
			end
		end
	end

	CommDKP:DKPTable_Update()
	CommDKPSelectionCount_Update()
end

-- D-66.1 (AD-71 §13c): the only group invite / raid conversion call sites. The API is resolved at call time;
-- the old global is used only when the C_PartyInfo function is missing.
local function GroupAPI(name)
	local fn = C_PartyInfo and C_PartyInfo[name]
	if type(fn) ~= "function" then fn = _G[name] end
	if type(fn) == "function" then return fn end
	CommDKP:Print(L["GROUP_API_MISSING"] or "Group invites are not available on this client.")
end

function CommDKP:InviteToGroup(name)
	local fn = GroupAPI("InviteUnit")
	if not fn then return false end
	fn(name)
	return true
end

function CommDKP:ConvertGroupToRaid()
	local fn = GroupAPI("ConvertToRaid")
	if not fn then return false end
	fn()
	return true
end

local function Invite_OnEvent(self, event, arg1, ...)
	if event == "CHAT_MSG_SYSTEM" then
		if issecretvalue and issecretvalue(arg1) then return end
		if strfind(arg1, " joins the party.") then
			local converted = CommDKP:ConvertGroupToRaid()
			ConvToRaidEvent:UnregisterEvent("CHAT_MSG_SYSTEM")
			if not converted then return end
			for i=InvCount+1, #core.SelectedData do
				if not CommDKP:InviteToGroup(core.SelectedData[i].player) then break end
			end
		end
	end
end

---------------------------------------
-- AD-43 §5 (CDKP-037): Community Team roster rows. Everything here runs only while CommDKP.PRM.routing; a Guild
-- Mode row never gets the extra regions, and a row that had them is restored. No child frame takes the row's mouse.
---------------------------------------
local FLAG_SIZE, FLAG_RIGHT = 12, 194          -- glyph box; its right edge, from the row's left
local NAME_CELL, NAME_FLAG_ROOM = 166, 16      -- name cell x 30 .. 196; room kept for the flag
local TAG_GAP, TAG_TEXT_GAP = 4, 3

-- the viewed Community Team's id and context, or nil
local function PRMTeam()
	local PRM = CommDKP.PRM
	if not (PRM and PRM.routing == true and PRM.Roster) then return nil end
	local ctx = PRM:GetExecContext()
	if not (ctx and ctx.teamId) then return nil end
	return ctx.teamId, ctx
end

-- player -> true for the team's standby list; build once per paint pass
-- AD-62 (62B) §5.5: memoised on the standby table identity + Index_Stamp (no per-tick allocation in team view)
local sbRef, sbStamp, sbSet
local function StandbySet()
	local sb = CommDKP:GetTable(CommDKP_Standby, true) or {}
	local st = CommDKP.Index_Stamp and CommDKP:Index_Stamp(sb)
	if st and sb == sbRef and st == sbStamp and sbSet then return sbSet end
	local set = {}
	for _, entry in pairs(sb) do
		if type(entry) == "table" and entry.player then set[entry.player] = true end
	end
	if st then sbRef, sbStamp, sbSet = sb, st, set end
	return set
end

local function TextWidth(fs)
	local get = fs.GetUnboundedStringWidth or fs.GetStringWidth
	return math.ceil((get and get(fs)) or 0)
end

local function BuildRosterRegions(row)
	if row.Flag then return end
	row.Flag = row:CreateTexture(nil, "ARTWORK")
	row.Flag:SetSize(FLAG_SIZE, FLAG_SIZE)
	row.Flag:SetPoint("RIGHT", row, "LEFT", FLAG_RIGHT, 0)
	row.SbGlyph = row:CreateTexture(nil, "ARTWORK")
	row.SbGlyph:SetSize(FLAG_SIZE, FLAG_SIZE)
	row.SbGlyph:SetPoint("LEFT", row.DKPInfo[1], "RIGHT", TAG_GAP, 0)
	W.SetGlyph(row.SbGlyph, "clock")
	row.SbGlyph:SetVertexColor(W.Colour("textMuted"))
	row.SbText = W.CreateText(row, "caption", L["ROSTER_STANDBY"] or "Standby", "LEFT", "textMuted")
	row.SbText:SetWordWrap(false)
	row.SbText:SetPoint("LEFT", row.SbGlyph, "RIGHT", TAG_TEXT_GAP, 0)
end

-- the name's box narrows to `widest`, then cuts with "..."; it never wraps. RestoreName undoes it.
local function FitName(row, widest)
	local name = row.DKPInfo[1]
	if not row.cdkpNameWrap then
		local wrap, nonSpace
		if name.CanWordWrap then wrap = name:CanWordWrap() end
		if name.CanNonSpaceWrap then nonSpace = name:CanNonSpaceWrap() end
		row.cdkpNameWrap = { wrap ~= false, nonSpace == true }
	end
	name:SetWordWrap(false)
	if name.SetNonSpaceWrap then name:SetNonSpaceWrap(false) end
	name:SetWidth(math.min(TextWidth(name), widest))
end

local function RestoreName(row)
	local name = row.DKPInfo[1]
	name:SetWidth(0)
	name:SetWordWrap(row.cdkpNameWrap[1])
	if name.SetNonSpaceWrap then name:SetNonSpaceWrap(row.cdkpNameWrap[2]) end
end

-- AD-93 (CDKP-093): the Guest Pass icon of a Guild Mode row, in the Community flag's slot. st: "ACT" or "INV".
local GUEST_TEAL = "8BDBD2"
local function PaintGuestRow(row, st)
	if not row.GuestFlag then
		row.GuestFlag = row:CreateTexture(nil, "ARTWORK")
		row.GuestFlag:SetSize(FLAG_SIZE, FLAG_SIZE)
		row.GuestFlag:SetPoint("RIGHT", row, "LEFT", FLAG_RIGHT, 0)
		W.SetGlyph(row.GuestFlag, "banner")
	end
	row.cdkpGuest = st
	row.GuestFlag:SetVertexColor(W.Colour(st == "ACT" and GUEST_TEAL or "textMuted"))
	row.GuestFlag:Show()
	FitName(row, NAME_CELL - NAME_FLAG_ROOM)
end

local function ClearGuestRow(row)
	if not row.cdkpGuest then return end
	row.cdkpGuest = nil
	row.GuestFlag:Hide()
	RestoreName(row)
end

-- reader: Roster:StateReader of the viewed team, one per paint pass; nil (Guest Team) paints no membership flag
local function PaintRosterRow(row, record, standby, reader)
	ClearGuestRow(row)
	BuildRosterRegions(row)
	row.cdkpRosterPRM = true

	row.cdkpState = reader and reader(record) or nil
	-- rows are recycled: texture and TexCoord are both set on every paint
	if not reader then
		row.Flag:Hide()
	elseif row.cdkpState == "notjoined" then
		row.Flag:SetTexture(TEX_PIPS)
		row.Flag:SetTexCoord(0.875, 1, 0, 1)                       -- the empty ring
	else
		W.SetGlyph(row.Flag, row.cdkpState == "bid" and "bidwave" or "check")
	end
	if reader then
		PaintFlagTint(row)
		row.Flag:Show()
	end
	row.SbGlyph:SetShown(standby)
	row.SbText:SetShown(standby)

	local widest = NAME_CELL - (reader and NAME_FLAG_ROOM or 0)          -- room for the flag and the tag
	if standby then widest = widest - (TAG_GAP + FLAG_SIZE + TAG_TEXT_GAP + TextWidth(row.SbText)) end
	FitName(row, widest)
end

local function ClearRosterRow(row)
	ClearGuestRow(row)
	if not row.cdkpRosterPRM then return end
	row.cdkpRosterPRM, row.cdkpState = nil, nil
	row.Flag:Hide()
	row.SbGlyph:Hide()
	row.SbText:Hide()
	RestoreName(row)
end

-- AD-93 (BR-93.6): a Guest Team is not a Community Team; its rows carry no membership data
local function IsGuestTeam(teamId)
	local PRM = CommDKP.PRM
	return PRM.IsForeign ~= nil and PRM.IsForeign(teamId) == true
end

local STATE_LINES = {
	joined = { "ROSTER_STATE_JOINED", "On team", "ROSTER_STATE_JOINED_TT", "Has joined this team on their side." },
	notjoined = { "ROSTER_STATE_NOTJOINED", "Not joined yet",
		"ROSTER_STATE_NOTJOINED_TT", "On the roster, but has not joined the team on their side." },
	bid = { "ROSTER_STATE_BID", "!bid only",
		"ROSTER_STATE_BID_HINT", "Bids by chat. No addon seen on this character yet." },
}

-- the membership state and Standby explained in words, above the history lines
local function AddRosterTooltipLines(player, record)
	local teamId, ctx = PRMTeam()
	if not teamId then return end
	local _, _, exact = CommDKP:GetDisplayRank(player)                      -- AD-52 D-52.7
	if exact then GameTooltip:AddLine((L["CTEAM_RANK_TT"] or "Team role: %s"):format(exact), 1.0, 0.82, 0) end
	if IsGuestTeam(teamId) then return end
	local Roster = CommDKP.PRM.Roster
	local state = Roster:StateOf(teamId, record)
	local text = STATE_LINES[state]
	GameTooltip:AddLine(L[text[1]] or text[2], 1.0, 0.82, 0)
	GameTooltip:AddLine(L[text[3]] or text[4], 1.0, 1.0, 1.0, true)
	if state ~= "joined" and CommDKP:CanManage("roster.edit", nil, ctx) then
		local r, g, b = W.Colour("textMuted")
		GameTooltip:AddLine(L["ROSTER_STATE_INVITE_HINT"] or "Right-click to invite.", r, g, b, true)
		local age = CommDKP.PRM.Invite and CommDKP.PRM.Invite:LastSent(teamId, player)
		if age then
			local line = age < 60 and (L["ROSTER_STATE_INVITED_NOW"] or "Invited just now.")
				or (L["ROSTER_STATE_INVITED_AGO"] or "Invited %d min ago."):format(math.floor(age / 60))
			GameTooltip:AddLine(line, r, g, b, true)
		end
	end
	if Roster:IsStandby(teamId, player) then
		GameTooltip:AddLine(L["ROSTER_STANDBY"] or "Standby", 1.0, 0.82, 0)
		GameTooltip:AddLine(L["ROSTER_STANDBY_TT"] or "On the team's standby list.", 1.0, 1.0, 1.0, true)
	end
end

-- the viewed team's id when the viewer may change its standby list, else nil
local function MayEditStandby()
	local teamId, ctx = PRMTeam()
	if teamId and CommDKP:CanManage("standby.edit", nil, ctx) then return teamId end
	return nil
end

local function ExistingPromote()
	return CommDKP.DKPTable and rawget(CommDKP.DKPTable, "PromoteButton") or nil
end

local function HidePromote()
	local button = ExistingPromote()
	if button then button:Hide() end
end

-- one shared button, moved to the hovered Standby row
local function PromoteButton()
	local button = ExistingPromote()
	if button then return button end
	button = W.CreateButton(CommDKP.DKPTable, L["ROSTER_PROMOTE"] or "Promote", function(self)
		local teamId, player = self.teamId, self.player
		self:Hide()
		GameTooltip:Hide()
		if teamId and player and MayEditStandby() == teamId then
			CommDKP.PRM.Roster:SetStandby(teamId, { player }, false)
		end
	end, { width = 58 })
	button:SetSize(58, 16)
	button:HookScript("OnLeave", function(self)
		if not (self.row and self.row.IsMouseOver and self.row:IsMouseOver()) then self:Hide() end
	end)
	button:Hide()
	CommDKP.DKPTable.PromoteButton = button
	return button
end

local function ShowPromoteFor(row, player)
	local teamId = MayEditStandby()
	if not (teamId and CommDKP.PRM.Roster:IsStandby(teamId, player)) then return HidePromote() end
	local button = PromoteButton()
	button.row, button.player, button.teamId = row, player, teamId
	button:ClearAllPoints()
	button:SetPoint("RIGHT", row, "RIGHT", -8, 0)
	button:SetFrameLevel(row:GetFrameLevel() + 5)
	button:Show()
end

local function LeaveRosterRow()
	GameTooltip:Hide()
	local button = ExistingPromote()
	if button and not (button.IsMouseOver and button:IsMouseOver()) then button:Hide() end
end

-- after a repaint the button stays only if its row still shows the same Standby player of the same team
local function CheckPromote(standbySet)
	local button = ExistingPromote()
	if not (button and button:IsShown()) then return end
	local row = button.row
	local record = row and row:IsShown() and core.WorkingTable[row.index]
	if not (standbySet and record and record.player == button.player and standbySet[button.player]
		and MayEditStandby() == button.teamId) then
		button:Hide()
	end
end

-- AD-24.2 (CDKP-017, BR-17.1): the ONE Roster / officer-Bidding "Recent History" tooltip. On normal data it is call-for-call
-- the former file-local DisplayUserHistory (BR-17.3); the AD-24 guards only change cases that used to throw (BR-17.4/17.6).
-- AD-61 §7 (CDKP-052): history lines come from the lazy per-player indexes (HistIndex_DKP / HistIndex_Loot) and are cached as
-- line records; header, PRM lines and the lifetime footer are rendered live every hover. Session-only; bounded by roster size.
local tipCache = { byPlayer = {} }
function CommDKP:PlayerHistoryTipLines(player, hist, loot, maxCount, rounding)
	local _, histVer = CommDKP:HistIndex_DKP(hist)
	local _, _, lootVer = CommDKP:HistIndex_Loot(loot)
	local tc = tipCache
	if tc.histVer ~= histVer or tc.lootVer ~= lootVer or tc.maxCount ~= maxCount or tc.rounding ~= rounding
		or tc.rows ~= hist or tc.lootRows ~= loot then
		tc.histVer, tc.lootVer, tc.maxCount, tc.rounding, tc.rows, tc.lootRows = histVer, lootVer, maxCount, rounding, hist, loot
		tc.byPlayer = {}
	end
	local hit = tc.byPlayer[player]
	if hit then
		core.HistProbe.tipCacheHit = (core.HistProbe.tipCacheHit or 0) + 1
		return hit
	end
	core.HistProbe.tipCacheMiss = (core.HistProbe.tipCacheMiss or 0) + 1

	local PlayerTable = {}
	local key = player:lower()
	local dkpBy = CommDKP:HistIndex_DKP(hist)
	local lootBy = CommDKP:HistIndex_Loot(loot)

	-- first `maxCount` matches in table order (limit taken BEFORE the deleted filter, as TableStrFind / Table_Search did)
	local arr = dkpBy[key]
	if arr then
		local taken = 0
		for i = #arr, 1, -1 do
			if taken >= maxCount then break end
			taken = taken + 1
			local e = arr[i]
			if not e.deletes and not e.deletedby and not e.hidden then
				tinsert(PlayerTable, { reason = e.reason, date = e.date, dkp = e.dkp, players = e.players })
			end
		end
	end
	arr = lootBy[key]
	if arr then
		local taken = 0
		for i = #arr, 1, -1 do
			if taken >= maxCount then break end
			taken = taken + 1
			local e = arr[i]
			if not e.deletes and not e.deletedby and not e.hidden then
				tinsert(PlayerTable, { loot = e.loot, date = e.date, zone = e.zone, boss = e.boss, cost = e.cost })
			end
		end
	end

	table.sort(PlayerTable, function(a, b)
		return a["date"] > b["date"]
	end)

	local rec = { n = #PlayerTable }
	local lines = {}
	rec.lines = lines
	if #PlayerTable > 0 then
		local RowCount = #PlayerTable
		if RowCount > maxCount then RowCount = maxCount end                              -- AD-24 G2
		local curDate
		for i=1, RowCount do
			local pt = PlayerTable[i]
			if date("%m/%d/%y", pt.date) ~= curDate then
				curDate = date("%m/%d/%y", pt.date)
				lines[#lines + 1] = { "L", date("%m/%d/%y", pt.date), 1.0, 1.0, 1.0, true }
			end
			if pt.dkp then
				if strfind(pt.dkp, "%%") then
					local decay = {strsplit(",", pt.dkp)}
					-- get substring till player name and split to get correct player index for decay list
					local playerIndex = {strsplit(",", string.sub(pt.players, 1, (strfind(pt.players, player..","))))};
					lines[#lines + 1] = { "D", "  "..pt.reason, "|cffff0000"..decay[#playerIndex].." DKP|r", 1.0, 0, 0 }
				elseif tonumber(pt.dkp) < 0 then
					lines[#lines + 1] = { "D", "  "..pt.reason, "|cffff0000"..CommDKP_round(pt.dkp, rounding).." DKP|r", 1.0, 0, 0 }
				else
					lines[#lines + 1] = { "D", "  "..pt.reason, "|cff00ff00"..CommDKP_round(pt.dkp, rounding).." DKP|r", 0, 1.0, 0 }
				end
			elseif pt.cost then
				lines[#lines + 1] = { "D", "  "..(pt.zone or "")..": |cffff0000"..(pt.boss or "").."|r", pt.loot.." |cffff0000("..pt.cost.." DKP)|r", 1.0, 1.0, 1.0 }  -- AD-24 G5
			end
		end
	end
	tc.byPlayer[player] = rec
	return rec
end

function CommDKP:ShowPlayerHistoryTooltip(owner, player)
	if not owner or type(player) ~= "string" or player == "" then return end          -- AD-24 G1 (BR-17.6)
	if issecretvalue and issecretvalue(player) then return end                         -- AD-24 G1 (BR-17.8)

	local c
	local maxCount = (core.DB and core.DB.defaults and tonumber(core.DB.defaults.TooltipHistoryCount)) or 15  -- AD-24 G2
	if maxCount < 1 then maxCount = 15 end                                             -- AD-24 G2

	local hist = CommDKP:GetTable(CommDKP_DKPHistory, true)
	local loot = CommDKP:GetTable(CommDKP_Loot, true)
	local dkpRows = CommDKP:GetTable(CommDKP_DKPTable, true)

	-- AD-24 G3 (BR-17.4, T4): no profile -> grey header (same 0.67 grey as the Bidding row; hex is required by the |c below)
	local profileEntry = CommDKP:Index_FindRowCI(dkpRows, "player", player)
	local GREY = { r = 0.67, g = 0.67, b = 0.67, hex = "ffababab" }
	if profileEntry and profileEntry.class then
		c = CommDKP:GetCColors(profileEntry.class) or GREY
	else
		c = GREY
	end

	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT", 0, 0);
	GameTooltip:SetText(L["RECENTHISTORYFOR"].." |c"..c.hex..player.."|r\n", 0.25, 0.75, 0.90, 1, true);

	if CommDKP.PRM and CommDKP.PRM.routing and profileEntry and profileEntry.player == player then
		AddRosterTooltipLines(player, profileEntry)                                    -- AD-43 §5.3 (Community Team only)
	end

	-- AD-85 §4 (CDKP-083 85D): MS > OS +1 has no DKP; no history, Lifetime or "No DKP Entries" lines (Δ19). View-only.
	if CommDKP.RollRules and CommDKP.RollRules.IsNonDKP(core.DB.modes) then
		if not (CommDKP.PRM and CommDKP.PRM.routing and profileEntry and profileEntry.player == player) and profileEntry then
			local className = API_CLASSES and API_CLASSES[profileEntry.class] or profileEntry.class or _G.UNKNOWN or "Unknown"
			GameTooltip:AddLine(className.." - "..(profileEntry.role or L["NOROLEDETECTED"]), 1.0, 1.0, 1.0, true)   -- Guild: <Class> - <Role>
		end
		GameTooltip:Show()
		return
	end

	local rounding = core.DB.modes.rounding
	local rec = CommDKP:PlayerHistoryTipLines(player, hist, loot, maxCount, rounding)

	if rec.n > 0 then
		local lines = rec.lines
		for i = 1, #lines do
			local l = lines[i]
			if l[1] == "L" then
				GameTooltip:AddLine(l[2], l[3], l[4], l[5], l[6])
			else
				GameTooltip:AddDoubleLine(l[2], l[3], l[4], l[5], l[6])
			end
		end
		if profileEntry then                                                             -- AD-24 G4 (BR-17.4)
			GameTooltip:AddDoubleLine(" ", " ", 1.0, 1.0, 1.0);
			-- AD-92 (CDKP-092): the three shown totals always add up to the shown DKP; Adjustments is the remainder
			-- of the rounded values. Zero is normalized so "-0" never shows.
			local function Num(v)
				v = CommDKP_round(tonumber(v), rounding)
				if v == 0 then return 0 end
				return v
			end
			local function Line(key, v, plus)
				local hex = (v > 0 and "ff00ff00") or (v < 0 and "ffff0000") or "ffffffff"
				GameTooltip:AddLine("  |c"..hex..L[key]..": "..((plus and v > 0) and "+" or "")..v.."|r", 1.0, 1.0, 1.0, true)
			end
			local earned, spent = Num(profileEntry.lifetime_gained), Num(profileEntry.lifetime_spent)
			local total = Num(profileEntry.dkp)
			Line("LIFETIMEEARNED", earned)
			Line("LIFETIMESPENT", spent)
			Line("LIFETIMEADJUSTMENTS", Num(total - earned - spent), true)
			GameTooltip:AddLine("  |cffffd100"..L["LIFETIMETOTAL"]..": "..total.."|r", 1.0, 1.0, 1.0, true)
		end
	else
		GameTooltip:AddLine("No DKP Entries", 1.0, 1.0, 1.0, true);
	end

	GameTooltip:Show();
end

local function EditStandbyList(row, arg1)
	if arg1 ~= "clear" then
		if #core.SelectedData > 1 then
			local copy = CopyTable(core.SelectedData)

			for i=1, #copy do
				local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Standby, true), copy[i].player)

				if arg1 == "add" then
					if not search then
						table.insert(CommDKP:GetTable(CommDKP_Standby, true), copy[i])
					end
				elseif arg1 == "remove" then          
					if search then
						table.remove(CommDKP:GetTable(CommDKP_Standby, true), search[1][1])
						core.SelectedData = {}
						if core.CurView == "limited" then
							table.remove(core.WorkingTable, search[1][1])
						end
					end
				end
			end
		else
			if arg1 == "add" then
				table.insert(CommDKP:GetTable(CommDKP_Standby, true), core.WorkingTable[row])
			elseif arg1 == "remove" then
				local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Standby, true), core.WorkingTable[row].player)

				if search then
					table.remove(CommDKP:GetTable(CommDKP_Standby, true), search[1][1])
					core.SelectedData = {}
					if core.CurView == "limited" then
						table.remove(core.WorkingTable, search[1][1])
					end
				end
			end
		end
		CommDKP.Sync:SendData("CommDKPStand", CommDKP:GetTable(CommDKP_Standby, true))
		CommDKP:DKPTable_Update()
	else
		table.wipe(CommDKP:GetTable(CommDKP_Standby, true))
		core.WorkingTable = {}
		CommDKP:DKPTable_Update()
		CommDKP.Sync:SendData("CommDKPStand", CommDKP:GetTable(CommDKP_Standby, true))
	end
	if #core.WorkingTable == 0 then
		core.WorkingTable = CopyTable(CommDKP:GetTable(CommDKP_DKPTable, true));
		core.CurView = "all"
		CommDKP:FilterDKPTable(core.currentSort, "reset")
	end
end

function CommDKP:ViewLimited(raid, standby, raiders)
	if #CommDKP:GetTable(CommDKP_Standby, true) == 0 and standby and not raid and not raiders then
		CommDKP:Print(L["NOPLAYERINSTANDBY"])
		core.CurView = "all"
		core.CurSubView = "all"
	elseif raid or standby or raiders then
		local tempTable = {}
		local GroupType = "none"
		
		if (not IsInGroup() and not IsInRaid()) and raid then
			CommDKP:Print(L["NOPARTYORRAID"])
			do local src, t = CommDKP:GetTable(CommDKP_DKPTable, true), {}   -- AD-62 (62B) D-62.11: shallow reference copy
				for i = 1, #src do t[i] = src[i] end
				core.WorkingTable = t
			end
			core.CurView = "all"
			core.CurSubView = "all"
			for i=1, 10 do
				CommDKP.ConfigTab1.checkBtn[i]:SetChecked(true)
			end
			CommDKP:FilterDKPTable(core.currentSort, "reset");
			return;
		end

		if raid then
			local inGroup = CommDKP:GetGroupRosterNames()		-- AD-15.3(c): one roster build; raid and 5-man party (incl. self)
			for k,v in pairs(CommDKP:GetTable(CommDKP_DKPTable, true)) do
				if type(v) == "table" and v.player and inGroup[CommDKP:NormalizeName(v.player) or ""] then
					tinsert(tempTable, v)
				end
			end
		end

		if standby then
			for i=1, #CommDKP:GetTable(CommDKP_Standby, true) do
				local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetTable(CommDKP_Standby, true)[i].player)
				local search2 = CommDKP:Table_Search(tempTable, CommDKP:GetTable(CommDKP_Standby, true)[i].player)
				
				if search and not search2 then
					table.insert(tempTable, CommDKP:GetTable(CommDKP_DKPTable, true)[search[1][1]])
				end
			end
		end

		if raiders then
			local guildSize = GetNumGuildMembers();
			local name, rankIndex;

			local nameIndices = {}
			for i, entry in pairs(CommDKP:GetTable(CommDKP_DKPTable, true)) do
				nameIndices[entry.player] = i
			end
			local rankList = CommDKP:GetGuildRankList()
			local raiderRanks = {}
			for i, rank in ipairs(core.DB.raiders) do
				raiderRanks[rank] = true
			end
			
			for i=1, guildSize do
				name,_,rankIndex = GetGuildRosterInfo(i)
				name = CommDKP:StripRealm(name)      -- AD-9.6: realm suffix optional; nil entries skipped
				local search = name and nameIndices[name]

				if search then
					if raiderRanks[rankList[rankIndex+1].name] then
						table.insert(tempTable, CommDKP:GetTable(CommDKP_DKPTable, true)[search])
					end
				end
			end
			if #tempTable == 0 then
				CommDKP:Print(L["NOCORERAIDTEAM"])
				return;
			end
		end

		core.SelectedData = {}
		LastSelection = 0
		CommDKPSelectionCount_Update()
		do local t = {}   -- AD-62 (62B) D-62.11: live SV rows, resolved once per pass (was CopyTable + per-repaint re-resolve)
			for i = 1, #tempTable do t[i] = tempTable[i] end
			core.WorkingTable = t
		end
		table.wipe(tempTable)

		core.CurView = "limited"
		CommDKP:DKPTable_Update()
	elseif core.CurView == "limited" then
		do local src, t = CommDKP:GetTable(CommDKP_DKPTable, true), {}   -- AD-62 (62B) D-62.11
			for i = 1, #src do t[i] = src[i] end
			core.WorkingTable = t
		end
		core.CurView = "all"
		core.CurSubView = "all"
		for i=1, 10 do
			CommDKP.ConfigTab1.checkBtn[i]:SetChecked(true)
		end
		CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[1])
	end
end

-- AD-71 §8.5 (CDKP-066): the invite items at the top of the officer section. The countdown is fixed at open time.
-- §13a: batch items also pass cooling names so Send can report them; the label counts only invitable ones.
local function InviteItems(teamId, targets)
	local Invite, Roster = CommDKP.PRM.Invite, CommDKP.PRM.Roster
	if not (Invite and Roster.StateReader) then return {} end
	local state = Roster:StateReader(teamId)
	local function Item(text, names, batch, disabled)
		return { text = text, notCheckable = true, disabled = disabled, func = function()
			LibDD:CloseDropDownMenus()
			if PRMTeam() == teamId then Invite:Send(teamId, names, { batch = batch }) end
		end }
	end

	local items = {}
	if #targets == 1 then
		local row = Roster:Row(teamId, targets[1])
		if row and state(row) ~= "joined" then
			local ok, why, wait = Invite:CanSend(teamId, targets[1])
			if why == "ROSTER_INVITE_COOLDOWN" then
				items[1] = Item((L["ROSTER_MENU_INVITE_WAIT"] or "Invite sent (wait %ds)"):format(wait), {}, false, true)
			else
				items[1] = Item(L["ROSTER_MENU_INVITE"] or "Invite to team", { targets[1] }, false, not ok)
			end
		end
	else
		local names, ready = {}, 0
		for _, player in ipairs(targets) do
			local ok, why = Invite:CanSend(teamId, player)
			if ok then ready = ready + 1 end
			if ok or why == "ROSTER_INVITE_COOLDOWN" then names[#names + 1] = player end
		end
		if ready > 0 then
			items[1] = Item((L["ROSTER_MENU_INVITE_N"] or "Invite to team (%d)"):format(ready), names, true)
		end
	end

	local all, ready = {}, 0
	for _, entry in pairs(CommDKP:GetTable(CommDKP_DKPTable, true) or {}) do
		if type(entry) == "table" and entry.player and state(entry) == "notjoined" then
			local ok, why = Invite:CanSend(teamId, entry.player)
			if ok then ready = ready + 1 end
			if ok or why == "ROSTER_INVITE_COOLDOWN" then all[#all + 1] = entry.player end
		end
	end
	if ready > 0 then
		items[#items + 1] = Item((L["ROSTER_MENU_INVITE_ALL"] or "Invite all not joined (%d)"):format(ready), all, true)
	end
	return items
end

-- AD-43 §5.5 (CDKP-037): in a Community Team the guild-team list tools give way to the synced roster actions;
-- without roster.edit the Manage sections are removed, not greyed. `menu` is the finished v1.0.0 menu.
local function ApplyPRMMenu(menu, rowIndex)
	local teamId, ctx = PRMTeam()
	if not teamId then return end
	local first, last
	for i, item in ipairs(menu) do
		if item.isTitle and item.text == L["MANAGELISTS"] then first = i end
		if item.text == L["RESETPREVIOUS"] then last = i - 1 end
	end
	if not (first and last) then return end
	for i = last, first, -1 do table.remove(menu, i) end
	if not CommDKP:CanManage("roster.edit", nil, ctx) then return end

	local clicked = core.WorkingTable[rowIndex]
	local targets = {}
	if #core.SelectedData > 1 then
		for _, entry in ipairs(core.SelectedData) do targets[#targets + 1] = entry.player end
	elseif clicked then
		targets[1] = clicked.player
	end

	local standby = StandbySet()
	local onStandby, active = {}, {}
	for _, player in ipairs(targets) do
		if standby[player] then onStandby[#onStandby + 1] = player else active[#active + 1] = player end
	end
	local mayStandby = CommDKP:CanManage("standby.edit", nil, ctx)

	local function SetStandby(names, on)
		-- AD-43 §15 (D-38.18): a clicked item has already hidden the list; never toggle
		LibDD:CloseDropDownMenus()
		CommDKP.PRM.Roster:SetStandby(teamId, names, on)
	end

	local section = {
		{ text = L["MANAGELISTS"], isTitle = true, notCheckable = true },
		{ text = L["ROSTER_MENU_PROMOTE"] or "Promote to active", notCheckable = true,
			disabled = not (mayStandby and #onStandby > 0), func = function() SetStandby(onStandby, false) end },
		{ text = L["ROSTER_MENU_STANDBY"] or "Move to standby", notCheckable = true,
			disabled = not (mayStandby and #active > 0), func = function() SetStandby(active, true) end },
		{ text = L["ROSTER_MENU_REMOVE"] or "Remove from roster…", notCheckable = true, func = function()
			LibDD:CloseDropDownMenus()
			if PRMTeam() ~= teamId then return end
			if #core.SelectedData == 0 and clicked then
				tinsert(core.SelectedData, clicked)
				CommDKPSelectionCount_Update()
				CommDKP:DKPTable_Update()
			end
			CommDKP:ConfirmRemoveEntries()
		end },
	}
	for i, item in ipairs(InviteItems(teamId, targets)) do table.insert(section, i + 1, item) end   -- below the title
	for i, item in ipairs(section) do table.insert(menu, first + i - 1, item) end
end

-- AD-85 §4 (CDKP-083 85D) / AD-86: non-DKP modes have no DKP lists/tools. Drops the DKP-only items and three DKP views, then closes
-- up empty titles and double / leading / trailing spacers. View-only (menu table only). Copy Profile stays (roster op).
local P1_DROP = { "RESETPREVIOUS", "VALIDATETABLES", "MANAGESTANDBY", "MANAGECORELIST" }
local P1_DROP_VIEWS = { "VIEWSTANDBY", "VIEWRAIDSTANDBY", "VIEWCORERAID" }
local function ListHas(keys, text)
	for _, k in ipairs(keys) do if L[k] == text then return true end end
	return false
end
local function IsSpacer(item) return item and item.text == " " and item.disabled == true end
local function CollapseSpacers(menu)
	for i = #menu, 1, -1 do                                  -- double, trailing and leading spacers
		if IsSpacer(menu[i]) and (i == #menu or i == 1 or IsSpacer(menu[i - 1])) then table.remove(menu, i) end
	end
end
local function ApplyPlusOneMenu(menu)
	for i = #menu, 1, -1 do
		local item = menu[i]
		if ListHas(P1_DROP, item.text) then
			table.remove(menu, i)
		elseif item.menuList and item.text == L["TABLEVIEWS"] then
			for j = #item.menuList, 1, -1 do
				if ListHas(P1_DROP_VIEWS, item.menuList[j].text) then table.remove(item.menuList, j) end
			end
		end
	end
	for i = #menu, 1, -1 do                                  -- a title with nothing under it (next is end / spacer / title)
		local item, nxt = menu[i], menu[i + 1]
		if item.isTitle and i > 1 and (nxt == nil or IsSpacer(nxt) or nxt.isTitle) then table.remove(menu, i) end
	end
	CollapseSpacers(menu)
end

-- CDKP-091 (UX §1.4): for an officer in Guild Mode, a non-guild roster name gives (team index, Pass record or nil);
-- anyone else gives nothing. An unloaded guild roster (nil) is not "non-guild".
local function GuestRow(name)
	local Guest = CommDKP.Guest
	local UI = Guest and Guest.OfficerUI
	if not (UI and UI:Available()) then return nil end
	if CommDKP.PRM and CommDKP.PRM.uiMode == "PRM" then return nil end
	if type(name) ~= "string" or (issecretvalue and issecretvalue(name)) then return nil end
	if CommDKP:IsGuildMember(name) ~= false then return nil end
	local idx = tostring(CommDKP:GetCurrentTeamIndex())
	return idx, Guest.Pass:Get(idx, name)
end

local GUEST_RESEND_COOLDOWN = 60                                 -- Pass.lua enforces it; here it only greys the item
local function ApplyGuestMenu(menu, rec)
	if not rec or #core.SelectedData > 1 then return end
	local name = rec.player
	local idx, pass = GuestRow(name)
	if not idx then return end
	local item = { notCheckable = true }
	local wait = pass and pass.st == "INV" and GUEST_RESEND_COOLDOWN - (math.floor(GetServerTime()) - pass.ts) or 0
	if pass and pass.st == "ACT" then
		item.text, item.disabled = L["GUEST_PASS_ACTIVE"], true
	elseif wait > 0 then
		item.text, item.disabled = L["GUEST_MENU_WAIT"]:format(wait), true
	else
		item.text = L["GUEST_INVITE_AS"]
		item.func = function()
			LibDD:CloseDropDownMenus()
			local d = CommDKP.Guest.OfficerDialogs
			if d and d.OpenInvite then d:OpenInvite(idx, name) end
		end
	end
	tinsert(menu, { text = " ", notCheckable = true, disabled = true })
	tinsert(menu, item)
	CollapseSpacers(menu)
end

-- AD-86 §3.5: one Add / Remove entry for promoted members, Loot Council only. LootCouncil (86M+) supplies CanPromote,
-- IsAuto, IsListed and SetPromoted; without it nothing is added. Auto members (officers) get no entry.
local function ApplyLootCouncilMenu(menu, rec)
	local LC = CommDKP.LootCouncil
	if not (rec and #core.SelectedData < 2 and LC and LC.CanPromote and LC.IsListed and LC.SetPromoted) then return end
	local name = rec.player
	if not LC:CanPromote() or (LC.IsAuto and LC:IsAuto(name)) then return end
	local on = not LC:IsListed(name)                           -- CDKP-091: a departed member can still be removed
	tinsert(menu, { text = " ", notCheckable = true, disabled = true })
	tinsert(menu, { text = on and (L["LC_MENU_ADD"] or "Add to Loot Council") or (L["LC_MENU_REMOVE"] or "Remove from Loot Council"),
		notCheckable = true, func = function()
			LibDD:CloseDropDownMenus()
			LC:SetPromoted(name, on)
		end })
	CollapseSpacers(menu)
end

local function RightClickMenu(self)
	local menu;
	local disabled;

	if #CommDKP:GetTable(CommDKP_Standby, true) < 1 then disabled = true else disabled = false end

	--Build Team Table for Manage Tables
	local manageTeamTables = {}
	local teams = CommDKP:GetTable(CommDKP_DB, false)["teams"]
	local teamMenuText = "";

	for teamIndex,team in pairs(teams) do
		local teamDisabled = false;

		local nameIndices = {}
		for i, entry in pairs(CommDKP:GetTable(CommDKP_DKPTable, true, teamIndex)) do
			nameIndices[entry.player] = i
		end

		if teamIndex == CommDKP:GetCurrentTeamIndex() then
			teamDisabled = true;
		end

		if #core.SelectedData < 2 then
			teamMenuText = string.format("Copy %s to %s",core.WorkingTable[self.index].player,team.name);
			if nameIndices[core.WorkingTable[self.index].player] then
				teamDisabled = true;
			end
		else
			teamMenuText = string.format("Copy %s to %s","Selected Players",team.name);
		end
	
		local teamMenu = { text = teamMenuText, notCheckable = true, disabled = teamDisabled, func = function()
			CommDKP:CopyProfileToTeam(self.index, teamIndex)
			LibDD:CloseDropDownMenus()
		end }
		tinsert(manageTeamTables, teamMenu);
	end
	
	-- Build Full Menu
	menu = {
		{ text = L["MULTIPLESELECT"], isTitle = true, notCheckable = true}, --1
		{ text = L["INVITESELECTED"], notCheckable = true, func = function()
			InvCount = math.max(0, math.min(4 - GetNumSubgroupMembers(), #core.SelectedData))
			
			for i=1, InvCount do
				if not CommDKP:InviteToGroup(core.SelectedData[i].player) then return end
			end
			if #core.SelectedData >= 5 then
				ConvToRaidEvent:RegisterEvent("CHAT_MSG_SYSTEM")
				ConvToRaidEvent:SetScript("OnEvent", Invite_OnEvent);
			end
		end }, --2
		{ text = L["SELECTALL"], notCheckable = true, func = function()
			core.SelectedData = CopyTable(core.WorkingTable);
			CommDKPSelectionCount_Update()
			CommDKP:DKPTable_Update()
		end }, --3
		{ text = " ", notCheckable = true, disabled = true}, --4
		{ text = L["VIEWS"], isTitle = true, notCheckable = true}, --5
		{ text = L["TABLEVIEWS"], notCheckable = true, hasArrow = true,
				menuList = { 
					{ text = L["VIEWRAID"], notCheckable = true, keepShownOnClick = false; func = function()
						CommDKP:ViewLimited(true)
						core.CurSubView = "raid"
						CommDKP.ConfigTab1.checkBtn[11]:SetChecked(true);
						CommDKP.ConfigTab1.checkBtn[13]:SetChecked(false);   -- AD-28.2.3 (D-28.3, BR-20.2)
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["VIEWSTANDBY"], notCheckable = true, func = function()
						CommDKP:ViewLimited(false, true)
						core.CurSubView = "standby"
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["VIEWRAIDSTANDBY"], notCheckable = true, func = function()
						CommDKP:ViewLimited(true, true)
						core.CurSubView = "raid and standby"
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["VIEWCORERAID"], notCheckable = true, func = function()
						CommDKP:ViewLimited(false, false, true)
						CommDKP:SortDKPTable(core.currentSort, "reset")
						core.CurSubView = "core"
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["VIEWALL"], notCheckable = true, func = function()
						CommDKP.ConfigTab1.checkBtn[11]:SetChecked(false);
						CommDKP.ConfigTab1.checkBtn[12]:SetChecked(false);
						CommDKP.ConfigTab1.checkBtn[13]:SetChecked(false);
						CommDKP:ViewLimited()
						LibDD:CloseDropDownMenus()
					end },
			}
		}, --6
		{ text = L["CLASSFILTER"], notCheckable = true, hasArrow = true,
				menuList = {}
		}, --7
		{ text = " ", notCheckable = true, disabled = true}, --8
		{ text = L["MANAGELISTS"], isTitle = true, notCheckable = true}, --9
		{ text = L["MANAGESTANDBY"], notCheckable = true, hasArrow = true,
				menuList = {
					{ text = L["ADDTOSTANDBY"], notCheckable = true, func = function()
						EditStandbyList(self.index, "add")
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["REMOVEFROMSTANDBY"], notCheckable = true, func = function()
						EditStandbyList(self.index, "remove")
						LibDD:CloseDropDownMenus()
					end },
					{ text = L["CLEARSTANDBY"], notCheckable = true, disabled = disabled, func = function()
						EditStandbyList(self.index, "clear")
						LibDD:CloseDropDownMenus()
					end },
				}
		}, --10
		{ text = L["MANAGECORELIST"], notCheckable = true, hasArrow = true,
				menuList = {}
		}, --11
		{ text = " ", notCheckable = true, disabled = true}, --8
		{ text = "Manage Tables", isTitle = true, notCheckable = true}, --9
		{ text = "Copy Profile", notCheckable = true, hasArrow = true,
				menuList = manageTeamTables
		},
		{ text = L["RESETPREVIOUS"], notCheckable = true, func = function()
			for i=1, #core.SelectedData do
				CommDKP:reset_prev_dkp(core.SelectedData[i].player)
			end
			CommDKP:FilterDKPTable(core.currentSort, "reset")
		end 
		}, --13
		{ text = L["VALIDATETABLES"], notCheckable = true, disabled = not core.IsOfficer, func = function()
			StaticPopupDialogs["VALIDATE_WARN"] = {
				text = "|CFFFF0000"..L["WARNING"].."|r: "..L["VALIDATEWARN"],
				button1 = L["YES"],
				button2 = L["NO"],
				OnAccept = function()
					CommDKP:ValidateLootTable()
				end,
				timeout = 0,
				whileDead = true,
				hideOnEscape = true,
				preferredIndex = 3,
			}
			StaticPopup_Show ("VALIDATE_WARN")
		end 
		}, --14
	}

	if #core.SelectedData < 2 then
		menu[1].text = core.WorkingTable[self.index].player;
		menu[2] = { text = L["INVITE"].." "..core.WorkingTable[self.index].player.." "..L["TORAID"], notCheckable = true, func = function()
			CommDKP:InviteToGroup(core.WorkingTable[self.index].player)
		end }

		local StandbySearch = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Standby, true), core.WorkingTable[self.index].player)
		
		if StandbySearch then
			menu[10].menuList = {
				{ text = L["REMOVE"].." "..core.WorkingTable[self.index].player.." "..L["FROMSTANDBYLIST"], notCheckable = true, func = function()
					EditStandbyList(self.index, "remove")
					LibDD:CloseDropDownMenus()
				end },
				{ text = L["CLEARSTANDBY"], notCheckable = true, disabled = disabled, func = function()
					EditStandbyList(self.index, "clear")
					LibDD:CloseDropDownMenus()
				end },
			}
		else
			menu[10].menuList = {
				{ text = L["ADD"].." "..core.WorkingTable[self.index].player.." "..L["TOSTANDBYLIST"], notCheckable = true, func = function()
					EditStandbyList(self.index, "add")
					LibDD:CloseDropDownMenus()
				end },
				{ text = L["CLEARSTANDBY"], notCheckable = true, disabled = disabled, func = function()
					EditStandbyList(self.index, "clear")
					LibDD:CloseDropDownMenus()
				end },
			}
		end
	end

	for i=1, #core.classes do       -- create Filter selections in context menu
		menu[7].menuList[i] = { text = API_CLASSES[core.classes[i]], isNotRadio = true, keepShownOnClick = true, checked = CommDKP.ConfigTab1.checkBtn[i]:GetChecked(), func = function()
			CommDKP.ConfigTab1.checkBtn[i]:SetChecked(not CommDKP.ConfigTab1.checkBtn[i]:GetChecked())
			CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[10])
			for j=1, #core.classes+1 do
				menu[7].menuList[j].checked = CommDKP.ConfigTab1.checkBtn[j]:GetChecked()
			end
		end }
	end

	menu[7].menuList[#core.classes+1] = { text = L["ALLCLASSES"], isNotRadio = true, keepShownOnClick = false, notCheckable = true, func = function()
		CommDKP.ConfigTab1.checkBtn[10]:SetChecked(true)
		
		for i=1, #core.classes do
			CommDKP.ConfigTab1.checkBtn[i]:SetChecked(true)
			menu[7].menuList[i].checked = true
		end

		CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[10])
		if L_UIDROPDOWNMENU_OPEN_MENU then
			LibDD:CloseDropDownMenus()
		end
	end }

	menu[7].menuList[#core.classes+2] = { text = L["ONLYPARTYRAID"], isNotRadio = true, keepShownOnClick = false, disabled = not (IsInRaid() or IsInGroup()), checked = CommDKP.ConfigTab1.checkBtn[11]:GetChecked(), func = function()
		CommDKP.ConfigTab1.checkBtn[11]:SetChecked(not CommDKP.ConfigTab1.checkBtn[11]:GetChecked())
		CommDKP.ConfigTab1.checkBtn[13]:SetChecked(false)
		menu[7].menuList[#core.classes+4].checked = false

		CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[11])
		if L_UIDROPDOWNMENU_OPEN_MENU then
			LibDD:CloseDropDownMenus()
		end
	end }

	menu[7].menuList[#core.classes+3] = { text = L["ONLINE"], isNotRadio = true, keepShownOnClick = true, checked = CommDKP.ConfigTab1.checkBtn[12]:GetChecked(), func = function()
		CommDKP.ConfigTab1.checkBtn[12]:SetChecked(not CommDKP.ConfigTab1.checkBtn[12]:GetChecked())
		core.CurView = "limited"

		CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[12])
	end }

	menu[7].menuList[#core.classes+4] = { text = L["NOTINRAIDFILTER"], isNotRadio = true, keepShownOnClick = false, disabled = not (IsInRaid() or IsInGroup()), checked = CommDKP.ConfigTab1.checkBtn[13]:GetChecked(), func = function()
		CommDKP.ConfigTab1.checkBtn[13]:SetChecked(not CommDKP.ConfigTab1.checkBtn[13]:GetChecked())
		CommDKP.ConfigTab1.checkBtn[11]:SetChecked(false)
		menu[7].menuList[#core.classes+2].checked = false

		CommDKPFilterChecks(CommDKP.ConfigTab1.checkBtn[13])
		if L_UIDROPDOWNMENU_OPEN_MENU then
			LibDD:CloseDropDownMenus()
		end
	end }

	if #CommDKP:GetTable(CommDKP_Standby, true) == 0 then
		menu[6].menuList[2] = { text = L["VIEWSTANDBY"], notCheckable = true, disabled = true, }
		menu[6].menuList[3] = { text = L["VIEWRAIDSTANDBY"], notCheckable = true, disabled = true}
	end

	if not IsInGroup() and not IsInRaid() then
		menu[6].menuList[1] = { text = L["VIEWRAID"], notCheckable = true, disabled = true }
		menu[6].menuList[3] = { text = L["VIEWRAIDSTANDBY"], notCheckable = true, disabled = true}
	end

	local rankList = CommDKP:GetGuildRankList()
	for i=1, #rankList do
		local checked;

		if CommDKP:Table_Search(core.DB.raiders, rankList[i].name) then
			checked = true;
		else
			checked = false;
		end

		menu[11].menuList[i] = { text = rankList[i].name, isNotRadio = true, keepShownOnClick = true, checked = checked, func = function()
			if menu[11].menuList[i].checked then
				menu[11].menuList[i].checked = false;

				local rank_search = CommDKP:Table_Search(core.DB.raiders, rankList[i].name)

				if rank_search then
					table.remove(core.DB.raiders, rank_search[1])
				end
			else
				menu[11].menuList[i].checked = true;
				table.insert(core.DB.raiders, rankList[i].name)
			end
		end }
	end

	menu[11].menuList[#menu[11].menuList + 1] = { text = " ", notCheckable = true, disabled = true }

	menu[11].menuList[#menu[11].menuList + 1] = { text = L["CLOSE"], notCheckable = true, func = function()
		LibDD:CloseDropDownMenus()
	end }


	local guildSize = GetNumGuildMembers();
	local name, rankIndex;
	local tempTable = {}
	local nameIndices = {}
	for i, entry in pairs(CommDKP:GetTable(CommDKP_DKPTable, true)) do
		nameIndices[entry.player] = i
	end

	for i=1, guildSize do
		name,_,rankIndex = GetGuildRosterInfo(i)
		name = CommDKP:StripRealm(name)      -- AD-9.6: realm suffix optional; nil entries skipped
		local search = name and nameIndices[name]

		if search then
			local rankList = CommDKP:GetGuildRankList()

			local match_rank = CommDKP:Table_Search(core.DB.raiders, rankList[rankIndex+1].name)

			if match_rank then
				table.insert(tempTable, CommDKP:GetTable(CommDKP_DKPTable, true)[search])
			end
		end
	end
	if #tempTable == 0 then
		menu[6].menuList[4].disabled = true;
	else
		menu[6].menuList[4].disabled = false;
	end
	table.wipe(tempTable);

	if core.IsOfficer == false then
		for i=8, #menu do
			menu[i].disabled = true
		end

		--table.remove(menu[6].menuList, 4)
	end

	if CommDKP.PRM and CommDKP.PRM.routing then ApplyPRMMenu(menu, self.index) end
	local RR = CommDKP.RollRules
	if (RR.IsNonDKP or RR.IsPlusOne)(core.DB.modes) then ApplyPlusOneMenu(menu) end
	if RR.IsLootCouncil and RR.IsLootCouncil(core.DB.modes) then ApplyLootCouncilMenu(menu, core.WorkingTable[self.index]) end

	-- CDKP-081 84K: officers get `Adjust +1s...` first, only in MS > OS +1 (the other entries are unchanged)
	if core.IsOfficer and CommDKP.RollRules.IsPlusOne(core.DB.modes) and core.WorkingTable[self.index] then
		local name = core.WorkingTable[self.index].player
		tinsert(menu, 1, { text = L["PLUS1_ADJUST"], notCheckable = true, func = function()
			LibDD:CloseDropDownMenus()
			local ui = CommDKP.PlusOneUI                             -- installed by chunk 84L
			if ui and ui.OpenAdjust then ui:OpenAdjust(name) end
		end })
	end

	ApplyGuestMenu(menu, core.WorkingTable[self.index])      -- CDKP-091: last, so it is never greyed or re-indexed

	LibDD:EasyMenu(menu, menuFrame, "cursor", 0 , 0, "MENU", 1);
end

-- AD-62 (62B) §5.2 / R-4: per-pass display memo keyed by row; cleared on every filter/sort pass and on center-column / roster-revision /
-- team change. Team (PRM) rank text is NOT memoised (live GetDisplayRank at paint, I-62.6).
local DISP = setmetatable({}, { __mode = "k" })   -- [row] = { ver, c, key, isSelf, center }
local dispVer, dispSig = 0, nil
-- FilterDKPTable / SortDKPTable call this at the start of each pass.
function CommDKP:Roster_InvalidateDisplay() dispVer = dispVer + 1 end

-- AD-93 (CDKP-093): lower(name) -> "ACT" / "INV" for the selected team's Pass holders who are known not to be in the
-- guild, and a signature of it. nil, "" for non-officers, in Community Teams and until guild data is ready.
local function ReadGuestMarks()
	local Guest = CommDKP.Guest
	local UI = Guest and Guest.OfficerUI
	if not (UI and UI:Available()) or (CommDKP.PRM and CommDKP.PRM.uiMode == "PRM") then return nil, "" end
	local map, sig = {}, {}
	for _, p in ipairs(Guest.Pass:List(CommDKP:GetCurrentTeamIndex())) do
		if CommDKP:IsGuildMember(p.n) == false then                        -- nil: the guild roster is not loaded
			local key = p.n:lower()
			map[key] = p.st
			sig[#sig + 1] = key .. "=" .. p.st
		end
	end
	return map, table.concat(sig, ";")
end

-- Read once per display pass, never per row or scroll tick. While unavailable it is asked again on the next paint.
local guestMarks, guestSig, guestVer, guestOfficer = nil, "", nil, nil
local function GuestMarks()
	if guestMarks and guestVer == dispVer and guestOfficer == core.IsOfficer then return guestMarks end
	guestVer, guestOfficer = dispVer, core.IsOfficer
	guestMarks, guestSig = ReadGuestMarks()
	return guestMarks
end

-- Pass, invite or guild roster changes: repaint only when an icon would change. Hidden window: the next paint re-reads.
local function FollowGuestMarks()
	guestMarks = nil
	local ui = CommDKP.UIConfig
	if not (ui and ui:IsShown()) then return end
	local _, sig = ReadGuestMarks()
	if sig ~= guestSig then CommDKP:DKPTable_Update() end
end

local function Disp(rec, center, teamId)
	local d = DISP[rec]
	if d and d.ver == dispVer then return d end
	d = d or {}
	d.ver = dispVer
	d.c = CommDKP:GetCColors(rec.class or "UNKNOWN")                       -- D-38.14
	d.key = type(rec.player) == "string" and rec.player:lower() or ""
	d.isSelf = CommDKP:IsSelf(rec.player) and true or false
	if center == "class" then d.center = API_CLASSES[rec.class] or _G.UNKNOWN or "Unknown"         -- D-38.14 (BR-38.78)
	elseif center == "rank" then d.center = (not teamId) and (CommDKP:GetGuildRank(rec.player)) or nil   -- team rank stays live
	elseif center == "spec" then d.center = rec.spec or L["NOSPECREPORTED"]                         -- D-62.6: no SV back-fill
	elseif center == "role" then d.center = rec.role or L["NOROLEDETECTED"]
	elseif center == "version" then d.center = rec.version or "Unknown"                             -- AD-26.4.5
	else d.center = nil end
	DISP[rec] = d
	return d
end

-- AD-62 (62B) §5.3 / R-5: derived, read-only selection set; core.SelectedData stays the public array.
local selRef, selStamp, selSet = nil, nil, {}
local function SelectedSet()
	local sd = core.SelectedData
	if type(sd) ~= "table" then return {} end
	local st = CommDKP.Index_Stamp and CommDKP:Index_Stamp(sd) or 0
	if sd ~= selRef or st ~= selStamp or not CommDKP.Index_Stamp then
		selSet = {}
		for i = 1, #sd do
			local p = type(sd[i]) == "table" and sd[i].player
			if type(p) == "string" then selSet[p:lower()] = true end
		end
		selRef, selStamp = sd, st
	end
	return selSet
end

-- AD-62 (62B) §5.4 (P2-L-4): static row handlers; they read row.player (set at paint, cleared on hidden rows).
local function Row_OnEnter(self)
	local player = self.player
	if not player then return end
	CommDKP:ShowPlayerHistoryTooltip(self, player)                     -- AD-24.2.5 (BR-17.1)
	local _, pass = GuestRow(player)                                   -- CDKP-091 (UX §1.4)
	if pass and (pass.st == "ACT" or pass.st == "INV") then
		GameTooltip:AddLine(L[pass.st == "ACT" and "GUEST_PASS_ACTIVE" or "GUEST_ROSTER_INVITE_SENT"], 0.545, 0.855, 0.824)
		GameTooltip:Show()
	end
	if self.cdkpRosterPRM then ShowPromoteFor(self, player) end         -- set by PaintRosterRow, cleared by ClearRosterRow
end
local function Row_OnLeave(self)
	if self.cdkpRosterPRM then LeaveRosterRow() else GameTooltip:Hide() end
end
-- CDKP-081 84K (AD-84 s9.3, D-81.11): the only menu a "Not on roster" row offers.
local function PlusOneOnlyMenu(self)
	local name = self.cdkpP1Only
	if not (core.IsOfficer and name) then return end
	LibDD:EasyMenu({
		{ text = name, isTitle = true, notCheckable = true },
		{ text = L["PLUS1_ADJUST"], notCheckable = true, func = function()
			LibDD:CloseDropDownMenus()
			local ui = CommDKP.PlusOneUI                             -- installed by chunk 84L
			if ui and ui.OpenAdjust then ui:OpenAdjust(name) end
		end },
	}, menuFrame, "cursor", 0, 0, "MENU", 1)
end
local function Row_OnMouseDown(self, button)
	if button ~= "RightButton" then return end
	if self.cdkpP1Divider then return end
	if self.cdkpP1Only then return PlusOneOnlyMenu(self) end
	RightClickMenu(self)
end
local function Empty_OnClick() CommDKP_RestoreFilterOptions() end          -- restores filter selections to default on click
CommDKP.RosterSeams = { onEnter = Row_OnEnter, onLeave = Row_OnLeave, onMouseDown = Row_OnMouseDown,
	onClick = DKPTable_OnClick, emptyClick = Empty_OnClick }             -- test seam (session-only)

local function CreateRow(parent, id) -- Create 3 buttons for each row in the list
		local f = CreateFrame("Button", "$parentLine"..id, parent)
		f.DKPInfo = {}
		f:SetSize(core.TableWidth, core.TableRowHeight)
		W.StyleRow(f, id)                 -- §12.2.10 stripe (odd rows) + bg3 hover; replaces the old highlight texture
		PaintRow(f, false)
		f:SetScript("OnClick", DKPTable_OnClick)
		for i=1, 3 do
			f.DKPInfo[i] = W.CreateText(f, "body", nil, "LEFT");      -- §12.2.10 cells: GameFontHighlight (class / DKP colors unchanged, Q8)
			if (i==1) then
				f.DKPInfo[i].rowCounter = W.CreateText(f, "caption", nil, "LEFT", "textMuted");
				f.DKPInfo[i].rowCounter:SetPoint("LEFT", f, "LEFT", 3, 0);
			end
			if (i==3) then
				f.DKPInfo[i].adjusted = W.CreateText(f, "caption", nil, "LEFT", "textMuted");
				f.DKPInfo[i].adjusted:SetPoint("LEFT", f.DKPInfo[3], "RIGHT", 3, 0);

				-- D-39.E: always created, so a mode switch without /reload cannot hit a nil index
				f.DKPInfo[i].rollrange = W.CreateText(f, "caption", nil, "CENTER", "textMuted");
				f.DKPInfo[i].rollrange:SetPoint("CENTER", 115, 0);
				f.DKPInfo[i].rollrange:Hide()  -- D-40.1: hidden until a roll mode is active (AC-34.1 parity with v1.0.0)

				f.DKPInfo[i].adjustedArrow = f:CreateTexture(nil, "OVERLAY", nil, -8);
				f.DKPInfo[i].adjustedArrow:SetPoint("RIGHT", f, "RIGHT", -10, 0);
				f.DKPInfo[i].adjustedArrow:SetColorTexture(0, 0, 0, 0.5)
				f.DKPInfo[i].adjustedArrow:SetSize(8, 12);
			end
		end
		f.DKPInfo[1]:SetPoint("LEFT", 30, 0)
		f.DKPInfo[2]:SetPoint("CENTER")
		f.DKPInfo[3]:SetPoint("RIGHT", -80, 0)


		f:SetScript("OnMouseDown", Row_OnMouseDown)   -- AD-62 (62B) §5.4: static handlers wired once
		f:SetScript("OnEnter", Row_OnEnter)
		f:SetScript("OnLeave", Row_OnLeave)

		return f
end

---------------------------------------
-- AD-70 §8.5 (UX §4): "Waiting for team data" panel over the row region while a Community Team member has no full copy.
---------------------------------------
-- the viewed Community or Guest Team's id while it is still waiting for its data, else nil
local function WaitingTeam()
	local teamId = PRMTeam()
	if not teamId then return nil end
	local PRM = CommDKP.PRM
	if PRM.IsForeign and PRM.IsForeign(teamId) then        -- CDKP-091: before Trust, which knows no foreign team
		local team = PRM:ResolveTeam(teamId)
		if team and team.asOf == nil then return teamId end
		return nil
	end
	local Trust = PRM.Trust
	if Trust and Trust:IsWaiting(teamId) then return teamId end
	return nil
end

local function BuildWaitPanel()
	local panel = CreateFrame("Frame", nil, CommDKP.DKPTable)
	panel:SetAllPoints(CommDKP.DKPTable)
	panel:EnableMouse(false)
	panel.Glyph = panel:CreateTexture(nil, "ARTWORK")
	panel.Glyph:SetSize(36, 36)
	panel.Glyph:SetPoint("TOP", panel, "TOP", 0, -24)
	panel.Glyph:SetTexture(TEX_PIPS)
	panel.Title = W.CreateText(panel, "title", nil, "CENTER", "gold")
	panel.Title:SetPoint("TOP", panel, "TOP", 0, -72)
	local function Line(role, colour, above, gap)
		local fs = W.CreateText(panel, role, nil, "CENTER", colour)
		fs:SetWidth(400)
		fs:SetWordWrap(true)
		fs:SetPoint("TOP", above, "BOTTOM", 0, -gap)
		return fs
	end
	panel.Body = Line("body", nil, panel.Title, 8)
	panel.Guide = Line("caption", "textMuted", panel.Body, 8)
	panel.Divider = panel:CreateTexture(nil, "ARTWORK")
	panel.Divider:SetSize(380, 1)
	panel.Divider:SetPoint("TOP", panel.Guide, "BOTTOM", 0, -8)
	panel.Divider:SetColorTexture(W.Colour("line"))
	panel.Status = Line("caption", "textMuted", panel.Divider, 16)
	panel:Hide()
	CommDKP.DKPTable.WaitPanel = panel
	return panel
end

local function PaintWaitArt(panel, receiving)
	local art = CommDKP.PRM.ContextBar and CommDKP.PRM.ContextBar.PipArt
	if not art then return end
	if receiving then art.DrawCell(panel, panel.Glyph, 0.500, 0.625, "D9AD33", true)
	else art.DrawCell(panel, panel.Glyph, 0.875, 1.000, "F0A23B", false) end
end

-- CDKP-091 (UX §2.4): a Guest Team before its first sync. Receiving once a round names its officer.
local function PaintGuestWait(panel, teamId)
	local PRM = CommDKP.PRM
	local team = PRM:ResolveTeam(teamId)
	local ui = PRM.TeamProviderSync and PRM.TeamProviderSync(teamId) or {}
	local receiving = ((ui.auto or ui.manual) and ui.officer) and true or false
	local guild = W.StripEscapes(team.guild or "")

	PaintWaitArt(panel, receiving)
	panel.Title:SetText(receiving and L["GUEST_RECV_TITLE"] or L["GUEST_WAIT_TITLE"])
	local body = receiving and L["GUEST_RECV_BODY"] or L["GUEST_WAIT_BODY"]:format(guild)
	panel.Body:SetText(L["GUEST_LABEL"]:format(W.StripEscapes(team.meta and team.meta.name or ""), guild) .. "\n" .. body)
	panel.Guide:SetText("")
	panel.Status:SetText(receiving and L["GUEST_RECV_STATUS"]:format(W.SafeText(ui.officer)) or L["GUEST_WAIT_STATUS"])
	panel.Status:SetTextColor(W.Colour(receiving and "D9AD33" or "textMuted"))
end

-- Receiving, last attempt failed, or waiting
local function PaintWaitVariant(panel, teamId)
	local PRM = CommDKP.PRM
	if PRM.IsForeign and PRM.IsForeign(teamId) then return PaintGuestWait(panel, teamId) end
	local ui = PRM.Pull and PRM.Pull:UIState(teamId) or {}
	local receiving = PRM.Trust:DisplayState(teamId) == "SYNCING"
	local team = PRM:ResolveTeam(teamId)

	PaintWaitArt(panel, receiving)

	if receiving then
		panel.Title:SetText(L["CTSYNC_PANEL_TITLE_RECV"] or "Receiving team data")
	else
		panel.Title:SetText(L["CTSYNC_PANEL_TITLE_WAIT"] or "Waiting for team data")
	end
	local body = L["CTSYNC_PANEL_BODY"] or "You've joined %s. Its roster, DKP and history haven't arrived yet."
	panel.Body:SetText(body:format(W.StripEscapes(team and team.meta and team.meta.name)))

	local guide, status, colour
	if receiving then
		guide = L["CTSYNC_PANEL_GUIDE_RECV"] or "Keep playing. The roster fills in when the transfer completes."
		if ui.officer then
			status = (L["CTSYNC_PANEL_STATUS_RECV"] or "Updating from %s..."):format(W.SafeText(ui.officer))
		else
			-- a join push or group catch-up names no officer here: the unnamed short form (UX §3.3)
			status = L["CTSYNC_RES_UPDATING_S"] or "Updating..."
		end
		colour = "D9AD33"
	else
		guide = L["CTSYNC_PANEL_GUIDE_WAIT"]
			or "This happens automatically when you're grouped with an officer, or one shows online in your guild or friends list. To ask now, press Sync Now above."
		if ui.lastFail then
			status = L["CTSYNC_PANEL_STATUS_FAIL"]
				or "No officer reachable. It tries again when you group with one, or one shows online in your guild or friends list."
			colour = "F0A23B"
		else
			status = L["CTSYNC_PANEL_STATUS_WAIT"] or "Waiting for an officer..."
			colour = "textMuted"
		end
	end
	panel.Guide:SetText(guide)
	panel.Status:SetText(status)
	panel.Status:SetTextColor(W.Colour(colour))
end

local waitRepaintQueued = false

-- CB:PaintPips calls this. A PULLR "up" ends the wait with no rebuild (D-70.20), so the table is repainted from here.
function CommDKP:PaintWaitPanel()
	local tbl = self.DKPTable
	local panel = tbl and rawget(tbl, "WaitPanel")
	if not (panel and panel:IsShown()) then return end
	-- Ops:WhenSettled runs in the settled team's context, which need not be the viewed one: repaint on the next
	-- frame, outside any bound scope, instead of reading that team as the viewed team.
	local PRM = self.PRM
	if PRM and PRM.IsUIActiveContext and not PRM:IsUIActiveContext() then
		if not waitRepaintQueued then
			waitRepaintQueued = true
			C_Timer.After(0, function()
				waitRepaintQueued = false
				self:PaintWaitPanel()
			end)
		end
		return
	end
	local teamId = WaitingTeam()
	if not teamId then return self:DKPTable_Update() end
	PaintWaitVariant(panel, teamId)
end

-- CDKP-081 84K (AD-84 s9.3): MS > OS +1 cells. Display only: no stored field is read for writing or changed.
local P1_ROW_BASE_COLOR = { 1, 1, 1, 1 }
local function P1Centers(track)                       -- row x of the +1 cell centres (the DKP column is the right 40%)
	local x0, w = core.TableWidth * 0.6, core.TableWidth * 0.4
	if track then return x0 + w * 0.25, x0 + w * 0.75 end
	return x0 + w * 0.5, nil
end
local function P1Cell(row, track)                      -- re-anchors DKPInfo[3] (+ the OS cell) once per paint of a +1 row
	local cx1, cx2 = P1Centers(track)
	local c3 = row.DKPInfo[3]
	if not row.cdkpP1Cols then
		row.cdkpP1Cols = true
		P1_ROW_BASE_COLOR[1], P1_ROW_BASE_COLOR[2], P1_ROW_BASE_COLOR[3], P1_ROW_BASE_COLOR[4] = c3:GetTextColor()
		row.cdkpP1Base = { P1_ROW_BASE_COLOR[1], P1_ROW_BASE_COLOR[2], P1_ROW_BASE_COLOR[3], P1_ROW_BASE_COLOR[4] }
	end
	c3:ClearAllPoints(); c3:SetPoint("CENTER", row, "LEFT", cx1, 0)
	c3.adjusted:SetText(""); c3.adjustedArrow:SetTexture(nil)
	local rr = c3.rollrange; if rr then rr:SetText(""); rr:Hide() end
	if not row.P1os then row.P1os = W.CreateText(row, "body", nil, "CENTER") end
	if cx2 then
		row.P1os:ClearAllPoints(); row.P1os:SetPoint("CENTER", row, "LEFT", cx2, 0); row.P1os:Show()
	else
		row.P1os:Hide()
	end
end
local function P1Restore(row)                          -- back to the Total DKP cell layout
	if not row.cdkpP1Cols then return end
	row.cdkpP1Cols = nil
	local c3 = row.DKPInfo[3]
	c3:ClearAllPoints(); c3:SetPoint("RIGHT", row, "RIGHT", -80, 0)
	local b = row.cdkpP1Base
	if b then c3:SetTextColor(b[1], b[2], b[3], b[4]) end
	if row.P1os then row.P1os:Hide() end
end
local function P1ResetFlags(row)
	row.cdkpP1Only, row.cdkpP1Divider = nil, nil
end

-- Holders that are not in the viewed team's roster. Cached by P1 stamp + roster stamp + Track.
local pugCache = { sig = nil, list = {} }
local function P1Pugs(teamKey, state, track)
	local roster = CommDKP:GetTable(CommDKP_DKPTable, true) or {}
	local sig = tostring(teamKey) .. "|" .. tostring(state.version) .. "|" .. tostring(CommDKP:Index_Stamp(roster)) .. "|" .. #roster .. "|" .. tostring(track)
	if pugCache.sig == sig then return pugCache.list end
	local onRoster = {}
	for i = 1, #roster do
		local p = roster[i] and roster[i].player
		if type(p) == "string" then onRoster[p:lower()] = true end
	end
	local list = {}
	for _, k in ipairs(state.holders) do
		if not onRoster[k] and ((state.ms[k] or 0) > 0 or (track and (state.os[k] or 0) > 0)) then
			list[#list + 1] = k
		end
	end
	pugCache.sig, pugCache.list = sig, list
	return list
end

-- AD-86 §2.6: Loot Council hides the DKP cells. Idempotent; only touches rows it hid. Display only.
local function LCCells(row, hide)
	if not hide and not row.cdkpLCHidden then return end
	row.cdkpLCHidden = hide or nil
	local c3 = row.DKPInfo[3]
	c3:SetShown(not hide); c3.adjusted:SetShown(not hide); c3.adjustedArrow:SetShown(not hide)
	if hide and c3.rollrange then c3.rollrange:Hide() end
end

local lastLC           -- AD-86 §2.6: last Loot Council state applied to the roster header
local lastRollHeader   -- CDKP-039 45G: last IsRollCapture state applied to the roster header
local lastP1           -- CDKP-081 84K: last MS > OS +1 state applied to the roster header
function CommDKP:DKPTable_Update()
	local ui = CommDKP.UIConfig
	if not (ui and ui:IsShown()) then return end                 -- D-38.12 (BR-38.66): no main window yet

	local rollNow = CommDKP.RollRules.IsRollCapture(core.DB.modes) and true or false
	if rollNow ~= lastRollHeader and CommDKP.ApplyRollColumnHeader then
		lastRollHeader = rollNow
		CommDKP:ApplyRollColumnHeader()
	end
	local probe = core.UIProbe; if probe then probe.render = (probe.render or 0) + 1 end   -- AD-62 (62B)

	-- CDKP-081 84K: zero extra work outside MS > OS +1 (one boolean compare after the leave pass)
	local p1 = CommDKP.RollRules.IsPlusOne(core.DB.modes)
	local p1Key, p1State, p1Track, p1Pugs, p1Pad
	if p1 then
		local P1 = CommDKP.PlusOne
		p1Key = P1.TeamKey()
		p1State = P1.State(p1Key)
		p1Track = CommDKP.RollRules.TrackOS(core.DB.modes)
		p1Pugs = P1Pugs(p1Key, p1State, p1Track)
		CommDKP:ApplyPlusOneHeader(true, p1Track, p1Key, #p1State.holders)
	elseif lastP1 then
		CommDKP:ApplyPlusOneHeader(false)
	end
	lastP1 = p1

	-- AD-86 §2.6: after the +1 block, so +1 <-> Loot Council swaps end in the right state
	local lc = CommDKP.RollRules.IsLootCouncil(core.DB.modes)
	if (lc or lastLC) and CommDKP.ApplyLootCouncilHeader then CommDKP:ApplyLootCouncilHeader(lc) end
	lastLC = lc

	-- AD-62 (62B) §5.1: repair block removed (CommDKP:RepairRosterRecords runs in the sort pass); limited-view rebuild removed (D-62.11).
	local wt = core.WorkingTable
	local numOptions = #wt
	local offset = FauxScrollFrame_GetOffset(CommDKP.DKPTable) or 0
	local rounding = core.DB.modes.rounding
	local center = core.CenterSort
	local Rows = CommDKP.DKPTable.Rows
	local sel = SelectedSet()
	local teamId, teamCtx = PRMTeam()                      -- AD-43 §5.2: one standby set per pass
	local standbySet = teamId and StandbySet() or nil
	local stateReader = teamId and not IsGuestTeam(teamId) and CommDKP.PRM.Roster:StateReader(teamId) or nil
	-- display-memo signature, once per call (not per row): center column, team, roster revision
	local sig = tostring(center) .. "|" .. tostring(teamId) .. "|" .. tostring(CommDKP.GuildRoster_GetRev and CommDKP:GuildRoster_GetRev() or 0)
	if sig ~= dispSig then dispSig = sig; dispVer = dispVer + 1 end
	local guests = not teamId and GuestMarks() or nil      -- AD-93

	if p1 and numOptions > 0 and #p1Pugs > 0 then p1Pad = #p1Pugs + 1 end   -- divider + display-only rows after the roster

	local waitTeam = WaitingTeam()                         -- AD-70 §8.5: no row of a partial copy is ever shown
	local waitPanel = rawget(CommDKP.DKPTable, "WaitPanel")
	if waitTeam then
		waitPanel = waitPanel or BuildWaitPanel()
		waitPanel:Show()
		PaintWaitVariant(waitPanel, waitTeam)
		numOptions = 0
		p1Pad = nil
	elseif waitPanel then
		waitPanel:Hide()
	end
	local rosterCount = numOptions
	if p1Pad then numOptions = numOptions + p1Pad end

	for i=1, core.TableNumRows do     -- show rows if they have values
		local row, index = Rows[i], offset + i
		local rec = not waitTeam and wt[index]
		if rec then
			local d = Disp(rec, center, teamId)
			row:Show()
			row.index = index
			row.player = rec.player                              -- AD-62 §5.4: handlers read row.player
			if row.cdkpP1Only or row.cdkpP1Divider then P1ResetFlags(row) end
			if p1 then P1Cell(row, p1Track) else P1Restore(row) end
			row.DKPInfo[1]:SetText(rec.player)
			row.DKPInfo[1].rowCounter:SetText(index)
			row.DKPInfo[1]:SetTextColor(d.c.r, d.c.g, d.c.b, 1)

			local mid = d.center
			if center == "rank" and teamId then mid = (CommDKP:GetDisplayRank(rec.player, teamCtx)) end   -- AD-52 D-52.4: live, display only (I-62.6)
			if mid ~= nil then row.DKPInfo[2]:SetText(mid) end

			local CheckAdjusted = rec.dkp - rec.previous_dkp;
			if p1 then
				W.PaintPlusOne(row.DKPInfo[3], p1State.ms[d.key] or 0)
				if p1Track then W.PaintPlusOne(row.P1os, p1State.os[d.key] or 0) end
			else
			row.DKPInfo[3]:SetText(CommDKP_round(rec.dkp, rounding))
			if(CheckAdjusted > 0) then
				CheckAdjusted = strjoin("", "+", CheckAdjusted)
				row.DKPInfo[3].adjustedArrow:SetTexture("Interface\\AddOns\\CommunityDKPForever\\Media\\Textures\\green-up-arrow.png");
			elseif (CheckAdjusted < 0) then
				row.DKPInfo[3].adjustedArrow:SetTexture("Interface\\AddOns\\CommunityDKPForever\\Media\\Textures\\red-down-arrow.png");
			else
				row.DKPInfo[3].adjustedArrow:SetTexture(nil);
			end
			row.DKPInfo[3].adjusted:SetText("("..CommDKP_round(CheckAdjusted, rounding)..")");
			end

			local rr = row.DKPInfo[3].rollrange
			if p1 then
				rr:SetText(""); rr:Hide()
			elseif rollNow then
				local lo, hi = CommDKP.RollRules.Range(core.DB.modes.rolls, rec.dkp)   -- D-39.D/E
				rr:SetText("("..lo.."-"..hi..")")
				rr:Show()  -- D-40.1
			else
				rr:SetText("")
				rr:Hide()  -- D-40.1
			end

			PaintRow(row, sel[d.key] == true)
			if d.isSelf then
				row.DKPInfo[2]:SetText("|cff00ff00"..row.DKPInfo[2]:GetText().."|r")
				if not p1 then row.DKPInfo[3]:SetText("|cff00ff00"..CommDKP_round(rec.dkp, rounding).."|r") end
				row:GetNormalTexture():SetAlpha(0.8)
			end
			if teamId then
				PaintRosterRow(row, rec, standbySet[rec.player] == true, stateReader)
			else
				ClearRosterRow(row)
				local st = guests and guests[d.key]
				if st then PaintGuestRow(row, st) end
			end
		elseif p1Pad and index <= numOptions then
			-- CDKP-081 84K (Delta-81.11): divider + "Not on roster" rows live only here, never in core.WorkingTable
			local j = index - rosterCount
			row:Show()
			row.index = index
			row.player = nil
			ClearRosterRow(row)
			P1Cell(row, p1Track)
			PaintRow(row, false)
			row:GetNormalTexture():SetAlpha(0)
			row.DKPInfo[1].rowCounter:SetText("")
			local info = row.DKPInfo
			if j == 1 then
				row.cdkpP1Divider, row.cdkpP1Only = true, nil
				info[1]:SetText(""); info[3]:SetText("")
				if row.P1os then row.P1os:SetText("") end
				info[2]:SetText("|cff9a9488"..L["PLUS1_NOTROSTER"].."|r")
			else
				local k = p1Pugs[j - 1]
				local nm = p1State.names[k] or k
				row.cdkpP1Divider, row.cdkpP1Only = nil, nm
				info[1]:SetText(nm)
				info[1]:SetTextColor(0.847, 0.816, 0.753, 1)      -- #D8D0C0
				info[2]:SetText("\226\128\147")
				W.PaintPlusOne(info[3], p1State.ms[k] or 0)
				if p1Track then W.PaintPlusOne(row.P1os, p1State.os[k] or 0) end
			end
		else
			row:Hide()
			row.player = nil                                     -- AD-62 §5.4
			row.cdkpP1Only, row.cdkpP1Divider = nil, nil
		end
		LCCells(row, lc)
	end

	if not waitTeam and #wt == 0 then  		-- Displays "No Entries Returned" if the result of filter combinations yields an empty table
		local row1 = Rows[1]
		ClearRosterRow(row1)
		row1.player = nil
		P1ResetFlags(row1); P1Restore(row1)
		row1.DKPInfo[1].rowCounter:SetText("")
		row1.DKPInfo[1]:SetText("")
		row1.DKPInfo[2]:SetText("|cffff6060"..L["NOENTRIESRETURNED"].."|r")
		row1.DKPInfo[3]:SetText("")
		row1.DKPInfo[3].adjusted:SetText("")
		row1.DKPInfo[3].adjustedArrow:SetTexture(nil)
		local rr = row1.DKPInfo[3].rollrange; if rr then rr:SetText(""); rr:Hide() end
		row1:SetScript("OnEnter", nil)
		row1:SetScript("OnMouseDown", Empty_OnClick)
		row1:SetScript("OnClick", Empty_OnClick)
		LCCells(row1, lc)
		row1:Show()
	elseif not waitTeam then
		Rows[1]:SetScript("OnEnter", Row_OnEnter)
		Rows[1]:SetScript("OnMouseDown", Row_OnMouseDown)
		Rows[1]:SetScript("OnClick", DKPTable_OnClick)
	end

	CheckPromote(standbySet)

	CommDKP.DKPTable.counter.t:SetText((waitTeam and 0 or #wt).." "..L["ENTRIESSHOWN"]);    -- updates "Entries Shown" at bottom of DKPTable

	FauxScrollFrame_Update(CommDKP.DKPTable, numOptions, core.TableNumRows, core.TableRowHeight, nil, nil, nil, nil, nil, nil, true) -- alwaysShowScrollBar= true to stop frame from hiding
end

function CommDKP:DKPTable_Create()
	-- UX §12.3.1: the table lives in the Roster Card body, under the 24 px column strip. 23 rows x 18 = 414 (+3)
	-- between the strip and the 34 px footer (B12: only core.TableNumRows sets the count). The card provides the frame.
	local rosterCard = CommDKP.UIConfig.RosterCard
	local host = (rosterCard and rosterCard.Body) or CommDKP.UIConfig
	CommDKP.DKPTable = CreateFrame("ScrollFrame", "CommDKPDisplayScrollFrame", host, "FauxScrollFrameTemplate, BackdropTemplate")
	CommDKP.DKPTable:SetSize(core.TableWidth, core.TableRowHeight*core.TableNumRows+3)
	CommDKP.DKPTable:SetPoint("TOPLEFT", host, "TOPLEFT", 0, -24)

	
	CommDKP.DKPTable:SetClipsChildren(false);

	CommDKP.DKPTable.ScrollBar = FauxScrollFrame_GetChildFrames(CommDKP.DKPTable)
	CommDKP.DKPTable.Rows = {}
	for i=1, core.TableNumRows do
		CommDKP.DKPTable.Rows[i] = CreateRow(CommDKP.DKPTable, i)
		if i==1 then
			CommDKP.DKPTable.Rows[i]:SetPoint("TOPLEFT", CommDKP.DKPTable, "TOPLEFT", 0, -2)
		else  
			CommDKP.DKPTable.Rows[i]:SetPoint("TOPLEFT", CommDKP.DKPTable.Rows[i-1], "BOTTOMLEFT")
		end
	end
	CommDKP.DKPTable:SetScript("OnVerticalScroll", function(self, offset)
		FauxScrollFrame_OnVerticalScroll(self, offset, core.TableRowHeight, CommDKP.DKPTable_Update)
	end)
	W.AttachFauxRail(CommDKP.DKPTable, host)          -- §12.2.8: 6 px rail at the table's right, inside the card

	-- §12.2.11 sync pip: SeedVerify (16 x 16, same OnEnter/OnLeave/OnMouseDown) on the Roster Card footer, LEFT (10, 0).
	local footer = (rosterCard and rosterCard.Footer) or CommDKP.DKPTable
	CommDKP.DKPTable.SeedVerify = CreateFrame("Frame", nil, footer);
	if rosterCard then
		CommDKP.DKPTable.SeedVerify:SetPoint("LEFT", footer, "LEFT", 10, 0);
	else
		CommDKP.DKPTable.SeedVerify:SetPoint("TOPLEFT", CommDKP.DKPTable, "BOTTOMLEFT", 0, -15);
	end
	CommDKP.DKPTable.SeedVerify:SetSize(16, 16);
	CommDKP.DKPTable.SeedVerify:SetScript("OnLeave", function(self)
		GameTooltip:Hide()
	end)
	-- AD-58 §6.3: the pip has no click action (Broadcast UI retired).

	CommDKP.DKPTable.SeedVerifyIcon = CommDKP.DKPTable.SeedVerify:CreateTexture(nil, "ARTWORK", nil)   -- seed verify (footer left) pip fill
	W.StyleStatusPip(CommDKP.DKPTable.SeedVerify, CommDKP.DKPTable.SeedVerifyIcon)
	W.SetPipState(CommDKP.DKPTable.SeedVerifyIcon, true)   -- same initial state as the old out-of-date texture

	-- AD-40 §6.1: the four-state Community Teams pip; CB:PaintPips owns it.
	local prmPip = CommDKP.DKPTable.SeedVerify:CreateTexture(nil, "ARTWORK", nil, 1)
	prmPip:SetSize(16, 16)
	prmPip:SetPoint("CENTER", CommDKP.DKPTable.SeedVerify, "CENTER", 0, 0)
	prmPip:SetTexture(TEX_PIPS)
	prmPip:Hide()
	CommDKP.DKPTable.SeedVerifyPRM = prmPip

	if CommDKP.Theme then CommDKP.Theme:Register(CommDKP.DKPTable, PaintTableKit) end   -- AD-40 §6.3
end

-- AD-93 (CDKP-093): the Guest icon follows Pass changes and, once CoreIndex's roster debounce has settled, guild joins
-- and leaves.
do
	local Pass = CommDKP.Guest and CommDKP.Guest.Pass
	if Pass and Pass.Subscribe then
		Pass:Subscribe(FollowGuestMarks)
		local gen = 0
		local ev = CreateFrame("Frame")
		ev:RegisterEvent("GUILD_ROSTER_UPDATE")
		ev:SetScript("OnEvent", function()
			gen = gen + 1
			local mine = gen
			C_Timer.After(1, function() if mine == gen then FollowGuestMarks() end end)
		end)
	end
end
