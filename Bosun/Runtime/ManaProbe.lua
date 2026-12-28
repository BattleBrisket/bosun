local addonName, addon = ...

-- /bosun manaprobe: a diagnostic for a healer mana display. It records
-- which ways of showing the healer's mana and drinking the game accepts
-- before, during and after a Mythic+ key, and draws a test window, since an
-- accepted call does not prove anything appeared: only eyes can. Nothing else
-- reads it. Mana and buffs may be secret: they are only handed to the game,
-- and noted as "secret". Kept in BosunDB.manaProbe.

addon.SlashSubcommands = addon.SlashSubcommands or {}
if addon.IsForever then
    addon.SlashSubcommands.manaprobe = function() addon.Print("manaprobe is for Retail only") end
    return
end

local MAX_LINES, MAX_STATUS, MAX_DRINKS = 2000, 300, 40
local unpackValues = table.unpack or unpack
local secret = addon.IsSecret
local MANA = Enum and Enum.PowerType and Enum.PowerType.Mana or 0
local UNITS = { "player", "party1", "party2", "party3", "party4" }

-- Buffs named Drink, Refreshment or Food & Drink that restore mana, from the
-- game's spell data (wago.tools, December 2026): Midnight, mage food, The War
-- Within, then older. Others are learned by name while buffs are readable.
local DRINKS = { 1290929, 1291791, 1291831, 1291949, 1291950, 1291951, 1291952, 1291953, 1291954, 1291955,
    1269918, 1269919, 1277461, 1303338, 1286536, 1286537, 1232924, 1216439, 167152,
    452382, 452384, 452389, 460938, 462179, 470480, 192002, 430 }
local DRINK_NAME_IDS = { 430, 167152, 192002 }

-- The spec's levels, lowest first. A step curve switches exactly on a point,
-- so each level starts just above the break point below it.
local LEVELS = {
    { from = 0, label = "10%", color = { 1, 0.1, 0.1 }, pulse = 0.3 },
    { from = 0.1001, label = "25%", color = { 1, 0.5, 0.1 }, pulse = 0.8 },
    { from = 0.2501, label = "50%", color = { 1, 0.9, 0.1 } },
    { from = 0.5001, label = ">50%", color = { 0.2, 0.5, 1 } },
}

local PHASES = {
    "before key, outside", "before key, outside, combat", "before key, dungeon", "before key, dungeon, combat",
    "in key, between pulls", "in key, combat",
    "after key, dungeon", "after key, dungeon, combat", "after key, outside", "after key, outside, combat",
}
local BEFORE, DURING = "container made before the key", "container made in the key"

local events = CreateFrame("Frame")
local probe = { events = events }
addon.ManaProbe = probe

local recording, stopping, dirty = false, false, false
local phase, inKey = PHASES[1], false
local healer, frame, curves
local containers, attempted = {}, {}
local sounds, soundUnit, soundTested = {}, nil, false
local settling = 0
local drinkNames, aurasRefused

local function db()
    BosunDB = BosunDB or {}
    local saved = BosunDB.manaProbe or {}
    BosunDB.manaProbe = saved
    saved.log, saved.results, saved.drinks = saved.log or {}, saved.results or {}, saved.drinks or {}
    return saved
end

