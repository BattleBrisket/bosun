local _, addon = ...
-- Instance catalog. Entries are keyed "instance:<instanceID>", where the
-- number is the instance map ID that GetInstanceInfo() reports (8th return).
-- At login Data/JournalCatalog.lua adds every Encounter Journal dungeon and
-- raid plus the current Mythic+ season; the static rows below are verified
-- offline fallbacks. `challenge:*` and `name:*` rows are legacy IDs from
-- earlier versions, kept only so saved scopes can be migrated.
local all = {
  { id="challenge:588", challengeMapID=588, name="Altar of Fangs", season="Midnight-2", contentType="dungeon", legacy=true },
  { id="challenge:587", challengeMapID=587, name="Murder Row", season="Midnight-2", contentType="dungeon", legacy=true },
  { id="challenge:586", challengeMapID=586, name="Den of Nalorakk", season="Midnight-2", contentType="dungeon", legacy=true },
  { id="challenge:584", challengeMapID=584, name="The Blinding Vale", season="Midnight-2", contentType="dungeon", legacy=true },
  { id="challenge:585", challengeMapID=585, name="Voidscar Arena", season="Midnight-2", contentType="dungeon", legacy=true },
  { id="instance:2521", challengeMapID=399, instanceID=2521, name="Ruby Life Pools", season="Midnight-2", contentType="dungeon" },
  { id="instance:1762", challengeMapID=249, instanceID=1762, name="Kings' Rest", season="Midnight-2", contentType="dungeon" },
  { id="instance:1877", challengeMapID=250, instanceID=1877, name="Temple of Sethraliss", season="Midnight-2", contentType="dungeon" },
  { id="instance:269", instanceID=269, name="The Black Morass", contentType="dungeon" },
  { id="instance:575", instanceID=575, name="Utgarde Pinnacle", contentType="dungeon" },
  { id="instance:643", instanceID=643, name="Throne of the Tides", contentType="dungeon" },
  { id="instance:1007", instanceID=1007, name="Scholomance", contentType="dungeon" },
  { id="instance:1175", instanceID=1175, name="Bloodmaul Slag Mines", contentType="dungeon" },
  { id="name:venomous-abyss", name="The Venomous Abyss", season="Midnight-2", contentType="raid", legacy=true },
  { id="name:voidspire", name="The Voidspire", contentType="raid", legacy=true },
  { id="name:dreamrift", name="The Dreamrift", contentType="raid", legacy=true },
  { id="name:march-on-quel-danas", name="March on Quel'Danas", contentType="raid", legacy=true },
  { id="name:sporefall", name="Sporefall", contentType="raid", legacy=true },
  { id="category:delve", name="Delve", contentType="delve" },
  { id="category:scenario", name="Scenario", contentType="scenario" },
  { id="category:battleground", name="Battleground", contentType="battleground" },
  { id="category:arena", name="Arena", contentType="arena" },
  { id="category:world", name="Open world (outside instances)", contentType="world" },
}
if type(addon) == "table" and addon.IsForever then all = {} end
local byID, byInstanceID, byUIMapID, legacyByID = {}, {}, {}, {}

-- GetInstanceInfo reports "none" (or nil early in loading) outside instances.
local fallback = { party="dungeon", raid="raid", scenario="scenario", pvp="battleground", arena="arena", none="world" }
local Catalog = { all=all, byID=byID }

function Catalog.get(id)
  if type(addon) == "table" and addon.IsForever and addon.IsSecret(id) then return nil end
  local item = byID[id]
  if not item and type(addon) == "table" and addon.IsForever and addon.ForeverCatalog then
    local resolved = addon.ForeverCatalog.resolve(id)
    item = resolved and byID[resolved]
  end
  return item
end

-- Legacy IDs are only used to migrate saved scopes; they are never listed.
function Catalog.getLegacy(id) return legacyByID[id] end

