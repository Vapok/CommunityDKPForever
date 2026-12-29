local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

local DD = CommDKP.DD                     -- AD-16.3: selector protocol (team / player / boss / zone)
local W = CommDKP.Widgets

local function SetItemPrice(cost, loot)
	-- AD-12.3: cold-cache safe; MinBids is keyed by the STRING item ID (itemKey).
	local itemName, itemLink, itemIcon, _, itemID = CommDKP:ParseItemLink(loot)
	if not itemID then return end
	local cost = cost;

	local search = CommDKP:GetTable(CommDKP_MinBids, true)[itemID];
	local newItem = {item=itemName, minbid=cost, link=itemLink, icon=itemIcon, disenchants=0, lastbid=cost, itemID = itemID}

	if not search then
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID] = newItem;
	elseif search then
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].minbid = CommDKP_round(cost, core.DB.modes.rounding);
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].lastbid = CommDKP_round(cost, core.DB.modes.rounding);
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].link = itemLink;
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].icon = itemIcon;
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].item = itemName;
		CommDKP:GetTable(CommDKP_MinBids, true)[itemID].itemID = itemID;
		if cost == 0 then
			CommDKP:GetTable(CommDKP_MinBids, true)[itemID].disenchants = 0;
		end
		newItem = CommDKP:GetTable(CommDKP_MinBids, true)[itemID];
	end
	CommDKP:RefreshPriceTable();	-- AD-25 (S4)
	CommDKP.Sync:SendData("CommDKPSetPrice", newItem);

end

