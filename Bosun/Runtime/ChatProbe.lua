local _, addon = ...

-- Chat test (/bosun chattest): checks that Bosun can read and display
-- chat lines in every situation, especially throughout a whole Mythic+ key.
-- It writes a separate, capped BosunDB.chatTestLog rather than using
-- /bosun log, which keeps ordinary diagnostics out of the test record.
-- Commands: on, off, key, send, show, clear, or no argument for status.
-- Entries include state, sent/expect, arrived, MISSING, own unmatched, other,
-- addon send/arrived, run start/stop, and auto-stop. The [k c b] tag records
-- key, combat, and boss state for each relevant entry.
-- How long a chat test keeps restoring itself across logins.
local CHAT_TEST_LIFETIME = 24 * 60 * 60
local ChatProbe = { active = false, prefix = "BosunTest", sent = 0 }
addon.ChatProbe = ChatProbe

local EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER", "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER",
}

local TRANSITIONS = {
    PLAYER_REGEN_DISABLED = "combat start",
    PLAYER_REGEN_ENABLED = "combat end",
    ENCOUNTER_START = "boss start",
    ENCOUNTER_END = "boss end",
    CHALLENGE_MODE_START = "key start",
}

local CHAT_LOG_LIMIT = 2500
local OTHER_LOG_INTERVAL = 1

local secret = addon.IsSecret

local function failure(err)
    return "error: " .. (type(err) == "string" and err:gsub("^.-:%d+: ", ""):sub(1, 80) or "?")
end

local function settings()
    BosunDB = BosunDB or {}
    BosunDB.settings = BosunDB.settings or {}
    return BosunDB.settings
end

local function log()
    BosunDB = BosunDB or {}
    if type(BosunDB.chatTestLog) ~= "table" then
        BosunDB.chatTestLog = {}
    end
    return BosunDB.chatTestLog
end

function ChatProbe.Write(text, ...)
    if select("#", ...) > 0 then
        text = text:format(...)
    end
    local entries = log()
    entries[#entries + 1] = ("%s %.3f %s"):format(
        date and date("%H:%M:%S") or "", GetTime and GetTime() or 0, tostring(text)
    )
    -- Trimmed in place: a full log must not be copied for every new line.
    while #entries > CHAT_LOG_LIMIT do table.remove(entries, 1) end
end

local function flag(call)
    local ok, value = pcall(call)
    return ok and value == true
end

