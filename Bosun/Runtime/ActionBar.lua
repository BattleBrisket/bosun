local addonName, addon = ...
local Core = addon.Core

-- Action-bar keys: a callout dragged to a bar becomes a macro that clicks a
-- hidden secure button. The button has its own cooldown token, timed from
-- the window's cooldown settings, separate from the panel row's token.
local ActionBar = { buttons = {}, announced = false }
addon.ActionBar = ActionBar

local validUID = Core.Schema.validUID

-- "Bo <label> #<3 uid digits>" fits WoW's 16-character macro names. Two
-- callouts with the same label start can share a slice of their uids, so
-- the n-th candidate uses the n-th slice.
local function macroName(message, candidate)
    local schema = Core and Core.Schema
    local label = tostring(message.label or "Callout")
    if schema and schema.cutCharacters then label = schema.cutCharacters(label, 9) else label = label:sub(1, 9) end
    -- Macro names may be limited in bytes: keep whole characters within 9.
    while #label > 9 and schema and schema.cutCharacters do
        label = schema.cutCharacters(label, schema.characterCount(label) - 1)
    end
    local start = ((candidate or 1) - 1) * 3 + 1
    local slice = tostring(message.uid or ""):sub(start, start + 2)
    if #slice < 3 then return nil end
    return "Bo " .. label .. "#" .. slice
end

ActionBar.MacroName = macroName

local function macroBody(uid)
    return "/click " .. addonName .. "Key_" .. uid
end

local function macroIcon(message)
    local icon = message and message.icon
    if type(icon) == "number" or (type(icon) == "string" and icon ~= "") then return icon end
    return 134400
end

local function mappings()
    BosunDB = BosunDB or {}
    BosunDB.actionBarMacros = BosunDB.actionBarMacros or {}
    return BosunDB.actionBarMacros
end

local function macroState()
    BosunDB = BosunDB or {}
    BosunDB.actionBarMacros = BosunDB.actionBarMacros or {}
    BosunDB.actionBarMacroInfo = BosunDB.actionBarMacroInfo or {}
    BosunDB.actionBarPlacements = BosunDB.actionBarPlacements or {}
    return BosunDB.actionBarMacros, BosunDB.actionBarMacroInfo, BosunDB.actionBarPlacements
end

local function forget(uid, saved, info, placements)
    saved[uid] = nil
    info[uid] = nil
    for _, record in pairs(placements) do
        if type(record) == "table" then record[uid] = nil end
    end
end

local function characterSpecKey()
    local name, realm
    if addon.IsForever then
        name = addon.FullPlayerName("player")
        realm = addon.RealmName()
        name, realm = name or "Unknown", realm or "Unknown"
    else
        name, realm = UnitFullName("player")
        name = name or UnitName("player") or "Unknown"
        realm = realm or GetRealmName() or "Unknown"
    end
    local specialization, specID
    if addon.IsForever then
        if type(GetSpecialization) == "function" then
            local ok, value = pcall(GetSpecialization)
            if ok and not addon.IsSecret(value) and type(value) == "number" then specialization = value end
        end
        if specialization and type(GetSpecializationInfo) == "function" then
            local ok, value = pcall(GetSpecializationInfo, specialization)
            if ok and not addon.IsSecret(value) and type(value) == "number" then specID = value end
        end
    else
        specialization = GetSpecialization and GetSpecialization()
        specID = specialization and GetSpecializationInfo and GetSpecializationInfo(specialization) or nil
    end
    return name .. "-" .. realm .. "#" .. tostring(specID or 0)
end

local function macroIndex(name)
    if type(GetMacroIndexByName) ~= "function" then return nil end
    local ok, index = pcall(GetMacroIndexByName, name)
    return ok and index and index > 0 and index or nil
end

local function macroInfo(index)
    if type(GetMacroInfo) ~= "function" then return nil end
    local ok, name, icon, body = pcall(GetMacroInfo, index)
    if not ok then return nil end
    return name, icon, body
end

local function maxActionSlot()
    return math.max(180, tonumber(MAX_ACTIONBAR_BUTTONS) or 0, tonumber(NUM_ACTIONBAR_BUTTONS) or 0)
end

local function reportFailure(text)
    addon.Print(text)
end

local function api(call, failure)
    if type(call) ~= "function" then reportFailure(failure); return nil end
    local ok, a, b, c = pcall(call)
    if not ok then reportFailure(failure); return nil end
    return a, b, c
end

local function messageFor(window, uid)
    if not window or not window.store then return nil end
    for _, message in ipairs(window.store:list()) do
        if message.uid == uid then return message end
    end