-- AD-84 §8.6: `p1` is nil outside `MS > OS +1`; then `{ p1c = 1|0 }` (counted / free).
-- AD-86 §6.1: Loot Council passes `{ lcr = reason }`. Returns true once the loot row is written.
local function AwardItem(player, cost, boss, zone, loot, reassign, spec, p1)
	local isLC = type(p1) == "table" and p1.lcr ~= nil
	local isP1 = type(p1) == "table" and not isLC
	local zero = isP1 or isLC                -- zero-cost: no DKP / MinBids / Zero Sum write
	local cost = cost;
	local winner = player;
	local curTime = time();
	local curZone = zone;
	local curBoss = boss;
	local loot = loot;
	local BidsEntry = {};
	local BidsSpec = {};
	local SpecTier = CommDKP.SpecTier
	local mode = core.DB.modes.mode;
	local curOfficer = CommDKP:GetPlayerName()
	if not curOfficer then return end  -- AD-10.4
	local bids;
	local itemName, itemLink, itemIcon = CommDKP:ParseItemLink(loot)	-- AD-12.3

	CommDKP:StatusVerify_Update()
	if CommDKP:CanManage("loot.award") then
		local loots = CommDKP:GetTable(CommDKP_Loot, true)          -- AD-63 §5.1 (F4-4): hoisted; identities never change in this function
		local dkpRows = CommDKP:GetTable(CommDKP_DKPTable, true)
		local function PlayerRow(n)                                  -- D-63.1 (per-call closure: one per award)
			return type(n) == "string" and (CommDKP:Index_FindRow(dkpRows, "player", n) or CommDKP:Index_FindRowCI(dkpRows, "player", n)) or nil
		end
		if reassign then      -- AD-42 §7.4 (F-4): a sync may have changed the entry under the open window; write and send nothing
			local entry = CommDKP:Index_FindRow(loots, "index", reassign)
			if not entry or entry.deletedby then
				CommDKP:Print((L["AWARDREASSIGNGONE"] or "This loot entry changed while the award window was open. Nothing was changed: %s.")
					:format(("award %s to %s"):format(tostring(loot), tostring(winner))))
				return
			end
		end

		local p1Roll, p1Before, p1Team, p1t                          -- AD-84 §8.6/§8.7
		if isP1 then
			local P1 = CommDKP.PlusOne
			p1Team = P1.TeamKey(core.AwardConfirm and core.AwardConfirm.cdkpCtx)
			p1Before = P1.Count(p1Team, winner, spec)
			if reassign then
				local o = CommDKP:Index_FindRow(loots, "index", reassign)
				p1t = o and tonumber(o.p1t) or nil                   -- inherit: a pre-reset item stays cleared
				if o and o.p1c == 1 and not o.deletedby and CommDKP:SamePlayer(o.player, winner)
					and CommDKP.SpecTier.Norm(o.spec) == spec and p1Before > 0 then
					p1Before = p1Before - 1                          -- the old row is removed first
				end
			else
				local list = CommDKP:BidsSubmitted_Get()
				for i = 1, #list do
					local e = list[i]
					if e.player and e.roll ~= nil and CommDKP:SamePlayer(e.player, winner) then
						p1Roll = CommDKP.RollRules.RollValue(e.roll)
						break
					end
				end
			end
			p1t = p1t or (GetServerTime and GetServerTime()) or curTime
			cost = 0                                                 -- no percent / PlayerRow math
		end

		if zero then
			cost = 0                             -- nothing to compute
		elseif core.DB.modes.costvalue == "Percent" then
			local wrow = PlayerRow(winner)

			if core.DB.modes.mode == "Roll Based Bidding" then
				if wrow then
					cost = wrow.dkp * (cost / 100)
					cost = CommDKP_round(cost, core.DB.modes.rounding);
				else
					print(L["ERROR"])
				end
			else
				cost = wrow.dkp * (cost / 100)
				cost = CommDKP_round(cost, core.DB.modes.rounding);
			end
		else
			cost = CommDKP_round(cost, core.DB.modes.rounding)
		end

		if cost > 0 then
			cost = cost * -1
		end

		if reassign then
			local old = CommDKP:Index_FindRow(loots, "index", reassign, true)

			if old then
				local deleted = CopyTable(old)
				local rrow = PlayerRow(deleted.player)
				local newIndex = curOfficer.."-"..curTime-2
				if zero and deleted.cost == 0 then deleted.cost = 0 else deleted.cost = deleted.cost * -1 end   -- AD-84: never "-0"
				deleted.deletes = reassign
				deleted.index = newIndex
				deleted.date = curTime-2
				if deleted.bids then
					bids = CopyTable(deleted.bids);
					deleted.bids = nil;
				end
				old.deletedby = newIndex
				if rrow and not (zero and deleted.cost == 0) then   -- AD-84 §8.5: a PUG has no row; a zero-cost row refunds nothing
					rrow.dkp = rrow.dkp + deleted.cost
					rrow.lifetime_spent = rrow.lifetime_spent + deleted.cost
				end
				table.insert(loots, 1, deleted)
				CommDKP.Sync:SendData("CommDKPDelLoot", loots[1])
			end
		end

		if core.DB.modes.StoreBids and not reassign and not isLC then   -- AD-86 §15: LC never stores another auction's bids
			local Bids_Submitted = CommDKP:BidsSubmitted_Get();
			local newIndex = curOfficer.."-"..curTime

			for i=1, #Bids_Submitted do
				BidsSpec[Bids_Submitted[i].player] = SpecTier.Norm(Bids_Submitted[i].spec)   -- AD-73 §10.3.4
				if Bids_Submitted[i].bid then
					BidsEntry[Bids_Submitted[i].player] = Bids_Submitted[i].bid;
				elseif Bids_Submitted[i].roll then
					-- AD-45 §3.3.2: test .roll before .dkp (Zero Sum Roll entries carry both)
					BidsEntry[Bids_Submitted[i].player] = Bids_Submitted[i].roll..Bids_Submitted[i].range;
				elseif Bids_Submitted[i].dkp then
					BidsEntry[Bids_Submitted[i].player] = Bids_Submitted[i].dkp;
				end
			end
			if Bids_Submitted[1] then
				if Bids_Submitted[1].bid then
					tinsert(loots, 1, {player=winner, loot=loot, zone=curZone, date=curTime, boss=curBoss, cost=cost, index=newIndex, spec=spec, bids={ }})
					for k,v in pairs(BidsEntry) do
						table.insert(loots[1].bids, {bidder=k, bid=v, spec=BidsSpec[k]});
					end
				elseif Bids_Submitted[1].roll then
					tinsert(loots, 1, {player=winner, loot=loot, zone=curZone, date=curTime, boss=curBoss, cost=cost, index=newIndex, spec=spec, rolls={ }})
					for k,v in pairs(BidsEntry) do
						table.insert(loots[1].rolls, {bidder=k, roll=v, spec=BidsSpec[k]});
					end
				elseif Bids_Submitted[1].dkp then
					tinsert(loots, 1, {player=winner, loot=loot, zone=curZone, date=curTime, boss=curBoss, cost=cost, index=newIndex, spec=spec, dkp={ }})
					for k,v in pairs(BidsEntry) do
						table.insert(loots[1].dkp, {bidder=k, dkp=v, spec=BidsSpec[k]});
					end
				end
			else
				tinsert(loots, 1, {player=winner, loot=loot, zone=curZone, date=curTime, boss=curBoss, cost=cost, index=newIndex, spec=spec})
			end
		else
			local newIndex = curOfficer.."-"..curTime
			tinsert(loots, 1, {player=winner, loot=loot, zone=curZone, date=curTime, boss=curBoss, cost=cost, index=newIndex, spec=spec})
			if reassign then
				local old2 = CommDKP:Index_FindRow(loots, "index", reassign)

				if old2 and old2.player ~= winner then
					loots[1].reassigned = true
				end
			end 
			if type(bids) == "table" then
				loots[1].bids = bids
			end
		end
		if isP1 then                                                 -- AD-84 §2.2: the ledger fields
			loots[1].p1c = p1.p1c == 1 and 1 or 0
			loots[1].p1t = p1t
		end
		if isLC then loots[1].lcr = p1.lcr end                       -- AD-86 §6.1
		CommDKP:BidsSubmitted_Clear()
		CommDKP.Sync:SendData("CommDKPLootDist", loots[1])
		if not zero then                                            -- AD-84 §8.5: never a DKP write (nor a PUG row)
			CommDKP:DKPTable_Set(winner, "dkp", CommDKP_round(cost, core.DB.modes.rounding), true)
		end
		CommDKP:LootHistory_Reset();
		CommDKP:LootHistory_Update(L["NOFILTER"])

		if core.BiddingWindow and core.BiddingWindow:IsShown() then  -- runs below if award is through bidding window (update minbids and zerosum bank)
			CommDKP:ResetBidToggle()	-- CDKP-006 (AD-5.3): resets Bidding.lua's own toggle; never rebinds OnClick

			core.BidInProgress = false;
			CommDKP:BroadcastStopBidTimer()
			
		if not zero then                                             -- AD-84 §8.6: no MinBids / SetPrice / Zero Sum
			local _, _, _, _, itemID = CommDKP:ParseItemLink(loot)	-- AD-13.4: string itemKey, cold-cache safe
		
			local minBids = CommDKP:GetTable(CommDKP_MinBids, true)
			local search = minBids[itemID]
			local minBidAmount = CommDKP_round(CommDKP:GetMinBid(loot), core.DB.modes.rounding);
			local lastBidAmount = CommDKP_round(core.BiddingWindow.cost:GetNumber(), core.DB.modes.rounding);

			if mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
				if core.BiddingWindow.CustomMinBid:GetChecked() == false then
					minBidAmount = CommDKP_round(minBidAmount, core.DB.modes.rounding);
				else
					if core.BiddingWindow.cost:GetNumber() ~= tonumber(minBidAmount) then
						minBidAmount = CommDKP_round(core.BiddingWindow.cost:GetNumber(), core.DB.modes.rounding);
					end
				end
			else
				if core.BiddingWindow.CustomMinBid:GetChecked() == true then
					minBidAmount = CommDKP_round(core.BiddingWindow.minBid:GetNumber(), core.DB.modes.rounding);
				end
			end

			--set table here
			local minBidEntry = {item=itemName, minbid=minBidAmount, link=itemLink, icon=itemIcon, lastbid=lastBidAmount, itemID=itemID};

			if not search then
				--not found
				minBids[itemID] = minBidEntry;
				if mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
					core.BiddingWindow.CustomMinBid:SetShown(true);
					core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid);
				end
				CommDKP.Sync:SendData("CommDKPSetPrice", minBidEntry);
			else
				--found
				if minBids[itemID].minbid ~= minBidAmount then
					if mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static") then
						core.BiddingWindow.CustomMinBid:SetShown(true);
						core.BiddingWindow.CustomMinBid:SetChecked(core.DB.defaults.CustomMinBid);
					end
				end

				minBids[itemID].minbid = minBidEntry.minbid;
				minBids[itemID].lastbid = minBidEntry.lastbid;
				minBids[itemID].link = minBidEntry.link;
				minBids[itemID].icon = minBidEntry.icon;
				minBids[itemID].item = minBidEntry.item;
				minBids[itemID].itemID = minBidEntry.itemID;

				CommDKP.Sync:SendData("CommDKPSetPrice", minBids[itemID]);
			end
			
			CommDKP:RefreshPriceTable();	-- AD-25 (S5)

			if mode == "Zero Sum" and not reassign then
				core.DB.modes.ZeroSumBank.balance = core.DB.modes.ZeroSumBank.balance + -tonumber(cost)
				table.insert(core.DB.modes.ZeroSumBank, { loot = loot, cost = -tonumber(cost) })
				CommDKP:ZeroSumBank_Update()
				CommDKP.Sync:SendData("CommDKPZSumBank", core.DB.modes.ZeroSumBank)
			end
		end
			core.BiddingWindow:Hide()
			CommDKP:ClearBidWindow()
		end

		-- moved this outside of above if to always display even if manual award
		local tag = spec and (" " .. L.BIDACK_SPEC:format(L["MSOS_" .. spec])) or ""   -- AD-73 §10.3.4; "" when OFF = alpha.5
		local line = L["CONGRATS"].." "..winner.." "..L["ON"].." "..loot.." @ "..-cost.." "..L["DKP"]..tag
		if isP1 then                                                 -- AD-84 §8.7: no DKP in this line
			local P1 = CommDKP.PlusOne
			local sp = spec or "MS"
			local ptag
			if p1.p1c == 1 then ptag = L["PLUS1_TAG_AWARD"]:format(sp, p1Before, p1Before + 1)
			elseif sp == "OS" and not CommDKP.RollRules.TrackOS(core.DB.modes) then ptag = L["PLUS1_TAG_OSFREE"]
			else ptag = L["PLUS1_TAG_FREE"]:format(sp, p1Before) end
			local function Build(item)
				if p1Roll then return L["PLUS1_CONGRATS"]:format(P1.Chat(winner), item, p1Roll, ptag) end
				return L["PLUS1_CONGRATS_NOROLL"]:format(P1.Chat(winner), item, ptag)
			end
			line = Build(loot)                                       -- the link is not escaped (P1.Chat is for the other parts)
			if #(line:gsub("|", "||")) > P1.LIMIT and itemName then line = Build(itemName) end
		elseif isLC then                                             -- AD-86 §6.1: winner, item, reason
			local P1 = CommDKP.PlusOne
			local reason = L["LC_REASON_" .. p1.lcr:upper()] or p1.lcr
			local fmt = L.LC_CONGRATS or "%s wins %s (%s)."
			line = fmt:format(P1.Chat(winner), loot, reason)
			if #(line:gsub("|", "||")) > P1.LIMIT and itemName then line = fmt:format(P1.Chat(winner), itemName, reason) end
		end
		CommDKP:SendChat(line, "RAID_WARNING")
		if core.DB.modes.AnnounceAward then   -- D-38.15 (BR-38.86): never for a team award, whatever AnnounceAward holds
			local PRM = CommDKP.PRM
			local owner = (core.AwardConfirm and core.AwardConfirm.cdkpCtx) or PRM:GetExecContext()
			if not (PRM:IsPRMContext(owner) or PRM:IsPRMContext(PRM:GetExecContext())
				or (core.AuctionCtx and PRM:IsPRMContext(core.AuctionCtx))) then
				CommDKP:SendGuildChat(line, PRM.GM_CTX)
			end
		end

		if core.DB.defaults.AutoAwardLoot then
			local numLootItems = GetNumLootItems()
			if numLootItems > 0 then
				local lootIndex = nil
				for i = 1, numLootItems do
					local lootLink = GetLootSlotLink(i)
					if lootIndex == nil and lootLink ~= nil and lootLink == loot then
						lootIndex = i
					end
				end

				local candidateIndex = nil
				local maxGroupMembers = MAX_RAID_MEMBERS
				if not IsInRaid() then maxGroupMembers = MAX_PARTY_MEMBERS end
				for i = 1, maxGroupMembers do
					local candidate = GetMasterLootCandidate(lootIndex, i)
					if candidateIndex == nil and candidate ~= nil and candidate == winner then
						candidateIndex = i
					end
				end

				if lootIndex ~= nil and candidateIndex ~= nil then
					GiveMasterLoot(lootIndex, candidateIndex)
				end
			else
				if core.DB.pendingLoot == nil then
					core.DB.pendingLoot = {}
				end
				if core.DB.pendingLoot[winner] == nil then
					core.DB.pendingLoot[winner] = {}
				end
				tinsert(core.DB.pendingLoot[winner], loot)
				InitiateTrade(winner)
			end
		end

		return true
	end
