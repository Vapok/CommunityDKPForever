# Changelog

All notable changes to CommunityDKP Forever are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.0.0-beta.1] - 2026-12-21

> **Beta 1 of 2.0.0.** The 2.0.0 line moves from Alpha to Beta with this build, and adds the MS > OS +1 looting mode.
> **Officers: update to 2.0.0-beta.1 before you turn on MS > OS +1.**
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **MS > OS +1 looting mode.** Pick it in Looting Modes.
  - Main Spec (MS) always beats Off Spec (OS).
  - Among MS rollers, the lowest MS +1 wins, then the highest roll.
  - Each MS win adds an MS +1. Roll `/roll 100` for MS and `/roll 99` for OS.
  - Each Community Team keeps its own +1 counts. In Guild Mode, the mode applies to all guild raid teams.
- **Track separate OS +1.** Off by default. When it's on, OS wins add an OS +1 and OS rollers are ranked by it. When it's off, OS wins are free.
- Switching modes never wipes DKP, Loot History, or +1 counts.

### Changed

- **"DKP Roster" is now "Team Roster."** "Manage DKP Roster" is now "Manage Team Roster."
- **MS > OS +1 hides the DKP tools.** Your DKP stays put, and switching back brings everything back.
  - **Adjust DKP** becomes **Adjust +1** (with Post +1s and Reset +1s).
  - **Pricing** becomes **Disenchants** (no DKP column).
  - **DKP History** hides.
  - **Options** hides the DKP award and cost cards.
  - DKP chat commands and boss kill awards pause.

### Notes

- **Officers:** update to 2.0.0-beta.1 before you turn on MS > OS +1.
- **Raiders:** update too. Older versions may show PUG winners on the DKP list, or `[+1 Reset]` and `[+1 Adjust]` lines in loot exports.
- **Older versions in an MS > OS +1 auction:** no +1 badges show. Type `/roll` for MS or `/roll 99` for OS. If your roll range isn't 1–100, use `/roll 100` for MS.

---

## [2.0.0-alpha.8] - 2026-12-14

> **Experimental Alpha build.** Fixes automatic boss-kill DKP awards in raids.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Changed

- **Change Log "Don't show again" now applies to your whole account.** Ticking it hides the Change Log on every character on your account, whatever guild, realm, or faction they belong to, including characters without a guild. It still shows automatically once whenever a newer version is installed.

### Fixed

- **Boss-kill DKP awards now pay out in raids.** When a raid boss dies, the automatic DKP bonus is awarded as configured, and the boss and zone are recorded for loot tracking. Each kill is processed once, so you won't get a double award or a second standby opt-in. Wipes and 5-player dungeons never award DKP.
- **Standby opt-in announcements wait for chat.** If chat is locked when the encounter ends, the standby opt-in message is retried shortly instead of being dropped.
- **Notice for unreadable boss names.** If a boss kill finishes but the boss name can't be read, raid leaders get a notice so the kill can be awarded by hand.

## [2.0.0-alpha.7] - 2026-12-14

> **Experimental Alpha build.** Adds Team Overview with a team message and Raiding Schedule, raid markers on the WoW Calendar, and a 12-hour or 24-hour clock option.
> Officers: update before your members. Saving a team message or schedule upgrades that team's storage, so members still on v1.2.x can't edit that team.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Team Overview tab.** The tab sits at the top of the side rail, above Filters, in both Community Teams and Guild Mode.
  - **Community Teams:** The Team Leader and Co-Leaders see **Manage Team** in this spot, with editors for the team message and Raiding Schedule. Everyone else sees **Team Overview**, a read-only view of the team's message, Raiding Schedule and Team Officers. Only the Team Leader can change the Team Officers.
  - **Guild Mode:** Team Overview follows the Raid Team picked in its dropdown. Guild Officers and the Guild Leader can edit that team's Raiding Schedule, and the change reaches online guildmates automatically. Raiders see it read-only.
- **Team message (MOTD).** Team Leaders and Co-Leaders can set a message of the day for a Community Team. Each player can choose whether updates print to their chat when they log in or when the message changes. Your own saves don't print.
- **Raiding Schedule.** Up to 3 weekly raid slots, each with a day, start time and length, plus an optional note. Times are in server time.
- **WoW Calendar raid markers.** Raid teams with a schedule show on the client's WoW Calendar above the holiday artwork. Guild raid teams are gold and Community Teams use the team's accent colour. Hover over a day to see its raids with times, showing server and local time when they differ. No server Calendar events or invites are created.
- **Raid Detail panel.** Click a raid marker to open a panel beside the Calendar with that raid's slots, note and, for Community Teams, its officers. Days with several raids show a list you can pick from. **Open Team Overview** jumps straight to that team's tab.
- **WoW Calendar options.** A **WoW Calendar** section in **Options**, right after **General**, works in both modes. It has two settings:
  - Show raid schedules on the WoW Calendar.
  - Show times as 12-hour (the default, for example `8 PM` on a day tile, `8:30 PM` in tooltips) or 24-hour (`20:00`). The schedule editor always uses 24-hour times.
