local addonName, addon = ...
-- Icon picker for a callout's button icon.
--   Browse: the icons the game offers macros (IconDataProviderMixin, the same
--   source as the Macro window's picker), filterable to spell or item icons.
--   Search: icon files have no names in the client, so searching goes through
--   spells instead: the first search builds an index of spell names -> icons
--   by walking spell IDs a slice per frame (like WeakAuras' icon search).
--   A number is looked up directly, as a spell ID and as an icon file ID.
local Picker = {}
addon.IconPicker = Picker

local COLUMNS, CELL, GAP = 9, 36, 4
local ROW_HEIGHT = CELL + GAP
local MAX_SPELL_ID = 1500000
local SLICE_SECONDS = 0.008
local MAX_RESULTS = 900

-- Spell name index ---------------------------------------------------------

local index = { names = {}, labels = {}, icons = {}, done = false, building = false, scanned = 0 }

-- The finished index is kept in its own saved variable so reloads don't
-- rescan. It is rebuilt when the game build changes (new spells and icons)
-- and after CACHE_MAX_AGE regardless.
local CACHE_VERSION = 1
local CACHE_MAX_AGE = 14 * 24 * 60 * 60
local CHUNK_ENTRIES = 20000

local function gameBuild()
    local _, build = GetBuildInfo()
    return tostring(build)
end

local function loadCache()
    local cache = BosunIconCache
    if type(cache) ~= "table" or cache.version ~= CACHE_VERSION or cache.build ~= gameBuild()
        or cache.maxID ~= MAX_SPELL_ID or type(cache.created) ~= "number" or time() - cache.created > CACHE_MAX_AGE
        or type(cache.chunks) ~= "table" then
        return false
    end
    local names, labels, icons = {}, {}, {}
    for _, chunk in pairs(cache.chunks) do
        if type(chunk) ~= "string" then return false end
    end
    for _, chunk in ipairs(cache.chunks) do
        for icon, name in chunk:gmatch("([^\t\n]+)\t([^\n]+)") do
            local n = #names + 1
            names[n], labels[n], icons[n] = name:lower(), name, tonumber(icon) or icon
        end
    end
    if #names == 0 then return false end
    index.names, index.labels, index.icons = names, labels, icons
    index.done, index.scanned = true, MAX_SPELL_ID
    return true
end

local function saveCache()
    local chunks, lines = {}, {}
    for i = 1, #index.labels do
        lines[#lines + 1] = tostring(index.icons[i]) .. "\t" .. index.labels[i]:gsub("[\t\n]", " ")
        if #lines >= CHUNK_ENTRIES then chunks[#chunks + 1] = table.concat(lines, "\n"); lines = {} end
    end
    if #lines > 0 then chunks[#chunks + 1] = table.concat(lines, "\n") end
    BosunIconCache = { version = CACHE_VERSION, build = gameBuild(), created = time(), maxID = MAX_SPELL_ID, chunks = chunks }
end

-- For the load check.
Picker.cacheForTests = { index = index, save = saveCache, load = loadCache,
    reset = function() index.names, index.labels, index.icons, index.done = {}, {}, {}, false end }

local function buildIndex(onProgress, onDone)
    if not index.done then loadCache() end
    if index.done then onDone(); return end
    index.onProgress, index.onDone = onProgress, onDone
    if index.building then return end
    index.building = true
    local seen = {}
    local nextID = 1
    local function step()
        local deadline = debugprofilestop() + SLICE_SECONDS * 1000
        while nextID <= MAX_SPELL_ID and debugprofilestop() < deadline do
            local name = C_Spell.GetSpellName(nextID)
            if name and name ~= "" then
                local icon = C_Spell.GetSpellTexture(nextID)
                if icon then
                    local lower = name:lower()
                    local key = lower .. "\0" .. icon
                    if not seen[key] then
                        seen[key] = true
                        local n = #index.names + 1
                        index.names[n], index.labels[n], index.icons[n] = lower, name, icon
                    end
                end
            end
            nextID = nextID + 1
        end
        index.scanned = nextID - 1
        if nextID <= MAX_SPELL_ID then
            if index.onProgress then index.onProgress(index.scanned / MAX_SPELL_ID) end
            C_Timer.After(0, step)
        else
            seen = nil
            index.done, index.building = true, false
            saveCache()
            if index.onDone then index.onDone() end
        end
    end
    step()
end

-- An all-digit query is read both ways: as a spell ID (that spell's icon) and
-- as an icon file ID. The client can't say whether a file ID exists, so that
-- one is offered as typed.
local function idMatches(query)
    local icons, labels = {}, {}
    if type(query) ~= "string" then return icons, labels end
    local id = #query <= 9 and query:match("^%d+$") and tonumber(query)
    if not id or id == 0 then return icons, labels end
    -- The second return is the spell's own icon when an override replaces it.
    local icon, original = C_Spell.GetSpellTexture(id)
    icon = original or icon
    if icon then
        local name = C_Spell.GetSpellName(id)
        icons[1] = icon
        labels[icon] = ((name and name ~= "") and name or "Spell") .. " (spell " .. id .. ")"
    end
    if icon ~= id then
        icons[#icons + 1] = id
        labels[id] = "Icon file " .. id
    end
    return icons, labels
end

-- Unique icons whose spell name contains `query`, with the first matching name.
-- `icons` and `labels` are results to list first (the ID matches).
local function search(query, icons, labels)
    icons, labels = icons or {}, labels or {}
    local seen = {}
    for _, icon in ipairs(icons) do seen[icon] = true end
    for i = 1, #index.names do
        local icon = index.icons[i]
        if not seen[icon] and index.names[i]:find(query, 1, true) then
            seen[icon] = true
            icons[#icons + 1] = icon
            labels[icon] = index.labels[i]
            if #icons >= MAX_RESULTS then break end
        end
    end
    return icons, labels
end

Picker.cacheForTests.idMatches, Picker.cacheForTests.search = idMatches, search

-- Browse data --------------------------------------------------------------

local function browseIcons(kind)
    local provider = CreateAndInitFromMixin(IconDataProviderMixin, IconDataProviderExtraType.None)
    if kind ~= "all" and provider.SetIconTypes then
        provider:SetIconTypes({ kind == "items" and IconDataProviderIconType.Item or IconDataProviderIconType.Spell })
    end
    local icons = {}
    for i = 1, provider:GetNumIcons() do icons[#icons + 1] = provider:GetIconByIndex(i) end
    provider:Release()
    return icons
end

-- UI -----------------------------------------------------------------------

function Picker:setIcons(icons, labels)
    self.labels = labels or {}
    local provider = CreateDataProvider()
    for start = 1, #icons, COLUMNS do
        local row = {}
        for i = start, math.min(start + COLUMNS - 1, #icons) do row[#row + 1] = icons[i] end
        provider:Insert({ icons = row })
    end
    self.scrollBox:SetDataProvider(provider)
    self.count:SetText(#icons .. " icons")
end

function Picker:showBrowse()
    self.status:SetText("")
    self:setIcons(browseIcons(self.kind))
end

-- Empty the search box without starting a search (the caller shows the grid).
function Picker:clearSearch()
    self.searchToken = (self.searchToken or 0) + 1
    self.clearing = true
    self.search:SetText("")
    self.clearing = nil
end

function Picker:applySearch()
    local query = strtrim(self.search:GetText() or ""):lower()
    local icons, labels = idMatches(query)
    -- ID matches show at once; name matches join them when the index is ready.
    if #icons > 0 then self.status:SetText(""); self:setIcons(icons, labels) end
    if #query < 2 then
        if #icons == 0 then self:showBrowse() end
        return
    end
    buildIndex(function(progress)
        self.status:SetText(("Indexing spell names... %d%%"):format(math.floor(progress * 100)))
    end, function()
        self.status:SetText("")
        local current = strtrim(self.search:GetText() or ""):lower()
        if #current < 2 then return end
        self:setIcons(search(current, idMatches(current)))
    end)
end

local function initializeRow(row, data)
    if not row.cells then
        row.cells = {}
        for column = 1, COLUMNS do
            local cell = CreateFrame("Button", nil, row)
            cell:SetSize(CELL, CELL)
            cell:SetPoint("LEFT", (column - 1) * (CELL + GAP), 0)
            cell.texture = cell:CreateTexture(nil, "ARTWORK")
            cell.texture:SetAllPoints()
            cell:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
            cell:SetScript("OnClick", function(self)
                if self.icon and Picker.onPick then Picker.onPick(self.icon) end
                Picker.frame:Hide()
            end)
            cell:SetScript("OnEnter", function(self)
                if not self.icon then return end
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                local label = Picker.labels and Picker.labels[self.icon]
                GameTooltip:SetText(label or "Icon", 1, 1, 1)
                GameTooltip:AddLine("Icon " .. tostring(self.icon), 0.7, 0.7, 0.7)
                GameTooltip:Show()
            end)
            cell:SetScript("OnLeave", function() GameTooltip:Hide() end)
            row.cells[column] = cell
        end
    end
    for column, cell in ipairs(row.cells) do
        local icon = data.icons[column]
        cell.icon = icon
        cell.texture:SetTexture(icon)
        cell:SetShown(icon ~= nil)
    end
end

local function build()
    if Picker.frame then return Picker.frame end
    local frame = CreateFrame("Frame", addonName .. "IconPicker", UIParent, "BackdropTemplate")
    frame:SetSize(COLUMNS * (CELL + GAP) + 44, 470)
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    frame:SetBackdropColor(0.05, 0.05, 0.05, 0.96)
    tinsert(UISpecialFrames, frame:GetName())
    Picker.frame = frame

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 14, -12)
    title:SetText("Choose an icon")
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)

    Picker.search = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
    Picker.search:SetPoint("TOPLEFT", 18, -36)
    Picker.search:SetSize(210, 22)
    if Picker.search.Instructions then Picker.search.Instructions:SetText("Spell name, spell ID or icon ID") end
    Picker.search:HookScript("OnTextChanged", function()
        -- Search after a short pause in typing. The picker's own clears
        -- already show the browse grid; the box's clear button does not.
        if Picker.clearing then return end
        Picker.searchToken = (Picker.searchToken or 0) + 1
        local token = Picker.searchToken
        C_Timer.After(0.3, function() if token == Picker.searchToken then Picker:applySearch() end end)
    end)

    Picker.kind = "all"
    local kinds = { { "all", "All icons" }, { "spells", "Spell icons" }, { "items", "Item icons" } }
    local dropdown = CreateFrame("DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
    dropdown:SetWidth(130)
    dropdown:SetPoint("LEFT", Picker.search, "RIGHT", 10, 0)
    dropdown:SetupMenu(addon.CappedMenu(function(_, root)
        for _, kind in ipairs(kinds) do
            root:CreateRadio(kind[2], function(value) return Picker.kind == value end,
                function(value) Picker.kind = value; Picker:clearSearch(); Picker:showBrowse() end, kind[1])
        end
    end))

    Picker.status = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    Picker.status:SetPoint("TOPLEFT", 18, -62)
    Picker.count = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    Picker.count:SetPoint("TOPRIGHT", -18, -62)

    Picker.scrollBox = CreateFrame("Frame", nil, frame, "WowScrollBoxList")
    Picker.scrollBox:SetPoint("TOPLEFT", 16, -80)
    Picker.scrollBox:SetPoint("BOTTOMRIGHT", -28, 14)
    local bar = CreateFrame("EventFrame", nil, frame, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", Picker.scrollBox, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", Picker.scrollBox, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementInitializer("Frame", initializeRow)
    view:SetElementExtent(ROW_HEIGHT)
    ScrollUtil.InitScrollBoxListWithScrollBar(Picker.scrollBox, bar, view)

    frame:Hide()
    return frame
end

-- Open next to `anchor`; `onPick(icon)` receives the chosen file ID or path.
function addon.OpenIconPicker(anchor, onPick)
    local frame = build()
    Picker.onPick = onPick
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 12, 0)
    Picker:clearSearch()
    Picker:showBrowse()
    frame:Show()
    frame:Raise()
end