-- Register an entry. An existing entry with the same ID is updated in place,
-- so the first registration keeps its position and later ones add detail.
function Catalog.add(item)
  local existing = byID[item.id]
  if existing then
    for key, value in pairs(item) do existing[key] = value end
    item = existing
  else
    all[#all + 1] = item
    byID[item.id] = item
  end
  if item.instanceID then byInstanceID[item.instanceID] = item end
  if item.uiMapID then byUIMapID[item.uiMapID] = item end
  return item
end

do
  local rows = all
  all = {}
  Catalog.all = all
  for _, item in ipairs(rows) do
    if item.legacy then legacyByID[item.id] = item else Catalog.add(item) end
  end
end

function Catalog.remove(item)
  if byID[item.id] == item then byID[item.id] = nil end
  if item.instanceID and byInstanceID[item.instanceID] == item then byInstanceID[item.instanceID] = nil end
  for index, value in ipairs(all) do if value == item then table.remove(all, index); break end end
end

function Catalog.instanceKey(instanceID) return "instance:" .. tostring(instanceID) end
function Catalog.forInstanceID(instanceID) return byInstanceID[instanceID] end

-- PvP maps are not in the Encounter Journal, so the ones in the current
-- rotation are listed by instance map ID (check one in game with
-- /bosun where). Names are replaced by the game's localized zone name
-- when it has one. Battlegrounds the game offers in the queue list are
-- added at runtime too, so a new one appears without an update here.
local PVP_MAPS = {
  battleground = {
    { 30, "Alterac Valley" }, { 2107, "Arathi Basin" }, { 2118, "Battle for Wintergrasp" },
    { 761, "The Battle for Gilneas" }, { 2656, "Deephaul Ravine" }, { 2245, "Deepwind Gorge" },
    { 566, "Eye of the Storm" }, { 628, "Isle of Conquest" }, { 1191, "Ashran" },
    { 1803, "Seething Shore" }, { 727, "Silvershard Mines" }, { 998, "Temple of Kotmogu" },
    { 726, "Twin Peaks" }, { 2106, "Warsong Gulch" },
  },
  arena = {
    { 1552, "Ashamane's Fall" }, { 1504, "Black Rook Hold Arena" }, { 1672, "Blade's Edge Arena" },
    { 2759, "Cage of Carnage" }, { 617, "Dalaran Sewers" }, { 2373, "Empyrean Domain" },
    { 2511, "Enigma Crucible" }, { 1825, "Hook Point" }, { 2547, "Maldraxxus Coliseum" },
    { 1911, "Mugambala" }, { 1505, "Nagrand Arena" }, { 2563, "Nokhudon Proving Grounds" },
    { 2167, "The Robodrome" }, { 572, "Ruins of Lordaeron" }, { 1134, "Tiger's Peak" },
    { 980, "Tol'viron Arena" },
  },
}
Catalog.PVP_MAPS = PVP_MAPS

local function addPvP(instanceID, name, contentType)
  local zone = GetRealZoneText and GetRealZoneText(instanceID)
  if zone and zone ~= "" then name = zone end
  return Catalog.add({ id=Catalog.instanceKey(instanceID), instanceID=instanceID, name=name, contentType=contentType, pvp=true })
end

-- Returns { battlegrounds = {items}, arenas = {items} }, sorted by name.
function Catalog.pvpLists()
  local result, seen = { battleground = {}, arena = {} }, {}
  local function put(item)
    if seen[item.id] then return end
    seen[item.id] = true
    local list = result[item.contentType]
    list[#list + 1] = item
  end
  for contentType, rows in pairs(PVP_MAPS) do
    for _, row in ipairs(rows) do put(addPvP(row[1], row[2], contentType)) end
  end
  if GetNumBattlegroundTypes and GetBattlegroundInfo then
    for index = 1, GetNumBattlegroundTypes() or 0 do
      local ok, name, _, _, isRandom, _, _, instanceID = pcall(GetBattlegroundInfo, index)
      instanceID = ok and tonumber(instanceID)
      if name and not isRandom and instanceID and instanceID > 0 then
        local existing = byInstanceID[instanceID]
        -- Only fill gaps: a map already listed keeps its type.
        if not existing or not existing.pvp then put(addPvP(instanceID, name, "battleground"))
        else put(existing) end
      end
    end
  end
  local function byName(a, b) return a.name:lower() < b.name:lower() end
  table.sort(result.battleground, byName)
  table.sort(result.arena, byName)
  return { battlegrounds = result.battleground, arenas = result.arena }
end

-- Register the static PvP rows at load so runtime detection knows them.
for contentType, rows in pairs((type(addon) == "table" and addon.IsForever) and {} or PVP_MAPS) do
  for _, row in ipairs(rows) do
    Catalog.add({ id=Catalog.instanceKey(row[1]), instanceID=row[1], name=row[2], contentType=contentType, pvp=true })
  end
end

-- Display name for any scope ID. Instances missing from the journal still
-- get the game's own zone name for their instance ID.
function Catalog.nameFor(id)
  if type(addon) == "table" and addon.IsForever and addon.IsSecret(id) then return "Unknown instance" end
  local item = Catalog.get(id)
  if item then return item.name end
  local instanceID = type(id) == "string" and tonumber(id:match("^instance:(%d+)$"))
  local zone = instanceID and GetRealZoneText and GetRealZoneText(instanceID)
  if zone and zone ~= "" then return zone end
  return "Unknown instance (" .. tostring(id) .. ")"
end

-- Classify the player's location. Any real instance is identified by its
-- instance ID, even when the catalog has no name for it yet. Outside
-- instances the continent's ID is ignored, so the open world is never
-- mistaken for a journal entry that shares its map ID.
function Catalog.classify(instanceID, uiMapID, instanceType, instanceName)
  if type(addon) == "table" and addon.IsForever then
    if addon.IsSecret(instanceID) then instanceID = nil end
    if addon.IsSecret(uiMapID) then uiMapID = nil end
    if addon.IsSecret(instanceType) then instanceType = nil end
    if addon.IsSecret(instanceName) then instanceName = nil end
  end
  -- Forever's name matching uses the English dungeon list for both types.
  if type(addon) == "table" and addon.IsForever and addon.ForeverCatalog and (instanceType == "party" or instanceType == "scenario") then
    local item = addon.ForeverCatalog.learn(instanceName, instanceID)
    if item then return item end
  end
  local contentType = fallback[instanceType or "none"]
  if instanceType == nil or instanceType == "none" then
    return contentType and { contentType=contentType, discovered=true }
  end
  local known = byInstanceID[tonumber(instanceID)] or byUIMapID[tonumber(uiMapID)]
  if not known and type(addon) == "table" and addon.IsForever and addon.ForeverCatalog then
    known = addon.ForeverCatalog.forExpectedID(tonumber(instanceID))
  end
  if known then return known end
  if tonumber(instanceID) then
    return { id=Catalog.instanceKey(tonumber(instanceID)), instanceID=tonumber(instanceID), contentType=contentType, discovered=true }
  end
  return contentType and { contentType=contentType, discovered=true }
end

if type(addon) == "table" then addon.Catalog = Catalog end
return Catalog
