# CommunityDKP Forever

CommunityDKP Forever is an in-game DKP addon for **World of Warcraft: Forever**. It keeps track of DKP, runs loot bids, records who got what, and handles raid attendance.

Community Teams give you a second way to run DKP for any group you put together yourself, whether it's in a guild or not. Your guild's own raids still run in **Guild Mode**. The two sit side by side on the main window, each with its own roster, points and history.

- **Game client:** World of Warcraft: Forever `1.60.1` (Interface `16001`)
- **Install folder:** `World of Warcraft/_forever_/Interface/AddOns/CommunityDKPForever`
- **Changes:** see [CHANGELOG.md](CHANGELOG.md)
- **Full guide:** [GitHub Wiki](https://github.com/Vapok/CommunityDKPForever/wiki/Home)

![Roster window](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Roster%20Window.png)

---

## What's New in 1.2.3

Your saved data carries over as it is.

- **Membership states on the roster.** Each Community Team roster row shows **On team**, **Not joined yet**, or **!bid only**, so you can tell who has actually joined the team. Hover for what each one means.
- **Invite to team.** Officers can right-click a player who isn't joined yet, or a selection, and send an invite. **Invite all not joined** sends one to everyone on the roster who isn't joined yet.
- **Invite not delivered.** If an invite can't reach someone, you get the team code to copy, plus a **Whisper invite** button that sends a plain-language whisper explaining how to join.
- **Clearer error messages.** Window and sync setup errors now tell you to type `/reload`, and to report it to the addon author if it keeps happening, instead of pointing you at a command meant for the Guild Leader.
- **Raid invites fixed.** **Invite <name> to Raid** and **Invite Selected to Raid** in the DKP table no longer error on the Forever client.

**Officers: update first.** Rows added before this version show **Not joined yet** until an updated officer is online. If an officer on an older version re-adds a removed player, the row can still read **On team**. To fix it, remove and re-add the player from an updated client.

**Known limitation:** a player who leaves a team still shows **On team**. Remove them from the roster to clear it.

The [CHANGELOG](CHANGELOG.md) has the full list.

---

## What's New in 1.2.2

Your saved data carries over as it is.

- **Community Teams sync on their own.** Team data now arrives when you join a team, at login or `/reload`, when you switch teams, and when an officer you know is online in your guild or friends list comes online. Grouped teammates check in with each other every few minutes, so a missed update gets caught without anyone editing DKP.
- **Sync Now.** A small button in the team bar asks a reachable officer for anything you're missing. You get a result within about 15 seconds, and it works again 30 seconds after your last press.
- **Clearer sync status.** The dot in the team bar shows **Up to date**, **Syncing**, **Behind**, **Waiting for data**, or **No officer heard** / **No teammates heard**. Hover for what each one means. The misleading **Offline** label is gone.
- **Waiting for team data.** If you've joined a team and its roster hasn't arrived yet, the roster shows a panel that says so and how to speed it up. Looting Modes shows **Waiting for settings** until your guild or team's settings arrive.
- **Options and Looting Modes stage as you type.** Typed values light up **Save** right away, with no Enter or Tab needed. Broadcasting with unsaved edits asks **Save and Broadcast** or **Cancel**.
- **Guild settings stay current.** **Broadcast Values** and **Broadcast Settings** send your current values, and older officers' pushes no longer overwrite newer guild settings.

**Officers: update before your members.** Members already stuck on an empty team recover by grouping once with an officer, or automatically once both of you run this version.

The [CHANGELOG](CHANGELOG.md) has the full list.

---

## What's New in 1.2.1

Your saved data carries over as it is.

- **Loot Drops window.** When a boss drops loot, a window opens with the items as links. It uses your Guild or Community Team theme and shows the Master Looter. Officers get **Open Bidding** and **Skip** buttons per item, and **DE** works right away. Bids show a live countdown, items nobody wanted show **No bids**, and the window closes 10 seconds after the last item is settled.
- **Master Loot needed.** The window opens by itself, and the Raid/Party announcements go out, only when your group is on Master Loot and you are the Master Looter. A 5-man on Group Loot won't pop it open. Any officer can still start bidding with `/dkp bid`, Alt+Shift or **Open Bidding**, and `/dkp loottest` works for a practice run.
- **Reopen it any time.** Right-click the minimap button and pick **Loot Drops**, or type `/dkp loot`. You'll see your last boss's drops for the Guild or Team you're in, until the next boss drops something.
- **Optional raid/party loot announcements.** Turn it on in Looting Modes (off by default) and the drops get posted for players who don't run the addon. Raid members who do run it don't see the duplicate lines.
- **Bid confirmation.** `Submit Bid` and `Loot Drops` show `Bid accepted: N DKP` or `Roll accepted: N (lo-hi)` once your bid or roll goes through. It only shows your own, and works in every mode, sealed bids and roll auctions included.
- **Real mob names on loot.** Loot shows the name of the corpse that was looted, in `Loot Drops` (`Name (+N more)` for several corpses), `Bidding`, `Submit Bid` and `Loot History`.
- **Dungeons record themselves.** Kill a boss in a new 5-man dungeon or raid and the instance and its bosses are saved to your boss lists. Regular mobs stay in `Recent Kills`.
- **One minimap menu.** Right-click the minimap button for **Open DKP Window**, **General Options**, **Looting Modes**, **Loot Drops**, and **Pending Invites** when you have some.
- **Looting Modes.** `Modes` is now **Looting Modes**. The top strip shows the rules that are active and whether you have unsaved changes. Officer edits wait behind **Save** and **Discard**, and a popup confirms they were **Shared with Guild** or **Shared with Team**.
- **Clearer Options.** A short "Shared rules vs Only-you" note, **Shared with Guild** / **Shared with Team** badges, and Community Teams options hidden while you're in Guild Mode.
- **Guild Mode catch-up.** DKP history fills in from other online guildmates, officer Looting Modes changes sync between officers, and a sync indicator shows if you're up to date. No Discord bot or outside server needed.
- **Team Rank in Community Teams.** The roster `Rank` column and bidder lists show `Leader`, `Officer` or `Member`. Hover for the exact role, like `Co-Leader` or `Master Looter`.
- **Spec, Role and Version sync.** Grouped Community Team members share their `Spec`, `Role` and addon `Version` automatically, and it sticks through reloads.

The [CHANGELOG](CHANGELOG.md) has the full list.

---
## What's New in 1.2.0

- **Zero Sum Roll.** Zero Sum has a new **Roll** bid method. Players roll against their DKP balance, the highest roll wins, and only the winner pays the item's flat DKP value into the Zero Sum bank. Losing rolls cost nothing. It works in Guild Mode and in Community Teams.
- **Gold tie highlighting.** When the top roll is tied, the Officer Bidding window and the Raider bid window both show it in gold.
- **Clearer `!bid` replies.** During a roll auction, `!bid` tells the player to use `/random`, and `!bid cancel` explains that rolls cannot be cancelled.
- **Switch modes without a `/reload`.** Moving between Guild Mode and Community Teams, or between Static, Roll and Minimum Bid, now refreshes the bid windows and the roster `Roll` header cleanly.

Officers who run auctions should update to 1.2.0. Guild officers should also click **Broadcast Settings** after changing Roll or Zero Sum Roll settings. The [CHANGELOG](CHANGELOG.md) has the full list.

---

## What's New in 1.1.0

- **Community Teams.** Create a team, or join one with a Team Code. Teams don't need a guild, and they never post to Guild chat.
- **Guild and Community Teams tabs.** Switch between them from the main window. Each keeps its own roster, DKP and history.
- **Team roles.** Leaders, Co-Leaders and Master Looters share the work, and everyone can pick an accent color for their own windows.
- **Roster and bidding updates.** Add players by name, use right-click actions on the roster, and get better cost defaults on new teams.
- **Zero Sum payouts outside raids.** A Community Team can pay its Zero Sum bank out to active roster players when nobody is in a raid.

The [CHANGELOG](CHANGELOG.md) has the full list.

| Community Teams View | Manage Team Tab |
|---|---|
| ![Community Teams View](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/mode-tabs-guild-and-community.png) | ![Manage Team Tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/community-manage-team.png) |

---

## Features at a Glance

### Four DKP modes

Pick one in **Looting Modes** (`/dkp modes` or `/dkp lootmodes`):

| Mode | How it works |
|---|---|
| **Minimum Bid Values** | Each item has a minimum bid. Players bid DKP and the officer picks the winner, usually the highest bid. |
| **Static Item Values** | Every item has a set price. Players say they want it and the officer picks who gets it. |
| **Roll-Based Bidding** | Players `/random` within a range based on their DKP. Highest roll wins. |
| **Zero-Sum DKP** | DKP spent on an item goes into a bank and is paid back out to the group, so the total DKP stays the same. |

### Loot Drops window

When a boss drops loot, the Loot Drops window opens by itself.

1. The items show up as links, under your Guild or Community Team theme, with the Master Looter at the bottom.
2. An officer clicks **Open Bidding** on an item to start bids, or **Skip** to pass on it. **DE** sends it to disenchant without starting a bid.
3. Each item shows a live countdown, then the winner, or **No bids** if nobody bid.
4. Ten seconds after every item is settled, the window closes.

To see it again, right-click the minimap button and pick **Loot Drops**, or type `/dkp loot`. It shows your last boss's drops for your current Guild or Team until the next boss drops something.

Loot shows the real name of the mob that dropped it. When you kill a boss in a dungeon or raid the addon hasn't seen before, it saves the instance and its bosses to your boss lists for you. Regular mobs stay in `Recent Kills`. Once your bid or roll is accepted, `Submit Bid` and `Loot Drops` show `Bid accepted: N DKP` or `Roll accepted: N (lo-hi)`.

The window and the announcements only work when the group is on Master Loot and you are the Master Looter. Any officer can still start bidding with `/dkp bid`, Alt+Shift or **Open Bidding**.

If you want players without the addon to see the drops too, turn on **Raid/Party Loot Announcements** in Looting Modes. It's off by default, and addon users don't get the duplicate chat lines.

### Community Teams roster and bidding

In a Community Team, the roster `Rank` column and the bidder lists in `Bidding` and `Submit Bid` show `Leader`, `Officer` or `Member`. Hover over a rank to see the exact role, such as `Co-Leader` or `Master Looter`. Team members who are grouped together also share their `Spec`, `Role` and addon `Version` with each other.

### Community Teams sync

Team data keeps itself up to date. Grouped teammates sync in the background, and the dot in the team bar shows how fresh your copy is. Out of a group, your addon asks officers it can see are online. **Sync Now** in the team bar asks any reachable officer. The [Community Teams Syncing](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Syncing) page explains each status.

### Minimap menu

Right-click the minimap button for **Open DKP Window**, **General Options**, **Looting Modes**, **Loot Drops**, and **Pending Invites** (only when you have invites waiting). **Loot Drops** is greyed out until a boss has dropped something.

### Looting Modes

Looting Modes holds the rules for how loot is handled. The strip at the top shows what's active, and a marker when you have unsaved changes. Officers change rules, then click **Save** to send them out, or **Discard** to drop the edits. In Guild Mode, officer changes and DKP history also catch up between online guildmates, so a late login still gets up to date.

### Slash commands

| Command | What it does |
|---|---|
| `/dkp` | Opens the main window. |
| `/dkp loot` (or `/dkp lootdrops`) | Opens the Loot Drops window with your last boss's drops. |
| `/dkp modes` (or `/dkp lootmodes`) | Opens Looting Modes. |

The wiki's Commands and FAQ page lists the rest.

### The main window (`/dkp`)

The DKP roster is on the left. The tabs down the right-hand side change what shows in the right panel.

| Tab | What it's for |
|---|---|
| **Roster** | Search the DKP table and filter it by class, group, online status or raid membership. A class distribution graph sits underneath. |
| **Adjust DKP** | Boss kill bonuses, the Raid Timer, manual adjustments, weekly decay and Zero Sum payouts. |
| **Manage** | Add and remove players, set up raid teams, and set the officer whitelist. |
| **Options** | Default bonus amounts, minimum and maximum bids, bid timer, window scale and accent colors. Badges show which settings are shared with your Guild or Team and which only affect you. |
| **Loot History** | Every item handed out, who got it, what it cost, and which boss and zone it came from. |
| **DKP History** | Every DKP award, adjustment and decay. |
| **Item Prices** | Item prices (minimum bid or fixed cost) and how many times each item has been disenchanted. |

| Adjust DKP | Manage |
|---|---|
| ![Adjust DKP tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Adjust%20DKP%20Window.png) | ![Manage tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Manage%20Roster%20Window.png) |

| Options | Item Prices |
|---|---|
| ![Options tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/DKP%20Options.png) | ![Item Prices tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Price%20Listing.png) |

| Loot History | DKP History |
|---|---|
| ![Loot History tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Loot%20History%20Window.png) | ![DKP History tab](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/DKP%20History.png) |

---

## Wiki and Documentation Guide

The GitHub Wiki has step-by-step guides, bidding and roster how-tos, and a command reference. Start with the page that matches what you're doing.

### Start Here

- [Home](https://github.com/Vapok/CommunityDKPForever/wiki/Home): What the addon does, and how Guild Mode and Community Teams differ.
- [Installation and First Launch](https://github.com/Vapok/CommunityDKPForever/wiki/Installation-and-First-Launch): Installing the addon and what you'll see the first time you log in.
- [Getting Started: Guild Leaders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Guild-Leaders): Setting up DKP for your guild, from the first team to the first raid night.
- [Getting Started: Community Team Leaders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Community-Team-Leaders): Creating your own team, sharing the Team Code, and running your first raid.
- [Getting Started: Raiders](https://github.com/Vapok/CommunityDKPForever/wiki/Getting-Started-Raiders): Checking your points and bidding, whether you're a guild regular or a PUG.

### DKP Modes and Bidding

- [DKP Modes Explained](https://github.com/Vapok/CommunityDKPForever/wiki/DKP-Modes-Explained): The four DKP modes, how each one prices items, and how Zero Sum payouts work.
- [Bidding and Loot](https://github.com/Vapok/CommunityDKPForever/wiki/Bidding-and-Loot): Running bids, using the bidding windows, and awarding items.

### Guild Mode

- [Guild Mode Management](https://github.com/Vapok/CommunityDKPForever/wiki/Guild-Mode-Management): Officer access, raid teams and broadcasts for your guild.
- [Guild Mode Roster and Awards](https://github.com/Vapok/CommunityDKPForever/wiki/Guild-Mode-Roster-and-Awards): Adding players, standby, and handing out DKP for raids and boss kills.

### Community Teams

- [Community Teams Management](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Management): Team roles, Team Codes, transferring leadership, and closing a team down.
- [Community Teams Roster and Raids](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Roster-and-Raids): Building a team's roster, using standby, and running raids.
- [Community Teams Syncing](https://github.com/Vapok/CommunityDKPForever/wiki/Community-Teams-Syncing): How team data stays up to date, what the sync indicator means, and reviewing held changes.

### Reference

- [History, Pricing and Exports](https://github.com/Vapok/CommunityDKPForever/wiki/History-Pricing-and-Exports): Looking up loot and DKP history, item prices, and getting your numbers out of the game.
- [Commands and FAQ](https://github.com/Vapok/CommunityDKPForever/wiki/Commands-and-FAQ): Slash commands, whisper commands, a raid night checklist and common questions.

---

CommunityDKP Forever continues CommunityDKP, which was itself forked from [MonolithDKP](https://www.curseforge.com/wow/addons/monolith-dkp). It has been rebuilt for World of Warcraft: Forever.
