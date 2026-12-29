-- Callout editor.
local addonName, addon = ...
local Core = addon.Core
local Catalog = addon.Catalog
local TextNav = Core.TextNav
local Transfer = Core.ImportExport
-- WoW's Lua 5.1 has only the global unpack.
local unpackValues = table.unpack or unpack

local Editor = {
    collapsedGroups = {},  -- list group key -> true when collapsed
    filter = "all",      -- list filter: "all", "group:<id>", "category:<key>", or a catalog instance ID
    mode = "empty",      -- "empty" (nothing selected), "new", "edit", "separator", "group", or a full page
    selectedID = nil,
    pageGroupID = nil,   -- the group whose page is shown in "group" mode
    pageSelection = {},  -- callouts ticked in that page's list, by ID
    dirty = false,
    form = nil,          -- working copy of the scope/filter state being edited
    exportSelection = {},
}
addon.Editor = Editor

local FRAME_WIDTH, FRAME_HEIGHT = 800, 680
local LIST_WIDTH = 244
local FORM_LEFT = 296
local FORM_WIDTH = 480
local SETTINGS_LEFT = 16
local SETTINGS_WIDTH = FRAME_WIDTH - 32
local SETTINGS_COLUMN = 255
local SETTINGS_THIRD_COLUMN = SETTINGS_COLUMN * 2
local MARKERS = {
    { token = "star", icon = 1 }, { token = "circle", icon = 2 }, { token = "diamond", icon = 3 }, { token = "triangle", icon = 4 },
    { token = "moon", icon = 5 }, { token = "square", icon = 6 }, { token = "cross", icon = 7 }, { token = "skull", icon = 8 },
}
local PVE_TYPES = addon.IsForever and { "dungeon", "world" } or { "dungeon", "raid", "delve", "scenario", "world" }
local ALL_TYPES = addon.IsForever and { "dungeon", "world", "battleground" } or { "dungeon", "raid", "delve", "scenario", "world", "battleground", "arena" }
local TYPE_LABELS = {
    dungeon = "Dungeon", raid = "Raid", delve = "Delve", scenario = "Scenario", world = "Open world",
    battleground = "Battleground", arena = "Arena",
}
local TYPE_PLACES = { -- in a sentence: "shows in ..."
    dungeon = "dungeons", raid = "raids", delve = "delves", scenario = "scenarios", world = "the open world",
    battleground = "battlegrounds", arena = "arenas",
}
local TYPE_PLACE = { -- and "you're in ..."
    dungeon = "a dungeon", raid = "a raid", delve = "a delve", scenario = "a scenario", world = "the open world",
    battleground = "a battleground", arena = "an arena",
}
-- Why a group or a callout isn't on the panel, by window:GroupReport's reasons.
local NOT_SHOWING = {
    ["group off"] = "the group is off.",
    ["no callouts"] = "it has no callouts.",
    ["all off"] = "all its callouts are off.",
    filters = "none of its callouts' filters match right now.",
    ["test filters"] = "none of its callouts' filters match in test mode.",
    waiting = "the panel updates after combat.",
    disabled = "it is off.",
    ["mythic+"] = "it hides in Mythic+.",
    ["raid boss"] = "it hides during raid boss fights.",
    class = "your class or spec doesn't match.",
    spec = "your class or spec doesn't match.",
    role = "your role doesn't match.",
    party = "your group doesn't match.",
}
local PANEL_HIDDEN = {
    ["hidden by hand"] = "you hid the panel. /bosun show brings it back.",
    ["not in a group"] = "the panel hides when you're not in a group.",
    ["not in an instance"] = "the panel hides when you're not in an instance.",
    role = "the panel hides for your role.",
    combat = "the panel hides in combat.",
    collapsed = "the panel is collapsed.",
}
local MAX_LABEL = 40
local ROLES = { { id = "TANK", label = "Tank" }, { id = "HEALER", label = "Healer" }, { id = "DAMAGER", label = "DPS" } }
local STRIPPED_PREFIXES = { p = true, party = true, i = true, instance_chat = true, r = true, raid = true, y = true, yell = true }
local ERROR_TEXT = {
    ["body has no output lines"] = "Enter the message to send.",
    ["too many output lines"] = "Use at most 5 lines.",
    ["a line is too long"] = "A line is longer than chat allows (255 characters).",
    ["callout is too long"] = "The message is too long.",
    ["callout exceeds the 255-character secure macro limit"] = "Too long to send with one click (255 characters including chat commands).",
    ["escape codes are not allowed in callouts"] = "Lines can't contain | codes (type || for a literal bar).",
    ["slash commands are not allowed in callouts"] = "Lines can't start with a slash command (only /p, /party, /y, /yell and similar are removed).",
}

-- Helpers ------------------------------------------------------------------

local function trim(text)
    text = text or ""
    local first = text:find("%S")
    if not first then return "" end
    return text:sub(first, text:match(".*()%S"))
end

local function toSet(list)
    local set = {}
    for _, value in ipairs(list or {}) do set[value] = true end
    return set
end

