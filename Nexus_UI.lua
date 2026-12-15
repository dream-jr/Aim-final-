--[[
    NEXUS v2.0 - Full-screen Roblox UI
    Place this LocalScript in StarterPlayer > StarterPlayerScripts.

    This is a UI-only mockup. Buttons and controls update the interface;
    they do not modify gameplay, execute external scripts, or exploit games.

    Background image: rbxassetid://14569428377
]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local ASSET_ID = "rbxassetid://14569428377"

local C = {
    bg = Color3.fromRGB(15, 6, 28),
    panel = Color3.fromRGB(24, 10, 43),
    panel2 = Color3.fromRGB(36, 15, 62),
    purple = Color3.fromRGB(171, 76, 255),
    bright = Color3.fromRGB(205, 143, 255),
    text = Color3.fromRGB(246, 235, 255),
    muted = Color3.fromRGB(190, 160, 215),
    green = Color3.fromRGB(65, 255, 105),
    blue = Color3.fromRGB(65, 160, 255),
}

local oldGui = playerGui:FindFirstChild("NexusUI")
if oldGui then oldGui:Destroy() end

local gui = Instance.new("ScreenGui")
gui.Name = "NexusUI"
gui.IgnoreGuiInset = true
gui.ResetOnSpawn = false
gui.DisplayOrder = 50
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = playerGui

local function corner(object, radius)
    local item = Instance.new("UICorner")
    item.CornerRadius = UDim.new(0, radius or 16)
    item.Parent = object
    return item
end

local function stroke(object, transparency, thickness)
    local item = Instance.new("UIStroke")
    item.Color = C.purple
    item.Transparency = transparency or 0.28
    item.Thickness = thickness or 1.25
    item.Parent = object
    return item
end

local function makeFrame(parent, name, position, size, color, transparency, radius)
    local frame = Instance.new("Frame")
    frame.Name = name
    frame.Position = position
    frame.Size = size
    frame.BackgroundColor3 = color or C.panel
    frame.BackgroundTransparency = transparency or 0.15
    frame.BorderSizePixel = 0
    frame.Parent = parent
    if radius ~= 0 then corner(frame, radius or 18) end
    return frame
end

local function makeLabel(parent, text, position, size, textSize, color, font)
    local label = Instance.new("TextLabel")
    label.BackgroundTransparency = 1
    label.Position = position
    label.Size = size
    label.Text = text
    label.TextColor3 = color or C.text
    label.TextSize = textSize or 16
    label.Font = font or Enum.Font.GothamMedium
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.TextYAlignment = Enum.TextYAlignment.Center
    label.TextWrapped = true
    label.Parent = parent
    return label
end

local function makeButton(parent, text, position, size, textSize)
    local button = Instance.new("TextButton")
    button.Position = position
    button.Size = size
    button.Text = text
    button.TextColor3 = C.text
    button.TextSize = textSize or 15
    button.Font = Enum.Font.GothamMedium
    button.BackgroundColor3 = C.panel2
    button.BackgroundTransparency = 0.12
    button.BorderSizePixel = 0
    button.AutoButtonColor = false
    button.Parent = parent
    corner(button, 14)
    stroke(button, 0.42, 1)

    button.MouseEnter:Connect(function()
        TweenService:Create(button, TweenInfo.new(0.16), {
            BackgroundColor3 = Color3.fromRGB(75, 30, 115)
        }):Play()
    end)
    button.MouseLeave:Connect(function()
        TweenService:Create(button, TweenInfo.new(0.16), {
            BackgroundColor3 = C.panel2
        }):Play()
    end)
    return button
end

local function makePanel(parent, name, position, size)
    local panel = makeFrame(parent, name, position, size, C.panel, 0.13, 20)
    stroke(panel, 0.25, 1.3)
    return panel
end

local function makeToggle(parent, text, position, defaultValue)
    local row = makeFrame(parent, text .. "Row", position, UDim2.new(1, -8, 0, 38), C.panel, 1, 0)
    makeLabel(row, text, UDim2.new(0, 12, 0, 0), UDim2.new(0.68, 0, 1, 0), 14, C.text)

    local toggle = Instance.new("TextButton")
    toggle.Size = UDim2.fromOffset(48, 24)
    toggle.Position = UDim2.new(1, -60, 0.5, -12)
    toggle.Text = ""
    toggle.BackgroundColor3 = defaultValue and C.purple or Color3.fromRGB(65, 53, 78)
    toggle.BorderSizePixel = 0
    toggle.AutoButtonColor = false
    toggle.Parent = row
    corner(toggle, 20)

    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(18, 18)
    knob.Position = defaultValue and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9)
    knob.BackgroundColor3 = C.text
    knob.BorderSizePixel = 0
    knob.Parent = toggle
    corner(knob, 20)

    local enabled = defaultValue
    toggle.MouseButton1Click:Connect(function()
        enabled = not enabled
        TweenService:Create(toggle, TweenInfo.new(0.15), {
            BackgroundColor3 = enabled and C.purple or Color3.fromRGB(65, 53, 78)
        }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), {
            Position = enabled and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9)
        }):Play()
    end)
    return toggle
