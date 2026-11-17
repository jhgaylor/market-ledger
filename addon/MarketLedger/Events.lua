-- Market Ledger: events.
local _, ns = ...
local format = string.format
local ADDON, PREFIX, Print, Atr, CHANNELS = ns.ADDON, ns.PREFIX, ns.Print, ns.Atr, ns.CHANNELS
local OnAddonMessage, OnChat, PlayerName = ns.OnAddonMessage, ns.OnChat, ns.PlayerName
local CollectItemInfo, HookScans = ns.CollectItemInfo, ns.HookScans
local OnCommodityResults, QueryOwned, QueueScan = ns.OnCommodityResults, ns.QueryOwned, ns.QueueScan
local SaveAuctions, SaveCharacter = ns.SaveAuctions, ns.SaveCharacter
local HookPatternTooltips, UpdateAHChart = ns.HookPatternTooltips, ns.UpdateAHChart
local HookProfessions, UpdateCraftPanel = ns.HookProfessions, ns.UpdateCraftPanel
local OnAuctionOpen, OnPurchaseEvent = ns.OnAuctionOpen, ns.OnPurchaseEvent
local OnWantResults, SetAddItem = ns.OnWantResults, ns.SetAddItem
local RegisterOptions, CreateOrb = ns.RegisterOptions, ns.CreateOrb
local WindowHostClosed, AnnounceDrains = ns.WindowHostClosed, ns.AnnounceDrains

-- ===========================================================================
-- Events
-- ===========================================================================

