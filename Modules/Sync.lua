local _, core = ...;
local _G = _G;
local CommDKP = core.CommDKP;
local L = core.L;

function CommDKP_Profile_Create(player, dkp, gained, spent, teamIndex)
	local _teamIndex = teamIndex or core.DB.defaults.CurrentTeam;
	local tempName, tempClass
	local guildSize = GetNumGuildMembers();
	local class = "NONE"
	local dkp = dkp or 0
	local gained = gained or 0
	local spent = spent or 0
	local created = false
	player = CommDKP:NormalizeName(player) or player		-- AD-15.2(c): every inserted row stores the canonical name

	for i=1, (guildSize or 0) do
		tempName,_,_,_,_,_,_,_,_,_,tempClass = GetGuildRosterInfo(i)
		tempName = CommDKP:StripRealm(tempName)			-- AD-9.6: realm suffix optional; nil entries skipped
		if tempName and CommDKP:SamePlayer(tempName, player) then
			class = tempClass
			local row = { player=player, lifetime_spent=spent, lifetime_gained=gained, class=class, dkp=dkp, rank=10, spec=L["NOSPECREPORTED"], role=L["NOROLEDETECTED"], rankName="None", previous_dkp=0, version="Unknown", }
			CommDKP:HydratePlayerRow(row)					-- AD-26.4.2 P5: heal from known meta (BR-18.3)
			table.insert(CommDKP:GetTable(CommDKP_DKPTable, true, _teamIndex), row)

			CommDKP:FilterDKPTable(core.currentSort, "reset")
			CommDKP:ClassGraph_Update()
			created = true
			break
		end
	end

	if not created and (IsInRaid() or IsInGroup()) then 	-- if player not found in guild, checks raid/party
		-- AD-15.2(c): raid via GetRaidRosterInfo; party via party1..N (First+Last rule), names realm-stripped.
		local inRaid = IsInRaid()
		local count = inRaid and (GetNumGroupMembers() or 0) or (GetNumSubgroupMembers() or 0)

		for i=1, count do
			if inRaid then
				tempName,_,_,_,_,tempClass = GetRaidRosterInfo(i)
			else
				tempName = CommDKP:GetUnitFullName("party"..i)
				tempClass = tempName and select(2, UnitClass("party"..i)) or nil
			end
			tempName = CommDKP:StripRealm(tempName)
			if tempName and CommDKP:SamePlayer(tempName, player) then
				if not CommDKP:Table_Search(CommDKP:GetTable(CommDKP_DKPTable, true, _teamIndex), player, "player") then
					local row = { player=player, class=tempClass, dkp=dkp, previous_dkp=0, lifetime_gained=gained, lifetime_spent=spent, rank=10, rankName="None", spec=L["NOSPECREPORTED"], role=L["NOROLEDETECTED"], version="Unknown", }
					CommDKP:HydratePlayerRow(row)			-- AD-26.4.2 P5
					tinsert(CommDKP:GetTable(CommDKP_DKPTable, true, _teamIndex), row)
					CommDKP:FilterDKPTable(core.currentSort, "reset")
					CommDKP:ClassGraph_Update()
					created = true
					break
				end
			end
		end
	end

	if not created then
		local row = { player=player, class=class, dkp=dkp, previous_dkp=0, lifetime_gained=gained, lifetime_spent=spent, rank=10, rankName="None", spec=L["NOSPECREPORTED"], role=L["NOROLEDETECTED"], version="Unknown", }
		CommDKP:HydratePlayerRow(row)						-- AD-26.4.2 P5
		tinsert(CommDKP:GetTable(CommDKP_DKPTable, true, _teamIndex), row)
	end

	return created
end
