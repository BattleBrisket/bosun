local _, addon = ...
local Alerts = {}
local Channel = type(addon) == "table" and addon.Core and addon.Core.Channel or require("Bosun.Core.Channel")
local Schema = type(addon) == "table" and addon.Core and addon.Core.Schema or require("Bosun.Core.Schema")

local CONTENT_TYPES = { "dungeon", "raid", "delve", "scenario", "battleground", "arena", "world" }
local OUTLINES = { [""] = true, OUTLINE = true, THICKOUTLINE = true, MONOCHROME = true, ["MONOCHROME,OUTLINE"] = true }
local TEXT_ALIGNS = { LEFT = true, CENTER = true }
local ENTRY_ANIMATIONS = { slide = true, grow = true, fade = true, none = true }
local GROW_DIRECTIONS = { down = true, up = true }
local POINTS = {
  CENTER = true,
  TOP = true,
  BOTTOM = true,
  LEFT = true,
  RIGHT = true,
  TOPLEFT = true,
  TOPRIGHT = true,
  BOTTOMLEFT = true,
  BOTTOMRIGHT = true,
}
local SOUNDS = {
  ["bosun:chime"] = true,
  ["bosun:bell"] = true,
  ["bosun:ping"] = true,
  ["kit:RAID_WARNING"] = true,
  ["kit:READY_CHECK"] = true,
  ["kit:TELL_MESSAGE"] = true,
}
local STYLE_FIELDS = {
  "font", "fontSize", "fontOutline", "textColorMode", "fontColor", "ownColorEnabled", "ownColor", "showSender", "senderDisplay", "nameWidth",
  "duration", "fade", "maxAlerts", "flash", "flashColor", "flashTime", "point", "x", "y", "centerX", "centerY", "width", "height",
  "textAlign", "entryAnimation", "growDirection", "soundEnabled", "sound", "soundOwn",
}

local function number(value, default, minimum, maximum)
  value = tonumber(value)
  if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
    value = default
  end
  return math.max(minimum, math.min(maximum, value))
end

-- A style name: no control codes or pipes, at most 40 whole characters.
function Alerts.truncateName(value)
  value = type(value) == "string" and value:gsub("[%c|]", "") or ""
  return (Schema.cutCharacters(value, 40))
end

local function color(value, default)
  local result = type(value) == "table" and value or {}
  for index = 1, 4 do
    result[index] = number(type(value) == "table" and value[index], default[index], 0, 1)
  end
  return result
end

local validUID = Schema.validUID

