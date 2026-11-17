# Market Ledger

Guild-wide auction house prices for **World of Warcraft Forever**: price checks in chat, and a
shared price history at **https://goblin.trading**.

This repository is the complete source of the two things players install, published so anyone can
check exactly what they do:

- [`addon/MarketLedger`](addon/MarketLedger): the in-game addon (Lua).
- [`app`](app): the Market Ledger companion app for Mac and Windows (Go).

## The addon

Runs inside WoW, which gives addons **no file access and no internet access**.

- **Price checks.** It watches guild, officer, party, raid and instance chat for lines that start
  with `?` followed by an item link, and ignores everything else. It doesn't store or forward chat.
  When it sees a price check it sends a hidden in-game addon message (prefix `MktLedger`) to the
  same channel: a number saying how many days old its price for that item is. After about a second
  every copy picks the freshest price (ties: alphabetical by name), and only that one replies in
  chat, then sends an "answered" note. See `OnChat`, `OnAddonMessage` and `Decide` in
  `MarketLedger.lua`.
- **Prices** come from [Auctionator](https://www.curseforge.com/wow/addons/auctionator) and, if
  the app is installed, from `Data/Feed.lua`, the guild's merged prices the app writes there.
- **Saved data** (`MARKETLEDGER_DB` in `SavedVariables/MarketLedger.lua`): item names and
  categories, and for each of your characters its name, class, race, level, faction, professions
  and known recipes; and the auction house scans you run with Auctionator (from addon 0.8.0): when
  each scan ran, whether it was a full scan, and the cheapest price and number listed of each item
  it saw; and (from addon 0.9.0) each character's own auctions as the auction house reports them:
  item, quantity, price, time left and whether it sold, and (from 0.27.0) the deposit each post cost. The website shows these on your character
  page (what's up, what you've posted, your share of each market) and on item pages. From addon
  0.10.0 it also saves the price list of each commodity you search: units up at each price and its
  sellers (from 0.11.0, the seller names the auction house shows, not only how many), shown on item
  pages as market depth. It also saves its own version number, so the server can turn away data
  from a version known to save it wrongly.
  Newer addons also save what each merchant you open sells (`Vendor.lua`):
  the merchant's NPC ID and name, and each item's price, units per purchase and limited stock left,
  so the website prices vendor materials with this game's prices rather than Classic's. Nothing
  about your character or what you buy.
  Newer addons can also search a short watchlist again every few minutes while the auction house
  is open (up to 15 commodities your recipes use or make, plus your buy list; `Watch.lua`), saved
  the same way, so the website can estimate what sells. It waits while you search, post or buy,
  and is off unless you switch it on in Settings.
- A minimap button and a guide window (`/ledger`). Nothing opens by itself.

## The app

A menu bar (Mac) / system tray (Windows) program. Everything it does is in `app/*.go`:

| | |
|---|---|
| **Reads** | Only `WTF/Account/<account>/SavedVariables/Auctionator.lua` and `MarketLedger.lua` in your WoW Forever folder, checked every 30 seconds (`sync.go`); and the price file it writes (`Data/Feed.lua`, below), hashed to check it's still the one it wrote, never sent. It finds the folder from Battle.net's config file and the usual install places (`wow.go`), or the folder you pick. |
| **Writes** | Only `Interface/AddOns/MarketLedger` (installing/updating the addon) and its price file `Interface/AddOns/MarketLedger/Data/Feed.lua`, plus its own settings and log (Mac `~/Library/Application Support/MarketLedger/`, Windows `%APPDATA%\MarketLedger\`). |
| **Sends** | Only to `goblin.trading` (versions before 0.3 used its other name, `wow-market.apps.inevitable.fyi`): a one-time anonymous registration (platform and app version), and the two files above when they change, each with the app's version (so the server can turn away a version known to send bad data, and tell you to update). From `Auctionator.lua` it sends **only** the price database, vendor price cache and the time of the last scan; Auctionator's settings, shopping lists and its posting history stay on your computer (`strip.go`). **Show what's sent…** in its menu saves those exact upload bodies (the same bytes, from the same code) to a `What is sent` folder beside its settings and opens it, without uploading anything (`preview.go`). |
| **Downloads** | The merged price file every ~10 minutes, the addon when a new version is out, and a version list to tell you when the app has an update. |
| **Starts** | At login (Mac: `~/Library/LaunchAgents/fyi.inevitable.marketledger.plist`; Windows: the per-user `Run` registry value `MarketLedger`), unless you untick "Start at login". |

It doesn't read your keyboard, clipboard, screen or chat, doesn't touch Battle.net or your
password, and doesn't need admin rights. It listens only on `127.0.0.1:47613`, so a second copy
(or the Windows installer) can ask the running one to quit.

Builds: the Mac app is signed with Apple Developer ID *Jake Gaylor (HNDPMQPF22)* and notarized by
Apple (`codesign -dv --verbose=2 "/Applications/Market Ledger.app"`). Windows builds are not
code-signed; each release's VirusTotal report is linked on the site's download page.

## Building

- App: Go 1.26. `cd app && go build .` (Mac needs cgo for the menu bar). `release.sh` makes the
  signed release builds and the Windows installer (`installer.nsi`).
- Addon: copy `addon/MarketLedger` into `World of Warcraft/_forever_/Interface/AddOns/`.

This repository is published from the private repo that also holds the website; changes land here
with each release.

## License

MIT. See [LICENSE](LICENSE).
