# CommunityDKP Forever (`CommunityDKPForever`)

Addon-specific domain rules and architecture invariants for **CommunityDKP Forever**, targeting **World of Warcraft: Forever (`1.60.1`, Interface `16001`, `AllowLoadGameType: standard, camelot`)**.

## Identity & Reference Repos
- **Ticket Prefix**: `CDKP` (branches: `feat/cdkp-XXX-<slug>` or `fix/cdkp-XXX-<slug>`).
- **Legacy Reference Repo (Read-Only)**: `../CommunityDKP` (classic v3.2.9 reference).
- **GitHub Repo**: `Vapok/CommunityDKPForever`
- **CurseForge Project ID**: `1832318` (slug `community-dkp-forever`, gameVersion ID `17053`).
- **In-Game Self-Test**: `/dkp test` (or `/commdkp test`; there is no `/cdkp`). Guild-Leader-only, not listed in `/dkp help` (`Modules/SelfTest.lua`).
- **Icon Texture**: `Interface\AddOns\CommunityDKPForever\Media\Textures\cdkp-medallion`

## Branch & Version Policy (effective 2026-12-10; v1 EOL 2026-12-22)
- **`v1` (`release/v1.2.5`, final `v1.2.5`)**: **EOL / retired (2026-12-22).** No further bug fixes, features, or backports. `v1.2.5` is the final 1.x release.
- **`v2` (`main`, last shipped `v2.2.0`; clean slate ready for the next `v2.x` milestone)**: **Single active release line.** All future updates (bug fixes, features, or otherwise) target `v2.x` (`main`) only. Do not create or target any `release/v1.*` branch.

## Tickets & Specs Locations
- **Open work**: new tickets go in `../Harness/projects/CommunityDKPForever/tickets/backlog.md` (ticket index: `../Harness/projects/CommunityDKPForever/tickets/INDEX.md`).
- **Shipped tickets**: `../Harness/projects/CommunityDKPForever/tickets/archive/` (`v1_0_0_backlog.md`, `v1_1_0_backlog.md`, `v1_1_1_backlog.md`, `v1_2_0_backlog.md`, `v1_2_1_backlog.md`, `v1_2_2_backlog.md`, `v1_2_3_backlog.md`, `v2_0_0_alpha1_backlog.md`, `v2_0_0_backlog.md`, `v2_0_1_backlog.md`, `v2_1_0_backlog.md`, `v2_1_1_backlog.md`, `v2_2_0_backlog.md`; the full pre-split snapshot is `../Harness/projects/CommunityDKPForever/tickets/archive/INDEX_v1_1_0_snapshot.md`).
- **Active specs**: `../Harness/projects/CommunityDKPForever/specs/` (index: `../Harness/projects/CommunityDKPForever/specs/INDEX.md`).
- **Shipped specs**: `../Harness/projects/CommunityDKPForever/specs/archive/` (`v1_0_0/`, `v1_1_0/`, `v1_1_1/`, `v1_2_0/`, `v1_2_1/`, `v1_2_2/`, `v1_2_3/`, `v2_0_0_alpha/`, `v2_0_0/`, `v2_0_1/`, `v2_1_0/`, `v2_1_1/`, `v2_2_0/`).

## Module Map
Load order is `CommunityDKPForever.toc`: new `.lua` files must be listed there, and the order matters (see each file header). Libraries load via `embeds.xml`.

