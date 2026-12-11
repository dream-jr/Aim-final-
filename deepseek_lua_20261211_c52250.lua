--  Lua | Red Parth | Aimbot + ESP + Mobile Panel | Executor (Delta / Codex / Arceus / Wave / etc.) | Mobile-first
--// Services
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer
local Camera = Workspace.CurrentCamera

--// Environment & Fallback Wrappers
local Env = {}
do
    function Env.GetSafeGuiParent()
        if typeof(gethui) == "function" then
            local ok, res = pcall(gethui)
            if ok and res then return res end
        end
        local ok, cg = pcall(function() return game:GetService("CoreGui") end)
        if ok and cg then return cg end
        return LocalPlayer:WaitForChild("PlayerGui")
    end

    Env.HasFS = (typeof(writefile) == "function" and typeof(readfile) == "function" and typeof(isfolder) == "function" and typeof(makefolder) == "function")
    Env.HasDrawing = (typeof(Drawing) == "table" or typeof(Drawing) == "userdata") and typeof(Drawing.new) == "function"
    Env.HasMouseMove = typeof(mousemoverel) == "function"
    Env.HasMouseClick = typeof(mouse1click) == "function" or (typeof(mouse1press) == "function" and typeof(mouse1release) == "function")
end

--// Core State & Connections
local Runtime = {
    Unloaded = false,
    Connections = {},
    RenderTasks = {},
    MemoryConfigs = {},
    AutoLoadFile = "RedParthConfigs/_autoload.txt",
    ConfigDir = "RedParthConfigs",
    ScreenGui = nil,
    FallbackCanvas = nil,
    UI = {
        Open = true,
        Dragging = false,
        ActiveTab = "Aimbot",
    }
}

local function Bind(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(Runtime.Connections, conn)
    return conn
end

--// Serialization Helpers (Fixed for standard Lua / Luau)
local function ColorToTable(c)
    return { math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5) }
end

local function TableToColor(t)
    if type(t) ~= "table" or #t < 3 then return Color3.fromRGB(255, 255, 255) end
    return Color3.fromRGB(math.clamp(t[1], 0, 255), math.clamp(t[2], 0, 255), math.clamp(t[3], 0, 255))
end

local function InputToString(inp)
    if typeof(inp) ~= "EnumItem" then return tostring(inp) end
    return tostring(inp)
end

local function StringToInput(str)
    if type(str) ~= "string" then return Enum.UserInputType.MouseButton2 end
    local dotIdx = string.find(str, "%.")
    if dotIdx then
        local parts = { string.sub(str, 1, dotIdx-1), string.sub(str, dotIdx+1) }
        if #parts == 2 then
            local ok, enumObj = pcall(function() return Enum[parts[1]][parts[2]] end)
            if ok and enumObj then return enumObj end
        end
    end
    return Enum.UserInputType.MouseButton2
end

--// Default Configuration
local Config = {
    UI = { MenuKey = Enum.KeyCode.RightShift, AccentColor = Color3.fromRGB(220, 38, 38), ThemeAnimation = "Fire", ParticleDensity = 45, ParticleSpeed = 1.0, Watermark = true },
    Aimbot = {
        Enabled = false, TargetPlayers = true, TargetNPCs = true, Key = Enum.UserInputType.MouseButton2, KeyMode = "Hold", Method = "Camera",
        AimPart = "Head", Priority = "Crosshair", Smoothing = 35, FOVEnabled = true, FOVRadius = 150, FOVColor = Color3.fromRGB(239, 68, 68),
        FOVFilled = false, FOVSides = 48, TeamCheck = true, WallCheck = true, AliveCheck = true, ForceFieldCheck = true,
        StickyTarget = true, MaxDistance = 800, Prediction = false, PredictionFactor = 0.14, GravityComp = false, GravityFactor = 0.05,
        Triggerbot = false, TriggerDelay = 40,
    },
    ESP = {
        Enabled = true, Players = true, NPCs = true, TeamCheck = true, AliveCheck = true, UseTeamColor = false, MaxDistance = 1200,
        Box = true, BoxStyle = "Corner", BoxFill = true, BoxFillAlpha = 0.16, Name = true, HealthBar = true, HealthText = false,
        Distance = true, Tracers = false, TracerOrigin = "Bottom", HeadDot = false, LookDir = false, Skeleton = false,
        Chams = false, ChamsFillAlpha = 0.55, ChamsOutlineAlpha = 0.0,
        PlayerColor = Color3.fromRGB(239, 68, 68), NPCColor = Color3.fromRGB(245, 158, 11), TracerColor = Color3.fromRGB(255, 255, 255),
        SkeletonColor = Color3.fromRGB(248, 250, 252), ChamsColor = Color3.fromRGB(220, 38, 38),
    },
    Preview = { HP = 78, Mode = "Player", Animate = true }
}

local SyncCallbacks = {}

--// Config Manager
local ConfigMgr = {}
do
    local function EnsureDir() if Env.HasFS and not isfolder(Runtime.ConfigDir) then pcall(makefolder, Runtime.ConfigDir) end end
    function ConfigMgr.Serialize()
        local out = { UI = {}, Aimbot = {}, ESP = {}, Preview = {} }
        for section, tbl in pairs(out) do
            for k, v in pairs(Config[section]) do
                if typeof(v) == "Color3" then tbl[k] = { __type = "Color3", val = ColorToTable(v) }
                elseif typeof(v) == "EnumItem" then tbl[k] = { __type = "EnumItem", val = InputToString(v) }
                else tbl[k] = v end
            end
        end
        return HttpService:JSONEncode(out)
    end
    function ConfigMgr.Deserialize(jsonStr)
        local ok, data = pcall(function() return HttpService:JSONDecode(jsonStr) end)
        if not ok or type(data) ~= "table" then return false end
        for section, tbl in pairs(data) do
            if Config[section] and type(tbl) == "table" then
                for k, v in pairs(tbl) do
                    if Config[section][k] ~= nil then
                        if type(v) == "table" and v.__type == "Color3" then Config[section][k] = TableToColor(v.val)
                        elseif type(v) == "table" and v.__type == "EnumItem" then Config[section][k] = StringToInput(v.val)
                        else Config[section][k] = v end
                    end
                end
            end
        end
        for _, fn in ipairs(SyncCallbacks) do pcall(fn) end
        return true
    end
    function ConfigMgr.List()
        local names = {}
        if Env.HasFS then
            EnsureDir()
            local ok, files = pcall(listfiles, Runtime.ConfigDir)
            if ok and type(files) == "table" then
                for _, path in ipairs(files) do
                    local fileName = path:match("([^/\\]+)$")
                    if fileName and fileName:sub(-5) == ".json" then table.insert(names, fileName:sub(1, -6)) end
                end
            end
        end
        for k in pairs(Runtime.MemoryConfigs) do if not table.find(names, k) then table.insert(names, k) end end
        table.sort(names)
        return names
    end
    function ConfigMgr.Save(name)
        name = name:gsub("[^%w_%-]", "")
        if name == "" then return false, "Invalid config name" end
        local payload = ConfigMgr.Serialize()
        Runtime.MemoryConfigs[name] = payload
        if Env.HasFS then
            EnsureDir()
            local ok, err = pcall(writefile, Runtime.ConfigDir .. "/" .. name .. ".json", payload)
            if not ok then return false, tostring(err) end
            return true, "Saved '" .. name .. "' to disk"
        end
        return true, "Saved '" .. name .. "' (session memory)"
    end
    function ConfigMgr.Load(name)
        name = name:gsub("[^%w_%-]", "")
        if name == "" then return false, "Select a config" end
        local raw = Runtime.MemoryConfigs[name]
        if Env.HasFS then
            local path = Runtime.ConfigDir .. "/" .. name .. ".json"
            if typeof(isfile) == "function" and isfile(path) then local ok, content = pcall(readfile, path); if ok then raw = content end end
        end
        if not raw then return false, "Config not found" end
        if ConfigMgr.Deserialize(raw) then return true, "Loaded '" .. name .. "'" end
        return false, "Failed to parse JSON"
    end
    function ConfigMgr.Delete(name)
        name = name:gsub("[^%w_%-]", "")
        Runtime.MemoryConfigs[name] = nil
        if Env.HasFS and typeof(delfile) == "function" and typeof(isfile) == "function" then
            local path = Runtime.ConfigDir .. "/" .. name .. ".json"
            if isfile(path) then pcall(delfile, path) end
        end
        return true, "Deleted '" .. name .. "'"
    end
    function ConfigMgr.SetAutoLoad(name)
        name = name:gsub("[^%w_%-]", "")
        if Env.HasFS then EnsureDir(); pcall(writefile, Runtime.AutoLoadFile, name); return true, "Auto-load set to '" .. name .. "'" end
        return false, "Disk FS unavailable"
    end
    function ConfigMgr.TryAutoLoad()
        if Env.HasFS and typeof(isfile) == "function" and isfile(Runtime.AutoLoadFile) then
            local ok, name = pcall(readfile, Runtime.AutoLoadFile)
            if ok and type(name) == "string" and name ~= "" then ConfigMgr.Load(name) end
        end
    end
end

