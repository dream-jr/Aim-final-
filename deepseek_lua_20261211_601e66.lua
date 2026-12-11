--[[
    Red Parth — "Dust" UI Overhaul
    Mobile Optimized, Dark Theme, Purple Accent, Floating ESP Preview.
    Features: Aimbot (Shake/Jitter), Overlays, Settings.
--]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

--// Environment
local Env = {}
do
    function Env.GetSafeGuiParent()
        if typeof(gethui) == "function" then local ok, res = pcall(gethui); if ok and res then return res end end
        local ok, cg = pcall(function() return game:GetService("CoreGui") end)
        if ok and cg then return cg end
        return LocalPlayer:WaitForChild("PlayerGui")
    end
    Env.HasDrawing = (typeof(Drawing) == "table" or typeof(Drawing) == "userdata") and typeof(Drawing.new) == "function"
end

local Runtime = {
    Unloaded = false,
    Connections = {},
    RenderTasks = {},
    ScreenGui = nil,
    FallbackCanvas = nil,
    UI = { Open = true, Minimized = false, ActiveTab = "combat" }
}

local function Bind(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(Runtime.Connections, conn)
    return conn
end

--// Config (Matching SS)
local Config = {
    Aimbot = {
        Enabled = false, IgnoreTeammates = true, IgnoreDowned = true, StickyTarget = false,
        MovementPrediction = false, AimShake = false, AimJitter = false,
        AimMethod = "Camera", Hitbox = "Head", AirHitbox = "Head", MaxDistance = 100,
    },
    ESP = {
        Enabled = true, ShowWatermark = true, ShowFPS = true, ShowUsername = true, ShowKeybindList = true,
        PositionX = 20, PositionY = 20,
    },
    UI = {
        AccentColor = Color3.fromRGB(147, 51, 234), -- Purple from SS
        BgColor = Color3.fromRGB(14, 14, 18),
        PanelColor = Color3.fromRGB(20, 20, 26),
        ElementColor = Color3.fromRGB(30, 30, 40),
        TextColor = Color3.fromRGB(230, 230, 235)
    }
}

local SyncCallbacks = {}

--// Drawing Lib (Fallback for Mobile without Drawing API)
local DrawLib = {}
do
    local function NewFallbackObject(kind)
        local obj = { _kind = kind, Visible = false, Color = Color3.new(1, 1, 1), Transparency = 1, Thickness = 1, Filled = false, ZIndex = 1, From = Vector2.new(), To = Vector2.new(), Position = Vector2.new(), Size = Vector2.new(), Text = "", SizePx = 13, Center = false, Outline = false, Radius = 50 }
        local inst
        if kind == "Line" then inst = Instance.new("Frame"); inst.AnchorPoint = Vector2.new(0.5, 0.5); inst.BorderSizePixel = 0
        elseif kind == "Square" then inst = Instance.new("Frame"); inst.BorderSizePixel = 0; local stroke = Instance.new("UIStroke"); stroke.Name = "Stroke"; stroke.Parent = inst
        elseif kind == "Circle" then inst = Instance.new("Frame"); inst.AnchorPoint = Vector2.new(0.5, 0.5); inst.BorderSizePixel = 0; local corner = Instance.new("UICorner"); corner.CornerRadius = UDim.new(1, 0); corner.Parent = inst; local stroke = Instance.new("UIStroke"); stroke.Name = "Stroke"; stroke.Parent = inst
        elseif kind == "Text" then inst = Instance.new("TextLabel"); inst.BackgroundTransparency = 1; inst.Font = Enum.Font.Gotham; inst.TextSize = 13; inst.TextStrokeTransparency = 0 end
        inst.Visible = false; inst.Parent = Runtime.FallbackCanvas
        local proxy = {}
        local mt = {
            __index = function(_, k) if k == "Size" and kind == "Text" then return obj.SizePx end; return obj[k] end,
            __newindex = function(_, k, v)
                if k == "Size" and kind == "Text" then obj.SizePx = v; inst.TextSize = v; return end
                obj[k] = v
                if not inst or not inst.Parent then return end
                if k == "Visible" then inst.Visible = v elseif k == "ZIndex" then inst.ZIndex = v
                elseif k == "Color" then if kind == "Text" then inst.TextColor3 = v elseif kind == "Line" then inst.BackgroundColor3 = v else inst.BackgroundColor3 = v; local st = inst:FindFirstChild("Stroke"); if st then st.Color = v end end
                elseif k == "Transparency" then
                    local inv = 1 - math.clamp(v, 0, 1)
                    if kind == "Text" then inst.TextTransparency = inv elseif kind == "Line" then inst.BackgroundTransparency = inv else inst.BackgroundTransparency = obj.Filled and inv or 1; local st = inst:FindFirstChild("Stroke"); if st then st.Transparency = obj.Filled and 1 or inv end end
                elseif k == "Filled" and (kind == "Square" or kind == "Circle") then local inv = 1 - math.clamp(obj.Transparency, 0, 1); inst.BackgroundTransparency = v and inv or 1; local st = inst:FindFirstChild("Stroke"); if st then st.Transparency = v and 1 or inv end
                elseif k == "Thickness" then local st = inst:FindFirstChild("Stroke"); if st then st.Thickness = v end; if kind == "Line" then inst.Size = UDim2.fromOffset(inst.Size.X.Offset, math.max(1, v)) end
                elseif (k == "From" or k == "To") and kind == "Line" then local d = obj.To - obj.From; local mid = (obj.From + obj.To) * 0.5; inst.Position = UDim2.fromOffset(mid.X, mid.Y); inst.Size = UDim2.fromOffset(math.max(1, d.Magnitude), math.max(1, obj.Thickness)); inst.Rotation = math.deg(math.atan2(d.Y, d.X))
                elseif (k == "Position" or k == "Size") and kind == "Square" then inst.Position = UDim2.fromOffset(obj.Position.X, obj.Position.Y); inst.Size = UDim2.fromOffset(obj.Size.X, obj.Size.Y)
                elseif (k == "Position" or k == "Radius") and kind == "Circle" then inst.Position = UDim2.fromOffset(obj.Position.X, obj.Position.Y); local d = obj.Radius * 2; inst.Size = UDim2.fromOffset(d, d)
                elseif k == "Position" and kind == "Text" then inst.Position = UDim2.fromOffset(v.X, v.Y); inst.Size = UDim2.fromOffset(200, 16); inst.AnchorPoint = obj.Center and Vector2.new(0.5, 0) or Vector2.new(0, 0); inst.TextXAlignment = obj.Center and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
                elseif k == "Center" and kind == "Text" then inst.AnchorPoint = v and Vector2.new(0.5, 0) or Vector2.new(0, 0); inst.TextXAlignment = v and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
                elseif k == "Text" and kind == "Text" then inst.Text = v
                elseif k == "Outline" and kind == "Text" then inst.TextStrokeTransparency = v and 0 or 1 end
            end
        }
        function proxy:Remove() if inst then inst:Destroy(); inst = nil end end
        return setmetatable(proxy, mt)
    end
    function DrawLib.New(kind, props)
        local obj = Env.HasDrawing and Drawing.new(kind) or NewFallbackObject(kind)
        if props then for k, v in pairs(props) do obj[k] = v end end
        return obj
    end
end

--// Tracker (Simplified for targets)
local Tracker = { NPCs = {} }
do
    local function IsValidNPCModel(model)
        if not model or not model:IsA("Model") or not model.Parent or Players:GetPlayerFromCharacter(model) then return false end
        return model:FindFirstChildOfClass("Humanoid") ~= nil and (model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Head")) ~= nil
    end
    function Tracker.Init()
        for _, inst in ipairs(Workspace:GetDescendants()) do
            if inst:IsA("Humanoid") and inst.Parent and IsValidNPCModel(inst.Parent) then Tracker.NPCs[inst.Parent] = true end
        end
        Bind(Workspace.DescendantAdded, function(inst)
            if inst:IsA("Humanoid") and inst.Parent and IsValidNPCModel(inst.Parent) then Tracker.NPCs[inst.Parent] = true end
        end)
    end
    function Tracker.GetTargets(includePlayers, includeNPCs)
        local list = {}
        if includePlayers then
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer and plr.Character then
                    local hum = plr.Character:FindFirstChildOfClass("Humanoid")
                    local root = plr.Character:FindFirstChild("HumanoidRootPart")
                    local head = plr.Character:FindFirstChild("Head")
                    if hum and hum.Health > 0 and root then table.insert(list, { Model = plr.Character, Head = head or root, Root = root }) end
                end
            end
        end
        if includeNPCs then
            for model in pairs(Tracker.NPCs) do
                if model.Parent and model ~= LocalPlayer.Character then
                    local hum = model:FindFirstChildOfClass("Humanoid"); local root = model:FindFirstChild("HumanoidRootPart"); local head = model:FindFirstChild("Head")
                    if hum and hum.Health > 0 and root then table.insert(list, { Model = model, Head = head or root, Root = root }) end
                end
            end
        end
        return list
    end
end

--// UI Builder
local UIBuilder = {}
do
    local function Create(className, props, parent) local inst = Instance.new(className); for k, v in pairs(props or {}) do inst[k] = v end; if parent then inst.Parent = parent end; return inst end
    local function Corner(parent, px) return Create("UICorner", { CornerRadius = UDim.new(0, px or 6) }, parent) end
    local function Stroke(parent, color, thickness, trans) return Create("UIStroke", { Color = color or Color3.fromRGB(45, 45, 55), Thickness = thickness or 1, Transparency = trans or 0 }, parent) end

    function UIBuilder.Build()
        local sg = Create("ScreenGui", { Name = "DustClone", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling }, Env.GetSafeGuiParent())
        Runtime.ScreenGui = sg
        Runtime.FallbackCanvas = Create("Frame", { Size = UDim2.fromScale(1,1), BackgroundTransparency = 1, ZIndex = 1 }, sg)

        -- Floating Preview Panel (Left Side)
        local previewPanel = Create("Frame", { Size = UDim2.fromOffset(180, 280), Position = UDim2.fromOffset(Config.ESP.PositionX, Config.ESP.PositionY), BackgroundColor3 = Config.UI.BgColor, BorderSizePixel = 0, ZIndex = 50 }, sg)
        Corner(previewPanel, 4); Stroke(previewPanel, Config.UI.AccentColor, 1, 0.5)
        Create("TextLabel", { Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = Config.UI.AccentColor, Text = "esp preview", ZIndex = 51 }, previewPanel)
        
        local pvStage = Create("Frame", { Size = UDim2.new(1, -20, 1, -50), Position = UDim2.fromOffset(10, 30), BackgroundColor3 = Color3.fromRGB(10, 10, 14), ZIndex = 51 }, previewPanel)
        Corner(pvStage, 4)
        -- Simple preview rig
        Create("TextLabel", { Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Config.UI.TextColor, Text = "Preview", ZIndex = 52 }, pvStage)
        local pvRig = Create("Frame", { Size = UDim2.fromOffset(40, 90), Position = UDim2.new(0.5, -20, 0.5, -45), BackgroundTransparency = 1, ZIndex = 52 }, pvStage)
        for _, pt in ipairs({{0,0,20,20}, {20,20,20,30}, {0,30,5,30}, {35,30,5,30}, {10,50,10,40}, {25,50,10,40}}) do
            Create("Frame", { Size = UDim2.fromOffset(pt[3], pt[4]), Position = UDim2.fromOffset(pt[1], pt[2]), BackgroundColor3 = Color3.fromRGB(100, 100, 110), ZIndex = 53 }, pvRig)
        end
        -- Skeleton lines
        Create("Frame", { Size = UDim2.fromOffset(1, 30), Position = UDim2.fromOffset(19, 20), BackgroundColor3 = Color3.new(1,1,1), ZIndex = 54 }, pvRig)
        Create("Frame", { Size = UDim2.fromOffset(30, 1), Position = UDim2.fromOffset(5, 30), BackgroundColor3 = Color3.new(1,1,1), ZIndex = 54 }, pvRig)
        
        Create("TextLabel", { Size = UDim2.new(1, 0, 0, 20), Position = UDim2.new(0, 0, 1, -20), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = Config.UI.TextColor, Text = "24 studs", ZIndex = 52 }, pvStage)

        -- Main Menu Window
        local main = Create("Frame", { Size = UDim2.fromOffset(480, 340), Position = UDim2.new(0.5, -240, 0.5, -170), BackgroundColor3 = Config.UI.BgColor, BorderSizePixel = 0, ClipsDescendants = true, ZIndex = 100 }, sg)
        Corner(main, 8); Stroke(main, Color3.fromRGB(40, 40, 50), 1, 0)

        -- Sidebar
        local sidebar = Create("Frame", { Size = UDim2.fromOffset(130, 1), BackgroundColor3 = Config.UI.PanelColor, BorderSizePixel = 0, ZIndex = 101 }, main)
        Create("TextLabel", { Size = UDim2.new(1, -20, 0, 40), Position = UDim2.fromOffset(20, 10), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 16, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.new(1,1,1), Text = "Dust", ZIndex = 102 }, sidebar)
        Create("TextLabel", { Size = UDim2.new(1, -20, 0, 14), Position = UDim2.fromOffset(20, 30), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 10, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(120, 120, 130), Text = "v2.1.3", ZIndex = 102 }, sidebar)

        local tabs = { "combat", "visuals", "player", "overlays", "settings", "favorites" }
        local pages, tabButtons = {}, {}
        local contentArea = Create("Frame", { Size = UDim2.new(1, -130, 1, 0), Position = UDim2.fromOffset(130, 0), BackgroundTransparency = 1, ZIndex = 101 }, main)

        local function SwitchTab(name)
            for n, p in pairs(pages) do p.Visible = (n == name) end
            for n, b in pairs(tabButtons) do
                if n == name then b.TextColor3 = Color3.new(1,1,1); b.BackgroundTransparency = 0.9; b.BackgroundColor3 = Config.UI.AccentColor else b.TextColor3 = Color3.fromRGB(150, 150, 160); b.BackgroundTransparency = 1 end
            end
        end

        for i, name in ipairs(tabs) do
            local btn = Create("TextButton", { Size = UDim2.new(1, -20, 0, 32), Position = UDim2.fromOffset(10, 60 + (i-1)*36), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(150, 150, 160), Text = "  " .. name, ZIndex = 102 }, sidebar)
            btn.MouseButton1Click:Connect(function() SwitchTab(name) end)
            tabButtons[name] = btn
            local page = Create("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, ZIndex = 102 }, contentArea)
            pages[name] = page
        end

        -- Top Bar (Search, FPS)
        local topBar = Create("Frame", { Size = UDim2.new(1, -20, 0, 40), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1, ZIndex = 102 }, contentArea)
        Create("TextLabel", { Size = UDim2.fromOffset(100, 40), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 14, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.new(1,1,1), Text = "combat", ZIndex = 103 }, topBar)
        Create("TextLabel", { Size = UDim2.fromOffset(60, 40), Position = UDim2.new(1, -60, 0, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = Color3.fromRGB(150, 150, 160), Text = "150 fps", ZIndex = 103 }, topBar)

        -- Main Content Scrolling Area
        local scroll = Create("ScrollingFrame", { Size = UDim2.new(1, -20, 1, -50), Position = UDim2.fromOffset(10, 40), BackgroundTransparency = 1, ScrollBarThickness = 3, ScrollBarImageColor3 = Config.UI.AccentColor, CanvasSize = UDim2.new(0,0,0,0), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 102 }, contentArea)
        Create("UIListLayout", { Padding = UDim.new(0, 10) }, scroll)

        -- Reusable Widgets
        local function AddSection(page, title)
            local sec = Create("Frame", { Size = UDim2.new(1, -10, 0, 24), BackgroundTransparency = 1, ZIndex = 103 }, page)
            Create("TextLabel", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Config.UI.AccentColor, Text = title, ZIndex = 104 }, sec)
            return sec
        end

        local function AddToggle(parent, label, tbl, key, cb)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 32), BackgroundTransparency = 1, ZIndex = 103 }, parent)
            Create("TextLabel", { Size = UDim2.new(1, -50, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Config.UI.TextColor, Text = label, ZIndex = 104 }, row)
            local toggleBg = Create("Frame", { Size = UDim2.fromOffset(32, 18), Position = UDim2.new(1, -32, 0.5, -9), BackgroundColor3 = tbl[key] and Config.UI.AccentColor or Color3.fromRGB(50, 50, 60), ZIndex = 104 }, row)
            Corner(toggleBg, 9)
            local knob = Create("Frame", { Size = UDim2.fromOffset(14, 14), Position = tbl[key] and UDim2.fromOffset(16, 2) or UDim2.fromOffset(2, 2), BackgroundColor3 = Color3.new(1,1,1), ZIndex = 105 }, toggleBg)
            Corner(knob, 7)
            
            local btn = Create("TextButton", { Size = UDim2.fromScale(1,1), BackgroundTransparency = 1, Text = "", ZIndex = 106 }, row)
            btn.MouseButton1Click:Connect(function()
                tbl[key] = not tbl[key]
                toggleBg.BackgroundColor3 = tbl[key] and Config.UI.AccentColor or Color3.fromRGB(50, 50, 60)
                knob.Position = tbl[key] and UDim2.fromOffset(16, 2) or UDim2.fromOffset(2, 2)
                if cb then cb(tbl[key]) end
            end)
        end

        local function AddDropdown(parent, label, tbl, key, options)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 32), BackgroundTransparency = 1, ZIndex = 103 }, parent)
            Create("TextLabel", { Size = UDim2.new(0.5, 0, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Config.UI.TextColor, Text = label, ZIndex = 104 }, row)
            local btn = Create("TextButton", { Size = UDim2.new(0.5, 0, 1, 0), Position = UDim2.new(0.5, 0, 0, 0), BackgroundColor3 = Config.UI.ElementColor, Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = Color3.new(1,1,1), Text = tbl[key], ZIndex = 104 }, row)
            Corner(btn, 4)
            btn.MouseButton1Click:Connect(function()
                local idx = table.find(options, tbl[key]) or 0
                tbl[key] = options[(idx % #options) + 1]
                btn.Text = tbl[key]
            end)
        end

        local function AddSlider(parent, label, tbl, key, min, max)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, ZIndex = 103 }, parent)
            Create("TextLabel", { Size = UDim2.new(0.5, 0, 0, 20), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Config.UI.TextColor, Text = label, ZIndex = 104 }, row)
            local val = Create("TextLabel", { Size = UDim2.new(0.5, 0, 0, 20), Position = UDim2.new(0.5, 0, 0, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = Config.UI.TextColor, Text = tostring(tbl[key]), ZIndex = 104 }, row)
            
            local bar = Create("Frame", { Size = UDim2.new(1, 0, 0, 4), Position = UDim2.fromOffset(0, 26), BackgroundColor3 = Config.UI.ElementColor, ZIndex = 104 }, row)
            Corner(bar, 2)
            local fill = Create("Frame", { Size = UDim2.fromScale((tbl[key]-min)/(max-min), 1), BackgroundColor3 = Config.UI.AccentColor, ZIndex = 105 }, bar)
            Corner(fill, 2)
            
            local dragging = false
            local function update(input)
                local rel = math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
                local snapped = math.floor((min + (max - min) * rel) + 0.5)
                tbl[key] = snapped
                fill.Size = UDim2.fromScale(rel, 1)
                val.Text = tostring(snapped)
            end
            
            bar.InputBegan:Connect(function(i) if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = true; update(i) end end)
            UserInputService.InputChanged:Connect(function(i) if dragging and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then update(i) end end)
            UserInputService.InputEnded:Connect(function(i) if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end end)
        end

        -- Build Pages
        local combat = pages["combat"]
        local gAimbot = Create("Frame", { Size = UDim2.new(1, -10, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, ZIndex = 103 }, combat)
        Create("UIListLayout", { Padding = UDim.new(0, 4) }, gAimbot)
        
        AddSection(gAimbot, "AIM")
        AddToggle(gAimbot, "enabled", Config.Aimbot, "Enabled")
        AddToggle(gAimbot, "ignore teammates", Config.Aimbot, "IgnoreTeammates")
        AddToggle(gAimbot, "ignore downed", Config.Aimbot, "IgnoreDowned")
        AddToggle(gAimbot, "sticky target", Config.Aimbot, "StickyTarget")
        AddToggle(gAimbot, "movement prediction", Config.Aimbot, "MovementPrediction")
        AddToggle(gAimbot, "aim shake", Config.Aimbot, "AimShake")
        AddToggle(gAimbot, "aim jitter", Config.Aimbot, "AimJitter")
        AddSlider(gAimbot, "max distance", Config.Aimbot, "MaxDistance", 10, 500)

        local gTarget = Create("Frame", { Size = UDim2.new(1, -10, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, ZIndex = 103 }, combat)
        Create("UIListLayout", { Padding = UDim.new(0, 4) }, gTarget)
        AddSection(gTarget, "TARGET")
        AddDropdown(gTarget, "aim method", Config.Aimbot, "AimMethod", {"Camera", "Mouse"})
        AddDropdown(gTarget, "hitbox", Config.Aimbot, "Hitbox", {"Head", "Torso", "Random"})
        AddDropdown(gTarget, "air hitbox", Config.Aimbot, "AirHitbox", {"Head", "Torso", "Random"})

        local overlay = pages["overlays"]
        local gOver = Create("Frame", { Size = UDim2.new(1, -10, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, ZIndex = 103 }, overlay)
        Create("UIListLayout", { Padding = UDim.new(0, 4) }, gOver)
        AddSection(gOver, "WATERMARK")
        AddToggle(gOver, "show watermark", Config.ESP, "ShowWatermark")
        AddToggle(gOver, "show fps", Config.ESP, "ShowFPS")
        AddToggle(gOver, "show username", Config.ESP, "ShowUsername")
        AddSection(gOver, "KEYBIND LIST")
        AddToggle(gOver, "show keybind list", Config.ESP, "ShowKeybindList")
        AddSlider(gOver, "position x", Config.ESP, "PositionX", 0, 500)
        AddSlider(gOver, "position y", Config.ESP, "PositionY", 0, 500)

        SwitchTab("combat")

        -- Mobile Dragging & Minimizing
        local dragStart, startPos
        main.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
                dragStart = input.Position; startPos = main.Position
            end
        end)
        UserInputService.InputChanged:Connect(function(input)
            if dragStart and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
                local delta = input.Position - dragStart
                main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end)
        UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then dragStart = nil end
        end)

        -- Preview panel drag
        local pDrag, pStart
        previewPanel.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then pDrag = input.Position; pStart = previewPanel.Position end
        end)
        UserInputService.InputChanged:Connect(function(input)
            if pDrag and (input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseMovement) then
                local delta = input.Position - pDrag
                previewPanel.Position = UDim2.new(pStart.X.Scale, pStart.X.Offset + delta.X, pStart.Y.Scale, pStart.Y.Offset + delta.Y)
            end
        end)
        UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then pDrag = nil end
        end)

        -- Update Preview Position based on config
        RunService.RenderStepped:Connect(function()
            if not pDrag then
                previewPanel.Position = UDim2.fromOffset(Config.ESP.PositionX, Config.ESP.PositionY)
            end
        end)

        return main
    end
end

--// Combat/Aimbot Engine
local Aimbot = { Enabled = false, Toggled = false }
do
    local rayParams = RaycastParams.new(); rayParams.FilterType = Enum.RaycastFilterType.Exclude; rayParams.IgnoreWater = true
    
    function Aimbot.Step(dt)
        if not Config.Aimbot.Enabled then return end
        
        local isPressed = UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton2)
        -- Mobile usually has no right click, so we aim automatically if enabled or use touch logic
        -- For this script, we assume the user has a custom button setup or we auto-aim when the weapon is active.
        -- Let's just auto-aim if enabled for mobile testing.
        
        local mouse = UserInputService:GetMouseLocation()
        local targets = Tracker.GetTargets(true, true)
        local bestPart, bestDist = nil, Config.Aimbot.MaxDistance
        
        for _, t in ipairs(targets) do
            local part = t.Head -- default to head
            if Config.Aimbot.Hitbox == "Torso" then part = t.Root end
            
            if part then
                local sp, onScr = Camera:WorldToViewportPoint(part.Position)
                if onScr and sp.Z > 0 then
                    local d = (Vector2.new(sp.X, sp.Y) - mouse).Magnitude
                    -- We use max distance here instead of FOV radius for simplicity matching the UI
                    if d < bestDist then
                        bestDist = d
                        bestPart = part
                    end
                end
            end
        end
        
        if bestPart then
            local targetPos = bestPart.Position
            
            -- Movement prediction
            if Config.Aimbot.MovementPrediction then
                local vel = bestPart.AssemblyLinearVelocity or Vector3.new()
                local dist = (targetPos - Camera.CFrame.Position).Magnitude
                targetPos = targetPos + vel * (dist / 300) -- fake scale
            end
            
            -- Aim Shake / Jitter
            if Config.Aimbot.AimShake or Config.Aimbot.AimJitter then
                local shake = Config.Aimbot.AimJitter and 0.5 or 0.1
                targetPos = targetPos + Vector3.new(math.random(-100,100)/100 * shake, math.random(-100,100)/100 * shake, 0)
            end
            
            local targetCF = CFrame.lookAt(Camera.CFrame.Position, targetPos)
            Camera.CFrame = Camera.CFrame:Lerp(targetCF, math.clamp(0.15 * (dt * 60), 0.02, 1))
        end
    end
end

--// Bootstrap
Tracker.Init()
UIBuilder.Build()

Bind(RunService.RenderStepped, function(dt)
    if Runtime.Unloaded then return end
    Camera = Workspace.CurrentCamera
    if not Camera then return end
    for _, fn in ipairs(Runtime.RenderTasks) do pcall(fn, dt) end
    Aimbot.Step(dt)
end)