local function toList(set)
    local list = {}
    for value in pairs(set) do list[#list + 1] = value end
    table.sort(list, function(a, b) return tostring(a) < tostring(b) end)
    return list
end

-- Party filter entries are stored as class/spec, group, CC, dispel, or DPS entries.
local function partyKey(classID, specID, group, cc, state, dispel, dps)
    if group then return "group:" .. group end
    if cc then return "cc:" .. cc .. ":" .. (state or "selected") end
    if dispel then return "dispel:" .. dispel .. ":" .. (state or "any") end
    if dps then return "dps:" .. dps .. ":" .. (state or "any") end
    return tostring(classID) .. ":" .. (specID and tostring(specID) or "any")
end

local function entryKey(entry)
    if type(entry) ~= "table" then return nil end
    return partyKey(entry.classID, entry.specID, entry.group, entry.cc, entry.state, entry.dispel, entry.dps)
end

local function partyEntries(set)
    local entries = {}
    for key in pairs(set) do
        local group = key:match("^group:([%w_%-]+)$")
        local cc, state = key:match("^cc:([%w_%-]+):([%a]+)$")
        local dispel, dispelState = key:match("^dispel:([%w_%-]+):([%a]+)$")
        local dps, dpsState = key:match("^dps:([%a]+):([%a]+)$")
        local classID, specID = key:match("^(%d+):(%w+)$")
        if group then entries[#entries + 1] = { group = group }
        elseif cc and (state == "selected" or state == "unselected") then entries[#entries + 1] = { cc = cc, state = state }
        elseif dispel and (dispelState == "any" or dispelState == "none") then entries[#entries + 1] = { dispel = dispel, state = dispelState }
        elseif (dps == "caster" or dps == "melee") and (dpsState == "any" or dpsState == "only") then entries[#entries + 1] = { dps = dps, state = dpsState }
        elseif classID then entries[#entries + 1] = { classID = tonumber(classID), specID = tonumber(specID) } end
    end
    table.sort(entries, function(a, b)
        if a.group or b.group then
            if a.group and b.group then return a.group < b.group end
            return a.group ~= nil
        end
        if a.cc or b.cc then
            if a.cc and b.cc then
                local order = {}
                for index, item in ipairs(Core.Filters.CC) do order[item.id] = index end
                local ai, bi = order[a.cc] or math.huge, order[b.cc] or math.huge
                if ai ~= bi then return ai < bi end
                return (a.state == "selected" and 0 or 1) < (b.state == "selected" and 0 or 1)
            end
            return a.cc ~= nil
        end
        if a.dispel or b.dispel then
            if a.dispel and b.dispel then
                local order = {}
                for index, item in ipairs(Core.Filters.DISPELS) do order[item.id] = index end
                local ai, bi = order[a.dispel] or math.huge, order[b.dispel] or math.huge
                if ai ~= bi then return ai < bi end
                return (a.state == "any" and 0 or 1) < (b.state == "any" and 0 or 1)
            end
            return a.dispel ~= nil
        end
        if a.dps or b.dps then
            if a.dps and b.dps then
                if a.dps ~= b.dps then return a.dps == "caster" end
                return a.state == "any" and b.state ~= "any"
            end
            return a.dps ~= nil
        end
        if a.classID ~= b.classID then return a.classID < b.classID end
        return (a.specID or 0) < (b.specID or 0)
    end)
    return entries
end

local function instanceName(id)
    return Catalog.nameFor(id)
end

local function currentInstanceID()
    if addon.IsForever then
        if type(IsInInstance) ~= "function" then return nil end
        local ok, inside = pcall(IsInInstance)
        if not ok or addon.IsSecret(inside) or not inside then return nil end
        if type(GetInstanceInfo) ~= "function" then return nil end
        local name, instanceType, ignored, rawID
        ok, name, instanceType, ignored, ignored, ignored, ignored, ignored, rawID = pcall(GetInstanceInfo)
        if not ok then return nil end
        local mapID
        if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
            ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
            if not ok or addon.IsSecret(mapID) then mapID = nil end
        end
        local item = Catalog.classify(rawID, mapID, instanceType, name)
        return item and item.id and Catalog.get(item.id) and item.id or nil
    end
    if not IsInInstance() then return nil end
    local name, instanceType, _, _, _, _, _, rawInstanceID = GetInstanceInfo()
    local uiMapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local instanceName
    if addon.IsForever then instanceName = name end
    local item = Catalog.classify(rawInstanceID, uiMapID, instanceType, instanceName)
    return item and item.id and Catalog.get(item.id) and item.id or nil
end

local function scopeKey(message)
    if message.scope.kind == "global" then
        return "group:" .. tostring(message.scope.group or "missing")
    end
    return "instance:" .. tostring(message.scope.instanceID)
end

local function scopeLabel(message)
    if message.scope.kind == "global" then
        local group = Editor and Editor:group(message.scope.group)
        return group and group.name or "Missing group"
    end
    return instanceName(message.scope.instanceID)
end

local function renderMarkers(text)
    return Core.Markers.render(text)
end

local function strippedPrefixes(text)
    local found, seen = {}, {}
    for line in ((text or "") .. "\n"):gmatch("(.-)\n") do
        local command = trim(line):match("^/([%a_]+)")
        if command and STRIPPED_PREFIXES[command:lower()] and not seen[command:lower()] then
            seen[command:lower()] = true
            found[#found + 1] = "/" .. command:lower()
        end
    end
    return found
end

local function classes()
    local result = {}
    for index = 1, GetNumClasses() do
        local name, file, classID = GetClassInfo(index)
        if name and classID then result[#result + 1] = { id = classID, name = name, file = file } end
    end
    table.sort(result, function(a, b) return a.name < b.name end)
    return result
end

local function specsForClass(classID)
    local result = {}
    if addon.IsForever or not GetSpecializationInfoForClassID then return result end
    local count = C_SpecializationInfo and C_SpecializationInfo.GetNumSpecializationsForClassID(classID) or 0
    for index = 1, count do
        local specID, name = GetSpecializationInfoForClassID(classID, index)
        if specID then result[#result + 1] = { id = specID, name = name } end
    end
    return result
end

-- Marks a collection where its name stands alone.
local BY_HAND = "(opens by hand)"
local ALL_BY_HAND = "(open by hand)" -- the same, after "Collections"

-- The key of the callout list's Collections section, for collapsing it.
local COLLECTIONS = "collections"

-- The ordinary groups, then those that open by hand, each in group order.
local function splitGroups(groups)
    local ordinary, collections = {}, {}
    for _, group in ipairs(groups) do table.insert(group.manual and collections or ordinary, group) end
    return ordinary, collections
end

-- The collections in a menu, under a title that says how they open.
local function addCollectionEntries(root, collections, add)
    if #collections == 0 then return end
    root:CreateDivider()
    root:CreateTitle("Collections " .. ALL_BY_HAND)
    for _, group in ipairs(collections) do add(group) end
end

-- Rebuilding an open menu re-lays it out and makes it jump; open checkbox
-- menus refresh their own checkmarks, so only rebuild closed ones.
local function regenerate(dropdown)
    if dropdown.IsMenuOpen and dropdown:IsMenuOpen() then return end
    -- A hidden tab's menus are rebuilt by its refresh when the tab is shown.
    if dropdown.settingsTab and dropdown.settingsTab ~= Editor.settingsTab then return end
    dropdown:GenerateMenu()
end

local function refreshRuntimeWindow()
    if addon.window and addon.window.Render then addon.window:Render() end
end

-- Sliders and the color picker fire many times a second while dragged.
-- Their changes are collected and applied once at the end of the frame, and
-- only to the edited style's window, for just the settings that changed.
function Editor:requestAlertStyleApply(styleUID, key)
    if self.pendingAlertStyleUID and self.pendingAlertStyleUID ~= styleUID then
        -- A different style was edited in the same frame: restyle it fully.
        self.pendingAlertStyleKeys = nil
        self.pendingAlertStyleAll = true
    end
    self.pendingAlertStyleUID = styleUID
    if not self.pendingAlertStyleAll then
        self.pendingAlertStyleKeys = self.pendingAlertStyleKeys or {}
        self.pendingAlertStyleKeys[key] = true
    end
    if self.alertStyleApplyPending then return end
    self.alertStyleApplyPending = true
    local function apply()
        self.alertStyleApplyPending = nil
        local uid = self.pendingAlertStyleUID
        local keys = self.pendingAlertStyleKeys
        if self.pendingAlertStyleAll then
            uid = nil
            keys = nil
        end
        self.pendingAlertStyleUID = nil
        self.pendingAlertStyleKeys = nil
        self.pendingAlertStyleAll = nil
        if addon.Alerts and addon.Alerts.ApplySettings then
            addon.Alerts.ApplySettings(uid, keys)
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, apply)
    else
        apply()
    end
end

-- Callout List sliders re-lay out and re-render the panel; batch them per frame.
function Editor:requestPanelRelayout()
    if self.panelRelayoutPending then return end
    self.panelRelayoutPending = true
    local function relayout()
        self.panelRelayoutPending = nil
        if addon.window then
            addon.window:ApplyLayout()
            addon.window:Render()
        end
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, relayout)
    else
        relayout()
    end
end

-- Ctrl+Z / Ctrl+Y (or Ctrl+Shift+Z) for an edit box. Typing within a second
-- is one undo step. Text set by the editor itself (loading a callout) goes
-- through setUndoBaseline and starts a fresh history.
local UNDO_LIMIT, UNDO_GROUP_SECONDS = 100, 1

local function setUndoBaseline(box, text)
    box.undoState = { past = {}, future = {}, last = text, lastTime = 0, expect = text }
    box:SetText(text)
end

local function applyUndoText(box, text, onChange)
    local state = box.undoState
    state.expect, state.last, state.lastTime = text, text, 0
    box:SetText(text)
    box:SetCursorPosition(#text)
    onChange()
end

local function attachUndo(box, onChange)
    box.undoState = { past = {}, future = {}, last = "", lastTime = 0 }
    box:HookScript("OnTextChanged", function(self)
        local state, text = self.undoState, self:GetText()
        local expected = state.expect
        state.expect = nil
        if expected ~= nil and text == expected then state.last = text; return end
        if text == state.last then return end
        local now = GetTime()
        if #state.past == 0 or now - state.lastTime > UNDO_GROUP_SECONDS then
            state.past[#state.past + 1] = state.last
            if #state.past > UNDO_LIMIT then table.remove(state.past, 1) end
        end
        state.last, state.lastTime, state.future = text, now, {}
    end)
    box:HookScript("OnKeyDown", function(self, key)
        if not IsControlKeyDown() then return end
        local state = self.undoState
        local redo = key == "Y" or (key == "Z" and IsShiftKeyDown())
        if key == "Z" and not redo and #state.past > 0 then
            state.future[#state.future + 1] = self:GetText()
            applyUndoText(self, table.remove(state.past), onChange)
        elseif redo and #state.future > 0 then
            state.past[#state.past + 1] = self:GetText()
            applyUndoText(self, table.remove(state.future), onChange)
        end
    end)
end

local function makeMessageMeasure()
    if not (CreateFrame and UIParent) then return nil end
    local frame = CreateFrame("Frame", nil, UIParent)
    local measure = frame and frame.CreateFontString and frame:CreateFontString(nil, "ARTWORK")
    if not measure then return nil end
    if frame.SetPoint then frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -10000, 10000) end
    if frame.SetSize then frame:SetSize(1, 1) end
    if frame.SetAlpha then frame:SetAlpha(0) end
    if frame.Show then frame:Show() end
    if measure.SetWordWrap then measure:SetWordWrap(true) end
    if measure.SetNonSpaceWrap then measure:SetNonSpaceWrap(true) end
    return measure
end

local function countMessageLines(box, measure, text)
    if not measure or not (measure.SetText and measure.GetNumLines) then return nil end
    local font, size, flags
    if box.GetFont then font, size, flags = box:GetFont() end
    local fontObject = box.GetFontObject and box:GetFontObject()
    if fontObject and measure.SetFontObject then measure:SetFontObject(fontObject) end
    if font and size and measure.SetFont then measure:SetFont(font, size, flags) end
    if measure.SetWordWrap then measure:SetWordWrap(true) end
    if measure.SetNonSpaceWrap then measure:SetNonSpaceWrap(true) end
    local left, right = 0, 0
    if box.GetTextInsets then left, right = box:GetTextInsets() end
    local width = box.GetWidth and box:GetWidth()
    if type(width) ~= "number" then return nil end
    if measure.SetWidth then measure:SetWidth(math.max(1, width - (left or 0) - (right or 0))) end
    measure:SetText(text)
    local lines = measure:GetNumLines()
    if type(lines) ~= "number" or (#text > 0 and lines < 1) then return nil end
    return lines
end

local function attachVisualLineNavigation(box)
    local measure = makeMessageMeasure()
    local stableCursor, latestY, probeSynchronous, pendingFix
    local function rounded(value)
        if type(value) ~= "number" then return nil end
        return math.floor(value + 0.5)
    end
    box:HookScript("OnUpdate", function(self)
        -- WoW applies its own Home/End after OnKeyDown; this frame's OnUpdate
        -- runs after that but before drawing, so correcting here avoids a
        -- one-frame flash of the caret at the built-in position.
        if pendingFix then
            local fix = pendingFix
            pendingFix = nil
            fix("update")
        end
        if (not self.HasFocus or self:HasFocus()) and self.GetCursorPosition then
            stableCursor = self:GetCursorPosition()
        end
    end)
    box:HookScript("OnCursorChanged", function(_, _, y)
        latestY = rounded(y)
    end)
    box:HookScript("OnKeyDown", function(self, key)
        if (key ~= "HOME" and key ~= "END") or (IsControlKeyDown and IsControlKeyDown()) then return end
        if not (self.GetCursorPosition and self.SetCursorPosition and C_Timer and C_Timer.After and TextNav) then return end
        local read = self:GetCursorPosition()
        local original = stableCursor
        if type(original) ~= "number" then original = read end
        if type(original) ~= "number" then return end
        local text = self.GetText and self:GetText()
        if type(text) ~= "string" then return end
        local shift = IsShiftKeyDown and IsShiftKeyDown()
        local target, method = nil, "builtin"
        local probeRows = {}
        if probeSynchronous ~= false and TextNav.rowBoundsByProbe then
            local function rowOf(position)
                latestY = nil
                self:SetCursorPosition(position)
                local row = latestY
                if row == nil then probeSynchronous = false; return nil end
                probeSynchronous = true
                probeRows[position] = row
                return row
            end
            local start, ending = TextNav.rowBoundsByProbe(text, original, rowOf)
            if start ~= nil and ending ~= nil then
                target, method = key == "HOME" and start or ending, "probe"
                if rowOf(target) == nil then target, method = nil, "builtin" end
            end
        end
        local measuredRow, measuredTotal, measureInfo
        if target == nil then
            measuredTotal = countMessageLines(self, measure, text)
            if type(measuredTotal) == "number" then
                local start, ending = TextNav.visualLineBounds(text, original, function(value)
                    return countMessageLines(self, measure, value)
                end)
                if start ~= nil and ending ~= nil then
                    target, method = key == "HOME" and start or ending, "measure"
                    measuredRow = countMessageLines(self, measure, text:sub(1, original))
                end
            end
        end
        if target == nil and self:GetCursorPosition() ~= read then self:SetCursorPosition(read) end
        local function applyTarget()
            self:SetCursorPosition(target)
            if shift and self.HighlightText then
                self:HighlightText(math.min(original, target), math.max(original, target))
            end
        end
        if target ~= nil and read ~= original then applyTarget() end

        if method == "measure" and addon.LogEnabled and addon.LogEnabled() then
            local left, right = 0, 0
            if self.GetTextInsets then left, right = self:GetTextInsets() end
            local font, size
            if self.GetFont then font, size = self:GetFont() end
            measureInfo = (" w=%s in=%s,%s f=%s/%s row=%s/%s"):format(
                tostring(self.GetWidth and self:GetWidth() or "?"), tostring(left or 0), tostring(right or 0),
                tostring(font or "?"):sub(1, 48), tostring(size or "?"), tostring(measuredRow or "?"), tostring(measuredTotal or "?"))
        end
        local function fix(via)
            local current = self:GetCursorPosition()
            if addon.LogEnabled and addon.LogEnabled() then
                local sync = probeSynchronous == true and "yes" or probeSynchronous == false and "no" or "unknown"
                local detail = method == "probe" and (" y=%s/%s"):format(tostring(probeRows[original] or "?"), tostring(probeRows[target] or "?")) or measureInfo or ""
                addon.Log("nav %s shift=%s pre=%s read=%s check=%s via=%s sync=%s method=%s target=%s%s",
                    key, tostring(shift), tostring(original), tostring(read), tostring(current), via, sync, method, tostring(target), detail)
            end
            if target ~= nil and current ~= target then applyTarget() end
        end
        pendingFix = fix
        -- Backup in case this frame's OnUpdate has already run.
        C_Timer.After(0, function()
            if pendingFix == fix then
                pendingFix = nil
                fix("timer")
            end
        end)
    end)
end

-- Data ---------------------------------------------------------------------

function Editor:store()
    return addon.window.store
end

function Editor:groups()
    return addon.window and addon.window.db and addon.window.db.groups or {}
end

function Editor:group(id)
    for _, group in ipairs(self:groups()) do
        if group.id == id then return group end
    end
end

-- Where a callout without a group goes: never into one opened by hand.
function Editor:firstGroup()
    for _, group in ipairs(self:groups()) do
        if not group.manual then return group end
    end
end

-- Messages in one scope, in user order.
function Editor:scopeMessages(key)
    local result = {}
    for _, message in ipairs(self:store():list()) do
        if scopeKey(message) == key then result[#result + 1] = message end
    end
    table.sort(result, function(a, b)
        if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
        return a.label:lower() < b.label:lower()
    end)
    return result
end

function Editor:nextOrder(key)
    local highest = 0
    for _, message in ipairs(self:scopeMessages(key)) do highest = math.max(highest, message.order or 0) end
    return highest + 1
end

-- Rewrite order as 1..n so moves and inserts are well defined.
function Editor:renumber(list)
    for index, message in ipairs(list) do
        if message.order ~= index then
            message.order = index
            self:store():update(message.id, { order = index })
        end
    end
end

-- Where a scope sorts, matching the instance menus: groups, current season,
-- current-expansion raids, current-expansion dungeons, then older
-- expansions oldest first (dungeons before raids), then PvP, then anything unknown.
local function scopeRank(message)
    if message.scope.kind == "global" then
        local group = Editor:group(message.scope.group)
        return group and group.order or 0
    end
    local item = Catalog.get(message.scope.instanceID)
    if not item then return 100000 end
    -- Group ranks occupy the low range; every instance follows every group.
    if item.currentSeason then return 10000 end
    local tree = addon.JournalCatalog and addon.JournalCatalog.tree
    local current = tree and tree.expansions[1] and tree.expansions[1].index
    local raid = item.contentType == "raid" and 1 or 0
    if current and item.expansionIndex == current then return 10102 + (1 - raid) end
    if item.expansionIndex then return 10110 + item.expansionIndex * 2 + raid end
    -- PvP after every expansion, battlegrounds before arenas.
    if item.pvp then return 190100 + (item.contentType == "arena" and 1 or 0) end
    return 200099
end


-- The "All ..." category the filter shows, if any.
function Editor:filterCategory()
    return type(self.filter) == "string" and self.filter:match("^category:(.+)$") or nil
end

-- All callouts and categories list one block per group and instance.
function Editor:groupedFilter()
    return self.filter == "all" or self:filterCategory() ~= nil
end

-- A category lists the instances of its menu, plus the groups that show in
-- that kind of content.
function Editor:groupInCategory(group, category)
    if group.manual then return false end
    local types = (category == "pvp" and { battleground = true, arena = true })
        or (category:match("^raids:") and { raid = true }) or { dungeon = true, raid = category:match("^legacy:") ~= nil }
    for contentType in pairs(types) do
        if types[contentType] and group.contentTypes[contentType] then return true end
    end
    return false
end

-- Whether the filter (not the search) shows a callout.
function Editor:inFilter(message)
    local category = self:filterCategory()
    if category then
        local item = message.scope.kind == "instance" and Catalog.get(message.scope.instanceID)
        local group = message.scope.kind == "global" and self:group(message.scope.group)
        return (item and self:categoryInstances(category)[item.id] == true) or (group and self:groupInCategory(group, category)) or false
    end
    return self.filter == "all"
        or (type(self.filter) == "string" and self.filter:match("^group:") and scopeKey(message) == self.filter)
        or (message.scope.kind == "instance" and tostring(message.scope.instanceID) == tostring(self.filter))
end

function Editor:visibleMessages()
    local query = trim(self.search:GetText()):lower()
    local result = {}
    for _, message in ipairs(self:store():list()) do
        local inFilter = self:inFilter(message)
        local text = (tostring(message.label or "") .. "\n" .. tostring(message.body or "")):lower()
        -- Separators only mean something in the full, unsearched list.
        local matches = query == "" or (message.kind ~= "separator" and text:find(query, 1, true))
        if inFilter and matches then result[#result + 1] = message end
    end
    table.sort(result, function(a, b)
        local aRank, bRank = scopeRank(a), scopeRank(b)
        if aRank ~= bRank then return aRank < bRank end
        local aScope, bScope = scopeLabel(a):lower(), scopeLabel(b):lower()
        if aScope ~= bScope then return aScope < bScope end
        if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
        return a.label:lower() < b.label:lower()
    end)
    return result
end

-- Instance menu ------------------------------------------------------------

-- Callout counts per instance scope, for menu labels.
function Editor:instanceCounts()
    local counts = {}
    for _, message in ipairs(self:store():list()) do
        if message.scope.kind == "instance" and message.kind ~= "separator" then
            local id = message.scope.instanceID
            counts[id] = (counts[id] or 0) + 1
        end
    end
    return counts
end

-- One menu layout for every instance picker:
--   Current season dungeons / <expansion> raids / <expansion> dungeons /
--   Legacy > <expansion> > dungeons, divider, raids /
--   PvP > battlegrounds, divider, arenas / Other (unlisted IDs).
-- The instances each "All ..." category covers, keyed by category. They are
-- recorded while the editor's menu is built; a filter restored before that
-- builds them on a throwaway menu.
function Editor:categoryInstances(category)
    if not (self.categoryMembers and self.categoryMembers[category]) then
        local quiet = {}
        function quiet:CreateButton() return quiet end
        function quiet:CreateRadio() return quiet end
        function quiet:CreateDivider() return quiet end
        self:addInstanceMenu(quiet, function() return false end, function() end, {}, true)
    end
    return self.categoryMembers and self.categoryMembers[category] or {}
end

function Editor:addInstanceMenu(root, isSelected, setSelected, counts, categories)
    local listed = {}
    self.categoryTitles = self.categoryTitles or {}
    self.categoryMembers = self.categoryMembers or {}
    local function remember(category, items)
        local members = {}
        for _, item in ipairs(items) do members[item.id] = true end
        self.categoryMembers[category] = members
    end
    local function label(item)
        local text = item.name
        local count = counts and counts[item.id]
        if count and count > 0 then text = text .. " |cff999999(" .. count .. ")|r" end
        return text
    end
    local function addItems(parent, items)
        for _, item in ipairs(items) do
            listed[item.id] = true
            parent:CreateRadio(label(item), isSelected, setSelected, item.id)
        end
    end
    local function addGroup(parent, title, items, category, allTitle)
        if #items == 0 then return end
        local submenu = parent:CreateButton(title)
        if categories and category then
            allTitle = allTitle or ("All " .. title)
            self.categoryTitles[category] = allTitle
            remember(category, items)
            submenu:CreateRadio(allTitle, isSelected, setSelected, "category:" .. category)
            submenu:CreateDivider()
        end
        addItems(submenu, items)
    end

    local tree = addon.JournalCatalog and addon.JournalCatalog.tree
    if addon.JournalCatalog and not (tree and #tree.expansions > 0) then
        -- Journal data may not have been ready at login; try again now.
        pcall(addon.JournalCatalog.build)
        tree = addon.JournalCatalog.tree
    end
    if addon.IsForever then
        addGroup(root, "Dungeons", addon.ForeverCatalog.tree.dungeons, "dungeons", "All dungeons")
    elseif tree and #tree.expansions > 0 then
        local season = tree.season
        if #season == 0 then
            season = {}
            for _, item in ipairs(Catalog.all) do
                if item.instanceID and item.id:match("^instance:") and not item.pvp
                  and (item.currentSeason or item.season == "Midnight-2") then season[#season + 1] = item end
            end
            table.sort(season, function(a, b) return a.name < b.name end)
        end
        addGroup(root, "Current season dungeons", season, "season-dungeons", "All current season dungeons")
        local current = tree.expansions[1]
        addGroup(root, current.name .. " raids", current.raids, "raids:" .. current.name)
        addGroup(root, current.name .. " dungeons", current.dungeons, "dungeons:" .. current.name)
        if #tree.expansions > 1 then
            local legacy = root:CreateButton("Legacy")
            -- Oldest expansion first.
            for index = #tree.expansions, 2, -1 do
                local expansion = tree.expansions[index]
                local submenu = legacy:CreateButton(expansion.name)
                if categories then
                    local members = {}
                    for _, item in ipairs(expansion.dungeons) do members[#members + 1] = item end
                    for _, item in ipairs(expansion.raids) do members[#members + 1] = item end
                    remember("legacy:" .. expansion.name, members)
                    self.categoryTitles["legacy:" .. expansion.name] = "All " .. expansion.name
                    submenu:CreateRadio("All " .. expansion.name, isSelected, setSelected, "category:legacy:" .. expansion.name)
                    submenu:CreateDivider()
                end
                addItems(submenu, expansion.dungeons)
                if #expansion.dungeons > 0 and #expansion.raids > 0 then submenu:CreateDivider() end
                addItems(submenu, expansion.raids)
            end
        end
    else
        -- Journal unavailable: list the offline catalog rows.
        local season, offline = {}, {}
        for _, item in ipairs(Catalog.all) do
            if item.instanceID and item.id:match("^instance:") and not item.pvp then
                if item.currentSeason or item.season == "Midnight-2" then season[#season + 1] = item
                else offline[#offline + 1] = item end
            end
        end
        table.sort(season, function(a, b) return a.name < b.name end)
        table.sort(offline, function(a, b) return a.name < b.name end)
        addGroup(root, "Current season dungeons", season, "season-dungeons", "All current season dungeons")
        addGroup(root, "Instances", offline)
    end

    -- Battlegrounds and arenas are not in the journal.
    local pvp = not addon.IsForever and Catalog.pvpLists and Catalog.pvpLists()
    if pvp and #pvp.battlegrounds + #pvp.arenas > 0 then
        local submenu = root:CreateButton("PvP")
        if categories then
            local members = {}
            for _, item in ipairs(pvp.battlegrounds) do members[#members + 1] = item end
            for _, item in ipairs(pvp.arenas) do members[#members + 1] = item end
            remember("pvp", members)
            self.categoryTitles.pvp = "All PvP"
            submenu:CreateRadio("All PvP", isSelected, setSelected, "category:pvp")
            submenu:CreateDivider()
        end
        addItems(submenu, pvp.battlegrounds)
        if #pvp.battlegrounds > 0 and #pvp.arenas > 0 then submenu:CreateDivider() end
        addItems(submenu, pvp.arenas)
    end

    -- Instances that have callouts but are not in the menus above.
    local others = {}
    for id in pairs(counts or {}) do
        if not listed[id] then others[#others + 1] = { id = id, name = instanceName(id) } end
    end
    if #others > 0 then
        table.sort(others, function(a, b) return a.name < b.name end)
        addGroup(root, "Other", others)
    end
end

-- Filter dropdown ----------------------------------------------------------

function Editor:filterText()
    if self.filter == "all" then return "All callouts" end
    if type(self.filter) == "string" and self.filter:match("^group:") then
        local group = self:group(self.filter:sub(7))
        return group and group.name or "Missing group"
    end
    if type(self.filter) == "string" and self.filter:match("^category:") then
        return self.categoryTitle or "Category"
    end
    return instanceName(self.filter)
end

function Editor:setFilter(value)
    self.filter = value
    regenerate(self.filterDropdown)
    self.filterDropdown:OverrideText(self:filterText())
    self:renderList()
end

-- List ---------------------------------------------------------------------

-- Groups start collapsed each time the editor opens; searching shows every
-- match, and the selected callout's group is always open.
function Editor:isCollapsed(key)
    if trim(self.search:GetText()) ~= "" then return false end
    return self.collapsedGroups[key] == true
end

function Editor:setAllCollapsed(collapsed)
    self.collapsedGroups = {}
    if collapsed then
        for _, message in ipairs(self:store():list()) do self.collapsedGroups[scopeKey(message)] = true end
        for _, group in ipairs(self:groups()) do self.collapsedGroups["group:" .. group.id] = true end
        self.collapsedGroups[COLLECTIONS] = true
    end
    self.allExpanded = not collapsed
    if self.expandToggleButton then self.expandToggleButton:SetText(collapsed and "Expand all" or "Collapse all") end
    self:renderList()
end

-- Opens a group or instance in the list, and the section it sits in.
function Editor:expandScope(key)
    self.collapsedGroups[key] = nil
    local group = key:match("^group:") and self:group(key:sub(7))
    if group and group.manual then self.collapsedGroups[COLLECTIONS] = nil end
end

function Editor:revealSelected()
    local message = self.selectedID and self:store():get(self.selectedID)
    if message then self:expandScope(scopeKey(message)) end
end

function Editor:renderList()
    -- Every change to a group ends here, so its page follows the list.
    if self.mode == "group" then
        if not self:group(self.pageGroupID) then return self:showEmpty() end
        self:refreshGroupPage()
    end
    local provider = CreateDataProvider()
    local messages = self:visibleMessages()
    local grouped = self:groupedFilter()
    local category = self:filterCategory()
    local counts = {}
    for _, message in ipairs(messages) do
        local key = scopeKey(message)
        counts[key] = (counts[key] or 0) + (message.kind == "separator" and 0 or 1)
    end
    local byKey, emitted = {}, {}
    for _, message in ipairs(messages) do
        local key = scopeKey(message)
        byKey[key] = byKey[key] or {}
        byKey[key][#byKey[key] + 1] = message
    end
    local function addScope(key, label, nested)
        emitted[key] = true
        if grouped or key == self.filter or key == "instance:" .. tostring(self.filter) then
            provider:Insert({ header = label, key = key, count = counts[key] or 0, nested = nested })
        end
        if not grouped or not self:isCollapsed(key) then
            for _, message in ipairs(byKey[key] or {}) do provider:Insert({ message = message, nested = nested }) end
        end
    end
    -- Group order is authoritative and includes empty groups.  Instances keep
    -- their established sort order after the groups, and collections go last.
    local collections, instances = {}, false
    if grouped or (type(self.filter) == "string" and self.filter:match("^group:")) then
        local searching = trim(self.search:GetText()) ~= ""
        for _, group in ipairs(self:groups()) do
            local key = "group:" .. group.id
            if (grouped or key == self.filter) and (not searching or (counts[key] or 0) > 0)
                and (not category or self:groupInCategory(group, category)) then
                if grouped and group.manual then
                    emitted[key] = true
                    collections[#collections + 1] = group
                else
                    addScope(key, group.name)
                end
            end
        end
    end
    -- Groups (the user's own sections) and instances are set apart.
    if grouped and provider:GetSize() > 0 then provider:Insert({ divider = true }) end
    for _, message in ipairs(messages) do
        local key = scopeKey(message)
        if not emitted[key] then
            -- A single-instance view keeps its header (and its + menu).
            if grouped or key == "instance:" .. tostring(self.filter) then
                instances = true
                addScope(key, scopeLabel(message))
            else
                for _, item in ipairs(byKey[key] or {}) do provider:Insert({ message = item }) end
                emitted[key] = true
            end
        end
    end
    if #collections > 0 then
        if instances then provider:Insert({ divider = true }) end
        provider:Insert({ section = true, header = "Collections", key = COLLECTIONS, count = #collections })
        if not self:isCollapsed(COLLECTIONS) then
            for _, group in ipairs(collections) do addScope("group:" .. group.id, group.name, true) end
        end
    end
    self.scrollBox:SetDataProvider(provider, ScrollBoxConstants.RetainScrollPosition)
    self.emptyList:SetShown(provider:GetSize() == 0)
    self.expandToggleButton:SetShown(grouped)
    self.expandToggleButton:SetEnabled(grouped)
    self:refreshListButtons()
end

function Editor:exportMessages()
    local messages = {}
    for _, message in ipairs(self:store():list()) do messages[#messages + 1] = message end
    table.sort(messages, function(a, b)
        local aRank, bRank = scopeRank(a), scopeRank(b)
        if aRank ~= bRank then return aRank < bRank end
        local aScope, bScope = scopeLabel(a):lower(), scopeLabel(b):lower()
        if aScope ~= bScope then return aScope < bScope end
        if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
        return a.label:lower() < b.label:lower()
    end)
    return messages
end

function Editor:exportGroupMessages(key)
    local messages = {}
    for _, message in ipairs(self:exportMessages()) do
        if scopeKey(message) == key then messages[#messages + 1] = message end
    end
    return messages
end

function Editor:exportGroupState(key)
    local messages, selected = self:exportGroupMessages(key), 0
    for _, message in ipairs(messages) do if self.exportSelection[message.id] then selected = selected + 1 end end
    return selected, #messages
end

function Editor:exportDefaultName()
    local selected, groupKey = {}, nil
    for _, message in ipairs(self:exportMessages()) do
        if self.exportSelection[message.id] then
            selected[#selected + 1] = message
            local key = scopeKey(message)
            if groupKey == nil then groupKey = key elseif groupKey ~= key then groupKey = false end
        end
    end
    if #selected == 1 and selected[1].kind ~= "separator" then return selected[1].label end
    if groupKey and #selected == #self:exportGroupMessages(groupKey) then return scopeLabel(selected[1]) end
    return "Bosun callouts"
end

function Editor:setExportNameDefault()
    self.exportNameCustom = false
    self.exportNameBox:SetText(self:exportDefaultName())
end

function Editor:refreshExport()
    if self.mode ~= "export" or not self.exportPane then return end
    if self.exportAlertSettingsCheck then
        self.exportAlertSettingsCheck:SetChecked(self.exportAlertSettings == true)
    end
    if self.exportAlertStylesCheck then
        self.exportAlertStylesCheck:SetChecked(self.exportAlertStyles == true)
    end
    local messages, callouts, separators = {}, 0, 0
    for _, message in ipairs(self:exportMessages()) do
        if self.exportSelection[message.id] then
            messages[#messages + 1] = message
            if message.kind == "separator" then separators = separators + 1 else callouts = callouts + 1 end
        end
    end
    local layout = self.exportLayoutID and addon.window and addon.window.db.layouts[self.exportLayoutID] or nil
    local text, errorMessage
    local alerts = addon.Alerts and addon.Alerts.Settings and addon.Alerts.Settings() or nil
    local alertSettings = self.exportAlertSettings and alerts or nil
    local alertStyles = self.exportAlertStyles and alerts and alerts.styles or nil
    if #messages > 0 or layout or alertSettings or alertStyles then
        text, errorMessage = Transfer.export({
            game = addon.IsForever and "forever" or "retail",
            name = trim(self.exportNameBox:GetText()),
            messages = messages,
            groups = self:groups(),
            layout = layout,
            alertSettings = alertSettings,
            alertStyles = alertStyles,
        })
    end
    self.exportTextValue = text or ""
    self.exportTextBox.EditBox:SetText(self.exportTextValue)
    if errorMessage then
        self.exportSummary:SetText(errorMessage)
        self.exportSummary:SetTextColor(1, 0.2, 0.2)
    elseif #messages == 0 and not layout and not alertSettings and not alertStyles then
        self.exportSummary:SetText("Nothing selected")
        self.exportSummary:SetTextColor(0.6, 0.6, 0.6)
    else
        local parts = {}
        if callouts > 0 then parts[#parts + 1] = callouts .. " callout" .. (callouts == 1 and "" or "s") end
        if separators > 0 then parts[#parts + 1] = separators .. " separator" .. (separators == 1 and "" or "s") end
        parts[#parts + 1] = "layout: " .. (layout and layout.name or "None")
        if alertSettings then parts[#parts + 1] = "alert settings" end
        if alertStyles then parts[#parts + 1] = #alertStyles .. " alert style" .. (#alertStyles == 1 and "" or "s") end
        self.exportSummary:SetText(table.concat(parts, ", "))
        self.exportSummary:SetTextColor(1, 1, 1)
    end
    self.exportCount:SetText(#self.exportTextValue .. " characters")
    self.exportShareButton:SetEnabled(self.exportTextValue ~= "")
    self.exportLayoutDropdown:OverrideText(layout and layout.name or "None")
    self:renderList()
end

function Editor:toggleExportMessage(message)
    if self.exportSelection[message.id] then self.exportSelection[message.id] = nil else self.exportSelection[message.id] = true end
    if not self.exportNameCustom then self:setExportNameDefault() end
    self:refreshExport()
end

function Editor:toggleExportGroup(key)
    local selected, total = self:exportGroupState(key)
    for _, message in ipairs(self:exportGroupMessages(key)) do self.exportSelection[message.id] = selected < total or nil end
    if not self.exportNameCustom then self:setExportNameDefault() end
    self:refreshExport()
end

function Editor:shareMessages(name, messages)
    local text, errorMessage = Transfer.export({ name = name, messages = messages, groups = self:groups(), game = addon.IsForever and "forever" or "retail" })
    if not text then
        if addon.Print then addon.Print(errorMessage or "Could not export callouts.") end
        return false
    end
    if not addon.Share or not addon.Share.insertLink or not addon.Share.insertLink(name, text) then
        if addon.Print then addon.Print("Open a chat box first (press Enter), then Shift-click again.") end
        return false
    end
    return true
end

-- Tooltip lines describing a callout's filters.
function Editor:filterLines(message)
    local filters = message.filters or {}
    local lines = {}
    local function entriesText(entries)
        local set = {}
        for _, entry in ipairs(entries or {}) do
            local key = entryKey(entry)
            if key then set[key] = true end
        end
        return table.concat(self:describeEntries(set), ", ")
    end
    local me = entriesText(filters.me)
    if me ~= "" then lines[#lines + 1] = "When I am: " .. me end
    if filters.roles and #filters.roles > 0 then
        local names = {}
        for _, role in ipairs(ROLES) do
            for _, id in ipairs(filters.roles) do if id == role.id then names[#names + 1] = role.label end end
        end
        lines[#lines + 1] = "When my role is: " .. table.concat(names, ", ")
    end
    if (filters.classes and #filters.classes > 0) or (filters.specs and #filters.specs > 0) then
        lines[#lines + 1] = "When I am: (older class/spec filter; open to convert)"
    end
    local party = entriesText(filters.party)
    if party ~= "" then lines[#lines + 1] = "When my group has: " .. party end
    return lines
end

-- The "+" or gear menu on a group or instance header.
local function buildScopeMenu(owner, key)
    MenuUtil.CreateContextMenu(owner, addon.CappedMenu(function(_, root)
            root:CreateButton("New callout", function() Editor:requestNew(key) end)
            root:CreateButton("Add separator", function() Editor:addSeparator(key) end)
            local group = key:match("^group:") and Editor:group(key:sub(7))
            if group then
                root:CreateDivider()
                if group.manual then
                    root:CreateButton("Open on panel", function() Editor:openGroupOnPanel(group) end)
                else
                    root:CreateCheckbox("Group is on", function() return not group.off end,
                        function() Editor:setGroupOff(group, not group.off) end)
                end
                root:CreateButton("Rename group...", function() Editor:requestRenameGroup(group) end)
                local showIn = root:CreateButton("Show in")
                -- The menu stays open to tick several places, but closes when
                -- the group moves to or from Collections, away from the menu.
                showIn:CreateCheckbox("Collections " .. ALL_BY_HAND,
                    function() return group.manual == true end,
                    function()
                        Editor:setGroupManual(group, not group.manual)
                        return MenuResponse.CloseAll
                    end)
                showIn:CreateDivider()
                local function addContentType(typeID)
                    showIn:CreateCheckbox(TYPE_LABELS[typeID],
                        function() return Editor:groupShowsIn(group, typeID) end,
                        function()
                            local moves = group.manual
                            Editor:toggleGroupType(group, typeID)
                            if moves then return MenuResponse.CloseAll end
                        end)
                end
                for _, contentType in ipairs(ALL_TYPES) do
                    addContentType(contentType)
                end
                local up = root:CreateButton("Move group up", function() Editor:moveGroup(group, -1) end)
                local down = root:CreateButton("Move group down", function() Editor:moveGroup(group, 1) end)
                if up.SetEnabled then up:SetEnabled(Editor:groupNeighbor(group, -1) ~= nil) end
                if down.SetEnabled then down:SetEnabled(Editor:groupNeighbor(group, 1) ~= nil) end
                local deletable = root:CreateButton("Delete group...", function() Editor:requestDeleteGroup(group) end)
                if deletable.SetEnabled then deletable:SetEnabled(Editor:groupCalloutCount(group) == 0) end
                root:CreateDivider()
                root:CreateButton("New group...", function() Editor:requestGroup() end)
            end
    end))
end

-- The widgets a list row needs, made once per recycled row frame.
-- Dragging a callout or separator in the list. A line shows where it lands;
-- a lit header takes it into that group or instance.
function Editor:dropTarget()
    if not self.scrollBox:IsMouseOver() then return nil end
    local found
    self.scrollBox:ForEachFrame(function(row)
        if found or not row:IsMouseOver() then return end
        if row.message then
            local _, y = GetCursorPosition()
            local _, middle = row:GetCenter()
            found = { row = row, key = scopeKey(row.message), id = row.message.id,
                after = middle ~= nil and y < middle * row:GetEffectiveScale() }
        elseif row.headerKey and row.headerKey ~= COLLECTIONS then
            -- Under an open header is its first place; a folded one adds at the end.
            found = { row = row, key = row.headerKey, last = self:groupedFilter() and self:isCollapsed(row.headerKey) }
        end
    end)
    return found
end

function Editor:startDrag(row)
    if not row.message or self.mode == "export" then return end
    local frame = self.dragFrame
    if not frame then
        frame = CreateFrame("Frame", nil, self.scrollBox)
        frame:SetAllPoints()
        -- Above the editor, or the rows would cover the line.
        frame:SetFrameStrata("FULLSCREEN_DIALOG")
        frame:EnableMouse(false)
        frame.line = frame:CreateTexture(nil, "OVERLAY")
        frame.line:SetHeight(2)
        frame.line:SetColorTexture(0.25, 0.75, 1, 1)
        frame.glow = frame:CreateTexture(nil, "OVERLAY")
        frame.glow:SetColorTexture(0.25, 0.75, 1, 0.3)
        frame.label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        frame:SetScript("OnUpdate", function(_, elapsed) Editor:updateDrag(elapsed) end)
        -- Closing the editor lets go without moving anything.
        frame:SetScript("OnHide", function() Editor:endDrag(false) end)
        self.dragFrame = frame
    end
    GameTooltip:Hide()
    self.dragID = row.message.id
    frame.label:SetText(row.message.kind == "separator" and "Separator" or trim(row.labelText:GetText() or ""))
    frame:Show()
    self:updateDrag(0)
end

function Editor:updateDrag(elapsed)
    if not self.dragID then return end
    -- Scrolling can reuse the row the drag began on, so its own OnDragStop is
    -- not enough to notice the button coming up.
    if not IsMouseButtonDown("LeftButton") then return self:endDrag(true) end
    local frame, box = self.dragFrame, self.scrollBox
    local x, y = GetCursorPosition()
    local scale = frame:GetEffectiveScale()
    frame.label:ClearAllPoints()
    frame.label:SetPoint("LEFT", UIParent, "BOTTOMLEFT", x / scale + 16, y / scale)
    -- Near the top or bottom edge the list scrolls, about 12 rows a second.
    local top, bottom, range = box:GetTop(), box:GetBottom(), box:GetDerivedScrollRange()
    if top and bottom and range > 0 and box:IsMouseOver() then
        local place = y / box:GetEffectiveScale()
        local direction = (place > top - 16 and -1) or (place < bottom + 16 and 1) or 0
        if direction ~= 0 then
            local percent = box:GetScrollPercentage() + direction * elapsed * 12 * 22 / range
            box:SetScrollPercentage(math.max(0, math.min(1, percent)), true)
        end
    end
    local target = self:dropTarget()
    if target and target.id == self.dragID then target = nil end
    frame.line:SetShown(target ~= nil and not target.last)
    frame.glow:SetShown(target ~= nil and target.id == nil)
    if not target then return end
    local edge = (target.after or not target.id) and "BOTTOM" or "TOP"
    frame.line:ClearAllPoints()
    frame.line:SetPoint("LEFT", target.row, edge .. "LEFT", 4, 0)
    frame.line:SetPoint("RIGHT", target.row, edge .. "RIGHT", -4, 0)
    frame.glow:SetAllPoints(target.row)
end

function Editor:endDrag(drop)
    local id = self.dragID
    if not id then return end
    local target = drop and self:dropTarget()
    self.dragID = nil
    self.dragFrame:Hide()
    if target and target.id ~= id then self:place(id, target) end
end

local function buildRow(row)
    row.selectedTexture = row:CreateTexture(nil, "BACKGROUND")
    row.selectedTexture:SetAllPoints()
    row.selectedTexture:SetColorTexture(0.25, 0.55, 1, 0.3)
    row.highlightTexture = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlightTexture:SetAllPoints()
    row.highlightTexture:SetColorTexture(1, 1, 1, 0.1)
    row.tagText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.tagText:SetPoint("RIGHT", -6, 0)
    row.tagText:SetJustifyH("RIGHT")
    row.labelText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.labelText:SetPoint("LEFT", 6, 0)
    row.labelText:SetPoint("RIGHT", row.tagText, "LEFT", -6, 0)
    row.labelText:SetJustifyH("LEFT")
    row.labelText:SetWordWrap(false)
    -- A header's count is apart from its name, so a long name can't cut it off.
    row.countText = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.countText:SetPoint("LEFT", row.labelText, "RIGHT", 3, 0)
    row.checkBox = row:CreateTexture(nil, "OVERLAY")
    row.checkBox:SetSize(18, 18)
    row.checkBox:SetPoint("LEFT", 6, 0)
    row.checkBox:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
    row.checkMark = row:CreateTexture(nil, "OVERLAY")
    row.checkMark:SetSize(18, 18)
    row.checkMark:SetPoint("CENTER", row.checkBox, "CENTER")
    row.checkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    -- In export, a header's checkbox selects its callouts and the rest of the
    -- row folds it. A little larger than the box, to be easy to hit.
    row.checkHit = CreateFrame("Button", nil, row)
    row.checkHit:SetPoint("TOPLEFT", row.checkBox, "TOPLEFT", -4, 2)
    row.checkHit:SetPoint("BOTTOMRIGHT", row.checkBox, "BOTTOMRIGHT", 2, -2)
    row.checkHit:SetScript("OnClick", function()
        if row.headerKey and trim(Editor.search:GetText()) == "" then Editor:toggleExportGroup(row.headerKey) end
    end)
    row.checkHit:SetScript("OnEnter", function(self)
        row:LockHighlight()
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Select all or none")
        GameTooltip:Show()
    end)
    row.checkHit:SetScript("OnLeave", function() GameTooltip:Hide(); row:UnlockHighlight() end)
    row:SetScript("OnClick", function(self)
        if self.headerKey then
            if trim(Editor.search:GetText()) ~= "" then return end
            if self.headerKey == COLLECTIONS then
                Editor.collapsedGroups[COLLECTIONS] = not Editor:isCollapsed(COLLECTIONS) or nil
                Editor:renderList()
            elseif Editor.mode == "export" then
                -- The checkbox selects. A block that is always open has nothing
                -- to fold, so there the whole row does.
                if Editor:groupedFilter() then
                    Editor.collapsedGroups[self.headerKey] = not Editor:isCollapsed(self.headerKey) or nil
                    Editor:renderList()
                else
                    Editor:toggleExportGroup(self.headerKey)
                end
            elseif IsShiftKeyDown() then
                Editor:shareMessages(self.headerLabel, Editor:exportGroupMessages(self.headerKey))
            elseif Editor:groupedFilter() then
                local expand = Editor:isCollapsed(self.headerKey)
                Editor.collapsedGroups[self.headerKey] = not expand or nil
                if expand then Editor:openGroupPage(self.headerKey) end
                Editor:renderList()
            else
                Editor:openGroupPage(self.headerKey)
            end
        elseif self.message then
            if Editor.mode == "export" then Editor:toggleExportMessage(self.message)
            elseif IsShiftKeyDown() then Editor:shareMessages(self.message.label, { self.message })
            else Editor:requestLoad(self.message) end
        end
    end)
    row:SetScript("OnEnter", function(self)
        if self.headerKey == COLLECTIONS or Editor.mode == "export" then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("|cff999999Shift-click: link in chat|r")
        if self.message then GameTooltip:AddLine("Drag: move", 0.6, 0.6, 0.6) end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    row:RegisterForDrag("LeftButton")
    row:SetScript("OnDragStart", function(self) Editor:startDrag(self) end)
    row:SetScript("OnDragStop", function() Editor:endDrag(true) end)
    -- Filter tooltip only over the icons at the right; clicks there still
    -- select the row.
    row.iconHover = CreateFrame("Button", nil, row)
    row.iconHover:SetPoint("TOPRIGHT", row.tagText, "TOPRIGHT", 2, 2)
    row.iconHover:SetPoint("BOTTOMLEFT", row.tagText, "BOTTOMLEFT", -2, -2)
    row.iconHover:SetScript("OnClick", function() row:Click() end)
    row.iconHover:RegisterForDrag("LeftButton")
    row.iconHover:SetScript("OnDragStart", function() Editor:startDrag(row) end)
    row.iconHover:SetScript("OnDragStop", function() Editor:endDrag(true) end)
    row.iconHover:SetScript("OnEnter", function(self)
        local lines = row.message and Editor:filterLines(row.message) or {}
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(lines[1] or "|cff999999Shift-click: link in chat|r", 1, 1, 1, nil, true)
        for index = 2, #lines do GameTooltip:AddLine(lines[index], 1, 1, 1, true) end
        if #lines > 0 then GameTooltip:AddLine("Shift-click: link in chat", 0.6, 0.6, 0.6, true) end
        GameTooltip:Show()
    end)
    row.iconHover:SetScript("OnLeave", function() GameTooltip:Hide(); row:UnlockHighlight() end)
    row.iconHover:HookScript("OnEnter", function() row:LockHighlight() end)
    -- The header menu: a gear on groups (callouts plus group settings),
    -- a "+" on instances (new callout or separator).
    row.addButton = CreateFrame("Button", nil, row)
    row.addButton:SetSize(16, 16)
    row.addButton:SetPoint("RIGHT", -4, 0)
    row.addButton:SetScript("OnClick", function(self)
        local key = row.headerKey
        if not key then return end
        buildScopeMenu(self, key)
    end)
    row.addButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if row.headerKey and row.headerKey:match("^group:") then
            GameTooltip:SetText("Group options")
            GameTooltip:AddLine("Add a callout or separator, turn on or off, rename, Show in, move or delete", 1, 1, 1, true)
        else
            GameTooltip:SetText("Add a callout or a separator here")
        end
        GameTooltip:Show()
    end)
    row.addButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
    -- Custom separators show as a line.
    row.separatorLine = row:CreateTexture(nil, "ARTWORK")
    row.separatorLine:SetHeight(2)
    row.separatorLine:SetPoint("LEFT", 20, 0)
    row.separatorLine:SetPoint("RIGHT", -10, 0)
    row.separatorLine:SetColorTexture(1, 0.82, 0, 0.6)
    -- The fixed line between the user's groups and the instances.
    row.sectionLine = row:CreateTexture(nil, "ARTWORK")
    row.sectionLine:SetHeight(1)
    row.sectionLine:SetPoint("LEFT", 4, 0)
    row.sectionLine:SetPoint("RIGHT", -4, 0)
    row.sectionLine:SetColorTexture(0.6, 0.6, 0.6, 0.35)
end

-- The fixed line between the user's groups and the instances.
local function initDivider(row)
    row:EnableMouse(false)
    row.selectedTexture:Hide()
    row.labelText:SetText("")
    row.tagText:SetText("")
    row.iconHover:Hide()
    row.addButton:Hide()
    row.sectionLine:Show()
end

-- Shows a header's name and count, shortening only the name to fit between
-- `left` and whatever takes up `right` pixels at the row's other end.
local function setHeaderText(row, sign, data, left, right)
    if row.tagText:GetText() ~= "" then right = right + math.ceil(row.tagText:GetUnboundedStringWidth()) end
    row.countText:SetText("|cff999999(" .. data.count .. ")|r")
    row.labelText:SetText("|cff999999" .. sign .. "|r" .. data.header)
    local room = LIST_WIDTH - left - right - 3 - math.ceil(row.countText:GetUnboundedStringWidth())
    local width = math.min(math.ceil(row.labelText:GetUnboundedStringWidth()) + 1, room)
    row.labelText:ClearAllPoints()
    row.labelText:SetPoint("LEFT", left, 0)
    row.labelText:SetPoint("RIGHT", row, "LEFT", left + width, 0)
end

-- The heading above the collections: no gear, and nothing to export itself.
local function initSection(row, data)
    row:EnableMouse(true)
    row.selectedTexture:Hide()
    row.iconHover:Hide()
    row.addButton:Hide()
    row.sectionLine:Hide()
    row.labelText:SetFontObject("GameFontNormalSmall")
    row.tagText:SetText(ALL_BY_HAND)
    row.tagText:ClearAllPoints()
    row.tagText:SetPoint("RIGHT", -6, 0)
    setHeaderText(row, Editor:isCollapsed(data.key) and "+ " or "- ", data, 6, 6 + 4)
end

local NEST = 12 -- how far a collection sits in from the Collections heading

local function initHeader(row, data)
    row:EnableMouse(true)
    row.selectedTexture:SetShown(Editor.mode == "group" and data.key == "group:" .. Editor.pageGroupID)
    local group = data.key:match("^group:") and Editor:group(data.key:sub(7))
    row.labelText:SetFontObject(group and group.off and "GameFontDisableSmall" or "GameFontNormalSmall")
    -- A single group or instance always shows its callouts.
    local sign = not Editor:groupedFilter() and "" or Editor:isCollapsed(data.key) and "+ " or "- "
    local selected, total = Editor:exportGroupState(data.key)
    local exporting = Editor.mode == "export"
    row.checkBox:SetShown(exporting)
    row.checkHit:SetShown(exporting)
    row.checkMark:SetShown(exporting and selected > 0)
    if exporting and selected > 0 and selected < total then row.checkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check-Disabled") else row.checkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check") end
    local inset = data.nested and NEST or 0
    row.checkBox:SetPoint("LEFT", 6 + inset, 0)
    -- Seen alone, a collection has no Collections heading to say how it opens.
    -- The mark sits left of the gear, so a long name shortens before it.
    row.tagText:SetText(group and (group.off and "(off)" or group.manual and not data.nested and BY_HAND) or "")
    row.tagText:ClearAllPoints()
    row.tagText:SetPoint("RIGHT", row.addButton, "LEFT", -4, 0)
    row.iconHover:Hide()
    row.addButton:SetShown(Editor.mode ~= "export")
    local atlas = data.key:match("^group:") and "QuestLog-icon-setting" or "communities-icon-addchannelplus"
    row.addButton:SetNormalAtlas(atlas)
    row.addButton:SetHighlightAtlas(atlas, "ADD")
    setHeaderText(row, sign, data, (exporting and 26 or 6) + inset, 4 + 16 + 4 + 4) -- the gear and its gaps
end

-- A callout's icon and label, as a list row shows them.
local function listLabel(message)
    local label = addon.RenderSpellTokens and addon.RenderSpellTokens(Core.Markers.render(message.label, 12), 12) or message.label
    return (addon.ButtonIcon and addon.ButtonIcon(message, 12) or "") .. label
end

local function labelFont(message)
    local group = message.scope.kind == "global" and Editor:group(message.scope.group)
    return (message.enabled == false or group and group.off) and "GameFontDisableSmall" or "GameFontHighlightSmall"
end

local function initMessage(row, data)
    row.addButton:Hide()
    row.tagText:ClearAllPoints()
    row.tagText:SetPoint("RIGHT", -6, 0)
    row.labelText:SetPoint("RIGHT", row.tagText, "LEFT", -6, 0)
    local message = data.message
    local exporting = Editor.mode == "export"
    row.checkBox:SetShown(exporting)
    row.checkMark:SetShown(exporting and Editor.exportSelection[message.id])
    row.checkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    row.labelText:ClearAllPoints()
    local inset = data.nested and NEST or 0
    row.checkBox:SetPoint("LEFT", 6 + inset, 0)
    row.labelText:SetPoint("LEFT", (exporting and 26 or 6) + inset, 0)
    row.labelText:SetPoint("RIGHT", row.tagText, "LEFT", -6, 0)
    if message.kind == "separator" then
        row:EnableMouse(true)
        row.labelText:SetText("")
        row.tagText:SetText("")
        row.iconHover:Hide()
        row.separatorLine:SetPoint("LEFT", (exporting and 42 or 20) + inset, 0)
        row.separatorLine:Show()
        row.selectedTexture:SetShown(Editor.selectedID == message.id)
        return
    end
    row:EnableMouse(true)
    row.labelText:SetFontObject(labelFont(message))
    local indent = Editor:groupedFilter() and "   " or ""
    row.labelText:SetText(indent .. listLabel(message) .. (message.enabled == false and " (off)" or ""))
    -- Filter icons at the far right: the first two; hover lists them all.
    row.tagText:SetText(addon.FilterIcons and addon.FilterIcons(message, 12, 2) or "")
    row.iconHover:SetShown(row.tagText:GetText() ~= "")
    row.selectedTexture:SetShown(Editor.selectedID == message.id)
end

local function initializeRow(row, data)
    if not row.labelText then buildRow(row) end
    row.separatorLine:Hide()
    row.sectionLine:Hide()
    row.checkHit:Hide()
    row.checkBox:Hide()
    row.checkMark:Hide()
    row.countText:SetText("")
    row.message = data.message
    row.headerKey = data.header and data.key or nil
    row.headerLabel = data.header
    if data.divider then
        initDivider(row)
    elseif data.section then
        initSection(row, data)
    elseif data.header then
        initHeader(row, data)
    else
        initMessage(row, data)
    end
end

function Editor:refreshListButtons()
    local hasSelection = (self.mode == "edit" or self.mode == "separator") and self.selectedID ~= nil
    self.upButton:SetEnabled(hasSelection)
    self.downButton:SetEnabled(hasSelection)
end

-- Form state ---------------------------------------------------------------

function Editor:setDirty(value)
    self.dirty = value and true or false
    self.dirtyNote:SetShown(self.dirty)
    self:validate()
end

function Editor:markDirty()
    self:setDirty(true)
end

function Editor:defaultForm()
    local first = self:firstGroup()
    local form = { scopeKind = first and "global" or "instance", groupID = first and first.id, instanceID = nil, bosses = {}, me = {}, roles = {}, party = {} }
    local filter = type(self.filter) == "string" and self.filter or tostring(self.filter)
    if filter:match("^group:") then
        form.groupID = filter:sub(7)
    elseif filter ~= "all" and not filter:match("^category:") then
        -- A single-instance filter; "All" and category views pick nothing.
        form.scopeKind = "instance"
        form.instanceID = self.filter
    end
    return form
end

function Editor:formFromMessage(message)
    local filters = message.filters or {}
    local first = self:firstGroup()
    local form = {
        scopeKind = message.scope.kind,
        groupID = message.scope.group or (first and first.id),
        instanceID = message.scope.instanceID,
        bosses = toSet(message.scope.bosses),
        me = {},
        roles = toSet(filters.roles),
        party = {},
        partyMatch = filters.partyMatch == "all" and "all" or nil,
        hideInMythicPlus = filters.hideInMythicPlus == true,
    }
    for _, entry in ipairs(filters.me or {}) do
        local key = entryKey(entry)
        if key then form.me[key] = true end
    end
    for _, entry in ipairs(filters.party or {}) do
        local key = entryKey(entry)
        if key then form.party[key] = true end
    end
    -- Older callouts kept separate class and spec lists. Convert them to
    -- entries: a class with chosen specs becomes those specs, otherwise
    -- "any <class>"; a spec whose class was not listed brings its class.
    local oldClasses, oldSpecs = toSet(filters.classes), toSet(filters.specs)
    for _, class in ipairs(classes()) do
        local chosenSpecs = {}
        for _, spec in ipairs(specsForClass(class.id)) do
            if oldSpecs[spec.id] then chosenSpecs[#chosenSpecs + 1] = spec.id end
        end
        for _, specID in ipairs(chosenSpecs) do form.me[partyKey(class.id, specID)] = true end
        if oldClasses[class.id] and #chosenSpecs == 0 then form.me[partyKey(class.id, nil)] = true end
    end
    return form
end

-- {spell:ID} from a chat link or the cursor.
local function spellFromLink(link)
    return link and tonumber(tostring(link):match("|Hspell:(%d+)"))
end

local function cursorSpellOrItem()
    local kind, first, _, spellID = GetCursorInfo()
    if kind == "spell" and spellID then return "spell", spellID end
    if kind == "item" and first then return "item", first end
end

function Editor:insertSpell(box, spellID)
    if not (spellID and self.form) then return end
    local token = "{spell:" .. spellID .. "}"
    -- The label is capped at MAX_LABEL letters; never insert half a token.
    if box == self.labelBox and #box:GetText() + #token > MAX_LABEL then return false end
    box:SetFocus()
    box:Insert(token)
    self:markDirty()
    return true
end

-- The callout's button icon: a texture file ID or path ("" = none).
function Editor:setIcon(value, loading)
    value = trim(tostring(value or ""))
    -- Numbers are icon file IDs; anything else must be a plain texture path.
    local stored = tonumber(value) or value
    if not Core.Normalize.validIcon(stored) then stored, value = "", "" end
    -- Only a different icon is an edit: focusing the box to copy its ID, or
    -- retyping the same ID, must not mark the callout as changed.
    local changed = stored ~= self.iconValue
    self.iconValue = stored
    if value ~= "" then self.iconSlot.texture:SetTexture(stored) else self.iconSlot.texture:SetTexture(nil) end
    self.iconSlot.empty:SetShown(value == "")
    if loading or not self.iconBox:HasFocus() then self.iconBox:SetText(value) end
    if not loading and changed then self:markDirty() end
end

function Editor:iconFromCursor()
    local kind, id = cursorSpellOrItem()
    local icon
    if kind == "spell" then icon = C_Spell.GetSpellTexture(id)
    elseif kind == "item" then icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id) end
    if icon then
        ClearCursor()
        self:setIcon(icon)
        return true
    end
end

local function hideIconPicker()
    local picker = addon.IconPicker
    if picker and picker.frame then picker.frame:Hide() end
    picker = addon.AbilityPicker
    if picker and picker.frame then picker.frame:Hide() end
end

function Editor:showForm(mode, message)
    if message and message.kind == "separator" then return self:showSeparator(message) end
    hideIconPicker()
    self:setBrowsePaneShown(true)
    if self.settingsFrame then self.settingsFrame:Hide() end
    if self.exportPane then self.exportPane:Hide() end
    if self.importPane then self.importPane:Hide() end
    self.separatorPane:Hide()
    self.groupPane:Hide()
    self.mode = mode
    self:updateSettingsButton()
    self.selectedID = message and message.id or nil
    self.form = message and self:formFromMessage(message) or self:defaultForm()
    self.lastSpellBox = self.messageBox.EditBox
    setUndoBaseline(self.labelBox, message and message.label or "")
    setUndoBaseline(self.messageBox.EditBox, message and message.body or "")
    -- A focused icon box would otherwise carry its text into this callout.
    self.iconBox:ClearFocus()
    self:setIcon(message and message.icon or "", true)
    self.enabledCheck:SetChecked(not message or message.enabled ~= false)
    self.sayCheck:SetChecked(message ~= nil and message.sayOnRightClick == true)
    self.mythicPlusCheck:SetChecked(self.form.hideInMythicPlus == true)
    self.formFrame:Show()
    self.emptyState:Hide()
    self:revealSelected()
    self:refreshForm()
    self:setDirty(false)
    self:renderList()
    if mode == "new" then self.labelBox:SetFocus() end
end

function Editor:showEmpty()
    hideIconPicker()
    self:setBrowsePaneShown(true)
    if self.settingsFrame then self.settingsFrame:Hide() end
    if self.exportPane then self.exportPane:Hide() end
    if self.importPane then self.importPane:Hide() end
    self.separatorPane:Hide()
    self.groupPane:Hide()
    self.mode = "empty"
    self:updateSettingsButton()
    self.selectedID = nil
    self.form = nil
    self.formFrame:Hide()
    self.emptyState:Show()
    self:setDirty(false)
    self:renderList()
end

-- A selected separator has nothing to edit: it can be moved or deleted.
function Editor:showSeparator(message)
    hideIconPicker()
    self:setBrowsePaneShown(true)
    if self.settingsFrame then self.settingsFrame:Hide() end
    if self.exportPane then self.exportPane:Hide() end
    if self.importPane then self.importPane:Hide() end
    self.groupPane:Hide()
    self.mode = "separator"
    self:updateSettingsButton()
    self.selectedID = message.id
    self.form = nil
    self.formFrame:Hide()
    self.emptyState:Hide()
    self.separatorPane:Show()
    self:setDirty(false)
    self:revealSelected()
    self:renderList()
end

-- A group's own page: what it holds, where it shows, and its gear menu's options.
function Editor:showGroup(id)
    self:showEmpty()
    self.mode, self.pageGroupID = "group", id
    self.emptyState:Hide()
    self.groupPane:Show()
    self:renderList()
end

-- A click on a list header: only groups have a page, unsaved edits keep the
-- form, and the import page lists groups without leaving it.
function Editor:openGroupPage(key)
    local id = key:match("^group:(.+)$")
    if id and not self.dirty and self.mode ~= "import" and self.mode ~= "settings" then self:showGroup(id) end
end

-- "dungeons, raids and arenas", or nil for a group with no place ticked here:
-- Forever can hold a group made for content only Retail has.
function Editor:groupPlaces(group)
    local places = {}
    for _, typeID in ipairs(ALL_TYPES) do
        if self:groupShowsIn(group, typeID) then places[#places + 1] = TYPE_PLACES[typeID] end
    end
    local last = table.remove(places)
    return last and (#places > 0 and table.concat(places, ", ") .. " and " or "") .. last
end

local function panelHiddenText(report)
    return "Not showing: " .. (PANEL_HIDDEN[report.hidden] or "the panel is hidden.")
end

-- Why the panel leaves out a group, or one of its callouts, in words.
function Editor:notShowing(group, report, reason)
    if group.manual and (reason == "manual" or reason == "collection") then
        if report.picked == "test" and addon.window:IsCollectionOpen(group.id) then
            return "Not showing: test mode is on. This collection opens when you leave it."
        end
        return "Not showing: this collection isn't open. Open it here, from the panel title's right-click menu or with /bosun open."
    elseif reason == "collection" then
        local open = self:group(report.collection)
        return ("Not showing: the panel shows the collection %s."):format(open and open.name or "you opened")
    elseif reason == "group content type" then
        local where = TYPE_PLACE[report.contentType] or "a place Bosun doesn't know"
        if report.picked == "test" then
            where = "test mode is set to " .. where
        elseif report.picked and report.picked ~= "global" then
            where = "you picked " .. instanceName(report.picked) .. " for the panel"
        else
            where = "you're in " .. where
        end
        local places = self:groupPlaces(group)
        return ("Not showing: %s, and this group %s."):format(where, places and "shows in " .. places or "has no place ticked below")
    end
    return "Not showing: " .. (NOT_SHOWING[reason] or "it doesn't match right now.")
end

-- The page's status line: how many callouts show, or the first reason none do.
function Editor:groupStatus(group, report)
    local text
    if report.shown > 0 then
        if report.hidden then
            text = panelHiddenText(report)
        else
            text = ("%s: %d of %d callout%s."):format(report.picked == "test" and "Showing in test mode" or "Showing now",
                report.shown, math.max(report.shown, report.total), report.total == 1 and "" or "s")
        end
    else
        local reason = report.group
        if not reason then
            for _, why in pairs(report.reasons) do if why == "waiting" then reason = "waiting" end end
        end
        reason = reason or report.total == 0 and "no callouts" or report.off == report.total and "all off"
            or report.picked == "test" and "test filters" or "filters"
        text = self:notShowing(group, report, reason)
        if reason == "waiting" then return text end
    end
    return text .. (report.waiting and " Changes show after combat." or "")
end

-- Why one callout on the page isn't on the panel, or that it is.
function Editor:calloutStatus(group, message)
    local report = addon.window:GroupReport(group.id)
    local reason = report.reasons[message.id]
    if reason then return self:notShowing(group, report, reason) end
    return report.hidden and panelHiddenText(report) or "Showing now."
end

-- What the page says about the panel. The panel calls this on every redraw, so
-- it does nothing while the page is hidden.
local PAGE_STATUS_TOP, PAGE_STATUS_ROOM, PAGE_BOTTOM = -26, 36, 30
function Editor:refreshPanelStatus()
    local pane = self.groupPane
    local group = self.mode == "group" and pane and self.frame:IsShown() and self:group(self.pageGroupID)
    if not group then return end
    pane.openButton:SetText(addon.window:IsCollectionOpen(group.id) and "Close on panel" or "Open on panel")
    pane.status:SetText(self:groupStatus(group, addon.window:GroupReport(group.id)))
    -- Room for two lines, so a new reason rarely moves what is below it.
    local top = PAGE_STATUS_TOP - math.max(PAGE_STATUS_ROOM, math.ceil(pane.status:GetStringHeight()) + 8)
    pane.showIn:ClearAllPoints()
    pane.showIn:SetPoint("TOPLEFT", 0, top)
    pane.list:SetHeight(FRAME_HEIGHT - 32 - 50 + top - pane.listOffset - PAGE_BOTTOM)
end

function Editor:refreshGroupPage()
    local pane, group = self.groupPane, self:group(self.pageGroupID)
    pane.title:SetText(group.name)
    pane.title:SetWidth(math.min(math.ceil(pane.title:GetUnboundedStringWidth()) + 1, 300))
    for _, option in ipairs(pane.options) do option.refresh() end
    pane.onCheck.refresh()
    pane.onCheck:SetShown(not group.manual)
    pane.openButton:SetShown(group.manual == true)
    local left = group.manual and 122 or 56
    pane.status:ClearAllPoints()
    pane.status:SetPoint("TOPLEFT", left, PAGE_STATUS_TOP - 5)
    pane.status:SetWidth(FORM_WIDTH - left)
    local count, off = self:groupCalloutCount(group)
    pane.countCaption:SetText("Callouts: " .. (count == 0 and "none" or count)
        .. (off == 0 and "" or off == count and ", all off" or ", " .. off .. " off"))
    pane.upButton:SetEnabled(self:groupNeighbor(group, -1) ~= nil)
    pane.downButton:SetEnabled(self:groupNeighbor(group, 1) ~= nil)
    pane.deleteButton:SetEnabled(count == 0)
    self:refreshPanelStatus() -- first: it sizes the list
    self:refreshPageList(group)
end

-- The page's callout list. Another group starts at the top with nothing ticked.
function Editor:refreshPageList(group)
    local pane = self.groupPane
    local sameGroup = pane.listGroupID == group.id
    pane.listGroupID = group.id
    local selected, provider = {}, CreateDataProvider()
    for _, message in ipairs(self:scopeMessages("group:" .. group.id)) do
        if sameGroup and message.kind ~= "separator" then selected[message.id] = self.pageSelection[message.id] end
        provider:Insert({ message = message })
    end
    self.pageSelection = selected
    pane.list:SetDataProvider(provider, sameGroup and ScrollBoxConstants.RetainScrollPosition or nil)
    self:refreshPageActions()
end

-- The ticked callouts, in list order, and how many could be ticked.
function Editor:selectedCallouts()
    local result, total = {}, 0
    for _, message in ipairs(self:scopeMessages("group:" .. self.pageGroupID)) do
        if message.kind ~= "separator" then
            total = total + 1
            if self.pageSelection[message.id] then result[#result + 1] = message end
        end
    end
    return result, total
end

function Editor:refreshPageActions()
    local pane, selected, total = self.groupPane, self:selectedCallouts()
    pane.selectAll:SetChecked(total > 0 and #selected == total)
    pane.selectAll:SetEnabled(total > 0)
    for _, button in ipairs(pane.actions) do button:SetEnabled(#selected > 0) end
end

function Editor:selectAllCallouts(selected)
    self.pageSelection = {}
    if selected then
        for _, message in ipairs(self:scopeMessages("group:" .. self.pageGroupID)) do self.pageSelection[message.id] = true end
    end
    self:refreshPageList(self:group(self.pageGroupID))
end

-- Insert a separator into a group: right after the selected entry when it
-- is in that group, otherwise at the end.
function Editor:addSeparator(key)
    self:guard(function()
        local list = self:scopeMessages(key)
        self:renumber(list)
        local position = #list + 1
        for index, message in ipairs(list) do
            if message.id == self.selectedID then position = index + 1 end
        end
        for index = #list, position, -1 do
            self:store():update(list[index].id, { order = index + 1 })
        end
        local scope
        if key:match("^group:") then
            scope = { kind = "global", group = key:sub(7) }
        else
            scope = { kind = "instance", instanceID = key:match("^instance:(.+)$") }
        end
        local saved = self:store():create({ kind = "separator", scope = scope, order = position })
        if saved then
            self:expandScope(key)
            self:showSeparator(saved)
            refreshRuntimeWindow()
        end
    end)
end

function Editor:refreshForm()
    local form = self.form
    local isGlobal = form.scopeKind == "global"
    self.globalRadio:SetChecked(isGlobal)
    self.instanceRadio:SetChecked(not isGlobal)
    local group = self:group(form.groupID)
    if isGlobal and not group then
        form.scopeKind = "instance"
        isGlobal = false
    end
    self.globalRadio:SetEnabled(#self:groups() > 0)
    self.groupDropdown:SetShown(isGlobal)
    self.instanceDropdown:SetShown(not isGlobal)
    regenerate(self.instanceDropdown)
    regenerate(self.groupDropdown)
    self.groupDropdown:OverrideText(group and group.name or "Choose a group")
    if form.instanceID then
        self.instanceDropdown:OverrideText(instanceName(form.instanceID))
    else
        self.instanceDropdown:OverrideText("Choose an instance")
    end
    -- A raid the journal knows can limit a callout to some of its bosses;
    -- a callout already limited always shows its list, so it can be cleared.
    local bosses = (addon.IsForever or isGlobal) and {} or self:bossChoices(form)
    self.bossDropdown:SetShown(#bosses > 0)
    if #bosses > 0 then
        regenerate(self.bossDropdown)
        local names = {}
        for _, boss in ipairs(bosses) do
            if form.bosses[boss.encounterID] then names[#names + 1] = boss.name end
        end
        self.bossDropdown:OverrideText(#names == 0 and "All bosses" or #names == 1 and names[1] or (#names .. " bosses"))
    end
    self:refreshAudience()
end

-- The bosses of an instance scope in journal order, or none when it is not
-- a raid the Encounter Journal knows.
function Editor:instanceBosses(instanceID)
    local item = instanceID ~= nil and Catalog.get(instanceID)
    if not (item and item.contentType == "raid" and item.journalID and addon.BossContext) then return {} end
    return addon.BossContext.journalBosses(item.journalID)
end

-- The Bosses menu: the instance's journal bosses, then any chosen boss the
-- journal does not list (an import, an unreadable journal), so it can be
-- seen and unticked.
function Editor:bossChoices(form)
    local choices, listed, unknown = self:instanceBosses(form.instanceID), {}, {}
    for _, boss in ipairs(choices) do listed[boss.encounterID] = true end
    for encounterID in pairs(form.bosses) do
        if not listed[encounterID] then unknown[#unknown + 1] = encounterID end
    end
    table.sort(unknown)
    for _, encounterID in ipairs(unknown) do
        choices[#choices + 1] = { name = "Unknown boss (" .. tostring(encounterID) .. ")", encounterID = encounterID }
    end
    return choices
end

-- "any Rogue", "Shadow Priest", ... for a set of class/spec entry keys.
function Editor:describeEntries(set)
    local parts = {}
    for _, entry in ipairs(partyEntries(set)) do
        local group = entry.group and Core.Filters.GROUPS[entry.group]
        if group then
            parts[#parts + 1] = group.label:sub(1, 1):lower() .. group.label:sub(2)
        elseif entry.cc then
            local cc = Core.Filters.ccByID[entry.cc]
            if cc then
                if not cc.talent then parts[#parts + 1] = cc.name
                elseif entry.state == "unselected" then parts[#parts + 1] = cc.name .. " not selected"
                else parts[#parts + 1] = cc.name .. " selected" end
            end
        elseif entry.dispel then
            local dispel = Core.Filters.dispelByID[entry.dispel]
            if dispel then
                local label = dispel.label:sub(1, 1):lower() .. dispel.label:sub(2)
                parts[#parts + 1] = entry.state == "none" and ("no " .. label) or label
            end
        elseif entry.dps then
            parts[#parts + 1] = entry.state .. " " .. entry.dps .. " DPS"
        elseif entry.classID then
            for _, class in ipairs(classes()) do
                if class.id == entry.classID then
                    if entry.specID then
                        for _, spec in ipairs(specsForClass(class.id)) do
                            if spec.id == entry.specID then parts[#parts + 1] = spec.name .. " " .. class.name end
                        end
                    else
                        parts[#parts + 1] = "any " .. class.name
                    end
                end
            end
        end
    end
    return parts
end

function Editor:roleNames()
    local names = {}
    for _, role in ipairs(ROLES) do
        if self.form.roles[role.id] then names[#names + 1] = role.label end
    end
    return names
end

function Editor:refreshAudience()
    local me, roles = self:describeEntries(self.form.me), self:roleNames()
    local usesClass, usesRole = next(self.form.me) ~= nil, next(self.form.roles) ~= nil
    local group = self.form.scopeKind == "global" and self:group(self.form.groupID)
    local byHand = group and group.manual
    regenerate(self.classSpecDropdown)
    regenerate(self.roleDropdown)
    self.classSpecDropdown:OverrideText(#me > 0 and (#me .. " selected") or "Any class / spec")
    self.roleDropdown:OverrideText(#roles > 0 and table.concat(roles, ", ") or "Any role")
    -- Role and class/spec are alternatives: choosing one locks the other.
    self.classSpecDropdown:SetEnabled(not usesRole)
    self.roleDropdown:SetEnabled(not usesClass)
    if usesClass and usesRole then
        self.audienceSummary:SetText("|cffff7f3fThis older callout needs a role and a class. Clear with X to edit.|r")
    elseif byHand then
        self.audienceSummary:SetText("Opens by hand: shown whatever my class or role")
    elseif usesClass then
        self.audienceSummary:SetText("Shown when I am: " .. table.concat(me, " or "))
    elseif usesRole then
        self.audienceSummary:SetText("Shown when my role is: " .. table.concat(roles, " or "))
    else
        self.audienceSummary:SetText("Shown to everyone")
    end

    local party = self:describeEntries(self.form.party)
    regenerate(self.partyDropdown)
    self.partyDropdown:OverrideText(#party > 0 and (#party .. " selected") or "Anyone")
    regenerate(self.partyMatchDropdown)
    self.partyMatchDropdown:OverrideText(self.form.partyMatch == "all" and "All of these" or "Any of these")
    self.partyMatchDropdown:SetEnabled(#party >= 2)
    if byHand then
        self.partySummary:SetText("Opens by hand: shown with any group")
    elseif #party > 0 then
        self.partySummary:SetText("Shown when my group has: " .. table.concat(party, self.form.partyMatch == "all" and " and " or " or "))
    else
        self.partySummary:SetText("Shown with any group")
    end
    self.clearSelf:SetEnabled(usesClass or usesRole)
    self.clearParty:SetEnabled(next(self.form.party) ~= nil)
end

function Editor:clearSelfFilters()
    if not self.form then return end
    self.form.me, self.form.roles = {}, {}
    self:refreshAudience()
    self:markDirty()
end

function Editor:clearPartyFilter()
    if not self.form then return end
    self.form.party = {}
    self:refreshAudience()
    self:markDirty()
end

function Editor:toggleSet(set, value)
    if set[value] then set[value] = nil else set[value] = true end
    self:refreshAudience()
    self:markDirty()
end

-- Validation and preview ----------------------------------------------------

-- Returns the normalized body when the whole form is valid, else nil and a reason.
function Editor:check()
    if not self.form then return nil, nil end
    local rawBody = self.messageBox.EditBox:GetText()
    local normalized, err = Core.Normalize.body(rawBody)
    if not normalized then return nil, ERROR_TEXT[err] or err, nil end
    if trim(self.labelBox:GetText()) == "" then return nil, "Enter a button label.", normalized end
    if self.form.scopeKind == "instance" and (not self.form.instanceID or tostring(self.form.instanceID):match("^category:")) then
        return nil, "Choose an instance.", normalized
    end
    local group = self:group(self.form.groupID)
    if self.form.scopeKind == "global" and not group then return nil, "Choose a group.", normalized end
    return normalized, nil, normalized
end

-- Spell links count as their {spell:ID} token for the limits, but chat and
-- the secure button see the full link. Warn when that will likely be cut.
function Editor:linkLengthWarning(normalized)
    if not (addon.ExpandLinks and tostring(normalized.body):find("{spell:", 1, true)) then return nil end
    local total = 0
    for index, line in ipairs(normalized.lines) do
        local sent = addon.ExpandLinks(line)
        if #sent > Core.Normalize.MAX_LINE_BYTES then
            return ("With its spell links, line %d is %d characters; chat will likely cut it off at %d."):format(
                index, #sent, Core.Normalize.MAX_LINE_BYTES)
        end
        total = total + #Core.Normalize.SECURE_PREFIX + #sent + (index > 1 and 1 or 0)
    end
    if total > Core.Normalize.MAX_MACROTEXT_BYTES then
        return ("With its spell links the callout is %d characters; the button may not send every line (limit %d)."):format(
            total, Core.Normalize.MAX_MACROTEXT_BYTES)
    end
end

function Editor:validate()
    if not self.form then return false end
    local valid, reason, normalized = self:check()
    self.saveButton:SetEnabled(self.dirty and valid ~= nil)
    self.revertButton:SetEnabled(self.dirty)
    self.duplicateButton:SetEnabled(self.mode == "edit")
    self.deleteButton:SetEnabled(self.mode == "edit")

    if normalized then
        local lineColor = normalized.lineCount > Core.Normalize.MAX_LINES and "|cffff5555" or ""
        self.counter:SetText(("%s%d / %d lines|r   ·   %d / %d characters"):format(
            lineColor, normalized.lineCount, Core.Normalize.MAX_LINES, #normalized.macrotext, Core.Normalize.MAX_MACROTEXT_BYTES))
        local lines = {}
        for index, line in ipairs(normalized.lines) do
            local shown = Core.Normalize.isSpacer(line) and "|cff777777(blank line)|r"
                or (addon.RenderSpellTokens and addon.RenderSpellTokens(renderMarkers(line), 14, true) or renderMarkers(line))
            if addon.RenderChatSubstitutions then shown = addon.RenderChatSubstitutions(shown) end
            lines[#lines + 1] = "|cff777777" .. index .. "|r  " .. shown
        end
        self.preview:SetText(table.concat(lines, "\n"))
    else
        local lineCount = 0
        for line in (self.messageBox.EditBox:GetText() .. "\n"):gmatch("(.-)\n") do
            if trim(line) ~= "" then lineCount = lineCount + 1 end
        end
        local over = lineCount > Core.Normalize.MAX_LINES
        self.counter:SetText(lineCount > 0 and ("%s%d / %d lines|r"):format(over and "|cffff5555" or "", lineCount, Core.Normalize.MAX_LINES) or "")
        self.preview:SetText("|cff777777Nothing to send yet.|r")
    end
    -- Errors (red) win; otherwise warn (orange) when the real spell links
    -- will likely make chat cut the message off.
    local warning = normalized and self:linkLengthWarning(normalized)
    if reason and self.dirty then
        self.errorText:SetTextColor(1, 0.35, 0.35)
        self.errorText:SetText(reason)
    elseif warning then
        self.errorText:SetTextColor(1, 0.65, 0.2)
        self.errorText:SetText(warning)
    else
        self.errorText:SetText("")
    end

    local prefixes = strippedPrefixes(self.messageBox.EditBox:GetText())
    if #prefixes > 0 then
        self.prefixNote:SetText("Removed chat prefixes: " .. table.concat(prefixes, ", ") .. " (sent to group chat automatically)")
    else
        self.prefixNote:SetText("")
    end
    self:layoutStatus()
    return valid ~= nil
end

-- The band between the message box and "Show in" holds the error line, the
-- removed-prefix note and the preview. A wrapped error or note pushes what
-- follows down, and the preview keeps only the rows that still fit, so
-- "Show in" and everything below it never move.
local STATUS_TOP, SCOPE_TOP = -207, -340
local ERROR_ROOM, PREFIX_ROOM = 15, 19

function Editor:layoutStatus()
    local form = self.formFrame
    if not form then return end
    local function textHeight(region)
        if (region:GetText() or "") == "" then return 0 end
        return math.ceil(region:GetStringHeight() or 0)
    end
    local y = STATUS_TOP
    self.errorText:ClearAllPoints()
    self.errorText:SetPoint("TOPLEFT", form, "TOPLEFT", 0, y)
    y = y - math.max(ERROR_ROOM, textHeight(self.errorText) + 3)
    self.prefixNote:ClearAllPoints()
    self.prefixNote:SetPoint("TOPLEFT", form, "TOPLEFT", 0, y)
    y = y - math.max(PREFIX_ROOM, textHeight(self.prefixNote) + 7)
    self.previewCaption:ClearAllPoints()
    self.previewCaption:SetPoint("TOPLEFT", form, "TOPLEFT", 0, y)
    self.substitutionHint:ClearAllPoints()
    self.substitutionHint:SetPoint("TOPRIGHT", form, "TOPRIGHT", 0, y - 2)
    y = y - 18
    self.preview:ClearAllPoints()
    self.preview:SetPoint("TOPLEFT", form, "TOPLEFT", 0, y)
    local _, size = self.preview:GetFont()
    local row = math.ceil((tonumber(size) or 12) * 1.15) + 3
    self.previewRows = math.max(1, math.floor((y - (SCOPE_TOP + 4)) / row))
    self.preview:SetMaxLines(self.previewRows)
end

function Editor:isValid()
    return self:check() ~= nil
end

-- Actions ------------------------------------------------------------------

function Editor:collect()
    local form = self.form
    local scope = { kind = form.scopeKind }
    if form.scopeKind == "global" then
        scope.group = form.groupID
    else
        scope.instanceID = form.instanceID
        -- Journal order; none means the whole instance.
        local bosses = {}
        for _, boss in ipairs(self:bossChoices(form)) do
            if form.bosses[boss.encounterID] then bosses[#bosses + 1] = boss.encounterID end
        end
        scope.bosses = #bosses > 0 and bosses or nil
    end
    return {
        label = trim(self.labelBox:GetText()),
        body = self.messageBox.EditBox:GetText(),
        enabled = self.enabledCheck:GetChecked() and true or false,
        sayOnRightClick = self.sayCheck:GetChecked() and true or false,
        -- "" clears (the store merges fields, so nil would keep the old icon).
        icon = self.iconValue or "",
        scope = scope,
        -- classes/specs are the pre-entry format; empty lists replace any old values.
        filters = { me = partyEntries(form.me), roles = toList(form.roles), party = partyEntries(form.party), partyMatch = form.partyMatch == "all" and "all" or nil, classes = {}, specs = {},
            hideInMythicPlus = (addon.IsForever and form.hideInMythicPlus or not addon.IsForever and self.mythicPlusCheck:GetChecked()) and true or nil },
    }
end

-- Changes made to several callouts at once. One the store refuses (a damaged
-- message) is named and left as it was.
local function reportRefused(message, err)
    addon.Print(message.label .. ": " .. (ERROR_TEXT[err] or err))
end

function Editor:setCalloutsOn(messages, on)
    for _, message in ipairs(messages) do
        local saved, err = self:store():update(message.id, { enabled = on })
        if not saved then reportRefused(message, err) end
    end
    self:renderList()
    refreshRuntimeWindow()
end

-- What a copy of a callout keeps; the store gives it a new ID and uid.
local function calloutCopy(original)
    return {
        label = original.label,
        sayOnRightClick = original.sayOnRightClick,
        icon = original.icon,
        body = original.body,
        enabled = original.enabled,
        filters = original.filters,
    }
end

-- To the end of another group or instance, in the same order. The scope is
-- new, so what belonged to the old one (its bosses) stays behind.
function Editor:sendCallouts(messages, scope, copy)
    local order, done = self:nextOrder(scopeKey({ scope = scope })), 0
    for _, message in ipairs(messages) do
        local saved, err
        if copy then
            local record = calloutCopy(message)
            record.scope, record.order = scope, order
            saved, err = self:store():create(record)
        else
            saved, err = self:store():update(message.id, { scope = scope, order = order })
        end
        if saved then order, done = order + 1, done + 1 else reportRefused(message, err) end
    end
    -- A copy changes nothing on the page, so say it was made.
    if copy and done > 0 then
        addon.Print(("Copied %d callout%s to %s."):format(done, done == 1 and "" or "s", scopeLabel({ scope = scope })))
    end
    self:renderList()
    refreshRuntimeWindow()
end

function Editor:deleteCallouts(ids)
    for _, id in ipairs(ids) do
        local message = self:store():get(id)
        if message and id == self.selectedID then
            self:finishDelete(id) -- opened in the form while the question was up
        elseif message then
            self:store():delete(id)
            if addon.ActionBar then addon.ActionBar.ForgetCallout(message.uid) end
        end
    end
    self:renderList()
    refreshRuntimeWindow()
end

-- Returns true when the form was saved.
-- Ctrl+S saves the callout being edited, like the Save button (and only when
-- it is enabled), from any of the form's inputs.
function Editor:saveShortcut(key)
    if key ~= "S" or not IsControlKeyDown() then return false end
    if not (self.formFrame and self.formFrame:IsVisible() and self.saveButton and self.saveButton:IsEnabled()) then
        return false
    end
    self:save()
    return true
end
local function saveOnCtrlS(box)
    box:HookScript("OnKeyDown", function(_, key) Editor:saveShortcut(key) end)
end

function Editor:save()
    if not self:isValid() then self:validate(); return false end
    local record = self:collect()
    local saved, err
    if self.mode == "edit" then
        local previous = self:store():get(self.selectedID)
        if previous and scopeKey(previous) ~= scopeKey(record) then
            record.order = self:nextOrder(scopeKey(record))
        end
        saved, err = self:store():update(self.selectedID, record)
    else
        record.order = self:nextOrder(scopeKey(record))
        saved, err = self:store():create(record)
    end
    if not saved then
        self.errorText:SetText(err or "Could not save.")
        return false
    end
    self.selectedID = saved.id
    self.mode = "edit"
    self:setDirty(false)
    -- A callout on an action bar keeps its macro's icon in step with edits.
    if addon.ActionBar and addon.ActionBar.SyncCallout then addon.ActionBar.SyncCallout(saved) end
    if not self:inFilter(saved) then
        self:setFilter(saved.scope.kind == "global" and scopeKey(saved) or saved.scope.instanceID)
    else
        self:renderList()
    end
    refreshRuntimeWindow()
    return true
end

-- Throw away pending edits: reload the stored callout (or a fresh form).
function Editor:discard()
    if self.mode == "edit" and self.selectedID and self:store():get(self.selectedID) then
        self:showForm("edit", self:store():get(self.selectedID))
    elseif self.mode == "new" then
        self:showForm("new")
    else
        self:setDirty(false)
    end
end

function Editor:revert()
    if self.mode == "edit" then
        self:showForm("edit", self:store():get(self.selectedID))
    else
        self:showForm("new")
    end
end

-- Run action now, or after the user saves or discards pending edits.
function Editor:guard(action, cancel)
    if not self.dirty then action(); return end
    StaticPopup_Show("BOSUN_EDITOR_UNSAVED", nil, nil, { action = action, cancel = cancel })
end

function Editor:requestLoad(message)
    if (self.mode == "edit" or self.mode == "separator") and self.selectedID == message.id then return end
    self:guard(function() self:showForm("edit", self:store():get(message.id)) end)
end

-- Opens a callout in the form and makes sure the list shows it, too.
function Editor:openCallout(message)
    self:guard(function()
        -- A search that would hide the callout is cleared.
        local query = trim(self.search:GetText()):lower()
        local text = (tostring(message.label) .. "\n" .. tostring(message.body)):lower()
        if query ~= "" and not text:find(query, 1, true) then self.search:SetText("") end
        if not self:inFilter(message) then
            self:setFilter(message.scope.kind == "global" and scopeKey(message) or message.scope.instanceID)
        end
        self:showForm("edit", self:store():get(message.id))
    end)
end

-- scopeKey (optional): "group:<id>" or "instance:<id>" to start in that group.
-- "<label> (copy)" within the label limit: whole characters, and never half
-- of a {spell:ID} or {marker} token.
local function copyLabel(label)
    local room = MAX_LABEL - #(" (copy)")
    local cut = Core.Schema.cutCharacters(label, room)
    if cut ~= label then
        local open = cut:match(".*(){")
        if open and not cut:find("}", open, true) then cut = cut:sub(1, open - 1) end
        cut = cut:match("^(.-)%s*$")
        if cut == "" then cut = Core.Schema.cutCharacters(label, room) end
    end
    return cut .. " (copy)"
end

function Editor:requestNew(scopeKey)
    self:guard(function()
        self:showForm("new")
        if scopeKey then
            if scopeKey:match("^group:") then
                self.form.scopeKind, self.form.groupID, self.form.instanceID = "global", scopeKey:sub(7), nil
            else
                self.form.scopeKind, self.form.instanceID = "instance", scopeKey:match("^instance:(.+)$")
            end
            self:refreshForm()
            self:validate()
        end
    end)
end

function Editor:duplicate()
    if self.mode ~= "edit" then return end
    self:guard(function()
        local original = self:store():get(self.selectedID)
        if not original then return end
        local key = scopeKey(original)
        local list = self:scopeMessages(key)
        self:renumber(list)
        local originalOrder = 1
        for index, message in ipairs(list) do
            if message.id == original.id then originalOrder = index end
        end
        -- Make room right after the original.
        for index = #list, originalOrder + 1, -1 do
            self:store():update(list[index].id, { order = index + 1 })
        end
        local copy = calloutCopy(original)
        copy.label, copy.scope, copy.order = copyLabel(original.label), original.scope, originalOrder + 1
        local saved = self:store():create(copy)
        if saved then
            self:showForm("edit", saved)
            refreshRuntimeWindow()
        end
    end)
end

function Editor:delete()
    if self.mode ~= "edit" then return end
    local message = self:store():get(self.selectedID)
    if not message then return end
    -- The popup formats its text, so a literal % in a label must be escaped.
    StaticPopup_Show("BOSUN_EDITOR_DELETE", (message.label:gsub("%%", "%%%%")), nil, { id = message.id })
end

function Editor:finishDelete(id)
    local deleted = self:store():get(id)
    if not deleted then return end
    local visible = self:visibleMessages()
    local nextMessage
    for index, message in ipairs(visible) do
        if message.id == id then nextMessage = visible[index + 1] or visible[index - 1] end
    end
    self:store():delete(id)
    if addon.ActionBar then addon.ActionBar.ForgetCallout(deleted.uid) end
    self:renumber(self:scopeMessages(scopeKey(deleted)))
    if id ~= self.selectedID then
        -- The user moved on while the popup was open; keep their current work.
        self:renderList()
    elseif nextMessage then
        self:showForm("edit", self:store():get(nextMessage.id))
    else
        self:showEmpty()
    end
    refreshRuntimeWindow()
end

function Editor:move(delta)
    if self.mode ~= "edit" and self.mode ~= "separator" then return end
    self:guard(function()
        local current = self:store():get(self.selectedID)
        if not current then return end
        local list = self:scopeMessages(scopeKey(current))
        self:renumber(list)
        for index, message in ipairs(list) do
            local other = list[index + delta]
            if message.id == current.id and other then
                self:store():update(message.id, { order = index + delta })
                self:store():update(other.id, { order = index })
                break
            end
        end
        self:renderList()
        refreshRuntimeWindow()
    end)
end

-- Puts a callout or separator where a drag let go of it: before or after
-- target.id, or first or last in target.key.
function Editor:place(id, target)
    self:guard(function()
        local current = self:store():get(id)
        if not current then return end
        local list = self:scopeMessages(target.key)
        local moved = scopeKey(current) ~= target.key
        if moved then
            local group = self:group(target.key:match("^group:(.+)$"))
            local scope = (group and { kind = "global", group = group.id })
                -- Bosses belong to the old instance, so they do not come along.
                or (list[1] and list[1].scope.kind == "instance" and { kind = "instance", instanceID = list[1].scope.instanceID })
            if not scope then return end
            current = self:store():update(id, { scope = scope })
            if not current then return end
        end
        local ordered, position = {}, nil
        for _, message in ipairs(list) do
            if message.id ~= id then
                ordered[#ordered + 1] = message
                if message.id == target.id then position = target.after and #ordered + 1 or #ordered end
            end
        end
        if not position then position = (target.id or target.last) and #ordered + 1 or 1 end
        table.insert(ordered, position, current)
        self:renumber(ordered)
        if moved then
            if addon.ActionBar and addon.ActionBar.SyncCallout then addon.ActionBar.SyncCallout(current) end
            -- The open form shows where the callout lives now.
            if self.selectedID == id and (self.mode == "edit" or self.mode == "separator") then
                self:showForm("edit", self:store():get(id))
            end
        end
        self:renderList()
        refreshRuntimeWindow()
    end)
end

function Editor:createGroup(name, selectForm)
    name = Core.Alerts.truncateName(trim(name or ""))
    if name == "" then return end
    for _, existing in ipairs(self:groups()) do
        if existing.name:lower() == name:lower() then
            if addon.Print then addon.Print("A group with that name already exists.") end
            return "duplicate"
        end
    end
    local groups = self:groups()
    local types = {}
    for _, contentType in ipairs(PVE_TYPES) do types[contentType] = true end
    local group = {
        id = addon.NewID("group"),
        uid = Core.Schema.newUID(),
        name = name,
        contentTypes = types,
        order = #groups,
    }
    groups[#groups + 1] = group
    if selectForm and self.form then
        self.form.scopeKind = "global"
        self.form.groupID = group.id
        self:refreshForm()
        self:markDirty()
        self:renderList()
    else
        -- Switch to the new group only once unsaved edits are dealt with;
        -- it is listed either way.
        self:renderList()
        self:guard(function()
            self:setFilter("group:" .. group.id)
            self:requestNew("group:" .. group.id)
        end)
    end
    refreshRuntimeWindow()
end

function Editor:requestGroup(selectForm)
    StaticPopup_Show("BOSUN_EDITOR_GROUP_NAME", "New group", nil, { name = "New group", selectForm = selectForm })
end

function Editor:requestRenameGroup(group)
    StaticPopup_Show("BOSUN_EDITOR_GROUP_NAME", "Rename group", nil, { groupID = group.id, name = group.name })
end

-- The positions of a group and of the one listed above (-1) or below (1) it.
-- Collections are listed apart, so each kind only moves among its own.
function Editor:groupNeighbor(group, delta)
    local groups = self:groups()
    local index
    for candidate, item in ipairs(groups) do
        if item == group then index = candidate end
    end
    local other = index and index + delta
    while other and groups[other] and (groups[other].manual == true) ~= (group.manual == true) do other = other + delta end
    if other and groups[other] then return other, index end
end

function Editor:moveGroup(group, delta)
    local groups = self:groups()
    local other, index = self:groupNeighbor(group, delta)
    if not other then return end
    groups[index], groups[other] = groups[other], group
    for position, item in ipairs(groups) do item.order = position - 1 end
    self:renderList()
    refreshRuntimeWindow()
end

-- Whether a content type is ticked. By hand and the content types exclude
-- each other: a collection shows no type ticked, and ticking one makes it
-- ordinary again.
function Editor:groupShowsIn(group, typeID)
    return not group.manual and group.contentTypes[typeID] == true
end

-- Turning it off brings back the types it had, as a group needs one.
function Editor:setGroupManual(group, manual)
    group.manual = manual or nil
    if manual then group.off = nil end
    if not manual then addon.window:CloseCollection(group.id) end
    -- The group moves to or from Collections: keep it in view.
    if manual then self.collapsedGroups[COLLECTIONS] = nil end
    self:renderList()
    if self.form then self:refreshForm() end
    refreshRuntimeWindow()
end

-- Off, a group's callouts act as if each were off, and keep their own setting.
function Editor:setGroupOff(group, off)
    group.off = off and not group.manual or nil
    self:renderList()
    refreshRuntimeWindow()
end

function Editor:toggleGroupType(group, typeID)
    if group.manual then
        group.contentTypes = { [typeID] = true }
        self:setGroupManual(group, false)
        return
    end
    local count = 0
    for _ in pairs(group.contentTypes) do count = count + 1 end
    if group.contentTypes[typeID] and count == 1 then return end
    group.contentTypes[typeID] = not group.contentTypes[typeID] or nil
    -- An "All ..." view lists groups by type.
    self:renderList()
    refreshRuntimeWindow()
end

function Editor:openGroupOnPanel(group)
    -- The gear menu stays open while Show in is changed.
    if group.manual then addon.window:SetManualScope("collection:" .. group.id) end
end

-- Callouts in a group and how many of them are off (all, when the group is),
-- not counting separators.
function Editor:groupCalloutCount(group)
    local count, off = 0, 0
    for _, message in ipairs(self:scopeMessages("group:" .. group.id)) do
        if message.kind ~= "separator" then
            count = count + 1
            if group.off or message.enabled == false then off = off + 1 end
        end
    end
    return count, off
end

function Editor:requestDeleteGroup(group)
    if self:groupCalloutCount(group) > 0 then return end
    StaticPopup_Show("BOSUN_EDITOR_GROUP_DELETE", group.name, nil, { groupID = group.id })
end

function Editor:deleteGroup(group)
    if self:groupCalloutCount(group) > 0 then return end
    -- Only separators can remain; they go with the group.
    for _, message in ipairs(self:scopeMessages("group:" .. group.id)) do self:store():delete(message.id) end
    local groups = self:groups()
    for index, candidate in ipairs(groups) do
        if candidate == group then
            table.remove(groups, index)
            break
        end
    end
    for index, candidate in ipairs(groups) do candidate.order = index - 1 end
    addon.window:CloseCollection(group.id)
    if self.filter == "group:" .. group.id then
        self:setFilter("all")
    else
        self:renderList()
    end
    if self.form and self.form.scopeKind == "global" and self.form.groupID == group.id then
        local wasDirty = self.dirty
        local message = self.selectedID and self:store():get(self.selectedID)
        if message and not wasDirty then
            self.form = self:formFromMessage(message)
        else
            -- An unsaved callout moves to the first remaining group.
            local first = self:firstGroup()
            self.form.scopeKind = first and "global" or "instance"
            self.form.groupID = first and first.id
        end
        self:refreshForm()
        self:setDirty(wasDirty)
    end
    -- A selected separator of the group went with it.
    if self.mode == "separator" and not (self.selectedID and self:store():get(self.selectedID)) then self:showEmpty() end
    refreshRuntimeWindow()
end

StaticPopupDialogs.BOSUN_EDITOR_UNSAVED = {
    text = "You have unsaved changes to this callout.",
    button1 = SAVE,
    button2 = CANCEL,
    button3 = "Discard",
    OnShow = function(dialog)
        -- Saving is only offered when the form can actually be saved.
        if dialog.GetButton1 then dialog:GetButton1():SetEnabled(Editor:isValid()) end
    end,
    OnAccept = function(_, data)
        if Editor:save() then data.action() end
    end,
    OnCancel = function(_, data) if data.cancel then data.cancel() end end,
    OnAlt = function(_, data)
        Editor:discard()
        data.action()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_EDITOR_DELETE = {
    text = "Delete the callout \"%s\"?",
    button1 = DELETE,
    button2 = CANCEL,
    OnAccept = function(_, data) Editor:finishDelete(data.id) end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_EDITOR_DELETE_SELECTED = {
    text = "Delete %s?",
    button1 = DELETE,
    button2 = CANCEL,
    OnAccept = function(_, data) Editor:deleteCallouts(data.ids) end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_EDITOR_GROUP_NAME = {
    text = "%s",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = true,
    maxLetters = 40,
    OnShow = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        if box then
            box:SetText(data.name or "New group")
            box:HighlightText()
            box:SetFocus()
        end
    end,
    OnAccept = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        local group = data and data.groupID and Editor:group(data.groupID)
        if group then
            local name = Core.Alerts.truncateName(trim(box and box:GetText() or ""))
            if name ~= "" then
                for _, existing in ipairs(Editor:groups()) do
                    if existing ~= group and existing.name:lower() == name:lower() then
                        if addon.Print then addon.Print("A group with that name already exists.") end
                        return true
                    end
                end
                group.name = name
                Editor:renderList()
                refreshRuntimeWindow()
            end
        else
            -- A taken name keeps the popup open with the typed text.
            return Editor:createGroup(box and box:GetText() or "", data and data.selectForm) == "duplicate"
        end
    end,
    EditBoxOnEnterPressed = function(editBox, data)
        local dialog = editBox:GetParent()
        if not StaticPopupDialogs.BOSUN_EDITOR_GROUP_NAME.OnAccept(dialog, data) then dialog:Hide() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_LAYOUT_NAME = {
    text = "%s",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = true,
    maxLetters = 64,
    OnShow = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        if box then box:SetText(data.name or ""); box:HighlightText(); box:SetFocus() end
    end,
    OnAccept = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        local name = trim(box and box:GetText() or "")
        if name ~= "" and data and data.onAccept then data.onAccept(name) end
    end,
    EditBoxOnEnterPressed = function(editBox, data)
        local dialog = editBox:GetParent()
        StaticPopupDialogs.BOSUN_LAYOUT_NAME.OnAccept(dialog, data)
        dialog:Hide()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_EDITOR_GROUP_DELETE = {
    text = "Delete the group \"%s\"?",
    button1 = DELETE,
    button2 = CANCEL,
    OnAccept = function(_, data) local group = data and data.groupID and Editor:group(data.groupID); if group then Editor:deleteGroup(group) end end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

-- Construction -------------------------------------------------------------

local function makeButton(parent, text, width)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 22)
    button:SetText(text)
    return button
end

local function makeCaption(parent, text)
    local caption = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    caption:SetText(text)
    return caption
end

local function makeNote(parent, fontObject)
    local note = parent:CreateFontString(nil, "OVERLAY", fontObject or "GameFontHighlightSmall")
    note:SetJustifyH("LEFT")
    return note
end

local function makeCheck(parent, text)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    check.label:SetPoint("LEFT", check, "RIGHT", 1, 0)
    check.label:SetText(text)
    return check
end

local function makeRadio(parent, text)
    local radio = CreateFrame("CheckButton", nil, parent, "UIRadioButtonTemplate")
    radio.label = radio:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    radio.label:SetPoint("LEFT", radio, "RIGHT", 4, 0)
    radio.label:SetText(text)
    return radio
end

-- Same arrow art as the list's scroll bar.
local function makeArrowButton(parent, up)
    local button = CreateFrame("Button", nil, parent)
    button:SetSize(20, 18)
    local base = up and "minimal-scrollbar-arrow-top" or "minimal-scrollbar-arrow-bottom"
    button:SetNormalAtlas(base)
    button:SetPushedAtlas(base .. "-down")
    button:SetHighlightAtlas(base .. "-over")
    button:SetDisabledAtlas(base)
    local disabled = button:GetDisabledTexture()
    if disabled then disabled:SetDesaturated(true); disabled:SetAlpha(0.4) end
    return button
end

-- A small X that resets one filter section.
local function makeClearButton(parent, tooltip, onClick)
    local button = CreateFrame("Button", nil, parent, "UIPanelCloseButton")
    button:SetSize(22, 22)
    button:SetScript("OnClick", onClick)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(tooltip)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return button
end

local function makeDropdown(parent, width, generator)
    local dropdown = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dropdown:SetWidth(width)
    dropdown:SetupMenu(addon.CappedMenu(generator))
    return dropdown
end

-- Hooked, not set, so templates keep their own hover visuals.
local function withTooltip(frame, text)
    frame:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(type(text) == "function" and text() or text, nil, nil, nil, nil, true)
        GameTooltip:Show()
    end)
    frame:HookScript("OnLeave", function() GameTooltip:Hide() end)
end

local function buildBrowsePane(frame)
    Editor.search = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
    Editor.search:SetPoint("TOPLEFT", 24, -32)
    Editor.search:SetSize(LIST_WIDTH - 6, 22)
    if Editor.search.Instructions then Editor.search.Instructions:SetText("Search callouts") end
    Editor.search:HookScript("OnTextChanged", function() Editor:renderList() end)

    Editor.filterDropdown = makeDropdown(frame, LIST_WIDTH + 14, function(_, root)
        local function isSelected(value) return Editor.filter == value end
        local function setSelected(value)
            local category = type(value) == "string" and value:match("^category:(.+)$")
            Editor.categoryTitle = category and Editor.categoryTitles and Editor.categoryTitles[category] or nil
            Editor:setFilter(value)
        end
        root:CreateRadio("All callouts", isSelected, setSelected, "all")
        local ordinary, collections = splitGroups(Editor:groups())
        local function addGroup(group) root:CreateRadio(group.name, isSelected, setSelected, "group:" .. group.id) end
        for _, group in ipairs(ordinary) do addGroup(group) end
        local here = currentInstanceID()
        if here then root:CreateRadio("This instance: " .. instanceName(here), isSelected, setSelected, here) end
        root:CreateDivider()
        Editor:addInstanceMenu(root, isSelected, setSelected, Editor:instanceCounts(), true)
        addCollectionEntries(root, collections, addGroup)
        root:CreateDivider()
        root:CreateButton("New group...", function() Editor:requestGroup() end)
    end)
    Editor.filterDropdown:SetPoint("TOPLEFT", 16, -60)

    -- One button that alternates: "Expand all" first, then "Collapse all".
    -- It sits in the footer, opposite New, with the arrows centered between.
    local FOOTER_GAP = 54
    local footerWidth = (LIST_WIDTH - FOOTER_GAP) / 2
    Editor.expandToggleButton = makeButton(frame, "Expand all", footerWidth)
    Editor.expandToggleButton:SetScript("OnClick", function(self)
        local expand = not Editor.allExpanded
        Editor:setAllCollapsed(not expand)
        Editor.allExpanded = expand
        self:SetText(expand and "Collapse all" or "Expand all")
    end)

    Editor.scrollBox = CreateFrame("Frame", nil, frame, "WowScrollBoxList")
    Editor.scrollBox:SetPoint("TOPLEFT", 18, -90)
    Editor.scrollBox:SetSize(LIST_WIDTH, FRAME_HEIGHT - 90 - 52)
    local scrollBar = CreateFrame("EventFrame", nil, frame, "MinimalScrollBar")
    scrollBar:SetPoint("TOPLEFT", Editor.scrollBox, "TOPRIGHT", 6, 0)
    scrollBar:SetPoint("BOTTOMLEFT", Editor.scrollBox, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementInitializer("Button", initializeRow)
    view:SetElementExtent(22)
    ScrollUtil.InitScrollBoxListWithScrollBar(Editor.scrollBox, scrollBar, view)
    Editor.listScrollBar = scrollBar

    Editor.emptyList = makeNote(frame, "GameFontDisableSmall")
    Editor.emptyList:SetPoint("TOP", Editor.scrollBox, "TOP", 0, -20)
    Editor.emptyList:SetText("No callouts match.")

    local newButton = makeButton(frame, "New", footerWidth)
    newButton:SetPoint("BOTTOMLEFT", 18, 16)
    Editor.expandToggleButton:SetPoint("LEFT", newButton, "RIGHT", FOOTER_GAP, 0)
    newButton:SetScript("OnClick", function() Editor:requestNew() end)
    Editor.newButton = newButton

    Editor.upButton = makeArrowButton(frame, true)
    -- 6 + 20 + 2 + 20 + 6 fills FOOTER_GAP, so the arrows are centered.
    Editor.upButton:SetPoint("LEFT", newButton, "RIGHT", 6, 0)
    Editor.upButton:SetScript("OnClick", function() Editor:move(-1) end)
    Editor.downButton = makeArrowButton(frame, false)
    Editor.downButton:SetPoint("LEFT", Editor.upButton, "RIGHT", 2, 0)
    Editor.downButton:SetScript("OnClick", function() Editor:move(1) end)
    local function moveTip(direction)
        return function()
            local message = Editor.selectedID and Editor:store():get(Editor.selectedID)
            return ("Move %s within %s"):format(direction, message and scopeLabel(message) or "its group")
        end
    end
    withTooltip(Editor.upButton, moveTip("up"))
    withTooltip(Editor.downButton, moveTip("down"))
end

function Editor:setBrowsePaneShown(shown)
    local frames = {
        self.search,
        self.filterDropdown,
        self.expandToggleButton,
        self.scrollBox,
        self.listScrollBar,
        self.emptyList,
        self.newButton,
        self.upButton,
        self.downButton,
    }
    for _, frame in ipairs(frames) do
        if frame then frame:SetShown(shown) end
    end
    -- Expand all only exists for views with several blocks.
    if self.expandToggleButton then self.expandToggleButton:SetShown(shown and self:groupedFilter()) end
end

local function buildMessageSection(form)
    local caption = makeCaption(form, "Message")
    caption:SetPoint("TOPLEFT", 0, -80)

    Editor.abilityButton = makeButton(form, "Insert ability…", 110)
    Editor.abilityButton:SetPoint("TOPLEFT", 67, -77)
    Editor.abilityButton:SetScript("OnClick", function() addon.OpenAbilityPicker(Editor, Editor.frame) end)
    Editor.spellIndexNote = makeNote(form, "GameFontDisableSmall")
    Editor.spellIndexNote:SetPoint("LEFT", Editor.abilityButton, "RIGHT", 5, 0)
    Editor.spellIndexNote:SetWordWrap(false)
    Editor.spellIndexNote:SetJustifyH("LEFT")

    -- Marker bar, right-aligned on the caption line.
    local previous
    for index = #MARKERS, 1, -1 do
        local marker = MARKERS[index]
        local button = CreateFrame("Button", nil, form)
        button:SetSize(18, 18)
        if previous then button:SetPoint("RIGHT", previous, "LEFT", -4, 0) else button:SetPoint("TOPRIGHT", form, "TOPRIGHT", -2, -77) end
        button:SetNormalTexture("Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. marker.icon)
        button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        button:SetScript("OnClick", function()
            Editor.messageBox.EditBox:SetFocus()
            Editor.messageBox.EditBox:Insert("{" .. marker.token .. "}")
            Editor:markDirty()
        end)
        withTooltip(button, "Insert {" .. marker.token .. "}")
        previous = button
    end
    -- The progress note ends before the marker bar, however wide the font.
    Editor.spellIndexNote:SetPoint("RIGHT", previous, "LEFT", -6, 0)

    Editor.messageBox = CreateFrame("ScrollFrame", nil, form, "InputScrollFrameTemplate")
    Editor.messageBox:SetPoint("TOPLEFT", 6, -104)
    Editor.messageBox:SetSize(FORM_WIDTH - 12, 80)
    Editor.messageBox.EditBox:SetWidth(FORM_WIDTH - 30)
    Editor.messageBox.EditBox:SetFontObject("ChatFontNormal")
    Editor.messageBox.EditBox:HookScript("OnEditFocusGained", function(box) Editor.lastSpellBox = box end)
    if Editor.messageBox.CharCount then Editor.messageBox.CharCount:Hide() end
    -- Hook, not replace: the template's handler keeps the box scrolled to the cursor.
    Editor.messageBox.EditBox:HookScript("OnTextChanged", function(_, userInput)
        if userInput then Editor:markDirty() else Editor:validate() end
    end)
    attachUndo(Editor.messageBox.EditBox, function() Editor:markDirty() end)
    saveOnCtrlS(Editor.messageBox.EditBox)
    attachVisualLineNavigation(Editor.messageBox.EditBox)

    local spellHint = makeNote(form, "GameFontDisableSmall")
    spellHint:SetPoint("TOPRIGHT", form, "TOPRIGHT", 0, -192)
    spellHint:SetText("Shift-click or drag to link a spell")
    spellHint:SetJustifyH("RIGHT")
    spellHint:SetWordWrap(false)
    Editor.spellHint = spellHint
    Editor.messageBox.EditBox:SetScript("OnReceiveDrag", function(self)
        local kind, id = cursorSpellOrItem()
        if kind == "spell" then ClearCursor(); Editor:insertSpell(self, id) end
    end)
    Editor.messageBox:SetScript("OnReceiveDrag", function()
        local kind, id = cursorSpellOrItem()
        if kind == "spell" then ClearCursor(); Editor:insertSpell(Editor.messageBox.EditBox, id) end
    end)
    Editor.messageBox.EditBox:HookScript("OnMouseDown", function(self)
        local kind, id = cursorSpellOrItem()
        if kind == "spell" then ClearCursor(); Editor:insertSpell(self, id) end
    end)

    Editor.counter = makeNote(form, "GameFontDisableSmall")
    Editor.counter:SetPoint("TOPLEFT", 0, -192)
    -- The hint gets the room the count leaves, so the two never overlap.
    spellHint:SetPoint("TOPLEFT", Editor.counter, "TOPRIGHT", 12, 0)
    Editor.errorText = makeNote(form)
    Editor.errorText:SetPoint("TOPLEFT", 0, -207)
    Editor.errorText:SetWidth(FORM_WIDTH)
    Editor.errorText:SetTextColor(1, 0.35, 0.35)
    Editor.prefixNote = makeNote(form, "GameFontDisableSmall")
    Editor.prefixNote:SetPoint("TOPLEFT", 0, -222)
    Editor.prefixNote:SetWidth(FORM_WIDTH)

    local previewCaption = makeCaption(form, "Preview")
    previewCaption:SetPoint("TOPLEFT", 0, -241)
    Editor.previewCaption = previewCaption
    -- The game fills these in from the current target, focus or mouseover when sending.
    Editor.substitutionHint = makeNote(form, "GameFontDisableSmall")
    Editor.substitutionHint:SetPoint("TOPRIGHT", form, "TOPRIGHT", 0, -243)
    Editor.substitutionHint:SetText("%t target name   %f focus   %m mouseover")
    Editor.preview = makeNote(form)
    Editor.preview:SetPoint("TOPLEFT", 0, -259)
    Editor.preview:SetWidth(FORM_WIDTH)
    Editor.preview:SetSpacing(3)
end

local function buildScopeSection(form)
    local caption = makeCaption(form, "Show in")
    caption:SetPoint("TOPLEFT", 0, SCOPE_TOP)
    Editor.showInCaption = caption

    Editor.globalRadio = makeRadio(form, "Group")
    Editor.globalRadio:SetPoint("TOPLEFT", 0, -358)
    Editor.globalRadio:SetScript("OnClick", function()
        Editor.form.scopeKind = "global"
        -- No group chosen yet (or it was deleted): start with the first one.
        if not (Editor.form.groupID and Editor:group(Editor.form.groupID)) then
            local first = Editor:firstGroup() or Editor:groups()[1]
            Editor.form.groupID = first and first.id
        end
        Editor:refreshForm()
        Editor:markDirty()
    end)
    Editor.instanceRadio = makeRadio(form, "Instance")
    Editor.instanceRadio:SetPoint("TOPLEFT", 230, -358)
    Editor.instanceRadio:SetScript("OnClick", function()
        Editor.form.scopeKind = "instance"
        Editor:refreshForm()
        Editor:markDirty()
    end)

    Editor.instanceDropdown = makeDropdown(form, 300, function(_, root)
        Editor:addInstanceMenu(root,
            function(id) return Editor.form and Editor.form.instanceID == id end,
            function(id)
                if Editor.form.instanceID ~= id then Editor.form.bosses = {} end
                Editor.form.instanceID = id
                Editor:refreshForm()
                Editor:markDirty()
            end,
            Editor:instanceCounts())
    end)
    Editor.instanceDropdown:SetPoint("TOPLEFT", 0, -382)
    Editor.bossDropdown = makeDropdown(form, 170, function(_, root)
        if not Editor.form then return end
        root:CreateRadio("All bosses",
            function() return next(Editor.form.bosses) == nil end,
            function()
                Editor.form.bosses = {}
                Editor:refreshForm()
                Editor:markDirty()
            end)
        root:CreateDivider()
        for _, boss in ipairs(Editor:bossChoices(Editor.form)) do
            root:CreateCheckbox(boss.name,
                function(id) return Editor.form and Editor.form.bosses[id] == true end,
                function(id)
                    Editor.form.bosses[id] = not Editor.form.bosses[id] or nil
                    Editor:refreshForm()
                    Editor:markDirty()
                end,
                boss.encounterID)
        end
    end)
    Editor.bossDropdown:SetPoint("LEFT", Editor.instanceDropdown, "RIGHT", 10, 0)
    Editor.bossDropdown:Hide()
    withTooltip(Editor.bossDropdown, "Show this callout only while one of these bosses may be next: "
        .. "Bosun narrows that by map floor, room and kills between pulls, and shows all when unsure.")
    Editor.groupDropdown = makeDropdown(form, 300, function(_, root)
        local ordinary, collections = splitGroups(Editor:groups())
        local function addGroup(group)
            root:CreateRadio(group.name,
                function(id) return Editor.form and Editor.form.groupID == id end,
                function(id)
                    Editor.form.groupID = id
                    Editor:refreshForm()
                    Editor:markDirty()
                end,
                group.id)
        end
        for _, group in ipairs(ordinary) do addGroup(group) end
        addCollectionEntries(root, collections, addGroup)
        root:CreateDivider()
        root:CreateButton("New group...", function() Editor:requestGroup(true) end)
    end)
    Editor.groupDropdown:SetPoint("TOPLEFT", 0, -382)
end

local GRAY = "|cff9d9d9d"

-- Filter tooltips share one layout so long lists scan quickly: a short
-- description, gold headings over "<class>  <spell>" rows (class colour, white
-- spell, grey note), then a grey footer.
local function renderTooltip(tooltip, layout)
    if type(GameTooltip_SetTitle) == "function" then GameTooltip_SetTitle(tooltip, layout.title) end
    local addLine, addDouble, addBlank = GameTooltip_AddColoredLine, GameTooltip_AddColoredDoubleLine, GameTooltip_AddBlankLineToTooltip
    if type(addLine) ~= "function" then return end
    local function blank() if type(addBlank) == "function" then addBlank(tooltip) end end
    if layout.description then addLine(tooltip, layout.description, HIGHLIGHT_FONT_COLOR, true) end
    for _, section in ipairs(layout.sections or {}) do
        if #section.rows > 0 then
            blank()
            if section.heading then addLine(tooltip, section.heading, NORMAL_FONT_COLOR) end
            for _, row in ipairs(section.rows) do
                local right = row.text .. (row.note and ("  " .. GRAY .. row.note .. "|r") or "")
                if type(addDouble) == "function" then
                    addDouble(tooltip, row.class, right, row.color or HIGHLIGHT_FONT_COLOR, HIGHLIGHT_FONT_COLOR)
                else
                    addLine(tooltip, row.class .. ": " .. right, HIGHLIGHT_FONT_COLOR)
                end
            end
        end
    end
    if layout.footer then
        blank()
        addLine(tooltip, layout.footer, GRAY_FONT_COLOR, true)
    end
end

local function classRows()
    local info = {}
    for _, class in ipairs(classes()) do
        local color = class.file and ((C_ClassColor and C_ClassColor.GetClassColor and C_ClassColor.GetClassColor(class.file))
            or (RAID_CLASS_COLORS and RAID_CLASS_COLORS[class.file]))
        info[class.id] = { name = class.name, color = color }
    end
    return function(classID, text, note)
        local class = info[classID]
        return class and { class = class.name, color = class.color, text = text, note = note } or nil
    end
end

local function sortRows(rows)
    table.sort(rows, function(a, b)
        if a.class ~= b.class then return a.class < b.class end
        return a.text < b.text
    end)
    return rows
end

-- "Restoration", "Holy/Discipline", or "not Restoration" when only one spec is left out.
local function specNote(classID, specIDs)
    if not specIDs then return nil end
    local picked, missing = {}, {}
    for _, spec in ipairs(specsForClass(classID)) do
        local listed = false
        for _, specID in ipairs(specIDs) do if specID == spec.id then listed = true end end
        if listed then picked[#picked + 1] = spec.name else missing[#missing + 1] = spec.name end
    end
    if #picked == 0 then return nil end
    if #missing == 1 and #picked > 1 then return "not " .. missing[1] end
    return table.concat(picked, "/")
end

local function hardCCTooltip()
    local group = Core.Filters.GROUPS.hardcc
    local row = classRows()
    local always, talent, other = {}, {}, {}
    for _, cc in ipairs(Core.Filters.CC) do
        local list = not cc.common and other or (cc.talent and talent or always)
        list[#list + 1] = row(cc.classID, cc.name, cc.limit)
    end
    return {
        title = group.label,
        description = group.description,
        sections = {
            { heading = "Always available", rows = always },
            { heading = "Talent required", rows = talent },
            { heading = "Not included (pick these individually)", rows = other },
        },
        footer = "Teammates' talents count once they are inspected (in range, out of combat).",
    }
end
Editor.hardCCTooltip = hardCCTooltip

local function dispelTooltip(dispel, forPlayer)
    local row = classRows()
    local always, talent, excluded = {}, {}, {}
    local function add(ability, name, note, isTalent)
        local list = isTalent and talent or always
        list[#list + 1] = row(ability.classID, name, note)
    end
    -- A class's healer and non-healer versions of a dispel share one row.
    local forms, formOrder = {}, {}
    for _, ability in ipairs(Core.Filters.ABILITIES) do
        if ability.removes[dispel.id] then
            if ability.form then
                local key = ability.classID .. ":" .. ability.form
                if not forms[key] then
                    forms[key] = { ability = ability }
                    formOrder[#formOrder + 1] = forms[key]
                end
                if ability.talent then forms[key].talent = true end
            else
                local spec = specNote(ability.classID, ability.specs)
                local note = spec and ability.note and (spec .. ", " .. ability.note) or spec or ability.note
                add(ability, ability.name, note, ability.talent)
            end
        end
    end
    for _, form in ipairs(formOrder) do add(form.ability, form.ability.form, nil, form.talent) end
    for _, item in ipairs(dispel.excluded or {}) do excluded[#excluded + 1] = row(item.classID, item.name, item.note) end
    return {
        title = dispel.label,
        description = dispel.description,
        sections = {
            { heading = "Always available", rows = sortRows(always) },
            { heading = "Talent required", rows = sortRows(talent) },
            { heading = "Not counted", rows = excluded },
        },
        footer = forPlayer and "Uses your current talents."
            or "Teammates count once they are inspected (in range, out of combat). \"No one can\" waits until everyone is known.",
    }
end
Editor.dispelTooltip = dispelTooltip

-- Hard CC and dispels first, then a Class/spec submenu holding one submenu per
-- class, each with "Any <class>" and one entry per spec.
local function addClassSpecMenu(root, set, forPlayer)
    local function isSelected(key) return set[key] == true end
    local function toggle(key) Editor:toggleSet(set, key) end
    local hardCC = root:CreateButton("Hard CC")
    local group = Core.Filters.GROUPS.hardcc
    if group then
        local checkbox = hardCC:CreateCheckbox(group.label, isSelected, toggle, partyKey(nil, nil, "hardcc"))
        if checkbox and type(checkbox.SetTooltip) == "function" then
            checkbox:SetTooltip(function(tooltip) renderTooltip(tooltip, hardCCTooltip()) end)
        end
    end
    hardCC:CreateDivider()
    local classNames = {}
    for _, class in ipairs(classes()) do classNames[class.id] = class.name end
    local function setCCTooltip(submenu, cc)
        if not submenu or type(submenu.SetTooltip) ~= "function" then return end
        submenu:SetTooltip(function(tooltip)
            renderTooltip(tooltip, {
                title = cc.name,
                description = cc.limit and ("Limited to " .. cc.limit),
                sections = { { rows = { classRows()(cc.classID, cc.talent and "Talent required" or "Always available") } } },
            })
        end)
    end
    for _, cc in ipairs(Core.Filters.CC) do
        local className = classNames[cc.classID]
        if className then
            local label = cc.name .. " (" .. className .. ")"
            if cc.talent then
                local submenu = hardCC:CreateButton(label)
                setCCTooltip(submenu, cc)
                submenu:CreateCheckbox("Talent selected", isSelected, toggle, partyKey(nil, nil, nil, cc.id, "selected"))
                submenu:CreateCheckbox("Talent not selected", isSelected, toggle, partyKey(nil, nil, nil, cc.id, "unselected"))
            else
                -- A baseline CC has a single choice, so it is a checkbox, not a submenu.
                setCCTooltip(hardCC:CreateCheckbox(label, isSelected, toggle, partyKey(nil, nil, nil, cc.id, "selected")), cc)
            end
        end
    end
    local function setDispelTooltip(submenu, dispel)
        if not submenu or type(submenu.SetTooltip) ~= "function" then return end
        submenu:SetTooltip(function(tooltip) renderTooltip(tooltip, dispelTooltip(dispel, forPlayer)) end)
    end
    for _, dispel in ipairs(Core.Filters.DISPELS) do
        local submenu = root:CreateButton(dispel.label)
        setDispelTooltip(submenu, dispel)
        submenu:CreateCheckbox(forPlayer and "I can" or "Someone can", isSelected, toggle, partyKey(nil, nil, nil, nil, "any", dispel.id))
        submenu:CreateCheckbox(forPlayer and "I can't" or "No one can", isSelected, toggle, partyKey(nil, nil, nil, nil, "none", dispel.id))
    end
    if not forPlayer then
        local makeup = root:CreateButton("Group makeup")
        for _, choice in ipairs({
            { "Any caster DPS", "caster", "any" }, { "Only caster DPS", "caster", "only" },
            { "Any melee DPS", "melee", "any" }, { "Only melee DPS", "melee", "only" },
        }) do
            local checkbox = makeup:CreateCheckbox(choice[1], isSelected, toggle, partyKey(nil, nil, nil, nil, choice[3], nil, choice[2]))
            if checkbox and type(checkbox.SetTooltip) == "function" then
                checkbox:SetTooltip(function(tooltip)
                    renderTooltip(tooltip, {
                        title = choice[1],
                        description = "Caster means ranged DPS, including hunters except Survival. Tanks and healers do not count; you count when you are DPS.",
                        footer = '"Only" needs every member\'s role and spec to be known. Specs are read by inspecting players out of combat.',
                    })
                end)
            end
        end
    end
    root:CreateDivider()
    -- Classes sit in their own submenu so the special selectors stay short.
    local classMenu = root:CreateButton(addon.IsForever and "Class" or "Class/spec")
    for _, class in ipairs(classes()) do
        if addon.IsForever then
            classMenu:CreateCheckbox(class.name, isSelected, toggle, partyKey(class.id, nil))
        else
            local submenu = classMenu:CreateButton(class.name)
            submenu:CreateCheckbox("Any " .. class.name, isSelected, toggle, partyKey(class.id, nil))
            local specs = specsForClass(class.id)
            if #specs > 0 then submenu:CreateDivider() end
            for _, spec in ipairs(specs) do
                submenu:CreateCheckbox(spec.name .. " " .. class.name, isSelected, toggle, partyKey(class.id, spec.id))
            end
        end
    end
end

local function buildAudienceSection(form)
    local caption = makeCaption(form, "When I am…")
    caption:SetPoint("TOPLEFT", 0, -426)
    Editor.audienceCaption = caption
    Editor.clearSelf = makeClearButton(form, "Clear: anyone", function() Editor:clearSelfFilters() end)
    Editor.clearSelf:SetPoint("LEFT", caption, "RIGHT", 4, 0)

    Editor.classSpecDropdown = makeDropdown(form, 250, function(_, root)
        if Editor.form then addClassSpecMenu(root, Editor.form.me, true) end
    end)
    Editor.classSpecDropdown:SetPoint("TOPLEFT", 0, -444)
    withTooltip(Editor.classSpecDropdown, function()
        if Editor.form and next(Editor.form.roles) then return "Clear the role to choose a class or spec instead." end
        return "Show this callout only when I am one of these classes or specs."
    end)

    local orText = makeNote(form, "GameFontDisableSmall")
    orText:SetPoint("LEFT", Editor.classSpecDropdown, "RIGHT", 10, 0)
    orText:SetText("or")

    Editor.roleDropdown = makeDropdown(form, 180, function(_, root)
        for _, role in ipairs(ROLES) do
            root:CreateCheckbox(role.label,
                function(id) return Editor.form and Editor.form.roles[id] == true end,
                function(id) Editor:toggleSet(Editor.form.roles, id) end,
                role.id)
        end
    end)
    Editor.roleDropdown:SetPoint("LEFT", orText, "RIGHT", 10, 0)
    withTooltip(Editor.roleDropdown, function()
        if Editor.form and next(Editor.form.me) then return "Clear the class/spec choice to choose a role instead." end
        return "Show this callout only when my assigned role is one of these."
    end)

    Editor.audienceSummary = makeNote(form, "GameFontDisableSmall")
    Editor.audienceSummary:SetPoint("TOPLEFT", 0, -474)
    Editor.audienceSummary:SetWidth(FORM_WIDTH)
    Editor.audienceSummary:SetMaxLines(3)
    Editor.audienceSummaryTooltip = CreateFrame("Button", nil, form)
    Editor.audienceSummaryTooltip:SetPoint("TOPLEFT", Editor.audienceSummary, "TOPLEFT")
    Editor.audienceSummaryTooltip:SetPoint("BOTTOMRIGHT", Editor.audienceSummary, "BOTTOMRIGHT")
    withTooltip(Editor.audienceSummaryTooltip, function() return Editor.audienceSummary:GetText() end)

    -- Other group members.
    local partyCaption = makeCaption(form, "When my group has…")
    -- Below the audience summary, however many lines it wraps to.
    partyCaption:SetPoint("TOPLEFT", Editor.audienceSummary, "BOTTOMLEFT", 0, -12)
    Editor.partyCaption = partyCaption
    Editor.clearParty = makeClearButton(form, "Clear: any group", function() Editor:clearPartyFilter() end)
    Editor.clearParty:SetPoint("LEFT", partyCaption, "RIGHT", 4, 0)

    Editor.partyDropdown = makeDropdown(form, 310, function(_, root)
        if Editor.form then addClassSpecMenu(root, Editor.form.party, false) end
    end)
    Editor.partyDropdown:SetPoint("TOPLEFT", partyCaption, "BOTTOMLEFT", 0, -6)

    Editor.partyMatchDropdown = makeDropdown(form, 150, function(_, root)
        root:CreateRadio("Any of these", function() return Editor.form and Editor.form.partyMatch ~= "all" end, function()
            Editor.form.partyMatch = nil
            Editor:refreshAudience()
            Editor:markDirty()
        end)
        root:CreateRadio("All of these", function() return Editor.form and Editor.form.partyMatch == "all" end, function()
            Editor.form.partyMatch = "all"
            Editor:refreshAudience()
            Editor:markDirty()
        end)
    end)
    Editor.partyMatchDropdown:SetPoint("LEFT", Editor.partyDropdown, "RIGHT", 10, 0)
    withTooltip(Editor.partyMatchDropdown, "Any of these: shown when at least one matches. All of these: shown only when every one matches.")

    Editor.partySummary = makeNote(form, "GameFontDisableSmall")
    Editor.partySummary:SetPoint("TOPLEFT", Editor.partyDropdown, "BOTTOMLEFT", 0, -4)
    Editor.partySummary:SetWidth(FORM_WIDTH)
    Editor.partySummary:SetWordWrap(false)
    Editor.partySummary:SetMaxLines(1)
    Editor.partySummaryTooltip = CreateFrame("Button", nil, form)
    Editor.partySummaryTooltip:SetPoint("TOPLEFT", Editor.partySummary, "TOPLEFT")
    Editor.partySummaryTooltip:SetPoint("BOTTOMRIGHT", Editor.partySummary, "BOTTOMRIGHT")
    withTooltip(Editor.partySummaryTooltip, function()
        return Editor.partySummary:GetText()
    end)
end

local function buildFooter(form)
    Editor.saveButton = makeButton(form, "Save", 80)
    Editor.saveButton:SetPoint("BOTTOMLEFT", Editor.frame, "BOTTOMLEFT", FORM_LEFT, 16)
    Editor.saveButton:SetScript("OnClick", function() Editor:save() end)
    Editor.revertButton = makeButton(form, "Revert", 80)
    Editor.revertButton:SetPoint("LEFT", Editor.saveButton, "RIGHT", 6, 0)
    Editor.revertButton:SetScript("OnClick", function() Editor:revert() end)

    Editor.deleteButton = makeButton(form, "Delete", 80)
    Editor.deleteButton:SetPoint("BOTTOMRIGHT", Editor.frame, "BOTTOMRIGHT", -20, 16)
    Editor.deleteButton:SetScript("OnClick", function() Editor:delete() end)
    Editor.duplicateButton = makeButton(form, "Duplicate", 90)
    Editor.duplicateButton:SetPoint("RIGHT", Editor.deleteButton, "LEFT", -6, 0)
    Editor.duplicateButton:SetScript("OnClick", function() Editor:duplicate() end)
end


-- Settings page -------------------------------------------------------------
-- Replaces the edit pane. Look, visibility and roles belong to the active
-- layout; cooldowns are account-wide.

local function makeNumberBox(parent, label, suffix, minimum, maximum, get, set)
    local text = makeNote(parent, "GameFontHighlightSmall")
    text:SetText(label)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetSize(44, 20)
    box:SetAutoFocus(false)
    box:SetNumeric(false)
    box:SetJustifyH("CENTER")
    box:SetPoint("LEFT", text, "RIGHT", 8, 0)
    local unit = makeNote(parent, "GameFontDisableSmall")
    unit:SetPoint("LEFT", box, "RIGHT", 6, 0)
    unit:SetText(suffix or "")
    local function commit()
        local value = tonumber(box:GetText())
        if value then set(math.max(minimum, math.min(maximum, value))) end
        box:SetText(tostring(get()))
        box:ClearFocus()
    end
    box:SetScript("OnEnterPressed", commit)
    box:SetScript("OnEditFocusLost", commit)
    box:SetScript("OnEscapePressed", function(self) self:SetText(tostring(get())); self:ClearFocus() end)
    box.refresh = function() box:SetText(tostring(get())) end
    text.box = box
    text.extraFrames = { box, unit }
    return text
end

local function makeOption(parent, label, get, set)
    local check = makeCheck(parent, label)
    check:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    check.refresh = function() check:SetChecked(get()) end
    return check
end

local function sectionTitle(parent, text, y)
    local caption = makeCaption(parent, text)
    caption:SetPoint("TOPLEFT", 0, y)
    return caption
end

-- Only the visible tab is refreshed (rebuilding every tab's menus, incl. the
-- long font and sound lists, made dragging controls lag); showSettingsTab
-- refreshes a tab when it is shown.
function Editor:refreshSettings()
    for _, control in ipairs(self.settingsControls) do
        local visible = not control.settingsTab or control.settingsTab == self.settingsTab
        visible = visible and (not control.alertStyleSubTab or control.alertStyleSubTab == self.alertStyleSubTab)
        if visible then control.refresh() end
    end
    local window = addon.window
    local name = tostring(window and window.layout and window.layout.name or "?")
    self.layoutNote:SetText("These settings belong to the layout |cffffffff" .. name .. "|r (General tab).")
    local spec = window and window.CurrentSpecName and window:CurrentSpecName()
    local perSpec = not addon.IsForever and window and window.profile.perSpec
    self.placeGeneralRows(perSpec)
    self.layoutHelp:SetText((perSpec and ("Switching spec switches to that spec's layout. The active layout is " .. (spec and ("your " .. spec .. " one") or "shown above") .. ". ")
        or "This character uses the layout above for every spec. ")
        .. "A layout holds the panel's position, size, visibility and appearance; characters can share one, and changes apply to all of them.")
    self.hideSoloOutside:SetEnabled(window:LayoutSettings().hideSolo)
    self.hideSoloOutside.label:SetFontObject(window:LayoutSettings().hideSolo and "GameFontHighlightSmall" or "GameFontDisableSmall")
end

-- The one top-right button reads "Settings", or "Back to callouts" while the
-- settings page is open; the window title names the page being shown.
function Editor:updateSettingsButton()
    local titles = { settings = "Bosun — Settings", export = "Bosun — Export", import = "Bosun — Import" }
    if self.frame then self.frame:SetTitle(titles[self.mode] or "Bosun — Callouts") end
    local button = self.settingsButton
    if not button then return end
    local special = self.mode == "settings" or self.mode == "export" or self.mode == "import"
    button:SetText(special and "Back to callouts" or "Settings")
    button:SetWidth(special and 130 or 80)
end

function Editor:showSettings()
    self:guard(function()
        hideIconPicker()
        -- Remember what was open so leaving settings returns to it.
        self.beforeSettings = { mode = self.mode, selectedID = self.selectedID, groupID = self.pageGroupID }
        self.mode = "settings"
        self.selectedID = nil
        self.form = nil
        self.formFrame:Hide()
        self.emptyState:Hide()
        self.separatorPane:Hide()
        self.groupPane:Hide()
        if self.exportPane then self.exportPane:Hide() end
        if self.importPane then self.importPane:Hide() end
        self.settingsFrame:Show()
        self:setBrowsePaneShown(false)
        self:setDirty(false)
        self:refreshSettings()
        self:renderList()
        self:setBrowsePaneShown(false)
        self:updateSettingsButton()
    end)
end

function Editor:showExport()
    self:guard(function()
        hideIconPicker()
        self.beforeSpecialView = self.beforeSpecialView or { mode = self.mode, selectedID = self.selectedID, groupID = self.pageGroupID }
        self.exportSelection = {}
        if self.selectedID then self.exportSelection[self.selectedID] = true end
        self.exportLayoutID = nil
        self.exportAlertSettings = false
        self.exportAlertStyles = false
        self.mode = "export"
        self.selectedID = nil
        self.form = nil
        self.formFrame:Hide()
        self.emptyState:Hide()
        self.separatorPane:Hide()
        self.groupPane:Hide()
        self.settingsFrame:Hide()
        self:setBrowsePaneShown(true)
        self.importPane:Hide()
        self.exportPane:Show()
        self:setDirty(false)
        self:setExportNameDefault()
        self:updateSettingsButton()
        self:refreshExport()
    end)
end

function Editor:showImport(onShown, onCancel)
    self:guard(function()
        hideIconPicker()
        self.beforeSpecialView = self.beforeSpecialView or { mode = self.mode, selectedID = self.selectedID, groupID = self.pageGroupID }
        self.mode = "import"
        self.selectedID = nil
        self.form = nil
        self.formFrame:Hide()
        self.emptyState:Hide()
        self.separatorPane:Hide()
        self.groupPane:Hide()
        self.settingsFrame:Hide()
        self:setBrowsePaneShown(true)
        self.exportPane:Hide()
        self.importPane:Show()
        self.importPlan = nil
        self.importSource:SetText("Pasted text")
        self.importTextBox.EditBox:SetText("")
        self.importHint:Show()
        self.importError:Hide()
        self.importPreviewTitle:Hide()
        self.importPreviewSummary:Hide()
        self:setDirty(false)
        self:refreshImport()
        self:renderList()
        self:updateSettingsButton()
        if onShown then onShown() end
    end, onCancel)
end

function Editor:hideSpecialView()
    self:guard(function()
        if self.exportPane then self.exportPane:Hide() end
        if self.importPane then self.importPane:Hide() end
        local before = self.beforeSpecialView or {}
        self.beforeSpecialView = nil
        if before.mode == "settings" then
            self:setSeparatorPreview(false)
            if addon.Alerts then addon.Alerts.SetEditing(false) end
            self.settingsFrame:Hide()
            before = self.beforeSettings or {}
            self.beforeSettings = nil
        end
        local message = before.selectedID and self:store():get(before.selectedID)
        if (before.mode == "edit" or before.mode == "separator") and message then
            self:showForm("edit", message)
        elseif before.mode == "new" then
            self:showForm("new")
        elseif before.mode == "group" then
            self:showGroup(before.groupID)
        else
            self:showEmpty()
        end
    end)
end

function Editor:hideSettings()
    self:setSeparatorPreview(false)
    if addon.Alerts then addon.Alerts.SetEditing(false) end
    self.settingsFrame:Hide()
    self:setBrowsePaneShown(true)
    local before = self.beforeSettings or {}
    self.beforeSettings = nil
    local message = before.selectedID and self:store():get(before.selectedID)
    if (before.mode == "edit" or before.mode == "separator") and message then
        self:showForm("edit", message)
    elseif before.mode == "new" then
        self:showForm("new")
    elseif before.mode == "group" then
        self:showGroup(before.groupID)
    else
        self:showEmpty()
    end
end

local IMPORT_STATUS = {
    new = { "NEW", "33ff99" },
    update = { "UPDATE", "ffd033" },
    unchanged = { "UNCHANGED", "999999" },
    invalid = { "INVALID", "ff4040" },
    ["unknown-instance"] = { "UNKNOWN INSTANCE", "ff9933" },
}

local function importContext()
    local window = addon.window
    return {
        messages = window and window.store and window.store.messages or {},
        groups = window and window.db and window.db.groups or {},
        layouts = window and window.db and window.db.layouts or {},
        knownInstance = function(id) return Catalog.get(id) ~= nil end,
        resolveInstance = addon.JournalCatalog and addon.JournalCatalog.resolveLegacy or nil,
        settingsTemplate = addon.LayoutSettingsTemplate and addon.LayoutSettingsTemplate() or nil,
        alerts = addon.Alerts and addon.Alerts.Settings and addon.Alerts.Settings() or {},
    }
end

local function importDefaultAction(item)
    if item.status == "new" then return "import" end
    if item.status == "update" then return "update" end
    if item.status == "unchanged" then return "copy" end
    return "skip"
end

local function importGroup(item)
    local function previewText(value)
        return tostring(value or ""):gsub("|", "||")
    end
    if item.kind == "layout" then return "layout", "Layout" end
    if item.kind == "alert-style" or item.kind == "alert-settings" then return "alerts", "Alerts" end
    if item.status == "unknown-instance" then return "unknown:" .. tostring(item.instanceID), "Unknown instance (" .. previewText(item.instanceID) .. ")" end
    if item.incoming and item.incoming.scope and item.incoming.scope.kind == "instance" then
        return "instance:" .. tostring(item.incoming.scope.instanceID), previewText(instanceName(item.incoming.scope.instanceID))
    end
    local scope = item.incoming and item.incoming.scope
    local groupID = scope and scope.group
    local group = groupID and Editor:group(groupID)
    local created = groupID and Editor.importPlan and Editor.importPlan.groupCreates and Editor.importPlan.groupCreates[groupID]
    if group then return "group:" .. group.id, previewText(group.name) .. (group.manual and " " .. BY_HAND or "") end
    if created then return "group:" .. groupID, previewText(created.name) .. (created.manual and " " .. BY_HAND or "") end
    return "group:missing", previewText("Missing group")
end

local function importChanges(item)
    local names = { label = "label", text = "text", icon = "icon", filters = "filters", say = "chat", instance = "instance", settings = "settings" }
    local result = {}
    for _, key in ipairs(item.changes or {}) do result[#result + 1] = names[key] or key end
    return table.concat(result, ", ")
end

function Editor:importSummary()
    local added, updated, copied = 0, 0, 0
    for _, item in ipairs(self.importPlan and self.importPlan.items or {}) do
        if item.action == "import" then added = added + 1
        elseif item.action == "update" then updated = updated + 1
        elseif item.action == "copy" then copied = copied + 1 end
    end
    return added, updated, copied
end

function Editor:toggleImportItem(item)
    if not item or item.status == "invalid" or item.status == "unknown-instance" then return end
    item.action = item.action == "skip" and importDefaultAction(item) or "skip"
    self:refreshImport()
end

function Editor:toggleImportGroup(key)
    local items, active = {}, 0
    for _, item in ipairs(self.importPlan and self.importPlan.items or {}) do
        local itemKey = importGroup(item)
        if itemKey == key and item.status ~= "invalid" and item.status ~= "unknown-instance" then
            items[#items + 1] = item
            if item.action ~= "skip" then active = active + 1 end
        end
    end
    for _, item in ipairs(items) do item.action = active < #items and importDefaultAction(item) or "skip" end
    self:refreshImport()
end

local function initializeImportRow(row, data)
    if not row.labelText then
        row.checkBox = row:CreateTexture(nil, "OVERLAY")
        row.checkBox:SetSize(18, 18)
        row.checkBox:SetPoint("LEFT", 4, 0)
        row.checkBox:SetTexture("Interface\\Buttons\\UI-CheckBox-Up")
        row.checkMark = row:CreateTexture(nil, "OVERLAY")
        row.checkMark:SetSize(18, 18)
        row.checkMark:SetPoint("CENTER", row.checkBox, "CENTER")
        row.checkMark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
        row.labelText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.labelText:SetPoint("LEFT", 26, 0)
        row.labelText:SetPoint("RIGHT", -112, 0)
        row.labelText:SetJustifyH("LEFT")
        row.labelText:SetWordWrap(false)
        row.detailText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.detailText:SetPoint("TOPLEFT", row.labelText, "BOTTOMLEFT", 0, -1)
        row.detailText:SetPoint("RIGHT", -112, 0)
        row.detailText:SetJustifyH("LEFT")
        row.tagText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.tagText:SetPoint("RIGHT", -5, 0)
        row.actionDropdown = makeDropdown(row, 94, function(_, root)
            local item = row.item
            if not item then return end
            root:CreateRadio("Update", function() return item.action == "update" end, function() item.action = "update"; Editor:refreshImport() end)
            root:CreateRadio("Import as copy", function() return item.action == "copy" end, function() item.action = "copy"; Editor:refreshImport() end)
        end)
        row.actionDropdown:SetPoint("RIGHT", -4, 0)
        row.remapButton = makeButton(row, "Choose instance…", 112)
        row.remapButton:SetPoint("RIGHT", -4, 0)
        row.remapButton:SetScript("OnClick", function(self)
            local fromID = row.fromID
            MenuUtil.CreateContextMenu(self, addon.CappedMenu(function(_, root)
                Editor:addInstanceMenu(root, function() return false end, function(toID)
                    Transfer.remapInstance(Editor.importPlan, fromID, toID)
                    Editor:refreshImport()
                end, Editor:instanceCounts())
            end))
        end)
        row:SetScript("OnClick", function()
            if row.item then Editor:toggleImportItem(row.item) elseif row.groupKey then Editor:toggleImportGroup(row.groupKey) end
        end)
        row:SetScript("OnEnter", function(self)
            local item = row.item
            if not item or item.kind == "separator" then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(addon.RenderSpellTokens(Core.Markers.render(item.incoming.body or ""), 12, true), 1, 1, 1, nil, true)
            for _, line in ipairs(Editor:filterLines(item.incoming)) do GameTooltip:AddLine(line, 0.8, 0.8, 0.8, true) end
            if item.status == "update" and item.existing then
                GameTooltip:AddLine("Currently:", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(addon.RenderSpellTokens(Core.Markers.render(item.existing.body or ""), 12, true), 1, 1, 1, true)
            end
            GameTooltip:Show()
        end)
        row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    row.item, row.groupKey, row.fromID = data.item, data.key, data.fromID
    row.actionDropdown:Hide()
    row.remapButton:Hide()
    row.detailText:Hide()
    if data.header then
        local importable, selected = 0, 0
        for _, item in ipairs(Editor.importPlan and Editor.importPlan.items or {}) do
            if importGroup(item) == data.key and item.status ~= "invalid" and item.status ~= "unknown-instance" then
                importable = importable + 1
                if item.action ~= "skip" then selected = selected + 1 end
            end
        end
        row.checkBox:SetShown(importable > 0)
        row.checkBox:SetDesaturated(false)
        row.checkMark:SetShown(selected > 0)
        row.checkMark:SetTexture(selected > 0 and selected < importable and "Interface\\Buttons\\UI-CheckBox-Check-Disabled" or "Interface\\Buttons\\UI-CheckBox-Check")
        row.labelText:SetFontObject("GameFontNormalSmall")
        row.labelText:SetText(data.label)
        row.tagText:SetText("")
        row.remapButton:SetShown(data.fromID ~= nil)
        return
    end
    local item, state = data.item, IMPORT_STATUS[data.item.status]
    local disabled = item.status == "invalid" or item.status == "unknown-instance"
    row.checkBox:SetShown(true)
    row.checkBox:SetDesaturated(disabled)
    row.checkMark:SetShown(item.action ~= "skip")
    row.checkMark:SetTexture(disabled and "Interface\\Buttons\\UI-CheckBox-Check-Disabled" or "Interface\\Buttons\\UI-CheckBox-Check")
    row.labelText:SetFontObject(disabled and "GameFontDisableSmall" or "GameFontHighlightSmall")
    if item.kind == "layout" then
        row.labelText:SetText("Layout: " .. tostring(item.incoming.name or ""):gsub("|", "||"))
        row.detailText:SetText(item.action == "update" and "Updates this layout." or "Adds a layout; your current layout doesn't change.")
        row.detailText:Show()
    elseif item.kind == "alert-settings" then
        row.labelText:SetText("Alert settings")
        row.detailText:SetText("Replaces your alert settings…")
        row.detailText:Show()
    elseif item.kind == "alert-style" then
        row.labelText:SetText("Alert style: " .. tostring(item.incoming.name or ""):gsub("|", "||"))
        row.detailText:SetText(item.action == "update" and "Updates this alert style." or "Adds an alert style.")
        row.detailText:Show()
    elseif item.kind == "separator" then
        row.labelText:SetText("Separator")
    else
        row.labelText:SetText((addon.ButtonIcon(item.incoming, 12) or "") .. addon.RenderSpellTokens(Core.Markers.render(item.incoming.label or ""), 12))
    end
    row.tagText:SetText("|cff" .. state[2] .. state[1] .. "|r")
    row.tagText:ClearAllPoints()
    row.tagText:SetPoint("RIGHT", -5, 0)
    if item.status == "update" then
        if item.kind ~= "layout" then
            row.detailText:SetText("Changes: " .. importChanges(item))
            row.detailText:Show()
        end
        row.actionDropdown:SetShown(true)
        row.tagText:ClearAllPoints()
        row.tagText:SetPoint("RIGHT", row.actionDropdown, "LEFT", -4, 0)
    elseif item.status == "invalid" then
        row.detailText:SetText(item.reason or "Invalid import")
        row.detailText:Show()
    end
end

function Editor:refreshImport()
    if not self.importPane then return end
    local plan = self.importPlan
    local provider = CreateDataProvider()
    if plan then
        local groups, order = {}, {}
        for _, item in ipairs(plan.items) do
            local key, label = importGroup(item)
            if not groups[key] then groups[key] = { key = key, label = label, items = {}, fromID = item.status == "unknown-instance" and item.instanceID or nil }; order[#order + 1] = key end
            groups[key].items[#groups[key].items + 1] = item
        end
        table.sort(order, function(left, right)
            local function rank(key)
                if key:match("^group:") then return 1 end
                if key:match("^instance:") then return 2 end
                if key:match("^unknown:") then return 3 end
                return 4
            end
            local leftRank, rightRank = rank(left), rank(right)
            if leftRank ~= rightRank then return leftRank < rightRank end
            if leftRank == 1 then
                local function groupPosition(key)
                    local id = key:sub(7)
                    local existing = self:group(id)
                    if existing then return existing.order or 0 end
                    for index, placeholder in ipairs(plan.groupCreateOrder or {}) do
                        if placeholder == id then return 100000 + index end
                    end
                    return 200000
                end
                local leftPosition, rightPosition = groupPosition(left), groupPosition(right)
                if leftPosition ~= rightPosition then return leftPosition < rightPosition end
            end
            return groups[left].label:lower() < groups[right].label:lower()
        end)
        for _, key in ipairs(order) do
            local group = groups[key]
            provider:Insert({ header = true, key = key, label = group.label, fromID = group.fromID })
            for _, item in ipairs(group.items) do provider:Insert({ item = item }) end
        end
    end
    self.importList:SetDataProvider(provider, ScrollBoxConstants.RetainScrollPosition)
    local added, updated, copied = self:importSummary()
    self.importFooter:SetText(("Will add %d, update %d, copy %d"):format(added, updated, copied))
    self.importApplyButton:SetEnabled(added + updated + copied > 0)
end

function Editor:decodeImport(text)
    if type(text) ~= "string" or #text > Transfer.MAX_TEXT + 1024 then
        self.importPlan = nil
        self.importError:SetText("Import text is too long")
        self.importError:Show()
        self.importPreviewTitle:Hide()
        self.importPreviewSummary:Hide()
        self:refreshImport()
        return
    end
    if trim(text) == "" then
        self.importPlan = nil
        self.importError:Hide()
        self.importPreviewTitle:Hide()
        self.importPreviewSummary:Hide()
        self:refreshImport()
        return
    end
    local decodedOK, bundle, errorMessage = pcall(Transfer.decode, text)
    if not decodedOK then bundle, errorMessage = nil, "Could not read this import" end
    if not bundle then
        self.importPlan = nil
        if trim(text) ~= "" and trim(text):sub(1, #Transfer.PREFIX) ~= Transfer.PREFIX then errorMessage = "This isn't a Bosun export" end
        self.importError:SetText(errorMessage or "")
        self.importError:SetShown(errorMessage ~= nil)
        self.importPreviewTitle:Hide()
        self.importPreviewSummary:Hide()
        self:refreshImport()
        return
    end
    local plannedOK, plan, planError = pcall(Transfer.plan, bundle, importContext())
    if not plannedOK then plan, planError = nil, "Could not preview this import" end
    if not plan then
        self.importPlan = nil
        self.importError:SetText(planError)
        self.importError:Show()
        self.importPreviewTitle:Hide()
        self.importPreviewSummary:Hide()
        self:refreshImport()
        return
    end
    self.importPlan = plan
    self.importError:Hide()
    local counts, callouts, separators, layouts, alertStyles, alertSettings = {}, 0, 0, 0, 0, 0
    for _, item in ipairs(plan.items) do
        counts[item.status] = (counts[item.status] or 0) + 1
        if item.kind == "callout" then
            callouts = callouts + 1
        elseif item.kind == "separator" then
            separators = separators + 1
        elseif item.kind == "layout" then
            layouts = layouts + 1
        elseif item.kind == "alert-style" then
            alertStyles = alertStyles + 1
        elseif item.kind == "alert-settings" then
            alertSettings = alertSettings + 1
        end
    end
    self.importPreviewTitle:SetText(tostring(plan.name or ""):gsub("|", "||"))
    self.importPreviewTitle:Show()
    local parts = { callouts .. " callout" .. (callouts == 1 and "" or "s") }
    if separators > 0 then parts[#parts + 1] = separators .. " separator" .. (separators == 1 and "" or "s") end
    if layouts > 0 then parts[#parts + 1] = layouts .. " layout" .. (layouts == 1 and "" or "s") end
    if alertSettings > 0 then parts[#parts + 1] = "Alert settings" end
    if alertStyles > 0 then parts[#parts + 1] = alertStyles .. " alert style" .. (alertStyles == 1 and "" or "s") end
    parts[#parts + 1] = (counts.new or 0) .. " new"
    parts[#parts + 1] = (counts.update or 0) .. " updates"
    parts[#parts + 1] = (counts.unchanged or 0) .. " unchanged"
    parts[#parts + 1] = ((counts.invalid or 0) + (counts["unknown-instance"] or 0)) .. " can't import"
    self.importPreviewSummary:SetText(table.concat(parts, ", "))
    self.importPreviewSummary:Show()
    self:refreshImport()
end

function Editor:applyImport()
    local plan, context = self.importPlan, importContext()
    if not plan then return end
    local result, errorMessage = Transfer.apply(plan, context, addon.NewID, Core.Schema.newUID)
    if not result then self.importError:SetText(errorMessage); self.importError:Show(); return end
    local window = addon.window
    window.store.messages = result.messages
    BosunDB.messages = result.messages
    window.db.groups = result.groups
    BosunDB.groups = result.groups
    window.db.layouts = result.layouts
    BosunDB.layouts = result.layouts
    local activeID = window.layout and window.layout.id
    if activeID and result.layouts[activeID] then window.layout = result.layouts[activeID] end
    if result.alerts then Core.Layouts.alertsOwner(BosunDB, window.layout).alerts = result.alerts end
    addon.Alerts.SettingsChanged()
    if addon.JournalCatalog and addon.JournalCatalog.migrateScopes then addon.JournalCatalog.migrateScopes(window.store.messages) end
    if window.ApplyLayout then window:ApplyLayout() end
    if window.Render then window:Render() end
    local selectedID
    for _, item in ipairs(plan.items) do
        if item.kind == "callout" and item.action ~= "skip" then
            for id, message in pairs(result.messages) do if message.uid == item.incoming.uid then selectedID = id; break end end
            if selectedID then break end
        end
    end
    local added, updated = result.added, result.updated
    self:hideSpecialView()
    if selectedID then self:showForm("edit", self:store():get(selectedID)) end
    self:renderList()
    if addon.Print then addon.Print(("Imported %d, updated %d."):format(added, updated)) end
end

-- A slider with its value in an editable box underneath (ElvUI style).
local SLIDER_WIDTH = 200
local function makeSlider(parent, label, minimum, maximum, step, unit, get, set)
    local block = CreateFrame("Frame", nil, parent)
    block:SetSize(SLIDER_WIDTH, 58)
    local title = makeNote(block, "GameFontHighlightSmall")
    title:SetPoint("TOPLEFT", 0, 0)
    title:SetText(label)
    local slider = CreateFrame("Slider", nil, block, "MinimalSliderTemplate")
    block.slider = slider
    slider:SetPoint("TOPLEFT", 0, -16)
    slider:SetWidth(SLIDER_WIDTH)
    slider:SetMinMaxValues(minimum, maximum)
    slider:SetValueStep(step)
    slider:SetObeyStepOnDrag(true)
    local box = CreateFrame("EditBox", nil, block, "InputBoxTemplate")
    box:SetSize(46, 18)
    box:SetAutoFocus(false)
    box:SetJustifyH("CENTER")
    box:SetPoint("TOP", slider, "BOTTOM", 0, -2)
    local unitText = makeNote(block, "GameFontDisableSmall")
    unitText:SetPoint("LEFT", box, "RIGHT", 4, 0)
    unitText:SetText(unit or "")
    local function clamp(value)
        value = math.floor(value / step + 0.5) * step
        return math.max(minimum, math.min(maximum, value))
    end
    slider:SetScript("OnValueChanged", function(_, value, userInput)
        if not userInput then return end
        value = clamp(value)
        set(value)
        box:SetText(tostring(value))
    end)
    local function commit()
        local value = tonumber(box:GetText())
        if value then
            value = clamp(value)
            set(value)
        end
        block.refresh()
        box:ClearFocus()
    end
    box:SetScript("OnEnterPressed", commit)
    box:SetScript("OnEditFocusLost", function()
        -- OnEnterPressed already committed and cleared focus.
        if box:HasFocus() == false and tonumber(box:GetText()) ~= get() then commit() end
    end)
    box:SetScript("OnEscapePressed", function() block.refresh(); box:ClearFocus() end)
    block.refresh = function()
        local value = get()
        slider:SetValue(value)
        box:SetText(tostring(value))
    end
    block.slider = slider
    block.box = box
    block.title = title
    block.extraFrames = { slider, box, unitText, title }
    return block
end

-- Simple text tabs along the top of the settings page.
-- small: the compact variant used for the alert style sub-tabs.
local function makeTab(parent, text, small)
    local normalFont = small and "GameFontNormalSmall" or "GameFontNormal"
    local activeFont = small and "GameFontHighlightSmall" or "GameFontHighlight"
    local tab = CreateFrame("Button", nil, parent)
    tab:SetHeight(22)
    tab.text = tab:CreateFontString(nil, "OVERLAY", normalFont)
    tab.text:SetPoint("CENTER", 0, 1)
    tab.text:SetText(text)
    tab:SetWidth(tab.text:GetStringWidth() + (small and 14 or 24))
    tab.line = tab:CreateTexture(nil, "ARTWORK")
    tab.line:SetColorTexture(1, 0.82, 0, 1)
    tab.line:SetPoint("BOTTOMLEFT", 6, 0)
    tab.line:SetPoint("BOTTOMRIGHT", -6, 0)
    tab.line:SetHeight(2)
    tab:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
    local highlight = tab:GetHighlightTexture()
    if highlight then highlight:SetAlpha(0.25) end
    tab.setActive = function(active)
        tab.line:SetShown(active)
        tab.text:SetFontObject(active and activeFont or normalFont)
    end
    return tab
end

function Editor:setSeparatorPreview(on)
    if addon.window then addon.window:SetSeparatorPreview(on) end
    if self.separatorPreviewButton then self.separatorPreviewButton:SetText(on and "Stop preview" or "Preview") end
end

function Editor:showSettingsTab(name)
    if name ~= "appearance" then self:setSeparatorPreview(false) end
    if name ~= "alerts" and addon.Alerts and addon.Alerts.IsEditing() then addon.Alerts.SetEditing(false) end
    self.settingsTab = name
    for key, tab in pairs(self.settingsTabButtons) do
        tab.setActive(key == name)
        self.settingsTabFrames[key]:SetShown(key == name)
    end
    self:refreshSettings()
end

-- Font picker entries: each name drawn in its own font, and a capped height
-- that scrolls, since LibSharedMedia can register dozens of fonts.
-- Blizzard's menu compositor blocks SetFont on its labels (it silently does
-- nothing), so each face gets its own Font object, applied with
-- SetFontObject. The compositor restores its default font object when it
-- reuses a label, so nothing needs resetting.
local menuFonts, menuFontCount = {}, 0
local function menuFont(path)
    if menuFonts[path] ~= nil then return menuFonts[path] or nil end
    local font = false
    if CreateFont then
        menuFontCount = menuFontCount + 1
        local candidate = CreateFont(addonName .. "MenuFont" .. menuFontCount)
        if GameFontHighlight and candidate.CopyFontObject then candidate:CopyFontObject(GameFontHighlight) end
        -- A font file that fails to load keeps the menu's default face.
        if addon.ApplyFont(candidate, path, 13, "") then font = candidate end
    end
    menuFonts[path] = font
    return font or nil
end

local function addFontRadios(root, isSelected, choose)
    local choices = addon.FontChoices()
    for _, font in ipairs(choices) do
        local radio = root:CreateRadio(font.name, isSelected, choose, font.path)
        if radio and radio.AddInitializer then
            radio:AddInitializer(function(button)
                local text = button.fontString
                local path = font.path or STANDARD_TEXT_FONT
                local face = text and path and menuFont(path)
                if not face then return end
                text:SetFontObject(face)
                -- The label was sized for the default face; fit it again.
                if text.SetTextToFit then text:SetTextToFit(font.name) end
            end)
        end
    end
end

local function setAlertControlEnabled(control, enabled)
    if control.SetEnabled then
        control:SetEnabled(enabled)
    end
    if control.slider then
        control.slider:SetEnabled(enabled)
    end
    if control.box then
        control.box:SetEnabled(enabled)
    end
    if control.minus then
        control.minus:SetEnabled(enabled)
    end
    if control.plus then
        control.plus:SetEnabled(enabled)
    end
    if control.label and control.label.SetFontObject then
        control.label:SetFontObject(enabled and "GameFontHighlightSmall" or "GameFontDisableSmall")
    end
    if control.title and control.title.SetFontObject then
        control.title:SetFontObject(enabled and "GameFontHighlightSmall" or "GameFontDisableSmall")
    end
    if control.caption and control.caption.SetFontObject then
        control.caption:SetFontObject(enabled and "GameFontHighlightSmall" or "GameFontDisableSmall")
    end
    if control.alertCaption and control.SetFontObject then
        control:SetFontObject(enabled and "GameFontHighlightSmall" or "GameFontDisableSmall")
    end
end

-- The Alerts page's shared pieces: its settings, the style being edited,
-- applying a change, and controls registered for refresh (dimmed with the
-- master switch) and shown only on their style sub-tab.
local function alertControls(controls)
    local function settings()
        return addon.Alerts.Settings()
    end
    local function style()
        local selected = Core.Alerts.styleByUID(settings(), Editor.alertStyleUID)
        if not selected then
            selected = settings().styles[1]
            Editor.alertStyleUID = selected.uid
        end
        return selected
    end
    local function apply(key)
        addon.Alerts.ApplySettings(style().uid, key and { [key] = true } or nil)
        Editor:refreshSettings()
    end
    local function add(control, subTab, isMaster)
        controls[#controls + 1] = control
        control.alertStyleSubTab = subTab
        control.alertControl = not isMaster
        local refresh = control.refresh or function() end
        control.refresh = function()
            refresh()
            if control.alertControl then
                local available = control.alertEnabled == nil or control.alertEnabled()
                local enabled = (control.ignoreAlertMaster or settings().enabled) and available
                setAlertControlEnabled(control, enabled)
            end
        end
        if subTab then
            control:SetShown(subTab == Editor.alertStyleSubTab)
            if control.extraFrames then
                for _, frame in ipairs(control.extraFrames) do frame:SetShown(subTab == Editor.alertStyleSubTab) end
            end
        end
        return control
    end
    local function option(pane, subTab, label, key)
        local control = makeOption(pane, label, function() return style()[key] end, function(value)
            style()[key] = value
            apply(key)
        end)
        add(control, subTab)
        return control
    end
    local function dropdown(pane, subTab, label, width, x, y, menu, refresh)
        local caption = makeNote(pane, "GameFontHighlightSmall")
        caption:SetPoint("TOPLEFT", x, y + 14)
        caption:SetText(label)
        caption.alertCaption = true
        add(caption, subTab)
        local control = makeDropdown(pane, width, menu)
        control:SetPoint("TOPLEFT", x, y)
        control.refresh = refresh
        control.caption = caption
        add(control, subTab)
        return control
    end
    local function slider(pane, subTab, label, minimum, maximum, step, unit, key, y)
        -- The style a drag began with: a layout switch must not redirect it.
        local dragged
        local control = makeSlider(pane, label, minimum, maximum, step, unit, function() return style()[key] end, function(value)
            local target = dragged or style()
            target[key] = value
            Editor:requestAlertStyleApply(target.uid, key)
        end)
        local function endDrag()
            if not dragged then return end
            dragged = nil
            control.refresh()
        end
        control.slider:HookScript("OnMouseDown", function() dragged = style() end)
        control.slider:HookScript("OnMouseUp", endDrag)
        control.slider:HookScript("OnHide", endDrag)
        control:SetPoint("TOPLEFT", 0, y)
        add(control, subTab)
        return control
    end
    -- A color swatch; label (optional) is a caption to its right.
    local function swatch(pane, subTab, label, key, x, y, available)
        local control = CreateFrame("Button", nil, pane)
        control:SetSize(20, 20)
        control:SetPoint("TOPLEFT", x, y)
        local fill = control:CreateTexture(nil, "ARTWORK")
        fill:SetAllPoints()
        local caption
        if label then
            caption = makeNote(pane, "GameFontHighlightSmall")
            caption:SetPoint("TOPLEFT", x + 28, y - 3)
            caption:SetText(label)
        end
        control:SetScript("OnClick", function()
            if not available() then return end
            if not ColorPickerFrame and C_AddOns and C_AddOns.LoadAddOn then
                C_AddOns.LoadAddOn("Blizzard_ColorPickerFrame")
            end
            if not ColorPickerFrame then return end
            local selected = style()
            local uid = selected.uid
            local value = selected[key]
            local original = { value[1], value[2], value[3], value[4] }
            local function save()
                local red, green, blue = ColorPickerFrame:GetColorRGB()
                value[1], value[2], value[3], value[4] = red, green, blue, ColorPickerFrame:GetColorAlpha()
                Editor:requestAlertStyleApply(uid, key)
                if Editor.alertStyleUID == uid then control.refresh() end
            end
            ColorPickerFrame:SetupColorPickerAndShow({
                r = value[1],
                g = value[2],
                b = value[3],
                opacity = value[4],
                hasOpacity = true,
                swatchFunc = save,
                opacityFunc = save,
                cancelFunc = function()
                    value[1], value[2], value[3], value[4] = original[1], original[2], original[3], original[4]
                    Editor:requestAlertStyleApply(uid, key)
                    if Editor.alertStyleUID == uid then control.refresh() end
                end,
            })
        end)
        control.refresh = function()
            local value = style()[key]
            local enabled = settings().enabled and available()
            fill:SetColorTexture(value[1], value[2], value[3], value[4])
            control:SetEnabled(enabled)
            if caption then caption:SetFontObject(enabled and "GameFontHighlightSmall" or "GameFontDisableSmall") end
        end
        control.extraFrames = { caption }
        control.alertEnabled = available
        add(control, subTab)
        return control
    end
    return { settings = settings, style = style, apply = apply, add = add,
        option = option, dropdown = dropdown, slider = slider, swatch = swatch }
end

-- Where alerts show: one row per kind of content, with its channels and style;
-- returns the rows and the style uid a row uses.
local function buildAlertRouting(tab, ui)
    local settings, style, add = ui.settings, ui.style, ui.add
    sectionTitle(tab, "Where", -60)
    local function caption(text, x)
        local note = makeNote(tab, "GameFontDisableSmall")
        note:SetPoint("TOPLEFT", x, -64)
        note:SetText(text)
    end
    -- The grid ends a little before the Style Editor's gold box.
    caption("/say, /yell", 194)
    caption("Whispers", 260)
    caption("Style", 324)
    Editor.alertRoutingRows = {}
    local rows = addon.IsForever and {
        { "dungeon", "Dungeons" }, { "battleground", "Battlegrounds" },
        { "world", "Groups in the open world" }, { "solo", "Solo in the open world" },
    } or {
        { "dungeon", "Dungeons & Mythic+" }, { "raid", "Raids" }, { "delve", "Delves" },
        { "scenario", "Scenarios" }, { "battleground", "Battlegrounds" }, { "arena", "Arenas" },
        { "world", "Groups in the open world" }, { "solo", "Solo in the open world" },
    }
    local function rowUID(kind)
        return kind == "solo" and settings().soloStyle or settings().content[kind].style
    end
    local function selectRow(kind)
        if addon.Alerts.IsEditing() and Editor.alertStyleUID ~= rowUID(kind) then
            addon.Alerts.SetEditing(false)
        end
        Editor.alertStyleUID = rowUID(kind)
        Editor:refreshSettings()
    end
    local function assignRow(kind, uid)
        if kind == "solo" then
            settings().soloStyle = uid
        else
            settings().content[kind].style = uid
        end
        selectRow(kind)
        addon.Alerts.ApplySettings()
    end
    for index, item in ipairs(rows) do
        local kind, label = item[1], item[2]
        local y = -86 - (index - 1) * 34
        local row = { kind = kind }
        -- Tinted while the Style Editor shows this row's style.
        local tint = tab:CreateTexture(nil, "BACKGROUND")
        tint:SetColorTexture(1, 0.82, 0.2, 0.12)
        tint:SetPoint("TOPLEFT", -4, y + 4)
        tint:SetSize(460, 30)
        row.tint = tint
        local labelButton = CreateFrame("Button", nil, tab)
        labelButton:SetSize(kind == "solo" and 168 or 158, 22)
        labelButton.text = labelButton:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        labelButton.text:SetPoint("LEFT", 0, 0)
        labelButton.text:SetText(label)
        labelButton.label = labelButton.text
        labelButton:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
        local highlight = labelButton:GetHighlightTexture()
        if highlight then
            highlight:SetAlpha(0.18)
        end
        labelButton:SetPoint("TOPLEFT", kind == "solo" and 20 or 30, y)
        labelButton:SetScript("OnClick", function()
            selectRow(kind)
        end)
        row.label = labelButton
        labelButton.refresh = function() tint:SetShown(rowUID(kind) == style().uid) end
        add(labelButton)
        if kind ~= "solo" then
            local enabled = makeOption(tab, "", function()
                return settings().content[kind].enabled
            end, function(value)
                settings().content[kind].enabled = value
                addon.Alerts.ApplySettings()
                Editor:refreshSettings()
            end)
            enabled:SetPoint("TOPLEFT", 0, y)
            row.enabled = enabled
            add(enabled)
            if kind == "dungeon" then Editor.alertsDungeonCheck = enabled end
            if kind == "world" then Editor.alertsWorldCheck = enabled end
        end
        local function channel(field, x, editorField)
            local control = makeOption(tab, "", function()
                if kind == "solo" then return settings()[field] end
                return settings().content[kind][field]
            end, function(value)
                if kind == "solo" then settings()[field] = value else settings().content[kind][field] = value end
                addon.Alerts.ApplySettings()
                Editor:refreshSettings()
            end)
            control:SetPoint("TOPLEFT", x, y)
            control.alertEnabled = function()
                return kind == "solo" or settings().content[kind].enabled
            end
            add(control)
            if editorField then Editor[editorField] = control end
            return control
        end
        row.sayYell = channel(kind == "solo" and "soloWorld" or "sayYell", 204,
            kind == "dungeon" and "alertsSayYellCheck" or nil)
        row.whispers = channel(kind == "solo" and "soloWorldWhispers" or "whispers", 268,
            kind == "dungeon" and "alertsWhispersCheck" or nil)
        local chooser = makeDropdown(tab, 130, function(_, root)
            for _, candidate in ipairs(settings().styles) do
                root:CreateRadio(candidate.name, function(uid)
                    return rowUID(kind) == uid
                end, function(uid)
                    assignRow(kind, uid)
                end, candidate.uid)
            end
            root:CreateDivider()
            local new = root:CreateButton("New style…", function()
                if #settings().styles >= 50 then return end
                local candidate = Core.Alerts.normalizeStyle({ name = "New style" })
                settings().styles[#settings().styles + 1] = candidate
                assignRow(kind, candidate.uid)
            end)
            if #settings().styles >= 50 and new.SetEnabled then
                new:SetEnabled(false)
            end
        end)
        chooser:SetPoint("TOPLEFT", 322, y)
        -- Solo has no tick box: its style matters only while a channel is on.
        chooser.alertEnabled = function()
            if kind == "solo" then return settings().soloWorld or settings().soloWorldWhispers end
            return settings().content[kind].enabled
        end
        chooser.refresh = function()
            regenerate(chooser)
            chooser:OverrideText((Core.Alerts.styleByUID(settings(), rowUID(kind)) or style()).name)
        end
        row.style = chooser
        add(chooser)
        Editor.alertRoutingRows[kind] = row
    end
    return rows, rowUID
end

-- The style chooser with its test and move buttons; returns the right column.
local function buildAlertStylePicker(tab, ui, rows, rowUID)
    local settings, style, apply, add = ui.settings, ui.style, ui.apply, ui.add
    local right = CreateFrame("Frame", nil, tab)
    right:SetPoint("TOPLEFT", 480, -60)
    right:SetSize(288, 532)
    sectionTitle(right, "Style Editor", 0)
    -- Everything the selected style controls sits in one box; the picker
    -- sits on its top edge like a tab, so the box reads as "this style".
    local box = {}
    local fill = right:CreateTexture(nil, "BACKGROUND")
    fill:SetColorTexture(1, 1, 1, 0.04)
    fill:SetPoint("TOPLEFT", -16, -33)
    fill:SetPoint("BOTTOMRIGHT", 6, 4)
    box.fill = fill
    local function edge(point, relative, width, height)
        local line = right:CreateTexture(nil, "BORDER")
        line:SetColorTexture(0.85, 0.68, 0.25, 0.55)
        line:SetPoint(point, fill, relative)
        if width then line:SetWidth(width) else line:SetHeight(height) end
        return line
    end
    box.top = edge("TOPLEFT", "TOPLEFT", nil, 1)
    box.top:SetPoint("TOPRIGHT", fill, "TOPRIGHT")
    box.bottom = edge("BOTTOMLEFT", "BOTTOMLEFT", nil, 1)
    box.bottom:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT")
    box.left = edge("TOPLEFT", "TOPLEFT", 1)
    box.left:SetPoint("BOTTOMLEFT", fill, "BOTTOMLEFT")
    box.right = edge("TOPRIGHT", "TOPRIGHT", 1)
    box.right:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT")
    Editor.alertStyleBox = box
    local picker = makeDropdown(right, 180, function(_, root)
        for _, candidate in ipairs(settings().styles) do
            root:CreateRadio(candidate.name, function(uid)
                return Editor.alertStyleUID == uid
            end, function(uid)
                if uid ~= Editor.alertStyleUID and addon.Alerts.IsEditing() then addon.Alerts.SetEditing(false) end
                Editor.alertStyleUID = uid
                Editor:refreshSettings()
            end, candidate.uid)
        end
        root:CreateDivider()
        local new = root:CreateButton("New style…", function()
            if #settings().styles >= 50 then return end
            local candidate = Core.Alerts.normalizeStyle({ name = "New style" })
            settings().styles[#settings().styles + 1] = candidate
            Editor.alertStyleUID = candidate.uid
            apply()
        end)
        local copy = root:CreateButton("Copy", function()
            if #settings().styles >= 50 then return end
            local copy = {}
            for key, value in pairs(style()) do copy[key] = type(value) == "table" and { unpackValues(value) } or value end
            copy.uid = nil
            copy.name = style().name .. " copy"
            copy = Core.Alerts.normalizeStyle(copy)
            settings().styles[#settings().styles + 1] = copy
            Editor.alertStyleUID = copy.uid
            apply()
        end)
        if #settings().styles >= 50 then
            if new.SetEnabled then
                new:SetEnabled(false)
            end
            if copy.SetEnabled then
                copy:SetEnabled(false)
            end
        end
        root:CreateButton("Rename", function()
            StaticPopup_Show("BOSUN_ALERT_STYLE_NAME", "Rename alert style", nil, { style = style() })
        end)
        if #settings().styles > 1 then
            root:CreateButton("Delete", function()
                local current = style()
                -- Content using the deleted style falls back to the first
                -- remaining style.
                local owner = settings()
                local replacement = settings().styles[1] == current and settings().styles[2] or settings().styles[1]
                StaticPopup_Show("BOSUN_ALERT_STYLE_DELETE", current.name, replacement.name, { delete = function()
                    -- A layout switch or an import while the popup was open may
                    -- have changed the settings in use, or removed either.
                    if settings() ~= owner then return end
                    if not (Core.Alerts.styleByUID(settings(), current.uid) and Core.Alerts.styleByUID(settings(), replacement.uid)) then return end
                    for index, candidate in ipairs(settings().styles) do
                        if candidate == current then table.remove(settings().styles, index) break end
                    end
                    for _, content in pairs(settings().content) do
                        if content.style == current.uid then content.style = replacement.uid end
                    end
                    if settings().soloStyle == current.uid then settings().soloStyle = replacement.uid end
                    if addon.Alerts.editingStyleUID == current.uid then addon.Alerts.SetEditing(false) end
                    Editor.alertStyleUID = replacement.uid
                    apply()
                end })
            end)
        end
    end)
    picker:SetPoint("TOPLEFT", 0, -20)
    picker.refresh = function()
        regenerate(picker)
        picker:OverrideText(style().name)
    end
    Editor.alertStyleDropdown = picker
    add(picker)
    local usedBy = makeNote(right, "GameFontDisableSmall")
    usedBy:SetPoint("TOPLEFT", 0, -58)
    usedBy:SetWidth(280)
    usedBy:SetWordWrap(false)
    usedBy:SetMaxLines(1)
    usedBy.refresh = function()
        local names = {}
        for _, row in ipairs(rows) do
            if rowUID(row[1]) == style().uid then names[#names + 1] = row[2] end
        end
        local text = #names > 0 and "Used by: " .. table.concat(names, ", ") or "Used by: nothing"
        usedBy:SetText(text)
    end
    Editor.alertStyleUsedBy = usedBy
    add(usedBy)
    local test = makeButton(right, "Test alert", 92)
    test:SetPoint("TOPLEFT", 0, -84)
    test:SetScript("OnClick", function() addon.Alerts.Test(style().uid) end)
    test.refresh = function() end
    Editor.alertsTestButton = test
    add(test)
    local move = makeButton(right, "Move / resize", 112)
    move:SetPoint("LEFT", test, "RIGHT", 5, 0)
    move:SetScript("OnClick", function()
        local editing = not addon.Alerts.IsEditing()
        addon.Alerts.SetEditing(editing, style().uid)
        if editing then
            Editor:setAlertStyleSubTab("position")
        else
            Editor:refreshSettings()
        end
    end)
    move.refresh = function()
        move:SetText(addon.Alerts.IsEditing() and "Done" or "Move / resize")
        move:SetEnabled(settings().enabled)
    end
    Editor.alertsMoveButton = move
    add(move)
    return right
end

-- The style sub-tabs, each with its own pane; returns the panes by name and
-- the tab specs.
local function buildAlertSubTabs(right, controls)
    Editor.alertStyleSubTab = Editor.alertStyleSubTab or "text"
    local panes = {}
    local names = { { "text", "Text" }, { "motion", "Motion" }, { "flash", "Flash & sound" }, { "position", "Position" } }
    local function selectSubTab(name)
        Editor.alertStyleSubTab = name
        for key, pane in pairs(panes) do pane:SetShown(key == name) end
        for _, control in ipairs(controls) do
            if control.alertStyleSubTab then
                local shown = control.alertStyleSubTab == name
                control:SetShown(shown)
                if control.extraFrames then
                    for _, frame in ipairs(control.extraFrames) do frame:SetShown(shown) end
                end
            end
        end
        for _, spec in ipairs(names) do spec.button.setActive(spec[1] == name) end
        Editor:refreshSettings()
    end
    function Editor:setAlertStyleSubTab(name) selectSubTab(name) end
    local previousTab
    for _, item in ipairs(names) do
        local button = makeTab(right, item[2], true)
        if previousTab then
            button:SetPoint("LEFT", previousTab, "RIGHT", 2, 0)
        else
            button:SetPoint("TOPLEFT", 0, -118)
        end
        button:SetScript("OnClick", function()
            selectSubTab(item[1])
        end)
        item.button = button
        previousTab = button
        local pane = CreateFrame("Frame", nil, right)
        pane:SetPoint("TOPLEFT", 0, -164)
        pane:SetSize(285, 368)
        panes[item[1]] = pane
    end
    Editor.alertStyleSubTabButtons = names
    return panes, names
end

local function buildAlertTextPane(ui, text)
    local settings, style, apply, option, dropdown, slider, swatch = ui.settings, ui.style, ui.apply, ui.option, ui.dropdown, ui.slider, ui.swatch
    local font
    font = dropdown(text, "text", "Font", 180, 0, 0, function(_, root)
        addFontRadios(root, function(path) return style().font == path end, function(path) style().font = path; apply("font") end)
    end, function() regenerate(font); font:OverrideText(addon.FontName(style().font)) end)
    Editor.alertStyleFontDropdown = font
    local outline
    outline = dropdown(text, "text", "Outline", 150, 0, -48, function(_, root)
        for _, choice in ipairs({
            { "Outline", "OUTLINE" },
            { "No outline", "" },
            { "Thick outline", "THICKOUTLINE" },
            { "Monochrome", "MONOCHROME" },
            { "Monochrome outline", "MONOCHROME,OUTLINE" },
        }) do
            root:CreateRadio(choice[1], function(value)
                return style().fontOutline == value
            end, function(value)
                style().fontOutline = value
                apply("fontOutline")
            end, choice[2])
        end
    end, function()
        regenerate(outline)
        local names = {
            [""] = "No outline",
            OUTLINE = "Outline",
            THICKOUTLINE = "Thick outline",
            MONOCHROME = "Monochrome",
            ["MONOCHROME,OUTLINE"] = "Monochrome outline",
        }
        outline:OverrideText(names[style().fontOutline] or "Outline")
    end)
    Editor.alertStyleOutlineDropdown = outline
    Editor.alertStyleFontSizeSlider = slider(text, "text", "Font size", 8, 40, 1, "px", "fontSize", -84)
    local alignment
    alignment = dropdown(text, "text", "Alignment", 125, 158, -48, function(_, root)
        root:CreateRadio("Left", function()
            return style().textAlign == "LEFT"
        end, function()
            style().textAlign = "LEFT"
            apply("textAlign")
        end)
        root:CreateRadio("Center", function()
            return style().textAlign == "CENTER"
        end, function()
            style().textAlign = "CENTER"
            apply("textAlign")
        end)
    end, function()
        regenerate(alignment)
        alignment:OverrideText(style().textAlign == "CENTER" and "Center" or "Left")
    end)
    Editor.alertStyleAlignmentDropdown = alignment
    local colorMode
    colorMode = dropdown(text, "text", "Text color", 180, 0, -166, function(_, root)
        root:CreateRadio("Chat colors", function()
            return style().textColorMode == "chat"
        end, function()
            style().textColorMode = "chat"
            apply("textColorMode")
        end)
        root:CreateRadio("Single color", function()
            return style().textColorMode == "single"
        end, function()
            style().textColorMode = "single"
            apply("textColorMode")
        end)
        -- Class colors, a different shade for each player of the same class.
        root:CreateRadio("By teammate", function()
            return style().textColorMode == "teammate"
        end, function()
            style().textColorMode = "teammate"
            apply("textColorMode")
        end)
    end, function()
        regenerate(colorMode)
        local names = { single = "Single color", teammate = "By teammate" }
        colorMode:OverrideText(names[style().textColorMode] or "Chat colors")
    end)
    Editor.alertStyleTextColorDropdown = colorMode
    Editor.alertStyleSingleColorSwatch = swatch(text, "text", nil, "fontColor", 190, -169, function()
        return style().textColorMode == "single"
    end)
    withTooltip(Editor.alertStyleSingleColorSwatch, "Single color")
    -- Left of each message: the sender's name, their role icon, or nothing.
    local senderNames = { name = "Name", role = "Role", none = "Nothing" }
    local sender
    sender = dropdown(text, "text", "Sender", 150, 0, -214, function(_, root)
        for _, value in ipairs({ "name", "role", "none" }) do
            root:CreateRadio(senderNames[value], function()
                return style().senderDisplay == value
            end, function()
                style().senderDisplay = value
                style().showSender = value ~= "none"
                apply("senderDisplay")
            end)
        end
    end, function()
        regenerate(sender)
        sender:OverrideText(senderNames[style().senderDisplay] or "Name")
    end)
    Editor.alertStyleSenderDropdown = sender
    Editor.alertStyleNameWidthSlider = slider(text, "text", "Name column width", 40, 300, 5, "px", "nameWidth", -248)
    Editor.alertStyleNameWidthSlider.alertEnabled = function()
        return style().senderDisplay == "name"
    end
    -- My own messages: whether this style shows them, and in my color.
    local showOwn = option(text, "text", "Show my own messages", "showOwn")
    showOwn:SetPoint("TOPLEFT", 0, -314)
    Editor.alertsShowOwnCheck = showOwn
    local ownColor = option(text, "text", "In my color", "ownColorEnabled")
    ownColor:SetPoint("TOPLEFT", 24, -338)
    ownColor.alertEnabled = function() return style().showOwn end
    Editor.alertStyleOwnColorCheck = ownColor
    Editor.alertStyleOwnColorSwatch = swatch(text, "text", nil, "ownColor", 124, -340, function()
        return style().showOwn and style().ownColorEnabled
    end)
    withTooltip(Editor.alertStyleOwnColorSwatch, "My message color")
end

local function buildAlertMotionPane(ui, motion)
    local style, apply, dropdown, slider = ui.style, ui.apply, ui.dropdown, ui.slider
    local animation
    animation = dropdown(motion, "motion", "Animation", 150, 0, 0, function(_, root)
        for _, choice in ipairs({ { "Slide in", "slide" }, { "Pop (DBM style)", "grow" }, { "Fade in", "fade" }, { "None", "none" } }) do
            root:CreateRadio(choice[1], function(value)
                return style().entryAnimation == value
            end, function(value)
                style().entryAnimation = value
                apply("entryAnimation")
            end, choice[2])
        end
    end, function()
        regenerate(animation)
        local names = { slide = "Slide in", grow = "Pop (DBM style)", fade = "Fade in", none = "None" }
        animation:OverrideText(names[style().entryAnimation] or "Slide in")
    end)
    Editor.alertStyleAnimationDropdown = animation
    -- Beside Animation: the grow direction is also the direction alerts slide in.
    local grow
    grow = dropdown(motion, "motion", "Grow", 110, 160, 0, function(_, root)
        root:CreateRadio("Down", function()
            return style().growDirection == "down"
        end, function()
            addon.Alerts.SetGrowDirection(style().uid, "down")
            Editor:refreshSettings()
        end)
        root:CreateRadio("Up", function()
            return style().growDirection == "up"
        end, function()
            addon.Alerts.SetGrowDirection(style().uid, "up")
            Editor:refreshSettings()
        end)
    end, function()
        regenerate(grow)
        grow:OverrideText(style().growDirection == "up" and "Up" or "Down")
    end)
    Editor.alertStyleGrowDropdown = grow
    Editor.alertStyleDurationSlider = slider(motion, "motion", "Time on screen", 1, 10, .5, "s", "duration", -54)
    slider(motion, "motion", "Fade-out", 0, 5, .25, "s", "fade", -124)
    slider(motion, "motion", "Alerts shown at once", 1, 10, 1, "", "maxAlerts", -194)
end

local function buildAlertFlashPane(ui, flash)
    local style, apply, add, option, dropdown, slider, swatch = ui.style, ui.apply, ui.add, ui.option, ui.dropdown, ui.slider, ui.swatch
    local flashOn = option(flash, "flash", "Flash on new message", "flash")
    flashOn:SetPoint("TOPLEFT", 0, 0)
    Editor.alertStyleFlashCheck = flashOn
    Editor.alertStyleFlashColorSwatch = swatch(flash, "flash", "Flash color", "flashColor", 0, -34, function()
        return style().flash
    end)
    local flashFade = slider(flash, "flash", "Flash fade", .1, 3, .1, "s", "flashTime", -74)
    flashFade.alertEnabled = function()
        return style().flash
    end
    Editor.alertStyleFlashFadeSlider = flashFade
    local sound = option(flash, "flash", "Play a sound", "soundEnabled")
    sound:SetPoint("TOPLEFT", 0, -144)
    Editor.alertStyleSoundCheck = sound
    local soundChoice
    soundChoice = dropdown(flash, "flash", "Sound", 180, 0, -190, function(_, root)
        for _, choice in ipairs(addon.AlertSoundChoices()) do
            root:CreateRadio(choice.name, function(value)
                return style().sound == value
            end, function(value)
                style().sound = value
                apply("sound")
            end, choice.id)
        end
    end, function()
        regenerate(soundChoice)
        for _, choice in ipairs(addon.AlertSoundChoices()) do
            if choice.id == style().sound then
                soundChoice:OverrideText(choice.name)
                return
            end
        end
    end)
    soundChoice.alertEnabled = function()
        return style().soundEnabled
    end
    Editor.alertStyleSoundDropdown = soundChoice
    local preview = makeButton(flash, "Preview", 80)
    preview:SetPoint("TOPLEFT", 188, -190)
    preview:SetScript("OnClick", function() addon.Alerts.PreviewSound(style().uid) end)
    preview.alertEnabled = function()
        return style().soundEnabled
    end
    preview.ignoreAlertMaster = true
    preview.refresh = function() end
    Editor.alertStyleSoundPreviewButton = preview
    add(preview, "flash")
    local soundOwn = option(flash, "flash", "Also for my own messages", "soundOwn")
    soundOwn:SetPoint("TOPLEFT", 0, -230)
    soundOwn.alertEnabled = function()
        return style().soundEnabled
    end
    Editor.alertStyleSoundOwnCheck = soundOwn
end

local function buildAlertPositionPane(ui, position)
    local style, add, option, dropdown = ui.style, ui.add, ui.option, ui.dropdown
    local centerX = option(position, "position", "Center horizontally", "centerX")
    centerX:SetPoint("TOPLEFT", 0, 0)
    Editor.alertStyleCenterXCheck = centerX
    local centerY = option(position, "position", "Center vertically", "centerY")
    centerY:SetPoint("TOPLEFT", 0, -24)
    Editor.alertStyleCenterYCheck = centerY
    local function positionBox(label, key, minimum, maximum, y, centerKey, unit)
        local block = CreateFrame("Frame", nil, position)
        block:SetSize(200, 50)
        block:SetPoint("TOPLEFT", 0, y)
        local title = makeNote(block, "GameFontHighlightSmall")
        title:SetPoint("TOPLEFT", 0, 0)
        local box = CreateFrame("EditBox", nil, block, "InputBoxTemplate")
        box:SetSize(54, 18)
        box:SetAutoFocus(false)
        box:SetJustifyH("CENTER")
        local function clamp(value)
            return math.max(minimum, math.min(maximum, math.floor(value + .5)))
        end
        local function set(value)
            style()[key] = clamp(value)
            if key == "x" or key == "y" then
                addon.Alerts.ClampPosition(style())
            end
            Editor:requestAlertStyleApply(style().uid, key)
        end
        local function commit()
            local value = tonumber(box:GetText())
            if value then
                set(value)
                addon.Alerts.Reveal(style().uid)
            end
            block.refresh()
            box:ClearFocus()
        end
        box:SetScript("OnEnterPressed", commit)
        box:SetScript("OnEditFocusLost", function()
            if not box:HasFocus() and tonumber(box:GetText()) ~= style()[key] then
                commit()
            end
        end)
        box:SetScript("OnEscapePressed", function()
            block.refresh()
            box:ClearFocus()
        end)
        local minus = makeButton(block, "-", 22)
        minus:SetPoint("TOPLEFT", 0, -18)
        box:SetPoint("LEFT", minus, "RIGHT", 4, 0)
        local plus = makeButton(block, "+", 22)
        plus:SetPoint("LEFT", box, "RIGHT", 4, 0)
        local function nudge(direction)
            return function()
                local amount = IsShiftKeyDown and IsShiftKeyDown() and 10 or 1
                set(style()[key] + direction * amount)
                addon.Alerts.Reveal(style().uid)
                block.refresh()
            end
        end
        minus:SetScript("OnClick", nudge(-1))
        plus:SetScript("OnClick", nudge(1))
        block.minus = minus
        block.plus = plus
        if unit then
            local suffix = makeNote(block, "GameFontDisableSmall")
            suffix:SetPoint("LEFT", plus, "RIGHT", 4, 0)
            suffix:SetText(unit)
            block.unit = suffix
        end
        block.refresh = function()
            local enabled = not centerKey or not style()[centerKey]
            title:SetText(type(label) == "function" and label() or label)
            box:SetText(tostring(style()[key]))
            box:SetEnabled(enabled)
            if block.minus then
                block.minus:SetEnabled(enabled)
            end
            if block.plus then
                block.plus:SetEnabled(enabled)
            end
        end
        block.box = box
        block.title = title
        block.extraFrames = { box, title, block.minus, block.plus, block.unit }
        block.alertEnabled = function()
            return not centerKey or not style()[centerKey]
        end
        add(block, "position")
        return block, box, block.minus, block.plus
    end
    Editor.alertStyleXControl, Editor.alertStyleXBox, Editor.alertStyleXMinus, Editor.alertStyleXPlus =
        positionBox("X", "x", -4000, 4000, -58, "centerX")
    Editor.alertStyleYControl, Editor.alertStyleYBox, Editor.alertStyleYMinus, Editor.alertStyleYPlus = positionBox(function()
        return style().growDirection == "up" and "Y (bottom edge)" or "Y (top edge)"
    end, "y", -4000, 4000, -110, "centerY")
    Editor.alertStyleWidthControl, Editor.alertStyleWidthBox, Editor.alertStyleWidthMinus, Editor.alertStyleWidthPlus =
        positionBox("Width", "width", 150, 1200, -162, nil, "px")
end

-- The Alerts page keeps routing and style editing together.  The style panes
-- are separate frames so only one short group of controls is visible at once.
local function buildAlertsTab(tab, controls)
    local ui = alertControls(controls)
    local settings, add = ui.settings, ui.add
    local function layoutName(limit)
        local name = addon.window.layout.name:gsub("[%c|]", "")
        local cut = Core.Schema.cutCharacters(name, limit)
        return cut == name and name or cut .. "..."
    end
    local function ownLabel() return "Only this layout: " .. layoutName(20) end
    local scopeCaption = makeNote(tab, "GameFontHighlightSmall")
    scopeCaption:SetPoint("TOPLEFT", 0, -8)
    scopeCaption:SetText("These settings apply to:")
    local function isOwn()
        return Core.Layouts.alertsOwner(BosunDB, addon.window.layout) == addon.window.layout
    end
    local scope = makeDropdown(tab, 280, function(_, root)
        local function isSelected(own) return isOwn() == own end
        local function choose(own)
            addon.Alerts.SetLayoutOwn(own)
            Editor:refreshSettings()
        end
        root:CreateRadio("All layouts", isSelected, choose, false)
        root:CreateRadio(ownLabel(), isSelected, choose, true)
    end)
    scope:SetPoint("LEFT", scopeCaption, "RIGHT", 8, 0)
    scope.refresh = function()
        regenerate(scope)
        scope:OverrideText(isOwn() and ownLabel() or "All layouts")
    end
    withTooltip(scope, function()
        return "\"All layouts\" share one set of alert settings. \"Only this layout\" gives " .. layoutName(64)
            .. " its own copy to change. Going back to \"All layouts\" keeps that copy for next time."
    end)
    controls[#controls + 1] = scope
    Editor.alertScopeCaption, Editor.alertScopeDropdown = scopeCaption, scope
    local master = makeOption(tab, "Enable chat alerts", function()
        return settings().enabled
    end, function(value)
        settings().enabled = value
        addon.Alerts.ApplySettings()
        Editor:refreshSettings()
    end)
    master:SetPoint("TOPLEFT", 0, -31)
    Editor.alertsEnabledCheck = master
    add(master, nil, true)
    local hint = makeNote(tab, "GameFontDisableSmall")
    hint:SetPoint("LEFT", master.label, "RIGHT", 12, 0)
    hint:SetText("Shows chat from the group channel Bosun sends to.")

    local rows, rowUID = buildAlertRouting(tab, ui)
    local right = buildAlertStylePicker(tab, ui, rows, rowUID)
    local panes, names = buildAlertSubTabs(right, controls)
    buildAlertTextPane(ui, panes.text)
    buildAlertMotionPane(ui, panes.motion)
    buildAlertFlashPane(ui, panes.flash)
    buildAlertPositionPane(ui, panes.position)

    for _, item in ipairs(names) do
        item.button.setActive(item[1] == Editor.alertStyleSubTab)
        panes[item[1]]:SetShown(item[1] == Editor.alertStyleSubTab)
    end
end

StaticPopupDialogs.BOSUN_ALERT_STYLE_NAME = {
    text = "%s",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = true,
    maxLetters = 40,
    OnShow = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        if box then
            box:SetText(data.style.name)
            box:HighlightText()
            box:SetFocus()
        end
    end,
    OnAccept = function(dialog, data)
        local box = dialog.GetEditBox and dialog:GetEditBox() or dialog.editBox
        local name = box and Core.Alerts.truncateName(strtrim(box:GetText() or "")) or ""
        if name ~= "" then
            data.style.name = name
            addon.Alerts.ApplySettings()
            Editor:refreshSettings()
        end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_ALERT_STYLE_DELETE = {
    text = "Delete the alert style \"%s\"? Anything using it switches to \"%s\".",
    button1 = DELETE,
    button2 = CANCEL,
    OnAccept = function(_, data) data.delete() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs.BOSUN_LAYOUT_DELETE = {
    text = "Delete the layout \"%s\"? Characters and specs using it switch to another layout.",
    button1 = DELETE,
    button2 = CANCEL,
    OnAccept = function(_, data)
        if addon.window and data and addon.window.layout and addon.window.layout.id == data.id then addon.window:DeleteLayout() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

local function askLayoutName(prompt, name, onAccept)
    StaticPopup_Show("BOSUN_LAYOUT_NAME", prompt, nil, { name = name, onAccept = onAccept })
end

-- A color swatch: opens the game's color picker (with opacity); changes
-- preview live and Cancel restores the old color.
local function makeColorSwatch(tab, controls, label, key, x, y, isShown)
    local function layout() return addon.window:LayoutSettings() end
    local function relayout() if addon.window then addon.window:ApplyLayout(); addon.window:Render() end end
    local swatch = CreateFrame("Button", nil, tab)
    swatch:SetSize(20, 20)
    swatch:SetPoint("TOPLEFT", x, y)
    local border = swatch:CreateTexture(nil, "BACKGROUND")
    border:SetAllPoints()
    border:SetColorTexture(0.8, 0.8, 0.8, 1)
    local fill = swatch:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("TOPLEFT", 1, -1)
    fill:SetPoint("BOTTOMRIGHT", -1, 1)
    local caption = makeNote(swatch, "GameFontHighlightSmall")
    caption:SetPoint("LEFT", swatch, "RIGHT", 6, 0)
    caption:SetText(label)
    local function apply(r, g, b, a)
        local value = layout()[key]
        value[1], value[2], value[3], value[4] = r, g, b, a
        fill:SetColorTexture(r, g, b, a)
        relayout()
    end
    swatch:SetScript("OnClick", function()
        if not ColorPickerFrame and C_AddOns and C_AddOns.LoadAddOn then C_AddOns.LoadAddOn("Blizzard_ColorPickerFrame") end
        if not ColorPickerFrame then return end
        local value = layout()[key]
        ColorPickerFrame:SetupColorPickerAndShow({
            r = value[1], g = value[2], b = value[3], opacity = value[4], hasOpacity = true,
            swatchFunc = function()
                local r, g, b = ColorPickerFrame:GetColorRGB()
                apply(r, g, b, ColorPickerFrame:GetColorAlpha())
            end,
            opacityFunc = function()
                local r, g, b = ColorPickerFrame:GetColorRGB()
                apply(r, g, b, ColorPickerFrame:GetColorAlpha())
            end,
            cancelFunc = function(previous)
                apply(previous.r, previous.g, previous.b, previous.a or value[4])
            end,
        })
    end)
    swatch.refresh = function()
        local value = layout()[key]
        fill:SetColorTexture(value[1], value[2], value[3], value[4])
        swatch:SetShown(isShown == nil or isShown())
    end
    controls[#controls + 1] = swatch
end

local function buildGeneralTab(tab, controls, RIGHT_COLUMN)
    local function window() return addon.window end
    local function layout() return addon.window:LayoutSettings() end
    local function rerender() if addon.window then addon.window:Render() end end

    -- A layout menu: pick one, or (with `manage`) create/copy/rename/delete.
    local function layoutMenu(isChecked, choose, manage)
        return function(_, root)
            local win = window()
            for _, item in ipairs(win:SortedLayouts()) do
                root:CreateRadio(item.name, isChecked, choose, item.id)
            end
            if not manage then return end
            root:CreateDivider()
            root:CreateButton("New layout...", function()
                askLayoutName("Name for the new layout (starts from defaults):", "New layout",
                    function(name) window():NewLayout(name, false) end)
            end)
            root:CreateButton("Copy this layout...", function()
                askLayoutName("Name for the copy:", win.layout.name .. " copy",
                    function(name) window():NewLayout(name, true) end)
            end)
            root:CreateButton("Rename this layout...", function()
                askLayoutName("New name for this layout:", win.layout.name,
                    function(name) window():RenameLayout(name) end)
            end)
            local delete = root:CreateButton("Delete this layout", function()
                StaticPopup_Show("BOSUN_LAYOUT_DELETE", win.layout.name, nil, { id = win.layout.id })
            end)
            if #win:SortedLayouts() < 2 and delete.SetEnabled then delete:SetEnabled(false) end
        end
    end

    -- Layout: the active one, and managing them.
    sectionTitle(tab, "Layout", 0)
    local layoutDropdown = makeDropdown(tab, 220, layoutMenu(
        function(id) return window().layout.id == id end,
        function(id) window():SelectLayout(id) end, true))
    layoutDropdown:SetPoint("TOPLEFT", 0, -18)
    layoutDropdown.refresh = function()
        regenerate(layoutDropdown)
        layoutDropdown:OverrideText(window().layout.name)
    end
    controls[#controls + 1] = layoutDropdown
    Editor.layoutDropdown = layoutDropdown
    local perSpec = makeOption(tab, "Separate layouts per spec",
        function() return window().profile.perSpec end,
        function(value) window():SetPerSpec(value); Editor:refreshSettings() end)
    perSpec:SetPoint("TOPLEFT", RIGHT_COLUMN, -20)
    if addon.IsForever then perSpec:Hide() else controls[#controls + 1] = perSpec end

    -- One layout choice per spec of the player's class (ElvUI-style). The
    -- active spec's choice is the active layout.
    local specRow = CreateFrame("Frame", nil, tab)
    specRow:SetPoint("TOPLEFT", 0, -52)
    specRow:SetSize(SETTINGS_WIDTH, 42)
    Editor.specRow = specRow
    local SPEC_GAP = 6
    specRow.columns = {}
    for index = 1, 4 do
        local caption = makeNote(specRow, "GameFontNormalSmall")
        local dropdown = makeDropdown(specRow, 110, layoutMenu(
            function(id)
                local specID = GetSpecializationInfo and GetSpecializationInfo(index)
                return specID and window().profile.specLayouts[specID] == id
            end,
            function(id)
                local specID = GetSpecializationInfo and GetSpecializationInfo(index)
                if not specID then return end
                if GetSpecialization and index == GetSpecialization() then
                    window():SelectLayout(id)
                else
                    window().profile.specLayouts[specID] = id
                    Editor:refreshSettings()
                end
            end, false))
        dropdown:SetPoint("TOPLEFT", caption, "BOTTOMLEFT", 0, -3)
        specRow.columns[index] = { caption = caption, dropdown = dropdown }
    end
    specRow.refresh = function()
        local win = window()
        local count = (GetNumSpecializations and GetNumSpecializations()) or 0
        local width = math.floor((SETTINGS_WIDTH - SPEC_GAP * (math.max(count, 1) - 1)) / math.max(count, 1))
        local active = GetSpecialization and GetSpecialization()
        for index, column in ipairs(specRow.columns) do
            local specID, name
            if GetSpecializationInfo then specID, name = GetSpecializationInfo(index) end
            local shown = index <= count and specID ~= nil
            column.caption:SetShown(shown)
            column.dropdown:SetShown(shown)
            if shown then
                column.caption:ClearAllPoints()
                column.caption:SetPoint("TOPLEFT", (index - 1) * (width + SPEC_GAP), 0)
                column.caption:SetText(index == active and (name .. " |cff33ff33(active)|r") or name)
                column.dropdown:SetWidth(width)
                regenerate(column.dropdown)
                local layout = win.db.layouts[win.profile.specLayouts[specID] or win.profile.baseLayoutID]
                column.dropdown:OverrideText(layout and layout.name or "?")
            end
        end
    end
    controls[#controls + 1] = specRow

    Editor.layoutHelp = makeNote(tab, "GameFontDisableSmall")
    Editor.layoutHelp:SetWidth(SETTINGS_WIDTH)
    Editor.layoutHelp:SetSpacing(2)

    -- Everything below moves down while the spec row is shown.
    local rest = CreateFrame("Frame", nil, tab)
    rest:SetSize(SETTINGS_WIDTH, 520)
    Editor.placeGeneralRows = function(showSpecs)
        specRow:SetShown(showSpecs)
        local top = showSpecs and -104 or -52
        Editor.layoutHelp:ClearAllPoints()
        Editor.layoutHelp:SetPoint("TOPLEFT", 0, top)
        rest:ClearAllPoints()
        -- Below the help text, however many lines it wraps to.
        rest:SetPoint("TOPLEFT", Editor.layoutHelp, "BOTTOMLEFT", 0, -12)
    end

    -- Repeat limits (account-wide).
    sectionTitle(rest, "Repeat limits", 0)
    local cooldown = makeNumberBox(rest, "Same callout again after", "seconds", 1, 120,
        function() return addon.settings.cooldown end,
        function(value) addon.settings.cooldown = value; window():SetCooldowns(value, addon.settings.interval) end)
    cooldown:SetPoint("TOPLEFT", 8, -22)
    controls[#controls + 1] = cooldown.box
    Editor.cooldownBox = cooldown.box
    local interval = makeNumberBox(rest, "Any callout after another", "seconds", 0, 30,
        function() return addon.settings.interval end,
        function(value) addon.settings.interval = value; window():SetCooldowns(addon.settings.cooldown, value) end)
    interval:SetPoint("TOPLEFT", 8, -46)
    controls[#controls + 1] = interval.box

    -- End-of-key announcement (Runtime/Advertise.lua). Account-wide.
    local Advertise = addon.Advertise
    -- Full width, above the Test mode / Import / Export row.
    Editor.announceTitle = sectionTitle(rest, "Spread the word!", -276)
    local afterKey = makeOption(rest, "Announce Bosun usage after Mythic+ keys",
        function() return Advertise.Settings().advertiseAfterKey end,
        function(value) Advertise.Settings().advertiseAfterKey = value end)
    afterKey:SetPoint("TOPLEFT", 0, -294)
    if addon.IsForever then
        Editor.announceTitle:Hide()
        afterKey:Hide()
    else
        controls[#controls + 1] = afterKey
    end
    Editor.announceAfterKeyCheck = afterKey
    local announceNote = makeNote(rest, "GameFontDisableSmall")
    announceNote:SetPoint("TOPLEFT", 24, -318)
    announceNote:SetWidth(SETTINGS_WIDTH - 24)
    announceNote:SetJustifyH("LEFT")
    announceNote:SetText("\"" .. Advertise.StatsText(12, 2) .. "\"")
    if addon.IsForever then announceNote:Hide() end
    Editor.announceNote = announceNote

    -- Visibility (layout).
    sectionTitle(rest, "Panel visibility", -78)
    local hideSolo = makeOption(rest, "Hide when I'm not in a group",
        function() return layout().hideSolo end,
        function(value) layout().hideSolo = value; Editor:refreshSettings(); rerender() end)
    hideSolo:SetPoint("TOPLEFT", 0, -96)
    controls[#controls + 1] = hideSolo
    Editor.hideSoloOutside = makeOption(rest, "...and when not in an instance",
        function() return layout().hideSoloOnlyOutside end,
        function(value) layout().hideSoloOnlyOutside = value; rerender() end)
    Editor.hideSoloOutside:SetPoint("TOPLEFT", 24, -118)
    controls[#controls + 1] = Editor.hideSoloOutside
    local hideCombat = makeOption(rest, "Hide in combat",
        function() return layout().hideInCombat end,
        function(value) layout().hideInCombat = value; window():ApplyCombatHiding() end)
    hideCombat:SetPoint("TOPLEFT", 0, -140)
    controls[#controls + 1] = hideCombat
    local roleCaption = makeNote(rest, "GameFontHighlightSmall")
    roleCaption:SetPoint("TOPLEFT", RIGHT_COLUMN, -100)
    roleCaption:SetText("Show when my role is")
    for index, role in ipairs({ { "TANK", "Tank" }, { "HEALER", "Healer" }, { "DAMAGER", "Damage" } }) do
        local check = makeOption(rest, role[2],
            function() return layout().roles[role[1]] ~= false end,
            function(value) layout().roles[role[1]] = value; rerender() end)
        check:SetPoint("TOPLEFT", RIGHT_COLUMN + (index - 1) * 76, -116)
        controls[#controls + 1] = check
    end
    local roleNote = makeNote(rest, "GameFontDisableSmall")
    roleNote:SetPoint("TOPLEFT", RIGHT_COLUMN, -144)
    roleNote:SetText("Always shown when I have no role.")

    -- Opacity (layout).
    sectionTitle(rest, "Panel opacity (hide options take precedence)", -174)
    local function opacitySlider(label, key, x, y)
        local block = makeSlider(rest, label, 10, 100, 5, "%",
            function() return math.floor(layout()[key] * 100 + 0.5) end,
            function(value) layout()[key] = value / 100; window():ApplyOpacity() end)
        block:SetPoint("TOPLEFT", x, y)
        controls[#controls + 1] = block
    end
    opacitySlider("Out of combat", "opacity", 0, -194)
    opacitySlider("In combat", "opacityCombat", RIGHT_COLUMN, -194)

    local function relayout() if addon.window then addon.window:ApplyLayout(); addon.window:Render() end end
    local panelTitle = sectionTitle(rest, "Panel", 0)
    panelTitle:ClearAllPoints()
    panelTitle:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, 0)
    local scale = makeSlider(rest, "Scale", 50, 200, 5, "%",
        function() return math.floor(layout().scale * 100 + 0.5) end,
        function(value) layout().scale = value / 100; relayout() end)
    scale:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -22)
    controls[#controls + 1] = scale

    local rows = makeSlider(rest, "Callouts shown before scrolling", 1, 100, 1, "",
        function() return layout().maxRows end,
        function(value) if addon.window then layout().maxRows = value; relayout() end end)
    rows:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -92)
    controls[#controls + 1] = rows
    do
        local slider = rows.slider
        local hovering, dragging, lastChange, timer = false, false, nil, nil
        local function cancelTimer()
            if timer then timer:Cancel(); timer = nil end
        end
        local function hidePreview()
            cancelTimer()
            hovering, dragging, lastChange = false, false, nil
            if addon.window then addon.window:HideRowsPreview() end
        end
        local function showPreview(value)
            if addon.window then addon.window:ShowRowsPreview(value) end
        end
        local function scheduleHide(delay)
            cancelTimer()
            timer = C_Timer.NewTimer(delay, function()
                timer = nil
                if not hovering and not dragging and addon.window then addon.window:HideRowsPreview() end
            end)
        end
        local function afterLeave()
            local remaining = lastChange and math.max(0, 3 - (GetTime() - lastChange)) or 0
            scheduleHide(math.max(1.5, remaining))
        end
        slider:HookScript("OnEnter", function()
            hovering = true
            cancelTimer()
            if addon.window then showPreview(layout().maxRows) end
        end)
        slider:HookScript("OnLeave", function()
            hovering = false
            if not dragging and addon.window then afterLeave() end
        end)
        slider:HookScript("OnMouseDown", function()
            dragging = true; cancelTimer()
            if addon.window then showPreview(layout().maxRows) end
        end)
        slider:HookScript("OnMouseUp", function()
            dragging = false
            if not hovering and addon.window then afterLeave() end
        end)
        slider:HookScript("OnValueChanged", function(_, value, userInput)
            if not userInput or not addon.window then return end
            lastChange = GetTime()
            showPreview(value)
            scheduleHide(3)
        end)
        withTooltip(slider, "Hover or drag to see the panel's full height on screen.")
        Editor.settingsFrame:HookScript("OnHide", hidePreview)
        Editor.frame:HookScript("OnHide", hidePreview)
        Editor.rowsSlider = rows
    end
    -- Scrolling the list is blocked in combat (it moves secure buttons).
    local scrollWarning = CreateFrame("Button", nil, rows)
    scrollWarning:SetSize(14, 14)
    scrollWarning:SetPoint("LEFT", rows.title, "RIGHT", 4, 0)
    scrollWarning:SetNormalTexture("Interface\\DialogFrame\\UI-Dialog-Icon-AlertNew")
    withTooltip(scrollWarning, "The callout list can't be scrolled during combat. Callouts past the ones shown stay out of reach until combat ends, so set this high enough to show the callouts you need in a fight.")
    Editor.rowsScrollWarning = scrollWarning
    local growUp = makeOption(rest, "Title bar at the bottom (grow upward)",
        function() return layout().growUp end,
        function(value) window():SetGrowUp(value); Editor:refreshSettings() end)
    growUp:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -152)
    controls[#controls + 1] = growUp
    local topDown = makeOption(rest, "...but keep top-to-bottom order",
        function() return layout().growUpTopDown end,
        function(value) layout().growUpTopDown = value; relayout() end)
    topDown:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN + 24, -176)
    local refreshTopDown = topDown.refresh
    topDown.refresh = function()
        refreshTopDown()
        topDown:SetEnabled(layout().growUp)
        topDown.label:SetFontObject(layout().growUp and "GameFontHighlightSmall" or "GameFontDisableSmall")
    end
    controls[#controls + 1] = topDown

    -- Account-wide (Runtime/Launcher.lua).
    local minimapTitle = sectionTitle(rest, "Minimap", 0)
    minimapTitle:ClearAllPoints()
    minimapTitle:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -210)
    local minimapButton = makeOption(rest, "Show minimap button",
        function() return not addon.Launcher.Settings().hide end,
        function(value) addon.Launcher.SetHidden(not value) end)
    minimapButton:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -228)
    controls[#controls + 1] = minimapButton
    Editor.minimapButtonCheck = minimapButton

    Editor.testModeButton = makeButton(rest, "Test mode", 80)
    -- Below the announce note, however many lines it wraps to, with a gap
    -- so the row does not read as part of the Announce section.
    if addon.IsForever then
        Editor.testModeButton:SetPoint("TOPLEFT", 0, -276)
    else
        Editor.testModeButton:SetPoint("TOPLEFT", Editor.announceNote, "BOTTOMLEFT", -24, -32)
    end
    Editor.testModeButton:SetScript("OnClick", function() if addon.OpenTestMode then addon.OpenTestMode() end end)
    withTooltip(Editor.testModeButton, "Preview the callout panel as another class, spec or role, with a different group, or in another instance.")
    -- Import and Export share the bottom row with Test mode.
    local import = makeButton(rest, "Import", 64)
    import:SetPoint("LEFT", Editor.testModeButton, "RIGHT", 8, 0)
    import:SetScript("OnClick", function() Editor:showImport() end)
    local export = makeButton(rest, "Export", 64)
    export:SetPoint("LEFT", import, "RIGHT", 4, 0)
    export:SetScript("OnClick", function() Editor:showExport() end)
    Editor.importButton, Editor.exportButton = import, export
end

local function buildAppearanceTab(tab, controls, RIGHT_COLUMN)
    local function window() return addon.window end
    local function layout() return addon.window:LayoutSettings() end
    local function relayout() if addon.window then addon.window:ApplyLayout(); addon.window:Render() end end

    Editor.layoutNote = makeNote(tab, "GameFontDisableSmall")
    Editor.layoutNote:SetPoint("TOPLEFT", 0, 0)

    -- Three themed columns: Text | Button shape & icons | Colors. Separator
    -- and Sent checkmarks run across the full width below them.
    sectionTitle(tab, "Text", -20)
    local shapeTitle = sectionTitle(tab, "Button shape & icons", -20)
    shapeTitle:ClearAllPoints()
    shapeTitle:SetPoint("TOPLEFT", RIGHT_COLUMN, -20)
    local colorsTitle = sectionTitle(tab, "Colors", -20)
    colorsTitle:ClearAllPoints()
    colorsTitle:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -20)
    local fontLabel = makeNote(tab, "GameFontHighlightSmall")
    fontLabel:SetPoint("TOPLEFT", 0, -40)
    fontLabel:SetText("Font")
    local fontDropdown = makeDropdown(tab, SLIDER_WIDTH, function(_, root)
        addFontRadios(root, function(path) return layout().font == path end, function(path)
            layout().font = path
            relayout()
            Editor:refreshSettings()
        end)
    end)
    fontDropdown:SetPoint("TOPLEFT", 0, -56)
    fontDropdown.refresh = function()
        regenerate(fontDropdown)
        fontDropdown:OverrideText(addon.FontName(layout().font))
    end
    controls[#controls + 1] = fontDropdown
    Editor.fontDropdown = fontDropdown

    local fontSize = makeSlider(tab, "Font size", 8, 30, 1, "px",
        function() return layout().fontSize end,
        function(value) layout().fontSize = value; Editor:requestPanelRelayout() end)
    fontSize:SetPoint("TOPLEFT", 0, -100)
    controls[#controls + 1] = fontSize
    local height = makeSlider(tab, "Button height", 16, 48, 1, "px",
        function() return layout().buttonHeight end,
        function(value) layout().buttonHeight = value; Editor:requestPanelRelayout() end)
    height:SetPoint("TOPLEFT", RIGHT_COLUMN, -40)
    controls[#controls + 1] = height
    local spacing = makeSlider(tab, "Button padding (below 0 overlaps)", -4, 20, 1, "px",
        function() return layout().spacing end,
        function(value) layout().spacing = value; Editor:requestPanelRelayout() end)
    spacing:SetPoint("TOPLEFT", RIGHT_COLUMN, -100)
    controls[#controls + 1] = spacing

    -- Text effects (ElvUI-style): outline style and drop shadow.
    local OUTLINES = {
        { value = "", text = "None" },
        { value = "OUTLINE", text = "Outline" },
        { value = "THICKOUTLINE", text = "Thick outline" },
        { value = "MONOCHROME", text = "Monochrome" },
        { value = "MONOCHROME,OUTLINE", text = "Monochrome outline" },
    }
    local outlineLabel = makeNote(tab, "GameFontHighlightSmall")
    outlineLabel:SetPoint("TOPLEFT", 0, -166)
    outlineLabel:SetText("Outline")
    local outlineDropdown = makeDropdown(tab, SLIDER_WIDTH, function(_, root)
        for _, outline in ipairs(OUTLINES) do
            root:CreateRadio(outline.text,
                function(value) return layout().fontOutline == value end,
                function(value) layout().fontOutline = value; relayout(); Editor:refreshSettings() end,
                outline.value)
        end
    end)
    outlineDropdown:SetPoint("TOPLEFT", 0, -182)
    outlineDropdown.refresh = function()
        regenerate(outlineDropdown)
        for _, outline in ipairs(OUTLINES) do
            if outline.value == layout().fontOutline then outlineDropdown:OverrideText(outline.text) end
        end
    end
    controls[#controls + 1] = outlineDropdown
    local shadow = makeSlider(tab, "Shadow (0 = none)", 0, 3, 1, "px",
        function() return layout().fontShadow end,
        function(value) layout().fontShadow = value; Editor:requestPanelRelayout() end)
    shadow:SetPoint("TOPLEFT", 0, -226)
    controls[#controls + 1] = shadow

    -- Label alignment and filter-icon placement.
    local function choiceDropdown(label, key, choices, x, y)
        local caption = makeNote(tab, "GameFontHighlightSmall")
        caption:SetPoint("TOPLEFT", x, y)
        caption:SetText(label)
        local dropdown = makeDropdown(tab, SLIDER_WIDTH, function(_, root)
            for _, choice in ipairs(choices) do
                root:CreateRadio(choice.text,
                    function(value) return layout()[key] == value end,
                    function(value) layout()[key] = value; relayout(); Editor:refreshSettings() end,
                    choice.value)
            end
        end)
        dropdown:SetPoint("TOPLEFT", x, y - 16)
        dropdown.refresh = function()
            regenerate(dropdown)
            for _, choice in ipairs(choices) do
                if choice.value == layout()[key] then dropdown:OverrideText(choice.text) end
            end
        end
        controls[#controls + 1] = dropdown
        return dropdown
    end
    choiceDropdown("Text alignment", "textAlign", {
        { value = "LEFT", text = "Left" },
        { value = "CENTER", text = "Center" },
        { value = "RIGHT", text = "Right" },
    }, 0, -292)
    choiceDropdown("Filter icons", "iconPlacement", {
        { value = "TEXT_LEFT", text = "Before the text" },
        { value = "TEXT_RIGHT", text = "After the text" },
        { value = "EDGE_LEFT", text = "Left edge of the button" },
        { value = "EDGE_RIGHT", text = "Right edge of the button" },
    }, RIGHT_COLUMN, -166)

    local skins = {}
    for _, key in ipairs(addon.BUTTON_SKIN_ORDER) do skins[#skins + 1] = { value = key, text = addon.BUTTON_SKINS[key].name } end
    choiceDropdown("Button style", "buttonSkin", skins, SETTINGS_THIRD_COLUMN, -40)
    Editor.iconHoverScaleDropdown = choiceDropdown("Enlarge icon on hover", "iconHoverScale", {
        { value = 1, text = "Off" },
        { value = 1.25, text = "125%" },
        { value = 1.5, text = "150%" },
        { value = 1.75, text = "175%" },
        { value = 2, text = "200%" },
    }, RIGHT_COLUMN, -218)

    local function colorSwatch(label, key, y, x, isShown)
        makeColorSwatch(tab, controls, label, key, x or RIGHT_COLUMN, y, isShown or function() return layout().buttonSkin == "flat" end)
    end
    colorSwatch("Color", "fontColor", -36, 120, function() return true end)
    colorSwatch("Flat background", "flatBackground", -92, SETTINGS_THIRD_COLUMN)
    colorSwatch("Flat border", "flatBorder", -116, SETTINGS_THIRD_COLUMN)
    -- The panel frame's colors sit with the button colors.
    local hideFrame = makeOption(tab, "Hide panel frame (buttons only)",
        function() return layout().hideFrame end,
        function(value) layout().hideFrame = value; relayout(); Editor:refreshSettings() end)
    hideFrame:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -148)
    controls[#controls + 1] = hideFrame
    Editor.hideFrameCheck = hideFrame
    local function frameShown() return not layout().hideFrame end
    makeColorSwatch(tab, controls, "Panel background", "frameBackground", SETTINGS_THIRD_COLUMN, -176, frameShown)
    makeColorSwatch(tab, controls, "Panel border", "frameBorder", SETTINGS_THIRD_COLUMN, -200, frameShown)

    sectionTitle(tab, "Separator", -366)
    local thickness = makeSlider(tab, "Line thickness", 1, 8, 1, "px",
        function() return layout().separatorThickness end,
        function(value) layout().separatorThickness = value; Editor:requestPanelRelayout() end)
    thickness:SetPoint("TOPLEFT", 0, -386)
    controls[#controls + 1] = thickness
    local padding = makeSlider(tab, "Space above and below the line", 0, 20, 1, "px",
        function() return layout().separatorPadding end,
        function(value) layout().separatorPadding = value; Editor:requestPanelRelayout() end)
    padding:SetPoint("TOPLEFT", RIGHT_COLUMN, -386)
    controls[#controls + 1] = padding
    colorSwatch("Line color", "separatorColor", -388, SETTINGS_THIRD_COLUMN, function() return true end)
    -- Shows the separator on the callout panel between two sample buttons,
    -- until clicked again or the Appearance tab is left.
    Editor.separatorPreviewButton = makeButton(tab, "Preview", 110)
    Editor.separatorPreviewButton:SetPoint("TOPLEFT", SETTINGS_THIRD_COLUMN, -418)
    Editor.separatorPreviewButton:SetScript("OnClick", function()
        Editor:setSeparatorPreview(not (addon.window and addon.window.separatorPreview))
    end)
    withTooltip(Editor.separatorPreviewButton, "Show the separator on the callout panel between a sample instance callout and your groups' callouts.")

    sectionTitle(tab, "Sent checkmarks", -476)
    Editor.showCheckmarksCheck = makeOption(tab, "Show checkmarks on sent callouts",
        function() return layout().showCheckmarks end,
        function(value) layout().showCheckmarks = value; relayout() end)
    Editor.showCheckmarksCheck:SetPoint("TOPLEFT", 0, -496)
    controls[#controls + 1] = Editor.showCheckmarksCheck
    Editor.clearCheckmarksButton = makeButton(tab, "Clear checkmarks", 140)
    Editor.clearCheckmarksButton:SetPoint("TOPLEFT", 0, -522)
    Editor.clearCheckmarksButton:SetScript("OnClick", function()
        local win = window()
        Core.UsageState.reset(win.character)
        win:UpdateUsageDots()
    end)
    local clearNote = makeNote(tab, "GameFontDisableSmall")
    clearNote:SetPoint("LEFT", Editor.clearCheckmarksButton, "RIGHT", 10, 0)
    clearNote:SetText("Same as /bosun resetusage")
end

local function buildSettingsPane(frame)
    local pane = CreateFrame("Frame", nil, frame)
    pane:SetPoint("TOPLEFT", SETTINGS_LEFT, -32)
    -- Settings has no footer buttons, so it reaches nearly to the bottom.
    pane:SetSize(SETTINGS_WIDTH, FRAME_HEIGHT - 32 - 20)
    pane:Hide()
    Editor.settingsFrame = pane
    Editor.settingsControls = {}
    local RIGHT_COLUMN = SETTINGS_COLUMN

    Editor.settingsTabButtons, Editor.settingsTabFrames = {}, {}
    local previous
    local tabs = {
        { "general", "General", buildGeneralTab },
        { "appearance", "Callout List", buildAppearanceTab },
        { "alerts", "Alert Panel", buildAlertsTab },
    }
    for _, spec in ipairs(tabs) do
        local button = makeTab(pane, spec[2])
        -- The window title names the page, so the tabs start at the left edge.
        if previous then button:SetPoint("LEFT", previous, "RIGHT", 4, 0) else button:SetPoint("LEFT", pane, "TOPLEFT", 0, -9) end
        button:SetScript("OnClick", function() Editor:showSettingsTab(spec[1]) end)
        previous = button
        local content = CreateFrame("Frame", nil, pane)
        content:SetPoint("TOPLEFT", 0, -36)
        content:SetPoint("BOTTOMRIGHT")
        local first = #Editor.settingsControls + 1
        spec[3](content, Editor.settingsControls, RIGHT_COLUMN)
        for index = first, #Editor.settingsControls do Editor.settingsControls[index].settingsTab = spec[1] end
        Editor.settingsTabButtons[spec[1]], Editor.settingsTabFrames[spec[1]] = button, content
    end
    Editor:showSettingsTab("general")
end

local function buildTransferPanes(frame)
    local export = CreateFrame("Frame", nil, frame)
    export:SetPoint("TOPLEFT", FORM_LEFT, -32)
    export:SetSize(FORM_WIDTH, FRAME_HEIGHT - 32 - 50)
    export:Hide()
    Editor.exportPane = export

    local caption = makeCaption(export, "Export")
    caption:SetFontObject("GameFontNormalLarge")
    caption:SetPoint("TOPLEFT", 0, 0)
    local nameCaption = makeCaption(export, "Name")
    nameCaption:SetPoint("TOPLEFT", 0, -38)
    Editor.exportNameBox = CreateFrame("EditBox", nil, export, "InputBoxTemplate")
    Editor.exportNameBox:SetPoint("TOPLEFT", 6, -56)
    Editor.exportNameBox:SetSize(280, 24)
    Editor.exportNameBox:SetAutoFocus(false)
    Editor.exportNameBox:SetMaxLetters(40)
    Editor.exportNameBox:HookScript("OnTextChanged", function(_, userInput)
        if userInput then
            Editor.exportNameCustom = trim(Editor.exportNameBox:GetText()) ~= ""
            Editor:refreshExport()
        end
    end)

    local layoutCaption = makeCaption(export, "Include layout")
    layoutCaption:SetPoint("TOPLEFT", 0, -92)
    Editor.exportLayoutDropdown = makeDropdown(export, 220, function(_, root)
        root:CreateRadio("None", function() return Editor.exportLayoutID == nil end, function()
            Editor.exportLayoutID = nil
            Editor:refreshExport()
        end, nil)
        for _, layout in ipairs(addon.window:SortedLayouts()) do
            root:CreateRadio(layout.name, function(id) return Editor.exportLayoutID == id end, function(id)
                Editor.exportLayoutID = id
                Editor:refreshExport()
            end, layout.id)
        end
    end)
    Editor.exportLayoutDropdown:SetPoint("TOPLEFT", 0, -110)
    Editor.exportAlertSettingsCheck = makeOption(export, "Alert settings", function()
        return Editor.exportAlertSettings == true
    end, function(value)
        Editor.exportAlertSettings = value
        Editor:refreshExport()
    end)
    Editor.exportAlertSettingsCheck:SetPoint("TOPLEFT", 250, -96)
    Editor.exportAlertStylesCheck = makeOption(export, "Alert styles", function()
        return Editor.exportAlertStyles == true
    end, function(value)
        Editor.exportAlertStyles = value
        Editor:refreshExport()
    end)
    Editor.exportAlertStylesCheck:SetPoint("TOPLEFT", 250, -120)
    Editor.exportSummary = makeNote(export, "GameFontHighlightSmall")
    Editor.exportSummary:SetPoint("TOPLEFT", 0, -146)
    Editor.exportSummary:SetWidth(FORM_WIDTH)

    Editor.exportTextBox = CreateFrame("ScrollFrame", nil, export, "InputScrollFrameTemplate")
    -- Below the summary, however many lines it wraps to.
    Editor.exportTextBox:SetPoint("TOPLEFT", Editor.exportSummary, "BOTTOMLEFT", 0, -8)
    Editor.exportTextBox:SetSize(FORM_WIDTH, 250)
    Editor.exportTextBox.EditBox:SetWidth(FORM_WIDTH - 22)
    Editor.exportTextBox.EditBox:SetFontObject("ChatFontNormal")
    if Editor.exportTextBox.CharCount then Editor.exportTextBox.CharCount:Hide() end
    Editor.exportTextBox.EditBox:HookScript("OnTextChanged", function(box, userInput)
        if userInput and box:GetText() ~= Editor.exportTextValue then box:SetText(Editor.exportTextValue or "") end
    end)
    Editor.exportTextBox.EditBox:HookScript("OnEditFocusGained", function(box) box:HighlightText() end)
    Editor.exportCount = makeNote(export, "GameFontDisableSmall")
    Editor.exportCount:SetPoint("TOPLEFT", Editor.exportTextBox, "BOTTOMLEFT", 0, -6)

    local selectAll = makeButton(export, "Select all", 82)
    selectAll:SetPoint("BOTTOMLEFT", 0, 2)
    selectAll:SetScript("OnClick", function()
        for _, message in ipairs(Editor:exportMessages()) do Editor.exportSelection[message.id] = true end
        Editor:setExportNameDefault()
        Editor:refreshExport()
    end)
    local clear = makeButton(export, "Clear", 58)
    clear:SetPoint("LEFT", selectAll, "RIGHT", 5, 0)
    clear:SetScript("OnClick", function()
        Editor.exportSelection = {}
        Editor:setExportNameDefault()
        Editor:refreshExport()
    end)
    Editor.exportShareButton = makeButton(export, "Share in chat", 104)
    Editor.exportShareButton:SetPoint("LEFT", clear, "RIGHT", 5, 0)
    Editor.exportShareButton:SetScript("OnClick", function()
        if addon.Share and addon.Share.insertLink and not addon.Share.insertLink(Editor.exportNameBox:GetText(), Editor.exportTextValue) then
            Editor.exportShareNote:SetText("Open a chat box first (press Enter), then click Share in chat.")
            Editor.exportShareNote:Show()
            if C_Timer and C_Timer.After then C_Timer.After(4, function() Editor.exportShareNote:Hide() end) end
        end
    end)
    local done = makeButton(export, "Done", 58)
    done:SetPoint("RIGHT", export, "BOTTOMRIGHT", 0, 2)
    done:SetScript("OnClick", function() Editor:hideSpecialView() end)
    Editor.exportShareNote = makeNote(export, "GameFontDisableSmall")
    Editor.exportShareNote:SetPoint("BOTTOMLEFT", 0, 28)
    Editor.exportShareNote:SetWidth(FORM_WIDTH)
    Editor.exportShareNote:Hide()

    local import = CreateFrame("Frame", nil, frame)
    import:SetPoint("TOPLEFT", FORM_LEFT, -32)
    import:SetSize(FORM_WIDTH, FRAME_HEIGHT - 32 - 50)
    import:Hide()
    Editor.importPane = import
    local importCaption = makeCaption(import, "Import")
    importCaption:SetFontObject("GameFontNormalLarge")
    importCaption:SetPoint("TOPLEFT", 0, 0)
    Editor.importSource = makeNote(import, "GameFontDisableSmall")
    Editor.importSource:SetPoint("TOPLEFT", 0, -28)
    Editor.importSource:SetText("Pasted text")
    Editor.importTextBox = CreateFrame("ScrollFrame", nil, import, "InputScrollFrameTemplate")
    Editor.importTextBox:SetPoint("TOPLEFT", 0, -46)
    Editor.importTextBox:SetSize(FORM_WIDTH, 70)
    Editor.importTextBox.EditBox:SetWidth(FORM_WIDTH - 22)
    Editor.importTextBox.EditBox:SetFontObject("ChatFontNormal")
    if Editor.importTextBox.CharCount then Editor.importTextBox.CharCount:Hide() end
    Editor.importHint = makeNote(Editor.importTextBox, "GameFontDisableSmall")
    Editor.importHint:SetPoint("TOPLEFT", 8, -8)
    Editor.importHint:SetText("Paste a Bosun export (Ctrl+V)")
    Editor.importError = makeNote(import, "GameFontHighlightSmall")
    Editor.importError:SetPoint("TOPLEFT", 0, -122)
    Editor.importError:SetWidth(FORM_WIDTH)
    Editor.importError:SetTextColor(1, 0.2, 0.2)
    Editor.importError:Hide()
    Editor.importPreviewTitle = makeCaption(import, "")
    Editor.importPreviewTitle:SetFontObject("GameFontNormalLarge")
    Editor.importPreviewTitle:SetPoint("TOPLEFT", 0, -142)
    Editor.importPreviewTitle:Hide()
    Editor.importPreviewSummary = makeNote(import, "GameFontHighlightSmall")
    Editor.importPreviewSummary:SetPoint("TOPLEFT", 0, -168)
    Editor.importPreviewSummary:SetWidth(FORM_WIDTH)
    Editor.importPreviewSummary:Hide()
    Editor.importList = CreateFrame("Frame", nil, import, "WowScrollBoxList")
    -- Below the summary, however many lines it wraps to.
    Editor.importList:SetPoint("TOPLEFT", Editor.importPreviewSummary, "BOTTOMLEFT", 0, -8)
    Editor.importList:SetSize(FORM_WIDTH, 250)
    local importScrollBar = CreateFrame("EventFrame", nil, import, "MinimalScrollBar")
    importScrollBar:SetPoint("TOPLEFT", Editor.importList, "TOPRIGHT", 4, 0)
    importScrollBar:SetPoint("BOTTOMLEFT", Editor.importList, "BOTTOMRIGHT", 4, 0)
    local importView = CreateScrollBoxListLinearView()
    importView:SetElementInitializer("Button", initializeImportRow)
    importView:SetElementExtent(30)
    ScrollUtil.InitScrollBoxListWithScrollBar(Editor.importList, importScrollBar, importView)
    Editor.importFooter = makeNote(import, "GameFontHighlightSmall")
    Editor.importFooter:SetPoint("BOTTOMLEFT", 0, 30)
    Editor.importApplyButton = makeButton(import, "Import", 68)
    Editor.importApplyButton:SetPoint("BOTTOMRIGHT", -66, 2)
    Editor.importApplyButton:SetScript("OnClick", function() Editor:applyImport() end)
    local cancel = makeButton(import, "Cancel", 68)
    cancel:SetPoint("BOTTOMRIGHT", 0, 2)
    cancel:SetScript("OnClick", function() Editor:hideSpecialView() end)
    local decodeToken = 0
    Editor.importTextBox.EditBox:HookScript("OnTextChanged", function(box)
        local text = box:GetText()
        Editor.importHint:SetShown(trim(text) == "")
        decodeToken = decodeToken + 1
        local token = decodeToken
        if trim(text) == "" then Editor:decodeImport(""); return end
        C_Timer.After(0.3, function()
            if token == decodeToken and Editor.mode == "import" then Editor:decodeImport(text) end
        end)
    end)
end

-- One row of the group page's callout list: tick box, label, filter icons and
-- the callout's own switch.
local function buildPageRow(row)
    row.highlight = row:CreateTexture(nil, "HIGHLIGHT")
    row.highlight:SetAllPoints()
    row.highlight:SetColorTexture(1, 1, 1, 0.1)
    row.line = row:CreateTexture(nil, "ARTWORK")
    row.line:SetHeight(2)
    row.line:SetPoint("LEFT", 26, 0)
    row.line:SetPoint("RIGHT", -6, 0)
    row.line:SetColorTexture(1, 0.82, 0, 0.6)
    row.selectCheck = makeCheck(row, "")
    row.selectCheck:SetSize(20, 20)
    row.selectCheck:SetPoint("LEFT", 2, 0)
    row.selectCheck:SetScript("OnClick", function(self)
        Editor.pageSelection[row.message.id] = self:GetChecked() and true or nil
        Editor:refreshPageActions()
    end)
    row.onCheck = makeCheck(row, "On")
    row.onCheck:SetSize(20, 20)
    row.onCheck:SetPoint("RIGHT", -24, 0)
    row.onCheck:SetScript("OnClick", function(self) Editor:setCalloutsOn({ row.message }, self:GetChecked() and true or false) end)
    row.icons = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    row.icons:SetPoint("RIGHT", row.onCheck, "LEFT", -6, 0)
    row.labelText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    row.labelText:SetPoint("LEFT", 26, 0)
    row.labelText:SetPoint("RIGHT", row.icons, "LEFT", -6, 0)
    row.labelText:SetJustifyH("LEFT")
    row.labelText:SetWordWrap(false)
    row:SetScript("OnClick", function(self) Editor:openCallout(self.message) end)
    row:SetScript("OnEnter", function(self)
        local group = Editor:group(self.message.scope.group)
        if not group then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(Editor:calloutStatus(group, self.message), 1, 1, 1, nil, true)
        for _, line in ipairs(Editor:filterLines(self.message)) do GameTooltip:AddLine(line, 1, 1, 1, true) end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function initializePageRow(row, data)
    if not row.selectCheck then buildPageRow(row) end
    local message = data.message
    local separator = message.kind == "separator"
    row.message = message
    row:EnableMouse(not separator)
    row.line:SetShown(separator)
    for _, region in ipairs({ row.selectCheck, row.onCheck, row.icons, row.labelText }) do region:SetShown(not separator) end
    row.selectCheck:SetChecked(Editor.pageSelection[message.id] == true)
    row.onCheck:SetChecked(message.enabled ~= false)
    row.icons:SetText(separator and "" or addon.FilterIcons(message, 14, 4))
    row.labelText:SetFontObject(labelFont(message))
    row.labelText:SetText(separator and "" or listLabel(message))
end

-- The other groups and the instances, for "Move to..." and "Copy to...".
local function openTargetMenu(owner, copy)
    MenuUtil.CreateContextMenu(owner, addon.CappedMenu(function(_, root)
        local function send(scope) Editor:sendCallouts(Editor:selectedCallouts(), scope, copy) end
        local ordinary, collections = splitGroups(Editor:groups())
        local function addGroup(group)
            if group.id == Editor.pageGroupID then return end
            root:CreateButton(group.name, function() send({ kind = "global", group = group.id }) end)
        end
        for _, group in ipairs(ordinary) do addGroup(group) end
        root:CreateDivider()
        Editor:addInstanceMenu(root, function() return false end,
            function(id) send({ kind = "instance", instanceID = id }) end, Editor:instanceCounts())
        if #collections == 1 and collections[1].id == Editor.pageGroupID then collections = {} end
        addCollectionEntries(root, collections, addGroup)
    end))
end

-- The page's list with its heading, and the actions for the ticked callouts.
local function buildPageList(pane, top)
    pane.countCaption = makeCaption(pane, "")
    pane.countCaption:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", 0, top - 5)
    pane.separatorButton = makeButton(pane, "Add separator", 110)
    pane.separatorButton:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", FORM_WIDTH - 110, top)
    pane.separatorButton:SetScript("OnClick", function() Editor:addSeparator("group:" .. Editor.pageGroupID) end)
    pane.newButton = makeButton(pane, "New callout", 110)
    pane.newButton:SetPoint("RIGHT", pane.separatorButton, "LEFT", -5, 0)
    pane.newButton:SetScript("OnClick", function() Editor:requestNew("group:" .. Editor.pageGroupID) end)

    pane.selectAll = makeCheck(pane, "Select all")
    pane.selectAll:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", 0, top - 27)
    pane.selectAll:SetScript("OnClick", function(self) Editor:selectAllCallouts(self:GetChecked() and true or false) end)
    pane.actions = {}
    local x = 100
    local function addAction(text, width, onClick)
        local button = makeButton(pane, text, width)
        button:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", x, top - 28)
        button:SetScript("OnClick", onClick)
        x = x + width + 5
        pane.actions[#pane.actions + 1] = button
    end
    addAction("Turn on", 66, function() Editor:setCalloutsOn(Editor:selectedCallouts(), true) end)
    addAction("Turn off", 66, function() Editor:setCalloutsOn(Editor:selectedCallouts(), false) end)
    addAction("Move to...", 78, function(self) openTargetMenu(self, false) end)
    addAction("Copy to...", 78, function(self) openTargetMenu(self, true) end)
    addAction("Delete...", 72, function()
        local ids = {}
        for index, message in ipairs(Editor:selectedCallouts()) do ids[index] = message.id end
        StaticPopup_Show("BOSUN_EDITOR_DELETE_SELECTED", #ids == 1 and "1 callout" or #ids .. " callouts", nil, { ids = ids })
    end)

    pane.listOffset = 56 - top
    pane.list = CreateFrame("Frame", nil, pane, "WowScrollBoxList")
    pane.list:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", 0, -pane.listOffset)
    pane.list:SetWidth(FORM_WIDTH - 20)
    pane.listScrollBar = CreateFrame("EventFrame", nil, pane, "MinimalScrollBar")
    pane.listScrollBar:SetPoint("TOPLEFT", pane.list, "TOPRIGHT", 6, 0)
    pane.listScrollBar:SetPoint("BOTTOMLEFT", pane.list, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementInitializer("Button", initializePageRow)
    view:SetElementExtent(22)
    ScrollUtil.InitScrollBoxListWithScrollBar(pane.list, pane.listScrollBar, view)
end

-- Shown for a group picked in the list; refreshGroupPage fills it in.
local function buildGroupPane(frame)
    local pane = CreateFrame("Frame", nil, frame)
    pane:SetPoint("TOPLEFT", FORM_LEFT, -32)
    pane:SetSize(FORM_WIDTH, FRAME_HEIGHT - 32 - 50)
    pane:Hide()
    Editor.groupPane = pane
    local function group() return Editor:group(Editor.pageGroupID) end

    -- The title and Rename... end short of the Settings button.
    pane.title = makeCaption(pane, "")
    pane.title:SetFontObject("GameFontNormalLarge")
    pane.title:SetPoint("TOPLEFT", 0, -4)
    pane.title:SetJustifyH("LEFT")
    pane.title:SetWordWrap(false)
    pane.renameButton = makeButton(pane, "Rename...", 80)
    pane.renameButton:SetPoint("LEFT", pane.title, "RIGHT", 10, 0)
    pane.renameButton:SetScript("OnClick", function() Editor:requestRenameGroup(group()) end)

    -- A collection is opened, not switched on: its button takes the box's place.
    pane.onCheck = makeOption(pane, "On", function() return not group().off end,
        function(on) Editor:setGroupOff(group(), not on) end)
    pane.onCheck:SetPoint("TOPLEFT", 0, PAGE_STATUS_TOP)
    withTooltip(pane.onCheck, "Turns the whole group on or off. While it is off, its callouts don't show and can't be sent from your action bars. Each keeps its own setting.")
    pane.openButton = makeButton(pane, "Open on panel", 112)
    pane.openButton:SetPoint("TOPLEFT", 0, PAGE_STATUS_TOP)
    pane.openButton:SetScript("OnClick", function()
        if addon.window:IsCollectionOpen(Editor.pageGroupID) then
            addon.window:CloseCollection(Editor.pageGroupID)
        else
            Editor:openGroupOnPanel(group())
        end
        Editor:refreshPanelStatus() -- in test mode the panel itself doesn't change
    end)
    pane.status = makeNote(pane)
    pane.status:SetSpacing(2)

    pane.showIn = makeCaption(pane, "Show in")
    pane.options = {}
    local function addOption(label, x, y, get, toggle)
        local option = makeOption(pane, label, get, function()
            toggle()
            -- A refused click (the last place) has already flipped the box.
            Editor:refreshGroupPage()
        end)
        option:SetPoint("TOPLEFT", pane.showIn, "TOPLEFT", x, y)
        pane.options[#pane.options + 1] = option
    end
    addOption("Collections " .. ALL_BY_HAND, 0, -16, function() return group().manual == true end,
        function() Editor:setGroupManual(group(), not group().manual) end)
    local y
    for index, typeID in ipairs(ALL_TYPES) do
        y = -40 - math.floor((index - 1) / 4) * 24
        addOption(TYPE_LABELS[typeID], (index - 1) % 4 * 120, y, function() return Editor:groupShowsIn(group(), typeID) end,
            function() Editor:toggleGroupType(group(), typeID) end)
    end

    buildPageList(pane, y - 32)

    local function addButton(text, x, onClick)
        local button = makeButton(pane, text, 110)
        button:SetPoint("BOTTOMLEFT", x, 0)
        button:SetScript("OnClick", onClick)
        return button
    end
    pane.upButton = addButton("Move up", 0, function() Editor:moveGroup(group(), -1) end)
    pane.downButton = addButton("Move down", 115, function() Editor:moveGroup(group(), 1) end)
    pane.deleteButton = addButton("Delete group", 230, function() Editor:requestDeleteGroup(group()) end)
    pane.deleteButton:SetMotionScriptsWhileDisabled(true) -- the tooltip says why it is disabled
    withTooltip(pane.deleteButton, "A group can be deleted once it has no callouts.")
end

local function buildEditPane(frame)
    local form = CreateFrame("Frame", nil, frame)
    form:SetPoint("TOPLEFT", FORM_LEFT, -32)
    form:SetSize(FORM_WIDTH, FRAME_HEIGHT - 32 - 50)
    Editor.formFrame = form

    local labelCaption = makeCaption(form, "Button label")
    labelCaption:SetPoint("TOPLEFT", 0, 0)
    Editor.dirtyNote = makeNote(form, "GameFontNormalSmall")
    Editor.dirtyNote:SetPoint("LEFT", labelCaption, "RIGHT", 10, 0)
    Editor.dirtyNote:SetText("Unsaved changes")
    Editor.dirtyNote:SetTextColor(1, 0.7, 0.2)

    Editor.labelBox = CreateFrame("EditBox", nil, form, "InputBoxTemplate")
    Editor.labelBox:SetPoint("TOPLEFT", 6, -18)
    Editor.labelBox:SetSize(280, 24)
    Editor.labelBox:SetAutoFocus(false)
    Editor.labelBox:HookScript("OnEditFocusGained", function(box) Editor.lastSpellBox = box end)
    Editor.labelBox:SetMaxLetters(MAX_LABEL)
    Editor.labelBox:HookScript("OnTextChanged", function(_, userInput)
        if userInput then Editor:markDirty() else Editor:validate() end
    end)
    Editor.labelBox:SetScript("OnEnterPressed", function() Editor.messageBox.EditBox:SetFocus() end)
    attachUndo(Editor.labelBox, function() Editor:markDirty() end)
    saveOnCtrlS(Editor.labelBox)

    -- Button icon: drag a spell or item onto the slot, or type an icon file ID
    -- or texture path. Right-click the slot to clear it.
    local slot = CreateFrame("Button", nil, form)
    slot:SetSize(24, 24)
    slot:SetPoint("LEFT", Editor.labelBox, "RIGHT", 12, 0)
    slot:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local slotBorder = slot:CreateTexture(nil, "BACKGROUND")
    slotBorder:SetAllPoints()
    slotBorder:SetColorTexture(0.3, 0.3, 0.3, 1)
    slot.texture = slot:CreateTexture(nil, "ARTWORK")
    slot.texture:SetPoint("TOPLEFT", 1, -1)
    slot.texture:SetPoint("BOTTOMRIGHT", -1, 1)
    slot.empty = makeNote(slot, "GameFontDisableSmall")
    slot.empty:SetPoint("CENTER")
    slot.empty:SetText("?")
    slot:SetScript("OnReceiveDrag", function() Editor:iconFromCursor() end)
    slot:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            Editor:setIcon("")
        elseif not Editor:iconFromCursor() and addon.OpenIconPicker then
            -- Nothing on the cursor: browse or search icons.
            local mode, selectedID = Editor.mode, Editor.selectedID
            addon.OpenIconPicker(Editor.frame, function(icon)
                if Editor.mode == mode and Editor.selectedID == selectedID then Editor:setIcon(icon) end
            end)
        end
    end)
    withTooltip(slot, "Button icon: click to browse or search icons, drag a spell or item here, or type an icon ID or path. Right-click to clear.")
    Editor.iconSlot = slot
    Editor.iconBox = CreateFrame("EditBox", nil, form, "InputBoxTemplate")
    Editor.iconBox:SetSize(110, 22)
    Editor.iconBox:SetAutoFocus(false)
    Editor.iconBox:SetPoint("LEFT", slot, "RIGHT", 10, 0)
    saveOnCtrlS(Editor.iconBox)
    local function commitIcon(box)
        local text = trim(box:GetText())
        box:ClearFocus()
        Editor:setIcon(text)
    end
    Editor.iconBox:SetScript("OnEnterPressed", commitIcon)
    Editor.iconBox:SetScript("OnEditFocusLost", commitIcon)
    -- Typing counts as an edit right away (so Save enables and saves it).
    Editor.iconBox:HookScript("OnTextChanged", function(box, userInput)
        if userInput then Editor:setIcon(box:GetText()) end
    end)
    Editor.iconBox:SetScript("OnEscapePressed", function(box)
        box:SetText(tostring(Editor.iconValue or ""))
        box:ClearFocus()
    end)
    local iconCaption = makeNote(form, "GameFontNormalSmall")
    iconCaption:SetPoint("BOTTOMLEFT", slot, "TOPLEFT", 0, 3)
    iconCaption:SetText("Icon")

    Editor.enabledCheck = makeCheck(form, "Enabled")
    Editor.enabledCheck:SetPoint("TOPLEFT", 0, -46)
    Editor.enabledCheck:SetScript("OnClick", function() Editor:markDirty() end)

    Editor.sayCheck = makeCheck(form, "Right-click sends to /say")
    Editor.sayCheck:SetPoint("LEFT", Editor.enabledCheck.label, "RIGHT", 24, 0)
    Editor.sayCheck:SetScript("OnClick", function() Editor:markDirty() end)
    withTooltip(Editor.sayCheck, "Right-clicking this button in the callout window sends it to /say instead of group chat. Works without a group.")

    Editor.mythicPlusCheck = makeCheck(form, "Hide in Mythic+ & raid bosses")
    Editor.mythicPlusCheck:SetPoint("LEFT", Editor.sayCheck.label, "RIGHT", 12, 0)
    Editor.mythicPlusCheck:SetScript("OnClick", function() Editor:markDirty() end)
    withTooltip(Editor.mythicPlusCheck, "Leaves this callout out of the panel during a Mythic+ key and during raid boss fights. It shows again when the key or the fight ends.")
    if addon.IsForever then Editor.mythicPlusCheck:Hide() end

    buildMessageSection(form)
    buildScopeSection(form)
    buildAudienceSection(form)
    buildFooter(form)

    -- Shown for a selected separator.
    local pane = CreateFrame("Frame", nil, frame)
    pane:SetPoint("TOPLEFT", FORM_LEFT, -32)
    pane:SetSize(FORM_WIDTH, 200)
    pane:Hide()
    Editor.separatorPane = pane
    local paneTitle = makeCaption(pane, "Separator")
    paneTitle:SetFontObject("GameFontNormalLarge")
    paneTitle:SetPoint("TOPLEFT", 0, 0)
    local paneNote = makeNote(pane, "GameFontHighlightSmall")
    paneNote:SetPoint("TOPLEFT", 0, -26)
    paneNote:SetWidth(FORM_WIDTH)
    paneNote:SetSpacing(3)
    paneNote:SetText("Draws a line between the callouts above and below it, like the one between an instance's callouts and your groups' callouts. Move it with the arrows under the list.\n\nIt is only shown between two callouts that are both showing; its look is set under Settings > Callout List > Separator.")
    local removeSeparator = makeButton(pane, "Delete separator", 140)
    -- Below the note, however many lines it wraps to.
    removeSeparator:SetPoint("TOPLEFT", paneNote, "BOTTOMLEFT", 0, -12)
    Editor.removeSeparatorButton = removeSeparator
    removeSeparator:SetScript("OnClick", function()
        if Editor.mode == "separator" and Editor.selectedID then Editor:finishDelete(Editor.selectedID) end
    end)

    Editor.emptyState = makeNote(frame, "GameFontDisable")
    Editor.emptyState:SetPoint("CENTER", frame, "TOPLEFT", FORM_LEFT + FORM_WIDTH / 2, -FRAME_HEIGHT / 2)
    Editor.emptyState:SetText("Select a callout to edit, or click New.")
end

local function build()
    if Editor.frame then return Editor.frame end
    local frame = CreateFrame("Frame", addonName .. "CalloutEditor", UIParent, "ButtonFrameTemplate")
    ButtonFrameTemplate_HidePortrait(frame)
    frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetTitle("Bosun — Callouts")
    if frame.Inset then frame.Inset:Hide() end
    tinsert(UISpecialFrames, frame:GetName())
    -- Ctrl+S with no text box focused (after a checkbox or dropdown). Every
    -- key still passes on to the game; propagation can't be set in combat.
    if not InCombatLockdown() then
        frame:SetPropagateKeyboardInput(true)
        frame:EnableKeyboard(true)
        frame:SetScript("OnKeyDown", function(_, key) Editor:saveShortcut(key) end)
    end
    Editor.frame = frame

    Editor.combatNote = makeNote(frame, "GameFontNormalSmall")
    -- Right of the centred title, kept to one line so it never reaches it.
    Editor.combatNote:SetPoint("TOPRIGHT", -116, -6)
    Editor.combatNote:SetWidth(210)
    Editor.combatNote:SetJustifyH("RIGHT")
    Editor.combatNote:SetWordWrap(false)
    Editor.combatNote:SetText("Changes apply after combat")
    Editor.combatNote:SetTextColor(1, 0.7, 0.2)

    buildBrowsePane(frame)
    buildEditPane(frame)
    buildGroupPane(frame)
    buildSettingsPane(frame)
    buildTransferPanes(frame)

    local settingsButton = makeButton(frame, "Settings", 80)
    Editor.settingsButton = settingsButton
    -- Top-right of the content area; the title bar's own art covers buttons
    -- placed on it.
    settingsButton:SetPoint("TOPRIGHT", -14, -30)
    settingsButton:SetFrameLevel(frame:GetFrameLevel() + 5)
    settingsButton:SetScript("OnClick", function()
        if Editor.mode == "settings" then Editor:hideSettings()
        elseif Editor.mode == "export" or Editor.mode == "import" then Editor:hideSpecialView()
        else Editor:showSettings() end
    end)
    frame:RegisterEvent("PLAYER_REGEN_DISABLED")
    frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    frame:SetScript("OnEvent", function(_, event)
        -- InCombatLockdown() can still be false while PLAYER_REGEN_DISABLED fires.
        Editor.combatNote:SetShown(event == "PLAYER_REGEN_DISABLED" or InCombatLockdown())
    end)
    frame:HookScript("OnShow", function() Editor.combatNote:SetShown(InCombatLockdown()) end)
    -- Closing (X, Escape, Close) with unsaved edits asks first.
    frame:HookScript("OnHide", function(self)
        hideIconPicker()
        -- A real close forgets where Done would have returned.
        if not Editor.dirty then Editor.beforeSpecialView, Editor.beforeSettings = nil, nil end
        if addon.Alerts then addon.Alerts.SetEditing(false) end
        if not Editor.dirty then Editor:setSeparatorPreview(false) end
        if Editor.dirty then
            self:Show()
            Editor:guard(function() self:Hide() end)
        end
    end)

    frame:Hide()
    return frame
end

-- Open the editor, optionally on one callout. Unsaved edits are protected.
function addon.OpenEditor(messageID)
    local frame = build()
    if not Editor.indexListening and not addon.SpellIndex.isDone() then
        Editor.indexListening = true
        Editor.spellIndexNote:SetText(("Indexing spells… %d%%"):format(math.floor(addon.SpellIndex.progress() * 100)))
        addon.SpellIndex.build(function(progress)
            Editor.spellIndexNote:SetText(("Indexing spells… %d%%"):format(math.floor(progress * 100)))
        end, function()
            Editor.spellIndexNote:SetText("")
            Editor.indexListening = false
        end, "editor")
    end
    local wasShown = frame:IsShown()
    if not wasShown then
        Editor.search:SetText("")
        Editor.collapsedGroups = {}
        Editor:setFilter(currentInstanceID() or "all")
        Editor:setAllCollapsed(true)
        Editor:showEmpty()
        frame:Show()
    end
    frame:Raise()
    local message = messageID and Editor:store():get(messageID)
    if not message then return end
    -- Already editing it: nothing to switch (and nothing to confirm).
    if Editor.mode == "edit" and Editor.selectedID == messageID then return end
    Editor:openCallout(message)
end

function addon.OpenImportPreview(text, sourceLabel)
    addon.OpenEditor()
    Editor.pendingImport = { text = text or "", sourceLabel = sourceLabel }
    local function applyPending()
        local pending = Editor.pendingImport
        Editor.pendingImport = nil
        if not pending then return end
        Editor.importSource:SetText(pending.sourceLabel and ("From " .. pending.sourceLabel) or "Pasted text")
        Editor.importTextBox.EditBox:SetText(pending.text)
        Editor:decodeImport(pending.text)
    end
    if Editor.mode == "import" then applyPending()
    else Editor:showImport(applyPending, function() Editor.pendingImport = nil end) end
end

-- Shift-clicking a spell while an editor box has focus inserts {spell:ID}
-- (the game's own handler finds no chat box to insert into).
local lastInsert
local function onInsertLink(link)
    local spellID = spellFromLink(link)
    if not (spellID and Editor.frame and Editor.frame:IsShown()) then return end
    local box = Editor.messageBox.EditBox:HasFocus() and Editor.messageBox.EditBox
        or (Editor.labelBox:HasFocus() and Editor.labelBox) or nil
    if not box then return end
    -- Both the current and the deprecated function may fire for one click.
    local stamp = tostring(link) .. GetTime()
    if stamp == lastInsert then return end
    lastInsert = stamp
    Editor:insertSpell(box, spellID)
end
if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", onInsertLink) end
if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", onInsertLink) end

-- Build hidden once the runtime exists, so opening only shows the frame.
local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:SetScript("OnEvent", function(self)
    self:UnregisterAllEvents()
    if C_Timer and C_Timer.After then C_Timer.After(0, build) else build() end
end)

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.edit = function() addon.OpenEditor() end
addon.SlashSubcommands.import = function() addon.OpenImportPreview("") end

function addon.OpenSettings()
    addon.OpenEditor()
    if Editor.mode ~= "settings" then Editor:showSettings() end
end
addon.SlashSubcommands.settings = addon.OpenSettings
