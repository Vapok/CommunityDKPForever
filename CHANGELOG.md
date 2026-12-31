# Changelog

All notable changes to CommunityDKP Forever are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers follow [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.2.0] - 2026-12-31

> **All-in ties under Decline Low Bids, and fixes for multiple copies and anti-snipe.** Thanks to \<Cult of the Boar\> (RP Alliance) for testing v2.1.1 and sending the feedback behind these changes.
> Officers who run loot should update to v2.2.0. Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Allow All-In Ties.** A new checkbox under **Decline Low Bids**, in the **Bid Announcements** card in Looting Modes. It is off by default.
  - **How it works.** Decline Low Bids normally refuses a bid that doesn't beat the current bid, including one that only ties it. With this on, a tied bid is accepted when the new bidder and every bidder it ties are all-in. A bidder is all-in when they can't bid any higher, because they have reached their full DKP balance or the item's Max Bid.
  - **Raid chat line.** When bid announcements are on, an accepted all-in tie is posted to raid chat, such as `All-in tie: <Name> also bids 100 DKP`. The tied bidders can then `/roll` it off.
  - **Where it applies.** It works in Minimum Bid Values, and in Zero Sum when Zero Sum uses Minimum Bid. MS and OS bids never tie each other.

### Changed

- **Declined bids no longer extend the anti-snipe timer.** Only accepted bids add time to the bid timer, so a bidder can no longer keep an auction open with bids that are refused.

### Fixed

- **Decline Low Bids with multiple copies (xN).** A bid is only refused when enough bids at that amount or higher already cover every copy. With two copies and a bid of 100, a bid of 90 is now accepted. A refused bid shows the amount needed to win a copy, not just the highest bid.

### Upgrade Notes

- Officers who run loot should update to v2.2.0. A Loot Master on an older version still refuses all-in ties.
- An officer on an older version who saves Looting Modes settings can reset Allow All-In Ties back to off.
- Existing DKP, loot history, prices and settings are not changed.

---

## [2.1.1] - 2026-12-31

> **Multiple copies of one item, clearer bid feedback and reliable `!dkp` replies.** Multiple-copy auctions work best when everyone runs v2.1.1. Older versions can still bid in them.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Multiple copies (xN).** When a boss drops two or more of the same item, one auction covers every copy.
  - **Copy count.** The addon counts the copies it finds in the loot. The Loot Master can change the count until bidding starts. Bidders see the count, such as `x2`, in the announcement and in the bid window.
  - **Proposed winners.** The addon proposes up to one winner per copy, using the ranking each looting mode already uses. Top bids win in Minimum Bid Values, top rolls in Roll Based Bidding, and so on. Nothing is awarded until the Loot Master confirms.
  - **Review before you confirm.** The Winners panel lets the Loot Master change a winner, add or remove one, or edit a price. Warnings show for a tie, a copy with no winner, a price outside the minimum or maximum, a bidder who can't cover the price, and a player who would win twice. A warning never stops an award.
  - **Every looting mode.** Multiple copies work in Minimum Bid Values, Static Item Values, Roll Based Bidding, Zero Sum, MS > OS +1 and Loot Council. In Loot Council the council picks up to the copy count, and each winner can have their own reason. In Zero Sum, each copy's price goes into the bank or back out to the group once.
  - **One record per copy.** Each awarded copy is its own loot and DKP history entry. You can reassign or delete one copy without touching the others. Copies nobody wins stay in Loot Drops.
- **Multiple Copies (xN) settings** under **Modes**:
  - **Winner price** for bid-priced auctions: **Lowest winning bid**, **Highest losing bid**, **Next bid down** or **Own bid**.
  - **MS / OS prices**: price **Separate by tier**, so MS and OS winners are priced from their own bids, or use **One shared price** across both.
  - **Allow one player to win more than one copy.** Off by default, so the addon warns before one player gets a second copy.
  - Officers set these once, and they apply to the whole guild or Community Team.

### Changed

- **Bid feedback in Submit Bid and Loot Drops.** Each bid, pass or cancel shows its state right away:
  - **Sending...** while the bid travels to the Loot Master.
  - **Accepted**, with the amount or roll range.
  - **Refused**, with the reason shown in the window, such as below the minimum, above the maximum or over your balance. Refusals used to appear only in chat.
  - **Not sent** when you click during an encounter. The window tells you to try again after the fight.
  - **Not confirmed** when no answer comes back, for example when the Loot Master doesn't run the addon. Your bid may still count, so check chat before you bid again.

