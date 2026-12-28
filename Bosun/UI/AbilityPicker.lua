local addonName, addon = ...
local Picker = {}
addon.AbilityPicker = Picker

local secret = addon.IsSecret
local function call(fn, ...)
    if type(fn) ~= "function" then return false end
    return pcall(fn, ...)
end

local function number(value)
    if secret(value) or type(value) ~= "number" then return nil end
    return value
end

local function text(value)
    if secret(value) or type(value) ~= "string" then return nil end
    return value
end

local function description(value)
    value = text(value) or ""
    value = value:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    value = value:gsub("|H.-|h(.-)|h", "%1"):gsub("[\r\n].*", "")
    return value
end

-- The journal's own number for a boss's "Overview": advice per role, no spells.
local OVERVIEW = 3

local function sectionTree(root)
    local rows, visited = {}, {}
    local function walk(id, depth)
        while id and id > 0 and not visited[id] do
            visited[id] = true
            local ok, info = call(C_EncounterJournal and C_EncounterJournal.GetSectionInfo, id)
            if not ok or secret(info) or type(info) ~= "table" then break end
            local sibling = number(info.siblingSectionID)
            local filtered = info.filteredByDifficulty
            if not secret(filtered) and filtered ~= true and number(info.headerType) ~= OVERVIEW then
                local spellID = number(info.spellID)
                if spellID and spellID <= 0 then spellID = nil end
                local icon = info.abilityIcon
                if secret(icon) or (type(icon) ~= "string" and type(icon) ~= "number") then icon = nil end
                if not icon and spellID then
                    local got, texture = call(C_Spell and C_Spell.GetSpellTexture, spellID)
                    if got and not secret(texture) and (type(texture) == "number" or type(texture) == "string") then icon = texture end
                end
                rows[#rows + 1] = { kind = spellID and "spell" or "header", spellID = spellID,
                    name = text(info.title) or "", icon = icon, description = spellID and description(info.description) or "", depth = depth }
                local position = #rows
                local child = number(info.firstChildSectionID)
                if depth < 4 and child then walk(child, depth + 1) end
                -- A heading is only worth a line when it leads to an ability.
                if not spellID and #rows == position then rows[position] = nil end
            end
            id = sibling
        end
    end
    walk(number(root), 1)
    return rows
end

-- The journal only covers bosses, so trash comes from our own list
-- (Data/TrashAbilities.lua). It is shown like one more boss, after the others.
local TRASH = "trash"

local function trashRows(instanceID)
    local rows = {}
    for _, enemy in ipairs(not addon.IsForever and addon.TrashAbilities and addon.TrashAbilities[instanceID] or {}) do
        local position = #rows + 1
        for index = 2, #enemy do
            local spellID = enemy[index]
            local ok, name = call(C_Spell and C_Spell.GetSpellName, spellID)
            name = ok and text(name)
            -- A spell the game no longer knows is left out.
            if name and name ~= "" then
                local got, icon = call(C_Spell.GetSpellTexture, spellID)
                rows[#rows + 1] = { kind = "spell", spellID = spellID, name = name, enemy = enemy[1],
                    icon = got and number(icon) or nil, description = "", depth = 2 }
            end
        end
        if rows[position] then table.insert(rows, position, { kind = "header", name = enemy[1], description = "", depth = 1 }) end
    end
    return rows
end

