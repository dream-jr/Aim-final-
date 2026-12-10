--[[
    Red path — UI.lua  (full tabbed builder)
    Depends on Hub tables already initialized by Main.lua.
    Tabs: Combat | Weapon | NPC | Visuals | Theme | Config | Misc
--]]

local TweenService = game:GetService("TweenService")
local UserInput    = game:GetService("UserInputService")
local RunService   = game:GetService("RunService")

local LP  = game:GetService("Players").LocalPlayer
local Hub = _G.RedPath

-- ============================================================
-- Root
-- ============================================================
local gui = Instance.new("ScreenGui")
gui.Name = "RedPathHub"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 999
gui.Parent = (gethui and gethui()) or LP:WaitForChild("PlayerGui")
_G.RedPathUI = gui

local function theme()
    return Hub.Themes[Hub.Theme] or Hub.Themes["Red path"]
end
local function tag(obj, role)
    obj:SetAttribute("T", role)
    return obj
end

-- ============================================================
-- Notification toast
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

function Hub.Notify(msg, dur)
    dur = dur or 2.5
    local f = tag(Instance.new("Frame"), "panel")
    f.Size = UDim2.new(1, 0, 0, 34)
    f.BackgroundTransparency = 1
    f.Parent = NoteHolder
    Instance.new("UICorner", f).CornerRadius = UDim.new(0, 6)
    local s = Instance.new("UIStroke", f)
    s.Color = theme().Accent
    s.Transparency = 0.3
    local lbl = tag(Instance.new("TextLabel"), "text")
    lbl.Size = UDim2.new(1, -16, 1, 0)
    lbl.Position = UDim2.fromOffset(8, 0)
    lbl.BackgroundTransparency = 1
    lbl.Font = Enum.Font.Code
    lbl.TextSize = 13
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

-- ============================================================
-- Watermark
-- ============================================================
local wm = tag(Instance.new("TextLabel"), "accent")
wm.Name = "Watermark"
wm.Size = UDim2.fromOffset(180, 26)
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

RunService.RenderStepped:Connect(function()
    local fps = math.floor(1 / RunService.RenderStepped:Wait())
    -- cheap FPS: use heartbeat delta
end)
local fpsAcc, fpsTime, fpsCount = 0, 0, 0
RunService.Heartbeat:Connect(function(dt)
    fpsAcc = fpsAcc + dt; fpsCount = fpsCount + 1
    if fpsAcc >= 1 then
        local fps = math.floor(fpsCount / fpsAcc)
        wm.Text = string.format("  red path  |  nyx  |  %d fps", fps)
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

-- Header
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

-- Draggable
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
            local delta = i.Position - startMouse
            Main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                                      startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)
end

-- Tabs sidebar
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
    local page = Instance.new("ScrollingFrame")
    page.Name = name
    page.Size = UDim2.fromScale(1, 1)
    page.BackgroundTransparency = 1
    page.BorderSizePixel = 0
    page.ScrollBarThickness = 4
    page.ScrollBarImageColor3 = theme().Accent
    page.CanvasSize = UDim2.new(0, 0, 0, 0)
    page.AutomaticCanvasSize = Enum.AutomaticSize.Y
    page.Visible = false
    page.Parent = Content
    local lay = Instance.new("UIListLayout", page)
    lay.Padding = UDim.new(0, 6)
    lay.SortOrder = Enum.SortOrder.LayoutOrder
    local pad = Instance.new("UIPadding", page)
    pad.PaddingTop = UDim.new(0, 6)
    pad.PaddingLeft = UDim.new(0, 8)
    pad.PaddingRight = UDim.new(0, 8)
    Pages[name] = page
    return page
end

local function newTabButton(name, order)
    local btn = tag(Instance.new("TextButton"), "sub")
    btn.Size = UDim2.new(1, -4, 0, 28)
    btn.LayoutOrder = order
    btn.BackgroundColor3 = theme().Panel
    btn.BorderSizePixel = 0
    btn.Font = Enum.Font.Code
    btn.TextSize = 13
    btn.TextXAlignment = Enum.TextXAlignment.Left
    btn.Text = "  " .. name
    btn.Parent = TabsBar
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 4)
    btn.MouseButton1Click:Connect(function()
        for _, p in pairs(Pages) do p.Visible = false end
        Pages[name].Visible = true
    end)
    return btn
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
            BackgroundColor3 = on and theme().Accent or theme().AccentDim,
        }):Play()
        TweenService:Create(knob, TweenInfo.new(0.15), {
            Position = on and UDim2.new(1, -14, 0, 2) or UDim2.fromOffset(2, 2),
        }):Play()
    end
    row.MouseButton1Click:Connect(function()
        set(not get())
        render()
    end)
    render()
    return row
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
        local absX = bar.AbsolutePosition.X
        local absW = bar.AbsoluteSize.X
        local rel = math.clamp((input.Position.X - absX) / absW, 0, 1)
        local v = min + (max - min) * rel
        v = math.floor(v * 10 + 0.5) / 10
        set(v)
        fill.Size = UDim2.new(rel, 0, 1, 0)
        val.Text = tostring(v)
    end
    bar.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = true; update(i) end
    end)
    UserInput.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    end)
    UserInput.InputChanged:Connect(function(i)
        if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then update(i) end
    end)
    return holder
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
            set(opt)
            cur.Text = opt
            open = false
            list.Visible = false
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
    return holder