### Fixed

- **The bid box no longer changes while you type.** A higher bid arriving from the bid list no longer replaces the amount you entered. An empty box can still be filled in for you.
- **`!dkp` whispers get a reply more reliably.**
  - Full-width `！dkp` works the same as `!dkp`.
  - Officers answer `!dkp` whichever Community Team view is open. When an officer is viewing a team they only play in as a member, the reply comes from guild data.
  - A reply blocked by an encounter is sent once the encounter ends.
  - Turning the whisper channel back on takes effect straight away, without a `/reload`.
- **Manual Adjustment hints match the window.** The help text now points to right-click **Select All** and the Filters tab's **In Party/Raid** option, which are the controls you actually use.

### Upgrade Notes

- Single-copy auctions work exactly as they did in v2.1.0. Existing DKP, loot history, prices and settings are not changed. The Multiple Copies (xN) settings use their defaults until an officer sets them.
- Older versions can still bid in a multiple-copies auction, but they don't get the new bid feedback. Update everyone to see the full experience.

---

## [2.1.0] - 2026-12-30

> **Guild Guest Pass, guild crest watermark and new bid slots.** Guest Passes need v2.1.0 on both sides, so officers update first and then raiders.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Guild Guest Pass.** A player outside your guild can view one of your guild's teams and take part in its raids. Guild members stay in Guild Mode as before, and no separate copy of the team is made for them.
  - **Granting access.** Open **Guest Access** from a guild team's Team Overview. You can send a direct invite to a character, or share a Guest Join Code that the player redeems. Either way, an officer approves before the player gets any data. Up to three officers can handle requests, so the team keeps working when one of them is offline.
  - **Guest Team view.** A guest finds the team in their Community Teams list, marked with a **Guild Guest** badge and the guild's name, such as `Thursday Kara · <Guild Name>`. They see the roster, standings, DKP and loot history, prices, looting mode and Raiding Schedule, plus the team's raids on the WoW Calendar.
  - **Live raid participation.** Guests can bid, roll and send Loot Council responses in the team's live raids. Officers see each guest once, with a **Guest** tag on their bid or award.
  - **Pass holders.** **Pass holders** lists everyone who has a pass for the team. A holder whose roster row was removed by an older version shows an **End Pass** button.
  - **Guest cleanup.** Removing a guest from the roster asks you to confirm and names the guests who will lose their pass. A guest can delete their own Guest Team to leave it. A guest who joins the guild has their pass end automatically.
- **Guest icons on the Guild Roster.** Officers see a teal banner next to players with an active Guest Pass, and a muted icon for guest invites still waiting on the roster. The icons show in DKP, MS > OS +1 and Loot Council modes and update live, so you don't need to `/reload`.
- **Guild crest watermark.** A faint version of your guild's crest sits behind Guild Mode content on the Guild Roster, Loot Drops, Bidding, Submit Bid and Loot Council windows. It sits in a curved shield frame and is background only, so it never blocks clicks or changes the layout.
  - A **Guild crest watermark** checkbox in Options > General turns it off. It is on by default and applies to this account only.
- **Recipe and Tier Token bid slots.** Recipes and raid Tier Tokens now have their own Minimum and Maximum bid slots, separate from Other.
  - Until you set a Recipes or Tier Tokens slot, it uses your Other value, so nothing changes for those items.
  - Prices saved for specific items in the Pricing tab keep their saved price and still take priority over the slot defaults.
- **Lifetime Adjustments and Total on player tooltips.** Hover over a player in the Team Roster or the Officer Bidding window and the tooltip footer shows four lines: Lifetime Earned, Lifetime Spent, Lifetime Adjustments and Total.
  - **Total** is the player's current DKP.
  - **Lifetime Adjustments** covers DKP changes that are not awards or loot, such as weekly decay, negative adjustments and corrections.
  - Lifetime Earned, Lifetime Spent and Lifetime Adjustments always add up to Total, and zero values still show as `0`.

### Changed

