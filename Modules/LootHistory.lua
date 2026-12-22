local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;
local LibDD = LibStub:GetLibrary("LibUIDropDownMenu-4.0");
local DD = CommDKP.DD                     -- AD-16.3: selector protocol (the right-click menuFrame below stays on LibDD, Q4)
local W = CommDKP.Widgets
local menu = {}
local curDropDownMenuFilterCategory = L["NOFILTER"];
local curfilterValue = nil;
local sortDropdown, curSelected       -- CDKP-012f1: file-local (were accidental globals)
local zoneBossDropdown                 -- AD-22.2.3: global frame name "CommDKPLootZoneBossDropDown"
local curZoneFilter, curBossFilter     -- nil = No Filter; curBossFilter is only ever set together with curZoneFilter
local activeFilter                     -- the filter the current row set was built with (hoisted for SetZoneBoss, AD-22.2.3)

local menuFrame = LibDD:Create_UIDropDownMenu("CommDKPDeleteLootMenuFrame", UIParent)
CommDKP.Widgets.RegisterContextMenu(menuFrame) -- CDKP-019 (AD-27.2.3)

---------------------------------------
-- AD-22.2.2: Filter card geometry — caption re-fit (idempotent; overrides the 300-px creation width)
---------------------------------------
local FILTER_DD_W, FILTER_CAP_W = 160, 160      -- AD-22.2.2
local function LayoutFilterCaption(tab)
	local inst, body = tab and tab.inst, tab and tab.FilterCard and tab.FilterCard.Body
	if not (inst and body) then return end
	inst:ClearAllPoints()
	inst:SetPoint("RIGHT", body, "RIGHT", -W.PAD, 0)
	inst:SetWidth(FILTER_CAP_W)
	inst:SetJustifyH("RIGHT")
end

---------------------------------------
-- AD-22.2.3 (CDKP-015a): Zone / Boss filter dropdown — helpers, index, menu builder, setter
---------------------------------------
local PAGE = 20                                             -- "paged in 20s exactly like the existing dropdowns"
local function Blank(s) return type(s) ~= "string" or s:match("^%s*$") ~= nil end
local function SortAZ(list)                                 -- list of { label = string, ... }; case-insensitive, stable tiebreak
	table.sort(list, function(a, b)
		local la, lb = a.label:lower(), b.label:lower()
		if la ~= lb then return la < lb end
		return a.label < b.label
	end)
end
local function Initial(s) return s:match("^[%z\1-\127\194-\244][\128-\191]*") or "" end   -- UTF-8 safe first glyph
local function Separator(level) DD:UIDropDownMenu_AddButton({ text = "", disabled = true, notCheckable = true }, level) end
-- Emits `items` at `level`: all of them if <= 20; else range rows ("A-F") that open pageMenu(p); or one page if `page` is set.
local function AddPaged(level, items, page, emit, pageMenu, pageChecked)
	if page then
		for i = (page - 1) * PAGE + 1, math.min(page * PAGE, #items) do emit(items[i]) end
	elseif #items <= PAGE then
		for i = 1, #items do emit(items[i]) end
	else
		for p = 1, math.ceil(#items / PAGE) do
			local first, last = items[(p - 1) * PAGE + 1], items[math.min(p * PAGE, #items)]
			DD:UIDropDownMenu_AddButton({ text = Initial(first.label) .. "-" .. Initial(last.label), hasArrow = true,
				isNotRadio = true, menuList = pageMenu(p), checked = pageChecked and pageChecked(p) or false }, level)
		end
	end
end

-- AD-61 §4.1: lazy, stamped filter lists (players, items, zone/boss index). Built by one O(N) pass the first time a
-- dropdown level needs them after a Loot change (keyed by Index_Stamp); never at Initialize, never per award.
local lists = {}                                            -- { ver, loot, players, items, itemKey, itemInitial, zones, byZone }
local function NameKey(link)                                -- item display name (text between [ and ]); whole string when malformed (D-61.7)
	local s1, e1 = strfind(link, "%[", 1), strfind(link, "%]", 1)
	if s1 and e1 then return strsub(link, s1 + 1, e1 - 1) end
	return link
end
local function FilterLists()
	local loot = CommDKP:GetTable(CommDKP_Loot, true)
	local ver = CommDKP:Index_Stamp(loot)
	if lists.ver == ver and lists.loot == loot and lists.players then return lists end
	local players, items, itemKey, itemInitial = {}, {}, {}, {}
	local seenP, seenI = {}, {}
	local zones, byZone = {}, {}
	for i = 1, #loot do
		local e = loot[i]
		if type(e) == "table" and e.hidden ~= true then   -- AD-84 §9.7: +1 event rows never reach the filter lists
			local pl = e.player
			if type(pl) == "string" and not e.de then
				local k = pl:lower()
				if not seenP[k] then seenP[k] = true; players[#players + 1] = pl end
			end
			local lk = e.loot
			if type(lk) == "string" and strmatch(lk, "item[%-?%d:]+") then
				local k = lk:lower()
				if not seenI[k] then
					seenI[k] = true
					items[#items + 1] = lk
					local nm = NameKey(lk)
					itemKey[lk] = nm
					itemInitial[lk] = strsub(nm, 1, 1)      -- first BYTE of the name (byte-identical to the legacy label)
				end
			end
			if not Blank(e.zone) then
				local z = byZone[e.zone]
				if not z then z = { label = e.zone, bosses = {}, seen = {} }; byZone[e.zone] = z; zones[#zones + 1] = z end
				if not Blank(e.boss) and not z.seen[e.boss] then z.seen[e.boss] = true; z.bosses[#z.bosses + 1] = { label = e.boss } end
			end
		end
	end
	table.sort(players, function(a, b) return a < b end)
	table.sort(items, function(a, b)                        -- D-61.4: ties -> byte order of the full link
		local ka, kb = itemKey[a], itemKey[b]
		if ka ~= kb then return ka < kb end
		return a < b
	end)
	SortAZ(zones); for _, z in ipairs(zones) do SortAZ(z.bosses) end
	lists.ver, lists.loot = ver, loot
	lists.players, lists.items, lists.itemKey, lists.itemInitial = players, items, itemKey, itemInitial
	lists.zones, lists.byZone = zones, byZone
	core.HistProbe = core.HistProbe or {}
	core.HistProbe.listBuild = (core.HistProbe.listBuild or 0) + 1
	return lists
end
local initializing = false                                  -- AD-61 §4.2: true while DD:UIDropDownMenu_Initialize runs the level-1 probe call
local lootDirty = true                                      -- AD-61 §4.4: set when an update was skipped (pane not selected)

local SetZoneBoss                                           -- forward declaration (defined below ZoneBossInit)

-- true when `value` sits in page `p` of `items` (by label)
local function PageHas(items, p, value)
	if value == nil then return false end
	for i = (p - 1) * PAGE + 1, math.min(p * PAGE, #items) do
		if items[i].label == value then return true end
	end
	return false
end

-- menuList is a table tag: dispatch by `kind`, not by level number (AD-22.2.3).
local function ZoneBossInit(self, level, menuList)
	if initializing then return end                             -- AD-61 §4.2: build nothing at Initialize
	level = level or 1
	local F = FilterLists()
	local zones, byZone = F.zones, F.byZone

	local function EmitZone(z)
		DD:UIDropDownMenu_AddButton({ text = z.label, hasArrow = true, isNotRadio = true,
			checked = curZoneFilter == z.label, menuList = { kind = "zone", zone = z.label } }, level)
	end

	if level == 1 then
		DD:UIDropDownMenu_AddButton({ text = L["NOFILTER"], isNotRadio = true, checked = curZoneFilter == nil,
			func = function() SetZoneBoss(nil, nil) end }, level)
		Separator(level)
		AddPaged(level, zones, nil, EmitZone,
			function(p) return { kind = "zones", page = p } end,
			function(p) return PageHas(zones, p, curZoneFilter) end)
		return
	end

	local kind = type(menuList) == "table" and menuList.kind
	if kind == "zones" then
		AddPaged(level, zones, menuList.page, EmitZone)
	elseif kind == "zone" then
		local zone = menuList.zone
		local z = byZone[zone]
		if not z then return end
		local function EmitBoss(b)
			DD:UIDropDownMenu_AddButton({ text = b.label, isNotRadio = true,
				checked = curZoneFilter == zone and curBossFilter == b.label,
				func = function() SetZoneBoss(zone, b.label) end }, level)
		end
		if not menuList.page then
			DD:UIDropDownMenu_AddButton({ text = string.format(L["ALLZONE_FMT"] or "All %s", zone), isNotRadio = true,
				checked = curZoneFilter == zone and curBossFilter == nil,
				func = function() SetZoneBoss(zone, nil) end }, level)
		end
		AddPaged(level, z.bosses, menuList.page, EmitBoss,
			function(p) return { kind = "zone", zone = zone, page = p } end,
			function(p) return curZoneFilter == zone and PageHas(z.bosses, p, curBossFilter) end)
	end
end

local function ZoneBossLabel() return curBossFilter or curZoneFilter or L["NOFILTER"] end
SetZoneBoss = function(zone, boss)                          -- the only writer of curZoneFilter / curBossFilter
	curZoneFilter = (not Blank(zone)) and zone or nil
	curBossFilter = (curZoneFilter and not Blank(boss)) and boss or nil
	if zoneBossDropdown then DD:UIDropDownMenu_SetText(zoneBossDropdown, ZoneBossLabel()) end
	DD:CloseDropDownMenus()
	CommDKP:LootHistory_Update(activeFilter or L["NOFILTER"])   -- non-nil arg -> LootHistory_Reset -> scroll 0 (BR-15.3.6)
end



function CommDKP:SortLootTable()             -- sorts the Loot History Table by date
  local rows = CommDKP:GetTable(CommDKP_Loot, true)
  table.sort(rows, function(a, b)
    return a["date"] > b["date"]
  end)
  CommDKP:Index_Touch(rows)                 -- AD-61 I-61.5
end

local function DeleteLootHistoryEntry(index)
	local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Loot, true), index, "index");
	if not search then return end  -- AD-40 §7.5: the entry can be gone by the time a held confirmation is accepted
	if CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].deletedby then  -- already deleted by sync while held: no second refund
		CommDKP:LootHistory_Update(L["NOFILTER"])
		return
	end
	local search_player = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].player);
	local curTime = time()
	local curOfficer = CommDKP:GetPlayerName()
	if not curOfficer then return end  -- AD-10.4
	local newIndex = curOfficer.."-"..curTime

	
	CommDKP:StatusVerify_Update()
	CommDKP:LootHistory_Reset()

	local tempTable = {
		player = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].player,
		loot =  CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].loot,
		zone = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].zone,
		date = time(),
		boss = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].boss,
		cost = -CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].cost,
		index = newIndex,
		deletes = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].index
	}
	local origSpec = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].spec
	if origSpec ~= nil then tempTable.spec = origSpec end   -- AD-73 §3.3 / §10.5: only when present (byte-identical otherwise)
	local origRow = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]
	if origRow.p1c ~= nil then                              -- AD-84 §5 / §9.7: the reversal row carries the +1 fields
		tempTable.p1c = origRow.p1c
		if origRow.p1t ~= nil then tempTable.p1t = origRow.p1t end
	end
	if origRow.lcr ~= nil then tempTable.lcr = origRow.lcr end   -- AD-86 §6.1: the reversal row carries the reason

	if search_player and origRow.p1c == nil and origRow.lcr == nil then   -- +1 / LC rows are zero-cost: never touch a DKP balance
		CommDKP:GetTable(CommDKP_DKPTable, true)[search_player[1][1]].dkp = CommDKP:GetTable(CommDKP_DKPTable, true)[search_player[1][1]].dkp + tempTable.cost 							-- refund previous looter
		CommDKP:GetTable(CommDKP_DKPTable, true)[search_player[1][1]].lifetime_spent = CommDKP:GetTable(CommDKP_DKPTable, true)[search_player[1][1]].lifetime_spent + tempTable.cost 		-- remove from lifetime_spent
	end

	CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].deletedby = newIndex

	table.insert(CommDKP:GetTable(CommDKP_Loot, true), 1, tempTable)
	CommDKP.Sync:SendData("CommDKPDelLoot", tempTable)   -- AD-61 §4.4: no re-sort; the date=time() entry was front-inserted (I-61.4)
	CommDKP:DKPTable_Update()
	CommDKP:LootHistory_Update(L["NOFILTER"]);
