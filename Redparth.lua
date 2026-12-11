-- Lua | Red Parth | Aimbot + ESP + Mobile Panel | Executor (Delta / Codex / Arceus / Wave / etc.) | Mobile-first

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local CoreGui = game:GetService("CoreGui")
local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

-- ===================== THEME =====================
local Theme = {
    Background = Color3.fromRGB(18, 18, 22),
    Accent = Color3.fromRGB(220, 40, 40),
    AccentDark = Color3.fromRGB(160, 25, 25),
    Text = Color3.fromRGB(245, 245, 245),
    TextDim = Color3.fromRGB(160, 160, 165),
    Stroke = Color3.fromRGB(255, 60, 60),
    Success = Color3.fromRGB(50, 200, 100),
    Danger = Color3.fromRGB(220, 40, 40),
}

-- ===================== SETTINGS =====================
local Settings = {
    Aimbot = false,
    ESP = true,
    FOV = 140,
    Smoothness = 0.22,
    AimPart = "Head",
    TeamCheck = true,
    VisibleCheck = false,
    Prediction = 0.1,

    BoxESP = true,
    TracerESP = true,
    NameESP = true,
    DistanceESP = true,
    HealthESP = true,
    MaxDistance = 2500,

    Speed = false,
    SpeedValue = 45,
    InfiniteJump = true,
    Noclip = false,
    Fly = false,
    FlySpeed = 60,
}

-- ===================== STATE =====================
local ESPFolder = {}
local Flying = false
local BodyVelocity, BodyGyro
local PanelOpen = true

-- ===================== DRAWING =====================
local FOVCircle = Drawing.new("Circle")
FOVCircle.Thickness = 1.5
FOVCircle.NumSides = 64
FOVCircle.Radius = Settings.FOV
FOVCircle.Filled = false
FOVCircle.Visible = false
FOVCircle.Color = Theme.Accent
FOVCircle.Transparency = 0.35
FOVCircle.ZIndex = 10

-- ===================== UTILS =====================
local function IsAlive(p)
    local c = p.Character
    if not c then return false end
    local h = c:FindFirstChildOfClass("Humanoid")
    return h and h.Health > 0
end

local function SameTeam(p)
    if not Settings.TeamCheck then return false end
    return LocalPlayer.Team and p.Team and LocalPlayer.Team == p.Team
end

local function GetAimPart(char)
    return char:FindFirstChild(Settings.AimPart) or char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart")
end

local function WorldToScreen(pos)
    local s, on = Camera:WorldToViewportPoint(pos)
    return Vector2.new(s.X, s.Y), on, s.Z
end

local function Tween(obj, props, time, style)
    local t = TweenService:Create(obj, TweenInfo.new(time or 0.25, style or Enum.EasingStyle.Quint, Enum.EasingDirection.Out), props)
    t:Play()
    return t
end

-- ===================== AIMBOT =====================
local function GetClosest()
    local closest, shortest = nil, Settings.FOV
    local mouse = UserInputService:GetMouseLocation()

    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= LocalPlayer and IsAlive(p) and not SameTeam(p) then
            local part = GetAimPart(p.Character)
            if part then
                local sp, on, depth = WorldToScreen(part.Position)
                if on and depth > 0 then
                    local d = (sp - mouse).Magnitude
                    if d < shortest then
                        local vel = part.AssemblyLinearVelocity or Vector3.zero
                        closest = {Part = part, Predicted = part.Position + vel * Settings.Prediction}
                        shortest = d
                    end
                end
            end
        end
    end
    return closest
end

-- ===================== ESP =====================
local function CreateESP(player)
    if ESPFolder[player] then return end
    ESPFolder[player] = {
        Box = Drawing.new("Square"),
        Tracer = Drawing.new("Line"),
        Name = Drawing.new("Text"),
        Health = Drawing.new("Line"),
    }
    local d = ESPFolder[player]
    d.Box.Thickness = 1
    d.Box.Filled = false
    d.Tracer.Thickness = 1
    d.Name.Size = 13
    d.Name.Center = true
    d.Name.Outline = true
    d.Health.Thickness = 2
end

local function RemoveESP(player)
    local d = ESPFolder[player]
    if not d then return end
    for _, v in pairs(d) do v:Remove() end
    ESPFolder[player] = nil
