# CommunityDKP Forever

CommunityDKP Forever is an in-game loot and DKP addon for **World of Warcraft: Forever**. It runs bids, rolls and loot calls, records who got what, and tracks DKP and raid attendance.

It supports **both DKP and Non-DKP looting modes**, six in total:

- **DKP modes (4):** Minimum Bid Values, Static Item Values, Roll Based Bidding and Zero Sum.
- **Non-DKP modes (2):** **MS > OS +1** and **Loot Council**.

Switching modes never wipes your stored DKP. The Non-DKP modes hide the DKP tabs and controls until you switch back.

Community Teams give you a second way to run it, for any group you put together, in a guild or not. Your guild's own raids still run in **Guild Mode**. The two sit side by side on the main window, each with its own roster, points and history.

Endorsed by \<Cult of the Boar\> (RP Alliance).

![Roster window](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/roster-window.png)

---

## Features at a Glance

### Six looting modes

Pick one in **Looting Modes** (`/dkp modes` or `/dkp lootmodes`). Switching modes keeps your DKP, loot history and +1 counts.

**DKP modes (4)**

| Mode | How it works |
|---|---|
| **Minimum Bid Values** | Each item has a minimum bid. Players bid DKP and the officer picks the winner, usually the highest bid. |
| **Static Item Values** | Every item has a set price. Players say they want it and the officer picks who gets it. |
| **Roll Based Bidding** | Players `/random` within a range based on their DKP. Highest roll wins. |
| **Zero Sum** | DKP spent on an item goes into a bank and is paid back out to the group, so the total DKP stays the same. |

**Zero Sum** also has a **Roll** bid method. Players roll against their DKP balance, and the highest roll wins. Only the winner pays the item's flat DKP value into the Zero Sum bank. Losing rolls cost nothing. It works in Guild Mode and in Community Teams.

**Non-DKP modes (2)**

| Mode | How it works |
|---|---|
| **MS > OS +1** | Main Spec always beats Off Spec. Among Main Spec rollers, the lowest +1 count wins, then the highest roll. Your DKP stays put. |
| **Loot Council** | Raiders pick BiS, Major, Minor, Off Spec or Pass. The council votes, and the Master Looter awards the item. No DKP is spent. |

**MS > OS +1** is for raid-style loot. Each Main Spec win adds an MS +1. Players roll `/roll 100` for MS and `/roll 99` for OS, with or without the addon. Each Community Team and guild keeps its own +1 counts.

**Track separate OS +1** is off by default. Turn it on in Looting Modes to count Off Spec wins as an OS +1 too. While it's off, Off Spec wins are free.

**Under MS > OS +1, the DKP tools step back.** Adjust DKP becomes **Adjust +1**, with Post +1s and Reset +1s. Pricing becomes **Disenchants**, with no DKP column. DKP History hides, and the DKP award and cost cards in Options hide. DKP chat commands and boss kill awards pause. Your DKP stays put, and switching back brings everything back.

**Loot Council** is for gear-based loot. Raiders pick BiS, Major, Minor, Off Spec or Pass. Your equipped items for that slot go with your pick, so the council can compare them. Council members vote in **Council Voting**. Officers add council members in Team Information or from the roster right-click menu. Players without the addon can whisper `!lc` with their pick and a short note, such as `!lc bis`. An optional tiebreak roll is off by default. It can be **Auto roll** or **Players /roll**. Each candidate's loot count for the last 30 days shows, so the council can see who has had loot lately. The DKP column on the roster hides while Loot Council is on, and Loot History shows the award reason.

**Main Spec / Off Spec bidding** works in every looting mode. Bidders choose MS or OS with each bid, and MS always outranks OS. By whisper, `!bid os 50` works too. Turn it off under Looting Modes if you don't want it.

### Loot Drops window

When a boss drops loot, the Loot Drops window opens by itself. This only happens when your group is on Master Loot and you are the Master Looter. A 5-man on Group Loot won't open it. Officers can still start bids with `/dkp bid` or **Alt+Shift** on an item. `/dkp bid` opens the window that fits your current looting mode.

1. The items show up as links, under your Guild or Community Team theme, with the Master Looter at the bottom.
2. An officer clicks **Open Bidding** on an item to start bids, or **Skip** to pass on it. **DE** sends it to disenchant without starting a bid.
3. Each item shows a live countdown, then the winner, or **No bids** if nobody bid.
4. Ten seconds after every item is settled, the window closes.

