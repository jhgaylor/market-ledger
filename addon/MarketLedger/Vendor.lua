-- Market Ledger: what merchants sell (MARKETLEDGER_DB.vendors). The website's reference vendor
-- prices are Classic's and may be wrong here; these are what this game's merchants charge.
local _, ns = ...
local Print, IsSecret = ns.Print, ns.IsSecret

-- ===========================================================================
-- While a merchant window is open, each item it sells: item ID, price (copper, per purchase),
-- units per purchase, the stock left if it's limited, and whether it also costs items or currency.
-- Kept per merchant by the NPC ID in its GUID (MARKETLEDGER_DB.vendors[npcID] = { t, realm, n,
-- items = { [itemID] = { p, q, s, x } } }). Items are merged, never dropped: the merchant's
-- filter can hide some. t moves only when something changed, so a visit that sees the same
-- prices doesn't make a new upload. Nothing about the player is recorded.
-- ===========================================================================

local VENDORS_KEEP = 400      -- merchants kept (the oldest-changed go first)
local ITEMS_MAX = 300         -- items read per merchant

local function NpcID()
  local guid = UnitGUID("npc")
  if type(guid) ~= "string" or IsSecret(guid) then return nil end
  local kind, _, _, _, _, id = strsplit("-", guid)
  if kind ~= "Creature" and kind ~= "Vehicle" then return nil end
  return tonumber(id)
end

-- One merchant slot: itemID, price, units per purchase, units left (-1 unlimited), extended cost.
local function Slot(i)
  local id = GetMerchantItemID and GetMerchantItemID(i)
  if not id and GetMerchantItemLink then
    local link = GetMerchantItemLink(i)
    id = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
  end
  local price, qty, avail, ext
  if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
    local info = C_MerchantFrame.GetItemInfo(i)
    if type(info) == "table" then price, qty, avail, ext = info.price, info.stackCount, info.numAvailable, info.hasExtendedCost end
  elseif GetMerchantItemInfo then
    local _
    _, _, price, qty, avail, _, _, ext = GetMerchantItemInfo(i)
  end
  return id, price, qty, avail, ext
end

local function Realm()
  return (Auctionator and Auctionator.State and Auctionator.State.CurrentRealm) or GetRealmName()
end

local function SaveVendor()
  local npc = NpcID()
  local n = GetMerchantNumItems and GetMerchantNumItems() or 0
  if not npc or n == 0 then return end
  ns.db.vendors = type(ns.db.vendors) == "table" and ns.db.vendors or {}
  local v = ns.db.vendors[npc]
  if type(v) ~= "table" or type(v.items) ~= "table" then v = { items = {} } end
  local changed = false
  for i = 1, math.min(n, ITEMS_MAX) do
    local id, price, qty, avail, ext = Slot(i)
    if type(id) == "number" and type(price) == "number" and price >= 0 then
      local e = { p = price, q = (type(qty) == "number" and qty > 0) and qty or 1,
        s = (type(avail) == "number" and avail >= 0) and avail or nil, x = ext and true or nil }
      local o = v.items[id]
      if not o or o.p ~= e.p or o.q ~= e.q or o.s ~= e.s or o.x ~= e.x then v.items[id] = e; changed = true end
    end
  end
  if not changed then return end
  local name = UnitName("npc")
  v.t, v.realm, v.n = time(), Realm(), (type(name) == "string" and not IsSecret(name)) and name or nil
  ns.db.vendors[npc] = v
  local count, oldest, oldestAt = 0, nil, nil
  for id, x in pairs(ns.db.vendors) do
    count = count + 1
    local at = type(x) == "table" and x.t or 0
    if not oldest or at < oldestAt then oldest, oldestAt = id, at end
  end
  if count > VENDORS_KEEP and oldest then ns.db.vendors[oldest] = nil end
end

-- The merchant's items arrive (and change with each purchase) over MERCHANT_UPDATE: save half a
-- second after the last one.
local due
local function Queue()
  local at = GetTime()
  due = at
  C_Timer.After(0.5, function()
    if due ~= at or not ns.db then return end
    due = nil
    local ok, err = pcall(SaveVendor)
    if not ok then Print("couldn't save a merchant's prices: " .. tostring(err)) end
  end)
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "MERCHANT_SHOW", "MERCHANT_UPDATE", "MERCHANT_FILTER_ITEM_UPDATE" }) do pcall(f.RegisterEvent, f, e) end
f:SetScript("OnEvent", function() if ns.db then Queue() end end)
