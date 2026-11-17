-- Market Ledger
--
-- 1. Price checks in chat. Type ? and an item link (shift-click the item) in guild, officer,
--    party or raid chat. Every player with Market Ledger sees it, they agree among themselves
--    (over hidden addon messages) who has the freshest Auctionator price, and only that one
--    answers. N installs, 1 reply.
-- 2. Data for the Market Ledger website: item names and categories, your character's class,
--    level and professions, and the recipes you know (open each profession window once). Saved to
--    MARKETLEDGER_DB; the uploader sends it with Auctionator's scans.
-- 3. Your auction house scans, as they happen: when each one ran, whether it was a full scan that
--    finished, and the cheapest price and number up of each item it saw (MARKETLEDGER_DB.scans).
--    Auctionator only keeps a per-day summary, which can't tell the website what's listed now.
-- 4. Your characters' own auctions (item, quantity, price, time left, sold or not), saved when the
--    auction house reports them (MARKETLEDGER_DB.auctions), for your character page on the website.
-- 5. The price list of each commodity you search: units up at each price and its sellers, so the
--    website can see what sells, what gets posted, and how deep each market is (MARKETLEDGER_DB.ladders).
--    While the auction house is open it also re-searches a short watchlist (Watch.lua) every few
--    minutes, so the website can estimate what sells between two searches.
-- 6. Money advice from the guild's data: a panel beside the profession window (what each recipe makes
--    or loses, and the best things you can make now) and a "Make money" page in /ledger.
-- 7. What merchants sell: each item's price, units per purchase and limited stock, by the merchant's
--    NPC ID, while a merchant window is open (Vendor.lua, MARKETLEDGER_DB.vendors).

-- Every file gets the addon's namespace as `ns`. Shared state that changes after load lives
-- on it: ns.db (MARKETLEDGER_DB), ns.charKey ("Full Name @ Realm") and ns.me (our name as
-- others see it) are set by Events.lua; the rest is noted where it's kept. Locals another
-- file needs are exported at the end of each file and re-localised at the top of the next.

local _, ns = ...

local ADDON = "MarketLedger"
local PREFIX = "MktLedger"      -- addon message prefix (max 16 chars)
local BID_WINDOW = 1.2          -- seconds to collect bids before deciding who answers
local MAX_LINKS = 3             -- items answered per query

local floor, format = math.floor, string.format

local function Print(msg) print("|cffffd100Market Ledger|r: " .. msg) end

local function Money(c)
  if not c then return "?" end
  c = floor(c + 0.5)
  local g, s, cc = floor(c / 10000), floor(c / 100) % 100, c % 100
  if g >= 100 then return format("%dg", g) end
  if g > 0 then return format("%dg %ds", g, s) end
  if s > 0 then return format("%ds %dc", s, cc) end
  return format("%dc", cc)
end

-- Text colours.
local C_GOOD, C_OK, C_BAD, C_GOLD, C_DIM = "|cff40ff40", "|cffffd100", "|cffff6060", "|cffffd100", "|cff9d9d9d"

local GetItemInfoCompat = (C_Item and C_Item.GetItemInfo) or GetItemInfo

local function ItemName(id)
  local name, _, quality = GetItemInfoCompat(id)
  if not name then return "item " .. id end
  local q = ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[quality or 1]
  if q and q.color and q.color.WrapTextInColorCode then return q.color:WrapTextInColorCode(name) end
  if q and type(q.hex) == "string" then return q.hex .. name .. "|r" end
  return name
end

-- A scroll frame on `parent` (top left at x, y; bottom right at r, b from the parent's) and the
-- frame it scrolls, w by h. The tabs and the window's text page each have one.
local function ScrollArea(parent, x, y, r, b, w, h)
  local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
  scroll:SetPoint("TOPLEFT", x, y)
  scroll:SetPoint("BOTTOMRIGHT", r, b)
  local content = CreateFrame("Frame", nil, scroll)
  content:SetSize(w, h)
  scroll:SetScrollChild(content)
  return scroll, content
end

-- For the files loaded after this one (and, at call time, before it).
ns.ADDON, ns.BID_WINDOW, ns.C_BAD, ns.C_DIM, ns.C_GOLD = ADDON, BID_WINDOW, C_BAD, C_DIM, C_GOLD
ns.C_GOOD, ns.C_OK, ns.GetItemInfoCompat, ns.ItemName = C_GOOD, C_OK, GetItemInfoCompat, ItemName
ns.MAX_LINKS, ns.Money, ns.PREFIX, ns.Print = MAX_LINKS, Money, PREFIX, Print
ns.ScrollArea = ScrollArea
