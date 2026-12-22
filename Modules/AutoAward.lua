local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

function CommDKP:AutoAward(phase, amount, reason) -- phase identifies who to award (1=just raid, 2=just standby, 3=both)
	local RR = CommDKP.RollRules; if RR and RR.IsNonDKP and RR.IsNonDKP(core.DB.modes) then return end   -- AD-86 §15 (DEF-84.3)
	local tempList = "";
	local tempList2 = "";
	local curTime = time();
	local curOfficer = CommDKP:GetPlayerName()
	if not curOfficer then return end  -- AD-10.4

	if CommDKP:CheckRaidLeader() then -- only allows raid leader to disseminate DKP
		CommDKP:GateCommit{
			action = "dkp.adjust",
			automated = true,
			describe = ("%s DKP boss bonus (%s)"):format(tostring(amount), tostring(reason)),
			commit = function()
				local rows = CommDKP:GetTable(CommDKP_DKPTable, true)
				local hist = CommDKP:GetTable(CommDKP_DKPHistory, true)
				local standby = CommDKP:GetTable(CommDKP_Standby, true)
				local OnlineOnly, limitToZone = core.DB.modes.OnlineOnly, core.DB.modes.SameZoneOnly
				local myZone = GetRealZoneText()
				local list1, list2 = {}, {}

				-- AD-56 §6: one raid snapshot pass (replaces both legacy 40-loops + raidParty string)
				local raid, inRaid = {}, {}
				for i=1, 40 do
					local tempName, _rank, _subgroup, _level, _class, _fileName, zone, online = GetRaidRosterInfo(i)
					tempName = tempName and CommDKP:NormalizeName(tempName)	-- AD-15.3(a)
					if tempName then
						raid[#raid+1] = { tempName, zone, online }
						inRaid[tempName] = true
					end
				end

				if phase == 1 or phase == 3 then
					for i=1, #raid do
						local r = raid[i]
						local name = r[1]
						local row = CommDKP:Index_FindRowCI(rows, "player", name)
						if row and (not OnlineOnly or r[3]) and (not limitToZone or r[2] == myZone) then
							row.dkp = row.dkp + amount
							row.lifetime_gained = row.lifetime_gained + amount
							list1[#list1+1] = name
						end
					end
				end

				if #standby > 0 and core.DB.DKPBonus.AutoIncStandby and (phase == 2 or phase == 3) then
					-- AD-15.3(b): whole-name membership via inRaid
					for i=1, #standby do
						local p = standby[i].player
						if not inRaid[p] then
							local row = CommDKP:Index_FindRowCI(rows, "player", p)
							if row then
								row.dkp = row.dkp + amount
								row.lifetime_gained = row.lifetime_gained + amount
							end
							list2[#list2+1] = p
						end
					end
					local standbyBefore = #standby   -- AD-36.7 (BR-28.21b)
					local i = 1
					while i <= #standby do
						if standby[i] and inRaid[standby[i].player] then
							table.remove(standby, i)
						else
							i=i+1
						end
					end
					if #standby < standbyBefore then   -- pruned: same snapshot as TableFunctions.lua
						CommDKP.Sync:SendData("CommDKPStand", standby)
					end
				end

				tempList = #list1 > 0 and (table.concat(list1, ",") .. ",") or ""
				tempList2 = #list2 > 0 and (table.concat(list2, ",") .. ",") or ""

				if tempList ~= "" or tempList2 ~= "" then
					if (phase == 1 or phase == 3) and tempList ~= "" then
						local newIndex = curOfficer.."-"..curTime
						local entry = {players=tempList, dkp=amount, reason=reason, date=curTime, index=newIndex}
						tinsert(hist, 1, entry)
						CommDKP:Index_NoteInsert(hist, entry, 1)
						CommDKP.Sync:SendData("CommDKPBCastMsg", L["RAIDDKPADJUSTBY"].." "..amount.." "..L["FORREASON"]..": "..reason)
						CommDKP.Sync:SendData("CommDKPDKPDist", hist[1])
					end
					if (phase == 2 or phase == 3) and tempList2 ~= "" then
						local newIndex = curOfficer.."-"..curTime+1
						local entry = {players=tempList2, dkp=amount, reason=reason.." (Standby)", date=curTime+1, index=newIndex}
						tinsert(hist, 1, entry)
						CommDKP:Index_NoteInsert(hist, entry, 1)
						CommDKP.Sync:SendData("CommDKPBCastMsg", L["STANDBYADJUSTBY"].." "..amount.." "..L["FORREASON"]..": "..reason)
						CommDKP.Sync:SendData("CommDKPDKPDist", hist[1])
					end

					if CommDKP.ConfigTab6.history and CommDKP.ConfigTab6:IsShown() then
						CommDKP:DKPHistory_Update(true)
					end
					CommDKP:DKPTable_Update()
				end
			end,
		}
	end
end