end

local function makeSectionTitle(parent, icon, title)
    makeLabel(parent, icon .. "   " .. title, UDim2.new(0, 18, 0, 9),
        UDim2.new(1, -36, 0, 30), 17, C.text, Enum.Font.GothamBold)
end

-- Full-screen backdrop and subtle tint.
local background = Instance.new("ImageLabel")
background.Name = "AnimeBackground"
background.Size = UDim2.fromScale(1, 1)
background.BackgroundColor3 = C.bg
background.Image = ASSET_ID
background.ImageTransparency = 0.24
background.ScaleType = Enum.ScaleType.Crop
background.Parent = gui

local tint = makeFrame(background, "PurpleTint", UDim2.fromScale(0, 0),
    UDim2.fromScale(1, 1), C.bg, 0.38, 0)
tint.ZIndex = 1

-- Main frame nearly fills the display.
local main = makeFrame(gui, "Main", UDim2.fromScale(0.012, 0.025),
    UDim2.fromScale(0.976, 0.95), C.bg, 0.24, 24)
main.ZIndex = 2
stroke(main, 0.12, 1.6)

-- Header brand.
local brand = makePanel(main, "Brand", UDim2.fromScale(0.022, 0.018),
    UDim2.fromScale(0.255, 0.09))
makeLabel(brand, "N", UDim2.fromScale(0.055, 0.05),
    UDim2.fromScale(0.14, 0.85), 30, C.text, Enum.Font.GothamBold)
makeLabel(brand, "NEXUS", UDim2.fromScale(0.25, 0.10),
    UDim2.fromScale(0.40, 0.52), 24, C.bright, Enum.Font.GothamBold)
makeLabel(brand, "v2.0.0", UDim2.fromScale(0.26, 0.57),
    UDim2.fromScale(0.30, 0.28), 12, C.muted)
makeLabel(brand, "|   SCRIPT HUB", UDim2.fromScale(0.67, 0.18),
    UDim2.fromScale(0.31, 0.60), 13, C.muted)

local minimize = makeButton(main, "−", UDim2.fromScale(0.925, 0.022),
    UDim2.fromScale(0.035, 0.06), 24)
local close = makeButton(main, "×", UDim2.fromScale(0.965, 0.022),
    UDim2.fromScale(0.03, 0.06), 24)

close.MouseButton1Click:Connect(function()
    gui:Destroy()
end)

local minimized = false
minimize.MouseButton1Click:Connect(function()
    minimized = not minimized
    for _, child in ipairs(main:GetChildren()) do
        if child ~= brand and child ~= minimize and child ~= close and child:IsA("GuiObject") then
            child.Visible = not minimized
        end
    end
    main.Size = minimized and UDim2.fromScale(0.976, 0.13) or UDim2.fromScale(0.976, 0.95)
end)