end

-- AD-86 §6.1: the zero-cost Loot Council award. `lcr` = BiS | Major | Minor | OS | Bank | DE.
function CommDKP:AwardItemNonDKP(player, boss, zone, loot, lcr)
	local ok = AwardItem(player, 0, boss, zone, loot, nil, nil, { lcr = lcr })
	if ok and lcr == "DE" then CommDKP:CountDisenchant(loot) end   -- G1-Q3 = A
	return ok
end

-- AD-19.2 (012b): ONE boss-menu builder for Award Confirm + the officer Bidding window (BR-12.10.1).
-- dd must define dd:SetValue(newValue, zoneOrNil) that never relies on self (AD-11.4). curBoss/curZone are the dd's selection.
-- Level 1 = bosses of curZone, then recent kills, then an "All Raids" section whose zones open level 2.
function CommDKP:PopulateBossDropdown(dd, level, menuList, curBoss, curZone)
	local info = DD:UIDropDownMenu_CreateInfo()
	info.func, info.isNotRadio = dd.SetValue, true
	if (level or 1) == 1 then
		local names, seen = CommDKP:GetZoneBossNames(curZone)
		-- An ad-hoc/custom curBoss not in this zone's catalog stays visible (and checked) at the top.
		if curBoss and curBoss ~= "" and not seen[curBoss] then
			seen[curBoss] = true
			info.text, info.arg1, info.arg2, info.checked = curBoss, curBoss, nil, true
			DD:UIDropDownMenu_AddButton(info)
		end
		for _, n in ipairs(names) do
			info.text, info.arg1, info.arg2, info.checked = n, n, nil, n == curBoss
			DD:UIDropDownMenu_AddButton(info)
		end
		-- "Recent Kills" comes ONLY from actual recorded kills (BOSS_KILL / ENCOUNTER_END success).
		-- core.LastKilledBoss is NOT used: it defaults to the first launch-raid boss (AD-18.4) and tracks Adjust-tab selections.
		local recent = {}
		for _, n in ipairs(core.LastKilledNPC or {}) do
			if type(n) == "string" and n ~= "" and not seen[n] then recent[#recent + 1] = n; seen[n] = true end
		end
		if #recent > 0 then
			local t = DD:UIDropDownMenu_CreateInfo()
			t.text, t.isTitle, t.notCheckable = L["RECENTKILLS"] or "Recent Kills", true, true
			DD:UIDropDownMenu_AddButton(t)
			for _, n in ipairs(recent) do
				info.text, info.arg1, info.arg2, info.checked = n, n, nil, n == curBoss
				DD:UIDropDownMenu_AddButton(info)
			end
		end
		local t = DD:UIDropDownMenu_CreateInfo()
		t.text, t.isTitle, t.notCheckable = L["ALLRAIDS"] or "All Raids", true, true
		DD:UIDropDownMenu_AddButton(t)
		for _, z in ipairs(CommDKP:GetAwardZoneNames()) do
			local sub = DD:UIDropDownMenu_CreateInfo()    -- fresh table: no func, so a click on the zone row only opens it
			sub.text, sub.hasArrow, sub.menuList, sub.notCheckable = z, true, z, true
			DD:UIDropDownMenu_AddButton(sub)
		end
	else
		for _, n in ipairs(CommDKP:GetZoneBossNames(menuList)) do      -- menuList is the zone name
			info.text, info.arg1, info.arg2, info.checked = n, n, menuList, (n == curBoss and menuList == curZone)
			DD:UIDropDownMenu_AddButton(info, level)
		end
	end
end

-- AD-42 §7.3 (BR-36.10): in a Community Team the window states what is being awarded and in which team.
local function PaintConfirmLine(f, ctx)
	local PRM, award = CommDKP.PRM, f.cdkpAward
	if not (award and PRM:IsPRMContext(ctx)) then
		f.ConfirmLine:Hide()
		W.GrowWindow(f, "confirm", 0, 0)
		return
	end
	local team = PRM:ResolveTeam(ctx.teamId)
	local name = team and team.meta and team.meta.name
	name = name and W.StripEscapes(name) or L["PRMTEAMFALLBACK"] or "Community Team"
	if award.noDKP then            -- AD-86 §15: Loot Council (reassign only) names no DKP
		f.ConfirmLine:SetText(("%s: %s -> %s%s?"):format(L["PLUS1_REASSIGN_TITLE"] or "Reassign", tostring(award.loot),
			tostring(award.player or "…"), (L["CONFIRM_TEAMSUFFIX"] or " in %s (Community Team)"):format(name)))
	else
		f.ConfirmLine:SetText((L["AWARD_CONFIRMLINE"] or "Award %s to %s for %s DKP in %s (Community Team)?")
			:format(tostring(award.loot), tostring(award.player or "…"), tostring(award.cost), name))
	end
	f.ConfirmLine:Show()
	W.GrowWindow(f, "confirm", 36, 0)
end

local function PaintAwardStrips(f, ctx)
	f.MismatchBand:Update(ctx)
	PaintConfirmLine(f, ctx)
end

-- AD-91 §8: `Guest` chip (#8BDBD2) after the winner's name, for an active Guest Pass holder of a Guild award.
local GUEST_ACCENT = { 0x8B / 255, 0xDB / 255, 0xD2 / 255, 1 }

local function GuestChip(f)
	local chip = f.GuestChip
	if chip then return chip end
	chip = CreateFrame("Frame", nil, f.player)
	chip:SetSize(36, 14)
	chip.cdkpNoTint = true
	chip:SetFrameLevel(f.player:GetFrameLevel() + 2)
	CommDKP:CreatePixelBorder(chip, GUEST_ACCENT)
	chip.Text = chip:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	chip.Text:SetPoint("CENTER", chip, "CENTER", 0, 0)
	chip.Text:SetTextColor(GUEST_ACCENT[1], GUEST_ACCENT[2], GUEST_ACCENT[3], 1)
	chip.Text:SetText(L["GUEST_CHIP"])
	-- hover only: clicks still open the player list
	chip:EnableMouse(false)
	if chip.SetMouseMotionEnabled then chip:SetMouseMotionEnabled(true) end
	chip:SetScript("OnEnter", function(self)
		if not self.player then return end
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(L["GUEST_CHIP_TT"]:format(self.player))
		GameTooltip:AddLine(L["GUEST_CHIP_TT_SUB"], 1, 1, 1)
		GameTooltip:Show()
	end)
	chip:SetScript("OnLeave", function(self)
		if GameTooltip:GetOwner() == self then GameTooltip:Hide() end
	end)
	f.GuestChip = chip
	return chip
end

local function PaintGuestWinner(f, player)
	local Host = CommDKP.Guest and CommDKP.Guest.HostLive
	if f.cdkpCtx and CommDKP.PRM:IsPRMContext(f.cdkpCtx) then Host = nil end   -- a team award has no guests
	if not (Host and player and Host:Classify(player) == "guest") then
		if f.GuestChip then f.GuestChip:Hide() end
		return
	end
	local chip, text = GuestChip(f), f.player.Text
	local x = text:GetStringWidth() or 0
	local room = (text:GetWidth() or 0) - 36                                   -- a long name never pushes the chip out
	chip.player = player
	chip:ClearAllPoints()
	chip:SetPoint("LEFT", text, "LEFT", (room > 0 and math.min(x, room) or x) + 4, 0)
	chip:Show()
end

-- AD-42 §6.5: pill and tint follow the context captured when the window was filled; the band and the confirmation
-- line sit above the content and grow the window only while shown.
local function BindAwardContext(f, content)
	f.MismatchBand = W.CreateMismatchBand(f)
	f.MismatchBand:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -26)
	f.MismatchBand:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -26)
	f.MismatchBand.onToggle = function(shown) W.GrowWindow(f, "band", shown and 26 or 0, 0) end
	f.ConfirmLine = W.CreateText(content, "body", nil, "LEFT")
	f.ConfirmLine:SetPoint("BOTTOMLEFT", content, "TOPLEFT", 0, 4)
	f.ConfirmLine:SetSize(384, 32)
	if f.ConfirmLine.SetWordWrap then f.ConfirmLine:SetWordWrap(true) end
	if f.ConfirmLine.SetMaxLines then f.ConfirmLine:SetMaxLines(2) end
	f.ConfirmLine:Hide()
	W.BindWindowTeam(f, function(self) return self.cdkpCtx end, { onPaint = PaintAwardStrips })

	-- a fill captures the team it acts on; the repaint covers a re-fill of an open window, which fires no OnShow
	function f:FillTeam(loot, player, cost, noDKP)
		self.cdkpCtx = CommDKP.PRM:GetActiveContext()
		self.cdkpAward = { loot = loot, player = player, cost = cost, noDKP = noDKP }
		W.RepaintWindowTeam(self)
	end
	function f:ReviseAward(key, value)
		if not self.cdkpAward then return end
		self.cdkpAward[key] = value
		PaintConfirmLine(self, self.cdkpTeamCtx)
	end
