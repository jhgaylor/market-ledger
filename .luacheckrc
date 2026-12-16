-- luacheck for addon/MarketLedger, run by .github/scripts/addon-check.sh (CI's addon job) over the
-- files MarketLedger.toc lists. It lives at the repo root, not in addon/, because app/publish-source.sh
-- replaces addon/ wholesale (rsync --delete) at every release: anything added there would vanish at
-- the next sync unless it was also committed in wow-market.
--
-- WoW's Lua is 5.1. Every global the addon reads is declared below, so an undeclared name (a typo,
-- a missing `local`, an API that doesn't exist) is an error. Globals the addon *writes* are the few
-- WoW expects it to.

std = "lua51"

-- The addon wraps lines by eye at around 110 to 130 columns; a long line isn't a bug. Everything
-- else stays at luacheck's defaults (unused variables and arguments, shadowing, empty branches...).
max_line_length = false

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
  "TooltipDataProcessor", "AuctionHouseFrame", "ProfessionsFrame",
  "ITEM_QUALITY_COLORS", "RAID_CLASS_COLORS", "LOCALIZED_CLASS_NAMES_MALE",
}