| Area | Files |
|---|---|
| Bootstrap | `Core.lua` (defaults, helpers, palettes/backdrops), `Modules/CoreIndex.lua` (session-only indexes/caches: guild roster cache, `ValidateSender` memo, `GetTable` realm/guild key cache, per-bucket hash indexes; `AD-55`, loads right after `Core.lua`; also hosts the frame-free time-slice runner `Slice_*` and `GetGMTeamBucket`, `AD-56`; also the History tabs helpers, `AD-61` §3.6: `Index_Stamp`, lazy per-player `HistIndex_DKP` / `HistIndex_Loot`, sorted-insert `History_*` (`History_EnsureSorted`, replaces unconditional sorts) and `ClassHexFor`), `init.lua` (events, slash commands, DB setup), `CommunityDKP.lua` + `.xml` (main window; also hosts the AD-62 UI scheduler: `UIRefresh_*`, `PaneSelected`, `RunUIBatch`), `Data/TableUpgrades.lua` (SV upgrades) |
| Shared UI | `ConfigMenuTabs.lua`, `TableFunctions.lua`, `Modules/UI/{Theme,Widgets,MinimapButton,GuildWatermark}.lua` (`GuildWatermark.lua`, AD-94: per-account guild crest background behind Guild Mode windows; textures only), `Modules/{Options,SettingsPanel}.lua` |
| Guild comms | `Modules/comm.lua` (legacy GM wire: live only (AD-58); officer data, meta and bulk via `CDKPF-GSync`; `AllTabs`/`Merge`/`PreBroad` are retired and only produce a `LEGACY_PEER_NOTICE`), `Modules/CommGate.lua` (defers sends in encounter lockdown; O(1) collapse, sliced flush (AD-59)), `Modules/Sync.lua` (AceComm object; the Broadcast UI, `BroadcastFull`/`MergeTable_Create` and the sync-pip click are retired, AD-58) |
| Guest Pass (non-guild players) | `Modules/Guest/{Pass,PassSync}.lua` (guild-side Pass store and officer replication, `CommDKP.Guest.Pass`), `Modules/Guest/{Store,Wire,Snap,Serve,Pull,Access,HostAccess}.lua` (guest-side Guest Team store and provider for `PRM` (`Store.lua`), `CDKPF-Guest` transport (`Wire.lua`), snapshot pure builder/serve/pull, redeem and accept flows, officer request and invite flows), `Modules/Guest/{Live,HostLive}.lua` (live raid bridge: guest receive/send and Master Looter classification and capability), `Modules/Guest/{Labels,OfficerUI,OfficerDialogs,GuestDialogs,GuestOverview,GuestCalendar}.lua` (labels, Guest Access window, officer and guest dialogs, Guest Team overview and calendar source). `PRM/` only gains generic provider hooks and never names `Guest`, `CDKPF-Guest`, `__guest` or `__gpass` (`GP-002`) |
| Bid routing | `Modules/BidRouter.lua` (AD-87: view-only mode/role routing that reopens a loot window for `/dkp bid`, the timer bar Bid button and the minimap menu) |
| Multi-drop `xN` | `Modules/MultiDrop.lua` (`CommDKP.MultiDrop`, AD-98: pure grouping key, detection, ranking, proposal, prices, warnings, chat lines and the Loot Master's session-only state, including the `Hold` / `Release` freeze while Confirm is open; no frames, sends or saved data), `Modules/MultiDropUI.lua` (`CommDKP.MultiDropUI`: `xN` chip, Copies stepper, docked Winners panel and the multi-winner Confirm; reads and edits only `MultiDrop.state`; awarding is `CommDKP:AwardItems` behind `GateCommit`) |
| Bid feedback | `Modules/BidAck.lua` (AD-54 / AD-97: session-only accepted bid and last-click feedback; `BA:View` / `BA.Describe` are the only source both the Submit Bid window and Loot Drops paint from; the Loot Master answers every addon bid and roll, refusals as `k = "n"` with `WIRE_V` 1; no request id, no direct addon-message calls) |
| DKP features | `Modules/{Bidding,BidInterface,BidSlots,Award,AutoAward,AdjustDKP,DKPHistory,LootHistory,LootPriceTab,ManageEntries,Standby,RaidTimer,ZeroSumBank,DKPModes,exportDKP,Validate,Repair,ClassGraph}.lua` (`BidSlots.lua`, AD-95: read-only Recipes / Tier Tokens min/max slot classification; unset slots read the Other value), `Modules/Modes/` (`Bidding.lua` hosts the AD-63 coalesced bid paint, `BidScrollFrame_Request` / `BidScrollFrame_Flush`, the guild `ShareBids` coalescer and the `BID_META` paint cache; `Award.lua` caches the sorted roster name list in `core.AwardNameCache`; `exportDKP.lua` builds each export with one `table.concat`) |
| `!dkp` whispers | `Modules/DkpWhisper.lua` (`CommDKP.DkpWhisper`, AD-96: parses `!dkp` incl. full-width `！`, routes it to the viewed officer context or the Guild fallback, and queues whisper requests (not bids) through a messaging lockdown; `WillAnswer` is a pure read for the chat filter; `CHAT_MSG_WHISPER` is never unregistered; loads right after `Modules/Bidding.lua`, whose handler body stays pinned) |
| PRM data / trust | `Modules/PRM/{Context,Store,Roles,Hash,Wire,Frames,Ops,Compact,Trust,Shell,Sync}.lua` (PRM sync engine is `PRM.SyncEngine`; `CommDKP.Sync` is the AceComm object). `Compact.lua` (AD-65): compaction cut policy plus the `BASE` codec/staging; it finds checkpoint slots with two O(1) indexed lookups `team.log[a][s]` (never `pairs(team.log)` scans). `Ops.lua` (AD-65): base v2 / floor / checkpoint index (O(1) checkpoint tracking). `Ops.lua` (AD-64): in-order live ops are applied in place by the incremental fold (`CanPatch` / `Patch`, session-only weak-keyed fold cache); anything else, or any foreign write fenced by `Ops:InvalidateFold` (`Record`, `GateCommit`, `RouteSet` on `mat`), takes a full rebuild. `ScheduleMaterialize` never cancels a running job (it owes one follow-up); `Ops:WhenSettled(teamId, fn)` runs mutators after the rebuild settles (returns `false, "queued"` while busy; mutators such as `Roster` / `Trust` take a `done` callback); `RebuildNow` is the full-rebuild ceiling path (`MaterializeNow` is test-only: never call it from `Modules/` outside `Ops.lua`); `Ingest` encodes each op once (`FitsWire` is skipped on the wire path). `Wire:EncodePage`/`SendText`: pages are encoded once at level 6 (AD-66). `Frames.lua` (CDKP-065, AD-70 §3): framed WHISPER transport that splits pages into pieces of at most 255 B, sent only through `Wire:SendFrame` (CommGate-wrapped) on the PRM SYNC and CTL prefixes |
| PRM UI / flows | `Modules/PRM/{Gate,GuildState,ContextBar,Join,Pull,Raid,Meta,Toasts,Roster,TeamDialogs,TeamTab}.lua` (`Meta` canonical-name row index (AD-66; built at the post-`Commit` hydrate). `Pull.lua` (CDKP-065, AD-70 §5): member pull engine; session-only state, triggered on login, team switch, officer coming online, retry and Sync Now; saved data is written by the Shell handlers) |
| Guild sync | `Modules/GuildSync/{Journal,Digest,Trust,Engine,Apply,Adapter,Snapshot,SnapWire}.lua` (`Snapshot.lua` / `SnapWire.lua` snapshot repair, AD-60: `SREQ`/`SOFF`/`SHDR`/`SACK`/`SCHK`, verify-then-swap, replay-above-cut; AD-89 repair resilience: an officer that cannot serve does not offer, and `SNAK` (decline / abandon / late, always one part, never changes data) tells the player why; every player and officer wait is bounded and pauses in combat or lockdown; `Digest.lua` digest v2 + session cache, AD-59; prefix `CDKPF-GSync`, outside PRM; GS-001/GS-002). Deliberate settings ops (`SET_*`/`PRICES` from Save/Broadcast) use an HLC `L` floor (`J:Author` `opts.hlc`, AD-68); bootstrap stays Lamport (`main` authors no IMPORT ops); publishing is gated by `CommDKP:CanPublishGuildSettings`. `Apply.lua` direct-applies verified ops via `ApplyVerified` (time-sliced, UI flush deferred while the main window is hidden; AD-58). AD-90 (CDKP-088): a repair replays every held change above the cut even with a gap, an officer with a gap sends no `CP` and a mismatch does not set `diverged`, and login restores held changes missing from the tables (`A:RestoreUnapplied`, before `Prune`) |

## Lua Namespace, Globals & Forever Name Rules
- Never pollute `_G`. Use the addon namespace table (`local _, core = ...`) and `CommDKP` addon object.
- **Main Window Access**: Always use `CommDKP:GetMainWindow()` instead of accessing `core.CommDKPUI` directly (`core.CommDKPUI` may be nil before deferred build).
- **Forever `"First Last"` Character Names**:
  - Do NOT call `UnitName("player")` directly for full player names (it returns only the first name on WoW Forever); use `CommDKP:GetPlayerName()`.
  - Do NOT strip realms via `string.find(name, "-") - 1`; use `CommDKP:StripRealm(name)` and skip `nil`.
  - Do NOT compare `sender` with raw `==` / `~=`; use `CommDKP:IsSelf(sender)` / `CommDKP:SamePlayer(a, b)`.
  - Use `GetGuildInfo("player")`, `UnitFactionGroup("player")`, and `CommDKP:IsPlayerGuildLeader()` rather than passing character names or checking roster rank prematurely.
- **Forever Engine Helpers**:
  - Use `CommDKP:ShowButtonGlow(button)` / `CommDKP:HideButtonGlow(button)` instead of `ActionButton_ShowOverlayGlow` / `HideOverlayGlow`.
  - Use `CommDKP:GetPlayerTalentSummary()` instead of removed `GetTalentTabInfo` / `GetNumTalentTabs` / `GetTalentInfo`.
  - Use `CommDKP:GetHoveredItemLink(tooltip)` instead of `GameTooltip:GetItem()`.
  - Use `CommDKP:ParseItemLink(...)` rather than unguarded `string.find` on `C_Item.GetItemInfo` returns.
  - Use `CommDKP:ApplyBackdrop(frame, key, bgRole, borderRole)` (`core.Backdrops` / `core.Palette`) instead of `BACKDROP_*` / `TOOLTIP_DEFAULT_*` globals.
  - Keep `math.random` spans strictly `< 2^31` and avoid unsupported `bit.*` functions (only `band`, `bor`, `bxor`, `bnot`, `lshift`, `rshift` are proven on the Forever client).

## SavedVariables Compatibility
- Preserve schema compatibility across all `SavedVariables` unless an explicit migration is specified:
  - `CommDKP_DB`, `CommDKP_Loot`, `CommDKP_DKPTable`, `CommDKP_DKPHistory`, `CommDKP_MinBids`, `CommDKP_MaxBids`, `CommDKP_Whitelist`, `CommDKP_Standby`, `CommDKP_Archive`, `CommDKP_Profiles`.
- Any `pairs()` / `next()` iteration over `CommDKP_DB` MUST guard against `__`-prefixed reserved keys (e.g., `Store.IsReservedKey(k)` or `k:sub(1, 2) ~= "__"`) used by Player-Ran Mode / Community Teams.

## UI v2 Widget Kit & Assets
- First-party UI outside `Modules/UI/Widgets.lua` MUST follow the UI v2 rules (`UI-001`..`UI-005`):
  - Use the `GameFont*` ramp instead of legacy `CommDKP{Large,Normal,Small,Tiny}*` fonts or bundled `uf_font`/`homizio_bold`.
  - Use `CommDKP.Widgets` (`W.CreateCard`, `W.ApplyPlaqueEdge`, `W.StyleEditBox`, `W.CreateReadOnlyTextBox`, `CommDKP.DD`) instead of stock `UICheckButtonTemplate` / `UIPanelScrollFrameTemplate` / `BasicFrameTemplateWithInset`, legacy edgefile backdrops, or direct `LibDD` selector dropdowns (except the 4 registered context menu frames).
  - Use addon-owned tab helpers (`CommDKP:SetTabs` / `CommDKP:ShowTabPane` in `ConfigMenuTabs.lua`, `CommDKP:CreateSideTab` in `Core.lua`, `CommDKP:SelectSideTab` in `CommunityDKP.lua`) instead of `PanelTemplates_*` or `CharacterFrame*`.
- Game-ready `.tga` textures live in `Media/Textures/` (uncompressed 32-bit RGBA, power-of-two).

## Player-Ran Mode (Community Teams — `Modules/PRM/`)
- PRM data lives under `CommDKP_DB.__prm` (no separate SavedVariable). Team tables are materialized from the op log (`PRM.Ops`). `__prm.schema 2; mat.DKPHistory/Loot are not persisted` (rebuilt from the log + compaction base).
- Permissions go through `CommDKP:CanManage(action, who, ctx)` (`Roles.lua`); every DKP commit goes through `CommDKP:GateCommit` (`Gate.lua`).
- Wire prefixes are only the four PRM prefixes `CDKPF-Ctl`, `CDKPF-Op`, `CDKPF-Sync`, `CDKPF-Raid` (`Wire.PREFIXES`); Guild sync's `CDKPF-GSync` lives outside PRM in `Modules/GuildSync/`.
- `PRM.SwitchContext` (`Context.lua`) is wrapped by `Raid.lua`, and `CommDKP:SetUIMode` (`ContextBar.lua`) by `TeamTab.lua`: check both when changing either.
- Design specs: `../Harness/projects/CommunityDKPForever/specs/archive/v1_1_0/` (`ad37_cdkp031_prm_foundations.md` through `ad44_cdkp038_manage_tab_dkp_rules.md`; index: `../Harness/projects/CommunityDKPForever/specs/INDEX.md`).
- Keep PRM code strictly isolated from legacy GM wire protocols:
  - Never reference legacy GM comm prefixes (`CommDKP*` / `CDKP*` outside `CDKPF-*`, `CDKP_PRM_*` popups, and `CommDKP_Team*` dialog frame names) inside `Modules/PRM/`.
  - Never call `SendAddonMessage*` directly inside `Modules/PRM/`; route all sends through `CommGate` / `Sync`.

## QA & Tests
- Static QA: `python3 ../Harness/tools/wow_qa.py --addon CommunityDKPForever` (addon rules: `../Harness/projects/CommunityDKPForever/tests/qa_rules.py`, incl. `LEG-001..005` guarding retired legacy GM prefixes, AD-57, and `TXT-001` guarding against `/dkp test` / `/commdkp test` in player-facing text, AD-60). It does not run the Lua suites.
- Headless suites live in `../Harness/projects/CommunityDKPForever/tests/`: the files listed in `addon.harness.json` `test_suites` (`lua5.1 <suite> "$PWD"`).
- Multi-client PRM simulator: `lua5.1 ../Harness/projects/CommunityDKPForever/tests/sim/run.lua [--scenario <name>] "$PWD"` (see `../Harness/projects/CommunityDKPForever/tests/sim/README.md`). Not in `test_suites`: a full run is very long. Use `lua5.1`; under `luajit` the golden-wire (7a) checks fail.

## Documentation & Release Notes
- Repo-only files (`addon.harness.json`, `CLAUDE.md`, `.pkgmeta`, `.git*`) stay committed but never ship: keep exclusions in `.pkgmeta` (`ignore:`), `.gitattributes` (`export-ignore`), and the `rsync` step of `.github/workflows/release.yml` (`package_release.py` has its own list).
- Maintain migration notes for MonolithDKP / Classic CommunityDKP -> CommunityDKP Forever.
- Use full raw GitHub image URLs (`https://raw.githubusercontent.com/Vapok/CommunityDKPForever/main/Media/...` with `%20` for spaces and `%28`/`%29` for parentheses) in `README.md`.
- Keep `../Harness/projects/CommunityDKPForever/releases/CURSEFORGE_DESCRIPTION.html` in sync when `README.md` changes (no `#anchor` links or TOC).

## Release Checklist (Version Sites & Commands)
**Gate:** no packaging or publishing until Vapok has approved Human Gate 2 (`../Harness/projects/CommunityDKPForever/tickets/INDEX.md`, `../Harness/projects/CommunityDKPForever/specs/archive/v1_1_0/gate2_v1_1_checklist.md`, or `../Harness/projects/CommunityDKPForever/state.json`) and `doc-editor` has updated `CHANGELOG.md` and `README.md`.

**Version sites (bump together in one pass, same `X.Y.Z` everywhere):**
1. `CommunityDKPForever.toc`: `## Version: X.Y.Z`
2. `Core.lua`: `core.MonVersion = "X.Y.Z"`, `core.SemVer = "vX.Y.Z"` (no `-r` suffix), and `core.BuildNumber = X*1000000 + Y*10000 + Z*100` (Y, Z <= 99; e.g. 1.2.1 = `1020100`; v1.0.0–v1.2.0 shipped on the legacy scale as `10000`/`10100`/`10200`).
3. `Localization/Localization.en.lua`: the release notes `CHANGELOG1`–`CHANGELOG8` (`CHANGELOG1` carries the `vX.Y.Z` title).
4. `CHANGELOG.md` and `README.md`: new `X.Y.Z` section and "What's New" text. These are written by `doc-editor` in its own commit, not the version-bump commit (for 1.1.0: `c971e47`). Then sync `../Harness/projects/CommunityDKPForever/releases/CURSEFORGE_DESCRIPTION.html`.

Do **not** change the AD-19 `10000` epoch comments and migration checks in `init.lua`, or `v1.0.0` in comments describing the old layout. Verify after the bump: `git grep -n "<old version>" -- ':!Libs' ':!*.md'` should return nothing except those historical comments.

**Commands (in order):**
1. Pre-release check and local deploy, in one call. NEVER run `lua5.1 run.lua` or `luajit run.lua` directly:
   `python3 "/home/vapok/Modding/WoW Forever/Harness/tools/run_tests.py" --addon CommunityDKPForever --mode fast --deploy`
2. Commit on `main`: `[release-manager] Release vX.Y.Z: <summary>`.
3. Tag and push: `git tag vX.Y.Z && git push origin main vX.Y.Z`. Published tags are never moved or re-pointed; a fix ships as a new patch version.
4. Publish (only after Gate 2): `python3 "/home/vapok/Modding/WoW Forever/Harness/tools/package_release.py" --addon CommunityDKPForever --publish-curseforge --publish-github`

Before tagging, confirm `.pkgmeta` ignores `addon.harness.json`, `CLAUDE.md`, and `.gitattributes`; `.gitattributes` marks them `export-ignore`; and any release workflow zip step excludes them.

### Pre-Release (Alpha / Beta) Versioning & Publishing
**SemVer format:** `X.Y.Z-alpha.N` or `X.Y.Z-beta.N`, with `N` in `1..9` and no leading zeros. No other tags are accepted (`rc` is rejected). The pre-release string applies to the version sites above: `.toc` `## Version: 1.2.0-beta.1`, `core.MonVersion = "1.2.0-beta.1"`, `core.SemVer = "v1.2.0-beta.1"`, and the `CHANGELOG1` title.

**`core.BuildNumber`** (integer; `base = X*1000000 + Y*10000 + Z*100`, AD-50):
- Final `X.Y.Z`: `base` (e.g. `1.2.1` → `1020100`).
- `X.Y.Z-beta.N`: `base - (10 - N)` (e.g. `1.2.1-beta.1` → `1020091`, `beta.2` → `1020092`, `beta.9` → `1020099`).
- `X.Y.Z-alpha.N`: `base - (20 - N)` (e.g. `1.2.1-alpha.1` → `1020081`, `alpha.9` → `1020089`).
- Ordering: `alpha.1..9` < `beta.1..9` < final. A pre-release of any `X.Y.Z` always lies in `(base-100, base)`, so it sorts above the previous release and below its own final. `BuildNumber` must stay `>= 1000000` (legacy builds `<= 10200` are all lower).

**`CHANGELOG.md` headings:** pre-releases use the exact heading `## [X.Y.Z-beta.N]`. For the final `X.Y.Z` release, place `## [X.Y.Z]` **above** any beta headings for that version (or fold/remove the beta sections). `package_release.py`'s `extract_changelog_notes` takes the first heading that starts with the version and does not stop at the `-` suffix, so a `## [X.Y.Z-beta.N]` heading placed above `## [X.Y.Z]` would supply the final release notes.

**Publishing:** pass `--release-type beta` (or `alpha`; default `release`):
`python3 "/home/vapok/Modding/WoW Forever/Harness/tools/package_release.py" --addon CommunityDKPForever --release-type beta --publish-curseforge --publish-github`
Human Gate 2 applies to every pre-release publish, not only final releases.

**Iterations:** never move a published tag. Each pre-release iteration (`beta.1` → `beta.2`) gets a new commit, a new tag (`git tag vX.Y.Z-beta.N`), and a new `BuildNumber`.
