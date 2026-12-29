local _, addon = ...
local Seed = { VERSION = 3 }
local Normalize = (type(addon) == "table" and addon.Core.Normalize) or require("Bosun.Core.Normalize")
local Schema = (type(addon) == "table" and addon.Core.Schema) or require("Bosun.Core.Schema")
-- What a new install starts with: useful to any class, spec and role.
local starters = {
  { name = "All dungeons", contentTypes = { "dungeon" }, callouts = {
    { "Need a sec", "Need a sec before the next pull." },
    { "Skull first", "Focus skull {skull} first." },
    { "Good run", "Good run, thanks all!" },
  } },
  { name = "Dungeons and raids", contentTypes = { "dungeon", "raid" }, callouts = {
    { "Thanks for invite", "Thanks for the invite!", { hideInMythicPlus = true } },
  } },
}

-- The first seed made a generic test button for every catalog category. Only
-- remove records that still exactly match that generated shape; user edits,
-- renamed entries, and current-season test buttons are intentionally retained.
local function cleanupFromV2(db, catalog)
  local byID = (catalog or {}).byID or {}
  for messageID, message in pairs(db.messages or {}) do
    local instanceID = type(message) == "table" and type(message.scope) == "table" and message.scope.instanceID
    local item = instanceID and (byID[instanceID] or (catalog and catalog.getLegacy and catalog.getLegacy(instanceID)))
    local expected = item and ("This is a test — " .. item.name .. ".")
    if type(message) == "table" and message.provenance and message.provenance.seed and message.label == "Test callout"
      and expected and message.body == expected and item.season ~= "Midnight-2" and not item.currentSeason then
      db.messages[messageID] = nil
    end
  end
end

-- The player's callouts and groups as one short value, to tell whether a new
-- install is still as it came. IDs are left out: they say nothing about edits,
-- and an instance's can change when the catalog learns its real one.
local SKIPPED = { id = true, uid = true, provenance = true, instanceID = true }
local function flatten(value)
  if type(value) ~= "table" then return tostring(value) end
  local parts = {}
  for key, item in pairs(value) do
    if not SKIPPED[key] then parts[#parts + 1] = tostring(key) .. "=" .. flatten(item) end
  end
  table.sort(parts)
  return "{" .. table.concat(parts, ";") .. "}"
end
function Seed.fingerprint(db)
  local parts = {}
  for _, list in ipairs({ db.groups or {}, db.messages or {} }) do
    for _, item in pairs(list) do parts[#parts + 1] = flatten(item) end
  end
  table.sort(parts)
  local hash = 5381
  local text = table.concat(parts, "\n")
  for index = 1, #text do hash = (hash * 33 + text:byte(index)) % 4294967296 end
  return #parts .. ":" .. hash
end

-- Whether a new install still has just what it came with. The first change
-- ends that for good, even if it is undone. Older installs have no starting
-- point saved, so they never count.
function Seed.untouched(db)
  if type(db) ~= "table" or not db.starterPrint then return false end
  if db.starterPrint == Seed.fingerprint(db) then return true end
  db.starterPrint = nil
  return false
end

function Seed.apply(db, createID, catalog)
  if type(db) ~= "table" then return false end
  local version = db.seedVersion or 0
  if version >= Seed.VERSION then return false end
  if version >= 1 then
    if version < 3 then cleanupFromV2(db, catalog) end
    db.seedVersion = Seed.VERSION; return true
  end
  db.messages = db.messages or {}
  local fresh = next(db.messages) == nil and next(db.groups or {}) == nil
  db.groups = db.groups or {}
  -- An existing group is reused only if it has the same name and shows in
  -- exactly the same places. Existing callouts are never moved.
  local function groupFor(starter)
    local types, taken, ids = {}, {}, {}
    for _, contentType in ipairs(starter.contentTypes) do types[contentType] = true end
    for _, group in ipairs(db.groups) do
      if type(group) == "table" and type(group.name) == "string" then
        taken[group.name:lower()] = true
        if group.id then ids[group.id] = true end
        local same = group.name:lower() == starter.name:lower() and not group.manual
        for _, contentType in ipairs(Schema.CONTENT_TYPES) do
          if ((group.contentTypes or {})[contentType] == true) ~= (types[contentType] == true) then same = false end
        end
        if same then return group end
      end
    end
    local group = Schema.newGroup(Schema.uniqueName(starter.name, taken), types)
    while ids[group.id] do group.id = group.id .. "-2" end
    group.order = #db.groups
    db.groups[#db.groups + 1] = group
    return group
  end
  local function add(label, body, scope, order, filters)
    local normalized = Normalize.body(body)
    -- Seed data follows the same secure-macro boundary as editor input.  A
    -- bad future seed must not create a button that cannot be sent.
    if not normalized then return false end
    local id = createID()
    db.messages[id] = { id=id, uid=Schema.newUID(), order=order, label=label, body=normalized.body, enabled=true, scope=scope, filters=filters or {}, provenance={seed=Seed.VERSION} }
    return true
  end
  for _, starter in ipairs(starters) do
    local group = groupFor(starter)
    for index, item in ipairs(starter.callouts) do
      add(item[1], item[2], { kind = "global", group = group.id }, index, item[3] and { hideInMythicPlus = item[3].hideInMythicPlus })
    end
  end
  for _, instance in ipairs((catalog or {}).all or {}) do
    -- Only current-season instances get a test callout; categories and legacy rows do not.
    local current = not (type(addon) == "table" and addon.IsForever) and (instance.currentSeason or instance.season == "Midnight-2")
    if instance.id and current and not instance.legacy and instance.id:match("^instance:") then add("Test callout", "Testing my Bosun callouts for " .. instance.name .. ", ignore me!", {kind="instance",instanceID=instance.id}) end
  end
  if fresh then db.starterPrint = Seed.fingerprint(db) end
  db.seedVersion = Seed.VERSION; return true
end
if type(addon) == "table" then addon.Seed = Seed end
return Seed
