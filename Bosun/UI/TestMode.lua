local addonName, addon = ...
-- Test mode: pick a player class/spec/role, the other group members and an
-- instance, and the callout panel shows exactly what it would there. The
-- simulated state lives for the session only; callouts do not send while
-- test mode is on.
local TestMode = {}
addon.TestMode = TestMode

local FRAME_WIDTH, FRAME_HEIGHT = 440, 470
local LEFT = 20
-- The intro starts 34 px down; the "Me" caption sat at 76 px with three
-- intro lines. Lines past that grow the window instead of overlapping.
local INTRO_TOP, INTRO_GAP, INTRO_ROOM = 34, 6, 36
-- The result text starts this far below the "Me" caption; the bottom
-- buttons take BOTTOM_ROOM px, and the window grows to keep the text above them.
local STATUS_TOP, BOTTOM_ROOM = 270, 48
local MEMBER_SLOTS = 4

-- Places without a specific instance. Global callouts filter on these types.
local PLACES = addon.IsForever and {
    { value = "world", text = "Open world (no instance)", contentType = "world" },
    { value = "type:dungeon", text = "Any dungeon", contentType = "dungeon", inInstance = true },
    { value = "type:battleground", text = "Any battleground", contentType = "battleground", inInstance = true },
} or {
    { value = "world", text = "Open world (no instance)", contentType = "world" },
    { value = "type:dungeon", text = "Any dungeon", contentType = "dungeon", inInstance = true },
    { value = "type:raid", text = "Any raid", contentType = "raid", inInstance = true },
    { value = "type:delve", text = "Any delve", contentType = "delve", inInstance = true },
    { value = "type:scenario", text = "Any scenario", contentType = "scenario", inInstance = true },
    { value = "type:battleground", text = "Any battleground", contentType = "battleground", inInstance = true },
    { value = "type:arena", text = "Any arena", contentType = "arena", inInstance = true },
}
local PLACE_BY_VALUE = {}
for _, place in ipairs(PLACES) do PLACE_BY_VALUE[place.value] = place end

-- Which chat a callout goes to depends on the kind of group.
local GROUP_TYPES = {
    { value = "none", text = "Not in a group" },
    { value = "party", text = "My own party" },
    { value = "raid", text = "My own raid" },
    { value = "instance", text = "Group Finder group" },
}

local ROLES = {
    { value = "AUTO", text = "My spec's role" },
    { value = "TANK", text = "Tank" },
    { value = "HEALER", text = "Healer" },
    { value = "DAMAGER", text = "Damage" },
    { value = "NONE", text = "No role" },
}

-- Class and spec data ---------------------------------------------------------

