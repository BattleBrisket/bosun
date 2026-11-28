local addonName, addon = ...

addon.name = addonName
addon.version = "0.1.0"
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
