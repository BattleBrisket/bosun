local _, addon = ...

-- /bosun bossprobe: a diagnostic of every signal that could tell which
-- raid boss a callout is for (the encounter being fought, the map floor, the
-- Encounter Journal and kill state, the target, boss units and nameplates).
-- It only reports; nothing else reads it. Midnight hides some values as
-- secrets and blocks some calls, so every read is guarded and shown as SECRET,
-- BLOCKED or missing rather than inspected: a value is checked for secret
-- before it is compared, tested, indexed or used as a key. The snapshot and
-- the event handler also run under pcall, so a missed case logs "probe error"
-- instead of raising a Lua error mid-raid. Results are kept in
-- BosunDB.bossProbe so they reach SavedVariables after a /reload.

local MAX_LINES = 600
local MAX_PLATES = 20
local unpackValues = table.unpack or unpack
local recording = false
local lastEncounter = "none seen this session"
local platesSeen, plateLines = {}, 0

local secret = addon.IsSecret

local function show(value)
    if secret(value) then return "SECRET" end
    if value == nil then return "nil" end
    return tostring(value)
end

local function pack(...)
    return { n = select("#", ...), ... }
end

-- Calls fn safely: "ok" and its results, or "missing" / "BLOCKED".
local function call(fn, ...)
    if type(fn) ~= "function" then return "missing" end
    local results = pack(pcall(fn, ...))
    if not results[1] then return "BLOCKED" end
    return "ok", unpackValues(results, 2, results.n)
end

local function readable(value)
    return not secret(value) and value ~= nil
end

local function isTable(value)
    return not secret(value) and type(value) == "table"
end

local function npcID(guid)
    if not readable(guid) or type(guid) ~= "string" then return nil end
    return guid:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
end

local function describeUnit(unit)
    local status, exists = call(UnitExists, unit)
    if status ~= "ok" then return unit .. ": " .. status end
    if secret(exists) then return unit .. ": exists=SECRET" end
    if not exists then return nil end
    local _, name = call(UnitName, unit)
    local guidStatus, guid = call(UnitGUID, unit)
    local _, classification = call(UnitClassification, unit)
    local _, level = call(UnitLevel, unit)
    local _, hostile = call(UnitCanAttack, "player", unit)
    return ("%s: name=%s npc=%s class=%s level=%s attackable=%s guid=%s"):format(unit, show(name),
        show(npcID(guid)), show(classification), show(level), show(hostile),
        guidStatus == "ok" and show(guid) or guidStatus)
end

