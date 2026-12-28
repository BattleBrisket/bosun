local _, addon = ...
local Schema = {}

Schema.VERSION = 5
Schema.CONTENT_TYPES = { "dungeon", "raid", "delve", "scenario", "world", "battleground", "arena" }

local CONTENT_TYPES = {}
for _, contentType in ipairs(Schema.CONTENT_TYPES) do
  CONTENT_TYPES[contentType] = true
end

function Schema.newUID(random)
  random = random or math.random
  local out = {}
  for index = 1, 4 do out[index] = string.format("%04x", random(0, 0xffff)) end
  return table.concat(out)
end

-- An instance callout may name the raid bosses it is for: dungeon encounter
-- IDs, as ENCOUNTER_START/END report them. Returns a clean list, nil for "the
-- whole instance" (no list, or an empty one), or nil and an error.
Schema.MAX_BOSSES = 30
function Schema.cleanBosses(value)
  if value == nil then return nil end
  if type(value) ~= "table" then return nil, "invalid bosses" end
  local result, seen, count = {}, {}, 0
  for _ in pairs(value) do
    count = count + 1
    if count > Schema.MAX_BOSSES then return nil, "too many bosses" end
  end
  for _, id in ipairs(value) do
    if type(id) ~= "number" or id ~= id or id <= 0 or id >= 2^31 or id % 1 ~= 0 then return nil, "invalid bosses" end
    if not seen[id] then seen[id] = true; result[#result + 1] = id end
    count = count - 1
  end
  -- Anything ipairs did not reach (other keys, gaps) makes it no list.
  if count ~= 0 then return nil, "invalid bosses" end
  if #result == 0 then return nil end
  return result
end

function Schema.newDatabase()
  local db = { version = Schema.VERSION, messages = {}, layouts = {}, characters = {}, seedVersion = 0 }
  db.groups = {}
  return db
end

local function newID()
  if type(addon) == "table" and type(addon.NewID) == "function" then
    return addon.NewID("group")
  end
  return "group-global"
end

function Schema.newGroup(name, contentTypes)
  local clean = {}
  if type(contentTypes) == "table" then
    for key, item in pairs(contentTypes) do
      local contentType = type(key) == "string" and key or item
      if CONTENT_TYPES[contentType] then clean[contentType] = true end
    end
  end
  if next(clean) == nil then
    for contentType in pairs(CONTENT_TYPES) do clean[contentType] = true end
  end
  return {
    id = newID(),
    uid = Schema.newUID(),
    name = name or "Group",
    contentTypes = clean,
    order = 0,
  }
end

-- A record uid: 16 lowercase hex digits, as Schema.newUID makes them.
local function validUID(value)
  return type(value) == "string" and #value == 16 and value:match("^[0-9a-f]+$") ~= nil
end
Schema.validUID = validUID

-- The first `limit` whole UTF-8 characters (Lua's byte-based string.sub can
-- split one), shared by every name and label limit; also returns the count.
local function cutCharacters(name, limit)
  local index, last, count = 1, 0, 0
  while index <= #name and count < limit do
    local byte = name:byte(index)
    local length = byte < 0x80 and 1 or byte < 0xE0 and 2 or byte < 0xF0 and 3 or 4
    if index + length - 1 > #name then break end
    last, index, count = index + length - 1, index + length, count + 1
  end
  return index > #name and name or name:sub(1, last), count
end
Schema.cutCharacters = cutCharacters

local function characterCount(name)
  local _, count = cutCharacters(name, math.huge)
  return count
end
Schema.characterCount = characterCount

local function cleanLayoutName(name)
  name = type(name) == "string" and name or "Layout"
  return (cutCharacters((name:gsub("[%c|]", "")), 64))
end

local function cleanGroupName(name)
  name = type(name) == "string" and name or "Group"
  name = name:gsub("[%c|]", "")
  name = name:match("^%s*(.-)%s*$")
  if name == "" then name = "Group" end
  return (cutCharacters(name, 40))
end

-- The first free name among "name", "name 2", "name 3"..., cutting the base so
-- the numbered name still fits 40 characters. taken maps lowercased names.
local function uniqueName(name, taken)
  local candidate, suffix = name, 2
  while taken[candidate:lower()] do
    local number = " " .. suffix
    candidate = cutCharacters(name, 40 - #number):match("^(.-)%s*$") .. number
    suffix = suffix + 1
  end
  return candidate
end
Schema.uniqueName = uniqueName

local function cleanContentTypes(value, fallback)
  local result = {}
  if type(value) == "table" then
    for key, item in pairs(value) do
      local contentType = type(key) == "string" and key or item
      if CONTENT_TYPES[contentType] then result[contentType] = true end
    end
  end
  if next(result) == nil and fallback then
    for contentType in pairs(CONTENT_TYPES) do result[contentType] = true end
  end
  return result
end

local function sanitizeGroups(db)
  local groups = type(db.groups) == "table" and db.groups or {}
  local clean = {}
  local ids = {}
  local uids = {}
  local names = {}
  for _, group in ipairs(groups) do
    if type(group) == "table" and type(group.id) == "string" and group.id ~= "" and not ids[group.id] then
      local uid = validUID(group.uid) and group.uid
      while not uid or uids[uid] do uid = Schema.newUID() end
      local name = uniqueName(cleanGroupName(group.name), names)
      names[name:lower()] = true
      local item = {
        id = group.id,
        uid = uid,
        name = name,
        contentTypes = cleanContentTypes(group.contentTypes, true),
        -- A collection: shown only when opened by hand.
        manual = group.manual == true or nil,
        -- Switched off as a whole; a collection has no such switch.
        off = group.off == true and group.manual ~= true or nil,
        order = type(group.order) == "number" and group.order or #clean,
      }
      ids[item.id] = item
      uids[item.uid] = true
      clean[#clean + 1] = item
    end
  end
  table.sort(clean, function(left, right)
    if left.order ~= right.order then return left.order < right.order end
    return left.name:lower() < right.name:lower()
  end)
  for index, group in ipairs(clean) do group.order = index - 1 end
  db.groups = clean
  return ids
end

local function recoveredGroup(db, groups)
  for _, group in ipairs(db.groups) do
    if group.name:lower() == "recovered" and not group.manual then return group end
  end
  local names = {}
  for _, group in ipairs(db.groups) do names[group.name:lower()] = true end
  local group = Schema.newGroup(uniqueName("Recovered", names))
  while groups[group.id] do group.id = group.id .. "-recovered" end
  group.order = #db.groups
  db.groups[#db.groups + 1] = group
  groups[group.id] = group
  return group
end

local function sanitize(db)
  if type(db) ~= "table" then return Schema.newDatabase() end
  if type(db.version) ~= "number" or db.version ~= db.version then db.version = 0 end
  for _, key in ipairs({ "messages", "layouts", "characters" }) do
    if type(db[key]) ~= "table" then db[key] = {} end
  end
  local groups = sanitizeGroups(db)
  local recovered
  for id, message in pairs(db.messages) do
    if type(message) ~= "table" or type(message.label) ~= "string" then
      db.messages[id] = nil
    elseif type(message.scope) ~= "table" or (message.scope.kind ~= "global" and message.scope.kind ~= "instance") then
      db.messages[id] = nil
    else
      if message.scope.kind == "global" then
        if type(message.scope.group) ~= "string" or not groups[message.scope.group] then
          recovered = recovered or recoveredGroup(db, groups)
          message.scope.group = recovered.id
        end
        message.scope.contentTypes = nil
        message.scope.bosses = nil
      elseif type(message.scope.instanceID) ~= "string" and type(message.scope.instanceID) ~= "number" then
        db.messages[id] = nil
      else
        -- A damaged boss list falls back to the whole instance; separators
        -- have none.
        message.scope.bosses = message.kind ~= "separator" and Schema.cleanBosses(message.scope.bosses) or nil
      end
      if db.messages[id] then
        if not validUID(message.uid) then
          message.uid = Schema.newUID()
        end
        if message.order ~= nil and type(message.order) ~= "number" then message.order = tonumber(message.order) end
      end
      if type(message.body) ~= "string" then
        message.body = ""
        if message.kind ~= "separator" then message.enabled = false end
      end
      if type(message.filters) ~= "table" then message.filters = {} end
      for _, key in ipairs({ "classes", "specs", "roles", "me", "party" }) do
        if message.filters[key] ~= nil and type(message.filters[key]) ~= "table" then message.filters[key] = nil end
      end
    end
  end
  for id, layout in pairs(db.layouts) do
    if type(layout) ~= "table" then
      db.layouts[id] = nil
    else
      layout.name = cleanLayoutName(layout.name)
      if type(layout.settings) ~= "table" then layout.settings = {} end
    end
  end
  return db
end

local function typeSet(types)
  local values = cleanContentTypes(types, true)
  local key = {}
  for _, contentType in ipairs(Schema.CONTENT_TYPES) do
    if values[contentType] then key[#key + 1] = contentType end
  end
  return table.concat(key, ","), values
end

local LABELS = {
  dungeon = "Dungeon", raid = "Raid", delve = "Delve", scenario = "Scenario", world = "Open world",
  battleground = "Battleground", arena = "Arena",
}
local SHORT_LABELS = {
  dungeon = "Dungeon", raid = "Raid", delve = "Delve", scenario = "Scen", world = "World",
  battleground = "BG", arena = "Arena",
}

local TINY_LABELS = {
  dungeon = "D", raid = "R", delve = "Dv", scenario = "Sc", world = "W", battleground = "BG", arena = "A",
}
local PVE_TYPES = { "dungeon", "raid", "delve", "scenario", "world" }
local PVP_TYPES = { "battleground", "arena" }

-- Type names for a group name. A complete PvE or PvP set is named as one,
-- and all seven types are "All content".
local function typeLabels(types, labels)
  labels = labels or LABELS
  local function all(list)
    for _, contentType in ipairs(list) do if not types[contentType] then return false end end
    return true
  end
  local pve, pvp = all(PVE_TYPES), all(PVP_TYPES)
  if pve and pvp then return "All content" end
  local result = {}
  if pve then result[1] = "PvE" end
  for _, contentType in ipairs(Schema.CONTENT_TYPES) do
    local inPve = contentType ~= "battleground" and contentType ~= "arena"
    if types[contentType] and not (inPve and pve) and not (not inPve and pvp) then result[#result + 1] = labels[contentType] end
  end
  if pvp then result[#result + 1] = "PvP" end
  return table.concat(result, ", ")
end

-- "<base> (<types>)" within the 40-character name limit: the longest type
-- names that fit whole, else the shortest that leave room for some of the
-- base, never a cut suffix.
local function splitName(base, types)
  base = cutCharacters(base, 40):match("^(.-)%s*$")
  local suffixes = {}
  for index, labels in ipairs({ LABELS, SHORT_LABELS, TINY_LABELS }) do
    suffixes[index] = " (" .. typeLabels(types, labels) .. ")"
    if characterCount(base) + characterCount(suffixes[index]) <= 40 then return base .. suffixes[index] end
  end
  local suffix = suffixes[3]
  for _, candidate in ipairs(suffixes) do
    if characterCount(candidate) <= 28 then suffix = candidate; break end
  end
  return (cutCharacters(cutCharacters(base, 40 - characterCount(suffix)):match("^(.-)%s*$") .. suffix, 40))
end
Schema.splitName = splitName

local function migrateV5(db)
  local ids = sanitizeGroups(db)
  local recovered = nil
  for _, message in pairs(db.messages) do
    if type(message) == "table" and type(message.scope) == "table" and message.scope.kind == "global" then
      if type(message.scope.group) ~= "string" or not ids[message.scope.group] then
        recovered = recovered or recoveredGroup(db, ids)
        message.scope.group = recovered.id
      end
    end
  end
  local original = {}
  for _, group in ipairs(db.groups) do original[#original + 1] = group end
  local rebuilt = {}
  -- Existing groups keep their names; splits take the free ones.
  local names = {}
  for _, group in ipairs(original) do names[group.name:lower()] = true end
  -- Where a callout showed before v5: its group's types, narrowed by its own.
  -- A callout whose own types left nothing keeps its group's types.
  local function effectiveKey(message, groupTypes)
    local own = message.scope.contentTypes
    -- Seed v1 made samples dungeon-only; seed v2 widened untouched ones to PvE.
    -- Migration runs before seeding, so widen them here.
    local provenance = message.provenance
    if type(db.seedVersion) == "number" and db.seedVersion < 2 and type(provenance) == "table" and provenance.seed == 1
      and type(own) == "table" and #own == 1 and own[1] == "dungeon" then
      own = PVE_TYPES
    end
    if type(own) ~= "table" or next(own) == nil then return typeSet(groupTypes) end
    local _, ownTypes = typeSet(own)
    local both = {}
    for contentType in pairs(groupTypes) do
      if ownTypes[contentType] then both[contentType] = true end
    end
    if next(both) == nil then return typeSet(groupTypes) end
    return typeSet(both)
  end
  for _, group in ipairs(original) do
    local groupKey, groupTypes = typeSet(group.contentTypes)
    local partitions, keys = {}, {}
    for _, message in pairs(db.messages) do
      if type(message) == "table" and type(message.scope) == "table" and message.scope.kind == "global"
        and message.scope.group == group.id and message.kind ~= "separator" then
        local key, types = effectiveKey(message, groupTypes)
        if not partitions[key] then
          partitions[key] = { types = types, count = 0 }
          keys[#keys + 1] = key
        end
        partitions[key].count = partitions[key].count + 1
      end
    end
    table.sort(keys)
    -- The largest set keeps the group; a tie goes to the group's own types.
    local selectedKey
    for _, key in ipairs(keys) do
      local partition = partitions[key]
      local best = selectedKey and partitions[selectedKey]
      if not best or partition.count > best.count or (partition.count == best.count and key == groupKey) then
        selectedKey = key
      end
    end
    local selected = selectedKey and partitions[selectedKey] or { types = groupTypes, count = 0 }
    group.contentTypes = selected.types
    group.isDefault = nil
    rebuilt[#rebuilt + 1] = group
    for _, key in ipairs(keys) do
      local partition = partitions[key]
      if key ~= selectedKey then
        local candidate = uniqueName(splitName(group.name, partition.types), names)
        names[candidate:lower()] = true
        local split = Schema.newGroup(candidate, partition.types)
        split.manual, split.off = group.manual, group.off
        -- Standalone migration (and deterministic tests) may not have the
        -- runtime ID generator. Do not let a generated split replace the
        -- recovered group or another existing group.
        while ids[split.id] do split.id = split.id .. "-split" end
        ids[split.id] = split
        split.order = #rebuilt
        rebuilt[#rebuilt + 1] = split
        for _, message in pairs(db.messages) do
          if type(message) == "table" and type(message.scope) == "table" and message.scope.group == group.id
            and message.kind ~= "separator" then
            if effectiveKey(message, groupTypes) == key then message.scope.group = split.id end
          end
        end
      end
    end
  end
  db.groups = rebuilt
  for index, group in ipairs(db.groups) do group.order = index - 1 end
  for _, message in pairs(db.messages) do
    if type(message) == "table" and type(message.scope) == "table" then message.scope.contentTypes = nil end
  end
end

function Schema.migrate(db)
  if type(db) ~= "table" then db = Schema.newDatabase() end
  if type(db.version) ~= "number" or db.version ~= db.version then db.version = 0 end
  for _, key in ipairs({ "messages", "layouts", "characters" }) do
    if type(db[key]) ~= "table" then db[key] = {} end
  end
  local version = db.version
  if version > Schema.VERSION then return nil, "database is newer than this addon" end
  if version < 1 then
    db.messages = db.messages or {}
    db.layouts = db.layouts or {}
    db.characters = db.characters or {}
    db.seedVersion = db.seedVersion or 0
    db.version = 1
  end
  if version < 2 then
    -- Version 2 reserves catalog metadata and makes layout settings explicit.
    -- Existing message records remain byte-for-byte compatible.
    db.catalogVersion = db.catalogVersion or 1
    for _, layout in pairs(db.layouts) do
      if type(layout) == "table" then layout.settings = layout.settings or {} end
    end
    db.version = 2
  end
  if version < 3 then
    for _, message in pairs(db.messages) do
      if type(message) == "table" and type(message.uid) ~= "string" then message.uid = Schema.newUID() end
    end
    for _, layout in pairs(db.layouts) do
      if type(layout) == "table" and type(layout.uid) ~= "string" then layout.uid = Schema.newUID() end
    end
    db.version = 3
  end
  if version < 4 then
    -- Version 4 introduced callout groups: every global callout went into a
    -- "Global" group shown everywhere.
    if type(db.groups) ~= "table" or next(db.groups) == nil then
      local global = Schema.newGroup("Global")
      db.groups = { global }
      for _, message in pairs(db.messages) do
        if type(message) == "table" and type(message.scope) == "table" and message.scope.kind == "global"
          and message.scope.group == nil then
          message.scope.group = global.id
        end
      end
    end
    db.version = 4
  end
  if version < 5 then
    migrateV5(db)
    db.version = 5
  end
  -- One-time cleanups, each recorded so it runs once: the finished raid boss
  -- probe log (/bosun bossprobe can record a new one).
  if type(db.cleanups) ~= "table" then db.cleanups = {} end
  if not db.cleanups.bossProbe2026_11 then
    db.bossProbe = nil
    db.cleanups.bossProbe2026_11 = true
  end
  db = sanitize(db)
  return db
end

if type(addon) == "table" then addon.Core.Schema = Schema end
return Schema