function Picker:loadJournal()
    self.bosses = {}
    if addon.IsForever then return end
    local item = self.instanceID and addon.Catalog.get(self.instanceID)
    if not item or not number(item.journalID) then return end
    -- The journal keeps one selected instance and difficulty; put back what
    -- was selected (if anything) so the Dungeon Journal is not disturbed.
    local okInstance, previousInstance = call(EJ_GetCurrentInstance)
    previousInstance = okInstance and number(previousInstance)
    if not previousInstance and EncounterJournal then previousInstance = number(EncounterJournal.instanceID) end
    if previousInstance == 0 then previousInstance = nil end
    local okDifficulty, previousDifficulty = call(EJ_GetDifficulty)
    previousDifficulty = okDifficulty and number(previousDifficulty)
    call(EJ_SelectInstance, item.journalID)
    -- Mythic where the instance has it; older instances fall back to the
    -- difficulties they do have.
    local candidates = item.contentType == "raid" and { 16, 15, 14, 6, 5, 4, 3 } or { 23, 8, 2, 1 }
    local chosen = candidates[1]
    if type(EJ_IsValidInstanceDifficulty) == "function" then
        for _, id in ipairs(candidates) do
            local ok, valid = call(EJ_IsValidInstanceDifficulty, id)
            if ok and not secret(valid) and valid then chosen = id; break end
        end
    end
    call(EJ_SetDifficulty, chosen)
    pcall(function()
        local ok, bosses = call(addon.BossContext and addon.BossContext.journalBosses, item.journalID)
        if ok and not secret(bosses) and type(bosses) == "table" then
            for _, boss in ipairs(bosses) do
                local got, _, _, _, root = call(EJ_GetEncounterInfo, boss.journalID)
                self.bosses[#self.bosses + 1] = { name = boss.name, encounterID = boss.encounterID,
                    sections = got and sectionTree(root) or {} }
            end
        end
    end)
    if previousInstance then call(EJ_SelectInstance, previousInstance) end
    if previousDifficulty then call(EJ_SetDifficulty, previousDifficulty) end
end

function Picker:setInstance(id)
    self.instanceID = id
    self.dropdown:OverrideText(id and addon.Catalog.nameFor(id) or "Pick an instance")
    self:loadJournal()
    local trash = id and trashRows(id) or {}
    if #trash > 0 then self.bosses[#self.bosses + 1] = { name = "Trash", encounterID = TRASH, sections = trash } end
    self.expanded = {}
    local chosen = self.editor.form and self.editor.form.bosses or {}
    local limited = type(chosen) == "table" and next(chosen) ~= nil
    for index, boss in ipairs(self.bosses) do
        self.expanded[boss.encounterID] = limited and not not chosen[boss.encounterID] or (not limited and index == 1)
    end
    self:refresh()
end