end

-- AD-73 §10.3.1: the spec row and the warning line each add 28 px to the Award card and the window (top-anchored,
-- the same re-anchor as BidInterface SetAckGrow). Both off = the alpha.5 size (270).
-- AD-84 §9.6 (Δ-81.7): + the Counts row (28) in `MS > OS +1`, + the Reassign `From` strip (28); rows stack spec, counts, from, warn.
local function SetAwardGrow(f, spec, warn, counts, from)
	local px = (spec and 28 or 0) + (warn and 28 or 0) + (counts and 28 or 0) + (from and 28 or 0)
	if f.SpecWarn then
		f.SpecWarn:ClearAllPoints()
		f.SpecWarn:SetPoint("TOPLEFT", f.AwardCard.Body, "TOPLEFT", W.PAD, -(104 + (counts and 28 or 0) + (from and 28 or 0)))
	end
	local old = f.cdkpSpecGrowPx or 0
	if old == px then return end
	f.cdkpSpecGrowPx = px
	f.AwardCard:SetHeight(108 + px)
	local left, top = f:GetLeft(), f:GetTop()
	if left and top then f:ClearAllPoints(); f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top) end
	f:SetHeight(f:GetHeight() + px - old)
end

local function AwardConfirm_Create()

	local f;

	-- UX §12.4.8 / AD-16.4: "plaque" (400 x 270, modal floater, returns focus on hide); movable, clamped, Esc = Cancel.
	-- Award card (summary) + Details card + the action row, all anchored to f.Content (BR-9.4.4). Q9 short title.
	local content
	f, content = CommDKP:CreateForeverWindow("CommDKP_AwardWindowConfirm", 400, 270, L["CONFAWARD"], { style = "plaque" })
	f:SetPoint("TOP", UIParent, "TOP", 0, -200);
	f.confirmHeader = f.TitleLabel          -- alias: the in-body header is retired; any :SetText() still works
	f:HookScript("OnHide", function(self)   -- AD-40 §9A C15 (a hidden parent leaves IsShown() true)
		if not self:IsShown() then CommDKP:CancelGate(self) end
	end)
	if f.CloseButton then f.CloseButton:HookScript("OnClick", function() PlaySound(851) end) end   -- same sound as noButton

	local awardCard = W.CreateCard(content, L["CARDAWARD"], 384, 108)
	awardCard:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	local detailsCard = W.CreateCard(content, L["CARDDETAILS"], 384, 84)
	detailsCard:SetPoint("TOPLEFT", awardCard, "BOTTOMLEFT", 0, -8)
	f.AwardCard, f.DetailsCard = awardCard, detailsCard
	local a, d = awardCard.Body, detailsCard.Body
	local COL_W = 112                       -- Details: three equal selectors (labels above), 8 px gutters

	----------------------------------
	-- Item row (Award card): icon 32 + the link in its quality color
	----------------------------------

		f.lootIcon = a:CreateTexture(nil, "OVERLAY", nil);
		f.lootIcon:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -8);
		f.lootIcon:SetColorTexture(0, 0, 0, 1)
		f.lootIcon:SetSize(32, 32);

		f.loot = W.CreateText(a, "title", nil, "LEFT")
		f.loot:SetPoint("LEFT", f.lootIcon, "RIGHT", 8, 0);
		f.loot:SetPoint("RIGHT", a, "RIGHT", -W.PAD, 0);
		if f.loot.SetWordWrap then f.loot:SetWordWrap(false) end

	----------------------------------
	-- Player row (Award card)
	----------------------------------

		f.playerHeader = W.CreateText(a, "label", L["PLAYER"], "LEFT")   -- Q11: "Player" (no new string)
		f.playerHeader:SetPoint("LEFT", a, "TOPLEFT", W.PAD, -59);

		f.player = DD:Create_UIDropDownMenu("CommDKPAwardConfirmPlayerDropDown", a);
		f.player:SetPoint("TOPLEFT", a, "TOPLEFT", 64, -48)
		DD:UIDropDownMenu_SetWidth(f.player, 150)
		DD:UIDropDownMenu_JustifyText(f.player, "LEFT")

	----------------------------------
	-- Cost row (Award card, right of the player selector)
	----------------------------------

		f.costHeader = W.CreateText(a, "label", L["ITEMCOST"], "LEFT")
		f.costHeader:SetPoint("LEFT", a, "TOPLEFT", 226, -59);

		f.cost = CreateFrame("EditBox", nil, a, "BackdropTemplate")

		f.cost:SetAutoFocus(false)
		f.cost:SetMultiLine(false)
		f.cost:SetPoint("TOPLEFT", a, "TOPLEFT", 284, -48)
		f.cost:SetSize(50, W.H)
		f.cost:SetMaxLetters(10)
		f.cost:SetScript("OnEscapePressed", function(self)    -- clears focus on esc
			self:ClearFocus()
		end)
		f.cost:SetScript("OnTabPressed", function(self)    -- clears focus on tab
			self:ClearFocus()
		end)
		f.cost:SetScript("OnEnterPressed", function(self)    -- clears focus on enter
			self:ClearFocus()
		end)
		W.StyleEditBox(f.cost, { numeric = true })

		f.costFooter = W.CreateText(a, "caption", nil, "LEFT", "textMuted")
		f.costFooter:SetPoint("LEFT", f.cost, "RIGHT", 5, 0);

	----------------------------------
	-- Details card: Team / Boss / Zone, three equal selectors with labels above
	----------------------------------

		f.teamHeader = W.CreateText(d, "label", L["TEAM"], "LEFT")
		f.teamHeader:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD, -8);

		f.team = DD:Create_UIDropDownMenu("CommDKPAwardConfirmTeamDropDown", d);
		f.team:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD, -22)
		DD:UIDropDownMenu_SetWidth(f.team, COL_W)
		DD:UIDropDownMenu_JustifyText(f.team, "LEFT")

		f.bossHeader = W.CreateText(d, "label", L["BOSS"], "LEFT")
		f.bossHeader:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD + COL_W + 8, -8);

		f.bossDropDown = DD:Create_UIDropDownMenu("CommDKPAwardConfirmBossDropDown", d);
		f.bossDropDown:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD + COL_W + 8, -22)
		DD:UIDropDownMenu_SetWidth(f.bossDropDown, COL_W)
		DD:UIDropDownMenu_JustifyText(f.bossDropDown, "LEFT")

		f.zoneHeader = W.CreateText(d, "label", L["ZONE"], "LEFT")
		f.zoneHeader:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD + 2 * (COL_W + 8), -8);

		f.zoneDropDown = DD:Create_UIDropDownMenu("CommDKPAwardConfirmZoneDropDown", d);
		f.zoneDropDown:SetPoint("TOPLEFT", d, "TOPLEFT", W.PAD + 2 * (COL_W + 8), -22)
		DD:UIDropDownMenu_SetWidth(f.zoneDropDown, COL_W)
		DD:UIDropDownMenu_JustifyText(f.zoneDropDown, "LEFT")

	----------------------------------
	-- Buttons: Confirm (primary, 110) · Set Price (110) · Cancel (110, right)
	----------------------------------

		f.yesButton = CommDKP:CreateButton("BOTTOMLEFT", content, "BOTTOMLEFT", 0, 0, L["CONFIRM"]);
		f.yesButton:SetSize(110, W.H)
		W.StyleButton(f.yesButton, "primary")
		f.setPriceButton = CommDKP:CreateButton("BOTTOMLEFT", content, "BOTTOMLEFT", 118, 0, "Set Price");
		f.setPriceButton:SetSize(110, W.H)
		f.setPriceButton:SetShown(false);
		f.noButton = CommDKP:CreateButton("BOTTOMRIGHT", content, "BOTTOMRIGHT", 0, 0, L["CANCEL"]);
		f.noButton:SetSize(110, W.H)

	----------------------------------
	-- AD-73 §10.3 (U-69.5): MS/OS selector row + non-blocking warning line (hidden, no growth, unless MS/OS is on)
	----------------------------------

		f.SpecRow = CreateFrame("Frame", nil, a)
		f.SpecRow:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -76)
		f.SpecRow:SetSize(346, 22)
		f.SpecRow.cdkpNoTint = true
		f.SpecSel = W.CreateSpecSelector(f.SpecRow, L["MSOS_SPEC"], function(spec)
			if f.cdkpOnSpecEdit then f.cdkpOnSpecEdit(spec) end
		end)
		f.SpecSel:SetPoint("LEFT", f.SpecRow, "LEFT", 0, 0)
		f.SpecSel:SetSpec("MS")
		f.SpecSrc = W.CreateText(f.SpecRow, "caption", nil, "LEFT", "textMuted")
		f.SpecSrc:SetPoint("LEFT", f.SpecRow, "LEFT", 172, 0)
		f.SpecSrc:SetWidth(174)
		if f.SpecSrc.SetWordWrap then f.SpecSrc:SetWordWrap(false) end
		f.SpecRow:Hide()

		local pal = core.Palette or core.Palettes.Forever
		local wc = pal.warning
		local warn = CreateFrame("Frame", nil, a)
		warn:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -104)
		warn:SetSize(346, 22)
		warn.cdkpNoTint = true
		warn.Fill = warn:CreateTexture(nil, "BACKGROUND")
		warn.Fill:SetAllPoints(warn)
		warn.Fill:SetColorTexture(unpack(pal.bg1))
		warn.Tint = warn:CreateTexture(nil, "BACKGROUND", nil, 1)
		warn.Tint:SetAllPoints(warn)
		warn.Tint:SetColorTexture(wc[1], wc[2], wc[3], 0.12)
		warn.Edges = CommDKP:CreatePixelBorder(warn, { wc[1], wc[2], wc[3], 0.55 })
		warn.Rail = warn:CreateTexture(nil, "ARTWORK")
		warn.Rail:SetPoint("TOPLEFT", warn, "TOPLEFT", 0, 0)
		warn.Rail:SetPoint("BOTTOMLEFT", warn, "BOTTOMLEFT", 0, 0)
		warn.Rail:SetWidth(3)
		warn.Rail:SetColorTexture(wc[1], wc[2], wc[3], 1)
		warn.Icon = warn:CreateTexture(nil, "OVERLAY")   -- W.GLYPH has no triangle cell: same alert texture Widgets.lua uses
		warn.Icon:SetSize(12, 12)
		warn.Icon:SetPoint("LEFT", warn, "LEFT", 9, 0)
		warn.Icon:SetTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
		warn.Text = W.CreateText(warn, "caption", nil, "LEFT", "text")
		warn.Text:SetPoint("LEFT", warn, "LEFT", 26, 0)
		warn.Text:SetPoint("RIGHT", warn, "RIGHT", -6, 0)
		if warn.Text.SetWordWrap then warn.Text:SetWordWrap(false) end
		if warn.Text.SetMaxLines then warn.Text:SetMaxLines(1) end
		warn:Hide()
		f.SpecWarn = warn

	----------------------------------
	-- AD-84 §9.6: Counts row (-104) and the Reassign From strip (-132); hidden outside `MS > OS +1`
	----------------------------------

		f.CountRow = CreateFrame("Frame", nil, a)
		f.CountRow:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -104)
		f.CountRow:SetSize(346, 22)
		f.CountBox = W.CreateCheckbox(f.CountRow, nil, L["PLUS1_COUNTS"], function()
			f.cdkpCountEdited = true
			if f.cdkpOnCountEdit then f.cdkpOnCountEdit() end
		end)
		f.CountBox:SetPoint("LEFT", f.CountRow, "LEFT", 0, 0)
		f.CountPV = W.CreateText(f.CountRow, "caption", nil, "LEFT", "textMuted")
		f.CountPV:SetPoint("LEFT", f.CountRow, "LEFT", 124, 0)
		f.CountPV:SetWidth(222)
		if f.CountPV.SetWordWrap then f.CountPV:SetWordWrap(false) end
		f.CountRow:Hide()

		f.FromRow = CreateFrame("Frame", nil, a)
		f.FromRow:SetPoint("TOPLEFT", a, "TOPLEFT", W.PAD, -132)
		f.FromRow:SetSize(346, 22)
		f.FromRow.cdkpNoTint = true
		f.FromText = W.CreateText(f.FromRow, "caption", nil, "LEFT", "textMuted")
		f.FromText:SetAllPoints(f.FromRow)
		if f.FromText.SetWordWrap then f.FromText:SetWordWrap(false) end
		f.FromRow:Hide()

	BindAwardContext(f, content)

	return f;
