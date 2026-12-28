local addonName, addon = ...
local Core = addon.Core

-- Diagnostics: the log viewer, /bosun where, and the ping probe.

-- A copyable view of a saved log.  The optional list/title keeps debug-log
-- callers unchanged while letting the chat probe stay separate.
function addon.ShowLog(entries, titleText)
    entries = entries or BosunDB.debugLog or {}
    titleText = titleText or "Bosun debug log"
    local frame = addon.logFrame
    if not frame then
        frame = CreateFrame("Frame", addonName .. "LogFrame", UIParent, "BackdropTemplate")
        frame:SetSize(760, 460)
        frame:SetPoint("CENTER")
        frame:SetFrameStrata("DIALOG")
        frame:SetMovable(true)
        frame:EnableMouse(true)
        frame:RegisterForDrag("LeftButton")
        frame:SetScript("OnDragStart", frame.StartMoving)
        frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
        frame:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
        frame:SetBackdropColor(0, 0, 0, 0.95)
        tinsert(UISpecialFrames, frame:GetName())
        local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        title:SetPoint("TOPLEFT", 14, -12)
        frame.title = title
        local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -2, -2)
        local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 14, -36)
        scroll:SetPoint("BOTTOMRIGHT", -32, 14)
        local box = CreateFrame("EditBox", nil, scroll)
        box:SetMultiLine(true)
        box:SetAutoFocus(false)
        box:SetFontObject("ChatFontSmall")
        box:SetWidth(700)
        box:SetScript("OnEscapePressed", function() frame:Hide() end)
        scroll:SetScrollChild(box)
        frame.box = box
        addon.logFrame = frame
    end
    frame.title:SetText(titleText .. " — Ctrl+A, Ctrl+C to copy")
    frame.box:SetText(table.concat(entries, "\n"))
    frame:Show()
    frame.box:SetFocus()
    frame.box:HighlightText()
end

-- /bosun where: what the addon detects here, for diagnosing why a
-- callout does or does not show or send.
function addon.PrintWhere()
    local window = addon.window
    local name, instanceType, difficultyID, difficultyName, _, _, _, instanceID = GetInstanceInfo()
    addon.Print(("instance: %s | type=%s | difficulty=%s (%s) | instanceID=%s"):format(
        tostring(name), tostring(instanceType), tostring(difficultyName), tostring(difficultyID), tostring(instanceID)))
    local context = window and window.context or addon.PlayerContext()
    addon.Print(("matched as: %s | content=%s | group content=%s | role=%s"):format(
        tostring(context.instanceID), tostring(context.contentType), tostring(context.groupContent), tostring(context.role)))
    local groupContext = addon.SendContext()
    local channel = Core.Channel.decide(groupContext)
    addon.Print(("group: home=%s instance=%s raid=%s -> sends to %s"):format(
        tostring(IsInGroup(LE_PARTY_CATEGORY_HOME)), tostring(groupContext.instanceGroup), tostring(groupContext.raid), tostring(channel or "nothing")))
    if not window then return end
    local shown = {}
    for _, message in ipairs(window.messages or {}) do shown[message.id] = true end
    for _, message in ipairs(window.store:list()) do
        if message.scope.kind == "instance" and message.kind ~= "separator" then
            local here = tostring(message.scope.instanceID) == tostring(context.instanceID)
            if here or tostring(message.scope.instanceID):find("^name:") or tostring(message.scope.instanceID):find("^challenge:") then
                addon.Print(("  %s -> %s%s"):format(message.label, tostring(message.scope.instanceID),
                    here and (shown[message.id] and " (shown)" or " (filtered out)") or " (old ID, not migrated)"))
            end
        end
    end
end

-- Ping spam probe (with /bosun log on). The game reports ping lockouts
-- through C_Ping.GetCooldownInfo(); record when each starts and ends, plus
-- ping errors and (when pings are shown in chat) each ping, so the lockout
-- rules can be measured.
do
    local probe = CreateFrame("Frame")
    addon.pingProbe = probe
    local active, lastEnd, elapsed = false, nil, 0
    probe:SetScript("OnUpdate", function(self, delta)
        -- Polls only while logging is on (/bosun log on shows it again).
        if not addon.LogEnabled() then self:Hide(); return end
        elapsed = elapsed + delta
        if elapsed < 0.05 then return end
        elapsed = 0
        if not (addon.LogEnabled() and C_Ping and C_Ping.GetCooldownInfo) then return end
        local ok, info = pcall(C_Ping.GetCooldownInfo)
        if not ok or type(info) ~= "table" then return end
        local nowMs = GetTime() * 1000
        local running = info.endTimeMs and nowMs < info.endTimeMs
        if running and (not active or info.endTimeMs ~= lastEnd) then
            addon.Log("ping lockout started: start=%.0f end=%.0f length=%.0fms (seen %.0fms after start)",
                info.startTimeMs or -1, info.endTimeMs, info.endTimeMs - (info.startTimeMs or info.endTimeMs), nowMs - (info.startTimeMs or nowMs))
            active, lastEnd = true, info.endTimeMs
        elseif active and not running then
            addon.Log("ping lockout ended (end=%.0f, now=%.0f)", lastEnd or -1, nowMs)
            active = false
        end
    end)
    probe:SetScript("OnEvent", function(_, event, ...)
        if not addon.LogEnabled() then return end
        if event == "PING_SYSTEM_ERROR" then
            addon.Log("ping error: %s", tostring((...)))
        else
            local text, sender = ...
            if issecretvalue and (issecretvalue(text) or issecretvalue(sender)) then return end
            addon.Log("%s: %s | %s", event, tostring(sender), tostring(text))
        end
    end)
    -- Registering an event this client does not have would error.
    for _, event in ipairs({ "PING_SYSTEM_ERROR", "CHAT_MSG_PING" }) do addon.RegisterEventSafe(probe, event) end