end

local function createButton(window, message)
    local uid = message.uid
    local button = ActionBar.buttons[uid]
    if button then return button end
    if InCombatLockdown() then return nil end
    button = CreateFrame("Button", addonName .. "Key_" .. uid, UIParent, "SecureActionButtonTemplate")
    button:SetSize(1, 1)
    button:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -100, 100)
    button:SetAlpha(0)
    button:EnableMouse(false)
    button:RegisterForClicks("LeftButtonUp", "LeftButtonDown")
    button:SetAttribute("useOnKeyDown", false)
    button:Show()
    local token = CreateFrame("Frame", nil, button, "SecureFrameTemplate")
    token:SetAllPoints(button)
    token:SetAlpha(0)
    token:EnableMouse(false)
    token:Hide()
    button.cooldownToken = token
    function button:BosunKeyRejected()
        -- Key rejections are intentionally silent: there is no panel row to flash.
    end
    function button:BosunKeyAccepted()
        local activeMessage = self.message
        if not activeMessage then return end
        local now = GetTime()
        Core.UsageState.mark(window.character, activeMessage.id, time(), "attempted")
        if addon.Advertise then addon.Advertise.CalloutUsed() end
        local macrotext = self:GetAttribute("macrotext1")
        if addon.ChatProbe and addon.ChatProbe.active then addon.ChatProbe.Expect(activeMessage, "LeftButton", macrotext) end
        window.cooldownExpiriesByMessage[activeMessage.id] = now + window.cooldownSeconds
        window.cooldownExpiries[window.intervalToken] = now + window.intervalSeconds
        window:UpdateUsageDots()
        window:ScheduleCooldownRecovery()
    end
    window.cooldownHeader:SetFrameRef("key-token-" .. uid, token)
    local cooldownPreBody = [[
        if down then return false end
        if button ~= "LeftButton" or self:GetAttribute("type1") ~= "macro"
            or not self:GetAttribute("bosun-can-send") then return false end
        local own = control:GetFrameRef("key-token-]] .. uid .. [[")
        local interval = control:GetFrameRef("interval-token")
        if own:IsShown() or interval:IsShown() then
            self:CallMethod("BosunKeyRejected")
            return false
        end
        own:Show()
        own:RegisterAutoHide(tonumber(self:GetAttribute("bosun-cooldown-seconds")) or 4)
        interval:ClearAllPoints()
        interval:SetPoint("TOPLEFT", self, "TOPLEFT")
        interval:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT")
        interval:Show()
        interval:RegisterAutoHide(tonumber(self:GetAttribute("bosun-interval-seconds")) or 0.7)
        self:CallMethod("BosunKeyAccepted")
    ]]
    SecureHandlerWrapScript(button, "OnClick", window.cooldownHeader, cooldownPreBody)
    ActionBar.buttons[uid] = button
    return button
end

function ActionBar.Update(window)
    if InCombatLockdown() then return end
    for uid in pairs(mappings()) do
        if validUID(uid) then
            local message = messageFor(window, uid)
            if message then
                local button = createButton(window, message)
                if button then
                    local macrotext = addon.CalloutMacrotext(window, message)
                    button.message = message
                    button:SetAttribute("type1", macrotext and "macro" or nil)
                    button:SetAttribute("macrotext1", macrotext)
                    button:SetAttribute("bosun-can-send", macrotext ~= nil)
                    button:SetAttribute("bosun-cooldown-seconds", window.cooldownSeconds)
                    button:SetAttribute("bosun-interval-seconds", window.intervalSeconds)
                end
            end
        end
    end
end

local scanTimer
local scanTimerDelay
local scanAfterCombat = false
local pendingForgets = {}
local scheduleScan

local function removeUnusedMacro(uid, name, index, saved, info, placements)
    local ok = type(DeleteMacro) == "function" and pcall(DeleteMacro, index)
    forget(uid, saved, info, placements)
    if ok then addon.Print("Removed unused Bosun macro " .. name .. ".") end
end

-- Right after a loading screen or a spec change the bars and macros may still
-- be loading, so a scan then only adds placements; nothing is forgotten or
-- deleted until things settle. A macro must also look unused on two scans at
-- least DELETE_CONFIRM seconds apart before it is deleted.
local SETTLE_SECONDS, DELETE_CONFIRM = 10, 5
local settleUntil = 0
local unusedSince = {}

local function settling()
    return GetTime() < settleUntil
end

