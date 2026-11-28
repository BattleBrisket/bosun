local _, addon = ...
local Usage = {}

function Usage.ensure(character)
  character.usage = character.usage or { entries = {}, runKey = nil }
  return character.usage
end
function Usage.mark(character, messageID, at, status)
  local state = Usage.ensure(character)
  state.entries[messageID] = { attemptedAt = at, status = status or "attempted" }
end
function Usage.resetForRun(character, runKey)
  local state = Usage.ensure(character)
  if state.runKey ~= runKey then state.entries, state.runKey = {}, runKey; return true end
  return false
end
function Usage.reset(character) local state = Usage.ensure(character); state.entries = {}; state.runKey = nil end

if type(addon) == "table" then addon.Core.UsageState = Usage end
return Usage