end

-- /bosun report: what a bug report needs, to paste into a public issue. It
-- never holds names (character, realm, guild, layout, group) or anything the
-- player wrote; tools/loadcheck.lua checks that.
local ROLE_CODES = { TANK = "T", HEALER = "H", DAMAGER = "D" }

-- One player as class.spec and role: 6.250T is a Blood Death Knight tanking.
-- 0 is a class or spec Bosun does not know (yet), - is no role.
local function playerCode(player)
    return ("%d.%d%s"):format(tonumber(player.classID) or 0, tonumber(player.specID) or 0, ROLE_CODES[player.role] or "-")
end

-- The others, sorted so the group's order does not show; 8.64Dx3 is three alike.
local function groupCode(members)
    local codes, counts = {}, {}
    for _, member in ipairs(members or {}) do
        local code = playerCode(member)
        if not counts[code] then codes[#codes + 1] = code end
        counts[code] = (counts[code] or 0) + 1
    end
    table.sort(codes)
    for index, code in ipairs(codes) do
        if counts[code] > 1 then codes[index] = code .. "x" .. counts[code] end
    end
    return #codes > 0 and table.concat(codes, " ") or "none"
end

function addon.BugReport()
    local lines = {}
    local function show(value)
        if addon.IsSecret(value) then return "secret" end
        if value == nil then return "none" end
        if type(value) == "boolean" then return value and "yes" or "no" end
        if type(value) == "number" and value % 1 ~= 0 then return ("%.2f"):format(value) end
        return tostring(value)
    end
    -- One part that fails says so; the others still help.
    local function add(title, read)
        -- Values may be nil, so the count has to come from select.
        local function pack(...) return select("#", ...), { ... } end
        local count, values = pack(pcall(read))
        local parts = {}
        if values[1] then
            for index = 2, count, 2 do parts[#parts + 1] = values[index] .. " " .. show(values[index + 1]) end
        else
            parts[1] = "unknown (" .. show(values[2]) .. ")"
        end
        lines[#lines + 1] = title .. ": " .. table.concat(parts, ", ")
    end
    local window = addon.window
    local context = {}
    pcall(function() context = addon.PlayerContext() end)

    add("Version", function()
        local game, build, _, interface = GetBuildInfo()
        return "Bosun", addon.version, addon.IsForever and "WoW Forever" or "Retail", game .. "." .. build,
            "interface", interface, "language", GetLocale()
    end)
    add("Comp", function() return "me", playerCode(context), "others", groupCode(context.party) end)
    add("Where", function()
        local name, kind, difficultyID, difficulty, _, _, _, instanceID = GetInstanceInfo()
        return "instance", name, "ID", instanceID, "type", kind, "difficulty", difficulty, "difficulty ID", difficultyID,
            "matched as", context.instanceID or false, "content", context.contentType or false
    end)
    add("Now", function()
        return "in combat", InCombatLockdown() and true or false, "in a Mythic+ key", context.mythicPlus or false,
            "in a raid boss fight", context.raidBoss or false
    end)
    add("Group", function()
        local group = addon.SendContext()
        return "members", GetNumGroupMembers and GetNumGroupMembers() or false, "raid", group.raid or false,
            "instance group", group.instanceGroup or false, "sends to", Core.Channel.decide(group) or "nothing"
    end)
    add("Callouts", function()
        local total, on = 0, 0
        for _, message in ipairs(window.store:list()) do
            if message.kind ~= "separator" then
                total = total + 1
                if message.enabled ~= false then on = on + 1 end
            end
        end
        return "saved", total, "enabled", on, "listed now", #window.messages
    end)
    add("Panel", function()
        return "shown", window:IsShown() and true or false, "reason to hide", window.hiddenReason, "locked", window.locked or false,
            "scale", window:GetScale(), "UI scale", UIParent:GetScale(), "repeat limits", show(window.cooldownSeconds) .. " and " .. show(window.intervalSeconds) .. " seconds"
    end)
    add("Alerts", function() return "on", addon.Alerts.Settings().enabled or false end)

    local addons = {}
    pcall(function()
        for index = 1, C_AddOns.GetNumAddOns() do
            local name = C_AddOns.GetAddOnInfo(index)
            if name ~= addonName and C_AddOns.IsAddOnLoaded(index) then addons[#addons + 1] = name end
        end
    end)
    lines[#lines + 1] = ("Other addons (%d): %s"):format(#addons, table.concat(addons, ", "))
    return lines
end
