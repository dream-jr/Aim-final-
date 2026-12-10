--[[
	RedPath v1.0 — universal Roblox panel (Luau, executor)

	Run: paste into your executor and execute while in a game,
	or save in the executor's workspace folder and run:
		loadstring(readfile("RedPath.lua"))()

	No build-dependent offsets are used anywhere in this script.
	Tool stats are discovered at runtime by name (attributes, Number/IntValues,
	ModuleScript tables). The Tool tab lists exactly what was found.

	Executor functions are feature-detected: gethui, syn.protect_gui, getgc,
	readfile/writefile/isfile/isfolder/makefolder/delfile. A missing one only
	disables its own feature.

	Hide/show panel: RightShift (or the round R button on touch devices).
]]

local env = (getgenv and getgenv()) or _G
if env.RedPath and env.RedPath.Unload then pcall(env.RedPath.Unload) end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UIS = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local MarketplaceService = game:GetService("MarketplaceService")
local CoreGui = game:GetService("CoreGui")
local LP = Players.LocalPlayer

local VERSION = "1.0"
local FOLDER = "RedPath"
local FONTS = { "GothamBlack", "Michroma", "FredokaOne", "Bangers", "Oswald", "Code", "Arcade", "SciFi" }
local ACCENTS = {
	{ n = "Crimson", c = Color3.fromRGB(235, 35, 65) },
	{ n = "Ember",   c = Color3.fromRGB(255, 90, 40) },
	{ n = "Rose",    c = Color3.fromRGB(235, 50, 150) },
	{ n = "Blood",   c = Color3.fromRGB(190, 15, 30) },
}
local WHITE = Color3.new(1, 1, 1)

------------------------------------------------------------------ state
local function defaults()
	return {
		god = false,
		autoSave = true,
		tool = { enabled = false, recoil = 0, reload = 0.25, fireRate = 2, ammo = 999, ammoLock = false, deep = false },
		ui = { font = "GothamBlack", titleFont = "Michroma", titleAnim = true, particles = true, accent = 1 },
	}
end
local S = defaults()

local function merge(dst, src)
	if type(src) ~= "table" then return end
	for k, v in pairs(dst) do
		local s = src[k]
		if type(v) == "table" then merge(v, s)
		elseif s ~= nil and type(s) == type(v) then dst[k] = s end
	end
end

