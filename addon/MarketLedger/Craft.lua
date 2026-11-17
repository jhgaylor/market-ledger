-- Market Ledger: the Craft tab and the profession window hooks.
local _, ns = ...
local floor, format = math.floor, string.format
local C_BAD, C_DIM, C_GOLD, C_GOOD, C_OK = ns.C_BAD, ns.C_DIM, ns.C_GOLD, ns.C_GOOD, ns.C_OK
local ItemName, Money, ScrollArea, CraftInfo = ns.ItemName, ns.Money, ns.ScrollArea, ns.CraftInfo
local FROM_TEXT, Signed, SourceLine, Verdict = ns.FROM_TEXT, ns.Signed, ns.SourceLine, ns.Verdict
local MissingText, Profit, UnpricedInfo, UnsureText = ns.MissingText, ns.Profit, ns.UnpricedInfo, ns.UnsureText

-- What the open profession can make: learned recipes and their output item.
local function OpenRecipes()
  local T, out = C_TradeSkillUI, {}
  if not T or not T.GetAllRecipeIDs then return out end
  for _, id in ipairs(T.GetAllRecipeIDs()) do
    local info = T.GetRecipeInfo(id)
    if info and info.learned then
      local s = T.GetRecipeSchematic(id, false)
      if s and s.outputItemID then out[#out + 1] = { recipeID = id, item = s.outputItemID, name = info.name } end
    end
  end
  return out
end

-- The Craft tab: the selected recipe's numbers, and the best things to make.
local craftPanel, craftRecipe

local function FillCraftPanel()
  local lines = {}
  local T = C_TradeSkillUI
  local profOpen = ProfessionsFrame and ProfessionsFrame:IsShown()
  local s = profOpen and craftRecipe and T and T.GetRecipeSchematic(craftRecipe, false)
  local item = s and s.outputItemID
  if item then
    local c = CraftInfo(item)
    local head, why = Verdict(c)
    local u = not c and UnpricedInfo(item)
    craftPanel.verdict:SetText(((c and c.approx) or u) and (C_OK .. "~|r " .. head) or head)
    lines[#lines + 1] = u and MissingText(u) or why
    if u then
      lines[#lines + 1] = ""
      if u.sell then lines[#lines + 1] = "Sells for " .. Money(u.sell) .. " each" end
      if u.cost and u.cost > 0 then lines[#lines + 1] = "Materials at least " .. Money(u.cost) .. " (without the ones above)" end
    end
    local rough = UnsureText(c)
    if rough then lines[#lines + 1] = rough end
    if c then
      lines[#lines + 1] = ""
      lines[#lines + 1] = format("Sells for %s each%s", Money(c.sell),
        c.qty ~= 1 and format(", about %g a craft (the recipe's average)", c.qty) or "")
      lines[#lines + 1] = "Materials " .. Money(c.cost) .. ":"
      for _, m in ipairs(c.mats) do
        lines[#lines + 1] = format("  %s× %s  %s%s %s", m.qty, ItemName(m.id), m.unsure and (C_OK .. "~|r") or "", Money(m.unit),
          C_DIM .. "(" .. (FROM_TEXT[m.from] or "?") .. (m.unsure and (", " .. m.unsure .. C_DIM) or "") .. ")|r")
      end
      lines[#lines + 1] = "Profit per craft: " .. ((c.profit or 0) >= 0 and C_GOOD or C_BAD) .. Profit(c) .. "|r"
      if c.supply then lines[#lines + 1] = format("Usually %d up%s", c.supply, c.listed and "" or ", none listed now") end
    end
  else
    craftPanel.verdict:SetText(C_DIM .. (profOpen and "Pick a recipe" or "Open a profession to see a recipe's numbers") .. "|r")
  end
  -- The best things this profession (or, with none open, any of this character's) can make now.
  local best, seen = {}, {}
  local function consider(item)
    local c = item and not seen[item] and CraftInfo(item)
    seen[item or 0] = true
    if c and not c.cooldown and (c.profit or 0) > 0 then best[#best + 1] = { r = { item = item }, c = c } end
  end
  if profOpen then
    for _, r in ipairs(OpenRecipes()) do consider(r.item) end
  else
    for _, prof in pairs(ns.db.chars[ns.charKey] or {}) do
      for _, r in ipairs(prof.recipes or {}) do consider(r.out) end
    end
  end
  table.sort(best, function(a, b)
    if a.c.steady ~= b.c.steady then return a.c.steady end
    return a.c.profit > b.c.profit
  end)
  lines[#lines + 1] = ""
  lines[#lines + 1] = C_GOLD .. (profOpen and "Best you can make right now:" or "Best of all your recipes right now:") .. "|r"
  if #best == 0 then lines[#lines + 1] = C_DIM .. "Nothing you know turns a profit at today's prices.|r" end
  for i = 1, math.min(6, #best) do
    local b = best[i]
    lines[#lines + 1] = format("%s  %s%s|r%s", ItemName(b.r.item), C_GOOD, Profit(b.c), b.c.steady and "" or C_DIM .. " slow|r")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = SourceLine()
  craftPanel.body:SetText(table.concat(lines, "\n"))
end

-- Never leave the panel blank: if something goes wrong, say what.
local function UpdateCraftPanel()
  if not craftPanel or not craftPanel:IsVisible() then return end
  local ok, err = pcall(FillCraftPanel)
  if not ok then
    craftPanel.verdict:SetText(C_BAD .. "Something went wrong|r")
    craftPanel.body:SetText("Market Ledger couldn't work this recipe out:\n" .. tostring(err) .. "\n\nPlease send a screenshot of this.")
  end
  craftPanel:SetHeight((craftPanel.body:GetStringHeight() or 0) + 50)
end

-- A small profit tag on each row of the recipe list.
local taggedRows = setmetatable({}, { __mode = "k" })
local function TagRow(frame, node)
  if not frame or not node or not node.GetData then return end
  taggedRows[frame], frame.mlNode = true, node
  local data = node:GetData()
  local info = data and data.recipeInfo
  if not frame.mlTag then
    frame.mlTag = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    frame.mlTag:SetPoint("RIGHT", frame, "RIGHT", -6, 0)
  end
  local text = ""
  if info and info.learned and info.recipeID and not ns.db.tagsHidden then
    local s = C_TradeSkillUI.GetRecipeSchematic(info.recipeID, false)
    local c = s and s.outputItemID and CraftInfo(s.outputItemID)
    if c and c.profit then
      local amt = math.abs(c.profit)
      local short = amt >= 10000 and floor(amt / 10000) .. "g" or amt >= 100 and floor(amt / 100) .. "s" or amt .. "c"
      text = (c.approx and "~" or "") .. (c.profit > 0 and (c.steady and C_GOOD or C_OK) .. "+" or C_BAD .. "-") .. short .. "|r"
    elseif s and s.outputItemID and UnpricedInfo(s.outputItemID) then
      text = C_DIM .. "?|r" -- a material has no guild price yet
    end
  end
  frame.mlTag:SetText(text)
end

-- The profession window loads on demand: once it exists, follow its selected recipe for the Craft
-- tab, tag its recipe list, and open the Market Ledger window beside it.
local hookedProfessions = false
local function HookProfessions()
  if hookedProfessions or not ProfessionsFrame or not ProfessionsFrame.CraftingPage then return end
  local page = ProfessionsFrame.CraftingPage
  local form = page.SchematicForm
  if not form then return end
  hookedProfessions = true

  -- Follow the selected recipe: the form's Init hook, and a light check (only while the
  -- profession window is up) in case a selection doesn't go through Init.
  local function Selected()
    local ok, info = pcall(form.GetRecipeInfo, form)
    return ok and info and info.recipeID or nil
  end
  local watch = CreateFrame("Frame", nil, ProfessionsFrame)
  local elapsed = 0
  watch:SetScript("OnUpdate", function(_, dt)
    elapsed = elapsed + dt
    if elapsed < 0.3 then return end
    elapsed = 0
    local id = Selected()
    if id ~= craftRecipe then craftRecipe = id; UpdateCraftPanel() end
  end)
  hooksecurefunc(form, "Init", function(_, recipeInfo)
    craftRecipe = recipeInfo and recipeInfo.recipeID or Selected()
    UpdateCraftPanel()
  end)
  local function opened()
    craftRecipe = Selected()
    if not ns.db.craftPanelHidden then ns.OpenBeside("prof", "Craft") else UpdateCraftPanel() end
  end
  ProfessionsFrame:HookScript("OnShow", opened)
  ProfessionsFrame:HookScript("OnHide", function() ns.WindowHostClosed("prof") end)
  local box = page.RecipeList and page.RecipeList.ScrollBox
  if box and ScrollUtil and ScrollUtil.AddAcquiredFrameCallback then
    ScrollUtil.AddAcquiredFrameCallback(box, function(_, frame, node) pcall(TagRow, frame, node) end, watch, true)
  end
  if ProfessionsFrame:IsShown() then opened() end
end

-- The Craft tab: a scrolling page; craftPanel is its content, filled by UpdateCraftPanel.
local function BuildCraft(g)
  local m = CreateFrame("Frame", nil, g)
  m:SetPoint("TOPLEFT", 16, -34)
  m:SetPoint("BOTTOMRIGHT", -12, 10)
  local f
  m.scroll, f = ScrollArea(m, 0, 0, -18, 0, 560, 200)
  f.verdict = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.verdict:SetPoint("TOPLEFT", 0, -2)
  f.verdict:SetWidth(550)
  f.verdict:SetJustifyH("LEFT")
  f.body = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.body:SetPoint("TOPLEFT", f.verdict, "BOTTOMLEFT", 0, -8)
  f.body:SetWidth(550)
  f.body:SetJustifyH("LEFT")
  f.body:SetJustifyV("TOP")
  f.body:SetSpacing(3)
  craftPanel = f
  m:Hide()
  return m
end

-- For the files loaded after this one (and, at call time, before it).
ns.BuildCraft, ns.HookProfessions, ns.TagRow = BuildCraft, HookProfessions, TagRow
ns.UpdateCraftPanel, ns.taggedRows = UpdateCraftPanel, taggedRows