-- Indirect identity: values that might tell which creature a unit is when
-- its name and GUID are secret. Encounter Journal creatures carry display
-- IDs, so a readable model display ID would identify a boss. The model is a
-- 1x1 frame off the screen; a model still loading reports 0.
local model
local function identify(unit)
    local status, exists = call(UnitExists, unit)
    if status ~= "ok" or secret(exists) or not exists then return nil end
    local parts = {}
    local function part(label, fn, ...)
        local callStatus, value = call(fn, ...)
        parts[#parts + 1] = label .. "=" .. (callStatus == "ok" and show(value) or callStatus)
    end
    part("type", UnitCreatureType, unit)
    part("family", UnitCreatureFamily, unit)
    part("healthMax", UnitHealthMax, unit)
    part("bossMob", UnitIsBossMob, unit)
    part("raidIcon", GetRaidTargetIndex, unit)
    if not model then
        model = CreateFrame("PlayerModel", nil, UIParent)
        model:SetSize(1, 1)
        model:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 10, -10)
    end
    call(model.ClearModel, model)
    local setStatus = call(model.SetUnit, model, unit)
    if setStatus == "ok" then
        part("displayID", model.GetDisplayInfo, model)
        part("modelFile", model.GetModelFileID, model)
    else
        parts[#parts + 1] = "model=" .. setStatus
    end
    for index = 1, 5 do
        local sameStatus, same = call(UnitIsUnit, unit, "boss" .. index)
        if sameStatus ~= "ok" then
            parts[#parts + 1] = "isBoss" .. index .. "=" .. sameStatus
        elseif secret(same) or same then
            parts[#parts + 1] = "isBoss" .. index .. "=" .. show(same)
        end
    end
    local tipStatus, data = call(C_TooltipInfo and C_TooltipInfo.GetUnit, unit)
    if tipStatus ~= "ok" then
        parts[#parts + 1] = "tooltip=" .. tipStatus
    elseif not isTable(data) then
        parts[#parts + 1] = "tooltip=" .. show(data)
    else
        parts[#parts + 1] = "tooltip.guid=" .. show(data.guid)
        parts[#parts + 1] = "tooltip.id=" .. show(data.id)
        local lines = {}
        if isTable(data.lines) then
            for index = 1, math.min(#data.lines, 3) do
                local line = data.lines[index]
                lines[#lines + 1] = isTable(line) and show(line.leftText) or show(line)
            end
        else
            lines[1] = show(data.lines)
        end
        parts[#parts + 1] = "tooltip.lines=[" .. table.concat(lines, " / ") .. "]"
    end
    return "  " .. unit .. " identity: " .. table.concat(parts, " ")
end

local function save(lines)
    BosunDB = BosunDB or {}
    local log = BosunDB.bossProbe or {}
    BosunDB.bossProbe = log
    for _, line in ipairs(lines) do log[#log + 1] = line end
    while #log > MAX_LINES do table.remove(log, 1) end
end

local function stamp()
    return date and date("%H:%M:%S") or "?"
end

local function snapshot()
    local lines = {}
    local function add(text) lines[#lines + 1] = text end
    add("=== snapshot " .. stamp() .. " ===")
    local _, combat = call(InCombatLockdown)
    local _, inProgress = call(IsEncounterInProgress)
    add(("combat=%s encounterInProgress=%s lastEncounter=%s"):format(show(combat), show(inProgress), lastEncounter))

    local _, name, instanceType, difficultyID, difficultyName, _, _, _, instanceID = call(GetInstanceInfo)
    add(("instance: %s | type=%s | difficulty=%s (%s) | instanceID=%s"):format(show(name), show(instanceType),
        show(difficultyName), show(difficultyID), show(instanceID)))
    local function text(fn)
        local status, value = call(fn)
        return status == "ok" and show(value) or status
    end
    add(("zone=%s | subzone=%s | minimap=%s | real=%s"):format(text(GetZoneText), text(GetSubZoneText),
        text(GetMinimapZoneText), text(GetRealZoneText)))

    local map = C_Map or {}
    local mapStatus, mapID = call(map.GetBestMapForUnit, "player")
    local mapName = "?"
    if readable(mapID) then
        local _, info = call(map.GetMapInfo, mapID)
        mapName = isTable(info) and show(info.name) or "?"
    end
    local position = "?"
    if readable(mapID) then
        local status, vector = call(map.GetPlayerMapPosition, mapID, "player")
        if status ~= "ok" then
            position = status
        elseif secret(vector) then
            position = "SECRET"
        elseif vector == nil then
            position = "nil (hidden)"
        elseif isTable(vector) then
            local _, x, y = call(vector.GetXY, vector)
            position = show(x) .. ", " .. show(y)
        else
            position = show(vector)
        end
    end
    add(("map: id=%s (%s) name=%s | player position=%s"):format(show(mapID), mapStatus, mapName, position))

    -- The raid's bosses from the Encounter Journal, with kill state. The
    -- journal instance is passed to each call, so the journal's own selection
    -- (what an open Encounter Journal shows) is left alone.
    local journalStatus, journalInstance = call(EJ_GetInstanceForMap, mapID)
    add(("journal instance=%s (%s)"):format(show(journalInstance), journalStatus))
    if readable(journalInstance) and journalInstance ~= 0 then
        local raidLocks = C_RaidLocks or {}
        for index = 1, 30 do
            local status, bossName, _, journalEncounterID, _, _, _, dungeonEncounterID =
                call(EJ_GetEncounterInfoByIndex, index, journalInstance)
            if status ~= "ok" or secret(bossName) or bossName == nil then
                if secret(bossName) then add(("  boss %d: SECRET"):format(index)) end
                break
            end
            local _, killed = call(raidLocks.IsEncounterComplete, instanceID, dungeonEncounterID, difficultyID)
            local creatures = {}
            if readable(journalEncounterID) then
                for creature = 1, 8 do
                    local creatureStatus, _, creatureName, _, displayInfo = call(EJ_GetCreatureInfo, creature, journalEncounterID)
                    if creatureStatus ~= "ok" or (not secret(creatureName) and creatureName == nil) then break end
                    creatures[#creatures + 1] = show(creatureName) .. " (display " .. show(displayInfo) .. ")"
                end
            end
            add(("  boss %d: %s | journal=%s encounter=%s killed=%s | creatures: %s"):format(index, show(bossName),
                show(journalEncounterID), show(dungeonEncounterID), show(killed), table.concat(creatures, ", ")))
        end
    end
    local journal = C_EncounterJournal or {}
    local pinsStatus, pins = call(journal.GetEncountersOnMap, mapID)
    if pinsStatus ~= "ok" or not isTable(pins) then
        add("boss pins on this map: " .. (pinsStatus == "ok" and show(pins) or pinsStatus))
    else
        add(("boss pins on this map: %d"):format(#pins))
        for _, pin in ipairs(pins) do
            if isTable(pin) then
                local _, pinName, _, _, _, _, _, pinEncounter = call(EJ_GetEncounterInfo, pin.encounterID)
                add(("  pin: %s | journal=%s encounter=%s at %s, %s"):format(show(pinName), show(pin.encounterID),
                    show(pinEncounter), show(pin.mapX), show(pin.mapY)))
            else
                add("  pin: " .. show(pin))
            end
        end
    end

    for _, unit in ipairs({ "target", "mouseover", "focus" }) do
        add(describeUnit(unit) or (unit .. ": none"))
        local identity = identify(unit)
        if identity then add(identity) end
    end
    for index = 1, 5 do
        local line = describeUnit("boss" .. index)
        if line then
            add(line)
            local identity = identify("boss" .. index)
            if identity then add(identity) end
        end
    end
    local plateStatus, plates = call(C_NamePlate and C_NamePlate.GetNamePlates)
    if plateStatus ~= "ok" or not isTable(plates) then
        add("nameplates: " .. (plateStatus == "ok" and show(plates) or plateStatus))
    else
        add(("nameplates: %d visible"):format(#plates))
        for index = 1, math.min(#plates, MAX_PLATES) do
            -- Nameplate frames can be restricted in instances; read each
            -- under pcall.
            local ok, line = pcall(function()
                local plate = plates[index]
                if not isTable(plate) then return "plate=" .. show(plate) end
                local unit = plate.namePlateUnitToken
                if not readable(unit) and isTable(plate.UnitFrame) then unit = plate.UnitFrame.unit end
                if not readable(unit) then return "plate unit=" .. show(unit) end
                return describeUnit(unit) or (unit .. ": gone")
            end)
            add("  " .. (ok and line or "plate: BLOCKED"))
        end
    end
    return lines
end

local function record(text)
    save({ stamp() .. " " .. text })
end

-- Encounter events are always noted (cheaply) so a snapshot can name the last
-- one; everything else is logged only while recording.
local ALWAYS = { "ENCOUNTER_START", "ENCOUNTER_END", "BOSS_KILL" }
local RECORDED = {
    "PLAYER_TARGET_CHANGED", "NAME_PLATE_UNIT_ADDED", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS",
    "ZONE_CHANGED_NEW_AREA", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "INSTANCE_ENCOUNTER_ENGAGE_UNIT",
}

local events = CreateFrame("Frame")
for _, event in ipairs(ALWAYS) do addon.RegisterEventSafe(events, event) end

local function setRecording(on)
    recording = on
    platesSeen, plateLines = {}, 0
    for _, event in ipairs(RECORDED) do
        if on then addon.RegisterEventSafe(events, event) else events:UnregisterEvent(event) end
    end
end

local function onEvent(event, ...)
    if event == "ENCOUNTER_START" or event == "ENCOUNTER_END" or event == "BOSS_KILL" then
        local encounterID, encounterName = ...
        lastEncounter = ("%s %s (%s) at %s"):format(event, show(encounterName), show(encounterID), stamp())
        if recording then
            local details = {}
            for index = 1, select("#", ...) do details[index] = show((select(index, ...))) end
            record(event .. ": " .. table.concat(details, ", "))
        end
        return
    end
    if not recording then return end
    if event == "PLAYER_TARGET_CHANGED" then
        record("target: " .. (describeUnit("target") or "none"))
        local identity = identify("target")
        if identity then record(identity) end
        -- The model loads over a moment; read it again once it has.
        if C_Timer and C_Timer.After then
            C_Timer.After(1, function()
                local ok, later = pcall(identify, "target")
                if ok and later then record("1s later" .. later) end
            end)
        end
    elseif event == "NAME_PLATE_UNIT_ADDED" then
        local unit = ...
        if not readable(unit) then
            record("nameplate added: unit=SECRET")
            return
        end
        -- Names and GUIDs are secret in instances, so plates are told apart
        -- by the line logged (classification, level, ...) without its unit
        -- token: each different line once.
        local line = describeUnit(unit) or unit
        local key = line:gsub("^[^:]*: ", "")
        if platesSeen[key] then return end
        platesSeen[key] = true
        plateLines = plateLines + 1
        if plateLines <= 150 then record("nameplate added: " .. line) end
    elseif event == "INSTANCE_ENCOUNTER_ENGAGE_UNIT" then
        local engaged = {}
        for index = 1, 5 do engaged[#engaged + 1] = describeUnit("boss" .. index) end
        record("boss units: " .. (#engaged > 0 and table.concat(engaged, " | ") or "none"))
    elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
        record(event == "PLAYER_REGEN_DISABLED" and "entered combat" or "left combat")
    else
        local _, mapID = call(C_Map and C_Map.GetBestMapForUnit, "player")
        local _, subzone = call(GetSubZoneText)
        record(("%s: map=%s subzone=%s"):format(event, show(mapID), show(subzone)))
    end
end

events:SetScript("OnEvent", function(_, event, ...)
    local ok, failure = pcall(onEvent, event, ...)
    if not ok and recording then record(("probe error in %s: %s"):format(event, show(failure))) end
end)

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.bossprobe = function(rest)
    local action = (rest or ""):lower():match("^%s*(%S*)")
    if action == "on" or action == "off" then
        setRecording(action == "on")
        record("recording " .. action)
        addon.Print("boss probe recording " .. action
            .. (action == "on" and " — target bosses, walk between rooms, pull, then /reload so it is saved" or ""))
    elseif action == "show" then
        BosunDB = BosunDB or {}
        addon.ShowLog(BosunDB.bossProbe or {}, "Bosun boss probe")
    elseif action == "clear" then
        BosunDB = BosunDB or {}
        BosunDB.bossProbe = {}
        addon.Print("boss probe log cleared")
    elseif action == "" then
        local ok, lines = pcall(snapshot)
        if not ok then lines = { "=== snapshot " .. stamp() .. " ===", "probe error: " .. show(lines) } end
        save(lines)
        addon.ShowLog(lines, "Bosun boss probe")
        addon.Print(("boss probe: %d lines saved (/reload writes them to disk). /bosun bossprobe on|off|show|clear"):format(#lines))
    else
        addon.Print("/bosun bossprobe [on|off|show|clear]")
    end
end
