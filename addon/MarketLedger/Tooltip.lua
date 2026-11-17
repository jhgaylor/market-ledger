-- Market Ledger: price charts on item tooltips and in the auction house.
local _, ns = ...
local Money, PriceStory, PatternLines, BasisText = ns.Money, ns.PriceStory, ns.PatternLines, ns.BasisText

-- ===========================================================================
-- Price history on item tooltips: the last 14 days' lows as a little bar
-- chart under the tooltip, today against the usual price, and (once scans
-- cover enough hours) when in the day it's cheapest.
-- ===========================================================================

-- A 14-bar chart frame: daily lows, today's bar gold, a green line at the usual price.
local function LayoutChart(c)
  if not c or not c.values then return end
  local w, h = c:GetWidth(), c:GetHeight()
  local left, right, top, bottom = 8, 8, c.top or 18, 14
  local pw, ph = w - left - right, h - top - bottom
  if pw <= 20 or ph <= 4 then return end
  local n = #c.bars
  local slot = pw / n
  local lo, hi = c.lo, c.hi
  local function y(v) return hi == lo and ph / 2 or (v - lo) / (hi - lo) * ph end
  for i, bar in ipairs(c.bars) do
    local v = c.values[i]
    bar:ClearAllPoints()
    if v then
      bar:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", left + (i - 1) * slot + 1, bottom)
      bar:SetSize(math.max(slot - 2, 1), math.max(y(v), 2))
      if i == n then bar:SetColorTexture(1, 0.82, 0, 0.95) else bar:SetColorTexture(0.45, 0.6, 0.8, 0.85) end
      bar:Show()
    else
      bar:Hide()
    end
  end
  if c.usualValue and c.usualValue >= lo then
    c.usual:ClearAllPoints()
    c.usual:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", left, bottom + math.min(y(c.usualValue), ph))
    c.usual:SetSize(pw, 1)
    c.usual:Show()
  else
    c.usual:Hide()
  end
end

local function NewChart(parent, top)
  local c = CreateFrame("Frame", nil, parent)
  c.top = top
  local bg = c:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0.03, 0.03, 0.06, 0.92)
  c.bars = {}
  for i = 1, 14 do c.bars[i] = c:CreateTexture(nil, "ARTWORK") end
  c.usual = c:CreateTexture(nil, "OVERLAY")
  c.usual:SetColorTexture(0.25, 1, 0.25, 0.9)
  c.title = c:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  c.title:SetPoint("TOPLEFT", 8, -4)
  c.range = c:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  c.range:SetPoint("TOPRIGHT", -8, -4)
  c.foot = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.foot:SetPoint("BOTTOMLEFT", 8, 2)
  c.foot:SetText("2 weeks ago")
  c.footR = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  c.footR:SetPoint("BOTTOMRIGHT", -8, 2)
  c.footR:SetText("|cffffd100today|r  |cff40ff407-day usual|r")
  c:SetScript("OnSizeChanged", LayoutChart)
  return c
end

local function FillChart(c, st)
  c.values, c.lo, c.hi, c.usualValue = st.values, st.lo * 0.85, st.hi, st.usual
  c.range:SetText(Money(st.lo) .. " - " .. Money(st.hi))
  LayoutChart(c)
end

-- ns.tipChart: the chart under GameTooltip, made the first time it's needed.
local function PriceHistoryLines(tooltip, link)
  local st = PriceStory(link)
  if not st then return end
  if st.verdict and not ns.db.tipHidden then
    tooltip:AddLine(" ")
    -- "12g 40s · full scan 3h ago": what the price is and how old, the age coloured by how fresh.
    tooltip:AddLine("Market Ledger: " .. Money(st.now) .. (st.at and (" · " .. BasisText(st.basis, st.at)) or " now"), 1, 0.82, 0)
    tooltip:AddLine("  " .. st.verdict, st.color[1], st.color[2], st.color[3], true)
  end
  if st.tod and not ns.db.tipHidden then tooltip:AddLine("  " .. st.tod, 0.8, 0.8, 0.8) end
  if tooltip ~= GameTooltip or ns.db.chartHidden then return end
  if not ns.tipChart then
    ns.tipChart = NewChart(GameTooltip)
    ns.tipChart:SetHeight(78)
    ns.tipChart:SetFrameStrata("TOOLTIP")
    ns.tipChart.title:SetText("Market Ledger: daily low, 14 days")
    GameTooltip:HookScript("OnHide", function() ns.tipChart:Hide() end)
    GameTooltip:HookScript("OnTooltipCleared", function() ns.tipChart:Hide() end)
  end
  local c = ns.tipChart
  -- Below the tooltip, or above it when it sits near the bottom of the screen.
  local function place()
    c:ClearAllPoints()
    local bottom = GameTooltip:GetBottom()
    if bottom and bottom * GameTooltip:GetEffectiveScale() < (c:GetHeight() + 10) * c:GetEffectiveScale() then
      c:SetPoint("BOTTOMLEFT", GameTooltip, "TOPLEFT", 0, -2)
      c:SetPoint("BOTTOMRIGHT", GameTooltip, "TOPRIGHT", 0, -2)
    else
      c:SetPoint("TOPLEFT", GameTooltip, "BOTTOMLEFT", 0, 2)
      c:SetPoint("TOPRIGHT", GameTooltip, "BOTTOMRIGHT", 0, 2)
    end
    FillChart(c, st)
  end
  place()
  c:Show()
  C_Timer.After(0, function() if c:IsShown() then place() end end)
