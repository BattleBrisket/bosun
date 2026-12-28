local _, addon = ...
local Normalize = (type(addon) == "table" and addon.Core.Normalize) or require("Bosun.Core.Normalize")
local Schema = (type(addon) == "table" and addon.Core.Schema) or require("Bosun.Core.Schema")
local Alerts = (type(addon) == "table" and addon.Core.Alerts) or require("Bosun.Core.Alerts")
local Stub = _G.LibStub or require("Bosun.Libs.LibStub.LibStub")
local LibSerialize = Stub:GetLibrary("LibSerialize", true) or require("Bosun.Libs.LibSerialize.LibSerialize")
local LibDeflate = Stub:GetLibrary("LibDeflate", true) or require("Bosun.Libs.LibDeflate.LibDeflate")

local Transfer = { PREFIX = "!BOSUN:2!", VERSION = 2, MAX_TEXT = 60000, MAX_MESSAGES = 500, MAX_DATA = 1024 * 1024, MAX_DEPTH = 10 }
local GROUP_CONTENT_TYPES = {}
for _, contentType in ipairs(Schema.CONTENT_TYPES) do GROUP_CONTENT_TYPES[contentType] = true end

local function copy(value, seen)
  if type(value) ~= "table" then return value end
  seen = seen or {}
  if seen[value] then return nil end
  seen[value] = true
  local result = {}
  for key, item in pairs(value) do result[copy(key, seen)] = copy(item, seen) end
  seen[value] = nil
  return result
end

local validUID = Schema.validUID

local function listSize(value, limit)
  if type(value) ~= "table" then return nil end
  local size = 0
  for key in pairs(value) do
    if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then return nil end
    size = math.max(size, key)
  end
  if size > limit then return nil end
  for index = 1, size do if value[index] == nil then return nil end end
  return size
end

local function stringAtMost(value, limit)
  return type(value) == "string" and #value <= limit and value or nil
end

local function charactersAtMost(value, limit)
  return type(value) == "string" and Schema.characterCount(value) <= limit and value or nil
end