local conns = {}
local function bind(c) conns[#conns + 1] = c return c end

------------------------------------------------------------------ config (per game)
local fsOK = type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function"
if fsOK and type(isfolder) == "function" and type(makefolder) == "function" then
	pcall(function() if not isfolder(FOLDER) then makefolder(FOLDER) end end)
end
local gameKey = (game.GameId ~= 0) and game.GameId or game.PlaceId
local cfgPath = ("%s/%d.json"):format(FOLDER, gameKey)

local gameName = "Unknown game"
do
	local ok, info = pcall(MarketplaceService.GetProductInfo, MarketplaceService, game.PlaceId)
	if ok and type(info) == "table" and info.Name then gameName = info.Name end
end

local function readSaved()
	if not fsOK then return nil end
	local ok, raw = pcall(function() if isfile(cfgPath) then return readfile(cfgPath) end end)
	if not ok or not raw then return nil end
	local ok2, data = pcall(HttpService.JSONDecode, HttpService, raw)
	if ok2 and type(data) == "table" and data.version == 1 and type(data.settings) == "table" then return data end
	return nil
end

local function writeSaved()
	if not fsOK then return false end
	local payload = { version = 1, placeId = game.PlaceId, gameId = game.GameId, gameName = gameName, saved = os.time(), settings = S }
	return (pcall(function() writefile(cfgPath, HttpService:JSONEncode(payload)) end))
end

local holdSave = false -- true while the "saved config found" banner is waiting for an answer
local saveToken = 0
local function touch()
	if not S.autoSave or holdSave then return end
	saveToken += 1
	local my = saveToken
	task.delay(1, function() if my == saveToken then writeSaved() end end)
end

------------------------------------------------------------------ god mode (client-side)
local function hum()
	local c = LP.Character
	return c and c:FindFirstChildOfClass("Humanoid")
end

local godConn
local function bindGod()
	if godConn then godConn:Disconnect() godConn = nil end
	local h = hum()
	if not h then return end
	godConn = h.HealthChanged:Connect(function(hp)
		if S.god and hp > 0 and hp < h.MaxHealth then h.Health = h.MaxHealth end
	end)
end

------------------------------------------------------------------ tool stat engine
local CAT = {
	reload   = { "reload" },
	recoil   = { "recoil", "kick" },
	fireRate = { "firerate", "fire_rate", "rpm", "firedelay", "fire_delay", "shootdelay", "shoot_delay", "shotdelay", "cooldown", "attackspeed" },
	ammo     = { "ammo", "clip", "magazine", "magsize", "bullets" },
}
local ORDER = { "reload", "recoil", "fireRate", "ammo" }

local function classify(name)
	local l = name:lower()
	for _, cat in ipairs(ORDER) do
		for _, k in ipairs(CAT[cat]) do
			if l:find(k, 1, true) then return cat end
		end
	end
	return nil
end

local fields, currentTool = {}, nil
local toolInfoUpdate = function() end
local MAX_FIELDS = 150

local function addField(label, name, getf, setf, isInt)
	if #fields >= MAX_FIELDS then return end
	local cat = classify(name)
	if not cat then return end
	local v = getf()
	if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return end
	local l = name:lower()
	local inv = (cat == "fireRate" and (l:find("delay", 1, true) or l:find("cooldown", 1, true)))
		or (cat == "reload" and (l:find("speed", 1, true) or l:find("rate", 1, true)))
	fields[#fields + 1] = { label = label, cat = cat, orig = v, inv = inv and true or false, int = isInt or false, set = setf }
end

local function walk(t, label, depth, seen)
	if depth > 3 or seen[t] or #fields >= MAX_FIELDS then return end
	seen[t] = true
	pcall(function()
		for k, v in pairs(t) do
			if type(k) == "string" then
				if type(v) == "number" then
					addField(label .. "." .. k, k, function() return rawget(t, k) end, function(x) rawset(t, k, x) end)
				elseif type(v) == "table" then
					walk(v, label .. "." .. k, depth + 1, seen)
				end
			end
		end
	end)
end

local function restore()
	for _, f in ipairs(fields) do pcall(f.set, f.orig) end
end

local function scanTool(tool)
	fields = {}
	local seen = {}
	seen[S] = true seen[S.tool] = true seen[S.ui] = true -- never touch our own settings tables
	local function inspect(o)
		for n, v in pairs(o:GetAttributes()) do
			if type(v) == "number" then
				addField(o.Name .. "@" .. n, n, function() return o:GetAttribute(n) end, function(x) o:SetAttribute(n, x) end)
			end
		end
		if o:IsA("NumberValue") then
			addField(o.Name, o.Name, function() return o.Value end, function(x) o.Value = x end)
		elseif o:IsA("IntValue") then
			addField(o.Name, o.Name, function() return o.Value end, function(x) o.Value = x end, true)
		elseif o:IsA("ModuleScript") then
			local ok, m = pcall(require, o)
			if ok and type(m) == "table" then walk(m, o.Name, 0, seen) end
		end
	end
	inspect(tool)
	for _, d in ipairs(tool:GetDescendants()) do inspect(d) end

	-- optional game-wide scan: tables holding at least two recognizable stat keys
	if S.tool.deep and type(getgc) == "function" then
		local ok, list = pcall(getgc, true)
		if ok and type(list) == "table" then
			local n = 0
			for _, t in ipairs(list) do
				if type(t) == "table" and not seen[t] then
					local hits = 0
					pcall(function()
						for k, v in pairs(t) do
							if type(k) == "string" and type(v) == "number" and classify(k) then hits += 1 end
						end
					end)
					if hits >= 2 then
						walk(t, "gc#" .. n, 2, seen)
						n += 1
						if n >= 40 then break end
					end
				end
			end
		end
	end
end

local function applyTool(onlyAmmo)
	local T = S.tool
	for _, f in ipairs(fields) do
		local nv
		if f.cat == "ammo" then
			nv = T.ammo
		elseif not onlyAmmo then
			if f.cat == "recoil" then nv = f.orig * T.recoil
			elseif f.cat == "reload" then nv = f.inv and f.orig / math.max(T.reload, 0.01) or f.orig * T.reload
			elseif f.cat == "fireRate" then nv = f.inv and f.orig / math.max(T.fireRate, 0.01) or f.orig * T.fireRate end
		end
		if nv then
			if f.int then nv = math.floor(nv + 0.5) end
			pcall(f.set, nv)
		end
	end
end

local function refreshTool(force)
	local c = LP.Character
	local t = c and c:FindFirstChildOfClass("Tool")
	if t == currentTool and not force then return end
	restore()
	fields = {}
	currentTool = t
	if t then
		scanTool(t)
		if S.tool.enabled then applyTool(false) end
	end
	toolInfoUpdate()
end

local charConns = {}
local function onChar(c)
	for _, cn in ipairs(charConns) do cn:Disconnect() end
	table.clear(charConns)
	restore()
	fields, currentTool = {}, nil
	bindGod()
	charConns[#charConns + 1] = c.ChildAdded:Connect(function(ch) if ch:IsA("Tool") then task.defer(refreshTool) end end)
	charConns[#charConns + 1] = c.ChildRemoved:Connect(function(ch) if ch:IsA("Tool") then task.defer(refreshTool) end end)
	refreshTool(true)
end

------------------------------------------------------------------ ui helpers
local function new(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props or {}) do o[k] = v end
	if parent then o.Parent = parent end
	return o
end
local function corner(o, r) return new("UICorner", { CornerRadius = UDim.new(0, r or 8) }, o) end
local function ACC() return ACCENTS[S.ui.accent].c end
local function fontOf(n)
	local ok, f = pcall(function() return Enum.Font[n] end)
	return (ok and f) or Enum.Font.GothamBold
end

local accents, texts, refreshers = {}, {}, {}
local function acc(o, prop) accents[#accents + 1] = { o, prop } o[prop] = ACC() return o end
local function txt(o) texts[#texts + 1] = o o.Font = fontOf(S.ui.font) return o end
local function recolor()
	for _, a in ipairs(accents) do pcall(function() a[1][a[2]] = ACC() end) end
	for _, f in ipairs(refreshers) do pcall(f) end
end
local function applyFonts()
	for _, o in ipairs(texts) do o.Font = fontOf(S.ui.font) end
end

local function guiParent()
	if type(gethui) == "function" then
		local ok, r = pcall(gethui)
		if ok and r then return r end
	end
	if pcall(function() return CoreGui.Name end) then return CoreGui end
	return LP:WaitForChild("PlayerGui")
end

local gui = new("ScreenGui", { Name = "RedPath", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = true, DisplayOrder = 999 })
if syn and syn.protect_gui then pcall(syn.protect_gui, gui) end
gui.Parent = guiParent()

------------------------------------------------------------------ window
local root = new("Frame", { Size = UDim2.fromOffset(540, 380), Position = UDim2.fromScale(0.5, 0.5), AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1 }, gui)
local scale = new("UIScale", { Scale = 1 }, root)

-- glow: layered translucent frames behind the window (no asset ids needed)
local glowLayers = {}
for i = 1, 4 do
	local g = new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, i * 14, 1, i * 14), BackgroundTransparency = 0.88 + i * 0.02, BorderSizePixel = 0, ZIndex = 0 }, root)
	corner(g, 14 + i * 7)
	acc(g, "BackgroundColor3")
	glowLayers[i] = g
end

local main = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = WHITE, BorderSizePixel = 0, ClipsDescendants = true, ZIndex = 1 }, root)
corner(main, 14)
local stroke = new("UIStroke", { Thickness = 1.5, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, main)
acc(stroke, "Color")
local grad = new("UIGradient", {
	Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(16, 10, 20)),
		ColorSequenceKeypoint.new(0.5, Color3.fromRGB(38, 12, 26)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(14, 10, 18)),
	}),
	Rotation = 45,
}, main)