function ActionBar.Settle()
    settleUntil = GetTime() + SETTLE_SECONDS
    scheduleScan(SETTLE_SECONDS + 0.5)
end

local function scanActionBars()
    if InCombatLockdown() then scanAfterCombat = true; return end
    if type(GetActionInfo) ~= "function" then return end
    local saved, info, placements = macroState()
    -- Every slot empty means the bars have not loaded yet: nothing to learn.
    local anyAction = false
    for slot = 1, maxActionSlot() do
        if GetActionInfo(slot) then anyAction = true; break end
    end
    if not anyAction then return end
    local key = characterSpecKey()
    local current = {}
    if settling() then
        current = type(placements[key]) == "table" and placements[key] or {}
    end
    placements[key] = current
    local found = {}
    for uid, name in pairs(saved) do
        if validUID(uid) and type(name) == "string" then found[uid] = { name = name, index = macroIndex(name) } end
    end
    for slot = 1, maxActionSlot() do
        local actionType, actionID = GetActionInfo(slot)
        if actionType == "macro" then
            local text = type(GetActionText) == "function" and GetActionText(slot) or nil
            for uid, macro in pairs(found) do
                if (macro.index and actionID == macro.index) or text == macro.name then current[uid] = true end
            end
        end
    end
    if settling() then
        for uid in pairs(current) do
            if type(info[uid]) == "table" then info[uid].placedEver = true end
        end
        -- A scan during settling may have replaced the one queued for its end.
        scheduleScan(settleUntil - GetTime() + 0.5)
        return
    end
    for uid, name in pairs(saved) do
        local index = macroIndex(name)
        if not index then
            -- Players may rename or delete account-wide macros themselves.
            forget(uid, saved, info, placements)
        else
            local currentName, _, body = macroInfo(index)
            if body ~= macroBody(uid) then
                -- Never reclaim a macro whose contents the player changed.
                forget(uid, saved, info, placements)
            else
                local entry = info[uid]
                if type(entry) ~= "table" then entry = { created = time() }; info[uid] = entry end
                if current[uid] then entry.placedEver = true end
                local cursorType, cursorIndex
                if type(GetCursorInfo) == "function" then cursorType, cursorIndex = GetCursorInfo() end
                if cursorType ~= "macro" or cursorIndex ~= index then
                    local placed = false
                    for _, record in pairs(placements) do
                        if type(record) == "table" and record[uid] then placed = true; break end
                    end
                    local remaining = 60 - (time() - (tonumber(entry.created) or time()))
                    if placed or (not entry.placedEver and remaining > 0) then
                        unusedSince[uid] = nil
                        if not placed then scheduleScan(remaining) end
                    elseif not unusedSince[uid] then
                        unusedSince[uid] = GetTime()
                        scheduleScan(DELETE_CONFIRM + 0.5)
                    elseif GetTime() - unusedSince[uid] >= DELETE_CONFIRM then
                        unusedSince[uid] = nil
                        removeUnusedMacro(uid, currentName or name, index, saved, info, placements)
                    else
                        scheduleScan(DELETE_CONFIRM + 0.5)
                    end
                else
                    unusedSince[uid] = nil
                end
            end
        end
    end
end

scheduleScan = function(delay)
    delay = delay or 0.5
    if InCombatLockdown() then scanAfterCombat = true; return end
    if scanTimer and scanTimerDelay and scanTimerDelay <= delay then return end
    if scanTimer and scanTimer.Cancel then scanTimer:Cancel() end
    scanTimer, scanTimerDelay = nil, nil
    local function callback()
        scanTimer, scanTimerDelay = nil, nil
        scanActionBars()
    end
    if C_Timer and C_Timer.NewTimer then
        scanTimer = C_Timer.NewTimer(delay, callback)
        scanTimerDelay = delay
    elseif C_Timer and C_Timer.After then
        scanTimer = true
        scanTimerDelay = delay
        C_Timer.After(delay, callback)
    else
        callback()
    end
end

function ActionBar.ForgetCallout(uid)
    if not validUID(uid) then return end
    if InCombatLockdown() then pendingForgets[uid] = true; scanAfterCombat = true; return end
    local saved, info, placements = macroState()
    local name = saved[uid]
    local index = type(name) == "string" and macroIndex(name) or nil
    if index then
        local currentName, _, body = macroInfo(index)
        if body == macroBody(uid) then removeUnusedMacro(uid, currentName or name, index, saved, info, placements); return end
    end
    forget(uid, saved, info, placements)
end