end

local P1On, NDOn, LCOn                                     -- AD-84 / AD-86: forward declarations (defined with the tooltip helpers)

local function CommDKPDeleteMenu(index)
	local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Loot, true), index, "index")
	local search2 = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true), CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["player"])
	local c, deleteString;
	if search2 then
		c = CommDKP:GetCColors(CommDKP:GetTable(CommDKP_DKPTable, true)[search2[1][1]].class)
		deleteString = L["CONFIRMDELETEENTRY1"]..": |c"..c.hex..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["player"].."|r "..L["WON"].." "..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["loot"].." "..L["FOR"].." "..-CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["cost"].." "..L["DKP"].."?\n\n("..L["THISWILLREFUND"].." |c"..c.hex..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].player.."|r "..-CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["cost"].." "..L["DKP"]..")";
	else
		deleteString = L["CONFIRMDELETEENTRY1"]..": |cff444444"..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["player"].."|r "..L["WON"].." "..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["loot"].." "..L["FOR"].." "..-CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["cost"].." "..L["DKP"].."?\n\n("..L["THISWILLREFUND"].." |cff444444"..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]].player.."|r "..-CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["cost"].." "..L["DKP"]..")";
	end

	local entry = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]    -- AD-40 §7.5: described as clicked
	local describe = ("delete the loot history entry %s won by %s"):format(tostring(entry.loot), tostring(entry.player))

	if NDOn() then                                            -- AD-85 §8 / Δ11 / AD-86: no DKP / refund wording
		local pl = entry.player or ""
		deleteString = (L["LOOT_DEL_P1"] or "Delete this entry?\n\n%s won %s."):format(search2 and ("|c"..c.hex..pl.."|r") or pl, tostring(entry.loot))
	end
	if entry.p1c == 1 then deleteString = deleteString.."\n\n"..(L["PLUS1_DEL_REVERSE"] or "This also removes the +1 it gave.") end
	StaticPopupDialogs["DELETE_LOOT_ENTRY"] = {
	  text = CommDKP:NameTeamInConfirm(deleteString, nil, true),   -- AD-42 §7.2: names a Community Team
	  button1 = L["YES"],
	  button2 = L["NO"],
	  OnAccept = function()
	    CommDKP:GateCommit{
	      action = "history.delete",
	      describe = describe,
	      commit = function() DeleteLootHistoryEntry(index) end,
	    }
	  end,
	  timeout = 0,
	  whileDead = true,
	  hideOnEscape = true,
	  preferredIndex = 3,
	}
	StaticPopup_Show ("DELETE_LOOT_ENTRY")
end

local function RightClickLootMenu(self, index)  -- called by right click function on ~201 row:SetScript
	local search = CommDKP:Table_Search(CommDKP:GetTable(CommDKP_Loot, true), index, "index")
	menu = {
		{ text = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["loot"]..(NDOn() and "" or (" "..L["FOR"].." "..CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]["cost"].." "..L["DKP"])), isTitle = true},
		{ text = "Delete Entry", func = function()
			CommDKPDeleteMenu(index)
		end },
		{ text = L["REASSIGNSELECTED"], func = function()
			local path = CommDKP:GetTable(CommDKP_Loot, true)[search[1][1]]

			if #core.SelectedData == 1 then
				CommDKP:AwardConfirm(core.SelectedData[1].player, -path.cost, path.boss, path.zone, path.loot, index)
			elseif #core.SelectedData > 1 then
				StaticPopupDialogs["TOO_MANY_SELECTED_LOOT"] = {
				text = L["TOOMANYPLAYERSSELECT"],
				button1 = L["OK"],
				timeout = 0,
				whileDead = true,
				hideOnEscape = true,
				preferredIndex = 3,
			}
			StaticPopup_Show ("TOO_MANY_SELECTED_LOOT")
			else
				CommDKP:AwardConfirm(path.player, -path.cost, path.boss, path.zone, path.loot, index)
			end
		end }
	}
	if not CommDKP:CanManage("history.delete") then table.remove(menu, 2) end
	LibDD:EasyMenu(menu, menuFrame, "cursor", 0 , 0, "MENU");
end

-- CDKP-012f1: the legacy feed frames (ConfigMenuTabs still pre-creates empty `lootFrame`s) stay hidden; the cellular
-- table's recycled rows are blanked and repainted by the next LootHistory_Update.
function CommDKP:ClearLootHistoryFrames()
	local tab = CommDKP.ConfigTab5
	if not tab then return end
	for _, fs in ipairs(tab.looter or {}) do fs:SetText("") end
	for _, f in ipairs(tab.lootFrame or {}) do f:Hide() end
	for _, row in ipairs(tab.LogRows or {}) do row.entry = nil; row:Hide() end
end


