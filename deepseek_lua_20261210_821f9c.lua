--[[
    Red path — Universal Feature Hub
    Single-file build. Fixed load order, safe Notify, full UI.
    Executor: local script, gethui-safe.
--]]

local Players      = game:GetService("Players")
local RunService   = game:GetService("RunService")
local UserInput    = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Lighting     = game:GetService("Lighting")
local Workspace    = game:GetService("Workspace")
local HttpService  = game:GetService("HttpService")

local LP  = Players.LocalPlayer
local Cam = Workspace.CurrentCamera

-- ============================================================
-- Hub state
-- ============================================================
local Hub = {
    Features = {
        Godmode      = false,
        Noclip       = false,
        Speed        = false,
        InfJump      = false,
        Fullbright   = false,
        AntiAFK      = false,
        NoRecoil     = false,
        NoSpread     = false,
        FastReload   = false,
        FastFire     = false,
        InfAmmo      = false,
        NPC_ESP      = false,
        NPC_Aimbot   = false,
        Wallcheck    = true,
        ESP_HealthBar= false,
        ESP_Tracer   = false,
        ESP_Skeleton = false,
        HitboxExpand = false,
        SilentAim    = false,
    },
    Values = {
        Speed        = 60,
        JumpPower    = 100,
        FireRateMul  = 5,
        ReloadMul    = 5,
        ESPColor     = Color3.fromRGB(255, 40, 40),
        FOV          = 300,
        Smoothness   = 6,
        AimPart      = "Head",
        TargetType   = "All",
        HitboxSize   = 2,
    },
    Connections = {},
    NPCStore    = {},
    Themes      = {},
    Theme       = "Red path",
    Weapon      = {},
}
_G.RedPath = Hub

-- safe notify (buffers until UI ready)
local pendingNotes = {}
local uiReady = false
Hub.Notify = function(msg, dur)
    if uiReady and Hub._NotifyImpl then
        Hub._NotifyImpl(msg, dur)
    else
        table.insert(pendingNotes, {msg = msg, dur = dur})
    end
end

-- ============================================================
-- Theme
-- ============================================================
Hub.Themes["Red path"] = {
    BG=Color3.fromRGB(14,8,10), Panel=Color3.fromRGB(26,12,16),
    Row=Color3.fromRGB(38,16,22), Accent=Color3.fromRGB(255,40,60),
    AccentDim=Color3.fromRGB(140,20,30), Text=Color3.fromRGB(230,210,215),
    SubText=Color3.fromRGB(150,120,128), Stroke=Color3.fromRGB(255,40,60),
}
Hub.Themes["Bloodmoon"] = {
    BG=Color3.fromRGB(10,0,0), Panel=Color3.fromRGB(22,4,4),
    Row=Color3.fromRGB(34,8,8), Accent=Color3.fromRGB(255,10,10),
    AccentDim=Color3.fromRGB(120,0,0), Text=Color3.fromRGB(255,220,220),
    SubText=Color3.fromRGB(160,90,90), Stroke=Color3.fromRGB(255,0,0),
}
Hub.Themes["Void"] = {
    BG=Color3.fromRGB(8,8,12), Panel=Color3.fromRGB(16,16,24),
    Row=Color3.fromRGB(26,26,38), Accent=Color3.fromRGB(180,60,255),
    AccentDim=Color3.fromRGB(80,20,130), Text=Color3.fromRGB(220,215,235),
    SubText=Color3.fromRGB(130,120,150), Stroke=Color3.fromRGB(180,60,255),
}

function Hub.ApplyTheme(name)
    local t = Hub.Themes[name] or Hub.Themes["Red path"]
    Hub.Theme = name
    local gui = _G.RedPathUI
    if not gui then return end
    for _, obj in ipairs(gui:GetDescendants()) do
        local role = obj:GetAttribute("T")
        if role then
            if role == "bg" and obj.BackgroundColor3 then obj.BackgroundColor3 = t.BG end
            if role == "panel" and obj.BackgroundColor3 then obj.BackgroundColor3 = t.Panel end
            if role == "row" and obj.BackgroundColor3 then obj.BackgroundColor3 = t.Row end
            if role == "accent" then
                if obj:IsA("TextLabel") or obj:IsA("TextButton") then obj.TextColor3 = t.Accent end
                if obj:IsA("Frame") then obj.BackgroundColor3 = t.Accent end
                if obj:IsA("UIStroke") then obj.Color = t.Stroke end
            end
            if role == "text" and (obj:IsA("TextLabel") or obj:IsA("TextButton")) then obj.TextColor3 = t.Text end
            if role == "sub" and (obj:IsA("TextLabel") or obj:IsA("TextButton")) then obj.TextColor3 = t.SubText end
        end
    end
end

-- ============================================================
-- UI Root
-- ============================================================
local gui = Instance.new("ScreenGui")
gui.Name = "RedPathHub"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 999
gui.Parent = (gethui and gethui()) or LP:WaitForChild("PlayerGui")
_G.RedPathUI = gui

