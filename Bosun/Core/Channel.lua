local _, addon = ...
local Channel = {}

-- Context values are supplied by the WoW-facing layer; no APIs are read here.
function Channel.decide(context)
  context = context or {}
  if not context.inGroup then return nil, "no group channel" end
  if context.instanceGroup then return "INSTANCE_CHAT" end
  if context.raid then return "RAID" end
  return "PARTY"
end

if type(addon) == "table" then addon.Core.Channel = Channel end
return Channel
