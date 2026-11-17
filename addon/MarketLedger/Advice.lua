-- Market Ledger: making money: recipe verdicts, pattern tooltips, the Money tab's moves.
local _, ns = ...
local floor, format = math.floor, string.format
local C_BAD, C_DIM, C_GOLD, C_GOOD, C_OK = ns.C_BAD, ns.C_DIM, ns.C_GOLD, ns.C_GOOD, ns.C_OK
local ItemName, Money, FeedAge, FeedPart = ns.ItemName, ns.Money, ns.FeedAge, ns.FeedPart
local FeedRealm, ItemAge, FeedSeen, IsStale, AgeTag = ns.FeedRealm, ns.ItemAge, ns.FeedSeen, ns.IsStale, ns.AgeTag
local GetItemInfoCompat, Print = ns.GetItemInfoCompat, ns.Print

-- ===========================================================================
-- Making money: Market Ledger's advice, from the guild feed. The server works
-- out every recipe's profit and the best moves from everyone's scans; this
-- shows them in the profession window and on the guide's "Make money" page.
-- ===========================================================================

local FROM_TEXT = { a = "AH now", u = "AH usual", v = "vendor" }
local AH_CUT = 0.05        -- the auction house keeps 5% of a sale
local VOLUME_CRAFTS = 20   -- a market this many crafts deep is a volume play, not a thin margin

