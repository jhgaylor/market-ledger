-- Market Ledger: the Camp tab.
local _, ns = ...
local format = string.format
local C_BAD, C_DIM, C_GOLD, ItemName, Money = ns.C_BAD, ns.C_DIM, ns.C_GOLD, ns.ItemName, ns.Money
local Print, ScrollArea, FeedRealm, AddWant = ns.Print, ns.ScrollArea, ns.FeedRealm, ns.AddWant
local FindWant = ns.FindWant

-- The Camp tab: plan a campsite for a party you've saved. Which camp objects to bring (skipping
-- what the party's class buffs already give), what fits the campfire, who places each one (one
-- object per player), and what to buy for that many camps, priced from the guild's scans.
-- Buff values are by character level, from the game files (build 1.60.1.70888).
local FillCamp, BuildCamp
do
local CAMP_LEVELS = { 1, 10, 20, 30, 40, 50, 60 }
local function ByLevel(vals, level)
  local v = vals[1]
  for i, l in ipairs(CAMP_LEVELS) do if level >= l then v = vals[i] end end
  return v
end
local function ManaUser(m) return m.class ~= "WARRIOR" and m.class ~= "ROGUE" end
local function Physical(m) return m.role == "tank" or m.role == "melee" or m.role == "ranged" end

-- Each object: what it gives at a level, who wants it (0 = no use, 10 = everyone wants it most),
-- and the class buff that makes it redundant (the game keeps one of the two).
local CAMP = {
  { id = 279967, buff = function() return "+8% all stats" end, covered = "kings",
    want = function() return 10 end },
  { id = 279976, covered = "wild",
    buff = function(l) return format("+%d armor, +%d stats, +%d resistances", ByLevel({ 28, 71, 114, 163, 211, 260, 308 }, l), ByLevel({ 0, 2, 4, 7, 9, 12, 13 }, l), ByLevel({ 0, 0, 0, 6, 12, 16, 22 }, l)) end,
    want = function(m) return m.role == "tank" and 8 or 5 end },
  { id = 279979, buff = function() return "+2% crit" end, covered = "moonkin",
    want = function(m) return m.role == "healer" and 3 or m.role == "tank" and 5 or 8 end },
  { id = 279968, buff = function(l) return format("+%d Stamina", ByLevel({ 3, 3, 8, 21, 34, 45, 56 }, l)) end, covered = "fort",
    want = function(m) return m.role == "tank" and 8 or 4 end },
  { id = 279956, buff = function(l) return format("+%d mana every 5 sec", ByLevel({ 10, 10, 10, 15, 20, 24, 29 }, l)) end, covered = "wisdom",
    want = function(m) return not ManaUser(m) and 0 or m.role == "healer" and 8 or m.role == "caster" and 6 or 2 end },
  { id = 279962, buff = function(l) return format("+%d Intellect", ByLevel({ 2, 2, 6, 12, 12, 18, 25 }, l)) end, covered = "int",
    want = function(m) return not ManaUser(m) and 0 or (m.role == "healer" or m.role == "caster") and 6 or 2 end },
  { id = 279960, buff = function(l) return format("+%d melee attack power", ByLevel({ 12, 12, 20, 32, 49, 67, 90 }, l)) end, covered = "might",
    want = function(m) return m.role == "melee" and 7 or m.role == "tank" and 5 or 0 end },
  { id = 279944, buff = function(l) return format("+%d Strength", ByLevel({ 6, 6, 6, 11, 20, 20, 34 }, l)) end, covered = "earth",
    want = function(m) return (m.role == "melee" and m.class ~= "ROGUE") and 6 or m.role == "tank" and 5 or 0 end },
  { id = 279972, buff = function(l) return format("+%d Spirit (your faction)", ByLevel({ 14, 14, 14, 14, 19, 27, 32 }, l)) end,
    note = "a priest with Divine Spirit makes it redundant",
    want = function(m) return m.role == "healer" and 5 or m.role == "caster" and 3 or 1 end },
  { id = 279978, buff = function() return "tops rested XP up to 5% of a level" end,
    want = function(_, l) return l < 60 and 4 or 0 end },
}
local COVER_TEXT = {
  kings = "Blessing of Kings", wisdom = "Blessing of Wisdom", might = "Blessing of Might", wild = "Mark of the Wild",
  moonkin = "Moonkin Aura", fort = "Power Word: Fortitude", int = "Arcane Intellect", earth = "Strength of Earth Totem",
}
local CAMP_FIRES = {
  { name = "Basic", slots = 3, fuel = 4470, tool = 4471, skill = 1 },
  { name = "Journeyman", slots = 5, fuel = 11291, skill = 140 },
  { name = "Expert", slots = 10, fuel = 272941, skill = 220 },
}
local CAMP_CLASSES = { "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST", "SHAMAN", "MAGE", "WARLOCK", "DRUID" }
local CAMP_ROLES = {
  WARRIOR = { "melee", "tank" }, PALADIN = { "healer", "tank", "melee" }, HUNTER = { "ranged" }, ROGUE = { "melee" },
  PRIEST = { "healer", "caster" }, SHAMAN = { "healer", "caster", "melee" }, MAGE = { "caster" }, WARLOCK = { "caster" },
  DRUID = { "healer", "tank", "melee", "caster" },
}
local CAMP_MAX = 10

