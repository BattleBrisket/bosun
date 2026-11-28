local _, addon = ...
local Normalize = (type(addon) == "table" and addon.Core.Normalize) or require("Bosun.Core.Normalize")
local Schema = (type(addon) == "table" and addon.Core.Schema) or require("Bosun.Core.Schema")
local Store = {}
Store.__index = Store

local function clone(value)
  if type(value) ~= "table" then return value end
  local result = {}; for k, v in pairs(value) do result[k] = clone(v) end; return result
end

function Store.new(messages, nextID)
  return setmetatable({ messages = messages or {}, nextID = nextID or function() return string.format("msg-%d", os.time()) end }, Store)
end

-- Separators are list entries with no text: a line between callouts.
local function validScope(scope)
  if not scope or (scope.kind ~= "global" and scope.kind ~= "instance") then return nil, "scope is required" end
  if scope.kind == "instance" and scope.instanceID == nil then return nil, "instance is required" end
  if scope.kind == "instance" then
    local _, err = Schema.cleanBosses(scope.bosses); if err then return nil, err end
  end
  return true
end

-- Only instance callouts name bosses; an empty list means the whole instance.
local function cleanScope(clean)
  if clean.scope.kind == "instance" then clean.scope.bosses = Schema.cleanBosses(clean.scope.bosses) else clean.scope.bosses = nil end
  return clean
end

function Store:validate(message)
  if type(message) == "table" and message.kind == "separator" then
    local ok, err = validScope(message.scope); if not ok then return nil, err end
    local clean = clone(message)
    clean.label, clean.body, clean.enabled, clean.filters, clean.icon = "Separator", "", true, {}, nil
    clean.scope.bosses = nil
    return clean
  end
  if type(message) ~= "table" or type(message.label) ~= "string" or message.label == "" then return nil, "label is required" end
  if message.label:find("[%z\1-\31\127]") then return nil, "control characters are not allowed in labels" end
  if message.label:gsub("||", ""):find("|", 1, true) then return nil, "escape codes are not allowed in labels" end
  local body, err = Normalize.body(message.body or "")
  if not body then return nil, err end
  local ok, scopeErr = validScope(message.scope); if not ok then return nil, scopeErr end
  if not Normalize.validIcon(message.icon) then return nil, "icon must be an icon ID or texture path" end
  local clean = clone(message); clean.body = body.body; clean.enabled = clean.enabled ~= false; clean.filters = clean.filters or {}; return cleanScope(clean)
end

function Store:create(message)
  local clean, err = self:validate(message); if not clean then return nil, err end
  clean.id = clean.id or self.nextID()
  clean.uid = clean.uid or Schema.newUID()
  if self.messages[clean.id] then return nil, "message id already exists" end
  self.messages[clean.id] = clean; return clone(clean)
end

function Store:get(id) return self.messages[id] and clone(self.messages[id]) end
function Store:update(id, changes)
  if not self.messages[id] then return nil, "message not found" end
  local merged = clone(self.messages[id]); for k, v in pairs(changes) do merged[k] = clone(v) end; merged.id = id; merged.uid = self.messages[id].uid
  local clean, err = self:validate(merged); if not clean then return nil, err end; self.messages[id] = clean; return clone(clean)
end
function Store:delete(id) if not self.messages[id] then return false end; self.messages[id] = nil; return true end
function Store:list() local result = {}; for _, v in pairs(self.messages) do result[#result + 1] = clone(v) end; return result end

if type(addon) == "table" then addon.Core.MessageStore = Store end
return Store
