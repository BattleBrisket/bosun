local _, addon = ...
local Normalize = {
  MAX_LINES = 5,
  MAX_LINE_BYTES = 255,
  MAX_BODY_BYTES = 1023,
  MAX_MACROTEXT_BYTES = 255,
  -- INSTANCE_CHAT is the longest route we create, so this is a conservative
  -- validation prefix for every secure macro button.
  SECURE_PREFIX = "/instance_chat ",
}

local prefixes = { party = true, p = true, instance_chat = true, i = true, raid = true, r = true, yell = true, y = true }

local function trim(value)
  local first = value:find("%S")
  if not first then return "" end
  return value:sub(first, value:match(".*()%S"))
end

-- Blank lines at the start or end of a callout are sent as spacer lines.
-- Chat drops a line that is only a normal space, but a no-break space is
-- sent and shows as an empty line (verified live on 12.1.0: a zero-width
-- space shows as a box glyph instead). Blank lines in the middle are dropped.
Normalize.SPACER = "\194\160"

-- Spell links are stored as {spell:ID} and turned into real chat links only
-- when sending (by the WoW layer, which passes `expand` to macrotext). Limits
-- apply to the stored text: a link counts as its token, not its full length.
Normalize.SPELL_TOKEN = "{spell:(%d+)}"
Normalize.MAX_SPELL_ID_DIGITS = 9

-- A button icon is a texture file ID or a plain texture path; anything else
-- (e.g. escape sequences smuggled in through an import) is rejected.
function Normalize.validIcon(value)
  if value == nil or value == "" then return true end
  if type(value) == "number" then return value > 0 and value < 2^31 end
  if type(value) ~= "string" or #value > 200 then return false end
  return value:match("^[%w_\\/%.%- ]+$") ~= nil
end

function Normalize.body(value, limits)
  limits = limits or Normalize
  if type(value) ~= "string" then return nil, "body must be text" end
  if #value > (limits.MAX_BODY_BYTES or Normalize.MAX_BODY_BYTES) * 2 then return nil, "callout is too long" end
  value = value:gsub("\r\n?", "\n")
  local raw = {}
  for rawLine in (value .. "\n"):gmatch("(.-)\n") do
    local line = trim(rawLine)
    local command, rest = line:match("^/([%a_]+)%s*(.*)$")
    if command and prefixes[command:lower()] then line = trim(rest) end
    raw[#raw + 1] = line
  end
  local first, last
  for index, line in ipairs(raw) do
    if line ~= "" then first = first or index; last = index end
  end
  if not first then return nil, "body has no output lines" end

  local lines, stored = {}, {}
  for index, line in ipairs(raw) do
    local edge = index < first or index > last
    if line ~= "" then
      if line:find("[%z\1-\31\127]") then return nil, "control characters are not allowed in callouts" end
      if line:sub(1, 1) == "/" then return nil, "slash commands are not allowed in callouts" end
      -- Chat escape codes (|c, |H, |T ...) are not typed text; links come
      -- from {spell:ID} tokens. A doubled "||" is a literal bar.
      if line:gsub("||", ""):find("|", 1, true) then return nil, "escape codes are not allowed in callouts" end
      if #line > (limits.MAX_LINE_BYTES or Normalize.MAX_LINE_BYTES) then return nil, "a line is too long" end
      lines[#lines + 1] = line
      stored[#stored + 1] = line
    elseif edge then
      lines[#lines + 1] = Normalize.SPACER
      stored[#stored + 1] = ""
    end
  end
  if #lines > (limits.MAX_LINES or Normalize.MAX_LINES) then return nil, "too many output lines" end
  local normalized = table.concat(stored, "\n")
  if #normalized > (limits.MAX_BODY_BYTES or Normalize.MAX_BODY_BYTES) then return nil, "callout is too long" end
  local prefix = limits.SECURE_PREFIX or Normalize.SECURE_PREFIX
  local commands = {}
  for _, line in ipairs(lines) do commands[#commands + 1] = prefix .. line end
  local macrotext = table.concat(commands, "\n")
  if #macrotext > (limits.MAX_MACROTEXT_BYTES or Normalize.MAX_MACROTEXT_BYTES) then
    return nil, "callout exceeds the 255-character secure macro limit"
  end
  return { body = normalized, lines = lines, lineCount = #lines, macrotext = macrotext }
end

function Normalize.isSpacer(line) return line == Normalize.SPACER end

-- Secure macro text sending a stored body with one chat command ("/p", "/s", ...).
function Normalize.macrotext(body, command, expand)
  local normalized = Normalize.body(body)
  if not normalized then return nil end
  local commands = {}
  for _, line in ipairs(normalized.lines) do commands[#commands + 1] = command .. " " .. (expand and expand(line) or line) end
  return table.concat(commands, "\n")
end

if type(addon) == "table" then addon.Core.Normalize = Normalize end
return Normalize
