-- Market Ledger: the Help tab: status and reference pages.
local _, ns = ...
local floor, format = math.floor, string.format
local C_DIM, C_GOLD, Atr, FeedRealm = ns.C_DIM, ns.C_GOLD, ns.Atr, ns.FeedRealm

local function Check(ok, text, hint)
  local mark = ok and "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t " or "|TInterface\\RaidFrame\\ReadyCheck-Waiting:14|t "
  return mark .. text .. ((not ok and hint) and ("\n     " .. C_DIM .. hint .. "|r") or "")
end

local function Since(t)
  if not t then return nil end
  local s = time() - t
  if s < 3600 then return format("%d minutes ago", floor(s / 60)) end
  if s < 86400 then return format("%d hours ago", floor(s / 3600)) end
  return format("%d days ago", floor(s / 86400))
end

local function StatusText()
  local lines = {}
  lines[#lines + 1] = Check(Atr() ~= nil, "Auctionator is installed",
    "Install Auctionator (CurseForge). Market Ledger's prices come from its scans.")

  local f = MARKETLEDGER_FEED
  local realm = FeedRealm()
  local n = 0
  if realm then for _ in pairs(realm) do n = n + 1 end end
  if type(f) == "table" and f.generated and n > 0 then
    lines[#lines + 1] = Check(true, format("Guild prices loaded: %d items, from %s (%s)", n, date("%b %d %H:%M", f.generated), Since(f.generated)))
    if time() - f.generated > 86400 then
      lines[#lines + 1] = "     " .. C_DIM .. "Over a day old: is the Market Ledger app running? Prices load when you log in or /reload.|r"
    end
  else
    lines[#lines + 1] = Check(false, "Guild prices",
      "Install the Market Ledger app (the website is at the bottom of this tab) to get everyone's scans. Until then, price checks use only your own scans.")
  end

  lines[#lines + 1] = Check(ns.db.lastAuction ~= nil,
    ns.db.lastAuction and format("Last auction house visit: %s", Since(ns.db.lastAuction)) or "Scan the auction house",
    "Visit the auction house and run Auctionator's Full Scan (see Scanning, below).")

  local profs = ns.db.chars[ns.charKey]
  local np, nr = 0, 0
  if profs then for _, d in pairs(profs) do np = np + 1; nr = nr + #(d.recipes or {}) end end
  lines[#lines + 1] = Check(np > 0, np > 0 and format("Recipes saved: %d from %d profession%s", nr, np, np == 1 and "" or "s") or "Recipes",
    "Open each of your profession windows once, so the website knows what you can craft.")

  local items = 0
  for _ in pairs(ns.db.items) do items = items + 1 end
  lines[#lines + 1] = Check(items > 0, format("Item names saved: %d", items), "These fill in a few seconds after login.")
  return table.concat(lines, "\n\n")
end

-- The reference pages, one after another on the Help tab.
local function HelpText()
  local function section(title, lines) return C_GOLD .. title .. "|r\n\n" .. table.concat(lines, "\n\n") end
  return table.concat({
    section("Status", { StatusText() }),
    section("Scanning", {
      "Prices come from auction house scans. Every scan anyone in the guild shares makes the prices better for everyone.",
      "1. Go to an auction house and open it.",
      "2. Click Auctionator's tab, then " .. C_GOLD .. "Full Scan|r. It takes a few minutes; you can keep the window open or come back.",
      "3. The Market Ledger app shares the scan once WoW saves it: when you log out or type " .. C_GOLD .. "/reload|r.",
      "Scan whenever you're at the auction house anyway. Once a day is plenty.",
      C_DIM .. "Check it arrived: open the website's Uploads page, or click the app's icon and choose \"See my uploads\".|r",
    }),
    section("Price checks", {
      C_GOLD .. "Ask the guild:|r type " .. C_GOLD .. "?|r and shift-click an item in guild, officer, party or raid chat. Up to three items at once.",
      "One player with Market Ledger answers, so the channel gets a single reply however many have it installed:",
      C_DIM .. "[Ledger] [Copper Ore]: 61c · 7-day usual 65c · 9238 listed · full scan 3h ago (4 scanners)|r",
      "That's the cheapest listing on the latest scan, the usual price (the middle of the last 7 days' typical cheapest prices, so one odd day or a few cheap units bought out in minutes don't move it), how many were listed, what the price is and how old, and how many people's scans agree.",
      C_GOLD .. "What a price is:|r " .. C_GOLD .. "full scan|r: seen in a full auction house scan. " .. C_GOLD .. "partial scan|r: seen in a search or an unfinished scan, which only looks at some items. " .. C_GOLD .. "day low|r: that day's cheapest, from Auctionator's daily record. " .. C_GOLD .. "not listed|r: a later full scan didn't find any, so the price is from when it was last seen.",
      "How old, by colour: white under 6 hours, " .. C_GOLD .. "yellow|r under 2 days, " .. C_DIM .. "grey|r older.",
      C_GOLD .. "Just for you:|r the Item tab, or type " .. C_GOLD .. "/ledger|r and shift-click an item.",
      "Guild prices refresh when you log in or /reload.",
    }),
    section("Sold-out alerts", {
      "When the guild's newest full scan finds a market this character can craft for nearly empty and well over its usual price, you get a chat line and a warning when you log in or /reload. Each market once; they usually refill within hours, so post a few soon.",
      C_DIM .. "Switch it off on the Settings tab (\"Alert when a market you can supply sells out\").|r",
    }),
    section("Where prices come from", {
      "1. You run Auctionator's Full Scan. WoW saves it to your computer when you log out or /reload.",
      "2. The Market Ledger app notices the new file and sends it to the Market Ledger server.",
      "3. The server keeps each person's scans separately. The price is the cheapest listing in the " .. C_GOLD .. "newest scan|r that saw the item; each day's history is the lowest and highest anyone saw. An uploader sending junk can be banned.",
      "4. Every 10 minutes the app downloads the merged prices into this addon.",
      "5. WoW reads them when you log in or /reload. If your own scan of an item is newer than the guild's, your scan is used.",
      C_DIM .. "The addon itself never touches the internet: WoW doesn't allow it. The app does the sending and fetching.|r",
    }),
    section("How sure are the numbers?", {
      C_GOLD .. "Seen:|r prices are real listings someone's scan found, at the time shown beside them. They can be out of date (someone bought it), never made up. Your own auctions are what your character had up.",
      C_GOLD .. "Worked out:|r the usual price, supply and trends are summaries of the last week's scans. Solid with a week of scans behind them, jumpy with only a day or two.",
      C_GOLD .. "Estimated:|r craft profit assumes the craft sells at the usual price and that you buy every material at today's cheapest, though buying lots usually costs more. It leaves out the deposit and auctions that don't sell. \"Pay up to\" spends the craft's whole profit: pay that and you break even.",
      C_GOLD .. "~|r before a profit: a material's price is a guess (none listed now, or last seen over 2 days ago). The materials are named beside it. " .. C_GOLD .. "?|r on a recipe: a material has no guild price at all.",
      C_GOLD .. "Never seen:|r sales. The game doesn't tell addons what sold (except your own auctions), so \"steady\" means listed most days, not sold most days.",
      C_GOLD .. "Estimated sales:|r off by default; switch on \"Watch prices at the auction house\" in Settings. Then, while the auction house is open, the addon searches up to 15 commodities you craft with, make or want every few minutes, waiting while you search, post or buy. Units gone from the cheap end between two searches were probably bought (cancels and quick relists can fool it).",
      C_DIM .. "Every figure, and what can make it wrong, is on the website's \"How sure are these numbers?\" page.|r",
    }),
    section("Who answers a price check", {
      "Many players have the addon; only one replies.",
      "1. Someone types ? and an item. Everyone with Market Ledger in that channel sees it.",
      "2. Each of them sends a hidden addon message (players never see these): a " .. C_GOLD .. "bid|r saying how many days old their price for that item is.",
      "3. Everyone waits about a second, collecting the bids, then applies the same rule: the " .. C_GOLD .. "freshest price wins|r, and a tie goes to the name first in alphabetical order.",
      "4. Because everyone sees the same bids and uses the same rule, they all agree on one winner. The winner posts the reply and sends a hidden \"answered\" note so anyone who was late stays quiet.",
      C_DIM .. "With the app, everyone has the same guild prices, so most ties are settled by name. Without it, whoever scanned most recently answers.|r",
    }),
    section("Camping", {
      "The " .. C_GOLD .. "Camp|r tab plans a campsite for a party you save there: which camp objects to bring, who places each (one per player), and what to buy for that many camps. " .. C_GOLD .. "/ledger camp|r opens it.",
      "It leaves out an object when the party's classes already give that buff (a paladin's blessings, a priest's Fortitude, a mage's Intellect, a druid's Mark, a shaman's Strength of Earth), and fits the rest to the campfire: 3 places on a Basic, 5 on a Journeyman, 10 on an Expert.",
      "Click a class or role to step through them (right-click steps back). " .. C_GOLD .. "Add all to buy list|r puts everything on the Buy list tab to buy at the auction house.",
    }),
    section("Website and app", {
      "Price history, market trends, the best deals, and what each of your characters can craft or gather for profit are on the website (the address is at the bottom of this tab).",
      "The Market Ledger app (Mac and Windows) is on the site's \"Get Market Ledger\" page. It installs and updates this addon, shares your scans, and brings back everyone's prices.",
      "If you use WowUp or CurseForge, set Market Ledger to " .. C_GOLD .. "Ignored|r there. The app keeps the addon up to date.",
    }),
  }, "\n\n\n")
end

-- For the files loaded after this one (and, at call time, before it).
ns.HelpText = HelpText
