local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

local DD = CommDKP.DD                     -- AD-16.3: selector protocol (the 8 DKP Modes selectors)
local W = CommDKP.Widgets

-- AD-47 §5.1: every handler write / handler read targets the staged working copy; saved values (core.DB) are only
-- touched by build-time normalisation (tagged "AD-47 normalize") and by SettingsStaging:Commit.
-- SettingsStaging.lua always loads first in-game (headless loaders must load it too).
local S = CommDKP.SettingsStaging
local SD = CommDKP.SettingsDialogs        -- AD-69 §4: Broadcast Settings prompt (TOC loads it first)
local function M() return S:Working("modes") end

-- UX §12.4.4 Modes pane: 4 cards, 456 wide (the pane's right 10 px lane holds the rail), two field columns of 205
-- with a 16 px gutter; labels sit above their field. A hidden field leaves its grid cell empty (no reflow).
local CARD_W, COL1, COL2, FIELD_W = 456, 12, 233, 205

function CommDKP:DKPModes_Main()
  local f = core.ModesWindow;

  f.DKPModesMain.ModeCard = W.CreateCard(f.DKPModesMain, L["CARDMODE"], CARD_W, 130)
  f.DKPModesMain.ModeCard:SetPoint("TOPLEFT", f.DKPModesMain, "TOPLEFT", 0, 0)
  f.DKPModesMain.CostCard = W.CreateCard(f.DKPModesMain, L["CARDCOSTRULES"], CARD_W, 131)
  f.DKPModesMain.CostCard:SetPoint("TOPLEFT", f.DKPModesMain.ModeCard, "BOTTOMLEFT", 0, -8)
  f.DKPModesMain.BidCard = W.CreateCard(f.DKPModesMain, L["CARDBIDRULES"], CARD_W, 185)
  f.DKPModesMain.BidCard:SetPoint("TOPLEFT", f.DKPModesMain.CostCard, "BOTTOMLEFT", 0, -8)
  local modeBody, costBody, bidBody = f.DKPModesMain.ModeCard.Body, f.DKPModesMain.CostCard.Body, f.DKPModesMain.BidCard.Body

  -- §12.4.4: the legacy large heading duplicated the dropdown's text and is removed. The FontString stays (hidden)
  -- because ModesDropDown:SetValue still writes it.
  f.DKPModesMain.ModeDescriptionHeader = W.CreateText(modeBody, "heading", nil, "LEFT")
  f.DKPModesMain.ModeDescriptionHeader:Hide()

  f.DKPModesMain.ModeDescription = W.CreateCaption(modeBody, nil, 4)
  f.DKPModesMain.ModeDescription:SetPoint("TOPLEFT", modeBody, "TOPLEFT", COL1, -52);
  f.DKPModesMain.ModeDescription:SetWidth(CARD_W - 6 - 2 * W.PAD);

  local MinBidDescription = L["MINBIDDESCRIPTION"]
  local StaticDescription = L["STATICDESCRIPTION"]
  local RollDescription = L["ROLLDESCRIPTION"]
  local ZeroSumDescription = L["ZEROSUMDESCRIPTION"];
  local Plus1Description = (L.MODES_MSPLUS1_DESC1 or "") .. "\n" .. (L.MODES_MSPLUS1_DESC2 or "")   -- CDKP-081

  local LCName = L.MODE_LOOTCOUNCIL or "Loot Council"   -- CDKP-084 (AD-86 §2.4)
  local LCDescription = (L.LC_DESC1 or "Council votes. Master Looter awards.") .. "\n"
    .. (L.LC_DESC2 or "Raiders pick BiS, Major, Minor, Off Spec or Pass.") .. "\n"
    .. (L.LC_DESC3 or "No DKP is spent. Stored DKP stays untouched.")

  if core.DB.modes.mode == "Minimum Bid Values" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(L["MINBIDVALUESHEAD"])
    f.DKPModesMain.ModeDescription:SetText(MinBidDescription)
  elseif core.DB.modes.mode == "Static Item Values" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(L["STATICITEMVALUESHEAD"])
    f.DKPModesMain.ModeDescription:SetText(StaticDescription)
  elseif core.DB.modes.mode == "Roll Based Bidding" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(L["ROLLBIDDINGHEAD"])
    f.DKPModesMain.ModeDescription:SetText(RollDescription)
  elseif core.DB.modes.mode == "Zero Sum" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(L["ZEROSUMHEAD"])
    f.DKPModesMain.ModeDescription:SetText(ZeroSumDescription)
  elseif core.DB.modes.mode == "MS > OS +1" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(L.MODE_MSPLUS1)
    f.DKPModesMain.ModeDescription:SetText(Plus1Description)
  elseif core.DB.modes.mode == "Loot Council" then
    f.DKPModesMain.ModeDescriptionHeader:SetText(LCName)
    f.DKPModesMain.ModeDescription:SetText(LCDescription)
  end

  -- Mode DROPDOWN box
  local CurMode = core.DB.modes.mode;
  local LocalMode;

  if CurMode == "Minimum Bid Values" then
    LocalMode = L["MINBIDVALUESHEAD"];
  elseif CurMode == "Static Item Values" then
    LocalMode = L["STATICITEMVALUESHEAD"]
  elseif CurMode == "Roll Based Bidding" then
    LocalMode = L["ROLLBIDDINGHEAD"]
  elseif CurMode == "Zero Sum" then
    LocalMode = L["ZEROSUMHEAD"]
  elseif CurMode == "MS > OS +1" then
    LocalMode = L.MODE_MSPLUS1
  elseif CurMode == "Loot Council" then
    LocalMode = LCName
  end


  f.DKPModesMain.ModesDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", modeBody);

  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.ModesDropDown, function(self, level, menuList)
    
  local DKPMode = DD:UIDropDownMenu_CreateInfo()
    DKPMode.func = self.SetValue
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = L["MINBIDVALUESHEAD"], "Minimum Bid Values", "Minimum Bid Values" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = L["STATICITEMVALUESHEAD"], "Static Item Values", "Static Item Values" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = L["ROLLBIDDINGHEAD"], "Roll Based Bidding", "Roll Based Bidding" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = L["ZEROSUMHEAD"], "Zero Sum", "Zero Sum" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = L.MODE_MSPLUS1, "MS > OS +1", "MS > OS +1" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
    DKPMode.text, DKPMode.arg1, DKPMode.checked, DKPMode.isNotRadio = LCName, "Loot Council", "Loot Council" == CurMode, false
    DD:UIDropDownMenu_AddButton(DKPMode)
  end)

  f.DKPModesMain.ModesDropDown:SetPoint("TOPLEFT", modeBody, "TOPLEFT", COL1, -22)
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.ModesDropDown, 220)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.ModesDropDown, LocalMode)

  -- Dropdown Menu Function
  function f.DKPModesMain.ModesDropDown:SetValue(newValue)
    if curMode ~= newValue then CurMode = newValue end

    f.DKPModesMain.ModeDescriptionHeader:SetText(newValue)
    
    if newValue == "Minimum Bid Values" then
      M().mode = "Minimum Bid Values";
      f.DKPModesMain.ModeDescription:SetText(MinBidDescription)
      f.DKPModesMain.ItemCostDropDown:Hide();
      f.DKPModesMain.ItemCostHeader:Hide();
      f.DKPModesMain.MaxBidBehaviorDropDown:Show();
      f.DKPModesMain.MaxBidBehaviorHeader:Show();
      M().costvalue = "Integer";
      DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, "Integer")
      f.DKPModesMain.SubZeroBidding:Show();
      f.DKPModesMain.SubZeroBidding:SetChecked(M().SubZeroBidding)
      if M().SubZeroBidding == true then
        f.DKPModesMain.AllowNegativeBidders:Show()
        f.DKPModesMain.AllowNegativeBidders:SetChecked(M().AllowNegativeBidders)
      end
      f.DKPModesMain.RollContainer:Hide();
      f.DKPModesMain.ZeroSumType:Hide();
      f.DKPModesMain.ZeroSumTypeHeader:Hide();
      f.DKPModesMain.CostSelection:Show();
      f.DKPModesMain.CostSelectionHeader:Show();
      f.DKPModesMain.Inflation:Hide()
        f.DKPModesMain.Inflation.Header:Hide()
    elseif newValue == "Static Item Values" then
      M().mode = "Static Item Values"
      f.DKPModesMain.ModeDescription:SetText(StaticDescription)
      f.DKPModesMain.ItemCostHeader:Show();
      f.DKPModesMain.ItemCostDropDown:Show();
      f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
      f.DKPModesMain.MaxBidBehaviorHeader:Hide();
      M().MaxBehavior = "Max DKP";
      DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, "Max DKP")
      f.DKPModesMain.RollContainer:Hide()
      f.DKPModesMain.ZeroSumType:Hide()
      f.DKPModesMain.ZeroSumTypeHeader:Hide();
      f.DKPModesMain.CostSelection:Hide();
      f.DKPModesMain.CostSelectionHeader:Hide();
      f.DKPModesMain.Inflation:Hide()
      f.DKPModesMain.Inflation.Header:Hide()

      if M().costvalue == "Integer" then
        f.DKPModesMain.SubZeroBidding:Show()
        f.DKPModesMain.SubZeroBidding:SetChecked(M().SubZeroBidding)
        if M().SubZeroBidding == true then
          f.DKPModesMain.AllowNegativeBidders:Show()
          f.DKPModesMain.AllowNegativeBidders:SetChecked(M().AllowNegativeBidders)
        end
        DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, L["INTEGER"])
      else
        f.DKPModesMain.SubZeroBidding:Hide()
        f.DKPModesMain.AllowNegativeBidders:Hide()
        DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, L["PERCENT"])
      end
    elseif newValue == "Roll Based Bidding" then
      M().mode = "Roll Based Bidding"
      f.DKPModesMain.ItemCostHeader:Show();
      f.DKPModesMain.ItemCostDropDown:Show();
      f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
      f.DKPModesMain.MaxBidBehaviorHeader:Hide();
      M().MaxBehavior = "Max DKP";
      DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, "Max DKP")
      f.DKPModesMain.ModeDescription:SetText(RollDescription)
      f.DKPModesMain.RollContainer:Show()
      f.DKPModesMain.ZeroSumType:Hide()
      f.DKPModesMain.ZeroSumTypeHeader:Hide();
      f.DKPModesMain.CostSelection:Hide()
      f.DKPModesMain.CostSelectionHeader:Hide()
      f.DKPModesMain.Inflation:Hide()
        f.DKPModesMain.Inflation.Header:Hide()

      if M().costvalue == "Integer" then
        f.DKPModesMain.SubZeroBidding:Show()
        f.DKPModesMain.SubZeroBidding:SetChecked(M().SubZeroBidding)
        if M().SubZeroBidding == true then
          f.DKPModesMain.AllowNegativeBidders:Show()
          f.DKPModesMain.AllowNegativeBidders:SetChecked(M().AllowNegativeBidders)
        end
        DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, "Integer")
      end
    elseif newValue == "MS > OS +1" then
      -- AD-84 §9.1: writes ONLY mode (DKP values are kept); LayoutModesMain -> ApplyPlusOneLayout does the rest.
      M().mode = "MS > OS +1"
      f.DKPModesMain.ModeDescription:SetText(Plus1Description)
    elseif newValue == "Loot Council" then
      -- AD-86 §2.4: writes ONLY mode (DKP values are kept); the layout does the rest.
      M().mode = "Loot Council"
      f.DKPModesMain.ModeDescription:SetText(LCDescription)
    elseif newValue == "Zero Sum" then
      M().mode = "Zero Sum"
      M().costvalue = "Integer"
      f.DKPModesMain.ModeDescription:SetText(ZeroSumDescription)
      f.DKPModesMain.SubZeroBidding:Hide()
      f.DKPModesMain.AllowNegativeBidders:Hide()
      f.DKPModesMain.RollContainer:SetShown(CommDKP.RollRules.IsRollCapture(M()))   -- AD-45 §7.1
      if f.DKPModesMain.RefreshRollNote then f.DKPModesMain.RefreshRollNote() end
      f.DKPModesMain.ItemCostHeader:Hide();
      DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, "Integer")
      f.DKPModesMain.ItemCostDropDown:Hide();
      f.DKPModesMain.ZeroSumType:Show()
      f.DKPModesMain.ZeroSumTypeHeader:Show();
      M().SubZeroBidding = true
      f.DKPModesMain.Inflation:Show()
        f.DKPModesMain.Inflation.Header:Show()

      if M().ZeroSumBidType == "Static" then
        f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
        f.DKPModesMain.MaxBidBehaviorHeader:Hide();
        M().MaxBehavior = "Max DKP";
        DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, "Max DKP")
        f.DKPModesMain.CostSelection:Hide()
        f.DKPModesMain.CostSelectionHeader:Hide()
      else
        f.DKPModesMain.MaxBidBehaviorDropDown:Show();
        f.DKPModesMain.MaxBidBehaviorHeader:Show();
        f.DKPModesMain.CostSelection:Show()
        f.DKPModesMain.CostSelectionHeader:Show()
        f.DKPModesMain.SubZeroBidding:Show()
        f.DKPModesMain.AllowNegativeBidders:Show()
      end
    end
    if f.DKPModesMain.RefreshRollNote then f.DKPModesMain.RefreshRollNote() end   -- AD-45 §5.3 (hidden outside Zero Sum Roll)
    if f.DKPModesMain.LayoutModesMain then f.DKPModesMain.LayoutModesMain() end   -- AD-21.2 (BR-14.1.3)

    if CurMode == "Minimum Bid Values" then
      LocalMode = L["MINBIDVALUESHEAD"];
    elseif CurMode == "Static Item Values" then
      LocalMode = L["STATICITEMVALUESHEAD"]
    elseif CurMode == "Roll Based Bidding" then
      LocalMode = L["ROLLBIDDINGHEAD"]
    elseif CurMode == "Zero Sum" then
      LocalMode = L["ZEROSUMHEAD"]
    elseif CurMode == "MS > OS +1" then
      LocalMode = L.MODE_MSPLUS1
    elseif CurMode == "Loot Council" then
      LocalMode = LCName
    end

    DD:UIDropDownMenu_SetText(f.DKPModesMain.ModesDropDown, LocalMode)
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.ModesDropDown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["DKPMODES"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["DKPMODESTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.ModesDropDown:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.ModeHeader = W.CreateText(modeBody, "label", L["DKPMODES"], "LEFT")
  f.DKPModesMain.ModeHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.ModesDropDown, "TOPLEFT", 0, 3);

  -- Rounding DROPDOWN box 
  f.DKPModesMain.RoundDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", costBody);

  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.RoundDropDown, function(self, level, menuList)
    
  local places = DD:UIDropDownMenu_CreateInfo()
    places.func = self.SetValue
    places.text, places.arg1, places.checked, places.isNotRadio = 0, 0, 0 == M().rounding, false
    DD:UIDropDownMenu_AddButton(places)
    places.text, places.arg1, places.checked, places.isNotRadio = 1, 1, 1 == M().rounding, false
    DD:UIDropDownMenu_AddButton(places)
    places.text, places.arg1, places.checked, places.isNotRadio = 2, 2, 2 == M().rounding, false
    DD:UIDropDownMenu_AddButton(places)
    places.text, places.arg1, places.checked, places.isNotRadio = 3, 3, 3 == M().rounding, false
    DD:UIDropDownMenu_AddButton(places)
    places.text, places.arg1, places.checked, places.isNotRadio = 4, 4, 4 == M().rounding, false
    DD:UIDropDownMenu_AddButton(places)
  end)

  f.DKPModesMain.RoundDropDown:SetPoint("TOPLEFT", costBody, "TOPLEFT", COL1, -70)
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.RoundDropDown, FIELD_W)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.RoundDropDown, core.DB.modes.rounding)

  -- Dropdown Menu Function
  function f.DKPModesMain.RoundDropDown:SetValue(newValue)
    M().rounding = newValue;
    DD:UIDropDownMenu_SetText(f.DKPModesMain.RoundDropDown, newValue)
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.RoundDropDown:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)
  f.DKPModesMain.RoundDropDown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["DKPROUNDING"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["DKPROUNDINGTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
    f.DKPModesMain.RoundDropDown:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)

  f.DKPModesMain.RoundHeader = W.CreateText(costBody, "label", L["DKPROUNDING"], "LEFT")
  f.DKPModesMain.RoundHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.RoundDropDown, "TOPLEFT", 0, 3);

  -- MAX Bid button behavior
  f.DKPModesMain.MaxBidBehaviorDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", bidBody);

  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.MaxBidBehaviorDropDown, function(self, level, menuList)
    
  local MaxBehavior = DD:UIDropDownMenu_CreateInfo()
    MaxBehavior.func = self.SetValue
    MaxBehavior.text, MaxBehavior.arg1, MaxBehavior.checked, MaxBehavior.isNotRadio = L["MAXBIDBEHAVIORMAXDKP"], "Max DKP", "Max DKP" == M().MaxBehavior, false
    DD:UIDropDownMenu_AddButton(MaxBehavior)
    MaxBehavior.text, MaxBehavior.arg1, MaxBehavior.checked, MaxBehavior.isNotRadio = L["MAXBIDBEHAVIORMAXITEMVALUE"], "Max Item Value", "Max Item Value" == M().MaxBehavior, false
    DD:UIDropDownMenu_AddButton(MaxBehavior)
    MaxBehavior.text, MaxBehavior.arg1, MaxBehavior.checked, MaxBehavior.isNotRadio = L["MAXBIDBEHAVIORMIN"], "Min(Max DKP, Max Item Value)", "Min(Max DKP, Max Item Value)" == M().MaxBehavior, false
    DD:UIDropDownMenu_AddButton(MaxBehavior)
  end)

  f.DKPModesMain.MaxBidBehaviorDropDown:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL1, -22)
  -- AD-32.2.2 (CDKP-024, BR-24.3a): "Min(Max DKP, Max Item Value)" needs ~182 px of label; widen into the COL1 gutter
  -- up to W.GUT (8 px) before COL2: 233 - 12 - 8 = 213 -> 188 px of label. Header anchors to TOPLEFT (unchanged).
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.MaxBidBehaviorDropDown, COL2 - COL1 - W.GUT)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, core.DB.modes.MaxBehavior)

  -- Dropdown Menu Function
  function f.DKPModesMain.MaxBidBehaviorDropDown:SetValue(newValue)
    M().MaxBehavior = newValue;
    if newValue == "Max DKP" then
      DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, L["MAXBIDBEHAVIORMAXDKP"])
    elseif newValue == "Max Item Value" then
      DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, L["MAXBIDBEHAVIORMAXITEMVALUE"])
    else
      DD:UIDropDownMenu_SetText(f.DKPModesMain.MaxBidBehaviorDropDown, L["MAXBIDBEHAVIORMIN"])
    end
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.MaxBidBehaviorDropDown:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.MaxBidBehaviorDropDown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["MAXBIDBEHAVIOR"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["MAXBIDBEHAVIORTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
    f.DKPModesMain.MaxBidBehaviorDropDown:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
  
  f.DKPModesMain.MaxBidBehaviorHeader = W.CreateText(bidBody, "label", L["MAXBIDBEHAVIOR"], "LEFT")
  f.DKPModesMain.MaxBidBehaviorHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.MaxBidBehaviorDropDown, "TOPLEFT", 0, 3);

  -- AntiSnipe Option

    f.DKPModesMain.AntiSnipe = CreateFrame("EditBox", nil, bidBody, "BackdropTemplate")
  
    f.DKPModesMain.AntiSnipe:SetAutoFocus(false)
    f.DKPModesMain.AntiSnipe:SetMultiLine(false)
    f.DKPModesMain.AntiSnipe:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL2, -70)
    f.DKPModesMain.AntiSnipe:SetSize(70, W.H)
    f.DKPModesMain.AntiSnipe:SetMaxLetters(8)