end

local function makeButton(page, label, callback)
    local btn = tag(Instance.new("TextButton"), "row")
    btn.Size = UDim2.new(1, -4, 0, 28)
    btn.BorderSizePixel = 0
    btn.Font = Enum.Font.Code
    btn.TextSize = 13
    btn.Text = label
    btn.Parent = page
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)
    btn.MouseButton1Click:Connect(callback)
    return btn
end

-- ============================================================
-- Pages
-- ============================================================
local pageCombat  = newPage("Combat")
local pageWeapon  = newPage("Weapon")
local pageNPC     = newPage("NPC")
local pageVisuals = newPage("Visuals")
local pageTheme   = newPage("Theme")
local pageConfig  = newPage("Config")
local pageMisc    = newPage("Misc")

newTabButton("Combat", 1)
newTabButton("Weapon", 2)
newTabButton("NPC", 3)
newTabButton("Visuals", 4)
newTabButton("Theme", 5)
newTabButton("Config", 6)
newTabButton("Misc", 7)
Pages["Combat"].Visible = true

-- ------------------------------------------------------------
-- Combat page
-- ------------------------------------------------------------
local F = Hub.Features
makeToggle(pageCombat, "Godmode",        function() return F.Godmode end,   function(v) F.Godmode = v end)
makeToggle(pageCombat, "Noclip",         function() return F.Noclip end,    function(v) F.Noclip = v end)
makeToggle(pageCombat, "Speed hack",     function() return F.Speed end,     function(v) F.Speed = v end)
makeToggle(pageCombat, "Infinite jump",  function() return F.InfJump end,   function(v) F.InfJump = v end)
makeToggle(pageCombat, "Anti-AFK",       function() return F.AntiAFK end,   function(v) F.AntiAFK = v end)
makeSlider(pageCombat, "Speed", 16, 200, function() return Hub.Values.Speed end, function(v) Hub.Values.Speed = v end)
makeSlider(pageCombat, "Jump power", 50, 500, function() return Hub.Values.JumpPower end, function(v) Hub.Values.JumpPower = v end)

-- ------------------------------------------------------------
-- Weapon page
-- ------------------------------------------------------------
makeButton(pageWeapon, "Scan equipped tool", function()
    local found = Hub.Weapon and Hub.Weapon.Scan()
    if found then
        local n = 0
        for _, group in pairs(found) do for _ in pairs(group) do n = n + 1 end end
        Hub.Notify("scanned: " .. tostring(n) .. " stat(s) found")
    else
        Hub.Notify("no tool equipped")
    end
end)
makeToggle(pageWeapon, "No recoil",   function() return F.NoRecoil end,   function(v) F.NoRecoil = v; if Hub.Weapon then Hub.Weapon.ApplyAll() end end)
makeToggle(pageWeapon, "No spread",   function() return F.NoSpread end,   function(v) F.NoSpread = v; if Hub.Weapon then Hub.Weapon.ApplyAll() end end)
makeToggle(pageWeapon, "Fast reload", function() return F.FastReload end, function(v) F.FastReload = v; if Hub.Weapon then Hub.Weapon.ApplyAll() end end)
makeToggle(pageWeapon, "Fast fire",   function() return F.FastFire end,   function(v) F.FastFire = v; if Hub.Weapon then Hub.Weapon.ApplyAll() end end)
makeToggle(pageWeapon, "Infinite ammo", function() return F.InfAmmo end, function(v) F.InfAmmo = v; if Hub.Weapon then Hub.Weapon.ApplyAll() end end)
makeSlider(pageWeapon, "Fire rate multiplier", 1, 20, function() return Hub.Values.FireRateMul end, function(v) Hub.Values.FireRateMul = v end)
makeSlider(pageWeapon, "Reload multiplier", 1, 20, function() return Hub.Values.ReloadMul end, function(v) Hub.Values.ReloadMul = v end)

