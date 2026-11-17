-- Market Ledger: the Market Ledger window, its tabs, and the minimap orb.
local _, ns = ...
local ScrollArea, BuildCraft, UpdateCraftPanel = ns.ScrollArea, ns.BuildCraft, ns.UpdateCraftPanel
local BuildBuyList, CheckWants, UpdateBuyList = ns.BuildBuyList, ns.CheckWants, ns.UpdateBuyList
local BuildMoney, FillMoney, BuildItem = ns.BuildMoney, ns.FillMoney, ns.BuildItem
local FillItem, BuildCamp, FillCamp, HelpText = ns.FillItem, ns.BuildCamp, ns.FillCamp, ns.HelpText
local BuildSettings = ns.BuildSettings

-- ===========================================================================
-- The Market Ledger window: one window with tabs (Money, Buy list, Craft, Item,
-- Settings, Help), opened from the minimap orb or /ledger, and beside the auction house or a
-- profession window when one opens.
-- ===========================================================================

local SITE = "https://goblin.trading"
-- ns.guide: the window, made the first time it opens.
-- Where the window can open beside, and the saved position for each (and on its own).
local HOSTS = { ah = function() return AuctionHouseFrame end, prof = function() return ProfessionsFrame end }
local POS_KEY = { ah = "windowPosAH", prof = "windowPosProf", free = "windowPos" }

-- Defined with the window, further down (files loaded before this one reach them through ns).
local ShowSettings, OpenAtAH, OpenBeside, WindowHostClosed, ShowBuyList, ToggleBuyList

-- A window's real right and top edges in UIParent coordinates: the furthest out of the frame and
-- everything in it that's showing (a frame's own edge isn't always the visible one).
local function MeasureEdge(host)
  local ui = UIParent:GetEffectiveScale()
  local right, top
  local function look(fr, depth)
    if not fr or not fr.IsShown or not fr:IsShown() or depth > 3 then return end
    local r, t, sc = fr:GetRight(), fr:GetTop(), fr:GetEffectiveScale()
    if r and t and sc then
      r, t = r * sc / ui, t * sc / ui
      if not right or r > right then right = r end
      if not top or t > top then top = t end
    end
    for _, c in ipairs({ fr:GetChildren() }) do look(c, depth + 1) end
  end
  look(host, 0)
  return right, top
end

-- The window's tabs, in order. A text tab fills the scrolling page; a panel tab shows its own frame.
local PAGES = {
  { title = "Money", panel = "money", fill = FillMoney },
  { title = "Buy list", panel = "buylist", fill = function() UpdateBuyList(); if ns.ahOpen then CheckWants(nil, 30) end end },
  { title = "Craft", panel = "craft", fill = function() UpdateCraftPanel() end },
  { title = "Item", panel = "item", fill = FillItem },
  { title = "Camp", panel = "camp", fill = FillCamp },
  { title = "Settings", settings = true },
  { title = "Help", text = HelpText, help = true },
}
local function PageIndex(title)
  for i, p in ipairs(PAGES) do if p.title == title then return i end end
  return 1
end

local function ShowPage(i)
  local g, page = ns.guide, PAGES[i]
  g.page = i
  ns.db.windowTab = page.title
  if g.usesTabTemplate and PanelTemplates_SetTab then
    pcall(PanelTemplates_SetTab, g, i)
  else
    for j, b in ipairs(g.Tabs) do if j == i then b:LockHighlight() else b:UnlockHighlight() end end
  end
  g.scroll:SetShown(page.text ~= nil)
  g.money:SetShown(page.panel == "money")
  g.buylist:SetShown(page.panel == "buylist")
  g.craft:SetShown(page.panel == "craft")
  g.item:SetShown(page.panel == "item")
  g.camp:SetShown(page.panel == "camp")
  if page.fill then
    page.fill(g)
    -- Item names load in the background: fill again once they're in.
    C_Timer.After(1.5, function() if g:IsShown() and g.page == i then page.fill(g) end end)
  end
  g.settings:SetShown(page.settings == true)
  g.urlRow:SetShown(page.help == true)
  g.scroll:SetPoint("BOTTOMRIGHT", -30, page.help and 40 or 12)
  if page.text then
    g.body:SetFontObject(page.small and "GameFontHighlightSmall" or "GameFontHighlight")
    g.body:SetText(page.text())
    g.content:SetHeight(g.body:GetStringHeight() + 12)
    g.scroll:SetVerticalScroll(0)
  end
end

