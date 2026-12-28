local addonName, addon = ...
local Core = addon.Core
local Rule = Core.Alerts

local Alerts = { windows = {}, editing = false }
-- Seconds for the "Fade in" entry animation; short, so calls are readable at once.
Alerts.FADE_IN = 0.3
addon.Alerts = Alerts
-- Settings tables already normalized and position-migrated.
local normalized = setmetatable({}, { __mode = "k" })
-- The settings the windows were last styled with.
local appliedSettings
local activeWindow
local activeRow
local reportedDisplayError = false
local SLIDE_TIME = .2
-- How long a window stays outlined after the last settings nudge.
local REVEAL_TIME = 2
-- Saved positions beyond this many pixels are corrupt on any screen.
local POSITION_LIMIT = 4000
local nextWindowIndex = 0
local driverStep
local remeasureLater
local anchorMessage
local updateHeight
local placeWindow
local migratePosition
local migrateAllPositions

local ROW_PADDING = 12
local ROW_GAP = 2
-- Lines assumed for an alert whose text, and so its height, is secret.
local SECRET_LINES = 3
local EDIT_TITLE_HEIGHT = 20

local EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_RAID_WARNING", "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_WHISPER",
    "CHAT_MSG_WHISPER_INFORM", "CHAT_MSG_BN_WHISPER", "CHAT_MSG_BN_WHISPER_INFORM",
}
local INFORM_EVENTS = { CHAT_MSG_WHISPER_INFORM = true, CHAT_MSG_BN_WHISPER_INFORM = true }
local BN_EVENTS = { CHAT_MSG_BN_WHISPER = true, CHAT_MSG_BN_WHISPER_INFORM = true }
local BUNDLED_SOUNDS = { ["bosun:chime"] = "chime", ["bosun:bell"] = "bell", ["bosun:ping"] = "ping" }
-- LibSharedMedia names of the bundled sounds; the sound menu skips them there.
local LSM_PREFIX = "Bosun "
local KIT_SOUNDS = { ["kit:RAID_WARNING"] = "RAID_WARNING", ["kit:READY_CHECK"] = "READY_CHECK", ["kit:TELL_MESSAGE"] = "TELL_MESSAGE" }

local secret = addon.IsSecret

-- The settings in use: the active layout's own, or the shared ones.
function Alerts.Settings()
    BosunDB = BosunDB or {}
    local owner = Core.Layouts.alertsOwner(BosunDB, addon.window and addon.window.layout)
    local settings = owner.alerts
    if settings == nil or not normalized[settings] then
        settings = Rule.normalize(settings)
        owner.alerts = settings
        normalized[settings] = true
        migrateAllPositions(settings)
    end
    return settings
end

local function groupContext()
    local instanceGroup = IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) == true
    local inGroup = (IsInGroup and IsInGroup() == true) or instanceGroup
    return { inGroup = inGroup, instanceGroup = instanceGroup, raid = IsInRaid and IsInRaid() == true }
end

local function context(own)
    local result = groupContext()
    result.contentType = addon.CurrentContentType and addon.CurrentContentType() or nil
    result.own = own
    if result.contentType == nil and IsInInstance and IsInInstance() then
        local _, instanceType = GetInstanceInfo()
        result.contentType = ({ party = "dungeon", raid = "raid", scenario = "scenario", pvp = "battleground", arena = "arena" })[instanceType]
    end
    return result
end

local function isOwn(sender, guid)
    local playerGUID = UnitGUID and UnitGUID("player")
    if not secret(guid) and guid ~= nil and not secret(playerGUID) and playerGUID ~= nil then return guid == playerGUID end
    local playerName
    if addon.IsForever then playerName = addon.FullPlayerName("player")
    elseif UnitName then playerName = UnitName("player") end
    if addon.IsForever then
        if not secret(sender) and type(sender) == "string" and not secret(playerName) and type(playerName) == "string" then
            local name = addon.ChatPlayerName(sender)
            return name ~= nil and name == playerName
        end
        return nil
    end
    if not secret(sender) and sender ~= nil and not secret(playerName) and playerName ~= nil then
        local senderName = Ambiguate and Ambiguate(sender, "none") or sender
        if senderName == playerName then return true end
        if UnitFullName then
            local fullName, realm = UnitFullName("player")
            if not secret(fullName) and fullName == playerName and not secret(realm) and realm ~= nil and realm ~= "" then
                return senderName == fullName .. "-" .. realm
            end
        end
    end
    return nil
end

local function setFont(text, style)
    addon.ApplyFont(text, style.font, style.fontSize, style.fontOutline)
end

local function chatColor(chatType)
    local color = type(ChatTypeInfo) == "table" and ChatTypeInfo[chatType]
    if type(color) == "table" and type(color.r) == "number" then
        return color
    end
end

local function setColor(fontString, color)
    fontString:SetTextColor(color.r or color[1], color.g or color[2], color.b or color[3], color.a or color[4] or 1)
end

-- "By teammate" colors: each sender's class color. The first player of a
-- class to speak gets it unchanged; each later one of that class gets the
-- next shade, alternately lighter (toward white) and darker (toward black).
-- Shades last until you leave the group.
local SHADES = { 0, .35, -.3, .6, -.5 }
local teammateShades, classShadeCount = {}, {}

function Alerts.ResetTeammateColors()
    teammateShades, classShadeCount = {}, {}
end

