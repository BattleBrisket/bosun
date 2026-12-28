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
    { "open [name | auto]", "Open a collection, or go back to automatic" },
    { "show | hide", "Show or hide the callout window" },
    { "toggle", "Show the callout window if it is hidden, or hide it" },
    { "minimap", "Show or hide the minimap button" },
    { "lock | unlock", "Lock or unlock the callout window" },
    { "reset", "Move the callout window back to the centre" },
    { "resetusage", "Clear the marks on used callouts" },
    { "where", "Show the detected zone, group and content" },
    { "report", "Open a bug report to copy, without names or messages" },
}

-- Retail only: Forever has no teammates' specs or talents to summarize.
if not addon.IsForever then
    table.insert(addon.SlashCommands, #addon.SlashCommands, { "comp", "Summarize what your group can do, for group filters" })
end

-- Author testing and debugging commands. They still work, but /bosun cmd
-- leaves them out (see README for their use).
addon.HiddenSlashCommands = {
    log = true, debug = true, feasibility = true, securestatus = true,
    chattest = true, bossprobe = true, runprobe = true, manaprobe = true, preview = true,
}

function addon.PrintSlashCommands()
    addon.Print("commands (/bo works the same as /bosun):")
    for _, entry in ipairs(addon.SlashCommands) do
        local usage = entry[1] == "" and "/bosun" or "/bosun " .. entry[1]
        print("  |cffffd100" .. usage .. "|r — " .. entry[2])
    end
end

-- The collections at the cursor, for /bosun open and the key binding.
function addon.OpenCollectionMenu()
    local window = addon.window
    if window and not window:OpenCollectionMenu() then
        addon.Print("no collections yet: tick \"Collections (open by hand)\" in a group's Show in menu")
    end
end

-- /bosun open: a menu of the collections, or the one whose name matches the
-- text: exactly, else by its start, else anywhere in it.
local function openCollection(window, text)
    text = text:match("^%s*(.-)%s*$")
    local wanted = text:lower()
    if wanted == "auto" then window:SetManualScope("auto"); return end
    if wanted == "" then addon.OpenCollectionMenu(); return end
    local exact, prefix, inside = {}, {}, {}
    for _, group in ipairs(window:Collections()) do
        local name = group.name:lower()
        local at = name:find(wanted, 1, true)
        if name == wanted then exact[#exact + 1] = group end
        if at == 1 then prefix[#prefix + 1] = group end
        if at then inside[#inside + 1] = group end
    end
    local matches = #exact > 0 and exact or #prefix > 0 and prefix or inside
    if #matches == 1 then
        window:SetManualScope("collection:" .. matches[1].id)
    elseif #matches == 0 then
        addon.Print("no collection matches \"" .. text:gsub("[|%c]", "") .. "\"")
    else
        local names = {}
        for index, group in ipairs(matches) do names[index] = group.name end
        addon.Print("several collections match: " .. table.concat(names, ", "))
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
    if command == "report" then addon.ShowLog(addon.BugReport(), "Bosun bug report"); return end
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
    elseif command == "open" then openCollection(window, rest)
    elseif command == "comp" and not addon.IsForever then addon.GroupInfo.PrintSummary()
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
        window:SetPanelShown(command == "show")
    elseif command == "toggle" then window:TogglePanel()
    elseif command == "minimap" then
        local hide = not addon.Launcher.Settings().hide
        addon.Launcher.SetHidden(hide)
        addon.Print(hide and "minimap button hidden; /bosun minimap brings it back" or "minimap button shown")
    else
        local shown = command:gsub("[|%c]", ""):sub(1, 40)
        addon.Print("unknown command \"" .. shown .. "\" — /bosun cmd lists the commands")
    end
end
