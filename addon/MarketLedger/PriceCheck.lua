-- Market Ledger: ?[item] price checks in chat, one answer per query.
local _, ns = ...
local format = string.format
local BID_WINDOW, MAX_LINKS, Money, PREFIX = ns.BID_WINDOW, ns.MAX_LINKS, ns.Money, ns.PREFIX
local BasisText, PriceInfo = ns.BasisText, ns.PriceInfo

-- ===========================================================================
-- Price checks: ?[item link] in chat, one answer per query
-- ===========================================================================

-- Chat event -> the chat type to answer in, and the addon channel to coordinate on.
local CHANNELS = {
  CHAT_MSG_GUILD = { "GUILD", "GUILD" },
  CHAT_MSG_OFFICER = { "OFFICER", "OFFICER" },
  CHAT_MSG_PARTY = { "PARTY", "PARTY" },
  CHAT_MSG_PARTY_LEADER = { "PARTY", "PARTY" },
  CHAT_MSG_RAID = { "RAID", "RAID" },
  CHAT_MSG_RAID_LEADER = { "RAID", "RAID" },
  CHAT_MSG_INSTANCE_CHAT = { "INSTANCE_CHAT", "INSTANCE_CHAT" },
  CHAT_MSG_INSTANCE_CHAT_LEADER = { "INSTANCE_CHAT", "INSTANCE_CHAT" },
}

local pending = {}  -- [qid] = { bids = {name = score}, chatType, links, answered }
local early = {}    -- bids that arrived before we saw the chat line: [qid] = {name = score}
local seen = {}     -- [qid] = time, so a repeated line within 15s isn't answered twice

-- Forever names have two parts: UnitName("player") returns the first name and the surname, which
-- the game joins with its own separator. Chat and addon messages carry that joined form.
local function PlayerName(sep)
  local first, surname = UnitName("player")
  if surname and surname ~= "" then
    local joiner = sep or (Constants and Constants.CharacterNameSeparatorConsts
      and Constants.CharacterNameSeparatorConsts.CHARACTERNAME_SURNAME_SEPARATOR) or "-"
    return first .. joiner .. surname
  end
  return first
end

-- Senders are compared exactly as the server wrote them. Our own name, as others see it, is learned
-- from the echo of a hello we send (see OnAddonMessage); until then this guess stands in.
local function FullName(name)
  if not name or name == "" then return nil end
  return name
end
-- ns.helloNonce: the hello we send at login (Events.lua), to learn our own name from its echo.

-- A short id every client computes the same way from the same chat line.
local function QueryId(sender, text)
  local h = 5381
  local s = sender .. "\1" .. text
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
  return format("%08x", h)
end

local function IsSecret(v) return issecretvalue and issecretvalue(v) end

local function Send(chatType, text)
  pcall(SendChatMessage, text, chatType)
end

local function Answer(p)
  for _, link in ipairs(p.links) do
    local price, age, mean, avail, from, at, basis = PriceInfo(link)
    local parts = { link .. ":" }
    if price then
      parts[#parts + 1] = Money(price)
      if mean and mean > 0 then parts[#parts + 1] = "· 7-day usual " .. Money(mean) end
      if avail then parts[#parts + 1] = format("· %d listed", avail) end
      parts[#parts + 1] = "· " .. BasisText(basis, at, age, true) -- plain: chat can't carry colours
      if from == "my scan" or (from and from:find("scanners")) then parts[#parts + 1] = "(" .. from .. ")" end
    else
      parts[#parts + 1] = "no price in anyone's scans yet"
    end
    Send(p.chatType, "[Ledger] " .. table.concat(parts, " "))
  end
end

-- Lower score wins: days since the freshest scan among the asked-for items (99 = no price at all).
local function MyScore(links)
  local best = 99
  for _, link in ipairs(links) do
    local price, age = PriceInfo(link)
    if price then best = math.min(best, age or 50) end
  end
  return best
end

local function Decide(qid)
  local p = pending[qid]
  pending[qid] = nil
  if not p or p.answered then return end
  local winner, winScore
  for name, score in pairs(p.bids) do
    if not winner or score < winScore or (score == winScore and name < winner) then
      winner, winScore = name, score
    end
  end
  if winner == ns.me then
    C_ChatInfo.SendAddonMessage(PREFIX, "A:" .. qid, p.comm)
    Answer(p)
  end
end

local function OnChat(event, text, sender)
  if ns.db.answerOff then return end -- switched off: stay out of the bidding, so someone else answers
  local ch = CHANNELS[event]
  if not ch or IsSecret(text) or IsSecret(sender) then return end
  if not text:match("^%s*%?%s*|c") then return end
  local links = {}
  for link in text:gmatch("|c[^|]*|Hitem:.-|h|r") do
    links[#links + 1] = link
    if #links >= MAX_LINKS then break end
  end
  if #links == 0 then return end

  local qid = QueryId(FullName(sender) or "", text)
  local now = GetTime()
  if seen[qid] and now - seen[qid] < 15 then return end
  seen[qid] = now

  local p = { bids = early[qid] or {}, chatType = ch[1], comm = ch[2], links = links }
  early[qid] = nil
  pending[qid] = p
  local score = MyScore(links)
  p.bids[ns.me] = score
  C_ChatInfo.SendAddonMessage(PREFIX, format("B:%s:%d", qid, score), p.comm)
  C_Timer.After(BID_WINDOW, function() Decide(qid) end)
end

local function OnAddonMessage(prefix, msg, _, sender)
  if prefix ~= PREFIX or IsSecret(msg) then return end
  sender = FullName(sender)
  if not sender then return end
  local kind, qid, score = msg:match("^(%a):(%x+):?(%d*)$")
  if kind == "H" then
    if qid == ns.helloNonce then ns.me = sender end -- our own hello came back: that's how others see our name
    return
  end
  if sender == ns.me then return end
  if kind == "B" then
    score = tonumber(score) or 99
    if pending[qid] then
      pending[qid].bids[sender] = score
    else
      early[qid] = early[qid] or {}
      early[qid][sender] = score
      C_Timer.After(10, function() early[qid] = nil end)
    end
  elseif kind == "A" and pending[qid] then
    pending[qid].answered = true
  end
end

-- For the files loaded after this one (and, at call time, before it).
ns.CHANNELS, ns.IsSecret, ns.OnAddonMessage, ns.OnChat = CHANNELS, IsSecret, OnAddonMessage, OnChat
ns.PlayerName = PlayerName
