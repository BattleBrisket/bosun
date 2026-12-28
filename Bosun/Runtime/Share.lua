local _, addon = ...
local Schema = addon.Core and addon.Core.Schema

local Share = {
    prefix = "BosunShr",
    cached = {},
    incoming = {},
    outgoing = {},
    requests = {},
    sentAt = {},
}

local CHAT_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER", "CHAT_MSG_RAID_WARNING",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER", "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM", "CHAT_MSG_CHANNEL",
}
local MAX_CHUNKS = math.ceil(((addon.Core and addon.Core.ImportExport and addon.Core.ImportExport.MAX_TEXT) or 60000) / 220)
-- Leave room for the prefix and numbered transfer header in WoW's 255-byte packet.
local CHUNK_BYTES = 220
local TIMEOUT = 30
local REQUEST_TIMEOUT = 60
local OFFER_TIMEOUT = 30 * 60
local MAX_OFFERS = 20
local NOTICE_INTERVAL = 10
local MAX_TRANSFERS_PER_MINUTE = 10
local transferSequence = 0
local filtersAdded = false
local lastClick

local function now()
    return (GetTime and GetTime()) or 0
end

local function printMessage(message)
    if addon and type(addon.Print) == "function" then
        addon.Print(message)
    end
end

local function reportLimited(key, message)
    local at = now()
    Share.noticeAt = Share.noticeAt or {}
    if Share.noticeAt[key] and Share.noticeAt[key] + NOTICE_INTERVAL > at then return end
    Share.noticeAt[key] = at
    printMessage(message)
end

local function cleanName(name)
    name = tostring(name or "")
    name = name:gsub("[%[%]|]", "")
    name = name:gsub("[%c]", "")
    return Schema and Schema.cutCharacters and (Schema.cutCharacters(name, 40)) or name:sub(1, 40)
end

-- Chat authors may come without a realm, addon-message senders always have
-- one, so requests are keyed by "Name-Realm".
local function fullPlayerName(player)
    if addon.IsForever then return addon.ChatPlayerName(player) or "" end
    player = tostring(player or "")
    if player == "" or player:find("-", 1, true) then
        return player
    end
    local realm = (GetNormalizedRealmName and GetNormalizedRealmName())
        or (GetRealmName and (GetRealmName() or ""):gsub("[%s%-]", ""))
    if not realm or realm == "" then
        return player
    end
    return player .. "-" .. realm
end
Share.fullPlayerName = fullPlayerName

local function shortPlayerName(player)
    player = tostring(player or "Player")
    return player:match("^[^%-]+") or player
end

local function isLockdown(result)
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown then
        local ok, locked = pcall(C_ChatInfo.InChatMessagingLockdown)
        if ok and locked then
            return true
        end
    end
    if type(result) == "string" and result:upper():find("LOCKDOWN", 1, true) then
        return true
    end
    -- Only a known lockdown code counts: ChatThrottleLib returns nothing, and
    -- a missing enum key must not turn nil == nil into a lockdown.
    local codes = Enum and Enum.SendAddonMessageResult
    local lockdown = codes and (codes.AddOnMessageLockdown or codes.AddonMessageLockdown)
    return result ~= nil and lockdown ~= nil and result == lockdown
end

local function reportLockdown()
    reportLimited("blocked", "sharing is blocked during Mythic+ keys and boss fights; try again after.")
end

local function sendAddon(message, target)
    if isLockdown() then
        reportLockdown()
        return false
    end
    local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if type(send) ~= "function" then
        printMessage("sharing is unavailable right now.")
        return false
    end
    local ok, result = pcall(send, Share.prefix, message, "WHISPER", target)
    if not ok or isLockdown(result) then
        if isLockdown(result) then
            reportLockdown()
        else
            printMessage("sharing request could not be sent.")
        end
        return false
    end
    return true
end

function Share.sanitize(name)
    return cleanName(name)
end

function Share.linkText(name, player)
    if not player then
        if addon.IsForever then player = addon.FullPlayerName("player")
        elseif UnitName then player = UnitName("player") end
        if addon.IsSecret(player) or type(player) ~= "string" then player = "Player" end
    end
    return "[Bosun: " .. shortPlayerName(player) .. " - " .. cleanName(name) .. "]"
end

function Share.parseDisplay(text)
    if type(text) ~= "string" then
        return nil
    end
    local player, name = text:match("^%[Bosun: (.-) %-% (.*)%]$")
    if not player or player == "" or name == "" then
        return nil
    end
    name = cleanName(name)
    if name == "" then
        return nil
    end
    return player, name
end