function CommDKP:CreateSortBox()
	curSelected = 0;                                          -- AD-61 §4.2: lists are built lazily by the initializers

	-- Create the dropdown, and configure its appearance
	if not sortDropdown then
		sortDropdown = DD:Create_UIDropDownMenu("CommDKPConfigFilterNameDropDown", CommDKP.ConfigTab5.FilterCard.Body);
	end

	-- Create and bind the initialization function to the dropdown menu
	local function SortInit(self, level, menuList)
		if initializing then return end                         -- AD-61 §4.2: build nothing at Initialize
		
		local dropDownMenuItem = DD:UIDropDownMenu_CreateInfo()
		local displayLimit = 20 -- control how many items will be created in Levels 2 and 3

		if (level or 1) == 1 then
			
			-- made it a bit more clear to read for now
			-- add no filter button
			dropDownMenuItem.func = self.FilterSetValue
			dropDownMenuItem.text = L["NOFILTER"]
			dropDownMenuItem.value = L["NOFILTER"]
			dropDownMenuItem.arg1 = L["NOFILTER"]
			dropDownMenuItem.arg2 = L["NOFILTER"]
			dropDownMenuItem.checked = (L["NOFILTER"] == curDropDownMenuFilterCategory)
			dropDownMenuItem.isNotRadio = true
			DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)

			-- add deleted entries button
			dropDownMenuItem.text = L["DELETEDENTRY"] 
			dropDownMenuItem.value = L["DELETEDENTRY"] 
			dropDownMenuItem.arg1 = L["DELETEDENTRY"] 
			dropDownMenuItem.arg2 = L["DELETEDENTRY"]
			dropDownMenuItem.checked = L["DELETEDENTRY"] == curDropDownMenuFilterCategory
			dropDownMenuItem.hasArrow = false -- should probably check if players table holds any values
			dropDownMenuItem.isNotRadio = true
			DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)

			-- add separator
			--wipe(dropDownMenuItem)
			dropDownMenuItem.text = ""
			dropDownMenuItem.disabled = 1
			dropDownMenuItem.isNotRadio = true
			DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)
			dropDownMenuItem.disabled = nil
		
			-- add players section
			dropDownMenuItem.text =  L["PLAYERS"] 
			dropDownMenuItem.value =  L["PLAYERS"] 
			dropDownMenuItem.arg1 = L["PLAYERS"] 
			dropDownMenuItem.arg2 = L["PLAYERS"]
			dropDownMenuItem.value = L["PLAYERS"] -- for submenu handling in level 2
			dropDownMenuItem.checked = L["PLAYERS"] == curDropDownMenuFilterCategory
			dropDownMenuItem.isNotRadio = true
			dropDownMenuItem.hasArrow = true -- should probably check if items table holds any values
			DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)

			-- add items section
			dropDownMenuItem.text =  L["ITEMS"] 
			dropDownMenuItem.value =  L["ITEMS"] 
			dropDownMenuItem.arg1 = L["ITEMS"] 
			dropDownMenuItem.arg2 = L["ITEMS"]
			dropDownMenuItem.value = L["ITEMS"] -- for submenu handling in level 2
			dropDownMenuItem.checked = L["ITEMS"] == curDropDownMenuFilterCategory
			dropDownMenuItem.isNotRadio = true
			DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)

		-- level 2 to handle players and items
		elseif (level or 2) == 2 then

			local F = FilterLists()
			local PlayerList, ItemList = F.players, F.items
			if L_UIDROPDOWNMENU_MENU_VALUE == L["PLAYERS"] then

				for i=1, ceil(#PlayerList/displayLimit) do 
					local max = i*displayLimit;
					if max > #PlayerList then max = #PlayerList end
					dropDownMenuItem.text = strsub(PlayerList[((i*displayLimit)-(displayLimit-1))], 1, 1).."-"..strsub(PlayerList[max], 1, 1) 
					dropDownMenuItem.checked = curSelected >= (i*displayLimit)-(displayLimit-1) and curSelected <= i*displayLimit
					dropDownMenuItem.menuList = i -- to know which subLevel of players we are on
					dropDownMenuItem.value = L["PLAYERS"] -- for submenu handling in level 3
					dropDownMenuItem.hasArrow = true
					dropDownMenuItem.isNotRadio = true
					dropDownMenuItem.checked = (curDropDownMenuFilterCategory == L["PLAYERS"] and (curSelected >= (1+(i-1)*displayLimit) and curSelected <= 1+(i-1)*displayLimit+(displayLimit-1)))
					DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)
				end

			elseif L_UIDROPDOWNMENU_MENU_VALUE == L["ITEMS"] then

				for i=1, ceil(#ItemList/displayLimit) do 
					local max = i*displayLimit;
					if max > #ItemList then max = #ItemList end
					dropDownMenuItem.text = F.itemInitial[ItemList[((i*displayLimit)-(displayLimit-1))]].."-"..F.itemInitial[ItemList[max]]
					dropDownMenuItem.menuList = i -- to know which subLevel of items we are on
					dropDownMenuItem.value = L["ITEMS"] -- for submenu handling in level 3
					dropDownMenuItem.hasArrow = true
					dropDownMenuItem.isNotRadio = true
					dropDownMenuItem.checked = (curDropDownMenuFilterCategory == L["ITEMS"] and (curSelected >= (1+(i-1)*displayLimit) and curSelected <= 1+(i-1)*displayLimit+(displayLimit-1)))
					DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)
				end

			end
		else -- level 3

			local F = FilterLists()
			local PlayerList, ItemList = F.players, F.items
			local dkpRows = CommDKP:GetTable(CommDKP_DKPTable, true)
			dropDownMenuItem.func = self.FilterSetValue
			if L_UIDROPDOWNMENU_MENU_VALUE == L["PLAYERS"] then

				--for i=playersRange[menuList], playersRange[menuList]+(displayLimit-1) do
				-- depending on menuList value from higher level this should give
				-- for i.e menuList = 3
				-- for i = 1+(3-1)*20 = 41 ,  1+(3-1)*20+(20-1) = 60 do
				for i=1+(menuList-1)*displayLimit, 1+(menuList-1)*displayLimit+(displayLimit-1) do
					if PlayerList[i] then
						
						local c = { hex = CommDKP:ClassHexFor(PlayerList[i], dkpRows) }   -- D-61.1
						dropDownMenuItem.text = "|c"..c.hex..PlayerList[i].."|r" 
						dropDownMenuItem.value = "|c"..c.hex..PlayerList[i].."|r" 
						dropDownMenuItem.arg1 = PlayerList[i]
						dropDownMenuItem.arg2 = L["PLAYERS"]
						dropDownMenuItem.isNotRadio = true
						dropDownMenuItem.checked =  PlayerList[i] == curfilterValue
						dropDownMenuItem.menuList = i
						DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)
					end
				end
				
			elseif L_UIDROPDOWNMENU_MENU_VALUE == L["ITEMS"] then

				for  i=1+(menuList-1)*displayLimit, 1+(menuList-1)*displayLimit+(displayLimit-1) do
					if ItemList[i] then
						dropDownMenuItem.text = ItemList[i]
						dropDownMenuItem.value = ItemList[i]
						dropDownMenuItem.arg1 = ItemList[i]
						dropDownMenuItem.arg2 = L["ITEMS"]
						dropDownMenuItem.isNotRadio = true
						dropDownMenuItem.checked =  ItemList[i] == curfilterValue
						dropDownMenuItem.menuList = i
						DD:UIDropDownMenu_AddButton(dropDownMenuItem, level)
					end
				end
			end
		end
	end
	initializing = true                                         -- AD-61 §4.2: reset on every path
	local okInit, errInit = pcall(DD.UIDropDownMenu_Initialize, DD, sortDropdown, SortInit)
	initializing = false
	if not okInit then error(errInit, 0) end

	sortDropdown:ClearAllPoints()
	sortDropdown:SetPoint("LEFT", CommDKP.ConfigTab5.FilterCard.Body, "LEFT", W.PAD, 0)   -- §12.3.6 Filter card

	DD:UIDropDownMenu_SetWidth(sortDropdown, FILTER_DD_W)                       -- was 200 (AD-22.2.2)
	DD:UIDropDownMenu_SetText(sortDropdown, curDropDownMenuFilterCategory or "Filter Name")

  -- Dropdown Menu Function
  function sortDropdown:FilterSetValue(newValue, arg2)
 
	-- text  - display string
	-- value - formatted string for player class color
	-- arg1  - actual value which we filter by
	-- arg2  - decode which filtering is going on
	 	-- L["NOFILTER"]
		-- L["DELETEDENTRY"] 
		-- L["PLAYERS"]
		-- L["ITEMS"]

	if curDropDownMenuFilterCategory ~= arg2 then 
		curDropDownMenuFilterCategory = arg2 
		if curfilterValue == nil or curfilterValue ~= newValue then
			curfilterValue = newValue
		end
	elseif curDropDownMenuFilterCategory == arg2 then
		if curfilterValue == nil or curfilterValue ~= newValue then
			curfilterValue = newValue
		elseif curfilterValue == newValue then
			curDropDownMenuFilterCategory = nil
			curfilterValue = nil
		end
	end
	
	if curDropDownMenuFilterCategory == nil and curfilterValue == nil then
		curSelected = 0
		DD:UIDropDownMenu_SetText(sortDropdown, L["NOFILTER"])
	elseif arg2 == L["NOFILTER"] or arg2 == L["DELETEDENTRY"] then
		curSelected = 0
		DD:UIDropDownMenu_SetText(sortDropdown, newValue)
	elseif arg2 == L["ITEMS"] then
		curSelected = self.menuList
		DD:UIDropDownMenu_SetText(sortDropdown, newValue)
	elseif arg2 == L["PLAYERS"] then
		curSelected = self.menuList
		DD:UIDropDownMenu_SetText(sortDropdown, self.value)
	end

	if curDropDownMenuFilterCategory == nil and curfilterValue == nil then
		CommDKP:LootHistory_Update(L["NOFILTER"])
	else
		CommDKP:LootHistory_Update(newValue)
	end
    
    LibDD:CloseDropDownMenus()
  end

	-- AD-22.2.3 (CDKP-015a): Zone / Boss dropdown shares the sortDropdown lifecycle
	if not zoneBossDropdown then
		zoneBossDropdown = DD:Create_UIDropDownMenu("CommDKPLootZoneBossDropDown", CommDKP.ConfigTab5.FilterCard.Body)
		function zoneBossDropdown:ZoneBossSetValue(zone, boss) SetZoneBoss(zone, boss) end   -- test/automation seam
	end
	initializing = true
	local okZ, errZ = pcall(DD.UIDropDownMenu_Initialize, DD, zoneBossDropdown, ZoneBossInit)
	initializing = false
	if not okZ then error(errZ, 0) end
	zoneBossDropdown:ClearAllPoints()
	zoneBossDropdown:SetPoint("LEFT", sortDropdown, "RIGHT", W.GUT, 0)
	DD:UIDropDownMenu_SetWidth(zoneBossDropdown, FILTER_DD_W)
	DD:UIDropDownMenu_SetText(zoneBossDropdown, ZoneBossLabel())                 -- label truth after every rebuild
	LayoutFilterCaption(CommDKP.ConfigTab5)
