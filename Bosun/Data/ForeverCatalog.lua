local _, addon = ...
if not addon.IsForever then return end

local Catalog = addon.Catalog
local Forever = { tree = { dungeons = {} } }
local rows = {
    { "Alcaz Prison" },
    { "Blackfathom Deeps", 48 },
    { "Blackmaw Hold" },
    { "Blackrock Depths", 230 },
    { "Blackrock Spire (Lower & Upper)", 229, "Blackrock Spire", "Lower Blackrock Spire", "Upper Blackrock Spire", "Blackrock Spire (Lower)", "Blackrock Spire (Upper)" },
    { "City of Dalaran" },
    { "Dire Maul (East, West & North)", 429, "Dire Maul", "Dire Maul East", "Dire Maul West", "Dire Maul North", "Dire Maul (East)", "Dire Maul (West)", "Dire Maul (North)" },
    { "Excavation Site: Wetlands" },
    { "Gnomeregan", 90 },
    { "Hall of Thanes" },
    { "Krol'dok Stronghold" },
    { "Maraudon", 349 },
    { "Ragefire Chasm", 389 },
    { "Razorfen Downs", 129 },
    { "Razorfen Kraul", 47 },
    { "Ruins of Lordaeron" },
    { "Scarlet Monastery", 189 },
    { "Scholomance", 289 },
    { "Shadowfang Keep", 33 },
    { "Stormwind Stockades", 34, "The Stockade" },
    { "Stratholme", 329 },
    { "Sunken Temple", 109, "The Temple of Atal'Hakkar" },
    { "The Deadmines", 36 },
    { "The Drowned City" },
    { "The Shaper's Terrace" },
    { "Uldaman", 70 },
    { "Wailing Caverns", 43 },
    { "Zul'Farrak", 209 },
}
local byName, byKey, expectedByID = {}, {}, {}
local function normalize(name)
    return name:lower():gsub("[^%w]", "")
end
local function slug(name)
    return name:lower():gsub("[^%w]+", "-"):gsub("^-", ""):gsub("-$", "")
end
local function savedIDs()
    if type(BosunDB) ~= "table" then return {} end
    if type(BosunDB.forever) ~= "table" then BosunDB.forever = {} end
    if type(BosunDB.forever.instanceIDs) ~= "table" then BosunDB.forever.instanceIDs = {} end
    return BosunDB.forever.instanceIDs
end
local function register(row, id)
    if row.item then Catalog.remove(row.item) end
    row.instanceID = id
    row.item = Catalog.add({ id = row.key, instanceID = id, name = row[1], contentType = "dungeon" })
    return row.item
end
for _, row in ipairs(rows) do
    row.key = "forever:" .. slug(row[1])
    byKey[row.key] = row
    if row[2] then expectedByID[row[2]] = row end
    byName[normalize(row[1])] = row
    for index = 3, #row do byName[normalize(row[index])] = row end
end

function Forever.build()
    local ids = savedIDs()
    local list = {}
    for _, row in ipairs(rows) do if row.item then Catalog.remove(row.item); row.item = nil end end
    for _, row in ipairs(rows) do list[#list + 1] = register(row, row[2]) end
    Forever.tree.dungeons = list
    for _, row in ipairs(rows) do Forever.learn(row[1], ids[row[1]]) end
    return Forever.tree
end

function Forever.learn(name, id)
    if addon.IsSecret(name) or addon.IsSecret(id) or type(name) ~= "string" or type(id) ~= "number" or id ~= id or id <= 0 then return nil end
    local row = byName[normalize(name)]
    if not row then return nil end
    local expected = expectedByID[id]
    local existing = Catalog.forInstanceID(id)
    if (expected and expected ~= row) or (existing and existing ~= row.item) then return nil end
    if row.instanceID ~= id then
        savedIDs()[row[1]] = id
        register(row, id)
        for index, item in ipairs(Forever.tree.dungeons) do
            if item.name == row[1] then Forever.tree.dungeons[index] = row.item; break end
        end
    end
    return row.item
end

function Forever.resolve(key)
    if addon.IsSecret(key) or type(key) ~= "string" then return nil end
    local row = byKey[key]
    return row and row.key or nil
end

function Forever.forExpectedID(id)
    local row = expectedByID[id]
    return row and row.item or nil
end

addon.ForeverCatalog = Forever