To see it again, right-click the minimap button and pick **Loot Drops**, or type `/dkp loot`. It shows your last boss's drops for your current Guild or Team until the next boss drops something.

Loot shows the real name of the mob that dropped it. When you kill a boss in a dungeon or raid the addon hasn't seen before, it saves the instance and its bosses to your boss lists for you. Regular mobs stay in `Recent Kills`. Once your bid or roll is accepted, `Submit Bid` and `Loot Drops` show `Bid accepted: N DKP` or `Roll accepted: N (lo-hi)`. A refused bid shows its reason in the window. A bid sent during an encounter says it was not sent, and a bid nobody confirms shows as **Not confirmed**, so you always know where it stands.

If you want players without the addon to see the drops too, turn on **Raid/Party Loot Announcements** in Looting Modes. It's off by default, and addon users don't get the duplicate chat lines.

### Multiple copies of one item (xN)

When a boss drops two or more of the same item, such as two identical tier tokens, the addon runs one auction for all of them. The Loot Master sees the copy count and can change it until bidding starts. Bidders see it too, such as `x2` in the announcement.

- **Proposed winners.** The addon suggests one winner per copy, in the order your looting mode already uses. Each copy's price follows the **Winner price** rule you pick.
- **Confirm before anything is awarded.** The Winners panel lets the Loot Master change a winner, add or remove one, or edit a price. Warnings flag ties, copies with no winner, prices outside the minimum or maximum, and a player who would win twice. A warning never blocks an award.
- **One record per copy.** Each copy is its own loot and DKP history entry, so you can reassign or delete one without touching the others. Copies nobody wins stay in Loot Drops.
- **All six looting modes.** In Loot Council the council picks up to the copy count, and each winner can have their own reason.

The settings live under **Looting Modes**, in the **Multiple Copies (xN)** card: the winner price, MS / OS prices, and whether one player can win more than one copy. Officers set them once, and they apply to the whole guild or Community Team.

### Community Teams

Community Teams sit next to Guild Mode on the main window. Switch between the two with the tabs, and each keeps its own roster, DKP and history.

| Community Teams View | Manage Team Tab |
|---|---|
| ![Community Teams View](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/mode-tabs-guild-and-community.png) | ![Manage Team Tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/community-manage-team.png) |

### Community Teams roster and bidding

In a Community Team, each roster row shows whether the player is **On team**, **Not joined yet**, or **!bid only**. Hover over a state to see what it means. A player who leaves a team keeps showing **On team** until you remove them from the roster.

Officers can right-click a player who isn't joined yet, or a selection of them, and choose **Invite to team**. **Invite all not joined** sends an invite to everyone on the roster who isn't joined yet. If an invite can't reach someone, the officer gets the team code to copy, plus a **Whisper invite** button that sends a plain-language whisper explaining how to join.

The roster `Rank` column and the bidder lists in `Bidding` and `Submit Bid` show `Leader`, `Officer` or `Member`. Hover over a rank to see the exact role, such as `Co-Leader` or `Master Looter`. Team members who are grouped together also share their `Spec`, `Role` and addon `Version` with each other.

### Community Teams sync

Team data keeps itself up to date. Grouped teammates sync in the background, and the dot in the team bar shows how fresh your copy is. Out of a group, your addon asks officers it can see are online. **Sync Now** in the team bar asks any reachable officer. The [Community Teams Syncing](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Syncing) page explains each status.

### Guild Guest Pass

Guild Mode is for your guild's members. If someone raids with your guild's team but isn't in the guild, an officer can give them a **Guest Pass** for that one team. Guild members stay in Guild Mode as before, and nobody gets a separate copy of the team.

- **Granting a pass.** Officers open **Guest Access** from the team's Team Overview. They can send a direct invite, or share a Guest Join Code that the player redeems. An officer always approves the request, and up to three officers can handle them.
- **What guests see.** The team appears in their Community Teams list with a **Guild Guest** badge and the guild's name, such as `Thursday Kara · <Guild Name>`. They see the roster, standings, DKP and loot history, prices, looting mode and Raiding Schedule. Officer notes and every edit, award and auction control stay hidden.
- **Roster icons.** Officers see a teal banner next to players with an active pass, and a muted icon for invites still waiting on the roster.
- **Raid nights.** Guests take part in the team's live raids. They can bid, roll and send Loot Council responses. Only council members vote.
- **Ending a pass.** Removing a guest from the roster, deleting their Guest Team, or joining the guild ends the pass. Deleting a Guest Team leaves the team's roster as it is.