end

local function UpdateESP()
    local mouse = UserInputService:GetMouseLocation()
    local vp = Camera.ViewportSize

    for player, d in pairs(ESPFolder) do
        if not Settings.ESP or not IsAlive(player) then
            d.Box.Visible = false
            d.Tracer.Visible = false
            d.Name.Visible = false
            d.Health.Visible = false
            continue
        end

        local char = player.Character
        local root = char:FindFirstChild("HumanoidRootPart")
        local head = char:FindFirstChild("Head")
        local hum = char:FindFirstChildOfClass("Humanoid")
        if not (root and head and hum) then
            d.Box.Visible = false
            d.Tracer.Visible = false
            d.Name.Visible = false
            d.Health.Visible = false
            continue
        end

        local rp, on, depth = WorldToScreen(root.Position)
        local hp = WorldToScreen(head.Position + Vector3.new(0, 0.6, 0))
        local fp = WorldToScreen(root.Position - Vector3.new(0, 3, 0))

        if not on or depth > Settings.MaxDistance then
            d.Box.Visible = false
            d.Tracer.Visible = false
            d.Name.Visible = false
            d.Health.Visible = false
            continue
        end

        local col = SameTeam(player) and Color3.fromRGB(0, 170, 255) or Theme.Accent
        local h = math.abs(hp.Y - fp.Y)
        local w = h * 0.55

        if Settings.BoxESP then
            d.Box.Size = Vector2.new(w, h)
            d.Box.Position = Vector2.new(rp.X - w / 2, hp.Y)
            d.Box.Color = col
            d.Box.Visible = true
        else
            d.Box.Visible = false
        end

        if Settings.TracerESP then
            d.Tracer.From = Vector2.new(vp.X / 2, vp.Y)
            d.Tracer.To = Vector2.new(rp.X, rp.Y)
            d.Tracer.Color = col
            d.Tracer.Visible = true
        else
            d.Tracer.Visible = false
        end

        if Settings.NameESP or Settings.DistanceESP then
            local txt = Settings.NameESP and player.Name or ""
            if Settings.DistanceESP then
                local dist = math.floor((root.Position - Camera.CFrame.Position).Magnitude)
                txt = txt .. " [" .. dist .. "]"
            end
            d.Name.Text = txt
            d.Name.Position = Vector2.new(rp.X, hp.Y - 15)
            d.Name.Color = col
            d.Name.Visible = true
        else
            d.Name.Visible = false
        end

        if Settings.HealthESP then
            local pct = math.clamp(hum.Health / hum.MaxHealth, 0, 1)
            d.Health.From = Vector2.new(rp.X - w / 2 - 5, hp.Y + h)
            d.Health.To = Vector2.new(rp.X - w / 2 - 5, hp.Y + h - (h * pct))
            d.Health.Color = Color3.fromRGB(255 * (1 - pct), 255 * pct, 40)
            d.Health.Visible = true
        else
            d.Health.Visible = false
        end
    end
end

-- ===================== EXTRAS =====================
local function ApplySpeed()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        hum.WalkSpeed = Settings.Speed and Settings.SpeedValue or 16
    end
end

local NoclipConn
local function SetNoclip(state)
    if NoclipConn then NoclipConn:Disconnect() NoclipConn = nil end
    if state then
        NoclipConn = RunService.Stepped:Connect(function()
            local char = LocalPlayer.Character
            if char then
                for _, p in ipairs(char:GetDescendants()) do
                    if p:IsA("BasePart") then p.CanCollide = false end
                end
            end
        end)
    end
end

local function SetFly(state)
    Flying = state
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not root then return end

    if BodyVelocity then BodyVelocity:Destroy() end
    if BodyGyro then BodyGyro:Destroy() end

    if state then
        BodyVelocity = Instance.new("BodyVelocity")
        BodyVelocity.MaxForce = Vector3.new(9e9, 9e9, 9e9)
        BodyVelocity.Velocity = Vector3.zero
        BodyVelocity.Parent = root

        BodyGyro = Instance.new("BodyGyro")
        BodyGyro.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
        BodyGyro.P = 9e4
        BodyGyro.Parent = root
    end
end