- **Schedule editor shortcuts.**
  - The Length box accepts whole or decimal hours, so `3`, `3.0`, `3:00`, `3:30` and `3.5` all work. Leaving the box or saving rewrites it as `H:MM`, so `3.5` becomes `3:30`.
  - `Tab` and `Shift+Tab` move between Start, Length and Label for each used row, then to the Note box.
  - Picking a weekday from the Day dropdown moves the cursor straight into Start.

### Upgrade and Known Limitations

- **Officers: update first.** Saving a team message or Raiding Schedule upgrades that team's storage. Members still on v1.2.x can't edit that team after that, so make sure your team is on this version before you save.
- Players on v1.2.x and older don't see team messages or Raiding Schedules. They may also stop receiving later team changes from an officer who has saved one, until they update.
- Schedules are edited from Team Overview or Manage Team. The Raid Detail panel is read-only.

---

## [v2.0.0-alpha.6] - 2026-12-12

> **Experimental Alpha build.** Adds Main Spec / Off Spec bidding, fixes Log Bids syncing in Guild Mode, and makes the v2 storage upgrade per team so a rollback to v1.2.4 stays safe.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Main Spec / Off Spec bidding.** Bidders choose **MS** (Main Spec) or **OS** (Off Spec) with each bid. The default is MS.
  - In Submit Bid, pick MS or OS before you press Submit Bid.
  - By whisper, use `!bid os 50` or `!bid 50 os`. In Static mode, `!bid os` works on its own. A plain `!bid` or `/roll` counts as Main Spec.
  - Main Spec bids and rolls always outrank Off Spec, no matter the amount or roll. Within each tier, normal sorting and second-bidder pricing still apply. There is no discount for Off Spec.
- **MS and OS badges** show on Bidding, Submit Bid, Loot Drops, Award Confirm, raid announcements, and Loot History (in its column and bid tooltip). Award Confirm warns you when you're about to award an OS bid while an MS bid exists.
- **Turn it off if you don't want it.** The **Enable Main/Off Spec bidding** option is under Looting Modes. It's on by default and syncs to raiders. It works in Guild Mode and in Community Teams.

### Changed

- **Safer rollback to v1.2.4.** Logging in or browsing on v2.0.0 no longer upgrades every Community Team up front. Each team stays compatible with v1.2.x until it actually needs the new storage format (its first v2 checkpoint or compaction). Teams you haven't touched stay editable if you roll back to v1.2.4.
- Profiles already used on earlier v2.0.0 alphas keep working with no data loss.

### Fixed

- **Guild loot syncs with Log Bids on.** In Guild Mode, awarding, deleting, or reassigning loot in Static or Zero-Sum mode with **Log Bids** turned on now syncs reliably to other officers and guild members. The bid list, including MS and OS labels, shows in Loot History tooltips. Guildmates on v1.2.1 to v1.2.3 and earlier alphas still get the loot row and apply DKP costs as usual. This applies to new awards from this version on.

---

## [v2.0.0-alpha.5] - 2026-12-11

> **Experimental Alpha build.** Brings the Community Team membership and invite changes from 1.2.3 to 2.0.0. Reminder: v1.X and older will not sync with v2.0.0-alpha.5.
> Officers: update before your members. Rows added before this build show **Not joined yet** until an updated officer is online.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Membership states on the roster.** Every row in a Community Team roster shows one of three states. Team members all see the same ones:
  - **On team.** The player has joined. Hover for a short explanation.
  - **Not joined yet.** The player is on the roster but hasn't joined on their side.
  - **!bid only.** The player isn't joined, and no addon has been seen on that character yet. They bid by chat.