local function validSound(value)
  return SOUNDS[value] == true or (type(value) == "string" and value:match("^lsm:[^|%c]+$") ~= nil and #value <= 68)
end

function Alerts.normalizeStyle(value)
  value = type(value) == "table" and value or {}
  local legacyGrowDirection = value.growDirection == nil
  value.uid = validUID(value.uid) and value.uid or Schema.newUID()
  value.name = Alerts.truncateName(value.name)
  if value.name == "" then
    value.name = "Style"
  end
  value.font = type(value.font) == "string" and value.font ~= "" and value.font or nil
  value.fontSize = math.floor(number(value.fontSize, 16, 8, 40))
  value.fontOutline = OUTLINES[value.fontOutline] and value.fontOutline or "OUTLINE"
  local textColorModes = { single = true, teammate = true }
  value.textColorMode = textColorModes[value.textColorMode] and value.textColorMode or "chat"
  value.fontColor = color(value.fontColor, { 1, 1, 1, 1 })
  -- Whether this style shows my own messages, and in my color.
  value.showOwn = value.showOwn ~= false
  value.ownColorEnabled = value.ownColorEnabled ~= false
  value.ownColor = color(value.ownColor, { .55, .8, 1, 1 })
  -- Left of the message: the sender's name, their role icon, or nothing.
  -- showSender is kept in step for styles shared with older versions.
  local senderDisplays = { name = true, role = true, none = true }
  if not senderDisplays[value.senderDisplay] then
    value.senderDisplay = value.showSender == false and "none" or "name"
  end
  value.showSender = value.senderDisplay ~= "none"
  value.nameWidth = math.floor(number(value.nameWidth, 90, 40, 300))
  value.duration = number(value.duration, 6, 1, 10)
  value.fade = number(value.fade, 1.5, 0, 5)
  value.maxAlerts = math.floor(number(value.maxAlerts, 4, 1, 10))
  value.flash = value.flash == true
  value.flashColor = color(value.flashColor, { 1, .82, 0, .35 })
  value.flashTime = number(value.flashTime, .4, .1, 3)
  value.point = POINTS[value.point] and value.point or "CENTER"
  value.x = number(value.x, 0, -4000, 4000)
  value.y = number(value.y, 0, -4000, 4000)
  value.centerX = value.centerX == true
  value.centerY = value.centerY == true
  value.width = math.floor(number(value.width, 400, 150, 1200))
  value.height = math.floor(number(value.height, 120, 40, 800))
  value.textAlign = TEXT_ALIGNS[value.textAlign] and value.textAlign or "LEFT"
  value.entryAnimation = ENTRY_ANIMATIONS[value.entryAnimation] and value.entryAnimation or "slide"
  value.growDirection = GROW_DIRECTIONS[value.growDirection] and value.growDirection or "down"
  if legacyGrowDirection then
    value._legacyGrowDirection = true
  end
  value.soundEnabled = value.soundEnabled == true
  value.sound = validSound(value.sound) and value.sound or "bosun:chime"
  value.soundOwn = value.soundOwn == true
  return value
end

-- The styles a new install starts with. Ordinary styles: they can be
-- renamed, edited and deleted. No font is stored (the game default), since a
-- chosen font file may not exist on another install. Positions suit a
-- standard 768-unit-high UI.
function Alerts.defaultStyles()
  local function common(style)
    style.fontSize, style.fontOutline = 30, "THICKOUTLINE"
    style.textColorMode, style.ownColorEnabled = "chat", true
    style.senderDisplay, style.nameWidth = "role", 90
    style.duration, style.fade, style.maxAlerts = 5, .5, 5
    style.entryAnimation, style.point, style.width = "slide", "BOTTOM", 650
    style.soundEnabled, style.sound, style.soundOwn = true, "bosun:ping", false
    return Alerts.normalizeStyle(style)
  end
  -- Big centred calls near the top of the screen, newest at the top.
  local crowsNest = common({ name = "Crow's Nest", textAlign = "CENTER", growDirection = "down",
    centerX = true, x = 0, y = 700 })
  -- A running feed on the left, growing up like chat.
  local shipsLog = common({ name = "Ship's Log", textAlign = "LEFT", growDirection = "up",
    x = -350, y = 500 })
  return { crowsNest, shipsLog }
end

function Alerts.validSound(value)
  return validSound(value)
end

function Alerts.validPoint(value)
  return POINTS[value] == true
end

function Alerts.styleByUID(settings, uid)
  if type(settings) ~= "table" or type(settings.styles) ~= "table" then return nil end
  for _, style in ipairs(settings.styles) do
    if type(style) == "table" and style.uid == uid then return style end
  end
end

function Alerts.styleFor(settings, info)
  if type(settings) ~= "table" or type(settings.styles) ~= "table" then return nil end
  local first = settings.styles[1]
  if not first then return nil end
  info = type(info) == "table" and info or {}
  local kind = settings.content and settings.content[info.contentType] and info.contentType or "world"
  local uid
  if kind == "world" and info.inGroup ~= true then
    uid = settings.soloStyle
  else
    uid = settings.content[kind].style
  end
  return Alerts.styleByUID(settings, uid) or first
end

-- Kept separate from layout settings: alert preferences are shared or a
-- layout's own copy (Layouts.alertsOwner), and never imported with a layout.
function Alerts.normalize(value)
  value = type(value) == "table" and value or {}
  value.enabled = value.enabled == true
  value.content = type(value.content) == "table" and value.content or {}
  for _, kind in ipairs(CONTENT_TYPES) do
    local item = type(value.content[kind]) == "table" and value.content[kind] or {}
    item.enabled, item.sayYell, item.whispers = item.enabled == true, item.sayYell == true, item.whispers == true
    item.general = nil
    value.content[kind] = item
  end
  value.soloWorld = value.soloWorld == true
  value.soloWorldWhispers = value.soloWorldWhispers == true
  value.soloWorldGeneral = nil
  -- "Show my own messages" used to be account-wide; each style now has its
  -- own. An old choice carries over to every style that has none yet.
  local legacyShowOwn = value.showOwn
  value.showOwn = nil
  if type(legacyShowOwn) == "boolean" and type(value.styles) == "table" then
    for _, style in ipairs(value.styles) do
      if type(style) == "table" and style.showOwn == nil then style.showOwn = legacyShowOwn end
    end
  end
  if type(value.styles) ~= "table" or #value.styles == 0 then
    local legacy = false
    for _, key in ipairs(STYLE_FIELDS) do legacy = legacy or value[key] ~= nil end
    if legacy then
      -- Settings from before styles existed become one style.
      local style = { name = "Default" }
      for _, key in ipairs(STYLE_FIELDS) do style[key] = value[key] end
      value.styles = { Alerts.normalizeStyle(style) }
    else
      -- A new install: Crow's Nest everywhere, Ship's Log for raids.
      value.styles = Alerts.defaultStyles()
      value.content.raid.style = value.styles[2].uid
    end
  else
    local styles = value.styles
    local seen = {}
    local write = 1
    for read = 1, #styles do
      if type(styles[read]) == "table" then
        local style = Alerts.normalizeStyle(styles[read])
        if not seen[style.uid] and write <= 50 then
          seen[style.uid] = true
          styles[write] = style
          write = write + 1
        end
      end
    end
    for index = write, #styles do styles[index] = nil end
    if not styles[1] then styles[1] = Alerts.normalizeStyle({ name = "Default" }) end
  end
  for _, key in ipairs(STYLE_FIELDS) do value[key] = nil end
  local first = value.styles[1]
  for _, kind in ipairs(CONTENT_TYPES) do
    local item = value.content[kind]
    item.style = Alerts.styleByUID(value, item.style) and item.style or first.uid
  end
  value.soloStyle = Alerts.styleByUID(value, value.soloStyle) and value.soloStyle or first.uid
  return value
end

function Alerts.chatType(event)
  return type(event) == "string" and event:match("^CHAT_MSG_(.+)$") or nil
end

local FAMILIES = {
  PARTY = { CHAT_MSG_PARTY = true, CHAT_MSG_PARTY_LEADER = true },
  RAID = { CHAT_MSG_RAID = true, CHAT_MSG_RAID_LEADER = true, CHAT_MSG_RAID_WARNING = true },
  INSTANCE_CHAT = { CHAT_MSG_INSTANCE_CHAT = true, CHAT_MSG_INSTANCE_CHAT_LEADER = true },
}

local WHISPERS = {
  CHAT_MSG_WHISPER = true,
  CHAT_MSG_WHISPER_INFORM = true,
  CHAT_MSG_BN_WHISPER = true,
  CHAT_MSG_BN_WHISPER_INFORM = true,
}

function Alerts.shouldShow(event, info, settings)
  settings = Alerts.normalize(settings)
  return Alerts.shouldShowNormalized(event, info, settings)
end

-- Runtime settings are normalized when they are loaded.  Keeping this path
-- separate avoids rebuilding color tables for every chat event.
function Alerts.shouldShowNormalized(event, info, settings)
  info = type(info) == "table" and info or {}
  if not settings.enabled then return false end
  if info.own == true then
    local style = Alerts.styleFor(settings, info)
    if not (style and style.showOwn) then return false end
  end
  local kind = info.contentType
  if kind == nil or not settings.content[kind] then kind = "world" end
  local context = { inGroup = info.inGroup == true, instanceGroup = info.instanceGroup == true, raid = info.raid == true }
  local channel = Channel.decide(context)
  if channel and FAMILIES[channel][event] then return settings.content[kind].enabled end
  if WHISPERS[event] then
    if context.inGroup then return settings.content[kind].enabled and settings.content[kind].whispers end
    return settings.soloWorldWhispers and kind == "world"
  end
  if event == "CHAT_MSG_SAY" or event == "CHAT_MSG_YELL" then
    if context.inGroup then return settings.content[kind].enabled and settings.content[kind].sayYell end
    return settings.soloWorld and kind == "world"
  end
  return false
end

if type(addon) == "table" then addon.Core.Alerts = Alerts end
return Alerts