function Share.offer(name, text)
    name = cleanName(name)
    if name == "" or type(text) ~= "string" then
        return nil
    end
    local offer = { text = text, offeredAt = now() }
    Share.cached[name] = offer
    if C_Timer and C_Timer.After then
        C_Timer.After(OFFER_TIMEOUT, function()
            if Share.cached[name] == offer and offer.offeredAt + OFFER_TIMEOUT <= now() then
                Share.cached[name] = nil
            end
        end)
    end
    local offers = {}
    for cachedName, offer in pairs(Share.cached) do
        if type(offer) == "table" and type(offer.text) == "string" and offer.offeredAt + OFFER_TIMEOUT > now() then
            offers[#offers + 1] = { name = cachedName, offeredAt = offer.offeredAt }
        else
            Share.cached[cachedName] = nil
        end
    end
    table.sort(offers, function(left, right) return left.offeredAt < right.offeredAt end)
    while #offers > MAX_OFFERS do
        Share.cached[table.remove(offers, 1).name] = nil
    end
    return Share.linkText(name)
end

function Share.chunks(text, size)
    if type(text) ~= "string" then
        return {}
    end
    size = math.max(1, math.min(tonumber(size) or CHUNK_BYTES, CHUNK_BYTES))
    local chunks = {}
    for index = 1, #text, size do
        chunks[#chunks + 1] = text:sub(index, index + size - 1)
    end
    return chunks
end

function Share.reassemble(parts, total)
    if type(parts) ~= "table" or type(total) ~= "number" or total < 1 or total > MAX_CHUNKS then
        return nil
    end
    local complete = {}
    for index = 1, total do
        if type(parts[index]) ~= "string" then
            return nil
        end
        complete[index] = parts[index]
    end
    return table.concat(complete)
end

function Share.rewrite(message, sender)
    if type(message) ~= "string" or (issecretvalue and issecretvalue(message)) then
        return message
    end
    -- Chat filters can run once per frame. A local link must never become a link in a link.
    if message:find("|Hgarrmission:bosun:", 1, true) then
        return message
    end
    if not message:find("[Bosun: ", 1, true) then return message end
    return message:gsub("%[Bosun: [^%[%]|]-%]", function(display)
        local _, name = Share.parseDisplay(display)
        if not name then
            return display
        end
        local fullSender = cleanName(sender)
        if fullSender == "" then
            return display
        end
        return "|Hgarrmission:bosun:" .. fullSender .. ":" .. name
            .. "|h|cff33ff99" .. Share.linkText(name, fullSender) .. "|r|h"
    end)
end

local function chatFilter(_, event, message, sender, ...)
    if issecretvalue and (issecretvalue(message) or issecretvalue(sender)) then return false end
    local owner = sender
    if event == "CHAT_MSG_WHISPER_INFORM" then
        local name
        if addon.IsForever then name = addon.FullPlayerName("player")
        elseif UnitName then name = UnitName("player") end
        owner = fullPlayerName(name)
    end
    local ok, rewritten = pcall(Share.rewrite, message, owner)
    if not ok or rewritten == message then
        return false
    end
    return false, rewritten, sender, ...
end

local function addFilters()
    if filtersAdded then
        return
    end
    local addFilter = (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
        or ChatFrame_AddMessageEventFilter
    if type(addFilter) ~= "function" then
        return
    end
    filtersAdded = true
    for _, event in ipairs(CHAT_EVENTS) do
        pcall(addFilter, event, chatFilter)
    end
end

local function pruneSent(at)
    for index = #Share.sentAt, 1, -1 do
        if at - Share.sentAt[index] >= 60 then
            table.remove(Share.sentAt, index)
        end
    end
end

local function transferID()
    transferSequence = transferSequence + 1
    return tostring(math.floor(now() * 1000)) .. "-" .. tostring(transferSequence)
end

-- The server allows each addon prefix a burst of about 10 messages, then one
-- per second; extra sends come back throttled and are dropped. Send a short
-- burst, then one chunk a second, retrying a throttled chunk.
local BURST = 8

local function sendChunks(target, text)
    local at = now()
    pruneSent(at)
    -- One transfer at a time keeps a requester from queueing unbounded data.
    if next(Share.outgoing) then
        return "busy"
    end
    if #Share.sentAt >= MAX_TRANSFERS_PER_MINUTE then
        reportLimited("busy", "sharing is busy; try again in a moment.")
        return
    end
    local pieces = Share.chunks(text)
    if #pieces == 0 or #pieces > MAX_CHUNKS then
        printMessage("that export is too large to share.")
        return
    end
    local send = C_ChatInfo and C_ChatInfo.SendAddonMessage
    if type(send) ~= "function" or not (C_Timer and C_Timer.After) then
        printMessage("sharing is unavailable right now.")
        return
    end
    local id = transferID()
    -- A transfer that stays throttled this long is given up.
    local transfer = { index = 1, deadline = at + #pieces + 60 }
    Share.outgoing[target] = transfer
    Share.sentAt[#Share.sentAt + 1] = at
    local codes = Enum and Enum.SendAddonMessageResult
    local throttled = codes and codes.AddonMessageThrottle or 3
    -- Sends the next chunk: "sent", "throttled" or "failed" (transfer ended).
    local function sendNext()
        local message = table.concat({ "D", id, transfer.index, #pieces, pieces[transfer.index] }, "\t")
        local ok, result = pcall(send, Share.prefix, message, "WHISPER", target)
        if ok and result == throttled then return "throttled" end
        if not ok or isLockdown(result) or (result ~= nil and result ~= 0 and result ~= true) then
            Share.outgoing[target] = nil
            if ok and isLockdown(result) then reportLockdown() else printMessage("sharing transfer could not be sent.") end
            return "failed"
        end
        transfer.index = transfer.index + 1
        if not pieces[transfer.index] then Share.outgoing[target] = nil end
        return "sent"
    end
    local function step()
        if Share.outgoing[target] ~= transfer then return end
        if now() > transfer.deadline then
            Share.outgoing[target] = nil
            printMessage("sharing transfer could not be sent.")
            return
        end
        if sendNext() ~= "failed" and Share.outgoing[target] == transfer then C_Timer.After(1, step) end
    end
    for _ = 1, BURST do
        local result = sendNext()
        if result ~= "sent" or Share.outgoing[target] ~= transfer then break end
    end
    if Share.outgoing[target] == transfer then C_Timer.After(1, step) end
    -- Started: still sending, or everything already went out.
    return Share.outgoing[target] == transfer or transfer.index > #pieces
end

local function incomingKey(sender, id)
    return tostring(sender) .. "\031" .. tostring(id)
end

-- Transfers time out only when chunks stop arriving.
local function expireIncoming(key)
    local transfer = Share.incoming[key]
    if not transfer then return end
    if transfer.expires > now() then
        if C_Timer and C_Timer.After then
            C_Timer.After(transfer.expires - now(), function() expireIncoming(key) end)
        end
        return
    end
    Share.incoming[key] = nil
    local requestKey = fullPlayerName(transfer.sender)
    if Share.requests[requestKey] == transfer.request then Share.requests[requestKey] = nil end
    printMessage("sharing timed out.")
end

local function requestFor(sender)
    local key = fullPlayerName(sender)
    local request = Share.requests[key]
    if type(request) == "table" and request.expires > now() then return request end
    Share.requests[key] = nil
end

local function receiveChunk(sender, id, index, total, chunk)
    index, total = tonumber(index), tonumber(total)
    if not index or not total or index < 1 or index > total or total > MAX_CHUNKS or type(chunk) ~= "string" then
        return
    end
    local key = incomingKey(sender, id)
    local transfer = Share.incoming[key]
    if not transfer then
        local request = requestFor(sender)
        if not request then
            return
        end
        request.transferID = request.transferID or id
        if request.transferID ~= id then return end
        transfer = { parts = {}, received = 0, total = total, name = request.name, sender = sender, request = request, expires = now() + TIMEOUT }
        Share.incoming[key] = transfer
        printMessage("Receiving " .. request.name .. " from " .. tostring(sender) .. "...")
        if C_Timer and C_Timer.After then
            C_Timer.After(TIMEOUT, function() expireIncoming(key) end)
        end
    end
    if transfer.total ~= total then
        return
    end
    if transfer.parts[index] == nil then transfer.received = transfer.received + 1 end
    transfer.parts[index] = chunk
    transfer.expires = now() + TIMEOUT
    if transfer.total >= 10 and not transfer.progress and transfer.received * 2 >= transfer.total then
        transfer.progress = true
        printMessage("Receiving " .. transfer.name .. ": 50%...")
    end
    if transfer.received < transfer.total then return end
    local text = Share.reassemble(transfer.parts, transfer.total)
    if not text then
        return
    end
    Share.incoming[key] = nil
    local requestKey = fullPlayerName(sender)
    if Share.requests[requestKey] == transfer.request then Share.requests[requestKey] = nil end
    if addon and type(addon.OpenImportPreview) == "function" then
        addon.OpenImportPreview(text, tostring(sender) .. ": " .. transfer.name)
    else
        printMessage("received " .. transfer.name .. "; import preview is unavailable.")
    end
end

function Share.handleAddon(prefix, message, channel, sender)
    if prefix ~= Share.prefix or channel ~= "WHISPER" or type(message) ~= "string" or type(sender) ~= "string" then
        return
    end
    local requested = message:match("^REQ\t(.*)$")
    if requested then
        requested = cleanName(requested)
        local offer = Share.cached[requested]
        if type(offer) == "table" and offer.offeredAt + OFFER_TIMEOUT > now() then
            -- Each requester gets an offer at most once a minute.
            offer.servedAt = offer.servedAt or {}
            local served = offer.servedAt[fullPlayerName(sender)]
            if served and served + 60 > now() then return end
            local started = sendChunks(sender, offer.text)
            if started == "busy" then
                sendAddon("BUSY\t" .. requested, sender)
            elseif started then
                offer.servedAt[fullPlayerName(sender)] = now()
            end
        else
            Share.cached[requested] = nil
            local key = fullPlayerName(sender)
            Share.noAt = Share.noAt or {}
            for name, sentAt in pairs(Share.noAt) do
                if sentAt + NOTICE_INTERVAL <= now() then Share.noAt[name] = nil end
            end
            if not Share.noAt[key] or Share.noAt[key] + NOTICE_INTERVAL <= now() then
                Share.noAt[key] = now()
                sendAddon("NO\t" .. requested, sender)
            end
        end
        return
    end
    -- The sharer is sending to someone else right now.
    local busy = message:match("^BUSY\t(.*)$")
    if busy then
        busy = cleanName(busy)
        local request = requestFor(sender)
        if not request or request.name ~= busy then return end
        Share.requests[fullPlayerName(sender)] = nil
        printMessage(sender .. " is busy sharing; try again shortly.")
        return
    end
    local missing = message:match("^NO\t(.*)$")
    if missing then
        missing = cleanName(missing)
        local request = requestFor(sender)
        if not request then return end
        if request.name ~= missing then return end
        Share.requests[fullPlayerName(sender)] = nil
        printMessage(sender .. " no longer has " .. missing .. " to share.")
        return
    end
    local id, index, total, chunk = message:match("^D\t([^\t]+)\t(%d+)\t(%d+)\t(.*)$")
    if id then
        receiveChunk(sender, id, index, total, chunk)
    end
end

function Share.request(sender, name)
    sender = tostring(sender or "")
    name = cleanName(name)
    if sender == "" or name == "" then
        return false
    end
    if not sendAddon("REQ\t" .. name, sender) then
        return false
    end
    local key = fullPlayerName(sender)
    Share.requests[key] = { name = name, expires = now() + REQUEST_TIMEOUT }
    if C_Timer and C_Timer.After then
        C_Timer.After(REQUEST_TIMEOUT, function()
            local request = Share.requests[key]
            -- A transfer that started is timed out by its own idle timer.
            if request and request.expires <= now() and not request.transferID then
                Share.requests[key] = nil
                printMessage(sender .. " didn't respond (they may not have Bosun).")
            end
        end)
    end
    printMessage("Requesting " .. name .. " from " .. sender .. "...")
    return true
end

function Share.handleLink(link)
    if type(link) ~= "string" then
        return false
    end
    local sender, name = link:match("^garrmission:bosun:([^:]+):(.*)$")
    if not sender then
        return false
    end
    local token = sender .. "\031" .. name
    if lastClick == token then
        return true
    end
    lastClick = token
    if C_Timer and C_Timer.After then
        C_Timer.After(0, function() lastClick = nil end)
    end
    Share.request(sender, name)
    return true
end

function Share.insertLink(name, text)
    local edit = ChatFrameUtil and ChatFrameUtil.GetActiveWindow and ChatFrameUtil.GetActiveWindow()
        or ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow()
    if not edit then
        return false
    end
    local link = Share.offer(name, text)
    if not link then
        return false
    end
    if type(ChatEdit_InsertLink) == "function" then
        ChatEdit_InsertLink(link)
    elseif type(edit.Insert) == "function" then
        edit:Insert(link)
    else
        return false
    end
    return true
end

local function onSetItemRef(...)
    for index = 1, select("#", ...) do
        local value = select(index, ...)
        if type(value) == "string" and value:find("garrmission:bosun:", 1, true) == 1 then
            Share.handleLink(value)
            return
        end
    end
end

local function registerClickHooks()
    if type(hooksecurefunc) == "function" and type(SetItemRef) == "function" then
        pcall(hooksecurefunc, "SetItemRef", onSetItemRef)
    end
    if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
        pcall(EventRegistry.RegisterCallback, EventRegistry, "SetItemRef", onSetItemRef, Share)
    end
end

local frame
if type(CreateFrame) == "function" then
    frame = CreateFrame("Frame")
    Share.frame = frame
    frame:RegisterEvent("PLAYER_LOGIN")
    frame:RegisterEvent("CHAT_MSG_ADDON")
    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "PLAYER_LOGIN" then
            if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
                pcall(C_ChatInfo.RegisterAddonMessagePrefix, Share.prefix)
            end
            addFilters()
            registerClickHooks()
        elseif event == "CHAT_MSG_ADDON" then
            Share.handleAddon(...)
        end
    end)
end

if type(addon) == "table" then
    addon.Share = Share
end

return Share