--// Drawing Abstraction
local DrawLib = {}
do
    local function NewFallbackObject(kind)
        local obj = { _kind = kind, Visible = false, Color = Color3.new(1, 1, 1), Transparency = 1, Thickness = 1, Filled = false, ZIndex = 1, From = Vector2.new(), To = Vector2.new(), Position = Vector2.new(), Size = Vector2.new(), Text = "", SizePx = 13, Center = false, Outline = false, Radius = 50 }
        local inst
        if kind == "Line" then inst = Instance.new("Frame"); inst.AnchorPoint = Vector2.new(0.5, 0.5); inst.BorderSizePixel = 0
        elseif kind == "Square" then
            inst = Instance.new("Frame"); inst.BorderSizePixel = 0
            local stroke = Instance.new("UIStroke"); stroke.Name = "Stroke"; stroke.Parent = inst
        elseif kind == "Circle" then
            inst = Instance.new("Frame"); inst.AnchorPoint = Vector2.new(0.5, 0.5); inst.BorderSizePixel = 0
            local corner = Instance.new("UICorner"); corner.CornerRadius = UDim.new(1, 0); corner.Parent = inst
            local stroke = Instance.new("UIStroke"); stroke.Name = "Stroke"; stroke.Parent = inst
        elseif kind == "Text" then
            inst = Instance.new("TextLabel"); inst.BackgroundTransparency = 1; inst.Font = Enum.Font.Code; inst.TextSize = 13; inst.TextStrokeTransparency = 0
        end
        inst.Visible = false; inst.Parent = Runtime.FallbackCanvas
        local proxy = {}
        local mt = {
            __index = function(_, k) if k == "Size" and kind == "Text" then return obj.SizePx end; return obj[k] end,
            __newindex = function(_, k, v)
                if k == "Size" and kind == "Text" then obj.SizePx = v; inst.TextSize = v; return end
                obj[k] = v
                if not inst or not inst.Parent then return end
                if k == "Visible" then inst.Visible = v
                elseif k == "ZIndex" then inst.ZIndex = v
                elseif k == "Color" then
                    if kind == "Text" then inst.TextColor3 = v
                    elseif kind == "Line" then inst.BackgroundColor3 = v
                    else inst.BackgroundColor3 = v; local st = inst:FindFirstChild("Stroke"); if st then st.Color = v end end
                elseif k == "Transparency" then
                    local inv = 1 - math.clamp(v, 0, 1)
                    if kind == "Text" then inst.TextTransparency = inv
                    elseif kind == "Line" then inst.BackgroundTransparency = inv
                    else inst.BackgroundTransparency = obj.Filled and inv or 1; local st = inst:FindFirstChild("Stroke"); if st then st.Transparency = obj.Filled and 1 or inv end end
                elseif k == "Filled" and (kind == "Square" or kind == "Circle") then
                    local inv = 1 - math.clamp(obj.Transparency, 0, 1)
                    inst.BackgroundTransparency = v and inv or 1
                    local st = inst:FindFirstChild("Stroke"); if st then st.Transparency = v and 1 or inv end
                elseif k == "Thickness" then
                    local st = inst:FindFirstChild("Stroke"); if st then st.Thickness = v end
                    if kind == "Line" then inst.Size = UDim2.fromOffset(inst.Size.X.Offset, math.max(1, v)) end
                elseif (k == "From" or k == "To") and kind == "Line" then
                    local d = obj.To - obj.From; local mid = (obj.From + obj.To) * 0.5
                    inst.Position = UDim2.fromOffset(mid.X, mid.Y); inst.Size = UDim2.fromOffset(math.max(1, d.Magnitude), math.max(1, obj.Thickness))
                    inst.Rotation = math.deg(math.atan2(d.Y, d.X))
                elseif (k == "Position" or k == "Size") and kind == "Square" then
                    inst.Position = UDim2.fromOffset(obj.Position.X, obj.Position.Y); inst.Size = UDim2.fromOffset(obj.Size.X, obj.Size.Y)
                elseif (k == "Position" or k == "Radius") and kind == "Circle" then
                    inst.Position = UDim2.fromOffset(obj.Position.X, obj.Position.Y); local d = obj.Radius * 2; inst.Size = UDim2.fromOffset(d, d)
                elseif k == "Position" and kind == "Text" then
                    inst.Position = UDim2.fromOffset(v.X, v.Y); inst.Size = UDim2.fromOffset(200, 16)
                    inst.AnchorPoint = obj.Center and Vector2.new(0.5, 0) or Vector2.new(0, 0)
                    inst.TextXAlignment = obj.Center and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
                elseif k == "Center" and kind == "Text" then
                    inst.AnchorPoint = v and Vector2.new(0.5, 0) or Vector2.new(0, 0)
                    inst.TextXAlignment = v and Enum.TextXAlignment.Center or Enum.TextXAlignment.Left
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

--// NPC & Player Tracker
local Tracker = { NPCs = {} }
do
    local function IsValidNPCModel(model)
        if not model or not model:IsA("Model") or not model.Parent then return false end
        if Players:GetPlayerFromCharacter(model) then return false end
        local hum = model:FindFirstChildOfClass("Humanoid")
        local root = model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Torso") or model:FindFirstChild("UpperTorso") or model:FindFirstChild("Head")
        return hum ~= nil and root ~= nil
    end
    local function RegisterDescendant(inst)
        local model = inst:IsA("Model") and inst or inst.Parent
        if model and model:IsA("Model") and not Tracker.NPCs[model] then if IsValidNPCModel(model) then Tracker.NPCs[model] = true end end
    end
    function Tracker.Init()
        for _, inst in ipairs(Workspace:GetDescendants()) do if inst:IsA("Humanoid") and inst.Parent and inst.Parent:IsA("Model") then RegisterDescendant(inst.Parent) end end
        Bind(Workspace.DescendantAdded, function(inst) if inst:IsA("Humanoid") or inst.Name == "HumanoidRootPart" or inst.Name == "Head" then task.defer(RegisterDescendant, inst) end end)
        Bind(Workspace.DescendantRemoving, function(inst)
            if Tracker.NPCs[inst] then Tracker.NPCs[inst] = nil
            elseif inst:IsA("Humanoid") and inst.Parent and Tracker.NPCs[inst.Parent] then Tracker.NPCs[inst.Parent] = nil end
        end)
    end
    function Tracker.GetTargets(includePlayers, includeNPCs, teamCheck, aliveCheck, ffCheck)
        local list = {}; local localChar = LocalPlayer.Character; local localTeam = LocalPlayer.Team
        if includePlayers then
            for _, plr in ipairs(Players:GetPlayers()) do
                if plr ~= LocalPlayer then
                    local char = plr.Character
                    if char and char ~= localChar and char.Parent then
                        local passTeam = (not teamCheck) or (localTeam == nil) or (plr.Team ~= localTeam)
                        if passTeam then
                            local hum = char:FindFirstChildOfClass("Humanoid")
                            local root = char:FindFirstChild("HumanoidRootPart") or char:FindFirstChild("Torso") or char:FindFirstChild("UpperTorso")
                            local head = char:FindFirstChild("Head")
                            if hum and root then
                                local alive = (not aliveCheck) or (hum.Health > 0 and hum:GetState() ~= Enum.HumanoidStateType.Dead)
                                local noFF = (not ffCheck) or (char:FindFirstChildOfClass("ForceField") == nil)
                                if alive and noFF then
                                    table.insert(list, { Model = char, Player = plr, IsNPC = false, Name = plr.DisplayName ~= "" and plr.DisplayName or plr.Name, Humanoid = hum, Root = root, Head = head or root })
                                end
                            end
                        end
                    end
                end
            end
        end
        if includeNPCs then
            for model in pairs(Tracker.NPCs) do
                if not model.Parent or Players:GetPlayerFromCharacter(model) then Tracker.NPCs[model] = nil
                elseif model ~= localChar then
                    local hum = model:FindFirstChildOfClass("Humanoid")
                    local root = model:FindFirstChild("HumanoidRootPart") or model:FindFirstChild("Torso") or model:FindFirstChild("UpperTorso") or model:FindFirstChild("Head")
                    local head = model:FindFirstChild("Head")
                    if hum and root then
                        local alive = (not aliveCheck) or (hum.Health > 0 and hum:GetState() ~= Enum.HumanoidStateType.Dead)
                        local noFF = (not ffCheck) or (model:FindFirstChildOfClass("ForceField") == nil)
                        if alive and noFF then table.insert(list, { Model = model, Player = nil, IsNPC = true, Name = model.Name, Humanoid = hum, Root = root, Head = head or root }) end
                    end
                end
            end
        end
        return list
    end
end

--// UI Construction
local UIBuilder = {}
do
    local function Create(className, props, parent)
        local inst = Instance.new(className)
        for k, v in pairs(props or {}) do inst[k] = v end
        if parent then inst.Parent = parent end
        return inst
    end
    local function Corner(parent, px) return Create("UICorner", { CornerRadius = UDim.new(0, px or 4) }, parent) end
    local function Stroke(parent, color, thickness, trans)
        return Create("UIStroke", { Color = color or Color3.fromRGB(45, 45, 55), Thickness = thickness or 1, Transparency = trans or 0, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, parent)
    end

    function UIBuilder.Build()
        local sg = Create("ScreenGui", { Name = "RedParth_External", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling }, Env.GetSafeGuiParent())
        Runtime.ScreenGui = sg
        Runtime.FallbackCanvas = Create("Frame", { Name = "DrawFallbackCanvas", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ZIndex = 1 }, sg)

        local notifHolder = Create("Frame", { Name = "Notifications", Size = UDim2.new(0, 260, 1, -24), Position = UDim2.new(1, -272, 0, 12), BackgroundTransparency = 1, ZIndex = 200 }, sg)
        Create("UIListLayout", { VerticalAlignment = Enum.VerticalAlignment.Bottom, HorizontalAlignment = Enum.HorizontalAlignment.Right, Padding = UDim.new(0, 6) }, notifHolder)

        local function Notify(msg)
            local toast = Create("Frame", { Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = Color3.fromRGB(16, 16, 22), BackgroundTransparency = 0.08, ZIndex = 201 }, notifHolder)
            Corner(toast, 4); Stroke(toast, Config.UI.AccentColor, 1, 0.25)
            local bar = Create("Frame", { Size = UDim2.new(0, 3, 1, 0), BackgroundColor3 = Config.UI.AccentColor, BorderSizePixel = 0, ZIndex = 202 }, toast)
            Corner(bar, 2)
            Create("TextLabel", { Size = UDim2.new(1, -14, 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = Color3.fromRGB(235, 235, 240), TextXAlignment = Enum.TextXAlignment.Left, Text = msg, ZIndex = 202 }, toast)
            task.delay(2.6, function() if toast and toast.Parent then local tw = TweenService:Create(toast, TweenInfo.new(0.25), { BackgroundTransparency = 1 }); tw:Play(); tw.Completed:Wait(); toast:Destroy() end end)
        end
        Runtime.Notify = Notify

        -- Main Window
        local main = Create("Frame", { Name = "MainPanel", Size = UDim2.fromOffset(760, 500), Position = UDim2.new(0.5, -380, 0.5, -250), BackgroundColor3 = Color3.fromRGB(11, 11, 16), BorderSizePixel = 0, ClipsDescendants = true, ZIndex = 10 }, sg)
        Corner(main, 6); Stroke(main, Color3.fromRGB(48, 22, 26), 1, 0)

        local bgLayer = Create("Frame", { Name = "ThemeFloatLayer", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ClipsDescendants = true, ZIndex = 11 }, main)
        
        -- Watermark
        local watermark = Create("Frame", { Name = "Watermark", Size = UDim2.fromOffset(250, 24), Position = UDim2.fromOffset(16, 16), BackgroundColor3 = Color3.fromRGB(12, 12, 17), BackgroundTransparency = 0.12, ZIndex = 50 }, sg)
        Corner(watermark, 4); local wmStroke = Stroke(watermark, Config.UI.AccentColor, 1, 0.35)
        Create("Frame", { Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Config.UI.AccentColor, BorderSizePixel = 0, ZIndex = 51 }, watermark)
        local wmText = Create("TextLabel", { Size = UDim2.new(1, -12, 1, 0), Position = UDim2.fromOffset(6, 0), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 12, TextColor3 = Color3.fromRGB(235, 235, 245), Text = "Red parth | 60 fps | External", ZIndex = 51 }, watermark)

        -- Top Bar
        local topBar = Create("Frame", { Name = "TopBar", Size = UDim2.new(1, 0, 0, 42), BackgroundColor3 = Color3.fromRGB(16, 16, 23), BackgroundTransparency = 0.15, BorderSizePixel = 0, ZIndex = 15 }, main)
        Create("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, 1, -1), BackgroundColor3 = Color3.fromRGB(45, 22, 26), BorderSizePixel = 0, ZIndex = 16 }, topBar)

        local titleHolder = Create("Frame", { Size = UDim2.new(0, 220, 1, 0), Position = UDim2.fromOffset(14, 0), BackgroundTransparency = 1, ZIndex = 16 }, topBar)
        Create("Frame", { Size = UDim2.fromOffset(8, 8), Position = UDim2.new(0, 0, 0.5, -4), BackgroundColor3 = Config.UI.AccentColor, BorderSizePixel = 0, ZIndex = 17 }, titleHolder)
        local titleLabel = Create("TextLabel", { Size = UDim2.new(1, -18, 1, 0), Position = UDim2.fromOffset(16, 0), BackgroundTransparency = 1, Font = Enum.Font.GothamBlack, TextSize = 18, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(255, 255, 255), Text = "Red parth", ZIndex = 17 }, titleHolder)
        Create("UIGradient", { Color = ColorSequence.new({ ColorSequenceKeypoint.new(0.0, Color3.fromRGB(220, 38, 38)), ColorSequenceKeypoint.new(0.45, Color3.fromRGB(255, 255, 255)), ColorSequenceKeypoint.new(0.65, Color3.fromRGB(239, 68, 68)), ColorSequenceKeypoint.new(1.0, Color3.fromRGB(153, 27, 27)) }) }, titleLabel)

        local closeBtn = Create("TextButton", { Size = UDim2.fromOffset(26, 22), Position = UDim2.new(1, -38, 0.5, -11), BackgroundColor3 = Color3.fromRGB(28, 18, 22), Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = Color3.fromRGB(235, 100, 100), Text = "X", ZIndex = 17 }, topBar)
        Corner(closeBtn, 4); closeBtn.MouseButton1Click:Connect(function() Runtime.UI.Open = false; main.Visible = false; Notify("Menu hidden (" .. Config.UI.MenuKey.Name .. " to toggle)") end)

        local dragStart, startPos
        Bind(topBar.InputBegan, function(input) if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragStart = input.Position; startPos = main.Position end end)
        Bind(UserInputService.InputChanged, function(input) if dragStart and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then local delta = input.Position - dragStart; main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X, startPos.Y.Scale, startPos.Y.Offset + delta.Y) end end)
        Bind(UserInputService.InputEnded, function(input) if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragStart = nil end end)

        local sidebar = Create("Frame", { Size = UDim2.new(0, 145, 1, -42), Position = UDim2.fromOffset(0, 42), BackgroundColor3 = Color3.fromRGB(14, 14, 20), BackgroundTransparency = 0.2, BorderSizePixel = 0, ZIndex = 14 }, main)
        Create("Frame", { Size = UDim2.new(0, 1, 1, 0), Position = UDim2.new(1, -1, 0, 0), BackgroundColor3 = Color3.fromRGB(36, 26, 30), BorderSizePixel = 0, ZIndex = 15 }, sidebar)
        local tabList = Create("Frame", { Size = UDim2.new(1, -16, 1, -56), Position = UDim2.fromOffset(8, 12), BackgroundTransparency = 1, ZIndex = 15 }, sidebar)
        Create("UIListLayout", { Padding = UDim.new(0, 6) }, tabList)

        local unloadBtn = Create("TextButton", { Size = UDim2.new(1, -16, 0, 28), Position = UDim2.new(0, 8, 1, -38), BackgroundColor3 = Color3.fromRGB(45, 16, 20), Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = Color3.fromRGB(255, 150, 150), Text = "Unload Script", ZIndex = 16 }, sidebar)
        Corner(unloadBtn, 4); Stroke(unloadBtn, Color3.fromRGB(120, 35, 40), 1, 0.3)

        local contentArea = Create("Frame", { Size = UDim2.new(1, -145, 1, -42), Position = UDim2.fromOffset(145, 42), BackgroundTransparency = 1, ZIndex = 14 }, main)
        local Tabs, TabButtons = {}, {}
        local function SwitchTab(name)
            Runtime.UI.ActiveTab = name
            for tabName, page in pairs(Tabs) do page.Visible = (tabName == name) end
            for tabName, btn in pairs(TabButtons) do
                local active = (tabName == name)
                btn.BackgroundColor3 = active and Color3.fromRGB(32, 18, 22) or Color3.fromRGB(18, 18, 25)
                btn.TextColor3 = active and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(155, 155, 170)
                local ind = btn:FindFirstChild("Indicator"); if ind then ind.Visible = active; ind.BackgroundColor3 = Config.UI.AccentColor end
            end
        end

        local function AddTab(name)
            local btn = Create("TextButton", { Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = Color3.fromRGB(18, 18, 25), BackgroundTransparency = 0.15, Font = Enum.Font.GothamSemibold, TextSize = 13, TextColor3 = Color3.fromRGB(155, 155, 170), Text = "   " .. name, TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 16 }, tabList)
            Corner(btn, 4)
            local ind = Create("Frame", { Name = "Indicator", Size = UDim2.new(0, 3, 0.65, 0), Position = UDim2.new(0, 2, 0.175, 0), BackgroundColor3 = Config.UI.AccentColor, Visible = false, ZIndex = 17 }, btn)
            Corner(ind, 2)
            local page = Create("Frame", { Name = name .. "_Page", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, ZIndex = 14 }, contentArea)
            btn.MouseButton1Click:Connect(function() SwitchTab(name) end)
            Tabs[name] = page; TabButtons[name] = btn; return page
        end

        local function CreateColumnScroll(parent, xScale, wScale, xOff, wOff)
            local scroll = Create("ScrollingFrame", { Size = UDim2.new(wScale, wOff or -14, 1, -20), Position = UDim2.new(xScale, xOff or 10, 0, 10), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = Config.UI.AccentColor, CanvasSize = UDim2.new(0, 0, 0, 0), AutomaticCanvasSize = Enum.AutomaticSize.Y, ZIndex = 15 }, parent)
            Create("UIListLayout", { Padding = UDim.new(0, 10) }, scroll); return scroll
        end

        local function AddGroup(parent, title)
            local box = Create("Frame", { Size = UDim2.new(1, -4, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = Color3.fromRGB(15, 15, 22), BackgroundTransparency = 0.15, ZIndex = 16 }, parent)
            Corner(box, 5); Stroke(box, Color3.fromRGB(40, 28, 32), 1, 0.2)
            Create("TextLabel", { Size = UDim2.new(1, -16, 0, 26), Position = UDim2.fromOffset(10, 2), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(235, 235, 245), Text = title, ZIndex = 17 }, box)
            Create("Frame", { Size = UDim2.new(1, -16, 0, 1), Position = UDim2.fromOffset(8, 28), BackgroundColor3 = Color3.fromRGB(45, 26, 30), BorderSizePixel = 0, ZIndex = 17 }, box)
            local inner = Create("Frame", { Size = UDim2.new(1, -16, 0, 0), Position = UDim2.fromOffset(8, 34), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, ZIndex = 17 }, box)
            Create("UIListLayout", { Padding = UDim.new(0, 6) }, inner); Create("UIPadding", { PaddingBottom = UDim.new(0, 10) }, box); return inner
        end

        local function AddToggle(group, label, tbl, key, cb)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, ZIndex = 18 }, group)
            Create("TextLabel", { Size = UDim2.new(1, -44, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(215, 215, 225), Text = label, ZIndex = 18 }, row)
            local btn = Create("TextButton", { Size = UDim2.fromOffset(34, 16), Position = UDim2.new(1, -34, 0.5, -8), BackgroundColor3 = tbl[key] and Config.UI.AccentColor or Color3.fromRGB(34, 34, 44), Text = "", ZIndex = 19 }, row)
            Corner(btn, 8); local knob = Create("Frame", { Size = UDim2.fromOffset(12, 12), Position = tbl[key] and UDim2.fromOffset(20, 2) or UDim2.fromOffset(2, 2), BackgroundColor3 = Color3.fromRGB(245, 245, 250), ZIndex = 20 }, btn)
            Corner(knob, 6)
            local function Refresh() local on = tbl[key]; btn.BackgroundColor3 = on and Config.UI.AccentColor or Color3.fromRGB(34, 34, 44); knob.Position = on and UDim2.fromOffset(20, 2) or UDim2.fromOffset(2, 2) end
            table.insert(SyncCallbacks, Refresh)
            btn.MouseButton1Click:Connect(function() tbl[key] = not tbl[key]; Refresh(); if cb then cb(tbl[key]) end end)
        end

        local function AddSlider(group, label, tbl, key, minV, maxV, step, suffix, cb)
            local holder = Create("Frame", { Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, ZIndex = 18 }, group)
            Create("TextLabel", { Size = UDim2.new(0.7, 0, 0, 16), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(215, 215, 225), Text = label, ZIndex = 18 }, holder)
            local valLbl = Create("TextLabel", { Size = UDim2.new(0.3, 0, 0, 16), Position = UDim2.new(0.7, 0, 0, 0), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = Color3.fromRGB(190, 190, 205), Text = tostring(tbl[key]) .. (suffix or ""), ZIndex = 18 }, holder)
            local track = Create("Frame", { Size = UDim2.new(1, 0, 0, 6), Position = UDim2.fromOffset(0, 22), BackgroundColor3 = Color3.fromRGB(30, 30, 40), ZIndex = 18 }, holder)
            Corner(track, 3)
            local fill = Create("Frame", { Size = UDim2.fromScale((tbl[key] - minV) / (maxV - minV), 1), BackgroundColor3 = Config.UI.AccentColor, ZIndex = 19 }, track)
            Corner(fill, 3)
            local sliding = false
            local function SetFromX(x)
                local rel = math.clamp((x - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
                local raw = minV + (maxV - minV) * rel
                local snapped = math.floor((raw / step) + 0.5) * step
                snapped = math.clamp(math.floor(snapped * 1000 + 0.5) / 1000, minV, maxV)
                tbl[key] = snapped
                fill.Size = UDim2.fromScale((snapped - minV) / (maxV - minV), 1)
                fill.BackgroundColor3 = Config.UI.AccentColor
                valLbl.Text = tostring(snapped) .. (suffix or "")
                if cb then cb(snapped) end
            end
            table.insert(SyncCallbacks, function() local pct = math.clamp((tbl[key] - minV) / (maxV - minV), 0, 1); fill.Size = UDim2.fromScale(pct, 1); fill.BackgroundColor3 = Config.UI.AccentColor; valLbl.Text = tostring(tbl[key]) .. (suffix or "") end)
            Bind(track.InputBegan, function(inp) if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then sliding = true; SetFromX(inp.Position.X) end end)
            Bind(UserInputService.InputChanged, function(inp) if sliding and (inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch) then SetFromX(inp.Position.X) end end)
            Bind(UserInputService.InputEnded, function(inp) if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then sliding = false end end)
        end

        local function AddDropdown(group, label, tbl, key, options, cb)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, ZIndex = 18 }, group)
            Create("TextLabel", { Size = UDim2.new(0.48, 0, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(215, 215, 225), Text = label, ZIndex = 18 }, row)
            local btn = Create("TextButton", { Size = UDim2.new(0.52, 0, 1, 0), Position = UDim2.new(0.48, 0, 0, 0), BackgroundColor3 = Color3.fromRGB(24, 24, 33), Font = Enum.Font.GothamMedium, TextSize = 11, TextColor3 = Color3.fromRGB(235, 235, 245), Text = tostring(tbl[key]) .. "  ▾", ZIndex = 19 }, row)
            Corner(btn, 4); Stroke(btn, Color3.fromRGB(48, 36, 40), 1, 0.2)
            table.insert(SyncCallbacks, function() btn.Text = tostring(tbl[key]) .. "  ▾" end)
            btn.MouseButton1Click:Connect(function() local idx = table.find(options, tbl[key]) or 0; tbl[key] = options[(idx % #options) + 1]; btn.Text = tostring(tbl[key]) .. "  ▾"; if cb then cb(tbl[key]) end end)
        end

        local function AddKeybind(group, label, tbl, key)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, ZIndex = 18 }, group)
            Create("TextLabel", { Size = UDim2.new(0.6, 0, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(215, 215, 225), Text = label, ZIndex = 18 }, row)
            local btn = Create("TextButton", { Size = UDim2.new(0.4, 0, 1, 0), Position = UDim2.new(0.6, 0, 0, 0), BackgroundColor3 = Color3.fromRGB(24, 24, 33), Font = Enum.Font.Code, TextSize = 11, TextColor3 = Color3.fromRGB(235, 235, 245), Text = "[" .. tbl[key].Name .. "]", ZIndex = 19 }, row)
            Corner(btn, 4); Stroke(btn, Color3.fromRGB(48, 36, 40), 1, 0.2)
            local listening = false
            table.insert(SyncCallbacks, function() btn.Text = "[" .. tbl[key].Name .. "]" end)
            btn.MouseButton1Click:Connect(function() listening = true; btn.Text = "[...]" end)
            Bind(UserInputService.InputBegan, function(inp)
                if not listening then return end
                if inp.UserInputType == Enum.UserInputType.Keyboard then tbl[key] = inp.KeyCode; listening = false; btn.Text = "[" .. tbl[key].Name .. "]"
                elseif inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.MouseButton2 or inp.UserInputType == Enum.UserInputType.MouseButton3 then tbl[key] = inp.UserInputType; listening = false; btn.Text = "[" .. tbl[key].Name .. "]" end
            end)
        end

        local ColorPresets = { Color3.fromRGB(239, 68, 68), Color3.fromRGB(245, 158, 11), Color3.fromRGB(34, 197, 94), Color3.fromRGB(59, 130, 246), Color3.fromRGB(168, 85, 247), Color3.fromRGB(236, 72, 153), Color3.fromRGB(255, 255, 255) }
        local function AddColorSwatch(group, label, tbl, key, cb)
            local row = Create("Frame", { Size = UDim2.new(1, 0, 0, 22), BackgroundTransparency = 1, ZIndex = 18 }, group)
            Create("TextLabel", { Size = UDim2.new(0.65, 0, 1, 0), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(215, 215, 225), Text = label, ZIndex = 18 }, row)
            local btn = Create("TextButton", { Size = UDim2.fromOffset(36, 16), Position = UDim2.new(1, -36, 0.5, -8), BackgroundColor3 = tbl[key], Text = "", ZIndex = 19 }, row)
            Corner(btn, 4); Stroke(btn, Color3.fromRGB(255, 255, 255), 1, 0.65)
            local idx = 1
            table.insert(SyncCallbacks, function() btn.BackgroundColor3 = tbl[key] end)
            btn.MouseButton1Click:Connect(function() idx = (idx % #ColorPresets) + 1; tbl[key] = ColorPresets[idx]; btn.BackgroundColor3 = tbl[key]; if cb then cb(tbl[key]) end end)
        end

        --// Build Tabs
        local tabAimbot = AddTab("Aimbot")
        local tabESP = AddTab("ESP & Preview")
        local tabThemes = AddTab("Themes")
        local tabConfigs = AddTab("Configs")

        --// AIMBOT TAB
        do
            local leftCol = CreateColumnScroll(tabAimbot, 0, 0.5, 10, -14)
            local rightCol = CreateColumnScroll(tabAimbot, 0.5, 0.5, 4, -14)
            local gMain = AddGroup(leftCol, "Aimbot Core")
            AddToggle(gMain, "Enable Aimbot", Config.Aimbot, "Enabled")
            AddToggle(gMain, "Target Players", Config.Aimbot, "TargetPlayers")
            AddToggle(gMain, "Target NPCs", Config.Aimbot, "TargetNPCs")
            AddKeybind(gMain, "Aim Key", Config.Aimbot, "Key")
            AddDropdown(gMain, "Key Mode", Config.Aimbot, "KeyMode", { "Hold", "Toggle" })
            AddDropdown(gMain, "Aim Method", Config.Aimbot, "Method", { "Camera", "Mouse" })
            AddDropdown(gMain, "Target Part", Config.Aimbot, "AimPart", { "Head", "HumanoidRootPart", "UpperTorso", "Closest" })
            AddDropdown(gMain, "Target Priority", Config.Aimbot, "Priority", { "Crosshair", "Distance", "LowestHP" })
            AddSlider(gMain, "Smoothing", Config.Aimbot, "Smoothing", 1, 100, 1, "%")
            local gAdv = AddGroup(rightCol, "Advanced & Checks")
            AddToggle(gAdv, "Show FOV Circle", Config.Aimbot, "FOVEnabled")
            AddSlider(gAdv, "FOV Radius", Config.Aimbot, "FOVRadius", 30, 500, 5, "px")
            AddToggle(gAdv, "FOV Filled", Config.Aimbot, "FOVFilled")
            AddColorSwatch(gAdv, "FOV Color", Config.Aimbot, "FOVColor")
            AddToggle(gAdv, "Team Check", Config.Aimbot, "TeamCheck")
            AddToggle(gAdv, "Wall / Visibility Check", Config.Aimbot, "WallCheck")
            AddToggle(gAdv, "Alive Check", Config.Aimbot, "AliveCheck")
            AddToggle(gAdv, "ForceField Check", Config.Aimbot, "ForceFieldCheck")
            AddToggle(gAdv, "Sticky Target", Config.Aimbot, "StickyTarget")
            AddSlider(gAdv, "Max Distance", Config.Aimbot, "MaxDistance", 50, 2500, 25, "m")
            local gPred = AddGroup(rightCol, "Prediction & Trigger")
            AddToggle(gPred, "Velocity Prediction", Config.Aimbot, "Prediction")
            AddSlider(gPred, "Prediction Scale", Config.Aimbot, "PredictionFactor", 0.01, 0.50, 0.01, "s")
            AddToggle(gPred, "Gravity Drop Comp", Config.Aimbot, "GravityComp")
            AddSlider(gPred, "Gravity Scale", Config.Aimbot, "GravityFactor", 0.01, 0.30, 0.01, "")
            AddToggle(gPred, "Triggerbot", Config.Aimbot, "Triggerbot")
            AddSlider(gPred, "Trigger Delay", Config.Aimbot, "TriggerDelay", 0, 250, 5, "ms")
        end

        --// ESP & LIVE PREVIEW TAB
        do
            local espScroll = CreateColumnScroll(tabESP, 0, 0.54, 10, -14)
            local previewPane = Create("Frame", { Size = UDim2.new(0.46, -14, 1, -20), Position = UDim2.new(0.54, 4, 0, 10), BackgroundColor3 = Color3.fromRGB(14, 14, 21), BackgroundTransparency = 0.12, ZIndex = 16 }, tabESP)
            Corner(previewPane, 5); Stroke(previewPane, Color3.fromRGB(48, 28, 32), 1, 0.15)

            local gESP = AddGroup(espScroll, "ESP Targets & Filters")
            AddToggle(gESP, "Enable ESP", Config.ESP, "Enabled")
            AddToggle(gESP, "Show Players", Config.ESP, "Players")
            AddToggle(gESP, "Show NPCs", Config.ESP, "NPCs")
            AddToggle(gESP, "Team Check", Config.ESP, "TeamCheck")
            AddToggle(gESP, "Alive Check", Config.ESP, "AliveCheck")
            AddToggle(gESP, "Use Team Color", Config.ESP, "UseTeamColor")
            AddSlider(gESP, "Max Distance", Config.ESP, "MaxDistance", 50, 3000, 50, "m")

            local gFeat = AddGroup(espScroll, "Visual Elements")
            AddToggle(gFeat, "2D Box", Config.ESP, "Box")
            AddDropdown(gFeat, "Box Style", Config.ESP, "BoxStyle", { "Corner", "Full" })
            AddToggle(gFeat, "Box Fill", Config.ESP, "BoxFill")
            AddToggle(gFeat, "Name Tag", Config.ESP, "Name")
            AddToggle(gFeat, "Health Bar", Config.ESP, "HealthBar")
            AddToggle(gFeat, "Health Text", Config.ESP, "HealthText")
            AddToggle(gFeat, "Distance Tag", Config.ESP, "Distance")
            AddToggle(gFeat, "Tracers", Config.ESP, "Tracers")
            AddDropdown(gFeat, "Tracer Origin", Config.ESP, "TracerOrigin", { "Bottom", "Center", "Mouse" })
            AddToggle(gFeat, "Head Dot", Config.ESP, "HeadDot")
            AddToggle(gFeat, "Look Direction", Config.ESP, "LookDir")
            AddToggle(gFeat, "Skeleton (R6/R15)", Config.ESP, "Skeleton")
            AddToggle(gFeat, "Chams (Highlight)", Config.ESP, "Chams")

            local gCols = AddGroup(espScroll, "ESP Colors")
            AddColorSwatch(gCols, "Player Color", Config.ESP, "PlayerColor")
            AddColorSwatch(gCols, "NPC Color", Config.ESP, "NPCColor")
            AddColorSwatch(gCols, "Tracer Color", Config.ESP, "TracerColor")
            AddColorSwatch(gCols, "Skeleton Color", Config.ESP, "SkeletonColor")
            AddColorSwatch(gCols, "Chams Color", Config.ESP, "ChamsColor")

            --// Live Interactive ESP Preview Widget
            Create("TextLabel", { Size = UDim2.new(1, -16, 0, 26), Position = UDim2.fromOffset(10, 2), BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(235, 235, 245), Text = "ESP Live Preview", ZIndex = 17 }, previewPane)
            local stage = Create("Frame", { Size = UDim2.new(1, -16, 1, -126), Position = UDim2.fromOffset(8, 30), BackgroundColor3 = Color3.fromRGB(10, 10, 14), ClipsDescendants = true, ZIndex = 17 }, previewPane)
            Corner(stage, 4); Stroke(stage, Color3.fromRGB(36, 36, 48), 1, 0.2)
            for i = 1, 5 do
                Create("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.fromScale(0, i / 6), BackgroundColor3 = Color3.fromRGB(24, 24, 34), BorderSizePixel = 0, ZIndex = 17 }, stage)
                Create("Frame", { Size = UDim2.new(0, 1, 1, 0), Position = UDim2.fromScale(i / 6, 0), BackgroundColor3 = Color3.fromRGB(24, 24, 34), BorderSizePixel = 0, ZIndex = 17 }, stage)
            end

            local rig = Create("Frame", { Size = UDim2.fromOffset(110, 190), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.52), BackgroundTransparency = 1, ZIndex = 18 }, stage)
            local function RigPart(name, w, h, x, y, radius)
                local part = Create("Frame", { Name = name, Size = UDim2.fromOffset(w, h), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), BackgroundColor3 = Color3.fromRGB(68, 72, 88), BorderSizePixel = 0, ZIndex = 19 }, rig)
                Corner(part, radius or 3); local st = Stroke(part, Config.ESP.ChamsColor, 1, 1); st.Name = "ChamsStroke"; return part
            end
            local pHead = RigPart("Head", 26, 26, 55, 22, 13); local pTorso = RigPart("Torso", 42, 56, 55, 66, 4); local pLArm = RigPart("LArm", 14, 52, 23, 66, 4); local pRArm = RigPart("RArm", 14, 52, 87, 66, 4); local pLLeg = RigPart("LLeg", 17, 62, 43, 128, 4); local pRLeg = RigPart("RLeg", 17, 62, 67, 128, 4)
            local rigParts = { pHead, pTorso, pLArm, pRArm, pLLeg, pRLeg }
            local pvBoxFill = Create("Frame", { Size = UDim2.fromOffset(102, 162), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(55, 86), BackgroundColor3 = Config.ESP.PlayerColor, BackgroundTransparency = 0.85, BorderSizePixel = 0, ZIndex = 20 }, rig)
            local pvFullBox = Create("Frame", { Size = UDim2.fromOffset(102, 162), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(55, 86), BackgroundTransparency = 1, ZIndex = 21 }, rig)
            local pvFullStroke = Stroke(pvFullBox, Config.ESP.PlayerColor, 1.5, 0)
            local pvCorners = {}
            local cornerDefs = { { 4, 5, 18, 2 }, { 4, 5, 2, 18 }, { 88, 5, 18, 2 }, { 104, 5, 2, 18 }, { 4, 165, 18, 2 }, { 4, 149, 2, 18 }, { 88, 165, 18, 2 }, { 104, 149, 2, 18 } }
            for _, d in ipairs(cornerDefs) do
                table.insert(pvCorners, Create("Frame", { Position = UDim2.fromOffset(d[1], d[2]), Size = UDim2.fromOffset(d[3], d[4]), BackgroundColor3 = Config.ESP.PlayerColor, BorderSizePixel = 0, ZIndex = 22 }, rig))
            end
            local pvName = Create("TextLabel", { Size = UDim2.fromOffset(140, 16), AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.fromOffset(55, 2), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 11, TextColor3 = Color3.fromRGB(255, 255, 255), TextStrokeTransparency = 0, Text = "Player_01", ZIndex = 23 }, rig)
            local pvHpBg = Create("Frame", { Size = UDim2.fromOffset(4, 162), Position = UDim2.fromOffset(-4, 5), BackgroundColor3 = Color3.fromRGB(10, 10, 12), BorderSizePixel = 0, ZIndex = 22 }, rig)
            local pvHpFill = Create("Frame", { Size = UDim2.fromScale(1, 0.78), AnchorPoint = Vector2.new(0, 1), Position = UDim2.fromScale(0, 1), BackgroundColor3 = Color3.fromRGB(34, 197, 94), BorderSizePixel = 0, ZIndex = 23 }, pvHpBg)
            local pvHpText = Create("TextLabel", { Size = UDim2.fromOffset(34, 12), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.fromOffset(-7, 40), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 10, TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = Color3.fromRGB(235, 235, 240), TextStrokeTransparency = 0, Text = "78", ZIndex = 23 }, rig)
            local pvDist = Create("TextLabel", { Size = UDim2.fromOffset(120, 14), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(55, 170), BackgroundTransparency = 1, Font = Enum.Font.Code, TextSize = 11, TextColor3 = Color3.fromRGB(210, 210, 225), TextStrokeTransparency = 0, Text = "[42m]", ZIndex = 23 }, rig)
            local pvHeadDot = Create("Frame", { Size = UDim2.fromOffset(6, 6), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(55, 22), BackgroundColor3 = Config.ESP.PlayerColor, ZIndex = 24 }, rig)
            Corner(pvHeadDot, 6)
            local pvLook = Create("Frame", { Size = UDim2.fromOffset(28, 2), Position = UDim2.fromOffset(55, 21), BackgroundColor3 = Color3.fromRGB(255, 255, 100), BorderSizePixel = 0, ZIndex = 24 }, rig)
            local pvTracer = Create("Frame", { Size = UDim2.fromOffset(2, 46), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(55, 168), BackgroundColor3 = Config.ESP.TracerColor, BorderSizePixel = 0, ZIndex = 20 }, rig)
            local pvSkelLines = {}
            local function MakeSkelLine(x1, y1, x2, y2)
                local dx, dy = x2 - x1, y2 - y1; local len = math.sqrt(dx * dx + dy * dy)
                table.insert(pvSkelLines, Create("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset((x1 + x2) / 2, (y1 + y2) / 2), Size = UDim2.fromOffset(len, 1.5), Rotation = math.deg(math.atan2(dy, dx)), BackgroundColor3 = Config.ESP.SkeletonColor, BorderSizePixel = 0, ZIndex = 22 }, rig))
            end
            MakeSkelLine(55, 22, 55, 42); MakeSkelLine(55, 42, 23, 42); MakeSkelLine(55, 42, 87, 42); MakeSkelLine(23, 42, 23, 88); MakeSkelLine(87, 42, 87, 88); MakeSkelLine(55, 42, 55, 94); MakeSkelLine(55, 94, 43, 98); MakeSkelLine(55, 94, 67, 98); MakeSkelLine(43, 98, 43, 156); MakeSkelLine(67, 98, 67, 156)

            local pvCtrl = Create("Frame", { Size = UDim2.new(1, -16, 0, 88), Position = UDim2.new(0, 8, 1, -92), BackgroundTransparency = 1, ZIndex = 18 }, previewPane)
            Create("UIListLayout", { Padding = UDim.new(0, 4) }, pvCtrl)
            AddSlider(pvCtrl, "Preview Health", Config.Preview, "HP", 0, 100, 1, "%")
            AddDropdown(pvCtrl, "Preview Target", Config.Preview, "Mode", { "Player", "NPC" })
            AddToggle(pvCtrl, "Animate Rig", Config.Preview, "Animate")

            table.insert(Runtime.RenderTasks, function()
                if not previewPane.Visible or not tabESP.Visible then return end
                local e = Config.ESP; local enabled = e.Enabled; local col = (Config.Preview.Mode == "NPC") and e.NPCColor or e.PlayerColor
                if Config.Preview.Animate then local t = os.clock(); rig.Position = UDim2.new(0.5, math.sin(t * 1.8) * 14, 0.52, math.cos(t * 2.6) * 4) else rig.Position = UDim2.fromScale(0.5, 0.52) end
                pvBoxFill.Visible = enabled and e.BoxFill; pvBoxFill.BackgroundColor3 = col; pvBoxFill.BackgroundTransparency = 1 - e.BoxFillAlpha
                pvFullBox.Visible = enabled and e.Box and e.BoxStyle == "Full"; pvFullStroke.Color = col
                local showCorners = enabled and e.Box and e.BoxStyle == "Corner"
                for _, c in ipairs(pvCorners) do c.Visible = showCorners; c.BackgroundColor3 = col end
                pvName.Visible = enabled and e.Name; pvName.Text = (Config.Preview.Mode == "NPC") and "[NPC] Guard_04" or "Player_01"; pvName.TextColor3 = col
                local hpPct = math.clamp(Config.Preview.HP / 100, 0, 1)
                pvHpBg.Visible = enabled and e.HealthBar; pvHpFill.Size = UDim2.fromScale(1, hpPct); pvHpFill.BackgroundColor3 = Color3.fromRGB(math.floor(255 * (1 - hpPct) + 0.5), math.floor(255 * hpPct + 0.5), 40)
                pvHpText.Visible = enabled and e.HealthText; pvHpText.Text = tostring(Config.Preview.HP); pvHpText.Position = UDim2.fromOffset(-7, 5 + (1 - hpPct) * 162)
                pvDist.Visible = enabled and e.Distance; pvHeadDot.Visible = enabled and e.HeadDot; pvHeadDot.BackgroundColor3 = col; pvLook.Visible = enabled and e.LookDir
                pvTracer.Visible = enabled and e.Tracers; pvTracer.BackgroundColor3 = e.TracerColor
                for _, ln in ipairs(pvSkelLines) do ln.Visible = enabled and e.Skeleton; ln.BackgroundColor3 = e.SkeletonColor end
                for _, part in ipairs(rigParts) do
                    if enabled and e.Chams then
                        part.BackgroundColor3 = e.ChamsColor; part.BackgroundTransparency = 0.25
                        local st = part:FindFirstChild("ChamsStroke"); if st then st.Color = Color3.fromRGB(255, 255, 255); st.Transparency = 0.2 end
                    else
                        part.BackgroundColor3 = Color3.fromRGB(68, 72, 88); part.BackgroundTransparency = 0
                        local st = part:FindFirstChild("ChamsStroke"); if st then st.Transparency = 1 end
                    end
                end
            end)
        end

        --// THEMES TAB
        do
            local leftCol = CreateColumnScroll(tabThemes, 0, 0.5, 10, -14)
            local rightCol = CreateColumnScroll(tabThemes, 0.5, 0.5, 4, -14)
            local gAnim = AddGroup(leftCol, "Background Float Themes")
            AddDropdown(gAnim, "Float Effect", Config.UI, "ThemeAnimation", { "Fire", "Snow", "Stars", "Cloud", "Sakura", "CyberRain", "None" })
            AddSlider(gAnim, "Particle Density", Config.UI, "ParticleDensity", 10, 120, 5, "")
            AddSlider(gAnim, "Float Speed", Config.UI, "ParticleSpeed", 0.2, 3.0, 0.1, "x")
            local gStyle = AddGroup(rightCol, "Panel & Interface")
            AddColorSwatch(gStyle, "Accent Color", Config.UI, "AccentColor", function(c)
                wmStroke.Color = c
                for _, fn in ipairs(SyncCallbacks) do pcall(fn) end
                SwitchTab(Runtime.UI.ActiveTab)
            end)
            AddKeybind(gStyle, "Menu Toggle Key", Config.UI, "MenuKey")
            AddToggle(gStyle, "Show Watermark", Config.UI, "Watermark", function(on) watermark.Visible = on end)
        end

        --// CONFIGS TAB
        do
            local leftCol = CreateColumnScroll(tabConfigs, 0, 0.5, 10, -14)
            local rightCol = CreateColumnScroll(tabConfigs, 0.5, 0.5, 4, -14)
            local gSave = AddGroup(leftCol, "Manage Configs")
            local cfgInput = Create("TextBox", { Size = UDim2.new(1, 0, 0, 26), BackgroundColor3 = Color3.fromRGB(22, 22, 30), Font = Enum.Font.Code, TextSize = 12, PlaceholderText = "Config name", PlaceholderColor3 = Color3.fromRGB(110, 110, 125), TextColor3 = Color3.fromRGB(235, 235, 245), Text = "default", ClearTextOnFocus = false, ZIndex = 18 }, gSave)
            Corner(cfgInput, 4); Stroke(cfgInput, Color3.fromRGB(48, 34, 38), 1, 0.2)
            local selectedCfg = "default"
            local listGroup = AddGroup(rightCol, "Saved Profiles")
            local refreshList
            local function ActionBtn(parent, text, col, cb)
                local b = Create("TextButton", { Size = UDim2.new(1, 0, 0, 26), BackgroundColor3 = col or Color3.fromRGB(28, 22, 26), Font = Enum.Font.GothamSemibold, TextSize = 12, TextColor3 = Color3.fromRGB(240, 240, 248), Text = text, ZIndex = 18 }, parent)
                Corner(b, 4); Stroke(b, Color3.fromRGB(60, 32, 36), 1, 0.2); b.MouseButton1Click:Connect(cb); return b
            end
            ActionBtn(gSave, "Save Config", Color3.fromRGB(55, 20, 24), function() local name = cfgInput.Text ~= "" and cfgInput.Text or selectedCfg; local ok, msg = ConfigMgr.Save(name); Notify(msg); if ok then refreshList() end end)
            ActionBtn(gSave, "Load Selected", nil, function() local name = cfgInput.Text ~= "" and cfgInput.Text or selectedCfg; local _, msg = ConfigMgr.Load(name); Notify(msg) end)
            ActionBtn(gSave, "Set Auto-Load", nil, function() local name = cfgInput.Text ~= "" and cfgInput.Text or selectedCfg; local _, msg = ConfigMgr.SetAutoLoad(name); Notify(msg) end)
            ActionBtn(gSave, "Delete Selected", Color3.fromRGB(42, 16, 18), function() local name = cfgInput.Text ~= "" and cfgInput.Text or selectedCfg; local _, msg = ConfigMgr.Delete(name); Notify(msg); refreshList() end)
            ActionBtn(gSave, "Refresh List", nil, function() refreshList(); Notify("Config list refreshed") end)
            refreshList = function()
                for _, child in ipairs(listGroup:GetChildren()) do if child:IsA("TextButton") then child:Destroy() end end
                local items = ConfigMgr.List()
                if #items == 0 then ActionBtn(listGroup, "(No saved configs yet)", Color3.fromRGB(18, 18, 25), function() end); return end
                for _, name in ipairs(items) do ActionBtn(listGroup, name, Color3.fromRGB(22, 22, 30), function() selectedCfg = name; cfgInput.Text = name; Notify("Selected '" .. name .. "'") end) end
            end
            refreshList()
        end

        SwitchTab("Aimbot")

        local fpsCounter, fpsAccum = 0, 0
        table.insert(Runtime.RenderTasks, function(dt)
            local t = os.clock()
            titleLabel.TextTransparency = 0
            titleLabel.TextStrokeTransparency = 0
            titleLabel.Rotation = math.sin(t * 2) * 1.5
            fpsCounter = fpsCounter + 1; fpsAccum = fpsAccum + dt
            if fpsAccum >= 0.5 then
                local fps = math.floor(fpsCounter / fpsAccum + 0.5)
                wmText.Text = string.format("Red parth | %d fps | %s", fps, Config.UI.ThemeAnimation)
                fpsCounter = 0; fpsAccum = 0
            end
            watermark.Visible = Config.UI.Watermark
        end)

        Bind(UserInputService.InputBegan, function(inp, gpe)
            if gpe then return end
            if inp.KeyCode == Config.UI.MenuKey or inp.UserInputType == Config.UI.MenuKey then
                Runtime.UI.Open = not Runtime.UI.Open
                main.Visible = Runtime.UI.Open
            end
        end)
        return unloadBtn
    end
end

--// Aimbot Engine
local AimbotEngine = { Active = false, ToggledOn = false, LockedTarget = nil, LastTriggerTime = 0, FOVCircle = nil }
do
    local rayParams = RaycastParams.new(); rayParams.FilterType = Enum.RaycastFilterType.Exclude; rayParams.IgnoreWater = true
    function AimbotEngine.Init()
        AimbotEngine.FOVCircle = DrawLib.New("Circle", { Visible = false, Thickness = 1.5, NumSides = Config.Aimbot.FOVSides, Color = Config.Aimbot.FOVColor, Transparency = 0.85, Filled = false, ZIndex = 10 })
        Bind(UserInputService.InputBegan, function(inp, gpe) if gpe then return end; if Config.Aimbot.KeyMode == "Toggle" then if inp.KeyCode == Config.Aimbot.Key or inp.UserInputType == Config.Aimbot.Key then AimbotEngine.ToggledOn = not AimbotEngine.ToggledOn end end end)
    end
    local function IsKeyDown()
        if Config.Aimbot.KeyMode == "Toggle" then return AimbotEngine.ToggledOn end
        local k = Config.Aimbot.Key
        if k.EnumType == Enum.UserInputType then return UserInputService:IsMouseButtonPressed(k) end
        return UserInputService:IsKeyDown(k)
    end
    local function IsVisible(part, targetModel)
        if not Config.Aimbot.WallCheck then return true end
        local origin = Camera.CFrame.Position; local dir = part.Position - origin
        local ignore = { Camera }; if LocalPlayer.Character then table.insert(ignore, LocalPlayer.Character) end
        rayParams.FilterDescendantsInstances = ignore
        local res = Workspace:Raycast(origin, dir, rayParams)
        if not res then return true end
        return res.Instance:IsDescendantOf(targetModel)
    end
    local function GetAimPart(target)
        local mode = Config.Aimbot.AimPart
        if mode ~= "Closest" then return target.Model:FindFirstChild(mode) or target.Head or target.Root end
        local mousePos = UserInputService:GetMouseLocation(); local bestPart, bestDist = target.Head or target.Root, math.huge
        for _, name in ipairs({ "Head", "UpperTorso", "Torso", "HumanoidRootPart" }) do
            local p = target.Model:FindFirstChild(name)
            if p and p:IsA("BasePart") then
                local sp, onScr = Camera:WorldToViewportPoint(p.Position)
                if onScr and sp.Z > 0 then local d = (Vector2.new(sp.X, sp.Y) - mousePos).Magnitude; if d < bestDist then bestDist = d; bestPart = p end end
            end
        end
        return bestPart
    end
    local function SelectTarget()
        local mousePos = UserInputService:GetMouseLocation(); local a = Config.Aimbot; local camPos = Camera.CFrame.Position
        if a.StickyTarget and AimbotEngine.LockedTarget then
            local lt = AimbotEngine.LockedTarget
            if lt.Model and lt.Model.Parent and lt.Humanoid and lt.Humanoid.Health > 0 then
                local part = GetAimPart(lt)
                if part then
                    local dist3D = (part.Position - camPos).Magnitude; local sp, onScr = Camera:WorldToViewportPoint(part.Position)
                    if onScr and sp.Z > 0 and dist3D <= a.MaxDistance then
                        local fovDist = (Vector2.new(sp.X, sp.Y) - mousePos).Magnitude
                        if (not a.FOVEnabled or fovDist <= a.FOVRadius * 1.2) and IsVisible(part, lt.Model) then return lt, part end
                    end
                end
            end
            AimbotEngine.LockedTarget = nil
        end
        local targets = Tracker.GetTargets(a.TargetPlayers, a.TargetNPCs, a.TeamCheck, a.AliveCheck, a.ForceFieldCheck)
        local bestTarget, bestPart = nil, nil; local bestScore = math.huge
        for _, t in ipairs(targets) do
            local part = GetAimPart(t)
            if part then
                local dist3D = (part.Position - camPos).Magnitude
                if dist3D <= a.MaxDistance then
                    local sp, onScr = Camera:WorldToViewportPoint(part.Position)
                    if onScr and sp.Z > 0 then
                        local fovDist = (Vector2.new(sp.X, sp.Y) - mousePos).Magnitude
                        if (not a.FOVEnabled) or (fovDist <= a.FOVRadius) then
                            if IsVisible(part, t.Model) then
                                local score = fovDist
                                if a.Priority == "Distance" then score = dist3D elseif a.Priority == "LowestHP" then score = t.Humanoid.Health end
                                if score < bestScore then bestScore = score; bestTarget = t; bestPart = part end
                            end
                        end
                    end
                end
            end
        end
        AimbotEngine.LockedTarget = bestTarget; return bestTarget, bestPart
    end
    function AimbotEngine.Step(dt)
        local a = Config.Aimbot; local mousePos = UserInputService:GetMouseLocation()
        if AimbotEngine.FOVCircle then
            AimbotEngine.FOVCircle.Visible = a.Enabled and a.FOVEnabled; AimbotEngine.FOVCircle.Position = mousePos; AimbotEngine.FOVCircle.Radius = a.FOVRadius
            AimbotEngine.FOVCircle.Color = a.FOVColor; AimbotEngine.FOVCircle.Filled = a.FOVFilled; AimbotEngine.FOVCircle.Transparency = a.FOVFilled and 0.18 or 0.85
            if Env.HasDrawing then AimbotEngine.FOVCircle.NumSides = a.FOVSides end
        end
        if not a.Enabled then AimbotEngine.LockedTarget = nil; return end
        local keyHeld = IsKeyDown()
        if not keyHeld and not a.Triggerbot then AimbotEngine.LockedTarget = nil; return end
        local target, part = SelectTarget()
        if not target or not part then return end
        local aimPos = part.Position
        if a.Prediction then local vel = part.AssemblyLinearVelocity or Vector3.new(); local dist = (aimPos - Camera.CFrame.Position).Magnitude; aimPos = aimPos + vel * a.PredictionFactor * (dist / 150) end
        if a.GravityComp then local dist = (aimPos - Camera.CFrame.Position).Magnitude; aimPos = aimPos + Vector3.new(0, (dist * 0.1) * a.GravityFactor, 0) end
        if keyHeld then
            local alpha = math.clamp(1 - (a.Smoothing / 105), 0.04, 1)
            if a.Method == "Mouse" and Env.HasMouseMove then
                local sp, onScr = Camera:WorldToViewportPoint(aimPos)
                if onScr and sp.Z > 0 then local dx = (sp.X - mousePos.X) * alpha; local dy = (sp.Y - mousePos.Y) * alpha; mousemoverel(dx, dy) end
            else
                local targetCF = CFrame.lookAt(Camera.CFrame.Position, aimPos)
                Camera.CFrame = Camera.CFrame:Lerp(targetCF, math.clamp(alpha * (dt * 60), 0.02, 1))
            end
        end
        if a.Triggerbot and Env.HasMouseClick then
            local sp, onScr = Camera:WorldToViewportPoint(aimPos)
            if onScr and sp.Z > 0 then
                local distFromCross = (Vector2.new(sp.X, sp.Y) - mousePos).Magnitude
                if distFromCross <= 14 and (os.clock() - AimbotEngine.LastTriggerTime) * 1000 >= a.TriggerDelay then
                    AimbotEngine.LastTriggerTime = os.clock()
                    if typeof(mouse1click) == "function" then mouse1click() else mouse1press(); task.delay(0.02, mouse1release) end
                end
            end
        end
    end
end

--// ESP Render Engine
local ESPEngine = { Entries = {}, Highlights = {} }
do
    local R15Joints = { { "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" }, { "UpperTorso", "LeftUpperArm" }, { "LeftUpperArm", "LeftLowerArm" }, { "LeftLowerArm", "LeftHand" }, { "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" }, { "LowerTorso", "LeftUpperLeg" }, { "LeftUpperLeg", "LeftLowerLeg" }, { "LeftLowerLeg", "LeftFoot" }, { "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" } }
    local R6Joints = { { "Head", "Torso" }, { "Torso", "Left Arm" }, { "Torso", "Right Arm" }, { "Torso", "Left Leg" }, { "Torso", "Right Leg" } }
    local function CreateEntry()
        local entry = { Fill = DrawLib.New("Square", { Visible = false, Filled = true, Thickness = 0, ZIndex = 1 }), Box = DrawLib.New("Square", { Visible = false, Filled = false, Thickness = 1.5, ZIndex = 2 }), Corners = {}, Name = DrawLib.New("Text", { Visible = false, Size = 13, Center = true, Outline = true, ZIndex = 4 }), Distance = DrawLib.New("Text", { Visible = false, Size = 12, Center = true, Outline = true, ZIndex = 4 }), HealthBg = DrawLib.New("Square", { Visible = false, Filled = true, Color = Color3.fromRGB(12, 12, 16), ZIndex = 2 }), HealthBar = DrawLib.New("Square", { Visible = false, Filled = true, ZIndex = 3 }), HealthText = DrawLib.New("Text", { Visible = false, Size = 11, Center = false, Outline = true, ZIndex = 4 }), Tracer = DrawLib.New("Line", { Visible = false, Thickness = 1.2, ZIndex = 1 }), HeadDot = DrawLib.New("Circle", { Visible = false, Filled = true, Radius = 3.5, ZIndex = 4 }), LookLine = DrawLib.New("Line", { Visible = false, Thickness = 1.5, Color = Color3.fromRGB(255, 255, 110), ZIndex = 3 }), Skeleton = {} }
        for i = 1, 8 do entry.Corners[i] = DrawLib.New("Line", { Visible = false, Thickness = 1.6, ZIndex = 3 }) end
        for i = 1, 14 do entry.Skeleton[i] = DrawLib.New("Line", { Visible = false, Thickness = 1.3, ZIndex = 2 }) end
        return entry
    end
    local function HideEntry(entry)
        entry.Fill.Visible = false; entry.Box.Visible = false; entry.Name.Visible = false; entry.Distance.Visible = false; entry.HealthBg.Visible = false; entry.HealthBar.Visible = false; entry.HealthText.Visible = false; entry.Tracer.Visible = false; entry.HeadDot.Visible = false; entry.LookLine.Visible = false
        for _, l in ipairs(entry.Corners) do l.Visible = false end
        for _, l in ipairs(entry.Skeleton) do l.Visible = false end
    end
    local function DestroyEntry(model)
        local entry = ESPEngine.Entries[model]
        if entry then
            entry.Fill:Remove(); entry.Box:Remove(); entry.Name:Remove(); entry.Distance:Remove(); entry.HealthBg:Remove(); entry.HealthBar:Remove(); entry.HealthText:Remove(); entry.Tracer:Remove(); entry.HeadDot:Remove(); entry.LookLine:Remove()
            for _, l in ipairs(entry.Corners) do l:Remove() end
            for _, l in ipairs(entry.Skeleton) do l:Remove() end
            ESPEngine.Entries[model] = nil
        end
        local hl = ESPEngine.Highlights[model]
        if hl then pcall(function() hl:Destroy() end); ESPEngine.Highlights[model] = nil end
    end
    function ESPEngine.CleanupAll()
        local keys = {}
        for model in pairs(ESPEngine.Entries) do table.insert(keys, model) end
        for model in pairs(ESPEngine.Highlights) do if not ESPEngine.Entries[model] then table.insert(keys, model) end end
        for _, model in ipairs(keys) do DestroyEntry(model) end
    end
    function ESPEngine.Step()
        local e = Config.ESP; local vp = Camera.ViewportSize; local camPos = Camera.CFrame.Position
        if not e.Enabled then
            for _, entry in pairs(ESPEngine.Entries) do HideEntry(entry) end
            for model, hl in pairs(ESPEngine.Highlights) do if hl then hl.Enabled = false end; if not model.Parent then DestroyEntry(model) end end
            return
        end
        local targets = Tracker.GetTargets(e.Players, e.NPCs, e.TeamCheck, e.AliveCheck, false)
        local activeModels = {}
        for _, t in ipairs(targets) do
            local model = t.Model; local dist = (t.Root.Position - camPos).Magnitude
            if dist <= e.MaxDistance then
                activeModels[model] = t
                if e.Chams then
                    local hl = ESPEngine.Highlights[model]
                    if not hl or not hl.Parent then hl = Instance.new("Highlight"); hl.Name = "RedParth_Cham"; hl.Adornee = model; hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop; hl.Parent = model; ESPEngine.Highlights[model] = hl end
                    hl.Enabled = true; hl.FillColor = e.ChamsColor; hl.FillTransparency = e.ChamsFillAlpha; hl.OutlineColor = Color3.new(1, 1, 1); hl.OutlineTransparency = e.ChamsOutlineAlpha
                elseif ESPEngine.Highlights[model] then ESPEngine.Highlights[model].Enabled = false end
                local entry = ESPEngine.Entries[model]
                if not entry then entry = CreateEntry(); ESPEngine.Entries[model] = entry end
                local rootPos = t.Root.Position
                local topPos = (t.Head and t.Head.Position or rootPos) + Vector3.new(0, 1.15, 0)
                local botPos = rootPos - Vector3.new(0, 2.85, 0)
                local topScr, topVis = Camera:WorldToViewportPoint(topPos)
                local botScr, botVis = Camera:WorldToViewportPoint(botPos)
                local rootScr, rootVis = Camera:WorldToViewportPoint(rootPos)
                if rootScr.Z > 0 and (topVis or botVis or rootVis) then
                    local boxH = math.max(12, math.abs(botScr.Y - topScr.Y)); local boxW = math.max(8, boxH * 0.58)
                    local boxX = rootScr.X - boxW * 0.5; local boxY = topScr.Y
                    local col = t.IsNPC and e.NPCColor or e.PlayerColor
                    if not t.IsNPC and e.UseTeamColor and t.Player and t.Player.TeamColor then col = t.Player.TeamColor.Color end
                    if e.BoxFill then entry.Fill.Visible = true; entry.Fill.Position = Vector2.new(boxX, boxY); entry.Fill.Size = Vector2.new(boxW, boxH); entry.Fill.Color = col; entry.Fill.Transparency = e.BoxFillAlpha else entry.Fill.Visible = false end
                    if e.Box and e.BoxStyle == "Full" then
                        entry.Box.Visible = true; entry.Box.Position = Vector2.new(boxX, boxY); entry.Box.Size = Vector2.new(boxW, boxH); entry.Box.Color = col; entry.Box.Transparency = 0.95
                        for _, c in ipairs(entry.Corners) do c.Visible = false end
                    elseif e.Box and e.BoxStyle == "Corner" then
                        entry.Box.Visible = false
                        local cw = math.max(4, boxW * 0.24); local ch = math.max(4, boxH * 0.22)
                        local x1, y1 = boxX, boxY; local x2, y2 = boxX + boxW, boxY + boxH
                        local pts = { { Vector2.new(x1, y1), Vector2.new(x1 + cw, y1) }, { Vector2.new(x1, y1), Vector2.new(x1, y1 + ch) }, { Vector2.new(x2, y1), Vector2.new(x2 - cw, y1) }, { Vector2.new(x2, y1), Vector2.new(x2, y1 + ch) }, { Vector2.new(x1, y2), Vector2.new(x1 + cw, y2) }, { Vector2.new(x1, y2), Vector2.new(x1, y2 - ch) }, { Vector2.new(x2, y2), Vector2.new(x2 - cw, y2) }, { Vector2.new(x2, y2), Vector2.new(x2, y2 - ch) } }
                        for i, seg in ipairs(entry.Corners) do seg.Visible = true; seg.From = pts[i][1]; seg.To = pts[i][2]; seg.Color = col; seg.Transparency = 0.95 end
                    else entry.Box.Visible = false; for _, c in ipairs(entry.Corners) do c.Visible = false end end
                    if e.Name then entry.Name.Visible = true; entry.Name.Text = (t.IsNPC and "[NPC] " or "") .. t.Name; entry.Name.Position = Vector2.new(rootScr.X, boxY - 15); entry.Name.Color = col; entry.Name.Transparency = 1 else entry.Name.Visible = false end
                    local maxHp = math.max(1, t.Humanoid.MaxHealth); local hpPct = math.clamp(t.Humanoid.Health / maxHp, 0, 1)
                    if e.HealthBar then
                        entry.HealthBg.Visible = true; entry.HealthBg.Position = Vector2.new(boxX - 6, boxY); entry.HealthBg.Size = Vector2.new(3, boxH); entry.HealthBg.Transparency = 0.8
                        local fillH = math.max(1, boxH * hpPct)
                        entry.HealthBar.Visible = true; entry.HealthBar.Position = Vector2.new(boxX - 5, boxY + (boxH - fillH)); entry.HealthBar.Size = Vector2.new(2, fillH); entry.HealthBar.Color = Color3.fromRGB(math.floor(255 * (1 - hpPct) + 0.5), math.floor(255 * hpPct + 0.5), 40); entry.HealthBar.Transparency = 1
                    else entry.HealthBg.Visible = false; entry.HealthBar.Visible = false end
                    if e.HealthText then entry.HealthText.Visible = true; entry.HealthText.Text = tostring(math.floor(t.Humanoid.Health + 0.5)); entry.HealthText.Position = Vector2.new(boxX - 28, boxY + (boxH * (1 - hpPct)) - 5); entry.HealthText.Color = Color3.fromRGB(235, 235, 240); entry.HealthText.Transparency = 1 else entry.HealthText.Visible = false end
                    if e.Distance then entry.Distance.Visible = true; entry.Distance.Text = string.format("[%dm]", math.floor(dist + 0.5)); entry.Distance.Position = Vector2.new(rootScr.X, boxY + boxH + 2); entry.Distance.Color = Color3.fromRGB(215, 215, 225); entry.Distance.Transparency = 1 else entry.Distance.Visible = false end
                    if e.Tracers then
                        local origin = Vector2.new(vp.X * 0.5, vp.Y)
                        if e.TracerOrigin == "Center" then origin = Vector2.new(vp.X * 0.5, vp.Y * 0.5) elseif e.TracerOrigin == "Mouse" then origin = UserInputService:GetMouseLocation() end
                        entry.Tracer.Visible = true; entry.Tracer.From = origin; entry.Tracer.To = Vector2.new(rootScr.X, boxY + boxH); entry.Tracer.Color = e.TracerColor; entry.Tracer.Transparency = 0.8
                    else entry.Tracer.Visible = false end
                    if t.Head and (e.HeadDot or e.LookDir) then
                        local headScr, headVis = Camera:WorldToViewportPoint(t.Head.Position)
                        if headVis and headScr.Z > 0 then
                            if e.HeadDot then entry.HeadDot.Visible = true; entry.HeadDot.Position = Vector2.new(headScr.X, headScr.Y); entry.HeadDot.Color = col; entry.HeadDot.Transparency = 0.95 else entry.HeadDot.Visible = false end
                            if e.LookDir then
                                local lookWorld = t.Head.Position + t.Head.CFrame.LookVector * 4.5
                                local lookScr = Camera:WorldToViewportPoint(lookWorld)
                                if lookScr.Z > 0 then entry.LookLine.Visible = true; entry.LookLine.From = Vector2.new(headScr.X, headScr.Y); entry.LookLine.To = Vector2.new(lookScr.X, lookScr.Y); entry.LookLine.Transparency = 0.9 else entry.LookLine.Visible = false end
                            else entry.LookLine.Visible = false end
                        else entry.HeadDot.Visible = false; entry.LookLine.Visible = false end
                    else entry.HeadDot.Visible = false; entry.LookLine.Visible = false end
                    if e.Skeleton then
                        local isR15 = model:FindFirstChild("UpperTorso") ~= nil; local joints = isR15 and R15Joints or R6Joints
                        for i = 1, #entry.Skeleton do
                            local line = entry.Skeleton[i]; local pair = joints[i]
                            if pair then
                                local p1 = model:FindFirstChild(pair[1]); local p2 = model:FindFirstChild(pair[2])
                                if p1 and p2 and p1:IsA("BasePart") and p2:IsA("BasePart") then
                                    local s1 = Camera:WorldToViewportPoint(p1.Position); local s2 = Camera:WorldToViewportPoint(p2.Position)
                                    if s1.Z > 0 and s2.Z > 0 then line.Visible = true; line.From = Vector2.new(s1.X, s1.Y); line.To = Vector2.new(s2.X, s2.Y); line.Color = e.SkeletonColor; line.Transparency = 0.85 else line.Visible = false end
                                else line.Visible = false end
                            else line.Visible = false end
                        end
                    else for _, line in ipairs(entry.Skeleton) do line.Visible = false end end
                else HideEntry(entry) end
            end
        end
        local toDestroy = {}
        for model, entry in pairs(ESPEngine.Entries) do
            if not model.Parent then table.insert(toDestroy, model)
            elseif not activeModels[model] then HideEntry(entry); if ESPEngine.Highlights[model] then ESPEngine.Highlights[model].Enabled = false end end
        end
        for _, model in ipairs(toDestroy) do DestroyEntry(model) end
    end
end

--// Bootstrap & Unload
Tracker.Init()
local unloadBtn = UIBuilder.Build()
AimbotEngine.Init()
ConfigMgr.TryAutoLoad()

Bind(Workspace:GetPropertyChangedSignal("CurrentCamera"), function() Camera = Workspace.CurrentCamera end)

Bind(RunService.RenderStepped, function(dt)
    if Runtime.Unloaded then return end
    Camera = Workspace.CurrentCamera
    if not Camera then return end
    for _, fn in ipairs(Runtime.RenderTasks) do pcall(fn, dt) end
    AimbotEngine.Step(dt)
    ESPEngine.Step()
end)

local function UnloadAll()
    if Runtime.Unloaded then return end
    Runtime.Unloaded = true
    for _, conn in ipairs(Runtime.Connections) do pcall(function() conn:Disconnect() end) end
    ESPEngine.CleanupAll()
    if AimbotEngine.FOVCircle then pcall(function() AimbotEngine.FOVCircle:Remove() end) end
    if Runtime.ScreenGui then pcall(function() Runtime.ScreenGui:Destroy() end) end
end

unloadBtn.MouseButton1Click:Connect(UnloadAll)
if Runtime.Notify then Runtime.Notify("Red parth loaded (" .. Config.UI.MenuKey.Name .. " to toggle)") end