-- floating particles
local bg = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ClipsDescendants = true, ZIndex = 1 }, main)
local parts = {}
for i = 1, 26 do
	local sz = math.random(4, 11)
	local p = new("Frame", { Size = UDim2.fromOffset(sz, sz), BackgroundTransparency = 0.6 + math.random() * 0.3, BorderSizePixel = 0 }, bg)
	corner(p, 99)
	acc(p, "BackgroundColor3")
	parts[i] = { o = p, x = math.random(), y = math.random(), sp = 0.03 + math.random() * 0.06, fr = 0.5 + math.random(), ph = math.random() * 6.28 }
end

-- header
local header = new("Frame", { Size = UDim2.new(1, 0, 0, 52), BackgroundTransparency = 1, Active = true, ZIndex = 3 }, main)
local titleBox = new("Frame", { Position = UDim2.fromOffset(16, 2), Size = UDim2.fromOffset(200, 34), BackgroundTransparency = 1 }, header)
new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, SortOrder = Enum.SortOrder.LayoutOrder }, titleBox)
local TITLE = "RedPath"
local letters = {}
for i = 1, #TITLE do
	local h = new("Frame", { Size = UDim2.fromOffset(24, 34), BackgroundTransparency = 1, LayoutOrder = i }, titleBox)
	letters[i] = new("TextLabel", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = TITLE:sub(i, i), TextSize = 24, Font = fontOf(S.ui.titleFont), TextColor3 = ACC() }, h)