-- nil when the sender cannot be identified (no or secret GUID or class).
local function teammateColor(guid)
    if secret(guid) or guid == nil or not GetPlayerInfoByGUID then return nil end
    local _, class = GetPlayerInfoByGUID(guid)
    if secret(class) or class == nil then return nil end
    local base = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if not base then return nil end
    local index = teammateShades[guid]
    if not index then
        index = (classShadeCount[class] or 0) + 1
        classShadeCount[class], teammateShades[guid] = index, index
    end
    local shade = SHADES[(index - 1) % #SHADES + 1]
    local target, amount = shade > 0 and 1 or 0, math.abs(shade)
    local function mix(value) return value + (target - value) * amount end
    return { mix(base.r or base[1]), mix(base.g or base[2]), mix(base.b or base[3]), 1 }
end

local function applyColors(row, style)
    local mode = style.textColorMode
    local teammate = mode == "teammate" and row.teammateColor
    local styleColor = teammate or ((mode == "chat" or mode == "teammate") and chatColor(row.chatType)) or style.fontColor
    setColor(row.message, row.own and style.ownColorEnabled and style.ownColor or styleColor)
    -- The name matches a teammate's shade; otherwise it keeps its class color.
    if teammate then
        setColor(row.sender, teammate)
        return
    end
    if row.classR then
        row.sender:SetTextColor(row.classR, row.classG, row.classB, row.classA)
        return
    end
    setColor(row.sender, styleColor)
end

local function growsDown(window)
    return window.style.growDirection == "down"
end

local function titleRoom(window)
    return window.editing and EDIT_TITLE_HEIGHT or 0
end

-- Rows hang from the newest one, so moving it moves the whole stack. While a
-- slide runs the stack sits Alerts.slide lower; the frame clips what is below it.
local function anchorNewest(window)
    local row = window.rows[#window.rows]
    if not row then return end
    row:ClearAllPoints()
    if growsDown(window) then
        local offset = -6 - titleRoom(window) + (window.slide or 0)
        row:SetPoint("TOPLEFT", window.frame, "TOPLEFT", 6, offset)
        row:SetPoint("TOPRIGHT", window.frame, "TOPRIGHT", -6, offset)
        return
    end
    local offset = 6 + titleRoom(window) - (window.slide or 0)
    row:SetPoint("BOTTOMLEFT", window.frame, "BOTTOMLEFT", 6, offset)
    row:SetPoint("BOTTOMRIGHT", window.frame, "BOTTOMRIGHT", -6, offset)
end

-- The newest row is anchored first: a recycled row reused as the newest may
-- still hang from a row above it, and anchoring that row to it would loop.
-- Each older row hangs from the far edge of its newer neighbour's text extent
-- rather than from the row, so the game stacks rows by their real text height
-- even when that height is secret and cannot be read.
local function anchorRows(window)
    for _, row in ipairs(window.rows) do
        row.growDirection = window.style.growDirection
        anchorMessage(row)
    end
    anchorNewest(window)
    for index = #window.rows - 1, 1, -1 do
        local row, below = window.rows[index], window.rows[index + 1]
        local x = below.messageX or 0
        row:ClearAllPoints()
        if growsDown(window) then
            row:SetPoint("TOPLEFT", below.extent, "BOTTOMLEFT", -x, -ROW_GAP)
            row:SetPoint("TOPRIGHT", below.extent, "BOTTOMRIGHT", 0, -ROW_GAP)
        else
            row:SetPoint("BOTTOMLEFT", below.extent, "TOPLEFT", -x, ROW_GAP)
            row:SetPoint("BOTTOMRIGHT", below.extent, "TOPRIGHT", 0, ROW_GAP)
        end
    end
end

local function maximumHeight()
    return math.max(1, (UIParent:GetHeight() or 0) * .6)
end

local function fixedHeight(window)
    local height = ROW_PADDING
    local newest
    for _, row in ipairs(window.rows) do
        if not row.leaving then
            newest = row
        end
    end
    if window.editing then
        height = height + EDIT_TITLE_HEIGHT
    end
    if window.style.entryAnimation == "grow" and newest then
        height = height + newest.layoutHeight / 2
    end
    return height
end

local function contentHeight(window)
    local used = 0
    local count = 0
    for _, row in ipairs(window.rows) do
        if not row.leaving or row.leaveInPlace then
            count = count + 1
            used = used + row.layoutHeight
        end
    end
    if count > 1 then
        used = used + (count - 1) * ROW_GAP
    end
    local minimum = (window.style.fontSize or 12) + ROW_PADDING
    local height = math.max(minimum, used + fixedHeight(window))
    return math.min(height, maximumHeight())
end

updateHeight = function(window)
    window.frame:SetHeight(contentHeight(window))
    if placeWindow then
        placeWindow(window)
    end
end

-- Rows sit one level above their window; a popping row sits one more, so its
-- growing text draws over the older alerts beside it.
local function raiseRow(window, row, raised)
    row:SetFrameLevel(window.frame:GetFrameLevel() + (raised and 2 or 1))
end

local function recycle(window, row)
    row.token = (row.token or 0) + 1
    row.popStart = nil
    row.popHeight = nil
    row.popRemeasurePending = nil
    if row.fontSize then
        row.message:SetTextHeight(row.fontSize)
    end
    raiseRow(window, row, false)
    local found = false
    for index, candidate in ipairs(window.rows) do
        if candidate == row then
            table.remove(window.rows, index)
            found = true
            break
        end
    end
    if not found then
        return
    end
    row:SetScript("OnUpdate", nil)
    row:Hide()
    row:ClearAllPoints()
    row.leaving = nil
    row.leaveInPlace = nil
    window.free[#window.free + 1] = row
    anchorRows(window)
    updateHeight(window)
end

-- A row pushed out keeps riding the stack while it fades, then is recycled.
-- Bumping its token cancels its normal expiry. One pushed past "Alerts shown
-- at once" (inPlace) fades over the style's Fade-out and keeps its room in the
-- window until it is gone; one with no room left fades over the slide.
local function leave(window, row, inPlace)
    if row.leaving then return end
    row.leaving = true
    row.leaveInPlace = inPlace == true
    row.leaveTime = inPlace and math.max(0, window.style.fade or 0) or SLIDE_TIME
    row.leaveElapsed = 0
    row.leaveAlpha = row:GetAlpha() or 1
    row.token = (row.token or 0) + 1
    row.popStart = nil
    row.popHeight = nil
    row.popRemeasurePending = nil
    if row.fontSize then
        row.message:SetTextHeight(row.fontSize)
    end
    -- An interrupted pop leaves the message widened and raised: put it back.
    anchorMessage(row)
    raiseRow(window, row, false)
    row:SetScript("OnUpdate", nil)
    -- Pop and no-animation entries do not otherwise install a frame driver,
    -- but displaced rows must still get their short visible exit fade.
    window.frame:SetScript("OnUpdate", function(frame, elapsed) driverStep(window, frame, elapsed) end)
    updateHeight(window)
end

local function staying(window)
    local count = 0
    for _, row in ipairs(window.rows) do
        if not row.leaving then
            count = count + 1
        end
    end
    return count
end

-- Oldest rows that no longer fit leave; the newest always stays. With
-- immediate (resizing, no slide running) they are recycled at once.
local function fitRows(window, immediate)
    local room = maximumHeight() - fixedHeight(window)
    local used = 0
    local newer = false
    for index = #window.rows, 1, -1 do
        local row = window.rows[index]
        if not row.leaving then
            local nextUsed = used + row.layoutHeight + (newer and ROW_GAP or 0)
            if nextUsed > room and newer then
                for older = index, 1, -1 do
                    leave(window, window.rows[older])
                end
                break
            end
            used = nextUsed
            newer = true
        end
    end
    if immediate then
        for index = #window.rows, 1, -1 do
            if window.rows[index].leaving then
                recycle(window, window.rows[index])
            end
        end
    end
end

driverStep = function(window, _, elapsed)
    elapsed = elapsed or 0
    if window.slide > 0 then
        window.slideElapsed = window.slideElapsed + elapsed
        local progress = math.min(1, window.slideElapsed / SLIDE_TIME)
        -- Ease out: fast start, gentle stop.
        window.slide = window.slideFrom * (1 - progress) ^ 3
        if progress >= 1 then
            window.slide = 0
        end
        anchorNewest(window)
    end
    local gone = {}
    for _, row in ipairs(window.rows) do
        if row.leaving then
            row.leaveElapsed = row.leaveElapsed + elapsed
            local progress = row.leaveTime > 0 and math.min(1, row.leaveElapsed / row.leaveTime) or 1
            row:SetAlpha(row.leaveAlpha * (1 - progress))
            if row.leaveElapsed >= row.leaveTime then
                gone[#gone + 1] = row
            end
        end
    end
    for _, row in ipairs(gone) do
        recycle(window, row)
    end
    if window.slide <= 0 and staying(window) == #window.rows then
        window.frame:SetScript("OnUpdate", nil)
    end
end

-- A new row starts outside the anchored edge and the stack slides toward it.
-- Messages arriving mid-slide add to the remaining distance.
local function startSlide(window, distance)
    window.slideFrom = distance + math.min(window.slide or 0, distance / 2)
    window.slide, window.slideElapsed = window.slideFrom, 0
    window.frame:SetScript("OnUpdate", function(frame, elapsed) driverStep(window, frame, elapsed) end)
    anchorNewest(window)
end

local function makeRow(window)
    local row = CreateFrame("Frame", nil, window.frame)
    row:SetHeight(48)
    row:EnableMouse(false)
    row.layoutHeight = 48
    -- Two columns: a fixed-width name (one line, cut with an ellipsis) and the
    -- wrapped message beside it.
    row.sender = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.sender:SetWordWrap(false)
    row.sender:SetMaxLines(1)
    row.message = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.message:SetWordWrap(true)
    -- An invisible copy of the message at its resting size. Older rows hang
    -- from it, so the stack follows the text without reading its height and
    -- stays still while the visible message pops.
    row.extent = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.extent:SetWordWrap(true)
    row.extent:SetAlpha(0)
    -- Sender: Role draws a role icon here, in the name column.
    row.roleIcon = row:CreateTexture(nil, "OVERLAY")
    row.roleIcon:SetPoint("TOPLEFT", row.sender, "TOPLEFT", 0, 0)
    row.roleIcon:Hide()
    row:Hide()
    return row
end

-- The message and its extent hang from the row's anchored edge: the top when
-- growing down, the bottom when growing up. A popping message therefore grows
-- into the stack rather than past the window's anchored edge, where it would be
-- clipped. The name sits beside the first line of the resting text.
-- While Pop scales the text, the message widens by the same scale so its lines
-- break where they do at rest; centred and right-aligned text widen around
-- their own center or right edge.
anchorMessage = function(row, scale)
    local x = row.messageX or 0
    local point = row.growDirection == "up" and "BOTTOMLEFT" or "TOPLEFT"
    local width = row.messageWidth
    -- Only the visible message moves; the extent (and so the stack) stays put.
    local messageX = x
    if width then
        local shown = width
        if scale and scale > 1 then
            -- One pixel of slack so rounding never pushes a word to a new line.
            shown = width * scale + 1
            local extra = shown - width
            if row.textAlign == "CENTER" then messageX = x - extra / 2
            elseif row.textAlign == "RIGHT" then messageX = x - extra end
        end
        row.message:SetWidth(shown)
    end
    row.message:ClearAllPoints()
    row.message:SetPoint(point, row, point, messageX, 0)
    row.extent:ClearAllPoints()
    row.extent:SetPoint(point, row, point, x, 0)
    row.sender:ClearAllPoints()
    row.sender:SetPoint("TOPLEFT", row.extent, "TOPLEFT", -x, 0)
end

-- layoutHeight is the row's height as far as the addon's own arithmetic
-- knows: window height, fitting rows and slide distance. Secret chat text has
-- a secret height, so those rows assume SECRET_LINES lines. Only that
-- arithmetic is approximate; the stack itself follows the real text.
local function measure(window, row, style)
    -- A role icon needs only its own width; a name gets the name column.
    local role = style.senderDisplay == "role"
    local nameWidth = row.sender:IsShown() and (role and style.fontSize + 2 or style.nameWidth) or 0
    local gap = nameWidth > 0 and (role and 4 or 8) or 0
    local width = math.max(1, window.frame:GetWidth() - 12 - nameWidth - gap)
    row.sender:SetWidth(math.max(1, nameWidth))
    row.messageX = nameWidth + gap
    row.messageWidth = width
    row.growDirection = style.growDirection
    anchorMessage(row, row.popHeight and row.popHeight / style.fontSize)
    row.extent:SetWidth(width)
    local ok, height = pcall(row.extent.GetStringHeight, row.extent)
    row.measured = ok and not secret(height) and type(height) == "number" and height > 0
    if not row.measured then
        height = style.fontSize * SECRET_LINES
    end
    row.layoutHeight = math.max(style.fontSize, height)
    row:SetHeight(row.layoutHeight)
end

local function playSound(window, style, own, preview)
    if not preview and (not style.soundEnabled or (own and not style.soundOwn)) then return end
    local now = GetTime and GetTime() or 0
    if window.lastSound and now - window.lastSound < .5 then return end
    window.lastSound = now
    if BUNDLED_SOUNDS[style.sound] then
        pcall(PlaySoundFile, "Interface\\AddOns\\" .. addonName .. "\\Media\\Sounds\\" .. BUNDLED_SOUNDS[style.sound] .. ".ogg", "Master")
    elseif KIT_SOUNDS[style.sound] and SOUNDKIT and SOUNDKIT[KIT_SOUNDS[style.sound]] then
        pcall(PlaySound, SOUNDKIT[KIT_SOUNDS[style.sound]], "Master")
    elseif style.sound:sub(1, 4) == "lsm:" and LibStub then
        local media = LibStub("LibSharedMedia-3.0", true)
        local path = media and media:Fetch("sound", style.sound:sub(5), true)
        if path then
            pcall(PlaySoundFile, path, "Master")
        end
    end
end

-- The game can report a recycled row's previous wrap right after SetText, so
-- each row is measured again on the next frame and the stack re-laid out if
-- its height changed.
remeasureLater = function(window, row, token)
    if not (C_Timer and C_Timer.After) then return end
    C_Timer.After(0, function()
        if row.token ~= token or row.leaving then return end
        if row.popStart then
            row.popRemeasurePending = true
            return
        end
        local before = row.layoutHeight
        measure(window, row, window.style)
        local after = row.layoutHeight
        if after ~= before then
            if addon.LogEnabled and addon.LogEnabled() then
                addon.Log("Alert row height settled from %.1f to %.1f", before, after)
            end
            anchorRows(window)
            fitRows(window)
        end
        updateHeight(window)
    end)
end

-- How large Pop's text grows at its peak, relative to the font size.
local POP_SCALE = 1.3

local function startPop(window, row, style, token)
    -- Match DBM by scaling the message text rather than the row. This keeps
    -- left-aligned text anchored left and centered text growing symmetrically.
    row.popStart = GetTime()
    row.popHeight = style.fontSize
    row.popRemeasurePending = false
    row.message:SetTextHeight(style.fontSize)
    anchorMessage(row)
    raiseRow(window, row, true)
    row:SetScript("OnUpdate", function(self)
        local elapsed = GetTime() - self.popStart
        local fontSize = self.fontSize
        -- Up to POP_SCALE times the font size over 0.2 s, then back over 0.2 s.
        local rate = (POP_SCALE - 1) / .2
        local scale
        if elapsed <= .2 then
            scale = 1 + rate * elapsed
        elseif elapsed <= .4 then
            scale = POP_SCALE - rate * (elapsed - .2)
        end
        if scale then
            self.popHeight = fontSize * scale
            self.message:SetTextHeight(self.popHeight)
            anchorMessage(self, scale)
            return
        end
        self.popStart = nil
        self.popHeight = nil
        self.message:SetTextHeight(fontSize)
        anchorMessage(self)
        raiseRow(window, self, false)
        self:SetScript("OnUpdate", nil)
        if self.popRemeasurePending and self.token == token and not self.leaving then
            self.popRemeasurePending = nil
            remeasureLater(window, self, token)
        end
    end)
end

-- The background flashes the flash color and fades to clear over flashTime.
-- It has its own driver because the frame's OnUpdate runs the slide.
local function flash(window, style)
    local color = style.flashColor
    window.frame.flash:SetColorTexture(color[1], color[2], color[3], 1)
    window.frame.flash:SetAlpha(color[4])
    window.frame.flash:Show()
    window.flasher = window.flasher or CreateFrame("Frame")
    local elapsedTotal = 0
    window.flasher:SetScript("OnUpdate", function(self, elapsed)
        elapsedTotal = elapsedTotal + (elapsed or 0)
        local progress = math.min(1, elapsedTotal / style.flashTime)
        window.frame.flash:SetAlpha(color[4] * (1 - progress))
        if progress >= 1 then
            window.frame.flash:Hide()
            self:SetScript("OnUpdate", nil)
        end
    end)
end

local ROLES = { TANK = true, HEALER = true, DAMAGER = true }

-- Group units to look through: the raid, or the party.
local function groupUnits()
    local units = {}
    local raid = IsInRaid()
    for index = 1, raid and GetNumGroupMembers() or 4 do units[#units + 1] = (raid and "raid" or "party") .. index end
    return units
end

-- Resolve readable Forever chat names when the event has no GUID.
local function foreverSenderGUID(sender)
    if not addon.IsForever or secret(sender) or type(sender) ~= "string" or not UnitGUID then return nil end
    sender = addon.ChatPlayerName(sender)
    if not sender then return nil end
    local units = groupUnits()
    units[#units + 1] = "player"
    for _, unit in ipairs(units) do
        local name = addon.FullPlayerName(unit)
        if not secret(name) and type(name) == "string" and name == sender then
            local guid = UnitGUID(unit)
            if not secret(guid) and type(guid) == "string" then return guid end
        end
    end
end

-- Roles seen while the game still let the addon read them, by GUID and by
-- name, saved so a reload keeps them. In instances the game can hide group
-- members' GUIDs; a chat line whose sender is still readable then finds its
-- role here. Hidden values are never stored or compared, and readable data is
-- never replaced by hidden data. Leaving the group clears it.
local function roleCache()
    BosunDB = BosunDB or {}
    BosunDB.roleCache = BosunDB.roleCache or { byGUID = {}, byName = {} }
    return BosunDB.roleCache
end

function Alerts.RecordRoles()
    if not IsInGroup() then
        BosunDB = BosunDB or {}
        BosunDB.roleCache = nil
        return
    end
    if not (UnitGUID and UnitGroupRolesAssigned) then return end
    local cache = roleCache()
    for _, unit in ipairs(groupUnits()) do
        local role = UnitGroupRolesAssigned(unit)
        if not secret(role) and ROLES[role] then
            local guid = UnitGUID(unit)
            if not secret(guid) and type(guid) == "string" then cache.byGUID[guid] = role end
            if addon.IsForever then
                local name = addon.FullPlayerName(unit)
                if not secret(name) and type(name) == "string" then cache.byName[name] = role end
            else
                local name, realm = UnitName(unit)
                if not secret(name) and not secret(realm) and type(name) == "string" then
                    cache.byName[name] = role
                    if type(realm) == "string" and realm ~= "" then cache.byName[name .. "-" .. realm] = role end
                end
            end
        end
    end
end

-- "TANK", "HEALER" or "DAMAGER" for the sender, or nil when unknown: your own
-- assigned role (or your spec's); the role of the group member whose GUID
-- matches; else the saved roles, by GUID, then by name. Secret values are
-- never compared or used as keys.
local function senderRole(guid, sender, mine)
    local role
    if mine then
        role = UnitGroupRolesAssigned and UnitGroupRolesAssigned("player")
        if (secret(role) or role == nil or role == "NONE") and GetSpecialization and GetSpecializationRole then
            local spec = GetSpecialization()
            role = spec and GetSpecializationRole(spec) or nil
        end
    else
        local readableGUID = not secret(guid) and type(guid) == "string"
        if readableGUID and UnitGUID and UnitGroupRolesAssigned then
            for _, unit in ipairs(groupUnits()) do
                local unitGUID = UnitGUID(unit)
                if not secret(unitGUID) and unitGUID == guid then
                    role = UnitGroupRolesAssigned(unit)
                    break
                end
            end
        end
        local cache = BosunDB and BosunDB.roleCache
        if (secret(role) or not ROLES[role]) and cache then
            role = readableGUID and cache.byGUID[guid] or nil
            if not role and not secret(sender) and type(sender) == "string" then
                if addon.IsForever then
                    local name = addon.ChatPlayerName(sender)
                    role = cache.byName[sender] or (name and cache.byName[name]) or nil
                else
                    role = cache.byName[sender] or (Ambiguate and cache.byName[Ambiguate(sender, "none")]) or nil
                end
            end
        end
    end
    if secret(role) or not ROLES[role] then return nil end
    return role
end

local ROLE_ATLAS = { TANK = "roleicon-tiny-tank", HEALER = "roleicon-tiny-healer", DAMAGER = "roleicon-tiny-dps" }
-- The classic LFG role sheet, for a client without those atlases.
local ROLE_SHEET = "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES"
local ROLE_COORDS = {
    TANK = { 0, 19 / 64, 22 / 64, 41 / 64 },
    HEALER = { 20 / 64, 39 / 64, 1 / 64, 20 / 64 },
    DAMAGER = { 20 / 64, 39 / 64, 22 / 64, 41 / 64 },
}

-- A real texture, not inline markup: in the narrow column, markup was cut to
-- "..." instead of drawn.
local function showRoleIcon(row, role, size)
    local icon = row.roleIcon
    if not role then icon:Hide(); return end
    local atlas = ROLE_ATLAS[role]
    if C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlas) then
        icon:SetAtlas(atlas)
    else
        icon:SetTexture(ROLE_SHEET)
        icon:SetTexCoord((table.unpack or unpack)(ROLE_COORDS[role]))
    end
    icon:SetSize(size, size)
    icon:Show()
end

-- Raid target tags ({skull}, {rt8}, ...) as icons, the way chat shows them,
-- through the client's own replacement (what the chat frame uses) or, without
-- it, rendered here sized to the font. Secret text (chat in instances) is
-- passed through untouched: run through the replacement it came back blank.
local function withMarkers(text)
    if secret(text) then return text end
    local replace = C_ChatInfo and C_ChatInfo.ReplaceIconAndGroupExpressions
    if replace then
        local ok, rendered = pcall(replace, text)
        if ok and (secret(rendered) or type(rendered) == "string") then return rendered end
    end
    if type(text) ~= "string" then return text end
    return Core.Markers.render(text, 0)
end

local function display(window, style, text, sender, guid, own, battleNet, chatType, sample, outgoing)
    if not sample then
        for index = #window.rows, 1, -1 do
            if window.rows[index].editSample then
                recycle(window, window.rows[index])
            end
        end
        for _, row in ipairs(window.rows) do
            if staying(window) >= style.maxAlerts then
                leave(window, row, true)
            end
        end
    end
    local row = table.remove(window.free) or makeRow(window)
    row.token = (row.token or 0) + 1
    local token = row.token
    activeWindow = window
    activeRow = row
    window.rows[#window.rows + 1] = row
    row.own = own == true
    row.chatType = chatType
    row.classR = nil
    row.classG = nil
    row.classB = nil
    row.classA = nil
    -- Your own messages (and whispers you send) are yours to color.
    local speaker = (own or outgoing) and UnitGUID and UnitGUID("player") or guid
    if addon.IsForever and (secret(speaker) or speaker == nil) then speaker = foreverSenderGUID(sender) end
    row.teammateColor = not sample and teammateColor(speaker) or nil
    row.editSample = sample == true
    row.growDirection = style.growDirection
    row:SetAlpha(1)
    row.fontSize = style.fontSize
    setFont(row.sender, style)
    setFont(row.message, style)
    setFont(row.extent, style)
    row.message:SetTextHeight(style.fontSize)
    row.message:SetJustifyH(style.textAlign)
    row.textAlign = style.textAlign
    row.sender:SetJustifyH(style.textAlign == "CENTER" and "RIGHT" or "LEFT")
    row.roleIcon:Hide()
    if style.senderDisplay == "role" then
        -- The column stays (empty when the role is unknown) so messages line up.
        local role = senderRole(guid, sender, own and not outgoing)
        row.sender:SetText("")
        row.sender:Show()
        showRoleIcon(row, role, style.fontSize)
    elseif style.senderDisplay ~= "none" then
        if secret(sender) then
            row.sender:SetText(sender)
            row.sender:Show()
        elseif sender ~= nil then
            local name = sender
            if not battleNet and Ambiguate then name = Ambiguate(sender, "short") end
            -- A whisper you sent names its recipient: mark it, and keep your
            -- own color rather than theirs.
            row.sender:SetText(outgoing and ("To " .. name) or name)
            if not outgoing and not secret(guid) and guid ~= nil and GetPlayerInfoByGUID then
                local _, class = GetPlayerInfoByGUID(guid)
                local classColor = not secret(class) and class ~= nil and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
                if classColor then
                    row.classR = classColor.r or classColor[1]
                    row.classG = classColor.g or classColor[2]
                    row.classB = classColor.b or classColor[3]
                    row.classA = classColor.a or classColor[4] or 1
                end
            end
            row.sender:Show()
        else
            row.sender:SetText("")
            row.sender:Hide()
        end
    else
        row.sender:SetText("")
        row.sender:Hide()
    end
    applyColors(row, style)
    -- Secret chat text is deliberately passed straight through to SetText and
    -- is never read, formatted, retained, or combined with the sender; only
    -- the client's own marker replacement may handle it on the way.
    text = withMarkers(text)
    row.message:SetText(text)
    row.extent:SetText(text)
    row:Show()
    measure(window, row, style)
    anchorRows(window)
    fitRows(window)
    updateHeight(window)
    if style.entryAnimation == "slide" then
        startSlide(window, (row.measured and row.layoutHeight or style.fontSize) + 2)
    elseif style.entryAnimation == "grow" then
        startPop(window, row, style, token)
    elseif style.entryAnimation == "fade" then
        -- Fades in over FADE_IN, the mirror of the fade-out. Being pushed out
        -- or expiring replaces this OnUpdate and starts from the current alpha.
        row:SetAlpha(0)
        row.fadeInElapsed = 0
        row:SetScript("OnUpdate", function(self, elapsed)
            if self.token ~= token then
                self:SetScript("OnUpdate", nil)
                return
            end
            self.fadeInElapsed = self.fadeInElapsed + (elapsed or 0)
            local alpha = math.min(1, self.fadeInElapsed / Alerts.FADE_IN)
            self:SetAlpha(alpha)
            if alpha >= 1 then self:SetScript("OnUpdate", nil) end
        end)
    end
    if style.flash and not sample then
        flash(window, style)
    end
    if not sample then
        playSound(window, style, own)
    end
    remeasureLater(window, row, token)
    if C_Timer and C_Timer.After then
        C_Timer.After(style.duration, function()
            if row.token ~= token or (row.editSample and (window.editing or window.revealing)) then
                return
            end
            if style.fade <= 0 then
                recycle(window, row)
                return
            end
            row.fadeElapsed = 0
            row:SetScript("OnUpdate", function(self, elapsed)
                if self.token ~= token then
                    self:SetScript("OnUpdate", nil)
                    return
                end
                self.fadeElapsed = self.fadeElapsed + (elapsed or 0)
                self:SetAlpha(math.max(0, 1 - self.fadeElapsed / style.fade))
            end)
            C_Timer.After(style.fade, function()
                if row.token == token then
                    recycle(window, row)
                end
            end)
        end)
    end
    activeWindow = nil
    activeRow = nil
end

local function savePosition(window)
    local style = window.style
    local oldWidth = style.width
    style.width = math.floor(math.max(150, math.min(1200, window.frame:GetWidth())))
    style.point = "BOTTOM"
    local x, y = window.frame:GetCenter()
    local parentX, parentY = UIParent:GetCenter()
    if type(x) == "number" and type(y) == "number"
        and type(parentX) == "number" and type(parentY) == "number" then
        if not style.centerX then
            style.x = x - parentX
        end
        if not style.centerY then
            local bottom = y - parentY + UIParent:GetHeight() / 2 - window.frame:GetHeight() / 2
            if style.growDirection == "down" then
                style.y = bottom + window.frame:GetHeight()
            else
                style.y = bottom
            end
        end
        Alerts.ClampPosition(style, window.frame:GetHeight())
    end
    if oldWidth ~= style.width then
        for _, row in ipairs(window.rows) do measure(window, row, style) end
        anchorRows(window)
        fitRows(window, true)
    end
    placeWindow(window)
    if addon.Editor and addon.Editor.refreshSettings then addon.Editor:refreshSettings() end
end

local function startMove(window)
    window.moving, window.moveCut = true, nil
end

-- The mouse release after a drag that a layout switch cut short (moveCut)
-- saves nothing: the drag was saved then, to the style it began with.
local function endMove(window)
    window.moving = nil
    if window.moveCut then return end
    window.frame:StopMovingOrSizing()
    savePosition(window)
end

local function positionChrome(window)
    local frame = window.frame
    frame.title:ClearAllPoints()
    frame.grip:ClearAllPoints()
    if growsDown(window) then
        frame.title:SetPoint("TOP", 0, -4)
        frame.grip:SetPoint("BOTTOMRIGHT", -2, 2)
    else
        frame.title:SetPoint("BOTTOM", 0, 4)
        frame.grip:SetPoint("TOPRIGHT", -2, -2)
    end
end

-- Outside Move/resize the window is click-through: neither it nor its grip
-- takes clicks, hover or the wheel. Setting a mouse script turns the mouse
-- back on in WoW, so this runs after the handlers are attached.
local function setInteractive(frame, enabled)
    frame:EnableMouse(enabled)
    frame:EnableMouseWheel(false)
    frame.grip:EnableMouse(enabled)
    frame.grip:SetShown(enabled)
end

-- Two sample alerts show the style while it is being moved or nudged. They
-- stay while either lasts and are removed at once afterwards.
local function showSamples(window)
    for _, row in ipairs(window.rows) do
        if row.editSample then return end
    end
    display(window, window.style, "Sample alert", "Teammate", nil, false, false, "PARTY", true)
    display(window, window.style, "This is your alert", "You", nil, true, false, "PARTY", true)
end

local function clearSamples(window)
    for index = #window.rows, 1, -1 do
        if window.rows[index].editSample then
            recycle(window, window.rows[index])
        end
    end
end

local function setChrome(window, editing)
    window.editing = editing == true
    local frame = window.frame
    frame.backdrop:SetShown(window.editing or window.revealing == true)
    frame.title:SetShown(window.editing)
    setInteractive(frame, window.editing)
    positionChrome(window)
    if window.editing then
        frame.title:SetText("Bosun alerts: " .. window.style.name .. " — drag to move, right-click when done")
        showSamples(window)
    elseif not window.revealing then
        clearSamples(window)
    end
    updateHeight(window)
end

local function positionBounds(style, height)
    local parentWidth = UIParent:GetWidth() or 0
    local parentHeight = UIParent:GetHeight() or 0
    if parentWidth <= 0 then
        parentWidth = 8000
    end
    if parentHeight <= 0 then
        parentHeight = 4000
    end
    height = height or style.height or (style.fontSize or 12) + ROW_PADDING
    local minY, maxY
    if style.growDirection == "down" then
        minY, maxY = math.min(height, parentHeight), parentHeight
    else
        minY, maxY = 0, math.max(0, parentHeight - height)
    end
    return -parentWidth / 2, parentWidth / 2, minY, maxY, parentHeight
end

-- Positions are whole pixels: a drag or the screen edge (the UI's size is
-- fractional at most scales) must not leave a decimal that the X/Y boxes show
-- and a nudge would round differently.
function Alerts.ClampPosition(style, height)
    local minX, maxX, minY, maxY = positionBounds(style, height)
    local x = math.floor((tonumber(style.x) or 0) + .5)
    local y = math.floor((tonumber(style.y) or 0) + .5)
    style.x = math.max(math.ceil(minX), math.min(math.floor(maxX), x))
    style.y = math.max(math.ceil(minY), math.min(math.floor(maxY), y))
end

-- Load-time repair of saved positions. It runs before the UI has its final
-- scale (UIParent can still report 1365x768 while the real UI is far larger),
-- so it must not clamp to the screen: that saved every high window at the
-- small screen's top edge, which looked like vertical centring. Only a value
-- that is not a number or lies beyond POSITION_LIMIT is repaired; the user's
-- centring choices are never changed. placeWindow keeps the window on screen
-- without changing the saved position.
local function repairPosition(style)
    local x = tonumber(style.x) or 0
    local y = tonumber(style.y) or 0
    if x ~= x then x = 0 end
    if y ~= y then y = 0 end
    style.x = math.max(-POSITION_LIMIT, math.min(POSITION_LIMIT, x))
    style.y = math.max(0, math.min(POSITION_LIMIT, y))
end

migratePosition = function(style)
    if style.point ~= "BOTTOM" then
        local point = style.point
        local width = style.width or 400
        local height = style.height or 120
        local parentWidth = UIParent:GetWidth() or 0
        local parentHeight = UIParent:GetHeight() or 0
        local horizontal = point:find("LEFT", 1, true) and 0
            or point:find("RIGHT", 1, true) and parentWidth
            or parentWidth / 2
        local vertical = point:find("TOP", 1, true) and parentHeight
            or point:find("BOTTOM", 1, true) and 0
            or parentHeight / 2
        local ownHorizontal = point:find("LEFT", 1, true) and 0
            or point:find("RIGHT", 1, true) and width
            or width / 2
        local ownVertical = point:find("TOP", 1, true) and height
            or point:find("BOTTOM", 1, true) and 0
            or height / 2
        style.x = horizontal + (style.x or 0) - ownHorizontal + width / 2 - parentWidth / 2
        style.y = vertical + (style.y or 0) - ownVertical
        style.point = "BOTTOM"
    end
    if style._legacyGrowDirection then
        local window = Alerts.windows[style.uid]
        local height = window and window.frame and window.frame:GetHeight() or (style.fontSize or 12) + ROW_PADDING
        style.y = style.y + height
        style._legacyGrowDirection = nil
    end
end

migrateAllPositions = function(settings)
    for _, style in ipairs(settings.styles) do
        migratePosition(style)
        repairPosition(style)
    end
end

placeWindow = function(window)
    local style = window.style
    migratePosition(style)
    local frame = window.frame
    local _, _, minY, maxY, parentHeight = positionBounds(style, frame:GetHeight())
    local x = style.centerX and 0 or style.x
    local y
    if style.centerY then
        if style.growDirection == "down" then
            y = (parentHeight + frame:GetHeight()) / 2
        else
            y = (parentHeight - frame:GetHeight()) / 2
        end
    else
        y = math.max(minY, math.min(style.y, maxY))
    end
    frame:ClearAllPoints()
    if style.growDirection == "down" then
        frame:SetPoint("TOP", UIParent, "BOTTOM", x, y)
    else
        frame:SetPoint("BOTTOM", UIParent, "BOTTOM", x, y)
    end
end

local function remeasureWidth(window)
    window.frame:SetWidth(window.style.width)
    for _, row in ipairs(window.rows) do measure(window, row, window.style) end
    anchorRows(window)
    fitRows(window, true)
    updateHeight(window)
end

-- The frame clips what a slide moves below it. Pop does not slide, and its
-- text briefly grows past the window's edges, so Pop windows do not clip.
local function applyClipping(window)
    if window.frame.SetClipsChildren then
        window.frame:SetClipsChildren(window.style.entryAnimation ~= "grow")
    end
end

local function createWindow(style)
    nextWindowIndex = nextWindowIndex + 1
    local frame = CreateFrame("Frame", addonName .. "Alerts" .. nextWindowIndex, UIParent, "BackdropTemplate")
    local window = { style = style, frame = frame, rows = {}, free = {}, slide = 0, growDirection = style.growDirection }
    -- Register before configuring the frame: a protected API failure must not
    -- allocate another frame for every later chat event.
    Alerts.windows[style.uid] = window
    frame:SetSize(style.width, (style.fontSize or 12) + ROW_PADDING)
    placeWindow(window)
    frame:SetClampedToScreen(true)
    frame:SetResizable(true)
    frame:SetMovable(true)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(150, 1, 1200, maximumHeight())
    end
    if frame.SetDontSavePosition then
        frame:SetDontSavePosition(true)
    end
    applyClipping(window)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self)
        if window.editing then
            startMove(window)
            self:StartMoving()
        end
    end)
    frame:SetScript("OnDragStop", function() endMove(window) end)
    frame:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and window.editing then
            Alerts.SetEditing(false)
        end
    end)
    frame.backdrop = frame:CreateTexture(nil, "BACKGROUND")
    frame.backdrop:SetAllPoints()
    frame.backdrop:SetColorTexture(.06, .06, .06, .7)
    frame.backdrop:Hide()
    -- Flash layer over the (normally invisible) background for new alerts.
    frame.flash = frame:CreateTexture(nil, "BACKGROUND", nil, 1)
    frame.flash:SetAllPoints()
    frame.flash:Hide()
    frame.title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    frame.title:Hide()
    frame.grip = CreateFrame("Button", nil, frame)
    frame.grip:SetSize(16, 16)
    frame.grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    frame.grip:Hide()
    frame.grip:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" and window.editing then
            startMove(window)
            frame:StartSizing("RIGHT")
        end
    end)
    frame.grip:SetScript("OnMouseUp", function() endMove(window) end)
    setInteractive(frame, false)
    return window
end

function Alerts.WindowForStyle(style)
    if not style then
        return nil
    end
    local window = Alerts.windows[style.uid]
    if not window then
        window = createWindow(style)
    end
    window.style = style
    applyClipping(window)
    return window
end

-- Style settings that only shape alerts still to come. Changing just these
-- leaves the rows on screen alone, which keeps slider drags cheap.
local FUTURE_ONLY = {
    duration = true,
    fade = true,
    flash = true,
    flashColor = true,
    flashTime = true,
    sound = true,
    soundEnabled = true,
    soundOwn = true,
    entryAnimation = true,
}

local PLACEMENT_ONLY = { x = true, y = true, centerX = true, centerY = true }

-- What a change to `keys` (a set of style field names) needs: nothing for
-- future-only keys, a trim of the stack for maxAlerts, else a full re-layout.
local function changeScope(keys)
    if not keys then return "layout" end
    local scope = "none"
    for key in pairs(keys) do
        if key == "maxAlerts" then
            scope = "trim"
        elseif PLACEMENT_ONLY[key] then
            if scope == "none" then scope = "placement" end
        elseif key == "width" then
            scope = "width"
        elseif not FUTURE_ONLY[key] then
            return "layout"
        end
    end
    return scope
end

local function trimToMax(window, style)
    for _, row in ipairs(window.rows) do
        if staying(window) <= style.maxAlerts then return end
        -- Move/resize samples stay while editing.
        if not row.leaving and not row.editSample then leave(window, row, true) end
    end
    updateHeight(window)
end

-- With no arguments every window is restyled. With a style uid only that
-- style's window is touched, and with `keys` only as much as those changed
-- settings need.
function Alerts.ApplySettings(styleUID, keys)
    local settings = Alerts.Settings()
    appliedSettings = settings
    migrateAllPositions(settings)
    local live = {}
    local released = {}
    local scope = changeScope(keys)
    for index, style in ipairs(settings.styles) do
        live[style.uid] = true
        local window = Alerts.windows[style.uid]
        local frame = window and window.frame
        local targeted = styleUID == nil or styleUID == style.uid
        if window and window.growDirection ~= style.growDirection then
            -- Only a changed style moves its anchored edge; another layout's
            -- copy of the style already has its own position.
            if window.style == style then
                local height = math.floor(frame:GetHeight() + .5)
                if window.growDirection == "up" then
                    style.y = style.y + height
                else
                    style.y = style.y - height
                end
                Alerts.ClampPosition(style, height)
            end
            window.growDirection = style.growDirection
            positionChrome(window)
        end
        if window and frame and frame.backdrop and frame.title and frame.grip and targeted and scope ~= "layout" then
            window.style = style
            if scope == "trim" then
                trimToMax(window, style)
            elseif scope == "placement" then
                placeWindow(window)
            elseif scope == "width" then
                remeasureWidth(window)
            end
        elseif window and frame and frame.backdrop and frame.title and frame.grip and not targeted then
            window.style = style
        elseif window and frame and frame.backdrop and frame.title and frame.grip then
            window.style = style
            window.growDirection = style.growDirection
            migratePosition(style)
            frame:SetWidth(style.width)
            for _, row in ipairs(window.rows) do
                row.fontSize = style.fontSize
                if row.popStart then
                    row.popHeight = style.fontSize
                end
                setFont(row.sender, style)
                setFont(row.message, style)
                setFont(row.extent, style)
                row.message:SetJustifyH(style.textAlign)
                row.textAlign = style.textAlign
                row.sender:SetJustifyH(style.textAlign == "CENTER" and "RIGHT" or "LEFT")
                applyColors(row, style)
                measure(window, row, style)
            end
            anchorRows(window)
            fitRows(window, true)
            updateHeight(window)
            if not window.editing then
                frame.backdrop:SetShown(window.revealing == true)
                frame.title:Hide()
                setInteractive(frame, false)
            end
        elseif window then
            released[#released + 1] = style.uid
        end
    end
    local first = settings.styles[1]
    for _, content in pairs(settings.content) do
        if not live[content.style] then
            content.style = first.uid
        end
    end
    if not live[settings.soloStyle] then
        settings.soloStyle = first.uid
    end
    if Alerts.editing and not live[Alerts.editingStyleUID] then
        Alerts.SetEditing(false)
    end
    for _, uid in ipairs(released) do
        local window = Alerts.windows[uid]
        if window and window.frame then
            window.frame:Hide()
        end
        Alerts.windows[uid] = nil
    end
    for uid, window in pairs(Alerts.windows) do
        if not live[uid] then
            if window.frame then
                window.frame:Hide()
            end
            Alerts.windows[uid] = nil
        end
    end
end

function Alerts.SetPosition(styleUID, x, y)
    local style = Rule.styleByUID(Alerts.Settings(), styleUID)
    if not style then return end
    x, y = tonumber(x), tonumber(y)
    if type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge then
        style.x = x
    end
    if type(y) == "number" and y == y and y ~= math.huge and y ~= -math.huge then
        style.y = y
    end
    local window = Alerts.WindowForStyle(style)
    Alerts.ClampPosition(style, window.frame:GetHeight())
    placeWindow(window)
end

function Alerts.SetGrowDirection(styleUID, direction)
    local style = Rule.styleByUID(Alerts.Settings(), styleUID)
    if not style then
        return
    end
    style.growDirection = direction == "up" and "up" or "down"
    Alerts.ApplySettings(style.uid, { growDirection = true })
end

function Alerts.SetWidth(styleUID, width)
    local style = Rule.styleByUID(Alerts.Settings(), styleUID)
    width = tonumber(width)
    if not style or type(width) ~= "number" or width ~= width or width == math.huge or width == -math.huge then return end
    style.width = math.floor(math.max(150, math.min(1200, width)))
    remeasureWidth(Alerts.WindowForStyle(style))
end

-- Changing a position or width in settings shows the window's background and
-- sample alerts so the change can be seen. It stays click-through and
-- disappears REVEAL_TIME after the last change; Move/resize keeps showing it
-- as usual.
function Alerts.Reveal(styleUID)
    local window = Alerts.WindowForStyle(Rule.styleByUID(Alerts.Settings(), styleUID))
    if not window or not (C_Timer and C_Timer.After) then return end
    window.revealing = true
    window.revealToken = (window.revealToken or 0) + 1
    local token = window.revealToken
    window.frame.backdrop:Show()
    showSamples(window)
    C_Timer.After(REVEAL_TIME, function()
        if window.revealToken ~= token then return end
        window.revealing = nil
        if not window.editing then
            window.frame.backdrop:Hide()
            clearSamples(window)
        end
    end)
end

function Alerts.SetEditing(editing, styleUID)
    local settings = Alerts.Settings()
    local style = Rule.styleByUID(settings, styleUID) or settings.styles[1]
    for _, window in pairs(Alerts.windows) do
        if window.editing then
            setChrome(window, false)
        end
    end
    Alerts.editing = editing == true
    Alerts.editingStyleUID = Alerts.editing and style.uid or nil
    if Alerts.editing then
        local window = Alerts.WindowForStyle(style)
        Alerts.ApplySettings()
        window.frame:Show()
        setChrome(window, true)
    end
    if addon.Editor and addon.Editor.refreshSettings then
        addon.Editor:refreshSettings()
    end
end

-- Call when the layout, or its choice of alert settings, may have changed:
-- moves every window over to the settings now in use.
function Alerts.SettingsChanged()
    local settings = Alerts.Settings()
    if settings == appliedSettings then return end
    -- The windows still hold their old styles here, so a drag saves to those.
    for _, window in pairs(Alerts.windows) do
        if window.moving then
            endMove(window)
            window.moveCut = true
        end
    end
    if Alerts.editing then Alerts.SetEditing(false) end
    Alerts.ApplySettings()
    for _, window in pairs(Alerts.windows) do
        if settings.enabled then
            trimToMax(window, window.style)
        else
            for index = #window.rows, 1, -1 do recycle(window, window.rows[index]) end
        end
    end
end

-- Gives the active layout alert settings of its own, or returns it to the
-- shared ones.
function Alerts.SetLayoutOwn(own)
    Core.Layouts.setOwnAlerts(addon.window.layout, own, Alerts.Settings())
    Alerts.SettingsChanged()
end

function Alerts.IsEditing()
    return Alerts.editing
end

function addon.AlertSoundChoices()
    local choices = {
        { id = "bosun:chime", name = "Bosun: Chime" },
        { id = "bosun:bell", name = "Bosun: Bell" },
        { id = "bosun:ping", name = "Bosun: Ping" },
        { id = "kit:RAID_WARNING", name = "WoW: Raid warning" },
        { id = "kit:READY_CHECK", name = "WoW: Ready check" },
        { id = "kit:TELL_MESSAGE", name = "WoW: Whisper" },
    }
    if LibStub then
        local media = LibStub("LibSharedMedia-3.0", true)
        if media then
            for _, name in ipairs(media:List("sound") or {}) do
                if name ~= "None" and name:sub(1, #LSM_PREFIX) ~= LSM_PREFIX then
                    choices[#choices + 1] = { id = "lsm:" .. name, name = name }
                end
            end
        end
    end
    return choices
end

function Alerts.PreviewSound(styleUID)
    local settings = Alerts.Settings()
    local style = Rule.styleByUID(settings, styleUID) or settings.styles[1]
    -- A separate throwaway window deliberately bypasses burst throttling and
    -- does not create a visible test row.
    playSound({}, style, false, true)
end

local function registerBundledSounds()
    if not LibStub then return end
    local media = LibStub("LibSharedMedia-3.0", true)
    if not media or not media.Register then return end
    for id, file in pairs(BUNDLED_SOUNDS) do
        local label = LSM_PREFIX .. file:sub(1, 1):upper() .. file:sub(2)
        pcall(media.Register, media, "sound", label, "Interface\\AddOns\\" .. addonName .. "\\Media\\Sounds\\" .. file .. ".ogg")
    end
end

-- One numbered sample per call, cycling senders and lengths, so repeated
-- clicks show alerts entering, stacking, wrapping, and the oldest dropping.
-- The first three say what alerts are for, so they suit a screenshot.
local TEST_SAMPLES = {
    { "Brannic", "Team messages show up here, just like DBM and BigWigs alerts", false },
    { "Mirelle", "Party and raid messages get their own sound", false },
    { "Tazjin", "Eyes on the fight, not down in the corner reading chat", false },
    { "Teammate", "Kicking the next cast", false },
    { "You", "Pulling in 3", true },
    { "Averyverylongcharactername", "Long names end in an ellipsis in the name column", false },
    { "Teammate", "A longer message wraps onto more lines inside the message column, so the row grows to fit it", false },
}
function Alerts.Test(styleUID)
    Alerts.testCount = (Alerts.testCount or 0) + 1
    local sample = TEST_SAMPLES[(Alerts.testCount - 1) % #TEST_SAMPLES + 1]
    local settings = Alerts.Settings()
    local style = Rule.styleByUID(settings, styleUID) or settings.styles[1]
    -- Own samples follow the style's "Show my own messages", like real ones.
    local own = sample[3] and style.showOwn
    local sender = own and sample[1] or (sample[3] and "Teammate" or sample[1])
    Alerts.guardedDisplay("#" .. Alerts.testCount .. " " .. sample[2], sender, nil, own, false, "PARTY", nil, style)
end

function Alerts.guardedDisplay(text, sender, guid, own, battleNet, chatType, info, requestedStyle)
    local settings = Alerts.Settings()
    -- Real chat and test alerts both go through here, so a display error can
    -- never leave a half-built row on screen.
    local ok = xpcall(function()
        local style = requestedStyle or Rule.styleFor(settings, info or { inGroup = true })
        local window = Alerts.WindowForStyle(style)
        display(window, style, text, sender, guid, own, battleNet, chatType, false, info and info.outgoing)
    end, function()
        if not reportedDisplayError and addon.LogEnabled and addon.LogEnabled() then
            reportedDisplayError = true
            addon.Log("Alerts display failed")
        end
    end)
    if not ok and activeRow and activeWindow then
        -- Recovery runs the same layout code that may just have failed.
        pcall(recycle, activeWindow, activeRow)
        activeWindow = nil
        activeRow = nil
    end
    return ok
end

local events = CreateFrame("Frame")
for _, event in ipairs(EVENTS) do addon.RegisterEventSafe(events, event) end
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("UPDATE_CHAT_COLOR")
events:RegisterEvent("UI_SCALE_CHANGED")
addon.RegisterEventSafe(events, "DISPLAY_SIZE_CHANGED")
events:RegisterEvent("GROUP_ROSTER_UPDATE")
-- Moments the group's roles are readable: save them for later (see RecordRoles).
local ROLE_EVENTS = { "PLAYER_ROLES_ASSIGNED", "READY_CHECK", "PLAYER_ENTERING_WORLD", "CHALLENGE_MODE_START" }
for _, event in ipairs(ROLE_EVENTS) do addon.RegisterEventSafe(events, event) end

-- Windows are placed again whenever the UI's size changes, including when a UI
-- addon rescales UIParent after login without a scale event.
local function placeAllWindows()
    for _, window in pairs(Alerts.windows) do
        placeWindow(window)
    end
end
UIParent:HookScript("OnSizeChanged", placeAllWindows)

events:SetScript("OnEvent", function(_, event, text, sender, ...)
    if event == "UI_SCALE_CHANGED" or event == "DISPLAY_SIZE_CHANGED" then
        placeAllWindows()
        return
    end
    if event == "GROUP_ROSTER_UPDATE" then
        -- Teammate shades start over with a new group.
        if not IsInGroup() then Alerts.ResetTeammateColors() end
        Alerts.RecordRoles()
        return
    end
    if event == "PLAYER_ROLES_ASSIGNED" or event == "READY_CHECK" or event == "PLAYER_ENTERING_WORLD"
        or event == "CHALLENGE_MODE_START" then
        Alerts.RecordRoles()
        return
    end
    if event == "PLAYER_LOGIN" then
        registerBundledSounds()
        Alerts.ApplySettings()
        return
    end
    if event == "UPDATE_CHAT_COLOR" then
        -- Fires once per chat type at login: restyle once, on the next frame.
        if not Alerts.chatColorQueued then
            Alerts.chatColorQueued = true
            C_Timer.After(0, function() Alerts.chatColorQueued = nil; Alerts.ApplySettings() end)
        end
        return
    end
    local settings = Alerts.Settings()
    if not settings.enabled then
        return
    end
    local guid = select(10, ...)
    local own = INFORM_EVENTS[event]
    if not own then
        local ok, value = pcall(isOwn, sender, guid)
        own = ok and value or nil
    end
    local info = context(own)
    info.outgoing = INFORM_EVENTS[event] or nil
    local channelIndex = select(6, ...)
    if not secret(channelIndex) and type(channelIndex) == "number" then
        info.channelIndex = channelIndex
    end
    if Rule.shouldShowNormalized(event, info, settings) then
        -- No secret-valued argument is touched outside this protected display.
        Alerts.guardedDisplay(text, sender, guid, own == true, BN_EVENTS[event], Rule.chatType(event), info)
    end
end)

addon.SlashSubcommands = addon.SlashSubcommands or {}
addon.SlashSubcommands.alerts = function(rest)
    if (rest or ""):lower():match("^test") then
        Alerts.Test()
    else
        Alerts.SetEditing(not Alerts.IsEditing())
    end
end