local function log(text)
    local lines = db().log
    lines[#lines + 1] = ("%s [%s] %s"):format(date and date("%H:%M:%S") or "?", phase, text)
    while #lines > MAX_LINES do table.remove(lines, 1) end
end

-- Keeps each different answer once per phase, so a check that runs several
-- times a second still leaves a short record.
local function note(check, status)
    local results = db().results
    results[check] = results[check] or {}
    local known = results[check][phase]
    if known and ((" / " .. known .. " / "):find(" / " .. status .. " / ", 1, true) or #known > MAX_STATUS) then return end
    results[check][phase] = known and known .. " / " .. status or status
    log(check .. ": " .. status)
end

local function pack(...) return { n = select("#", ...), ... } end

-- "ok" and the results, "missing", or "error: ..." with the game's words.
local function call(fn, ...)
    if type(fn) ~= "function" then return "missing" end
    local results = pack(pcall(fn, ...))
    if results[1] then return "ok", unpackValues(results, 2, results.n) end
    local failure = results[2]
    return "error: " .. (secret(failure) and "secret" or tostring(failure):gsub("[%c|]", " "):sub(1, 160))
end

local function method(object, name, ...)
    return call(function(...) return object[name](object, ...) end, ...)
end

-- For yes/no game calls: a secret or failed answer counts as no.
local function isTrue(fn, ...)
    local _, value = call(fn, ...)
    return not secret(value) and value == true
end

local function describe(status, value)
    if status ~= "ok" then return status end
    if secret(value) then return "secret" end
    return value == nil and "nothing returned" or "readable"
end

local function readPhase()
    inKey = isTrue(C_ChallengeMode and C_ChallengeMode.IsChallengeModeActive) and not db().keyDone
    local combat = InCombatLockdown()
    if inKey then return combat and "in key, combat" or "in key, between pulls" end
    return (db().keyDone and "after key, " or "before key, ")
        .. (isTrue(IsInInstance) and "dungeon" or "outside") .. (combat and ", combat" or "")
end

local function drinkIDs()
    local ids = {}
    for _, id in ipairs(DRINKS) do ids[id] = true end
    for id in pairs(db().drinks) do ids[id] = true end
    return ids
end

local function count(entries)
    local total = 0
    for _ in pairs(entries) do total = total + 1 end
    return total
end

local function checkAPIs()
    local missing = {}
    local function need(name, value) if value == nil then missing[#missing + 1] = name end end
    local curveUtil, auras, secrets, enum = C_CurveUtil or {}, C_UnitAuras or {}, C_Secrets or {}, Enum or {}
    need("UnitPowerPercent", UnitPowerPercent)
    need("CurveConstants.ScaleTo100", CurveConstants and CurveConstants.ScaleTo100)
    need("C_CurveUtil.CreateCurve", curveUtil.CreateCurve)
    need("C_CurveUtil.CreateColorCurve", curveUtil.CreateColorCurve)
    need("Enum.LuaCurveType", enum.LuaCurveType)
    need("C_UnitAuras.GetAuraDataByIndex", auras.GetAuraDataByIndex)
    need("C_UnitAuras.GetUnitAuraBySpellID", auras.GetUnitAuraBySpellID)
    need("C_UnitAuras.AddAuraSound", auras.AddAuraSound)
    need("C_UnitAuras.RemoveAuraSound", auras.RemoveAuraSound)
    need("Enum.UnitAuraSoundTrigger", enum.UnitAuraSoundTrigger)
    need("C_AuraContainerUtil", C_AuraContainerUtil)
    need("Enum.StatusBarTimerDirection", enum.StatusBarTimerDirection)
    need("C_Secrets.GetSpellAuraSecrecy", secrets.GetSpellAuraSecrecy)
    need("C_Secrets.ShouldUnitPowerBeSecret", secrets.ShouldUnitPowerBeSecret)
    note("APIs", #missing == 0 and "all present" or "missing " .. table.concat(missing, ", "))
end

local function findHealer()
    if isTrue(IsInRaid) then return nil end
    local unreadable
    for _, unit in ipairs(UNITS) do
        if isTrue(UnitExists, unit) then
            local _, role = call(UnitGroupRolesAssigned, unit)
            if secret(role) then unreadable = true
            elseif role == "HEALER" then return unit end
        end
    end
    return unreadable and healer or nil
end

-- The test window -----------------------------------------------------------

local function newBar(parent, width)
    local bar = CreateFrame("StatusBar", nil, parent)
    bar:SetSize(width, 16)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetStatusBarColor(0.2, 0.5, 1)
    local back = bar:CreateTexture(nil, "BACKGROUND")
    back:SetAllPoints()
    back:SetColorTexture(0, 0, 0, 0.6)
    return bar
end

local function buildFrame()
    frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    probe.frame = frame
    frame:SetSize(390, 270)
    frame:SetPoint("CENTER", 0, 180)
    frame:SetFrameStrata("HIGH")
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(self) if not InCombatLockdown() then self:StartMoving() end end)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
    frame:SetBackdropColor(0, 0, 0, 0.85)
    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", 12, -10)
    title:SetText("Bosun mana probe")
    frame.healer = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.healer:SetPoint("TOPRIGHT", -12, -12)

    local rows = 0
    local function row(text)
        local top = -34 - rows * 32
        rows = rows + 1
        local label = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOPLEFT", 12, top - 6)
        label:SetWidth(200)
        label:SetJustifyH("LEFT")
        label:SetText(rows .. ". " .. text)
        local holder = CreateFrame("Frame", nil, frame)
        holder:SetPoint("TOPLEFT", 216, top)
        holder:SetSize(160, 24)
        return holder
    end

    local holder = row("Mana bar")
    frame.bar = newBar(holder, 160)
    frame.bar:SetPoint("LEFT")
    frame.bar:SetMinMaxValues(0, 100)
    holder = row("Mana number")
    frame.number = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.number:SetPoint("LEFT")
    holder = row("Colored bar and number")
    frame.coloredBar = newBar(holder, 110)
    frame.coloredBar:SetPoint("LEFT")
    frame.coloredBar:SetMinMaxValues(0, 100)
    frame.coloredNumber = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    frame.coloredNumber:SetPoint("LEFT", frame.coloredBar, "RIGHT", 6, 0)
    holder = row("Level: one box lit")
    frame.lights = {}
    for index, level in ipairs(LEVELS) do
        -- The pulse moves the parent; the hidden opacity belongs to the child.
        local parent = CreateFrame("Frame", nil, holder)
        parent:SetSize(36, 18)
        parent:SetPoint("LEFT", (#LEVELS - index) * 40, 0)
        local light = parent:CreateTexture(nil, "ARTWORK")
        light:SetAllPoints()
        light:SetColorTexture(level.color[1], level.color[2], level.color[3], 1)
        light:SetAlpha(0)
        local text = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        text:SetPoint("CENTER", parent)
        text:SetText(level.label)
        if level.pulse then
            local pulse = parent:CreateAnimationGroup()
            pulse:SetLooping("BOUNCE")
            local fade = pulse:CreateAnimation("Alpha")
            fade:SetFromAlpha(1)
            fade:SetToAlpha(0.2)
            fade:SetDuration(level.pulse)
            pulse:Play()
        end
        frame.lights[index] = light
    end
    frame.before = row("Drinking, made before key")
    frame.during = row("Drinking, made in key")
    frame.any = row("Any buff, made before key")
end

local function buildCurves()
    curves = { lights = {} }
    note("curves", (call(function()
        local color = C_CurveUtil.CreateColorCurve()
        color:SetType(Enum.LuaCurveType.Step)
        for index, level in ipairs(LEVELS) do
            local r, g, b = unpackValues(level.color)
            color:AddPoint(level.from, CreateColor(r, g, b, 1))
            local light, above = C_CurveUtil.CreateCurve(), LEVELS[index + 1]
            light:SetType(Enum.LuaCurveType.Step)
            if index > 1 then light:AddPoint(0, 0) end
            light:AddPoint(level.from, 1)
            if above then light:AddPoint(above.from, 0) end
            curves.lights[index] = light
        end
        curves.color = color
    end)))
end

local function drawMana()
    if not healer then
        method(frame.bar, "SetValue", 0)
        method(frame.coloredBar, "SetValue", 0)
        method(frame.number, "SetText", "-")
        method(frame.coloredNumber, "SetText", "")
        for _, light in ipairs(frame.lights) do method(light, "SetAlpha", 0) end
        return
    end
    local status, percent = call(UnitPowerPercent, healer, MANA, false, CurveConstants and CurveConstants.ScaleTo100)
    note("mana percent", describe(status, percent))
    note("mana amount", describe(call(UnitPower, healer, MANA)))
    if status == "ok" and (secret(percent) or type(percent) == "number") then
        note("mana bar", (method(frame.bar, "SetValue", percent)))
        note("mana number", (method(frame.number, "SetFormattedText", "%.0f%%", percent)))
        method(frame.coloredBar, "SetValue", percent)
        method(frame.coloredNumber, "SetFormattedText", "%.0f%%", percent)
    else
        -- Never leave an old number on screen.
        method(frame.bar, "SetValue", 0)
        method(frame.coloredBar, "SetValue", 0)
        method(frame.number, "SetText", "-")
        method(frame.coloredNumber, "SetText", "-")
    end
    if not curves.color then return end
    local colorStatus, color = call(UnitPowerPercent, healer, MANA, false, curves.color)
    if colorStatus == "ok" and secret(color) then colorStatus = "the color object itself is secret"
    elseif colorStatus == "ok" then
        colorStatus = call(function()
            frame.coloredBar:SetStatusBarColor(color:GetRGB())
            frame.coloredNumber:SetTextColor(color:GetRGB())
        end)
    end
    note("color curve", colorStatus)
    for index, light in ipairs(frame.lights) do
        local lightStatus, alpha = call(UnitPowerPercent, healer, MANA, false, curves.lights[index])
        if lightStatus == "ok" then lightStatus = method(light, "SetAlpha", alpha) end
        note("opacity curve", lightStatus)
    end
end

-- Drinking ------------------------------------------------------------------

-- The game hides drinks by spell, so ask which are exempt.
local function checkSecrecy()
    local never = Enum and Enum.SecrecyLevel and Enum.SecrecyLevel.NeverSecret
    local exempt = {}
    for id in pairs(drinkIDs()) do
        local status, level = call(C_Secrets and C_Secrets.GetSpellAuraSecrecy, id)
        if status ~= "ok" then note("drinks never hidden", status); return end
        if not secret(level) and never ~= nil and level == never then exempt[#exempt + 1] = id end
    end
    table.sort(exempt)
    note("drinks never hidden", #exempt > 0 and table.concat(exempt, ", ") or "none")
end

local function isDrinkName(name)
    if not drinkNames then
        drinkNames = {}
        for _, id in ipairs(DRINK_NAME_IDS) do
            local _, localized = call(C_Spell and C_Spell.GetSpellName, id)
            if not secret(localized) and type(localized) == "string" then drinkNames[localized] = true end
        end
    end
    return drinkNames[name] == true
end

local function scanUnit(unit)
    local readable, hidden, known = 0, 0, drinkIDs()
    for index = 1, 40 do
        local status, aura = call(C_UnitAuras and C_UnitAuras.GetAuraDataByIndex, unit, index, "HELPFUL")
        if status ~= "ok" then return status end
        if not secret(aura) and aura == nil then break end
        local id, name
        if not secret(aura) then id, name = aura.spellId, aura.name end
        if secret(aura) or secret(id) or secret(name) then
            hidden = hidden + 1
        else
            readable = readable + 1
            local drinks = db().drinks
            if type(id) == "number" and type(name) == "string" and (known[id] or isDrinkName(name)) then
                note("drink buff read", id .. " " .. name)
                if not drinks[id] and count(drinks) < MAX_DRINKS then
                    drinks[id] = name
                    dirty = true
                end
            end
        end
    end
    if hidden > 0 then return readable > 0 and "partly secret" or "secret" end
    return readable > 0 and "readable" or "nothing returned"
end

local function scanAuras()
    -- A refused read is not repeated until the phase changes.
    if aurasRefused == phase then return end
    for _, unit in ipairs(UNITS) do
        if isTrue(UnitExists, unit) then
            local status = scanUnit(unit)
            if unit == healer then note("healer's buffs", status) end
            if status == "missing" or status:find("^error") then
                note("buff list", status)
                aurasRefused = phase
                break
            end
        end
    end
    if not healer then return end
    -- Nothing returned may mean hidden or not drinking, so it is not noted.
    for id in pairs(drinkIDs()) do
        local status, aura = call(C_UnitAuras and C_UnitAuras.GetUnitAuraBySpellID, healer, id)
        if status ~= "ok" then note("drink by spell ID", status); break end
        if secret(aura) then note("drink by spell ID", "secret")
        elseif aura ~= nil then note("drink by spell ID", "found " .. id) end
    end
end

-- Addons may lose access to the button once buffs are secret, so everything
-- on it is set up in this callback.
local function prepareButton(check, holder, word, button)
    button:SetSize(160, 22)
    button:ClearAllPoints()
    button:SetPoint("LEFT", holder, "LEFT")
    method(button, "EnableMouse", false)
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(22, 22)
    icon:SetPoint("LEFT")
    local bar = newBar(button, 132)
    bar:SetPoint("LEFT", icon, "RIGHT", 4, 0)
    local text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("LEFT", 4, 0)
    text:SetText(word)
    local time = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    time:SetPoint("RIGHT", -4, 0)
    note(check, ("icon %s, bar %s, time %s"):format((method(button, "SetIcon", icon)),
        (method(button, "SetDurationBar", bar, { direction = Enum.StatusBarTimerDirection.RemainingTime })),
        (method(button, "SetDurationText", time))))
end

local function addSlot(container, check, key, holder, word, filters)
    local prepared
    local status = method(container, "AddAuraSlot", key, "HELPFUL", {
        candidateFilters = filters,
        -- The game swallows errors raised in here, so they are noted.
        initializeFrame = function(button)
            prepared = call(prepareButton, check, holder, word, button)
            if prepared ~= "ok" then note(check, prepared) end
        end,
    })
    if status == "ok" and not prepared then status = "no button was made" end
    note(check, "slot " .. key .. " " .. status)
end

local function makeContainer(check)
    attempted[check] = true
    local status, container = call(CreateFrame, "AuraContainer", nil, frame, "CustomAuraContainerTemplate")
    if status ~= "ok" or container == nil then
        note(check, "create " .. (status == "ok" and "returned nothing" or status))
        return
    end
    note(check, "create ok")
    containers[check] = { frame = container, drinks = count(db().drinks) }
    method(container, "SetAllPoints", frame)
    local before = check == BEFORE
    addSlot(container, check, "drink", before and frame.before or frame.during, "Drinking", { includeSpellIDs = drinkIDs() })
    -- Tells a container that shows nothing from a drink missing in the list.
    if before then addSlot(container, check, "any", frame.any, "Buff") end
end

-- Only what changed is touched: a container made before the key must reach
-- the key untouched, or it would not answer the question.
local function syncContainer(check, entry)
    if entry.unit ~= healer then
        entry.unit = healer
        local status = "ok"
        if healer then status = method(entry.frame, "SetUnit", healer) end
        note(check, (healer and "unit " or "no unit ") .. status)
        note(check, "enable " .. method(entry.frame, "SetEnabled", healer ~= nil))
    end
    local drinks = count(db().drinks)
    if entry.drinks ~= drinks then
        entry.drinks = drinks
        note(check, "drink list " .. method(entry.frame, "SetAuraSlotCandidateFilters", "drink", { includeSpellIDs = drinkIDs() }))
    end
end

local function removeSounds()
    for _, id in pairs(sounds) do call(C_UnitAuras and C_UnitAuras.RemoveAuraSound, id) end
    sounds, soundUnit = {}, nil
end

local function addSound(spellID, trigger, file)
    local triggers = Enum and Enum.UnitAuraSoundTrigger
    local status, id = call(C_UnitAuras and C_UnitAuras.AddAuraSound, triggers and triggers[trigger], {
        unitToken = healer, spellID = spellID, outputChannel = "Master", throttleSeconds = 1,
        soundFileName = "Interface\\AddOns\\" .. addonName .. "\\Media\\Sounds\\" .. file .. ".ogg",
    })
    if status == "ok" and not secret(id) and type(id) == "number" then return id end
    return nil, status == "ok" and "refused" or status
end

local function syncSounds()
    if soundUnit ~= healer then removeSounds() end
    soundUnit = healer
    if not healer then return end
    local added, failed, reason = 0, 0, nil
    for spellID in pairs(drinkIDs()) do
        for trigger, file in pairs({ Added = "ping", Removed = "chime" }) do
            local key = trigger .. spellID
            if not sounds[key] then
                local id, failure = addSound(spellID, trigger, file)
                sounds[key] = id
                if id then added = added + 1 else failed, reason = failed + 1, failure end
            end
        end
    end
    if added > 0 then note("sounds", added .. " registered") end
    if failed > 0 then note("sounds", failed .. " not registered: " .. reason) end
    if inKey and not soundTested then
        -- The sounds from before the key stay; this one is only a trial.
        soundTested = true
        local id, failure = addSound(DRINKS[1], "Added", "ping")
        note("sound made in the key", id and "registered" or failure)
        if id then call(C_UnitAuras.RemoveAuraSound, id) end
    end
end

local function setup()
    if not dirty or settling > 0 then return end
    if InCombatLockdown() then
        note("containers and sounds", "skipped: combat")
        return
    end
    dirty = false
    frame:Show()
    local wanted = inKey and DURING or not db().keyDone and BEFORE or nil
    if healer and wanted and not attempted[wanted] then makeContainer(wanted) end
    for check, entry in pairs(containers) do syncContainer(check, entry) end
    syncSounds()
end

-- Running -------------------------------------------------------------------

local function update()
    local wasInKey, before = inKey, phase
    phase = readPhase()
    if inKey ~= wasInKey then
        dirty, soundTested = true, false
        -- The key's limits start only after its start event is over; anything
        -- made before that would not have been made under them.
        settling = inKey and 3 or 0
    end
    if phase ~= before then checkSecrecy() end
    local found = findHealer()
    if found ~= healer then
        healer, dirty = found, true
    end
    note("healer", healer == "player" and "you" or healer and "a party member" or "none")
    if healer then
        local status, hides = call(C_Secrets and C_Secrets.ShouldUnitPowerBeSecret, healer, MANA)
        note("game says mana is hidden", status ~= "ok" and status or secret(hides) and "secret" or tostring(hides))
        local _, name = call(UnitName, healer)
        method(frame.healer, "SetText", name)
    else
        frame.healer:SetText("No healer in your party")
    end
    setup()
end

local function guarded(fn, ...)
    local status = call(fn, ...)
    if status ~= "ok" then note("probe", status) end
end

local sinceDraw, sinceUpdate = 0, 0
local function onUpdate(_, elapsed)
    if not recording then return end
    sinceDraw, sinceUpdate = sinceDraw + elapsed, sinceUpdate + elapsed
    if sinceUpdate >= 1 then
        sinceUpdate = 0
        settling = math.max(0, settling - 1)
        guarded(update)
        guarded(scanAuras)
    end
    if sinceDraw >= 0.2 then
        sinceDraw = 0
        guarded(drawMana)
    end
end

local RECORDED = { "CHALLENGE_MODE_START", "CHALLENGE_MODE_COMPLETED", "CHALLENGE_MODE_RESET", "PLAYER_REGEN_DISABLED",
    "PLAYER_REGEN_ENABLED", "GROUP_ROSTER_UPDATE", "PLAYER_LOGOUT" }

local function start()
    recording, stopping, dirty = true, false, true
    db().recording = true
    for _, event in ipairs(RECORDED) do addon.RegisterEventSafe(events, event) end
    if not frame then
        buildFrame()
        frame:SetScript("OnUpdate", onUpdate)
    end
    phase = readPhase()
    aurasRefused = nil
    checkAPIs()
    checkSecrecy()
    if not curves then buildCurves() end
    guarded(update)
    guarded(drawMana)
end

-- Off waits for combat to end before it touches the containers or the window.
local function finish()
    if InCombatLockdown() then stopping = true; return false end
    stopping, healer = false, nil
    for check, entry in pairs(containers) do syncContainer(check, entry) end
    removeSounds()
    if frame then frame:Hide() end
    for _, event in ipairs(RECORDED) do events:UnregisterEvent(event) end
    return true
end

local function onEvent(event)
    if event == "PLAYER_LOGIN" then
        -- Recording survives a /reload. The key's state may not be known yet.
        local saved = BosunDB and BosunDB.manaProbe
        if saved and saved.recording then
            C_Timer.After(3, function() if db().recording then guarded(start) end end)
        end
    elseif event == "PLAYER_LOGOUT" then
        -- Sounds may outlive a reload, and their IDs would be lost.
        removeSounds()
    elseif stopping then
        if event == "PLAYER_REGEN_ENABLED" then finish() end
    elseif recording then
        if event == "CHALLENGE_MODE_START" then db().keyDone = nil
        elseif event == "CHALLENGE_MODE_COMPLETED" then db().keyDone = true end
        update()
        if event ~= "GROUP_ROSTER_UPDATE" then log(event) end
    end
end

events:RegisterEvent("PLAYER_LOGIN")
events:SetScript("OnEvent", function(_, event) guarded(onEvent, event) end)

-- "secret (before key, outside; in key, combat)", for the given checks.
local function answers(check)
    local results, parts, phasesOf = db().results[check] or {}, {}, {}
    for _, name in ipairs(PHASES) do
        local status = results[name]
        if status and not phasesOf[status] then
            phasesOf[status] = {}
            parts[#parts + 1] = status
        end
        if status then table.insert(phasesOf[status], name) end
    end
    for index, status in ipairs(parts) do parts[index] = status .. " (" .. table.concat(phasesOf[status], "; ") .. ")" end
    return #parts > 0 and table.concat(parts, "; ") or "not recorded"
end

local function summary()
    local drinks = {}
    for id, name in pairs(db().drinks) do drinks[#drinks + 1] = id .. " " .. name end
    table.sort(drinks)
    return {
        "1. Healer's mana: " .. answers("mana percent"),
        "2. Drinks seen: " .. (#drinks > 0 and table.concat(drinks, ", ") or "none") .. ". Never hidden: " .. answers("drinks never hidden"),
        "3. Container before the key: " .. answers(BEFORE),
        "    Container in the key: " .. answers(DURING),
        "4. Sounds: " .. answers("sounds") .. ". Made in the key: " .. answers("sound made in the key"),
        "5. Color: " .. answers("color curve") .. ". Opacity: " .. answers("opacity curve"),
    }
end

local STEPS = {
    "1. Before the key, with your party formed: ask the healer to drink once. Drag the test window where you can see it.",
    "2. Look: rows 1-4 should follow the healer's mana, and row 5 should show an icon, a shrinking bar and a time while they drink.",
    "3. In the key, between two pulls: ask the healer to drink again. See which of rows 5, 6 and 7 show it, and listen for a ping at the start and a chime at the end. Do not /reload in the key.",
    "4. Save what you saw: /bosun manaprobe mark row 5 worked, heard the ping",
    "5. After the key: /bosun manaprobe show, then off, then /reload to save it.",
}

addon.SlashSubcommands.manaprobe = function(rest)
    local action, text = (rest or ""):match("^%s*(%S*)%s*(.-)%s*$")
    action = action:lower()
    if action == "on" then
        db().keyDone = nil
        start()
        log("on")
        addon.Print("mana probe on (it stays on across /reload):")
        for _, step in ipairs(STEPS) do print("  " .. step) end
        if InCombatLockdown() then print("  You are in combat: the drinking rows are added when it ends.") end
    elseif action == "off" then
        log("off")
        recording = false
        db().recording = nil
        addon.Print(finish() and "mana probe off; /reload saves it" or "mana probe off; its window closes when combat ends")
    elseif action == "show" then
        local lines = summary()
        addon.Print("mana probe:")
        for _, line in ipairs(lines) do print("  " .. line) end
        lines[#lines + 1] = ""
        for _, line in ipairs(db().log) do lines[#lines + 1] = line end
        addon.ShowLog(lines, "Bosun mana probe")
    elseif action == "clear" then
        local saved = db()
        saved.log, saved.results, saved.drinks = {}, {}, {}
        addon.Print("mana probe log cleared")
    elseif action == "mark" and text ~= "" then
        log("MARK " .. text:gsub("[%c|]", " "):sub(1, 200))
        addon.Print("mana probe: noted")
    else
        addon.Print("/bosun manaprobe on|off|show|clear|mark <what you saw>")
    end
end