end

-- this also populates all the drop downs
function CommDKP:AwardConfirm(player, cost, boss, zone, loot, reassign)
	if not CommDKP:GuildCommitAllowed() then      -- AD-40 §9A C16: no Guild award window after leaving the guild
		CommDKP:Print((L.GUILDLEFTREFUSED or "You are no longer in a guild. Guild DKP was not changed: %s."):format("award " .. tostring(loot)))
		return
	end
	-- AD-86 §15 (DEF-84.1): Loot Council opens this window only to reassign a Loot Council row
	local RR = CommDKP.RollRules
	local lc = RR.IsLootCouncil(core.DB.modes)
	local old = lc and reassign and CommDKP:Index_FindRow(CommDKP:GetTable(CommDKP_Loot, true), "index", reassign) or nil
	if lc and not (old and old.lcr ~= nil) then
		CommDKP:Print(CommDKP:NonDKPBlockedText())
		return
	end
	if core.AwardConfirm then CommDKP:CancelGate(core.AwardConfirm) end   -- C15: a re-fill voids an open confirmation

	local _, itemLink, itemIcon = CommDKP:ParseItemLink(loot)	-- AD-12.3
	local curBoss, curZone, player, cost = boss, zone, player, cost
	local class;
	local PlayerList;
	local mode = core.DB.modes.mode;
	local rows = CommDKP:GetTable(CommDKP_DKPTable, true)       -- AD-63 §5.2: hoisted
	local plus1 = RR.IsPlusOne(core.DB.modes)                   -- AD-84 I-84.6: latched below into af.cdkpPlus1
	local nonDKP = plus1 or lc                                  -- AD-86 §15: the shared zero-cost layout

	if player then
		local prow = CommDKP:Index_FindRow(rows, "player", player) or CommDKP:Index_FindRowCI(rows, "player", player)
		if prow or not nonDKP then
			class = CommDKP:GetCColors(prow.class)                -- missing row errors as legacy (not in `MS > OS +1`)
		else
			class = { hex = "ffd8d0c0" }                          -- AD-84 §8.5: a PUG has no DKP row
		end
	end

	-- AD-63 §5.2 (BR-54.3): the sorted roster name list is cached until the bucket changes (identity + Index_Stamp).
	local stamp = CommDKP:Index_Stamp(rows)
	local cache = core.AwardNameCache
	if not (cache and cache.rows == rows and cache.stamp == stamp) then
		local list = {}
		for i = 1, #rows do local p = rows[i].player; if p ~= nil then list[#list + 1] = p end end
		table.sort(list, function(a, b) return a < b end)
		cache = { rows = rows, stamp = stamp, list = list }
		core.AwardNameCache = cache
		local pr = core.BidProbe; if pr then pr.awardListBuilds = (pr.awardListBuilds or 0) + 1 end
	end
	PlayerList = cache.list                                     -- read-only by contract (the menu only reads it)
	if nonDKP then                                              -- AD-84 §8.5: roster ∪ group ∪ this auction's bidders (CI de-dup), per open
		local seen, list = {}, {}
		local function Add(n)
			if type(n) ~= "string" or n == "" or (issecretvalue and issecretvalue(n)) then return end
			local k = n:lower()
			if not seen[k] then seen[k] = true; list[#list + 1] = n end
		end
		for i = 1, #PlayerList do Add(PlayerList[i]) end
		if IsInRaid and IsInRaid() then
			for i = 1, (GetNumGroupMembers and GetNumGroupMembers() or 0) do Add((GetRaidRosterInfo(i))) end
		elseif IsInGroup and IsInGroup() then
			Add(CommDKP:GetPlayerName())
			for i = 1, 4 do
				local u = "party" .. i
				if UnitExists and UnitExists(u) then Add(CommDKP:GetUnitFullName(u)) end
			end
		end
		local bs = CommDKP:BidsSubmitted_Get()
		for i = 1, #bs do Add(bs[i].player) end
		table.sort(list, function(a, b) return a < b end)
		PlayerList = list
	end

	PlaySound(850)
	core.AwardConfirm = core.AwardConfirm or AwardConfirm_Create()
	core.AwardConfirm:SetShown(true)	-- AD-11.6 ruling 3: a second click re-fills the dropdowns and keeps the window open
	core.AwardConfirm.cdkpPlus1 = plus1                        -- AD-84 I-84.6: latched when the window opens
	core.AwardConfirm.cdkpPlus1Track = RR.TrackOS(core.DB.modes)
	core.AwardConfirm.cdkpLCR = lc and old.lcr or nil          -- AD-86 §15: latched, reset on every open
	do                                                          -- AD-84 §9.6: this mode hides the DKP cost controls
		local af0, off = core.AwardConfirm, nonDKP
		af0.cost:SetShown(not off); af0.costHeader:SetShown(not off); af0.costFooter:SetShown(not off)
		DD:UIDropDownMenu_SetWidth(af0.player, off and 200 or 150)
		af0.TitleLabel:SetText((nonDKP and reassign) and L["PLUS1_REASSIGN_TITLE"] or L["CONFAWARD"])
	end

	if not nonDKP and (mode == "Static Item Values" or mode == "Roll Based Bidding" or (mode == "Zero Sum" and core.DB.modes.ZeroSumBidType == "Static")) then
		core.AwardConfirm.setPriceButton:SetShown(true);
	elseif nonDKP then
		core.AwardConfirm.setPriceButton:SetShown(false);
	end

	--core.AwardConfirm.player:SetText("|c"..class.hex..player.."|r")
	core.AwardConfirm.lootIcon:SetTexture(itemIcon)
	core.AwardConfirm.loot:SetText(loot)
	core.AwardConfirm.cost:SetNumber(cost)
	core.AwardConfirm.cost:SetScript("OnKeyUp", function(self)
		cost = self:GetNumber();
		if core.AwardConfirm.ReviseAward then core.AwardConfirm:ReviseAward("cost", cost) end
	end)
	if core.AwardConfirm.FillTeam then core.AwardConfirm:FillTeam(loot, player, cost, lc) end   -- AD-42 §6.5
	core.AwardConfirm.costFooter:SetText("DKP")
	--core.AwardConfirm.boss:SetText(boss.." in "..zone)

	-----
	-- team drop down initialization
	-----

	core.AwardConfirm.team:SetScript("OnEnter", 
		function(self) 
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
			GameTooltip:SetText(L["TEAMCURRENTLIST"], 0.25, 0.75, 0.90, 1, true);
			GameTooltip:AddLine(L["WARNING"], 1.0, 0, 0, true);
			GameTooltip:AddLine(L["TEAMCURRENTLISTDESC3"], 1.0, 1.0, 1.0, true);
			GameTooltip:Show();
		end
	)
	core.AwardConfirm.team:SetScript("OnLeave",
		function(self)
			GameTooltip:Hide()
		end
	)

	-- Create and bind the initialization function to the dropdown menu
		DD:UIDropDownMenu_Initialize(core.AwardConfirm.team, 
			function(self, level, menuList)
				
				local dropDownMenuItem = DD:UIDropDownMenu_CreateInfo()
				dropDownMenuItem.func = self.SetValue
			
				teamList = CommDKP:GetGuildTeamList()

				for i=1, #teamList do
					dropDownMenuItem.disabled = true
					dropDownMenuItem.text = teamList[i][2]
					dropDownMenuItem.arg1 = teamList[i][2] -- name
					dropDownMenuItem.arg2 = teamList[i][1] -- index
					dropDownMenuItem.checked = teamList[i][1] == tonumber(CommDKP:GetCurrentTeamIndex())
					dropDownMenuItem.isNotRadio = true
					DD:UIDropDownMenu_AddButton(dropDownMenuItem)
				end
			end
		)
		-- Show which team is currently the current one
		DD:UIDropDownMenu_SetText(core.AwardConfirm.team, CommDKP:GetCurrentTeamName())
	
	if player then
		DD:UIDropDownMenu_SetText(core.AwardConfirm.player, "|c"..class.hex..player.."|r")
	else
		DD:UIDropDownMenu_SetText(core.AwardConfirm.player, "")
	end
	PaintGuestWinner(core.AwardConfirm, player)

	-- AD-12.6: flat list for small rosters, range submenus (with a correct checkmark) above FLAT_MAX.
	local FLAT_MAX = 25
	local function PlayerColorHex(name)
		if nonDKP and not CommDKP:Index_FindRowCI(rows, "player", name) then return "ffd8d0c0" end   -- AD-84 §8.5: non-roster
		if CommDKP.ClassHexFor then return CommDKP:ClassHexFor(name, rows) end   -- AD-63 §5.2: O(1) via the AD-55 CI index
		return "ff444444"
	end

	DD:UIDropDownMenu_Initialize(core.AwardConfirm.player, function(self, level, menuList)
		local filterName = DD:UIDropDownMenu_CreateInfo()
		filterName.func = self.SetValue

		if #PlayerList <= FLAT_MAX then
			if (level or 1) == 1 then
				for i = 1, #PlayerList do
					local name = PlayerList[i]
					local colored = "|c"..PlayerColorHex(name)..name.."|r"
					filterName.text, filterName.arg1, filterName.arg2, filterName.checked, filterName.isNotRadio = colored, name, colored, name == player, true
					DD:UIDropDownMenu_AddButton(filterName)
				end
			end
			return
		end

		local ranges = {1}
		while ranges[#ranges] < #PlayerList do
			table.insert(ranges, ranges[#ranges]+20)
		end

		if (level or 1) == 1 then
			local numSubs = ceil(#PlayerList/20)
			for i=1, numSubs do
				local min, max = (i*20)-19, i*20
				if max > #PlayerList then max = #PlayerList end
				local inRange = false
				for j = min, max do
					if PlayerList[j] == player then inRange = true; break end
				end
				filterName.text, filterName.checked, filterName.menuList, filterName.hasArrow = strsub(PlayerList[min], 1, 1).."-"..strsub(PlayerList[max], 1, 1), inRange, i, true
				DD:UIDropDownMenu_AddButton(filterName)
			end
		else
			for i=ranges[menuList], ranges[menuList]+19 do
				if PlayerList[i] then
					local colored = "|c"..PlayerColorHex(PlayerList[i])..PlayerList[i].."|r"
					filterName.text, filterName.arg1, filterName.arg2, filterName.checked, filterName.isNotRadio = colored, PlayerList[i], colored, PlayerList[i] == player, true
					DD:UIDropDownMenu_AddButton(filterName, level)
				end
			end
		end
	end)

	-- AD-12.5: ZONE and BOSS dropdowns driven by the static catalog + discovered encounters.
	local function SetBossText()  DD:UIDropDownMenu_SetText(core.AwardConfirm.bossDropDown, curBoss or "") end
	local function SetZoneText()  DD:UIDropDownMenu_SetText(core.AwardConfirm.zoneDropDown, curZone or "") end
	SetBossText(); SetZoneText()

	-- BOSS: level 1 = bosses of curZone, then recent kills, then an "All Raids" section whose zones open level 2.
	DD:UIDropDownMenu_Initialize(core.AwardConfirm.bossDropDown, function(self, level, menuList) CommDKP:PopulateBossDropdown(self, level, menuList, curBoss, curZone) end)

	-- ZONE: flat list of every zone.
	DD:UIDropDownMenu_Initialize(core.AwardConfirm.zoneDropDown, function(self, level, menuList)
		local info = DD:UIDropDownMenu_CreateInfo()
		info.func, info.isNotRadio = self.SetValue, true
		local extra = { curZone, core.CurrentRaidZone }
		for _, z in pairs(core.RecentZones or {}) do extra[#extra + 1] = z end
		for _, z in ipairs(CommDKP:GetAwardZoneNames(extra)) do
			info.text, info.arg1, info.checked = z, z, z == curZone
			DD:UIDropDownMenu_AddButton(info)
		end
	end)

	-- AD-73 §10.3: MS/OS selector, bid source, default and non-blocking warning.
	local af, T = core.AwardConfirm, CommDKP.SpecTier
	local function BidNum(v) return tonumber(v) or tonumber(tostring(v):match("^%-?[%d%.]+")) or 0 end
	af.cdkpMsOs = not lc and (T.Enabled(core.DB.modes) or plus1)   -- AD-84: forced on in `+1`; AD-86: off in LC
	af.cdkpSpecEdited = false
	af.cdkpCountEdited = false
	af.cdkpOnSpecEdit = nil
	local src = { names = {}, topMS = nil }
	af.cdkpBidSrc = src
	local origSpec, oldRow
	local P1 = CommDKP.PlusOne
	local p1Key = plus1 and P1.TeamKey(af.cdkpCtx) or nil
	if af.cdkpMsOs then
		-- one O(B) pass. A reassign reads the loot row's STORED list, never Bids_Submitted (it may belong to another auction).
		local list, nameKey, valKey
		if reassign then
			local row = CommDKP:Index_FindRow(CommDKP:GetTable(CommDKP_Loot, true), "index", reassign)
			oldRow = row
			if row then
				origSpec = T.Norm(row.spec)
				if row.bids then list, nameKey, valKey = row.bids, "bidder", "bid"
				elseif row.rolls then list, nameKey, valKey = row.rolls, "bidder", "roll"
				elseif row.dkp then list, nameKey, valKey = row.dkp, "bidder", "dkp" end
			end
		else
			list, nameKey = CommDKP:BidsSubmitted_Get(), "player"
		end
		for i = 1, #(list or {}) do
			local e = list[i]
			local nm = type(e) == "table" and e[nameKey]
			if type(nm) == "string" then
				local sp = T.Norm(e.spec) or "MS"
				src.names[nm:lower()] = sp
				if sp == "MS" then
					local v = e[valKey or "bid"] or e.roll or e.dkp
					local n = BidNum(v)
					if not src.topMS or n > src.topMS.num then
						-- RF-1: entry kind picks the warning text (bid / roll / static balance)
						local kind = valKey or (e.bid ~= nil and "bid") or (e.roll ~= nil and "roll") or "dkp"
						local shown = v
						if kind == "roll" and not valKey then shown = tostring(e.roll) .. (e.range or "") end
						src.topMS = { name = nm, value = shown, num = n, kind = kind, p1 = e.p1 }
					end
				end
			end
		end
	end

	local function RefreshSpecWarn()
		local top = src.topMS
		local show = af.cdkpMsOs and af.SpecSel:GetSpec() == "OS" and top ~= nil and player ~= nil
			and not (CommDKP.SamePlayer and CommDKP:SamePlayer(top.name, player) or top.name == player)
		if show then
			local wc = (core.Palette or core.Palettes.Forever).warning
			local hex = ("|cff%02x%02x%02x"):format(wc[1] * 255, wc[2] * 255, wc[3] * 255)
			local nmS, vS = W.StripEscapes(top.name), W.StripEscapes(tostring(top.value))
			local body
			if plus1 then
				local n = tonumber(top.p1) or P1.Count(p1Key, top.name, "MS")
				body = L["PLUS1_WARN_BODY"]:format(nmS, n)
			elseif top.kind == "roll" then body = L["MSOS_WARN_BODY_ROLL"]:format(nmS, vS)
			elseif top.kind == "dkp" then body = L["MSOS_WARN_BODY_STATIC"]:format(nmS)
			else body = L["MSOS_WARN_BODY"]:format(nmS, vS) end
			af.SpecWarn.Text:SetText(hex .. L["MSOS_WARN"] .. "|r " .. body)
		end
		af.SpecWarn:SetShown(show and true or false)
		SetAwardGrow(af, af.cdkpMsOs, show, plus1, af.cdkpFrom)
	end
	-- AD-84 §9.6: Counts as +1 (default, disabled state, preview) and the Reassign From strip
	local function RefreshCounts()
		if not plus1 then af.CountRow:Hide(); af.FromRow:Hide(); af.cdkpFrom = false; return end
		local sp = af.SpecSel:GetSpec() or "MS"
		local osFree = sp == "OS" and not af.cdkpPlus1Track
		if osFree then
			af.CountBox:SetChecked(false); af.CountBox:Disable()   -- O-81.4: no OS counter exists
		else
			af.CountBox:Enable()
			if not af.cdkpCountEdited then
				local on = true
				if sp == "OS" then on = af.cdkpPlus1Track and true or false end
				if oldRow and oldRow.p1c ~= nil and sp == origSpec then on = oldRow.p1c == 1 end
				af.CountBox:SetChecked(on)
			end
		end
		local n = player and P1.Count(p1Key, player, sp) or 0
		local pv = ""
		if player then
			if osFree then pv = L["PLUS1_PV_OSFREE"]
			elseif af.CountBox:GetChecked() then pv = L["PLUS1_PV_COUNT"]:format(W.StripEscapes(player), sp, n, n + 1)
			else pv = L["PLUS1_PV_FREE"]:format(sp, n) end
		end
		af.CountPV:SetText(pv)
		af.CountRow:Show()
		local from = false
		if reassign and oldRow and oldRow.p1c == 1 and type(oldRow.player) == "string" then
			local osp = origSpec or "MS"
			local on = P1.Count(p1Key, oldRow.player, osp)
			af.FromText:SetText(L["PLUS1_FROM"]:format(W.StripEscapes(oldRow.player), osp, on, on > 0 and on - 1 or 0))
			from = true
		end
		af.cdkpFrom = from
		af.FromRow:ClearAllPoints()
		af.FromRow:SetPoint("TOPLEFT", af.AwardCard.Body, "TOPLEFT", W.PAD, -132)
		af.FromRow:SetShown(from)
	end
	af.cdkpOnCountEdit = function() RefreshCounts() end
	local function ApplySpecDefault()
		local sp = player and src.names[player:lower()]
		if sp then
			af.SpecSel:SetSpec(sp); af.SpecSrc:SetText(L["MSOS_SRC_BID"])
		else
			af.SpecSel:SetSpec(reassign and origSpec or "MS"); af.SpecSrc:SetText(L["MSOS_SRC_DEFAULT"])
		end
	end
	af.cdkpOnSpecEdit = function()
		af.cdkpSpecEdited = true
		af.SpecSrc:SetText(L["MSOS_SRC_EDITED"])
		RefreshCounts()
		RefreshSpecWarn()
	end
	af.SpecRow:SetShown(af.cdkpMsOs and true or false)
	if af.cdkpMsOs then ApplySpecDefault() end
	RefreshCounts()
	RefreshSpecWarn()

	function core.AwardConfirm.player:SetValue(newValue, arg2) 	---- PLAYER dropdown function
		if player ~= newValue then player = newValue end
		if af.cdkpMsOs then
			if not af.cdkpSpecEdited then ApplySpecDefault() end
			RefreshCounts()
			RefreshSpecWarn()
		end
		DD:UIDropDownMenu_SetText(core.AwardConfirm.player, arg2)
		PaintGuestWinner(af, player)
		if core.AwardConfirm.ReviseAward then core.AwardConfirm:ReviseAward("player", player) end
		DD:CloseDropDownMenus()
	end

	-- arg2 = zone when the boss was picked from an "All Raids" submenu; otherwise the zone is unchanged.
	-- AD-11.4: SetValue must not use self (buttons call it with the button as self).
	function core.AwardConfirm.bossDropDown:SetValue(newValue, zone)
		curBoss = newValue
		if zone and zone ~= curZone then curZone = zone; SetZoneText() end
		SetBossText(); DD:CloseDropDownMenus()
	end

	function core.AwardConfirm.zoneDropDown:SetValue(newValue)
		curZone = newValue
		local names, seen = CommDKP:GetZoneBossNames(newValue)
		if #names > 0 and not (curBoss and seen[curBoss]) then curBoss = names[1]; SetBossText() end
		SetZoneText(); DD:CloseDropDownMenus()
	end

	core.AwardConfirm.yesButton:SetScript("OnClick", function()         -- Run when "Yes" is clicked
		if not player then
			StaticPopupDialogs["AWARD_VALIDATE"] = {
				text = L["PLAYERVALIDATE"],
				button1 = L["OK"],
				timeout = 0,
				whileDead = true,
				hideOnEscape = true,
				preferredIndex = 3,
			}
			CommDKP:ShowPopupOverFloaters("AWARD_VALIDATE", core.AwardConfirm)
		else
			-- AD-40 §7.3: the award as clicked; the window stays editable while a confirmation is up
			local winner, price, boss, zone = player, cost, curBoss, curZone
			local spec = core.AwardConfirm.cdkpMsOs and core.AwardConfirm.SpecSel:GetSpec() or nil   -- AD-73: GateCommit snapshot
			local p1                                                                                   -- AD-84 §8.6: snapshot
			if core.AwardConfirm.cdkpPlus1 then
				local counted = core.AwardConfirm.CountBox:GetChecked() and 1 or 0
				if spec == "OS" and not core.AwardConfirm.cdkpPlus1Track then counted = 0 end
				p1 = { p1c = counted }
				price = 0
			end
			if core.AwardConfirm.cdkpLCR then p1 = { lcr = core.AwardConfirm.cdkpLCR }; price = 0 end   -- AD-86 §15
			CommDKP:GateCommit{
				action = "loot.award",
				owner = core.AwardConfirm,
				describe = p1 and ("award %s to %s"):format(tostring(loot), tostring(winner))
					or ("award %s to %s for %s DKP"):format(tostring(loot), tostring(winner), tostring(price)),
				commit = function()
					AwardItem(winner, price, boss, zone, loot, reassign, spec, p1)
					core.AwardConfirm:SetShown(false)
				end,
			}
		end

		PlaySound(851)
	end)
	core.AwardConfirm.noButton:SetScript("OnClick", function()          -- Run when "No" is clicked
		PlaySound(851)
		core.AwardConfirm:SetShown(false)
	end)
	core.AwardConfirm.setPriceButton:SetScript("OnClick", function()          -- Run when "Set Price" is clicked
		SetItemPrice(cost, loot)
		PlaySound(851)
		core.AwardConfirm:SetShown(false)
	end)
end