- **Only guild members count as officers in a guild raid.** Loot Council members must be guild members too. Guests can send Loot Council responses, but they never vote and never see other players' responses.
- **Ended passes are refused in DKP modes.** A player whose pass ended while they stay on the roster is refused in DKP raids. Under MS > OS +1 they can still raid as a regular player.
- **Unanswered guest requests stop after 7 days.** The guest is told once in chat that no officer answered, and the request is removed.
- **Lifetime tooltip values are colored by sign.** Green when positive, red when negative, and white at zero. A positive adjustment shows a plus sign. The same lines appear in Guild Mode, Community Teams and Guild Guest Teams, using that team's own totals.
- MS > OS +1 and Loot Council tooltips are unchanged.

### Fixed

- Guest Teams no longer show Community Teams' "Not joined yet" rings or "On team" tooltip lines on guild roster rows.

### Upgrade Notes

- Guest Passes need v2.1.0 on both sides. Older versions don't show Guest Teams and ignore the new messages.
- Existing teams, DKP, loot history, item prices and settings are not changed. The new crest option defaults to on, and the new Recipes and Tier Tokens bid slots fall back to your Other value until you set them.
- The first guest sync for a large guild can take a few minutes. The Guest Team shows that data is still arriving until it finishes.

---

## [2.0.1] - 2026-12-28

> **Update officers first.** Officers should update before everyone else, and everyone should update so both sides get the repair fixes.
> If you see the Guild Sync restore message after updating, check recent DKP and loot history. An award you already re-entered by hand may now appear twice, so delete the duplicate.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Fixed

- **Awards could disappear during a repair.** A Guild Sync repair could silently remove a recent award from an officer's data. That loss could later spread to other players, including the officer who made the award. Repairs now keep every change your history holds.
- **Repairs that can't finish explain why.** Instead of timing out in silence, a repair that can't finish now tells you why in chat, such as too much data or the officer being busy. A failed repair never changes your data.
- **No false timeouts in combat.** Combat and lockdowns no longer cause a repair to time out. A repair waits for combat to end, and every waiting step has a limit, so nothing waits forever.
- **Repair stalls after a comparison.** A rare stall while your data was being compared could leave a repair stuck until `/reload`. It now retries on its own.

### Changed

- **Another officer takes over.** If an officer can't send repair data, for example because their own history has a gap, another online officer is asked instead. Failed attempts no longer favor the same officer, so the request goes to whoever can serve it.
- **Officers get a reason.** An officer who can't serve a repair gets one chat line, with the reason and what to do. A one-off hiccup stays silent.

### Added

- **Missing changes are restored at login.** If your saved data is missing a change that your own history still holds, the change is restored at login. Officers get a chat line when this happens, asking them to check for a duplicate. Awards that no journal still holds must be entered again by hand.

### Upgrade Notes

- **Officers update first, then everyone else.** Versions before 2.0.1 keep the old repair behavior, so both sides need the update to get the full benefit.
- **Check for duplicates after the restore message.** If an officer re-entered or corrected a missing award by hand before updating, the restore can add it a second time. Delete the extra copy in DKP or Loot History.

---

## [2.0.0] - 2026-12-22