-- ------------------------------------------------------------
-- NPC page
-- ------------------------------------------------------------
makeToggle(pageNPC, "NPC ESP", function() return F.NPC_ESP end, function(v) F.NPC_ESP = v end)
makeToggle(pageNPC, "NPC Aimbot", function() return F.NPC_Aimbot end, function(v) F.NPC_Aimbot = v end)
makeToggle(pageNPC, "Wallcheck", function() return F.Wallcheck end, function(v) F.Wallcheck = v end)
makeDropdown(pageNPC, "Target type", {"All", "Zombie", "Humanoid", "Rig"}, function() return Hub.Values.TargetType end, function(v) Hub.Values.TargetType = v end)
makeDropdown(pageNPC, "Aim part", {"Head", "Torso", "HumanoidRootPart"}, function() return Hub.Values.AimPart end, function(v) Hub.Values.AimPart = v end)
makeSlider(pageNPC, "FOV", 50, 800, function() return Hub.Values.FOV end, function(v) Hub.Values.FOV = v end)
makeSlider(pageNPC, "Smoothness", 1, 20, function() return Hub.Values.Smoothness end, function(v) Hub.Values.Smoothness = v end)

-- ------------------------------------------------------------
-- Visuals page
-- ------------------------------------------------------------
local function addVisual(name, default)
    Hub.Features[name] = Hub.Features[name] or default
    makeToggle(pageVisuals, name:gsub("_", " "), function() return Hub.Features[name] end, function(v) Hub.Features[name] = v end)
end
addVisual("Fullbright", false)
addVisual("ESP_HealthBar", false)
addVisual("ESP_Tracer", false)
addVisual("ESP_Skeleton", false)
addVisual("HitboxExpand", false)
makeSlider(pageVisuals, "Hitbox size", 1, 6, function() return Hub.Values.HitboxSize or 2 end, function(v) Hub.Values.HitboxSize = v end)

-- ------------------------------------------------------------
-- Theme page
-- ------------------------------------------------------------
for name in pairs(Hub.Themes) do
    makeButton(pageTheme, "Apply: " .. name, function()
        Hub.ApplyTheme(name)
        Hub.Notify("theme: " .. name)
    end)
end

-- ------------------------------------------------------------
-- Config page
-- ------------------------------------------------------------
makeButton(pageConfig, "Save config", function()
    if Hub.SaveConfig() then Hub.Notify("config saved") else Hub.Notify("save failed") end
end)
makeButton(pageConfig, "Load config", function()
    if Hub.LoadConfig() then Hub.Notify("config loaded") else Hub.Notify("load failed") end
end)

-- ------------------------------------------------------------
-- Misc page
-- ------------------------------------------------------------
makeButton(pageMisc, "Rejoin server", function()
    local ts = game:GetService("TeleportService")
    local placeId = game.PlaceId
    local jobId = game.JobId
    if jobId ~= "" then ts:TeleportToPlaceInstance(placeId, jobId, LP)
    else ts:Teleport(placeId, LP) end
end)

-- ============================================================
-- Extra feature runners (append to RunService loops)
-- ============================================================

-- Health bar ESP + tracer + skeleton
local function renderExtraESP()
    for model, entry in pairs(Hub.NPCStore) do
        if entry.bb then
            local head = model:FindFirstChild("Head") or model.PrimaryPart
            if not head then continue end
            -- health bar
            if Hub.Features.ESP_HealthBar and not entry.healthBar then
                local hb = Instance.new("Frame", entry.bb)
                hb.Name = "Health"
                hb.Size = UDim2.fromOffset(3, 20)
                hb.Position = UDim2.new(-0.05, -4, 0.5, -10)
                hb.BackgroundColor3 = Color3.fromRGB(0, 255, 0)
                entry.healthBar = hb
            end
            if entry.healthBar then
                local hum = model:FindFirstChildOfClass("Humanoid")
                if hum then
                    entry.healthBar.Visible = Hub.Features.ESP_HealthBar
                    entry.healthBar.Size = UDim2.fromOffset(3, 20 * (hum.Health / hum.MaxHealth))
                end
            end
            -- tracer
            if Hub.Features.ESP_Tracer then
                if not entry.tracer then
                    local line = Instance.new("Frame", gui)
                    line.Name = "Tracer_" .. model.Name
                    line.AnchorPoint = Vector2.new(0, 0.5)
                    line.BackgroundColor3 = Hub.Values.ESPColor
                    line.BorderSizePixel = 0
                    entry.tracer = line
                end
                local pos, onScreen = Camera.WorldToViewportPoint(head.Position)
                entry.tracer.Visible = onScreen
                if onScreen then
                    local centerX = Camera.ViewportSize.X / 2
                    local centerY = Camera.ViewportSize.Y / 2
                    local dx = pos.X - centerX
                    local dy = pos.Y - centerY
                    local len = math.sqrt(dx * dx + dy * dy)
                    local angle = math.atan2(dy, dx)
                    entry.tracer.Position = UDim2.new(0, centerX, 0, centerY)
                    entry.tracer.Size = UDim2.fromOffset(len, 1)
                    entry.tracer.Rotation = math.deg(angle)
                end
            elseif entry.tracer then
                entry.tracer.Visible = false
            end
        end
    end
end
RunService.RenderStepped:Connect(renderExtraESP)

-- ============================================================
-- Final theme application
-- ============================================================
Hub.ApplyTheme(Hub.Theme)
Hub.Notify("red path loaded", 3)