-- One recipe's figures, by the item it makes.
local function CraftInfo(itemID)
  local crafts = FeedPart("crafts")
  local e = crafts and itemID and crafts[itemID]
  if type(e) ~= "table" then return nil end
  local c = { profit = e[1], cost = e[2], sell = e[3], qty = (e[4] or 100) / 100, supply = e[5], flags = e[6] or 0,
    vendor = e[7], profession = e[8], mats = {} }
  c.steady = c.flags % 2 == 1
  c.listed = floor(c.flags / 2) % 2 == 1
  c.cooldown = floor(c.flags / 4) % 2 == 1
  for id, qty, unit, from in tostring(e[9] or ""):gmatch("(%d+):([%d.]+):(%d*):(%a?)") do
    c.mats[#c.mats + 1] = { id = tonumber(id), qty = tonumber(qty), unit = tonumber(unit), from = from }
  end
  -- Materials whose price is a guess: none listed now (priced at the usual price), or priced from
  -- an auction house sighting old enough to be stale (Prices.lua's AGE_STALE). Such a craft's
  -- profit shows with a "~", and the materials are named.
  local realm = FeedRealm()
  c.unsure = {}
  for _, m in ipairs(c.mats) do
    local at = realm and FeedSeen(realm[tostring(m.id)])
    if m.from == "u" then
      m.unsure = "none listed"
    elseif m.from == "a" and IsStale(at) then
      m.unsure = "seen " .. AgeTag(at)
    end
    if m.unsure then c.unsure[#c.unsure + 1] = m end
  end
  c.approx = #c.unsure > 0
  return c
end

-- A recipe some material has no guild price for (MARKETLEDGER_FEED.unpriced): the materials cost
-- so far, what it sells for, and the materials with no price.
local function UnpricedInfo(itemID)
  local t = FeedPart("unpriced")
  local e = t and itemID and t[itemID]
  if type(e) ~= "table" then return nil end
  local u = { cost = e[1], sell = e[2], profession = e[3], missing = {} }
  for id in tostring(e[4] or ""):gmatch("%d+") do u.missing[#u.missing + 1] = tonumber(id) end
  return u
end

local function Signed(c)
  if not c then return "?" end
  return c >= 0 and ("+" .. Money(c)) or ("-" .. Money(-c))
end

-- A craft's profit, "~" first when it rests on a material price that's a guess (CraftInfo's unsure).
local function Profit(c)
  if not c then return "?" end
  return (c.approx and "~" or "") .. Signed(c.profit)
end

-- "Rough: Copper Bar (none listed), Coal (seen 3d ago)": the materials behind a "~"; nil if none.
local function UnsureText(c)
  if not c or not c.approx then return nil end
  local parts = {}
  for _, m in ipairs(c.unsure) do parts[#parts + 1] = ItemName(m.id) .. " " .. C_DIM .. "(" .. m.unsure .. C_DIM .. ")|r" end
  return C_OK .. "~ Rough:|r " .. table.concat(parts, ", ")
end

-- "No guild price for Coal, Iron Bar": what an unpriced recipe is missing.
local function MissingText(u)
  local names = {}
  for _, id in ipairs(u.missing) do names[#names + 1] = ItemName(id) end
  if #names == 0 then return "No guild price for what it makes yet." end
  return "No guild price for " .. table.concat(names, ", ") .. (u.sell and "" or ", or for what it makes") .. "."
end

-- The advice for one recipe: a coloured headline and a reason.
local function Verdict(c)
  if not c then return C_DIM .. "No guild price yet|r", "Nobody's scan has priced what this makes and all its materials. Scan the auction house to fill it in." end
  local margin = c.cost and c.cost > 0 and c.profit and c.profit / c.cost or 0
  if c.cooldown then
    if (c.profit or 0) > 0 then return C_GOOD .. "Make it every cooldown|r", "Worth " .. Profit(c) .. " a craft." end
    return C_BAD .. "Not worth the cooldown|r", "Loses " .. Money(-(c.profit or 0)) .. " a craft at today's prices." end
  if (c.profit or 0) > 0 and margin >= 0.1 then
    if c.steady then return C_GOOD .. "Make it and sell it|r", "Profit " .. Profit(c) .. " a craft, and it sells every day." end
    return C_OK .. "Profitable, but slow|r", "Profit " .. Profit(c) .. " a craft, but it isn't listed most days: make a few, not a stack."
  end
  if c.vendor and c.cost and c.vendor > c.cost then
    return C_OK .. "Make it for a vendor|r", "A vendor pays " .. Money(c.vendor) .. " for it; the materials cost " .. Money(c.cost) .. "."
  end
  if (c.profit or 0) > 0 then
    -- A deep, steady market (at least VOLUME_CRAFTS crafts' worth usually up): small profits add
    -- up when you sell in bulk, as long as yours is the cheapest listing when buyers come.
    if c.steady and (c.supply or 0) >= VOLUME_CRAFTS * c.qty then
      local under = c.profit - c.qty * (1 - AH_CUT) -- after a 1c-per-unit undercut
      return C_OK .. "Volume play|r", format("Only %s a craft, but ~%d are usually up and it sells every day. It pays in bulk: make a lot, keep yours the cheapest listing, and relist what comes back. %s",
        Profit(c), c.supply, under > 0 and ("A 1c undercut still leaves " .. Signed(floor(under)) .. " a craft.") or "Undercutting by even 1c makes it a loss.")
    end
    return C_OK .. "Thin margin|r", "Only " .. Profit(c) .. " a craft: undercutting wipes it out."
  end
  return C_BAD .. "Don't craft it to sell|r", "Loses " .. Money(-(c.profit or 0)) .. " a craft. Its materials are worth more sold as they are."
end

-- Recipe items (patterns, plans, formulas): a few lines on their tooltip saying what the recipe
-- makes, what each craft earns at guild prices, and how many crafts pay for the recipe.
local function PatternLines(tooltip, itemID)
  local moves = FeedPart("moves")
  local p = moves and moves.patterns and itemID and moves.patterns[itemID]
  if type(p) ~= "table" then return end
  local c = CraftInfo(p[1])
  if not c or not c.profit then return end
  tooltip:AddLine(" ")
  tooltip:AddLine("Market Ledger: teaches " .. ItemName(p[1]), 1, 0.82, 0)
  if c.profit <= 0 then
    tooltip:AddLine("  Loses " .. Money(-c.profit) .. " a craft at today's prices", 1, 0.38, 0.38)
    return
  end
  local sells = c.cooldown and "one craft per cooldown" or c.steady and "and it sells every day" or "but it doesn't sell every day"
  tooltip:AddLine("  " .. Profit(c) .. " profit a craft, " .. sells, c.steady and 0.25 or 1, c.steady and 1 or 0.82, c.steady and 0.25 or 0)
  local cost, where = p[2], "on the AH"
  if p[3] and (not cost or p[3] < cost) then cost, where = p[3], "from a vendor" end
  if cost and cost > 0 then
    local n = math.max(1, math.ceil(cost / c.profit))
    tooltip:AddLine(format("  Pays for itself in %d %s (%s %s)", n, c.cooldown and (n == 1 and "cooldown" or "cooldowns") or (n == 1 and "craft" or "crafts"), Money(cost), where), 0.8, 0.8, 0.8)
  end
  tooltip:Show()
end

-- " · 3h ago" after a guild price, coloured by age ("" when the feed doesn't say when it was seen).
local function Age(id)
  local t = ItemAge(id)
  return t ~= "" and (" · " .. t) or ""
end

local function SourceLine()
  return C_DIM .. "Market Ledger guild prices, updated " .. FeedAge() .. ". Profit is the usual sale price less the 5% AH cut, minus materials at today's prices.|r"
end

-- The Money tab: concrete moves for the character you're on, as rows. An item row has its item
-- id (click to search for it at the auction house, right-click to put it on the buy list) and,
-- for crafting materials, the most worth paying. Returns the rows and the crafting materials' ids.
local function MoneyLines()
  local lines, craftIds = {}, {}
  local function head(t, sub) lines[#lines + 1] = { text = C_GOLD .. t .. "|r" .. (sub and (" " .. C_DIM .. sub .. "|r") or ""), head = true } end
  local function note(t) lines[#lines + 1] = { text = C_DIM .. t .. "|r" } end
  local function item(t, id, limit) lines[#lines + 1] = { text = t, id = id, limit = limit } end
  local realm = FeedRealm()
  if type(MARKETLEDGER_FEED) ~= "table" or not FeedPart("crafts") or not realm then
    lines[#lines + 1] = { text = C_OK .. "No guild advice yet.|r" }
    note("The Market Ledger app downloads it with the guild's prices. Install the app, then /reload.")
    return lines, craftIds
  end

  -- 0. What the website says this character should do (MARKETLEDGER_FEED.advice, by character).
  local adviceAll = FeedPart("advice")
  local adv = adviceAll and ns.charKey and adviceAll[ns.charKey]
  -- The best move: the one thing to do now, with time, how often, and the rules for buying and selling.
  local b = type(adv) == "table" and type(adv.best) == "table" and adv.best
  -- "22:00, 23:00 UTC" in a rule, as this computer's local time.
  local function LocalHours(t)
    local now = time()
    local offset = floor((time(date("*t", now)) - time(date("!*t", now))) / 3600 + 0.5)
    return (t:gsub("(%d%d):00 UTC", function(h) return format("%02d:00", (tonumber(h) + offset) % 24) end):gsub("UTC", "your time"))
  end
  if b then
    local id, crafts, units, mBuy, mCraft, mPost, perHour, batchProfit, often, buy, sell, kind =
      b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12]
    head("Best move right now", "(" .. (ns.me or "this character") .. ")")
    item(format("%s %s: make %d craft%s (%s), %s%s|r for the batch", kind == "r" and (C_OK .. "Restock|r") or (C_GOLD .. "Make|r"),
      id and ItemName(id) or "?", crafts or 1, (crafts or 1) == 1 and "" or "s",
      units and BreakUpLargeNumbers and BreakUpLargeNumbers(units) or tostring(units or "?"), C_GOOD, Money(batchProfit or 0)), id)
    note(format("    About %d min (buy %d, craft %d, post %d): %s%s|r an hour.", (mBuy or 0) + (mCraft or 0) + (mPost or 0), mBuy or 0, mCraft or 0, mPost or 0, C_GOOD, Money(perHour or 0)))
    local rough = UnsureText(id and CraftInfo(id))
    if rough then lines[#lines + 1] = { text = "    " .. rough } end
    if often and often ~= "" then note("    " .. often) end
    for _, r in ipairs(type(buy) == "table" and buy or {}) do lines[#lines + 1] = { text = "    " .. C_GOLD .. "•|r " .. r } end
    for _, r in ipairs(type(sell) == "table" and sell or {}) do lines[#lines + 1] = { text = "    " .. C_GOLD .. "•|r " .. LocalHours(r) } end
  end

  if type(adv) == "table" and #adv > 0 then
    head(b and "Everything else" or "What to do", "(" .. (ns.me or "this character") .. ", from the guild's market)")
    local CONF = { p = C_GOOD .. "proven|r", d = "|cff8fd3ffdaily|r", s = C_OK .. "steady|r", u = C_DIM .. "unproven|r" }
    for _, a in ipairs(adv) do
      local kind, id, sells, perCraft, crafts, units, conf, why, how = a[1], a[2], a[3], a[4], a[5], a[6], a[7], a[8], a[9]
      if not (b and id == b[1] and (kind == "c" or kind == "r")) then
      local name = id and ItemName(id) or "?"
      local tag = CONF[conf] and (" " .. C_DIM .. "[|r" .. CONF[conf] .. C_DIM .. "]|r") or ""
      if kind == "c" or kind == "r" then
        local c = id and CraftInfo(id)
        item(format("%s%s|r %s: make %d craft%s (%s), sell at %s, %s%s%s|r a craft%s", kind == "r" and C_OK or C_GOLD, kind == "r" and "Restock" or "Make",
          name, crafts or 1, (crafts or 1) == 1 and "" or "s", units and BreakUpLargeNumbers and BreakUpLargeNumbers(units) or tostring(units or "?"), Money(sells), C_GOOD,
          c and c.approx and "~" or "", Signed(perCraft), tag), id)
        if how and how ~= "" then note("    " .. how) end
        local rough = UnsureText(c)
        if rough then lines[#lines + 1] = { text = "    " .. rough } end
      elseif kind == "a" then
        item(format("%sAvoid|r %s: %s", C_BAD, name, why or ""), id)
      else
        local label = ({ l = "Learn", s = "Level up", g = "Gather" })[kind] or "Do"
        item(format("%s%s|r %s%s", C_GOLD, label, name, tag), id)
        if why and why ~= "" then note("    " .. why) end
      end
      end
    end
    note("Details and more on the website: your character's page.")
  end

  -- 1. Crafts this character knows, best first (the website's list above replaces this when it's there).
  local showKnown = not (type(adv) == "table" and #adv > 0)
  if showKnown then head("Craft and sell", "(recipes you know)") end
  local known, seen = {}, {}
  for _, prof in pairs(ns.db.chars[ns.charKey] or {}) do
    for _, r in ipairs(prof.recipes or {}) do
      local c = r.out and not seen[r.out] and CraftInfo(r.out)
      seen[r.out or 0] = true
      if c and not c.cooldown and (c.profit or 0) > 0 and c.cost and c.profit / math.max(c.cost, 1) >= 0.1 then known[#known + 1] = { item = r.out, c = c } end
    end
  end
  table.sort(known, function(a, b)
    if a.c.steady ~= b.c.steady then return a.c.steady end
    return a.c.profit > b.c.profit
  end)
  if showKnown and #known == 0 then note("Nothing you know is profitable right now (open your profession windows so we know your recipes).") end
  for i = 1, showKnown and math.min(5, #known) or 0 do
    local k = known[i]
    item(format("%s: %s%s|r a craft%s", ItemName(k.item), C_GOOD, Profit(k.c),
      k.c.steady and format(", ~%d usually up", k.c.supply or 0) or C_DIM .. ", sells slowly: make a few|r"), k.item)
    local rough = UnsureText(k.c)
    if rough then lines[#lines + 1] = { text = "    " .. rough } end
  end

  -- 2. Materials for this character's steady, profitable crafts, with the most worth paying:
  -- today's price plus the craft's whole profit spread over that material.
  local mats = {}
  for _, k in ipairs(known) do
    if k.c.steady then
      for _, m in ipairs(k.c.mats) do
        if m.from ~= "v" and m.unit and m.qty and m.qty > 0 then
          local limit = m.unit + floor(k.c.profit / m.qty)
          local x = mats[m.id]
          if not x or k.c.profit > x.profit then mats[m.id] = { id = m.id, limit = limit, profit = k.c.profit, for_ = k.item } end
        end
      end
    end
  end
  local list = {}
  for _, x in pairs(mats) do list[#list + 1] = x end
  table.sort(list, function(a, b) return a.profit > b.profit end)
  if #list > 0 then
    lines[#lines + 1] = { text = "" }
    head("Buy for your crafts", "(green: at or under its usual price)")
    for i = 1, math.min(8, #list) do
      local x = list[i]
      local e = realm[tostring(x.id)]
      local now, usual = e and e[1], e and e[2]
      local good = now and usual and now <= usual
      item(format("%s: %s%s|r now%s, pay up to %s %s", ItemName(x.id), good and C_GOOD or "", now and Money(now) or "?",
        Age(x.id), Money(x.limit), C_DIM .. "(for " .. ItemName(x.for_):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") .. ")|r"), x.id, x.limit)
      craftIds[#craftIds + 1] = x.id
    end
  end

  -- 3. This character's auctions that someone has undercut.
  local snaps = ns.db.auctions and ns.db.auctions[ns.charKey]
  local last = snaps and snaps[#snaps]
  if last and last.list then
    local mine = {}
    for _, a in ipairs(last.list) do
      if a.s ~= 1 and a.b and a.k then
        local e = realm[a.k]
        if type(e) == "table" and e[1] and e[1] < a.b and (not mine[a.k] or a.b < mine[a.k].b) then mine[a.k] = { b = a.b, low = e[1] } end
      end
    end
    local under = {}
    for k, v in pairs(mine) do under[#under + 1] = { k = k, b = v.b, low = v.low } end
    if #under > 0 then
      lines[#lines + 1] = { text = "" }
      head("You've been undercut")
      for i = 1, math.min(4, #under) do
        local x = under[i]
        local id = tonumber(x.k)
        local c = id and CraftInfo(id)
        local floorPrice = c and c.cost and c.qty > 0 and floor(c.cost / c.qty / 0.95 + 0.5)
        local advice = floorPrice and (x.low > floorPrice and format("relist at %s (still above your %s cost)", Money(x.low), Money(floorPrice))
          or format("hold: %s is under your %s cost", Money(x.low), Money(floorPrice))) or format("cheapest is now %s", Money(x.low))
        item(format("%s: yours %s, %s%s", id and ItemName(id) or x.k, Money(x.b), advice, Age(x.k)), id)
      end
    end
  end

  local moves = FeedPart("moves") or {}
  -- 4. Buy and sell to a vendor.
  if moves.flips and #moves.flips > 0 then
    lines[#lines + 1] = { text = "" }
    head("Buy it, sell it to a vendor")
    for i = 1, math.min(5, #moves.flips) do
      local f = moves.flips[i]
      item(format("%s listed at %s%s, a vendor pays %s (%s each)", ItemName(f[1]), Money(f[2]), Age(f[1]), Money(f[3]), C_GOOD .. Signed(f[3] - f[2]) .. "|r"), f[1], f[3] - 1)
    end
  end
  -- 5. Crafts a vendor pays more for than their materials cost.
  if moves.craftVendor and #moves.craftVendor > 0 then
    lines[#lines + 1] = { text = "" }
    head("Craft it for a vendor")
    for i = 1, math.min(3, #moves.craftVendor) do
      local c = moves.craftVendor[i]
      item(format("%s (%s): materials %s, a vendor pays %s", ItemName(c[1]), c[4] or "?", Money(c[2]), Money(c[3])), c[1])
    end
  end
  -- 6. Listed well under the usual price, in markets that sell.
  if moves.deals and #moves.deals > 0 then
    local shown = 0
    for _, d in ipairs(moves.deals) do
      if shown >= 6 then break end
      if (d[4] or 0) >= 3 then
        if shown == 0 then lines[#lines + 1] = { text = "" }; head("Bargains to buy and relist") end
        shown = shown + 1
        item(format("%s at %s%s, usually %s (%d%% off, ~%d up)", ItemName(d[1]), C_GOOD .. Money(d[2]) .. "|r", Age(d[1]), Money(d[3]),
          floor((1 - d[2] / d[3]) * 100 + 0.5), d[4]), d[1])
      end
    end
  end
  lines[#lines + 1] = { text = "" }
  lines[#lines + 1] = { text = SourceLine() }
  return lines, craftIds
end

-- ===========================================================================
-- Drain alerts: a market this character can make for that the guild's newest
-- full scan found nearly empty and dear (MARKETLEDGER_FEED.advice[char].drains,
-- the website's restock advice). They refill within hours, so each is announced
-- once, in chat and as a raid-warning-style toast, when the addon loads.
-- ===========================================================================

local DRAIN_KEEP = 12 * 3600 -- a drain older than this has likely refilled: not announced, and forgotten
local DRAIN_TOASTS = 2       -- toasts at once; the rest are chat lines only

-- Runs fn once the item's name is known (it may not be cached right after login).
local function WithItem(id, fn)
  if GetItemInfoCompat(id) or not (Item and Item.CreateFromItemID) then fn(); return end
  local item = Item:CreateFromItemID(id)
  if item:IsItemEmpty() then fn() else item:ContinueOnItemLoad(fn) end
end

local function Toast(text)
  if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
    RaidNotice_AddMessage(RaidWarningFrame, text, ChatTypeInfo.RAID_WARNING)
  elseif UIErrorsFrame then
    UIErrorsFrame:AddMessage(text, 1, 0.82, 0)
  end
end

-- ns.db.drainsTold: [charKey|item] = when that drain was seen, so a /reload doesn't repeat it and
-- a market that stays drained is announced at most once every DRAIN_KEEP.
local function AnnounceDrains()
  if not ns.db or ns.db.drainAlertOff or not ns.charKey then return end
  local now = time()
  local told = type(ns.db.drainsTold) == "table" and ns.db.drainsTold or {}
  ns.db.drainsTold = told
  for k, seen in pairs(told) do
    if type(seen) ~= "number" or now - seen > DRAIN_KEEP then told[k] = nil end
  end
  local all = FeedPart("advice")
  local adv = all and all[ns.charKey]
  local drains = type(adv) == "table" and type(adv.drains) == "table" and adv.drains
  if not drains then return end
  local toasts = 0
  for _, d in ipairs(drains) do
    local id, price, usual, units, usualUnits, seen = d[1], d[2], d[3], d[4], d[5], d[6]
    local key = id and (ns.charKey .. "|" .. id)
    if key and type(seen) == "number" and now - seen <= DRAIN_KEEP and not told[key] then
      told[key] = seen
      toasts = toasts + 1
      local toast = toasts <= DRAIN_TOASTS
      WithItem(id, function()
        Print(format("%s has nearly sold out: %s up at %s (usually ~%s at %s), seen %s. You can make it: post a few now, a little under the cheapest.",
          ItemName(id), tostring(units or "?"), Money(price), tostring(usualUnits or "?"), Money(usual), AgeTag(seen)))
        if toast then Toast("Market Ledger: " .. ItemName(id) .. " nearly sold out at " .. Money(price) .. " (usually " .. Money(usual) .. ")") end
      end)
    end
  end
end

-- For the files loaded after this one (and, at call time, before it).
ns.AnnounceDrains = AnnounceDrains
ns.CraftInfo, ns.FROM_TEXT, ns.MoneyLines = CraftInfo, FROM_TEXT, MoneyLines
ns.PatternLines, ns.Signed, ns.SourceLine, ns.Verdict = PatternLines, Signed, SourceLine, Verdict
ns.MissingText, ns.Profit, ns.UnpricedInfo, ns.UnsureText = MissingText, Profit, UnpricedInfo, UnsureText
