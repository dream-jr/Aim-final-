local SN = loadstring(game:HttpGet("https://scriptnow.net/ui/v1.luau"))()

local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

local Window = SN:CreateWindow({
    Title = "Ultra Parth",
    Subtitle = "Operation Zombie Outbreak",
    ToggleKey = Enum.KeyCode.RightShift,
    Size = UDim2.fromOffset(380, 340),
    Theme = "Dark",
    ConfigFolder = "UltraParth",
    AutoSave = true,
})

local VisualsTab = Window:CreateTab({ Name = "Visuals", Icon = "eye" })
local MoveTab = Window:CreateTab({ Name = "Movement", Icon = "gauge" })
local AimTab = Window:CreateTab({ Name = "Aim", Icon = "crosshair" })
local NpcTab = Window:CreateTab({ Name = "NPC", Icon = "skull" })
local WeaponsTab = Window:CreateTab({ Name = "Weapons", Icon = "sword" })
local GodTab = Window:CreateTab({ Name = "God", Icon = "shield" })
local TeleportTab = Window:CreateTab({ Name = "Teleport", Icon = "map-pin" })
local InfoTab = Window:CreateTab({ Name = "Info", Icon = "info" })
local SettingsTab = Window:CreateTab({ Name = "Settings", Icon = "settings" })

-- ===================== Shared box-ESP engine =====================
-- One ScreenGui, multiple independent "stores" (tables of
-- model -> {frame,label,healthFill}) so Player Box ESP and NPC Box
-- ESP can be toggled independently without clobbering each other.
local EspGui = Instance.new("ScreenGui")
EspGui.Name = "UltraParthESP"
EspGui.ResetOnSpawn = false
EspGui.IgnoreGuiInset = true
EspGui.Parent = LocalPlayer:WaitForChild("PlayerGui")

local function destroyBoxEntry(store, model)
    local entry = store[model]
    if entry then
        entry.frame:Destroy()
        store[model] = nil
    end
end

local function clearStore(store)
    for model in pairs(store) do
        destroyBoxEntry(store, model)
    end
end

local function ensureBoxEntry(store, model)
    if store[model] then
        return store[model]
    end
    local frame = Instance.new("Frame")
    frame.BackgroundTransparency = 1
    frame.BorderSizePixel = 2
    frame.BorderColor3 = Color3.fromRGB(255, 255, 255)
    frame.Parent = EspGui

    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Size = UDim2.new(1, 0, 0, 16)
    label.Position = UDim2.new(0, 0, 0, -18)
    label.Font = Enum.Font.GothamBold
    label.TextSize = 12
    label.TextColor3 = Color3.fromRGB(255, 255, 255)
    label.TextStrokeTransparency = 0
    label.Parent = frame

    local healthBg = Instance.new("Frame")
    healthBg.Size = UDim2.new(1, 0, 0, 4)
    healthBg.Position = UDim2.new(0, 0, 1, 2)
    healthBg.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
    healthBg.BorderSizePixel = 0
    healthBg.Parent = frame

    local healthFill = Instance.new("Frame")
    healthFill.Size = UDim2.new(1, 0, 1, 0)
    healthFill.BackgroundColor3 = Color3.fromRGB(70, 220, 90)
    healthFill.BorderSizePixel = 0
    healthFill.Parent = healthBg

    local entry = { frame = frame, label = label, healthFill = healthFill }
    store[model] = entry
    return entry
end