> **Full release.** Adds two new looting modes, Loot Council and MS > OS +1, for six looting modes in total. Also adds Main Spec / Off Spec bidding, Team Overview with team messages and Raiding Schedules, and a faster, smoother addon.
> **Update together.** Versions 1.x and older do not sync with 2.0.0. Officers update first, then raiders. Update before you use Loot Council.
> Please report any issues on [GitHub Issues](https://github.com/Vapok/CommunityDKPForever/issues).

### Added

- **Loot Council looting mode.** Raiders pick BiS, Major, Minor, Off Spec or Pass. The council votes, and the Master Looter awards the item. No DKP is spent.
  - Your equipped items for that slot go with your pick, so the council can compare gear.
  - Officers promote members to the council in Team Information or from the roster right-click menu.
  - Players without the addon can whisper `!lc` with their pick and a short note.
  - An optional tiebreak roll is available, either `Auto roll` or `Players /roll`. It's off by default.
  - The item owner can Roll, Re-roll or Clear a tiebreak.
  - Each candidate's loot count for the last 30 days shows, so the council can see who has had loot lately.
  - Loot History shows the award reason. The Disenchants tab counts disenchant awards, and the Roster's DKP column hides.
- **MS > OS +1 looting mode.** Main Spec always beats Off Spec. Among Main Spec rollers, the lowest +1 wins, then the highest roll. Each Main Spec win adds a +1.
  - Players without the addon roll `/roll 100` for MS and `/roll 99` for OS.
  - **Track separate OS +1** is off by default. When it's on, Off Spec wins add an OS +1 too.
  - The DKP tools step back. Adjust DKP becomes Adjust +1, with Post +1s and Reset +1s. Pricing becomes Disenchants. DKP History hides, and the DKP award and cost cards in Options hide. DKP chat commands and boss kill awards pause.
  - Your DKP stays put, and switching back brings everything back.
- **Main Spec / Off Spec bidding.** Bidders choose MS or OS with each bid. MS always outranks OS, no matter the amount or roll. MS and OS labels show on bidding, loot drops, award confirms, raid announcements and Loot History.
  - By whisper, use `!bid os 50` or `!bid 50 os`. A plain `!bid` counts as MS.
  - Turn it off under Looting Modes if you don't want it.
- **Team Overview tab.** Every Community Team and every guild gets a Team Overview at the top of the side rail. It shows the team message, the Raiding Schedule and the officers.
  - **Team message.** Team Leaders and Co-Leaders set a message of the day. Each player chooses whether updates print in chat.
  - **Raiding Schedule.** Up to 3 weekly raid slots, each with a day, start time, length and an optional label, plus a note. Times are in server time.
  - **WoW Calendar raid markers.** Teams with a schedule show on the WoW Calendar. Click a marker for the Raid Detail panel. Nothing is added to the server's calendar.
  - **12-hour or 24-hour times.** Pick one under WoW Calendar in Options.
- **Account-wide Change Log hide.** Ticking **Don't show again** hides the Change Log on every character on your account. It still shows once for each new version.
- **Reopen closed loot windows.** The minimap menu lists the Bid or Roll Window, Auction Window, Loot Response and Council Voting, so you can bring back a window you closed. `/dkp bid` and the timer bar Bid button open the right window for your looting mode, including for officers after End Bidding. In Loot Council or MS > OS +1, with nothing to bid on, you'll see "Nothing to bid on." Officers in Zero Sum mode also get **Zero Sum Bank** in that menu, which opens the bank on its own, even when nothing is up for bid or the bank is at 0.

### Changed

- **DKP Roster is now Team Roster.** "Manage DKP Roster" is now "Manage Team Roster."
- **Faster.** Login, `/reload`, roster and history tabs, team switching, Validate and Repair, bidding in combat, and HTML, CSV and XML exports are all quicker.
- **Guild Sync applies changes as they arrive** and no longer needs a full merge. If your data falls behind, Snapshot Repair pulls a clean copy from an online officer. It pauses during boss fights.
- **Community Teams compact old history** automatically, so saved files are smaller. Catch-up transfers arrive in smaller pages.
- **Switching looting modes keeps your data.** DKP, Loot History and +1 counts stay put.

### Removed

- **Guild Mode Full Broadcast and Merge buttons.** Settings and history now sync on their own.

### Fixed

- Includes all the fixes from 1.2.2 through 1.2.5, such as boss-kill DKP bonuses, standby opt-in retries, Log Bids guild loot sync, and raid invites from the DKP table.

### Upgrade Notes

- **Versions 1.x and older don't sync with 2.0.0.** Everyone in a guild or team should update together. Officers first, then raiders.
- **Update before you use Loot Council.** Older clients, including v2.0.0 alpha and beta builds, may pause on council changes or show a zero-DKP row for a non-addon player. No DKP moves.
- **Rolling back to 1.2.4 is safe.** Community Teams you haven't changed on 2.0.0 stay editable. Saving a team message or Raiding Schedule upgrades that team's storage, so update before you save one.

---

## [v1.2.5] - 2026-12-14

Version 1.2.5 fixes automatic boss kill DKP bonuses that were not paying out on WoW Forever raids. Your saved data carries over as it is.

### Fixed

- **Boss kill bonuses now award.** When a raid boss dies, the automatic boss bonus is awarded to the raid again, in both Guild Mode and Community Teams. The kill also sets the active boss and zone for loot tracking, and runs boss discovery and the standby opt-in once per kill, with no double awards.
- **Wipes and 5-player dungeons do not award.** A wipe awards nothing and does not change the current boss. 5-player dungeons only record the boss and never award the bonus or open standby.
- **Standby opt-in announcements are not dropped.** If chat is locked when an encounter ends, the standby opt-in announcement waits briefly and retries instead of being lost.
- **Manual award notice.** If a successful raid kill has no readable boss name, the raid leader gets a chat line asking them to award the boss bonus manually.

---

## [v1.2.4] - 2026-12-12

Version 1.2.4 fixes two problems. Guild Mode loot with **Log Bids** turned on now reaches other officers and guild members reliably, and returning from v2.0.0 no longer locks every Community Team. Only the teams that need it stay read-only. Your saved data carries over as it is.

### Fixed

- **Guild loot syncs with Log Bids on.** In Guild Mode, when a Static or Zero-Sum mode is set with **Log Bids** turned on, awarding, deleting, or reassigning loot now syncs reliably to other officers and guild members. This includes the bid list shown in Loot History tooltips. The fix applies to new awards from this version on, so older rows are not re-sent.
- **Read-only protection is per team.** Returning from v2.0.0 to this version no longer locks all of your Community Teams. Only teams that v2.0.0 upgraded, or that contain data from a newer version this addon doesn't recognize, are read-only. Untouched teams in the same profile stay fully writable and keep syncing. Read-only teams remain browsable (roster, history, loot), show a banner explaining why, carry a `read-only` tag and tooltip in the team picker, and have their editing controls disabled. Their saved data is not changed. Guild Mode is unaffected.

### Upgrade and Mixed-Version Notes

- Guildmates on v1.2.1 through v1.2.3 still receive the loot entry and apply DKP costs normally, without errors.

---

## [v1.2.3] - 2026-12-11

Version 1.2.3 makes Community Team membership easy to read. Every roster row now shows whether the player has actually joined the team, so you can tell a roster-only player from a member. Officers can invite roster players to the team straight from the roster, and the raid invite options in the DKP table no longer error on this client. Your saved data carries over as it is.

### Added

- **Membership states on the roster.** Every row in a Community Team roster shows one of three states. Team members all see the same ones:
  - **On team.** The player has joined. Hover for "Has joined this team on their side."
  - **Not joined yet.** The player is on the roster but hasn't joined on their side. Hover for "On the roster, but has not joined the team on their side."
  - **!bid only.** The player isn't joined, and no addon has been seen on that character yet. They bid by chat.
- **Invite to team.** Officers can right-click a **Not joined yet** or **!bid only** player, or a selection of them, and choose **Invite to team**. The option doesn't appear for players who are already On team, for non-officers, or in Guild Mode.
- **Invite all not joined (N).** Invites every **Not joined yet** player on the roster in one click, up to 40 at a time. **!bid only** players are left out. Invite again for the rest.
- **Invite prompt for the player.** The invited player gets a prompt that names the team and the officer who sent it. Accepting joins them to the team, and their roster and DKP data arrive. Nothing changes if they click **Not Now**. Their state flips to **On team** on your roster once they join.
- **Invite not delivered.** If the invite can't reach the player (they're offline, they don't answer within a few seconds, or they don't run the addon), the officer gets a message and an **Invite not delivered** box:
  - The team code is in a box you can select and copy, for Discord or a whisper.
  - **Whisper invite** sends a plain-language whisper to that player. It explains how to install or update CommunityDKP Forever from CurseForge, then whisper back, or join the raid and accept the Join prompt. It doesn't include the team code. The button works for one player at a time and is disabled while they're offline.