end
new("TextLabel", { Position = UDim2.fromOffset(18, 36), Size = UDim2.new(1, -120, 0, 14), BackgroundTransparency = 1, Text = "universal  •  v" .. VERSION .. "  •  " .. gameName, TextSize = 11, Font = Enum.Font.Gotham, TextColor3 = Color3.fromRGB(160, 150, 165), TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd }, header)

local function headerBtn(text, x)
	local b = new("TextButton", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, x, 0, 12), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = Color3.fromRGB(40, 28, 44), BorderSizePixel = 0, Text = text, TextSize = 16, Font = Enum.Font.GothamBold, TextColor3 = WHITE }, header)
	corner(b, 8)
	return b
end
local hideBtn = headerBtn("–", -48)
local closeBtn = headerBtn("×", -14)

-- dragging
local dragging, dragStart, startPos
header.InputBegan:Connect(function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
		dragging, dragStart, startPos = true, i.Position, root.Position
		i.Changed:Connect(function() if i.UserInputState == Enum.UserInputState.End then dragging = false end end)
	end
end)
bind(UIS.InputChanged:Connect(function(i)
	if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		local d = i.Position - dragStart
		root.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
	end
end))

-- sidebar + pages
local side = new("Frame", { Position = UDim2.fromOffset(0, 52), Size = UDim2.new(0, 118, 1, -52), BackgroundTransparency = 1, ZIndex = 3 }, main)
local indicator = new("Frame", { Position = UDim2.fromOffset(6, 18), Size = UDim2.fromOffset(3, 24), BorderSizePixel = 0 }, side)
corner(indicator, 3) acc(indicator, "BackgroundColor3")
local content = new("Frame", { Position = UDim2.fromOffset(126, 60), Size = UDim2.new(1, -134, 1, -68), BackgroundTransparency = 1, ZIndex = 3 }, main)

local pages, tabBtns = {}, {}
local function makePage(name)
	local p = new("ScrollingFrame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.new(), Visible = false }, content)
	acc(p, "ScrollBarImageColor3")
	new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, p)
	pages[name] = p
	return p
end
local function selectTab(name)
	for n, p in pairs(pages) do p.Visible = (n == name) end
	for n, b in pairs(tabBtns) do b.TextColor3 = (n == name) and WHITE or Color3.fromRGB(160, 150, 165) end
	local b = tabBtns[name]
	if b then TweenService:Create(indicator, TweenInfo.new(0.25, Enum.EasingStyle.Quint), { Position = UDim2.fromOffset(6, b.Position.Y.Offset + 6) }):Play() end
