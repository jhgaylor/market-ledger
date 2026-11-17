-- Market Ledger: the Item tab.
local _, ns = ...
local floor, format = math.floor, string.format
local C_BAD, C_DIM, C_GOLD, C_OK, GetItemInfoCompat = ns.C_BAD, ns.C_DIM, ns.C_GOLD, ns.C_OK, ns.GetItemInfoCompat
local ItemName, Money, Print, BasisText = ns.ItemName, ns.Money, ns.Print, ns.BasisText
local PriceInfo, PriceStory, CraftInfo = ns.PriceInfo, ns.PriceStory, ns.CraftInfo
local PatternLines, Verdict, Profit = ns.PatternLines, ns.Verdict, ns.Profit
local MissingText, UnpricedInfo, UnsureText = ns.MissingText, ns.UnpricedInfo, ns.UnsureText
local FillChart, NewChart, AddWant, FindWant = ns.FillChart, ns.NewChart, ns.AddWant, ns.FindWant
local ItemFromText, SearchFor, SuggestMax = ns.ItemFromText, ns.SearchFor, ns.SuggestMax

-- The Item tab: look any item up. Its price now and usually, the 14-day chart, when in the day it's
-- cheapest, what crafting it earns, what a recipe pays back, and buttons to buy or search for it.
local function ItemText(id, link)
  local lines = {}
  local function add(t) lines[#lines + 1] = t end
  local price, age, mean, avail, from, at, basis = PriceInfo(link)
  if price then
    add(format("%s: %s%s|r · %s    7-day usual: %s", basis == "n" and "Last price" or "Cheapest listed", C_GOLD, Money(price),
      BasisText(basis, at, age), Money(mean)))
    add(format("%s listed%s", avail and tostring(avail) or "?", from and (" (" .. from .. ")") or ""))
  else
    add(C_DIM .. "No price in anyone's scans yet. Scan the auction house to fill it in.|r")
  end
  local st = PriceStory(link)
  if st and st.verdict then
    add("")
    local function hex(v) return floor(v * 255 + 0.5) end
    add(format("|cff%02x%02x%02x%s|r", hex(st.color[1]), hex(st.color[2]), hex(st.color[3]), st.verdict))
  end
  if st and st.tod then add(C_DIM .. st.tod .. "|r") end
  local c = CraftInfo(id)
  if c then
    local head, why = Verdict(c)
    add("")
    add(C_GOLD .. "Crafting it:|r " .. head)
    add(why)
    if c.cost then add(format("Materials %s, sells for %s, profit %s a craft", Money(c.cost), Money(c.sell), Profit(c))) end
    local rough = UnsureText(c)
    if rough then add(rough) end
  else
    local u = UnpricedInfo(id)
    if u then
      add("")
      add(C_GOLD .. "Crafting it:|r " .. C_OK .. "~|r no profit figure yet")
      add(MissingText(u))
    end
  end
  -- A recipe item: what it teaches and how many crafts pay for it (the tooltip's lines, collected).
  local collect = { AddLine = function(_, t) if t ~= " " then add((t:gsub("^Market Ledger: teaches", C_GOLD .. "Recipe:|r teaches"))) end end, Show = function() end }
  local before = #lines
  pcall(PatternLines, collect, id)
  if #lines > before then table.insert(lines, before + 1, "") end
  return table.concat(lines, "\n")
end

local function FillItem(g)
  local m = g.item
  local id = m.itemID
  m.buy:SetEnabled(id ~= nil)
  m.search:SetShown(ns.ahOpen and id ~= nil)
  if not id then
    m.icon:Hide()
    m.name:SetText(C_DIM .. "Shift-click an item into the box above, or type its name|r")
    m.chart:Hide()
    m.body:ClearAllPoints()
    m.body:SetPoint("TOPLEFT", m.name, "BOTTOMLEFT", 0, -12)
    m.body:SetText(C_DIM .. "/ledger and shift-click an item opens it here too.|r")
    return
  end
  local name, link, _, _, _, _, _, _, _, tex = GetItemInfoCompat(id)
  link = link or ("|Hitem:" .. id .. "|h")
  m.icon:SetTexture(tex or 134400)
  m.icon:Show()
  m.name:SetText(name and ItemName(id) or ("item " .. id))
  local st = PriceStory(link)
  m.body:ClearAllPoints()
  if st then
    m.chart.title:SetText("Daily low, 14 days")
    FillChart(m.chart, st)
    m.chart:Show()
    m.body:SetPoint("TOPLEFT", m.chart, "BOTTOMLEFT", 0, -10)
  else
    m.chart:Hide()
    m.body:SetPoint("TOPLEFT", m.name, "BOTTOMLEFT", -26, -14)
  end
  local ok, text = pcall(ItemText, id, link)
  m.body:SetText(ok and text or (C_BAD .. "Something went wrong: " .. tostring(text) .. "|r"))
end

local function BuildItem(g)
  local m = CreateFrame("Frame", nil, g)
  m:SetPoint("TOPLEFT", 16, -34)
  m:SetPoint("BOTTOMRIGHT", -16, 10)
  m.box = CreateFrame("EditBox", nil, m, "InputBoxTemplate")
  m.box:SetSize(240, 20)
  m.box:SetPoint("TOPLEFT", 6, -2)
  m.box:SetAutoFocus(false)
  local go = CreateFrame("Button", nil, m, "UIPanelButtonTemplate")
  go:SetSize(80, 22)
  go:SetPoint("LEFT", m.box, "RIGHT", 8, 0)
  go:SetText("Look up")
  local hint = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("LEFT", go, "RIGHT", 10, 0)
  hint:SetText("Shift-click an item in, or type its name")
  local function lookup()
    local id = ItemFromText(m.box:GetText())
    m.box:ClearFocus()
    if not id then Print("shift-click an item into the box (or type its exact name)"); return end
    m.itemID = id
    m.box:SetText("")
    FillItem(g)
    C_Timer.After(1, function() if m:IsVisible() and m.itemID == id then FillItem(g) end end)
  end
  go:SetScript("OnClick", lookup)
  m.box:SetScript("OnEnterPressed", lookup)
  m.box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", function(text)
    if m:IsVisible() and m.box:HasFocus() and text then m.box:SetText(text); lookup() end
  end) end

  m.icon = m:CreateTexture(nil, "ARTWORK")
  m.icon:SetSize(22, 22)
  m.icon:SetPoint("TOPLEFT", 0, -34)
  m.name = m:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  m.name:SetPoint("LEFT", m.icon, "RIGHT", 6, 0)
  m.name:SetPoint("RIGHT", m, "RIGHT")
  m.name:SetJustifyH("LEFT")
  m.chart = NewChart(m, 20)
  m.chart:SetPoint("TOPLEFT", m.icon, "BOTTOMLEFT", 0, -10)
  m.chart:SetSize(570, 120)
  m.body = m:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  m.body:SetWidth(570)
  m.body:SetJustifyH("LEFT")
  m.body:SetJustifyV("TOP")
  m.body:SetSpacing(3)

  m.buy = CreateFrame("Button", nil, m, "UIPanelButtonTemplate")
  m.buy:SetSize(140, 22)
  m.buy:SetPoint("BOTTOMLEFT", 0, 2)
  m.buy:SetText("Add to buy list")
  m.buy:SetScript("OnClick", function()
    local id = m.itemID
    local max = id and SuggestMax(id)
    if not id then return end
    if not max then Print("no price for it yet: add it on the Buy list tab with the most you'll pay"); return end
    AddWant(id, max, (FindWant(id) or {}).qty or 20)
    Print(format("%s is on your buy list at up to %s each (the Buy list tab changes it).", ItemName(id), Money(max)))
  end)
  m.search = CreateFrame("Button", nil, m, "UIPanelButtonTemplate")
  m.search:SetSize(170, 22)
  m.search:SetPoint("LEFT", m.buy, "RIGHT", 8, 0)
  m.search:SetText("Search the auction house")
  m.search:SetScript("OnClick", function() if m.itemID then SearchFor({ m.itemID }) end end)
  m:Hide()
  return m
end

-- For the files loaded after this one (and, at call time, before it).
ns.BuildItem, ns.FillItem = BuildItem, FillItem