-- Sidebar.
local sidebar = makePanel(main, "Sidebar", UDim2.fromScale(0.015, 0.145),
    UDim2.fromScale(0.18, 0.83))

local navItems = {
    {"⌂", "Home"},
    {"ϟ", "Scripts"},
    {"◆", "Player"},
    {"◎", "Visuals"},
    {"⚙", "Utility"},
    {"✿", "Customization"},
    {">_", "Console"},
    {"ⓘ", "About"},
}

local content = makeFrame(main, "Content", UDim2.fromScale(0.21, 0.145),
    UDim2.fromScale(0.775, 0.83), C.bg, 1, 0)

local pages = {}
local navButtons = {}
local currentTab = "Home"

for index, item in ipairs(navItems) do
    local icon, title = item[1], item[2]
    local button = makeButton(sidebar, icon .. "     " .. title,
        UDim2.new(0.055, 0, 0.035 + (index - 1) * 0.105, 0),
        UDim2.new(0.89, 0, 0.085, 0), 15)
    button.TextXAlignment = Enum.TextXAlignment.Left
    button.TextColor3 = title == "Home" and C.text or C.muted
    navButtons[title] = button

    local page = makeFrame(content, title .. "Page", UDim2.fromScale(0, 0),
        UDim2.fromScale(1, 1), C.bg, 1, 0)
    page.Visible = title == "Home"
    pages[title] = page
end

-- Profile footer in sidebar.
local profile = makePanel(sidebar, "Profile", UDim2.fromScale(0.045, 0.865),
    UDim2.fromScale(0.91, 0.115))
local avatar = Instance.new("ImageLabel")
avatar.Size = UDim2.fromScale(0.25, 0.78)
avatar.Position = UDim2.fromScale(0.04, 0.11)
avatar.BackgroundColor3 = C.panel2
avatar.Image = string.format("https://www.roblox.com/headshot-thumbnail/image?userId=%d&width=150&height=150&format=png", player.UserId)
avatar.Parent = profile
corner(avatar, 40)
stroke(avatar, 0.15, 1.5)
makeLabel(profile, player.DisplayName, UDim2.fromScale(0.34, 0.12),
    UDim2.fromScale(0.62, 0.35), 12, C.text)
makeLabel(profile, "♛  Player", UDim2.fromScale(0.34, 0.50),
    UDim2.fromScale(0.6, 0.32), 12, C.bright)

-- HOME PAGE.
local home = pages.Home

local welcome = makePanel(home, "Welcome", UDim2.fromScale(0.02, 0.025),
    UDim2.fromScale(0.96, 0.19))
local welcomeAvatar = Instance.new("ImageLabel")
welcomeAvatar.Size = UDim2.fromScale(0.145, 0.82)
welcomeAvatar.Position = UDim2.fromScale(0.025, 0.09)
welcomeAvatar.BackgroundColor3 = C.panel2
welcomeAvatar.Image = avatar.Image
welcomeAvatar.Parent = welcome
corner(welcomeAvatar, 100)
stroke(welcomeAvatar, 0.1, 2)
makeLabel(welcome, "Welcome back,", UDim2.fromScale(0.19, 0.19),
    UDim2.fromScale(0.32, 0.20), 15, C.muted)
makeLabel(welcome, player.DisplayName, UDim2.fromScale(0.19, 0.40),
    UDim2.fromScale(0.43, 0.28), 24, C.text, Enum.Font.GothamBold)
makeLabel(welcome, "Enjoy your scripts! ♡", UDim2.fromScale(0.19, 0.70),
    UDim2.fromScale(0.36, 0.20), 14, C.bright)

local stats = makePanel(welcome, "Stats", UDim2.fromScale(0.64, 0.20),
    UDim2.fromScale(0.34, 0.60))
