-- Market Ledger: auction house searches and the Buy list tab.
local _, ns = ...
local floor, format = math.floor, string.format
local ADDON, C_DIM, C_GOOD, GetItemInfoCompat = ns.ADDON, ns.C_DIM, ns.C_GOOD, ns.GetItemInfoCompat
local ItemName, Money, Print, ScrollArea = ns.ItemName, ns.Money, ns.Print, ns.ScrollArea
local FeedRealm = ns.FeedRealm

-- ===========================================================================
-- At the auction house: searching for items, and where the window sits beside it.
-- ===========================================================================

local function SearchFor(ids)
  local names = {}
  for _, id in ipairs(ids) do
    local name = GetItemInfoCompat(id)
    if name then names[#names + 1] = name end
  end
  if #names == 0 then return end
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact and pcall(api.MultiSearchExact, ADDON, names) then return end
  local bar = AuctionHouseFrame and AuctionHouseFrame.SearchBar
  if bar and bar.SearchBox and bar.StartSearch then
    bar.SearchBox:SetText(names[1])
    bar:StartSearch()
  end
end

-- ---------------------------------------------------------------------------
-- The buy list: items you want, the most you'll pay each and how many. When the
-- auction house opens we look each one up; a row shows how many are listed at or
-- under your price (not counting your own), and its button buys them in two
-- clicks: the first asks the auction house for a quote, the second confirms it if
-- it's still within your limit. The game needs a click for every purchase.
-- ---------------------------------------------------------------------------

local WANT_ROWS = 6
local wantState = {}   -- [itemID] = { units, cost, cheapest, at }
ns.wantQueue, ns.wantBusy = {}, false
local buyList          -- the Buy list tab's content; its searches only run while it's on screen
-- ns.purchase: { id, units, limit, stage = "quote" | "confirm", total }
-- ns.addItemID: the commodity open in the buy screen, offered to the buy list

-- "1g 20s", "60c", "2.5s" -> copper; nil if it doesn't read as money.
local function ParseMoney(text)
  local str = tostring(text or ""):lower():gsub("%s", "")
  if str == "" then return nil end
  local total, any = 0, false
  for n, u in str:gmatch("([%d%.]+)([gsc])") do
    local v = tonumber(n)
    if not v then return nil end
    total = total + v * (u == "g" and 10000 or u == "s" and 100 or 1)
    any = true
  end
  local rest = str:gsub("[%d%.]+[gsc]", "")
  if not any or rest ~= "" then return nil end
  return floor(total + 0.5)
end

local function Wants()
  ns.db.wants = type(ns.db.wants) == "table" and ns.db.wants or {}
  return ns.db.wants
end

local function FindWant(id)
  for i, w in ipairs(Wants()) do if w.id == id then return w, i end end
end

-- From the commodity search results the auction house has for this item.
local function ComputeWant(w)
  local AH = C_AuctionHouse
  local n = AH.GetNumCommoditySearchResults and AH.GetNumCommoditySearchResults(w.id) or 0
  local units, cost, cheapest = 0, 0, nil
  for i = 1, n do
    local r = AH.GetCommoditySearchResultInfo(w.id, i)
    if not r then break end
    local q = (r.quantity or 0) - (r.numOwnerItems or 0)
    if q > 0 and not cheapest then cheapest = r.unitPrice end
    if r.unitPrice > w.max then break end
    if q > 0 then
      local take = math.min(q, w.qty - units)
      units, cost = units + take, cost + take * r.unitPrice
      if units >= w.qty then break end
    end
  end
  wantState[w.id] = { units = units, cost = cost, cheapest = cheapest, at = time() }
end

local UpdateBuyList
local function RefreshBuy()
  if UpdateBuyList then UpdateBuyList() end
end
local function NextWantSearch()
  if ns.wantBusy or not ns.ahOpen then return end
  -- The auction house takes one request at a time, so these searches hold up the player's own
  -- searching and posting: only run them while the Buy list tab is on screen.
  if not (buyList and buyList:IsVisible()) then ns.wantQueue = {}; return end
  local id = table.remove(ns.wantQueue, 1)
  if not id then return end
  local AH = C_AuctionHouse
  if AH.IsThrottledMessageSystemReady and not AH.IsThrottledMessageSystemReady() then
    table.insert(ns.wantQueue, 1, id)
    C_Timer.After(0.5, NextWantSearch)
    return
  end
  ns.wantBusy = id
  local sorts = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  pcall(AH.SendSearchQuery, AH.MakeItemKey(id), sorts, true)
  -- Move on even if no results come back.
  C_Timer.After(3, function() if ns.wantBusy == id then ns.wantBusy = false; NextWantSearch() end end)
end

-- Queue searches for the buy list (or one item). With `fresh`, skip items checked that many
-- seconds ago or less.
local function CheckWants(onlyId, fresh)
  local queued = {}
  for _, id in ipairs(ns.wantQueue) do queued[id] = true end
  for _, w in ipairs(Wants()) do
    local st = wantState[w.id]
    local recent = fresh and st and st.at and time() - st.at <= fresh
    if (not onlyId or w.id == onlyId) and not queued[w.id] and ns.wantBusy ~= w.id and not recent then
      ns.wantQueue[#ns.wantQueue + 1] = w.id
      queued[w.id] = true
    end
  end
  NextWantSearch()
end

-- COMMODITY_SEARCH_RESULTS_UPDATED: anyone's search (ours or the player's) refreshes a want.
local function OnWantResults(itemID)
  local w = FindWant(itemID)
  if w then
    ComputeWant(w)
    RefreshBuy()
  end
  if ns.wantBusy == itemID then ns.wantBusy = false; C_Timer.After(0.3, NextWantSearch) end
end

local function AddWant(id, max, qty)
  local w = FindWant(id)
  if w then w.max, w.qty = max, qty else table.insert(Wants(), { id = id, max = max, qty = qty }) end
  wantState[id] = nil
  CheckWants(id)
end

local function RemoveWant(id)
  local _, i = FindWant(id)
  if i then table.remove(Wants(), i) end
  wantState[id] = nil
  if ns.purchase and ns.purchase.id == id then pcall(C_AuctionHouse.CancelCommoditiesPurchase); ns.purchase = nil end
end

-- The row button: quote, then confirm.
local function OnWantButton(id)
  local AH = C_AuctionHouse
  local w, st = FindWant(id), wantState[id]
  if not w then return end
  if ns.purchase and ns.purchase.id == id and ns.purchase.stage == "confirm" then
    ns.purchase.stage = "buying"
    AH.ConfirmCommoditiesPurchase(id, ns.purchase.units)
    RefreshBuy()
    return
  end
  if ns.purchase then pcall(AH.CancelCommoditiesPurchase); ns.purchase = nil end
  if not st or st.units <= 0 then CheckWants(id); return end
  if GetMoney() < st.cost then Print("not enough gold for " .. ItemName(id) .. ": " .. Money(st.cost)); return end
  ns.purchase = { id = id, units = st.units, limit = st.units * w.max, stage = "quote" }
  AH.StartCommoditiesPurchase(id, st.units)
  RefreshBuy()
end

local function OnPurchaseEvent(event, a, b)
  local p = ns.purchase
  if not p then return end
  local AH = C_AuctionHouse
  if event == "COMMODITY_PRICE_UPDATED" and p.stage == "quote" then
    local total = b
    if total and total <= p.limit and total <= GetMoney() then
      p.stage, p.total = "confirm", total
    else
      pcall(AH.CancelCommoditiesPurchase)
      Print(format("%s: the price went up (%s for %d), so nothing was bought.", ItemName(p.id), Money(total), p.units))
      ns.purchase = nil
      CheckWants(p.id)
    end
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
    Print(ItemName(p.id) .. ": the auction house couldn't quote a price; nothing was bought.")
    ns.purchase = nil
    CheckWants(p.id)
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    ns.purchase = nil
    local w = FindWant(p.id)
    Print(format("bought %d %s for %s.", p.units, ItemName(p.id), Money(p.total)))
    ns.db.wantLog = type(ns.db.wantLog) == "table" and ns.db.wantLog or {}
    table.insert(ns.db.wantLog, { t = time(), id = p.id, n = p.units, total = p.total })
    while #ns.db.wantLog > 50 do table.remove(ns.db.wantLog, 1) end
    if w then
      w.qty = w.qty - p.units
      if w.qty <= 0 then RemoveWant(p.id); Print(ItemName(p.id) .. " is off your buy list: you have all you wanted.") end
    end
    ns.purchase = nil
    if w and w.qty > 0 then CheckWants(p.id) end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    Print(ItemName(p.id) .. ": the purchase failed (someone may have bought them first). Nothing was charged.")
    ns.purchase = nil
    CheckWants(p.id)
  end
  RefreshBuy()
end

-- What to suggest as the most to pay: a crafting limit if we have one, else the usual price.
local function SuggestMax(id)
  local realm = FeedRealm()
  local e = realm and realm[tostring(id)]
  return e and (e[2] or e[1]) or nil
end

local function SetAddItem(id)
  if ns.addItemID == id then return end
  ns.addItemID = id
  RefreshBuy()
end

-- The buy list window: every item you want, the most you'll pay each and how many (both editable),
-- what's listed within that right now and a button to buy it, and the last few things it bought.
local LIST_ROWS, LOG_ROWS = 10, 6

local function WantStatus(w)
  if ns.purchase and ns.purchase.id == w.id then
    if ns.purchase.stage == "quote" then return C_DIM .. "asking for a price…|r", "Quoting…", false end
    if ns.purchase.stage == "confirm" then return C_GOOD .. "price is within your limit|r", "Confirm " .. Money(ns.purchase.total), true end
    return C_DIM .. "buying…|r", "Buying…", false
  end
  if not ns.ahOpen then return C_DIM .. "buy at the auction house|r", "Buy", false end
  local st = wantState[w.id]
  if not st then return C_DIM .. "checking…|r", "Check", true end
  if st.units > 0 then return format("%d at %s%s|r avg", st.units, C_GOOD, Money(st.cost / st.units)), "Buy " .. st.units, true end
  return C_DIM .. (st.cheapest and ("too dear: cheapest " .. Money(st.cheapest)) or "none listed") .. "|r", "Check", true
end

local function ItemFromText(text)
  local id = tonumber(tostring(text or ""):match("item:(%d+)"))
  if not id and text and text ~= "" and C_Item and C_Item.GetItemInfoInstant then id = C_Item.GetItemInfoInstant(text) end
  return id
end

local function MoneyBoxText(c) return c and (Money(c):gsub(" ", "")) or "" end

UpdateBuyList = function()
  local f = buyList
  if not f or not f:IsVisible() then return end
  local wants = Wants()
  local y = -24
  f.empty:SetShown(#wants == 0)
  if #wants == 0 then y = y - 20 end
  for i = 1, LIST_ROWS do
    local row, w = f.rows[i], wants[i]
    if w then
      row.id = w.id
      local name, _, _, _, _, _, _, _, _, tex = GetItemInfoCompat(w.id)
      row.icon:SetTexture(tex or 134400)
      row.name:SetText(ItemName(w.id))
      if not row.max:HasFocus() then row.max:SetText(MoneyBoxText(w.max)) end
      if not row.qty:HasFocus() then row.qty:SetText(tostring(w.qty)) end
      local status, label, enabled = WantStatus(w)
      row.status:SetText(status)
      row.buy:SetText(label)
      row.buy:SetEnabled(enabled)
      row:SetPoint("TOPLEFT", 10, y)
      row:Show()
      y = y - 24
    else
      row:Hide()
    end
  end
  -- Add.
  f.add:SetPoint("TOPLEFT", 10, y - 8)
  f.useShown:SetShown(ns.addItemID ~= nil)
  if ns.addItemID then
    local name = GetItemInfoCompat(ns.addItemID)
    f.useShown:SetText(name and #name <= 20 and ("Use " .. name) or "Use the item on screen")
  end
  y = y - 8 - 52
  -- What it bought.
  local log = type(ns.db.wantLog) == "table" and ns.db.wantLog or {}
  f.logHead:SetPoint("TOPLEFT", 10, y)
  f.logHead:SetShown(#log > 0)
  y = y - (#log > 0 and 16 or 0)
  for i = 1, LOG_ROWS do
    local line, e = f.log[i], log[#log - i + 1]
    if e then
      line:SetText(format("%s  %d %s for %s (%s each)", date("%b %d %H:%M", e.t), e.n, ItemName(e.id), Money(e.total), Money(e.total / math.max(e.n, 1))))
      line:SetPoint("TOPLEFT", 14, y)
      line:Show()
      y = y - 14
    else
      line:Hide()
    end
  end
  f:SetHeight(-y + 14)
end

local function SaveRow(row)
  local w = row.id and FindWant(row.id)
  if not w then return end
  local max, qty = ParseMoney(row.max:GetText()), tonumber(row.qty:GetText())
  if max and max > 0 and qty and qty > 0 then
    if max ~= w.max or qty ~= w.qty then AddWant(w.id, max, qty) end
  else
    Print("that isn't a price: type the most you'll pay each like 60c or 1g 20s, and how many")
  end
  row.max:ClearFocus(); row.qty:ClearFocus()
  UpdateBuyList()
end

local function MoneyBox(parent, width)
  local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  e:SetSize(width, 18)
  e:SetAutoFocus(false)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus(); UpdateBuyList() end)
  return e
end

-- The Buy list tab: a scrolling page inside the Market Ledger window. Returns the tab's frame;
-- buyList is the scrolled content that UpdateBuyList fills.
local function BuildBuyList(g)
  local m = CreateFrame("Frame", nil, g)
  m:SetPoint("TOPLEFT", 12, -30)
  m:SetPoint("BOTTOMRIGHT", -12, 10)
  local f
  m.scroll, f = ScrollArea(m, 0, 0, -20, 0, 574, 200)
  local function col(text, x)
    local h = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    h:SetPoint("TOPLEFT", x, -6)
    h:SetText(text)
  end
  -- Columns, in the page's coordinates (rows start 10 in).
  col("Item", 32); col("Most each", 178); col("How many", 246); col("On the auction house", 310)
  f.empty = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.empty:SetPoint("TOPLEFT", 12, -26)
  f.empty:SetText(C_DIM .. "Nothing on your list yet. Add something below.|r")

  f.rows = {}
  for i = 1, LIST_ROWS do
    local row = CreateFrame("Frame", nil, f)
    row:SetSize(560, 22)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(18, 18)
    row.icon:SetPoint("LEFT")
    local nameBtn = CreateFrame("Button", nil, row)
    nameBtn:SetPoint("LEFT", 22, 0)
    nameBtn:SetSize(140, 18)
    row.name = nameBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.name:SetAllPoints()
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    nameBtn:SetScript("OnEnter", function(self)
      if not row.id then return end
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(row.id)
      GameTooltip:Show()
    end)
    nameBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    nameBtn:SetScript("OnClick", function() if row.id and ns.ahOpen then SearchFor({ row.id }) end end)
    row.max = MoneyBox(row, 62)
    row.max:SetPoint("LEFT", 168, 0)
    row.qty = MoneyBox(row, 52)
    row.qty:SetNumeric(true)
    row.qty:SetPoint("LEFT", 236, 0)
    for _, box in ipairs({ row.max, row.qty }) do
      box:SetScript("OnEnterPressed", function() SaveRow(row) end)
    end
    row.remove = CreateFrame("Button", nil, row, "UIPanelCloseButton")
    row.remove:SetSize(20, 20)
    row.remove:SetPoint("RIGHT", -2, 0)
    row.remove:SetScript("OnClick", function() if row.id then RemoveWant(row.id); UpdateBuyList() end end)
    row.buy = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.buy:SetSize(104, 20)
    row.buy:SetPoint("RIGHT", row.remove, "LEFT", -2, 0)
    row.buy:SetScript("OnClick", function() if row.id then OnWantButton(row.id) end end)
    row.status = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.status:SetPoint("LEFT", 300, 0)
    row.status:SetPoint("RIGHT", row.buy, "LEFT", -4, 0)
    row.status:SetJustifyH("LEFT")
    row.status:SetWordWrap(false)
    f.rows[i] = row
  end

  -- Add: shift-click an item into the box (or type its name), or take the one on screen.
  local add = CreateFrame("Frame", nil, f)
  add:SetSize(560, 50)
  local lbl = add:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  lbl:SetPoint("TOPLEFT", 0, 0)
  lbl:SetText("Add an item: shift-click it into the box, or type its name")
  f.addItem = CreateFrame("EditBox", nil, add, "InputBoxTemplate")
  f.addItem:SetSize(152, 18)
  f.addItem:SetPoint("TOPLEFT", 6, -18)
  f.addItem:SetAutoFocus(false)
  f.addMax = MoneyBox(add, 62)
  f.addMax:SetPoint("TOPLEFT", 168, -18)
  f.addQty = MoneyBox(add, 52)
  f.addQty:SetNumeric(true)
  f.addQty:SetPoint("TOPLEFT", 236, -18)
  f.addGo = CreateFrame("Button", nil, add, "UIPanelButtonTemplate")
  f.addGo:SetSize(60, 20)
  f.addGo:SetPoint("LEFT", f.addQty, "RIGHT", 10, 0)
  f.addGo:SetText("Add")
  local function submit()
    local id = ItemFromText(f.addItem:GetText())
    local max, qty = ParseMoney(f.addMax:GetText()), tonumber(f.addQty:GetText()) or 20
    if not id then Print("shift-click an item into the box first (or type its exact name)"); return end
    if not max or max <= 0 then Print("type the most you'll pay each, like 60c or 1g 20s"); return end
    AddWant(id, max, qty)
    f.addItem:SetText(""); f.addMax:SetText(""); f.addQty:SetText("")
    for _, b in ipairs({ f.addItem, f.addMax, f.addQty }) do b:ClearFocus() end
    UpdateBuyList()
  end
  f.addGo:SetScript("OnClick", submit)
  for _, b in ipairs({ f.addItem, f.addMax, f.addQty }) do
    b:SetScript("OnEnterPressed", submit)
    b:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  end
  -- Picking an item fills in its usual price and 20.
  f.addItem:SetScript("OnTextChanged", function(self)
    local id = ItemFromText(self:GetText())
    if id and f.addMax:GetText() == "" then f.addMax:SetText(MoneyBoxText(SuggestMax(id))) end
    if id and f.addQty:GetText() == "" then f.addQty:SetText("20") end
  end)
  f.useShown = CreateFrame("Button", nil, add, "UIPanelButtonTemplate")
  f.useShown:SetSize(190, 20)
  f.useShown:SetPoint("LEFT", f.addGo, "RIGHT", 8, 0)
  f.useShown:SetScript("OnClick", function()
    if not ns.addItemID then return end
    local _, link = GetItemInfoCompat(ns.addItemID)
    f.addItem:SetText(link or ("item:" .. ns.addItemID))
    f.addMax:SetText(MoneyBoxText(SuggestMax(ns.addItemID)))
    if f.addQty:GetText() == "" then f.addQty:SetText("20") end
    f.addMax:SetFocus()
    f.addMax:HighlightText()
  end)
  f.add = add
  if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", function(text)
    if f:IsVisible() and f.addItem:HasFocus() and text then f.addItem:SetText(text) end
  end) end

  f.logHead = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  f.logHead:SetText("Bought")
  f.log = {}
  for i = 1, LOG_ROWS do
    f.log[i] = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  end

  buyList = f
  m:Hide()
  return m
end

-- The auction house opened: open the Market Ledger window beside it, on the Buy list tab when the
-- list has items (else Money), unless those are switched off; and check the buy list.
local function OnAuctionOpen()
  if not AuctionHouseFrame then return end
  if #Wants() > 0 and not ns.db.buyListManual then ns.OpenAtAH("Buy list")
  elseif not ns.db.buyPanelHidden then ns.OpenAtAH("Money") end
  ns.wantQueue, ns.wantBusy = {}, false
  local cbf = AuctionHouseFrame.CommoditiesBuyFrame
  if cbf and not cbf.mlHooked then
    cbf.mlHooked = true
    cbf:HookScript("OnHide", function() SetAddItem(nil) end)
  end
end

-- For the files loaded after this one (and, at call time, before it).
ns.AddWant, ns.BuildBuyList, ns.CheckWants = AddWant, BuildBuyList, CheckWants
ns.FindWant, ns.ItemFromText, ns.OnAuctionOpen = FindWant, ItemFromText, OnAuctionOpen
ns.OnPurchaseEvent, ns.OnWantResults, ns.ParseMoney = OnPurchaseEvent, OnWantResults, ParseMoney
ns.RefreshBuy, ns.RemoveWant, ns.SearchFor = RefreshBuy, RemoveWant, SearchFor
ns.SetAddItem, ns.SuggestMax, ns.UpdateBuyList = SetAddItem, SuggestMax, UpdateBuyList
ns.Wants = Wants
