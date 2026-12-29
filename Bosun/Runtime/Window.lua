local addonName, addon = ...
local Core = addon.Core
-- Seconds before the same callout, and before any callout, can be sent again.
local DEFAULT_COOLDOWN, DEFAULT_INTERVAL = 4, 0.7
local MAX_ROWS = 100
local ROW_HEIGHT = 25
local DEFAULT_WIDTH, MIN_WIDTH, MAX_WIDTH = 330, 170, 600
local COLLAPSED_HEIGHT = 36
-- Rows start 32px below the top; the last button keeps a margin above the
-- bottom border.
local LIST_TOP, BOTTOM_MARGIN = 32, 7
-- The panel is never shorter than this, however few or short its buttons.
local MIN_PANEL_HEIGHT = 57

-- Every menu (and submenu) longer than this scrolls at a capped height, so
-- long lists such as fonts or instances never run off the screen.
local MENU_SCROLL_AFTER = 14
local MENU_MAX_HEIGHT = 300
function addon.CapMenu(description)
    if not (description and description.EnumerateElementDescriptions) then return end
    local count = 0
    for _, child in description:EnumerateElementDescriptions() do
        count = count + 1
        addon.CapMenu(child)
    end
    if count > MENU_SCROLL_AFTER and description.SetScrollMode then description:SetScrollMode(MENU_MAX_HEIGHT) end
end

-- Wraps a menu generator so its menu is capped after it is built.
function addon.CappedMenu(generator)
    return function(owner, root, ...)
        generator(owner, root, ...)
        addon.CapMenu(root)
    end
end

-- FontString:SetFont returns nothing in 12.x, so its result cannot say
-- whether a font loaded; an unusable font file raises an error instead. Try
-- the chosen face, and use the standard font only when that fails.
function addon.ApplyFont(text, path, size, flags)
    if path and pcall(text.SetFont, text, path, size, flags) then return true end
    if STANDARD_TEXT_FONT then pcall(text.SetFont, text, STANDARD_TEXT_FONT, size, flags) end
    return false
end

-- Inline texture markup: |Ticon:size:size|t.
local function textureMarkup(icon, size)
    return "|T" .. icon .. ":" .. size .. ":" .. size .. "|t"
end

-- Window height for `rows` buttons: where the last button really ends (so
-- negative spacing never pushes it past the border), plus the margin.
local function heightForRows(rows, rowHeight, buttonHeight, gap)
    return LIST_TOP + (rows - 1) * rowHeight + buttonHeight + BOTTOM_MARGIN + (gap or 0)
end

local function rowsForHeight(height, rowHeight, buttonHeight)
    local rows = math.floor((height - LIST_TOP - BOTTOM_MARGIN - buttonHeight) / rowHeight + 0.5) + 1
    return math.max(1, math.min(MAX_ROWS, rows))
end

-- Icons that show a callout is limited by the player's role or class/spec:
-- the Group Finder role icons, class icons for "any <class>", and the spec's
-- own icon for a specific spec.
local ROLE_ATLAS = { TANK = "UI-LFG-RoleIcon-Tank", HEALER = "UI-LFG-RoleIcon-Healer", DAMAGER = "UI-LFG-RoleIcon-DPS" }
local MAX_FILTER_ICONS = 3

local function classFileForID(classID)
    local _, classFile = GetClassInfo(classID)
    return classFile
end

local function specIcon(specID)
    if not GetSpecializationInfoByID then return nil end
    local _, _, _, icon = GetSpecializationInfoByID(specID)
    return icon
end

-- A dispel entry's spell icon; "No one can" tints it red so the two states differ.
local function dispelIcon(entry, size)
    local dispel = Core.Filters.dispelByID[entry.dispel]
    local icon = dispel and C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(dispel.spellID)
    if not icon then return nil end
    if entry.state == "none" then
        return "|T" .. icon .. ":" .. size .. ":" .. size .. ":0:0:64:64:0:64:0:64:255:70:70|t", icon .. ":none"
    end
    return textureMarkup(icon, size), icon
end

