-- Market Ledger: /ledger.
local _, ns = ...
local format = string.format
local ItemName, Money, Print, AddWant = ns.ItemName, ns.Money, ns.Print, ns.AddWant
local ParseMoney, RefreshBuy, RemoveWant = ns.ParseMoney, ns.RefreshBuy, ns.RemoveWant
local Wants, OpenAtAH, OpenBeside, OpenWindow = ns.Wants, ns.OpenAtAH, ns.OpenBeside, ns.OpenWindow
local ShowBuyList, ShowItem, ShowSettings = ns.ShowBuyList, ns.ShowItem, ns.ShowSettings
local ToggleGuide = ns.ToggleGuide

SLASH_MARKETLEDGER1 = "/ledger"
SlashCmdList.MARKETLEDGER = function(msg)
  local link = msg and msg:match("|c[^|]*|Hitem:.-|h|r")
  if msg and strtrim(msg):lower() == "panel reset" then
    ns.db.windowPosProf, ns.db.craftPanelHidden = nil, nil
    Print("Market Ledger will open right beside the profession window again.")
    return
  end
  local lower = msg and strtrim(msg):lower() or ""
  if lower == "settings" or lower == "options" or lower == "config" or lower == "hide" then
    ShowSettings()
    return
  end
  if lower == "want" or lower == "wants" or lower == "list" then
    ShowBuyList()
    return
  end
  if lower == "camp" or lower == "camps" or lower == "party" then
    OpenWindow("Camp")
    return
  end
  if lower == "want list" then
    local wants = Wants()
    if #wants == 0 then Print("your buy list is empty. /ledger want [item] 60c 200 adds to it (shift-click the item in).") end
    for _, w in ipairs(wants) do Print(format("%s: up to %d at %s or less each", ItemName(w.id), w.qty, Money(w.max))) end
    return
  end
  if lower == "want clear" then
    ns.db.wants = {}
    Print("buy list cleared.")
    RefreshBuy()
    return
  end
  if lower:match("^want ") then
    local id = link and tonumber(link:match("item:(%d+)"))
    local rest = (link and msg:gsub(link:gsub("%p", "%%%0"), "", 1) or msg):gsub("^%s*[Ww]ant%s*", "")
    if id and strtrim(rest):lower() == "off" then
      RemoveWant(id)
      Print(ItemName(id) .. " is off your buy list.")
      RefreshBuy()
      return
    end
    local qty = tonumber(rest:match("(%d+)%s*$") or "")
    if qty then rest = rest:gsub("%d+%s*$", "") end
    local max = ParseMoney(rest)
    if not id or not max then
      Print("usage: /ledger want [item] 60c 200 (shift-click the item in; the price is the most you'll pay each)")
      return
    end
    AddWant(id, max, qty or 20)
    Print(format("%s added: up to %d at %s or less each. It's checked whenever you open the auction house.", ItemName(id), qty or 20, Money(max)))
    RefreshBuy()
    return
  end
  if msg and strtrim(msg):lower() == "chart off" then
    ns.db.chartHidden, ns.db.ahChartHidden = true, true
    if ns.tipChart then ns.tipChart:Hide() end
    if ns.ahChart then ns.ahChart:Hide() end
    Print("Price charts off. /ledger chart turns them back on; /ledger settings has a switch for each.")
    return
  end
  if msg and strtrim(msg):lower() == "chart" then
    ns.db.chartHidden, ns.db.ahChartHidden = nil, nil
    Print("Price charts on: hover an item to see its last two weeks.")
    return
  end
  if msg and strtrim(msg):lower() == "buys off" then
    ns.db.buyPanelHidden = true
    if ns.guide and ns.guide.auto then ns.guide:Hide() end
    Print("Market Ledger won't open with the auction house. /ledger buys turns that back on; /ledger opens it any time.")
    return
  end
  if msg and strtrim(msg):lower() == "buys" then
    ns.db.buyPanelHidden = nil
    if ns.ahOpen then OpenAtAH() end
    Print("Market Ledger opens beside the auction house on the Money tab. /ledger buys off stops that.")
    return
  end
  if msg and strtrim(msg):lower() == "panel off" then
    ns.db.craftPanelHidden = true
    if ns.guide and ns.guide.auto and ns.guide.context == "prof" then ns.guide:Hide() end
    Print("Market Ledger won't open with professions. /ledger panel turns that back on; the Craft tab is there any time.")
    return
  end
  if msg and strtrim(msg):lower() == "panel" then
    ns.db.craftPanelHidden = nil
    if ProfessionsFrame and ProfessionsFrame:IsShown() then OpenBeside("prof", "Craft") end
    Print("Market Ledger opens beside the profession window on the Craft tab. /ledger panel off stops that.")
    return
  end
  if msg and strtrim(msg):lower() == "minimap" then
    ns.db.minimap.hide = not ns.db.minimap.hide
    if ns.orb then ns.orb:SetShown(not ns.db.minimap.hide) end
    Print(ns.db.minimap.hide and "Minimap button hidden. /ledger minimap brings it back." or "Minimap button shown.")
    return
  end
  if not link and (not msg or strtrim(msg) == "") then
    ToggleGuide()
    return
  end
  if link then
    ShowItem(tonumber(link:match("item:(%d+)")))
  else
    local f = MARKETLEDGER_FEED
    if type(f) == "table" and f.generated then
      Print(format("Guild prices from %s. The Market Ledger app refreshes them; /reload to load the newest.", date("%b %d %H:%M", f.generated)))
    else
      Print("No guild prices yet: install the Market Ledger app to get everyone's scans. Using your own Auctionator scans.")
    end
    Print("Type ? and shift-click an item in guild chat for a price check, or /ledger [item] to check it yourself.")
    Print("/ledger settings: choose which panels and tooltip lines show.")
  end
end
