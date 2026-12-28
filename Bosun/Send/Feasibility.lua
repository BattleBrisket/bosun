local addonName, addon = ...

-- Fixed test fixtures for live checks of the secure chat path. The production
-- sender builds its text from Core; nothing here takes editor input. The
-- destination follows the group like the callout window does, and falls back
-- to /i (instance chat, e.g. a delve) when no group is detected.
local fixtures = {
    { label = "Send one-line test", lines = { "Bosun feasibility: one-line secure-macro test." } },
    {
        label = "Send multiline test",
        lines = {
            "Move away from hammer circles immediately so the pyre circle spawns away from them too.",
            "DPS helps soak pyre.",
        },
    },
    -- Spacer-line candidates: which blank-looking line does chat actually send?
    { label = "Spacer A: plain space", lines = { " ", "Spacer test A (space)", " " } },
    { label = "Spacer B: no-break space", lines = { "\194\160", "Spacer test B (no-break space)", "\194\160" } },
    { label = "Spacer C: zero-width space", lines = { "\226\128\139", "Spacer test C (zero-width space)", "\226\128\139" } },
}

local ROUTES = { PARTY = "/p", RAID = "/ra", INSTANCE_CHAT = "/i" }
local buttons = {}

local function currentRoute()
    local channel = addon.Core.Channel.decide({
        inGroup = IsInGroup(),
        instanceGroup = IsInGroup(LE_PARTY_CATEGORY_INSTANCE),
        raid = IsInRaid(),
    })
    return ROUTES[channel] or "/i"
end

local function macrotext(fixture, route)
    local commands = {}
    for _, line in ipairs(fixture.lines) do commands[#commands + 1] = route .. " " .. line end
    return table.concat(commands, "\n")
end

-- Secure attributes can only change out of combat; retried on combat end.
local function applyRoute()
    local frame = addon.feasibilityFrame
    if not frame or InCombatLockdown() then return end
    local route = currentRoute()
    for index, button in ipairs(buttons) do button:SetAttribute("macrotext1", macrotext(fixtures[index], route)) end
    frame.title:SetText("Bosun — chat feasibility (sending to " .. route .. ")")
end

local function createSecureButton(parent, fixture, index)
    local button = CreateFrame("Button", addonName .. "FeasibilityButton" .. index, parent, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    button:SetSize(310, 28)
    button:SetText(fixture.label)
    button:SetAttribute("type1", "macro")
    -- Secure buttons follow the ActionButtonUseKeyDown CVar unless overridden.
    -- Register both phases and pin execution to release so exactly one fires.
    button:RegisterForClicks("LeftButtonDown", "LeftButtonUp")
    button:SetAttribute("useOnKeyDown", false)
    -- Diagnostics only: proves the click reached the button.
    button:HookScript("PreClick", function(_, mouseButton, down)
        print(("|cff33ff99Bosun|r click: %s down=%s combat=%s group=%s instance-group=%s"):format(
            tostring(mouseButton), tostring(down), tostring(InCombatLockdown()), tostring(IsInGroup()),
            tostring(IsInGroup(LE_PARTY_CATEGORY_INSTANCE))))
    end)
    return button
end

function addon.ShowFeasibility()
    local frame = addon.feasibilityFrame
    if frame then
        if InCombatLockdown() then return end
        frame:SetShown(not frame:IsShown())
        applyRoute()
        return
    end
    if InCombatLockdown() then
        addon.Print("Open the feasibility panel out of combat.")
        return
    end

    frame = CreateFrame("Frame", addonName .. "FeasibilityFrame", UIParent, "BackdropTemplate")
    frame:SetSize(360, 84 + #fixtures * 32)
    frame:SetPoint("CENTER")
    frame:SetBackdrop({
        bgFile = "Interface/Tooltips/UI-Tooltip-Background",
        edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    frame:SetBackdropColor(0, 0, 0, 0.9)

    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.title:SetPoint("TOP", 0, -12)

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() if not InCombatLockdown() then frame:Hide() end end)

    local note = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    note:SetPoint("TOP", frame.title, "BOTTOM", 0, -5)
    note:SetWidth(330)
    note:SetJustifyH("CENTER")
    note:SetText("Fixed secure-macro fixtures; no macro or action-bar slots. /bosun debug on shows what chat received.")

    -- Protected frames cannot be anchored to regions (FontStrings), so the
    -- buttons start below the note's measured height instead of following it.
    local buttonTop = math.max(76, 48 + math.ceil(note:GetStringHeight() or 0))
    frame:SetHeight(84 + #fixtures * 32 + (buttonTop - 76))
    for index, fixture in ipairs(fixtures) do
        local button = createSecureButton(frame, fixture, index)
        button:SetPoint("TOP", frame, "TOP", 0, -buttonTop - ((index - 1) * 32))
        buttons[index] = button
    end

    addon.feasibilityFrame = frame
    applyRoute()
    frame:Show()
end

local routeEvents = CreateFrame("Frame")
routeEvents:RegisterEvent("GROUP_ROSTER_UPDATE")
routeEvents:RegisterEvent("PLAYER_ENTERING_WORLD")
routeEvents:RegisterEvent("PLAYER_REGEN_ENABLED")
routeEvents:SetScript("OnEvent", applyRoute)

-- With /bosun debug on: echo our own group-chat lines with their bytes,
-- so a spacer line that looks empty can still be identified.
local function describeBytes(text)
    local bytes = {}
    for index = 1, math.min(#text, 12) do bytes[#bytes + 1] = string.format("%02X", text:byte(index)) end
    return table.concat(bytes, " ") .. (#text > 12 and " …" or "")
end

local diag = CreateFrame("Frame")
diag:RegisterEvent("UI_ERROR_MESSAGE")
for _, event in ipairs({ "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_SAY" }) do
    addon.RegisterEventSafe(diag, event)
end
diag:SetScript("OnEvent", function(_, event, ...)
    if not addon.debug then return end
    if event == "UI_ERROR_MESSAGE" then
        local _, msg = ...
        print("|cffff5555Bosun UI error:|r", tostring(msg))
        return
    end
    local text, sender = ...
    if issecretvalue and (issecretvalue(text) or issecretvalue(sender)) then return end
    if sender and UnitIsUnit and UnitIsUnit(Ambiguate(sender, "none"), "player") then
        print(("|cff33ff99Bosun saw %s:|r [%s] len=%d bytes=%s"):format(
            event:gsub("^CHAT_MSG_", ""):lower(), text, #text, describeBytes(text)))
    end
end)
