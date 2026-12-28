local addonName, addon = ...

addon.IsForever = WOW_PROJECT_CAMELOT ~= nil and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT

addon.name = addonName
addon.version = "0.3.0"
addon.Core = addon.Core or {}

local sequence = 0
function addon.NewID(prefix)
    sequence = sequence + 1
    return string.format("%s-%d-%d", prefix or "bosun", time(), sequence)
end

function addon.Print(message)
    print("|cff33ff99Bosun|r " .. tostring(message))
end

-- Diagnostic log (/bosun log on). Lines are kept in the saved variables
-- (BosunDB.debugLog, newest last) so they survive /reload and can be read
-- from the SavedVariables file, or copied in game with /bosun log show.
local LOG_LIMIT = 800
-- Trimmed in place: a full log must not be copied for every new line.
local function capLog(entries)
    while #entries > LOG_LIMIT do table.remove(entries, 1) end
    return entries
end
-- Midnight secret values may only be passed to the game, never inspected.
function addon.IsSecret(value)
    return issecretvalue ~= nil and issecretvalue(value) == true
end
-- Some clients do not know every Retail event.
function addon.RegisterEventSafe(frame, event)
    return pcall(frame.RegisterEvent, frame, event)
end

-- Chat names can carry a realm suffix even when unit names do not.
function addon.ChatPlayerName(name)
    if addon.IsSecret(name) or type(name) ~= "string" then return nil end
    if type(Ambiguate) == "function" then
        local ok, result = pcall(Ambiguate, name, "none")
        if not ok or addon.IsSecret(result) or type(result) ~= "string" then return nil end
        return result
    end
    return name
end
-- The realm name, or nil when the client has none (Forever returns "").
function addon.RealmName()
    if type(GetRealmName) ~= "function" then return nil end
    local ok, value = pcall(GetRealmName)
    if not ok or addon.IsSecret(value) or type(value) ~= "string" or value == "" then return nil end
    return value
end

function addon.FullPlayerName(unit)
    if not UnitName then return nil end
    local name, second
    if addon.IsForever then
        local ok
        ok, name, second = pcall(UnitName, unit)
        if not ok then return nil end
    else
        name, second = UnitName(unit)
    end
    if addon.IsSecret(name) or addon.IsSecret(second) or type(name) ~= "string" or name == "" then return nil end
    if type(second) == "string" and second ~= "" then
        return name .. (addon.IsForever and " " or "-") .. second
    end
    return name
end
function addon.LogEnabled()
    return type(BosunDB) == "table" and type(BosunDB.settings) == "table" and BosunDB.settings.debugLog == true
end
function addon.Log(text, ...)
    if not addon.LogEnabled() then return end
    if select("#", ...) > 0 then text = text:format(...) end
    local log = BosunDB.debugLog
    if type(log) ~= "table" then log = {}; BosunDB.debugLog = log end
    log[#log + 1] = ("%s %.3f %s"):format(date and date("%H:%M:%S") or "", GetTime and GetTime() or 0, tostring(text))
    BosunDB.debugLog = capLog(log)
end
addon.CapDebugLog = function()
    if type(BosunDB) == "table" and type(BosunDB.debugLog) == "table" then BosunDB.debugLog = capLog(BosunDB.debugLog) end
end