-- Every filter's icon, in order: my class/spec, role, then group/CC filters.
function addon.FilterIconList(message, size)
    local filters = message and message.filters or {}
    size = size or 14
    local icons, seen = {}, {}
    local function addMarkup(key, markup)
        if key and markup and not seen[key] then seen[key] = true; icons[#icons + 1] = markup end
    end
    local function addAtlas(atlas)
        addMarkup(atlas, atlas and CreateAtlasMarkup and CreateAtlasMarkup(atlas, size, size))
    end
    local function addTexture(texture)
        addMarkup(texture, texture and textureMarkup(texture, size))
    end
    local function addEntry(entry)
        if type(entry) ~= "table" then return end
        local group = entry.group ~= nil and Core.Filters.GROUPS[entry.group]
        if entry.group ~= nil then
            if group then addTexture(C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(group.spellID)) end
        elseif entry.cc ~= nil then
            local cc = Core.Filters.ccByID[entry.cc]
            if cc then addTexture(C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(cc.spellID)) end
        elseif entry.dispel ~= nil then
            local markup, key = dispelIcon(entry, size)
            addMarkup(key, markup)
        elseif entry.dps ~= nil then
            local dps = Core.Filters.DPS_TYPES[entry.dps]
            if dps then addTexture(C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(dps.spellID)) end
        elseif entry.specID then addTexture(specIcon(entry.specID)) else
            local classFile = classFileForID(entry.classID)
            addAtlas(classFile and GetClassAtlas and GetClassAtlas(classFile))
        end
    end
    for _, entry in ipairs(filters.me or {}) do addEntry(entry) end
    -- Callouts saved before class/spec entries.
    for _, classID in ipairs(filters.classes or {}) do addEntry({ classID = classID }) end
    for _, specID in ipairs(filters.specs or {}) do addEntry({ specID = specID }) end
    for _, role in ipairs(filters.roles or {}) do addAtlas(ROLE_ATLAS[role]) end
    for _, entry in ipairs(filters.party or {}) do addEntry(entry) end
    return icons
end

function addon.FilterIcons(message, size, limit)
    local icons = addon.FilterIconList(message, size)
    if #icons == 0 then return "" end
    limit = limit or MAX_FILTER_ICONS
    local shown = {}
    for index = 1, math.min(#icons, limit) do shown[#shown + 1] = icons[index] end
    return table.concat(shown, "")
end

-- Panel icons: only the filter value that is active right now, e.g. the
-- player's current role for a Tank/Healer callout, the matching class or spec
-- entry, and the group member that satisfied a "When my group has..." filter.
local function entryIcon(entry, size)
    if type(entry) ~= "table" then return nil end
    local group = entry.group ~= nil and Core.Filters.GROUPS[entry.group]
    if entry.group ~= nil then
        if not group then return nil end
        local icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(group.spellID)
        return icon and textureMarkup(icon, size)
    elseif entry.cc ~= nil then
        local cc = Core.Filters.ccByID[entry.cc]
        local icon = cc and C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(cc.spellID)
        return icon and textureMarkup(icon, size)
    elseif entry.dispel ~= nil then
        return (dispelIcon(entry, size))
    elseif entry.dps ~= nil then
        local dps = Core.Filters.DPS_TYPES[entry.dps]
        local icon = dps and C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(dps.spellID)
        return icon and textureMarkup(icon, size)
    elseif entry.specID then
        local icon = specIcon(entry.specID)
        return icon and textureMarkup(icon, size)
    end
    local classFile = classFileForID(entry.classID)
    local atlas = classFile and GetClassAtlas and GetClassAtlas(classFile)
    return atlas and CreateAtlasMarkup and CreateAtlasMarkup(atlas, size, size)
end

local function matchingEntry(entries, members)
    for _, member in ipairs(members or {}) do
        for _, entry in ipairs(entries or {}) do
            if Core.Filters.entryMatches(entry, member) then return entry end
        end
    end
end

function addon.ActiveFilterIcons(message, context, size)
    local filters = message and message.filters or {}
    size = size or 14
    local parts = {}
    local me = { { classID = context.classID, specID = context.specID, role = context.role, talents = context.talents } }
    local mine = matchingEntry(filters.me, me)
    if mine then parts[#parts + 1] = entryIcon(mine, size) end
    if not mine and ((filters.classes and #filters.classes > 0) or (filters.specs and #filters.specs > 0)) then
        -- Pre-entry callouts: show the player's own spec or class.
        local legacy = (filters.specs and #filters.specs > 0) and { specID = context.specID } or { classID = context.classID }
        parts[#parts + 1] = entryIcon(legacy, size)
    end
    if filters.roles and #filters.roles > 0 and ROLE_ATLAS[context.role] and CreateAtlasMarkup then
        parts[#parts + 1] = CreateAtlasMarkup(ROLE_ATLAS[context.role], size, size)
    end
    local party
    for _, entry in ipairs(filters.party or {}) do
        if Core.Filters.partyEntryMatches(entry, context.party, me[1]) then party = entry; break end
    end
    if party then parts[#parts + 1] = entryIcon(party, size) end
    if #parts == 0 then return "" end
    return table.concat(parts, "") .. " "
end

-- Spell IDs beyond a sane size are left as text rather than passed to the API.
local function spellIDFrom(id)
    if #id > Core.Normalize.MAX_SPELL_ID_DIGITS then return nil end
    return tonumber(id)
end

-- Spells whose data is not cached yet have no link or name; ask the client
-- to load them and re-render when they arrive (see SPELL_DATA_LOAD_RESULT).
-- true while a request is pending, "loaded" once it has arrived.
local requestedSpells = {}
local function requestSpell(spellID)
    if requestedSpells[spellID] or not (C_Spell and C_Spell.RequestLoadSpellData) then return end
    requestedSpells[spellID] = true
    C_Spell.RequestLoadSpellData(spellID)
end

-- {spell:ID} tokens -> real chat links when sending. An uncached spell falls
-- back to its name (or is dropped) rather than sending the raw token.
function addon.ExpandLinks(line)
    return (line:gsub(Core.Normalize.SPELL_TOKEN, function(id)
        local spellID = spellIDFrom(id)
        if not spellID then return "{spell:" .. id .. "}" end
        local link = C_Spell and C_Spell.GetSpellLink and C_Spell.GetSpellLink(spellID)
        if link then return link end
        requestSpell(spellID)
        local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
        return name and ("[" .. name .. "]") or ""
    end))
end

-- {spell:ID} tokens for display: the spell's icon, optionally with its name.
function addon.RenderSpellTokens(text, size, withName)
    return (tostring(text or ""):gsub(Core.Normalize.SPELL_TOKEN, function(rawID)
        local id = spellIDFrom(rawID)
        if not id then return "{spell:" .. rawID .. "}" end
        if not (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)) then requestSpell(id) end
        local icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(id)
        local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
        local markup = icon and textureMarkup(icon, size) or ""
        if withName then return markup .. "|cff71d5ff[" .. (name or ("spell " .. id)) .. "]|r" end
        return markup ~= "" and markup or ("[" .. (name or id) .. "]")
    end))
end

-- A callout's own button icon (texture file ID or path), as markup.
function addon.ButtonIcon(message, size)
    local icon = message and message.icon
    if icon == nil or icon == "" or not Core.Normalize.validIcon(icon) then return "" end
    return "|T" .. tostring(icon) .. ":" .. size .. ":" .. size .. "|t "
end

-- Icons inside a button scale with its height so they always fit.
local function iconSizeFor(buttonHeight)
    return math.max(8, math.min(32, math.floor(buttonHeight * 0.62 + 0.5)))
end

local function buttonIconTexture(message)
    local icon = message and message.icon
    if icon == nil or icon == "" or not Core.Normalize.validIcon(icon) then return nil end
    return icon
end

-- Chat's own placeholders, filled in by the game when the line is sent:
-- shown as gray <target> etc. wherever a callout is displayed, sent as typed.
local CHAT_SUBSTITUTIONS = { t = "<target>", f = "<focus>", m = "<mouseover>" }
function addon.RenderChatSubstitutions(text)
    return (tostring(text or ""):gsub("%%([tfm])", function(code)
        return "|cff999999" .. CHAT_SUBSTITUTIONS[code] .. "|r"
    end))
end

local function renderedMarkers(text)
    return addon.RenderChatSubstitutions(addon.RenderSpellTokens(Core.Markers.render(text), 14, true))
end

local function bodyHash(body)
    local hash = 5381
    body = type(body) == "string" and body or ""
    for index = 1, #body do hash = (hash * 33 + body:byte(index)) % 2147483647 end
    return tostring(hash)
end

local function copyTable(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copyTable(item) end
    return result
end

function addon.CurrentContentType()
    if addon.IsForever then
        local inType, ignored
        if type(IsInInstance) == "function" then
            local ok
            ok, ignored, inType = pcall(IsInInstance)
            if not ok then inType = nil end
        end
        local name, apiType, rawID
        if type(GetInstanceInfo) == "function" then
            local ok
            ok, name, apiType, ignored, ignored, ignored, ignored, ignored, rawID = pcall(GetInstanceInfo)
            if not ok then name, apiType, rawID = nil, nil, nil end
        end
        if addon.IsSecret(name) then name = nil end
        if addon.IsSecret(inType) then inType = nil end
        if addon.IsSecret(apiType) then apiType = nil end
        if addon.IsSecret(rawID) then rawID = nil end
        local mapID
        if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
            local ok, value = pcall(C_Map.GetBestMapForUnit, "player")
            if ok and not addon.IsSecret(value) then mapID = value end
        end
        local item = addon.Catalog.classify(rawID, mapID, apiType or inType, name)
        return item and item.contentType or nil, rawID, mapID, item and item.id or nil
    end
    local _, inInstanceType = IsInInstance()
    local instanceName, apiInstanceType, _, _, _, _, _, rawInstanceID = GetInstanceInfo()
    local instanceType = apiInstanceType or inInstanceType
    local uiMapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    -- GetInstanceInfo's instance ID and C_Map's UI map ID are independent.
    -- The catalog decides whether either has a verified exact mapping.
    local catalogItem = addon.Catalog.classify(rawInstanceID, uiMapID, instanceType, instanceName)
    return catalogItem and catalogItem.contentType or nil, rawInstanceID, uiMapID, catalogItem and catalogItem.id or nil
end

local function currentSpecID()
    local spec = GetSpecialization and GetSpecialization()
    return spec and GetSpecializationInfo and select(1, GetSpecializationInfo(spec)) or nil
end

local challengeEnded = false

local function mythicPlusActive()
    if addon.IsForever then return false end
    local api = C_ChallengeMode
    if type(api) ~= "table" then return false end
    local active
    if type(api.IsChallengeModeActive) == "function" then
        local ok, value = pcall(api.IsChallengeModeActive)
        if not ok or addon.IsSecret(value) then return false end
        active = value == true
    elseif type(api.GetActiveChallengeMapID) == "function" then
        local ok, value = pcall(api.GetActiveChallengeMapID)
        if not ok or addon.IsSecret(value) then return false end
        active = type(value) == "number" and value > 0
    end
    if not active then challengeEnded = false; return false end
    return not challengeEnded
end

-- In a raid instance, and whether one of its boss fights is running. The fight
-- goes on for a player who died and is out of combat.
local function raidState()
    if addon.IsForever then return false, false end
    local ok, _, instanceType = pcall(IsInInstance)
    if not ok or addon.IsSecret(instanceType) or instanceType ~= "raid" then return false, false end
    local inProgress = C_InstanceEncounter and C_InstanceEncounter.IsEncounterInProgress or IsEncounterInProgress
    if type(inProgress) ~= "function" then return true, false end
    local known, value = pcall(inProgress)
    return true, known and not addon.IsSecret(value) and value == true
end

local function playerContext()
    local contentType, rawInstanceID, uiMapID, instanceID = addon.CurrentContentType()
    local classID = select(3, UnitClass("player"))
    local specID = currentSpecID()
    -- The group-assigned role when there is one; otherwise (solo, or no role
    -- assigned) the role of the current specialization.
    local role
    if type(UnitGroupRolesAssigned) == "function" then
        local ok, value = pcall(UnitGroupRolesAssigned, "player")
        if ok and not addon.IsSecret(value) and type(value) == "string" and value ~= "NONE" then role = value end
    end
    if not role and type(GetSpecialization) == "function" and type(GetSpecializationRole) == "function" then
        local ok, spec = pcall(GetSpecialization)
        if ok and not addon.IsSecret(spec) and type(spec) == "number" then
            local roleOK, value = pcall(GetSpecializationRole, spec)
            if roleOK and not addon.IsSecret(value) and type(value) == "string" and value ~= "NONE" then role = value end
        end
    end
    local inRaid, raidBoss = raidState()
    local talents = {}
    -- IsPlayerSpell also reports passive talents such as Improved Purify.
    local known = IsPlayerSpell or (C_SpellBook and C_SpellBook.IsSpellKnown) or IsSpellKnown
    if known and Core.Filters and Core.Filters.talentSpellIDs then
        for _, spellID in ipairs(Core.Filters.talentSpellIDs()) do
            local ok, hasSpell = pcall(known, spellID)
            if ok and hasSpell ~= nil then talents[spellID] = hasSpell and true or false end
        end
    end
    return {
        instanceID = instanceID,
        rawInstanceID = rawInstanceID,
        uiMapID = uiMapID,
        contentType = contentType,
        mythicPlus = mythicPlusActive(),
        inRaid = inRaid, raidBoss = raidBoss,
        -- The raid bosses that may be next (a set of encounter IDs), or nil
        -- when unknown; see Runtime/BossContext.lua.
        bosses = addon.BossContext and addon.BossContext.current or nil,
        -- The content the group itself is for: a raid group or a party.
        groupContent = (IsInRaid() and "raid")
            or ((IsInGroup() or IsInGroup(LE_PARTY_CATEGORY_INSTANCE)) and "dungeon") or nil,
        classID = classID, specID = specID, role = role, talents = talents,
        party = addon.GroupInfo and addon.GroupInfo.members() or {},
    }
end

local function calloutGroups(db)
    local groups = {}
    for _, group in ipairs(db and db.groups or {}) do
        if type(group) == "table" and type(group.id) == "string" then groups[group.id] = group end
    end
    return groups
end

addon.PlayerContext = playerContext

-- Inline icon size (raid markers, spell icons) for a label font size. Texture
-- escapes fill the whole line height while letters fill only part of it, and
-- that share shrinks as fonts grow: 12 px icons suit 17 px text, and the icon
-- grows more slowly than the text on either side of that.
function addon.MarkerSize(fontSize)
    return math.max(6, math.floor(12 + (fontSize - 17) * 0.4 + 0.5))
end

-- Button styles. "red" is the button's own UIPanelButtonTemplate art; the
-- others draw their own layer and hide the template's textures (the template
-- re-sets those on press, so they are hidden rather than re-textured).
local PANEL_SLICES = { left = { 0, 0.09375 }, middle = { 0.09375, 0.53125 }, right = { 0.53125, 0.625 }, bottom = 0.6875 }
local BUTTON_SKINS = {
    red = { name = "Red (classic)" },
    modern = { name = "Red (modern)", kit = "128-RedButton" },
    gold = { name = "Gold", kit = "128-GoldRedButton" },
    gray = { name = "Gray", file = "Interface\\Buttons\\UI-Panel-Button-Disabled", pressedFile = "Interface\\Buttons\\UI-Panel-Button-Disabled-Down" },
    flat = { name = "Flat (custom colors)" },
    -- Borderless items, like the entries of a dropdown menu.
    menu = { name = "Menu (borderless)" },
}
local BUTTON_SKIN_ORDER = { "red", "modern", "gold", "gray", "flat", "menu" }
addon.BUTTON_SKINS, addon.BUTTON_SKIN_ORDER = BUTTON_SKINS, BUTTON_SKIN_ORDER

local function ensureSkinLayer(row)
    if row.skinLeft then return end
    row.skinLeft = row:CreateTexture(nil, "BACKGROUND")
    row.skinCenter = row:CreateTexture(nil, "BACKGROUND")
    row.skinRight = row:CreateTexture(nil, "BACKGROUND")
    row.flatFill = row:CreateTexture(nil, "BACKGROUND")
    row.flatFill:SetAllPoints()
    row.flatBorder = {}
    for index = 1, 4 do row.flatBorder[index] = row:CreateTexture(nil, "BORDER") end
    local top, bottom, left, right = row.flatBorder[1], row.flatBorder[2], row.flatBorder[3], row.flatBorder[4]
    top:SetPoint("TOPLEFT"); top:SetPoint("TOPRIGHT"); top:SetHeight(1)
    bottom:SetPoint("BOTTOMLEFT"); bottom:SetPoint("BOTTOMRIGHT"); bottom:SetHeight(1)
    left:SetPoint("TOPLEFT"); left:SetPoint("BOTTOMLEFT"); left:SetWidth(1)
    right:SetPoint("TOPRIGHT"); right:SetPoint("BOTTOMRIGHT"); right:SetWidth(1)
    -- The template's highlight, restored for the red style.
    local highlight = row:GetHighlightTexture()
    row.templateHighlight = highlight and highlight:GetTexture()
end

-- End caps keep their aspect ratio at the button's height, and are cropped
-- if the button is too narrow for both (as Blizzard's three-slice buttons do).
local function placeCaps(row, leftWidth, rightWidth)
    local height, width = row:GetHeight(), row:GetWidth()
    local scale = (leftWidth + rightWidth > width and width > 0) and (width / (leftWidth + rightWidth)) or 1
    row.skinLeft:ClearAllPoints()
    row.skinLeft:SetPoint("TOPLEFT"); row.skinLeft:SetPoint("BOTTOMLEFT")
    row.skinLeft:SetWidth(math.max(1, leftWidth * scale))
    row.skinRight:ClearAllPoints()
    row.skinRight:SetPoint("TOPRIGHT"); row.skinRight:SetPoint("BOTTOMRIGHT")
    row.skinRight:SetWidth(math.max(1, rightWidth * scale))
    row.skinCenter:ClearAllPoints()
    row.skinCenter:SetPoint("TOPLEFT", row.skinLeft, "TOPRIGHT")
    row.skinCenter:SetPoint("BOTTOMRIGHT", row.skinRight, "BOTTOMLEFT")
    return height
end

local function atlasWidth(atlas, height)
    local info = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas)
    if not info or not info.height or info.height == 0 then return height / 2 end
    return info.width * height / info.height
end

-- Draw `row` in its skin; `pressed` selects the pressed art.
local function paintSkin(row, pressed)
    local skinName = row.skinName or "red"
    local skin = BUTTON_SKINS[skinName] or BUTTON_SKINS.red
    ensureSkinLayer(row)
    local templateAlpha = skinName == "red" and 1 or 0
    -- The template's own textures (parentKey fields on the button).
    for _, key in ipairs({ "Left", "Middle", "Right" }) do
        local texture = rawget(row, key)
        if texture then texture:SetAlpha(templateAlpha) end
    end
    local caps = skin.kit ~= nil or skin.file ~= nil
    row.skinLeft:SetShown(caps); row.skinCenter:SetShown(caps); row.skinRight:SetShown(caps)
    row.flatFill:SetShown(skinName == "flat")
    for _, line in ipairs(row.flatBorder) do line:SetShown(skinName == "flat") end
    local height = row:GetHeight()
    if skin.kit then
        local suffix = pressed and "-Pressed" or ""
        row.skinLeft:SetAtlas(skin.kit .. "-Left" .. suffix)
        row.skinCenter:SetAtlas("_" .. skin.kit .. "-Center" .. suffix)
        row.skinRight:SetAtlas(skin.kit .. "-Right" .. suffix)
        for _, texture in ipairs({ row.skinLeft, row.skinCenter, row.skinRight }) do texture:SetTexCoord(0, 1, 0, 1) end
        placeCaps(row, atlasWidth(skin.kit .. "-Left", height), atlasWidth(skin.kit .. "-Right", height))
    elseif skin.file then
        local file = pressed and skin.pressedFile or skin.file
        local pieces = { { row.skinLeft, PANEL_SLICES.left }, { row.skinCenter, PANEL_SLICES.middle }, { row.skinRight, PANEL_SLICES.right } }
        for _, piece in ipairs(pieces) do
            piece[1]:SetTexture(file)
            piece[1]:SetTexCoord(piece[2][1], piece[2][2], 0, PANEL_SLICES.bottom)
        end
        -- The panel art's caps are 12px wide at its native 22px height.
        placeCaps(row, 12 * height / 22, 12 * height / 22)
    elseif skinName == "flat" then
        local fill = row.flatColors and row.flatColors.background or { 0.06, 0.06, 0.06, 0.85 }
        local border = row.flatColors and row.flatColors.border or { 0.35, 0.35, 0.35, 1 }
        -- Pressed is a darker shade of the chosen background.
        local shade = pressed and 0.6 or 1
        row.flatFill:SetColorTexture(fill[1] * shade, fill[2] * shade, fill[3] * shade, fill[4])
        for _, line in ipairs(row.flatBorder) do line:SetColorTexture(border[1], border[2], border[3], border[4]) end
    end
end

-- Apply a style to a row: art plus a matching hover highlight.
local function applySkin(row, skinName, flatColors)
    row.skinName = BUTTON_SKINS[skinName] and skinName or "red"
    row.flatColors = flatColors
    paintSkin(row, false)
    local skin = BUTTON_SKINS[row.skinName]
    if skin.kit then
        row:SetHighlightAtlas(skin.kit .. "-Highlight")
    elseif row.skinName == "menu" then
        -- The hover band of WoW's dropdown menus; no art otherwise.
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
        local highlight = row:GetHighlightTexture()
        if highlight then
            highlight:SetTexCoord(0, 1, 0, 1)
            highlight:SetVertexColor(1, 1, 1, 1)
            highlight:SetAllPoints()
        end
    elseif row.skinName == "flat" then
        row:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
        local highlight = row:GetHighlightTexture()
        if highlight then highlight:SetVertexColor(1, 1, 1, 0.12); highlight:SetAllPoints() end
    else
        -- Red and gray use the panel button's own highlight.
        row:SetHighlightTexture("Interface\\Buttons\\UI-Panel-Button-Highlight", "ADD")
        local highlight = row:GetHighlightTexture()
        if highlight then
            highlight:SetTexCoord(0, 0.625, 0, 0.6875)
            highlight:SetVertexColor(1, 1, 1, 1)
            highlight:SetAllPoints()
        end
    end
end

local function sendContext()
    return { inGroup = IsInGroup(), instanceGroup = IsInGroup(LE_PARTY_CATEGORY_INSTANCE), raid = IsInRaid() }
end

-- Keep action-bar buttons byte-for-byte aligned with the macro a visible row
-- would run, including the safe plain-spell fallback for long expanded links.
function addon.CalloutMacrotext(window, message, command)
    if not window or not message or message.preview or not window:OverrideSends() then return nil, false end
    if message.enabled == false or Core.Filters.groupOff(message, nil, calloutGroups(window.db)) then return nil, false end
    if not command then
        local channel = Core.Channel.decide(sendContext())
        local route = channel and ({ PARTY = "party", RAID = "raid", INSTANCE_CHAT = "instance_chat" })[channel]
        if not route then return nil, false end
        command = "/" .. route
    end
    local function plainSpellNames(line)
        return (line:gsub(Core.Normalize.SPELL_TOKEN, function(id)
            local spellID = spellIDFrom(id)
            local name = spellID and C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
            return name and ("[" .. name .. "]") or ("{spell:" .. id .. "}")
        end))
    end
    local expanded = Core.Normalize.macrotext(message.body, command, addon.ExpandLinks)
    if not expanded or #expanded <= Core.Normalize.MAX_MACROTEXT_BYTES then return expanded, false end
    local plain = Core.Normalize.macrotext(message.body, command, plainSpellNames)
    if plain and #plain <= Core.Normalize.MAX_MACROTEXT_BYTES then return plain, false end
    return nil, true
end

local function usageInstanceKey()
    local _, instanceType, difficultyID, _, _, _, _, instanceID, _, lfgDungeonID = GetInstanceInfo()
    if not instanceID or instanceID == 0 then return nil end
    local challengeMapID = C_ChallengeMode and C_ChallengeMode.GetActiveChallengeMapID and C_ChallengeMode.GetActiveChallengeMapID()
    if challengeMapID then return "challenge:" .. tostring(challengeMapID) .. ":" .. tostring(instanceID) .. ":" .. tostring(difficultyID or 0) end
    return table.concat({ "instance", tostring(instanceType or "unknown"), tostring(instanceID), tostring(difficultyID or 0), tostring(lfgDungeonID or 0) }, ":")
end

local function positionSettings(window)
    local layout = window.layout
    layout.settings = layout.settings or {}
    return layout.settings
end

-- layoutSettings runs many times per redraw: its lookup tables and default
-- colors are built once here, so a call allocates nothing for valid settings.
local SETTING_ROLES = { "TANK", "HEALER", "DAMAGER" }
local SETTING_OUTLINES = { [""] = true, OUTLINE = true, THICKOUTLINE = true, MONOCHROME = true, ["MONOCHROME,OUTLINE"] = true }
local SETTING_ALIGNS = { LEFT = true, CENTER = true, RIGHT = true }
local SETTING_PLACEMENTS = { TEXT_LEFT = true, TEXT_RIGHT = true, EDGE_LEFT = true, EDGE_RIGHT = true }
local SETTING_HOVER_SCALES = { [1] = true, [1.25] = true, [1.5] = true, [1.75] = true, [2] = true }
local DEFAULT_COLORS = {
    flatBackground = { 0.06, 0.06, 0.06, 0.85 }, flatBorder = { 0.35, 0.35, 0.35, 1 },
    fontColor = { 1, 0.82, 0, 1 }, separatorColor = { 1, 0.82, 0, 0.9 },
    frameBackground = { 0, 0, 0, 0.88 }, frameBorder = { 1, 1, 1, 1 },
}
-- A color setting { r, g, b, a }, clamped in place; a copy of the default
-- when missing.
local function settingColor(settings, key)
    local value, default = settings[key], DEFAULT_COLORS[key]
    if type(value) ~= "table" then
        settings[key] = { default[1], default[2], default[3], default[4] }
        return
    end
    for index = 1, 4 do value[index] = math.max(0, math.min(1, tonumber(value[index]) or default[index])) end
end

local function layoutSettings(window)
    local settings = positionSettings(window)
    settings.roles = settings.roles or { TANK = true, HEALER = true, DAMAGER = true }
    for _, role in ipairs(SETTING_ROLES) do
        if settings.roles[role] == nil then settings.roles[role] = true end
    end
    settings.maxRows = math.max(1, math.min(MAX_ROWS, tonumber(settings.maxRows) or 20))
    settings.fontSize = math.max(8, math.min(30, tonumber(settings.fontSize) or 12))
    -- Negative spacing overlaps the buttons' transparent art margins so the
    -- visible buttons can touch.
    settings.spacing = math.max(-4, math.min(20, tonumber(settings.spacing) or 2))
    -- Button height; before this setting it followed the font size.
    settings.buttonHeight = math.max(16, math.min(48, tonumber(settings.buttonHeight) or (settings.fontSize + 13)))
    -- nil means the game's standard font.
    if type(settings.font) ~= "string" or settings.font == "" then settings.font = nil end
    -- Text effects, as in ElvUI: an outline style and a drop shadow (0 = none).
    if not SETTING_OUTLINES[settings.fontOutline or ""] then settings.fontOutline = "" end
    settings.fontShadow = math.max(0, math.min(3, tonumber(settings.fontShadow) or 1))
    -- Label alignment and where filter icons go.
    if not SETTING_ALIGNS[settings.textAlign] then settings.textAlign = "CENTER" end
    if not BUTTON_SKINS[settings.buttonSkin] then settings.buttonSkin = "red" end
    -- Flat style colors.
    settingColor(settings, "flatBackground")
    settingColor(settings, "flatBorder")
    settingColor(settings, "fontColor")
    settingColor(settings, "separatorColor")
    settings.separatorThickness = math.max(1, math.min(8, math.floor(tonumber(settings.separatorThickness) or 2)))
    settings.separatorPadding = math.max(0, math.min(20, math.floor(tonumber(settings.separatorPadding) or 8)))
    settingColor(settings, "frameBackground")
    settingColor(settings, "frameBorder")
    if not SETTING_PLACEMENTS[settings.iconPlacement] then settings.iconPlacement = "TEXT_LEFT" end
    settings.iconHoverScale = tonumber(settings.iconHoverScale) or 1
    if not SETTING_HOVER_SCALES[settings.iconHoverScale] then settings.iconHoverScale = 1 end
    settings.scale = math.max(.5, math.min(2, tonumber(settings.scale) or 1))
    settings.width = math.max(MIN_WIDTH, math.min(MAX_WIDTH, tonumber(settings.width) or DEFAULT_WIDTH))
    settings.collapsed = settings.collapsed == true
    -- Visibility rules (hide rules win over opacity).
    settings.hideSolo = settings.hideSolo == true
    -- The sub-option used to mean "keep it inside instances"; it now means
    -- "...and when not in an instance". Reset it once so old layouts keep
    -- behaving as they did.
    if (settings.visibilityRules or 1) < 2 then settings.hideSoloOnlyOutside = false; settings.visibilityRules = 2 end
    settings.hideSoloOnlyOutside = settings.hideSoloOnlyOutside == true
    settings.hideInCombat = settings.hideInCombat == true
    settings.hideFrame = settings.hideFrame == true
    settings.showCheckmarks = settings.showCheckmarks ~= false
    -- Title bar at the bottom, callouts growing upward from it.
    settings.growUp = settings.growUp == true
    -- ...but still list the first callout at the top.
    settings.growUpTopDown = settings.growUpTopDown == true
    -- Opacity out of combat (`opacity`) and in combat. Layouts from the
    -- four-way (combat x instance) version keep their out-of-instance values.
    if settings.opacityOutside ~= nil then settings.opacity = settings.opacityOutside end
    if settings.opacityCombat == nil then settings.opacityCombat = settings.opacityCombatOutside end
    settings.opacityOutside, settings.opacityInstance = nil, nil
    settings.opacityCombatOutside, settings.opacityCombatInstance = nil, nil
    settings.opacity = math.max(0.1, math.min(1, tonumber(settings.opacity) or 1))
    settings.opacityCombat = math.max(0.1, math.min(1, tonumber(settings.opacityCombat) or settings.opacity))
    return settings
end

-- Import uses this shape as its allow-list before an untrusted layout reaches
-- layoutSettings, which assumes every retained setting has the right type.
function addon.LayoutSettingsTemplate()
    return copyTable(layoutSettings({ layout = { settings = {} } }))
end

-- Extra space inserted between instance and global callouts: the line plus
-- its padding on both sides, less the normal spacing already there.
local function separatorGap(settings)
    return math.max(0, 2 * settings.separatorPadding + settings.separatorThickness - settings.spacing)
end

-- Separators between the first `rows` visible rows, from the scroll position
-- the window would have with that many rows (Render pulls the offset back
-- when they no longer need scrolling).
local function breaksInView(window, rows)
    local offset = math.min(window.offset or 0, math.max(0, #(window.messages or {}) - rows))
    local breaks = 0
    for index = 2, rows do if (window.breaksBefore or {})[offset + index] then breaks = breaks + 1 end end
    return breaks
end

-- Half of UIParent's size in the window's own units. Measured from
-- UIParent's scaled (screen-pixel) rect, not assumed to start at the origin.
local function halfScreen(window)
    local _, _, width, height = UIParent:GetScaledRect()
    local scale = window:GetEffectiveScale()
    if width and height then return width / scale / 2, height / scale / 2 end
    local ratio = UIParent:GetEffectiveScale() / scale
    return UIParent:GetWidth() * ratio / 2, UIParent:GetHeight() * ratio / 2
end

-- Place the window by its top edge: x is the horizontal center and y the top
-- edge, both as offsets from the screen center. Anchoring the top means
-- collapsing, expanding, or a changing number of callouts never moves the
-- title bar. The whole window is kept on screen.
local function place(window, x, y)
    x, y = tonumber(x) or 0, tonumber(y) or 0
    local halfW, halfH = halfScreen(window)
    local marginX = math.min(halfW, window:GetWidth() / 2)
    local height = math.min(2 * halfH, window:GetHeight())
    x = math.max(-halfW + marginX, math.min(halfW - marginX, x))
    local growUp = positionSettings(window).growUp == true
    window:ClearAllPoints()
    if growUp then
        -- y is the bottom edge: the title bar stays put and the list grows up.
        y = math.max(-halfH, math.min(halfH - height, y))
        window:SetPoint("BOTTOM", UIParent, "CENTER", x, y)
    else
        y = math.max(-halfH + height, math.min(halfH, y))
        window:SetPoint("TOP", UIParent, "CENTER", x, y)
    end
    return x, y, halfW, halfH
end

local function clampAndPlace(window, x, y)
    if addon.LogEnabled() then
        addon.Log("clampAndPlace in x=%s y=%s dragging=%s sizing=%s from %s", tostring(x), tostring(y),
            tostring(window.dragging), tostring(window.sizing), (debugstack and debugstack(2, 1, 0) or "?"):gsub("\n", " "))
    end
    -- Never re-anchor mid-drag: WoW is moving/sizing the frame from its own
    -- anchor, and changing it would make the window jump from the cursor.
    if window.dragging or window.sizing then
        window.pendingPosition = { x = x, y = y }
        return false
    end
    if InCombatLockdown() then
        window.pendingPosition = { x = x, y = y }
        window.combatNote:Show()
        return false
    end
    local halfW, halfH
    x, y, halfW, halfH = place(window, x, y)
    addon.Log("clampAndPlace out x=%.1f y=%.1f halfW=%.1f halfH=%.1f w=%.1f h=%.1f", x, y, halfW, halfH, window:GetWidth(), window:GetHeight())
    local settings = positionSettings(window)
    settings.x, settings.y, settings.topAnchored = x, y, true
    return true
end

-- Where the window is on screen now, as clampAndPlace's x/y: everything in
-- screen pixels relative to UIParent's own center, then converted to the
-- window's units for SetPoint.
local function screenAnchor(window)
    local left, bottom, width, height = window:GetScaledRect()
    local parentLeft, parentBottom, parentWidth, parentHeight = UIParent:GetScaledRect()
    if not (left and parentLeft) then return nil end
    local scale = window:GetEffectiveScale()
    local x = (left + width / 2 - (parentLeft + parentWidth / 2)) / scale
    local edge = positionSettings(window).growUp == true and bottom or (bottom + height)
    local y = (edge - (parentBottom + parentHeight / 2)) / scale
    return x, y, left, bottom, width, height, parentLeft, parentBottom, parentWidth, parentHeight, scale
end

-- Save and re-clamp wherever the window is on screen now (after a drag/resize).
local function placeFromScreen(window)
    local x, y, left, bottom, width, height, parentLeft, parentBottom, parentWidth, parentHeight, scale = screenAnchor(window)
    if not x then addon.Log("placeFromScreen: no screen rect"); return end
    addon.Log("placeFromScreen px rect=%.1f,%.1f %.1fx%.1f parent=%.1f,%.1f %.1fx%.1f eff=%.4f -> %.1f,%.1f",
        left, bottom, width, height, parentLeft, parentBottom, parentWidth, parentHeight, scale, x, y)
    clampAndPlace(window, x, y)
end

-- Positions saved before top anchoring stored the window's center.
local function placeFromSettings(window, settings)
    local y = settings.y
    if settings.x ~= nil and not settings.topAnchored then y = (tonumber(y) or 0) + window:GetHeight() / 2 end
    clampAndPlace(window, settings.x, y)
end

-- Flash only the rejected button. The texture is a plain region on the row,
-- so showing and fading it is allowed in combat.
local function flash(window, row)
    local texture = row and row.rejectFlash or window.flash
    texture:SetAlpha(0.75)
    texture:Show()
    texture.elapsed = 0
    window.activeFlashes[texture] = true
    if window.flashDriver then window.flashDriver:Show() end
end

local function secureButton(parent, index, window)
    local button = CreateFrame("Button", addonName .. "Callout" .. index, parent, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    button:SetHeight(ROW_HEIGHT - 2)
    -- Left click sends to group chat; right click sends to /say when the
    -- callout allows it. Both share the same secure cooldowns.
    button:RegisterForClicks("LeftButtonDown", "LeftButtonUp", "RightButtonDown", "RightButtonUp")
    -- Pressed art and cap sizing for the non-template styles (hooks only; the
    -- secure click itself is untouched).
    button:HookScript("OnMouseDown", function(self) if self.skinName and self.skinName ~= "red" then paintSkin(self, true) end end)
    button:HookScript("OnMouseUp", function(self) if self.skinName and self.skinName ~= "red" then paintSkin(self, false) end end)
    button:HookScript("OnSizeChanged", function(self) if self.skinName and self.skinName ~= "red" then paintSkin(self, false) end end)
    button:SetAttribute("useOnKeyDown", false)
    -- Test mode, no group: the secure check refuses the click silently, as it
    -- would for real; say so in chat.
    button:HookScript("PreClick", function(self, mouseButton, down)
        if down or not window:IsTestOverride() or mouseButton ~= "LeftButton" or IsControlKeyDown() then return end
        if self.message and not self.testChannel and addon.TestMode then addon.TestMode.echoNothing() end
    end)
    button:SetScript("OnEnter", function(self)
        if self.message then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(renderedMarkers(self.message.body), 1, 1, 1, nil, true)
            if self.tooLong then GameTooltip:AddLine("Too long to send once spell links are added; shorten it in the editor.", 1, .5, .2, true) end
            if self.message.sayOnRightClick then GameTooltip:AddLine("Right-click: send to /say", 0.6, 0.6, 0.6) end
            if window.locked then GameTooltip:AddLine("Drag to an action bar to bind a key.", 0.6, 0.6, 0.6) end
            GameTooltip:Show()
        end
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    button:HookScript("OnEnter", function(self) window:ShowHoverIcon(self) end)
    button:HookScript("OnLeave", function() window:HideHoverIcon() end)
    button:HookScript("OnHide", function() window:HideHoverIcon() end)
    local token = CreateFrame("Frame", nil, button, "SecureFrameTemplate")
    token:SetAllPoints(button)
    token:SetAlpha(0)
    token:EnableMouse(false)
    token:Hide()
    button.cooldownToken = token
    function button:BosunRejected()
        -- A rejected click sent nothing: leave usage untouched so it is never
        -- shown as sent (and never overwrites an earlier real attempt).
        flash(window, self)
    end
    function button:BosunOpenEditor()
        if self.message and not self.message.preview and addon.OpenEditor then addon.OpenEditor(self.message.id) end
    end
    function button:BosunAccepted(mouseButton)
        if not self.message then return end
        local now = GetTime()
        if window:IsTestOverride() then
            -- Nothing was sent: show it instead, and leave usage untouched.
            if addon.TestMode then addon.TestMode.echo(self.message, mouseButton == "RightButton" and "SAY" or self.testChannel) end
        else
            Core.UsageState.mark(window.character, self.message.id, time(), "attempted")
            if addon.Advertise then addon.Advertise.CalloutUsed() end
            local macrotext = self:GetAttribute(mouseButton == "RightButton" and "macrotext2" or "macrotext1")
            if addon.ChatProbe and addon.ChatProbe.active then addon.ChatProbe.Expect(self.message, mouseButton, macrotext) end
        end
        window.cooldownExpiriesByMessage[self.message.id] = now + window.cooldownSeconds
        window.cooldownExpiries[window.intervalToken] = now + window.intervalSeconds
        window:UpdateUsageDots()
        window:ScheduleCooldownRecovery()
        if addon.debug then addon.Print("click: " .. self.message.label) end
    end
    button:RegisterForDrag("LeftButton")
    button:SetScript("OnDragStart", function(self)
        if not self.message then return end
        if not window.locked then
            local start = window:GetScript("OnDragStart")
            if start then start(window) end
            return
        end
        if InCombatLockdown() then addon.Print("Drag callouts to your action bar after combat."); return end
        if addon.ActionBar then addon.ActionBar.PickupCallout(self.message) end
    end)
    button:SetScript("OnDragStop", function()
        local stop = window:GetScript("OnDragStop")
        if stop and not window.locked then stop(window) end
    end)
    return button
end

local function buildScrollBar(window)
    -- Scroll bar, shown when there are more callouts than visible rows. It is
    -- a plain slider; scrolling re-assigns secure buttons, so it only acts out
    -- of combat (the mouse wheel follows the same rule).
    local scrollBar = CreateFrame("Slider", nil, window)
    scrollBar:SetOrientation("VERTICAL")
    scrollBar:SetWidth(12)
    scrollBar:SetPoint("TOPRIGHT", window, "TOPRIGHT", -8, -32)
    scrollBar:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -8, 20)
    local track = scrollBar:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints()
    track:SetColorTexture(0, 0, 0, 0.45)
    scrollBar:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
    local thumb = scrollBar:GetThumbTexture()
    if thumb then thumb:SetSize(16, 24) end
    scrollBar:SetValueStep(1)
    scrollBar:SetObeyStepOnDrag(true)
    scrollBar:SetScript("OnValueChanged", function(self, value, userInput)
        if not userInput then return end
        if InCombatLockdown() then
            window.combatNote:Show()
            self:SetValue(window.scrollValue or 0)
            return
        end
        value = math.floor(value + 0.5)
        -- Growing up, the bar's bottom is the start of the list.
        local flipped = layoutSettings(window).growUp and not layoutSettings(window).growUpTopDown
        if flipped then value = (window.scrollMax or 0) - value end
        window.offset = value
        window:Render()
    end)
    scrollBar:Hide()
    window.scrollBar = scrollBar
end

-- Returns stopDrag, which locking and hiding also use.
local function buildDragController(window, handle)
    -- Drag uses OnDragStart/OnDragStop: drag begins only after the cursor moves,
    -- so plain clicks (e.g. on the lock button) never pick the window up, and
    -- stop is tracked with our own flag rather than relying on IsMoving().
    -- The window is moved by hand from the cursor's travel since the press,
    -- not with StartMoving(): WoW's own move sometimes picked the window up
    -- hundreds of pixels away from the cursor, further each time.
    -- Everything that decides where WoW moves the frame, for the debug log.
    local function snapshot(label)
        if not addon.LogEnabled() then return end
        local cx, cy = GetCursorPosition()
        local point, relativeTo, relativePoint, x, y = window:GetPoint(1)
        local sl, sb, sw, sh = window:GetScaledRect()
        local parent = window:GetParent()
        local il, ir, it, ib = 0, 0, 0, 0
        if window.GetClampRectInsets then il, ir, it, ib = window:GetClampRectInsets() end
        addon.Log("%s | cursor px=%.1f,%.1f | point=%s %s %s %.1f,%.1f | left=%.1f top=%.1f w=%.1f h=%.1f | px rect=%.1f,%.1f %.1fx%.1f"
            .. " | scale=%.3f eff=%.4f uiEff=%.4f parent=%s parentEff=%.4f | userPlaced=%s clamped=%s insets=%s,%s,%s,%s | moving=%s",
            label, cx or -1, cy or -1, tostring(point), relativeTo and (relativeTo.GetName and relativeTo:GetName() or "?") or "nil",
            tostring(relativePoint), x or 0, y or 0, window:GetLeft() or -1, window:GetTop() or -1, window:GetWidth(), window:GetHeight(),
            sl or -1, sb or -1, sw or -1, sh or -1, window:GetScale(), window:GetEffectiveScale(), UIParent:GetEffectiveScale(),
            parent and (parent:GetName() or "unnamed") or "nil", parent and parent:GetEffectiveScale() or -1,
            tostring(window.IsUserPlaced and window:IsUserPlaced()), tostring((window:IsClampedToScreen())),
            tostring(il), tostring(ir), tostring(it), tostring(ib), tostring(window.IsMoving and window:IsMoving()))
    end
    window.LogSnapshot = snapshot
    -- Samples while dragging: every frame for the first few, then 4 per second.
    local dragSampler = CreateFrame("Frame")
    dragSampler:Hide()
    dragSampler:SetScript("OnUpdate", function(self, elapsed)
        self.frames = self.frames + 1
        self.elapsed = self.elapsed + elapsed
        if self.frames <= 6 or self.elapsed >= 0.25 then
            self.elapsed = 0
            snapshot("drag sample " .. self.frames)
        end
    end)
    local function debugPosition(label)
        snapshot(label)
        if not addon.debug then return end
        local point, _, relativePoint, x, y = window:GetPoint(1)
        addon.Print(("%s: left=%.1f top=%.1f point=%s/%s %.1f,%.1f scale=%.3f eff=%.3f uiEff=%.3f"):format(
            label, window:GetLeft() or -1, window:GetTop() or -1, tostring(point), tostring(relativePoint),
            x or 0, y or 0, window:GetScale(), window:GetEffectiveScale(), UIParent:GetEffectiveScale()))
        local left, bottom, width, height = UIParent:GetScaledRect()
        addon.Print(("  UIParent px: left=%.1f bottom=%.1f w=%.1f h=%.1f screen=%dx%d"):format(
            left or -1, bottom or -1, width or -1, height or -1, GetScreenWidth and GetScreenWidth() or -1, GetScreenHeight and GetScreenHeight() or -1))
    end
    local stopDrag
    local mover = CreateFrame("Frame")
    mover:Hide()
    window.dragMover = mover
    mover:SetScript("OnUpdate", function()
        local origin = window.dragOrigin
        if not (window.dragging and origin) then mover:Hide(); return end
        -- Released outside anything that gets OnDragStop.
        if not IsMouseButtonDown("LeftButton") then stopDrag(); return end
        if InCombatLockdown() then return end
        local scale = window:GetEffectiveScale()
        local cx, cy = GetCursorPosition()
        place(window, origin.x + cx / scale - origin.cx, origin.y + cy / scale - origin.cy)
    end)
    function stopDrag()
        if not window.dragging then return end
        -- StopMovingOrSizing is protected in combat (e.g. combat hiding fired
        -- mid-drag); finish when combat ends.
        if InCombatLockdown() then window.pendingStopDrag = true; return end
        window.pendingStopDrag = nil
        window.dragging = false
        window.dragEndedAt = GetTime()
        window.dragOrigin = nil
        mover:Hide()
        dragSampler:Hide()
        debugPosition("drag end (moved)")
        window.pendingPosition = nil
        placeFromScreen(window)
        debugPosition("drag end (placed)")
    end
    local function startDrag()
        if window.locked then return end
        if InCombatLockdown() then window.combatNote:Show(); return end
        window:RecoverCooldowns()
        local x, y = screenAnchor(window)
        if not x then return end
        debugPosition("drag start")
        local scale = window:GetEffectiveScale()
        local cx, cy = GetCursorPosition()
        window.dragOrigin = { x = x, y = y, cx = cx / scale, cy = cy / scale }
        window.dragging = true
        mover:Show()
        if addon.LogEnabled() then dragSampler.frames, dragSampler.elapsed = 0, 0; dragSampler:Show() end
    end
    for _, dragFrame in ipairs({ window, handle, window.titleButton }) do
        -- The press that may turn into a drag (drag starts after the cursor moves).
        dragFrame:HookScript("OnMouseDown", function(_, button) snapshot("mouse down " .. tostring(button)) end)
        dragFrame:EnableMouse(true)
        dragFrame:RegisterForDrag("LeftButton")
        dragFrame:SetScript("OnDragStart", startDrag)
        dragFrame:SetScript("OnDragStop", stopDrag)
    end
    return stopDrag
end

local function buildResizeGrip(window)
    -- Resize grip (unlocked only): dragging sets the width and how many
    -- callouts show before scrolling, both saved per layout.
    window:SetResizable(true)

    local grip = CreateFrame("Button", nil, window)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -3, 3)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" or window.locked then return end
        if InCombatLockdown() then window.combatNote:Show(); return end
        local rowHeight = window.rowHeight or ROW_HEIGHT
        -- Only as tall as the callouts need, so dragging never opens empty space.
        local fitRows = math.max(1, math.min(MAX_ROWS, #(window.messages or {})))
        local gap = breaksInView(window, fitRows) * separatorGap(layoutSettings(window))
        local buttonHeight = layoutSettings(window).buttonHeight
        if window.SetResizeBounds then
            window:SetResizeBounds(MIN_WIDTH, heightForRows(1, rowHeight, buttonHeight), MAX_WIDTH, heightForRows(fitRows, rowHeight, buttonHeight, gap))
        end
        window.liveRows = math.min(layoutSettings(window).maxRows, fitRows)
        -- Resizing grows away from the anchor. Pin the top-left corner for the
        -- drag so the size follows the cursor from where it started (the
        -- normal top-center anchor would widen both sides and jump).
        local left, bottom, _, height = window:GetScaledRect()
        local parentLeft, parentBottom = UIParent:GetScaledRect()
        local growUp = layoutSettings(window).growUp
        if left and parentLeft then
            local scale = window:GetEffectiveScale()
            window:ClearAllPoints()
            if growUp then
                window:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", (left - parentLeft) / scale, (bottom - parentBottom) / scale)
            else
                window:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", (left - parentLeft) / scale, (bottom + height - parentBottom) / scale)
            end
        end
        window.sizing = true
        window:StartSizing(growUp and "TOPRIGHT" or "BOTTOMRIGHT")
    end)
    grip:SetScript("OnMouseUp", function()
        if not window.sizing then return end
        if InCombatLockdown() then window.pendingStopSizing = true; return end
        window.pendingStopSizing = nil
        window.sizing = false
        window:StopMovingOrSizing()
        if window.SetUserPlaced then window:SetUserPlaced(false) end
        window.pendingPosition = nil
        local settings = layoutSettings(window)
        settings.width = math.max(MIN_WIDTH, math.min(MAX_WIDTH, window:GetWidth()))
        -- The dragged height becomes the maximum number of visible rows.
        settings.maxRows = window.liveRows or settings.maxRows
        window.liveRows = nil
        window:SetWidth(settings.width)
        placeFromScreen(window)
        window:Render()
    end)
    grip:Hide()
    window.resizeGrip = grip

    -- Show or hide rows as whole rows fit while the grip is dragged.
    window:SetScript("OnSizeChanged", function(self, width, height)
        if self.dragging then addon.Log("size changed while dragging: %.1fx%.1f", width or -1, height or -1) end
        if not self.sizing then return end
        local rowHeight = self.rowHeight or ROW_HEIGHT
        local settings = layoutSettings(self)
        local rows = rowsForHeight(height, rowHeight, settings.buttonHeight)
        -- Separators on screen take room too: drop rows until they fit.
        local gap = separatorGap(settings)
        while rows > 1 do
            if heightForRows(rows, rowHeight, settings.buttonHeight, breaksInView(self, rows) * gap) <= height + rowHeight / 2 then break end
            rows = rows - 1
        end
        if rows ~= self.liveRows then
            self.liveRows = rows
            self:Render()
        end
    end)
end

-- The enlarged copy of a hovered button's icon.
local function buildHoverIcon(window)
    -- This is outside the secure rows, so visual updates stay legal in combat.
    -- One stratum above the window so it draws over every button. A frame
    -- needs a size, and a texture an anchor, or nothing is drawn.
    local hoverIcon = CreateFrame("Frame", nil, window)
    hoverIcon:SetFrameStrata("HIGH")
    hoverIcon:SetSize(1, 1)
    hoverIcon.texture = hoverIcon:CreateTexture(nil, "ARTWORK")
    hoverIcon.texture:SetPoint("CENTER")
    hoverIcon:Hide()
    window.hoverIcon = hoverIcon
    window.hoverIconProbe = window:CreateFontString(nil, "OVERLAY")
    window.hoverIconProbe:Hide()
    function window:HideHoverIcon()
        self.hoverIcon:Hide()
        self.hoverIcon.elapsed = nil
    end
    function window:ShowHoverIcon(row)
        local settings = layoutSettings(self)
        local icon = row and row.hoverIconTexture
        if settings.iconHoverScale <= 1 or not icon then self:HideHoverIcon(); return end
        local requested = iconSizeFor(settings.buttonHeight)
        local text = row.GetFontString and row:GetFontString()
        local probe = self.hoverIconProbe
        -- Inline icons are drawn larger than the size in their markup, so grow
        -- from the icon's measured width in the label's font, not the request.
        local size = requested
        if text then
            local face, fontSize, flags = text:GetFont()
            if face then probe:SetFont(face, fontSize, flags) end
            probe:SetText("|T" .. tostring(icon) .. ":" .. requested .. ":" .. requested .. "|t")
            local shown = probe:GetStringWidth()
            if type(shown) == "number" and shown > 0 then size = shown end
        end
        local x, y
        if text then
            local width = text:GetStringWidth()
            if settings.textAlign == "LEFT" then x = text:GetLeft()
            elseif settings.textAlign == "RIGHT" then x = text:GetRight() and text:GetRight() - width
            else x = text:GetCenter() and text:GetCenter() - width / 2 end
            y = select(2, text:GetCenter())
            if x and row.hoverFilterIcons ~= "" then
                probe:SetText(row.hoverFilterIcons)
                x = x + probe:GetStringWidth()
            end
        end
        if x then x = x + size / 2 end
        local left, bottom = row:GetLeft(), row:GetBottom()
        local overlay = self.hoverIcon
        overlay:ClearAllPoints()
        if x and y and left and bottom then
            -- Both measurements use the same effective scale, so their delta
            -- stays correct when the user scales the callout window.
            overlay:SetPoint("CENTER", row, "BOTTOMLEFT", x - left, y - bottom)
        else
            overlay:SetPoint("CENTER", row, "LEFT", 8 + size / 2, 0)
        end
        overlay.texture:SetTexture(icon)
        overlay.startSize, overlay.targetSize, overlay.elapsed = size, size * settings.iconHoverScale, 0
        overlay.texture:SetSize(size, size)
        overlay:Show()
    end
    hoverIcon:SetScript("OnUpdate", function(self, elapsed)
        if not self:IsShown() or not self.elapsed then return end
        self.elapsed = math.min(0.1, self.elapsed + elapsed)
        local progress = self.elapsed / 0.1
        local size = self.startSize + (self.targetSize - self.startSize) * progress
        self.texture:SetSize(size, size)
        -- Grown to full size: nothing left to animate while hovered.
        if progress >= 1 then self.elapsed = nil end
    end)
end

-- Fonts, skin, size and orientation from the layout settings.
local function installLayoutMethods(window)
    function window:ApplyLayout()
        if InCombatLockdown() then self.pendingLayout = true; self.combatNote:Show(); return false end
        self.pendingLayout = nil
        local settings = layoutSettings(self)
        local rowHeight = settings.buttonHeight + settings.spacing
        if self.dragging and addon.LogEnabled() then
            addon.Log("ApplyLayout while dragging: scale %.3f -> %.3f, width %.1f -> %.1f", self:GetScale(), settings.scale, self:GetWidth(), settings.width)
        end
        self:SetScale(settings.scale)
        -- "Hide panel frame": only the buttons and title text remain.
        if settings.hideFrame then
            self:SetBackdropColor(0, 0, 0, 0)
            self:SetBackdropBorderColor(0, 0, 0, 0)
        else
            local bg, border = settings.frameBackground, settings.frameBorder
            self:SetBackdropColor(bg[1], bg[2], bg[3], bg[4])
            self:SetBackdropBorderColor(border[1], border[2], border[3], border[4])
        end
        -- Button labels: the template swaps font objects on hover, which
        -- would undo a color set on the text, so the buttons get their own
        -- normal and hover fonts carrying the chosen color (hover is lighter).
        if not self.labelFont then
            self.labelFont = CreateFont(addonName .. "LabelFont")
            self.labelFontHover = CreateFont(addonName .. "LabelFontHover")
            self.fontProbe = self:CreateFontString(nil, "OVERLAY")
            self.fontProbe:Hide()
        end
        local probe = self.fontProbe
        addon.ApplyFont(probe, settings.font, settings.fontSize, settings.fontOutline)
        local face, size, flags = probe:GetFont()
        local c = settings.fontColor
        for _, font in ipairs({ self.labelFont, self.labelFontHover }) do
            if face then font:SetFont(face, size, flags) end
            font:SetJustifyH(settings.textAlign)
            font:SetShadowColor(0, 0, 0, settings.fontShadow > 0 and 1 or 0)
            font:SetShadowOffset(settings.fontShadow, -settings.fontShadow)
        end
        self.labelFont:SetTextColor(c[1], c[2], c[3], c[4])
        self.labelFontHover:SetTextColor(c[1] + (1 - c[1]) * 0.6, c[2] + (1 - c[2]) * 0.6, c[3] + (1 - c[3]) * 0.6, c[4])
        self:ApplyOrientation(settings.growUp)
        -- While the user drags the size grip, the frame's size is theirs.
        if not self.sizing then self:SetWidth(settings.width) end
        for index, row in ipairs(self.rows) do
            row:SetHeight(settings.buttonHeight)
            applySkin(row, settings.buttonSkin, { background = settings.flatBackground, border = settings.flatBorder })
            local iconSize = iconSizeFor(settings.buttonHeight)
            row.usageDot:SetSize(iconSize, iconSize)
            row.sayIcon:SetSize(iconSize, iconSize)
            -- When buttons overlap, trim each one's clickable area by half the
            -- overlap on both edges so a click never lands on a neighbour.
            local overlap = math.max(0, -settings.spacing)
            row:SetHitRectInsets(0, 0, overlap / 2, overlap / 2)
            -- Row positions depend on orientation and separators: Render sets them.
            row:SetNormalFontObject(self.labelFont)
            row:SetHighlightFontObject(self.labelFontHover)
            local text = row.GetFontString and row:GetFontString()
            if text then
                text:SetTextColor(settings.fontColor[1], settings.fontColor[2], settings.fontColor[3], settings.fontColor[4])
                -- A font file that no longer exists (e.g. a removed media
                -- addon) falls back to the standard font.
                addon.ApplyFont(text, settings.font, settings.fontSize, settings.fontOutline)
                text:SetShadowColor(0, 0, 0, settings.fontShadow > 0 and 1 or 0)
                text:SetShadowOffset(settings.fontShadow, -settings.fontShadow)
                -- Span the button (clear of the usage dot) without wrapping, so a
                -- label wider than the button is cut off with "...".
                text:ClearAllPoints()
                text:SetPoint("LEFT", row, "LEFT", 8, 0)
                text:SetPoint("RIGHT", row, "RIGHT", -16, 0)
                text:SetWordWrap(false)
                text:SetJustifyH(settings.textAlign)
                -- Filter icons pinned to a button edge use their own string.
                row.iconText:SetFont(text:GetFont())
                row.iconText:SetShadowColor(text:GetShadowColor())
                row.iconText:SetShadowOffset(text:GetShadowOffset())
            end
        end
        self.rowHeight = rowHeight
        if self.SetResizeBounds and not self.sizing then
            self:SetResizeBounds(MIN_WIDTH, heightForRows(1, rowHeight, settings.buttonHeight), MAX_WIDTH, heightForRows(MAX_ROWS, rowHeight, settings.buttonHeight))
        end
        return true
    end
    -- Title bar on top (list grows down) or at the bottom (list grows up).
    function window:ApplyOrientation(growUp)
        if self.orientedUp == growUp then return end
        self.orientedUp = growUp
        local handle, bar, grip = self.handle, self.scrollBar, self.resizeGrip
        handle:ClearAllPoints()
        bar:ClearAllPoints()
        grip:ClearAllPoints()
        self.empty:ClearAllPoints()
        if growUp then
            handle:SetPoint("BOTTOMLEFT", 7, 7); handle:SetPoint("BOTTOMRIGHT", -7, 7)
            bar:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -8, LIST_TOP)
            bar:SetPoint("TOPRIGHT", self, "TOPRIGHT", -8, -20)
            grip:SetPoint("TOPRIGHT", -3, -3)
            self.empty:SetPoint("BOTTOM", handle, "TOP", 0, 14)
        else
            handle:SetPoint("TOPLEFT", 7, -7); handle:SetPoint("TOPRIGHT", -7, -7)
            bar:SetPoint("TOPRIGHT", self, "TOPRIGHT", -8, -LIST_TOP)
            bar:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -8, 20)
            grip:SetPoint("BOTTOMRIGHT", -3, 3)
            self.empty:SetPoint("TOP", handle, "BOTTOM", 0, -14)
        end
        -- The grip art points down-right; flip it for the top-right corner.
        for _, texture in ipairs({ grip:GetNormalTexture(), grip:GetHighlightTexture(), grip:GetPushedTexture() }) do
            if texture then
                if growUp then texture:SetTexCoord(0, 1, 1, 0) else texture:SetTexCoord(0, 1, 0, 1) end
            end
        end
        self:UpdateListInsets()
    end
    -- Switch orientation where the window is now, keeping its title bar in place
    -- on screen as far as possible.
    function window:SetGrowUp(growUp)
        if InCombatLockdown() then self.combatNote:Show(); return false end
        local settings = layoutSettings(self)
        settings.growUp = growUp and true or false
        self:ApplyLayout()
        placeFromScreen(self)
        self:Render()
        return true
    end
    function window:SetHeightKeepingTop(height)
        -- Mid-drag the user controls the size and anchor; apply on release.
        if self.sizing then return end
        self:SetHeight(height)
        if self.convertingPosition then return end
        -- The top anchor keeps the title bar still; re-clamp so a taller list
        -- is not pushed off the bottom of the screen.
        local settings = positionSettings(self)
        placeFromSettings(self, settings)
    end
end

-- The title bar: title (scope menu), Edit, Lock and Minimize; returns the bar.
local function buildTitleBar(window)
    local handle = CreateFrame("Frame", nil, window, "BackdropTemplate")
    handle:SetPoint("TOPLEFT", 7, -7); handle:SetPoint("TOPRIGHT", -7, -7); handle:SetHeight(22)
    handle:EnableMouse(true)
    local title = handle:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    title:SetPoint("LEFT", 5, 0); title:SetText("Bosun")
    window.handle = handle

    local lock = CreateFrame("Button", nil, handle, "UIPanelButtonTemplate")
    lock:SetSize(25, 18)
    lock:SetScript("OnClick", function() window:SetLocked(not window.locked) end)
    lock:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(window.locked and "Locked: click to allow dragging" or "Unlocked: drag the window, click to lock")
        GameTooltip:Show()
    end)
    lock:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.lockButton = lock

    local edit = CreateFrame("Button", nil, handle, "UIPanelButtonTemplate")
    edit:SetSize(38, 18); edit:SetText("Edit")
    edit:SetScript("OnClick", function() if addon.OpenEditor then addon.OpenEditor() end end)
    edit:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Open the callout editor")
        GameTooltip:Show()
    end)
    edit:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.editButton = edit

    local collapse = CreateFrame("Button", nil, handle, "UIPanelButtonTemplate")
    collapse:SetSize(20, 18); collapse:SetText("-")
    -- Toolbar, left to right: Edit | Lock | Minimize.
    collapse:SetPoint("RIGHT", -2, 0)
    lock:SetPoint("RIGHT", collapse, "LEFT", -3, 0)
    edit:SetPoint("RIGHT", lock, "LEFT", -3, 0)
    local function toggleCollapsed() window:SetCollapsed(not layoutSettings(window).collapsed) end
    collapse:SetScript("OnClick", toggleCollapsed)
    collapse:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(layoutSettings(window).collapsed and "Expand the callout list" or "Collapse to the title bar")
        GameTooltip:Show()
    end)
    collapse:SetScript("OnLeave", function() GameTooltip:Hide() end)
    window.collapseButton = collapse
    title:SetPoint("RIGHT", edit, "LEFT", -4, 0)
    title:SetJustifyH("LEFT")
    title:SetWordWrap(false)
    window.titleText = title

    -- Clicking the title collapses or expands the list; right-clicking
    -- chooses which callouts to show: automatic (where I am), global only, or
    -- one instance. Unlike test mode, these still send.
    local titleButton = CreateFrame("Button", nil, handle)
    titleButton:SetPoint("TOPLEFT", title, "TOPLEFT", -3, 3)
    titleButton:SetPoint("BOTTOMRIGHT", title, "BOTTOMRIGHT", 3, -3)
    titleButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    titleButton:SetScript("OnClick", function(self, button)
        -- The mouse-up that ends a drag is not a click.
        if window.dragEndedAt and GetTime() - window.dragEndedAt < 0.25 then return end
        -- Left-click collapses or expands, like the minimize button.
        if button == "LeftButton" then toggleCollapsed(); return end
        -- Shift+right-click returns a manual choice to automatic.
        if IsShiftKeyDown() then
            if window.override and window.override.kind == "scope" then window:SetManualScope("auto") end
            return
        end
        window:OpenScopeMenu(self)
    end)
    titleButton:SetScript("OnEnter", function(self)
        title:SetTextColor(1, 1, 1)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(layoutSettings(window).collapsed and "Click to expand the callout list" or "Click to collapse to the title bar")
        GameTooltip:AddLine("Right-click to choose which callouts to show", 0.8, 0.8, 0.8)
        if window.override and window.override.kind == "scope" then
            GameTooltip:AddLine("Shift+right-click to go back to where I am (automatic)", 0.8, 0.8, 0.8)
        end
        GameTooltip:Show()
    end)
    titleButton:SetScript("OnLeave", function()
        window:UpdateTitle()
        GameTooltip:Hide()
    end)
    window.titleButton = titleButton
    -- The bar around the title text takes the same clicks. The left
    -- mouse-up that ends a drag is not a click.
    handle:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then window:OpenScopeMenu(titleButton); return end
        if button ~= "LeftButton" or window.dragging then return end
        if window.dragEndedAt and GetTime() - window.dragEndedAt < 0.25 then return end
        toggleCollapsed()
    end)
    return handle
end

-- The combat note, the button list with its separators, the empty text,
-- the scroll bar and the flash overlay.
local function buildList(window, handle, intervalToken)
    local note = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    -- Just outside the frame, top center, so no button covers it.
    note:SetPoint("BOTTOM", window, "TOP", 0, 2); note:SetText("Changes apply after combat"); note:SetTextColor(1, .72, .2); note:Hide()
    window.combatNote = note

    local list = CreateFrame("Frame", nil, window)
    list:SetPoint("TOPLEFT", 8, -32); list:SetPoint("TOPRIGHT", -8, -32); list:SetHeight(MAX_ROWS * ROW_HEIGHT)
    window.list = list
    -- A gold rule that fades out toward both ends; one per gap on screen.
    local function makeSeparator()
        local separator = CreateFrame("Frame", nil, list)
        separator.halves = {}
        for side = 1, 2 do
            local half = separator:CreateTexture(nil, "ARTWORK")
            half:SetColorTexture(1, 1, 1, 1)
            half:SetPoint("TOP"); half:SetPoint("BOTTOM")
            if side == 1 then half:SetPoint("LEFT"); half:SetPoint("RIGHT", separator, "CENTER") else half:SetPoint("LEFT", separator, "CENTER"); half:SetPoint("RIGHT") end
            separator.halves[side] = half
        end
        function separator:ApplyStyle(settings)
            local c = settings.separatorColor
            self:SetHeight(settings.separatorThickness)
            for side, half in ipairs(self.halves) do
                if half.SetGradient and CreateColor then
                    local solid, faded = CreateColor(c[1], c[2], c[3], c[4]), CreateColor(c[1], c[2], c[3], 0)
                    half:SetColorTexture(1, 1, 1, 1)
                    if side == 1 then half:SetGradient("HORIZONTAL", faded, solid) else half:SetGradient("HORIZONTAL", solid, faded) end
                else
                    half:SetColorTexture(c[1], c[2], c[3], c[4])
                end
            end
        end
        separator:Hide()
        return separator
    end
    window.separators = { makeSeparator() }
    window.separator = window.separators[1]
    window.makeSeparator = makeSeparator
    window.rows = {}
    for index = 1, MAX_ROWS do
        local row = secureButton(list, index, window)
        row:SetPoint("TOPLEFT", 0, -((index - 1) * ROW_HEIGHT)); row:SetPoint("TOPRIGHT", 0, -((index - 1) * ROW_HEIGHT))
        -- Sent this run: a small checkmark at the right edge.
        local dot = row:CreateTexture(nil, "OVERLAY")
        dot:SetSize(12, 12); dot:SetPoint("RIGHT", -4, 0); dot:SetAtlas("common-icon-checkmark"); dot:Hide()
        row.usageDot = dot
        -- Right-click sends to /say.
        local say = row:CreateTexture(nil, "OVERLAY")
        say:SetSize(12, 12); say:SetPoint("RIGHT", dot, "LEFT", -2, 0); say:SetAtlas("chatframe-button-icon-speaker-on"); say:Hide()
        row.sayIcon = say
        local iconText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        iconText:Hide()
        row.iconText = iconText
        local rejectFlash = row:CreateTexture(nil, "OVERLAY")
        rejectFlash:SetAllPoints(); rejectFlash:SetColorTexture(1, 0, 0, .75); rejectFlash:Hide()
        row.rejectFlash = rejectFlash
        window.rows[index] = row
        window.cooldownHeader:SetFrameRef("row-token-" .. index, row.cooldownToken)
    end
    window.cooldownHeader:SetFrameRef("interval-token", intervalToken)
    local empty = window:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    empty:SetPoint("TOP", handle, "BOTTOM", 0, -14); empty:SetText("No applicable callouts")
    window.empty = empty
    buildScrollBar(window)
    local flashTexture = window:CreateTexture(nil, "OVERLAY")
    flashTexture:SetAllPoints(); flashTexture:SetColorTexture(1, 0, 0, .75); flashTexture:Hide()
    window.flash = flashTexture
    -- Textures cannot take OnUpdate; drive the fade from a plain child Frame,
    -- shown only while a flash is fading.
    local flashDriver = CreateFrame("Frame", nil, window)
    flashDriver:SetScript("OnUpdate", function(self, elapsed)
        for texture in pairs(window.activeFlashes) do
            texture.elapsed = (texture.elapsed or 0) + elapsed
            texture:SetAlpha(math.max(0, .75 - texture.elapsed * 2))
            if texture.elapsed > .4 then texture:Hide(); window.activeFlashes[texture] = nil end
        end
        if next(window.activeFlashes) == nil then self:Hide() end
    end)
    flashDriver:Hide()
    window.flashDriver = flashDriver
end

-- Every row click passes through the secure cooldown check first.
local function wireSecureClicks(window)
    -- The secure wrapper owns the decision to run the protected action. Tokens
    -- are invisible/mouse-disabled but share the clicked row's rectangle, so
    -- RegisterAutoHide begins its TTL only after the cursor leaves that row.
    local cooldownPreBody = [[
        if down then return false end
        if button == "RightButton" and IsControlKeyDown() then
            self:CallMethod("BosunOpenEditor")
            return false
        end
        if button == "RightButton" then
            if not self:GetAttribute("bosun-can-say") then return false end
        elseif button ~= "LeftButton" or not self:GetAttribute("bosun-can-send") then
            return false
        end
        local rowIndex = self:GetAttribute("bosun-row-index")
        local own = control:GetFrameRef("row-token-" .. rowIndex)
        local interval = control:GetFrameRef("interval-token")
        if own:IsShown() or interval:IsShown() then
            self:CallMethod("BosunRejected")
            return false
        end
        local peers = self:GetAttribute("bosun-peer-count") or 0
        for peerIndex = 1, peers do
            local peer = control:GetFrameRef("peer-" .. rowIndex .. "-" .. peerIndex)
            if peer:IsShown() then
                self:CallMethod("BosunRejected")
                return false
            end
        end
        own:Show()
        own:RegisterAutoHide(self:GetAttribute("bosun-cooldown-seconds"))
        interval:ClearAllPoints()
        interval:SetPoint("TOPLEFT", self, "TOPLEFT")
        interval:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT")
        interval:Show()
        interval:RegisterAutoHide(self:GetAttribute("bosun-interval-seconds"))
        self:CallMethod("BosunAccepted", button)
    ]]
    for _, row in ipairs(window.rows) do
        SecureHandlerWrapScript(row, "OnClick", window.cooldownHeader, cooldownPreBody)
    end
end

-- Cooldown bookkeeping and the show, hide and mouse-wheel scripts.
local function installCooldownMethods(window, stopDrag)
    function window:RecoverCooldowns()
        if InCombatLockdown() then self.pendingCooldownRecovery = true; return false end
        self.pendingCooldownRecovery = nil
        local now, active = GetTime(), false
        for token, expiry in pairs(self.cooldownExpiries) do
            if now >= expiry then token:Hide(); self.cooldownExpiries[token] = nil else active = true end
        end
        for messageID, expiry in pairs(self.cooldownExpiriesByMessage) do
            if now >= expiry then self.cooldownExpiriesByMessage[messageID] = nil else active = true end
        end
        return active
    end
    function window:ScheduleCooldownRecovery()
        if self.cooldownTimerPending or not C_Timer or not C_Timer.After then return end
        self.cooldownTimerPending = true
        C_Timer.After(1, function()
            self.cooldownTimerPending = nil
            if InCombatLockdown() then self.pendingCooldownRecovery = true; return end
            if self:RecoverCooldowns() then self:ScheduleCooldownRecovery() end
        end)
    end
    function window:SetCooldowns(cooldown, interval)
        cooldown, interval = tonumber(cooldown) or DEFAULT_COOLDOWN, tonumber(interval) or DEFAULT_INTERVAL
        if InCombatLockdown() then
            self.pendingCooldownConfig = { cooldown = cooldown, interval = interval }
            return false
        end
        self.cooldownSeconds, self.intervalSeconds = cooldown, interval
        self:Render()
        return true
    end
    window:SetScript("OnHide", function() stopDrag(); window:RecoverCooldowns() end)
    window:SetScript("OnShow", function() window:RecoverCooldowns() end)
    window:SetScript("OnMouseWheel", function(_, delta)
        if InCombatLockdown() then window.combatNote:Show(); return end
        -- With the list growing up, later callouts are higher: wheel up shows them.
        if layoutSettings(window).growUp and not layoutSettings(window).growUpTopDown then delta = -delta end
        window.offset = math.max(0, math.min(math.max(0, #window.messages - layoutSettings(window).maxRows), (window.offset or 0) - delta))
        window:Render()
    end)
end

-- Which callouts show: real scope overrides, test mode, and the title menu.
local function installScopeMethods(window)
    -- The group ID of a "collection:<group id>" choice, or nil.
    local function collectionOf(override)
        local scope = override and override.kind == "scope" and override.where and override.where.scope
        return type(scope) == "string" and scope:match("^collection:(.+)$") or nil
    end
    function window:CollectionID() return collectionOf(self.override) end
    -- Also true for the collection test mode will return to.
    function window:IsCollectionOpen(groupID)
        local restore = addon.TestMode and addon.TestMode.restoreOverride
        return collectionOf(restore or self.override) == groupID
    end
    -- The groups opened by hand, in group order.
    function window:Collections()
        local result = {}
        for _, group in ipairs(self.db.groups) do
            if group.manual then result[#result + 1] = group end
        end
        return result
    end
    -- Back to automatic when a collection is open (or, with an ID, that one),
    -- including one that test mode would return to.
    function window:CloseCollection(groupID)
        local function closes(override)
            local id = collectionOf(override)
            return id ~= nil and (groupID == nil or id == groupID)
        end
        if addon.TestMode and closes(addon.TestMode.restoreOverride) then addon.TestMode.restoreOverride = nil end
        if closes(self.pendingOverride) then self.pendingOverride = nil end
        if closes(self.override) then
            -- SetOverride drops a queued test mode change; keep it.
            local pending, pendingSet = self.pendingOverride, self.pendingOverrideSet
            self:SetOverride(nil)
            self.pendingOverride, self.pendingOverrideSet = pending, pendingSet
        end
    end
    -- An override either selects a real scope or supplies all simulated test
    -- context. It remains session-only, like the old separate controls.
    function window:IsTestOverride()
        return self.override and self.override.kind == "test"
    end
    function window:OverrideSends()
        if self:IsTestOverride() then return false end
        return not self.override or self.override.sends ~= false
    end
    function window:OverrideContext()
        local override = self.override
        if not override then
            local context = playerContext()
            context.groups = calloutGroups(self.db)
            return context
        end
        if override.kind == "test" then
            local context = copyTable(override.context)
            context.picked = "test"
            context.groups = calloutGroups(self.db)
            return context
        end
        local scope = override.where and override.where.scope
        local context = playerContext()
        local collection = collectionOf(override)
        if collection then
            context.collection = collection
        elseif scope == "global" then
            context.instanceID = nil
        else
            local item = addon.Catalog.get(scope)
            context.instanceID = scope
            context.contentType = item and item.contentType or "dungeon"
        end
        -- A chosen scope is not where the player is: every boss's callouts.
        context.bosses = nil
        context.picked = scope
        context.groups = calloutGroups(self.db)
        return context
    end
    function window:UpdateTitle()
        local override = self.override
        if self:IsTestOverride() then
            local context = override.context
            local id = context.instanceID
            local name = id and addon.Catalog.nameFor(id) or context.placeName or "Open world"
            self.titleText:SetText("TEST: " .. name)
            self.titleText:SetTextColor(0.4, 0.8, 1)
            return
        end
        local scope = override and override.where and override.where.scope
        if not scope then
            -- Automatic: name the instance being shown, like a manual choice
            -- (normal color, since nothing is overridden).
            local inInstance = IsInInstance()
            local name = inInstance and GetInstanceInfo() or nil
            self.titleText:SetText(name and name ~= "" and ("Bosun: " .. name) or "Bosun")
            self.titleText:SetTextColor(1, 0.82, 0)
            return
        end
        local name
        local collection = self:CollectionID()
        if collection then
            local group = calloutGroups(self.db)[collection]
            name = group and group.name or "Collection"
        else
            name = scope == "global" and "Group callouts only" or addon.Catalog.nameFor(scope)
        end
        self.titleText:SetText("Bosun: " .. name)
        self.titleText:SetTextColor(1, 0.55, 0.15)
    end
    -- With `reveal`, the panel shows while this choice lasts, even when the
    -- hide rules would hide it.
    function window:SetManualScope(scope, reveal)
        -- Opening a collection brings back a panel hidden by hand.
        if type(scope) == "string" and scope:find("^collection:") then self:EndHandHide() end
        local pendingTest = self.pendingOverrideSet and self.pendingOverride and self.pendingOverride.kind == "test"
        if (self:IsTestOverride() or pendingTest) and addon.TestMode then
            addon.TestMode:SetRestoreScope(scope, reveal)
            return
        end
        if scope == "auto" then
            self:SetOverride(nil)
            return
        end
        self:SetOverride({ kind = "scope", sends = true, where = { scope = scope, reveal = reveal } })
    end
    -- A choice from a menu that did not open on the panel: the panel may be
    -- hidden, so it appears with the choice. Automatic goes back to the
    -- normal rules, undoing a show or hide by hand.
    function window:PickScope(scope)
        self:EndHandHide()
        if scope == "auto" then
            self.manualShown, self.pendingShown = false, nil
            self:SetManualScope(scope)
            return
        end
        self:SetManualScope(scope, true)
        if InCombatLockdown() and not self:PanelVisible() then self:SayAfterCombat(true) end
    end
    -- Test mode: the panel shows what it would for a simulated player, group
    -- and instance. Callouts do not send while it is on. Protected changes
    -- wait for combat to end, like any other.
    function window:SetOverride(override)
        -- A queued test change can be replaced while still in combat. This is
        -- important when the test panel is closed before combat ends.
        if self.pendingOverrideSet then
            self.pendingOverride = nil
            self.pendingOverrideSet = nil
        end
        local changingTest = self:IsTestOverride() or (override and override.kind == "test")
        if changingTest and InCombatLockdown() then
            self.pendingOverride = override
            self.pendingOverrideSet = true
            self.combatNote:Show()
            local startingTest = override and override.kind == "test"
            addon.Print(startingTest and "Test mode will start after combat." or "Test mode will end after combat.")
            return false
        end
        local previous = self.override
        local previousKind = previous and previous.kind
        local nextKind = override and override.kind
        local function overrideScope(value)
            if not value then return nil end
            if value.kind == "scope" then return value.where and value.where.scope end
            local context = value.context or {}
            return context.instanceID or context.contentType
        end
        local scopeChanged = overrideScope(previous) ~= overrideScope(override)
        self.override = override
        if previousKind ~= nextKind or scopeChanged then self.offset = 0 end
        self:UpdateTitle()
        if InCombatLockdown() then self.combatNote:Show() end
        self:Render()
        return true
    end
    local function isSelected(value)
        local override
        local pendingTest = window.pendingOverrideSet and window.pendingOverride and window.pendingOverride.kind == "test"
        if (window:IsTestOverride() or pendingTest) and addon.TestMode then
            override = addon.TestMode.restoreOverride
        else
            override = window.override
        end
        local scope = override and override.kind == "scope" and override.where and override.where.scope
        return (scope or "auto") == value
    end
    local function setSelected(value) window:SetManualScope(value) end
    local function pickScope(value) window:PickScope(value) end
    local function addCollections(parent, collections, choose)
        local counts = {}
        for _, message in ipairs(window.store:list()) do
            if message.scope.kind == "global" and message.kind ~= "separator" then
                counts[message.scope.group] = (counts[message.scope.group] or 0) + 1
            end
        end
        for _, group in ipairs(collections) do
            local count = counts[group.id]
            parent:CreateRadio(group.name .. (count and " |cff999999(" .. count .. ")|r" or ""),
                isSelected, choose, "collection:" .. group.id)
        end
    end
    -- Only the collections, at the cursor; false when there are none.
    function window:OpenCollectionMenu()
        local collections = self:Collections()
        if #collections == 0 then return false end
        MenuUtil.CreateContextMenu(UIParent, addon.CappedMenu(function(_, root)
            root:CreateTitle("Collections")
            addCollections(root, collections, pickScope)
        end))
        return true
    end
    -- Opened from the panel's title or from the launcher (Launcher.lua).
    function window:OpenScopeMenu(owner)
        local choose = owner == self.titleButton and setSelected or pickScope
        MenuUtil.CreateContextMenu(owner, addon.CappedMenu(function(_, root)
            root:CreateTitle("Show callouts for")
            root:CreateRadio("Where I am (automatic)", isSelected, choose, "auto")
            root:CreateRadio("Group callouts only", isSelected, choose, "global")
            local collections = self:Collections()
            if #collections > 0 then addCollections(root:CreateButton("Collections"), collections, choose) end
            root:CreateDivider()
            local editor = addon.Editor
            if editor and editor.addInstanceMenu then editor:addInstanceMenu(root, isSelected, choose, editor:instanceCounts()) end
            if addon.OpenTestMode then
                root:CreateDivider()
                root:CreateButton("Test mode...", function() addon.OpenTestMode() end)
            end
        end))
    end
end

-- Visibility, opacity, icons, collapsing, locking and usage marks.
-- Room on the right of the list: for the scroll bar, or for the size grip so
-- it does not cover the bottom button.
local function listInset(window, scrolling)
    return scrolling and 24 or window.resizeGrip:IsShown() and 22 or 8
end

local function installDisplayMethods(window, stopDrag)
    -- "Hide when not in a group", plus optionally "...and when not in an
    -- instance": with both, the panel shows only in a group inside an instance.
    function window:HiddenByRules()
        local settings = layoutSettings(self)
        if not settings.hideSolo then return false end
        local test = self:IsTestOverride() and self.override.context
        local inGroup, inInstance = IsInGroup(), IsInInstance()
        if test then inGroup, inInstance = test.inGroup, test.inInstance end
        if not inGroup then return true, "not in a group" end
        if settings.hideSoloOnlyOutside and not inInstance then return true, "not in an instance" end
        return false
    end
    -- Settings preview: show a separator even without instance callouts, so
    -- its look can be tuned.
    function window:SetSeparatorPreview(on)
        on = on and true or nil
        if self.separatorPreview == on then return end
        self.separatorPreview = on
        if InCombatLockdown() then self.pendingRender = true; self.combatNote:Show(); return end
        self:Render()
    end
    function window:ApplyOpacity(inCombat)
        local settings = layoutSettings(self)
        if inCombat == nil then inCombat = InCombatLockdown() end
        if self:IsTestOverride() then inCombat = self.override.context.combat end
        self:SetAlpha(inCombat and settings.opacityCombat or settings.opacity)
    end
    -- Hiding a frame with secure buttons is only allowed from secure code in
    -- combat, so a state driver hides the panel's (otherwise invisible) parent.
    function window:ApplyCombatHiding()
        if InCombatLockdown() then self.pendingCombatHiding = true; return end
        self.pendingCombatHiding = nil
        local wrapper = self.wrapper
        if layoutSettings(self).hideInCombat then
            RegisterStateDriver(wrapper, "visibility", "[combat] hide; show")
        else
            UnregisterStateDriver(wrapper, "visibility")
            wrapper:Show()
        end
    end
    -- The active layout's settings, with defaults filled in (for the editor's
    -- settings page).
    function window:LayoutSettings() return layoutSettings(self) end
    -- Edge-pinned filter icons: a separate string at the button's edge, with
    -- the label inset to leave room. The right edge sits inside the /say and
    -- usage icons.
    function window:PlaceRowIcons(row, icons, placement)
        local text = row:GetFontString()
        local EDGE, GAP = 6, 4
        local MARK = iconSizeFor(layoutSettings(self).buttonHeight) + 2
        local pinned = icons ~= "" and (placement == "EDGE_LEFT" or placement == "EDGE_RIGHT")
        row.iconText:SetText(pinned and icons or "")
        row.iconText:ClearAllPoints()
        row.iconText:SetShown(pinned)
        local iconWidth = pinned and row.iconText:GetStringWidth() or 0

        -- Right side, outermost first: pinned icons (at the same distance from
        -- the edge as left-pinned ones), then the usage checkmark, then /say.
        -- A disabled checkmark does not reserve space.
        local showCheckmarks = layoutSettings(self).showCheckmarks
        row.usageDot:ClearAllPoints()
        row.sayIcon:ClearAllPoints()
        local rightInset
        if pinned and placement == "EDGE_RIGHT" then
            row.iconText:SetPoint("RIGHT", row, "RIGHT", -EDGE, 0)
            row.usageDot:SetPoint("RIGHT", row.iconText, "LEFT", -2, 0)
            rightInset = EDGE + iconWidth + 2 + (showCheckmarks and MARK or 0)
            if row.sayIcon:IsShown() then
                row.sayIcon:SetPoint("RIGHT", showCheckmarks and row.usageDot or row.iconText,
                    "LEFT", -2, 0)
            end
        else
            row.usageDot:SetPoint("RIGHT", row, "RIGHT", -4, 0)
            rightInset = 4 + (showCheckmarks and MARK or 0)
            if row.sayIcon:IsShown() then
                if showCheckmarks then
                    row.sayIcon:SetPoint("RIGHT", row.usageDot, "LEFT", -2, 0)
                else
                    row.sayIcon:SetPoint("RIGHT", row, "RIGHT", -4, 0)
                end
            end
        end
        if row.sayIcon:IsShown() then rightInset = rightInset + MARK end

        local leftInset = 8
        if pinned and placement == "EDGE_LEFT" then
            row.iconText:SetPoint("LEFT", row, "LEFT", EDGE, 0)
            leftInset = EDGE + iconWidth + GAP
        end
        rightInset = rightInset + GAP
        -- Centered text stays centered on the whole button: inset both sides
        -- equally so edge icons don't pull it off-center.
        if layoutSettings(self).textAlign == "CENTER" then
            local inset = math.max(leftInset, rightInset)
            leftInset, rightInset = inset, inset
        end
        if text then
            text:ClearAllPoints()
            text:SetPoint("LEFT", row, "LEFT", leftInset, 0)
            text:SetPoint("RIGHT", row, "RIGHT", -rightInset, 0)
            -- A new justification only shows once the string is laid out
            -- again; with unchanged text and anchors (Left <-> Right) WoW
            -- keeps the old layout, so clear and re-set the text to reflow.
            text:SetJustifyH(layoutSettings(self).textAlign)
            local label = text:GetText()
            text:SetText("")
            text:SetText(label or "")
        end
    end
    function window:SetCollapsed(collapsed)
        if InCombatLockdown() then
            self.pendingCollapsed = collapsed and true or false
            self.combatNote:Show()
            return
        end
        self.pendingCollapsed = nil
        layoutSettings(self).collapsed = collapsed and true or false
        self:Render()
    end
    function window:UpdateResizeGrip()
        local shown = not self.locked and not layoutSettings(self).collapsed
        if shown ~= self.resizeGrip:IsShown() then
            self.resizeGrip:SetShown(shown)
            self:UpdateListInsets()
        end
    end
    -- Moves secure rows: out of combat only.
    function window:UpdateListInsets()
        if InCombatLockdown() then self.pendingRender = true; return end
        local right = listInset(self, self.scrolling)
        self.list:ClearAllPoints()
        if layoutSettings(self).growUp then
            self.list:SetPoint("BOTTOMLEFT", 8, LIST_TOP)
            self.list:SetPoint("BOTTOMRIGHT", -right, LIST_TOP)
        else
            self.list:SetPoint("TOPLEFT", 8, -LIST_TOP)
            self.list:SetPoint("TOPRIGHT", -right, -LIST_TOP)
        end
    end
    function window:SetLocked(locked)
        self.locked = locked and true or false
        positionSettings(self).locked = self.locked
        if self.locked then stopDrag() end
        if self.resizeGrip then self:UpdateResizeGrip() end
        self.lockButton:SetText(self.locked and "L" or "U")
    end
    function window:UpdateUsageDots()
        local entries = Core.UsageState.ensure(self.character).entries
        local showCheckmarks = layoutSettings(self).showCheckmarks
        for _, row in ipairs(self.rows) do row.usageDot:SetShown(showCheckmarks and row.message and entries[row.message.id] ~= nil) end
    end
    -- Many events can each ask for a redraw in the same frame (a roster
    -- burst, inspect results, a spec change): draw once, on the next frame.
    function window:RequestRender()
        if self.renderQueued then return end
        self.renderQueued = true
        C_Timer.After(0, function()
            self.renderQueued = nil
            self:Render()
        end)
    end
    -- Hiding by hand keeps the window hidden until EndHandHide. Showing by
    -- hand keeps it up; a toggle does so only when the rules would hide it,
    -- so hiding and showing again changes nothing. Out of combat only.
    function window:ApplyManualShown(shown, toggled)
        self.handHidden = not shown or nil
        self.manualShown = shown and not toggled
        self:Render()
        if shown and not self:IsShown() then
            self.manualShown = true
            self:Render()
        end
    end
    -- Hiding by hand ends when a collection is opened or an instance entered.
    function window:EndHandHide()
        self.handHidden = nil
        if self.pendingShown == false then self.pendingShown = nil end
    end
    -- "Hide in combat" hides the parent, not the window itself.
    function window:PanelVisible() return self:IsShown() and self.wrapper:IsShown() end
    function window:SayAfterCombat(shown)
        addon.Print(shown and "The panel will show after combat." or "The panel will hide after combat.")
    end
    -- /bosun show and hide, and the launcher. The window holds secure
    -- buttons, so in combat the choice waits for combat to end.
    function window:SetPanelShown(shown, toggled)
        if not shown and (self:IsTestOverride() or self.separatorPreview) then
            addon.Print("The panel stays visible in test mode and while previewing the separator.")
            return
        end
        if InCombatLockdown() then
            self.pendingShown, self.pendingToggled = shown, toggled
            self.combatNote:Show()
            self:SayAfterCombat(shown)
        else
            self:ApplyManualShown(shown, toggled)
        end
    end
    function window:TogglePanel()
        local shown = self.pendingShown
        if shown == nil then shown = self:PanelVisible() end
        self:SetPanelShown(not shown, true)
    end
    function window:ResetUsageForContext(newChallenge)
        local base = usageInstanceKey()
        if not base then return false end
        local state = Core.UsageState.ensure(self.character)
        if newChallenge then
            return Core.UsageState.resetForRun(self.character, base .. ":started:" .. tostring(time()))
        end
        -- Same run: the base key, or a key started inside it (exact, so
        -- dungeon 1 is not mistaken for dungeon 12).
        if state.runKey == base or (state.runKey and state.runKey:sub(1, #base + 9) == base .. ":started:") then return false end
        return Core.UsageState.resetForRun(self.character, base)
    end
end

-- The callouts to show, in order (window.messages), and before which of
-- them a gap goes.
local function collectMessages(window, context)
    -- Buttons only; custom separators become gaps before the next button.
    local breaksBefore = {}
    window.messages = {}
    local pendingBreak = false
    for _, item in ipairs(Core.Filters.applicable(window.store:list(), context)) do
        if item.kind == "separator" then
            pendingBreak = true
        else
            window.messages[#window.messages + 1] = item
            if pendingBreak then breaksBefore[#window.messages] = true end
            pendingBreak = false
        end
    end
    if window.separatorPreview then
        -- Settings preview: a fake instance callout on top guarantees a
        -- separator (with a fake group callout below it when there is none).
        local list = { { id = "preview:instance", preview = true, label = "Instance callout (preview)", body = "", scope = { kind = "instance" } } }
        local hasGlobal = false
        for _, message in ipairs(window.messages) do
            if message.scope.kind == "global" then list[#list + 1] = message; hasGlobal = true end
        end
        if not hasGlobal then
            list[#list + 1] = { id = "preview:global", preview = true, label = "Global callout (preview)", body = "", scope = { kind = "global" } }
        end
        window.messages = list
        breaksBefore = {}
    end
    -- Instance callouts are first, then every group gets its own block.
    -- A callout without a group belongs to the first group, as in Filters.
    local groups = calloutGroups(window.db)
    for index = 2, #window.messages do
        local previous = window.messages[index - 1].scope
        local current = window.messages[index].scope
        local previousGroup = Core.Filters.groupID(window.messages[index - 1], nil, groups)
        local currentGroup = Core.Filters.groupID(window.messages[index], nil, groups)
        if previous.kind ~= current.kind or (current.kind == "global" and previousGroup ~= currentGroup) then
            breaksBefore[index] = true
        end
    end
    return breaksBefore
end

-- Where rows go when stacked without gaps: the offset of each of `total` rows
-- from the title bar's end of the list, the separators before the slots in
-- `breaks`, and the panel height. Only the first `shown` rows are on screen.
local function stackRows(window, settings, breaks, shown, total, collapsed)
    local rowHeight, gap = window.rowHeight or ROW_HEIGHT, separatorGap(settings)
    local stack = { rows = {}, separators = {}, separatorRows = {} }
    for slot = 1, total do
        local y = (slot - 1) * rowHeight + #stack.separators * gap
        if slot > 1 and slot <= shown and breaks[slot] then
            -- Centered in the space between the two buttons.
            local above = y - rowHeight + settings.buttonHeight
            y = y + gap
            stack.separatorRows[#stack.separatorRows + 1] = slot
            stack.separators[#stack.separators + 1] = math.floor((above + y - settings.separatorThickness) / 2 + 0.5)
        end
        stack.rows[slot] = y
    end
    -- Grow up but read top to bottom: lay the rows out from the top of the
    -- block they fill, then measure that from the bottom.
    if settings.growUp and settings.growUpTopDown then
        local blockHeight = (math.max(1, shown) - 1) * rowHeight + settings.buttonHeight + #stack.separators * gap
        for slot, y in ipairs(stack.rows) do stack.rows[slot] = blockHeight - y - settings.buttonHeight end
        for number, y in ipairs(stack.separators) do stack.separators[number] = blockHeight - y - settings.separatorThickness end
    end
    stack.height = collapsed and COLLAPSED_HEIGHT
        or math.max(MIN_PANEL_HEIGHT, heightForRows(math.max(1, shown), rowHeight, settings.buttonHeight, #stack.separators * gap))
    return stack
end

-- The separators and the scroll bar are not protected: these two also run in
-- combat, when a raid boss changes the list.
local function placeSeparators(window, settings, stack, collapsed)
    for number = #window.separators + 1, #stack.separators do window.separators[number] = window.makeSeparator() end
    for number, separator in ipairs(window.separators) do
        local y = stack.separators[number]
        separator:ClearAllPoints()
        if y then
            separator:ApplyStyle(settings)
            if settings.growUp then
                separator:SetPoint("BOTTOMLEFT", window.list, "BOTTOMLEFT", 6, y)
                separator:SetPoint("BOTTOMRIGHT", window.list, "BOTTOMRIGHT", -6, y)
            else
                separator:SetPoint("TOPLEFT", window.list, "TOPLEFT", 6, -y)
                separator:SetPoint("TOPRIGHT", window.list, "TOPRIGHT", -6, -y)
            end
        end
        separator:SetShown(y ~= nil and not collapsed)
    end
end

local function placeScrollBar(window, settings, count, offset, visibleRows, collapsed)
    local scrolling = not collapsed and count > visibleRows
    window.scrollBar:SetShown(scrolling)
    if scrolling then
        window.scrollMax = count - visibleRows
        local flipped = settings.growUp and not settings.growUpTopDown
        window.scrollValue = flipped and (window.scrollMax - offset) or offset
        window.scrollBar:SetMinMaxValues(0, window.scrollMax)
        window.scrollBar:SetValue(window.scrollValue)
    end
    window.scrolling = scrolling
end

-- Rows and separators placed for orientation and scroll offset; then the
-- height that fits them and the scroll bar. Returns the layout used.
local function layoutRows(window, settings, visibleRows, collapsed)
    local offset = window.offset or 0
    local shownCount = math.min(visibleRows, #window.messages - offset)
    local breaks = {}
    for slot = 2, shownCount do breaks[slot] = window.breaksBefore[offset + slot] end
    local stack = stackRows(window, settings, breaks, shownCount, #window.rows, collapsed)
    window.separatorAt = stack.separatorRows[1]
    window.separatorRows = stack.separatorRows
    for index, row in ipairs(window.rows) do
        local y = stack.rows[index]
        row.offsetY = y
        row:ClearAllPoints()
        if settings.growUp then
            row:SetPoint("BOTTOMLEFT", 0, y)
            row:SetPoint("BOTTOMRIGHT", 0, y)
        else
            row:SetPoint("TOPLEFT", 0, -y)
            row:SetPoint("TOPRIGHT", 0, -y)
        end
    end
    placeSeparators(window, settings, stack, collapsed)
    window:SetHeightKeepingTop(stack.height)
    if collapsed then window.empty:Hide() end
    placeScrollBar(window, settings, #window.messages, offset, visibleRows, collapsed)
    window:UpdateListInsets()
    return stack
end

local function hidesOnBoss(message)
    return message.filters ~= nil and message.filters.hideInMythicPlus == true
end

-- What the list shows during a raid boss fight: the callouts without "Hide in
-- Mythic+ & raid bosses", from the same scroll position. Those already on
-- screen keep their row; others from the list fill the freed places from
-- spare rows. Returns nil when no callout has the option.
local function bossView(window, visibleRows)
    local offset, remaining, before = window.offset or 0, {}, 0
    for index, message in ipairs(window.messages) do
        if not hidesOnBoss(message) then
            remaining[#remaining + 1] = index
            if index <= offset then before = before + 1 end
        end
    end
    if #remaining == #window.messages then return nil end
    local view = { rows = {}, spares = {}, breaks = {}, total = #remaining, visibleRows = visibleRows,
        offset = math.min(before, math.max(0, #remaining - visibleRows)) }
    local nextSpare, previous = visibleRows + 1, nil
    for position = view.offset + 1, math.min(#remaining, view.offset + visibleRows) do
        local index = remaining[position]
        local row = index - offset
        if row < 1 or row > visibleRows then row, nextSpare = nextSpare, nextSpare + 1 end
        -- Past the last row there is no spare left: the list just shrinks.
        if row <= MAX_ROWS then
            local slot = #view.rows + 1
            view.rows[slot] = row
            if row > visibleRows then view.spares[row] = window.messages[index] end
            for at = (previous or index) + 1, index do
                if window.breaksBefore[at] then view.breaks[slot] = true end
            end
            previous = index
        end
    end
    return view
end

-- The rows (by index) that send the same text share one cooldown.
local function bodyPeersOf(rowMessages)
    local bodyPeers = {}
    for index = 1, MAX_ROWS do
        local message = rowMessages[index]
        if message then
            local key = bodyHash(message.body)
            bodyPeers[key] = bodyPeers[key] or {}
            bodyPeers[key][#bodyPeers[key] + 1] = index
        end
    end
    return bodyPeers
end

local function bindRow(window, row, index, message, settings, context, noSend, bodyPeers)
    local iconSize = iconSizeFor(settings.buttonHeight)
    local markerSize = addon.MarkerSize(settings.fontSize)
    local icons = addon.ActiveFilterIcons(message, context, iconSize)
    local label = addon.ButtonIcon(message, iconSize)
        .. addon.RenderSpellTokens(Core.Markers.render(message.label, markerSize), markerSize)
    local placement = settings.iconPlacement
    -- Preserve this render's prefix so hover never rebuilds text.
    row.hoverIconTexture = buttonIconTexture(message)
    row.hoverFilterIcons = placement == "TEXT_LEFT" and icons or ""
    if placement == "TEXT_RIGHT" then
        row:SetText(label .. (icons ~= "" and (" " .. icons) or ""))
    elseif placement == "TEXT_LEFT" then
        row:SetText(icons .. label)
    else
        row:SetText(label)
    end
    row.sayIcon:SetShown(message.sayOnRightClick == true)
    window:PlaceRowIcons(row, (placement == "EDGE_LEFT" or placement == "EDGE_RIGHT") and icons or "", placement)
    local macrotext, tooLong = addon.CalloutMacrotext(window, message)
    -- /say needs no group, so it is offered even when group chat is not.
    local sayText, sayTooLong = nil, false
    if message.sayOnRightClick then sayText, sayTooLong = addon.CalloutMacrotext(window, message, "/s") end
    if noSend or message.preview then macrotext, sayText, tooLong, sayTooLong = nil, nil, false, false end
    row.tooLong = tooLong or sayTooLong
    if row.tooLong then row:SetText("|cff808080" .. label .. "|r") end
    row:SetAttribute("type1", macrotext and "macro" or nil)
    row:SetAttribute("macrotext1", macrotext)
    row:SetAttribute("bosun-can-send", macrotext ~= nil)
    row:SetAttribute("type2", sayText and "macro" or nil)
    row:SetAttribute("macrotext2", sayText)
    row:SetAttribute("bosun-can-say", sayText ~= nil)
    -- Test mode: clicks pass the cooldown checks (so those behave
    -- as for real) but have no action; the window echoes them.
    row.testChannel = nil
    if window:IsTestOverride() and not message.preview then
        row.testChannel = window.override.context.channel
        row:SetAttribute("bosun-can-send", window.override.context.channel ~= nil)
        row:SetAttribute("bosun-can-say", message.sayOnRightClick == true)
    end
    row:SetAttribute("bosun-row-index", index)
    row:SetAttribute("bosun-cooldown-seconds", window.cooldownSeconds)
    row:SetAttribute("bosun-interval-seconds", window.intervalSeconds)
    local peers = bodyPeers[bodyHash(message.body)] or {}
    row:SetAttribute("bosun-peer-count", #peers)
    for peerIndex, sourceIndex in ipairs(peers) do
        window.cooldownHeader:SetFrameRef("peer-" .. index .. "-" .. peerIndex, window.rows[sourceIndex].cooldownToken)
    end
    local expiry = window.cooldownExpiriesByMessage[message.id]
    -- A row still showing the same callout keeps its token as the
    -- secure click left it: an insecure Hide/Show would drop the
    -- token's secure auto-hide and could block it all fight.
    if row.tokenMessageID ~= message.id then
        row.tokenMessageID = message.id
        row.cooldownToken:Hide()
        window.cooldownExpiries[row.cooldownToken] = nil
        if expiry and expiry > GetTime() then
            -- The recovery timer hides the token once its expiry passes.
            row.cooldownToken:Show()
            window.cooldownExpiries[row.cooldownToken] = expiry
            window:ScheduleCooldownRecovery()
        end
    end
    row:Show()
end

local function clearRow(window, row)
    row.hoverIconTexture, row.hoverFilterIcons = nil, ""
    row.tooLong = nil
    row.tokenMessageID = nil
    row.cooldownToken:Hide()
    window.cooldownExpiries[row.cooldownToken] = nil
    row:SetAttribute("type1", nil); row:SetAttribute("macrotext1", nil); row:SetAttribute("bosun-can-send", false)
    row:SetAttribute("type2", nil); row:SetAttribute("macrotext2", nil); row:SetAttribute("bosun-can-say", false)
    row:SetAttribute("bosun-peer-count", 0); row:Hide()
end

-- The editor's group page says what the panel does right now.
local function panelChanged()
    if addon.Editor then addon.Editor:refreshPanelStatus() end
end

-- Whether the panel shows with this many callouts (outside test mode), and if
-- not, why.
local function panelShown(window, count, roleAllowed)
    if window.separatorPreview then return true end
    if window.handHidden then return false, "hidden by hand" end
    -- A collection, or a choice made while the panel was hidden, was
    -- opened on purpose: the hide rules do not apply.
    local opened = window:CollectionID() or (window.override and window.override.where.reveal)
    if window.manualShown or opened then return true end
    if count == 0 then return false, "no callouts match" end
    if not roleAllowed then return false, "role" end
    local hidden, reason = window:HiddenByRules()
    return not hidden, reason
end

-- Shown or hidden by the rules; a test override stays visible and reports
-- why the real panel would hide.
local function updateShown(window, settings, roleAllowed)
    local hiddenByRule, ruleReason = window:HiddenByRules()
    local test = window:IsTestOverride() and window.override.context
    if test then
        -- Report what the real panel would do; keep it visible to inspect.
        local reason
        if #window.messages == 0 then reason = "no callouts match"
        elseif not roleAllowed then reason = "your role is turned off in Settings"
        elseif hiddenByRule then reason = ruleReason
        elseif test.combat and settings.hideInCombat then reason = "hide in combat is on" end
        window.testHiddenReason = reason
        window:SetShown(true)
        if addon.TestMode and addon.TestMode.onRender then addon.TestMode.onRender(#window.messages, reason) end
    else
        window.testHiddenReason = nil
        local shown, reason = panelShown(window, #window.messages, roleAllowed)
        window.hiddenReason = reason
        window:SetShown(shown)
    end
end

-- A pull starts combat, when Render has to wait, so the game itself switches
-- the list on a raid boss: this state follows the boss units. Between them
-- (an intermission) "combat" keeps the list as it is until the fight ends.
local BOSS_STATES = "[@boss1,exists][@boss2,exists][@boss3,exists][@boss4,exists][@boss5,exists] boss; [combat] combat; none"

-- Runs in the game's restricted environment. Every position and size was
-- worked out by Render; "full-" is the normal list and "boss-" the shorter one.
local BOSS_BODY = [[
    if newstate ~= "boss" and newstate ~= "none" then return end
    local boss = newstate == "boss"
    if boss == (self:GetAttribute("applied") or false) then return end
    self:SetAttribute("applied", boss)
    local list = boss and "boss-" or "full-"
    local edge = self:GetAttribute("edge")
    local left, right = edge .. "LEFT", edge .. "RIGHT"
    for index = 1, self:GetAttribute("rows") do
        local row = self:GetFrameRef("row-" .. index)
        local y = row:GetAttribute("bosun-" .. list .. "y")
        if y then
            row:ClearAllPoints()
            row:SetPoint(left, "$parent", left, 0, y)
            row:SetPoint(right, "$parent", right, 0, y)
            row:Show()
        else
            row:Hide()
        end
        -- The game never times out a token whose button moved or hid, which
        -- would block the callout for the rest of the fight.
        self:GetFrameRef("token-" .. index):Hide()
    end
    self:GetFrameRef("interval-token"):Hide()
    local frame, top = self:GetFrameRef("list"), self:GetAttribute("list-y")
    frame:ClearAllPoints()
    frame:SetPoint(left, "$parent", left, 8, top)
    frame:SetPoint(right, "$parent", right, -self:GetAttribute(list .. "inset"), top)
    local window = self:GetFrameRef("window")
    window:SetHeight(self:GetAttribute(list .. "height"))
    if self:GetAttribute(list .. "shown") then window:Show() else window:Hide() end
    self:CallMethod("BosunBossChanged", boss)
]]

local function createBossHeader(window)
    local header = CreateFrame("Frame", addonName .. "BossHeader", UIParent, "SecureHandlerStateTemplate")
    for index, row in ipairs(window.rows) do
        header:SetFrameRef("row-" .. index, row)
        header:SetFrameRef("token-" .. index, row.cooldownToken)
    end
    header:SetFrameRef("interval-token", window.intervalToken)
    header:SetFrameRef("list", window.list)
    header:SetFrameRef("window", window)
    -- The unprotected parts of the list, which the secure code cannot reach.
    function header:BosunBossChanged(boss)
        local view, settings = window.bossView, layoutSettings(window)
        if not view then return end
        local collapsed = settings.collapsed
        placeSeparators(window, settings, boss and view.stack or view.fullStack, collapsed)
        placeScrollBar(window, settings, boss and view.total or #window.messages, boss and view.offset or window.offset,
            view.visibleRows, collapsed)
        window.empty:SetShown(boss and #view.rows == 0 and not collapsed)
        panelChanged()
    end
    header:SetAttribute("_onstate-boss", BOSS_BODY)
    window.bossHeader = header
    return header
end

-- Hands the boss list to the secure code, or with no view turns it off.
local function armBossView(window, settings, view, fullStack, collapsed, shown)
    local header = window.bossHeader
    if window.bossView then UnregisterStateDriver(header, "boss") end
    window.bossView = view
    if not view then return end
    header = header or createBossHeader(window)
    view.fullStack = fullStack
    view.stack = stackRows(window, settings, view.breaks, #view.rows, #view.rows, collapsed)
    local direction = settings.growUp and 1 or -1
    for index, row in ipairs(window.rows) do
        row:SetAttribute("bosun-full-y", row:IsShown() and direction * row.offsetY or nil)
        row:SetAttribute("bosun-boss-y", nil)
    end
    for slot, index in ipairs(view.rows) do window.rows[index]:SetAttribute("bosun-boss-y", direction * view.stack.rows[slot]) end
    header:SetAttribute("edge", settings.growUp and "BOTTOM" or "TOP")
    header:SetAttribute("rows", #window.rows)
    header:SetAttribute("list-y", direction * LIST_TOP)
    header:SetAttribute("full-inset", listInset(window, window.scrolling))
    header:SetAttribute("boss-inset", listInset(window, not collapsed and view.total > view.visibleRows))
    header:SetAttribute("full-height", fullStack.height)
    header:SetAttribute("boss-height", view.stack.height)
    header:SetAttribute("full-shown", window:IsShown())
    header:SetAttribute("boss-shown", shown)
    -- Render has just drawn the full list: forget the last state, so a boss
    -- that is already there switches it again at once.
    header:SetAttribute("applied", nil)
    header:SetAttribute("state-boss", nil)
    RegisterStateDriver(header, "boss", BOSS_STATES)
end

local function installRender(window)
    function window:Render()
        if InCombatLockdown() then self.pendingRender = true; panelChanged(); return end
        self.pendingRender = nil
        self:HideHoverIcon()
        local context = self:OverrideContext()
        local noSend = not self:OverrideSends()
        self.context = context
        self.breaksBefore = collectMessages(self, context)
        self:UpdateTitle()
        local roles = layoutSettings(self).roles
        local roleAllowed = not context.role or context.role == "NONE" or roles[context.role] ~= false
        local settings = layoutSettings(self)
        local visibleRows = self.sizing and self.liveRows or settings.maxRows
        self:ApplyLayout()
        self.offset = math.min(self.offset or 0, math.max(0, #self.messages - visibleRows))
        self.empty:SetShown(#self.messages == 0)
        local collapsed = settings.collapsed
        self.list:SetShown(not collapsed)
        self.collapseButton:SetText(collapsed and "+" or "-")
        self:UpdateResizeGrip()
        local stack = layoutRows(self, settings, visibleRows, collapsed)
        -- An opened collection ignores the filters, on a boss too.
        local view = context.inRaid and not context.collection and not self.sizing and bossView(self, visibleRows) or nil
        local rowMessages = view and view.spares or {}
        for index = 1, visibleRows do rowMessages[index] = self.messages[self.offset + index] end
        local bodyPeers = bodyPeersOf(rowMessages)
        for index, row in ipairs(self.rows) do
            local message = rowMessages[index]
            row.message = message
            if message then
                bindRow(self, row, index, message, settings, context, noSend, bodyPeers)
                if index > visibleRows then row:Hide() end
            else
                clearRow(self, row)
            end
        end
        self:UpdateUsageDots()
        if addon.ActionBar then addon.ActionBar.Update(self) end
        updateShown(self, settings, roleAllowed)
        local bossShown = view and panelShown(self, #view.rows, roleAllowed)
        armBossView(self, settings, view, stack, collapsed, bossShown)
        self:ApplyOpacity()
        panelChanged()
    end
    -- What the panel does with a group's callouts, from its last redraw: in
    -- combat that is still what it shows. `reasons` says why each callout is
    -- left out and `group` why all are, as Filters.matches puts it; `hidden`
    -- why the panel itself can't be seen.
    function window:GroupReport(groupID)
        local context, groups = self.context or self:OverrideContext(), calloutGroups(self.db)
        local onBoss = self.bossView ~= nil and self.bossHeader:GetAttribute("applied") == true
        if onBoss then context = setmetatable({ raidBoss = true }, { __index = context }) end
        local drawn = {}
        for _, message in ipairs(self.messages or {}) do
            if not (onBoss and hidesOnBoss(message)) then drawn[message.id] = true end
        end
        local report = { shown = 0, total = 0, off = 0, reasons = {}, picked = context.picked, collection = context.collection,
            contentType = context.contentType, waiting = self.pendingRender == true }
        local _, groupReason = Core.Filters.matches({ scope = { kind = "global", group = groupID }, filters = {} }, context, groups)
        report.group = groupReason
        for id, message in pairs(self.store.messages) do
            if message.kind ~= "separator" and message.scope.kind == "global" and message.scope.group == groupID then
                report.total = report.total + 1
                if message.enabled == false then report.off = report.off + 1 end
                if drawn[id] then
                    report.shown = report.shown + 1
                else
                    local _, reason = Core.Filters.matches(message, context, groups)
                    report.reasons[id] = reason or "waiting"
                end
            end
        end
        if not self:IsShown() then report.hidden = self.hiddenReason or "no callouts match"
        elseif not self.wrapper:IsShown() then report.hidden = "combat"
        elseif layoutSettings(self).collapsed then report.hidden = "collapsed" end
        return report
    end
end

local function createWindow()
    -- Invisible full-screen parent; only the combat-hiding state driver
    -- shows/hides it. Same scale as UIParent, so positions are unaffected.
    local wrapper = CreateFrame("Frame", addonName .. "WindowParent", UIParent)
    wrapper:SetAllPoints(UIParent)
    local window = CreateFrame("Frame", addonName .. "Window", wrapper, "BackdropTemplate")
    window.wrapper = wrapper
    window:SetSize(330, 80)
    window:SetFrameStrata("MEDIUM")
    window:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    window:SetBackdropColor(0, 0, 0, 0.88)
    window:SetMovable(true)
    window:SetClampedToScreen(true)
    window:EnableMouseWheel(true)
    window.cooldownSeconds, window.intervalSeconds = DEFAULT_COOLDOWN, DEFAULT_INTERVAL
    window.cooldownExpiries = {}
    window.cooldownExpiriesByMessage = {}
    window.activeFlashes = {}
    -- Keep the preview outside the protected window hierarchy for combat.
    local preview = CreateFrame("Frame", nil, UIParent)
    preview:SetFrameStrata("HIGH")
    preview:EnableMouse(false)
    preview.fill = preview:CreateTexture(nil, "BACKGROUND")
    preview.fill:SetAllPoints()
    preview.edges, preview.lines = {}, {}
    for index = 1, 4 do preview.edges[index] = preview:CreateTexture(nil, "OVERLAY") end
    preview.label = preview:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    preview.label:SetJustifyH("RIGHT")
    preview.label:SetWordWrap(false)
    preview:Hide()
    window.rowsPreview = preview
    function window:HideRowsPreview() preview:Hide() end
    function window:ShowRowsPreview(rows)
        local settings = layoutSettings(self)
        rows = math.max(1, math.min(MAX_ROWS, math.floor(tonumber(rows) or 1)))
        local rowHeight = settings.buttonHeight + settings.spacing
        local height = math.max(MIN_PANEL_HEIGHT, heightForRows(rows, rowHeight, settings.buttonHeight, 0))
        local color = settings.fontColor
        local pixel = 1 / self:GetEffectiveScale()
        preview:SetScale(self:GetEffectiveScale() / UIParent:GetEffectiveScale())
        preview:ClearAllPoints()
        local edge = settings.growUp and "BOTTOM" or "TOP"
        preview:SetPoint(edge .. "LEFT", self, edge .. "LEFT")
        preview:SetPoint(edge .. "RIGHT", self, edge .. "RIGHT")
        preview:SetHeight(height)
        preview.fill:SetColorTexture(color[1], color[2], color[3], 0.12)
        for index, texture in ipairs(preview.edges) do
            texture:ClearAllPoints()
            texture:SetColorTexture(color[1], color[2], color[3], 0.9)
            if index <= 2 then
                local side = index == 1 and "TOP" or "BOTTOM"
                texture:SetPoint(side .. "LEFT"); texture:SetPoint(side .. "RIGHT"); texture:SetHeight(pixel)
            else
                local side = index == 3 and "LEFT" or "RIGHT"
                texture:SetPoint("TOP" .. side); texture:SetPoint("BOTTOM" .. side); texture:SetWidth(pixel)
            end
        end
        for index = 1, math.max(#preview.lines, rows - 1) do
            local line = preview.lines[index]
            if not line then line = preview:CreateTexture(nil, "ARTWORK"); preview.lines[index] = line end
            line:ClearAllPoints()
            if index < rows then
                local offset = LIST_TOP + index * rowHeight - settings.spacing / 2
                local anchor = settings.growUp and "BOTTOM" or "TOP"
                local y = settings.growUp and offset or -offset
                line:SetPoint(anchor .. "LEFT", preview, anchor .. "LEFT", pixel, y)
                line:SetPoint(anchor .. "RIGHT", preview, anchor .. "RIGHT", -pixel, y)
                line:SetHeight(pixel)
                line:SetColorTexture(color[1], color[2], color[3], 0.25)
                line:Show()
            else line:Hide() end
        end
        preview.label:ClearAllPoints()
        local labelEdge = settings.growUp and "TOP" or "BOTTOM"
        preview.label:SetPoint(labelEdge .. "LEFT", preview, labelEdge .. "LEFT", 4, settings.growUp and -3 or 3)
        preview.label:SetPoint(labelEdge .. "RIGHT", preview, labelEdge .. "RIGHT", -4, settings.growUp and -3 or 3)
        preview.label:SetTextColor(color[1], color[2], color[3], 1)
        preview.label:SetText(("Up to %d callout%s"):format(rows, rows == 1 and "" or "s"))
        preview:Show()
    end
    buildHoverIcon(window)
    window.cooldownHeader = CreateFrame("Frame", addonName .. "CooldownHeader", UIParent, "SecureHandlerBaseTemplate")
    local intervalToken = CreateFrame("Frame", nil, UIParent, "SecureFrameTemplate")
    intervalToken:SetAlpha(0)
    intervalToken:EnableMouse(false)
    intervalToken:Hide()
    window.intervalToken = intervalToken
    installLayoutMethods(window)
    local handle = buildTitleBar(window)
    buildResizeGrip(window)
    buildList(window, handle, intervalToken)
    wireSecureClicks(window)
    local stopDrag = buildDragController(window, handle)
    installCooldownMethods(window, stopDrag)
    installScopeMethods(window)
    installDisplayMethods(window, stopDrag)
    installRender(window)
    -- "Hide in combat" hides the parent without a redraw.
    wrapper:HookScript("OnShow", panelChanged)
    wrapper:HookScript("OnHide", panelChanged)
    return window
end

-- Layout management, used by the editor's settings page.
local function createLayoutAPI(window)
    local function refreshEditor()
        if addon.Editor and addon.Editor.mode == "settings" then addon.Editor:refreshSettings() end
    end
    function window:SortedLayouts()
        local values = {}; for _, layout in pairs(self.db.layouts) do values[#values + 1] = layout end
        table.sort(values, function(a, b) return a.name:lower() < b.name:lower() end)
        return values
    end
    function window:SelectLayout(id)
        if InCombatLockdown() then self.pendingLayoutSelection = id; self.combatNote:Show(); return false end
        if not self.db.layouts[id] then return false end
        local spec = currentSpecID()
        if self.profile.perSpec and spec then self.profile.specLayouts[spec] = id else self.profile.baseLayoutID = id end
        self.layout = self.db.layouts[id]
        local settings = layoutSettings(self)
        self:SetLocked(settings.locked ~= false)
        placeFromSettings(self, settings)
        self:ApplyCombatHiding()
        self:ApplyLayout()
        self:Render()
        addon.Alerts.SettingsChanged()
        refreshEditor()
        return true
    end
    -- A new layout starts from defaults, or copies the active one.
    function window:NewLayout(name, copyCurrent)
        local newID = function() return addon.NewID("layout") end
        local layout = copyCurrent and Core.Layouts.copy(self.db, self.layout.id, name, newID)
            or Core.Layouts.create(self.db, name, newID)
        return self:SelectLayout(layout.id)
    end
    function window:RenameLayout(name)
        if name and name ~= "" then self.layout.name = name; refreshEditor() end
    end
    -- Users of the deleted layout move to this character's base layout (or
    -- any other one).
    function window:DeleteLayout()
        local fallback = self.profile.baseLayoutID
        if fallback == self.layout.id then
            for id in pairs(self.db.layouts) do if id ~= self.layout.id then fallback = id; break end end
        end
        if fallback and fallback ~= self.layout.id and Core.Layouts.delete(self.db, self.layout.id, fallback) then
            return self:SelectLayout(fallback)
        end
        return false
    end
    function window:SetPerSpec(enabled)
        self.profile.perSpec = not addon.IsForever and enabled and true or false
        -- The first time this is turned on, every spec starts on the current
        -- layout (older versions could leave stale per-spec choices behind),
        -- so nothing changes until a spec is given another layout. Later,
        -- turning it back on restores the choices made here; a spec without
        -- one still starts on the current layout.
        if self.profile.perSpec and GetNumSpecializations and GetSpecializationInfo then
            local first = not self.profile.specLayoutsChosen
            self.profile.specLayoutsChosen = true
            for index = 1, GetNumSpecializations() do
                local specID = GetSpecializationInfo(index)
                if specID and (first or not self.db.layouts[self.profile.specLayouts[specID]]) then
                    self.profile.specLayouts[specID] = self.layout.id
                end
            end
        end
        local spec = currentSpecID()
        local id = (self.profile.perSpec and spec and self.profile.specLayouts[spec]) or self.profile.baseLayoutID
        self:SelectLayout(self.db.layouts[id] and id or self.layout.id)
    end
    function window:CurrentSpecName()
        local spec = GetSpecialization and GetSpecialization()
        return spec and GetSpecializationInfo and select(2, GetSpecializationInfo(spec)) or nil
    end
end

-- The game's AddOns options page points to the editor, which holds every
-- setting. It also turns the minimap button on and off, as people look here
-- for that first.
local function createOptionsPage()
    local panel = CreateFrame("Frame", addonName .. "OptionsPage", UIParent)
    panel.name = "Bosun"
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalHuge")
    title:SetPoint("TOPLEFT", 20, -20)
    title:SetText("Bosun")
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(addonName, "Version")
    local subtitle = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    subtitle:SetText("One-click group callouts." .. (version and ("  |cff808080v" .. version .. "|r") or ""))
    local function openAt(settingsPage)
        if SettingsPanel and SettingsPanel:IsShown() then HideUIPanel(SettingsPanel) end
        if settingsPage then addon.OpenSettings() else addon.OpenEditor() end
    end
    local editButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    editButton:SetSize(180, 28)
    editButton:SetPoint("TOPLEFT", subtitle, "BOTTOMLEFT", 0, -20)
    editButton:SetText("Edit callouts")
    editButton:SetScript("OnClick", function() openAt(false) end)
    local settingsButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    settingsButton:SetSize(180, 28)
    settingsButton:SetPoint("LEFT", editButton, "RIGHT", 10, 0)
    settingsButton:SetText("Settings")
    settingsButton:SetScript("OnClick", function() openAt(true) end)
    local minimapButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    minimapButton:SetSize(180, 28)
    minimapButton:SetPoint("LEFT", settingsButton, "RIGHT", 10, 0)
    minimapButton:SetScript("OnClick", function() addon.Launcher.SetHidden(not addon.Launcher.Settings().hide) end)
    panel.minimapButton = minimapButton
    -- Launcher.SetHidden calls this, whichever way the setting was changed.
    function addon.RefreshOptionsPage()
        minimapButton:SetText(addon.Launcher.Settings().hide and "Show minimap button" or "Hide minimap button")
    end
    addon.RefreshOptionsPage()
    local help = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    help:SetPoint("TOPLEFT", editButton, "BOTTOMLEFT", 0, -24)
    help:SetWidth(560)
    help:SetJustifyH("LEFT")
    help:SetSpacing(4)
    help:SetText("All options, including layouts, live in the Bosun window.\n\n"
        .. "|cffffd100/bosun|r or |cffffd100/bo|r   open the callout editor\n"
        .. "|cffffd100/bosun cmd|r   list all commands\n"
        .. "|cffffd100/bosun settings|r   open its settings page\n"
        .. "|cffffd100/bosun test|r   preview the panel as another spec, group or instance\n"
        .. "|cffffd100Ctrl+right-click|r a callout to edit it")
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
        Settings.RegisterAddOnCategory(category)
    end
end

local function initialize()
    local db, err = Core.Schema.migrate(BosunDB)
    if not db then addon.Print(err); return end
    BosunDB = db
    if addon.IsForever and addon.ForeverCatalog then addon.ForeverCatalog.build() end
    if addon.CapDebugLog then addon.CapDebugLog() end
    local name, realm
    if addon.IsForever then
        name = addon.FullPlayerName("player")
        realm = addon.RealmName()
    elseif UnitFullName then
        name, realm = UnitFullName("player")
    end
    if addon.IsSecret(name) then name = nil end
    if addon.IsSecret(realm) then realm = nil end
    local characterKey
    if addon.IsForever then
        characterKey = Core.Layouts.characterKey(name or "Unknown", realm or "Unknown")
    else
        characterKey = Core.Layouts.characterKey(name or "Unknown", realm or (GetRealmName and GetRealmName()) or "Unknown")
    end
    local profile = Core.Layouts.ensure(db, characterKey, function() return addon.NewID("layout") end, name or "Bosun")
    if addon.IsForever then profile.perSpec = false end
    -- Account-wide options (layouts hold the per-window look and visibility).
    db.settings = db.settings or {}
    local options = db.settings
    options.cooldown = math.max(1, math.min(120, tonumber(options.cooldown) or DEFAULT_COOLDOWN))
    options.interval = math.max(0, math.min(30, tonumber(options.interval) or DEFAULT_INTERVAL))
    -- The spec role is always used when the group has assigned none; this
    -- was once an option.
    options.roleFromSpec = nil
    addon.settings = options
    -- Build the instance catalog from the Encounter Journal and M+ season. A
    -- failure here must not stop the window from loading.
    local catalogBuilt = false
    if addon.JournalCatalog then
        local ok, buildErr = pcall(addon.JournalCatalog.build)
        catalogBuilt = ok
        if not ok and addon.debug then addon.Print("instance catalog: " .. tostring(buildErr)) end
    end
    -- Seed upgrades recognise records by their original catalog IDs, so they
    -- run before scopes are moved onto real instance IDs.
    addon.Seed.apply(db, function() return addon.NewID("seed") end, addon.Catalog)
    if catalogBuilt then addon.JournalCatalog.migrateScopes(db.messages) end
    local layout = Core.Layouts.active(db, characterKey, currentSpecID())
    local window = createWindow()
    window.store = Core.MessageStore.new(db.messages, function() return addon.NewID("message") end)
    window.character, window.layout = profile, layout
    window.db, window.characterKey, window.profile = db, characterKey, profile
    window.manualShown = false; window.offset = 0
    window.wasInInstance = IsInInstance() and true or false
    local settings = positionSettings(window)
    window:SetLocked(settings.locked ~= false)
    window:SetCooldowns(addon.settings.cooldown, addon.settings.interval)
    window:ApplyCombatHiding()
    local legacyCenter = settings.x ~= nil and not settings.topAnchored
    if legacyCenter then
        -- Saved before top anchoring: show it where it was (by its old center)
        -- at its real height, then record that top edge.
        window:ClearAllPoints()
        window:SetPoint("CENTER", UIParent, "CENTER", tonumber(settings.x) or 0, tonumber(settings.y) or 0)
    else
        clampAndPlace(window, settings.x, settings.y)
    end
    addon.window = window
    createLayoutAPI(window)
    createOptionsPage()
    window:ResetUsageForContext(false)
    if legacyCenter then
        window.convertingPosition = true
        window:Render()
        window.convertingPosition = nil
        placeFromScreen(window)
    end
    window:Render()
    addon.Alerts.SettingsChanged()
    addon.Launcher.Create()
end

-- Fonts for the callout buttons: the game's own, plus any registered with
-- LibSharedMedia (ElvUI and the SharedMedia addons register theirs). The
-- first entry, no path, draws with the game's current STANDARD_TEXT_FONT.
local BUILTIN_FONTS = {
    { path = nil },
    { name = "Arial Narrow", path = "Fonts\\ARIALN.TTF" },
    { name = "Skurri", path = "Fonts\\SKURRI.TTF" },
    { name = "Morpheus", path = "Fonts\\MORPHEUS.TTF" },
}
local STOCK_FONT_NAMES = { ["fonts\\frizqt__.ttf"] = "Friz Quadrata" }

local function samePath(path)
    return (tostring(path):lower():gsub("/", "\\"))
end

-- The name of the font the game currently uses as its default. UI packs such
-- as ElvUI replace STANDARD_TEXT_FONT, so it is looked up each time: a stock
-- game font, one of the built-in choices, a LibSharedMedia font, or else the
-- file name.
function addon.DefaultFontName()
    local path = STANDARD_TEXT_FONT
    if type(path) ~= "string" or path == "" then return "Friz Quadrata" end
    local wanted = samePath(path)
    if STOCK_FONT_NAMES[wanted] then return STOCK_FONT_NAMES[wanted] end
    for _, font in ipairs(BUILTIN_FONTS) do
        if font.path and samePath(font.path) == wanted then return font.name end
    end
    local media = LibStub and LibStub("LibSharedMedia-3.0", true)
    if media then
        for _, name in ipairs(media:List("font") or {}) do
            local fontPath = media:Fetch("font", name, true)
            if fontPath and samePath(fontPath) == wanted then return name end
        end
    end
    return path:match("([^\\/]+)$") or path
end

function addon.DefaultFontLabel()
    return "Game default (" .. addon.DefaultFontName() .. ")"
end

-- The display name for a stored font path (as listed in the font menus);
-- paths are compared without regard to case. A font no longer offered (e.g.
-- a removed media addon) shows its file name.
function addon.FontName(path)
    if not path then return addon.DefaultFontLabel() end
    local wanted = tostring(path):lower()
    for _, font in ipairs(addon.FontChoices()) do
        if font.path and font.path:lower() == wanted then return font.name end
    end
    return tostring(path):match("([^\\/]+)$") or tostring(path)
end

function addon.FontChoices()
    local choices, seen = {}, {}
    for _, font in ipairs(BUILTIN_FONTS) do
        if font.path then
            choices[#choices + 1] = font
            seen[font.path:lower()] = true
        else
            choices[#choices + 1] = { name = addon.DefaultFontLabel(), path = nil }
        end
    end
    local media = LibStub and LibStub("LibSharedMedia-3.0", true)
    if media then
        local shared = {}
        for _, name in ipairs(media:List("font")) do
            local path = media:Fetch("font", name, true)
            if path and not seen[path:lower()] then
                seen[path:lower()] = true
                shared[#shared + 1] = { name = name, path = path }
            end
        end
        table.sort(shared, function(a, b) return a.name:lower() < b.name:lower() end)
        for _, font in ipairs(shared) do choices[#choices + 1] = font end
    end
    return choices
end


-- For Debug.lua and Slash.lua (addon.PlayerContext is set above).
addon.SendContext = sendContext
function addon.ResetWindowPosition(window) clampAndPlace(window, 0, 0) end

local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:RegisterEvent("PLAYER_REGEN_DISABLED")
addon.RegisterEventSafe(events, "SPELL_DATA_LOAD_RESULT")
events:RegisterEvent("PLAYER_ENTERING_WORLD")
events:RegisterEvent("ZONE_CHANGED_NEW_AREA")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
addon.RegisterEventSafe(events, "PLAYER_ROLES_ASSIGNED")
addon.RegisterEventSafe(events, "PLAYER_SPECIALIZATION_CHANGED")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_START")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_COMPLETED")
addon.RegisterEventSafe(events, "CHALLENGE_MODE_RESET")
if not addon.IsForever then
    for _, event in ipairs({ "ENCOUNTER_START", "ENCOUNTER_END", "ENCOUNTER_STATE_CHANGED" }) do addon.RegisterEventSafe(events, event) end
end
addon.RegisterEventSafe(events, "TRAIT_CONFIG_UPDATED")
addon.RegisterEventSafe(events, "ACTIVE_COMBAT_CONFIG_CHANGED")
events:SetScript("OnEvent", function(_, event, ...)
    if event == "CHALLENGE_MODE_START" then challengeEnded = false
    elseif event == "CHALLENGE_MODE_COMPLETED" or event == "CHALLENGE_MODE_RESET" then challengeEnded = true end
    if event == "PLAYER_LOGIN" then initialize(); return end
    local window = addon.window
    if not window then return end
    if event == "SPELL_DATA_LOAD_RESULT" then
        -- Fires for every spell the client loads; only ours need a redraw.
        local spellID = ...
        if requestedSpells[spellID] ~= true then return end
        requestedSpells[spellID] = "loaded"
        window:RequestRender()
        if addon.Editor and addon.Editor.frame and addon.Editor.frame:IsShown() then
            addon.Editor:renderList()
            if addon.Editor.form then addon.Editor:validate() end
        end
        return
    end
    -- Entering an instance closes an open collection (one opened inside
    -- stays) and brings back a panel hidden by hand.
    if event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        local inInstance = IsInInstance() and true or false
        if inInstance and not window.wasInInstance then window:EndHandHide(); window:CloseCollection() end
        window.wasInInstance = inInstance
    end
    if event == "PLAYER_REGEN_DISABLED" then
        -- Combat is starting; lockdown may not be active yet during this event.
        -- A resize or drag in progress ends now, while the window can still
        -- be placed; otherwise it would follow the cursor all fight.
        if not InCombatLockdown() then
            if window.sizing then window.resizeGrip:GetScript("OnMouseUp")() end
            if window.dragging then window:GetScript("OnDragStop")() end
            -- A redraw queued for next frame would land in lockdown: do it now.
            if window.renderQueued then window:Render() end
        end
        window:ApplyOpacity(true)
        if window:IsTestOverride() then addon.Print("Test mode is on: callouts won't send until you leave it (after combat).") end
        return
    end
    if event == "PLAYER_REGEN_ENABLED" then
        if window.pendingCombatHiding then window:ApplyCombatHiding() end
        if window.pendingStopDrag then window:GetScript("OnDragStop")() end
        if window.pendingStopSizing then window.resizeGrip:GetScript("OnMouseUp")() end
        if window.pendingPosition then clampAndPlace(window, window.pendingPosition.x, window.pendingPosition.y); window.pendingPosition = nil end
        if window.pendingCooldownConfig then
            local config = window.pendingCooldownConfig
            window.pendingCooldownConfig = nil
            window:SetCooldowns(config.cooldown, config.interval)
        end
        if window.pendingCooldownRecovery and window:RecoverCooldowns() then window:ScheduleCooldownRecovery() end
        if window.pendingOverrideSet then
            local override = window.pendingOverride
            window.pendingOverride, window.pendingOverrideSet = nil, nil
            window:SetOverride(override)
            if addon.TestMode then addon.TestMode.pending = false; addon.TestMode:refresh() end
        end
        if window.pendingLayoutSelection then local id = window.pendingLayoutSelection; window.pendingLayoutSelection = nil; window:SelectLayout(id) end
        if window.pendingRender then window.pendingRender = nil; window:Render() end
        if window.pendingLayout then window:Render() end
        if window.pendingCollapsed ~= nil then window:SetCollapsed(window.pendingCollapsed) end
        if window.pendingShown ~= nil then
            local shown = window.pendingShown
            window.pendingShown = nil
            window:ApplyManualShown(shown, window.pendingToggled)
        end
        window.combatNote:Hide()
    end
    if event == "CHALLENGE_MODE_START" then window:ResetUsageForContext(true)
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then window:ResetUsageForContext(false) end
    -- The spec can be unknown at login: pick the layout again once it is.
    -- Party members' specs come from GroupInfo's inspections.
    if event == "PLAYER_SPECIALIZATION_CHANGED" and (...) ~= nil and (...) ~= "player" then return end
    if (event == "PLAYER_SPECIALIZATION_CHANGED" or event == "PLAYER_ENTERING_WORLD") and not InCombatLockdown() then
        local layout = Core.Layouts.active(window.db, window.characterKey, currentSpecID())
        if layout and layout.id ~= window.layout.id then
            window:SelectLayout(layout.id)
        elseif addon.Editor and addon.Editor.mode == "settings" then
            addon.Editor:refreshSettings()
        end
    end
    window:RequestRender()
end)

-- The starter callouts only show in dungeons and raids, so a new player may
-- see no panel at all. Say so at each login, once the other addons' messages
-- are out of the way, until the callouts have been changed.
do
    local welcome = CreateFrame("Frame")
    welcome:RegisterEvent("PLAYER_ENTERING_WORLD")
    welcome:SetScript("OnEvent", function(_, _, isInitialLogin)
        if not isInitialLogin then return end
        C_Timer.After(6, function()
            if addon.Seed.untouched(BosunDB) then
                addon.Print("is ready. Your callouts appear in dungeons and raids. Type /bosun to add your own.")
            end
        end)
    end)
end