- **Invite to team.** Officers can right-click a **Not joined yet** or **!bid only** player, or a selection of them, and choose **Invite to team**. The option doesn't appear for players who are already on the team, for non-officers, or in Guild Mode.
- **Invite all not joined (N).** Invites every **Not joined yet** player on the roster in one click, up to 40 at a time. **!bid only** players are left out, so invite again for the rest.
- **Invite prompt for the player.** The invited player gets a prompt that names the team and the officer who sent it. Accepting joins them to the team, and their roster and DKP data arrive. Clicking **Not Now** changes nothing. Their state flips to **On team** on your roster once they join.
- **Invite not delivered.** If the invite can't reach the player (they're offline, they don't answer within a few seconds, or they don't run the addon), the officer gets a message and an **Invite not delivered** box:
  - The team code is in a box you can select and copy, for Discord or a whisper.
  - **Whisper invite** sends a plain-language whisper that explains how to install or update CommunityDKP Forever from CurseForge, then how to join the raid and accept the Join prompt. It doesn't include the team code. It works for one player at a time and is greyed out while they're offline.
- **Existing members are counted.** Players who already synced team data with an updated officer show **On team** after you update, without logging in again. Players you've only seen running the addon in a raid show **Not joined yet** until they join.

### Changed

- **Membership states replace the old Addon check.** A roster-only player no longer looks like a joined member, and roster-only players are no longer labelled **Offline** in roster tooltips or team status.
- **Joined status survives relogs.** A player who has joined stays **On team** when they log off, or when officers `/reload`.

### Fixed

- **Raid invites from the DKP table no longer error.** **Invite <name> to Raid** and **Invite Selected to Raid** showed a Lua error on the Forever client. They now use the group invite that client supports. If a client can't send group invites at all, you get one chat line saying so.

### Upgrade and Known Limitations

- **Officers: update first.** Rows added before this build show **Not joined yet** until an updated officer is online.
- If an officer on an older version re-adds a removed player, the row can still read **On team**. To fix it, remove and re-add the player from an updated client.
- Players on v2.0.0-alpha.4 and older don't see the invite prompt. Use **Whisper invite** to send them the message, or have them join the raid and accept the Join prompt.
- **Known limitation:** a player who leaves a team still shows **On team**, because leaving only happens on their side and nothing is sent to the team. If someone has left, remove them from the roster to clear it. A fix is planned for a later release.

---

## [v2.0.0-alpha.4] - 2026-12-10

> **Experimental Alpha build.** Brings the Community Teams sync fixes to 2.0.0. Reminder: v1.X and older will not sync with v2.0.0-alpha.4.
> Officers: update before your members. Members already stuck on an empty team recover by grouping once with an officer, or automatically once both of you run this version.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Community Teams:** Team data now arrives in small whispers with acknowledgments. Any piece that gets lost is sent again, so a large transfer can't land half-finished.
- **Community Teams:** If you aren't grouped with an officer, you can pull your team's data from an online officer by whisper. This happens on login, when you switch teams, when an officer comes online, and when you press **Sync Now**.
- **Community Teams:** Officers and members in the same group exchange a regular check-in, so the Context Bar shows who is up to date while you play together.
- **Community Teams:** A **Sync Now** button asks an online officer for any team data you're missing.
- **Community Teams:** A **Waiting for team data** panel shows your team roster while your data is on its way.
- **Guild Mode:** A **Waiting for settings** strip shows when your guild's settings haven't arrived yet. Its tooltip says so.

### Changed

- **Community Teams:** The Context Bar status light now has five states. Hover over it to see what the current state means and what to do next.
- **Community Teams:** Team history is sent in compacted pages, and team numbers wait until a team's data has finished rebuilding, so you won't see half-loaded totals.

### Fixed

- **Community Teams:** Officers re-check team membership against the roster after every roster change. A player removed from a team no longer receives its data, and a newly added player is recognized right away, without a `/reload`.

---

## [v2.0.0-alpha.3] - 2026-12-09

> **Experimental Alpha build.** Brings the Options & Looting Modes live typing and Broadcast Values fix to 2.0.0. Reminder: v1.X and older will not sync with v2.0.0-alpha.3.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Fixed

- **Options & Looting Modes:** Typing in any Options box (Minimum Bid, Maximum Bid, Award Values, Bid Timer) or Looting Modes box now turns on **Save DKP Settings** / **Save** right away, without pressing Enter or Tab.
- **Broadcasting:** Clicking **Broadcast Values (Min and Max)** or **Broadcast Settings** with unsaved edits now opens a **Save and Broadcast** / **Cancel** popup that saves and sends your edits in one step. **Cancel** or Escape keeps your edits pending and sends nothing. With nothing unsaved, the popup is still **Yes** / **No**.
- **Guild Mode:** Includes all of the v2.0.0-alpha.2 sync fixes.

---

## [v2.0.0-alpha.2] - 2026-12-09