-- ===================== GUI (Mobile Friendly) =====================
local ScreenGui = Instance.new("ScreenGui")
ScreenGui.Name = "RedParth"
ScreenGui.ResetOnSpawn = false
ScreenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
ScreenGui.IgnoreGuiInset = true
pcall(function() ScreenGui.Parent = CoreGui end)
if not ScreenGui.Parent then ScreenGui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

-- Main Panel
local Panel = Instance.new("Frame")
Panel.Name = "Main"
Panel.Size = UDim2.new(0, 280, 0, 420)
Panel.Position = UDim2.new(0, 20, 0.5, -210)
Panel.BackgroundColor3 = Theme.Background
Panel.BorderSizePixel = 0
Panel.Active = true
Panel.Parent = ScreenGui

local Corner = Instance.new("UICorner")
Corner.CornerRadius = UDim.new(0, 12)
Corner.Parent = Panel

local Stroke = Instance.new("UIStroke")
Stroke.Color = Theme.Stroke
Stroke.Thickness = 1.5
Stroke.Transparency = 0.3
Stroke.Parent = Panel

-- Title Bar
local TitleBar = Instance.new("Frame")
TitleBar.Size = UDim2.new(1, 0, 0, 48)
TitleBar.BackgroundColor3 = Theme.AccentDark
TitleBar.BorderSizePixel = 0
TitleBar.Parent = Panel

local TitleCorner = Instance.new("UICorner")
TitleCorner.CornerRadius = UDim.new(0, 12)
TitleCorner.Parent = TitleBar

local TitleFix = Instance.new("Frame")
TitleFix.Size = UDim2.new(1, 0, 0, 14)
TitleFix.Position = UDim2.new(0, 0, 1, -14)
TitleFix.BackgroundColor3 = Theme.AccentDark
TitleFix.BorderSizePixel = 0
TitleFix.Parent = TitleBar

local Title = Instance.new("TextLabel")
Title.Size = UDim2.new(1, -50, 1, 0)
Title.Position = UDim2.new(0, 14, 0, 0)
Title.BackgroundTransparency = 1
Title.Text = "Red Parth"
Title.Font = Enum.Font.GothamBold
Title.TextSize = 20
Title.TextColor3 = Theme.Text
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Parent = TitleBar

-- Close / Minimize button
local CloseBtn = Instance.new("TextButton")
CloseBtn.Size = UDim2.new(0, 36, 0, 36)
CloseBtn.Position = UDim2.new(1, -42, 0.5, -18)
CloseBtn.BackgroundColor3 = Theme.Accent
CloseBtn.Text = "×"
CloseBtn.Font = Enum.Font.GothamBold
CloseBtn.TextSize = 22
CloseBtn.TextColor3 = Theme.Text
CloseBtn.Parent = TitleBar

local CloseCorner = Instance.new("UICorner")
CloseCorner.CornerRadius = UDim.new(0, 8)
CloseCorner.Parent = CloseBtn

-- Content
local Content = Instance.new("ScrollingFrame")
Content.Size = UDim2.new(1, -20, 1, -60)
Content.Position = UDim2.new(0, 10, 0, 54)
Content.BackgroundTransparency = 1
Content.BorderSizePixel = 0
Content.ScrollBarThickness = 3
Content.ScrollBarImageColor3 = Theme.Accent
Content.CanvasSize = UDim2.new(0, 0, 0, 520)
Content.Parent = Panel

local List = Instance.new("UIListLayout")
List.Padding = UDim.new(0, 8)
List.SortOrder = Enum.SortOrder.LayoutOrder
List.Parent = Content

-- Button factory (big for mobile)
local function MakeToggle(text, key, default)
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 0, 44)
    btn.BackgroundColor3 = default and Theme.Accent or Color3.fromRGB(35, 35, 42)
    btn.Text = text .. (default and "  ON" or "  OFF")
    btn.Font = Enum.Font.GothamMedium
    btn.TextSize = 16
    btn.TextColor3 = Theme.Text
    btn.AutoButtonColor = false
    btn.Parent = Content

    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, 8)
    c.Parent = btn

    local state = default
    btn.MouseButton1Click:Connect(function()
        state = not state
        Settings[key] = state
        btn.Text = text .. (state and "  ON" or "  OFF")
        Tween(btn, {BackgroundColor3 = state and Theme.Accent or Color3.fromRGB(35, 35, 42)}, 0.15)

        if key == "Noclip" then SetNoclip(state) end
        if key == "Fly" then SetFly(state) end
        if key == "Speed" then ApplySpeed() end
    end)

    -- mobile press feedback
    btn.MouseButton1Down:Connect(function()
        Tween(btn, {Size = UDim2.new(1, -4, 0, 40)}, 0.08)
    end)
    btn.MouseButton1Up:Connect(function()
        Tween(btn, {Size = UDim2.new(1, 0, 0, 44)}, 0.08)
    end)

    return btn