f.DKPModesMain.AntiSnipe:SetText(core.DB.modes.AntiSnipe)
f.DKPModesMain.AntiSnipe.cdkpPainted = f.DKPModesMain.AntiSnipe:GetText()
    f.DKPModesMain.AntiSnipe:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
      M().AntiSnipe = f.DKPModesMain.AntiSnipe:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.AntiSnipe:SetScript("OnTabPressed", function(self)    -- clears focus on esc
      M().AntiSnipe = f.DKPModesMain.AntiSnipe:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.AntiSnipe:SetScript("OnEnterPressed", function(self)    -- clears focus on esc
      M().AntiSnipe = f.DKPModesMain.AntiSnipe:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.AntiSnipe:SetScript("OnKeyUp", function(self)    -- clears focus on esc
      if f.DKPModesMain.AntiSnipe:GetText():match("%a+") then
        f.DKPModesMain.AntiSnipe:SetNumber(f.DKPModesMain.AntiSnipe:GetNumber() or 0)
        if f.DKPModesMain.AntiSnipe:GetText() == "0" then
          f.DKPModesMain.AntiSnipe:HighlightText()
        end
      else
        M().AntiSnipe = f.DKPModesMain.AntiSnipe:GetNumber()
      end
    end)
    f.DKPModesMain.AntiSnipe:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["ANTISNIPE"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["ANTISNIPETTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:AddLine(L["ANTISNIPETTWARN"], 1.0, 0, 0, true);
    GameTooltip:Show();
  end)
    f.DKPModesMain.AntiSnipe:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
    W.StyleEditBox(f.DKPModesMain.AntiSnipe, { numeric = true })

    f.DKPModesMain.AntiSnipe.Header = W.CreateText(f.DKPModesMain.AntiSnipe, "label", L["ANTISNIPE"], "LEFT")
    f.DKPModesMain.AntiSnipe.Header:SetPoint("BOTTOMLEFT", f.DKPModesMain.AntiSnipe, "TOPLEFT", 0, 3);

  -- Channels DROPDOWN box 
  f.DKPModesMain.ChannelsDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", bidBody);

  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.ChannelsDropDown, function(self, level, menuList)
    
  local OpenChannel = DD:UIDropDownMenu_CreateInfo()
    OpenChannel.func = self.SetValue
    OpenChannel.keepShownOnClick = true;
    OpenChannel.isNotRadio = true;
    OpenChannel.text, OpenChannel.arg1, OpenChannel.checked = L["WHISPER"], "Whisper", true == M().channels.whisper
    DD:UIDropDownMenu_AddButton(OpenChannel)
    OpenChannel.text, OpenChannel.arg1, OpenChannel.checked = L["RAID"], "Raid", true == M().channels.raid
    DD:UIDropDownMenu_AddButton(OpenChannel)
    local team = CommDKP.PRM and CommDKP.PRM:IsPRMContext(CommDKP.PRM:GetActiveContext())
    if not team then   -- D-38.15 (BR-38.90): a team never uses Guild chat; stored channels.guild is left untouched
      OpenChannel.text, OpenChannel.arg1, OpenChannel.checked = L["GUILD"], "Guild", true == M().channels.guild
      DD:UIDropDownMenu_AddButton(OpenChannel)
    end
  end)

  f.DKPModesMain.ChannelsDropDown:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL1, -70)
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.ChannelsDropDown, FIELD_W)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.ChannelsDropDown, L["OPENCHANNELS"])

  -- Dropdown Menu Function
  function f.DKPModesMain.ChannelsDropDown:SetValue(arg1)
    if arg1 == "Whisper" then
      M().channels.whisper = not M().channels.whisper
    elseif arg1 == "Raid" then
      M().channels.raid = not M().channels.raid
    elseif arg1 == "Guild" then
      M().channels.guild = not M().channels.guild
    end

    DD:UIDropDownMenu_SetText(f.DKPModesMain.ChannelsDropDown, "Open Channels")
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.ChannelsDropDown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["COMMANDCHANNELS"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["COMMANDCHANNELSTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.ChannelsDropDown:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.ChannelsHeader = W.CreateText(bidBody, "label", L["COMMANDCHANNELS"], "LEFT")
  f.DKPModesMain.ChannelsHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.ChannelsDropDown, "TOPLEFT", 0, 3);

  -- Cost Auto Update Value DROPDOWN box 
  if not core.DB.modes.CostSelection then core.DB.modes.CostSelection = "Second Bidder" end  -- AD-47 normalize
  f.DKPModesMain.CostSelection = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", costBody);
  f.DKPModesMain.CostSelection:SetPoint("TOPLEFT", costBody, "TOPLEFT", COL2, -22)

  local LocalCostSel;

  if core.DB.modes.CostSelection == "First Bidder" then
    LocalCostSel = L["FIRSTBIDDER"]
  elseif core.DB.modes.CostSelection == "Second Bidder" then
    LocalCostSel = L["SECONDBIDDER"]
  elseif core.DB.modes.CostSelection == "Second Bidder or Min" then
    LocalCostSel = L["SECONDBIDDERORMIN"]
  end

  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.CostSelection, function(self, level, menuList)
    
  local CostSelect = DD:UIDropDownMenu_CreateInfo()
    CostSelect.func = self.SetValue
    CostSelect.text, CostSelect.arg1, CostSelect.checked, CostSelect.isNotRadio = L["FIRSTBIDDER"], "First Bidder", "First Bidder" == M().CostSelection, false
    DD:UIDropDownMenu_AddButton(CostSelect)
    CostSelect.text, CostSelect.arg1, CostSelect.checked, CostSelect.isNotRadio = L["SECONDBIDDER"], "Second Bidder", "Second Bidder" == M().CostSelection, false
    DD:UIDropDownMenu_AddButton(CostSelect)
    CostSelect.text, CostSelect.arg1, CostSelect.checked, CostSelect.isNotRadio = L["SECONDBIDDERORMIN"], "Second Bidder or Min", "Second Bidder or Min" == M().CostSelection, false
    DD:UIDropDownMenu_AddButton(CostSelect)
  end)
  
  

  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.CostSelection, FIELD_W)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.CostSelection, LocalCostSel)

  -- Dropdown Menu Function
  function f.DKPModesMain.CostSelection:SetValue(arg1)
    M().CostSelection = arg1

    if arg1 == "First Bidder" then
      LocalCostSel = L["FIRSTBIDDER"]
    elseif arg1 == "Second Bidder" then
      LocalCostSel = L["SECONDBIDDER"]
    else
      LocalCostSel = L["SECONDBIDDERORMIN"]
    end

    DD:UIDropDownMenu_SetText(f.DKPModesMain.CostSelection, LocalCostSel)
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.CostSelection:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["COSTAUTOUPDATE"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["COSTAUTOUPDATETTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.CostSelection:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.CostSelectionHeader = W.CreateText(costBody, "label", L["COSTAUTOUPDATEVALUE"], "LEFT")
  f.DKPModesMain.CostSelectionHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.CostSelection, "TOPLEFT", 0, 3);

  if not (core.DB.modes.mode == "Minimum Bid Values" or (core.DB.modes.mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Minimum Bid")) then
    f.DKPModesMain.CostSelection:Hide()
    f.DKPModesMain.CostSelectionHeader:Hide();
  end

  -- Artificial Inflation Editbox
  if not core.DB.modes.Inflation then core.DB.modes.Inflation = 0 end  -- AD-47 normalize

    f.DKPModesMain.Inflation = CreateFrame("EditBox", nil, costBody, "BackdropTemplate")
  
    f.DKPModesMain.Inflation:SetAutoFocus(false)
    f.DKPModesMain.Inflation:SetMultiLine(false)
    f.DKPModesMain.Inflation:SetPoint("TOPLEFT", costBody, "TOPLEFT", COL2, -70)
    f.DKPModesMain.Inflation:SetSize(70, W.H)
    f.DKPModesMain.Inflation:SetMaxLetters(8)
f.DKPModesMain.Inflation:SetText(core.DB.modes.Inflation)
f.DKPModesMain.Inflation.cdkpPainted = f.DKPModesMain.Inflation:GetText()
    f.DKPModesMain.Inflation:Hide();
    f.DKPModesMain.Inflation:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
      M().Inflation = f.DKPModesMain.Inflation:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.Inflation:SetScript("OnTabPressed", function(self)    -- clears focus on esc
      M().Inflation = f.DKPModesMain.Inflation:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.Inflation:SetScript("OnEnterPressed", function(self)    -- clears focus on esc
      M().Inflation = f.DKPModesMain.Inflation:GetNumber()
      self:ClearFocus()
    end)
    f.DKPModesMain.Inflation:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["ARTIFICIALINFLATION"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["ARTINFLATTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
    f.DKPModesMain.Inflation:SetScript("OnLeave", function(self)
      GameTooltip:Hide()
    end)
    W.StyleEditBox(f.DKPModesMain.Inflation, { numeric = true })

    -- Inflation Header
    f.DKPModesMain.Inflation.Header = W.CreateText(f.DKPModesMain.Inflation, "label", L["INFLATION"], "LEFT")
    f.DKPModesMain.Inflation.Header:SetPoint("BOTTOMLEFT", f.DKPModesMain.Inflation, "TOPLEFT", 0, 3);

    if core.DB.modes.mode == "Zero Sum" then
      f.DKPModesMain.Inflation:Show()
      f.DKPModesMain.Inflation.Header:Show()
    end

    -- ZeroSum Type DROPDOWN box 
  f.DKPModesMain.ZeroSumType = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", bidBody);
  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.ZeroSumType, function(self, level, menuList)
    
  local BidType = DD:UIDropDownMenu_CreateInfo()
    BidType.func = self.SetValue
    local isRollZS = CommDKP.RollRules.IsZeroSumRoll(M())
    BidType.text, BidType.arg1, BidType.checked, BidType.isNotRadio = L["STATIC"], "Static", ("Static" == M().ZeroSumBidType and not isRollZS), false
    DD:UIDropDownMenu_AddButton(BidType)
    BidType.text, BidType.arg1, BidType.checked, BidType.isNotRadio = L["MINIMUMBID"], "Minimum Bid", "Minimum Bid" == M().ZeroSumBidType, false
    DD:UIDropDownMenu_AddButton(BidType)
    BidType.text, BidType.arg1, BidType.checked, BidType.isNotRadio = L["ROLL"], "Roll", isRollZS, false
    DD:UIDropDownMenu_AddButton(BidType)
  end)

  f.DKPModesMain.ZeroSumType:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL2, -22)
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.ZeroSumType, FIELD_W)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.ZeroSumType,
    CommDKP.RollRules.IsZeroSumRoll(core.DB.modes) and L["ROLL"]
    or (core.DB.modes.ZeroSumBidType == "Minimum Bid" and L["MINIMUMBID"] or L["STATIC"]))

  -- Dropdown Menu Function
  function f.DKPModesMain.ZeroSumType:SetValue(newValue)
    -- AD-45 §3.2: Roll is stored as Static + ZeroSumRoll = true; the key is true or absent, never false.
    local isRoll = (newValue == "Roll")
    if isRoll then
      M().ZeroSumBidType = "Static"
      M().ZeroSumRoll = true
      newValue = "Static"
    else
      M().ZeroSumBidType = newValue
      M().ZeroSumRoll = nil
    end
    if newValue == "Static" then
      f.DKPModesMain.CostSelection:Hide();
      f.DKPModesMain.CostSelectionHeader:Hide();
      newValue = isRoll and L["ROLL"] or L["STATIC"]
      f.DKPModesMain.SubZeroBidding:Hide()
      f.DKPModesMain.AllowNegativeBidders:Hide()
      f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
      f.DKPModesMain.MaxBidBehaviorHeader:Hide();
      M().MaxBehavior = "Max DKP";
    else
      f.DKPModesMain.CostSelection:Show();
      f.DKPModesMain.CostSelectionHeader:Show();
      newValue = L["MINIMUMBID"]
      f.DKPModesMain.SubZeroBidding:Show()
      f.DKPModesMain.AllowNegativeBidders:Show()
      f.DKPModesMain.MaxBidBehaviorDropDown:Show();
      f.DKPModesMain.MaxBidBehaviorHeader:Show();
    end

    f.DKPModesMain.RollContainer:SetShown(isRoll)
    if f.DKPModesMain.RefreshRollNote then f.DKPModesMain.RefreshRollNote() end
    DD:UIDropDownMenu_SetText(f.DKPModesMain.ZeroSumType, newValue)
    local relayout = f.DKPModesMain.LayoutModesMain
    if relayout then relayout() end
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.ZeroSumType:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["ZEROSUMITEMCOST"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["ZEROSUMITEMCOSTTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.ZeroSumType:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.ZeroSumTypeHeader = W.CreateText(bidBody, "label", L["BIDMETHOD"], "LEFT")
  f.DKPModesMain.ZeroSumTypeHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.ZeroSumType, "TOPLEFT", 0, 3);

  if core.DB.modes.mode ~= "Zero Sum" then
    f.DKPModesMain.ZeroSumType:Hide()
    f.DKPModesMain.ZeroSumTypeHeader:Hide();
  end

  -- AD-45 §5.3 / §7.1: fixed-range caption under Zero Sum Roll when the range does not follow the balance.
  f.DKPModesMain.RollRangeNote = W.CreateText(bidBody, "caption", L["ROLLRANGEFIXEDNOTE"], "LEFT", "textMuted")
  f.DKPModesMain.RollRangeNote:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL1, -106)
  f.DKPModesMain.RollRangeNote:SetWidth(CARD_W - 6 - 2 * W.PAD)
  f.DKPModesMain.RollRangeNote:SetWordWrap(true)
  if f.DKPModesMain.RollRangeNote.SetMaxLines then f.DKPModesMain.RollRangeNote:SetMaxLines(2) end
  -- Read-only visibility refresh (never writes core.DB.modes).
  function f.DKPModesMain.RefreshRollNote()
    local R, m = CommDKP.RollRules, S:View("modes") or {}
    f.DKPModesMain.RollRangeNote:SetShown(R.IsZeroSumRoll(m) and not R.IsBalanceBased(m.rolls))
  end
  f.DKPModesMain.RefreshRollNote()

  -- Item Cost Value DROPDOWN box 
  f.DKPModesMain.ItemCostDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", costBody);
  -- Create and bind the initialization function to the dropdown menu
    DD:UIDropDownMenu_Initialize(f.DKPModesMain.ItemCostDropDown, 
    function(self, level, menuList)
      
      local CostValue = DD:UIDropDownMenu_CreateInfo()
      CostValue.func = self.SetValue
      CostValue.text, CostValue.arg1, CostValue.checked, CostValue.isNotRadio = L["INTEGER"], "Integer", "Integer" == M().costvalue, false
      DD:UIDropDownMenu_AddButton(CostValue)
      CostValue.text, CostValue.arg1, CostValue.checked, CostValue.isNotRadio = L["PERCENT"], "Percent", "Percent" == M().costvalue, false
      DD:UIDropDownMenu_AddButton(CostValue)
    end)
  
  f.DKPModesMain.ItemCostDropDown:SetPoint("TOPLEFT", costBody, "TOPLEFT", COL1, -22)
  DD:UIDropDownMenu_SetWidth(f.DKPModesMain.ItemCostDropDown, FIELD_W)
  DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, L[string.upper(core.DB.modes.costvalue)])

  -- Dropdown Menu Function
  function f.DKPModesMain.ItemCostDropDown:SetValue(arg1)
    if arg1 == "Integer" then
      M().costvalue = "Integer"
      f.DKPModesMain.SubZeroBidding:Show()
      f.DKPModesMain.SubZeroBidding:SetChecked(M().SubZeroBidding)
      if M().SubZeroBidding == true then
        f.DKPModesMain.AllowNegativeBidders:Show()
        f.DKPModesMain.AllowNegativeBidders:SetChecked(M().AllowNegativeBidders)
      end
      DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, L["INTEGER"])
    elseif arg1 == "Percent" then
      M().costvalue = "Percent"
      f.DKPModesMain.SubZeroBidding:Hide()
      f.DKPModesMain.AllowNegativeBidders:Hide()
      M().SubZeroBidding = false;
      f.DKPModesMain.SubZeroBidding:SetChecked(false)
      DD:UIDropDownMenu_SetText(f.DKPModesMain.ItemCostDropDown, L["PERCENT"])
    end

    
    DD:CloseDropDownMenus()
  end

  f.DKPModesMain.ItemCostDropDown:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["ITEMCOSTTYPES"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["ITEMCOSTTYPESTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.ItemCostDropDown:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)

  f.DKPModesMain.ItemCostHeader = W.CreateText(costBody, "label", L["ITEMCOSTTYPES"], "LEFT")
  f.DKPModesMain.ItemCostHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.ItemCostDropDown, "TOPLEFT", 0, 3);

  if core.DB.modes.mode == "Minimum Bid Values" then
    f.DKPModesMain.ItemCostDropDown:Hide();
    f.DKPModesMain.ItemCostHeader:Hide();
    core.DB.modes.costvalue = "Integer";  -- AD-47 normalize
    f.DKPModesMain.MaxBidBehaviorDropDown:Show();
    f.DKPModesMain.MaxBidBehaviorHeader:Show();
  elseif core.DB.modes.mode == "Roll Based Bidding" then
    f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
    f.DKPModesMain.MaxBidBehaviorHeader:Hide();
    core.DB.modes.MaxBehavior = "Max DKP";  -- AD-47 normalize
  elseif core.DB.modes.mode == "Static Item Values" then
    f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
    f.DKPModesMain.MaxBidBehaviorHeader:Hide();
    core.DB.modes.MaxBehavior = "Max DKP";  -- AD-47 normalize
  elseif core.DB.modes.mode == "Zero Sum" then
    f.DKPModesMain.ItemCostDropDown:Hide();
    f.DKPModesMain.ItemCostHeader:Hide();
    core.DB.modes.costvalue = "Integer";  -- AD-47 normalize
    if core.DB.modes.ZeroSumBidType == "Static" then
      f.DKPModesMain.MaxBidBehaviorDropDown:Hide();
      f.DKPModesMain.MaxBidBehaviorHeader:Hide();
      core.DB.modes.MaxBehavior = "Max DKP";  -- AD-47 normalize
    else
      f.DKPModesMain.MaxBidBehaviorDropDown:Show();
      f.DKPModesMain.MaxBidBehaviorHeader:Show();    
    end
  end

  -- Sub Zero Bidding Checkbox
  f.DKPModesMain.SubZeroBidding = W.CreateCheckbox(bidBody, nil, L["SUBZEROBIDDING"]);
  f.DKPModesMain.SubZeroBidding:SetChecked(core.DB.modes.SubZeroBidding)
  f.DKPModesMain.SubZeroBidding:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL1, -106);
  f.DKPModesMain.SubZeroBidding:SetScript("OnClick", function(self)
    if self:GetChecked() == true then
      M().SubZeroBidding = true;
      CommDKP:Print("Sub Zero Bidding |cff00ff00"..L["ENABLED"].."|r")
      f.DKPModesMain.AllowNegativeBidders:Show()
      f.DKPModesMain.AllowNegativeBidders:SetChecked(M().AllowNegativeBidders)
    else
      M().SubZeroBidding = false;
      CommDKP:Print("Sub Zero Bidding |cffff0000"..L["DISABLED"].."|r")
      M().AllowNegativeBidders = false
      f.DKPModesMain.AllowNegativeBidders:Hide()
    end
    PlaySound(808);
  end)
  f.DKPModesMain.SubZeroBidding:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["SUBZEROBIDDING"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["SUBZEROBIDDINGTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.SubZeroBidding:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)
  if core.DB.modes.costvalue == "Percent" or (core.DB.modes.mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
    f.DKPModesMain.SubZeroBidding:Hide()
  end
  
  -- Allow Bids below zero Checkbox
  f.DKPModesMain.AllowNegativeBidders = W.CreateCheckbox(bidBody, nil, L["ALLOWNEGATIVEBIDDERS"]);
  f.DKPModesMain.AllowNegativeBidders:SetChecked(core.DB.modes.AllowNegativeBidders)
  f.DKPModesMain.AllowNegativeBidders:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL2, -106);
  f.DKPModesMain.AllowNegativeBidders:SetScript("OnClick", function(self)
    if self:GetChecked() == true then
      M().AllowNegativeBidders = true;
      CommDKP:Print("Allow Negative Bidders |cff00ff00"..L["ENABLED"].."|r")
    else
      M().AllowNegativeBidders = false;
      CommDKP:Print("Allow Negative Bidders |cffff0000"..L["DISABLED"].."|r")
    end
    PlaySound(808);
  end)
  f.DKPModesMain.AllowNegativeBidders:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L["ALLOWNEGATIVEBIDDERS"], 0.25, 0.75, 0.90, 1, true);
    GameTooltip:AddLine(L["ALLOWNEGATIVEBIDTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.AllowNegativeBidders:SetScript("OnLeave", function(self)
    GameTooltip:Hide()
  end)
  if (core.DB.modes.costvalue == "Percent" or (core.DB.modes.mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")) or core.DB.modes.SubZeroBidding == false then
    f.DKPModesMain.AllowNegativeBidders:Hide()
  end

  -- AD-73 §9.1 / UX §7 (U-69.7): Main/Off Spec bidding switch, visible in every bid mode. Default ON.
  f.DKPModesMain.EnableMsOs = W.CreateCheckbox(bidBody, nil, L.MODES_MSOS_CHECK);
  f.DKPModesMain.EnableMsOs:SetChecked(CommDKP.SpecTier.Enabled(core.DB.modes))
  f.DKPModesMain.EnableMsOs:SetPoint("TOPLEFT", bidBody, "TOPLEFT", COL1, -130);
  f.DKPModesMain.EnableMsOsCap = bidBody:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.DKPModesMain.EnableMsOsCap:SetPoint("TOPRIGHT", bidBody, "TOPRIGHT", -W.PAD, -132)
  local function PaintMsOsCap(on)
    f.DKPModesMain.EnableMsOsCap:SetText(on and L.MODES_MSOS_ON or L.MODES_MSOS_OFF)
  end
  PaintMsOsCap(f.DKPModesMain.EnableMsOs:GetChecked() and true or false)
  f.DKPModesMain.EnableMsOs:SetScript("OnClick", function(self)
    local on = self:GetChecked() and true or false
    M().EnableMsOs = on
    PaintMsOsCap(on)
    if on then
      CommDKP:Print("Main/Off Spec bidding |cff00ff00"..L["ENABLED"].."|r")
    else
      CommDKP:Print("Main/Off Spec bidding |cffff0000"..L["DISABLED"].."|r")
    end
    PlaySound(808);
  end)
  f.DKPModesMain.EnableMsOs:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
    GameTooltip:SetText(L.MODES_MSOS_CHECK, 0.25, 0.75, 0.90, 1, true);
    local team = CommDKP.PRM and CommDKP.PRM:IsPRMContext(CommDKP.PRM:GetActiveContext())
    GameTooltip:AddLine(team and L.MODES_MSOS_TT_TEAM or L.MODES_MSOS_TT, 1.0, 1.0, 1.0, true);
    GameTooltip:Show();
  end)
  f.DKPModesMain.EnableMsOs:SetScript("OnLeave", function() GameTooltip:Hide() end)

  -- CDKP-098 (AD-98 §4, UX §098.9): Multiple Copies (xN) card. Under Bid Rules (under the +1 / council card in those
  -- layouts), Roll settings below it. Nothing is stored until an officer changes a control (I-98.5).
  local MULTI_H, MULTI_NOTE_H = 112, 130
  do
    local p = f.DKPModesMain
    local RR = CommDKP.RollRules
    local function view() return S:View("modes") or core.DB.modes end
    local function tooltip(o, title, text)
      o:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(title, 0.25, 0.75, 0.90, 1, true)
        GameTooltip:AddLine(text, 1.0, 1.0, 1.0, true)
        GameTooltip:Show()
      end)
      o:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end

    p.MultiCard = W.CreateCard(p, L.MULTI_CARD, CARD_W, MULTI_H)
    p.MultiCard:SetPoint("TOPLEFT", p.BidCard, "BOTTOMLEFT", 0, -W.GUT)
    local body = p.MultiCard.Body

    -- A staged selector. `prefix` .. upper(value) is the label key; only a real change is written.
    local function selector(key, x, values, prefix, read, title, tipTitle, tip)
      local dd = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", body)
      local function textFor(v) return L[prefix .. string.upper(v)] end
      DD:UIDropDownMenu_Initialize(dd, function(self)
        local info = DD:UIDropDownMenu_CreateInfo()
        info.func = self.SetValue
        for _, v in ipairs(values) do
          info.text, info.arg1, info.checked, info.isNotRadio = textFor(v), v, v == read(view()), false
          DD:UIDropDownMenu_AddButton(info)
        end
      end)
      dd:SetPoint("TOPLEFT", body, "TOPLEFT", x, -22)
      DD:UIDropDownMenu_SetWidth(dd, FIELD_W)
      function dd:SetValue(v)
        if v ~= read(view()) then
          M()[key] = v
          S:Changed("looting")
        end
        DD:UIDropDownMenu_SetText(dd, textFor(read(view())))
        DD:CloseDropDownMenus()
      end
      tooltip(dd, tipTitle, tip)
      dd.Header = W.CreateText(body, "label", title, "LEFT")
      dd.Header:SetPoint("BOTTOMLEFT", dd, "TOPLEFT", 0, 3)
      -- A control that does not apply stays visible, disabled, with the stored value.
      function dd.Paint(m, on)
        DD:UIDropDownMenu_SetText(dd, textFor(read(m)))
        if on then DD:UIDropDownMenu_EnableDropDown(dd) else DD:UIDropDownMenu_DisableDropDown(dd) end
        dd.Header:SetAlpha(on and 1 or 0.5)
      end
      return dd
    end

    p.MultiPriceDropDown = selector("MultiPrice", COL1, { "lowest", "losing", "next", "own" }, "MULTI_PRICE_",
      RR.MultiPrice, L.MULTI_SET_PRICE, L.MULTI_SET_PRICE_TT_TITLE, L.MULTI_SET_PRICE_TT)
    p.MultiTierDropDown = selector("MultiTier", COL2, { "tier", "shared" }, "MULTI_TIER_",
      RR.MultiTier, L.MULTI_SET_TIER, L.MULTI_SET_TIER, L.MULTI_SET_TIER_TT)

    p.MultiDupCheck = W.CreateCheckbox(body, nil, L.MULTI_SET_DUP)
    p.MultiDupCheck:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -58)
    tooltip(p.MultiDupCheck, L.MULTI_SET_DUP_TT_TITLE, L.MULTI_SET_DUP_TT)
    p.MultiDupCheck:SetScript("OnClick", function(self)
      M().MultiDup = self:GetChecked() and true or false
      S:Changed("looting")
      PlaySound(808)
    end)

    p.MultiNote = W.CreateText(body, "caption", "", "LEFT", "textMuted")
    p.MultiNote:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -82)
    p.MultiNote:SetWidth(CARD_W - 6 - 2 * W.PAD)

    -- Read-only repaint; returns the card height (taller while a note shows).
    function p.PaintMultiCard()
      local m = view()
      local priced = m.mode == "Minimum Bid Values" or (m.mode == "Zero Sum" and m.ZeroSumBidType == "Minimum Bid")
      local msos = CommDKP.SpecTier.Enabled(m)
      local note
      if RR.IsNonDKP(m) then
        priced, note = false, L.MULTI_NOTE_NODKP
      elseif not priced then
        note = L.MULTI_NOTE_TODAY
      elseif not msos then
        note = L.MULTI_NOTE_NEEDS_MSOS
      end
      p.MultiPriceDropDown.Paint(m, priced)
      p.MultiTierDropDown.Paint(m, priced and msos)
      p.MultiDupCheck:SetChecked(RR.MultiDup(m))
      p.MultiNote:SetText(note or "")
      p.MultiNote:SetShown(note ~= nil)
      local h = note and MULTI_NOTE_H or MULTI_H
      p.MultiCard:SetHeight(h)
      return h
    end
  end

  ---
  -- Roll Container
  ---

    f.DKPModesMain.RollContainer = W.CreateCard(f.DKPModesMain, L["ROLLSETTINGS"], CARD_W, 115);
    f.DKPModesMain.RollContainer:SetPoint("TOPLEFT", f.DKPModesMain.MultiCard, "BOTTOMLEFT", 0, -8)
    local rollBody = f.DKPModesMain.RollContainer.Body
    f.DKPModesMain.RollContainer:Hide();
    if CommDKP.RollRules.IsRollCapture(core.DB.modes) then
      f.DKPModesMain.RollContainer:Show()
    end

    ---
    -- Roll Container Header
    ---
      -- (the legacy large L["ROLLSETTINGS"] heading is now the card title; .Header is the card's header band)

    ---
    -- Roll bidding mode dropdown
    ---

      if core.DB.modes.RollMode == nil then  -- AD-47 normalize
        core.DB.modes.RollMode = "Default"  -- AD-47 normalize
      end

      f.DKPModesMain.RollContainer.RollBiddingModeDropdown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", rollBody);

      DD:UIDropDownMenu_Initialize(
        f.DKPModesMain.RollContainer.RollBiddingModeDropdown,
          function(self, level, menuList)
            
            local _rollMode = DD:UIDropDownMenu_CreateInfo()
            _rollMode.func = self.SetValue
            _rollMode.text = "Default"
            _rollMode.arg1 = "Default"
            _rollMode.checked = ("Default" == M().RollMode)
            _rollMode.isNotRadio = false
            DD:UIDropDownMenu_AddButton(_rollMode)
            _rollMode.text = "Ni Karma"
            _rollMode.arg1 = "Ni Karma"
            _rollMode.checked = ("Ni Karma" == M().RollMode)
            _rollMode.isNotRadio = false
            DD:UIDropDownMenu_AddButton(_rollMode)
          end
      )
    
      f.DKPModesMain.RollContainer.RollBiddingModeDropdown:SetPoint("TOPLEFT", rollBody, "TOPLEFT", COL1, -22)
      DD:UIDropDownMenu_SetWidth(f.DKPModesMain.RollContainer.RollBiddingModeDropdown, FIELD_W)
      DD:UIDropDownMenu_SetText(f.DKPModesMain.RollContainer.RollBiddingModeDropdown, core.DB.modes.RollMode)

      -- Dropdown Menu Function
      function f.DKPModesMain.RollContainer.RollBiddingModeDropdown:SetValue(arg1)
        if arg1 == "Default" then
          M().RollMode = "Default"
          f.DKPModesMain.RollContainer.UsePerc:Show()
          f.DKPModesMain.RollContainer.UsePerc.text:Show()
          f.DKPModesMain.RollContainer.AddMax:Show()
          f.DKPModesMain.RollContainer.AddMax.Header:Show()
          f.DKPModesMain.RollContainer.maxKarma:Hide()
          f.DKPModesMain.RollContainer.maxKarma.Header:Hide()
        elseif arg1 == "Ni Karma" then
          M().RollMode = "Ni Karma"
          f.DKPModesMain.RollContainer.UsePerc:Hide()
          f.DKPModesMain.RollContainer.UsePerc.text:Hide()
          f.DKPModesMain.RollContainer.AddMax:Hide()
          f.DKPModesMain.RollContainer.AddMax.Header:Hide()
          f.DKPModesMain.RollContainer.maxKarma:Show()
          f.DKPModesMain.RollContainer.maxKarma.Header:Show()
        end
        DD:UIDropDownMenu_SetText(f.DKPModesMain.RollContainer.RollBiddingModeDropdown, M().RollMode);
        DD:CloseDropDownMenus()
      end

      f.DKPModesMain.RollContainer.RollBiddingModeDropdown:SetScript(
        "OnEnter", 
          function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
            GameTooltip:SetText(L["ROLLSUBMODE"], 0.25, 0.75, 0.90, 1, true);
            GameTooltip:AddLine(L["ROLLSUBMODETTDESC"], 1.0, 1.0, 1.0, true);
            GameTooltip:Show();
          end
        )
      f.DKPModesMain.RollContainer.RollBiddingModeDropdown:SetScript(
        "OnLeave",
          function(self)
            GameTooltip:Hide()
          end)

    ---
    -- Roll settings sub mode header
    ---

      f.DKPModesMain.RollContainer.SubModeHeader = W.CreateText(rollBody, "label", "Roll sub mode", "LEFT")
      f.DKPModesMain.RollContainer.SubModeHeader:SetPoint("BOTTOMLEFT", f.DKPModesMain.RollContainer.RollBiddingModeDropdown, "TOPLEFT", 0, 3);

    ---
    -- Default roll sub section
    ---    

    ---
    -- Min Roll Editbox
    ---
      f.DKPModesMain.RollContainer.rollMin = CreateFrame("EditBox", nil, rollBody, "BackdropTemplate")

      
      f.DKPModesMain.RollContainer.rollMin:SetAutoFocus(false)
      f.DKPModesMain.RollContainer.rollMin:SetMultiLine(false)
      f.DKPModesMain.RollContainer.rollMin:SetPoint("TOPLEFT", rollBody, "TOPLEFT", COL2, -22)
      f.DKPModesMain.RollContainer.rollMin:SetSize(60, W.H)
      f.DKPModesMain.RollContainer.rollMin:SetMaxLetters(6)
f.DKPModesMain.RollContainer.rollMin:SetText(core.DB.modes.rolls.min)
f.DKPModesMain.RollContainer.rollMin.cdkpPainted = f.DKPModesMain.RollContainer.rollMin:GetText()
      f.DKPModesMain.RollContainer.rollMin:SetScript(
        "OnEscapePressed", 
          function(self)    -- clears focus on esc
            M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
            M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
            M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()
            self:ClearFocus()
          end
        )
      f.DKPModesMain.RollContainer.rollMin:SetScript(
        "OnTabPressed", 
          function(self)    -- clears focus on esc
            M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
            M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
            M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()
            f.DKPModesMain.RollContainer.rollMax:SetFocus()
          end
        )
      f.DKPModesMain.RollContainer.rollMin:SetScript(
        "OnEnterPressed", 
          function(self)    -- clears focus on esc
            M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
            M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
            M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()  
            self:ClearFocus()
          end
        )
      f.DKPModesMain.RollContainer.rollMin:SetScript(
        "OnEnter", 
          function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
            GameTooltip:SetText(L["MINIMUMROLL"], 0.25, 0.75, 0.90, 1, true);
            GameTooltip:AddLine(L["MINIMUMROLLTTDESC"], 1.0, 1.0, 1.0, true);
            GameTooltip:Show();
          end
        )
      f.DKPModesMain.RollContainer.rollMin:SetScript(
        "OnLeave",
          function(self)
            GameTooltip:Hide()
          end
        )
      W.StyleEditBox(f.DKPModesMain.RollContainer.rollMin, { numeric = true })

    ---
    -- Min Roll Header
    ---
      f.DKPModesMain.RollContainer.rollMin.Header = W.CreateText(f.DKPModesMain.RollContainer.rollMin, "label", L["MIN"], "LEFT")
      f.DKPModesMain.RollContainer.rollMin.Header:SetPoint("BOTTOMLEFT", f.DKPModesMain.RollContainer.rollMin, "TOPLEFT", 0, 3);

        -- Dash Between Rolls (§12.4.4: a textMuted en dash)
        f.DKPModesMain.RollContainer.dash = W.CreateText(rollBody, "body", "\226\128\147", "CENTER", "textMuted")
        f.DKPModesMain.RollContainer.dash:SetPoint("LEFT", f.DKPModesMain.RollContainer.rollMin, "RIGHT", 18, 0);

        -- Max Roll Editbox
      f.DKPModesMain.RollContainer.rollMax = CreateFrame("EditBox", nil, rollBody, "BackdropTemplate")
        f.DKPModesMain.RollContainer.rollMax:SetAutoFocus(false)
        f.DKPModesMain.RollContainer.rollMax:SetMultiLine(false)
        f.DKPModesMain.RollContainer.rollMax:SetPoint("LEFT", f.DKPModesMain.RollContainer.rollMin, "RIGHT", 40, 0)
        f.DKPModesMain.RollContainer.rollMax:SetSize(60, W.H)
        f.DKPModesMain.RollContainer.rollMax:SetMaxLetters(6)
f.DKPModesMain.RollContainer.rollMax:SetText(core.DB.modes.rolls.max)
f.DKPModesMain.RollContainer.rollMax.cdkpPainted = f.DKPModesMain.RollContainer.rollMax:GetText()
        f.DKPModesMain.RollContainer.rollMax:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
          M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()  
          self:ClearFocus()
        end)
        f.DKPModesMain.RollContainer.rollMax:SetScript("OnTabPressed", function(self)    -- clears focus on esc
            M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()  
          f.DKPModesMain.RollContainer.AddMax:SetFocus()
        end)
        f.DKPModesMain.RollContainer.rollMax:SetScript("OnEnterPressed", function(self)    -- clears focus on esc
          M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()  
          self:ClearFocus()
        end)
        f.DKPModesMain.RollContainer.rollMax:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
        GameTooltip:SetText(L["MAXIMUMROLL"], 0.25, 0.75, 0.90, 1, true);
        GameTooltip:AddLine(L["MAXIMUMROLLTTDESC"], 1.0, 1.0, 1.0, true);
        GameTooltip:AddLine(L["MAXIMUMROLLTTWARN"], 1.0, 0, 0, true);
        GameTooltip:Show();
      end)
        f.DKPModesMain.RollContainer.rollMax:SetScript("OnLeave", function(self)
          GameTooltip:Hide()
        end)
        W.StyleEditBox(f.DKPModesMain.RollContainer.rollMax, { numeric = true })

        -- Max Roll Header
        f.DKPModesMain.RollContainer.rollMax.Header = W.CreateText(f.DKPModesMain.RollContainer.rollMax, "label", L["MAX"], "LEFT")
        f.DKPModesMain.RollContainer.rollMax.Header:SetPoint("BOTTOMLEFT", f.DKPModesMain.RollContainer.rollMax, "TOPLEFT", 0, 3);

        f.DKPModesMain.RollContainer.rollMin.perc = W.CreateText(f.DKPModesMain.RollContainer.rollMin, "caption", "%", "LEFT", "textMuted")
        f.DKPModesMain.RollContainer.rollMin.perc:SetPoint("LEFT", f.DKPModesMain.RollContainer.rollMin, "RIGHT", 3, 0);
        f.DKPModesMain.RollContainer.rollMin.perc:SetShown(core.DB.modes.rolls.UsePerc);

        f.DKPModesMain.RollContainer.rollMax.perc = W.CreateText(f.DKPModesMain.RollContainer.rollMax, "caption", "%", "LEFT", "textMuted")
        f.DKPModesMain.RollContainer.rollMax.perc:SetPoint("LEFT", f.DKPModesMain.RollContainer.rollMax, "RIGHT", 3, 0);
        f.DKPModesMain.RollContainer.rollMax.perc:SetShown(core.DB.modes.rolls.UsePerc);

          -- Percent Rolls Checkbox

        f.DKPModesMain.RollContainer.UsePerc = W.CreateCheckbox(rollBody, nil, L["USEPERCENTAGE"]);
        f.DKPModesMain.RollContainer.UsePerc:SetChecked(core.DB.modes.rolls.UsePerc)
        f.DKPModesMain.RollContainer.UsePerc:SetPoint("TOPLEFT", rollBody, "TOPLEFT", COL1, -60);
        f.DKPModesMain.RollContainer.UsePerc:SetScript("OnClick", function(self)
        M().rolls.UsePerc = self:GetChecked();
        f.DKPModesMain.RollContainer.rollMin.perc:SetShown(self:GetChecked())
        f.DKPModesMain.RollContainer.rollMax.perc:SetShown(self:GetChecked())
        if f.DKPModesMain.RollContainer.rollMax:GetNumber() == 0 then
          f.DKPModesMain.RollContainer.rollMax:SetNumber(100)
          M().rolls.max = 100
          f.DKPModesMain.RollContainer.rollMax.cdkpPainted = f.DKPModesMain.RollContainer.rollMax:GetText()
          f.DKPModesMain.RollContainer.rollMax.cdkpTyped = nil
        end
        PlaySound(808);
      end)
      f.DKPModesMain.RollContainer.UsePerc:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT");
        GameTooltip:SetText(L["USEPERCFORROLLS"], 0.25, 0.75, 0.90, 1, true);
        GameTooltip:AddLine(L["USEPERCROLLSTTDESC"], 1.0, 1.0, 1.0, true);
        GameTooltip:AddLine(L["USEPERCROLLSTTWARN"], 1.0, 0, 0, true);
        GameTooltip:Show();
      end)
      f.DKPModesMain.RollContainer.UsePerc:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
      end)

        -- Add to Max Editbox
      f.DKPModesMain.RollContainer.AddMax = CreateFrame("EditBox", nil, rollBody, "BackdropTemplate")
     
        f.DKPModesMain.RollContainer.AddMax:SetAutoFocus(false)
        f.DKPModesMain.RollContainer.AddMax:SetMultiLine(false)
        f.DKPModesMain.RollContainer.AddMax:SetPoint("TOPLEFT", f.DKPModesMain.RollContainer.rollMax, "BOTTOMLEFT", 0, -12)
        f.DKPModesMain.RollContainer.AddMax:SetSize(60, W.H)
        f.DKPModesMain.RollContainer.AddMax:SetMaxLetters(6)