> **Experimental Alpha build.** Fixes the Guild Mode Broadcast Values & settings sync issue from v2.0.0-alpha.1. Reminder: v1.X and older will not sync with v2.0.0-alpha.2, and Community Teams data saved on 2.0.0 is read-only on v1.X and older.
> After updating, one officer should click **Broadcast Values (Min and Max)** in Options and **Broadcast Settings** in Looting Modes once. Officers still on v2.0.0-alpha.1 should update.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Fixed

- **Guild Mode:** Broadcast Values (Min and Max) and Broadcast Settings now always re-send your saved values, even if you haven't changed anything.
- **Guild Mode:** Save and Broadcast edits now settle conflicts by realm time, so newer values aren't overwritten when someone catches up or runs Snapshot Repair. This works with players still on v2.0.0-alpha.1 too.

### Changed

- **Guild Mode:** If Save or Broadcast can't send (unsaved edits, not an officer, not in a guild, or Guild Sync still catching up), you now get a clear chat message instead of silence.

---

## [v2.0.0-alpha.1] - 2026-12-09

> **Experimental Alpha build.** Syncing and roster communication have changed. v1.X and older will not sync with v2.0.0-alpha.1, so update together, and Community Teams data saved on v2.0.0-alpha.1 is read-only on v1.X and older.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Guild Mode:** Automatic Snapshot Repair pulls a clean copy from an online officer when your data falls behind. It pauses during boss fights.
- **Community Teams:** Roster and history update in place, and old history is compacted automatically (smaller saved files, faster `/reload`).

### Changed

- **Guild Mode:** Syncing applies each change directly as it arrives.
- **Community Teams:** Catch-up transfers arrive in smaller pages.
- **Performance:** Faster login, `/reload`, history purge, Validate and Repair, Roster and History tabs, bidding in combat, and HTML, CSV and XML exports.

### Removed

- **Guild Mode:** The Full Broadcast and Merge buttons.

---

## [v1.2.1] - 2026-12-09

Version 1.2.1 adds a live Loot Drops window, one menu on the minimap button, a clearer Looting Modes screen, guildmate-to-guildmate history catch-up for Guild Mode, and a few quality-of-life fixes for loot and Community Teams. Your saved data carries over as it is.

### Added

- **Loot Drops window.** When a boss drops loot, a window opens by itself with the items as clickable links.
  - It picks up the Guild or Community Team theme you're raiding under, shows a badge in the header, and shows a Master Looter bar.
  - Officers get **Open Bidding** and **Skip** buttons on each item. **DE** also works straight away, even if you never clicked Start Bid.
  - Live bid countdowns run on each item. Items nobody bid on show **No bids**.
  - Once every item is settled, the window closes itself after 10 seconds.
  - **It needs Master Loot.** The window opens on its own only when your group is on Master Loot and you are the Master Looter. A 5-man on Group Loot won't pop it open.
  - Officers can still start bidding the usual ways with `/dkp bid`, **Alt+Shift** on an item, or **Open Bidding**, whether or not they are the Master Looter. `/dkp loottest` still works for a practice run.
- **Reopen the last drops.** Missed the window, or closed it too early? Right-click the minimap button and pick **Loot Drops**, or type `/dkp loot` (`/dkp lootdrops` works too). You'll see your last boss's drops for the Guild or Community Team you're in, until the next boss drops something. With nothing to show, the menu entry is greyed out and says "No loot drops yet".
- **Raid/Party Loot Announcements (optional).** A new setting in Looting Modes posts the boss drops to raid or party chat so players without the addon can see them.
  - It is off by default and is a shared setting.
  - Like the window, it only posts when the group is on Master Loot and you are the Master Looter.
  - Raid members who run the addon don't see the duplicate chat lines. The addon hides them for you.
- **Bid confirmation in `Submit Bid` and `Loot Drops`.** Once your bid or roll is accepted, both windows show it, so you know it went through.
  - You'll see `Bid accepted: N DKP` or `Roll accepted: N (lo-hi)`. Only your own bid or roll is shown, never anyone else's.
  - It works in every mode, including sealed and blind bids and roll auctions. Officers who bid on their own auction get it too.
  - It clears when you Cancel, Pass, an officer denies the bid, or you see `Bidding closed`.
- **Dungeons and raids record themselves.** Kill a boss in a 5-man dungeon or raid the addon hasn't seen before, and the instance and its bosses are saved to your boss lists on their own. Regular mobs stay in `Recent Kills`.
- **One right-click menu on the minimap button.** It holds **Open DKP Window**, **General Options**, **Looting Modes**, **Loot Drops**, and **Pending Invites** when you have invites waiting.
- **Clearer Options.**
  - A short **Shared rules vs Only-you** explainer at the top of Options.
  - **Open Looting Modes** in the Actions section.
  - **Shared with Guild** or **Shared with Team** badges on settings everyone in the group uses. Settings with no badge only affect you.
  - Community Teams options are hidden while you're looking at Guild Mode.
