-- luacheck for addon/MarketLedger, run by .github/scripts/addon-check.sh (CI's addon job) over the
-- files MarketLedger.toc lists. It lives at the repo root, not in addon/, because app/publish-source.sh
-- replaces addon/ wholesale (rsync --delete) at every release: anything added there would vanish at
-- the next sync unless it was also committed in wow-market.
--
-- WoW's Lua is 5.1. Every global the addon reads is declared below, so an undeclared name (a typo,
-- a missing `local`, an API that doesn't exist) is an error. Globals the addon *writes* are the few
-- WoW expects it to.

std = "lua51"

-- The addon wraps lines by eye at around 110 to 130 columns; a long line isn't a bug.
max_line_length = false

-- Handlers take the signature WoW, Auctionator or table.sort hand them: OnEvent(self, event, ...),
-- listener:ReceiveEvent(event), comparator(a, b). An argument a handler doesn't need isn't a bug,
-- and renaming them all to _ is a rewrite, not a check. Unused *variables* are still reported.
unused_args = false

-- Everything else stays at luacheck's defaults: undefined globals, unused variables and functions,
-- shadowing, unreachable code, empty branches...

-- Per-file exceptions, each a specific name in current code. None is a bug; each is listed in the PR
-- that added it. When the code changes, drop the line.
files["addon/MarketLedger/Prices.lua"] = {
  ignore = { "512" },           -- `for _, r in pairs(t) do return r end`: "any value of t", on purpose
}
files["addon/MarketLedger/Advice.lua"] = {
  ignore = { "431/b" },         -- table.sort comparators (a, b) under a local `b` (the best advice)
}
files["addon/MarketLedger/Craft.lua"] = {
  ignore = { "431/item",        -- consider(item), a helper inside a function with its own `item`
             "211/Signed" },    -- imported from ns at the top of the file, no longer used there
}
files["addon/MarketLedger/BuyList.lua"] = {
  ignore = { "211/WANT_ROWS",   -- a constant nothing reads any more
             "211/name" },      -- GetItemInfo's first return, caught then unused (ItemName is used)
}
files["addon/MarketLedger/TabCamp.lua"] = {
  ignore = { "211/Physical" },  -- a helper no longer called
}

-- Globals the addon defines or writes.
globals = {
  "MARKETLEDGER_DB",        -- SavedVariables (the .toc's ## SavedVariables)
  "SLASH_MARKETLEDGER1",    -- the /ledger slash command, Slash.lua
  "SlashCmdList",           -- SlashCmdList.MARKETLEDGER = function ... (WoW's table; writing a field)
}

read_globals = {
  -- Written by the companion app into Data/Feed.lua: the guild's merged prices.
  "MARKETLEDGER_FEED",

  -- Auctionator (## Dependencies: Auctionator): its API, state, scans and event bus.
  "Auctionator",

  -- WoW's additions to Lua's standard library.
  "date", "time", "strsplit", "strtrim", "tinsert", "hooksecurefunc", "issecretvalue",

  -- WoW API namespaces and enums.
  "C_AddOns", "C_AuctionHouse", "C_ChatInfo", "C_Item", "C_MerchantFrame", "C_Timer",
  "C_TradeSkillUI", "Constants", "Enum", "Item",

  -- WoW API functions (some are the pre-C_ names the addon falls back to).
  "BreakUpLargeNumbers", "GetAddOnMetadata", "GetCursorPosition", "GetItemCount", "GetItemInfo",
  "GetMerchantItemID", "GetMerchantItemInfo", "GetMerchantItemLink", "GetMerchantNumItems",
  "GetMoney", "GetNumGroupMembers", "GetNumSkillLines", "GetProfessionInfo", "GetProfessions",
  "GetRealmName", "GetSkillLineInfo", "GetTime", "IsInGuild", "IsInRaid", "IsShiftKeyDown",
  "SendChatMessage", "UnitClass", "UnitExists", "UnitFactionGroup", "UnitGUID",
  "UnitGroupRolesAssigned", "UnitLevel", "UnitName", "UnitRace",

  -- WoW UI: frames, templates' helpers and global tables.
  "CreateFrame", "UIParent", "UISpecialFrames", "Minimap", "GameTooltip", "ItemRefTooltip",
  "GameTooltip_Hide", "UIErrorsFrame", "RaidWarningFrame", "RaidNotice_AddMessage",
  "ChatEdit_InsertLink", "ChatTypeInfo", "PanelTemplates_SetNumTabs", "PanelTemplates_SetTab",
  "PanelTemplates_TabResize", "InterfaceOptions_AddCategory", "Settings", "ScrollUtil",
  "TooltipDataProcessor", "ProfessionsFrame",
  -- Blizzard's auction house frame, read-only except the hooked-once marker BuyList.lua leaves on
  -- its CommoditiesBuyFrame (cbf.mlHooked = true).
  AuctionHouseFrame = {
    other_fields = true,
    fields = { CommoditiesBuyFrame = { read_only = false, other_fields = true } },
  },
  "ITEM_QUALITY_COLORS", "RAID_CLASS_COLORS", "LOCALIZED_CLASS_NAMES_MALE",
}
