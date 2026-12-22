# SessionTimer

A gold-per-hour farming tracker for World of Warcraft, in the spirit of KiwiFarm and MoneyLooter. It tracks everything you loot during a farming session, prices it with [Oribos Exchange](https://oribos.exchange) auction data, and shows your gold total and gold per hour live.

**Retail / WoW Forever only.** Formerly named GoldRush (renamed in 1.2.0).

## Features
- **Live stats:** session time, items looted, gold from quests, looted cash, item value, gold/hour and gold total.
- **Auction pricing via Oribos Exchange:** each item is valued at its realm (or region) market price. Items without price data fall back to vendor price.
- **Mailbox items and gold are never counted.** Anything you take from the mailbox is ignored, so collecting mail doesn't inflate your session. Optionally, `/st sources mobs` restricts counting to loot from mob and boss corpses only (no herbs, ore, chests, quest rewards or trades).
- **Bind on pickup items** are always valued at vendor price, because they can't be auctioned and any market data for them is stale.
- **Flyout panel:** click the small tab on the window's edge to flip out two views:
  - **Recent:** your newest loot first, with each stack's value.
  - **History:** your last 10 sessions with date, zone, duration, total and gold/hour. Hover a row for the full breakdown and scroll with the mouse wheel if they don't all fit.
- **Sessions:** a session runs from Start until you press **Reset**, which saves it to History. Sessions without loot aren't saved. Your live session survives `/reload` and relogging and comes back paused.
- **Window:** draggable and resizable. Position and size are saved. The flyout always matches the window's size and opens on whichever side has room.

## Installation
1. Install [Oribos Exchange](https://oribos.exchange) if you want auction prices (without it SessionTimer uses vendor prices only).
2. Get SessionTimer: on this page choose **Code > Download ZIP** and extract it, or clone the repo.
3. Put the files in a folder named exactly `SessionTimer` inside your client's `Interface/AddOns` folder, so you end up with `Interface/AddOns/SessionTimer/SessionTimer.toc`. A GitHub ZIP extracts as `SessionTimer-main`, so rename it to `SessionTimer`.
4. Start the game (or `/reload`) and type `/st start`.

## Quick start
1. Go farming and press **Start** (or `/st start`).
2. Watch gold/hour update as you loot. Pause with the same button.
3. Press **Reset** when you're done. The session is saved to **History** in the flyout.

## Commands
`/st`, `/sessiontimer` and `/gr` (kept from the old name) are the same command.

| Command | Effect |
|---|---|
| `/st start`, `/st stop`, `/st reset` | Control the session (reset saves it to History) |
| `/st show`, `/st hide` | Show or hide the window |
| `/st recent`, `/st history` | Toggle the flyout on that tab |
| `/st history clear` | Delete all saved sessions |
| `/st source realm\|region` | Which Oribos Exchange price to use (default: realm) |
| `/st sources any\|mobs` | `any` (default): count all loot except mail. `mobs`: count only loot from mob and boss corpses. Without an argument it shows the current setting. |
| `/st quality <0-5>` | Items below this quality are valued at vendor price only (0 poor, 1 common, 2 uncommon, ...) |
| `/st oe <itemID>` | Debug: print what Oribos Exchange returns for an item, e.g. `/st oe 2589` |

## Troubleshooting
- **"vendor prices only" in the window's title bar:** Oribos Exchange isn't loaded or isn't providing its price function. Make sure it's installed and enabled, then run `/st oe 2589` to see what it returns.
- **Gold from loot isn't counted:** looted gold is read from the game's localized "Gold / Silver / Copper" messages, so some client languages may not be counted yet.
- **Herbs, ore or chests aren't counted:** mobs-only mode is probably on. Run `/st sources any`.
- **Loot missing inside instances:** chat text the game flags as a restricted "secret value" can't be read and is skipped.

## Known limitations
- The Oribos Exchange link calls its `OEMarketInfo(item, table)` function and reads the `market` and `region` fields. If a client version of Oribos Exchange uses different names, prices fall back to vendor value. `/st oe` shows what it actually returns.
- History records the zone you were in when you first pressed Start.
- In mobs-only mode the loot window's sources are read to tell corpses from other sources. If the game doesn't expose them, the loot is counted rather than dropped. Personal-loot drops (Retail) don't open a loot window, so they aren't counted in that mode.

## Upgrading from GoldRush
SessionTimer is GoldRush under a new name (version 1.2.0).
1. Delete the old `GoldRush` folder from `Interface/AddOns`.
2. Your saved settings and session history don't carry over automatically, because WoW stores saved variables in a file named after the addon. To keep them, close the game, then in `WTF/Account/<your account>/SavedVariables/` copy `GoldRush.lua` to `SessionTimer.lua` and replace `GoldRushDB` with `SessionTimerDB` inside the copy.

## License
MIT. See [LICENSE](LICENSE).