- **Looting Modes header strip.** The top of Looting Modes shows the rules that are active right now, plus a marker when you have unsaved changes. Click it to jump to the right place.
- **Guild Mode history catch-up between players.** If you were offline, your DKP history now fills in from other online guildmates. No Discord bot or outside server is needed. Officer changes to Looting Modes sync the same way in Guild Mode, even when two officers edit at once. A five-state sync indicator shows whether you're up to date or still catching up.
- **Team Rank in Community Teams.** The roster `Rank` column and the bidder lists in `Bidding` and `Submit Bid` now show `Leader`, `Officer` or `Member` instead of a guild rank. Hover a rank to see the exact role, such as `Co-Leader` or `Master Looter`.
- **Spec, Role and Version sync in Community Teams.** Team members who are grouped together now share their `Spec`, `Role` and addon `Version` with each other automatically. These survive a reload and a roster rebuild.

### Changed

- **Modes is now Looting Modes.** `Modes` and `DKP Modes` were renamed everywhere. `/dkp modes` still works, and `/dkp lootmodes` opens the same screen.
- **Officer changes to Looting Modes are saved on purpose.** Edits wait behind **Save** and **Discard** buttons. After you click Save, a popup tells you it was **Shared with Guild** or **Shared with Team**, so you know it went out.

### Fixed

- **Real mob names on Master Looter loot.** Loot now shows the name of the corpse that was actually looted instead of an old boss from earlier. You'll see it in `Loot Drops` (with `Name (+N more)` when several corpses dropped loot), in `Bidding` and `Submit Bid`, and in `Loot History`.

### Upgrade and Mixed-Version Notes

- **Everyone should be on v1.2.1.** Guild history catch-up works between players on v1.2.1. A change made by an officer on an older version only spreads if an officer on v1.2.1 was online to pick it up.
- **Loot Drops, the new menu, bid confirmation, Team Rank, and shared Spec, Role and Version are per player.** Each person needs v1.2.1 to see them on their own screen.

---

## [v1.2.1-beta.2] - 2026-12-08

This is a Beta. It builds on Beta 1 with a bid confirmation line, real mob names on loot, automatic dungeon boss recording, and clearer Community Team rosters. Your saved data carries over as it is. If you hit anything odd, please report it.

### Added

- **Bid confirmation in `Submit Bid` and `Loot Drops`.** Once your bid or roll is accepted, both windows show it, so you know it went through.
  - You'll see `Bid accepted: N DKP` or `Roll accepted: N (lo-hi)`. Only your own bid or roll is shown, never anyone else's.
  - It works in every mode, including sealed and blind bids and roll auctions. Officers who bid on their own auction get it too.
  - It clears when you Cancel, Pass, an officer denies the bid, or you see `Bidding closed`.
- **Dungeons and raids record themselves.** Kill a boss in a 5-man dungeon or raid the addon hasn't seen before, and the instance and its bosses are saved to your boss lists on their own. Regular mobs stay in `Recent Kills`.
- **Team Rank in Community Teams.** The roster `Rank` column and the bidder lists in `Bidding` and `Submit Bid` now show `Leader`, `Officer` or `Member` instead of a guild rank. Hover a rank to see the exact role, such as `Co-Leader` or `Master Looter`.
- **Spec, Role and Version sync in Community Teams.** Team members who are grouped together now share their `Spec`, `Role` and addon `Version` with each other automatically. These survive a reload and a roster rebuild.

### Fixed

- **Real mob names on Master Looter loot.** Loot now shows the name of the corpse that was actually looted instead of an old boss from earlier. You'll see it in `Loot Drops` (with `Name (+N more)` when several corpses dropped loot), in `Bidding` and `Submit Bid`, and in `Loot History`.

### Upgrade and Mixed-Version Notes

- **Everyone needs v1.2.1-beta.2 or newer** to see the bid confirmation, Team Rank, and shared Spec, Role and Version in their own windows.

---

## [v1.2.1-beta.1] - 2026-12-07

This is a Beta. It adds a live Loot Drops window, a single right-click menu on the minimap button, a clearer Looting Modes screen, and guildmate-to-guildmate history catch-up for Guild Mode. Your saved data carries over as it is. If you hit anything odd, please report it.

### Added

- **Loot Drops window.** When a boss drops loot, a window opens by itself with the items as clickable links.
  - It picks up the Guild or Community Team theme you're raiding under, shows a badge in the header, and shows a Master Looter bar.
  - Officers get **Open Bidding** and **Skip** buttons on each item. **DE** also works straight away, even if you never clicked Start Bid.
  - Live bid countdowns run on each item. Items nobody bid on show **No bids**.
  - Once every item is settled, the window closes itself after 10 seconds.