local function theme() return Hub.Themes[Hub.Theme] or Hub.Themes["Red path"] end
local function tag(obj, role) obj:SetAttribute("T", role); return obj end

-- ============================================================
-- Notifications
-- ============================================================
local NoteHolder = Instance.new("Frame")
NoteHolder.Name = "Notes"
NoteHolder.BackgroundTransparency = 1
NoteHolder.AnchorPoint = Vector2.new(1, 1)
NoteHolder.Position = UDim2.new(1, -16, 1, -16)
NoteHolder.Size = UDim2.fromOffset(260, 400)
NoteHolder.Parent = gui
local NoteLayout = Instance.new("UIListLayout", NoteHolder)
NoteLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
NoteLayout.SortOrder = Enum.SortOrder.LayoutOrder
NoteLayout.Padding = UDim.new(0, 6)

Hub._NotifyImpl = function(msg, dur)
    dur = dur or 2.5
    local t = theme()
    local f = Instance.new("Frame")
    f.Size = UDim2.new(1, 0, 0, 34)
    f.BackgroundColor3 = t.Panel
    f.BackgroundTransparency = 1
    f.Parent = NoteHolder
    Instance.new("UICorner", f).CornerRadius = UDim.new(0, 6)
    local s = Instance.new("UIStroke", f)
    s.Color = t.Accent
    s.Transparency = 0.3
    local lbl = Instance.new("TextLabel")
    lbl.Size = UDim2.new(1, -16, 1, 0)
    lbl.Position = UDim2.fromOffset(8, 0)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 13
    lbl.TextColor3 = t.Text
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Text = msg
    lbl.Parent = f
    TweenService:Create(f, TweenInfo.new(0.2), {BackgroundTransparency = 0}):Play()
    task.delay(dur, function()
        TweenService:Create(f, TweenInfo.new(0.25), {BackgroundTransparency = 1}):Play()
        task.wait(0.3)
        f:Destroy()
    end)
end
uiReady = true
for _, n in ipairs(pendingNotes) do Hub._NotifyImpl(n.msg, n.dur) end
pendingNotes = {}

-- ============================================================
-- Watermark + FPS
-- ============================================================
local wm = tag(Instance.new("TextLabel"), "accent")
wm.Name = "Watermark"
wm.Size = UDim2.fromOffset(200, 26)
wm.Position = UDim2.new(0, 16, 0, 16)
wm.BackgroundTransparency = 0.6
wm.BackgroundColor3 = theme().BG
wm.Font = Enum.Font.Code
wm.TextSize = 13
wm.Text = "  red path  |  nyx"
wm.TextXAlignment = Enum.TextXAlignment.Left
wm.Parent = gui
Instance.new("UICorner", wm).CornerRadius = UDim.new(0, 4)
local wmStroke = Instance.new("UIStroke", wm)
wmStroke.Color = theme().Accent
wmStroke.Transparency = 0.4

local fpsAcc, fpsCount = 0, 0
RunService.Heartbeat:Connect(function(dt)
    fpsAcc = fpsAcc + dt; fpsCount = fpsCount + 1
    if fpsAcc >= 1 then
        wm.Text = string.format("  red path  |  nyx  |  %d fps", math.floor(fpsCount / fpsAcc))
        fpsAcc, fpsCount = 0, 0
    end
end)

-- ============================================================
-- Main window
-- ============================================================
local Main = tag(Instance.new("Frame"), "bg")
Main.Name = "Main"
Main.Size = UDim2.fromOffset(520, 400)
Main.Position = UDim2.fromScale(0.5, 0.5)
Main.AnchorPoint = Vector2.new(0.5, 0.5)
Main.BorderSizePixel = 0
Main.Active = true
Main.ClipsDescendants = true
Main.Parent = gui
Instance.new("UICorner", Main).CornerRadius = UDim.new(0, 10)
local mainStroke = Instance.new("UIStroke", Main)
mainStroke.Color = theme().Accent
mainStroke.Transparency = 0.35

local Header = tag(Instance.new("Frame"), "panel")
Header.Size = UDim2.new(1, 0, 0, 38)
Header.BorderSizePixel = 0
Header.Parent = Main

local Title = tag(Instance.new("TextLabel"), "accent")
Title.Size = UDim2.new(0.6, 0, 1, 0)
Title.Position = UDim2.fromOffset(14, 0)
Title.BackgroundTransparency = 1
Title.Font = Enum.Font.Code
Title.TextSize = 16
Title.TextXAlignment = Enum.TextXAlignment.Left
Title.Text = "red path"
Title.Parent = Header