makeLabel(stats, "♟  Players", UDim2.fromScale(0.05, 0.12),
    UDim2.fromScale(0.27, 0.30), 12, C.muted)
makeLabel(stats, tostring(#Players:GetPlayers()), UDim2.fromScale(0.05, 0.48),
    UDim2.fromScale(0.25, 0.34), 18, C.text)
makeLabel(stats, "◷  Session", UDim2.fromScale(0.36, 0.12),
    UDim2.fromScale(0.30, 0.30), 12, C.muted)
makeLabel(stats, "Live", UDim2.fromScale(0.36, 0.48),
    UDim2.fromScale(0.25, 0.34), 18, C.text)
makeLabel(stats, "◆  Game", UDim2.fromScale(0.70, 0.12),
    UDim2.fromScale(0.25, 0.30), 12, C.muted)
makeLabel(stats, tostring(game.PlaceId), UDim2.fromScale(0.70, 0.48),
    UDim2.fromScale(0.27, 0.34), 14, C.text)

-- Quick actions.
local quick = makePanel(home, "QuickActions", UDim2.fromScale(0.02, 0.245),
    UDim2.fromScale(0.49, 0.255))
makeSectionTitle(quick, "ϟ", "Quick Actions")
local showAll = makeButton(quick, "Show All  →", UDim2.new(1, -125, 0, 9),
    UDim2.fromOffset(110, 29), 12)
local actionNames = {"Execute Script", "Reset Character", "Copy Game ID", "Rejoin Server"}
local actionIcons = {"▶", "⟳", "▣", "⇥"}
for i, name in ipairs(actionNames) do
    local x = 0.025 + (i - 1) * 0.245
    local action = makeButton(quick, actionIcons[i] .. "\n" .. name,
        UDim2.fromScale(x, 0.32), UDim2.fromScale(0.225, 0.58), 14)
    action.TextWrapped = true
    action.MouseButton1Click:Connect(function()
        if name == "Copy Game ID" then
            -- Clipboard APIs are not available to standard Roblox LocalScripts.
            action.Text = "Game ID:\n" .. tostring(game.PlaceId)
        elseif name == "Reset Character" then
            action.Text = "UI demo\nonly"
        elseif name == "Rejoin Server" then
            action.Text = "UI demo\nonly"
        else
            action.Text = "UI demo\nonly"
        end
        task.delay(1.5, function()
            if action.Parent then action.Text = actionIcons[i] .. "\n" .. name end
        end)
    end)
end

-- Movement.
local movement = makePanel(home, "Movement", UDim2.fromScale(0.525, 0.245),
    UDim2.fromScale(0.455, 0.255))
makeSectionTitle(movement, "⚝", "Movement")
makeLabel(movement, "WalkSpeed", UDim2.fromScale(0.04, 0.30),
    UDim2.fromScale(0.25, 0.15), 14, C.muted)
local speedValue = makeLabel(movement, "16", UDim2.fromScale(0.57, 0.29),
    UDim2.fromScale(0.13, 0.16), 15, C.text)
local speedMinus = makeButton(movement, "−", UDim2.fromScale(0.74, 0.27),
    UDim2.fromScale(0.09, 0.19), 18)
local speedPlus = makeButton(movement, "+", UDim2.fromScale(0.85, 0.27),
    UDim2.fromScale(0.09, 0.19), 18)

makeLabel(movement, "JumpPower", UDim2.fromScale(0.04, 0.51),
    UDim2.fromScale(0.25, 0.15), 14, C.muted)
local jumpValue = makeLabel(movement, "50", UDim2.fromScale(0.57, 0.50),
    UDim2.fromScale(0.13, 0.16), 15, C.text)
local jumpMinus = makeButton(movement, "−", UDim2.fromScale(0.74, 0.48),
    UDim2.fromScale(0.09, 0.19), 18)
local jumpPlus = makeButton(movement, "+", UDim2.fromScale(0.85, 0.48),
    UDim2.fromScale(0.09, 0.19), 18)

local sprintToggle = makeToggle(movement, "Sprint (visual demo)",
    UDim2.fromScale(0.025, 0.72), false)

local speed, jump = 16, 50
speedMinus.MouseButton1Click:Connect(function()
    speed = math.max(0, speed - 1)
    speedValue.Text = tostring(speed)
end)
speedPlus.MouseButton1Click:Connect(function()
    speed = math.min(100, speed + 1)
    speedValue.Text = tostring(speed)
end)
jumpMinus.MouseButton1Click:Connect(function()
    jump = math.max(0, jump - 5)
    jumpValue.Text = tostring(jump)
end)
jumpPlus.MouseButton1Click:Connect(function()
    jump = math.min(200, jump + 5)
    jumpValue.Text = tostring(jump)
end)

-- Console.
local console = makePanel(home, "Console", UDim2.fromScale(0.02, 0.525),
    UDim2.fromScale(0.49, 0.445))
makeSectionTitle(console, ">_", "Console")
local clear = makeButton(console, "Clear", UDim2.new(1, -95, 0, 8),
    UDim2.fromOffset(78, 28), 12)
local log = makeFrame(console, "Log", UDim2.fromScale(0.025, 0.19),
    UDim2.fromScale(0.95, 0.58), Color3.fromRGB(8, 3, 16), 0.12, 12)

local logText = makeLabel(log,
    "[NEXUS] Loaded successfully!\n[INFO] Welcome to Nexus v2.0 ♡\n[INFO] UI-only demo ready.",
    UDim2.fromScale(0.025, 0.05), UDim2.fromScale(0.95, 0.90),
    14, C.text, Enum.Font.Code)
logText.TextYAlignment = Enum.TextYAlignment.Top

local input = Instance.new("TextBox")
input.Position = UDim2.fromScale(0.025, 0.81)
input.Size = UDim2.fromScale(0.95, 0.14)
input.PlaceholderText = "Type a message..."
input.Text = ""
input.ClearTextOnFocus = false
input.TextColor3 = C.text
input.PlaceholderColor3 = C.muted
input.TextSize = 14
input.Font = Enum.Font.Code
input.BackgroundColor3 = C.panel2
input.BackgroundTransparency = 0.12
input.BorderSizePixel = 0
input.Parent = console
corner(input, 12)
stroke(input, 0.5)

input.FocusLost:Connect(function(enterPressed)
    if enterPressed and input.Text ~= "" then
        logText.Text = logText.Text .. "\n> " .. input.Text
        input.Text = ""
    end
end)

clear.MouseButton1Click:Connect(function()
    logText.Text = ""
end)

-- Visuals.
local visuals = makePanel(home, "Visuals", UDim2.fromScale(0.525, 0.525),
    UDim2.fromScale(0.455, 0.215))
makeSectionTitle(visuals, "◎", "Visuals")
makeToggle(visuals, "Fullbright (visual demo)", UDim2.fromScale(0.025, 0.23), false)
makeToggle(visuals, "Hide UI", UDim2.fromScale(0.025, 0.47), false)
makeToggle(visuals, "Custom Crosshair (visual demo)", UDim2.fromScale(0.025, 0.71), false)

-- Customization.
local custom = makePanel(home, "Customization", UDim2.fromScale(0.525, 0.765),
    UDim2.fromScale(0.455, 0.205))
makeSectionTitle(custom, "✿", "Customization")
makeLabel(custom, "Theme", UDim2.fromScale(0.04, 0.30),
    UDim2.fromScale(0.20, 0.17), 13, C.muted)

local themeColors = {
    C.purple,
    Color3.fromRGB(235, 55, 150),
    Color3.fromRGB(70, 115, 255),
    Color3.fromRGB(115, 55, 165),
}
for i, color in ipairs(themeColors) do
    local dot = Instance.new("TextButton")
    dot.Size = UDim2.fromOffset(22, 22)
    dot.Position = UDim2.new(0.43 + (i - 1) * 0.105, 0, 0.29, 0)
    dot.BackgroundColor3 = color
    dot.Text = ""
    dot.Parent = custom
    corner(dot, 20)
    stroke(dot, 0.15, 1.2)
    dot.MouseButton1Click:Connect(function()
        for _, item in ipairs(gui:GetDescendants()) do
            if item:IsA("UIStroke") then item.Color = color end
        end
    end)
end

makeLabel(custom, "UI Transparency", UDim2.fromScale(0.04, 0.60),
    UDim2.fromScale(0.28, 0.17), 13, C.muted)
local transparencyTrack = makeFrame(custom, "TransparencyTrack",
    UDim2.fromScale(0.43, 0.65), UDim2.fromScale(0.39, 0.035), C.panel2, 0, 8)
local transparencyFill = makeFrame(transparencyTrack, "Fill",
    UDim2.fromScale(0, 0), UDim2.fromScale(0.7, 1), C.purple, 0, 8)
local transparencyValue = makeLabel(custom, "70%", UDim2.fromScale(0.85, 0.57),
    UDim2.fromScale(0.10, 0.22), 13, C.text)

local save = makeButton(custom, "▣   Save Settings",
    UDim2.fromScale(0.30, 0.78), UDim2.fromScale(0.42, 0.17), 13)
save.MouseButton1Click:Connect(function()
    save.Text = "✓   Settings Saved"
    task.delay(1.5, function()
        if save.Parent then save.Text = "▣   Save Settings" end
    end)
end)

-- Simple placeholder pages for the other tabs.
local function buildPlaceholder(pageName, heading, description)
    local page = pages[pageName]
    local panel = makePanel(page, "PagePanel", UDim2.fromScale(0.02, 0.025),
        UDim2.fromScale(0.96, 0.94))
    makeLabel(panel, heading, UDim2.fromScale(0.04, 0.06),
        UDim2.fromScale(0.90, 0.10), 25, C.bright, Enum.Font.GothamBold)
    makeLabel(panel, description, UDim2.fromScale(0.04, 0.20),
        UDim2.fromScale(0.90, 0.18), 15, C.muted)
end

buildPlaceholder("Scripts", "Scripts", "A visual placeholder for your own permitted Roblox Studio tools.")
buildPlaceholder("Player", "Player", "Player information and profile options.")
buildPlaceholder("Visuals", "Visuals", "Visual interface preferences.")
buildPlaceholder("Utility", "Utility", "Convenience options for this UI.")
buildPlaceholder("Customization", "Customization", "Theme and appearance settings.")
buildPlaceholder("Console", "Console", "Console output and text input.")
buildPlaceholder("About", "About Nexus", "Nexus v2.0 — community-made UI mockup.")

-- Navigation.
for _, item in ipairs(navItems) do
    local title = item[2]
    navButtons[title].MouseButton1Click:Connect(function()
        currentTab = title
        for name, page in pairs(pages) do
            page.Visible = name == title
        end
        for name, button in pairs(navButtons) do
            button.BackgroundColor3 = name == title and Color3.fromRGB(88, 30, 140) or C.panel2
            button.TextColor3 = name == title and C.text or C.muted
        end
    end)
end

-- Responsive scaling for smaller screens.
local scale = Instance.new("UIScale")
scale.Scale = 1
scale.Parent = main

local function updateScale()
    local camera = workspace.CurrentCamera
    if not camera then return end
    local viewport = camera.ViewportSize
    scale.Scale = math.clamp(math.min(viewport.X / 1200, viewport.Y / 700), 0.62, 1)
end

updateScale()
if workspace.CurrentCamera then
    workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(updateScale)
end

print("[NEXUS] UI loaded successfully.")