- **Reopen the last drops.** Missed the window, or closed it too early? Right-click the minimap button and pick **Loot Drops**, or type `/dkp loot` (`/dkp lootdrops` works too). You'll see your last boss's drops for the Guild or Community Team you're in, until the next boss drops something. With nothing to show, the menu entry is greyed out and says "No loot drops yet".
- **Raid/Party Loot Announcements (optional).** A new setting in Looting Modes posts the boss drops to raid or party chat so players without the addon can see them.
  - It is off by default and is a Shared setting (see below).
  - Raid members who run the addon don't see the duplicate chat lines. The addon hides them for you.
- **One right-click menu on the minimap button.** It holds **Open DKP Window**, **General Options**, **Looting Modes**, **Loot Drops**, and **Pending Invites** when you have invites waiting.
- **Clearer Options.**
  - A short **Shared rules vs Only-you** explainer at the top of Options.
  - **Open Looting Modes** in the Actions section.
  - **Shared with Guild** or **Shared with Team** badges on settings everyone in the group uses. Settings with no badge only affect you.
  - Community Teams options are hidden while you're looking at Guild Mode.
- **Looting Modes header strip.** The top of Looting Modes shows the rules that are active right now, plus a marker when you have unsaved changes. Click it to jump to the right place.
- **Guild Mode history catch-up between players.** If you were offline, your DKP history now fills in from other online guildmates. No Discord bot or outside server is needed. Officer changes to Looting Modes sync the same way in Guild Mode, even when two officers edit at once.

### Changed

- **Modes is now Looting Modes.** `Modes` and `DKP Modes` were renamed everywhere. `/dkp modes` still works, and `/dkp lootmodes` opens the same screen.
- **Officer changes to Looting Modes are saved on purpose.** Edits wait behind **Save** and **Discard** buttons, so nothing goes out to your guild or team until you click Save.

### Upgrade and Mixed-Version Notes

- **Guild history catch-up works between players on v1.2.1 or newer.** A change made by an officer on an older version only spreads if an officer on v1.2.1 or newer was online to pick it up.
- **Loot Drops and the new menu are per player.** Each person needs v1.2.1 or newer to get the window on their own screen.

---

## [1.2.0] - 2026-12-06

Version 1.2.0 adds a roll-based option to Zero Sum, makes ties easier to see, and fixes a few errors when switching modes. Your saved data carries over as it is.

### Added

- **Zero Sum Roll bid method.** Zero Sum now has a third Bid Method, **Roll**, next to Static and Minimum Bid. It works in Guild Mode and in Community Teams.
  - Players roll using the Roll Settings you already have: `Minimum Roll`, `Maximum Roll = 0` to roll against balance, `%` of DKP, and `Add to Max Roll` so players at zero or below still get a fair range.
  - The highest eligible roll wins. Only the winner pays, and the cost is the item's preset flat DKP value. That payment goes into the Zero Sum bank to be paid back out.
  - Losing rolls cost nothing.
  - If you set a fixed Maximum Roll, DKP Modes shows a short caption reminding you that a fixed maximum ignores DKP balance.
- **Tied rolls are easy to spot.** When the top roll is tied, the Officer Bidding window and the Raider bid window both highlight it in gold. The auctioneer also gets a one-time chat line about the tie. Only the auctioneer sees that line.
- **Better `!bid` replies during a roll auction.**
  - Whispering `!bid` during a roll auction gets a reply telling the player to use `/random`.
  - Whispering `!bid cancel` gets a reply explaining that rolls cannot be cancelled.

### Fixed

- **Switching modes without a `/reload`.** Moving between Guild Mode and Community Teams, or between Static, Roll and Minimum Bid, now refreshes the Officer Bid Window cleanly. That covers the `Min Bid`, `Max Bid` and `Custom` checkboxes and the `%` label. The Raider Bid Window headers and `Max Bid` controls update too, and so does the roster `Roll` header. None of these throw Lua errors anymore.
- **Roll Sub Mode tooltip.** The tooltip on the Roll Sub Mode dropdown in DKP Modes now describes what the choices actually do. It used to show the Item Cost Types text by mistake.
  - **Default** uses the Roll Settings you set below it: Minimum Roll, Maximum Roll, Use Percentage for Rolls and Add to Max Roll.
  - **Ni Karma** is a legacy preset carried over from classic CommunityDKP. Its `Max Karma to add` value is still saved so older setups keep working, but it does not change how rolls are resolved in this version.