local chartErrShown

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:SetScript("OnEvent", function(self, event, ...)
  if event == "ADDON_LOADED" then
    -- Blizzard's profession window loads on demand: add our panel when it does.
    if ... == "Blizzard_Professions" then
      if ns.db then pcall(HookProfessions) end
      return
    end
    if ... ~= ADDON then return end
    local fresh = MARKETLEDGER_DB == nil
    MARKETLEDGER_DB = MARKETLEDGER_DB or {}
    ns.db = MARKETLEDGER_DB
    -- New installs start with the tooltip chart off (the biggest thing drawn over the game).
    if fresh then ns.db.chartHidden, ns.db.buyListManual, ns.db.settingsV = true, true, 3 end
    ns.db.chars, ns.db.characters, ns.db.items = ns.db.chars or {}, ns.db.characters or {}, ns.db.items or {}
    ns.db.minimap = ns.db.minimap or {}
    ns.db.scans = type(ns.db.scans) == "table" and ns.db.scans or {}
    ns.db.auctions = type(ns.db.auctions) == "table" and ns.db.auctions or {}
    ns.db.ladders = type(ns.db.ladders) == "table" and ns.db.ladders or {}
    ns.db.deposits = type(ns.db.deposits) == "table" and ns.db.deposits or {}
    -- Which version wrote this file, so the server can turn away data from a known-bad build.
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    ns.db.addonVersion = meta and meta(ADDON, "Version") or nil
    -- 0.12.3: /ledger panel used to toggle, and switched the panel off for people trying to show it.
    -- /ledger panel used to toggle, and the panel's X used to hide it for good: switch it back on.
    if (ns.db.panelReset or 0) < 2 then ns.db.craftPanelHidden, ns.db.panelReset = nil, 2 end
    ns.db.panelDebug = nil
    -- 0.17.0: the auction house chart got its own switch; /ledger chart off used to hide both.
    if (ns.db.settingsV or 0) < 1 then ns.db.ahChartHidden, ns.db.settingsV = ns.db.chartHidden, 1 end
    -- 0.23.0: recipe tooltip lines got their own switch; the panels became tabs of one window.
    if (ns.db.settingsV or 0) < 2 then
      ns.db.recipeTipHidden, ns.db.settingsV = ns.db.tipHidden, 2
      ns.db.buyListPos, ns.db.buyPanelPos, ns.db.craftPanelPos = nil, nil, nil
    end
    -- 0.24.0: the buy list's searches held up posting, so the window opens on Money by default.
    if (ns.db.settingsV or 0) < 3 then ns.db.buyListManual, ns.db.settingsV = true, 3 end
    ns.charKey = PlayerName() .. " @ " .. GetRealmName()
    pcall(HookProfessions) -- in case it loaded first
    for _, e in ipairs({ "PLAYER_LOGIN", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED",
      "SKILL_LINES_CHANGED", "PLAYER_LEVEL_UP", "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "CHAT_MSG_ADDON", "PLAYER_MONEY" }) do self:RegisterEvent(e) end
    -- Auction events only clients with the modern auction house have; registering an unknown
    -- event is an error, so each is tried.
    for _, e in ipairs({ "OWNED_AUCTIONS_UPDATED", "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_CANCELED", "COMMODITY_SEARCH_RESULTS_UPDATED",
      "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED" }) do pcall(self.RegisterEvent, self, e) end
    for e in pairs(CHANNELS) do self:RegisterEvent(e) end
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
  elseif event == "PLAYER_LOGIN" then
    ns.me = PlayerName()
    if IsInGuild() then
      ns.helloNonce = format("%08x", math.random(0, 0x7fffffff))
      C_Timer.After(5, function() C_ChatInfo.SendAddonMessage(PREFIX, "H:" .. ns.helloNonce, "GUILD") end)
    end
    if not Atr() then Print("Auctionator isn't loaded, so price checks can't answer. Install Auctionator.") end
    HookScans()
    pcall(HookPatternTooltips)
    C_Timer.After(10, function() SaveCharacter(); CollectItemInfo() end)
    -- The feed is read at load (login or /reload): announce markets it says just drained.
    C_Timer.After(8, function() pcall(AnnounceDrains) end)
    CreateOrb()
    pcall(RegisterOptions)
  elseif event == "CHAT_MSG_ADDON" then
    OnAddonMessage(...)
  elseif CHANNELS[event] then
    if ns.me then OnChat(event, ...) end
  elseif event == "SKILL_LINES_CHANGED" or event == "PLAYER_LEVEL_UP" then
    C_Timer.After(1, SaveCharacter)
  elseif event == "PLAYER_MONEY" then
    pcall(ns.OnMoney)
  elseif event == "AUCTION_HOUSE_SHOW" then
    HookScans()
    ns.ahOpen = true
    pcall(ns.StartDeposits)
    local ok, err = pcall(OnAuctionOpen)
    if not ok then Print("couldn't open at the auction house: " .. tostring(err)) end
    pcall(ns.ScanNudge)
  elseif event == "AUCTION_HOUSE_CLOSED" then
    ns.ahOpen = false
    ns.purchase, ns.addItemID, ns.wantQueue, ns.wantBusy = nil, nil, {}, false
    pcall(WindowHostClosed, "ah")
    ns.db.lastAuction = time()
    CollectItemInfo()
  elseif event == "OWNED_AUCTIONS_UPDATED" then
    local ok, err = pcall(SaveAuctions)
    if not ok then Print("couldn't save your auctions: " .. tostring(err)) end
  elseif event == "AUCTION_HOUSE_AUCTION_CREATED" or event == "AUCTION_CANCELED" then
    if event == "AUCTION_HOUSE_AUCTION_CREATED" then pcall(ns.OnAuctionCreated, ...) end
    QueryOwned(2)
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then
    if ns.ahOpen then OnCommodityResults(...) end
    local ok, err = pcall(UpdateAHChart, ...)
    if not ok and not chartErrShown then chartErrShown = true; Print("price chart: " .. tostring(err)) end
    -- The item open in the buy screen can go on the buy list (not our own background lookups).
    local itemID = ...
    local cbf = AuctionHouseFrame and AuctionHouseFrame.CommoditiesBuyFrame
    if cbf and cbf:IsShown() then
      local shown = cbf.GetItemID and cbf:GetItemID() or (ns.wantBusy ~= itemID and itemID) or nil
      if shown then pcall(SetAddItem, shown) end
    end
    local ok2, err2 = pcall(OnWantResults, ...)
    if not ok2 then Print("buy list: " .. tostring(err2)) end
  elseif event == "COMMODITY_PRICE_UPDATED" or event == "COMMODITY_PRICE_UNAVAILABLE"
      or event == "COMMODITY_PURCHASE_SUCCEEDED" or event == "COMMODITY_PURCHASE_FAILED" then
    if event == "COMMODITY_PURCHASE_SUCCEEDED" then pcall(ns.OnPurchase) end
    local ok, err = pcall(OnPurchaseEvent, event, ...)
    if not ok then Print("buy list: " .. tostring(err)) end
  else
    if event == "TRADE_SKILL_SHOW" then pcall(HookProfessions) end
    pcall(UpdateCraftPanel)
    QueueScan()
  end
end)
