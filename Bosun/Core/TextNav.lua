local _, addon = ...

local TextNav = {}

local function boundaries(text)
  local result = { 0 }
  for index = 2, #text do
    local byte = text:byte(index)
    if byte < 0x80 or byte >= 0xC0 then result[#result + 1] = index - 1 end
  end
  if result[#result] ~= #text then result[#result + 1] = #text end
  return result
end

local function logicalBounds(text, cursor)
  cursor = math.max(0, math.min(tonumber(cursor) or 0, #text))
  local before = text:sub(1, cursor)
  local newline = before:match(".*()\n")
  local start = newline or 0
  local nextNewline = text:find("\n", cursor + 1, true)
  return start, (nextNewline and nextNewline - 1 or #text), cursor
end

local function linePoints(text, lineStart, lineEnd)
  return boundaries(text:sub(lineStart + 1, lineEnd))
end

-- Find the current visual row directly from the edit box's caret offsets.
-- rowOf must be monotonic within a logical line and return nil when unavailable.
function TextNav.rowBoundsByProbe(text, cursor, rowOf)
  text = tostring(text or "")
  if type(rowOf) ~= "function" then return nil end
  local lineStart, lineEnd, position = logicalBounds(text, cursor)
  local points = linePoints(text, lineStart, lineEnd)
  local offset = position - lineStart
  local cursorIndex = 1
  for index, point in ipairs(points) do
    if point > offset then break end
    cursorIndex = index
  end

  local rows = {}
  local function rowAt(index)
    local point = points[index]
    local row = rows[point]
    if row == nil then
      row = rowOf(lineStart + point)
      if row == nil then return nil end
      rows[point] = row
    end
    return row
  end
  local current = rowAt(cursorIndex)
  local first, last = rowAt(1), rowAt(#points)
  if current == nil or first == nil or last == nil then return nil end
  if first == last then return lineStart, lineEnd end
  local ascending = first < last
  local function before(row) return ascending and row < current or not ascending and row > current end
  local function after(row) return ascending and row > current or not ascending and row < current end

  local low, high, startIndex = 1, cursorIndex, nil
  while low <= high do
    local middle = math.floor((low + high) / 2)
    local row = rowAt(middle)
    if row == nil then return nil end
    if before(row) then low = middle + 1 else startIndex, high = middle, middle - 1 end
  end
  if not startIndex or rowAt(startIndex) ~= current then return nil end

  low, high = cursorIndex, #points
  local endIndex = cursorIndex
  while low <= high do
    local middle = math.floor((low + high) / 2)
    local row = rowAt(middle)
    if row == nil then return nil end
    if after(row) then high = middle - 1 else endIndex, low = middle, middle + 1 end
  end
  if rowAt(endIndex) ~= current then return nil end
  return lineStart + points[startIndex], lineStart + points[endIndex]
end

function TextNav.visualLineBounds(text, cursor, countLines)
  text = tostring(text or "")
  local lineStart, lineEnd, position = logicalBounds(text, cursor)
  if type(countLines) ~= "function" or lineStart == lineEnd then return lineStart, lineEnd end

  local line = text:sub(lineStart + 1, lineEnd)
  local points = linePoints(text, lineStart, lineEnd)
  local function lineCount(offset)
    if offset == 0 then return 1 end
    local ok, count = pcall(countLines, line:sub(1, offset))
    if not ok or type(count) ~= "number" or count < 1 then return nil end
    return count
  end
  local total = lineCount(#line)
  -- The caret is drawn before the next character, so it is on that character's
  -- row; the prefix up to the caret alone ends in the hanging space at a wrap
  -- and would still count as the row above.
  local offset, nextPoint = position - lineStart, nil
  for _, point in ipairs(points) do
    if point > offset then nextPoint = point; break end
  end
  local current = lineCount(nextPoint or offset)
  if not total or not current then return lineStart, lineEnd end

  local function rowStart(row)
    if row <= 1 then return 0 end
    local low, high, first = 1, #points, nil
    while low <= high do
      local middle = math.floor((low + high) / 2)
      local point = points[middle]
      local count = lineCount(point)
      if not count then return nil end
      if count >= row then first, high = middle, middle - 1 else low = middle + 1 end
    end
    if not first or first == 1 then return 0 end
    local index, answer = first - 1, points[first - 1]
    if line:byte(answer + 1) == 32 then
      while line:byte(answer + 1) == 32 do answer = answer + 1 end
      return answer
    end
    local candidate = answer
    while index > 1 and line:byte(points[index]) ~= 32 do index, answer = index - 1, points[index - 1] end
    return index > 1 and answer or candidate
  end

  local start = rowStart(current)
  if not start then return lineStart, lineEnd end
  local ending
  if current >= total then
    ending = #line
  else
    ending = rowStart(current + 1)
    if not ending then return lineStart, lineEnd end
    while ending > 0 and line:byte(ending) == 32 do ending = ending - 1 end
  end
  return lineStart + start, lineStart + ending
end

if type(addon) == "table" then addon.Core.TextNav = TextNav end
return TextNav