### Upgrade and Mixed-Version Notes

- **Every officer who runs auctions needs v1.2.0.** An officer still on v1.1.x will run Zero Sum Roll as plain Static Zero Sum, which does not do what you expect.
- **Guild officers: click Broadcast Settings after you change Roll or Zero Sum Roll settings.** That sends the new settings to everyone online in the guild.
- **Raiders on v1.1.x can still join in** by typing `/random`. They won't see the new windows, but nothing will throw an error.

---

## [1.1.1] - 2026-12-06

Version 1.1.1 is a bug-fix update for Roll Based Bidding. There are no new features and no changes to your saved data. Your existing settings and history carry over as they are.

### Fixed

- **Roll numbers sort correctly.** Rolls are now compared as numbers, not text. Before, a `9` could sort above a `45` or a `100`. The Officer Bidding window, the Raider Bid window, the "new highest roll" chat message and the Loot History roll tooltip all use the right order now.
- **Only a real new high roll gets announced.** The "new highest roll" message fires only when a roll beats the current top roll.
- **No errors for players who aren't on the roster.** If someone who isn't on the active DKP roster uses `/random` or clicks **Roll** under percentage-based or balance-based settings (`Max Roll = 0`), they get a clean "name not found" notice. The Lua error is gone.
- **One roll range everywhere.** The `!dkp` reply, the roll range shown on the roster, the bid windows and the range enforced on `/random` now all come from the same calculation. What the addon tells a player is the range they actually roll in.
- **Roll range shows up when you switch modes.** Switching into or out of Roll Based Bidding no longer throws a Lua error on the roster roll-range column. You don't need a `/reload` anymore.
- **Roll Settings validation works.** A fixed range where the minimum is higher than the maximum is now rejected when you Save or Broadcast. A maximum of `0` still means "roll against balance" and stays valid.

> **Heads up for officers:** If you saved a fixed roll range with a minimum above the maximum in 1.1.0, the addon will ask you to fix it the next time you close DKP Modes or click Broadcast Settings. Your saved range keeps working until then, but the addon will not save or broadcast it in its invalid form.

---

## [1.1.0] - 2026-12-05

Version 1.1.0 adds **Community Teams**, a way to run DKP for any group you put together yourself. Guild Mode works the same as before.

### Highlights

- **Community Teams.** Run DKP for a group that doesn't need to be a guild, such as PUGs, cross-guild alliances or a few friends. Create a team, or join one with a Team Code.
- **Guild and Community Teams side by side.** Folder-style tabs and a Context Bar let you switch between the two. Each keeps its own roster, DKP and history.
- **Zero Sum payouts outside raids.** A Community Team can pay its Zero Sum bank out to active roster players when nobody is in a raid.

### What's Included

#### Community Teams
- Guild Mode and Community Teams folder tabs on the main window, so it's always clear which one you're looking at.
- A Context Bar with a switcher to move between modes and teams.
- Create a team, or join one by pasting a Team Code. Team Codes start with `CDKP:`, followed by a string of characters, then `@` and a character name.
- Team roles: Leader, Co-Leader and Master Looter. The Leader appoints Co-Leaders and Master Looters. If one of your own characters is on the roster, the addon offers to promote it.
- Leadership transfer from the Leader to a Co-Leader.
- Rename, leave or dissolve a team. Teams you leave, are removed from, or see dissolved stay on your computer as read-only archives.
- Changes from an officer whose role was removed, and that arrive after the removal, are held for the Leader to approve or discard.
- Per-player accent colors. Pick a color for your team windows on the Options tab. It's your own setting and isn't sent to teammates.
- Team messages use raid, party and whisper channels. Guild and Officer chat are never used.

#### Roster, Bidding and Zero Sum
- Add Player: type a character's full First Last name to add them to a team's roster, either active or on Standby.
- Players added by name may show as Unknown class at first. The addon fills in the class automatically once it sees the character.
- Right-click roster actions: Promote to active, Move to standby and Remove from roster.
- On a new team with no saved cost setting, Second Bidder cost auto-fill now uses the Second Bidder rule by default. With only one bid, it uses that bid.
- Zero Sum payouts outside raids go to active roster players. Tick **Include Standby** to include Standby players. The addon refuses to pay out to an empty roster, and if you join or leave a raid while the payout window is open, nothing is paid until you click **Distribute DKP** again.

### Important Notes for 1.1.0