local function ClassName(class)
  local n = LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[class]
  return n or (class:sub(1, 1) .. class:sub(2):lower())
end
local function ClassColored(class, text)
  local c = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
  if c and c.colorStr then return "|c" .. c.colorStr .. text .. "|r" end
  return text
end
local function RoleName(r) return r and (r:sub(1, 1):upper() .. r:sub(2)) or "" end

-- What each member already gets from the party's classes. A paladin gives each player one
-- blessing: Kings first, then Wisdom to mana users or Might to the rest, then the other.
local function ClassCover(members)
  local paladins, has = 0, {}
  for _, m in ipairs(members) do
    if m.class == "PALADIN" then paladins = paladins + 1 end
    has[m.class] = true
    if m.class == "DRUID" and m.role == "caster" then has.moonkin = true end
  end
  local party = {}
  if has.DRUID then party.wild = "druid" end
  if has.moonkin then party.moonkin = "moonkin druid" end
  if has.PRIEST then party.fort = "priest" end
  if has.MAGE then party.int = "mage" end
  if has.SHAMAN then party.earth = "shaman" end
  local per = {}
  for i, m in ipairs(members) do
    local order = ManaUser(m) and { "kings", "wisdom", "might" } or { "kings", "might", "wisdom" }
    local got = {}
    for k = 1, math.min(paladins, 3) do got[order[k]] = "paladin" end
    for k, v in pairs(party) do got[k] = v end
    per[i] = got
  end
  return per
end

