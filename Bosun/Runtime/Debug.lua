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
    for _, event in ipairs({ "PING_SYSTEM_ERROR", "CHAT_MSG_PING" }) do pcall(probe.RegisterEvent, probe, event) end
end
