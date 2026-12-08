local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

local DD = CommDKP.DD                     -- AD-16.3: selector protocol (FormatDropDown)
local W = CommDKP.Widgets

local function GenerateDKPTables(tbl, format)
	local ExportString;
	local parts = {}                       -- AD-63 §6: one table.concat per call
	local ExportDefinition;

	if format == "HTML" then
		if tbl == CommDKP:GetTable(CommDKP_DKPTable, true) then
			parts[#parts + 1] = "<html>\n<script>\nfunction openTab(tabName) {\n   var i;\n   var x = document.getElementsByClassName(\"tab\");\n   for (i = 0; i < x.length; i++) {\n      x[i].style.display = \"none\";\n   }\n   document.getElementById(tabName).style.display = \"block\";\n}\n</script>\n";
			parts[#parts + 1] = "<script>var whTooltips = {colorLinks: true, iconizeLinks: true, renameLinks: true};</script><script src=\"https://wow.zamimg.com/widgets/power.js\"></script>\n"
			parts[#parts + 1] = "<style>\nhtml { background-color: #000; };\n.divTable{ display: table; float: left; margin: 10px 10px; }\n.divTableRow { display: table-row; background-color: #000}\n.divTableRow:hover { background-color: #222; }\n.divTableHeading { background-color: #EEE; display: table-header-group; }\n.divTableCell, .divTableHead { border: 1px solid #999999; display: table-cell; padding: 3px 10px; }\n";
			parts[#parts + 1] = ".divPlayer { border: 1px solid #999999; display: table-cell; width: 700px; padding: 3px 10px; text-align: left; vertical-align: middle; word-wrap: normal; color: #ffffff; }\n.divClass { border: 1px solid #999999; display: table-cell; padding: 3px 10px; text-align: center; vertical-align: middle; color: #ffffff; }\n.divDKP { border: 1px solid #999999; display: table-cell; width: 200px%; padding: 3px 10px; text-align: center; vertical-align: middle; color: #ffffff; }\n"
			parts[#parts + 1] = ".divPlayerHeader { border: 1px solid #999999; display: table-cell; font-weight: bold; width: 50%; padding: 3px 10px; text-align: left; background-color: #bbb; }\n.divClassHeader { border: 1px solid #999999; display: table-cell; font-weight: bold; width: 150px; padding: 3px 10px; text-align: center; background-color: #bbb; }\n.divDKPHeader { border: 1px solid #999999; display: table-cell; font-weight: bold; width: 30%; padding: 3px 10px; text-align: center; background-color: #bbb; }\n"
			parts[#parts + 1] = ".divTableHeading { background-color: #EEE; display: table-header-group; font-weight: bold; }\n.divTableFoot { background-color: #EEE; display: table-footer-group; font-weight: bold; }\n.divTableBody { display: table-row-group; }\n</style>\n\n"
			parts[#parts + 1] = "<br /><br />\n<div>\n   <button onclick=\"openTab('DKP')\">DKP Table</button>\n   <button onclick=\"openTab('DKPHistory')\">DKP History</button>\n   <button onclick=\"openTab('LootHistory')\">Loot History</button>\n</div>\n<br /><br />\n"

			parts[#parts + 1] = "<div id=\"DKP\" class=\"tab\"><div class=\"divTable\" style=\"width: 30%;border: 1px solid #000;\">\n   <div class=\"divTableBody\">\n      <div class=\"divTableRow\">\n         <div class=\"divPlayerHeader\">Player</div>\n         <div class=\"divClassHeader\">Class</div>\n         <div class=\"divDKPHeader\">DKP</div>\n      </div>\n"

			for i=1, #tbl do
				local r = tbl[i]
				parts[#parts + 1] = "      <div class=\"divTableRow\">\n         <div class=\"divPlayer\">"..r.player.."</div>\n         <div class=\"divClass\" style=\"width: 150px;\"><img src=\"https://wow.zamimg.com/images/wow/icons/large/classicon_"..strlower(r.class)..".jpg\" height=\"24\" width=\"24\" /></div>\n         <div class=\"divDKP\">"..r.dkp.."</div>\n      </div>\n"
			end

			parts[#parts + 1] = "   </div>\n</div>\n</div>"
		elseif tbl == CommDKP:GetTable(CommDKP_DKPHistory, true) then
			local numrows;

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end

			parts[#parts + 1] = "<div id=\"DKPHistory\" class=\"tab\" style=\"display:none;\"><div class=\"divTable\" style=\"width: 95%;border: 1px solid #000;\">\n   <div class=\"divTableBody\">\n      <div class=\"divTableRow\">\n         <div class=\"divPlayerHeader\">Players</div>\n         <div class=\"divClassHeader\" style=\"width: 4%;\">DKP</div>\n         <div class=\"divDKPHeader\">Date/Reason</div>\n      </div>\n"

			for i=1, numrows do
				local r = tbl[i]
				parts[#parts + 1] = "      <div class=\"divTableRow\">\n         <div class=\"divPlayer\" style=\"font-size: 0.7em; width: 71%;\">"..gsub(r.players, ",", ", ").."</div>\n         <div class=\"divClass\" style=\"width: 4%;\">"..r.dkp.."</div>\n         <div class=\"divDKP\" style=\"width: 25%; font-size: 0.7em;\">"..r.reason.."<br />("..date("%m/%d/%y %H:%M:%S", r.date)..") </div>\n      </div>\n"
			end
			parts[#parts + 1] = "   </div>\n</div>\n</div>"

		elseif tbl == CommDKP:GetTable(CommDKP_Loot, true) then
			local numrows;
			local baseUrl = "https://classic.wowhead.com/";

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end
			parts[#parts + 1] = "<div id=\"LootHistory\" class=\"tab\" style=\"display:none;\"><div class=\"divTable\" style=\"width: 50%;border: 1px solid #000;\">\n   <div class=\"divTableBody\">\n      <div class=\"divTableRow\">\n         <div class=\"divPlayerHeader\">Loot</div>\n         <div class=\"divClassHeader\">Player</div>\n         <div class=\"divDKPHeader\">From</div>\n      </div>\n"
			for i=1, numrows do
				local r = tbl[i]
				local cur = r.loot
				local itemNumber = strsub(cur, string.find(cur, "Hitem:")+6, string.find(cur, ":", string.find(cur, "Hitem:")+6)-1)
				parts[#parts + 1] = "      <div class=\"divTableRow\">\n         <div class=\"divPlayer\" style=\"width: 40%;\"><a href=\""..baseUrl.."item="..itemNumber.."\" data-wowhead=\"item="..itemNumber.."\"></a> ("..r.cost.." DKP)</div>\n         <div class=\"divClass\" style=\"width: 20%;\">"..r.player.."</div>\n         <div class=\"divDKP\" style=\"width: 40%; font-size: 0.7em;\">"..r.zone..": "..r.boss.."<br />("..date("%m/%d/%y %H:%M:%S", r.date)..") </div>\n      </div>\n"
			end
			parts[#parts + 1] = "   </div>\n</div>\n</div>\n</html>"
		end
	elseif format == "CSV" then
		if tbl == CommDKP:GetTable(CommDKP_DKPTable, true) then
			local headers = "player,class,DKP,previousDKP,lifetimeGained,lifetimeSpent\n"
			parts[#parts + 1] = headers;
			for i=1, #tbl do
				local r = tbl[i]
				if i == #tbl then
					parts[#parts + 1] = r.player..","..r.class..","..r.dkp..","..r.previous_dkp..","..r.lifetime_gained..","..r.lifetime_spent;
				else
					parts[#parts + 1] = r.player..","..r.class..","..r.dkp..","..r.previous_dkp..","..r.lifetime_gained..","..r.lifetime_spent.."\n";
				end
			end
		elseif tbl == CommDKP:GetTable(CommDKP_DKPHistory, true) then
			local numrows;

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end

			local headers = "player,DKP,date,reason\n"
			parts[#parts + 1] = headers;
			for i=1, numrows do
				local r = tbl[i]
				local PlayerString = strsub(r.players, 1, -2)

				if i == numrows then
					parts[#parts + 1] = "\""..PlayerString.."\""..","..r.dkp..","..r.date..",".."\""..r.reason.."\"";
				else
					parts[#parts + 1] = "\""..PlayerString.."\""..","..r.dkp..","..r.date..",".."\""..r.reason.."\"".."\n";
				end
			end
		elseif tbl == CommDKP:GetTable(CommDKP_Loot, true) then
			local numrows;

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end
			
			local headers = "player,itemName,itemNumber,zone,boss,date,cost\n"
			parts[#parts + 1] = headers;
			for i=1, numrows do
				local r = tbl[i]
				local cur = r.loot
				local itemNumber = strsub(cur, string.find(cur, "Hitem:")+6, string.find(cur, ":", string.find(cur, "Hitem:")+6)-1)
				local itemName = strsub(cur, string.find(cur, "::|h%[")+5, string.find(cur, "%]", string.find(cur, "::|h%[")+5)-1)
				
				if i == numrows then
					parts[#parts + 1] = r.player..",".."\""..itemName.."\""..","..itemNumber..",".."\""..r.zone.."\""..","..r.boss..","..r.date..","..r.cost;
				else
					parts[#parts + 1] = r.player..",".."\""..itemName.."\""..","..itemNumber..",".."\""..r.zone.."\""..","..r.boss..","..r.date..","..r.cost.."\n";
				end
			end
		end
	elseif format == "XML" then
		if tbl == CommDKP:GetTable(CommDKP_DKPTable, true) then
			parts[#parts + 1] = "<dkptable>\n";
			for i=1, #tbl do
				local r = tbl[i]
				parts[#parts + 1] = "    <dkpentry>\n        <player>"..r.player.."</player>\n        <class>"..r.class.."</class>\n        <dkp>"..r.dkp.."</dkp>\n        <lifetimegained>"..r.lifetime_gained.."</lifetimegained>\n        <lifetimespent>"..r.lifetime_spent.."</lifetimespent>\n    </dkpentry>\n";
			end
			parts[#parts + 1] = "</dkptable>"
		elseif tbl == CommDKP:GetTable(CommDKP_DKPHistory, true) then
			local numrows;

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end

			parts[#parts + 1] = "<dkphistory>\n";
			for i=1, numrows do
				local r = tbl[i]
				local deletes;
				local deletedby;
				if r.deletes == nil then 
					deletes = ''
				else
					deletes = r.deletes
				end
	
				if r.deletedby == nil then 
					deletedby = ''
				else
					deletedby = r.deletedby
				end
	
				parts[#parts + 1] = "    <historyentry>\n        <playerstring>"..r.players.."</playerstring>\n        <dkp>"..r.dkp.."</dkp>\n        <timestamp>"..r.date.."</timestamp>\n        <reason>"..r.reason.."</reason>\n        <deletes>"..deletes.."</deletes>\n        <deletedby>"..deletedby.."</deletedby>\n    </historyentry>\n";
			end
			parts[#parts + 1] = "</dkphistory>";
		elseif tbl == CommDKP:GetTable(CommDKP_Loot, true) then
			local numrows;

			if #tbl > 200 then
				numrows = 200;
			else
				numrows = #tbl
			end
			
			parts[#parts + 1] = "<loothistory>\n";
			for i=1, numrows do
				local r = tbl[i]
				local cur = r.loot
				local itemNumber = strsub(cur, string.find(cur, "Hitem:")+6, string.find(cur, ":", string.find(cur, "Hitem:")+6)-1)
				local itemName = strsub(cur, string.find(cur, "::|h%[")+5, string.find(cur, "%]", string.find(cur, "::|h%[")+5)-1)
				
				local deletes;
				local deletedby;
				if r.deletes == nil then 
					deletes = ''
				else
					deletes = r.deletes
				end
	
				if r.deletedby == nil then 
					deletedby = ''
				else
					deletedby = r.deletedby
				end
	
				parts[#parts + 1] = "    <lootentry>\n        <player>"..r.player.."</player>\n        <itemname>"..itemName.."</itemname>\n        <itemnumber>"..itemNumber.."</itemnumber>\n        <zone>"..r.zone.."</zone>\n        <boss>"..r.boss.."</boss>\n        <timestamp>"..r.date.."</timestamp>\n        <cost>"..r.cost.."</cost>\n        <deletes>"..deletes.."</deletes>\n        <deletedby>"..deletedby.."</deletedby>\n    </lootentry>\n";
			end
			parts[#parts + 1] = "</loothistory>";
		end
	end

	if #parts > 0 then ExportString = table.concat(parts) end   -- nil for an unknown table/format (legacy SetText(nil))
	CommDKPExportBoxEditBox:SetText(ExportString)
end

-- CDKP-036 (AD-42 §6.5, RC-6): Community Teams only, a window caption above the edit box names the team. It is never
-- part of the exported string.
local function PaintTeamLine(f, ctx)
	local prm = CommDKP.PRM:IsPRMContext(ctx) and true or false
	if prm then
		f.TeamLine:SetText(W.SafeText((L["EXPORT_TEAMLINE"] or "Team: %s · Community Team"):format(CommDKP:ContextTeamName(ctx))))
	end
	f.TeamLine:SetShown(prm)
	if (f.cdkpTeamLineShown == true) == prm then return end
	f.cdkpTeamLineShown = prm
	f.Output:SetPoint("TOPLEFT", f.OutputCard.Body, "TOPLEFT", 8, prm and -26 or -8)
end

function CommDKP:ExportBox_Show(text)
    if not CommDKPExportBox then
        -- UX §12.4.7 / AD-16.4: "window" chrome (700 x 600, floater, resizable). Format card + Output card + action row,
        -- all anchored to f.Content (BR-9.4.4). Drag moves it (helper); a plain click only focuses.
        local f, content = CommDKP:CreateForeverWindow("CommDKPExportBox", 700, 600, "Export DKP")   -- Q9: short title (no locale key exists)
        f:SetPoint("CENTER")

        -- Format card: selector + the format hint caption (the existing description strings).
        f.FormatCard = W.CreateCard(content, L["CARDFORMAT"], 676, 100)
        f.FormatCard:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
        f.FormatCard:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
        local fBody = f.FormatCard.Body

        -- Description
        f.desc = W.CreateCaption(fBody, nil, 5)
        f.desc:SetPoint("TOPLEFT", fBody, "TOPLEFT", 224, -8)   -- AD-21.3.2: width set explicitly by FitFormatCard
		f.desc:SetText("|CFFAEAEDDExport below one at a time in order. Copy all html and paste into local .html file one after the other. DKP and Loot History often take a few seconds to generate and will lock your screen briefly. As a result they are limited to the most recent 200 entries for each. All tables will be tabbed for convenience.|r");

        -- Output card: §12.2.6 read-only bg0 well with a thin rail. The EditBox keeps its global name
        -- (CommDKPExportBoxEditBox) so GenerateDKPTables / Select All write and highlight it exactly as before.
        f.OutputCard = W.CreateCard(content, L["CARDOUTPUT"], 676, 400)
        f.OutputCard:SetPoint("TOPLEFT", f.FormatCard, "BOTTOMLEFT", 0, -8)
        f.OutputCard:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, W.H + 8)
        local oBody = f.OutputCard.Body
        f.Output = W.CreateReadOnlyTextBox(oBody, 646, 360)
        f.Output:ClearAllPoints()
        f.Output:SetPoint("TOPLEFT", oBody, "TOPLEFT", 8, -8)
        f.Output:SetPoint("BOTTOMRIGHT", oBody, "BOTTOMRIGHT", -8, 8)
        local sf, eb = f.Output.ScrollFrame, f.Output.EditBox
        _G["CommDKPExportBoxEditBox"] = eb
        eb:SetScript("OnEscapePressed", function() f:Hide() end)

        -- UX §10.7: width sync tracks live resizing (and fixes the 0x0 read before anchors resolve).
        sf:HookScript("OnSizeChanged", function(self, w)
            if w and w > 0 then eb:SetWidth(w) end
        end)

        -- AD-21.3.2 (BR-14.2.2): the Format card follows its caption at every width (>= 650) and every format.
        local FMT_MIN_H, FMT_CHROME_H, DESC_X = 100, 44, 224
        function f:FitFormatCard()
            local cardW = self.FormatCard:GetWidth() or 0
            if cardW < 1 then cardW = (self:GetWidth() or 700) - 24 end   -- content inset 12 + 12 (700 -> 676)
            self.desc:SetWidth(math.max(1, cardW - 6 - DESC_X - W.PAD))
            local hc = self.desc.GetStringHeight and self.desc:GetStringHeight() or 0
            if not hc or hc < 1 then hc = 72 end                         -- fonts not laid out yet: assume 6 caption lines
            self.FormatCard:SetHeight(math.max(FMT_MIN_H, math.ceil(hc) + FMT_CHROME_H))
        end
        f:HookScript("OnSizeChanged", function(self) self:FitFormatCard() end)
        f:HookScript("OnShow", function(self) self:FitFormatCard() end)
        f:FitFormatCard()

        -- Resizable (12.x: SetMinResize was removed in favor of SetResizeBounds)
        f:SetResizable(true)
        if f.SetResizeBounds then f:SetResizeBounds(650, 500)
        elseif f.SetMinResize then f:SetMinResize(650, 500) end

        local rb = CreateFrame("Button", "CommDKPExportBoxResizeButton", f)
        rb:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 8)
        rb:SetSize(16, 16)

        rb:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
        rb:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
        rb:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")

        rb:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" then
                f:StartSizing("BOTTOMRIGHT")
            end
        end)
        rb:SetScript("OnMouseUp", function(self, button)
            f:StopMovingOrSizing()
            self:GetHighlightTexture():Show()
        end)
        f:Show()

        -- Format DROPDOWN box
        local CurFormat;

		f.FormatDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", fBody);
		f.FormatDropDown:SetPoint("TOPLEFT", fBody, "TOPLEFT", W.PAD, -8)
		DD:UIDropDownMenu_SetWidth(f.FormatDropDown, 200)
		DD:UIDropDownMenu_SetText(f.FormatDropDown, "Select Format")

		-- Create and bind the initialization function to the dropdown menu
			DD:UIDropDownMenu_Initialize(f.FormatDropDown, function(self, level, menuList)

		local Format = DD:UIDropDownMenu_CreateInfo()
			Format.func = self.SetValue
			Format.text, Format.arg1, Format.checked, Format.isNotRadio = "HTML", "HTML", "HTML" == CurFormat, false
			DD:UIDropDownMenu_AddButton(Format)
			Format.text, Format.arg1, Format.checked, Format.isNotRadio = "CSV", "CSV", "CSV" == CurFormat, false
			DD:UIDropDownMenu_AddButton(Format)
			Format.text, Format.arg1, Format.checked, Format.isNotRadio = "XML", "XML", "XML" == CurFormat, false
			DD:UIDropDownMenu_AddButton(Format)
		end)

		-- Dropdown Menu Function
		function f.FormatDropDown:SetValue(arg1)
			CurFormat = arg1;
			if arg1 == "HTML" then
				ExportDefinition = "|CFFAEAEDDExport below one at a time in order. Copy all html and paste into local .html file one after the other. DKP and Loot History often take a few seconds to generate and will lock your screen briefly. As a result they are limited to the most recent 200 entries for each. All tables will be tabbed for convenience.|r"
			elseif arg1 == "CSV" then
				ExportDefinition = "|CFFAEAEDDCSV can only be used for applications designed specifically to distribute each value to the correct variable. Generate them one at a time (in order) and copy/paste all contents, one after the other, and use as needed.|r"
			elseif arg1 == "XML" then
				ExportDefinition = "|CFFAEAEDDGenerate tables one at a time and copy/paste all contents into a new .xml file on your desktop. XML files are for use with web applications designed to parse this XML format.|r"
			end

			f.desc:SetText(ExportDefinition);
			f:FitFormatCard()   -- AD-21.3.2 (C-21.1): refit when the caption text changes
			DD:UIDropDownMenu_SetText(f.FormatDropDown, CurFormat)
			DD:CloseDropDownMenus()
		end

		f.FormatDropDown:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
			GameTooltip:SetText("Export Format", 0.25, 0.75, 0.90, 1, true);
			GameTooltip:AddLine("Select the format you wish to export data with.", 1.0, 1.0, 1.0, true);
			GameTooltip:Show();
		end)
		f.FormatDropDown:SetScript("OnLeave", function(self)
			GameTooltip:Hide()
		end)

		StaticPopupDialogs["NO_FORMAT"] = {
			text = "You do not have a format selected.",
			button1 = "Ok",
			timeout = 0,
			whileDead = true,
			hideOnEscape = true,
			preferredIndex = 3,
		}

		-- Action row: Select All (110, left) · 1) 2) 3) generate buttons (166 each, right-aligned, 8 gap; 1) primary).
		-- The right edge stays 14 px clear of the resize grabber.
        f.GenerateDKPLootButton = CommDKP:CreateButton("BOTTOMRIGHT", content, "BOTTOMRIGHT", -14, 0, "3) "..L["GENLOOTHIST"]);
		f.GenerateDKPLootButton:SetSize(166, W.H)
		f.GenerateDKPLootButton:SetScript("OnClick", function()
			if CurFormat then
				GenerateDKPTables(CommDKP:GetTable(CommDKP_Loot, true), CurFormat)
			else
				CommDKP:ShowPopupOverFloaters("NO_FORMAT", CommDKPExportBox)
			end
		end)

		f.GenerateDKPHistoryButton = CommDKP:CreateButton("RIGHT", f.GenerateDKPLootButton, "LEFT", -8, 0, "2) "..L["GENDKPHIST"]);
		f.GenerateDKPHistoryButton:SetSize(166, W.H)
		f.GenerateDKPHistoryButton:SetScript("OnClick", function()
			if CurFormat then
				GenerateDKPTables(CommDKP:GetTable(CommDKP_DKPHistory, true), CurFormat)
			else
				CommDKP:ShowPopupOverFloaters("NO_FORMAT", CommDKPExportBox)
			end
		end)

		f.GenerateDKPButton = CommDKP:CreateButton("RIGHT", f.GenerateDKPHistoryButton, "LEFT", -8, 0, "1) "..L["GENDKPTABLE"]);
		f.GenerateDKPButton:SetSize(166, W.H)
		W.StyleButton(f.GenerateDKPButton, "primary")
		f.GenerateDKPButton:SetScript("OnClick", function()
			if CurFormat then
				GenerateDKPTables(CommDKP:GetTable(CommDKP_DKPTable, true), CurFormat)
			else
				CommDKP:ShowPopupOverFloaters("NO_FORMAT", CommDKPExportBox)
			end
		end)

		f.SelectAllButton = CommDKP:CreateButton("BOTTOMLEFT", content, "BOTTOMLEFT", 0, 0, L["SELECTALL"]);
		f.SelectAllButton:SetSize(110, W.H)
		f.SelectAllButton:SetScript("OnClick", function()
			CommDKPExportBoxEditBox:HighlightText()
			CommDKPExportBoxEditBox:SetFocus()
		end)

        -- CDKP-036 (AD-42 §6.3 / §6.5): bound last, so the first tint pass sees every control.
        f.TeamLine = W.CreateText(oBody, "caption", nil, "LEFT", "textMuted")
        f.TeamLine:SetPoint("TOPLEFT", oBody, "TOPLEFT", 8, -8)
        f.TeamLine:SetPoint("TOPRIGHT", oBody, "TOPRIGHT", -8, -8)
        if f.TeamLine.SetWordWrap then f.TeamLine:SetWordWrap(false) end
        f.TeamLine:Hide()
        W.BindWindowTeam(f, function() return CommDKP.PRM:GetActiveContext() end, { onPaint = PaintTeamLine,
            onCtxChange = function() if CommDKPExportBoxEditBox then CommDKPExportBoxEditBox:SetText("") end end })   -- MF-7: no stale export
    end

    if text then
        CommDKPExportBoxEditBox:SetText(text)
    end
    CommDKPExportBox:Show()
end

function CommDKP:ToggleExportWindow()
	CommDKP:ExportBox_Show()
end