end

---------------------------------------
-- CDKP-012f1 (AD-19.2 (f) Part 1, UX §13.5, ruling R5): Loot Log as a cellular spreadsheet table.
-- Sticky 24 px column strip + NUM_ROWS recycled 18 px rows in a FauxScrollFrame (virtualized: no "Load More").
-- Columns (Σ 510): Date 84 L | Player 96 L | Item 176 L | Cost 52 R | Boss / Zone 102 L (AD-22.2.1)
---------------------------------------
local tooltip = CreateFrame("GameTooltip", "CommDKPLootLogTooltip", UIParent, "GameTooltipTemplate")
local NUM_ROWS = 19                                  -- R5: the §13.5.1 fallback count (534 x 403 Log card)
local ROW_H = core.TableRowHeight or 18
local TABLE_W = 510
local CELL_PAD = 6
local COLUMNS = {   -- AD-22.2.1 (CDKP-015a): Σ 510; Date text area 84 − 12 = 72 px (BR-15.1.4 / BR-15.2.1)
	{ key = "date",   w = 84,  align = "LEFT",  label = function() return L["LOGCOL_DATE"] or "Date" end },
	{ key = "player", w = 96,  align = "LEFT",  label = function() return L["PLAYER"] or "Player" end },
	{ key = "item",   w = 176, align = "LEFT",  label = function() return L["ITEM"] or "Item" end },
	{ key = "cost",   w = 52,  align = "RIGHT", label = function() return L["LOGCOL_COST"] or "Cost" end },
	{ key = "boss",   w = 102, align = "LEFT",  label = function() return L["LOGCOL_BOSSZONE"] or "Boss / Zone" end },
}
local COLUMNS_MSOS = {  -- AD-73 §10.5 (U-69.6): Σ 510; item 176 -> 156 and boss 102 -> 86, plus the 36 px Spec column
	{ key = "date",   w = 84,  align = "LEFT",   label = COLUMNS[1].label },
	{ key = "player", w = 96,  align = "LEFT",   label = COLUMNS[2].label },
	{ key = "item",   w = 156, align = "LEFT",   label = COLUMNS[3].label },
	{ key = "spec",   w = 36,  align = "CENTER", label = function() return L["MSOS_SPEC"] or "Spec" end },
	{ key = "cost",   w = 52,  align = "RIGHT",  label = COLUMNS[4].label },
	{ key = "boss",   w = 86,  align = "LEFT",   label = COLUMNS[5].label },
}
local COLUMNS_LC = {   -- AD-86 §6.2 (U-84.11): Σ 510; Reason replaces Cost + Spec
	{ key = "date",   w = 84,  align = "LEFT",   label = COLUMNS[1].label },
	{ key = "player", w = 96,  align = "LEFT",   label = COLUMNS[2].label },
	{ key = "item",   w = 166, align = "LEFT",   label = COLUMNS[3].label },
	{ key = "reason", w = 76,  align = "CENTER", label = function() return L["LC_HIST_REASON"] or "Reason" end },
	{ key = "boss",   w = 88,  align = "LEFT",   label = COLUMNS[5].label },
}
local COLUMNS_P1 = {   -- AD-84 §9.7 (U-81.11): Σ 510; Count replaces Cost + Spec
	{ key = "date",   w = 84,  align = "LEFT",   label = COLUMNS[1].label },
	{ key = "player", w = 100, align = "LEFT",   label = COLUMNS[2].label },
	{ key = "item",   w = 170, align = "LEFT",   label = COLUMNS[3].label },
	{ key = "count",  w = 62,  align = "CENTER", label = function() return L["LOGCOL_COUNT"] or "Count" end },
	{ key = "boss",   w = 94,  align = "LEFT",   label = COLUMNS[5].label },
}
local function ColW(key, cols)
	for _, c in ipairs(cols or COLUMNS) do if c.key == key then return c.w end end
	return 0
end
local BOSS_TEXT_W_BY = { [false] = ColW("boss") - 2 * CELL_PAD, [true] = ColW("boss", COLUMNS_MSOS) - 2 * CELL_PAD,
	plus1 = ColW("boss", COLUMNS_P1) - 2 * CELL_PAD,   -- 90 / 74; BR-15.2.3: by key
	lc = ColW("boss", COLUMNS_LC) - 2 * CELL_PAD }
local BOSS_TEXT_W = BOSS_TEXT_W_BY[false]
local LABEL_KEYS = { "date", "player", "item", "spec", "cost", "count", "reason", "boss" }
-- AD-86 §5.1 / §6.2: stored `lcr` -> { locale key, English fallback, chip hex }. Unknown / nil stays blank.
local LC_REASONS = {
	BiS   = { "LC_REASON_BIS",   "BiS",        "FFD100" },
	Major = { "LC_REASON_MAJOR", "Major",      "6CCB5F" },
	Minor = { "LC_REASON_MINOR", "Minor",      "40BFE6" },
	OS    = { "LC_REASON_OS",    "Off Spec",   "8C97A6" },
	Bank  = { "LC_REASON_BANK",  "Bank",       "E0B07A" },
	DE    = { "LC_REASON_DE",    "Disenchant", "C77BFF" },
}
local MS_HEX_FALLBACK, OS_HEX = "ffd4af37", "ff8C97A6"
local ITEM_ICON_X, ITEM_TEXT_X = 5, 26               -- §13.5.2: 16x16 icon at +5, link text at +26
local GUIDE_COLOR = { 0.478, 0.373, 0.165, 0.35 }    -- trimQuiet @ 35 % (§13.5.1)

-- activeFilter is declared at file top (AD-22.2.3: SetZoneBoss reads it)
local dateCache = {}                                 -- entry -> FormatTime string of its displayed date

local function C(role)
	local p = core.Palette or (core.Palettes and core.Palettes.Forever) or {}
	return p[role] or { 1, 1, 1, 1 }
end

local function ClassHex(player)
	return CommDKP:ClassHexFor(player)                         -- AD-61 §3.2 / D-61.1
end

local function ItemIcon(link)
	if type(link) ~= "string" or not C_Item then return nil end
	local icon
	if C_Item.GetItemInfoInstant then icon = select(5, C_Item.GetItemInfoInstant(link)) end
	if not icon and C_Item.GetItemIconByID then
		local id = tonumber(link:match("item:(%d+)"))
		if id then icon = C_Item.GetItemIconByID(id) end
	end
	return icon
end

-- AD-19.2 (f) data parity: the shipped :439-464 predicates, verbatim, as one pure builder.
-- `category` is the dropdown category the shipped code read from curDropDownMenuFilterCategory.
local function ZoneBossMatch(e, zone, boss)                -- BR-15.3.3: exact, on the row entry's own stored strings
	if not zone then return true end
	if e.zone ~= zone then return false end
	return boss == nil or e.boss == boss
end
local function BuildLootRows(loot, filter, category, zone, boss)   -- AD-22.2.4: zone/boss ANDed into every guard
	local LootTable = {}
	core.HistProbe = core.HistProbe or {}
	core.HistProbe.lootRows = (core.HistProbe.lootRows or 0) + 1
	local p1on = P1On()                                     -- AD-84 Δ-81.9: event rows only in this mode (no-filter / Players)
	if filter and filter ~= L["NOFILTER"] and filter ~= L["DELETEDENTRY"] then
		-- items or players
		for i=1, #loot do
			local e = loot[i]
			if category == L["PLAYERS"] then
				if not e.deletes and not e.deletedby and (not e.hidden or (p1on and e.p1e)) and (e.player == filter or (p1on and e.p1e and e.p1p == filter)) and ZoneBossMatch(e, zone, boss) then
					table.insert(LootTable, e)
				end
			elseif category == L["ITEMS"] then
				if not e.deletes and not e.deletedby and not e.hidden and e.loot == filter and ZoneBossMatch(e, zone, boss) then
					table.insert(LootTable, e)
				end
			end
		end
	elseif filter and filter == L["DELETEDENTRY"] then
		for i=1, #loot do
			local e = loot[i]
			if e.deletes and ZoneBossMatch(e, zone, boss) then
				table.insert(LootTable, e)
			end
		end
	else -- no filter
		for i=1, #loot do
			local e = loot[i]
			if not e.deletes and not e.deletedby and (not e.hidden or (p1on and e.p1e)) and ZoneBossMatch(e, zone, boss) then
				table.insert(LootTable, e)
			end
		end
	end
	return LootTable
