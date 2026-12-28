local _, addon = ...

-- After a Mythic+ key, telling the group how it used Bosun.
--
-- Every client counts the callouts it sent during the key. When the key is
-- completed, and once the game allows addon chat again, each one reports its
-- count over the hidden addon channel. That gives the group's totals (callouts
-- sent, players running Bosun), and exactly one client posts them: the
-- lowest random number among those with the option on, with the next in line
-- taking over if it doesn't. Nothing is posted when no one sent a callout.

local Advertise = {}
addon.Advertise = Advertise

-- The part of the end-of-key line that the duplicate guard looks for.
Advertise.SIGNATURE = "using Bosun."

-- The end-of-key line, with the group's totals.
function Advertise.StatsText(callouts, players)
    return ("This run had %d callout%s sent by %d player%s " .. Advertise.SIGNATURE .. " Find it on CurseForge."):format(
        callouts, callouts == 1 and "" or "s", players, players == 1 and "" or "s")
end

-- Account-wide setting, with its default filled in.
function Advertise.Settings()
    BosunDB = BosunDB or {}
    BosunDB.settings = BosunDB.settings or {}
    local settings = BosunDB.settings
    if settings.advertiseAfterKey == nil then settings.advertiseAfterKey = true end
    -- From earlier versions: the announce button and an editable message.
    settings.advertiseButton, settings.advertiseText = nil, nil
    return settings
end

-- This key's callout count; survives a /reload during the key.
local function state()
    BosunDB = BosunDB or {}
    BosunDB.advertise = BosunDB.advertise or {}
    return BosunDB.advertise
end

Advertise.keyActive = false

local function keyRunning()
    local active = C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive
    if not active then return false end
    local ok, running = pcall(active)
    return ok and running == true
end

-- A callout was sent: during a key, it is counted.
function Advertise.CalloutUsed()
    if not Advertise.keyActive then return end
    local current = state()
    current.count = (current.count or 0) + 1
end

-- The end-of-key round --------------------------------------------------------
-- Addon messages (prefix BosunAd), sent only once chat is allowed:
--   R:<number>:<callouts>:<option on 1|0>  this client's report
--   S:<number>                             the announcement was posted
-- The random number identifies a client without reading its (possibly hidden)
-- name; the lowest among those with the option on posts.
Advertise.PREFIX = "BosunAd"
Advertise.FIRST_TRY, Advertise.RETRY, Advertise.GIVE_UP = 1, 2, 60
Advertise.COLLECT = 8    -- seconds to hear every report (lockdowns may lift a little apart)
Advertise.FAILOVER = 5   -- seconds per place in line before the next one posts
function Advertise.NewNumber() return tostring(math.random(1, 1073741824)) end

local round                -- this key's round, or nil
local early = {}           -- reports heard before this client's own completion

local function after(delay, fn)
    if C_Timer and C_Timer.After then C_Timer.After(delay, fn) end
end

local function locked()
    local check = C_ChatInfo and C_ChatInfo.InChatMessagingLockdown
    if not check then return false end
    local ok, value = pcall(check)
    return ok and value == true
end

-- True when the game accepted the hidden message (not throttled or locked).
local function sendHidden(text, channel)
    local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if not send then return false end
    local ok, result = pcall(send, Advertise.PREFIX, text, channel)
    if not ok then return false end
    if result == nil or result == true then return true end
    local codes = Enum and Enum.SendAddonMessageResult
    return result == ((codes and codes.Success) or 0)
end

-- Tells the others the announcement was posted, retrying a throttled notice.
local function tellSent(number, channel, tries)
    if sendHidden("S:" .. number, channel) or (tries or 0) >= 3 then return end
    after(1, function() tellSent(number, channel, (tries or 0) + 1) end)
end

-- True when `sender` (a chat sender) is someone else.
local function fromOther(sender)
    if addon.IsSecret(sender) or type(sender) ~= "string" then return false end
    local me
    if addon.IsForever then me = addon.FullPlayerName("player")
    elseif UnitName then me = UnitName("player") end
    if addon.IsForever then
        local name = addon.ChatPlayerName(sender)
        if addon.IsSecret(me) or type(me) ~= "string" or not name then return false end
        return name ~= me
    end
    local name = Ambiguate and Ambiguate(sender, "none") or sender
    return name ~= me and sender ~= me
end

-- Players count only if they sent at least one callout ("sent by N players").
local function totals(r)
    local callouts, players = 0, 0
    for _, report in pairs(r.reports) do
        callouts = callouts + report.count
        if report.count > 0 then players = players + 1 end
    end
    return Advertise.StatsText(callouts, players), callouts
end