- **Find My Team and offline relay are not in 1.1.** Team discovery (Find My Team) and offline peer relay are not included in v1.1 and are planned for a future update.
- **Leadership transfer.** Hand over leadership only while the new Leader and all officers are online. New Leaders: immediately afterwards, remove officer roles from any of the previous Leader's other characters. Until every officer has synced these changes, a previous Leader using a modified addon could take the team back.
- **Sync recovery.** Members who fall out of sync can recover by deleting their local archive of the team and rejoining.
- **Zero Sum Bank payouts.** Pay out a Community Team's Zero Sum bank from one officer. Two officers paying out the same bank can leave duplicate DKP on the roster.

---

## [1.0.0] - Initial Release for World of Warcraft: Forever

This is the first release of CommunityDKP Forever, built for **World of Warcraft: Forever** (client `1.60.1`, Interface `16001`).

It works for small guilds running one 10-, 20- or 40-player raid, and for large guilds running several raid teams under the same guild tag.

### Highlights

- **Roster management for one team or many.** Run a single raid team, or set up several separate raid teams in the same guild, each with its own DKP table. Player specs and roles are picked up automatically, you can keep a standby bench, and DKP balances sync between officers and raiders.
- **A new dark-and-gold interface.** The main window has 7 tabs: Roster, Adjust DKP, Manage, Options, Loot History, DKP History, and Item Prices. The tabs sit along the side of the window, the Roster shows a class distribution bar graph, and both the Officer and Player bidding windows have been redone.
- **Raids, zones and world bosses for Forever.** Boss and zone support for the Forever launch raids: The Barrow Deeps (10-player), Hyjal Summit (20-player) and Onyxia's Lair (40-player), plus the world bosses: Azuregos, Lord Kazzak, Prince Thunderaan, and the four Dragons of Nightmare (Emeriss, Lethon, Ysondre and Taerar).
- **Several loot and bidding modes, including whisper bidding for PUGs.** Choose Minimum Bid Values, Static Item Values, Roll-Based Bidding, or Zero-Sum DKP. Guild members with the addon get a bidding window that pops up on its own. Players without the addon, including PUGs, can still take part by whispering `!bid`, `!dkp` and `!standby`.

### What's Included

#### New UI
- 7-tab main window with side tabs and a collapsible right-hand panel.
- Roster columns you can switch between class, spec, role, lifetime gained/spent and addon version.
- Class distribution graph under the filters.
- Officer Bidding window with min/max bid, bid timer, live bid list, Award Item and Disenchant buttons.
- Player Bidding window with quick +1 / +5 / Half / Max buttons, Cancel Bid and Pass.
- Options are also available from the game's **Options -> AddOns** menu (`/dkp settings`).

#### Raids and World Bosses
- The Barrow Deeps (8 bosses): Deepscar Matriarch, Elder Tangleclaw, Khalith the Dreadspinner, Well of Sorrow, Amethrax, Del'lynar Songwood, Ravus and Darlissa, Sonya Darkhallow.
- Hyjal Summit (13 bosses): Bandalar, Ancient of Decay, Time-Lost Battalion, Sylvestris Dusksong, Old Gloomlurker, Gharalis the Abyssal, Kathris the Haunted, Anara Chillwind, Elder Minderel, Tracker Stillwind, Council of Thorns, Nythus the Dreambound, The Wild King.
- Onyxia's Lair: Onyxia.
- World Bosses (7): Azuregos, Lord Kazzak, Emeriss, Lethon, Ysondre, Taerar, Prince Thunderaan.
- Optional automatic DKP awards on boss kills.

#### Multiple Teams and Syncing
- Create and rename raid teams (Guild Leader only).
- When an officer starts the Raid Timer, everyone in the raid switches to that raid's team.
- On login, a player who belongs to only one team is put on that team automatically.
- Officer whitelist to control who can edit and broadcast DKP.
- "Merge Last 2 Weeks" and "Full Broadcast" options to get everyone caught up.

#### Bidding and Loot
- Minimum Bid, Static Item Values, Roll-Based and Zero-Sum modes.
- Default minimum and maximum bid values per gear slot.
- Whisper commands for players without the addon: `!bid`, `!bid cancel`, `!dkp`, `!standby`.
- Loot History and DKP History with search, plus right-click edit and delete for officers.
- Item Prices list showing each item's price and disenchant count.

#### Combat-Safe Syncing
- Addon messages that would be blocked during a boss encounter are held and sent once the fight ends, so boss kill awards and raid timer ticks aren't lost.
- Bidding is paused during an active boss encounter and can be run once combat ends.

---

CommunityDKP Forever continues CommunityDKP, which was itself forked from [MonolithDKP](https://www.curseforge.com/wow/addons/monolith-dkp). It has been rebuilt for World of Warcraft: Forever.
