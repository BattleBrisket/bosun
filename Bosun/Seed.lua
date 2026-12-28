local _, addon = ...
local Seed = { VERSION = 3 }
-- Seed globals apply to all PvE content, including the open world, but not PvP.
local PVE = { "dungeon", "raid", "delve", "scenario", "world" }
local Normalize = (type(addon) == "table" and addon.Core.Normalize) or require("Bosun.Core.Normalize")
local Schema = (type(addon) == "table" and addon.Core.Schema) or require("Bosun.Core.Schema")
local samples = {
  { "Let tank pull", "Please do not pull extra for me — I'm choosing packs and staggering pulls around cooldowns and ability timings." },
  { "Lust now", "Hero/Bloodlust/Timewarp/Dragon-thingy" }, { "Lust after debuff", "Pop hero when debuff drops." },
  { "Skull first", "Focus down skull {skull} — next thing to die." }, { "Wait for rez", "Waiting for rez before pulling more." },
  { "Healer mana?", "Need MANA, healer?" }, { "Multiline test fixture", "Move away from hammer circles immediately so the pyre circle spawns away from them too.\nDPS helps soak pyre." },
}
local function copy(list) local out = {}; for i, v in ipairs(list) do out[i] = v end; return out end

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

function Seed.apply(db, createID, catalog)
  if type(db) ~= "table" then return false end
  local version = db.seedVersion or 0
  if version >= Seed.VERSION then return false end
  if version >= 1 then
    if version < 3 then cleanupFromV2(db, catalog) end
    db.seedVersion = Seed.VERSION; return true
  end
  db.messages = db.messages or {}
  -- A new install puts the sample callouts in a "Global" group for PvE
  -- content; an existing group of that name is reused only if it shows in
  -- exactly those places. Existing callouts are never moved.
  db.groups = db.groups or {}
  local global
  for _, group in ipairs(db.groups) do
    local types = type(group) == "table" and group.contentTypes or {}
    local same = type(group) == "table" and type(group.name) == "string" and group.name:lower() == "global"
      and not group.manual
    for _, contentType in ipairs(Schema.CONTENT_TYPES) do
      local wanted = false
      for _, pve in ipairs(PVE) do if pve == contentType then wanted = true end end
      if (types[contentType] == true) ~= wanted then same = false end
    end
    if same then global = group; break end
  end
  if not global then
    local types = {}
    for _, contentType in ipairs(PVE) do types[contentType] = true end
    local taken = {}
    for _, group in ipairs(db.groups) do
      if type(group) == "table" and type(group.name) == "string" then taken[group.name:lower()] = true end
    end
    global = Schema.newGroup(Schema.uniqueName("Global", taken), types)
    global.order = #db.groups
    db.groups[#db.groups + 1] = global
  end
  local function add(label, body, scope, order)
    local normalized = Normalize.body(body)
    -- Seed data follows the same secure-macro boundary as editor input.  A
    -- bad future seed must not create a button that cannot be sent.
    if not normalized then return false end
    local id = createID()
    db.messages[id] = { id=id, uid=Schema.newUID(), order=order, label=label, body=normalized.body, enabled=true, scope=scope, filters={}, provenance={seed=Seed.VERSION} }
    return true
  end
  for index, item in ipairs(samples) do add(item[1], item[2], { kind = "global", group = global.id }, index) end
  for _, instance in ipairs((catalog or {}).all or {}) do
    -- Only current-season instances get a test callout; categories and legacy rows do not.
    local current = not (type(addon) == "table" and addon.IsForever) and (instance.currentSeason or instance.season == "Midnight-2")
    if instance.id and current and not instance.legacy and instance.id:match("^instance:") then add("Test callout", "This is a test — " .. instance.name .. ".", {kind="instance",instanceID=instance.id}) end
  end
  db.seedVersion = Seed.VERSION; return true
end
if type(addon) == "table" then addon.Seed = Seed end
return Seed