local CloseBtn = tag(Instance.new("TextButton"), "sub")
CloseBtn.Size = UDim2.fromOffset(24, 24)
CloseBtn.Position = UDim2.new(1, -34, 0, 7)
CloseBtn.BackgroundColor3 = theme().Row
CloseBtn.BorderSizePixel = 0
CloseBtn.Font = Enum.Font.Code
CloseBtn.TextSize = 14
CloseBtn.Text = "×"
CloseBtn.Parent = Header
Instance.new("UICorner", CloseBtn).CornerRadius = UDim.new(0, 4)
CloseBtn.MouseButton1Click:Connect(function() Main.Visible = not Main.Visible end)

-- drag
do
    local dragging, startPos, startMouse = false, nil, nil
    Header.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true; startPos = Main.Position; startMouse = i.Position
        end
    end)
    UserInput.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end)
    UserInput.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
            local d = i.Position - startMouse
            Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                                      startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
end

local TabsBar = tag(Instance.new("Frame"), "bg")
TabsBar.Size = UDim2.new(0, 110, 1, -38)
TabsBar.Position = UDim2.fromOffset(0, 38)
TabsBar.BorderSizePixel = 0
TabsBar.Parent = Main
local tabLayout = Instance.new("UIListLayout", TabsBar)
tabLayout.Padding = UDim.new(0, 2)
tabLayout.SortOrder = Enum.SortOrder.LayoutOrder

local Content = tag(Instance.new("Frame"), "bg")
Content.Size = UDim2.new(1, -110, 1, -38)
Content.Position = UDim2.fromOffset(110, 38)
Content.BorderSizePixel = 0
Content.ClipsDescendants = true
Content.Parent = Main

local Pages = {}
local function newPage(name)
    local p = Instance.new("ScrollingFrame")
    p.Name = name
    p.Size = UDim2.fromScale(1, 1)
    p.BackgroundTransparency = 1
    p.BorderSizePixel = 0
    p.ScrollBarThickness = 4
    p.ScrollBarImageColor3 = theme().Accent
    p.CanvasSize = UDim2.new(0, 0, 0, 0)
    p.AutomaticCanvasSize = Enum.AutomaticSize.Y
    p.Visible = false
    p.Parent = Content
    local l = Instance.new("UIListLayout", p)
    l.Padding = UDim.new(0, 6)
    l.SortOrder = Enum.SortOrder.LayoutOrder
    local pad = Instance.new("UIPadding", p)
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    Pages[name] = p
    return p
end

local function newTabButton(name, order)
    local b = tag(Instance.new("TextButton"), "sub")
    b.Size = UDim2.new(1, -4, 0, 28)
    b.LayoutOrder = order
    b.BackgroundColor3 = theme().Panel
    b.BorderSizePixel = 0
    b.Font = Enum.Font.Code
    b.TextSize = 13
    b.TextXAlignment = Enum.TextXAlignment.Left
    b.Text = "  " .. name
    b.Parent = TabsBar
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 4)
    b.MouseButton1Click:Connect(function()
        for _, p in pairs(Pages) do p.Visible = false end
        Pages[name].Visible = true
    end)
end

-- ============================================================
-- Widgets
-- ============================================================
local function makeToggle(page, label, get, set)
    local row = tag(Instance.new("TextButton"), "row")
    row.Size = UDim2.new(1, -4, 0, 28)
    row.BorderSizePixel = 0
    row.Text = ""
    row.Parent = page
    Instance.new("UICorner", row).CornerRadius = UDim.new(0, 5)
    local lbl = tag(Instance.new("TextLabel"), "text")
    lbl.Size = UDim2.new(1, -50, 1, 0)
    lbl.Position = UDim2.fromOffset(10, 0)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 13
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Text = label
    lbl.Parent = row
    local pill = Instance.new("Frame")
    pill.Size = UDim2.fromOffset(32, 16)
    pill.Position = UDim2.new(1, -42, 0.5, -8)
    pill.BackgroundColor3 = theme().AccentDim
    pill.Parent = row
    Instance.new("UICorner", pill).CornerRadius = UDim.new(1, 0)
    local knob = Instance.new("Frame")
    knob.Size = UDim2.fromOffset(12, 12)
    knob.Position = UDim2.fromOffset(2, 2)
    knob.BackgroundColor3 = Color3.fromRGB(200, 200, 200)
    knob.Parent = pill
    Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)
    local function render()
        local on = get()
        TweenService:Create(pill, TweenInfo.new(0.15), {
            BackgroundColor3 = on and theme().Accent or theme().AccentDim
        }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), {
            Position = on and UDim2.new(1, -14, 0, 2) or UDim2.fromOffset(2, 2)
        }):Play()
    end
    row.MouseButton1Click:Connect(function() set(not get()); render() end)
    render()
end