f.DKPModesMain.RollContainer.AddMax:SetText(core.DB.modes.rolls.AddToMax)
f.DKPModesMain.RollContainer.AddMax.cdkpPainted = f.DKPModesMain.RollContainer.AddMax:GetText()
        f.DKPModesMain.RollContainer.AddMax:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
          M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()
            self:ClearFocus()
        end)
        f.DKPModesMain.RollContainer.AddMax:SetScript("OnTabPressed", function(self)    -- clears focus on esc
          M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()
            f.DKPModesMain.RollContainer.rollMin:SetFocus()
        end)
        f.DKPModesMain.RollContainer.AddMax:SetScript("OnEnterPressed", function(self)    -- clears focus on esc
          M().rolls.min = f.DKPModesMain.RollContainer.rollMin:GetNumber()
        M().rolls.max = f.DKPModesMain.RollContainer.rollMax:GetNumber()  
        M().rolls.AddToMax = f.DKPModesMain.RollContainer.AddMax:GetNumber()
            self:ClearFocus()
        end)
        f.DKPModesMain.RollContainer.AddMax:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
        GameTooltip:SetText(L["ADDTOMAXROLL"], 0.25, 0.75, 0.90, 1, true);
        GameTooltip:AddLine(L["ADDTOMAXROLLTTDESC"], 1.0, 1.0, 1.0, true);
        GameTooltip:AddLine(L["ADDTOMAXROLLTTWARN"], 1.0, 0, 0, true);
        GameTooltip:Show();
      end)
        f.DKPModesMain.RollContainer.AddMax:SetScript("OnLeave", function(self)
          GameTooltip:Hide()
        end)
        W.StyleEditBox(f.DKPModesMain.RollContainer.AddMax, { numeric = true })

        -- Add to Max Header (label left of its field)
        f.DKPModesMain.RollContainer.AddMax.Header = W.CreateText(rollBody, "label", L["ADDTOMAXROLL"], "RIGHT")
        f.DKPModesMain.RollContainer.AddMax.Header:SetPoint("RIGHT", f.DKPModesMain.RollContainer.AddMax, "LEFT", -6, 0);
        
      -- hide default roll extra options if Ni Karma is selected
      if core.DB.modes.RollMode == "Ni Karma" then
        f.DKPModesMain.RollContainer.UsePerc:Hide()
        f.DKPModesMain.RollContainer.UsePerc.text:Hide()
        f.DKPModesMain.RollContainer.AddMax:Hide()
        f.DKPModesMain.RollContainer.AddMax.Header:Hide()
      end

      --------------

      ---
      -- Ni Karma sub section
      ---

      ---
      -- Max Karma
      ---

        f.DKPModesMain.RollContainer.maxKarma = CreateFrame("EditBox", nil, rollBody, "BackdropTemplate")
        f.DKPModesMain.RollContainer.maxKarma:SetAutoFocus(false)
        f.DKPModesMain.RollContainer.maxKarma:SetMultiLine(false)
        f.DKPModesMain.RollContainer.maxKarma:SetPoint("TOPLEFT", f.DKPModesMain.RollContainer.rollMax, "BOTTOMLEFT", 0, -12)
        f.DKPModesMain.RollContainer.maxKarma:SetSize(60, W.H)
        f.DKPModesMain.RollContainer.maxKarma:SetMaxLetters(6)