end

-- Shipped :483-489: in the Deleted view the displayed date is the deleted (original) entry's date.
local function DeletedOriginal(entry)
	if not entry.deletes then return nil end
	return CommDKP:Index_FindByIndex(CommDKP:GetTable(CommDKP_Loot, true), entry.deletes)   -- AD-61 D-61.2
end

local function DisplayDate(entry)
	local d = dateCache[entry]
	if d then return d end
	local src = entry.date
	if activeFilter == L["DELETEDENTRY"] then
		local orig = DeletedOriginal(entry)
		if orig and orig.date then src = orig.date end
	end
	d = CommDKP:FormatTime(src) or ""
	dateCache[entry] = d
	return d
end

-- "yy/mm/dd HH:MM:SS" -> "mm/dd/yy", "HH:MM:SS", yy, mm, dd
local function SplitDate(thedate)
	local day = strtrim(strsub(thedate, 1, 8), " ")
	local date1, date2, date3 = strsplit("/", day)
	return (date2 or "").."/"..(date3 or "").."/"..(date1 or ""), strtrim(strsub(thedate, 10), " "), date1, date2, date3, day
end

local function LootCost(entry)
	local cost = tonumber(entry.cost) or 0
	if cost < 0 then cost = cost * -1 end
	return cost
end

---------------------------------------
-- Tooltip (shipped :575-672, moved verbatim into the row; reads row.entry). Additions: (Reassigned) and the
-- UX "Zone: Boss  MM/DD/YY HH:MM" last line.
---------------------------------------
local SpecTier = CommDKP.SpecTier                          -- nil only in a sandbox that skips SpecTier.lua: then MS/OS stays off
local function LootMsOs()                                 -- AD-73 §10.5: the officer's local toggle (history is not an auction)
	return SpecTier ~= nil and SpecTier.Enabled(core.DB and core.DB.modes) or false
end

P1On = function()                                     -- AD-84: the viewed team's modes (core.DB.modes) are MS > OS +1
	local RR = CommDKP.RollRules
	return RR ~= nil and RR.IsPlusOne ~= nil and core.DB ~= nil and RR.IsPlusOne(core.DB.modes) and true or false
end

NDOn = function()                                     -- AD-86: either non-DKP mode; hides DKP wording and values
	local RR = CommDKP.RollRules
	return RR ~= nil and RR.IsNonDKP ~= nil and core.DB ~= nil and RR.IsNonDKP(core.DB.modes) and true or false
end

LCOn = function()
	local RR = CommDKP.RollRules
	return RR ~= nil and RR.IsLootCouncil ~= nil and core.DB ~= nil and RR.IsLootCouncil(core.DB.modes) and true or false
end

local function ReasonText(def)
	return L[def[1]] or def[2]
end

local function HexRGB(hex)
	return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
end

-- AD-86 §6.2: full-word Reason chip (count-chip style, fixed colours), built lazily in the Loot Council layout.
local function CreateReasonChip(parent)
	local chip = CreateFrame("Frame", nil, parent)
	chip:SetSize(40, 14)
	chip:EnableMouse(false)
	chip.cdkpNoTint = true
	chip.Fill = chip:CreateTexture(nil, "BACKGROUND")
	chip.Fill:SetAllPoints()
	chip.Fill:SetColorTexture(0, 0, 0, 0)
	chip.Edges = CommDKP:CreatePixelBorder(chip, C("textMuted"))
	chip.Text = chip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	chip.Text:SetPoint("CENTER", chip, "CENTER", 0, 0)
	chip:Hide()
	return chip
end

local function PaintReasonChip(chip, lcr)
	if not chip then return end
	local def = lcr ~= nil and LC_REASONS[lcr] or nil
	if not def then chip:Hide() return end
	local r, g, b = HexRGB(def[3])
	chip.Fill:SetColorTexture(r, g, b, 0.18)
	CommDKP:SetPixelBorderColor(chip.Edges, { r, g, b, 1 })
	chip.Text:SetTextColor(r, g, b, 1)
	chip.Text:SetText(W.SafeText(ReasonText(def)))
	chip:SetWidth((tonumber(chip.Text:GetStringWidth()) or 0) + 12)
	chip:Show()
end

-- Count chip kind (§9.7, Δ-81.12): nil = legacy row (blank).
local function CountKind(entry)
	local c = entry.p1c
	if c ~= 0 and c ~= 1 then return nil end
	local os = SpecTier ~= nil and SpecTier.Norm(entry.spec) == "OS"
	if c == 1 then return os and "OS+1" or "MS+1" end
	if os and not CommDKP.RollRules.TrackOS(core.DB.modes) then return "OS" end
	return "Free"
end

