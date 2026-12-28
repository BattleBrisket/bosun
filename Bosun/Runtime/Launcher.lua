local _, addon = ...

-- Ways to reach the panel while it is hidden: a minimap button, the game's
-- addon compartment, and a key binding (Bindings.xml).
local Launcher = {}
addon.Launcher = Launcher

local DEFAULT_ANGLE = 200 -- degrees, counterclockwise from the right
local EDGE_GAP = 5
-- WoW's Lua 5.1 has math.atan2; newer Lua folds it into math.atan.
local atan2 = math.atan2 or math.atan

-- Which corners of the minimap are round, for the shapes minimap addons
-- report through GetMinimapShape: bottom right, bottom left, top right, top
-- left. Any other shape counts as round.
local ROUND_CORNERS = {
    ["SQUARE"] = { false, false, false, false },
    ["CORNER-TOPLEFT"] = { false, false, false, true },
    ["CORNER-TOPRIGHT"] = { false, false, true, false },
    ["CORNER-BOTTOMLEFT"] = { false, true, false, false },
    ["CORNER-BOTTOMRIGHT"] = { true, false, false, false },
    ["SIDE-LEFT"] = { false, true, false, true },
    ["SIDE-RIGHT"] = { true, false, true, false },
    ["SIDE-TOP"] = { false, false, true, true },
    ["SIDE-BOTTOM"] = { true, true, false, false },
    ["TRICORNER-TOPLEFT"] = { false, true, true, true },
    ["TRICORNER-TOPRIGHT"] = { true, false, true, true },
    ["TRICORNER-BOTTOMLEFT"] = { true, true, false, true },
    ["TRICORNER-BOTTOMRIGHT"] = { true, true, true, false },
}

-- Account-wide: { angle, hide }, with unusable saved values replaced.
function Launcher.Settings()
    BosunDB.settings = BosunDB.settings or {}
    local saved = BosunDB.settings.minimap
    if type(saved) ~= "table" then
        saved = {}
        BosunDB.settings.minimap = saved
    end
    local angle = saved.angle
    -- The range check also turns away NaN and infinity.
    if type(angle) ~= "number" or not (angle >= 0 and angle <= 360) then saved.angle = DEFAULT_ANGLE end
    saved.hide = saved.hide == true
    return saved
end

local function place()
    local radians = math.rad(Launcher.Settings().angle)
    local x, y = math.cos(radians), math.sin(radians)
    local corners = ROUND_CORNERS[GetMinimapShape and GetMinimapShape() or "ROUND"]
    if corners and not corners[(x < 0 and 2 or 1) + (y > 0 and 2 or 0)] then
        -- Out to the side of the square instead of the circle.
        local reach = math.max(math.abs(x), math.abs(y))
        x, y = x / reach, y / reach
    end
    local button = Launcher.button
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x * (Minimap:GetWidth() / 2 + EDGE_GAP), y * (Minimap:GetHeight() / 2 + EDGE_GAP))
end

local function followCursor()
    local centerX, centerY = Minimap:GetCenter()
    if not centerX then return end
    local scale = Minimap:GetEffectiveScale()
    local x, y = GetCursorPosition()
    Launcher.Settings().angle = math.deg(atan2(y / scale - centerY, x / scale - centerX)) % 360
    place()
end

local function onClick(owner, mouseButton)
    local window = addon.window
    if not window then return end
    if mouseButton == "RightButton" then window:OpenScopeMenu(owner) else window:TogglePanel() end
end

local function showTooltip(owner, movable)
    GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
    GameTooltip:SetText("Bosun")
    local window = addon.window
    local open = window and window:CollectionID()
    for _, group in ipairs(open and window:Collections() or {}) do
        if group.id == open then GameTooltip:AddLine("Open collection: " .. group.name, 1, 0.55, 0.15) end
    end
    GameTooltip:AddLine("Left-click to show or hide the callout panel", 0.8, 0.8, 0.8)
    GameTooltip:AddLine("Right-click to choose which callouts to show", 0.8, 0.8, 0.8)
    if movable then GameTooltip:AddLine("Drag to move this button", 0.8, 0.8, 0.8) end
    GameTooltip:Show()
end

function Launcher.SetHidden(hide)
    Launcher.Settings().hide = hide
    if Launcher.button then Launcher.button:SetShown(not hide) end
    -- The settings page may be open while /bosun minimap changes this.
    local check = addon.Editor and addon.Editor.minimapButtonCheck
    if check then check.refresh() end
    if addon.RefreshOptionsPage then addon.RefreshOptionsPage() end
end

-- Called once the saved variables are ready.
function Launcher.Create()
    if Launcher.button or not Minimap then return end
    local button = CreateFrame("Button", "BosunMinimapButton", Minimap)
    Launcher.button = button
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    -- The ring's art is off-center in its texture, and Retail redrew it a
    -- little smaller.
    local retail = WOW_PROJECT_ID == WOW_PROJECT_MAINLINE
    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    if retail then icon:SetPoint("CENTER") else icon:SetPoint("TOPLEFT", 6, -5) end
    icon:SetTexture("Interface\\AddOns\\Bosun\\Media\\Icon")
    local mask = button:CreateMaskTexture()
    mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetAllPoints(icon)
    icon:AddMaskTexture(mask)
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(retail and 50 or 53, retail and 50 or 53)
    border:SetPoint("TOPLEFT")

    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")
    -- The mouse-up that ends a drag is not a click, whichever of the two
    -- scripts runs first; the next press starts afresh.
    local dragged = false
    button:SetScript("OnMouseDown", function() dragged = false end)
    button:SetScript("OnDragStart", function(self)
        dragged = true
        GameTooltip:Hide()
        self:SetScript("OnUpdate", followCursor)
    end)
    local function stopDrag(self) self:SetScript("OnUpdate", nil) end
    button:SetScript("OnDragStop", stopDrag)
    button:SetScript("OnHide", stopDrag)
    button:SetScript("OnClick", function(self, mouseButton)
        if not dragged then onClick(self, mouseButton) end
    end)
    button:SetScript("OnEnter", function(self) if not self:GetScript("OnUpdate") then showTooltip(self, true) end end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Edit Mode and minimap addons can resize the minimap later.
    Minimap:HookScript("OnSizeChanged", place)
    place()
    button:SetShown(not Launcher.Settings().hide)
end

-- Named in Bosun.toc for the addon compartment (the addon list button by the
-- minimap).
function Bosun_OnAddonCompartmentClick(_, mouseButton)
    -- The compartment closes every open menu after this returns, so ours
    -- opens on the next frame. Its own row is gone by then: UIParent owns it.
    C_Timer.After(0, function() onClick(UIParent, mouseButton) end)
end
function Bosun_OnAddonCompartmentEnter(_, row) showTooltip(row) end
function Bosun_OnAddonCompartmentLeave() GameTooltip:Hide() end

BINDING_HEADER_BOSUN = "Bosun"
BINDING_NAME_BOSUN_OPEN_COLLECTION = "Open a collection"
function Bosun_OpenCollection() addon.OpenCollectionMenu() end