-- After a callout is saved, give its macro the callout's current icon, so the
-- action bar button follows edits. Macros cannot be edited in combat.
local pendingSyncs = {}
function ActionBar.SyncCallout(message)
    local uid = message and message.uid
    if not validUID(uid) then return end
    local saved = macroState()
    local name = saved[uid]
    if type(name) ~= "string" then return end
    if InCombatLockdown() then pendingSyncs[uid] = true; return end
    local index = macroIndex(name)
    if not index then return end
    local currentName, currentIcon, body = macroInfo(index)
    -- Only Bosun's own, unedited macro is ever changed.
    if body ~= macroBody(uid) or currentIcon == macroIcon(message) then return end
    if type(EditMacro) == "function" then pcall(EditMacro, index, currentName or name, macroIcon(message), body) end
end

function ActionBar.PickupCallout(message)
    if InCombatLockdown() then addon.Print("Drag callouts to your action bar after combat."); return end
    if not validUID(message and message.uid) then return end
    local window = addon.window
    local uid, name, body = message.uid, macroName(message), macroBody(message.uid)
    local saved, info, placements = macroState()
    local index = saved[uid] and api(function() return GetMacroIndexByName(saved[uid]) end, "Could not find the Bosun macro.")
    if index and index > 0 then
        local currentName, _, currentBody = api(function() return GetMacroInfo(index) end, "Could not inspect the Bosun macro.")
        if currentName == nil then return end
        if currentBody ~= body then
            -- A player-owned edit ends Bosun's ownership of this macro.
            forget(uid, saved, info, placements)
            return
        end
    else
        local candidate = 1
        while name do
            local existing = api(function() return GetMacroIndexByName(name) end, "Could not inspect macro slots.")
            if existing == nil then return end
            if existing <= 0 then break end
            candidate = candidate + 1
            name = macroName(message, candidate)
        end
        if not name then
            reportFailure("Every macro name for " .. tostring(message.label) .. " is already taken.")
            return
        end
        local account = api(function() return GetNumMacros() end, "Could not inspect macro slots.")
        if account == nil then return end
        if MAX_ACCOUNT_MACROS and account >= MAX_ACCOUNT_MACROS then
            reportFailure("No free account macro slots (Bosun needs one per callout on your bars).")
            return
        end
        index = api(function() return CreateMacro(name, macroIcon(message), body) end, "Could not create the Bosun macro.")
        if not index or index <= 0 then return end
        saved[uid] = name
        info[uid] = { created = time() }
        if not ActionBar.announced then
            addon.Print("Drop it on an action bar and bind that slot. It uses one account macro slot.")
            ActionBar.announced = true
        end
    end
    ActionBar.Update(window)
    api(function() return PickupMacro(index) end, "Could not pick up the Bosun macro.")
    scheduleScan()
end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("ACTIONBAR_SLOT_CHANGED")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
addon.RegisterEventSafe(events, "PLAYER_SPECIALIZATION_CHANGED")
events:RegisterEvent("UPDATE_MACROS")
addon.RegisterEventSafe(events, "ACTIVE_PLAYER_SPECIALIZATION_CHANGED")
-- Bars fire ACTIONBAR_SLOT_CHANGED once per slot (about 180 at login or a
-- spec swap): update the key buttons once, on the next frame.
local updateQueued = false
local function scheduleUpdate()
    if updateQueued then return end
    updateQueued = true
    C_Timer.After(0, function()
        updateQueued = false
        if addon.window then ActionBar.Update(addon.window) end
    end)
end

events:SetScript("OnEvent", function(_, event, unit)
    if event == "PLAYER_REGEN_ENABLED" then
        local needsScan = scanAfterCombat
        for uid in pairs(pendingForgets) do
            pendingForgets[uid] = nil
            ActionBar.ForgetCallout(uid)
        end
        for uid in pairs(pendingSyncs) do
            pendingSyncs[uid] = nil
            local message = messageFor(addon.window, uid)
            if message then ActionBar.SyncCallout(message) end
        end
        scanAfterCombat = false
        if needsScan then scheduleScan() end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ACTIVE_PLAYER_SPECIALIZATION_CHANGED"
        or (event == "PLAYER_SPECIALIZATION_CHANGED" and unit == "player") then
        ActionBar.Settle()
    elseif event ~= "PLAYER_SPECIALIZATION_CHANGED" then
        scheduleScan()
    end
    -- At combat end update at once: a pull next frame would drop it.
    if event == "PLAYER_REGEN_ENABLED" then
        if addon.window then ActionBar.Update(addon.window) end
    else
        scheduleUpdate()
    end
end)