local function updateBox(store, model, color, text)
    local hum = model:FindFirstChildOfClass("Humanoid")
    if not hum or hum.Health <= 0 then
        destroyBoxEntry(store, model)
        return
    end
    local ok, cf, size = pcall(function()
        return model:GetBoundingBox()
    end)
    if not ok then
        destroyBoxEntry(store, model)
        return
    end
    local half = size * 0.5
    local minX, minY, maxX, maxY
    local anyOnScreen = false
    for _, sx in ipairs({ -1, 1 }) do
        for _, sy in ipairs({ -1, 1 }) do
            for _, sz in ipairs({ -1, 1 }) do
                local corner = cf:PointToWorldSpace(Vector3.new(half.X * sx, half.Y * sy, half.Z * sz))
                local p = Camera:WorldToViewportPoint(corner)
                if p.Z > 0 then
                    anyOnScreen = true
                    minX = minX and math.min(minX, p.X) or p.X
                    minY = minY and math.min(minY, p.Y) or p.Y
                    maxX = maxX and math.max(maxX, p.X) or p.X
                    maxY = maxY and math.max(maxY, p.Y) or p.Y
                end
            end
        end
    end
    if not anyOnScreen then
        destroyBoxEntry(store, model)
        return
    end
    local entry = ensureBoxEntry(store, model)
    entry.frame.Position = UDim2.fromOffset(minX, minY)
    entry.frame.Size = UDim2.fromOffset(maxX - minX, maxY - minY)
    entry.frame.BorderColor3 = color
    local dist = (cf.Position - Camera.CFrame.Position).Magnitude
    entry.label.Text = string.format("%s [%d]", text, math.floor(dist))
    entry.label.TextColor3 = color
    entry.healthFill.Size = UDim2.new(math.clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1), 0, 1, 0)
end

-- ===================== Player ESP =====================
-- Confirmed live: other players' characters are direct children of
-- Workspace, named by username, each with a Humanoid. Teammate tag
-- uses the confirmed Player attribute "SquadId" (same, non-empty
-- SquadId on both sides = squadmate).
local playerHighlights = {}
local playerBoxStore = {}

local function clearPlayerHighlights()
    for _, h in pairs(playerHighlights) do
        if h then h:Destroy() end
    end
    playerHighlights = {}
end

local function addPlayerHighlight(player, color)
    if player == LocalPlayer then return end
    local char = player.Character
    if not char or playerHighlights[player] then return end
    local h = Instance.new("Highlight")
    h.FillColor = color
    h.OutlineColor = color
    h.FillTransparency = 0.5
    h.OutlineTransparency = 0
    h.Parent = char
    playerHighlights[player] = h
end

local function squadColorAndTag(player)
    local mySquad = LocalPlayer:GetAttribute("SquadId") or ""
    local theirSquad = player:GetAttribute("SquadId") or ""
    local sameSquad = mySquad ~= "" and mySquad == theirSquad
    local color = sameSquad and Color3.fromRGB(80, 220, 110) or Color3.fromRGB(230, 60, 60)
    local tag = sameSquad and ("SQUAD " .. player.Name) or player.Name
    return color, tag, sameSquad
end

VisualsTab:CreateColorPicker({
    Name = "ESP colour",
    Default = Color3.fromRGB(255, 59, 59),
    Flag = "EspColour",
})

VisualsTab:CreateToggle({
    Name = "Player Highlight ESP",
    Default = false,
    Flag = "PlayerEsp",
    Callback = function(on, active)
        while active() do
            local color = Color3.fromRGB(255, 59, 59)
            if SN.Flags.EspColour then
                color = SN.Flags.EspColour:Get()
            end
            for _, player in ipairs(Players:GetPlayers()) do
                if player ~= LocalPlayer and player.Character and not playerHighlights[player] then
                    addPlayerHighlight(player, color)
                end
            end
            for player, h in pairs(playerHighlights) do
                if (not player.Parent) or (not player.Character) then
                    h:Destroy()
                    playerHighlights[player] = nil
                end
            end
            task.wait(0.5)
        end
        if not on then
            clearPlayerHighlights()
        end
    end,
})

VisualsTab:CreateToggle({
    Name = "Player Box ESP (+ squad tag)",
    Default = false,
    Flag = "PlayerBoxEsp",
    Callback = function(on, active)
        local conn
        if on then
            conn = RunService.RenderStepped:Connect(function()
                local seen = {}
                for _, player in ipairs(Players:GetPlayers()) do
                    if player ~= LocalPlayer and player.Character then
                        seen[player.Character] = true
                        local color, tag = squadColorAndTag(player)
                        updateBox(playerBoxStore, player.Character, color, tag)
                    end
                end
                for model in pairs(playerBoxStore) do
                    if not seen[model] then
                        destroyBoxEntry(playerBoxStore, model)
                    end
                end
            end)
        end
        while active() do
            task.wait()
        end
        if conn then
            conn:Disconnect()
        end
        if not on then
            clearStore(playerBoxStore)
        end
    end,
})

