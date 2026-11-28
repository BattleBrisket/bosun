local _, addon = ...
local Layouts = {}
local Schema = (type(addon) == "table" and addon.Core.Schema) or require("Bosun.Core.Schema")

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}; for k, v in pairs(value) do out[k] = copy(v) end; return out
end

function Layouts.characterKey(name, realm)
  assert(type(name) == "string" and name ~= "", "character name required")
  assert(type(realm) == "string" and realm ~= "", "realm required")
  return name .. "-" .. realm
end

function Layouts.ensure(db, characterKey, newID, displayName)
  db.layouts, db.characters = db.layouts or {}, db.characters or {}
  local profile = db.characters[characterKey]
  if profile then
    local existing = db.layouts[profile.baseLayoutID]
    if existing and not existing.uid then existing.uid = Schema.newUID() end
    return profile
  end
  local id = newID()
  db.layouts[id] = { id = id, uid = Schema.newUID(), name = displayName, settings = {} }
  profile = { baseLayoutID = id, specLayouts = {}, perSpec = false }
  db.characters[characterKey] = profile
  return profile
end

function Layouts.active(db, characterKey, specID)
  local profile = db.characters and db.characters[characterKey]
  if not profile then return nil end
  local id = profile.baseLayoutID
  if profile.perSpec and specID and profile.specLayouts[specID] then id = profile.specLayouts[specID] end
  return db.layouts[id], id
end

function Layouts.create(db, name, newID, settings)
  local id = newID(); db.layouts[id] = { id = id, uid = Schema.newUID(), name = name, settings = copy(settings or {}) }; return db.layouts[id]
end
function Layouts.copy(db, sourceID, name, newID)
  local source = assert(db.layouts[sourceID], "source layout not found")
  return Layouts.create(db, name, newID, source.settings)
end
function Layouts.delete(db, id, fallbackID)
  if not db.layouts[id] or id == fallbackID or not db.layouts[fallbackID] then return false, "invalid fallback" end
  for _, profile in pairs(db.characters or {}) do
    if profile.baseLayoutID == id then profile.baseLayoutID = fallbackID end
    for specID, layoutID in pairs(profile.specLayouts or {}) do if layoutID == id then profile.specLayouts[specID] = fallbackID end end
  end
  db.layouts[id] = nil; return true
end

if type(addon) == "table" then addon.Core.Layouts = Layouts end
return Layouts
