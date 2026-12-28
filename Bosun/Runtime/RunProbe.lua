local _, addon = ...

-- /bosun runprobe: a diagnostic of the Mythic+ run values a "specials"
-- condition could use (the battle rez pool, deaths, timer, enemy forces,
-- affixes, Bloodlust lockouts, the group's state, own talents), and whether
-- Midnight hides them during a key or in combat. It only reports; nothing
-- else reads it. Every read is guarded and shown as SECRET, BLOCKED or
-- missing rather than inspected: a value is checked for secret before it is
-- compared, tested, indexed or formatted. Results are kept in
-- BosunDB.runProbe so they reach SavedVariables after a /reload.

local MAX_LINES = 2000
local unpackValues = table.unpack or unpack
local secret = addon.IsSecret

-- Spell IDs to look at. Unverified for 12.x where noted in the research; a
-- missing or renamed spell shows as nil, which is itself the answer.
local BREZ = { { 20484, "Rebirth" }, { 61999, "Raise Ally" }, { 391054, "Intercession" }, { 20707, "Soulstone" } }
local LOCKOUTS = { { 57724, "Sated" }, { 57723, "Exhaustion" }, { 80354, "Temporal Displacement" },
    { 264689, "Fatigued" }, { 390435, "Exhaustion (Evoker)" } }
local TALENTS = { { 1266819, "Death Notes" } }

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

local function isTable(value)
    return not secret(value) and type(value) == "table"
end

-- "label=value ..." for the named fields of a returned table.
local function fields(value, names)
    if not isTable(value) then return show(value) end
    local parts = {}
    for _, name in ipairs(names) do parts[#parts + 1] = name .. "=" .. show(value[name]) end
    return table.concat(parts, " ")
end

-- All results of a call, shown.
local function results(fn, ...)
    local packed = pack(call(fn, ...))
    if packed[1] ~= "ok" then return packed[1] end
    local parts = {}
    for index = 2, packed.n do parts[#parts + 1] = show(packed[index]) end
    return #parts > 0 and table.concat(parts, ", ") or "(nothing)"
end

local function stamp()
    return date and date("%H:%M:%S") or "?"
end

local function save(lines)
    BosunDB = BosunDB or {}
    local log = BosunDB.runProbe or {}
    BosunDB.runProbe = log
    for _, line in ipairs(lines) do log[#log + 1] = line end
    while #log > MAX_LINES do table.remove(log, 1) end
end

local function snapshot(reason)
    local lines = {}
    local function add(text) lines[#lines + 1] = text end
    local _, combat = call(InCombatLockdown)
    add(("=== run snapshot %s (%s) combat=%s ==="):format(stamp(), reason or "manual", show(combat)))

    -- Restrictions: what the game is currently limiting for addons.
    add("chat lockdown: " .. results(C_ChatInfo and C_ChatInfo.InChatMessagingLockdown))
    local restricted = C_RestrictedActions and C_RestrictedActions.GetAddOnRestrictionState
    local kinds = Enum and Enum.AddOnRestrictionType
    if type(restricted) == "function" and isTable(kinds) then
        local parts = {}
        for name, id in pairs(kinds) do parts[#parts + 1] = name .. "=" .. results(restricted, id) end
        table.sort(parts)
        add("restrictions: " .. table.concat(parts, " "))
    else
        add("restrictions: missing")
    end

    -- The key.
    local CM = C_ChallengeMode or {}
    add("key: active=" .. results(CM.IsChallengeModeActive) .. " map=" .. results(CM.GetActiveChallengeMapID)
        .. " keystone=" .. results(CM.GetActiveKeystoneInfo))
    add("deaths: " .. results(CM.GetDeathCount) .. " | elapsed: " .. results(GetWorldElapsedTime, 1))
    add("completion: " .. (function()
        local status, info = call(CM.GetChallengeCompletionInfo)
        if status ~= "ok" then return status end
        return fields(info, { "mapChallengeModeID", "level", "time", "onTime", "keystoneUpgradeLevels" })
    end)())
    local MP = C_MythicPlus or {}
    add("affixes: " .. (function()
        local status, affixes = call(MP.GetCurrentAffixes)
        if status ~= "ok" then return status end
        if not isTable(affixes) then return show(affixes) end
        local ids = {}
        for _, affix in ipairs(affixes) do ids[#ids + 1] = isTable(affix) and show(affix.id) or show(affix) end
        return table.concat(ids, ",")
    end)() .. " | owned keystone level: " .. results(MP.GetOwnedKeystoneLevel))

    -- Enemy forces and other scenario criteria.
    local SI = C_ScenarioInfo or {}
    local stepStatus, step = call(SI.GetScenarioStepInfo)
    local count = stepStatus == "ok" and isTable(step) and step.numCriteria or nil
    add("scenario step: " .. (stepStatus == "ok" and fields(step, { "title", "numCriteria" }) or stepStatus))
    if not secret(count) and type(count) == "number" then
        for index = 1, math.min(count, 6) do
            local status, info = call(SI.GetCriteriaInfo, index)
            add(("  criteria %d: %s"):format(index, status == "ok" and fields(info,
                { "description", "quantity", "totalQuantity", "quantityString", "isWeightedProgress", "completed" }) or status))
        end
    end

    -- The battle rez pool, as each rez spell reports it.
    for _, spell in ipairs(BREZ) do
        local id, name = spell[1], spell[2]
        local chargeStatus, charges = call(C_Spell and C_Spell.GetSpellCharges, id)
        local cdStatus, cooldown = call(C_Spell and C_Spell.GetSpellCooldown, id)
        add(("brez %s (%d): charges %s | cooldown %s"):format(name, id,
            chargeStatus == "ok" and fields(charges, { "currentCharges", "maxCharges", "cooldownStartTime", "cooldownDuration" }) or chargeStatus,
            cdStatus == "ok" and fields(cooldown, { "startTime", "duration", "isEnabled" }) or cdStatus))
    end

    -- Bloodlust lockouts on the player.
    local lockouts = {}
    for _, aura in ipairs(LOCKOUTS) do
        local status, data = call(C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID, aura[1])
        local value
        if status ~= "ok" then value = status
        elseif data == nil then value = "no"
        elseif isTable(data) then value = "yes, expires " .. show(data.expirationTime)
        else value = show(data) end
        lockouts[#lockouts + 1] = aura[2] .. "=" .. value
    end
    add("lust lockouts: " .. table.concat(lockouts, " "))

    -- The group.
    for _, unit in ipairs({ "player", "party1", "party2", "party3", "party4" }) do
        local status, exists = call(UnitExists, unit)
        if status ~= "ok" then
            add(unit .. ": " .. status)
        elseif secret(exists) then
            add(unit .. ": exists=SECRET")
        elseif exists then
            local _, _, classFile = call(UnitClass, unit)
            local guidStatus, guid = call(UnitGUID, unit)
            local guidState = guidStatus ~= "ok" and guidStatus or (secret(guid) and "SECRET" or (guid and "readable" or "nil"))
            add(("%s: class=%s role=%s dead=%s connected=%s mana=%s/%s guid=%s"):format(unit, show(classFile),
                results(UnitGroupRolesAssigned, unit), results(UnitIsDeadOrGhost, unit), results(UnitIsConnected, unit),
                results(UnitPower, unit, 0), results(UnitPowerMax, unit, 0), guidState))
        end
    end

    -- Own talents that change what a callout should say.
    local talents = {}
    for _, talent in ipairs(TALENTS) do talents[#talents + 1] = talent[2] .. "=" .. results(IsPlayerSpell, talent[1]) end
    add("my talents: " .. table.concat(talents, " "))
    return lines
end

local function capture(reason)
    local ok, lines = pcall(snapshot, reason)
    if not ok then lines = { "=== run snapshot " .. stamp() .. " ===", "probe error: " .. show(lines) } end
    save(lines)
    return lines
end

-- While recording: the key's start and end, a moment into each fight, each
-- fight's end, and boss pulls and kills.
local RECORDED = {
    "CHALLENGE_MODE_START", "CHALLENGE_MODE_COMPLETED", "CHALLENGE_MODE_RESET", "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED", "ENCOUNTER_START", "ENCOUNTER_END", "PLAYER_DEAD",
}
local events = CreateFrame("Frame")
addon.RunProbe = { events = events }
events:RegisterEvent("PLAYER_LOGIN")
local recording = false

local function setRecording(on)
    recording = on
    BosunDB = BosunDB or {}
    BosunDB.runProbeRecording = on or nil
    for _, event in ipairs(RECORDED) do
        if on then addon.RegisterEventSafe(events, event) else events:UnregisterEvent(event) end
    end
end

local function onEvent(event)
    if event == "PLAYER_LOGIN" then
        -- Recording survives a /reload.
        if BosunDB and BosunDB.runProbeRecording then setRecording(true) end
        return
    end
    if not recording then return end
    if event == "PLAYER_REGEN_DISABLED" then
        -- Combat has just begun: read the values a moment into the fight.
        if C_Timer and C_Timer.After then
            C_Timer.After(3, function()
                if recording and InCombatLockdown() then capture("3s into combat") end
            end)
        end
        return
    end
    capture(event)
end

events:SetScript("OnEvent", function(_, event, ...)
    local ok, failure = pcall(onEvent, event, ...)
    if not ok and recording then save({ ("%s probe error in %s: %s"):format(stamp(), event, show(failure)) }) end
end)

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.runprobe = function(rest)
    local action = (rest or ""):lower():match("^%s*(%S*)")
    if action == "on" or action == "off" then
        setRecording(action == "on")
        save({ stamp() .. " recording " .. action })
        addon.Print("run probe recording " .. action
            .. (action == "on" and " \226\128\148 run a key (it stays on across /reload), then /bosun runprobe off and /reload so it is saved" or ""))
    elseif action == "show" then
        BosunDB = BosunDB or {}
        addon.ShowLog(BosunDB.runProbe or {}, "Bosun run probe")
    elseif action == "clear" then
        BosunDB = BosunDB or {}
        BosunDB.runProbe = {}
        addon.Print("run probe log cleared")
    elseif action == "" then
        local lines = capture("manual")
        addon.ShowLog(lines, "Bosun run probe")
        addon.Print(("run probe: %d lines saved (/reload writes them to disk). /bosun runprobe on|off|show|clear"):format(#lines))
    else
        addon.Print("/bosun runprobe [on|off|show|clear]")
    end
end
