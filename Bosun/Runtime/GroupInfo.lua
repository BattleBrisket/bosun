local _, addon = ...
-- Other group members' class and specialization, for party-composition
-- filters. Class comes from UnitClass. Spec needs an inspect: requests are
-- queued one at a time, only out of combat, and results are cached by GUID.
-- Party/raid members are not identity-restricted, but every read is still
-- guarded with issecretvalue so a restricted value is treated as unknown.
local GroupInfo = { specs = {}, talents = {}, queue = {}, pending = nil, inspectTicket = 0 }
addon.GroupInfo = GroupInfo

local INSPECT_TIMEOUT = 4
local INSPECT_SPACING = 1.5

local function readable(value)
    if value == nil then return nil end
    if issecretvalue and issecretvalue(value) then return nil end
    return value
end

local function groupUnits()
    local units = {}
    if IsInRaid() then
        for index = 1, GetNumGroupMembers() do units[#units + 1] = "raid" .. index end
    elseif IsInGroup() then
        for index = 1, 4 do units[#units + 1] = "party" .. index end
    end
    local others = {}
    for _, unit in ipairs(units) do
        if UnitExists(unit) and not UnitIsUnit(unit, "player") then others[#others + 1] = unit end
    end
    return others
end

-- Members with unreadable data still count as unknown for group filters.
function GroupInfo.members()
    local members = {}
    for _, unit in ipairs(groupUnits()) do
        local classID = readable(select(3, UnitClass(unit)))
        local guid = readable(UnitGUID(unit))
        local role
        if type(UnitGroupRolesAssigned) == "function" then
            local ok, value = pcall(UnitGroupRolesAssigned, unit)
            if ok and not addon.IsSecret(value) and type(value) == "string" and value ~= "NONE" then role = value end
        end
        members[#members + 1] = { classID = classID, specID = guid and GroupInfo.specs[guid] or nil,
            talents = guid and GroupInfo.talents[guid] or nil, role = role }
    end
    return members
end

local function watchedTalentSpellIDs(classID)
    local filters = addon.Core and addon.Core.Filters
    return filters and filters.talentSpellIDs and filters.talentSpellIDs(classID) or {}
end

local function classHasTalent(classID)
    local filters = addon.Core and addon.Core.Filters
    return filters and filters.classHasTalent and filters.classHasTalent(classID) or false
end

local function apiValue(call, ...)
    if type(call) ~= "function" then return nil end
    local ok, value = pcall(call, ...)
    if not ok then return nil end
    return readable(value)
end

local function inspectedTalents(classID)
    if not classHasTalent(classID) then return nil end
    local traits = C_Traits
    if type(traits) ~= "table" or apiValue(traits.HasValidInspectData) ~= true then return nil end
    local traitConsts = Constants and Constants.TraitConsts
    local configID = traitConsts and traitConsts.INSPECT_TRAIT_CONFIG_ID or -1
    local config = apiValue(traits.GetConfigInfo, configID)
    local treeIDs = config and readable(config.treeIDs)
    if type(treeIDs) ~= "table" or type(traits.GetTreeNodes) ~= "function"
        or type(traits.GetNodeInfo) ~= "function" or type(traits.GetEntryInfo) ~= "function"
        or type(traits.GetDefinitionInfo) ~= "function" then return nil end
    local watched, found, result = {}, {}, {}
    local nodesRead = 0
    for _, spellID in ipairs(watchedTalentSpellIDs(classID)) do watched[spellID] = true end
    for _, rawTreeID in ipairs(treeIDs) do
        local treeID = readable(rawTreeID)
        local nodeIDs = treeID and apiValue(traits.GetTreeNodes, treeID)
        -- An unreadable tree or node is skipped rather than failing the scan.
        for _, rawNodeID in ipairs(type(nodeIDs) == "table" and nodeIDs or {}) do
            local nodeID = readable(rawNodeID)
            local node = nodeID and apiValue(traits.GetNodeInfo, configID, nodeID)
            local entryIDs = node and readable(node.entryIDs)
            if type(entryIDs) ~= "table" then entryIDs = {} else nodesRead = nodesRead + 1 end
            local activeEntry = node and readable(node.activeEntry)
            local activeEntryID = activeEntry and readable(activeEntry.entryID)
            local activeRank = activeEntry and readable(activeEntry.rank)
            local nodeRank = node and readable(node.activeRank)
            for _, rawEntryID in ipairs(entryIDs) do
                local entryID = readable(rawEntryID)
                local entry = entryID and apiValue(traits.GetEntryInfo, configID, entryID)
                local definitionID = entry and readable(entry.definitionID)
                local definition = definitionID and apiValue(traits.GetDefinitionInfo, definitionID)
                local spellID = definition and (readable(definition.spellID) or readable(definition.overriddenSpellID))
                if spellID and watched[spellID] then
                    found[spellID] = true
                    if (activeEntryID == entryID and (activeRank or 0) > 0) or (#entryIDs == 1 and (nodeRank or 0) > 0) then
                        result[spellID] = true
                    elseif result[spellID] ~= true then
                        result[spellID] = false
                    end
                end
            end
        end
    end
    -- Nothing readable says nothing about the talents.
    if nodesRead == 0 then return nil end
    for spellID in pairs(watched) do
        -- A missing watched spell is baseline for this class in this game version.
        if not found[spellID] then result[spellID] = true end
    end
    return result
end

local function needsInspect(unit, guid)
    local classID = readable(select(3, UnitClass(unit)))
    if not GroupInfo.specs[guid] then return true end
    -- Talents are only worth another inspect when the client can report them.
    local canReadTalents = type(C_Traits) == "table" and type(C_Traits.HasValidInspectData) == "function"
    return canReadTalents and classID ~= nil and classHasTalent(classID) and GroupInfo.talents[guid] == nil
end

local function sameTalents(left, right)
    if left == right then return true end
    if type(left) ~= "table" or type(right) ~= "table" then return false end
    for spellID, value in pairs(left) do if right[spellID] ~= value then return false end end
    for spellID, value in pairs(right) do if left[spellID] ~= value then return false end end
    return true
end

local function notifyChanged()
    if addon.window and addon.window.RequestRender then addon.window:RequestRender() end
end

local function unitForGUID(guid)
    for _, unit in ipairs(groupUnits()) do
        if readable(UnitGUID(unit)) == guid then return unit end
    end
end

function GroupInfo.refreshQueue()
    local present = {}
    GroupInfo.queue = {}
    for _, unit in ipairs(groupUnits()) do
        local guid = readable(UnitGUID(unit))
        if guid then
            present[guid] = true
            if needsInspect(unit, guid) then GroupInfo.queue[#GroupInfo.queue + 1] = guid end
        end
    end
    -- Forget people who left, so a returning player is inspected again.
    for guid in pairs(GroupInfo.specs) do
        if not present[guid] then GroupInfo.specs[guid] = nil end
    end
    for guid in pairs(GroupInfo.talents) do
        if not present[guid] then GroupInfo.talents[guid] = nil end
    end
    GroupInfo.processQueue()
end

local retryScheduled = false
local RETRY_DELAY = 20

-- Try again later when someone is still unknown (out of range, the player's
-- own inspect window was open, ...). Combat end and roster changes also retry.
local function scheduleRetry()
    if retryScheduled then return end
    retryScheduled = true
    C_Timer.After(RETRY_DELAY, function()
        retryScheduled = false
        GroupInfo.refreshQueue()
    end)
end

function GroupInfo.processQueue()
    if GroupInfo.pending or InCombatLockdown() then return end
    if InspectFrame and InspectFrame:IsShown() then scheduleRetry(); return end
    while #GroupInfo.queue > 0 do
        local guid = table.remove(GroupInfo.queue, 1)
        local unit = unitForGUID(guid)
        if unit and needsInspect(unit, guid) and CanInspect(unit) and UnitIsConnected(unit) then
            GroupInfo.pending = guid
            GroupInfo.inspectTicket = GroupInfo.inspectTicket + 1
            local ticket = GroupInfo.inspectTicket
            NotifyInspect(unit)
            C_Timer.After(INSPECT_TIMEOUT, function()
                -- No answer (out of range, loading): try again on the next roster refresh.
                if GroupInfo.inspectTicket == ticket and GroupInfo.pending == guid then
                    GroupInfo.pending = nil
                    GroupInfo.processQueue()
                end
            end)
            return
        end
    end
    -- Queue drained: retry anyone whose spec is still unknown.
    for _, unit in ipairs(groupUnits()) do
        local guid = readable(UnitGUID(unit))
        if guid and needsInspect(unit, guid) then scheduleRetry(); return end
    end
end

function GroupInfo.onInspectReady(guid)
    guid = readable(guid)
    if not guid then return end
    local unit = unitForGUID(guid)
    local specID = unit and readable(GetInspectSpecialization(unit))
    local changed = false
    if specID and specID > 0 and GroupInfo.specs[guid] ~= specID then
        GroupInfo.specs[guid] = specID
        changed = true
    end
    local classID = unit and readable(select(3, UnitClass(unit)))
    local talents = classID and inspectedTalents(classID)
    if talents and not sameTalents(GroupInfo.talents[guid], talents) then
        GroupInfo.talents[guid] = talents
        changed = true
    end
    if GroupInfo.pending == guid then
        -- ClearInspectPlayer is deliberately not called: a later inspect by the
        -- player or another addon may already be in flight, and clearing would
        -- wipe its data.
        GroupInfo.pending = nil
        C_Timer.After(INSPECT_SPACING, GroupInfo.processQueue)
    end
    if changed then notifyChanged() end
end

-- /bosun comp (Retail only): what the group can do, to suggest group filters. Printed only
-- for the player.
function GroupInfo.PrintSummary()
    local Filters = addon.Core.Filters
    local context = addon.PlayerContext()
    local player = { classID = context.classID, specID = context.specID, role = context.role, talents = context.talents }
    local summary = Filters.summary(context.party, player)
    local function line(label, names)
        if #names > 0 then print("  |cffffd100" .. label .. ":|r " .. table.concat(names, ", ")) end
    end
    local function orNone(names) return #names > 0 and names or { "none" } end

    local size = #context.party + 1
    addon.Print(size == 1 and "what you can do (not in a group):" or ("what your group can do (%d players):"):format(size))

    local caster, melee = summary.dps.caster, summary.dps.melee
    local makeup = "none known"
    if caster == "only" or melee == "only" then makeup = "only " .. (caster and "caster" or "melee")
    elseif caster and melee then makeup = "caster and melee"
    elseif caster or melee then makeup = (caster and "caster" or "melee") .. ", others not known yet" end
    line("DPS", { makeup })

    local common, limited, untaken, unknown = {}, {}, {}, {}
    for _, cc in ipairs(Filters.CC) do
        local state = summary.cc[cc.id]
        local name = cc.name .. (cc.limit and " (" .. cc.limit .. ")" or "")
        if state == "yes" then table.insert(cc.common and common or limited, name)
        elseif state == "no" then untaken[#untaken + 1] = cc.name
        elseif state == "unknown" then unknown[#unknown + 1] = cc.name end
    end
    line("Hard CC", orNone(common))
    line("Limited CC", limited)
    line("CC talents not taken", untaken)

    local can, cannot = {}, {}
    for _, dispel in ipairs(Filters.DISPELS) do
        local state = summary.dispels[dispel.id]
        local name = dispel.label:gsub(" dispel$", ""):gsub(" removal$", ""):lower()
        if state == "yes" then can[#can + 1] = name
        elseif state == "no" then cannot[#cannot + 1] = name
        else unknown[#unknown + 1] = name .. " dispel" end
    end
    line("Can dispel", orNone(can))
    line("Can't dispel", cannot)
    line("Not known yet", unknown)
    if #unknown > 0 and size > 1 then
        print("  |cff999999Teammates are checked when in range and out of combat; try again shortly.|r")
    end
end

local events = CreateFrame("Frame")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
addon.RegisterEventSafe(events, "INSPECT_READY")
addon.RegisterEventSafe(events, "PLAYER_SPECIALIZATION_CHANGED")
events:SetScript("OnEvent", function(_, event, arg)
    if event == "INSPECT_READY" then
        GroupInfo.onInspectReady(arg)
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        -- A group member changed spec: forget it and inspect again.
        local guid = arg and readable(UnitGUID(arg))
        if guid and arg ~= "player" then
            GroupInfo.specs[guid] = nil
            GroupInfo.talents[guid] = nil
        end
        GroupInfo.refreshQueue()
    else
        GroupInfo.refreshQueue()
    end
end)
