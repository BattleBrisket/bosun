local _, addon = ...
local Core = addon.Core

-- What /bosun cmd prints: each command with a very brief description.
addon.SlashCommands = {
    { "", "Open the callout editor" },
    { "cmd", "List these commands" },
    { "edit", "Open the callout editor" },
    { "settings", "Open the settings" },
    { "import", "Import callouts from an export string" },
    { "test [instance]", "Preview callouts in test mode" },
    { "alerts [test]", "Move alert windows, or show a test alert" },
    { "show | hide", "Show or hide the callout window" },
    { "lock | unlock", "Lock or unlock the callout window" },
    { "reset", "Move the callout window back to the centre" },
    { "resetusage", "Clear the marks on used callouts" },
    { "where", "Show the detected zone, group and content" },
}

-- Author testing and debugging commands. They still work, but /bosun cmd
-- leaves them out (see README for their use).
addon.HiddenSlashCommands = {
    log = true, debug = true, feasibility = true, securestatus = true,
    chattest = true, bossprobe = true, runprobe = true, preview = true,
}

function addon.PrintSlashCommands()
    addon.Print("commands (/bo works the same as /bosun):")
    for _, entry in ipairs(addon.SlashCommands) do
        local usage = entry[1] == "" and "/bosun" or "/bosun " .. entry[1]
        print("  |cffffd100" .. usage .. "|r — " .. entry[2])
    end
end

-- /bosun and /bo are the same command; with no options they open the editor.
SLASH_BOSUN1 = "/bosun"
SLASH_BOSUN2 = "/bo"
SlashCmdList.BOSUN = function(input)
    local window = addon.window
    local command, rest = (input or ""):match("^(%S*)%s*(.-)$")
    command = command:lower()
    if command == "" then command = "edit" end
    if command == "cmd" then addon.PrintSlashCommands(); return end
    -- A developer test panel whose buttons send test text to group chat.
    if command == "feasibility" then
        if addon.debug then addon.ShowFeasibility() else addon.Print("feasibility is a developer test: /bosun debug on first") end
        return
    end
    local subcommand = addon.SlashSubcommands and addon.SlashSubcommands[command]
    if subcommand then subcommand(rest); return end
    if not window then return end
    if command == "lock" then window:SetLocked(true)
    elseif command == "unlock" then window:SetLocked(false)
    elseif command == "reset" then addon.ResetWindowPosition(window)
    elseif command == "where" then addon.PrintWhere()
    elseif command == "resetusage" then Core.UsageState.reset(window.character); window:UpdateUsageDots(); addon.Print("usage indicators reset")
    elseif command == "log" then
        local action = rest:lower()
        BosunDB.settings = BosunDB.settings or {}
        if action == "on" or action == "off" then
            BosunDB.settings.debugLog = action == "on"
            addon.Print("debug log " .. action .. (action == "on" and " — reproduce the problem, then /reload so the log is saved" or ""))
            if action == "on" then
                if addon.pingProbe then addon.pingProbe:Show() end
                addon.Log("log on | build %s | addon %s | screen %sx%s | uiScale cvar=%s useUiScale=%s", tostring(select(4, GetBuildInfo())),
                    tostring(addon.version), tostring(GetScreenWidth()), tostring(GetScreenHeight()),
                    tostring(GetCVar and GetCVar("uiScale")), tostring(GetCVar and GetCVar("useUiScale")))
                if window.LogSnapshot then window.LogSnapshot("current") end
            end
        elseif action == "clear" then
            BosunDB.debugLog = {}
            addon.Print("debug log cleared")
        elseif action == "show" then
            addon.ShowLog()
        else
            addon.Print(("debug log is %s, %d lines. /bosun log on|off|show|clear"):format(
                addon.LogEnabled() and "on" or "off", #(BosunDB.debugLog or {})))
        end
    elseif command == "debug" then addon.debug = rest:lower() == "on"; addon.Print("debug " .. (addon.debug and "on" or "off"))
        -- Rebuild the catalog so skipped journal pages are printed now.
        if addon.debug and addon.JournalCatalog then addon.JournalCatalog.refresh() end
    elseif command == "securestatus" then
        addon.Print(("secure cooldown tokens active: %ss per callout/body and %ss between activations after cursor leave"):format(window.cooldownSeconds, window.intervalSeconds))
    elseif command == "preview" then
        BosunDB.settings = BosunDB.settings or {}
        if not BosunDB.settings.previewAliasNoted then
            addon.Print("Preview now opens test mode.")
            BosunDB.settings.previewAliasNoted = true
        end
        local instanceID
        if rest ~= "" and addon.Catalog.get(rest) then
            instanceID = rest
        elseif rest ~= "" then
            local shownID = rest:gsub("[|%c]", ""):sub(1, 40)
            addon.Print("Unknown instance id: " .. shownID)
        end
        if addon.OpenTestMode then addon.OpenTestMode(instanceID) end
    elseif command == "show" or command == "hide" then
        -- The window holds secure buttons, so it cannot be shown or hidden
        -- in combat; the choice is applied when combat ends.
        window.manualShown = command == "show"
        if InCombatLockdown() then
            window.pendingShown = command == "show"
            window.combatNote:Show()
        else
            window:ApplyManualShown(command == "show")
        end
    else
        local shown = command:gsub("[|%c]", ""):sub(1, 40)
        addon.Print("unknown command \"" .. shown .. "\" — /bosun cmd lists the commands")
    end
end