end
local tabNames = { "Main", "Tool", "Config", "Style" }
for i, n in ipairs(tabNames) do
	local b = txt(new("TextButton", { Position = UDim2.fromOffset(14, 12 + (i - 1) * 42), Size = UDim2.new(1, -22, 0, 36), BackgroundTransparency = 1, Text = n, TextSize = 15, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(160, 150, 165) }, side))
	tabBtns[n] = b
	b.MouseButton1Click:Connect(function() selectTab(n) end)
	makePage(n)
end

-- widgets
local function row(page, h)
	local r = new("Frame", { Size = UDim2.new(1, -8, 0, h or 38), BackgroundColor3 = Color3.fromRGB(26, 18, 30), BackgroundTransparency = 0.15, BorderSizePixel = 0 }, page)
	corner(r, 8)
	return r
end

local function addToggle(page, label, get, set)
	local r = row(page)
	txt(new("TextLabel", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -70, 1, 0), Text = label, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(235, 230, 238), TextSize = 14 }, r))
	local track = new("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(42, 22), BackgroundColor3 = Color3.fromRGB(50, 40, 55), BorderSizePixel = 0 }, r)
	corner(track, 99)
	local knob = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 3, 0.5, 0), Size = UDim2.fromOffset(16, 16), BackgroundColor3 = WHITE, BorderSizePixel = 0 }, track)
	corner(knob, 99)
	local btn = new("TextButton", { BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), Text = "" }, r)
	local function paint(instant)
		local on = get()
		local ti = TweenInfo.new(instant and 0 or 0.18, Enum.EasingStyle.Quad)
		TweenService:Create(knob, ti, { Position = UDim2.new(0, on and 23 or 3, 0.5, 0) }):Play()
		TweenService:Create(track, ti, { BackgroundColor3 = on and ACC() or Color3.fromRGB(50, 40, 55) }):Play()
	end
	btn.MouseButton1Click:Connect(function() set(not get()) paint(false) end)
	refreshers[#refreshers + 1] = function() paint(true) end
	paint(true)
end

local function addSlider(page, label, min, max, dec, get, set)
	local r = row(page, 54)
	txt(new("TextLabel", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 4), Size = UDim2.new(1, -90, 0, 22), Text = label, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = Color3.fromRGB(235, 230, 238), TextSize = 14 }, r))
	local val = txt(new("TextLabel", { AnchorPoint = Vector2.new(1, 0), BackgroundTransparency = 1, Position = UDim2.new(1, -12, 0, 4), Size = UDim2.fromOffset(70, 22), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = Color3.fromRGB(235, 230, 238), TextSize = 14, Text = "" }, r))
	local bar = new("Frame", { Position = UDim2.new(0, 12, 0, 36), Size = UDim2.new(1, -24, 0, 6), BackgroundColor3 = Color3.fromRGB(50, 40, 55), BorderSizePixel = 0 }, r)
	corner(bar, 99)
	local fill = new("Frame", { Size = UDim2.fromScale(0, 1), BorderSizePixel = 0 }, bar)
	corner(fill, 99) acc(fill, "BackgroundColor3")
	local hit = new("TextButton", { Text = "", BackgroundTransparency = 1, Position = UDim2.new(0, 12, 0, 26), Size = UDim2.new(1, -24, 0, 26) }, r)
	local function fmt(v) return dec == 0 and tostring(math.floor(v + 0.5)) or string.format("%." .. dec .. "f", v) end
	local function paint()
		local v = get()
		fill.Size = UDim2.fromScale(math.clamp((v - min) / (max - min), 0, 1), 1)
		val.Text = fmt(v)
	end
	local sliding = false
	local function upd(x)
		local p = math.clamp((x - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
		local m = 10 ^ dec
		set(math.floor((min + (max - min) * p) * m + 0.5) / m)
		paint()
	end
	hit.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then sliding = true upd(i.Position.X) end
	end)
	bind(UIS.InputChanged:Connect(function(i)
		if sliding and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then upd(i.Position.X) end
	end))
	bind(UIS.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then sliding = false end
	end))
	refreshers[#refreshers + 1] = paint
	paint()
end

local function addButton(page, label, cb)
	local b = txt(new("TextButton", { Size = UDim2.new(1, -8, 0, 34), BackgroundTransparency = 0.55, BorderSizePixel = 0, Text = label, TextColor3 = WHITE, TextSize = 14 }, page))
	corner(b, 8) acc(b, "BackgroundColor3")
	b.MouseButton1Click:Connect(cb)
	return b
end

local function addCycle(page, label, list, get, set)
	local b
	b = addButton(page, "", function()
		local idx = table.find(list, get()) or 0
		set(list[idx % #list + 1])
		b.Text = label .. ": " .. tostring(get())
	end)
	b.Text = label .. ": " .. tostring(get())
	refreshers[#refreshers + 1] = function() b.Text = label .. ": " .. tostring(get()) end
end

local function addNote(page, text)
	return txt(new("TextLabel", { Size = UDim2.new(1, -8, 0, 20), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, Text = text, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextColor3 = Color3.fromRGB(170, 160, 175), TextSize = 12 }, page))
end

-- toast
local toastLbl = txt(new("TextLabel", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -10), Size = UDim2.fromOffset(300, 26), BackgroundColor3 = Color3.fromRGB(30, 18, 34), BackgroundTransparency = 1, TextTransparency = 1, TextColor3 = WHITE, TextSize = 13, Text = "", ZIndex = 11 }, main))
corner(toastLbl, 8)
local toastId = 0
local function toast(msg)
	toastId += 1
	local my = toastId
	toastLbl.Text = msg
	TweenService:Create(toastLbl, TweenInfo.new(0.2), { BackgroundTransparency = 0.1, TextTransparency = 0 }):Play()
	task.delay(2.2, function()
		if my == toastId then TweenService:Create(toastLbl, TweenInfo.new(0.4), { BackgroundTransparency = 1, TextTransparency = 1 }):Play() end
	end)
end

------------------------------------------------------------------ settings load
local cfgNote
local function cfgInfo()
	if not cfgNote then return end
	local d = readSaved()
	cfgNote.Text = ("Game: %s\nFile: %s\nSaved config: %s"):format(gameName, fsOK and cfgPath or "(executor has no file functions)", d and os.date("%Y-%m-%d %H:%M", d.saved or 0) or "none")
end

local function loadSettings(data)
	merge(S, data.settings)
	S.ui.accent = math.clamp(math.floor(S.ui.accent), 1, #ACCENTS)
	for _, l in ipairs(letters) do l.Font = fontOf(S.ui.titleFont) end
	applyFonts()
	bg.Visible = S.ui.particles
	bindGod()
	if S.tool.enabled then applyTool(false) else restore() end
	recolor()
end

------------------------------------------------------------------ pages
-- Main
local pMain = pages.Main
addToggle(pMain, "God mode (health lock)", function() return S.god end, function(v) S.god = v bindGod() touch() end)
addNote(pMain, "God mode keeps your Humanoid at full health on this client. Roblox health is server-owned, so it only holds in games whose damage is client-trusted or replicated from the client.")
addNote(pMain, "RightShift hides or shows the panel. On touch devices use the round R button.")

-- Tool
local pTool = pages.Tool
local function toolChanged() if S.tool.enabled then applyTool(false) end touch() end
addToggle(pTool, "Enable tool mods", function() return S.tool.enabled end, function(v)
	S.tool.enabled = v
	if v then applyTool(false) else restore() end
	touch()
end)
addSlider(pTool, "Recoil multiplier", 0, 1, 2, function() return S.tool.recoil end, function(v) S.tool.recoil = v toolChanged() end)
addSlider(pTool, "Reload time multiplier", 0.05, 1, 2, function() return S.tool.reload end, function(v) S.tool.reload = v toolChanged() end)
addSlider(pTool, "Fire rate multiplier", 1, 10, 1, function() return S.tool.fireRate end, function(v) S.tool.fireRate = v toolChanged() end)
addSlider(pTool, "Ammo value", 0, 9999, 0, function() return S.tool.ammo end, function(v) S.tool.ammo = v toolChanged() end)
addToggle(pTool, "Ammo lock (keep refilling)", function() return S.tool.ammoLock end, function(v) S.tool.ammoLock = v touch() end)
addToggle(pTool, "Deep scan (game-wide gc tables)", function() return S.tool.deep end, function(v) S.tool.deep = v refreshTool(true) touch() end)
addButton(pTool, "Rescan equipped tool", function() refreshTool(true) toast("Rescanned") end)
local toolNote = addNote(pTool, "")
toolInfoUpdate = function()
	local lines = {}
	lines[1] = currentTool and ("Equipped: " .. currentTool.Name .. " — " .. #fields .. " editable stats") or "No tool equipped. Equip one and it scans automatically."
	for i = 1, math.min(#fields, 12) do
		local f = fields[i]
		lines[#lines + 1] = ("%s · %s = %s"):format(f.cat, f.label, tostring(f.orig))
	end
	if #fields > 12 then lines[#lines + 1] = "… +" .. (#fields - 12) .. " more" end
	toolNote.Text = table.concat(lines, "\n")
end

-- Config
local pCfg = pages.Config
cfgNote = addNote(pCfg, "")
addButton(pCfg, "Save config now", function() toast(writeSaved() and "Config saved" or "Save failed (no file access?)") cfgInfo() end)
addButton(pCfg, "Load saved config", function()
	local d = readSaved()
	if d then loadSettings(d) toast("Config loaded") else toast("No saved config for this game") end
end)
addButton(pCfg, "Delete saved config", function()
	if fsOK and type(delfile) == "function" then
		pcall(function() if isfile(cfgPath) then delfile(cfgPath) end end)
		toast("Config deleted")
	else
		toast("delfile not supported")
	end
	cfgInfo()
end)
addToggle(pCfg, "Auto-save changes", function() return S.autoSave end, function(v) S.autoSave = v if v then touch() end end)

-- Style
local pStyle = pages.Style
local accentNames = {}
for _, a in ipairs(ACCENTS) do accentNames[#accentNames + 1] = a.n end
addCycle(pStyle, "Accent", accentNames, function() return ACCENTS[S.ui.accent].n end, function(n)
	for i, a in ipairs(ACCENTS) do if a.n == n then S.ui.accent = i end end
	recolor() touch()
end)
addCycle(pStyle, "UI font", FONTS, function() return S.ui.font end, function(n) S.ui.font = n applyFonts() touch() end)
addCycle(pStyle, "Title font", FONTS, function() return S.ui.titleFont end, function(n)
	S.ui.titleFont = n
	for _, l in ipairs(letters) do l.Font = fontOf(n) end
	touch()
end)
addToggle(pStyle, "Animated title", function() return S.ui.titleAnim end, function(v) S.ui.titleAnim = v touch() end)
addToggle(pStyle, "Floating particles", function() return S.ui.particles end, function(v) S.ui.particles = v bg.Visible = v touch() end)

------------------------------------------------------------------ saved-config banner
local function showBanner(saved)
	holdSave = true
	local b = new("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, 70), Size = UDim2.new(1, -24, 0, 60), BackgroundColor3 = Color3.fromRGB(32, 20, 36), BorderSizePixel = 0, ZIndex = 10 }, main)
	corner(b, 10)
	acc(new("UIStroke", { Thickness = 1.2 }, b), "Color")
	txt(new("TextLabel", { BackgroundTransparency = 1, Position = UDim2.fromOffset(12, 4), Size = UDim2.new(1, -190, 1, -8), Text = ("Saved config found for %s (%s)"):format(gameName, os.date("%Y-%m-%d %H:%M", saved.saved or 0)), TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = WHITE, TextSize = 13 }, b))
	local function close()
		holdSave = false
		TweenService:Create(b, TweenInfo.new(0.3, Enum.EasingStyle.Quint), { Position = UDim2.new(0.5, 0, 1, 70) }):Play()
		task.delay(0.35, function() b:Destroy() end)
	end
	local function small(text, x, cb)
		local btn = txt(new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, x, 0.5, 0), Size = UDim2.fromOffset(72, 30), BackgroundTransparency = 0.45, BorderSizePixel = 0, Text = text, TextColor3 = WHITE, TextSize = 13 }, b))
		corner(btn, 8) acc(btn, "BackgroundColor3")
		btn.MouseButton1Click:Connect(cb)
	end
	small("Load", -86, function() loadSettings(saved) close() toast("Config loaded") end)
	small("Dismiss", -10, close)
	TweenService:Create(b, TweenInfo.new(0.45, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Position = UDim2.new(0.5, 0, 1, -12) }):Play()
end

------------------------------------------------------------------ visibility + floating button
local float = new("TextButton", { Size = UDim2.fromOffset(42, 42), Position = UDim2.new(0, 14, 0.5, -21), Text = "R", TextSize = 20, Font = Enum.Font.GothamBlack, TextColor3 = WHITE, BorderSizePixel = 0, Visible = false }, gui)
corner(float, 99) acc(float, "BackgroundColor3")

local function setVisible(v)
	root.Visible = v
	float.Visible = not v
	if v then
		scale.Scale = 0.85
		TweenService:Create(scale, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
	end
end
float.MouseButton1Click:Connect(function() setVisible(true) end)
hideBtn.MouseButton1Click:Connect(function() setVisible(false) end)
bind(UIS.InputBegan:Connect(function(i, gp)
	if gp then return end
	if i.KeyCode == Enum.KeyCode.RightShift then setVisible(not root.Visible) end
end))

------------------------------------------------------------------ animation + logic loops
local t0 = os.clock()
local wasAnim = true
bind(RunService.RenderStepped:Connect(function(dt)
	if not root.Visible then return end
	local t = os.clock() - t0
	for i, g in ipairs(glowLayers) do
		g.BackgroundTransparency = math.clamp(0.86 + i * 0.02 + 0.03 * math.sin(t * 2 + i), 0, 1)
	end
	stroke.Transparency = 0.1 + 0.25 * (math.sin(t * 3) * 0.5 + 0.5)
	grad.Rotation = (t * 20) % 360

	if S.ui.titleAnim then
		wasAnim = true
		for i, l in ipairs(letters) do
			local k = (math.sin(t * 2.5 - i * 0.6) + 1) / 2
			l.TextColor3 = ACC():Lerp(WHITE, k * 0.85)
			l.Position = UDim2.new(0.5, 0, 0.5, math.sin(t * 3 - i * 0.7) * 2.5)
		end
	elseif wasAnim then
		wasAnim = false
		for _, l in ipairs(letters) do
			l.TextColor3 = ACC()
			l.Position = UDim2.fromScale(0.5, 0.5)
		end
	end

	if S.ui.particles then
		for _, p in ipairs(parts) do
			p.y -= p.sp * dt
			if p.y < -0.05 then p.y = 1.05 p.x = math.random() end
			p.o.Position = UDim2.fromScale(p.x + math.sin(t * p.fr + p.ph) * 0.015, p.y)
		end
	end
end))

local lockClock = 0
bind(RunService.Heartbeat:Connect(function(dt)
	lockClock += dt
	if lockClock < 0.15 then return end
	lockClock = 0
	if S.god then
		local h = hum()
		if h and h.Health > 0 and h.Health < h.MaxHealth then h.Health = h.MaxHealth end
	end
	if S.tool.enabled and S.tool.ammoLock and #fields > 0 then applyTool(true) end
end))

------------------------------------------------------------------ unload
local function unload()
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	for _, c in ipairs(charConns) do pcall(function() c:Disconnect() end) end
	if godConn then pcall(function() godConn:Disconnect() end) end
	restore()
	gui:Destroy()
	env.RedPath = nil
end
closeBtn.MouseButton1Click:Connect(unload)
env.RedPath = { Unload = unload, Version = VERSION }

------------------------------------------------------------------ startup
selectTab("Main")
cfgInfo()
if LP.Character then onChar(LP.Character) end
bind(LP.CharacterAdded:Connect(onChar))
setVisible(true)

local saved = readSaved()
if saved then
	showBanner(saved)
else
	toast(fsOK and "New game — no saved config yet" or "No file access — config saving disabled")
end
