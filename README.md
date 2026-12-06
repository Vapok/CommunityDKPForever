# CommunityDKP Forever

CommunityDKP Forever is an in-game DKP addon for **World of Warcraft: Forever**. It keeps track of DKP, runs loot bids, records who got what, and handles raid attendance.

Version 1.1.0 adds **Community Teams**, a second way to run DKP for any group you put together yourself, whether it's in a guild or not. Your guild's own raids still run in **Guild Mode**. The two sit side by side on the main window, each with its own roster, points and history.

- **Game client:** World of Warcraft: Forever `1.60.1` (Interface `16001`)
- **Install folder:** `World of Warcraft/_forever_/Interface/AddOns/CommunityDKPForever`
- **Changes:** see [CHANGELOG.md](CHANGELOG.md)
- **Full guide:** [GitHub Wiki](https://github.com/Vapok/CommunityDKPForever/wiki/Home)

![Roster window](https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/Roster%20Window.png)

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

Pick one in `/dkp modes`:

| Mode | How it works |
|---|---|
| **Minimum Bid Values** | Each item has a minimum bid. Players bid DKP and the officer picks the winner, usually the highest bid. |
| **Static Item Values** | Every item has a set price. Players say they want it and the officer picks who gets it. |
| **Roll-Based Bidding** | Players `/random` within a range based on their DKP. Highest roll wins. |
| **Zero-Sum DKP** | DKP spent on an item goes into a bank and is paid back out to the group, so the total DKP stays the same. |

### The main window (`/dkp`)

The DKP roster is on the left. The tabs down the right-hand side change what shows in the right panel.

| Tab | What it's for |
|---|---|
| **Roster** | Search the DKP table and filter it by class, group, online status or raid membership. A class distribution graph sits underneath. |
| **Adjust DKP** | Boss kill bonuses, the Raid Timer, manual adjustments, weekly decay and Zero Sum payouts. |
| **Manage** | Add and remove players, set up raid teams, and set the officer whitelist. |
| **Options** | Default bonus amounts, minimum and maximum bids, bid timer, window scale and accent colors. |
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