-- ===================== Movement =====================
local function getHumanoid()
    local char = LocalPlayer.Character
    return char and char:FindFirstChildOfClass("Humanoid")
end

LocalPlayer.CharacterAdded:Connect(function(char)
    local hum = char:WaitForChild("Humanoid", 5)
    if hum and SN.Flags.Speed then
        hum.WalkSpeed = SN.Flags.Speed:Get()
    end
end)

MoveTab:CreateSlider({
    Name = "WalkSpeed",
    Min = 16,
    Max = 200,
    Default = 16,
    Step = 1,
    Suffix = " studs",
    Flag = "Speed",
    Callback = function(n)
        local hum = getHumanoid()
        if hum then
            hum.WalkSpeed = n
        end
    end,
})

MoveTab:CreateToggle({
    Name = "Infinite Jump",
    Default = false,
    Flag = "InfJump",
    Callback = function(on, active)
        local conn
        if on then
            conn = UserInputService.JumpRequest:Connect(function()
                local hum = getHumanoid()
                if hum then
                    hum:ChangeState(Enum.HumanoidStateType.Jumping)
                end
            end)
        end
        while active() do
            task.wait()
        end
        if conn then
            conn:Disconnect()
        end
    end,
})

MoveTab:CreateToggle({
    Name = "Noclip",
    Default = false,
    Flag = "Noclip",
    Callback = function(on, active)
        while active() do
            local char = LocalPlayer.Character
            if char then
                for _, part in ipairs(char:GetDescendants()) do
                    if part:IsA("BasePart") then
                        part.CanCollide = false
                    end
                end
            end
            task.wait()
        end
        if not on then
            local char = LocalPlayer.Character
            if char then
                for _, part in ipairs(char:GetDescendants()) do
                    if part:IsA("BasePart") then
                        part.CanCollide = true
                    end
                end
            end
        end
    end,
})

-- ===================== Aim (players) =====================
local function getAimTarget(fovPx)
    local best, bestDist
    local viewport = Camera.ViewportSize
    local centerX, centerY = viewport.X / 2, viewport.Y / 2
    for _, player in ipairs(Players:GetPlayers()) do
        if player ~= LocalPlayer and player.Character then
            local head = player.Character:FindFirstChild("Head")
            local hum = player.Character:FindFirstChildOfClass("Humanoid")
            if head and hum and hum.Health > 0 then
                local screenPos, onScreen = Camera:WorldToViewportPoint(head.Position)
                if onScreen then
                    local dx, dy = screenPos.X - centerX, screenPos.Y - centerY
                    local dist = (dx * dx + dy * dy) ^ 0.5
                    if dist <= fovPx and (not bestDist or dist < bestDist) then
                        best, bestDist = head, dist
                    end
                end
            end
        end
    end
    return best
end

AimTab:CreateSlider({
    Name = "Aim FOV",
    Min = 50,
    Max = 600,
    Default = 150,
    Step = 10,
    Suffix = " px",
    Flag = "AimFov",
})

AimTab:CreateToggle({
    Name = "Aim Lock (players)",
    Default = false,
    Flag = "AimLock",
    Callback = function(on, active)
        local conn
        if on then
            conn = RunService.RenderStepped:Connect(function()
                local fov = SN.Flags.AimFov and SN.Flags.AimFov:Get() or 150
                local target = getAimTarget(fov)
                if target then
                    Camera.CFrame = CFrame.new(Camera.CFrame.Position, target.Position)
                end
            end)
        end
        while active() do
            task.wait()
        end
        if conn then
            conn:Disconnect()
        end
    end,
})

