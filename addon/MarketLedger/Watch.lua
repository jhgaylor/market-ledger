-- Market Ledger: the watchlist. While the auction house is open, re-search a few commodities every
-- few minutes, so the website can estimate what sold between two searches (lib/sales.mjs).
local _, ns = ...
local GetItemInfoCompat, Wants = ns.GetItemInfoCompat, ns.Wants

-- ===========================================================================
-- The watchlist: the buy list first, then the materials and crafts of this character's recipes
-- that stack (stackable items are the auction house's commodities), most-used first, up to
-- WATCH_MAX. Each is searched again once WATCH_EVERY seconds have passed since anyone's search of
-- it. The search is the same one the buy list sends, so Record.lua saves its price list into
-- MARKETLEDGER_DB.ladders like any other.
--
-- It stays out of the way: one search at a time, only when the auction house's request system is
-- ready, and only after QUIET_SECS with no request from anyone else (the player, Auctionator, the
-- buy list): any call to the auction house's request functions, a throttled message sent while we
-- aren't waiting on our own, or results for something we didn't ask for. It also waits while
-- a purchase is being quoted or confirmed, the Blizzard buy screen is up, the buy list is
-- searching, or Auctionator's scan is running. Off unless ns.db.watchOn (Settings; opt-in for now).
-- ===========================================================================

local WATCH_MAX = 15        -- items watched
local WATCH_EVERY = 360     -- seconds between searches of one item
local QUIET_SECS = 20       -- after anyone else's request
local RESULT_WAIT = 5       -- seconds to wait for our results before moving on
local PURCHASE_WAIT = 60    -- a purchase quote nobody confirmed or cancelled stops blocking after this
local TICK = 5
local REBUILD_EVERY = 120   -- seconds between rebuilds of the list

local busy, busySince       -- the item of our search in flight, and when we sent it
local lastOurs, lastOursAt  -- our newest search (its results can arrive in parts)
local ours = false          -- true while we're calling the auction house ourselves
local lastForeign = 0       -- GetTime() of anyone else's last request
local purchaseAt            -- GetTime() a purchase started, until it ends
local lastSeen = {}         -- itemID -> GetTime() of the newest results for it (anyone's search)
local notCommodity = {}     -- items a search showed aren't commodities (this session)
local list, builtAt = {}, 0
local ticker

local function Foreign() if not ours then lastForeign = GetTime() end end

local function BuildList()
  builtAt = GetTime()
  local score = {}
  local function add(id, s)
    if type(id) == "number" and not notCommodity[id] then score[id] = (score[id] or 0) + s end
  end
  for _, w in ipairs(Wants()) do add(w.id, 1000) end
  for _, data in pairs(ns.db.chars[ns.charKey] or {}) do
    for _, r in ipairs(type(data) == "table" and data.recipes or {}) do
      add(r.out, 2)
      for _, m in ipairs(r.mats or {}) do add(m.itemID, 1) end
    end
  end
  local out = {}
  for id, s in pairs(score) do
    local stack = select(8, GetItemInfoCompat(id))
    if type(stack) == "number" and stack > 1 then out[#out + 1] = { id = id, s = s } end
  end
  table.sort(out, function(a, b) if a.s ~= b.s then return a.s > b.s end return a.id < b.id end)
  list = {}
  for i = 1, math.min(#out, WATCH_MAX) do list[i] = out[i].id end
end

local function Clear()
  if not ns.db.watchOn or not ns.ahOpen then return false end
  local now = GetTime()
  if busy then
    if now - busySince < RESULT_WAIT then return false end
    busy = nil -- nothing came back: a non-commodity, or the request was dropped
  end
  if now - lastForeign < QUIET_SECS then return false end
  if purchaseAt and now - purchaseAt < PURCHASE_WAIT then return false end
  if ns.purchase or ns.wantBusy or (ns.wantQueue and #ns.wantQueue > 0) then return false end
  if ns.ScanRunning and ns.ScanRunning() then return false end
  local cbf = AuctionHouseFrame and AuctionHouseFrame.CommoditiesBuyFrame
  if cbf and cbf:IsShown() then return false end
  local AH = C_AuctionHouse
  if not (AH and AH.SendSearchQuery and AH.MakeItemKey) then return false end
  if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then return false end
  return true
end

local function Step()
  if not Clear() then return end
  if GetTime() - builtAt > REBUILD_EVERY then BuildList() end
  -- The item longest since anyone's search of it, once it's due.
  local now, pick, pickAt = GetTime(), nil, nil
  for _, id in ipairs(list) do
    local at = lastSeen[id] or 0
    if not notCommodity[id] and now - at >= WATCH_EVERY and (not pick or at < pickAt) then pick, pickAt = id, at end
  end
  if not pick then return end
  local AH = C_AuctionHouse
  busy, busySince, lastSeen[pick] = pick, now, now
  lastOurs, lastOursAt = pick, now
  ours = true
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  pcall(AH.SendSearchQuery, AH.MakeItemKey(pick), sorts, true)
  ours = false
end

local function Start()
  if ticker then ticker:Cancel() end
  builtAt, busy, lastForeign = 0, nil, GetTime() -- give the player's first searches the floor
  ticker = C_Timer.NewTicker(TICK, function()
    local ok, err = pcall(Step)
    if not ok then busy = nil; ns.Print("watchlist: " .. tostring(err)) end
  end)
end

local function Stop()
  if ticker then ticker:Cancel(); ticker = nil end
  busy, purchaseAt = nil, nil
end

-- Anyone else's request to the auction house holds us off for QUIET_SECS.
local REQUESTS = { "SendSearchQuery", "SendSellSearchQuery", "SendBrowseQuery", "RequestMoreBrowseResults",
  "RequestMoreCommoditySearchResults", "RequestMoreItemSearchResults", "RefreshCommoditySearchResults",
  "RefreshItemSearchResults", "SearchForFavorites", "SearchForItemKeys", "QueryOwnedAuctions", "QueryBids",
  "ReplicateItems", "PostCommodity", "PostItem", "PlaceBid", "CancelAuction", "StartCommoditiesPurchase",
  "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase" }
local hooked = false
local function Hook()
  if hooked or not C_AuctionHouse then return end
  hooked = true
  for _, name in ipairs(REQUESTS) do
    if type(C_AuctionHouse[name]) == "function" then pcall(hooksecurefunc, C_AuctionHouse, name, Foreign) end
  end
  if type(C_AuctionHouse.StartCommoditiesPurchase) == "function" then
    pcall(hooksecurefunc, C_AuctionHouse, "StartCommoditiesPurchase", function() purchaseAt = GetTime() end)
  end
  if type(C_AuctionHouse.CancelCommoditiesPurchase) == "function" then
    pcall(hooksecurefunc, C_AuctionHouse, "CancelCommoditiesPurchase", function() purchaseAt = nil end)
  end
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "COMMODITY_SEARCH_RESULTS_UPDATED", "ITEM_SEARCH_RESULTS_UPDATED",
  "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
  "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED" }) do pcall(f.RegisterEvent, f, e) end
f:SetScript("OnEvent", function(_, event, a)
  if not ns.db then return end
  if event == "AUCTION_HOUSE_SHOW" then
    Hook(); Start()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    Stop()
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    if type(a) == "number" then lastSeen[a] = GetTime() end
    if busy and a == busy then busy = nil
    elseif not (a == lastOurs and GetTime() - lastOursAt < RESULT_WAIT * 2) then Foreign() end
  elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
    -- Our search came back as an item search: not a commodity, so not watched.
    local id = type(a) == "table" and a.itemID
    if busy and id == busy then notCommodity[busy] = true; busy = nil; builtAt = 0 else Foreign() end
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
    Foreign()
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
    if not busy then Foreign() end
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
    busy = nil; Foreign() -- the server is busy: back off
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" or event == "COMMODITY_PURCHASE_FAILED" then
    purchaseAt = nil; Foreign()
  end
end)