-- Posts `text` to the group channel, built as a callout's macro is (and so
-- respecting the panel's no-send choice); false if nothing could be sent.
local PLACEHOLDER = "/bosun-announce"
local function post(channel, text)
    local macrotext = addon.window and addon.CalloutMacrotext(addon.window, { body = text }, PLACEHOLDER)
    if not macrotext then return false end
    local sendChat = (C_ChatInfo and C_ChatInfo.SendChatMessage) or SendChatMessage
    if not sendChat then return false end
    local sentAny = false
    for command in macrotext:gmatch("[^\n]+") do
        local line = command:sub(#PLACEHOLDER + 2)
        if not addon.Core.Normalize.isSpacer(line) then
            if not pcall(sendChat, line, channel) then return sentAny end
            sentAny = true
        end
    end
    return sentAny
end

-- If posting fails, no notice goes out and the next in line posts instead.
local function announce(r)
    if r ~= round or r.sent then return end
    if post(r.channel, (totals(r))) then
        r.sent = true
        tellSent(r.number, r.channel)
    end
end

-- After the reports are in: nothing if no callout was sent; otherwise this
-- client's place in line among those with the option on decides when (if
-- ever) it posts.
local function decide(r)
    if r ~= round or r.sent then return end
    local _, callouts = totals(r)
    if callouts == 0 then return end
    local line = {}
    for number, report in pairs(r.reports) do
        if report.eligible then line[#line + 1] = number end
    end
    table.sort(line, function(a, b) return tonumber(a) < tonumber(b) end)
    for place, number in ipairs(line) do
        if number == r.number then
            after((place - 1) * Advertise.FAILOVER, function() announce(r) end)
            return
        end
    end
end

-- Waits until the game allows addon chat after the key, then reports. A
-- report the game still refuses after GIVE_UP is dropped, and so is the post.
local function report(r)
    if r ~= round then return end
    if addon.window and addon.window:IsTestOverride() then
        addon.Print("Test mode: Bosun would report this key and, if chosen, post: " .. (totals(r)))
        round = nil
        return
    end
    local channel = addon.Core.Channel.decide(addon.SendContext())
    if not channel then round = nil; return end
    r.channel = channel
    local mine = r.reports[r.number]
    if locked() or not sendHidden(("R:%s:%d:%d"):format(r.number, math.min(mine.count, 9999),
        mine.eligible and 1 or 0), channel) then
        if GetTime() - r.started + Advertise.RETRY <= Advertise.GIVE_UP then
            after(Advertise.RETRY, function() report(r) end)
        end
        return
    end
    after(Advertise.COLLECT, function() decide(r) end)
end

local function startRound()
    local number = Advertise.NewNumber()
    round = { number = number, started = GetTime(), reports = early, sent = false }
    early = {}
    round.reports[number] = { count = state().count or 0, eligible = Advertise.Settings().advertiseAfterKey }
    local r = round
    after(Advertise.FIRST_TRY, function() report(r) end)
end

local function heardReport(number, count, eligible)
    local reports = round and round.reports or early
    if reports[number] then return end
    reports[number] = { count = tonumber(count), eligible = eligible == "1" }
end

local function keyStarted()
    Advertise.keyActive = true
    round, early = nil, {}
    state().count = 0
end

local function keyEnded(completed)
    Advertise.keyActive = false
    if completed then startRound() else round = nil end
    state().count = 0
end

local GROUP_CHANNELS = { PARTY = true, INSTANCE_CHAT = true, RAID = true }
local NUMBER = "%d" .. ("%d?"):rep(9)   -- up to 10 digits
local COUNT = "%d" .. ("%d?"):rep(3)    -- up to 9999
local GROUP_CHAT = { CHAT_MSG_PARTY = true, CHAT_MSG_PARTY_LEADER = true,
    CHAT_MSG_INSTANCE_CHAT = true, CHAT_MSG_INSTANCE_CHAT_LEADER = true }

local events = CreateFrame("Frame")
Advertise.events = events
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_START")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_COMPLETED")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_RESET")
events:RegisterEvent("CHAT_MSG_ADDON")
events:RegisterEvent("GROUP_LEFT")
for event in pairs(GROUP_CHAT) do addon.RegisterEventSafe(events, event) end
events:SetScript("OnEvent", function(_, event, ...)
    if addon.IsForever then return end
    if event == "PLAYER_LOGIN" then
        if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
            pcall(C_ChatInfo.RegisterAddonMessagePrefix, Advertise.PREFIX)
        end
    elseif event == "CHAT_MSG_ADDON" then
        -- Only the group's own channels; counts and numbers are bounded.
        local prefix, text, channel = ...
        if addon.IsSecret(prefix) or prefix ~= Advertise.PREFIX or addon.IsSecret(text) or type(text) ~= "string"
            or addon.IsSecret(channel) or not GROUP_CHANNELS[channel] then return end
        local number, count, eligible = text:match("^R:(" .. NUMBER .. "):(" .. COUNT .. "):([01])$")
        if number then
            heardReport(number, count, eligible)
        elseif round and text:match("^S:" .. NUMBER .. "$") then
            round.sent = true
        end
    elseif GROUP_CHAT[event] then
        -- Someone else already announced it.
        local text, sender = ...
        if round and not addon.IsSecret(text) and type(text) == "string" and text:find(Advertise.SIGNATURE, 1, true)
            and fromOther(sender) then
            round.sent = true
        end
    elseif event == "GROUP_LEFT" then
        -- The round belongs to the group that ran the key.
        round, early = nil, {}
    elseif event == "CHALLENGE_MODE_START" then
        keyStarted()
    elseif event == "CHALLENGE_MODE_COMPLETED" then
        keyEnded(true)
    elseif event == "CHALLENGE_MODE_RESET" then
        keyEnded(false)
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- A /reload mid-key keeps the key and its count.
        Advertise.keyActive = keyRunning()
        if not Advertise.keyActive then state().count = 0 end
    end
end)
