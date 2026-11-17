-- Market Ledger: prices from the guild feed and Auctionator, and each item's price story.
local _, ns = ...
local floor, format = math.floor, string.format
local ADDON, Money, C_DIM, C_OK = ns.ADDON, ns.Money, ns.C_DIM, ns.C_OK

-- ===========================================================================
-- Prices (Auctionator)
-- ===========================================================================

local function Atr() return Auctionator and Auctionator.API and Auctionator.API.v1 end

local function Call(fn, ...)
  if not fn then return nil end
  local ok, v = pcall(fn, ADDON, ...)
  if ok then return v end
end

-- Days since 2020-01-01, the numbering Auctionator and the feed use.
local DAY0 = time({ year = 2020, month = 1, day = 1, hour = 0 })
local function DayNumber() return floor((time() - DAY0) / 86400) end

-- The guild feed for our realm (Data/Feed.lua, written by the Market Ledger app).
local function FeedRealm()
  local f = MARKETLEDGER_FEED
  if type(f) ~= "table" or type(f.realms) ~= "table" then return nil end
  local realm = Auctionator and Auctionator.State and Auctionator.State.CurrentRealm
  if realm and f.realms[realm] then return f.realms[realm] end
  for _, r in pairs(f.realms) do return r end
end

local function FeedKey(link)
  if not link then return nil end
  if Auctionator and Auctionator.Utilities then
    local ok, k = pcall(Auctionator.Utilities.BasicDBKeyFromLink, link)
    if ok and k then return k end
  end
  return link:match("item:(%d+)")
end

-- When a feed row's price was seen (epoch seconds, or nil) and what it is: "f" full scan, "p" partial
-- scan, "d" a day's low, "n" not listed (seen then, gone from a later full scan). Feeds from before
-- these fields have neither.
local function FeedSeen(e)
  local f = MARKETLEDGER_FEED
  if type(e) ~= "table" then return nil end
  local at = type(e[6]) == "number" and type(f) == "table" and type(f.generated) == "number" and f.generated - e[6] * 60 or nil
  local basis = type(e[7]) == "string" and e[7] or nil
  return at, basis
end

-- From the feed: price, days old, usual price (7-day median), units listed, how many sources saw
-- it, when it was seen and its basis (FeedSeen).
local function FeedInfo(link)
  local realm = FeedRealm()
  if not realm then return nil end
  local key
  if Auctionator and Auctionator.Utilities then
    local ok, k = pcall(Auctionator.Utilities.BasicDBKeyFromLink, link)
    if ok then key = k end
  end
  local e = (key and realm[key]) or realm[link:match("|Hitem:(%d+)") or ""]
  if type(e) ~= "table" or not e[1] then return nil end
  local at, basis = FeedSeen(e)
  return e[1], e[4] and (DayNumber() - e[4]) or nil, e[2], e[3], e[5], at, basis
end

-- This player's own newest scan that saw the item (MARKETLEDGER_DB.scans, Record.lua; kept 3 days):
-- its cheapest price, units, when it was seen (a full scan: when it finished) and "f" or "p".
local function OwnScan(key)
  local scans = key and ns.db and ns.db.scans
  if type(scans) ~= "table" then return nil end
  local realm = Auctionator and Auctionator.State and Auctionator.State.CurrentRealm
  for i = #scans, 1, -1 do
    local s = scans[i]
    if type(s) == "table" and type(s.p) == "table" and s.p[key] and (not realm or not s.realm or s.realm == realm) then
      return s.p[key], type(s.a) == "table" and s.a[key] or nil, (s.full and s.done) or s.t, s.full and "f" or "p"
    end
  end
end