-- A tab along the window's bottom edge, in Blizzard's style where the client has it.
local function NewTab(g, i, title)
  local name = g:GetName() .. "Tab" .. i
  for _, tmpl in ipairs({ "PanelTabButtonTemplate", "CharacterFrameTabButtonTemplate" }) do
    local ok, b = pcall(CreateFrame, "Button", name, g, tmpl)
    if ok and b then
      b:SetText(title)
      if PanelTemplates_TabResize then pcall(PanelTemplates_TabResize, b, 0) end
      return b, tmpl == "PanelTabButtonTemplate" and 3 or -15, true
    end
  end
  local b = CreateFrame("Button", name, g, "UIPanelButtonTemplate")
  b:SetSize(110, 24)
  b:SetText(title)
  return b, 2, false
end

local function CreateGuide()
  local g = CreateFrame("Frame", "MarketLedgerFrame", UIParent, "BasicFrameTemplateWithInset")
  g:SetSize(620, 480)
  g:SetPoint("CENTER")
  g:SetMovable(true)
  g:EnableMouse(true)
  g:SetClampedToScreen(true)
  g:RegisterForDrag("LeftButton")
  g:SetScript("OnDragStart", g.StartMoving)
  g:SetScript("OnDragStop", function()
    g:StopMovingOrSizing()
    -- Beside the auction house, beside professions and on its own are remembered separately.
    ns.db[POS_KEY[g.context] or "windowPos"] = { g:GetLeft(), g:GetTop() }
  end)
  g:SetFrameStrata("HIGH")
  tinsert(UISpecialFrames, "MarketLedgerFrame") -- Escape closes it

  local title = g:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", 0, -5)
  title:SetText("Market Ledger")

  g.Tabs = {}
  for i, page in ipairs(PAGES) do
    local b, gap, templated = NewTab(g, i, page.title)
    b:SetID(i)
    if i == 1 then b:SetPoint("TOPLEFT", g, "BOTTOMLEFT", 12, 2)
    else b:SetPoint("LEFT", g.Tabs[i - 1], "RIGHT", gap, 0) end
    b:SetScript("OnClick", function() ShowPage(i) end)
    g.Tabs[i] = b
    g.usesTabTemplate = templated
  end
  if g.usesTabTemplate and PanelTemplates_SetNumTabs then pcall(PanelTemplates_SetNumTabs, g, #PAGES) end

  -- Text tabs: a scrolling page.
  g.scroll, g.content = ScrollArea(g, 16, -34, -30, 12, 570, 400)
  g.body = g.content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  g.body:SetPoint("TOPLEFT", 0, -2)
  g.body:SetWidth(565)
  g.body:SetJustifyH("LEFT")
  g.body:SetJustifyV("TOP")
  g.body:SetSpacing(2)

  -- Help: the website address, ready to copy.
  g.urlRow = CreateFrame("Frame", nil, g)
  g.urlRow:SetPoint("BOTTOMLEFT", 16, 10)
  g.urlRow:SetPoint("BOTTOMRIGHT", -16, 10)
  g.urlRow:SetHeight(24)
  local label = g.urlRow:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("LEFT")
  label:SetText("Website:")
  g.url = CreateFrame("EditBox", nil, g.urlRow, "InputBoxTemplate")
  g.url:SetSize(220, 22)
  g.url:SetPoint("LEFT", label, "RIGHT", 12, 0)
  g.url:SetAutoFocus(false)
  g.url:SetText(SITE)
  g.url:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
  g.url:SetScript("OnTextChanged", function(self, user) if user then self:SetText(SITE); self:HighlightText() end end)
  g.url:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  local copy = g.urlRow:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  copy:SetPoint("LEFT", g.url, "RIGHT", 8, 0)
  copy:SetText("Click it, then Ctrl-C (Cmd-C on a Mac)")

  g.money = BuildMoney(g)
  g.buylist = BuildBuyList(g)
  g.craft = BuildCraft(g)
  g.item = BuildItem(g)
  g.camp = BuildCamp(g)

  g.settings = BuildSettings(g)
  g.settings:SetPoint("TOPLEFT", 18, -36)
  g.settings:SetPoint("BOTTOMRIGHT", -18, 12)
  g.settings:Hide()

  g:SetScript("OnShow", function() ShowPage(g.page or PageIndex(ns.db.windowTab)) end)
  g:Hide()
  return g
end

-- Where the window goes: a spot you dragged it to (beside the auction house, beside professions
-- and on its own are remembered separately), else just right of the window it opened beside, else
-- the middle of the screen. Returns false when that window isn't laid out yet.
local function PlaceWindow(g)
  g:ClearAllPoints()
  local pos = ns.db[POS_KEY[g.context] or "windowPos"]
  if type(pos) == "table" and pos[1] and pos[2] then
    g:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos[1], pos[2])
    return true
  end
  local host = HOSTS[g.context] and HOSTS[g.context]()
  if host then
    local right, top = MeasureEdge(host)
    if right and top then
      g:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", right + 8, top)
      return true
    end
  end
  g:SetPoint("CENTER")
  return HOSTS[g.context] == nil
end

