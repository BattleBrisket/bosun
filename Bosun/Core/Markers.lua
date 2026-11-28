local _, addon = ...
-- Raid target tags ({skull}, {rt8}, ...) rendered as icons, the way chat
-- shows them. In game the client's own ICON_TAG_LIST (chat frame constants)
-- is used too, so every tag chat renders, including localized ones, renders
-- here. The editor always inserts the full English name.
local Markers = {
  NAMES = { "star", "circle", "diamond", "triangle", "moon", "square", "cross", "skull" },
}

local byTag = {}
for index, name in ipairs(Markers.NAMES) do
  byTag[name] = index
  byTag["rt" .. index] = index
end

function Markers.icon(tag)
  tag = tostring(tag):lower()
  local clientTags = rawget(_G, "ICON_TAG_LIST")
  return byTag[tag] or (type(clientTags) == "table" and clientTags[tag]) or nil
end

function Markers.render(text, size)
  return (tostring(text or ""):gsub("{([^{}]+)}", function(tag)
    local icon = Markers.icon(tag)
    if not icon then return "{" .. tag .. "}" end
    return "|TInterface\\TargetingFrame\\UI-RaidTargetingIcon_" .. icon .. ":" .. (size or 14) .. "|t"
  end))
end

if type(addon) == "table" then addon.Core.Markers = Markers end
return Markers