local function classes()
    local result = {}
    for index = 1, GetNumClasses() do
        local name, file, classID = GetClassInfo(index)
        if name and classID then result[#result + 1] = { id = classID, name = name, file = file } end
    end
    table.sort(result, function(a, b) return a.name < b.name end)
    return result
end

local function classByID(classID)
    for _, class in ipairs(classes()) do
        if class.id == classID then return class end
    end
end

local function specs(classID)
    local result = {}
    if addon.IsForever or not GetSpecializationInfoForClassID then return result end
    local count = C_SpecializationInfo and C_SpecializationInfo.GetNumSpecializationsForClassID(classID) or 0
    for index = 1, count do
        local specID, name, _, _, role = GetSpecializationInfoForClassID(classID, index)
        if specID then result[#result + 1] = { id = specID, name = name, role = role } end
    end
    return result
end

local function specInfo(classID, specID)
    for _, spec in ipairs(specs(classID or 0)) do
        if spec.id == specID then return spec end
    end
end

local function colored(class, text)
    local color = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class.file]
    if color and color.WrapTextInColorCode then return color:WrapTextInColorCode(text) end
    return text
end

local function classSpecText(classID, specID, emptyText)
    local class = classID and classByID(classID)
    if not class then return emptyText end
    local spec = specInfo(classID, specID)
    return colored(class, addon.IsForever and class.name or (spec and (spec.name .. " " .. class.name) or (class.name .. " (any spec)")))
end

-- State ----------------------------------------------------------------------

-- Start from the player's real situation.
function TestMode:reset()
    local classID = select(3, UnitClass("player"))
    local specIndex = GetSpecialization and GetSpecialization()
    local specID = specIndex and GetSpecializationInfo and GetSpecializationInfo(specIndex) or nil
    local members = {}
    for index, member in ipairs(addon.GroupInfo and addon.GroupInfo.members() or {}) do
        if index > MEMBER_SLOTS then break end
        members[index] = { classID = member.classID, specID = member.specID, talents = true }
    end
    local real = addon.PlayerContext and addon.PlayerContext()
    local instance = "world"
    if IsInInstance() then
        instance = real and real.instanceID
        if not instance then
            local _, instanceType = IsInInstance()
            local types = { party = "type:dungeon", raid = "type:raid", scenario = "type:scenario", pvp = "type:battleground", arena = "type:arena" }
            instance = types[instanceType] or "world"
        end
    end
    self.state = {
        classID = classID, specID = specID, role = "AUTO",
        instance = instance, members = members,
        groupType = (IsInGroup(LE_PARTY_CATEGORY_INSTANCE) and "instance") or (IsInRaid() and "raid")
            or (IsInGroup() and "party") or "none",
        combat = false, mythicPlus = false,
    }
end

function TestMode:context()
    local state = self.state
    local role = state.role
    if role == "AUTO" then
        local spec = specInfo(state.classID, state.specID)
        if addon.IsForever then
            local assigned = UnitGroupRolesAssigned and UnitGroupRolesAssigned("player")
            role = not addon.IsSecret(assigned) and assigned or "NONE"
        else
            role = spec and spec.role or "NONE"
        end
    end
    local party = {}
    for index = 1, MEMBER_SLOTS do
        local member = state.members[index]
        -- Test mode assumes every talent is selected so class groups can be exercised.
        if member and member.classID then party[#party + 1] = { classID = member.classID, specID = member.specID, talents = true } end
    end
    local context = { classID = state.classID, specID = state.specID, role = role, talents = true, party = party,
        inGroup = state.groupType ~= "none", groupType = state.groupType, combat = state.combat,
        mythicPlus = not addon.IsForever and state.mythicPlus == true,
        groupContent = (state.groupType == "raid" and "raid") or (state.groupType ~= "none" and "dungeon") or nil }
    context.channel = addon.Core.Channel.decide({ inGroup = context.inGroup,
        instanceGroup = state.groupType == "instance", raid = state.groupType == "raid" })
    local place = PLACE_BY_VALUE[state.instance]
    if place then
        context.contentType, context.inInstance = place.contentType, place.inInstance == true
        context.placeName = place.value ~= "world" and place.text or nil
    else
        local item = addon.Catalog.get(state.instance)
        context.instanceID = state.instance
        context.contentType = item and item.contentType or "dungeon"
        context.inInstance = true
    end
    return context
end

function TestMode:apply()
    if addon.window then
        self.pending = not addon.window:SetOverride({ kind = "test", sends = false, context = self:context() })
    end
    self:refresh()
end

local function currentScopeOverride()
    local window = addon.window
    local override = window and window.override
    if window and window.pendingOverrideSet then override = window.pendingOverride end
    if not (override and override.kind == "scope" and override.where and override.where.scope) then return nil end
    return { kind = "scope", sends = true, where = { scope = override.where.scope, reveal = override.where.reveal } }
end

function TestMode:SetRestoreScope(scope, reveal)
    if scope == "auto" then
        self.restoreOverride = nil
        return
    end
    self.restoreOverride = { kind = "scope", sends = true, where = { scope = scope, reveal = reveal } }
end

-- UI -------------------------------------------------------------------------

local function makeCaption(parent, text)
    local caption = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    caption:SetText(text)
    return caption
end

local function makeCheck(parent, text, onClick)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    check.label:SetPoint("LEFT", check, "RIGHT", 1, 0)
    check.label:SetText(text)
    check:SetScript("OnClick", function(self) onClick(self:GetChecked() and true or false) end)
    return check
end

local function makeDropdown(parent, width, generator)
    local dropdown = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
    dropdown:SetWidth(width)
    dropdown:SetupMenu(addon.CappedMenu(generator))
    return dropdown
end

local function regenerate(dropdown)
    if dropdown.IsMenuOpen and dropdown:IsMenuOpen() then return end
    if dropdown.GenerateMenu then dropdown:GenerateMenu() end
end

-- Class submenus with a radio per spec (and optionally "any spec").
local function addClassSpecMenu(root, isSelected, choose, allowAnySpec)
    for _, class in ipairs(classes()) do
        if addon.IsForever then
            root:CreateRadio(colored(class, class.name), isSelected, choose, { classID = class.id })
        else
            local submenu = root:CreateButton(colored(class, class.name))
            if allowAnySpec then
                submenu:CreateRadio("Any spec (not inspected yet)", isSelected, choose, { classID = class.id })
                submenu:CreateDivider()
            end
            for _, spec in ipairs(specs(class.id)) do
                submenu:CreateRadio(spec.name, isSelected, choose, { classID = class.id, specID = spec.id })
            end
        end
    end
end

-- Grows the window by however much the intro wraps past three lines, and
-- further when the result text would reach the bottom buttons.
function TestMode:fitHeight()
    local frame, intro = self.frame, self.intro
    if not (frame and intro) then return end
    local introHeight = math.ceil(intro:GetStringHeight() or 0)
    local statusHeight = self.status and math.ceil(self.status:GetStringHeight() or 0) or 0
    local needed = INTRO_TOP + introHeight + INTRO_GAP + STATUS_TOP + statusHeight + BOTTOM_ROOM
    frame:SetHeight(math.max(FRAME_HEIGHT + math.max(0, introHeight - INTRO_ROOM), needed))
end

local function build()
    if TestMode.frame then return TestMode.frame end
    local frame = CreateFrame("Frame", addonName .. "TestMode", UIParent, "ButtonFrameTemplate")
    ButtonFrameTemplate_HidePortrait(frame)
    frame:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
    frame:SetPoint("CENTER", 300, 0)
    frame:SetFrameStrata("DIALOG")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetTitle("Bosun — Test mode")
    if frame.Inset then frame.Inset:Hide() end
    tinsert(UISpecialFrames, frame:GetName())
    TestMode.frame = frame

    local intro = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    intro:SetPoint("TOPLEFT", LEFT, -INTRO_TOP)
    intro:SetWidth(FRAME_WIDTH - 2 * LEFT)
    intro:SetJustifyH("LEFT")
    intro:SetSpacing(2)
    intro:SetText("The callout panel shows what it would in the situation below. Clicking a callout shows in your chat window what would be sent, and where; nothing is actually sent. Close this window to leave test mode.")
    TestMode.intro = intro

    -- Everything below hangs from the intro's bottom edge, so a longer wrap
    -- (bigger fonts, other locales) pushes it down instead of overlapping.
    -- Offsets are from where the "Me" caption sits.
    local top = CreateFrame("Frame", nil, frame)
    top:SetSize(1, 1)
    top:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", -LEFT, -INTRO_GAP)
    TestMode.layoutTop = top
    local function place(region, x, y) region:SetPoint("TOPLEFT", top, "TOPLEFT", x, y) end

    -- Me.
    local me = makeCaption(frame, "Me")
    place(me, LEFT, 0)
    TestMode.meDropdown = makeDropdown(frame, 220, function(_, root)
        local state = TestMode.state
        addClassSpecMenu(root,
            function(value) return state.classID == value.classID and state.specID == value.specID end,
            function(value) state.classID, state.specID = value.classID, value.specID; TestMode:apply() end,
            false)
    end)
    place(TestMode.meDropdown, LEFT, -18)
    TestMode.roleDropdown = makeDropdown(frame, 170, function(_, root)
        for _, role in ipairs(ROLES) do
            root:CreateRadio(role.text,
                function(value) return TestMode.state.role == value end,
                function(value) TestMode.state.role = value; TestMode:apply() end,
                role.value)
        end
    end)
    TestMode.roleDropdown:SetPoint("LEFT", TestMode.meDropdown, "RIGHT", 10, 0)

    -- Instance.
    local where = makeCaption(frame, "Where")
    place(where, LEFT, -56)
    TestMode.instanceDropdown = makeDropdown(frame, FRAME_WIDTH - 2 * LEFT, function(_, root)
        local function isSelected(value) return TestMode.state.instance == value end
        local function choose(value)
            TestMode.state.instance = value
            TestMode:apply()
        end
        for _, place in ipairs(PLACES) do root:CreateRadio(place.text, isSelected, choose, place.value) end
        root:CreateDivider()
        local editor = addon.Editor
        if editor and editor.addInstanceMenu then
            editor:addInstanceMenu(root, isSelected, choose, editor.instanceCounts and editor:instanceCounts())
        end
    end)
    place(TestMode.instanceDropdown, LEFT, -74)

    -- Group.
    local group = makeCaption(frame, "My group")
    place(group, LEFT, -112)
    TestMode.groupDropdown = makeDropdown(frame, 200, function(_, root)
        for _, groupType in ipairs(GROUP_TYPES) do
            root:CreateRadio(groupType.text,
                function(value) return TestMode.state.groupType == value end,
                function(value) TestMode.state.groupType = value; TestMode:apply() end,
                groupType.value)
        end
    end)
    TestMode.groupDropdown:SetPoint("LEFT", group, "RIGHT", 12, 0)
    TestMode.memberDropdowns = {}
    local memberWidth = (FRAME_WIDTH - 2 * LEFT - 10) / 2
    for slot = 1, MEMBER_SLOTS do
        local dropdown = makeDropdown(frame, memberWidth, function(_, root)
            local members = TestMode.state.members
            local function isSelected(value)
                local member = members[slot]
                if value.empty then return member == nil end
                return member ~= nil and member.classID == value.classID and member.specID == value.specID
            end
            local function choose(value)
                if value.empty then
                    members[slot] = nil
                else
                    members[slot] = { classID = value.classID, specID = value.specID }
                    if TestMode.state.groupType == "none" then TestMode.state.groupType = "party" end
                end
                TestMode:apply()
            end
            root:CreateRadio("Empty", isSelected, choose, { empty = true })
            root:CreateDivider()
            addClassSpecMenu(root, isSelected, choose, true)
        end)
        local column, row = (slot - 1) % 2, math.floor((slot - 1) / 2)
        place(dropdown, LEFT + column * (memberWidth + 10), -142 - row * 32)
        TestMode.memberDropdowns[slot] = dropdown
    end

    -- Combat.
    TestMode.combatCheck = makeCheck(frame, "In combat", function(value)
        TestMode.state.combat = value
        TestMode:apply()
    end)
    place(TestMode.combatCheck, LEFT - 4, -212)
    if not addon.IsForever then
        TestMode.mythicPlusCheck = makeCheck(frame, "In a Mythic+ key or raid boss fight", function(value)
            TestMode.state.mythicPlus = value
            TestMode:apply()
        end)
        place(TestMode.mythicPlusCheck, LEFT + 150, -212)
    end

    -- Result.
    local result = makeCaption(frame, "Result")
    place(result, LEFT, -250)
    TestMode.status = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    place(TestMode.status, LEFT, -STATUS_TOP)
    TestMode.status:SetWidth(FRAME_WIDTH - 2 * LEFT)
    TestMode.status:SetJustifyH("LEFT")
    TestMode.status:SetSpacing(3)

    local resetButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    resetButton:SetSize(170, 22)
    resetButton:SetPoint("BOTTOMLEFT", LEFT, 16)
    resetButton:SetText("Use where I really am")
    resetButton:SetScript("OnClick", function() TestMode:reset(); TestMode:apply() end)
    local exitButton = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    exitButton:SetSize(130, 22)
    exitButton:SetPoint("BOTTOMRIGHT", -LEFT, 16)
    exitButton:SetText("Exit test mode")
    exitButton:SetScript("OnClick", function() frame:Hide() end)

    frame:SetScript("OnShow", function() TestMode:fitHeight() end)
    frame:SetScript("OnHide", function()
        if addon.window then addon.window:SetOverride(TestMode.restoreOverride) end
        TestMode.restoreOverride = nil
    end)
    frame:Hide()
    return frame
end

function TestMode:refresh()
    if not self.frame then return end
    local state = self.state
    regenerate(self.meDropdown)
    self.meDropdown:OverrideText(classSpecText(state.classID, state.specID, "Choose a class"))
    regenerate(self.roleDropdown)
    for _, role in ipairs(ROLES) do
        if role.value == state.role then
            local text = role.text
            if role.value == "AUTO" then
                local roleName = { TANK = "Tank", HEALER = "Healer", DAMAGER = "Damage" }
                text = text .. " (" .. (roleName[self:context().role] or "none") .. ")"
            end
            self.roleDropdown:OverrideText(text)
        end
    end
    regenerate(self.instanceDropdown)
    local place = PLACE_BY_VALUE[state.instance]
    self.instanceDropdown:OverrideText(place and place.text or addon.Catalog.nameFor(state.instance))
    for slot, dropdown in ipairs(self.memberDropdowns) do
        regenerate(dropdown)
        local member = state.members[slot]
        dropdown:OverrideText(member and classSpecText(member.classID, member.specID, "Empty") or "|cff808080Empty|r")
    end
    regenerate(self.groupDropdown)
    for _, groupType in ipairs(GROUP_TYPES) do
        if groupType.value == state.groupType then self.groupDropdown:OverrideText(groupType.text) end
    end
    self.combatCheck:SetChecked(state.combat)
    if self.mythicPlusCheck then self.mythicPlusCheck:SetChecked(state.mythicPlus) end
end

-- A simulated send: the lines chat would show, marked as a test.
local CHAT_LABELS = { PARTY = "Party", RAID = "Raid", INSTANCE_CHAT = "Instance" }
function TestMode.echo(message, chatType)
    local frame = DEFAULT_CHAT_FRAME
    if not (frame and message) then return end
    chatType = chatType or "SAY"
    local Normalize, Markers = addon.Core.Normalize, addon.Core.Markers
    local macro = Normalize.macrotext(message.body, "/x", addon.ExpandLinks)
    if not macro then return end
    local info = ChatTypeInfo and ChatTypeInfo[chatType] or {}
    local r, g, b = info.r or 1, info.g or 1, info.b or 1
    local name
    if addon.IsForever then name = addon.FullPlayerName("player") or "You"
    else name = UnitName("player") or "You" end
    local class = TestMode.state and classByID(TestMode.state.classID)
    local who = "[" .. colored(class, name) .. "]"
    for line in (macro .. "\n"):gmatch("(.-)\n") do
        local text = Markers.render((line:gsub("^/x ", "")), 0)
        local shown
        if chatType == "SAY" then
            shown = who .. " says: " .. text
        else
            shown = "[" .. (CHAT_LABELS[chatType] or chatType) .. "] " .. who .. ": " .. text
        end
        frame:AddMessage("|cff808080(test)|r " .. shown, r, g, b)
    end
end

function TestMode.echoNothing()
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff808080(test)|r |cffff8040Not in a group: this click would send nothing.|r")
    end
end

-- Called by the window after each test render.
function TestMode.onRender(count, hiddenReason)
    if not (TestMode.frame and TestMode.frame:IsShown()) then return end
    local text = ("The panel lists |cffffffff%d|r callout%s."):format(count, count == 1 and "" or "s")
    local actual = addon.window and addon.window:IsTestOverride() and addon.window.override.context
    local channel = actual and actual.channel
    local names = { PARTY = "party chat (/party)", RAID = "raid chat (/raid)", INSTANCE_CHAT = "instance chat (/instance_chat)" }
    text = text .. "\nClicking one sends to " .. (channel and names[channel] or "|cffff8040nothing: not in a group|r")
        .. ". Click to see the message in your chat window."
    if TestMode.pending then text = text .. "\n|cffff8040Test mode changes apply after combat.|r" end
    if hiddenReason then
        text = text .. "\n|cffff8040For real, the panel would be hidden: " .. hiddenReason .. ".|r"
    end
    TestMode.status:SetText(text)
    TestMode:fitHeight()
end

function addon.OpenTestMode(preselectedInstance)
    -- Building sets up the menus, which read the state at once.
    if not TestMode.state then TestMode:reset() end
    local frame = build()
    if frame:IsShown() then
        if preselectedInstance then
            TestMode.state.instance = preselectedInstance
            TestMode:apply()
        end
        frame:Raise()
        return
    end
    TestMode:reset()
    TestMode.restoreOverride = currentScopeOverride()
    if preselectedInstance then
        TestMode.state.instance = preselectedInstance
    elseif TestMode.restoreOverride then
        local scope = TestMode.restoreOverride.where.scope
        -- A collection is no place: keep where the player really is.
        if not scope:find("^collection:") then TestMode.state.instance = scope == "global" and "world" or scope end
    end
    frame:Show()
    TestMode:apply()
    if InCombatLockdown() then
        TestMode.status:SetText("|cffff8040In combat: the panel updates when combat ends.|r")
        TestMode:fitHeight()
    end
end

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.test = addon.OpenTestMode