local function makeSlider(page, label, min, max, get, set)
    local holder = tag(Instance.new("Frame"), "row")
    holder.Size = UDim2.new(1, -4, 0, 44)
    holder.BorderSizePixel = 0
    holder.Parent = page
    Instance.new("UICorner", holder).CornerRadius = UDim.new(0, 5)
    local lbl = tag(Instance.new("TextLabel"), "text")
    lbl.Size = UDim2.new(1, -70, 0, 22)
    lbl.Position = UDim2.fromOffset(10, 2)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 13
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Text = label
    lbl.Parent = holder
    local val = tag(Instance.new("TextLabel"), "accent")
    val.Size = UDim2.fromOffset(60, 22)
    val.Position = UDim2.new(1, -70, 0, 2)
    val.BackgroundTransparency = 1
    val.Font = Enum.Font.Code
    val.TextSize = 13
    val.TextXAlignment = Enum.TextXAlignment.Right
    val.Text = tostring(get())
    val.Parent = holder
    local bar = tag(Instance.new("Frame"), "panel")
    bar.Size = UDim2.new(1, -20, 0, 6)
    bar.Position = UDim2.new(0, 10, 1, -14)
    bar.BorderSizePixel = 0
    bar.Parent = holder
    Instance.new("UICorner", bar).CornerRadius = UDim.new(1, 0)
    local fill = tag(Instance.new("Frame"), "accent")
    fill.Size = UDim2.new((get() - min) / (max - min), 0, 1, 0)
    fill.BorderSizePixel = 0
    fill.Parent = bar
    Instance.new("UICorner", fill).CornerRadius = UDim.new(1, 0)
    local dragging = false
    local function update(input)
        local rel = math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
        local v = math.floor((min + (max - min) * rel) * 10 + 0.5) / 10
        set(v); fill.Size = UDim2.new(rel, 0, 1, 0); val.Text = tostring(v)
    end
    bar.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = true; update(i) end end)
    UserInput.InputEnded:Connect(function(i) if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end end)
    UserInput.InputChanged:Connect(function(i) if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then update(i) end end)
end