function Picker:refresh()
    local query = text(self.search:GetText()) or ""
    query = strtrim(query):lower()
    local rows, seen = {}, {}
    if query == "" then
        if addon.IsForever then
            rows[1] = { kind = "status", name = "Search by name above." }
        elseif not self.instanceID then
            rows[1] = { kind = "status", name = "Pick an instance to see its abilities." }
        elseif #(self.bosses or {}) == 0 then
            rows[1] = { kind = "status", name = "No journal entries for this instance. Search by name above." }
        else
            for _, boss in ipairs(self.bosses or {}) do
                rows[#rows + 1] = { kind = "boss", name = boss.name, encounterID = boss.encounterID }
                if self.expanded[boss.encounterID] then
                    for _, row in ipairs(boss.sections) do rows[#rows + 1] = row end
                end
            end
        end
    elseif #query >= 2 then
        local function add(row)
            if #rows < 200 and row.spellID and not seen[row.spellID] then
                seen[row.spellID] = true
                rows[#rows + 1] = { kind = "spell", spellID = row.spellID, name = row.name, icon = row.icon, description = row.enemy, search = true }
            end
        end
        for _, boss in ipairs(self.bosses or {}) do
            for _, row in ipairs(boss.sections) do
                if row.spellID and (row.name:lower():find(query, 1, true) or row.enemy and row.enemy:lower():find(query, 1, true)) then add(row) end
            end
        end
        if addon.SpellIndex then
            for _, row in ipairs(addon.SpellIndex.searchSpells(query, 400)) do add(row) end
            if addon.SpellIndex.isBuilding() then
                rows[#rows + 1] = { kind = "status", name = ("Indexing spells… %d%%"):format(math.floor(addon.SpellIndex.progress() * 100)) }
            end
        end
    end
    self.rows = rows
    local provider = CreateDataProvider()
    for _, row in ipairs(rows) do provider:Insert(row) end
    if GameTooltip and GameTooltip.GetOwner and self.frame then
        local ok, owner = call(GameTooltip.GetOwner, GameTooltip)
        if ok and owner and owner.data then call(GameTooltip.Hide, GameTooltip) end
    end
    self.scrollBox:SetDataProvider(provider, ScrollBoxConstants and ScrollBoxConstants.RetainScrollPosition)
end

local INDENT, ICON_ROOM = 14, 28

-- Names take one short line; abilities have an icon and maybe a second line.
local function rowHeight(_, data)
    if not data.spellID then return 22 end
    return (data.description or "") ~= "" and 34 or 28
end

local function initializeRow(row, data)
    if not row.labelText then
        row.icon = row:CreateTexture(nil, "ARTWORK")
        row.icon:SetSize(24, 24)
        row.labelText = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.labelText:SetJustifyH("LEFT")
        row.labelText:SetWordWrap(false)
        row.detailText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.detailText:SetJustifyH("LEFT")
        row.detailText:SetWordWrap(false)
        row.idText = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        row.idText:SetPoint("RIGHT", -4, 0)
        row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        row:SetScript("OnClick", function(self)
            local item = self.data
            if item.kind == "boss" then
                Picker.expanded[item.encounterID] = not Picker.expanded[item.encounterID]
                Picker:refresh()
            elseif item.spellID then
                local inserted = Picker.editor:insertSpell(Picker.editor.lastSpellBox or Picker.editor.messageBox.EditBox, item.spellID)
                if not inserted then
                    -- The label is full: keep the picker open and say why.
                    Picker.notice:SetText("The label has no room for this link. Click in the message to insert it there.")
                    return
                end
                Picker.notice:SetText("")
                local ok, shifted = call(IsShiftKeyDown)
                if not ok or secret(shifted) or not shifted then Picker.frame:Hide() end
            end
        end)
        row:SetScript("OnEnter", function(self)
            if not self.data.spellID or not GameTooltip then return end
            call(GameTooltip.SetOwner, GameTooltip, self, "ANCHOR_RIGHT")
            call(GameTooltip.SetSpellByID, GameTooltip, self.data.spellID)
            call(GameTooltip.Show, GameTooltip)
        end)
        row:SetScript("OnLeave", function() if GameTooltip then call(GameTooltip.Hide, GameTooltip) end end)
    end
    row.data = data
    -- Only abilities leave room for an icon, so a name sits left of what is
    -- listed under it.
    local left = 4 + (data.depth or 0) * INDENT
    local textLeft = left + (data.spellID and ICON_ROOM or 0)
    row.icon:ClearAllPoints()
    row.icon:SetPoint("LEFT", left, 0)
    row.icon:SetTexture(data.icon)
    row.icon:SetShown(data.icon ~= nil)
    -- One line rows are centred; with a description the name sits above it.
    local described = (data.description or "") ~= ""
    row.labelText:ClearAllPoints()
    if described then
        row.labelText:SetPoint("TOPLEFT", textLeft, -4)
        row.labelText:SetPoint("TOPRIGHT", data.search and -85 or -4, -4)
    else
        row.labelText:SetPoint("LEFT", textLeft, 0)
        row.labelText:SetPoint("RIGHT", data.search and -85 or -4, 0)
    end
    row.labelText:SetText(data.kind == "boss" and ((Picker.expanded[data.encounterID] and "- " or "+ ") .. data.name) or data.name)
    row.detailText:ClearAllPoints()
    row.detailText:SetPoint("TOPLEFT", row.labelText, "BOTTOMLEFT", 0, -2)
    row.detailText:SetPoint("TOPRIGHT", row.labelText, "BOTTOMRIGHT", 0, -2)
    row.detailText:SetText(data.description or "")
    row.detailText:SetShown(described)
    row.idText:SetText(data.search and ("ID " .. data.spellID) or "")
    -- Only rows that do something light up under the cursor.
    local highlight = row.GetHighlightTexture and row:GetHighlightTexture()
    if highlight then highlight:SetAlpha((data.spellID or data.kind == "boss") and 1 or 0) end
end

local function build()
    if Picker.frame then return Picker.frame end
    local frame = CreateFrame("Frame", addonName .. "AbilityPicker", UIParent, "BackdropTemplate")
    frame:SetSize(400, 470)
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
    title:SetText("Insert ability")
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)
    Picker.search = CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
    Picker.search:SetPoint("TOPLEFT", 18, -36)
    Picker.search:SetSize(354, 22)
    if Picker.search.Instructions then Picker.search.Instructions:SetText("Search all spells…") end
    -- Searching walks the whole spell index, so wait for a pause in typing.
    Picker.search:HookScript("OnTextChanged", function()
        if Picker.clearing then return end
        Picker.searchToken = (Picker.searchToken or 0) + 1
        local token = Picker.searchToken
        C_Timer.After(0.15, function() if Picker.searchToken == token then Picker:refresh() end end)
    end)
    Picker.dropdown = CreateFrame("DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
    Picker.dropdown:SetWidth(354)
    Picker.dropdown:SetPoint("TOPLEFT", 18, -64)
    Picker.dropdown:SetupMenu(addon.CappedMenu(function(_, root)
        Picker.editor:addInstanceMenu(root, function(id) return Picker.instanceID == id end,
            function(id) Picker:setInstance(id) end, {}, false)
    end))
    if addon.IsForever then Picker.dropdown:Hide() end
    Picker.notice = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    Picker.notice:SetPoint("BOTTOMLEFT", 16, 12)
    Picker.notice:SetPoint("BOTTOMRIGHT", -16, 12)
    Picker.notice:SetJustifyH("LEFT")
    Picker.notice:SetTextColor(1, 0.7, 0.2)
    Picker.scrollBox = CreateFrame("Frame", nil, frame, "WowScrollBoxList")
    Picker.scrollBox:SetPoint("TOPLEFT", 16, addon.IsForever and -64 or -100)
    Picker.scrollBox:SetPoint("BOTTOMRIGHT", -28, 30)
    local bar = CreateFrame("EventFrame", nil, frame, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", Picker.scrollBox, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", Picker.scrollBox, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementInitializer("Button", initializeRow)
    view:SetElementExtentCalculator(rowHeight)
    ScrollUtil.InitScrollBoxListWithScrollBar(Picker.scrollBox, bar, view)
    frame:Hide()
    return frame
end

function addon.OpenAbilityPicker(editor, anchor)
    Picker.editor = editor -- the menu reads it while it is built
    local frame = build()
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 12, 0)
    Picker.notice:SetText("")
    Picker.clearing = true
    Picker.search:SetText("")
    Picker.clearing = nil
    local form = editor.form or {}
    local instanceID = form.scopeKind == "instance" and form.instanceID or nil
    if form.scopeKind ~= "instance" then
        local ok, _, instanceType, _, _, _, _, _, currentID = call(GetInstanceInfo)
        if ok and text(instanceType) and instanceType ~= "none" and number(currentID) then
            local item = addon.Catalog.get(addon.Catalog.instanceKey(currentID))
            instanceID = item and item.id
        end
    end
    Picker:setInstance(instanceID)
    frame:Show()
    frame:Raise()
    if addon.SpellIndex and addon.SpellIndex.isBuilding() and not Picker.indexListening then
        -- While indexing, refresh a search at most once a second (the status
        -- line shows progress), and fully once the index is done.
        Picker.indexListening = true
        local lastRefresh = 0
        addon.SpellIndex.build(function()
            local now = GetTime and GetTime() or 0
            if frame:IsShown() and now - lastRefresh >= 1 and strtrim(text(Picker.search:GetText()) or "") ~= "" then
                lastRefresh = now
                Picker:refresh()
            end
        end, function()
            Picker.indexListening = nil
            if frame:IsShown() then Picker:refresh() end
        end, "abilityPicker")
    end
end