end

MakeToggle("Aimbot", "Aimbot", Settings.Aimbot)
MakeToggle("ESP", "ESP", Settings.ESP)
MakeToggle("Speed", "Speed", Settings.Speed)
MakeToggle("Infinite Jump", "InfiniteJump", Settings.InfiniteJump)
MakeToggle("Noclip", "Noclip", Settings.Noclip)
MakeToggle("Fly", "Fly", Settings.Fly)

-- FOV slider label + value
local FOVLabel = Instance.new("TextLabel")
FOVLabel.Size = UDim2.new(1, 0, 0, 24)
FOVLabel.BackgroundTransparency = 1
FOVLabel.Text = "FOV: " .. Settings.FOV
FOVLabel.Font = Enum.Font.Gotham
FOVLabel.TextSize = 14
FOVLabel.TextColor3 = Theme.TextDim
FOVLabel.TextXAlignment = Enum.TextXAlignment.Left
FOVLabel.Parent = Content

local FOVBtn = Instance.new("TextButton")
FOVBtn.Size = UDim2.new(1, 0, 0, 40)
FOVBtn.BackgroundColor3 = Color3.fromRGB(35, 35, 42)
FOVBtn.Text = "Tap to cycle FOV (90 → 120 → 140 → 180)"
FOVBtn.Font = Enum.Font.Gotham
FOVBtn.TextSize = 13
FOVBtn.TextColor3 = Theme.Text
FOVBtn.Parent = Content
Instance.new("UICorner", FOVBtn).CornerRadius = UDim.new(0, 8)

local fovOptions = {90, 120, 140, 180}
local fovIndex = 3
FOVBtn.MouseButton1Click:Connect(function()
    fovIndex = fovIndex % #fovOptions + 1
    Settings.FOV = fovOptions[fovIndex]
    FOVLabel.Text = "FOV: " .. Settings.FOV
    FOVCircle.Radius = Settings.FOV
end)

-- Smoothness cycle
local SmoothLabel = Instance.new("TextLabel")
SmoothLabel.Size = UDim2.new(1, 0, 0, 24)
SmoothLabel.BackgroundTransparency = 1
SmoothLabel.Text = "Smooth: " .. Settings.Smoothness
SmoothLabel.Font = Enum.Font.Gotham
SmoothLabel.TextSize = 14
SmoothLabel.TextColor3 = Theme.TextDim
SmoothLabel.TextXAlignment = Enum.TextXAlignment.Left
SmoothLabel.Parent = Content

local SmoothBtn = Instance.new("TextButton")
SmoothBtn.Size = UDim2.new(1, 0, 0, 40)
SmoothBtn.BackgroundColor3 = Color3.fromRGB(35, 35, 42)
SmoothBtn.Text = "Tap to cycle Smooth (Snap / Soft / Smooth)"
SmoothBtn.Font = Enum.Font.Gotham
SmoothBtn.TextSize = 13
SmoothBtn.TextColor3 = Theme.Text
SmoothBtn.Parent = Content
Instance.new("UICorner", SmoothBtn).CornerRadius = UDim.new(0, 8)

local smoothOptions = {0.05, 0.15, 0.25, 0.4}
local smoothIndex = 2
SmoothBtn.MouseButton1Click:Connect(function()
    smoothIndex = smoothIndex % #smoothOptions + 1
    Settings.Smoothness = smoothOptions[smoothIndex]
    SmoothLabel.Text = "Smooth: " .. Settings.Smoothness
end)

-- ===================== DRAG (Mobile + PC) =====================
local dragging, dragStart, startPos
TitleBar.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging = true
        dragStart = input.Position
        startPos = Panel.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)