- **Existing members are counted.** Players who already synced team data with an updated officer show **On team** once you update, without logging in again. Players you've only seen running the addon in a raid show **Not joined yet** until they join.

### Changed

- **The green Addon check is replaced by membership states.** A roster-only player no longer looks like a joined member, and roster-only players are no longer labelled **Offline** in roster tooltips or team status.
- **Joined status survives relogs.** A player who has joined stays **On team** when they log off or when officers `/reload`.

### Fixed

- **Raid invites from the DKP table no longer error.** **Invite <name> to Raid** and **Invite Selected to Raid** showed a Lua error on the Forever client. They now use the group invite that client supports. If a client can't send group invites at all, you get one chat line saying so.
- **Clearer error messages.** Window and sync setup errors now tell you to type `/reload`, and to report it to the addon author if it keeps happening, instead of pointing you at a command meant for the Guild Leader.

### Upgrade and Mixed-Version Notes

- **Officers: update first.** Rows added before this version show **Not joined yet** until an updated officer is online.
- If an officer on an older version re-adds a removed player, the row can still read **On team**. To fix it, remove and re-add the player from an updated client.
- Players on v1.2.2 don't see the invite prompt. Use **Whisper invite** to send them the plain-language message, or have them join the raid and accept the Join prompt.
- **Known limitation:** a player who leaves a team still shows **On team**, because leaving only happens on their side and nothing is sent to the team. If someone has left, remove them from the roster to clear it. A fix is planned for a later release.