-- Per-event old/new fold values (§9.7), one O(N) pass cached by the bucket stamp. Mirrors PlusOne.Fold.
local evCache = { loot = nil, ver = nil, map = nil }
local function EventValues(loot)
	local ver = CommDKP:Index_Stamp(loot)
	if evCache.loot == loot and evCache.ver == ver and evCache.map then return evCache.map end
	local evs = {}
	for i = 1, #loot do
		local r = loot[i]
		if type(r) == "table" and r.deletes == nil and r.deletedby == nil then
			local e = r.p1e
			if e == "R" or e == "A" or e == "Z" or (e == nil and (r.p1c == 1 or r.p1c == 0)) then evs[#evs + 1] = r end
		end
	end
	local P1 = CommDKP.PlusOne
	table.sort(evs, function(a, b)
		local ka, kb = P1.Key(a), P1.Key(b)
		if ka ~= kb then return ka < kb end
		return tostring(a.index) < tostring(b.index)
	end)
	local map, ms, os = {}, {}, {}
	for _, r in ipairs(evs) do
		local e = r.p1e
		if e == "R" then
			ms, os = {}, {}
		elseif e == nil then
			if r.p1c == 1 and type(r.player) == "string" then
				local b = SpecTier.Norm(r.spec) == "OS" and os or ms
				local k = r.player:lower()
				b[k] = (b[k] or 0) + 1
			end
		elseif type(r.p1p) == "string" and SpecTier.Norm(r.p1s) then
			local b = SpecTier.Norm(r.p1s) == "OS" and os or ms
			local k = r.p1p:lower()
			local old = b[k] or 0
			local new = (e == "Z") and 0 or math.max(0, old + (tonumber(r.p1d) or 0))
			b[k] = new
			map[r] = { old, new }
		end
	end
	evCache.loot, evCache.ver, evCache.map = loot, ver, map
	return map
end

local function EventText(entry, loot)
	local officer = strsplit("-", tostring(entry.index or ""))
	local e = entry.p1e
	if e == "R" then
		return (L["PLUS1_EVENT_RESET"] or "+1s reset")..(officer ~= "" and (" - "..officer) or "")
	end
	local v = EventValues(loot)[entry]
	local spec = SpecTier and SpecTier.Norm(entry.p1s) or nil
	local txt = (L["PLUS1_EVENT_ADJUST"] or "+1 adjusted")..": "..tostring(entry.p1p or "")..(spec and (" "..spec) or "")
	if v then txt = txt.." +"..v[1].." -> +"..v[2] end
	return txt..(officer ~= "" and (" - "..officer) or "")
end

-- "ffRRGGBB" for the MS tier: gold in Guild, the Team accent inside a Team window; slate for OS.
local function TierHex(spec, frame)
	if spec == "OS" then return OS_HEX end
	local col
	if frame and W.InPRMWindow(frame) and CommDKP.Theme and CommDKP.Theme.Color then
		local r, g, b = CommDKP.Theme:Color("prmHi")
		if r then col = { r, g, b } end
	end
	col = col or C("gold")
	if type(col) ~= "table" or not col[1] then return MS_HEX_FALLBACK end
	return ("ff%02x%02x%02x"):format(math.floor(col[1] * 255 + 0.5), math.floor(col[2] * 255 + 0.5), math.floor(col[3] * 255 + 0.5))
end

local function Row_OnEnter(self)
	local entry = self.entry
	if not entry then return end
	if entry.p1e then                                        -- AD-84 §9.7: event row tooltip (author / time only)
		tooltip:SetOwner(self, "ANCHOR_RIGHT", 0, 0)
		tooltip:SetText(EventText(entry, CommDKP:GetTable(CommDKP_Loot, true)))
		local officer = strsplit("-", tostring(entry.index or ""))
		tooltip:AddDoubleLine(L["AWARDEDBY"] or "By", officer, 0.25, 0.75, 0.90)
		tooltip:AddLine(CommDKP:FormatTime(entry.date) or "", 0.73, 0.65, 0.54)
		tooltip:Show()
		return
	end
	local msos = LootMsOs()
	local filter = activeFilter
	local itemToLink = entry["loot"]
	local history = 0;
	local c
	local loot, dkpRows = CommDKP:GetTable(CommDKP_Loot, true), CommDKP:GetTable(CommDKP_DKPTable, true)   -- AD-61 §4.5: hoisted once
	tooltip:SetOwner(self, "ANCHOR_RIGHT", 0, 0)
	if type(itemToLink) == "string" and itemToLink:find("item[%-?%d:]+") then
		tooltip:SetHyperlink(itemToLink)
	else
		tooltip:SetText(tostring(itemToLink or ""))
	end
	local awardSpec = msos and SpecTier.Norm(entry.spec) or nil
	if awardSpec then                                        -- AD-73 §10.5: line under the item, hover only
		tooltip:AddLine("|cff8c97a6"..(L["MSOS_AWARDED_AS"] or "Awarded as:").."|r |c"..TierHex(awardSpec, self)..
			(awardSpec == "MS" and (L["MSOS_MS_LONG"] or "MS (Main Spec)") or (L["MSOS_OS_LONG"] or "OS (Off Spec)")).."|r")
	end
	if P1On() then                                           -- AD-84 §9.7 / Δ-81.12: concise +1 info
		local kind = CountKind(entry)
		if kind == "MS+1" or kind == "OS+1" then
			tooltip:AddLine("Counted: "..(kind == "MS+1" and "MS +1" or "OS +1"), 0.55, 0.59, 0.65)
		elseif kind == "OS" then
			tooltip:AddLine("Counted: OS (free)", 0.55, 0.59, 0.65)
		elseif kind == "Free" then
			tooltip:AddLine("Free (officer)", 0.55, 0.59, 0.65)
		end
	end
	tooltip:AddLine(" ")

	local awardOfficer

	if filter == L["DELETEDENTRY"] then
		awardOfficer = strsplit("-", entry.deletes)
	else
		awardOfficer = strsplit("-", entry.index)
	end

	c = { hex = CommDKP:ClassHexFor(awardOfficer, dkpRows) }

	-- AD-74 §2.4: tolerant reader, local `dkp = {...}` or wire-form `dkplist = {...}`
	local dkpList = (type(entry.dkp) == "table" and entry.dkp) or (type(entry.dkplist) == "table" and entry.dkplist) or nil
	if LCOn and LCOn() then                                  -- AD-86 §6.2: concise reason info (legacy rows: none)
		local def = entry.lcr ~= nil and LC_REASONS[entry.lcr] or nil
		if def then
			tooltip:AddLine((L["LC_HIST_REASON_LINE"] or "Reason: %s"):format("|cff"..def[3]..ReasonText(def).."|r"))
			tooltip:AddLine(L["LC_HIST_COST"] or "Cost: none", 0.55, 0.59, 0.65)
		end
	end
	local p1 = (NDOn or P1On)()                                  -- AD-85 §8 / AD-86: no bids / DKP values in non-DKP modes
	local bids = (not p1) and entry.bids or nil
	if p1 then dkpList = nil end
	if bids or dkpList or entry.rolls then  		-- displays bids/rolls/dkp values if "Log Bids" checked in modes
		local path;

		tooltip:AddLine(" ")
		local function CopyOf(src)                           -- I-61.1: never sort SavedVariables in place
			local list = {}
			for j = 1, #src do list[j] = src[j] end
			return list
		end
		-- AD-73 §10.5: tier first (toggle ON only), then the shipped value-descending comparator.
		local function TieredSort(list, inner)
			table.sort(list, function(a, b)
				if msos then
					local ra, rb = SpecTier.Rank(a), SpecTier.Rank(b)
					if ra ~= rb then return ra < rb end
				end
				return inner(a, b)
			end)
		end
		if bids then
			tooltip:AddLine(L["BIDS"]..":", 0.25, 0.75, 0.90)
			path = CopyOf(bids)
			TieredSort(path, function(a, b)
				return a["bid"] > b["bid"]
			end)
		elseif dkpList then
			tooltip:AddLine(L["DKPVALUES"]..":", 0.25, 0.75, 0.90)
			path = CopyOf(dkpList)
			TieredSort(path, function(a, b)
				return a["dkp"] > b["dkp"]
			end)
		elseif entry.rolls then
			tooltip:AddLine(L["ROLLS"]..":", 0.25, 0.75, 0.90)
			path = CopyOf(entry.rolls)
			TieredSort(path, function(a, b)
				return CommDKP.RollRules.RollValue(a.roll) > CommDKP.RollRules.RollValue(b.roll)   -- D-39.A
			end)
		end
		for j=1, #path do
			local col;
			local bidder = path[j].bidder
			local path2 = path[j].bid or path[j].dkp or path[j].roll
			col = { hex = CommDKP:ClassHexFor(bidder, dkpRows) }
			local tag = ""
			local subSpec = msos and SpecTier.Norm(path[j].spec) or nil   -- missing / invalid spec: no tag
			if subSpec then tag = "  |c"..TierHex(subSpec, self)..(L["MSOS_"..subSpec] or subSpec).."|r" end
			if bidder == entry.player then
				tooltip:AddLine("|c"..col.hex..bidder.."|r: |cff00ff00"..path2.."|r"..tag)
			else
				tooltip:AddLine("|c"..col.hex..bidder.."|r: |cffff0000"..path2.."|r"..tag)
			end
		end
	end
	local alsoArr
	if type(itemToLink) == "string" and not (issecretvalue and issecretvalue(itemToLink)) then
		local _, byItem = CommDKP:HistIndex_Loot(loot)
		alsoArr = byItem and byItem[itemToLink]
	end
	if alsoArr then
		for j = #alsoArr, 1, -1 do                               -- table order (the index is oldest-in-table first)
			local e = alsoArr[j]
			if entry.date ~= e.date and not e.deletedby and not e.deletes then
				local col = { hex = CommDKP:ClassHexFor(e.player, dkpRows) }
				if history == 0 then
					tooltip:AddLine(" ");
					tooltip:AddLine(L["ALSOWONBY"]..":", 0.25, 0.75, 0.90, 1, true);
					history = 1;
				end
				tooltip:AddDoubleLine("|c"..col.hex..e.player.."|r |cffffffff("..date("%m/%d/%y", e.date)..")|r", p1 and "" or ("|cffff0000"..-e.cost.." "..L["DKP"].."|r"), 1.0, 0, 0)
			end
		end
	end
	if filter == L["DELETEDENTRY"] then
		local orig = DeletedOriginal(entry)
		if orig and orig.deletedby then
			local delOfficer,_ = strsplit("-", orig.deletedby)
			local col
			local del_date = CommDKP:FormatTime(entry.date)
			local del_date1, del_date2, del_date3 = strsplit("/", strtrim(strsub(del_date, 1, 8), " "))
			col = { hex = CommDKP:ClassHexFor(delOfficer, dkpRows) }
			tooltip:AddLine(" ")
			tooltip:AddLine(L["DELETEDBY"], 0.25, 0.75, 0.90, 1, true)
			tooltip:AddDoubleLine("|c"..col.hex..delOfficer.."|r", del_date2.."/"..del_date3.."/"..del_date1.." @ "..strtrim(strsub(del_date, 10), " "),1,0,0,1,1,1)
		end
	end
	tooltip:AddLine(" ")
	tooltip:AddDoubleLine(L["AWARDEDBY"], "|c"..c.hex..awardOfficer.."|r", 0.25, 0.75, 0.90)
	if entry.reassigned then
		tooltip:AddLine("|cff555555("..L["REASSIGNED"]..")|r")
	end
	-- UX §13.5.2 last line: "Zone: Boss  MM/DD/YY HH:MM" (the full Boss / Zone text when the cell truncates).
	local day, clock = SplitDate(DisplayDate(entry))
	tooltip:AddLine(tostring(entry.zone or "")..": "..tostring(entry.boss or "").."  "..day.." "..strsub(clock, 1, 5), 0.73, 0.65, 0.54)
	tooltip:Show();
end

local function Row_OnLeave()
	tooltip:Hide()
end

-- Shipped :673-689: right-click officer menu (never in the Deleted view); Shift/Alt-click chat links.
local function Row_OnMouseDown(self, button)
	local entry = self.entry
	if not entry or entry.p1e then return end                -- AD-84 Δ-81.9: event rows are never selectable
	local filter = activeFilter
	if button == "RightButton" and filter ~= L["DELETEDENTRY"] then
		if CommDKP:CanManage("loot.award") then
			RightClickLootMenu(self, entry.index)
		end
	elseif button == "LeftButton" then
		local itemToLink = entry["loot"]
		if IsShiftKeyDown() then
			ChatFrame1EditBox:Show();
			ChatFrame1EditBox:SetText(ChatFrame1EditBox:GetText()..itemToLink)	-- CDKP-004: itemToLink is already the stored item link
			ChatFrame1EditBox:SetFocus();
		elseif IsAltKeyDown() then
			local _, _, date1, date2, date3 = SplitDate(DisplayDate(entry))
			ChatFrame1EditBox:Show();
			ChatFrame1EditBox:SetText(ChatFrame1EditBox:GetText()..entry["player"].." "..L["WON"].." "..itemToLink.." "..L["OFF"].." "..entry["boss"].." "..L["IN"].." "..entry["zone"].." ("..date2.."/"..date3.."/"..date1..")"..(NDOn() and "" or (" "..L["FOR"].." "..-entry["cost"].." "..L["DKP"])))
			ChatFrame1EditBox:SetFocus();
		end
	end
end

---------------------------------------
-- Table frame (built lazily on the first LootHistory_Update; AD-19.2 (f) shared table frame)
---------------------------------------
local Refresh

local function AnchorCell(fs, row, col, x)
	fs:ClearAllPoints()
	if col.key == "item" then
		fs:SetPoint("LEFT", row, "LEFT", x + ITEM_TEXT_X, 0)
		fs:SetWidth(col.w - ITEM_TEXT_X - CELL_PAD)
	else
		fs:SetPoint("LEFT", row, "LEFT", x + CELL_PAD, 0)
		fs:SetWidth(col.w - 2 * CELL_PAD)
	end
end

local function CreateCell(row, col, x)
	local fs = W.CreateText(row, "body", nil, col.align)
	fs:SetWordWrap(false)
	fs:SetHeight(ROW_H)
	AnchorCell(fs, row, col, x)
	return fs
end

-- AD-73 §10.5: re-anchors the strip labels / ticks, the row cells, the Spec chips and the guides ONLY when `msos`
-- changed (tab.LogTable.cdkpMsOs cache). Both cell sets exist from creation; the Spec label / chip hide when OFF.
local function ApplyLootColumns(tab, msos, p1)
	local sf, strip, grid, rows = tab.LogTable, tab.LogStrip, tab.LogGrid, tab.LogRows
	if not (sf and strip and grid and rows) then return end
	msos = msos and true or false
	local lc = LCOn()
	local key = (lc and "lc") or (p1 and "plus1") or msos   -- AD-84 / AD-86: a non-DKP layout wins over the MS/OS one
	if sf.cdkpMsOs == key then return end
	sf.cdkpMsOs = key
	local cols = (lc and COLUMNS_LC) or (p1 and COLUMNS_P1) or (msos and COLUMNS_MSOS) or COLUMNS
	local xs, x = {}, 0
	for ci, col in ipairs(cols) do xs[ci] = x; x = x + col.w end
	if lc and not strip.LabelByKey.reason then               -- AD-86: header built on first use (its ticks already exist)
		local col = COLUMNS_LC[4]
		local lbl = W.CreateText(strip, "label", col.label(), col.align, "gold")
		lbl:SetWordWrap(false)
		strip.LabelByKey.reason = lbl
	end
	for _, key in ipairs(LABEL_KEYS) do
		if strip.LabelByKey[key] then strip.LabelByKey[key]:Hide() end
	end
	for ci, col in ipairs(cols) do
		local lbl = strip.LabelByKey[col.key]
		lbl:ClearAllPoints()
		lbl:SetPoint("LEFT", strip, "LEFT", xs[ci] + CELL_PAD, 0)
		lbl:SetWidth(col.w - 2 * CELL_PAD)
		lbl:Show()
	end
	for ti, tick in ipairs(strip.Ticks) do
		if ti + 1 <= #cols then
			tick:ClearAllPoints(); tick:SetPoint("LEFT", strip, "LEFT", xs[ti + 1], 0); tick:Show()
		else
			tick:Hide()
		end
	end
	for gi, g in ipairs(grid.Guides) do
		if gi + 1 <= #cols then
			g:ClearAllPoints()
			g:SetPoint("TOPLEFT", grid, "TOPLEFT", xs[gi + 1], 0)
			g:SetPoint("BOTTOMLEFT", grid, "BOTTOMLEFT", xs[gi + 1], 0)
			g:Show()
		else
			g:Hide()
		end
	end
	for _, row in ipairs(rows) do
		for ci, col in ipairs(cols) do
			if col.key == "spec" then
				row.SpecChip:ClearAllPoints()
				row.SpecChip:SetPoint("CENTER", row, "LEFT", xs[ci] + col.w / 2, 0)
			elseif col.key == "count" then
				row.CountChip:ClearAllPoints()
				row.CountChip:SetPoint("CENTER", row, "LEFT", xs[ci] + col.w / 2, 0)
			elseif col.key == "reason" then
				row.ReasonChip = row.ReasonChip or CreateReasonChip(row)
				row.ReasonChip:ClearAllPoints()
				row.ReasonChip:SetPoint("CENTER", row, "LEFT", xs[ci] + col.w / 2, 0)
			else
				AnchorCell(row.cells[col.key], row, col, xs[ci])
				if col.key == "item" then
					row.icon:ClearAllPoints()
					row.icon:SetPoint("LEFT", row, "LEFT", xs[ci] + ITEM_ICON_X, 0)
				end
			end
		end
		if not msos or p1 or lc then W.PaintSpecChip(row.SpecChip, nil) end   -- hidden in the shipped layout (stored spec untouched)
		if not p1 then W.PaintCountChip(row.CountChip, nil) end
		if not lc then PaintReasonChip(row.ReasonChip, nil) end
		row.cells.cost:SetShown(not (p1 or lc))
	end
end

local function BuildLootLogTable(tab)
	if tab.LogTable then return tab.LogTable end
	local body = tab.LogCard and tab.LogCard.Body
	if not body then return nil end
	if tab.LogScroll then tab.LogScroll:Hide() end       -- the pre-012f feed region retires (kept for 012f2 parity)

	-- Sticky column strip (outside the scroll frame) with gold labels and 16 px rule ticks at the boundaries.
	local strip = W.CreateColumnStrip(body, 24)
	strip:SetPoint("TOPLEFT", body, "TOPLEFT", 4, 0)
	strip:SetWidth(TABLE_W)
	strip.Labels, strip.Ticks, strip.LabelByKey = {}, {}, {}
	local x = 0
	local labelCols = { COLUMNS_MSOS[1], COLUMNS_MSOS[2], COLUMNS_MSOS[3], COLUMNS_MSOS[4], COLUMNS_MSOS[5], COLUMNS_P1[4], COLUMNS_MSOS[6] }
	for ci, col in ipairs(labelCols) do                    -- the superset: 7 labels, 6 ticks; ApplyLootColumns lays out + hides
		local lbl = W.CreateText(strip, "label", col.label(), col.align, "gold")   -- the Spec header is a plain label (no sort)
		lbl:SetWordWrap(false)
		strip.Labels[ci] = lbl
		strip.LabelByKey[col.key] = lbl
		if ci > 1 then
			local tick = strip:CreateTexture(nil, "ARTWORK")
			tick:SetColorTexture(unpack(C("rule")))
			tick:SetWidth(1); tick:SetHeight(16)
			strip.Ticks[#strip.Ticks + 1] = tick
		end
	end

	local sf = CreateFrame("ScrollFrame", "CommDKPLootLogScroll", body, "FauxScrollFrameTemplate")
	sf:SetPoint("TOPLEFT", body, "TOPLEFT", 4, -24)
	sf:SetSize(TABLE_W, NUM_ROWS * ROW_H)
	sf:SetScript("OnVerticalScroll", function(self, off)
		FauxScrollFrame_OnVerticalScroll(self, off, ROW_H, Refresh)
	end)

	-- Recycled rows (Buttons, so the hover/click surface is the whole row).
	local rows = {}
	for i = 1, NUM_ROWS do
		local row = CreateFrame("Button", nil, body)
		row:SetSize(TABLE_W, ROW_H)
		row:SetPoint("TOPLEFT", sf, "TOPLEFT", 0, -(i - 1) * ROW_H)
		W.StyleRow(row, i)
		row.cells = {}
		local cx = 0
		for ci, col in ipairs(COLUMNS) do
			row.cells[col.key] = CreateCell(row, col, cx)
			if col.key == "item" then
				row.icon = row:CreateTexture(nil, "ARTWORK")
				row.icon:SetSize(16, 16)
				row.icon:SetPoint("LEFT", row, "LEFT", cx + ITEM_ICON_X, 0)
			end
			cx = cx + col.w
		end
		row.SpecChip = W.CreateSpecChip(row, 22, 14)       -- AD-73 §10.5: built once per row; hidden in the shipped layout
		row.SpecChip:Hide()
		row.CountChip = W.CreateCountChip(row, 14)         -- AD-84 §9.7: built once per row; hidden outside this mode
		row.CountChip:Hide()
		row.EventText = W.CreateText(row, "body", nil, "LEFT")
		row.EventText:SetPoint("LEFT", row, "LEFT", CELL_PAD, 0)
		row.EventText:SetWidth(TABLE_W - 2 * CELL_PAD)
		row.EventText:SetWordWrap(false)
		row.EventText:Hide()
		-- Day break: 1 px trim @ 30 % at the top of the first row of a new date.
		row.dayRule = row:CreateTexture(nil, "ARTWORK")
		row.dayRule:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
		row.dayRule:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
		row.dayRule:SetHeight(1)
		local t = C("trim")
		row.dayRule:SetColorTexture(t[1], t[2], t[3], 0.30)
		row.dayRule:Hide()
		-- Reassigned: 2 px warning bar at the row's left edge.
		row.reassignBar = row:CreateTexture(nil, "ARTWORK")
		row.reassignBar:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
		row.reassignBar:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
		row.reassignBar:SetWidth(2)
		row.reassignBar:SetColorTexture(unpack(C("warning")))
		row.reassignBar:Hide()
		row:SetScript("OnEnter", Row_OnEnter)
		row:SetScript("OnLeave", Row_OnLeave)
		row:SetScript("OnMouseDown", Row_OnMouseDown)
		row:Hide()
		rows[i] = row
	end

	-- Vertical cell guides: full row-area height, on a mouse-transparent overlay above the rows.
	local grid = CreateFrame("Frame", nil, body)
	grid:SetAllPoints(sf)
	grid:SetFrameLevel((rows[NUM_ROWS]:GetFrameLevel() or 0) + 2)
	if grid.EnableMouse then grid:EnableMouse(false) end
	grid.Guides = {}
	for ci = 2, #labelCols do
		local g = grid:CreateTexture(nil, "OVERLAY")
		g:SetColorTexture(unpack(GUIDE_COLOR))
		g:SetWidth(1)
		grid.Guides[#grid.Guides + 1] = g
	end

	W.AttachFauxRail(sf, body)

	tab.LogTable = sf
	tab.LogStrip = strip
	tab.LogGrid = grid
	tab.LogRows = rows
	tab.rows = tab.rows or {}
	sf.cdkpMsOs = nil
	ApplyLootColumns(tab, LootMsOs(), P1On())              -- initial layout (shipped when OFF)
	return sf
end

local function PaintRow(row, entry, prev)
	local msos = LootMsOs()
	local p1 = P1On()
	local lc = LCOn()
	row.entry = entry
	local cells = row.cells
	local deletedView = activeFilter == L["DELETEDENTRY"]
	local thedate = DisplayDate(entry)
	local day = SplitDate(thedate)

	if entry.p1e and p1 then                                 -- AD-84 Δ-81.9: full-width event row (R / A / Z)
		for _, fs in pairs(cells) do fs:Hide() end
		row.icon:Hide()
		W.PaintSpecChip(row.SpecChip, nil)
		W.PaintCountChip(row.CountChip, nil)
		PaintReasonChip(row.ReasonChip, nil)
		row.EventText:SetText(W.SafeText(EventText(entry, CommDKP:GetTable(CommDKP_Loot, true))))
		row.EventText:SetTextColor(unpack(C("textMuted")))
		row.EventText:Show()
		row.dayRule:SetShown(prev ~= nil and SplitDate(DisplayDate(prev)) ~= day)
		row.reassignBar:Hide()
		row:Show()
		return
	end
	if row.EventText:IsShown() then
		row.EventText:Hide()
		for _, fs in pairs(cells) do fs:Show() end
		row.icon:Show()
	end
	cells.cost:SetShown(not (p1 or lc))

	-- Date
	cells.date:SetText(day)
	cells.date:SetTextColor(unpack(C(deletedView and "textDisabled" or "textMuted")))

	-- Player (class colour; fallback ff444444)
	local player = tostring(entry.player or "")
	if deletedView then
		cells.player:SetText(player)
		cells.player:SetTextColor(unpack(C("textDisabled")))
	else
		cells.player:SetText("|c"..ClassHex(player)..player.."|r")
		cells.player:SetTextColor(unpack(C("text")))
	end

	-- Item: icon + quality-coloured link (kept coloured in the Deleted view)
	cells.item:SetText(W.SafeText(entry.loot))
	cells.item:SetTextColor(unpack(C("text")))
	local icon = ItemIcon(entry.loot)
	row.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
	row.icon:SetDesaturated(deletedView and true or false)

	-- Cost: -X in legacy red, 0 muted
	local cost = LootCost(entry)
	if cost == 0 then
		cells.cost:SetText("0")
		cells.cost:SetTextColor(unpack(C(deletedView and "textDisabled" or "textMuted")))
	elseif deletedView then
		cells.cost:SetText("-"..cost)
		cells.cost:SetTextColor(unpack(C("textDisabled")))
	else
		cells.cost:SetText("|cffff0000-"..cost.."|r")
		cells.cost:SetTextColor(unpack(C("text")))
	end

	-- Boss / Zone: boss, zone appended muted when it fits (else it lives in the tooltip's last line)
	local boss, zone = tostring(entry.boss or ""), tostring(entry.zone or "")
	cells.boss:SetTextColor(unpack(C(deletedView and "textDisabled" or "text")))
	if zone ~= "" and not deletedView then
		cells.boss:SetText(boss.." |cffb9a789"..zone.."|r")
		local w = cells.boss:GetStringWidth() or 0
		if w > BOSS_TEXT_W_BY[(lc and "lc") or (p1 and "plus1") or msos] then cells.boss:SetText(boss) end
	else
		cells.boss:SetText(boss)
	end

	-- Spec chip: legacy rows without a valid spec stay blank (never inferred as MS); hidden when the toggle is OFF
	W.PaintSpecChip(row.SpecChip, (msos and not p1 and not lc) and SpecTier.Norm(entry.spec) or nil)
	W.PaintCountChip(row.CountChip, p1 and CountKind(entry) or nil)   -- legacy rows without p1c stay blank
	PaintReasonChip(row.ReasonChip, lc and entry.lcr or nil)          -- AD-86: rows without lcr stay blank

	row.dayRule:SetShown(prev ~= nil and SplitDate(DisplayDate(prev)) ~= day)
	row.reassignBar:SetShown(entry.reassigned and true or false)
	row:Show()
end

Refresh = function()
	local tab = CommDKP.ConfigTab5
	local sf = tab and tab.LogTable
	if not sf then return end
	local data = tab.rows or {}
	FauxScrollFrame_Update(sf, #data, NUM_ROWS, ROW_H, nil, nil, nil, nil, nil, nil, true)
	local offset = FauxScrollFrame_GetOffset(sf) or 0
	for i = 1, NUM_ROWS do
		local row = tab.LogRows[i]
		local idx = offset + i
		local entry = data[idx]
		if entry then
			PaintRow(row, entry, data[idx - 1])
		else
			row.entry = nil
			row:Hide()
		end
	end
	if sf.cdkpRailSync then sf.cdkpRailSync() end
end

local function ResetOffset(sf)
	if not sf then return end
	FauxScrollFrame_SetOffset(sf, 0)
	local n = sf.GetName and sf:GetName()
	local sb = sf.ScrollBar or (n and _G[n .. "ScrollBar"])
	if sb and sb.SetValue then sb:SetValue(0) end
end

function CommDKP:LootHistory_Reset()
	local tab = CommDKP.ConfigTab5
	if not tab then return end
	CommDKP:ClearLootHistoryFrames();
	ResetOffset(tab.LogTable)
end

-- AD-61 R-1: the guard keys on the SELECTED main-window tab, not tab.content:IsShown() (ShowTabPane calls the update
-- before :Show()). Loot History is side-tab id 5 (content == ConfigTab5).
local function PaneSelected(pane)
	local ui = CommDKP.UIConfig
	if not (ui and ui:IsShown()) then return false end
	local menu = ui.TabMenu
	local t = menu and menu.Tabs and menu.selectedTab and menu.Tabs[menu.selectedTab]
	return t ~= nil and t.content == pane
end

function CommDKP:LootHistory_IsDirty() return lootDirty end   -- AD-62 hook (§9)

function CommDKP:LootHistory_Update(filter)				-- if "filter" is included in call, runs set assigned for when a filter is selected in dropdown.
	local tab = CommDKP.ConfigTab5
	if not (tab and PaneSelected(tab)) then lootDirty = true; return end   -- I-61.3 / R-1: before any sort, list or row work
	local loot = CommDKP:GetTable(CommDKP_Loot, true)
	CommDKP:History_EnsureSorted(loot)                           -- R-5 (was SortLootTable())

	if filter and filter == L["NOFILTER"] then
		curDropDownMenuFilterCategory = L["NOFILTER"]
		CommDKP:CreateSortBox()
	end
	if filter then
		CommDKP:LootHistory_Reset()
	end

	activeFilter = filter
	dateCache = {}
	tab.rows = BuildLootRows(loot, filter, curDropDownMenuFilterCategory, curZoneFilter, curBossFilter)
	lootDirty = false

	LayoutFilterCaption(tab)                                   -- AD-22.2.2: re-fit before text is set
	tab.inst:SetText(L["LOOTHISTINST1"]);
	if CommDKP:CanManage("loot.award") then
		tab.inst:SetText(L["LOOTHISTINST1"].."\n"..L["LOOTHISTINST2"].."\n"..L["LOOTHISTINST3"])
	end

	if not BuildLootLogTable(tab) then return end
	ApplyLootColumns(tab, LootMsOs(), P1On())                  -- AD-73 §10.5: before painting; no-op unless the toggle flipped
	Refresh()
end

-- AD-85 §8: repaint when the +1 view flips (Refresh is cheap and only runs while the tab is shown).
CommDKP.PlusOneView = CommDKP.PlusOneView or { appliers = {} }
if CommDKP.PlusOneView.Register then
	CommDKP.PlusOneView:Register("loothistory", function()
		local tab = CommDKP.ConfigTab5
		if tab and tab.IsShown and tab:IsShown() then CommDKP:LootHistory_Update(activeFilter) end
	end)
end

-- AD-61 §10 test seams (session-only).
CommDKP.HistorySeams = CommDKP.HistorySeams or {}
CommDKP.HistorySeams.lootFilterLists = FilterLists
CommDKP.HistorySeams.lootRowOnEnter = Row_OnEnter
CommDKP.HistorySeams.lootPaintRow = PaintRow