-- Current conditions are repeated in the saved log so later inspection has context.
local function situation()
    local parts = {}
    local inInstance, instanceType = IsInInstance()
    parts[#parts + 1] = inInstance and ("instance=" .. tostring(instanceType)) or "outside"
    parts[#parts + 1] = "combat=" .. tostring(InCombatLockdown() == true)
    if UnitAffectingCombat then
        parts[#parts + 1] = "playerCombat=" .. tostring(UnitAffectingCombat("player") == true)
    end
    if IsEncounterInProgress then
        parts[#parts + 1] = "encounter=" .. tostring(IsEncounterInProgress() == true)
    end
    if C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive then
        parts[#parts + 1] = "mythicPlus=" .. tostring(flag(C_ChallengeMode.IsChallengeModeActive))
    end
    local restricted = C_RestrictedActions and C_RestrictedActions.IsAddOnRestrictionActive
    local types = Enum and Enum.AddOnRestrictionType
    if restricted and type(types) == "table" then
        local active = {}
        for name, value in pairs(types) do
            local ok, on = pcall(restricted, value)
            if ok and on then
                active[#active + 1] = name
            elseif not ok then
                active[#active + 1] = name .. "?"
            end
        end
        table.sort(active)
        parts[#parts + 1] = "restrictions=" .. (
            #active > 0 and table.concat(active, ",") or "none"
        )
    else
        parts[#parts + 1] = "restrictions=n/a"
    end
    return table.concat(parts, " ")
end

ChatProbe.situation = situation

local function stateTag()
    local key = C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive
        and flag(C_ChallengeMode.IsChallengeModeActive)
    local combat = InCombatLockdown and InCombatLockdown() == true
    local boss = IsEncounterInProgress and flag(IsEncounterInProgress)
    return ("[k%d c%d b%d]"):format(key and 1 or 0, combat and 1 or 0, boss and 1 or 0)
end

local function newStats()
    return { callouts = 0, expected = 0, arrived = 0, missing = 0, secret = 0 }
end

local function summary()
    local s = ChatProbe.stats or newStats()
    return ("callouts %d expected %d arrived %d missing %d secret %d"):format(
        s.callouts, s.expected, s.arrived, s.missing, s.secret
    )
end

local function recordState(reason, force)
    local current = situation()
    if force or current ~= ChatProbe.lastSituation then
        ChatProbe.lastSituation = current
        ChatProbe.Write("state %s | %s", reason, current)
        return true
    end
    return false
end

-- Display test -----------------------------------------------------------------

-- Test display capability without showing secret text to the player.
local displayText
local function displayResult(text)
    if not displayText then
        local holder = CreateFrame("Frame", nil, UIParent)
        holder:Hide()
        displayText = holder:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    end
    local ok, err = pcall(displayText.SetText, displayText, text)
    return ok and "ok" or failure(err)
end

-- Addon messages ---------------------------------------------------------------

local function resultName(result)
    if result == nil then
        return "nil"
    end
    if result == true then
        return "true"
    elseif result == false then
        return "false"
    end
    local names = Enum and Enum.SendAddonMessageResult
    if type(names) == "table" then
        for name, value in pairs(names) do
            if value == result then
                return name
            end
        end
    end
    return tostring(result)
end

local sentAt = {}

local function addonTargets()
    local targets = {}
    if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        targets[#targets + 1] = { "INSTANCE_CHAT" }
    elseif IsInRaid and IsInRaid() then
        targets[#targets + 1] = { "RAID" }
    elseif IsInGroup and IsInGroup() then
        targets[#targets + 1] = { "PARTY" }
    end
    local me
    if addon.IsForever then me = addon.FullPlayerName("player") else me = UnitName and UnitName("player") end
    if me then
        targets[#targets + 1] = { "WHISPER", me }
    end
    return targets
end

function ChatProbe.SendAddonProbe(reason)
    if not ChatProbe.active then
        return
    end
    local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if not send then
        ChatProbe.Write("addon send %s n/a %s", reason, stateTag())
        return
    end
    local results = {}
    for _, target in ipairs(addonTargets()) do
        ChatProbe.sent = ChatProbe.sent + 1
        local id = ChatProbe.sent
        sentAt[id] = GetTime()
        local ok, result = pcall(
            send, ChatProbe.prefix, ("probe:%d:%s"):format(id, reason), target[1], target[2]
        )
        results[#results + 1] = ("#%d %s=%s"):format(
            id, target[1]:lower(), ok and resultName(result) or failure(result)
        )
    end
    ChatProbe.lastSend = results
    ChatProbe.Write(
        "addon send %s %s %s", reason,
        #results > 0 and table.concat(results, " ") or "no target", stateTag()
    )
end

local function addonReceived(prefix, text, channel, sender)
    if secret(prefix) then
        ChatProbe.Write("addon arrived prefix SECRET %s", stateTag())
        return
    end
    if prefix ~= ChatProbe.prefix then
        return
    end
    local id, latency = nil, "?"
    if not secret(text) then
        id = tonumber(tostring(text):match("^probe:(%d+):"))
        if id and sentAt[id] then
            latency = ("%.0fms"):format((GetTime() - sentAt[id]) * 1000)
        end
    end
    ChatProbe.lastReceived = { id = id, channel = channel }
    ChatProbe.Write(
        "addon arrived #%s via %s text %s sender %s after %s %s", tostring(id),
        secret(channel) and "SECRET" or tostring(channel):lower(),
        secret(text) and "SECRET" or "readable", secret(sender) and "SECRET" or "readable",
        latency, stateTag()
    )
end

-- Expected chat ----------------------------------------------------------------

local function commandChannel(command)
    command = tostring(command or ""):lower()
    if command == "/p" or command == "/party" then
        return "PARTY"
    end
    if command == "/raid" then
        return "RAID"
    end
    if command == "/rw" then
        return "RAID_WARNING"
    end
    if command == "/i" or command == "/instance_chat" then
        return "INSTANCE_CHAT"
    end
    if command == "/s" or command == "/say" then
        return "SAY"
    end
    if command == "/y" or command == "/yell" then
        return "YELL"
    end
end

local function sameChannel(expected, actual)
    return expected == actual
        or (expected == "PARTY" and actual == "PARTY_LEADER")
        or (expected == "RAID" and actual == "RAID_LEADER")
        or (expected == "INSTANCE_CHAT" and actual == "INSTANCE_CHAT_LEADER")
end

local function truncate(text)
    return tostring(text):sub(1, 160)
end

local function prunePending()
    local now = GetTime()
    for index = #ChatProbe.pending, 1, -1 do
        local line = ChatProbe.pending[index]
        if line.done or now - line.sentAt > 10 then table.remove(ChatProbe.pending, index) end
    end
end

function ChatProbe.Expect(message, mouseButton, macrotext)
    if not ChatProbe.active or type(macrotext) ~= "string" then
        return
    end
    ChatProbe.nextCallout = (ChatProbe.nextCallout or 0) + 1
    local id, expected, firstCommand = ChatProbe.nextCallout, {}, nil
    for line in macrotext:gmatch("[^\r\n]+") do
        local command, text = line:match("^%s*(/%S+)%s*(.-)%s*$")
        local channel = commandChannel(command)
        if channel then
            firstCommand = firstCommand or command:lower()
            expected[#expected + 1] = {
                id = id,
                index = #expected + 1,
                channel = channel,
                text = text,
                sentAt = GetTime(),
            }
        end
    end
    if #expected == 0 then
        return
    end
    local label = type(message) == "table" and message.label or tostring(message or "callout")
    for _, line in ipairs(expected) do
        ChatProbe.pending[#ChatProbe.pending + 1] = line
    end
    ChatProbe.stats.callouts = ChatProbe.stats.callouts + 1
    ChatProbe.stats.expected = ChatProbe.stats.expected + #expected
    ChatProbe.Write("sent #%d %s via %s %d lines %s", id, truncate(label), firstCommand or "?", #expected, stateTag())
    for _, line in ipairs(expected) do
        ChatProbe.Write("  #%d.%d expect: %s", id, line.index, truncate(line.text))
    end
    -- After 10 seconds an absent local echo is meaningful enough to record as MISSING.
    if C_Timer and C_Timer.After then
        C_Timer.After(10, function()
            if not ChatProbe.active then
                return
            end
            for _, line in ipairs(expected) do
                if not line.done then
                    line.done = true
                    ChatProbe.stats.missing = ChatProbe.stats.missing + 1
                    ChatProbe.Write(
                        "  #%d.%d MISSING after 10s %s", line.id, line.index, stateTag()
                    )
                end
            end
            prunePending()
        end)
    end
end

local function fromPlayer(sender, guid)
    if not secret(guid) and guid and UnitGUID then
        local mine = UnitGUID("player")
        if not secret(mine) and mine then
            local ok, same = pcall(function()
                return guid == mine
            end)
            if ok then
                return same and "yes" or "no"
            end
        end
    end
    if not secret(sender) and sender and UnitName then
        if addon.IsForever then
            local mine = addon.FullPlayerName("player")
            local name = addon.ChatPlayerName(sender)
            if not secret(mine) and type(mine) == "string" and name then return name == mine and "yes" or "no" end
            return "unknown"
        end
        local mine, realm = UnitName("player")
        if (not realm or realm == "") and UnitFullName then _, realm = UnitFullName("player") end
        if mine then
            local full = tostring(sender)
            if not full:find("-", 1, true) and realm and realm ~= "" then full = full .. "-" .. realm end
            return full == (realm and realm ~= "" and mine .. "-" .. realm or mine) and "yes" or "no"
        end
    end
    return "unknown"
end

-- When the sender is unavailable, channel and send order provide the safest match.
local function oldestPending(channel, allowUnknown)
    for _, line in ipairs(ChatProbe.pending or {}) do
        if not line.done and sameChannel(line.channel, channel)
            and (not allowUnknown or GetTime() - line.sentAt <= 10) then
            return line
        end
    end
end

local function filterKey(lineID)
    if lineID == nil or secret(lineID) then
        return nil
    end
    return tostring(lineID)
end

local function processChat(event, text, sender, lineID, guid)
    if not ChatProbe.active then
        return
    end
    local channel, key = event:gsub("^CHAT_MSG_", ""), filterKey(lineID)
    local filter = key and ChatProbe.filterResults[key] or nil
    if key then
        ChatProbe.filterResults[key] = nil
    end
    local mine = fromPlayer(sender, guid)
    local expected = (mine == "yes" or mine == "unknown")
        and oldestPending(channel, mine == "unknown") or nil
    if expected then
        expected.done = true
        ChatProbe.stats.arrived = ChatProbe.stats.arrived + 1
        local textState, detail = "SECRET", ""
        if secret(text) then
            ChatProbe.stats.secret = ChatProbe.stats.secret + 1
        else
            textState = tostring(text) == expected.text and "same" or "different"
            if textState == "different" then
                detail = " actual: " .. truncate(text)
            end
        end
        ChatProbe.Write(
            "  #%d.%d arrived %s after %.0fms text %s display %s filter %s %s%s",
            expected.id, expected.index, channel:lower(),
            (GetTime() - expected.sentAt) * 1000, textState, displayResult(text),
            filter or "n/a", stateTag(), detail
        )
        prunePending()
    elseif mine == "yes" then
        ChatProbe.Write(
            "own %s unmatched text %s display %s filter %s %s", channel:lower(),
            secret(text) and "SECRET" or "readable", displayResult(text), filter or "n/a", stateTag()
        )
    else
        if secret(text) then
            ChatProbe.stats.secret = ChatProbe.stats.secret + 1
        end
        local now = GetTime()
        if ChatProbe.otherSuppressed and ChatProbe.otherSuppressed > 0 and (not ChatProbe.lastOtherLog or now - ChatProbe.lastOtherLog >= OTHER_LOG_INTERVAL) then
            ChatProbe.Write("other x %d suppressed", ChatProbe.otherSuppressed)
            ChatProbe.otherSuppressed = 0
        end
        if not ChatProbe.lastOtherLog or now - ChatProbe.lastOtherLog >= OTHER_LOG_INTERVAL then
            ChatProbe.Write(
                "other %s text %s filter %s %s", channel:lower(),
                secret(text) and "SECRET" or "readable", filter or "n/a", stateTag()
            )
            ChatProbe.lastOtherLog = now
        else
            ChatProbe.otherSuppressed = (ChatProbe.otherSuppressed or 0) + 1
        end
    end
    ChatProbe.last = { channel = channel:lower(), textSecret = secret(text) }
end

-- Fold the filter observation into the event record instead of consuming a line itself.
local function chatFilter(_, _, text, _, _, _, _, _, _, _, _, _, lineID)
    if ChatProbe.active then
        local key = filterKey(lineID)
        if key then
            ChatProbe.filterResults[key] = secret(text) and "SECRET" or "readable"
        end
    end
    return false
end

-- Events -----------------------------------------------------------------------

local probe = CreateFrame("Frame")
ChatProbe.frame = probe
probe:RegisterEvent("PLAYER_LOGIN")

local function activeEvents()
    local events = {
        "CHAT_MSG_ADDON", "CHAT_MSG_ADDON_LOGGED", "PLAYER_ENTERING_WORLD",
        "ZONE_CHANGED_NEW_AREA", "CHALLENGE_MODE_COMPLETED", "CHALLENGE_MODE_RESET",
    }
    for _, event in ipairs(EVENTS) do
        events[#events + 1] = event
    end
    for event in pairs(TRANSITIONS) do
        events[#events + 1] = event
    end
    return events
end

local addFilter = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
    or ChatFrame_AddMessageEventFilter
local filtersAdded = false

local function addFilters()
    if addFilter and not filtersAdded then
        filtersAdded = true
        for _, event in ipairs(EVENTS) do
            pcall(addFilter, event, chatFilter)
        end
    end
end

local function isPartyInstance()
    local inside, kind = IsInInstance()
    return inside and kind == "party"
end

function ChatProbe.SetActive(on, armed, restored)
    if on then
        if ChatProbe.active then
            if armed then
                ChatProbe.keyArmed = true
                settings().chatTestKey = true
            end
            return
        end
        ChatProbe.active, ChatProbe.keyArmed = true, armed == true
        ChatProbe.keyStarted = ChatProbe.keyArmed and flag(function()
            return C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive
                and C_ChallengeMode.IsChallengeModeActive()
        end)
        ChatProbe.pending, ChatProbe.filterResults, ChatProbe.stats = {}, {}, newStats()
        ChatProbe.nextCallout, ChatProbe.lastSituation, ChatProbe.lastOtherLog, ChatProbe.otherSuppressed = 0, nil, nil, 0
        settings().chatTest, settings().chatTestKey = true, ChatProbe.keyArmed
        if not restored then settings().chatTestSince = time() end
        for _, event in ipairs(activeEvents()) do
            addon.RegisterEventSafe(probe, event)
        end
        addFilters()
        if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
            local ok, result = pcall(C_ChatInfo.RegisterAddonMessagePrefix, ChatProbe.prefix)
            ChatProbe.Write("addon prefix %s", ok and tostring(result) or failure(result))
        end
        ChatProbe.Write(
            "state run start build %s addon %s | %s", tostring(select(4, GetBuildInfo())),
            tostring(addon.version), situation()
        )
        ChatProbe.lastSituation = situation()
        addon.Print(
            restored and "chat test still on from an earlier session (/bosun chattest off stops it)" or (
                ChatProbe.keyArmed and "chat test armed for key" or "chat test on"
            )
        )
    elseif ChatProbe.active then
        ChatProbe.Write("run stop | %s %s", summary(), stateTag())
        ChatProbe.active, ChatProbe.keyArmed, ChatProbe.keyStarted = false, false, false
        settings().chatTest, settings().chatTestKey = false, false
        for _, event in ipairs(activeEvents()) do
            pcall(probe.UnregisterEvent, probe, event)
        end
        addon.Print("chat test off")
    end
end

-- A key-armed run ends when the key ends or the player leaves its instance.
local function autoStop(reason)
    if not (ChatProbe.active and ChatProbe.keyArmed and ChatProbe.keyStarted) then
        return
    end
    recordState(reason, true)
    ChatProbe.SendAddonProbe(reason)
    ChatProbe.Write("auto-stop %s | %s %s", reason, summary(), stateTag())
    ChatProbe.SetActive(false)
end

local function transition(reason, keyStart)
    if keyStart and ChatProbe.keyArmed then
        ChatProbe.keyStarted = true
    end
    local function apply()
        if ChatProbe.active then
            recordState(reason, true)
            ChatProbe.SendAddonProbe(reason)
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0.2, apply)
    else
        apply()
    end
end

probe:SetScript("OnEvent", function(_, event, ...)
    -- Restore an opted-in test after UI reload without changing normal startup behavior.
    if event == "PLAYER_LOGIN" then
        if settings().chatTest then
            -- A forgotten test does not run forever: it ends after a day.
            -- Tests started before timestamps existed count from now.
            if type(settings().chatTestSince) ~= "number" then settings().chatTestSince = time() end
            local since = settings().chatTestSince
            if type(since) == "number" and time() - since > CHAT_TEST_LIFETIME then
                settings().chatTest, settings().chatTestKey = false, false
                addon.Print("chat test switched off after a day (/bosun chattest on starts it again)")
                return
            end
            ChatProbe.SetActive(true, settings().chatTestKey == true, true)
        end
        return
    end
    if not ChatProbe.active then
        return
    end
    if event == "CHAT_MSG_ADDON" or event == "CHAT_MSG_ADDON_LOGGED" then
        addonReceived(...)
    elseif TRANSITIONS[event] then
        transition(TRANSITIONS[event], event == "CHALLENGE_MODE_START")
    elseif event == "CHALLENGE_MODE_COMPLETED" or event == "CHALLENGE_MODE_RESET" then
        local reason = event == "CHALLENGE_MODE_COMPLETED" and "key completed" or "key reset"
        if ChatProbe.keyArmed and ChatProbe.keyStarted then
            autoStop(reason)
        else
            recordState(reason, true)
            ChatProbe.SendAddonProbe(reason)
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        if ChatProbe.keyArmed and ChatProbe.keyStarted and not isPartyInstance() then
            autoStop("left key instance")
        else
            recordState("zone change", false)
        end
    elseif event == "ZONE_CHANGED_NEW_AREA" then
        recordState("zone change", false)
    else
        local text, sender, _, _, _, _, _, _, _, _, lineID, guid = ...
        -- Let chat filters run first so their result can be stored with this event.
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function()
                processChat(event, text, sender, lineID, guid)
            end)
        else
            processChat(event, text, sender, lineID, guid)
        end
    end
end)

-- Slash commands ----------------------------------------------------------------

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.chattest = function(rest)
    local text = (rest or ""):lower()
    local first = text:find("%S")
    local action = first and text:sub(first, text:match(".*()%S")) or ""
    if action == "on" then
        ChatProbe.SetActive(true)
    elseif action == "off" then
        ChatProbe.SetActive(false)
    elseif action == "key" then
        ChatProbe.SetActive(true, true)
    elseif action == "send" then
        if ChatProbe.active then
            ChatProbe.SendAddonProbe("manual")
        else
            addon.Print("chat test is off")
        end
    elseif action == "show" then
        if addon.ShowLog then
            addon.ShowLog(log(), "Bosun chat-test log")
        end
    elseif action == "clear" then
        BosunDB.chatTestLog = {}
        addon.Print("chat test log cleared")
    else
        addon.Print(("chat test %s%s, %d entries; %s"):format(
            ChatProbe.active and "on" or "off",
            ChatProbe.keyArmed and " (armed for key)" or "",
            #log(), summary()
        ))
    end
end