-- From this player's own Auctionator scans: price, days old, usual price (7-day median), listed.
local function LocalInfo(link)
  local api = Atr()
  if not api then return nil end
  local price = Call(api.GetAuctionPriceByItemLink, link)
  local age = Call(api.GetAuctionAgeByItemLink, link)
  local mean, avail
  local dbm = Auctionator.Database
  local okKey, key = pcall(Auctionator.Utilities.BasicDBKeyFromLink, link)
  if okKey and key and dbm then
    -- Newest day first. (Not dbm:GetMeanPrice: it skips days that had a single scan.)
    local ok, hist = pcall(dbm.GetPriceHistory, dbm, key)
    if ok and type(hist) == "table" and hist[1] then
      avail = hist[1].available
      -- The median daily low of the last 7 days, as the website's "usual" price.
      local newest, lows = tonumber(hist[1].rawDay), {}
      for _, h in ipairs(hist) do
        local day = tonumber(h.rawDay)
        if newest and day and day > newest - 7 and h.minSeen then lows[#lows + 1] = h.minSeen end
      end
      table.sort(lows)
      local n = #lows
      if n > 0 then mean = n % 2 == 1 and lows[(n + 1) / 2] or (lows[n / 2] + lows[n / 2 + 1]) / 2 end
    end
  end
  return price, age, mean, avail
end

-- The fresher of the guild feed and our own scans (the feed wins ties: it's everyone's consensus).
-- Returns price, age (days), mean, listed, a note on where it came from, when the price was seen
-- (epoch seconds, nil if unknown) and its basis (FeedSeen's letters). Our own scan from this
-- session or the last few days wins when it's newer than what the guild feed has.
local function PriceInfo(link)
  local fp, fage, fmean, favail, fn, fat, fbasis = FeedInfo(link)
  local key = FeedKey(link)
  local op, oavail, oat, obasis = OwnScan(key)
  if op and oat and (not fp or not fat or oat > fat) and (not fage or fage >= floor((time() - oat) / 86400)) then
    local _, _, lmean = LocalInfo(link)
    return op, DayNumber() - floor((oat - DAY0) / 86400), fmean or lmean, oavail, "my scan", oat, obasis
  end
  local lp, lage, lmean, lavail = LocalInfo(link)
  if fp and (not lp or (fage or 99) <= (lage or 99)) then
    return fp, fage, fmean, favail, (fn and fn > 1) and format("%d scanners", fn) or "guild data", fat, fbasis
  end
  return lp, lage, lmean, lavail, lp and "my scan" or nil
end

local function AgeText(age)
  if age == nil then return "no recent scan" end
  if age == 0 then return "scanned today" end
  if age == 1 then return "scanned yesterday" end
  return format("scanned %dd ago", age)
end

-- How old a price is, coloured: white while fresh, yellow when it's getting old, grey when stale.
-- The one place these thresholds live (craft inputs older than AGE_STALE count as stale too).
local AGE_FRESH = 6 * 3600     -- under 6 hours: fresh
local AGE_STALE = 48 * 3600    -- 48 hours and over: stale
local C_WHITE = "|cffffffff"

local function Ago(at)
  local s = time() - at
  if s < 120 then return "just now" end
  if s < 3600 then return floor(s / 60) .. "m ago" end
  if s < AGE_STALE then return floor(s / 3600) .. "h ago" end
  return floor(s / 86400) .. "d ago"
end

local function AgeColor(at)
  local s = time() - at
  if s < AGE_FRESH then return C_WHITE end
  if s < AGE_STALE then return C_OK end
  return C_DIM
end

local function IsStale(at) return at ~= nil and time() - at >= AGE_STALE end

-- "3h ago", coloured by age; "" when the time isn't known.
local function AgeTag(at)
  if not at then return "" end
  return AgeColor(at) .. Ago(at) .. "|r"
end

-- What a price is and how old: "full scan 2h ago", "partial scan 5m ago", "day low 1d ago",
-- "not listed (last seen 3d ago)". Coloured by age unless plain (chat can't carry colours).
-- Without a time (an older feed, or Auctionator's own figures) it falls back to the day.
local BASIS_TEXT = { f = "full scan", p = "partial scan", d = "day low" }
local function BasisText(basis, at, days, plain)
  if not at then return AgeText(days) end
  local ago = plain and Ago(at) or AgeTag(at)
  if basis == "n" then return "not listed (last seen " .. ago .. ")" end
  local what = BASIS_TEXT[basis]
  return what and (what .. " " .. ago) or ("seen " .. ago)
end

-- The age tag of an item's guild price, by item id or key ("" when the feed doesn't say).
local function ItemAge(id)
  local realm = id and FeedRealm()
  local at = realm and FeedSeen(realm[tostring(id)])
  return at and AgeTag(at) or ""
end

-- A part of the feed for our realm (crafts, moves).
local function FeedPart(name)
  local f = MARKETLEDGER_FEED
  local t = type(f) == "table" and f[name]
  if type(t) ~= "table" then return nil end
  local realm = Auctionator and Auctionator.State and Auctionator.State.CurrentRealm
  if realm and t[realm] then return t[realm] end
  for _, r in pairs(t) do return r end
end

local function FeedAge()
  local f = MARKETLEDGER_FEED
  if type(f) ~= "table" or not f.generated then return "never" end
  local m = floor((time() - f.generated) / 60)
  if m < 2 then return "just now" end
  if m < 120 then return m .. " minutes ago" end
  if m < 48 * 60 then return floor(m / 60) .. " hours ago" end
  return floor(m / 1440) .. " days ago"
end

local function SplitNums(s, n)
  local out, i = {}, 0
  for v in (tostring(s or "") .. ","):gmatch("([^,]*),") do
    i = i + 1
    out[i] = tonumber(v)
  end
  return out, i
end

-- 6:00 -> "6am"; hours are local.
local function HourText(h)
  h = h % 24
  if h == 0 then return "midnight" end
  if h == 12 then return "noon" end
  return h < 12 and (h .. "am") or ((h - 12) .. "pm")
end

-- How far local time is ahead of UTC, in whole hours.
local function UtcOffsetHours()
  local now = time()
  local u = date("!*t", now)
  u.isdst = date("*t", now).isdst
  return floor((now - time(u)) / 3600 + 0.5)
end

-- Everything we know about an item's recent price: the 14 daily lows, the usual price, today
-- against it, and when in the day it's cheapest. nil when there's too little history.
local function PriceStory(link, now)
  local key = FeedKey(link)
  local hist = key and FeedPart("hist")
  local raw = hist and hist[key]
  if not raw then return nil end
  local values = SplitNums(raw)
  local lo, hi, count = nil, nil, 0
  for i = 1, 14 do
    local v = values[i]
    if v then count = count + 1; lo = lo and math.min(lo, v) or v; hi = hi and math.max(hi, v) or v end
  end
  if count < 3 then return nil end
  local feedNow, _, usual, _, _, at, basis = PriceInfo(link)
  if not usual then
    local recent = {}
    for i = 8, 14 do if values[i] then recent[#recent + 1] = values[i] end end
    table.sort(recent)
    usual = recent[floor((#recent + 1) / 2)]
  end
  local st = { values = values, lo = lo, hi = hi, usual = usual, now = now or feedNow or values[14] }
  if not now and feedNow then st.at, st.basis = at, basis end -- when the "now" price was seen
  if st.now and usual and usual > 0 then
    local d = st.now / usual - 1
    if d >= 0.15 then st.verdict, st.color = format("High: %d%% over the 7-day usual %s. Wait if you can.", floor(d * 100 + 0.5), Money(usual)), { 1, 0.38, 0.38 }
    elseif d <= -0.15 then st.verdict, st.color = format("Cheap: %d%% under the 7-day usual %s.", floor(-d * 100 + 0.5), Money(usual)), { 0.25, 1, 0.25 }
    else st.verdict, st.color = format("About the 7-day usual (%s).", Money(usual)), { 1, 1, 1 } end
  end
  -- When in the day it's cheapest, once the guild's scans cover enough hours.
  local tod = FeedPart("tod")
  local blocks = tod and tod[key] and SplitNums(tod[key])
  if blocks then
    local best, worst
    for b = 1, 6 do
      local v = blocks[b]
      if v then
        if not best or v < blocks[best] then best = b end
        if not worst or v > blocks[worst] then worst = b end
      end
    end
    if best and worst and blocks[worst] - blocks[best] >= 5 then
      local off = UtcOffsetHours()
      local function span(b) local h = (b - 1) * 4 + off; return HourText(h) .. "-" .. HourText(h + 4) end
      st.tod = format("Cheapest %s (%+d%%), dearest %s (%+d%%)", span(best), blocks[best], span(worst), blocks[worst])
    end
  end
  return st
end

-- For the files loaded after this one (and, at call time, before it).
ns.AgeText, ns.Atr, ns.DayNumber, ns.FeedAge = AgeText, Atr, DayNumber, FeedAge
ns.FeedPart, ns.FeedRealm, ns.PriceInfo, ns.PriceStory = FeedPart, FeedRealm, PriceInfo, PriceStory
ns.AgeTag, ns.BasisText, ns.FeedSeen, ns.IsStale, ns.ItemAge = AgeTag, BasisText, FeedSeen, IsStale, ItemAge
