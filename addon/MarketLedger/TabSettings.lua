-- Market Ledger: the Settings tab and the game's Options > AddOns page.
local _, ns = ...
local TagRow, taggedRows = ns.TagRow, ns.taggedRows

-- ===========================================================================
-- Settings: a switch for each thing Market Ledger shows. On the guide's
-- Settings page, in the game's Options > AddOns, and behind the gear on each panel.
-- ===========================================================================

-- ns.orb: the minimap button (Window.lua).
local SETTINGS = {
  { key = "craftPanelHidden", label = "Open with professions", note = "This window opens beside the profession window on the Craft tab, and closes with it",
    apply = function(on)
      if on then if ProfessionsFrame and ProfessionsFrame:IsShown() then ns.OpenBeside("prof", "Craft") end
      elseif ns.guide and ns.guide.auto and ns.guide.context == "prof" then ns.guide:Hide() end
    end },
  { key = "tagsHidden", label = "Profit tags on the recipe list", note = "+12s / -3s at the right of each recipe",
    apply = function() for frame in pairs(taggedRows) do pcall(TagRow, frame, frame.mlNode) end end },
  { key = "buyPanelHidden", label = "Open with the auction house", note = "This window opens beside it on the Money tab, and closes with it",
    apply = function(on) if on then if ns.ahOpen then ns.OpenAtAH() end elseif ns.guide and ns.guide.auto then ns.guide:Hide() end end },
  { key = "buyListManual", label = "Open on the buy list when it has items", note = "At the auction house. Checking its prices holds up posting for a few seconds" },
  { key = "tipHidden", label = "Price advice on item tooltips", note = "Price now against the 7-day usual, and the cheapest time of day" },
  { key = "recipeTipHidden", label = "Recipe lines on recipe tooltips", note = "What a pattern or plan teaches, its profit, and how many crafts pay for it" },
  { key = "chartHidden", label = "Price chart on item tooltips", note = "The last 14 days' lows under the tooltip",
    apply = function(on) if not on and ns.tipChart then ns.tipChart:Hide() end end },
  { key = "ahChartHidden", label = "Price chart in the auction house", note = "Under the Buy button when you buy materials",
    apply = function(on) if not on and ns.ahChart then ns.ahChart:Hide() end end },
  { key = "drainAlertOff", label = "Alert when a market you can supply sells out", note = "A chat line and a warning when you log in or /reload, once per market, for things this character can craft" },
  { key = "answerOff", label = "Answer guild price checks", note = "Reply when someone types ? and an item (only one player with Market Ledger replies)" },
  { key = "minimap", label = "Minimap button", note = "Without it, /ledger opens the Market Ledger window",
    apply = function(on) if ns.orb then ns.orb:SetShown(on) end end },
  { key = "watchOn", optIn = true, label = "Watch prices at the auction house", note = "Off by default. Re-search up to 15 materials and crafts every few minutes while it's open, so the website can estimate sales. Waits while you search, post or buy" },
}

local function SettingOn(s)
  if s.key == "minimap" then return not ns.db.minimap.hide end
  if s.optIn then return ns.db[s.key] == true end -- off unless switched on (its key says so)
  return not ns.db[s.key]
end

local function SetSetting(s, on)
  if s.key == "minimap" then ns.db.minimap.hide = not on or nil
  elseif s.optIn then ns.db[s.key] = on or nil
  else ns.db[s.key] = not on or nil end
  if s.apply then pcall(s.apply, on) end
end

-- The switches, built into any parent (the guide page and the game's options each get a set).
local function BuildSettings(parent)
  local box = CreateFrame("Frame", nil, parent)
  local head = box:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  head:SetPoint("TOPLEFT")
  head:SetPoint("RIGHT")
  head:SetJustifyH("LEFT")
  head:SetText("Untick anything you don't want to see. Changes apply right away.")
  box.checks = {}
  for i, s in ipairs(SETTINGS) do
    local cb = CreateFrame("CheckButton", nil, box, "UICheckButtonTemplate")
    cb:SetSize(26, 26)
    cb:SetPoint("TOPLEFT", 0, -24 - (i - 1) * 36)
    local label = box:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOPLEFT", cb, "TOPRIGHT", 4, -2)
    label:SetText(s.label)
    if s.note then
      local note = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
      note:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -2)
      note:SetPoint("RIGHT", box, "RIGHT")
      note:SetJustifyH("LEFT")
      note:SetText(s.note)
    end
    cb:SetScript("OnClick", function(self) SetSetting(s, self:GetChecked() and true or false) end)
    box.checks[i] = cb
  end
  box:SetScript("OnShow", function()
    for i, s in ipairs(SETTINGS) do box.checks[i]:SetChecked(SettingOn(s)) end
  end)
  return box
end

-- The same switches in the game's Options > AddOns list, where the client has one.
local function RegisterOptions()
  local panel = CreateFrame("Frame")
  panel.name = "Market Ledger"
  local title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 16, -16)
  title:SetText("Market Ledger")
  local box = BuildSettings(panel)
  box:SetPoint("TOPLEFT", 16, -44)
  box:SetPoint("BOTTOMRIGHT", -16, 16)
  if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
    Settings.RegisterAddOnCategory(Settings.RegisterCanvasLayoutCategory(panel, "Market Ledger"))
  elseif InterfaceOptions_AddCategory then
    InterfaceOptions_AddCategory(panel)
  end
end

-- For the files loaded after this one (and, at call time, before it).
ns.BuildSettings, ns.RegisterOptions = BuildSettings, RegisterOptions
