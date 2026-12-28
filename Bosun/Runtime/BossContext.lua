local _, addon = ...

-- Which raid bosses may be pulled next, for callouts limited to some bosses
-- (scope.bosses). Midnight hides the player's position and every NPC's
-- identity, but the Encounter Journal, kill state, the map floor, its boss
-- pins and the subzone stay readable. So the candidates are this raid's
-- bosses that are still alive and pinned on the player's floor, narrowed by
-- room (Data/BossRooms.lua) where a floor has several. nil means unknown (not
-- in a raid, or nothing readable): then every boss's callouts show.
-- Callouts are secure buttons that cannot change in combat, so the answer is
-- only worked out out of combat; during a fight the last one stands.
-- Every read is guarded and checked for secret before it is compared,
-- indexed or used as a key.
local BossContext = { current = nil }
addon.BossContext = BossContext

local secret = addon.IsSecret

local function call(fn, ...)
    if type(fn) ~= "function" then return false end
    return pcall(fn, ...)
end

local function number(value)
    if secret(value) or type(value) ~= "number" then return nil end
    return value
end

-- Kills seen this visit (ENCOUNTER_END can arrive before the lockout shows
-- them), for one instance and difficulty.
local killed, killedVisit = {}, nil

-- "instanceID:difficultyID", or nil when either is unreadable.
local function visitOf(instanceID, difficultyID)
    return number(instanceID) and number(difficultyID) and (instanceID .. ":" .. difficultyID) or nil
end

-- Kills from another visit are dropped first. A kill can come before any
-- refresh this visit (a /reload in combat), so it sets the visit itself.
local function startVisit(visit)
    if visit ~= killedVisit then killed, killedVisit = {}, visit end
end

-- A journal instance's bosses in journal order: { name, journalID,
-- encounterID }. The journal instance is passed to each call, so an open
-- Encounter Journal keeps its own selection. The editor lists these too.
function BossContext.journalBosses(journalInstanceID)
    local bosses = {}
    if not number(journalInstanceID) or journalInstanceID == 0 then return bosses end
    for index = 1, addon.Core.Schema.MAX_BOSSES do
        local ok, name, _, journalID, _, _, _, encounterID = call(EJ_GetEncounterInfoByIndex, index, journalInstanceID)
        if not ok or secret(name) or type(name) ~= "string" then break end
        journalID, encounterID = number(journalID), number(encounterID)
        if journalID and encounterID then
            bosses[#bosses + 1] = { name = name, journalID = journalID, encounterID = encounterID }
        end
    end
    return bosses
end

local function isKilled(instanceID, encounterID, difficultyID)
    if killed[encounterID] then return true end
    local locks = C_RaidLocks
    local ok, complete = call(type(locks) == "table" and locks.IsEncounterComplete, instanceID, encounterID, difficultyID)
    return ok and not secret(complete) and complete == true
end

local function compute()
    if addon.IsForever then return nil end
    local ok, _, instanceType = call(IsInInstance)
    if not ok or secret(instanceType) or instanceType ~= "raid" then
        killed, killedVisit = {}, nil
        return nil
    end
    local _, _, _, difficultyID, _, _, _, _, instanceID = call(GetInstanceInfo)
    startVisit(visitOf(instanceID, difficultyID))

    local okMap, mapID = call(C_Map and C_Map.GetBestMapForUnit, "player")
    mapID = okMap and number(mapID)
    if not mapID then return nil end
    local okJournal, journalInstance = call(EJ_GetInstanceForMap, mapID)
    local alive = {}
    for _, boss in ipairs(BossContext.journalBosses(okJournal and journalInstance)) do
        if not isKilled(instanceID, boss.encounterID, difficultyID) then alive[boss.journalID] = boss.encounterID end
    end
    -- Pins name journal encounters.
    local okPins, pins = call(C_EncounterJournal and C_EncounterJournal.GetEncountersOnMap, mapID)
    if not okPins or secret(pins) or type(pins) ~= "table" then return nil end
    local candidates, count = {}, 0
    for _, pin in ipairs(pins) do
        local journalID = not secret(pin) and type(pin) == "table" and number(pin.encounterID)
        local encounterID = journalID and alive[journalID]
        if encounterID and not candidates[encounterID] then
            candidates[encounterID] = true
            count = count + 1
        end
    end
    if count == 0 then return nil end
    if count > 1 then
        local rooms = addon.BossRooms and addon.BossRooms[mapID]
        local okZone, subzone = call(GetSubZoneText)
        local roomBoss = rooms and okZone and not secret(subzone) and type(subzone) == "string" and rooms[subzone]
        if roomBoss and candidates[roomBoss] then candidates = { [roomBoss] = true } end
    end
    return candidates
end

-- Works out the candidates now: a set of encounter IDs, or nil (unknown).
function BossContext.refresh()
    local ok, result = pcall(compute)
    BossContext.current = ok and result or nil
    return BossContext.current
end

local EVENTS = { "PLAYER_ENTERING_WORLD", "ZONE_CHANGED", "ZONE_CHANGED_INDOORS", "ZONE_CHANGED_NEW_AREA",
    "ENCOUNTER_END", "BOSS_KILL", "PLAYER_REGEN_ENABLED", "UPDATE_INSTANCE_INFO" }
local events = CreateFrame("Frame")
for _, event in ipairs(EVENTS) do addon.RegisterEventSafe(events, event) end
events:SetScript("OnEvent", function(_, event, ...)
    if event == "ENCOUNTER_END" or event == "BOSS_KILL" then
        -- ENCOUNTER_END: encounterID, name, difficulty, size, success (1 on a
        -- kill). BOSS_KILL: encounterID, name, and only fires on a kill.
        local encounterID, _, _, _, success = ...
        if event == "BOSS_KILL" then success = 1 end
        if number(encounterID) and not secret(success) and success == 1 then
            local _, _, _, difficultyID, _, _, _, _, instanceID = call(GetInstanceInfo)
            startVisit(visitOf(instanceID, difficultyID))
            killed[encounterID] = true
        end
    end
    -- In combat the panel cannot change; PLAYER_REGEN_ENABLED catches up.
    if InCombatLockdown() then return end
    BossContext.refresh()
    if addon.window then addon.window:RequestRender() end
end)