local function finite(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

-- Imported labels are rendered in WoW's markup-aware font strings.
local function safeText(value, limit)
  if not stringAtMost(value, limit) then return nil end
  if value:find("[%z\1-\31\127]") then return nil end
  if value:gsub("||", ""):find("|", 1, true) then return nil end
  return value
end

local function sanitizeEntry(value, party)
  if type(value) ~= "table" then return nil end
  if value.dps ~= nil then
    if not party or (value.dps ~= "caster" and value.dps ~= "melee")
      or (value.state ~= "any" and value.state ~= "only")
      or value.classID ~= nil or value.specID ~= nil or value.group ~= nil
      or value.cc ~= nil or value.dispel ~= nil then return nil end
    return { dps = value.dps, state = value.state }
  end
  if value.classID ~= nil then
    if not finite(value.classID) or value.group ~= nil or value.cc ~= nil or value.dispel ~= nil then return nil end
    if value.specID ~= nil and not finite(value.specID) then return nil end
    return { classID = value.classID, specID = value.specID }
  end
  if value.group ~= nil then
    return value.group == "hardcc" and value.cc == nil and value.dispel == nil and value.specID == nil and { group = "hardcc" } or nil
  end
  if type(value.cc) == "string" and value.dispel == nil and value.specID == nil then
    if value.state ~= nil and value.state ~= "selected" and value.state ~= "unselected" then return nil end
    return { cc = value.cc, state = value.state or "selected" }
  end
  if type(value.dispel) == "string" and value.dispel:match("^[A-Za-z]+$") and #value.dispel <= 32
    and value.group == nil and value.cc == nil and value.specID == nil then
    if value.state ~= nil and value.state ~= "any" and value.state ~= "none" then return nil end
    return { dispel = value.dispel, state = value.state or "any" }
  end
  return nil
end

local function sanitizeList(value, check)
  if value == nil then return nil end
  local size = listSize(value, 100)
  if not size then return nil, "invalid filters" end
  local result = {}
  for index = 1, size do
    if not check(value[index]) then return nil, "invalid filters" end
    result[index] = value[index]
  end
  return result
end

local function sanitizeEntries(value, party)
  if value == nil then return nil end
  local size = listSize(value, 100)
  if not size then return nil, "invalid filters" end
  local result = {}
  for index = 1, size do
    result[index] = sanitizeEntry(value[index], party)
    if not result[index] then return nil, "invalid filters" end
  end
  return result
end

local function sanitizeFilters(value)
  if value == nil then return {} end
  if type(value) ~= "table" then return nil, "filters must be a table" end
  local result = {}
  result.classes = sanitizeList(value.classes, finite)
  result.specs = sanitizeList(value.specs, finite)
  result.roles = sanitizeList(value.roles, function(item) return stringAtMost(item, 32) ~= nil end)
  result.me = sanitizeEntries(value.me)
  result.party = sanitizeEntries(value.party, true)
  for _, key in ipairs({ "classes", "specs", "roles", "me", "party" }) do
    if value[key] ~= nil and not result[key] then return nil, "invalid filters" end
  end
  if value.partyMatch ~= nil and value.partyMatch ~= "all" and value.partyMatch ~= "any" then
    return nil, "invalid filters"
  end
  if value.partyMatch == "all" then result.partyMatch = "all" end
  if value.hideInMythicPlus ~= nil and type(value.hideInMythicPlus) ~= "boolean" then return nil, "invalid filters" end
  if value.hideInMythicPlus then result.hideInMythicPlus = true end
  return result
end

local function sanitizeScope(value)
  if type(value) ~= "table" or (value.kind ~= "global" and value.kind ~= "instance") then return nil, "scope is required" end
  local result = { kind = value.kind }
  if value.kind == "instance" then
    if type(value.instanceID) == "string" then
      if not safeText(value.instanceID, 64) then return nil, "invalid instance" end
    elseif type(value.instanceID) == "number" then
      if not finite(value.instanceID) or value.instanceID <= 0 or value.instanceID % 1 ~= 0 then return nil, "invalid instance" end
    else
      return nil, "instance is required"
    end
    result.instanceID = value.instanceID
    -- Shares from before boss lists simply have none: the whole instance.
    local bosses, err = Schema.cleanBosses(value.bosses)
    if err then return nil, err end
    result.bosses = bosses
  else
    if value.group ~= nil and (type(value.group) ~= "string" or not safeText(value.group, 128)) then
      return nil, "invalid group"
    end
    if value.groupUID ~= nil and not validUID(value.groupUID) then return nil, "invalid group" end
    if value.group ~= nil then result.group = value.group end
    if value.groupUID ~= nil then result.groupUID = value.groupUID end
    if value.contentTypes ~= nil then
      result.contentTypes = sanitizeList(value.contentTypes, function(item) return stringAtMost(item, 32) ~= nil end)
      if not result.contentTypes then return nil, "invalid content types" end
    end
  end
  return result
end

local function sanitizeGroup(value)
  if type(value) ~= "table" or not validUID(value.uid) then return nil, "invalid group" end
  if not safeText(value.name, 160) then return nil, "invalid group" end
  if value.manual ~= nil and type(value.manual) ~= "boolean" then return nil, "invalid group" end
  -- Match Schema/Alerts: strip markup/control pipes and count whole UTF-8
  -- characters so a 40-character localized group name is not split.
  local name = value.name:gsub("[%c|]", ""):match("^%s*(.-)%s*$")
  local index, count = 1, 0
  while index <= #name do
    local byte = name:byte(index)
    local length = byte < 0x80 and 1 or byte < 0xE0 and 2 or byte < 0xF0 and 3 or 4
    if index + length - 1 > #name then return nil, "invalid group" end
    index, count = index + length, count + 1
  end
  if name == "" or count > 40 then return nil, "invalid group" end
  if type(value.contentTypes) ~= "table" then return nil, "invalid group content types" end
  local contentTypes = {}
  for key, item in pairs(value.contentTypes) do
    local contentType = type(key) == "string" and key or item
    if not GROUP_CONTENT_TYPES[contentType] then
      return nil, "invalid group content types"
    end
    if (type(key) == "string" and item == true) or type(key) == "number" then contentTypes[contentType] = true end
  end
  if next(contentTypes) == nil then return nil, "invalid group content types" end
  return { uid = value.uid, name = name, contentTypes = contentTypes, manual = value.manual or nil }
end

local function sanitizeMessage(value)
  if type(value) ~= "table" then return nil, "message must be a table" end
  if value.kind ~= nil and value.kind ~= "separator" then return nil, "invalid message kind" end
  local scope, errorMessage = sanitizeScope(value.scope)
  if not scope then return nil, errorMessage end
  if value.uid ~= nil and not validUID(value.uid) then return nil, "invalid uid" end
  if value.order ~= nil and not finite(value.order) then return nil, "invalid order" end
  if value.enabled ~= nil and type(value.enabled) ~= "boolean" then return nil, "invalid enabled value" end
  if value.sayOnRightClick ~= nil and type(value.sayOnRightClick) ~= "boolean" then return nil, "invalid say value" end
  local result = { scope = scope, uid = value.uid, order = value.order, enabled = value.enabled ~= false }
  if value.sayOnRightClick ~= nil then result.sayOnRightClick = value.sayOnRightClick end
  if value.kind == "separator" then
    result.kind, result.label, result.body, result.enabled, result.filters = "separator", "Separator", "", true, {}
    result.scope.bosses = nil
    return result
  end
  if not safeText(value.label, 1024) then return nil, "invalid label" end
  if not charactersAtMost(value.label, 64) then return nil, "label too long" end
  if value.label:match("^%s*$") then return nil, "label is required" end
  local body = Normalize.body(value.body)
  if not body then return nil, "invalid callout text" end
  if not Normalize.validIcon(value.icon) then return nil, "invalid icon" end
  local filters
  filters, errorMessage = sanitizeFilters(value.filters)
  if not filters then return nil, errorMessage end
  result.label, result.body, result.filters = value.label, body.body, filters
  if value.icon ~= nil and value.icon ~= "" then result.icon = value.icon end
  return result
end

local function sanitizeSettings(value, template, depth)
  if type(value) == "string" then return stringAtMost(value, 1024) end
  if type(value) == "number" then return finite(value) and value or nil end
  if type(value) == "boolean" then return value end
  if type(value) ~= "table" or (depth or 0) >= Transfer.MAX_DEPTH then return nil end
  local result = {}
  for key, item in pairs(value) do
    if type(key) == "string" or type(key) == "number" then
      local expected = template and template[key]
      if (not template or expected ~= nil) and (not template or type(item) == type(expected)) then
        local clean = sanitizeSettings(item, type(expected) == "table" and expected or nil, (depth or 0) + 1)
        if clean ~= nil then result[key] = clean end
      end
    end
  end
  return result
end

local function sanitizeLayout(value, template)
  if type(value) ~= "table" or not safeText(value.name, 1024) then return nil, "layout name is required" end
  if not charactersAtMost(value.name, 64) then return nil, "layout name too long" end
  if value.name:match("^%s*$") then return nil, "layout name is required" end
  if value.uid ~= nil and not validUID(value.uid) then return nil, "invalid uid" end
  local settings = sanitizeSettings(value.settings or {}, template)
  if not settings then return nil, "invalid layout settings" end
  return { name = value.name, uid = value.uid, settings = settings }
end

local ALERT_CONTENT_TYPES = { "dungeon", "raid", "delve", "scenario", "battleground", "arena", "world" }
local ALERT_OUTLINES = { [""] = true, OUTLINE = true, THICKOUTLINE = true, MONOCHROME = true, ["MONOCHROME,OUTLINE"] = true }
local ALERT_ALIGNS = { LEFT = true, CENTER = true }
local ALERT_ANIMATIONS = { slide = true, grow = true, fade = true, none = true }
local ALERT_SENDER_DISPLAYS = { name = true, role = true, none = true }
local ALERT_GROW_DIRECTIONS = { down = true, up = true }
local ALERT_STYLE_FIELDS = {
  "uid", "name", "font", "fontSize", "fontOutline", "textColorMode", "fontColor", "ownColorEnabled", "ownColor", "showSender",
  "senderDisplay", "nameWidth", "duration", "fade", "maxAlerts", "flash", "flashColor", "flashTime", "point", "x", "y", "centerX",
  "centerY", "width", "height", "growDirection",
  "textAlign", "entryAnimation", "soundEnabled", "sound", "soundOwn", "showOwn",
}

local function validColor(value)
  if type(value) ~= "table" or listSize(value, 4) ~= 4 then return nil end
  local result = {}
  for index = 1, 4 do
    if type(value[index]) ~= "number" or value[index] ~= value[index] or value[index] < 0 or value[index] > 1 then return nil end
    result[index] = value[index]
  end
  return result
end

local function safeAlertString(value, limit)
  return safeText(value, 1024) and charactersAtMost(value, limit) and value or nil
end

local function validAlertNumber(value)
  return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function sanitizeAlertStyle(value)
  if type(value) ~= "table" or not validUID(value.uid) then return nil, "invalid alert style" end
  if not safeAlertString(value.name, 40) or value.name:match("^%s*$") then return nil, "invalid alert style name" end
  if value.font ~= nil and not safeAlertString(value.font, 200) then return nil, "invalid alert font" end
  if value.fontOutline ~= nil and not ALERT_OUTLINES[value.fontOutline] then return nil, "invalid alert outline" end
  if value.textColorMode ~= nil and value.textColorMode ~= "chat" and value.textColorMode ~= "single" then
    return nil, "invalid alert color mode"
  end
  if value.textAlign ~= nil and not ALERT_ALIGNS[value.textAlign] then return nil, "invalid alert alignment" end
  if value.growDirection ~= nil and not ALERT_GROW_DIRECTIONS[value.growDirection] then
    return nil, "invalid alert grow direction"
  end
  if value.entryAnimation ~= nil and not ALERT_ANIMATIONS[value.entryAnimation] then return nil, "invalid alert animation" end
  if value.senderDisplay ~= nil and not ALERT_SENDER_DISPLAYS[value.senderDisplay] then return nil, "invalid alert sender display" end
  if value.sound ~= nil and not Alerts.validSound(value.sound) then return nil, "invalid alert sound" end
  for _, key in ipairs({ "fontColor", "ownColor", "flashColor" }) do
    if value[key] ~= nil and not validColor(value[key]) then return nil, "invalid alert color" end
  end
  for _, key in ipairs({ "fontSize", "nameWidth", "duration", "fade", "maxAlerts", "flashTime", "x", "y", "width", "height" }) do
    if value[key] ~= nil and not validAlertNumber(value[key]) then return nil, "invalid alert number" end
  end
  for _, key in ipairs({ "ownColorEnabled", "showSender", "flash", "soundEnabled", "soundOwn", "centerX", "centerY", "showOwn" }) do
    if value[key] ~= nil and type(value[key]) ~= "boolean" then return nil, "invalid alert flag" end
  end
  if value.point ~= nil and not Alerts.validPoint(value.point) then
    return nil, "invalid alert point"
  end
  local style = {}
  for _, key in ipairs(ALERT_STYLE_FIELDS) do
    if value[key] ~= nil then style[key] = value[key] end
  end
  return Alerts.normalizeStyle(style)
end

local function sanitizeAlertSettings(value)
  if type(value) ~= "table" then return nil, "invalid alert settings" end
  if value.enabled ~= nil and type(value.enabled) ~= "boolean" then return nil, "invalid alert settings" end
  -- Older exports carry an account-wide showOwn; it now belongs to each
  -- style, so it is checked but not applied.
  if value.showOwn ~= nil and type(value.showOwn) ~= "boolean" then return nil, "invalid alert settings" end
  local result = { enabled = value.enabled == true, content = {} }
  if value.content ~= nil and type(value.content) ~= "table" then return nil, "invalid alert content" end
  for _, kind in ipairs(ALERT_CONTENT_TYPES) do
    local source = value.content and value.content[kind]
    if source ~= nil and type(source) ~= "table" then return nil, "invalid alert content" end
    source = source or {}
    for _, key in ipairs({ "enabled", "sayYell", "whispers" }) do
      if source[key] ~= nil and type(source[key]) ~= "boolean" then return nil, "invalid alert content" end
    end
    if source.style ~= nil and not validUID(source.style) then return nil, "invalid alert style uid" end
    result.content[kind] = {
      enabled = source.enabled == true,
      sayYell = source.sayYell == true,
      whispers = source.whispers == true,
      style = source.style,
    }
  end
  for _, key in ipairs({ "soloWorld", "soloWorldWhispers" }) do
    if value[key] ~= nil and type(value[key]) ~= "boolean" then return nil, "invalid alert settings" end
    result[key] = value[key] == true
  end
  if value.soloStyle ~= nil and not validUID(value.soloStyle) then return nil, "invalid alert style uid" end
  result.soloStyle = value.soloStyle
  return result
end

local function sanitizeAlertStyles(value)
  local size = listSize(value, 50)
  if not size then return nil, "too many alert styles (maximum 50)" end
  local result, seen = {}, {}
  for index = 1, size do
    local style, errorMessage = sanitizeAlertStyle(value[index])
    if not style then return nil, errorMessage end
    if seen[style.uid] then return nil, "duplicate alert style uid" end
    seen[style.uid] = true
    result[index] = style
  end
  return result
end

-- LibSerialize supports back-references. Reject them before any sanitizing
-- walk, since otherwise a small DAG can make recursive visitors exponential.
local function validTree(value, depth, seen, budget)
  budget.count = budget.count + 1
  if budget.count > budget.limit then return false end
  if type(value) ~= "table" then return true end
  if depth > Transfer.MAX_DEPTH or seen[value] then return false end
  seen[value] = true
  for key, item in pairs(value) do
    if not validTree(key, depth + 1, seen, budget) or not validTree(item, depth + 1, seen, budget) then return false end
  end
  return true
end

local function serialize(value)
  local ok, text = pcall(LibSerialize.Serialize, LibSerialize, value)
  return ok and type(text) == "string" and text or nil
end

local function same(left, right)
  local leftText, rightText = serialize(left), serialize(right)
  return leftText ~= nil and leftText == rightText
end

local function content(message)
  if message.kind == "separator" then return { kind = "separator", scope = message.scope } end
  return { label = message.label, body = message.body, icon = message.icon, scope = message.scope, filters = message.filters, sayOnRightClick = message.sayOnRightClick }
end

function Transfer.fingerprint(message)
  local clean = sanitizeMessage(message)
  return clean and serialize(content(clean)) or ""
end

local function changes(incoming, existing, kind)
  local result = {}
  local function add(name, left, right) if not same(left, right) then result[#result + 1] = name end end
  if kind == "layout" then
    if incoming.name ~= existing.name then result[#result + 1] = "label" end
    add("settings", incoming.settings, existing.settings)
  else
    if incoming.kind ~= "separator" then
      add("label", incoming.label, existing.label)
      add("text", incoming.body, existing.body)
      add("icon", incoming.icon, existing.icon)
      add("filters", incoming.filters, existing.filters)
      add("say", incoming.sayOnRightClick, existing.sayOnRightClick)
    end
    add("instance", incoming.scope, existing.scope)
  end
  return result
end

local function actions(status)
  if status == "new" then return { "import", "skip" }, "import" end
  if status == "update" then return { "update", "copy", "skip" }, "update" end
  if status == "unchanged" then return { "skip", "copy" }, "skip" end
  return { "skip" }, "skip"
end

local function contentFingerprint(value, kind)
  return kind == "layout" and serialize({ name = value.name, settings = value.settings }) or Transfer.fingerprint(value)
end

-- Local records by content fingerprint, built once per plan or remap (each
-- fingerprint sanitizes and serializes a record) instead of once per
-- incoming record.
local fingerprintIndexes = setmetatable({}, { __mode = "k" })
local function fingerprintIndex(records, kind)
  local byKind = fingerprintIndexes[records]
  if not byKind then byKind = {}; fingerprintIndexes[records] = byKind end
  if byKind[kind] then return byKind[kind] end
  local index = {}
  for _, record in pairs(records) do
    local clean = kind == "layout" and sanitizeLayout(record) or sanitizeMessage(record)
    if clean and (kind == "layout" or (clean.kind == "separator") == (kind == "separator")) then
      local candidate = contentFingerprint(clean, kind)
      if candidate and index[candidate] == nil then index[candidate] = record end
    end
  end
  byKind[kind] = index
  return index
end

local function find(records, incoming, kind)
  if incoming.uid then
    for _, record in pairs(records) do
      if record.uid == incoming.uid and (kind == "layout" or (record.kind == "separator") == (kind == "separator")) then return record end
    end
    return nil
  end
  local fingerprint = contentFingerprint(incoming, kind)
  return fingerprint and fingerprintIndex(records, kind)[fingerprint] or nil
end

local function makeItem(incoming, kind, records, context)
  local clean, errorMessage
  if kind == "layout" then
    clean, errorMessage = sanitizeLayout(incoming, context.settingsTemplate)
  else
    clean, errorMessage = sanitizeMessage(incoming)
  end
  if not clean then
    local allowed, action = actions("invalid")
    return { kind = kind, incoming = {}, status = "invalid", changes = {}, reason = errorMessage, actions = allowed, action = action }
  end
  if kind ~= "layout" and clean.scope.kind == "instance" then
    local instanceID = clean.scope.instanceID
    if type(context.resolveInstance) == "function" then
      local ok, resolved = pcall(context.resolveInstance, instanceID)
      if not ok then
        local allowed, action = actions("invalid")
        return { kind = kind, incoming = clean, status = "invalid", changes = {}, reason = "could not resolve instance", actions = allowed, action = action }
      end
      instanceID = resolved or instanceID
      clean.scope.instanceID = instanceID
    end
    if instanceID == nil or (type(context.knownInstance) == "function" and not context.knownInstance(instanceID)) then
      local allowed, action = actions("unknown-instance")
      return { kind = kind, incoming = clean, records = records, status = "unknown-instance", changes = {}, reason = "unknown instance", actions = allowed, action = action, instanceID = instanceID }
    end
  end
  local existing = find(records, clean, kind)
  local existingClean = existing and (kind == "layout" and sanitizeLayout(existing) or sanitizeMessage(existing))
  -- A UID match remains an update even if a stale local record now fails
  -- export sanitization; otherwise importing it would create a duplicate.
  local difference = existing and (existingClean and changes(clean, existingClean, kind) or { "record" }) or {}
  local status = existing and (#difference == 0 and "unchanged" or "update") or "new"
  local allowed, action = actions(status)
  return { kind = kind, incoming = clean, existing = existing, records = records, status = status, changes = difference, actions = allowed, action = action, instanceID = clean.scope and clean.scope.instanceID }
end

local function alertStyleChanges(incoming, existing)
  for _, key in ipairs(ALERT_STYLE_FIELDS) do
    local left, right = incoming[key], existing[key]
    if type(left) == "table" or type(right) == "table" then
      for index = 1, 4 do
        if (left and left[index]) ~= (right and right[index]) then return { "style" } end
      end
    elseif left ~= right then
      return { "style" }
    end
  end
  return {}
end

local function makeAlertStyleItem(incoming, styles)
  local clean, errorMessage = sanitizeAlertStyle(incoming)
  if not clean then
    local allowed, action = actions("invalid")
    return {
      kind = "alert-style", incoming = {}, status = "invalid", changes = {}, reason = errorMessage, actions = allowed, action = action,
    }
  end
  local existing
  for _, style in ipairs(styles) do
    if style.uid == clean.uid then
      existing = style
      break
    end
  end
  local difference = existing and alertStyleChanges(clean, existing) or {}
  local status = existing and (#difference == 0 and "unchanged" or "update") or "new"
  local allowed, action = actions(status)
  return {
    kind = "alert-style",
    incoming = clean,
    existing = existing,
    status = status,
    changes = difference,
    actions = allowed,
    action = action,
  }
end

local function makeAlertSettingsItem(incoming)
  local clean, errorMessage = sanitizeAlertSettings(incoming)
  if not clean then
    return {
      kind = "alert-settings", incoming = {}, status = "invalid", changes = {}, reason = errorMessage,
      actions = { "skip" }, action = "skip",
    }
  end
  return {
    kind = "alert-settings",
    incoming = clean,
    status = "new",
    changes = { "settings" },
    actions = { "import", "skip" },
    action = "import",
  }
end

function Transfer.export(bundle)
  if type(bundle) == "table" and bundle.name == nil and bundle[1] ~= nil then bundle = { name = "Imported callouts", messages = bundle } end
  if type(bundle) ~= "table" then return nil, "bundle name is required" end
  local name = bundle.name
  if not safeText(name, 1024) or not charactersAtMost(name, 64) or name:match("^%s*$") then name = "Imported callouts" end
  if bundle.messages == nil and bundle.layout == nil and bundle.alertSettings == nil and bundle.alertStyles == nil then
    return nil, "nothing to export"
  end
  local payload = { v = Transfer.VERSION, name = name }
  if bundle.game == "retail" or bundle.game == "forever" then payload.game = bundle.game end
  if bundle.messages ~= nil then
    local size = listSize(bundle.messages, Transfer.MAX_MESSAGES)
    if not size then return nil, "invalid message selection" end
    payload.messages = {}
    local groupsByID, exportedGroups, exportedOrder = {}, {}, {}
    for _, group in ipairs(bundle.groups or {}) do
      if type(group) == "table" and type(group.id) == "string" then groupsByID[group.id] = group end
    end
    for index = 1, size do
      local message, errorMessage = sanitizeMessage(bundle.messages[index])
      if not message then return nil, errorMessage end
      if message.scope.kind == "global" and message.scope.group then
        local group = groupsByID[message.scope.group]
        if group then
          local cleanGroup = sanitizeGroup(group)
          if not cleanGroup then return nil, "invalid group" end
          message.scope.group = nil
          message.scope.groupUID = cleanGroup.uid
          if not exportedGroups[cleanGroup.uid] then exportedOrder[#exportedOrder + 1] = cleanGroup.uid end
          exportedGroups[cleanGroup.uid] = cleanGroup
        end
        -- Local group IDs have no meaning outside this profile.  Older
        -- callers that do not provide groups still export a safe global
        -- callout, which imports by its legacy content-type set.
        message.scope.group = nil
        message.scope.contentTypes = nil
      end
      payload.messages[index] = message
    end
    payload.groups = {}
    for _, uid in ipairs(exportedOrder) do payload.groups[#payload.groups + 1] = exportedGroups[uid] end
  end
  if bundle.layout ~= nil then
    local layout, errorMessage = sanitizeLayout(bundle.layout)
    if not layout then return nil, errorMessage end
    payload.layout = layout
  end
  if bundle.alertSettings ~= nil then
    local settings, errorMessage = sanitizeAlertSettings(bundle.alertSettings)
    if not settings then return nil, errorMessage end
    payload.alertSettings = settings
  end
  if bundle.alertStyles ~= nil then
    local styles, errorMessage = sanitizeAlertStyles(bundle.alertStyles)
    if not styles then return nil, errorMessage end
    payload.alertStyles = styles
  end
  local raw = serialize(payload)
  if not raw then return nil, "could not serialize export" end
  local compressedOK, compressed = pcall(LibDeflate.CompressDeflate, LibDeflate, raw)
  if not compressedOK or type(compressed) ~= "string" then return nil, "could not compress export" end
  local encodedOK, encoded = pcall(LibDeflate.EncodeForPrint, LibDeflate, compressed)
  if not encodedOK or type(encoded) ~= "string" then return nil, "could not compress export" end
  if #encoded > Transfer.MAX_TEXT then return nil, "export is too large" end
  return Transfer.PREFIX .. encoded
end

local function decode(text)
  if type(text) ~= "string" then return nil, "import must be text" end
  text = text:gsub("%s", "")
  if text:sub(1, #Transfer.PREFIX) ~= Transfer.PREFIX then return nil, "unsupported import prefix" end
  local encoded = text:sub(#Transfer.PREFIX + 1)
  if encoded == "" then return nil, "import is empty" end
  -- LibDeflate has no output limit, so the input cap bounds memory: deflate
  -- expands at most ~1000:1. 500 callouts encode to about 40000 characters.
  if #encoded > Transfer.MAX_TEXT then return nil, "import text is too long" end
  local decodedOK, compressed = pcall(LibDeflate.DecodeForPrint, LibDeflate, encoded)
  if not decodedOK or type(compressed) ~= "string" then return nil, "invalid compressed import" end
  local decompressedOK, raw = pcall(LibDeflate.DecompressDeflate, LibDeflate, compressed)
  if not decompressedOK or type(raw) ~= "string" then return nil, "invalid compressed import" end
  if #raw > Transfer.MAX_DATA then return nil, "decompressed import exceeds 1 MB" end
  local loadedOK, success, payload = pcall(LibSerialize.Deserialize, LibSerialize, raw)
  if not loadedOK or not success or type(payload) ~= "table" then return nil, "invalid serialized import" end
  if not validTree(payload, 0, {}, { count = 0, limit = 20000 }) then return nil, "invalid serialized import structure" end
  if payload.v ~= Transfer.VERSION or type(payload.name) ~= "string" then return nil, "invalid import" end
  if payload.messages == nil and payload.layout == nil and payload.alertSettings == nil and payload.alertStyles == nil then
    return nil, "empty import"
  end
  local named = safeText(payload.name, 1024) and charactersAtMost(payload.name, 64)
  local result = { version = Transfer.VERSION, name = named and payload.name or "Imported callouts", messages = {} }
  if payload.game == "retail" or payload.game == "forever" then result.game = payload.game end
  if payload.messages ~= nil then
    local size = listSize(payload.messages, Transfer.MAX_MESSAGES)
    if not size then return nil, "invalid messages" end
    for index = 1, size do
      local message, errorMessage = sanitizeMessage(payload.messages[index])
      if not message then return nil, errorMessage end
      result.messages[index] = message
    end
  end
  if payload.groups ~= nil then
    local size = listSize(payload.groups, Transfer.MAX_MESSAGES)
    if not size then return nil, "invalid groups" end
    result.groups = {}
    local seen = {}
    for index = 1, size do
      local group, errorMessage = sanitizeGroup(payload.groups[index])
      if not group or seen[group.uid] then return nil, errorMessage or "duplicate group" end
      seen[group.uid] = true
      result.groups[index] = group
    end
  end
  if payload.layout ~= nil then
    local layout, errorMessage = sanitizeLayout(payload.layout)
    if not layout then return nil, errorMessage end
    result.layout = layout
  end
  if payload.alertSettings ~= nil then
    local settings, errorMessage = sanitizeAlertSettings(payload.alertSettings)
    if not settings then return nil, errorMessage end
    result.alertSettings = settings
  end
  if payload.alertStyles ~= nil then
    local styles, errorMessage = sanitizeAlertStyles(payload.alertStyles)
    if not styles then return nil, errorMessage end
    result.alertStyles = styles
  end
  return result
end

function Transfer.decode(text)
  local ok, bundle, errorMessage = pcall(decode, text)
  if ok and bundle then return bundle end
  return nil, ok and errorMessage or "import could not be read"
end

local function plan(bundle, context)
  fingerprintIndexes = setmetatable({}, { __mode = "k" })
  if type(bundle) ~= "table" or type(context) ~= "table" or type(context.messages) ~= "table" or type(context.layouts) ~= "table" then return nil, "invalid planning context" end
  local result = { name = bundle.name, items = {}, groupCreates = {}, groupCreateOrder = {} }
  local localGroups = type(context.groups) == "table" and context.groups or {}
  local byUID, byName, imported = {}, {}, {}
  for _, group in ipairs(localGroups) do
    if type(group) == "table" then
      byUID[group.uid] = group
      byName[(group.name or ""):lower()] = group
    end
  end
  for _, group in ipairs(bundle.groups or {}) do imported[group.uid] = group end
  local function sameTypes(left, right)
    for _, contentType in ipairs(Schema.CONTENT_TYPES) do
      if ((left or {})[contentType] == true) ~= ((right or {})[contentType] == true) then return false end
    end
    return true
  end
  -- Groups are the same kind only when both or neither open by hand.
  local function sameKind(group, types, manual)
    return sameTypes(group.contentTypes, types) and (group.manual == true) == (manual == true)
  end
  -- A group made for the import (or reused when one by that name already
  -- shows in exactly those places).
  local function groupFor(placeholder, name, types, manual)
    if result.groupCreates[placeholder] then return placeholder end
    local existing = byName[name:lower()]
    if existing and existing.contentTypes and sameKind(existing, types, manual) then return existing.id end
    name = Schema.uniqueName(name, byName)
    result.groupCreates[placeholder] = { uid = Schema.newUID(), name = name, contentTypes = types, manual = manual }
    result.groupCreateOrder[#result.groupCreateOrder + 1] = placeholder
    byName[name:lower()] = { id = placeholder, name = name, contentTypes = types, manual = manual }
    return placeholder
  end
  local function resolveGroup(scope)
    if scope.kind ~= "global" then return end
    local incoming = scope.groupUID and imported[scope.groupUID]
    -- Exports from before v5 narrowed a group callout with its own types.
    -- Keep where it showed: a "<group> (<types>)" group for the narrower set.
    if incoming and type(scope.contentTypes) == "table" and #scope.contentTypes > 0 then
      local own, both, keyParts = {}, {}, {}
      for _, contentType in ipairs(scope.contentTypes) do own[contentType] = true end
      for _, contentType in ipairs(Schema.CONTENT_TYPES) do
        if own[contentType] and incoming.contentTypes[contentType] then both[contentType] = true; keyParts[#keyParts + 1] = contentType end
      end
      if #keyParts > 0 and not sameTypes(both, incoming.contentTypes) then
        scope.group = groupFor("import-split:" .. incoming.uid .. ":" .. table.concat(keyParts, ","),
          Schema.splitName(incoming.name, both), both, incoming.manual)
        scope.contentTypes = nil
        scope.groupUID = nil
        return
      end
    end
    local existing = scope.groupUID and byUID[scope.groupUID]
    if not existing and incoming then
      local byNameMatch = byName[incoming.name:lower()]
      if byNameMatch and sameKind(byNameMatch, incoming.contentTypes, incoming.manual) then existing = byNameMatch end
    end
    if existing then
      scope.group = existing.id
    elseif incoming then
      local placeholder = "import-group:" .. incoming.uid
      scope.group = placeholder
      if not result.groupCreates[placeholder] then
        result.groupCreates[placeholder] = incoming
        result.groupCreateOrder[#result.groupCreateOrder + 1] = placeholder
        byName[incoming.name:lower()] = { id = placeholder, name = incoming.name, contentTypes = incoming.contentTypes, manual = incoming.manual }
      end
    else
      -- An old export: known types in canonical order; none means everywhere.
      local types, keyParts = {}, {}
      for _, contentType in ipairs(scope.contentTypes or {}) do types[contentType] = true end
      for _, contentType in ipairs(Schema.CONTENT_TYPES) do
        if types[contentType] then keyParts[#keyParts + 1] = contentType end
      end
      if #keyParts == 0 then
        for _, contentType in ipairs(Schema.CONTENT_TYPES) do types[contentType] = true; keyParts[#keyParts + 1] = contentType end
      end
      types = {}
      for _, contentType in ipairs(keyParts) do types[contentType] = true end
      local key = table.concat(keyParts, ",")
      for _, group in ipairs(localGroups) do
        if type(group) == "table" and sameKind(group, types, nil) then existing = group; break end
      end
      if existing then
        scope.group = existing.id
      else
        local name = #keyParts == #Schema.CONTENT_TYPES and "Imported" or Schema.splitName("Imported", types)
        local placeholder = "import-legacy:" .. key
        if not result.groupCreates[placeholder] then
          name = Schema.uniqueName(name, byName)
          result.groupCreates[placeholder] = { uid = Schema.newUID(), name = name, contentTypes = types }
          result.groupCreateOrder[#result.groupCreateOrder + 1] = placeholder
          byName[name:lower()] = { id = placeholder, name = name, contentTypes = types }
        end
        scope.group = placeholder
      end
    end
    scope.contentTypes = nil
    scope.groupUID = nil
  end
  if bundle.messages ~= nil then
    local size = listSize(bundle.messages, Transfer.MAX_MESSAGES)
    if not size then return nil, "invalid messages" end
    local seenUID = {}
    for index = 1, size do
      local incoming = bundle.messages[index]
      if type(incoming) == "table" and incoming.uid and seenUID[incoming.uid] then
        local duplicate = {}; for key, value in pairs(incoming) do duplicate[key] = value end
        duplicate.uid, incoming = nil, duplicate
      elseif type(incoming) == "table" and incoming.uid then
        seenUID[incoming.uid] = true
      end
      if type(incoming) == "table" and type(incoming.scope) == "table" then
        incoming = copy(incoming)
        incoming.scope = copy(incoming.scope)
        resolveGroup(incoming.scope)
      end
      local kind = type(incoming) == "table" and incoming.kind == "separator" and "separator" or "callout"
      result.items[#result.items + 1] = makeItem(incoming, kind, context.messages, context)
    end
  end
  if bundle.layout then result.items[#result.items + 1] = makeItem(bundle.layout, "layout", context.layouts, context) end
  local alerts = Alerts.normalize(type(context.alerts) == "table" and copy(context.alerts) or {})
  if bundle.alertStyles ~= nil then
    for _, style in ipairs(bundle.alertStyles) do
      result.items[#result.items + 1] = makeAlertStyleItem(style, alerts.styles)
    end
  end
  if bundle.alertSettings ~= nil then
    result.items[#result.items + 1] = makeAlertSettingsItem(bundle.alertSettings)
  end
  return result
end

function Transfer.plan(bundle, context)
  local ok, result, errorMessage = pcall(plan, bundle, context)
  if ok and result then return result end
  return nil, ok and errorMessage or "invalid import plan"
end

function Transfer.remapInstance(plan, fromID, toID)
  fingerprintIndexes = setmetatable({}, { __mode = "k" })
  local count = 0
  for _, item in ipairs(plan and plan.items or {}) do
    if item.incoming and item.incoming.scope and item.incoming.scope.kind == "instance" and item.incoming.scope.instanceID == fromID then
      item.incoming.scope.instanceID, item.instanceID = toID, toID
      if item.status ~= "invalid" then
        local existing = find(item.records or {}, item.incoming, item.kind)
        local existingClean = existing and sanitizeMessage(existing)
        item.existing = existing
        local existing = existingClean
        item.changes = existing and changes(item.incoming, existing, item.kind) or {}
        item.status = existing and (#item.changes == 0 and "unchanged" or "update") or "new"
        item.actions, item.action = actions(item.status)
        item.reason = nil
      end
      count = count + 1
    end
  end
  return count
end

local function allowed(item)
  for _, action in ipairs(item.actions or {}) do if action == item.action then return true end end
  return false
end

local function group(message)
  if message.scope.kind == "instance" then return "instance:" .. tostring(message.scope.instanceID) end
  return "group:" .. tostring(message.scope.group or "global")
end

-- Creates the groups that enabled items still reference, in encounter
-- order; returns placeholder -> new group id, or nil and an error.
local function applyGroups(plan, groups, createID)
  local groupIDs = {}
  local referenced = {}
  for _, item in ipairs(plan.items or {}) do
    local scope = item.incoming and item.incoming.scope
    if item.action ~= "skip" and scope and plan.groupCreates and plan.groupCreates[scope.group] then referenced[scope.group] = true end
  end
  for _, placeholder in ipairs(plan.groupCreateOrder or {}) do
    local incoming = plan.groupCreates[placeholder]
    if referenced[placeholder] then
      local id = createID("group")
      local uid = incoming.uid
      if not id then return nil, "could not create group identity" end
      groupIDs[placeholder] = id
      groups[#groups + 1] = { id = id, uid = uid, name = incoming.name, contentTypes = copy(incoming.contentTypes),
        manual = incoming.manual, order = #groups }
    end
  end
  return groupIDs
end

-- Applies imported alert settings and styles into result.alerts; returns
-- true, or nil and an error.
local function applyAlerts(plan, context, result, createUID)
  local includesAlerts = false
  for _, item in ipairs(plan.items or {}) do
    if item.kind == "alert-style" or item.kind == "alert-settings" then
      includesAlerts = true
      break
    end
  end
  local alerts, styleMap
  if includesAlerts then
    alerts = Alerts.normalize(copy(type(context.alerts) == "table" and context.alerts or {}))
    styleMap = {}
    local usedStyleUIDs = {}
    for _, style in ipairs(alerts.styles) do
      usedStyleUIDs[style.uid] = true
    end
    local function uniqueStyleUID(value)
      if value and not usedStyleUIDs[value] then
        usedStyleUIDs[value] = true
        return value
      end
      for _ = 1, 100 do
        value = createUID()
        if value and not usedStyleUIDs[value] then
          usedStyleUIDs[value] = true
          return value
        end
      end
    end
    for _, item in ipairs(plan.items or {}) do
      if item.kind == "alert-style" then
        local incoming, errorMessage = sanitizeAlertStyle(item.incoming)
        if not incoming then return nil, errorMessage end
        local target = item.existing and item.existing.uid
        local action = item.action
        -- The layout, and with it the styles in use, may have changed since
        -- the preview: a style that is no longer there is added.
        if action == "update" and not Alerts.styleByUID(alerts, target) then action = "import" end
        if action == "update" then
          for index, style in ipairs(alerts.styles) do
            if style.uid == target then
              incoming.point = style.point
              incoming.x = style.x
              incoming.y = style.y
              incoming.width = style.width
              incoming.height = style.height
              incoming.growDirection = style.growDirection
              alerts.styles[index] = incoming
              break
            end
          end
          styleMap[incoming.uid] = target
          result.updated = result.updated + 1
        elseif action == "import" or action == "copy" then
          local sourceUID = incoming.uid
          incoming.uid = uniqueStyleUID(action == "copy" and nil or incoming.uid)
          if not incoming.uid then return nil, "could not create alert style identity" end
          if #alerts.styles >= 50 then return nil, "too many alert styles (maximum 50)" end
          alerts.styles[#alerts.styles + 1] = incoming
          styleMap[sourceUID] = incoming.uid
          result.added = result.added + 1
          if action == "copy" then result.copied = result.copied + 1 end
        elseif action == "skip" then
          styleMap[incoming.uid] = target or incoming.uid
        end
      end
    end
    for _, item in ipairs(plan.items or {}) do
      if item.kind == "alert-settings" and item.action == "import" then
        local incoming, errorMessage = sanitizeAlertSettings(item.incoming)
        if not incoming then return nil, errorMessage end
        for _, kind in ipairs(ALERT_CONTENT_TYPES) do
          incoming.content[kind].style = styleMap[incoming.content[kind].style] or incoming.content[kind].style
        end
        incoming.soloStyle = styleMap[incoming.soloStyle] or incoming.soloStyle
        incoming.styles = alerts.styles
        alerts = Alerts.normalize(incoming)
        result.updated = result.updated + 1
      end
    end
    result.alerts = alerts
  end
  return true
end

function Transfer.apply(plan, context, newID, newUID)
  if type(plan) ~= "table" or type(context) ~= "table" or type(context.messages) ~= "table" or type(context.layouts) ~= "table" or type(newID) ~= "function" or type(newUID) ~= "function" then return nil, "invalid apply arguments" end
  for _, item in ipairs(plan.items or {}) do
    if not allowed(item) then return nil, "invalid import action" end
    if item.action == "update" and item.kind ~= "alert-style"
      and (type(item.existing) ~= "table" or item.existing.id == nil) then
      return nil, "missing existing record"
    end
  end
  local messages, layouts, groups = copy(context.messages), copy(context.layouts), copy(context.groups or {})
  local result = { messages = messages, layouts = layouts, groups = groups, added = 0, updated = 0, copied = 0, layoutID = nil }
  local after = {}
  for _, message in pairs(messages) do if type(message) == "table" and type(message.scope) == "table" then after[group(message)] = math.max(after[group(message)] or 0, (message.order or -1) + 1) end end
  local function createID(kind) local ok, value = pcall(newID, kind); return ok and value or nil end
  local function createUID() local ok, value = pcall(newUID); return ok and validUID(value) and value or nil end
  local groupIDs, groupError = applyGroups(plan, groups, createID)
  if not groupIDs then return nil, groupError end
  local usedUIDs = {}
  for _, records in ipairs({ messages, layouts }) do for _, record in pairs(records) do if type(record) == "table" and record.uid then usedUIDs[record.uid] = true end end end
  local function uniqueUID(value)
    if value and not usedUIDs[value] then usedUIDs[value] = true; return value end
    for _ = 1, 100 do
      value = createUID()
      if value and not usedUIDs[value] then usedUIDs[value] = true; return value end
    end
  end
  local alertsOK, alertError = applyAlerts(plan, context, result, createUID)
  if not alertsOK then return nil, alertError end
  for _, item in ipairs(plan.items or {}) do if item.action ~= "skip" then
    local incoming, errorMessage
    if item.kind == "alert-style" or item.kind == "alert-settings" then
      incoming = nil
    elseif item.kind == "layout" then
      incoming, errorMessage = sanitizeLayout(item.incoming, context.settingsTemplate)
    else
      incoming, errorMessage = sanitizeMessage(item.incoming)
    end
    if item.kind == "alert-style" or item.kind == "alert-settings" then
      -- Alert data is applied above so style references can be remapped together.
    elseif not incoming then return nil, errorMessage
    elseif item.kind == "layout" then
      if item.action == "update" then
        incoming.id, incoming.uid = item.existing.id, item.existing.uid
        -- The layout keeps its own alert settings; imports never carry any.
        local before = layouts[incoming.id] or {}
        incoming.alerts, incoming.ownAlerts = before.alerts, before.ownAlerts
        layouts[incoming.id] = incoming; result.updated = result.updated + 1
      else
        incoming.id = createID("layout"); incoming.uid = uniqueUID(item.action == "copy" and nil or incoming.uid)
        if not incoming.id or not incoming.uid then return nil, "could not create layout identity" end
        layouts[incoming.id] = incoming; result.added = result.added + 1; if item.action == "copy" then result.copied = result.copied + 1 end
      end
      result.layoutID = incoming.id
    elseif item.action == "update" then
      -- An update keeps the callout's local identity, on/off state and place in its list.
      if incoming.scope.group and groupIDs[incoming.scope.group] then incoming.scope.group = groupIDs[incoming.scope.group] end
      incoming.id, incoming.uid, incoming.enabled = item.existing.id, item.existing.uid, item.existing.enabled
      if group(incoming) == group(item.existing) then
        incoming.order = item.existing.order
      else
        incoming.order = after[group(incoming)] or 0; after[group(incoming)] = incoming.order + 1
      end
      messages[incoming.id] = incoming; result.updated = result.updated + 1
    else
      if incoming.scope.group and groupIDs[incoming.scope.group] then incoming.scope.group = groupIDs[incoming.scope.group] end
      incoming.id = createID("message"); incoming.uid = uniqueUID(item.action == "copy" and nil or incoming.uid)
      if not incoming.id or not incoming.uid then return nil, "could not create message identity" end
      incoming.order = after[group(incoming)] or 0; after[group(incoming)] = incoming.order + 1
      messages[incoming.id] = incoming; result.added = result.added + 1; if item.action == "copy" then result.copied = result.copied + 1 end
    end
  end end
  return result
end

if type(addon) == "table" then addon.Core.ImportExport = Transfer end
return Transfer