UserInputService.InputChanged:Connect(function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
        local delta = input.Position - dragStart
        Panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
    end
end)

-- ===================== OPEN / CLOSE ANIMATION =====================
local function TogglePanel()
    PanelOpen = not PanelOpen
    if PanelOpen then
        Panel.Visible = true
        Panel.Size = UDim2.new(0, 280, 0, 0)
        Tween(Panel, {Size = UDim2.new(0, 280, 0, 420)}, 0.3, Enum.EasingStyle.Back)
    else
        local t = Tween(Panel, {Size = UDim2.new(0, 280, 0, 0)}, 0.2)
        t.Completed:Connect(function()
            Panel.Visible = false
        end)
    end
end

CloseBtn.MouseButton1Click:Connect(TogglePanel)

-- Floating open button (always visible on mobile)
local OpenBtn = Instance.new("TextButton")
OpenBtn.Size = UDim2.new(0, 56, 0, 56)
OpenBtn.Position = UDim2.new(0, 20, 1, -80)
OpenBtn.BackgroundColor3 = Theme.Accent
OpenBtn.Text = "RP"
OpenBtn.Font = Enum.Font.GothamBold
OpenBtn.TextSize = 18
OpenBtn.TextColor3 = Theme.Text
OpenBtn.Visible = false
OpenBtn.Parent = ScreenGui
Instance.new("UICorner", OpenBtn).CornerRadius = UDim.new(1, 0)

local OpenStroke = Instance.new("UIStroke")
OpenStroke.Color = Theme.Stroke
OpenStroke.Thickness = 2
OpenStroke.Parent = OpenBtn

CloseBtn.MouseButton1Click:Connect(function()
    OpenBtn.Visible = true
end)

OpenBtn.MouseButton1Click:Connect(function()
    OpenBtn.Visible = false
    TogglePanel()
end)

-- ===================== MAIN LOOP =====================
for _, p in ipairs(Players:GetPlayers()) do
    if p ~= LocalPlayer then CreateESP(p) end
end
Players.PlayerAdded:Connect(CreateESP)
Players.PlayerRemoving:Connect(RemoveESP)

UserInputService.JumpRequest:Connect(function()
    if Settings.InfiniteJump then
        local hum = LocalPlayer.Character and LocalPlayer.Character:FindFirstChildOfClass("Humanoid")
        if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
    end
end)

RunService.RenderStepped:Connect(function()
    -- FOV
    FOVCircle.Position = UserInputService:GetMouseLocation()
    FOVCircle.Radius = Settings.FOV
    FOVCircle.Visible = Settings.Aimbot

    -- Aimbot
    if Settings.Aimbot then
        local t = GetClosest()
        if t then
            local goal = CFrame.new(Camera.CFrame.Position, t.Predicted)
            Camera.CFrame = Camera.CFrame:Lerp(goal, Settings.Smoothness)
        end
    end

    -- ESP
    UpdateESP()

    -- Speed
    ApplySpeed()

    -- Fly movement
    if Flying and BodyVelocity and LocalPlayer.Character then
        local root = LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
        if root then
            local dir = Vector3.zero
            if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir = dir + Camera.CFrame.LookVector end
            if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir = dir - Camera.CFrame.LookVector end
            if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir = dir - Camera.CFrame.RightVector end
            if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir = dir + Camera.CFrame.RightVector end
            -- mobile touch fly: hold the fly toggle and move camera, or use thumbstick if available
            BodyVelocity.Velocity = dir.Unit * Settings.FlySpeed
            if dir.Magnitude < 0.1 then BodyVelocity.Velocity = Vector3.zero end
            BodyGyro.CFrame = Camera.CFrame
        end
    end
end)

LocalPlayer.CharacterAdded:Connect(function()
    task.wait(0.6)
    ApplySpeed()
    if Settings.Noclip then SetNoclip(true) end
    if Settings.Fly then SetFly(true) end
end)

-- Entrance animation
Panel.Size = UDim2.new(0, 280, 0, 0)
Panel.Visible = true
Tween(Panel, {Size = UDim2.new(0, 280, 0, 420)}, 0.35, Enum.EasingStyle.Back)

print("[Red Parth] Mobile panel loaded")