### Team Overview, team message and Raiding Schedule

Every Community Team and every guild has a **Team Overview** tab at the top of the side rail, above Filters. It shows the team's message of the day, its Raiding Schedule and its officers.

- **Community Teams:** The Team Leader and Co-Leaders see **Manage Team** in that spot, and write the message and schedule there. Everyone else sees **Team Overview**, which is read-only. Only the Team Leader can change the Team Officers.
- **Guild Mode:** Team Overview follows the Raid Team you pick in its dropdown. Guild Officers and the Guild Leader can edit that team's Raiding Schedule, and changes reach online guildmates on their own. Raiders see it read-only.

Each player chooses whether team message updates print to their chat when they log in or when the message changes.

The Raiding Schedule has up to 3 weekly raid slots. Each used slot has a day, a start time, a length and an optional label, and the schedule has one optional note. Times are in server time. The Length box takes whole or decimal hours, so `3`, `3:30` and `3.5` all work. When you leave the box, `3.5` is rewritten as `3:30`. `Tab` and `Shift+Tab` move between the fields, and picking a day from the dropdown moves the cursor into Start.

The [Team Overview and Raiding Schedules](https://github.com/Vapok/CommunityDKPForever/wiki/Team-Overview-and-Raiding-Schedules) page has the details.

### WoW Calendar raid markers

Raid teams with a schedule show on the WoW Calendar. Guild raid teams appear in gold, and Community Teams use the team's accent colour. The markers sit above the holiday artwork, and hovering a day lists its raids with their times.

Click a marker to open the **Raid Detail** panel beside the Calendar. It shows the raid's slots and note, plus the team officers for Community Teams. If a day has more than one raid, pick one from the list. **Open Team Overview** takes you straight to that team's tab.

The markers are only a view. Nothing is added to the server's Calendar, and no events or invites are created.

Under **Options**, the **WoW Calendar** section turns the raid markers on or off and picks the time format. 12-hour time is the default, such as `8 PM` or `8:30 PM`. 24-hour time shows `20:00`. The Raiding Schedule editor always uses 24-hour time.

### Minimap menu

Right-click the minimap button for **Open DKP Window**, **General Options**, **Looting Modes**, **Loot Drops**, and **Pending Invites** (only when you have invites waiting). **Loot Drops** is greyed out until a boss has dropped something.

Closed a bidding or council window? The menu lists the **Bid or Roll Window**, **Auction Window**, **Loot Response** and **Council Voting**, so you can bring it back. Officers in Zero Sum mode also get **Zero Sum Bank**, which opens the bank on its own, even when nothing is up for bid. In Loot Council or MS > OS +1 with nothing to bid on, `/dkp bid` says **Nothing to bid on.**

### Looting Modes

Looting Modes holds the rules for how loot is handled, including the Multiple Copies (xN) settings for drops of more than one copy. The strip at the top shows what's active, and a marker when you have unsaved changes. Officers change rules, then click **Save** to send them out, or **Discard** to drop the edits. In Guild Mode, officer changes and DKP history also catch up between online guildmates, so a late login still gets up to date.

### Slash commands

| Command | What it does |
|---|---|
| `/dkp` | Opens the main window. |
| `/dkp bid` | Opens the bidding window for your current looting mode. |
| `/dkp loot` (or `/dkp lootdrops`) | Opens the Loot Drops window with your last boss's drops. |
| `/dkp modes` (or `/dkp lootmodes`) | Opens Looting Modes. |

Players can also whisper `!dkp` to an officer who runs the addon to get their DKP balance. Full-width `！dkp` works the same way.

The wiki's Commands and FAQ page lists the rest.

### The main window (`/dkp`)

The **Team Roster** is on the left. The tabs down the right-hand side change what shows in the right panel.

| Tab | What it's for |
|---|---|
| **Team Overview** | The team's message of the day, Raiding Schedule and officers. In Community Teams, Team Leaders and Co-Leaders see **Manage Team** here instead, where they edit those items. In Guild Mode, it shows the Raid Team picked in its dropdown. |
| **Filters** | Search the roster and filter it by class, group, online status or raid membership. A class distribution graph sits underneath. |
| **Adjust DKP** | Boss kill bonuses, the Raid Timer, manual adjustments, weekly decay and Zero Sum payouts. Under MS > OS +1 this becomes **Adjust +1**. |
| **Manage Team Roster** | Add and remove players, set up raid teams, and set the officer whitelist. |
| **Options** | Default bonus amounts, minimum and maximum bids (including Recipes and Tier Tokens), bid timer, window scale and accent colors. Badges show which settings are shared with your Guild or Team and which only affect you. The WoW Calendar section sits here too. The **Guild crest watermark** checkbox under General turns the faint guild crest behind Guild Mode windows on or off. |
| **Loot History** | Every item handed out, who got it, what it cost, and which boss and zone it came from. |
| **DKP History** | Every DKP award, adjustment and decay. Hidden under MS > OS +1. |
| **Item Prices** | Item prices (minimum bid or fixed cost) and how many times each item has been disenchanted. Under MS > OS +1 this becomes **Disenchants**. |

| Adjust DKP | Manage |
|---|---|
| ![Adjust DKP tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/adjust-dkp-window.png) | ![Manage tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/manage-roster-window.png) |

| Options | Item Prices |
|---|---|
| ![Options tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/dkp-options.png) | ![Item Prices tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/price-listing.png) |

| Loot History | DKP History |
|---|---|
| ![Loot History tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/loot-history-window.png) | ![DKP History tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/dkp-history.png) |

---

## Wiki and Documentation Guide

The GitHub Wiki has step-by-step guides, bidding and roster how-tos, and a command reference. Start with the page that matches what you're doing.

### Start Here

- [Home](https://github.com/Vapok/CommunityDKPForever/wiki/Home): What the addon does, and how Guild Mode and Community Teams differ.
- [Installation and First Launch](https://github.com/Vapok/CommunityDKPForever/wiki/Installation-and-First-Launch): Installing the addon and what you'll see the first time you log in.
- [Getting Started: Guild Leaders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Guild-Leaders): Setting up DKP for your guild, from the first team to the first raid night.
- [Getting Started: Community Team Leaders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Community-Team-Leaders): Creating your own team, sharing the Team Code, and running your first raid.
- [Getting Started: Raiders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Raiders): Checking your points and bidding, whether you're a guild regular or a PUG.

### Looting Modes and Bidding

- [Looting Modes Explained](https://github.com/Vapok/CommunityDKPForever/wiki/DKP-Modes-Explained): All six looting modes, the four DKP modes and the two Non-DKP modes (MS > OS +1 and Loot Council).
- [Bidding and Loot](https://github.com/Vapok/CommunityDKPForever/wiki/Bidding-and-Loot): Running bids, using the bidding windows, and awarding items.

### Guild Mode

- [Guild Mode Management](https://github.com/Vapok/CommunityDKPForever/wiki/Guild-Mode-Management): Officer access, raid teams and broadcasts for your guild.
- [Guild Mode Roster and Awards](https://github.com/Vapok/CommunityDKPForever/wiki/Guild-Mode-Roster-and-Awards): Adding players, standby, and handing out DKP for raids and boss kills.

### Community Teams

- [Community Teams Management](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Management): Team roles, Team Codes, transferring leadership, and closing a team down.
- [Community Teams Roster and Raids](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Roster-and-Raids): Building a team's roster, using standby, and running raids.
- [Community Teams Syncing](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Syncing): How team data stays up to date, what the sync indicator means, and reviewing held changes.

### Team Overview and Calendar

- [Team Overview and Raiding Schedules](https://github.com/Vapok/CommunityDKPForever/wiki/Team-Overview-and-Raiding-Schedules): Team messages, the weekly Raiding Schedule, and the WoW Calendar markers.

### Reference

- [History, Pricing and Exports](https://github.com/Vapok/CommunityDKPForever/wiki/History-Pricing-and-Exports): Looking up loot and DKP history, item prices, and getting your numbers out of the game.
- [Commands and FAQ](https://github.com/Vapok/CommunityDKPForever/wiki/Commands-and-FAQ): Slash commands, whisper commands, a raid night checklist and common questions.
- Bugs and feedback: [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues)
- Release history: [CHANGELOG](https://github.com/Vapok/CommunityDKPForever/blob/main/CHANGELOG.md)