if core.DB.modes.rolls.maxKarma == nil then
          f.DKPModesMain.RollContainer.maxKarma:SetText("")
        else
          f.DKPModesMain.RollContainer.maxKarma:SetText(core.DB.modes.rolls.maxKarma)
        end
        f.DKPModesMain.RollContainer.maxKarma.cdkpPainted = f.DKPModesMain.RollContainer.maxKarma:GetText()

        
        f.DKPModesMain.RollContainer.maxKarma:SetScript(
          "OnEscapePressed", 
            function(self)    -- clears focus on esc
              M().rolls.maxKarma = f.DKPModesMain.RollContainer.maxKarma:GetNumber()
              self:ClearFocus()
            end
          )
        f.DKPModesMain.RollContainer.maxKarma:SetScript(
          "OnTabPressed", 
            function(self)    -- clears focus on esc
              M().rolls.maxKarma = f.DKPModesMain.RollContainer.maxKarma:GetNumber()
              self:ClearFocus()
            end
          )
        f.DKPModesMain.RollContainer.maxKarma:SetScript(
          "OnEnterPressed", 
            function(self)    -- clears focus on esc
              M().rolls.maxKarma = f.DKPModesMain.RollContainer.maxKarma:GetNumber()
              self:ClearFocus()
            end
          )
        f.DKPModesMain.RollContainer.maxKarma:SetScript(
          "OnEnter", 
            function(self)
              GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
              GameTooltip:SetText(L["MINIMUMROLL"], 0.25, 0.75, 0.90, 1, true);
              GameTooltip:AddLine(L["MINIMUMROLLTTDESC"], 1.0, 1.0, 1.0, true);
              GameTooltip:Show();
            end
          )
        f.DKPModesMain.RollContainer.maxKarma:SetScript(
          "OnLeave",
            function(self)
              GameTooltip:Hide()
            end
          )
        W.StyleEditBox(f.DKPModesMain.RollContainer.maxKarma, { numeric = true })

        -- max karma header (label left of its field)
        f.DKPModesMain.RollContainer.maxKarma.Header = W.CreateText(rollBody, "label", "Max Karma to add", "RIGHT")
        f.DKPModesMain.RollContainer.maxKarma.Header:SetPoint("RIGHT", f.DKPModesMain.RollContainer.maxKarma, "LEFT", -6, 0);

      if core.DB.modes.RollMode == "Default" then
        f.DKPModesMain.RollContainer.maxKarma:Hide()
        f.DKPModesMain.RollContainer.maxKarma.Header:Hide()
      end


  -- Broadcast DKP Modes Button
  -- AD-47 §5.2/§4.5: normal tone, 136 wide, BOTTOMLEFT of the content area (Save/Discard take the right side).
  -- ONE button and ONE handler on BOTH tabs. Clickable while edits are pending: asks Save and Broadcast / Cancel (AD-69 §4).
  f.DKPModesMain.BroadcastSettings = self:CreateButton("BOTTOMLEFT", f.Content, "BOTTOMLEFT", 0, 0, L["BROADCASTSETTINGS"]);
  f.DKPModesMain.BroadcastSettings:SetSize(136, W.H)
  W.StyleButton(f.DKPModesMain.BroadcastSettings, "normal")
  f.DKPModesMain.BroadcastSettings:Show()
  f.DKPModesMain.BroadcastSettings:SetScript("OnClick", function()
    StaticPopupDialogs["SEND_MODES"] = SD.BroadcastDialog("looting", L["AREYOUSUREBROADCAST"],
      { CommDKPDKPModes = true, CommDKPMinBid = true, CommDKPMaxBid = true }, function()
      local temptable1 = {}
      table.insert(temptable1, core.DB.modes)
      table.insert(temptable1, core.DB.DKPBonus)
      table.insert(temptable1, core.DB.raiders)
      CommDKP.Sync:SendData("CommDKPDKPModes", temptable1)
      CommDKP.Sync:SendData("CommDKPMinBid", CommDKP:BuildBidBroadcastData("min"))   -- AD-36.1.1 (BR-28.1, CM-01)
      CommDKP.Sync:SendData("CommDKPMaxBid", CommDKP:BuildBidBroadcastData("max"))
      CommDKP:Print(L["DKPMODESENTCONF"])
    end)
    if StaticPopupDialogs["SEND_MODES"] then   -- AD-69 §4: nil = refused or invalid (reason already shown)
      StaticPopup_Show ("SEND_MODES")
    end
  end);
  f.DKPModesMain.BroadcastSettings:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(L["BROADCASTSETTINGS"], 0.25, 0.75, 0.90, 1, true)
    GameTooltip:AddLine(L["BROADCASTSETTTDESC"], 1.0, 1.0, 1.0, true);
    GameTooltip:Show()
  end)
  f.DKPModesMain.BroadcastSettings:SetScript("OnLeave", function()
    GameTooltip:Hide()
  end)

  -- CDKP-081 (AD-84 §9.1, UX §3/§4): MS > OS +1 Rules card, team strip and hidden-values strip. Built hidden.
  do
    local p = f.DKPModesMain
    p.P1Card = W.CreateCard(p, L.MODES_PLUS1_CARD, CARD_W, 150)
    p.P1Card:SetPoint("TOPLEFT", p.ModeCard, "BOTTOMLEFT", 0, -W.GUT)
    p.P1Card:Hide()
    local body = p.P1Card.Body
    -- Track checkbox: written on click only (read-time default false; AD-73 RF-3: no build-time write).
    p.Plus1Track = W.CreateCheckbox(body, nil, L.MODES_PLUS1_TRACK)
    p.Plus1Track:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -8)
    p.Plus1TrackCap = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.Plus1TrackCap:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, -10)
    p.Plus1Note = W.CreateCaption(body, nil, 2)
    p.Plus1Note:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -32)
    p.Plus1Note:SetWidth(CARD_W - 6 - 2 * W.PAD)
    function p.PaintPlus1Caps()
      local on = (S:View("modes") or {}).Plus1TrackOS == true
      p.Plus1TrackCap:SetText(on and L.MODES_PLUS1_TRACK_ON or L.MODES_PLUS1_TRACK_DEF)
      p.Plus1Note:SetText(on and ((L.MODES_PLUS1_ON_1 or "") .. " " .. (L.MODES_PLUS1_ON_2 or ""))
        or ((L.MODES_PLUS1_OFF_1 or "") .. " " .. (L.MODES_PLUS1_OFF_2 or "")))
    end
    p.Plus1Track:SetScript("OnClick", function(self)
      local on = self:GetChecked() and true or false
      M().Plus1TrackOS = on
      p.PaintPlus1Caps()
      S:Changed("looting")
      PlaySound(808)
    end)
    p.Plus1Track:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetText(L.MODES_PLUS1_TRACK, 0.25, 0.75, 0.90, 1, true)
      GameTooltip:AddLine((L.MODES_PLUS1_OFF_1 or "") .. " " .. (L.MODES_PLUS1_OFF_2 or ""), 1, 1, 1, true)
      GameTooltip:Show()
    end)
    p.Plus1Track:SetScript("OnLeave", function() GameTooltip:Hide() end)
    p.Plus1RuleLabel = W.CreateText(body, "label", L.MODES_PLUS1_RULELINE_LABEL, "LEFT")
    p.Plus1RuleLabel:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -66)
    p.Plus1Rule = W.CreateReadOnlyTextBox(body, 432, 22)
    p.Plus1Rule:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -80)
    p.Plus1Rule:SetText(L.PLUS1_RULELINE)
    p.TeamNote = W.CreateText(body, "caption", "", "LEFT", "textMuted")
    p.TeamNote:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -112)
    -- Mode card team strip (Δ-81.1): Guild "+1 counts: <team>"; Community "Team: <name>"
    p.TeamStrip = W.CreateTeamStrip(p.ModeCard.Body, FIELD_W, "")
    p.TeamStrip:SetHeight(22)
    p.TeamStrip:Hide()
    -- Hidden-values strip (O-81.10)
    p.HiddenStrip = CreateFrame("Frame", nil, p)
    p.HiddenStrip:SetSize(CARD_W, 34)
    p.HiddenStrip.Text = W.CreateCaption(p.HiddenStrip, nil, 2)
    p.HiddenStrip.Text:SetPoint("TOPLEFT", p.HiddenStrip, "TOPLEFT", COL1, -2)
    p.HiddenStrip.Text:SetWidth(CARD_W - 2 * COL1)
    p.HiddenStrip.Text:SetText((L.MODES_PLUS1_HIDDEN_1 or "") .. " " .. (L.MODES_PLUS1_HIDDEN_2 or ""))
    p.HiddenStrip:Hide()
  end

  -- CDKP-084 (AD-86 §2.4): Loot Council Rules card. Built hidden; settings are written on user input only.
  do
    local p = f.DKPModesMain
    local function method() return CommDKP.RollRules.LCTiebreakMethod(S:View("modes")) end
    local function methodText(v) return v == "player" and (L.LC_TB_PLAYER or "Players /roll") or (L.LC_TB_AUTO or "Auto roll") end
    p.LCCard = W.CreateCard(p, L.LC_CARD or "Loot Council", CARD_W, 162)
    p.LCCard:SetPoint("TOPLEFT", p.ModeCard, "BOTTOMLEFT", 0, -W.GUT)
    p.LCCard:Hide()
    local body = p.LCCard.Body
    local function line(y, text)
      local fs = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
      fs:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, y)
      fs:SetJustifyH("LEFT")
      fs:SetText(text)
      return fs
    end
    p.LCTiebreak = W.CreateCheckbox(body, nil, L.LC_TIEBREAK or "Enable tiebreak roll")
    p.LCTiebreak:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -6)
    p.LCTiebreakCap = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    p.LCTiebreakCap:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, -8)
    p.LCTiebreakCap:SetText(L.MODES_PLUS1_TRACK_DEF or "Default: Off")
    p.LCTiebreakOff = line(-30, L.LC_TIEBREAK_OFF or "Off: Council settles ties.")
    p.LCTiebreakOn = line(-43, L.LC_TIEBREAK_ON or "On: Master Looter gets a Roll button.")
    p.LCMethodLabel = W.CreateText(body, "label", L.LC_TB_METHOD or "Tiebreak method", "LEFT")
    p.LCMethodLabel:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -65)
    p.LCMethodDropDown = DD:Create_UIDropDownMenu("CommDKPModeSelectDropDown", body)
    DD:UIDropDownMenu_Initialize(p.LCMethodDropDown, function(self)
      local info = DD:UIDropDownMenu_CreateInfo()
      info.func = self.SetValue
      for _, v in ipairs({ "auto", "player" }) do
        info.text, info.arg1, info.checked, info.isNotRadio = methodText(v), v, v == method(), false
        DD:UIDropDownMenu_AddButton(info)
      end
    end)
    p.LCMethodDropDown:SetPoint("TOPLEFT", body, "TOPLEFT", COL2, -60)
    DD:UIDropDownMenu_SetWidth(p.LCMethodDropDown, FIELD_W)
    function p.PaintLCRules()
      local on = CommDKP.RollRules.LCTiebreak(S:View("modes"))
      p.LCTiebreak:SetChecked(on)
      DD:UIDropDownMenu_SetText(p.LCMethodDropDown, methodText(method()))
      if on then
        DD:UIDropDownMenu_EnableDropDown(p.LCMethodDropDown)
      else
        DD:UIDropDownMenu_DisableDropDown(p.LCMethodDropDown)
      end
    end
    function p.LCMethodDropDown:SetValue(v)
      if v ~= method() then
        M().LCTiebreakMethod = v
        S:Changed("looting")
      end
      p.PaintLCRules()
      DD:CloseDropDownMenus()
    end
    p.LCTiebreak:SetScript("OnClick", function(self)
      M().LCTiebreak = self:GetChecked() and true or false
      p.PaintLCRules()
      S:Changed("looting")
      PlaySound(808)
    end)
    local rule = body:CreateTexture(nil, "ARTWORK")
    rule:SetColorTexture(0.24, 0.19, 0.14, 1)
    rule:SetHeight(1)
    rule:SetPoint("TOPLEFT", body, "TOPLEFT", COL1, -90)
    rule:SetPoint("TOPRIGHT", body, "TOPRIGHT", -W.PAD, -90)
    p.LCMembersNote = line(-98, L.LC_MEMBERS_NOTE or "Council: Leaders, Officers and promoted members.")
    p.LCManageNote = line(-112, L.LC_MANAGE_NOTE or "Promote or demote in Team > Manage Team.")
  end

  -- Pane height = the visible card stack (Mode card fitted to its caption + Cost + Bid + Multiple Copies, + Roll when shown,
  -- with 8 px gaps); the region's rail covers any overflow. Recomputed on build, OnShow and every mode switch.
  -- AD-21.2 (BR-14.1): the Mode card follows its caption's rendered height; the relative card chain
  -- (Cost -> Mode BOTTOMLEFT -8, Bid -> Cost, Roll -> Bid) moves with it, and the pane height is the visible stack.
  local MODE_MIN_H, MODE_CHROME_H, COST_H, BID_H, ROLL_H = 130, 90, 131, 185, 115   -- 90 = 77 caption top + 10 pad + 3 inset
  -- CDKP-081 (AD-84 §9.1): MS > OS +1 geometry. The Rules card replaces the Cost card; the Bid card is trimmed (Δ-81.2).
  local P1_RULES_H, P1_BID_H, P1_HIDDEN_H, P1_STRIP_H = 150, 104, 34, 28
  local LC_RULES_H = 162
  local P1_HIDE = { "MaxBidBehaviorDropDown", "MaxBidBehaviorHeader", "AntiSnipe", "ZeroSumType", "ZeroSumTypeHeader",
    "RollRangeNote", "SubZeroBidding", "AllowNegativeBidders" }
  local function NonDKPKind() return CommDKP.RollRules.NonDKPKind(S:View("modes") or core.DB.modes) end
  local function Plus1TeamText()
    local PRM = CommDKP.PRM
    local team = PRM and PRM:IsPRMContext(PRM:GetActiveContext())
    local P1 = CommDKP.PlusOne
    local name = P1 and P1.TeamName and P1.TeamName(P1.TeamKey()) or ""
    local fmt = team and (L.PLUS1_TEAMSTRIP_TEAM or "Team: %s") or (L.PLUS1_TEAMSTRIP_GUILD or "+1 counts: %s")
    return fmt:format(name), name
  end
  -- These show / hide / re-anchor the non-DKP blocks (MS > OS +1, Loot Council). They never write M().
  local function ApplyPlusOneBlocks(p)
    for _, k in ipairs(P1_HIDE) do if p[k] then p[k]:Hide() end end
    p.CostCard:Hide()
    p.P1Card:Show()
    p.HiddenStrip.Text:SetText((L.MODES_PLUS1_HIDDEN_1 or "") .. " " .. (L.MODES_PLUS1_HIDDEN_2 or ""))
    p.MultiCard:ClearAllPoints(); p.MultiCard:SetPoint("TOPLEFT", p.P1Card, "BOTTOMLEFT", 0, -W.GUT)
    p.BidCard:ClearAllPoints(); p.BidCard:SetPoint("TOPLEFT", p.MultiCard, "BOTTOMLEFT", 0, -W.GUT)
    p.BidCard:SetHeight(P1_BID_H)
    p.ChannelsDropDown:ClearAllPoints(); p.ChannelsDropDown:SetPoint("TOPLEFT", p.BidCard.Body, "TOPLEFT", COL1, -22)
    p.EnableMsOs:ClearAllPoints(); p.EnableMsOs:SetPoint("TOPLEFT", p.BidCard.Body, "TOPLEFT", COL1, -60)
    p.EnableMsOsCap:ClearAllPoints(); p.EnableMsOsCap:SetPoint("TOPRIGHT", p.BidCard.Body, "TOPRIGHT", -W.PAD, -62)
    p.EnableMsOs:SetChecked(true); p.EnableMsOs:Disable()          -- locked ON here (display only; saved value kept)
    p.EnableMsOsCap:SetText(L.MODES_MSOS_LOCKED)
    p.RollContainer:Hide()
    p.HiddenStrip:ClearAllPoints(); p.HiddenStrip:SetPoint("TOPLEFT", p.BidCard, "BOTTOMLEFT", 0, -W.GUT)
    p.HiddenStrip:Show()
    p.Plus1Track:SetChecked((S:View("modes") or {}).Plus1TrackOS == true)
    p.PaintPlus1Caps()
    local txt, name = Plus1TeamText()
    p.TeamStrip.Text:SetText(txt)
    p.TeamNote:SetText((L.MODES_PLUS1_TEAMNOTE or "%s"):format(name))
    p.TeamStrip:Show()
  end
  local function RestoreDKPLayout(p)
    p.P1Card:Hide(); p.LCCard:Hide(); p.HiddenStrip:Hide(); p.TeamStrip:Hide()
    p.CostCard:Show()
    p.BidCard:Show()
    p.BidCard:ClearAllPoints(); p.BidCard:SetPoint("TOPLEFT", p.CostCard, "BOTTOMLEFT", 0, -W.GUT)
    p.BidCard:SetHeight(BID_H)
    p.MultiCard:ClearAllPoints(); p.MultiCard:SetPoint("TOPLEFT", p.BidCard, "BOTTOMLEFT", 0, -W.GUT)
    p.ChannelsDropDown:ClearAllPoints(); p.ChannelsDropDown:SetPoint("TOPLEFT", p.BidCard.Body, "TOPLEFT", COL1, -70)
    p.EnableMsOs:ClearAllPoints(); p.EnableMsOs:SetPoint("TOPLEFT", p.BidCard.Body, "TOPLEFT", COL1, -130)
    p.EnableMsOsCap:ClearAllPoints(); p.EnableMsOsCap:SetPoint("TOPRIGHT", p.BidCard.Body, "TOPRIGHT", -W.PAD, -132)
    p.EnableMsOs:Enable()
    local m = S:View("modes") or {}
    local msos = CommDKP.SpecTier.Enabled(m)
    p.EnableMsOs:SetChecked(msos)
    p.EnableMsOsCap:SetText(msos and L.MODES_MSOS_ON or L.MODES_MSOS_OFF)
    -- restore the build-time visibility rules (no writes)
    local zs, cv = m.ZeroSumBidType, m.costvalue
    local isMin, isZS = m.mode == "Minimum Bid Values", m.mode == "Zero Sum"
    local maxBid = isMin or (isZS and zs ~= "Static")
    p.MaxBidBehaviorDropDown:SetShown(maxBid); p.MaxBidBehaviorHeader:SetShown(maxBid)
    p.AntiSnipe:Show()
    p.ZeroSumType:SetShown(isZS); p.ZeroSumTypeHeader:SetShown(isZS)
    local szHidden = cv == "Percent" or (isZS and zs == "Static")
    p.SubZeroBidding:SetShown(not szHidden)
    p.AllowNegativeBidders:SetShown(not (szHidden or m.SubZeroBidding == false))
    p.RollContainer:SetShown(CommDKP.RollRules.IsRollCapture(m))
    if p.RefreshRollNote then p.RefreshRollNote() end
  end
  local function ApplyLootCouncilBlocks(p)
    p.CostCard:Hide(); p.BidCard:Hide(); p.RollContainer:Hide(); p.P1Card:Hide()
    p.LCCard:Show()
    p.PaintLCRules()
    p.HiddenStrip.Text:SetText((L.LC_HIDDEN_1 or "Hidden in this mode (values kept, DKP untouched):") .. "\n"
      .. (L.LC_HIDDEN_2 or "Adjust, DKP History, Min / Max Bid, Zero Sum, Decay."))
    p.MultiCard:ClearAllPoints(); p.MultiCard:SetPoint("TOPLEFT", p.LCCard, "BOTTOMLEFT", 0, -W.GUT)
    p.HiddenStrip:ClearAllPoints(); p.HiddenStrip:SetPoint("TOPLEFT", p.MultiCard, "BOTTOMLEFT", 0, -W.GUT)
    p.HiddenStrip:Show()
    local _, name = Plus1TeamText()
    p.TeamStrip.Text:SetText((L.PLUS1_TEAMSTRIP_TEAM or "Team: %s"):format(name))
    p.TeamStrip:Show()
  end
  -- kind: "p1" | "lc" | nil (DKP). DKP anchors are restored before a different kind is applied.
  local function ApplyPlusOneLayout(kind)
    local p = f.DKPModesMain
    local prev = p.cdkpNDKind
    if prev and prev ~= kind then RestoreDKPLayout(p) end
    p.cdkpNDKind = kind
    if kind == "p1" then
      ApplyPlusOneBlocks(p)
    elseif kind == "lc" then
      ApplyLootCouncilBlocks(p)
    end
  end
  f.DKPModesMain.ApplyPlusOneLayout = ApplyPlusOneLayout
  local function LayoutModesMain()
    local pane = f.DKPModesMain
    local kind = NonDKPKind()
    ApplyPlusOneLayout(kind)
    local d = pane.ModeDescription
    local hc = d and d.GetStringHeight and d:GetStringHeight() or 0
    if not hc or hc < 1 then hc = 120 end                       -- fonts not laid out yet: assume 10 caption lines
    local modeH = math.max(MODE_MIN_H, math.ceil(hc) + MODE_CHROME_H)
    local multiH = pane.PaintMultiCard()
    local h
    if kind then
      modeH = modeH + P1_STRIP_H                                  -- room for the team strip under the caption
      pane.TeamStrip:ClearAllPoints(); pane.TeamStrip:SetPoint("TOPLEFT", d, "BOTTOMLEFT", 0, -6)
      if kind == "lc" then
        h = modeH + W.GUT + LC_RULES_H + W.GUT + multiH + W.GUT + P1_HIDDEN_H
      else
        h = modeH + W.GUT + P1_RULES_H + W.GUT + multiH + W.GUT + P1_BID_H + W.GUT + P1_HIDDEN_H
      end
    else
      h = modeH + W.GUT + COST_H + W.GUT + BID_H + W.GUT + multiH
      if pane.RollContainer and pane.RollContainer:IsShown() then h = h + W.GUT + ROLL_H end
    end
    pane.ModeCard:SetHeight(modeH)
    pane:SetHeight(h)
    local sf = f.ScrollFrame
    if sf and sf.UpdateRail and sf.GetScrollChild and sf:GetScrollChild() == pane then
      local range = (sf.GetVerticalScrollRange and sf:GetVerticalScrollRange()) or 0
      if (sf:GetVerticalScroll() or 0) > range then sf:SetVerticalScroll(range) end   -- shrink: no stale offset
      sf:UpdateRail()
    end
  end
  -- AD-45 §7.1: roll boxes / UsePerc change the caption's visibility (the existing handlers write the DB first).
  do
    local rcn = f.DKPModesMain.RollContainer
    local function refreshNote() f.DKPModesMain.RefreshRollNote() end
    for _, box in ipairs({ rcn.rollMin, rcn.rollMax, rcn.AddMax }) do
      for _, ev in ipairs({ "OnEnterPressed", "OnTabPressed", "OnEscapePressed" }) do
        if box.HookScript then box:HookScript(ev, refreshNote) end
      end
    end
    if rcn.UsePerc and rcn.UsePerc.HookScript then rcn.UsePerc:HookScript("OnClick", refreshNote) end
  end
  f.DKPModesMain.LayoutModesMain = LayoutModesMain               -- exposed for H116 and the Gate 2 probe
  LayoutModesMain()
  f.DKPModesMain:HookScript("OnShow", LayoutModesMain)

  -- AD-47 §5.2 / AD-69 §3.4: pending EditBox text -> the working copy. Only boxes the user typed in (or whose text
  -- differs from what was last painted) are staged, so an untouched box never overwrites a staged value.
  -- Returns true when any leaf was written.
  function f.DKPModesMain.FlushBoxes()
    local p = f.DKPModesMain
    local rc = p.RollContainer
    if not rc then return false end
    local any = false
    local function flush(box, path, blankClears)
      if box and (box.cdkpTyped or box:GetText() ~= box.cdkpPainted) then
        local v
        if not (blankClears and box:GetText() == "") then v = box:GetNumber() end
        if S:StageLeaf(path, v) then any = true end
      end
    end
    flush(rc.rollMin,  "modes.rolls.min")
    flush(rc.rollMax,  "modes.rolls.max")
    flush(rc.AddMax,   "modes.rolls.AddToMax")
    flush(rc.maxKarma, "modes.rolls.maxKarma", true)
    flush(p.AntiSnipe, "modes.AntiSnipe")
    flush(p.Inflation, "modes.Inflation")
    return any
  end

  -- AD-47 §5.1 WireStaging: every staged control tells the session something changed (no direct DB writes).
  do
    local p = f.DKPModesMain
    local rc = p.RollContainer
    local function changed() S:Changed("looting") end
    for _, dd in ipairs({ p.ModesDropDown, p.RoundDropDown, p.MaxBidBehaviorDropDown, p.ChannelsDropDown,
        p.CostSelection, p.ZeroSumType, p.ItemCostDropDown, rc.RollBiddingModeDropdown }) do
      local orig = dd.SetValue
      dd.SetValue = function(...)       -- menu initializers read self.SetValue at open time
        orig(...)
        changed()
      end
    end
    for _, cb in ipairs({ p.SubZeroBidding, p.AllowNegativeBidders, p.EnableMsOs, rc.UsePerc }) do
      cb:HookScript("OnClick", changed)
    end
    for _, box in ipairs({ p.AntiSnipe, p.Inflation, rc.rollMin, rc.rollMax, rc.AddMax, rc.maxKarma }) do
      for _, ev in ipairs({ "OnEnterPressed", "OnTabPressed", "OnEscapePressed" }) do box:HookScript(ev, changed) end
      box:HookScript("OnEditFocusLost", function() p.FlushBoxes(); changed() end)
      -- AD-69 §3.4: typing stages immediately; paints (userInput false) never do.
      box:HookScript("OnTextChanged", function(self, userInput)
        if not userInput or S.discarding then return end
        self.cdkpTyped = true
        if p.FlushBoxes() then changed() end
      end)
    end
    p.AntiSnipe:HookScript("OnKeyUp", changed)
    -- CDKP-098: MS / OS and Cost Auto Update drive the Multiple Copies card (enablement, note height, default).
    p.EnableMsOs:HookScript("OnClick", function() LayoutModesMain() end)
    local setCost = p.CostSelection.SetValue
    p.CostSelection.SetValue = function(...) setCost(...); LayoutModesMain() end
  end

  -- AD-35.6 (BR-27.7, G-27.9, G-27.10): read-only refresh of every Modes-tab control from core.DB.modes. Never calls a
  -- control's SetValue / OnClick and never writes core.DB (AC-27.11). Visibility re-applies the BUILD-TIME rules
  -- (:490-493, :534-537, :595-598, :655-681, :710-712, :737-739, :749-752, :1026-1031, :1098-1101) without their DB
  -- normalisation writes, then the existing LayoutModesMain re-fits the card stack (Roll card on/off).
  local function vis(o, on) if o then o:SetShown(on and true or false) end end
  local function txt(box, v) if box then box:SetText(v ~= nil and tostring(v) or ""); box.cdkpPainted = box:GetText(); box.cdkpTyped = nil end end
  function f.DKPModesMain.RefreshFromDB()
    local p, m = f.DKPModesMain, S:View("modes") or {}
    local r = type(m.rolls) == "table" and m.rolls or {}
    local mode, zs, cv = m.mode, m.ZeroSumBidType, m.costvalue
    local isMin, isStatic = mode == "Minimum Bid Values", mode == "Static Item Values"
    local isRoll, isZS = mode == "Roll Based Bidding", mode == "Zero Sum"
    local isP1, isLC = mode == "MS > OS +1", mode == "Loot Council"
    DD:CloseDropDownMenus()                                          -- an open list would show stale checks
    -- Mode card
    CurMode = mode
    LocalMode = (isMin and L["MINBIDVALUESHEAD"]) or (isStatic and L["STATICITEMVALUESHEAD"])
      or (isRoll and L["ROLLBIDDINGHEAD"]) or (isZS and L["ZEROSUMHEAD"]) or (isP1 and L.MODE_MSPLUS1)
      or (isLC and LCName) or nil
    DD:UIDropDownMenu_SetText(p.ModesDropDown, LocalMode)
    p.ModeDescriptionHeader:SetText(LocalMode or "")
    p.ModeDescription:SetText((isMin and MinBidDescription) or (isStatic and StaticDescription)
      or (isRoll and RollDescription) or (isZS and ZeroSumDescription) or (isP1 and Plus1Description)
      or (isLC and LCDescription) or "")
    -- Cost card
    DD:UIDropDownMenu_SetText(p.RoundDropDown, m.rounding)
    DD:UIDropDownMenu_SetText(p.ItemCostDropDown, L[string.upper(cv or "Integer")])
    LocalCostSel = (m.CostSelection == "First Bidder" and L["FIRSTBIDDER"])
      or (m.CostSelection == "Second Bidder or Min" and L["SECONDBIDDERORMIN"]) or L["SECONDBIDDER"]
    DD:UIDropDownMenu_SetText(p.CostSelection, LocalCostSel)
    txt(p.Inflation, m.Inflation or 0)
    -- Bid card (labels = the SetValue mappings, :305-311 and :559-578)
    local mb = m.MaxBehavior
    DD:UIDropDownMenu_SetText(p.MaxBidBehaviorDropDown, (mb == "Max DKP" and L["MAXBIDBEHAVIORMAXDKP"])
      or (mb == "Max Item Value" and L["MAXBIDBEHAVIORMAXITEMVALUE"]) or L["MAXBIDBEHAVIORMIN"])
    DD:UIDropDownMenu_SetText(p.ZeroSumType, CommDKP.RollRules.IsZeroSumRoll(m) and L["ROLL"]
      or (zs == "Static" and L["STATIC"] or L["MINIMUMBID"]))
    DD:UIDropDownMenu_SetText(p.ChannelsDropDown, L["OPENCHANNELS"])  -- multi-select: checks read core.DB at open
    txt(p.AntiSnipe, m.AntiSnipe)
    p.SubZeroBidding:SetChecked(m.SubZeroBidding == true)
    p.AllowNegativeBidders:SetChecked(m.AllowNegativeBidders == true)
    do
      local msos = CommDKP.SpecTier.Enabled(m)                       -- nil = default ON
      p.EnableMsOs:SetChecked(msos)
      p.EnableMsOsCap:SetText(msos and L.MODES_MSOS_ON or L.MODES_MSOS_OFF)
    end
    if p.Plus1Track then p.Plus1Track:SetChecked(m.Plus1TrackOS == true) end   -- read-time default false (Δ-81.3)
    -- Roll card
    local rc = p.RollContainer
    DD:UIDropDownMenu_SetText(rc.RollBiddingModeDropdown, m.RollMode or "Default")
    txt(rc.rollMin, r.min); txt(rc.rollMax, r.max); txt(rc.AddMax, r.AddToMax); txt(rc.maxKarma, r.maxKarma)
    rc.UsePerc:SetChecked(r.UsePerc == true)
    vis(rc.rollMin.perc, r.UsePerc); vis(rc.rollMax.perc, r.UsePerc)
    -- Visibility (build-time rules, no writes)
    local zsStatic = isZS and zs == "Static"
    vis(p.ItemCostDropDown, not (isMin or isZS)); vis(p.ItemCostHeader, not (isMin or isZS))
    local maxBid = isMin or (isZS and zs ~= "Static")
    vis(p.MaxBidBehaviorDropDown, maxBid); vis(p.MaxBidBehaviorHeader, maxBid)
    local costSel = isMin or (isZS and zs == "Minimum Bid")
    vis(p.CostSelection, costSel); vis(p.CostSelectionHeader, costSel)
    vis(p.Inflation, isZS); vis(p.Inflation.Header, isZS)
    vis(p.ZeroSumType, isZS); vis(p.ZeroSumTypeHeader, isZS)
    local szHidden = cv == "Percent" or zsStatic
    vis(p.SubZeroBidding, not szHidden)
    vis(p.AllowNegativeBidders, not (szHidden or m.SubZeroBidding == false))
    vis(rc, CommDKP.RollRules.IsRollCapture(m))                      -- AD-45 §7.1
    if p.RefreshRollNote then p.RefreshRollNote() end
    local karma = m.RollMode == "Ni Karma"
    vis(rc.UsePerc, not karma); vis(rc.UsePerc.text, not karma); vis(rc.AddMax, not karma); vis(rc.AddMax.Header, not karma)
    vis(rc.maxKarma, karma); vis(rc.maxKarma.Header, karma)
    LayoutModesMain()                                                -- local call (keeps H116's static count at 1)
  end
end

-- AD-36.1.1 (CDKP-028, BR-28.1 / CM-01): the ONE wire shape for CommDKPMinBid / CommDKPMaxBid, used by Modes ->
-- Broadcast Settings AND Options -> Broadcast Min / Max Bids:
--   { <MinBidBySlot | MaxBidBySlot>, { {teamIndex, <that team's CommDKP_MinBids | CommDKP_MaxBids table>}, ... } }
-- one entry per team in core.DB.teams (MinBids = itemID-keyed map, MaxBids = array; AD-12.3, C-28.7).
function CommDKP:BuildBidBroadcastData(kind)
  local isMax = (kind == "max")
  local teamTable = {}
  for _, v in ipairs(CommDKP:GetGuildTeamList(true)) do
    local teamIndex = tostring(v.index)
    table.insert(teamTable, { teamIndex, CommDKP:GetTable(isMax and CommDKP_MaxBids or CommDKP_MinBids, true, teamIndex) })
  end
  return { isMax and core.DB.MaxBidBySlot or core.DB.MinBidBySlot, teamTable }
end