local function makeDropdown(page, label, options, get, set)
    local holder = tag(Instance.new("Frame"), "row")
    holder.Size = UDim2.new(1, -4, 0, 28)
    holder.BorderSizePixel = 0
    holder.ClipsDescendants = true
    holder.Parent = page
    Instance.new("UICorner", holder).CornerRadius = UDim.new(0, 5)
    local lbl = tag(Instance.new("TextLabel"), "text")
    lbl.Size = UDim2.new(0.5, 0, 0, 28)
    lbl.Position = UDim2.fromOffset(10, 0)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 13
    lbl.TextXAlignment = Enum.TextXAlignment.Left
    lbl.Text = label
    lbl.Parent = holder
    local cur = tag(Instance.new("TextLabel"), "accent")
    cur.Size = UDim2.new(0.5, -14, 0, 28)
    cur.Position = UDim2.new(0.5, 4, 0, 0)
    cur.BackgroundTransparency = 1
    cur.Font = Enum.Font.Code
    cur.TextSize = 13
    cur.TextXAlignment = Enum.TextXAlignment.Right
    cur.Text = tostring(get())
    cur.Parent = holder
    local btn = Instance.new("TextButton")
    btn.Size = UDim2.fromScale(1, 1)
    btn.BackgroundTransparency = 1
    btn.Text = ""
    btn.Parent = holder
    local open = false
    local list = tag(Instance.new("Frame"), "panel")
    list.Size = UDim2.new(1, 0, 0, 0)
    list.Position = UDim2.new(0, 0, 1, 2)
    list.BorderSizePixel = 0
    list.ClipsDescendants = true
    list.Visible = false
    list.ZIndex = 10
    list.Parent = holder
    Instance.new("UICorner", list).CornerRadius = UDim.new(0, 5)
    local lay = Instance.new("UIListLayout", list)
    lay.Padding = UDim.new(0, 1)
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    for i, opt in ipairs(options) do
        local o = tag(Instance.new("TextButton"), "text")
        o.Size = UDim2.new(1, 0, 0, 24)
        o.LayoutOrder = i
        o.BackgroundColor3 = theme().Row
        o.BorderSizePixel = 0
        o.Font = Enum.Font.Code
        o.TextSize = 12
        o.Text = opt
        o.ZIndex = 11
        o.Parent = list
        o.MouseButton1Click:Connect(function()
            set(opt); cur.Text = opt; open = false; list.Visible = false
            holder.Size = UDim2.new(1, -4, 0, 28)
        end)
    end
    btn.MouseButton1Click:Connect(function()
        open = not open
        list.Visible = open
        if open then
            list.Size = UDim2.new(1, 0, 0, #options * 25)
            holder.Size = UDim2.new(1, -4, 0, 28 + #options * 25)
        else
            holder.Size = UDim2.new(1, -4, 0, 28)
        end
    end)
end

local function makeButton(page, label, callback)
    local b = tag(Instance.new("TextButton"), "row")
    b.Size = UDim2.new(1, -4, 0, 28)
    b.BorderSizePixel = 0
    b.Font = Enum.Font.Code
    b.TextSize = 13
    b.Text = label
    b.Parent = page
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    b.MouseButton1Click:Connect(callback)
end

-- ============================================================
-- Build pages
-- ============================================================
local pCombat  = newPage("Combat")
local pWeapon  = newPage("Weapon")
local pNPC     = newPage("NPC")
local pVisuals = newPage("Visuals")
local pTheme   = newPage("Theme")
local pConfig  = newPage("Config")
local pMisc    = newPage("Misc")

newTabButton("Combat",  1)
newTabButton("Weapon",  2)
newTabButton("NPC",     3)
newTabButton("Visuals", 4)
newTabButton("Theme",   5)
newTabButton("Config",  6)
newTabButton("Misc",    7)
Pages["Combat"].Visible = true

local F = Hub.Features

-- Combat
makeToggle(pCombat, "Godmode",       function() return F.Godmode end, function(v) F.Godmode = v end)
makeToggle(pCombat, "Noclip",        function() return F.Noclip end,  function(v) F.Noclip = v end)
makeToggle(pCombat, "Speed hack",    function() return F.Speed end,   function(v) F.Speed = v end)
makeToggle(pCombat, "Infinite jump", function() return F.InfJump end, function(v) F.InfJump = v end)
makeToggle(pCombat, "Anti-AFK",      function() return F.AntiAFK end, function(v) F.AntiAFK = v end)
makeSlider(pCombat, "Speed", 16, 200, function() return Hub.Values.Speed end, function(v) Hub.Values.Speed = v end)
makeSlider(pCombat, "Jump power", 50, 500, function() return Hub.Values.JumpPower end, function(v) Hub.Values.JumpPower = v end)

-- Weapon
makeButton(pWeapon, "Scan equipped tool", function()
    local found = Hub.Weapon.Scan and Hub.Weapon.Scan()
    if found then
        local n = 0
        for _, g in pairs(found) do for _ in pairs(g) do n = n + 1 end end
        Hub.Notify("scanned: " .. n .. " stat(s)")
    else
        Hub.Notify("no tool equipped")
    end
end)
local function reapply() if Hub.Weapon.ApplyAll then Hub.Weapon.ApplyAll() end end
makeToggle(pWeapon, "No recoil",     function() return F.NoRecoil end,   function(v) F.NoRecoil = v; reapply() end)
makeToggle(pWeapon, "No spread",     function() return F.NoSpread end,   function(v) F.NoSpread = v; reapply() end)
makeToggle(pWeapon, "Fast reload",   function() return F.FastReload end, function(v) F.FastReload = v; reapply() end)
makeToggle(pWeapon, "Fast fire",     function() return F.FastFire end,   function(v) F.FastFire = v; reapply() end)
makeToggle(pWeapon, "Infinite ammo", function() return F.InfAmmo end,    function(v) F.InfAmmo = v; reapply() end)
makeSlider(pWeapon, "Fire rate mult", 1, 20, function() return Hub.Values.FireRateMul end, function(v) Hub.Values.FireRateMul = v end)
makeSlider(pWeapon, "Reload mult",    1, 20, function() return Hub.Values.ReloadMul end,  function(v) Hub.Values.ReloadMul = v end)

-- NPC
makeToggle(pNPC, "NPC ESP",     function() return F.NPC_ESP end,   function(v) F.NPC_ESP = v end)
makeToggle(pNPC, "NPC Aimbot",  function() return F.NPC_Aimbot end, function(v) F.NPC_Aimbot = v end)
makeToggle(pNPC, "Wallcheck",   function() return F.Wallcheck end, function(v) F.Wallcheck = v end)
makeDropdown(pNPC, "Target type", {"All","Zombie","Humanoid","Rig"},
    function() return Hub.Values.TargetType end, function(v) Hub.Values.TargetType = v end)
makeDropdown(pNPC, "Aim part", {"Head","Torso","HumanoidRootPart"},
    function() return Hub.Values.AimPart end, function(v) Hub.Values.AimPart = v end)
makeSlider(pNPC, "FOV", 50, 800, function() return Hub.Values.FOV end, function(v) Hub.Values.FOV = v end)
makeSlider(pNPC, "Smoothness", 1, 20, function() return Hub.Values.Smoothness end, function(v) Hub.Values.Smoothness = v end)

-- Visuals
makeToggle(pVisuals, "Fullbright",      function() return F.Fullbright end,   function(v) F.Fullbright = v end)
makeToggle(pVisuals, "ESP health bar",  function() return F.ESP_HealthBar end, function(v) F.ESP_HealthBar = v end)
makeToggle(pVisuals, "ESP tracer",      function() return F.ESP_Tracer end,   function(v) F.ESP_Tracer = v end)
makeToggle(pVisuals, "ESP skeleton",    function() return F.ESP_Skeleton end, function(v) F.ESP_Skeleton = v end)
makeToggle(pVisuals, "Hitbox expand",   function() return F.HitboxExpand end, function(v) F.HitboxExpand = v end)
makeSlider(pVisuals, "Hitbox size", 1, 6, function() return Hub.Values.HitboxSize end, function(v) Hub.Values.HitboxSize = v end)

-- Theme
for name in pairs(Hub.Themes) do
    makeButton(pTheme, "Apply: " .. name, function()
        Hub.ApplyTheme(name)
        Hub.Notify("theme: " .. name)
    end)
end

-- Config
local CONFIG_PATH = "redpath_config.json"
function Hub.SaveConfig()
    local data = {
        Features = Hub.Features,
        Values = {
            Speed = Hub.Values.Speed, JumpPower = Hub.Values.JumpPower,
            FireRateMul = Hub.Values.FireRateMul, ReloadMul = Hub.Values.ReloadMul,
            FOV = Hub.Values.FOV, Smoothness = Hub.Values.Smoothness,
            AimPart = Hub.Values.AimPart, TargetType = Hub.Values.TargetType,
            HitboxSize = Hub.Values.HitboxSize, Theme = Hub.Theme,
            ESPColor = {Hub.Values.ESPColor.R, Hub.Values.ESPColor.G, Hub.Values.ESPColor.B},
        },
    }
    local ok, enc = pcall(HttpService.JSONEncode, HttpService, data)
    if not ok then return false end
    if writefile then pcall(writefile, CONFIG_PATH, enc); return true end
    return false
end
function Hub.LoadConfig()
    if not (isfile and isfile(CONFIG_PATH)) then return false end
    local ok, raw = pcall(readfile, CONFIG_PATH)
    if not ok then return false end
    local ok2, data = pcall(HttpService.JSONDecode, HttpService, raw)
    if not ok2 or type(data) ~= "table" then return false end
    if data.Features then for k, v in pairs(data.Features) do Hub.Features[k] = v end end
    if data.Values then
        local v = data.Values
        if v.Speed then Hub.Values.Speed = v.Speed end
        if v.JumpPower then Hub.Values.JumpPower = v.JumpPower end
        if v.FireRateMul then Hub.Values.FireRateMul = v.FireRateMul end
        if v.ReloadMul then Hub.Values.ReloadMul = v.ReloadMul end
        if v.FOV then Hub.Values.FOV = v.FOV end
        if v.Smoothness then Hub.Values.Smoothness = v.Smoothness end
        if v.AimPart then Hub.Values.AimPart = v.AimPart end
        if v.TargetType then Hub.Values.TargetType = v.TargetType end
        if v.HitboxSize then Hub.Values.HitboxSize = v.HitboxSize end
        if v.Theme then Hub.ApplyTheme(v.Theme) end
        if type(v.ESPColor) == "table" then
            Hub.Values.ESPColor = Color3.new(v.ESPColor[1] or 1, v.ESPColor[2] or 0, v.ESPColor[3] or 0)
        end
    end
    return true
end

makeButton(pConfig, "Save config", function()
    if Hub.SaveConfig() then Hub.Notify("config saved") else Hub.Notify("save failed") end
end)
makeButton(pConfig, "Load config", function()
    if Hub.LoadConfig() then Hub.Notify("config loaded") else Hub.Notify("load failed") end
end)

-- Misc
makeButton(pMisc, "Rejoin server", function()
    local ts = game:GetService("TeleportService")
    if game.JobId ~= "" then ts:TeleportToPlaceInstance(game.PlaceId, game.JobId, LP)
    else ts:Teleport(game.PlaceId, LP) end
end)

-- ============================================================
-- Weapon system
-- ============================================================
local WEAPON_KEYS = {
    Recoil   = {"Recoil","Kick","CameraRecoil","RecoilAmount"},
    Spread   = {"Spread","Accuracy","Bloom"},
    FireRate = {"FireRate","FireDelay","Cooldown","RateOfFire"},
    Reload   = {"ReloadTime","ReloadSpeed","ReloadDuration"},
    Ammo     = {"Ammo","Clip","Magazine","CurrentAmmo"},
}
local Weapon = Hub.Weapon
Weapon.Current, Weapon.Found = nil, nil

local function scanTool(tool)
    local found = {}
    for stat, keys in pairs(WEAPON_KEYS) do
        found[stat] = {}
        for _, k in ipairs(keys) do
            local a = tool:GetAttribute(k)
            if a ~= nil then found[stat][k] = {kind="attribute", value=a} end
            local c = tool:FindFirstChild(k)
            if c and (c:IsA("NumberValue") or c:IsA("IntValue")) then
                found[stat][k] = {kind="value", value=c.Value, inst=c}
            end
        end
    end
    return found
end

function Weapon.Scan()
    local char = LP.Character
    if not char then return nil end
    local tool = char:FindFirstChildOfClass("Tool")
    if not tool then return nil end
    Weapon.Current = tool
    Weapon.Found = scanTool(tool)
    return Weapon.Found
end

function Weapon.Set(stat, key, v)
    if not Weapon.Current then return false end
    local e = Weapon.Found and Weapon.Found[stat] and Weapon.Found[stat][key]
    if not e then return false end
    if e.kind == "value" then e.inst.Value = v
    else pcall(function() Weapon.Current:SetAttribute(key, v) end) end
    return true
end

function Weapon.ApplyAll()
    if not Weapon.Current then Weapon.Scan() end
    if not Weapon.Current then return end
    if F.NoRecoil then for _, k in ipairs(WEAPON_KEYS.Recoil) do pcall(Weapon.Set, "Recoil", k, 0) end end
    if F.NoSpread then for _, k in ipairs(WEAPON_KEYS.Spread) do pcall(Weapon.Set, "Spread", k, 0) end end
    if F.FastFire then
        for _, k in ipairs(WEAPON_KEYS.FireRate) do
            local e = Weapon.Found and Weapon.Found.FireRate and Weapon.Found.FireRate[k]
            if e then pcall(Weapon.Set, "FireRate", k, (e.value or 1) / math.max(1, Hub.Values.FireRateMul)) end
        end
    end
    if F.FastReload then
        for _, k in ipairs(WEAPON_KEYS.Reload) do
            local e = Weapon.Found and Weapon.Found.Reload and Weapon.Found.Reload[k]
            if e then pcall(Weapon.Set, "Reload", k, (e.value or 1) / math.max(1, Hub.Values.ReloadMul)) end
        end
    end
    if F.InfAmmo then for _, k in ipairs(WEAPON_KEYS.Ammo) do pcall(Weapon.Set, "Ammo", k, 9999) end end
end

LP.ChildAdded:Connect(function(c)
    if c:IsA("Tool") then task.wait(0.1); Weapon.Scan(); Weapon.ApplyAll() end
end)

-- ============================================================
-- NPC system
-- ============================================================
local function classify(model)
    local hum = model:FindFirstChildOfClass("Humanoid")
    if not hum then return nil end
    local n = model.Name:lower()
    if n:find("zombie") or n:find("walker") or n:find("undead") then return "Zombie" end
    if hum.RigType == Enum.HumanoidRigType.R15 or hum.RigType == Enum.HumanoidRigType.R6 then return "Humanoid" end
    return "Rig"
end

local function isNPC(model)
    if not model:IsA("Model") then return false end
    if model == LP.Character then return false end
    if Players:GetPlayerFromCharacter(model) then return false end
    return model:FindFirstChildOfClass("Humanoid") ~= nil
end

local function makeESPDrawing(model)
    local adornee = model:FindFirstChild("Head") or model.PrimaryPart or model
    local bb = Instance.new("BillboardGui")
    bb.Name = "RedPathESP"
    bb.Adornee = adornee
    bb.AlwaysOnTop = true
    bb.MaxDistance = 500
    bb.ResetOnSpawn = false
    bb.Parent = adornee
    local box = Instance.new("Frame")
    box.Name = "Box"
    box.BackgroundTransparency = 1
    box.BorderSizePixel = 0
    box.Parent = bb
    local stroke = Instance.new("UIStroke", box)
    stroke.Color = Hub.Values.ESPColor
    stroke.Thickness = 2
    stroke.Transparency = 0.1
    local nameTag = Instance.new("TextLabel")
    nameTag.BackgroundTransparency = 1
    nameTag.TextColor3 = Hub.Values.ESPColor
    nameTag.Font = Enum.Font.Code
    nameTag.TextSize = 13
    nameTag.Parent = bb
    local distTag = Instance.new("TextLabel")
    distTag.BackgroundTransparency = 1
    distTag.TextColor3 = Hub.Values.ESPColor
    distTag.Font = Enum.Font.Code
    distTag.TextSize = 11
    distTag.Parent = bb
    return {bb=bb, box=box, stroke=stroke, nameTag=nameTag, distTag=distTag}
end

local function destroyESP(e) if e and e.bb then e.bb:Destroy() end end

local function visible(part)
    if not F.Wallcheck then return true end
    local origin = Cam.CFrame.Position
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = {LP.Character, part.Parent}
    local hit = Workspace:Raycast(origin, part.Position - origin, params)
    return hit == nil or hit.Instance:IsDescendantOf(part.Parent)
end

-- FOV circle
local fovCircle = Instance.new("Frame")
fovCircle.Name = "FOV"
fovCircle.BackgroundTransparency = 1
fovCircle.AnchorPoint = Vector2.new(0.5, 0.5)
fovCircle.Size = UDim2.fromOffset(Hub.Values.FOV, Hub.Values.FOV)
fovCircle.Position = UDim2.fromScale(0.5, 0.5)
fovCircle.Visible = false
fovCircle.Parent = gui
local fovStroke = Instance.new("UIStroke", fovCircle)
fovStroke.Color = Hub.Values.ESPColor
fovStroke.Thickness = 1
fovStroke.Transparency = 0.4
Instance.new("UICorner", fovCircle).CornerRadius = UDim.new(1, 0)

local function findBestTarget()
    local best, bestDist = nil, Hub.Values.FOV
    local center = Vector2.new(Cam.ViewportSize.X/2, Cam.ViewportSize.Y/2)
    for _, model in ipairs(Workspace:GetChildren()) do
        if isNPC(model) then
            pcall(function()
                local hum = model:FindFirstChildOfClass("Humanoid")
                if not hum or hum.Health <= 0 then return end
                local cls = classify(model)
                if cls and (Hub.Values.TargetType == "All" or Hub.Values.TargetType == cls) then
                    local part = model:FindFirstChild(Hub.Values.AimPart) or model:FindFirstChild("Head")
                    if part and visible(part) then
                        local sp, onScreen = Cam:WorldToViewportPoint(part.Position)
                        if onScreen then
                            local d = (Vector2.new(sp.X, sp.Y) - center).Magnitude
                            if d < bestDist then best, bestDist = part, d end
                        end
                    end
                end
            end)
        end
    end
    return best
end

-- ============================================================
-- Render / feature loops
-- ============================================================
RunService.RenderStepped:Connect(function()
    if F.NPC_ESP then
        for _, model in ipairs(Workspace:GetChildren()) do
            if isNPC(model) and not Hub.NPCStore[model] then
                if model:FindFirstChildOfClass("Humanoid") then
                    Hub.NPCStore[model] = makeESPDrawing(model)
                end
            end
        end
    end

    for model, e in pairs(Hub.NPCStore) do
        if not F.NPC_ESP or not model.Parent or not isNPC(model) then
            destroyESP(e); Hub.NPCStore[model] = nil
        else
            local cls = classify(model)
            local ok = Hub.Values.TargetType == "All" or Hub.Values.TargetType == cls
            if not ok then e.bb.Enabled = false else
                local head = model:FindFirstChild("Head") or model.PrimaryPart
                e.bb.Enabled = visible(head or model) or not F.Wallcheck
                e.stroke.Color = Hub.Values.ESPColor
                e.nameTag.TextColor3 = Hub.Values.ESPColor
                e.distTag.TextColor3 = Hub.Values.ESPColor
                local ok2, cf, size = pcall(model.GetBoundingBox, model)
                if ok2 and cf and size then
                    local tl = Cam:WorldToViewportPoint(cf.Position + Vector3.new(size.X/2, size.Y/2, 0))
                    local br = Cam:WorldToViewportPoint(cf.Position - Vector3.new(size.X/2, size.Y/2, 0))
                    e.bb.Size = UDim2.fromOffset(math.abs(tl.X-br.X), math.abs(tl.Y-br.Y))
                    e.bb.Adornee = model.PrimaryPart or model
                end
                e.nameTag.Text = model.Name
                if head then
                    e.distTag.Text = string.format("%.0fm", (head.Position - Cam.CFrame.Position).Magnitude)
                end
            end
        end
    end

    -- FOV
    if F.NPC_Aimbot then
        fovCircle.Visible = true
        fovCircle.Size = UDim2.fromOffset(Hub.Values.FOV, Hub.Values.FOV)
        fovStroke.Color = Hub.Values.ESPColor
    else fovCircle.Visible = false end

    -- aimbot
    if F.NPC_Aimbot then
        local part = findBestTarget()
        if part then
            local targetCF = CFrame.new(Cam.CFrame.Position, part.Position)
            Cam.CFrame = Cam.CFrame:Lerp(targetCF, math.clamp(Hub.Values.Smoothness/20, 0.02, 0.5))
        end
    end
end)

RunService.Heartbeat:Connect(function()
    local char = LP.Character
    if not char then return end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")
    if not (hum and root) then return end

    if F.Godmode then hum.MaxHealth = math.huge; hum.Health = math.huge end
    if F.Speed then hum.WalkSpeed = Hub.Values.Speed end
    if F.InfJump then hum.UseJumpPower = true; hum.JumpPower = math.huge end
    if F.Noclip then
        for _, v in ipairs(char:GetDescendants()) do
            if v:IsA("BasePart") and v.CanCollide then v.CanCollide = false end
        end
    end
    if F.Fullbright then
        Lighting.Ambient = Color3.fromRGB(255,255,255)
        Lighting.FogEnd = math.huge
    end
    if F.AntiAFK then
        if root.Velocity.Magnitude < 0.1 then
            local vu = game:GetService("VirtualUser")
            pcall(function() vu:CaptureController(); vu:ClickButton2(Vector2.new()) end)
        end
    end
    if F.HitboxExpand then
        for _, model in ipairs(Workspace:GetChildren()) do
            if isNPC(model) then
                local head = model:FindFirstChild("Head")
                if head and head.Size ~= Vector3.new(2,2,2) * Hub.Values.HitboxSize then
                    head.Size = Vector3.new(2,2,2) * Hub.Values.HitboxSize
                    head.Transparency = 0.5
                    head.CanCollide = false
                end
            end
        end
    end
end)

-- boot
Hub.ApplyTheme(Hub.Theme)
Hub.Notify("red path booted", 3)
return Hub