end

-- The same chart in the auction house's commodity buy screen, under the Buy button, priced against
-- the cheapest listing on the screen right now.
-- ns.ahChart: the chart in the commodity buy screen, made the first time it's needed.
local function UpdateAHChart(itemID)
  local f = AuctionHouseFrame and AuctionHouseFrame.CommoditiesBuyFrame
  if not f then return end
  local host = f.BuyDisplay or f
  if not ns.ahChart then
    ns.ahChart = NewChart(host, 52)
    if host.BuyButton then
      -- From under the Buy button to the bottom of the panel, the panel's width.
      ns.ahChart:SetPoint("TOP", host.BuyButton, "BOTTOM", 0, -12)
      ns.ahChart:SetPoint("BOTTOM", host, "BOTTOM", 0, 10)
      ns.ahChart:SetWidth(math.max((host:GetWidth() or 300) - 20, 200))
    else
      ns.ahChart:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 10, 10)
      ns.ahChart:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -10, 10)
      ns.ahChart:SetHeight(130)
    end
    ns.ahChart.verdict = ns.ahChart:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ns.ahChart.verdict:SetPoint("TOPLEFT", 8, -19)
    ns.ahChart.verdict:SetPoint("TOPRIGHT", -8, -19)
    ns.ahChart.verdict:SetJustifyH("LEFT")
    ns.ahChart.tod = ns.ahChart:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    ns.ahChart.tod:SetPoint("TOPLEFT", 8, -33)
    ns.ahChart.tod:SetPoint("TOPRIGHT", -8, -33)
    ns.ahChart.tod:SetJustifyH("LEFT")
    f:HookScript("OnHide", function() ns.ahChart:Hide() end)
  end
  if ns.db.ahChartHidden then ns.ahChart:Hide(); return end
  if not itemID and f.GetItemID then itemID = f:GetItemID() end
  if not itemID and host.GetItemID then itemID = host:GetItemID() end
  if not itemID or not f:IsShown() then ns.ahChart:Hide(); return end
  local now
  local r = C_AuctionHouse and C_AuctionHouse.GetCommoditySearchResultInfo and C_AuctionHouse.GetCommoditySearchResultInfo(itemID, 1)
  if r and r.unitPrice then now = r.unitPrice end
  local st = PriceStory("item:" .. itemID, now)
  local c = ns.ahChart
  if not st then
    c.values = nil
    for _, bar in ipairs(c.bars) do bar:Hide() end
    c.usual:Hide()
    c.title:SetText("Market Ledger")
    c.range:SetText("")
    c.verdict:SetText("Not enough price history yet for this item.")
    c.tod:SetText("")
    c:Show()
    return
  end
  c.title:SetText("Market Ledger: " .. Money(st.now) .. " now, daily low over 14 days")
  c.verdict:SetText(st.verdict or "")
  if st.color then c.verdict:SetTextColor(st.color[1], st.color[2], st.color[3]) end
  c.tod:SetText(st.tod or "No time-of-day pattern yet: needs more scans across the day.")
  c:Show()
  FillChart(c, st)
end

local function OnItemTooltip(tooltip, data)
  if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
  local link
  if tooltip.GetItem then link = select(2, tooltip:GetItem()) end
  local id = (data and data.id) or (link and tonumber(link:match("item:(%d+)")))
  link = link or (id and ("item:" .. id))
  pcall(PriceHistoryLines, tooltip, link)
  if not ns.db.recipeTipHidden then pcall(PatternLines, tooltip, id) end
  tooltip:Show()
end

local function HookPatternTooltips()
  if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip)
  elseif GameTooltip and GameTooltip.HookScript then
    GameTooltip:HookScript("OnTooltipSetItem", function(tooltip) OnItemTooltip(tooltip, nil) end)
  end
end

-- For the files loaded after this one (and, at call time, before it).
ns.FillChart, ns.HookPatternTooltips, ns.NewChart = FillChart, HookPatternTooltips, NewChart
ns.UpdateAHChart = UpdateAHChart
