-- Market Ledger: data for the website: recipes, character, items, scans, auctions, price lists.
local _, ns = ...
local GetItemInfoCompat, Print, DayNumber = ns.GetItemInfoCompat, ns.Print, ns.DayNumber
local IsSecret, PlayerName = ns.IsSecret, ns.PlayerName

-- ===========================================================================
-- Website data: recipes, character, item names
-- ===========================================================================

local function IsRegularMat(slot)
  local RT, ST = Enum.CraftingReagentType, Enum.TradeskillSlotDataType
  if slot.reagentType == RT.Modifying and slot.required then return true end
  if slot.reagentType ~= RT.Basic then return false end
  return slot.dataSlotType == ST.Reagent or slot.dataSlotType == ST.ModifiedReagent
end

local function ScanOpenProfession()
  local T = C_TradeSkillUI
  if not T or not T.IsTradeSkillReady() then return end
  if T.IsTradeSkillLinked() or T.IsTradeSkillGuild() then return end
  if T.IsNPCCrafting and T.IsNPCCrafting() then return end
  local prof = T.GetBaseProfessionInfo()
  local profName = prof and (prof.professionName or prof.parentProfessionName)
  if not profName or profName == "" then return end

  local recipes = {}
  for _, recipeID in ipairs(T.GetAllRecipeIDs()) do
    local info = T.GetRecipeInfo(recipeID)
    if info and info.learned and not info.isRecraft and not info.isSalvageRecipe then
      local s = T.GetRecipeSchematic(recipeID, false)
      if s and s.outputItemID then
        local mats, usable = {}, true
        for _, slot in ipairs(s.reagentSlotSchematics or {}) do
          if IsRegularMat(slot) then
            local r = slot.reagents and slot.reagents[1]
            if r and r.itemID then mats[#mats + 1] = { itemID = r.itemID, qty = slot.quantityRequired } else usable = false end
          end
        end
        if usable then
          recipes[#recipes + 1] = { id = recipeID, name = info.name, out = s.outputItemID,
            qmin = s.quantityMin or 1, qmax = s.quantityMax or 1, mats = mats }
        end
      end
    end
  end
  if #recipes == 0 then return end
  ns.db.chars[ns.charKey] = ns.db.chars[ns.charKey] or {}
  ns.db.chars[ns.charKey][profName] = { recipes = recipes, scanned = time() }
end

local scanPending = false
local function QueueScan()
  if scanPending then return end
  scanPending = true
  C_Timer.After(0.5, function() scanPending = false; ScanOpenProfession() end)
end

local function SaveCharacter()
  local _, class = UnitClass("player")
  local _, race = UnitRace("player")
  local profs = {}
  if GetProfessions and GetProfessionInfo then
    local list = { GetProfessions() }
    for i = 1, select("#", GetProfessions()) do
      local idx = list[i]
      if idx then
        local name, _, rank, maxRank, _, _, skillLine = GetProfessionInfo(idx)
        if name then profs[#profs + 1] = { name = name, rank = rank, max = maxRank, id = skillLine } end
      end
    end
  end
  if #profs == 0 and GetNumSkillLines then
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(i)
      if name and not isHeader and maxRank and maxRank > 1 then profs[#profs + 1] = { name = name, rank = rank, max = maxRank } end
    end
  end
  ns.db.characters[ns.charKey] = { name = PlayerName(" "), realm = GetRealmName(), class = class, race = race, level = UnitLevel("player"),
    faction = UnitFactionGroup("player"), professions = profs, updated = time() }
end

local itemQueue, queued, pumping = {}, {}, false

local function SaveItem(id)
  local name, _, quality, ilvl, _, _, _, _, _, icon, sellPrice, classID, subclassID = GetItemInfoCompat(id)
  if name then
    ns.db.items[id] = { n = name, q = quality, l = ilvl, v = sellPrice, c = classID, s = subclassID,
      i = type(icon) == "number" and icon or nil } -- icon file ID, so the website can show it
  end
end

local function QueueItem(id)
  -- Items saved before icons were recorded (no `i`) are fetched again once.
  if type(id) ~= "number" or queued[id] or (ns.db.items[id] and ns.db.items[id].i) then return end
  queued[id] = true
  itemQueue[#itemQueue + 1] = id
end

local function PumpItems()
  for _ = 1, 40 do
    local id = table.remove(itemQueue)
    if not id then break end
    if GetItemInfoCompat(id) then
      SaveItem(id)
    else
      local item = Item:CreateFromItemID(id)
      if not item:IsItemEmpty() then item:ContinueOnItemLoad(function() SaveItem(id) end) end
    end
  end
  if #itemQueue > 0 then C_Timer.After(0.25, PumpItems) else pumping = false end
end

local function CollectItemInfo()
  local atr = Auctionator and Auctionator.Database and Auctionator.Database.db
  if type(atr) == "table" then
    for key in pairs(atr) do
      if type(key) == "string" then QueueItem(tonumber(key) or tonumber(key:match("^g:(%d+)"))) end
    end
  end
  for _, profs in pairs(ns.db.chars) do
    for _, data in pairs(profs) do
      for _, r in ipairs(data.recipes or {}) do
        QueueItem(r.out)
        for _, m in ipairs(r.mats) do QueueItem(m.itemID) end
      end
    end
  end
  if not pumping and #itemQueue > 0 then pumping = true; PumpItems() end
end

-- ===========================================================================
-- Scans: what each auction house scan saw, and when
-- ===========================================================================
--
-- Every price Auctionator takes from browsing the auction house passes through
-- Auctionator.Database:ProcessScan as one batch (item key -> the listings seen). We record each
-- batch: its time, the cheapest price and total units per item, and whether it was a full scan.
-- A batch is full only if it was processed between Auctionator's scan-start and scan-complete
-- events; an abandoned or interrupted scan, or an ordinary search, is partial.

local SCAN_KEEP_SECS = 3 * 86400  -- scans older than this are dropped (the app uploads well before)
local SCAN_KEEP_FULL = 4          -- at most this many full scans
local SCAN_KEEP_ALL = 60          -- and this many scans in all

local hookedDb, scanStartedAt, pendingFull

local function ScanEvents()
  local out = {}
  for _, mod in ipairs({ Auctionator and Auctionator.IncrementalScan, Auctionator and Auctionator.FullScan }) do
    local ev = mod and mod.Events
    if ev and ev.ScanStart then out[#out + 1] = ev end
  end
  return out
end

local function PruneScans()
  local scans, now, full = ns.db.scans, time(), 0
  for i = #scans, 1, -1 do
    local s = scans[i]
    local old = type(s) ~= "table" or not s.t or now - s.t > SCAN_KEEP_SECS
    if not old and s.full then
      full = full + 1
      if full > SCAN_KEEP_FULL then old = true end
    end
    if old then table.remove(scans, i) end
  end
  while #scans > SCAN_KEEP_ALL do table.remove(scans, 1) end
end

local function RecordBatch(info)
  if type(info) ~= "table" then return end
  local p, a, n = {}, {}, 0
  for key, list in pairs(info) do
    if type(key) == "string" and type(list) == "table" and list[1] then
      local low, units = nil, 0
      for _, l in ipairs(list) do
        if type(l.price) == "number" and (low == nil or l.price < low) then low = l.price end
        units = units + (tonumber(l.available) or 0)
      end
      if low then p[key] = low; a[key] = units; n = n + 1 end
    end
  end
  if n == 0 then return end
  local scan = { t = time(), realm = Auctionator.State and Auctionator.State.CurrentRealm, d = DayNumber(), n = n, p = p, a = a }
  if scanStartedAt then
    -- The full scan's results: complete only once Auctionator says so.
    scan.t = scanStartedAt
    pendingFull = scan
    scanStartedAt = nil
  end
  ns.db.scans[#ns.db.scans + 1] = scan
  PruneScans()
end

local scanListener = {}
function scanListener:ReceiveEvent(event)
  for _, ev in ipairs(ScanEvents()) do
    if event == ev.ScanStart then
      scanStartedAt, pendingFull = time(), nil
    elseif event == ev.ScanComplete then
      if pendingFull then pendingFull.full, pendingFull.done = true, time() end
      scanStartedAt, pendingFull = nil, nil
    elseif event == ev.ScanFailed then
      scanStartedAt, pendingFull = nil, nil
    end
  end
end

-- Hook Auctionator once its database exists (it's made when Auctionator loads its saved data).
local function HookScans()
  local adb = Auctionator and Auctionator.Database
  if type(adb) ~= "table" or type(adb.ProcessScan) ~= "function" or hookedDb == adb then return end
  local process = adb.ProcessScan
  adb.ProcessScan = function(self, info, ...)
    -- A new batch cancels one Auctionator is still processing: a full scan that hasn't completed
    -- by now never will, and stays partial.
    pendingFull = nil
    -- Never let our bookkeeping break Auctionator's.
    local ok, err = pcall(RecordBatch, info)
    if not ok then Print("couldn't record a scan: " .. tostring(err)) end
    return process(self, info, ...)
  end
  if not hookedDb and Auctionator.EventBus then
    local names = {}
    for _, ev in ipairs(ScanEvents()) do
      names[#names + 1] = ev.ScanStart; names[#names + 1] = ev.ScanComplete; names[#names + 1] = ev.ScanFailed
    end
    if #names > 0 then Auctionator.EventBus:Register(scanListener, names) end
  end
  hookedDb = adb
end

-- ===========================================================================
-- Your auctions: what each character has up, saved whenever the auction house
-- reports it (MARKETLEDGER_DB.auctions), so the website can show what you've
-- posted and how much of each market is yours.
-- ===========================================================================
--
-- The game reports a character's auctions (OWNED_AUCTIONS_UPDATED) when the Auctions tab or
-- Auctionator's Cancelling tab asks for them. We also ask a few seconds after the auction house
-- opens and after each post, through Auctionator's query queue so we never jump its throttle.
-- Each character keeps its recent snapshots; one identical to the last only moves its time.

local AUCTIONS_KEEP = 12      -- snapshots kept per character
local AUCTIONS_KEEP_SECS = 3 * 86400

ns.ahOpen = false -- the auction house is open (Events.lua keeps it)
local ownedQueryAt = 0

-- Deposits: what each post cost (MARKETLEDGER_DB.deposits, auctionID -> {d = copper, t = time}).
-- The game doesn't report it, so it's the drop in gold that comes with a post: a fall in money and
-- the new auction's AUCTION_HOUSE_AUCTION_CREATED within DEPOSIT_PAIR_SECS of each other, paired in
-- order. A purchase drops gold too, but creates no auction, so its drop goes unpaired (and is
-- dropped on COMMODITY_PURCHASE_SUCCEEDED). The deposit rides along on the auction's next snapshot.
local DEPOSIT_PAIR_SECS = 3
local DEPOSIT_KEEP_SECS = 3 * 86400
local lastMoney
local drops, created = {}, {} -- unpaired { amount, at } and { id, at }, oldest first

local function PairDeposits()
  local now = GetTime()
  while drops[1] and now - drops[1].at > DEPOSIT_PAIR_SECS * 2 do table.remove(drops, 1) end
  while created[1] and now - created[1].at > DEPOSIT_PAIR_SECS * 2 do table.remove(created, 1) end
  while drops[1] and created[1] do
    local d, c = drops[1], created[1]
    if math.abs(d.at - c.at) <= DEPOSIT_PAIR_SECS then
      ns.db.deposits[c.id] = { d = d.amount, t = time() }
      table.remove(drops, 1); table.remove(created, 1)
    elseif d.at < c.at then table.remove(drops, 1)
    else table.remove(created, 1) end
  end
end

local function OnMoney()
  local m = GetMoney()
  if ns.ahOpen and lastMoney and m < lastMoney then
    drops[#drops + 1] = { amount = lastMoney - m, at = GetTime() }
    PairDeposits()
  end
  lastMoney = m
end

local function OnAuctionCreated(auctionID)
  if type(auctionID) ~= "number" then return end
  created[#created + 1] = { id = auctionID, at = GetTime() }
  PairDeposits()
  -- Money may change just after the auction appears: try again once it has.
  C_Timer.After(DEPOSIT_PAIR_SECS, PairDeposits)
end

local function OnPurchase() drops = {} end

local function StartDeposits()
  lastMoney = GetMoney()
  local now = time()
  for id, e in pairs(ns.db.deposits) do
    if type(e) ~= "table" or not e.t or now - e.t > DEPOSIT_KEEP_SECS then ns.db.deposits[id] = nil end
  end
end

local function AuctionsRealm()
  return (Auctionator and Auctionator.State and Auctionator.State.CurrentRealm) or GetRealmName()
end

local function ReadOwnedAuctions()
  local list = {}
  for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
    local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
    if a and a.auctionID and a.itemKey and a.itemKey.itemID then
      local key = (a.itemLink and Auctionator and Auctionator.Utilities and Auctionator.Utilities.BasicDBKeyFromLink
        and Auctionator.Utilities.BasicDBKeyFromLink(a.itemLink)) or tostring(a.itemKey.itemID)
      list[#list + 1] = {
        id = a.auctionID, k = key, q = a.quantity,
        b = a.buyoutAmount, bid = a.bidAmount,   -- per unit, copper
        left = a.timeLeftSeconds,
        s = a.status,                            -- 0 up, 1 sold (gold waiting in the mail)
        dep = ns.db.deposits[a.auctionID] and ns.db.deposits[a.auctionID].d, -- what posting it cost, copper
      }
    end
  end
  table.sort(list, function(x, y) return x.id < y.id end)
  return list
end

local function SameAuctions(x, y)
  if #x ~= #y then return false end
  for i = 1, #x do
    if x[i].id ~= y[i].id or x[i].q ~= y[i].q or x[i].s ~= y[i].s or x[i].b ~= y[i].b then return false end
  end
  return true
end

local function SaveAuctions()
  if not ns.ahOpen or not (C_AuctionHouse and C_AuctionHouse.GetNumOwnedAuctions) then return end
  local list, now = ReadOwnedAuctions(), time()
  local snaps = ns.db.auctions[ns.charKey] or {}
  ns.db.auctions[ns.charKey] = snaps
  local last = snaps[#snaps]
  if last and SameAuctions(last.list, list) then
    last.t = now
  else
    snaps[#snaps + 1] = { t = now, realm = AuctionsRealm(), list = list }
  end
  for i = #snaps, 1, -1 do
    if type(snaps[i]) ~= "table" or not snaps[i].t or now - snaps[i].t > AUCTIONS_KEEP_SECS then table.remove(snaps, i) end
  end
  while #snaps > AUCTIONS_KEEP do table.remove(snaps, 1) end
end

-- ===========================================================================
-- Ladders: the price list of each commodity searched (MARKETLEDGER_DB.ladders)
-- ===========================================================================
--
-- A commodity search returns one row per price, cheapest first: the units up at that price, how
-- many sellers, and how many are yours. Saving it on every search lets the website see what was
-- bought and posted between two searches, and how deep each market is. Sellers are saved as the
-- game lists them (it names a few per price and counts the rest); "you" becomes your name. Results
-- arrive in parts, so we save a second after the last
-- update. A ladder the same as the item's previous one only records that it was seen again (u).

local LADDER_ROWS = 120           -- cheapest price levels kept per search
local LADDER_KEEP = 800           -- ladders kept in all (the watchlist, Watch.lua, adds a few an hour)
local LADDER_KEEP_SECS = 3 * 86400
local ladderDue = {}              -- itemID -> GetTime() of the update a save is waiting on

local function SameLadder(x, y)
  if #x ~= #y then return false end
  for i = 1, #x do
    if x[i].p ~= y[i].p or x[i].q ~= y[i].q or x[i].n ~= y[i].n or x[i].m ~= y[i].m or x[i].o ~= y[i].o then return false end
  end
  return true
end

local function SaveLadder(itemID)
  local count = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
  if count == 0 then return end
  local rows = {}
  for i = 1, math.min(count, LADDER_ROWS) do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if r and r.unitPrice and r.quantity then
      local names = {}
      for _, o in ipairs(type(r.owners) == "table" and r.owners or {}) do
        if type(o) == "string" and not IsSecret(o) then names[#names + 1] = o == "player" and PlayerName() or o end
      end
      rows[#rows + 1] = { p = r.unitPrice, q = r.quantity, n = r.totalNumberOfOwners, m = r.numOwnerItems,
        left = r.timeLeftSeconds, o = #names > 0 and table.concat(names, ",") or nil }
    end
  end
  if #rows == 0 then return end
  local now = time()
  -- Complete only if every row the server has is here.
  local full = C_AuctionHouse.HasFullCommoditySearchResults and C_AuctionHouse.HasFullCommoditySearchResults(itemID)
    and count <= LADDER_ROWS or false
  local ladders = ns.db.ladders
  for i = #ladders, math.max(1, #ladders - 50), -1 do
    local l = ladders[i]
    if l.i == itemID then
      if SameLadder(l.rows, rows) and l.full == full then l.u = now; return end
      break
    end
  end
  ladders[#ladders + 1] = { t = now, realm = AuctionsRealm(), i = itemID, full = full, rows = rows }
  for i = #ladders, 1, -1 do
    if type(ladders[i]) ~= "table" or not ladders[i].t or now - ladders[i].t > LADDER_KEEP_SECS then table.remove(ladders, i) end
  end
  while #ladders > LADDER_KEEP do table.remove(ladders, 1) end
end

local function OnCommodityResults(itemID)
  if type(itemID) ~= "number" then return end
  local at = GetTime()
  ladderDue[itemID] = at
  C_Timer.After(1, function()
    if ladderDue[itemID] ~= at then return end
    ladderDue[itemID] = nil
    local ok, err = pcall(SaveLadder, itemID)
    if not ok then Print("couldn't save a price list: " .. tostring(err)) end
  end)
end

-- Ask for this character's auctions in `delay` seconds; repeated asks (posting a stack at a time)
-- collapse into one.
local function QueryOwned(delay)
  local at = GetTime() + delay
  ownedQueryAt = at
  C_Timer.After(delay, function()
    if ownedQueryAt ~= at or not ns.ahOpen then return end
    if Auctionator and Auctionator.AH and Auctionator.AH.QueryOwnedAuctions then
      Auctionator.AH.QueryOwnedAuctions({})
    elseif C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions then
      C_AuctionHouse.QueryOwnedAuctions({})
    end
  end)
end

-- For the files loaded after this one (and, at call time, before it).
ns.CollectItemInfo, ns.HookScans = CollectItemInfo, HookScans
ns.ScanRunning = function() return scanStartedAt ~= nil end -- an Auctionator scan is under way
ns.OnCommodityResults, ns.QueryOwned, ns.QueueScan = OnCommodityResults, QueryOwned, QueueScan
ns.SaveAuctions, ns.SaveCharacter = SaveAuctions, SaveCharacter
ns.OnMoney, ns.OnAuctionCreated, ns.OnPurchase, ns.StartDeposits = OnMoney, OnAuctionCreated, OnPurchase, StartDeposits

-- ===========================================================================
-- A nudge to scan: once a session, when the auction house opens
-- ===========================================================================
--
-- The newest full scan is the guild's (MARKETLEDGER_FEED.lastFull, Unix seconds per realm) or this
-- account's own (ns.db.scans), whichever is newer. Older than SCAN_NUDGE_HOURS: one line in chat.
-- Without a feed that says, nothing: no nudge on a guess.

local SCAN_NUDGE_HOURS = 6
local nudged = false

local function ScanNudge()
  if nudged then return end
  local f = MARKETLEDGER_FEED
  local lf = type(f) == "table" and f.lastFull
  if type(lf) ~= "table" then return end
  local realm = Auctionator and Auctionator.State and Auctionator.State.CurrentRealm
  local newest = realm and lf[realm]
  if type(newest) ~= "number" then
    newest = nil
    for _, t in pairs(lf) do if type(t) == "number" then newest = t; break end end
  end
  if not newest then return end
  for _, s in ipairs(ns.db.scans or {}) do
    if s.full and type(s.t) == "number" and s.t > newest then newest = s.t end
  end
  local hours = math.floor((time() - newest) / 3600)
  if hours < SCAN_NUDGE_HOURS then return end
  nudged = true
  Print(string.format("No full scan in the guild for %d hours: a full scan now (Auctionator, Full Scan) freshens everyone's prices.", hours))
end

ns.ScanNudge = ScanNudge
