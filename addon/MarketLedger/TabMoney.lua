-- Market Ledger: the Money tab.
local _, ns = ...
local format = string.format
local C_BAD, GetItemInfoCompat, ItemName = ns.C_BAD, ns.GetItemInfoCompat, ns.ItemName
local Money, Print, ScrollArea, MoneyLines = ns.Money, ns.Print, ns.ScrollArea, ns.MoneyLines
local AddWant, FindWant, SearchFor = ns.AddWant, ns.FindWant, ns.SearchFor
local SuggestMax = ns.SuggestMax

-- The Money tab: rows from MoneyLines. Click an item to search for it at the auction house,
-- shift-click to link it in chat, right-click to put it on the buy list.
local function MoneyRow(m)
  local row = CreateFrame("Button", nil, m.content)
  row:SetWidth(560)
  row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  row.text:SetPoint("TOPLEFT", 4, -1)
  row.text:SetPoint("RIGHT", -4, 0)
  row.text:SetJustifyH("LEFT")
  row.text:SetSpacing(2)
  local hl = row:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 0.82, 0, 0.12)
  row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  row:SetScript("OnClick", function(self, button)
    if not self.id then return end
    if button == "RightButton" then
      local max = self.limit or SuggestMax(self.id)
      if max then
        AddWant(self.id, max, (FindWant(self.id) or {}).qty or 20)
        Print(format("%s is on your buy list at up to %s each (the Buy list tab changes it).", ItemName(self.id), Money(max)))
      end
    elseif IsShiftKeyDown() then
      local _, link = GetItemInfoCompat(self.id)
      if link and ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
    elseif ns.ahOpen then
      SearchFor({ self.id })
    end
  end)
  row:SetScript("OnEnter", function(self)
    if not self.id then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(self.id)
    GameTooltip:AddLine(ns.ahOpen and "Click: search the auction house for it" or "At the auction house, click to search for it", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Right-click: add it to your buy list", 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", GameTooltip_Hide)
  return row
end

local function FillMoney(g)
  local m = g.money
  local ok, lines, craftIds = pcall(MoneyLines)
  if not ok then lines, craftIds = { { text = C_BAD .. "Something went wrong: " .. tostring(lines) .. "|r" } }, {} end
  m.craftIds = craftIds
  local y = 0
  for i, l in ipairs(lines) do
    local row = m.rows[i] or MoneyRow(m)
    m.rows[i] = row
    row.id, row.limit = l.id, l.limit
    row.text:SetFontObject(l.head and "GameFontNormal" or "GameFontHighlightSmall")
    row.text:SetText(l.text)
    row:EnableMouse(l.id ~= nil)
    local h = l.text == "" and 6 or math.max(14, (row.text:GetStringHeight() or 12) + 3)
    row:SetHeight(h)
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", 0, -y)
    row:Show()
    y = y + h
  end
  for i = #lines + 1, #m.rows do m.rows[i]:Hide() end
  m.content:SetHeight(y + 8)
  m.searchAll:SetShown(ns.ahOpen and #craftIds > 0)
end

local function BuildMoney(g)
  local m = CreateFrame("Frame", nil, g)
  m:SetPoint("TOPLEFT", 16, -34)
  m:SetPoint("BOTTOMRIGHT", -12, 10)
  m.scroll, m.content = ScrollArea(m, 0, 0, -18, 32, 560, 10)
  m.rows = {}
  m.searchAll = CreateFrame("Button", nil, m, "UIPanelButtonTemplate")
  m.searchAll:SetSize(160, 22)
  m.searchAll:SetPoint("BOTTOMLEFT", 0, 2)
  m.searchAll:SetText("Search crafting buys")
  m.searchAll:SetScript("OnClick", function() SearchFor(m.craftIds or {}) end)
  m.listButton = CreateFrame("Button", nil, m, "UIPanelButtonTemplate")
  m.listButton:SetSize(100, 22)
  m.listButton:SetPoint("BOTTOMRIGHT", 0, 2)
  m.listButton:SetText("Buy list")
  m.listButton:SetScript("OnClick", function() ns.ToggleBuyList() end)
  local hint = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  hint:SetPoint("RIGHT", m.listButton, "LEFT", -10, 0)
  hint:SetText("Right-click an item: add it to your buy list")
  m:Hide()
  return m
end

-- For the files loaded after this one (and, at call time, before it).
ns.BuildMoney, ns.FillMoney = BuildMoney, FillMoney
