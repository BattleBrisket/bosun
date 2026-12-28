local _, addon = ...
if type(addon) == "table" and addon.IsForever then return end
-- Builds the instance catalog from the game's own data at login:
--   * Encounter Journal tiers (one per expansion) list every dungeon and raid,
--     and EJ_GetInstanceByIndex's 11th return is the instance map ID that
--     GetInstanceInfo() reports, so journal entries match runtime detection.
--   * C_ChallengeMode.GetMapTable()/GetMapUIInfo() give the current Mythic+
--     season; GetMapUIInfo's mapID is the same instance map ID.
-- The journal also has a "Current Season" pseudo-tier whose instances all
-- belong to real expansion tiers; it is detected by that property and skipped.
local Catalog = (type(addon) == "table" and addon.Catalog) or require("Bosun.Data.InstanceCatalog")
local Journal = { tree = nil }

-- The journal lists each expansion's world bosses as a "raid" page that is
-- not an instance (and a few overview pages among the dungeons). There is no reliable way to tell them apart, so they are
-- listed by hand: journal instance ID where known (locale-independent), and
-- the English page name as a fallback.
local WORLD_BOSS_PAGES = {
    { expansion = "Mists of Pandaria", journalID = 322, name = "Pandaria" },
    { expansion = "Warlords of Draenor", journalID = 557, name = "Draenor" },
    { expansion = "Legion", journalID = 822, name = "Broken Isles" },
    { expansion = "Legion", journalID = 959, name = "Invasion Points" },
    { expansion = "Battle for Azeroth", journalID = 1028, name = "Azeroth" },
    { expansion = "Shadowlands", journalID = 1192, name = "Shadowlands" },
    { expansion = "Dragonflight", journalID = 1205, name = "Dragon Isles" },
    { expansion = "The War Within", journalID = 1278, name = "Khaz Algar" },
    { expansion = "Midnight", name = "Midnight" },
    -- Overview page listed with the dungeons (Midnight / Current Season).
    { expansion = "Midnight", name = "Keystone Dungeons" },
}
local worldBossIDs, worldBossNames = {}, {}
for _, page in ipairs(WORLD_BOSS_PAGES) do
    if page.journalID then worldBossIDs[page.journalID] = true end
    worldBossNames[page.name:lower()] = true
end
Journal.WORLD_BOSS_PAGES = WORLD_BOSS_PAGES

local function isWorldBossPage(journalID, name)
    return worldBossIDs[tonumber(journalID)] or (name and worldBossNames[name:lower()]) or false
end

local function defaultAPI()
    return {
        numTiers = EJ_GetNumTiers,
        tierName = EJ_GetTierInfo,
        currentTier = EJ_GetCurrentTier,
        selectTier = EJ_SelectTier,
        instanceByIndex = EJ_GetInstanceByIndex,
        -- Tiers 1..(current expansion level + 1) are expansions; anything
        -- after them is the journal's "Current Season" tier (as in Blizzard's
        -- own EJ_TIER_DATA handling).
        expansionTiers = LE_EXPANSION_LEVEL_CURRENT and (LE_EXPANSION_LEVEL_CURRENT + 1),
        seasonMaps = C_ChallengeMode and C_ChallengeMode.GetMapTable,
        seasonMapInfo = C_ChallengeMode and C_ChallengeMode.GetMapUIInfo,
    }
end