-- ===================== NPC detection =====================
-- Confirmed live mid-wave: real infected sit under workspace.Infected
-- (e.g. Workspace.Infected.Walker) - now the primary source. The old
-- exclusion scan (anything with a Humanoid that isn't a player and
-- isn't under a known-friendly container) is kept as a fallback for
-- any infected the game ever parents outside that folder, and now
-- also excludes "Civilian_*" models - a real top-level Civilian_M02
-- NPC showed up live and is NOT an enemy.
local FRIENDLY_CONTAINER_NAMES = {
    CampaignNPCs = true,
    Holdouts = true,
    SoloSurvivors = true,
}

local function isPlayerCharacter(model)
    for _, player in ipairs(Players:GetPlayers()) do
        if player.Character == model then
            return true
        end
    end
    return false
end

local function isUnderFriendlyContainer(model)
    local p = model.Parent
    while p and p ~= workspace do
        if FRIENDLY_CONTAINER_NAMES[p.Name] then
            return true
        end
        p = p.Parent
    end
    return false
end

local function scanNpcTargets()
    local list = {}
    local seen = {}
    local infected = workspace:FindFirstChild("Infected")
    if infected then
        for _, model in ipairs(infected:GetChildren()) do
            if model:IsA("Model") and model:FindFirstChildOfClass("Humanoid") then
                table.insert(list, model)
                seen[model] = true
            end
        end
    end
    for _, model in ipairs(workspace:GetDescendants()) do
        if model:IsA("Model") and model:FindFirstChildOfClass("Humanoid") and not seen[model] then
            if not isPlayerCharacter(model)
                and not isUnderFriendlyContainer(model)
                and not model.Name:match("^Civilian")
            then
                table.insert(list, model)
            end
        end
    end
    return list
end

local npcBoxStore = {}

NpcTab:CreateToggle({
    Name = "NPC Box ESP",
    Default = false,
    Flag = "NpcBoxEsp",
    Callback = function(on, active)
        local cachedTargets = {}
        local renderConn
        if on then
            task.spawn(function()
                while active() do
                    cachedTargets = scanNpcTargets()
                    task.wait(1)
                end
            end)
            renderConn = RunService.RenderStepped:Connect(function()
                local seen = {}
                for _, model in ipairs(cachedTargets) do
                    if model.Parent then
                        seen[model] = true
                        updateBox(npcBoxStore, model, Color3.fromRGB(255, 180, 40), model.Name)
                    end
                end
                for model in pairs(npcBoxStore) do
                    if not seen[model] then
                        destroyBoxEntry(npcBoxStore, model)
                    end
                end
            end)
        end
        while active() do
            task.wait()
        end
        if renderConn then
            renderConn:Disconnect()
        end
        if not on then
            clearStore(npcBoxStore)
        end
    end,
})

local function getNpcAimTarget(fovPx, targets)
    local best, bestDist
    local viewport = Camera.ViewportSize
    local centerX, centerY = viewport.X / 2, viewport.Y / 2
    for _, model in ipairs(targets) do
        if model.Parent then
            local hum = model:FindFirstChildOfClass("Humanoid")
            local head = model:FindFirstChild("Head")
            if hum and head and hum.Health > 0 then
                local screenPos, onScreen = Camera:WorldToViewportPoint(head.Position)
                if onScreen then
                    local dx, dy = screenPos.X - centerX, screenPos.Y - centerY
                    local dist = (dx * dx + dy * dy) ^ 0.5
                    if dist <= fovPx and (not bestDist or dist < bestDist) then
                        best, bestDist = head, dist
                    end
                end
            end
        end
    end
    return best
end

NpcTab:CreateSlider({
    Name = "NPC Aim FOV",
    Min = 50,
    Max = 600,
    Default = 150,
    Step = 10,
    Suffix = " px",
    Flag = "NpcAimFov",
})

NpcTab:CreateToggle({
    Name = "NPC Aim Lock (camera, not silent)",
    Default = false,
    Flag = "NpcAimLock",
    Callback = function(on, active)
        local cachedTargets = {}
        local renderConn
        if on then
            task.spawn(function()
                while active() do
                    cachedTargets = scanNpcTargets()
                    task.wait(1)
                end
            end)
            renderConn = RunService.RenderStepped:Connect(function()
                local fov = SN.Flags.NpcAimFov and SN.Flags.NpcAimFov:Get() or 150
                local target = getNpcAimTarget(fov, cachedTargets)
                if target then
                    Camera.CFrame = CFrame.new(Camera.CFrame.Position, target.Position)
                end
            end)
        end
        while active() do
            task.wait()
        end
        if renderConn then
            renderConn:Disconnect()
        end
    end,
})

-- ===================== Weapon Tuner =====================
local GunsConfig = require(game.ReplicatedStorage.Shared.Config.Guns)
local GunSpread = require(game.ReplicatedStorage.Shared.GunSpread)

local gunIds = {}
for id in pairs(GunsConfig) do
    table.insert(gunIds, id)
end
table.sort(gunIds)

local selectedGun = gunIds[1]
local function selectedCfg()
    return GunsConfig[selectedGun]
end

WeaponsTab:CreateDropdown({
    Name = "Weapon",
    Options = gunIds,
    Default = gunIds[1],
    Flag = "WeaponPick",
    Callback = function(value)
        selectedGun = value
        local c = selectedCfg()
        if c then
            if SN.Flags.FireRate then SN.Flags.FireRate:Set(c.rpm or 0, true) end
            if SN.Flags.ReloadSpeed then SN.Flags.ReloadSpeed:Set(c.reloadTime or 0, true) end
            if SN.Flags.MagSize then SN.Flags.MagSize:Set(c.magSize or 0, true) end
            if SN.Flags.Damage then SN.Flags.Damage:Set(c.damage or 0, true) end
        end
    end,
})

WeaponsTab:CreateSlider({
    Name = "Fire Rate (RPM)",
    Min = 60,
    Max = 3000,
    Default = 780,
    Step = 10,
    Flag = "FireRate",
    Callback = function(n)
        local c = selectedCfg()
        if c then c.rpm = n end
    end,
})

WeaponsTab:CreateSlider({
    Name = "Reload Time",
    Min = 0.1,
    Max = 6,
    Default = 1.8,
    Step = 0.1,
    Suffix = " s",
    Flag = "ReloadSpeed",
    Callback = function(n)
        local c = selectedCfg()
        if c then c.reloadTime = n end
    end,
})

WeaponsTab:CreateSlider({
    Name = "Mag Size",
    Min = 1,
    Max = 999,
    Default = 30,
    Step = 1,
    Flag = "MagSize",
    Callback = function(n)
        local c = selectedCfg()
        if c then c.magSize = n end
    end,
})

WeaponsTab:CreateSlider({
    Name = "Damage",
    Min = 1,
    Max = 500,
    Default = 22,
    Step = 1,
    Flag = "Damage",
    Callback = function(n)
        local c = selectedCfg()
        if c then c.damage = n end
    end,
})

local originalCone = GunSpread.cone
local originalCeiling = GunSpread.ceiling
local originalAddShot = GunSpread.addShot
local originalBloomAt = GunSpread.bloomAt

WeaponsTab:CreateToggle({
    Name = "No Spread / No Recoil Bloom",
    Default = false,
    Flag = "NoSpread",
    Callback = function(on)
        if on then
            GunSpread.cone = function() return 0 end
            GunSpread.ceiling = function() return 0 end
            GunSpread.addShot = function() end
            GunSpread.bloomAt = function() return 0 end
        else
            GunSpread.cone = originalCone
            GunSpread.ceiling = originalCeiling
            GunSpread.addShot = originalAddShot
            GunSpread.bloomAt = originalBloomAt
        end
    end,
})

-- ===================== God Mode (EXPERIMENTAL) =====================
-- There is no client-facing "you took damage" remote in this game -
-- find_remote_callers/list_remotes turned up nothing: incoming damage
-- from infected is applied purely server-side (the server almost
-- certainly calls Humanoid:TakeDamage() or sets Humanoid.Health
-- directly from its own NPC AI, with no round-trip through the
-- client). That means there's no remote to hook to block it.
-- This toggle instead races the server: it forces Humanoid.Health back
-- to a very high MaxHealth every frame and disables the Dead
-- HumanoidStateType. Whether this actually prevents death depends on
-- whether the server reads Humanoid.Health itself to decide when
-- you've died, or tracks its own separate number - UNCONFIRMED until
-- tested against a real hit. Marked EXPERIMENTAL on purpose.
local healthLockOriginalMax = nil

GodTab:CreateToggle({
    Name = "Health Lock (EXPERIMENTAL)",
    Default = false,
    Flag = "HealthLock",
    Callback = function(on, active)
        local hum = getHumanoid()
        if hum then
            healthLockOriginalMax = hum.MaxHealth
            hum.MaxHealth = 1e6
            hum.Health = 1e6
            pcall(function()
                hum:SetStateEnabled(Enum.HumanoidStateType.Dead, false)
            end)
        end
        while active() do
            local h = getHumanoid()
            if h then
                h.Health = h.MaxHealth
            end
            task.wait()
        end
        if not on then
            local h = getHumanoid()
            if h then
                h.MaxHealth = healthLockOriginalMax or 100
                h.Health = h.MaxHealth
                pcall(function()
                    h:SetStateEnabled(Enum.HumanoidStateType.Dead, true)
                end)
            end
        end
    end,
})

InfoTab:CreateParagraph({
    Title = "God: Health Lock is UNTESTED, not confirmed working",
    Content = "No damage remote exists to hook here, so this pins Humanoid.Health high every frame instead of blocking a specific network call. It's a race against the server's own damage application, and whether it actually stops death depends on internals I can't see from the client. Take a hit from an infected with this on and tell me what happens to your Deaths count - that's the real test.",
})

-- ===================== Teleport =====================
-- Fixed spots confirmed live from ReplicatedStorage.Shared.Config.WorldLayout:
-- Bases/NeutralZones/GunShops/RedGunShops all ship exact Vector3 positions
-- (X, Y, Z). Turfs only ship X/Z (no Y) so those drop you from height.
local TELEPORT_SPOTS = {
    { name = "Blackwatch HQ", pos = Vector3.new(-3493, 10.9, 1001) },
    { name = "Outpost Viper", pos = Vector3.new(3478, 16, 500) },
    { name = "Fort Breakwater", pos = Vector3.new(6305, 16, 4382.5) },
    { name = "Blackwatch Gun Shop", pos = Vector3.new(-3579.5, 16.9, 1062) },
    { name = "Outpost Viper Gun Shop", pos = Vector3.new(3484, 17, 477) },
    { name = "Fort Breakwater Gun Shop", pos = Vector3.new(6260, 17, 4357) },
    { name = "Black Market: Suburbs", pos = Vector3.new(-1706, 14.8, -660) },
    { name = "Black Market: North Hills", pos = Vector3.new(714, 40.1, -446) },
    { name = "Black Market: Eastside", pos = Vector3.new(3020, 15, 650) },
    { name = "Black Market: Industrial", pos = Vector3.new(-2895, 12.8, 815) },
    { name = "Black Market: Arts District", pos = Vector3.new(-2077, 15, 2215) },
    { name = "Black Market: Downtown", pos = Vector3.new(151, 16.1, 2700) },
    { name = "Black Market: Midtown", pos = Vector3.new(1470, 14.2, 1935) },
    { name = "Black Market: Century Field", pos = Vector3.new(1130, 14.2, 610) },
    { name = "Ruined Quarter (Turf, approx Y)", pos = Vector3.new(2623, 250, 249) },
    { name = "Downtown East (Turf, approx Y)", pos = Vector3.new(1095, 250, 2503) },
    { name = "Industrial South (Turf, approx Y)", pos = Vector3.new(-2414, 250, 1481) },
    { name = "Suburbs (Turf, approx Y)", pos = Vector3.new(-340, 250, -574) },
    { name = "Downtown West (Turf, approx Y)", pos = Vector3.new(-576, 250, 2175) },
    { name = "The Chimneys (Turf, approx Y)", pos = Vector3.new(-3297, 250, 563) },
}

local teleportNames = {}
for _, spot in ipairs(TELEPORT_SPOTS) do
    table.insert(teleportNames, spot.name)
end

local selectedSpot = TELEPORT_SPOTS[1]

local function doTeleport(pos)
    local char = LocalPlayer.Character
    local hrp = char and char:FindFirstChild("HumanoidRootPart")
    if hrp then
        hrp.CFrame = CFrame.new(pos)
    end
end

TeleportTab:CreateDropdown({
    Name = "Zone",
    Options = teleportNames,
    Default = teleportNames[1],
    Flag = "TpZonePick",
    Callback = function(value)
        for _, spot in ipairs(TELEPORT_SPOTS) do
            if spot.name == value then
                selectedSpot = spot
                break
            end
        end
    end,
})

TeleportTab:CreateButton({
    Name = "Teleport to Zone",
    Callback = function()
        doTeleport(selectedSpot.pos)
    end,
})

TeleportTab:CreateDivider()

-- Hive Sac markers are DYNAMIC: confirmed live that only 4 of an
-- original ~8 HiveMarkerN models still exist under workspace.Camera
-- this session (the rest were presumably cleared). Never cache this
-- list - scan fresh with the button below right before teleporting.
local hiveSpots = {}
local selectedHive

local function scanHives()
    hiveSpots = {}
    local names = {}
    local cam = workspace:FindFirstChild("Camera")
    if cam then
        for _, model in ipairs(cam:GetChildren()) do
            if model:IsA("Model") and model.Name:match("^HiveMarker") then
                local part = model:FindFirstChild("Part")
                if part then
                    table.insert(hiveSpots, { name = model.Name, pos = part.Position })
                    table.insert(names, model.Name)
                end
            end
        end
    end
    return names
end

local HiveDropdown = TeleportTab:CreateDropdown({
    Name = "Hive Sac (scan first)",
    Options = {},
    Flag = "TpHivePick",
})

TeleportTab:CreateButton({
    Name = "Refresh Hive List",
    Callback = function()
        local names = scanHives()
        HiveDropdown:Refresh(names, false)
        selectedHive = hiveSpots[1]
    end,
})

TeleportTab:CreateButton({
    Name = "Teleport to Hive",
    Callback = function()
        if selectedHive then
            doTeleport(selectedHive.pos + Vector3.new(0, 15, 0))
        end
    end,
})

-- ===================== Info =====================
InfoTab:CreateParagraph({
    Title = "Not included: God Mode",
    Content = "StarterPlayer.PlayerModule.ServerAuthority.ServerAuthorityServer/Client point at server-side validation of player state. Setting Humanoid.Health client-side would very likely get overwritten next tick. Recipe: run the remote spy while taking a hit, find the damage remote, confirm client-trusted vs server-only, then hook it for real.",
})

InfoTab:CreateParagraph({
    Title = "NPC ESP / Aim - confirmed",
    Content = "Confirmed live mid-wave: real infected (e.g. a Walker) sit under workspace.Infected, so that folder is the primary target source now. A fallback exclusion scan (any other Humanoid that isn't a player and isn't under CampaignNPCs/Holdouts/SoloSurvivors, or named Civilian_*) catches anything spawned outside that folder.",
})

InfoTab:CreateParagraph({
    Title = "NPC Aim Lock is camera-lock, not silent aim",
    Content = "This snaps your camera toward the nearest NPC head in FOV - it IS visible to you and anyone watching your screen. True silent aim (hit registers without the camera visibly moving) needs hooking the local fire/raycast function instead, which means opening GunMath or Gunner next. Didn't build that yet since it wasn't confirmed which one actually does the hit check.",
})

InfoTab:CreateParagraph({
    Title = "Teleport - what's exact vs approximate",
    Content = "Bases/Gun Shops/Black Markets use exact X,Y,Z pulled from Config.WorldLayout. Turf entries only had X,Z in that config, so they drop you from Y=250 and let you fall - don't expect a precise landing. Hive Sac spots are scanned live and change as hives get cleared: always hit Refresh Hive List right before teleporting to one.",
})

-- ===================== Settings =====================
SettingsTab:CreateConfigSection("Ultra Parth Config")

Window:LoadConfig()