---

## [v1.2.2] - 2026-12-10

Version 1.2.2 makes Community Teams sync reliable, even when you're not grouped with your officers. It adds a **Sync Now** button, clearer sync status, and a waiting panel for teams whose data hasn't arrived yet. It also fixes Options and Looting Modes text boxes that ignored typing, and guild settings broadcasts that reverted to old values. Your saved data carries over as it is.

### Added

- **Sync Now** button in the Community Team bar. It asks a reachable officer for anything you're missing. Results appear on the button and in chat within about 15 seconds, and the button waits 30 seconds before it works again. The possible results are:
  - **Team data is up to date.** Nothing was missing.
  - **No officer reachable.** Your saved data is unchanged. Group with an officer, or try again when one is online.
  - **Interrupted, try again.** The transfer was cut off. Your saved data is unchanged.
  - **Waits for encounter.** During a boss fight, the request runs when the encounter ends.
  - **No other officers.** You're the only officer on the team, so there's nobody to sync with.
- **Waiting for team data** panel on the roster. It shows when you've joined a team whose roster, DKP and history haven't arrived yet, and fills in when the transfer completes.
- **Waiting for settings** strip at the top of Looting Modes. It shows until your guild or team's settings arrive.
- **Automatic sync outside your group.** Team data now arrives without a group in these cases:
  - When you join a team.
  - At login or `/reload`, with a short random delay so a whole raid doesn't ask at once.
  - When you switch to a team.
  - When an officer you know is online in your guild or friends list comes online.

  Automatic requests go only to officers your addon can see are online. A request to officers who aren't known to be online happens only when you press **Sync Now**.
- **Group heartbeat.** Grouped officers and members check in with each other every few minutes. A missed update gets caught without anyone having to edit DKP or reload.

### Changed

- **Five-state sync indicator.** The dot in the Community Team bar and the roster footer now shows **Up to date**, **Syncing**, **Behind**, **Waiting for data**, or **No officer heard** / **No teammates heard**. Hover for what each one means. The old **Offline** label is gone, since it suggested players were offline when the addon simply hadn't heard from a teammate.
- **Team roster membership is checked live.** Players who join or leave the team show up in the roster without a reload.
- **Looting Modes and Options text boxes stage as you type.** Typed values light up **Save DKP Settings** or **Save** right away. You no longer need to press Enter or Tab.
- **Broadcast popups ask first.** Clicking **Broadcast Values (Min and Max)** or **Broadcast Settings** with unsaved edits opens a **Save and Broadcast** / **Cancel** popup. **Save and Broadcast** saves and sends in one step. **Cancel** or Escape sends nothing and leaves your edits unsaved. With nothing unsaved, you get the usual **Yes** / **No** popup.

### Fixed

- **Community Team data transfers no longer fail on out-of-order messages.** Team data now arrives in small framed pieces that can be put back together in any order. Grouped raid and party sync still works with v1.2.2-beta.2 players.
- **Stuck Community Team members recover.** Members who were left with an empty team after an earlier version now catch up once they group with an officer, or automatically once both of you run this version.
- **Guild settings propagate reliably.** Guild settings edits and **Broadcast Values** no longer revert to stale v1.2.0-era values. Old settings pushes from older officers no longer overwrite newer guild values, and Save and Broadcast tells you in chat when it can't send (unsaved edits, not an officer, not in a guild, or Guild Sync still catching up).
- **Deliberate broadcasts win conflicts by realm time.** Newer values aren't overwritten when someone catches up. This works with v1.2.1 guildmates too.

### Upgrade and Mixed-Version Notes

- **Officers: update before your members. Members already stuck on an empty team recover by grouping once with an officer, or automatically once both of you run this version.**
- If your guild was hit by the v1.2.1 settings problem, one officer should click **Broadcast Values (Min and Max)** in Options and **Broadcast Settings** in Looting Modes once after updating.
- Out-of-group sync needs the officers you're asking to be on v1.2.2. A v1.2.2-beta.2 officer won't answer those requests, and **Sync Now** will report **No officer reachable**.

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