-- The plan for a party: { lines = {text...}, buys = { {id, qty, max} } }.
local function CampPlan(p)
  local lines, buys = {}, {}
  local function add(t) lines[#lines + 1] = t or "" end
  local members = p.members or {}
  local fire = CAMP_FIRES[p.fire or 1] or CAMP_FIRES[1]
  local camps, level = p.camps or 1, p.level or 60
  if #members == 0 then
    add(C_DIM .. "Add the party's players above (or fill it from your group) and the plan appears here.|r")
    return { lines = lines, buys = buys }
  end
  local per = ClassCover(members)
  local realm = FeedRealm() or {}
  local function price(id) local e = realm[tostring(id)]; return e and e[1], e and e[2] end
  local function have(id) local f = (C_Item and C_Item.GetItemCount) or GetItemCount; return f and (f(id, true) or 0) or 0 end

  local scored, skipped = {}, {}
  for _, o in ipairs(CAMP) do
    local score, coveredBy, coveredN = 0, nil, 0
    for i, m in ipairs(members) do
      local by = o.covered and per[i][o.covered]
      if by then coveredBy, coveredN = by, coveredN + 1 else score = score + o.want(m, level) end
    end
    if score > 0 then scored[#scored + 1] = { o = o, score = score, coveredN = coveredN, coveredBy = coveredBy }
    else skipped[#skipped + 1] = { o = o, coveredBy = coveredBy } end
  end
  table.sort(scored, function(a, b) if a.score ~= b.score then return a.score > b.score end return a.o.id < b.o.id end)

  local room = math.min(fire.slots, #members)
  add(format("%s%d player%s, level %d, %s campfire (room for %d), %d camp%s|r", C_DIM, #members, #members == 1 and "" or "s",
    level, fire.name, fire.slots, camps, camps == 1 and "" or "s"))
  if #members < fire.slots then add(C_DIM .. format("Each player places one object, so %d player%s fill%s %d of its %d places.", #members, #members == 1 and "" or "s", #members == 1 and "s" or "", room, fire.slots) .. "|r") end
  add("")
  add(C_GOLD .. "Bring these|r")
  local total, unpriced = 0, false
  local function who(i)
    local m = members[i]
    if m.name and m.name ~= "" then return m.name end
    local n = ClassName(m.class)
    local count = 0
    for k = 1, i do if members[k].class == m.class and not (members[k].name and members[k].name ~= "") then count = count + 1 end end
    local same = 0
    for _, x in ipairs(members) do if x.class == m.class and not (x.name and x.name ~= "") then same = same + 1 end end
    return ClassColored(m.class, same > 1 and (n .. " " .. count) or n)
  end
  for k = 1, math.min(room, #scored) do
    local s = scored[k]
    local now, usual = price(s.o.id)
    local need = math.max(0, camps - have(s.o.id))
    if now then total = total + now * need else unpriced = true end
    local part = s.coveredN > 0 and format(" %s(%d already have it from the %s)|r", C_DIM, s.coveredN, s.coveredBy) or ""
    if s.o.note then part = part .. format(" %s(%s)|r", C_DIM, s.o.note) end
    add(format("%d. %s: %s%s", k, ItemName(s.o.id), s.o.buff(level), part))
    add(format("    %s places it.  %s%s%s", who(k), now and (Money(now) .. " each") or "no price yet",
      usual and now and usual ~= now and (", usually " .. Money(usual)) or "",
      need < camps and format(", you have %d", camps - need) or ""))
    if need > 0 then buys[#buys + 1] = { id = s.o.id, qty = need, max = math.max(now or 0, usual or 0) } end
  end
  if #scored == 0 then add(C_DIM .. "Nothing: the party's own buffs cover every camp buff it would use.|r") end

  if #scored > room then
    add("")
    add(C_GOLD .. "Worth it, but no room|r " .. C_DIM .. (room < fire.slots and "(add players to place more)" or "(a bigger campfire holds more)") .. "|r")
    for k = room + 1, #scored do add(format("%s: %s", ItemName(scored[k].o.id), scored[k].o.buff(level))) end
  end
  if #skipped > 0 then
    add("")
    add(C_GOLD .. "Skip|r")
    for _, s in ipairs(skipped) do
      local why = s.coveredBy and format("your %s gives %s instead", s.coveredBy, COVER_TEXT[s.o.covered]) or "nobody in this party uses it"
      add(format("%s %s(%s)|r", ItemName(s.o.id), C_DIM, why))
    end
  end
  add("")
  add(C_GOLD .. "The campfire|r " .. C_DIM .. format("(Cooking %d)", fire.skill) .. "|r")
  local fnow = price(fire.fuel)
  local fneed = math.max(0, camps - have(fire.fuel))
  add(format("%s x%d, %s%s", ItemName(fire.fuel), camps, fnow and (Money(fnow) .. " each") or "no price yet",
    fneed < camps and format(", you have %d", camps - fneed) or ""))
  if fnow then total = total + fnow * fneed else unpriced = true end
  if fneed > 0 then buys[#buys + 1] = { id = fire.fuel, qty = fneed, max = math.max(fnow or 0, select(2, price(fire.fuel)) or 0) } end
  if fire.tool and have(fire.tool) == 0 then
    local tnow = price(fire.tool)
    add(format("%s (a tool, kept), %s", ItemName(fire.tool), tnow and Money(tnow) or "no price yet"))
    if tnow then total = total + tnow end
    buys[#buys + 1] = { id = fire.tool, qty = 1, max = tnow or 0 }
  end

  add("")
  add(format("%sTo buy: about %s%s|r", C_GOLD, Money(total), unpriced and " (some items have no price yet)" or ""))
  add(C_DIM .. "Sit by the fire for a minute to get the buffs; they last an hour, and each player can place one object an hour." .. "|r")
  add(C_DIM .. "Amounts of fuel per fire are a guess of one; check the campfire recipe." .. "|r")
  return { lines = lines, buys = buys }
end

-- Saved parties: db.campParties[name] = { level, fire, camps, members = { {class, role, name} } }.
local function CampParties()
  ns.db.campParties = type(ns.db.campParties) == "table" and ns.db.campParties or {}
  if not next(ns.db.campParties) then
    local _, class = UnitClass("player")
    ns.db.campParties["My party"] = { level = UnitLevel("player") or 60, fire = 1, camps = 1,
      members = { { class = class or "WARRIOR", role = (CAMP_ROLES[class or "WARRIOR"] or { "melee" })[1], name = UnitName("player") } } }
  end
  if not ns.db.campParties[ns.db.campParty or ""] then ns.db.campParty = next(ns.db.campParties) end
  return ns.db.campParties
end
local function CampNames()
  local t = {}
  for n in pairs(CampParties()) do t[#t + 1] = n end
  table.sort(t)
  return t
end
local function CurrentParty() return CampParties()[ns.db.campParty] end

-- The players in your group now, as party members (role from the group's role if set).
local function GroupMembers()
  local units = {}
  if IsInRaid and IsInRaid() then
    for i = 1, math.min(GetNumGroupMembers and GetNumGroupMembers() or 0, CAMP_MAX) do units[#units + 1] = "raid" .. i end
  else
    units[1] = "player"
    for i = 1, 4 do if UnitExists and UnitExists("party" .. i) then units[#units + 1] = "party" .. i end end
  end
  local out = {}
  for _, u in ipairs(units) do
    local _, class = UnitClass(u)
    if class and CAMP_ROLES[class] then
      local roles = CAMP_ROLES[class]
      local want = UnitGroupRolesAssigned and UnitGroupRolesAssigned(u)
      local role = roles[1]
      for _, r in ipairs(roles) do
        if (want == "TANK" and r == "tank") or (want == "HEALER" and r == "healer") then role = r end
      end
      if want == "DAMAGER" then for _, r in ipairs(roles) do if r ~= "tank" and r ~= "healer" then role = r; break end end end
      out[#out + 1] = { class = class, role = role, name = (UnitName(u)) }
    end
  end
  return out
end

FillCamp = function(g)
  local m = g.camp
  local p = CurrentParty()
  m.partyName:SetText(ns.db.campParty or "")
  m.level:SetText(tostring(p.level or 60))
  m.fire:SetText((CAMP_FIRES[p.fire or 1] or CAMP_FIRES[1]).name .. " fire")
  m.camps:SetText(format("%d camp%s", p.camps or 1, (p.camps or 1) == 1 and "" or "s"))
  for i, slot in ipairs(m.slots) do
    local mem = p.members[i]
    if mem then
      slot.class:SetText(ClassColored(mem.class, ClassName(mem.class)))
      slot.role:SetText(RoleName(mem.role))
      slot.name:SetText(mem.name or "")
      slot.role:Show(); slot.name:Show(); slot.remove:Show()
      slot:Show()
    elseif i == #p.members + 1 then
      slot.class:SetText(C_DIM .. "+ Add player|r")
      slot.role:Hide(); slot.name:Hide(); slot.remove:Hide()
      slot:Show()
    else
      slot:Hide()
    end
  end
  local ok, plan = pcall(CampPlan, p)
  if not ok then plan = { lines = { C_BAD .. "Something went wrong: " .. tostring(plan) .. "|r" }, buys = {} } end
  m.buys = plan.buys
  m.body:SetText(table.concat(plan.lines, "\n"))
  m.content:SetHeight((m.body:GetStringHeight() or 100) + 12)
  m.addAll:SetEnabled(#plan.buys > 0)
end

BuildCamp = function(g)
  local m = CreateFrame("Frame", nil, g)
  m:SetPoint("TOPLEFT", 16, -30)
  m:SetPoint("BOTTOMRIGHT", -12, 10)
  local function refresh() FillCamp(g) end
  local function button(w, text, onClick, parent)
    local b = CreateFrame("Button", nil, parent or m, "UIPanelButtonTemplate")
    b:SetSize(w, 22)
    b:SetText(text)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetScript("OnClick", onClick)
    return b
  end
  local function step(list, cur, dir)
    local i = 1
    for k, v in ipairs(list) do if v == cur then i = k end end
    return list[(i - 1 + dir) % #list + 1]
  end

  -- Row 1: which saved party.
  local label = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  label:SetPoint("TOPLEFT", 0, -6)
  label:SetText("Party:")
  local prev = button(24, "<", function() ns.db.campParty = step(CampNames(), ns.db.campParty, -1); refresh() end)
  prev:SetPoint("LEFT", label, "RIGHT", 6, 0)
  m.partyName = CreateFrame("EditBox", nil, m, "InputBoxTemplate")
  m.partyName:SetSize(150, 20)
  m.partyName:SetPoint("LEFT", prev, "RIGHT", 8, 0)
  m.partyName:SetAutoFocus(false)
  local function rename(self)
    local new = strtrim(self:GetText() or "")
    self:ClearFocus()
    local parties = CampParties()
    if new ~= "" and new ~= ns.db.campParty and not parties[new] then
      parties[new], parties[ns.db.campParty] = parties[ns.db.campParty], nil
      ns.db.campParty = new
    end
    refresh()
  end
  m.partyName:SetScript("OnEnterPressed", rename)
  m.partyName:SetScript("OnEditFocusLost", function(self) if self:GetText() ~= ns.db.campParty then rename(self) end end)
  m.partyName:SetScript("OnEscapePressed", function(self) self:SetText(ns.db.campParty or ""); self:ClearFocus() end)
  local nextB = button(24, ">", function() ns.db.campParty = step(CampNames(), ns.db.campParty, 1); refresh() end)
  nextB:SetPoint("LEFT", m.partyName, "RIGHT", 4, 0)
  local new = button(56, "New", function()
    local parties, n = CampParties(), 1
    while parties["Party " .. n] do n = n + 1 end
    local cur = CurrentParty()
    parties["Party " .. n] = { level = cur.level, fire = cur.fire, camps = 1, members = {} }
    ns.db.campParty = "Party " .. n
    refresh()
  end)
  new:SetPoint("LEFT", nextB, "RIGHT", 8, 0)
  local del = button(60, "Delete", function()
    if not IsShiftKeyDown() then Print("shift-click Delete to delete the party \"" .. ns.db.campParty .. "\""); return end
    CampParties()[ns.db.campParty] = nil
    ns.db.campParty = nil
    refresh()
  end)
  del:SetPoint("LEFT", new, "RIGHT", 4, 0)
  local fromGroup = button(110, "From my group", function()
    local list = GroupMembers()
    if #list == 0 then return end
    local p = CurrentParty()
    p.members = list
    p.level = UnitLevel("player") or p.level
    refresh()
  end)
  fromGroup:SetPoint("LEFT", del, "RIGHT", 4, 0)

  -- Row 2: level, campfire, how many camps.
  local function stepper(x, text, get, set, lo, hi)
    local l = m:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    l:SetPoint("TOPLEFT", x, -36)
    l:SetText(text)
    local minus = button(22, "-", function() set(math.max(lo, get() - (IsShiftKeyDown() and 10 or 1))); refresh() end)
    minus:SetPoint("LEFT", l, "RIGHT", 4, 0)
    local v = m:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    v:SetPoint("LEFT", minus, "RIGHT", 4, 0)
    v:SetWidth(54)
    local plus = button(22, "+", function() set(math.min(hi, get() + (IsShiftKeyDown() and 10 or 1))); refresh() end)
    plus:SetPoint("LEFT", v, "RIGHT", 4, 0)
    return v
  end
  m.level = stepper(0, "Level", function() return CurrentParty().level or 60 end, function(v) CurrentParty().level = v end, 1, 60)
  m.camps = stepper(150, "Camps", function() return CurrentParty().camps or 1 end, function(v) CurrentParty().camps = v end, 1, 20)
  m.fire = button(130, "", function(_, btn)
    local p = CurrentParty()
    p.fire = ((p.fire or 1) - 1 + (btn == "RightButton" and -1 or 1)) % #CAMP_FIRES + 1
    refresh()
  end)
  m.fire:SetPoint("TOPLEFT", 320, -32)
  local fireHint = m:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  fireHint:SetPoint("LEFT", m.fire, "RIGHT", 6, 0)
  fireHint:SetText("click to change")

  -- The players: two columns of five. Click a class or role to step through them (right-click: back).
  m.slots = {}
  for i = 1, CAMP_MAX do
    local slot = CreateFrame("Frame", nil, m)
    slot:SetSize(290, 22)
    slot:SetPoint("TOPLEFT", i <= 5 and 0 or 296, -60 - ((i - 1) % 5) * 23)
    slot.class = button(86, "", function(_, btn)
      local p = CurrentParty()
      local mem = p.members[i]
      if not mem then
        local _, class = UnitClass("player")
        mem = { class = class or "WARRIOR" }
        p.members[#p.members + 1] = mem
      else
        mem.class = step(CAMP_CLASSES, mem.class, btn == "RightButton" and -1 or 1)
      end
      mem.role = (CAMP_ROLES[mem.class] or { "melee" })[1]
      refresh()
    end, slot)
    slot.class:SetPoint("LEFT")
    slot.role = button(64, "", function(_, btn)
      local mem = CurrentParty().members[i]
      if mem then mem.role = step(CAMP_ROLES[mem.class] or { "melee" }, mem.role, btn == "RightButton" and -1 or 1) end
      refresh()
    end, slot)
    slot.role:SetPoint("LEFT", slot.class, "RIGHT", 2, 0)
    slot.name = CreateFrame("EditBox", nil, slot, "InputBoxTemplate")
    slot.name:SetSize(98, 20)
    slot.name:SetPoint("LEFT", slot.role, "RIGHT", 8, 0)
    slot.name:SetAutoFocus(false)
    local function saveName(self)
      local mem = CurrentParty().members[i]
      if mem then local t = strtrim(self:GetText() or ""); mem.name = t ~= "" and t or nil end
      self:ClearFocus()
      refresh()
    end
    slot.name:SetScript("OnEnterPressed", saveName)
    slot.name:SetScript("OnEditFocusLost", function(self)
      local mem = CurrentParty().members[i]
      if mem and (self:GetText() or "") ~= (mem.name or "") then saveName(self) end
    end)
    slot.name:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    slot.remove = button(22, "x", function() table.remove(CurrentParty().members, i); refresh() end, slot)
    slot.remove:SetPoint("LEFT", slot.name, "RIGHT", 2, 0)
    m.slots[i] = slot
  end

  -- The plan.
  m.scroll, m.content = ScrollArea(m, 0, -180, -18, 30, 560, 10)
  m.body = m.content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  m.body:SetPoint("TOPLEFT", 0, -2)
  m.body:SetWidth(555)
  m.body:SetJustifyH("LEFT")
  m.body:SetJustifyV("TOP")
  m.body:SetSpacing(2)

  m.addAll = button(170, "Add all to buy list", function()
    local n, missing = 0, {}
    for _, b in ipairs(m.buys or {}) do
      if b.max and b.max > 0 then
        local w = FindWant(b.id)
        AddWant(b.id, math.max(b.max, w and w.max or 0), math.max(b.qty, w and w.qty or 0))
        n = n + 1
      else
        missing[#missing + 1] = ItemName(b.id)
      end
    end
    Print(format("%d camp item%s on your buy list (the Buy list tab buys them at the auction house).", n, n == 1 and "" or "s"))
    if #missing > 0 then Print("no price yet, so add these on the Buy list tab with the most you'll pay: " .. table.concat(missing, ", ")) end
  end)
  m.addAll:SetPoint("BOTTOMLEFT", 0, 2)
  local list = button(100, "Buy list", function() ns.ShowBuyList() end)
  list:SetPoint("BOTTOMRIGHT", 0, 2)
  m:Hide()
  return m
end
end -- camp

-- For the files loaded after this one (and, at call time, before it).
ns.BuildCamp, ns.FillCamp = BuildCamp, FillCamp