-- Open the window on a tab (by title), or on the last one used.
local function OpenWindow(tab)
  ns.guide = ns.guide or CreateGuide()
  if tab then ns.guide.page = PageIndex(tab) end
  if ns.guide:IsShown() then
    ShowPage(ns.guide.page)
  else
    ns.guide.context, ns.guide.auto = "free", nil
    PlaceWindow(ns.guide)
    ns.guide:Show()
  end
  ns.guide:Raise()
end

-- The auction house or a profession window opened: the window opens beside it on a tab (already
-- open, it just turns to that tab). It closes with that window if it opened itself.
OpenBeside = function(context, tab)
  ns.guide = ns.guide or CreateGuide()
  local i = PageIndex(tab)
  if ns.guide:IsShown() then ShowPage(i); return end
  ns.guide.context, ns.guide.auto = context, true
  ns.guide.page = i
  if not PlaceWindow(ns.guide) then
    C_Timer.After(0.3, function() if ns.guide:IsShown() and ns.guide.context == context then PlaceWindow(ns.guide) end end)
  end
  ns.guide:Show()
end
OpenAtAH = function(tab) OpenBeside("ah", tab or "Money") end

WindowHostClosed = function(context)
  if not ns.guide then return end
  if ns.guide.auto and ns.guide.context == context then
    ns.guide:Hide()
    ns.guide.auto = nil
  elseif ns.guide:IsShown() then
    ShowPage(ns.guide.page)
  end
end

local function ToggleGuide()
  ns.guide = ns.guide or CreateGuide()
  if ns.guide:IsShown() then ns.guide:Hide() else OpenWindow() end
end

ShowSettings = function() OpenWindow("Settings") end
ShowBuyList = function() OpenWindow("Buy list") end

-- /ledger [item]: the Item tab, showing it.
local function ShowItem(id)
  ns.guide = ns.guide or CreateGuide()
  ns.guide.item.itemID = id
  OpenWindow("Item")
  C_Timer.After(1, function() if ns.guide.item:IsVisible() and ns.guide.item.itemID == id then FillItem(ns.guide) end end)
end
ToggleBuyList = ShowBuyList

-- The minimap orb: drag it around the minimap's edge; click to open the guide.
local function PlaceOrb()
  local a = math.rad(ns.db.minimap.angle or 200)
  local r = (Minimap:GetWidth() / 2) + 10
  ns.orb:ClearAllPoints()
  ns.orb:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

local function CreateOrb()
  ns.orb = CreateFrame("Button", "MarketLedgerMinimapButton", Minimap)
  ns.orb:SetSize(31, 31)
  ns.orb:SetFrameStrata("MEDIUM")
  ns.orb:SetFrameLevel(8)
  ns.orb:RegisterForClicks("AnyUp")
  ns.orb:RegisterForDrag("LeftButton")
  ns.orb:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local bg = ns.orb:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = ns.orb:CreateTexture(nil, "ARTWORK")
  icon:SetSize(18, 18)
  icon:SetTexture("Interface\\Icons\\INV_Misc_Book_09")
  icon:SetPoint("TOPLEFT", 7, -6)
  ns.orb.icon = icon
  local border = ns.orb:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")

  ns.orb:SetScript("OnClick", function(_, button) if button == "RightButton" then ShowSettings() else ToggleGuide() end end)
  ns.orb:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local cx, cy = GetCursorPosition()
      local scale = Minimap:GetEffectiveScale()
      ns.db.minimap.angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
      PlaceOrb()
    end)
  end)
  ns.orb:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  ns.orb:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Market Ledger")
    local f = MARKETLEDGER_FEED
    if type(f) == "table" and f.generated then
      GameTooltip:AddLine("Guild prices from " .. date("%b %d %H:%M", f.generated), 1, 1, 1)
    else
      GameTooltip:AddLine("No guild prices yet", 1, 0.82, 0)
    end
    GameTooltip:AddLine("Click: open Market Ledger", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Right-click: settings (hide panels)", 0.6, 0.6, 0.6)
    GameTooltip:AddLine("Drag: move around the minimap", 0.6, 0.6, 0.6)
    GameTooltip:Show()
  end)
  ns.orb:SetScript("OnLeave", GameTooltip_Hide)
  PlaceOrb()
  ns.orb:SetShown(not ns.db.minimap.hide)
end

-- For the files loaded after this one (and, at call time, before it).
ns.CreateOrb, ns.OpenAtAH, ns.OpenBeside = CreateOrb, OpenAtAH, OpenBeside
ns.OpenWindow, ns.ShowBuyList, ns.ShowItem = OpenWindow, ShowBuyList, ShowItem
ns.ShowSettings, ns.ToggleBuyList, ns.ToggleGuide = ShowSettings, ToggleBuyList, ToggleGuide
ns.WindowHostClosed = WindowHostClosed