local function readTier(api, tier)
    api.selectTier(tier)
    local result = { index = tier, name = api.tierName(tier), dungeons = {}, raids = {} }
    for _, isRaid in ipairs({ false, true }) do
        local list = isRaid and result.raids or result.dungeons
        local index = 1
        while true do
            local journalID, name, _, _, _, _, _, _, _, _, mapID = api.instanceByIndex(index, isRaid)
            if not journalID then break end
            local worldBosses = isWorldBossPage(journalID, name)
            if worldBosses and Journal.onSkip then Journal.onSkip(name, mapID) end
            if name and tonumber(mapID) and tonumber(mapID) > 0 and not worldBosses then
                list[#list + 1] = { name = name, instanceID = tonumber(mapID), journalID = journalID, isRaid = isRaid }
            end
            index = index + 1
        end
    end
    return result
end

-- Returns { season = {items}, expansions = { newest first: {name, dungeons, raids} } }.
function Journal.build(api)
    api = api or defaultAPI()
    local tree = { season = {}, expansions = {} }
    for _, item in ipairs(Catalog.all) do item.currentSeason = nil end
    if api.numTiers and api.instanceByIndex then
        local previousTier = api.currentTier and api.currentTier()
        local tiers = {}
        for tier = 1, api.numTiers() or 0 do tiers[#tiers + 1] = readTier(api, tier) end
        -- Leave the player's Encounter Journal where they had it.
        if previousTier and previousTier > 0 then api.selectTier(previousTier) end

        -- A tier is an expansion if at least one of its instances appears in no other tier.
        local seenIn = {}
        for _, tier in ipairs(tiers) do
            for _, list in ipairs({ tier.dungeons, tier.raids }) do
                for _, entry in ipairs(list) do seenIn[entry.instanceID] = (seenIn[entry.instanceID] or 0) + 1 end
            end
        end
        local assigned = {}
        for _, tier in ipairs(tiers) do
            local unique = false
            for _, list in ipairs({ tier.dungeons, tier.raids }) do
                for _, entry in ipairs(list) do
                    if seenIn[entry.instanceID] == 1 then unique = true end
                end
            end
            local isExpansion
            if api.expansionTiers then
                isExpansion = tier.index <= api.expansionTiers
            else
                isExpansion = unique or #tiers == 1
            end
            if isExpansion then
                local expansion = { name = tier.name, index = tier.index, dungeons = {}, raids = {} }
                for _, list in ipairs({ tier.dungeons, tier.raids }) do
                    for _, entry in ipairs(list) do
                        -- An instance belongs to the first (oldest) expansion that lists it.
                        if not assigned[entry.instanceID] then
                            assigned[entry.instanceID] = true
                            local item = Catalog.add({
                                id = Catalog.instanceKey(entry.instanceID),
                                instanceID = entry.instanceID,
                                journalID = entry.journalID,
                                name = entry.name,
                                contentType = entry.isRaid and "raid" or "dungeon",
                                expansion = expansion.name,
                                expansionIndex = tier.index,
                            })
                            local target = entry.isRaid and expansion.raids or expansion.dungeons
                            target[#target + 1] = item
                        end
                    end
                end
                table.insert(tree.expansions, 1, expansion)
            end
        end
        -- Instances listed only outside the expansion tiers (a new raid the
        -- journal shows under "Current Season" alone) go to the newest expansion.
        local newest = tree.expansions[1]
        for _, tier in ipairs(tiers) do
            for _, list in ipairs({ tier.dungeons, tier.raids }) do
                for _, entry in ipairs(list) do
                    if newest and not assigned[entry.instanceID] then
                        assigned[entry.instanceID] = true
                        local item = Catalog.add({
                            id = Catalog.instanceKey(entry.instanceID),
                            instanceID = entry.instanceID,
                            journalID = entry.journalID,
                            name = entry.name,
                            contentType = entry.isRaid and "raid" or "dungeon",
                            expansion = newest.name,
                            expansionIndex = newest.index,
                        })
                        local target = entry.isRaid and newest.raids or newest.dungeons
                        target[#target + 1] = item
                    end
                end
            end
        end
    end

    local seasonSeen = {}
    if api.seasonMaps and api.seasonMapInfo then
        for _, challengeMapID in ipairs(api.seasonMaps() or {}) do
            local name, _, _, _, _, mapID = api.seasonMapInfo(challengeMapID)
            mapID = tonumber(mapID)
            -- Split mega-dungeons (e.g. Tazavesh) have two challenge maps but one
            -- instance ID, which GetInstanceInfo cannot tell apart: list it once
            -- and keep the journal's name for the whole instance.
            if name and mapID and not seasonSeen[mapID] then
                seasonSeen[mapID] = true
                local key = Catalog.instanceKey(mapID)
                local existing = Catalog.get(key)
                local item = Catalog.add({
                    id = key,
                    instanceID = mapID,
                    name = existing and existing.expansion and existing.name or name,
                    contentType = "dungeon",
                    challengeMapID = challengeMapID,
                    currentSeason = true,
                })
                tree.season[#tree.season + 1] = item
            end
        end
    end

    local function byName(a, b) return a.name:lower() < b.name:lower() end
    table.sort(tree.season, byName)
    for _, expansion in ipairs(tree.expansions) do
        table.sort(expansion.dungeons, byName)
        table.sort(expansion.raids, byName)
    end
    Journal.tree = tree
    return tree
end

-- Map a legacy scope ID from earlier versions to an instance key, or nil.
function Journal.resolveLegacy(id, api)
    api = api or defaultAPI()
    local legacy = Catalog.getLegacy(id)
    if not legacy then return nil end
    if legacy.challengeMapID and api.seasonMapInfo then
        local _, _, _, _, _, mapID = api.seasonMapInfo(legacy.challengeMapID)
        if tonumber(mapID) then return Catalog.instanceKey(tonumber(mapID)) end
    end
    -- Otherwise match a journal entry by exact name, newest expansion first
    -- (names such as "Scholomance" exist in more than one expansion).
    for _, expansion in ipairs((Journal.tree or {}).expansions or {}) do
        for _, list in ipairs({ expansion.raids, expansion.dungeons }) do
            for _, item in ipairs(list) do
                if item.name:lower() == legacy.name:lower() then return item.id end
            end
        end
    end
    return nil
end

-- Rewrite saved `challenge:*` / `name:*` scopes to instance keys. Unresolved
-- scopes are left untouched (the editor shows them as unknown).
function Journal.migrateScopes(messages, api)
    local changed = 0
    for _, message in pairs(messages or {}) do
        local id = message.scope and message.scope.instanceID
        if type(id) == "string" and (id:match("^challenge:") or id:match("^name:")) then
            local resolved = Journal.resolveLegacy(id, api)
            if resolved then
                message.scope.instanceID = resolved
                changed = changed + 1
            end
        end
    end
    return changed
end

-- Rebuild when Mythic+ season data arrives (it can be empty at login), then
-- migrate any scopes that now resolve and refresh the window.
function Journal.refresh()
    local ok = pcall(Journal.build)
    local window = type(addon) == "table" and addon.window
    if ok and window and window.store then
        Journal.migrateScopes(window.store.messages)
        if window.Render then window:Render() end
        -- An open editor may still hold a legacy ID in its filter or form.
        local editor = addon.Editor
        if editor and editor.frame and editor.frame:IsShown() then
            local filter = type(editor.filter) == "string" and Journal.resolveLegacy(editor.filter)
            if filter then editor:setFilter(filter) end
            local formID = editor.form and editor.form.instanceID
            local resolved = type(formID) == "string" and Journal.resolveLegacy(formID)
            if resolved then editor.form.instanceID = resolved; editor:refreshForm() end
            editor:renderList()
        end
    end
end

if type(addon) == "table" and CreateFrame then
    addon.JournalCatalog = Journal
    Journal.onSkip = function(name, mapID)
        if addon.debug and addon.Print then addon.Print(("catalog: skipped world-boss page %s (%s)"):format(tostring(name), tostring(mapID))) end
    end
    local events = CreateFrame("Frame")
    events:RegisterEvent("PLAYER_LOGIN")
    addon.RegisterEventSafe(events, "CHALLENGE_MODE_MAPS_UPDATE")
    events:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_LOGIN" then
            if C_MythicPlus and C_MythicPlus.RequestMapInfo then C_MythicPlus.RequestMapInfo() end
        else
            Journal.refresh()
        end
    end)
elseif type(addon) == "table" then
    addon.JournalCatalog = Journal
end
return Journal
