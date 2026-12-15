--[[
  Jiion npc zen  -  Roblox executor panel for NPC hunting (touch-first)
  NPC + player aimbot, NPC + player ESP, radar, movement + world tools, per-game config library,
  built on the Jiion mobile script.
  Uses only public Roblox Luau API plus common executor extras, each feature-checked:
    Drawing library  -> ESP boxes / text / tracers / skeleton / arrows / FOV circle / nearest-NPC readout
    Camera CFrame    -> aim (touch-first: on-screen AIM button, no keyboard or mouse needed)
    gethui           -> GUI parent (falls back to CoreGui, then PlayerGui)
    writefile etc.   -> config slots
  NPC = any Model with a Humanoid that is not a player character. No game offsets are used anywhere.
]]

local Players          = game:GetService("Players")
local RunService       = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService     = game:GetService("TweenService")
local HttpService      = game:GetService("HttpService")
local Workspace        = game:GetService("Workspace")

local env = (type(getgenv) == "function" and getgenv()) or _G
if type(env.JiionNpcZenUnload) == "function" then pcall(env.JiionNpcZenUnload) end -- re-execute = clean reload

local lp = Players.LocalPlayer
if not lp then
    repeat task.wait() until Players.LocalPlayer
    lp = Players.LocalPlayer
end
local camera = Workspace.CurrentCamera

------------------------------------------------------------------------------------------------
-- Capabilities (executor dependent, never assumed)
------------------------------------------------------------------------------------------------
local CAP = {
    drawing = (type(Drawing) == "table" and type(Drawing.new) == "function"),
    files   = (type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function"),
    gethui  = (type(gethui) == "function"),
    setclip = (type(setclipboard) == "function"),
    getclip = (type(getclipboard) == "function"),
    delfile = (type(delfile) == "function"),
}
local TOUCH = UserInputService.TouchEnabled
local notify -- assigned in the UI section (the NPC proximity alert uses it)

------------------------------------------------------------------------------------------------
-- Janitor: everything created is released on unload
------------------------------------------------------------------------------------------------
local Janitor = { items = {} }
function Janitor.add(item)
    Janitor.items[#Janitor.items + 1] = item
    return item
end
function Janitor.clean()
    for i = #Janitor.items, 1, -1 do
        local it = Janitor.items[i]
        Janitor.items[i] = nil
        local t = typeof(it)
        if t == "RBXScriptConnection" then
            pcall(function() it:Disconnect() end)
        elseif t == "Instance" then
            pcall(function() it:Destroy() end)
        elseif t == "function" then
            pcall(it)
        end
    end
end

local warned = {}
local function guard(tag, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            local key = tag .. tostring(err)
            if not warned[key] then
                warned[key] = true
                warn("[Jiion npc zen] " .. tag .. ": " .. tostring(err))
            end
        end
    end
end

------------------------------------------------------------------------------------------------
-- Pure helpers
------------------------------------------------------------------------------------------------
local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi end
    return x
end

-- strength 1..100 -> per-frame lerp alpha, frame-rate independent (100 = instant)
local function smoothAlpha(strength, dt)
    local s = clamp(strength / 100, 0.01, 1)
    if s >= 1 then return 1 end
    return 1 - (1 - s) ^ (clamp(dt, 0, 0.1) * 60)
end

-- rotate a camera CFrame toward a world point; alpha = fraction of the remaining angle,
-- maxDegPerSec caps the speed (0 = no cap), deadDeg = stay still when already this close
local function stepToward(cf, pos, alpha, maxDegPerSec, deadDeg, dt)
    local dir = pos - cf.Position
    if dir.Magnitude < 1e-3 then return cf end
    local ang = math.acos(clamp(cf.LookVector:Dot(dir.Unit), -1, 1))
    if ang < 1e-5 or math.deg(ang) <= deadDeg then return cf end
    local step = ang * alpha
    if maxDegPerSec > 0 then
        step = math.min(step, math.rad(maxDegPerSec) * clamp(dt, 0, 0.1))
    end
    return cf:Lerp(CFrame.lookAt(cf.Position, pos), clamp(step / ang, 0, 1))
end

local function cloneTable(t)
    local c = {}
    for k, v in pairs(t) do c[k] = (type(v) == "table") and cloneTable(v) or v end
    return c
end

-- camera-relative move vector, length <= 1. forward / strafe come from the joystick (forward > 0 = ahead),
-- up from the UP/DOWN buttons. followPitch = forward motion follows the full camera look vector, not just its flat part.
local function moveVector(forward, strafe, camCF, up, followPitch)
    local look = camCF.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    if flat.Magnitude < 1e-3 then flat = Vector3.new(0, 0, -1) else flat = flat.Unit end
    local right = flat:Cross(Vector3.yAxis)
    local v = (followPitch and look or flat) * forward + right * strafe + Vector3.yAxis * up
    if v.Magnitude > 1 then v = v.Unit end
    return v
end

-- Humanoid.JumpHeight that matches a JumpPower-style number (h = v^2 / 2g)
local function jumpHeightFromPower(power, gravity)
    return power * power / (2 * math.max(gravity, 1))
end

local function roundTo(v, step)
    if step <= 0 then return v end
    return math.floor(v / step + 0.5) * step
end

local function healthColor(frac)
    return Color3.fromRGB(239, 68, 68):Lerp(Color3.fromRGB(34, 197, 94), clamp(frac, 0, 1))
end

local PALETTE = {
    Violet  = Color3.fromRGB(139, 92, 246),
    Cyan    = Color3.fromRGB(34, 211, 238),
    Rose    = Color3.fromRGB(244, 63, 94),
    Emerald = Color3.fromRGB(16, 185, 129),
    Amber   = Color3.fromRGB(245, 158, 11),
    Blue    = Color3.fromRGB(59, 130, 246),
    Orange  = Color3.fromRGB(249, 115, 22),
    Pink    = Color3.fromRGB(236, 72, 153),
    White   = Color3.fromRGB(245, 245, 250),
    Crimson = Color3.fromRGB(220, 38, 38),
    Lime    = Color3.fromRGB(132, 204, 22),
    Aqua    = Color3.fromRGB(20, 184, 166),
    Lavender = Color3.fromRGB(196, 181, 253),
    Gold    = Color3.fromRGB(250, 204, 21),
    Custom  = Color3.fromRGB(255, 120, 200), -- driven by the Custom accent sliders (accent dropdown only)
}
local PALETTE_ORDER = { "Violet", "Cyan", "Rose", "Emerald", "Amber", "Blue", "Orange", "Pink", "White", "Crimson", "Lime", "Aqua", "Lavender", "Gold" }
local ACCENT_ORDER = { "Violet", "Cyan", "Rose", "Emerald", "Amber", "Blue", "Orange", "Pink", "White", "Crimson", "Lime", "Aqua", "Lavender", "Gold", "Custom" }
local function pal(name) return PALETTE[name] or PALETTE.White end

------------------------------------------------------------------------------------------------
-- Settings (single source of truth, serialisable)
------------------------------------------------------------------------------------------------
local F = {
    -- npc targets / radar
    tgtNPCs = true, tgtPlayers = false, npcOnlyNames = "", npcIgnoreNames = "", npcMinMaxHp = 0, npcMaxMaxHp = 0,
    npcBossEnabled = true, npcBossHealth = 500, npcMaxTracked = 40,
    npcHud = true, npcAlert = false, npcAlertDist = 60,
    -- aimbot
    aimEnabled = false, aimMode = "Hold", aimNeedTool = false,
    aimHitbox = "Head > Torso", aimPriority = "Closest to Origin", aimBossFirst = false,
    aimTeamCheck = true, aimWallCheck = true, aimIgnoreFF = true, aimIgnoreFriends = false,
    aimSticky = true, aimMaxDist = 1000,
    aimBtnShow = true, aimBtnSize = 72,
    aimStrength = 35, aimMaxTurn = 0, aimDeadzone = 0,
    aimPredict = false, aimPredictMode = "Fixed time", aimPredictTime = 0.1, aimBulletSpeed = 300, aimDropComp = false,
    trigEnabled = false, trigOnlyAiming = true, trigRadius = 25, trigDelay = 0.15,
    fovShow = true, fovOrigin = "Screen Center", fovOffX = 0, fovOffY = 0, fovRadius = 150, fovFilled = false, fovColor = "Violet", aimSnapline = false,
    -- esp
    espEnabled = true, espTeamCheck = true, espMaxDist = 2000, espTextSize = 13, espTeamColors = false,
    espBox = true, espBoxStyle = "Corners", espBoxFill = false, espBoxWidth = 0.6, npcBoxMode = "Bounding box",
    espName = true, espDist = true, espHealthBar = true, espHealthText = false, espTool = false,
    espBossTag = true, espNearestHi = true,
    espTracer = false, espTracerOrigin = "Bottom", espSkeleton = false, espHeadDot = false,
    espArrows = false, espArrowRadius = 200, espVisCheck = false,
    espChams = false, espChamsWalls = true, espChamsFill = 0.6,
    colEnemy = "Rose", colAlly = "Emerald", colVisible = "Amber", colBoss = "Orange", colNearest = "Cyan",
    -- movement
    noclip = false,
    flyEnabled = false, flySpeed = 60, flyPitch = true, flyButtons = true,
    speedEnabled = false, speedMode = "WalkSpeed", speedValue = 32, speedBoost = 16,
    jumpEnabled = false, jumpPower = 75, infJump = false,
    gravEnabled = false, gravValue = 60,
    softLimits = false,
    -- world
    camFovEnabled = false, camFov = 90, zoomEnabled = false, zoomValue = 400,
    fullbright = false, antiAfk = false,
    -- npc types: per-kind switches; a kind with no explicit entry follows the matching *Default flag
    typeEsp = {}, typeAim = {}, typeEspDefault = true, typeAimDefault = true,
    typeScope = "ESP + AIM", typePickRadius = 120, typeButtons = true,
    -- players: spectate + teleport (plFavs is a map of "userId" -> true)
    specSort = "Distance", tpSort = "Distance", plAutoNext = true, plFreeze = false, plHud = true, plFavs = {},
    tpMode = "Behind", tpDist = 5, tpHeight = 8, tpFace = true, tpSafe = true, tpGlide = false, tpGlideSpeed = 120,
    tpButtons = false,
    keySpecNext = { kind = "None", name = "None" }, keySpecPrev = { kind = "None", name = "None" },
    keySpecStop = { kind = "None", name = "None" }, keyTpSel = { kind = "None", name = "None" },
    keyTpBack = { kind = "None", name = "None" },
    -- saved spots
    spSort = "Saved order",
    keySpotSave = { kind = "None", name = "None" }, keySpotNext = { kind = "None", name = "None" }, keySpotPrev = { kind = "None", name = "None" },
    -- avatar copy (what to copy, keep after respawn, prefer the saved website avatar over what they wear now)
    avClothes = true, avAccessories = true, avBody = true, avFace = true, avAnims = false, avKeep = false, avWeb = false, avMethod = "Auto",
    -- animated background
    bgStyle = "Off", bgColor = "Auto", bgDensity = 40, bgSpeed = 1, bgAlpha = 0.8, bgLayer = "Behind", bgGradient = "Off",
    -- touch controls
    quickBar = true, panicBtn = false, uiMoveButtons = false, btnPos = {},
    -- ui
    uiKey = { kind = "Key", name = "RightShift" }, uiButton = true, uiAccent = "Violet",
    uiTheme = "Nexus", uiScale = 1, uiTransp = 0, uiCustomR = 255, uiCustomG = 120, uiCustomB = 200,
    bgImageId = "",
    -- config (session flags, never written into a slot)
    cfgSlot = "Default", cfgAutoLoad = false,
    -- config library (session flags: game label, new-config name, list filter, auto-load for this game)
    cfgName = "", cfgGame = "", cfgOnlyHere = false, cfgAutoHere = false,
    -- Aura / Trail tabs
    vxScale = 1, vxRate = 1, vxHue = 0, vxRainbow = false, vxPulse = false, vxInterval = 4, vxStack = false, vxReapply = true, vxPreviewSec = 8,
    vxTrailPlace = "Body", vxTrailLife = 1, vxTrailWidth = 1, vxTrailSpread = 0.9, vxTrailHue = 0,
    vxAuras = "", vxTrail = 0, vxFavs = "", vxSearch = "", vxFavOnly = false,
    -- Sky tab (edit SKY_DEFS near "Sky tab" below to add your own skies)
    skyIndex = 0, atmoOn = false, atmoDensity = 0.3, atmoOffset = 0, atmoGlare = 0, atmoHaze = 0,
    atmoColor = "White", atmoDecay = "Blue",
}

-- Players get their own copies of the aim / ESP settings (p-prefixed keys). Pl.of(ent) returns a view that reads
-- the player copy for player entities and plain F for NPCs, so one code path serves both kinds.
-- Deliberately one local: the main chunk sits close to Lua's 200-local limit.
local Pl = {}
Pl.defaults = {
    -- aimbot (players)
    pAimEnabled = false, pAimHitbox = "Head > Torso", pAimPriority = "Closest to Origin", pAimAxis = "Both", pAimMinHp = 0,
    pAimTeamCheck = true, pAimWallCheck = true, pAimIgnoreFF = true, pAimIgnoreFriends = false, pAimSticky = true,
    pAimMaxDist = 1000, pAimStrength = 35, pAimMaxTurn = 0, pAimDeadzone = 0,
    pAimPredict = false, pAimPredictMode = "Fixed time", pAimPredictTime = 0.1, pAimBulletSpeed = 300, pAimDropComp = false,
    pAimSnapline = false, pLockMarker = true,
    -- FOV circle (players)
    pFovShow = true, pFovOnlyAiming = false, pFovRadius = 150, pFovThick = 1.5, pFovSides = 64, pFovFilled = false,
    pFovFillAlpha = 0.15, pFovColor = "Cyan", pFovLockColor = "Rose", pFovRainbow = false,
    -- ESP (players)
    pEspEnabled = true, pEspMaxDist = 2000, pEspTextSize = 13, pEspColorMode = "Enemy / Ally",
    pEspBox = true, pBoxMode = "Rig", pEspBoxStyle = "Corners", pEspBoxFill = false, pBoxFillAlpha = 0.2,
    pBoxThick = 1, pEspBoxWidth = 0.6, pBox3DWidth = 3, pBox3DDepth = 2,
    pEspName = true, pNameMode = "Username", pEspDist = true, pEspHealthBar = true, pHpBarSide = "Left",
    pEspHealthText = false, pEspTool = false, pEspFriendTag = false,
    pEspTracer = false, pEspTracerOrigin = "Bottom", pTracerTarget = "Feet", pTracerThick = 1,
    pEspSkeleton = false, pSkelThick = 1, pEspHeadDot = false, pHeadDotScale = 0.07, pHeadDotFilled = false,
    pEspLookRay = false, pLookLen = 8,
    pEspArrows = false, pEspArrowRadius = 200, pEspVisCheck = false,
    pEspChams = false, pEspChamsWalls = true, pEspChamsFill = 0.6,
    -- radar (players)
    pRadar = false, pRadarSize = 70, pRadarRange = 150, pRadarCorner = "Top right", pRadarRotate = true,
    colLock = "Gold", colFriend = "Aqua",
    -- Graphic tab (post-processing presets, ported from the Are Visuals script)
    gfxOn = false, gfxPreset = "RTX", gfxIntensity = 0.8, gfxReflections = true, gfxSoftShadows = true, gfxDoF = false, gfxMotionBlur = false,
    -- Weather Moods tab
    wxOn = false, wxMood = "Clear", wxColor = "White",
    -- Screen tab
    scAspectOn = false, scAspectRatio = 0.65, scWatermarkOn = false, scWmNick = true, scWmFps = true, scWmTime = true,
    -- team detection + how teammates are drawn (the Hide / Minimal / Full mode replaces the old hide-teammates switch)
    pTeamAttr = "", pTeamMode = "Hide", pTeamMaxDist = 800, pTeamBoxStyle = "Box", pTeamFill = true, pTeamColorMode = "Ally color",
    pTeamTag = "[ALLY]", pTeamMarker = true, pTeamRing = true, pTeamRingRadius = 2.5, pTeamTracer = false, pTeamChams = "Off",
    -- bring NPCs to me
    bringMode = "Nearest N", bringCount = 3, bringRange = 200, bringDist = 8, bringHeight = 0, bringSpread = true,
    bringFace = true, bringHold = false, bringRate = 10, bringZeroVel = true, bringOwner = true, bringBossOnly = false,
}
for k, v in pairs(Pl.defaults) do F[k] = v end
-- original key -> player key. Pl.of(ent) reads through this; keys not listed fall back to F.
Pl.MAP = {
    aimHitbox = "pAimHitbox", aimPriority = "pAimPriority", aimTeamCheck = "pAimTeamCheck", aimWallCheck = "pAimWallCheck",
    aimIgnoreFF = "pAimIgnoreFF", aimIgnoreFriends = "pAimIgnoreFriends", aimSticky = "pAimSticky", aimMaxDist = "pAimMaxDist",
    aimStrength = "pAimStrength", aimMaxTurn = "pAimMaxTurn", aimDeadzone = "pAimDeadzone", aimPredict = "pAimPredict",
    aimPredictMode = "pAimPredictMode", aimPredictTime = "pAimPredictTime", aimBulletSpeed = "pAimBulletSpeed",
    aimDropComp = "pAimDropComp", aimSnapline = "pAimSnapline", aimAxis = "pAimAxis", fovRadius = "pFovRadius", fovColor = "pFovColor",
    espEnabled = "pEspEnabled", espMaxDist = "pEspMaxDist", espTextSize = "pEspTextSize",
    npcBoxMode = "pBoxMode", espBox = "pEspBox", espBoxStyle = "pEspBoxStyle", espBoxFill = "pEspBoxFill", espBoxWidth = "pEspBoxWidth",
    espName = "pEspName", espDist = "pEspDist", espHealthBar = "pEspHealthBar", espHealthText = "pEspHealthText", espTool = "pEspTool",
    espTracer = "pEspTracer", espTracerOrigin = "pEspTracerOrigin", espSkeleton = "pEspSkeleton", espHeadDot = "pEspHeadDot",
    espArrows = "pEspArrows", espArrowRadius = "pEspArrowRadius", espVisCheck = "pEspVisCheck",
    espChams = "pEspChams", espChamsWalls = "pEspChamsWalls", espChamsFill = "pEspChamsFill",
}
Pl.pf = setmetatable({}, { __index = function(_, k)
    local pk = Pl.MAP[k]
    if pk ~= nil then return F[pk] end
    return F[k]
end })
Pl.of = function(ent)
    if ent and ent.player then return Pl.pf end
    return F
end

local Setters = {}
local DEFAULTS = cloneTable(F)

local function bindMatches(b, input)
    if type(b) ~= "table" or b.kind == "None" then return false end
    if b.kind == "Key" then
        return input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name == b.name
    elseif b.kind == "Mouse" then
        return input.UserInputType.Name == b.name
    end
    return false
end

------------------------------------------------------------------------------------------------
-- Entities (players, optionally NPCs)
------------------------------------------------------------------------------------------------
local entities = {}
local lockEnt, lockPart = nil, nil

local R15_PAIRS = {
    { "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" },
    { "UpperTorso", "LeftUpperArm" }, { "LeftUpperArm", "LeftLowerArm" }, { "LeftLowerArm", "LeftHand" },
    { "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" },
    { "LowerTorso", "LeftUpperLeg" }, { "LeftUpperLeg", "LeftLowerLeg" }, { "LeftLowerLeg", "LeftFoot" },
    { "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" },
}
local R6_PAIRS = {
    { "Head", "Torso" }, { "Torso", "Left Arm" }, { "Torso", "Right Arm" },
    { "Torso", "Left Leg" }, { "Torso", "Right Leg" },
}

local gui -- ScreenGui, assigned in the UI section (highlights live under it)
local vpRef -- reference Frame for aimOrigin()'s screen-center calc, assigned alongside gui

local function newDrawing(class, props)
    local ok, d = pcall(Drawing.new, class)
    if not ok or not d then return nil end
    pcall(function() d.ZIndex = 3 end) -- ESP layer; FOV circles + radar backdrop use 1, markers 4-6, so nothing covers an ESP box
    for k, v in pairs(props or {}) do pcall(function() d[k] = v end) end
    d.Visible = false
    return d
end

local function makeDraw()
    local d = { all = {}, body = {}, corners = {}, skel = {} }
    local function reg(o, isBody)
        if o then
            d.all[#d.all + 1] = o
            if isBody ~= false then d.body[#d.body + 1] = o end
        end
        return o
    end
    local black = Color3.new(0, 0, 0)
    d.boxFill    = reg(newDrawing("Square", { Filled = true, Transparency = 0.18, Thickness = 1 }))
    d.boxOutline = reg(newDrawing("Square", { Filled = false, Thickness = 3, Color = black }))
    d.box        = reg(newDrawing("Square", { Filled = false, Thickness = 1 }))
    for i = 1, 8 do d.corners[i] = reg(newDrawing("Line", { Thickness = 1.5 })) end
    d.hpBg       = reg(newDrawing("Square", { Filled = true, Color = black, Transparency = 0.6 }))
    d.hpFill     = reg(newDrawing("Square", { Filled = true }))
    d.hpText     = reg(newDrawing("Text", { Center = true, Outline = true }))
    d.name       = reg(newDrawing("Text", { Center = true, Outline = true }))
    d.dist       = reg(newDrawing("Text", { Center = true, Outline = true }))
    d.tool       = reg(newDrawing("Text", { Center = true, Outline = true }))
    d.tracer     = reg(newDrawing("Line", { Thickness = 1 }))
    d.dot        = reg(newDrawing("Circle", { Filled = false, Thickness = 1, NumSides = 16 }))
    for i = 1, 14 do d.skel[i] = reg(newDrawing("Line", { Thickness = 1 })) end
    d.arrow      = reg(newDrawing("Triangle", { Filled = true, Thickness = 1 }), false)
    return d
end

local function removeEntity(model)
    local ent = entities[model]
    if not ent then return end
    entities[model] = nil
    if ent.draw then
        for _, o in ipairs(ent.draw.all) do
            pcall(function()
                if o.Remove then o:Remove() else o:Destroy() end
            end)
        end
    end
    if ent.hl then pcall(function() ent.hl:Destroy() end) end
    if lockEnt == ent then lockEnt, lockPart = nil, nil end
end

------------------------------------------------------------------------------------------------
-- NPC types: every NPC is filed under a kind (its model name without trailing numbers) and each kind
-- has its own ESP and AIM switch. A kind with no explicit entry follows the matching *Default flag.
------------------------------------------------------------------------------------------------
local Types = { map = {}, list = {}, max = 80 } -- one table keeps the main chunk under the 200-local limit
Types.onAdd = function(_rec) end -- the UI section replaces these two
Types.refreshRows = function() end

local function typeEnabled(map, default, key)
    local v = map[key]
    if v == nil then return default end
    return v
end

do
-- "Zombie2" / "Zombie_12" / "Zombie (3)" / "Zombie #4" -> "Zombie"; all-digit or empty names -> "Unnamed"
Types.keyOf = function(name)
    local k = string.gsub(name, "[%d%s_%-%.#%(%)%[%]]+$", "")
    k = string.match(k, "^%s*(.-)%s*$")
    if k == "" then return "Unnamed" end
    return k
end

local function typeLess(a, b)
    if a.lkey ~= b.lkey then return a.lkey < b.lkey end
    return a.key < b.key
end

Types.sort = function()
    table.sort(Types.list, typeLess)
    for i, rec in ipairs(Types.list) do
        if rec.row then rec.row.LayoutOrder = i end
    end
end

-- kinds beyond Types.max are filed under "Other" (guards against GUID-named NPCs)
Types.register = function(key)
    local rec = Types.map[key]
    if rec then return rec.key end
    if #Types.list >= Types.max then
        key = "Other"
        rec = Types.map[key]
        if rec then return key end
    end
    rec = { key = key, lkey = string.lower(key), count = 0 }
    Types.map[key] = rec
    Types.list[#Types.list + 1] = rec
    pcall(Types.onAdd, rec)
    Types.sort()
    return key
end

-- config load: only string keys with boolean values, bounded
local function loadFlagMap(flag, v)
    local out, n = {}, 0
    for k, val in pairs(v) do
        if type(k) == "string" and type(val) == "boolean" then
            n = n + 1
            if n > 256 then break end
            out[k] = val
        end
    end
    F[flag] = out
    Types.refreshRows()
end
Setters.typeEsp = function(v) if type(v) == "table" then loadFlagMap("typeEsp", v) end end
Setters.typeAim = function(v) if type(v) == "table" then loadFlagMap("typeAim", v) end end
end

------------------------------------------------------------------------------------------------
-- Players tools (spectate + teleport): state and pure string helpers here, the rest in the UI section
------------------------------------------------------------------------------------------------
local Social = { target = nil, sel = nil, hist = {}, rosters = {}, views = {}, keys = {}, gone = setmetatable({}, { __mode = "k" }) }
Social.refreshAll = function() end -- replaced in the UI section

-- BEGIN social pure helpers
-- lowercase, trim, drop one leading "@"
Social.norm = function(s)
    s = string.lower(tostring(s or ""))
    s = string.match(s, "^%s*(.-)%s*$")
    if string.sub(s, 1, 1) == "@" then s = string.match(string.sub(s, 2), "^%s*(.-)$") end
    return s
end

-- rank one player against a normalised query: 0 exact, 1 starts with, 2 contains (user name or display name),
-- 3 user id contains; nil = no match; a blank query matches everyone (4)
Social.score = function(q, lname, ldisp, userId)
    if q == "" then return 4 end
    local best
    for i = 1, 2 do
        local field = (i == 1) and lname or ldisp
        local s
        if field == q then
            s = 0
        else
            local at = string.find(field, q, 1, true)
            if at == 1 then s = 1 elseif at then s = 2 end
        end
        if s and (best == nil or s < best) then best = s end
    end
    if best == nil and string.find(tostring(userId), q, 1, true) then best = 3 end
    return best
end

-- roster order: favourites first, then best search match, then the chosen sort, then user id (stable)
Social.less = function(a, b, mode)
    if a.fav ~= b.fav then return a.fav end
    if a.rank ~= b.rank then return a.rank < b.rank end
    if mode == "Distance" then
        if a.dist ~= b.dist then return a.dist < b.dist end
    else
        local ka = (mode == "Username A-Z") and a.lname or a.ldisp
        local kb = (mode == "Username A-Z") and b.lname or b.ldisp
        if ka ~= kb then return ka < kb end
    end
    if a.lname ~= b.lname then return a.lname < b.lname end
    return a.userId < b.userId
end

Social.fmtDist = function(d)
    if d == nil or d ~= d or d == math.huge then return "--" end
    return string.format("%.0f studs", d)
end

-- "Display (@user)", or just the user name when both are the same
Social.line = function(name, display)
    if display == "" or display == name then return name end
    return display .. " (@" .. name .. ")"
end
-- END social pure helpers

-- favourites come from a config file: only digit-string keys with true values, bounded
Setters.plFavs = function(v)
    if type(v) ~= "table" then return end
    local out, n = {}, 0
    for k, val in pairs(v) do
        if type(k) == "string" and string.match(k, "^%d+$") and val == true then
            n = n + 1
            if n > 500 then break end
            out[k] = true
        end
    end
    F.plFavs = out
    Social.refreshAll()
end

local addEntity
do
local function firstBasePart(model)
    for _, c in ipairs(model:GetChildren()) do
        if c:IsA("BasePart") then return c end
    end
    return nil
end

addEntity = function(model, player)
    if entities[model] or model == lp.Character then return end
    local hum = model:FindFirstChildOfClass("Humanoid")
    local root = model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart
        or model:FindFirstChild("Torso") or model:FindFirstChild("UpperTorso") or firstBasePart(model)
    if not (hum and root and root:IsA("BasePart")) then return end
    local head = model:FindFirstChild("Head")
    if not (head and head:IsA("BasePart")) then head = root end -- headless / custom NPC rigs aim at the root
    local r15 = model:FindFirstChild("UpperTorso") ~= nil
    local feet = {}
    for _, n in ipairs(r15 and { "LeftFoot", "RightFoot" } or { "Left Leg", "Right Leg" }) do
        local p = model:FindFirstChild(n)
        if p then feet[#feet + 1] = p end
    end
    local dn = hum.DisplayName
    entities[model] = {
        model = model, player = player, hum = hum, root = root, head = head,
        typeKey = (not player) and Types.register(Types.keyOf(model.Name)) or nil,
        r15 = r15, feet = feet, pp = {}, vis = false, visT = 0, shown = false,
        label = (dn ~= "" and dn) or model.Name,
        lname = string.lower(model.Name .. " " .. dn),
        rank = math.huge, dist = math.huge, alerted = false, parts = nil, partsT = 0,
    }
end
end

-- Team detection. Order: the custom attribute name you typed, then Roblox Teams, then a TeamColor without a Team object,
-- then common attribute names on the player or the character. A player with no detectable team counts as an enemy.
Pl.TEAM_ATTRS = { "Team", "team", "TeamName", "TeamId", "TeamID", "Side", "Faction" }
Pl.teamCache = setmetatable({}, { __mode = "k" })
Pl.teamRaw = function(p)
    local custom = F.pTeamAttr
    if type(custom) == "string" and custom ~= "" then
        local v = p:GetAttribute(custom)
        if v == nil and p.Character then v = p.Character:GetAttribute(custom) end
        if v ~= nil then return "attr:" .. tostring(v), tostring(v) end
    end
    if p.Team then return p.Team, p.Team.Name end
    if not p.Neutral then return "color:" .. tostring(p.TeamColor), tostring(p.TeamColor) end
    for _, k in ipairs(Pl.TEAM_ATTRS) do
        local v = p:GetAttribute(k)
        if v == nil and p.Character then v = p.Character:GetAttribute(k) end
        if v ~= nil and tostring(v) ~= "" then return "attr:" .. tostring(v), tostring(v) end
    end
    return nil, nil
end
-- cached for a quarter second: isEnemy runs several times per entity per frame
Pl.teamOf = function(p)
    local now = os.clock()
    local c = Pl.teamCache[p]
    if c and now - c.t < 0.25 and c.a == F.pTeamAttr then return c.id, c.name end
    local id, name = Pl.teamRaw(p)
    Pl.teamCache[p] = { t = now, id = id, name = name, a = F.pTeamAttr }
    return id, name
end
Pl.teamText = function(p)
    local _, name = Pl.teamOf(p)
    return name or "none"
end

local function isEnemy(ent)
    local p = ent.player
    if not p then return true end
    local mine = Pl.teamOf(lp)
    local theirs = Pl.teamOf(p)
    if mine == nil or theirs == nil then return true end
    return mine ~= theirs
end

local function hookPlayer(plr)
    if plr == lp then return end
    local function onChar(char)
        task.spawn(function()
            local hum = char:WaitForChild("Humanoid", 8)
            local root = char:WaitForChild("HumanoidRootPart", 8)
            local head = char:WaitForChild("Head", 8)
            if hum and root and head and char.Parent then addEntity(char, plr) end
        end)
    end
    Janitor.add(plr.CharacterAdded:Connect(onChar))
    Janitor.add(plr.CharacterRemoving:Connect(function(char) removeEntity(char) end))
    if plr.Character then onChar(plr.Character) end
end

local function considerHumanoid(hum)
    local model = hum.Parent
    if not model or not model:IsA("Model") then return end
    if Players:GetPlayerFromCharacter(model) then return end
    task.spawn(function()
        local t0 = os.clock()
        while model.Parent and os.clock() - t0 < 5 do -- NPC rigs load in at different times
            if model:FindFirstChild("HumanoidRootPart") or model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart") then break end
            task.wait(0.25)
        end
        if model.Parent then addEntity(model, nil) end
    end)
end

local scanWorkspace
do
local scanning = false
scanWorkspace = function()
    if scanning then return end
    scanning = true
    task.spawn(function()
        local n = 0
        for _, d in ipairs(Workspace:GetDescendants()) do
            if d:IsA("Humanoid") then considerHumanoid(d) end
            n = n + 1
            if n % 1500 == 0 then task.wait() end
        end
        scanning = false
    end)
end
end

-- NPC filters: name lists, max-health window, boss threshold
local isBoss, entityKindAllowed
do
local csvCache = {}
local function csv(text)
    local c = csvCache[text]
    if c then return c end
    c = {}
    for tok in string.gmatch(string.lower(text), "[^,]+") do
        tok = string.match(tok, "^%s*(.-)%s*$")
        if #tok > 0 then c[#c + 1] = tok end
    end
    csvCache[text] = c
    return c
end
local function anyMatch(list, lname)
    for _, t in ipairs(list) do
        if string.find(lname, t, 1, true) then return true end
    end
    return false
end

isBoss = function(ent)
    return F.npcBossEnabled and ent.player == nil and ent.hum.MaxHealth >= F.npcBossHealth
end

entityKindAllowed = function(ent)
    if ent.player then return F.tgtPlayers end
    if not F.tgtNPCs then return false end
    local only = csv(F.npcOnlyNames)
    if #only > 0 and not anyMatch(only, ent.lname) then return false end
    local ignore = csv(F.npcIgnoreNames)
    if #ignore > 0 and anyMatch(ignore, ent.lname) then return false end
    local mh = ent.hum.MaxHealth
    if F.npcMinMaxHp > 0 and mh < F.npcMinMaxHp then return false end
    if F.npcMaxMaxHp > 0 and mh > F.npcMaxMaxHp then return false end
    return true
end

end

local Stats = { count = 0, bosses = 0, nearest = nil }

------------------------------------------------------------------------------------------------
-- Visibility / aim helpers
------------------------------------------------------------------------------------------------
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true
local rayT = 0
local function refreshRay(now)
    if now - rayT > 0.25 then
        rayT = now
        rayParams.FilterDescendantsInstances = { lp.Character, camera }
    end
end

local function isVisible(pos, model)
    local origin = camera.CFrame.Position
    local res = Workspace:Raycast(origin, pos - origin, rayParams)
    return res == nil or res.Instance:IsDescendantOf(model)
end

local function aimOrigin()
    local ref = vpRef and vpRef.AbsoluteSize
    -- bug (fixed): this used to be just ref / 2, which only lands on the real screen centre when
    -- the reference frame's top-left sits at (0, 0). Didn't fully fix your drift though -- since
    -- other scripts show the same off-center circle on your phone, this isn't something a script
    -- can see or compute: Delta's Drawing canvas just doesn't line up with camera.ViewportSize /
    -- GuiObject space on this device (a fixed pixel skew, probably from a notch / rounded-corner
    -- safe area or a display-scale mismatch), so no amount of smarter math here will detect it.
    -- fovOffX/fovOffY now always nudge the result, Screen Center included, so you can dial the
    -- fixed skew out once and leave it -- it should be the same few pixels in every game.
    local c = (ref and ref.X > 0 and ref.Y > 0) and (vpRef.AbsolutePosition + ref / 2) or (camera.ViewportSize / 2)
    return c + Vector2.new(F.fovOffX, F.fovOffY)
end

-- friend lookups yield, so each runs once per player in the background and is cached
local friendCache = {}
local function isFriend(p)
    local cached = friendCache[p.UserId]
    if cached ~= nil then return cached end
    friendCache[p.UserId] = false
    task.spawn(function()
        local ok, res = pcall(lp.IsFriendsWith, lp, p.UserId)
        if ok then friendCache[p.UserId] = (res == true) end
    end)
    return false
end

-- anyKind = true skips the per-kind aimbot switch (auto-fire may run with the aimbot itself switched off)
local function aimValid(ent, anyKind)
    if not (ent.hum and ent.hum.Parent and ent.root and ent.root.Parent and ent.head and ent.head.Parent) then return false end
    if ent.hum.Health <= 0 then return false end
    if not entityKindAllowed(ent) then return false end
    if not anyKind then
        if ent.player then
            if not F.pAimEnabled then return false end
        elseif not F.aimEnabled then
            return false
        end
    end
    local f = Pl.of(ent)
    if ent.typeKey and not typeEnabled(F.typeAim, F.typeAimDefault, ent.typeKey) then return false end
    if f.aimTeamCheck and not isEnemy(ent) then return false end
    if f.aimIgnoreFF and ent.model:FindFirstChildOfClass("ForceField") then return false end
    if f.aimIgnoreFriends and ent.player and isFriend(ent.player) then return false end
    if ent.player and F.pAimMinHp > 0 and ent.hum.Health < F.pAimMinHp then return false end
    return true
end

-- every visible body part (cached for a second), for the "Closest Part" hitbox on any NPC shape
local aimParts
do
local function partList(ent, now)
    if not ent.parts or now - ent.partsT > 1 then
        local list = {}
        for _, d in ipairs(ent.model:GetDescendants()) do
            if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" and d.Transparency < 0.95 then
                list[#list + 1] = d
                if #list >= 40 then break end
            end
        end
        if #list == 0 then list[1] = ent.root end
        ent.parts = list
        ent.partsT = now
    end
    return ent.parts
end

aimParts = function(ent)
    local hb = Pl.of(ent).aimHitbox
    if hb == "Head" then return { ent.head } end
    if hb == "Center" then return { ent.root } end
    local torso = ent.model:FindFirstChild("UpperTorso") or ent.model:FindFirstChild("Torso") or ent.root
    if hb == "Torso" then
        return { torso }
    elseif hb == "Head > Torso" then
        return { ent.head, torso }
    end
    return partList(ent, os.clock())
end
end

local function predictedPos(part, camPos, ent)
    local f = Pl.of(ent)
    local pos = part.Position
    if not f.aimPredict then return pos end
    local t = f.aimPredictTime
    if f.aimPredictMode == "Projectile speed" then
        t = (pos - camPos).Magnitude / math.max(f.aimBulletSpeed, 1) -- uncalibrated, see slider
    end
    pos = pos + part.AssemblyLinearVelocity * t
    if f.aimDropComp and f.aimPredictMode == "Projectile speed" then
        pos = pos + Vector3.new(0, 0.5 * Workspace.Gravity * t * t, 0) -- assumes the shot falls at workspace gravity
    end
    return pos
end

-- aim line of sight: like isVisible but sees through invisible and non-collidable parts
local aimRay = RaycastParams.new()
aimRay.FilterType = Enum.RaycastFilterType.Exclude
aimRay.IgnoreWater = true
local aimIgnore = {}
local function aimVisible(pos, model)
    local origin = camera.CFrame.Position
    local dir = pos - origin
    table.clear(aimIgnore)
    if lp.Character then aimIgnore[1] = lp.Character end
    aimIgnore[#aimIgnore + 1] = camera
    for _ = 1, 4 do
        aimRay.FilterDescendantsInstances = aimIgnore
        local res = Workspace:Raycast(origin, dir, aimRay)
        if not res then return true end
        local hit = res.Instance
        if hit:IsDescendantOf(model) then return true end
        if hit.Transparency >= 0.95 or not hit.CanCollide then
            aimIgnore[#aimIgnore + 1] = hit
        else
            return false
        end
    end
    return false
end

local aimToggled, aimHeld = false, false
local aimBtnRender -- assigned in the UI section (needs the ScreenGui)

local function aimActive()
    if not (F.aimEnabled or F.pAimEnabled) then return false end
    if UserInputService:GetFocusedTextBox() then return false end
    if F.aimNeedTool and not (lp.Character and lp.Character:FindFirstChildOfClass("Tool")) then return false end
    if F.aimMode == "Always" then return true end
    if F.aimMode == "Toggle" then return aimToggled end
    return aimHeld
end

local function pickTarget(origin, radius, anyKind)
    local camPos = camera.CFrame.Position
    local bestEnt, bestPart, bestScore
    for _, ent in pairs(entities) do
        if aimValid(ent, anyKind) then
            local f = Pl.of(ent)
            local rad = radius or f.fovRadius
            local dist = (ent.root.Position - camPos).Magnitude
            if dist <= f.aimMaxDist then
                for pi, part in ipairs(aimParts(ent)) do
                    if part.Parent then
                        local v = camera:WorldToViewportPoint(predictedPos(part, camPos, ent))
                        if v.Z > 0 then
                            local d2 = (Vector2.new(v.X, v.Y) - origin).Magnitude
                            if d2 <= rad and ((not f.aimWallCheck) or aimVisible(part.Position, ent.model)) then
                                local score
                                if f.aimPriority == "Closest Distance" then
                                    score = dist + d2 * 0.001
                                elseif f.aimPriority == "Lowest Health" then
                                    score = ent.hum.Health + d2 * 0.001
                                elseif f.aimPriority == "Highest Health" then
                                    score = -ent.hum.Health + d2 * 0.001
                                elseif f.aimPriority == "Highest Max Health" then
                                    score = -ent.hum.MaxHealth + d2 * 0.001
                                else
                                    score = d2
                                end
                                if F.aimBossFirst and isBoss(ent) then score = score - 1e7 end
                                if f.aimHitbox == "Head > Torso" then
                                    score = score + (pi - 1) * 100000 -- head wins whenever it is eligible
                                end
                                if not bestScore or score < bestScore then
                                    bestEnt, bestPart, bestScore = ent, part, score
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return bestEnt, bestPart
end

local function targetStillValid(ent, part)
    if not (ent and entities[ent.model] and part and part.Parent) then return false end
    if not aimValid(ent) then return false end
    local f = Pl.of(ent)
    local camPos = camera.CFrame.Position
    local pos = predictedPos(part, camPos, ent)
    if (pos - camPos).Magnitude > f.aimMaxDist then return false end
    if camera:WorldToViewportPoint(pos).Z <= 0 then return false end
    if f.aimWallCheck and not aimVisible(part.Position, ent.model) then return false end
    return true
end

------------------------------------------------------------------------------------------------
-- NPC type shortcuts: act on the NPC kind sitting at the crosshair (the aim / FOV origin)
------------------------------------------------------------------------------------------------
do
local pickParams = RaycastParams.new()
pickParams.FilterType = Enum.RaycastFilterType.Exclude
pickParams.IgnoreWater = true
local pickIgnore = {}
local PICK_RANGE = 3000 -- studs, length of the crosshair ray (uncalibrated)

local function npcFromInstance(inst)
    local m = inst
    while m and m ~= Workspace do
        local ent = entities[m]
        if ent then return ent end
        m = m.Parent
    end
    return nil
end

local function screenDist(part, origin)
    if not (part and part.Parent) then return math.huge end
    local v = camera:WorldToViewportPoint(part.Position)
    if v.Z <= 0 then return math.huge end
    return (Vector2.new(v.X, v.Y) - origin).Magnitude
end

-- exact crosshair ray first (skips invisible / non-collidable parts), then the nearest NPC inside the pick radius
local function npcAtCrosshair()
    if not camera then return nil end
    local origin = aimOrigin()
    local ray = camera:ViewportPointToRay(origin.X, origin.Y)
    table.clear(pickIgnore)
    if lp.Character then pickIgnore[1] = lp.Character end
    pickIgnore[#pickIgnore + 1] = camera
    for _ = 1, 6 do
        pickParams.FilterDescendantsInstances = pickIgnore
        local res = Workspace:Raycast(ray.Origin, ray.Direction * PICK_RANGE, pickParams)
        if not res then break end
        local ent = npcFromInstance(res.Instance)
        if ent then
            if not ent.player then return ent end
            break -- a real player is in the way: fall back to the radius search over NPCs
        end
        local hit = res.Instance
        if hit.Transparency >= 0.95 or not hit.CanCollide then
            pickIgnore[#pickIgnore + 1] = hit
        else
            break
        end
    end
    local best, bestD = nil, F.typePickRadius
    for _, ent in pairs(entities) do
        if not ent.player and ent.hum.Parent and ent.hum.Health > 0 then
            local d = math.min(screenDist(ent.head, origin), screenDist(ent.root, origin))
            if d <= bestD then best, bestD = ent, d end
        end
    end
    return best
end
Types.npcAtCrosshair = npcAtCrosshair

local function typeAtCrosshair()
    local ent = npcAtCrosshair()
    if ent and ent.typeKey then return ent.typeKey end
    notify("NPC type", "No NPC at the crosshair.", 2)
    return nil
end

local function typeScopeFlags()
    local s = F.typeScope
    return s ~= "AIM", s ~= "ESP" -- applies to esp, applies to aim
end

local function setOnlyKey(map, key)
    for k in pairs(map) do map[k] = (k == key) end
    for _, rec in ipairs(Types.list) do map[rec.key] = (rec.key == key) end
    map[key] = true
end

-- ONLY: this kind on, every other kind off, and kinds found later start off too (so it stays "only")
local function typesOnly(key)
    local doEsp, doAim = typeScopeFlags()
    if doEsp then setOnlyKey(F.typeEsp, key); Setters.typeEspDefault(false) end
    if doAim then setOnlyKey(F.typeAim, key); Setters.typeAimDefault(false) end
    Types.refreshRows()
    notify("NPC type", "Only " .. key .. "  (" .. F.typeScope .. ")", 2.5)
end

local function typesSkip(key)
    local doEsp, doAim = typeScopeFlags()
    if doEsp then F.typeEsp[key] = false end
    if doAim then F.typeAim[key] = false end
    Types.refreshRows()
    notify("NPC type", "Skipping " .. key .. "  (" .. F.typeScope .. ")", 2.5)
end

local function typeShortcut(action)
    local key = typeAtCrosshair()
    if key then action(key) end
end

Types.onlyAtCrosshair = function() typeShortcut(typesOnly) end
Types.skipAtCrosshair = function() typeShortcut(typesSkip) end

Types.reset = function()
    table.clear(F.typeEsp)
    table.clear(F.typeAim)
    Setters.typeEspDefault(true)
    Setters.typeAimDefault(true)
    Types.refreshRows()
    notify("NPC type", "All types on again.", 2.5)
end

-- drops list rows of kinds with nothing alive; their saved switch values stay in the config
Types.forget = function()
    local keep = {}
    for _, rec in ipairs(Types.list) do
        if rec.count > 0 then
            keep[#keep + 1] = rec
        else
            Types.map[rec.key] = nil
            if rec.row then pcall(function() rec.row:Destroy() end) end
        end
    end
    Types.list = keep
    Types.refreshRows()
end
end

-- auto-fire: activates the equipped Tool when a valid target sits inside the trigger radius
local lastFire = 0
local function triggerStep(origin, now, aiming)
    if F.trigOnlyAiming and not aiming then return end
    if now - lastFire < F.trigDelay then return end
    local char = lp.Character
    local tool = char and char:FindFirstChildOfClass("Tool")
    if not tool then return end
    if not pickTarget(origin, F.trigRadius, true) then return end
    lastFire = now
    pcall(function() tool:Activate() end)
end

local fovCircle, snapLine
if CAP.drawing then
    fovCircle = newDrawing("Circle", { Thickness = 1.5, NumSides = 64, Filled = false, Transparency = 1, ZIndex = 1 })
    snapLine = newDrawing("Line", { Thickness = 1 })
    Janitor.add(function()
        for _, o in ipairs({ fovCircle, snapLine }) do
            pcall(function() if o.Remove then o:Remove() else o:Destroy() end end)
        end
    end)
end

-- player FOV circle + lock marker (the NPC circle above stays as it was)
Pl.fovCircle, Pl.mark = nil, nil
if CAP.drawing then
    Pl.fovCircle = newDrawing("Circle", { Thickness = 1.5, NumSides = 64, Filled = false, Transparency = 1, ZIndex = 1 })
    Pl.mark = newDrawing("Circle", { Thickness = 2, NumSides = 20, Filled = false, Radius = 9, Transparency = 1, ZIndex = 6 })
    Janitor.add(function()
        for _, o in ipairs({ Pl.fovCircle or false, Pl.mark or false }) do
            if o then pcall(function() if o.Remove then o:Remove() else o:Destroy() end end) end
        end
    end)
end

Pl.fovStep = function(origin, now)
    local c, m = Pl.fovCircle, Pl.mark
    if m then m.Visible = false end
    if not c then return end
    local show = F.pAimEnabled and F.pFovShow and ((not F.pFovOnlyAiming) or aimActive())
    c.Visible = show and true or false
    if not show then return end
    c.Position = origin
    c.Radius = F.pFovRadius
    c.Thickness = F.pFovThick
    c.NumSides = F.pFovSides
    c.Filled = F.pFovFilled
    c.Transparency = F.pFovFilled and F.pFovFillAlpha or 1
    if F.pFovRainbow then
        c.Color = Color3.fromHSV((now * 0.3) % 1, 1, 1)
    elseif lockEnt and lockEnt.player then
        c.Color = pal(F.pFovLockColor)
    else
        c.Color = pal(F.pFovColor)
    end
end

Pl.lockMark = function(ent, v)
    local m = Pl.mark
    if not (m and F.pLockMarker and ent.player and v.Z > 0) then return end
    m.Position = Vector2.new(v.X, v.Y)
    m.Color = pal(F.colLock)
    m.Visible = true
end

-- axis: "Horizontal" turns left/right only (keeps the current pitch), "Vertical" turns up/down only (keeps the heading)
Pl.axisPos = function(pos, cf, axis)
    if axis ~= "Horizontal" and axis ~= "Vertical" then return pos end
    local off = pos - cf.Position
    local dist = off.Magnitude
    if dist < 1e-3 then return pos end
    local want, look = off / dist, cf.LookVector
    local dir
    if axis == "Horizontal" then
        local flat = Vector3.new(want.X, 0, want.Z)
        if flat.Magnitude < 1e-4 then return pos end
        dir = flat.Unit * math.sqrt(math.max(1 - look.Y * look.Y, 0)) + Vector3.new(0, look.Y, 0)
    else
        local flat = Vector3.new(look.X, 0, look.Z)
        if flat.Magnitude < 1e-4 then return pos end
        dir = flat.Unit * math.sqrt(math.max(1 - want.Y * want.Y, 0)) + Vector3.new(0, want.Y, 0)
    end
    return cf.Position + dir * dist
end

local function aimStep(dt)
    if not camera then return end
    local now = os.clock()
    local origin = aimOrigin()

    if fovCircle then
        fovCircle.Visible = F.aimEnabled and F.fovShow
        if fovCircle.Visible then
            fovCircle.Position = origin
            fovCircle.Radius = F.fovRadius
            fovCircle.Color = pal(F.fovColor)
            fovCircle.Filled = F.fovFilled
            fovCircle.Transparency = F.fovFilled and 0.25 or 1
        end
    end
    if snapLine then snapLine.Visible = false end
    Pl.fovStep(origin, now)

    local active = aimActive() and not Social.target -- no aim lock or auto-fire while the camera is on another player
    aimBtnRender(active)
    if F.trigEnabled and not Social.target then triggerStep(origin, now, active) end

    if not active then
        lockEnt, lockPart = nil, nil
        return
    end

    local sticky = lockEnt and Pl.of(lockEnt).aimSticky
    if not (sticky and targetStillValid(lockEnt, lockPart)) then
        lockEnt, lockPart = pickTarget(origin)
    end
    if not (lockEnt and lockPart) then return end

    local f = Pl.of(lockEnt)
    local camCF = camera.CFrame
    local pos = predictedPos(lockPart, camCF.Position, lockEnt)
    local v = camera:WorldToViewportPoint(pos)
    if snapLine and f.aimSnapline then
        snapLine.From = origin
        snapLine.To = Vector2.new(v.X, v.Y)
        snapLine.Color = pal(f.fovColor)
        snapLine.Visible = true
    end
    Pl.lockMark(lockEnt, v)

    pos = Pl.axisPos(pos, camCF, f.aimAxis)
    local alpha = smoothAlpha(f.aimStrength, dt)
    camera.CFrame = stepToward(camCF, pos, alpha, f.aimMaxTurn, f.aimDeadzone, dt)
end

------------------------------------------------------------------------------------------------
-- ESP
------------------------------------------------------------------------------------------------
local function setSq(o, x, y, w, h, color)
    if not o then return end
    o.Position = Vector2.new(x, y)
    o.Size = Vector2.new(w, h)
    if color then o.Color = color end
    o.Visible = true
end
local function setLine(o, x1, y1, x2, y2, color)
    if not o then return end
    o.From = Vector2.new(x1, y1)
    o.To = Vector2.new(x2, y2)
    if color then o.Color = color end
    o.Visible = true
end
local function setText(o, text, x, y, color, size)
    if not o then return end
    o.Text = text
    o.Position = Vector2.new(x, y)
    o.Color = color
    o.Size = size
    o.Visible = true
end
local function vis(o, v)
    if o and o.Visible ~= v then o.Visible = v end
end

local function hideEntity(ent)
    local d = ent.draw
    if d then
        for _, o in ipairs(d.all) do vis(o, false) end
    end
    if ent.hl then ent.hl.Enabled = false end
end

local function partOf(ent, name)
    local p = ent.pp[name]
    if not p or not p.Parent then
        p = ent.model:FindFirstChild(name)
        ent.pp[name] = p
    end
    return p
end

local function feetY(ent)
    local lowest
    for _, p in ipairs(ent.feet) do
        if p.Parent then
            local y = p.Position.Y - p.Size.Y * 0.5
            if not lowest or y < lowest then lowest = y end
        end
    end
    return lowest or (ent.root.Position.Y - 3) -- fallback when feet parts are missing (uncalibrated)
end

-- player-only ESP pieces -----------------------------------------------------------------------
Pl.thick = function(o, v)
    if o and o.Thickness ~= v then o.Thickness = v end
end

-- extra drawing objects, created the first time a player is drawn (NPCs never pay for them)
Pl.ext = function(d)
    local e = d.ext
    if e then return e end
    e = { box3 = {} }
    local function add(o)
        if o then
            d.all[#d.all + 1] = o
            d.body[#d.body + 1] = o
        end
        return o
    end
    for _ = 1, 12 do
        local l = add(newDrawing("Line", { Thickness = 1 }))
        if l then e.box3[#e.box3 + 1] = l end
    end
    e.look = add(newDrawing("Line", { Thickness = 1 }))
    e.markerOut = add(newDrawing("Triangle", { Filled = false, Thickness = 2, Color = Color3.new(0, 0, 0), ZIndex = 4 }))
    e.marker = add(newDrawing("Triangle", { Filled = true, ZIndex = 5 }))
    d.ext = e
    return e
end

-- ground ring under a teammate, created the first time one is drawn (16 line segments)
Pl.RING_N = 16
Pl.ringOf = function(d, e)
    if e.ring then return e.ring end
    e.ring = {}
    for _ = 1, Pl.RING_N do
        local l = newDrawing("Line", { Thickness = 1.5 })
        if l then
            d.all[#d.all + 1] = l
            d.body[#d.body + 1] = l
            e.ring[#e.ring + 1] = l
        end
    end
    return e.ring
end

Pl.drawRing = function(ent, ring, color)
    local n = #ring
    if n < 3 then return end
    local root = ent.root
    local fy = feetY(ent) + 0.1
    local r = F.pTeamRingRadius
    local pts, ok = {}, true
    for i = 1, n do
        local a = (i / n) * math.pi * 2
        local sv = camera:WorldToViewportPoint(Vector3.new(root.Position.X + math.cos(a) * r, fy, root.Position.Z + math.sin(a) * r))
        if sv.Z <= 0 then ok = false end
        pts[i] = sv
    end
    for i, l in ipairs(ring) do
        if ok then
            local a, b = pts[i], pts[i % n + 1]
            setLine(l, a.X, a.Y, b.X, b.Y, color)
        else
            vis(l, false)
        end
    end
end

-- small bobbing chevron above the name of a teammate
Pl.drawMarker = function(e, cx, my, color, now)
    local m, mo = e.marker, e.markerOut
    if not (m and mo) then return end
    local bob = math.sin(now * 3) * 2
    local y = my + bob
    mo.PointA = Vector2.new(cx, y + 8)
    mo.PointB = Vector2.new(cx - 9, y - 7)
    mo.PointC = Vector2.new(cx + 9, y - 7)
    mo.Visible = true
    m.PointA = Vector2.new(cx, y + 5)
    m.PointB = Vector2.new(cx - 6, y - 5)
    m.PointC = Vector2.new(cx + 6, y - 5)
    m.Color = color
    m.Visible = true
end

Pl.teamTag = function(ent)
    if F.pTeamTag == "Team name" then
        local _, name = Pl.teamOf(ent.player)
        return "[" .. (name or "team") .. "]"
    end
    return "[ALLY]"
end

-- corner order: ix outer, iy middle, iz inner, each -1 then 1. An edge joins two corners that differ in one axis.
Pl.EDGES = { { 1, 2 }, { 3, 4 }, { 5, 6 }, { 7, 8 }, { 1, 3 }, { 2, 4 }, { 5, 7 }, { 6, 8 }, { 1, 5 }, { 2, 6 }, { 3, 7 }, { 4, 8 } }

-- 3D box: yaw-aligned with the root, height from the feet to the top of the head; width / depth are sliders (uncalibrated)
Pl.draw3D = function(ent, e, color, thick)
    local root, head = ent.root, ent.head
    local top = head.Position.Y + head.Size.Y * 0.5
    local bot = feetY(ent)
    local hgt = top - bot
    local ok = hgt > 0.5 and #e.box3 == 12
    local pts = {}
    if ok then
        local look = root.CFrame.LookVector
        local yaw = math.atan2(-look.X, -look.Z)
        local base = CFrame.new(root.Position.X, (top + bot) * 0.5, root.Position.Z) * CFrame.Angles(0, yaw, 0)
        local hw, hd, hh = F.pBox3DWidth * 0.5, F.pBox3DDepth * 0.5, hgt * 0.5
        local n = 0
        for ix = -1, 1, 2 do
            for iy = -1, 1, 2 do
                for iz = -1, 1, 2 do
                    n = n + 1
                    local sv = camera:WorldToViewportPoint(base:PointToWorldSpace(Vector3.new(ix * hw, iy * hh, iz * hd)))
                    if sv.Z <= 0 then ok = false end
                    pts[n] = sv
                end
            end
        end
    end
    for i, l in ipairs(e.box3) do
        local pr = Pl.EDGES[i]
        if ok and pr then
            local a, b = pts[pr[1]], pts[pr[2]]
            Pl.thick(l, thick)
            setLine(l, a.X, a.Y, b.X, b.Y, color)
        else
            vis(l, false)
        end
    end
end

Pl.playerColor = function(ent, enemy, frac, now)
    if not enemy then -- teammate
        local am = F.pTeamColorMode
        if am == "Health" then return healthColor(frac) end
        if am == "Team color" and ent.player.Team then return ent.player.TeamColor.Color end
        return pal(F.colAlly)
    end
    local mode = F.pEspColorMode
    if mode == "Health" then return healthColor(frac) end
    if mode == "Rainbow" then return Color3.fromHSV((now * 0.3) % 1, 1, 1) end
    if mode == "Team color" and ent.player.Team then return ent.player.TeamColor.Color end
    return enemy and pal(F.colEnemy) or pal(F.colAlly)
end

Pl.playerName = function(ent)
    local p = ent.player
    local mode = F.pNameMode
    local nm = p.Name
    if mode == "Display name" then
        nm = p.DisplayName
    elseif mode == "Both" and p.DisplayName ~= p.Name then
        nm = p.DisplayName .. " (@" .. p.Name .. ")"
    end
    if F.pEspFriendTag and isFriend(p) then nm = nm .. " [FRIEND]" end
    return nm
end

Pl.dotColor = function(ent)
    if F.pLockMarker and lockEnt == ent then return pal(F.colLock) end
    if F.pEspFriendTag and isFriend(ent.player) then return pal(F.colFriend) end
    return isEnemy(ent) and pal(F.colEnemy) or pal(F.colAlly)
end

-- 2D radar: players around the camera, drawn in a corner. Runs after the per-entity ESP pass.
Pl.radar = { dots = {} }
Pl.radarStep = function(vp)
    if not CAP.drawing then return end
    local rd = Pl.radar
    local on = F.pRadar and F.tgtPlayers
    if on and not rd.bg then
        rd.bg = newDrawing("Circle", { Filled = true, Transparency = 0.35, Color = Color3.new(0, 0, 0), NumSides = 48, ZIndex = 1 })
        rd.ring = newDrawing("Circle", { Filled = false, Thickness = 1.5, NumSides = 48, Color = Color3.fromRGB(200, 200, 215), ZIndex = 2 })
        rd.me = newDrawing("Triangle", { Filled = true, Color = Color3.new(1, 1, 1), ZIndex = 5 })
        Janitor.add(function()
            local function rm(o)
                if o then pcall(function() if o.Remove then o:Remove() else o:Destroy() end end) end
            end
            rm(rd.bg); rm(rd.ring); rm(rd.me)
            for _, o in pairs(rd.dots) do rm(o) end
            rd.dots = {}
        end)
    end
    if not rd.bg then return end
    if not on then
        vis(rd.bg, false); vis(rd.ring, false); vis(rd.me, false)
        for _, dot in pairs(rd.dots) do vis(dot, false) end
        return
    end

    local R = F.pRadarSize
    local m = R + 14
    local corner = F.pRadarCorner
    local cx = (corner == "Top right" or corner == "Bottom right") and (vp.X - m) or m
    local cy = (corner == "Bottom left" or corner == "Bottom right") and (vp.Y - m) or (m + 36)
    local c = Vector2.new(cx, cy)
    rd.bg.Position = c; rd.bg.Radius = R; rd.bg.Visible = true
    rd.ring.Position = c; rd.ring.Radius = R; rd.ring.Visible = true

    local cam = camera.CFrame
    local flat = Vector3.new(cam.LookVector.X, 0, cam.LookVector.Z)
    if flat.Magnitude < 1e-3 then flat = Vector3.new(0, 0, -1) else flat = flat.Unit end
    local right = flat:Cross(Vector3.yAxis)
    local range = math.max(F.pRadarRange, 1)

    local dir = F.pRadarRotate and Vector2.new(0, -1) or Vector2.new(flat.X, flat.Z)
    local perp = Vector2.new(-dir.Y, dir.X)
    rd.me.PointA = c + dir * 7
    rd.me.PointB = c - dir * 4 + perp * 4
    rd.me.PointC = c - dir * 4 - perp * 4
    rd.me.Visible = true

    local seen = {}
    for _, ent in pairs(entities) do
        if ent.player and ent.hum.Parent and ent.root.Parent and ent.hum.Health > 0 and entityKindAllowed(ent)
            and not (F.pTeamMode == "Hide" and not isEnemy(ent)) then
            local dot = rd.dots[ent]
            if not dot then
                dot = newDrawing("Circle", { Filled = true, NumSides = 12, Radius = 3.5, ZIndex = 5 })
                rd.dots[ent] = dot
            end
            if dot then
                seen[ent] = true
                local off = ent.root.Position - cam.Position
                local px, py
                if F.pRadarRotate then
                    px, py = off:Dot(right), -off:Dot(flat)
                else
                    px, py = off.X, off.Z -- north (-Z) is up
                end
                local v = Vector2.new(px, py) / range * R
                if v.Magnitude > R - 4 then v = v.Unit * (R - 4) end
                local isAlly = not isEnemy(ent)
                dot.Position = c + v
                dot.Color = Pl.dotColor(ent)
                dot.Filled = not isAlly -- teammates are rings, enemies are solid dots
                if isAlly then dot.Thickness = 1.5 end
                dot.Visible = true
            end
        end
    end
    for ent, dot in pairs(rd.dots) do
        if not seen[ent] then
            dot.Visible = false
            if entities[ent.model] ~= ent then -- the player left or respawned: release the dot
                pcall(function() if dot.Remove then dot:Remove() else dot:Destroy() end end)
                rd.dots[ent] = nil
            end
        end
    end
end

-- Bring NPCs to me ------------------------------------------------------------------------------
-- Client-side move: it only sticks and is only seen by others if the server lets your client own the NPC's physics.
-- Not verified on any particular game; the result line says how many of the moved NPCs you actually own.
Pl.bringOnce = function(quiet)
    local char = lp.Character
    local myRoot = char and char:FindFirstChild("HumanoidRootPart")
    if not myRoot then
        if not quiet then notify("Bring NPCs", "No character to bring them to.", 3) end
        return 0
    end
    local origin = myRoot.Position
    local list = {}
    if F.bringMode == "At crosshair" then
        local e = Types.npcAtCrosshair()
        if e then list[1] = { ent = e, d = (e.root.Position - origin).Magnitude } end
    else
        for _, ent in pairs(entities) do
            if not ent.player and entityKindAllowed(ent) and ent.hum.Parent and ent.hum.Health > 0 and ent.root.Parent
                and ((not F.bringBossOnly) or isBoss(ent)) then
                local dd = (ent.root.Position - origin).Magnitude
                if dd <= F.bringRange then list[#list + 1] = { ent = ent, d = dd } end
            end
        end
        table.sort(list, function(a, b) return a.d < b.d end)
        if F.bringMode == "Nearest N" then
            for i = #list, F.bringCount + 1, -1 do list[i] = nil end
        end
    end
    if #list == 0 then
        if not quiet then notify("Bring NPCs", "No NPC found in range.", 3) end
        return 0
    end
    if F.bringOwner and type(sethiddenproperty) == "function" then -- ask for physics ownership of nearby parts (executor function)
        pcall(sethiddenproperty, lp, "SimulationRadius", 1e9)
        pcall(sethiddenproperty, lp, "MaximumSimulationRadius", 1e9)
    end
    local look = Vector3.new(myRoot.CFrame.LookVector.X, 0, myRoot.CFrame.LookVector.Z)
    if look.Magnitude < 1e-3 then look = Vector3.new(0, 0, -1) else look = look.Unit end
    local n, owned = #list, 0
    local arc = math.rad(120)
    for i, it in ipairs(list) do
        local ent = it.ent
        local a = 0
        if F.bringSpread and n > 1 then a = (i - (n + 1) / 2) * (arc / math.max(n - 1, 1)) end
        local dir = CFrame.Angles(0, a, 0):VectorToWorldSpace(look)
        local pos = origin + dir * F.bringDist + Vector3.new(0, F.bringHeight, 0)
        local rootCF = ent.root.CFrame
        local newRootCF
        if F.bringFace then
            newRootCF = CFrame.lookAt(pos, Vector3.new(origin.X, pos.Y, origin.Z))
        else
            newRootCF = CFrame.new(pos) * (rootCF - rootCF.Position)
        end
        pcall(function()
            local pivot = ent.model:GetPivot()
            ent.model:PivotTo(newRootCF * rootCF:ToObjectSpace(pivot)) -- moves the whole rig, keeps its parts in place
        end)
        if F.bringZeroVel then
            pcall(function()
                ent.root.AssemblyLinearVelocity = Vector3.zero
                ent.root.AssemblyAngularVelocity = Vector3.zero
            end)
        end
        if type(isnetworkowner) == "function" then
            local okO, isOwn = pcall(isnetworkowner, ent.root)
            if okO and isOwn then owned = owned + 1 end
        end
    end
    if not quiet then
        local msg = string.format("Moved %d NPC%s.", n, n == 1 and "" or "s")
        if type(isnetworkowner) == "function" then
            msg = msg .. string.format(" You own the physics of %d of them.", owned)
        else
            msg = msg .. " Ownership check is not available in this executor."
        end
        notify("Bring NPCs", msg, 4)
    end
    return n
end

Pl.bringT = 0
Pl.bringStep = function(dt)
    if not F.bringHold then return end
    Pl.bringT = Pl.bringT + dt
    if Pl.bringT < 1 / math.max(F.bringRate, 1) then return end
    Pl.bringT = 0
    Pl.bringOnce(true)
end

-- labels on the Players tab, refreshed twice a second from viewStep
Pl.liveStep = function()
    if not Pl.lbl then return end
    local n, best = 0, nil
    for _, ent in pairs(entities) do
        if ent.player and entityKindAllowed(ent) and ent.hum.Parent and ent.hum.Health > 0 then
            n = n + 1
            if ent.dist < math.huge and (not best or ent.dist < best.dist) then best = ent end
        end
    end
    Pl.lbl.count.Text = string.format("Players tracked: %d", n)
    Pl.lbl.me.Text = "Your team: " .. Pl.teamText(lp)
    if best then
        Pl.lbl.nearest.Text = string.format("Nearest: %s  %d studs  %d/%d hp  team: %s  (%s)", best.player.Name, math.floor(best.dist),
            math.floor(best.hum.Health), math.floor(best.hum.MaxHealth), Pl.teamText(best.player), isEnemy(best) and "enemy" or "teammate")
    else
        Pl.lbl.nearest.Text = "Nearest: none"
    end
end

local function renderEntity(ent, now, vp, mouse)
    local f = Pl.of(ent) -- player entities read their own p* settings, NPCs read F
    local isP = ent.player ~= nil
    local want = f.espEnabled and entityKindAllowed(ent)
        and (ent.typeKey == nil or typeEnabled(F.typeEsp, F.typeEspDefault, ent.typeKey))
    local enemy = isEnemy(ent)
    local ally = isP and not enemy -- teammate (real players only)
    local tmode = ally and F.pTeamMode or nil
    if want and tmode == "Hide" then want = false end
    local mini = tmode == "Minimal" -- teammates in Minimal mode: name, health bar and marker only
    local hum, root, head = ent.hum, ent.root, ent.head
    if want and (hum.Health <= 0 or not root.Parent or not head.Parent) then want = false end
    local dist = 0
    if want then
        dist = (root.Position - camera.CFrame.Position).Magnitude
        if dist > ((ally and F.pTeamMaxDist) or f.espMaxDist) then want = false end
        if want and not isP and ent.rank > F.npcMaxTracked then want = false end -- only the nearest N NPCs are drawn
    end
    if not want then
        if ent.shown then hideEntity(ent); ent.shown = false end
        return
    end
    ent.shown = true

    if f.espVisCheck and now - ent.visT > 0.1 then
        ent.visT = now
        refreshRay(now)
        ent.vis = isVisible(head.Position, ent.model)
    end

    local frac = clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
    local color
    if F.espNearestHi and ent.rank == 1 and not isP then
        color = pal(F.colNearest)
    elseif isBoss(ent) then
        color = pal(F.colBoss)
    elseif isP and F.pLockMarker and lockEnt == ent then
        color = pal(F.colLock)
    elseif isP and F.pEspFriendTag and isFriend(ent.player) then
        color = pal(F.colFriend)
    elseif f.espVisCheck and ent.vis then
        color = pal(F.colVisible)
    elseif isP then
        color = Pl.playerColor(ent, enemy, frac, now)
    else
        color = enemy and pal(F.colEnemy) or pal(F.colAlly)
    end

    -- chams (Highlight): works without the Drawing library
    local chamsOn, chamsFill = f.espChams, f.espChamsFill
    if ally then
        chamsOn = F.pTeamChams ~= "Off"
        if F.pTeamChams == "Outline" then chamsFill = 1 end
    end
    if chamsOn then
        if not ent.hl then
            local ok, hl = pcall(Instance.new, "Highlight")
            if ok and hl then
                hl.Adornee = ent.model
                hl.Parent = gui
                ent.hl = hl
            end
        end
        local hl = ent.hl
        if hl then
            hl.Enabled = true
            hl.FillColor = color
            hl.OutlineColor = color
            hl.FillTransparency = chamsFill
            hl.OutlineTransparency = 0
            hl.DepthMode = f.espChamsWalls and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
        end
    elseif ent.hl then
        ent.hl.Enabled = false
    end

    if not CAP.drawing then return end
    local d = ent.draw
    if not d then
        d = makeDraw()
        ent.draw = d
    end
    local ext = isP and Pl.ext(d) or nil

    local rv = camera:WorldToViewportPoint(root.Position)
    local front = rv.Z > 0
    local rootOnScreen = front and rv.X >= 0 and rv.X <= vp.X and rv.Y >= 0 and rv.Y <= vp.Y

    -- off-screen arrow (camera space, also covers targets behind the camera)
    if f.espArrows and not mini and not rootOnScreen and d.arrow then
        local rel = camera.CFrame:PointToObjectSpace(root.Position)
        local dir = Vector2.new(rel.X, -rel.Y)
        if dir.Magnitude < 1e-4 then dir = Vector2.new(0, 1) end
        dir = dir.Unit
        local perp = Vector2.new(-dir.Y, dir.X)
        local c = vp / 2 + dir * f.espArrowRadius
        d.arrow.PointA = c + dir * 12
        d.arrow.PointB = c - dir * 6 + perp * 8
        d.arrow.PointC = c - dir * 6 - perp * 8
        d.arrow.Color = color
        d.arrow.Visible = true
    else
        vis(d.arrow, false)
    end

    local x, y, w, h, cx
    if f.npcBoxMode == "Bounding box" then
        -- projects the model's 8 bounding-box corners, so animals, bosses and odd rigs get a fitting box
        local okB, bcf, bsz = pcall(function() return ent.model:GetBoundingBox() end)
        if okB and bcf then
            local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
            local behind = false
            for ix = -1, 1, 2 do
                for iy = -1, 1, 2 do
                    for iz = -1, 1, 2 do
                        local wp = bcf:PointToWorldSpace(Vector3.new(ix * bsz.X * 0.5, iy * bsz.Y * 0.5, iz * bsz.Z * 0.5))
                        local sv = camera:WorldToViewportPoint(wp)
                        if sv.Z <= 0 then behind = true end
                        if sv.X < minX then minX = sv.X end
                        if sv.X > maxX then maxX = sv.X end
                        if sv.Y < minY then minY = sv.Y end
                        if sv.Y > maxY then maxY = sv.Y end
                    end
                end
            end
            if not behind then
                x, y, w, h = minX, minY, maxX - minX, maxY - minY
                cx = x + w * 0.5
            end
        end
    else
        local topV = camera:WorldToViewportPoint(head.Position + Vector3.new(0, head.Size.Y * 0.5 + 0.15, 0))
        local botV = camera:WorldToViewportPoint(Vector3.new(root.Position.X, feetY(ent), root.Position.Z))
        local hh = botV.Y - topV.Y
        if front and topV.Z > 0 and botV.Z > 0 and hh > 2 then
            h = hh
            w = h * f.espBoxWidth
            cx = rv.X
            x, y = cx - w * 0.5, topV.Y
        end
    end
    if not (x and h > 2 and w > 2 and h < vp.Y * 6) then
        for _, o in ipairs(d.body) do vis(o, false) end
        return
    end
    local size = f.espTextSize
    local thick = isP and F.pBoxThick or 1
    local boxOn, boxStyle = f.espBox, f.espBoxStyle
    local fillOn = f.espBoxFill
    local tracerOn = f.espTracer
    if ally then -- teammates get their own box style, a soft fill and no tracer unless asked for
        boxStyle = F.pTeamBoxStyle
        boxOn = (not mini) and boxStyle ~= "Off"
        fillOn = F.pTeamFill
        tracerOn = (not mini) and F.pTeamTracer
    end
    local box3 = (boxOn and boxStyle == "3D Box" and ext) and true or false

    -- box
    if boxOn then
        if boxStyle == "Box" then
            for _, l in ipairs(d.corners) do vis(l, false) end
            Pl.thick(d.box, thick)
            setSq(d.boxOutline, x, y, w, h)
            setSq(d.box, x, y, w, h, color)
        else
            vis(d.boxOutline, false)
            vis(d.box, false)
            local c = d.corners
            if box3 then
                for _, l in ipairs(c) do vis(l, false) end
            else
                local cl = math.max(math.min(w, h) * 0.28, 3)
                local ct = isP and thick * 1.5 or 1.5
                for _, l in ipairs(c) do Pl.thick(l, ct) end
                setLine(c[1], x, y, x + cl, y, color)
                setLine(c[2], x, y, x, y + cl, color)
                setLine(c[3], x + w, y, x + w - cl, y, color)
                setLine(c[4], x + w, y, x + w, y + cl, color)
                setLine(c[5], x, y + h, x + cl, y + h, color)
                setLine(c[6], x, y + h, x, y + h - cl, color)
                setLine(c[7], x + w, y + h, x + w - cl, y + h, color)
                setLine(c[8], x + w, y + h, x + w, y + h - cl, color)
            end
        end
        if fillOn then
            if isP and d.boxFill then d.boxFill.Transparency = ally and 0.12 or F.pBoxFillAlpha end
            setSq(d.boxFill, x, y, w, h, color)
        else
            vis(d.boxFill, false)
        end
    else
        vis(d.boxOutline, false); vis(d.box, false); vis(d.boxFill, false)
        for _, l in ipairs(d.corners) do vis(l, false) end
    end
    if ext then
        if box3 then
            Pl.draw3D(ent, ext, color, thick)
        else
            for _, l in ipairs(ext.box3) do vis(l, false) end
        end
    end

    -- health
    local right = isP and F.pHpBarSide == "Right"
    local hx = right and (x + w + 2) or (x - 7)
    if f.espHealthBar then
        setSq(d.hpBg, hx, y - 1, 5, h + 2)
        setSq(d.hpFill, hx + 1, y + h * (1 - frac), 3, h * frac, healthColor(frac))
    else
        vis(d.hpBg, false); vis(d.hpFill, false)
    end
    if f.espHealthText and not mini then
        local tx = right and (x + w + 30) or (x - 30)
        setText(d.hpText, string.format("%d/%d", math.floor(hum.Health), math.floor(hum.MaxHealth)), tx, y + h * (1 - frac) - size * 0.5, Color3.new(1, 1, 1), size)
    else
        vis(d.hpText, false)
    end

    -- labels
    if f.espName then
        local nm = isP and Pl.playerName(ent) or ent.label
        if F.espBossTag and isBoss(ent) then nm = nm .. " [BOSS]" end
        if ally and F.pTeamTag ~= "Off" then nm = nm .. " " .. Pl.teamTag(ent) end
        setText(d.name, nm, cx, y - size - 3, Color3.new(1, 1, 1), size)
    else
        vis(d.name, false)
    end
    local lineY = y + h + 2
    if f.espDist then
        setText(d.dist, string.format("[%d studs]", math.floor(dist)), cx, lineY, color, size)
        lineY = lineY + size + 1
    else
        vis(d.dist, false)
    end
    local tool = f.espTool and not mini and ent.model:FindFirstChildOfClass("Tool")
    if tool then
        setText(d.tool, tool.Name, cx, lineY, Color3.fromRGB(200, 200, 215), size)
    else
        vis(d.tool, false)
    end

    -- tracer
    if tracerOn then
        local ox, oy
        local origin = f.espTracerOrigin
        if origin == "Center" then
            ox, oy = vp.X / 2, vp.Y / 2
        elseif origin == "Cursor" then
            ox, oy = mouse.X, mouse.Y
        elseif origin == "Top" then
            ox, oy = vp.X / 2, 0
        else
            ox, oy = vp.X / 2, vp.Y
        end
        local ty = y + h -- feet
        if isP then
            if F.pTracerTarget == "Head" then
                ty = y
            elseif F.pTracerTarget == "Center" then
                ty = y + h * 0.5
            end
            Pl.thick(d.tracer, F.pTracerThick)
        end
        setLine(d.tracer, ox, oy, cx, ty, color)
    else
        vis(d.tracer, false)
    end

    -- head dot
    if f.espHeadDot and not mini then
        local hv = camera:WorldToViewportPoint(head.Position)
        if hv.Z > 0 and d.dot then
            d.dot.Position = Vector2.new(hv.X, hv.Y)
            d.dot.Radius = clamp(h * (isP and F.pHeadDotScale or 0.07), 2, 20)
            d.dot.Filled = isP and F.pHeadDotFilled or false
            d.dot.Color = color
            d.dot.Visible = true
        else
            vis(d.dot, false)
        end
    else
        vis(d.dot, false)
    end

    -- view-direction ray (players)
    if ext and ext.look then
        if F.pEspLookRay and not mini then
            local hp = head.Position
            local a = camera:WorldToViewportPoint(hp)
            local b = camera:WorldToViewportPoint(hp + head.CFrame.LookVector * F.pLookLen)
            if a.Z > 0 and b.Z > 0 then
                setLine(ext.look, a.X, a.Y, b.X, b.Y, color)
            else
                vis(ext.look, false)
            end
        else
            vis(ext.look, false)
        end
    end

    -- teammate extras: bobbing chevron above the name and a ground ring
    if ext then
        if ally and F.pTeamMarker then
            Pl.drawMarker(ext, cx, y - size - 17, color, now)
        else
            vis(ext.marker, false); vis(ext.markerOut, false)
        end
        if ally and F.pTeamRing and not mini then
            Pl.drawRing(ent, Pl.ringOf(d, ext), color)
        elseif ext.ring then
            for _, l in ipairs(ext.ring) do vis(l, false) end
        end
    end

    -- skeleton
    if f.espSkeleton and not mini then
        local list = ent.r15 and R15_PAIRS or R6_PAIRS
        for i, pr in ipairs(list) do
            local line = d.skel[i]
            local a, b = partOf(ent, pr[1]), partOf(ent, pr[2])
            if line and a and b then
                local av = camera:WorldToViewportPoint(a.Position)
                local bv = camera:WorldToViewportPoint(b.Position)
                if av.Z > 0 and bv.Z > 0 then
                    if isP then Pl.thick(line, F.pSkelThick) end
                    setLine(line, av.X, av.Y, bv.X, bv.Y, color)
                else
                    vis(line, false)
                end
            else
                vis(line, false)
            end
        end
        for i = #list + 1, #d.skel do vis(d.skel[i], false) end
    else
        for _, l in ipairs(d.skel) do vis(l, false) end
    end
end

local hudText
if CAP.drawing then
    hudText = newDrawing("Text", { Center = true, Outline = true, Size = 15, Color = Color3.new(1, 1, 1) })
    Janitor.add(function()
        pcall(function() if hudText.Remove then hudText:Remove() else hudText:Destroy() end end)
    end)
end

local rankT, lastAlert = 0, 0
-- every 0.2 s: rank the allowed, living NPCs by distance, refresh the radar stats, fire proximity alerts
local function updateRanks(now)
    rankT = now
    local camPos = camera.CFrame.Position
    local list, bosses, allowed = {}, 0, 0
    for _, rec in ipairs(Types.list) do rec.count = 0 end
    for _, ent in pairs(entities) do
        ent.rank = math.huge
        if ent.hum.Parent and ent.root.Parent and ent.hum.Health > 0 then
            local rec = ent.typeKey and Types.map[ent.typeKey]
            if rec then rec.count = rec.count + 1 end -- alive NPCs of this kind, before the name / health filters
            if entityKindAllowed(ent) then
                ent.dist = (ent.root.Position - camPos).Magnitude
                allowed = allowed + 1
                if isBoss(ent) then bosses = bosses + 1 end
                -- only kinds with ESP on are ranked, so muted kinds do not use up the nearest-N budget
                if ent.typeKey == nil or typeEnabled(F.typeEsp, F.typeEspDefault, ent.typeKey) then
                    list[#list + 1] = ent
                end
            end
        end
    end
    table.sort(list, function(p, q) return p.dist < q.dist end)
    for i, ent in ipairs(list) do
        ent.rank = i
        if F.npcAlert and not ent.player then
            if ent.dist <= F.npcAlertDist then
                if not ent.alerted and now - lastAlert > 1.5 then
                    ent.alerted = true
                    lastAlert = now
                    notify("NPC nearby", string.format("%s  %d studs", ent.label, math.floor(ent.dist)), 2.5)
                end
            elseif ent.alerted and ent.dist > F.npcAlertDist * 1.25 then
                ent.alerted = false
            end
        end
    end
    Stats.count = allowed
    Stats.bosses = bosses
    Stats.nearest = list[1]
end

local function espStep(dt)
    if not camera then return end
    local now = os.clock()
    if now - rankT > 0.2 then updateRanks(now) end
    local vp = camera.ViewportSize
    local mouse = UserInputService:GetMouseLocation()
    local dead
    for model, ent in pairs(entities) do
        if (not model.Parent) or (not ent.hum.Parent) then
            dead = dead or {}
            dead[#dead + 1] = model
        else
            local okR, errR = pcall(renderEntity, ent, now, vp, mouse)
            if not okR then
                local key = "esp-ent:" .. tostring(errR)
                if not warned[key] then
                    warned[key] = true
                    warn("[Jiion npc zen] esp (" .. tostring(ent.label) .. "): " .. tostring(errR))
                end
            end
        end
    end
    local okRad, errRad = pcall(Pl.radarStep, vp)
    if not okRad and not warned["radar" .. tostring(errRad)] then
        warned["radar" .. tostring(errRad)] = true
        warn("[Jiion npc zen] radar: " .. tostring(errRad))
    end
    if hudText then
        local n = Stats.nearest
        if F.npcHud and F.espEnabled and n and n.hum.Parent and n.root.Parent then
            hudText.Text = string.format("%s  [%d studs]  %d/%d hp", n.label, math.floor(n.dist), math.floor(n.hum.Health), math.floor(n.hum.MaxHealth))
            hudText.Position = Vector2.new(vp.X * 0.5, 64)
            hudText.Color = isBoss(n) and pal(F.colBoss) or Color3.new(1, 1, 1)
            hudText.Visible = true
        else
            hudText.Visible = false
        end
    end
    if dead then
        for _, m in ipairs(dead) do removeEntity(m) end
    end
end

------------------------------------------------------------------------------------------------
-- Movement / world. Every property we overwrite is remembered in Mv.orig and put back when the
-- feature is switched off, the character respawns, or the script unloads.
------------------------------------------------------------------------------------------------
local Lighting = game:GetService("Lighting")
local LIMITS = { speed = 1.4, jump = 1.3, fly = 2.0 } -- soft-limit ratios vs the game's own values (uncalibrated)

local Mv = {
    orig = {}, flyUp = false, flyDown = false, flyOn = false, char = nil,
    ncTouched = {}, ncList = {}, ncT = 0, ncChar = nil,
    controls = nil, controlsT = -10,
}

local function setIf(obj, prop, v)
    if obj[prop] ~= v then obj[prop] = v end
end

local function charParts()
    local char = lp.Character
    if not char then return nil end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")
    if hum and root and hum.Health > 0 then return char, hum, root end
    return nil
end

-- the game's own PlayerModule control object gives the raw joystick vector (touch thumbstick included)
local function getControls()
    if Mv.controls then return Mv.controls end
    local now = os.clock()
    if now - Mv.controlsT < 2 then return nil end
    Mv.controlsT = now
    pcall(function()
        local ps = lp:FindFirstChild("PlayerScripts")
        local pm = ps and ps:FindFirstChild("PlayerModule")
        local cm = pm and pm:FindFirstChild("ControlModule")
        if cm then
            local m = require(cm)
            if m and type(m.GetMoveVector) == "function" then Mv.controls = m end
        end
    end)
    return Mv.controls
end

-- joystick as (forward, strafe); falls back to Humanoid.MoveDirection when the control module is unavailable
local function readMove(hum)
    local cm = getControls()
    if cm then
        local ok, mv = pcall(cm.GetMoveVector, cm)
        if ok and typeof(mv) == "Vector3" then return -mv.Z, mv.X end
    end
    local md = hum.MoveDirection
    local look = camera.CFrame.LookVector
    local flat = Vector3.new(look.X, 0, look.Z)
    if md.Magnitude < 1e-3 or flat.Magnitude < 1e-3 then return 0, 0 end
    flat = flat.Unit
    return md:Dot(flat), md:Dot(flat:Cross(Vector3.yAxis))
end

local function noclipRelease()
    for p in pairs(Mv.ncTouched) do
        if p.Parent then p.CanCollide = true end
    end
    table.clear(Mv.ncTouched)
end

local function noclipStep()
    local char = lp.Character
    if not (F.noclip and char) then
        if next(Mv.ncTouched) then noclipRelease() end
        return
    end
    local now = os.clock()
    if Mv.ncChar ~= char then
        Mv.ncChar = char
        table.clear(Mv.ncTouched) -- parts of the previous character are gone
        Mv.ncT = 0
    end
    if now - Mv.ncT > 0.5 then
        Mv.ncT = now
        table.clear(Mv.ncList)
        for _, d in ipairs(char:GetDescendants()) do
            if d:IsA("BasePart") then Mv.ncList[#Mv.ncList + 1] = d end
        end
    end
    for _, p in ipairs(Mv.ncList) do
        if p.Parent and p.CanCollide then
            p.CanCollide = false
            Mv.ncTouched[p] = true
        end
    end
end

local function restoreHumanoid(hum)
    local o = Mv.orig
    if hum and hum.Parent then
        if o.walk ~= nil then pcall(function() hum.WalkSpeed = o.walk end) end
        if o.jumpP ~= nil then pcall(function() hum.JumpPower = o.jumpP end) end
        if o.jumpH ~= nil then pcall(function() hum.JumpHeight = o.jumpH end) end
        if o.platform ~= nil then pcall(function() hum.PlatformStand = o.platform end) end
    end
    o.walk, o.jumpP, o.jumpH, o.platform = nil, nil, nil, nil
end

local function moveStep(dt)
    local o = Mv.orig
    dt = clamp(dt, 0, 0.1)

    -- world-level overrides (no character needed)
    if F.gravEnabled then
        if o.grav == nil then o.grav = Workspace.Gravity end
        setIf(Workspace, "Gravity", F.gravValue)
    elseif o.grav ~= nil then
        Workspace.Gravity = o.grav
        o.grav = nil
    end

    if F.zoomEnabled then
        if o.zoom == nil then o.zoom = lp.CameraMaxZoomDistance end
        setIf(lp, "CameraMaxZoomDistance", F.zoomValue)
    elseif o.zoom ~= nil then
        lp.CameraMaxZoomDistance = o.zoom
        o.zoom = nil
    end

    if F.fullbright then
        if not o.light then
            o.light = {
                Brightness = Lighting.Brightness, ClockTime = Lighting.ClockTime, FogEnd = Lighting.FogEnd, FogStart = Lighting.FogStart,
                GlobalShadows = Lighting.GlobalShadows, Ambient = Lighting.Ambient, OutdoorAmbient = Lighting.OutdoorAmbient,
            }
            o.atmo, o.fxOn = {}, {}
        end
        -- modern games mostly darken the screen with an Atmosphere (fog/haze) or a post-processing effect, not
        -- the old Lighting.Fog* properties, so those have to be neutralised too, remembered the first time we see them
        for _, c in ipairs(Lighting:GetChildren()) do
            if c:IsA("Atmosphere") and o.atmo[c] == nil then
                o.atmo[c] = { Density = c.Density, Haze = c.Haze, Glare = c.Glare }
            elseif c:IsA("PostEffect") and o.fxOn[c] == nil then
                o.fxOn[c] = c.Enabled
            end
        end
        setIf(Lighting, "Brightness", 2)
        setIf(Lighting, "ClockTime", 14)
        setIf(Lighting, "FogEnd", 1e6)
        setIf(Lighting, "FogStart", 0)
        setIf(Lighting, "GlobalShadows", false)
        setIf(Lighting, "Ambient", Color3.fromRGB(190, 190, 190))
        setIf(Lighting, "OutdoorAmbient", Color3.fromRGB(190, 190, 190))
        for c in pairs(o.atmo) do
            if c.Parent then setIf(c, "Density", 0); setIf(c, "Haze", 0); setIf(c, "Glare", 0) end
        end
        for c in pairs(o.fxOn) do
            if c.Parent then setIf(c, "Enabled", false) end
        end
    elseif o.light then
        for k, v in pairs(o.light) do pcall(function() Lighting[k] = v end) end
        for c, vals in pairs(o.atmo or {}) do
            if c.Parent then for k, v in pairs(vals) do pcall(function() c[k] = v end) end end
        end
        for c, en in pairs(o.fxOn or {}) do
            if c.Parent then pcall(function() c.Enabled = en end) end
        end
        o.light, o.atmo, o.fxOn = nil, nil, nil
    end

    -- per-character overrides
    local char, hum, root = charParts()
    if char ~= Mv.char then
        Mv.char = char
        o.walk, o.jumpP, o.jumpH, o.platform = nil, nil, nil, nil -- belonged to the old humanoid
        Mv.flyOn = false
    end
    if not char or not camera then return end

    local wantSpeedCF = F.speedEnabled and F.speedMode == "CFrame" and not F.flyEnabled
    local fwd, str = 0, 0
    if F.flyEnabled or wantSpeedCF then fwd, str = readMove(hum) end

    -- WalkSpeed
    if F.speedEnabled and F.speedMode == "WalkSpeed" then
        if o.walk == nil then o.walk = hum.WalkSpeed end
        local target = F.speedValue
        if F.softLimits then target = math.min(target, o.walk * LIMITS.speed) end
        setIf(hum, "WalkSpeed", target)
    elseif o.walk ~= nil then
        hum.WalkSpeed = o.walk
        o.walk = nil
    end

    -- CFrame speed: moves the root along the joystick without touching any Humanoid property
    if wantSpeedCF then
        local boost = F.speedBoost
        if F.softLimits then boost = math.min(boost, hum.WalkSpeed * (LIMITS.speed - 1)) end
        local v = moveVector(fwd, str, camera.CFrame, 0, false)
        if v.Magnitude > 1e-3 then root.CFrame = root.CFrame + v * boost * dt end
    end

    -- Jump
    if F.jumpEnabled then
        local power = F.jumpPower
        if hum.UseJumpPower then
            if o.jumpP == nil then o.jumpP = hum.JumpPower end
            if F.softLimits then power = math.min(power, o.jumpP * LIMITS.jump) end
            setIf(hum, "JumpPower", power)
        else
            if o.jumpH == nil then o.jumpH = hum.JumpHeight end
            local h = jumpHeightFromPower(power, Workspace.Gravity)
            if F.softLimits then h = math.min(h, o.jumpH * LIMITS.jump) end
            setIf(hum, "JumpHeight", h)
        end
    elseif o.jumpP ~= nil or o.jumpH ~= nil then
        if o.jumpP ~= nil then hum.JumpPower = o.jumpP end
        if o.jumpH ~= nil then hum.JumpHeight = o.jumpH end
        o.jumpP, o.jumpH = nil, nil
    end

    -- Fly (CFrame based: universal, needs no BodyMovers or constraints)
    if F.flyEnabled then
        if not Mv.flyOn then
            Mv.flyOn = true
            o.platform = hum.PlatformStand
        end
        hum.PlatformStand = true
        local up = (Mv.flyUp and 1 or 0) - (Mv.flyDown and 1 or 0)
        if UserInputService.KeyboardEnabled and not UserInputService:GetFocusedTextBox() then
            if UserInputService:IsKeyDown(Enum.KeyCode.Space) then up = up + 1 end
            if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then up = up - 1 end
        end
        up = clamp(up, -1, 1)
        local speed = F.flySpeed
        if F.softLimits then speed = math.min(speed, math.max(o.walk or hum.WalkSpeed, 8) * LIMITS.fly) end
        local v = moveVector(fwd, str, camera.CFrame, up, F.flyPitch)
        local pos = root.Position + v * speed * dt
        local look = camera.CFrame.LookVector
        local flat = Vector3.new(look.X, 0, look.Z)
        if flat.Magnitude > 1e-3 then
            root.CFrame = CFrame.lookAt(pos, pos + flat)
        else
            root.CFrame = CFrame.new(pos) * root.CFrame.Rotation
        end
        root.AssemblyLinearVelocity = Vector3.zero
        root.AssemblyAngularVelocity = Vector3.zero
    elseif Mv.flyOn then
        Mv.flyOn = false
        if o.platform ~= nil then hum.PlatformStand = o.platform end
        o.platform = nil
    end
end

local function movementRestore()
    local o = Mv.orig
    pcall(noclipRelease)
    pcall(function()
        local char = lp.Character
        restoreHumanoid(char and char:FindFirstChildOfClass("Humanoid"))
    end)
    Mv.flyOn = false
    if o.grav ~= nil then pcall(function() Workspace.Gravity = o.grav end) o.grav = nil end
    if o.zoom ~= nil then pcall(function() lp.CameraMaxZoomDistance = o.zoom end) o.zoom = nil end
    if o.fov ~= nil and camera then pcall(function() camera.FieldOfView = o.fov end) o.fov = nil end
    if o.light then
        for k, v in pairs(o.light) do pcall(function() Lighting[k] = v end) end
        o.light = nil
    end
end

------------------------------------------------------------------------------------------------
-- UI toolkit
------------------------------------------------------------------------------------------------
local THEMES = {
    Nexus    = { bg = Color3.fromRGB(14, 8, 26),   side = Color3.fromRGB(19, 11, 34),  elev = Color3.fromRGB(31, 17, 54),   elev2 = Color3.fromRGB(46, 27, 78),
                 hover = Color3.fromRGB(56, 33, 92), stroke = Color3.fromRGB(94, 58, 158), text = Color3.fromRGB(245, 240, 255), sub = Color3.fromRGB(182, 160, 214) },
    Midnight = { bg = Color3.fromRGB(12, 12, 18),  side = Color3.fromRGB(16, 16, 25),  elev = Color3.fromRGB(24, 24, 35),   elev2 = Color3.fromRGB(34, 34, 49),
                 hover = Color3.fromRGB(28, 28, 41), stroke = Color3.fromRGB(46, 46, 66), text = Color3.fromRGB(236, 236, 246), sub = Color3.fromRGB(138, 138, 164) },
    Graphite = { bg = Color3.fromRGB(22, 22, 24),  side = Color3.fromRGB(28, 28, 31),  elev = Color3.fromRGB(38, 38, 42),   elev2 = Color3.fromRGB(52, 52, 58),
                 hover = Color3.fromRGB(45, 45, 50), stroke = Color3.fromRGB(66, 66, 74), text = Color3.fromRGB(238, 238, 240), sub = Color3.fromRGB(150, 150, 158) },
    AMOLED   = { bg = Color3.fromRGB(0, 0, 0),     side = Color3.fromRGB(6, 6, 8),     elev = Color3.fromRGB(14, 14, 18),   elev2 = Color3.fromRGB(26, 26, 32),
                 hover = Color3.fromRGB(20, 20, 25), stroke = Color3.fromRGB(36, 36, 46), text = Color3.fromRGB(240, 240, 248), sub = Color3.fromRGB(130, 130, 150) },
    Ocean    = { bg = Color3.fromRGB(8, 16, 26),   side = Color3.fromRGB(11, 22, 35),  elev = Color3.fromRGB(17, 32, 50),   elev2 = Color3.fromRGB(26, 46, 70),
                 hover = Color3.fromRGB(22, 39, 60), stroke = Color3.fromRGB(38, 62, 92), text = Color3.fromRGB(226, 240, 252), sub = Color3.fromRGB(120, 150, 178) },
    Sakura   = { bg = Color3.fromRGB(26, 14, 22),  side = Color3.fromRGB(33, 18, 29),  elev = Color3.fromRGB(46, 26, 40),   elev2 = Color3.fromRGB(64, 38, 56),
                 hover = Color3.fromRGB(55, 31, 48), stroke = Color3.fromRGB(88, 52, 76), text = Color3.fromRGB(252, 236, 244), sub = Color3.fromRGB(176, 132, 158) },
    Light    = { bg = Color3.fromRGB(244, 244, 248), side = Color3.fromRGB(234, 234, 241), elev = Color3.fromRGB(254, 254, 255), elev2 = Color3.fromRGB(220, 220, 230),
                 hover = Color3.fromRGB(240, 240, 247), stroke = Color3.fromRGB(206, 206, 220), text = Color3.fromRGB(28, 28, 40), sub = Color3.fromRGB(106, 106, 128) },
    Aurora   = { bg = Color3.fromRGB(9, 18, 24),   side = Color3.fromRGB(12, 24, 32),  elev = Color3.fromRGB(18, 36, 46),   elev2 = Color3.fromRGB(27, 54, 66),
                 hover = Color3.fromRGB(22, 45, 56), stroke = Color3.fromRGB(40, 78, 92), text = Color3.fromRGB(226, 248, 244), sub = Color3.fromRGB(122, 166, 168) },
    Crimson  = { bg = Color3.fromRGB(20, 9, 11),   side = Color3.fromRGB(27, 12, 15),  elev = Color3.fromRGB(40, 18, 22),   elev2 = Color3.fromRGB(58, 27, 32),
                 hover = Color3.fromRGB(49, 22, 27), stroke = Color3.fromRGB(86, 40, 48), text = Color3.fromRGB(252, 236, 238), sub = Color3.fromRGB(172, 128, 134) },
    Forest   = { bg = Color3.fromRGB(9, 18, 13),   side = Color3.fromRGB(12, 24, 17),  elev = Color3.fromRGB(19, 36, 26),   elev2 = Color3.fromRGB(29, 54, 39),
                 hover = Color3.fromRGB(24, 45, 32), stroke = Color3.fromRGB(44, 78, 56), text = Color3.fromRGB(232, 248, 236), sub = Color3.fromRGB(126, 166, 136) },
    Dusk     = { bg = Color3.fromRGB(16, 11, 26),  side = Color3.fromRGB(21, 14, 34),  elev = Color3.fromRGB(32, 22, 50),   elev2 = Color3.fromRGB(46, 32, 72),
                 hover = Color3.fromRGB(39, 27, 61), stroke = Color3.fromRGB(66, 48, 104), text = Color3.fromRGB(240, 234, 255), sub = Color3.fromRGB(150, 134, 184) },
    Winter   = { bg = Color3.fromRGB(14, 20, 30),  side = Color3.fromRGB(18, 27, 40),  elev = Color3.fromRGB(28, 40, 58),   elev2 = Color3.fromRGB(41, 58, 82),
                 hover = Color3.fromRGB(34, 48, 70), stroke = Color3.fromRGB(62, 84, 116), text = Color3.fromRGB(238, 246, 255), sub = Color3.fromRGB(146, 166, 194) },
}
local THEME_ORDER = { "Nexus", "Midnight", "Graphite", "AMOLED", "Ocean", "Sakura", "Aurora", "Crimson", "Forest", "Dusk", "Winter", "Light" }
local THEME_KEYS = { "bg", "side", "elev", "elev2", "hover", "stroke", "text", "sub" }
local T = {}
do
    local boot = THEMES[F.uiTheme] or THEMES.Nexus
    for _, k in ipairs(THEME_KEYS) do T[k] = boot[k] end
end
local ROW  = TOUCH and 40 or 34 -- row / item heights grow on touch devices
local ITEM = TOUCH and 36 or 28
local accent = pal(F.uiAccent)
local accentBinds = {}
local function bindAccent(fn)
    accentBinds[#accentBinds + 1] = fn
    fn(accent)
end
local function setAccent(c)
    accent = c
    for _, fn in ipairs(accentBinds) do pcall(fn, c) end
end

local function create(class, props, children)
    local inst = Instance.new(class)
    for k, v in pairs(props or {}) do inst[k] = v end
    for _, c in ipairs(children or {}) do c.Parent = inst end
    return inst
end
local function corner(obj, r)
    return create("UICorner", { CornerRadius = UDim.new(0, r), Parent = obj })
end
local function stroke(obj, color, thickness, transparency)
    return create("UIStroke", {
        Color = color, Thickness = thickness or 1, Transparency = transparency or 0,
        ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = obj,
    })
end
local function tween(inst, t, props, style, dir)
    local tw = TweenService:Create(inst, TweenInfo.new(t, style or Enum.EasingStyle.Quad, dir or Enum.EasingDirection.Out), props)
    tw:Play()
    return tw
end
local function mkText(parent, text, size, color, font, xalign)
    return create("TextLabel", {
        BackgroundTransparency = 1, Text = text, TextSize = size or 13, TextColor3 = color or T.text,
        Font = font or Enum.Font.GothamMedium, TextXAlignment = xalign or Enum.TextXAlignment.Left, Parent = parent,
    })
end

local function guiParent()
    if CAP.gethui then
        local ok, h = pcall(gethui)
        if ok and h then return h end
    end
    local ok, cg = pcall(function() return game:GetService("CoreGui") end)
    if ok and cg then return cg end
    return lp:WaitForChild("PlayerGui")
end

gui = create("ScreenGui", { Name = "JiionNpcZen", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = true, DisplayOrder = 1000 })
gui.Parent = guiParent()
Janitor.add(gui)

-- Reference frame for aimOrigin(): on some executors camera.ViewportSize doesn't match the
-- screen area the client is actually rendering into (Drawing-library coordinates can disagree
-- with GuiObject coordinates there), so aimOrigin() prefers this GuiObject's real AbsoluteSize
-- when it's available, since our own panel/buttons -- built the same GuiObject way -- render
-- in the right place. Falls back to camera.ViewportSize if this hasn't laid out yet.
vpRef = create("Frame", { Name = "ViewportRef", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = gui })


local Fx = { gradDirty = true } -- animated background; layers are created with the window, logic is in Fx.install

-- live re-theme: swaps every GUI colour that equals a colour of the outgoing theme
local function applyTheme(name)
    local th = THEMES[name]
    if not th then return end
    local old = {}
    for _, k in ipairs(THEME_KEYS) do old[k] = T[k] end
    local function remap(c)
        for _, k in ipairs(THEME_KEYS) do
            if old[k] == c then return th[k] end
        end
        return nil
    end
    for _, k in ipairs(THEME_KEYS) do T[k] = th[k] end
    for _, d in ipairs(gui:GetDescendants()) do
        if d:IsA("GuiObject") then
            local c = remap(d.BackgroundColor3)
            if c then d.BackgroundColor3 = c end
            if d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox") then
                c = remap(d.TextColor3)
                if c then d.TextColor3 = c end
            end
        elseif d:IsA("UIStroke") then
            local c = remap(d.Color)
            if c then d.Color = c end
        end
    end
    Fx.gradDirty = true
end

-- toasts
local toastHolder = create("Frame", {
    Name = "Toasts", AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -16, 1, -16),
    Size = UDim2.fromOffset(280, 300), BackgroundTransparency = 1, Parent = gui,
})
create("UIListLayout", {
    Padding = UDim.new(0, 8), HorizontalAlignment = Enum.HorizontalAlignment.Right,
    VerticalAlignment = Enum.VerticalAlignment.Bottom, SortOrder = Enum.SortOrder.LayoutOrder, Parent = toastHolder,
})
function notify(title, body, dur)
    local t = create("CanvasGroup", {
        Size = UDim2.fromOffset(260, 54), BackgroundColor3 = T.elev, GroupTransparency = 1, BorderSizePixel = 0, Parent = toastHolder,
    })
    corner(t, 10)
    stroke(t, T.stroke, 1)
    local bar = create("Frame", { Size = UDim2.new(0, 3, 1, 0), BorderSizePixel = 0, Parent = t })
    bindAccent(function(c) bar.BackgroundColor3 = c end)
    local a = mkText(t, title, 13, T.text, Enum.Font.GothamBold)
    a.Position = UDim2.fromOffset(14, 8); a.Size = UDim2.new(1, -24, 0, 16)
    local b = mkText(t, body, 12, T.sub)
    b.Position = UDim2.fromOffset(14, 26); b.Size = UDim2.new(1, -24, 0, 22); b.TextWrapped = true
    b.TextYAlignment = Enum.TextYAlignment.Top
    tween(t, 0.25, { GroupTransparency = 0 })
    task.delay(dur or 3, function()
        if t.Parent then
            tween(t, 0.25, { GroupTransparency = 1 })
            task.delay(0.3, function() if t.Parent then t:Destroy() end end)
        end
    end)
end

-- window
local vpNow = (camera and camera.ViewportSize) or Vector2.new(1280, 720)
local WIN_W = math.min(760, math.floor(vpNow.X - 40))
local WIN_H = math.min(520, math.floor(vpNow.Y - 40))
local SIDE_W = 150

local main = create("CanvasGroup", {
    Name = "Window", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = T.bg, BorderSizePixel = 0,
    GroupTransparency = 1, Visible = false, Parent = gui,
})
corner(main, 20)
stroke(main, T.stroke, 1)
local mainGlow = stroke(main, accent, 1.5, 0.55) -- soft violet glow ring on top of the crisp inner stroke
bindAccent(function(c) mainGlow.Color = c end)
local mainScale = create("UIScale", { Scale = 0.94, Parent = main })

-- animated background layers (created before the sidebar and pages, so by default they draw behind them)
Fx.grad = create("Frame", { Name = "FxGradient", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Visible = false, Parent = main })
Fx.gradient = create("UIGradient", { Rotation = 35, Parent = Fx.grad })
Fx.layer = create("Frame", { Name = "FxParticles", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ClipsDescendants = true, Visible = false, Parent = main })

-- In-panel background image: lives inside `main` itself (ZIndex -2, drawn under the opaque
-- sidebar + everything else), so it only shows through the transparent header/page areas.
-- Changeable at runtime via World tab -> "Background image" (flag bgImageId).
local bgArt = create("ImageLabel", {
    Name = "BgArt", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScaleType = Enum.ScaleType.Crop, ImageTransparency = 0.15, ZIndex = -2, Parent = main,
})
create("Frame", { Name = "BgArtTint", Size = UDim2.fromScale(1, 1), BackgroundColor3 = T.bg, BackgroundTransparency = 0.45, BorderSizePixel = 0, ZIndex = -1, Parent = main })
local function applyBgImage(v)
    v = tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if v == "" then bgArt.Image = ""; return end
    if v:match("^https?://") then
        notify("Background image", "Roblox ImageLabels can't load arbitrary web URLs -- upload it as a Decal/Image asset and use that asset id instead.", 5)
        return
    end
    local id = v:match("^rbxassetid://%d+$") and v or (v:match("^%d+$") and ("rbxassetid://" .. v) or nil)
    if not id then
        notify("Background image", "That doesn't look like an asset id. Use a number (e.g. 14569428377) or rbxassetid://<id>.", 4)
        return
    end
    local ok = pcall(function() bgArt.Image = id end)
    if not ok then notify("Background image", "Roblox rejected that content id.", 3) end
end
if F.bgImageId and F.bgImageId ~= "" then applyBgImage(F.bgImageId) end

local panelVisible = false
local function setVisible(v)
    panelVisible = v
    if v then
        main.Visible = true
        tween(main, 0.25, { GroupTransparency = F.uiTransp })
        tween(mainScale, 0.32, { Scale = F.uiScale }, Enum.EasingStyle.Back)
    else
        tween(main, 0.2, { GroupTransparency = 1 })
        tween(mainScale, 0.2, { Scale = 0.94 * F.uiScale })
        task.delay(0.22, function()
            if not panelVisible then
                main.Visible = false
            end
        end)
    end
end

-- sidebar
local side = create("Frame", { Size = UDim2.fromOffset(SIDE_W, WIN_H), BackgroundColor3 = T.side, BorderSizePixel = 0, Parent = main })
local logo = mkText(side, "Jiion npc zen", 17, Color3.new(1, 1, 1), Enum.Font.GothamBlack)
logo.Position = UDim2.fromOffset(18, 14); logo.Size = UDim2.new(1, -24, 0, 34)
local logoGrad = create("UIGradient", { Parent = logo })
bindAccent(function(c) logoGrad.Color = ColorSequence.new(c, c:Lerp(Color3.new(1, 1, 1), 0.45)) end)
local tagline = mkText(side, "npc aimbot / esp / tools", 11, T.sub)
tagline.Position = UDim2.fromOffset(19, 46); tagline.Size = UDim2.new(1, -24, 0, 14)

-- the tab column scrolls once there are more tabs than fit (x = 0 stays inside the clip so the indicator bar shows)
local tabScroll = create("ScrollingFrame", {
    Position = UDim2.fromOffset(0, 78), Size = UDim2.new(1, 0, 1, -130), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScrollBarThickness = 0, CanvasSize = UDim2.new(), ScrollingDirection = Enum.ScrollingDirection.Y,
    ElasticBehavior = Enum.ElasticBehavior.Never, Parent = side,
})
local tabList = create("Frame", { Position = UDim2.fromOffset(10, 0), Size = UDim2.new(1, -20, 1, 0), BackgroundTransparency = 1, Parent = tabScroll })
local indicator = create("Frame", { Size = UDim2.fromOffset(3, 20), Position = UDim2.fromOffset(-10, 7), BorderSizePixel = 0, Parent = tabList })
corner(indicator, 2)
bindAccent(function(c) indicator.BackgroundColor3 = c end)

local hint = mkText(side, "", 11, T.sub)
hint.AnchorPoint = Vector2.new(0, 1); hint.Position = UDim2.new(0, 19, 1, -12); hint.Size = UDim2.new(1, -24, 0, 14)

-- header + pages
local header = create("Frame", { Position = UDim2.fromOffset(SIDE_W, 0), Size = UDim2.new(1, -SIDE_W, 0, 52), BackgroundTransparency = 1, Parent = main })
local headerTitle = mkText(header, "", 17, T.text, Enum.Font.GothamBold)
headerTitle.Position = UDim2.fromOffset(18, 0); headerTitle.Size = UDim2.new(1, -70, 1, 0)
local closeBtn = create("TextButton", {
    AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(28, 28),
    BackgroundColor3 = T.elev, AutoButtonColor = false, Text = "x", Font = Enum.Font.GothamBold, TextSize = 14,
    TextColor3 = T.sub, Parent = header,
})
corner(closeBtn, 8)
closeBtn.MouseEnter:Connect(function() tween(closeBtn, 0.15, { BackgroundColor3 = Color3.fromRGB(190, 50, 70), TextColor3 = Color3.new(1, 1, 1) }) end)
closeBtn.MouseLeave:Connect(function() tween(closeBtn, 0.15, { BackgroundColor3 = T.elev, TextColor3 = T.sub }) end)
closeBtn.MouseButton1Click:Connect(function() setVisible(false) end)

local pagesHolder = create("Frame", {
    Position = UDim2.fromOffset(SIDE_W, 52), Size = UDim2.new(1, -SIDE_W, 1, -52), BackgroundTransparency = 1, ClipsDescendants = true, Parent = main,
})

-- dragging
local function makeDraggable(handle, target)
    local dragging, dragStart, startPos = false, nil, nil
    handle.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging, dragStart, startPos = true, input.Position, target.Position
            local c
            c = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    dragging = false
                    c:Disconnect()
                end
            end)
        end
    end)
    Janitor.add(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - dragStart
            tween(target, 0.06, { Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y) }, Enum.EasingStyle.Linear)
        end
    end))
end
makeDraggable(header, main)
makeDraggable(side, main)

-- tabs
local Tab = {}
Tab.__index = Tab
local tabs, currentTab = {}, nil

local function selectTab(tab)
    if currentTab == tab then return end
    local prev = currentTab
    currentTab = tab
    for _, t in ipairs(tabs) do
        local active = (t == tab)
        tween(t.lbl, 0.2, { TextColor3 = active and T.text or T.sub })
        tween(t.btn, 0.2, { BackgroundTransparency = active and 0 or 1 })
    end
    tween(indicator, 0.3, { Position = UDim2.fromOffset(-10, (tab.index - 1) * 38 + 7) }, Enum.EasingStyle.Quart)
    do -- keep the chosen tab inside the scrolling column (WIN_H - 130 is the column height)
        local top, bottom, view = (tab.index - 1) * 38, (tab.index - 1) * 38 + 34, WIN_H - 130
        local cp = tabScroll.CanvasPosition.Y
        if top < cp then
            tabScroll.CanvasPosition = Vector2.new(0, top)
        elseif bottom > cp + view then
            tabScroll.CanvasPosition = Vector2.new(0, bottom - view)
        end
    end
    headerTitle.Text = tab.name
    if prev then
        local pp = prev.page
        tween(pp, 0.12, { GroupTransparency = 1 })
        task.delay(0.12, function() if currentTab ~= prev then pp.Visible = false end end)
    end
    tab.page.Visible = true
    tab.page.Position = UDim2.fromOffset(0, 10)
    tab.page.GroupTransparency = 1
    tween(tab.page, 0.28, { GroupTransparency = 0, Position = UDim2.fromOffset(0, 0) }, Enum.EasingStyle.Quart)
end

local function addTab(name)
    local index = #tabs + 1
    local btn = create("TextButton", {
        Name = name, Size = UDim2.new(1, 0, 0, 34), Position = UDim2.fromOffset(0, (index - 1) * 38),
        BackgroundColor3 = T.elev, BackgroundTransparency = 1, AutoButtonColor = false, Text = "", Parent = tabList,
    })
    corner(btn, 8)
    local lbl = mkText(btn, name, 14, T.sub)
    lbl.Position = UDim2.fromOffset(14, 0); lbl.Size = UDim2.new(1, -16, 1, 0)
    local page = create("CanvasGroup", {
        Name = name, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, GroupTransparency = 1, Visible = false, Parent = pagesHolder,
    })
    local scroll = create("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = page,
    })
    create("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = scroll })
    create("UIPadding", {
        PaddingTop = UDim.new(0, 4), PaddingLeft = UDim.new(0, 14), PaddingRight = UDim.new(0, 18), PaddingBottom = UDim.new(0, 14), Parent = scroll,
    })
    bindAccent(function(c) scroll.ScrollBarImageColor3 = c end)
    local tab = setmetatable({ name = name, index = index, btn = btn, lbl = lbl, page = page, scroll = scroll, order = 0 }, Tab)
    tabs[index] = tab
    tabScroll.CanvasSize = UDim2.fromOffset(0, index * 38)
    btn.MouseButton1Click:Connect(function() selectTab(tab) end)
    btn.MouseEnter:Connect(function() if currentTab ~= tab then tween(btn, 0.15, { BackgroundTransparency = 0.6 }) end end)
    btn.MouseLeave:Connect(function() if currentTab ~= tab then tween(btn, 0.15, { BackgroundTransparency = 1 }) end end)
    return tab
end

function Tab:_row(h)
    self.order = self.order + 1
    local r = create("Frame", { Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = self.order, Parent = self.scroll })
    corner(r, 8)
    r.MouseEnter:Connect(function() tween(r, 0.15, { BackgroundColor3 = T.hover }) end)
    r.MouseLeave:Connect(function() tween(r, 0.15, { BackgroundColor3 = T.elev }) end)
    return r
end

local function rowLabel(r, text)
    local l = mkText(r, text, 13, T.text)
    l.Position = UDim2.fromOffset(12, 0)
    l.Size = UDim2.new(1, -150, 0, ROW)
    l.TextTruncate = Enum.TextTruncate.AtEnd
    return l
end

function Tab:Section(title)
    self.order = self.order + 1
    local l = mkText(self.scroll, string.upper(title), 11, accent, Enum.Font.GothamBold)
    l.Size = UDim2.new(1, 0, 0, 24)
    l.LayoutOrder = self.order
    create("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingTop = UDim.new(0, 8), Parent = l })
    bindAccent(function(c) l.TextColor3 = c end)
end

function Tab:Label(text)
    local r = self:_row(28)
    local l = mkText(r, text, 12, T.sub)
    l.Position = UDim2.fromOffset(12, 0); l.Size = UDim2.new(1, -24, 1, 0)
    return l
end

-- an auto-sizing container for rows that are added while the script runs (the NPC types list)
function Tab:Holder()
    self.order = self.order + 1
    local h = create("Frame", {
        Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1,
        BorderSizePixel = 0, LayoutOrder = self.order, Parent = self.scroll,
    })
    create("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = h })
    return h
end

function Tab:Toggle(o)
    local r = self:_row(ROW)
    rowLabel(r, o.name)
    local sw = create("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -12, 0.5, 0), Size = UDim2.fromOffset(40, 20), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = r })
    corner(sw, 10)
    local knob = create("Frame", { Size = UDim2.fromOffset(14, 14), Position = UDim2.fromOffset(3, 3), BackgroundColor3 = T.sub, BorderSizePixel = 0, Parent = sw })
    corner(knob, 7)
    local btn = create("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", Parent = r })
    local function render()
        local v = F[o.flag]
        tween(sw, 0.18, { BackgroundColor3 = v and accent or T.elev2 })
        tween(knob, 0.18, { Position = v and UDim2.fromOffset(23, 3) or UDim2.fromOffset(3, 3), BackgroundColor3 = v and Color3.new(1, 1, 1) or T.sub })
    end
    local function set(v)
        F[o.flag] = v and true or false
        render()
        if o.callback then pcall(o.callback, F[o.flag]) end
    end
    Setters[o.flag] = function(v) if type(v) == "boolean" then set(v) end end
    btn.MouseButton1Click:Connect(function() set(not F[o.flag]) end)
    bindAccent(render)
end

function Tab:Slider(o)
    local step = o.step or 1
    local decimals = (step >= 1) and 0 or ((step < 0.1) and 2 or 1)
    local function fmt(v)
        if decimals == 0 then return string.format("%d", math.floor(v + 0.5)) .. (o.suffix or "") end
        return string.format("%." .. decimals .. "f", v) .. (o.suffix or "")
    end
    local rowH = TOUCH and 58 or 48
    local trackY = TOUCH and 42 or 34
    local hitY = TOUCH and 22 or 26
    local knobSz = TOUCH and 18 or 12
    local r = self:_row(rowH)
    local title = mkText(r, o.name, 13, T.text)
    title.Position = UDim2.fromOffset(12, 6); title.Size = UDim2.new(1, -90, 0, 18)
    title.TextTruncate = Enum.TextTruncate.AtEnd
    local valueLbl = mkText(r, "", 12, accent, Enum.Font.GothamBold, Enum.TextXAlignment.Right)
    valueLbl.Position = UDim2.new(1, -92, 0, 6); valueLbl.Size = UDim2.fromOffset(80, 18)
    bindAccent(function(c) valueLbl.TextColor3 = c end)
    local track = create("Frame", { Position = UDim2.new(0, 12, 0, trackY), Size = UDim2.new(1, -24, 0, 6), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = r })
    corner(track, 3)
    local fill = create("Frame", { Size = UDim2.fromScale(0, 1), BorderSizePixel = 0, Parent = track })
    corner(fill, 3)
    bindAccent(function(c) fill.BackgroundColor3 = c end)
    local knob = create("Frame", { Size = UDim2.fromOffset(knobSz, knobSz), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, ZIndex = 2, Parent = track })
    corner(knob, knobSz / 2)
    local function set(v, fire)
        v = clamp(roundTo(v, step), o.min, o.max)
        F[o.flag] = v
        local a = (v - o.min) / (o.max - o.min)
        tween(fill, 0.08, { Size = UDim2.fromScale(a, 1) })
        tween(knob, 0.08, { Position = UDim2.fromScale(a, 0.5) })
        valueLbl.Text = fmt(v)
        if fire and o.callback then pcall(o.callback, v) end
    end
    Setters[o.flag] = function(v) if type(v) == "number" then set(v, true) end end
    local hit = create("TextButton", { Position = UDim2.new(0, 6, 0, hitY), Size = UDim2.new(1, -12, 0, rowH - hitY), BackgroundTransparency = 1, Text = "", Parent = r })
    local scroll = self.scroll
    local dragging = false
    local function fromX(x)
        local a = clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
        set(o.min + a * (o.max - o.min), true)
    end
    hit.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            scroll.ScrollingEnabled = false -- a sideways drag must not scroll the page
            fromX(input.Position.X)
        end
    end)
    Janitor.add(UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            fromX(input.Position.X)
        end
    end))
    Janitor.add(UserInputService.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            if dragging then
                dragging = false
                scroll.ScrollingEnabled = true
            end
        end
    end))
    set(F[o.flag], false)
end

function Tab:Dropdown(o)
    local n = #o.options
    local r = self:_row(ROW)
    r.ClipsDescendants = true
    rowLabel(r, o.name)
    local chev = mkText(r, ">", 13, T.sub, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
    chev.AnchorPoint = Vector2.new(1, 0); chev.Position = UDim2.new(1, -10, 0, 0); chev.Size = UDim2.fromOffset(14, ROW)
    local hdrSwatch
    if o.swatch then
        hdrSwatch = create("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -30, 0, ROW / 2), Size = UDim2.fromOffset(12, 12), BorderSizePixel = 0, Parent = r })
        corner(hdrSwatch, 6)
    end
    local val = mkText(r, "", 12, accent, Enum.Font.GothamBold, Enum.TextXAlignment.Right)
    val.AnchorPoint = Vector2.new(1, 0)
    val.Position = UDim2.new(1, o.swatch and -48 or -30, 0, 0)
    val.Size = UDim2.fromOffset(150, ROW)
    local list = create("Frame", { Position = UDim2.fromOffset(0, ROW), Size = UDim2.new(1, 0, 0, n * ITEM), BackgroundTransparency = 1, Parent = r })
    create("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Parent = list })
    local items = {}
    local open = false
    local function setOpen(v)
        open = v
        tween(r, 0.24, { Size = UDim2.new(1, 0, 0, v and (ROW + n * ITEM + 6) or ROW) }, Enum.EasingStyle.Quart)
        tween(chev, 0.24, { Rotation = v and 90 or 0 })
    end
    local function render()
        local cur = F[o.flag]
        val.Text = tostring(cur)
        if hdrSwatch then hdrSwatch.BackgroundColor3 = pal(cur) end
        for _, it in ipairs(items) do it.label.TextColor3 = (it.opt == cur) and accent or T.sub end
    end
    local function set(v)
        F[o.flag] = v
        render()
        if o.callback then pcall(o.callback, v) end
    end
    for i, opt in ipairs(o.options) do
        local b = create("TextButton", { Size = UDim2.new(1, 0, 0, ITEM), BackgroundColor3 = T.elev2, BackgroundTransparency = 1, AutoButtonColor = false, Text = "", LayoutOrder = i, Parent = list })
        local l = mkText(b, opt, 13, T.sub)
        l.Position = UDim2.fromOffset(14, 0); l.Size = UDim2.new(1, -40, 1, 0)
        if o.swatch then
            local sw = create("Frame", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -14, 0.5, 0), Size = UDim2.fromOffset(10, 10), BackgroundColor3 = pal(opt), BorderSizePixel = 0, Parent = b })
            corner(sw, 5)
        end
        b.MouseEnter:Connect(function() tween(b, 0.12, { BackgroundTransparency = 0.4 }) end)
        b.MouseLeave:Connect(function() tween(b, 0.12, { BackgroundTransparency = 1 }) end)
        b.MouseButton1Click:Connect(function() set(opt); setOpen(false) end)
        items[i] = { label = l, opt = opt }
    end
    local hdr = create("TextButton", { Size = UDim2.new(1, 0, 0, ROW), BackgroundTransparency = 1, Text = "", Parent = r })
    hdr.MouseButton1Click:Connect(function() setOpen(not open) end)
    Setters[o.flag] = function(v) if table.find(o.options, v) then set(v) end end
    bindAccent(render)
end

function Tab:Keybind(o)
    local r = self:_row(ROW)
    rowLabel(r, o.name)
    local btn = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(112, 22),
        BackgroundColor3 = T.elev2, AutoButtonColor = false, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = T.text, Text = "", Parent = r,
    })
    corner(btn, 6)
    local listening, conn = false, nil
    local function render()
        local b = F[o.flag]
        btn.Text = listening and "press a key..." or ((b.kind == "None") and "None" or b.name)
    end
    local function assign(v)
        F[o.flag] = v
        render()
        if o.callback then pcall(o.callback, v) end
    end
    Setters[o.flag] = function(v)
        if type(v) == "table" and type(v.kind) == "string" and type(v.name) == "string" then
            assign({ kind = v.kind, name = v.name })
        end
    end
    btn.MouseButton1Click:Connect(function()
        if listening then return end
        listening = true
        render()
        task.delay(0.12, function()
            if not listening then return end
            conn = UserInputService.InputBegan:Connect(function(input)
                local nb
                if input.UserInputType == Enum.UserInputType.Keyboard then
                    if input.KeyCode == Enum.KeyCode.Escape then
                        nb = { kind = "None", name = "None" }
                    else
                        nb = { kind = "Key", name = input.KeyCode.Name }
                    end
                elseif input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.MouseButton2
                    or input.UserInputType == Enum.UserInputType.MouseButton3 then
                    nb = { kind = "Mouse", name = input.UserInputType.Name }
                end
                if nb then
                    conn:Disconnect()
                    conn = nil
                    listening = false
                    assign(nb)
                end
            end)
            Janitor.add(conn)
        end)
    end)
    render()
end

function Tab:Button(o)
    local r = self:_row(ROW)
    local b = create("TextButton", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = o.name, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = T.text, Parent = r,
    })
    b.MouseButton1Click:Connect(function()
        tween(r, 0.08, { BackgroundColor3 = accent })
        task.delay(0.1, function() tween(r, 0.25, { BackgroundColor3 = T.elev }) end)
        if o.callback then pcall(o.callback) end
    end)
end

function Tab:Input(o)
    local r = self:_row(ROW)
    local lbl = rowLabel(r, o.name)
    lbl.Size = UDim2.new(1, -176, 0, ROW)
    local box = create("TextBox", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(160, ROW - 12),
        BackgroundColor3 = T.elev2, Font = Enum.Font.GothamMedium, TextSize = 12, TextColor3 = T.text,
        PlaceholderText = o.placeholder or "", PlaceholderColor3 = T.sub, Text = F[o.flag], ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = r,
    })
    corner(box, 6)
    create("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = box })
    local function set(v)
        F[o.flag] = v
        box.Text = v
        if o.callback then pcall(o.callback, v) end
    end
    Setters[o.flag] = function(v) if type(v) == "string" then set(v) end end
    box.FocusLost:Connect(function() set(box.Text) end)
end

------------------------------------------------------------------------------------------------
-- Config
------------------------------------------------------------------------------------------------
local CONFIG_DIR = "JiionNpcZen"
local AUTOLOAD_PATH = CONFIG_DIR .. "/autoload.txt"
local SLOTS = { "Default", "Slot 1", "Slot 2", "Slot 3", "Slot 4" }
local NOSAVE = { cfgSlot = true, cfgAutoLoad = true, uiMoveButtons = true, bringHold = true, vxSearch = true, vxFavOnly = true, cfgName = true, cfgGame = true, cfgOnlyHere = true, cfgAutoHere = true } -- session flags, never written to a slot
local applyButtonPositions -- assigned in the floating-button section

local function slotPath(slot)
    if slot == "Default" then return CONFIG_DIR .. "/config.json" end -- same file the single-slot version used
    return CONFIG_DIR .. "/slot_" .. (tostring(slot):match("%d+") or "0") .. ".json"
end

local function snapshot()
    local t = {}
    for k, v in pairs(F) do
        if not NOSAVE[k] then t[k] = (type(v) == "table") and cloneTable(v) or v end
    end
    return t
end

local function applyData(data)
    for k, v in pairs(data) do
        if not NOSAVE[k] and F[k] ~= nil and type(F[k]) == type(v) and Setters[k] then pcall(Setters[k], v) end
    end
    if type(data.btnPos) == "table" and applyButtonPositions then applyButtonPositions(data.btnPos) end
end

local function ensureDir()
    pcall(function()
        if type(makefolder) == "function" and type(isfolder) == "function" and not isfolder(CONFIG_DIR) then makefolder(CONFIG_DIR) end
    end)
end

local function saveSlot(slot)
    if not CAP.files then notify("Config", "writefile / readfile not available in this executor.", 4) return end
    ensureDir()
    local ok, err = pcall(function() writefile(slotPath(slot), HttpService:JSONEncode(snapshot())) end)
    notify("Config", ok and ("Saved " .. slot) or ("Save failed: " .. tostring(err)), 3)
end

local function loadSlot(slot, quiet)
    if not CAP.files then
        if not quiet then notify("Config", "writefile / readfile not available in this executor.", 4) end
        return false
    end
    local okE, exists = pcall(isfile, slotPath(slot))
    if not (okE and exists) then
        if not quiet then notify("Config", slot .. " is empty.", 3) end
        return false
    end
    local ok, data = pcall(function() return HttpService:JSONDecode(readfile(slotPath(slot))) end)
    if not ok or type(data) ~= "table" then
        notify("Config", slot .. " is unreadable.", 3)
        return false
    end
    applyData(data)
    if not quiet then notify("Config", "Loaded " .. slot, 2) end
    return true
end

local function deleteSlot(slot)
    if not (CAP.files and CAP.delfile) then notify("Config", "delfile not available in this executor.", 3) return end
    local p = slotPath(slot)
    local okE, exists = pcall(isfile, p)
    if okE and exists then
        pcall(delfile, p)
        notify("Config", "Deleted " .. slot, 3)
    else
        notify("Config", slot .. " is already empty.", 3)
    end
end

local function exportConfig()
    if not CAP.setclip then notify("Config", "setclipboard not available in this executor.", 3) return end
    local ok = pcall(setclipboard, HttpService:JSONEncode(snapshot()))
    notify("Config", ok and "Copied to clipboard." or "Copy failed.", 3)
end

local function importConfig()
    if not CAP.getclip then notify("Config", "getclipboard not available - use a slot instead.", 4) return end
    local ok, txt = pcall(getclipboard)
    local okD, data = pcall(function() return HttpService:JSONDecode(txt) end)
    if not (ok and okD and type(data) == "table") then notify("Config", "Clipboard does not hold a config.", 3) return end
    applyData(data)
    notify("Config", "Imported from clipboard.", 3)
end

local function resetAll()
    applyData(DEFAULTS)
    notify("Config", "Reset to defaults.", 3)
end

local function writeAutoload()
    if not CAP.files then return end
    ensureDir()
    if F.cfgAutoLoad then
        pcall(writefile, AUTOLOAD_PATH, F.cfgSlot)
    else
        local okE, exists = pcall(isfile, AUTOLOAD_PATH)
        if okE and exists then
            if CAP.delfile then pcall(delfile, AUTOLOAD_PATH) else pcall(writefile, AUTOLOAD_PATH, "") end
        end
    end
end

------------------------------------------------------------------------------------------------
-- Config library: named saves tagged with the game they were made in, so one script serves every game.
-- Files: JiionNpcZen/library/<name>_<placeId>.json, listed in library/index.json (no listfiles needed).
-- The same name can exist once per game. "Auto-load in this game" remembers one config per PlaceId.
------------------------------------------------------------------------------------------------
do
local L = { items = {}, auto = {}, current = nil, gameName = "", placeId = tostring(game.PlaceId), gameId = tostring(game.GameId) }
Pl.lib = L
L.dir = CONFIG_DIR .. "/library"
L.indexPath = L.dir .. "/index.json"
L.refresh = function() end -- replaced by the Configs tab

local function trim(s) return (tostring(s):gsub("^%s+", ""):gsub("%s+$", "")) end

local function ensureLibDir()
    ensureDir()
    pcall(function()
        if type(makefolder) == "function" and type(isfolder) == "function" and not isfolder(L.dir) then makefolder(L.dir) end
    end)
end

L.readIndex = function()
    L.items, L.auto = {}, {}
    if not CAP.files then return end
    local okE, ex = pcall(isfile, L.indexPath)
    if not (okE and ex) then return end
    local ok, data = pcall(function() return HttpService:JSONDecode(readfile(L.indexPath)) end)
    if not (ok and type(data) == "table") then return end
    if type(data.items) == "table" then
        for id, it in pairs(data.items) do
            if type(id) == "string" and type(it) == "table" and type(it.name) == "string" then
                L.items[id] = { name = it.name, game = tostring(it.game or ""), placeId = tostring(it.placeId or ""), saved = tonumber(it.saved) or 0 }
            end
        end
    end
    if type(data.auto) == "table" then
        for pid, id in pairs(data.auto) do
            if type(id) == "string" then L.auto[tostring(pid)] = id end
        end
    end
end

L.writeIndex = function()
    if not CAP.files then return end
    ensureLibDir()
    pcall(function() writefile(L.indexPath, HttpService:JSONEncode({ v = 1, items = L.items, auto = L.auto })) end)
end

-- file id for a name in this game; a different name that slugs the same gets a numeric suffix
L.idFor = function(name)
    local s = string.lower(name)
    s = (s:gsub("[^%w_%-]+", "_"))
    s = (s:gsub("^_+", ""))
    s = (s:gsub("_+$", ""))
    if s == "" then s = "config" end
    local base = s .. "_" .. L.placeId
    local id, n = base, 1
    while L.items[id] and L.items[id].name ~= name do
        n = n + 1
        id = base .. "_" .. n
    end
    return id
end

L.save = function(name)
    if not CAP.files then notify("Configs", "writefile / readfile not available in this executor.", 4) return end
    name = trim(name)
    if name == "" then notify("Configs", "Type a config name first.", 3) return end
    if #name > 40 then name = string.sub(name, 1, 40) end
    ensureLibDir()
    local id = L.idFor(name)
    local label = trim(F.cfgGame)
    if label == "" then label = (L.gameName ~= "") and L.gameName or ("Place " .. L.placeId) end
    local payload = { v = 1, name = name, game = label, placeId = L.placeId, gameId = L.gameId, saved = os.time(), data = snapshot() }
    local ok, err = pcall(function() writefile(L.dir .. "/" .. id .. ".json", HttpService:JSONEncode(payload)) end)
    if not ok then notify("Configs", "Save failed: " .. tostring(err), 4) return end
    local existed = L.items[id] ~= nil
    L.items[id] = { name = name, game = label, placeId = L.placeId, saved = payload.saved }
    L.current = id
    if F.cfgAutoHere then L.auto[L.placeId] = id end
    L.writeIndex()
    L.refresh()
    notify("Configs", (existed and "Overwrote " or "Saved ") .. name .. "  (" .. label .. ")", 3)
end

L.load = function(id, quiet)
    if not CAP.files then
        if not quiet then notify("Configs", "writefile / readfile not available in this executor.", 4) end
        return false
    end
    local path = L.dir .. "/" .. id .. ".json"
    local okE, ex = pcall(isfile, path)
    if not (okE and ex) then
        if not quiet then notify("Configs", "That config file is missing.", 3) end
        return false
    end
    local ok, p = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
    if not (ok and type(p) == "table" and type(p.data) == "table") then
        notify("Configs", "That config is unreadable.", 3)
        return false
    end
    applyData(p.data)
    L.current = id
    if F.cfgAutoHere then
        L.auto[L.placeId] = id
        L.writeIndex()
    end
    L.refresh()
    if not quiet then
        local other = tostring(p.placeId or "") ~= L.placeId
        notify("Configs", "Loaded " .. tostring(p.name or id) .. (other and ("  (saved in " .. tostring(p.game or "another game") .. ")") or ""), 3)
    end
    return true
end

L.delete = function(id)
    local it = L.items[id]
    if not it then return end
    if CAP.files and CAP.delfile then pcall(delfile, L.dir .. "/" .. id .. ".json") end
    L.items[id] = nil
    for pid, aid in pairs(L.auto) do
        if aid == id then L.auto[pid] = nil end
    end
    if L.current == id then L.current = nil end
    L.writeIndex()
    if F.cfgAutoHere and not L.auto[L.placeId] and Setters.cfgAutoHere then Setters.cfgAutoHere(false) end
    L.refresh()
    notify("Configs", "Deleted " .. it.name, 3)
end

L.onAuto = function(on)
    if not CAP.files then return end
    if on then
        if not (L.current and L.items[L.current]) then
            notify("Configs", "Save or load a config first, then switch this on.", 4)
            if Setters.cfgAutoHere then Setters.cfgAutoHere(false) end
            return
        end
        L.auto[L.placeId] = L.current
    else
        L.auto[L.placeId] = nil
    end
    L.writeIndex()
end
end

------------------------------------------------------------------------------------------------
-- Pages
------------------------------------------------------------------------------------------------
local ONOFF_ORIGIN = { "Screen Center", "Custom" }

------------------------------------------------------------------------------------------------
-- Home tab: NexusHub-style dashboard. Every control here drives a flag/function that already
-- exists above (Setters, Social, saveSlot) -- nothing here is a second copy of game state.
------------------------------------------------------------------------------------------------
do -- scoped so its ~28 helper locals free their registers once this block ends (see register-limit note below)
local home = addTab("Home")

local function homeCard(h)
    home.order = home.order + 1
    local c = create("Frame", { Size = UDim2.new(1, 0, 0, h), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = home.order, Parent = home.scroll })
    corner(c, 14)
    stroke(c, T.stroke, 1)
    return c
end

-- Welcome card: avatar + name + live player count / session clock
local welcome = homeCard(96)
local avatar = create("ImageLabel", { Position = UDim2.fromOffset(14, 14), Size = UDim2.fromOffset(68, 68), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = welcome })
corner(avatar, 34)
local avatarRing = stroke(avatar, accent, 2)
bindAccent(function(c) avatarRing.Color = c end)
do
    local ok, content = pcall(function()
        return Players:GetUserThumbnailAsync(lp.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size180x180)
    end)
    if ok then avatar.Image = content end -- nuu, if this errors on your executor the circle just stays blank, nothing else breaks
end
local hello = mkText(welcome, "Welcome back,", 13, T.sub, Enum.Font.GothamMedium)
hello.Position = UDim2.fromOffset(94, 12); hello.Size = UDim2.new(1, -110, 0, 16)
local uname = mkText(welcome, lp.DisplayName, 20, T.text, Enum.Font.GothamBlack)
uname.Position = UDim2.fromOffset(94, 30); uname.Size = UDim2.new(1, -110, 0, 26)
local sessionLbl = mkText(welcome, "Players: -   Place: " .. tostring(game.PlaceId) .. "   Session: 00:00:00", 12, T.sub, Enum.Font.Code)
sessionLbl.Position = UDim2.fromOffset(94, 60); sessionLbl.Size = UDim2.new(1, -110, 0, 18)
local homeStartClock = os.clock()
Janitor.add(RunService.Heartbeat:Connect(guard("homeClock", function()
    if not welcome.Parent then return end
    local el = math.floor(os.clock() - homeStartClock)
    sessionLbl.Text = string.format("Players: %d   Place: %s   Session: %02d:%02d:%02d",
        #Players:GetPlayers(), tostring(game.PlaceId), math.floor(el / 3600), math.floor(el % 3600 / 60), el % 60)
end)))

-- Quick actions: the 4 slots map onto real features already in this script, not stubs
local qa = homeCard(64)
local function qaBtn(i, label, onClick)
    local b = create("TextButton", {
        Position = UDim2.new(i / 4, 6, 0, 10), Size = UDim2.new(1 / 4, -12, 0, 44),
        BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = label, Font = Enum.Font.GothamBold,
        TextSize = 12, TextColor3 = T.text, Parent = qa,
    })
    corner(b, 10)
    b.MouseEnter:Connect(function() tween(b, 0.12, { BackgroundColor3 = T.hover }) end)
    b.MouseLeave:Connect(function() tween(b, 0.12, { BackgroundColor3 = T.elev2 }) end)
    b.MouseButton1Click:Connect(onClick)
    return b
end
qaBtn(0, "Toggle Aim", function()
    Setters.aimEnabled(not F.aimEnabled)
    notify("Quick action", "Aim " .. (F.aimEnabled and "enabled" or "disabled"), 2)
end)
qaBtn(1, "Reset Character", function()
    local ok = pcall(function() lp:LoadCharacter() end)
    notify("Quick action", ok and "Character reset." or "Reset failed.", 2)
end)
qaBtn(2, "Copy Game ID", function() Social.copy(tostring(game.PlaceId), "Game ID copied.") end)
qaBtn(3, "Rejoin Server", function()
    local TeleportService = game:GetService("TeleportService")
    local ok = pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, lp) end)
    if not ok then notify("Rejoin", "Teleport request failed.", 3) end
end)

-- Movement card: real WalkSpeed / JumpPower hack flags, not new state
local SPEED_MIN, SPEED_MAX, SPEED_STEP = 8, 200, 2
local JUMP_MIN, JUMP_MAX, JUMP_STEP = 20, 300, 5
local mvCard = homeCard(96)
local mvTitle = mkText(mvCard, "Movement", 13, T.text, Enum.Font.GothamBold)
mvTitle.Position = UDim2.fromOffset(14, 10); mvTitle.Size = UDim2.fromOffset(120, 18)
local function stepRow(y, label, get, set, lo, hi, step)
    local r = create("Frame", { Position = UDim2.fromOffset(14, y), Size = UDim2.new(1, -28, 0, 26), BackgroundTransparency = 1, Parent = mvCard })
    local lbl = mkText(r, label, 12, T.sub, Enum.Font.GothamMedium); lbl.Size = UDim2.fromOffset(90, 26)
    local val = mkText(r, tostring(get()), 13, T.text, Enum.Font.GothamBold, Enum.TextXAlignment.Center)
    val.Position = UDim2.fromOffset(96, 0); val.Size = UDim2.fromOffset(50, 26)
    local function mkStep(x, d, txt)
        local b = create("TextButton", {
            Position = UDim2.new(1, x, 0, 0), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = T.elev2,
            AutoButtonColor = false, Text = txt, Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = T.text, Parent = r,
        })
        corner(b, 8)
        b.MouseButton1Click:Connect(function()
            set(clamp(get() + d, lo, hi))
            val.Text = tostring(get())
        end)
    end
    mkStep(-60, -step, "-")
    mkStep(-30, step, "+")
    return val
end
stepRow(32, "WalkSpeed", function() return F.speedValue end, function(v)
    Setters.speedValue(v)
    if not F.speedEnabled then Setters.speedEnabled(true) end
end, SPEED_MIN, SPEED_MAX, SPEED_STEP)
stepRow(60, "JumpPower", function() return F.jumpPower end, function(v)
    Setters.jumpPower(v)
    if not F.jumpEnabled then Setters.jumpEnabled(true) end
end, JUMP_MIN, JUMP_MAX, JUMP_STEP)

-- Console: routes to the same Setters as the rest of the panel, nothing new is invented here
local consoleCard = homeCard(150)
mkText(consoleCard, "Console", 13, T.text, Enum.Font.GothamBold).Position = UDim2.fromOffset(14, 10)
local consoleLog = create("ScrollingFrame", {
    Position = UDim2.fromOffset(14, 32), Size = UDim2.new(1, -28, 0, 76), BackgroundColor3 = T.elev2, BorderSizePixel = 0,
    ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = consoleCard,
})
corner(consoleLog, 8)
create("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder, Parent = consoleLog })
create("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingTop = UDim.new(0, 6), Parent = consoleLog })
local consoleOrder = 0
local function consoleLine(text, color)
    consoleOrder = consoleOrder + 1
    local l = mkText(consoleLog, text, 12, color or T.sub, Enum.Font.Code)
    l.Size = UDim2.new(1, -16, 0, 16); l.LayoutOrder = consoleOrder; l.TextWrapped = true
end
local consoleBox = create("TextBox", {
    Position = UDim2.fromOffset(14, 114), Size = UDim2.new(1, -28, 0, 28), BackgroundColor3 = T.elev2, BorderSizePixel = 0,
    Text = "", PlaceholderText = "/help, /speed <n>, /jump <n>, /fov <n>, /clear",
    TextColor3 = T.text, PlaceholderColor3 = T.sub, Font = Enum.Font.Code, TextSize = 12, ClearTextOnFocus = false, Parent = consoleCard,
})
corner(consoleBox, 8)
local function runConsole(raw)
    local text = raw:lower()
    if text == "/help" then
        consoleLine("commands: /speed <n>, /jump <n>, /fov <n>, /clear, /reset")
    elseif text == "/clear" then
        for _, c in ipairs(consoleLog:GetChildren()) do if c:IsA("TextLabel") then c:Destroy() end end
    elseif text == "/reset" then
        Setters.speedValue(16); Setters.jumpPower(50); consoleLine("speed/jump reset to 16 / 50", accent)
    elseif text:sub(1, 6) == "/speed" then
        local n = tonumber(text:match("%d+"))
        if n then Setters.speedValue(clamp(n, SPEED_MIN, SPEED_MAX)); Setters.speedEnabled(true); consoleLine("WalkSpeed -> " .. n, accent) end
    elseif text:sub(1, 5) == "/jump" then
        local n = tonumber(text:match("%d+"))
        if n then Setters.jumpPower(clamp(n, JUMP_MIN, JUMP_MAX)); Setters.jumpEnabled(true); consoleLine("JumpPower -> " .. n, accent) end
    elseif text:sub(1, 4) == "/fov" then
        local n = tonumber(text:match("%d+"))
        if n then Setters.camFov(clamp(n, 40, 120)); Setters.camFovEnabled(true); consoleLine("FOV -> " .. n, accent) end
    else
        consoleLine("unknown command, type /help", Color3.fromRGB(251, 191, 36))
    end
end
consoleBox.FocusLost:Connect(function(enter)
    if enter and consoleBox.Text ~= "" then runConsole(consoleBox.Text); consoleBox.Text = "" end
end)
consoleLine("Nexus console ready. Type /help for commands.", accent)

-- Visuals card: Fullbright + FOV are real flags; Hide UI and Custom Crosshair are small new
-- additions (StarterGui core toggle and a plain Drawing/Frame dot) with no persistence yet
local visCard = homeCard(130)
mkText(visCard, "Visuals", 13, T.text, Enum.Font.GothamBold).Position = UDim2.fromOffset(14, 10)
local function homeToggle(y, label, get, set)
    local r = create("TextButton", {
        Position = UDim2.fromOffset(14, y), Size = UDim2.new(1, -28, 0, 26), BackgroundColor3 = get() and accent or T.elev2,
        AutoButtonColor = false, Text = label .. (get() and ": ON" or ": OFF"), Font = Enum.Font.GothamMedium,
        TextSize = 12, TextColor3 = T.text, Parent = visCard,
    })
    corner(r, 99)
    r.MouseButton1Click:Connect(function()
        set(not get())
        r.BackgroundColor3 = get() and accent or T.elev2
        r.Text = label .. (get() and ": ON" or ": OFF")
    end)
    return r
end
homeToggle(32, "Fullbright", function() return F.fullbright end, function(v) Setters.fullbright(v) end)

local StarterGui = game:GetService("StarterGui")
local hideUiOn = false
homeToggle(62, "Hide UI", function() return hideUiOn end, function(v)
    hideUiOn = v
    pcall(function() StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, not v) end)
end)

local crosshairDot = create("Frame", {
    Name = "NexusCrosshair", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(6, 6), BackgroundColor3 = accent, BorderSizePixel = 0, Visible = false, Parent = gui,
})
corner(crosshairDot, 99)
bindAccent(function(c) crosshairDot.BackgroundColor3 = c end)
homeToggle(92, "Custom Crosshair", function() return crosshairDot.Visible end, function(v) crosshairDot.Visible = v end)

-- Customization card: reuses the real accent + panel-transparency + config-slot system
local custCard = homeCard(114)
mkText(custCard, "Customization", 13, T.text, Enum.Font.GothamBold).Position = UDim2.fromOffset(14, 10)
for i, key in ipairs({ "Violet", "Rose", "Cyan", "White" }) do
    local sw = create("TextButton", {
        Position = UDim2.fromOffset(14 + (i - 1) * 30, 34), Size = UDim2.fromOffset(22, 22),
        BackgroundColor3 = pal(key), AutoButtonColor = false, Text = "", Parent = custCard,
    })
    corner(sw, 99)
    stroke(sw, Color3.new(1, 1, 1), 1.5, 0.35)
    sw.MouseButton1Click:Connect(function() Setters.uiAccent(key) end)
end
local saveBtn = create("TextButton", {
    Position = UDim2.fromOffset(14, 68), Size = UDim2.new(1, -28, 0, 30), BackgroundColor3 = T.elev2,
    AutoButtonColor = false, Text = "Save Settings", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = T.text, Parent = custCard,
})
corner(saveBtn, 10)
saveBtn.MouseButton1Click:Connect(function()
    saveSlot(F.cfgSlot)
    notify("Config", "Saved to slot " .. F.cfgSlot .. ".", 2.5)
end)
end -- end Home tab do-block

local npc = addTab("NPC")
local npcLbl = {}
npc:Section("Targets")
npc:Toggle({ name = "Target NPCs (Humanoid models)", flag = "tgtNPCs" })
npc:Label("Real players have their own tabs: Players, Player Aim, Player ESP.")
npc:Input({ name = "Only these names", flag = "npcOnlyNames", placeholder = "zombie, guard" })
npc:Input({ name = "Ignore these names", flag = "npcIgnoreNames", placeholder = "shop, pet" })
npc:Label("Names match any part of the model or display name.")
npc:Slider({ name = "Min max-health (0 = off)", flag = "npcMinMaxHp", min = 0, max = 5000, step = 10 })
npc:Slider({ name = "Max max-health (0 = off)", flag = "npcMaxMaxHp", min = 0, max = 50000, step = 50 })
npc:Section("Bosses")
npc:Toggle({ name = "Detect bosses by max health", flag = "npcBossEnabled" })
npc:Slider({ name = "Boss threshold (uncalibrated)", flag = "npcBossHealth", min = 50, max = 50000, step = 50, suffix = " hp" })
npc:Toggle({ name = "Aim at bosses first", flag = "aimBossFirst" })
npc:Toggle({ name = "[BOSS] tag in ESP", flag = "espBossTag" })
npc:Dropdown({ name = "Boss color", flag = "colBoss", options = PALETTE_ORDER, swatch = true })
npc:Section("Radar")
npc:Toggle({ name = "Nearest NPC readout (top of screen)", flag = "npcHud" })
npc:Toggle({ name = "Highlight nearest NPC", flag = "espNearestHi" })
npc:Dropdown({ name = "Nearest color", flag = "colNearest", options = PALETTE_ORDER, swatch = true })
npc:Toggle({ name = "Proximity alert", flag = "npcAlert" })
npc:Slider({ name = "Alert distance", flag = "npcAlertDist", min = 10, max = 500, step = 5, suffix = " studs" })
npc:Slider({ name = "Draw only the nearest N NPCs", flag = "npcMaxTracked", min = 5, max = 150, step = 5 })
npc:Section("Live")
npcLbl.count = npc:Label("Tracked: 0   Bosses: 0")
npcLbl.nearest = npc:Label("Nearest: none")
npc:Button({ name = "Rescan workspace for NPCs", callback = function()
    scanWorkspace()
    notify("NPC scan", "Rescanning the workspace...", 2)
end })

do
npc:Section("NPC types")
local typeInfo = npc:Label("No NPC types seen yet.")
npc:Label("Each kind gets its own ESP and AIM switch.")
npc:Dropdown({ name = "Shortcuts change", flag = "typeScope", options = { "ESP + AIM", "AIM", "ESP" } })
npc:Button({ name = "ONLY the type at crosshair", callback = function() Types.onlyAtCrosshair() end })
npc:Button({ name = "SKIP the type at crosshair", callback = function() Types.skipAtCrosshair() end })
npc:Button({ name = "ALL types back on", callback = function() Types.reset() end })
npc:Slider({ name = "Crosshair pick radius", flag = "typePickRadius", min = 20, max = 400, step = 5, suffix = " px" })
npc:Toggle({ name = "Floating ONLY / SKIP / ALL buttons", flag = "typeButtons" })
npc:Toggle({ name = "New types start with ESP on", flag = "typeEspDefault", callback = function() Types.refreshRows() end })
npc:Toggle({ name = "New types start with AIM on", flag = "typeAimDefault", callback = function() Types.refreshRows() end })
npc:Button({ name = "Forget types with none alive", callback = function() Types.forget() end })
local typeHolder = npc:Holder()

local function paintPill(b, on)
    b.BackgroundColor3 = on and accent or T.elev2
    b.TextColor3 = on and Color3.new(1, 1, 1) or T.sub
end

Types.onAdd = function(rec)
    local rowH = TOUCH and 46 or 38
    local r = create("Frame", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = T.elev, BorderSizePixel = 0, Parent = typeHolder })
    corner(r, 8)
    local nameL = mkText(r, rec.key, 13, T.text)
    nameL.Position = UDim2.fromOffset(12, 4); nameL.Size = UDim2.new(1, -146, 0, 18)
    nameL.TextTruncate = Enum.TextTruncate.AtEnd
    local subL = mkText(r, "", 11, T.sub)
    subL.Position = UDim2.fromOffset(12, rowH - 18); subL.Size = UDim2.new(1, -146, 0, 14)
    local function pill(label, xRight, setName, defName)
        local b = create("TextButton", {
            AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -xRight, 0.5, 0), Size = UDim2.fromOffset(52, rowH - 14),
            BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = label, Font = Enum.Font.GothamBold,
            TextSize = 12, TextColor3 = T.sub, Parent = r,
        })
        corner(b, 6)
        b.MouseButton1Click:Connect(function()
            local map = F[setName] -- re-read: a config load replaces the table
            map[rec.key] = not typeEnabled(map, F[defName], rec.key)
            Types.refreshRows()
        end)
        return b
    end
    rec.row, rec.nameL, rec.subL = r, nameL, subL
    rec.espBtn = pill("ESP", 66, "typeEsp", "typeEspDefault")
    rec.aimBtn = pill("AIM", 10, "typeAim", "typeAimDefault")
    Types.refreshRows()
end

Types.refreshRows = function()
    local n = #Types.list
    local info = (n == 0) and "No NPC types seen yet. Get near some NPCs or rescan." or (n .. " NPC types seen.")
    if typeInfo.Text ~= info then typeInfo.Text = info end
    for _, rec in ipairs(Types.list) do
        if rec.row and rec.row.Parent then
            local alive = rec.count > 0
            local sub = alive and (rec.count .. " alive") or "none alive"
            if rec.shownSub ~= sub then rec.shownSub = sub; rec.subL.Text = sub end
            if rec.shownAlive ~= alive then
                rec.shownAlive = alive
                rec.nameL.TextColor3 = alive and T.text or T.sub
            end
            local esp = typeEnabled(F.typeEsp, F.typeEspDefault, rec.key)
            local aim = typeEnabled(F.typeAim, F.typeAimDefault, rec.key)
            if rec.shownEsp ~= esp or rec.shownAcc ~= accent then rec.shownEsp = esp; paintPill(rec.espBtn, esp) end
            if rec.shownAim ~= aim or rec.shownAcc ~= accent then rec.shownAim = aim; paintPill(rec.aimBtn, aim) end
            rec.shownAcc = accent
        end
    end
end
for _, rec in ipairs(Types.list) do Types.onAdd(rec) end
Types.sort()
end

npc:Section("Bring NPCs to me")
npc:Label("Client-side move. It only holds, and others only see it, if the server lets you own their physics.")
npc:Dropdown({ name = "Which NPCs", flag = "bringMode", options = { "Nearest N", "All in range", "At crosshair" } })
npc:Slider({ name = "How many (Nearest N)", flag = "bringCount", min = 1, max = 20, step = 1 })
npc:Slider({ name = "Search range", flag = "bringRange", min = 20, max = 1000, step = 10, suffix = " studs" })
npc:Toggle({ name = "Bosses only", flag = "bringBossOnly" })
npc:Slider({ name = "Distance in front of me", flag = "bringDist", min = 3, max = 40, step = 1, suffix = " studs" })
npc:Slider({ name = "Height offset", flag = "bringHeight", min = -5, max = 10, step = 0.5, suffix = " studs" })
npc:Toggle({ name = "Spread them in an arc", flag = "bringSpread" })
npc:Toggle({ name = "Make them face me", flag = "bringFace" })
npc:Toggle({ name = "Zero their velocity", flag = "bringZeroVel" })
npc:Toggle({ name = "Ask for physics ownership (executor)", flag = "bringOwner" })
npc:Button({ name = "Bring NPCs now", callback = function() Pl.bringOnce(false) end })
npc:Toggle({ name = "Keep pulling (hold)", flag = "bringHold" })
npc:Slider({ name = "Pulls per second (hold)", flag = "bringRate", min = 1, max = 30, step = 1 })

local aim = addTab("Aimbot")
local aimBtn
aim:Section("General")
aim:Label("NPC aimbot. Players: see Player Aim (same AIM button).")
aim:Toggle({ name = "Enabled", flag = "aimEnabled" })
aim:Dropdown({ name = "Activation", flag = "aimMode", options = { "Hold", "Toggle", "Always" } })
aim:Toggle({ name = "Only with a Tool equipped", flag = "aimNeedTool" })
aim:Dropdown({ name = "Hitbox", flag = "aimHitbox", options = { "Head", "Torso", "Center", "Closest Part", "Head > Torso" } })
aim:Dropdown({ name = "Priority", flag = "aimPriority", options = { "Closest to Origin", "Closest Distance", "Lowest Health", "Highest Health", "Highest Max Health" } })
aim:Section("Aim button")
aim:Toggle({ name = "Show AIM button", flag = "aimBtnShow" })
aim:Slider({ name = "Button size", flag = "aimBtnSize", min = 44, max = 120, step = 2, suffix = " px", callback = function(v)
    if aimBtn then aimBtn.Size = UDim2.fromOffset(v, v) end
end })
aim:Label("Move the buttons from Settings > Touch controls")
aim:Section("Targeting")
aim:Toggle({ name = "Wall check (sees through glass)", flag = "aimWallCheck" })
aim:Toggle({ name = "Ignore ForceField targets", flag = "aimIgnoreFF" })
aim:Toggle({ name = "Sticky target (stay until it dies)", flag = "aimSticky" })
aim:Toggle({ name = "Ignore friends (players only)", flag = "aimIgnoreFriends" })
aim:Slider({ name = "Max distance", flag = "aimMaxDist", min = 50, max = 5000, step = 50, suffix = " studs" })
aim:Section("Smoothing")
aim:Slider({ name = "Strength (100 = instant)", flag = "aimStrength", min = 1, max = 100, step = 1, suffix = "%" })
aim:Slider({ name = "Max turn speed (0 = off)", flag = "aimMaxTurn", min = 0, max = 1440, step = 30, suffix = " deg/s" })
aim:Slider({ name = "Deadzone", flag = "aimDeadzone", min = 0, max = 5, step = 0.1, suffix = " deg" })
aim:Section("Prediction")
aim:Toggle({ name = "Velocity prediction", flag = "aimPredict" })
aim:Dropdown({ name = "Prediction mode", flag = "aimPredictMode", options = { "Fixed time", "Projectile speed" } })
aim:Slider({ name = "Fixed lead time (uncalibrated)", flag = "aimPredictTime", min = 0, max = 0.5, step = 0.01, suffix = " s" })
aim:Slider({ name = "Projectile speed (uncalibrated)", flag = "aimBulletSpeed", min = 50, max = 2000, step = 10, suffix = " studs/s" })
aim:Toggle({ name = "Drop compensation (Projectile mode)", flag = "aimDropComp" })
aim:Section("Auto-fire")
aim:Toggle({ name = "Auto-fire equipped Tool", flag = "trigEnabled" })
aim:Toggle({ name = "Only while aiming", flag = "trigOnlyAiming" })
aim:Slider({ name = "Trigger radius", flag = "trigRadius", min = 5, max = 150, step = 1, suffix = " px" })
aim:Slider({ name = "Fire delay", flag = "trigDelay", min = 0.03, max = 1, step = 0.01, suffix = " s" })
aim:Section("FOV")
aim:Toggle({ name = "Show FOV circle", flag = "fovShow" })
aim:Dropdown({ name = "FOV origin", flag = "fovOrigin", options = ONOFF_ORIGIN })
aim:Slider({ name = "Calibration X offset", flag = "fovOffX", min = -400, max = 400, step = 5, suffix = " px" })
aim:Slider({ name = "Calibration Y offset", flag = "fovOffY", min = -400, max = 400, step = 5, suffix = " px" })
aim:Label("Offset now always nudges the circle (not just in Custom mode) -- use it to dial out a fixed screen drift like yours.")
aim:Slider({ name = "FOV radius", flag = "fovRadius", min = 10, max = 800, step = 5, suffix = " px" })
aim:Toggle({ name = "Filled circle", flag = "fovFilled" })
aim:Toggle({ name = "Snapline to target", flag = "aimSnapline" })
aim:Dropdown({ name = "FOV / snapline color", flag = "fovColor", options = PALETTE_ORDER, swatch = true })

local esp = addTab("ESP")
esp:Section("Detection")
esp:Label("NPC ESP. Players: see Player ESP.")
esp:Toggle({ name = "Enabled", flag = "espEnabled" })
esp:Slider({ name = "Max distance", flag = "espMaxDist", min = 100, max = 10000, step = 100, suffix = " studs" })
esp:Slider({ name = "Text size", flag = "espTextSize", min = 9, max = 22, step = 1 })
esp:Section("Boxes")
esp:Toggle({ name = "Boxes", flag = "espBox" })
esp:Dropdown({ name = "Box mode", flag = "npcBoxMode", options = { "Bounding box", "Rig" } })
esp:Dropdown({ name = "Box style", flag = "espBoxStyle", options = { "Box", "Corners" } })
esp:Toggle({ name = "Filled box", flag = "espBoxFill" })
esp:Slider({ name = "Rig box width ratio (uncalibrated)", flag = "espBoxWidth", min = 0.3, max = 1, step = 0.05 })
esp:Section("Information")
esp:Toggle({ name = "Names", flag = "espName" })
esp:Toggle({ name = "Distance", flag = "espDist" })
esp:Toggle({ name = "Health bar", flag = "espHealthBar" })
esp:Toggle({ name = "Health numbers (hp / max)", flag = "espHealthText" })
esp:Toggle({ name = "Held tool", flag = "espTool" })
esp:Section("Extras")
esp:Toggle({ name = "Tracers", flag = "espTracer" })
esp:Dropdown({ name = "Tracer origin", flag = "espTracerOrigin", options = { "Bottom", "Center", "Cursor" } })
esp:Toggle({ name = "Skeleton (R6 / R15 rigs)", flag = "espSkeleton" })
esp:Toggle({ name = "Head dot", flag = "espHeadDot" })
esp:Toggle({ name = "Off-screen arrows", flag = "espArrows" })
esp:Slider({ name = "Arrow radius", flag = "espArrowRadius", min = 60, max = 500, step = 10, suffix = " px" })
esp:Toggle({ name = "Visibility check (recolor)", flag = "espVisCheck" })
esp:Section("Chams")
esp:Toggle({ name = "Chams (Highlight)", flag = "espChams" })
esp:Toggle({ name = "Through walls", flag = "espChamsWalls" })
esp:Slider({ name = "Fill transparency", flag = "espChamsFill", min = 0, max = 1, step = 0.05 })
esp:Section("Colors")
esp:Dropdown({ name = "NPC / enemy", flag = "colEnemy", options = PALETTE_ORDER, swatch = true })
esp:Dropdown({ name = "Teammate (players)", flag = "colAlly", options = PALETTE_ORDER, swatch = true })
esp:Dropdown({ name = "Visible", flag = "colVisible", options = PALETTE_ORDER, swatch = true })

-- Players / Player Aim / Player ESP tabs (flags are the p* keys defined next to F)
Pl.buildTabs = function()
    local PRIORITY_OPTS = { "Closest to Origin", "Closest Distance", "Lowest Health", "Highest Health", "Highest Max Health" }
    local HITBOX_OPTS = { "Head", "Torso", "Center", "Closest Part", "Head > Torso" }

    local pt = addTab("Players")
    pt:Section("Targets")
    pt:Toggle({ name = "Target real players (aim + ESP)", flag = "tgtPlayers" })
    pt:Toggle({ name = "Mark friends (tag + color)", flag = "pEspFriendTag" })
    pt:Label("Player aim and ESP have their own tabs; NPC tabs stay for NPCs.")
    pt:Section("Team detection")
    pt:Label("Auto: custom attribute, then Roblox Teams, then team color, then common team attributes.")
    pt:Input({ name = "Custom team attribute (optional)", flag = "pTeamAttr", placeholder = "attribute name, e.g. Team" })
    pt:Section("Live")
    Pl.lbl = { count = pt:Label("Players tracked: 0"), me = pt:Label("Your team: none"), nearest = pt:Label("Nearest: none") }
    pt:Section("Radar")
    pt:Toggle({ name = "Radar (needs the Drawing library)", flag = "pRadar" })
    pt:Slider({ name = "Radar size", flag = "pRadarSize", min = 40, max = 140, step = 5, suffix = " px" })
    pt:Slider({ name = "Radar range", flag = "pRadarRange", min = 30, max = 1000, step = 10, suffix = " studs" })
    pt:Dropdown({ name = "Radar corner", flag = "pRadarCorner", options = { "Top right", "Top left", "Bottom right", "Bottom left" } })
    pt:Toggle({ name = "Rotate with camera", flag = "pRadarRotate" })
    pt:Section("Colors")
    pt:Dropdown({ name = "Aim target (lock)", flag = "colLock", options = PALETTE_ORDER, swatch = true })
    pt:Dropdown({ name = "Friend", flag = "colFriend", options = PALETTE_ORDER, swatch = true })
    pt:Label("Enemy / teammate / visible colors are on the ESP tab (shared with NPCs).")

    local pa = addTab("Player Aim")
    pa:Section("General")
    pa:Toggle({ name = "Enabled", flag = "pAimEnabled" })
    pa:Label("Uses the AIM button and activation mode from the Aimbot tab.")
    pa:Dropdown({ name = "Hitbox", flag = "pAimHitbox", options = HITBOX_OPTS })
    pa:Dropdown({ name = "Priority", flag = "pAimPriority", options = PRIORITY_OPTS })
    pa:Dropdown({ name = "Aim axis", flag = "pAimAxis", options = { "Both", "Horizontal", "Vertical" } })
    pa:Slider({ name = "Ignore targets below (0 = off)", flag = "pAimMinHp", min = 0, max = 500, step = 5, suffix = " hp" })
    pa:Section("Targeting")
    pa:Toggle({ name = "Team check (see Players tab if it misses)", flag = "pAimTeamCheck" })
    pa:Toggle({ name = "Wall check (sees through glass)", flag = "pAimWallCheck" })
    pa:Toggle({ name = "Ignore ForceField targets", flag = "pAimIgnoreFF" })
    pa:Toggle({ name = "Ignore friends", flag = "pAimIgnoreFriends" })
    pa:Toggle({ name = "Sticky target (stay until it dies)", flag = "pAimSticky" })
    pa:Slider({ name = "Max distance", flag = "pAimMaxDist", min = 50, max = 5000, step = 50, suffix = " studs" })
    pa:Section("Smoothing")
    pa:Slider({ name = "Strength (100 = instant)", flag = "pAimStrength", min = 1, max = 100, step = 1, suffix = "%" })
    pa:Slider({ name = "Max turn speed (0 = off)", flag = "pAimMaxTurn", min = 0, max = 1440, step = 30, suffix = " deg/s" })
    pa:Slider({ name = "Deadzone", flag = "pAimDeadzone", min = 0, max = 5, step = 0.1, suffix = " deg" })
    pa:Section("Prediction")
    pa:Toggle({ name = "Velocity prediction", flag = "pAimPredict" })
    pa:Dropdown({ name = "Prediction mode", flag = "pAimPredictMode", options = { "Fixed time", "Projectile speed" } })
    pa:Slider({ name = "Fixed lead time (uncalibrated)", flag = "pAimPredictTime", min = 0, max = 0.5, step = 0.01, suffix = " s" })
    pa:Slider({ name = "Projectile speed (uncalibrated)", flag = "pAimBulletSpeed", min = 50, max = 2000, step = 10, suffix = " studs/s" })
    pa:Toggle({ name = "Drop compensation (Projectile mode)", flag = "pAimDropComp" })
    pa:Section("Lock feedback")
    pa:Toggle({ name = "Mark locked target (color + ring)", flag = "pLockMarker" })
    pa:Toggle({ name = "Snapline to target", flag = "pAimSnapline" })
    pa:Section("FOV circle")
    pa:Label("The circle origin is shared with the Aimbot tab (FOV origin).")
    pa:Toggle({ name = "Show FOV circle", flag = "pFovShow" })
    pa:Toggle({ name = "Only while aiming", flag = "pFovOnlyAiming" })
    pa:Slider({ name = "FOV radius", flag = "pFovRadius", min = 10, max = 800, step = 5, suffix = " px" })
    pa:Slider({ name = "Line thickness", flag = "pFovThick", min = 1, max = 6, step = 0.5, suffix = " px" })
    pa:Slider({ name = "Smoothness (sides)", flag = "pFovSides", min = 8, max = 128, step = 4 })
    pa:Toggle({ name = "Filled circle", flag = "pFovFilled" })
    pa:Slider({ name = "Fill opacity", flag = "pFovFillAlpha", min = 0.05, max = 1, step = 0.05 })
    pa:Dropdown({ name = "Circle / snapline color", flag = "pFovColor", options = PALETTE_ORDER, swatch = true })
    pa:Dropdown({ name = "Color while locked", flag = "pFovLockColor", options = PALETTE_ORDER, swatch = true })
    pa:Toggle({ name = "Rainbow circle", flag = "pFovRainbow" })
    pa:Section("Auto-fire")
    pa:Label("Auto-fire (Aimbot tab) also covers players while Target real players is on.")

    local pe = addTab("Player ESP")
    pe:Section("Detection")
    pe:Toggle({ name = "Enabled", flag = "pEspEnabled" })
    pe:Slider({ name = "Max distance", flag = "pEspMaxDist", min = 100, max = 10000, step = 100, suffix = " studs" })
    pe:Slider({ name = "Text size", flag = "pEspTextSize", min = 9, max = 22, step = 1 })
    pe:Dropdown({ name = "Color mode", flag = "pEspColorMode", options = { "Enemy / Ally", "Team color", "Health", "Rainbow" } })
    pe:Section("Boxes")
    pe:Toggle({ name = "Boxes", flag = "pEspBox" })
    pe:Dropdown({ name = "Box style", flag = "pEspBoxStyle", options = { "Box", "Corners", "3D Box" } })
    pe:Dropdown({ name = "Box mode (2D styles)", flag = "pBoxMode", options = { "Rig", "Bounding box" } })
    pe:Slider({ name = "Line thickness", flag = "pBoxThick", min = 1, max = 4, step = 0.5, suffix = " px" })
    pe:Toggle({ name = "Filled box (2D styles)", flag = "pEspBoxFill" })
    pe:Slider({ name = "Fill opacity", flag = "pBoxFillAlpha", min = 0.05, max = 1, step = 0.05 })
    pe:Slider({ name = "Rig box width ratio (uncalibrated)", flag = "pEspBoxWidth", min = 0.3, max = 1, step = 0.05 })
    pe:Slider({ name = "3D box width (uncalibrated)", flag = "pBox3DWidth", min = 1, max = 8, step = 0.5, suffix = " studs" })
    pe:Slider({ name = "3D box depth (uncalibrated)", flag = "pBox3DDepth", min = 0.5, max = 6, step = 0.5, suffix = " studs" })
    pe:Section("Information")
    pe:Toggle({ name = "Names", flag = "pEspName" })
    pe:Dropdown({ name = "Name shown", flag = "pNameMode", options = { "Username", "Display name", "Both" } })
    pe:Toggle({ name = "Distance", flag = "pEspDist" })
    pe:Toggle({ name = "Health bar", flag = "pEspHealthBar" })
    pe:Dropdown({ name = "Health bar side", flag = "pHpBarSide", options = { "Left", "Right" } })
    pe:Toggle({ name = "Health numbers (hp / max)", flag = "pEspHealthText" })
    pe:Toggle({ name = "Held tool", flag = "pEspTool" })
    pe:Section("Lines and marks")
    pe:Toggle({ name = "Tracers", flag = "pEspTracer" })
    pe:Dropdown({ name = "Tracer origin", flag = "pEspTracerOrigin", options = { "Bottom", "Center", "Cursor", "Top" } })
    pe:Dropdown({ name = "Tracer target", flag = "pTracerTarget", options = { "Feet", "Center", "Head" } })
    pe:Slider({ name = "Tracer thickness", flag = "pTracerThick", min = 1, max = 4, step = 0.5, suffix = " px" })
    pe:Toggle({ name = "Skeleton (R6 / R15 rigs)", flag = "pEspSkeleton" })
    pe:Slider({ name = "Skeleton thickness", flag = "pSkelThick", min = 1, max = 4, step = 0.5, suffix = " px" })
    pe:Toggle({ name = "Head dot", flag = "pEspHeadDot" })
    pe:Slider({ name = "Head dot size", flag = "pHeadDotScale", min = 0.03, max = 0.2, step = 0.01 })
    pe:Toggle({ name = "Filled head dot", flag = "pHeadDotFilled" })
    pe:Toggle({ name = "View direction ray", flag = "pEspLookRay" })
    pe:Slider({ name = "Ray length", flag = "pLookLen", min = 2, max = 30, step = 1, suffix = " studs" })
    pe:Toggle({ name = "Off-screen arrows", flag = "pEspArrows" })
    pe:Slider({ name = "Arrow radius", flag = "pEspArrowRadius", min = 60, max = 500, step = 10, suffix = " px" })
    pe:Toggle({ name = "Visibility check (recolor)", flag = "pEspVisCheck" })
    pe:Section("Chams")
    pe:Toggle({ name = "Chams (Highlight)", flag = "pEspChams" })
    pe:Toggle({ name = "Through walls", flag = "pEspChamsWalls" })
    pe:Slider({ name = "Fill transparency", flag = "pEspChamsFill", min = 0, max = 1, step = 0.05 })
    pe:Section("Team ESP (teammates look different)")
    pe:Dropdown({ name = "Teammates", flag = "pTeamMode", options = { "Hide", "Minimal", "Full" } })
    pe:Label("Minimal = name, health bar and marker. Full = everything above, in the team style below.")
    pe:Dropdown({ name = "Team box style", flag = "pTeamBoxStyle", options = { "Box", "Corners", "3D Box", "Off" } })
    pe:Toggle({ name = "Soft fill on team boxes", flag = "pTeamFill" })
    pe:Dropdown({ name = "Team color mode", flag = "pTeamColorMode", options = { "Ally color", "Team color", "Health" } })
    pe:Dropdown({ name = "Team tag", flag = "pTeamTag", options = { "[ALLY]", "Team name", "Off" } })
    pe:Toggle({ name = "Bobbing marker above name", flag = "pTeamMarker" })
    pe:Toggle({ name = "Ground ring under feet", flag = "pTeamRing" })
    pe:Slider({ name = "Ring radius (uncalibrated)", flag = "pTeamRingRadius", min = 1, max = 6, step = 0.5, suffix = " studs" })
    pe:Toggle({ name = "Tracers to teammates", flag = "pTeamTracer" })
    pe:Dropdown({ name = "Team chams", flag = "pTeamChams", options = { "Off", "Outline", "Fill" } })
    pe:Slider({ name = "Team max distance", flag = "pTeamMaxDist", min = 100, max = 10000, step = 100, suffix = " studs" })
end
Pl.buildTabs()

local mv = addTab("Move")
mv:Section("Noclip")
mv:Toggle({ name = "Noclip (walk through walls)", flag = "noclip" })
mv:Section("Fly")
mv:Toggle({ name = "Fly", flag = "flyEnabled" })
mv:Slider({ name = "Fly speed", flag = "flySpeed", min = 10, max = 300, step = 5, suffix = " studs/s" })
mv:Toggle({ name = "Forward follows camera pitch", flag = "flyPitch" })
mv:Toggle({ name = "Show UP / DOWN buttons", flag = "flyButtons" })
mv:Section("Speed")
mv:Toggle({ name = "Speed", flag = "speedEnabled" })
mv:Dropdown({ name = "Speed mode", flag = "speedMode", options = { "WalkSpeed", "CFrame" } })
mv:Slider({ name = "WalkSpeed value", flag = "speedValue", min = 8, max = 200, step = 2 })
mv:Slider({ name = "CFrame extra speed", flag = "speedBoost", min = 2, max = 120, step = 2, suffix = " studs/s" })
mv:Section("Jump")
mv:Toggle({ name = "Jump power", flag = "jumpEnabled" })
mv:Slider({ name = "Jump power value", flag = "jumpPower", min = 20, max = 300, step = 5 })
mv:Toggle({ name = "Infinite jump (touch jump button)", flag = "infJump" })
mv:Section("Gravity")
mv:Toggle({ name = "Custom gravity", flag = "gravEnabled" })
mv:Slider({ name = "Gravity", flag = "gravValue", min = 0, max = 400, step = 5 })
mv:Section("Limits")
mv:Toggle({ name = "Soft limits (uncalibrated ratios)", flag = "softLimits" })
mv:Label("Caps speed / jump / fly near the game's own values.")

local world = addTab("World")
world:Section("Camera")
world:Toggle({ name = "Custom field of view", flag = "camFovEnabled" })
world:Slider({ name = "Field of view", flag = "camFov", min = 40, max = 120, step = 1, suffix = " deg" })
world:Toggle({ name = "Unlock zoom distance", flag = "zoomEnabled" })
world:Slider({ name = "Max zoom distance", flag = "zoomValue", min = 20, max = 2000, step = 10, suffix = " studs" })
world:Section("Lighting")
world:Toggle({ name = "Fullbright", flag = "fullbright" })
world:Input({ name = "Background image", flag = "bgImageId", placeholder = "asset id or rbxassetid://...", callback = applyBgImage })
world:Section("Session")
world:Toggle({ name = "Anti-AFK (stops the idle kick)", flag = "antiAfk" })
world:Button({ name = "Reset character", callback = function()
    local _, hum = charParts()
    if hum then hum.Health = 0 end
end })
world:Button({ name = "Rejoin this server", callback = function()
    local TeleportService = game:GetService("TeleportService")
    local ok = pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, lp) end)
    if not ok then notify("Rejoin", "Teleport request failed.", 3) end
end })

local function refreshCustom()
    PALETTE.Custom = Color3.fromRGB(F.uiCustomR, F.uiCustomG, F.uiCustomB)
    if F.uiAccent == "Custom" then setAccent(PALETTE.Custom) end
end

------------------------------------------------------------------------------------------------
-- Spectate + Teleport: searchable player roster, selection card, spectate HUD, teleport helpers
-- Everything here uses public Roblox API only; no game-specific offsets.
-- Runs inside its own function so its locals do not count against the main chunk's 200-local limit.
------------------------------------------------------------------------------------------------
function Social.install()
local MAX_HIST = 10
local thumbCache = {}
local viewT, hudT = 0, 0
local HUD_W = math.min(380, math.floor(vpNow.X - 24))

local function rootOf(plr)
    local ch = plr and plr.Character
    if not ch then return nil end
    local r = ch:FindFirstChild("HumanoidRootPart") or ch.PrimaryPart
    if r and r:IsA("BasePart") then return r end
    return nil
end

local function humOf(plr)
    local ch = plr and plr.Character
    return ch and ch:FindFirstChildOfClass("Humanoid") or nil
end

local function myRefPos()
    local _, _, root = charParts()
    if root then return root.Position end
    return camera and camera.CFrame.Position or Vector3.zero
end

local function idKey(plr) return tostring(plr.UserId) end
local function isFav(plr) return F.plFavs[idKey(plr)] == true end
local function livePlayer(plr)
    return plr ~= nil and plr ~= lp and plr.Parent == Players and not Social.gone[plr]
end

local function safeDist(d)
    if d == nil or d ~= d then return math.huge end
    return d
end

-- headshot thumbnails load in the background and are cached by user id
local function loadThumb(userId, img)
    local cached = thumbCache[userId]
    if cached then img.Image = cached return end
    task.spawn(function()
        for _ = 1, 3 do
            local ok, content, ready = pcall(Players.GetUserThumbnailAsync, Players, userId,
                Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size100x100)
            if ok and type(content) == "string" then
                if ready then thumbCache[userId] = content end
                if img.Parent then img.Image = content end
                if ready then return end
            end
            task.wait(1.5)
        end
    end)
end

function Social.copy(text, label)
    if not CAP.setclip then notify("Clipboard", "setclipboard is not available in this executor.", 3) return end
    local ok = pcall(setclipboard, text)
    notify(ok and "Copied" or "Copy failed", ok and label or "setclipboard raised an error.", 2.5)
end

function Social.select(plr)
    Social.sel = plr
    Social.refreshAll()
end

function Social.toggleFav(plr)
    if not plr then return end
    local k = idKey(plr)
    if F.plFavs[k] then F.plFavs[k] = nil else F.plFavs[k] = true end
    Social.refreshAll()
end

------------------------------------------------------------------------------------------------
-- Spectate
------------------------------------------------------------------------------------------------
function Social.release() -- undo "freeze my character"
    local r = Social.frozen
    if r then
        Social.frozen = nil
        if r.Parent then r.Anchored = Social.frozenWas end
    end
end

function Social.syncFreeze()
    local _, _, root = charParts()
    if Social.target ~= nil and F.plFreeze and root then
        if Social.frozen ~= root then
            Social.release()
            Social.frozen, Social.frozenWas = root, root.Anchored
            root.Anchored = true
        end
    else
        Social.release()
    end
end

-- cycling order: the Spectate list as it is currently searched and sorted, else everyone by user id
function Social.order(exclude)
    local out = {}
    for _, p in ipairs(Social.rosters.spec or {}) do
        if p ~= exclude and livePlayer(p) then out[#out + 1] = p end
    end
    if #out == 0 then
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= exclude and livePlayer(p) then out[#out + 1] = p end
        end
        table.sort(out, function(a, b) return a.UserId < b.UserId end)
    end
    return out
end

function Social.watch(plr, quiet)
    if not livePlayer(plr) then
        notify("Spectate", "That player is gone.", 2)
        Social.refreshAll()
        return
    end
    Social.target = plr
    Social.tChar, Social.tHum = nil, nil -- re-resolved every frame, so respawns are followed
    Social.sel = plr
    Social.refreshAll()
    if not quiet then notify("Spectate", "Watching " .. Social.line(plr.Name, plr.DisplayName), 2.5) end
end

function Social.stop(quiet)
    local was = Social.target
    Social.target, Social.tChar, Social.tHum = nil, nil, nil
    Social.release()
    local ch = lp.Character
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    if camera and hum then camera.CameraSubject = hum end
    Social.refreshAll()
    if was and not quiet then notify("Spectate", "Stopped.", 2) end
end

function Social.cycle(dir)
    local order = Social.order(nil)
    if #order == 0 then notify("Spectate", "No other players.", 2) return end
    local idx
    for i, p in ipairs(order) do
        if p == Social.target then idx = i break end
    end
    local pick
    if idx then pick = ((idx - 1 + dir) % #order) + 1 else pick = (dir > 0) and 1 or #order end
    Social.watch(order[pick])
end

function Social.onLeave(p)
    Social.gone[p] = true
    if Social.sel == p then Social.sel = nil end
    if Social.target ~= p then return end
    local nxt = F.plAutoNext and Social.order(p)[1] or nil
    if nxt then
        notify("Spectate", p.Name .. " left", 2)
        Social.watch(nxt, true)
        notify("Spectate", "Now watching " .. Social.line(nxt.Name, nxt.DisplayName), 2.5)
    else
        Social.stop(true)
        notify("Spectate", p.Name .. " left the game.", 3)
    end
end

------------------------------------------------------------------------------------------------
-- Teleport
------------------------------------------------------------------------------------------------
local tpParams = RaycastParams.new()
tpParams.FilterType = Enum.RaycastFilterType.Exclude
tpParams.IgnoreWater = true
tpParams.RespectCanCollide = true

-- spot next to a target root; local offsets: -Z is the target's front, +X its right
function Social.destination(rootCF, mode, dist, height)
    local off = Vector3.zero
    if mode == "Behind" then off = Vector3.new(0, 0, dist)
    elseif mode == "In front" then off = Vector3.new(0, 0, -dist)
    elseif mode == "Beside" then off = Vector3.new(dist, 0, 0)
    elseif mode == "Above" then off = Vector3.new(0, height, 0) end
    return rootCF:PointToWorldSpace(off)
end

-- face the target without tilting; when directly on / above it, copy the target's facing instead
function Social.faceCF(pos, targetPos, targetLook)
    local flat = Vector3.new(targetPos.X, pos.Y, targetPos.Z)
    if (flat - pos).Magnitude < 0.05 then
        local l = Vector3.new(targetLook.X, 0, targetLook.Z)
        if l.Magnitude < 1e-3 then return CFrame.new(pos) end
        return CFrame.lookAt(pos, pos + l)
    end
    return CFrame.lookAt(pos, flat)
end

function Social.destFor(plr, myRoot)
    local troot = rootOf(plr)
    if not troot then return nil, "That player has no character right now." end
    local tcf = troot.CFrame
    local pos = Social.destination(tcf, F.tpMode, F.tpDist, F.tpHeight)
    if pos.X ~= pos.X or pos.Y ~= pos.Y or pos.Z ~= pos.Z then return nil, "Bad target position." end
    if F.tpSafe and F.tpMode ~= "On target" then
        local from = tcf.Position
        local delta = pos - from
        if delta.Magnitude > 0.5 then
            local ignore = {}
            if lp.Character then ignore[#ignore + 1] = lp.Character end
            if plr.Character then ignore[#ignore + 1] = plr.Character end
            tpParams.FilterDescendantsInstances = ignore
            local hit = Workspace:Raycast(from, delta, tpParams)
            if hit then -- a wall is in the way: stop short of it
                local keep = math.max(hit.Distance - math.min(1.5, hit.Distance * 0.5), 0)
                pos = from + delta.Unit * keep
            end
        end
    end
    if pos.Y < Workspace.FallenPartsDestroyHeight + 10 then return nil, "That spot is below the void line." end
    if F.tpFace then return Social.faceCF(pos, tcf.Position, tcf.LookVector) end
    return CFrame.new(pos) * myRoot.CFrame.Rotation
end

local function snapTo(cf)
    local char, _, root = charParts()
    if not root then return false end
    char:PivotTo(cf)
    root.AssemblyLinearVelocity = Vector3.zero
    root.AssemblyAngularVelocity = Vector3.zero
    return true
end

function Social.cancelGlide() Social.glide = nil end

function Social.pushBack(cf)
    Social.hist[#Social.hist + 1] = cf
    if #Social.hist > MAX_HIST then table.remove(Social.hist, 1) end
end

function Social.teleportTo(plr)
    if not livePlayer(plr) then notify("Teleport", "Pick a player first.", 2) return end
    local _, _, root = charParts()
    if not root then notify("Teleport", "Your character is not ready.", 2) return end
    local cf, why = Social.destFor(plr, root)
    if not cf then notify("Teleport", why, 2.5) return end
    Social.cancelGlide()
    Social.pushBack(root.CFrame)
    if F.tpGlide then
        Social.glide = { plr = plr, root = root }
    else
        snapTo(cf)
    end
    notify("Teleport", (F.tpGlide and "Gliding to " or "Teleported to ") .. plr.DisplayName, 2)
    Social.refreshAll()
end

function Social.teleportSelected()
    if not Social.sel then notify("Teleport", "Select a player in the list first.", 2.5) return end
    Social.teleportTo(Social.sel)
end

function Social.back()
    local cf = Social.hist[#Social.hist]
    if not cf then notify("Teleport", "No earlier position saved.", 2) return end
    Social.cancelGlide()
    if snapTo(cf) then
        Social.hist[#Social.hist] = nil
        notify("Teleport", "Back at your earlier spot.", 2)
    else
        notify("Teleport", "Your character is not ready.", 2)
    end
    Social.refreshAll()
end

local function aliveOthers()
    local out, ref = {}, myRefPos()
    for _, p in ipairs(Players:GetPlayers()) do
        if livePlayer(p) then
            local r, h = rootOf(p), humOf(p)
            if r and h and h.Health > 0 then out[#out + 1] = { plr = p, dist = safeDist((r.Position - ref).Magnitude) } end
        end
    end
    return out
end

function Social.teleportNearest()
    local best
    for _, e in ipairs(aliveOthers()) do
        if not best or e.dist < best.dist then best = e end
    end
    if not best then notify("Teleport", "Nobody alive to go to.", 2) return end
    Social.sel = best.plr
    Social.teleportTo(best.plr)
end

function Social.teleportRandom()
    local all = aliveOthers()
    if #all == 0 then notify("Teleport", "Nobody alive to go to.", 2) return end
    local pick = all[math.random(#all)].plr
    Social.sel = pick
    Social.teleportTo(pick)
end

-- smooth mode: fly toward the (moving) destination at a fixed speed instead of snapping
function Social.glideStep(dt)
    local g = Social.glide
    if not g then return end
    local _, _, root = charParts()
    if not root or root ~= g.root or (g.plr and not livePlayer(g.plr)) then Social.glide = nil return end
    local cf = g.cf or Social.destFor(g.plr, root) -- g.cf: a fixed spot from the Spots tab, otherwise a moving player
    if not cf then Social.glide = nil return end
    local cur, goal = root.Position, cf.Position
    local d = (goal - cur).Magnitude
    local stepLen = F.tpGlideSpeed * clamp(dt or 0, 0, 0.1)
    if d <= math.max(stepLen, 1) then
        Social.glide = nil
        snapTo(cf)
    else
        snapTo(CFrame.new(cur + (goal - cur).Unit * stepLen) * root.CFrame.Rotation)
    end
end

------------------------------------------------------------------------------------------------
-- UI helpers
------------------------------------------------------------------------------------------------
-- a horizontal strip of equal-width buttons; bgKey is a theme key looked up live so re-theming keeps working
local function buttonStrip(parent, position, size, specs, bgKey)
    local f = create("Frame", { Position = position, Size = size, BackgroundTransparency = 1, Parent = parent })
    create("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder, Parent = f })
    local n, out = #specs, {}
    for i, s in ipairs(specs) do
        local b = create("TextButton", {
            Size = UDim2.new(1 / n, -(6 * (n - 1)) / n, 1, 0), LayoutOrder = i, BackgroundColor3 = T[bgKey], AutoButtonColor = false,
            Text = s.text, Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = T.text, TextTruncate = Enum.TextTruncate.AtEnd, Parent = f,
        })
        corner(b, 7)
        b.MouseEnter:Connect(function() tween(b, 0.12, { BackgroundColor3 = T.hover }) end)
        b.MouseLeave:Connect(function() tween(b, 0.12, { BackgroundColor3 = T[bgKey] }) end)
        b.MouseButton1Click:Connect(function()
            tween(b, 0.08, { BackgroundColor3 = accent })
            task.delay(0.1, function() if b.Parent then tween(b, 0.25, { BackgroundColor3 = T[bgKey] }) end end)
            if s.cb then pcall(s.cb) end
        end)
        out[i] = b
    end
    return f, out
end

local function tabStrip(tab, specs)
    tab.order = tab.order + 1
    local holder = create("Frame", { Size = UDim2.new(1, 0, 0, ROW), BackgroundTransparency = 1, LayoutOrder = tab.order, Parent = tab.scroll })
    local _, btns = buttonStrip(holder, UDim2.new(), UDim2.fromScale(1, 1), specs, "elev")
    return btns
end

local function paintPill(b, on)
    b.BackgroundColor3 = on and accent or T.elev2
    b.TextColor3 = on and Color3.new(1, 1, 1) or T.sub
end

local function copyText(plr, what)
    if what == "user" then return plr.Name, "Username: " .. plr.Name end
    if what == "nick" then return plr.DisplayName, "Nickname: " .. plr.DisplayName end
    if what == "id" then return tostring(plr.UserId), "User id: " .. plr.UserId end
    return Social.line(plr.Name, plr.DisplayName) .. "  [" .. plr.UserId .. "]", "Name, nickname and id"
end

local function copySel(what)
    local p = Social.sel
    if not p then notify("Copy", "Select a player in the list first.", 2.5) return end
    local text, label = copyText(p, what)
    Social.copy(text, label)
end

------------------------------------------------------------------------------------------------
-- Spectate HUD (draggable)
------------------------------------------------------------------------------------------------
local hud = create("Frame", {
    Name = "SpectateHud", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 64), Size = UDim2.fromOffset(HUD_W, 68),
    BackgroundColor3 = T.elev, BackgroundTransparency = 0.06, BorderSizePixel = 0, Visible = false, Parent = gui,
})
corner(hud, 12)
local hudStroke = stroke(hud, accent, 1.5)
bindAccent(function(c) hudStroke.Color = c end)
local hudImg = create("ImageLabel", { Position = UDim2.fromOffset(10, 9), Size = UDim2.fromOffset(42, 42), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = hud })
corner(hudImg, 21)
local hudName = mkText(hud, "", 14, T.text, Enum.Font.GothamBold)
hudName.Position = UDim2.fromOffset(62, 6); hudName.Size = UDim2.new(1, -62 - 148, 0, 18); hudName.TextTruncate = Enum.TextTruncate.AtEnd
local hudInfo = mkText(hud, "", 11, T.sub)
hudInfo.Position = UDim2.fromOffset(62, 25); hudInfo.Size = UDim2.new(1, -62 - 148, 0, 14); hudInfo.TextTruncate = Enum.TextTruncate.AtEnd
local hudHold = mkText(hud, "", 11, T.sub)
hudHold.Position = UDim2.fromOffset(62, 40); hudHold.Size = UDim2.new(1, -62 - 148, 0, 14); hudHold.TextTruncate = Enum.TextTruncate.AtEnd
local hudTrack = create("Frame", { Position = UDim2.new(0, 10, 1, -9), Size = UDim2.new(1, -20, 0, 4), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = hud })
corner(hudTrack, 2)
local hudFill = create("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(80, 220, 120), BorderSizePixel = 0, Parent = hudTrack })
corner(hudFill, 2)
local hudBtns = create("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -8, 0, 8), Size = UDim2.fromOffset(140, 34), BackgroundTransparency = 1, Parent = hud })
buttonStrip(hudBtns, UDim2.new(), UDim2.fromScale(1, 1), {
    { text = "<", cb = function() Social.cycle(-1) end },
    { text = ">", cb = function() Social.cycle(1) end },
    { text = "TP", cb = function() if Social.target then Social.teleportTo(Social.target) end end },
    { text = "X", cb = function() Social.stop() end },
}, "elev2")
makeDraggable(hud, hud)

function Social.hudStep()
    local t = Social.target
    local show = t ~= nil and F.plHud
    if hud.Visible ~= show then hud.Visible = show end
    if not show then return end
    local now = os.clock()
    if now - hudT < 0.1 then return end
    hudT = now
    if Social.hudId ~= t.UserId then
        Social.hudId = t.UserId
        hudImg.Image = ""
        loadThumb(t.UserId, hudImg)
    end
    local hum = Social.tHum
    local hp, mhp, alive = 0, 100, false
    if hum and hum.Parent then hp, mhp, alive = hum.Health, hum.MaxHealth, true end
    local root = rootOf(t)
    local dist = root and safeDist((root.Position - myRefPos()).Magnitude) or math.huge
    local tool = t.Character and t.Character:FindFirstChildOfClass("Tool")
    hudName.Text = Social.line(t.Name, t.DisplayName)
    hudInfo.Text = alive and string.format("%s   |   %.0f / %.0f hp", Social.fmtDist(dist), hp, mhp) or "respawning..."
    hudHold.Text = tool and ("holding " .. tool.Name) or "holding nothing"
    local frac = (mhp > 0) and clamp(hp / mhp, 0, 1) or 0
    hudFill.Size = UDim2.fromScale(frac, 1)
    hudFill.BackgroundColor3 = Color3.fromRGB(235, 70, 70):Lerp(Color3.fromRGB(80, 220, 120), frac)
end

------------------------------------------------------------------------------------------------
-- Player list view (one per tab): search, selection card, sortable list
------------------------------------------------------------------------------------------------
local function buildView(tab, kind, status)
    local V = { kind = kind, tab = tab, rows = {}, query = "", items = {}, status = status, sortFlag = (kind == "spec") and "specSort" or "tpSort" }

    -- search box
    tab.order = tab.order + 1
    local sr = create("Frame", { Size = UDim2.new(1, 0, 0, ROW), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = tab.order, Parent = tab.scroll })
    corner(sr, 8)
    local box = create("TextBox", {
        Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -52, 1, 0), BackgroundTransparency = 1, Text = "",
        PlaceholderText = "Search user name, nickname or id", PlaceholderColor3 = T.sub, TextColor3 = T.text,
        Font = Enum.Font.GothamMedium, TextSize = 13, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = sr,
    })
    local clear = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(28, ROW - 14),
        BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = "x", Font = Enum.Font.GothamBold, TextSize = 13,
        TextColor3 = T.sub, Visible = false, Parent = sr,
    })
    corner(clear, 6)
    clear.MouseButton1Click:Connect(function() box.Text = "" end)

    -- selection card
    tab.order = tab.order + 1
    local card = create("Frame", { Size = UDim2.new(1, 0, 0, 134), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = tab.order, Parent = tab.scroll })
    corner(card, 10)
    local cardEmpty = mkText(card, "Select a player from the list below.", 12, T.sub, Enum.Font.GothamMedium, Enum.TextXAlignment.Center)
    cardEmpty.Size = UDim2.fromScale(1, 1)
    local cardBody = create("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, Parent = card })
    local cImg = create("ImageLabel", { Position = UDim2.fromOffset(12, 10), Size = UDim2.fromOffset(54, 54), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = cardBody })
    corner(cImg, 27)
    local cName = mkText(cardBody, "", 15, T.text, Enum.Font.GothamBold)
    cName.Position = UDim2.fromOffset(78, 9); cName.Size = UDim2.new(1, -90, 0, 20); cName.TextTruncate = Enum.TextTruncate.AtEnd
    local cUser = mkText(cardBody, "", 12, accent, Enum.Font.GothamMedium)
    cUser.Position = UDim2.fromOffset(78, 30); cUser.Size = UDim2.new(1, -90, 0, 15); cUser.TextTruncate = Enum.TextTruncate.AtEnd
    local cInfo = mkText(cardBody, "", 11, T.sub)
    cInfo.Position = UDim2.fromOffset(78, 47); cInfo.Size = UDim2.new(1, -90, 0, 15); cInfo.TextTruncate = Enum.TextTruncate.AtEnd
    local _, b1 = buttonStrip(cardBody, UDim2.fromOffset(12, 70), UDim2.new(1, -24, 0, 26), {
        { text = "SPECTATE", cb = function()
            local p = Social.sel
            if not p then return end
            if Social.target == p then Social.stop() else Social.watch(p) end
        end },
        { text = "TELEPORT", cb = function() Social.teleportSelected() end },
        { text = "AVATAR", cb = function() Social.copyAvatarOf(Social.sel) end },
        { text = "FAV", cb = function() Social.toggleFav(Social.sel) end },
    }, "elev2")
    buttonStrip(cardBody, UDim2.fromOffset(12, 100), UDim2.new(1, -24, 0, 26), {
        { text = "Copy user", cb = function() copySel("user") end },
        { text = "Copy nick", cb = function() copySel("nick") end },
        { text = "Copy id", cb = function() copySel("id") end },
        { text = "Copy all", cb = function() copySel("all") end },
    }, "elev2")
    local watchBtn, favBtn = b1[1], b1[4]
    bindAccent(function(c) cUser.TextColor3 = c end)

    V.countLbl = tab:Label("")
    V.holder = tab:Holder()

    local rowH = TOUCH and 54 or 48

    local function makeRow(plr)
        local r = create("TextButton", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = T.elev, AutoButtonColor = false, Text = "", BorderSizePixel = 0, Parent = V.holder })
        corner(r, 8)
        local st = stroke(r, accent, 1.5, 1)
        local img = create("ImageLabel", { Position = UDim2.fromOffset(8, (rowH - 36) / 2), Size = UDim2.fromOffset(36, 36), BackgroundColor3 = T.elev2, BorderSizePixel = 0, Parent = r })
        corner(img, 18)
        loadThumb(plr.UserId, img)
        local nameL = mkText(r, plr.DisplayName, 13, T.text, Enum.Font.GothamBold)
        nameL.Position = UDim2.fromOffset(54, 7); nameL.Size = UDim2.new(1, -54 - 122, 0, 18); nameL.TextTruncate = Enum.TextTruncate.AtEnd
        local subL = mkText(r, "", 11, T.sub)
        subL.Position = UDim2.fromOffset(54, rowH - 22); subL.Size = UDim2.new(1, -54 - 122, 0, 14); subL.TextTruncate = Enum.TextTruncate.AtEnd
        local function pill(text, w, xRight, cb)
            local b = create("TextButton", {
                AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -xRight, 0.5, 0), Size = UDim2.fromOffset(w, rowH - 18),
                BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = text, Font = Enum.Font.GothamBold, TextSize = 11,
                TextColor3 = T.sub, Parent = r,
            })
            corner(b, 6)
            b.MouseButton1Click:Connect(function() pcall(cb) end)
            return b
        end
        local favP = pill("FAV", 38, 8, function() Social.toggleFav(plr) end)
        local actP = pill((kind == "spec") and "WATCH" or "TP", 62, 52, function()
            Social.sel = plr
            if kind == "spec" then
                if Social.target == plr then Social.stop() else Social.watch(plr) end
            else
                Social.teleportTo(plr)
            end
        end)
        r.MouseButton1Click:Connect(function() Social.select(plr) end)
        return { frame = r, st = st, nameL = nameL, subL = subL, favP = favP, actP = actP, shown = {} }
    end

    local function refreshCard()
        local p = Social.sel
        if p and not livePlayer(p) then Social.sel, p = nil, nil end
        cardBody.Visible = p ~= nil
        cardEmpty.Visible = p == nil
        if not p then V.cardId = nil return end
        if V.cardId ~= p.UserId then
            V.cardId = p.UserId
            cImg.Image = ""
            loadThumb(p.UserId, cImg)
        end
        cName.Text = p.DisplayName
        cUser.Text = "@" .. p.Name .. "   |   id " .. p.UserId
        local root, hum = rootOf(p), humOf(p)
        local parts = { Social.fmtDist(root and safeDist((root.Position - myRefPos()).Magnitude) or math.huge) }
        if hum then parts[#parts + 1] = string.format("%.0f/%.0f hp", hum.Health, hum.MaxHealth) end
        parts[#parts + 1] = "acct " .. p.AccountAge .. "d"
        if isFriend(p) then parts[#parts + 1] = "friend" end
        if p.Team then parts[#parts + 1] = p.Team.Name end
        cInfo.Text = table.concat(parts, "  |  ")
        local watching = Social.target == p
        watchBtn.Text = watching and "STOP" or "SPECTATE"
        favBtn.Text = isFav(p) and "UNFAV" or "FAV"
    end

    function V.refresh()
        for _, p in ipairs(Players:GetPlayers()) do
            if p ~= lp and not Social.gone[p] and not V.rows[p] then V.rows[p] = makeRow(p) end
        end
        for p, row in pairs(V.rows) do
            if p.Parent ~= Players or Social.gone[p] then
                row.frame:Destroy()
                V.rows[p] = nil
            end
        end

        local ref = myRefPos()
        local items = {}
        for p, row in pairs(V.rows) do
            local lname, ldisp = string.lower(p.Name), string.lower(p.DisplayName)
            local rank = Social.score(V.query, lname, ldisp, p.UserId)
            if rank then
                local root = rootOf(p)
                items[#items + 1] = {
                    plr = p, row = row, rank = rank, lname = lname, ldisp = ldisp, userId = p.UserId, fav = isFav(p),
                    dist = root and safeDist((root.Position - ref).Magnitude) or math.huge,
                }
            elseif row.frame.Visible then
                row.frame.Visible = false
            end
        end
        local mode = F[V.sortFlag]
        table.sort(items, function(a, b) return Social.less(a, b, mode) end)

        local roster = {}
        for i, it in ipairs(items) do
            local p, row = it.plr, it.row
            roster[i] = p
            local f = row.frame
            if not f.Visible then f.Visible = true end
            if f.LayoutOrder ~= i then f.LayoutOrder = i end
            local sh = row.shown
            if sh.name ~= p.DisplayName then sh.name = p.DisplayName; row.nameL.Text = p.DisplayName end
            local hum = humOf(p)
            local sub = "@" .. p.Name .. "  |  " .. Social.fmtDist(it.dist)
            if hum then sub = sub .. string.format("  |  %.0f hp", hum.Health) end
            if sh.sub ~= sub then sh.sub = sub; row.subL.Text = sub end
            local selected = Social.sel == p
            if sh.selected ~= selected or sh.acc ~= accent then
                sh.selected, sh.acc = selected, accent
                row.st.Color = accent
                row.st.Transparency = selected and 0 or 1
            end
            local fav = it.fav
            if sh.fav ~= fav or sh.acc2 ~= accent then sh.fav, sh.acc2 = fav, accent; paintPill(row.favP, fav) end
            local act = (kind == "spec" and Social.target == p)
            local actText = (kind == "spec") and (act and "STOP" or "WATCH") or "TP"
            if sh.act ~= act or sh.acc3 ~= accent then sh.act, sh.acc3 = act, accent; paintPill(row.actP, act or kind == "tp") end
            if sh.actText ~= actText then sh.actText = actText; row.actP.Text = actText end
        end
        V.items = items
        Social.rosters[kind] = roster

        local total = 0
        for _ in pairs(V.rows) do total = total + 1 end
        local cnt = (V.query == "") and (total .. " players") or (#items .. " of " .. total .. " players")
        if V.countLbl.Text ~= cnt then V.countLbl.Text = cnt end

        refreshCard()
        if V.status then
            local s
            if kind == "spec" then
                local t = Social.target
                s = t and ("Spectating " .. Social.line(t.Name, t.DisplayName)) or "Not spectating. Pick a player and press SPECTATE."
            else
                local n = #Social.hist
                s = Social.glide and "Gliding to the target..." or (n .. " earlier position" .. (n == 1 and "" or "s") .. " saved for BACK")
            end
            if V.status.Text ~= s then V.status.Text = s end
        end
    end
    V.safeRefresh = guard("players-" .. kind, V.refresh)

    box:GetPropertyChangedSignal("Text"):Connect(function()
        V.query = Social.norm(box.Text)
        clear.Visible = box.Text ~= ""
        V.safeRefresh()
    end)

    -- copy the shown (searched + sorted) list
    function V.copyList(full)
        if #V.items == 0 then notify("Copy", "The list is empty.", 2) return end
        local lines = {}
        for i, it in ipairs(V.items) do
            lines[i] = full and Social.line(it.plr.Name, it.plr.DisplayName) or it.plr.Name
        end
        Social.copy(table.concat(lines, "\n"), #lines .. (full and " names with nicknames" or " user names"))
    end

    Social.views[#Social.views + 1] = V
    return V
end

Social.refreshAll = function()
    for _, v in ipairs(Social.views) do v.safeRefresh() end
end

------------------------------------------------------------------------------------------------
-- Tabs
------------------------------------------------------------------------------------------------
local specTab = addTab("Spectate")
specTab:Section("Spectate")
local specStatus = specTab:Label("")
local specView = buildView(specTab, "spec", specStatus)
tabStrip(specTab, {
    { text = "< PREV", cb = function() Social.cycle(-1) end },
    { text = "STOP", cb = function() Social.stop() end },
    { text = "NEXT >", cb = function() Social.cycle(1) end },
})
specTab:Section("List tools")
specTab:Dropdown({ name = "Sort list by", flag = "specSort", options = { "Distance", "Display A-Z", "Username A-Z" }, callback = function() Social.refreshAll() end })
tabStrip(specTab, {
    { text = "Copy user names", cb = function() specView.copyList(false) end },
    { text = "Copy names + nicks", cb = function() specView.copyList(true) end },
})
specTab:Section("Spectate options")
specTab:Toggle({ name = "Show spectate bar", flag = "plHud" })
specTab:Toggle({ name = "Switch to next player if target leaves", flag = "plAutoNext" })
specTab:Toggle({ name = "Freeze my character while spectating", flag = "plFreeze" })
specTab:Section("Spectate hotkeys")
specTab:Keybind({ name = "Next player", flag = "keySpecNext" })
specTab:Keybind({ name = "Previous player", flag = "keySpecPrev" })
specTab:Keybind({ name = "Stop spectating", flag = "keySpecStop" })

local tpTab = addTab("Teleport")
tpTab:Section("Teleport")
local tpStatus = tpTab:Label("")
local tpView = buildView(tpTab, "tp", tpStatus)
tabStrip(tpTab, {
    { text = "NEAREST", cb = function() Social.teleportNearest() end },
    { text = "RANDOM", cb = function() Social.teleportRandom() end },
    { text = "BACK", cb = function() Social.back() end },
})
tpTab:Section("List tools")
tpTab:Dropdown({ name = "Sort list by", flag = "tpSort", options = { "Distance", "Display A-Z", "Username A-Z" }, callback = function() Social.refreshAll() end })
tabStrip(tpTab, {
    { text = "Copy user names", cb = function() tpView.copyList(false) end },
    { text = "Copy names + nicks", cb = function() tpView.copyList(true) end },
})
tpTab:Section("Where you land")
tpTab:Dropdown({ name = "Placement", flag = "tpMode", options = { "Behind", "In front", "Beside", "Above", "On target" } })
tpTab:Slider({ name = "Distance from target", flag = "tpDist", min = 1, max = 60, step = 1, suffix = " studs" })
tpTab:Slider({ name = "Height (Above mode)", flag = "tpHeight", min = 2, max = 60, step = 1, suffix = " studs" })
tpTab:Toggle({ name = "Face the target", flag = "tpFace" })
tpTab:Toggle({ name = "Stop short of walls", flag = "tpSafe" })
tpTab:Section("How you travel")
tpTab:Toggle({ name = "Smooth glide instead of instant", flag = "tpGlide" })
tpTab:Slider({ name = "Glide speed", flag = "tpGlideSpeed", min = 20, max = 500, step = 10, suffix = " studs/s" })
tpTab:Toggle({ name = "Floating TP / BACK buttons", flag = "tpButtons" })
tpTab:Section("Teleport hotkeys")
tpTab:Keybind({ name = "Teleport to selected", flag = "keyTpSel" })
tpTab:Keybind({ name = "Back to earlier spot", flag = "keyTpBack" })

------------------------------------------------------------------------------------------------
-- Saved spots: up to 10 named places per game, kept in one file per place. Client side only.
------------------------------------------------------------------------------------------------
local Sp = { list = {}, nextId = 0, max = 10, nameMax = 24, armed = nil, cur = 0 }
Sp.path = CONFIG_DIR .. "/spots_" .. tostring(game.PlaceId) .. ".json"

-- trimmed, single-spaced, no control characters, at most nameMax characters; nil when nothing is left
function Social.cleanSpotName(s)
    if type(s) ~= "string" then return nil end
    s = string.gsub(s, "%c", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.match(s, "^%s*(.-)%s*$")
    local n = utf8.len(s)
    if not n then
        s = string.gsub(s, "[\128-\255]", "?")
        n = #s
    end
    if n > Sp.nameMax then s = string.sub(s, 1, utf8.offset(s, Sp.nameMax + 1) - 1) end
    if s == "" then return nil end
    return s
end

-- first "Spot N" that no saved spot uses yet
function Social.nextSpotName(list)
    local used = {}
    for _, s in ipairs(list) do used[string.lower(s.name)] = true end
    for i = 1, #list + 1 do
        local n = "Spot " .. i
        if not used[string.lower(n)] then return n end
    end
end

-- "2026-12-03 16:53" in the player's local time
function Social.fmtStamp(ts)
    local ok, s = pcall(function() return DateTime.fromUnixTimestamp(ts):FormatLocalTime("YYYY-MM-DD HH:mm", "en-us") end)
    if ok and type(s) == "string" then return s end
    local ok2, s2 = pcall(os.date, "%Y-%m-%d %H:%M", ts)
    return ok2 and s2 or "unknown time"
end

function Social.fmtAgo(now, ts)
    local d = now - ts
    if d < 60 then return "just now" end
    if d < 3600 then return math.floor(d / 60) .. " min ago" end
    if d < 86400 then return math.floor(d / 3600) .. " h ago" end
    return math.floor(d / 86400) .. " d ago"
end

local function finiteIn(v, lim) return type(v) == "number" and v == v and v > -lim and v < lim end

-- file contents -> list of spots (at most `max`), or nil and a reason. Every field is checked before it is trusted.
function Social.decodeSpots(data, max)
    if type(data) ~= "table" or type(data.spots) ~= "table" then return nil, "not a spots file" end
    local out = {}
    for _, s in ipairs(data.spots) do
        if #out >= max then break end
        if type(s) == "table" and finiteIn(s.x, 1e6) and finiteIn(s.y, 1e6) and finiteIn(s.z, 1e6)
            and finiteIn(s.rx, 7) and finiteIn(s.ry, 7) and finiteIn(s.rz, 7) and finiteIn(s.t, 1e11) and s.t >= 0 then
            out[#out + 1] = {
                name = Social.cleanSpotName(s.name) or Social.nextSpotName(out), t = s.t,
                x = s.x, y = s.y, z = s.z, rx = s.rx, ry = s.ry, rz = s.rz,
            }
        end
    end
    return out
end

function Social.encodeSpots(list)
    local out = {}
    for i, s in ipairs(list) do
        out[i] = { name = s.name, t = s.t, x = s.x, y = s.y, z = s.z, rx = s.rx, ry = s.ry, rz = s.rz }
    end
    return { v = 1, spots = out }
end

-- display order. ref = { x, y, z } for "Nearest"; ties fall back to saved order (id)
function Social.sortSpots(list, mode, ref)
    local out = {}
    for i, s in ipairs(list) do out[i] = s end
    local function dist(s) return math.sqrt((s.x - ref.x) ^ 2 + (s.y - ref.y) ^ 2 + (s.z - ref.z) ^ 2) end
    table.sort(out, function(a, b)
        if mode == "Newest first" and a.t ~= b.t then return a.t > b.t end
        if mode == "Name A-Z" then
            local la, lb = string.lower(a.name), string.lower(b.name)
            if la ~= lb then return la < lb end
        end
        if mode == "Nearest" then
            local da, db = dist(a), dist(b)
            if da ~= db then return da < db end
        end
        return a.id < b.id
    end)
    return out
end

function Sp.cf(s) return CFrame.new(s.x, s.y, s.z) * CFrame.fromOrientation(s.rx, s.ry, s.rz) end

function Sp.save()
    if not CAP.files then return false end
    ensureDir()
    local ok, err = pcall(function() writefile(Sp.path, HttpService:JSONEncode(Social.encodeSpots(Sp.list))) end)
    if not ok then notify("Spots", "Could not write the spots file: " .. tostring(err), 4) end
    return ok
end

function Sp.load()
    if not CAP.files then return end
    local okE, exists = pcall(isfile, Sp.path)
    if not (okE and exists) then return end
    local okR, raw = pcall(readfile, Sp.path)
    local list, why
    if okR then
        local okD, data = pcall(function() return HttpService:JSONDecode(raw) end)
        if okD then list, why = Social.decodeSpots(data, Sp.max) else why = tostring(data) end
    else
        why = tostring(raw)
    end
    if not list then
        if okR then pcall(writefile, Sp.path .. ".bad", raw) end
        notify("Spots", "The saved spots file is unreadable (" .. tostring(why) .. "). Starting empty; a copy was kept as .bad", 5)
        return
    end
    for _, s in ipairs(list) do
        Sp.nextId = Sp.nextId + 1
        s.id = Sp.nextId
        Sp.list[#Sp.list + 1] = s
    end
end

function Sp.byId(id)
    for i, s in ipairs(Sp.list) do
        if s.id == id then return s, i end
    end
end

-- the second press within 3 seconds confirms; the first press only arms
function Sp.confirm(key)
    local now = os.clock()
    local a = Sp.armed
    if a and a.key == key and now - a.t < 3 then
        Sp.armed = nil
        return true
    end
    Sp.armed = { key = key, t = now }
    return false
end

function Sp.isArmed(key)
    local a = Sp.armed
    return a ~= nil and a.key == key and os.clock() - a.t < 3
end

-- current position as plain numbers, or nil and a reason
local function spotHere()
    local _, _, root = charParts()
    if not root then return nil, "Your character is not ready." end
    local p = root.Position
    if not (finiteIn(p.X, 1e6) and finiteIn(p.Y, 1e6) and finiteIn(p.Z, 1e6)) then return nil, "Your position looks invalid right now." end
    local rx, ry, rz = root.CFrame:ToOrientation()
    if not (finiteIn(rx, 7) and finiteIn(ry, 7) and finiteIn(rz, 7)) then rx, ry, rz = 0, 0, 0 end
    return { x = p.X, y = p.Y, z = p.Z, rx = rx, ry = ry, rz = rz }
end

function Sp.add(text)
    if #Sp.list >= Sp.max then notify("Spots", "All " .. Sp.max .. " slots are used. Delete one or MOVE one first.", 3) return false end
    local here, why = spotHere()
    if not here then notify("Spots", why, 2.5) return false end
    Sp.nextId = Sp.nextId + 1
    local name = Social.cleanSpotName(text) or Social.nextSpotName(Sp.list)
    here.id, here.name, here.t = Sp.nextId, name, os.time()
    Sp.list[#Sp.list + 1] = here
    local saved = Sp.save()
    notify("Spots", 'Saved "' .. name .. '"  (' .. #Sp.list .. "/" .. Sp.max .. ")" .. (saved and "" or "  (session only)"), 2.5)
    Social.refreshAll()
    return true
end

function Sp.go(s)
    if not s then return false end
    local _, _, root = charParts()
    if not root then notify("Spots", "Your character is not ready.", 2) return false end
    if s.y < Workspace.FallenPartsDestroyHeight + 10 then notify("Spots", "That spot is below the void line.", 3) return false end
    local cf = Sp.cf(s)
    Social.cancelGlide()
    Social.pushBack(root.CFrame)
    if F.tpGlide then
        Social.glide = { cf = cf, root = root }
    else
        snapTo(cf)
    end
    Sp.cur = select(2, Sp.byId(s.id)) or Sp.cur
    notify("Spots", (F.tpGlide and "Gliding to " or "Teleported to ") .. s.name, 2)
    Social.refreshAll()
    return true
end

-- next / previous spot in saved order, wrapping around
function Sp.cycle(dir)
    local n = #Sp.list
    if n == 0 then notify("Spots", "No spots saved yet.", 2) return end
    local cur = Sp.cur
    if cur < 1 or cur > n then cur = (dir > 0) and 0 or (n + 1) end
    Sp.cur = ((cur - 1 + dir) % n) + 1
    Sp.go(Sp.list[Sp.cur])
end

function Sp.rename(s, text)
    local name = Social.cleanSpotName(text)
    if not (s and name) or name == s.name then return false end
    s.name = name
    Sp.save()
    notify("Spots", 'Renamed to "' .. name .. '"', 2)
    Social.refreshAll()
    return true
end

function Sp.move(s) -- overwrite a spot with where you stand now (the saved time is updated too)
    if not Sp.byId(s.id) then return false end
    if not Sp.confirm("move" .. s.id) then
        notify("Spots", 'Press MOVE again to replace "' .. s.name .. '" with your position.', 2.5)
        Social.refreshAll()
        return false
    end
    local here, why = spotHere()
    if not here then notify("Spots", why, 2.5) return false end
    s.x, s.y, s.z, s.rx, s.ry, s.rz, s.t = here.x, here.y, here.z, here.rx, here.ry, here.rz, os.time()
    Sp.save()
    notify("Spots", 'Moved "' .. s.name .. '" to where you stand.', 2.5)
    Social.refreshAll()
    return true
end

function Sp.remove(s)
    local _, i = Sp.byId(s.id)
    if not i then return false end
    if not Sp.confirm("del" .. s.id) then
        notify("Spots", 'Press DEL again to delete "' .. s.name .. '".', 2.5)
        Social.refreshAll()
        return false
    end
    table.remove(Sp.list, i)
    if Sp.cur > #Sp.list then Sp.cur = #Sp.list end
    Sp.save()
    notify("Spots", 'Deleted "' .. s.name .. '"', 2)
    Social.refreshAll()
    return true
end

function Sp.clear()
    if #Sp.list == 0 then notify("Spots", "Nothing to clear.", 2) return false end
    if not Sp.confirm("clear") then
        notify("Spots", "Press CLEAR ALL again to delete all " .. #Sp.list .. " spots.", 3)
        Social.refreshAll()
        return false
    end
    Sp.list, Sp.cur = {}, 0
    Sp.save()
    notify("Spots", "All spots deleted.", 2)
    Social.refreshAll()
    return true
end

local function spotCoords(s) return string.format("%.2f, %.2f, %.2f", s.x, s.y, s.z) end

function Sp.copyCoords(s) Social.copy(spotCoords(s), 'coordinates of "' .. s.name .. '"') end

function Sp.copyList()
    if #Sp.list == 0 then notify("Spots", "No spots to copy.", 2) return end
    local lines = {}
    for i, s in ipairs(Sp.list) do
        lines[i] = string.format("%d. %s | %s | %s", i, s.name, Social.fmtStamp(s.t), spotCoords(s))
    end
    Social.copy(table.concat(lines, "\n"), #lines .. " spots")
end

Sp.load()
Social.spots = Sp

local spTab = addTab("Spots")
spTab:Section("Saved spots")
local spStatus = spTab:Label("")
do
    spTab.order = spTab.order + 1
    local nr = create("Frame", { Size = UDim2.new(1, 0, 0, ROW + 4), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = spTab.order, Parent = spTab.scroll })
    corner(nr, 8)
    local box = create("TextBox", {
        Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -124, 1, 0), BackgroundTransparency = 1, Text = "",
        PlaceholderText = "Name this spot (optional)", PlaceholderColor3 = T.sub, TextColor3 = T.text,
        Font = Enum.Font.GothamMedium, TextSize = 13, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = nr,
    })
    local go = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(100, ROW - 6),
        BackgroundColor3 = accent, AutoButtonColor = false, Text = "SAVE HERE", Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = Color3.new(1, 1, 1), Parent = nr,
    })
    corner(go, 7)
    bindAccent(function(c) go.BackgroundColor3 = c end)
    local function run()
        if Sp.add(box.Text) then box.Text = "" end
    end
    go.MouseButton1Click:Connect(run)
    box.FocusLost:Connect(function(enter) if enter then run() end end)
end
tabStrip(spTab, {
    { text = "BACK", cb = function() Social.back() end },
    { text = "COPY LIST", cb = function() Sp.copyList() end },
    { text = "CLEAR ALL", cb = function() Sp.clear() end },
})
spTab:Label("Tap a spot's name to rename it. MOVE, DEL and CLEAR ALL ask twice.")

do
    local V = { kind = "spots", tab = spTab, rows = {} }
    V.holder = spTab:Holder()
    local rowH = TOUCH and 62 or 56

    local function makeRow(s)
        local id = s.id
        local r = create("Frame", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = T.elev, BorderSizePixel = 0, Parent = V.holder })
        corner(r, 8)
        local badge = create("TextLabel", {
            Position = UDim2.fromOffset(8, (rowH - 28) / 2), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = T.elev2, BorderSizePixel = 0,
            Text = "", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = accent, Parent = r,
        })
        corner(badge, 8)
        local nameBox = create("TextBox", {
            Position = UDim2.fromOffset(44, 6), Size = UDim2.new(1, -44 - 190, 0, 20), BackgroundTransparency = 1, Text = s.name,
            Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = T.text, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = r,
        })
        corner(nameBox, 5)
        local underline = create("UIStroke", { Color = accent, Thickness = 1.5, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = nameBox })
        local subL = mkText(r, "", 11, T.sub)
        subL.Position = UDim2.fromOffset(44, rowH - 25); subL.Size = UDim2.new(1, -44 - 190, 0, 14); subL.TextTruncate = Enum.TextTruncate.AtEnd
        local function pill(text, w, xRight, cb)
            local b = create("TextButton", {
                AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -xRight, 0.5, 0), Size = UDim2.fromOffset(w, rowH - 20),
                BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = text, Font = Enum.Font.GothamBold, TextSize = 11,
                TextColor3 = T.sub, Parent = r,
            })
            corner(b, 6)
            b.MouseButton1Click:Connect(function()
                local cur = Sp.byId(id)
                if cur then pcall(cb, cur) end
            end)
            return b
        end
        local del = pill("DEL", 40, 8, Sp.remove)
        local cpy = pill("COPY", 46, 54, Sp.copyCoords)
        local mov = pill("MOVE", 46, 106, Sp.move)
        local tp = pill("TP", 36, 158, Sp.go)
        nameBox.Focused:Connect(function() underline.Transparency = 0 end)
        nameBox.FocusLost:Connect(function()
            underline.Transparency = 1
            local cur = Sp.byId(id)
            if cur then
                Sp.rename(cur, nameBox.Text)
                nameBox.Text = cur.name
            end
        end)
        return { frame = r, badge = badge, nameBox = nameBox, underline = underline, subL = subL, del = del, mov = mov, tp = tp, cpy = cpy, shown = {} }
    end

    function V.refresh()
        local alive = {}
        for _, s in ipairs(Sp.list) do alive[s.id] = true end
        for id, row in pairs(V.rows) do
            if not alive[id] then row.frame:Destroy(); V.rows[id] = nil end
        end
        for _, s in ipairs(Sp.list) do
            if not V.rows[s.id] then V.rows[s.id] = makeRow(s) end
        end
        local here = myRefPos()
        local ref = { x = here.X, y = here.Y, z = here.Z }
        local order = Social.sortSpots(Sp.list, F.spSort, ref)
        local now = os.time()
        local saved = {}
        for i, s in ipairs(Sp.list) do saved[s.id] = i end
        for i, s in ipairs(order) do
            local row = V.rows[s.id]
            local sh = row.shown
            if row.frame.LayoutOrder ~= i then row.frame.LayoutOrder = i end
            local num = tostring(saved[s.id])
            if sh.num ~= num then sh.num = num; row.badge.Text = num end
            if not row.nameBox:IsFocused() and row.nameBox.Text ~= s.name then row.nameBox.Text = s.name end
            local d = math.sqrt((s.x - ref.x) ^ 2 + (s.y - ref.y) ^ 2 + (s.z - ref.z) ^ 2)
            local sub = Social.fmtStamp(s.t) .. "  |  " .. Social.fmtAgo(now, s.t) .. "  |  " .. Social.fmtDist(safeDist(d))
            if sh.sub ~= sub then sh.sub = sub; row.subL.Text = sub end
            local mv, dl = Sp.isArmed("move" .. s.id), Sp.isArmed("del" .. s.id)
            local mt, dt = mv and "SURE?" or "MOVE", dl and "SURE?" or "DEL"
            if row.mov.Text ~= mt then row.mov.Text = mt end
            if row.del.Text ~= dt then row.del.Text = dt end
            if sh.acc ~= accent or sh.mv ~= mv or sh.dl ~= dl then
                sh.acc, sh.mv, sh.dl = accent, mv, dl
                row.badge.TextColor3 = accent
                row.underline.Color = accent
                row.tp.BackgroundColor3, row.tp.TextColor3 = accent, Color3.new(1, 1, 1)
                row.mov.BackgroundColor3 = mv and accent or T.elev2
                row.mov.TextColor3 = mv and Color3.new(1, 1, 1) or T.sub
                row.del.BackgroundColor3 = dl and Color3.fromRGB(200, 60, 60) or T.elev2
                row.del.TextColor3 = dl and Color3.new(1, 1, 1) or T.sub
            end
        end
        local s
        if #Sp.list == 0 then
            s = "No spots yet. Stand where you want and press SAVE HERE."
        else
            s = #Sp.list .. " / " .. Sp.max .. " spots  |  " .. (CAP.files and "kept in a file for this game" or "this session only, no file access")
        end
        if spStatus.Text ~= s then spStatus.Text = s end
    end
    V.safeRefresh = guard("spots", V.refresh)
    Social.views[#Social.views + 1] = V
    Sp.view = V
end

spTab:Section("List options")
spTab:Dropdown({ name = "Sort spots by", flag = "spSort", options = { "Saved order", "Newest first", "Name A-Z", "Nearest" }, callback = function() Social.refreshAll() end })
spTab:Label("TP uses your glide setting from the Teleport tab, and BACK undoes it.")
spTab:Section("Spot hotkeys")
spTab:Keybind({ name = "Save spot here", flag = "keySpotSave" })
spTab:Keybind({ name = "Next saved spot", flag = "keySpotNext" })
spTab:Keybind({ name = "Previous saved spot", flag = "keySpotPrev" })

------------------------------------------------------------------------------------------------
-- Avatar copy: put another user's look on your own character. Client side: only you see it.
------------------------------------------------------------------------------------------------
-- orig: your description before the first copy; mine: a free-standing snapshot of your own look (manual method backup);
-- mode: "desc" or "manual" for the look being worn; theirLook: the copied look kept for respawn; lastErr: text for COPY ERROR
local Av = { orig = nil, desc = nil, worn = nil, busy = false, mine = nil, mode = nil, theirLook = nil, manualWant = nil, lastErr = nil }
local AV_RESPAWN_WAIT = 1 -- seconds to let the server finish dressing a new character (uncalibrated)
local AV_GROUPS = {
    clothes = { "Shirt", "Pants", "GraphicTShirt" },
    body = { "Head", "Torso", "LeftArm", "RightArm", "LeftLeg", "RightLeg", "HeadColor", "TorsoColor", "LeftArmColor", "RightArmColor",
             "LeftLegColor", "RightLegColor", "HeightScale", "WidthScale", "DepthScale", "HeadScale", "BodyTypeScale", "ProportionScale" },
    face = { "Face" },
    anims = { "IdleAnimation", "WalkAnimation", "RunAnimation", "JumpAnimation", "FallAnimation", "ClimbAnimation", "SwimAnimation", "MoodAnimation" },
    accessoryStrings = { "HatAccessory", "HairAccessory", "FaceAccessory", "NeckAccessory", "ShouldersAccessory", "FrontAccessory", "BackAccessory", "WaistAccessory" },
}

-- a property that does not exist on this engine version is skipped instead of aborting the copy
local function copyProps(dst, src, names)
    for _, n in ipairs(names) do
        local ok, v = pcall(function() return src[n] end)
        if ok and v ~= nil then pcall(function() dst[n] = v end) end
    end
end

-- copy the wanted groups from `theirs` into `mine` (a description of your current look) and return it
function Social.mergeDescription(mine, theirs, want)
    if want.clothes then copyProps(mine, theirs, AV_GROUPS.clothes) end
    if want.body then copyProps(mine, theirs, AV_GROUPS.body) end
    if want.face then copyProps(mine, theirs, AV_GROUPS.face) end
    if want.anims then copyProps(mine, theirs, AV_GROUPS.anims) end
    if want.accessories then
        local ok = pcall(function() mine:SetAccessories(theirs:GetAccessories(true), true) end)
        if not ok then copyProps(mine, theirs, AV_GROUPS.accessoryStrings) end
    end
    return mine
end

local function avWants()
    return { clothes = F.avClothes, accessories = F.avAccessories, body = F.avBody, face = F.avFace, anims = F.avAnims }
end

-- what they wear right now when they are in this server (unless the website avatar is preferred), else their saved avatar
local function fetchDescription(userId, plr)
    if plr and not F.avWeb then
        local hum = humOf(plr)
        if hum then
            local ok, d = pcall(function() return hum:GetAppliedDescription() end)
            if ok and d then return d, "worn" end
        end
    end
    local ok, d = pcall(function() return Players:GetHumanoidDescriptionFromUserId(userId) end)
    if ok and d then return d, "web" end
    return nil, tostring(d)
end

-- typed text -> { userId, name, display, plr, extra }. Players in this server win (user name, nickname or exact id);
-- otherwise Roblox is asked for the user name or id. May yield.
function Social.resolve(text)
    local q = Social.norm(text)
    if q == "" then return nil, "Type a user name, nickname or id first." end
    local hits = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if livePlayer(p) then
            local rank = Social.score(q, string.lower(p.Name), string.lower(p.DisplayName), p.UserId)
            if rank == 3 then rank = (tostring(p.UserId) == q) and 0 or nil end -- an id only counts when it matches exactly
            if rank then hits[#hits + 1] = { plr = p, rank = rank, lname = string.lower(p.Name) } end
        end
    end
    table.sort(hits, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.lname < b.lname
    end)
    if hits[1] then
        local p = hits[1].plr
        return { userId = p.UserId, name = p.Name, display = p.DisplayName, plr = p, extra = #hits - 1 }
    end
    local userId
    if string.match(q, "^%d+$") then
        userId = tonumber(q)
    else
        if #q < 3 or #q > 20 or string.find(q, "[^%w_]") then
            return nil, "Nobody here matches, and that is not a valid Roblox user name."
        end
        local ok, id = pcall(Players.GetUserIdFromNameAsync, Players, q)
        if not ok or type(id) ~= "number" then return nil, "No Roblox user named " .. q .. "." end
        userId = id
    end
    local ok, name = pcall(Players.GetNameFromUserIdAsync, Players, userId)
    if not ok or type(name) ~= "string" then return nil, "No Roblox user with id " .. userId .. "." end
    return { userId = userId, name = name, display = name, extra = 0 }
end

local avStatus -- the status label, created with the tab below
local function avRender()
    if not avStatus then return end
    local s = Av.busy and "Working on it..." or (Av.worn and ("Wearing " .. Av.worn) or "Wearing your own avatar.")
    if avStatus.Text ~= s then avStatus.Text = s end
end

local AV_ALL = { clothes = true, accessories = true, body = true, face = true, anims = false }

local function stageErr(stage, err) return "[" .. stage .. "] " .. tostring(err) end

-- a free-standing snapshot of a look: clones of accessories, clothes and body colours plus the face texture
-- own = true marks a backup of your own look: restoring it also removes whatever a copy added that you did not have
local function collectLook(model, own)
    local look = { acc = {}, clothes = {}, own = own }
    for _, c in ipairs(model:GetChildren()) do
        if c:IsA("Accessory") then
            local cl = c:Clone()
            if cl then look.acc[#look.acc + 1] = cl end
        elseif c:IsA("Shirt") or c:IsA("Pants") or c:IsA("ShirtGraphic") then
            local cl = c:Clone()
            if cl then look.clothes[#look.clothes + 1] = cl end
        elseif c:IsA("BodyColors") then
            look.colors = c:Clone()
        end
    end
    local head = model:FindFirstChild("Head")
    local decal = head and head:FindFirstChildOfClass("Decal")
    if decal then look.face = decal.Texture end
    return look
end

function Social.dropLook(look)
    if not look then return end
    for _, c in ipairs(look.acc) do pcall(function() c:Destroy() end) end
    for _, c in ipairs(look.clothes) do pcall(function() c:Destroy() end) end
    if look.colors then pcall(function() look.colors:Destroy() end) end
end

-- put a look on your character without HumanoidDescription. Clones are made before anything old is removed, so a failure
-- cannot leave you bare. Returns how many parts worked and a list of stage-tagged failures. Body shape and animations
-- are not part of this method.
function Social.wearLook(char, hum, look, want)
    local done, fails = 0, {}
    local function try(stage, fn)
        local ok, err = pcall(fn)
        if ok then done = done + 1 else fails[#fails + 1] = stageErr(stage, err) end
    end
    if want.clothes and (#look.clothes > 0 or look.own) then -- a look without clothes leaves yours alone
        try("clothes", function()
            local fresh = {}
            for _, c in ipairs(look.clothes) do
                local cl = c:Clone()
                if cl then fresh[#fresh + 1] = cl end
            end
            local have = {}
            for _, c in ipairs(fresh) do have[c.ClassName] = true end
            for _, c in ipairs(char:GetChildren()) do -- only the kinds they actually wear are replaced
                if (have[c.ClassName] or look.own) and (c:IsA("Shirt") or c:IsA("Pants") or c:IsA("ShirtGraphic")) then c:Destroy() end
            end
            if #fresh == 0 and not look.own then error("could not copy their clothes", 0) end
            for _, c in ipairs(fresh) do c.Parent = char end
        end)
    end
    if want.accessories then
        try("accessories", function()
            local fresh = {}
            for _, a in ipairs(look.acc) do
                local cl = a:Clone()
                if cl then fresh[#fresh + 1] = cl end
            end
            if #look.acc > 0 and #fresh == 0 then error("could not copy their accessories", 0) end
            hum:RemoveAccessories()
            local added, bad = 0, nil
            for _, a in ipairs(fresh) do
                local ok, e = pcall(function() hum:AddAccessory(a) end)
                if ok then added = added + 1 else bad = bad or e end
            end
            if bad and added == 0 then error(bad, 0) end
        end)
    end
    if want.body and (look.colors or look.own) then
        try("colours", function()
            local fresh = look.colors and look.colors:Clone()
            for _, c in ipairs(char:GetChildren()) do
                if c:IsA("BodyColors") then c:Destroy() end
            end
            if fresh then fresh.Parent = char end
        end)
    end
    if want.face and look.face then
        try("face", function()
            local head = char:FindFirstChild("Head")
            local decal = head and head:FindFirstChildOfClass("Decal")
            if not decal then error("no face on your head", 0) end
            decal.Texture = look.face
        end)
    end
    return done, fails
end

-- what they wear now when they are in this server (unless the website avatar is preferred), else their saved avatar
local function lookSource(info)
    if info.plr and not F.avWeb and info.plr.Character then
        local ok, look = pcall(collectLook, info.plr.Character)
        if ok and look then return look, "worn" end
    end
    local ok, model = pcall(Players.GetCharacterAppearanceAsync, Players, info.userId)
    if not ok then return nil, stageErr("look", model) end
    local okC, look = pcall(collectLook, model)
    pcall(function() model:Destroy() end)
    if not okC then return nil, stageErr("look", look) end
    return look, "web"
end

-- method 1: HumanoidDescription. Returns true, source or false, stage-tagged text
function Social.viaDescription(info, want, hum)
    local theirs, src = fetchDescription(info.userId, info.plr)
    if not theirs then return false, stageErr("fetch", src) end
    if not hum.Parent then return false, stageErr("character", "your character changed, try again") end
    if not Av.orig and not Av.worn then
        local okO, o = pcall(function() return hum:GetAppliedDescription() end)
        if okO and o then Av.orig = o end
    end
    local final = theirs
    if not (want.clothes and want.accessories and want.body and want.face and want.anims) then
        local okM, mine = pcall(function() return hum:GetAppliedDescription() end)
        if not (okM and mine) then return false, stageErr("read-mine", mine) end
        local okG, merged = pcall(Social.mergeDescription, mine, theirs, want)
        if not okG then return false, stageErr("merge", merged) end
        final = merged
    end
    local okA, errA = pcall(function() hum:ApplyDescription(final) end)
    if not okA then return false, stageErr("apply", errA) end
    Av.desc, Av.mode = final, "desc"
    Social.dropLook(Av.theirLook)
    Av.theirLook = nil
    return true, src
end

-- method 2: copy accessories, clothes, colours and face by hand. Returns true, source, soft failures or false, text
function Social.viaManual(info, want, char, hum)
    if not (want.clothes or want.accessories or want.body or want.face) then
        return false, stageErr("wear", "the manual method cannot copy animations, switch on another item")
    end
    local look, src = lookSource(info)
    if not look then return false, src end
    local done, fails = Social.wearLook(char, hum, look, want)
    if done == 0 then
        Social.dropLook(look)
        return false, (#fails > 0) and table.concat(fails, " ; ") or stageErr("wear", "nothing to copy from that avatar")
    end
    Social.dropLook(Av.theirLook)
    local w = {}
    for k, v in pairs(want) do w[k] = v end
    Av.theirLook, Av.manualWant, Av.mode, Av.desc = look, w, "manual", nil
    return true, src, fails
end

-- result: { ok, src, method, soft = {..}, err }
function Social.performAvatar(info, want, char, hum)
    if not Av.worn then -- a snapshot of your own look for RESTORE, only taken while you are still wearing it
        local okM, mine = pcall(collectLook, char, true)
        if okM and mine then
            Social.dropLook(Av.mine)
            Av.mine = mine
        end
    end
    local method = F.avMethod
    local errs = {}
    if method ~= "Manual only" then
        local ok, res = Social.viaDescription(info, want, hum)
        if ok then return { ok = true, src = res, method = "description" } end
        errs[#errs + 1] = "description " .. res
        if method == "Description only" then return { ok = false, err = table.concat(errs, " | ") } end
    end
    local ok, res, fails = Social.viaManual(info, want, char, hum)
    if ok then
        local soft = {}
        for _, e in ipairs(errs) do soft[#soft + 1] = e end
        for _, e in ipairs(fails or {}) do soft[#soft + 1] = "manual " .. e end
        return { ok = true, src = res, method = "manual", soft = soft }
    end
    errs[#errs + 1] = "manual " .. res
    return { ok = false, err = table.concat(errs, " | ") }
end

function Social.applyAvatar(info)
    if Av.busy then notify("Avatar", "Still applying the last one, one sec.", 2) return end
    local want = avWants()
    if not (want.clothes or want.accessories or want.body or want.face or want.anims) then
        notify("Avatar", "Switch on at least one thing to copy.", 3)
        return
    end
    local char, hum = charParts()
    if not hum then notify("Avatar", "Your character is not ready.", 2) return end
    Av.busy = true
    avRender()
    task.spawn(function()
        local okP, res = pcall(Social.performAvatar, info, want, char, hum)
        if not okP then res = { ok = false, err = stageErr("internal", res) } end
        Av.busy = false
        local who = Social.line(info.name, info.display)
        if res.ok then
            Av.worn = who
            Av.lastErr = (res.soft and #res.soft > 0) and table.concat(res.soft, " | ") or nil
            local how = (res.src == "web" and "saved avatar" or "as worn") .. ", " .. res.method .. " method"
            local more = ((info.extra or 0) > 0) and ("  +" .. info.extra .. " more matches") or ""
            local note = Av.lastErr and "  (some parts skipped, COPY ERROR has details)" or ""
            notify("Avatar", "Copied " .. who .. " (" .. how .. ")" .. more .. note, Av.lastErr and 5 or 3)
        else
            Av.lastErr = res.err
            pcall(warn, "[JiionNpcZen avatar] " .. res.err)
            notify("Avatar", "Copy failed: " .. res.err .. "   (COPY ERROR copies the full text)", 7)
        end
        avRender()
    end)
end

function Social.copyAvatarOf(plr)
    if not livePlayer(plr) then notify("Avatar", "Select a player in the list first.", 2.5) return end
    Social.applyAvatar({ userId = plr.UserId, name = plr.Name, display = plr.DisplayName, plr = plr })
end

function Social.copyLastError()
    if not Av.lastErr then notify("Avatar", "No avatar error recorded yet.", 2) return end
    Social.copy(Av.lastErr, "the last avatar error")
end

-- put your own look back; tries the method that matches how the copy was made first
function Social.restoreNow(char, hum)
    local errs = {}
    local order = (Av.mode == "manual") and { "manual", "desc" } or { "desc", "manual" }
    for _, m in ipairs(order) do
        if m == "desc" and Av.orig then
            local ok, e = pcall(function() hum:ApplyDescription(Av.orig) end)
            if ok then return true end
            errs[#errs + 1] = "description " .. stageErr("apply", e)
        elseif m == "manual" and Av.mine then
            local done, fails = Social.wearLook(char, hum, Av.mine, AV_ALL)
            if done > 0 then return true end
            errs[#errs + 1] = "manual " .. table.concat(fails, " ; ")
        end
    end
    if #errs == 0 then errs[1] = "no backup of your own look was kept" end
    return false, table.concat(errs, " | ")
end

function Social.restoreAvatar()
    if not (Av.orig or Av.mine) then notify("Avatar", "Nothing to restore, you are wearing your own avatar.", 2.5) return end
    if Av.busy then notify("Avatar", "Still applying the last one, one sec.", 2) return end
    local char, hum = charParts()
    if not hum then notify("Avatar", "Your character is not ready.", 2) return end
    Av.busy = true
    avRender()
    task.spawn(function()
        local okP, ok, err = pcall(Social.restoreNow, char, hum)
        if not okP then ok, err = false, stageErr("internal", ok) end
        Av.busy = false
        if ok then
            Av.desc, Av.worn, Av.mode = nil, nil, nil
            Social.dropLook(Av.theirLook)
            Av.theirLook = nil
        else
            Av.lastErr = err
            pcall(warn, "[JiionNpcZen avatar] restore: " .. tostring(err))
        end
        avRender()
        notify("Avatar", ok and "Back to your own avatar." or ("Restore failed: " .. tostring(err)), ok and 3 or 6)
    end)
end

-- a respawn gives the server's avatar back; with "keep after respawn" the copied look is put on again
Janitor.add(lp.CharacterAdded:Connect(function(ch)
    if not (F.avKeep and Av.worn and (Av.desc or Av.theirLook)) then
        Av.desc, Av.worn, Av.mode = nil, nil, nil
        Social.dropLook(Av.theirLook)
        Av.theirLook = nil
        avRender()
        return
    end
    task.spawn(function()
        local hum = ch:WaitForChild("Humanoid", 15)
        if not hum then return end
        task.wait(AV_RESPAWN_WAIT)
        if lp.Character ~= ch or not Av.worn then return end
        Av.busy = true
        local ok, err
        if Av.mode == "manual" and Av.theirLook then
            local done, fails = Social.wearLook(ch, hum, Av.theirLook, Av.manualWant or AV_ALL)
            ok, err = done > 0, fails[1]
        elseif Av.desc then
            ok, err = pcall(function() hum:ApplyDescription(Av.desc) end)
        end
        Av.busy = false
        if not ok then
            Av.lastErr = stageErr("respawn", err)
            pcall(warn, "[JiionNpcZen avatar] " .. Av.lastErr)
        end
        avRender()
    end)
end))

local avTab = addTab("Avatar")
avTab:Section("Copy avatar")
avStatus = avTab:Label("")
do
    avTab.order = avTab.order + 1
    local nr = create("Frame", { Size = UDim2.new(1, 0, 0, ROW + 4), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = avTab.order, Parent = avTab.scroll })
    corner(nr, 8)
    local box = create("TextBox", {
        Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -110, 1, 0), BackgroundTransparency = 1, Text = "",
        PlaceholderText = "User name, nickname or id", PlaceholderColor3 = T.sub, TextColor3 = T.text,
        Font = Enum.Font.GothamMedium, TextSize = 13, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = nr,
    })
    local go = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(84, ROW - 6),
        BackgroundColor3 = accent, AutoButtonColor = false, Text = "COPY", Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = Color3.new(1, 1, 1), Parent = nr,
    })
    corner(go, 7)
    bindAccent(function(c) go.BackgroundColor3 = c end)
    local function run()
        local text = box.Text
        task.spawn(function()
            local info, why = Social.resolve(text)
            if not info then notify("Avatar", why, 3) return end
            Social.applyAvatar(info)
        end)
    end
    go.MouseButton1Click:Connect(run)
    box.FocusLost:Connect(function(enter) if enter then run() end end)
end
tabStrip(avTab, {
    { text = "COPY SELECTED", cb = function() Social.copyAvatarOf(Social.sel) end },
    { text = "RESTORE MINE", cb = function() Social.restoreAvatar() end },
    { text = "COPY ERROR", cb = function() Social.copyLastError() end },
})
avTab:Label("Only you can see the copied look.")
avTab:Section("What to copy")
avTab:Toggle({ name = "Clothes (shirt, pants, t-shirt)", flag = "avClothes" })
avTab:Toggle({ name = "Accessories (hats, hair, layered)", flag = "avAccessories" })
avTab:Toggle({ name = "Body, colours and size", flag = "avBody" })
avTab:Toggle({ name = "Face", flag = "avFace" })
avTab:Toggle({ name = "Animations (walk, run, idle...)", flag = "avAnims" })
avTab:Section("Options")
avTab:Toggle({ name = "Keep the copied look after respawn", flag = "avKeep" })
avTab:Toggle({ name = "Use their saved avatar, not what they wear", flag = "avWeb" })
avTab:Dropdown({ name = "Method", flag = "avMethod", options = { "Auto", "Description only", "Manual only" } })
avTab:Label("Auto tries the description method, then copies parts by hand.")
avRender()

Social.keys = {
    { flag = "keySpecNext", fn = function() Social.cycle(1) end },
    { flag = "keySpecPrev", fn = function() Social.cycle(-1) end },
    { flag = "keySpecStop", fn = function() Social.stop() end },
    { flag = "keyTpSel", fn = function() Social.teleportSelected() end },
    { flag = "keyTpBack", fn = function() Social.back() end },
    { flag = "keySpotSave", fn = function() Social.spots.add() end },
    { flag = "keySpotNext", fn = function() Social.spots.cycle(1) end },
    { flag = "keySpotPrev", fn = function() Social.spots.cycle(-1) end },
}

------------------------------------------------------------------------------------------------
-- Per-frame step (called from viewStep) and lifecycle
------------------------------------------------------------------------------------------------
Social.step = guard("players", function(dt)
    local t = Social.target
    if t then
        if t.Parent ~= Players then
            Social.onLeave(t)
        else
            local ch = t.Character
            if ch ~= Social.tChar or (ch and not Social.tHum) then
                Social.tChar = ch
                Social.tHum = ch and ch:FindFirstChildOfClass("Humanoid") or nil
            end
            local hum = Social.tHum
            if hum and hum.Parent and camera and camera.CameraSubject ~= hum then camera.CameraSubject = hum end
        end
    end
    Social.syncFreeze()
    Social.glideStep(dt)
    Social.hudStep()
    local now = os.clock()
    if now - viewT >= 0.5 then
        viewT = now
        for _, v in ipairs(Social.views) do
            if v.tab == currentTab or (v.kind == "spec" and Social.target) then v.safeRefresh() end
        end
    end
end)

Janitor.add(Players.PlayerRemoving:Connect(function(p)
    Social.onLeave(p)
    Social.refreshAll()
end))
Janitor.add(Players.PlayerAdded:Connect(function() task.defer(Social.refreshAll) end))
Janitor.add(function() -- unload: give the camera and the character back
    Social.target, Social.tChar, Social.tHum, Social.glide = nil, nil, nil, nil
    Social.release()
    local char, hum = charParts()
    task.spawn(function() -- the backup clones are only freed after the restore has finished using them
        if Av.worn and hum then pcall(Social.restoreNow, char, hum) end
        Social.dropLook(Av.theirLook)
        Social.dropLook(Av.mine)
    end)
    local ch = lp.Character
    local hum = ch and ch:FindFirstChildOfClass("Humanoid")
    if camera and hum then camera.CameraSubject = hum end
end)

Social.refreshAll()
end
Social.install()

------------------------------------------------------------------------------------------------
-- Animated background: pooled particles (snow, float, stars, embers, rain, petals) and a moving colour glow
-- Runs inside its own function so its locals do not count against the main chunk's 200-local limit.
------------------------------------------------------------------------------------------------
function Fx.install()
local MAX_PARTICLES = 120
local W, H = WIN_W, WIN_H
local pool, active, clock = {}, 0, 0
local glowBg, glowAccent, glowName -- what the glow colours were last built from

-- every style needs the same fields; vy is px/s (negative = rising), sway is the sideways swing in px
local STYLES = {
    Snow   = { color = Color3.fromRGB(241, 246, 255), shape = "dot",   size = { 2.5, 6.5 }, alpha = { 0.5, 0.95 }, vy = { 26, 62 },    sway = { 8, 22 },  sws = { 0.5, 1.3 } },
    Float  = { color = "accent",                      shape = "dot",   size = { 4, 12 },    alpha = { 0.18, 0.5 }, vy = { -24, -8 },   sway = { 14, 38 }, sws = { 0.25, 0.8 }, pulse = true },
    Stars  = { color = Color3.fromRGB(255, 248, 222), shape = "dot",   size = { 1.5, 3.5 }, alpha = { 0.5, 1 },    vy = { 0, 0 },      sway = { 0, 0 },   sws = { 1, 1 },     twinkle = true },
    Embers = { color = Color3.fromRGB(255, 150, 60),  shape = "dot",   size = { 2, 5 },     alpha = { 0.6, 1 },    vy = { -95, -42 }, sway = { 6, 18 },  sws = { 0.8, 2 },   flicker = true, shrink = true },
    Rain   = { color = Color3.fromRGB(150, 190, 255), shape = "line",  size = { 1, 1.6 },   alpha = { 0.25, 0.6 }, vy = { 360, 540 }, sway = { 0, 0 },   sws = { 1, 1 },     vx = -80, len = { 10, 22 } },
    Petals = { color = Color3.fromRGB(255, 170, 205), shape = "petal", size = { 5, 9 },     alpha = { 0.55, 0.95 }, vy = { 20, 46 },   sway = { 26, 64 }, sws = { 0.4, 1.0 }, spin = { -110, 110 } },
}
local PCOL = {
    White = Color3.fromRGB(241, 246, 255), Ice = Color3.fromRGB(170, 215, 255), Pink = Color3.fromRGB(255, 160, 205),
    Gold = Color3.fromRGB(255, 205, 95), Mint = Color3.fromRGB(140, 255, 205), Violet = Color3.fromRGB(190, 150, 255),
    Red = Color3.fromRGB(255, 95, 95),
}
-- glow palettes: three colours mixed into the theme background; "Accent glow" follows the accent colour
local GLOWS = {
    Aurora = { Color3.fromRGB(34, 211, 170), Color3.fromRGB(110, 80, 230), Color3.fromRGB(40, 140, 240) },
    Sunset = { Color3.fromRGB(255, 120, 70), Color3.fromRGB(236, 72, 153), Color3.fromRGB(120, 70, 220) },
    Ocean  = { Color3.fromRGB(30, 120, 230), Color3.fromRGB(20, 200, 210), Color3.fromRGB(70, 90, 220) },
}
local GLOW_MIX = 0.26

local function rnd(a, b) return a + (b - a) * math.random() end

local function colorFor(p, st)
    local mode = F.bgColor
    if mode == "Rainbow" then return Color3.fromHSV((p.hue + clock * 0.05) % 1, 0.5, 1) end
    if mode == "Accent" then return accent end
    if PCOL[mode] then return PCOL[mode] end
    if st.color == "accent" then return accent end
    return st.color
end

-- (re)start one particle; anywhere = true scatters it over the window, false lets it enter from the edge
local function respawn(p, st, anywhere)
    p.s = rnd(st.size[1], st.size[2])
    p.a = rnd(st.alpha[1], st.alpha[2])
    p.vy = rnd(st.vy[1], st.vy[2])
    p.vx = st.vx or 0
    p.x0 = rnd(0, W)
    if anywhere then p.y = rnd(0, H) elseif p.vy >= 0 then p.y = -rnd(4, 40) else p.y = H + rnd(4, 40) end
    p.ph = rnd(0, 6.283)
    p.sw = rnd(st.sway[1], st.sway[2])
    p.sws = rnd(st.sws[1], st.sws[2])
    p.rot = rnd(0, 360)
    p.spin = st.spin and rnd(st.spin[1], st.spin[2]) or 0
    p.hue = math.random()
    local f = p.f
    if st.shape == "line" then
        p.len = rnd(st.len[1], st.len[2])
        f.Size = UDim2.fromOffset(p.s, p.len)
        f.Rotation = math.deg(math.atan2(-p.vx, p.vy))
    elseif st.shape == "petal" then
        f.Size = UDim2.fromOffset(p.s * 1.6, p.s)
    else
        f.Size = UDim2.fromOffset(p.s, p.s)
        f.Rotation = 0
    end
end

local function initParticle(p, st)
    p.style = F.bgStyle
    p.c.CornerRadius = UDim.new(st.shape == "line" and 0 or (st.shape == "petal" and 0.45 or 0.5), 0)
    respawn(p, st, true)
    p.f.BackgroundColor3 = colorFor(p, st)
end

function Fx.recolor()
    local st = STYLES[F.bgStyle]
    if not st then return end
    for i = 1, active do
        local p = pool[i]
        if p then p.f.BackgroundColor3 = colorFor(p, st) end
    end
end

-- reinit = true restarts every particle (style change); false only adds or hides particles
function Fx.apply(reinit)
    local st = STYLES[F.bgStyle]
    local want = st and clamp(math.floor(F.bgDensity), 0, MAX_PARTICLES) or 0
    Fx.layer.Visible = st ~= nil
    Fx.layer.ZIndex = (F.bgLayer == "In front") and 50 or 1
    while #pool < want do
        local f = create("Frame", { BorderSizePixel = 0, AnchorPoint = Vector2.new(0.5, 0.5), Visible = false, Parent = Fx.layer })
        pool[#pool + 1] = { f = f, c = create("UICorner", { Parent = f }) }
    end
    for i, p in ipairs(pool) do
        local on = i <= want
        if on and (reinit or p.style ~= F.bgStyle) then initParticle(p, st) end
        if p.f.Visible ~= on then p.f.Visible = on end
    end
    active = want
    -- the glow needs the sidebar to let it through; so do particles behind the panel
    local glow = F.bgGradient ~= "Off"
    Fx.grad.Visible = glow
    side.BackgroundTransparency = (glow or (st ~= nil and F.bgLayer == "Behind")) and 0.35 or 0
    Fx.gradDirty = true
end

local function rebuildGlow()
    local name, bg = F.bgGradient, T.bg
    local a, b, c
    if name == "Accent glow" then
        a, b, c = bg:Lerp(accent, 0.10), bg:Lerp(accent, 0.34), bg:Lerp(accent, 0.10)
    else
        local g = GLOWS[name]
        if not g then return end
        a, b, c = bg:Lerp(g[1], GLOW_MIX), bg:Lerp(g[2], GLOW_MIX), bg:Lerp(g[3], GLOW_MIX)
    end
    Fx.gradient.Color = ColorSequence.new({ ColorSequenceKeypoint.new(0, a), ColorSequenceKeypoint.new(0.5, b), ColorSequenceKeypoint.new(1, c) })
    glowBg, glowAccent, glowName, Fx.gradDirty = bg, accent, name, false
end

Fx.step = guard("fx", function(dt)
    if not main.Visible then return end
    local st = STYLES[F.bgStyle]
    if not st and F.bgGradient == "Off" then return end
    dt = clamp(dt or 0, 0, 0.1)
    local dts = dt * F.bgSpeed
    clock = clock + dts

    if F.bgGradient ~= "Off" then
        if Fx.gradDirty or glowName ~= F.bgGradient or glowBg ~= T.bg or glowAccent ~= accent then rebuildGlow() end
        Fx.gradient.Rotation = (35 + clock * 10) % 360
    end

    if not st then return end
    local rainbow = F.bgColor == "Rainbow"
    for i = 1, active do
        local p = pool[i]
        if p.style ~= F.bgStyle then initParticle(p, st) end
        p.y = p.y + p.vy * dts
        p.x0 = p.x0 + p.vx * dts
        if p.vy > 1 and p.y > H + 20 then
            respawn(p, st, false)
        elseif p.vy < -1 and p.y < -20 then
            respawn(p, st, false)
        end
        if p.x0 < -40 then p.x0 = p.x0 + W + 80 elseif p.x0 > W + 40 then p.x0 = p.x0 - W - 80 end
        local x = p.x0
        if p.sw > 0 then x = x + math.sin(clock * p.sws + p.ph) * p.sw end

        local a = p.a * F.bgAlpha
        if st.twinkle then a = a * (0.35 + 0.65 * (0.5 + 0.5 * math.sin(clock * 2.2 + p.ph))) end
        if st.pulse then a = a * (0.55 + 0.45 * math.sin(clock * 1.1 + p.ph)) end
        if st.flicker then a = a * (0.7 + 0.3 * math.sin(clock * 9 + p.ph * 3)) end
        local f = p.f
        if st.shrink then
            local prog = clamp(1 - p.y / H, 0, 1)
            a = a * (1 - prog * 0.8)
            local s = p.s * (1 - prog * 0.6)
            f.Size = UDim2.fromOffset(s, s)
        end
        if st.spin then
            p.rot = p.rot + p.spin * dts
            f.Rotation = p.rot
        end
        f.BackgroundTransparency = 1 - clamp(a, 0, 1)
        f.Position = UDim2.fromOffset(x, p.y)
        if rainbow then f.BackgroundColor3 = colorFor(p, st) end
    end
end)

bindAccent(function() Fx.recolor() end)
Fx.apply(true)
end
Fx.install()

------------------------------------------------------------------------------------------------
-- Aura and Trail tabs. The effect data (emitters, beams, trails, textures, attachments) is read from
-- 200_VFX_PACK_HIGH_QUALITY.rbxl and rebuilt in code at runtime on your own character. Client side only.
------------------------------------------------------------------------------------------------
Pl.vfx = {}
Pl.vfx.data = function()
    return {
ME = {"0,0,0","1","0,0,0,0;1,0,0,0","0","1","1","1,1","0","1","0","1,1","1","0","0","0","5","0,0","-360,360","0","0","1","0","0,2;1,2","0.001,0.001","0,0","0,0;1,0","1","0,0;1,0","0","0","0","11941047152"},
MB = {"1","0,1,0.39608,0.94902;1,1,0.39608,0.94902","0","0","1","1","1","0","10","13580357222","1","0","1","0,0;1,0","0.2","0.2","0"},
MT = {"1","0,0.71765,0.22745,1;1,0.71765,0.22745,1","1","1","0.6","1","0","0","0.1","101843421256922","1","0","0,1;0.19351,0.2;0.69413,0.3625;1,1","0,1;1,0"},
V = {"0,1,0.25098,0.96722;1,1,0.25098,0.96722",
"0",
"2,2",
"1",
"50",
"-10,10",
"0,5,1;0.1,5,1;0.2,5,1;0.3,5,1;0.4,5,1;0.5,5,1;0.6,5,1;0.7,5,1;0.8,5,1;0.9,5,1;1,5,1;1,5,1",
"360,360",
"0,1;0.49813,0;1,1",
"1.1",
"90699600186298",
"0.7",
"0,1,0.2549,0.97;1,1,0.2549,0.97",
"3",
"1.8,2.1",
"2",
"10",
"90,90",
"0,20,5;0.1,20,5;0.2,20,5;0.3,20,5;0.4,20,5;0.5,20,5;0.6,20,5;0.7,20,5;0.8,20,5;0.9,20,5;1,20,5;1,20,5",
"10,10",
"0,0.6,0.1;1,0.6,0.1",
"0,1;0.49938,0;1,1",
"0.1",
"0.3,0.3",
"0,0;0.5,3.7158,0.10441;1,0",
"0,0",
"0,0,0.15;0.50249,1.5375,0.15;1,0,0.15",
"0,1;0.49813,0.33125;1,1",
"5",
"13903581452",
"1,1.2",
"20",
"-200,200",
"0,0,1;0.1,0.39567,1;0.2,0.77166,1;0.3,1.149,1;0.4,1.5401,1;0.5,1.9549,1;0.6,2.4045,1;0.7,2.9027,1;0.8,3.4704,1;0.9,4.1436,1;1,5,1;1,5,1",
"0,1;0.19101,1;0.52185,0;1,1",
"3.05",
"14054635072",
"0,1;0.30337,0;1,1",
"1.8",
"15333819074",
"-2,2",
"0,0;0.1,0.39567;0.2,0.77166;0.3,1.149;0.4,1.5401;0.5,1.9549;0.6,2.4045;0.7,2.9027;0.8,3.4704;0.9,4.1436;1,5;1,5",
"0,0,0.15;0.50125,0,0.15;1,0,0.15",
"0,1;0.50062,0;1,1",
"-200,-150",
"18568837159",
"150,200",
"2.9",
"http://www.roblox.com/asset/?id=14670080222",
"15",
"0,1;0.29963,0.5;1,1",
"1.9",
"16511260690",
"3.1",
"0.9",
"0.8",
"17511047347",
"0,0,1;0.1,0.55394,1;0.2,1.0803,1;0.3,1.6087,1;0.4,2.1561,1;0.5,2.7369,1;0.6,3.3663,1;0.7,4.0638,1;0.8,4.8586,1;0.9,5.8011,1;1,7,1;1,7,1",
"11866455263",
"1.5,1.7",
"0,26,5;0.1,26,5;0.2,26,5;0.3,26,5;0.4,26,5;0.5,26,5;0.6,26,5;0.7,26,5;0.8,26,5;0.9,26,5;1,26,5;1,26,5",
"15,15",
"20,20",
"0,0,0.2;1,0,0.2",
"12878027420",
"1,1.5",
"0,0.5,0.2;1,0.5,0.2",
"10,15",
"0,0,0.15;1,0,0.15",
"0,1;0.49688,0;1,1",
"12852915048",
"0,1,0.27059,0.98111;1,1,0.27059,0.98111",
"6",
"0,0,5;0.1,2.374,5;0.2,4.63,5;0.3,6.8942,5;0.4,9.2405,5;0.5,11.73,5;0.6,14.427,5;0.7,17.416,5;0.8,20.823,5;0.9,24.862,5;1,30,5;1,30,5",
"1,1",
"0,1;0.19975,0;1,1",
"0.5",
"0.07",
"14480839965",
"0,0,5;0.1,1.9784,5;0.2,3.8583,5;0.3,5.7452,5;0.4,7.7004,5;0.5,9.7747,5;0.6,12.023,5;0.7,14.514,5;0.8,17.352,5;0.9,20.718,5;1,25,5;1,25,5",
"1,2",
"0.6",
"0,0,5;0.1,3.1654,5;0.2,6.1733,5;0.3,9.1923,5;0.4,12.321,5;0.5,15.64,5;0.6,19.236,5;0.7,23.222,5;0.8,27.763,5;0.9,33.149,5;1,40,5;1,40,5",
"https://assetgame.roblox.com/asset/?id=11037067793&assetName=DetailedCrescent1",
"0,0,5;0.1,1.6618,5;0.2,3.241,5;0.3,4.826,5;0.4,6.4683,5;0.5,8.2108,5;0.6,10.099,5;0.7,12.191,5;0.8,14.576,5;0.9,17.403,5;1,21,5;1,21,5",
"0.48",
"16877832428",
"0.59",
"113398526623218",
"0.4",
"0.49",
"130341645640774",
"0.475",
"15264805172",
"0,12,1;0.1,11.05,1;0.2,10.148,1;0.3,9.2423,1;0.4,8.3038,1;0.5,7.3081,1;0.6,6.2292,1;0.7,5.0334,1;0.8,3.671,1;0.9,2.0553,1;1,0,1;1,0,1",
"0,10,1;0.1,9.2087,1;0.2,8.4567,1;0.3,7.7019,1;0.4,6.9198,1;0.5,6.0901,1;0.6,5.191,1;0.7,4.1945,1;0.8,3.0592,1;0.9,1.7127,1;1,0,1;1,0,1",
"0,0;0.5,6.7213,0.10441;1,0",
"0,0,1;0.1,1.187,1;0.2,2.315,1;0.3,3.4471,1;0.4,4.6202,1;0.5,5.8648,1;0.6,7.2135,1;0.7,8.7082,1;0.8,10.411,1;0.9,12.431,1;1,15,1;1,15,1",
"0,0,1;0.1,1.3453,1;0.2,2.6236,1;0.3,3.9067,1;0.4,5.2363,1;0.5,6.6468,1;0.6,8.1753,1;0.7,9.8693,1;0.8,11.799,1;0.9,14.088,1;1,17,1;1,17,1",
"0,0,1;0.1,2.374,1;0.2,4.63,1;0.3,6.8942,1;0.4,9.2405,1;0.5,11.73,1;0.6,14.427,1;0.7,17.416,1;0.8,20.823,1;0.9,24.862,1;1,30,1;1,30,1",
"0,0,1;0.1,1.5827,1;0.2,3.0866,1;0.3,4.5962,1;0.4,6.1603,1;0.5,7.8198,1;0.6,9.618,1;0.7,11.611,1;0.8,13.882,1;0.9,16.575,1;1,20,1;1,20,1",
"0,1,0.14902,0.14902;1,1,0.14902,0.14902",
"1.5",
"2,2.4",
"-150,150",
"0,0.2,0.05;1,0.2,0.05",
"3,5",
"0,1;0.17955,0;0.80798,0.35625;1,1",
"16171528032",
"0,0.64706,0,0;1,0.64706,0,0",
"-1",
"0,0.1,0",
"0,1,0,0;1,1,0,0",
"2,3",
"0,2.5,0.5;0.1,2.5,0.5;0.2,2.5,0.5;0.3,2.5,0.5;0.4,2.5,0.5;0.5,2.5,0.5;0.6,2.5,0.5;0.7,2.5,0.5;0.8,2.5,0.5;0.9,2.5,0.5;1,2.5,0.5;1,2.5,0.5",
"0.2,0.2",
"0,1;0.19202,0.64375;0.83541,0.83125;1,1",
"14050038331",
"0,0.45882,0,0;1,0.45882,0,0",
"1.5,1.8",
"270,270",
"2,3.5",
"0,-0.225;1,0.3",
"0,1;0.20698,0;0.82793,0.31875;1,1",
"12363818754",
"0,1,0.18039,0.18039;1,1,0.18039,0.18039",
"0,0;0.1,0.16566,0.16566;0.2,0.30424,0.2;0.3,0.41959,0.2;0.4,0.51461,0.2;0.5,0.59149,0.2;0.6,0.65191,0.2;0.7,0.69716,0.2;0.8,0.72813,0.2;0.9,0.74544,0.2;1,0.75,0.2;1,0.75,0.2",
"0.45",
"0,1;0.086035,0;0.82668,0.3125;1,1",
"14152113700",
"0,0.21961,0,0;1,0.21961,0,0",
"2.5",
"0,7.5;0.1,7.5;0.2,7.5;0.3,7.5;0.4,7.5;0.5,7.5;0.6,7.5;0.7,7.5;0.8,7.5;0.9,7.5;1,7.5;1,7.5",
"0,0.4;1,0.4",
"0,1;0.13965,0;0.798,0;1,1",
"13816054573",
"-2",
"138453293510759",
"0,1,0.24314,0.24314;1,1,0.24314,0.24314",
"2.5,3",
"-30,30",
"0,0;0.1,1.0887,0.4;0.2,1.7937,0.4;0.3,2.2995,0.4;0.4,2.6765,0.4;0.5,2.9604,0.4;0.6,3.1721,0.4;0.7,3.3248,0.4;0.8,3.427,0.4;0.9,3.4841,0.4;1,3.5,0.4;1,3.5,0.4",
"0.15,0.25",
"0,1;0.13716,0;0.79925,0.25625;1,1",
"13556793224",
"0,0.47451,0,0;1,0.47451,0,0",
"-1.5",
"0,0;0.1,1.1044,0.5;0.2,2.0283,0.5;0.3,2.7973,0.5;0.4,3.4307,0.5;0.5,3.9432,0.5;0.6,4.3461,0.5;0.7,4.6477,0.5;0.8,4.8542,0.5;0.9,4.9696,0.5;1,5,0.5;1,5,0.5",
"13280251453",
"1.2",
"0.15",
"0,0.81569,0.14902,0.14902;1,0.81569,0.14902,0.14902",
"-15,15",
"0,0;0.1,1.259,0.6;0.2,2.3122,0.6;0.3,3.1889,0.6;0.4,3.911,0.6;0.5,4.4953,0.6;0.6,4.9546,0.6;0.7,5.2984,0.6;0.8,5.5338,0.6;0.9,5.6653,0.6;1,5.7,0.6;1,5.7,0.6",
"0.25",
"105620597187485",
"0,1,0.1451,0.1451;1,1,0.1451,0.1451",
"0,0;0.1,0.77307,0.5;0.2,1.4198,0.5;0.3,1.9581,0.5;0.4,2.4015,0.5;0.5,2.7603,0.5;0.6,3.0423,0.5;0.7,3.2534,0.5;0.8,3.3979,0.5;0.9,3.4787,0.5;1,3.5,0.5;1,3.5,0.5",
"18765326355",
"0,0.13333,0,0;1,0.13333,0,0",
"0,0;0.1,0.50556,0.50556;0.2,0.98305,0.98305;0.3,1.4615,1.4615;0.4,1.9567,1.9567;0.5,2.4815,2.4815;0.6,3.0492,3.0492;0.7,3.6769,3.6769;0.8,4.3902,4.3902;0.9,5.2331,5.2331;1,6.3,6.3;1,6.3,6.3",
"0,1;0.089776,0;0.8803,0;1,1",
"0,0;0.1,0.66263,0.4;0.2,1.217,0.4;0.3,1.6784,0.4;0.4,2.0584,0.4;0.5,2.3659,0.4;0.6,2.6077,0.4;0.7,2.7886,0.4;0.8,2.9125,0.4;0.9,2.9817,0.4;1,3,0.4;1,3,0.4",
"0.3",
"13388206804",
"0,0,-2",
"7",
"0,0.6,0,0;1,0.6,0,0",
"30,30",
"1.4,1.5",
"-3",
"-350,360",
"0,1.625,0.2;1,2.25,0.2",
"0,1;0.22943,0;0.74688,0.275;1,1",
"4",
"0,0.8,0.1451,0.1451;1,0.8,0.1451,0.1451",
"0,1;1,1",
"0,1;0.22943,0;0.72818,0.2375;1,1",
"11156590261",
"0,0,-4",
"0,0.6549,0,0;1,0.6549,0,0",
"1.1,2",
"2,2.5",
"75,75",
"0,0;0.1,0.40874,0.2;0.2,0.74551,0.2;0.3,1.0225,0.2;0.4,1.2485,0.2;0.5,1.4299,0.2;0.6,1.5716,0.2;0.7,1.6771,0.2;0.8,1.7492,0.2;0.9,1.7893,0.2;1,1.8,0.2;1,1.8,0.2",
"12844593455",
"0,0.3,0.1;1,0.3,0.1",
"103703334016211",
"0,0.7,0.2;0.1,0.81044,0.2;0.2,0.90283,0.2;0.3,0.97973,0.2;0.4,1.0431,0.2;0.5,1.0943,0.2;0.6,1.1346,0.2;0.7,1.1648,0.2;0.8,1.1854,0.2;0.9,1.197,0.2;1,1.2,0.2;1,1.2,0.2",
"90794097141486",
"3,3",
"11770638911",
"1.6",
"0,1;0.14589,0;0.74938,0.3;1,1",
"0,-2,0",
"0.15,0.15",
"0,1;0.26683,1;0.52618,0;0.74688,0.275;1,1",
"0,0.56863,0.027451,0.027451;1,0.56863,0.027451,0.027451",
"78285213969068",
"0,0;0.41272,0.1;0.54738,0.3125;1,1",
"0,0.23922,0,0;1,0.23922,0,0",
"101843421256922",
"0.01",
"0,0.38824,0.019608,0.019608;1,0.38824,0.019608,0.019608",
"10816141940",
"0.06",
"0,0.60392,0.031373,0.031373;1,0.60392,0.031373,0.031373",
"91385168333891",
"1.3",
"73601801356946",
"0.05",
"0,1;0.41272,0.1;0.54738,0.3125;1,1",
"2.2",
"4,5.7",
"25,25",
"0,0.4,0",
"-5",
"3.2",
"0,1,0.3;0.1,2.1106,0.3;0.2,2.4652,0.3;0.3,2.6937,0.3;0.4,2.856,0.3;0.5,2.9751,0.3;0.6,3.0628,0.3;0.7,3.1258,0.3;0.8,3.1683,0.3;0.9,3.1926,0.3;1,3.2,0.3;1,3.2,0.3",
"0.1,0.2",
"0,0.45,0.1;1,0.35,0.1",
"258126401",
"0,0.36863,0,0;1,0.36863,0,0",
"2.5,2.5",
"0,6;1,6",
"0,0.8;1,0.8",
"-1.9",
"-0.5",
"0,0;0.1,0.8082,0.25;0.2,1.331,0.25;0.3,1.7061,0.25;0.4,1.9859,0.25;0.5,2.1969,0.25;0.6,2.3544,0.25;0.7,2.4683,0.25;0.8,2.5448,0.25;0.9,2.5878,0.25;1,2.6,0.25;1,2.6,0.25",
"0,0,0.1;1,0,0.1",
"0.004",
"0,0.49804,0.11765,0.11765;1,1,0.32157,0.32157",
"0,0;0.1,1.461,0.4;0.2,2.4061,0.4;0.3,3.0842,0.4;0.4,3.59,0.4;0.5,3.9713,0.4;0.6,4.2561,0.4;0.7,4.4619,0.4;0.8,4.6002,0.4;0.9,4.678,0.4;1,4.7,0.4;1,4.7,0.4",
"0.008",
"0,5;1,5",
"0,0;0.1,0.77711,0.2;0.2,1.2798,0.2;0.3,1.6405,0.2;0.4,1.9096,0.2;0.5,2.1124,0.2;0.6,2.2639,0.2;0.7,2.3734,0.2;0.8,2.4469,0.2;0.9,2.4883,0.2;1,2.5,0.2;1,2.5,0.2",
"0,0;0.1,1.2434,0.3;0.2,2.0477,0.3;0.3,2.6248,0.3;0.4,3.0553,0.3;0.5,3.3798,0.3;0.6,3.6222,0.3;0.7,3.7974,0.3;0.8,3.9151,0.3;0.9,3.9813,0.3;1,4,0.3;1,4,0.3",
"0.002",
"0,0;0.1,1.0569,0.2;0.2,1.7406,0.2;0.3,2.2311,0.2;0.4,2.597,0.2;0.5,2.8729,0.2;0.6,3.0789,0.2;0.7,3.2278,0.2;0.8,3.3278,0.2;0.9,3.3841,0.2;1,3.4,0.2;1,3.4,0.2",
"0.006",
"0,0,-5",
"3.4",
"1.3,1.5",
"12,12",
"0.812",
"0,0,-6",
"3.8",
"4,5",
"50,50",
"0.802",
"0.81",
"1,1.3",
"3.5",
"0,0;0.1,0.66289,0.2;0.2,0.87316,0.2;0.3,1.008,0.2;0.4,1.1032,0.2;0.5,1.1726,0.2;0.6,1.2232,0.2;0.7,1.2592,0.2;0.8,1.283,0.2;0.9,1.2963,0.2;1,1.3,0.2;1,1.3,0.2",
"11518019293",
"0.8,1",
"2.8",
"0.814",
"0.005",
"2.4",
"0.804",
"0,0.95686,0.19608,0.19608;1,0.95686,0.19608,0.19608",
"0,0.42745,0,0;1,0.42745,0,0",
"0,1,0.16863,0.18431;1,0.12941,0,0",
"4,6",
"0,0;0.0642,1,0.3;1,1,0.3",
"0,1;0.077869,0.48125;0.84973,0.5;1,1",
"11037515093",
"5,7",
"0,0;0.0683,1,0.3;0.111,1,0.3;0.167,1,0.3;0.222,1,0.3;0.278,1,0.3;0.333,1,0.3;0.389,1,0.3;0.444,1,0.3;0.5,1,0.3;0.556,1,0.3;0.611,1,0.3;0.667,1,0.3;0.722,1,0.3;0.778,1,0.3;0.833,1,0.3;0.889,1,0.3;0.944,1,0.3;1,1,0.3",
"387290038",
"0,0.81176,0.023529,0.023529;1,0.81176,0.023529,0.023529",
"6.5",
"0,0;0.055556,0.092849,0.092849;0.11111,0.17412,0.17412;0.16667,0.24001,0.2;0.22222,0.28965,0.2;0.27778,0.32513,0.2;0.33333,0.34977,0.2;0.38889,0.36666,0.2;0.44444,0.37818,0.2;0.5,0.386,0.2;0.55556,0.39126,0.2;0.61111,0.39476,0.2;0.66667,0.39702,0.2;0.72222,0.39843,0.2;0.77778,0.39927,0.2;0.83333,0.39972,0.2;0.88889,0.39992,0.2;0.94444,0.39999,0.2;1,0.4,0.2",
"0,0,0.05;1,0,0.05",
"0,1;0.056011,0;0.82787,0.2;1,1",
"119057920510209",
"0,-2,-10",
"0.7,0.9",
"0,0.25,0.1;1,0.1,0.05",
"4,6.5",
"23,23",
"0,0;1,-3",
"0.86",
"13280146664",
"0,0,-7",
"0.9,1",
"0,1,0.5;0.1,1.1463,0.5;0.2,1.2869,0.5;0.3,1.4209,0.5;0.4,1.5473,0.5;0.5,1.6644,0.5;0.6,1.7702,0.5;0.7,1.8619,0.5;0.8,1.9351,0.5;0.9,1.9835,0.5;1,2,0.5;1,2,0.5",
"14,14",
"5.5",
"0,0.3,0.1;1,0.2,0.1",
"0,0;0.47951,0.45;1,1.3875",
"0,0.33333,0,0;1,0.33333,0,0",
"1.6,1.6",
"0,1.15;1,1.15",
"0,1;0.094262,0.38125;0.89754,0.63125;1,1",
"0,0.63529,0.11373,0.11373;1,0.63529,0.11373,0.11373",
"0,0.7,0.4;0.1,0.77314,0.4;0.2,0.84344,0.4;0.3,0.91047,0.4;0.4,0.97364,0.4;0.5,1.0322,0.4;0.6,1.0851,0.4;0.7,1.1309,0.4;0.8,1.1675,0.4;0.9,1.1918,0.4;1,1.2,0.4;1,1.2,0.4",
"0,1;0.19536,0.425;0.83333,0.65;1,1",
"0,0.42353,0,0;1,0.42353,0,0",
"0,0;0.055556,0.85626,0.6;0.11111,1.4553,0.6;0.16667,1.9171,0.6;0.22222,2.2896,0.6;0.27778,2.5977,0.6;0.33333,2.8565,0.6;0.38889,3.0758,0.6;0.44444,3.2623,0.6;0.5,3.421,0.6;0.55556,3.5555,0.6;0.61111,3.6688,0.6;0.66667,3.7629,0.6;0.72222,3.8397,0.6;0.77778,3.9005,0.6;0.83333,3.9462,0.6;0.88889,3.9777,0.6;0.94444,3.9954,0.6;1,4,0.6",
"0,1;0.14344,0.5125;0.79918,0.5;1,1",
"-0.6",
"86595654152350",
"0,0.32941,0.039216,0.039216;1,0.32941,0.039216,0.039216",
"12781853708",
"0,1;0.29918,0.4875;0.51366,0.50625;0.9153,0.99375;1,1",
"12251461261",
"13280050232",
"0,0.53333,0.062745,0.062745;1,0.53333,0.062745,0.062745",
"15687532616",
"0,1,1,1;1,1,1,1",
"0,1;1,4.21,0.6",
"0,1;0.21973,0.41875;1,1",
"11867465395",
"0,1;1,4.2077",
"-0.9",
"0,0.63922,0.63922,0.63922;1,0.63922,0.63922,0.63922",
"0,1;0.21598,0;1,1",
"0,1,0.71765,0.39608;1,1,0.71765,0.39608",
"1.3,1.6",
"0,0;0.1,2.937,1;0.2,5.525,1;0.3,7.6199,1;0.4,9.1286,1;0.5,10.079,1;0.6,10.605,1;0.7,10.861,1;0.8,10.965,1;0.9,10.996,1;1,11,1;1,11,1",
"0.0016778,0.0016778",
"0,1;0.13115,0.6;0.82923,0.7875;1,1",
"1.007",
"8133065785",
"0,1,0.69804,0.39608;1,1,0.69804,0.39608",
"0,0;0.1,3.9761,2;0.2,6.5892,2;0.3,8.4764,2;0.4,9.889,2;0.5,10.956,2;0.6,11.755,2;0.7,12.332,2;0.8,12.72,2;0.9,12.938,2;1,13,2;1,13,2",
"0.7,1.1",
"0,1;0.090164,0;0.88251,0.28125;1,1",
"0.22",
"93792772758539",
"0,0;0.1,3.0585,1;0.2,5.0686,1;0.3,6.5203,1;0.4,7.6069,1;0.5,8.428,1;0.6,9.042,1;0.7,9.4862,1;0.8,9.7847,1;0.9,9.9526,1;1,10,1;1,10,1",
"0,1;0.14617,0.41875;0.87842,0.68125;1,1",
"0.23",
"95771013563283",
"0,1,0.81176,0.5098;1,1,0.81176,0.5098",
"1.7",
"0,0;0.1,3.1151,1;0.2,5.133,1;0.3,6.5799,1;0.4,7.6575,1;0.5,8.4681,1;0.6,9.0715,1;0.7,9.5056,1;0.8,9.7951,1;0.9,9.9559,1;1,10,1;1,10,1",
"0,1;0.15984,0.63125;0.80055,0.7;1,1",
"0.21",
"13189666095",
"0,1,0.68235,0.36471;1,1,0.68235,0.36471",
"-40,40",
"0,0;0.1,3.0213,1.5;0.2,4.8579,1.5;0.3,6.1371,1.5;0.4,7.0707,1.5;0.5,7.7605,1.5;0.6,8.2646,1.5;0.7,8.6194,1.5;0.8,8.8489,1.5;0.9,8.9701,1.5;1,9,1.5;1,9,1.5",
"0.4,0.7",
"4,4",
"0.24",
"17218042034",
"0,0.27451,0.18824,0.086275;1,0.27451,0.18824,0.086275",
"0,0;0.1,3.4906,1.5;0.2,5.718,1.5;0.3,7.3037,1.5;0.4,8.4786,1.5;0.5,9.3584,1.5;0.6,10.01,1.5;0.7,10.477,1.5;0.8,10.786,1.5;0.9,10.955,1.5;1,11,1.5;1,11,1.5",
"0,1;0.11475,0.4;0.8224,0.5;1,1",
"0,1,0.76078,0.48627;1,1,0.76078,0.48627",
"0,0;0.1,1.6972,0.50333;0.2,2.7046,0.50333;0.3,3.4057,0.50333;0.4,3.9204,0.50333;0.5,4.3047,0.50333;0.6,4.59,0.50333;0.7,4.7955,0.50333;0.8,4.9334,0.50333;0.9,5.0111,0.50333;1,5.0333,0.50333;1,5.0333,0.50333",
"0,1;0.065574,0;0.89071,0;1,1",
"0.012",
"137087333353962",
"0,1,0.77255,0.51373;1,1,0.77255,0.51373",
"1.3,1.3",
"0,8.3889;1,8.3889",
"0,1;0.077869,0;0.81011,0;1,1",
"0.2",
"3060556198",
"0,1,0.72157,0.40392;1,1,0.72157,0.40392",
"0,0;0.1,3.4585,1.6778;0.2,5.4758,1.6778;0.3,6.8701,1.6778;0.4,7.8891,1.6778;0.5,8.647,1.6778;0.6,9.2072,1.6778;0.7,9.6087,1.6778;0.8,9.8762,1.6778;0.9,10.025,1.6778;1,10.067,1.6778;1,10.067,1.6778",
"-0.2",
"73721881320744",
"0,0.27451,0.19608,0.082353;1,0.27451,0.19608,0.082353",
"0,0;0.1,4.8494,2;0.2,7.896,2;0.3,10.049,2;0.4,11.637,2;0.5,12.82,2;0.6,13.693,2;0.7,14.314,2;0.8,14.722,2;0.9,14.943,2;1,15,2;1,15,2",
"0,1;0.10656,0;0.85929,0.2875;1,1",
"0.001",
"15846281508",
"0,0.14902,0.10588,0.05098;1,0.14902,0.10588,0.05098",
"0,15;1,15",
"0,1;0.27322,0.4875;0.68852,0.5;1,1",
"243664672",
"0,1,0.75294,0.40392;1,1,0.75294,0.40392",
"0,1;0.12978,0.325;0.84836,0.6375;1,1",
"0.011",
"94513258966357",
"0,0;0.1,3.6928,1.5;0.2,5.9374,1.5;0.3,7.5009,1.5;0.4,8.642,1.5;0.5,9.4851,1.5;0.6,10.101,1.5;0.7,10.535,1.5;0.8,10.815,1.5;0.9,10.963,1.5;1,11,1.5;1,11,1.5",
"16434901408",
"0,1,0.73333,0.40392;1,1,0.73333,0.40392",
"0,0;0.1,3.7382,1.5;0.2,6.1596,1.5;0.3,7.8959,1.5;0.4,9.189,1.5;0.5,10.162,1.5;0.6,10.886,1.5;0.7,11.407,1.5;0.8,11.754,1.5;0.9,11.947,1.5;1,12,1.5;1,12,1.5",
"0.009",
"92446445126490",
"0,0.27451,0.2,0.086275;1,0.27451,0.2,0.086275",
"0,0;0.1,3.8795,1.5;0.2,6.3168,1.5;0.3,8.0394,1.5;0.4,9.3092,1.5;0.5,10.256,1.5;0.6,10.954,1.5;0.7,11.451,1.5;0.8,11.777,1.5;0.9,11.954,1.5;1,12,1.5;1,12,1.5",
"0.003",
"0,1,0.64706,0.21961;1,1,0.64706,0.21961",
"4.5,4.5",
"0.33",
"0,3.5;0.626,3.5;1,4",
"0,1;0.09153,0;0.8347,0.11875;1,1",
"17828635549",
"0,1,0.76863,0.56471;1,1,0.76863,0.56471",
"-10,-10",
"0,4;1,4",
"0,1;0.22541,0.50625;0.71448,0.49375;1,1",
"13267054240",
"0,1,0.8,0.48235;1,1,0.8,0.48235",
"0.25,0.25",
"0,0.75;0.501,0.8;1,0.75",
"0,1;0.12568,0;0.83333,0.1625;1,1",
"105480580622301",
"0,1,0.8,0.45098;1,1,0.8,0.45098",
"0.1,0.15",
"0,0;0.501,3.2,0.4;1,0",
"0,-2.3625;0.087432,2.1375;0.15301,0.075;1,0",
"0,1,0.78431,0.41176;1,1,0.78431,0.41176",
"0.6,0.8",
"0,0;0.1,0.30382,0.25;0.2,0.53727,0.25;0.3,0.72017,0.25;0.4,0.86417,0.25;0.5,0.97674,0.25;0.6,1.063,0.25;0.7,1.1263,0.25;0.8,1.1693,0.25;0.9,1.1934,0.25;1,1.2,0.25;1,1.2,0.25",
"0,0,0.1;1,0",
"0,1;0.14071,0.33125;0.8265,0.55625;1,1",
"0.98",
"13712002536",
"0,0.33333,0.25882,0.078431;1,0.33333,0.25882,0.078431",
"1,1.25",
"0,0;0.1,0.25318,0.2;0.2,0.44773,0.2;0.3,0.60014,0.2;0.4,0.72014,0.2;0.5,0.81395,0.2;0.6,0.88579,0.2;0.7,0.9386,0.2;0.8,0.97439,0.2;0.9,0.99449,0.2;1,1,0.2",
"0,1;0.12022,0.1375;0.87158,0.4375;1,1",
"0.97",
"124589734711636",
"0.4,0.5",
"0,0;0.5,1.1875,0.15082;1,0",
"0,1;0.11612,0;0.77596,0.3;1,1",
"13271628051",
"-20,20",
"0.99",
"0,0;0.1,0.37977,0.25;0.2,0.67159,0.25;0.3,0.90021,0.25;0.4,1.0802,0.25;0.5,1.2209,0.25;0.6,1.3287,0.25;0.7,1.4079,0.25;0.8,1.4616,0.25;0.9,1.4917,0.25;1,1.5,0.25;1,1.5,0.25",
"0,1;0.11612,0;0.85519,0.4375;1,1",
"15846421511",
"0,1,0.79608,0.46667;1,1,0.79608,0.46667",
"0,-0.5;1,-0.5",
"0,1;0.17077,0;0.79508,0.19375;1,1",
"3052949762",
"0,1.4;1,1.4",
"89732375614879",
"-25,-25",
"0,3;1,3",
"0,-0.4;1,-0.4",
"-0.01",
"85720538267271",
"0,1,0.70588,0.2902;1,1,0.70588,0.2902",
"1.8,2",
"0,1.8,0.3;1,1.8,0.3",
"5,6",
"0,0.5;1,0.5",
"0,1;0.13388,0.4875;0.84973,0.61875;1,1;1,1",
"1.51",
"0,0.28235,0.22353,0.13333;1,0.28235,0.22353,0.13333",
"0,1;0.0956,0.7;0.496,0.375;0.55874,0.5;1,0.3",
"0,1;0.10656,0.1;0.88115,0.51875;1,1;1,1",
"1.48",
"0,0;1,1.94,0.3",
"11410124087",
"93425112299725",
"0,0.9,0.2;1,0.6,0.2",
"0,1;0.046448,0;0.8306,0.20625;1,1;1,1",
"127583435334430",
"0,1;0.11339,0.56875;0.82514,0.7625;1,1;1,1",
"1.49",
"0,1,0.79608,0.44706;1,1,0.79608,0.44706",
"250,350",
"7,7",
"0,1;0.1612,0;0.77459,0.21875;1,1",
"13280151063",
"0,1,0.70196,0.1098;1,1,0.70196,0.1098",
"0.03",
"0,1,0.82353,0.46667;1,1,0.82353,0.46667",
"0,0.29412,0.2549,0.11765;1,0.29412,0.2549,0.11765",
"0,1;0.087432,0.5;0.84836,0.50625;1,0.78125",
"0,1,0.73333,0.11765;1,1,0.73333,0.11765",
"0,1;0.09153,0.0875;0.89344,0.25;1,0.78125",
"15584631206",
"0.75",
"0,1,0.76863,0.3098;1,1,0.76863,0.3098",
"0,1;0.087432,0.5;0.78005,0.40625;1,1",
"76346066683743",
"106516568315445",
"106516975957768",
"0,1,0",
"0,0.74118,0.59216,0;1,0.74118,0.59216,0",
"1.5,2",
"0,0.2,0.1;1,0.2,0.1",
"0,-0.5625;1,1.2",
"0,1;0.29963,0;1,1",
"0,0.40392,0.27843,0.027451;1,0.40392,0.27843,0.027451",
"30",
"0,2,0.5;1,2,0.5",
"0,1;0.30087,0.25625;1,1",
"http://www.roblox.com/asset/?id=18539291909",
"0,0.31373,0.24706,0;1,0.31373,0.24706,0",
"35",
"0,0.56863,0.4,0;1,0.56863,0.4,0",
"0,0,0.5;0.1,0.82378,0.5;0.2,1.5904,0.5;0.3,2.3497,0.5;0.4,3.1299,0.5;0.5,3.9535,0.5;0.6,4.8437,0.5;0.7,5.8297,0.5;0.8,6.9544,0.5;0.9,8.2917,0.5;1,10,0.5;1,10,0.5",
"11865187518",
"0,0.36471,0.27451,0;1,0.36471,0.27451,0",
"0,0,0.5;0.1,0.65902,0.5;0.2,1.2723,0.5;0.3,1.8798,0.5;0.4,2.5039,0.5;0.5,3.1628,0.5;0.6,3.875,0.5;0.7,4.6638,0.5;0.8,5.5635,0.5;0.9,6.6333,0.5;1,8,0.5;1,8,0.5",
"0.16",
"http://www.roblox.com/asset/?id=14709236536",
"0,1,0.8,0;1,1,0.8,0",
"1.5,1.5",
"8",
"0,0,0.5;0.1,0.57665,0.5;0.2,1.1133,0.5;0.3,1.6448,0.5;0.4,2.1909,0.5;0.5,2.7674,0.5;0.6,3.3906,0.5;0.7,4.0808,0.5;0.8,4.8681,0.5;0.9,5.8042,0.5;1,7,0.5;1,7,0.5",
"13643813642",
"135597498346619",
"0.19",
"18355955490",
"13189665112",
"0,1,0.78431,0;1,1,0.78431,0",
"0,1;0.29963,0.4875;1,1",
"0,1,0.75686,0.031373;1,1,0.75686,0.031373",
"1000",
"6091341618",
"0,1;0.19725,0.50625;0.77903,0.60625;1,1",
"0,0.6,0.78039,1;1,0.6,0.78039,1",
"0,0.7125;0.5,-0.1125;1,1.1625",
"0,1;0.50187,0;1,1",
"-50,50",
"11684616485",
"0,0.47059,0.67451,1;1,0.47059,0.67451,1",
"0,0,1;0.1,0.5302,1;0.2,1.034,1;0.3,1.5397,1;0.4,2.0637,1;0.5,2.6196,1;0.6,3.222,1;0.7,3.8897,1;0.8,4.6504,1;0.9,5.5525,1;1,6.7,1;1,6.7,1",
"1.7,2",
"0,0,1;0.1,0.47481,1;0.2,0.92599,1;0.3,1.3788,1;0.4,1.8481,1;0.5,2.3459,1;0.6,2.8854,1;0.7,3.4833,1;0.8,4.1645,1;0.9,4.9724,1;1,6,1;1,6,1",
"13795988483",
"0,0.54902,0.75294,1;1,0.54902,0.75294,1",
"0,0,1;0.1,0.31654,1;0.2,0.61733,1;0.3,0.91923,1;0.4,1.2321,1;0.5,1.564,1;0.6,1.9236,1;0.7,2.3222,1;0.8,2.7763,1;0.9,3.3149,1;1,4,1;1,4,1",
"11799607237",
"0,0.42353,0.15686,0.15686;1,0.42353,0.15686,0.15686",
"0,6,1;1,6,1",
"150,150",
"0,1;0.49938,0.54375;1,1",
"11447021694",
"0,1,0.43922,0.43922;1,1,0.43922,0.43922",
"40",
"0,0.25,0.1;0.79752,0.27322,0.1;1,0",
"5,10",
"0,0.9;0.50125,-0.0375;1,0.9375",
"0,0.15,0.1;1,0.15,0.1",
"6,6",
"0,1;0.49938,0.50625;1,1",
"0,1,0.43529,0.43529;1,1,0.43529,0.43529",
"0,0;0.055556,0.44843;0.11111,0.87579;0.16667,1.2939;0.22222,1.7098;0.27778,2.1287;0.33333,2.5547;0.38889,2.9913;0.44444,3.4418;0.5,3.9099;0.55556,4.3993;0.61111,4.9143;0.66667,5.4603;0.72222,6.0439;0.77778,6.6736;0.83333,7.3611;0.88889,8.1237;0.94444,8.9878;1,10",
"0,1;0.35581,0;1,1",
"0.95",
"15011478368",
"0,3;0.35262,2.5137;0.73967,3.4426;1,3",
"0,0;0.26808,-0.4125;0.61845,0.225;0.8591,-0.2625;1,0",
"10598374841",
"0.12",
"http://www.roblox.com/asset/?id=13712002536",
"0.115",
"17000892071",
"0,0,2;0.055556,0.76233,2;0.11111,1.4888,2;0.16667,2.1995,2;0.22222,2.9067,2;0.27778,3.6189,2;0.33333,4.343,2;0.38889,5.0852,2;0.44444,5.8511,2;0.5,6.6468,2;0.55556,7.4787,2;0.61111,8.3543,2;0.66667,9.2826,2;0.72222,10.275,2;0.77778,11.345,2;0.83333,12.514,2;0.88889,13.81,2;0.94444,15.279,2;1,17,2",
"1.2,1.4",
"0,0;0.055556,0.3139;0.11111,0.61305;0.16667,0.9057;0.22222,1.1969;0.27778,1.4901;0.33333,1.7883;0.38889,2.0939;0.44444,2.4093;0.5,2.7369;0.55556,3.0795;0.61111,3.44;0.66667,3.8222;0.72222,4.2307;0.77778,4.6715;0.83333,5.1528;0.88889,5.6866;0.94444,6.2915;1,7",
"0.09",
"0.103",
"0.8,0.8",
"18452666305",
"1.4,1.4",
"14",
"0,0,2;0.055556,0.58296,2;0.11111,1.1385,2;0.16667,1.682,2;0.22222,2.2227,2;0.27778,2.7674,2;0.33333,3.3211,2;0.38889,3.8887,2;0.44444,4.4744,2;0.5,5.0828,2;0.55556,5.719,2;0.61111,6.3886,2;0.66667,7.0984,2;0.72222,7.857,2;0.77778,8.6756,2;0.83333,9.5695,2;0.88889,10.561,2;0.94444,11.684,2;1,13,2",
"14049414463",
"0,4.7541,1;1,6,1",
"0,1;0.49563,0;1,1",
"0,1,0.48235,0.48235;1,1,0.48235,0.48235",
"0,0;0.2011,1.0929;1,0",
"0,1.5;1,0",
"0,1;0.49688,0.00625;1,1",
"0.5,0.5",
"0,1,0.47451,0.47451;1,1,0.47451,0.47451",
"0,2.5,0.5;1,2.5,0.5",
"0,0.51765,0.19216,0.19216;1,0.51765,0.19216,0.19216",
"0,1;0.50062,0.86875;1,1",
"0,1,0.47059,0.47059;1,1,0.47059,0.47059",
"0,0;1,2.79,0.5",
"60,60",
"0,2;1,2.68,0.5",
"360,-360",
"0,1;0.23596,0;1,1",
"13368444414",
"75",
"0,0.25,0.15;0.799,0.25,0.15;1,0",
"0,0,0.2;1,0.225,0.2",
"0,1;0.22097,1;0.4794,0;1,1",
"https://assetgame.roblox.com/asset/?id=12363817291&assetName=lines_6",
"0.7,0.7",
"0,0;1,5.6831,1",
"0,1;0.18976,0;1,1",
"-300,300",
"0,0;1,3.77,1",
"0,2",
"15011468690",
"http://www.roblox.com/asset/?id=12622924065",
"180,180",
"0,3.5,0.5;1,3,0.5",
"0,1,0.5;1,1,0.5",
"0,1,0.078431,0.4;1,1,0.078431,0.4",
"3.2,3.7",
"45,45",
"0,0;1,0.45,0.1",
"0,1;0.27341,1;0.45194,1;0.70287,0;1,1",
"7216848401",
"0,0,2;0.1,0.96092,2;0.2,2.0919,2;0.3,3.5042,2;0.4,5.4002,2;0.5,7.5242,2;0.6,8.8808,2;0.7,9.6903,2;0.8,10.246,2;0.9,10.665,2;1,11,2;1,11,2",
"0,1;0.17603,0;1,1",
"0.04",
"15441275183",
"0,0,2;0.1,0.6115,2;0.2,1.3312,2;0.3,2.23,2;0.4,3.4365,2;0.5,4.7881,2;0.6,5.6514,2;0.7,6.1666,2;0.8,6.5203,2;0.9,6.787,2;1,7,2;1,7,2",
"12",
"0,0,2;0.1,0.78621,2;0.2,1.7116,2;0.3,2.8671,2;0.4,4.4183,2;0.5,6.1561,2;0.6,7.2661,2;0.7,7.9285,2;0.8,8.3833,2;0.9,8.7261,2;1,9,2;1,9,2",
"0,1;0.2035,0;1,1",
"129596865128056",
"0,1,0.18824,0.40392;1,1,0.18824,0.40392",
"0.55",
"0,1,0.15294,0.41961;1,1,0.15294,0.41961",
"0,1,0.11765,0.47059;1,1,0.11765,0.47059",
"0.08",
"0,4,0.5;1,4,0.5",
"0,0,0.3;1,0,0.3",
"0,1;0.094881,0;1,1",
"0,0;0.302,0.328,0.05;0.78926,0.21858,0.015096;1,0",
"-4",
"0,-1.8,0",
"0,-0.06;1,-0.06",
"0,1;0.35081,0;1,1",
"2065072762",
"0,4,0.5;1,3.6066,0.5",
"0,1;0.29963,0.4625;1,1",
"-7",
"http://www.roblox.com/asset/?id=12302665387",
"0,1;0.29838,0.48125;1,1",
"0,1;0.30087,0.55625;1,1",
"-6.5",
"-3.5",
"0,1,0.066667,0.39216;1,1,0.066667,0.39216",
"0,0;1,3.224",
"0,1;0.4819,0;1,1",
"90967051533696",
"0,0;1,1.3661",
"120333377288856",
"0,0;1,0.98361",
"0,1,0.062745,0.42353;1,1,0.062745,0.42353",
"0,1.5;0.5,2.0219;1,1.5",
"8.5",
"0,0;0.1,1.8596,0.7;0.2,3.0687,0.7;0.3,3.9373,0.7;0.4,4.5852,0.7;0.5,5.0733,0.7;0.6,5.4372,0.7;0.7,5.6995,0.7;0.8,5.8749,0.7;0.9,5.9729,0.7;1,6,0.7;1,6,0.7",
"0,1;0.18579,0.45625;0.72818,0.6625;1,1",
"7.5",
"0,-30,0",
"1.3,1.55",
"0,0;0.101,0.35,0.07;0.863,0.35,0.07;1,0",
"30,40",
"0,1;0.23192,0;0.79302,0.3;1,1",
"0,0;0.1,2.4795,1;0.2,4.0916,1;0.3,5.2498,1;0.4,6.1136,1;0.5,6.7644,1;0.6,7.2496,1;0.7,7.5993,1;0.8,7.8332,1;0.9,7.9638,1;1,8,1;1,8,1",
"12104767407",
"0.15,0.2",
"25",
"-360,306",
"0,0;0.16,3.81,0.5;0.61222,1.0625;0.8591,0.25;1,0",
"0,0.1125;0.28429,0.3375;0.75187,-0.5625;1,0.2625",
"0,1,0.93333,0.43529;1,1,0.93333,0.43529",
"0,0;0.50137,1.5625,0.3;1,0",
"0,2.4;0.079235,-3;0.39617,-0.075;1,0",
"0,1;0.18306,0;0.81557,0.25625;1,1",
"0,1,0.96078,0.41176;1,1,0.96078,0.41176",
"1.75,2",
"-250,-150",
"0,4,0.3;1,4,0.3",
"8,8",
"0,1;0.20628,0.5375;0.86475,0.73125;1,1",
"10263067827",
"0,1,0.96471,0.49412;1,1,0.96471,0.49412",
"1.75,1.75",
"0,1;0.15301,0;0.79918,0.30625;1,1",
"8114033129",
"0,1,0.97647,0.24314;1,1,0.97647,0.24314",
"0,0;0.1,2.9139,0.5;0.2,3.9186,0.5;0.3,4.5663,0.5;0.4,5.0263,0.5;0.5,5.3638,0.5;0.6,5.6121,0.5;0.7,5.7905,0.5;0.8,5.9106,0.5;0.9,5.9794,0.5;1,6,0.5;1,6,0.5",
"92353261735516",
"20,25",
"17451596749",
"0,4,0.4;1,4,0.4",
"0,1;0.19672,0.225;0.87022,0.5375;1,1",
"0,1,1,0.5098;1,1,1,0.5098",
"0,-0.25;1,-0.25",
"1.35",
"84427792951578",
"150,250",
"17,22",
"11349507100",
"5,5",
"0,1;0.45194,0.79375;1,1",
"12683695494",
"-460,360",
"0,1;0.41823,0.05625;1,1",
"0,1;0.29963,0.225;1,1",
"0,0.75686,0.10196,0.81569;1,0.75686,0.10196,0.81569",
"0,0.76471,0.043137,0.75294;1,0.76471,0.043137,0.75294",
"0,0.80392,0.082353,0.82745;1,0.80392,0.082353,0.82745",
"0,0;0.5,0.328,0.1;1,0",
"0,-0.5,0.15;1,-0.5,0.15",
"0,1;0.30087,0.64375;1,1",
"-1.2",
"0,0.76863,0.20784,0.80784;1,0.76863,0.20784,0.80784",
"0,0,2;0.1,1.1095,2;0.2,2.1459,2;0.3,3.172,2;0.4,4.2217,2;0.5,5.3213,2;0.6,6.4977,2;0.7,7.7839,2;0.8,9.2279,2;0.9,10.911,2;1,13,2;1,13,2",
"0,1;0.24594,0;1,1",
"0,0,2;0.1,0.85345,2;0.2,1.6507,2;0.3,2.44,2;0.4,3.2474,2;0.5,4.0933,2;0.6,4.9982,2;0.7,5.9876,2;0.8,7.0984,2;0.9,8.3927,2;1,10,2;1,10,2",
"0,1;0.50062,0.04375;1,1",
"0,0.44314,0.058824,0.47843;1,0.44314,0.058824,0.47843",
"0,0.42745,0.015686,0.40784;1,0.42745,0.015686,0.40784",
"0.02",
"-100,100",
"0,0,2;0.1,0.68276,2;0.2,1.3205,2;0.3,1.952,2;0.4,2.5979,2;0.5,3.2747,2;0.6,3.9986,2;0.7,4.7901,2;0.8,5.6787,2;0.9,6.7142,2;1,8,2;1,8,2",
"13580352351",
"0,0.91765,0.12549,0.98824;1,0.91765,0.12549,0.98824",
"0,0.58824,0,0.66667;1,0.58824,0,0.66667",
"0,0.3,0.05;1,0.3,0.05",
"6.5,6.5",
"0,1;0.30712,0.11875;1,1",
"16444981264",
"0,0.81176,0.10196,0.87451;1,0.81176,0.10196,0.87451",
"0,0.72157,0.054902,0.63137;1,0.72157,0.054902,0.63137",
"0,0;1,3.2787,0.5",
"0,1;0.50062,0.01875;1,1",
"12402916748",
"0,2.2;1,2.2",
"0,1;0.50062,0.50625;1,1",
"8030746658",
"0,1,0.098039,0.98431;1,1,0.098039,0.98431",
"0,1;0.45318,0.58125;1,1",
"14200879082",
"0,0;1,2.9508,0.5",
"12402918546",
"0,0;1,3.4426,0.5",
"0,2.5;0.7,2.5;1,4.4809",
"http://www.roblox.com/asset/?id=5356568662",
"0,0.68627,0.039216,0.7451;1,0.68627,0.039216,0.7451",
"0,0.35,0.1;1,0.35,0.1",
"0,1;0.49813,0.425;1,1",
"0,4,0.1;1,4,0.1",
"http://www.roblox.com/asset/?id=387288028",
"0,1,0.2;1,1,0.2",
"0,0,0.15;0.173,-0.375,0.15;0.547,0.112,0.15;0.812,-0.338,0.15;1,0,0.15",
"0,1;0.402,0;1,1",
"0,0.84314,0.078431,0.87059;1,0.84314,0.078431,0.87059",
"0,2;1,3.01,0.5",
"73401626133942",
"0,0;1,1.9672,0.5",
"0,0,0,0;1,0,0,0",
"15398091007",
"0,1;0.402,0.2625;0.69913,0.25;1,1",
"0,0.81961,0.035294,0.8902;1,0.81961,0.035294,0.8902",
"136845497262223",
"-0.4",
"0,1;0.49938,0.39375;1,1",
"11726473936",
"0,0.58039,1,0.60784;1,0.58039,1,0.60784",
"1.2,1.5",
"0,0,2;0.055556,0.32859,2;0.11111,0.63736,2;0.16667,0.93618,2;0.22222,1.231,2;0.27778,1.526,2;0.33333,1.8244,2;0.38889,2.129,2;0.44444,2.4425,2;0.5,2.7674,2;0.55556,3.1067,2;0.61111,3.4635,2;0.66667,3.8417,2;0.72222,4.246,2;0.77778,4.6826,2;0.83333,5.16,2;0.88889,5.6903,2;0.94444,6.2926,2;1,7,2",
"16997086012",
"0,0.59216,1,0.65882;1,0.59216,1,0.65882",
"0,0,2;0.055556,0.65718,2;0.11111,1.2747,2;0.16667,1.8724,2;0.22222,2.462,2;0.27778,3.052,2;0.33333,3.6488,2;0.38889,4.2581,2;0.44444,4.885,2;0.5,5.5349,2;0.55556,6.2134,2;0.61111,6.927,2;0.66667,7.6834,2;0.72222,8.492,2;0.77778,9.3652,2;0.83333,10.32,2;0.88889,11.381,2;0.94444,12.585,2;1,14,2",
"0,1;0.49813,0.75625;1,1",
"0,0.30196,0.51765,0.3098;1,0.30196,0.51765,0.3098",
"0,0.2549,1,0.2549;1,0.2549,1,0.2549",
"0,0.56863,1,0.5451;1,0.56863,1,0.5451",
"0,0,2;0.055556,0.28165,2;0.11111,0.54631,2;0.16667,0.80244,2;0.22222,1.0551,2;0.27778,1.308,2;0.33333,1.5638,2;0.38889,1.8249,2;0.44444,2.0936,2;0.5,2.3721,2;0.55556,2.6629,2;0.61111,2.9687,2;0.66667,3.2929,2;0.72222,3.6394,2;0.77778,4.0137,2;0.83333,4.4228,2;0.88889,4.8774,2;0.94444,5.3936,2;1,6,2",
"0.11",
"0,8,2;0.055556,8,2;0.11111,8,2;0.16667,8,2;0.22222,8,2;0.27778,8,2;0.33333,8,2;0.38889,8,2;0.44444,8,2;0.5,8,2;0.55556,8,2;0.61111,8,2;0.66667,8,2;0.72222,8,2;0.77778,8,2;0.83333,8,2;0.88889,8,2;0.94444,8,2;1,8,2",
"0,0,2;0.055556,0.23471,2;0.11111,0.45526,2;0.16667,0.6687,2;0.22222,0.87929,2;0.27778,1.09,2;0.33333,1.3031,2;0.38889,1.5207,2;0.44444,1.7446,2;0.5,1.9767,2;0.55556,2.2191,2;0.61111,2.4739,2;0.66667,2.7441,2;0.72222,3.0329,2;0.77778,3.3447,2;0.83333,3.6857,2;0.88889,4.0645,2;0.94444,4.4947,2;1,5,2",
"89925372009251",
"0,1;0.49688,0.7375;1,1",
"0.015",
"13800461961",
"0,0.59216,1,0.52157;1,0.59216,1,0.52157",
"0,0.1,0.05;0.799,0.1,0.05;1,0",
"12159555294",
"0,0.64706,1,0.67843;1,0.64706,1,0.67843",
"0,0.22,0.1;0.799,0.22,0.1;1,0",
"0,0.56078,1,0.56078;1,0.56078,1,0.56078",
"80,100",
"0,2,0.3;1,2,0.3",
"0,0.6,0.3;1,0.6,0.3",
"0,1;0.50187,0.74375;1,1",
"0,3,0.2;1,3,0.2",
"0,1;0.49813,0.5;1,1",
"-1.1",
"0,0.58039,1,0.67843;1,0.58039,1,0.67843",
"0,0.65,0.2;1,0.65,0.2",
"0,1;0.50062,0.65625;1,1",
"13803462600",
"0,0.53333,0.99608,0.58824;1,0.53333,0.99608,0.58824",
"0,0.47451,0.82745,0.52157;1,0.47451,0.82745,0.52157",
"0,0;1,4,0.2",
"0,1;0.14357,0.8375;1,1",
"0,0.33725,0.18431,0;1,0.33725,0.18431,0",
"0,1;0.088639,1;0.4432,0;1,1",
"12681311322",
"0,0.36471,0.24314,0.047059;1,0.36471,0.24314,0.047059",
"0,0,1;0.1,0.46054,1;0.2,0.86576,1;0.3,1.2523,1;0.4,1.6396,1;0.5,2.0422,1;0.6,2.4739,1;0.7,2.9512,1;0.8,3.4976,1;0.9,4.1525,1;1,5,1;1,5,1",
"0,0,1;0.1,0.5987,1;0.2,1.1255,1;0.3,1.6279,1;0.4,2.1314,1;0.5,2.6548,1;0.6,3.216,1;0.7,3.8366,1;0.8,4.5469,1;0.9,5.3982,1;1,6.5,1;1,6.5,1",
"0,0.27451,0.16078,0.031373;1,0.27451,0.16078,0.031373",
"0,0,1;0.1,0.36843,1;0.2,0.69261,1;0.3,1.0018,1;0.4,1.3117,1;0.5,1.6337,1;0.6,1.9791,1;0.7,2.361,1;0.8,2.7981,1;0.9,3.322,1;1,4,1;1,4,1",
"0.13",
"13580367777",
"0.14",
"0,0.33725,0.17255,0;1,0.33725,0.17255,0",
"-360,3360",
"0,1.7,0.5;1,1.7,0.5",
"0,1.2,0.5;1,1.2,0.5",
"0,0.9,0.5;1,0.9,0.5",
"0,1,0.59608,0.99216;1,1,0.59608,0.99216",
"600,600",
"-180,180",
"0,3;0.35411,4.125;0.70449,0;0.86908,2.3125;1,0",
"0.01,0.01",
"0,0.2;0.82294,0.78125;1,1",
"7216847765",
"0,0.97255,0.77255,1;1,0.97255,0.77255,1",
"100,100",
"0,1;0.5,3.125;1,0",
"0,0.5;0.47631,0.13125;1,0.5",
"https://assetgame.roblox.com/asset/?id=12363855871&assetName=spirowires_9",
"-5,0,5",
"0,0.88627,0.61569,1;1,0.88627,0.61569,1",
"0,0.2;0.99501,1;1,1",
"6475162564",
"0,0,12",
"0,0.95686,0.38039,1;1,0.95686,0.38039,1",
"20.04",
"20,180",
"0,0;1,-0.3375",
"0,0;1,1",
"14198018713",
"0,0.93725,0.68627,1;1,0.93725,0.68627,1",
"12191903502",
"1.7,2.2",
"0,0.3;1,0.3",
"0,1;0.50437,0.53125;1,1",
"0,0;0.5,0.2,0.1;1,0",
"0,1.95;0.40025,-0.0375;0.79925,0;1,1.0875",
"0,1;0.49938,0.76875;1,1",
"http://www.roblox.com/asset/?id=9499725747",
"0,0,1;0.1,0.62205,1;0.2,1.1791,1;0.3,1.717,1;0.4,2.2606,1;0.5,2.8285,1;0.6,3.4391,1;0.7,4.1147,1;0.8,4.8871,1;0.9,5.8104,1;1,7,1;1,7,1",
"0,0,1;0.1,0.71091,1;0.2,1.3476,1;0.3,1.9623,1;0.4,2.5835,1;0.5,3.2326,1;0.6,3.9305,1;0.7,4.7026,1;0.8,5.5853,1;0.9,6.6404,1;1,8,1;1,8,1",
"9",
"0.18",
"0,0,1;0.1,0.44432,1;0.2,0.84224,1;0.3,1.2265,1;0.4,1.6147,1;0.5,2.0203,1;0.6,2.4565,1;0.7,2.9391,1;0.8,3.4908,1;0.9,4.1503,1;1,5,1;1,5,1",
"0,0,1;0.1,0.39989,1;0.2,0.75801,1;0.3,1.1038,1;0.4,1.4532,1;0.5,1.8183,1;0.6,2.2109,1;0.7,2.6452,1;0.8,3.1417,1;0.9,3.7352,1;1,4.5,1;1,4.5,1",
"0,-5,0",
"35,35",
"0,1,0.96078,0.53725;1,1,0.96078,0.53725",
"0,1,0.9451,0.64314;1,1,0.9451,0.64314",
"0,1,1,0.61176;1,1,1,0.61176",
"0.6,0.6",
"0,3,2;1,3,2",
"11492870634",
"13791494193",
"0,0,1,0.4;1,0,1,0.4",
"0,0;1,6.776,0.5",
"0,1;0.22222,0;1,1",
"12779603482",
"0,0;1,5.7377",
"12906276200",
"0,0,1,0.41569;1,0,1,0.41569",
"0,0;1,5.19,0.5",
"0,1;0.19725,0;1,1",
"0,2,0",
"0,0,1,0.46667;1,0,1,0.46667",
"0,0.1;1,0.1",
"0,1;0.26092,0;1,1",
"9841301023",
"0,0.71765,0,1;1,0.71765,0,1",
"0,1;0.072409,1;0.17978,1;0.52434,0.025;1,1",
"17391818367",
"0,0.72549,0,0.92549;1,0.72549,0,0.92549",
"0,0;1,6.3934,1",
"0,1;0.196,0;1,1",
"0,0;1,9.071,0.92896",
"0,1;0.22347,0.7375;1,1",
"15013979783",
"0,0.75294,0.0039216,1;1,0.75294,0.0039216,1",
"0,2;1,3.6612",
"0,1;0.26342,0;0.96255,1;1,1",
"0,0.92896;1,1.7",
"-2.1",
"13013256540",
"0,0,0.18431,0.015686;1,0,0.18431,0.015686",
"0,1.7;1,1.7",
"0,0.14,0.1;0.799,0.14,0.1;1,0",
"0,0;1,0.0375",
"0,1;0.20724,0;1,1",
"3.5,4",
"0,0;1,7.6503,1",
"0,0.1,0.1;1,1;1,1",
"0,0.047059,0.31373,0;1,0.047059,0.31373,0",
"0,0;1,8.8525,1",
"0,1;0.19351,0;1,1",
"0,0;1,7.8689,1",
"0,4;1,7.2678,1",
"0,1;0.196,0.60625;1,1",
"12830011666",
"0,-0.1;0.1,0.059313;0.2,0.65035;0.3,1.6187;0.4,2.8935;0.5,4.4222;0.6,6.1664;0.7,8.0968;0.8,10.191;0.9,12.43;1,14.8;1,14.8",
"0,-1,0",
"0,0.031373,0.30196,0;1,0.031373,0.30196,0",
"0,1;0.35456,0;1,1",
"0,0,0.31373,0.035294;1,0,0.31373,0.035294",
"0,0.035294,0.33333,0;1,0.035294,0.33333,0",
"0,0;1,3.6612,0.5",
"0,1;0.40075,0.625;1,1",
"0,0;1,3.0055,0.5",
"0,1;0.40699,0;1,1",
"0,0.027451,0.2902,0;1,0.027451,0.2902,0",
"0,0.8;0.598,0.8;1,2",
"http://www.roblox.com/asset/?id=15088735979",
"0,0;1,2.08,0.5",
"0,0,0.32941,0;1,0,0.32941,0",
"0,1;0.32959,0.95;1,1",
"-3.9",
"0,1;0.2372,0;1,1",
"12386363554",
"0.93",
"0,1;0.32584,0;1,1",
"11841348746",
"16924869176",
"0,0.10588,0.29804,0;1,0.10588,0.29804,0",
"3.2,3.2",
"-1.5,-1.5",
"0,0,0.1;1,0.188,0.1",
"0,1;0.27466,0;1,1",
"0,1,0.98431,0.47451;1,1,0.98431,0.47451",
"0,2.5;1,3.06,0.5",
"0,1;0.22222,0.1375;1,1",
"0,0;0.11471,0.2625;0.28554,-0.1875;0.4813,0.4125;0.64713,-0.3;0.8005,0.3;0.90898,-0.4875;1,0",
"0,1;0.49313,0.425;1,1",
"6909741538",
"0,0.9;1,0",
"0,1.3875;1,-3",
"0,1;0.37453,0.28125;1,1",
"14960943986",
"0,0.99216,1,0.54902;1,0.99216,1,0.54902",
"0,1;0.33208,0;1,1",
"http://www.roblox.com/asset/?id=12222002958",
"0,1,0.97647,0.65098;1,1,0.97647,0.65098",
"0,4.15,0.5;1,4.54,0.5",
"0,1;0.49813,0.93125;1,1",
"11381560992",
"0,1;0.33084,0.6125;1,1",
"14054642335",
"0,0.12,0.05;0.876,0.12,0.05;1,0",
"0,0.5;1,1.24,0.2",
"0,1;0.20599,1;0.4769,0.025;1,1",
"11392234336",
"-3,3",
"0,0.99216,1,0.64314;1,0.99216,1,0.64314",
"-400,400",
"0,0;1,6.5,1",
"0.5,1",
"0,1;0.26841,0;1,1",
"13272096695",
"0,0;1,5.08,0.5",
"0,1;0.49064,0.71875;1,1",
"12402878994",
"0,0.98039,1,0.64314;1,0.98039,1,0.64314",
"0,8;1,8",
"0,1;0.4794,0.79375;1,1",
"0,1,1,0.54902;1,1,1,0.54902",
"0,0;1,7.541,0.5",
"0,1;0.4819,0.5875;1,1",
"0,0.96078,1,0.52941;1,0.96078,1,0.52941",
"0,2.5;1,2.5",
"0,-1.2;0.19077,-1.95;0.40274,-0.7125;0.6197,-2.025;0.8192,-0.825;1,-1.3125",
"0,1,0.95686,0.48627;1,1,0.95686,0.48627",
"0,1;1,2.2404",
"0,1;0.49938,0.46875;1,1",
"0,1,0.98824,0.61176;1,1,0.98824,0.61176",
"0,1.3;1,1.3",
"0,0.5;0.18703,0.225;0.42145,0.6375;0.63716,0.15;0.85411,0.825;1,0.5",
"0,1;0.29089,0;1,1",
"-0.1",
"0,1,0.98431,0.57255;1,1,0.98431,0.57255",
"0,1;0.20974,0;1,1",
"98161445784635",
"0,1,0.97255,0.61176;1,1,0.97255,0.61176",
"1.7,1.7",
"0,0;1,4.86,0.5",
"0,1,1,0.57255;1,1,1,0.57255",
"15398097961",
"0,1;0.17603,0.49375;0.79276,0.78125;0.92634,1;1,1",
"-5,5",
"0,0;1,1.4754",
"0,-0.7;1,-0.7",
"0,1;0.23221,0;1,1",
"97371691119032",
"-7,7",
"0,5.0273;1,6",
"0,1;0.26342,0.675;1,1",
"15501803559",
"0,1;0.697,1;1,3.0055",
"0,1;0.35206,0.35;0.46567,0.25;1,1",
"14221498728",
"0,0;1,4.04,0.5",
"0,1;0.30587,0.71875,0.2;1,1",
"http://www.roblox.com/asset/?id=6900421146",
"0,1.6393;1,2.2404",
"0,1;0.17353,0;1,1",
"-1.7",
"1,1.6",
"3,3.5",
"0,0,0.1;1,0.3,0.1",
"0,1;0.50811,0;1,1",
"8599882518",
"0,1,0.50196,0;1,1,0.50196,0",
"0,0;1,8.7978,1",
"0,1;0.18477,0;1,1",
"0,0.88235,0.17647,0;1,1,0.63529,0",
"0,0;1,4.43,1",
"12865656309",
"7.5,7.5",
"0,1;0.29463,0;1,1",
"16504812196",
"0,3,0",
"0,0,0.066667,1;1,0,0.066667,1",
"0,0.45,0.2;1,0.45,0.2",
"0,1;0.22846,0;1,1",
"0,0.015686,1,0;1,0.015686,1,0",
"0,0.35,0.05;1,0.35,0.05",
"13992224965",
"0,1,0,0.015686;1,1,0,0.015686",
"13973317169",
"0,5,0",
"0,0.4902,0,0.007843;1,0.4902,0,0.007843",
"0,0.5,0.2;0.7989,0.54645,0.2;1,0",
"0,0;1,0.7125",
"0,1;0.25468,0;1,1",
"3,4",
"0,18,3;0.055556,18,3;0.11111,18,3;0.16667,18,3;0.22222,18,3;0.27778,18,3;0.33333,18,3;0.38889,18,3;0.44444,18,3;0.5,18,3;0.55556,18,3;0.61111,18,3;0.66667,18,3;0.72222,18,3;0.77778,18,3;0.83333,18,3;0.88889,18,3;0.94444,18,3;1,18,3",
"0,1;0.201,0.9125;1,1",
"0,1;0.2422,0;1,1",
"15416628892",
"0,1;0.201,0;1,1",
"0,0.44314,0,0;1,0.44314,0,0",
"0,1;0.20225,0.69375;1,1",
"0,10,0",
"0,0.63529,0,0.011765;1,0.63529,0,0.011765",
"0,1,0.2;1,0.8,0.2",
"0,1;0.25218,0;1,1",
"13520102559",
"0,0.43529,0,0.007843;1,0.43529,0,0.007843",
"0,16,3;0.055556,16,3;0.11111,16,3;0.16667,16,3;0.22222,16,3;0.27778,16,3;0.33333,16,3;0.38889,16,3;0.44444,16,3;0.5,16,3;0.55556,16,3;0.61111,16,3;0.66667,16,3;0.72222,16,3;0.77778,16,3;0.83333,16,3;0.88889,16,3;0.94444,16,3;1,16,3",
"0.001,1",
"0,0.9,0.3;1,0.9,0.3",
"0,1;0.23845,0.61875;1,1",
"0,0.4,0,0.0078432;1,0.4,0,0.0078432",
"0.7,0.85",
"0,10;1,10",
"17,17",
"0,1;0.3608,0;1,1",
"0,0,3;0.1,2.374,3;0.2,4.63,3;0.3,6.8942,3;0.4,9.2405,3;0.5,11.73,3;0.6,14.427,3;0.7,17.416,3;0.8,20.823,3;0.9,24.862,3;1,30,3;1,30,3",
"0,1;0.1573,0.61875;1,1",
"0,0.40784,0,0.0078432;1,0.40784,0,0.0078432",
"0,0.01,3;0.055556,1.3145,3;0.11111,2.5643,3;0.16667,3.7906,3;0.22222,5.0128,3;0.27778,6.2445,3;0.33333,7.4968,3;0.38889,8.779,3;0.44444,10.101,3;0.5,11.471,3;0.55556,12.901,3;0.61111,14.402,3;0.66667,15.989,3;0.72222,17.68,3;0.77778,19.498,3;0.83333,21.476,3;0.88889,23.661,3;0.94444,26.126,3;1,29,3",
"0,1;0.20474,0;1,1",
"0,0.01,3;0.055556,1.2695,3;0.11111,2.4761,3;0.16667,3.6602,3;0.22222,4.8402,3;0.27778,6.0295,3;0.33333,7.2385,3;0.38889,8.4766,3;0.44444,9.7526,3;0.5,11.076,3;0.55556,12.456,3;0.61111,13.906,3;0.66667,15.438,3;0.72222,17.07,3;0.77778,18.826,3;0.83333,20.736,3;0.88889,22.845,3;0.94444,25.226,3;1,28,3",
"0,0.01;0.055556,0.05455;0.11111,0.097227;0.16667,0.13911;0.22222,0.18084;0.27778,0.22291;0.33333,0.26567;0.38889,0.30946;0.44444,0.35459;0.5,0.4014;0.55556,0.45022;0.61111,0.50149;0.66667,0.55568;0.72222,0.61342;0.77778,0.67551;0.83333,0.74306;0.88889,0.81768;0.94444,0.90187;1,1",
"0,0.01,3;0.055556,1.8095,3;0.11111,3.5334,3;0.16667,5.2251,3;0.22222,6.9111,3;0.27778,8.6102,3;0.33333,10.338,3;0.38889,12.106,3;0.44444,13.929,3;0.5,15.82,3;0.55556,17.792,3;0.61111,19.863,3;0.66667,22.052,3;0.72222,24.384,3;0.77778,26.893,3;0.83333,29.621,3;0.88889,32.635,3;0.94444,36.036,3;1,40,3",
"0,0.51765,0,0.0078431;0.37024,0.8,0,0.011765;0.68339,0.44314,0,0.015686;1,0.51765,0,0.0078431",
"0,0.01,3;0.1,2.7148,3;0.2,5.3019,3;0.3,7.9036,3;0.4,10.597,3;0.5,13.448,3;0.6,16.525,3;0.7,19.918,3;0.8,23.762,3;0.9,28.289,3;1,34,3;1,34,3",
"0.7,1",
"0,0.01,3;0.1,1.6008,3;0.2,3.1222,3;0.3,4.6523,3;0.4,6.2366,3;0.5,7.913,3;0.6,9.7227,3;0.7,11.718,3;0.8,13.979,3;0.9,16.641,3;1,20,3;1,20,3",
"12482525722",
"0,1;0.1985,0.4875;1,1",
"0,0.51765,0,0.0078431;1,0.51765,0,0.0078431",
"0,0.01,3;0.1,1.9191,3;0.2,3.745,3;0.3,5.5813,3;0.4,7.4825,3;0.5,9.4944,3;0.6,11.666,3;0.7,14.061,3;0.8,16.774,3;0.9,19.969,3;1,24,3;1,24,3",
"13582043821",
"0,0.4902,0,0.015686;1,0.4902,0,0.015686",
"0,0.01,3;0.055556,1.1345,3;0.11111,2.2118,3;0.16667,3.2689,3;0.22222,4.3225,3;0.27778,5.3843,3;0.33333,6.4637,3;0.38889,7.5691,3;0.44444,8.7084,3;0.5,9.8898,3;0.55556,11.122,3;0.61111,12.416,3;0.66667,13.784,3;0.72222,15.242,3;0.77778,16.809,3;0.83333,18.514,3;0.88889,20.398,3;0.94444,22.523,3;1,25,3",
"0,1;0.036205,0.5875;0.097378,0.33125;0.13983,0.16875;0.18727,0.1;0.24095,0.14375;0.27778,0.18877;0.33333,0.26014;0.38889,0.3391;0.44444,0.42318;0.5,0.50973;0.55556,0.596;0.61111,0.67929;0.66667,0.75702;0.72222,0.82688;0.77778,0.88686;0.83333,0.93528;0.88889,0.97086;0.94444,0.99265;1,1",
"17087191375",
"0,0.33725,0,0.0039217;1,0.33725,0,0.0039217",
"0.1,2",
"0,1,0.2549,0.26667;1,1,0.2549,0.26667",
"0,0.01,3;0.055556,0.45955,3;0.11111,0.8902,3;0.16667,1.3128,3;0.22222,1.734,3;0.27778,2.1584,3;0.33333,2.5899,3;0.38889,3.0318,3;0.44444,3.4873,3;0.5,3.9595,3;0.55556,4.4523,3;0.61111,4.9695,3;0.66667,5.5164,3;0.72222,6.099,3;0.77778,6.7256,3;0.83333,7.4073,3;0.88889,8.1602,3;0.94444,9.0098,3;1,10,3",
"0,0,0.2;1,1.0125,0.2",
"0,1;0.1623,0;1,1",
"0,0.72549,0,0.011765;1,0.72549,0,0.011765",
"0,1;0.22222,0.6125;1,1",
"0,0.36863,0,0.0078431;1,0.36863,0,0.0078431",
"0,0.01,3;0.055556,1.0445,3;0.11111,2.0356,3;0.16667,3.0081,3;0.22222,3.9774,3;0.27778,4.9542,3;0.33333,5.9472,3;0.38889,6.9641,3;0.44444,8.0122,3;0.5,9.0991,3;0.55556,10.233,3;0.61111,11.423,3;0.66667,12.682,3;0.72222,14.023,3;0.77778,15.465,3;0.83333,17.033,3;0.88889,18.766,3;0.94444,20.721,3;1,23,3",
"0,1;0.25468,0.8125;1,1",
"0,0.6,0.2;1,0.6,0.2",
"0,1;0.24345,0.26875;1,1",
"0,0.001,1;0.055556,0.13595,1;0.11111,0.26524,1;0.16667,0.3921,1;0.22222,0.51854,1;0.27778,0.64596,1;0.33333,0.7755,1;0.38889,0.90815,1;0.44444,1.0449,1;0.5,1.1867,1;0.55556,1.3346,1;0.61111,1.4899,1;0.66667,1.654,1;0.72222,1.8289,1;0.77778,2.017,1;0.83333,2.2217,1;0.88889,2.4477,1;0.94444,2.7027,1;1,3,1",
"0,1;0.28964,0;1,1",
"16509877465",
"0,0.001,1;0.055556,0.45095,1;0.11111,0.88199,1;0.16667,1.305,1;0.22222,1.7265,1;0.27778,2.1514,1;0.33333,2.5833,1;0.38889,3.0255,1;0.44444,3.4814,1;0.5,3.9541,1;0.55556,4.4473,1;0.61111,4.965,1;0.66667,5.5124,1;0.72222,6.0955,1;0.77778,6.7227,1;0.83333,7.4049,1;0.88889,8.1586,1;0.94444,9.0089,1;1,10,1",
"0,1;0.20849,0;1,1",
"0,0.51373,0,0.0078432;1,0.51373,0,0.0078432",
"0,1;0.19975,0.5125;1,1",
"15011464541",
"0,0.01,3;0.055556,0.77454,3;0.11111,1.507,3;0.16667,2.2257,3;0.22222,2.942,3;0.27778,3.6638,3;0.33333,4.3977,3;0.38889,5.1492,3;0.44444,5.9238,3;0.5,6.727,3;0.55556,7.5649,3;0.61111,8.4447,3;0.66667,9.3747,3;0.72222,10.366,3;0.77778,11.431,3;0.83333,12.591,3;0.88889,13.871,3;0.94444,15.316,3;1,17,3",
"0,1;0.21348,0;1,1",
"15730883980",
"15,18",
"0,0.7,0.3;1,0.7,0.5",
"0,0;0.17332,3;0.30798,-3;0.44763,3;0.58603,-3;0.69825,3;0.78803,-3;0.88155,3;1,-3",
"0,1;0.20474,0;0.81898,0.225;1,1",
"0,0.56471,0,0;1,0.56471,0,0",
"13703813488",
"0,0.88125;0.36454,0.10625;1,1",
"12781855685",
"0,0;0.79026,0.3625;1,1",
"0,2,0.1;1,1.5,0.1",
"0,1;0.50062,0.66875;1,1",
"0,1;0.49938,0.475;1,1",
"109230620745070",
"7216852031",
"106176780591471",
"0,0,0.5;0.1,0.49427,0.5;0.2,0.95422,0.5;0.3,1.4098,0.5;0.4,1.8779,0.5;0.5,2.3721,0.5;0.6,2.9062,0.5;0.7,3.4978,0.5;0.8,4.1726,0.5;0.9,4.975,0.5;1,6,0.5;1,6,0.5",
"0.001,0.2",
"13992197350",
"http://www.roblox.com/asset/?id=14129982189",
"0,-0.6;1,1.0875",
"128120435243451",
"0,1;0.59925,0.4875;1,1",
"108232888731244",
"0,5.7;1,5.7",
"0,1;0.20075,0;0.8005,0;1,1",
"17612127081",
"0,-50,0",
"0.6,0.75",
"0,0;0.1,2.396,0.7;0.2,3.9648,0.7;0.3,5.0958,0.7;0.4,5.9415,0.7;0.5,6.58,0.7;0.6,7.0571,0.7;0.73192,6.375,0.7;0.82668,6.0625,0.7;0.91272,5.625,0.7;1,4.875,0.7",
"0,1;0.24065,0;0.56983,0.275;1,1",
"14029172882",
"4.5",
"14050906710",
"0,1;0.202,0.6375;0.798,0.6625;1,1",
"0,0.72549,0.61961,1;1,0.72549,0.61961,1",
"0,0;1,2.5,0.3",
"0,1;0.30087,0.6125;1,1",
"0,0;0.11721,-0.15;0.36908,0.1125;0.61347,-0.225;0.83042,0.3375;1,0",
"0,1;0.46317,0;1,1",
"15495277841",
"2.95",
"14066311352",
"0,0.82353,0.69804,1;1,0.82353,0.69804,1",
"0,0;0.501,0.3,0.1;1,0",
"0,1.0125;0.50125,0;1,-0.4125",
"0,1;0.25593,0;1,1",
"0,1;0.30087,0.85;1,1",
"0,0.67451,0.59216,1;1,0.67451,0.59216,1",
"0,0,1;0.1,0.65308,1;0.2,1.3456,1;0.3,2.085,1;0.4,2.8798,1;0.5,3.7408,1;0.6,4.683,1;0.7,5.7283,1;0.8,6.9112,1;0.9,8.2925,1;1,10,1;1,10,1",
"0,1;0.35206,0;1,1",
"0,0.27843,0.26275,0.36471;1,0.27843,0.26275,0.36471",
"0,8,0.5;1,8,0.5",
"0,0.7,0.15;1,0.7,0.15",
"0,1;0.29838,0.53125;1,1",
"0.17",
"0,1;0.50062,0.6375,0.01875;1,1",
"0,0.69412,0.63137,1;1,0.69412,0.63137,1",
"0,1;0.29838,0.3875;1,1",
"0,0.76471,0.71765,1;1,0.76471,0.71765,1",
"0,1;0.30337,0.525;1,1",
"0,0.25,0.15;1,0.25,0.15",
"0,1;0.40075,0.80625;1,1",
"0,1;0.29963,0.75625;1,1",
"0,0.76078,0.68627,1;1,0.76078,0.68627,1",
"0,1;0.40075,0;1,1",
"14471362207",
"0,2,0.2;1,2,0.2",
"0.1,0.1",
"0,1;0.49938,0.81875,0.01875;1,1",
"0,0.20392,0.17647,0.29804;1,0.20392,0.17647,0.29804",
"0,9,0.5;1,9,0.5",
"-2.3",
"0,1;0.3995,0.61875;1,1",
"0,1,0.15;1,1,0.15",
"0,1;0.30087,0.5875;1,1",
"0,0.69804,0.58039,1;1,0.69804,0.58039,1",
"0,0;0.401,0.37,0.0497;0.798,0.37,0.1;1,0.32787",
"0,1;0.22846,1;0.38826,1;0.52434,1;0.76529,0.275;1,1",
"0,0.34118,0.24706,0.45882;1,0.34118,0.24706,0.45882",
"0,3.6,0.5;1,5.3005,0.5",
"0,1;0.29713,0.8;1,1",
"0,1;0.22846,1;0.38826,1;0.52434,1;0.77403,0.1125;1,1",
"0,0.38431,0.36078,0.53333;1,0.38431,0.36078,0.53333",
"0,0,2;0.1,1.5827,2;0.2,3.0866,2;0.3,4.5962,2;0.4,6.1603,2;0.5,7.8198,2;0.6,9.618,2;0.7,11.611,2;0.8,13.882,2;0.9,16.575,2;1,20,2;1,20,2",
"0.1,0.5",
"0,1;0.34207,0;1,1",
"0,0.35294,0.32941,0.4902;1,0.35294,0.32941,0.4902",
"0,1;0.33958,0.35625;1,1",
"0,0.72157,0.67451,1;1,0.72157,0.67451,1",
"0,1;0.33708,0.3125;1,1",
"0,1;0.33708,0.33125;1,1",
"0,0.22745,0.19216,0.2902;1,0.22745,0.19216,0.2902",
"0,0,2;0.1,1.9784,2;0.2,3.8583,2;0.3,5.7452,2;0.4,7.7004,2;0.5,9.7747,2;0.6,12.023,2;0.7,14.514,2;0.8,17.352,2;0.9,20.718,2;1,25,2;1,25,2",
"0.4,0.4",
"0,0.6902,0.65098,1;1,0.6902,0.65098,1",
"0.1,0.3",
"0,1;0.33958,0.4;1,1",
"0,0,2;0.1,1.2662,2;0.2,2.4693,2;0.3,3.6769,2;0.4,4.9282,2;0.5,6.2558,2;0.6,7.6944,2;0.7,9.2887,2;0.8,11.105,2;0.9,13.26,2;1,16,2;1,16,2",
"16879522362",
"0,0.25882,0.21569,0.37255;1,0.25882,0.21569,0.37255",
"0,0.37,0.1;0.798,0.37,0.1;1,0.32787",
"0,1;0.22846,1;0.38826,1;0.38951,1;0.7578,0.5125;1,1",
"-0.8",
"16512006463",
"0,0.25,0.1;1,0.25,0.1",
"0,0.73333,0.65098,1;1,0.73333,0.65098,1",
"0,0.6902,0.63529,1;1,0.6902,0.63529,1",
"15187480011",
"0,1;0.20474,0.5125;0.79026,0.65625;1,1",
"13",
"0,0.90588,0.56471,1;1,0.90588,0.56471,1",
"0,1;0.15574,0;0.7418,0.28125;1,1",
"75991548678781",
"-0.002",
"104170295612099",
"0,1;0.26808,0;0.80798,0.3125;1,1",
"15439360454",
"0,0;0.1,1.1099,0.5;0.2,1.9058,0.5;0.3,2.5048,0.5;0.4,2.9639,0.5;0.5,3.3162,0.5;0.6,3.5824,0.5;0.7,3.7761,0.5;0.8,3.9066,0.5;0.9,3.9797,0.5;1,4,0.5;1,4,0.5",
"116475580516221",
"0,1,0.51373,0.97647;1,1,0.51373,0.97647",
"0,0;0.1,0.36236,0.36236;0.2,0.70357,0.5;0.3,1.0441,0.5;0.4,1.3957,0.5;0.5,1.7679,0.5;0.6,2.1707,0.5;0.7,2.6171,0.5;0.8,3.126,0.5;0.9,3.7301,0.5;1,4.5,0.5;1,4.5,0.5",
"1.75",
"125890866475618",
"0,1,0.5451,0.97647;1,1,0.5451,0.97647",
"0,0;0.1,0.28184,0.28184;0.2,0.54722,0.5;0.3,0.81207,0.5;0.4,1.0855,0.5;0.5,1.375,0.5;0.6,1.6884,0.5;0.7,2.0355,0.5;0.8,2.4313,0.5;0.9,2.9012,0.5;1,3.5,0.5;1,3.5,0.5",
"0,1,1,0.41961;1,1,1,0.41961",
"0,0;0.1,0.20845,0.20845;0.2,0.40913,0.40913;0.3,0.61219,0.5;0.4,0.82365,0.5;0.5,1.0487,0.5;0.6,1.2929,0.5;0.7,1.5636,0.5;0.8,1.8718,0.5;0.9,2.2368,0.5;1,2.7,0.5;1,2.7,0.5",
"0,1,1,0.45882;1,1,1,0.45882",
"0,0;0.1,0.29794,0.29794;0.2,0.57849,0.5;0.3,0.85847,0.5;0.4,1.1475,0.5;0.5,1.4536,0.5;0.6,1.7848,0.5;0.7,2.1519,0.5;0.8,2.5703,0.5;0.9,3.067,0.5;1,3.7,0.5;1,3.7,0.5",
"0,1;0.49688,0.48125;1,1",
"1.4",
"0,0.38824,0.1451,0.38824;1,0.38824,0.1451,0.38824",
"0,0;0.1,0.38602,0.38602;0.2,0.75766,0.5;0.3,1.1337,0.5;0.4,1.5253,0.5;0.5,1.942,0.5;0.6,2.3942,0.5;0.7,2.8955,0.5;0.8,3.4664,0.5;0.9,4.1423,0.5;1,5,0.5;1,5,0.5",
"0,1;0.29213,0.2125;0.50187,0;0.75531,0.18125;1,1",
"9841273544",
"-75,75",
"0,0;0.1,0.20131,0.20131;0.2,0.39087,0.39087;0.3,0.58005,0.5;0.4,0.77537,0.5;0.5,0.98214,0.5;0.6,1.206,0.5;0.7,1.454,0.5;0.8,1.7367,0.5;0.9,2.0723,0.5;1,2.5,0.5;1,2.5,0.5",
"0,0.55294,0.20784,0.55294;1,0.55294,0.20784,0.55294",
"0,2.4;1,2.4",
"10358009229",
"0,0.42353,0.13333,0.40784;1,0.42353,0.13333,0.40784",
"0,0;0.1,0.40262,0.40262;0.2,0.78174,0.5;0.3,1.1601,0.5;0.4,1.5507,0.5;0.5,1.9643,0.5;0.6,2.4119,0.5;0.7,2.9079,0.5;0.8,3.4733,0.5;0.9,4.1446,0.5;1,5,0.5;1,5,0.5",
"17511023878",
"0,1,0.5451,1;1,1,0.5451,1",
"0,0;0.1,0.23161,0.23161;0.2,0.45459,0.45459;0.3,0.68021,0.5;0.4,0.91516,0.5;0.5,1.1652,0.5;0.6,1.4365,0.5;0.7,1.7373,0.5;0.8,2.0798,0.5;0.9,2.4854,0.5;1,3,0.5;1,3,0.5",
"0,1;0.50062,0.51875;0.89888,0.51875;1,1",
"9509570418",
"0,0.97255,1,0.41569;1,0.97255,1,0.41569",
"1.85",
"0,1,0.47451,0.97255;1,1,0.47451,0.97255",
"110773062020449",
"0,0.98824,1,0.4;1,0.98824,1,0.4",
"0,7.5,0.5;1,7.5,0.5",
"0,1;0.10612,1;0.22971,0.90625;0.35331,0.875;0.47815,0.85625;0.55306,0.90625;0.6,0.93192;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"-2.9",
"0,0.36471,0.082353,0.36471;1,0.36471,0.082353,0.36471",
"0,1;0.10612,1;0.22597,0.85625;0.32459,0.7375;0.44944,0.725;0.53808,0.8;0.63546,0.88125;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"11037773141",
"0,1,0.96078,0.5098;1,1,0.96078,0.5098",
"0,1;0.35581,0.78125;0.64919,0.91875;0.76779,0.95;0.87016,0.96875;1,1",
"101364278347404",
"0,1;0.10612,1;0.22846,0.8375;0.35581,0.76875;0.4794,0.775;0.56929,0.8625;0.64419,0.91875;0.70787,0.93125;0.8,0.98135;0.9,0.99522;1,1",
"0,0.96078,0.39608,1;1,0.96078,0.39608,1",
"0,1;0.19476,0;0.61798,0.2875;0.73783,0.525;0.80275,0.725;0.84519,0.8875;0.87016,0.96875;1,1",
"112664491606298",
"0.65",
"0,7,1;0.1,7,1;0.2,7,1;0.3,7,1;0.4,7,1;0.5,7,1;0.6,7,1;0.7,7,1;0.8,7,1;0.9,7,1;1,7,1;1,7,1",
"0,1;0.10612,1;0.22971,0.90625;0.36205,0.81875;0.47815,0.84375;0.55306,0.88125;0.6,0.93192;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"-2.05",
"0,1,0.2549,1;1,1,0.2549,1",
"0,6,1;0.1,6,1;0.2,6,1;0.3,6,1;0.4,6,1;0.5,6,1;0.6,6,1;0.7,6,1;0.8,6,1;0.9,6,1;1,6,1;1,6,1",
"0,1;0.10612,1;0.20974,0.86875;0.36829,0.7875;0.54057,0.88125;0.6,0.93192;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"105426826443008",
"0,1,1,0.4;1,1,1,0.4",
"0,0;0.1,0.88279,0.88279;0.2,1.7394,1;0.3,2.6094,1;0.4,3.5166,1;0.5,4.4816,1;0.6,5.5274,1;0.7,6.684,1;0.8,7.9968,1;0.9,9.5451,1;1,11.5,1;1,11.5,1",
"0,1;0.49688,0.55625;1,1",
"0.46",
"0,0.99608,1,0.6902;1,0.99608,1,0.6902",
"0,0;0.1,0.14926,0.14926;0.2,0.57998,0.57998;0.3,1.2501,1;0.4,2.0945,1;0.5,3.0287,1;0.6,3.9575,1;0.7,4.788,1;0.8,5.4406,1;0.9,5.8567,1;1,6,1;1,6,1",
"0,0,0.07;1,0,0.07",
"0,1;0.26717,0.45625;0.66417,0.7125;1,1",
"0.35",
"13695135137",
"0,1,0.33333,0.98824;1,1,0.33333,0.98824",
"0,1;0.20724,0;0.62172,0.8125;1,1",
"122460061985642",
"0,0.32549,0.20392,0.32549;1,0.32549,0.20392,0.32549",
"0,1;0.26717,0;0.86767,0.3125;0.94257,0.85625;1,1",
"15333806932",
"0,0.45098,0.18039,0.45098;1,0.45098,0.18039,0.45098",
"0,0;0.1,0.24876,0.24876;0.2,0.96663,0.5;0.3,2.0834,0.5;0.4,3.4908,0.5;0.5,5.0478,0.5;0.6,6.5959,0.5;0.7,7.98,0.5;0.8,9.0676,0.5;0.9,9.7611,0.5;1,10,0.5;1,10,0.5",
"0,1;0.20724,0;0.77403,0.70625;1,1",
"0,1,0.96078,0.43137;1,1,0.96078,0.43137",
"6,7",
"0,0;0.1,0.84441,0.84441;0.2,1.6638,1;0.3,2.496,1;0.4,3.3637,1;0.5,4.2868,1;0.6,5.2871,1;0.7,6.3934,1;0.8,7.6491,1;0.9,9.1301,1;1,11,1;1,11,1",
"0,1;0.25343,0.33125;0.48065,0.01875;0.80524,0.21875;1,1",
"124860718442903",
"0,0.3098,0.12549,0.3098;1,0.3098,0.12549,0.3098",
"0,0;0.1,0.22388,0.22388;0.2,0.86997,0.5;0.3,1.8751,0.5;0.4,3.1417,0.5;0.5,4.543,0.5;0.6,5.9363,0.5;0.7,7.182,0.5;0.8,8.1608,0.5;0.9,8.785,0.5;1,9,0.5;1,9,0.5",
"0.53",
"7948615545",
"0.1,0.25",
"0,1;0.20724,0;0.66417,0.7125;1,1",
"123941007821179",
"0,0;0.1,0.92117,0.92117;0.2,1.8151,1;0.3,2.7229,1;0.4,3.6695,1;0.5,4.6765,1;0.6,5.7677,1;0.7,6.9746,1;0.8,8.3445,1;0.9,9.9601,1;1,12,1;1,12,1",
"0,1,0.4,1;1,1,0.4,1",
"0.85",
"0.2,0.4",
"0,1;0.53308,0.69375;0.79775,0.73125;0.93383,0.9625;1,1",
"16511756795",
"0,1,0.31373,0.96471;1,1,0.31373,0.96471",
"0,0.98039,1,0.62745;1,0.98039,1,0.62745",
"0,1;0.54682,0.6375;0.93383,0.9625;1,1",
"13580336752",
"0,0.4549,0.28627,0.44706;1,0.4549,0.28627,0.44706",
"0,1;0.29089,0;0.86392,0.325;1,1",
"99163497621266",
"0,1,0.34902,0.85882;1,1,0.34902,0.85882",
"0,0;0.1,0.17413,0.17413;0.2,0.67664,0.67664;0.3,1.4584,1;0.4,2.4436,1;0.5,3.5334,1;0.6,4.6171,1;0.7,5.586,1;0.8,6.3473,1;0.9,6.8328,1;1,7,1;1,7,1",
"0,1;0.37578,0.775;0.87765,0.86875;0.91885,0.91875;1,1",
"0,0.97647,0.29804,1;1,0.97647,0.29804,1",
"0,0;0.1,0.16169,0.16169;0.2,0.62831,0.62831;0.3,1.3542,1;0.4,2.269,1;0.5,3.281,1;0.6,4.2873,1;0.7,5.187,1;0.8,5.8939,1;0.9,6.3447,1;1,6.5,1;1,6.5,1",
"0,1,0.36863,0.98824;1,1,0.36863,0.98824",
"0,1;0.49938,0.2375;0.76904,0.3375;1,1",
"0,1,0.96078,0.40392;1,1,0.96078,0.40392",
"0,0;0.1,0.22388,0.22388;0.2,0.86997,0.86997;0.3,1.8751,1;0.4,3.1417,1;0.5,4.543,1;0.6,5.9363,1;0.7,7.182,1;0.8,8.1608,1;0.9,8.785,1;1,9,1;1,9,1",
"0,1;0.38077,0.6;0.87765,0.86875;0.91885,0.91875;1,1",
"0,0.9098,0.4,1;1,0.9098,0.4,1",
"-40,-40",
"0,1;0.33583,0.44375;0.81273,0.63125;1,1",
"136170711471701",
"0,0.38824,0.15686,0.38824;1,0.38824,0.15686,0.38824",
"0,0;0.1,0.32339,0.32339;0.2,1.2566,0.5;0.3,2.7085,0.5;0.4,4.538,0.5;0.5,6.5621,0.5;0.6,8.5747,0.5;0.7,10.374,0.5;0.8,11.788,0.5;0.9,12.689,0.5;1,13,0.5;1,13,0.5",
"0,1;0.20724,0;0.61548,0.26875;0.77403,0.70625;1,1",
"0.47",
"103607439203825",
"0,1,0.30588,0.94118;1,1,0.30588,0.94118",
"0,1;0.10612,1;0.23221,0.90625;0.3608,0.85;0.48689,0.8625;0.5568,0.88125;0.6,0.93192;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"-3.25",
"0,1,0.22353,0.98824;1,1,0.22353,0.98824",
"0,9,1;0.1,9,1;0.2,9,1;0.3,9,1;0.4,9,1;0.5,9,1;0.6,9,1;0.7,9,1;0.8,9,1;0.9,9,1;1,9,1;1,9,1",
"0,1;0.10612,1;0.22971,0.90625;0.33333,0.85;0.4407,0.88125;0.5,0.90096;0.6,0.93192;0.7,0.9596;0.8,0.98135;0.9,0.99522;1,1",
"-3.1",
"0,0.34902,0.20392,0.34902;1,0.34902,0.20392,0.34902",
"0,1;0.10612,1;0.21598,0.8375;0.35955,0.64375;0.50062,0.7375;0.59551,0.8;0.66792,0.85;0.72409,0.94375;0.8,0.98135;0.9,0.99522;1,1",
"12302665387",
"0,1;0.35581,0.76875;0.64919,0.91875;0.76779,0.95;0.87016,0.96875;1,1",
"0,9,1;1,9,1",
"0,1;0.10612,1;0.22597,0.80625;0.3583,0.575;0.48939,0.6125;0.6005,0.775;0.67541,0.875;0.72534,0.9375;0.8,0.98135;0.9,0.99522;1,1",
"-3.22",
"0,1,1,0.47451;1,1,1,0.47451",
"0,0.25;1,0.25",
"0,1;0.19476,0;0.65169,0.30625;0.77278,0.5375;0.80275,0.725;0.84519,0.8875;0.87016,0.96875;1,1",
"119584156793469",
"0,0.95625;0.37953,0;0.73408,0.1;0.86767,0.31875;0.87765,0.7125;0.94757,1;1,1",
"111542728999134",
"0,1,0.95294,0.45098;1,1,0.95294,0.45098",
"0,4.2;1,4.2",
"0,1;0.1186,0.15625;0.50062,0;1,1",
"95829570716137",
"0,0;0.1,0.12438,0.12438;0.2,0.48331,0.48331;0.3,1.0417,0.5;0.4,1.7454,0.5;0.5,2.5239,0.5;0.6,3.2979,0.5;0.7,3.99,0.5;0.8,4.5338,0.5;0.9,4.8805,0.5;1,5,0.5;1,5,0.5",
"0.41",
"0,3.5;1,3.5",
"14191668646",
"0,1,0.32941,1;1,1,0.32941,1",
"0,0.2;1,0.2",
"0,1.2;1,1.2",
"0,0.98039,0.35294,1;1,0.98039,0.35294,1",
"0,0.95294,0.41961,1;1,0.95294,0.41961,1",
"0,1,0.48235,0.95686;1,1,0.48235,0.95686",
"0,0.94902,0.36863,1;1,0.94902,0.36863,1",
"0,0.94902,1,0.38824;1,0.94902,1,0.38824",
"2.3",
"0,5.5;1,5.5",
"0,1;0.50312,0;1,1",
"0,1,0.38824,1;1,1,0.38824,1",
"0,0.6;1,0.6",
"12402871480",
"0,0.35;1,0.35",
"0,1;0.23096,0.19375;0.50187,0;0.80774,0.175;1,1",
"0,1,0.96471,0.45098;1,1,0.96471,0.45098",
"0,1;0.21223,0.15625;0.50187,0;0.8427,0.14375;1,1",
"0,1,0.50588,0.99216;1,1,0.50588,0.99216",
"6091474388",
"0,1;0.24844,0.9375;0.86767,0.94375;1,1",
"0,1,0.98824,0.61569;1,1,0.98824,0.61569",
"0,0.98431,0.47451,1;1,0.98431,0.47451,1",
"0,1,1,0.52941;1,1,1,0.52941",
"0,1;0.21598,0.6;0.75905,1;1,1",
"0,1;0.21598,0.6;0.86642,0.725;1,1",
"0,1;0.10112,0.75;0.89888,0.74375;1,1",
"0,1,0.33333,1;1,1,0.33333,1",
"0,0.97647,0.34902,1;1,1,0.96078,0.43137",
"0,0.98824,1,0.37647;1,0.98824,1,0.37647",
"0,0.95686,0.32549,1;1,0.95686,0.32549,1",
"0,0.94902,1,0.39608;1,1,0.35294,0.96863",
"-0.3",
"0,0.99216,1,0.43922;1,1,0.4,0.96863",
"0,1;0.18227,0.38125;0.90512,0.75625;1,1",
"0,1;0.099875,0.75625;0.90012,0.7125;1,1",
"0,0.34902,0.74118,1;1,0.34902,0.74118,1",
"7,10",
"120,120",
"0,1;0.25935,0;0.76309,0.38125;1,1",
"0,1.5,0",
"0,0.4902,0.16471,0.81961;1,0.4902,0.16471,0.81961",
"1.8,2.2",
"0,0;0.1,1.8259,1;0.2,3.3242,1;0.3,4.553,1;0.4,5.5537,1;0.5,6.3564,1;0.6,6.9834,1;0.7,7.4512,1;0.8,7.7713,1;0.9,7.9514,1;1,8,1;1,8,1",
"0,0.5,0.15;1,0.5,0.15",
"0,1;0.24065,0.61875;0.83416,0.74375;1,1",
"84079558714526",
"0,0;0.1,2.4868,0.5;0.2,4.0954,0.5;0.3,5.2497,0.5;0.4,6.1106,0.5;0.5,6.7597,0.5;0.6,7.2444,0.5;0.7,7.5948,0.5;0.8,7.8301,0.5;0.9,7.9626,0.5;1,8,0.5;1,8,0.5",
"0,1;0.21072,0;0.81546,0.3875;1,1",
"131197606107666",
"0,0.2,0",
"5,6.5",
"0,1;0.24065,0.25;0.86284,0.54375;1,1",
"0,1;0.21072,0;0.85786,0.275;1,1",
"0,0;0.1,3.3974,0.9;0.2,5.1546,0.9;0.3,6.3344,0.9;0.4,7.1859,0.9;0.5,7.8156,0.9;0.6,8.2802,0.9;0.7,8.6137,0.9;0.8,8.8371,0.9;0.9,8.9635,0.9;1,9,0.9;1,9,0.9",
"0.05,0.05",
"0,1;0.32294,0.5375;0.798,0.75;1,1",
"0,0;0.1,3.8338,0.7;0.2,5.1896,0.7;0.3,6.0642,0.7;0.4,6.6854,0.7;0.5,7.1413,0.7;0.6,7.4766,0.7;0.7,7.7174,0.7;0.8,7.8794,0.7;0.9,7.9722,0.7;1,8,0.7;1,8,0.7",
"116852757864858",
"0,0;0.1,3.0199,0.9;0.2,4.5819,0.9;0.3,5.6306,0.9;0.4,6.3875,0.9;0.5,6.9472,0.9;0.6,7.3602,0.9;0.7,7.6566,0.9;0.8,7.8552,0.9;0.9,7.9675,0.9;1,8,0.9;1,8,0.9",
"7265755321",
"0,0.58431,0.22353,1;1,0.58431,0.22353,1",
"0,10,1;0.1,10,1;0.2,10,1;0.3,10,1;0.4,10,1;0.5,10,1;0.6,10,1;0.7,10,1;0.8,10,1;0.9,10,1;1,10,1;1,10,1",
"0,1;0.20698,0;0.74314,0.28125;1,1",
"105362358826356",
"0,0.50196,0.18431,0.70196;1,0.50196,0.18431,0.70196",
"0,12;0.1,12;0.2,12;0.3,12;0.4,12;0.5,12;0.6,12;0.7,12;0.8,12;0.9,12;1,12;1,12",
"0,1;0.28928,0.73125;0.85536,0.80625;1,1",
"13580351149",
"0,0.58824,0.2,1;1,0.58824,0.2,1",
"0,0;0.1,3.5061,2;0.2,5.9144,2;0.3,7.6872,2;0.4,9.028,2;0.5,10.047,2;0.6,10.812,2;0.7,11.365,2;0.8,11.736,2;0.9,11.943,2;1,12,2;1,12,2",
"0,1;0.16584,0;0.82918,0.2125;1,1",
"15810716118",
"0,0.14266,0",
"0,0;0.1,1.3025,0.71331;0.2,2.3712,0.71331;0.3,3.2477,0.71331;0.4,3.9615,0.71331;0.5,4.5341,0.71331;0.6,4.9814,0.71331;0.7,5.315,0.71331;0.8,5.5434,0.71331;0.9,5.6718,0.71331;1,5.7065,0.71331;1,5.7065,0.71331",
"0.28532,0.28532",
"0,0;0.1,2.4234,0.64198;0.2,3.6769,0.64198;0.3,4.5184,0.64198;0.4,5.1258,0.64198;0.5,5.5749,0.64198;0.6,5.9064,0.64198;0.7,6.1442,0.64198;0.8,6.3036,0.64198;0.9,6.3938,0.64198;1,6.4198,0.64198;1,6.4198,0.64198",
"0.035666,0.035666",
"0,0;0.1,2.7347,0.49932;0.2,3.7018,0.49932;0.3,4.3257,0.49932;0.4,4.7688,0.49932;0.5,5.0939,0.49932;0.6,5.3331,0.49932;0.7,5.5049,0.49932;0.8,5.6205,0.49932;0.9,5.6867,0.49932;1,5.7065,0.49932;1,5.7065,0.49932",
"0,0;0.1,2.1541,0.64198;0.2,3.2683,0.64198;0.3,4.0164,0.64198;0.4,4.5562,0.64198;0.5,4.9555,0.64198;0.6,5.2501,0.64198;0.7,5.4615,0.64198;0.8,5.6032,0.64198;0.9,5.6833,0.64198;1,5.7065,0.64198;1,5.7065,0.64198",
"0,0;0.1,1.7738,0.35666;0.2,2.9213,0.35666;0.3,3.7446,0.35666;0.4,4.3588,0.35666;0.5,4.8218,0.35666;0.6,5.1675,0.35666;0.7,5.4174,0.35666;0.8,5.5853,0.35666;0.9,5.6798,0.35666;1,5.7065,0.35666;1,5.7065,0.35666",
"1.4266,2.1399",
"0,1.07,0",
"1.07,1.07",
"0,1;0.24439,0.78125;0.81671,0.91875;1,1",
"2.1399,2.8532",
"0,0;0.1,2.5009,1.4266;0.2,4.2188,1.4266;0.3,5.4834,1.4266;0.4,6.4398,1.4266;0.5,7.1667,1.4266;0.6,7.712,1.4266;0.7,8.1066,1.4266;0.8,8.3713,1.4266;0.9,8.519,1.4266;1,8.5597,1.4266;1,8.5597,1.4266",
"0.00071331,0.00071331",
"0,8.5597,1.4266;0.1,8.5597,1.4266;0.2,8.5597,1.4266;0.3,8.5597,1.4266;0.4,8.5597,1.4266;0.5,8.5597,1.4266;0.6,8.5597,1.4266;0.7,8.5597,1.4266;0.8,8.5597,1.4266;0.9,8.5597,1.4266;1,8.5597,1.4266;1,8.5597,1.4266",
"0,8.5597;0.1,8.5597;0.2,8.5597;0.3,8.5597;0.4,8.5597;0.5,8.5597;0.6,8.5597;0.7,8.5597;0.8,8.5597;0.9,8.5597;1,8.5597;1,8.5597",
"0,0;0.1,1.4279,0.28711;0.2,2.3517,0.28711;0.3,3.0144,0.28711;0.4,3.5088,0.28711;0.5,3.8815,0.28711;0.6,4.1599,0.28711;0.7,4.361,0.28711;0.8,4.4962,0.28711;0.9,4.5722,0.28711;1,4.5937,0.28711;1,4.5937,0.28711",
"1.7226,2.2969",
"0,0.11484,0",
"0,0;0.1,1.0485,0.57422;0.2,1.9088,0.57422;0.3,2.6144,0.57422;0.4,3.189,0.57422;0.5,3.65,0.57422;0.6,4.01,0.57422;0.7,4.2786,0.57422;0.8,4.4624,0.57422;0.9,4.5658,0.57422;1,4.5937,0.57422;1,4.5937,0.57422",
"0.22969,0.22969",
"0,0;0.1,2.2014,0.40195;0.2,2.98,0.40195;0.3,3.4822,0.40195;0.4,3.8389,0.40195;0.5,4.1006,0.40195;0.6,4.2932,0.40195;0.7,4.4314,0.40195;0.8,4.5245,0.40195;0.9,4.5778,0.40195;1,4.5937,0.40195;1,4.5937,0.40195",
"0.028711,0.028711",
"0,0;0.1,1.9508,0.51679;0.2,2.9599,0.51679;0.3,3.6373,0.51679;0.4,4.1262,0.51679;0.5,4.4878,0.51679;0.6,4.7546,0.51679;0.7,4.9461,0.51679;0.8,5.0744,0.51679;0.9,5.147,0.51679;1,5.1679,0.51679;1,5.1679,0.51679",
"0,0;0.1,1.7341,0.51679;0.2,2.631,0.51679;0.3,3.2332,0.51679;0.4,3.6678,0.51679;0.5,3.9892,0.51679;0.6,4.2263,0.51679;0.7,4.3965,0.51679;0.8,4.5106,0.51679;0.9,4.5751,0.51679;1,4.5937,0.51679;1,4.5937,0.51679",
"1.1484,1.7226",
"0,0.86132,0",
"0.86132,0.86132",
"0,6.8906;0.1,6.8906;0.2,6.8906;0.3,6.8906;0.4,6.8906;0.5,6.8906;0.6,6.8906;0.7,6.8906;0.8,6.8906;0.9,6.8906;1,6.8906;1,6.8906",
"0.00057422,0.00057422",
"0,6.8906,1.1484;0.1,6.8906,1.1484;0.2,6.8906,1.1484;0.3,6.8906,1.1484;0.4,6.8906,1.1484;0.5,6.8906,1.1484;0.6,6.8906,1.1484;0.7,6.8906,1.1484;0.8,6.8906,1.1484;0.9,6.8906,1.1484;1,6.8906,1.1484;1,6.8906,1.1484",
"0,0;0.1,2.0132,1.1484;0.2,3.3961,1.1484;0.3,4.4141,1.1484;0.4,5.184,1.1484;0.5,5.7692,1.1484;0.6,6.2081,1.1484;0.7,6.5258,1.1484;0.8,6.7389,1.1484;0.9,6.8578,1.1484;1,6.8906,1.1484;1,6.8906,1.1484",
"0,1.2,0",
"2,2.3",
"0,4.5,0.4;0.1,4.5,0.4;0.2,4.5,0.4;0.3,4.5,0.4;0.4,4.5,0.4;0.5,4.5,0.4;0.6,4.5,0.4;0.7,4.5,0.4;0.8,4.5,0.4;0.9,4.5,0.4;1,4.5,0.4;1,4.5,0.4",
"0,1;0.17082,0.06875;0.84913,0.20625;1,1",
"0,0.29804,1,0.32157;1,0.29804,1,0.32157",
"0,0;0.1,0.6248,0.4;0.2,1.2188,0.4;0.3,1.7779,0.4;0.4,2.2969,0.4;0.5,2.7691,0.4;0.6,3.1857,0.4;0.7,3.5349,0.4;0.8,3.8001,0.4;0.9,3.9595,0.4;1,4,0.4;1,4,0.4",
"0,1;0.17082,0.06875;0.73067,0.2;1,1",
"13764868184",
"0,3,0.4;0.1,3,0.4;0.2,3,0.4;0.3,3,0.4;0.4,3,0.4;0.5,3,0.4;0.6,3,0.4;0.7,3,0.4;0.8,3,0.4;0.9,3,0.4;1,3,0.4;1,3,0.4",
"0,1;0.21696,0.50625;0.75686,0.675;1,1",
"0,0.32941,1,0.35294;1,0.32941,1,0.35294",
"0,0;0.1,0.8883,0.5;0.2,1.7258,0.5;0.3,2.5068,0.5;0.4,3.2243,0.5;0.5,3.8695,0.5;0.6,4.4313,0.5;0.7,4.8951,0.5;0.8,5.2419,0.5;0.9,5.4475,0.5;1,5.5,0.5;1,5.5,0.5",
"0.0014235,0.0014235",
"0,1;0.24594,0.025;0.80649,0.31875;1,1",
"127602127470983",
"0,0.45098,1,0.42353;1,0.45098,1,0.42353",
"40,60",
"0,0;0.1,0.96905,0.5;0.2,1.8827,0.5;0.3,2.7347,0.5;0.4,3.5174,0.5;0.5,4.2213,0.5;0.6,4.8341,0.5;0.7,5.3401,0.5;0.8,5.7184,0.5;0.9,5.9427,0.5;1,6,0.5;1,6,0.5",
"89714186750439",
"0,0;0.1,1.2921,0.5;0.2,2.5103,0.5;0.3,3.6463,0.5;0.4,4.6899,0.5;0.5,5.6284,0.5;0.6,6.4455,0.5;0.7,7.1202,0.5;0.8,7.6245,0.5;0.9,7.9237,0.5;1,8,0.5;1,8,0.5",
"0,0;0.1,1.6151,0.5;0.2,3.1379,0.5;0.3,4.5579,0.5;0.4,5.8624,0.5;0.5,7.0355,0.5;0.6,8.0569,0.5;0.7,8.9002,0.5;0.8,9.5307,0.5;0.9,9.9046,0.5;1,10,0.5;1,10,0.5",
"14709236536",
"0,0;0.1,1.7766,0.5;0.2,3.4516,0.5;0.3,5.0137,0.5;0.4,6.4486,0.5;0.5,7.739,0.5;0.6,8.8626,0.5;0.7,9.7902,0.5;0.8,10.484,0.5;0.9,10.895,0.5;1,11,0.5;1,11,0.5",
"0,1;0.20075,0.1;0.89402,0.2875;1,1",
"0,5;0.1,5.1562;0.2,5.3047;0.3,5.4445;0.4,5.5742;0.5,5.6923;0.6,5.7964;0.7,5.8837;0.8,5.95;0.9,5.9899;1,6;1,6",
"0,0.32157,1,0.3098;1,0.32157,1,0.3098",
"0,0;0.1,3.9708,0.5875;0.2,4.7403,0.5875;0.3,5.1084,0.5875;0.4,5.3063,0.5875;0.5,5.4156,0.5875;0.6,5.4748,0.5875;0.7,5.5047,0.5875;0.8,5.5178,0.5875;0.9,5.522,0.5875;1,5.5225,0.5875;1,5.5225,0.5875",
"0.00094,0.00094",
"0,1;0.14713,0.01875;0.66334,0.2875;1,1",
"0,1;0.20823,0.4;0.74813,0.63125;1,1",
"0,0;0.1,2.5346;0.2,3.0257;0.3,3.2607;0.4,3.387;0.5,3.4568;0.6,3.4945;0.7,3.5136;0.8,3.522;0.9,3.5247;1,3.525;1,3.525",
"115550808131051",
"0.13,0.13",
"0,8.225;1,0",
"0.001363,0.001363",
"0,1;0.18579,0;0.71945,0.23125;1,1",
"1.07",
"13276318464",
"0,0;0.1,8.4486,0.5875;0.2,10.086,0.5875;0.3,10.869,0.5875;0.4,11.29,0.5875;0.5,11.523,0.5875;0.6,11.648,0.5875;0.7,11.712,0.5875;0.8,11.74,0.5875;0.9,11.749,0.5875;1,11.75,0.5875;1,11.75,0.5875",
"75542841051997",
"17723930633",
"0,0.008785,0",
"20,30",
"0,0;0.1,4.2243,0.5875;0.2,5.0429,0.5875;0.3,5.4345,0.5875;0.4,5.645,0.5875;0.5,5.7613,0.5875;0.6,5.8242,0.5875;0.7,5.856,0.5875;0.8,5.87,0.5875;0.9,5.8744,0.5875;1,5.875,0.5875;1,5.875,0.5875",
"13008240253",
"0,0.77255,0.4,0.07451;1,0.77255,0.4,0.07451",
"1.6,2.2",
"0,0;0.1,3.2591,0.7;0.2,4.9098,0.7;0.3,6.0134,0.7;0.4,6.8084,0.7;0.5,7.3958,0.7;0.6,7.8289,0.7;0.7,8.1397,0.7;0.8,8.348,0.7;0.9,8.4659,0.7;1,8.5,0.7;1,8.5,0.7",
"0,1;0.26559,0;0.77057,0.31875;1,1",
"17233735787",
"0,1;0.298,0.4125;0.85287,0.54375;1,1",
"0,0;0.1,2.0452,0.5;0.2,3.4501,0.5;0.3,4.4842,0.5;0.4,5.2663,0.5;0.5,5.8608,0.5;0.6,6.3067,0.5;0.7,6.6295,0.5;0.8,6.8459,0.5;0.9,6.9667,0.5;1,7,0.5;1,7,0.5",
"16708557658",
"0,5,0.5;0.1,5,0.5;0.2,5,0.5;0.3,5,0.5;0.4,5,0.5;0.5,5,0.5;0.6,5,0.5;0.7,5,0.5;0.8,5,0.5;0.9,5,0.5;1,5,0.5;1,5,0.5",
"0,1,0.4902,0.14902;1,1,0.4902,0.14902",
"0,2,0.4;1,2,0.4",
"5,9",
"0,1;0.24439,0;0.83167,0.2125;1,1",
"15960293906",
"0,1;0.25187,0.73125;0.82544,0.85;1,1",
"0,0;0.1,2.3374,1;0.2,3.9429,1;0.3,5.1248,1;0.4,6.0187,1;0.5,6.698,1;0.6,7.2077,1;0.7,7.5765,1;0.8,7.8238,1;0.9,7.9619,1;1,8,1;1,8,1",
"0,1;0.24065,0;0.84414,0.25625;1,1",
"0,1;0.30549,0;0.8404,0.24375;1,1",
"0,0.70802,0",
"0,0;0.1,1.2928,0.70802;0.2,2.3536,0.70802;0.3,3.2236,0.70802;0.4,3.9321,0.70802;0.5,4.5005,0.70802;0.6,4.9444,0.70802;0.7,5.2756,0.70802;0.8,5.5022,0.70802;0.9,5.6297,0.70802;1,5.6641,0.70802;1,5.6641,0.70802",
"0.70802,0.70802",
"0,1.416,0.28321;1,1.416,0.28321",
"3.5401,6.3722",
"0,0;0.1,1.6549,0.70802;0.2,2.7917,0.70802;0.3,3.6285,0.70802;0.4,4.2613,0.70802;0.5,4.7423,0.70802;0.6,5.1032,0.70802;0.7,5.3643,0.70802;0.8,5.5394,0.70802;0.9,5.6372,0.70802;1,5.6641,0.70802;1,5.6641,0.70802",
"0.035401,0.035401",
"0,0;0.1,1.448,0.35401;0.2,2.4427,0.35401;0.3,3.1749,0.35401;0.4,3.7287,0.35401;0.5,4.1495,0.35401;0.6,4.4653,0.35401;0.7,4.6938,0.35401;0.8,4.847,0.35401;0.9,4.9325,0.35401;1,4.9561,0.35401;1,4.9561,0.35401",
"0,0.1416,0",
"0.28321,0.28321",
"0,0;0.1,1.7607,0.35401;0.2,2.8996,0.35401;0.3,3.7169,0.35401;0.4,4.3264,0.35401;0.5,4.786,0.35401;0.6,5.1292,0.35401;0.7,5.3772,0.35401;0.8,5.5439,0.35401;0.9,5.6376,0.35401;1,5.6641,0.35401;1,5.6641,0.35401",
"1.416,2.1241",
"0.00070802,0.00070802",
"0,8.4962;0.1,8.4962;0.2,8.4962;0.3,8.4962;0.4,8.4962;0.5,8.4962;0.6,8.4962;0.7,8.4962;0.8,8.4962;0.9,8.4962;1,8.4962;1,8.4962",
"0,0;0.1,2.3075,0.49561;0.2,3.4762,0.49561;0.3,4.2576,0.49561;0.4,4.8205,0.49561;0.5,5.2363,0.49561;0.6,5.543,0.49561;0.7,5.7631,0.49561;0.8,5.9106,0.49561;0.9,5.994,0.49561;1,6.0182,0.49561;1,6.0182,0.49561",
"0,3.5401,0.35401;0.1,3.5401,0.35401;0.2,3.5401,0.35401;0.3,3.5401,0.35401;0.4,3.5401,0.35401;0.5,3.5401,0.35401;0.6,3.5401,0.35401;0.7,3.5401,0.35401;0.8,3.5401,0.35401;0.9,3.5401,0.35401;1,3.5401,0.35401;1,3.5401,0.35401",
"0,1.2079,0.24159;1,1.2079,0.24159",
"3.0198,5.4357",
"0,0.60397,0",
"0,0;0.1,1.1028,0.60397;0.2,2.0077,0.60397;0.3,2.7499,0.60397;0.4,3.3543,0.60397;0.5,3.8391,0.60397;0.6,4.2178,0.60397;0.7,4.5003,0.60397;0.8,4.6936,0.60397;0.9,4.8024,0.60397;1,4.8318,0.60397;1,4.8318,0.60397",
"0.60397,0.60397",
"0,0;0.1,1.5019,0.30198;0.2,2.4735,0.30198;0.3,3.1706,0.30198;0.4,3.6906,0.30198;0.5,4.0826,0.30198;0.6,4.3754,0.30198;0.7,4.587,0.30198;0.8,4.7292,0.30198;0.9,4.8091,0.30198;1,4.8318,0.30198;1,4.8318,0.30198",
"1.2079,1.8119",
"0,0;0.1,1.4117,0.60397;0.2,2.3814,0.60397;0.3,3.0952,0.60397;0.4,3.6351,0.60397;0.5,4.0454,0.60397;0.6,4.3532,0.60397;0.7,4.576,0.60397;0.8,4.7254,0.60397;0.9,4.8087,0.60397;1,4.8318,0.60397;1,4.8318,0.60397",
"0.030198,0.030198",
"0,0;0.1,1.2352,0.30198;0.2,2.0837,0.30198;0.3,2.7083,0.30198;0.4,3.1807,0.30198;0.5,3.5397,0.30198;0.6,3.8091,0.30198;0.7,4.004,0.30198;0.8,4.1347,0.30198;0.9,4.2077,0.30198;1,4.2278,0.30198;1,4.2278,0.30198",
"0,0.12079,0",
"0.24159,0.24159",
"0,0;0.1,1.9684,0.42278;0.2,2.9654,0.42278;0.3,3.6319,0.42278;0.4,4.1121,0.42278;0.5,4.4668,0.42278;0.6,4.7284,0.42278;0.7,4.9161,0.42278;0.8,5.042,0.42278;0.9,5.1131,0.42278;1,5.1337,0.42278;1,5.1337,0.42278",
"0.00060397,0.00060397",
"0,7.2476;0.1,7.2476;0.2,7.2476;0.3,7.2476;0.4,7.2476;0.5,7.2476;0.6,7.2476;0.7,7.2476;0.8,7.2476;0.9,7.2476;1,7.2476;1,7.2476",
"0,3.0198,0.30198;0.1,3.0198,0.30198;0.2,3.0198,0.30198;0.3,3.0198,0.30198;0.4,3.0198,0.30198;0.5,3.0198,0.30198;0.6,3.0198,0.30198;0.7,3.0198,0.30198;0.8,3.0198,0.30198;0.9,3.0198,0.30198;1,3.0198,0.30198;1,3.0198,0.30198",
"0,0.68235,0.29412,1;1,0.68235,0.29412,1",
"0,0;0.1,0.19191,0.19191;0.2,0.37814,0.3;0.3,0.56726,0.3;0.4,0.76448,0.3;0.5,0.97426,0.3;0.6,1.2016,0.3;0.7,1.453,0.3;0.8,1.7384,0.3;0.9,2.075,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.38077,0.24375;0.83521,0.525;1,1",
"0,0.74118,0.2902,1;1,0.74118,0.2902,1",
"0,1;0.41199,0.1125;0.83895,0.41875;1,1",
"11755027734",
"0,0.69412,0.2,1;1,0.69412,0.2,1",
"0,0;0.1,1.5542,0.5;0.2,2.5596,0.5;0.3,3.281,0.5;0.4,3.8191,0.5;0.5,4.2248,0.5;0.6,4.5278,0.5;0.7,4.7467,0.5;0.8,4.8938,0.5;0.9,4.9766,0.5;1,5,0.5;1,5,0.5",
"0,1;0.24564,0.76875;0.71571,1;0.74439,0.825;0.77431,1;0.8005,0.8;0.82918,1;0.86658,0.80625;0.90025,1;0.92893,0.8125;0.96135,0.99375;0.9813,0.80625;1,1",
"108130357346045",
"0,0;0.1,1.8651,0.5;0.2,3.0716,0.5;0.3,3.9372,0.5;0.4,4.5829,0.5;0.5,5.0698,0.5;0.6,5.4333,0.5;0.7,5.6961,0.5;0.8,5.8726,0.5;0.9,5.9719,0.5;1,6,0.5;1,6,0.5",
"0,1;0.2793,0.4375;0.83915,0.75;1,1",
"0,0;0.1,0.39597,0.2;0.2,0.58763,0.2;0.3,0.71475,0.2;0.4,0.80603,0.2;0.5,0.87336,0.2;0.6,0.92298,0.2;0.7,0.95859,0.2;0.8,0.98249,0.2;1,0",
"40,40",
"-2.5",
"0,1;0.23815,0.88125;0.81671,0.91875;1,1",
"0,0;0.1,1.2434,0.5;0.2,2.0477,0.5;0.3,2.6248,0.5;0.4,3.0553,0.5;0.5,3.3798,0.5;0.6,3.6222,0.5;0.7,3.7974,0.5;0.8,3.9151,0.5;0.9,3.9813,0.5;1,4,0.5;1,4,0.5",
"0,0;0.1,1.088,0.5;0.2,1.7917,0.5;0.3,2.2967,0.5;0.4,2.6734,0.5;0.5,2.9574,0.5;0.6,3.1694,0.5;0.7,3.3227,0.5;0.8,3.4257,0.5;0.9,3.4836,0.5;1,3.5,0.5;1,3.5,0.5",
"0,0.61176,0.16863,1;1,0.61176,0.16863,1",
"0,0;0.1,1.3251,0.4;0.2,2.3105,0.4;0.3,3.067,0.4;0.4,3.6545,0.4;0.5,4.1092,0.4;0.6,4.4549,0.4;0.7,4.7075,0.4;0.8,4.8781,0.4;0.9,4.9737,0.4;1,5,0.4;1,5,0.4",
"0,1;0.22569,0;0.78928,0.2375;1,1",
"134011190273375",
"60",
"0,0.62745,0.17255,1;1,0.62745,0.17255,1",
"-250,250",
"-1.5,1.5",
"0,1;0.2394,0;0.8005,0.2625;1,1",
"0,4.5,0.5;0.1,4.5,0.5;0.2,4.5,0.5;0.3,4.5,0.5;0.4,4.5,0.5;0.5,4.5,0.5;0.6,4.5,0.5;0.7,4.5,0.5;0.8,4.5,0.5;0.9,4.5,0.5;1,4.5,0.5;1,4.5,0.5",
"0,0.69804,0.27451,1;1,0.69804,0.27451,1",
"0,4,0.4;0.1,4,0.4;0.2,4,0.4;0.3,4,0.4;0.4,4,0.4;0.5,4,0.4;0.6,4,0.4;0.7,4,0.4;0.8,4,0.4;0.9,4,0.4;1,4,0.4;1,4,0.4",
"0,1;0.1384,0;0.80175,0;1,1",
"0,0;0.1,0.79508,0.4;0.2,1.3863,0.4;0.3,1.8402,0.4;0.4,2.1927,0.4;0.5,2.4655,0.4;0.6,2.6729,0.4;0.7,2.8245,0.4;0.8,2.9269,0.4;0.9,2.9842,0.4;1,3,0.4;1,3,0.4",
"75990487030910",
"0,0.066667,0.59608,1;1,0.066667,0.59608,1",
"-360,350",
"0,0;0.1,0.27794,0.27794;0.2,0.54551,0.54551;0.3,0.81625,0.81625;0.4,1.0982,1;0.5,1.3982,1;0.6,1.7238,1;0.7,2.0848,1;0.8,2.4958,1;0.9,2.9825,1;1,3.6,1;1,3.6,1",
"0.00066667,0.00066667",
"-0.58",
"83086555210331",
"0,1;0.20849,0;0.49688,0;0.78777,0;1,1",
"-0.52",
"76084624943469",
"0,1;0.50437,0;1,1",
"-0.56",
"71725986475684",
"0,0.46667,1,0.52941;1,0.46667,1,0.52941",
"0,2.5,0.3;1,2.5,0.3",
"0,1;0.23596,0;0.78777,0.29375;1,1",
"0,1.5,0.3;1,1.5,0.3",
"82825008668013",
"0,0;0.1,0.19789,0.19789;0.2,0.38675,0.3;0.3,0.57699,0.3;0.4,0.77449,0.3;0.5,0.98409,0.3;0.6,1.211,0.3;0.7,1.4617,0.3;0.8,1.746,0.3;0.9,2.0805,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.29838,0.46875;0.7628,0.7625;1,1",
"13992327687",
"0,0.62745,0.32157,1;1,0.62745,0.32157,1",
"0,1;0.28589,0;0.85144,0.3375;1,1",
"0,0.43137,1,0.65882;1,0.43137,1,0.65882",
"0,0;0.1,0.31663,0.31663;0.2,0.6188,0.5;0.3,0.92318,0.5;0.4,1.2392,0.5;0.5,1.5746,0.5;0.6,1.9375,0.5;0.7,2.3387,0.5;0.8,2.7936,0.5;0.9,3.3289,0.5;1,4,0.5;1,4,0.5",
"0,1;0.24969,0;0.73283,0.3375;1,1",
"97216308387813",
"0,0.38824,1,0.69412;1,0.38824,1,0.69412",
"0,0.42353,0.62353,1;1,0.42353,0.62353,1",
"0,0.38431,1,0.52941;1,0.38431,1,0.52941",
"0,0.52941,1,0.49412;1,0.52941,1,0.49412",
"0,0.65,0.1;1,0.65,0.1",
"0,1;0.14981,0.0875;0.82147,0.24375;1,1",
"14354336687",
"0,0.5,0.1;1,0.5,0.1",
"75389644060501",
"0,1;0.42197,0.7625;0.8427,0.875;1,1",
"86612156355527",
"0,0.44706,1,0.52941;1,0.44706,1,0.52941",
"0,1;0.43571,0.625;0.8427,0.875;1,1",
"15810715806",
"0,0.57647,0.22745,1;1,0.57647,0.22745,1",
"0,1;0.31336,0;0.81149,0.19375;1,1",
"0,0.4,0.1;1,0.4,0.1",
"0,0.32157,0.62745,1;1,0.32157,0.62745,1",
"0,0.43137,1,0.5451;1,0.43137,1,0.5451",
"0,0;0.1,0.56345,0.56345;0.2,1.1017,1;0.3,1.6421,1;0.4,2.2003,1;0.5,2.7897,1;0.6,3.4243,1;0.7,4.1222,1;0.8,4.9106,1;0.9,5.8362,1;1,7,1;1,7,1",
"0,1;0.23096,0;0.85019,0.2375;1,1",
"0,0.4549,1,0.60784;1,0.4549,1,0.60784",
"0,0.44706,1,0.58431;1,0.44706,1,0.58431",
"0,3,0.3;0.1,3,0.3;0.2,3,0.3;0.3,3,0.3;0.4,3,0.3;0.5,3,0.3;0.6,3,0.3;0.7,3,0.3;0.8,3,0.3;0.9,3,0.3;1,3,0.3;1,3,0.3",
"0,1;0.2834,0.4125;0.80774,0.70625;1,1",
"0,0.39608,1,0.81961;1,0.39608,1,0.81961",
"0,1;0.18602,0.1125;0.82147,0.24375;1,1",
"79240313878955",
"0,1;0.39451,0.625;0.8427,0.875;1,1",
"0,0.4549,1,0.59216;1,0.4549,1,0.59216",
"0,0.48627,1,0.56471;1,0.48627,1,0.56471",
"0,1;0.14856,0.76875;0.88514,0.7375;1,1",
"0,0.40392,1,0.62353;1,0.40392,1,0.62353",
"0,2.2,0.3;1,2.2,0.3",
"0,1;0.30087,0.525;0.84145,0.7;1,1",
"0,0;0.1,0.14169,0.14169;0.2,0.27799,0.2;0.3,0.41579,0.2;0.4,0.55902,0.2;0.5,0.71097,0.2;0.6,0.87519,0.2;0.7,1.0562,0.2;0.8,1.2609,0.2;0.9,1.5007,0.2;1,1.8,0.2;1,1.8,0.2",
"0,0;0.1,0.15743,0.15743;0.2,0.30887,0.2;0.3,0.46198,0.2;0.4,0.62113,0.2;0.5,0.78997,0.2;0.6,0.97243,0.2;0.7,1.1736,0.2;0.8,1.401,0.2;0.9,1.6675,0.2;1,2,0.2;1,2,0.2",
"0,0.3,0",
"0,0.45882,1,0.79216;1,0.45882,1,0.79216",
"1.8,2.5",
"1.5,2.5",
"0,1;0.27466,0.21875;0.84395,0.33125;1,1",
"12363673327",
"0,1;0.28589,0.85;0.81523,0.93125;1,1",
"0,0.6549,1,0.86667;1,0.6549,1,0.86667",
"0,0.9,0.1;1,0.9,0.1",
"0,1;0.2035,0.08125;0.82522,0.425;1,1",
"11855544753",
"14944433028",
"16924714763",
"0,0.20392,0.81569,1;1,0.20392,0.81569,1",
"0,1;0.17104,0;0.75406,0.51875;1,1",
"4.6",
"-0.05",
"0,0.22745,1,0.70196;1,0.22745,1,0.70196",
"0,1;0.17104,0;0.68789,0.79375;1,1",
"4.35",
"0,0.36863,1,0.89412;1,0.36863,1,0.89412",
"9930742228",
"0,1;0.24594,0.63125;0.74157,0.8;1,1",
"13315699616",
"15253860988",
"0,1,0.4,0.16471;1,1,0.4,0.16471",
"0,1;0.20449,0.86875;0.82419,0.90625;1,1",
"16504098653",
"0,0.96078,1,0.25098;1,0.96078,1,0.25098",
"0,0;0.1,3.5929,1.0014;0.2,5.8089,1.0014;0.3,7.3697,1.0014;0.4,8.5219,1.0014;0.5,9.3845,1.0014;0.6,10.025,1.0014;0.7,10.486,1.0014;0.8,10.795,1.0014;0.9,10.967,1.0014;1,11.016,1.0014;1,11.016,1.0014",
"0.050072,0.050072",
"11597664950",
"0,1,1,0.27451;1,1,1,0.27451",
"0,12.017;0.1,12.017;0.2,12.017;0.3,12.017;0.4,12.017;0.5,12.017;0.6,12.017;0.7,12.017;0.8,12.017;0.9,12.017;1,12.017;1,12.017",
"0.0010014,0.0010014",
"0,1;0.31796,0.73125;0.86658,0.84375;1,1",
"1.7,2.3",
"0,0;0.1,2.7763,0.50072;0.2,4.4887,0.50072;0.3,5.6948,0.50072;0.4,6.5851,0.50072;0.5,7.2516,0.50072;0.6,7.7468,0.50072;0.7,8.1031,0.50072;0.8,8.3414,0.50072;0.9,8.4749,0.50072;1,8.5123,0.50072;1,8.5123,0.50072",
"0,1.0014,0",
"0,0;0.1,1.8286,1.0014;0.2,3.3289,1.0014;0.3,4.5596,1.0014;0.4,5.5617,1.0014;0.5,6.3656,1.0014;0.6,6.9935,1.0014;0.7,7.4619,1.0014;0.8,7.7825,1.0014;0.9,7.9629,1.0014;1,8.0115,1.0014;1,8.0115,1.0014",
"1.0014,1.0014",
"0,1;0.2581,0.8375;0.84539,0.95625;1,1",
"0,0.94118,1,0.27843;1,0.94118,1,0.27843",
"1.5,2.2",
"0,0.3505,0.10014;1,0.3505,0.10014",
"7.0101,15.022",
"0,1;0.16833,0;0.8005,0.23125;1,1",
"1497919499",
"0,0;0.1,1.9598,0.50072;0.2,3.1685,0.50072;0.3,4.0198,0.50072;0.4,4.6483,0.50072;0.5,5.1188,0.50072;0.6,5.4684,0.50072;0.7,5.7199,0.50072;0.8,5.8881,0.50072;0.9,5.9823,0.50072;1,6.0087,0.50072;1,6.0087,0.50072",
"2.7",
"0,0;0.1,3.8393,0.70101;0.2,5.1971,0.70101;0.3,6.073,0.70101;0.4,6.6951,0.70101;0.5,7.1516,0.70101;0.6,7.4874,0.70101;0.7,7.7285,0.70101;0.8,7.8908,0.70101;0.9,7.9837,0.70101;1,8.0115,0.70101;1,8.0115,0.70101",
"0,0;0.1,2.515,0.50072;0.2,4.0662,0.50072;0.3,5.1588,0.50072;0.4,5.9653,0.50072;0.5,6.5691,0.50072;0.6,7.0177,0.50072;0.7,7.3405,0.50072;0.8,7.5564,0.50072;0.9,7.6772,0.50072;1,7.7111,0.50072;1,7.7111,0.50072",
"0,0.20029,0",
"0.40058,0.40058",
"0,1;0.22444,0.43125;0.8591,0.6375;1,1",
"0,0;0.1,2.4903,0.50072;0.2,4.1013,0.50072;0.3,5.2572,0.50072;0.4,6.1194,0.50072;0.5,6.7694,0.50072;0.6,7.2549,0.50072;0.7,7.6057,0.50072;0.8,7.8414,0.50072;0.9,7.974,0.50072;1,8.0115,0.50072;1,8.0115,0.50072",
"2.0029,3.0043",
"0,0.71014,0",
"0,0;0.1,1.2967,0.71014;0.2,2.3606,0.71014;0.3,3.2333,0.71014;0.4,3.9439,0.71014;0.5,4.514,0.71014;0.6,4.9592,0.71014;0.7,5.2914,0.71014;0.8,5.5187,0.71014;0.9,5.6466,0.71014;1,5.6811,0.71014;1,5.6811,0.71014",
"0.71014,0.71014",
"0,0;0.1,1.3897,0.35507;0.2,2.2468,0.35507;0.3,2.8505,0.35507;0.4,3.2962,0.35507;0.5,3.6298,0.35507;0.6,3.8777,0.35507;0.7,4.056,0.35507;0.8,4.1753,0.35507;0.9,4.2421,0.35507;1,4.2608,0.35507;1,4.2608,0.35507",
"0.035507,0.035507",
"0,0;0.1,1.7835,0.35507;0.2,2.8834,0.35507;0.3,3.6582,0.35507;0.4,4.2301,0.35507;0.5,4.6583,0.35507;0.6,4.9764,0.35507;0.7,5.2053,0.35507;0.8,5.3583,0.35507;0.9,5.4441,0.35507;1,5.4681,0.35507;1,5.4681,0.35507",
"0,0;0.1,2.7225,0.4971;0.2,3.6853,0.4971;0.3,4.3065,0.4971;0.4,4.7476,0.4971;0.5,5.0713,0.4971;0.6,5.3094,0.4971;0.7,5.4804,0.4971;0.8,5.5955,0.4971;0.9,5.6614,0.4971;1,5.6811,0.4971;1,5.6811,0.4971",
"0,0.24855,0.071014;1,0.24855,0.071014",
"4.971,10.652",
"0,0.14203,0",
"0.28406,0.28406",
"0,0;0.1,1.7659,0.35507;0.2,2.9083,0.35507;0.3,3.728,0.35507;0.4,4.3394,0.35507;0.5,4.8003,0.35507;0.6,5.1446,0.35507;0.7,5.3934,0.35507;0.8,5.5605,0.35507;0.9,5.6545,0.35507;1,5.6811,0.35507;1,5.6811,0.35507",
"1.4203,2.1304",
"0,0;0.1,1.9687,0.35507;0.2,3.183,0.35507;0.3,4.0383,0.35507;0.4,4.6696,0.35507;0.5,5.1423,0.35507;0.6,5.4934,0.35507;0.7,5.7461,0.35507;0.8,5.9151,0.35507;0.9,6.0097,0.35507;1,6.0362,0.35507;1,6.0362,0.35507",
"0,0;0.1,2.5478,0.71014;0.2,4.1192,0.71014;0.3,5.226,0.71014;0.4,6.043,0.71014;0.5,6.6547,0.71014;0.6,7.1091,0.71014;0.7,7.4361,0.71014;0.8,7.6548,0.71014;0.9,7.7772,0.71014;1,7.8115,0.71014;1,7.8115,0.71014",
"0,8.5217;0.1,8.5217;0.2,8.5217;0.3,8.5217;0.4,8.5217;0.5,8.5217;0.6,8.5217;0.7,8.5217;0.8,8.5217;0.9,8.5217;1,8.5217;1,8.5217",
"0.00071014,0.00071014",
"0,0;0.1,1.645,0.29667;0.2,2.6595,0.29667;0.3,3.3741,0.29667;0.4,3.9016,0.29667;0.5,4.2966,0.29667;0.6,4.59,0.29667;0.7,4.8011,0.29667;0.8,4.9423,0.29667;0.9,5.0213,0.29667;1,5.0435,0.29667;1,5.0435,0.29667",
"0.029667,0.029667",
"0,7.1202;0.1,7.1202;0.2,7.1202;0.3,7.1202;0.4,7.1202;0.5,7.1202;0.6,7.1202;0.7,7.1202;0.8,7.1202;0.9,7.1202;1,7.1202;1,7.1202",
"0.00059335,0.00059335",
"0,0;0.1,2.1288,0.59335;0.2,3.4417,0.59335;0.3,4.3665,0.59335;0.4,5.0492,0.59335;0.5,5.5603,0.59335;0.6,5.9399,0.59335;0.7,6.2131,0.59335;0.8,6.3959,0.59335;0.9,6.4982,0.59335;1,6.5268,0.59335;1,6.5268,0.59335",
"0,0.59335,0",
"0,0;0.1,1.0834,0.59335;0.2,1.9724,0.59335;0.3,2.7015,0.59335;0.4,3.2953,0.59335;0.5,3.7716,0.59335;0.6,4.1436,0.59335;0.7,4.4211,0.59335;0.8,4.6111,0.59335;0.9,4.718,0.59335;1,4.7468,0.59335;1,4.7468,0.59335",
"0.59335,0.59335",
"0,0.20767,0.059335;1,0.20767,0.059335",
"4.1534,8.9002",
"0,0;0.1,1.4755,0.29667;0.2,2.43,0.29667;0.3,3.1149,0.29667;0.4,3.6257,0.29667;0.5,4.0109,0.29667;0.6,4.2985,0.29667;0.7,4.5064,0.29667;0.8,4.646,0.29667;0.9,4.7246,0.29667;1,4.7468,0.29667;1,4.7468,0.29667",
"1.1867,1.78",
"0,0;0.1,1.1611,0.29667;0.2,1.8773,0.29667;0.3,2.3817,0.29667;0.4,2.7541,0.29667;0.5,3.0329,0.29667;0.6,3.24,0.29667;0.7,3.389,0.29667;0.8,3.4886,0.29667;0.9,3.5445,0.29667;1,3.5601,0.29667;1,3.5601,0.29667",
"0,0;0.1,1.4901,0.29667;0.2,2.4092,0.29667;0.3,3.0566,0.29667;0.4,3.5344,0.29667;0.5,3.8922,0.29667;0.6,4.158,0.29667;0.7,4.3492,0.29667;0.8,4.4771,0.29667;0.9,4.5487,0.29667;1,4.5688,0.29667;1,4.5688,0.29667",
"0,0;0.1,2.2748,0.41534;0.2,3.0792,0.41534;0.3,3.5982,0.41534;0.4,3.9668,0.41534;0.5,4.2373,0.41534;0.6,4.4362,0.41534;0.7,4.5791,0.41534;0.8,4.6753,0.41534;0.9,4.7303,0.41534;1,4.7468,0.41534;1,4.7468,0.41534",
"0,0.11867,0",
"0.23734,0.23734",
"0,1,0.38824,0.18431;1,1,0.38824,0.18431",
"-75,-50",
"0,7.05,0.705;0.1,7.0352,0.705;0.2,6.9825,0.705;0.3,6.8891,0.705;0.4,6.7511,0.705;0.5,6.562,0.705;0.6,6.3122,0.705;0.7,5.9876,0.705;0.8,5.5652,0.705;0.9,5.0058,0.705;1,4.23,0.705;1,4.23,0.705",
"0.000141,0.000141",
"0,1;0.21197,0;0.78928,0.25625;1,1",
"0,0;0.1,4.2463,0.987;0.2,6.2618,0.987;0.3,7.5941,0.987;0.4,8.5493,0.987;0.5,9.2531,0.987;0.6,9.7715,0.987;0.7,10.143,0.987;0.8,10.393,0.987;0.9,10.534,0.987;1,10.575,0.987;1,10.575,0.987",
"0,7.05,0.705;0.1,7.0241,0.705;0.2,6.9319,0.705;0.3,6.7685,0.705;0.4,6.5269,0.705;0.5,6.1959,0.705;0.6,5.7589,0.705;0.7,5.1907,0.705;0.8,4.4516,0.705;0.9,3.4727,0.705;1,2.115,0.705;1,2.115,0.705",
"0,0.29804,0.52157,1;1,0.29804,0.52157,1",
"0,0;0.1,5.0956,0.987;0.2,7.5141,0.987;0.3,9.113,0.987;0.4,10.259,0.987;0.5,11.104,0.987;0.6,11.726,0.987;0.7,12.172,0.987;0.8,12.471,0.987;0.9,12.641,0.987;1,12.69,0.987;1,12.69,0.987",
"0,0;0.1,0.9165,0.705;0.2,1.833,0.705;0.3,2.7495,0.705;0.4,3.666,0.705;0.5,4.5825,0.705;0.6,5.499,0.705;0.7,6.4155,0.705;0.8,7.332,0.705;0.9,8.2485,0.705;1,9.165,0.705;1,9.165,0.705",
"0,1;0.21197,0;0.91521,0;1,1",
"11822996479",
"0,0.48627,0.68235,1;1,0.48627,0.68235,1",
"0.37",
"0,4.935,0.564;0.1,4.9202,0.564;0.2,4.8675,0.564;0.3,4.7741,0.564;0.4,4.6361,0.564;0.5,4.447,0.564;0.6,4.1972,0.564;0.7,3.8726,0.564;0.8,3.4502,0.564;0.9,2.8908,0.564;1,2.115,0.564;1,2.115,0.564",
"0,1.41;1,1.41",
"111943206710748",
"16924434689",
"0,2.397;0.1,2.397;0.2,2.397;0.3,2.397;0.4,2.397;0.5,2.397;0.6,2.397;0.7,2.397;0.8,2.397;0.9,2.397;1,2.397;1,2.397",
"0,1;0.10224,0;0.90025,0;1,1",
"6631155345",
"0,0.54902,0.64706,1;1,0.54902,0.64706,1",
"15,20",
"0,0;0.1,2.5478,0.705;0.2,3.7571,0.705;0.3,4.5565,0.705;0.4,5.1296,0.705;0.5,5.5519,0.705;0.6,5.8629,0.705;0.7,6.086,0.705;0.8,6.2355,0.705;0.9,6.3203,0.705;1,6.345,0.705;1,6.345,0.705",
"105297877930574",
"0,0.34902,0.16863,0.019608;1,0.34902,0.16863,0.019608",
"5.7",
"0,0;0.1,2.8173,0.564;0.2,4.26,0.564;0.3,4.9559,0.564;0.4,5.3041,0.564;0.5,5.4825,0.564;0.6,5.5728,0.564;0.7,5.6158,0.564;0.8,5.6338,0.564;0.9,5.6393,0.564;1,5.64,0.564;1,5.64,0.564",
"12937922388",
"0,0.54118,0.63922,1;1,0.54118,0.63922,1",
"0,0.36471,0.16471,0.047059;1,0.36471,0.16471,0.047059",
"0,9.165,0.564;0.1,9.1391,0.564;0.2,9.0469,0.564;0.3,8.8835,0.564;0.4,8.6419,0.564;0.5,8.3109,0.564;0.6,7.8739,0.564;0.7,7.3057,0.564;0.8,6.5666,0.564;0.9,5.5877,0.564;1,4.23,0.564;1,4.23,0.564",
"5.4",
"-15,-15",
"6.7",
"70513431100180",
"0,3.525;0.1,3.525;0.2,3.525;0.3,3.525;0.4,3.525;0.5,3.525;0.6,3.525;0.7,3.525;0.8,3.525;0.9,3.525;1,3.525;1,3.525",
"7.1",
"86779984483816",
"0,0,0.53333,1;1,0,0.53333,1",
"0,0;0.1,0.23889,0.23889;0.2,0.4684,0.4684;0.3,0.7,0.5;0.4,0.94022,0.5;0.5,1.1944,0.5;0.6,1.4685,0.5;0.7,1.7699,0.5;0.8,2.1095,0.5;0.9,2.5065,0.5;1,3,0.5;1,3,0.5",
"0,1;0.53184,0;1,1",
"0,0,0.68235,1;1,0,0.68235,1",
"0,1;0.50187,0.50625;1,1",
"0,0;0.1,0.63705,0.63705;0.2,1.2491,1;0.3,1.8667,1;0.4,2.5072,1;0.5,3.1852,1;0.6,3.916,1;0.7,4.7196,1;0.8,5.6254,1;0.9,6.6839,1;1,8,1;1,8,1",
"0,1;0.45943,0;1,1",
"0,0,0.45098,1;1,0,0.45098,1",
"16504055084",
"0,0;0.1,0.47778,0.47778;0.2,0.93681,0.93681;0.3,1.4,1;0.4,1.8804,1;0.5,2.3889,1;0.6,2.937,1;0.7,3.5397,1;0.8,4.2191,1;0.9,5.0129,1;1,6,1;1,6,1",
"13195681934",
"0,0;0.1,0.15926,0.15926;0.2,0.31227,0.31227;0.3,0.46667,0.46667;0.4,0.62681,0.5;0.5,0.7963,0.5;0.6,0.979,0.5;0.7,1.1799,0.5;0.8,1.4064,0.5;0.9,1.671,0.5;1,2,0.5;1,2,0.5",
"0,1;0.50312,0.725;1,1",
"95413229504542",
"0,0;0.5,0.7,0.1;1,0.54645",
"6,8",
"0,-1.35;0.20075,-1.425;0.50249,0.7875;1,-1.5375",
"0,1;0.45693,0;1,1",
"0,7;1,7",
"0,0,0.6,1;1,0,0.6,1",
"0,1;0.099875,0;0.84145,0;1,1",
"0,0.43922,0.80392,1;1,0.43922,0.80392,1",
"0,0;0.1,4.9844,2;0.2,7.5091,2;0.3,9.197,2;0.4,10.413,2;0.5,11.311,2;0.6,11.974,2;0.7,12.449,2;0.8,12.768,2;0.9,12.948,2;1,13,2;1,13,2",
"0,1;0.22943,0.64375;0.81172,0.7125;1,1",
"5,18",
"0,1;0.14838,0;0.79676,0.2;1,1",
"71682958286277",
"0,0.32941,0.5098,1;1,0.32941,0.5098,1",
"0,0;0.1,0.84925,0.84925;0.2,1.6668,1.6668;0.3,2.4941,2;0.4,3.3556,2;0.5,4.2723,2;0.6,5.2672,2;0.7,6.3701,2;0.8,7.626,2;0.9,9.1131,2;1,11,2;1,11,2",
"0,1;0.28714,0;0.87016,0.28125;1,1",
"0,0.32549,0.67451,1;1,0.32549,0.67451,1",
"0,0;0.1,1.1581,1.1581;0.2,2.273,2;0.3,3.401,2;0.4,4.5758,2;0.5,5.8259,2;0.6,7.1825,2;0.7,8.6865,2;0.8,10.399,2;0.9,12.427,2;1,15,2;1,15,2",
"18369800560",
"0,0.34902,0.52157,1;1,0.34902,0.52157,1",
"0,0;0.1,0.54043,0.54043;0.2,1.0607,1;0.3,1.5871,1;0.4,2.1354,1;0.5,2.7188,1;0.6,3.3519,1;0.7,4.0537,1;0.8,4.8529,1;0.9,5.7992,1;1,7,1;1,7,1",
"0,0.043137,0.15686,0.42353;1,0.043137,0.15686,0.42353",
"0,0;0.1,0.69484,0.69484;0.2,1.3638,1;0.3,2.0406,1;0.4,2.7455,1;0.5,3.4955,1;0.6,4.3095,1;0.7,5.2119,1;0.8,6.2395,1;0.9,7.4562,1;1,9,1;1,9,1",
"0,1;0.3608,0.4625;0.84395,0.73125;1,1",
"0,0;0.1,0.61764,0.61764;0.2,1.2122,1;0.3,1.8139,1;0.4,2.4404,1;0.5,3.1071,1;0.6,3.8307,1;0.7,4.6328,1;0.8,5.5462,1;0.9,6.6277,1;1,8,1;1,8,1",
"112748424467108",
"0,0.40392,0.76078,1;1,0.40392,0.76078,1",
"0,8;0.302,10;0.501,8;0.8,10;1,8",
"0,-0.3;1,-0.3",
"0,1;0.27341,0;1,1",
"0,0.25882,0.59216,1;1,0.25882,0.59216,1",
"0,0;0.1,1.0809,1.0809;0.2,2.1214,2;0.3,3.1743,2;0.4,4.2708,2;0.5,5.4375,2;0.6,6.7037,2;0.7,8.1074,2;0.8,9.7058,2;0.9,11.598,2;1,14,2;1,14,2",
"0,0.36863,0.64314,1;1,0.36863,0.64314,1",
"0,0;0.1,1.3897,1.3897;0.2,2.7276,2;0.3,4.0812,2;0.4,5.491,2;0.5,6.9911,2;0.6,8.6191,2;0.7,10.424,2;0.8,12.479,2;0.9,14.912,2;1,18,2;1,18,2",
"0,0;0.1,1.5441,1.5441;0.2,3.0306,2;0.3,4.5347,2;0.4,6.1011,2;0.5,7.7679,2;0.6,9.5767,2;0.7,11.582,2;0.8,13.865,2;0.9,16.569,2;1,20,2;1,20,2",
"0,0.38039,0.67843,1;1,0.38039,0.67843,1",
"130910060014626",
"0,0.32941,0.52941,1;1,0.32941,0.52941,1",
"0,0.29412,0.50588,1;1,0.29412,0.50588,1",
"0,1;0.49313,0;1,1",
"0,0.32941,0.56471,1;1,0.32941,0.56471,1",
"0,0.31373,0.55294,1;1,0.31373,0.55294,1",
"0,0.30588,0.60784,1;1,0.30588,0.60784,1",
"18453651571",
"0,1;0.12484,0.5;0.83396,0.6625;1,1",
"2.55",
"0,0.27843,0.50588,1;1,0.27843,0.50588,1",
"0,1;0.10487,0;0.87391,0.2625;1,1",
"0,0.96863,0,1;1,0.96863,0,1",
"0,1;0.5,0.4;1,1",
"122939015753652",
"0,0.4,1,0.36863;1,0.4,1,0.36863",
"0,1,0.3;0.1,1,0.3;0.2,1,0.3;0.3,1,0.3;0.4,1,0.3;0.5,1,0.3;0.6,1,0.3;0.7,1,0.3;0.8,1,0.3;0.9,1,0.3;1,1,0.3",
"0,1;0.23096,0.425;0.49688,0;0.87516,0.31875;1,1",
"0,0.48235,1,0.4549;1,0.48235,1,0.4549",
"0,0.4,0.05;1,0.4,0.05",
"7.5,10",
"0,0.15;0.29676,0.6;0.69451,0.4125;1,-0.225",
"0,1;0.43321,0.175;0.82272,0.4375;1,1",
"11226108137",
"0,0.32549,1,0.34902;1,0.32549,1,0.34902",
"1.3,1.9",
"0,0.25,0.05;1,0.25,0.05",
"7.5,12",
"0,1;0.42821,0.03125;0.86267,0.58125;1,1",
"0,0;0.1,0.23161,0.23161;0.2,0.45459,0.33333;0.3,0.68021,0.33333;0.4,0.91516,0.33333;0.5,1.1652,0.33333;0.6,1.4365,0.33333;0.7,1.7373,0.33333;0.8,2.0798,0.33333;0.9,2.4854,0.33333;1,3,0.33333;1,3,0.33333",
"0,1;0.16355,0.175;0.49688,0;0.87765,0.15625;1,1",
"0,0.98039,0.41569,1;1,0.98039,0.41569,1",
"0,1;0.1985,0.0875;0.49688,0;0.87765,0.13125;1,1",
"0,1,0.49412,1;1,1,0.49412,1",
"0,0;0.1,0.28308,0.28308;0.2,0.55561,0.33333;0.3,0.83136,0.33333;0.4,1.1185,0.33333;0.5,1.4241,0.33333;0.6,1.7557,0.33333;0.7,2.1234,0.33333;0.8,2.542,0.33333;0.9,3.0377,0.33333;1,3.6667,0.33333;1,3.6667,0.33333",
"0,1;0.14232,0.175;0.49688,0;0.87141,0.1625;1,1",
"-0.55",
"0,0.94118,0.27451,1;1,0.94118,0.27451,1",
"0,0.95686,0.36863,1;1,0.95686,0.36863,1",
"0,1.8,0.2;1,1.8,0.2",
"0,0.8549,0.27451,1;1,0.8549,0.27451,1",
"0,1;0.099751,0.5125;0.86284,0.5125;1,1",
"0,0,0.16471,0.47451;1,0,0.16471,0.47451",
"0,0.0039216,0.24706,0.46275;1,0.0039216,0.24706,0.46275",
"0,0;0.1,0.46627,0.2;0.2,0.76789,0.2;0.3,0.98431,0.2;0.4,1.1457,0.2;0.5,1.2674,0.2;0.6,1.3583,0.2;0.7,1.424,0.2;0.8,1.4681,0.2;0.9,1.493,0.2;1,1.5,0.2;1,1.5,0.2",
"119305519297143",
"0,1;0.32668,0.65625;0.79676,0.76875;1,1",
"0,0.031373,0.23922,0.45098;1,0.031373,0.23922,0.45098",
"0,0.094118,0.18824,0.40784;1,0.094118,0.18824,0.40784",
"0,0;0.1,2.4868,0.8;0.2,4.0954,0.8;0.3,5.2497,0.8;0.4,6.1106,0.8;0.5,6.7597,0.8;0.6,7.2444,0.8;0.7,7.5948,0.8;0.8,7.8301,0.8;0.9,7.9626,0.8;1,8,0.8;1,8,0.8",
"0,1;0.36534,0.28125;0.79302,0.4875;1,1",
"-80,80",
"0,0;0.1,2.7976,0.5;0.2,4.6073,0.5;0.3,5.9059,0.5;0.4,6.8744,0.5;0.5,7.6046,0.5;0.6,8.15,0.5;0.7,8.5441,0.5;0.8,8.8089,0.5;0.9,8.9579,0.5;1,9,0.5;1,9,0.5",
"0,0.047059,0.37255,0.69412;1,0.047059,0.37255,0.69412",
"0,0.047059,0.34902,0.6549;1,0.047059,0.34902,0.6549",
"0,0;0.1,1.8651,0.7;0.2,3.0716,0.7;0.3,3.9372,0.7;0.4,4.5829,0.7;0.5,5.0698,0.7;0.6,5.4333,0.7;0.7,5.6961,0.7;0.8,5.8726,0.7;0.9,5.9719,0.7;1,6,0.7;1,6,0.7",
"0,0;0.1,2.4868,0.7;0.2,4.0954,0.7;0.3,5.2497,0.7;0.4,6.1106,0.7;0.5,6.7597,0.7;0.6,7.2444,0.7;0.7,7.5948,0.7;0.8,7.8301,0.7;0.9,7.9626,0.7;1,8,0.7;1,8,0.7",
"0,0;0.1,2.1759,0.7;0.2,3.5835,0.7;0.3,4.5935,0.7;0.4,5.3468,0.7;0.5,5.9147,0.7;0.6,6.3389,0.7;0.7,6.6454,0.7;0.8,6.8514,0.7;0.9,6.9672,0.7;1,7,0.7;1,7,0.7",
"0,0.6,0",
"0,8.5;1,8.5",
"0,0;0.1,1.3988,0.5;0.2,2.3037,0.5;0.3,2.9529,0.5;0.4,3.4372,0.5;0.5,3.8023,0.5;0.6,4.075,0.5;0.7,4.2721,0.5;0.8,4.4044,0.5;0.9,4.4789,0.5;1,4.5,0.5;1,4.5,0.5",
"1.3,1.7",
"0,0;0.1,0.2416,0.2416;0.2,0.4695,0.3;0.3,0.68215,0.3;0.4,0.87763,0.3;0.5,1.0536,0.3;0.6,1.207,0.3;0.7,1.3338,0.3;0.8,1.4289,0.3;0.9,1.4855,0.3;1,1.5,0.3;1,1.5,0.3",
"0,1;0.20474,0;0.36205,0.1875;1,1",
"0,0.18,0.03;1,0.18,0.03",
"2,4",
"8037777212",
"0,1,0.4549,0.066667;1,1,0.4549,0.066667",
"1,1.4",
"0,0;0.1,1.6,1.6;0.2,3.2,2;0.3,4.8,2;0.4,6.4,2;0.5,8,2;0.6,9.6,2;0.7,11.2,2;0.8,12.8,2;0.9,14.4,2;1,16,2;1,16,2",
"0,1;0.20449,0;0.76933,0.44375;1,1",
"0,1.8,0",
"0,1,0.41961,0.14902;1,1,0.41961,0.14902",
"0,0;0.1,3.8342,0.9;0.2,5.7762,0.9;0.3,7.0746,0.9;0.4,8.0099,0.9;0.5,8.7009,0.9;0.6,9.2105,0.9;0.7,9.5761,0.9;0.8,9.8212,0.9;0.9,9.9599,0.9;1,10,0.9;1,10,0.9",
"0,1;0.2419,0;0.83915,0.43125;1,1",
"0,1;0.23441,0.3125;0.84414,0.59375;1,1",
"0,1;0.26933,0.7375;0.84663,0.8625;1,1",
"0,1.5,0.3;0.766,1.5,0.3;1,1.5,0.3",
"0,1;0.20449,0;0.8192,0.4625;1,1",
"0,1,0.48627,0.11765;1,1,0.48627,0.11765",
"16511723109",
"0,1;0.17955,0.5125;0.85536,0.5125;1,1",
"18568183566",
"0,-6,0",
"0,0.28,0.05;1,0.28,0.05",
"30,45",
"18,18",
"0,0,0.25;1,0,0.25",
"0,1;0.073658,0;0.77278,0.325;1,1",
"9499725747",
"0,0.031373,0.031373,1;1,0.031373,0.031373,1",
"0,1,0.94118,0.13333;1,1,0.94118,0.13333",
"0,0.23529,1,0.10196;1,0.23529,1,0.10196",
"0,1,0.49804,0.20784;1,1,0.49804,0.20784",
"0,1,0.16078,0.16078;1,1,0.16078,0.16078",
"0,3,0.5;0.1,3,0.5;0.2,3,0.5;0.3,3,0.5;0.4,3,0.5;0.5,3,0.5;0.6,3,0.5;0.7,3,0.5;0.8,3,0.5;0.9,3,0.5;1,3,0.5;1,3,0.5",
"0,1;0.27431,0.025;0.83915,0.24375;1,1",
"15855917528",
"12757089364",
"0,0;0.1,0.80754,0.5;0.2,1.5689,0.5;0.3,2.2789,0.5;0.4,2.9312,0.5;0.5,3.5177,0.5;0.6,4.0284,0.5;0.7,4.4501,0.5;0.8,4.7653,0.5;0.9,4.9523,0.5;1,5,0.5;1,5,0.5",
"0,1,0.18431,0.18431;1,1,0.18431,0.18431",
"0,0;0.1,0.72679,0.5;0.2,1.412,0.5;0.3,2.051,0.5;0.4,2.6381,0.5;0.5,3.166,0.5;0.6,3.6256,0.5;0.7,4.0051,0.5;0.8,4.2888,0.5;0.9,4.4571,0.5;1,4.5,0.5;1,4.5,0.5",
"96365879238113",
"0,1;0.28055,0.5;0.83292,0.775;1,1",
"0,1,0.11765,0.11765;1,1,0.11765,0.11765",
"16924846577",
"0,1;0.23317,0.28125;0.8616,0.4125;1,1",
"0,1,0.17255,0.17255;1,1,0.17255,0.17255",
"0,0.73725,0.12549,0.12549;1,0.73725,0.12549,0.12549",
"0,0;0.1,0.48453,0.48453;0.2,0.94136,0.5;0.3,1.3674,0.5;0.4,1.7587,0.5;0.5,2.1106,0.5;0.6,2.4171,0.5;0.7,2.6701,0.5;0.8,2.8592,0.5;0.9,2.9714,0.5;1,3,0.5;1,3,0.5",
"0,1,0.32941,0.32941;1,1,0.32941,0.32941",
"0,1;0.26434,0.81875;0.82045,0.9625;1,1",
"0,0.8,0",
"0,0;0.1,4.4296,2;0.2,7.4395,2;0.3,9.6449,2;0.4,11.309,2;0.5,12.573,2;0.6,13.52,2;0.7,14.207,2;0.8,14.669,2;0.9,14.928,2;1,15,2;1,15,2",
"0,0;0.1,9.1427,3;0.2,15.175,3;0.3,19.538,3;0.4,22.806,3;0.5,25.276,3;0.6,27.123,3;0.7,28.458,3;0.8,29.355,3;0.9,29.859,3;1,30,3;1,30,3",
"0,1;0.23815,0.21875;0.82544,0.54375;1,1",
"0,1,0.2902,0.2902;1,1,0.2902,0.2902",
"0,0;0.1,1.5359,0.7;0.2,2.5415,0.7;0.3,3.2665,0.7;0.4,3.8087,0.7;0.5,4.2179,0.7;0.6,4.5238,0.7;0.7,4.7448,0.7;0.8,4.8932,0.7;0.9,4.9766,0.7;1,5,0.7;1,5,0.7",
"0,1;0.202,0;0.7818,0.1875;1,1",
"0,0;0.1,1.9966,0.7;0.2,3.304,0.7;0.3,4.2465,0.7;0.4,4.9512,0.7;0.5,5.4833,0.7;0.6,5.8809,0.7;0.7,6.1683,0.7;0.8,6.3612,0.7;0.9,6.4695,0.7;1,6.5,0.7;1,6.5,0.7",
"0,1,0.27843,0.27843;1,1,0.27843,0.27843",
"0,1;0.10973,0.5;0.45012,0.49375;1,1",
"0,1,0.21569,0.21569;1,1,0.21569,0.21569",
"0,2,0.3;0.1,2,0.3;0.2,2,0.3;0.3,2,0.3;0.4,2,0.3;0.5,2,0.3;0.6,2,0.3;0.7,2,0.3;0.8,2,0.3;0.9,2,0.3;1,2,0.3;1,2,0.3",
"0,1;0.13858,0;0.79401,0.225;1,1",
"11843575561",
"0,1,0.20784,0.20784;1,1,0.20784,0.20784",
"12668063152",
"115137443384625",
"0,1,0.29804,0.29804;1,1,0.29804,0.29804",
"0,0;0.1,0.39579,0.39579;0.2,0.7735,0.5;0.3,1.154,0.5;0.4,1.549,0.5;0.5,1.9682,0.5;0.6,2.4219,0.5;0.7,2.9234,0.5;0.8,3.492,0.5;0.9,4.1611,0.5;1,5,0.5;1,5,0.5",
"11696029985",
"0,1,0.22745,0.22745;1,1,0.22745,0.22745",
"0,0.7;0.216,1,0.1;0.442,0.6,0.1;0.701,1,0.1;1,0.7",
"0,1,0.26275,0.26275;1,1,0.26275,0.26275",
"6,10",
"0,1;0.16604,0;0.83396,0.30625;1,1",
"13528076463",
"0,1,0.25098,0.25098;1,1,0.25098,0.25098",
"103256951912047",
"0,0;0.1,0.099504,0.099504;0.2,0.38665,0.3;0.3,0.83337,0.3;0.4,1.3963,0.3;0.5,2.0191,0.3;0.6,2.6384,0.3;0.7,3.192,0.3;0.8,3.627,0.3;0.9,3.9044,0.3;1,4,0.3;1,4,0.3",
"0,1;0.27091,0.16875;0.74532,0.625;1,1",
"87786318709324",
"0,1,0.23922,0.23922;1,1,0.23922,0.23922",
"0,0;0.1,0.26868,0.26868;0.2,0.52939,0.3;0.3,0.79417,0.3;0.4,1.0703,0.3;0.5,1.364,0.3;0.6,1.6822,0.3;0.7,2.0343,0.3;0.8,2.4338,0.3;0.9,2.905,0.3;1,3.5,0.3;1,3.5,0.3",
"0,1;0.22971,0;0.77778,0.23125;1,1",
"13560395718",
"0,0;0.1,0.32241,0.3;0.2,0.63527,0.3;0.3,0.953,0.3;0.4,1.2843,0.3;0.5,1.6368,0.3;0.6,2.0187,0.3;0.7,2.4411,0.3;0.8,2.9206,0.3;0.9,3.4861,0.3;1,4.2,0.3;1,4.2,0.3",
"129686026550546",
"0,0;0.1,0.11194,0.11194;0.2,0.43498,0.3;0.3,0.93754,0.3;0.4,1.5709,0.3;0.5,2.2715,0.3;0.6,2.9682,0.3;0.7,3.591,0.3;0.8,4.0804,0.3;0.9,4.3925,0.3;1,4.5,0.3;1,4.5,0.3",
"96766107101865",
"0,0.65098,0.098039,0.098039;1,0.65098,0.098039,0.098039",
"0,0;0.1,0.32213,0.3;0.2,0.626,0.3;0.3,0.90953,0.3;0.4,1.1702,0.3;0.5,1.4048,0.3;0.6,1.6093,0.3;0.7,1.7784,0.3;0.8,1.9052,0.3;0.9,1.9806,0.3;1,2,0.3;1,2,0.3",
"0,1;0.16479,0.15;0.49438,0;0.85643,0.25625;1,1",
"16940454301",
"0,0;0.1,0.074628,0.074628;0.2,0.28999,0.28999;0.3,0.62503,0.3;0.4,1.0472,0.3;0.5,1.5143,0.3;0.6,1.9788,0.3;0.7,2.394,0.3;0.8,2.7203,0.3;0.9,2.9283,0.3;1,3,0.3;1,3,0.3",
"0,0;0.1,0.06219,0.06219;0.2,0.24166,0.24166;0.3,0.52086,0.3;0.4,0.8727,0.3;0.5,1.2619,0.3;0.6,1.649,0.3;0.7,1.995,0.3;0.8,2.2669,0.3;0.9,2.4403,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.16105,0;0.85019,0.15625;1,1",
"0,1;0.2422,0.4875;0.81273,0.7125;1,1",
"11857153748",
"0,0;0.1,0.021384,0.021384;0.2,0.10072,0.10072;0.3,0.23069,0.23069;0.4,0.40181,0.3;0.5,0.60701,0.3;0.6,0.84113,0.3;0.7,1.1002,0.3;0.8,1.3813,0.3;0.9,1.6819,0.3;1,2,0.3;1,2,0.3",
"0,0.5;0.83146,0.50625;1,1",
"0,1,0.21961,0.21961;1,1,0.21961,0.21961",
"13589383451",
"0,0;0.59675,0.2125;0.83146,0.50625;1,1",
"76597795513833",
"0,0.6549,0.23529,1;1,0.6549,0.23529,1",
"0,0;0.1,0.10747,0.10747;0.2,0.21176,0.21176;0.3,0.31767,0.3;0.4,0.42811,0.3;0.5,0.54559,0.3;0.6,0.6729,0.3;0.7,0.8137,0.3;0.8,0.97353,0.3;0.9,1.162,0.3;1,1.4,0.3;1,1.4,0.3",
"0,1;0.20974,0;0.90012,0.20625;1,1",
"0,0;0.501,1.64,0.3;1,0",
"0,0;0.1,0.25332,0.25332;0.2,0.49914,0.3;0.3,0.74879,0.3;0.4,1.0091,0.3;0.5,1.286,0.3;0.6,1.5861,0.3;0.7,1.918,0.3;0.8,2.2947,0.3;0.9,2.739,0.3;1,3.3,0.3;1,3.3,0.3",
"18227093452",
"0,0.98039,0.45882,1;1,0.98039,0.45882,1",
"0,1,0.46667,0.97255;1,1,0.46667,0.97255",
"0,1.2,0.2;1,1.2,0.2",
"0,1;0.38327,0;1,1",
"100",
"0,0.27059,0.11373,0.36863;1,0.27059,0.11373,0.36863",
"0,0;0.1,0.30882,0.30882;0.2,0.60612,0.5;0.3,0.90694,0.5;0.4,1.2202,0.5;0.5,1.5536,0.5;0.6,1.9153,0.5;0.7,2.3164,0.5;0.8,2.7731,0.5;0.9,3.3138,0.5;1,4,0.5;1,4,0.5",
"0,1;0.37453,0.51875;0.82272,0.70625;1,1",
"11348942555",
"0,0.74118,0.32157,1;1,0.74118,0.32157,1",
"0,1;0.49688,0;0.81648,0.5125;1,1",
"95450128594618",
"0,0;0.1,0.46323,0.46323;0.2,0.90919,0.5;0.3,1.3604,0.5;0.4,1.8303,0.5;0.5,2.3304,0.5;0.6,2.873,0.5;0.7,3.4746,0.5;0.8,4.1596,0.5;0.9,4.9708,0.5;1,6,0.5;1,6,0.5",
"0,1;0.22846,0;0.84145,0.325;1,1",
"0,0.8,0.2;1,0.8,0.2",
"0,0.74902,0.31373,1;1,0.74902,0.31373,1",
"0,0.56078,0.20392,1;1,0.56078,0.20392,1",
"0,0;0.1,0.77205;0.2,1.5153;0.3,2.2674;0.4,3.0505;0.5,3.8839;0.6,4.7884;0.7,5.791;0.8,6.9327;0.9,8.2846;1,10;1,10",
"0,1;0.49563,0;0.86642,0.39375;1,1",
"0,0.61176,0.27059,1;1,0.61176,0.27059,1",
"8172249266",
"0,0.68627,0.24314,1;1,0.68627,0.24314,1",
"0,0;0.1,1.5441,1.5441;0.2,3.0306,3.0306;0.3,4.5347,4;0.4,6.1011,4;0.5,7.7679,4;0.6,9.5767,4;0.7,11.582,4;0.8,13.865,4;0.9,16.569,4;1,20,4;1,20,4",
"10198434999",
"0,0;0.1,0.77205,0.77205;0.2,1.5153,1;0.3,2.2674,1;0.4,3.0505,1;0.5,3.8839,1;0.6,4.7884,1;0.7,5.791,1;0.8,6.9327,1;0.9,8.2846,1;1,10,1;1,10,1",
"0,0;0.1,1.0809,1;0.2,2.1214,1;0.3,3.1743,1;0.4,4.2708,1;0.5,5.4375,1;0.6,6.7037,1;0.7,8.1074,1;0.8,9.7058,1;0.9,11.598,1;1,14,1;1,14,1",
"0,0;0.1,1.0037,1.0037;0.2,1.9699,1.9699;0.3,2.9476,2;0.4,3.9657,2;0.5,5.0491,2;0.6,6.2249,2;0.7,7.5283,2;0.8,9.0126,2;0.9,10.77,2;1,13,2;1,13,2",
"0,0;0.1,1.3125,1.3125;0.2,2.576,2;0.3,3.8545,2;0.4,5.1859,2;0.5,6.6027,2;0.6,8.1402,2;0.7,9.8448,2;0.8,11.786,2;0.9,14.084,2;1,17,2;1,17,2",
"0,0.67843,0.3098,1;1,0.67843,0.3098,1",
"14050986957",
"0,1;0.21099,0;0.85393,0.5375;1,1",
"2.1",
"0,0.88235,0.40392,1;1,0.88235,0.40392,1",
"0.2,0.25",
"0,0.42353,0.6549,1;1,0.42353,0.6549,1",
"0,0;0.1,0.23029,0.23029;0.2,0.45376,0.3;0.3,0.68072,0.3;0.4,0.91737,0.3;0.5,1.1691,0.3;0.6,1.4419,0.3;0.7,1.7437,0.3;0.8,2.0861,0.3;0.9,2.49,0.3;1,3,0.3;1,3,0.3",
"0,1;0.13858,0;0.75655,0.33125;1,1",
"14953431234",
"0,0.87843,0.44706,1;1,0.87843,0.44706,1",
"126178873329014",
"0,0.36471,0.56471,1;1,0.36471,0.56471,1",
"0,0.45,0.1;1,0.45,0.1",
"0,1;0.16479,0;0.77653,0.2;1,1",
"0,0.83922,0.46667,1;1,0.83922,0.46667,1",
"0,0.40392,0.79216,1;1,0.40392,0.79216,1",
"0,4.5,0.5;1,4.5,0.5",
"2.4,3",
"0,1;0.24969,0.45625;0.73533,0.75625;1,1",
"0,1;0.2372,0.59375;0.73533,0.75625;1,1",
"0,0.81176,0.43922,1;1,0.81176,0.43922,1",
"0,0.58039,0.23529,1;1,0.58039,0.23529,1",
"0,0.87059,0.48235,1;1,0.87059,0.48235,1",
"0,0;0.1,1.0803,0.6;0.2,1.6739,0.6;0.3,2.0781,0.6;0.4,2.3716,0.6;0.5,2.5894,0.6;0.6,2.7505,0.6;0.7,2.8662,0.6;0.8,2.9437,0.6;0.9,2.9874,0.6;1,3,0.6;1,3,0.6",
"0,1;0.20698,0;0.81047,0.3;1,1",
"88465303352145",
"0,0.79608,0.46667,1;1,0.79608,0.46667,1",
"0,1;0.11845,0.45;0.73815,0.50625;1,1",
"6091329339",
"0,0.10196,1,0;1,0.10196,1,0",
"0,0,0,1;1,0,0,1",
"0,0;0.501,0.546,0.1;1,0",
"0,0;0.50125,0.3;1,0",
"0,0,1,0;1,0,1,0",
"0,0,0.4;1,0,0.2",
"0,1;0.50312,0.8125;1,1",
"-3.8",
"0,0.14902,0,1;1,0.14902,0,1",
"0,5.5,0.5;1,5.5,0.5",
"0,1;0.49938,0.40625;1,1",
"81681173926841",
"0,0,0.050981,1;1,0,0.050981,1",
"0,0.61961,0.23922,1;1,0.61961,0.23922,1",
"0,1;0.26309,0.86875;0.81671,0.91875;1,1",
"0,0.6902,0.33333,1;1,0.6902,0.33333,1",
"0,0.76078,0.27843,1;1,0.76078,0.27843,1",
"30,50",
"0,1;0.26559,0;0.84788,0.3875;1,1",
"3060593135",
"0,0.63529,0.19216,1;1,0.63529,0.19216,1",
"0,0.79216,0.27059,1;1,0.79216,0.27059,1",
"-70,70",
"0,0;0.1,3.3545,0.7;0.2,4.5409,0.7;0.3,5.3062,0.7;0.4,5.8497,0.7;0.5,6.2486,0.7;0.6,6.542,0.7;0.7,6.7527,0.7;0.8,6.8945,0.7;0.9,6.9757,0.7;1,7,0.7;1,7,0.7",
"0,1;0.20698,0.5625;0.80424,0.7625;1,1",
"17721975843",
"0,7.7586;1,7.7586",
"0.00077586,0.00077586",
"0,6.2069;1,6.2069",
"0,0;0.1,2.6027,0.5431;0.2,3.5231,0.5431;0.3,4.1169,0.5431;0.4,4.5386,0.5431;0.5,4.848,0.5431;0.6,5.0757,0.5431;0.7,5.2391,0.5431;0.8,5.3492,0.5431;0.9,5.4122,0.5431;1,5.431,0.5431;1,5.431,0.5431",
"0,0;0.1,1.9294,0.38793;0.2,3.1775,0.38793;0.3,4.073,0.38793;0.4,4.741,0.38793;0.5,5.2446,0.38793;0.6,5.6207,0.38793;0.7,5.8925,0.38793;0.8,6.0751,0.38793;0.9,6.1778,0.38793;1,6.2069,0.38793;1,6.2069,0.38793",
"1.5517,2.3276",
"0,0;0.1,2.9745,0.5431;0.2,4.0264,0.5431;0.3,4.705,0.5431;0.4,5.1869,0.5431;0.5,5.5406,0.5431;0.6,5.8008,0.5431;0.7,5.9876,0.5431;0.8,6.1133,0.5431;0.9,6.1853,0.5431;1,6.2069,0.5431;1,6.2069,0.5431",
"0.038793,0.038793",
"0,0.77586,0",
"0,0;0.1,1.4167,0.77586;0.2,2.5791,0.77586;0.3,3.5325,0.77586;0.4,4.3089,0.77586;0.5,4.9317,0.77586;0.6,5.4182,0.77586;0.7,5.7811,0.77586;0.8,6.0295,0.77586;0.9,6.1692,0.77586;1,6.2069,0.77586;1,6.2069,0.77586",
"0.77586,0.77586",
"0,0.15517,0",
"0.31034,0.31034",
"0,0.63011,0",
"0,0;0.1,1.1505,0.63011;0.2,2.0946,0.63011;0.3,2.8689,0.63011;0.4,3.4995,0.63011;0.5,4.0053,0.63011;0.6,4.4004,0.63011;0.7,4.6951,0.63011;0.8,4.8968,0.63011;0.9,5.0103,0.63011;1,5.0409,0.63011;1,5.0409,0.63011",
"0.63011,0.63011",
"0,0;0.1,1.5669,0.31506;0.2,2.5806,0.31506;0.3,3.3079,0.31506;0.4,3.8504,0.31506;0.5,4.2594,0.31506;0.6,4.5648,0.31506;0.7,4.7856,0.31506;0.8,4.9339,0.31506;0.9,5.0173,0.31506;1,5.0409,0.31506;1,5.0409,0.31506",
"1.2602,1.8903",
"0,0.12602,0",
"0.25205,0.25205",
"0,0;0.1,2.4157,0.44108;0.2,3.27,0.44108;0.3,3.8212,0.44108;0.4,4.2126,0.44108;0.5,4.4998,0.44108;0.6,4.7111,0.44108;0.7,4.8628,0.44108;0.8,4.9649,0.44108;0.9,5.0234,0.44108;1,5.0409,0.44108;1,5.0409,0.44108",
"0.031506,0.031506",
"0,5.0409;1,5.0409",
"0.00063011,0.00063011",
"0,6.3011;1,6.3011",
"0,0;0.1,2.1137,0.44108;0.2,2.8613,0.44108;0.3,3.3435,0.44108;0.4,3.686,0.44108;0.5,3.9373,0.44108;0.6,4.1222,0.44108;0.7,4.255,0.44108;0.8,4.3443,0.44108;0.9,4.3955,0.44108;1,4.4108,0.44108;1,4.4108,0.44108",
"0,0.43529,0.72549,1;1,0.43529,0.72549,1",
"0,0.43137,0.63137,1;1,0.43137,0.63137,1",
"0,0.9,0.3;0.1,0.9,0.3;0.2,0.9,0.3;0.3,0.9,0.3;0.4,0.9,0.3;0.5,0.9,0.3;0.6,0.9,0.3;0.7,0.9,0.3;0.8,0.9,0.3;0.9,0.9,0.3;1,0.9,0.3;1,0.9,0.3",
"0,1;0.11985,0;0.84769,0.1625;1,1",
"137036836673071",
"0,0;0.1,0.23161,0.23161;0.2,0.45459,0.3;0.3,0.68021,0.3;0.4,0.91516,0.3;0.5,1.1652,0.3;0.6,1.4365,0.3;0.7,1.7373,0.3;0.8,2.0798,0.3;0.9,2.4854,0.3;1,3,0.3;1,3,0.3",
"0,0.4902,0.62745,1;1,0.4902,0.62745,1",
"0,1;0.23221,0;0.74532,0.24375;1,1",
"13370267318",
"0,0.44706,0.59608,1;1,0.44706,0.59608,1",
"0,0;0.1,0.19301,0.19301;0.2,0.37883,0.3;0.3,0.56684,0.3;0.4,0.76264,0.3;0.5,0.97098,0.3;0.6,1.1971,0.3;0.7,1.4478,0.3;0.8,1.7332,0.3;0.9,2.0712,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.46816,0;0.85643,0.2875;1,1",
"0,0;0.1,0.15441,0.15441;0.2,0.30306,0.3;0.3,0.45347,0.3;0.4,0.61011,0.3;0.5,0.77679,0.3;0.6,0.95767,0.3;0.7,1.1582,0.3;0.8,1.3865,0.3;0.9,1.6569,0.3;1,2,0.3;1,2,0.3",
"0,0.49412,0.6549,1;1,0.49412,0.6549,1",
"70464019063758",
"0,0.45098,0.78824,1;1,0.45098,0.78824,1",
"0,0;0.147,0.5,0.1;1,0",
"0,0;0.25187,0.9;0.79177,0.6;1,0",
"0,0.47059,0.59608,1;1,0.47059,0.59608,1",
"0,1;0.41948,0.75;0.8427,0.875;1,1",
"0,0.41176,0.64706,1;1,0.41176,0.64706,1",
"0,1;0.40574,0.00625;0.79401,0.2375;1,1",
"120115598683637",
"0,0.48627,0.86275,1;1,0.48627,0.86275,1",
"0,0;0.1,0.20939,0.2;0.2,0.4069,0.2;0.3,0.59119,0.2;0.4,0.76062,0.2;0.5,0.91311,0.2;0.6,1.046,0.2;0.7,1.156,0.2;0.8,1.2383,0.2;0.9,1.2874,0.2;1,1.3,0.2;1,1.3,0.2",
"0,0.4,0.94902,1;1,0.4,0.94902,1",
"0,0;0.50138,1.2022;1,0",
"0,0.46667,0.92941,1;1,0.46667,0.92941,1",
"0,0;0.1,0.23161,0.2;0.2,0.45459,0.2;0.3,0.68021,0.2;0.4,0.91516,0.2;0.5,1.1652,0.2;0.6,1.4365,0.2;0.7,1.7373,0.2;0.8,2.0798,0.2;0.9,2.4854,0.2;1,3,0.2;1,3,0.2",
"0,0.43922,0.7098,1;1,0.43922,0.7098,1",
"0,0;0.1,0.19301,0.19301;0.2,0.37883,0.2;0.3,0.56684,0.2;0.4,0.76264,0.2;0.5,0.97098,0.2;0.6,1.1971,0.2;0.7,1.4478,0.2;0.8,1.7332,0.2;0.9,2.0712,0.2;1,2.5,0.2;1,2.5,0.2",
"0,1;0.49313,0;0.8015,0.325;1,1",
"0,0.41176,0.82353,1;1,0.41176,0.82353,1",
"0,0;0.1,0.099504;0.2,0.38665;0.3,0.83337;0.4,1.3963;0.5,2.0191;0.6,2.6384;0.7,3.192;0.8,3.627;0.9,3.9044;1,4;1,4",
"0,-0.1;1,-0.1",
"0,1;0.18352,0;0.82147,0.29375;1,1",
"95497148847063",
"0,0.43137,0.75294,1;1,0.43137,0.75294,1",
"12363860111",
"0,0.49375;0.29588,0.075;0.86392,0.19375;1,1",
"0,0.45098,0.83529,1;1,0.45098,0.83529,1",
"0,0;0.1,0.11807,0.11807;0.2,0.23166,0.2;0.3,0.34649,0.2;0.4,0.46585,0.2;0.5,0.59248,0.2;0.6,0.72932,0.2;0.7,0.88019,0.2;0.8,1.0507,0.2;0.9,1.2506,0.2;1,1.5,0.2;1,1.5,0.2",
"0,1;0.25843,0;0.79276,0.2625;1,1",
"16509144751",
"0,1,0.2;0.1,1,0.2;0.2,1,0.2;0.3,1,0.2;0.4,1,0.2;0.5,1,0.2;0.6,1,0.2;0.7,1,0.2;0.8,1,0.2;0.9,1,0.2;1,1,0.2",
"12800314817",
"0,0.41961,0.84706,1;1,0.41961,0.84706,1",
"0,0;0.1,0.27551,0.2;0.2,0.54053,0.2;0.3,0.80847,0.2;0.4,1.087,0.2;0.5,1.3824,0.2;0.6,1.7017,0.2;0.7,2.0538,0.2;0.8,2.4517,0.2;0.9,2.9181,0.2;1,3.5,0.2;1,3.5,0.2",
"0,1;0.25718,0.025;0.7191,0.34375;1,1",
"0,0;0.147,0.6,0.1;1,0",
"10,20",
"0,0.47451,0.88627,1;1,0.47451,0.88627,1",
"0,0;0.1,1.4169,1;0.2,2.7799,1;0.3,4.1579,1;0.4,5.5902,1;0.5,7.1097,1;0.6,8.7519,1;0.7,10.562,1;0.8,12.609,1;0.9,15.007,1;1,18,1;1,18,1",
"0,1;0.26592,0;0.81898,0.36875;1,1",
"0,0;0.1,1.5743,1;0.2,3.0887,1;0.3,4.6198,1;0.4,6.2113,1;0.5,7.8997,1;0.6,9.7243,1;0.7,11.736,1;0.8,14.01,1;0.9,16.675,1;1,20,1;1,20,1",
"0,1;0.29463,0.5625;0.78402,0.775;1,1",
"14197920028",
"0,0;0.1,1.1807,1;0.2,2.3166,1;0.3,3.4649,1;0.4,4.6585,1;0.5,5.9248,1;0.6,7.2932,1;0.7,8.8019,1;0.8,10.507,1;0.9,12.506,1;1,15,1;1,15,1",
"0,0;0.1,0.55101,0.5;0.2,1.0811,0.5;0.3,1.6169,0.5;0.4,2.174,0.5;0.5,2.7649,0.5;0.6,3.4035,0.5;0.7,4.1076,0.5;0.8,4.9035,0.5;0.9,5.8362,0.5;1,7,0.5;1,7,0.5",
"0,0.41961,0.99216,1;1,0.41961,0.99216,1",
"0,0;0.5,1.8,0.2;1,0",
"0,1;0.18976,0.1375;0.49189,0;0.77278,0.1625;1,1",
"0,0;0.5,1.3,0.2;1,0",
"0,0;0.5,0.6,0.2;1,0",
"0,0.41961,0.89412,1;1,0.41961,0.89412,1",
"0,0.5;0.75531,0.49375;1,1",
"0,0.47329,0.86632,0.76461;1,0.47329,0.86632,0.76461",
"0,1;0.50062,0.45;1,1",
"72038104187832",
"77392658143886",
"0,0.52285,0.86631,0.81417;1,0.52285,0.86631,0.81417",
"-50,-50",
"0,1;0.50062,0.51875;1,1",
"4.1",
"136674083788994",
"0,0;0.1,0.2679,0.2679;0.2,1.1101,1;0.3,2.544,1;0.4,4.485,1;0.5,6.7044,1;0.6,8.8732,1;0.7,10.695,1;0.8,12.004,1;0.9,12.761,1;1,13,1;1,13,1",
"13739512481",
"12362776008",
"0,0;0.1,0.45336,0.45336;0.2,1.8786,1.8786;0.3,4.3052,2;0.4,7.5901,2;0.5,11.346,2;0.6,15.016,2;0.7,18.099,2;0.8,20.314,2;0.9,21.595,2;1,22,2;1,22,2",
"110469202363763",
"0,1;0.50312,0.85;1,1",
"4.3",
"12363692255",
"0,9;1,9",
"12402870681",
"0,1;0.49813,0.74375;1,1",
"4.2",
"13280232109",
"0,0.13333,0.69804,1;1,0.13333,0.69804,1",
"0,0;0.1,0.049031,0.049031;0.2,0.19138,0.19138;0.3,0.41417,0.41417;0.4,0.69623,0.5;0.5,1.0091,0.5;0.6,1.3202,0.5;0.7,1.5978,0.5;0.8,1.815,0.5;0.9,1.9528,0.5;1,2,0.5;1,2,0.5",
"10198439352",
"0,0;0.1,2.7718,1;0.2,4.1134,1;0.3,5.0033,1;0.4,5.6422,1;0.5,6.1135,1;0.6,6.4609,1;0.7,6.7101,1;0.8,6.8774,1;0.9,6.9723,1;1,7,1;1,7,1",
"0,1;0.33416,0.89375;0.75935,1;1,1",
"0,0.16078,0.66275,1;1,0.16078,0.66275,1",
"0,0;0.1,1.9799,1;0.2,2.9381,1;0.3,3.5738,1;0.4,4.0301,1;0.5,4.3668,1;0.6,4.6149,1;0.7,4.793,1;0.8,4.9124,1;0.9,4.9802,1;1,5,1;1,5,1",
"0,0.18824,0.6902,1;1,0.18824,0.6902,1",
"-360,60",
"0,0;0.1,3.0673,1;0.2,4.621,1;0.3,5.6597,1;0.4,6.4079,1;0.5,6.9607,1;0.6,7.3684,1;0.7,7.6609,1;0.8,7.857,1;0.9,7.9679,1;1,8,1;1,8,1",
"0,1;0.24813,0.1;0.81297,0.20625;1,1",
"0,0.4549,1,0.95294;1,0.4549,1,0.95294",
"0,4.5;0.32668,4.875;0.7606,4;1,4.5",
"0,1;0.17207,0;0.80424,0.2375;1,1",
"0,0.36863,1,1;1,0.36863,1,1",
"0,0;0.1,0.51502,0.2;0.2,0.81465,0.2;0.3,1.0218,0.2;0.4,1.1734,0.2;0.5,1.2864,0.2;0.6,1.3702,0.2;0.7,1.4304,0.2;0.8,1.4708,0.2;0.9,1.4935,0.2;1,1.5,0.2;1,1.5,0.2",
"0,1;0.16334,0;0.78304,0.33125;1,1",
"0,0.29804,1,0.94118;1,0.29804,1,0.94118",
"0.25,0.33",
"0,0;0.1,1.2017,0.5;0.2,1.9009,0.5;0.3,2.3843,0.5;0.4,2.738,0.5;0.5,3.0016,0.5;0.6,3.197,0.5;0.7,3.3376,0.5;0.8,3.4318,0.5;0.9,3.4849,0.5;1,3.5,0.5;1,3.5,0.5",
"0,0.32549,0.78824,1;1,0.32549,0.78824,1",
"0,0;0.15711,0.125;0.26683,2.4375,0.5;1,0",
"0.5,0.7",
"0,1;0.09601,0.71875;0.8616,0.79375;1,1",
"0,0.99216,1,0.47059;1,0.99216,1,0.47059",
"0,0;0.1,0.5147,0.5147;0.2,1.0102,0.66667;0.3,1.5116,0.66667;0.4,2.0337,0.66667;0.5,2.5893,0.66667;0.6,3.1922,0.66667;0.7,3.8607,0.66667;0.8,4.6218,0.66667;0.9,5.5231,0.66667;1,6.6667,0.66667;1,6.6667,0.66667",
"0,1,0.96471,0.44706;1,1,0.96471,0.44706",
"0,0;0.1,0.20588;0.2,0.40408;0.3,0.60463;0.4,0.81348;0.5,1.0357;0.6,1.2769;0.7,1.5443;0.8,1.8487;0.9,2.2092;1,2.6667;1,2.6667",
"12402882116",
"0,0.52941,0.85882,1;1,0.52941,0.85882,1",
"0,3,0.5;1,3,0.5",
"0,0.50588,1,0.96863;1,0.50588,1,0.96863",
"0,0;0.1,3.4508,0.9;0.2,5.1986,0.9;0.3,6.3671,0.9;0.4,7.2089,0.9;0.5,7.8308,0.9;0.6,8.2894,0.9;0.7,8.6185,0.9;0.8,8.8391,0.9;0.9,8.9639,0.9;1,9,0.9;1,9,0.9",
"0,1.5,0.2;0.1,1.5,0.2;0.2,1.5,0.2;0.3,1.5,0.2;0.4,1.5,0.2;0.5,1.5,0.2;0.6,1.5,0.2;0.7,1.5,0.2;0.8,1.5,0.2;0.9,1.5,0.2;1,1.5,0.2;1,1.5,0.2",
"20,40",
"14590086212",
"0,1.3,0",
"2.5,4",
"0,1,0.96471,0.47451;1,1,0.96471,0.47451",
"0,0;0.50998,10;1,0",
"0,1;0.15711,0;0.78554,0.0875;1,1",
"82921243876307",
"0,0;0.1,0.53818,0.3;0.2,0.9337,0.3;0.3,1.2353,0.3;0.4,1.4686,0.3;0.5,1.6486,0.3;0.6,1.7851,0.3;0.7,1.8847,0.3;0.8,1.9519,0.3;0.9,1.9896,0.3;1,2,0.3;1,2,0.3",
"0,3.6,0.4;1,3.6,0.4",
"0,1,1,0.45098;1,1,1,0.45098",
"18925205019",
"0,1;0.17955,0.5125;0.59601,0.5;1,1",
"16",
"0,1,0.96863,0.4;1,1,0.96863,0.4",
"0,1,0.96471,0.4902;1,1,0.96471,0.4902",
"0,0.3098,0.05098,0.30588;1,0.3098,0.05098,0.30588",
"4,4.5",
"0,0;0.1,0.23615,0.23615;0.2,0.46331,0.3;0.3,0.69298,0.3;0.4,0.9317,0.3;0.5,1.185,0.3;0.6,1.4586,0.3;0.7,1.7604,0.3;0.8,2.1015,0.3;0.9,2.5012,0.3;1,3,0.3;1,3,0.3",
"0,1;0.32459,0;0.88639,0.2625;1,1",
"-0.7",
"0,1,0.16471,1;1,1,0.16471,1",
"0,0;0.1,0.30706,0.3;0.2,0.60502,0.3;0.3,0.90762,0.3;0.4,1.2232,0.3;0.5,1.5588,0.3;0.6,1.9226,0.3;0.7,2.3249,0.3;0.8,2.7815,0.3;0.9,3.32,0.3;1,4,0.3;1,4,0.3",
"0,1;0.33208,0.16875;0.83645,0.79375;1,1",
"0,0;0.1,0.2204,0.2204;0.2,0.43242,0.3;0.3,0.64678,0.3;0.4,0.86958,0.3;0.5,1.106,0.3;0.6,1.3614,0.3;0.7,1.643,0.3;0.8,1.9614,0.3;0.9,2.3345,0.3;1,2.8,0.3;1,2.8,0.3",
"0,1;0.34207,0.6875;0.83645,0.79375;1,1",
"-0.35",
"11845281419",
"0,1,0.30588,1;1,1,0.30588,1",
"0,1.5;0.796,1.5;1,2.2404",
"0,1;0.3196,0.375;0.86142,0.2125;1,1",
"-0.47",
"12363987772",
"0,0;0.1,0.24565,0.24565;0.2,0.48401,0.3;0.3,0.7261,0.3;0.4,0.97853,0.3;0.5,1.2471,0.3;0.6,1.5381,0.3;0.7,1.8599,0.3;0.8,2.2252,0.3;0.9,2.656,0.3;1,3.2,0.3;1,3.2,0.3",
"0,1;0.33833,0.49375;0.86891,0.6875;1,1",
"-0.45",
"0,1,0.38039,1;1,1,0.38039,1",
"0,0;0.1,0.19679,0.19679;0.2,0.38609,0.3;0.3,0.57748,0.3;0.4,0.77641,0.3;0.5,0.98746,0.3;0.6,1.2155,0.3;0.7,1.467,0.3;0.8,1.7512,0.3;0.9,2.0844,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.33583,0;0.86642,0.71875;1,1",
"13795445083",
"0,0.25098,0.32549,1;1,0.25098,0.32549,1",
"0,0;0.1,2.8765,0.8;0.2,4.6864,0.8;0.3,5.9711,0.8;0.4,6.9236,0.8;0.5,7.639,0.8;0.6,8.1719,0.8;0.7,8.5563,0.8;0.8,8.8141,0.8;0.9,8.959,0.8;1,9,0.8;1,9,0.8",
"0,1;0.18579,0;0.7818,0.23125;1,1",
"0,1;0.16833,0;0.76683,0.375;1,1",
"0,0.21569,0.26667,1;1,0.21569,0.26667,1",
"0,0;0.1,3.1961;0.2,5.2071;0.3,6.6345;0.4,7.6929;0.5,8.4878;0.6,9.0799;0.7,9.5069;0.8,9.7934;0.9,9.9545;1,10;1,10",
"0,1;0.37905,0.31875;0.78928,0.25;1,1",
"0,0.2,0.3451,1;1,0.2,0.3451,1",
"0,1;0.11721,0;0.85287,0.18125;1,1",
"13580365782",
"0,0.96863,1,0.37647;1,0.96863,1,0.37647",
"88405378022930",
"0,1,0.95686,0.38039;1,1,0.95686,0.38039",
"0,0.7,0.2;1,0.7,0.2",
"15398180787",
"0,1,0.95686,0.32941;1,1,0.95686,0.32941",
"0,0;0.503,1.15,0.2;1,0",
"0,0.98824,1,0.32549;1,0.98824,1,0.32549",
"0,1,1,0.2;1,1,1,0.2",
"0,0;0.5,1.91,0.3;1,0",
"0,1;0.27591,0;0.77528,0.29375;1,1",
"0,1;0.28839,0;1,1",
"0,1,0.92157,0.32549;1,1,0.92157,0.32549",
"15056677063",
"2.6",
"0,0.98824,1,0.23529;1,0.98824,1,0.23529",
"0,1;0.31835,0.14375;0.80649,0.325;1,1",
"0,1,1,0.36471;1,1,1,0.36471",
"0,1,1,0.38824;1,1,1,0.38824",
"0,1,1,0.38431;1,1,1,0.38431",
"0,0;0.78402,0.09375;1,1",
"0,1,1,0.49412;1,1,1,0.49412",
"0,0;0.1,3.6871,0.6;0.2,5.6538,0.6;0.3,6.983,0.6;0.4,7.9453,0.6;0.5,8.658,0.6;0.6,9.1844,0.6;0.7,9.5624,0.6;0.8,9.8157,0.6;0.9,9.9588,0.6;1,10,0.6;1,10,0.6",
"0,1;0.16584,0;0.88778,0.2875;1,1",
"112418500538896",
"1.6,2",
"0,0;0.1,3.7749,0.9;0.2,5.7274,0.9;0.3,7.0383,0.9;0.4,7.9843,0.9;0.5,8.6839,0.9;0.6,9.2002,0.9;0.7,9.5707,0.9;0.8,9.819,0.9;0.9,9.9594,0.9;1,10,0.9;1,10,0.9",
"0,0;0.1,3.961,0.6;0.2,6.1378,0.6;0.3,7.6196,0.6;0.4,8.6959,0.6;0.5,9.4945,0.6;0.6,10.085,0.6;0.7,10.509,0.6;0.8,10.793,0.6;0.9,10.954,0.6;1,11,0.6;1,11,0.6",
"0,1;0.18204,0;0.84165,0.34375;1,1",
"0,0;0.1,3.2216,0.8;0.2,5.232,0.8;0.3,6.6546,0.8;0.4,7.7077,0.8;0.5,8.4979,0.8;0.6,9.0862,0.8;0.7,9.5103,0.8;0.8,9.7948,0.8;0.9,9.9547,0.8;1,10,0.8;1,10,0.8",
"0,1;0.23441,0.34375;0.84414,0.6375;1,1",
"0,1.6875;0.25561,-0.825;0.73815,0.6375;1,0.2625",
"0,0;0.1,2.1605,0.6;0.2,3.3479,0.6;0.3,4.1562,0.6;0.4,4.7432,0.6;0.5,5.1788,0.6;0.6,5.5009,0.6;0.7,5.7323,0.6;0.8,5.8874,0.6;0.9,5.9749,0.6;1,6,0.6;1,6,0.6",
"0,1,0.92157,0.039216;1,1,0.92157,0.039216",
"0,14;0.1,14;0.2,14;0.3,14;0.4,14;0.5,14;0.6,14;0.7,14;0.8,14;0.9,14;1,14;1,14",
"0,1;0.30175,0.91875;0.84165,0.9375;1,1",
"0,0;0.1,3.2408,0.6;0.2,5.0218,0.6;0.3,6.2342,0.6;0.4,7.1148,0.6;0.5,7.7682,0.6;0.6,8.2514,0.6;0.7,8.5985,0.6;0.8,8.831,0.6;0.9,8.9623,0.6;1,9,0.6;1,9,0.6",
"0,0;0.1,4.3211,0.6;0.2,6.6957,0.6;0.3,8.3123,0.6;0.4,9.4864,0.6;0.5,10.358,0.6;0.6,11.002,0.6;0.7,11.465,0.6;0.8,11.775,0.6;0.9,11.95,0.6;1,12,0.6;1,12,0.6",
"14366190868",
"0,0.99216,1,0.47451;1,0.99216,1,0.47451",
"0,2;0.79052,2;1,4.5",
"0,1;0.24564,0.65;0.79177,0.65;1,1",
"116271174341188",
"0,0.97255,1,0.46667;1,0.97255,1,0.46667",
"0,0.6,0.15;1,0.6,0.15",
"0,0;0.15087,1.4625;1,-0.525",
"0,1;0.16209,0;0.79676,0.25;1,1",
"12363817944",
"0,0;0.1,1.8085,0.36362;0.2,2.9784,0.36362;0.3,3.8178,0.36362;0.4,4.4439,0.36362;0.5,4.9159,0.36362;0.6,5.2685,0.36362;0.7,5.5233,0.36362;0.8,5.6944,0.36362;0.9,5.7907,0.36362;1,5.818,0.36362;1,5.818,0.36362",
"2.1817,2.909",
"0,1.0909,0",
"0,0;0.1,1.3279,0.72724;0.2,2.4175,0.72724;0.3,3.3111,0.72724;0.4,4.0389,0.72724;0.5,4.6227,0.72724;0.6,5.0787,0.72724;0.7,5.4188,0.72724;0.8,5.6516,0.72724;0.9,5.7826,0.72724;1,5.818,0.72724;1,5.818,0.72724",
"1.0909,1.0909",
"1.4545,2.1817",
"0,0;0.1,2.8806,0.43635;0.2,4.4637,0.43635;0.3,5.5413,0.43635;0.4,6.324,0.43635;0.5,6.9048,0.43635;0.6,7.3343,0.43635;0.7,7.6428,0.43635;0.8,7.8495,0.43635;0.9,7.9662,0.43635;1,7.9997,0.43635;1,7.9997,0.43635",
"0.036362,0.036362",
"0,0;0.1,2.6814,0.43635;0.2,4.1117,0.43635;0.3,5.0784,0.43635;0.4,5.7781,0.43635;0.5,6.2965,0.43635;0.6,6.6793,0.43635;0.7,6.9542,0.43635;0.8,7.1384,0.43635;0.9,7.2425,0.43635;1,7.2724,0.43635;1,7.2724,0.43635",
"0,0;0.1,2.7453,0.65452;0.2,4.1652,0.65452;0.3,5.1185,0.65452;0.4,5.8065,0.65452;0.5,6.3153,0.65452;0.6,6.6908,0.65452;0.7,6.9603,0.65452;0.8,7.1408,0.65452;0.9,7.2429,0.65452;1,7.2724,0.65452;1,7.2724,0.65452",
"0,0.14545,0",
"0,0;0.1,2.3429,0.5818;0.2,3.8049,0.5818;0.3,4.8395,0.5818;0.4,5.6054,0.5818;0.5,6.1801,0.5818;0.6,6.6079,0.5818;0.7,6.9163,0.5818;0.8,7.1232,0.5818;0.9,7.2395,0.5818;1,7.2724,0.5818;1,7.2724,0.5818",
"0.2909,0.2909",
"0,0.43635,0.10909;1,0.43635,0.10909",
"21.817,29.09",
"0,10.181;0.1,10.181;0.2,10.181;0.3,10.181;0.4,10.181;0.5,10.181;0.6,10.181;0.7,10.181;0.8,10.181;0.9,10.181;1,10.181;1,10.181",
"0.00072724,0.00072724",
"0,0;0.1,3.1425,0.43635;0.2,4.8694,0.43635;0.3,6.0451,0.43635;0.4,6.8989,0.43635;0.5,7.5325,0.43635;0.6,8.001,0.43635;0.7,8.3376,0.43635;0.8,8.5631,0.43635;0.9,8.6904,0.43635;1,8.7269,0.43635;1,8.7269,0.43635",
"0,0;0.1,2.3569,0.43635;0.2,3.6521,0.43635;0.3,4.5338,0.43635;0.4,5.1742,0.43635;0.5,5.6494,0.43635;0.6,6.0008,0.43635;0.7,6.2532,0.43635;0.8,6.4223,0.43635;0.9,6.5178,0.43635;1,6.5452,0.43635;1,6.5452,0.43635",
"0,1.4545;0.79052,1.4545;1,3.2726",
"0,0;0.1,1.5712,0.43635;0.2,2.4347,0.43635;0.3,3.0225,0.43635;0.4,3.4495,0.43635;0.5,3.7663,0.43635;0.6,4.0005,0.43635;0.7,4.1688,0.43635;0.8,4.2815,0.43635;0.9,4.3452,0.43635;1,4.3635,0.43635;1,4.3635,0.43635",
"0,0;0.1,2.1647,0.5161;0.2,3.2843,0.5161;0.3,4.036,0.5161;0.4,4.5785,0.5161;0.5,4.9797,0.5161;0.6,5.2758,0.5161;0.7,5.4883,0.5161;0.8,5.6306,0.5161;0.9,5.7111,0.5161;1,5.7344,0.5161;1,5.7344,0.5161",
"0.028672,0.028672",
"0,0;0.1,2.1144,0.34406;0.2,3.2421,0.34406;0.3,4.0044,0.34406;0.4,4.5561,0.34406;0.5,4.9649,0.34406;0.6,5.2667,0.34406;0.7,5.4835,0.34406;0.8,5.6287,0.34406;0.9,5.7108,0.34406;1,5.7344,0.34406;1,5.7344,0.34406",
"0,0;0.1,2.2714,0.34406;0.2,3.5196,0.34406;0.3,4.3694,0.34406;0.4,4.9866,0.34406;0.5,5.4446,0.34406;0.6,5.7832,0.34406;0.7,6.0264,0.34406;0.8,6.1894,0.34406;0.9,6.2814,0.34406;1,6.3079,0.34406;1,6.3079,0.34406",
"0,0.86016,0",
"0,0;0.1,1.0471,0.57344;0.2,1.9062,0.57344;0.3,2.6109,0.57344;0.4,3.1847,0.57344;0.5,3.645,0.57344;0.6,4.0046,0.57344;0.7,4.2728,0.57344;0.8,4.4564,0.57344;0.9,4.5597,0.57344;1,4.5875,0.57344;1,4.5875,0.57344",
"0.86016,0.86016",
"0,0;0.1,1.426,0.28672;0.2,2.3485,0.28672;0.3,3.0104,0.28672;0.4,3.5041,0.28672;0.5,3.8763,0.28672;0.6,4.1543,0.28672;0.7,4.3552,0.28672;0.8,4.4901,0.28672;0.9,4.5661,0.28672;1,4.5875,0.28672;1,4.5875,0.28672",
"1.7203,2.2938",
"1.1469,1.7203",
"0,0.11469,0",
"0,0;0.1,1.8474,0.45875;0.2,3.0002,0.45875;0.3,3.816,0.45875;0.4,4.4199,0.45875;0.5,4.8731,0.45875;0.6,5.2104,0.45875;0.7,5.4536,0.45875;0.8,5.6167,0.45875;0.9,5.7085,0.45875;1,5.7344,0.45875;1,5.7344,0.45875",
"0.22938,0.22938",
"0,0;0.1,1.2389,0.34406;0.2,1.9198,0.34406;0.3,2.3833,0.34406;0.4,2.7199,0.34406;0.5,2.9698,0.34406;0.6,3.1545,0.34406;0.7,3.2871,0.34406;0.8,3.3761,0.34406;0.9,3.4262,0.34406;1,3.4406,0.34406;1,3.4406,0.34406",
"0,0;0.1,1.8584,0.34406;0.2,2.8797,0.34406;0.3,3.575,0.34406;0.4,4.0799,0.34406;0.5,4.4546,0.34406;0.6,4.7317,0.34406;0.7,4.9307,0.34406;0.8,5.0641,0.34406;0.9,5.1394,0.34406;1,5.161,0.34406;1,5.161,0.34406",
"0,8.0282;0.1,8.0282;0.2,8.0282;0.3,8.0282;0.4,8.0282;0.5,8.0282;0.6,8.0282;0.7,8.0282;0.8,8.0282;0.9,8.0282;1,8.0282;1,8.0282",
"0.00057344,0.00057344",
"0,0.34406,0.086016;1,0.34406,0.086016",
"17.203,22.938",
"0,1.1469;0.79052,1.1469;1,2.5805",
"0,0;0.1,2.4779,0.34406;0.2,3.8396,0.34406;0.3,4.7666,0.34406;0.4,5.4399,0.34406;0.5,5.9395,0.34406;0.6,6.3089,0.34406;0.7,6.5743,0.34406;0.8,6.7521,0.34406;0.9,6.8525,0.34406;1,6.8813,0.34406;1,6.8813,0.34406",
"0,1,0.96863,0.07451;1,1,0.96863,0.07451",
"0,0;0.1,0.15353,0.15353;0.2,0.30251,0.3;0.3,0.45381,0.3;0.4,0.61158,0.3;0.5,0.77941,0.3;0.6,0.96129,0.3;0.7,1.1624,0.3;0.8,1.3908,0.3;0.9,1.66,0.3;1,2,0.3;1,2,0.3",
"0,1;0.21848,0.0625;0.77528,0.275;1,1",
"0,0;0.5,2.4044;0.51515,0.60109;1,0",
"0,0;0.1,0.53735,0.53735;0.2,1.0588,1;0.3,1.5883,1;0.4,2.1405,1;0.5,2.7279,1;0.6,3.3645,1;0.7,4.0685,1;0.8,4.8676,1;0.9,5.8101,1;1,7,1;1,7,1",
"0,0.34118,1,0.36471;1,0.34118,1,0.36471",
"0,0;0.1,0.23615;0.2,0.46331;0.3,0.69298;0.4,0.9317;0.5,1.185;0.6,1.4586;0.7,1.7604;0.8,2.1015;0.9,2.5012;1,3;1,3",
"0,1;0.37828,0;0.76654,0.3375;1,1",
"1.4,1.6",
"0,0;0.1,0.27551,0.27551;0.2,0.54053,0.3;0.3,0.80847,0.3;0.4,1.087,0.3;0.5,1.3824,0.3;0.6,1.7017,0.3;0.7,2.0538,0.3;0.8,2.4517,0.3;0.9,2.9181,0.3;1,3.5,0.3;1,3.5,0.3",
"0,1;0.37828,0;0.65418,0.9;1,1",
"13131157579",
"0,0;0.1,0.20466,0.20466;0.2,0.40154,0.3;0.3,0.60058,0.3;0.4,0.80747,0.3;0.5,1.027,0.3;0.6,1.2642,0.3;0.7,1.5257,0.3;0.8,1.8213,0.3;0.9,2.1677,0.3;1,2.6,0.3;1,2.6,0.3",
"0,0;0.1,0.39358,0.3;0.2,0.77219,0.3;0.3,1.155,0.3;0.4,1.5528,0.3;0.5,1.9749,0.3;0.6,2.4311,0.3;0.7,2.934,0.3;0.8,3.5025,0.3;0.9,4.1687,0.3;1,5,0.3;1,5,0.3",
"0,0;0.47382,4.375;1,0",
"0,0.50588,0.78431,1;1,0.50588,0.78431,1",
"0,1;0.18579,0;0.74813,0.1875;1,1",
"15892769449",
"13780092154",
"0,0.48627,0.76078,1;1,0.48627,0.76078,1",
"128997815146079",
"0,1;0.15711,0.4625;0.6808,0.5;1,1",
"17",
"34",
"13673635164",
"26",
"14050984567",
"0,1,0.43922,0.039216;1,1,0.43922,0.039216",
"0,3.7,0.6;0.1,3.7,0.6;0.2,3.7,0.6;0.3,3.7,0.6;0.4,3.7,0.6;0.5,3.7,0.6;0.6,3.7,0.6;0.7,3.7,0.6;0.8,3.7,0.6;0.9,3.7,0.6;1,3.7,0.6;1,3.7,0.6",
"0,1;0.16833,0;0.84414,0.0875;1,1",
"71869624437521",
"0,0;0.1,1.5728,0.5;0.2,2.5787,0.5;0.3,3.2971,0.5;0.4,3.8315,0.5;0.5,4.2336,0.5;0.6,4.5336,0.5;0.7,4.7501,0.5;0.8,4.8953,0.5;0.9,4.977,0.5;1,5,0.5;1,5,0.5",
"15810777518",
"0,4,0.6;0.1,4,0.6;0.2,4,0.6;0.3,4,0.6;0.4,4,0.6;0.5,4,0.6;0.6,4,0.6;0.7,4,0.6;0.8,4,0.6;0.9,4,0.6;1,4,0.6;1,4,0.6",
"0,0;0.1,4.0894,1;0.2,6.7047,1;0.3,8.5724,1;0.4,9.9618,1;0.5,11.007,1;0.6,11.787,1;0.7,12.35,1;0.8,12.728,1;0.9,12.94,1;1,13,1;1,13,1",
"0,1,0.44314,0.047059;1,1,0.44314,0.047059",
"0,1;0.2581,0.78125;0.83666,0.90625;1,1",
"14049479051",
"0,0;0.1,5.4856,2;0.2,9.1049,2;0.3,11.723,2;0.4,13.683,2;0.5,15.165,2;0.6,16.274,2;0.7,17.075,2;0.8,17.613,2;0.9,17.915,2;1,18,2;1,18,2",
"0,1;0.16708,0;0.8803,0.18125;1,1",
"0,1,0.46667,0.027451;1,1,0.46667,0.027451",
"0,1.5,0.3;0.1,1.5,0.3;0.2,1.5,0.3;0.3,1.5,0.3;0.4,1.5,0.3;0.5,1.5,0.3;0.6,1.5,0.3;0.7,1.5,0.3;0.8,1.5,0.3;0.9,1.5,0.3;1,1.5,0.3;1,1.5,0.3",
"0,1;0.19701,0;0.74065,0.1625;1,1",
"0,1,0.4549,0.090196;1,1,0.4549,0.090196",
"0.8,1.2",
"0,1,0.36471,0.11373;1,1,0.36471,0.11373",
"0,1;0.14214,0;0.82544,0.2625;1,1",
"96772682616550",
"0,1,0.53725,0.16078;1,1,0.53725,0.16078",
"0,10,0.5;0.1,10,0.5;0.2,10,0.5;0.3,10,0.5;0.4,10,0.5;0.5,10,0.5;0.6,10,0.5;0.7,10,0.5;0.8,10,0.5;0.9,10,0.5;1,10,0.5;1,10,0.5",
"118502250537213",
"0,1,0.41961,0.031373;1,1,0.41961,0.031373",
"0,1;0.18329,0.65625;0.82918,0.80625;1,1",
"76204681346241",
"0,1,0.45882,0.098039;1,1,0.45882,0.098039",
"0,1;0.15586,0;0.83042,0.2375;1,1",
"0,0;0.1,1.8991,0.5;0.2,3.2036,0.5;0.3,4.1639,0.5;0.4,4.8902,0.5;0.5,5.4422,0.5;0.6,5.8562,0.5;0.7,6.1559,0.5;0.8,6.3569,0.5;0.9,6.469,0.5;1,6.5,0.5;1,6.5,0.5",
"0,1;0.15461,0;0.82045,0.2625;1,1",
"115503936258199",
"0,1,0.55686,0.1098;1,1,0.55686,0.1098",
"0,0;0.47756,10;1,0",
"0,10,2;0.1,10,2;0.2,10,2;0.3,10,2;0.4,10,2;0.5,10,2;0.6,10,2;0.7,10,2;0.8,10,2;0.9,10,2;1,10,2;1,10,2",
"16860424478",
"0,1,0.56863,0.19216;1,1,0.56863,0.19216",
"14633984190",
"0,1;0.15711,0.4625;0.40524,0.50625;1,1",
"55",
"10528782340",
"45",
"15937996601",
"0,0.32549,1,0.25098;1,0.32549,1,0.25098",
"0,0;0.1,1.5977,0.7;0.2,2.9086,0.7;0.3,3.9839,0.7;0.4,4.8595,0.7;0.5,5.5619,0.7;0.6,6.1105,0.7;0.7,6.5198,0.7;0.8,6.7999,0.7;0.9,6.9575,0.7;1,7,0.7;1,7,0.7",
"1,2.3",
"0,1;0.23067,0;0.82419,0.2875;1,1",
"134254043650523",
"0,0.5,0",
"0,0.27059,1,0.25882;1,0.27059,1,0.25882",
"0,0;0.1,0.68472,0.5;0.2,1.2466,0.5;0.3,1.7074,0.5;0.4,2.0826,0.5;0.5,2.3837,0.5;0.6,2.6188,0.5;0.7,2.7942,0.5;0.8,2.9142,0.5;0.9,2.9818,0.5;1,3,0.5;1,3,0.5",
"0,1;0.25312,0;0.80175,0.3875;1,1",
"6897736795",
"3.3",
"0,1;0.23317,0.9375;0.81172,0.95;1,1",
"0,0;0.1,1.301,0.5;0.2,2.3685,0.5;0.3,3.244,0.5;0.4,3.957,0.5;0.5,4.529,0.5;0.6,4.9757,0.5;0.7,5.309,0.5;0.8,5.5371,0.5;0.9,5.6654,0.5;1,5.7,0.5;1,5.7,0.5",
"0,0;0.1,1.0271,0.5;0.2,1.8698,0.5;0.3,2.5611,0.5;0.4,3.124,0.5;0.5,3.5755,0.5;0.6,3.9282,0.5;0.7,4.1913,0.5;0.8,4.3714,0.5;0.9,4.4727,0.5;1,4.5,0.5;1,4.5,0.5",
"1.5,2.3",
"0,0;0.1,0.38801,0.3;0.2,0.70638,0.3;0.3,0.96751,0.3;0.4,1.1802,0.3;0.5,1.3507,0.3;0.6,1.484,0.3;0.7,1.5834,0.3;0.8,1.6514,0.3;0.9,1.6897,0.3;1,1.7,0.3;1,1.7,0.3",
"0,0;0.1,0.91296,0.5;0.2,1.6621,0.5;0.3,2.2765,0.5;0.4,2.7769,0.5;0.5,3.1782,0.5;0.6,3.4917,0.5;0.7,3.7256,0.5;0.8,3.8857,0.5;0.9,3.9757,0.5;1,4,0.5;1,4,0.5",
"0.6,1.3",
"0.6,1",
"0,0.25,0",
"0,0.4,1,0.49804;1,0.4,1,0.49804",
"0,0.26667,1,0.22745;1,0.26667,1,0.22745",
"0,0;0.1,0.9664,0.5;0.2,1.878,0.5;0.3,2.7286,0.5;0.4,3.5105,0.5;0.5,4.2143,0.5;0.6,4.8278,0.5;0.7,5.3352,0.5;0.8,5.7155,0.5;0.9,5.9418,0.5;1,6,0.5;1,6,0.5",
"0,1;0.28714,0.2;0.8377,0.40625;1,1",
"0,0;0.1,0.80533,0.5;0.2,1.565,0.5;0.3,2.2738,0.5;0.4,2.9254,0.5;0.5,3.5119,0.5;0.6,4.0232,0.5;0.7,4.446,0.5;0.8,4.7629,0.5;0.9,4.9515,0.5;1,5,0.5;1,5,0.5",
"0,0.28627,1,0.28627;1,0.28627,1,0.28627",
"3,6",
"0,1;0.3171,0;0.80774,0.23125;1,1",
"1.5,2.25",
"0,-36,0",
"12,19",
"0,0;0.29067,0.12536;0.63336,0.34694;0.85962,0.6793;0.97523,0.88338;1,1",
"5561954395",
"http://www.roblox.com/asset/?id=6631155345",
"5234388158",
"0,0,0,0;0.1,0.070588,0,0;0.4,0.30196,0,0.015686;0.435,0.41961,0,0.027451;0.465,0.55294,0,0.019608;0.5,1,0,0.015686;0.535,0.55294,0,0.019608;0.565,0.41961,0,0.027451;0.60035,0.30196,0,0.015686;0.9,0.070588,0,0;1,0,0,0",
"http://www.roblox.com/asset/?id=6031071050",
"1.1,1.1",
"-360,360",
"0,1,0.52941,0.11765;1,1,0.52941,0.11765",
"13795304468",
"0,0;1,5.2459",
"0,1;0.10237,0;1,1",
"0,3.2;1,3.2",
"0,1,0.53725,0.12941;1,1,0.53725,0.12941",
"0,0;0.19835,0.21858;0.73829,0.16393;1,0",
"0,0;0.1995,1.4625;1,-0.825",
"0,3;1,0",
"0,0.81961,0.16078,1;1,0.81961,0.16078,1",
"0,0;0.1,0.099504,0.099504;0.2,0.38665,0.38665;0.3,0.83337,0.83337;0.4,1.3963,1;0.5,2.0191,1;0.6,2.6384,1;0.7,3.192,1;0.8,3.627,1;0.9,3.9044,1;1,4,1;1,4,1",
"0,1;0.50062,0.5;1,1",
"0,0,0.61569,1;1,0,0.61569,1",
"13580366694",
"0,0.45;1,0.45",
"14425197841",
"0,0.9;1,0.9",
"0,0.43922,0.72941,1;1,0.43922,0.72941,1",
"0,1,0.52549,0.52549;1,1,0.52549,0.52549",
"0,1,0.33333,0.33333;1,1,0.33333,0.33333",
"0,-1;1,-1",
"14844270653",
"0,1,0.36078,0.36078;1,1,0.36078,0.36078",
"0,0.2902,0.65882,1;1,0.2902,0.65882,1",
"0,2.32;1,2.32",
"4.7",
"12363685144",
"0,0;0.1,0.19901,0.19901;0.2,0.7733,0.7733;0.3,1.6667,1;0.4,2.7926,1;0.5,4.0382,1;0.6,5.2767,1;0.7,6.384,1;0.8,7.2541,1;0.9,7.8089,1;1,8,1;1,8,1",
"0,4,1;0.1,4.0498,1;0.2,4.1933,1;0.3,4.4167,1;0.4,4.6982,1;0.5,5.0096,1;0.6,5.3192,1;0.7,5.596,1;0.8,5.8135,1;0.9,5.9522,1;1,6,1;1,6,1",
"0,1;0.50437,0.80625;1,1",
"65,65",
"0,1,0.27059,0.27059;1,1,0.27059,0.27059",
"0,2.3;1,2.3",
"0,1;0.50062,0.68125;1,1",
"245,245",
"0,2.28;1,2.28",
"4.4",
"0,-0.5;0.31671,-0.675;0.54364,-0.4125;0.77556,-0.75;1,-0.5",
"3.9",
"0,0,0.34902,1;1,0,0.34902,1",
"22",
"0,1,0.054902,0.070588;1,1,0.054902,0.070588",
"-6",
"0,1,0.48627,0.062745;1,1,0.48627,0.062745",
"0,0;0.1,2.3598,0.6;0.2,3.6184,0.6;0.3,4.4691,0.6;0.4,5.085,0.6;0.5,5.5411,0.6;0.6,5.878,0.6;0.7,6.1199,0.6;0.8,6.2821,0.6;0.9,6.3736,0.6;1,6.4,0.6;1,6.4,0.6",
"0,1;0.26185,0.65625;0.86658,0.7625;1,1",
"13805841956",
"0,1;0.29551,0.7;0.80923,0.84375;1,1",
"0,1,0.4549,0.062745;1,1,0.4549,0.062745",
"0,1;0.298,0.7125;0.84788,0.825;1,1",
"0,1;0.28055,0.3875;0.86783,0.58125;1,1",
"0,0;0.1,3.3184,0.9;0.2,5.0884,0.9;0.3,6.2847,0.9;0.4,7.1507,0.9;0.5,7.7922,0.9;0.6,8.266,0.9;0.7,8.6062,0.9;0.8,8.8341,0.9;0.9,8.9629,0.9;1,9,0.9;1,9,0.9",
"0,1,0.4902,0.043137;1,1,0.4902,0.043137",
"0,1;0.21072,0.4125;0.82793,0.59375;1,1",
"0,1,0.51373,0.11373;1,1,0.51373,0.11373",
"0,1;0.2581,0.41875;0.82793,0.675;1,1",
"0,1,0.40784,0.011765;1,1,0.40784,0.011765",
"0,0;0.1,1.7817,0.35825;0.2,2.9343,0.35825;0.3,3.7613,0.35825;0.4,4.3782,0.35825;0.5,4.8433,0.35825;0.6,5.1906,0.35825;0.7,5.4416,0.35825;0.8,5.6102,0.35825;0.9,5.7051,0.35825;1,5.7319,0.35825;1,5.7319,0.35825",
"2.1495,2.866",
"1.433,2.1495",
"0,0;0.1,2.7047,0.64484;0.2,4.1036,0.64484;0.3,5.0429,0.64484;0.4,5.7207,0.64484;0.5,6.222,0.64484;0.6,6.5919,0.64484;0.7,6.8574,0.64484;0.8,7.0353,0.64484;0.9,7.1359,0.64484;1,7.1649,0.64484;1,7.1649,0.64484",
"0.035825,0.035825",
"0,0;0.1,2.4342,0.64484;0.2,3.6933,0.64484;0.3,4.5386,0.64484;0.4,5.1486,0.64484;0.5,5.5998,0.64484;0.6,5.9327,0.64484;0.7,6.1716,0.64484;0.8,6.3318,0.64484;0.9,6.4223,0.64484;1,6.4484,0.64484;1,6.4484,0.64484",
"0,0;0.1,2.6418,0.4299;0.2,4.0509,0.4299;0.3,5.0033,0.4299;0.4,5.6927,0.4299;0.5,6.2034,0.4299;0.6,6.5806,0.4299;0.7,6.8514,0.4299;0.8,7.0329,0.4299;0.9,7.1354,0.4299;1,7.1649,0.4299;1,7.1649,0.4299",
"0,1.0747,0",
"0,0;0.1,1.3083,0.71649;0.2,2.3817,0.71649;0.3,3.2622,0.71649;0.4,3.9792,0.71649;0.5,4.5543,0.71649;0.6,5.0036,0.71649;0.7,5.3387,0.71649;0.8,5.5681,0.71649;0.9,5.6971,0.71649;1,5.7319,0.71649;1,5.7319,0.71649",
"1.0747,1.0747",
"0,0.1433,0",
"0.2866,0.2866",
"0,3.5825,0.35825;0.1,3.5825,0.35825;0.2,3.5825,0.35825;0.3,3.5825,0.35825;0.4,3.5825,0.35825;0.5,3.5825,0.35825;0.6,3.5825,0.35825;0.7,3.5825,0.35825;0.8,3.5825,0.35825;0.9,3.5825,0.35825;1,3.5825,0.35825;1,3.5825,0.35825",
"0.00071649,0.00071649",
"0,0;0.1,1.6908,0.4299;0.2,2.5926,0.4299;0.3,3.2021,0.4299;0.4,3.6433,0.4299;0.5,3.9702,0.4299;0.6,4.2116,0.4299;0.7,4.3849,0.4299;0.8,4.501,0.4299;0.9,4.5667,0.4299;1,4.5856,0.4299;1,4.5856,0.4299",
"0,0;0.1,2.3776,0.64484;0.2,3.6458,0.64484;0.3,4.503,0.64484;0.4,5.1234,0.64484;0.5,5.5831,0.64484;0.6,5.9225,0.64484;0.7,6.1663,0.64484;0.8,6.3296,0.64484;0.9,6.4219,0.64484;1,6.4484,0.64484;1,6.4484,0.64484",
"0,10.031;0.1,10.031;0.2,10.031;0.3,10.031;0.4,10.031;0.5,10.031;0.6,10.031;0.7,10.031;0.8,10.031;0.9,10.031;1,10.031;1,10.031",
"0,2.802,0.2802;0.1,2.802,0.2802;0.2,2.802,0.2802;0.3,2.802,0.2802;0.4,2.802,0.2802;0.5,2.802,0.2802;0.6,2.802,0.2802;0.7,2.802,0.2802;0.8,2.802,0.2802;0.9,2.802,0.2802;1,2.802,0.2802;1,2.802,0.2802",
"0.00056041,0.00056041",
"0,0;0.1,1.3224,0.33625;0.2,2.0278,0.33625;0.3,2.5045,0.33625;0.4,2.8497,0.33625;0.5,3.1053,0.33625;0.6,3.2941,0.33625;0.7,3.4297,0.33625;0.8,3.5205,0.33625;0.9,3.5718,0.33625;1,3.5866,0.33625;1,3.5866,0.33625",
"0.02802,0.02802",
"0,0;0.1,1.9039,0.50437;0.2,2.8887,0.50437;0.3,3.5499,0.50437;0.4,4.027,0.50437;0.5,4.3799,0.50437;0.6,4.6403,0.50437;0.7,4.8272,0.50437;0.8,4.9524,0.50437;0.9,5.0232,0.50437;1,5.0437,0.50437;1,5.0437,0.50437",
"0,0;0.1,1.8597,0.50437;0.2,2.8516,0.50437;0.3,3.522,0.50437;0.4,4.0073,0.50437;0.5,4.3668,0.50437;0.6,4.6323,0.50437;0.7,4.823,0.50437;0.8,4.9507,0.50437;0.9,5.0229,0.50437;1,5.0437,0.50437;1,5.0437,0.50437",
"0,7.8457;0.1,7.8457;0.2,7.8457;0.3,7.8457;0.4,7.8457;0.5,7.8457;0.6,7.8457;0.7,7.8457;0.8,7.8457;0.9,7.8457;1,7.8457;1,7.8457",
"0,0;0.1,1.3936,0.2802;0.2,2.2951,0.2802;0.3,2.942,0.2802;0.4,3.4244,0.2802;0.5,3.7882,0.2802;0.6,4.0598,0.2802;0.7,4.2562,0.2802;0.8,4.3881,0.2802;0.9,4.4623,0.2802;1,4.4833,0.2802;1,4.4833,0.2802",
"1.6812,2.2416",
"0,0.84061,0",
"0,0;0.1,1.0233,0.56041;0.2,1.8629,0.56041;0.3,2.5515,0.56041;0.4,3.1124,0.56041;0.5,3.5622,0.56041;0.6,3.9136,0.56041;0.7,4.1757,0.56041;0.8,4.3551,0.56041;0.9,4.456,0.56041;1,4.4833,0.56041;1,4.4833,0.56041",
"0.84061,0.84061",
"0,0;0.1,2.1155,0.50437;0.2,3.2097,0.50437;0.3,3.9443,0.50437;0.4,4.4745,0.50437;0.5,4.8666,0.50437;0.6,5.1559,0.50437;0.7,5.3635,0.50437;0.8,5.5027,0.50437;0.9,5.5814,0.50437;1,5.6041,0.50437;1,5.6041,0.50437",
"0,0;0.1,2.0663,0.33625;0.2,3.1684,0.33625;0.3,3.9133,0.33625;0.4,4.4526,0.33625;0.5,4.852,0.33625;0.6,5.147,0.33625;0.7,5.3589,0.33625;0.8,5.5008,0.33625;0.9,5.581,0.33625;1,5.6041,0.33625;1,5.6041,0.33625",
"1.1208,1.6812",
"0,0.11208,0",
"0.22416,0.22416",
"0,1,0.78824,0.25098;1,1,0.78824,0.25098",
"0,1;0.44444,0;0.84769,0.2;1,1",
"0,1,0.81176,0.24314;1,1,0.81176,0.24314",
"0,0.9,0.2;1,0.9,0.2",
"9563819936",
"0,0;0.1,0.27022,0.27022;0.2,0.53036,0.5;0.3,0.79357,0.5;0.4,1.0677,0.5;0.5,1.3594,0.5;0.6,1.6759,0.5;0.7,2.0269,0.5;0.8,2.4265,0.5;0.9,2.8996,0.5;1,3.5,0.5;1,3.5,0.5",
"0,1,0.79216,0.16471;1,1,0.79216,0.16471",
"0,1;0.25218,0;0.87141,0.175;1,1",
"91770306645906",
"0,1,0.90196,0.41176;1,1,0.90196,0.41176",
"0,0.5,0.1;0.288,0.7,0.1;0.488,-0.4,0.1;0.784,0.7,0.1;1,0.5,0.1",
"0,1,1,0.48235;1,1,1,0.48235",
"0,1,0.9451,0.35294;1,1,0.9451,0.35294",
"13964665265",
"0,1,0.98039,0.41961;1,1,0.98039,0.41961",
"0,0;0.1,0.84925,0.84925;0.2,1.6668,1;0.3,2.4941,1;0.4,3.3556,1;0.5,4.2723,1;0.6,5.2672,1;0.7,6.3701,1;0.8,7.626,1;0.9,9.1131,1;1,11,1;1,11,1",
"0,1;0.49688,0;0.89139,0.2125;1,1",
"0,0.96863,1,0.38039;1,0.96863,1,0.38039",
"0,1;0.19725,0.0875;0.89263,0.25;1,1",
"12363817624",
"0,1,0.73333,0.058824;1,1,0.73333,0.058824",
"16334776490",
"0,1,0.91765,0.4549;1,1,0.91765,0.4549",
"0,0;0.1,0.92645,0.92645;0.2,1.8184,1.8184;0.3,2.7208,2;0.4,3.6607,2;0.5,4.6607,2;0.6,5.746,2;0.7,6.9492,2;0.8,8.3193,2;0.9,9.9415,2;1,12,2;1,12,2",
"0,1;0.46816,0;1,1",
"0,0.98824,1,0.38824;1,0.98824,1,0.38824",
"0,1;0.43945,0.0375;0.87266,0.3625;1,1",
"0,1,0.67451,0.1098;1,1,0.67451,0.1098",
"0,1,0.96078,0.41961;1,1,0.96078,0.41961",
"0,1,0.60392,0.20392;1,1,0.60392,0.20392",
"0,1;0.46941,0;1,1",
"0,1,0.3;1,1,0.3",
"15734513138",
"0,1,0.62745,0.20392;1,1,0.62745,0.20392",
"0,0;0.1,0.16169,0.16169;0.2,0.62831,0.5;0.3,1.3542,0.5;0.4,2.269,0.5;0.5,3.281,0.5;0.6,4.2873,0.5;0.7,5.187,0.5;0.8,5.8939,0.5;0.9,6.3447,0.5;1,6.5,0.5;1,6.5,0.5",
"12402875536",
"0,1,0.66667,0.25882;1,1,0.66667,0.25882",
"0,0.6;0.60055,0.54645;1,0",
"0,0;0.5,-0.7875;1,0.375",
"0,1;0.48315,0;1,1",
"13410128984",
"0,1,0.81569,0.25882;1,1,0.81569,0.25882",
"0,1;0.27591,0;0.82022,0.19375;1,1",
"0,1,0.6,0.1451;1,1,0.6,0.1451",
"13388125491",
"0,1,0.60392,0.11765;1,1,0.60392,0.11765",
"77247790255048",
"0,1;0.27341,0.075;1,1",
"16915028648",
"0,0;0.1,0.54043,0.5;0.2,1.0607,0.5;0.3,1.5871,0.5;0.4,2.1354,0.5;0.5,2.7188,0.5;0.6,3.3519,0.5;0.7,4.0537,0.5;0.8,4.8529,0.5;0.9,5.7992,0.5;1,7,0.5;1,7,0.5",
"11843276133",
"0,1,0.67451,0.15294;1,1,0.67451,0.15294",
"9573351641",
"71370786236962",
"0,1,0.63922,0.12941;1,1,0.63922,0.12941",
"0,0;0.50138,2.9508;1,0",
"0,1.5,0.2;1,1.5,0.2",
"0,1;0.49938,0.41875;1,1",
"13763005781",
"0,0.42353,0.22353,0.078431;1,0.42353,0.22353,0.078431",
"0,1,0.59608,0.13725;1,1,0.59608,0.13725",
"0,0.38824,0.21569,0.07451;1,0.38824,0.21569,0.07451",
"0,1,0.67451,0.14902;1,1,0.67451,0.14902",
"0,1,0.59608,0.19216;1,1,0.59608,0.19216",
"0,1,0.58431,0.16863;1,1,0.58431,0.16863",
"0,1,0.52157,0.12941;1,1,0.52157,0.12941",
"108246100231810",
"9142631906",
"0,1,0.66275,0.082353;1,1,0.66275,0.082353",
"0,1;0.49938,0;0.8789,0.2875;1,1",
"13273852131",
"-100,-100",
"0,1;0.36205,0.14375;0.85144,0.39375;1,1",
"0,1,0.7451,0.15294;1,1,0.7451,0.15294",
"0,0.33333,1,1;1,0.33333,1,1",
"300,300",
"0,0;0.1,0.15441,0.15441;0.2,0.30306,0.30306;0.3,0.45347,0.33333;0.4,0.61011,0.33333;0.5,0.77679,0.33333;0.6,0.95767,0.33333;0.7,1.1582,0.33333;0.8,1.3865,0.33333;0.9,1.6569,0.33333;1,2,0.33333;1,2,0.33333",
"0,0.062745,0.84314,1;1,0.062745,0.84314,1",
"0,0.15,0.03;1,0.15,0.03",
"0,1;0.27591,1;0.48564,0;1,1",
"0,0.15294,1,1;1,0.15294,1,1",
"0,1,0.47843,0.078431;1,1,0.47843,0.078431",
"0,3.8,0.5;0.1,3.9933,0.5;0.2,4.1756,0.5;0.3,4.3457,0.5;0.4,4.5021,0.5;0.5,4.6429,0.5;0.6,4.7656,0.5;0.7,4.867,0.5;0.8,4.9431,0.5;0.9,4.9884,0.5;1,5,0.5;1,5,0.5",
"0,1;0.38077,0;0.79151,0.36875;1,1",
"75202463",
"0,1,0.53333,0.066667;1,1,0.53333,0.066667",
"0,3.2,0.5;1,3.2,0.5",
"0,1;0.06367,0.73125;0.41199,0.75625;0.88514,0.8875;1,1",
"0,1,0.45098,0.0039216;1,1,0.45098,0.0039216",
"0,0.15,0.05;1,0.15,0.05",
"8,12",
"0,1;0.26092,0;0.76529,0;1,1",
"8905832887",
"0.35,0.35",
"0,4.2,0.5;0.1,4.4094,0.5;0.2,4.6069,0.5;0.3,4.7912,0.5;0.4,4.9606,0.5;0.5,5.1131,0.5;0.6,5.246,0.5;0.7,5.356,0.5;0.8,5.4383,0.5;0.9,5.4874,0.5;1,5.5,0.5;1,5.5,0.5",
"0,1;0.18602,0;0.8814,0.30625;1,1",
"0,1,0.33725,0.031373;1,1,0.33725,0.031373",
"200,200",
"0,1;0.28215,0;0.79401,0.275;1,1",
"0,1,0.53333,0;1,1,0.53333,0",
"0,1,0.24706,0.019608;1,1,0.24706,0.019608",
"0,0.8,0.1;1,0.8,0.1",
"0,1,0.67451,0.11373;1,1,0.67451,0.11373",
"0,0;0.501,2.4,0.5;1,0",
"0,1,0.63529,0;1,1,0.63529,0",
"0,1,0.4,0;1,1,0.4,0",
"18455273735",
"0,1,0.40392,0.058824;1,1,0.40392,0.058824",
"0,1,0.21176,0.054902;1,1,0.21176,0.054902",
"0,1,0.49412,0.078431;1,1,0.49412,0.078431",
"0,0.027451,0.46667,1;1,0.027451,0.46667,1",
"0.75,1",
"0,3.5,0.5;1,3.5,0.5",
"0,1;0.48814,0;1,1",
"0,1;0.49938,0.6125;1,1",
"82013742937250",
"0,0;0.1,0.17413;0.2,0.67664;0.3,1.4584;0.4,2.4436;0.5,3.5334;0.6,4.6171;0.7,5.586;0.8,6.3473;0.9,6.8328;1,7;1,7",
"0,0;0.1,1.1275;0.2,2.191;0.3,3.1833;0.4,4.0956;0.5,4.9167;0.6,5.6325;0.7,6.2244;0.8,6.668;0.9,6.9321;1,7;1,7",
"0,0;0.1,0.14926;0.2,0.57998;0.3,1.2501;0.4,2.0945;0.5,3.0287;0.6,3.9575;0.7,4.788;0.8,5.4406;0.9,5.8567;1,6;1,6",
"0,1,0.3;0.766,0.8,0.3;1,0",
"12608438112",
"0,1;0.24314,0;0.83666,0.36875;1,1",
"0,1;0.26185,0.73125;0.8404,0.8125,0.0375;1,1",
"0,0.7,0",
"3.5,4.3",
"12363817291",
"0,0.6,0.90588,1;1,0.6,0.90588,1",
"0,0;0.1,4.3211,0.8;0.2,6.6957,0.8;0.3,8.3123,0.8;0.4,9.4864,0.8;0.5,10.358,0.8;0.6,11.002,0.8;0.7,11.465,0.8;0.8,11.775,0.8;0.9,11.95,0.8;1,12,0.8;1,12,0.8",
"0,0.56471,0.95686,1;1,0.56471,0.95686,1",
"0,0;0.1,6.1215;0.2,9.4856;0.3,11.776;0.4,13.439;0.5,14.673;0.6,15.586;0.7,16.242;0.8,16.681;0.9,16.929;1,17;1,17",
"0,1;0.19077,0;0.83416,0.25625;1,1",
"18453178759",
"0,0.56471,0.89804,1;1,0.56471,0.89804,1",
"0,0;0.1,1.4404,0.8;0.2,2.2319,0.8;0.3,2.7708,0.8;0.4,3.1621,0.8;0.5,3.4526,0.8;0.6,3.6673,0.8;0.7,3.8215,0.8;0.8,3.9249,0.8;0.9,3.9832,0.8;1,4,0.8;1,4,0.8",
"0,0.5098,0.96078,1;1,0.5098,0.96078,1",
"0,0;0.1,1.8005,0.8;0.2,2.7899,0.8;0.3,3.4635,0.8;0.4,3.9527,0.8;0.5,4.3157,0.8;0.6,4.5841,0.8;0.7,4.7769,0.8;0.8,4.9061,0.8;0.9,4.9791,0.8;1,5,0.8;1,5,0.8",
"0,1;0.2419,0;0.74314,0.21875;1,1",
"0,1,0.43137,0.10196;1,1,0.43137,0.10196",
"0,1;0.18602,0;0.48814,0;0.85019,0.4125;1,1",
"0,0.58431,0.58431,0.58431;1,0.58431,0.58431,0.58431",
"0,1;0.196,0.51875;0.49438,0.40625;0.82272,0.7125;1,1",
"0,0;0.1,0.30882,0.30882;0.2,0.60612,0.60612;0.3,0.90694,0.90694;0.4,1.2202,1;0.5,1.5536,1;0.6,1.9153,1;0.7,2.3164,1;0.8,2.7731,1;0.9,3.3138,1;1,4,1;1,4,1",
"0,1;0.48439,0;1,1",
"0,1;0.48439,0;0.7965,0.21875;1,1",
"0,1,0.93725,0.45098;1,1,0.93725,0.45098",
"0,1;0.49189,0;0.87016,0.3875;1,1",
"0,0.96863,1,0.36078;1,0.96863,1,0.36078",
"0,0;0.5,0.3,0.1;1,0",
"0,1.95;0.40274,0.9;0.79925,0;1,1.0875",
"0,1;0.13733,0.08125;0.49938,0;1,1",
"0,0;0.5,0.35,0.1;1,0",
"0,0;0.1,0.23161,0.23161;0.2,0.45459,0.45459;0.3,0.68021,0.68021;0.4,0.91516,0.91516;0.5,1.1652,1;0.6,1.4365,1;0.7,1.7373,1;0.8,2.0798,1;0.9,2.4854,1;1,3,1;1,3,1",
"0,1;0.49438,0;1,1",
"0,1;0.50062,0.4625;1,1",
"0,1,0.64314,0.20392;1,1,0.64314,0.20392",
"0,1,0.62353,0.19216;1,1,0.62353,0.19216",
"0,0;0.1,0.72849,0.2;0.2,1.0975,0.2;0.3,1.3442,0.2;0.4,1.5219,0.2;0.5,1.6532,0.2;0.6,1.75,0.2;0.7,1.8195,0.2;0.8,1.866,0.2;0.9,1.8924,0.2;1,1.9,0.2;1,1.9,0.2",
"0,1;0.22693,0;0.78304,0.24375;1,1",
"0,5,0.5;0.1,4.946,0.5;0.2,4.8939,0.5;0.3,4.8413,0.5;0.4,4.7865,0.5;0.5,4.7281,0.5;0.6,4.6648,0.5;0.7,4.5946,0.5;0.8,4.5147,0.5;0.9,4.4201,0.5;1,4.3,0.5;1,4.3,0.5",
"0,0.054645;0.504,0.4,0.1;1,0",
"2,4.5",
"0,1;0.245,0.5;0.502,0.5;0.748,0.5;1,1",
"0,0.53333,0,1;1,0.53333,0,1",
"0,3,0.5;0.1,2.9768,0.5;0.2,2.9545,0.5;0.3,2.932,0.5;0.4,2.9085,0.5;0.5,2.8835,0.5;0.6,2.8563,0.5;0.7,2.8263,0.5;0.8,2.792,0.5;0.9,2.7515,0.5;1,2.7,0.5;1,2.7,0.5",
"0,0.61569,0,1;1,0.61569,0,1",
"0,6,0.5;0.1,5.9614,0.5;0.2,5.9242,0.5;0.3,5.8866,0.5;0.4,5.8475,0.5;0.5,5.8058,0.5;0.6,5.7606,0.5;0.7,5.7104,0.5;0.8,5.6534,0.5;0.9,5.5858,0.5;1,5.5,0.5;1,5.5,0.5",
"0,1;0.50312,0.65,0.02;1,1",
"18542389353",
"0,0,0.48235,1;1,0,0.48235,1",
"0,1;0.49938,0.6625,0.02;1,1",
"0,0.054645;0.504,0.2,0.05;1,0",
"0,0.24314,0.69804,1;1,0.24314,0.69804,1",
"0,0,0.43137,1;1,0,0.43137,1",
"0,1;0.49813,0.525;1,1",
"0,1;0.49064,0;1,1",
"0,7;0.1,6.4596;0.2,5.9393;0.3,5.4128;0.4,4.8646;0.5,4.2813;0.6,3.6481;0.7,2.9463;0.8,2.1471;0.9,1.2008;1,0;1,0",
"-2.2",
"71289254736031",
"0,0.74902,0,1;1,0.74902,0,1",
"0,0;0.1,0.46323,0.46323;0.2,0.90919,0.90919;0.3,1.3604,1;0.4,1.8303,1;0.5,2.3304,1;0.6,2.873,1;0.7,3.4746,1;0.8,4.1596,1;0.9,4.9708,1;1,6,1;1,6,1",
"91236629734286",
"0,1;0.49688,0.475;1,1",
"-1.6",
"0,0.4,0,1;1,0.4,0,1",
"0,0.054645;0.50138,0.81967,0.1;1,0",
"0,0.27843,0,0.5098;1,0.27843,0,0.5098",
"0,1;0.49688,0;0.79401,0;1,1",
"0,0.61961,0.15294,1;1,0.61961,0.15294,1",
"0,0;0.15711,0.125;0.202,1.625;1,0",
"0,0.63529,0,1;1,0.63529,0,1",
"0,0.24314,0.090196,1;1,0.24314,0.090196,1",
"0,0;0.1,5.7513;0.2,8.6643;0.3,10.612;0.4,12.015;0.5,13.051;0.6,13.816;0.7,14.364;0.8,14.732;0.9,14.94;1,15;1,15",
"0,1;0.17207,0;0.82668,0.2375;1,1",
"74742351594083",
"0,0;0.1,3.0673,0.8;0.2,4.621,0.8;0.3,5.6597,0.8;0.4,6.4079,0.8;0.5,6.9607,0.8;0.6,7.3684,0.8;0.7,7.6609,0.8;0.8,7.857,0.8;0.9,7.9679,0.8;1,8,0.8;1,8,0.8",
"0,0.62745,0.25098,1;1,0.62745,0.25098,1",
"0,0;0.1,3.4508,0.8;0.2,5.1986,0.8;0.3,6.3671,0.8;0.4,7.2089,0.8;0.5,7.8308,0.8;0.6,8.2894,0.8;0.7,8.6185,0.8;0.8,8.8391,0.8;0.9,8.9639,0.8;1,9,0.8;1,9,0.8",
"0,0.2,0.12941,1;1,0.2,0.12941,1",
"0,1;0.11596,0.4875;0.8616,0.79375;1,1",
"0,0.33333,0,1;1,0.33333,0,1",
"0,0.50588,0.0078431,1;1,0.50588,0.0078431,1",
"0,0.50196,0,1;1,0.50196,0,1",
"0,0.55686,0.17255,1;1,0.55686,0.17255,1",
"0,0;0.1,3.9485,1;0.2,6.2457,1;0.3,7.8341,1;0.4,8.9964,1;0.5,9.8625,1;0.6,10.505,1;0.7,10.966,1;0.8,11.276,1;0.9,11.45,1;1,11.5,1;1,11.5,1",
"0,8.3306;0.1,8.3306;0.2,8.3306;0.3,8.3306;0.4,8.3306;0.5,8.3306;0.6,8.3306;0.7,8.3306;0.8,8.3306;0.9,8.3306;1,8.3306;1,8.3306",
"0.00069422,0.00069422",
"0,0;0.1,2.3956,0.55537;0.2,3.6089,0.55537;0.3,4.4202,0.55537;0.4,5.0045,0.55537;0.5,5.4363,0.55537;0.6,5.7547,0.55537;0.7,5.9831,0.55537;0.8,6.1362,0.55537;0.9,6.2229,0.55537;1,6.2479,0.55537;1,6.2479,0.55537",
"0,0;0.1,2.1294,0.55537;0.2,3.2079,0.55537;0.3,3.929,0.55537;0.4,4.4485,0.55537;0.5,4.8322,0.55537;0.6,5.1153,0.55537;0.7,5.3183,0.55537;0.8,5.4544,0.55537;0.9,5.5314,0.55537;1,5.5537,0.55537;1,5.5537,0.55537",
"0,0;0.1,3.9926;0.2,6.0149;0.3,7.3669;0.4,8.3409;0.5,9.0604;0.6,9.5911;0.7,9.9719;0.8,10.227;0.9,10.371;1,10.413;1,10.413",
"0,0;0.15711,0.086777;0.202,1.1281;1,0",
"0.34711,0.48595",
"0,0.69421,0",
"0,0;0.1,1.2676,0.69421;0.2,2.3077,0.69421;0.3,3.1608,0.69421;0.4,3.8555,0.69421;0.5,4.4127,0.69421;0.6,4.848,0.69421;0.7,5.1727,0.69421;0.8,5.395,0.69421;0.9,5.52,0.69421;1,5.5537,0.69421;1,5.5537,0.69421",
"0.69421,0.69421",
"0,0;0.1,2.6615,0.48595;0.2,3.6027,0.48595;0.3,4.2099,0.48595;0.4,4.6411,0.48595;0.5,4.9576,0.48595;0.6,5.1904,0.48595;0.7,5.3575,0.48595;0.8,5.47,0.48595;0.9,5.5344,0.48595;1,5.5537,0.48595;1,5.5537,0.48595",
"0.034711,0.034711",
"0,0;0.1,2.7411,0.69421;0.2,4.3358,0.69421;0.3,5.4386,0.69421;0.4,6.2454,0.69421;0.5,6.8467,0.69421;0.6,7.2924,0.69421;0.7,7.613,0.69421;0.8,7.8279,0.69421;0.9,7.9489,0.69421;1,7.9835,0.69421;1,7.9835,0.69421",
"0,0.13884,0",
"0.27769,0.27769",
"0,0;0.1,1.7263,0.34711;0.2,2.8431,0.34711;0.3,3.6444,0.34711;0.4,4.2421,0.34711;0.5,4.6927,0.34711;0.6,5.0292,0.34711;0.7,5.2724,0.34711;0.8,5.4358,0.34711;0.9,5.5277,0.34711;1,5.5537,0.34711;1,5.5537,0.34711",
"1.3884,2.0826",
"0,0;0.15711,0.06687;0.202,0.86931;1,0",
"0.26748,0.37447",
"0,6.4195;0.1,6.4195;0.2,6.4195;0.3,6.4195;0.4,6.4195;0.5,6.4195;0.6,6.4195;0.7,6.4195;0.8,6.4195;0.9,6.4195;1,6.4195;1,6.4195",
"0.00053496,0.00053496",
"0,0;0.1,1.846,0.42797;0.2,2.781,0.42797;0.3,3.4061,0.42797;0.4,3.8565,0.42797;0.5,4.1891,0.42797;0.6,4.4345,0.42797;0.7,4.6106,0.42797;0.8,4.7285,0.42797;0.9,4.7953,0.42797;1,4.8146,0.42797;1,4.8146,0.42797",
"0,0;0.1,1.6409,0.42797;0.2,2.472,0.42797;0.3,3.0277,0.42797;0.4,3.428,0.42797;0.5,3.7237,0.42797;0.6,3.9418,0.42797;0.7,4.0983,0.42797;0.8,4.2032,0.42797;0.9,4.2625,0.42797;1,4.2797,0.42797;1,4.2797,0.42797",
"0,0;0.1,3.0767;0.2,4.635;0.3,5.6769;0.4,6.4274;0.5,6.9819;0.6,7.3908;0.7,7.6843;0.8,7.8809;0.9,7.9922;1,8.0244;1,8.0244",
"0,0;0.1,1.3303,0.26748;0.2,2.1909,0.26748;0.3,2.8083,0.26748;0.4,3.2689,0.26748;0.5,3.6161,0.26748;0.6,3.8755,0.26748;0.7,4.0629,0.26748;0.8,4.1888,0.26748;0.9,4.2596,0.26748;1,4.2797,0.26748;1,4.2797,0.26748",
"1.0699,1.6049",
"0,0.10699,0",
"0,0;0.1,0.97679,0.53496;0.2,1.7783,0.53496;0.3,2.4357,0.53496;0.4,2.971,0.53496;0.5,3.4004,0.53496;0.6,3.7358,0.53496;0.7,3.9861,0.53496;0.8,4.1573,0.53496;0.9,4.2537,0.53496;1,4.2797,0.53496;1,4.2797,0.53496",
"0.21398,0.21398",
"0,0;0.1,2.1123,0.53496;0.2,3.3412,0.53496;0.3,4.1909,0.53496;0.4,4.8127,0.53496;0.5,5.276,0.53496;0.6,5.6195,0.53496;0.7,5.8665,0.53496;0.8,6.0321,0.53496;0.9,6.1254,0.53496;1,6.152,0.53496;1,6.152,0.53496",
"0.026748,0.026748",
"0,0;0.1,2.0509,0.37447;0.2,2.7762,0.37447;0.3,3.2441,0.37447;0.4,3.5764,0.37447;0.5,3.8203,0.37447;0.6,3.9997,0.37447;0.7,4.1285,0.37447;0.8,4.2152,0.37447;0.9,4.2648,0.37447;1,4.2797,0.37447;1,4.2797,0.37447",
"0,0.53496,0",
"0.53496,0.53496",
"0,0.62353,0.16078,1;1,0.62353,0.16078,1",
"0,1;0.31211,0.3625;0.87516,0.68125;1,1",
"0,0.63137,0.18039,1;1,0.63137,0.18039,1",
"40,55",
"0,1;0.2784,0.525;0.83396,0.65625;1,1",
"0,1,0.1;1,1,0.1",
"16843373901",
"0,0;0.1,0.54043;0.2,1.0607;0.3,1.5871;0.4,2.1354;0.5,2.7188;0.6,3.3519;0.7,4.0537;0.8,4.8529;0.9,5.7992;1,7;1,7",
"0,1;0.51685,0;1,1",
"0,0.7;1,0.7",
"70,70",
"0,1;0.50312,0.46875;1,1",
"3.7,3.7",
"0,4;0.1,4.2316;0.2,4.4546;0.3,4.6802;0.4,4.9152;0.5,5.1652;0.6,5.4365;0.7,5.7373;0.8,6.0798;0.9,6.4854;1,7;1,7",
"0,1;0.18602,0.5625;0.81773,0.74375;1,1",
"10,14",
"0,1;0.22472,0.8125;0.49938,0.75;1,1",
"12800350244",
"1.65",
"0,12;0.1,11.074;0.2,10.182;0.3,9.2792;0.4,8.3393;0.5,7.3393;0.6,6.254;0.7,5.0508;0.8,3.6807;0.9,2.0585;1,0;1,0",
"0,1;0.50187,0.6125;1,1",
"0,14,2;0.1,14,2;0.2,14,2;0.3,14,2;0.4,14,2;0.5,14,2;0.6,14,2;0.7,14,2;0.8,14,2;0.9,14,2;1,14,2;1,14,2",
"0,1;0.50062,0.8125;1,1",
"0,1;0.26217,0;0.79276,0.33125;1,1",
"78078057522202",
"15881443696",
"0,1;0.201,0.475;0.804,0.55;1,1",
"0,0.36078,0.85098,1;1,0.36078,0.85098,1",
"0,0,2;0.1,1.4244,2;0.2,2.778,2;0.3,4.1365,2;0.4,5.5443,2;0.5,7.0378,2;0.6,8.6562,2;0.7,10.45,2;0.8,12.493,2;0.9,14.917,2;1,18,2;1,18,2",
"0,1;0.5,0.89071;1,1",
"0,0.66667,1,1;1,0.66667,1,1",
"0,0,2;0.1,1.187,2;0.2,2.315,2;0.3,3.4471,2;0.4,4.6202,2;0.5,5.8648,2;0.6,7.2135,2;0.7,8.7082,2;0.8,10.411,2;0.9,12.431,2;1,15,2;1,15,2",
"0,1;0.50276,0.86391;1,1",
"0,0,2;0.1,0.94962,2;0.2,1.852,2;0.3,2.7577,2;0.4,3.6962,2;0.5,4.6919,2;0.6,5.7708,2;0.7,6.9666,2;0.8,8.329,2;0.9,9.9447,2;1,12,2;1,12,2",
"0,1;0.49938,0.75625;1,1",
"84755543874371",
"https://assetgame.roblox.com/asset/?id=12389944487&assetName=097e56e3-5772-4c6a-ba4a-3a7ccd31cb6c",
"0,0;0.1,0.20082,0.20082;0.2,0.81153,0.81153;0.3,1.8214,1;0.4,3.174,1;0.5,4.752,1;0.6,6.3819,1;0.7,7.8652,1;0.8,9.0279,1;0.9,9.7557,1;1,10,1;1,10,1",
"0,1;0.44195,0;1,1",
"12347610916",
"5.2",
"15268124753",
"0,0;0.1,0.16066,0.16066;0.2,0.64923,0.64923;0.3,1.4571,1;0.4,2.5392,1;0.5,3.8016,1;0.6,5.1055,1;0.7,6.2921,1;0.8,7.2223,1;0.9,7.8045,1;1,8,1;1,8,1",
"113638059819125",
"0,1;0.49813,0.6875;1,1",
"15501807603",
"85224036722577",
"79717544569474",
"86088296035491",
"0,0.47451,1,0.46667;1,0.47451,1,0.46667",
"2.5,12",
"0,0;0.1,1.8431,0.7;0.2,3.0498,0.7;0.3,3.9198,0.7;0.4,4.5704,0.7;0.5,5.0615,0.7;0.6,5.4285,0.7;0.7,5.6938,0.7;0.8,5.8719,0.7;0.9,5.9719,0.7;1,6,0.7;1,6,0.7",
"0,0.54118,1,0.43922;1,0.54118,1,0.43922",
"0,0.52549,1,0.45098;1,0.52549,1,0.45098",
"0,0.26667;1,0.26667",
"2.6667,3.3333",
"0,0;0.1,0.36029,0.36029;0.2,0.70715,0.66667;0.3,1.0581,0.66667;0.4,1.4236,0.66667;0.5,1.8125,0.66667;0.6,2.2346,0.66667;0.7,2.7025,0.66667;0.8,3.2353,0.66667;0.9,3.8662,0.66667;1,4.6667,0.66667;1,4.6667,0.66667",
"0,0;0.499,1;1,0",
"0,0;0.5,-1.425;1,0",
"0,1,0.97647,0.23922;1,1,0.97647,0.23922",
"0.15,0.18",
"0,0.35,0.1;0.49875,2.5625,0.1;1,0.35,0.1",
"0,0;0.21072,1.5375;1,-2.3625",
"0.5,0.8",
"80148017388712",
"0,1,1,0.25098;1,1,1,0.25098",
"118310704027265",
"75644934933558",
"115284680807703",
"119956712348621",
"100561280273963",
"85118600865892",
"71725568426153",
"108503891635913",
"128152555611324",
"126494221807026",
"98992526159488",
"129066757429061",
"70456534818543",
"124960103483018",
"115107884132181",
"119309197960673",
"113668812034562",
"104065746125672",
"84248096136437",
"0,1,1,0.34902;1,1,1,0.34902",
"0,1;0.41448,0.10625;0.84145,0.43125;1,1",
"0,1,1,0.43529;1,1,1,0.43529",
"0,0;0.39945,0;0.40909,1.6393;0.42975,0.43716;0.69972,0;1,0",
"0,0;0.72035,0.40625;1,1",
"0,0.1098,1,0.1098;1,0.1098,1,0.1098",
"0,4,0.7;0.1,4,0.7;0.2,4,0.7;0.3,4,0.7;0.4,4,0.7;0.5,4,0.7;0.6,4,0.7;0.7,4,0.7;0.8,4,0.7;0.9,4,0.7;1,4,0.7;1,4,0.7",
"0,1;0.1211,0;0.7965,0;1,1",
"11446801985",
"0,1,0.73725,0.31373;1,1,0.73725,0.31373",
"-250,260",
"0,0.18431,1,0;1,0.18431,1,0",
"0.2,0.3",
"0,0;0.51,1.3,0.2;1,0",
"0,1,0.52941,0.058824;1,1,0.52941,0.058824",
"300,350",
"0,7,1.5;0.1,7,1.5;0.2,7,1.5;0.3,7,1.5;0.4,7,1.5;0.5,7,1.5;0.6,7,1.5;0.7,7,1.5;0.8,7,1.5;0.9,7,1.5;1,7,1.5;1,7,1.5",
"0,1;0.46816,0.65;0.88265,0.8375;1,1",
"0,0;0.1,0.77205,0.77205;0.2,1.5153,1.5153;0.3,2.2674,2;0.4,3.0505,2;0.5,3.8839,2;0.6,4.7884,2;0.7,5.791,2;0.8,6.9327,2;0.9,8.2846,2;1,10,2;1,10,2",
"-350,-300",
"0,0.9451,1,0.36078;1,0.9451,1,0.36078",
"0,0;0.5,1.04,0.2;1,0",
"0,1;0.49189,0;1,1",
"0,1;0.18102,0;0.76529,0.1875;1,1",
"15691415178",
"0,0;0.499,0.15;1,0",
"16510062597",
"0,1,0.39608,0.39608;1,1,0.39608,0.39608",
"0,1,0.45882,0.45882;1,1,0.45882,0.45882",
"0,0.58039,0.27843,0.27843;1,0.58039,0.27843,0.27843",
"0,1,0.4,0.4;1,1,0.4,0.4",
"7,15",
"6479321476",
"0,1;0.25686,0.7125;0.83666,0.8375;1,1",
"0,1,0.12549,0.12549;1,1,0.12549,0.12549",
"0,0;0.1,0.49844,0.2;0.2,0.75091,0.2;0.3,0.9197,0.2;0.4,1.0413,0.2;0.5,1.1311,0.2;0.6,1.1974,0.2;0.7,1.2449,0.2;0.8,1.2768,0.2;0.9,1.2948,0.2;1,1.3,0.2;1,1.3,0.2",
"95813829311101",
"0,1,0.38431,0.38431;1,1,0.38431,0.38431",
"0,2;0.251,2;0.345,3;0.448,2;0.554,3;0.661,2.05;1,2",
"0,1;0.16708,0;0.84414,0;1,1",
"12469099344",
"0,1.8;0.754,1.8;1,4.8125",
"0,1,0.38824,0.38824;1,1,0.38824,0.38824",
"117237341935346",
"0,1.2056;0.754,1.2056;1,3.2234",
"0.00066979,0.00066979",
"0,1.3396;0.251,1.3396;0.345,2.0094;0.448,1.3396;0.554,2.0094;0.661,1.3731;1,1.3396",
"0,8.0375;0.1,8.0375;0.2,8.0375;0.3,8.0375;0.4,8.0375;0.5,8.0375;0.6,8.0375;0.7,8.0375;0.8,8.0375;0.9,8.0375;1,8.0375;1,8.0375",
"0,0;0.1,0.33385,0.13396;0.2,0.50295,0.13396;0.3,0.61601,0.13396;0.4,0.69745,0.13396;0.5,0.75761,0.13396;0.6,0.80199,0.13396;0.7,0.83382,0.13396;0.8,0.85516,0.13396;0.9,0.86723,0.13396;1,0.87073,0.13396;1,0.87073,0.13396",
"0,0.13396,0",
"0,0;0.1,1.223,0.66979;0.2,2.2265,0.66979;0.3,3.0496,0.66979;0.4,3.7198,0.66979;0.5,4.2575,0.66979;0.6,4.6774,0.66979;0.7,4.9907,0.66979;0.8,5.2052,0.66979;0.9,5.3258,0.66979;1,5.3583,0.66979;1,5.3583,0.66979",
"0.26792,0.26792",
"0,0;0.1,1.6656,0.3349;0.2,2.7431,0.3349;0.3,3.5162,0.3349;0.4,4.0928,0.3349;0.5,4.5276,0.3349;0.6,4.8523,0.3349;0.7,5.0869,0.3349;0.8,5.2445,0.3349;0.9,5.3333,0.3349;1,5.3583,0.3349;1,5.3583,0.3349",
"1.3396,2.0094",
"0,0.66979,0",
"0.66979,0.66979",
"0,0;0.1,2.0296,0.8;0.2,3.2962,0.8;0.3,4.1924,0.8;0.4,4.8559,0.8;0.5,5.3537,0.8;0.6,5.7243,0.8;0.7,5.9915,0.8;0.8,6.1707,0.8;0.9,6.2715,0.8;1,6.3,0.8;1,6.3,0.8",
"0.03349,0.03349",
"0,0.23443,0.066979;1,0.23443,0.066979",
"4.6885,10.047",
"0,0.20135,0.05753;1,0.20135,0.05753",
"4.0271,8.6295",
"0,0;0.1,1.4306,0.28765;0.2,2.3561,0.28765;0.3,3.0201,0.28765;0.4,3.5154,0.28765;0.5,3.8888,0.28765;0.6,4.1677,0.28765;0.7,4.3693,0.28765;0.8,4.5046,0.28765;0.9,4.5808,0.28765;1,4.6024,0.28765;1,4.6024,0.28765",
"1.1506,1.7259",
"0,0.5753,0",
"0,0;0.1,1.0505,0.5753;0.2,1.9124,0.5753;0.3,2.6193,0.5753;0.4,3.195,0.5753;0.5,3.6568,0.5753;0.6,4.0176,0.5753;0.7,4.2866,0.5753;0.8,4.4708,0.5753;0.9,4.5744,0.5753;1,4.6024,0.5753;1,4.6024,0.5753",
"0.5753,0.5753",
"0,0;0.1,1.8363,0.8;0.2,2.9822,0.8;0.3,3.7931,0.8;0.4,4.3934,0.8;0.5,4.8438,0.8;0.6,5.1791,0.8;0.7,5.4209,0.8;0.8,5.583,0.8;0.9,5.6742,0.8;1,5.7,0.8;1,5.7,0.8",
"0.028765,0.028765",
"0,0.11506,0",
"0.23012,0.23012",
"0,0;0.1,0.28675,0.11506;0.2,0.43199,0.11506;0.3,0.5291,0.11506;0.4,0.59905,0.11506;0.5,0.65073,0.11506;0.6,0.68884,0.11506;0.7,0.71619,0.11506;0.8,0.73452,0.11506;0.9,0.74488,0.11506;1,0.74789,0.11506;1,0.74789,0.11506",
"0.0005753,0.0005753",
"0,1.1506;0.251,1.1506;0.345,1.7259;0.448,1.1506;0.554,1.7259;0.661,1.1794;1,1.1506",
"0,1.0355;0.754,1.0355;1,2.7686",
"0,6.9036;0.1,6.9036;0.2,6.9036;0.3,6.9036;0.4,6.9036;0.5,6.9036;0.6,6.9036;0.7,6.9036;0.8,6.9036;0.9,6.9036;1,6.9036;1,6.9036",
"0,1;0.2581,0.7125;0.82294,0.80625;1,1",
"0,1,0.98431,0.51373;1,1,0.98431,0.51373",
"0,0;0.5,5.06,0.5;1,0",
"0,-3;1,-3",
"0,1;0.13217,0;0.80798,0;1,1",
"0,1;0.1783,0.58125;0.85661,0.575;1,1",
"0,1,0.95294,0.43529;1,1,0.95294,0.43529",
"400,600",
"0,5,0.25;1,5,0.25",
"0,1;0.17332,0;0.87157,0.1125;1,1",
"126727763570972",
"0,-3,0",
"626588936",
"13370283312",
"0,0,0.56863,1;1,0,0.56863,1",
"0,0;0.1,0.049752,0.049752;0.2,0.19333,0.19333;0.3,0.41669,0.3;0.4,0.69816,0.3;0.5,1.0096,0.3;0.6,1.3192,0.3;0.7,1.596,0.3;0.8,1.8135,0.3;0.9,1.9522,0.3;1,2,0.3;1,2,0.3",
"0,0;0.1,0.12438,0.12438;0.2,0.48331,0.48331;0.3,1.0417,0.8;0.4,1.7454,0.8;0.5,2.5239,0.8;0.6,3.2979,0.8;0.7,3.99,0.8;0.8,4.5338,0.8;0.9,4.8805,0.8;1,5,0.8;1,5,0.8",
"0,1;0.50187,0.4875;1,1",
"0,0,0.65098,1;1,0,0.65098,1",
"0,1.5;1,1.5",
"0,0;1,-1.425",
"18964235304",
"0,0;0.1,0.049752,0.049752;0.2,0.19333,0.19333;0.3,0.41669,0.41669;0.4,0.69816,0.5;0.5,1.0096,0.5;0.6,1.3192,0.5;0.7,1.596,0.5;0.8,1.8135,0.5;0.9,1.9522,0.5;1,2,0.5;1,2,0.5",
"108097660848534",
"0,1;0.50062,0.45625;1,1",
"12363672748",
"300,400",
"0,4,1;0.1,4.0995,1;0.2,4.3867,1;0.3,4.8334,1;0.4,5.3963,1;0.5,6.0191,1;0.6,6.6384,1;0.7,7.192,1;0.8,7.627,1;0.9,7.9044,1;1,8,1;1,8,1",
"0,1;0.30087,0.5;0.85768,0.74375;1,1",
"0,0;0.1,0.27363,0.27363;0.2,1.0633,1;0.3,2.2918,1;0.4,3.8399,1;0.5,5.5525,1;0.6,7.2555,1;0.7,8.778,1;0.8,9.9744,1;0.9,10.737,1;1,11,1;1,11,1",
"0,1;0.29838,0;0.86392,0.4375;1,1",
"0,0.63137,0.88235,1;1,0.63137,0.88235,1",
"0,0.16863,0.64314,0.77255;1,0.16863,0.64314,0.77255",
"0,0.63529,0.8902,1;1,0.63529,0.8902,1",
"0,0;0.1,2.6839;0.2,4.0433;0.3,4.9522;0.4,5.6069;0.5,6.0906;0.6,6.4473;0.7,6.7033;0.8,6.8749;0.9,6.9719;1,7;1,7",
"0,1;0.22693,0;0.78554,0.175;1,1",
"0,0.58039,0.92157,1;1,0.58039,0.92157,1",
"0,0;0.1,3.8342;0.2,5.7762;0.3,7.0746;0.4,8.0099;0.5,8.7009;0.6,9.2105;0.7,9.5761;0.8,9.8212;0.9,9.9599;1,10;1,10",
"0,0;0.1,1.8829;0.2,2.8366;0.3,3.4742;0.4,3.9335;0.5,4.2729;0.6,4.5231;0.7,4.7027;0.8,4.823;0.9,4.8911;1,4.9108;1,4.9108",
"0.00070155,0.00070155",
"0,0;0.1,2.2864,0.49108;0.2,3.4444,0.49108;0.3,4.2187,0.49108;0.4,4.7764,0.49108;0.5,5.1885,0.49108;0.6,5.4924,0.49108;0.7,5.7104,0.49108;0.8,5.8565,0.49108;0.9,5.9392,0.49108;1,5.9632,0.49108;1,5.9632,0.49108",
"0,8.4186;0.1,8.4186;0.2,8.4186;0.3,8.4186;0.4,8.4186;0.5,8.4186;0.6,8.4186;0.7,8.4186;0.8,8.4186;0.9,8.4186;1,8.4186;1,8.4186",
"0,0;0.1,1.7446,0.35077;0.2,2.8731,0.35077;0.3,3.6829,0.35077;0.4,4.2869,0.35077;0.5,4.7422,0.35077;0.6,5.0823,0.35077;0.7,5.3281,0.35077;0.8,5.4932,0.35077;0.9,5.5861,0.35077;1,5.6124,0.35077;1,5.6124,0.35077",
"1.4031,2.1046",
"0,0.14031,0",
"0,0;0.1,1.281,0.70155;0.2,2.3321,0.70155;0.3,3.1941,0.70155;0.4,3.8962,0.70155;0.5,4.4593,0.70155;0.6,4.8992,0.70155;0.7,5.2273,0.70155;0.8,5.452,0.70155;0.9,5.5783,0.70155;1,5.6124,0.70155;1,5.6124,0.70155",
"0.28062,0.28062",
"0.035077,0.035077",
"0,0;0.1,2.6899;0.2,4.0523;0.3,4.9632;0.4,5.6193;0.5,6.1041;0.6,6.4616;0.7,6.7181;0.8,6.89;0.9,6.9873;1,7.0155;1,7.0155",
"0,1.4031,0.28062;1,1.4031,0.28062",
"3.5077,6.3139",
"0,0.70155,0",
"0.70155,0.70155",
"0,0.57789,0",
"0,0;0.1,1.0552,0.57789;0.2,1.921,0.57789;0.3,2.6311,0.57789;0.4,3.2094,0.57789;0.5,3.6733,0.57789;0.6,4.0356,0.57789;0.7,4.3059,0.57789;0.8,4.4909,0.57789;0.9,4.595,0.57789;1,4.6231,0.57789;1,4.6231,0.57789",
"0.57789,0.57789",
"0,1.1558,0.23115;1,1.1558,0.23115",
"2.8894,5.201",
"0,0;0.1,1.4371,0.28894;0.2,2.3667,0.28894;0.3,3.0337,0.28894;0.4,3.5312,0.28894;0.5,3.9063,0.28894;0.6,4.1865,0.28894;0.7,4.3889,0.28894;0.8,4.5249,0.28894;0.9,4.6015,0.28894;1,4.6231,0.28894;1,4.6231,0.28894",
"1.1558,1.7337",
"0,0.11558,0",
"0.23115,0.23115",
"0,0;0.1,1.8834,0.40452;0.2,2.8373,0.40452;0.3,3.4751,0.40452;0.4,3.9345,0.40452;0.5,4.2739,0.40452;0.6,4.5242,0.40452;0.7,4.7038,0.40452;0.8,4.8242,0.40452;0.9,4.8923,0.40452;1,4.912,0.40452;1,4.912,0.40452",
"0.028894,0.028894",
"0,0;0.1,2.2157;0.2,3.338;0.3,4.0883;0.4,4.6288;0.5,5.0281;0.6,5.3226;0.7,5.5339;0.8,5.6755;0.9,5.7557;1,5.7789;1,5.7789",
"0.00057789,0.00057789",
"0,6.9346;0.1,6.9346;0.2,6.9346;0.3,6.9346;0.4,6.9346;0.5,6.9346;0.6,6.9346;0.7,6.9346;0.8,6.9346;0.9,6.9346;1,6.9346;1,6.9346",
"0,0;0.1,1.551;0.2,2.3366;0.3,2.8618;0.4,3.2402;0.5,3.5197;0.6,3.7258;0.7,3.8737;0.8,3.9729;0.9,4.029;1,4.0452;1,4.0452",
"0,0;0.1,0.61373,0.4;0.2,1.1924,0.4;0.3,1.732,0.4;0.4,2.2277,0.4;0.5,2.6735,0.4;0.6,3.0616,0.4;0.7,3.3821,0.4;0.8,3.6217,0.4;0.9,3.7637,0.4;1,3.8,0.4;1,3.8,0.4",
"0,1;0.18454,0.08125;0.78304,0.25;1,1",
"0,0;0.1,0.53298,0.4;0.2,1.0355,0.4;0.3,1.5041,0.4;0.4,1.9346,0.4;0.5,2.3217,0.4;0.6,2.6588,0.4;0.7,2.9371,0.4;0.8,3.1451,0.4;0.9,3.2685,0.4;1,3.3,0.4;1,3.3,0.4",
"0,0.43137,0.65098,1;1,0.43137,0.65098,1",
"0,0;0.1,0.80754,0.4;0.2,1.5689,0.4;0.3,2.2789,0.4;0.4,2.9312,0.4;0.5,3.5177,0.4;0.6,4.0284,0.4;0.7,4.4501,0.4;0.8,4.7653,0.4;0.9,4.9523,0.4;1,5,0.4;1,5,0.4",
"0,0;0.1,0.56528,0.4;0.2,1.0982,0.4;0.3,1.5953,0.4;0.4,2.0518,0.4;0.5,2.4624,0.4;0.6,2.8199,0.4;0.7,3.1151,0.4;0.8,3.3357,0.4;0.9,3.4666,0.4;1,3.5,0.4;1,3.5,0.4",
"0,0;0.1,0.72679,0.4;0.2,1.412,0.4;0.3,2.051,0.4;0.4,2.6381,0.4;0.5,3.166,0.4;0.6,3.6256,0.4;0.7,4.0051,0.4;0.8,4.2888,0.4;0.9,4.4571,0.4;1,4.5,0.4;1,4.5,0.4",
"0,1;0.21571,0.4875;0.76559,0.6625;1,1",
"0,0.3451,0.43137,1;1,0.3451,0.43137,1",
"0,2.6,0.4;0.1,2.6,0.4;0.2,2.6,0.4;0.3,2.6,0.4;0.4,2.6,0.4;0.5,2.6,0.4;0.6,2.6,0.4;0.7,2.6,0.4;0.8,2.6,0.4;0.9,2.6,0.4;1,2.6,0.4;1,2.6,0.4",
"0,1;0.25686,0.74375;0.75436,0.75;1,1",
"0,0.53725,0.93725,1;1,0.53725,0.93725,1",
"0,0;0.1,0.37045,0.3;0.2,0.7199,0.3;0.3,1.046,0.3;0.4,1.3457,0.3;0.5,1.6155,0.3;0.6,1.8507,0.3;0.7,2.0452,0.3;0.8,2.1909,0.3;0.9,2.2777,0.3;1,2.3,0.3;1,2.3,0.3",
"0,1;0.22222,0.15;0.7965,0.35625;1,1",
"0,0.49412,0.95686,1;1,0.49412,0.95686,1",
"1.5,1.9",
"0,1;0.30587,0.025;0.79026,0.30625;1,1",
"111395970734311",
"0,0.32157,0.44706,1;1,0.32157,0.44706,1",
"0.4,0.6",
"0,0;0.055556,2.3817,0.4;0.11111,2.9649,0.4;0.16667,3.2954,0.4;0.22222,3.5087,0.4;0.27778,3.6547,0.4;0.33333,3.7576,0.4;0.38889,3.8313,0.4;0.44444,3.8844,0.4;0.5,3.9226,0.4;0.55556,3.9497,0.4;0.61111,3.9687,0.4;0.66667,3.9816,0.4;0.72222,3.99,0.4;0.77778,3.9952,0.4;0.83333,3.9981,0.4;0.88889,3.9995,0.4;0.94444,3.9999,0.4;1,4,0.4",
"0.00088,0.00088",
"0,0.23529,0.37647,0.76471;1,0.23529,0.37647,0.76471",
"103598334938615",
"99899866795131",
"2.3,2.6",
"0,0;0.055556,2.8862,0.352;0.11111,3.473,0.352;0.16667,3.7866,0.352;0.22222,3.9812,0.352;0.27778,4.1105,0.352;0.33333,4.1996,0.352;0.38889,4.2623,0.352;0.44444,4.3066,0.352;0.5,4.338,0.352;0.55556,4.3601,0.352;0.61111,4.3753,0.352;0.66667,4.3856,0.352;0.72222,4.3922,0.352;0.77778,4.3963,0.352;0.83333,4.3985,0.352;0.88889,4.3996,0.352;0.94444,4.4,0.352;1,4.4,0.352",
"0,0;0.055556,3.1438,0.352;0.11111,3.9137,0.352;0.16667,4.35,0.352;0.22222,4.6315,0.352;0.27778,4.8242,0.352;0.33333,4.96,0.352;0.38889,5.0574,0.352;0.44444,5.1275,0.352;0.5,5.1778,0.352;0.55556,5.2136,0.352;0.61111,5.2387,0.352;0.66667,5.2557,0.352;0.72222,5.2668,0.352;0.77778,5.2736,0.352;0.83333,5.2775,0.352;0.88889,5.2793,0.352;0.94444,5.2799,0.352;1,5.28,0.352",
"0,0.2902,0.44314,1;1,0.2902,0.44314,1",
"0,8.613;1,0",
"0.001276,0.001276",
"0,0;0.055556,4.7753,0.728;0.11111,5.7463,0.728;0.16667,6.265,0.728;0.22222,6.587,0.728;0.27778,6.801,0.728;0.33333,6.9485,0.728;0.38889,7.0521,0.728;0.44444,7.1255,0.728;0.5,7.1774,0.728;0.55556,7.2139,0.728;0.61111,7.2392,0.728;0.66667,7.2562,0.728;0.72222,7.2671,0.728;0.77778,7.2738,0.728;0.83333,7.2776,0.728;0.88889,7.2793,0.728;0.94444,7.2799,0.728;1,7.28,0.728",
"0.00182,0.00182",
"119137465326577",
"0,6.2759,0.50207;0.055556,6.2759,0.50207;0.11111,6.2759,0.50207;0.16667,6.2759,0.50207;0.22222,6.2759,0.50207;0.27778,6.2759,0.50207;0.33333,6.2759,0.50207;0.38889,6.2759,0.50207;0.44444,6.2759,0.50207;0.5,6.2759,0.50207;0.55556,6.2759,0.50207;0.61111,6.2759,0.50207;0.66667,6.2759,0.50207;0.72222,6.2759,0.50207;0.77778,6.2759,0.50207;0.83333,6.2759,0.50207;0.88889,6.2759,0.50207;0.94444,6.2759,0.50207;1,6.2759,0.50207",
"86661686280797",
"2.7,3",
"0,12.285;1,0",
"0,0;0.055556,7.163,0.728;0.11111,8.6194,0.728;0.16667,9.3976,0.728;0.22222,9.8806,0.728;0.27778,10.202,0.728;0.33333,10.423,0.728;0.38889,10.578,0.728;0.44444,10.688,0.728;0.5,10.766,0.728;0.55556,10.821,0.728;0.61111,10.859,0.728;0.66667,10.884,0.728;0.72222,10.901,0.728;0.77778,10.911,0.728;0.83333,10.916,0.728;0.88889,10.919,0.728;0.94444,10.92,0.728;1,10.92,0.728",
"0,0;0.055556,5.9692,0.728;0.11111,7.1828,0.728;0.16667,7.8313,0.728;0.22222,8.2338,0.728;0.27778,8.5013,0.728;0.33333,8.6856,0.728;0.38889,8.8151,0.728;0.44444,8.9069,0.728;0.5,8.9718,0.728;0.55556,9.0174,0.728;0.61111,9.049,0.728;0.66667,9.0702,0.728;0.72222,9.0839,0.728;0.77778,9.0923,0.728;0.83333,9.097,0.728;0.88889,9.0991,0.728;0.94444,9.0999,0.728;1,9.1,0.728",
"0,1;0.20574,0.3375;0.77681,0.54375;1,1",
"0,0.33333,0.43529,1;1,0.33333,0.43529,1",
"0,0.50207,0.062759;1,0.50207,0.062759",
"5.0207,6.2759",
"0,1;0.21945,0;0.78678,0.35;1,1",
"0,0;0.055556,4.1167,0.50207;0.11111,4.9537,0.50207;0.16667,5.4009,0.50207;0.22222,5.6785,0.50207;0.27778,5.863,0.50207;0.33333,5.9901,0.50207;0.38889,6.0794,0.50207;0.44444,6.1427,0.50207;0.5,6.1875,0.50207;0.55556,6.2189,0.50207;0.61111,6.2407,0.50207;0.66667,6.2553,0.50207;0.72222,6.2648,0.50207;0.77778,6.2706,0.50207;0.83333,6.2738,0.50207;0.88889,6.2753,0.50207;0.94444,6.2758,0.50207;1,6.2759,0.50207",
"0.0012552,0.0012552",
"1.05",
"0,0.39608,0.58824,1;1,0.39608,0.58824,1",
"0.6,0.7",
"0,1;0.32793,0.09375;0.8217,0.275;1,1",
"0,3.5,0.4;0.1,3.5,0.4;0.2,3.5,0.4;0.3,3.5,0.4;0.4,3.5,0.4;0.5,3.5,0.4;0.6,3.5,0.4;0.7,3.5,0.4;0.8,3.5,0.4;0.9,3.5,0.4;1,3.5,0.4;1,3.5,0.4",
"0,0.39608,0.57647,1;1,0.39608,0.57647,1",
"0,1.5;0.499,2;1,1.5",
"0,-0.2;1,-0.2",
"0,1;0.29925,0;0.77431,0.1375;1,1",
"0,1.89,0",
"0,0.34902,0.50196,1;1,0.34902,0.50196,1",
"0,5,0.4;0.1,5,0.4;0.2,5,0.4;0.3,5,0.4;0.4,5,0.4;0.5,5,0.4;0.6,5,0.4;0.7,5,0.4;0.8,5,0.4;0.9,5,0.4;1,5,0.4;1,5,0.4",
"0,1;0.23067,0.3125;0.81421,0.5625;1,1",
"0,0;0.1,1.9381,1;0.2,3.7654,1;0.3,5.4695,1;0.4,7.0349,1;0.5,8.4426,1;0.6,9.6682,1;0.7,10.68,1;0.8,11.437,1;0.9,11.885,1;1,12,1;1,12,1",
"0,0.32157,0.46667,1;1,0.32157,0.46667,1",
"0,0;0.1,1.4536,1;0.2,2.8241,1;0.3,4.1021,1;0.4,5.2762,1;0.5,6.3319,1;0.6,7.2512,1;0.7,8.0102,1;0.8,8.5776,1;0.9,8.9141,1;1,9,1;1,9,1",
"0,0.31373,0.46275,1;1,0.31373,0.46275,1",
"0,0.39608,0.63922,1;1,0.39608,0.63922,1",
"0,0.31373,0.52941,1;1,0.31373,0.52941,1",
"0,0;0.1,2.0996,1;0.2,4.0792,1;0.3,5.9252,1;0.4,7.6211,1;0.5,9.1461,1;0.6,10.474,1;0.7,11.57,1;0.8,12.39,1;0.9,12.876,1;1,13,1;1,13,1",
"0,0;0.1,1.7766,0.4;0.2,3.4516,0.4;0.3,5.0137,0.4;0.4,6.4486,0.4;0.5,7.739,0.4;0.6,8.8626,0.4;0.7,9.7902,0.4;0.8,10.484,0.4;0.9,10.895,0.4;1,11,0.4;1,11,0.4",
"0,0.34118,0.46274,1;1,0.34118,0.46274,1",
"0,0;0.1,1.2436,1;0.2,2.4161,1;0.3,3.5096,1;0.4,4.514,1;0.5,5.4173,1;0.6,6.2038,1;0.7,6.8532,1;0.8,7.3386,1;0.9,7.6265,1;1,7.7,1;1,7.7,1",
"0,1;0.21446,1;0.40898,0.36875;0.78304,0.25;1,1",
"15124481454",
"0,0.32157,0.41176,1;1,0.32157,0.41176,1",
"1.6,1.9",
"0,1,0.16863,0.16863;1,1,0.16863,0.16863",
"0,1;0.23691,0.5625;0.84165,0.79375,0.0375;1,1",
"106880439890999",
"0,1,0.30588,0.30588;1,1,0.30588,0.30588",
"0,2,0.3;0.76559,1.5625,0.3;1,0",
"18446116015",
"0,1,0.31373,0.31373;1,1,0.31373,0.31373",
"0,0;0.1,2.5608;0.2,3.9404;0.3,4.8751;0.4,5.5524;0.5,6.0544;0.6,6.4254;0.7,6.6917;0.8,6.8702;0.9,6.971;1,7;1,7",
"0,1;0.25935,0;0.81047,0.2625;1,1",
"17388366674",
"0,0;0.1,2.5206,0.6;0.2,3.9059,0.6;0.3,4.8489,0.6;0.4,5.5337,0.6;0.5,6.042,0.6;0.6,6.4178,0.6;0.7,6.6877,0.6;0.8,6.8686,0.6;0.9,6.9707,0.6;1,7,0.6;1,7,0.6",
"0,1,0.34118,0.34118;1,1,0.34118,0.34118",
"1.2,1.2",
"0,0;0.1,3.6009,0.6;0.2,5.5798,0.6;0.3,6.9269,0.6;0.4,7.9053,0.6;0.5,8.6314,0.6;0.6,9.1682,0.6;0.7,9.5538,0.6;0.8,9.8123,0.6;0.9,9.9581,0.6;1,10,0.6;1,10,0.6",
"14159634300",
"0,1;0.094763,0;0.33292,0;0.61596,0;1,1",
"8089421301",
"0,1;0.11845,0.45;0.25436,0.44375;0.40648,0.49375;1,1",
"18",
"8089467613",
"0,0.67843,0.67843,0.67843;1,0.67843,0.67843,0.67843",
"0,1;0.36454,0.48125;0.85893,0.64375;1,1",
"0,3,1.5;1,3,1.5",
"0,1,0.41569,0.023529;1,1,0.41569,0.023529",
"0,0;0.1,0.55394,0.55394;0.2,1.0803,0.7;0.3,1.6087,0.7;0.4,2.1561,0.7;0.5,2.7369,0.7;0.6,3.3663,0.7;0.7,4.0638,0.7;0.8,4.8586,0.7;0.9,5.8011,0.7;1,7,0.7;1,7,0.7",
"13992190852",
"126057477044712",
"0,0;0.1,0.79135,0.7;0.2,1.5433,0.7;0.3,2.2981,0.7;0.4,3.0802,0.7;0.5,3.9099,0.7;0.6,4.809,0.7;0.7,5.8055,0.7;0.8,6.9408,0.7;0.9,8.2873,0.7;1,10,0.7;1,10,0.7",
"16850891267",
"0,0;0.1,0.71221,0.7;0.2,1.389,0.7;0.3,2.0683,0.7;0.4,2.7721,0.7;0.5,3.5189,0.7;0.6,4.3281,0.7;0.7,5.2249,0.7;0.8,6.2467,0.7;0.9,7.4585,0.7;1,9,0.7;1,9,0.7",
"110549281481684",
"0,0.40784,0.22353,0;1,0.40784,0.22353,0",
"15441247020",
"0,1,0.57647,0.090196;1,1,0.57647,0.090196",
"16645592721",
"0,1,0.50196,0.094118;1,1,0.50196,0.094118",
"0,0;0.1,0.30882,0.30882;0.2,0.60612,0.60612;0.3,0.90694,0.66667;0.4,1.2202,0.66667;0.5,1.5536,0.66667;0.6,1.9153,0.66667;0.7,2.3164,0.66667;0.8,2.7731,0.66667;0.9,3.3138,0.66667;1,4,0.66667;1,4,0.66667",
"0,1;0.201,0.2;0.49688,0;0.79526,0.1875;1,1",
"100300862060592",
"0,1,0.59216,0.12941;1,1,0.59216,0.12941",
"0,1;0.25718,0.09375;0.49688,0;0.72659,0.13125;1,1",
"0,1;0.21099,0.175;0.49688,0;0.78901,0.1375;1,1",
"0,0.49412,1,0.27451;1,0.49412,1,0.27451",
"0,2.5,0.3;0.1,2.5,0.3;0.2,2.5,0.3;0.3,2.5,0.3;0.4,2.5,0.3;0.5,2.5,0.3;0.6,2.5,0.3;0.7,2.5,0.3;0.8,2.5,0.3;0.9,2.5,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.2606,0.5;0.83042,0.6625;1,1",
"0,0.33725,0.65098,0.18039;1,0.33725,0.65098,0.18039",
"0,0.4902,1,0.21569;1,0.4902,1,0.21569",
"0,1,0.36471,0.36471;1,1,0.36471,0.36471",
"0,1,0.34902,0.34902;1,1,0.34902,0.34902",
"0,1;0.50826,1.5847;1,1",
"0,1;0.20599,0;0.49563,0;0.86891,0.35625;1,1",
"0,0.21569,1,0.094118;1,0.21569,1,0.094118",
"0,1;0.32459,0;0.80025,0.3375;1,1",
"0,1,0.6,0.31373;1,1,0.6,0.31373",
"0,0;0.501,2,0.2;0.753,0.765,0.2;1,0",
"0,1;0.32085,0;1,1",
"0,1,0.46667,0.21961;1,1,0.46667,0.21961",
"0,1;0.21598,0;0.79526,0.325;1,1",
"0,0.1451,1,0.24314;1,0.1451,1,0.24314",
"0,1,0.4902,0.07451;1,1,0.4902,0.07451",
"0,1;0.35705,0;1,1",
"0,0.32549,1,0.20784;1,0.32549,1,0.20784",
"0,1,0.54118,0.078431;1,1,0.54118,0.078431",
"0,0;0.1,0.54043,0.54043;0.2,1.0607,1.0607;0.3,1.5871,1.5871;0.4,2.1354,2;0.5,2.7188,2;0.6,3.3519,2;0.7,4.0537,2;0.8,4.8529,2;0.9,5.7992,2;1,7,2;1,7,2",
"124639363561288",
"0,0.4549,1,0.30588;1,0.4549,1,0.30588",
"113551859277042",
"0,0.33333,1,0.25882;1,0.33333,1,0.25882",
"14995083532",
"0,1;0.12235,0;0.82272,0.1;1,1",
"0,1,0.56863,0.13725;1,1,0.56863,0.13725",
"0.66",
"13712011229",
"0,0.8902,0.27843,1;1,0.8902,0.27843,1",
"0,1;0.13716,0.13125;0.77182,0.46875;1,1",
"0,0.85;1,0.85",
"0,1.1;1,1.1",
"0,1,0.80392,0.3098;1,1,0.80392,0.3098",
"0,0;0.1,1.279,0.4;0.2,1.8332,0.4;0.3,2.1953,0.4;0.4,2.4536,0.4;0.5,2.6435,0.4;0.6,2.7832,0.4;0.7,2.8834,0.4;0.8,2.9506,0.4;0.9,2.9888,0.4;1,3,0.4;1,3,0.4",
"0,1;0.16334,0.10625;0.86658,0.4;1,1",
"16879962690",
"0,0.7098,0.23922,1;1,0.7098,0.23922,1",
"0,3,0.3;0.1,3.15,0.3;0.2,3.3,0.3;0.3,3.45,0.3;0.4,3.6,0.3;0.5,3.75,0.3;0.6,3.9,0.3;0.7,4.05,0.3;0.8,4.2,0.3;0.9,4.35,0.3;1,4.5,0.3;1,4.5,0.3",
"0,1;0.16958,0.29375;0.86035,0.5625;1,1",
"0,1,0.76471,0.21569;1,1,0.76471,0.21569",
"0,1;0.15212,0.00625;0.80923,0.4375;1,1",
"0,0.68627,0.25098,1;1,0.68627,0.25098,1",
"0,0.66275,0.18824,1;1,0.66275,0.18824,1",
"0,1,0.80784,0.22745;1,1,0.80784,0.22745",
"0,1,0.8,0.29412;1,1,0.8,0.29412",
"0,1,0.76471,0.17255;1,1,0.76471,0.17255",
"0,1;0.10474,0.275;0.80424,0.23125;1,1",
"0,0.71765,0.25882,1;1,0.71765,0.25882,1",
"0,0.74118,0.22353,1;1,0.74118,0.22353,1",
"0,1;0.37703,0;0.75655,0.18125;1,1",
"0,1,0.33725,0.07451;1,1,0.33725,0.07451",
"0,1;0.50062,0;0.8377,0.325;1,1",
"0,1,0.078431,0.078431;1,1,0.078431,0.078431",
"0,1;0.10362,0;0.75156,0.19375;1,1",
"0,1,0.23529,0;1,1,0.23529,0",
"0,1,0.28235,0;1,1,0.28235,0",
"0,1,0.32941,0.019608;1,1,0.32941,0.019608",
"0,0;0.1,0.91711,0.71175;0.2,1.7822,0.71175;0.3,2.5894,0.71175;0.4,3.3315,0.71175;0.5,3.9994,0.71175;0.6,4.5816,0.71175;0.7,5.0631,0.71175;0.8,5.4239,0.71175;0.9,5.6388,0.71175;1,5.694,0.71175;1,5.694,0.71175",
"0,0;0.1,1.1275,0.5;0.2,2.191,0.5;0.3,3.1833,0.5;0.4,4.0956,0.5;0.5,4.9167,0.5;0.6,5.6325,0.5;0.7,6.2244,0.5;0.8,6.668,0.5;0.9,6.9321,0.5;1,7,0.5;1,7,0.5",
"0,1,0.31765,0;1,1,0.31765,0",
"0,0;0.1,0.70869,0.5;0.2,1.3772,0.5;0.3,2.001,0.5;0.4,2.5744,0.5;0.5,3.0905,0.5;0.6,3.5404,0.5;0.7,3.9125,0.5;0.8,4.1913,0.5;0.9,4.3573,0.5;1,4.4,0.5;1,4.4,0.5",
"0,0;0.1,2.957,0.4375;0.2,3.53,0.4375;0.3,3.8041,0.4375;0.4,3.9515,0.4375;0.5,4.0329,0.4375;0.6,4.077,0.4375;0.7,4.0992,0.4375;0.8,4.109,0.4375;0.9,4.1121,0.4375;1,4.1125,0.4375;1,4.1125,0.4375",
"0.0007,0.0007",
"0,1,0.36863,0;1,1,0.36863,0",
"0,0;0.1,3.1458,0.4375;0.2,3.7553,0.4375;0.3,4.047,0.4375;0.4,4.2037,0.4375;0.5,4.2903,0.4375;0.6,4.3372,0.4375;0.7,4.3609,0.4375;0.8,4.3712,0.4375;0.9,4.3746,0.4375;1,4.375,0.4375;1,4.375,0.4375",
"0,0;0.1,2.8761,0.5;0.2,3.4334,0.5;0.3,3.7001,0.5;0.4,3.8434,0.5;0.5,3.9226,0.5;0.6,3.9654,0.5;0.7,3.9871,0.5;0.8,3.9966,0.5;0.9,3.9996,0.5;1,4,0.5;1,4,0.5",
"16511719438",
"0,0;0.1,3.5951,0.5;0.2,4.2918,0.5;0.3,4.6251,0.5;0.4,4.8042,0.5;0.5,4.9032,0.5;0.6,4.9568,0.5;0.7,4.9839,0.5;0.8,4.9957,0.5;0.9,4.9995,0.5;1,5,0.5;1,5,0.5",
"0,0.0065421,0",
"0,7;1,0",
"0.001015,0.001015",
"0,0;0.1,2.5885,0.5;0.2,3.0901,0.5;0.3,3.3301,0.5;0.4,3.4591,0.5;0.5,3.5303,0.5;0.6,3.5689,0.5;0.7,3.5884,0.5;0.8,3.5969,0.5;0.9,3.5997,0.5;1,3.6,0.5;1,3.6,0.5",
"0,1,0.46667,0;1,1,0.46667,0",
"0,0;0.493,10;1,0",
"0,1,0.38824,0.14902;1,1,0.38824,0.14902",
"0,1,0.41569,0;1,1,0.41569,0",
"0,0.33333,0.094118,0;1,0.33333,0.094118,0",
"0,1,0.59608,0.031373;1,1,0.59608,0.031373",
"0,0.98431,1,0.058824;1,0.98431,1,0.058824",
"0,1,1,0.054902;1,1,1,0.054902",
"400,400",
"0,1.6667;1,1.6667",
"0,1;0.48939,0;1,1",
"0,1,0.97647,0.33333;1,1,0.97647,0.33333",
"0,1,0.63137,0.20784;1,1,0.63137,0.20784",
"0,0;0.1,2.5569,0.8;0.2,4.1657,0.8;0.3,5.3076,0.8;0.4,6.1543,0.8;0.5,6.7902,0.8;0.6,7.2639,0.8;0.7,7.6056,0.8;0.8,7.8347,0.8;0.9,7.9636,0.8;1,8,0.8;1,8,0.8",
"0,1,0.51373,0.16863;1,1,0.51373,0.16863",
"0,0;0.168,3.31,0.4;0.61222,1.0625;0.8591,0.25;1,0",
"0,0.1451,0.81569,1;1,0.1451,0.81569,1",
"0,0;0.1,0.30882;0.2,0.60612;0.3,0.90694;0.4,1.2202;0.5,1.5536;0.6,1.9153;0.7,2.3164;0.8,2.7731;0.9,3.3138;1,4;1,4",
"0,1;0.14607,0;0.50437,0;1,1",
"0,0,1;1,0,1",
"0,0.23529,0.96078,1;1,0.23529,0.96078,1",
"1000,1000",
"0,0.20784,0.78824,1;1,0.20784,0.78824,1",
"0,0;0.322,0.675,0.1;0.702,-0.675,0.1;1,0",
"0,0.18824,0.78431,1;1,0.18824,0.78431,1",
"0,0,0.5;1,0,0.5",
"138353277257048",
"0,0.21569,0.76471,1;1,0.21569,0.76471,1",
"0,1.3,0.3;1,1.3,0.3",
"0,0.22353,0.75294,1;1,0.22353,0.75294,1",
"0,0;0.1,1.7248,1.7248;0.2,3.3853,3.1915;0.3,5.0654,3.1915;0.4,6.815,3.1915;0.5,8.6769,3.1915;0.6,10.697,3.1915;0.7,12.937,3.1915;0.8,15.488,3.1915;0.9,18.508,3.1915;1,22.34,3.1915;1,22.34,3.1915",
"0.0031915,0.0031915",
"0,0.38431,0.86667,1;1,0.38431,0.86667,1",
"0,0;0.1,0.86239,0.86239;0.2,1.6926,1.6926;0.3,2.5327,2.5327;0.4,3.4075,3.1915;0.5,4.3384,3.1915;0.6,5.3487,3.1915;0.7,6.4687,3.1915;0.8,7.744,3.1915;0.9,9.2541,3.1915;1,11.17,3.1915;1,11.17,3.1915",
"0,0.95745;1,0.95745",
"63.83,63.83",
"0,1;0.3221,0;0.78027,0.3625;1,1",
"0,0;0.1,0.98559,0.98559;0.2,1.9344,1.9344;0.3,2.8945,2.8945;0.4,3.8943,3.1915;0.5,4.9582,3.1915;0.6,6.1128,3.1915;0.7,7.3928,3.1915;0.8,8.8503,3.1915;0.9,10.576,3.1915;1,12.766,3.1915;1,12.766,3.1915",
"104933213624042",
"0,0.41569,0.71765,1;1,0.41569,0.71765,1",
"0,1.5957;1,1.5957",
"0,0.4,0.83922,1;1,0.4,0.83922,1",
"0,15.957;1,15.957",
"0,0;0.88889,0.38125;1,1",
"13771935078",
"15923930072",
"13771592635",
"16924841797",
"0,0.41569,1,0.48235;1,0.41569,1,0.48235",
"14279114116",
"0,0;0.33747,0;0.45041,1.0929;0.61846,0;1,0",
"0,0.38431,1,0.4549;1,0.38431,1,0.4549",
"10,12",
"0,0,0.2;1,0,0.1",
"0,1;0.38577,0;0.8402,0.2875;1,1",
"0,0.39608,1,0.38431;1,0.39608,1,0.38431",
"0,3;0.696,3;1,3.8",
"11999300014",
"3.5,3.5",
"-30,-30",
"0,1.5;0.8,1.5;1,2.5",
"0,0.98824,1,0.40392;1,0.98824,1,0.40392",
"0,1,1,0.42353;1,1,1,0.42353",
"0,1;0.15231,0;0.79276,0.28125;1,1",
"120989529108609",
"0,0.9451,1,0.45098;1,0.9451,1,0.45098",
"0,1.1,0.2;1,1.1,0.2",
"0,0.96863,1,0.33333;1,0.96863,1,0.33333",
"0,2;0.8,2;1,3",
"0,0.94902,1,0.4902;1,0.94902,1,0.4902",
"0,0;0.1,0.71242;0.2,1.3923;0.3,2.0771;0.4,2.7882;0.5,3.5427;0.6,4.3595;0.7,5.2621;0.8,6.2856;0.9,7.49;1,9;1,9",
"0,1;0.39451,0;1,1",
"17000866857",
"12,14",
"0,1;0.43196,0.58125;0.82647,0.79375;1,1",
"0,0;0.1,1.1082,1.1082;0.2,2.1658,2;0.3,3.2311,2;0.4,4.3371,2;0.5,5.5109,2;0.6,6.7814,2;0.7,8.1854,2;0.8,9.7776,2;0.9,11.651,2;1,14,2;1,14,2",
"0,0;0.1,0.47494;0.2,0.9282;0.3,1.3848;0.4,1.8588;0.5,2.3618;0.6,2.9063;0.7,3.508;0.8,4.1904;0.9,4.9933;1,6;1,6",
"0,0;0.1,0.23747;0.2,0.4641;0.3,0.69238;0.4,0.92939;0.5,1.1809;0.6,1.4532;0.7,1.754;0.8,2.0952;0.9,2.4967;1,3;1,3",
"0,2.5;0.8,2.5;1,3.5",
"0,0;0.1,0.63326,0.63326;0.2,1.2376,1;0.3,1.8464,1;0.4,2.4784,1;0.5,3.1491,1;0.6,3.8751,1;0.7,4.6774,1;0.8,5.5872,1;0.9,6.6578,1;1,8,1;1,8,1",
"0,1;0.41199,0;0.83146,0.28125;1,1",
"0,1,0.28627,0.28627;1,1,0.28627,0.28627",
"0,0;0.1,0.39579,0.39579;0.2,0.7735,0.7735;0.3,1.154,1;0.4,1.549,1;0.5,1.9682,1;0.6,2.4219,1;0.7,2.9234,1;0.8,3.492,1;0.9,4.1611,1;1,5,1;1,5,1",
"0,1;0.39825,0;0.83895,0.4375;1,1",
"15433074325",
"0,1;0.40325,0.70625;0.83396,0.8125;1,1",
"0,0.52549,0.77255,1;1,0.52549,0.77255,1",
"0,0;0.523,1,0.2;1,0",
"0,-3;0.50623,1.3125;1,-1.125",
"0,0.48627,0.79608,1;1,0.48627,0.79608,1",
"0,1;0.40824,0.625;0.80524,0.775;1,1",
"0,0;0.1,0.26763,0.26763;0.2,0.52509,0.3;0.3,0.78537,0.3;0.4,1.0559,0.3;0.5,1.3429,0.3;0.6,1.6531,0.3;0.7,1.9951,0.3;0.8,2.3817,0.3;0.9,2.8347,0.3;1,3.4,0.3;1,3.4,0.3",
"0,1;0.37328,0.63125;0.74532,0.80625;1,1",
"81762212510392",
"0,0.44706,0.78039,1;1,0.44706,0.78039,1",
"0.5,0.6",
"0,0;0.397,0.4125;0.82022,0.55625;1,1",
"15502008509",
"0,0;0.507,4,0.5;1,0",
"0,1;0.397,0.4125;0.82022,0.55625;1,1",
"98859125777365",
"0,0.90196,0.41176,1;1,0.90196,0.41176,1",
"14765899912",
"132049320741473",
"0,0.91373,0.43529,1;1,0.91373,0.43529,1",
"0,0;0.1,0.42462,0.42462;0.2,0.83342,0.5;0.3,1.247,0.5;0.4,1.6778,0.5;0.5,2.1362,0.5;0.6,2.6336,0.5;0.7,3.1851,0.5;0.8,3.813,0.5;0.9,4.5565,0.5;1,5.5,0.5;1,5.5,0.5",
"-0.62",
"0,0;0.1,0.20078,0.20078;0.2,0.79693,0.79693;0.3,1.7546,1;0.4,2.9993,1;0.5,4.4124,1;0.6,5.8427,1;0.7,7.1319,1;0.8,8.1434,1;0.9,8.7826,1;1,9,1;1,9,1",
"0,1;0.3995,0;0.91511,0.5625;1,1",
"0,0;0.1,0.15616,0.15616;0.2,0.61984,0.61984;0.3,1.3647,1;0.4,2.3328,1;0.5,3.4318,1;0.6,4.5443,1;0.7,5.547,1;0.8,6.3338,1;0.9,6.8309,1;1,7,1;1,7,1",
"14129982189",
"0,1,0,0.98431;1,1,0,0.98431",
"0,9;0.1,9;0.2,9;0.3,9;0.4,9;0.5,9;0.6,9;0.7,9;0.8,9;0.9,9;1,9;1,9",
"118558273816607",
"0,0.69412,0,0.7451;1,0.69412,0,0.7451",
"0,0;0.1,0.17847,0.17847;0.2,0.70838,0.70838;0.3,1.5597,1;0.4,2.666,1;0.5,3.9221,1;0.6,5.1935,1;0.7,6.3394,1;0.8,7.2386,1;0.9,7.8067,1;1,8,1;1,8,1",
"0,1,0,1;1,1,0,1",
"0,1.6;1,1.6",
"0,1;0.11236,0;0.40824,0.15625;0.90137,0.24375;1,1",
"71064277488085",
"0,0;0.1,0.044618;0.2,0.1771;0.3,0.38992;0.4,0.6665;0.5,0.98052;0.6,1.2984;0.7,1.5849;0.8,1.8096;0.9,1.9517;1,2;1,2",
"0,1;0.23096,0;1,1",
"0,1,0,0.94902;1,1,0,0.94902",
"135489336329641",
"0,0;0.1,0.22309,0.22309;0.2,0.88548,0.88548;0.3,1.9496,1;0.4,3.3325,1;0.5,4.9026,1;0.6,6.4919,1;0.7,7.9243,1;0.8,9.0482,1;0.9,9.7584,1;1,10,1;1,10,1",
"0,0.1875;0.5,1.5;1,-0.0375",
"0,0.58431,0.0039216,1;1,0.58431,0.0039216,1",
"0,2.2404;0.27273,1.0929,0.1875;0.60193,2.1858;0.75207,1.5847;0.87879,2.623;1,1.8579",
"0,180",
"0,0.4;0.20449,0.0375;0.46633,1.725;0.69327,-0.075;0.87032,1.425;1,0.9",
"http://www.roblox.com/asset/?id=1195495135",
"-3.15",
"0,0,1;0.1,1.5036,1;0.2,2.9323,1;0.3,4.3664,1;0.4,5.8523,1;0.5,7.4288,1;0.6,9.1371,1;0.7,11.03,1;0.8,13.188,1;0.9,15.746,1;1,19,1;1,19,1",
"0,0.58431,0,1;1,0.58431,0,1",
"0,0,1;0.1,0.94962,1;0.2,1.852,1;0.3,2.7577,1;0.4,3.6962,1;0.5,4.6919,1;0.6,5.7708,1;0.7,6.9666,1;0.8,8.329,1;0.9,9.9447,1;1,12,1;1,12,1",
"-3.7",
"0,0.70196,0,1;1,0.70196,0,1",
"0,0;0.15212,-0.75;0.39651,1.5375;0.64963,-0.6375;0.83541,1.1625;1,0",
"-2.6",
"15826927544",
"-2.75",
"-3.4",
"17426863133",
"-2.8",
"http://www.roblox.com/asset/?id=12800312594",
"-3.2",
"0,0;0.15337,-1.875;0.37282,-0.4875;0.59975,-1.9875;0.83292,-0.3375;1,0",
"137012881677881",
"0,0;0.1,2.3624,0.9;0.2,3.9677,0.9;0.3,5.1439,0.9;0.4,6.0315,0.9;0.5,6.7054,0.9;0.6,7.2109,0.9;0.7,7.5772,0.9;0.8,7.8233,0.9;0.9,7.9614,0.9;1,8,0.9;1,8,0.9",
"0,0;0.1,1.7718,0.9;0.2,2.9758,0.9;0.3,3.858,0.9;0.4,4.5236,0.9;0.5,5.029,0.9;0.6,5.4082,0.9;0.7,5.6829,0.9;0.8,5.8675,0.9;0.9,5.971,0.9;1,6,0.9;1,6,0.9",
"0,0.34902,1,0.39216;1,0.34902,1,0.39216",
"0,0.2,0.05;0.1,0.2,0.05;0.2,0.2,0.05;0.3,0.2,0.05;0.4,0.2,0.05;0.5,0.2,0.05;0.6,0.2,0.05;0.7,0.2,0.05;0.8,0.2,0.05;0.9,0.2,0.05;1,0.2,0.05;1,0.2,0.05",
"0,1;0.49189,0;0.76779,0.29375;1,1",
"140690038289762",
"0,0.36078,1,0.43529;1,0.36078,1,0.43529",
"0,0.3,0.1;0.1,0.3,0.1;0.2,0.3,0.1;0.3,0.3,0.1;0.4,0.3,0.1;0.5,0.3,0.1;0.6,0.3,0.1;0.7,0.3,0.1;0.8,0.3,0.1;0.9,0.3,0.1;1,0.3,0.1;1,0.3,0.1",
"18953046994",
"0,0;0.1,0.28887,0.28887;0.2,0.55844,0.5;0.3,0.82629,0.5;0.4,1.102,0.5;0.5,1.3932,0.5;0.6,1.7076,0.5;0.7,2.0548,0.5;0.8,2.4491,0.5;0.9,2.9143,0.5;1,3.5,0.5;1,3.5,0.5",
"-0.54",
"0,3.5,0.5;0.1,3.5,0.5;0.2,3.5,0.5;0.3,3.5,0.5;0.4,3.5,0.5;0.5,3.5,0.5;0.6,3.5,0.5;0.7,3.5,0.5;0.8,3.5,0.5;0.9,3.5,0.5;1,3.5,0.5;1,3.5,0.5",
"0,1;0.19226,1;0.58677,0;1,1",
"129229303851022",
"13989966715",
"0,0.40392,1,0.42353;1,0.40392,1,0.42353",
"0,0;0.1,0.37141,0.37141;0.2,0.71799,0.5;0.3,1.0624,0.5;0.4,1.4169,0.5;0.5,1.7912,0.5;0.6,2.1954,0.5;0.7,2.6419,0.5;0.8,3.1489,0.5;0.9,3.7469,0.5;1,4.5,0.5;1,4.5,0.5",
"122396493002059",
"0,0;0.1,0.34554,0.34554;0.2,0.66338,0.5;0.3,0.97565,0.5;0.4,1.2942,0.5;0.5,1.6279,0.5;0.6,1.9859,0.5;0.7,2.3792,0.5;0.8,2.8235,0.5;0.9,3.3454,0.5;1,4,0.5;1,4,0.5",
"0,0.36471,1,0.40784;1,0.36471,1,0.40784",
"0.3,0.4",
"0,0.8,0.2;0.1,0.8,0.2;0.2,1,0.2;0.3,0.8,0.2;0.4,1,0.2;0.5,0.8,0.2;0.6,1,0.2;0.7,0.8,0.2;0.8,1,0.2;0.9,0.8,0.2;1,0.8,0.2;1,0.8,0.2",
"0,-0.3;0.249,-0.6;0.51621,-0.3375;0.729,-0.6;1,-0.3",
"0,1;0.28464,0;0.76904,0;1,1",
"109177800801971",
"0,0.5,0.1;0.1,0.5,0.1;0.2,0.7,0.1;0.3,0.5,0.1;0.4,0.7,0.1;0.5,0.5,0.1;0.6,0.7,0.1;0.7,0.5,0.1;0.8,0.7,0.1;0.9,0.5,0.1;1,0.5,0.1;1,0.5,0.1",
"0,0.5451,0.70588,1;1,0.5451,0.70588,1",
"5.5,5.5",
"0,0;0.1,0.37314;0.2,1.4499;0.3,3.1251;0.4,5.2362;0.5,7.5717;0.6,9.8938;0.7,11.97;0.8,13.601;0.9,14.642;1,15;1,15",
"0,1;0.50062,0;0.84644,0.33125;1,1",
"0,0;0.1,0.38602,0.38602;0.2,0.75766,0.75766;0.3,1.1337,1;0.4,1.5253,1;0.5,1.942,1;0.6,2.3942,1;0.7,2.8955,1;0.8,3.4664,1;0.9,4.1423,1;1,5,1;1,5,1",
"0,1;0.49813,0.7;1,1",
"0,0.53725,0.7451,1;1,0.53725,0.7451,1",
"0,0;0.5,5.0273;1,0",
"0,0;0.1,1.1503,0.5;0.2,1.7329,0.5;0.3,2.1224,0.5;0.4,2.403,0.5;0.5,2.6103,0.5;0.6,2.7631,0.5;0.7,2.8728,0.5;0.8,2.9464,0.5;0.9,2.988,0.5;1,3,0.5;1,3,0.5",
"0,1;0.26683,0.73125;0.82668,0.8375;1,1",
"0,1;0.2419,0;0.82544,0.475;1,1",
"0,1;0.19701,0;0.82544,0.41875;1,1",
"0,0;0.1,1.1812,0.5;0.2,1.9839,0.5;0.3,2.572,0.5;0.4,3.0157,0.5;0.5,3.3527,0.5;0.6,3.6055,0.5;0.7,3.7886,0.5;0.8,3.9116,0.5;0.9,3.9807,0.5;1,4,0.5;1,4,0.5",
"133854801549883",
"0,0.4,0.4,0.4;1,0.4,0.4,0.4",
"0,0;0.1,0.94962;0.2,1.852;0.3,2.7577;0.4,3.6962;0.5,4.6919;0.6,5.7708;0.7,6.9666;0.8,8.329;0.9,9.9447;1,12;1,12",
"0,1;0.29838,0.075;1,1",
"111209754502342",
"0,13;0.1,13;0.2,13;0.3,13;0.4,13;0.5,13;0.6,13;0.7,13;0.8,13;0.9,13;1,13;1,13",
"95220207135648",
"0,0,1;0.1,0.22388,1;0.2,0.86997,1;0.3,1.8751,1;0.4,3.1417,1;0.5,4.543,1;0.6,5.9363,1;0.7,7.182,1;0.8,8.1608,1;0.9,8.785,1;1,9,1;1,9,1",
"0,0;0.1,1.187;0.2,2.315;0.3,3.4471;0.4,4.6202;0.5,5.8648;0.6,7.2135;0.7,8.7082;0.8,10.411;0.9,12.431;1,15;1,15",
"0,1;0.098627,0.0625;0.29838,0.075;0.81523,0.25625;1,1",
"0,0;0.1,1.4244;0.2,2.778;0.3,4.1365;0.4,5.5443;0.5,7.0378;0.6,8.6562;0.7,10.45;0.8,12.493;0.9,14.917;1,18;1,18",
"0,0,1;0.1,0.17413,1;0.2,0.67664,1;0.3,1.4584,1;0.4,2.4436,1;0.5,3.5334,1;0.6,4.6171,1;0.7,5.586,1;0.8,6.3473,1;0.9,6.8328,1;1,7,1;1,7,1",
"0,1;0.30212,0;1,1",
"-2.7",
"16511716188",
"0,0.89804,0.89804,0.89804;1,0.89804,0.89804,0.89804",
"0,0,1;0.1,0.29851,1;0.2,1.16,1;0.3,2.5001,1;0.4,4.1889,1;0.5,6.0573,1;0.6,7.9151,1;0.7,9.576,1;0.8,10.881,1;0.9,11.713,1;1,12,1;1,12,1",
"0,1;0.30212,0;0.81648,0.1125;1,1",
"0,0.81569,0.81569,0.81569;1,0.81569,0.81569,0.81569",
"0,0.81569,0.1451,1;1,0.81569,0.1451,1",
"0,0;0.1,3.0621,0.8;0.2,5.0757,0.8;0.3,6.5294,0.8;0.4,7.6167,0.8;0.5,8.4374,0.8;0.6,9.0502,0.8;0.7,9.4924,0.8;0.8,9.7885,0.8;0.9,9.954,0.8;1,10,0.8;1,10,0.8",
"0,1;0.13965,0;0.80299,0.71875;1,1",
"107419055189421",
"0,10,0.8;0.1,6.9379,0.8;0.2,4.9243,0.8;0.3,3.4706,0.8;0.4,2.3833,0.8;0.5,1.5626,0.8;0.6,0.94984,0.8;0.7,0.5076,0.5076;0.8,0.21147,0.21147;0.9,0.045976,0.045976;1,0,0;1,0",
"0,1;0.18703,0;0.88903,0.26875;1,1",
"0,1;0.11721,0.48125;0.7419,0.5125;1,1",
"0,0.51875;1,0",
"0,1,0.97647,0.27451;1,1,0.97647,0.27451",
"0.18,0.2",
"0,0.5;0.5,2.5,0.3;1,0.5",
"0,1;0.30087,0.1875;0.7965,0.3625;1,1",
"0,0.5;0.5,1.4208;1,0.5",
"0,1,0.98039,0.37647;1,1,0.98039,0.37647",
"0,0;0.1,0.64426,0.5;0.2,1.252,0.5;0.3,1.8191,0.5;0.4,2.3404,0.5;0.5,2.8096,0.5;0.6,3.2186,0.5;0.7,3.5568,0.5;0.8,3.8103,0.5;0.9,3.9612,0.5;1,4,0.5;1,4,0.5",
"0,0;0.1,0.88586,0.5;0.2,1.7215,0.5;0.3,2.5012,0.5;0.4,3.218,0.5;0.5,3.8631,0.5;0.6,4.4255,0.5;0.7,4.8906,0.5;0.8,5.2392,0.5;0.9,5.4467,0.5;1,5.5,0.5;1,5.5,0.5",
"14049988179",
"14050983225",
"0.41124",
"0,1,0.33333,0;1,1,0.33333,0",
"13580358178",
"0,0;0.1,0.35621,0.35621;0.2,0.69615,0.5;0.3,1.0386,0.5;0.4,1.3941,0.5;0.5,1.7714,0.5;0.6,2.1797,0.5;0.7,2.631,0.5;0.8,3.1428,0.5;0.9,3.745,0.5;1,4.5,0.5;1,4.5,0.5",
"0,1;0.22097,0.46875;0.78277,0.73125;1,1",
"0,1,0.66667,0.2;1,1,0.66667,0.2",
"0,3;0.1,3;0.2,3;0.3,3;0.4,3;0.5,3;0.6,3;0.7,3;0.8,3;0.9,3;1,3;1,3",
"0,2.3;0.1,2.3;0.2,2.3;0.3,2.3;0.4,2.3;0.5,2.3;0.6,2.3;0.7,2.3;0.8,2.3;0.9,2.3;1,2.3;1,2.3",
"0,1;0.1211,0;0.84519,0.19375;1,1",
"0,1,0.54902,0;1,1,0.54902,0",
"0,1;0.25343,0.75625;0.79151,0.84375;1,1",
"12362825255",
"0,0;0.1,0.059702,0.059702;0.2,0.23199,0.23199;0.3,0.50002,0.3;0.4,0.83779,0.3;0.5,1.2115,0.3;0.6,1.583,0.3;0.7,1.9152,0.3;0.8,2.1762,0.3;0.9,2.3427,0.3;1,2.4,0.3;1,2.4,0.3",
"0,1;0.22971,0;0.76155,0.15;1,1",
"0,1,0.52549,0.1098;1,1,0.52549,0.1098",
"0,1,0.37647,0.062745;1,1,0.37647,0.062745",
"0,0;0.1,0.087066,0.087066;0.2,0.33832,0.3;0.3,0.7292,0.3;0.4,1.2218,0.3;0.5,1.7667,0.3;0.6,2.3086,0.3;0.7,2.793,0.3;0.8,3.1737,0.3;0.9,3.4164,0.3;1,3.5,0.3;1,3.5,0.3",
"0,1,0.50588,0.15294;1,1,0.50588,0.15294",
"0,0.5,0.1;0.1,0.5,0.1;0.2,0.5,0.1;0.3,0.5,0.1;0.4,0.5,0.1;0.5,0.5,0.1;0.6,0.5,0.1;0.7,0.5,0.1;0.8,0.5,0.1;0.9,0.5,0.1;1,0.5,0.1;1,0.5,0.1",
"0,1;0.10362,0;0.82522,0.2375;1,1",
"0,1,0.25098,0;1,1,0.25098,0",
"0,1,0.71373,0.21569;1,1,0.71373,0.21569",
"0,1;0.39201,0.60625;0.83396,0.7875;1,1",
"13469952619",
"0,1,0.18824,0.18824;1,1,0.18824,0.18824",
"0,1,0.19216,0.19216;1,1,0.19216,0.19216",
"0,1,0.2,0.2;1,1,0.2,0.2",
"0,0;0.1,0.36029;0.2,0.70715;0.3,1.0581;0.4,1.4236;0.5,1.8125;0.6,2.2346;0.7,2.7025;0.8,3.2353;0.9,3.8662;1,4.6667;1,4.6667",
"0,0.45098,1,0.38824;1,0.45098,1,0.38824",
"0,0.10196,0.4,0.086275;1,0.10196,0.4,0.086275",
"0,0;0.1,0.25916,0.25916;0.2,0.49753,0.49753;0.3,0.73173,0.5;0.4,0.97062,0.5;0.5,1.2209,0.5;0.6,1.4895,0.5;0.7,1.7844,0.5;0.8,2.1176,0.5;0.9,2.5091,0.5;1,3,0.5;1,3,0.5",
"0,0.19608,1,0.18431;1,0.19608,1,0.18431",
"0,0.1098,0.4,0.1098;1,0.1098,0.4,0.1098",
"0,0.13333,0.4,0.11765;1,0.13333,0.4,0.11765",
"0,0.070588,0.4,0.054902;1,0.070588,0.4,0.054902",
"0,0;0.1,0.43193,0.43193;0.2,0.82922,0.5;0.3,1.2196,0.5;0.4,1.6177,0.5;0.5,2.0349,0.5;0.6,2.4824,0.5;0.7,2.974,0.5;0.8,3.5294,0.5;0.9,4.1818,0.5;1,5,0.5;1,5,0.5",
"0,0.13333,0.89804,0.16078;1,0.13333,0.89804,0.16078",
"-0.65",
"0,0.30196,1,0.18039;1,0.30196,1,0.18039",
"0,0.094118,0.4,0.11765;1,0.094118,0.4,0.11765",
"0,0.18039,0.49412,0.18039;1,0.18039,0.49412,0.18039",
"-0.63",
"0,0.090196,0.4,0.10196;1,0.090196,0.4,0.10196",
"-0.75",
"0,0.8,0.47451,1;1,0.8,0.47451,1",
"0,1.6,0.3;0.1,1.6,0.3;0.2,1.6,0.3;0.3,1.6,0.3;0.4,1.6,0.3;0.5,1.6,0.3;0.6,1.6,0.3;0.7,1.6,0.3;0.8,1.6,0.3;0.9,1.6,0.3;1,1.6,0.3;1,1.6,0.3",
"0,1;0.27715,0.0625;0.86767,0.1;1,1",
"0,1;0.21598,0;0.8015,0.2125;1,1",
"80103775847743",
"0,0.34902,0.36078,1;1,0.34902,0.36078,1",
"0,0.10196,0,0.18431;1,0.10196,0,0.18431",
"9,10",
"0,1;0.26342,0.8;0.85518,0.78125;1,1",
"0,0.28627,0.047059,0.40784;1,0.28627,0.047059,0.40784",
"101661267084529",
"0,0.79608,0.32549,1;1,0.79608,0.32549,1",
"120294091769496",
"0,0.39608,0.34118,1;1,0.39608,0.34118,1",
"0,0;0.15711,0.125;0.269,5.13,0.5;1,0",
"0,7,1;0.33333,4.6962,1;0.66958,2.3125,1;1,1.25,1",
"80,120",
"0,1;0.091022,0;0.29676,0.10625;1,1",
"0,0;0.1,3,2;0.2,6,2;0.3,9,2;0.4,12,2;0.5,15,2;0.6,18,2;0.7,21,2;0.8,24,2;0.9,27,2;1,30,2;1,30,2",
"0,1;0.10474,0;0.72693,0.2375;1,1",
"11871320339",
"0,13,2;0.1,10.821,2;0.2,9.9098,2;0.3,9.3165,2;0.4,8.8937,2;0.5,8.5831,2;0.6,8.3547,2;0.7,8.1909,2;0.8,8.081,2;0.9,8.0184,2;1,8,2;1,8,2",
"0.25,0.3",
"0,0;0.1,2.5,2.5;0.2,5,4;0.3,7.5,4;0.4,10,4;0.5,12.5,4;0.6,15,4;0.7,17.5,4;0.8,20,4;0.9,22.5,4;1,25,4;1,25,4",
"0,0;0.1,2,2;0.2,4,4;0.3,6,4;0.4,8,4;0.5,10,4;0.6,12,4;0.7,14,4;0.8,16,4;0.9,18,4;1,20,4;1,20,4",
"12878479033",
"0.12,0.12",
"0,0;0.50275,3.388;1,0",
"0,0;0.5,0.6375;1,0",
"0,1;0.49438,0;0.87765,0.23125;1,1",
"73487634359459",
"0,1;0.49438,0;0.78527,0.475;1,1",
"10238688790",
"0,0.27451,0.62353,1;1,0.27451,0.62353,1",
"0,0;0.27556,-0.3;0.50249,1.1625;0.76309,-0.4125;1,0",
"0,0.30588,0.58431,1;1,0.30588,0.58431,1",
"0,1;0.20849,0.49375;0.79026,0.5;1,1",
"0,1,0.39608,0.11765;1,1,0.39608,0.11765",
"0.14,0.17",
"0,3.2,0.15;1,3,0.15",
"0,1;0.38778,0;0.85661,0.31875;1,1",
"0,0;0.1,0.56528,0.3;0.2,1.0982,0.3;0.3,1.5953,0.3;0.4,2.0518,0.3;0.5,2.4624,0.3;0.6,2.8199,0.3;0.7,3.1151,0.3;0.8,3.3357,0.3;0.9,3.4666,0.3;1,3.5,0.3;1,3.5,0.3",
"70",
"127341143600263",
"0,0;0.1,0.45222,0.3;0.2,0.8786,0.3;0.3,1.2762,0.3;0.4,1.6415,0.3;0.5,1.9699,0.3;0.6,2.2559,0.3;0.7,2.4921,0.3;0.8,2.6686,0.3;0.9,2.7733,0.3;1,2.8,0.3;1,2.8,0.3",
"-5.5",
"13736993818",
"200,250",
"0,0;0.1,0.43607,0.3;0.2,0.84722,0.3;0.3,1.2306,0.3;0.4,1.5828,0.3;0.5,1.8996,0.3;0.6,2.1754,0.3;0.7,2.4031,0.3;0.8,2.5733,0.3;0.9,2.6742,0.3;1,2.7,0.3;1,2.7,0.3",
"0,1;0.38778,0;0.77057,0.40625;1,1",
"0,0;0.1,0.64603;0.2,1.2551;0.3,1.8232;0.4,2.345;0.5,2.8142;0.6,3.2227;0.7,3.5601;0.8,3.8123;0.9,3.9618;1,4;1,4",
"0,0;0.1,0.64603,0.5;0.2,1.2551,0.5;0.3,1.8232,0.5;0.4,2.345,0.5;0.5,2.8142,0.5;0.6,3.2227,0.5;0.7,3.5601,0.5;0.8,3.8123,0.5;0.9,3.9618,0.5;1,4,0.5;1,4,0.5",
"0,1,0.38039,0.13725;1,1,0.38039,0.13725",
"0,0;0.50125,1.125,0.034788;1,0;1,2,0.15",
"0,1,0.32157,0.054902;1,1,0.32157,0.054902",
"15855143440",
"0,1;0.18329,0.3625;0.64589,0.4625;1,1",
"0,1,0.44706,0.12941;1,1,0.44706,0.12941",
"0.17,0.2",
"0,1,0.38824,0.10196;1,1,0.38824,0.10196",
"0,0.75;0.55486,0.4125;1,0",
"0,1;0.49002,0;1,1",
"0,0;0.1,0.48453;0.2,0.94136;0.3,1.3674;0.4,1.7587;0.5,2.1106;0.6,2.4171;0.7,2.6701;0.8,2.8592;0.9,2.9714;1,3;1,3",
"24",
"0,0;0.1,0.41992,0.4;0.2,0.81584,0.4;0.3,1.185,0.4;0.4,1.5242,0.4;0.5,1.8292,0.4;0.6,2.0948,0.4;0.7,2.3141,0.4;0.8,2.478,0.4;0.9,2.5752,0.4;1,2.6,0.4;1,2.6,0.4",
"0,2.7,0.15;1,2.7,0.15",
"0,1,0.32941,0.062745;1,1,0.32941,0.062745",
"0,0;0.40025,0;0.54863,0;1,1",
"0,2,0.15;1,2,0.15",
"5,12",
"0,0;0.1,0.32302,0.32302;0.2,0.62757,0.4;0.3,0.91158,0.4;0.4,1.1725,0.4;0.5,1.4071,0.4;0.6,1.6114,0.4;0.7,1.78,0.4;0.8,1.9061,0.4;0.9,1.9809,0.4;1,2,0.4;1,2,0.4",
"0,1,0.11373,0.11373;1,1,0.11373,0.11373",
"0,0;0.5,0.437,0.05;1,0",
"0,1;0.12734,0.50625;1,0.5",
"0,1,0.30196,0.027451;1,1,0.30196,0.027451",
"0,1;0.23346,0.19375;0.82022,0.45625;1,1",
"0,1,0.27059,0.027451;1,1,0.27059,0.027451",
"8,11",
"0,1;0.33333,0;0.7628,0.41875;1,1",
"13528074773",
"10,13",
"13388204057",
"0,0.47843,0,0;1,0.47843,0,0",
"0,0;0.1,0.19959,0.19959;0.2,0.39326,0.3;0.3,0.58995,0.3;0.4,0.79505,0.3;0.5,1.0132,0.3;0.6,1.2497,0.3;0.7,1.5112,0.3;0.8,1.808,0.3;0.9,2.158,0.3;1,2.6,0.3;1,2.6,0.3",
"0,1;0.3608,0.4375;0.79775,0.65625;1,1",
"13189668031",
"0,0.77647,0,0;1,0.77647,0,0",
"0,1;0.30087,0.40625;0.74906,0.5625;1,1",
"0,1,0.98039,0.4549;1,1,0.98039,0.4549",
"0,0;0.353,0.2;0.362,2.7;0.54683,0;1,0",
"0,1;0.34582,0;0.79151,0.23125;1,1",
"13803008213",
"0,0;0.353,0.2;0.362,2.02;0.54683,0;1,0",
"0,0.55,0.15;1,0.55,0.15",
"8242018934",
"0,0.23529,0.67059,1;1,0.23529,0.67059,1",
"0,0;0.1,0.64603,0.4;0.2,1.2551,0.4;0.3,1.8232,0.4;0.4,2.345,0.4;0.5,2.8142,0.4;0.6,3.2227,0.4;0.7,3.5601,0.4;0.8,3.8123,0.4;0.9,3.9618,0.4;1,4,0.4;1,4,0.4",
"0,1;0.21696,0;0.7419,0.15625;1,1",
"0,0.13725,0.55294,1;1,0.13725,0.55294,1",
"0,1,0.98039,0.36078;1,1,0.98039,0.36078",
"0,1;0.23317,0.35625;0.77431,0.59375;1,1",
"0,0;0.1,1.1306,0.4;0.2,2.1965,0.4;0.3,3.1905,0.4;0.4,4.1037,0.4;0.5,4.9248,0.4;0.6,5.6398,0.4;0.7,6.2301,0.4;0.8,6.6715,0.4;0.9,6.9332,0.4;1,7,0.4;1,7,0.4",
"0,1,1,0.3451;1,1,1,0.3451",
"0,0.066667,0.43922,1;1,0.066667,0.43922,1",
"0,0;0.1,3.0199,0.6;0.2,4.5819,0.6;0.3,5.6306,0.6;0.4,6.3875,0.6;0.5,6.9472,0.6;0.6,7.3602,0.6;0.7,7.6566,0.6;0.8,7.8552,0.6;0.9,7.9675,0.6;1,8,0.6;1,8,0.6",
"36,36",
"0,1;0.18454,0;0.81671,0.175;1,1",
"12318427672",
"0,0.17647,0.81961,0.14118;1,0.17647,0.81961,0.14118",
"0,0;0.1,2.4537,0.6;0.2,3.7228,0.6;0.3,4.5749,0.6;0.4,5.1898,0.6;0.5,5.6446,0.6;0.6,5.9801,0.6;0.7,6.221,0.6;0.8,6.3824,0.6;0.9,6.4736,0.6;1,6.5,0.6;1,6.5,0.6",
"0,1;0.19701,0.43125;0.82419,0.725;1,1",
"17388445124",
"0,0.023529,0.32941,0.59608;1,0.023529,0.32941,0.59608",
"0,0.23137,1,0.1451;1,0.23137,1,0.1451",
"0,0;0.1,2.6424;0.2,4.0092;0.3,4.9268;0.4,5.589;0.5,6.0788;0.6,6.4402;0.7,6.6995;0.8,6.8733;0.9,6.9716;1,7;1,7",
"0,1,1,0.0078431;1,1,1,0.0078431",
"82875410517560",
"0,0.23529,0.70588,1;1,0.23529,0.70588,1",
"0,1,1,0;1,1,1,0",
"1.55",
"0,1,1,0.0039216;1,1,1,0.0039216",
"0,0.13333,0.62353,1;1,0.13333,0.62353,1",
"0,0.18039,1,0.23529;1,0.18039,1,0.23529",
"0,0.22353,1,0.35294;1,0.22353,1,0.35294",
"0,0.18431,0.64706,1;1,0.18431,0.64706,1",
"0,0.32157,1,0.27451;1,0.32157,1,0.27451",
"0,0;0.1,1.8689,0.37577;0.2,3.0778,0.37577;0.3,3.9453,0.37577;0.4,4.5923,0.37577;0.5,5.0801,0.37577;0.6,5.4444,0.37577;0.7,5.7077,0.37577;0.8,5.8846,0.37577;0.9,5.9841,0.37577;1,6.0123,0.37577;1,6.0123,0.37577",
"2.2546,3.0061",
"1.5031,2.2546",
"0,0;0.1,2.5533,0.67638;0.2,3.8739,0.67638;0.3,4.7605,0.67638;0.4,5.4004,0.67638;0.5,5.8736,0.67638;0.6,6.2228,0.67638;0.7,6.4735,0.67638;0.8,6.6414,0.67638;0.9,6.7364,0.67638;1,6.7638,0.67638;1,6.7638,0.67638",
"0.037577,0.037577",
"0,0;0.1,2.837,0.67638;0.2,4.3043,0.67638;0.3,5.2895,0.67638;0.4,6.0005,0.67638;0.5,6.5263,0.67638;0.6,6.9143,0.67638;0.7,7.1927,0.67638;0.8,7.3793,0.67638;0.9,7.4848,0.67638;1,7.5153,0.67638;1,7.5153,0.67638",
"0,1.1273,0",
"0,0;0.1,1.3722,0.75153;0.2,2.4982,0.75153;0.3,3.4217,0.75153;0.4,4.1738,0.75153;0.5,4.7771,0.75153;0.6,5.2483,0.75153;0.7,5.5998,0.75153;0.8,5.8404,0.75153;0.9,5.9757,0.75153;1,6.0123,0.75153;1,6.0123,0.75153",
"1.1273,1.1273",
"0,0.15031,0",
"0.30061,0.30061",
"0,0;0.1,1.844,0.45092;0.2,2.7978,0.45092;0.3,3.4382,0.45092;0.4,3.9003,0.45092;0.5,4.2421,0.45092;0.6,4.4943,0.45092;0.7,4.6753,0.45092;0.8,4.7966,0.45092;0.9,4.8651,0.45092;1,4.885,0.45092;1,4.885,0.45092",
"0.00075153,0.00075153",
"0,0;0.1,1.9859;0.2,3.013;0.3,3.7026;0.4,4.2003;0.5,4.5684;0.6,4.84;0.7,5.0349;0.8,5.1655;0.9,5.2394;1,5.2607;1,5.2607",
"0,9.0184;0.1,9.0184;0.2,9.0184;0.3,9.0184;0.4,9.0184;0.5,9.0184;0.6,9.0184;0.7,9.0184;0.8,9.0184;0.9,9.0184;1,9.0184;1,9.0184",
"0,0;0.1,2.2696,0.45092;0.2,3.4434,0.45092;0.3,4.2316,0.45092;0.4,4.8004,0.45092;0.5,5.221,0.45092;0.6,5.5314,0.45092;0.7,5.7542,0.45092;0.8,5.9035,0.45092;0.9,5.9879,0.45092;1,6.0123,0.45092;1,6.0123,0.45092",
"0,0;0.1,1.8367,0.36491;0.2,2.7867,0.36491;0.3,3.4245,0.36491;0.4,3.8848,0.36491;0.5,4.2252,0.36491;0.6,4.4764,0.36491;0.7,4.6567,0.36491;0.8,4.7775,0.36491;0.9,4.8458,0.36491;1,4.8655,0.36491;1,4.8655,0.36491",
"0.00060819,0.00060819",
"0,7.2983;0.1,7.2983;0.2,7.2983;0.3,7.2983;0.4,7.2983;0.5,7.2983;0.6,7.2983;0.7,7.2983;0.8,7.2983;0.9,7.2983;1,7.2983;1,7.2983",
"0,0;0.1,1.6071;0.2,2.4383;0.3,2.9964;0.4,3.3992;0.5,3.697;0.6,3.9168;0.7,4.0746;0.8,4.1803;0.9,4.2401;1,4.2573;1,4.2573",
"0,0;0.1,1.4923,0.36491;0.2,2.2642,0.36491;0.3,2.7824,0.36491;0.4,3.1564,0.36491;0.5,3.433,0.36491;0.6,3.6371,0.36491;0.7,3.7835,0.36491;0.8,3.8817,0.36491;0.9,3.9372,0.36491;1,3.9532,0.36491;1,3.9532,0.36491",
"0,0;0.1,1.5124,0.3041;0.2,2.4908,0.3041;0.3,3.1928,0.3041;0.4,3.7164,0.3041;0.5,4.1112,0.3041;0.6,4.406,0.3041;0.7,4.6191,0.3041;0.8,4.7622,0.3041;0.9,4.8428,0.3041;1,4.8655,0.3041;1,4.8655,0.3041",
"1.2164,1.8246",
"0,0;0.1,2.2958,0.54737;0.2,3.4833,0.54737;0.3,4.2806,0.54737;0.4,4.856,0.54737;0.5,5.2815,0.54737;0.6,5.5955,0.54737;0.7,5.8208,0.54737;0.8,5.9718,0.54737;0.9,6.0572,0.54737;1,6.0819,0.54737;1,6.0819,0.54737",
"0.03041,0.03041",
"0,0;0.1,2.0663,0.54737;0.2,3.135,0.54737;0.3,3.8525,0.54737;0.4,4.3704,0.54737;0.5,4.7533,0.54737;0.6,5.0359,0.54737;0.7,5.2387,0.54737;0.8,5.3747,0.54737;0.9,5.4515,0.54737;1,5.4737,0.54737;1,5.4737,0.54737",
"0,0.91229,0",
"0,0;0.1,1.1105,0.60819;0.2,2.0217,0.60819;0.3,2.7691,0.60819;0.4,3.3777,0.60819;0.5,3.8659,0.60819;0.6,4.2473,0.60819;0.7,4.5317,0.60819;0.8,4.7264,0.60819;0.9,4.836,0.60819;1,4.8655,0.60819;1,4.8655,0.60819",
"0.91229,0.91229",
"0,0.12164,0",
"0.24328,0.24328",
"1.8246,2.4328",
"0,1.7,0.05;1,1.7,0.05",
"17721975540",
"0,0;0.1,0.47481,0.47481;0.2,0.92599,0.92599;0.3,1.3788,1;0.4,1.8481,1;0.5,2.3459,1;0.6,2.8854,1;0.7,3.4833,1;0.8,4.1645,1;0.9,4.9724,1;1,6,1;1,6,1",
"0,0,0.2;0.1,0,0.2;0.2,0,0.2;0.3,0,0.2;0.4,0,0.2;0.5,0,0.2;0.6,0,0.2;0.7,0,0.2;0.8,0,0.2;0.9,0,0.2;1,0,0.2;1,0,0.2",
"0,1;0.1985,0.5;1,1",
"0.065",
"13794002023",
"0,0;0.1,0.59351,0.59351;0.2,1.1575,1;0.3,1.7236,1;0.4,2.3101,1;0.5,2.9324,1;0.6,3.6068,1;0.7,4.3541,1;0.8,5.2056,1;0.9,6.2154,1;1,7.5,1;1,7.5,1",
"0,1;0.20474,0.2625;1,1",
"0.069",
"5726444189",
"0,0.47451,0.47451,0.47451;1,0.47451,0.47451,0.47451",
"0,0.52549,0.52549,0.52549;1,0.52549,0.52549,0.52549",
"0.077",
"0.064",
"0.096",
"0.066",
"0,0;0.5,0.54645,0.15;1,0",
"0,0;0.87516,0.39375;1,1",
"0,0;0.1,1.5542,0.8;0.2,2.5596,0.8;0.3,3.281,0.8;0.4,3.8191,0.8;0.5,4.2248,0.8;0.6,4.5278,0.8;0.7,4.7467,0.8;0.8,4.8938,0.8;0.9,4.9766,0.8;1,5,0.8;1,5,0.8",
"0,0;0.1,2.1759,0.8;0.2,3.5835,0.8;0.3,4.5935,0.8;0.4,5.3468,0.8;0.5,5.9147,0.8;0.6,6.3389,0.8;0.7,6.6454,0.8;0.8,6.8514,0.8;0.9,6.9672,0.8;1,7,0.8;1,7,0.8",
"0,0;0.1,1.7096,0.5;0.2,2.8156,0.5;0.3,3.6091,0.5;0.4,4.201,0.5;0.5,4.6473,0.5;0.6,4.9806,0.5;0.7,5.2214,0.5;0.8,5.3832,0.5;0.9,5.4743,0.5;1,5.5,0.5;1,5.5,0.5",
"0,0.76078,0.42353,1;1,0.76078,0.42353,1",
"0,0.83922,0.43137,1;1,0.83922,0.43137,1",
"0,0.82353,0.53725,1;1,0.82353,0.53725,1",
"0,0;0.1,1.6145,0.5;0.2,2.8011,0.5;0.3,3.706,0.5;0.4,4.4057,0.5;0.5,4.9457,0.5;0.6,5.3553,0.5;0.7,5.6542,0.5;0.8,5.8558,0.5;0.9,5.9688,0.5;1,6,0.5;1,6,0.5",
"0,0;0.13342,7.9375,1;0.61222,1.0625;0.8591,0.25;1,0",
"0,0.8,0.45882,1;1,0.8,0.45882,1",
"0,0.74118,0.48235,1;1,0.74118,0.48235,1",
"15325756429",
"0,1,0.24314,0.2549;1,1,0.24314,0.2549",
"0,1,0.36078,0.37255;1,1,0.36078,0.37255",
"0,1,0.18431,0.19608;1,1,0.18431,0.19608",
"0,1,0.26275,0.27451;1,1,0.26275,0.27451",
"0.8,1.1",
"10,22",
"130312252864830",
"0,1,0.023529,0.039216;1,1,0.023529,0.039216",
"0,1,0.3451,0.35686;1,1,0.3451,0.35686",
"0,1,0.27059,0.28235;1,1,0.27059,0.28235",
"0,2.5,0.4;1,2.5,0.4",
"0,1;0.22943,0;0.75935,0.20625;1,1",
"0,0.70196,0,0.011765;1,0.70196,0,0.011765",
"0,0;0.1,2.1862,0.65155;0.2,3.317,0.65155;0.3,4.0762,0.65155;0.4,4.6242,0.65155;0.5,5.0293,0.65155;0.6,5.3283,0.65155;0.7,5.5429,0.65155;0.8,5.6867,0.65155;0.9,5.768,0.65155;1,5.7915,0.65155;1,5.7915,0.65155",
"0.036197,0.036197",
"0,8.6873;0.1,8.6873;0.2,8.6873;0.3,8.6873;0.4,8.6873;0.5,8.6873;0.6,8.6873;0.7,8.6873;0.8,8.6873;0.9,8.6873;1,8.6873;1,8.6873",
"0.00072394,0.00072394",
"0,1.8099,0.28958;1,1.8099,0.28958",
"0,0.14479,0",
"0,0;0.1,1.3219,0.72394;0.2,2.4065,0.72394;0.3,3.2961,0.72394;0.4,4.0206,0.72394;0.5,4.6017,0.72394;0.6,5.0556,0.72394;0.7,5.3942,0.72394;0.8,5.626,0.72394;0.9,5.7564,0.72394;1,5.7915,0.72394;1,5.7915,0.72394",
"0.28958,0.28958",
"0,1.0859,0",
"1.0859,1.0859",
"0,0;0.1,1.8003,0.36197;0.2,2.9648,0.36197;0.3,3.8005,0.36197;0.4,4.4237,0.36197;0.5,4.8936,0.36197;0.6,5.2446,0.36197;0.7,5.4982,0.36197;0.8,5.6686,0.36197;0.9,5.7644,0.36197;1,5.7915,0.36197;1,5.7915,0.36197",
"2.1718,2.8958",
"0,0.65155,0.14479;1,0.65155,0.14479",
"7.2394,15.927",
"0,0;0.1,2.7754,0.50676;0.2,3.757,0.50676;0.3,4.3902,0.50676;0.4,4.8399,0.50676;0.5,5.1699,0.50676;0.6,5.4126,0.50676;0.7,5.5869,0.50676;0.8,5.7043,0.50676;0.9,5.7714,0.50676;1,5.7915,0.50676;1,5.7915,0.50676",
"0,0;0.1,2.4595,0.65155;0.2,3.7317,0.65155;0.3,4.5858,0.65155;0.4,5.2022,0.65155;0.5,5.658,0.65155;0.6,5.9944,0.65155;0.7,6.2358,0.65155;0.8,6.3976,0.65155;0.9,6.4891,0.65155;1,6.5155,0.65155;1,6.5155,0.65155",
"1.4479,2.1718",
"0,0;0.1,1.7887,0.53306;0.2,2.7138,0.53306;0.3,3.3349,0.53306;0.4,3.7832,0.53306;0.5,4.1147,0.53306;0.6,4.3593,0.53306;0.7,4.5349,0.53306;0.8,4.6526,0.53306;0.9,4.7191,0.53306;1,4.7383,0.53306;1,4.7383,0.53306",
"0.029614,0.029614",
"0,0;0.1,2.0122,0.53306;0.2,3.053,0.53306;0.3,3.7518,0.53306;0.4,4.2561,0.53306;0.5,4.6291,0.53306;0.6,4.9043,0.53306;0.7,5.1018,0.53306;0.8,5.2341,0.53306;0.9,5.309,0.53306;1,5.3306,0.53306;1,5.3306,0.53306",
"0,0;0.1,2.2707,0.4146;0.2,3.0737,0.4146;0.3,3.5918,0.4146;0.4,3.9597,0.4146;0.5,4.2297,0.4146;0.6,4.4283,0.4146;0.7,4.5709,0.4146;0.8,4.6669,0.4146;0.9,4.7218,0.4146;1,4.7383,0.4146;1,4.7383,0.4146",
"0,0;0.1,1.4729,0.29614;0.2,2.4257,0.29614;0.3,3.1093,0.29614;0.4,3.6192,0.29614;0.5,4.0037,0.29614;0.6,4.2908,0.29614;0.7,4.4983,0.29614;0.8,4.6377,0.29614;0.9,4.7161,0.29614;1,4.7383,0.29614;1,4.7383,0.29614",
"1.7769,2.3691",
"0,0.88843,0",
"0,0;0.1,1.0815,0.59229;0.2,1.9689,0.59229;0.3,2.6967,0.59229;0.4,3.2894,0.59229;0.5,3.7648,0.59229;0.6,4.1362,0.59229;0.7,4.4132,0.59229;0.8,4.6029,0.59229;0.9,4.7095,0.59229;1,4.7383,0.59229;1,4.7383,0.59229",
"0.88843,0.88843",
"0,0.11846,0",
"0.23691,0.23691",
"0,0.53306,0.11846;1,0.53306,0.11846",
"5.9229,13.03",
"1.1846,1.7769",
"0,1.4807,0.23691;1,1.4807,0.23691",
"0.00059229,0.00059229",
"0,7.1074;0.1,7.1074;0.2,7.1074;0.3,7.1074;0.4,7.1074;0.5,7.1074;0.6,7.1074;0.7,7.1074;0.8,7.1074;0.9,7.1074;1,7.1074;1,7.1074",
"0,0;0.1,0.65267,0.5;0.2,1.2714,0.5;0.3,1.8908,0.5;0.4,2.5301,0.5;0.5,3.2049,0.5;0.6,3.9313,0.5;0.7,4.7299,0.5;0.8,5.6308,0.5;0.9,6.6853,0.5;1,8,0.5;1,8,0.5",
"0,1;0.27216,0.51875;0.74032,0.68125;1,1",
"-3.3",
"0,0;0.1,0.57108,0.5;0.2,1.1125,0.5;0.3,1.6545,0.5;0.4,2.2139,0.5;0.5,2.8043,0.5;0.6,3.4399,0.5;0.7,4.1387,0.5;0.8,4.927,0.5;0.9,5.8496,0.5;1,7,0.5;1,7,0.5",
"0,1;0.19975,0.01875;0.72659,0.2875;1,1",
"0,0;0.1,0.81583,0.5;0.2,1.5892,0.5;0.3,2.3635,0.5;0.4,3.1627,0.5;0.5,4.0061,0.5;0.6,4.9141,0.5;0.7,5.9124,0.5;0.8,7.0385,0.5;0.9,8.3566,0.5;1,10,0.5;1,10,0.5",
"-3.35",
"0,0;0.1,0.65267;0.2,1.2714;0.3,1.8908;0.4,2.5301;0.5,3.2049;0.6,3.9313;0.7,4.7299;0.8,5.6308;0.9,6.6853;1,8;1,8",
"13276325263",
"-3.05",
"0,0;0.50249,0.825;1,-2.1",
"8292854478",
"0,4,0.5;0.1,4.0185,0.5;0.2,4.133,0.5;0.3,4.3022,0.5;0.4,4.3852,0.5;0.5,4.4325,0.5;0.6,4.4621,0.5;0.7,4.4808,0.5;0.8,4.4922,0.5;0.9,4.4982,0.5;1,4.5,0.5;1,4.5,0.5",
"0,1;0.39825,0;1,1",
"0,0;0.1,0.37015;0.2,2.6598;0.3,6.0446;0.4,7.7044;0.5,8.6499;0.6,9.2411;0.7,9.6166;0.8,9.8446;0.9,9.9642;1,10;1,10",
"0,0.18039,0.29804,0.58039;1,0.18039,0.29804,0.58039",
"0,1;0.2182,0.34375;0.80798,0.34375;1,1",
"0,0.27059,0.43922,1;1,0.27059,0.43922,1",
"0,0;0.1,0.40377,0.3;0.2,0.78446,0.3;0.3,1.1395,0.3;0.4,1.4656,0.3;0.5,1.7589,0.3;0.6,2.0142,0.3;0.7,2.225,0.3;0.8,2.3827,0.3;0.9,2.4761,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.20324,0;0.80798,0.34375;1,1",
"0,0.35294,0.41961,1;1,0.35294,0.41961,1",
"17085222506",
"0,0;0.1,1.6151,1;0.2,3.1379,1;0.3,4.5579,1;0.4,5.8624,1;0.5,7.0355,1;0.6,8.0569,1;0.7,8.9002,1;0.8,9.5307,1;0.9,9.9046,1;1,10,1;1,10,1",
"0,0.36863,0.51765,1;1,0.36863,0.51765,1",
"0,0;0.1,1.2921,1;0.2,2.5103,1;0.3,3.6463,1;0.4,4.6899,1;0.5,5.6284,1;0.6,6.4455,1;0.7,7.1202,1;0.8,7.6245,1;0.9,7.9237,1;1,8,1;1,8,1",
"0,0.19608,0.30588,0.67843;1,0.19608,0.30588,0.67843",
"0,0;0.1,1.1306,1;0.2,2.1965,1;0.3,3.1905,1;0.4,4.1037,1;0.5,4.9248,1;0.6,5.6398,1;0.7,6.2301,1;0.8,6.6715,1;0.9,6.9332,1;1,7,1;1,7,1",
"0,1,0.2549,0.0039216;1,1,0.2549,0.0039216",
"0,1;0.18329,0;0.79177,0.3375;1,1",
"0,1,0.50588,0.0078431;1,1,0.50588,0.0078431",
"0,0.88627,0.32549,1;1,0.88627,0.32549,1",
"0,0.45098,1,0.35294;1,0.45098,1,0.35294",
"0,1;0.29177,0.5;0.66334,0.50625;0.83042,1;1,1",
"0,0.78824,0.29412,1;1,0.78824,0.29412,1",
"0,0.36078,0,0.90196;1,0.36078,0,0.90196",
"0,0.77468;0.891,0.30987;1,0",
"38.734,38.734",
"0,0.1125;0.7818,2.0625;1,2.9625",
"0,1;0.19975,0;0.92884,0.44375;1,1",
"0,0;0.1,2.2069;0.2,4.3041;0.3,6.409;0.4,8.5901;0.5,10.904;0.6,13.412;0.7,16.191;0.8,19.357;0.9,23.112;1,27.888;1,27.888",
"0.0015494,0.0015494",
"0,1;0.29713,0;1,1",
"90260041603791",
"0,0;0.1,2.5748;0.2,5.0214;0.3,7.4771;0.4,10.022;0.5,12.721;0.6,15.647;0.7,18.889;0.8,22.583;0.9,26.964;1,32.536;1,32.536",
"11865130475",
"0,0.4902,0.07451,0.90588;1,0.4902,0.07451,0.90588",
"-2.315",
"11866495294",
"-2.33",
"0,0.48235,0.11373,1;1,0.48235,0.11373,1",
"0,0.51765,0.51765,0.51765;1,0.51765,0.51765,0.51765",
"6,12",
"0,1;0.16479,0;0.81523,0.175;1,1",
"0,0;1,7.2131,0.5",
"0,0.67059,0.38431,1;1,0.67059,0.38431,1",
"0,1;0.13466,0;0.88653,0.125;1,1",
"126275989641021",
"0,1,0.41961,1;1,1,0.41961,1",
"18356099314",
"0,1,0.43137,0.95294;1,1,0.43137,0.95294",
"0,0.72157,0.38431,1;1,0.72157,0.38431,1",
"1.4,1.9",
"13911306541",
"0,0.8549,0.42353,1;1,0.8549,0.42353,1",
"0,1,0.45098,0.95294;1,1,0.45098,0.95294",
"0,0.80784,0.47451,1;1,0.80784,0.47451,1",
"0,0.96078,0.41961,1;1,0.96078,0.41961,1",
"13366467537",
"0,0.56471,0.31373,1;1,0.56471,0.31373,1",
"0,0;0.1,1.7501,0.35188;0.2,2.8822,0.35188;0.3,3.6945,0.35188;0.4,4.3003,0.35188;0.5,4.7571,0.35188;0.6,5.0983,0.35188;0.7,5.3448,0.35188;0.8,5.5105,0.35188;0.9,5.6037,0.35188;1,5.63,0.35188;1,5.63,0.35188",
"1.4075,2.1113",
"2.1113,2.815",
"0,0.14075,0",
"0,0;0.1,1.285,0.70375;0.2,2.3394,0.70375;0.3,3.2042,0.70375;0.4,3.9084,0.70375;0.5,4.4733,0.70375;0.6,4.9146,0.70375;0.7,5.2438,0.70375;0.8,5.4691,0.70375;0.9,5.5958,0.70375;1,5.63,0.70375;1,5.63,0.70375",
"0.2815,0.2815",
"0,1.0556,0",
"1.0556,1.0556",
"0,0;0.1,2.6566,0.63338;0.2,4.0306,0.63338;0.3,4.9532,0.63338;0.4,5.619,0.63338;0.5,6.1113,0.63338;0.6,6.4747,0.63338;0.7,6.7354,0.63338;0.8,6.9102,0.63338;0.9,7.009,0.63338;1,7.0375,0.63338;1,7.0375,0.63338",
"0.035188,0.035188",
"0,0;0.1,2.3909,0.63338;0.2,3.6276,0.63338;0.3,4.4579,0.63338;0.4,5.0571,0.63338;0.5,5.5002,0.63338;0.6,5.8272,0.63338;0.7,6.0619,0.63338;0.8,6.2191,0.63338;0.9,6.3081,0.63338;1,6.3338,0.63338;1,6.3338,0.63338",
"0.00070375,0.00070375",
"0,8.445;0.1,8.445;0.2,8.445;0.3,8.445;0.4,8.445;0.5,8.445;0.6,8.445;0.7,8.445;0.8,8.445;0.9,8.445;1,8.445;1,8.445",
"0,2.1113,0.35188;1,2.1113,0.35188",
"0,1.608,0.26799;1,1.608,0.26799",
"0.00053599,0.00053599",
"0,0;0.1,1.821,0.48239;0.2,2.7628,0.48239;0.3,3.3952,0.48239;0.4,3.8515,0.48239;0.5,4.189,0.48239;0.6,4.4381,0.48239;0.7,4.6168,0.48239;0.8,4.7366,0.48239;0.9,4.8043,0.48239;1,4.8239,0.48239;1,4.8239,0.48239",
"0,6.4318;0.1,6.4318;0.2,6.4318;0.3,6.4318;0.4,6.4318;0.5,6.4318;0.6,6.4318;0.7,6.4318;0.8,6.4318;0.9,6.4318;1,6.4318;1,6.4318",
"0,0.1072,0",
"0,0;0.1,0.97867,0.53599;0.2,1.7817,0.53599;0.3,2.4403,0.53599;0.4,2.9767,0.53599;0.5,3.407,0.53599;0.6,3.743,0.53599;0.7,3.9937,0.53599;0.8,4.1653,0.53599;0.9,4.2618,0.53599;1,4.2879,0.53599;1,4.2879,0.53599",
"0.21439,0.21439",
"0,0.80398,0",
"0.80398,0.80398",
"0,0;0.1,1.3329,0.26799;0.2,2.1951,0.26799;0.3,2.8137,0.26799;0.4,3.2752,0.26799;0.5,3.6231,0.26799;0.6,3.8829,0.26799;0.7,4.0707,0.26799;0.8,4.1968,0.26799;0.9,4.2678,0.26799;1,4.2879,0.26799;1,4.2879,0.26799",
"1.608,2.1439",
"0.026799,0.026799",
"0,0;0.1,2.0233,0.48239;0.2,3.0698,0.48239;0.3,3.7724,0.48239;0.4,4.2795,0.48239;0.5,4.6545,0.48239;0.6,4.9312,0.48239;0.7,5.1298,0.48239;0.8,5.2629,0.48239;0.9,5.3381,0.48239;1,5.3599,0.48239;1,5.3599,0.48239",
"1.072,1.608",
"0,0.51373,0.16863,1;1,0.51373,0.16863,1",
"0,0.1098,0.54118,1;1,0.1098,0.54118,1",
"0,0.47451,0.12549,1;1,0.47451,0.12549,1",
"0,0.023529,0.44706,1;1,0.023529,0.44706,1",
"0,0.50196,0.062745,1;1,0.50196,0.062745,1",
"13670411508",
"0,0.054902,0.47843,1;1,0.054902,0.47843,1",
"0,0.039216,0.4549,1;1,0.039216,0.4549,1",
"0,0.59216,0.12941,1;1,0.59216,0.12941,1",
"0,0.019608,0.54118,1;1,0.019608,0.54118,1",
"0,0.64314,0.023529,1;1,0.64314,0.023529,1",
"0,0.59216,0.019608,1;1,0.59216,0.019608,1",
"0,0.41569,1,0.40392;1,0.41569,1,0.40392",
"0,8,0.6;0.1,8,0.6;0.2,8,0.6;0.3,8,0.6;0.4,8,0.6;0.5,8,0.6;0.6,8,0.6;0.7,8,0.6;0.8,8,0.6;0.9,8,0.6;1,8,0.6;1,8,0.6",
"0,5,0.4;1,5,0.4",
"0,0.45098,1,0.49804;1,0.45098,1,0.49804",
"0,0.45098,1,0.47059;1,0.45098,1,0.47059",
"0,20,2;0.1,18.417,2;0.2,16.913,2;0.3,15.404,2;0.4,13.84,2;0.5,12.18,2;0.6,10.382,2;0.7,8.3891,2;0.8,6.1183,2;0.9,3.4255,2;1,0,2;1,0,2",
"-10.5",
"0,0.2549,1,0.50196;1,0.2549,1,0.50196",
"-9.6",
"-12",
"-9",
"-10",
"-8",
"0,15,2;0.1,13.813,2;0.2,12.685,2;0.3,11.553,2;0.4,10.38,2;0.5,9.1352,2;0.6,7.7865,2;0.7,6.2918,2;0.8,4.5888,2;0.9,2.5691,2;1,0,2;1,0,2",
"0,0,2;0.1,2.374,2;0.2,4.63,2;0.3,6.8942,2;0.4,9.2405,2;0.5,11.73,2;0.6,14.427,2;0.7,17.416,2;0.8,20.823,2;0.9,24.862,2;1,30,2;1,30,2",
"-10.6",
"-10.3",
"-8.5",
"-10.1",
"-9.5",
"-9.2",
"0,1,0.61176,0.27059;1,1,0.61176,0.27059",
"0,0.6,0.1;1,0.55,0.1",
"0,1;0.17603,0;0.73658,0.15;1,1",
"120490877223652",
"0,0;0.2011,0.54645;0.91598,0.27322;1,0",
"0,0.0375;0.46758,1.05;1,0.45",
"18446116513",
"0,1,0.71765,0.25882;1,1,0.71765,0.25882",
"0,1,0.52157,0.10196;1,1,0.52157,0.10196",
"84756510201521",
"0,1,0.62745,0.1098;1,1,0.62745,0.1098",
"0,15,2;0.1,15,2;0.2,15,2;0.3,15,2;0.4,15,2;0.5,15,2;0.6,15,2;0.7,15,2;0.8,15,2;0.9,15,2;1,15,2;1,15,2",
"0,0.047059,0.58824,1;1,0.047059,0.58824,1",
"0,0.45,0.1;1,0.5,0.1",
"0,0.066667,0.62745,1;1,0.066667,0.62745,1",
"-360,356",
"0,1;0.42322,0;1,1",
"0,0.07451,0.56863,1;1,0.07451,0.56863,1",
"0,1;0.37578,0;1,1",
"90807635587191",
"0,1,0.2;1,0",
"0,1,0.44314,0.07451;1,1,0.44314,0.07451",
"0,0.50196,0.094118,1;1,0.50196,0.094118,1",
"0,0.7;1,0",
"0,1;0.18851,0;1,1",
"0,0.63137,0.11373,1;1,0.63137,0.11373,1",
"119136869476760",
"0,0.49804,0.058824,1;1,0.49804,0.058824,1",
"0,0;0.1,2.6577,0.9;0.2,4.4637,0.9;0.3,5.7869,0.9;0.4,6.7854,0.9;0.5,7.5436,0.9;0.6,8.1123,0.9;0.7,8.5243,0.9;0.8,8.8012,0.9;0.9,8.9566,0.9;1,9,0.9;1,9,0.9",
"0,0.48627,1,0.72549;1,0.48627,1,0.72549",
"0,0;0.1,2.7976,0.6091;0.2,4.6374,0.6091;0.3,5.9655,0.6091;0.4,6.959,0.6091;0.5,7.7088,0.6091;0.6,8.2686,0.6091;0.7,8.6727,0.6091;0.8,8.9432,0.6091;0.9,9.0944,0.6091;1,9.1364,0.6091;1,9.1364,0.6091",
"0.030455,0.030455",
"0,1;0.23192,0.6;0.85536,0.85625;1,1",
"14937231139",
"0,0;0.1,2.3547,0.48728;0.2,3.8241,0.48728;0.3,4.8639,0.48728;0.4,5.6337,0.48728;0.5,6.2113,0.48728;0.6,6.6412,0.48728;0.7,6.9512,0.48728;0.8,7.1591,0.48728;0.9,7.2761,0.48728;1,7.3091,0.48728;1,7.3091,0.48728",
"0,8.5273;0.1,8.5273;0.2,8.5273;0.3,8.5273;0.4,8.5273;0.5,8.5273;0.6,8.5273;0.7,8.5273;0.8,8.5273;0.9,8.5273;1,8.5273;1,8.5273",
"0.0006091,0.0006091",
"0,3.6546,0.30455;0.1,3.6546,0.30455;0.2,3.6546,0.30455;0.3,3.6546,0.30455;0.4,3.6546,0.30455;0.5,3.6546,0.30455;0.6,3.6546,0.30455;0.7,3.6546,0.30455;0.8,3.6546,0.30455;0.9,3.6546,0.30455;1,3.6546,0.30455;1,3.6546,0.30455",
"0,1;0.23566,0;0.86783,0.58125;1,1",
"131946373681101",
"0,2.4364,0.30455;0.1,2.4364,0.30455;0.2,2.4364,0.30455;0.3,2.4364,0.30455;0.4,2.4364,0.30455;0.5,2.4364,0.30455;0.6,2.4364,0.30455;0.7,2.4364,0.30455;0.8,2.4364,0.30455;0.9,2.4364,0.30455;1,2.4364,0.30455;1,2.4364,0.30455",
"0,0.12182,0",
"0,0.47451,1,0.68627;1,0.47451,1,0.68627",
"0,0;0.1,1.9623,0.48728;0.2,3.1868,0.48728;0.3,4.0533,0.48728;0.4,4.6947,0.48728;0.5,5.1761,0.48728;0.6,5.5343,0.48728;0.7,5.7927,0.48728;0.8,5.9659,0.48728;0.9,6.0634,0.48728;1,6.091,0.48728;1,6.091,0.48728",
"0.24364,0.24364",
"0,0;0.1,1.5698,0.6091;0.2,2.5494,0.6091;0.3,3.2426,0.6091;0.4,3.7558,0.6091;0.5,4.1408,0.6091;0.6,4.4275,0.6091;0.7,4.6341,0.6091;0.8,4.7728,0.6091;0.9,4.8507,0.6091;1,4.8728,0.6091;1,4.8728,0.6091",
"0,0;0.1,2.2458,0.36546;0.2,3.4437,0.36546;0.3,4.2533,0.36546;0.4,4.8394,0.36546;0.5,5.2735,0.36546;0.6,5.5942,0.36546;0.7,5.8244,0.36546;0.8,5.9787,0.36546;0.9,6.0658,0.36546;1,6.091,0.36546;1,6.091,0.36546",
"0,0;0.1,2.2993,0.54819;0.2,3.4885,0.54819;0.3,4.287,0.54819;0.4,4.8632,0.54819;0.5,5.2894,0.54819;0.6,5.6038,0.54819;0.7,5.8295,0.54819;0.8,5.9807,0.54819;0.9,6.0662,0.54819;1,6.091,0.54819;1,6.091,0.54819",
"0,0;0.1,1.5147,0.30455;0.2,2.4945,0.30455;0.3,3.1975,0.30455;0.4,3.7219,0.30455;0.5,4.1173,0.30455;0.6,4.4126,0.30455;0.7,4.6259,0.30455;0.8,4.7693,0.30455;0.9,4.85,0.30455;1,4.8728,0.30455;1,4.8728,0.30455",
"1.8273,2.4364",
"0,0.91364,0",
"0,0;0.1,1.1122,0.6091;0.2,2.0247,0.6091;0.3,2.7732,0.6091;0.4,3.3827,0.6091;0.5,3.8717,0.6091;0.6,4.2536,0.6091;0.7,4.5385,0.6091;0.8,4.7335,0.6091;0.9,4.8432,0.6091;1,4.8728,0.6091;1,4.8728,0.6091",
"0.91364,0.91364",
"1.2182,1.8273",
"0,0.43922,1,0.70196;1,0.43922,1,0.70196",
"0,1;0.11596,0;0.81421,0.28125;1,1",
"9.1364",
"3.0455",
"4.8728",
"0,2.955,0.36937;0.1,2.955,0.36937;0.2,2.955,0.36937;0.3,2.955,0.36937;0.4,2.955,0.36937;0.5,2.955,0.36937;0.6,2.955,0.36937;0.7,2.955,0.36937;0.8,2.955,0.36937;0.9,2.955,0.36937;1,2.955,0.36937;1,2.955,0.36937",
"0.036937,0.036937",
"0,0;0.1,2.8559,0.591;0.2,4.6381,0.591;0.3,5.8993,0.591;0.4,6.8329,0.591;0.5,7.5334,0.591;0.6,8.0549,0.591;0.7,8.4309,0.591;0.8,8.683,0.591;0.9,8.8249,0.591;1,8.865,0.591;1,8.865,0.591",
"0,10.342;0.1,10.342;0.2,10.342;0.3,10.342;0.4,10.342;0.5,10.342;0.6,10.342;0.7,10.342;0.8,10.342;0.9,10.342;1,10.342;1,10.342",
"0.00073875,0.00073875",
"0,0;0.1,3.3932,0.73875;0.2,5.6245,0.73875;0.3,7.2354,0.73875;0.4,8.4403,0.73875;0.5,9.3496,0.73875;0.6,10.029,0.73875;0.7,10.519,0.73875;0.8,10.847,0.73875;0.9,11.03,0.73875;1,11.081,0.73875;1,11.081,0.73875",
"0,4.4325,0.36937;0.1,4.4325,0.36937;0.2,4.4325,0.36937;0.3,4.4325,0.36937;0.4,4.4325,0.36937;0.5,4.4325,0.36937;0.6,4.4325,0.36937;0.7,4.4325,0.36937;0.8,4.4325,0.36937;0.9,4.4325,0.36937;1,4.4325,0.36937;1,4.4325,0.36937",
"0,1.1081,0",
"0,0;0.1,1.3489,0.73875;0.2,2.4557,0.73875;0.3,3.3635,0.73875;0.4,4.1028,0.73875;0.5,4.6958,0.73875;0.6,5.159,0.73875;0.7,5.5045,0.73875;0.8,5.7411,0.73875;0.9,5.8741,0.73875;1,5.91,0.73875;1,5.91,0.73875",
"1.1081,1.1081",
"0,0.14775,0",
"0,0;0.1,2.3799,0.591;0.2,3.8651,0.591;0.3,4.9161,0.591;0.4,5.6941,0.591;0.5,6.2778,0.591;0.6,6.7124,0.591;0.7,7.0257,0.591;0.8,7.2359,0.591;0.9,7.354,0.591;1,7.3875,0.591;1,7.3875,0.591",
"0.2955,0.2955",
"0,0;0.1,2.7239,0.44325;0.2,4.1767,0.44325;0.3,5.1587,0.44325;0.4,5.8695,0.44325;0.5,6.3961,0.44325;0.6,6.785,0.44325;0.7,7.0642,0.44325;0.8,7.2513,0.44325;0.9,7.357,0.44325;1,7.3875,0.44325;1,7.3875,0.44325",
"0,0;0.1,2.7887,0.66487;0.2,4.2311,0.66487;0.3,5.1995,0.66487;0.4,5.8984,0.66487;0.5,6.4152,0.66487;0.6,6.7966,0.66487;0.7,7.0704,0.66487;0.8,7.2538,0.66487;0.9,7.3575,0.66487;1,7.3875,0.66487;1,7.3875,0.66487",
"0,0;0.1,1.904,0.73875;0.2,3.0921,0.73875;0.3,3.9329,0.73875;0.4,4.5553,0.73875;0.5,5.0223,0.73875;0.6,5.3699,0.73875;0.7,5.6206,0.73875;0.8,5.7887,0.73875;0.9,5.8832,0.73875;1,5.91,0.73875;1,5.91,0.73875",
"0,0;0.1,1.8371,0.36937;0.2,3.0255,0.36937;0.3,3.8782,0.36937;0.4,4.5142,0.36937;0.5,4.9937,0.36937;0.6,5.3518,0.36937;0.7,5.6106,0.36937;0.8,5.7845,0.36937;0.9,5.8823,0.36937;1,5.91,0.36937;1,5.91,0.36937",
"2.2162,2.955",
"1.4775,2.2162",
"11.081",
"5.91",
"3.6937",
"0,0;0.1,2.5773,1;0.2,4.1856,1;0.3,5.3237,1;0.4,6.1662,1;0.5,6.7984,1;0.6,7.2689,1;0.7,7.6082,1;0.8,7.8358,1;0.9,7.9638,1;1,8,1;1,8,1",
"0,0;0.1,3.8659,0.8;0.2,6.2784,0.8;0.3,7.9855,0.8;0.4,9.2493,0.8;0.5,10.198,0.8;0.6,10.903,0.8;0.7,11.412,0.8;0.8,11.754,0.8;0.9,11.946,0.8;1,12,0.8;1,12,0.8",
"0,0;0.1,4.5931,1;0.2,7.6135,1;0.3,9.7941,1;0.4,11.425,1;0.5,12.656,1;0.6,13.575,1;0.7,14.239,1;0.8,14.683,1;0.9,14.931,1;1,15,1;1,15,1",
"0,6,0.5;0.1,6,0.5;0.2,6,0.5;0.3,6,0.5;0.4,6,0.5;0.5,6,0.5;0.6,6,0.5;0.7,6,0.5;0.8,6,0.5;0.9,6,0.5;1,6,0.5;1,6,0.5",
"0,4,0.5;0.1,4,0.5;0.2,4,0.5;0.3,4,0.5;0.4,4,0.5;0.5,4,0.5;0.6,4,0.5;0.7,4,0.5;0.8,4,0.5;0.9,4,0.5;1,4,0.5;1,4,0.5",
"0,0.75686,0.41569,1;1,0.75686,0.41569,1",
"0,1;0.17955,0;0.74938,0.225;1,1",
"110331394307225",
"0,0.67451,0.38824,1;1,0.67451,0.38824,1",
"0.5,0.75",
"0,0.12941,0.28235,0.56863;1,0.12941,0.28235,0.56863",
"0,20.395,2.3994;0.1,20.395,2.3994;0.2,20.395,2.3994;0.3,20.395,2.3994;0.4,20.395,2.3994;0.5,20.395,2.3994;0.6,20.395,2.3994;0.7,20.395,2.3994;0.8,20.395,2.3994;0.9,20.395,2.3994;1,20.395,2.3994;1,20.395,2.3994",
"0.0011997,0.0011997",
"0,1;0.18579,0.75625;0.83666,0.8625;1,1",
"5.388",
"0,1,0,0;0.15,1,0,1;0.3,0,0,1;0.45,0,1,1;0.6,0,1,0;0.75,1,1,0;1,1,0,0",
"14191603094",
"2.8392",
"3.29",
"9.2536",
"0,0.2,0.7451,1;1,0.2,0.7451,1",
"0,0;0.501,0.53333,0.066667;1,0",
"0,0,0.15;1,0.5,0.15",
"0,0.011765,0.60392,1;1,0.011765,0.60392,1",
"0,0,0.5;0.502,0,0.5;1,0,0.5",
"0,0,1;0.502,0,1;1,0,1",
"91823330391749",
"0,1;0.17603,0;0.82522,0;1,1",
"0,0.78431,0.27451,1;1,0.78431,0.27451,1",
"0,0;0.1,0.057774,0.057774;0.2,0.11169,0.11169;0.3,0.16526,0.16526;0.4,0.2204,0.2;0.5,0.27864,0.2;0.6,0.34151,0.2;0.7,0.41097,0.2;0.8,0.48982,0.2;0.9,0.58286,0.2;1,0.7,0.2;1,0.7,0.2",
"0,0;0.49875,0.975;0.79925,-1.5;1,0",
"0,1;0.50062,0;0.89638,0.33125;1,1",
"0,0.4;0.18454,0.6;0.37032,0.1125;0.59726,0.75;0.71571,0.2625;0.8217,0.7125;0.92145,0.225;1,0.4",
"0,1;0.12984,0;0.86392,0.325;1,1",
"79705556595545",
"0,0;0.1,0.049521,0.049521;0.2,0.095732,0.095732;0.3,0.14165,0.14165;0.4,0.18892,0.18892;0.5,0.23883,0.2;0.6,0.29273,0.2;0.7,0.35226,0.2;0.8,0.41985,0.2;0.9,0.49959,0.2;1,0.6,0.2;1,0.6,0.2",
"-1.35",
"0,0.89412,0.2,1;1,0.89412,0.2,1",
"0,0;0.1,0.33014,0.33014;0.2,0.63822,0.5;0.3,0.94433,0.5;0.4,1.2594,0.5;0.5,1.5922,0.5;0.6,1.9515,0.5;0.7,2.3484,0.5;0.8,2.799,0.5;0.9,3.3306,0.5;1,4,0.5;1,4,0.5",
"17511030724",
"99655586710070",
"0,0.78824,0.36863,1;1,0.78824,0.36863,1",
"0,0;0.1,0.41267,0.41267;0.2,0.79777,0.5;0.3,1.1804,0.5;0.4,1.5743,0.5;0.5,1.9903,0.5;0.6,2.4394,0.5;0.7,2.9355,0.5;0.8,3.4987,0.5;0.9,4.1633,0.5;1,5,0.5;1,5,0.5",
"0,0.33725,0.07451,0.37255;1,0.33725,0.07451,0.37255",
"-1.4",
"-1.3",
"0,1;0.50312,0;0.83396,0.40625;1,1",
"-1.05",
"0,0.43922,0.047059,0.59608;1,0.43922,0.047059,0.59608",
"0,1;0.50138,1.9672;0.79477,0.81967;1,0",
"5.3",
"0,0,1;0.1,1.9784,1;0.2,3.8583,1;0.3,5.7452,1;0.4,7.7004,1;0.5,9.7747,1;0.6,12.023,1;0.7,14.514,1;0.8,17.352,1;0.9,20.718,1;1,25,1;1,25,1",
"29,31",
"0,16,1;0.1,16,1;0.2,16,1;0.3,16,1;0.4,16,1;0.5,16,1;0.6,16,1;0.7,16,1;0.8,16,1;0.9,16,1;1,16,1;1,16,1",
"-5.1",
"0,0,1;0.1,2.1366,1;0.2,4.167,1;0.3,6.2048,1;0.4,8.3164,1;0.5,10.557,1;0.6,12.984,1;0.7,15.675,1;0.8,18.74,1;0.9,22.376,1;1,27,1;1,27,1",
"-5.4",
"-5.2",
"0,22,1;0.1,22,1;0.2,22,1;0.3,22,1;0.4,22,1;0.5,22,1;0.6,22,1;0.7,22,1;0.8,22,1;0.9,22,1;1,22,1;1,22,1",
"-5.25",
"-5.3",
"0,0;0.1,2.3758,0.5;0.2,3.5258,0.5;0.3,4.2885,0.5;0.4,4.8362,0.5;0.5,5.2401,0.5;0.6,5.5379,0.5;0.7,5.7516,0.5;0.8,5.8949,0.5;0.9,5.9763,0.5;1,6,0.5;1,6,0.5",
"0,1;0.16958,0.78125;0.82793,0.79375;1,1",
"0,0;0.1,1.5839,0.5;0.2,2.3505,0.5;0.3,2.859,0.5;0.4,3.2241,0.5;0.5,3.4934,0.5;0.6,3.6919,0.5;0.7,3.8344,0.5;0.8,3.9299,0.5;0.9,3.9842,0.5;1,4,0.5;1,4,0.5",
"0,0;0.1,1.1879,0.5;0.2,1.7629,0.5;0.3,2.1443,0.5;0.4,2.4181,0.5;0.5,2.6201,0.5;0.6,2.7689,0.5;0.7,2.8758,0.5;0.8,2.9475,0.5;0.9,2.9881,0.5;1,3,0.5;1,3,0.5",
"0,0;0.1,0.79195,0.5;0.2,1.1753,0.5;0.3,1.4295,0.5;0.4,1.6121,0.5;0.5,1.7467,0.5;0.6,1.846,0.5;0.7,1.9172,0.5;0.8,1.965,0.5;0.9,1.9921,0.5;1,2,0.5;1,2,0.5",
"0.5,1.5",
"0,1,0.29412,0.29412;1,1,0.29412,0.29412",
"15827006625",
"0,1,0.32157,0.32157;1,1,0.32157,0.32157",
"0,1;0.14464,0;0.84913,0;1,1",
"0,1,0.35294,0.35294;1,1,0.35294,0.35294",
"0,0;0.1,0.6867,0.3;0.2,1.0862,0.3;0.3,1.3625,0.3;0.4,1.5646,0.3;0.5,1.7152,0.3;0.6,1.8269,0.3;0.7,1.9072,0.3;0.8,1.961,0.3;0.9,1.9913,0.3;1,2,0.3;1,2,0.3",
"0,1;0.25436,0;0.84539,0.1875;1,1",
"89956780005603",
"14032692920",
"15484052560",
"0,0,0.4,1;1,0,0.4,1",
"0,0,0.31765,1;1,0,0.31765,1",
"0,1;0.22693,0.925;0.81421,0.9375;1,1",
"125040699215741",
"0,0;0.1,1.2553,0.5;0.2,2.2854,0.5;0.3,3.1302,0.5;0.4,3.8182,0.5;0.5,4.37,0.5;0.6,4.8011,0.5;0.7,5.1227,0.5;0.8,5.3428,0.5;0.9,5.4666,0.5;1,5.5,0.5;1,5.5,0.5",
"0,0;0.1,1.1412,0.5;0.2,2.0776,0.5;0.3,2.8456,0.5;0.4,3.4711,0.5;0.5,3.9728,0.5;0.6,4.3646,0.5;0.7,4.657,0.5;0.8,4.8571,0.5;0.9,4.9696,0.5;1,5,0.5;1,5,0.5",
"0,0;0.1,0.91296,0.3;0.2,1.6621,0.3;0.3,2.2765,0.3;0.4,2.7769,0.3;0.5,3.1782,0.3;0.6,3.4917,0.3;0.7,3.7256,0.3;0.8,3.8857,0.3;0.9,3.9757,0.3;1,4,0.3;1,4,0.3",
"0,0;0.1,0.5706,0.3;0.2,1.0388,0.3;0.3,1.4228,0.3;0.4,1.7355,0.3;0.5,1.9864,0.3;0.6,2.1823,0.3;0.7,2.3285,0.3;0.8,2.4285,0.3;0.9,2.4848,0.3;1,2.5,0.3;1,2.5,0.3",
"0,0;0.1,0.15977,0.1;0.2,0.29086,0.1;0.3,0.39839,0.1;0.4,0.48595,0.1;0.5,0.55619,0.1;0.6,0.61105,0.1;0.7,0.65198,0.1;0.8,0.67999,0.1;0.9,0.69575,0.1;1,0.7,0.1;1,0.7,0.1",
"0,0.16078,0.42745,1;1,0.16078,0.42745,1",
"0,1;0.25094,0.61875;0.78277,0.8;1,1",
"0,0.14902,0.65882,1;1,0.14902,0.65882,1",
"0,1;0.20849,0;0.79401,0.2875;1,1",
"0,2.2,0",
"0,1;0.29177,0.45625;0.83167,0.5625;1,1",
"0,7,0.5;0.1,7,0.5;0.2,7,0.5;0.3,7,0.5;0.4,7,0.5;0.5,7,0.5;0.6,7,0.5;0.7,7,0.5;0.8,7,0.5;0.9,7,0.5;1,7,0.5;1,7,0.5",
"0,1;0.24688,0;0.86035,0.33125;1,1",
"0,0;0.1,1.8744;0.2,3.6564;0.3,5.3337;0.4,6.8906;0.5,8.3072;0.6,9.5571;0.7,10.605;0.8,11.4;0.9,11.878;1,12;1,12",
"0,0;0.1,1.2496,0.5;0.2,2.4376,0.5;0.3,3.5558,0.5;0.4,4.5938,0.5;0.5,5.5382,0.5;0.6,6.3714,0.5;0.7,7.0697,0.5;0.8,7.6002,0.5;0.9,7.9189,0.5;1,8,0.5;1,8,0.5",
"0,1;0.24594,0.025;0.86534,0.2125;1,1",
"0,0;0.1,1.4058,0.5;0.2,2.7423,0.5;0.3,4.0003,0.5;0.4,5.168,0.5;0.5,6.2304,0.5;0.6,7.1678,0.5;0.7,7.9534,0.5;0.8,8.5502,0.5;0.9,8.9088,0.5;1,9,0.5;1,9,0.5",
"0,1;0.27681,0.59375;0.80923,0.69375;1,1",
"0,0;0.1,1.0934,0.5;0.2,2.1329,0.5;0.3,3.1113,0.5;0.4,4.0195,0.5;0.5,4.8459,0.5;0.6,5.575,0.5;0.7,6.186,0.5;0.8,6.6501,0.5;0.9,6.9291,0.5;1,7,0.5;1,7,0.5",
"0,1;0.25187,0.575;0.79551,0.68125;1,1",
"17113590856",
"0,0;0.1,2.343,2;0.2,4.5705,2;0.3,6.6671,2;0.4,8.6133,2;0.5,10.384,2;0.6,11.946,2;0.7,13.256,2;0.8,14.25,2;0.9,14.848,2;1,15,2;1,15,2",
"0,1;0.26185,0.3625;0.80923,0.69375;1,1",
"0,1;0.26933,0.35625;0.80923,0.69375;1,1",
"0,0;0.1,1.562,1.562;0.2,3.047,2;0.3,4.4448,2;0.4,5.7422,2;0.5,6.9227,2;0.6,7.9643,2;0.7,8.8372,2;0.8,9.5002,2;0.9,9.8987,2;1,10,2;1,10,2",
"0,1;0.2419,0.4875;0.85037,0.8;1,1",
"0,1;0.2419,0.84375;0.83915,0.88125;1,1",
"0,0;0.055556,3.5093,0.428;0.11111,4.2229,0.428;0.16667,4.6041,0.428;0.22222,4.8408,0.428;0.27778,4.998,0.428;0.33333,5.1064,0.428;0.38889,5.1825,0.428;0.44444,5.2364,0.428;0.5,5.2746,0.428;0.55556,5.3015,0.428;0.61111,5.32,0.428;0.66667,5.3325,0.428;0.72222,5.3406,0.428;0.77778,5.3455,0.428;0.83333,5.3482,0.428;0.88889,5.3495,0.428;0.94444,5.3499,0.428;1,5.35,0.428",
"0.00107,0.00107",
"0,0;0.055556,3.8226,0.428;0.11111,4.7587,0.428;0.16667,5.2892,0.428;0.22222,5.6315,0.428;0.27778,5.8657,0.428;0.33333,6.031,0.428;0.38889,6.1493,0.428;0.44444,6.2345,0.428;0.5,6.2957,0.428;0.55556,6.3393,0.428;0.61111,6.3697,0.428;0.66667,6.3904,0.428;0.72222,6.404,0.428;0.77778,6.4123,0.428;0.83333,6.4169,0.428;0.88889,6.4191,0.428;0.94444,6.4199,0.428;1,6.42,0.428",
"0,0;0.1,2.1571,0.5;0.2,2.5751,0.5;0.3,2.7751,0.5;0.4,2.8825,0.5;0.5,2.9419,0.5;0.6,2.9741,0.5;0.7,2.9903,0.5;0.8,2.9974,0.5;0.9,2.9997,0.5;1,3,0.5;1,3,0.5",
"12905962634",
"0,0.63529,0.63529,0.63529;1,0.63529,0.63529,0.63529",
"0,10.473;1,0",
"0.0015515,0.0015515",
"0,0;0.1,5.7522,0.5;0.2,6.8669,0.5;0.3,7.4001,0.5;0.4,7.6868,0.5;0.5,7.8451,0.5;0.6,7.9309,0.5;0.7,7.9742,0.5;0.8,7.9931,0.5;0.9,7.9992,0.5;1,8,0.5;1,8,0.5",
"0,0;0.1,5.2456,0.48636;0.2,6.2621,0.48636;0.3,6.7484,0.48636;0.4,7.0098,0.48636;0.5,7.1542,0.48636;0.6,7.2324,0.48636;0.7,7.2719,0.48636;0.8,7.2892,0.48636;0.9,7.2947,0.48636;1,7.2955,0.48636;1,7.2955,0.48636",
"0,0;0.1,4.6018,0.5;0.2,5.4935,0.5;0.3,5.9201,0.5;0.4,6.1494,0.5;0.5,6.2761,0.5;0.6,6.3447,0.5;0.7,6.3793,0.5;0.8,6.3945,0.5;0.9,6.3994,0.5;1,6.4,0.5;1,6.4,0.5",
"0,0.01,0",
"0,0;0.1,5.0332,0.5;0.2,6.0085,0.5;0.3,6.4751,0.5;0.4,6.7259,0.5;0.5,6.8645,0.5;0.6,6.9395,0.5;0.7,6.9774,0.5;0.8,6.994,0.5;0.9,6.9993,0.5;1,7,0.5;1,7,0.5",
"0,0;0.1,0.15694,0.15694;0.2,0.30686,0.30686;0.3,0.45798,0.45798;0.4,0.61497,0.5;0.5,0.78173,0.5;0.6,0.96245,0.5;0.7,1.1625,0.5;0.8,1.3901,0.5;0.9,1.6592,0.5;1,2,0.5;1,2,0.5",
"0,0.82745,0.77647,0.77647;1,0.82745,0.77647,0.77647",
"0,0.37255,0.16863,0.035294;1,0.37255,0.16863,0.035294",
"0,0;0.1,1.4382,0.5;0.2,2.3432,0.5;0.3,2.9855,0.5;0.4,3.4618,0.5;0.5,3.8195,0.5;0.6,4.0859,0.5;0.7,4.2781,0.5;0.8,4.407,0.5;0.9,4.4795,0.5;1,4.5,0.5;1,4.5,0.5",
"0,0.95;0.21322,0.55;0.85411,0.7375;1,1",
"0,0.95;0.21571,0;0.80299,0.2625;1,1",
"0,1,0.39216,0.20784;1,1,0.39216,0.20784",
"0,2,0.4;0.1,2,0.4;0.2,2,0.4;0.3,2,0.4;0.4,2,0.4;0.5,2,0.4;0.6,2,0.4;0.7,2,0.4;0.8,2,0.4;0.9,2,0.4;1,2,0.4;1,2,0.4",
"15190793821",
"0,0.61569,1,0.96863;1,0.61569,1,0.96863",
"0,18.474,2.3092;0.1,18.474,2.3092;0.2,18.474,2.3092;0.3,18.474,2.3092;0.4,18.474,2.3092;0.5,18.474,2.3092;0.6,18.474,2.3092;0.7,18.474,2.3092;0.8,18.474,2.3092;0.9,18.474,2.3092;1,18.474,2.3092;1,18.474,2.3092",
"0.0023092,0.0023092",
"0,1;0.20449,0.73125;0.83791,0.8375;1,1",
"0,1;0.21072,0.71875;0.82918,0.85;1,1",
"0,0.6549,0.98431,1;1,0.6549,0.98431,1",
"0,32.329,4.6185;0.1,32.329,4.6185;0.2,32.329,4.6185;0.3,32.329,4.6185;0.4,32.329,4.6185;0.5,32.329,4.6185;0.6,32.329,4.6185;0.7,32.329,4.6185;0.8,32.329,4.6185;0.9,32.329,4.6185;1,32.329,4.6185;1,32.329,4.6185",
"0,1;0.20449,0.8625;0.85661,0.925;1,1",
"0,1,0.49412,0.054902;1,1,0.49412,0.054902",
"0,0;0.1,0.34742,0.34742;0.2,0.68189,0.5;0.3,1.0203,0.5;0.4,1.3727,0.5;0.5,1.7478,0.5;0.6,2.1548,0.5;0.7,2.606,0.5;0.8,3.1197,0.5;0.9,3.7281,0.5;1,4.5,0.5;1,4.5,0.5",
"2394884203",
"0,1,0.78431,0.12941;1,1,0.78431,0.12941",
"0,1,0.47451,0.098039;1,1,0.47451,0.098039",
"132125856027392",
"0,1,0.53333,0.062745;1,1,0.53333,0.062745",
"-0.64",
"0,0;0.1,0.75701,0.3;0.2,1.4711,0.3;0.3,2.1374,0.3;0.4,2.7499,0.3;0.5,3.3012,0.3;0.6,3.7818,0.3;0.7,4.1793,0.3;0.8,4.4771,0.3;0.9,4.6544,0.3;1,4.7,0.3;1,4.7,0.3",
"0,1;0.18102,0.2625;0.46941,0;0.86517,0.375;1,1",
"0,0;0.1,0.64426,0.3;0.2,1.252,0.3;0.3,1.8191,0.3;0.4,2.3404,0.3;0.5,2.8096,0.3;0.6,3.2186,0.3;0.7,3.5568,0.3;0.8,3.8103,0.3;0.9,3.9612,0.3;1,4,0.3;1,4,0.3",
"0,1;0.44444,0;0.87266,0.29375;1,1",
"10537588488",
"0,0.56471,0.56471,0.56471;1,0.56471,0.56471,0.56471",
"0,1;0.49313,0.68125;0.84894,0.9375;1,1",
"0,0;0.1,0.4832,0.3;0.2,0.939,0.3;0.3,1.3643,0.3;0.4,1.7553,0.3;0.5,2.1072,0.3;0.6,2.4139,0.3;0.7,2.6676,0.3;0.8,2.8577,0.3;0.9,2.9709,0.3;1,3,0.3;1,3,0.3",
"0,1;0.49813,0;0.88764,0.35;1,1",
"15232760101",
"0,0.3451,0.3451,0.3451;1,0.3451,0.3451,0.3451",
"0,1.3,0.2;0.1,1.3,0.2;0.2,1.3,0.2;0.3,1.3,0.2;0.4,1.3,0.2;0.5,1.3,0.2;0.6,1.3,0.2;0.7,1.3,0.2;0.8,1.3,0.2;0.9,1.3,0.2;1,1.3,0.2;1,1.3,0.2",
"0,0.33725,0.33725,0.33725;1,0.33725,0.33725,0.33725",
"0,0.58039,0.58039,0.58039;1,0.58039,0.58039,0.58039",
"0,0.36863,0.36863,0.36863;1,0.36863,0.36863,0.36863",
"-140,-110",
"0,1;0.49813,0;0.88015,0.34375;1,1",
"110,140",
"-100,-80",
"0,0.53333,0.53333,0.53333;1,0.53333,0.53333,0.53333",
"18824145778",
"0,1;0.13358,0.2;0.83895,0.3125;1,1",
"0,0,2;0.1,0.87066,2;0.2,3.3832,2;0.3,7.292,2;0.4,12.218,2;0.5,17.667,2;0.6,23.086,2;0.7,27.93,2;0.8,31.737,2;0.9,34.164,2;1,35,2;1,35,2",
"-4.7",
"0,0,2;0.1,0.74628,2;0.2,2.8999,2;0.3,6.2503,2;0.4,10.472,2;0.5,15.143,2;0.6,19.788,2;0.7,23.94,2;0.8,27.203,2;0.9,29.283,2;1,30,2;1,30,2",
"102173117156361",
"http://www.roblox.com/asset/?id=13989966715",
"0,0.41569,0.41569,0.41569;1,0.41569,0.41569,0.41569",
"-4.9",
"-4.8",
"86084100736490",
"0,0.34118,0.34902,0.39216;1,0.34118,0.34902,0.39216",
"",
"0.44739",
"0,0.72549,0.69804,0.69804;1,0.72549,0.69804,0.69804",
"0,0;0.1,0.28546,0.2;0.2,0.53154,0.2;0.3,0.74393,0.2;0.4,0.92677,0.2;0.5,1.0831,0.2;0.6,1.215,0.2;0.7,1.3238,0.2;0.8,1.4097,0.2;0.9,1.4713,0.2;1,1.5,0.2;1,1.5,0.2",
"0,0.225,0.05;1,1.05,0.15",
"0,1;0.26185,0.76875;0.81671,0.91875;1,1",
"346519018",
"15,25",
"16895148317",
"0,0;0.1,2.6857,0.7;0.2,4.044,0.7;0.3,4.9521,0.7;0.4,5.6064,0.7;0.5,6.0899,0.7;0.6,6.4465,0.7;0.7,6.7026,0.7;0.8,6.8744,0.7;0.9,6.9717,0.7;1,7,0.7;1,7,0.7",
"0,0.3539,0",
"0,0;0.1,1.9009,0.49546;0.2,2.8624,0.49546;0.3,3.5051,0.49546;0.4,3.9682,0.49546;0.5,4.3104,0.49546;0.6,4.5629,0.49546;0.7,4.7441,0.49546;0.8,4.8657,0.49546;0.9,4.9346,0.49546;1,4.9546,0.49546;1,4.9546,0.49546",
"0.7078,0.7078",
"0,0;0.1,1.7601,0.3539;0.2,2.8987,0.3539;0.3,3.7157,0.3539;0.4,4.3251,0.3539;0.5,4.7845,0.3539;0.6,5.1276,0.3539;0.7,5.3756,0.3539;0.8,5.5421,0.3539;0.9,5.6359,0.3539;1,5.6624,0.3539;1,5.6624,0.3539",
"1.4156,2.1234",
"0,1.4156,0",
"0,0;0.1,0.20205,0.14156;0.2,0.37623,0.14156;0.3,0.52655,0.14156;0.4,0.65597,0.14156;0.5,0.7666,0.14156;0.6,0.85996,0.14156;0.7,0.93696,0.14156;0.8,0.9978,0.14156;0.9,1.0414,0.14156;1,1.0617,0.14156;1,1.0617,0.14156",
"0.07078,0.07078",
"0,0;0.1,2.7135,0.49546;0.2,3.6732,0.49546;0.3,4.2923,0.49546;0.4,4.7319,0.49546;0.5,5.0546,0.49546;0.6,5.2919,0.49546;0.7,5.4623,0.49546;0.8,5.5771,0.49546;0.9,5.6427,0.49546;1,5.6624,0.49546;1,5.6624,0.49546",
"0.03539,0.03539",
"0,8.4936;0.1,8.4936;0.2,8.4936;0.3,8.4936;0.4,8.4936;0.5,8.4936;0.6,8.4936;0.7,8.4936;0.8,8.4936;0.9,8.4936;1,8.4936;1,8.4936",
"0.0007078,0.0007078",
"0,6.4471;0.1,6.4471;0.2,6.4471;0.3,6.4471;0.4,6.4471;0.5,6.4471;0.6,6.4471;0.7,6.4471;0.8,6.4471;0.9,6.4471;1,6.4471;1,6.4471",
"0.00053726,0.00053726",
"0,0.26863,0",
"0,0;0.1,1.4429,0.37608;0.2,2.1727,0.37608;0.3,2.6606,0.37608;0.4,3.0121,0.37608;0.5,3.2718,0.37608;0.6,3.4635,0.37608;0.7,3.601,0.37608;0.8,3.6933,0.37608;0.9,3.7456,0.37608;1,3.7608,0.37608;1,3.7608,0.37608",
"0.53726,0.53726",
"0,1.0745,0",
"0,0;0.1,0.15337,0.10745;0.2,0.28558,0.10745;0.3,0.39968,0.10745;0.4,0.49792,0.10745;0.5,0.5819,0.10745;0.6,0.65276,0.10745;0.7,0.71121,0.10745;0.8,0.75739,0.10745;0.9,0.79049,0.10745;1,0.80589,0.10745;1,0.80589,0.10745",
"0.053726,0.053726",
"0,0;0.1,1.336,0.26863;0.2,2.2003,0.26863;0.3,2.8204,0.26863;0.4,3.283,0.26863;0.5,3.6317,0.26863;0.6,3.8921,0.26863;0.7,4.0804,0.26863;0.8,4.2068,0.26863;0.9,4.278,0.26863;1,4.2981,0.26863;1,4.2981,0.26863",
"1.0745,1.6118",
"0,0;0.1,1.6108,0.8;0.2,2.616,0.8;0.3,3.3273,0.8;0.4,3.8539,0.8;0.5,4.249,0.8;0.6,4.5431,0.8;0.7,4.7552,0.8;0.8,4.8974,0.8;0.9,4.9774,0.8;1,5,0.8;1,5,0.8",
"0.026863,0.026863",
"0,1;0.21446,0;0.86035,0.46875;1,1",
"0,0;0.50249,1.8125;1,0",
"0,1.95;0.49626,-1.05;1,1.6875",
"0,-0.5,0",
"0,0.46275,0.11765,0.12157;1,0.46275,0.11765,0.12157",
"0,1;0.49813,0;0.49813,0;1,1",
"12934685982",
"0,1.8;1,1.8",
"111264901914115",
"0,1;0.094881,0.09375;0.50312,0.00625;0.85893,0.2125;1,1",
"0,3,0.3;1,3,0.3",
"0,0.26275,0.8902,0.26275;1,0.26275,0.8902,0.26275",
"8.1",
"0,0.55294,0.37255,0.058824;1,0.55294,0.37255,0.058824",
"16511790647",
"0,0.12549,0.098039,0.8902;1,0.12549,0.098039,0.8902",
"12.1",
"0,0.24314,0.13333,0.043137;1,0.24314,0.13333,0.043137",
"0,1;0.17603,0;0.85268,0;1,1",
"122444698084322",
"0,0.8902,0.8902,0.8902;1,0.8902,0.8902,0.8902",
"0,6.5,0.5;1,6.5,0.5",
"-4.5",
"0,0.8902,0.52549,0.16471;1,0.8902,0.52549,0.16471",
"-4.95",
"0,8.5,0.5;1,8.5,0.5",
"0,0.32787,0.32787;0.202,1.5,0.357;1,1.5,0.5",
"0,1;0.50062,0.33125;1,1",
"0,0.15294,0.38431,0.7098;1,0.15294,0.38431,0.7098",
"0,0.8,0.15;0.1,0.8,0.15;0.2,0.8,0.15;0.3,0.8,0.15;0.4,0.8,0.15;0.5,0.8,0.15;0.6,0.8,0.15;0.7,0.8,0.15;0.8,0.8,0.15;0.9,0.8,0.15;1,0.8,0.15;1,0.8,0.15",
"0,1;0.21197,0;0.81796,0.49375;1,1",
"0,0;0.1,0.45931,0.3;0.2,0.76135,0.3;0.3,0.97941,0.3;0.4,1.1425,0.3;0.5,1.2656,0.3;0.6,1.3575,0.3;0.7,1.4239,0.3;0.8,1.4683,0.3;0.9,1.4931,0.3;1,1.5,0.3;1,1.5,0.3",
"0,1;0.19825,0.575;0.79302,0.7625;1,1",
"12853318983",
"0,1;0.16833,0;0.86658,0.21875;1,1",
"0,1,0.91765,0.29412;1,1,0.91765,0.29412",
"0,0;0.1,0.32763,0.21399;0.2,0.54308,0.21399;0.3,0.69862,0.21399;0.4,0.81496,0.21399;0.5,0.90277,0.21399;0.6,0.96834,0.21399;0.7,1.0157,0.21399;0.8,1.0473,0.21399;0.9,1.065,0.21399;1,1.07,0.21399;1,1.07,0.21399",
"0,7.1331;1,7.1331",
"0,0;0.1,2.3928,0.49932;0.2,3.2391,0.49932;0.3,3.785,0.49932;0.4,4.1727,0.49932;0.5,4.4572,0.49932;0.6,4.6665,0.49932;0.7,4.8168,0.49932;0.8,4.9179,0.49932;0.9,4.9758,0.49932;1,4.9932,0.49932;1,4.9932,0.49932",
"0,0.57065,0.107;0.1,0.57065,0.107;0.2,0.57065,0.107;0.3,0.57065,0.107;0.4,0.57065,0.107;0.5,0.57065,0.107;0.6,0.57065,0.107;0.7,0.57065,0.107;0.8,0.57065,0.107;0.9,0.57065,0.107;1,0.57065,0.107;1,0.57065,0.107",
"3.5666,4.9932",
"0,0;0.1,1.7738,0.35666;0.2,2.9213,0.35666;0.3,3.7446,0.35666;0.4,4.3587,0.35666;0.5,4.8218,0.35666;0.6,5.1675,0.35666;0.7,5.4174,0.35666;0.8,5.5853,0.35666;0.9,5.6798,0.35666;1,5.7065,0.35666;1,5.7065,0.35666",
"0,0.71331,0",
"0.71331,0.71331",
"0,0;0.1,1.9868,0.41459;0.2,2.6894,0.41459;0.3,3.1427,0.41459;0.4,3.4646,0.41459;0.5,3.7009,0.41459;0.6,3.8746,0.41459;0.7,3.9994,0.41459;0.8,4.0834,0.41459;0.9,4.1315,0.41459;1,4.1459,0.41459;1,4.1459,0.41459",
"0.00059227,0.00059227",
"0,5.9227;1,5.9227",
"0,0;0.1,0.27204,0.17768;0.2,0.45092,0.17768;0.3,0.58007,0.17768;0.4,0.67667,0.17768;0.5,0.74958,0.17768;0.6,0.80402,0.17768;0.7,0.84331,0.17768;0.8,0.86961,0.17768;0.9,0.88432,0.17768;1,0.8884,0.17768;1,0.8884,0.17768",
"0,0.47381,0.08884;0.1,0.47381,0.08884;0.2,0.47381,0.08884;0.3,0.47381,0.08884;0.4,0.47381,0.08884;0.5,0.47381,0.08884;0.6,0.47381,0.08884;0.7,0.47381,0.08884;0.8,0.47381,0.08884;0.9,0.47381,0.08884;1,0.47381,0.08884;1,0.47381,0.08884",
"2.9613,4.1459",
"0,0.59227,0",
"0,0;0.1,1.0814,0.59227;0.2,1.9688,0.59227;0.3,2.6966,0.59227;0.4,3.2893,0.59227;0.5,3.7647,0.59227;0.6,4.1361,0.59227;0.7,4.4131,0.59227;0.8,4.6027,0.59227;0.9,4.7094,0.59227;1,4.7381,0.59227;1,4.7381,0.59227",
"0.59227,0.59227",
"0,0;0.1,1.4728,0.29613;0.2,2.4256,0.29613;0.3,3.1092,0.29613;0.4,3.6191,0.29613;0.5,4.0035,0.29613;0.6,4.2906,0.29613;0.7,4.4981,0.29613;0.8,4.6375,0.29613;0.9,4.716,0.29613;1,4.7381,0.29613;1,4.7381,0.29613",
"1.1845,1.7768",
"0,0;0.1,2.2706,0.41459;0.2,3.0736,0.41459;0.3,3.5917,0.41459;0.4,3.9596,0.41459;0.5,4.2295,0.41459;0.6,4.4282,0.41459;0.7,4.5707,0.41459;0.8,4.6667,0.41459;0.9,4.7217,0.41459;1,4.7381,0.41459;1,4.7381,0.41459",
"0.029613,0.029613",
"0,0.11845,0",
"0,1,0.2;1,0.4,0.1",
"0,1,0.80392,0.34118;1,1,0.80392,0.34118",
"0,1;0.49563,0;0.82647,0.4;1,1",
"0,0;0.1,0.15441,0.15441;0.2,0.30306,0.2;0.3,0.45347,0.2;0.4,0.61011,0.2;0.5,0.77679,0.2;0.6,0.95767,0.2;0.7,1.1582,0.2;0.8,1.3865,0.2;0.9,1.6569,0.2;1,2,0.2;1,2,0.2",
"0,1,0.66667,0.12941;1,1,0.66667,0.12941",
"0,0;0.1,0.14585,0.14585;0.2,0.28738,0.2;0.3,0.43112,0.2;0.4,0.581,0.2;0.5,0.74044,0.2;0.6,0.91322,0.2;0.7,1.1043,0.2;0.8,1.3212,0.2;0.9,1.577,0.2;1,1.9,0.2;1,1.9,0.2",
"0,1;0.22597,0;0.82522,0.2875;1,1",
"0,0;0.1,0.11581,0.11581;0.2,0.2273,0.2;0.3,0.3401,0.2;0.4,0.45758,0.2;0.5,0.58259,0.2;0.6,0.71825,0.2;0.7,0.86865,0.2;0.8,1.0399,0.2;0.9,1.2427,0.2;1,1.5,0.2;1,1.5,0.2",
"0,0.49804,0.49804,0.49804;1,0.49804,0.49804,0.49804",
"0,1;0.2372,0.49375;0.5206,0.5625;0.81273,0.80625;1,1",
"0,1,0.72549,0.3451;1,1,0.72549,0.3451",
"3,3.6",
"0,0.32157,0.67059,1;1,0.32157,0.67059,1",
"0,2.4,0.3;1,2.4,0.3",
"0,0.25882,0.6549,1;1,0.25882,0.6549,1",
"0,0;0.501,1,0.3;1,0",
"11037772334",
"0,1,0.60784,0.16078;1,1,0.60784,0.16078",
"0.2,0.23",
"0,0;0.5,3,0.3;1,0",
"0,1;0.32335,0;0.7965,0.1875;1,1",
"0,1,0.73725,0.20784;1,1,0.73725,0.20784",
"0,3.7,0.3;1,3.7,0.3",
"0,1;0.2809,0;0.76404,0.3125;1,1",
"0,1,0.62745,0.16863;1,1,0.62745,0.16863",
"0,1;0.19351,0;0.77403,0.25625;1,1",
"0,1,0.75294,0.2549;1,1,0.75294,0.2549",
"0,1,0.67059,0.2902;1,1,0.67059,0.2902",
"0,0;0.1,0.4832,0.4832;0.2,0.939,0.5;0.3,1.3643,0.5;0.4,1.7553,0.5;0.5,2.1072,0.5;0.6,2.4139,0.5;0.7,2.6676,0.5;0.8,2.8577,0.5;0.9,2.9709,0.5;1,3,0.5;1,3,0.5",
"0,1,0.63922,0.2;1,1,0.63922,0.2",
"0,0;0.1,0.40267,0.3;0.2,0.7825,0.3;0.3,1.1369,0.3;0.4,1.4627,0.3;0.5,1.756,0.3;0.6,2.0116,0.3;0.7,2.223,0.3;0.8,2.3814,0.3;0.9,2.4758,0.3;1,2.5,0.3;1,2.5,0.3",
"0,1;0.17353,0;0.83645,0.25;1,1",
"0,0.54902,0.54902,0.54902;1,0.54902,0.54902,0.54902",
"0,1,0.61569,0.22745;1,1,0.61569,0.22745",
"0,1;0.09613,0.48125;0.88015,0.49375;1,1",
"18762827354",
"0,1,0.42745,0.098039;1,1,0.42745,0.098039",
"0,0.26,0.1;1,0.26,0.1",
"0,1;0.24469,0;0.7965,0.26875;1,1",
"0,0.49412,0.49412,0.49412;1,0.49412,0.49412,0.49412",
"0,1;0.36954,0.68125;0.82772,0.81875;1,1",
"0,0;0.1,0.099794,0.099794;0.2,0.19663,0.19663;0.3,0.29498,0.29498;0.4,0.39753,0.3;0.5,0.50662,0.3;0.6,0.62484,0.3;0.7,0.75558,0.3;0.8,0.90399,0.3;0.9,1.079,0.3;1,1.3,0.3;1,1.3,0.3",
"0,1;0.20974,0;0.72285,0.34375;1,1",
"0,0.7,0.1;1,0.7,0.1",
"0,1,0.56471,0.12549;1,1,0.56471,0.12549",
"0,1;0.29426,0.63125;0.85536,0.80625;1,1",
"0,1,0.52549,0.13725;1,1,0.52549,0.13725",
"0,0;0.1,4.2176,0.9;0.2,6.3538,0.9;0.3,7.782,0.9;0.4,8.8109,0.9;0.5,9.571,0.9;0.6,10.132,0.9;0.7,10.534,0.9;0.8,10.803,0.9;0.9,10.956,0.9;1,11,0.9;1,11,0.9",
"0,1,0.53333,0.15294;1,1,0.53333,0.15294",
"0,0;0.1,1.6445,0.33065;0.2,2.7083,0.33065;0.3,3.4716,0.33065;0.4,4.0409,0.33065;0.5,4.4702,0.33065;0.6,4.7907,0.33065;0.7,5.0224,0.33065;0.8,5.178,0.33065;0.9,5.2656,0.33065;1,5.2904,0.33065;1,5.2904,0.33065",
"1.3226,1.9839",
"0,0;0.1,2.5355,0.59517;0.2,3.8198,0.59517;0.3,4.6784,0.59517;0.4,5.2969,0.59517;0.5,5.7539,0.59517;0.6,6.0909,0.59517;0.7,6.3327,0.59517;0.8,6.4948,0.59517;0.9,6.5864,0.59517;1,6.613,0.59517;1,6.613,0.59517",
"0.033065,0.033065",
"0,0;0.1,2.7891,0.59517;0.2,4.2018,0.59517;0.3,5.1463,0.59517;0.4,5.8266,0.59517;0.5,6.3293,0.59517;0.6,6.7,0.59517;0.7,6.966,0.59517;0.8,7.1442,0.59517;0.9,7.2451,0.59517;1,7.2743,0.59517;1,7.2743,0.59517",
"0,0.6613,0",
"0,0;0.1,1.2075,0.6613;0.2,2.1983,0.6613;0.3,3.0109,0.6613;0.4,3.6727,0.6613;0.5,4.2035,0.6613;0.6,4.6181,0.6613;0.7,4.9275,0.6613;0.8,5.1392,0.6613;0.9,5.2583,0.6613;1,5.2904,0.6613;1,5.2904,0.6613",
"0.6613,0.6613",
"0,0.13226,0",
"0.26452,0.26452",
"0,0.6613;1,0.6613",
"4.6291,9.9195",
"0,7.9356;0.1,7.9356;0.2,7.9356;0.3,7.9356;0.4,7.9356;0.5,7.9356;0.6,7.9356;0.7,7.9356;0.8,7.9356;0.9,7.9356;1,7.9356;1,7.9356",
"0.0006613,0.0006613",
"0,0.54026,0",
"0,0;0.1,0.98648,0.54026;0.2,1.7959,0.54026;0.3,2.4598,0.54026;0.4,3.0005,0.54026;0.5,3.4341,0.54026;0.6,3.7729,0.54026;0.7,4.0256,0.54026;0.8,4.1986,0.54026;0.9,4.2959,0.54026;1,4.3221,0.54026;1,4.3221,0.54026",
"0.54026,0.54026",
"0,0;0.1,1.3435,0.27013;0.2,2.2126,0.27013;0.3,2.8362,0.27013;0.4,3.3013,0.27013;0.5,3.652,0.27013;0.6,3.9139,0.27013;0.7,4.1032,0.27013;0.8,4.2303,0.27013;0.9,4.3019,0.27013;1,4.3221,0.27013;1,4.3221,0.27013",
"1.0805,1.6208",
"0,0.54026;1,0.54026",
"3.7818,8.104",
"0,0;0.1,2.0715,0.48624;0.2,3.1207,0.48624;0.3,3.8221,0.48624;0.4,4.3275,0.48624;0.5,4.7008,0.48624;0.6,4.9761,0.48624;0.7,5.1736,0.48624;0.8,5.306,0.48624;0.9,5.3809,0.48624;1,5.4026,0.48624;1,5.4026,0.48624",
"0.027013,0.027013",
"0,0;0.1,2.2786,0.48624;0.2,3.4327,0.48624;0.3,4.2044,0.48624;0.4,4.7602,0.48624;0.5,5.1708,0.48624;0.6,5.4737,0.48624;0.7,5.691,0.48624;0.8,5.8367,0.48624;0.9,5.919,0.48624;1,5.9429,0.48624;1,5.9429,0.48624",
"0,0.10805,0",
"0.21611,0.21611",
"0,6.4832;0.1,6.4832;0.2,6.4832;0.3,6.4832;0.4,6.4832;0.5,6.4832;0.6,6.4832;0.7,6.4832;0.8,6.4832;0.9,6.4832;1,6.4832;1,6.4832",
"0.00054026,0.00054026",
"0,0.92157,0.48627,1;1,0.92157,0.48627,1",
"6337277439",
"0,1.25;1,1.25",
"6337281108",
"0,1,0.57647,0.96471;1,1,0.57647,0.96471",
"0,0;0.1,0.24876,0.24876;0.2,0.96663,0.96663;0.3,2.0834,1.5;0.4,3.4908,1.5;0.5,5.0478,1.5;0.6,6.5959,1.5;0.7,7.98,1.5;0.8,9.0676,1.5;0.9,9.7611,1.5;1,10,1.5;1,10,1.5",
"0,0.8875;0.29338,0;1,1",
"0,0;0.1,0.21145,0.21145;0.2,0.82163,0.82163;0.3,1.7709,1.5;0.4,2.9672,1.5;0.5,4.2906,1.5;0.6,5.6065,1.5;0.7,6.783,1.5;0.8,7.7075,1.5;0.9,8.2969,1.5;1,8.5,1.5;1,8.5,1.5",
"0,0.8875;0.29338,0;0.90262,0.7;1,1",
"0,0;0.1,0.22388,0.22388;0.2,0.86997,0.86997;0.3,1.8751,1.5;0.4,3.1417,1.5;0.5,4.543,1.5;0.6,5.9363,1.5;0.7,7.182,1.5;0.8,8.1608,1.5;0.9,8.785,1.5;1,9,1.5;1,9,1.5",
"0,0.89804,0.49412,1;1,0.89804,0.49412,1",
"0,0;0.1,0.19901,0.19901;0.2,0.7733,0.7733;0.3,1.6667,1.5;0.4,2.7926,1.5;0.5,4.0382,1.5;0.6,5.2767,1.5;0.7,6.384,1.5;0.8,7.2541,1.5;0.9,7.8089,1.5;1,8,1.5;1,8,1.5",
"0,1,0.41961,0.95294;1,1,0.41961,0.95294",
"82925725443246",
"0,1;0.10237,0.34375;0.80025,0.3875;1,1",
"0,0.23529,0.52941,1;1,0.23529,0.52941,1",
"0,0;0.0399,2,0.5;0.953,2,0.5;1,0",
"0,-1.725;0.031172,1.65,0.10375;0.0661,-0.0375,0.5;0.9015,-0.0375,0.5;0.93017,2.0625,0.34177;1,-0.225",
"0,1;0.21072,0;0.84289,0;1,1",
"6318050703",
"0,0.43922,0.75686,1;1,0.43922,0.75686,1",
"0,1.5,0.25;0.1,1.5,0.25;0.2,1.5,0.25;0.3,1.5,0.25;0.4,1.5,0.25;0.5,1.5,0.25;0.6,1.5,0.25;0.7,1.5,0.25;0.8,1.5,0.25;0.9,1.5,0.25;1,1.5,0.25;1,1.5,0.25",
"0,1;0.19825,0.65;0.81671,0.66875;1,1",
"603193846",
"0,1;0.202,0;0.7207,0;0.74938,1;0.76933,0;0.79426,1;0.81172,0;0.83791,1;0.85661,0;0.88279,1;0.90524,0;1,1",
"17850331753",
"0,2.3,0.3;0.1,2.3,0.3;0.2,2.3,0.3;0.3,2.3,0.3;0.4,2.3,0.3;0.5,2.3,0.3;0.6,2.3,0.3;0.7,2.3,0.3;0.8,2.3,0.3;0.9,2.3,0.3;1,2.3,0.3;1,2.3,0.3",
"0,0.27843,0.60392,1;1,0.27843,0.60392,1",
"0,1;0.069825,0;0.71945,0;1,1",
"0,0.61961,0.61961,0.61961;1,0.61961,0.61961,0.61961",
"0,2.4,0.5;1,2.4,0.5",
"0,1;0.31336,0.0125;0.75406,0.34375;1,1",
"0,0.46275,0.46275,0.46275;1,0.46275,0.46275,0.46275",
"0,0;0.1,0.22828,0.22828;0.2,0.44787,0.3;0.3,0.66988,0.3;0.4,0.90064,0.3;0.5,1.1455,0.3;0.6,1.41,0.3;0.7,1.7017,0.3;0.8,2.0314,0.3;0.9,2.4179,0.3;1,2.9,0.3;1,2.9,0.3",
"0,1;0.38327,0;0.82772,0.3125;1,1",
"17062564588",
"0,0.52941,0.52941,0.52941;1,0.52941,0.52941,0.52941",
"280,280",
"0,2.5,0.3;0.1,2.5384,0.3;0.2,2.5756,0.3;0.3,2.6135,0.3;0.4,2.6529,0.3;0.5,2.6949,0.3;0.6,2.7403,0.3;0.7,2.7906,0.3;0.8,2.8477,0.3;0.9,2.915,0.3;1,3,0.3;1,3,0.3",
"0,1;0.18976,0;0.75281,0.28125;1,1",
"118195003770928",
"140513424356959",
"0,2.3,0.5;1,2.3,0.5",
"66",
"-60,60",
"0,0.15;1,0.15",
"9,9",
"0,1;0.125,0;1,1",
"0,0.44314,1,0.41176;1,0.44314,1,0.41176",
"0,0;0.49875,8.125;1,0",
"33",
"0,0.64706,1,0.24314;1,0.64706,1,0.24314",
"0,0;0.1,0.40489,0.40489;0.2,0.78869,0.5;0.3,1.1725,0.5;0.4,1.5685,0.5;0.5,1.9866,0.5;0.6,2.4374,0.5;0.7,2.9343,0.5;0.8,3.4974,0.5;0.9,4.1612,0.5;1,5,0.5;1,5,0.5",
"0,1;0.26217,0;0.84644,0.3125;1,1",
"0,0;0.1,0.12147,0.12147;0.2,0.23661,0.23661;0.3,0.35175,0.3;0.4,0.47055,0.3;0.5,0.59598,0.3;0.6,0.73122,0.3;0.7,0.8803,0.3;0.8,1.0492,0.3;0.9,1.2484,0.3;1,1.5,0.3;1,1.5,0.3",
"0,0.72941,1,0.32157;1,0.72941,1,0.32157",
"0,0;0.1,0.48587,0.48587;0.2,0.94643,0.5;0.3,1.407,0.5;0.4,1.8822,0.5;0.5,2.3839,0.5;0.6,2.9249,0.5;0.7,3.5212,0.5;0.8,4.1969,0.5;0.9,4.9934,0.5;1,6,0.5;1,6,0.5",
"0,1;0.13483,0;0.82022,0.34375;1,1",
"0,1;0.13483,0;0.54432,0.2625;1,1",
"0,0;0.1,0.24293,0.24293;0.2,0.47322,0.47322;0.3,0.70351,0.5;0.4,0.9411,0.5;0.5,1.192,0.5;0.6,1.4624,0.5;0.7,1.7606,0.5;0.8,2.0984,0.5;0.9,2.4967,0.5;1,3,0.5;1,3,0.5",
"0,0.72549,1,0.28627;1,0.72549,1,0.28627",
"0,1;0.13483,0.25625;0.82772,0.31875;1,1",
"0,0.65098,1,0.2549;1,0.65098,1,0.2549",
"13486415669",
"0,1;0.15106,0.275;0.88265,0.46875;1,1",
"15398093472",
"0,0.49412,1,0.59608;1,0.49412,1,0.59608",
"0,0;0.1,1.4404,0.6;0.2,2.2319,0.6;0.3,2.7708,0.6;0.4,3.1621,0.6;0.5,3.4526,0.6;0.6,3.6673,0.6;0.7,3.8215,0.6;0.8,3.9249,0.6;0.9,3.9832,0.6;1,4,0.6;1,4,0.6",
"0,1;0.20948,0;0.83541,0.36875;1,1",
"0,0.54118,1,0.47059;1,0.54118,1,0.47059",
"0,5,0.6;0.1,5,0.6;0.2,5,0.6;0.3,5,0.6;0.4,5,0.6;0.5,5,0.6;0.6,5,0.6;0.7,5,0.6;0.8,5,0.6;0.9,5,0.6;1,5,0.6;1,5,0.6",
"0,0.56078,1,0.51373;1,0.56078,1,0.51373",
"0,0;0.1,0.23747,0.23747;0.2,0.4641,0.3;0.3,0.69238,0.3;0.4,0.92939,0.3;0.5,1.1809,0.3;0.6,1.4532,0.3;0.7,1.754,0.3;0.8,2.0952,0.3;0.9,2.4967,0.3;1,3,0.3;1,3,0.3",
"0,1;0.44195,0;0.78652,0.31875;1,1",
"0,0.54902,1,0.42353;1,0.54902,1,0.42353",
"0,1;0.3995,0.00625;0.78027,0.28125;1,1",
"0,0.51373,1,0.55294;1,0.51373,1,0.55294",
"0,1;0.13858,0;0.79775,0.4625;1,1",
"0,0.34118,1,0.49412;1,0.34118,1,0.49412",
"0,0.55294,1,0.48235;1,0.55294,1,0.48235",
"0,1;0.16604,0.19375;0.49688,0;0.86517,0.20625;1,1",
"0,1;0.15481,0.18125;0.49688,0;0.86767,0.15;1,1",
"0,1;0.16479,0.13125;0.49688,0;0.8402,0.1375;1,1",
"0,0;0.80649,0.39375;1,1",
"0,0;0.1,0.17656,0.17656;0.2,0.34789,0.3;0.3,0.52188,0.3;0.4,0.70332,0.3;0.5,0.89632,0.3;0.6,1.1055,0.3;0.7,1.3368,0.3;0.8,1.5994,0.3;0.9,1.909,0.3;1,2.3,0.3;1,2.3,0.3",
"16924803990",
"0,0;0.1,0.11515,0.11515;0.2,0.22688,0.22688;0.3,0.34036,0.3;0.4,0.45869,0.3;0.5,0.58456,0.3;0.6,0.72096,0.3;0.7,0.87183,0.3;0.8,1.0431,0.3;0.9,1.245,0.3;1,1.5,0.3;1,1.5,0.3",
"0,1,0.25882,0.25882;1,1,0.25882,0.25882",
"131313556880975",
"0,0.5;0.76691,0.74863;1,1",
"0,1,0.47059,0.45098;1,1,0.47059,0.45098",
"0,1,0.27451,0.27451;1,1,0.27451,0.27451",
"0,1;0.14856,0.46875;0.79151,0.4875;1,1",
"0,0;0.1,0.075127,0.075127;0.2,0.35113,0.35113;0.3,0.96843,0.96843;0.4,2.3386,2;0.5,7.6629,2;0.6,12.705,2;0.7,14.044,2;0.8,14.653,2;0.9,14.926,2;1,15,2;1,15,2",
"0,1,0.3098,0.3098;1,1,0.3098,0.3098",
"0,0;0.1,4.6076,2;0.2,7.6246,2;0.3,9.7996,2;0.4,11.426,2;0.5,12.654,2;0.6,13.571,2;0.7,14.234,2;0.8,14.68,2;0.9,14.93,2;1,15,2;1,15,2",
"0,1;0.12594,0;0.79925,0.1875;1,1",
"0,0.30196,0.094118,0.094118;1,0.30196,0.094118,0.094118",
"0,0;0.1,5.8363,2;0.2,9.6578,2;0.3,12.413,2;0.4,14.473,2;0.5,16.028,2;0.6,17.19,2;0.7,18.03,2;0.8,18.594,2;0.9,18.911,2;1,19,2;1,19,2",
"0,1,0.2549,0.2549;1,1,0.2549,0.2549",
"0,1;0.17456,0.56875;0.82918,0.64375;1,1",
"0,1;0.17456,0;0.84539,0;1,1",
"0,1,0.23529,0.23529;1,1,0.23529,0.23529",
"0,0.48235,1,0.36471;1,0.48235,1,0.36471",
"0,0;0.1,0.15441;0.2,0.30306;0.3,0.45347;0.4,0.61011;0.5,0.77679;0.6,0.95767;0.7,1.1582;0.8,1.3865;0.9,1.6569;1,2;1,2",
"20,35",
"0,0;0.1,0.072522,0.072522;0.2,0.28375,0.28375;0.3,0.61558,0.3;0.4,1.0373,0.3;0.5,1.5067,0.3;0.6,1.9748,0.3;0.7,2.3932,0.3;0.8,2.7209,0.3;0.9,2.9288,0.3;1,3,0.3;1,3,0.3",
"0,1;0.18204,0;0.82918,0;1,1",
"0,0.67451,0.67451,0.67451;1,0.67451,0.67451,0.67451",
"0,0;0.1,2.2551,0.8;0.2,3.6624,0.8;0.3,4.6582,0.8;0.4,5.3954,0.8;0.5,5.9486,0.8;0.6,6.3603,0.8;0.7,6.6572,0.8;0.8,6.8563,0.8;0.9,6.9683,0.8;1,7,0.8;1,7,0.8",
"0,1;0.2394,0.36875;0.83541,0.75;1,1",
"0,0.39216,0.39216,0.39216;1,0.39216,0.39216,0.39216",
"0,0;0.1,2.5773,0.8;0.2,4.1856,0.8;0.3,5.3237,0.8;0.4,6.1662,0.8;0.5,6.7984,0.8;0.6,7.2689,0.8;0.7,7.6082,0.8;0.8,7.8358,0.8;0.9,7.9638,0.8;1,8,0.8;1,8,0.8",
"0,8;0.1,8;0.2,8;0.3,8;0.4,8;0.5,8;0.6,8;0.7,8;0.8,8;0.9,8;1,8;1,8",
"0,-0.3;0.298,-0.1125;0.7818,-0.825;1,-0.3",
"0,1;0.13092,0;0.87157,0;1,1",
"0,0;0.1,1.7738,0.35665;0.2,2.9213,0.35665;0.3,3.7446,0.35665;0.4,4.3587,0.35665;0.5,4.8217,0.35665;0.6,5.1675,0.35665;0.7,5.4174,0.35665;0.8,5.5853,0.35665;0.9,5.6798,0.35665;1,5.7065,0.35665;1,5.7065,0.35665",
"0,0;0.1,1.3025,0.71331;0.2,2.3712,0.71331;0.3,3.2477,0.71331;0.4,3.9615,0.71331;0.5,4.5341,0.71331;0.6,4.9813,0.71331;0.7,5.315,0.71331;0.8,5.5434,0.71331;0.9,5.6718,0.71331;1,5.7065,0.71331;1,5.7065,0.71331",
"0,0;0.1,2.298,0.57065;0.2,3.732,0.57065;0.3,4.7468,0.57065;0.4,5.498,0.57065;0.5,6.0617,0.57065;0.6,6.4813,0.57065;0.7,6.7838,0.57065;0.8,6.9867,0.57065;0.9,7.1008,0.57065;1,7.1331,0.57065;1,7.1331,0.57065",
"0,0;0.1,2.6301,0.42799;0.2,4.0329,0.42799;0.3,4.9811,0.42799;0.4,5.6674,0.42799;0.5,6.1758,0.42799;0.6,6.5513,0.42799;0.7,6.821,0.42799;0.8,7.0016,0.42799;0.9,7.1037,0.42799;1,7.1331,0.42799;1,7.1331,0.42799",
"0.035665,0.035665",
"0,0;0.1,2.6927,0.64198;0.2,4.0854,0.64198;0.3,5.0205,0.64198;0.4,5.6953,0.64198;0.5,6.1943,0.64198;0.6,6.5626,0.64198;0.7,6.8269,0.64198;0.8,7.004,0.64198;0.9,7.1042,0.64198;1,7.1331,0.64198;1,7.1331,0.64198",
"0,0;0.1,1.8384,0.71331;0.2,2.9856,0.71331;0.3,3.7974,0.71331;0.4,4.3984,0.71331;0.5,4.8493,0.71331;0.6,5.185,0.71331;0.7,5.427,0.71331;0.8,5.5894,0.71331;0.9,5.6807,0.71331;1,5.7065,0.71331;1,5.7065,0.71331",
"0,0;0.1,1.3199,0.33561;0.2,2.024,0.33561;0.3,2.4998,0.33561;0.4,2.8443,0.33561;0.5,3.0994,0.33561;0.6,3.2879,0.33561;0.7,3.4232,0.33561;0.8,3.5139,0.33561;0.9,3.5651,0.33561;1,3.5798,0.33561;1,3.5798,0.33561",
"0.027968,0.027968",
"0,7.8309;0.1,7.8309;0.2,7.8309;0.3,7.8309;0.4,7.8309;0.5,7.8309;0.6,7.8309;0.7,7.8309;0.8,7.8309;0.9,7.8309;1,7.8309;1,7.8309",
"0.00055935,0.00055935",
"0,0;0.1,1.4416,0.44748;0.2,2.3412,0.44748;0.3,2.9778,0.44748;0.4,3.4491,0.44748;0.5,3.8027,0.44748;0.6,4.0659,0.44748;0.7,4.2557,0.44748;0.8,4.383,0.44748;0.9,4.4546,0.44748;1,4.4748,0.44748;1,4.4748,0.44748",
"0,4.4748;0.1,4.4748;0.2,4.4748;0.3,4.4748;0.4,4.4748;0.5,4.4748;0.6,4.4748;0.7,4.4748;0.8,4.4748;0.9,4.4748;1,4.4748;1,4.4748",
"0,0;0.1,1.2614,0.44748;0.2,2.0486,0.44748;0.3,2.6056,0.44748;0.4,3.0179,0.44748;0.5,3.3273,0.44748;0.6,3.5576,0.44748;0.7,3.7237,0.44748;0.8,3.8351,0.44748;0.9,3.8977,0.44748;1,3.9155,0.44748;1,3.9155,0.44748",
"0,0;0.1,2.1624,0.44748;0.2,3.5118,0.44748;0.3,4.4667,0.44748;0.4,5.1736,0.44748;0.5,5.704,0.44748;0.6,6.0988,0.44748;0.7,6.3835,0.44748;0.8,6.5745,0.44748;0.9,6.6818,0.44748;1,6.7122,0.44748;1,6.7122,0.44748",
"0,0;0.1,0.040565,0.040565;0.2,0.15872,0.15872;0.3,0.34432,0.16781;0.4,0.58021,0.16781;0.5,0.84276,0.16781;0.6,1.1046,0.16781;0.7,1.3386,0.16781;0.8,1.522,0.16781;0.9,1.6382,0.16781;1,1.6781,0.16781;1,1.6781,0.16781",
"0,0.89496;1,0.89496",
"0,0;0.1,1.391,0.27968;0.2,2.2908,0.27968;0.3,2.9364,0.27968;0.4,3.418,0.27968;0.5,3.781,0.27968;0.6,4.0522,0.27968;0.7,4.2481,0.27968;0.8,4.3798,0.27968;0.9,4.4539,0.27968;1,4.4748,0.27968;1,4.4748,0.27968",
"1.6781,2.2374",
"0,0;0.1,2.0624,0.33561;0.2,3.1624,0.33561;0.3,3.906,0.33561;0.4,4.4442,0.33561;0.5,4.8429,0.33561;0.6,5.1373,0.33561;0.7,5.3487,0.33561;0.8,5.4904,0.33561;0.9,5.5705,0.33561;1,5.5935,0.33561;1,5.5935,0.33561",
"0,0;0.1,2.1115,0.50342;0.2,3.2036,0.50342;0.3,3.9369,0.50342;0.4,4.466,0.50342;0.5,4.8574,0.50342;0.6,5.1461,0.50342;0.7,5.3534,0.50342;0.8,5.4923,0.50342;0.9,5.5708,0.50342;1,5.5935,0.50342;1,5.5935,0.50342",
"0,0;0.1,1.4416,0.55935;0.2,2.3412,0.55935;0.3,2.9778,0.55935;0.4,3.4491,0.55935;0.5,3.8027,0.55935;0.6,4.0659,0.55935;0.7,4.2557,0.55935;0.8,4.383,0.55935;0.9,4.4546,0.55935;1,4.4748,0.55935;1,4.4748,0.55935",
"0,0.83903,0",
"0,0;0.1,1.0213,0.55935;0.2,1.8594,0.55935;0.3,2.5467,0.55935;0.4,3.1065,0.55935;0.5,3.5555,0.55935;0.6,3.9062,0.55935;0.7,4.1678,0.55935;0.8,4.3469,0.55935;0.9,4.4476,0.55935;1,4.4748,0.55935;1,4.4748,0.55935",
"0.83903,0.83903",
"0,0.11187,0",
"0,0;0.1,1.802,0.44748;0.2,2.9265,0.44748;0.3,3.7223,0.44748;0.4,4.3113,0.44748;0.5,4.7533,0.44748;0.6,5.0824,0.44748;0.7,5.3196,0.44748;0.8,5.4787,0.44748;0.9,5.5682,0.44748;1,5.5935,0.44748;1,5.5935,0.44748",
"0.22374,0.22374",
"1.1187,1.6781",
"0,9,2;0.1,9,2;0.2,9,2;0.3,9,2;0.4,9,2;0.5,9,2;0.6,9,2;0.7,9,2;0.8,9,2;0.9,9,2;1,9,2;1,9,2",
"-3.72",
"0.9,0.9",
"-3.88",
"16047576636",
"-3.95",
"0,0.51765,0,0;1,0.51765,0,0",
"0,0.49412,0.0078431,0.0078431;1,0.49412,0.0078431,0.0078431",
"-3.71",
"0,0.55294,0.015686,0.015686;1,0.55294,0.015686,0.015686",
"-3.75",
"-3.85",
"-3.65",
"0,6.5;1,6.5",
"0,0.66275,0.38824,1;1,0.66275,0.38824,1",
"15,33",
"0,1;0.19725,0.1875;0.36704,0;0.8015,0.30625;1,1",
"94587440466198",
"0,0.71373,0.36078,1;1,0.71373,0.36078,1",
"0,1;0.10112,0.8375;0.90387,0.825;1,1",
"0,1;0.10112,0.8875;0.91386,0.88125;1,1",
"0,0.73333,0.40392,1;1,0.73333,0.40392,1",
"0,0.5;0,1;0.10112,0.5;0.63171,0.5;1,1",
"0,0.50196,1,0.094118;1,0.50196,1,0.094118",
"0,0;0.101,1.2,0.2;1,0",
"0,1;0.072319,0.5625;0.83167,0.6875;1,1",
"0,0.49804,1,0.11373;1,0.49804,1,0.11373",
"0,0;0.1,6.9015,3;0.2,10.397,3;0.3,12.734,3;0.4,14.418,3;0.5,15.662,3;0.6,16.579,3;0.7,17.237,3;0.8,17.678,3;0.9,17.928,3;1,18,3;1,18,3",
"72105230542920",
"0,0;0.1,2.6839,0.7;0.2,4.0433,0.7;0.3,4.9522,0.7;0.4,5.6069,0.7;0.5,6.0906,0.7;0.6,6.4473,0.7;0.7,6.7033,0.7;0.8,6.8749,0.7;0.9,6.9719,0.7;1,7,0.7;1,7,0.7",
"0,0;0.1,2.3005,0.8;0.2,3.4657,0.8;0.3,4.2448,0.8;0.4,4.8059,0.8;0.5,5.2205,0.8;0.6,5.5263,0.8;0.7,5.7457,0.8;0.8,5.8927,0.8;0.9,5.9759,0.8;1,6,0.8;1,6,0.8",
"0,0.058824,0.17647,0;1,0.058824,0.17647,0",
"0,0.44314,1,0.098039;1,0.44314,1,0.098039",
"0,0;0.101,0.89421,0.14904;1,0",
"0.00074518,0.00074518",
"0,8.9421;0.1,8.9421;0.2,8.9421;0.3,8.9421;0.4,8.9421;0.5,8.9421;0.6,8.9421;0.7,8.9421;0.8,8.9421;0.9,8.9421;1,8.9421;1,8.9421",
"0,0;0.1,5.1429,2.2355;0.2,7.7477,2.2355;0.3,9.4893,2.2355;0.4,10.744,2.2355;0.5,11.671,2.2355;0.6,12.354,2.2355;0.7,12.845,2.2355;0.8,13.173,2.2355;0.9,13.359,2.2355;1,13.413,2.2355;1,13.413,2.2355",
"0.037259,0.037259",
"0,0;0.1,2,0.52162;0.2,3.013,0.52162;0.3,3.6903,0.52162;0.4,4.1782,0.52162;0.5,4.5386,0.52162;0.6,4.8044,0.52162;0.7,4.9951,0.52162;0.8,5.123,0.52162;0.9,5.1953,0.52162;1,5.2162,0.52162;1,5.2162,0.52162",
"0,0;0.1,1.7143,0.59614;0.2,2.5826,0.59614;0.3,3.1631,0.59614;0.4,3.5813,0.59614;0.5,3.8902,0.59614;0.6,4.1181,0.59614;0.7,4.2816,0.59614;0.8,4.3911,0.59614;0.9,4.4531,0.59614;1,4.4711,0.59614;1,4.4711,0.59614",
"0,0;0.1,1.8531,0.37259;0.2,3.0518,0.37259;0.3,3.9119,0.37259;0.4,4.5535,0.37259;0.5,5.0372,0.37259;0.6,5.3984,0.37259;0.7,5.6595,0.37259;0.8,5.8348,0.37259;0.9,5.9335,0.37259;1,5.9614,0.37259;1,5.9614,0.37259",
"1.4904,2.2355",
"0,0;0.1,2.4286,0.52162;0.2,3.6586,0.52162;0.3,4.4811,0.52162;0.4,5.0735,0.52162;0.5,5.5111,0.52162;0.6,5.8339,0.52162;0.7,6.0655,0.52162;0.8,6.2208,0.52162;0.9,6.3086,0.52162;1,6.334,0.52162;1,6.334,0.52162",
"0,0;0.1,2.8568,0.52162;0.2,3.8672,0.52162;0.3,4.5189,0.52162;0.4,4.9818,0.52162;0.5,5.3215,0.52162;0.6,5.5714,0.52162;0.7,5.7508,0.52162;0.8,5.8716,0.52162;0.9,5.9407,0.52162;1,5.9614,0.52162;1,5.9614,0.52162",
"0,0.14904,0",
"0,0;0.1,1.3606,0.74518;0.2,2.4771,0.74518;0.3,3.3928,0.74518;0.4,4.1385,0.74518;0.5,4.7367,0.74518;0.6,5.2039,0.74518;0.7,5.5524,0.74518;0.8,5.791,0.74518;0.9,5.9252,0.74518;1,5.9614,0.74518;1,5.9614,0.74518",
"0.29807,0.29807",
"0,0.74518,0",
"0.74518,0.74518",
"0,1,1,0.43922;1,1,1,0.43922",
"0,1;0.35955,0.1125;0.48689,0;0.62921,0.13125;1,1",
"121116689038631",
"94562809294046",
"0,1,0.41176,1;1,1,0.41176,1",
"0,1;0.19975,0.425;0.83021,0.44375;1,1",
"4459812077",
"0,1;0.1985,0.39375;0.84145,0;1,1",
"0,1,0.16078,0.98431;1,1,0.16078,0.98431",
"0,0;0.1,0.48296,0.48296;0.2,0.94434,0.5;0.3,1.4075,0.5;0.4,1.886,0.5;0.5,2.3912,0.5;0.6,2.9351,0.5;0.7,3.5334,0.5;0.8,4.2091,0.5;0.9,5.0024,0.5;1,6,0.5;1,6,0.5",
"0,1;0.20724,0.51875;0.79526,0.7625;1,1",
"0,1,0.18039,0.98824;1,1,0.18039,0.98824",
"0,0;0.1,0.31486,0.3;0.2,0.61775,0.3;0.3,0.92397,0.3;0.4,1.2423,0.3;0.5,1.5799,0.3;0.6,1.9449,0.3;0.7,2.3472,0.3;0.8,2.802,0.3;0.9,3.335,0.3;1,4,0.3;1,4,0.3",
"0,1;0.2372,0.65625;0.79526,0.7625;1,1",
"0,1,1,0.18824;1,1,1,0.18824",
"0,0;0.1,0.40247,0.40247;0.2,0.78695,0.5;0.3,1.1729,0.5;0.4,1.5717,0.5;0.5,1.9926,0.5;0.6,2.4459,0.5;0.7,2.9445,0.5;0.8,3.5076,0.5;0.9,4.1687,0.5;1,5,0.5;1,5,0.5",
"0,1;0.26217,0.54375;0.86767,0.55625;1,1",
"0,1,1,0.23922;1,1,1,0.23922",
"0,0;0.1,0.28173,0.28173;0.2,0.55086,0.4;0.3,0.82103,0.4;0.4,1.1002,0.4;0.5,1.3949,0.4;0.6,1.7121,0.4;0.7,2.0611,0.4;0.8,2.4553,0.4;0.9,2.9181,0.4;1,3.5,0.4;1,3.5,0.4",
"0,1;0.20974,0.61875;0.82647,0.7375;1,1",
"0,1,0.97255,0.18039;1,1,0.97255,0.18039",
"0,0;0.1,0.32197;0.2,0.62956;0.3,0.93832;0.4,1.2573;0.5,1.5941;0.6,1.9567;0.7,2.3556;0.8,2.806;0.9,3.335;1,4;1,4",
"0,1;0.2372,0;0.80899,0;1,1",
"0,0.98824,1,0.18824;1,0.98824,1,0.18824",
"0,1,0.97255,0.18431;1,1,0.97255,0.18431",
"0,0.97255,0.17255,1;1,0.97255,0.17255,1",
"0,0;0.1,0.36222;0.2,0.70825;0.3,1.0556;0.4,1.4145;0.5,1.7934;0.6,2.2013;0.7,2.65;0.8,3.1568;0.9,3.7518;1,4.5;1,4.5",
"0,0.9451,0.18824,1;1,0.9451,0.18824,1",
"0,1,0.17255,1;1,1,0.17255,1",
"0,0.97255,1,0.48235;1,0.97255,1,0.48235",
"0,1,1,0.16863;1,1,1,0.16863",
"0,1;0.23221,0.8125;0.83271,0.85625;1,1",
"15415212938",
"0,0.9451,0.17255,1;1,0.9451,0.17255,1",
"0,2.5,0.2;1,2.5,0.2",
"0,-0.5,0.1;1,-0.5,0.1",
"0,1;0.22722,0.6625;0.8427,0.725;1,1",
"3.9,3.9",
"0,0,1.8182;0.1,0.57553,1.8182;0.2,1.1224,1.8182;0.3,1.6713,1.8182;0.4,2.2401,1.8182;0.5,2.8436,1.8182;0.6,3.4975,1.8182;0.7,4.2222,1.8182;0.8,5.0479,1.8182;0.9,6.0271,1.8182;1,7.2727,1.8182;1,7.2727,1.8182",
"0.00090909,0.00090909",
"99562980166290",
"0,0,1.8182;0.1,1.0791,1.8182;0.2,2.1045,1.8182;0.3,3.1337,1.8182;0.4,4.2002,1.8182;0.5,5.3317,1.8182;0.6,6.5577,1.8182;0.7,7.9165,1.8182;0.8,9.4648,1.8182;0.9,11.301,1.8182;1,13.636,1.8182;1,13.636,1.8182",
"0,0.90909,0",
"0,1.8182,0.090909;1,1.3636,0.090909",
"0.90909,0.90909",
"0,0.18182,0.090909;1,0.18182,0.090909",
"0,1;0.50187,0;0.83396,0.6875;1,1",
"13.636",
"0,0.21961,1,0.27059;1,0.21961,1,0.27059",
"0,0.37255,1,0.26275;1,0.37255,1,0.26275",
"5,20",
"17671379919",
"0,0.31373,1,0.31373;1,0.31373,1,0.31373",
"0,1;0.2581,0;0.83541,0.23125;1,1",
"0,0.8549,0.5098,1;1,0.8549,0.5098,1",
"139220221730133",
"0,0.77647,0.50196,1;1,0.77647,0.50196,1",
"0,0;0.50125,2.625;1,0",
"0,1.8;0.32668,-1.0125;1,1.9875",
"0,1;0.17332,0;0.70449,0.2125;1,1",
"0,1,0.86275,0.07451;1,1,0.86275,0.07451",
"0,1;0.19576,0;0.7818,0.1375;1,1",
"0,1,0.8902,0.27843;1,1,0.8902,0.27843",
"0,0;0.1,3.0172,0.5;0.2,4.8208,0.5;0.3,6.0784,0.5;0.4,7.0024,0.5;0.5,7.6927,0.5;0.6,8.205,0.5;0.7,8.5739,0.5;0.8,8.8212,0.5;0.9,8.9604,0.5;1,9,0.5;1,9,0.5",
"0,1;0.19576,0;0.81047,0.1875;1,1",
"0,0;0.1,1.6762,0.5;0.2,2.6782,0.5;0.3,3.3769,0.5;0.4,3.8902,0.5;0.5,4.2737,0.5;0.6,4.5584,0.5;0.7,4.7633,0.5;0.8,4.9007,0.5;0.9,4.978,0.5;1,5,0.5;1,5,0.5",
"0,1,0.91373,0.43137;1,1,0.91373,0.43137",
"0,0;0.398,1,0.2;0.853,0.7,0.2;1,0",
"0,1;0.20823,0;0.7818,0.225;1,1",
"0,1;0.19825,0.2375;0.79925,0.2125;1,1",
"0,1;0.23221,0;0.85144,0;1,1",
"0,0;0.1,0.27022,0.27022;0.2,0.53036,0.53036;0.3,0.79357,0.79357;0.4,1.0677,1;0.5,1.3594,1;0.6,1.6759,1;0.7,2.0269,1;0.8,2.4265,1;0.9,2.8996,1;1,3.5,1;1,3.5,1",
"92739826225814",
"0,0.75686,0.75686,0.75686;1,0.75686,0.75686,0.75686",
"0,0;0.1,0.19301,0.19301;0.2,0.37883,0.37883;0.3,0.56684,0.5;0.4,0.76264,0.5;0.5,0.97098,0.5;0.6,1.1971,0.5;0.7,1.4478,0.5;0.8,1.7332,0.5;0.9,2.0712,0.5;1,2.5,0.5;1,2.5,0.5",
"0,0;0.503,0.7,0.1;1,0",
"0,-1.3125;0.49875,1.1625;1,-2.25",
"0,1.2,0.3;1,1.2,0.3",
"0,1;0.49751,0.75625;1,1",
"95932563257720",
"0,0;0.0274,1.2,0.2;1,0",
"0,0,0.2;0.03616,1.5375,0.2;0.093516,0,0.2;1,-1.0875,0.2",
"0,0.69527,0",
"0,0;0.1,1.2695,0.69527;0.2,2.3112,0.69527;0.3,3.1656,0.69527;0.4,3.8613,0.69527;0.5,4.4195,0.69527;0.6,4.8554,0.69527;0.7,5.1806,0.69527;0.8,5.4032,0.69527;0.9,5.5284,0.69527;1,5.5622,0.69527;1,5.5622,0.69527",
"0.69527,0.69527",
"0,0;0.1,2.6655,0.48669;0.2,3.6082,0.48669;0.3,4.2163,0.48669;0.4,4.6482,0.48669;0.5,4.9651,0.48669;0.6,5.1983,0.48669;0.7,5.3657,0.48669;0.8,5.4784,0.48669;0.9,5.5429,0.48669;1,5.5622,0.48669;1,5.5622,0.48669",
"0.034764,0.034764",
"0,0;0.1,2.2659,0.48669;0.2,3.4136,0.48669;0.3,4.181,0.48669;0.4,4.7337,0.48669;0.5,5.1421,0.48669;0.6,5.4432,0.48669;0.7,5.6593,0.48669;0.8,5.8042,0.48669;0.9,5.8861,0.48669;1,5.9098,0.48669;1,5.9098,0.48669",
"0,0;0.1,1.729,0.34764;0.2,2.8474,0.34764;0.3,3.6499,0.34764;0.4,4.2485,0.34764;0.5,4.6998,0.34764;0.6,5.0369,0.34764;0.7,5.2804,0.34764;0.8,5.4441,0.34764;0.9,5.5362,0.34764;1,5.5622,0.34764;1,5.5622,0.34764",
"1.3905,2.0858",
"0,0.13905,0",
"0.27811,0.27811",
"0,0;0.0274,0.83433,0.13905;1,0",
"0.00069527,0.00069527",
"0,0.83433,0.20858;1,0.83433,0.20858",
"0,0.1106,0",
"0,0;0.1,1.0097,0.553;0.2,1.8383,0.553;0.3,2.5178,0.553;0.4,3.0712,0.553;0.5,3.5151,0.553;0.6,3.8619,0.553;0.7,4.1205,0.553;0.8,4.2976,0.553;0.9,4.3972,0.553;1,4.424,0.553;1,4.424,0.553",
"0.2212,0.2212",
"0,0;0.1,1.3752,0.2765;0.2,2.2648,0.2765;0.3,2.9031,0.2765;0.4,3.3792,0.2765;0.5,3.7381,0.2765;0.6,4.0062,0.2765;0.7,4.1999,0.2765;0.8,4.3301,0.2765;0.9,4.4033,0.2765;1,4.424,0.2765;1,4.424,0.2765",
"1.106,1.659",
"0,0;0.1,1.8023,0.3871;0.2,2.7151,0.3871;0.3,3.3254,0.3871;0.4,3.7651,0.3871;0.5,4.0899,0.3871;0.6,4.3294,0.3871;0.7,4.5013,0.3871;0.8,4.6165,0.3871;0.9,4.6817,0.3871;1,4.7005,0.3871;1,4.7005,0.3871",
"0.02765,0.02765",
"0,0;0.1,2.1201,0.3871;0.2,2.8699,0.3871;0.3,3.3535,0.3871;0.4,3.6971,0.3871;0.5,3.9491,0.3871;0.6,4.1346,0.3871;0.7,4.2677,0.3871;0.8,4.3574,0.3871;0.9,4.4087,0.3871;1,4.424,0.3871;1,4.424,0.3871",
"0,0.553,0",
"0.553,0.553",
"0,0.6636,0.1659;1,0.6636,0.1659",
"0.000553,0.000553",
"0,0;0.0274,0.6636,0.1106;1,0",
"0,0.37255,0.2902,1;1,0.37255,0.2902,1",
"0,1;0.29588,0;0.75655,0.21875;1,1",
"0,0.31765,0.18039,1;1,0.31765,0.18039,1",
"-90,-90",
"0,1;0.29089,0;0.75281,0.3375;1,1",
"95140503372994",
"0,0.46667,0.2,1;1,0.46667,0.2,1",
"0,0;0.1,0.61411,0.61411;0.2,1.21,1;0.3,1.8152,1;0.4,2.4463,1;0.5,3.1176,1;0.6,3.8451,1;0.7,4.6497,1;0.8,5.563,1;0.9,6.6401,1;1,8,1;1,8,1",
"0,1;0.21223,0;0.80899,0.35625;1,1",
"0,4.3;1,4.3",
"75781711823358",
"0,0;0.1,0.95955;0.2,1.8907;0.3,2.8363;0.4,3.8224;0.5,4.8713;0.6,6.008;0.7,7.2652;0.8,8.6922;0.9,10.375;1,12.5;1,12.5",
"0,1;0.26342,0;0.70787,0.25;1,1",
"0,4.5;1,4.5",
"17510992903",
"0,0.36863,0.25882,1;1,0.36863,0.25882,1",
"0,0;0.1,0.38382;0.2,0.75627;0.3,1.1345;0.4,1.529;0.5,1.9485;0.6,2.4032;0.7,2.9061;0.8,3.4769;0.9,4.1501;1,5;1,5",
"0,1;0.36579,0;0.799,0.24375;1,1",
"0,0;0.1,0.57573;0.2,1.1344;0.3,1.7018;0.4,2.2934;0.5,2.9228;0.6,3.6048;0.7,4.3591;0.8,5.2153;0.9,6.2251;1,7.5;1,7.5",
"0,0;0.1,1.9191,1.9191;0.2,3.7814,3;0.3,5.6726,3;0.4,7.6448,3;0.5,9.7426,3;0.6,12.016,3;0.7,14.53,3;0.8,17.384,3;0.9,20.75,3;1,25,3;1,25,3",
"15755035567",
"0,0;0.1,1.9191;0.2,3.7814;0.3,5.6726;0.4,7.6448;0.5,9.7426;0.6,12.016;0.7,14.53;0.8,17.384;0.9,20.75;1,25;1,25",
"0,0.58039,0.49412,1;1,0.58039,0.49412,1",
"167063256",
"0,0;0.0274,1.2,0.4;0.794,0.75,0.4;1,0",
"0,-0.675,0.2;0.03616,1.5375,0.2;0.093516,0,0.2;1,-0.3,0.2",
"0,0.8;0.799,0.8;1,1.5",
"0,1;0.094763,0;0.90025,0;1,1",
"0,1;0.799,1;1,1.6",
"0,1;0.22444,0;0.77805,0;1,1",
"94244023661545",
"0,0;0.1,1.1361,0.3;0.2,1.8641,0.3;0.3,2.3834,0.3;0.4,2.7689,0.3;0.5,3.0579,0.3;0.6,3.2725,0.3;0.7,3.4264,0.3;0.8,3.5285,0.3;0.9,3.5848,0.3;1,3.6,0.3;1,3.6,0.3",
"0,-0.3,0.1;1,-0.3,0.1",
"0,1;0.16459,0;0.84539,0.16875;1,1",
"89353525350224",
"0,1.5;0.799,1.5;1,2.375",
"0,1;0.12469,0;0.8192,0.19375;1,1",
"0,1.5;0.799,1.5;1,2.4",
"0,1.3;0.799,1.3;1,2.1",
"0,0.55686,0.35294,1;1,0.55686,0.35294,1",
"0,0.34902,0.32549,1;1,0.34902,0.32549,1",
"0,0.37255,0.34902,1;1,0.37255,0.34902,1",
"80,80",
"0,0;0.1,0.34544,0.34544;0.2,0.68065,0.4;0.3,1.0211,0.4;0.4,1.3761,0.4;0.5,1.7537,0.4;0.6,2.1629,0.4;0.7,2.6155,0.4;0.8,3.1292,0.4;0.9,3.7351,0.4;1,4.5,0.4;1,4.5,0.4",
"0,1;0.19226,0;0.81523,0.21875;1,1",
"0,0.36863,0.32157,1;1,0.36863,0.32157,1",
"-20,-20",
"0,1;0.19226,0;0.77778,0.2;1,1",
"0,0.40392,0.29804,1;1,0.40392,0.29804,1",
"-120,120",
"0,0.18,0.05;1,0.18,0.05",
"0,1;0.14482,0;0.80025,0.2125;1,1",
"0,0.5;0.58302,0.38125;1,1",
"0,0.41961,0.18824,1;1,0.41961,0.18824,1",
"0,0.37647,0.16863,1;1,0.37647,0.16863,1",
"0,0.44314,0.07451,1;1,0.44314,0.07451,1",
"0,0;0.1,0.46059,0.46059;0.2,0.90753,0.5;0.3,1.3614,0.5;0.4,1.8347,0.5;0.5,2.3382,0.5;0.6,2.8839,0.5;0.7,3.4873,0.5;0.8,4.1723,0.5;0.9,4.9801,0.5;1,6,0.5;1,6,0.5",
"0.5,1.2",
"0,0.44706,0.12941,1;1,0.44706,0.12941,1",
"0,0.35294,0.22353,1;1,0.35294,0.22353,1",
"0,1;0.26467,0.63125;0.73533,0.75625;1,1",
"0,0.44314,0.2549,1;1,0.44314,0.2549,1",
"0,0;0.1,0.21494,0.21494;0.2,0.42351,0.3;0.3,0.63534,0.3;0.4,0.85621,0.3;0.5,1.0912,0.3;0.6,1.3458,0.3;0.7,1.6274,0.3;0.8,1.9471,0.3;0.9,2.324,0.3;1,2.8,0.3;1,2.8,0.3",
"0,1;0.31211,0;0.82522,0.325;1,1",
"0,0.42745,0.32549,1;1,0.42745,0.32549,1",
"91924863141962",
"0,0;0.1,0.61764,0.5;0.2,1.2122,0.5;0.3,1.8139,0.5;0.4,2.4404,0.5;0.5,3.1071,0.5;0.6,3.8307,0.5;0.7,4.6328,0.5;0.8,5.5462,0.5;0.9,6.6277,0.5;1,8,0.5;1,8,0.5",
"0,1;0.26467,0;0.76155,0.3;1,1",
"13722306832",
"0,1,0.36078,0.066667;1,1,0.36078,0.066667",
"0,0;0.1,0.50183,0.5;0.2,0.98495,0.5;0.3,1.4738,0.5;0.4,1.9829,0.5;0.5,2.5246,0.5;0.6,3.1124,0.5;0.7,3.7642,0.5;0.8,4.5063,0.5;0.9,5.385,0.5;1,6.5,0.5;1,6.5,0.5",
"0,1,0.1451,0.031373;1,1,0.1451,0.031373",
"12528908107",
"0,1,0.23529,0.082353;1,1,0.23529,0.082353",
"0,0;0.1,1.9301,1.9301;0.2,3.7883,2;0.3,5.6684,2;0.4,7.6264,2;0.5,9.7098,2;0.6,11.971,2;0.7,14.478,2;0.8,17.332,2;0.9,20.712,2;1,25,2;1,25,2",
"0,0;0.1,1.2353,1.2353;0.2,2.4245,2;0.3,3.6278,2;0.4,4.8809,2;0.5,6.2143,2;0.6,7.6614,2;0.7,9.2656,2;0.8,11.092,2;0.9,13.255,2;1,16,2;1,16,2",
"0,1,0.27059,0.090196;1,1,0.27059,0.090196",
"0,0;0.364,9,0.5;0.65978,0;0.806,9,0.5;1,0",
"0,1,0.45882,0.1451;1,1,0.45882,0.1451",
"0,1;0.14981,0;0.90012,0.16875;1,1",
"0,1,0.24314,0.054902;1,1,0.24314,0.054902",
"0,1.6,0.2;1,1.6,0.2",
"138209242993782",
"13486412595",
"0,1,0.18824,0.047059;1,1,0.18824,0.047059",
"0,1;0.3608,0.1375;0.93009,0.15;1,1",
"0,8,0.8;0.1,8,0.8;0.2,8,0.8;0.3,8,0.8;0.4,8,0.8;0.5,8,0.8;0.6,8,0.8;0.7,8,0.8;0.8,8,0.8;0.9,8,0.8;1,8,0.8;1,8,0.8",
"0,0;0.1,1.1136,1.1136;0.2,2.0412,1.5;0.3,2.8108,1.5;0.4,3.4429,1.5;0.5,3.953,1.5;0.6,4.3531,1.5;0.7,4.652,1.5;0.8,4.8562,1.5;0.9,4.9701,1.5;1,5,1.5;1,5,1.5",
"0,1;0.24065,0.38125;0.83666,0.68125;1,1",
"14431663347",
"0,0;0.1,2.2271;0.2,4.0825;0.3,5.6216;0.4,6.8858;0.5,7.9061;0.6,8.7062;0.7,9.3041;0.8,9.7125;0.9,9.9401;1,10;1,10",
"0,0;0.77182,0.325;1,1",
"0,0;0.1,2.0791;0.2,3.278;0.3,4.1044;0.4,4.7077;0.5,5.1565;0.6,5.4884;0.7,5.7267;0.8,5.8858;0.9,5.9749;1,6;1,6",
"0,-20,0",
"0,0.45,0.15;1,0.45,0.15",
"0,1;0.2207,0;0.79925,0.24375;1,1",
"0,0.65,0.15;1,0.65,0.15",
"71615994682305",
"0,0.97647,1,0.52549;1,0.97647,1,0.52549",
"0,1;0.30587,0.55625;0.85019,0.8;1,1",
"12105193694",
"0,0.96863,0.54118,1;1,0.96863,0.54118,1",
"7,8",
"0,0.99375;0.44569,0.5;1,1",
"131102628942422",
"0,1,0.56471,0.99216;1,1,0.56471,0.99216",
"0,0;0.1,0.24876,0.24876;0.2,0.96663,0.96663;0.3,2.0834,1;0.4,3.4908,1;0.5,5.0478,1;0.6,6.5959,1;0.7,7.98,1;0.8,9.0676,1;0.9,9.7611,1;1,10,1;1,10,1",
"0,0.99375;0.45568,0.63125;1,1",
"0,0.97255,0.61569,1;1,0.97255,0.61569,1",
"0,0.99375;0.49938,0.85;1,1",
"0,1,1,0.61961;1,1,1,0.61961",
"0,1,0.69804,0.99608;1,1,0.69804,0.99608",
"0,0.99375;0.40325,0.6125;1,1",
"0,1,1,0.55686;1,1,1,0.55686",
"0,1,1,0.43137;1,1,1,0.43137",
"0,0.98824,0.61176,1;1,0.98824,0.61176,1",
"0,1;0.29963,0;0.85268,0.36875;1,1",
"14118135260",
"0,0.99216,1,0.50588;1,0.99216,1,0.50588",
"0,0.95294,0.59216,1;0.39792,0.95294,0.69804,0.97255;1,1,1,0.60784",
"0,1;0.18976,0;0.86017,0.325;1,1",
"0,80,10;0.1,80,10;0.2,80,10;0.3,80,10;0.4,80,10;0.5,80,10;0.6,80,10;0.7,80,10;0.8,80,10;0.9,80,10;1,80,10;1,80,10",
"0,1;0.23691,0;0.82544,0.4375;1,1",
"15433989948",
"0,1,0.27843,0.039216;1,1,0.27843,0.039216",
"0,1;0.20698,0;0.79551,0.26875;1,1",
"0,0.29412,0.11765,0;1,0.29412,0.11765,0",
"0.56",
"0,1;0.18329,0.70625;0.82793,0.78125;1,1",
"0,0.76863,0.18824,1;1,0.76863,0.18824,1",
"0,0.23137,0.070588,0.29412;1,0.23137,0.070588,0.29412",
"0,1;0.19701,0.61875;0.85287,0.76875;1,1",
"0,0.82745,0.20784,1;1,0.82745,0.20784,1",
"0,1;0.18703,0.41875;0.85287,0.65;1,1",
"94261752795436",
"0,0.13725,0.22745,0.42745;1,0.13725,0.22745,0.42745",
"0,1;0.21945,0.3375;0.65711,0.4;0.87781,0.55625;1,1",
"0,0.18431,0.5098,1;1,0.18431,0.5098,1",
"0,0;0.1,28.027,20;0.2,50.745,20;0.3,69.202,20;0.4,84.116,20;0.5,95.999,20;0.6,105.22,20;0.7,112.06,20;0.8,116.71,20;0.9,119.31,20;1,120,20;1,120,20",
"0,1,0.43922,0.062745;1,1,0.43922,0.062745",
"0,0.29412,0.57647,1;1,0.29412,0.57647,1",
"0,1,0.39216,0.043137;1,1,0.39216,0.043137",
"0,1;0.20574,0.38125;0.86035,0.69375;1,1",
"0,1,0.42745,0.043137;1,1,0.42745,0.043137",
"0,1,0.51373,0.090196;1,1,0.51373,0.090196",
"0,1;0.20823,0.58125;0.79551,0.26875;1,1",
"0,0.42745,0.19608,0.0078431;1,0.42745,0.19608,0.0078431",
"0,1;0.21072,0.21875;0.85661,0.55;1,1",
"0,0.26275,0.52157,1;1,0.26275,0.52157,1",
"0,1;0.21322,0.4125;0.85661,0.54375;1,1",
"0,0.22353,0.6,1;1,0.22353,0.6,1",
"1080",
"0,2.5;0.3,2;1,2;1,1",
"0,1;0.2,0;0.8,0;1,1;1,0",
"14642731087",
"0,-7.2,0",
"0,0.8,0.6,1;1,0.8,0.6,1",
"0.5,1.3",
"0,0;0.5,0.43;1,0",
"14198353638",
"0,0.49412,0.20392,1;1,0.49412,0.20392,1",
"0,6.5663;1,10",
"6246398215",
"0,5.3614;1,0",
"1084982817",
"0,0.30588,0.28235,0.38824;1,0.30588,0.28235,0.38824",
"0,4.6;1,4.6",
"0,0.74118,0.32941,1;1,0.74118,0.32941,1",
"8611887361",
"0,0.1098,0.047059,0.19216;1,0.1098,0.047059,0.19216",
"112",
"0,5.5;1,10",
"0,1;0.5,0.5;1,1",
"11973936966",
"0,0.52549,0.43137,1;1,0.52549,0.43137,1",
"0,0;0.13823,7.5301;0.31133,0.48193;0.51557,7.4096;0.72105,0.3012;1,7.5301",
"0,0.9625;0.49947,0;1,1",
"6679618752",
"1.87",
"0,4;1,10",
"0,0;0.85927,0;1,1",
"0,0.4902,0.28627,1;1,0.4902,0.28627,1",
"0,0.49412,0.32549,1;1,0.49412,0.32549,1",
"0,0.80392,0.56471,1;1,0.80392,0.56471,1",
"0,4.1566;1,2.1084",
"0,0.6375;1,0.075",
"0,1;0.299,0.6;0.701,0.6;1,1",
"16669702010",
"0,0.53333,0.26275,1;1,0.53333,0.26275,1",
"0,3.9759;1,0",
"0,1;0.20032,0.48125;1,1",
"14054628491",
"100,0,0",
"0.25,0.5",
"0,2;0.25,3;0.65,2.06;1,0",
"10,25",
"0,-0.25;1,0.25",
"0,1;0.25,0;1,1",
"7451697448",
"0,0.71373,0.38431,1;1,0.71373,0.38431,1",
"150",
"0,0.61569,0.1451,1;1,0.61569,0.1451,1",
"1.25,2.5",
"600",
"0,4;1,0;1,1",
"0,-1;0.75,-2;1,-1;1,0",
"0,1;0.5,0.8;1,1;1,0",
"4509687978",
"0,0.52549,0.2902,1;1,0.52549,0.2902,1",
"0,1;0.5,0;1,1",
"8047533775",
"0,10;1,8.1928",
"0,1;0.29915,0;0.70085,0;1,1",
"0,7.8125;1,10",
"0,0.27059,0.14902,0.51765;1,0.27059,0.14902,0.51765",
"0,7.5904;1,3.494",
"0,0.52549,0.28627,1;1,0.52549,0.28627,1",
"0,2.5904;1,0.84337",
"0,1,0.56078,0.56078;1,1,0.56078,0.56078",
"0.5,2",
"0,3;0.1,3.321;0.2,3.6242;0.3,3.9074;0.4,4.1681;0.5,4.4031;0.6,4.6083;0.7,4.7781;0.8,4.9053;0.9,4.9808;1,5",
"0,1;0.50369,0.946,0.020667;1,1",
"7216851225",
"0.33,0.33",
"11564576961",
"0,1,0.082353,0.082353;1,1,0.082353,0.082353",
"0,0;0.099688,0.63267;1,0",
"0,0;0.68647,0;1,1",
"11197917329",
"3.535",
"0,0.72941,0.031373,0.031373;1,0.72941,0.031373,0.031373",
"0,1;0.49937,0.75723;1,1",
"13712004045",
"0,-2;1,-2",
"80051974287115",
"0,0.72941,0.15294,0.15294;1,0.72941,0.15294,0.15294",
"0,0.49;1,0.49",
"15007806847",
"0,10,2.7101;1,0",
"0,0;0.74083,0;1,1",
"16288006048",
"0,0;1,7.25",
"0,1;0.072061,0.84971;1,1",
"11198241185",
"0.05,0.12",
"0,-0.086705,0.69364;1,-0.052023,0.83237",
"15401642957",
"0,360",
"0,1;0.50316,0.41618;1,1",
"6.985",
"0,0.81176,0,0;1,0.81176,0,0",
"-360,90",
"0,0;0.10349,3.7267;1,0",
"90,120",
"0,0;0.68408,0;1,1",
"15639959039",
"0,0;0.4085,1.9672,1.9672;0.45915,8.2514,1.7486;0.5098,2.2951,2.2951;1,0",
"50,300",
"0,3;0.013445,-0.14754;0.14118,-0.016393;0.20504,1.4918;0.26218,-0.93443;0.30924,-0.04918;0.39496,0.081967;0.50084,-0.04918;0.60504,-1.6885;0.69916,-0.016393;0.9042,0.04918;0.96807,-0.77049;1,-3",
"0,0;0.10294,0.49727,0.49727;0.17157,0;0.29739,0.44809,0.44809;0.39542,0;0.50163,0.45355,0.45355;0.58497,0;0.70425,0.4918,0.4918;0.79575,0;0.90033,0.45902,0.45902;1,0",
"0.3,0.35",
"0.7,2",
"0,0;0.1,2.4074;0.2,4.6811;0.3,6.8055;0.4,8.7611;0.5,10.524;0.6,12.062;0.7,13.335;0.8,14.29;0.9,14.856;1,15",
"0,1;0.50304,0.93064,0.020667;1,1",
"16034321024",
"0,1,0.15294,0.15294;1,1,0.15294,0.15294",
"0,0.63;1,0.63",
"0,0;0.1,0.80246;0.2,1.5604;0.3,2.2685;0.4,2.9204;0.5,3.5079;0.6,4.0207;0.7,4.4451;0.8,4.7632;0.9,4.952;1,5",
"10180479311",
"0,0;0.1,3.2099;0.2,6.2415;0.3,9.074;0.4,11.681;0.5,14.031;0.6,16.083;0.7,17.781;0.8,19.053;0.9,19.808;1,20",
"0,1;0.50061,0.90173;1,1",
"16182810530",
"3.62",
"0,0.50588,0,0;1,0.50588,0,0",
"16177351066",
"1,2.5",
"14255829980",
"0,0.47451,0.10196,0.10196;1,0.47451,0.10196,0.10196",
"0,1;0.4981,0.78613;1,1",
"14005262616",
"0,0.4918;1,0",
"15153511168",
"0,0.61961,0,0;1,0.61961,0,0",
"-180,-180",
"0,0;0.093144,4.5342;1,0",
"0,-0.35404;0.21608,-0.42857;1,0.3",
"16183036331",
"0,0.70196,0.12549,0.12549;1,0.70196,0.12549,0.12549",
"0.3,0.5",
"0,17;1,17",
"867619398",
"3.45",
"0,7.1548,2.7101;1,0",
"16581999282",
"2.845",
"0,0;0.099612,2.236;1,0",
"14834478801",
"16289876184",
"0,25;0.33333,17;0.66667,9;1,1",
"0,1;0.50169,0.96267;1,1",
"13712006632",
"0,0.63529,0,0;1,0.63529,0,0",
"0.4,1",
"1.38",
"0,0,1;0.1,0.17583,1;0.2,0.84292,1;0.3,1.9455,1;0.4,3.4016,1;0.5,5.1497,1;0.6,7.144,1;0.7,9.3503,1;0.8,11.742,1;0.9,14.297,1;1,17,1",
"0,1;0.4981,0.63584;1,1",
"8700410994",
"-500,500",
"0,1,0.22353,0.22353;1,1,0.22353,0.22353",
"0,1;0.50063,0.69364;1,1",
"0,16;1,16",
"0.3,0.55",
"0,1.3225,0.24797;0.13627,2.4797,0.66125;1,1.1572,1.1572",
"50,85",
"0,0;0.065951,-0.3375;0.48313,1.3875,0.31589;0.75767,2.2125,0.38345;1,2.55,0.45",
"-0.46288",
"http://www.roblox.com/asset/?id=13251527241",
"0,0.14118,0.14118,0.14118;1,0.14118,0.14118,0.14118",
"0.2,0.575",
"0,0;0.3,9.8358,0.98358;1,16.721,2.9507",
"17.06,17.06",
"0,0;0.25,0.89;1,1",
"3.9343",
"10176632695",
"0.3,0.6",
"600,1500",
"0,0;1,10.5,3",
"16009643467",
"0,1;0.20613,0.48125;0.50159,0;0.75634,0.4625;1,1",
"0.22,0.9",
"0,0;0.40779,0;0.516,3;0.63377,0;1,0",
"15,156",
"0,3;1,-3",
"0.3,1",
"0,0.63044;0.09,1.5396;1,2.1302",
"6.6362,51.431",
"33,360",
"0,0.03;1,-1",
"0,0;0.29,0;0.37,0;0.53,0;0.77,0;0.82,0.18;0.91,0.82;1,1",
"0.33181",
"16009841559",
"24,24",
"0.34,0.69",
"0,0;0.041874,0.46226;0.16587,1.0997;0.46387,1.5699;1,1.7573",
"14,40",
"0,0.36;1,0.36",
"16009856328",
"0,1.3092,1.3092;0.18456,1.091,1.091;1,0",
"9.2561,46.281",
"0.1157",
"12192472364",
"10000000000000000000,10000000000000000000",
"0.22,0.99",
"-1000,1000",
"0,-30,10;0.052632,0.22294,10;0.10526,4.1175,10;0.15789,6.119,10;0.21053,7.3406,10;0.26316,8.1465,10;0.31579,8.7013,10;0.36842,9.0923,10;0.42105,9.3713,10;0.47368,9.5713,10;0.52632,9.7142,10;0.57895,9.8152,10;0.63158,9.8854,10;0.68421,9.9329,10;0.73684,9.9637,10;0.78947,9.9826,10;0.84211,9.9931,10;0.89474,9.9981,10;0.94737,9.9998,10;1,10,10",
"0,0.96175;1,1",
"12425798505",
"30,75",
"0,-1.1625;1,-1.4625",
"13251527241",
"0,1,0.066667,0.066667;1,1,0.066667,0.066667",
"0.19,0.47",
"-38,-38",
"0.00063561,0.00063561",
"16,16",
"0,0;0.29363,0;0.31983,1;0.36867,1;0.37701,0;0.53365,0;0.77248,0;0.82907,0.18125;0.91662,0.825;1,1",
"1.9068",
"16036599053",
"0.45,1.2",
"90,270",
"0,0,6;0.1,3.434,6;0.2,5.7091,6;0.3,7.4651,6;0.4,8.8987,6;0.5,10.104,6;0.6,11.134,6;0.7,12.023,6;0.8,12.797,6;0.9,13.473,6;1,14.063,6",
"0,0;0.0576,0.325;0.216,0.7;0.3984,0.875;0.6432,0.94375;1,1",
"16009567511",
"0,1,0.027451,0.027451;1,1,0.027451,0.027451",
"0.34,1.14",
"0,3.3007;1,2.4927",
"0,0;0.29,0;0.37,0;0.53,0;0.73,0;0.79,0.18;0.88,0.89;1,1",
"0.80801",
"0,0.14902,0.14902,0.14902;1,0.14902,0.14902,0.14902",
"0.8,1.8",
"0,0;0.1,4.38;0.2,5.15;0.3,6;0.4,6;0.5,6;0.6,6;0.7,6;0.8,6;0.9,6;1,6",
"55,55",
"0,1;0.293,0.744;0.46,0.606;1,1",
"11515493609",
"1.25",
"0.29,0.45",
"0,27;1,27",
"0,0.74375;1,1",
"1.985",
"16177279412",
"0,0.52941,0,0;1,0.52941,0,0",
"0,0;0.15265,1.6149;1,0",
"14707966237",
"0,1;0.50061,0.92486;1,1",
"0,1;0.50304,0.9711,0.020667;1,1",
"0,0.92941,0.098039,0.05098;1,0.92941,0.098039,0.05098",
"0.9,3.1",
"0,0;0.19929,2.565,2.0058;1,0",
"15,150",
"16034686211",
"1.8818",
"0.45463,0.45463",
"0.31885,0.63769",
"10.734",
"0,0;0.2581,3.2748,0.5771;1,2.9109,0.9703",
"3.6518,54.777",
"0,-1;1,-2,1",
"15540697602",
"3.2517",
"3.5962,3.5962",
"0.22246,0.58396",
"71.923",
"0,0;0.0999,1.5008,1.4768;0.165,2.4183,1.4768;0.231,3.3413,1.4768;0.31,4.6151,1.4768;0.374,5.6488,1.4768;0.456,6.8118,1.4768;0.543,8.0856,1.4768;0.646,9.5809,1.4768;0.731,10.725,1.4768;0.8,11.538,1.4768;0.879,12.571,1.4768;0.939,13.494,1.4768;1,14.307,1.4768",
"4.8463,72.695",
"14789777643",
"18.73",
"4.6825,4.6825",
"0.17085,0.25627",
"93.65",
"0,3.0934;1,6.7326,1.3951",
"22.721,113.61",
"0,1;0.498,0.98;1,1",
"15541095697",
"97.552,97.552",
"0.18452,0.39979",
"0,8.0636;1,9.07,1.9661",
"0.012704,0.012704",
"0,0.98;1,0.98",
"15611818891",
"2.0811,2.0811",
"0.38441,1.0091",
"41.622",
"0,0;0.0999,1.2507,1.2307;0.165,2.0152,1.2307;0.231,2.7844,1.2307;0.31,3.8459,1.2307;0.374,4.7074,1.2307;0.456,5.6765,1.2307;0.543,6.738,1.2307;0.646,7.9841,1.2307;0.731,8.9379,1.2307;0.8,9.6147,1.2307;0.879,10.476,1.2307;0.939,11.245,1.2307;1,11.922,1.2307",
"2.3372,35.057",
"0,0.99;1,0.99",
"15343112743",
"0,12.599;1,12.599",
"0.019851,0.019851",
"15343033007",
"23.412,23.412",
"0.21356,0.21356",
"70.238",
"0,0;0.1,12.913;0.2,14.169;0.3,14.71;0.4,14.983;0.5,15.127;0.6,15.203;0.7,15.24;0.8,15.256;0.9,15.261;1,15.261",
"0.0023821,0.0023821",
"0,1;0.097598,0.5125;0.2,0.91077;0.3,0.95479;0.4,0.97712;0.5,0.98896;0.6,0.99517;0.7,0.99822;0.8,0.99954;0.9,0.99995;1,1",
"13409952468",
"0.21342,0.30753",
"0,0;1,17.318",
"0.0045442,0.0045442",
"0,1;0.49837,0.86875;1,1",
"15123700665",
"0,0;1,19.57,0.98563",
"0.0056803,0.0056803",
"0,1;0.498,0.94;1,1",
"http://www.roblox.com/asset/?id=13712000835",
"0,8.0636;1,8.0636",
"2.8769,2.8769",
"0.27807,0.55615",
"57.539",
"0,0;0.40009,9.9715,2.9004;1,13.302,3.4001",
"0.0056206,0.0056206",
"15541274353",
"1.4452,1.4452",
"0.41516,0.41516",
"28.904",
"28.904,28.904",
"0,0;0.067332,12.616;1,12.616",
"0.012156,0.012156",
"15540708649",
"242.74,242.74",
"0.074153,0.16067",
"8.0914",
"0,0;0.53306,7.9565,2.3641;1,9.0238,3.299",
"0.049394,0.049394",
"15548193114",
"1.5344,1.5344",
"0.16293,0.29328",
"30.687",
"0,12.895;0.1,5.0872,2.0505;0.2,3.217,1.8702;0.3,2.022,2.022;0.4,1.2539,1.2539;0.5,0.74603,0.74603;0.6,0.41229,0.41229;0.7,0.20089,0.20089;0.8,0.077284,0.077284;0.9,0.016651,0.016651;1,0",
"0.00078055,0.00078055",
"13417032203",
"0,3.8667;1,8.4158,1.7438",
"28.401,142.01",
"46.825,46.825",
"0.10678,0.17085",
"46.825",
"0,0;0.1,12.357;0.2,13.9;0.3,14.571;0.4,14.912;0.5,15.093;0.6,15.188;0.7,15.234;0.8,15.254;0.9,15.261;1,15.261",
"0,0;0.1,0.80967;0.2,0.91077;0.3,0.95479;0.4,0.97712;0.5,0.98896;0.6,0.99517;0.7,0.99822;0.8,0.99954;0.9,0.99995;1,1",
"13348146849",
"28.095",
"0,0,0.50872;0.1,12.325,0.50872;0.2,13.883,0.50872;0.3,14.563,0.50872;0.4,14.908,0.50872;0.5,15.091,0.50872;0.6,15.187,0.50872;0.7,15.234,0.50872;0.8,15.254,0.50872;0.9,15.261,0.50872;1,15.261,0.50872",
"0,0;0.1,0.84615;0.2,0.92843;0.3,0.96388;0.4,0.98177;0.5,0.99122;0.6,0.99616;0.7,0.99859;0.8,0.99963;0.9,0.99996;1,1",
"13401773376",
"0,0;0.2,7.3012;1,9.7349",
"0.0070345,0.0070345",
"15667561065",
"0,-28.401,0",
"14.047",
"0.17085,0.42712",
"468.25,468.25",
"0,0;0.43185,1.7438;1,0",
"0,0;1,0.3,0.2625",
"14111878332",
"0,0;0.2,8.7614;1,11.682",
"0.0084414,0.0084414",
"0,0;0.48753,0.9375;1,1",
"11988904285",
"13.007",
"2.3974,2.3974",
"0.33369,0.83422",
"47.949",
"0,0;0.10796,7.6848,1.6767;0.16599,0.62099,0.62099;1,0",
"29.078,145.39",
"14638171362",
"0,2.9109,0.9703;1,2.9109,0.9703",
"9.409",
"1.8818,1.8818",
"0.31885,0.74397",
"37.636",
"0,1.9406;0.45761,2.0619;0.50249,12.25;0.68204,2.3045;1,0",
"54.777,127.81",
"0,1;0.50163,0.90625;1,1",
"1.5054,1.5054",
"0.33213,0.66426",
"30.109",
"-150.54,150.54",
"0,0;0.26808,4.4876,0.84901;1,0",
"29.214,160.68",
"2.7098,2.7098",
"0.36731,0.36731",
"2.178",
"0,0;0.54364,8.2475;1,0",
"0.0023372,0.0023372",
"0,3;1,-1.5375",
"14135200984",
"0,0.68627,0,0;1,0.68627,0,0",
"0,9.0558;1,7.277",
"65,200",
"0,1,1.0125;1,1,1.0125",
"0,0;0.80065,0;1,1",
"7.58",
"5.8564",
"1.4641,1.4641",
"0.54641,1.7758",
"29.282",
"-73.205,73.205",
"0,0;0.15529,12.542,2.625;1,19.886,5.8084",
"1.4641,183.01",
"0,1;0.096194,0.98125,0.013416;0.50053,0.95625,0.04375;1,1",
"9.4318",
"2.3579,2.3579",
"0.33928,1.1027",
"47.159",
"-117.9,117.9",
"0,0;0.040368,6.337,3.5822;1,20.485,3.0409",
"1.7261,1.7261",
"16034329589",
"0,0;0.040368,5.7609,3.2565;1,18.622,2.7645",
"0.15011,0.15011",
"0,1;0.4963,0.93125,0.06875;1,1",
"16034294138",
"0,5.031,0",
"2.645",
"0,0,0,0;1,1,0,0",
"1.2,2",
"0,0.55026;0.0741,0.75464,0.62887;1,0",
"6.2887,27.67",
"2.3292",
"14565296397",
"0,1,0.95686,0.85882;1,1,0.95686,0.85882",
"0.55,1.6",
"-21,-21",
"0,0;0.10462,3.483,0.89272;0.22662,5.319,1.4948;0.43062,6.858,1.8636;0.72662,7.938,2.8057;1,8.1,4.4808",
"2.43,11.34",
"0,0;0.029374,0.8625,0.03125;0.12516,0.95,0.03125;1,1",
"14329791140",
"0.55,1.5",
"0,0;0.099874,8.0352;0.19587,11.146,1.1808;0.34787,14.191,1.2816;0.50587,16.2,1.584;0.66387,17.561,2.4624;0.79387,18.533,2.6784;0.90387,19.116,3.384;1,19.44,4.32",
"13,13",
"10859315454",
"0,1,0,0;1,0,0,0",
"0.54,0.82",
"-22,-22",
"0,0;0.09062,4.3416;0.21462,7.0308,1.2234;0.40862,8.8128,1.5003;0.63262,9.5904,2.375;1,9.72,4.0754",
"0.00162,0.00162",
"0,1;0.03576,0;0.4023,0.0875;0.51724,0.25625;0.55683,0.7;0.62835,0.90625;0.72158,0.9625;1,1",
"14934174111",
"0.25,0.41",
"0,4.86;1,4.86",
"0,1;0.028097,0;0.52363,0.0875;0.5696,0.43125;0.63346,0.7875;0.74713,0.95;1,1",
"14934040881",
"0.25,0.54",
"0,0;0.12587,2.2881;0.28387,4.0446;0.55787,5.1183;1,5.7509",
"0,1;0.03576,0;0.38697,0.08125;0.53512,0.24375;0.56194,0.6125;0.62197,0.85;0.72158,0.9625;1,1",
"14933703449",
"0.37,0.75",
"-45,-45",
"0,0;0.045874,3.051;0.21587,5.859;0.46587,7.263;1,8.1",
"0,1;0.021711,0;0.21839,0.20625;0.32184,0.625;0.447,0.90625;0.63602,0.9625;1,1",
"13819558160",
"0,0;0.04262,3.3568;0.16662,5.8281;0.32662,5.7855;0.47662,6.1197;0.61662,6.0571;0.73262,6.2659;1,6.1781",
"0.0010297,0.0010297",
"0,-0.55;1,-0.55",
"14933397813",
"0.35,0.47",
"0,0;0.099874,3.429;0.25187,6.21;0.54662,7.6854;1,8.3446",
"0,0;0.20179,0;0.33461,0.46875;0.52874,0.7875;1,1",
"13604373157",
"0.13,0.39",
"12362535518",
"0,43.74;1,43.74",
"0,5.3471;1,4.0382",
"22.68,64.8",
"5.785",
"0,8.0167;1,8.0167",
"0.0012809,0.0012809",
"1.0279",
"13634052022",
"0,2.1209,2.1209;0.18456,1.7674,1.7674;1,0",
"14.995,74.975",
"0,1.0213;0.09,2.4942;1,3.451",
"10.751,83.318",
"0,0;0.041874,0.74886;0.16587,1.7815;0.46387,2.5432;1,2.8469",
"0.1,0.34",
"0,0;0.21,8.0676;0.48,0;0.67,2.1222;1,0",
"81,324",
"0,-3;0.12,1.57;0.25,-2.6;0.38,1.8;0.54,-1.6;0.71,1.87;0.8,-2.6;1,3",
"16009847884",
"0.34,0.7",
"0,0;0.027874,0.96153;0.13987,2.2836;0.44387,3.0157;1,3.2779",
"19.44,56.7",
"39,360",
"14934110324",
"0,-35,0",
"0.6,0.9",
"0,0;0.1982,1.0625,1.0625;1,0",
"15,250",
"16034702358",
"10.375",
"2.5937,2.5937",
"0.30843,1.0024",
"51.875",
"-129.69,129.69",
"0,0;0.040368,6.9707,3.9404;1,22.533,3.345",
"2.0886,2.0886",
"0,0.70196,0.70196,0.70196;1,0.70196,0.70196,0.70196",
"1,3.5",
"1,200",
"0,1;0.26233,0.19075;1,1",
"534953301",
"0,0;0.16041,2.7329;1,0",
"0,0.53333,0.16471,0.16471;1,0.53333,0.16471,0.16471",
"0,0;0.49677,6.2963;1,0",
"0,1,0.16471,0.16471;1,1,0.16471,0.16471",
"0.075,0.1",
"0,0;1,10",
"0,2;1,2",
"0,1;0.099894,0;0.64323,0.175,0.081828;0.82611,0.26875,0.10625;1,1",
"16047673986",
"0.8,2.6",
"0,0;0.045294,7.8995,2.625;1,11.768,2.375",
"0.9,2.7",
"0,0;0.16755,0.625,0.625;1,0",
"55,75",
"16034414651",
"125",
"0,0;0.59989,1.1875,1.1875;1,0",
"50,125",
"0,0;1,0.525",
"16047509150",
"0,0.99608,0.098039,0.098039;1,0.99608,0.098039,0.098039",
"0.14,0.14",
"0,0;0.10129,9.1922,0.23001;1,10.907,0.6875",
"0,1;0.49947,0;1,1",
"15855894460",
"0,0;1,-1.275",
"16047618456",
"16034333422",
"0,0.67451,0.13725,0.13725;1,0.67451,0.13725,0.13725",
"0,0;0.093552,3.125;1,3.75",
"16047535465",
"17.5",
"0.31,1.14",
"175,325",
"0,2.875;0.2685,4.5,0.61086;1,5,1.4375",
"16047548771",
"0,0;1,2.7375",
"0,1;0.096194,0.98125,0.013416;0.50053,0.90625,0.04375;1,1",
"175,350",
"0,0;0.11129,11.998,0.23001;1,16.235,0.6875",
"15855905821",
"0.6,1.5",
"0,0;0.16755,0.4375,0.4375;1,0",
"25,75",
"16034453852",
"0,1,0.058824,0.058824;1,1,0.058824,0.058824",
"0,1.1475;1,4.2262",
"0,0.84293;1,1",
"8944348380",
"0,0.61961,1,0.98824;1,0.61961,1,0.98824",
"0,0;1,1.9048",
"196969716",
"0,0;1,2.7976",
"http://www.roblox.com/asset/?id=5726444189",
"9632168658",
"0,1,0.86667,0.45882;1,1,0.86667,0.45882",
"18240275668",
"0,1,0.92941,0.78824;1,1,0.92941,0.78824",
"0,0;1,40",
"0,1;0.10461,0.65839;0.89788,0.87578;1,1",
"13306912221",
"0,1,1,0.69804;1,1,1,0.69804",
"0,2;1,1;1,0.99379",
"0,1;0.1,0.4;0.9,0.4;1,1;1,0",
"-655,655",
"0,7.4375;1,10",
"0,1;0.50053,0.86875,0.0875;1,1",
"10558425570",
"0.1,1",
"14494884246",
"14582828286",
"0,0.68235,0.36471,1;1,0.68235,0.36471,1",
"500,500",
"0,12;0.21735,11.48;0.55935,9.6;0.82135,7;1,4.08",
"14426307916",
"0,0.45098,0.13333,1;1,0.45098,0.13333,1",
"0,0;0.25187,0.40984;0.81016,0.37705;1,0.60656",
"0,1;0.15024,0.93125;0.47011,0.9;0.76575,0.94375;1,1",
"9563725822",
"0,0.46667,0,1;0.23183,0,0,0;0.51038,0.66667,0.33333,1;0.75606,0,0,0;1,0.46667,0,1",
"0,18.801;1,0",
"2.7347,6.8368",
"0,1,0.43529,1;1,1,0.43529,1",
"14425843511",
"0,7.6;1,7.6",
"14457094589",
"0,0.62745,0.36078,1;1,0.62745,0.36078,1",
"500",
"0,0.1;1,0.18",
"1,8",
"0,0;1,0.66333",
"14582794847",
"455,455",
"0,4.48;1,4.48",
"0,1;0.50106,0;1,1",
"10558510611",
"0,0.94902,0.38039,1;1,0.94902,0.38039,1",
"0,12;1,12",
"14582813693",
"86",
"0,0;0.59989,1.375,0.605;1,0",
"31,48",
"10205180639",
"0,0.70196,0.28627,1;1,0.70196,0.28627,1",
"32,32",
"0.11358,0.28394",
"0,7.5144,1.2524;1,7.5144,1.2524",
"0.0012965,0.0012965",
"1.1123",
"0,0.66667,0.12941,1;1,0.66667,0.12941,1",
"0,3.9946;0.50264,6.1957;0.99577,7.9076;1,8.1522",
"11372606236",
"14447188478",
"0,3.9946;0.49894,14.348;0.99471,15;1,15",
"11372772717",
"0,0.78824,0.6,1;1,0.78824,0.6,1",
"-35,35",
"0,0;0.28556,7.0687;0.41956,8.9853;0.52946,10.386;0.69346,11.508;1,12.021",
"0,1;0.26956,0.88125,0.01875;1,1",
"10357918337",
"0,0.62353,0.35294,1;1,0.62353,0.35294,1",
"14477910720",
"0,0.61176,0.38824,1;1,0.61176,0.38824,1",
"0,2.375;1,3.4375,0.1875",
"0,1;0.29968,0;0.50053,1;0.70085,0;1,1",
"1084955012",
"0,3.9946;0.50423,13.614;0.98996,15;1,15",
"0,20,0",
"0,0.81569,0.25882,1;1,0.81569,0.25882,1",
"-160,160",
"0,0.5,0.5;1,0.5,0.5",
"12800353201",
"0,0.75294,0.32941,1;1,0.75294,0.32941,1",
"10,120",
"0,11;1,11",
"14315288248",
"13937758983",
"0,0.72549,0.28627,1;1,0.72549,0.28627,1",
"0,14;1,14",
"0,0;1,0,0.78689",
"14050321697",
"185",
"0,0;0.501,0.315,0.188;1,0",
"3.5,5.8",
"10558378459",
"12800351913",
"0,13.742;1,14.304",
"0,1;0.5,0.93125,0.06875;1,1",
"9973574373",
"0,10.44;0.50264,16.192;0.99577,20.666;1,21.305",
"8.6244",
"11372587580",
"0,0.1;1,0.39667",
"0,0.78824,0.25098,1;1,0.78824,0.25098,1",
"http://www.roblox.com/asset/?id=15470822455",
"0,0.33333,0.24314,1;1,0.33333,0.24314,1",
"0,10;0.14191,9.3443;1,0",
"0,1;0.20275,0.18125;0.4393,0;0.77347,0.175;1,1",
"https://assetgame.roblox.com/asset/?id=13745995980&assetName=vortex_impact_2_1/",
"0,17;0.21935,15.017;0.40535,12.523;0.66535,8.2167;0.84335,4.42;1,0",
"0,1;0.60335,0.84667;1,0.45667",
"14412529554",
"0,0.18431,0.1451,0.24314;1,0.18431,0.1451,0.24314",
"-45,45",
"0,3.5625;0.057082,5.8125;0.12156,7.3125;0.20613,8.375;0.28911,8.8125;0.57347,9.5;0.89905,10;1,10",
"0,1;0.50106,0.9375,0.0625;1,1",
"10358044068",
"0,1;0.493,0.99;1,1",
"14197758636",
"0,0.1;1,0.62667",
"0,0.83137,0,1;1,0.83137,0,1",
"0.375,0.5",
"-650,500",
"0,0;0.12344,12.477,1.3674;0.7394,12.819,1.3674;1,2.7347",
"0.027347,0.027347",
"0,1;0.5,0.5,0.25;1,1",
"8084911316",
"0,0.66667,0,1;0.28547,0,0,0;0.80277,0,0,0;1,0.66667,0,1",
"0,10;0.54545,7;0.54598,10;1,0",
"13.674,13.674",
"0,4.59;1,8.5",
"14435065552",
"-325,-325",
"0,4;1,4.625,0.125",
"0,1;0.50053,0.89375,0.05;1,1",
"10357952493",
"0,7.1369;0.28946,8.709;0.53746,9.9887;0.74946,10.537;1,10.969",
"0,1;0.29915,0.175,0.175;0.50053,1;0.70032,0.5875,0.1125;1,1",
"-455,-455",
"0,6.3;1,6.3",
"0,1;0.50053,0.7875,0.125;1,1",
"10893072914",
"0,0.10196,0.094118,0.12941;1,0.10196,0.094118,0.12941",
"0,4.34;1,4.34",
"13937721366",
"0.53,0.53",
"0,12.8;1,12.8",
"0,0.9875;0.5,0.84375,0.09375;1,1",
"1,30",
"0,15;0.10135,12;0.26135,7.65;0.46135,4;0.71335,1.4167;1,0",
"0,1;0.50013,0.14;1,0.45667",
"14426232568",
"0,25;0.094126,17.417;0.20413,12.833;0.44613,6.4167;0.69413,2.75;1,0",
"0.45,0.45",
"-455,455",
"0,4.8125,0.3125;0.5407,3.375,0.14353;1,0",
"0,0;0.13466,11.452,0.34184;0.76559,10.768,0.34184;1,2.7347",
"0,1;0.5,0.25,0.25;1,1",
"7.8",
"0,7.1;1,7.1",
"165,165",
"0,0,0.015686,1;1,0,0.015686,1",
"0,0.30588,0.47059,0.67059;1,0.30588,0.47059,0.67059",
"0,4.4375,0.125;1,4.8125,0.125",
"0,1;0.10339,0.9125;0.18901,0.80625;0.2504,0.6375;0.3021,0.55625;0.40226,0.51875;0.52181,0.5875;0.62682,0.70625;0.72375,0.8125;0.82714,0.9125;1,1",
"14186189742",
"0,1;0.10339,0.9125;0.19225,0.6;0.27464,0.25;0.36187,0.0875;0.48465,0.05625;0.59774,0.16875;0.67367,0.43125;0.75283,0.7375;0.82714,0.9125;1,1",
"rbxasset://textures/particles/sparkles_main.dds",
"0,0.3098,0.66667,1;1,0.3098,0.66667,1",
"-25,25",
"0,4.1875,0.4375;1,4.75,0.8125",
"0,1;0.50081,0.90625;1,1",
"-0.11",
"10372847108",
"0,0.27451,0.65098,1;1,0.27451,0.65098,1",
"0,1;0.056543,0.575;0.16478,0.275;0.49273,0;0.68498,0.2125;0.84168,0.7875;1,1",
"https://assetgame.roblox.com/asset/?id=12363775961&assetName=flare_8",
"0,0.11373,0.30196,0.5451;1,0.11373,0.30196,0.5451",
"0,0;0.079646,0.5;0.14454,2.125;0.25074,3.3125;0.412,4;1,4",
"0,0;0.49919,0;0.64943,0.05;0.74475,0.16875;0.81099,0.4;0.84491,0.675;0.88691,0.8375;1,1",
"0,1;0.49758,0.54375;1,1",
"7216849703",
"0,2.625,0.125;1,6.6875,0.625",
"0,1;0.14055,0.95;0.26979,0.89375;0.42003,0.86875;0.61874,0.88125;0.81422,0.9375;1,1",
"0,0.3451,0.60784,1;1,0.3451,0.60784,1",
"0,0;0.49853,1.4375;1,0",
"0,-1.5;1,-1.5",
"298984512",
"0,0.4902,0.65098,1;1,0.4902,0.65098,1",
"-150,-100",
"0,8.8125,1.1875;0.27876,6.625,0.74149;0.62242,4.4375,0.53224;1,2.9375",
"0,1;0.037157,0.9;0.085622,0.4;0.15347,0.09375;0.26817,0;0.33441,0.05625;0.39903,0.7;0.47173,1;1,1",
"14197513621",
"-75,0,0",
"0,0.27843,0.44706,1;1,0.27843,0.44706,1",
"0,0;0.057522,8.875;0.12684,10;1,10",
"6,9",
"0,0.38039,0.5451,1;1,0,0,0",
"43",
"0,0;0.10264,2.068;0.29464,3.9513;0.60864,5.1588;1,5.4707",
"0,50",
"0,1;0.20027,0;1,0",
"11025877566",
"0,0.32157,0.59216,1;1,0.32157,0.59216,1",
"25,35",
"0,1;0.50565,0.675;1,1",
"0,0,0.33333,1;1,0,0.33333,1",
"9541055154",
"0,1;0.52,0;1,1",
"10517580193",
"1.23",
"0,0;0.47146,0.2125;0.92653,1;1,1",
"0,0.17255,0.41961,1;1,0.17255,0.41961,1",
"14050898403",
"0.375",
"0,1;0.1147,0.86875;0.21325,0.7;0.32956,0.40625;0.48465,0.3125;0.59128,0.41875;0.70275,0.64375;0.8336,0.83125;1,1",
"0,0.12941,0.30588,0.79608;1,0.12941,0.30588,0.79608",
"http://www.roblox.com/asset/?id=11829306338",
"0,0.48627,0.55294,1;1,0.48627,0.55294,1",
"567502351",
"0,0.12157,0.12157,0.12157;1,0.85098,0.85098,0.85098",
"100,200",
"1,5",
"0,2.9667,1.99;0.26,5.27,1.89;1,7",
"0,0.11875,0.11875;0.73599,0.96273,0.031351;1,1",
"15202042297",
"2.925",
"0,1,0.42745,0.043137;1,0.86275,0.25882,0.019608",
"200,360",
"0,0.5;1,0.1",
"7,13",
"0,1;0.48403,0;1,1",
"8511527728",
"0,8,0",
"0,1,0.37647,0.18824;1,1,0.47059,0.22353",
"94",
"0,4.5,1;1,0",
"0,1;0.5,0.8;1,1",
"http://www.roblox.com/asset/?id=11534281007",
"0,1,0.65882,0.52157;1,1,0.81176,0.81176",
"0.27,0.35",
"0,1;0.11,2.7;1,10",
"7,16",
"0,0;0.40224,0.17391;0.7061,0.70186;1,1",
"341300088",
"0,-200,0",
"0,1,0.44706,0.26275;1,1,0.44706,0.26275",
"0,0.5;0.403,0.35;0.528,0.7;0.756,0;1,0",
"0,0.45963;1,1",
"0,1,0.47843,0.21961;0.5346,1,0.32157,0.0078431;1,1,0,0",
"0,0;0.054795,10;0.7877,10;1,10",
"0,0;0.16563,0.36646;0.49315,1;1,1",
"15202086620",
"0,0.42353,0,0.79608;1,0.42353,0,0.79608",
"900",
"0,25;1,25",
"16028031394",
"0,0.82745,0.41961,1;1,0.82745,0.41961,1",
"0,0,-5000",
"0,12.297,1.5;0.10372,12.043,1.0276;0.18772,11.26,0.8125;0.24172,7.4327,2.0876;0.34172,6.2149,0.75;1,0",
"0,1.1073;0.49772,1.9776;0.73172,4.2722;1,6.9122",
"0,1;0.48372,1;0.48572,0;1,0;1,0",
"0,0.57255,0.83529,1;1,0.57255,0.83529,1",
"0,2.2286,0.91429;0.50149,5.8857,0.793;1,7.6,0.68571",
"15,35",
"0,0;1,0.83607,0.32787",
"0,0.95082;1,1",
"11866744589",
"0.25,2",
"0,0.20765;1,1",
"0,2.0571,2.0571;1,0",
"35,65",
"0,3.6,2.1714;0.1846,2.5143,1.7706;0.21525,4.1143,1.704;0.24664,2.3429,1.6359;0.33782,2.9143,1.4379;0.36846,1.3143,1.3143;0.43199,3.3714,1.1852;0.45291,2,1.1478;0.50673,3.4286,1.0443;0.55755,1.7143,0.96042;0.61136,3.0857,0.86957;0.6861,0.91429,0.70234;0.73543,1.7714,0.59866;0.80643,0.8,0.44308;1,0",
"5,100",
"0,8.0717,0.91429;0.52841,10.755,0.793;1,14.542,5.1581",
"5,60",
"0.25,1.5",
"0,0.85714,0.85714;1,0",
"15,100",
"0,0;1,3",
"0,-45,0",
"60,35",
"http://www.roblox.com/asset/?id=14093540059",
"0,0,1,1;1,0,1,1",
"0,0.44706,0.97255,1;1,0.44706,0.97255,1",
"14807351014",
"0,0.5;0.23651,0.775;0.54076,0.9125;1,1",
"0,0.5;0.014925,0.81875;0.044776,1;0.29506,1;0.72905,0.78125;0.83697,0.51875;0.92423,0.26875;1,0",
"11229900299",
"6.085",
"0,0,0.20784,0.5451;1,0,0.20784,0.5451",
"1,70",
"0,0;0.11721,0.625;1,1.125",
"180,0",
"0,1;0.14759,0.35519,0.045581;0.50753,0.3388,0.30055;1,1",
"http://www.roblox.com/asset/?id=12800351571",
"0,5.3125;1,5.375",
"0,1;0.68094,0.5625;1,1",
"7857596636",
"11861733639",
"0,4.1875;1,5.5",
"0,1;0.50107,0.35625;1,1",
"0,0.047059,0.69804,1;1,0.047059,0.69804,1",
"0.35,0.45",
"0,0;0.50032,4.25,0.2092;1,1.0652",
"0,0;0.49518,0.16;1,0",
"0,1;0.25,0;0.5,1;0.757,0;1,1",
"0,0;0.2056,2.9375;1,0",
"0,1;0.51,0.35;1,1",
"0,15,0",
"0,0;0.502,0.35;1,0",
"0,1;0.05,0;0.1,1;0.15,0;0.2,1;0.25,0;0.3,1;0.35,0;0.4,1;0.45,0;0.501,1;0.55,0;0.6,1;0.65,0;0.7,1;0.75,0;0.8,1;0.85,0;0.9,1;1,1",
"http://www.roblox.com/asset/?id=12072303767",
"0,0;0.206,5;1,0",
"-65,-65",
"0,0.5;0.5,0;1,0.75",
"0,1;0.5,0.25;1,1",
"http://www.roblox.com/asset/?id=13712001736",
"6.25",
"0,0;1,11",
"0,0;1,-0.29333",
"0,1;0.49918,0.75;1,1",
"8214516794",
"0,55,0",
"0,0.054902,0.92157,1;1,0.054902,0.92157,1",
"65",
"0,0;0.25033,1.25,0.54348;1,0",
"0,0;0.49483,0.1875,0.15;1,0",
"http://www.roblox.com/asset/?id=8926705013",
"0,0;0.23576,0.97826,0.59783;1,0",
"0,0;0.47417,0.225,0.1875;1,0",
"0.35,0.5",
"52",
"-255,255",
"0,2.2404;1,3.7705",
"4.5,8",
"0,70,0",
"0,0.066667,0,1;1,0.066667,0,1",
"0,2;1,0",
"0,0;0.29906,-0.3375;0.57503,-0.7875;0.73872,-1.425;1,-3",
"0,1;0.4,1;0.45263,0;0.60737,0;1,1",
"0,100,0",
"0,2;1,0.375",
"0,0.075;0.25603,0,0.10605;0.43127,-0.525,0.16924;1,-2.175,0.4125",
"0,1;0.12316,1;0.26526,0;0.57158,0;1,1",
"10435576555",
"12788868051",
"4.875",
"0,1;0.26657,0.038251;0.52861,0;1,1",
"0,1;0.9,0.757;1,1",
"13370272316",
"0,1;0.9,0.35;1,1",
"13712010201",
"0,1;0.9,0.75;1,1",
"12414458390",
"11",
"0,-15,0",
"7.89",
"0,1,0.50588,0.07451;1,1,0.50588,0.07451",
"0.375,0.625",
"0,0.125,0.025;1,0",
"0,1;0.25,0.2;1,1",
"0,2,1;1,0",
"6.605",
"0,1,0.35294,0.054902;1,1,0.35294,0.054902",
"0,5,1;1,1,1",
"0,0;1,0.975",
"0,1;0.5,0.95;1,1",
"14163162698",
"4.85",
"0,0;0.501,0.5,0.5;1,0",
"0,0;0.24801,1.6125;0.50663,0;1,-3",
"13768810492",
"0,1,0.13725,0.023529;1,1,0.13725,0.023529",
"0.8,2.5",
"250",
"-700,700",
"0,0;0.40116,0.6875,0.6875;0.67024,0.055478,0.055478;1,0",
"http://www.roblox.com/asset/?id=8068783649",
"0,1,0.4902,0.36078;1,1,0.4902,0.36078",
"0,10.7,0.86735;1,12.675,5.1933",
"0,0;1,-0.12,0.24",
"0,0;0.6992,0;0.75431,0.4;0.82893,0.7125;0.89897,0.88125;0.95178,0.95625;1,1",
"http://www.roblox.com/asset/?id=11395090403",
"6.167",
"-18,18",
"0,13.5;0.25,27,0.5;1,27",
"0,0.16875,0.09375;1,1",
"0,0;0.6969,0;0.77038,0.5;0.84845,0.7875;0.92537,0.925;1,1",
"http://www.roblox.com/asset/?id=11395118687",
"0,0;0.6946,0;0.76923,0.5375;0.86223,0.84375;0.93341,0.95;1,1",
"http://www.roblox.com/asset/?id=11395089850",
"0,0.80784,0.22353,0.058824;1,0.80784,0.22353,0.058824",
"0,0;0.25714,2.7184;1,0",
"0,1;0.29265,0;1,0",
"11187840108",
"0,0,200",
"0,1,0.20784,0.047059;1,1,0.20784,0.047059",
"0.65,0.65",
"0,1.8447;0.27563,3.3981;1,0",
"13818306392",
"16955854038",
"-3,-3",
"0,1;0.20056,0;0.79661,0;1,1",
"17063107542",
"0,0.27451,0.98824,1;1,0.27451,0.98824,1",
"0.45,0.9",
"92",
"0,0;0.508,0.05,0.05;1,0",
"1084996976",
"0,0.3125;1,1.4375",
"0,1",
"0,1;0.48571,0;0.60504,0;1,1",
"13410359900",
"0,0.3125;1,1.0625",
"0,1;0.48571,0;0.61513,0;1,1",
"0,1;0.49947,0.73575;1,1",
"1075864321",
"0,0.05,0.05;0.3,0.05,0.05;1,0",
"0,1;0.10092,0;1,0",
"17086409913",
"0,0.43922,1,0.90588;1,0.43922,1,0.90588",
"0.75,0.75",
"1,160",
"0,0;0.50861,0.9375;1,0",
"0,1;0.053681,0;0.97699,0;1,1",
"8163218169",
"0,0.36471,1,0.95686;1,0.36471,1,0.95686",
"0,0;0.261,0.1,0.1;1,0",
"9470888178",
"0,0;0.28701,3.8125;0.41808,5.5;0.52549,6.9375;0.693,6.94;1,6.94",
"0,0.22745,1,0.84706;1,0.22745,1,0.84706",
"0,0.875,0.875;1,0",
"0,0.1875,1;1,-0.4875,1",
"6763809313",
"0,0.45098,0.89804,1;1,0.45098,0.89804,1",
"0,0.3098,0.9098,1;1,0.3098,0.9098,1",
"0,1;0.486,0.6;0.605,0.6;1,1",
"0,0.27451,0.94118,1;1,0.27451,0.94118,1",
"0,0.3098,0.98824,1;1,0.3098,0.98824,1",
"16956515291",
"0,0.33333,0.66667,1;1,0.33333,0.66667,1",
"0,1;1,3.6875",
"0,1;0.4976,0.325;1,1",
"12881893726",
"200",
"0,0;0.49198,14.944;1,0",
"3,10",
"180,-180",
"0,1;0.5024,0.9125;1,1",
"0,1;1,3.125",
"11974778836",
"-360,-360",
"0,7.2;1,7.2",
"0,1;0.5008,0.55;1,1",
"7216847656",
"0,1;0.48802,0;1,1",
"0,0;0.5008,0.375;1,0",
"0,1;0.4984,0;1,1",
"13644087339",
"0,0;0.5008,0.5;1,0",
"0,1,0.74118,0.22745;1,1,0.74118,0.22745",
"0,0;0.322,0.4;0.85,1.25;1,1.5585",
"1.25,1.25",
"0,0;1,-0.013333",
"0,1;0.28427,0.58333;0.49827,0;0.70027,0.72333;1,1",
"-0.25",
"http://www.roblox.com/asset/?id=14641036736",
"13712007292",
"0,1,0.74902,0.25098;1,1,0.74902,0.25098",
"16664715772",
"0,0.76471,0.76471,0.76471;1,0.76471,0.76471,0.76471",
"0,0.125,0.125;0.5,0.25,0.125;1,0",
"5,8",
"0,1;0.25,0;0.75,0;1,1",
"13378753362",
"0,1,0.76078,0.2;1,1,0.76078,0.2",
"0,1;0.099533,0;0.646,0.456,0.01;1,1",
"10370558405",
"0,0;0.646,0.456,0.01;1,1",
"10370554629",
"10370562173",
"10370547691",
"0,40,0",
"0,1,0.86275,0.31373;1,1,0.86275,0.31373",
"0,3.75;1,0",
"0,1.0125;1,-0.047417",
"0,1;0.2,1;0.5,0.5;0.8,0.5;1,1",
"12074324396",
"0,2;1,10",
"0,0;0.5,-0.075;1,0.5625",
"0,1;0.14822,0.95333;0.252,0.81;0.324,0.673;0.392,0.6;0.498,0.55;0.582,0.75;0.64958,0.91875;0.78753,1;1,1",
"http://www.roblox.com/asset/?id=567395887",
"16.5,17.5",
"45,360",
"16,17",
"0,-0.60667;1,0.55333",
"13,14",
"13.5,14.5",
"10.5,10.5",
"0,0.16863,0.52941,1;1,0.16863,0.52941,1",
"0,13;1,13",
"13771290435",
"0,0.46667,1,1;1,0.46667,1,1",
"0,2.4375;1,2.5625",
"0,0;1,0,1.377",
"7216849325",
"13773336783",
"0,0.2,0.43922,1;1,0.2,0.43922,1",
"11862160354",
"11864126141",
"11862186106",
"0,0.96078,1,0.24314;1,0.96078,1,0.24314",
"0,0.94902,1,0.39608;1,0.94902,1,0.39608",
"0,0.89804,1,0;1,0.89804,1,0",
"0,0.93333,1,0.32941;1,0.93333,1,0.32941",
"0,0,1,0.31765;1,0,1,0.31765",
"0,0.43529,1,0;1,0.43529,1,0",
"0,0.26275,1,0.26275;1,0.12549,1,0.22745",
"0,0.082353,0.5451,0;1,0.082353,0.5451,0",
"0,0.26667,1,0.2549;1,0.26667,1,0.2549",
"0,0;0.80028,0;1,1",
"0,0.225;1,0",
"0,0.58824,0.28235,0.96078;0.30104,0.027451,0.054902,0.082353;0.65225,0,0,0;1,0,0,0",
"14029063178",
"0,1;0.30212,0.4875;0.75031,0.5875;1,1",
"0,1,0.011765,0.57255;1,1,0.011765,0.57255",
"http://www.roblox.com/asset/?id=6091329339",
"0,0.68627,0.64706,1;1,0.68627,0.64706,1",
"0,0.59375;0.1985,0.5;0.804,0.63125;1,1",
"0,1;0.50249,0.65625;1,0",
"0,1,0.4549,0.4549;1,1,0.4549,0.4549",
"0,0;0.33458,0.10625;0.78027,0.44375;1,1",
"0,0;0.069825,1;1,0",
"0,1;0.20225,0;0.87765,0;1,1",
"0,0;0.097257,1;1,0",
"0,0.28125;0.76683,0.55;1,1",
"0,0;0.072319,1;1,0",
"0.07078",
"0.053726",
"0,0.8125;0.30961,0.48125;1,1",
"0,1;0.71322,0.25625;1,0",
"0,1;0.099875,0;1,1",
"0,1;0.83666,0.43125;1,0",
"0,0.98431,0.56078,1;1,0.98431,0.56078,1",
"0,1;0.47566,0.875;0.78152,0;0.99625,1;1,1",
"0,1;0.27591,0.69375;0.85643,0.81875;1,1",
"0,0;0.083541,1;1,0",
"0,1,0.43137,0.43922;1,1,0.43137,0.43922",
"0,0;1,0"},
E = {"c1.i2.k3.n4.p5.q6.w7.y8.B9.Ea.Fb",
"bc.cd.he.kf.n4.og.ph.ri.wj.yk.zl.Bm.En",
"cd.i2.ko.n4.p5.r6.wp.xq.zr.Bs.Et.Fu",
"he.kf.l2.n4.og.ph.ri.wj.yk.zl.Bm.Ea",
"i2.kv.l2.n4.oe.pw.qx.wy.y8.Bz.E10.F11",
"cd.hg.kv.n4.oe.wy.y8.B12.E13.F14",
"cd.i2.n4.ph.r15.w16.xq.z17.B18.Et.Fu",
"cd.i2.kv.n4.q19.wy.B12.Ee.F1a",
"cd.i2.kv.n4.q1b.wy.B12.E1c.F1d",
"cd.he.kv.n4.oe.p1e.wy.y8.B1f.E1g.F1h",
"cd.i2.kv.n4.oe.pw.qx.wy.y8.Bz.E1i.F11",
"i2.kv.l2.n4.q19.wy.B12.E1j.F1a",
"i2.kv.l2.n4.q1b.wy.B12.E1k.F1d",
"cd.hg.kv.n4.wy.B12.Eg.F1l",
"he.kv.l2.n4.wy.B1f.E4.F1h",
"hg.kv.l2.n4.oe.pw.wy.y8.B12.E1k.F14",
"hg.kv.l2.n4.oe.pw.w1m.y8.B12.E1j.F1n",
"bc.cd.he.k1o.n4.ph.w1p.x1q.y1r.z1s.E4.F1t",
"cd.i2.k1u.n4.og.p5.qx.w1v.x1w.y1r.z1x.B1y.Ee.F1z",
"c20.hg.kv.n4.oe.p21.w22.y23.z1x.B24.E25.F1n",
"c20.hg.kv.l25.n4.oe.p21.w22.y23.B24.E26.F27",
"c20.kv.n4.oe.p1e.qx.w28.x29.yk.z1x.B24.E2a.F11",
"hg.kv.l2.n4.oe.ph.w2b.y23.z1x.B24.F1n",
"c20.kv.n4.oe.p1e.qx.w28.x29.yk.z1x.B24.E2a.F2c",
"c20.hg.kv.n4.oe.ph.w2d.y23.z1x.B24.E2e.F2f",
"kv.l2.n4.oe.p1e.w28.y23.z1x.B24.E2g.F2h",
"c20.kv.n4.oe.p1e.w28.y23.z1x.B24.E2a.F2h",
"kv.l2i.n4.oe.p1e.qx.w28.x29.yk.z1x.B24.E2a.F11",
"c20.hg.kv.lc.n4.oe.p21.w22.y23.z1x.B24.E2j.F2k",
"hg.kv.l2i.n4.oe.ph.w2d.y23.z1x.B24.E2l.F2f",
"he.k1o.l2.n4.pw.wj.x1q.y1r.F1t",
"cd.i2.k1u.n4.og.p5.ri.w1v.x1w.y1r.z1x.B1y.Ee.F2m",
"cd.i2.kv.n4.oe.pw.qx.w2n.y8.Bz.E1i.F11",
"cd.i2.kv.n4.q19.w2o.B12.Ee.F1a",
"cd.i2.ko.n4.pw.r15.w2p.xq.zr.B18.Et.Fu",
"i2.kv.l2.n4.q1b.w2o.B12.E1k.F1d",
"he.kv.l2.n4.w2q.B1f.E4.F1h",
"cd.hg.kv.n4.oe.w2r.y8.B12.E13.F14",
"i2.kv.l2.n4.q19.w2o.B12.E1j.F1a",
"cd.he.kv.n4.oe.p1e.w2q.y8.B1f.E1g.F1h",
"hg.kv.l2.n4.oe.pw.w2s.y8.B12.E1j.F1n",
"cd.i2.kv.n4.oe.pw.qx.w2q.y8.Bz.E1i.F11",
"i2.kv.l2.n4.oe.pw.qx.w2n.y8.Bz.E10.F11",
"i2.kv.l2.n4.oe.pw.qx.w2q.y8.Bz.E10.F11",
"cd.i2.kv.n4.q1b.w2o.B12.E1c.F1d",
"cd.hg.kv.n4.w2q.B12.Eg.F1l",
"hg.kv.l2.n4.oe.pw.w2t.y8.B12.E1k.F14",
"be.c2u.d2v.i2.k2w.n4.pe.q2x.w2y.x2z.B30.F31",
"be.c32.d2v.i2.k2w.l33.n4.pe.q2x.w2y.x2z.B30.F1z",
"a34.c35.i2.k36.n4.pe.w37.x38.z1x.B39.F3a",
"bg.c3b.i2.k3c.l2.og.r3d.w2y.x3e.z3f.A2a.B3g.F3h",
"be.c3i.hg.kv.n4.oe.p21.v4.w3j.A3k.B3l.Ee.F3m",
"c3n.i2.k3.l2.n4.o4.p3o.rq.w3p.z3q.B3r.E33.F3s",
"a34.bg.c35.i2.k36.l3t.n4.pe.w37.x38.z1x.B39.En.F3u",
"bg.c3v.k3w.n4.oe.pg.q3x.w3y.x3z.yk.B40.E2i.F41",
"c42.i2.k3w.l43.n4.oe.pg.w44.B40.F45",
"c42.i2.k3w.l43.n4.oe.p46.q6.y3.B40.E47.F45",
"be.c48.k3w.n4.oe.pg.q49.w4a.x3z.y3.B40.E4b.F4c",
"c4d.i2.k3w.l33.n4.oe.pg.q6.w4e.x3z.B40.En.F4f",
"c4g.i2.k3.l2.n4.oe.pg.rq.w4h.B4i.F3s",
"c48.k3w.l2.n4.oe.pg.q3x.w4j.x3z.y3.B40.E4k.F4l",
"a4m.b4n.c4o.g4p.he.i2.k4q.l4r.n4.p2v.r4s.w4t.x23.A25.B4u.E2v",
"a4m.b4v.c4w.k4q.l25.n4.pe.w4x.x23.yk.B4y.E2a.F4z",
"a50.bg.c51.k52.l33.n4.qx.w2y.x53.y54.B4u.F1z",
"b2v.c4o.hg.k3w.l33.n4.oe.p2v.r4s.w55.B4u.En.F56",
"a50.b4n.c4o.k52.l43.n4.og.ri.w57.x53.y54.B4u.F58",
"a4m.b4v.c4o.g4p.i2.k4q.l33.n4.pe.w59.x23.Ac.B4u.E4.F5a",
"bt.c4o.i2.k5b.l33.n4.oe.p2v.rq.w4x.B4u.F5c",
"a4m.b4n.c2u.g4p.he.i2.k4q.n4.p5d.r4s.w4t.x23.Ac.B5e",
"a5f.bg.c3b.i2.k3c.l2.og.r3d.w57.z3f.B3g.F3h",
"b4n.c4o.ee.g4p.he.i2.k4q.l4r.n4.p4.r4s.w2y.x5g.A25.B5h.E25",
"bt.c32.d2v.i2.k2w.l3t.n4.p5x.q2x.w2y.x5y.y5z.B30.Eg.F1z",
"a60.be.c35.i2.k36.l61.n4.o4.p62.rq.w63.x64.z65.B39.E33.F66",
"c67.i2.k68.l2.n4.o4.pg.rq.w69.z6a.B3r.E6b.F3s",
"a60.b4v.c4d.i2.k36.n4.o4.p62.rq.w63.x64.z65.B39.E6c.F3a",
"bt.c2u.d2v.i2.k2w.n4.p5x.q2x.w2y.x5y.y5z.B30.Eg.F31",
"c4d.i2.k3w.l33.n4.oe.p5d.q6.w6d.x3z.y23.z6e.B40.E6f.F4f",
"bt.c6g.k3w.n4.oe.p5d.q49.w6h.x3z.y3.z6e.B40.E6i.F4c",
"c4g.i2.k3.l2.n4.oe.p5d.rq.w6j.y23.z6e.B4i.F3s",
"c48.k3w.l2.n4.oe.p5d.q3x.w6k.x3z.y3.z6e.B40.E5n.F4l",
"c42.i2.k3w.l43.n4.oe.p5d.w6l.y23.z6e.B40.E6m.F45",
"c42.i2.k3w.l43.n4.oe.p46.q6.w6n.y3.z6e.B40.E6o.F45",
"a6p.b4v.c4o.g4p.i2.kv.l33.n4.p6q.w59.x6r.y6s.z1x.Ac.B4u.E6t.F5a",
"a6u.b4n.c4o.kv.l43.n4.og.p6v.ri.w57.x6w.y6x.B4u.E6y.F58",
"a6p.b3o.c3i.kv.n4.p6q.w4x.x6r.y6s.B4y.E6z.F4z",
"b2v.c4o.hg.k70.l33.n4.oe.p71.r4s.w72.B4u.E5v.F73",
"a6p.b4n.c4o.g4p.he.i2.k74.l4r.n4.p75.r4s.w4t.x6r.y6s.A25.B4u.E76",
"bt.c4o.i2.k5b.l33.n4.oe.p2v.rq.w4x.B4u.E77.F5c",
"a6p.be.c2u.g4p.he.i2.kv.l61.n4.p78.r4s.w4t.x6r.y6s.Ac.B5e.E79",
"bg.c7c.i2.k7d.l3t.oe.p13.w7e.z1x.B7f.E77.F7g",
"be.c7c.i2.k7h.l43.oe.p5t.w7i.z1x.B7f.E5n.F66",
"be.c7c.i2.k7h.l43.oe.p46.w7i.z1x.B7f.F7j",
"b4n.c7k.hg.k70.l33.oe.p7l.w7m.z7n.B7o.E26.F7p",
"a7q.bt.c32.i2.k7r.l3t.n4.og.p5x.rq.w7s.x7t.y7u.z7v.B30.E7w.F7x",
"a7y.b4n.c4o.g4p.he.i2.k7z.l4r.n4.p75.r4s.w80.x6r.y81.A25.B4u.E76",
"bt.c4o.i2.k5b.l33.n4.oe.p2v.rq.w4x.B4u.E5n.F5c",
"a7q.b4n.c4o.k7r.l43.n4.og.p82.ri.w83.x7h.y7u.z84.B4u.E6y.F58",
"a7q.c2u.i2.k7r.n4.og.p5x.rq.w7s.x7t.y7u.z7v.B30.E7w.F7x",
"a7y.be.c2u.g4p.he.i2.k7z.l61.n4.p78.r4s.w80.x6r.y81.Ac.B5e.E79",
"c85.i2.k86.l2.n4.oe.pg.rq.w87.B88.E77.F3a",
"a7y.b3o.c89.k7z.n4.p6q.w8a.x6r.y81.B4y.E6z.F4z",
"a7y.b4v.c4o.g4p.i2.k7z.l33.n4.p6q.w8a.x6r.y81.z1x.Ac.B8b.E6t.F5a",
"bg.c8c.i2.k68.l4k.n4.pg.w8d.B8e.E8f.F8g",
"c8o.g1q.hg.i2.l2.m4.n4.oe.pw.w8p.y23.B8q.F8r",
"c8o.g1q.hg.i2.l2.m4.n4.ph.w8s.B8q.E8t.F8r",
"c8u.g1q.hg.i2.j4.l2.m4.n4.ph.w8s.B8v.E33.F8r",
"c8w.k8x.oe.pg.w8y.x8z.z6e.B90.E91.F92",
"b4v.c93.hg.k8x.oe.p78.w94.x95.z6e.B96.E97.F98",
"b4v.c93.k8x.oe.p1g.w99.z6e.B9a.E9b.F9c",
"c9d.hg.k8x.oe.p9e.w9f.x95.z6e.B9g.E9h.F9i",
"bh.c9j.k3w.l33.oe.p1j.q9k.w9l.x9m.y9n.B9a.E9o.F9p",
"c9q.k8x.l2.oe.p3o.w9r.x8z.z6e.B9s.E6m.F4f",
"c9t.hg.k8x.lc.oe.p9e.w9u.x8z.z6e.B9v.E9w.F9x",
"c9y.i2.k9z.l2a.oe.pg.rq.wa0.x8z.Ba1.Ea2.Fa3",
"ca4.k3w.p2v.q49.wa5.x8z.z6e.Ba1.Ea6.Fa7",
"ca8.k8x.l2.oe.pe.wa9.x8z.z6e.Baa.Eab.Fac",
"cad.k8x.l2.oe.pe.wae.x8z.Baf.Fag",
"cah.hg.k8x.l2.oe.pe.w94.x8z.z6e.Bai.Eaj.Fak",
"b4v.c9j.k3w.oe.p5t.q9k.wal.x9m.y9n.B9a.E4b.Fam",
"can.hg.k8x.oe.pe.wao.x95.z6e.Ba1.Eap.Faq",
"car.k8x.l2.oe.p3o.was.x8z.z6e.B9s.Eat.F4z",
"cau.i2.kav.n4.paw.rq.wax.Bay.E33.Faz",
"cb0.eg.i2.k3.n4.oe.p4.rb1.wb2.Bb3.Fb4",
"cb0.et.i2.k3.n4.oe.p4.rb1.wb2.Bb3.Fb4",
"cb5.i2.kb6.n4.rq.wb7.Bb8.Fb9",
"cba.i2.kbb.n4.pw.rq.wbc.zbd.Fb9",
"cbe.hg.kbf.n4.wbg.zbh.Bbi.Ebj.Fbk",
"cbl.i2.kbm.l2.n4.pe.wbn.Bbo.Ebp.Fbq",
"bt.cbe.i2.kbr.n4.ph.rq.wbs.Bbt.E3o.Fbu",
"cbe.k1u.n4.pe.qbv.wbg.zbh.Bbi.Ebw.Fa7",
"cbe.i2.kbf.n4.wbx.zbh.Bby.E4.Fbz",
"ba2.cc0.i2.k3.n4.pg.r1r.zc1.Bc2.Fc3",
"ba2.cc0.i2.k3.l1k.n4.pg.rq.wc4.Bc2.E5n.Fc5",
"ba2.cc0.i2.k3.n4.pg.rc6.wc7.zc8.Bc2.Ec9.Fca",
"ccb.d4.e2.he.j4.kcc.n4.og.pe.ri.wcd.xce.zcf.Bcg.Ech",
"cci.d4.e2.i2.kcc.l2.n4.p82.wcj.xce.Bck.Ecl.F3u",
"ccb.i2.k9z.n4.og.rq.wcm.zc8.Bbt.E3o.Fcn",
"ccb.d4.e2.hg.j4.kcc.n4.og.pe.ri.w4x.xce.zcf.Bcg.Ech.Fco",
"bg.ccb.d4.e2.i2.kcc.n4.wcp.xce.Bcq.E2v.Fcr",
"ccb.d4.e2.i2.kcc.n4.p82.wcj.xce.Bcs.Ect.F3u",
"b4v.ccu.i2.k8x.n4.oe.p4n.qcv.w4x.ycw.Bcx.Fcy",
"add.cde.i2.kdf.og.p5.ri.wdg.x5b.y1r.zdh.Bdi.E33.F2m",
"add.cdj.i2.kdf.l2.og.pdk.ri.wdl.x5b.y1q.z1x.Bdm.E33.Fdn",
"add.cdo.i2.kdf.l4k.og.pdp.qx.wdg.x5b.y1q.z1x.Bdi.E33.F1z",
"cdq.he.k5b.l1j.n4.oe.ph.wdr.y23.z1x.B18.E9h.Fds",
"cdt.hg.kdf.n4.oe.p4v.wdu.y23.z1x.B18.Edv.Fdw",
"cdx.i2.kdy.n4.oe.pdz.we0.y23.z1x.B18.Ea2.F2h",
"cdt.hg.kdf.l2.n4.oe.ph.wdu.y23.z1x.B18.En.Fe1",
"cdt.kdf.n4.oe.ph.wdu.y23.z1x.B18.E5v.Fe2",
"cdt.hg.kdf.l2i.n4.oe.ph.wdu.y23.z1x.B18.Ee3.Fe4",
"cdt.hg.kdf.l2.n4.oe.p4v.wdu.y23.z1x.B18.E47.Fe5",
"add.ce6.i2.kdf.og.pdk.ri.wdl.x5b.y1q.z1x.Be7.E8t.Fdn",
"add.cec.i2.k3.n4.og.p1e.ri.wdg.x3.y1q.zed.Bee.F2m",
"add.be.cec.i2.k3.n4.qef.wdg.x3.y1q.Bee.E4.Feg",
"ceh.hg.k3.n4.oe.p4n.wei.y23.Bm.E5n.F1n",
"ceh.hg.kej.lc.n4.oe.ph.wek.y23.Bm.En.Fel",
"hg.k3.lc.n4.oe.p4n.wek.y23.Bm.Fel",
"ceh.hg.k3.l2.n4.oe.p4n.wei.y23.Bm.E5v.Fdw",
"cem.he.k3.lc.n4.pw.wen.Bee.E33.Feo",
"cep.he.kdy.l2a.n4.og.pdk.ri.weq.x9n.yer.zl.Bes.E8t.Fet",
"ceu.i2.n4.og.pev.ri.wew.xex.yk.zey.B18.E4.F2m",
"i2.k1o.l2.n4.pev.wez.xf0.y1r.Bf1.F1z",
"cf2.hg.kv.l2.n4.oe.ph.wf3.y23.z1x.Bf4.En.Fe4",
"cf2.hg.kv.l4k.n4.oe.wf3.y23.z1x.Bf4.Ef5.Ff6",
"c8o.i2.n4.oe.pg.rq.wf7.y23.zf8.Bm.E4k.Ff9",
"cf2.hg.kv.n4.oe.wf3.y23.z1x.Bf4.Efa.Ffb",
"cf2.hg.kv.l2.n4.oe.wf3.y23.z1x.Bf4.Efc.Ffd",
"he.k3.l4k.n4.oe.ph.wfe.y23.z1x.Bf4",
"cf2.he.kff.l2i.n4.oe.qef.wfg.y23.z1x.Bf4.Efh.F1h",
"cf2.hg.kv.n4.oe.ph.wf3.y23.z1x.Bf4.Efi.F14",
"ceu.kfj.n4.oe.p1e.wf3.y23.z1x.Bf4.E47.Ffk",
"he.kfl.lc.n4.oe.pfm.wfn.y23.z1x.Bf4.E5n.Ffo",
"he.kdy.l2a.n4.og.pdk.ri.weq.x9n.yer.zl.B18.E33.Fet",
"he.k3w.l2a.n4.pw.qbv.wfp.x23.y8.Bfq.E33.Fet",
"cfr.i2.kb6.l25.n4.pw.rq.wfs.xq.yk.zft.Bfu.Fu",
"c8o.i2.k3.n4.pw.qx.wez.xfv.y8.Bf1.F1z",
"cfw.i2.k3.n4.pw.q6.wfx.xq.y8.z1x.Bf1.Ffk",
"cfy.he.k3w.l2a.n4.pw.qbv.weq.x23.y8.Bfz.E8t.Fet",
"cg0.he.k3.n4.pw.wg1.xq.z1x.E33",
"c8o.gg2.he.i2.m4.n4.pw.wg3.xfv.yg4.Bg5.E33.Fg6",
"c8o.i2.ko.m4.n4.og.pg7.ri.wg8.x1q.y1r.zg9.Bga.Fgb",
"c8o.g1q.hg.i2.kgc.m4.n4.oe.pdk.wgd.y23.Bge.Ea2.F14",
"c8o.g4p.hg.kgc.l25.m4.n4.oe.pdk.qgf.wgg.xgh.y23.Bge.En.Fgi",
"c8o.i2.ko.m4.n4.og.p5.ri.wg8.x1q.y1r.zg9.Bga.Fgj",
"he.k1u.l2.o4.pw.rgk.se.v4.wgl.y5b.zgm.Bdi",
"add.cgn.i2.kgo.l1k.og.pw.ri.wcf.x23.ygp.zgq.Bgr.Ee.Fgs",
"hg.k36.l2i.n4.oe.p1e.wgt.y5b.Bgu.Egv.Fgw",
"k36.l2.n4.oe.pe.wgx.y5b.Bgu.E5q.Fe2",
"hg.k36.l1k.n4.oe.pgy.wgz.y5b.Bh0.Efh.Fh1",
"ch2.hg.k36.lc.n4.oe.p1e.wgt.y5b.Bgu.Fgw",
"hg.k36.l2.n4.oe.p21.wgz.y5b.Bh0.Ed0.Fdw",
"i2.k36.l2i.n4.oe.p4v.wgt.y5b.Bgu.Eh3.Fdn",
"ch4.i2.k36.n4.oe.p4v.wgt.y5b.Bgu.E25.Fdn",
"ch2.k36.lc.n4.oe.p21.wgx.y5b.Bgu.E5v.Fe2",
"ch5.hg.k36.l1k.n4.oe.p21.wgz.y5b.Bh0.Eh6.Fdw",
"cgn.he.k3w.l1k.o4.pw.se.v4.wh7.x5b.y1q.zh8.Bh9.E61",
"add.cgn.i2.kgo.l1k.o4.ph.wha.x23.ygp.zgq.Bgr.Ee.Fa3",
"cgn.he.k1u.l1k.o4.pw.rgk.se.v4.wgl.y5b.zgm.Bdi",
"add.i2.kgo.la2.og.pw.ri.wcf.x23.ygp.zgq.Bgr.Ee.Fgs",
"add.i2.kgo.l2.o4.ph.wha.x23.ygp.zgq.Bgr.Ee.Fa3",
"he.k3w.la2.o4.pw.se.v4.wh7.x5b.y1q.zh8.Bh9.Ehb",
"ahc.i2.k5b.l2a.ph.r3x.se.t4.v4.wdg.x23.yi.zhd.Bhe.Eg.Fhf",
"cgn.k3w.l1k.o4.pw.q6.s4.whg.xfv.y8.zh8.Bhh.Ehi.Fhj",
"k3w.l2.o4.pw.q6.s4.whg.xfv.y8.zh8.Bhk.E4r.Ffk",
"k3w.la2.o4.pw.q6.s4.whg.xfv.y8.zh8.Bhl.Ehm.Fhj",
"cgn.k3w.l1k.o4.pw.q6.s4.whg.xfv.y8.zh8.Bhk.Ehn.Ffk",
"cho.hg.k3.l1k.n4.oe.whp.y8.z1s.Bhq.E47.Fhr",
"k3.ln.n4.oe.qef.whs.y8.z1s.Bhq.Fht",
"i2.k5b.ln.n4.p4.rq.whu.Bhq.Ea.Fhf",
"chv.i2.lc.n4.pg.rq.whw.z1s.Bhq.E2v.Fa3",
"hg.k3.ln.n4.oe.whp.y8.z1s.Bhq.Fhr",
"i2.ln.n4.pg.rq.wcf.Bhq.E4.Fhf",
"cho.k3.l1k.n4.oe.qef.whs.y8.z1s.Bhq.En.Fht",
"c8o.i2.kbr.phx.why.Bhz.E1i.F4f",
"c8o.i2.kbr.pi0.why.Bhz.Ee.F45",
"ai1.bg.c8o.dt.i2.ki2.ph.qx.wi3.xi4.ygp.Bi5.F1z",
"c8o.i2.kbr.oe.pi0.why.ycw.Bhz.E4.F45",
"c8o.i2.kbr.oe.pi0.qgf.wi6.ycw.Bhz.E4.Fi7",
"bt.c8o.i2.ki8.n4.pi9.ria.wib.zic.Et.Fb9",
"ai1.bg.c8o.dt.i2.ki2.ph.qbv.wi3.xi4.ygp.Bi5.Fa3",
"cid.i2.ki8.ph.rq.wie.zif.Big.Eg.Fb9",
"be.cih.i2.kii.n4.oe.p4v.qij.wik.yil.z7n.Bim.Fin",
"cio.kip.n4.p4.rq.w4x.Biq.E2v.Fir",
"cis.hg.kfv.n4.p4.wit.Biq.E33.Fiu",
"cis.d7l.hg.k1u.n4.ph.w57.xiv.y8.Biq.Fiw",
"be.cih.i2.kii.n4.oe.pe.qij.wix.yil.z7n.Biy.F11",
"be.ciz.kip.n4.p4.rq.wc7.zj0.Biq.Ej1.Fj2",
"be.cih.i2.kii.n4.oe.p4v.qj3.wik.yil.z7n.Bim.Fi7",
"cis.d7l.hg.k1u.n4.ph.w57.xj4.y8.Biq.Fj5",
"be.cih.i2.kii.n4.oe.pe.qj3.wix.yil.z7n.Biy.F11",
"he.kj6.l2.m4.n4.ph.se.tg.w6j.xfv.y8.Bj7.Fj8",
"i2.k9n.l2a.m4.n4.pfm.q49.rj9.se.tg.wb2.xfv.y8.zh8.Bja.Ea6.Ffk",
"i2.k5b.l2.m4.n4.p4n.qx.se.tg.w2y.x23.y8.z6e.Bjb.E4.F1z",
"cjc.he.kj6.m4.n4.pw.se.tg.w6j.xfv.y8.Bj7.En.Fj8",
"cjd.i2.k5b.l4k.m4.n4.p4n.qx.se.tg.w2y.x23.y8.z6e.Bjb.E4.F1z",
"cje.i2.k3.l2a.m4.n4.pfm.q49.r49.se.tg.wjf.xfv.y8.zh8.Bja.En.Fu",
"he.k5b.l2.m4.n4.og.pw.r49.se.tg.wb2.yk.zjg.Bjh.Eji",
"cjj.hg.k3c.l2i.m4.n4.oe.wjk.y9n.z1x.Bjl.F14",
"i2.k3c.l2.m4.n4.oe.ph.rq.wjm.y9n.z1x.Bjn.E4b.Ffk",
"cjo.he.k3c.l2.m4.n4.oe.wjk.y9n.z1x.Bjl.Ee3",
"cjp.hg.k86.l25.m4.n4.oe.wjk.y9n.z1x.Bjl.Ejq.Fe1",
"hg.k3c.l2.m4.n4.oe.wjk.y9n.z1x.Bjl.E9h.Fe1",
"cjj.hg.k3c.l25.m4.n4.oe.wjk.y9n.z1x.Bjl.En.Fe4",
"hg.kdf.l2a.m4.n4.oe.pw.qjr.wjs.x23.B18.E33.Fjt",
"hg.k9z.l2a.m4.n4.oe.wjk.y9n.z1x.Bjl.Ed0.Fe1",
"hg.k3.l2.m4.n4.oe.ph.wjk.y9n.z1x.Bjl.E47.F56",
"cju.hg.k3c.l25.m4.n4.oe.ph.wjk.y9n.z1x.Bjl.E5n.Ff6",
"he.k3c.l2.m4.n4.oe.wjk.y9n.z1x.Bjl.Ea2.Fet",
"hg.k3c.l4k.m4.n4.oe.wjk.y9n.z1x.Bjl.Edv.Fe1",
"add.cjv.i2.k1u.l1j.m4.n4.og.pw.ri.wjw.xjx.yk.z1x.Bjy.E33.F2m",
"add.i2.k1u.l25.m4.n4.pw.qbv.wjw.xjx.yk.z1x.Bjy.E33.Fjz",
"add.i2.k1u.l25.m4.n4.og.pw.ri.wjw.xjx.yk.z1x.Bjy.E33.F2m",
"add.ck0.i2.k1u.l4k.m4.n4.pw.qbv.wjw.xjx.yk.z1x.Bjy.E33.Fjz",
"ck1.hg.kdy.l2.m4.n4.ph.wk2.B18.Ea2.F14",
"i2.k3.l2.m4.n4.pg.rq.w4x.Bk3.Ea.Fk4",
"i2.k3.l2.m4.n4.pg.wk5.Bk6.E4.Fk7",
"ck1.hg.kdy.l25.m4.n4.ph.wk2.B18.En.Fe1",
"ck8.hg.kdy.l4k.m4.n4.pe.Bk9.E47.Fka",
"he.kdy.l2.m4.n4.pw.wkb.B18.Ec",
"i2.k3.l2.m4.n4.pg.rq.w4x.Bk3.Ea.Fkc",
"he.kdy.l2.m4.n4.pw.wkd.B18.Ec",
"hg.k3c.l4k.m4.n4.wjs.y9n.z1x.Bjl.Edv.Fe1",
"i2.kj6.l2.m4.n4.p2a.rq.wke.B18.E4.Fkf",
"cjo.he.k3c.l2.m4.n4.wjs.y9n.z1x.Bjl.Ee3",
"he.k3c.l2.m4.n4.wjs.y9n.z1x.Bjl.Ea2.Fet",
"cjj.hg.k3c.l2i.m4.n4.wjs.y9n.z1x.Bjl.F14",
"hg.k3.l2.m4.n4.ph.wjs.y9n.z1x.Bjl.E47.F56",
"cjp.hg.k86.lc.m4.n4.wjk.y9n.z1x.Bjl.Ejq.Fe1",
"ckg.d33.i2.k86.m4.n4.pw.qjr.t4.wkh.xj6.yk.Bki.E33.Fu",
"d33.i2.k86.l2.m4.n4.og.pev.ri.t4.wkh.xj6.yk.Bki.E33.F2m",
"d33.i2.k86.lc.m4.n4.pw.t4.wkj.xj6.yk.Bki.Eji.Fkk",
"i2.k5b.l2.m4.n4.oe.p4.rq.wkl.zkm.Bkn.E5v.Fa3",
"cko.he.k5b.l1k.m4.n4.ph.wkp.xfv.y8.E6b.Fkq",
"he.k5b.l2.m4.n4.ph.wkp.xfv.y8.E3t.Fkq",
"cko.he.k5b.l1k.m4.n4.ph.wkr.xfv.y8.E8t.Fkq",
"he.k5b.l2.m4.n4.ph.wkr.xfv.y8.E33.Fkq",
"add.c8o.gk.he.i2.j4.k3.n4.pw.rq.wez.x3.Bky.Fkz",
"cl0.hg.kl1.l2.n4.oe.wl2.y23.z1x.B9.Ed0.Fl3",
"cl4.he.k5b.n4.oe.ph.wl5.y23.z1x.Bl6.E5n",
"cl7.hg.kl1.l25.n4.oe.wl2.y23.z1x.B9.En.F56",
"cl8.hg.kl1.n4.oe.wl2.y23.z1x.B9.Efh.F9i",
"bg.cl9.kl1.n4.oe.wla.y23.z1x.B9.Ea2.Fe2",
"cl0.hg.kl1.n4.oe.wl2.y23.z1x.B9.Elb.F14",
"he.k5b.l25.n4.oe.ph.wlc.y23.z1x.B9",
"cl0.hg.kl1.l4k.n4.oe.wld.y23.z1x.B9.Ed0.Fle",
"cl0.he.n4.oe.wld.y23.z1x.Blf.Ejq.F1h",
"cl0.hg.kl1.n4.oe.pe.wld.y23.z1x.B9.Elg.Flh",
"add.cli.gk.i2.j4.k3.n4.pw.qjr.wlj.x3.y1q.Bky.Flk",
"add.cll.gk.i2.j4.k3.n4.pw.qjr.wlm.x3.y1q.Bky.Fu",
"cln.he.kdf.la2.n4.og.ph.rlo.wlp.yk.zlq.Bm.E33",
"he.k5b.l4k.n4.pw.s4.w69.xfv.y8.Blr",
"c8o.k5b.n4.ph.wls.Blt.Elu.Ffk",
"clv.he.kj6.n4.pe.wlw.Blx.Ea2.Fly",
"clz.he.k5b.la2.n4.pw.s4.w6j.xfv.y8.Blr.En",
"cm0.hg.k5b.l2.m4.n4.p1e.wm1.Bm2.En.F1n",
"add.cm3.i2.k3w.la2.n4.pw.qef.wdg.x23.y1q.z1x.Bm4.E33.Fa3",
"add.cm3.i2.k3w.l2.n4.pw.qef.wdg.x23.y1q.z1x.Bm4.E33.Fm5",
"add.cm3.i2.k3.n4.og.pw.ri.wdg.x3.y1r.z1x.Bm4.E33.F2m",
"cm6.hg.k68.l4k.n4.oe.p21.wm7.y23.z1x.B9.Efa.Fe4",
"cm6.hg.k68.n4.oe.wm8.y23.z1x.B9.E47.Ffb",
"cm9.k68.l2.n4.oe.p21.wma.y23.z1x.B9.F2h",
"cm6.hg.k68.l2.n4.oe.p21.wm8.y23.z1x.B9.Emb.Fmc",
"cm6.hg.k68.l2i.n4.oe.wm8.y23.z1x.B9.Emd.F1n",
"cm6.k68.n4.oe.p21.wm7.y23.z1x.B9.Edv.F2h",
"cme.he.k9n.l4k.p4n.q49.rmf.wmg.z1x.Bm.Eg.Fj8",
"cme.he.k9n.l4k.p4n.q49.rmf.wmh.z1x.Bm.Eg.Fj8",
"cme.he.k9n.l4k.p4n.q49.rmf.wmi.z1x.Bm.Eg.Fj8",
"cmj.i2.k3.l25.m4.n4.oe.p21.qmk.rml.se.v4.wmm.xmn.Bmo.Fmp",
"cmq.i2.kex.ln.m4.qmr.rq.wms.xmn.Bmt.Fmu",
"amv.cmw.i2.kfl.l4k.mg.oe.pfm.rq.s4.wcf.xj6.Bmx.Fmy",
"amz.cn0.e4v.i2.kdy.l4k.m4.og.pn1.rq.v4.w4x.xil.yn2.zn3.Bn4.Fn5",
"kn8.l2.n4.qef.wn9.x3.yk.Bna.E33.Fu",
"dg.i2.k3.l25.n4.og.pw.ri.wnb.xex.znc.Bm.F2m",
"hg.kn8.l2.n4.wn9.x3.yj6.Bnd.E33.Fne",
"c8o.hg.k3.l2i.n4.oe.ph.wnf.y23.z6e.Bm.Ee3.F1l",
"hg.k3.l4k.n4.oe.ph.wng.y23.z6e.Bm.Ejq.F1l",
"c8o.he.k68.n4.oe.pnh.wnf.y23.z6e.Bm.Ea2.Fds",
"c8o.hg.k68.l25.n4.oe.wnf.y23.z6e.Bm.Eni.F14",
"kdy.l2.n4.oe.pe.wng.y23.z6e.Bm.E5v.Fb",
"he.k68.l2.n4.oe.ph.wng.y23.z6e.Bm.Fds",
"hg.k68.l2.n4.oe.wng.y23.z6e.Bm.Egv.Fgw",
"hg.k68.l2.n4.oe.wng.y23.z6e.Bm.E5n.F14",
"c8o.kdy.n4.oe.pe.wnj.y23.z6e.Bm.E9h.Fb",
"c8o.dg.i2.k3.n4.og.pw.ri.wnb.xex.znc.Bm.F2m",
"c8o.kn8.n4.qef.wn9.x3.yk.Bna.E33.Fu",
"bg.c8o.hg.kn8.n4.wn9.x3.yj6.Bnd.E33.Fne",
"c8o.hg.kdy.n4.pw.wnk.B9.E33.F14",
"hg.kdy.l2.n4.pw.wnk.B9.E8t.F14",
"anl.i2.k9z.l25.n4.og.pw.ri.wdg.xj6.ynm.z1x.Bkn.F2m",
"anl.cnn.i2.k9z.n4.og.pw.ri.wdg.xj6.ynm.z1x.Bkn.F2m",
"i2.k9z.l25.n4.pw.wdg.xj6.y1r.z1x.Bkn.Fu",
"cnn.i2.k9z.n4.pw.wdg.xj6.y1r.z1x.Bkn.Fu",
"i2.k9z.l25.n4.og.pw.ri.wdg.xj6.y1r.z1x.Bkn.F2m",
"cnn.i2.k9z.n4.og.pw.ri.wdg.xj6.y1r.z1x.Bkn.F2m",
"cno.hg.l25.n4.oe.we0.y23.B18.En.F1l",
"hg.l25.n4.oe.ph.we0.y23.B18.Fe1",
"cnp.hg.knq.l4k.n4.oe.wnr.y23.Ea2.Fns",
"hg.l2.n4.oe.we0.y23.B18.F3m",
"cno.hg.l25.n4.oe.ph.we0.y23.B18.Efh.Fe1",
"cno.hg.n4.oe.we0.y23.B18.Fnt",
"hg.l25.n4.oe.we0.y23.B18.E5n.F1l",
"cnp.hg.knq.l4k.n4.wmh.E4.Fns",
"anl.i2.k9z.l25.n4.og.pw.ri.wdg.xj6.y8.z1x.Bkn.F2m",
"anl.cnn.i2.k9z.n4.og.pw.ri.wdg.xj6.y8.z1x.Bkn.F2m",
"cnu.g1r.he.i2.k3.l1j.m4.ph.wnv.Bnw.E33.Fnx",
"cnu.gcw.hg.i2.k3.m4.p4.wny.Bnw.E33.Fnz",
"co0.g1r.hg.i2.kdy.m4.oe.pw.wo1.y23.Bo2.Fe1",
"ao3.co4.d4.e4v.i2.k36.m4.pw.rq.wo5.x9n.y54.Bo6.E33.Fo7",
"co8.i2.k53.m4.o4.p1e.qjr.wn9.x5b.y1r.Bo9.E33.Foa",
"cob.gil.hg.i2.kdy.l25.m4.n4.oe.woc.y23.Bod.Ea2.F1n",
"gcw.hg.i2.kdy.l2.m4.n4.oe.ph.woe.y23.Bof.Fog",
"cob.g4p.he.i2.kdy.m4.n4.oe.ph.woe.y23.Bod.En.Fnx",
"coh.g4p.he.i2.k3.l1k.m4.ph.woi.x23.y8.Boj.E4r.F1t",
"g4p.he.i2.k3.l1k.m4.ph.woi.x23.y8.Boj.E4r.F1t",
"gil.hg.k53.l4k.n4.pw.q6.wok.xgc.y8.Bdi.Eol.Fom",
"con.gil.hg.k53.la2.n4.pw.q6.wok.xgc.y8.Bdi.E3t.Fom",
"gil.hg.k53.l4k.n4.pw.q6.woo.xgc.y4p.Bdi.Elu.Fom",
"con.gil.hg.k53.la2.n4.pw.q6.woo.xgc.y4p.Bdi.E33.Fom",
"i2.k68.l25.m4.n4.og.pw.ri.wop.x5b.y1r.zoq.Bor.E33.F2m",
"gil.hg.kos.l25.m4.n4.oe.pw.wot.y23.z1s.Bou.E4k.F14",
"cov.gil.hg.kos.l4k.m4.n4.oe.wow.y23.z1s.Box.Ea2.F1n",
"gil.kos.l25.m4.n4.oe.woy.y23.z1s.Box.E2i.Fe2",
"gil.he.kos.l1k.m4.n4.oe.pw.woz.y23.z1s.Bp0.E5v.Fp1",
"cov.gil.hg.kos.la2.m4.n4.oe.ph.wp2.y23.z1s.Box.En.F56",
"ap3.d4.i2.k5b.l25.m4.n4.og.pw.ri.wop.x5b.y1r.zoq.Bor.E33.F2m",
"cp4.i2.k5b.la2.n4.pw.rq.wo5.x3.y1q.z1x.Bp5.E33.F3s",
"cp6.i2.k68.l2.m4.n4.og.pw.ri.wop.x5b.y1r.zoq.Bor.E33.F2m",
"i2.k5b.l2.m4.n4.pw.rq.wo5.x3.y1q.z1x.Bp5.E33.F3s",
"cp7.hg.k5b.l2.n4.o4.p4n.wp8.z6e.Bp9.Fe1",
"hg.k5b.l4k.m4.n4.o4.p4n.wpa.z6e.Bpb.En.Fe1",
"cpc.i2.k5b.l2.m4.n4.o4.p1k.rq.wpd.zo5.Bh0.Ea2.Fpe",
"hg.k5b.lc.m4.n4.o4.p4n.wpf.z6e.Bpb.Flh",
"cpg.hg.kj6.l2.m4.n4.ph.tg.w6j.xfv.y8.Bph.Epi.Fog",
"i2.kj6.l2.m4.n4.p1e.q6.w1v.xnq.y8.z1s.Bpj.Fpk",
"hg.kj6.lpl.m4.n4.ph.tg.w6j.xfv.y8.Bpm.Ehb.Fpn",
"hg.k3.l2.m4.n4.p1e.q6.w1v.y8.z1s.Bpj.Fpo",
"ap3.cpp.i2.kpq.la2.n4.og.pgy.ri.w57.xpr.y1r.zps.Bpt.F2m",
"ap3.i2.kpq.l25.n4.og.pgy.ri.w57.xpr.y1r.zps.Bpt.F2m",
"cpu.g4p.he.i2.m4.n4.pw.qef.wpv.xfv.y8.Bpw.E33.F1t",
"c8o.i2.m4.n4.o4.p4v.rq.wcf.zpx.Bpy.Ea2.Fpz",
"c8o.i2.ko.m4.n4.pdk.rbv.wq0.xfv.yg4.zq1.Bq2.Fq3",
"cq4.i2.kdy.m4.n4.p1e.qx.rq.wez.x3.y8.z1s.Bq5.Fq6",
"cq7.gk.he.i2.k5b.m4.n4.pw.q6.wq8.xfv.yg4.Bq9.E33.Fqa",
"c8o.i2.kdy.m4.n4.p1e.qbv.rq.w4x.xfv.y8.z1s.Bqb.Fqc",
"add.c8o.i2.kcc.m4.n4.og.pgy.ri.wqd.x3.y1q.zqe.Bqf.Fqg",
"c8o.i2.m4.n4.oe.p4v.rqh.wb2.y23.z4x.Bpy.Fpz",
"cqi.i2.kdy.m4.n4.oe.pdz.qqj.wqk.xql.y23.Bqm.E4.Fqn",
"c8o.i2.m4.n4.oe.qjr.wqo.y23.Bqp.E4k.Fqq",
"cqr.g1q.he.i2.m4.n4.oe.wqs.y23.Bqt.En.Fnx",
"cqu.g1q.hg.i2.m4.n4.oe.pdz.wqv.y23.Bqw.Ea2.Fmc",
"add.cqx.i2.kcc.m4.n4.og.pgy.ri.wqd.x3.y1q.zqe.Bqf.Fqg",
"c8o.i2.m4.n4.o4.p4v.rqh.wqy.zqz.Bpy.Ee.Fpz",
"cr0.g1q.hg.i2.m4.n4.ph.wr1.Br2.E33.Fog",
"cr3.i2.l25.m4.n4.o4.pe.rq.wr4.zr5.Br6.Er7.Fjz",
"cr8.g1q.hg.i2.n4.oe.pw.rq.wr4.y9n.Br9.Fra",
"crb.g1q.hg.i2.krc.m4.n4.oe.ph.wrd.y23.z1x.Bge.Fe1",
"c8o.i2.k3.m4.n4.oe.pg.rrh.wri.zrj.Brk.Frl",
"c8o.i2.k5b.m4.n4.p4.qrm.wrn.Bro.E33.Frp",
"c8o.i2.k3.l25.m4.n4.oe.pg.rq.wrq.Brr.Frs",
"c8o.i2.l2.m4.n4.oe.pw.rq.wrt.y23.Bru.Frv",
"g1q.hg.i2.l2a.m4.n4.p1e.wrw.xfv.y8.Brx.Ery.Fom",
"d33.ee.i2.krz.lc.m4.n4.og.pw.ri.wdg.xs0.y1q.zs1.Bs2.Fs3",
"cs4.d33.ee.i2.krz.m4.n4.og.pw.ri.wdg.xs0.y1q.zs1.Bs2.Fs3",
"g1q.hg.i2.l4k.m4.n4.oe.pdk.ws5.y23.z1x.Bs6.Fmc",
"cs7.g4p.he.i2.m4.n4.oe.p1e.ws8.y23.z1x.Bs6.En.Fs9",
"c8o.gsa.hg.i2.k3.m4.n4.oe.p2a.rq.w4x.Bsb.Fsc",
"asd.cse.g1q.hg.i2.j4.k8x.m4.n4.p1e.qjr.wsf.x3.yi.Bsg.Fne",
"asd.csh.g1q.hg.i2.j4.k8x.m4.n4.pw.qjr.wsi.x3.yi.Bsg.Fsj",
"asd.csk.g1q.hg.i2.j4.k8x.m4.n4.pw.qjr.wsf.x3.yi.Bsg.Fsl",
"asm.csn.i2.kv.l4k.m4.n4.og.pw.ri.wso.x1q.yg2.zsp.Bsq.F2m",
"asm.i2.kv.l4k.m4.n4.og.pw.ri.wso.x1q.yg2.zsp.Bsq.F2m",
"c8o.he.ksr.m4.n4.pdz.wss.xfv.y8.z1s.Bst.E33.Fnx",
"he.k95.l2a.m4.n4.ph.Bsu.Fsv",
"k5b.l1k.m4.n4.pw.y8.Bsw.Fpk",
"csx.he.k5b.l2.m4.n4.pw.y8.Bsy.Fpk",
"he.ksr.l1j.m4.n4.pdz.wss.xfv.y8.z1s.Bgu.E33.Fnx",
"asz.ct0.i2.k7z.lh3.m4.n4.og.p5.ri.wt1.x1r.y1q.z1s.Bt2.Ft3",
"ct4.he.k9z.m4.n4.og.pw.ri.wt5.xt6.y4p.zt7.Bt8.E6b.Feo",
"ct9.he.kta.l25.m4.n4.pw.wtb.xtc.yj6.Btd.Er7.Feo",
"c8o.hg.k9z.m4.n4.oe.pw.wte.Btf.E5d.Ffb",
"ctg.g1q.hg.k70.m4.n4.oe.ph.wth.y9n.z1x.Bti.En.Fom",
"g1q.he.krc.l2i.m4.n4.oe.pw.wtj.y9n.z1x.Btk.E4k.Fds",
"g1q.he.k3.l2i.m4.n4.oe.pgy.wtl.y9n.z1x.Bti.Eg.Fp1",
"ctm.g1q.hg.k70.l2.m4.n4.oe.pw.wtn.y9n.z1x.Bti.E25.F56",
"g1q.kto.l2i.m4.n4.oe.pw.wtp.y9n.z1x.Bti.Ftq",
"g1q.hg.k70.l2i.m4.n4.oe.ph.wth.y9n.z1x.Bti.E2v.Fom",
"c8o.hg.k9z.m4.n4.oe.ph.wte.x1u.Btf.E9e.Fh1",
"ctm.g1q.hg.k70.m4.n4.oe.pe.wtn.y9n.z1x.Btr.E2i.Fmc",
"cts.g1q.hg.k70.l2.m4.n4.oe.ph.wtt.y9n.z1x.Bti.Ea2.Ftu",
"ctv.g1q.hg.k70.l2.m4.n4.oe.pw.wtn.y9n.z1x.Bti.E2a.F56",
"g1q.hg.krc.l2i.m4.n4.oe.pw.wtw.x29.y9n.z1x.Btx.E4.Fty",
"g1q.hg.k70.l2i.m4.n4.oe.pw.wtt.y9n.z1x.Bti.E2i.F56",
"ctz.g1q.he.krc.l2i.m4.n4.oe.pw.wtj.xu0.y9n.z1x.Btk.E2i.Fds",
"cu1.i2.m4.n4.oe.p1e.wu2.y9n.zu3.Bu4.Ec.Fa3",
"cu5.g1q.hg.k70.l2a.m4.n4.oe.pw.wtt.y9n.z1x.Bu6.E13.Fom",
"cu7.g1q.hg.k70.l25.m4.n4.oe.pw.wu8.y9n.z1x.Bti.E3k.Flh",
"c8o.he.k9z.m4.n4.og.pev.r3d.wt5.xt6.y4p.zt7.Bu9.E43.Feo",
"asz.i2.k7z.lc.m4.n4.og.p5.ri.wt1.x1r.y1q.z1s.Bt2.Ft3",
"asz.ct0.i2.k7z.l2i.m4.n4.pw.qjr.wua.x1r.y1q.Bt2.Fbu",
"he.kta.l25.m4.n4.pw.wtb.xtc.yj6.Btd.Feo",
"he.k9z.l25.m4.n4.og.pev.r3d.wt5.xt6.y4p.zt7.B24.E3t.Feo",
"he.k9z.l4k.m4.n4.og.pw.ri.wt5.xt6.y4p.zt7.B24.E3t.Fj8",
"ct4.he.k9z.l1k.m4.n4.og.pev.r3d.wt5.xt6.y4p.zt7.Bub.E6b.Feo",
"hg.kdy.l2a.m4.n4.p1e.wuc.x23.y8.z1x.Bud.E6b.Fue",
"csn.hg.kdy.l25.m4.n4.p1e.wuc.x23.y8.z1x.Bud.E3t.Fue",
"hg.krc.l2a.m4.n4.p1e.wuf.x23.y8.z1x.Bug.E6b.Fue",
"cuh.he.l2a.m4.n4.pw.wh7.y8.z1s.Bui.E4.Fuj",
"he.l2a.m4.n4.pw.wh7.y8.z1s.Bui.E4.Fuj",
"csn.hg.krc.l25.m4.n4.p1e.wuf.x23.y8.z1x.Bug.E3t.Fue",
"hg.l25.m4.n4.oe.pw.qx.wuk.xt6.y1r.Bul.Fum",
"ctg.hg.l25.m4.n4.oe.pw.qx.wuk.xt6.y1r.Bul.Fum",
"c8o.i2.k3.m4.n4.oe.pe.run.wuo.zup.Buq.E4k.Fa3",
"add.c8o.i2.k36.n4.pw.wuw.x23.y1r.z1x.Bux.Fb",
"c8o.hg.kos.n4.oe.pe.wdu.y23.Buy.Ee3.Fuz",
"c8o.kos.n4.oe.pe.we0.y23.Buy.E5v.Fv0",
"c8o.hg.kos.l2.n4.oe.pe.we0.y23.Buy.Efh.Fv1",
"c8o.hg.kos.l2.n4.oe.pe.wv2.xv3.y23.Buy.E1j.F11",
"c8o.hg.kos.n4.oe.pe.we0.y23.Buy.Ea2.Fv4",
"c8o.hg.kos.n4.oe.pe.wv2.xv3.y23.Buy.E4.Fv5",
"add.c8o.i2.k36.n4.og.pw.ri.wdg.x23.zv6.Bm.F2m",
"add.c8o.i2.k36.n4.og.ph.ri.wdg.x23.zv6.Bm.Fu",
"c8o.h4.ko.n4.og.p4v.ri.wva.Bvb.E4v.Fvc",
"avd.c8o.i2.kve.n4.oe.p21.wvf.z1x.Bvg.Fvh",
"avd.c8o.i2.kve.n4.oe.p4n.wvf.z1x.Bvg.F9p",
"ba.cvl.hg.kj6.l2.n4.p3o.wvm.Bvn.E75.Fmc",
"ba.c8o.i2.k3.n4.p4.rq.wvm.zvo.Bvp.E1c.Fvq",
"ba.cvl.he.kj6.l2i.n4.p3o.wvm.Bhk.Evr.Fvs",
"ba.cvt.dg.i2.kdy.la2.n4.og.pw.ri.wvu.xj6.y8.zvv.Bvw.E4v.F2m",
"ba.c8o.he.k9n.l2i.n4.p2v.wvm.Bvx.Ee.Fvs",
"cvy.he.k5b.n4.ph.wvz.Bw0.E33.Fj8",
"b2v.cw1.he.kil.l2.n4.og.pe.rlo.se.tg.ww2.zw3.Bw4.Ew5.Fkq",
"add.ba2.c8o.i2.k3.n4.pw.r49.wcf.xfv.y1q.z1x.Bw6.E46.Fbu",
"ba2.cw7.he.kcw.l1j.n4.ph.se.ww2.Bw8.E3t.Fkq",
"ba2.cw9.he.kil.l1j.n4.og.pe.rlo.se.tg.ww2.zw3.Bwa.Ea2.Fkq",
"ba2.c8o.i2.k9n.n4.ph.qjr.wwb.xnq.y8.Bwc.Ea6.F1z",
"ba2.cw7.he.kcw.n4.ph.se.ww2.Bwd.Eol.Fkq",
"ba2.cwe.he.k3.ph.wua.xq.yg4.z1s.Bwf.E1k.Fwg",
"ba2.c8o.i2.k3.n4.pw.wwh.xwi.y8.z1x.Bwj.E6b.Ffk",
"b2v.cwk.he.kcw.la2.n4.p1e.se.wwl.B1f.Ewm.Fkq",
"ba2.c8o.i2.k9n.n4.ph.wwb.xnq.y8.Bwn.E1j.Fcr",
"ba2.c8o.i2.k3.n4.ph.r6.wcf.xwi.y8.z1x.Bw6.E46.Fbu",
"bc.cw9.he.kf0.l25.n4.og.p4v.rlo.se.tg.ww2.zwo.Bwp.Ea2.Fkq",
"add.bn.cwq.i2.k3w.n4.og.p5.ri.sg.wwr.x23.ygk.z6e.Bws.Ea.F2m",
"bc.cwt.he.kos.la2.n4.p1e.q6.se.wwu.x23.y1q.z1x.Bwv.Er7",
"add.b4k.cwq.i2.k3w.n4.og.p5.ri.sg.wwr.x23.ygk.z6e.Bww.E4.F2m",
"ba2.cwx.g1q.hg.k5b.l1k.n4.oe.p21.q49.wwy.xwz.y9n.z1x.Bx0.E26.Fh1",
"ba2.cx1.g1q.hg.k5b.lc.n4.oe.p4v.wwy.y9n.z1x.Bx2.E5n.Fmc",
"ba2.cx3.g1q.hg.k5b.n4.oe.pe.wwy.y9n.z1x.Bx4.E5v.F56",
"ba2.cx3.g1q.hg.k5b.l25.n4.oe.pe.wwy.y9n.z1x.Bx5.E5q.F14",
"b2.cx6.he.kj6.lc.n4.oe.ph.q6.wx7.xx8.z1x.Bx0",
"ba2.cx9.he.k5b.n4.oe.ph.q6.wwy.xxa.y9n.z1x.Bxb.En.Feo",
"ba2.cx3.hg.k5b.l2a.n4.oe.p4v.q6.wxc.xx8.y9n.z1x.Bx0.Egv.Fxd",
"add.bc.cxe.i2.k3w.l2.n4.og.p5.ri.se.wxf.x23.ygk.z6e.Bxg.Exh.Fxi",
"add.bc.cwq.i2.k3w.l2i.n4.og.p5.ri.se.wxj.x23.ygk.z6e.Bxg.E8t.Fxi",
"bc.cxk.he.kos.l4k.n4.p1e.q6.se.wwu.x23.y1q.z1x.Bwv.Fet",
"cxp.i2.k9z.pg.rq.Bxq.Fxr",
"cxp.i2.k9z.pg.rq.wqy.zc1.Bxq.Exs.Fxt",
"c8o.d4v.i2.kbm.p1e.rq.wua.x1w.y8.Bxu.Fxv",
"c8o.d4v.i2.k3.p4.rq.wxw.y8.Bxu.Eg.Fxx",
"cxy.k6w.n4.p4.wxz.z6e.Bm.Ey0.Fy1",
"bg.cy2.i2.k6w.n4.oe.p2a.wy3.y8.z6e.Bee.E13.Ftq",
"bg.cy4.k6w.n4.p2i.wy5.z6e.Bee.E5d.F4f",
"cy6.et.k5b.n4.oe.p4v.wy7.z6e.By8.Ey9.F9p",
"bg.cya.i2.k6w.la2.n4.pg.wyb.z6e.Byc.E4.Fyd",
"cy4.k6w.n4.oe.pe.qye.wyf.y8.z6e.Bee.E5d.F11",
"bg.cyg.i2.k3.n4.pg.wyh.Bee.Eg.Fyi",
"cyj.et.k5b.l2.n4.oe.p4v.wyk.y8.z6e.B18.E1j.Fyl",
"bg.cym.i2.k6w.n4.p1k.wyn.z6e.Byo.E1g.Fyp",
"bg.cyq.i2.k6w.n4.p2a.wy5.z6e.Bee.Eyr.Ftq",
"cys.k6w.n4.oe.pe.qye.wy5.y8.z6e.Bee.E5d.Fyt",
"b4v.cyu.he.ksr.l2.n4.pe.se.wyv.x3e.y6s.z6e.A25.Byw.Eyx",
"cyy.ksr.l2.n4.se.ww2.x3e.y6s.z6e.A25.Byz.Ehn.Fz0",
"be.cz1.i2.kdf.n4.pe.se.wc7.x2z.yk.z6e.A4k.Bz2.E4.Fz3",
"cyy.hg.ksr.l2.n4.se.ww2.x3e.y6s.z6e.A25.Bz4.Ehn.Fog",
"be.cz5.hg.kdf.n4.ph.qmr.se.w2y.x2z.yk.z6e.A4k.Bz6.E4.Fz7",
"b4v.cyu.he.ksr.lz8.n4.pe.se.wz9.x3e.y6s.z1x.A25.Bza.Ezb.Fj8",
"be.czc.ksr.lc.n4.p4v.se.wzd.x3e.y6s.z6e.A25.Bze.Ewm.Fzf",
"czg.k5b.l1k.n4.oe.p3o.q49.wzh.z6e.Bzi.Ezj.Fa7",
"czk.i2.k6w.n4.oe.p2v.q4p.wzl.y3.zzm.Bzn.Ezo.Fzp",
"b2v.czq.i2.k6w.l1k.n4.oe.p5x.q4p.wzl.y3.zzm.Bzr.E1j.Fzs",
"czt.k6w.la2.n4.oe.p82.wzl.y3.zzm.Bzu.E25.Fzv",
"bn.czw.k6w.l2.n4.oe.pe.wzx.y3.zzm.Bzy.E5v.F4c",
"czz.k100.lc.n4.oe.p1k.qef.w101.x64.z6e.B102.F103",
"c104.k6w.la2.n4.oe.pe.w105.y3.zzm.Bzy.E106.F107",
"czk.i2.k6w.l25.n4.oe.pg.q4p.wzl.x108.y3.zzm.B109.E4.F10a",
"czg.k5b.l1k.n4.o4.pe.q49.w10b.z6e.Bzi.Exh.Fa7",
"bg.c10c.hg.k6w.l10d.n4.oe.pe.q6x.wzl.x10e.yk.zzm.B10f.En.F10g",
"c10h.k5b.l1k.n4.o4.pe.q49.w10b.z6e.Bzi.Exh.Fa7",
"be.c10i.i2.k6w.l1k.n4.oe.p4v.q6x.wzl.x10e.yk.zzm.B10j.En.F10k",
"c10h.k5b.l1k.n4.oe.p3o.q49.wzh.z6e.Bzi.Ezj.Fa7",
"c10l.k6w.l2.n4.oe.pe.q4p.w101.y3.zzm.B10m.E2i.F10n",
"be.c10o.k6w.l1k.n4.oe.pg.w10p.y3.zzm.B10q.Eh3.F5a",
"c10r.k6w.l1k.n4.oe.p5t.w10s.y3.zzm.Blr.Ec.F45",
"c10t.k100.n4.oe.p1k.qef.w101.x64.z6e.B10u.E2e.F103",
"c10v.k6w.lc.n4.oe.p5d.w10w.y3.zzm.B10x.E46.F5a",
"c10y.kcw.l25.n4.oe.pe.q10z.w101.y3.zzm.B110.F111",
"c112.hg.k6w.l2.n4.oe.pe.w113.y3.zzm.B114.E115.F116",
"be.c117.he.ksr.l2a.n4.se.wyv.x3e.y6s.z6e.A25.B118.E119.Fkq",
"be.c11a.he.ksr.l2a.n4.pe.se.w11b.x3e.y6s.z6e.A25.B11c.E11d.Fvs",
"c11e.k3w.l2.n4.ph.w10w.yj6.A25.B11f.E33.F11g",
"be.cz5.i2.kdf.n4.pe.se.wc7.x2z.yk.z6e.A4k.B11h.E4.Fz3",
"cyy.he.ksr.l2.n4.ph.se.w11i.x3e.y6s.z6e.A25.B11j.E11k",
"be.c11l.hg.kdf.n4.ph.qmr.se.w11m.x2z.yk.z6e.A4k.B11n.E4.F11o",
"c8o.i2.kj6.n4.p4b.rq.wqs.B11p.F11q",
"c11r.et.i2.kj6.n4.oe.p4b.q4p.rq.w11s.B11t.F11u",
"c10h.et.k5b.l1k.n4.oe.p4v.w11v.z6e.B18.En.Fyl",
"c11r.et.i2.kpq.n4.oe.p11w.q10z.rq.w11x.B11t.F11y",
"c11z.i2.n4.p9e.rq.w120.B18.Fb9",
"c11z.i2.n4.p9e.rq.w121.B18.Fb9",
"c122.i2.n4.p9e.rq.w120.B18.Fb9",
"c11z.i2.n4.p9e.rq.wo5.B18.Fb9",
"c123.i2.n4.p9e.rq.w120.B18.Fb9",
"c124.i2.n4.p9e.rq.w120.B18.Fb9",
"c125.i2.n4.p9e.rq.w120.B18.Fb9",
"c126.i2.n4.p127.rq.w128.B129.E3o.Fb9",
"c12a.i2.kj6.n4.oe.p9b.q4p.w12b.Bee.E1k.F12c",
"c12a.i2.kj6.n4.p9b.q4p.w12d.B12e.E1k.F12c",
"be.c12f.i2.n4.p5x.rq.wr4.z120.B12g.E1k.Fb9",
"c12z.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"a133.b5.c134.d4k.i2.k135.l33.og.p3o.ri.w136.xdy.yk.z137.A2a.B138.Ee.F139",
"bt.c134.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Ee.F13c",
"a13d.d4k.he.k13e.l3t.og.p4.ri.w136.xx8.yk.z137.A2a.B13f.Ee",
"bt.c134.d4k.i2.k135.p3o.w13a.xsr.A2a.B13g.Ee.Fcr",
"c134.k1u.l33.oe.w13h.x13i.A2a.B13j.F4f",
"bg.c134.hg.k1u.oe.pe.w13k.x13i.A2a.B13j.En.F13l",
"c134.k1u.oe.pe.w13m.x13i.y6s.A2a.B13j.E47.F13n",
"b1e.c13o.h4v.k53.l33.py9.w13p.B13q.F13r",
"c13s.i2.k3.lkx.pe.rq.w13t.z120.B13u.E3t.F13v",
"be.c13w.d71.hg.k6w.l2.pg.w13x.B13y.En.F13z",
"a140.d4k.he.k13e.l3t.og.p4.ri.w141.x142.yk.z137.A2a.B13f.Eg",
"c134.k1u.l33.oe.w143.x144.A2a.B13j.F4f",
"bg.c134.hg.k1u.oe.pe.w145.x144.A2a.B13j.En.F13l",
"c134.k1u.oe.pe.w146.x144.y6s.A2a.B13j.E47.F13n",
"bt.c134.d4k.i2.k3w.p3o.w147.x148.A2a.B13b.Eg.F13c",
"a149.b5.c134.d4k.i2.k135.l33.og.p3o.ri.w141.x14a.yk.z137.A2a.B14b.Eg.F139",
"bt.c134.d4k.i2.k135.p3o.w147.x14c.A2a.B13b.Eg.Fcr",
"be.c13w.d71.hg.k6w.l2.pg.w14d.x14e.B13y.En.F13z",
"b1e.c13o.h4v.k36.l33.p4.w14f.x14e.B13q.F13r",
"c13s.i2.k3.lkx.pe.rq.w14g.x14e.z120.B13u.E3t.F13v",
"bt.c134.d4k.i2.k135.p3o.w14h.x14i.A2a.B13b.Eg.Fcr",
"a14j.d4k.he.k13e.l3t.og.p4.ri.w14k.x14l.yk.z137.A2a.B13f.Eg",
"bg.c134.hg.k1u.oe.pe.w14m.x14n.A2a.B13j.En.F13l",
"c134.k1u.l33.oe.w14o.x14n.A2a.B13j.F4f",
"c134.k1u.oe.pe.w14p.x14n.y6s.A2a.B13j.E47.F13n",
"bt.c134.d4k.i2.k3w.p3o.w14h.x14q.A2a.B13b.Eg.F13c",
"a14r.b5.c134.d4k.i2.k135.l33.og.p3o.ri.w14k.x14s.yk.z137.A2a.B14b.Eg.F139",
"c13s.i2.k3.lkx.pe.rq.w14t.x14u.z120.B13u.E3t.F13v",
"b1e.c13o.h4v.k36.l33.p4.w14v.x14u.B13q.F13r",
"be.c13w.d71.hg.k6w.l2.pg.w14w.x14u.B13y.En.F13z",
"a14x.bg.he.k14y.l2.w14z.xq.B150.E6c.Fet",
"bg.c151.hg.k14y.w152.B153.F154",
"bg.c151.hg.k14y.w152.B153.Fbk",
"a14x.bg.c151.he.k14y.w155.xq.B153.Fet",
"bg.hg.k14y.l2.w152.B156.F154",
"be.c157.hg.k14y.n4.oe.w158.x159.B15a.E5v.F15b",
"c15c.hg.k14y.n4.oe.pg.q15d.w15e.x64.B15a.E26.F15f",
"c15c.hg.k14y.l1k.n4.oe.w15g.x159.B15a.En.F1n",
"c15c.hg.k14y.l1k.n4.oe.w15h.x159.B15a.Ed0.F15i",
"k14y.l2.n4.oe.p4v.w15j.x159.B15k.Fz0",
"c15c.hg.k14y.n4.oe.w15l.xrc.B15a.E4.F7p",
"c15m.hg.k70.oe.pg.w15n.x15o.y8.B15p.En.Fe1",
"k70.l2.pg.w15n.x15o.y8.B15q.Ea2.F13v",
"bh.c15m.k70.pg.rrh.w15r.x15o.y8.B15p.E4.F15s",
"b2v.c15m.k15t.pe.w15u.x15v.B15w.E15x.F15y",
"bg.c15m.kfj.pg.rq.w15z.x15o.y8.B15p.E1j.F160",
"b2v.c15m.hg.k70.oe.pg.w15n.x15o.y8.B15p.E4k.F15i",
"bt.c15m.hg.k70.oe.pg.q9k.w15n.x15o.y8.B15p.E25.F161",
"a162.b2v.c15m.k70.l4k.pg.q163.w15n.x15o.y8.B15p.Er7.F5a",
"be.c15m.hg.k70.oe.pg.q9k.w15n.x15o.y8.B15p.Ea2.F3m",
"b2v.c15m.hg.k70.oe.pg.w15n.x15o.y8.B15p.Ea2.F1l",
"bt.c15m.k70.oe.pg.q9k.w164.x15o.y8.B15p.E25.F165",
"c166.i2.k167.pg.qrh.w168.B169.En.F16a",
"c166.i2.k3.l8f.pe.rq.w13t.z120.B16b.E33.F13v",
"c166.hg.k167.pg.w16c.A25.B169.F16d",
"bt.c166.he.k167.l3t.pe.w16e.A25.B169.Ee",
"add.bdp.c16f.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A2a.B14b.Eg.F139",
"bh.c16f.d2v.he.kdf.l2.w16g.x16h.y1q.A25.B16i.Ee.F16j",
"be.c16f.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.F13c",
"a13d.b5.c16f.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A2a.B16k.Eg",
"c16f.k68.l33.oe.pg.w16l.x13i.B16m.E5v.F13v",
"bh.c16f.k3w.oe.qef.w16l.x13i.B13j.E25.Fqn",
"c16f.k36.l33.oe.pe.w16c.x13i.B16n.F4f",
"be.c16f.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.Fcr",
"a16o.bdp.c16f.d4k.i2.k3w.l33.og.p3o.ri.w16p.x16q.yk.z137.A2a.B14b.Eg.F139",
"bh.c16f.d2v.he.kdf.l2.w16r.x16s.y1q.A25.B16i.Ee.F16j",
"c16f.k68.l33.oe.pg.w16t.x16u.B16m.E5v.F13v",
"bh.c16f.k3w.oe.qef.w16t.x16u.B13j.E25.Fqn",
"c16f.k36.l33.oe.pe.w16v.x16u.B16n.F4f",
"a16w.b5.c16f.d4k.he.k13e.l33.og.p4.ri.w16p.x16x.yk.z137.A2a.B16k.Eg",
"be.c16f.d4k.i2.k3w.p3o.w16y.x16z.A2a.B13b.Eg.Fcr",
"be.c16f.d4k.i2.k3w.p3o.w16y.x16z.A2a.B13b.Eg.F13c",
"c166.hg.k167.pg.w16v.x170.A25.B169.F16d",
"c166.i2.k3.l8f.pe.rq.w171.x170.z120.B16b.E33.F13v",
"c166.i2.k167.pg.qrh.w172.x170.B169.En.F16a",
"bt.c166.he.k167.l3t.pe.w173.x170.A25.B169.Ee",
"bh.c16f.d2v.he.kdf.l2.w174.x175.y1q.A25.B16i.Ee.F16j",
"a176.bdp.c16f.d4k.i2.k3w.l33.og.p3o.ri.w177.x178.yk.z137.A2a.B14b.Eg.F139",
"be.c16f.d4k.i2.k3w.p3o.w179.x17a.A2a.B13b.Eg.Fcr",
"be.c16f.d4k.i2.k3w.p3o.w179.x17a.A2a.B13b.Eg.F13c",
"bh.c16f.k3w.oe.qef.w17b.x17c.B13j.E25.Fqn",
"c16f.k68.l33.oe.pg.w17b.x17c.B16m.E5v.F13v",
"c16f.k36.l33.oe.pe.w17d.x17c.B16n.F4f",
"a17e.b5.c16f.d4k.he.k13e.l33.og.p4.ri.w177.x17f.yk.z137.A2a.B16k.Eg",
"c166.i2.k167.pg.qrh.w17g.x17h.B169.En.F16a",
"c166.hg.k167.pg.w17d.x17h.A25.B169.F16d",
"c166.i2.k3.l8f.pe.rq.w17i.x17h.z120.B16b.E33.F13v",
"bt.c166.he.k167.l3t.pe.w17j.x17h.A25.B169.Ee",
"c17k.hg.k53.n4.ph.w17l.B17m.E3t.F116",
"c17n.dg.i2.kdf.n4.ph.q2x.w57.xex.y8.B17o.F17p",
"c17k.hg.k53.n4.p21.w17l.B17m.E3t.F116",
"c17n.dg.i2.kdf.n4.p21.q2x.w57.xex.y8.B17o.F17p",
"be.c17q.g9n.hg.i2.ksr.oe.pe.w17r.y8.B17s.E3t.F17t",
"be.c17q.hg.ksr.pe.w17u.B17v.E3t.F14",
"bw.c17q.d4k.i2.k3w.p3o.rq.w17w.xsr.y17x.B13b.E6b.Fb9",
"be.c17q.d4k.i2.k3w.p3o.w13a.x36.B13b.E17y.Fcr",
"be.c17q.d4k.i2.k3w.p3o.w13a.x36.B13b.E17y.F13c",
"add.b5.c17q.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B17z.E3t.F139",
"add.b5.c17q.d4k.he.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B17z.E3t",
"be.c17q.hg.ksr.p13.w180.B17v.E3t.F14",
"be.c17q.g9n.hg.i2.ksr.oe.p13.w180.y8.B17s.E3t.F17t",
"bw.c17q.d4k.i2.k3w.pg.rq.w17w.x29.y17x.B13b.E6b.Fb9",
"be.c17q.d4k.i2.k3w.p9e.w17r.x29.B13b.E17y.Fcr",
"a60.b5.c17q.d4k.i2.k3w.l33.og.p9e.ri.w17r.x29.yk.z137.B17z.E3t.F139",
"a60.b5.c17q.d4k.he.k3w.l33.og.p9e.ri.w17r.x29.yk.z137.B17z.E3t",
"be.c17q.d4k.i2.k3w.p9e.w17r.x29.B13b.E17y.F13c",
"be.c17q.hg.ksr.p1j.w180.B17v.E3t.F14",
"be.c17q.g9n.hg.i2.ksr.oe.pa.w180.y8.B17s.E3t.F17t",
"be.c17q.d4k.i2.k3w.py9.w181.x29.B13b.E17y.F13c",
"a60.b5.c17q.d4k.he.k3w.l33.og.py9.ri.w181.x29.yk.z137.B17z.E3t",
"a60.b5.c17q.d4k.i2.k3w.l33.og.py9.ri.w181.x29.yk.z137.B17z.E3t.F139",
"be.c17q.d4k.i2.k3w.py9.w181.x29.B13b.E17y.Fcr",
"bw.c17q.d4k.i2.k3w.p2v.rq.w17w.x29.y17x.B13b.E6b.Fb9",
"bdk.c182.hg.kdf.l33.pe.w183.B184.E3t.F185",
"b186.c187.i2.kdf.l3t.oe.pi0.q188.w155.x189.yk.B18a.Fi7",
"c187.i2.kdf.oe.pi0.q188.w18b.x189.yk.B18a.F11",
"bw.c18c.he.ksr.l3t.pe.w18d.B18e.Fet",
"b1e.c182.hg.kdf.oe.w18f.y8.B184.F18g",
"c18h.he.k53.n4.pvi.r18i.w18j.x18k.B1y.E18l.F18m",
"c18h.hg.n4.oe.pw.r18i.w18j.x18k.y8.B18n.F154",
"c18h.he.k53.n4.ph.r18i.w18j.x18k.B18n.E18o.Fds",
"he.k53.l2.n4.p1e.r18i.w18j.x18k.B1y.E6c.F18p",
"hg.k53.l2.n4.ph.r18i.w18j.x18k.B18q.E18r.F18s",
"c18t.he.k36.p3o.w18u.B18v.Ee",
"c18t.hg.k36.pg.w18w.B18v.Ee.F18x",
"c18t.hg.k36.l1k.pe.w18y.B18z.Ee.F190",
"c191.dh6.i2.k68.wn9.x3.y5b.B192.E6c.F3u",
"c191.dh6.i2.kej.wn9.x3.y5b.B192.E6c.F3u",
"c18t.he.k36.p4v.w18u.B18v.Ee",
"c193.i2.k3.oe.pi9.w194.B195.F196",
"c197.i2.kdy.oe.pg.rq.Bm.Fa3",
"c198.dh6.i2.kl1.w11m.x3.y5b.B192.E6c.F3u",
"c199.he.k36.pe.w18u.B18v.Ee",
"c199.hg.k36.pg.w18w.B18v.Ee.F18x",
"c19a.hg.k36.w19b.x53.B19c.Eg.F19d",
"c19a.hg.k36.w19e.x53.B19c.Eg.F19f",
"i2.krz.l2.ph.wb2.x5b.B19g.Ehb.F19h",
"c19i.i2.krz.ph.wb2.x5b.B19j.Ehb.Fe2",
"c19a.hg.k36.w19e.x53.B19c.Eg.F19k",
"c19l.he.ks0.ph.wkh.x6r.y5b.B19m",
"c19l.he.ks0.ph.w19n.x74.y5b.B19m",
"c19o.he.ks0.ph.wl.xv.y5b.B19m",
"c19l.he.ks0.ph.wl.x6r.y5b.B19m",
"c19o.he.ks0.ph.w57.xv.y5b.B19m",
"c19o.he.ks0.ph.wl.x6r.y5b.B19m",
"c19p.he.k53.l25.oe.pw.w19q.B19r",
"c19s.i2.k38.pdz.rq.w4x.B9.E4k.Fj2",
"c19s.i2.k38.pdz.rq.B9.E4k.Fj2",
"c19t.he.ksr.p3o.w19u.B19v.E4v",
"c19t.he.ksr.w19u.B19v.E4v",
"c19w.hg.k36.p4v.w19e.x53.B19x.Eg.F19y",
"i2.krz.l2.ph.wb2.x5b.B19z.Ehb.F19h",
"c19w.hg.k36.p4v.w57.x53.B19x.Eg.Fz7",
"c1a3.he.kej.pxo.w1a4.B1a5.Ee.Fet",
"c1a3.hg.kej.pxo.w1a6.B1a5.Ee.F1l",
"c1a3.hg.kej.pxo.w1a7.B1a5.Ee.F16d",
"a1a8.c1a9.hg.k1aa.pdz.w57.x1ab.B1ac.Fz7",
"a1a8.c1a9.i2.k1aa.pdz.wdg.x1ab.B1ac.F1ad",
"a1a8.c1a9.k1aa.pw.wc7.x1ab.B1ae.Fe2",
"c1af.g1q.hg.i2.k70.ph.w1ag.B1ah.Fpn",
"c1af.g1q.hg.i2.k70.ph.w1ag.B1ah.F1ai",
"c1af.g1q.hg.i2.k70.ph.w1ag.B1ah.F1aj",
"c1af.g1q.hg.i2.k70.ph.w1ag.B1ah.F1ak",
"c1ax.hg.kdf.n4.p4v.wz9.B1ay.F1az",
"c1b0.hg.k3w.oe.pe.w1b1.x1b2.y8.B16n.F1b3",
"c1b4.i2.k3.l33.pe.rq.w1b5.x1b6.z120.B1b7.E33.F13v",
"c1b0.hg.k1b8.p4v.w1b9.x1b2.B16n.En.F73",
"a1ba.b5.c1b0.d4k.hg.i2.k3w.l33.og.p3o.ri.w1bb.x1bc.yk.z137.B1bd.Eg.Fak",
"c1be.d3o.k1bf.l2.pvi.rbv.w1bg.x1bh.y1r.B1bi.E4.F1bj",
"c1b0.k1b8.oe.q3x.w1bk.x1b2.B16n.E47.Fcy",
"c1b0.k3w.l33.oe.p1bl.w1bm.x1b2.B13j.F4f",
"c1b0.hg.k1b8.oe.p4v.w1bn.x1b2.B16n.En.F73",
"a1bo.c1b0.d4k.he.k13e.l33.og.p4.ri.w1bb.x1bp.yk.z137.B1bq.Eg",
"be.c1b0.d4k.i2.k3w.p3o.w1br.x1bs.B13b.Eg.Fcr",
"be.c1b0.d4k.i2.k3w.p3o.w1br.x1bs.B13b.Eg.F13c",
"a1bt.b5.c1b0.d4k.hg.i2.k3w.l33.og.p3o.ri.w1bu.x1bv.yk.z137.B1bd.Eg.Fak",
"c1b0.k1b8.oe.q3x.w1bw.x1bx.B16n.E47.Fcy",
"c1b0.hg.k1b8.oe.p4v.w1by.x1bx.B16n.En.F73",
"c1b0.k3w.l33.oe.p1bl.w1bz.x1bx.B13j.F4f",
"c1be.d3o.k1bf.l2.pe.rbv.w1c0.x1c1.y1r.B1bi.E4.F1bj",
"a1c2.c1b0.d4k.he.k13e.l33.og.p4.ri.w1bu.x1c3.yk.z137.B1bq.Eg",
"be.c1b0.d4k.i2.k3w.p3o.w1c4.x1c5.B13b.Eg.F13c",
"be.c1b0.d4k.i2.k3w.p3o.w1c4.x1c5.B13b.Eg.Fcr",
"c1b0.hg.k1b8.p4v.w1c6.x1bx.B16n.En.F73",
"c1b0.hg.k3w.oe.pe.w1c7.x1bx.y8.B16n.F1b3",
"c1b4.i2.k3.l33.pe.rq.w1c8.x1c9.z120.B1b7.E33.F13v",
"c1b0.hg.k1b8.p4v.w1ca.x1cb.B16n.En.F73",
"c1b4.i2.k3.l33.pe.rq.w1cc.x1cd.z120.B1b7.E33.F13v",
"c1b0.hg.k3w.oe.pe.w1ce.x1cb.y8.B16n.F1b3",
"a1cf.b5.c1b0.d4k.hg.i2.k3w.l33.og.p3o.ri.w1cg.x1ch.yk.z137.B1bd.Eg.Fak",
"c1be.d3o.k1bf.l2.pe.rbv.w1ci.x1cj.y1r.B1bi.E4.F1bj",
"be.c1b0.d4k.i2.k3w.p3o.w1ck.x1cl.B13b.Eg.F13c",
"c1b0.k1b8.oe.q3x.w1cm.x1cb.B16n.E47.Fcy",
"c1b0.hg.k1b8.oe.p4v.w1cn.x1cb.B16n.En.F73",
"c1b0.k3w.l33.oe.p1bl.w1co.x1cb.B13j.F4f",
"be.c1b0.d4k.i2.k3w.p3o.w1ck.x1cl.B13b.Eg.Fcr",
"a1cp.c1b0.d4k.he.k13e.l33.og.p4.ri.w1cg.x1cq.yk.z137.B1bq.Eg",
"b25.c1cr.i2.k3.n4.oe.q1cs.w1ct.x1cu.B1cv.Edz.F1a",
"hg.k8x.l2.n4.p4n.w1cw.x1cu.B1cv.Ea2.F56",
"bg.c1cr.i2.k3.l25.n4.oe.q1cs.w1cx.x1cu.y9n.B1cv.E82.Fy1",
"be.c1cy.k8x.n4.pe.w1cz.x1cu.B1cv.E47.Fac",
"hg.k3.l2.n4.ph.w1d0.x1cu.B1d1.E25.F1d2",
"ba2.c1d3.k8x.n4.pe.w1cz.x1cu.B1cv.E1d4.Fac",
"c1cr.i2.k3.n4.oe.q1cs.w1d5.x1cu.yj6.B1cv.Eh.Fzs",
"bg.c1cr.i2.k3.n4.rq.w1d6.x1cu.B1cv.Eg.F1d7",
"b25.c1cy.k8x.n4.pe.w1cz.x1cu.B1cv.E5v.F1d8",
"k3.l2.n4.pg.w1d9.x1cu.B1da.E2a.F1db",
"c1cy.hg.k8x.n4.pe.w1cz.x1cu.B1cv.E4b.F56",
"be.c1dc.k9n.n4.pe.q1dd.w1de.x1cu.B1cv.Ew5.F1df",
"b1k.c1dg.i2.k3.l33.n4.oe.q1cs.w1cx.x1cu.y9n.B1cv.E1dh.Fy1",
"hg.k8x.l2.n4.oe.p21.w1cw.x1cu.y8.B1cv.E4k.Fv4",
"he.k3.l2.n4.pe.w1di.x1cu.B1cv.En.Fs9",
"k3.l2.n4.p21.w1cw.x1cu.B1d1.E2i.F1dj",
"c1dk.hg.k8x.n4.pe.w1cz.x1cu.B1cv.E3k.F56",
"b4k.c1dl.i2.k3.l2.n4.oe.q1cs.w1dm.x1cu.B1cv.E1dn.F1a",
"b25.c1cr.hg.k3.n4.pg.r1do.w1d9.x1cu.B1cv.E1dp.F1dq",
"bc.c1cr.hg.k3.n4.pg.r1do.w1dr.x1cu.B1cv.E1ds.F1dt",
"c1du.e4v.hg.k36.m4.w1dv.ygp.B1dw.E4v.F14",
"c1dx.he.kj6.lc.p4v.q6.wtb.B1dy.E17y",
"c8o.e2.i2.kfv.l2.m4.oe.pw.w1dz.B1e0.En.F4c",
"c1e1.e2.h4.k38.oe.pw.w6j.B1e0.F1e2",
"c1e1.e2.i2.kfv.oe.pw.w1e3.B1e0.F1e4",
"c1du.e4v.hg.k36.m4.w1e5.ygp.B1dw.E4v.Fiu",
"c8o.i2.kj6.lc.p21.q6.w6j.B1e6.E3t.F1e7",
"c8o.d4k.e4v.i2.kos.lc.ph.rq.w1e8.x1e9.z1ea.B1eb.Fa3",
"c1du.d4k.e4v.i2.kos.og.ph.ri.wcf.x1e9.zcf.B1eb.F2m",
"c1dx.he.kj6.lc.p4v.q6.w1ec.B1dy.E17y",
"c8o.i2.kj6.lc.p21.q6.w11x.B1e6.E3t.F1e7",
"c1dx.he.kj6.lc.p21.q6.w1ec.B1dy.E17y",
"c1ef.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"c1ef.d2v.he.k36.n4.p6q.wua.x1ei.B1ej.F1ek",
"c1el.hg.k74.l2a.p1e.w1em.B1en.E4v.F154",
"c1eo.hg.k74.l2a.p1e.w1ep.B1en.E4v.F1eq",
"c1er.hg.k74.p1e.w1es.B1en.E4n.F116",
"c1et.hg.k74.l2.p1e.w1eu.B1ev.E4v.F1ai",
"he.k6r.l2.ph.w1ew.B1en.E4v.F1ex",
"c1ey.i2.k38.p1e.rq.w1ez.z1f0.B1y.Ee.Fcn",
"ko.l2.oe.pi9.w1ep.B1f1.F1e4",
"c1f2.i2.ko.o4.p1e.w1f3.B1f1.E25.Fa7",
"c1f4.hg.ko.o4.p1e.w1f3.B1f1.Ea2.F1n",
"c1f2.ko.l2a.o4.p1e.w1f3.B1f1.En.F1e4",
"c1f2.i2.ko.oe.ph.w1f5.B1f1.E25.Fa7",
"c1f4.hg.ko.oe.ph.w1f6.B1f1.Ea2.F1n",
"c1f7.hg.ko.l25.o4.p1e.w1f3.B1f1.E4b.F13l",
"c1f2.ko.l2a.oe.ph.w1ep.B1f1.En.F1e4",
"c1f2.ko.l2a.o4.p1e.w1f3.B1f1.E2i.F1f8",
"c1f2.ko.l2a.oe.ph.w1ep.B1f1.E2i.F1f8",
"c1f7.hg.ko.l25.oe.ph.w1f6.B1f1.E4b.F13l",
"ko.l2.o4.pdp.w1f3.B1f1.F1e4",
"c1f9.hg.k74.l2a.ph.w1em.B1en.E4n.F154",
"asm.c1fa.e4v.i2.k36.pw.qx.w18w.x1r.y5z.B1fb.F1z",
"c1et.hg.k74.l2.ph.w1eu.B1ev.E4n.F1ai",
"c1er.hg.k74.ph.w1es.B1en.E4n.F116",
"c1fc.hg.k74.l2a.ph.w1ep.B1en.E4n.F1eq",
"he.k6r.l2.pe.w1ew.B1en.E4n.F1ex",
"c1fd.hg.k74.l2a.p1e.w1em.B1en.E4v.F154",
"c1fe.hg.k74.l2a.p1e.w1ep.B1en.E4v.F1eq",
"bt.c1fk.i2.k1u.l2.n4.pgy.rq.B1fl.F1fm",
"be.c1fn.he.k3.p4v.w1fo.B1fp.Et.Fly",
"be.c1fq.dg.i2.kdf.og.p4n.ri.w1fr.x1fs.z1ft.B1fu.F1fv",
"bt.c1fw.d3o.i2.k1fx.pdz.q2x.w1fy.x1fz.yi.B1g0.F17p",
"k53.l2.n4.pvi.r18i.w1g1.x18k.B1g2.E8f.F3a",
"c1g3.k53.lc.n4.pvi.r18i.w1g1.x18k.B1g4.E6c.F3a",
"c1g5.k53.n4.pe.r18i.w1g6.x18k.B1g7.E1g8.Ftq",
"be.c12t.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c1g9.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"c1ga.d2v.i2.k36.n4.p6q.rq.w1gb.x1ei.B1ej.Fb9",
"bh.c1ge.dg.i2.kdf.p21.q2x.rq.w19e.x130.y131.B132.Eg.Fb9",
"c1gf.dg.hg.kdf.p21.w1gg.y131.B132.Eg.F1gh",
"i2.k3.lzo.pe.rq.wtb.z120.B1gi.F13v",
"a13d.b5.c1gj.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"add.b5.c1gj.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B14b.Eg.F139",
"c1gk.hg.k3w.oe.p1bl.w1gl.B1gm.F1n",
"a13d.bg.c1gk.ksr.oe.pg.q1gn.w1go.x10e.yk.B1gm.F41",
"be.c1gp.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.Fcr",
"be.c1gq.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"a13d.b5.c1gj.d4k.he.k13e.l33.og.pc.ri.w1gr.xx8.yk.z137.B16k.Eg",
"a34.bg.c1gk.ksr.oe.pg.q1gn.w1gs.x10e.yk.B1gm.F41",
"c1gk.hg.k3w.oe.p1bl.w1gt.B1gm.F1n",
"be.c1gp.d4k.i2.k3w.pg.w1gr.x1bf.B13b.Eg.Fcr",
"be.c1gq.d4k.i2.k3w.pg.w1gr.x1bf.B13b.Eg.F13c",
"a1gu.b5.c1gj.d4k.i2.k3w.l33.og.pg.ri.w1gr.xnq.yk.z137.B14b.Eg.F139",
"i2.k3.lzo.pe.rq.w1gv.z120.B1gi.F13v",
"c1gf.dg.hg.kdf.p4v.w1gg.y131.B132.Eg.F1gh",
"bh.c1ge.dg.i2.kdf.p4v.q2x.rq.w19e.x130.y131.B132.Eg.Fb9",
"c1gf.dg.hg.kdf.p3o.w1gg.y131.B132.Eg.F1gh",
"bh.c1ge.dg.i2.kdf.p3o.q2x.rq.w19e.x130.y131.B132.Eg.Fb9",
"i2.k3.lzo.pe.rq.wqs.B1gi.F13v",
"be.c1gp.d4k.i2.k3w.p2v.w1gw.x1gx.B13b.Eg.Fcr",
"a1gu.b5.c1gj.d4k.i2.k3w.l33.og.p2v.ri.w1gw.xx8.yk.z137.B14b.Eg.F139",
"be.c1gq.d4k.i2.k3w.p2v.w1gw.x1gx.B13b.Eg.F13c",
"a34.b5.c1gj.d4k.he.k13e.l33.og.p2v.ri.w1gw.x38.yk.z137.B16k.Eg",
"c8o.hg.l1k.pg.w1gy.B1gz.F3m",
"c8o.dg.k3c.l1k.og.ph.ri.w1h0.x1h1.y8.B1gz.F1fv",
"c8o.dg.k3c.l1k.ph.qbv.w1h0.x1h1.y8.B1gz.F1h2",
"bg.c1h3.i2.k1h4.n4.oe.p4n.q188.w1h5.y8.z1x.B1h6.Fam",
"a1h7.b4v.c1h8.k6w.n4.pg.w1h9.x2z.A1k.B1ha.Fcr",
"c1h8.he.k6w.n4.pg.rq.w1eg.x2z.A1k.B1hb",
"a1h7.c1h8.k6w.n4.o4.p2v.rq.w1eg.x2z.z12d.A1k.B1hc.F66",
"c1h8.d2v.hg.k36.n4.p4v.w1hd.x163.B1he.F1az",
"a1hj.be.c35.d4.hg.k6w.l4k.p21.w1hk.x1hl.y1hm.z1hn.B1ho.F1hp",
"a1hj.be.c1hq.d4.hg.k6w.l4k.p21.w1hk.x1hl.y1hm.z1hn.B1ho.F1hp",
"a1hj.be.c1hr.d4.hg.k6w.l4k.p21.w1hk.x1hl.y1hm.z1hn.B1ho.F1hp",
"a1hj.be.c1hs.d4.hg.k6w.l4k.p21.w1hk.x1hl.y1hm.z1hn.B1ho.F1hp",
"c1ht.dg.i2.kdf.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c1ht.dg.i2.kdf.pg.qef.rq.wkh.x130.y131.B132.F1z",
"c1ht.dg.i2.kdf.pe.qef.rq.wkh.x130.y131.B132.F1z",
"c1ht.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"be.c1hu.hg.kv.lz8.n4.w1hv.B1hw.E33.F1hx",
"be.c1hu.hg.kv.lz8.n4.rq.w1hv.B1hw.E33.F1hy",
"bg.hg.kv.l25.n4.w1hz.B1hw.E33.Fmc",
"bg.hg.kv.lc.n4.w1hv.B1hw.E33.F1hx",
"be.c1i0.kdy.n4.oe.p4n.w1i1.x159.B15a.E5v.F1i2",
"kl1.l2.n4.oe.p4n.w15e.x159.B1i3.Ed0.F7j",
"be.c1i4.hg.kl1.n4.oe.p4n.w1hz.x159.B15a.E47.F1i5",
"c1i0.hg.kl1.l1k.n4.oe.p4n.w15g.x159.B15a.En.F1n",
"he.k3.l2.n4.oe.p4n.w15h.x159.B1i6",
"be.c1i7.he.kff.lc.n4.p4v.w1hv.B1hw.Eg",
"be.c1i8.hg.kv.lc.n4.w1i9.B1hw.E33.F1gh",
"ao3.b4v.c1ia.kdf.n4.ph.w1h9.x1w.A1k.B1ha.Fcr",
"ao3.bt.c1ia.kdf.l33.n4.o4.p21.rq.w1eg.x1w.z12d.A1k.B1ib.F1e7",
"a1ic.c1ia.he.kdf.n4.rq.w1id.x1w.A1k.B1hb",
"add.c1ia.he.k6w.l3t.n4.p71.w1ie.x7h.B1if.E33",
"a5f.b4v.c1ia.kdf.n4.ph.w1h9.x1w.A1k.B1ha.Fcr",
"a5f.bt.c1ia.kdf.l33.n4.o4.p21.rq.w1eg.x1w.z12d.A1k.B1ib.F1e7",
"a5f.c1ia.he.kdf.n4.rq.w1id.x1w.A1k.B1hb",
"bw.c1ig.hg.k74.l33.n4.w1ih.B1ii.Fmc",
"bw.c1ig.hg.kbf.l33.n4.w1ij.B1ii.F15i",
"c1im.hg.k74.p4v.rq.w1in.z1hn.B1io.Ee.F1ip",
"c1iq.hg.k74.p4v.w1in.z1hn.B1io.Ee.F1ir",
"c1im.hg.k74.l25.w1in.z1hn.B1io.Ee.F1is",
"c1it.hg.k3.oe.pi9.w1iu.B195.F1iv",
"c1iw.i2.ko.pdz.rq.w1ix.B9.E4k.Fc3",
"c1im.hg.k74.l25.p4n.w1in.z1hn.B1io.Ee.F1is",
"c1im.hg.k74.p4n.rq.w1in.z1hn.B1io.Ee.F1ip",
"c1iq.hg.k74.p4n.w1in.z1hn.B1io.Ee.F1ir",
"c1iy.dg.hg.kdf.l2a.w19n.x1iz.B1j0.F1j1",
"c1iy.dg.hg.kdf.l2a.w19e.x1iz.B1j0.F1az",
"c1j2.i2.krz.ph.wb2.x5b.B19j.Ehb.F1j3",
"kdy.l2.w1j4.y8.B1j5.Elu.F1j6",
"c1j7.hg.kdy.oe.w1j8.y8.B1j9.E33.F1ja",
"c1ik.kdy.oe.w1jb.y8.B1j9.E8t.F1jc",
"kdy.l2.w1jd.y8.B1j5.Eji.Fag",
"c1ik.kdy.w1j8.y8.B1j9.Ea.F1je",
"c1jf.hg.kdy.l2.oe.pi0.rq.w1jg.B1jh.F1ji",
"kdy.l2.w1j4.y8.B1j9.Elu.F1j6",
"c1ik.kdy.oe.w1jj.y8.B1j9.E8t.F1jc",
"kdy.l2.w1jd.y8.B1j9.Eji.Fag",
"c1ik.kdy.w1j4.y8.B1j9.Ea.F1je",
"c1j7.hg.kdy.oe.w1jk.y8.B1j9.E33.F1ja",
"l2.w1jg.B1jl.E4v.F1je",
"c3v.hg.l2.w1jg.B1jm.E4v.F1jn",
"c3v.hg.w1jo.B1jl.E4v.F18s",
"c1ju.hg.kv.n4.w1jv.B1jw.E4.Fe4",
"c1ju.k5g.n4.p1e.ri.w1jx.z1f0.B1jw.E6c.Fj2",
"c1ju.hg.kv.n4.w1jy.B1jw.E4.F1jz",
"c1k0.i2.m4.p9e.rq.w4x.Bm.Fa3",
"c1k1.d4.kdf.oe.pw.w1k2.z6e.B1k3.Ee.Fu",
"c1k1.d4.hg.kdf.pfm.wcf.xk.yk.z6e.B1k3.F19y",
"c1k1.d4.hg.kdf.pfm.w57.xk.yk.z6e.B1k3.Fz7",
"c1k5.hg.kdy.l2.pe.w1k6.B1k7.E4n.F1k8",
"c1k9.d71.he.k36.pe.wua.x1dd.y8.B1ka.Ee.F1kb",
"c1k5.hg.kdy.l4k.pe.w1kc.B1kd.E4n.Fv1",
"c1k9.d71.hg.k36.pe.w1ke.x1dd.y8.B1ka.Ee.Fz7",
"c1kf.hg.kdy.l25.pe.wyb.B1kd.E4n.Fe1",
"c1k0.i2.p9e.rq.w4x.Bm.Fa3",
"c1k9.d71.hg.k36.pg.w1ke.x1dd.y8.B1ka.Ee.Fz7",
"c1k5.hg.kdy.l4k.pg.w1kc.B1kd.E4n.Fv1",
"c1k9.d71.he.k36.pg.wua.x1dd.y8.B1ka.Ee.F1kb",
"c1k5.hg.kdy.l2.pg.w1k6.B1k7.E4n.F1k8",
"c1kf.hg.kdy.l25.pg.wyb.B1kd.E4n.Fe1",
"c1kg.hg.kdy.oe.r3d.w1kh.B1ki.F17t",
"c1k0.i2.p9e.rq.w6j.Bm.Ee.Fa3",
"c1kg.hg.kdy.oe.rq.w1kh.B1ki.F17t",
"c1kj.i2.kx8.oe.pw.w1ep.Bn4.E4k.F1kk",
"c1kl.hg.kx8.oe.pw.w1km.Bn4.E4b.F1kn",
"c1kl.hg.kx8.o4.pw.w1km.Bn4.E4b.F1kn",
"i2.kx8.l2.o4.pw.w1ep.Bn4.En.F3a",
"i2.kx8.l2.o4.pw.w1ko.Bn4.F1e4",
"c1kl.i2.kx8.o4.pw.w1kp.Bn4.E47.Fa7",
"c1kl.i2.kx8.oe.pw.w1ep.Bn4.E47.Fa7",
"c1kj.i2.kx8.o4.pw.w1ko.Bn4.E4k.F1kk",
"i2.kx8.l2.oe.pw.w1kq.Bn4.F1e4",
"i2.kx8.l2.oe.pw.w1kr.Bn4.En.F3a",
"c1kg.hg.kdy.oe.ri.w1kh.B1ki.F17t",
"c1kg.hg.kdy.oe.rgk.w1kh.B1ki.F17t",
"c1k9.d71.hg.k36.pdz.w1ke.x1dd.y8.B1ka.Ee.Fz7",
"c1k5.hg.kdy.l2.p21.w1k6.B1k7.E4n.F1k8",
"c1k5.hg.kdy.l4k.p21.w1kc.B1kd.E4n.Fv1",
"c1k9.d71.he.k36.pdz.wua.x1dd.y8.B1ka.Ee.F1kb",
"c1kf.hg.kdy.l25.p21.wyb.B1kd.E4n.Fe1",
"c1kw.i2.k1kx.p4n.rq.wc7.Bfu.E4.Fc3",
"c1ky.hg.k6r.pe.w1kz.B1l0.E4v.Fgw",
"c1ky.hg.k7r.pe.w1in.B1l0.E4v.F1l1",
"c1l2.hg.k6r.pe.w1kz.B1l0.E4v.Fgw",
"c1ky.hg.k6r.pe.w1jj.B1l0.E4v.F1l3",
"c1l2.hg.k6r.pe.w1jj.B1l0.E4v.F1l3",
"c1l2.hg.k7r.pe.w1in.B1l0.E4v.F1l1",
"c1ky.hg.k7r.pdz.w1in.B1l0.Et.F1l1",
"c1ky.hg.k6r.pdz.w1kz.B1l0.Et.Fgw",
"ao3.c1l4.d3o.hg.kdf.w1l5.x16h.y131.B1l6.Fz7",
"c1l2.hg.k7r.pdz.w1in.B1l0.Et.F1l1",
"ao3.c1l7.d3o.hg.kdf.wkh.x16h.y131.B1l6.F11o",
"c1l2.hg.k6r.pdz.w1jj.B1l0.Et.F1l3",
"ao3.c1l7.d3o.hg.kdf.w1l5.x16h.y131.B1l6.Fz7",
"c1ky.hg.k6r.pdz.w1jj.B1l0.Et.F1l3",
"c1l2.hg.k6r.pdz.w1kz.B1l0.Et.Fgw",
"ao3.c1l4.d3o.hg.kdf.wkh.x16h.y131.B1l6.F11o",
"add.c1l8.k1o.pg.w1l9.x1la.z1x.B1lb.E3t.F1j3",
"add.krc.l2i.p7l.w1l9.x1la.z1x.B1lc.E61.F66",
"add.c1ld.k1o.pg.w1l9.x1la.z1x.B1lb.E3t.F1j3",
"add.c1le.k1o.pg.w1l9.x1la.z1x.B1lb.E3t.F1j3",
"c1lf.hg.k70.n4.pe.rq.w1lg.B1lh.Ee.F1li",
"csk.i2.m4.p9e.rq.w4x.Bm.Fa3",
"c1lm.i2.m4.p9e.rq.w4x.Bm.Fa3",
"c1ln.i2.m4.p9e.rq.w4x.Bm.Fa3",
"c8o.hg.kj6.m4.rq.w1lo.z1lp.Fa3",
"c1lq.d4.i2.kk.m4.p4v.q6.s4.wb2.xfv.y8.z1lr.B1ls.E1lt.F1e7",
"c1lu.d4.i2.kk.m4.p4v.q6.s4.wb2.xfv.y8.z1lr.B1ls.E1lt.F1e7",
"csk.d4.i2.kk.m4.pdz.q6.s4.wb2.xfv.y8.z1lr.B1ls.Epi.F139",
"d4.i2.kk.l2.m4.ph.q6.s4.w1lv.xfv.y8.z1lr.B1lw.Ehb.F1lx",
"add.b5.c1lz.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B1m0.Eg.F3u",
"bt.c1lz.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"a13d.b5.c1lz.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"c1m1.k3w.l33.oe.p1bl.w13k.x13i.B1gm.F4f",
"b21.c1lz.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.Fcr",
"b25.c1m2.i2.k3.oe.pe.q1m3.rq.wqs.B1m4.E25.F1m5",
"c1m6.i2.k3.l33.pe.rq.wtb.z120.B1gi.E33.F13v",
"c1m7.ksr.oe.pe.q1m8.w1m9.y8.B1ma.E4.F1mb",
"c1m6.i2.k3.l33.p3o.rq.w1mc.x1md.z120.B1gi.E33.F13v",
"b25.c1m2.i2.k3.oe.p13.q1m3.rq.w1me.x1md.B1m4.E25.F1m5",
"c1m7.ksr.oe.p13.q1m8.w1mf.x1md.y8.B1ma.E4.F1mb",
"bt.c1lz.d4k.i2.k3w.p9e.w1mg.x1mh.B13b.Eg.F13c",
"b21.c1lz.d4k.i2.k3w.p9e.w1mg.x1mh.B13b.Eg.Fcr",
"c1m1.k3w.l33.oe.p13.w1mi.x1mj.B1gm.F4f",
"a1mk.b5.c1lz.d4k.i2.k3w.l33.og.p9e.ri.w1ml.x1mm.yk.z137.B1m0.Eg.F3u",
"a1mn.b5.c1lz.d4k.he.k13e.l33.og.pc.ri.w1ml.x1mo.yk.z137.B16k.Eg",
"a1mp.b5.c1lz.d4k.i2.k3w.l33.og.pa.ri.w1mq.x1mr.yk.z137.B1m0.Eg.F3u",
"b21.c1lz.d4k.i2.k3w.pa.w1ms.x1mt.B13b.Eg.Fcr",
"bt.c1lz.d4k.i2.k3w.pa.w1ms.x1mt.B13b.Eg.F13c",
"a1mu.b5.c1lz.d4k.he.k13e.l33.og.p25.ri.w1mq.x1mv.yk.z137.B16k.Eg",
"c1m1.k3w.l33.oe.p46.w1mw.x1mx.B1gm.F4f",
"b25.c1m2.i2.k3.oe.p46.q1m3.rq.w1my.x1mz.B1m4.E25.F1m5",
"c1m6.i2.k3.l33.pe.rq.w1n0.x1mz.z120.B1gi.E33.F13v",
"c1m7.ksr.oe.p46.q1m8.w1n1.x1mz.y8.B1ma.E4.F1mb",
"c1n2.i2.ko.rq.w4x.B9.E2i.Fa3",
"c1n3.hg.kfj.p4n.w1n4.z1s.B1n5.Ee.F1n6",
"c1n3.hg.k53.p3o.w1n7.B1n5.Ee.F7p",
"c1n8.dg.i2.kdf.pi0.q2x.wn9.xj6.ymr.B1n9.F17p",
"c1n3.hg.k74.p4v.w1n7.B1n5.Ee.F1na",
"c1nb.hg.k1u.w1nc.B1nd.Ee.F1l",
"c1nb.hg.k1u.oe.pw.w1ne.B1nd.F1l",
"c1nf.hg.kdy.o4.p2v.rq.B18.F1ng",
"c1n3.hg.k74.p4n.w1n7.B1n5.Ee.F1na",
"c1nb.hg.k1u.ph.w1nc.B1nd.Ee.F1l",
"c1n3.hg.k53.p4v.w1n7.B1n5.Ee.F7p",
"f2.i2.krz.l2.ph.wb2.x5b.B19g.Ehb.F19h",
"c1nh.d2v.i2.kdf.og.ph.ri.w1ni.x7h.z1nj.Eg.F2m",
"c1nk.f2.i2.krz.ph.wb2.x5b.B1nl.Ehb.F19h",
"c1nm.f2.he.k36.p4v.w57.x3.B1nn.Eg.F1no",
"c1np.hg.l1k.p4n.w1nq.B1jl.E4v.Fv1",
"c1np.hg.l1k.p4n.w1nq.B1jl.E4v.F154",
"c1nr.i2.k38.ph.rq.w1ns.B9.Ee.Fa3",
"c1nt.hg.kdy.oe.pi0.rq.w1nu.B1jh.Fue",
"c1nr.i2.ko.pdz.rq.w1ix.B9.E4k.Fa3",
"c1nv.i2.kdy.o4.pg.w1nw.B1nx.Fa7",
"c1ny.i2.kdy.oe.pe.rq.w1nz.z1o0.B1o1.F1o2",
"c1o6.hg.k6r.pdz.w1o7.B1o8.Ee.F1o9",
"c1o6.hg.k6r.pdz.w1o7.B1o8.Ee.F154",
"c1o6.hg.k6r.pgy.w1oa.B1o8.Ee.F1ob",
"c1oc.i2.kff.pdz.w1od.B1oe.Fa7",
"c1nh.d2v.i2.kdf.og.p1e.ri.w1of.x1og.z1nj.Eg.F2m",
"c1oh.hg.k1o.oe.p21.w1oi.B1oj.E4k.Fv1",
"k9n.l2.oe.p21.w1ok.B1ol.F1om",
"c1oh.hg.k1o.oe.p21.w1on.B1oj.Ea2.Ftu",
"c1oh.hg.k1o.oe.p21.w1oi.B1oj.En.F7p",
"c1o6.hg.k6r.p21.w1o7.B1o8.Ee.F1o9",
"c1o6.hg.k6r.p21.w1oa.B1o8.Ee.F1ob",
"c1o6.hg.k6r.p21.w1o7.B1o8.Ee.F154",
"c1oc.i2.kff.pdz.w1oo.B1oe.Fa7",
"c1op.i2.k38.pfm.rq.w1oq.B1or.E25.Fa3",
"c1op.i2.k38.pfm.rq.w1os.B1or.E25.Fa3",
"c1op.i2.k38.pfm.rq.w1ot.B1or.E25.Fa3",
"c1ow.he.k3.w1ke.x3.B1ox.Et.F1oy",
"c1ow.he.k3.w1ke.x3.B1ox.Et.F1ek",
"c1ow.he.k3.w1ke.x3.B9.Et.F1oz",
"bg.c1p0.i2.kj6.p4k.q1p1.rq.wtb.B1p2.E1p3.F1p4",
"bg.i2.k3.l2.ph.w1p5.B1y.F1lx",
"bg.c1p0.hg.k3.l25.p4v.w1p5.B1y.E2i.F1p6",
"bg.c1p0.i2.kj6.p4k.q6x.rq.wb2.B1p2.E4v.F1p7",
"bg.c1p0.i2.k3.l1k.p4v.w1p5.B1y.En.F66",
"bg.k3.l2.p4v.qmr.w1p8.B1y.E2a.F1p9",
"bg.he.k3.l25.p4v.w1p5.B1y.E25.F1h",
"bg.c1p0.i2.kj6.p4k.q1p1.rq.wtb.B1pa.E1pb.F1pc",
"bg.c1p0.i2.kj6.l25.p4k.q6x.rq.w1pd.B1p2.E1p3.F1pe",
"bg.c1p0.hg.k3.l25.p4v.w1p5.B1pf.Ec.F1p6",
"bg.c1p0.i2.kj6.p4k.q1p1.rq.w69.B1p2.E1pg.F1ph",
"bg.i2.k3.l2.ph.w1p5.B1y.Ea2.F66",
"c1pi.dg.hg.kv.p21.w1pj.B132.Eg.F1pk",
"bt.c1pi.dg.k53.oe.pe.qjr.w1pl.y8.B1pm.Eg.F10a",
"c1pn.dg.i2.kdf.p21.q2x.rq.wkh.x130.y131.B132.Fb9",
"c1pi.dg.hg.kv.pe.w1pj.B132.Eg.F1pk",
"c1pi.dg.hg.kv.pg.w1pj.B132.Eg.F1pk",
"c1pn.dg.i2.kdf.pe.q2x.rq.wkh.x130.y131.B132.Fb9",
"bt.c1pi.dg.k53.oe.pe.qjr.w1po.y8.B1pm.Eg.F10a",
"be.c1f2.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c1pp.i2.ksr.n4.pg.qrh.r1pq.w1pr.B1ps.Er7.Fa7",
"c1pt.i2.n4.p2v.rq.w1pu.B1pv.Ee.Fb9",
"c1pw.i2.ksr.n4.p4.q6.w1px.B1py.En.Fa7",
"bt.c1pz.i2.k1q0.n4.ph.ria.wib.zic.Et.Fb9",
"c1pw.i2.ksr.n4.p4.q6.w1q1.B1py.En.Fa7",
"c1pw.i2.ksr.n4.oe.p4.q6.w1q1.B1py.En.Fa7",
"bw.c1q2.i2.kdf.n4.rq.w1q3.x1q4.y8.B1q5.Et.Fb9",
"c1q6.he.k5b.n4.pe.r18i.w1q7.x18k.B1y.E8f",
"c1q8.kj6.n4.pc.rq.w1q9.x18k.B1y.E6c.F1qa",
"c1q8.kdy.n4.pe.r18i.w1g6.x18k.B1y.E1g8.Fe2",
"c1qb.hg.k74.n4.oe.pe.w1qc.y8.z1hn.Fns",
"c1qd.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"c1qd.kj6.n4.pg.rq.w1qe.x2z.zcf.A25.B1eh.F5a",
"bh.c1qd.d2v.hg.k36.n4.p6q.w19n.x1og.zdg.B1ej.F19y",
"cnn.he.k6w.n4.pe.rq.w1eg.x2z.B1hb",
"cnn.d2v.kdf.n4.og.pe.rq.w1qf.x1qg.B1he.F1qh",
"a1h7.b4v.cnn.k6w.n4.pe.w1h9.x2z.B1ha.Fcr",
"a1h7.bt.cnn.k6w.l33.n4.o4.pg.rq.w1eg.x2z.z12d.B1ib.F1e7",
"a1qi.bt.cnn.k6w.l33.n4.o4.pg.rq.w1eg.x1qj.z12d.A1k.B1ib.F1e7",
"a1ic.cnn.he.k6w.l3t.n4.p71.w1ie.x7d.B1if.E33",
"a1ic.cnn.he.k6w.n4.pe.rq.w1eg.x1qj.A1k.B1hb",
"a1qi.b4v.cnn.k6w.n4.pe.w1h9.x1qj.A1k.B1ha.Fcr",
"bt.c1qk.i2.k38.n4.pgy.rq.w1ql.B1qm.Eg.F1qn",
"cnn.d2v.hg.j4.kv.n4.og.r18i.w1qo.B1he.F17t",
"cnn.d2v.he.j4.kbf.n4.og.p7l.r18i.w1qp.B1he.Fly",
"c1qw.i2.k1qx.l2.n4.pdz.w1qy.B1qz.E1r0.F4z",
"be.c1r1.he.k1qx.n4.oe.w1r2.y8.z1v.B1r3.E4",
"be.c1r1.hg.k1qx.n4.pg.w1r4.B1r5.E1r6.F1r7",
"c1r8.i2.k5b.n4.p4.rq.w1r9.B1ra.E1rb.F1rc",
"be.c1r1.hg.k1qx.n4.p71.w1rd.B1re.E1rf.F1l3",
"be.c1rg.i2.k1qx.n4.p71.w1rh.B1ri.E6c.F196",
"be.c1r1.hg.kce.n4.p9e.w1r4.B1r5.Ekx.F1rj",
"c1rk.he.kdf.n4.pe.w1rl.xsr.A25.B1rm.Fet",
"c1rk.k1qj.n4.pg.w1rl.x3w.B1rn.Fcr",
"bt.c1ro.hg.n4.oe.pe.w1rp.B1rq.F3m",
"c1rr.hg.k1h4.n4.oe.p4v.wzd.y8.z1hn.B1rs.F1rt",
"c1ru.de.hg.kv.wh7.x36.y8.z1x.Bm.Et.F1rv",
"c1rw.de.hg.kv.w1rx.xj6.y8.z1x.Bm.Et.F1ry",
"hg.kv.l2.pe.wyn.y8.z1x.Bm.Et.F1l",
"hg.kv.l2.wh7.y8.z1x.Bm.Et.F1rv",
"c1rz.i2.ki8.rq.w1s0.z1x.Bm.Et.Fa3",
"c1s1.he.k3.oe.w1ko.B1y.Fds",
"c1s2.i2.p2v.rq.wc7.B9.Fa3",
"c1rz.i2.ki8.pw.rq.w1s0.z1x.Bm.Et.Fa3",
"hg.kv.l2.ph.wh7.y8.z1x.Bm.Et.F1rv",
"hg.kv.l2.ph.wyn.y8.z1x.Bm.Et.F1l",
"c1rw.de.hg.kv.ph.w1rx.xj6.y8.z1x.Bm.Et.F1ry",
"c1ru.de.hg.kv.ph.wh7.x36.y8.z1x.Bm.Et.F1rv",
"c1ru.de.hg.kv.p3o.wh7.x36.y8.z1x.Bm.Et.F1rv",
"c1rw.de.hg.kv.p3o.w1rx.xj6.y8.z1x.Bm.Et.F1ry",
"hg.kv.l2.p3o.wh7.y8.z1x.Bm.Et.F1rv",
"c1rz.i2.ki8.p3o.rq.w1s0.z1x.Bm.Et.Fa3",
"hg.kv.l2.p4.wyn.y8.z1x.Bm.Et.F1l",
"c35.e2.i2.k38.l4k.oe.pgy.rq.w1s3.B1s4.Fa3",
"i2.ko.l2.oe.p1e.w1ko.B1s5.F1e4",
"c1s6.i2.ko.o4.p1e.w1ew.B1s5.E127.Fa7",
"c1s6.i2.ko.oe.p1e.w1ko.B1s5.Ea2.F1e4",
"c1s6.i2.k38.oe.pw.w1kq.B1s5.E47.F1s7",
"c1s6.i2.ko.o4.p1e.w1ew.B1s5.E5x.F1e4",
"c1s6.i2.ko.oe.p1e.w1ko.B1s5.E4k.Fa7",
"i2.k38.l2.oe.pw.w1kq.B1s5.En.F1s7",
"i2.ko.l2.o4.p1e.w1ew.B1s5.Eg.F1e4",
"hg.kv.l2.p1s8.wh7.y8.z1x.Bm.Et.F1rv",
"c1sf.hg.kdf.n4.oe.p5x.w1sg.x13i.B1sh.E47.F1si",
"c1sf.k1sj.l4r.n4.oe.p4v.w1sk.x13i.B13j.F4f",
"bg.c1sf.hg.k1gx.n4.oe.pg.w1sl.x13i.B1sm.En.F56",
"a13d.bh.c1sf.d4k.he.k13e.n4.og.p4.ri.w1sn.xx8.yk.z137.B1so.Eg",
"bg.c1sf.d4k.i2.k3w.n4.pg.w13a.x36.B13b.Eg.F13c",
"bg.c1sf.d4k.i2.k135.n4.pg.w13a.xsr.B13b.Eg.Fcr",
"a133.b5.c1sf.d4k.i2.k135.l33.n4.og.pg.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"bt.cqx.i2.k1q0.n4.pi9.ria.wib.z1sp.Et.Fb9",
"be.c1sf.hg.kv.l33.n4.oe.w1sq.x13i.y8.E3t.F1na",
"c1sr.i2.k68.l3t.n4.pg.rq.w1ss.B1st.E3t.F13v",
"be.c1sf.hg.k1gx.l33.n4.pe.w1su.x13i.B1sm.E4k.F1l",
"be.c1sf.hg.k53.l33.n4.p4.w1sv.x13i.B1sm.En.F1sw",
"b1k.c1sx.i2.krc.n4.p5x.rq.w1sy.A1k.B1sz.Et.F1t0",
"bg.c1sf.hg.k1gx.n4.pg.w1sl.x13i.B1sm.Ea2.F56",
"bh.c1t1.d4v.i2.kbf.n4.og.p1e.ri.w1t2.xi4.y8.z1t3.B1t4.F1t5",
"bg.c1sf.d4k.i2.k135.n4.pg.w1t6.x1t7.B13b.Eg.Fcr",
"a1t8.b5.c1sf.d4k.i2.k135.l33.n4.og.pg.ri.w1t9.x1ta.yk.z137.B14b.Eg.F139",
"bg.c1sf.d4k.i2.k3w.n4.pg.w1t6.x1tb.B13b.Eg.F13c",
"bg.c1sf.hg.k1gx.n4.oe.pg.w1tc.x1td.B1sm.En.F56",
"c1sf.hg.kdf.n4.oe.p5x.w1te.x1td.B1sh.E47.F1si",
"c1sf.k1sj.l4r.n4.oe.p4v.w1tf.x1td.B13j.F4f",
"a1tg.bh.c1sf.d4k.he.k13e.n4.og.p4.ri.w1th.x1ti.yk.z137.B1so.Eg",
"bt.cqx.i2.k1q0.n4.p1e.ria.wib.z1sp.Et.Fb9",
"bh.c1t1.d4v.i2.kbf.n4.og.p1e.ri.w1tj.x1tk.y8.z1t3.B1t4.F1t5",
"c1sr.i2.k68.l3t.n4.pg.rq.w1tl.x1tm.B1st.E3t.F13v",
"be.c1sf.hg.k53.l33.n4.p4.w1tn.x1td.B1sm.En.F1sw",
"be.c1sf.hg.k1gx.l33.n4.pe.w1to.x1td.B1sm.E4k.F1l",
"b1k.c1sx.i2.krc.n4.p5x.rq.w1tp.x1tm.A1k.B1sz.Et.F1t0",
"bg.c1sf.hg.k1gx.n4.pg.w1tc.x1td.B1sm.Ea2.F56",
"be.c1sf.hg.kv.l33.n4.oe.w1tq.x1td.y8.E3t.F1na",
"c1sf.k1sj.l4r.n4.oe.p4v.w1tr.x1ts.B13j.F4f",
"c1sf.hg.kdf.n4.oe.p5x.w1tt.x1ts.B1sh.E47.F1si",
"bg.c1sf.hg.k1gx.n4.oe.pg.w1tu.x1ts.B1sm.En.F56",
"a1tv.b5.c1sf.d4k.i2.k135.l33.n4.og.pg.ri.w1tw.x1tx.yk.z137.B14b.Eg.F139",
"bg.c1sf.d4k.i2.k135.n4.pg.w1ty.x1tz.B13b.Eg.Fcr",
"bg.c1sf.d4k.i2.k3w.n4.pg.w1ty.x1u0.B13b.Eg.F13c",
"a1u1.bh.c1sf.d4k.he.k13e.n4.og.p4.ri.w1u2.x1u3.yk.z137.B1so.Eg",
"be.c1sf.hg.kv.l33.n4.oe.w1u4.x1ts.y8.E3t.F1na",
"bt.cqx.i2.k1q0.n4.ph.ria.wib.z1sp.Et.Fb9",
"bg.c1sf.hg.k1gx.n4.pg.w1tu.x1ts.B1sm.Ea2.F56",
"be.c1sf.hg.k1gx.l33.n4.pe.w1u5.x1ts.B1sm.E4k.F1l",
"c1sr.i2.k68.l3t.n4.pg.rq.w1u6.x1u7.B1st.E3t.F13v",
"bh.c1t1.d4v.i2.kbf.n4.og.p1e.ri.w1u8.x1u9.y8.z1t3.B1t4.F1t5",
"b1k.c1sx.i2.krc.n4.p5x.rq.w1ua.x1u7.A1k.B1sz.Et.F1t0",
"be.c1sf.hg.k53.l33.n4.p4.w1ub.x1ts.B1sm.En.F1sw",
"c1uc.hg.k74.pw.w1ud.B1ue.E3t.Fe4",
"c1uc.he.kdy.ph.w1r2.B1ue.E3t",
"c1uc.i2.k5g.pw.rq.w1uf.Ee.Fb9",
"c1uc.hg.k74.ph.w1ug.B1ue.F1jz",
"c1uh.hg.kfl.l2a.n4.rq.w1ui.B1uj.En.F18g",
"c1uh.he.k1uk.l2a.n4.w1ul.z1s.B1um.F1un",
"c1uh.hg.k1uk.l2a.n4.w1qy.z1s.B1uj.E5v.F9i",
"c1uh.he.k1uk.l2a.n4.w1uo.z1s.B1uj.F18m",
"c1uh.he.k1uk.l2.n4.w1up.z1s.B1uj.E47",
"bt.c1oh.i2.k38.n4.pgy.rq.w1uq.B1qm.F1qn",
"b4v.c1ur.hg.k1q4.n4.oe.rq.w16e.y8.B1us.F1ut",
"b4v.c1ur.hg.k1q4.n4.oe.rq.w16e.y8.B1us.F1uu",
"c1v3.hg.kv.n4.p3o.r17x.w1v4.B1v5.F1v6",
"be.c1v3.hg.kto.n4.p3o.w1v7.B1v5.F1v8",
"bh.c1v3.hg.kv.l33.n4.p3o.rq.w1v9.B1v5.F1ip",
"bt.c1v3.hg.kl1.l33.n4.p3o.w1va.B1v5.F185",
"a14x.bg.c1vb.k6w.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B1vc.F1vd",
"a14x.b4v.c1vb.k6w.l1k.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"a1ic.b46.c1vb.he.k6w.l3t.n4.p4v.w1ve.x2z.A1k.B1vf.E33",
"a1ic.c1vb.he.k6w.l1k.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"bt.c1vg.hg.kbm.p4v.w1vh.B1vi.E3t.F1az",
"bt.c1vg.hg.kbm.p4v.w1vh.B1vi.E3t.F1i5",
"bt.c1vg.hg.kbm.p4v.w1vh.B1vi.E3t.F1j1",
"bg.c1vj.he.k53.pdz.w18d.x1vk.B18e.Fet",
"bt.c1vg.hg.kbm.p4v.ri.w16e.B1vi.E3t.F1eq",
"bh.c1vl.hg.kv.n4.w16c.B1vm.F1j1",
"bh.c1vl.he.k53.n4.w13x.B1vm",
"bh.c1vl.hg.kv.n4.w16c.B1vm.F154",
"bh.c1vl.he.kv.n4.w16c.B1vm.F1vn",
"bg.c1vo.hg.kv.n4.pg.rq.w1vp.B1vm.F1vq",
"bt.c1vr.hg.kv.n4.p3o.w16c.B1vs.E4k.F1vt",
"b25.c1vu.de.hg.k1h4.w1in.xiv.y8.B1vv.F1az",
"b25.c1vr.kv.n4.p3o.w1vw.B1vx.F1vy",
"b25.c1vz.i2.k38.n4.pgy.rq.w1w0.zc1.B1qm.Ee.Fa3",
"c1vr.hg.kv.n4.p3o.rq.w1w1.B1vx.E4.F1w2",
"be.c1wa.d4k.i2.k3w.p3o.w136.x36.B13b.E17y.Fcr",
"be.c1wa.hg.ksr.pg.w1wb.x1wc.B1wd.E3t.F1we",
"a1wf.be.c1wg.i2.k36.og.pe.ri.w1wh.x53.y4p.B1wi.Eg.F1wj",
"b4v.c1wa.d4k.i2.k3w.p1wk.rq.w17w.xsr.y4p.B13b.E6b.Fb9",
"add.b5.c1wa.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B1wl.E3t.F139",
"b4v.c1wa.d4k.i2.k3w.p5x.rq.w17w.x36.y4p.B13b.E6b.Fb9",
"a1gu.b5.c1wa.d4k.i2.k3w.l33.og.p13.ri.w1wm.xbf.yk.z137.B1wl.E3t.F139",
"be.c1wa.hg.ksr.p2v.w1wn.x1wc.B1wd.E3t.F1we",
"be.c1wa.d4k.i2.k3w.p13.w1wm.x1wo.B13b.E17y.Fcr",
"a1wf.be.c1wg.i2.k36.og.pg.ri.w1wp.x53.y4p.B1wi.Eg.F1wj",
"a60.b5.c1wa.d4k.i2.k3w.l33.og.py9.ri.w1wq.x1q4.yk.z137.B1wl.E3t.F139",
"be.c1wa.d4k.i2.k3w.py9.w1wq.x1wr.B13b.E17y.Fcr",
"b4v.c1wa.d4k.i2.k3w.p5d.rq.w17w.x36.y4p.B13b.E6b.Fb9",
"be.c1wa.hg.ksr.p4.w1wh.x1ws.B1wd.E3t.F1we",
"a1wt.be.c1wg.i2.k36.og.p2v.ri.w1wp.x1h4.y4p.B1wi.Eg.F1wj",
"c1wu.dg.i2.kdf.n4.p21.q2x.w57.xex.y8.B17o.F17p",
"c1wv.hg.k53.n4.oe.pe.w1ww.B1wx.E5v.F116",
"c1wv.hg.k53.n4.oe.pe.w1wy.B1wx.Fe1",
"c1wz.dg.i2.kff.n4.og.ri.w120.x1x0.B1x1.F2m",
"bt.c1fk.i2.k1x2.l2.n4.pgy.rq.B1fl.F1fm",
"a1x3.c1ln.f2.i2.l2.m4.p2.qbv.s4.v4.w11m.x1x4.yg4.B1x5.F1x6",
"a1x3.c1lq.f2.i2.l2.m4.p2.qbv.s4.v4.w11m.x1x4.yg4.B1x5.F1x7",
"a1x3.c35.f2.i2.l2.m4.p2.qbv.s4.v4.w11m.x1x4.yg4.B1x5.F1x8",
"de.k1xb.l2.m4.n4.pdz.q1xc.w120.x1iz.y8.Bn4.Fm5",
"c1xd.hg.kgc.m4.n4.pdz.wqy.Bn4.E25.F1xe",
"c8o.ko.l4k.m4.n4.pdz.w1xf.B1xg.E4.Fbz",
"hg.kgc.l2.m4.n4.pdz.w1xh.Bn4.F1jn",
"c1xi.de.k1xb.m4.n4.pdz.q1xc.w120.x1iz.y8.Bn4.Fm5",
"de.k1xb.l2.m4.n4.og.pdz.ri.w1xj.x1iz.y8.z1xk.Bn4.F2m",
"c1xd.hg.kgc.m4.n4.pdz.wqy.Bn4.E4.F1jn",
"c8o.hg.kfv.l25.m4.n4.pdz.w1xl.E4.F2k",
"c1xi.de.k1xb.m4.n4.og.pdz.ri.w1xj.x1iz.y8.z1xk.Bn4.F2m",
"c1xm.hg.kdy.n4.q1p1.rq.w1q9.x18k.B1y.F18g",
"c1xm.hg.kdy.n4.q6x.rq.w1q9.x18k.B1y.F18g",
"c1du.i2.k3.l25.m4.n4.oe.p21.w1xn.y8.B1xo.E2v.F139",
"c1xp.i2.m4.n4.p4v.rq.w4x.B18.E46.F1xq",
"c8o.i2.l2.m4.n4.pg.rq.w1xr.Bfq.Ey9.F1xs",
"i2.l2.m4.n4.pg.rq.w1xt.Ea.F1db",
"c1xu.i2.m4.n4.p4v.rq.w4x.Bfq.E5t.F1ad",
"c1xv.i2.m4.n4.p4v.rq.w4x.Bfq.E5t.F1ad",
"c1xw.i2.k3.l25.m4.n4.oe.p21.w1xn.y8.B1xo.E2v.F139",
"c8o.i2.l2.m4.n4.pe.rq.w12d.z1xx.Bfq.Ey9.F1xy",
"c1xz.i2.l2i.m4.n4.p4v.rq.w4x.Bfq.E46.F1xq",
"c1y0.i2.k5b.l1k.n4.p4.r4p.w1y1.Bfq.E1y2.F1y3",
"c1xw.i2.k3.m4.n4.oe.p4v.w1y4.y8.z1x.B1xo.Er7.F139",
"c1e1.i2.k3.m4.oe.p21.qqj.w1y5.y8.B1y6.F11",
"c1y0.i2.k5b.l2.m4.n4.p4.r1y7.w1y1.Bfq.E1an.F1y3",
"c1du.i2.k3.m4.n4.oe.p4v.w1y4.y8.z1x.B1xo.Er7.F139",
"c1i0.i2.k3.m4.oe.p4v.w1y4.y8.z1x.B1xo.F5a",
"c1y8.i2.l2.m4.n4.p4v.rq.w1y9.B1ya.E4v.F1ad",
"c35.i2.k5b.m4.n4.p4v.r1yb.w1yc.Bfq.E1yd.F1y3",
"c1du.i2.k3.m4.oe.p4v.w1y4.y8.z1x.B1xo.Er7.F5a",
"c1xw.i2.k3.m4.n4.oe.p21.qqj.w1y5.y8.B1y6.Er7.F11",
"c8o.i2.l2.m4.n4.p4v.rq.z1ye.B18.E1yf.Fa3",
"be.c1yk.hg.k1gx.l25.oe.pe.w1yl.x13i.y8.B1ym.Ea2.F1yn",
"c1yk.hg.k1gx.pg.w13h.x13i.B1yo.En.F1r7",
"c1yp.i2.k3.l33.pg.rq.w1ss.z120.B1yq.E3t.F13v",
"be.c1yk.k1gx.pg.w1yl.x13i.B1yr.Ea2.F1f8",
"be.c1yk.hg.k1gx.pg.w1ys.x13i.B1yr.E47.F154",
"c1yt.hg.k74.oe.w16e.y8.z1hn.B1yu.F1uu",
"bg.c1yv.d4k.i2.k135.pg.w13a.xsr.B13b.Eg.Fcr",
"bg.c1yv.d4k.i2.k3w.pg.w13a.x36.B13b.Eg.F13c",
"a13d.b5.c1yv.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"bt.c1yp.hg.kdf.oe.p5x.w1sg.x13i.B1yw.E47.F154",
"b4v.c1yk.hg.k1gx.l33.oe.pg.w13h.x13i.B1yo.En.F1r7",
"c1yx.k1sj.l33.oe.p4v.w1sk.x13i.B13j.F4f",
"a133.b5.c1yv.d4k.i2.k135.l33.og.pg.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"bg.c1yv.d4k.i2.k135.pg.w1yy.x1yz.B13b.Eg.Fcr",
"bg.c1yv.d4k.i2.k3w.pg.w1yy.x1z0.B13b.Eg.F13c",
"c1yx.k1sj.l33.oe.p4v.w1z1.x1z2.B13j.F4f",
"b4v.c1yk.hg.k1gx.l33.oe.pg.w1z3.x1z2.B1yo.En.F1r7",
"bt.c1yp.hg.kdf.oe.p5x.w1z4.x1z2.B1yw.E47.F154",
"a1z5.b5.c1yv.d4k.i2.k135.l33.og.pg.ri.w1z6.x1z7.yk.z137.B14b.Eg.F139",
"a1z8.b5.c1yv.d4k.he.k13e.l33.og.p4.ri.w1z6.x1z9.yk.z137.B16k.Eg",
"c1yt.hg.k74.oe.w1za.x1zb.y8.z1hn.B1yu.F1uu",
"be.c1yk.hg.k1gx.l25.oe.pe.w1zc.x1z2.y8.B1ym.Ea2.F1yn",
"be.c1yk.k1gx.pg.w1zc.x1z2.B1yr.Ea2.F1f8",
"be.c1yk.hg.k1gx.pg.w1zd.x1z2.B1yr.E47.F154",
"c1yk.hg.k1gx.pg.w1z3.x1z2.B1yo.En.F1r7",
"c1yp.i2.k3.l33.pg.rq.w1ze.x1zb.z120.B1yq.E3t.F13v",
"c1yt.hg.k74.oe.w1zf.x1zg.y8.z1hn.B1yu.F1uu",
"be.c1yk.hg.k1gx.l25.oe.pe.w1zh.x1zi.y8.B1ym.Ea2.F1yn",
"be.c1yk.k1gx.pg.w1zh.x1zi.B1yr.Ea2.F1f8",
"c1yk.hg.k1gx.pg.w1zj.x1zi.B1yo.En.F1r7",
"be.c1yk.hg.k1gx.pg.w1zk.x1zi.B1yr.E47.F154",
"c1yp.i2.k3.l33.pg.rq.w1zl.x1zg.z120.B1yq.E3t.F13v",
"bg.c1yv.d4k.i2.k135.pg.w1zm.x1zn.B13b.Eg.Fcr",
"a1zo.b5.c1yv.d4k.i2.k135.l33.og.pg.ri.w1zp.x1zq.yk.z137.B14b.Eg.F139",
"c1yx.k1sj.l33.oe.p4v.w1zr.x1zi.B13j.F4f",
"b4v.c1yk.hg.k1gx.l33.oe.pg.w1zj.x1zi.B1yo.En.F1r7",
"bt.c1yp.hg.kdf.oe.p5x.w1zs.x1zi.B1yw.E47.F154",
"bg.c1yv.d4k.i2.k3w.pg.w1zm.x1zt.B13b.Eg.F13c",
"a1zu.b5.c1yv.d4k.he.k13e.l33.og.p4.ri.w1zp.x1zv.yk.z137.B16k.Eg",
"asm.c1zw.e4v.k3.qx.w1rx.xcw.y6x.B1zx.E4v.F1z",
"c1zy.he.p1e.wb2.z120.B1zx.E4v",
"asm.c1zy.e4v.k3.p1e.qx.w1zz.xk.yg2.B1zx.E4v.F200",
"hg.kgc.l2.p1e.w201.B1zx.E4v.Fe4",
"asm.e4v.k3.l2.qx.w1rx.xcw.y6x.B1zx.E4v.F1z",
"c1zy.hg.kgc.p1e.wc7.B1zx.E4v.F1pk",
"c202.i2.kfv.pw.w4x.x1r.z6e.B203.E4.F204",
"c205.i2.k38.p1e.rq.wc7.z206.B18.Ee.Fa3",
"c207.hg.i2.kfv.oe.pw.w1es.B1y.E5v.F2k",
"kfv.l2.oe.pw.w1eu.B1y.F1e4",
"hg.kfv.l2.oe.pw.w1eu.B1y.En.F1l",
"c208.kx8.ph.w1ew.B1y.F209",
"c20a.hg.kfv.oe.pw.w20b.B20c.Ea2.F14",
"c20d.i2.kfj.og.pw.ri.wcf.x1r.y8.z4x.B20e.F20f",
"h4.kx8.l2.ph.w1ew.B1y.F1e2",
"c20g.hg.kx8.ph.wb2.z3q.B1y.F20h",
"c1zy.he.ph.wb2.z120.B1zx.E4v",
"asm.c1zy.e4v.k3.ph.qx.w1zz.xk.yg2.B1zx.E4v.F200",
"c1zy.hg.kgc.ph.wc7.B1zx.E4v.F1pk",
"hg.kgc.l2.ph.w201.B1zx.E4v.Fe4",
"c20i.he.ph.w20j.B20k",
"i2.kj6.l2.pg.w20j.B20k.Er7.Fyd",
"c20i.i2.ph.w1ew.B20k.F1df",
"c205.i2.k38.p1e.rq.w6j.z206.B18.Ee.Fa3",
"c20i.i2.ph.w1ew.B20k.En.Fzv",
"c20p.he.kfl.p4n.wc7.zcf.B20q.E4v",
"asm.c20p.dg.e4v.hg.kfl.p4n.qx.wcf.xk.yi.B20q.E4v.F1z",
"c20p.hg.kfv.p4n.rq.w20r.z4x.B20q.E4v.F20s",
"c20p.hg.kfj.p4n.wdl.B20q.E4v.F73",
"asm.c20p.dg.e4v.hg.kfl.p4n.w4x.xk.yi.B20q.E4v.F1ry",
"c20t.i2.knq.oe.pw.w20u.Bee.F20v",
"bg.c20w.de.i2.k29.o4.pw.ri.w20x.x163.z20y.B20z.F210",
"bg.c211.hg.kfj.n4.p2v.zcf.B212.E21.F20h",
"bg.c213.hg.kfj.n4.p2v.w1kc.B212.E21.F214",
"ao3.bg.c215.hg.n4.p2v.rq.w1k6.zcf.B212.E21.F216",
"bg.c211.hg.n4.p2v.wyb.B217.E21.F9i",
"asm.bg.c1vg.e4v.hg.k3.n4.p2v.q188.wcf.xcw.ymr.B212.E21.F218",
"asm.bg.c1vg.e4v.hg.k3.n4.p2v.qjr.wcf.xcw.ymr.B212.E21.F1z",
"bg.c211.hg.kfj.n4.p2v.rq.w219.zcf.B212.E21.F21a",
"bg.c213.hg.kfj.p21.w1kc.B212.E21.F214",
"bg.c211.hg.kfj.p21.zcf.B212.E21.F20h",
"bg.c211.hg.wyb.B217.E21.F9i",
"asm.bg.c1vg.e4v.hg.k3.p21.q188.wcf.xcw.ymr.B212.E21.F218",
"ao3.bg.c215.hg.p21.rq.w1k6.zcf.B212.E21.F216",
"bg.c211.hg.kfj.rq.w219.zcf.B212.E21.F21a",
"asm.bg.c1vg.e4v.hg.k3.p21.qjr.wcf.xcw.ymr.B212.E21.F1z",
"c21b.i2.n4.oe.ph.w1ew.B12.E25.F21c",
"c21b.i2.n4.oe.ph.w1ew.B12.F21d",
"c21e.hg.ko.rq.w21f.B9.E4v.Fa3",
"c21e.hg.kdy.w21g.B129.E4v.F1az",
"hg.kdy.l2.w4x.B21h.E4v.F21i",
"c21e.he.kdy.w1qc.zn9.B129.E4v.Fj8",
"c21e.hg.kdy.ph.w21g.B129.E4v.F1az",
"c21j.et.hg.k5b.l2.n4.oe.p4v.wyk.z6e.B18.E1j.Fyl",
"bg.c21k.i2.k6w.n4.p1k.wyn.z6e.Bee.E1g.Fyp",
"bg.c21l.i2.k6w.la2.n4.pg.wyb.z6e.Bee.E4.Fyd",
"cy4.k6w.n4.oe.pe.q2x.wyf.y8.z6e.Bee.E5d.F11",
"bg.c21m.i2.k3.n4.pg.wyh.Bee.Eg.Fyi",
"c21n.k6w.n4.oe.pe.q2x.wy5.y8.z6e.Bee.E5d.Fyt",
"c21o.k6w.n4.p4.wxz.z6e.Bm.Ey0.Fy1",
"bg.c21p.i2.k6w.n4.oe.p2a.wy3.y8.z6e.Bee.E13.Ftq",
"asm.c21e.e4v.hg.k3.ph.q188.w19e.xil.ygp.B9.E4v.F1z",
"c213.h4.k38.pw.w6j.B9.Ea2.F1e2",
"i2.kgc.l2.oe.p4n.w1ew.B9.F21q",
"c213.h4.k38.oe.pw.w69.B9.Ea2.F1e2",
"c213.i2.kgc.oe.p4n.w1es.B9.En.F21r",
"c213.h4.knq.pw.w1ew.B9.Ea2.F1f8",
"c213.i2.kgc.oe.p4n.w1ko.B9.Ea2.F21d",
"bg.c21s.i2.kj6.n4.oe.p4b.qmr.w69.B21t.F12c",
"c21e.he.kdy.pw.w1qc.zn9.B129.E4v.Fj8",
"hg.kdy.l2.ph.w4x.B21h.E4v.F21i",
"asm.c21e.e4v.k3.l25.ph.q188.w1ag.xil.ygp.B9.E4v.F21u",
"bg.c21s.i2.kj6.n4.oe.p4b.q21v.w69.B21t.F12c",
"c21e.hg.ko.ph.rq.w21f.B9.E4v.Fa3",
"c21y.kdy.n4.oe.p4v.q21z.r18i.w220.x18k.y8.B1y.En.Fcy",
"c221.d4.i2.k53.p4n.qmr.w222.x29.y8.B223.F1z",
"c224.kdy.n4.pvi.r18i.w1g1.x18k.B1y.Fa7",
"c224.kdy.n4.pvi.r18i.w1g1.x18k.B1y.F1s7",
"be.c225.hg.kx8.l2i.pe.w226.B227.F1r7",
"be.c225.ko.l2i.pe.w1hv.B227.Ea2.F228",
"be.c229.dg.i2.k70.pe.w22a.x2z.y8.B22b.E12v.Fv0",
"dg.i2.k70.l2.pe.w22a.x2z.y8.B22b.E12v.Fv0",
"c22c.de.i2.k70.p4n.w22d.x22e.y8.B22f.F17p",
"de.i2.k70.lh3.p4n.rq.w1fr.x22e.y8.B22f.F22g",
"be.c225.hg.kfv.l2i.pe.w16e.B227.En.Fe4",
"be.hg.k22h.l25.pe.w22i.Bx0.Er7.F1ai",
"bg.c22c.de.i2.k70.p4n.rq.w1fr.x22e.y8.B22f.F22g",
"de.i2.k70.lh3.p4n.w22d.x22e.y8.B22f.F17p",
"he.kj6.l25.n4.pe.s4.v4.z6e.B22j.E4r.Fwg",
"c22k.de.p1e.q22l.w19n.x1iz.y8.z6e.B22m.F1z",
"c22n.hg.k3.n4.s4.v4.w4x.z6e.B22j.E4.F1ry",
"hg.k3.l25.n4.s4.v4.w4x.z6e.B22j.E4.F1ry",
"c22o.de.hg.p1e.w22p.x1iz.y8.z6e.B22m.F1az",
"c22n.he.kj6.n4.pe.s4.v4.z6e.B22j.E4r.Fwg",
"c22q.he.k3.n4.og.ph.ri.s4.w22r.zkl.B22j",
"c22q.he.k3.n4.oe.p21.s4.wdl.z6e.B22j.Ea2",
"c22s.he.k3.l1j.n4.oe.p21.s4.wdl.z6e.B22j.Ea2.Fvs",
"he.k3.l2.n4.oe.p21.s4.wdl.z6e.B22j.Ea2.Fj8",
"hg.k9n.l2.n4.oe.p4v.s4.wdl.z6e.B22j.Eg.F14",
"c22s.hg.k3.l1j.n4.oe.p4n.s4.wdl.z6e.B22j.Ea2.F14",
"c22n.kk.n4.oe.ph.s4.wdl.z6e.B22j.Ea2.F1lx",
"kk.l2.n4.oe.p4n.s4.wdl.z6e.B22j.En.F1lx",
"c22t.he.k3.n4.oe.p21.s4.wdl.z6e.B22j.Ea2.F22u",
"c22y.he.k22z.l2i.m4.oe.pdk.w230.y8.B231.E1wk.Fuj",
"c22y.he.k3.l2i.m4.pnh.wc7.B232.E62.F233",
"c22y.hg.k3.l25.m4.pgy.w234.y8.Bfq.En.Fka",
"c22y.hg.k3.m4.oe.p21.w235.y8.Bfq.Ee.F3m",
"he.l2.m4.oe.pdk.y8.B9.E1i.Fuj",
"k3.l2.m4.p4v.w236.y8.Bfq.Ea2.F66",
"c1np.d4.k36.l25.n4.p4v.qjr.w237.x1og.A4k.B1he.F238",
"c1np.he.k6w.n4.pg.rq.w1eg.x2z.A4b.B239",
"add.c1np.k6w.n4.o4.p2v.rq.w1eg.x2z.zcf.A4b.B23a.F11g",
"a23b.bg.c1np.k23c.n4.pg.rq.w1h9.x1h1.A4b.B1ha.Fcr",
"be.c1np.d4.k36.n4.og.p4v.ri.w237.x1og.A2a.B1he.F23d",
"add.bg.c1np.k6w.n4.pg.rq.w1h9.x1h1.A4b.B1ha.Fcr",
"a1h7.c1np.k6w.n4.o4.p2v.rq.w1eg.x2z.zcf.A4b.B23a.F11g",
"add.b5.c23e.d4k.i2.k3w.l33.n4.og.p3o.ri.w23f.x23.yk.z137.A2a.B14b.Eg.F139",
"a13d.b5.c23e.d4k.he.k13e.l33.n4.og.p4.ri.w23f.xx8.yk.z137.A2a.B16k.Eg",
"be.c23e.d4k.i2.k3w.n4.p3o.w23f.x36.A2a.B13b.Eg.Fcr",
"bt.c23g.i2.k9n.n4.oe.p25.rgp.w23h.B23i.F23j",
"bh.c23k.d2v.i2.kdf.n4.rq.w23l.x16h.y1q.B16i.E4.Fb9",
"bt.c23m.hg.kv.n4.w23n.B23o.Ee.F1pk",
"be.c23e.d4k.i2.k3w.n4.p3o.w23f.x36.A2a.B13b.Eg.F13c",
"add.c23p.d4.et.k53.p21.qx.w2y.xsr.yk.B23q.F1z",
"add.c23p.d4.et.hg.k53.p21.wkh.xsr.yk.B23q.F1az",
"add.c23r.d4.et.hg.k53.l25.ph.w1gb.xsr.yk.B23s.Fog",
"hg.l2.n4.ph.w23t.B23u.Eg.F9i",
"he.l2.n4.o4.ph.rq.w1qc.z1zz.B23v.Eg.Fj8",
"c23w.he.n4.o4.ph.rq.w1qc.z1zz.B23x.Eg.Fj8",
"c23y.dg.i2.k3.n4.og.pw.ri.w23z.x1w.z240.B241.F2m",
"czg.kn8.n4.pxo.qef.wn9.x9n.yk.Bna.E33.Fu",
"dg.i2.k3.l25.n4.og.pw.ri.w242.x1w.z240.B241.F2m",
"kn8.l2.n4.pxo.qef.wn9.x9n.yk.Bna.E33.Fu",
"c1rw.ee.i2.k3.n4.oe.rq.w243.B244.F1qh",
"he.k3.l2.n4.oe.w1ew.B245.F1h",
"be.dg.i2.kdf.l2.n4.pe.qef.rq.wkh.x130.y131.B132.F1z",
"be.c246.dg.i2.kdf.n4.pe.qef.rq.wkh.x130.y131.B132.F1z",
"c247.hg.n4.p4v.w248.B249.F1pk",
"he.kj6.l2.n4.pg.rq.w1eg.x2z.B1eh",
"k53.l1k.n4.r18i.w24a.xfv.y8.A25.B1y.E4k.F66",
"c8o.dg.i2.k9n.n4.ph.rq.w24b.x24c.y8.B24d.Eg.Fa3",
"c24e.k53.n4.pg.r18i.w24f.xfv.y8.A25.B9.En.F66",
"c24g.k53.n4.p4.rq.w24h.xfv.y8.A25.B24i.Eol.F24j",
"c24k.k53.l1k.n4.p4.rq.w24h.xfv.y8.A25.B24l.E3t.F24j",
"c1fk.dg.i2.k9n.n4.ph.rjr.w24m.x24c.y8.B24d.Eg.F1z",
"c24n.dg.i2.k9n.n4.ph.rjr.w24m.x24c.y8.B24d.Eg.F1z",
"c24o.k53.l1k.n4.pg.r18i.w24f.xfv.y8.A25.Bf1.E33.F66",
"be.c1du.k3.l1k.n4.p2v.w11x.x18k.Ac.B24p.Eg.F19h",
"be.c24e.k3.n4.pg.w1k6.x18k.Ac.B24q.E13.F19h",
"k53.l6c.n4.p21.qer.w24r.x18k.A25.B1y.E24s.F24t",
"c24u.k53.l33.n4.p21.qer.w24v.x18k.A25.B1y.E24s.F24w",
"c1xp.k53.l2.n4.oe.r18i.w24v.x18k.y8.Ac.B24x.E24y.F1e7",
"c24z.k53.l25.n4.oe.p3o.r18i.w24v.x18k.y8.Ac.B1y.E24y.F1e7",
"c8o.dg.i2.n4.p2v.rq.w250.y8.B24d.Eg.Fa3",
"c251.k53.l2.n4.p21.qer.w1es.x18k.A25.B252.Eol.F24t",
"b5.c253.i2.kdf.rq.w254.x1q4.y8.B1q5.Eg.Fb9",
"c255.i2.k3.l3t.pe.rq.w13t.z120.B1yq.E33.F13v",
"bh.c256.i2.k36.pg.rq.w257.B258.F259",
"bh.c256.i2.k36.pg.w25a.B258.F4c",
"bw.c25b.hg.k36.oe.pg.w25c.y8.B258.F15i",
"b5.c25d.i2.kdf.rq.w254.x1q4.y8.B25e.Eg.Fb9",
"add.b5.c25f.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A2a.B14b.Eg.F139",
"bt.c25g.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.F13c",
"bt.c25g.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.Fcr",
"c25h.k3w.l33.oe.p1bl.w13k.x13i.B13j.En.F4f",
"c25i.gk.he.i2.ksr.oe.pe.w25j.x13i.B16n.E47",
"a13d.b5.c25g.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A2a.B16k.Eg",
"c255.i2.k3.l3t.pe.rq.w25k.x25l.z120.B1yq.E33.F13v",
"bw.c25b.hg.k36.oe.pg.w25m.x25l.y8.B258.F15i",
"bh.c256.i2.k36.pg.w25n.x25l.B258.F4c",
"bh.c256.i2.k36.pg.rq.w25o.x25l.B258.F259",
"b5.c25d.i2.kdf.rq.w25p.x25q.y8.B25e.Eg.Fb9",
"b5.c253.i2.kdf.rq.w25p.x25q.y8.B1q5.Eg.Fb9",
"a25r.b5.c25f.d4k.i2.k3w.l33.og.p3o.ri.w25s.x25t.yk.z137.A2a.B14b.Eg.F139",
"c25h.k3w.l33.oe.p1bl.w25u.x25v.B13j.En.F4f",
"c25i.gk.he.i2.ksr.oe.pe.w25w.x25v.B16n.E47",
"a25x.b5.c25g.d4k.he.k13e.l33.og.p4.ri.w25s.x25y.yk.z137.A2a.B16k.Eg",
"bt.c25g.d4k.i2.k3w.p3o.w25z.x260.A2a.B13b.Eg.Fcr",
"bt.c25g.d4k.i2.k3w.p3o.w25z.x260.A2a.B13b.Eg.F13c",
"b5.c25d.i2.kdf.rq.w261.x262.y8.B25e.Eg.Fb9",
"b5.c253.i2.kdf.rq.w261.x262.y8.B1q5.Eg.Fb9",
"c255.i2.k3.l3t.pe.rq.w263.x264.z120.B1yq.E33.F13v",
"bw.c25b.hg.k36.oe.pg.w265.x264.y8.B258.F15i",
"bh.c256.i2.k36.pg.w266.x264.B258.F4c",
"bh.c256.i2.k36.pg.rq.w267.x264.B258.F259",
"bt.c25g.d4k.i2.k3w.p3o.w268.x269.A2a.B13b.Eg.F13c",
"a26a.b5.c25g.d4k.he.k13e.l33.og.p4.ri.w26b.x26c.yk.z137.A2a.B16k.Eg",
"c25i.gk.he.i2.ksr.oe.pe.w26d.x26e.B16n.E47",
"c25h.k3w.l33.oe.p1bl.w26f.x26e.B13j.En.F4f",
"a26g.b5.c25f.d4k.i2.k3w.l33.og.p3o.ri.w26b.x26h.yk.z137.A2a.B14b.Eg.F139",
"bt.c25g.d4k.i2.k3w.p3o.w268.x269.A2a.B13b.Eg.Fcr",
"c26i.he.k5b.n4.pe.wc7.B26j.Eg",
"c26k.k53.l2a.n4.oe.pe.q26l.w1ww.B1wx.E5v.F111",
"c26k.k53.n4.oe.p4v.q26l.w1ww.B1wx.Ea2.F24t",
"k53.l2.n4.oe.p4v.q26l.w1ww.B1wx.F24t",
"bg.c8o.d4.i2.k1o.n4.rq.w1fy.x3e.A2a.B26m.Fa3",
"c8o.hg.ph.r6.w26n.B9.Et.F26o",
"c8o.gk.i2.kfv.oe.p1e.w26p.B26q.Er7.F1dj",
"c8o.gk.hg.i2.kfv.oe.p1e.w26p.B26q.F14",
"asm.c8o.d4.e4v.hg.k3.w26r.xk.y26s.B26t.F1az",
"asm.c8o.d4.e4v.k3.q22l.wcf.xk.y26s.B26t.F1z",
"c8o.hg.k26u.oe.pe.w26v.x5b.B26w.F3m",
"c8o.dg.hg.kdf.p5t.rbv.w19e.x26x.B26y.F26z",
"c8o.dg.i2.kdf.pg.qx.rbv.w1ag.x26x.B26y.F1z",
"c8o.dg.hg.kdf.p270.rbv.w19e.x26x.B26y.F26z",
"i2.k5b.l2.oe.ph.qmr.w271.B272.F24w",
"c8o.he.kj6.l2.m4.pe.w273.x3.B274",
"c8o.dg.hg.kdf.p2v.rbv.w19e.x26x.B26y.F26z",
"asd.c8o.e4v.i2.k36.ph.qx.wcf.xj6.ygp.B275.F1z",
"asd.c8o.e4v.i2.k36.ph.rbv.wcf.xj6.ygp.B275.F276",
"c279.g1q.i2.k5b.n4.ph.w27a.xq.A25.B27b.Ewm.Ftq",
"c27c.hg.k5b.n4.oe.p1e.q6.rml.w27d.ygk.A25.B27e.E24s.F13l",
"c27c.k3.l2.n4.oe.pw.qef.w27f.y8.A25.B27g.Eol.F27h",
"i2.k5b.l2.m4.n4.p1k.rq.w4x.Bkn.Ee.F27i",
"b2a.c8o.hg.k5b.w27j.z1x.B27k.Ea2.F27l",
"c8o.i2.k3.m4.pg.rq.w1y9.Bee.E27m.F27n",
"b2a.c8o.hg.k5b.l2i.pg.w27o.z1x.B27k.F27p",
"b2a.c8o.d4.hg.k5b.ph.q6.w12b.xce.y8.B27k.E4.F19y",
"c8o.i2.m4.pg.rq.w1pd.B27q.Et.F27r",
"b2a.c8o.k5b.pg.w27j.z1x.B27k.E4k.F27s",
"b2a.c8o.hg.k5b.pe.w27o.z1x.B27k.En.F27t",
"b2a.c8o.d4.he.k5b.q6.w3q.x6w.y8.B27k.F27u",
"c27v.hg.k27w.n4.pg.w27x.xql.B1rn.F1we",
"c27y.he.kdf.n4.w27x.x36.A25.B1rm.Fet",
"c27z.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c8o.dg.hg.kdy.p21.r18i.w280.x281.y8.B1y.En.F19y",
"c8o.he.kdy.n4.pvi.r18i.w282.x18k.B1y",
"c8o.dg.ko.p1e.r18i.w283.x18k.y8.z284.B1y.E2v.Fj2",
"be.c285.dg.i2.k286.ph.rq.w287.z288.B132.Eg.Fb9",
"be.c285.dg.i2.k289.ph.w1pj.B132.Eg.F28a",
"be.c285.dg.i2.k286.p4n.rq.w287.z288.B132.Eg.Fb9",
"be.c285.dg.i2.k289.w1pj.B132.Eg.F28a",
"be.c285.dg.i2.k286.rq.w287.z288.B132.Eg.Fb9",
"be.c285.dg.i2.k289.pe.w1pj.B132.Eg.F28a",
"be.c28b.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"be.c285.dg.i2.k286.n4.ph.rq.w287.z288.B132.Eg.Fb9",
"be.c285.dg.i2.k286.n4.ph.rq.w287.z288.B132.Ee.Fb9",
"c8o.he.n4.p4.rq.xq.F28c",
"c8o.hg.n4.p4.rq.xq.F28d",
"c8o.n4.p4.rq.xq.F28e",
"c8o.hg.n4.p4.rq.xq.F28f",
"c8o.hg.n4.p4.rq.xq.F28g",
"c8o.he.n4.p4.rq.xq.F28h",
"c8o.hg.n4.p4.rq.xq.F28i",
"c8o.n4.p4.rq.xq.F28j",
"c8o.he.n4.p4.rq.xq.F28k",
"c8o.he.n4.p4.rq.xq.F28l",
"c8o.hg.n4.p4.rq.xq.F28m",
"c8o.hg.n4.p4.rq.xq.F98",
"c8o.hg.n4.p4.rq.xq.F28n",
"c8o.hg.n4.p4.rq.xq.F28o",
"c8o.hg.n4.p4.rq.xq.F28p",
"c8o.he.n4.p4.rq.xq.F28q",
"c8o.he.n4.p4.rq.xq.F28r",
"c8o.he.n4.p4.rq.xq.F28s",
"c8o.hg.n4.p4.rq.xq.F28t",
"c8o.he.n4.p4.rq.xq.F28u",
"bg.c28v.i2.k5b.pg.qqh.w13p.zrj.B28w.E33.Fa7",
"bh.c28x.d4.i2.k5b.p1qt.rq.w28y.xsr.y8.B28z.E4v.F160",
"c290.he.kdf.w291.z1x.B292.Et.F293",
"c294.i2.k3.p21.q295.wn9.x9n.y8.z1x.B1y.Et.F1z",
"c294.he.kdf.w291.z1x.B292.Et.F293",
"c296.i2.k3.p21.q295.wn9.x9n.y8.z1x.B1y.Et.F1z",
"c294.i2.k297.pw.rq.w298.z1x.B292.Et.Fa3",
"c299.i2.kdf.oe.p21.q29a.w29b.yk.B29c.F11",
"b4v.c294.hg.kdf.l2.w29d.z1x.B292.Fv4",
"c1lm.i2.kdf.oe.p21.q29e.w29b.yk.B29c.F11",
"c29f.d3o.ki8.n4.p1e.w29g.xq.y8.zc1.B29h.E4.Fj2",
"be.c29f.de.hg.k7r.n4.ph.wkh.xq.zh8.B29i.E4.F29j",
"be.c29f.de.k38.n4.pw.rgp.w29k.xq.B29i.E4.F29l",
"a13d.c29m.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A1k.B1bq.Eg",
"be.c29m.d4k.i2.k3w.p3o.w13a.x36.A1k.B13b.Eg.F13c",
"be.c29n.k3w.l33.oe.p1bl.w13k.x13i.B13j.En.F4f",
"c29o.k36.oe.pe.w168.x13i.B16n.E47.Fyl",
"c29p.d3o.k1bf.pi0.rbv.wkh.x29q.y1r.B1bi.E4.F29r",
"add.b5.c29m.d4k.hg.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A1k.B29s.Eg.Fak",
"be.c29m.d4k.i2.k3w.p3o.w13a.x36.A1k.B13b.Eg.Fcr",
"bt.c29t.hg.k1u.p3o.rq.w29u.E4.F29v",
"c29w.i2.p46.rq.w29x.A1j.B29y.Et.F29z",
"c29w.i2.p46.rq.w2a0.A4k.B29y.Et.Fhf",
"c2a1.i2.k3.l33.pe.rq.w13t.z120.B16b.E33.F13v",
"bt.c29t.hg.k1u.p3o.rq.w29u.E4.F2a2",
"c29w.i2.p46.rq.w2a3.x2a4.A4k.B29y.Et.Fhf",
"c29w.i2.p46.rq.w2a5.x2a4.A1j.B29y.Et.F29z",
"c2a1.i2.k3.l33.pe.rq.w2a6.x2a4.z120.B16b.E33.F13v",
"bt.c29t.hg.k1u.p13.rq.w2a7.x2a4.E4.F29v",
"bt.c29t.hg.k1u.p13.rq.w2a7.x2a4.E4.F2a2",
"a2a8.c29m.d4k.he.k13e.l33.og.pc.ri.w2a9.x2aa.yk.z137.A1k.B1bq.Eg",
"be.c29m.d4k.i2.k3w.p9e.w2ab.x2ac.A1k.B13b.Eg.F13c",
"a2ad.b5.c29m.d4k.hg.i2.k3w.l33.og.p9e.ri.w2a9.x2ae.yk.z137.A1k.B29s.Eg.Fak",
"be.c29n.k3w.l33.oe.p13.w2af.x2ag.B13j.En.F4f",
"c29o.k36.oe.pg.w2af.x2ag.B16n.E47.Fyl",
"c29p.d3o.k1bf.p4v.rbv.w2ah.x2ai.y1r.B1bi.E4.F29r",
"be.c29m.d4k.i2.k3w.p9e.w2ab.x2ac.A1k.B13b.Eg.Fcr",
"c29p.d3o.k1bf.p3o.rbv.w2aj.x2ak.y1r.B1bi.E4.F29r",
"be.c29m.d4k.i2.k3w.p5t.w2al.x2am.A1k.B13b.Eg.F13c",
"a2an.b5.c29m.d4k.hg.i2.k3w.l33.og.p5t.ri.w2ao.x2ap.yk.z137.A1k.B29s.Eg.Fak",
"be.c29n.k3w.l33.oe.p5t.w2aq.x2ar.B13j.En.F4f",
"c29o.k36.oe.py9.w2aq.x2ar.B16n.E47.Fyl",
"be.c29m.d4k.i2.k3w.p5t.w2al.x2am.A1k.B13b.Eg.Fcr",
"a2as.c29m.d4k.he.k13e.l33.og.p25.ri.w2ao.x2at.yk.z137.A1k.B1bq.Eg",
"bt.c29t.hg.k1u.pa.rq.w2au.x2av.E4.F29v",
"c29w.i2.p46.rq.w2aw.x2av.A1j.B29y.Et.F29z",
"c29w.i2.p46.rq.w2ax.x2av.A4k.B29y.Et.Fhf",
"c2a1.i2.k3.l33.pe.rq.w2ay.x2av.z120.B16b.E33.F13v",
"bt.c29t.hg.k1u.p5t.rq.w2au.x2av.E4.F2a2",
"ciz.kj6.n4.p2v.rq.w1qe.x2z.zcf.A25.B2az.F1vy",
"c2b0.d2v.hg.k36.n4.p6q.w19n.x1og.zdg.B1ej.Fz7",
"c8o.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"c8o.i2.kbf.n4.og.pnh.rq.w2b1.z2b2.B2b3.Fc3",
"c8o.i2.kdy.n4.oe.pg.rq.wqs.B2b4.Fb4",
"c2b5.i2.k70.n4.oe.pnh.q2b6.ria.w2b7.yj6.B2b8.F11",
"c8o.h4v.kj6.l2.m4.pa2.rq.wb2.F2b9",
"a2ba.c8o.d2v.kto.l1k.og.ph.ri.w1h0.x1x0.y8.B1gz.F1fv",
"a2ba.c8o.d2v.kto.l1k.ph.qx.w1h0.x1x0.y8.B1gz.F1z",
"a2ba.c8o.d2v.kto.l2.ph.w222.x1x0.y8.B1gz.F2bb",
"c8o.h4.k297.l1k.pg.w1j8.B1gz.F2bc",
"c2bd.i2.kfv.m4.n4.pw.w2be.B18.Ea2.Fe2",
"hg.l2.m4.n4.ph.w2bf.B18.Er7.F18s",
"c2bd.hg.l2.m4.n4.ph.w1j4.B2bg.F13l",
"c2bh.l25.m4.n4.pe.rq.w2bi.z2bj.B18.Ea.F2bk",
"c2bd.i2.kfv.m4.n4.ph.w2bl.B18.Ea2.F2bm",
"i2.kfv.l2.m4.n4.pw.w2be.B18.F66",
"l2.m4.n4.p4v.woo.B2bn.E4.F2bo",
"kdy.l2.m4.oe.ph.q2bp.w2bq.y8.z7n.B2br.Ea2.F11",
"c2bd.kdy.m4.oe.ph.q2bp.w2bq.y8.z7n.B2br.Ea2.F11",
"kv.l2.m4.p1e.w2bs.z1x.B2bt.Ea6.F2bm",
"c1ed.kfj.m4.oe.p1e.wzl.y8.z1x.B2bt.Ea2.Fe2",
"c1ed.hg.kv.m4.p1e.w10w.z1x.B2bt.F1vt",
"hg.kv.l2.m4.p1e.w2bs.z1x.B2bt.En.F1vt",
"c2bu.i2.k167.pg.qrh.w168.B169.Fa7",
"c2bv.i2.k3.l8f.pe.rq.w13t.z120.B16b.E33.F13v",
"c2bu.i2.k167.pg.qrh.w168.B169.En.F16a",
"be.c2bw.i2.kj6.p25.rq.w2bx.B2by.F23j",
"add.b5.c23e.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A2a.B14b.Eg.F139",
"a13d.b5.c23e.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A2a.B16k.Eg",
"be.c23e.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.F13c",
"c2bz.k36.l2.oe.pe.w168.x13i.B16n.E47.Fyl",
"k68.l2.oe.pg.w2c0.x13i.B16m.E5v.F13v",
"c2bz.k3w.oe.p1bl.w168.x13i.B13j.En.Fa7",
"be.c23e.d4k.i2.k3w.p3o.w13a.x36.A2a.B13b.Eg.Fcr",
"bh.c23k.d2v.i2.kdf.rq.w16g.x16h.y1q.B16i.E4.Fb9",
"be.c2bw.i2.kj6.p25.rq.w2c1.x2c2.B2by.F23j",
"c2bu.i2.k167.py9.qrh.w2c3.x2c2.B169.En.F16a",
"c2bu.i2.k167.py9.qrh.w2c3.x2c2.B169.Fa7",
"c2bv.i2.k3.l8f.pe.rq.w2c4.x2c2.z120.B16b.E33.F13v",
"be.c23e.d4k.i2.k3w.p13.w2c5.x2c6.A2a.B13b.Eg.Fcr",
"a2c7.b5.c23e.d4k.he.k13e.l33.og.pc.ri.w2c8.x2c9.yk.z137.A2a.B16k.Eg",
"be.c23e.d4k.i2.k3w.p13.w2c5.x2c6.A2a.B13b.Eg.F13c",
"c2bz.k36.l2.oe.pg.w2c3.x2ca.B16n.E47.Fyl",
"k68.l2.oe.py9.w2cb.x2ca.B16m.E5v.F13v",
"c2bz.k3w.oe.p13.w2c3.x2ca.B13j.En.Fa7",
"bh.c23k.d2v.i2.kdf.p71.rq.w2cc.x2cd.y1q.B16i.E4.Fb9",
"a2ce.b5.c23e.d4k.i2.k3w.l33.og.p13.ri.w2c8.x2cf.yk.z137.A2a.B14b.Eg.F139",
"a2cg.b5.c23e.d4k.i2.k3w.l33.og.p46.ri.w2ch.x2ci.yk.z137.A2a.B14b.Eg.F139",
"bh.c23k.d2v.i2.kdf.pg.rq.w2cj.x2ck.y1q.B16i.E4.Fb9",
"be.c23e.d4k.i2.k3w.p46.w2cl.x2cm.A2a.B13b.Eg.Fcr",
"a2cn.b5.c23e.d4k.he.k13e.l33.og.p25.ri.w2ch.x2co.yk.z137.A2a.B16k.Eg",
"c2bz.k3w.oe.pa.w2cp.x2cq.B13j.En.Fa7",
"k68.l2.oe.p1j.w2cr.x2cq.B16m.E5v.F13v",
"c2bz.k36.l2.oe.p2v.w2cp.x2cq.B16n.E47.Fyl",
"be.c23e.d4k.i2.k3w.p46.w2cl.x2cm.A2a.B13b.Eg.F13c",
"c2bu.i2.k167.p4.qrh.w2cp.x2cs.B169.En.F16a",
"c2bu.i2.k167.p4.qrh.w2cp.x2cs.B169.Fa7",
"c2bv.i2.k3.l8f.pe.rq.w2ct.x2cs.z120.B16b.E33.F13v",
"be.c2bw.i2.kj6.p25.rq.w2cu.x2cs.B2by.F23j",
"bg.c1l4.g5b.hg.k14y.n4.oe.p3o.w2cv.B2cw.E5v.Fh1",
"bg.c1l4.g5b.hg.k14y.n4.oe.p3o.w2cx.B2cw.E5v.Fv1",
"bg.c2cy.g5b.hg.k1o.l2a.n4.oe.w2cz.B2cw.E26.Fbk",
"bg.c2cy.g5b.k1o.l2a.n4.oe.w2d0.B2cw.Ed0.F3a",
"bg.c2cy.g5b.hg.k1o.n4.oe.pe.w2d1.B2cw.E5v.F154",
"bg.c2cy.g5b.k14y.l25.n4.oe.w2cz.B2d2.Fz0",
"add.bg.c2d3.he.kdf.p4v.w2d4.B2d5.Fj8",
"be.c2d6.hg.k70.oe.ph.w2d7.y8.B2d8.F1gh",
"be.c2d9.d2v.hg.k2da.ph.wn9.x2z.y8.B2db.F2dc",
"be.c2d6.hg.k70.oe.ph.w2d7.y8.B2d8.Fl3",
"be.c2d6.he.k70.ph.rq.w1hv.y8.zn9.B2d8",
"be.c2dd.hg.k2de.oe.pg.w2df.x2dg.y8.B15p.E25.F1pk",
"be.c2dh.k3c.pe.w2df.x2dg.y8.B15p.E2a.F2di",
"be.k3c.l2.pg.w2df.x2dg.y8.B15q.E4k.F13v",
"c2dd.hg.k3c.oe.pg.w2df.x2dg.y8.B15p.E25.Fbk",
"be.c2dd.hg.k3c.oe.pg.w2df.x2dg.y8.B15p.E25.Fe4",
"be.c2dh.k3c.pg.w2df.x2dg.y8.B15p.F2dj",
"be.c2dd.hg.k3c.p4.w2df.x2dg.y8.B15p.E25.Ftu",
"c2dd.hg.k2dk.oe.pg.w2dl.x2dg.y8.B15p.E25.F1gh",
"be.k2dk.l2.pg.w2dm.x2dg.y8.B15q.E4k.F13v",
"be.c2dn.k5g.pe.w2do.x2dp.B15w.E15x.F15y",
"be.c2dd.hg.k2dk.oe.pg.w2dl.x2dg.y8.B15p.E25.F161",
"be.c2dd.k2dk.pg.w2dl.x2dg.y8.B15p.E25.F3a",
"be.c2dd.k2dk.oe.pg.q9k.w2dl.x2dg.y8.B15p.E25.Fi7",
"be.c2dn.k5b.p4k.w2dq.x2dr.B15w.Ed7.F2ds",
"be.c2dn.hg.k74.pe.w2dt.x2dr.B15w.E2v.F2du",
"be.c2dn.hg.k2dv.pe.w2dq.x2dr.B15w.Ea.Fv4",
"be.c2dn.k5g.pe.w2dw.x2dr.B15w.E15x.F15y",
"be.c2dn.k5b.p4k.q6.w2dx.x2dr.B15w.Ef5.Fa7",
"be.k5b.l2.p4.w2dy.x2dr.B2dz.E1j.F13v",
"be.c2dn.k5b.p4k.w2dq.x2dr.B15w.E1k.F15y",
"be.c2dn.hg.k74.pe.w2dt.x2dr.B15w.E2v.F1rt",
"be.c2e0.d4.hg.kos.pg.w2e1.x2e2.y8.B2e3.F2dc",
"be.c2dn.hg.k2dv.pe.w2dq.x2dr.B15w.E4.Fnt",
"be.c2dd.hg.k2dk.oe.pg.w2e4.x2e5.y8.B15p.E25.F161",
"be.c2dn.hg.k2dv.pe.w2dq.x2dr.B15w.E2e6.Fbk",
"bg.c2e7.d9e.hg.k2e8.pg.w18d.B2e9.Eg.F2du",
"bg.c2e7.d9e.hg.k2e8.p78.w2ea.B2e9.Eg.F1rt",
"bg.c2e7.d9e.hg.kdf.p4n.wsi.xj6.y8.B2e9.F2dc",
"bg.c2eb.i2.k5g.pgy.rq.w2ec.z2ed.B2ee.E25.Fc3",
"a2ef.bg.c2eg.he.k14y.p21.w2eh.B2ei.E6c.Fet",
"bg.c2e7.d9e.hg.k2e8.p75.w2ea.B2e9.Eg.F1ut",
"bg.g5b.k14y.l2.n4.oe.w2ej.B2d2.Fz0",
"bg.c2ek.g5b.hg.kcc.l10d.n4.oe.p4v.w2el.B2cw.En.F161",
"bg.c2em.g5b.hg.kf.l10d.n4.p4v.w2el.B2cw.E2i.F1n",
"bg.c2en.g5b.k6r.l10d.n4.oe.w2el.B2cw.Ejq.F139",
"bg.c2eo.g5b.k6r.l10d.n4.oe.p4v.w2ep.B2cw.E25.F2di",
"bg.g5b.k14y.l2.n4.w2eq.B2d2.Fz0",
"a1wf.bg.c2er.g5b.hg.k14y.l10d.n4.oe.qjr.w2es.B2et.E4.F2eu",
"bg.c2ev.g5b.hg.k6r.l10d.n4.oe.p4v.w2el.B2cw.E5q.Fe1",
"bg.c2em.g5b.k2ew.l10d.n4.w2el.B2cw.Ejq.F139",
"a1h7.bg.c2ex.k6w.n4.pg.rq.w1h9.x2z.A25.B1ha.Fcr",
"a1h7.c1jq.k6w.n4.o4.p2v.rq.w1eg.x2z.zcf.A25.B2ey.F2ez",
"c2f0.d25.k36.n4.p4v.w2f1.x1og.B1he.F2f2",
"c2ex.he.k6w.n4.pg.rq.w1eg.x2z.A25.B1eh",
"c2f3.i2.k1u.n4.oe.ph.qjr.rq.w2f4.y1q.B2f5.F2f6",
"c1ik.hg.k3.n4.pe.w2f7.B18.En.Fe1",
"bg.c2f8.i2.k2f9.n4.pg.rq.wb2.Bm.E47.F1ad",
"i2.k3.l33.n4.pg.w2fa.B18.F2fb",
"bg.c2f8.i2.k2f9.n4.pg.rq.w2f7.Bm.Ea2.Fa3",
"a5f.c2fh.i2.kdy.l2a.w1fy.x5b.y8.B2fi.Ee.F2bb",
"c2fh.dg.i2.k70.l2a.w2fj.xj6.y8.B2fi.F19h",
"c2fh.dg.i2.k70.l2a.w2fj.xj6.y8.B2fi.Ee.F28a",
"c2fk.hg.k5b.l4k.m4.p21.w2fl.z1x.B129.F2fm",
"c2fk.hg.k5b.l2.m4.pe.w2fl.z1x.B129.Ea2.F2fn",
"c2fk.hg.k5b.m4.p21.w2fo.z1x.B129.En.F2fp",
"c2fk.hg.k5b.l2.m4.p21.w2fq.z1x.B129.Er7.F2fr",
"c2fs.hg.k3.l2.m4.p2v.wyh.B129.Ee.F2ft",
"c2fu.d4.e4v.hg.kdf.l2.m4.pw.s4.w11m.xsr.y8.B18q.F2fv",
"c2fw.hg.k53.n4.r18i.w2fx.x18k.B2fy.E1g8.F2fz",
"ao3.c2g0.dg.e4v.hg.k3.w3q.x5b.ymr.B29h.F1az",
"k53.l2.n4.p21.r18i.w23t.x18k.B2g1.E8f.F2bm",
"c2fw.hg.k53.n4.r18i.w18j.x18k.B2g2.E6c.Fe1",
"a1h7.b4v.c2g3.k6w.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"c2g3.d2v.hg.kdf.n4.og.pe.rq.w2g4.x1qg.B1he.F1jz",
"c2g3.he.k6w.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a1h7.c2g3.k6w.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B2g5.F3u",
"c2g3.d2v.hg.kdf.l33.n4.og.pe.rq.w2g4.x1qg.B1he.F1jz",
"a1ic.c2g3.he.k6w.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a14x.c2g6.he.k6w.l3t.n4.pg.w1ie.x7d.A1k.B1vf.E33",
"c2g8.he.kdf.n4.w27x.x36.A25.B1rm.Fet",
"c2g9.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c8o.ee.i2.oe.pg.rq.w2ga.B9.E4k.Fa3",
"c8o.dg.i2.k3.p4n.qer.w120.x3.y8.B2gb.F17p",
"c1vz.hg.w201.Eg.F1l",
"c1vz.hg.wyb.E4v.F1l",
"asm.c2gc.de.hg.kfj.m4.pw.w26n.x1r.y8.B2gd.F1az",
"bg.c2ge.dh.i2.kx8.pw.rq.w2gf.x17x.z26r.B2gg.Fjz",
"asz.c2gh.he.og.p1e.rq.wh7.xk.ygp.zc1.B2gi",
"asz.c2gj.he.og.rq.wh7.xk.ygp.zc1.B2gi",
"bg.c2gk.i2.p3o.rq.B2gl.E4.Fa3",
"bg.c2gm.i2.p3o.rq.w2bi.B2gl.E4.Fa3",
"c2gn.i2.ko.oe.pdk.w29d.Bn4.F1e4",
"c2gn.i2.ko.o4.pdk.w2go.Bn4.F1e4",
"c2gn.i2.ko.oe.ph.w20j.Bn4.F2gp",
"c2gn.i2.ko.o4.ph.w2go.Bn4.F2gp",
"be.c2gq.i2.ko.o4.pdk.w2go.Bn4.En.F2gr",
"be.c2gq.i2.ko.oe.pdk.w20j.Bn4.En.F2gr",
"bt.c2gy.et.i2.k38.n4.oe.p4n.rq.wqy.B2gz.F1qn",
"bt.c2gy.et.i2.k38.n4.oe.p4n.rq.w2h0.B2gz.F1qn",
"bt.c2gy.et.i2.k38.n4.oe.p4n.rq.w2bi.B2gz.F1qn",
"bt.c2gy.et.i2.k38.n4.oe.p4n.rq.w2h1.B2gz.F1qn",
"bdk.c2h2.hg.kdf.l3t.pe.w2h3.B2h4.F2h5",
"c2h6.i2.kdf.pe.q6.w2h7.B2h8.Fcr",
"c2h9.hg.kdf.pe.w155.B2h4.F1we",
"c2h6.hg.kdf.pg.w2g4.B2ha.Fns",
"bdk.c2hb.hg.kdf.l3t.pe.w2h3.B2h4.F2h5",
"b5.c2hc.he.kdf.l3t.p3o.w1oa.B2h8.Fly",
"bdk.c2hd.he.kdf.l3t.p3o.w1oa.B2h8.Fly",
"c2h9.i2.kdf.pe.q6.w2h7.B2h8.Fcr",
"c2hb.hg.kdf.pe.w155.B2h4.F1we",
"c2he.hg.kdf.pg.w2g4.B2ha.Fns",
"c1iq.hg.kdy.oe.pdz.w1k6.B2hj.F1l",
"c2hk.i2.kfv.pg.rq.w6a.B2hl.Fa3",
"bg.c22t.hg.kv.n4.p21.w1jj.B2hn.F1iv",
"bg.c2ho.hg.kv.l1k.n4.pe.rq.w2g4.B2hn.F1ip",
"bg.c2hp.hg.l1k.n4.pe.w1in.B2hn.E4.F1az",
"c2hq.hg.kl1.l1k.n4.oe.p4n.w2hr.x159.B15a.En.Fe1",
"be.c2hq.hg.kdy.n4.oe.p4n.w2hs.x159.B15a.E5v.F1eq",
"hg.kl1.l2.n4.oe.p4n.w1ww.x159.B15a.Fe1",
"be.c2ht.hg.kl1.n4.oe.p4n.w2hu.x159.B15a.E47.F1l",
"k70.l2.pg.w2hv.x2hw.y8.B15q.Ea2.F13v",
"bt.c2hx.k70.oe.pg.q9k.w2hy.x2hw.y8.B15p.E25.F165",
"hg.k70.l2.oe.pg.w2hv.x2hw.y8.B15p.En.Fe1",
"bg.c2hx.kfj.oe.pg.w2hz.x2hw.y8.B15p.E1j.F2i0",
"b2v.c2hx.hg.k70.oe.pg.w2i1.x2hw.y8.B15p.Ea2.F1n",
"be.c2hx.hg.k70.oe.pg.q9k.w2hv.x2hw.y8.B15p.Ea2.F3m",
"bg.c2hx.de.hg.k3c.pg.w19e.x22e.y8.B15p.E1j.F1az",
"a2i2.b2v.c2hx.k70.l4k.pg.q163.w2hv.x2hw.y8.B15p.Er7.F5a",
"b2v.c2hx.k15t.pe.w2i3.x2i4.B15w.E15x.F15y",
"b2v.c2hx.hg.k70.oe.pg.w2hv.x2hw.y8.B15p.E4k.F15i",
"bt.c2hx.hg.kfj.oe.pg.q9k.w2i5.x2hw.y8.B15p.E25.F1yn",
"bt.c2i6.i2.k3z.n4.p1e.rq.w2i7.B1qm.F1qn",
"a1h7.b4v.c1vb.k6w.l2a.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"c1vb.he.k6w.l2a.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a1h7.bg.c1vb.k6w.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B1vc.F1vd",
"b4v.c1v3.hg.k1q4.l33.n4.w16e.B1v5.F1az",
"bt.c1v3.hg.kl1.l33.n4.w1va.B1v5.F185",
"bg.c1v3.hg.kv.n4.w1v7.B1v5.Fe1",
"be.c1v3.hg.kto.n4.w1v7.B1v5.F1v8",
"bw.c1xi.hg.k1q4.l33.n4.w16e.B1v5.F1az",
"c2ic.d4.i2.k53.p71.qmr.w222.x29.y8.B223.F1z",
"c2id.i2.k53.n4.oe.ph.q2ie.w2if.x18k.ycw.B2ig.F11",
"c2ih.i2.n4.pe.rq.w4x.x18k.zcf.B18q.E2v.Fa3",
"c2ii.k1qj.n4.pg.w2ij.x3w.B1rn.Fcr",
"c2ii.he.kdf.n4.w2ij.xsr.A25.B1rm.Fet",
"bh.c2ik.i2.k1q0.n4.ria.w2il.z1sp.Fb9",
"c2im.ko.n4.pw.r18i.w2in.x18k.B2io.E18l.F1lx",
"hg.k38.l2.n4.oe.pw.w1ne.y8.z2ip.F1rt",
"c2iq.i2.k297.n4.oe.pdk.q2ir.w1nc.y8.B129.F11",
"c2is.hg.kwi.n4.p1e.r18i.wcd.x18k.z2it.B1y.E1g8.F1rt",
"c2iu.hg.k38.n4.oe.pw.y8.z2iv.F2iw",
"i2.k297.l2.n4.oe.pdk.q2ir.w1nc.y8.B129.F11",
"c2ix.hg.k38.n4.ph.r18i.w2iy.x18k.B1y.E6c.F1rt",
"ko.l2.n4.pdk.r18i.w2in.x18k.B2io.E8f.F1lx",
"hg.k38.l2.n4.oe.pw.w1ne.y8.z2iv.F2iw",
"c2iz.hg.k38.n4.oe.pw.w1ne.y8.z2ip.F1rt",
"i2.kb6.l2.n4.oe.pdz.w2j0.x2j1.B2ig.F1e4",
"c2j2.i2.kb6.n4.pdz.w2j3.x2j1.B2ig.En.F1e4",
"c2j2.hg.kb6.n4.pdz.w2j0.x2j1.B2ig.En.Fiu",
"i2.k297.l2.n4.og.pdz.ri.w2j4.x2j5.ymr.zcf.B2j6.F2m",
"c2j2.h4.kb6.n4.pdz.w2j7.x2j1.B2ig.En.F1e2",
"c2j2.hg.kb6.n4.oe.pdz.w11i.x2j1.y8.z3q.B2ig.En.F2j8",
"i2.kb6.l2.n4.pdz.w2j3.x2j1.B2ig.F1e4",
"c2j2.hg.kb6.n4.oe.pdz.w2j0.x2j1.B2ig.En.Fiu",
"c2j2.i2.kb6.n4.oe.pdz.w2j0.x2j1.B2ig.En.F1e4",
"c2j9.i2.k297.n4.og.pdz.ri.w2ja.x2j5.ymr.zcf.B2j6.F2m",
"c2jb.hg.k38.n4.pdz.ri.w2jc.x2j1.B2jd.F2je",
"c2jb.hg.k38.n4.pdz.r3d.w2jc.x2j1.B2jd.F2jf",
"c2jb.hg.k38.n4.pdz.rq.w2jc.x2j1.B2jd.F2jg",
"hg.k38.l2.n4.pdz.rq.w2jc.x2j1.B2jd.F2jh",
"be.c2ji.he.k74.n4.wcf.B29i.E4.Fly",
"be.c2ji.d3o.krz.n4.wo5.x36.y8.B29i.E4.F2jj",
"c2ji.i2.k74.m4.n4.pgy.rq.w2jk.B29i.E4.Fb9",
"c2jl.de.i2.kdf.n4.ph.q3x.w1l5.x2jm.y8.z2jn.B2jo.Fu",
"c2jp.i2.k3.n4.oe.p4.rq.w2jq.B9.Fa3",
"c2jl.de.i2.kdf.n4.ph.q3x.wdg.x2jm.y8.B2jo.F2jr",
"c2jl.de.i2.kdf.n4.ph.q22l.w57.x2jm.y8.B2jo.F1z",
"c2jl.i2.k2js.n4.p4.r2jt.w2ju.y8.B2jo.Et.F2jr",
"c2jv.de.i2.kdf.ph.q3x.wxj.x2jm.y8.z2jn.B2jo.F2jr",
"c2jw.he.ph.s4.v4.B2jx.Eg.F2jy",
"c2jz.hg.k1u.ph.w2k0.B24q.E4v.F1jn",
"c2k1.i2.k2js.n4.p4.r2jt.w2k2.y8.B2jo.Et.F2jr",
"c2k3.hg.k3.n4.p4v.w2k4.B2k5.F2k6",
"c2jz.hg.k1u.n4.ph.w2k0.B24q.E4v.F1jn",
"c2jv.de.i2.kdf.ph.q22l.wxj.x2jm.y8.z2jn.B2jo.F1z",
"de.i2.kdf.l2.q3x.wkh.x2k7.y8.z2jn.B2k8.F2jr",
"c1ik.hg.kdy.l4k.n4.oe.p21.w2k9.B244.F2f",
"c1it.de.i2.kdf.pw.q22l.wkh.x2jm.y8.z2jn.B2jo.F1z",
"i2.k3.l2.n4.pg.w2ka.B18.F2fb",
"c1ik.hg.k3.n4.pe.w2kb.B18.En.Fe1",
"bg.c2f8.i2.k2f9.n4.pg.rq.w4x.Bm.Ea2.Fa3",
"bg.c2f8.i2.k2f9.n4.pg.rq.w4x.Bm.Ea2.F1ad",
"c1iq.i2.k2js.n4.p4.r2jt.w2kc.y8.B2jo.E4n.F2jr",
"c2f0.he.k3.n4.p21.w2kd.B2ke.E7l.Fds",
"c2kf.de.i2.kdf.q3x.wkh.x2k7.y8.z2jn.B2jo.F2jr",
"c1jq.hg.kdy.ph.w2kg.B2kh.Et.F2ki",
"hg.kdy.l2.ph.w2kg.B2kj.Et.F1r7",
"c2kk.i2.k5g.p186.rq.w2kl.z2km.Fa3",
"c2kn.i2.k38.pdk.rq.w1up.B2ko.Fj2",
"c2kn.i2.kbr.n4.pgy.w2kp.B2kq.E6c.F2kr",
"c2ks.i2.k2kt.l1k.n4.pgy.w1od.B2ku.E4.Fa7",
"c2kn.i2.kbr.n4.p21.w2kp.B2kq.E1g8.F2kv",
"c2kn.i2.k38.n4.p1e.rq.w2kw.B2kx.E4.F2ky",
"c2kn.i2.k38.n4.pdk.ri.w1up.B2ko.E4.Fj2",
"c2kz.k53.n4.oe.p21.r18i.w1k6.x18k.y8.B1y.E12v.F2l0",
"k9z.l2.n4.pg.rq.w1xr.y8.B18.E4.F2l1",
"c2l2.hg.k53.l1k.n4.p21.r18i.wyb.x18k.B1y.E6c.F154",
"c2kz.k53.n4.oe.p21.qmr.r18i.w1k6.x18k.y8.B1y.E1r6.F2f6",
"k53.l2.n4.p21.r18i.w2fx.x18k.B1y.E8f.F3a",
"c2l2.hg.k53.l1k.n4.oe.p4v.wyb.y8.B1y.F13l",
"c2kz.hg.k53.n4.pe.r18i.w2l3.x18k.B1y.E2l4.F1i5",
"g5b.hg.k36.la2.ph.w2l5.B2l6.Ea6.Fom",
"g5b.hg.k5b.l2.oe.ph.q22l.w2l7.y8.z6e.B2l6.F2l8",
"c2l9.i2.k5b.p4.qer.w2la.Bm.E33.F2lb",
"c2lc.g5b.he.k5b.l2.p2v.w2ld.B2l6.Er7.F18m",
"c1fk.g5b.hg.k5b.oe.ph.q22l.w2l5.y8.z6e.B2l6.F2l8",
"c2le.k3.n4.rq.w2lf.B2lg.E4.F2lh",
"c1fk.i2.k3.n4.ph.w2li.B2lj.F1j3",
"i2.k3.l2.n4.ph.w2li.B2lj.E12v.F7j",
"c2lk.g5b.hg.i2.k36.la2.w2l7.B2l6.F2ll",
"g5b.he.k5b.l2.pi9.w2lm.y8.z2ln.B2l6.Fet",
"c2lo.i2.k38.l2a.n4.p5.ri.w2lp.xj6.y2lq.z2lr.Bn4.Ee.F2ls",
"h4.kfv.l2.n4.pi9.w2q.y2lq.Bn4.E2lt.F20h",
"c24e.kfv.n4.pi9.w2lu.y2lq.Bn4.Eyx.F2bm",
"c2lv.hg.kfv.l2.n4.pi9.w2lw.y2lq.Bn4.E2lx.F27p",
"c2ly.hg.kfv.l25.n4.pi9.w2lw.y2lq.Bn4.Ehn.F27p",
"he.kfv.l2.n4.pi9.w7.y2lq.z2lz.Bn4.E2m0.F2m1",
"kfv.l2.n4.pi9.w2lu.y2lq.Bn4.E2m2.F2bm",
"c2lv.hg.kfv.l2a.n4.pi9.w2lu.y2lq.Bn4.E2m3.F13l",
"he.kfv.l2.n4.pi9.w7.y2lq.z2lz.Bn4.E4r.F2m1",
"hg.kfv.l2.m4.pe.rq.Bm.E4v.F2m4",
"hg.kb6.l2.n4.pi9.w7.y2lq.z2lz.Bn4.E2m5.F2m6",
"c24e.h4.kfv.l2.n4.pi9.w2q.y2lq.Bn4.E2m7.F20h",
"i2.k38.l2a.n4.p5.ri.w2lp.xj6.y2lq.z2lr.Bn4.E3t.F2ls",
"hg.k38.l2.m4.pev.rq.w16g.xj6.y8.z2m8.E1i.F2m9",
"c1lf.k1qj.n4.pvi.w2ma.x1ab.B1rn.Fcr",
"c1lf.hg.k70.n4.pe.rq.w2mb.B1lh.Ee.F1li",
"c1lf.he.kdf.n4.pvi.w2ma.x1ab.A25.B1rm.Fet",
"c1lf.hg.k70.n4.pe.w2mb.B1lh.Eg.F2k6",
"c2mc.d2v.g1q.he.kdf.p4n.w2md.x6w.y8.B2me.F2mf",
"c2mg.d2v.g1q.h4.i2.kdf.p4n.rq.w2mh.xsr.y8.B2me.F2mi",
"l2.n4.p1e.r18i.w2mj.x18k.B1y.E2mk.F1e4",
"c27v.hg.kfv.n4.oe.ph.r18i.w2ml.x18k.y8.B2mm.E4.F2mn",
"c27v.hg.n4.ph.r18i.w1g1.x18k.B1y.E6c.F2mo",
"c2mp.kdy.n4.oe.p1e.r18i.w2mq.x18k.y8.B1y.F2mr",
"c27v.n4.ph.r18i.w2ms.x18k.B1y.E18o.F2bm",
"c2mt.hg.k2mu.p4n.rq.w2mv.z2mw.B2mx.E46.F2my",
"hg.k2mu.l2.p4n.rq.w2mz.z2mw.B2mx.E46.F2my",
"d2v.g1q.he.kdf.l2.p4n.w2md.x6w.y8.B2me.F2mf",
"c2n0.g2n1.hg.i2.kdy.oe.p21.w2n2.B2n3.F7p",
"hg.k74.l2.ph.w2n4.B2n5.Eh.F1rj",
"c2n6.hg.k74.ph.w2n4.Bm.Eh.Ftu",
"c2n6.k38.pdp.w2n7.z1f0.Bm.Eh.Fc3",
"c8o.hg.k70.n4.p4v.w2n8.B1vm.F3m",
"c8o.kj6.n4.pg.rq.w1eg.x2z.A25.B2n9.F3u",
"c8o.kj6.n4.pg.rq.w1h9.x2z.A25.B2na.Fcr",
"c8o.d2v.hg.k36.n4.p4v.w2bi.x1w.B2nb.F19y",
"c8o.hg.k70.n4.p4v.rgp.w2nc.B1lh.Eg.F2nd",
"c8o.hg.k70.n4.p4v.w2nc.B1lh.Eg.F15i",
"c8o.he.kdf.n4.pe.w1rl.x1ab.A25.B1rm.Fet",
"c8o.k1qj.n4.pg.w1rl.x1ab.B1rn.Fcr",
"c2ne.hg.k5b.la2.n4.ph.w2nf.B2ng.E4r.F2nh",
"c2ne.k2f9.n4.pg.rq.w2ni.Bdi.E4.F2nj",
"c2ne.k5b.l2.n4.ph.w2nk.Bdi.Eyx.F1lx",
"c2ne.k5b.l2.n4.ph.w2nl.B2nm.E4r.F28a",
"c2ne.hg.k5b.l2.n4.oe.pw.qef.w2nn.yk.B2ng.E11d.Fv5",
"c2ne.hg.k5b.la2.n4.ph.w2no.B2ng.E4r.Fle",
"c8o.he.k5b.la2.n4.ph.w2no.B2np.E2m5",
"c2ne.hg.k5b.n4.w2no.Bdi.E2nq.Fhr",
"c2ne.k5b.l2i.n4.w2no.Bdi.E2m5.F2nr",
"c2ns.k5b.la2.n4.w2nt.B2nu.E2lt.F1e7",
"c2nv.hg.k5b.l4k.n4.oe.pw.qef.w2nn.yk.B2ng.E11d.Fv5",
"c2nw.k7h.n4.pg.w2nx.B2ny.Eh.F2nz",
"bt.c2nw.k1q4.pdk.w2o0.B2o1.E3t.F2nz",
"bt.c2o4.i2.k2o5.pw.ri.w2o6.B2o7.Ee.Fb9",
"bt.c2o4.i2.k2o5.pw.rq.w2o8.B2o7.Ee.F1qn",
"bt.c2o9.hg.k70.n4.oe.p21.w2oa.B1wx.En.F1l",
"be.c2o9.k70.n4.p4v.w1wy.B1wx.Ea2.Fa7",
"be.c2o9.k70.n4.oe.p21.w2ob.B1wx.E5v.F2oc",
"bg.c2o9.hg.k70.n4.oe.p21.w1wy.B1wx.En.F1hx",
"c2of.hg.k1u.oe.pi9.w1iu.B195.F2og",
"c2ht.hg.kdy.oe.p4v.w2oh.B2oi.Ea6.Fe1",
"c2oj.i2.kfv.oe.rq.w2ok.Bfq.Fa3",
"c20p.hg.kdy.oe.ph.w2oh.B2oi.Er7.F1l",
"c2oj.i2.k3.oe.pe.rq.w2ol.Bfq.En.Fyi",
"i2.kdy.l2.oe.ph.qmr.w194.B2om.Ekx.F24t",
"c2on.i2.kdy.l2a.oe.p21.w194.B2oo.E12v.F2op",
"hg.kdy.l2.oe.p1e.w2oh.B2om.E1r6.Fe1",
"c22t.hg.k70.p4v.w2oq.B2or.E4v.F1vt",
"c2os.hg.k70.p4v.w2oq.B2or.E4v.Fe1",
"c2os.hg.k3c.l1k.p4v.w2oq.B2or.E4v.F1jn",
"c2ot.hg.k70.p4v.w11v.B2or.E4v.F1jz",
"c22t.he.k70.w2ou.B2or.E4v",
"c2ov.de.hg.pdz.w2ow.x1iz.B2ox.Ee.F1az",
"c2oy.he.kdf.ph.w1jd.B2or.E4v",
"c2ot.hg.k70.p4n.w11v.B2or.E4v.F1jz",
"c2oz.i2.krz.ph.w6j.x5b.B2p0.Ehb.F196",
"c2ov.de.hg.pdz.w2ow.x1iz.B2ox.Ee.F2p1",
"c22t.hg.k70.p4n.w2oq.B2or.E4v.F1vt",
"c2os.hg.k70.p4n.w2oq.B2or.E4v.Fe1",
"c2os.hg.k3c.l1k.p4n.w2oq.B2or.E4v.F1jn",
"c2p2.hg.kdy.n4.p21.r18i.w1g1.x18k.B1y.F14",
"c2p3.d4.i2.k53.p4n.qmr.w222.x29.y8.B223.F1z",
"c2p4.hg.kdy.n4.p4v.r18i.w1g1.x18k.B1y.Fka",
"c2p2.hg.kdy.n4.r18i.w1g6.x18k.B1y.En.Fe4",
"c2p2.hg.kdy.n4.pg.r18i.w2p5.x18k.B1y.En.F7p",
"c2p6.hg.k3.n4.oe.pfm.qef.w2ms.y8.B2ng.E8f.Fv5",
"c2p7.hg.k3.l4k.n4.oe.p4n.w2p8.y8.B2ng.E6c.Fle",
"c2p9.he.k3.n4.oe.p7l.w2p8.y8.B2np.E1r6",
"c2pa.k3.l2.n4.p7l.w2p8.Bdi.Ekx.F1lx",
"c2pb.k3.lc.n4.oe.p7l.w2p8.y8.B2nm.E1g8.F28a",
"c2pc.k3.n4.pe.rq.w2pd.Bdi.E4.F2nj",
"c2pe.k3.la2.n4.p4v.w2p8.B2nu.E2pf.F1e7",
"c2pg.hg.k3.n4.p7l.w2p8.B2ng.E1rf.F2nh",
"c2ph.hg.k3.n4.p4v.w2p8.Bdi.Ea6.Fhr",
"c2pi.hg.k3.l2.n4.oe.pfm.qef.w2pd.yk.B2ng.E2pj.Fv5",
"c2pk.k3.n4.p4v.w2p8.Bdi.E2pl.F2nr",
"c2pm.kdf.n4.p4v.w2pn.B2po.F196",
"bg.c8o.d2v.hg.k5b.n4.pe.w12d.x36.y8.B2pp.E4.F2pq",
"bg.c2pr.kdf.n4.p4v.w2pn.B2po.F196",
"c2ps.k2pt.l2.n4.pg.w2ml.B2pu.E33.F1vy",
"i2.k53.lc.n4.oe.w2hr.x159.B15a.En.F3a",
"c2pv.i2.k53.ln.n4.oe.w2hr.x159.B15a.En.F2pw",
"bt.c2px.i2.k53.n4.oe.p3o.w2oa.x159.B15a.E47.F2py",
"bt.c2pz.i2.k53.n4.oe.p3o.w2oa.x159.B15a.Eni.F2py",
"add.b5.c25f.d4k.i2.k3w.l33.n4.og.p3o.ri.w23f.x23.yk.z137.A2a.B14b.Eg.F139",
"a13d.b5.c25g.d4k.he.k13e.l33.n4.og.p4.ri.w23f.xx8.yk.z137.A2a.B16k.Eg",
"b5.c25d.i2.kdf.n4.rq.w2q0.x1q4.y8.B25e.Et.Fb9",
"bt.c25b.hg.k36.n4.pg.w25c.y8.B258.Eg.F15i",
"bt.c25g.d4k.i2.k3w.n4.p3o.w23f.x36.A2a.B13b.Eg.Fcr",
"bt.c25g.d4k.i2.k3w.n4.p3o.w23f.x36.A2a.B13b.Eg.F13c",
"b5.c253.i2.kdf.n4.rq.w2q0.x1q4.y8.B1q5.Et.Fb9",
"c8o.dt.kdf.n4.pw.rq.w2q1.x2q2.y8.B2q3.E4n.Fb9",
"c8o.hg.k2kt.n4.pw.w2q4.y8.B2q5.Eh.F2q6",
"c8o.hg.k289.n4.pw.w2q7.xmr.B2q3.Ee.F9x",
"c8o.i2.k2q8.n4.oe.pw.w2q9.B2q5.F45",
"c8o.i2.k2q8.n4.oe.pw.w2qa.y8.B2q5.Eh.F2qb",
"c8o.i2.k2q8.n4.oe.pw.w2q9.y1q.B2q5.Et.F45",
"c8o.i2.k2q8.n4.oe.pw.w2qa.y8.B2q5.Eh.F4f",
"c8o.k289.n4.pw.w2q7.xmr.B2q3.F139",
"c8o.k289.n4.pw.w2q7.xmr.B2q3.F2bm",
"c8o.i2.k2qc.l25.ph.rq.w2qd.z2qe.Ee.Fa3",
"c8o.i2.k5b.ph.qx.wn9.x68.y8.Bm.Ee.F1z",
"c8o.kfv.oe.pw.w1es.B2qf.Eg.F2qg",
"c8o.h4.k38.oe.ph.wb2.Eg.F1e2",
"c8o.kfv.oe.pw.w1es.B2qh.Eg.F2qi",
"c8o.h4.k5g.l1k.wb2.Eg.F2bc",
"c2qj.hg.kwi.pdk.wdl.z2qk.Bee.E21.F1rt",
"c2qj.he.kj6.l25.p4n.wdl.Bee.E21",
"c2qj.he.kj6.lc.p4n.wdl.Bee.E21",
"c2ql.i2.k5b.ph.qx.wn9.x68.y8.Bm.Ee.F1z",
"c2qj.he.kj6.p4n.wdl.Bee.E21",
"bdp.c2qn.i2.k2qo.l33.pw.r1r.w2qp.zc1.B2qq.E8f.Fu",
"bw.c2qn.hg.kv.l4r.p4v.w2qr.y8.B2qq.E1rf.Fe1",
"b2qs.c2qn.hg.kv.l3t.p4v.w2qr.B2qq.Ekx.F2qt",
"bw.c2qn.hg.kv.l4r.oe.p4v.w2qu.y8.B2qq.E2qv.F2qw",
"bi9.c2qn.hg.k74.l3t.oe.ph.q2qx.w2qy.y8.B2qz.F2l8",
"bev.c2qn.gk.hg.i2.kv.l3t.oe.p21.w2r0.B2qq.En.F7p",
"bev.c2qn.gk.hg.i2.kv.l33.oe.p21.w1i1.B2qq.Ea2.Fl3",
"bdk.c2qn.gk.hg.i2.kv.l33.oe.p21.w2r1.B2qq.F1n",
"b186.c2r2.i2.k2qo.l33.pi9.rq.w2r3.B2qq.Fb9",
"b186.c2r7.i2.k2r8.l33.pgy.rq.w2r3.B2qq.Fb9",
"c2r9.d4v.i2.kl1.og.ri.w120.x22e.z2ra.B2rb.F20f",
"bev.c2r9.gk.hg.i2.kv.l3t.oe.p21.w2rc.B2qq.F7p",
"b2rd.c2r9.hg.kv.l3t.p4v.w2re.B2qq.Ekx.Fmc",
"bdp.c2r9.i2.k2qo.l33.pw.r1r.w2rf.zc1.B2qq.E6c.Fu",
"bg7.c2r9.hg.k74.l3t.w2d0.B2qq.E6c.F1kn",
"c2ik.i2.k2qo.pw.r1r.w2ri.B2qq.E6c.Fc3",
"c2gv.d4v.i2.kl1.og.ri.w120.x2rj.z2ra.B2rb.F20f",
"b186.c2ik.i2.k2qo.l33.p4v.rq.w2r3.B2qq.Fb9",
"b186.c2ik.hg.kv.l6c.w2rk.B2qq.E6c.F1l",
"bg.c2ik.i2.k2qo.pw.r1r.w2ri.B2qq.E6c.Fc3",
"b186.c2ik.i2.k2qo.l33.p4n.rq.w2r3.B2qq.Fb9",
"c2rl.i2.k5g.pnh.rq.w2rm.B2ig.Fa3",
"c2ro.hg.kv.ph.w17l.B2rp.E3t.F154",
"c2rq.de.hg.k1o.p21.w19e.x2rr.y131.B2rs.F2rt",
"c2ro.hg.kfj.rq.B2rp.E3t.F1ip",
"c2rq.de.hg.k1o.p21.w19e.x2ru.y131.B2rs.F2rv",
"c2rq.de.hg.k1o.p4v.w19e.x2rr.y131.B2rs.F2rt",
"c2ro.hg.kv.p21.w17l.B2rp.E3t.F154",
"c2ro.hg.kfj.pe.rq.B2rp.E3t.F1ip",
"c2rq.de.hg.k1o.p4v.w19e.x2ru.y131.B2rs.F2rv",
"c2rw.hg.k14y.l2.pvi.w2rx.B2ry.E3t.F2rz",
"c2s0.d2v.i2.k3.l2.pgy.q2x.ri.w3q.x2z.y8.B2s1.F1z",
"a2ba.c2s0.i2.k3.l2.og.pvi.ri.w3q.x2z.y131.B2s1.F20f",
"c2rw.hg.k14y.l2.pvi.w2rx.B2ry.E3t.Flh",
"a2ba.c2s0.i2.k3.l2.og.p4n.ri.w3q.x2z.y131.B2s1.F20f",
"c2rw.hg.k14y.l2.p4n.w2rx.B2ry.E3t.Flh",
"c2rw.hg.k14y.l2.p4n.w2rx.B2ry.E3t.F2rz",
"bg.c2s2.k5b.rq.w2s3.B2s4.Et.Fb9",
"bt.c2s2.he.k3c.p3o.w4x.B2s4.Et.F2s5",
"bg.c2s2.dg.k5b.pdz.rq.w2s6.xj6.y8.B2s4.Et.Fb9",
"bg.c2s2.dg.k5b.pe.q188.w2s7.xj6.y8.B2s4.Et.F2s8",
"bt.c2s2.he.k3c.pe.w4x.B2s4.Et.Fly",
"bt.c2s9.k3c.n4.oe.p3o.w2sa.B2sb.Ed0.F204",
"bg.c2sc.hg.k3c.n4.oe.w2sa.B2sb.Eh6.F161",
"bg.c2sd.k3c.n4.oe.w2cz.B2se.F1e7",
"bg.c2sd.hg.k3c.n4.oe.w2sf.B2sb.En.F185",
"bg.c2sg.hg.k3c.n4.oe.pe.q17x.w2sa.B2sb.E5v.F15f",
"bg.c2sd.hg.k3c.n4.ph.w2sf.B2sb.En.F185",
"c2sh.i2.kdf.oe.p2v.q49.w2si.y2sj.B2sk.E47.F2sl",
"c2sm.i2.kdf.oe.p2v.q9k.w2sn.y2sj.B2so.E47.F2sp",
"c2sq.i2.k3.l6c.pe.rq.w13t.z120.B1yq.E3t.F13v",
"be.c2sr.hg.kdf.pg.w2ss.B2sk.E47.F3m",
"be.c2st.i2.kdf.pg.w2si.B2sk.Ea2.F2su",
"be.c2sv.d4k.i2.k135.p3o.w13a.xsr.A1k.B13b.Eg.Fcr",
"a133.bg7.c2sw.d4k.i2.k135.l33.og.p2sx.ri.w136.xdy.yk.z137.A1k.B14b.Eg.F139",
"b5.c2sy.k3w.l33.oe.p4.q163.w13h.x13i.B13j.En.F24t",
"c2sz.k1sj.l33.oe.w1sk.x13i.B13j.F4f",
"bt.c2t0.hg.k3w.oe.p4.q163.w13h.x13i.B13j.E47.F15b",
"a133.b5.c2t1.d4k.i2.k135.l33.og.p5t.ri.w136.xdy.yk.z137.A1k.B14b.Eg.F139",
"a13d.bg7.c2t2.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A1k.B16k.Eg",
"be.c2t3.d4k.i2.k3w.p3o.w13a.x36.A1k.B13b.Eg.F13c",
"be.c2sv.d4k.i2.k135.p3o.w2t4.x2t5.A1k.B13b.Eg.Fcr",
"be.c2t3.d4k.i2.k3w.p3o.w2t4.x2t6.A1k.B13b.Eg.F13c",
"b5.c2sy.k3w.l33.oe.p4.q163.w2t7.x2t8.B13j.En.F24t",
"bt.c2t0.hg.k3w.oe.p4.q163.w2t7.x2t8.B13j.E47.F15b",
"c2sz.k1sj.l33.oe.w2t9.x2t8.B13j.F4f",
"a2ta.bg7.c2sw.d4k.i2.k135.l33.og.p2sx.ri.w2tb.x2tc.yk.z137.A1k.B14b.Eg.F139",
"a2ta.b5.c2t1.d4k.i2.k135.l33.og.p5t.ri.w2tb.x2tc.yk.z137.A1k.B14b.Eg.F139",
"a2td.bg7.c2t2.d4k.he.k13e.l33.og.p4.ri.w2tb.x2te.yk.z137.A1k.B16k.Eg",
"c2sm.i2.kdf.oe.p2v.q9k.w2tf.x2tg.y2sj.B2so.E47.F2sp",
"be.c2sr.hg.kdf.pg.w2th.x2tg.B2sk.E47.F3m",
"c2sq.i2.k3.l6c.pe.rq.w2ti.x2tg.z120.B1yq.E3t.F13v",
"c2sh.i2.kdf.oe.p2v.q49.w2tj.x2tg.y2sj.B2sk.E47.F2sl",
"be.c2st.i2.kdf.pg.w2tj.x2tg.B2sk.Ea2.F2su",
"be.c2st.i2.kdf.pg.w2tk.x2tl.B2sk.Ea2.F2su",
"c2sq.i2.k3.l6c.pe.rq.w2tm.x2tl.z120.B1yq.E3t.F13v",
"be.c2sr.hg.kdf.pg.w2tn.x2tl.B2sk.E47.F3m",
"c2sh.i2.kdf.oe.p2v.q49.w2tk.x2tl.y2sj.B2sk.E47.F2sl",
"c2sm.i2.kdf.oe.p2v.q9k.w2to.x2tl.y2sj.B2so.E47.F2sp",
"be.c2t3.d4k.i2.k3w.p3o.w2tp.x2tq.A1k.B13b.Eg.F13c",
"c2sz.k1sj.l33.oe.w2tr.x2ts.B13j.F4f",
"bt.c2t0.hg.k3w.oe.p4.q163.w2tt.x2ts.B13j.E47.F15b",
"b5.c2sy.k3w.l33.oe.p4.q163.w2tt.x2ts.B13j.En.F24t",
"a2tu.b5.c2t1.d4k.i2.k135.l33.og.p5t.ri.w2tv.x2tw.yk.z137.A1k.B14b.Eg.F139",
"a2tu.bg7.c2sw.d4k.i2.k135.l33.og.p2sx.ri.w2tv.x2tw.yk.z137.A1k.B14b.Eg.F139",
"a2tx.bg7.c2t2.d4k.he.k13e.l33.og.p4.ri.w2tv.x2ty.yk.z137.A1k.B16k.Eg",
"be.c2sv.d4k.i2.k135.p3o.w2tp.x2tz.A1k.B13b.Eg.Fcr",
"c8o.h4.kx8.l2.m4.pe.rq.w2u0.B9.Ee.F2u1",
"c8o.hg.k3.l2.n4.p3o.w2u2.y3.z2u3.B2u4.En.F2fr",
"c8o.hg.k3.l2.n4.p3o.w2u2.y3.z2u3.B2u4.E2u5.F2u6",
"he.k3.l2.n4.pw.w2u7.y3.z2u3.B2u8.Fj8",
"hg.k3.l2.n4.p3o.w2u7.y3.z2u3.B2u4.E2u9.F14",
"c8o.i2.k3.n4.p3o.w2u2.y3.z2u3.B2u4.Efh.F2ua",
"c2ub.i2.k3.n4.p3o.w2u7.y3.z2u3.B2u4.Efa.F2ua",
"c2uc.k3.n4.ph.w2u2.y3.z2u3.B2u4.Elb.Fb",
"i2.k3.l2.n4.p3o.w2u7.y3.z2u3.B2u4.Elb.F2ua",
"k3.l4k.n4.ph.w2u7.y3.z2u3.B2u4.Efa.Fb",
"c8o.hg.k3.n4.p3o.w2u2.y3.z2u3.B2u4.E2ud.F14",
"c8o.hg.k3.n4.p3o.w2u2.y3.z2u3.B2u4.E2ue.F1ja",
"c2uc.he.k3.n4.p3o.w2u7.y3.z2u3.B2u4.E2uf.F1h",
"c8o.hg.k3.n4.p3o.w2u2.y3.z2u3.B2u4.E26.F14",
"hg.k3.l2.n4.p3o.w2u7.y3.z2u3.B2u4.E2ug.F2u6",
"i2.k38.l2.m4.pw.r6.w2uh.z1x.B2ui.F29l",
"add.b5.d4k.he.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B16k.E3t",
"be.d4k.i2.k3w.l2.p3o.w13a.x36.B13b.E17y.Fcr",
"a1wf.kdf.l1k.oe.p4v.q1gn.w1gl.x10e.yk.B1gm.Fzp",
"hg.kdf.l2.oe.p4v.w1gl.B1gm.F1n",
"add.b5.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B14b.E3t.F139",
"be.d4k.i2.k3w.l2.p3o.w13a.x36.B13b.E17y.F13c",
"add.b5.d4k.i2.k3w.l33.og.pg.ri.w2uj.xgc.yk.z137.B14b.E3t.F139",
"be.d4k.i2.k3w.l2.pg.w2uj.x1bf.B13b.E17y.F13c",
"add.b5.d4k.he.k3w.l33.og.pg.ri.w2uj.xq.yk.z137.B16k.E3t",
"hg.kdf.l2.oe.p4v.w2uk.B1gm.F1n",
"a1wf.kdf.l1k.oe.p4v.q1gn.w2uk.x10e.yk.B1gm.Fzp",
"be.d4k.i2.k3w.l2.pg.w2uj.x1bf.B13b.E17y.Fcr",
"be.d4k.i2.k3w.l2.p5d.w180.x1bf.B13b.E17y.F13c",
"be.d4k.i2.k3w.l2.p5d.w180.x1bf.B13b.E17y.Fcr",
"a1wf.b5.d4k.he.k3w.l33.og.p5d.ri.w180.xq.yk.z137.B16k.E3t",
"a1wf.b5.d4k.i2.k3w.l33.og.p5d.ri.w180.xgc.yk.z137.B14b.E3t.F139",
"hg.kdf.l2.oe.p4v.w2ul.B1gm.F1n",
"a1wf.kdf.l1k.oe.p4v.q1gn.w2ul.x10e.yk.B1gm.Fzp",
"a1h7.c2um.k6w.n4.o4.pg.rq.w1eg.x2z.z12d.B2g5.F3u",
"c2um.he.k6w.n4.pe.rq.w1eg.x2z.B1hb",
"c2um.d2v.hg.kdf.n4.og.pe.rq.w2g4.x1qg.B1he.F1jz",
"a1h7.b4v.c2um.k6w.n4.pe.w1h9.x2z.B1ha.Fcr",
"a14x.c2um.he.k6w.l3t.n4.p71.w1ie.x7d.B1vf.E33",
"a1ic.c2um.he.k6w.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"c2um.d2v.hg.kdf.n4.og.pe.r18i.w2g4.x1qg.B1he.F21i",
"a1h7.b4v.c2um.k6w.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"c2um.d2v.hg.kdf.l33.n4.og.pe.r18i.w2g4.x1qg.B1he.F21i",
"a1h7.c2um.k6w.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B2g5.F3u",
"bt.c2un.i2.k38.n4.pgy.rq.w1ql.B1qm.Eg.F1qn",
"bt.c2uo.hg.k1h4.l33.n4.p4v.w2up.B1rs.F1gh",
"bh.c2uo.i2.k1q0.n4.pi9.ria.w2uq.z1sp.Fb9",
"bt.cu1.d4k.i2.k135.p3o.w13a.xsr.B13b.Eg.Fcr",
"csk.k1u.l33.oe.w13h.x13i.B13j.F4f",
"bg.c2uu.hg.k1u.oe.pe.w13k.x13i.B13j.En.F13l",
"c2uv.k1u.oe.pe.w13m.x13i.y6s.B13j.F13n",
"a13d.b5.c2uw.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"bt.c2ux.d71.hg.k2uy.ph.w1zz.x2uz.zh8.B13y.F2v0",
"a133.b5.c2v1.d4k.i2.k135.l33.og.p3o.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"bt.c2v2.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"bt.c2v3.he.kbr.oe.ph.w2v4.y8.B2v5.Fuj",
"bt.c2v3.he.kbr.oe.ph.w2v4.y8.B2v5.F2jy",
"c2uv.k1u.oe.pe.qjr.w13m.x13i.y8.B13j.F13n",
"c2v6.i2.k3.l1r0.pe.rq.w13t.z120.B1yq.E3t.F13v",
"c2uv.k1u.oe.pe.qjr.w2v7.x2v8.y8.B13j.F13n",
"c2v6.i2.k3.l1r0.pe.rq.w2v9.x2va.z120.B1yq.E3t.F13v",
"bt.c2v3.he.kbr.oe.ph.w2vb.x2va.y8.B2v5.Fuj",
"bt.c2v3.he.kbr.oe.ph.w2vb.x2va.y8.B2v5.F2jy",
"a2vc.b5.c2uw.d4k.he.k13e.l33.og.p4.ri.w2vd.x2ve.yk.z137.B16k.Eg",
"a2vf.b5.c2v1.d4k.i2.k135.l33.og.p3o.ri.w2vd.x2vg.yk.z137.B14b.Eg.F139",
"bt.cu1.d4k.i2.k135.p3o.w2vh.x2vi.B13b.Eg.Fcr",
"bt.c2ux.d71.hg.k2uy.ph.w2vj.x2vk.zh8.B13y.F2v0",
"bg.c2uu.hg.k1u.oe.pe.w2vl.x2v8.B13j.En.F13l",
"csk.k1u.l33.oe.w2vm.x2v8.B13j.F4f",
"c2uv.k1u.oe.pe.w2v7.x2v8.y6s.B13j.F13n",
"bt.c2v2.d4k.i2.k3w.p3o.w2vh.x2vn.B13b.Eg.F13c",
"c2uv.k1u.oe.pe.w2vo.x2vp.y6s.B13j.F13n",
"csk.k1u.l33.oe.w2vq.x2vp.B13j.F4f",
"bg.c2uu.hg.k1u.oe.pe.w2vr.x2vp.B13j.En.F13l",
"bt.cu1.d4k.i2.k135.p3o.w2vs.x2vt.B13b.Eg.Fcr",
"a2vu.b5.c2v1.d4k.i2.k135.l33.og.p3o.ri.w2vv.x2vw.yk.z137.B14b.Eg.F139",
"a2vx.b5.c2uw.d4k.he.k13e.l33.og.p4.ri.w2vv.x2vy.yk.z137.B16k.Eg",
"bt.c2ux.d71.hg.k2uy.ph.w2vz.x2w0.zh8.B13y.F2v0",
"bt.c2v2.d4k.i2.k3w.p3o.w2vs.x2w1.B13b.Eg.F13c",
"bt.c2v3.he.kbr.oe.ph.w2w2.x2w3.y8.B2v5.F2jy",
"bt.c2v3.he.kbr.oe.ph.w2w2.x2w3.y8.B2v5.Fuj",
"c2v6.i2.k3.l1r0.pe.rq.w2w4.x2w3.z120.B1yq.E3t.F13v",
"c2uv.k1u.oe.pe.qjr.w2vo.x2vp.y8.B13j.F13n",
"a13d.c1vb.he.ksr.l1k.n4.pg.rq.w1eg.x2z.A1k.B1hb",
"a13d.bg.c1vb.ksr.n4.o4.p2v.rq.w1eg.x2z.z12d.A1k.B1vc.F1vd",
"a13d.b4v.c1vb.ksr.l1k.n4.pg.w1h9.x2z.A1k.B1ha.Fcr",
"a13d.b46.c1vb.he.ksr.l3t.n4.p78.w1ve.x2z.A1k.B1vf.E33",
"hg.kdf.l2.w2w5.B2w6.E2w7.F2nh",
"hg.kdf.l2.w2w8.B2w9.E4r.F9i",
"hg.kdf.l2.w2wa.B2w9.E2lt.Fka",
"hg.kdf.l2.w2w5.B2w6.E119.Fel",
"c8o.hg.kdf.w2wa.B2w9.E11d.Fka",
"c8o.hg.kdf.w2w5.B2w6.E2wb.F2nh",
"c8o.hg.k3.w2wc.B2w6.E2m3.F2wd",
"c8o.hg.kdf.w2w5.B2w6.E2m7.Fel",
"c8o.hg.kdf.w2w8.B2w9.E2we.F9i",
"c8o.dt.f2.n4.og.pw.ri.w19e.xiv.y8.z2wf.Bn4.F2wg",
"f2.hg.kfv.l2.n4.oe.p2.qmk.w2wh.y8.B2wi.F11",
"c8o.f2.hg.kfv.l2.n4.p2.w2wj.F3m",
"dt.f2.l2.n4.og.pw.ri.w19e.xiv.y8.z2wf.Bn4.F2wg",
"bt.c1fk.i2.k1u.l2.n4.pgy.rq.w4x.B1fl.F1fm",
"add.bg.c2wk.he.k14y.n4.w18d.B2wl",
"c2wm.hg.k14y.n4.w2wn.B2wo.E33.F1gh",
"c2wk.hg.k14y.n4.w2d0.B2wo.E33.F14",
"add.bg.c2wp.g5b.hg.k14y.l2a.n4.oe.p4n.qjr.w2el.B2et.E4.F2wq",
"bg.g5b.k14y.l2.n4.oe.w2wr.B2d2.Fz0",
"bg.c2ws.g5b.hg.k1o.n4.oe.w2wt.B2cw.En.F1n",
"bg.c2wu.g5b.k1o.n4.oe.w2wv.B2cw.Ejq.F3a",
"c2ww.de.i2.kv.n4.pg.qqj.w1fy.xj6.y8.Ac.B2wx.F1z",
"bg.c2hp.de.hg.kv.n4.p2v.w137.y8.B2wx.E4.F1v8",
"c2wy.de.i2.kv.n4.pg.qqj.w1fy.xj6.y8.Ac.B2wx.F1z",
"c2wy.de.hg.kv.n4.p2v.w137.y8.B2wx.E4.F1az",
"c2wz.de.i2.kv.n4.pe.qqj.w1fy.xj6.y8.A2i.B2wx.F1z",
"be.c2wz.de.i2.kv.n4.pg.rq.w2bi.y8.A2i.B2wx.E4.Fb9",
"c2wz.de.i2.kv.n4.pe.qqj.w1l5.xj6.y8.A2i.B2wx.Fb9",
"c2x0.de.i2.kv.n4.qqj.rq.w57.xj6.y8.A2i.B2wx.F1z",
"c2x3.dg.i2.n4.og.pw.ri.w2x4.x2x5.y8.z2x6.B2x7.Ehb.F1x8",
"hg.kdf.la2.n4.oe.p1e.w2x8.x2x9.y8.B2xa.E2w7.F2xb",
"hg.kdf.la2.n4.oe.p1e.w2xc.x2x9.y8.B2xa.E4r.F2xd",
"c2xe.hg.kdf.l2i.n4.oe.p1e.w2x8.x2x9.y8.B2xa.E2xf.F2xg",
"c2xe.hg.kdf.n4.p1e.w2x8.x2x9.y8.B2xa.Eyx.F2xb",
"dg.i2.l25.n4.og.pw.ri.w2x4.x2x5.y8.z2x6.B2x7.Ehb.F1x8",
"hg.kdf.l25.n4.oe.p1e.w2x8.x2x9.y8.B2xa.E2xh.F2xg",
"c2xi.hg.kdf.l25.n4.oe.p1e.w2xc.x2x9.y8.B2xa.E4r.F2xd",
"add.c2xj.dg.i2.k1u.og.pg.ri.w1v.x2xk.y131.B2xl.F2m",
"c8o.i2.k2e8.oe.pg.w2xm.B1gz.F1e4",
"add.c2xj.dg.i2.k1u.pg.w2iy.x2xk.y131.B2xl.F19h",
"c2xn.hg.k74.oe.p4n.w1qc.y8.z1hn.B2xo.Eg.F2xp",
"bh.c2xq.k8x.oe.p4v.w13h.y8.B1yq.E33.F2xr",
"c2xs.i2.k3.l33.pe.rq.w13t.z120.B1yq.E3t.F13v",
"bh.c2xt.k2xu.oe.pe.qef.w13h.y8.B1yq.E33.F2xv",
"bh.c2xw.hg.k2xu.pg.w13h.B1yq.E33.F9i",
"a13d.b5.c2xx.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"bg.c2xx.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"a133.b5.c2xy.d4k.i2.k135.l33.og.p3o.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"bt.c2xz.k1u.oe.pvi.w13h.x13i.B13j.En.F2y0",
"c2xz.k1sj.l33.oe.w1sk.x13i.B13j.F4f",
"bg.c2y1.d4k.i2.k135.p3o.w13a.xsr.B13b.Eg.Fcr",
"bg.c2xx.d4k.i2.k3w.p3o.w2y2.x2y3.B13b.Eg.F13c",
"bg.c2y1.d4k.i2.k135.p3o.w2y2.x2y4.B13b.Eg.Fcr",
"a2y5.b5.c2xx.d4k.he.k13e.l33.og.p4.ri.w2y6.x2y7.yk.z137.B16k.Eg",
"a2y8.b5.c2xy.d4k.i2.k135.l33.og.p3o.ri.w2y6.x2y9.yk.z137.B14b.Eg.F139",
"c2xz.k1sj.l33.oe.w2ya.x2yb.B13j.F4f",
"bt.c2xz.k1u.oe.pvi.w2yc.x2yb.B13j.En.F2y0",
"bh.c2xt.k2xu.oe.pe.qef.w2yc.x2yd.y8.B1yq.E33.F2xv",
"bh.c2xw.hg.k2xu.pg.w2yc.x2yd.B1yq.E33.F9i",
"bh.c2xq.k8x.oe.p4v.w2yc.x2yd.y8.B1yq.E33.F2xr",
"c2xs.i2.k3.l33.pe.rq.w2ye.x2yd.z120.B1yq.E3t.F13v",
"c2xn.hg.k74.oe.p4n.w2yf.x2yd.y8.z1hn.B2xo.Eg.F2xp",
"c2xn.hg.k74.oe.p4n.w2yg.x2yh.y8.z1hn.B2xo.Eg.F2xp",
"bh.c2xw.hg.k2xu.pg.w2yi.x2yh.B1yq.E33.F9i",
"bh.c2xq.k8x.oe.p4v.w2yi.x2yh.y8.B1yq.E33.F2xr",
"c2xs.i2.k3.l33.pe.rq.w2yj.x2yh.z120.B1yq.E3t.F13v",
"bh.c2xt.k2xu.oe.pe.qef.w2yi.x2yh.y8.B1yq.E33.F2xv",
"a2yk.b5.c2xx.d4k.he.k13e.l33.og.p4.ri.w2yl.x2ym.yk.z137.B16k.Eg",
"a2yn.b5.c2xy.d4k.i2.k135.l33.og.p3o.ri.w2yl.x2yo.yk.z137.B14b.Eg.F139",
"bg.c2y1.d4k.i2.k135.p3o.w2yp.x2yq.B13b.Eg.Fcr",
"bt.c2xz.k1u.oe.pvi.w2yi.x2yr.B13j.En.F2y0",
"c2xz.k1sj.l33.oe.w2ys.x2yr.B13j.F4f",
"bg.c2xx.d4k.i2.k3w.p3o.w2yp.x2yt.B13b.Eg.F13c",
"a1ic.c2yu.he.k6w.l1k.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a1ic.b46.co8.he.k6w.l3t.n4.p4v.w1ve.x2z.A1k.B1vf.E33",
"a14x.be.c2yu.k6w.l1k.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B2g5.F2dj",
"a14x.b4v.c2yu.k6w.l1k.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"a1h7.b4v.c2yv.k6w.l2a.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"c2yv.he.k6w.l2a.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"c2yw.he.k6w.l2a.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a1h7.be.c2yx.k6w.l2a.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B2g5.F2dj",
"b4v.c2yy.hg.k74.l1j.n4.oe.pe.rq.w16e.y8.B1us.F2yz",
"b4v.c2z0.hg.k74.n4.oe.pe.rq.w16e.y8.B1us.F1ut",
"b4v.c2z1.hg.k74.n4.oe.pe.rq.w16e.y8.B1us.F1uu",
"b4v.c2z2.hg.k74.n4.oe.pe.rq.w16e.y8.B1us.F1uu",
"b4v.c2z0.hg.k74.l1j.n4.oe.pe.rq.w16e.y8.B1us.F2yz",
"b4v.c2yy.hg.k74.n4.oe.pe.rq.w16e.y8.B1us.F1ut",
"bt.c1oh.i2.k38.n4.pgy.rq.w1ql.B1qm.F1qn",
"bt.c2z6.hg.k7r.oe.w2z7.y8.B2v5.F1rt",
"bt.c2z6.he.kbr.oe.ph.w2z8.y8.B2v5.F2jy",
"bt.c2z6.hg.k7r.oe.p4n.w2z7.y8.B2v5.F1ut",
"bt.c2z6.he.kbr.oe.ph.w2z8.y8.B2v5.Fuj",
"bt.c2z9.i2.k38.n4.pgy.rq.w1w0.zc1.B1qm.Ee.F1qn",
"bt.c2z9.i2.k38.n4.pgy.rq.w1w0.zcf.B1qm.Ee.Fa3",
"i2.kv.l2.n4.q19.w2zb.B12.E2zc.F1a",
"c2zd.i2.kv.n4.oe.pw.qx.wwy.y8.Bz.E2ze.F11",
"hg.kv.l2.n4.oe.p1e.wx7.y8.B1f.E2zf.Fue",
"i2.kv.l2.n4.oe.pw.qx.w27a.y8.Bz.E2zg.F11",
"c2zd.hg.kv.n4.oe.ph.wwy.y8.B12.E2zh.F14",
"hg.kv.l2.n4.oe.pw.wx7.y8.B12.E2zi.F14",
"c2zd.i2.kv.n4.q1b.w2zj.B12.E2zh.F1d",
"hg.kv.l2.n4.oe.pw.w2zk.y8.B12.E2zl.F1n",
"he.kv.l2.n4.w27a.B1f.E2zm.F1h",
"i2.kv.l2.n4.oe.pw.qx.wxc.y8.Bz.E2zn.F11",
"c2zd.i2.kv.n4.q19.w2zb.B12.E2zh.F1a",
"c2zd.hg.kv.n4.p1e.wwy.B12.E2zh.F1l",
"i2.kv.l2.n4.q1b.wx7.B12.E2zo.F1d",
"c2zd.i2.ko.n4.pw.r15.wwy.xq.zr.B18.E2zg.Fu",
"c2zd.he.kv.n4.oe.p1e.w27a.y8.B1f.E2zp.F1h",
"c2zd.i2.kv.n4.oe.pw.qx.wxc.y8.Bz.E2zq.F11",
"he.kv.l2.n4.p1e.wx7.B1f.E2zm.Fet",
"c2zr.dg.g1q.h4.i2.j4.k3.l2.pg.r49.w2zs.x1w.B2zt.F2zu",
"c2zr.dg.g1q.h4.i2.j4.k3.og.pg.ri.w2zv.x1w.z2zw.B2zt.F2zx",
"c2zy.hg.l2.oe.p4n.wyn.Bm.E4.Fe4",
"c2zz.gk.hg.k3.oe.pe.rq.w1pd.B18.F300",
"c301.hg.k9n.pg.w302.x3.B274.Fgw",
"asd.c303.e4v.i2.k36.ph.qx.w304.xj6.ygp.B275.F1z",
"asz.c305.dg.e4v.hg.k1u.ph.r306.w1t2.x1q.yi.B307.F1az",
"c308.hg.p2v.rq.w4x.yk.B309.E25.F30a",
"be.c308.ko.pev.rrh.w30b.xil.yk.B231.E25.F1lx",
"asd.c30c.e4v.i2.k36.ph.qx.w304.xj6.ygp.B275.F1z",
"be.c30d.ko.pev.rrh.w30e.xj6.yk.B30f.E25.F1lx",
"asz.c30g.dg.e4v.hg.k1u.ph.r306.w1t2.x1q.ygp.B307.F1az",
"c30d.hg.pe.rrh.w6a.yk.B309.E25.F30h",
"asd.c30i.e4v.i2.k36.ph.qx.w304.xj6.ygp.B275.F1z",
"c1iq.he.kdf.n4.pg.w1rl.xql.A25.B1rm.Fet",
"c1iq.hg.k70.n4.p3o.w30j.B1lh.Eg.F185",
"c1iq.k1qj.n4.p2v.w1rl.xql.B1rn.Fcr",
"c1iq.hg.k70.n4.p2v.w2nc.B1lh.Eg.F1n",
"b1e.c30k.hg.k1gx.l33.oe.p4v.qrm.w30l.x30m.y8.B30n.E3o.F30o",
"bh.c30k.he.k1gx.pe.w30p.x30m.y8.A25.B1ym.Eh6",
"c30k.i2.k68.l43.pg.rq.w30q.x30r.z120.B1yq.E3t.F13v",
"bt.c30k.hg.kv.oe.p4v.w30s.x30m.y8.B30t.Ee.F30u",
"bt.c30k.hg.kv.p4v.w30v.x30m.y8.B30t.Ee.F1rv",
"a30w.bh.c30x.d4k.he.k13e.og.p4.ri.w30y.x30z.yk.z137.B1so.Eg",
"bg.c30x.hg.k1gx.oe.pg.w310.x30m.B1sm.En.F9i",
"c30x.hg.kdf.oe.p5x.w311.x30m.B1sh.E47.F1si",
"c30x.k1sj.l4r.oe.p4v.w312.x30m.B13j.F4f",
"bg.c30x.d4k.i2.k135.pg.w313.x314.B13b.Eg.Fcr",
"a315.b5.c30x.d4k.i2.k135.l33.og.pg.ri.w316.x317.yk.z137.B14b.Eg.F139",
"bg.c30x.d4k.i2.k3w.pg.w313.x318.B13b.Eg.F13c",
"bt.c30k.hg.kv.p4v.w31e.x31f.y8.B30t.Ee.F1rv",
"bh.c30k.he.k1gx.pe.w31g.x31f.y8.A25.B1ym.Eh6",
"c30k.i2.k68.l43.pg.rq.w31h.x31i.z120.B1yq.E3t.F13v",
"b1e.c30k.hg.k1gx.l33.oe.p4v.qrm.w31j.x31f.y8.B30n.E3o.F30o",
"bt.c30k.hg.kv.oe.p4v.w31k.x31f.y8.B30t.Ee.F30u",
"a31l.b5.c30x.d4k.i2.k135.l33.og.pg.ri.w31m.x31n.yk.z137.B14b.Eg.F139",
"a31o.bh.c30x.d4k.he.k13e.og.p4.ri.w31p.x31q.yk.z137.B1so.Eg",
"c30x.hg.kdf.oe.p5x.w31r.x31f.B1sh.E47.F1si",
"c30x.k1sj.l4r.oe.p4v.w31s.x31f.B13j.F4f",
"bg.c30x.hg.k1gx.oe.pg.w31t.x31f.B1sm.En.F9i",
"bg.c30x.d4k.i2.k135.pg.w31u.x31v.B13b.Eg.Fcr",
"bg.c30x.d4k.i2.k3w.pg.w31u.x31w.B13b.Eg.F13c",
"a133.b5.c30x.d4k.i2.k135.l33.og.pg.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"bg.c30x.d4k.i2.k3w.pg.w13a.x36.B13b.Eg.F13c",
"bg.c30x.d4k.i2.k135.pg.w13a.xsr.B13b.Eg.Fcr",
"bg.c30x.hg.k1gx.oe.pg.w320.x13i.B1sm.En.F9i",
"c30x.hg.kdf.oe.p5x.w1sg.x13i.B1sh.E47.F1si",
"c30x.k1sj.l4r.oe.p4v.w1sk.x13i.B13j.F4f",
"a13d.bh.c30x.d4k.he.k13e.og.p4.ri.w1sn.xx8.yk.z137.B1so.Eg",
"bh.c30k.he.k1gx.pe.w321.x13i.y8.A25.B1ym.Eh6",
"c30k.i2.k68.l43.pg.rq.w1ss.z120.B1yq.E3t.F13v",
"b1e.c30k.hg.k1gx.l33.oe.p4v.qrm.w322.x13i.y8.B30n.E3o.F30o",
"bt.c30k.hg.kv.oe.p4v.w323.x13i.y8.B30t.Ee.F30u",
"bt.c30k.hg.kv.p4v.w324.x13i.y8.B30t.Ee.F1rv",
"c2uo.hg.k1h4.n4.p4v.w2up.B1rs.F1gh",
"c325.i2.k53.n4.w2ij.x36.B326.E33.F327",
"c328.he.kdf.n4.w2ij.x329.A25.B1rm.Fet",
"c328.k1qj.n4.pg.w2ij.x329.B1rn.Fcr",
"c32a.hg.k53.n4.pg.w32b.x32c.zh8.B32d.F1rt",
"c32k.i2.k38.n4.pxo.rq.w32l.x18k.z32m.Eg.Fa3",
"c32k.i2.k38.n4.pxo.rq.w32l.x18k.zc1.Eg.Fj2",
"c32n.d4.i2.k53.p2v.qmr.w222.x29.y8.B223.F1z",
"c1im.he.knq.l4k.ph.wb2.z32o.E71.F2jy",
"asm.e4v.hg.kdy.l2.pe.wn9.x2z.yi.Eg.F1az",
"c35.hg.kbf.la2.w1qc.z32p.E71.F1is",
"he.knq.l2i.ph.wh7.E71.F2jy",
"c35.hg.kbf.la2.p3o.w1qc.z32p.E71.F1is",
"c35.hg.kdy.p21.w11v.Eg.Fbk",
"he.kdy.la2.p21.wc7.zcf.Eg.F32q",
"c32s.d3o.i2.n4.p1e.rq.s4.w32t.xk.y8.z32u.B32v.Fbu",
"c8o.e4v.gj6.hg.k9z.la2.m4.n4.p4n.r4p.w2mq.z32w.A25.B32x.E43.F32y",
"i2.kgc.l25.n4.og.p1e.ri.w32z.x130.y8.Ac.Bm.E330.F2zx",
"c331.hg.m4.n4.ph.w332.z2iv.Ac.B1fb.E43.F333",
"hg.l2i.n4.pw.w332.z2iv.Ac.B1fb.Eji.F334",
"c335.e4v.gj6.m4.n4.pe.rq.w336.z120.Ac.B32x.E46.Fa3",
"c337.hg.l2.m4.n4.pe.w332.yi.z1hn.Ac.B1fb.E338.F2u6",
"c331.he.l2i.m4.n4.p1e.w332.z2iv.Ac.B1fb.E339.F18m",
"c32s.i2.kgc.n4.og.p1e.ri.w32z.x130.y8.Ac.B33a.E33b.F2zx",
"c33c.e4v.gj6.hg.k9z.la2.m4.n4.p4n.r4p.w332.z32w.Ac.B32x.F32y",
"d3o.i2.l2i.n4.p1e.rq.s4.w32t.xk.y8.z32u.B32v.Fbu",
"d3o.i2.l2i.n4.pw.rq.s4.w33d.x4p.y8.z32u.Aa2.Fbu",
"c32s.i2.n4.og.pw.ri.w33d.x4p.y8.z32u.Aa2.E33e.F2zx",
"c331.hg.m4.n4.p1e.w33f.z2iv.Aa2.B1fb.E2qv.F333",
"c8o.e4v.gj6.hg.k9z.la2.m4.n4.ph.r33g.w33h.z32w.Aa2.B32x.E33i.F32y",
"i2.l25.n4.og.pw.ri.w33d.x4p.y8.z32u.Aa2.E33e.F2zx",
"c337.hg.l2.m4.n4.w33j.yi.z1hn.Aa2.B1fb.E33k.F2u6",
"hg.l2i.n4.pdk.w33j.z2iv.Aa2.B1fb.E33l.F334",
"c33c.e4v.gj6.hg.k9z.la2.m4.n4.ph.r33g.w33m.z32w.Aa2.B32x.E33n.F32y",
"c335.e4v.gj6.hg.m4.n4.pe.rq.wc7.z120.Aa2.B32x.E27m.Fa3",
"c331.he.l2i.m4.n4.pdk.w33j.z2iv.Aa2.B1fb.E33o.F18m",
"c32s.d3o.i2.n4.pw.rq.s4.w33d.x4p.y8.z32u.Aa2.Fbu",
"c1j7.dg.i2.kdf.p21.q2x.rq.wkh.x130.y131.B132.Fb9",
"bg.c1ig.d4k.i2.ks0.pe.w33p.x36.B13b.E6b.Fcr",
"c1ig.d4k.i2.ks0.pe.rq.w33p.x36.zcf.B33q.E3t.F204",
"c1j7.dg.i2.kdf.p4v.q2x.rq.wkh.x130.y131.B132.Fb9",
"c1ig.d2i.i2.ks0.pe.rq.w33r.x1ab.zcf.B33q.E3t.F204",
"bg.c1ig.d2i.i2.ks0.pe.w33s.x1ab.B13b.E6b.Fcr",
"c1j7.dg.i2.kdf.pe.q2x.rq.wkh.x130.y131.B132.Fb9",
"bg.c1ig.d2i.i2.ks0.pg.w33t.x33u.B13b.E6b.Fcr",
"c1ig.d2i.i2.ks0.pg.rq.w33s.x33u.zcf.B33q.E3t.F204",
"be.c2f8.dg.i2.kdf.n4.p4v.qef.rq.wkh.x130.y131.Ac.B132.F1z",
"c33v.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"b4n.c1xw.i2.kdf.l33.n4.oe.w1q1.y3.B1py.E5v.F4f",
"be.c33x.i2.kdy.n4.oe.p4.rq.wtb.z3q.B33y.Ea2.Fb9",
"bh.c33z.hg.kbm.l33.n4.pe.w340.B341.E43.F342",
"b21.c33z.hg.kbm.l33.n4.pe.w340.B341.E43.F343",
"bh.c33z.hg.kbm.l33.n4.pe.w340.B341.E43.F344",
"b4v.c345.d4k.i2.k3w.p1wk.rq.w17w.xsr.y4p.B13b.E6b.Fb9",
"be.c345.d4k.i2.k3w.p1wk.w1wb.x36.B13b.E6b.Fcr",
"a133.b5.c346.d4k.i2.k3w.l33.og.p1wk.ri.w1wb.x23.yk.zcf.B347.E3t.F348",
"be.c346.he.ksr.pg.w349.x1wc.B1wd.E3t",
"be.c345.d4k.i2.k3w.p3o.w34a.x36.B13b.E6b.Fcr",
"be.c346.he.ksr.p5t.w34b.x1wc.B1wd.E3t",
"a133.b5.c346.d4k.i2.k3w.l33.og.p3o.ri.w34a.x23.yk.zcf.B347.E3t.F348",
"be.c345.d4k.i2.k3w.p2v.w34c.x70.B13b.E6b.Fcr",
"b4v.c345.d4k.i2.k3w.pg.rq.w34d.x1u.y4p.B13b.E6b.Fb9",
"be.c346.he.ksr.p4.w34c.xfv.B1wd.E3t",
"a1wf.b5.c346.d4k.i2.k3w.l33.og.p2v.ri.w34c.xfv.yk.zcf.B347.E3t.F348",
"c34e.hg.k2w.lc.pgy.B34f.E3t.F1ai",
"c34g.dg.i2.kdf.n4.ph.q2x.w57.xex.y8.B17o.F17p",
"c34e.hg.k2w.lc.pe.B34h.Eg.F1az",
"c34g.dg.i2.kdf.n4.p21.q2x.w57.xex.y8.B17o.F17p",
"c34e.hg.k2w.lc.p4n.B34f.E3t.F1ai",
"a34i.bg.c8o.he.k3.p71.w16e.xq.B34j.Fj8",
"a34i.bg.he.k3.l2.w34k.xq.B34l.Fj8",
"k3.l2.n4.oe.w34m.x159.B15k.Fz0",
"c8o.k1uk.l2.n4.oe.pvi.q15d.w34n.x297.B34o.Ejq.F111",
"c8o.k3.l1k.n4.w34p.x159.B34q.E6c.Fa7",
"bg.c8o.hg.k1uk.n4.oe.p71.w34r.x64.B34s.En.F34t",
"bg.c8o.hg.k1uk.n4.oe.w15h.x159.B15a.Ed0.F15i",
"bg.c8o.k1uk.n4.oe.pe.q15d.w34n.x64.B15a.E26.F24t",
"bg.c8o.hg.k1uk.n4.oe.w34r.x159.B15a.En.F14",
"c8o.k3.l1k.n4.oe.w34p.x159.B15a.Ec9.Fa7",
"hg.k3.l2.n4.oe.p4n.w34u.x159.y8.B34v.F185",
"c8o.hg.k3.n4.oe.p4n.w34u.x159.y8.B34w.F185",
"bg.hg.k3.l2.n4.p4n.w34x.x159.y8.B34y.Ea6.F2qt",
"bg.c8o.hg.k3.n4.p4n.w34x.x159.y8.B34z.F2qt",
"c2fh.hg.k8x.oe.pg.w350.x351.y8.B15p.En.F14",
"k70.l2.pg.w352.x351.y8.B15q.Ea2.F13v",
"bh.c8o.k8x.pg.rrh.w353.x351.y8.B15p.E4.F354",
"b2v.c355.k15t.pe.w356.x357.B15w.E15x.F15y",
"c8o.k8x.pg.rq.w358.x351.y8.zrj.B15p.E1j.Fc3",
"b2v.c355.hg.k8x.oe.pg.w359.x351.y8.B15p.E4k.F15i",
"bt.c8o.k8x.oe.pg.q9k.w35a.x351.y8.B15p.E25.F10k",
"a35b.b2v.c8o.k8x.l4k.pg.q163.w35c.x351.y8.B15p.Er7.F111",
"be.c2fh.hg.k8x.oe.pg.q9k.w350.x351.y8.B15p.Ea2.F17t",
"b2v.c2fh.k8x.oe.pg.q9k.w350.x351.y8.B15p.Ea2.F24t",
"bt.c8o.k8x.oe.pg.q9k.w35a.x351.y8.B15p.E25.F11",
"c8o.hg.k1u.p4v.w35d.E4r.Fl3",
"c35e.dg.i2.kdf.p4v.qef.rq.wkh.x130.y131.B132.F1z",
"c35e.dg.i2.kdf.pe.qef.rq.wkh.x130.y131.B132.F1z",
"c8o.hg.k1u.pe.w35d.E4r.Fl3",
"c35e.dg.i2.kdf.pg.qef.rq.wkh.x130.y131.B132.F1z",
"c8o.hg.k1u.p3o.w35d.E4r.Fl3",
"c35f.hg.kdf.l2.p4v.w35g.B35h.F1r7",
"b1e.c2gh.he.kdf.l4r.w155.B35i.E3t",
"b1e.c1cr.hg.k1u.l33.p4v.rq.w1hv.B35i.F21a",
"b1e.c35j.hg.kdf.l4r.p4v.w35g.B35i.F185",
"b1e.c35j.hg.kdf.l4r.p4v.w35k.B35i.F35l",
"c35m.i2.k36.n4.p3o.w35n.x35o.B35p.Fcr",
"c8o.i2.k36.n4.p3o.w35n.x35o.B35q.Fcr",
"c35r.hg.k36.n4.p3o.w35s.x35o.B35t.Fak",
"c35u.k53.n4.oe.r18i.w35v.x18k.y8.B1y.E1rf.F196",
"kdy.l2.n4.pg.rq.wcf.y8.B18.E4.F35w",
"c35x.he.k53.n4.ph.r18i.w1kc.x18k.B1y.E6c.Fet",
"k53.l2.n4.pnh.r18i.w35v.x18k.B1y.E8f.Fyd",
"ao3.c2g0.dg.e4v.hg.k3.ph.wcf.x9n.ymr.B29h.F1az",
"c35x.hg.k53.n4.r18i.w2fx.x18k.B1y.E18o.F14",
"c35u.k53.n4.oe.r18i.w201.x18k.y8.B1y.E2l4.F1df",
"c35y.hg.k53.n4.p2v.r18i.w2l3.x18k.B1y.Ekx.F1i5",
"c35u.hg.k53.n4.pg.r18i.w1kc.x18k.B1y.E2mk.F35z",
"c360.he.k5b.oe.p4n.wc4.y8.B18.E361.F2jy",
"i2.k3.l2.oe.pgy.q6x.w362.B363.F24t",
"i2.k3.l2.oe.p4v.q6x.w364.B365.Ea6.F366",
"be.c367.i2.k3.oe.p4v.q6x.w364.B368.En.F366",
"c367.i2.k3.l25.oe.p4v.q6x.w369.B36a.Er7.F36b",
"hg.kdy.l2.oe.pi0.rq.w1nu.B1jh.F154",
"c36c.hg.l2.o4.rq.w36d.B1jl.Eg.F1w2",
"c36e.hg.kdy.l2.pdz.w1gy.B1jl.Eg.F1hx",
"c36f.he.kdy.l4k.pg.w1gy.B1jl.Eg.F18m",
"c36g.hg.l2.o4.rq.w36d.B1jl.Eg.F1w2",
"c8o.i2.kdy.oe.p4n.q36h.w1in.yil.B36i.F11",
"c8o.i2.kdy.oe.p4n.q36j.w1in.yil.B36i.F11",
"c8o.i2.kdy.oe.p4n.q36k.w1in.yil.B36i.F11",
"c8o.i2.kdy.oe.p4n.qlo.w1in.yil.B36i.F11",
"c8o.i2.k38.pgy.rq.w1ix.B9.Fa3",
"c8o.hg.ksr.l2.m4.pe.w36o.z1s.B18.E61.Fmc",
"c8o.hg.ksr.l2.m4.pe.w36o.z1s.B18.E36p.F2fn",
"c8o.hg.ksr.l2.m4.pe.w36o.z1s.B18.E33i.F13l",
"c8o.hg.ksr.l2.m4.pe.w36o.z1s.B18.Ehb.F3m",
"c8o.ksr.l2.m4.oe.p4n.qnm.w36q.y8.z1s.B18.E33o.F36r",
"c8o.hg.ksr.l2.m4.pe.qnm.w36q.z1s.B18.E33o.F36s",
"c36t.hg.ksr.l2.m4.pe.w36o.z1s.B18.E36u.F216",
"c8o.hg.ksr.l2.m4.pe.q1r.w36o.z1s.B18.E36v.F36w",
"c8o.hg.ksr.l2.m4.pg.rq.w36o.z1s.B18.Ehb.F2nd",
"ao3.b5.c370.d4k.i2.k3w.l33.og.p3o.r3d.w371.xwi.yk.z372.B373.Eg.F374",
"bg.c8o.k6w.oe.p46.q375.w13k.x13i.B1gm.F376",
"c8o.k3w.l33.oe.p1bl.w13k.x13i.B13j.En.F4f",
"bt.c370.d4k.i2.k3w.p3o.w13a.x36.B13b.E33.F13c",
"a1wf.b5.c370.d4k.i2.k3w.l33.og.p3o.ri.w377.x23.yk.z137.B1m0.Eg.F3u",
"bt.c370.d4k.i2.k3w.p3o.w13a.x36.B13b.E33.Fcr",
"i2.k3.l25.pe.rq.w13t.z120.B16b.E33.F13v",
"a378.b5.c370.d4k.i2.k3w.l33.og.p13.ri.w379.x37a.yk.z137.B1m0.Eg.F3u",
"bt.c370.d4k.i2.k3w.p13.w37b.x37c.B13b.E33.Fcr",
"a37d.b5.c370.d4k.i2.k3w.l33.og.p13.r3d.w37e.x37f.yk.z372.B373.Eg.F374",
"bt.c370.d4k.i2.k3w.p13.w37b.x37c.B13b.E33.F13c",
"bg.c8o.k6w.oe.p1k.q375.w37g.x37h.B1gm.F376",
"c8o.k3w.l33.oe.p13.w37g.x37h.B13j.En.F4f",
"i2.k3.l25.pe.rq.w37i.x37j.z120.B16b.E33.F13v",
"i2.k3.l25.pe.rq.w37k.x37l.z120.B16b.E33.F13v",
"a37m.b5.c370.d4k.i2.k3w.l33.og.p46.ri.w37n.x37o.yk.z137.B1m0.Eg.F3u",
"a37p.b5.c370.d4k.i2.k3w.l33.og.p46.r3d.w37q.x37r.yk.z372.B373.Eg.F374",
"bt.c370.d4k.i2.k3w.p46.w37s.x37t.B13b.E33.Fcr",
"bg.c8o.k6w.oe.p2a.q375.w37u.x37v.B1gm.F376",
"c8o.k3w.l33.oe.p46.w37u.x37v.B13j.En.F4f",
"bt.c370.d4k.i2.k3w.p46.w37s.x37t.B13b.E33.F13c",
"he.k6w.l2.n4.p3o.rq.w1ij.x29.B37w",
"b46.c8o.he.k6w.l3t.n4.p3o.w1ij.x29.B1vf.E33",
"c8o.ksr.n4.o4.p3o.rq.w1ij.x29.z12d.B2g5.F2dj",
"b4v.c8o.k6w.l1k.n4.p3o.w1ij.x29.B1ha.Fcr",
"be.c8o.d5t.k1kx.n4.og.ph.rq.w37x.z37y.B1he.F1qh",
"ahc.be.c8o.k6w.l2a.n4.o4.pg.rq.w1eg.x2z.z12d.A1k.B2g5.F2dj",
"c8o.he.k6w.l2a.n4.pe.rq.w1eg.x2z.A1k.B1hb",
"a37z.he.k6w.l2.n4.pe.rq.w1eg.x7d.A1k.B1hb",
"ahc.b4v.c8o.k6w.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"be.c8o.d5t.kdf.n4.og.p4n.rq.w1qf.x1qg.B1he.F1qh",
"a14x.b4v.c8o.k6w.l1k.n4.pe.w1h9.x2z.A1k.B1ha.Fcr",
"a14x.c8o.ksr.n4.o4.p71.rq.w1eg.x2z.z12d.A1k.B2g5.F2dj",
"a1ic.b46.c8o.he.k6w.l3t.n4.p4v.w1ve.x2z.A1k.B1vf.E33",
"a1ic.he.k6w.l2.n4.pe.rq.w1eg.x2z.A1k.B37w",
"b2a.c380.i2.k1u.n4.pgy.w2bi.B381.E4n.F382",
"c8o.i2.k1u.n4.p4v.w383.B381.E1ds.F384",
"c380.d4.i2.k53.p21.w1v.x3.y8.B385.E4n.F17p",
"c20n.he.kk.n4.oe.p5.s4.v4.w386.z1hn.Bgu",
"b2a.c387.i2.k1u.n4.p21.w121.B381.Edz.F382",
"c8o.i2.k1u.n4.p4v.w2bi.B381.E388.F384",
"c387.d4.i2.k53.p21.w1v.x3.y8.B385.Edz.F17p",
"c20n.he.k9n.n4.oe.p1e.s4.v4.w386.z1hn.Bgu.En.F1ex",
"he.kk.l2.n4.oe.pdp.s4.v4.w386.z1hn.Bgu.Er7",
"c389.he.k9n.l2a.n4.oe.p1e.s4.v4.w386.z1hn.Bgu.E4b.F38a",
"b2a.c38b.i2.k1u.n4.pgy.w121.B381.Egy.F382",
"c38b.d4.i2.k53.p21.w1v.x3.y8.B385.Egy.F17p",
"c8o.i2.k1u.n4.p4v.w2bi.B381.E38c.F384",
"he.k9n.l2.n4.oe.p1e.s4.v4.w386.z1hn.Bgu.Ea6.F1ex",
"c38d.he.k9n.l2.n4.og.p1e.s4.v4.w386.z4x.B38e.E4k",
"i2.kk.l2.n4.pw.rq.s4.w1lv.x38.y8.z1hn.Bk6.E33i.F38f",
"c38g.i2.kk.n4.pe.qrh.s4.w38h.x38.y8.z1hn.Bk6.E38i.F384",
"c38j.i2.kk.n4.p21.qrh.s4.w38h.x38.y8.z1hn.Bk6.E38k.F3a",
"i2.kk.l2.n4.pw.qrh.s4.w38l.x38.y8.z1hn.Bk6.E61.F3a",
"c38g.i2.kk.n4.rq.s4.w38m.y8.z1hn.B38n.Ehb.Fa3",
"c38o.i2.kk.n4.pfm.qrh.s4.w38h.x38.y8.z1hn.Bk6.E36u.F3a",
"bg.c2o4.d2v.hg.k14y.pe.w38p.x7h.y8.B38q.Ee.Fz7",
"c2o4.hg.kv.pe.rq.w38r.B38s.Ee.F38t",
"c2sg.i2.k3.l3t.pe.rq.wtb.z120.B1gi.E33.F13v",
"c2sg.ksr.oe.pg.q1m8.w1m9.y8.B38u.E4.F11",
"add.b5.c38v.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B1m0.Eg.F3u",
"c38v.k3w.l33.oe.p1bl.w13k.x13i.B1gm.F4f",
"bt.c38v.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"a13d.b5.c38v.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"b21.c38v.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.Fcr",
"c2o4.hg.kv.pe.rq.w38w.x14e.B38s.Ee.F38t",
"c2sg.i2.k3.l3t.pe.rq.w38x.x14e.z120.B1gi.E33.F13v",
"c2sg.ksr.oe.pg.q1m8.w38y.x14e.y8.B38u.E4.F11",
"bg.c2o4.d2v.hg.k14y.pe.w38z.x390.y8.B38q.Ee.Fz7",
"a140.b5.c38v.d4k.he.k13e.l33.og.p4.ri.w141.x142.yk.z137.B16k.Eg",
"c38v.k3w.l33.oe.p1bl.w145.x144.B1gm.F4f",
"b21.c38v.d4k.i2.k3w.p3o.w391.x148.B13b.Eg.Fcr",
"a392.b5.c38v.d4k.i2.k3w.l33.og.p3o.ri.w141.x393.yk.z137.B1m0.Eg.F3u",
"bt.c38v.d4k.i2.k3w.p3o.w391.x148.B13b.Eg.F13c",
"c2sg.ksr.oe.pg.q1m8.w394.x395.y8.B38u.E4.F11",
"c2sg.i2.k3.l3t.pe.rq.w396.x395.z120.B1gi.E33.F13v",
"c2o4.hg.kv.pe.rq.w397.x395.B38s.Ee.F38t",
"bg.c2o4.d2v.hg.k14y.pe.w398.x399.y8.B38q.Ee.Fz7",
"a39a.b5.c38v.d4k.i2.k3w.l33.og.p3o.ri.w39b.x39c.yk.z137.B1m0.Eg.F3u",
"b21.c38v.d4k.i2.k3w.p3o.w39d.x39e.B13b.Eg.Fcr",
"bt.c38v.d4k.i2.k3w.p3o.w39d.x39e.B13b.Eg.F13c",
"c38v.k3w.l33.oe.p1bl.w39f.x39g.B1gm.F4f",
"a39h.b5.c38v.d4k.he.k13e.l33.og.p4.ri.w39b.x2vy.yk.z137.B16k.Eg",
"a1wf.c23r.dg.hg.k53.l25.w39i.x3.yk.B23q.E4.Fog",
"c39j.hg.kv.p3o.w1nc.B39k.E4v.F1xe",
"c39j.hg.kv.p3o.w39l.B39k.E4v.F1l",
"c39m.hg.kv.p4v.w39n.B39o.Ee.F1r7",
"c39j.hg.kv.pe.w39l.B39k.E4v.F1l",
"c39j.hg.kv.pe.w1nc.B39k.E4v.F1xe",
"c39j.hg.kv.p3o.w39p.B39k.E4v.F1l",
"add.c39q.d2v.hg.k9n.p21.wc7.x23.y8.B39r.E3t.Fog",
"ao3.c39s.d2v.i2.k3.p1e.qer.w120.xs0.y8.B2gb.F17p",
"ao3.c39s.d2v.e4v.hg.ksr.wn9.x39t.yi.B2gb.F218",
"ao3.c39s.d2v.e4v.hg.ksr.pdz.wn9.x39t.yi.B2gb.F1az",
"c39u.hg.k7r.l1k.og.pi9.rq.w39v.y8.z1hn.F2jf",
"c39w.i2.kwi.p5.w39x.E4.F39y",
"c39m.hg.kv.pdz.w39n.B39o.Ee.F1l",
"c39m.he.k36.pe.wlp.B39o.Ee",
"c39m.hg.kv.lc.pdz.w39n.B39o.Ee.F1r7",
"c39z.i2.k3a0.pgy.rq.w3a1.B3a2.E4.Fj2",
"c3a3.i2.k3.w3a4.xs0.B3a5.E4r.Fcr",
"ao3.c3a6.d2v.hg.k53.ph.w57.xs0.yi.B3a7.F218",
"c3a8.hg.kdy.oe.pi0.rq.w1nu.B1jh.Ftu",
"c3a9.hg.l1k.w3aa.B1jl.E4v.F1kn",
"c3ab.dt.he.kdy.w3ac.x3.B3ad.Ee",
"add.c3ae.hg.kdf.l2i.pdz.w1vh.x23.B9.Ee.Fog",
"add.c23p.d4.e2.hg.k53.wdg.x1x2.yk.B23q.F1az",
"add.c23r.d4.e2.hg.k53.l25.wkl.x1x2.yk.B23q.Fog",
"a1wf.c23r.dg.hg.k53.l25.w57.x23.yk.B23q.E4.Fog",
"add.c23r.d4.et.hg.k53.l25.wkl.x1x2.yk.B23q.Fog",
"add.c23p.d4.et.hg.k53.p4n.w57.x1x2.yk.B23q.F1az",
"c3ai.dg.i2.k3.p1e.qer.w120.x3.y8.B2gb.F17p",
"ao3.c8o.d4.i2.k36.pdz.rq.w3aj.x1qj.y131.B3ak.F1z",
"c3al.hg.kj6.wb2.x70.B3am.E17y.Fog",
"c1iq.hg.kv.n4.w3an.B3ao.E4.F73",
"c1iq.hg.kv.n4.w3ap.B3ao.E4.F1az",
"c1iq.he.kv.n4.wr4.B3ao.E6c",
"c3aq.i2.k3.lxh.pe.rq.w13t.z120.B3ar.E3t.F13v",
"c3as.hg.k1sj.oe.p4v.w3at.x13i.B13j.En.Fbk",
"bg.c3as.hg.k3c.oe.p4v.w1h9.x13i.B1gm.F14",
"be.c3au.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.Fcr",
"be.c3au.d4k.i2.k3w.p3o.w13a.x36.B13b.Eg.F13c",
"add.b5.c3au.d4k.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.B14b.Eg.F139",
"c360.d3o.hg.k1bf.pi0.w4x.x29q.y1r.B1bi.E4.F1az",
"a13d.b5.c3au.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.B16k.Eg",
"be.c3au.d4k.i2.k3w.p9e.w3av.x3aw.B13b.Eg.Fcr",
"be.c3au.d4k.i2.k3w.p9e.w3av.x3aw.B13b.Eg.F13c",
"bg.c3as.hg.k3c.oe.pe.w3ax.x3ay.B1gm.F14",
"c3as.hg.k1sj.oe.pe.w3az.x3ay.B13j.En.Fbk",
"a3b0.b5.c3au.d4k.i2.k3w.l33.og.p9e.ri.w3b1.x3b2.yk.z137.B14b.Eg.F139",
"a3b3.b5.c3au.d4k.he.k13e.l33.og.pc.ri.w3b1.x3b4.yk.z137.B16k.Eg",
"c360.d3o.hg.k1bf.w3b5.x3b6.y1r.B1bi.E4.F1az",
"c3aq.i2.k3.lxh.pe.rq.w3b7.x3b8.z120.B3ar.E3t.F13v",
"a3b9.b5.c3au.d4k.i2.k3w.l33.og.py9.ri.w3ba.x3bb.yk.z137.B14b.Eg.F139",
"be.c3au.d4k.i2.k3w.py9.w3bc.x3bd.B13b.Eg.F13c",
"c360.d3o.hg.k1bf.p4v.w3be.x3bf.y1r.B1bi.E4.F1az",
"bg.c3as.hg.k3c.oe.pg.w3bg.x3bh.B1gm.F14",
"c3as.hg.k1sj.oe.pg.w3bi.x3bh.B13j.En.Fbk",
"a3bj.b5.c3au.d4k.he.k13e.l33.og.p25.ri.w3ba.x3bk.yk.z137.B16k.Eg",
"be.c3au.d4k.i2.k3w.py9.w3bc.x3bd.B13b.Eg.Fcr",
"c3aq.i2.k3.lxh.pe.rq.w3bl.x3bm.z120.B3ar.E3t.F13v",
"c3bn.i2.n4.pg.rq.w121.B18.F3bo",
"c3bn.i2.n4.pg.rq.w3bp.B18.F3bq",
"c3br.hg.k13e.lc.n4.pg.rj9.w3bs.B3bt.Eyx.Fhr",
"hg.kj6.ln.n4.pdz.rj9.w3bu.B3bv.E2m7.F1vt",
"c8o.i2.k13e.n4.p4.rj9.w3bw.B3bt.E4r.F2mr",
"c3br.i2.k13e.l2a.n4.p4.rj9.w3bs.B3bt.E11d.Ffo",
"c3bx.k13e.n4.py9.rj9.w3by.B3bv.E2w7.F11g",
"c3c2.i2.k1h4.n4.p5x.rq.w3c3.z3c4.B3c5.Ee.F3c6",
"c3c7.hg.kbr.n4.pdz.w3c8.zh8.F1rt",
"c3c2.i2.k1h4.n4.pg.rq.w3c3.z3c4.B3c9.Ee.F3ca",
"c3c2.i2.k1h4.n4.p13.rq.w3c3.z3c4.B3cb.Ee.F3cc",
"c3c7.hg.k74.n4.ph.w3cd.zh8.F1ut",
"c3cg.hg.k2de.l25.n4.oe.pdz.w3ch.y8.B3ci.F1yn",
"c3cj.i2.kv.l2a.n4.ph.w3ck.B3cl.E6c.F2xv",
"c3cg.hg.k1q4.l25.n4.oe.pw.w3ch.y8.B3ci.F3cm",
"c3cn.i2.k2de.lc.n4.pw.q3co.w3cp.B3cq.F3cr",
"c3cj.i2.kv.l2.n4.ph.q19.w2kp.B3cl.E1g8.F3cs",
"c3cg.he.k70.l25.n4.oe.pnh.w3ch.y8.B3ci.Fwg",
"c3cg.he.k70.l25.n4.oe.pi9.w3ct.y8.B3ci.Fsv",
"c3cg.hg.k2de.l25.n4.oe.pdz.w3ch.y8.B3ci.Fjt",
"be.c35.i2.k2de.l2.p3cu.q3cv.s4.t4.v4.w3cw.x3cx.An.B3cy.F1x8",
"be.c1ln.i2.k2de.l2.p3cu.q3cv.s4.t4.v4.w3cw.x3cx.An.B3cy.F1x6",
"be.c1lq.i2.k2de.l2.p3cu.q3cv.s4.t4.v4.w3cw.x3cx.An.B3cy.F1x7",
"c3cz.he.kdf.n4.pe.w1rl.x1ab.A25.B1rm.Fet",
"c3cz.hg.k70.n4.p4v.w2nc.B1lh.Eg.F1jz",
"c3cz.k1qj.n4.pg.w1rl.x1ab.B1rn.Fcr",
"c3cz.hg.k70.n4.p4v.w2nc.B1lh.Eg.Fv4",
"bh.c8o.i2.k1q0.n4.pi9.ria.w2uq.z1sp.Fb9",
"c8o.hg.kbf.n4.p1e.w2n8.B1vm.F3m",
"bt.c8o.i2.k38.n4.pgy.rq.w3d0.B1qm.F1qn",
"c3d2.he.kdy.w3d3.B3d4.Ee",
"c3d2.hg.kdy.l2.ph.w3d5.B3d4.Ee.F2fn",
"c3d6.i2.knq.oe.ph.w3d7.B3d8.F1dj",
"knq.l2.oe.p1e.w3d7.B3d8.Er7.F1dj",
"c3d6.he.i2.knq.oe.ph.w3d7.B3d9.F1h",
"c3d2.hg.kdy.w3d5.B3d4.Ee.F2ll",
"c3d2.hg.kdy.w3d5.B3d4.Ee.Fmc",
"he.kdy.l2.ph.w3da.B3d4.Ee",
"c3dh.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"bg.c3dh.d2v.hg.k36.l33.n4.p6q.ri.w3di.x1ei.B1ej.F1jz",
"c3dh.he.kj6.l4r.n4.pg.rq.w1eg.x2z.A25.B3dj",
"be.c3dk.hg.kdf.n4.pg.w1su.B39k.E4v.F185",
"be.c3dk.he.k74.n4.oe.w3dl.y8.B39k.E4v.Fwg",
"c3dk.hg.kdf.l25.n4.pg.w1sq.B39k.E4v.F154",
"c3dk.he.kdf.n4.p25.w1sq.B39k.E4v",
"c3dk.hg.kdf.pg.w1nc.B39k.E4v.Fe4",
"c3dk.hg.kdf.l25.pg.w1nc.B39k.E4v.F154",
"c3dk.he.kdf.pg.wyb.B39k.E4v",
"c3dm.hg.kdy.lc.oe.pw.w3dn.B3do.F1v6",
"c3dp.gj6.hg.kdf.la2.o4.pg.rq.xfv.B3dq.F1ip",
"c3dk.hg.kdf.pvi.w1nc.B39k.E4v.Fe4",
"c3dk.he.kdf.wyb.B39k.E4v",
"c3dk.hg.kdf.l25.pvi.w1nc.B39k.E4v.F154",
"c3dr.he.kdy.rq.w21g.zcf.B3ds.Eg",
"c3dk.he.kdf.p25.wyb.B39k.E4v",
"add.c3dt.d2v.he.k9n.p21.wb2.x36.y8.B39r.E3t",
"c3du.dg.i2.k3.p1e.qer.w120.x3.y8.B2gb.F17p",
"c2mp.k53.n4.p21.r18i.w1g1.x18k.B3dv.E6c.F1dj",
"k53.l2.n4.p21.r18i.w2fx.x18k.B3dw.E8f.F2bm",
"c2mp.hg.k53.n4.r18i.w2fx.x18k.B3dx.E1g8.F14",
"c1jq.he.k53.pdz.w1j8.z1hn.B3dy.Ee.Fet",
"c1it.hg.kv.oe.p82.w1vh.y8.z1s.B3dy.Ee.Fns",
"c2p4.hg.kv.w3dz.B3dy.Ee.F3e0",
"c1it.hg.kv.l2a.w3e1.B3dy.Ee.F344",
"bg.c1iw.i2.k1kx.pnh.rq.w2bi.Bm.E25.Fj2",
"c1ia.d2v.he.kdf.n4.og.pe.w1qf.x1qg.B1he.F1oy",
"bw.c1ig.hg.k74.l33.n4.w1ih.B1ii.F154",
"bt.c2f0.i2.k38.n4.pgy.rq.w3e8.B1qm.E21.F1qn",
"bw.c3e9.hg.k74.l33.n4.p21.w3ea.B3eb.Fbk",
"c3ec.hg.kv.l33.n4.p21.w3ed.B3eb.Er7.F18s",
"bh.c3e9.hg.kv.l33.n4.p21.w3ea.B3eb.En.Ffd",
"c3ei.hg.kdy.n4.pe.r18i.w3ej.x18k.B1y.Fnz",
"bg.c8o.d4k.i2.k3w.pg.w13a.x36.B13b.Eg.F13c",
"bg.c8o.d4k.i2.k135.pg.w13a.xsr.B13b.Eg.Fcr",
"a13d.bh.c8o.d4k.he.k13e.og.p4.ri.w1sn.xx8.yk.z137.B1so.Eg",
"a133.b5.c8o.d4k.i2.k135.l33.og.pg.ri.w136.xdy.yk.z137.B14b.Eg.F139",
"c8o.k1sj.l4r.oe.p4v.w1sk.x13i.B13j.F4f",
"bg.c8o.hg.k1gx.oe.pg.w320.x13i.B1sm.En.F9i",
"c8o.hg.kdf.oe.p5x.w1sg.x13i.B1sh.E47.F1si",
"i2.k53.l3t.oe.pg.q3ek.w3el.y9n.B3em.Ea.F24w",
"bh.c8o.i2.k53.oe.pg.q3ek.w3el.y9n.B3em.E4.F24t",
"c8o.i2.k9z.og.pg.rq.w2lf.z1xx.B3em.Eg.F1qh",
"c3en.k1gx.l4r.oe.p4v.qrm.w3eo.x13i.y8.B3ep.En.F4f",
"c8o.k1gx.l3t.pe.w321.x13i.y8.B1ym.Eh6.Ffo",
"i2.k68.l12v.pg.rq.w1ss.z120.B1yq.E3t.F13v",
"b4v.c3eq.k1gx.l33.oe.p71.qef.w3er.x13i.y8.B30t.E47.F376",
"b25.c8o.i2.k3.l25.p3o.rq.w3es.z3et.B3eu.Evi.Fc3",
"be.c8o.k9n.p4.q1w.w1yl.x13i.y8.B1yr.Ea2.F1df",
"i2.k53.l3t.oe.p5t.q3ek.w3el.y9n.B3em.Ea.F24w",
"bh.c8o.i2.k53.oe.p5t.q3ek.w3el.y9n.B3em.E4.F24t",
"c3en.k1gx.l4r.oe.p78.qrm.w3eo.x13i.y8.B3ep.En.F4f",
"b4v.c3eq.k1gx.l33.oe.pg.qef.w3er.x13i.y8.B30t.E47.F376",
"be.c8o.k9n.pc.q1w.w1yl.x13i.y8.B1yr.Ea2.F1df",
"c8o.k1gx.l3t.p13.w321.x13i.y8.B1ym.Eh6.Ffo",
"b25.c8o.i2.k3.l25.p5t.rq.w3es.z3et.B3eu.Evi.Fc3",
"bg.c8o.d4k.i2.k135.p5t.w3ev.x14c.B13b.Eg.Fcr",
"bg.c8o.d4k.i2.k3w.p5t.w3ev.x148.B13b.Eg.F13c",
"a149.b5.c8o.d4k.i2.k135.l33.og.p5t.ri.w3ew.x14a.yk.z137.B14b.Eg.F139",
"a140.bh.c8o.d4k.he.k13e.og.pc.ri.w3ex.x142.yk.z137.B1so.Eg",
"c8o.hg.kdf.oe.p5t.w3ey.x3ez.B1sh.E47.F1si",
"c8o.k1sj.l4r.oe.p4v.w3f0.x3ez.B13j.F4f",
"bg.c8o.hg.k1gx.oe.p5t.w3f1.x3ez.B1sm.En.F9i",
"be.c8o.k9n.p2a.q1w.w3f2.x3f3.y8.B1yr.Ea2.F1df",
"i2.k68.l12v.pg.rq.w3f4.x3f5.z120.B1yq.E3t.F13v",
"b4v.c3eq.k1gx.l33.oe.p5d.qef.w3f6.x3f3.y8.B30t.E47.F376",
"b25.c8o.i2.k3.l25.py9.rq.w3f7.x3f5.z3et.B3eu.Evi.Fc3",
"c3en.k1gx.l4r.oe.p13.qrm.w3f8.x3f3.y8.B3ep.En.F4f",
"c8o.k1gx.l3t.pa.w3f9.x3f3.y8.B1ym.Eh6.Ffo",
"bh.c8o.i2.k53.oe.p4.q3ek.w3fa.x3f5.y9n.B3em.E4.F24t",
"c8o.i2.k9z.og.pg.rq.w3fb.x3f5.z1xx.B3em.Eg.F1qh",
"i2.k53.l3t.oe.p4.q3ek.w3fa.x3f5.y9n.B3em.Ea.F24w",
"bg.c8o.d4k.i2.k135.p1j.w3fc.x3fd.B13b.Eg.Fcr",
"c8o.hg.kdf.oe.p1k.w3fe.x3f3.B1sh.E47.F1si",
"c8o.k1sj.l4r.oe.p4v.w3ff.x3f3.B13j.F4f",
"bg.c8o.hg.k1gx.oe.p1k.w3fg.x3f3.B1sm.En.F9i",
"a3fh.b5.c8o.d4k.i2.k135.l33.og.p1j.ri.w3fi.x3fj.yk.z137.B14b.Eg.F139",
"a3fk.bh.c8o.d4k.he.k13e.og.p2a.ri.w3fl.x3fm.yk.z137.B1so.Eg",
"bg.c8o.d4k.i2.k3w.p1j.w3fc.x3fn.B13b.Eg.F13c",
"hg.k38.l2.n4.oe.pw.w3fo.y8.z2ip.E3fp.F1rt",
"he.k3fq.l2.n4.oe.w27d.y8.z1hn.Ehb.F18m",
"hg.k3fq.l2.n4.oe.pw.wwy.y8.z1hn.E3fr.F1o9",
"hg.k3fq.lh3.n4.oe.pw.w27d.y8.z1hn.E1lt.F3fs",
"hg.k3fq.l2.n4.ph.wwy.z1hn.E3ft.F1n",
"c3fu.he.k3fq.l2.n4.oe.pw.w27d.y8.z1hn.Epi.F18m",
"c3fv.hg.k38.n4.oe.pw.w3fo.y8.z2ip.E3fw.F1rt",
"c3fx.hg.k3fq.n4.oe.pw.w27d.y8.z1hn.E1lt.F3fs",
"c3fv.hg.k3fq.n4.ph.wwy.z1hn.E3fy",
"c3fv.hg.k3fq.n4.ph.wwy.z1hn.E2lx.F1n",
"c3fx.hg.k3fq.n4.oe.pw.wwy.y8.z1hn.E3fz.F1o9",
"hg.k38.l2.n4.oe.pw.w3fo.y8.z2iv.E2lx.F2iw",
"c3fv.hg.k38.n4.oe.pw.w3fo.y8.z2iv.E2lx.F2iw",
"hg.k3fq.l2.n4.ph.wwy.z1hn.E3g0",
"be.c2xn.i2.k3a0.o4.pdz.rq.w3g1.Bm.Fa3",
"c2xn.i2.k38.o4.pnh.rq.wc7.Bm.Fa3",
"c2xn.i2.k38.o4.pnh.rq.w4x.Bm.Fa3",
"c3g2.d4v.hg.k1u.pw.w3ap.x3g3.Aa2.B3g4.Eg.F19y",
"c3g2.d4v.hg.k1u.pw.w19n.x3g3.Aa2.B3g4.Eg.Fz7",
"bg.c3gb.i2.k1h4.rq.w3gc.B3gd.Eg.F13v",
"c3ge.hg.k36.pg.w3gf.x13i.B16n.En.F3gg",
"c3ge.k36.pe.qrm.w3gh.x13i.B16n.E47.Fa7",
"c3ge.hg.k1qx.oe.p4.q49.w3gi.x13i.y8.B16n.En.F18g",
"c3gj.i2.k3.l25.pe.rq.w13t.z120.B16b.E33.F13v",
"a13d.c3gk.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A1k.B1bq.Eg",
"add.b5.c3gk.d4k.hg.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A1k.B1bd.Eg.Fak",
"be.c3gk.d4k.i2.k3w.p3o.w13a.x36.A1k.B13b.Eg.Fcr",
"be.c3gk.d4k.i2.k3w.p3o.w13a.x36.A1k.B13b.Eg.F13c",
"c3ge.k36.oe.pe.w168.x13i.B16n.E47.Fa7",
"c3ge.k3w.l33.oe.p1bl.w13k.x13i.B13j.En.F4f",
"bg.c3gb.i2.k1h4.pe.rq.w3gl.x3gm.B3gd.Eg.F13v",
"c3gj.i2.k3.l25.pg.rq.w3gn.x3gm.z120.B16b.E33.F13v",
"c3ge.hg.k36.py9.w3go.x3gp.B16n.En.F3gg",
"c3ge.k36.pg.qrm.w3gq.x3gp.B16n.E47.Fa7",
"c3ge.hg.k1qx.oe.pc.q49.w3gr.x3gp.y8.B16n.En.F18g",
"be.c3gk.d4k.i2.k3w.p9e.w3gs.x3gt.A1k.B13b.Eg.Fcr",
"c3ge.k36.oe.pg.w3gu.x3gp.B16n.E47.Fa7",
"c3ge.k3w.l33.oe.p1bl.w3gv.x3gp.B13j.En.F4f",
"a3gw.c3gk.d4k.he.k13e.l33.og.pc.ri.w3gx.x3gy.yk.z137.A1k.B1bq.Eg",
"be.c3gk.d4k.i2.k3w.p9e.w3gs.x3gt.A1k.B13b.Eg.F13c",
"a3gz.b5.c3gk.d4k.hg.i2.k3w.l33.og.p9e.ri.w3gx.x3h0.yk.z137.A1k.B1bd.Eg.Fak",
"be.c3gk.d4k.i2.k3w.p46.w3gs.x3gt.A1k.B13b.Eg.Fcr",
"a3gw.c3gk.d4k.he.k13e.l33.og.p25.ri.w3gx.x3gy.yk.z137.A1k.B1bq.Eg",
"be.c3gk.d4k.i2.k3w.p46.w3gs.x3gt.A1k.B13b.Eg.F13c",
"c3ge.k36.oe.p2v.w3gu.x3gp.B16n.E47.Fa7",
"c3ge.k3w.l33.oe.pg.w3gv.x3gp.B13j.En.F4f",
"a3gz.b5.c3gk.d4k.hg.i2.k3w.l33.og.p46.ri.w3gx.x3h0.yk.z137.A1k.B1bd.Eg.Fak",
"bg.c3gb.i2.k1h4.pg.rq.w3gl.x3gm.B3gd.Eg.F13v",
"c3ge.hg.k36.p4.w3go.x3gp.B16n.En.F3gg",
"c3ge.k36.p2v.qrm.w3gq.x3gp.B16n.E47.Fa7",
"c3ge.hg.k1qx.oe.p25.q49.w3gr.x3gp.y8.B16n.En.F18g",
"c3h1.dg.i2.kdf.lc.pe.qef.r18i.w22d.x36.y8.B3h2.E4.F3h3",
"c3h1.dg.i2.kdf.lc.pe.qef.r18i.w22d.x36.y8.B3h2.E4.F3h4",
"c3h5.dg.i2.kdf.lc.pe.qef.r18i.w22d.x36.y8.B3h2.E4.F3h4",
"c8o.i2.kj6.l25.n4.p25.rq.w11x.B3h6.E1r0.F3h7",
"i2.kj6.l2.n4.p25.rq.w6j.B3h8.Exh.F39y",
"c3h9.he.ksr.l2i.n4.p2v.w3ha.B3hb.E1k",
"c3hc.ksr.l2i.n4.oe.p2v.w3hd.y8.B3he.Ezo.F1f8",
"c3hf.ksr.n4.oe.p2v.w3hg.y8.B3hh.En.Fa7",
"c3hi.i2.ksr.l2i.n4.pg.w3hj.B3hk.Ec.F139",
"c3hl.hg.k5b.n4.pg.w3hm.B3hn.E3k.F3m",
"c3ho.ksr.l2i.n4.oe.p2v.w3hd.y8.B3he.E4k.F1f8",
"c3hp.he.ksr.l2i.n4.p2v.w3ha.B3hb.E10d",
"c3hq.hg.k9n.n4.p2v.w3hr.B3hn.E2i.F3m",
"c3hs.ksr.n4.oe.p2v.w3hg.y8.B3hh.E25.Fa7",
"c3ht.i2.ksr.l2i.n4.pg.w3hj.B3hk.Ed7.F139",
"c2xq.hg.k9n.l25.n4.p2v.rq.w3hm.B3he.Elu.Fhr",
"c3hu.hg.ksr.l25.n4.p2v.w3ha.B3hb.E10d.Fhr",
"c3h5.dg.i2.kdf.lc.pe.qef.r18i.w22d.x36.y8.B3h2.E4.F3h3",
"c3hv.hg.kj6.n4.p2v.rq.wqy.zc1.B3hw.E1j.F3hx",
"c3hy.hg.kj6.n4.p2v.rq.w3hz.z3i0.B3i1.E4.F3hx",
"c8o.g3i2.k5b.l2.n4.oe.ph.w3i3.x3i4.y8.z1x.Bux.Eol.F3i5",
"c8o.i2.k36.n4.pw.w3i3.x3i4.y1r.z1x.Bux.Ee.Fb",
"c8o.g3i2.hg.kj6.l25.n4.w3i6.x3i4.y1r.z1x.Bux.E3t.F14",
"c8o.g3i2.he.kj6.l25.n4.oe.p1e.w3i6.x3i4.y8.z1x.Bux.Eol",
"a3i7.c8o.i2.k36.n4.pw.w3i8.x3i9.y1r.z1x.Bux.Fb",
"a3i7.c8o.i2.k36.n4.og.ph.ri.w3ia.x3i9.zv6.Bm.Fu",
"a3i7.c8o.i2.k36.n4.og.pw.ri.w3ia.x3i9.zv6.Bm.F2m",
"c3id.kj6.n4.pg.rq.w1qe.x2z.A25.B1eh.F139",
"c3id.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"bt.c3ie.d2v.i2.k36.n4.p6q.w19n.x3if.B1ej.F3ig",
"c3ih.he.k2da.n4.p4v.wlp.B3ii.F2jy",
"c3ij.he.kj6.n4.pg.rq.w1eg.x2z.A25.B1eh",
"bg.c3ij.d2v.he.k36.n4.p6q.wua.x1ei.B1ej.F3ik",
"c3il.i2.k286.pw.rq.w3im.z3in.B3io.Fb9",
"c3ip.d71.hg.kv.rq.wl.x1w.B3iq.Fj5",
"c3ir.i2.k36.p71.rq.w3is.B3it.E4v.Fxx",
"c3ir.i2.k36.p71.q6.w3iu.B3it.E4v.Fa7",
"bh.c1t1.d4v.i2.kbf.n4.og.p1e.ri.w1t2.x163.y8.z1t3.B1t4.F1t5",
"ai1.bt.c3iv.dt.i2.kdf.pdz.qjr.w3iw.x26l.y4p.B3ix.Fxv",
"c3ip.d71.hg.kv.rq.wl.x1w.B3iq.Fiw",
"c8o.he.kfv.n4.pw.rq.w2bi.xq.zcf.B3iz.E4",
"bg.c8o.hg.n4.pw.r18i.w1k6.x18k.B1y.E18o.F14",
"hg.l2.n4.p1e.r18i.wyb.x18k.B1y.E18r.F1vt",
"hg.l2.n4.p1e.r18i.w3j0.x18k.B1y.E2mk.F3j1",
"c3j2.hg.la2.n4.r18i.w3j3.x18k.B1y.E18l.F2mo",
"bt.c8o.hg.n4.p1e.r18i.w1g1.x18k.B1y.E6c.F1l",
"c8o.kfv.n4.pw.rq.w3j4.x7h.y8.z3j5.B3iz.E4.Fbu",
"k36.l2.oe.pe.w168.x13i.B16n.E47.Fyl",
"add.b5.c36t.d4k.hg.i2.k3w.l33.og.p3o.ri.w136.x23.yk.z137.A25.B29s.Eg.Fak",
"be.c36t.d4k.i2.k3w.p3o.w13a.x36.A25.B13b.Eg.F13c",
"be.c36t.d4k.i2.k3w.p3o.w13a.x36.A25.B13b.Eg.Fcr",
"a13d.d4k.he.k13e.l33.og.p4.ri.w136.xx8.yk.z137.A25.B1bq.Eg",
"hg.k36.l2.p46.rq.w3j6.zjg.B3j7.Eg.F3j8",
"c8o.i2.k2mu.l2.m4.pw.w3j9.z3ja.Eg.F21u",
"a3jb.b5.c36t.d4k.hg.i2.k3w.l33.og.p13.ri.w3jc.x3jd.yk.z137.A25.B29s.Eg.Fak",
"c8o.k3w.l33.oe.p13.w3je.x3jf.B13j.En.F4f",
"k36.l2.oe.pg.w3jg.x3jf.B16n.E47.Fyl",
"be.c36t.d4k.i2.k3w.p13.w3jh.x3ji.A25.B13b.Eg.Fcr",
"be.c36t.d4k.i2.k3w.p13.w3jh.x3ji.A25.B13b.Eg.F13c",
"a3jj.d4k.he.k13e.l33.og.pc.ri.w3jc.x3jk.yk.z137.A25.B1bq.Eg",
"c8o.i2.k2mu.l2.m4.ph.w3jl.x3jm.z3ja.Eg.F21u",
"hg.k36.l2.p1k.rq.w3jn.x3jm.zjg.B3j7.Eg.F3j8",
"a3jo.d4k.he.k13e.l33.og.p25.ri.w3jp.x3jq.yk.z137.A25.B1bq.Eg",
"be.c36t.d4k.i2.k3w.p5t.w3jr.x3js.A25.B13b.Eg.F13c",
"k36.l2.oe.py9.w3jt.x3ju.B16n.E47.Fyl",
"c8o.k3w.l33.oe.p5t.w3jv.x3ju.B13j.En.F4f",
"a3jw.b5.c36t.d4k.hg.i2.k3w.l33.og.p5t.ri.w3jp.x3jx.yk.z137.A25.B29s.Eg.Fak",
"be.c36t.d4k.i2.k3w.p5t.w3jr.x3js.A25.B13b.Eg.Fcr",
"hg.k36.l2.p2a.rq.w3jy.x3jz.zjg.B3j7.Eg.F3j8",
"c8o.i2.k2mu.l2.m4.w3k0.x3jz.z3ja.Eg.F21u",
"c3k1.hg.k70.l25.p4v.w1kz.B3k2.E4v.F1l",
"c3k1.hg.k70.l25.p4v.w1kz.B3k2.E4v.F154",
"c3k3.hg.lc.m4.n4.og.p13.r3k4.wyh.B3k5.F3k6",
"c3k7.k3.l25.m4.n4.p13.r1r.w69.B3k5.E4.Fc3",
"c3k7.hg.kdf.n4.oe.p3o.q6x.w3k8.y9n.B3k9.E8t.F15f",
"c3k3.hg.la2.m4.n4.og.p13.r3k4.w3ka.B3k5.En.F1dt",
"c3k3.hg.l2a.m4.n4.og.p13.r3k4.w11s.B3k5.Ea2.F3kb",
"c3k7.i2.kdf.l25.n4.oe.p4v.q6x.w3kc.y9n.B3kd.E33.F111",
"k68.l2.m4.n4.p13.r1r.w3ke.B3k5.Er7.Fz0",
"c3k7.hg.kdf.l25.n4.oe.p3o.q6x.w3k8.y9n.B3k9.Elu.F1p6",
"c3k1.he.k70.l25.p4v.w17l.B3k2.E4v.F3kf",
"c3k1.he.k3.l25.p4v.w1hv.zh8.B3k2.E4v",
"c3kg.hg.kdy.l25.p21.w3kh.B3ki.E4.Fe1",
"c3k7.hg.kdf.l25.n4.oe.p3o.q6x.w3kj.y9n.B3k9.En.F1p6",
"c3k7.i2.kdf.l25.n4.oe.p4v.q6x.w3kj.y9n.B3kd.F111",
"c3k7.k3.lc.m4.n4.py9.r1r.w69.B3k5.E6q.Fc3",
"c3k1.he.k3.l25.p1an.w1hv.zh8.B3k2.E4v",
"c3k1.he.k70.l25.w17l.B3k2.E4v.F3kf",
"c3k1.hg.k70.l25.p1an.w1kz.B3k2.E4v.F1l",
"c3k7.hg.kdf.l25.oe.pdz.q6x.w3kk.B3k9.En.F3kl",
"c3k7.i2.kdy.l25.oe.q6x.w3km.B3kd.F111",
"c3k1.hg.k70.l25.p1an.w1kz.B3k2.E4v.F154",
"c3k1.he.k3.l25.p4n.w1hv.zh8.B3k2.E4v",
"c3k1.hg.k70.l25.p4n.w1kz.B3k2.E4v.F154",
"c3k1.hg.k70.l25.p4n.w1kz.B3k2.E4v.F1l",
"add.c3kn.k1o.l2a.ph.w1l9.x1la.z1x.B1lb.E3t.F3ko",
"c8o.i2.k2mu.l2.m4.n4.pw.w3kp.z3kq.Eg.F21u",
"c8o.i2.k68.n4.p4.rq.w3kr.B3ks.Eg.F3cc",
"c8o.i2.k68.n4.p4.rq.w3kt.B3ks.Eg.F3cc",
"bt.c8o.hg.kgc.l2.n4.pg.rq.wc7.B3ku.E4v.F3kv",
"bt.c8o.hg.k74.n4.w3kw.B3ku.E1yf.F56",
"hg.kbf.l2.n4.p4v.rq.w137.z3kx.B3ky.E1p3.F3kz",
"c8o.hg.kbf.n4.p4v.rq.w137.z3kx.B3ky.E4v.F3kz",
"c8o.i2.k68.n4.p4.rq.w3l0.B3ks.Eg.F3cc",
"hg.kbm.l2.n4.rq.wgm.z3kx.B3l1.F2m9",
"c8o.i2.k68.n4.p4.rq.w3l2.B3ks.Eg.F3cc",
"c8o.hg.kbm.n4.pe.rq.wgm.B3l1.F2my",
"c8o.i2.k68.n4.p4.rq.w3l3.B3ks.Eg.F3cc",
"c3l4.i2.k38.pdz.rq.w4x.B1y.Ea2.Fj2",
"c3l5.he.k1o.l25.oe.pw.w19q.B19r",
"c3l6.i2.kdy.l25.q3l7.w3l8.B3l9.E33.F111",
"c3la.i2.pg.r3lb.wc7.zc1.B3lc.Eg.Fj2",
"add.c3ld.i2.k53.lc.pw.q3le.w3lf.x3.y1r.B3lg.F3h3",
"add.c3kn.k1o.l2a.p1e.w1l9.x1la.z1x.B1lb.E3t.F3ko",
"c3li.hg.l2i.o4.pdz.rq.w36d.B1jl.Eg.F1w2",
"c3lj.he.kdy.l2a.pvi.w1gy.B1jl.Eg.F18m",
"c3lk.hg.kdy.l2i.pgy.w1gy.B1jl.Eg.F1hx",
"c3k7.hg.kdf.l25.n4.oe.p3o.q6x.w3ll.x3lm.yj6.B3k9.En.F1p6",
"c3kg.hg.kdy.l25.oe.p21.w3ll.xfv.yj6.B3ki.E4.Fe1",
"c3k7.i2.kdf.l25.n4.oe.p4v.q6x.w3kj.x3lm.yj6.B3kd.F111",
"c3ln.i2.k38.pgy.rq.w1ix.B9.Fa3",
"add.c3lo.k1o.l2.ph.w1l9.x1la.z1x.B3lp.E3t.F3ko",
"c3lq.i2.kdy.lc.p21.q6x.w3lr.B3ls.E6c.F111",
"c3lt.i2.kdy.lc.pg.r3lb.B9.E4.F3lu",
"c3lt.i2.kdy.lc.pg.r1r.B9.E4.F3lu",
"hg.k74.l25.pvi.w3lv.B3lw.E4n.F3lx",
"c3ly.hg.k74.pvi.w3lz.B3lw.E4n.Fe1",
"c3m0.hg.k74.pvi.w3lv.B3lw.E4n.F1kn",
"c3ly.he.kff.pvi.w1vp.B3lw.E4n",
"he.kff.l2.pvi.w1vp.B3lw.E4n",
"c3m0.hg.k74.pvi.w3lv.B3lw.E4n.F3m1",
"c3ly.he.kff.p71.w1vp.B3lw.E4n",
"c3m0.hg.k74.p71.w3lv.B3lw.E4n.F3m1",
"c3ly.hg.k74.p71.w3lz.B3lw.E4n.Fe1",
"hg.k74.l25.p71.w3lv.B3lw.E4n.F3lx",
"c3m0.hg.k74.p71.w3lv.B3lw.E4n.F1kn",
"he.kff.l2.p71.w1vp.B3lw.E4n",
"c3m2.hg.kx8.oe.p1e.w3m3.Bm.En.Ftu",
"c3m2.i2.kx8.o4.ph.w1kq.Bm.E25.F2i0",
"c3m2.hg.kx8.o4.p1e.w1kq.Bm.En.Ftu",
"c3m2.i2.kx8.oe.ph.w1kq.Bm.E25.F2i0",
"c3m2.i2.kx8.o4.ph.w1kq.Bm.E4k.Fe2",
"c3m2.i2.kx8.oe.ph.w3m4.Bm.E4k.Fa7",
"c3m2.i2.kx8.oe.ph.w1f6.Bm.E4k.Fe2",
"kx8.l2.oe.pdk.w1kq.Bm.F1e4",
"kx8.l2.o4.pdk.w1kq.Bm.F1e4",
"c3m5.i2.kx8.ph.rq.w3m6.Ee.Fj2",
"be.c3m7.i2.kb6.pw.wb2.x131.B3m8.Ee.F2mr",
"c3ly.hg.k74.pnh.w3lz.B3lw.E4n.Fe1",
"hg.k74.l25.pnh.w3lv.B3lw.E4n.F3lx",
"asm.c3m9.e4v.hg.k36.ph.w3ma.x1q.y17x.F3mb",
"c3m0.hg.k74.pnh.w3lv.B3lw.E4n.F3m1",
"c3ly.he.kff.p21.w1vp.B3lw.E4n",
"asm.c3m9.e4v.hg.k36.l25.ph.w3ma.x1q.y17x.F3mc",
"c3m0.hg.k74.pnh.w3lv.B3lw.E4n.F1kn",
"he.kff.l2.pe.w1vp.B3lw.E4n",
"bh.c35u.hg.k7r.n4.w3mf.B1v5.Eh.F1az",
"bh.c1vr.hg.k7r.n4.w3mf.B1v5.Eh.F1j1",
"c8o.hg.kbm.oe.pe.rq.w3mg.y8.z1s.B3mh.F3mi",
"c8o.gk.hg.i2.kv.oe.p4.w3mj.B3mk.F7p",
"c8o.gk.hg.i2.kv.oe.p4.w3ml.B3mk.F7p",
"a3mm.c8o.i2.kv.og.ph.ri.w3mn.x1w.ygp.B3mo.F23d",
"a3mm.c8o.i2.kv.og.ph.ri.w3mp.x1w.ygp.B3mo.F1wj",
"c8o.hg.kbm.oe.pe.rq.w3mg.y8.z1s.B3mh.F3mq",
"c8o.hg.kbm.oe.pe.rq.w3mg.y8.z1s.B3mh.F344",
"c3mr.i2.k9n.m4.p4k.rq.wtb.B3ms.E71.F3mt",
"c3mu.hg.k3mv.l2.m4.p4.w10w.z1x.B3mw.Er7.F3mx",
"c3my.k3mv.l2.m4.p4.w3mz.z1x.B3n0.Ea2.F1lx",
"c3my.hg.k3mv.l2a.m4.p25.w2bs.B3mw.Er7.F3m",
"c3n1.k3mv.m4.p4.w3mz.z1x.B3n2.E12v.F10a",
"c3n3.k3mv.m4.p2a.w3mz.z1x.B3n2.E12v.F66",
"c3n4.he.k3mv.m4.p2a.w10w.z1x.B3n5",
"c3n6.k3mv.m4.oe.p4.qef.w3mz.y8.z1x.B3n2.E12v.F10a",
"c3n7.he.k3mv.m4.p4.w3mz.z1x.B3n5.En",
"c3n8.i2.k9n.l4k.p2i.rq.w1pd.z1xx.B3n9.Ee.F3na",
"c3nb.k3mv.l2a.m4.pd7.w2bs.z1x.B3mw.Er7.F2mr",
"c2hx.hg.k29.w3ne.xj6.B3nf.F3ng",
"c3nh.e4v.hg.pe.rq.w3ne.B3ni.F1ip",
"c3nj.i2.kex.l3nk.w3ne.xj6.B3nl.F2ez",
"c2rg.i2.kex.w3ne.xj6.B3nl.F2ez",
"c2rg.hg.k29.w3ne.xj6.B3nf.F2rv",
"be.c3nm.e4v.k7h.pe.rq.w3ne.x3.B3ni.Fcr",
"be.c3nm.hg.ksr.pg.w3ne.x3.B3nf.Fco",
"c3nn.i2.kex.l12v.pe.w3ne.x3.B3no.F2bm",
"bg.c3np.i2.kex.p3o.w3ne.x3.B3nq.F2bm",
"be.c3nm.he.ksr.oe.pg.w3ne.x3.y8.B3nf.Fwg",
"c3ns.i2.kex.l2.p3o.w3ne.x3.B3nt.F3a",
"be.c3nu.kdf.p3o.rq.w3nv.x3.y8.B3nf.Fb9",
"c3nw.hg.ksr.p9e.w3ne.x3.B3nf.Fco",
"be.c3nx.e4v.k7h.p3o.rq.w3ne.x3.B3ni.Fcr",
"bg.c3ny.i2.kex.p9e.w3ne.x3.B3nz.F3a",
"be.c3o0.kdf.p3o.rq.w3nv.x3.y8.B3nf.Fb9",
"be.c3o1.e4v.k7h.p3o.rq.w3ne.x3.B3o2.Fcr",
"c3o3.i2.kex.l2.p9e.w3ne.x3.B3o4.F3a",
"bg.c3o5.i2.kex.p9e.w3ne.x3.B3o6.F3a",
"c3o7.hg.ksr.p9e.w3ne.x3.B3nf.Fco",
"i2.kwi.l25.n4.og.p3o8.rq.s4.tg.v4.w3o9.xmn.y8.B3oa.F3ob",
"a3oc.b3o.c3od.i2.k3oe.ph.qjr.ref.w3of.xj6.ymr.Ee.F3og",
"c3oh.i2.oe.pdk.q2ir.s4.w3oi.xmn.y8.B6a.E4.F3oj",
"i2.l2.n4.q2ir.rq.s4.v4.w3ok.xmn.F3ol",
"c3om.i2.l2.n4.q2ir.rq.s4.v4.w3on.xmn.E4.F3ol",
"asd.c3oo.de.i2.k3lm.og.p1k4.q3x.rq.w3of.x3ek.ygk.Ee.F3op",
"c3oq.i2.l2.n4.oe.p3or.q2ir.s4.w3os.xmn.y8.B3ot.Ee.F3ou",
"b1k4.c3ov.i2.kj6.n4.p4.q2ir.rjr.s4.v4.w3ow.xmn.B3ox.Eg.F3oy",
"a3oc.i2.k3oe.l2.ph.qjr.ref.w3of.xj6.ymr.Ee.F3og",
"hg.k1xb.l2.n4.p3oz.q3.w3p0.y1xc.B3p1.Ee.Fns",
"bh.c3p2.i2.kwi.n4.og.p3o8.rq.s4.tg.v4.w3o9.xmn.y8.B3oa.F3ob",
"bh.c3p3.hg.k2de.n4.pdz.wb2.y1xc.B3p1.Ee.Fns",
"c3p4.gk.h4.i2.k1vk.n4.o4.rq.s4.v4.w3p5.xmn.z3p6.B3p7.E4v.F3p8",
"bt.c3p9.gk.i2.kql.n4.q3x.w3pa.xmn.B3pb.E4v.F3pc",
"a3pd.i2.k3pe.l2.m4.og.pdk.r3k4.w3pf.x3pg.y8.z3ph.B3pi.Ee.F3pj",
"a3pd.c3pk.i2.k3pe.og.p3pl.r3k4.w3pf.x3pg.y8.z3ph.B3pi.Eg.F3pj",
"c3pm.i2.k3pn.n4.og.p3po.rq.w3pp.x1m3.y5b.z3pq.B3pr.F3ps",
"c3pt.i2.k1u.lvi.m4.n4.oe.p1k4.q2ir.s4.w1xl.x4p.B3pu.F3pv",
"c3p4.gk.h4.i2.k1vk.ln.n4.o4.rq.s4.v4.w3pw.xmn.z3p6.B3px.E4v.F3p8",
"bt.c3p9.gk.i2.kql.n4.q3x.w3py.xmn.B3pb.E4v.F3pc",
"bg.c3pz.hg.k1wo.l2.n4.p4.w3q0.y1xc.B3p1.Ee.Fns",
"bt.c3q1.hg.k2de.n4.p1k4.w3q2.y1xc.B3p1.Ee.Fns",
"c3q3.f2.hg.k3q4.n4.pdz.wn9.Fpn",
"c8o.d4v.ee.i2.kdf.l2.pw.w3q5.x4p.y1xc.B3q6.E4.F3q7",
"bh.csk.hg.j4.kfv.l61.n4.p1k4.w2bi.x3q8.y8.z2iv.F3q9",
"bt.hg.j4.kfv.l61.n4.p1k4.w2bi.x3q8.y8.z2iv.F3q9",
"c3qa.dnh.f2.k3q4.l4k.n4.pw.qgf.w3qb.x15d.y1xc.B3qc.E6c.F3qd",
"b3qe.c3qf.f2.i2.k3q4.n4.ph.w26r.B3qg.E8f.F3qh",
"c8o.i2.kex.l2.m4.n4.ph.rq.wae.xq.y15.z3qi.F3qj",
"c3qk.f2.i2.k3q4.ld7.n4.ph.w3ql.E8f.F3qm",
"f2.i2.k7z.ln.n4.oe.p21.qqj.w3qn.y1xc.B3qo.E4.F3qp",
"c4d.f2.k1ws.lzo.n4.ph.w3qq.xq.B3qr.F3qs",
"bh.c1i4.dt.f2.i2.k3qt.l2.pw.rml.sg.w6j.y1r.z3qu.E4.F3qv",
"c8o.d4v.ee.i2.kdf.l2.pw.w3q5.x4p.y3qw.B3q6.E4.F3q7",
"f2.i2.k7z.ln.n4.oe.p4v.qqj.w3qn.y1xc.B3qx.E4.F3qp",
"b3qy.c3qz.dw.krz.l2.p21.qgf.r3r0.w3r1.x3r2.y1xc.B3r3.F3r4",
"bdz.dw.et.i2.k1ws.p1k4.rq.w3r5.x3r6.y2lq.z3r7.B3r8.Eg.Fq3",
"bh.c2ex.f2.hg.k3r9.ld7.n4.og.p1e.w2bi.y1xc.E6c.Fns",
"c8o.d4v.eg.i2.k3ra.l2.oe.pw.qef.w3rb.xfv.y1xc.B3rc.E4.F3rd",
"c3re.f2.hg.k3q4.lzo.n4.w3rf.E6c.Fpn",
"c8o.d4v.ee.i2.k3ra.l2.pw.w3rg.x4p.y3qw.B3q6.E4.F3rh",
"c5l.dw.kxa.l2.oe.p21.r3r0.w3ri.y1xc.B3rj.F3rk",
"c8o.d4v.i2.k3ra.l2.oe.pw.qef.w3ri.xfv.y1q.B3rc.E4.F3rd",
"b3rl.c3rm.hg.kbf.l2.p1e.w1pd.y1xc.B3r3.F3rn",
"dnh.f2.k3q4.l2.n4.pw.qgf.w3qb.x15d.y1xc.B3qc.E6c.F3qd",
"bh.c1i4.f2.hg.k3ro.l2.oe.pw.rml.sg.wtb.y1r.z1xx.E4.F3rp",
"c3rq.f2.k3q4.l3t.n4.ph.rq.w1xr.B3rr.Ekx.F3rs",
"c3e2.f2.i2.k3q4.lz8.n4.ph.w3ql.E8f.F3qm",
"bdz.csk.dw.et.i2.k1ws.pw.rq.w3rt.x3r6.y2lq.B3r8.Eg.F3ru",
"c3rv.dh.k2de.l2.og.p21.r3rw.w3rx.x3r2.y1xc.z3ry.B3r3.F3rz",
"c3s0.k3s1.lc.n4.pe.w3s2.y1xc.B3rj.F3s3",
"b3s4.c1jq.f2.k7z.l33.n4.oe.p4v.qqj.w3s5.y1xc.B3qo.F3s6",
"b3s7.c3qz.d1e.k2de.l2.p21.rq.w3s8.x3r2.y1xc.B3r3.F3s9",
"c35.f2.k1ws.lzo.n4.pi9.w3qq.xq.B3qr.F3sa",
"c8o.f2.kv.l2.n4.oe.p4v.w3sb.y1xc.B3sc.E4r.F3sd",
"c1im.f2.hg.k3q4.lzo.n4.w3rf.E6c.Fpn",
"b3qy.c3se.dw.k3sf.l2.p21.qgf.r3r0.w3r1.x3r2.y1xc.B3r3.F3r4",
"c8o.d4v.ee.i2.k3ra.l2.pw.w3rg.x4p.y1xc.B3q6.E4.F3rh",
"b3sg.c2u.f2.k1ws.l47.n4.og.ph.q1p1.w3sh.y1xc.B3si.E33.F3sj",
"c3qa.dnh.f2.kv.l4k.n4.pw.q3sk.w3qb.x15d.y1xc.B3qc.E6c.F3qd",
"bdz.csk.dw.et.i2.k1ws.p1k4.rq.w3r5.x3r6.y2lq.z3r7.B3r8.Eg.Fq3",
"b3sg.c3sl.f2.k7z.lzo.n4.oe.p4v.qqj.w3s5.y1xc.B3qo.Eg.F3s6",
"f2.i2.k7z.l4k.n4.oe.p21.qqj.w3qn.y1xc.B3sm.E4.F3qp",
"bh.c1i4.dt.f2.hg.kql.l2.pw.rml.sg.w3sn.y1r.z3qu.E4.F3rp",
"bt.c2rw.d4n.et.i2.k3so.l2.n4.og.p1w8.ri.w3sp.x3sq.ygp.z3sr.A10d.E3ss.F3st",
"c3su.eg.i2.k3sv.m4.n4.oe.p2.w3sw.x3sx.y5z.B3sy.E3sz.F3t0",
"b1e.c8o.et.k3t1.oe.pe.q3t2.w3t3.x23.yk.A7w.Bn4.E5n.F3t4",
"b2.c35.hg.l2.m4.n4.pg.wtb.y8.B3t5.Eg.F3rp",
"bg.c35.d1e.i2.k3t6.la2.pw.rq.w3t7.x3t8.y8.z3t9.F3s9",
"be.c3qa.ddz.hg.k3ta.l2.og.p1w8.q49.w3tb.x3tc.y3td.z3te.B3tf.E3tg.F3th",
"c35.ddz.g3ti.hg.k3tj.l2.og.pw.q49.w3tk.x3tl.y3td.z3tm.F3tn",
"bt.c2rw.d21.et.i2.k3ra.l2.p2.qx.w3to.x3tp.y1xc.E3tq.F3st",
"bt.c2rw.d4n.et.i2.k3s1.l2.n4.og.p1w8.ri.w3sp.x3sq.ygp.A10d.E3ss.F3tr",
"bdz.c8o.et.g3ts.k3tt.m4.oe.pw.q3tu.w3tv.y1r.B3tw.Et.F3tx",
"bt.c2rw.dh.et.i2.k3ta.l2.n4.og.pw.rq.x3ty.yk.z3tz.F3u0",
"be.c3u1.dt.et.hg.k3u2.l2.oe.p1w8.q3u3.ri.w6j.x3u4.y3u5.Ad7.B3u6.E3u7.F3u8",
"b1e.c8o.et.k3u9.oe.pe.q3ua.w3ub.x23.yk.A7w.B3uc.E5n.F3ud",
"b2.c35.hg.l2.m4.n4.pg.w1ec.y8.B3t5.Eg.F3rp",
"be.c3ue.ddz.hg.k3uf.l2.og.q49.w3ug.x3tl.y3td.B3uh.E3ui.F3th",
"c3uj.dt.e4v.he.k3uk.oe.p5.rq.w3ul.x3um.y3qw.B3un.F3uo",
"b3up.c35.et.i2.k3uq.p4.rq.w3ur.B3us.E4.F3oy",
"b3ut.c3rm.hg.k74.l2.p1e.wtb.y1xc.B3r3.F3uu",
"c3uv.dh.k2de.l2.og.p21.r3rw.w3uw.x3r2.y1xc.B3r3.F3rz",
"b3s4.c35.f2.hg.k3r9.lz8.n4.oe.ph.wae.y1xc.zn9.B3qo.E3t.F3ux",
"c3su.dw.kxa.l2.oe.p21.r3r0.w3ri.y1xc.B3uy.F3rk",
"c8o.d4v.i2.k3ra.l2.oe.pw.qef.w3ri.xfv.y1q.B3uz.E4.F3rd",
"bh.c3v0.dt.et.i2.k3v1.l33.n4.og.ri.w3v2.x3v3.zcf.F3v4",
"b4v.c3v0.d3v5.e2.g3v6.hg.k3v7.l2zh.og.p3v8.rq.w3v9.x3va.y5z.z3vb.F3vc",
"bg.c3v0.d3vd.e2.g3ve.hg.k3vf.l2zh.n4.oe.p3vg.r3qw.w3vh.x3vi.F3vj",
"b4v.c3v0.d3vk.e2.g3vl.hg.k3vm.l33.p3vn.r3qw.w3vo.x3vp.yi.B3vq.C4.F3vr",
"b4v.c3v0.e2.g3vs.hg.k3vt.l33.n4.p3vd.w3vu.x3vv.yg4.A1j.B3vw.E4.F3vx",
"c3v0.e2.g3vy.hg.k3vz.l2zh.n4.oe.p3w0.r3qw.w3w1.x3w2.F3vj",
"b4v.c3v0.e2.g3vs.hg.k3vt.l33.n4.p3vd.w3vu.x3vv.yg4.A1j.B3w3.E4.F3w4",
"b4v.c3v0.e2.g3vs.hg.k3vt.l2zh.n4.oe.p3vd.w3w5.x3w6.yg4.A1j.E4.F3w7",
"b4v.c3v0.e2.g3w8.hg.i2.j4.k3w9.l33.p3wa.w3wb.x3wc.yia.B3wd.F3we",
"b4v.c3v0.e2.g3vl.hg.k3wf.l33.p3vn.r3qw.w3wg.x3wh.B3wi.Eg.F3wj",
"b4v.c3v0.e2.g3vl.he.k3vm.l33.p3vn.r3qw.w3wk.x3wl.y1xc.B3wm.C4.F3wn",
"b4v.c3v0.e2.g3vs.hg.k3vt.l33.n4.oe.p3vd.w3wo.x3vv.yg4.A1j.B3w3.E4.F3w4",
"b4v.c3v0.e2.g3wp.hg.k3wq.l33.oe.p3wr.r3qw.w3ws.x3wt.y8.B3wm.C4.F3wu",
"b4v.c3v0.e2.g3wv.hg.k3ww.l2.oe.p3wx.q3wy.rq.w3wz.x3x0.B1xt.F3x1",
"b4v.c3v0.e2.g3x2.hg.k3x3.l2zh.n4.p3x4.w3x5.x3x6.yg4.A1j.E4.F3x7",
"c3v0.d3vd.e2.g3ve.hg.k3vf.l61.n4.oe.p3vg.r3qw.w3vh.x3vi.F3vj",
"b4v.c3v0.e2.g3x8.k3x9.l2zh.n4.oe.p3xa.w3xb.x3xc.y1xc.E4.F3xd",
"b4v.c3v0.d3vk.e2.g3vl.he.k3vm.l33.p3vn.r3qw.w3xe.x3xf.yi.B3wm.C4.F3wn",
"b4v.c3v0.e2.g3xg.i2.j4.k3xh.l33.oe.p3xi.w3xj.x3wc.yia.B3xk.F3xl",
"b4v.c3v0.e2.g3vl.k3w9.l33.n4.og.p3xm.w3xn.x3wc.y1xc.B3xo.Eh.F3xp",
"b4v.c3v0.e2.g3wv.hg.k3ww.l2zh.oe.rq.w3xq.x3xr.F3xs",
"a3xt.b4v.c3v0.d3xu.e2.g3vl.k3xv.l2zh.p3vn.q3xw.r3qw.w3xx.x3xf.y8.z3xy.C4.F3xz",
"b4v.c3v0.e2.g3wv.k3ww.l33.oe.p3wx.rq.w3y0.x3y1.B3y2.F3y3",
"b4v.c3v0.d3y4.e2.g3y5.k3y6.l2zh.p3y7.r3qw.w3y8.x3y9.y8.z3xy.C4.F3ya",
"b4v.c3v0.d3v5.e2.g3v6.hg.k3v7.l2.og.p3v8.rq.w3yb.x3va.z1xx.B6a.F3vc",
"b4v.c3v0.d3yc.e2.g3yd.i2.k3ye.l33.p3yf.rq.w3yg.x3yh.B3yi.En.F3ya",
"c3v0.d3yc.e2.g3yj.k3yk.lhb.og.p3yl.q3ym.r3qw.w3yn.x3yo.En.F3xz",
"bg.c3v0.e4v.g3yp.k3yq.lhb.p3yr.ri.w3ys.x3yt.z3yu.F3yv",
"bg.c3v0.d3yc.e2.g3yd.i2.k3ye.lhb.p3yf.rq.w3yg.x3yh.y5z.En.F3ya",
"bt.c3yw.dnh.et.g4p.hg.k3ta.la2.n4.og.pw.ri.w3yx.x3yy.y23.z3yz.B3z0.F3th",
"b3z1.c8o.d3z2.et.g3z3.i2.k3z4.n4.oe.p3z5.q3z6.w3z7.x3z8.y23.B3z9.Eg.F3rd",
"b3z1.c8o.d3za.eg.g3zb.i2.k3zc.n4.oe.p3zd.q3ze.w3zf.x3zg.yil.B3z9.F3zh",
"c8o.d3z2.eg.g3z3.i2.k3z4.l2.m4.n4.oe.p3z5.q3z6.w3zi.x3zj.y1q.B3zk.F3zl",
"b3z1.c8o.d3z2.et.g3z3.i2.k3z4.n4.oe.p3z5.q3z6.w3z7.x3z8.y23.B3z9.Eg.F3zh",
"a3zm.b3zn.c3zo.d4v.f2.he.k3zp.l2.pw.w3zq.x3zr.y8.E3zs.F3zt",
"c3zu.d21.et.f2.hg.k3zv.n4.oe.p1k4.q3zw.w3zx.x3zy.y3cx.B3zz.F400",
"c8o.d21.et.f2.k401.n4.oe.p1k4.q1do.w402.x3zy.y403.B3zz.F404",
"bg.c405.d21.et.f2.hg.k406.l2.n4.oe.p1k4.q407.w408.x409.B40a.E4.F40b",
"c3u1.dt.et.f2.hg.k40c.l2.p1w8.w40d.x409.y3u5.Ad7.B40e.Ee.F40f",
"b2v.c35.d21.et.f2.k40g.l2.n4.oe.p1k4.q407.w40h.x409.B40i.E4.F40j",
"c35.d21.et.f2.k40k.l2.n4.oe.p1k4.q40l.w40m.x409.y403.B40n.E4.F40o",
"c3u1.dt.et.f2.hg.k3u2.l2.oe.p1w8.q3u3.ri.w40p.x40q.y3u5.z40r.Ad7.B3u6.E3u7.F40s",
"f2.g4p.hg.k40t.l2.n4.p4.w40u.x409.yg4.Az8.B40v.Eg.F40w",
"be.c3u1.dt.et.f2.hg.k40x.l2.oe.p1w8.q3u3.rq.w40p.x40q.y3u5.z40r.Ad7.B3u6.E3u7.F40y",
"b3up.c35.et.f2.i2.k3uq.n4.p4.rq.w40z.x409.B3us.E4.F3oy",
"be.c3ue.ddz.f2.hg.k3uf.l2.og.q49.w410.x411.y3td.B3uh.E3ui.F3th",
"b412.c3qa.et.f2.hg.k10e.l2.pi9.v4.w413.x414.E415.F416",
"bt.c2rw.d21.et.f2.i2.k3ra.l2.p2.qx.w417.x418.y1xc.E3tq.F3st",
"be.c3qa.ddz.f2.hg.k3ta.l2.og.p1w8.q49.w419.x41a.y3td.z3te.B3tf.E3tg.F3th",
"c35.ddz.f2.g3ti.hg.k3tj.l2.og.pw.q49.w41b.x411.y3td.z3tm.F3tn",
"c3u1.d1w6.f2.i2.k41c.la2.o4.p186.rq.w41d.x41e.yg4.z41f.Eg.F41g",
"b2v.c35.ddz.f2.g3ti.hg.k41h.l2.pw.q49.w41i.x41j.y41k.z3cw.F41l",
"a41m.c8o.dh.et.h4.k41n.l2.pw.q3le.rml.w41o.x41p.y1q.z3cw.E33.F41q",
"b3z1.c8o.d41r.eg.g41s.i2.k41t.n4.oe.p41u.q41v.w41w.x41x.yil.B3z9.F3rd",
"c41y.dt.f2.i2.k41z.l2.m4.pw.rml.w6j.x420.y1r.B421.F422",
"b3s7.c3qz.d1e.k2de.l2.p21.rq.w423.x3r2.y1xc.B3r3.F3s9",
"c424.f2.k3q4.l3t.n4.ph.rq.w1xr.B3rr.Ekx.F3rs",
"c8o.d4v.eg.i2.k3ra.l2.oe.pw.qef.w3rb.xfv.y1xc.B3uz.E4.F3rd",
"b3rl.c51.i2.kbb.l2.pe.rq.w425.B3r3.F3s9",
"b21.c426.eg.g2sj.hg.i2.j4.k427.l33.og.p1w8.qrh.r3k4.w428.x375.y8.z429.B42a.F42b",
"c8o.d4v.eg.i2.k42c.l2.m4.oe.pw.qef.w42d.xfv.y6s.B3zk.F3zl",
"asm.c1iw.dh.i2.k42e.l2.og.pw.w42f.x42g.y1xc.z3cw.E4.F42h",
"b4n.c1i7.d42i.i2.k427.l2.pw.rq.w42j.x42k.y8.z42l.Ee.F42m",
"b3z1.c8o.d4v.eg.i2.k42c.oe.pw.qef.w42d.xfv.yil.B3z9.F3zh",
"b21.c42n.dh.et.k42o.pw.w42p.xq.B42q.E4.F42r",
"b21.c42n.dh.et.hg.k42o.pw.w42p.xq.B42q.E4.F1hx",
"b4n.c1i7.d42i.i2.k427.l2.pw.rq.w42j.x42k.y8.z42s.Ee.F42m",
"bt.c426.eg.g2sj.hg.i2.j4.k3s1.l33.p21.qrh.wae.y9n.B42a.F42t",
"bt.c426.eg.g3ti.hg.i2.j4.kdy.l33.oe.p4.qrh.w11i.y9n.B42a.F42u",
"be.c42v.et.hg.ko.oe.p4n.rq.w42w.Eg.F3fs",
"bg.c1i7.d42i.i2.k427.l2.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"bt.c426.eg.g2sj.hg.i2.j4.k3s1.l33.pe.qrh.w11i.y9n.B42a.F42u",
"bt.c3yw.d42y.eg.g4p.hg.k42z.la2.og.pw.ri.w3yx.x430.ymr.z429.B3z0.F3th",
"bg.hg.kxa.l2.oe.pw.q3le.w431.y8.F432",
"bg.c1iq.hg.kxa.l2.oe.pw.q3le.w431.y8.F432",
"bg.c1i7.d42i.i2.k427.l2.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"be.et.hg.ko.l2.oe.p4n.rq.w42w.E1kv.F3fs",
"b3z1.d4v.eg.i2.k42c.l33.oe.pw.qef.w42d.xfv.yil.B434.F3zh",
"b3z1.c8o.d4v.eg.i2.k42c.oe.pw.qef.w42d.xfv.yil.B3z9.F3rd",
"bt.c3yw.dw.eg.g4p.hg.k3ta.la2.og.pw.ri.w3yx.x435.ymr.z4x.B3z0.F3th",
"bt.dh.et.k42o.l2.pw.w436.xq.B42q.E4.F437",
"bg.c1iw.dh.i2.k438.l2.og.pw.ri.w439.x43a.y1xc.zcf.E4.F43b",
"b3z1.d4v.eg.i2.k42c.l33.oe.pw.qef.w42d.xfv.yil.B434.F3rd",
"bh.c43c.f2.hg.k3r9.ld7.n4.og.p1e.w2h1.y1xc.E6c.Fns",
"c27c.i2.kfv.m4.n4.oe.pdk.q1xc.rq.w43d.xmn.y8.B43e.F43f",
"c43g.i2.ko.m4.n4.p5.qmr.rq.w43h.xmn.Bn4.F43i",
"c43g.i2.ko.m4.n4.oe.p5.qmr.rq.w43j.xmn.y8.Bn4.F43k",
"c43m.i2.m4.n4.oe.rq.s4.v4.wc7.x23.zc1.B3pu.F43n",
"bh.c43o.i2.n4.oe.p1e.rml.w43p.xmn.B43q.F43r",
"c43s.i2.m4.n4.oe.pdk.q8.rml.s4.w43t.xmn.B43u.F3pv",
"c8o.dt.i2.kb6.n4.oe.p1w8.q43v.w43w.xmn.yg4.B43x.Ee.F43y",
"b1e.c8o.i2.k43z.n4.pe.q131.rml.w1ec.xmn.B26r.En.F440",
"b1e.c8o.gtc.hg.i2.k43z.l2.n4.w6j.xmn.F441",
"c442.i2.k29.l2.n4.p4.q443.r6.w444.xmn.Ea6.F445",
"c446.dt.f2.i2.kj6.n4.rq.wae.z447.B448.Eg.F449",
"c44a.i2.k3pe.l2.p1k4.w44b.x44c.y1xc.B3pu.F3ps",
"c44d.i2.k43z.l2.m4.n4.ph.rq.wqs.xmn.F44e",
"b2.c8o.i2.k43z.l2.n4.qmr.rml.w44f.xmn.E25.F44g",
"b5.c44h.i2.k43z.n4.p44i.rq.w44j.x44k.yg4.B44l.En.F44m",
"be.c3q1.i2.kx8.n4.p1yh.q44n.w44o.xmn.y8.B44p.Ea.F44q",
"b1e.c44r.gtc.hg.i2.k43z.l2.n4.pg.w44s.xmn.F44t",
"bt.c3q1.d1pg.i2.k9m.n4.p44u.w44v.x44w.y1xc.Ea.F44x",
"bi9.c44y.g44z.hg.k450.l61.n4.p1e.w451.x452.y1xc.E453.F1uu",
"bt.c454.g1r.hg.k38.ph.w455.xq.y1xc.E1wk.F456",
"b1e.c442.i2.k1ws.l2.n4.ph.qmr.r6.wqs.xmn.E33.F457",
"bh.c454.hg.knq.pg.w458.xq.y1xc.E1wk.F459",
"bt.c45a.d4v.k2de.n4.p1e.q45b.w45c.y1xc.B45d.Ec.F45e",
"b1e.c45f.i2.k43z.l2.n4.oe.q8.rml.w1ec.xmn.yg4.Ea2.F45g",
"c45h.i2.k22h.n4.p21.w45i.xmn.B45j.E46.F45k",
"bt.g1r.hg.kx8.l2.m4.pg.w45l.xq.y1xc.E1wk.F456",
"a45m.c45n.dg.f2.h4.k3.p44i.r45o.w45p.xi4.y8.Bn4.Ee.F45q",
"c45r.i2.k43z.n4.pe.qj6.r45s.w45t.xmn.Er7.F45u",
"b5.c44y.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F45v",
"asm.bt.c45n.dg.f2.h4.k3.p44i.r45o.wtb.xi4.y8.Bn4.Ee.F45q",
"c45w.i2.kj6.n4.oe.pw.rml.w45x.xmn.y1xc.z45y.B3vq.F45z",
"be.c3q1.d9e.i2.k9m.n4.p460.rq.s4.w461.x462.y1xc.Ea.F463",
"b2.c8o.i2.k43z.l2.n4.oe.q8.rml.w1ec.xmn.yg4.Ea2.F45g",
"a45m.c45n.dg.f2.h4.k3.p44i.r45o.w45p.xi4.y8.Ee.F464",
"c3q1.i2.kx8.n4.pw.rq.w465.xmn.B466.E25.F467",
"bt.c454.g1r.hg.k38.ph.w468.xq.y1xc.E469.F456",
"bt.c454.g1r.hg.k3t1.w455.xq.y1xc.E1wk.F46a",
"b5.c44h.i2.k43z.n4.p44i.rq.w46b.x44k.yg4.B44l.En.F44m",
"be.c46c.dt.f2.hg.k10e.n4.pe.rml.wtb.xmn.y8.Ee.F46d",
"bh.c46e.hg.l1j.n4.q21z.rq.w46f.xq.B46g.Eg.F46h",
"b1e.c454.i2.k1u.n4.pg.q1r.rml.w46i.xmn.B46j.E6c.F46k",
"b2.c46l.i2.knq.l2.n4.pdp.q46m.w46n.xmn.y1xc.B46o.E25.F46p",
"c44y.i2.kj6.n4.ph.q1dd.rml.w3sn.B46q.E4v.F46r",
"b5.c44h.i2.k43z.n4.p44i.rq.w46s.x44k.yg4.B44l.En.F44m",
"c46t.i2.k46u.l6c.n4.oe.p1k4.q443.r46v.w46w.x46x.y8.B46y.E4.F46z",
"c470.i2.k3pe.m4.pi9.rq.w471.x472.y8.B3pu.E4b.F3ps",
"bt.c442.i2.l2.n4.pg.qmr.r6.w473.xmn.En.F474",
"be.c46c.dt.f2.hg.k10e.n4.pg.rml.w1pd.xmn.y8.Ee.F46d",
"b1e.c8o.gtc.hg.i2.k43z.l2.n4.w6j.xmn.F44t",
"c3q1.i2.kfv.n4.pdp.q475.w476.xmn.y1xc.B477.E46.F478",
"c45h.i2.k22h.n4.p4v.w479.xmn.y1xc.B47a.Ea.F45k",
"be.c3q1.i2.kx8.n4.pw.q47b.w47c.xmn.y8.B47d.E1j.F47e",
"c47f.i2.kx8.l2.n4.pw.rq.w47g.xmn.E4.F3ol",
"bi9.c44y.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F47h",
"be.c3q1.hg.k47i.n4.oe.pdz.w47j.y1xc.B47k.E46.Fns",
"b5.c44h.i2.k43z.n4.pw.rq.w46s.x47l.yg4.B44l.En.F44m",
"b1e.c454.i2.k29.n4.ph.qer.rml.w47m.xmn.B47n.E6c.F47o",
"b1e.c454.i2.k29.n4.ph.qer.rml.w47p.xmn.B47n.E6c.F47o",
"bt.c3q1.i2.k47q.n4.oe.p1w6.q47r.w47s.xmn.y1xc.B42q.E46.F44q",
"c2lk.i2.k46u.n4.oe.pi9.q443.r46v.w47t.x46x.y8.B47u.E4.F46z",
"bt.c3q1.hg.k2de.n4.p47v.w47w.y1xc.B3p1.Ee.Fns",
"b5.c44h.i2.k43z.n4.pev.rq.w46b.x44k.yg4.B44l.En.F44m",
"be.c46c.dt.hg.k10e.n4.p4.rml.wqs.xmn.y8.Ee.F46d",
"be.c3q1.i2.kx8.n4.pi9.q47x.rq.w6j.xmn.y1xc.B3ox.E46.F3oy",
"bi9.c47y.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F47h",
"bi9.c47y.g44z.hg.k450.l61.n4.p1e.w451.x452.y1xc.E453.F1uu",
"b2a.c47z.he.n4.ph.rml.w480.xq.B481.F482",
"c47z.n4.rml.wb2.xq.B483.Fhj",
"c8o.f2.i2.kex.l2.m4.pw.rq.w4x.xj6.F484",
"c485.i2.n4.pev.q486.rml.w487.xq.B488.E489.F48a",
"c48b.n4.ph.qrh.rml.w44s.xq.B48c.Ea6.F48d",
"c48e.i2.l2.n4.p1e.rml.w48f.xq.B48g.Er7.F3ol",
"b71.c47z.n4.p4v.rq.wae.xq.z1xx.B48h.F48i",
"b2a.c47z.he.n4.pdz.q6.rml.w48j.xq.B48k.Elu.F482",
"c48l.f2.i2.k64.n4.p3po.rq.w48m.xq.z48n.F48o",
"b5.c47y.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F45v",
"c48p.f2.i2.n4.p3pl.q48q.rml.w48r.xq.z1s.B48s.Ea.F48t",
"a48u.c48v.d4.ee.f2.he.n4.p3po.rml.w48w.x48x.y8.Ea.F293",
"b1e.c48y.de.eg.hg.k3sf.l2.n4.p48z.w490.x491.y4p.Ac.B492.E4.F493",
"c494.d4.eg.he.n4.p5.rml.wtb.x495.y1q.B496.Ea6.F293",
"c49j.i2.kwi.n4.og.p3o8.rq.s4.tg.v4.w3o9.xmn.y8.B3oa.F49k",
"a45m.c49l.dt.g49m.he.i2.j4.k49n.l2.m4.p3pl.q49.rml.s4.v4.w49o.x3pg.y2ir.B49p.F49q",
"b49r.c49s.d5t.i2.k1sj.n4.p1k4.q49t.rml.w49u.x49v.ymr.B49w.Ee.F49x",
"a49y.bt.c49z.hg.kql.l2a.p4a0.q9k.w4a1.xk.y1r.B4a2.Eg.F4a3",
"asd.c4a4.de.j4.k4a5.p5.qjr.rml.s4.w4a6.x4a7.ymr.B4a8.E4.F4a9",
"a4aa.be.c4ab.de.i2.k297.og.p5.q3x.rq.s4.w4ac.xmr.ygk.z1xx.B4ad.Ee.F3op",
"bev.c4ae.i2.n4.p4.rq.s4.v4.w4af.xq.B4ag.Ee.F4ah",
"a45m.c4ai.dg.f2.h4.k3.p44i.r45o.w45p.xi4.y8.Ee.F464",
"be.c4ai.dt.hg.k10e.n4.p4.rml.wqs.xmn.y8.Ee.F46d",
"b4k.c4ai.i2.kwi.lnh.n4.p4aj.r21v.w4ak.xq.zcf.Eg.F4al",
"be.c4ai.dt.f2.hg.k10e.n4.pe.rml.wtb.xmn.y8.Ee.F46d",
"be.c4ai.dt.f2.hg.k10e.n4.pg.rml.w1pd.xmn.y8.Ee.F46d",
"asm.bt.c4ai.dg.f2.h4.k3.p44i.r45o.wtb.xi4.y8.Bn4.Ee.F45q",
"bh.c4ai.hg.l1j.n4.q21z.rq.w46f.xq.B46g.Eg.F46h",
"c4ai.i2.kj6.n4.ph.q1dd.rml.w3sn.B46q.E4v.F46r",
"a45m.c4ai.dg.f2.h4.k3.p44i.r45o.w45p.xi4.y8.Bn4.Ee.F45q",
"c4ai.dt.f2.i2.kj6.n4.rq.wae.z447.B448.Eg.F449",
"c4ai.i2.kj6.n4.oe.pw.rml.w45x.xmn.y1xc.z45y.B3vq.F45z",
"bi9.c4am.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F47h",
"bi9.c4am.g44z.hg.k450.l61.n4.p1e.w451.x452.y1xc.E453.F1uu",
"b5.c4am.g44z.hg.k450.l2.n4.og.p1e.w451.x452.y1xc.E453.F45v",
"a4an.c8o.di9.i2.k64.og.pe9.ri.s4.t4.w4ao.xer.yj6.z4ap.B4aq.F48i",
"bt.c4ar.de.eg.hg.k41z.l4b.og.pw.r3k4.w4as.x4at.y1q.z4au.B4av.Eg.F4aw",
"bt.c4ar.de.eg.hg.k4ax.l4b.og.pw.r3k4.w4as.x4at.y1q.z4au.B4ay.Eg.F4aw",
"asm.b71.c4ar.dg.eg.gq.i2.j4.k1ab.l4b.pw.qx.w4az.x4b0.y5z.Eg.F49x",
"anl.b71.c4ar.de.eg.k33u.l4b.pw.w4b1.x4b2.ynm.Eg.F1qh",
"bt.c4ar.de.eg.hg.k41z.l4b.og.pw.r3k4.w4b3.x4b4.y3um.z4au.B4av.Eg.F4aw",
"b71.c4ar.dt.eg.gq.i2.j4.k4b5.l4b.og.pw.ri.w4b6.x4b7.y3um.z4b8.Eg.F3s3",
"a4b9.b71.c4ar.d4.eg.gq.h4.i2.j4.k33u.l4b.pw.q2x.w4az.x4b0.y4ba.Eg.F4bb",
"a4an.c4bc.di9.i2.k64.og.pe9.ri.s4.t4.w4ao.xer.yj6.z4ap.B4aq.F48i",
"a4an.c27c.di9.i2.k64.l2.og.pe9.ri.s4.t4.w4ao.xer.yj6.z4ap.B4aq.F48i",
"add.b4bi.c4bj.d3up.gf0.h4.i2.k36.mc.pg7.q4bk.r3qw.w4bl.x2w.y4bm.B4bn.E33.F4bo",
"c4bj.i2.kb6.l2.n4.o4.pgy.rrh.w4bp.xf0.yk.B4bq.E1k.F4br",
"bh.c4bj.d42i.i2.k427.l2zh.o4.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"bh.c4bj.d42i.i2.k427.l2zh.o4.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"b1e.c4bj.d4.g17x.hg.l61.pg.q6.r3tu.w6j.xq.y3tu.Bn4.F4bs",
"c4bj.i2.kb6.n4.o4.pgy.rrh.w4bt.xj6.yk.B4bu.E4.F4br",
"asz.be.c4bv.dt.e4v.gnm.hg.i2.k4bw.l2.n4.og.pi9.qjr.se.w4bx.xnm.y1q.z4by.B4bz.E4.Fns",
"c4bv.e4v.i2.kb6.m4.n4.og.pdp.r3k4.se.w4c0.xgp.z429.B3pu.Fgs",
"c4bv.ee.gj6.h4.i2.kfv.m4.n4.oe.pi0.qjr.w428.B4c1.F2bc",
"asz.c4bv.dt.e4v.gnm.hg.i2.k4bw.m4.n4.og.pi9.qjr.se.w4bx.xnm.y1q.z4by.B4bz.E4.Fns",
"a4c2.be.c4bv.g5z.hg.ie.kx8.l2.n4.qjr.w69.x1r.y8.z4c3.B4c4.E33.F4c5",
"a4c2.c4bv.g5z.hg.ie.kx8.m4.n4.qjr.w69.x1r.y8.z4c3.B4c4.E33.F4c5",
"be.c4bv.i2.k22h.l2.n4.og.pi9.r3k4.se.v4.w4c6.x4c7.z4c8.B4c9.E33.F4ca",
"a4c2.c4bv.dt.i2.kfv.m4.n4.og.p4cb.r36k.w4cc.xil.y8.z4cd.B4ce.E6c.F4cf",
"a4cg.c4ch.d1yf.i2.kql.m4.p4ci.q1xc.rml.se.w4cj.x375.y1xc.z4ck.E2v.F4cl",
"a4cg.be.c4ch.d1yf.i2.kql.l2.p4ci.q1xc.rml.se.w4cm.x375.y1xc.z4cn.E2v.F4cl",
"b71.c1dx.d4.e4v.i2.k4co.n4.oe.p4cp.q1xc.r4cq.w4cr.x4cs.y1hm.B3pu.F43y",
"a4ct.b21.c4cu.d4.ee.i2.kbr.l2.n4.og.pw.rgk.w4cv.x1w.y2lq.z4cw.B4cx.Er7.F3pv",
"a4cy.b4v.c4cu.d4.ee.i2.kbr.l2.n4.og.p1w8.rgk.w4cz.xex.y2lq.z4d0.B4d1.F4d2",
"a4dd.b4de.c4df.dt.i2.k4dg.l2.p1k4.q46m.w4dh.x1q.ygp.z2ip.B4di.F3ps",
"a49y.b2.hg.kql.l2.p1k4.q49.w4dj.x3pn.yj6.B3ot.F4a3",
"asm.b4dk.c4dl.i2.kql.l2.p5.w4dm.x3pn.z4dn.B4do.E33.F3ps",
"a49y.b1pg.c1yp.hg.kql.l2.p1k4.q49.w4dj.x3pn.yj6.B3ot.E4.F4a3",
"bt.c35.et.hg.ln.n4.oe.p2v.rq.w3q.z6e.En.F4dp",
"b4dq.c35.i2.k297.l2.n4.rq.w4dr.xq.z4ds.Ee.F4dt",
"b44i.c4du.dg.i2.k4dv.og.p4dw.q4dx.r3qw.w4dy.x4p.y8.F4dz",
"b1pg.c4e0.dt.g4p.hg.kfv.l2.ph.q3x.w4e1.x1r.y1xc.z4e2.B4e3.E4.F4e4",
"b4v.d4.i2.k1h1.l25.p4e5.q4e6.w4e7.xj6.y1xc.B4e8.F3rh",
"b1pg.c4e0.dt.g4p.hg.kfv.l2.ph.q3x.w4e1.x1r.y1xc.z4e2.B4e9.E4.F4ea",
"b1pg.c4e0.dt.g4p.hg.kfv.l2.ph.q3x.w4e1.x1r.y1xc.z4e2.B4eb.E4.F4ec",
"bt.c4ed.d4.et.i2.k329.l2.n4.p42i.rq.v4.w4ee.x10z.y1r.B4ef.F4eg",
"a4eh.bt.c4ei.d4.hg.j4.k4ej.ln.n4.p3pl.v4.w4ek.x1r.y3qw.E25.F4el",
"a4eh.bt.d4.hg.j4.k4ej.ln.n4.p3pl.v4.w4ek.x1r.y3qw.E3k.F4em",
"bh.c4ei.d4.et.j4.ln.n4.oe.pg.v4.w428.x4en.yj6.B4eo.E4.F4ep",
"b4dq.c4eq.i2.k297.n4.rq.w4dr.xq.z4ds.Ee.F4dt",
"be.c8o.dt.e4v.g3u5.i2.k4er.n4.p4es.rq.w4et.z1o0.E4v.F4eu",
"bh.c8o.dt.he.n4.p4dc.q3x.tg.w4ev.x4ew.yj6.A2a.B4ex.E33.F4ey",
"bh.dt.he.l2a.n4.pw.q3x.tg.w4ez.xgh.yj6.A2a.B4f0.E33b.F4ey",
"bt.c8o.et.k9z.l2a.n4.pg.w3ke.B4f1.E33.F4f2",
"asz.bt.c21y.dh.i2.k22z.n4.p3pl.w4f3.x5z.y1xc.B4f4.E3t.F4f5",
"a4c2.bh.c4f6.d4n.e4v.i2.k4f7.n4.pi9.q4f8.r3qw.w4f9.x5z.y1xc.B4fa.F4fb",
"a4c2.bh.c4fc.d4n.i2.k1u.n4.pw.qgf.w4fd.xgp.y1xc.Eg.F4fe",
"bt.c8o.d4v.k2de.n4.p1e.q45b.w4ff.y1xc.B45d.Ec.F45e",
"asz.bh.c4fg.dt.i2.kwi.n4.og.p1k4.r3k4.w4fh.xmr.yml.z4fi.B3pi.E33.F4fj",
"bh.c4fk.et.k9z.n4.pg.w3ke.B4f1.E33.F4f2",
"c8o.d4.g1r.he.k3.n4.p4.q6.r3tu.w6j.xq.y3tu.Bn4.Et",
"bi9.c4fl.dt.he.knq.n4.pi9.q3x.tg.w4ev.x4ew.yj6.A2a.B4fm.E33.F4ey",
"b1e.c4fn.i2.k1u.n4.pg.q1r.rml.w46i.xmn.B46j.E6c.F46k",
"bt.c4fo.et.i2.kfv.l2.m4.n4.oe.p21.rq.w3q.z6e.Bm.En.F4fp",
"be.c4fq.g5z.he.i2.n4.p44i.rml.s4.v4.w4fr.xwi.B4fs.F4ft",
"b2.c4fq.dt.g6x.he.l2.n4.p4fu.qx.rml.s4.t4.w4fv.x4fw.y4fx.B4fy.F1t",
"be.c4fq.g5z.hg.i2.n4.oe.p1k4.rml.s4.v4.w4fz.xwi.B4fs.En.F4g0",
"c4fq.i2.l2.n4.oe.p1e.q4g1.rml.w4g2.xwi.y8.B4g3.F4g4",
"c4fq.i2.m4.n4.oe.p1e.q4g1.rml.w3g1.xwi.y8.B4g5.F44q",
"bh.c4fq.d1w6.i2.k41c.la2.n4.p186.rq.w6j.xq.yg4.z41f.Eg.F41g",
"b4v.c4fq.de.i2.kfj.p1k4.qx.rml.s4.v4.w4g6.xk.y4fx.B4g7.F4g8",
"b2.c4fq.dt.i2.kgc.l2.n4.p4dw.qx.rml.s4.v4.w4g9.xk.y4fx.B4g7.F4g8",
"bh.c27c.d42i.i2.k427.l2zh.o4.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"bh.c27c.d42i.i2.k427.l2zh.o4.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"add.c4ga.d4.g1q.hg.i2.k329.m4.n4.pw.q1xc.ref.w4gb.x4gc.y8.z4gd.B4ge.E4gf.F4gg",
"add.c4ga.d4.g1r.hg.i2.k329.m4.n4.pw.q1xc.r486.w4gb.x4gc.y8.z4gd.B4ge.E4gf.F4gh",
"c4gi.hg.l25.n4.pw.w2h1.B3pu.E3t.F4gj",
"ao3.c4gk.g5b.hg.i2.kql.lzo.m4.ph.se.w4gl.x4gm.y1q.B4gn.E25.F4go",
"c4gp.d4b.i2.l4b.p25.rq.w2bi.xq.B4gq.F4gr",
"c4gp.d4b.i2.l1k.p25.rq.w2bi.xq.B4gs.F4gt",
"c4gp.d4b.i2.l1k.p25.rq.w2bi.xq.B4gs.F4gu",
"c4gp.d4b.i2.l4b.p25.rq.w2bi.xq.B4gq.F4gv",
"a4gw.c4gx.i2.k4co.m4.n4.og.pdk.r3k4.w4gy.xk.y8.z4gz.B4h0.E33.F4h1",
"c4gx.dg.i2.kfv.m4.n4.ph.r6.w4h2.xj6.ygk.z4h3.B4h4.E33.F4h5",
"a4gw.c4gx.et.i2.k4co.m4.n4.og.pw.r3k4.w4gy.x4h6.y4h7.z4gz.B4h0.E33.F4h1",
"a4gw.c4gx.et.i2.k4co.m4.n4.og.pw.r3k4.w4gy.x4h8.y4h7.z4h9.B4h0.E33.F4h1",
"a4gw.c4gx.i2.k4co.m4.n4.og.p21.r3k4.w4gy.x4ha.y1r.z4h9.B4h0.E33.F4h1",
"a4gw.c4gx.i2.k4co.m4.n4.og.p21.r3k4.w4gy.x4hb.y1r.z4gz.B4h0.E33.F4h1",
"a4gw.c4gx.i2.k4co.m4.n4.og.pdk.r3k4.w4gy.x4hc.y8.z4h9.B4h0.E33.F4h1",
"bt.c4hd.g44z.hg.kfv.l25.o4.rq.w4he.xwi.E4.F4hf",
"bh.c4hg.i2.n4.ph.rq.w4hh.xmn.y15.z4hi.Bm.F4hj",
"bh.c4hd.g44z.hg.knq.l25.p4.rq.xwi.E4.F4hk",
"bt.c4hl.g3u5.hg.knq.l1k.m3k.p4.q1r.r131.wb2.xwi.F4hm",
"bt.c4hl.f2.g3u5.hg.knq.l1k.m3k.p4.q1r.r131.wb2.xwi.F4hn",
"bt.c4hl.f2.g44z.hg.kfj.l2a.mzo.p4.rq.wb2.xwi.F4ho",
"b71.c8o.d4.e4v.i2.k4co.n4.oe.p4cp.q1xc.r4cq.w4cr.x4cs.y1hm.B3pu.F43y",
"bh.c8o.d42i.i2.k427.l2zh.o4.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"bh.c8o.d42i.i2.k427.l2zh.o4.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"b1e.c8o.d4.g17x.hg.l61.pg.q6.r3tu.w6j.xq.y3tu.Bn4.F4bs",
"c8o.i2.kb6.l2.n4.o4.pgy.rrh.w4bp.xf0.yk.B4bq.E1k.F4br",
"c8o.i2.kb6.n4.o4.pgy.rrh.w4bt.xj6.yk.B4bu.E4.F4br",
"a4cy.b4v.c8o.d4.ee.i2.kbr.l2.n4.og.p1w8.rgk.w4cz.xex.y2lq.z4d0.B4d1.F4d2",
"a4ct.b21.c8o.d4.ee.i2.kbr.l2.n4.og.pw.rgk.w4cv.x1w.y2lq.z4cw.B4cx.Er7.F3pv",
"a4ct.b21.c4hp.d4.ee.i2.kbr.l2.n4.og.pw.rgk.w4cv.x1w.y2lq.z4cw.B4cx.Er7.F3pv",
"a4cy.b4v.c4hp.d4.ee.i2.kbr.l2.n4.og.p1w8.rgk.w4cz.xex.y2lq.z4d0.B4d1.F4d2",
"b71.c4hq.d4.e4v.i2.k4co.n4.oe.p4cp.q1xc.r4cq.w4cr.x4cs.y1hm.B3pu.F43y",
"b1e.c4hr.d4.g17x.hg.l61.pg.q6.r3tu.w6j.xq.y3tu.Bn4.F4bs",
"bh.c4hr.d42i.i2.k427.l2zh.o4.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"c4hs.i2.kb6.l2.n4.o4.pgy.rrh.w4bp.xf0.yk.B4bq.E1k.F4br",
"c4hs.i2.kb6.n4.o4.pgy.rrh.w4bt.xj6.yk.B4bu.E4.F4br",
"bh.c4hr.d42i.i2.k427.l2zh.o4.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"a4ct.b21.c4ht.d4.ee.i2.kbr.l2.n4.og.pw.rgk.w4cv.x1w.y2lq.z4cw.B4cx.Er7.F3pv",
"a4cy.b4v.c4ht.d4.ee.i2.kbr.l2.n4.og.p1w8.rgk.w4cz.xex.y2lq.z4d0.B4d1.F4d2",
"b71.c4hu.d4.e4v.i2.k4co.n4.oe.p4cp.q1xc.r4cq.w4cr.x4cs.y1hm.B3pu.F43y",
"add.b4bi.c4hv.d3up.gf0.h4.i2.k36.mc.pg7.q4bk.r3qw.w4bl.x2w.y4bm.B4bn.E33.F4bo",
"c1lq.i2.kb6.l2.n4.o4.pgy.rrh.w4bp.xf0.yk.B4bq.E1k.F4br",
"bh.c4hw.d42i.i2.k427.l2zh.o4.pw.rq.w42j.x42k.y8.z42l.Ee.F42x",
"b1e.c4hw.d4.g17x.hg.l61.pg.q6.r3tu.w6j.xq.y3tu.Bn4.F4bs",
"bh.c4hw.d42i.i2.k427.l2zh.o4.p1w8.rq.w42j.x42k.y8.z433.Ee.F42x",
"c1lq.i2.kb6.n4.o4.pgy.rrh.w4bt.xj6.yk.B4bu.E4.F4br"},
B = {"ag.b5i.f2.g2.i4v.j5j.n5k.o4.p4",
"b5l.f2.g2.i4v.j5m.m1k.n5k.o2v.p2v.q5n",
"b5o.f2.g2.i4v.j5p.ma.n5k.o4.p4.q5q",
"ag.b5r.f2.g2.i4v.j5s.m46.n5k.o5t.p5t",
"b5o.f2.g2.i4v.j5u.m2a.n5k.o13.p13.q5v",
"b5o.f2.g2.i4v.j5p.m1j.n5w.o1k.p1k.q5q",
"b5o.f2.g2.i4v.j5u.m2i.n5w.o2v.p2v.q5v",
"ag.b5i.f2.g2.i4v.j5j.m1k.n5w.o1k.p1k",
"b5l.f2.g2.i4v.j5m.m2a.n5w.o46.p46.q5n",
"ag.b5r.f2.g2.i4v.j5s.n5w.oa.pa",
"ag.b5i.f2.g2.i4v.j5j.m1k.n5k.o1k.p1k",
"b5o.f2.g2.i4v.j5u.m2i.n5k.o2v.p2v.q5v",
"b5o.f2.g2.i4v.j5p.m1j.n5k.o1k.p1k.q5q",
"b5l.f2.g2.i4v.j5m.m2a.n5k.o46.p46.q5n",
"ag.b5r.f2.g2.i4v.j5s.n5k.oa.pa",
"ag.b5r.f2.g2.i4v.j5s.m46.n5w.o47.p47",
"ag.b5i.f2.g2.i4v.j5j.n5w.o47.p47",
"b5l.f2.g2.i4v.j5m.m1k.n5w.o47.p47.q5n",
"b5o.f2.g2.i4v.j5u.m2a.n5w.o47.p47.q5v",
"b5o.f2.g2.i4v.j5p.ma.n5w.o47.p47.q5q",
"b5l.f2.g2.ig.j5m.m4k.n5k.o2v.p2v.q5n",
"b5o.f2.g2.ig.j5u.m2a.n5k.o13.p13.q5v",
"ag.b7a.f2.ig.j5s.mc.n5k.o5t.p5t",
"ag.b7b.f2.ig.j5j.m1j.n5k.o4.p4",
"b5o.f2.g2.ig.j5p.m25.n5k.o4.p4.q5q",
"b5o.f2.g2.ig.j5p.m1j.n5k.o1k.p1k.q5q",
"ag.b5r.f2.g2.ig.j5s.n5k.oa.pa",
"b5o.f2.g2.ig.j5u.m25.n5k.o2v.p2v.q5v",
"ag.b5i.f2.g2.ig.j5j.m1k.n5k.o1k.p1k",
"b5l.f2.g2.ig.j5m.m2a.n5k.o46.p46.q5n",
"ag.b5i.f2.g2.ig.j5j.m1k.n5w.o1k.p1k",
"ag.b5r.f2.g2.ig.j5s.n5w.oa.pa",
"b5l.f2.g2.ig.j5m.m2a.n5w.o46.p46.q5n",
"b5o.f2.g2.ig.j5u.m25.n5w.o2v.p2v.q5v",
"b5o.f2.g2.ig.j5p.m1j.n5w.o1k.p1k.q5q",
"b8h.c2v.f2.g2.j8i.m46.n8j.oe.pg.q6f",
"b8h.c2v.f2.j5j.m2a.n8j.oe.pg.q6o",
"b8h.c2v.f2.g2.j8k.m5t.n8j.oe.pg.q6m",
"b8h.c2v.f2.g2.j8l.m2v.n8j.oe.pg.q6i",
"b8m.c2v.f2.g2.j8n.m1k.n8j.oe.pg",
"b7a.f2.g2.ig.j5s.mc.n5k.o5t.p5t",
"ag.bcz.j5m.m3o.ncf.o26.p26",
"ag.bcz.j5p.mg.ncf.o26.p26",
"ag.bcz.j5m.m3o.ncf.od0.p26",
"ag.bcz.j5p.mg.ncf.od0.p26",
"ag.bd1.c5d.j5p.mg.ncf.o26.p26",
"ag.bd1.c5d.j5m.m3o.ncf.o26.p26",
"ag.bd1.c2i.j5p.mg.ncf.o26.p26",
"ag.bd1.c2i.j5m.m3o.ncf.o26.p26",
"ag.bd1.c1k.j5p.mg.ncf.o26.p26",
"ag.bd1.c1k.j5m.m3o.ncf.o26.p26",
"bd2.g2.j5j.m1g.nd3.p1j.q6m",
"bd4.j5m.m2v.nd5.p1k.q5n",
"bd4.jd6.m13.nd3.p1k",
"bd4.j5p.m5d.nd3.pd7.qc9",
"ag.bd1.j5m.m3o.ncf.o26.p26",
"ag.bd1.j5p.mg.ncf.o26.p26",
"bd8.j5j.m46.nd9.o25.p3o.q5n",
"bd8.jda.m1j.nd9.o25.p3o.q5n",
"bd8.jdb.m2v.nd9.o25.pe.q5n",
"bd8.jdc.ma.nd9.o25.p3o.q5n",
"be8.cg.dg.ie9.jea.neb.o4.p25.q4",
"be8.cg.dg.g4k.ie9.j5m.neb.o4.p25.qa",
"bks.ct.g2.h4.ie9.jkt.m1j.nku.oe.pg.q6c",
"bkv.ct.g2.h4.ie9.jkw.nku.oe.pg.qkx",
"bks.ct.g2.h4.ie9.jkt.nku.oe.pg.q6c",
"bn6.c33.d61.g25.h4.jn7.ncf.oe.p2",
"bn6.c4.dt.g25.h4.jn7.ncf.oe.p2",
"bre.h4.jrf.m5t.nrg.o4.ph.q6c",
"bur.h4.ie9.jus.nut.o4n.pev.qlu",
"b8o.h4.ie9.juu.nuv.o4n.p5.q33",
"b8o.jv7.m2i.nv8.o1e.pe.q46",
"b8o.jv9.m4k.nv8.o1e.pe.q4",
"b8o.j5m.ma2.nv8.o1e.pe.q46",
"b8o.cvi.f2.jvj.m4v.nvk.o2v.p4v",
"b8o.cvi.f2.j8k.m4v.nvk.o4v.p4v.qjq",
"bxl.g25.ie9.jxm.mc.nxn.oxo.pg.qa",
"bxl.g25.ie9.jus.m25.nxn.oxo.pg.q4",
"ae.b12h.idk.j12i.m2i.n12j.o4.p1e.q2v",
"ae.b12k.idk.j8i.m2i.n12j.o4.p1e.q2v",
"ae.b12l.idk.j5p.m2i.n12j.o4.p1e.q2v",
"ae.b12m.idk.jv7.m2i.n12j.o4.p1e.q2v",
"ae.b12k.f2.j8i.n12n.o5t.p5t.qd0",
"ae.b12h.f2.j12i.n12n.o5t.p5t.qgv",
"ae.b12l.f2.jv7.n12o.o5t.p5t.qjq",
"ae.b12l.f2.j5p.n12n.o5t.p5t.q5n",
"ae.b12h.f2.j12i.n12n.o5t.p5t.qd0",
"ae.b12k.f2.j8i.n12p.o5t.p5t.qd0",
"ae.b12h.f2.j12i.n12p.o5t.p5t.qd0",
"ae.b12m.f2.jv7.n12p.o5t.p5t.qjq",
"ae.b12l.f2.j5p.n12p.o5t.p5t.q5n",
"ae.b12m.f2.jv7.n12o.o5t.p5t.qjq",
"ae.b12q.j5m.ka2.ncf.oh6.ph6",
"ae.b12q.ca6.d4k.j5m.ka2.ncf.oh6.ph6",
"b12r.j5m.ncf.oh6.ph6",
"ae.b12q.c6c.d25.j5m.ncf.oh6.ph6",
"ae.b12q.ckx.d2i.j5m.ncf.oh6.ph6",
"ae.b12s.ca2.da6.f2.idk.j5m.ncf.oh6.ph6",
"ae.b12s.ca6.da2.f2.idk.j5m.ncf.oh6.ph6",
"ae.b12t.idk.j5m.ncf.oh6.ph6",
"ae.b12t.ca6.da2.f2.idk.j5m.ncf.oh6.ph6",
"ae.b12t.ca2.da6.f2.idk.j5m.ncf.oh6.ph6",
"b12q.d2i.j5m.ka2.ncf.oh6.ph6",
"b12u.j5m.ncf.oh6.ph6",
"ae.b12q.d2i.j5m.ka2.ncf.oh6.ph6",
"ae.b12q.c12v.j5m.ka2.ncf.oh6.ph6",
"b12t.idk.j5m.ncf.oh6.ph6",
"at.b12w.jv7.n12x",
"ae.b12q.ca6.j5m.ka2.ncf.oh6.ph6",
"ae.b12w.j5m.ncf.oh6.ph6",
"ae.b12h.f2.j12i.n12y.o5t.p5t.qd0",
"ae.b12m.f2.jv7.n12y.o5t.p5t.qjq",
"ae.b12l.f2.j5p.n12y.o5t.p5t.q5n",
"ae.b12k.f2.j8i.n12y.o5t.p5t.qd0",
"b1a0.f2.jxm.ma.ncf.pe.qa6",
"b1a1.j12i.ma2.n1a2.oh.p1e",
"b1al.f2.jrf.m5d.n1am.ovi.p1an.q1ao",
"b1ap.f2.j12i.my0.n1aq.o1ar.p1an",
"b1as.f2.j1at.my9.n1au.o21.p4n.q1ao",
"b1as.f2.j1av.m2v.n1am.o82.p82.q1ao",
"b1as.f2.j1aw.my9.n1am.o21.p21.q1ao",
"b1ed.f2.g1j.jkw.me.n1ee.ph.q4k",
"bks.g2.j1ff.m1bl.n1fg.o21.ph.q1fh",
"b1fi.g2a.j12i.m1bl.n1fj.o21.ph.q78",
"ae.b1fi.jv7.m1bl.n1fj.o21.ph.q3o",
"ae.b1gc.j5m.m2a.n1gd.onh.pnh",
"b1hf.j1hg.m5t.n1hh.oh.p1e.q5v",
"b1hf.j1hi.m2v.n1hh.oh.p1e",
"b1ik.j5j.m5t.n1il.odk.p5",
"b1ik.j5j.n1il.odk.p5",
"b1ik.j5s.mc.n1il.odk.p5",
"b1ik.jdc.m5d.n1il.odk.p5",
"b1ik.jdb.ma.n1il.odk.p5",
"bks.f2.g2.j1hi.my9.n1jp.o4.pgy",
"b1jq.f2.j1jr.m5t.n1js.o4.p4n.q1ao",
"bks.f2.g2.j1jt.m2v.n1jp.o4.pdz.q5v",
"h4.i1k4",
"b1ks.g4k.j1kt.m5t.n1ku.ot.ph.qg",
"b1ks.j1hg.m46.n1ku.ot.ph.q1kv",
"b1lj.jdc.n1lk.o4n.p1e",
"b1lj.j1ll.m46.n1lk.o4n.pgy",
"b1lj.jdb.m5t.n1lk.o4n.p1e",
"b1ly.h4.i1k4",
"bsk.h4.i1k4",
"bsh.h4.i1k4",
"b1o3.f2.j1o4.m2.n1o5.oe.ph",
"b1ou.j12i.my9.n1ov.on.pt",
"ae.b1qq.i1e.j1qr.m9e.n1hh.og.pw",
"a4v.b1qq.i1e.j1ll.m2v.n1qs.o4n.p1qt.qn",
"b1qu.i1e.j5p.m5d.n1qs.o4n.pw.qn",
"at.b1qv.j1ll.m4v.n1qs.o4v.p4v",
"at.b1qv.j12i.m4v.n1hh.o4v.p4v",
"ag.b1s9.jv7.m5x.n1sa.o21.ph.q3o",
"ag.bks.g2.jv7.m1s8.n1sa.og.pg.q1j",
"ag.b1sb.jus.m4v.n1sa.og.pg.q1j",
"bks.g2.j8i.m4v.n1sa.og.pg.q1j",
"ag.b1sc.j5m.m3o.n1sa.og.pg.q1j",
"ae.b1sd.c6c.dg.f2.jv7.me.n1se.oe.p4",
"b1uv.j1uw.mg.n1ux.o1uy.p1uz",
"b1uv.j1v0.m13.n1ux.o1uy.p1v1",
"b1uv.j1v2.m127.n1ux.o1uy.p1uz",
"b1uv.ct.dt.j1v2.me.n1ux.o4v.p4v",
"b1uv.ct.dt.j1uw.m71.n1ux.oe.pe",
"b1w3.j1w4.m13.n1w5.oi9.pev",
"ae.b1w3.j5u.my0.n1w5.odk.p1w6",
"ae.b1w3.j1w7.m9e.n1w5.oi9.p1w8",
"ae.b1w3.j1w9.m1kv.n1w5.ow.pdk",
"ae.b1w3.j5j.m1g.n1w5.o1e.p1w8",
"agy.b1x9.e2.f2.g2.iw.j1xa.m2.oe.pe.q77",
"ae.b1yg.c21.d21.f2.hn.i1yh.jv7.m25.n120.o4.p4.qr7",
"ae.b1yi.c1yj.d1yj.f2.hn.i1yh.jea.n120.o4.p4",
"ae.b1yi.c21.d21.f2.hn.i1yh.jv7.m25.n120.o4.p4.qr7",
"ae.b1yi.c21.d21.f2.hn.i1yh.jea.n120.o4.p4",
"ae.b1yg.c1yj.d1yj.f2.hn.i1yh.jv7.m25.n120.o4.p4.qr7",
"ae.b1yg.c1yj.d1yj.f2.hn.i1yh.jea.n120.o4.p4",
"ae.b1yi.c1yj.d1yj.f2.hn.i1yh.jv7.m25.n120.o4.p4.qr7",
"ae.b1yg.c21.d21.f2.hn.i1yh.jea.n120.o4.p4",
"b20l.j12i.me.n20m.o5t.p5t.q25",
"b20n.j1hg.me.n20m.o5t.p5t.q25",
"b20o.j1jt.me.n20m.o5t.p4v.q25",
"b1hf.j1ll.m4v.n21w.o3o.p3o.qa",
"b21x.g2.j5m.mg.n21w.o3o.p3o.q4",
"b21x.j1hg.m3o.n21w.o3o.p3o.q4",
"bks.g2.j1kt.m4v.n21w.o3o.p3o.qa",
"b8o.f2.j277.n278.oh.p1e.q25",
"b3i.j5m.m9e.n2fc.o1qt.pdp",
"b3i.j2fd.m5d.n2fe.oxo.p2ff",
"b3i.j2fg.m2v.n2fe.oxo.p2ff",
"b2g7.j1hi.m2v.n1hh.o1e.pw",
"b2g7.j12i.m5t.n1hh.o4n.pw.q5v",
"b2gs.j2gt.m4v.n2gu.o2v.pe.q2a",
"b2gv.jd6.mg.n2gu.o2v.pe.q2gw",
"b2gs.jkw.me.n2gu.o2v.pe.q2a",
"b2gs.j1hg.m4v.n2gu.o2v.pe.q2a",
"b21k.j1ll.m4v.n2gu.o2v.pe.q2a",
"b2gv.j2gx.me.n2gu.o2v.pe.q2a",
"ae.b2hf.j5j.m9e.n2hg.o3o.p47",
"ae.b2hf.jv7.m13.n2hg.oe.p47",
"ae.b2hh.j5j.m2v.n2hg.o3o.p47",
"ae.b2hi.jv7.m270.n2hg.oe.p47",
"ae.b2hh.j1ff.m5d.n2hg.o3o.p47",
"ae.b2hf.j1ff.my9.n2hg.o3o.p47",
"b2hm.it.j1hg.m78.ncf.o4k.p4k",
"b2hm.it.j1hg.m1s8.ncf.o4k.p4k",
"b2hm.it.j1hg.m3o.ncf.o4k.p4k",
"at.b2i8.j1ll.mvi.n1qs.o4v.p4v",
"at.b2i8.j12i.mvi.n1hh.o4v.p4v",
"ae.b2i9.i1e.j1hi.m5t.n1hh.o1e.pw",
"ae.b22t.g2.i1e.j5p.n1qs.o4n.pw.qn",
"a2.b2ia.g2.i1e.j5p.ma.n1qs.o4n.pw.qn",
"b2ib.j1w9.m2v.n2fe.o4n.p1uy",
"b2ib.j5m.m9e.n2fe.o4n.pw",
"b2ib.j1hg.m5d.n2fe.o4n.p1e",
"b8o.h4.iw.j2od.ke.m4v.o2oe.p2oe",
"b8o.jd6.m5d.n2qm.o4.ph.qe",
"at.b2r4.g25.j2r5.m13.n2r6.o4.pdz",
"at.b2r4.g25.j1hg.m5d.n2r6.o4.p4n",
"ah.b2r4.g25.j1jt.m2v.n2r6.o4.p4n",
"ae.b2r4.g25.j1jt.m2v.n2r6.on.pg",
"ae.b2r4.g25.j2r5.m13.n2r6.on.pg",
"ae.b2r4.g25.j1hg.m5d.n2r6.on.pg",
"at.b2rg.ga2.j1hg.m5d.n2rh.o25.p2v",
"ah.b2rg.ga2.j1jt.m2v.n2rh.o25.p2v",
"at.b2rg.g25.j1hg.m5d.n2r6.o4.pt",
"ah.b2rg.g25.j1jt.m2v.n2r6.o4.pt",
"b2hm.it.j1hg.m3o.n2rn.o4k.p4k",
"at.b2ur.j12i.me.n1hh.o4v.p4v",
"at.b2ur.j1ll.m62.n1qs.o4v.p4v",
"ae.b2us.i1e.j1hi.m9e.n1hh.o1e.pw",
"at.b2us.g2.i1e.j2ut.m2v.n1qs.o4n.pdk.qn",
"a2.b2ia.g2.i1e.j5p.m5d.n1qs.o4n.pw.qn",
"b2of.i4v.j1hg.m5t.n2x1.o25.pg",
"b2x2.i4v.jda.n2x1.o25.pg",
"ae.b2z3.jn7.my9.n1qs.o4n.p1e.q5v",
"ae.b2z4.jn7.m9e.n1qs.o4n.p1e.qn",
"b2z5.j1hi.m5d.n1hh.o1e.p1e.qa2",
"b2z3.j1hi.m2v.n1hh.o1e.p1e",
"at.b2z4.j1ll.mvi.n1qs.oe.pe",
"at.b2z3.j12i.mvi.n1hh.oe.pe",
"b2za.j5m.mg.n1ux.o1uy.p1uz",
"b2za.jus.m127.n1ux.o1uy.p1uz",
"b2za.j5u.m13.n1ux.oi9.pdp",
"b319.j5j.m2v.n31a.o31b.p31c",
"b319.j5s.m5d.n31a.o31b.p31d",
"b319.j5s.m5d.n31a.o31x.p31y",
"b319.j5j.m2v.n31a.o31x.p31z",
"b319.j5s.m5d.n31a.o1e.pdz",
"b319.j5j.m2v.n31a.o1e.pt",
"a32e.b32f.f2.j32g.kt.m33.ot.pt",
"an.b32f.c32h.d32i.f2.j32g.kt.m33.ot.pt",
"an.b32f.f2.j32g.kt.m33.o32j.p32j",
"b35.f2.j1hg.mg.n32r.og.p2a",
"bks.f2.g2.j1kt.m5x.n32r.og.p2a.qn",
"b1iy.j33w.mzo.n1gd.o4n.p4n",
"b36l.g2i.j36m.m5d.n36n.oc.pc",
"at.b36x.i5.j36y.o36z.p36z",
"b8o.h4.iw.j2od.ke.m4v.o2i.p2i",
"b3af.f2.j5m.m9e.n3ag.o4v.p4v.q5v",
"b3af.f2.j3ah.m2v.n3ag.oe.pe",
"b3af.f2.jv7.my9.n3ag.o4v.p4v.q5v",
"b3bz.cg.dg.i5.j3c0.k6q.lg.m12v.n3c1.o21.pt",
"b3bz.cg.dg.i5.j3c0.k6q.lg.m4k.n3c1.o21.pt",
"b3ce.j5j.me.n3cf.on.p4v",
"b3ce.j2ut.me.n3cf.on.p4v.q5n",
"b8o.jdb.m127.n1ux.o3d1.pg",
"b8o.jus.m13.n1ux.o3d1.pg",
"b8o.j5j.mg.n1ux.o3d1.pg",
"b3db.j5m.m46.n3dc.og.p4n.q2v",
"b3db.jxm.m46.n3dc.o4.p4n.q2v",
"b3dd.c127.f2.j3de.m2v.n3df.o4.pt",
"b3dd.c127.f2.jkw.m2v.n3df.og.pt",
"b3dd.c127.f2.j3dg.m2v.n3df.o4.pt",
"b3dd.c127.f2.j1hg.m2v.n3df.o4.pt",
"b3e2.f2.h4.j3e3.ke.n3e4.o4.p4n",
"b3e5.f2.h4.j3e3.k25.n3e4.o4.p4n",
"ag.b3e6.f2.j1hg.n3e7.o2i.p4k",
"ah.b3ee.i1e.j32g.m1c.n3ef.oe.pi9",
"b3ee.i1e.j5p.me.n3ef.o4n.pw.qn",
"a4v.b3ee.i1e.jv7.mg.n3eg.o4n.pi9.qa2",
"at.b3ee.i1e.j5m.m127.n3eg.o4n.pi9.qa2",
"at.b3eh.j12i.m4v.n1hh.o7l.p4n",
"at.b3eh.j1ll.m4v.n1qs.o7l.p4n",
"b8o.f2.g2.h4.j3g5.ncf.oe.pe",
"b3g6.j1av.m4b.n3g7.o4.pev",
"b3g6.j1hg.m4b.n3g7.o4.pev",
"ae.b3g6.j12i.m47.n3g8.o4.pev",
"b3g6.jxm.m4b.n3g7.o4.pev",
"b3g9.jn7.n3ga.on.p4n",
"b3g9.j1hi.m46.n3ga.on.ph",
"b8o.jv9.m4k.n3ib.o3ic.p3ic",
"b8o.j5m.ma2.n3ib.o3ic.p3ic",
"b8o.jv7.m2i.n3ib.o3ic.p3ic",
"b28v.j5j.m3o.n3iy.ot.pdz",
"b28v.j5m.m5x.n3iy.o21.p21",
"b28v.j2ut.mg.n3iy.o21.p21",
"b3l6.gc.jn7.n3lh.o4.pi9",
"bks.g2.j1aw.m1j.n3lh.o4.pi9.qa6",
"b3l6.gc.j1hg.m1k.n3lh.o4.pw.qr7",
"b3md.j1hg.m71.n3me.o4v.p4n.q3o",
"b3md.g2.j5m.m4v.n3me.o4v.p4n.q1s8",
"bks.g2.j1ff.m62.n3me.o4v.p4n.q78",
"bks.g2.j1ff.me.n3me.o4v.p4n.q78",
"b3nc.ce.d4r.f2.g2.h4.i1k4.j5m.mn.n3nd.o4v.p4",
"b3nc.ce.dg.f2.g2.h4.i1k4.j5m.mn.n3nd.o4v.p4",
"bks.f2.g2.j3nr.ke.l4.n1xt.o1an.p1an",
"b27c.h4.j43l.m33.nn4.o21.p21",
"b497.de.f2.h4.i1k4.j498.m17y.n499.o2.pfm",
"an.b497.c21.f2.i1k4.j49a.k2i.m49b.n49c.o4.ph",
"a1e.b497.c21.f2.i1k4.j498.k25.m49b.n49c.og.pfm",
"ae.b49d.j49e.k49f.m2i.n49g.o1e.pev.q6c",
"ae.b49h.j49i.k2i.mzo.n49g.o1e.pg7.q6c",
"ae.b49h.jn7.k2i.mzo.n49g.o1e.pi9.q6c",
"a1e.b3q1.ch.f2.i1k4.j498.k25.m49b.n49c.og.pfm",
"b3q1.dh.f2.h4.i1k4.j498.m17y.n499.o2.pfm",
"an.b3q1.ch.f2.i1k4.j49a.k2i.m49b.n49c.o4.ph",
"ah.b24o.d4.h2a.idk.j4d3.k4d4.lg.m4k.n4d5.p4k",
"ah.b24o.c33.d4.h2a.idk.j4d3.k4d4.lg.mc.n4d5.oe.p4.q33",
"b1e1.h4.j2gx.k4b.m43.n4d6.ohx.phx.q4",
"b1e1.h4.j4d7.k4b.m33.n4d8.odz.pdz.q33",
"b1e1.h4.j4d9.kd7.m4r.n4da.oh.ph.q4",
"b1e1.h4.j4db.kzo.m33.n4d8.o4dc.p4dc.q4",
"ah.b34e.c33.d4.h2a.idk.j4d3.k4d4.lg.mc.n4d5.oe.p4.q33",
"ah.b4hx.d4.h2a.idk.j4d3.k4d4.lg.m4k.n4d5.p4k",
"ah.b4hx.c33.d4.h2a.idk.j4d3.k4d4.lg.mc.n4d5.oe.p4.q33"},
T = {"b22v.ec.f1k.i47.j1hg",
"b22w.ec.f1k.i47.j8k",
"b22x.ec.f1k.g4.i47",
"bks.ec.f2.i47.j1aw",
"bks.e3k.f2.jrf.m2o2.n2o3",
"j5s.m2o2",
"j5j.m2o2",
"m2o2",
"b4bd.d2.j4be.k1e.lg.m4bf.n4bg",
"b4bd.d2.j4bh.k1e.lg.m4bf.n4bg",
"ah.b4bd.d2.e4.fn.j36y.kn.m4hy.n4hz",
"b454.d2.j4be.k1e.lg.m4bf.n4bg",
"b454.d2.j4bh.k1e.lg.m4bf.n4bg",
"ah.b4i0.d2.e4.fn.j36y.kn.m4hy.n4hz",
"bks.eg.f2.j4i1.m4i2",
"b4i3.eg.f1k.j4i4.m4i2",
"ag.b4i5.ey9.jkw.m4i6.n4i7",
"b4i8.e46.jkw.m4i9.n4ia",
"bd.e2i.m4ib.n4ic",
"b8o.e4.j36y.m4id.n4ie",
"b8o.e4.i4if.j36y.m4id.n4ie",
"b8o.e4.i4ig.j36y.m4id.n4ie",
"b8o.eg.j1uw.m4ih.n4ii",
"b1dx.e4.g4.m4ij.n4ik",
"b1i7.e4.g4.m4ij.n4ik",
"b4il.eg.i5n.j3c0.m4im.n4x",
"b8o.e4.j36y.m4in.n4io",
"a21.b4ip.c2.d2.ez8.i2.j36y.m4iq"},
TS = {11,9,10,12,13,14,15,16,17,18,19,20,21,22,1,2,3,4,23,24,25,26,27,28,5,6,7,8},
P = {
{"Rig 1","r",0,"R|HRP|2,2,1;P|27.95,18.35,28.05|0,8.175,0;P|0.95,1,1|0,3.8,0,-0.0871,0,0.9962,0,1,0,-0.9962,0,-0.0871;P|0.95,1,1|0,2.2,0;P|28,1,28|0,-3,0.5;P|15,15,15|0,15.3,0.15;R|Torso|2,2,1;R|Head|2,1,1;R|LArm|1,2,1;R|LLeg|1,2,1;R|RArm|1,2,1;R|RLeg|1,2,1;A|0|0,0,0;A|2|0,2.842,-10.9;A|2|3.5,1.19,10.15;A|3|-3.4,5.944,-7.5;A|3|5.3,0.006,7.5;A|4|0,0.5,0;A|5|0,0,0;A|6|0,0,-0.5;A|6|0,-1,0.5;A|6|0,-1,-0.5;A|6|0,0,0.5;A|6|0,-1,0;A|6|-1,1,0;A|6|0,1,0;A|6|1,1,0;A|7|0,0.6,0;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0,0;A|8|0,-1,0;A|8|0,1,0;A|9|0,-1,0;A|10|0,-1,0;A|10|0,1,0;A|11|0,-1,0;E|1|1|||;E|1|2|||;E|1|3|||;E|1|4|||;E|13|5|||;E|13|6|||;E|13|7|||;E|13|8|||;E|13|9|||;E|13|10|||;E|13|11|||;E|13|11|||;E|13|12|||;E|13|13|||;E|13|14|||;E|13|5|||;E|13|15|||;E|13|16|||;E|13|17|||;E|14|15|||;E|14|16|||;E|14|17|||;E|14|5|||;E|14|14|||;E|14|9|||;E|14|8|||;E|14|13|||;E|14|12|||;E|14|11|||;E|14|11|||;E|14|6|||;E|14|10|||;E|14|7|||;E|14|5|||;E|15|7|||;E|15|11|||;E|15|5|||;E|15|9|||;E|15|6|||;E|15|17|||;E|15|12|||;E|15|16|||;E|15|5|||;E|15|13|||;E|15|15|||;E|15|14|||;E|15|8|||;E|15|11|||;E|15|10|||;E|16|5|||;E|16|15|||;E|16|17|||;E|16|5|||;E|16|11|||;E|16|11|||;E|16|10|||;E|16|12|||;E|16|7|||;E|16|13|||;E|16|6|||;E|16|8|||;E|16|14|||;E|16|16|||;E|16|9|||;E|4|18|||;E|4|19|||;E|17|20|||;E|17|21|||;E|17|22|||;E|17|23|||;E|17|24|||;E|17|25|||;E|17|26|||;E|17|27|||;E|17|28|||;E|17|29|||;E|17|30|||;E|4|31|||;E|4|32|||;E|18|33|||;E|18|34|||;E|18|35|||;E|18|36|||;E|18|37|||;E|18|38|||;E|18|39|||;E|18|40|||;E|18|41|||;E|18|42|||;E|18|43|||;E|18|44|||;E|18|45|||;E|18|46|||;E|18|47|||"},
{"Rig 2","r",0,"R|HRP|2,2,1;P|6,1,6|-0.01,-3.42,0;R|LArm|1,2,1;R|Torso|2,2,1;R|RArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;A|0|0,0,0;A|1|0.16,0,0;A|1|0,0.5,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,-1,0;A|3|0,-1,0.5;A|3|0,1,0;A|3|-1,1,0;A|3|0,0,-0.5;A|3|1,1,0;A|3|0,0,0.5;A|3|0,0,-0.51,1,0,0,0,0,1,0,-1,0;A|3|0,-1,-0.5;A|4|-0.525,0.92,0.005,0,0,1,1,0,0,0,1,0;A|4|0.505,0.92,-0.005,0,0,1,1,0,0,0,1,0;A|4|0,0.92,-0.52,0,-1,0,1,0,0,0,0,1;A|4|0.515,-0.96,-0.005,0,0,1,1,0,0,0,1,0;A|4|-0.005,-1.02,-0.005,0,-1,0,0,0,1,-1,0,0;A|4|0,-0.96,0.525,0,-1,0,1,0,0,0,0,1;A|4|0,-1.02,0,1,0,0,0,0,1,0,-1,0;A|4|0,0,0;A|4|0,-0.96,-0.51,0,-1,0,1,0,0,0,0,1;A|4|-0.005,-1.02,-0.495,0,-1,0,0,0,1,-1,0,0;A|4|0,-1,0;A|4|-0.005,-1.02,-0.035,0,1,0,0,0,1,1,0,0;A|4|0.49,-1.02,0,1,0,0,0,0,1,0,-1,0;A|4|-0.5,-1.02,0,-1,0,0,0,0,1,0,1,0;A|4|0,1,0;A|4|-0.515,-0.96,0.005,0,0,1,1,0,0,0,1,0;A|4|0,0.92,0.515,0,-1,0,1,0,0,0,0,1;A|4|-0.005,-1.02,0.455,0,1,0,0,0,1,1,0,0;A|4|-0.01,-1.02,0,-1,0,0,0,0,1,0,1,0;A|5|0,-1,0;A|6|0,-1,0;A|7|-0.092,-0.237,-0.61,0.1736,-0.9848,0,0.9848,0.1736,0,0,0,1;A|7|0,0,0;A|7|-0.13,-0.54,-0.61,0,-1,0,1,0,0,0,0,1;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0.6,0;L|0|1,8|1,0.13725,0.13725;E|1|48|||;E|1|49|||;E|1|50|||;E|1|51|||;E|1|52|||;E|9|53|||;E|1|54|||;E|10|55|||;E|10|56|||;E|10|57|||;E|10|58|||;E|10|59|||;E|10|60|||;E|10|61|||;E|20|62|||;E|20|63|||;E|20|64|||;E|20|65|||;E|20|66|||;E|20|67|||;E|20|68|||;E|20|69|||;E|4|70|||;E|43|71|||;B|25|23|1;B|25|23|2;B|25|23|3;B|25|23|4;B|25|23|5;B|27|38|5;B|27|38|4;B|27|38|1;B|27|38|2;B|27|38|3;B|30|24|5;B|30|24|4;B|30|24|2;B|30|24|1;B|30|24|3;B|31|26|6;B|31|26|7;B|31|26|8;B|31|26|9;B|31|26|10;B|34|28|11;B|34|28|12;B|34|28|13;B|34|28|14;B|34|28|15;B|35|40|9;B|35|40|10;B|35|40|8;B|35|40|7;B|35|40|6;B|37|22|4;B|37|22|1;B|37|22|3;B|37|22|5;B|37|22|2;B|39|33|8;B|39|33|10;B|39|33|6;B|39|33|9;B|39|33|7;B|43|45|16;B|43|45|17;B|43|45|18;B|43|45|19;B|43|45|20"},
{"Rig 3","r",0,"R|HRP|2,2,1;P|3.43,1,3|0,-3.42,0.25;R|LLeg|1,2,1;R|Torso|2,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|LArm|1,2,1;R|RLeg|1,2,1;A|1|-0.113,-0.11,0;A|1|0,0.55,0;A|0|0,0,0;A|2|0,-1,0;A|3|1,1,0;A|3|0,-1,0.5;A|3|0,-1,-0.5;A|3|0,0,-0.5;A|3|0,0,-0.51,1,0,0,0,0,1,0,-1,0;A|3|0,-1,0;A|3|0,1,0;A|3|-1,1,0;A|3|0,0,0.5;A|4|-0.515,-0.96,0.005,0,0,1,1,0,0,0,1,0;A|4|-0.005,-1.02,-0.005,0,-1,0,0,0,1,-1,0,0;A|4|0,0.92,0.515,0,-1,0,1,0,0,0,0,1;A|4|0,-1.02,0,1,0,0,0,0,1,0,-1,0;A|4|-0.005,-1.02,-0.035,0,1,0,0,0,1,1,0,0;A|4|0.49,-1.02,0,1,0,0,0,0,1,0,-1,0;A|4|0,-0.96,0.525,0,-1,0,1,0,0,0,0,1;A|4|-0.005,-1.02,-0.495,0,-1,0,0,0,1,-1,0,0;A|4|0,0.92,-0.52,0,-1,0,1,0,0,0,0,1;A|4|0,-0.96,-0.51,0,-1,0,1,0,0,0,0,1;A|4|-0.5,-1.02,0,-1,0,0,0,0,1,0,1,0;A|4|0,1,0;A|4|-0.01,-1.02,0,-1,0,0,0,0,1,0,1,0;A|4|-0.525,0.92,0.005,0,0,1,1,0,0,0,1,0;A|4|0,0,0;A|4|0.505,0.92,-0.005,0,0,1,1,0,0,0,1,0;A|4|0.515,-0.96,-0.005,0,0,1,1,0,0,0,1,0;A|4|-0.005,-1.02,0.455,0,1,0,0,0,1,1,0,0;A|4|0,-1,0;A|5|0,0,0;A|5|-0.092,-0.237,-0.61,0.1736,-0.9848,0,0.9848,0.1736,0,0,0,1;A|5|0,0.6,0;A|5|0,0,-0.6;A|5|-0.13,-0.54,-0.61,0,-1,0,1,0,0,0,0,1;A|5|0,0.6,0;A|6|0,1,0;A|6|0,-1,0;A|7|0,-1,0;L|0|1,8|1,0.13725,0.13725;E|1|72|||;E|1|73|||;E|8|74|||;E|1|75|||;E|1|76|||;E|9|77|||;E|9|78|||;E|9|79|||;E|9|80|||;E|9|81|||;E|9|82|||;E|16|83|||;E|16|84|||;E|16|85|||;E|16|86|||;E|16|87|||;E|16|88|||;E|16|89|||;E|41|71|||;B|21|34|21;B|21|34|22;B|21|34|23;B|21|34|24;B|21|34|25;B|26|24|26;B|26|24|27;B|26|24|28;B|26|24|29;B|26|24|30;B|27|23|25;B|27|23|24;B|27|23|22;B|27|23|21;B|27|23|23;B|28|22|31;B|28|22|32;B|28|22|33;B|28|22|34;B|28|22|35;B|30|29|21;B|30|29|24;B|30|29|25;B|30|29|22;B|30|29|23;B|31|33|31;B|31|33|32;B|31|33|34;B|31|33|33;B|31|33|35;B|37|36|22;B|37|36|21;B|37|36|23;B|37|36|25;B|37|36|24;B|38|25|34;B|38|25|32;B|38|25|31;B|38|25|33;B|38|25|35;B|41|44|19;B|41|44|16;B|41|44|20;B|41|44|18;B|41|44|17"},
{"Rig 4","r",0,"R|LLeg|1,2,1;R|RLeg|1,2,1;R|HRP|2,2,1;P|2.74,0.02,2.32|-0.23,-2.93,-1.61;P|4.16,0.075,2.5|-0.21,-2.942,-2.21;R|Head|2,1,1;R|Torso|2,2,1;R|LArm|1,2,1;R|RArm|1,2,1;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0,0;A|5|0,0.6,0;A|5|0,0.6,0;A|5|0,0,-0.6;A|5|0,0,0;A|5|-0.092,-0.237,-0.61,0.1736,-0.9848,0,0.9848,0.1736,0,0,0,1;A|5|-0.08,-0.54,-0.61,0,-1,0,1,0,0,0,0,1;A|6|1,1,0;A|6|0,-1,-0.5;A|6|0,-1,0;A|6|0,-1,0.5;A|6|0,0,-0.51,1,0,0,0,0,1,0,-1,0;A|6|0,1,0;A|6|0,0,-0.49,0,-1,0,0,0,1,-1,0,0;A|6|0,0,-0.5;A|6|0.061,-0.13,0.042;A|6|0.4,-2.85,-1.77,0,-1,0,0,0,1,-1,0,0;A|6|0,0,0.5;A|6|-1,1,0;A|7|0,-1,0;A|7|0,1,0;A|8|-0.515,-0.96,0.005,0,0,1,1,0,0,0,1,0;A|8|0,0,0;A|8|0,1,0;A|8|-0.005,-1.02,-0.035,0,1,0,0,0,1,1,0,0;A|8|-0.525,0.92,0.005,0,0,1,1,0,0,0,1,0;A|8|0.49,-1.02,0,1,0,0,0,0,1,0,-1,0;A|8|0,-1,0;A|8|0,-1.02,0,1,0,0,0,0,1,0,-1,0;A|8|0.515,-0.96,-0.005,0,0,1,1,0,0,0,1,0;A|8|-0.005,-1.02,-0.495,0,-1,0,0,0,1,-1,0,0;A|8|0.505,0.92,-0.005,0,0,1,1,0,0,0,1,0;A|8|-0.5,-1.02,0,-1,0,0,0,0,1,0,1,0;A|8|0,0.92,-0.52,0,-1,0,1,0,0,0,0,1;A|8|0,-0.96,-0.51,0,-1,0,1,0,0,0,0,1;A|8|-0.01,-1.02,0,-1,0,0,0,0,1,0,1,0;A|8|0,-0.96,0.525,0,-1,0,1,0,0,0,0,1;A|8|-0.005,-1.02,0.455,0,1,0,0,0,1,1,0,0;A|8|0,0.92,0.515,0,-1,0,1,0,0,0,0,1;A|8|-0.005,-1.02,-0.005,0,-1,0,0,0,1,-1,0,0;E|3|90|||;E|3|91|||;E|3|92|||;E|4|93|||;L|2|1,8|1,0.13725,0.13725;E|16|71|||;E|22|94|||;E|22|95|||;E|22|96|||;E|22|97|||;E|22|98|||;E|22|99|||;E|22|100|||;E|22|101|||;E|22|102|||;E|22|86|||;E|26|103|||;B|16|17|20;B|16|17|18;B|16|17|16;B|16|17|17;B|16|17|19;B|24|27|36;B|24|27|37;B|24|27|38;B|24|27|39;B|24|27|40;B|32|36|41;B|32|36|21;B|32|36|25;B|32|36|22;B|32|36|24;B|37|39|29;B|37|39|28;B|37|39|26;B|37|39|30;B|37|39|27;B|40|42|24;B|40|42|41;B|40|42|21;B|40|42|25;B|40|42|22;B|41|50|32;B|41|50|33;B|41|50|31;B|41|50|35;B|41|50|34;B|43|46|31;B|43|46|34;B|43|46|35;B|43|46|33;B|43|46|32;B|45|44|41;B|45|44|24;B|45|44|22;B|45|44|25;B|45|44|21;B|47|49|22;B|47|49|24;B|47|49|41;B|47|49|21;B|47|49|25;B|48|35|34;B|48|35|31;B|48|35|33;B|48|35|35;B|48|35|32"},
{"Rig 5","r",0,"R|RLeg|1,2,1;R|LLeg|1,2,1;R|Head|2,1,1;R|RArm|1,2,1;R|Torso|2,2,1;R|HRP|2,2,1;R|LArm|1,2,1;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0.6,0;A|2|0,0,-0.6;A|2|0,0,0;A|2|0,0.6,0;A|3|0,1,0;A|3|0,-1,0;A|4|0,-1,-0.5;A|4|0,0,-0.5;A|4|1,1,0;A|4|0,1,0;A|4|-1,1,0;A|4|0,-1,0;A|4|0,-1,0.5;A|4|0,0,0.5;A|5|0,-2.9,0;A|5|0,0,0;A|6|0,-1,0;A|6|0,1,0;E|23|104|||;E|24|105|||;E|24|106|||"},
{"Rig 6","r",0,"R|HRP|2,2,1;P|15.1,0.117,15.1|0.01,-2.905,-0.065;R|Torso|2,2,1;R|LLeg|1,2,1;R|LArm|1,2,1;P|5.09,0.9,0.48|2.797,-1.06,2.077,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;R|RArm|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;A|1|0,0,0;A|0|0,0,0;A|2|0,-1,-0.5;A|2|0,0,-0.5;A|2|0,0,0;A|2|1,1,0;A|2|-2.215,0.93,1.063,0.9659,0,0.2588,0,1,0,-0.2588,0,0.9659;A|2|0,1,0;A|2|0,-1,0.5;A|2|-1,1,0;A|2|2.315,0.93,1.063,0.9659,0,-0.2588,0,1,0,0.2588,0,0.9659;A|2|0,-1,0;A|2|0,0,0.5;A|3|0,-1,0;A|4|1.494,-0.99,0.945,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|1.941,-0.24,0.933,0.7849,0.4226,0.4532,-0.5,0,0.866,0.366,-0.9063,0.2113;A|4|1.578,-1.19,0.764,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|5.457,-1.49,2.573,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|0,-1,0;A|4|-1.491,-0.99,-0.723,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|1.578,-0.77,0.764,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|1.941,-1.74,0.933,0.7849,0.4226,-0.4532,0.5,0,0.866,0.366,-0.9063,-0.2113;A|4|0,1,0;A|4|1.663,-0.99,0.583,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|-1.512,-0.99,-0.677,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|5.516,-0.99,2.446,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|7.089,-0.99,3.333,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|0,0,0;A|4|1.578,-0.99,0.764,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|-1.533,-0.99,-0.632,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|1.578,-1.17,0.764,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|5.457,-0.49,2.573,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|1.578,-0.79,0.764,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|-1.512,-0.94,-0.677,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|5.39,-0.99,2.718,0.9063,0.4226,0,0,0,1,0.4226,-0.9063,0;A|4|-1.512,-1.04,-0.677,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|4|1.823,-0.99,0.878,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|6|0,1,0;A|6|0,-1,0;A|7|0,-1,0;A|8|0,0.6,0;A|8|0,1.06,0;A|8|0,0.6,0;A|8|0,0,-0.6;A|8|0,0,0;E|9|107|||;E|9|108|||;E|9|109|||;E|9|110|||;E|9|111|||;E|9|112|||;E|9|113|||;E|9|114|||;E|9|115|||;E|9|116|||;E|9|117|||;E|9|118|||;E|9|119|||;E|9|120|||;E|9|121|||;E|13|122|||;E|15|123|||;E|19|124|||;E|24|125|||;E|5|126|||;E|26|125|||;E|30|125|||;E|33|127|||;E|33|128|||;E|33|129|||;E|33|130|||;E|33|131|||;E|35|132|||;E|35|133|||;E|35|134|||;E|37|135|||;L|37|1,8|1,0.98039,0.39608;E|37|136|||;E|37|137|||;E|37|138|||;E|37|139|||;E|37|140|||;E|40|125|||;L|45|1,8|1,0.98039,0.39608;E|50|141|||;B|23|43|42;B|23|43|43;B|38|23|44;B|38|23|45;B|24|40|46;B|24|40|47;B|44|25|44;B|44|25|45;B|26|35|48;B|26|35|49;B|29|24|50;B|29|24|51;B|30|26|46;B|30|26|47;B|32|34|43;B|32|34|42;B|28|32|44;B|28|32|45;B|33|37|52;B|33|37|53;B|33|37|54;B|33|37|55;B|34|35|56;B|34|35|57;B|35|37|58;B|35|37|59;B|35|37|60;B|35|37|61;B|39|30|50;B|39|30|51;B|40|35|48;B|40|35|49;B|42|41|45;B|42|41|44;B|43|35|56;B|43|35|57"},
{"Rig 7","r",0,"R|HRP|2,2,1;P|7,1,7|0,-3.5,0;R|Torso|2,2,1;R|RLeg|1,2,1;R|LLeg|1,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|Head|2,1,1;A|0|2.05,-1.5,3.65,0,0,-1,0.342,0.9397,0,0.9397,-0.342,0;A|0|-1.65,-3.523,-1.906,0,0,-1,0.5,0.866,0,0.866,-0.5,0;A|0|0,0,0;A|0|-1.45,-2.023,3.144,0,0,-1,0.342,0.9397,0,0.9397,-0.342,0;A|0|1.85,-3,-1.4,0,0,-1,0.5,0.866,0,0.866,-0.5,0;A|1|0,0.65,0;A|2|1,1,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|0,0,0.5;A|2|0,-1,0;A|2|0,0,-0.5;A|2|0,1,0;A|2|0,-1,-0.5;A|3|0,-1,0;A|4|0,-1,0;A|5|0,-1,0;A|5|0,1,0;A|6|0,-1,0;A|6|0,1,0;A|7|0,0,0;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0.6,0;E|1|142|||;E|1|143|||;E|1|144|||;E|13|145|||;E|13|146|||;E|13|147|||;E|13|148|||;E|13|149|||;E|13|150|||;E|13|151|||;E|1|152|||;B|9|11|62;B|9|11|63;B|12|8|63;B|12|8|62"},
{"Rig 8","r",0,"R|HRP|2,2,1;P|5,1,5|0,-3,0;R|Torso|2,2,1;R|Head|2,1,1;R|RLeg|1,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|LLeg|1,2,1;A|0|0,0,0;A|1|0,0.1,0;A|2|0,-1,-0.5;A|2|0,1,0;A|2|1,1,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|0,0,-0.5;A|2|0,0,0.5;A|2|0,-1,0;A|3|0,0.6,0;A|3|0,0,0;A|3|0,0,-0.6;A|3|0,0.6,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,-1,0;A|6|0,1,0;A|7|0,-1,0;E|1|153|||;E|1|154|||;E|9|155|||;E|9|156|||;E|9|157|||;E|9|158|||;E|2|159|||;E|4|159|||;E|5|159|||;E|6|159|||;E|7|159|||"},
{"Rig 9","r",0,"R|HRP|2,2,1;P|8,1,8|0,-2.85,0;P|1.85,1.9,1|0.025,-1,0;P|7.5,7.15,7.5|0,0.575,0;R|Torso|2,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|RLeg|1,2,1;R|LLeg|1,2,1;R|Head|2,1,1;A|1|0,0,0;A|0|0,0,0;A|2|0,0,0,-0.4421,0,0.897,0,1,0,-0.897,0,-0.4421;A|4|-1,1,0;A|4|1,1,0;A|4|0,1,0;A|4|0,-1,-0.5;A|4|0,0,-0.5;A|4|0,-1,0;A|4|0,-1,0.5;A|4|0,0,0.5;A|5|0,1,0;A|5|0,-1,0;A|6|0,1,0;A|6|0,-1,0;A|7|0,-1,0;A|8|0,-1,0;A|9|0,0,-0.6;A|9|0,0,0;A|9|0,0.6,0;A|9|0,0.6,0;E|1|160|||;E|1|161|||;E|1|162|||;E|10|163|||;E|10|164|||;E|10|165|||;E|10|166|||;E|10|167|||;E|10|168|||;E|10|169|||;E|10|170|||;E|10|171|||;E|10|172|||;E|1|173|||;L|0|1.5,8|1,0.44706,0.4549;E|3|174|||;E|3|175|||;E|3|176|||;E|3|177|||;E|3|178|||;E|4|179|||;E|5|179|||;E|6|179|||;E|7|179|||;E|8|179|||"},
{"Rig 10","r",0,"R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;P|6,1,6|0,-3.5,0;A|0|0,-1,0;A|0|0,1,0;A|1|0,0.6,0;A|1|0,0,0;A|1|0,0,-0.6;A|1|0,0.6,0;A|2|0,-1,0;A|3|0,1,0;A|3|0,-1,-0.5;A|3|-1,1,0;A|3|1,1,0;A|3|0,0,0.5;A|3|0,-1,0.5;A|3|0,0,-0.5;A|3|0,-1,0;A|4|0,-1,0;A|5|0,-1,0;A|5|0,1,0;A|7|0,0.6,0;A|6|0,0,0;E|0|180|||;E|2|180|||;E|3|180|||;E|4|180|||;E|5|180|||;E|7|181|||;E|26|182|||;E|26|183|||;E|7|184|||"},
{"Rig 11","r",0,"R|HRP|2,2,1;P|9,1,9|0,-3.5,0;P|8,8.5,10|0,1.15,0;P|3,3,3|0,-1,0;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|Head|2,1,1;A|0|0,0,0;A|1|0,0.7,0;A|3|0,0,0,0.8637,0,-0.504,0,1,0,0.504,0,0.8637;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,-0.5;A|5|0,0,-0.5;A|5|0,-1,0;A|5|0,0,0.5;A|5|0,-1,0.5;A|5|-1,1,0;A|5|1,1,0;A|6|0,-1,0;A|7|0,1,0;A|7|0,-1,0;A|8|0,-1,0;A|8|0,1,0;A|9|0,0.6,0;A|9|0,0.6,0;A|9|0,0,-0.6;A|9|0,0,0;L|0|1,12|1,0.098039,0.45882;E|1|185|||;E|1|186|||;E|11|187|||;E|11|188|||;E|11|189|||;E|11|190|||;E|11|191|||;E|11|192|||;E|11|193|||;E|11|194|||;E|11|195|||;E|1|196|||;E|1|197|||;E|1|198|||;E|1|199|||;E|1|200|||;E|1|201|||;E|2|202|||;E|2|203|||;E|2|204|||;E|2|205|||;E|2|206|||;E|12|207|||;E|12|208|||;E|12|209|||;E|12|210|||;E|12|211|||;E|12|212|||;E|12|213|||;E|12|211|||;E|12|213|||;E|12|208|||;E|12|210|||;E|12|212|||;E|12|209|||;E|12|207|||"},
{"Rig 12","r",0,"R|RLeg|1,2,1;R|HRP|2,2,1;R|Head|2,1,1;R|Torso|2,2,1;P|8,8,8|-0.024,1.19,-0.13,0,0,1,0,1,0,-1,0,0;R|LLeg|1,2,1;R|LArm|1,2,1;R|RArm|1,2,1;A|0|0,-1,0;A|1|0,0,0;A|2|0,0,0;A|2|0,0.6,0;A|2|0,0.6,0;A|2|0,0,-0.6;A|3|0,0,0;A|3|-1,1,0;A|3|0,-1,-0.5;A|3|0,1,0;A|3|0,-2.52,0;A|3|1,1,0;A|3|0,-1,0;A|3|0,0,-0.5;A|3|0,-1,0.5;A|3|0,0,0.5;A|5|0,-1,0;A|6|0,1,0;A|6|0,-1,0;A|7|0,1,0;A|7|0,-1,0;E|14|214|||;E|14|215|||;E|3|216|||;E|18|217|||;E|18|218|||;E|4|219|||;E|3|220|||"},
{"Rig 13","r",0,"R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;A|0|0,0,0.5;A|0|1,1,0;A|0|0,-1,0.5;A|0|-1,1,0;A|0|0,1,0;A|0|0,-1,0;A|0|0,0,-0.5;A|0|0,-1,-0.5;A|1|0,-1,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,0,0;A|3|0,0,0;A|4|0,-1,0;A|4|0,1,0;A|5|0,0,-0.6;A|5|0,0,0;A|5|0,0.6,0;A|5|0,0.6,0;A|6|0,-1,0;E|0|221|||;E|1|221|||;E|2|221|||;E|18|222|||;E|18|223|||;E|18|224|||;E|18|225|||;E|18|226|||;E|18|227|||;E|18|228|||;E|18|229|||;E|18|230|||;E|4|221|||;E|5|221|||;E|6|221|||"},
{"Rig 14","r",0,"R|HRP|2,2,1;P|10,10.75,10.05|-0.1,0.45,0;P|9.55,1,9.5|-0.1,-2.85,0;P|1,1,1|0,6.847,0;P|1,1,1|0,8.25,0,0.9978,0,0.066,0,1,0,-0.066,0,0.9978;P|9.95,1,10.05|-5.8,9.6,-5.15,0.8191,-0.5714,0.05,0.4968,0.7503,0.4363,-0.2868,-0.3326,0.8984;R|Head|2,1,1;R|Torso|2,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|RLeg|1,2,1;R|LLeg|1,2,1;A|0|0,0,0;A|2|0,0.15,0;A|3|4.5,0.967,0,-1,0,0,0,1,0,0,0,-1;A|3|-4.5,0.967,0;A|4|0,0,0,-0.866,0.5,0,-0.5,-0.866,0,0,0,1;A|4|0,0,0,0.7661,0.6428,0,-0.6428,0.7661,0,0,0,1;A|4|0,0,0;A|6|0,0.6,0;A|6|0,0.6,0;A|6|0,0,0;A|6|0.1,0.25,-0.6,1,0,0,0,0,1,0,-1,0;A|6|0,0,-0.6;A|7|0,-1,-0.5;A|7|0,0,-0.5;A|7|0,1,0;A|7|1,1,0;A|7|-1,1,0;A|7|0,0,0.5;A|7|0,-1,0.5;A|7|0,-1,0;A|8|0,1,0;A|8|0,-1,0;A|9|0,-1,0;A|9|0,1,0;A|10|0,-1,0;A|11|0,-1,0;E|1|231|||;E|1|232|||;E|1|233|||;E|1|234|||;E|1|235|||;E|1|236|||;E|1|237|||;L|0|2,10|1,0.023529,0.90196;E|13|238|||;E|13|239|||;E|13|240|||;E|13|241|||;E|13|242|||;E|13|243|||;E|13|244|||;E|13|245|||;E|13|246|||;E|13|247|||;E|13|248|||;E|13|249|||;E|2|250|||;E|2|251|||;E|2|252|||;E|2|253|||;E|14|254|||;E|14|255|||;E|14|256|||;E|14|257|||;E|14|258|||;E|14|259|||;E|15|258|||;E|15|260|||;E|15|254|||;E|15|257|||;E|15|256|||;E|15|261|||;E|18|262|||;E|18|263|||;E|18|264|||;E|18|265|||;E|18|266|||;E|18|267|||;E|18|268|||;L|4|2,8|1,0.011765,0.94902;E|5|269|||;E|5|270|||;E|5|271|||;E|22|272|||;E|7|273|||;E|7|274|||;E|8|275|||;E|8|276|||;E|9|276|||;E|9|275|||;E|10|276|||;E|10|275|||;E|11|275|||;E|11|276|||;B|16|12|64;B|17|12|65;B|16|12|65;B|17|12|66"},
{"Rig 15","r",0,"R|HRP|2,2,1;P|6.3,1,6.3|0,-2.75,0;P|7.5,7,7.5|0,0.8,0;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;A|0|0,0,0;A|1|0,0,0;A|3|0,0,-0.5;A|3|0,-1,0.5;A|3|0,-1,-0.5;A|3|0,0,0.5;A|3|0,-1,0;A|3|-1,1,0;A|3|0,1,0;A|3|1,1,0;A|4|0,-1,0;A|5|0,-1,0;A|5|0,1,0;A|6|0,-1,0;A|6|0,1,0;A|7|0,0.6,0;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0,0;A|8|0,-1,0;E|1|277|||;E|10|278|||;E|10|279|||;E|10|280|||;E|10|281|||;E|10|282|||;E|10|283|||;E|10|284|||;E|10|285|||;E|10|286|||;E|10|287|||;E|1|288|||;E|1|289|||;E|1|290|||;E|2|291|||;E|2|292|||;E|2|293|||;E|2|294|||;E|2|295|||"},
{"Rig 16","r",0,"R|HRP|2,2,1;P|6,1,6|0,-3.45,0;R|Torso|2,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|LArm|1,2,1;R|RArm|1,2,1;A|0|0,0,0;A|1|0,0.55,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|1,1,0;A|2|0,-1,-0.5;A|2|0,1,0;A|2|0,0,0.5;A|2|0,0,-0.5;A|2|0,-1,0;A|3|0,-1,0;A|4|0,-1,0;A|5|0,0,-0.6;A|5|0,0,0;A|5|0,0.6,0;A|5|0,0.6,0;A|6|0,1,0;A|6|0,-1,0;A|7|0,1,0;A|7|0,-1,0;E|1|296|||;E|1|297|||;E|1|298|||;E|9|299|||;E|9|300|||;E|9|301|||;E|9|302|||;E|9|303|||;E|9|304|||;E|2|305|||;E|3|306|||;E|4|306|||;E|5|307|||;E|6|306|||;E|7|306|||"},
{"Rig 17","r",0,"R|LLeg|1,2,1;R|Head|2,1,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;R|RArm|1,2,1;A|0|0,-1,0;A|1|0,0,0;A|1|0,0,-0.6;A|1|0,0.6,0;A|1|0,0.6,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|0,0,0.5;A|2|0,-1,0;A|2|0,0,-0.5;A|2|0,1,0;A|2|0,-1,-0.5;A|2|1,1,0;A|3|0,-1,0;A|4|0,1,0;A|4|0,-1,0;A|5|0,0,0;A|5|0,0,0;A|5|0,-3,0;A|5|0,0,0;A|5|-0.05,7.5,0;A|5|0,0,0;A|5|0,0,0;A|6|0,-1,0;A|6|0,1,0;E|25|308|||;E|27|309|||;E|5|310|||;E|29|311|||;B|24|27|67;B|23|27|68"},
{"Rig 18","r",0,"R|HRP|2,2,1;P|7,1,7|0,-3,0;R|Torso|2,2,1;R|LArm|1,2,1;R|RLeg|1,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;A|0|0,0,0;A|1|0,0.1,0;A|2|1,1,0;A|2|0,-1,-0.5;A|2|0,-1,0;A|2|0,0,0.5;A|2|0,0,-0.5;A|2|0,-1,0.5;A|2|-1,1,0;A|2|0,1,0;A|3|0,-1,0;A|3|0,1,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,0,0;A|6|0,0,-0.6;A|6|0,0.6,0;A|6|0,0.6,0;A|7|0,-1,0;E|1|312|||;E|1|313|||;E|1|314|||;E|9|315|||;E|9|316|||;E|9|317|||;E|9|318|||;E|9|319|||;E|9|320|||;E|9|321|||;E|9|322|||;E|9|323|||;E|1|324|||;E|1|325|||;E|1|326|||;E|2|327|||;E|2|328|||"},
{"Rig 19","r",0,"R|HRP|2,2,1;P|6,1,6|0,-3.5,0;R|Torso|2,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|Head|2,1,1;R|RArm|1,2,1;A|0|0,0,0;A|1|0,0.5,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|1,1,0;A|2|0,1,0;A|2|0,-1,-0.5;A|2|0,-1,0;A|2|0,0,-0.5;A|2|0,0,0.5;A|3|0,-1,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,0,-0.6;A|6|0,0,0;A|6|0,0.6,0;A|6|0,0.6,0;A|7|0,1,0;A|7|0,-1,0;E|1|329|||;E|1|330|||;E|1|331|||;E|1|332|||;E|1|333|||;E|1|334|||;E|9|335|||;E|9|336|||;E|9|337|||;E|9|338|||;E|9|339|||;E|9|340|||;E|9|341|||;E|2|342|||;E|2|343|||;E|2|344|||;E|3|342|||;E|4|342|||"},
{"Rig 20","r",0,"R|RLeg|1,2,1;R|LLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;R|Head|2,1,1;R|Torso|2,2,1;R|RArm|1,2,1;A|0|0,-1,0;A|1|0,-1,0;A|2|0,-1,0;A|2|0,1,0;A|3|0,0,0;A|3|0,-2.95,0;A|4|0,0,0;A|4|0,0,-0.6;A|4|0,0.6,0;A|4|0,0.6,0;A|5|1,1,0;A|5|-1,1,0;A|5|0,0,0.5;A|5|0,-1,0.5;A|5|0,-1,0;A|5|0,0,-0.5;A|5|0,-1,-0.5;A|5|0,1,0;A|6|0,1,0;A|6|0,-1,0;E|11|345|||;E|11|346|||;E|12|347|||;E|5|348|||"},
{"Rig 21","r",0,"R|HRP|2,2,1;P|5,1,5|0,-3.5,0;R|LArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|RArm|1,2,1;R|Torso|2,2,1;A|1|0,0.6,0;A|0|0,0,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,-1,0;A|4|0,-1,0;A|5|0,0.6,0;A|5|0,0.6,0;A|5|0,0,-0.6;A|5|0,0,0;A|6|0,1,0;A|6|0,-1,0;A|7|0,0,-0.5;A|7|0,-1,-0.5;A|7|0,0,0.5;A|7|0,-1,0;A|7|-1,1,0;A|7|0,-1,0.5;A|7|0,1,0;A|7|1,1,0;E|1|349|||;E|8|350|||;E|8|351|||;E|8|352|||;E|7|353|||;E|7|354|||"},
{"Rig 22","r",0,"R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;P|7,1,7|0,-3,0;P|9,8,9|0,1.5,0;P|9,1,9|0,7.3,0;A|0|0,1,0;A|0|0,-1,0;A|1|0,0.6,0;A|1|0,0,0;A|1|0,0,-0.6;A|1|0,0.6,0;A|2|0,-1,0;A|3|0,0,-0.5;A|3|0,-1,0;A|3|0,0,0.5;A|3|0,-1,0.5;A|3|-1,1,0;A|3|1,1,0;A|3|0,1,0;A|3|0,-1,-0.5;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|7|0,0.2,0;A|6|-5.25,0,0;A|6|5.75,0,0;A|6|0,0,0;E|0|355|||;E|0|356|||;E|2|356|||;E|2|355|||;E|3|357|||;E|3|358|||;E|4|356|||;E|4|355|||;E|5|355|||;E|5|356|||;E|7|359|||;E|28|360|||;E|28|361|||;E|28|362|||;E|28|363|||;E|28|364|||;E|7|365|||;E|7|366|||;E|7|367|||;E|7|368|||;E|29|369|||;E|29|370|||;E|29|371|||;E|29|372|||;E|8|373|||;E|8|374|||;E|8|375|||;E|8|376|||;E|30|371|||;E|30|372|||;E|30|369|||;E|30|370|||;E|9|377|||;E|9|378|||;L|6|2,10|0,0.38039,0.023529"},
{"Rig 23","r",0,"R|RArm|1,2,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|LArm|1,2,1;R|HRP|2,2,1;P|7,7,6.98|0,0,0;P|7,1,7|0,-3.4,0;A|0|0,-1,0;A|0|0,1,0;A|1|0,-1,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|0,1,0;A|2|1,1,0;A|2|0,0,-0.5;A|2|0,-1,-0.5;A|2|0,0,0.5;A|2|0,-1,0;A|3|0,-1,0;A|4|0,0.6,0;A|4|0,0,0;A|4|0.12,0.27,-0.55;A|4|0,0.6,0;A|4|-0.11,0.27,-0.5;A|4|0,0,-0.6;A|5|0,-1,0;A|5|0,1,0;A|8|0,0.5,0;A|6|0,0,0;E|0|379|||;E|1|379|||;E|2|379|||;E|3|379|||;E|23|380|||;E|25|380|||;E|5|379|||;E|7|381|||;E|7|382|||;E|7|383|||;E|7|384|||;E|8|385|||;E|29|386|||;E|29|387|||;E|29|388|||;E|29|389|||;E|29|390|||;E|8|391|||;L|6|1,10|0.96078,1,0.52549;E|30|392|||"},
{"Rig 24","r",0,"R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;A|0|0,1,0;A|0|0,-1,0;A|1|0,0.6,0;A|1|0,0.6,0;A|1|0,0,-0.6;A|1|0,0,0;A|2|0,-1,0;A|3|0,0,-0.5;A|3|0,-1,0;A|3|0,0,0.5;A|3|0,-1,0.5;A|3|-1,1,0;A|3|1,1,0;A|3|0,1,0;A|3|0,-1,-0.5;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,2.4,0;A|6|0,-3,0;A|6|0,-2.85,0;A|6|0,0,0;E|0|393|||;E|2|393|||;E|3|393|||;E|4|393|||;E|5|393|||;L|6|1.5,8|1,0.97255,0.56078;E|25|394|||;E|25|395|||;E|27|396|||;B|25|26|69"},
{"Rig 25","r",0,"R|Head|2,1,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;R|RArm|1,2,1;A|0|0,0.6,0;A|0|0,0,0;A|0|0,0,-0.6;A|0|0,0.25,-0.6,1,0,0,0,0,1,0,-1,0;A|0|0,0.6,0;A|1|0,-1,0;A|2|0,0,-0.5;A|2|0,-1,0.5;A|2|0,-1,-0.5;A|2|0,0,0.5;A|2|0,-1,0;A|2|-1,1,0;A|2|0,1,0;A|2|1,1,0;A|3|0,-1,0;A|4|0,-1,0;A|4|0,1,0;A|5|0,0,0;A|5|0,0,-0.5,1,0,0,0,0,1,0,-1,0;A|5|0,0,0;A|5|0,-2.9,0;A|6|0,-1,0;A|6|0,1,0;E|10|397|||;E|24|398|||;E|25|399|||;L|5|0.7,8|1,1,1;E|27|400|||"},
{"Rig 26","r",0,"R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;P|1,8.15,6.05|0,-2.75,0,0,1,0,-1,0,0,0,0,1;A|0|0,-1,0;A|0|0,1,0;A|1|0,0,-0.6;A|1|0,0.6,0;A|1|0,0.6,0;A|1|0,0,0;A|2|0,-1,0;A|3|-1,1,0;A|3|0,-1,0.5;A|3|0,0,0.5;A|3|0,-1,0;A|3|0,0,-0.5;A|3|0,-1,-0.5;A|3|0,1,0;A|3|1,1,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|7|0,0,0,0,1,0,-1,0,0,0,0,1;A|6|0,0,0;E|0|401|||;E|2|401|||;E|3|401|||;E|4|401|||;E|5|401|||;L|6|2,8|1,0.66667,0;E|7|402|||;E|7|403|||;E|26|404|||;E|26|405|||"},
{"Rig 27","r",0,"R|Torso|2,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|HRP|2,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;A|0|0,-1,0.5;A|0|0,0,0.5;A|0|-1,1,0;A|0|0,1,0;A|0|0,-1,-0.5;A|0|1,1,0;A|0|0,-1,0;A|0|0,0,-0.5;A|1|0,-1,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,0,-0.55,1,0,0,0,0,1,0,-1,0;A|3|0,-3,0;A|3|0,0,0;A|4|0,-1,0;A|4|0,1,0;A|5|0,0,-0.6;A|5|0,0,0;A|5|0,0.6,0;A|5|0,0.6,0;A|6|0,-1,0;E|18|406|||;E|19|407|||;E|19|408|||;E|19|409|||"},
{"Rig 28","r",0,"R|HRP|2,2,1;P|22.05,14,22.25|0,4.025,0;P|22.95,1,23|0,-4,0;R|RLeg|1,2,1;R|Torso|2,2,1;R|LLeg|1,2,1;R|LArm|1,2,1;R|Head|2,1,1;R|RArm|1,2,1;A|0|0,-2.975,0;A|0|0,0,0;A|0|0,8.8,0;A|2|0,1.35,0;A|3|0,-1,0;A|4|1,1,0;A|4|0,-1,0;A|4|0,-1,0.5;A|4|0,0,0.5;A|4|0,1,0;A|4|-1,1,0;A|4|0,-1,-0.5;A|4|0,0,0;A|4|0,0,-0.5;A|5|0,-1,0;A|6|0,1,0;A|6|0,-1.05,0;A|6|0,-1,0;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0,0;A|7|0,0.6,0;A|7|-0.1,0.24,-0.6,1,0,0,0,0,1,0,-1,0;A|8|0,-1,0;A|8|0,1,0;E|9|410|||;E|9|411|||;L|0|2,20|1,0,0.015686;E|1|412|||;E|1|413|||;E|1|414|||;E|1|415|||;E|1|416|||;E|2|417|||;E|2|418|||;E|2|419|||;E|12|420|||;E|12|421|||;E|12|422|||;E|12|423|||;E|12|424|||;E|12|425|||;E|12|426|||;E|12|427|||;E|12|428|||;E|12|429|||;E|12|430|||;E|12|431|||;E|12|432|||;E|12|433|||;E|12|434|||;E|12|435|||;E|12|436|||;E|2|437|||;E|2|438|||;E|2|439|||;E|2|440|||;E|2|441|||;E|2|442|||;E|2|443|||;E|3|444|||;E|3|445|||;E|4|446|||;E|4|447|||;E|4|448|||;E|4|449|||;E|21|450|||;E|21|451|||;E|5|444|||;E|5|445|||;E|6|444|||;E|6|445|||;E|31|452|||;E|8|445|||;E|8|444|||;B|9|11|70;B|9|11|71"},
{"Rig 29","r",0,"R|HRP|2,2,1;P|7,1,7|0,-3.5,0;R|Torso|2,2,1;R|RArm|1,2,1;R|LArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;A|0|0,3.8,0;A|0|0,0,0;A|1|0,0.6,0;A|2|0,0,0.5;A|2|0,-1,0.5;A|2|0,-1,-0.5;A|2|0,0,-0.5;A|2|0,-1,0;A|2|1,1,0;A|2|0,1,0;A|2|-1,1,0;A|3|0,-1,0;A|3|0,1,0;A|4|0,-1,0;A|4|0,1,0;A|5|0,-1,0;A|6|0,-1,0;A|7|0,0.6,0;A|7|0,0,-0.6;A|7|0,0.6,0;A|7|0,0,0;E|1|453|||;E|10|454|||;E|10|455|||;E|10|456|||;E|10|457|||;E|10|458|||;E|10|459|||;E|1|460|||;E|1|461|||;B|10|8|72;B|10|8|73;B|10|8|74"},
{"Rig 30","r",0,"R|LArm|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|Torso|2,2,1;R|RArm|1,2,1;R|LLeg|1,2,1;R|HRP|2,2,1;A|0|0,1,0;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0,0;A|2|0,0,-0.6;A|2|0,0.6,0;A|2|0,0.6,0;A|3|-1,1,0;A|3|0,-1,0.5;A|3|0,0,0.5;A|3|0,-1,0;A|3|0,0,-0.5;A|3|0,1,0;A|3|0,-1,-0.5;A|3|1,1,0;A|4|0,-1,0;A|4|0,1,0;A|5|0,-1,0;A|6|2.561,-4.82,-2.691,0,0.7071,0.7072,1,0,0,0,0.7072,-0.7071;A|6|0.11,3.23,-0.043,0.9998,0.0175,0,0,0,-1,-0.0175,0.9998,0;A|6|0.031,3.23,0.166,-0.6947,-0.7193,0,0,0,-1,0.7193,-0.6947,0;A|6|-2.451,-4.82,2.648,0,-0.7071,-0.7072,1,0,0,0,-0.7072,0.7071;A|6|0,3.23,0,-0.9998,-0.0175,0,0,0,-1,0.0175,-0.9998,0;A|6|3.62,-4.82,-0.043,0,0,1,1,0,0,0,1,0;A|6|-3.51,-4.82,0,0,0,-1,1,0,0,0,-1,0;A|6|-0.01,3.231,-0.008,-0.7194,0.6946,0,0,0,-1,-0.6946,-0.7194,0;A|6|0.132,3.231,-0.154,-0.0175,0.9998,0,0,0,-1,-0.9998,-0.0175,0;A|6|0,-2.33,0;A|6|-2.492,-4.82,-2.49,0,0.7071,-0.7072,1,0,0,0,-0.7072,-0.7071;A|6|0.019,3.231,-0.046,-0.9998,-0.0175,0,0,0,-1,0.0175,-0.9998,0;A|6|0,3.23,0;A|6|-0.022,3.231,0.111,0.0175,-0.9998,0,0,0,-1,0.9998,0.0175,0;A|6|-0.022,-4.82,3.621,0,-1,0,1,0,0,0,0,1;A|6|0.079,3.23,-0.209,0.6947,0.7193,0,0,0,-1,-0.7193,0.6947,0;A|6|-3.491,-4.82,-0.046,0,0,-1,1,0,0,0,-1,0;A|6|2.601,-4.82,2.447,0,-0.7071,0.7072,1,0,0,0,0.7072,0.7071;A|6|0,0,0;A|6|0.09,3.231,0.003,0.9998,0.0175,0,0,0,-1,-0.0175,0.9998,0;A|6|3.601,-4.82,0.003,0,0,1,1,0,0,0,1,0;A|6|0.119,3.231,-0.035,0.7194,-0.6946,0,0,0,-1,0.6946,0.7194,0;A|6|0.132,-4.819,-3.664,0,1,0,1,0,0,0,0,-1;E|34|462|||;E|37|463|||;E|37|464|||;B|26|30|75;B|26|30|76;B|27|28|76;B|27|28|75;B|29|31|75;B|29|31|76;B|32|35|76;B|32|35|75;B|33|47|76;B|33|47|75;B|36|41|75;B|36|41|76;B|38|39|75;B|38|39|76;B|40|25|75;B|40|25|76;B|44|45|75;B|44|45|76;B|46|42|75;B|46|42|76"},
{"Rig 31","r",0,"R|LLeg|1,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|RArm|1,2,1;R|Head|2,1,1;R|Torso|2,2,1;R|HRP|2,2,1;P|11,8.3,11|0,1.15,0;P|9,1,9|0,-2.9,0;A|0|0,-1,0;A|1|0,-1,0;A|2|0,-1,0;A|2|0,-1.9,0;A|2|0,1,0;A|3|0,1,0;A|3|0,-1,0;A|4|0,0,-0.6;A|4|0,0,0;A|4|0,0.6,0;A|4|0,0.6,0;A|5|0,1,0;A|5|0,0,-0.5;A|5|0,-1,0.5;A|5|0,-1,-0.5;A|5|0,-1,0;A|5|-1,1,0;A|5|0,0,0.5;A|5|1,1,0;A|6|0,5.2,0;A|6|0,-3,0;A|6|0,0,0;A|8|0,0.1,0;E|12|465|||;E|12|466|||;E|12|467|||;E|12|468|||;E|12|469|||;E|5|470|||;L|6|0.5,10|0.58431,0.67451,1;E|7|471|||;E|7|472|||;E|7|473|||;E|7|474|||;E|7|475|||;E|7|476|||;E|7|477|||;E|7|478|||;E|7|479|||;E|7|480|||;E|7|481|||;E|8|482|||;E|8|483|||;E|8|484|||;E|8|485|||;E|31|486|||;E|31|487|||;E|31|488|||;E|31|489|||;E|31|490|||;E|31|491|||;E|31|492|||;E|8|493|||;E|8|494|||;E|8|495|||;B|29|28|77;B|29|28|78"},
{"Rig 32","r",0,"R|HRP|2,2,1;P|8,0.17,8|0,-3.005,0;R|Torso|2,2,1;R|Head|2,1,1;R|RArm|1,2,1;R|LArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;A|0|0,0,0;A|1|0,0,0;A|0|-5.01,0,0;A|2|1,1,0;A|2|0,-1,-0.5;A|2|0,1,0;A|2|0,0,0.5;A|2|0,-1,0;A|2|0,0,-0.5;A|2|-1,1,0;A|2|0,-1,0.5;A|3|0,0,0;A|3|0,0.6,0;A|3|0,0.6,0;A|3|0,0,-0.6;A|4|0,1,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,-1,0;A|7|0,-1,0;E|10|496|||;E|10|497|||"},
{"Rig 33","r",0,"R|LArm|1,2,1;R|HRP|2,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|RArm|1,2,1;A|0|0,1,0;A|0|0,-1,0;A|1|0,0,0;A|1|0,0,0;A|2|0,-1,-0.5;A|2|0,1,0;A|2|1,1,0;A|2|-1,1,0;A|2|0,-1,0.5;A|2|0,0,0.5;A|2|0,-1,0;A|2|0,0,-0.5;A|3|0,-1,0;A|4|0,0.6,0;A|4|0,0,0;A|4|0,0,-0.6;A|4|0,0.6,0;A|5|0,-1,0;A|6|0,1,0;A|6|0,-1,0;E|1|498|||;E|9|499|||"},
{"Rig 34","r",0,"R|HRP|2,2,1;P|9,1,9|0,-3.2,0;R|Torso|2,2,1;R|RArm|1,2,1;P|1,1,1|1.5,-1.03,0;P|0.3,0.3,4.7|1.55,-1,-0.25;P|0.3,0.3,0.3|1.5,-1.06,1.22;P|0.3,0.3,0.3|1.5,-1.06,-1.22;R|Head|2,1,1;R|RLeg|1,2,1;R|LLeg|1,2,1;R|LArm|1,2,1;A|0|-1.9,-0.5,-2.6;A|0|4.5,3.679,1.9,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;A|1|0,0.5,0;A|1|0,2.8,0;A|2|0,-1,0;A|2|0,1,0;A|2|0,0,0.5;A|2|0,0,0;A|2|0,-1,-0.5;A|2|0,0,-0.5;A|2|-4.044,-0.233,1.148,0.9063,0,-0.4226,0,1,0,0.4226,0,0.9063;A|2|1,1,0;A|2|0,-1,0.5;A|2|-1,1,0;A|3|-0.1,0.89,0.65,0,1,0,1,0,0,0,0,-1;A|3|0,0.89,-0.65,0,-1,0,1,0,0,0,0,1;A|3|-0.525,-1.01,0.025,-1,0,0,0,0,1,0,1,0;A|3|0.525,-1.01,-0.025,1,0,0,0,0,1,0,-1,0;A|3|0,-1,0;A|3|0,-1,-0.5,0,1,0,0,0,1,1,0,0;A|3|0,-1.01,-0.5,0,-1,0,0,0,1,-1,0,0;A|3|0,1,0;A|3|-0.675,0.89,0.025,0,0,1,1,0,0,0,1,0;A|3|-0.1,-1.01,0.5,0,1,0,0,0,1,1,0,0;A|3|-0.1,-1,0.5,0,1,0,0,0,1,1,0,0;A|3|0.675,0.89,-0.025,0,0,-1,1,0,0,0,-1,0;A|4|0.475,0.06,-3.665,-1,0,0,0,0,-1,0,-1,0;A|4|0.055,0.02,-3.915,-1,0,0,0,0,-1,0,-1,0;A|4|0.475,-0.02,-3.665,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|-0.375,-0.05,-3.495,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,0.18,2.085,-1,0,0,0,0,-1,0,-1,0;A|4|0.425,0.06,-2.495,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|0.155,-0.02,-2.825,-1,0,0,0,0,-1,0,-1,0;A|4|-0.055,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|4|-0.375,-0.05,-2.585,-1,0,0,0,0,-1,0,-1,0;A|4|-0.375,0.09,-2.585,-1,0,0,0,0,-1,0,-1,0;A|4|0.155,0.06,-2.825,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|-0.375,0.09,-3.495,-1,0,0,0,0,-1,0,-1,0;A|4|0.265,0.06,-3.385,-1,0,0,0,0,-1,0,-1,0;A|4|0.185,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|4|0.265,-0.02,-3.385,-1,0,0,0,0,-1,0,-1,0;A|4|-0.055,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|0.425,-0.02,-2.495,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,0.08,2.385,0,0,1,-1,0,0,0,-1,0;A|4|0.125,0.06,-3.225,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|0,0,0;A|4|0.185,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|4|0.125,-0.02,-3.225,-1,0,0,0,0,-1,0,-1,0;A|4|0.065,-0.12,2.085,-1,0,0,0,0,-1,0,-1,0;A|6|0,0,0,1,0,0,0,-0.0871,0.9962,0,-0.9962,-0.0871;A|7|0,0,0,1,0,0,0,-0.0871,0.9962,0,-0.9962,-0.0871;A|8|0,0,-0.6;A|8|0,0,0;A|8|0,0.6,0;A|8|-0.11,0.27,-0.55;A|8|0,0.6,0;A|8|0,3.71,0;A|9|0.675,0.89,-0.025,0,0,-1,1,0,0,0,-1,0;A|9|-0.675,0.89,0.025,0,0,1,1,0,0,0,1,0;A|9|0,0.89,-0.65,0,-1,0,1,0,0,0,0,1;A|9|0.525,-1.01,-0.025,1,0,0,0,0,1,0,-1,0;A|9|-0.525,-1.01,0.025,-1,0,0,0,0,1,0,1,0;A|9|-0.1,0.89,0.65,0,1,0,1,0,0,0,0,-1;A|9|0,-1,0;A|9|-0.1,-1.01,0.5,0,1,0,0,0,1,1,0,0;A|9|0,-1.01,-0.5,0,-1,0,0,0,1,-1,0,0;A|10|0.525,-1.01,-0.025,1,0,0,0,0,1,0,-1,0;A|10|0,0.89,-0.65,0,-1,0,1,0,0,0,0,1;A|10|-0.675,0.89,0.025,0,0,1,1,0,0,0,1,0;A|10|0.675,0.89,-0.025,0,0,-1,1,0,0,0,-1,0;A|10|-0.525,-1.01,0.025,-1,0,0,0,0,1,0,1,0;A|10|-0.1,-1.01,0.5,0,1,0,0,0,1,1,0,0;A|10|0,-1,0;A|10|-0.1,0.89,0.65,0,1,0,1,0,0,0,0,-1;A|10|0,-1.01,-0.5,0,-1,0,0,0,1,-1,0,0;A|11|-0.675,0.89,0.025,0,0,1,1,0,0,0,1,0;A|11|0,-1,-0.5,0,1,0,0,0,1,1,0,0;A|11|0,-1,0;A|11|-0.525,-1.01,0.025,-1,0,0,0,0,1,0,1,0;A|11|0.525,-1.01,-0.025,1,0,0,0,0,1,0,-1,0;A|11|0,1,0;A|11|-0.1,-1,0.5,0,1,0,0,0,1,1,0,0;A|11|0.675,0.89,-0.025,0,0,-1,1,0,0,0,-1,0;A|11|0,0.89,-0.65,0,-1,0,1,0,0,0,0,1;A|11|-0.1,-1,0.5,0,1,0,0,0,1,1,0,0;A|11|-0.1,0.89,0.65,0,1,0,1,0,0,0,0,-1;A|11|0,-1,-0.5,0,-1,0,0,0,1,-1,0,0;E|13|500|||;E|13|501|||;E|13|502|||;E|13|503|||;E|13|504|||;E|13|505|||;E|13|506|||;E|13|507|||;E|13|508|||;E|13|509|||;E|13|510|||;E|1|511|||;E|1|512|||;E|1|513|||;E|1|514|||;E|1|515|||;E|1|516|||;E|1|517|||;E|15|518|||;E|15|519|||;E|15|520|||;E|15|521|||;E|15|522|||;E|15|523|||;E|15|524|||;E|15|525|||;E|15|526|||;E|15|527|||;E|15|528|||;E|15|529|||;E|15|530|||;E|15|531|||;E|15|532|||;E|15|533|||;E|15|534|||;E|15|535|||;E|15|536|||;E|15|537|||;E|1|538|||;E|1|539|||;E|16|540|||;E|1|541|||;E|1|542|||;E|1|543|||;L|0|1,8|0.97647,0.34118,1;E|20|544|||;E|23|545|||;E|23|546|||;E|23|547|||;E|39|548|||;E|40|549|||;E|41|548|||;E|43|550|||;E|45|548|||;E|47|551|||;E|49|552|||;E|50|553|||;E|51|551|||;E|53|554|||;E|54|551|||;E|56|551|||;E|58|548|||;E|60|551|||;E|62|555|||;E|64|551|||;E|66|556|||;E|67|556|||;E|71|557|||;E|71|558|||;B|13|12|79;B|13|12|80;B|13|12|81;B|13|12|82;B|29|35|83;B|29|35|84;B|29|35|85;B|29|35|86;B|30|38|83;B|30|38|87;B|30|38|86;B|30|38|85;B|32|37|88;B|32|37|89;B|32|37|90;B|32|37|91;B|33|28|83;B|33|28|84;B|33|28|92;B|33|28|86;B|36|27|83;B|36|27|87;B|36|27|85;B|36|27|86;B|39|41|93;B|39|45|94;B|41|58|94;B|42|44|95;B|43|49|96;B|43|49|97;B|44|65|98;B|44|65|99;B|45|58|93;B|46|40|100;B|46|52|101;B|46|52|102;B|58|47|103;B|48|57|104;B|50|49|93;B|45|51|105;B|52|40|100;B|53|50|96;B|53|43|93;B|53|50|97;B|54|56|93;B|54|39|106;B|55|63|104;B|56|41|106;B|57|40|107;B|59|40|108;B|60|54|109;B|63|40|107;B|64|56|109;B|65|61|110;B|77|74|87;B|77|74|83;B|77|74|86;B|77|74|85;B|78|75|84;B|78|75|83;B|78|75|86;B|78|75|85;B|81|79|87;B|81|79|83;B|81|79|86;B|81|79|85;B|82|76|84;B|82|76|83;B|82|76|86;B|82|76|92;B|83|86|87;B|83|86|83;B|83|86|85;B|83|86|86;B|87|85|83;B|87|85|84;B|87|85|85;B|87|85|86;B|88|90|83;B|88|90|87;B|88|90|85;B|88|90|86;B|91|84|83;B|91|84|84;B|91|84|92;B|91|84|86;B|93|101|111;B|93|101|112;B|93|101|113;B|93|101|114;B|93|101|87;B|93|101|85;B|93|101|86;B|93|101|83;B|96|99|87;B|96|99|85;B|96|99|86;B|96|99|83;B|98|102|87;B|98|102|85;B|98|102|86;B|98|102|83;B|101|102|87;B|101|102|85;B|101|102|86;B|101|102|83;B|103|100|87;B|103|100|92;B|103|100|86;B|103|100|83"},
{"FX 35","f",2,"P|8,6,10|0,1,0;E|0|559|||"},
{"FX 36A","f",0.095,"P|6,1,8|0.017,0.5,0.192,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;P|5.533,9.396,6.863|-0.017,4.68,-0.192,-0.7661,-0.0025,-0.6428,-0.0008,1,-0.0029,0.6428,-0.0018,-0.7661;A|0|0,-0.28,0;A|1|0.259,-1.672,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|560|||;E|0|561|||;E|0|562|||;E|0|563|||;E|2|564|||;E|2|565|||;E|2|566|||;E|3|567|||;E|3|568|||;E|3|569|||"},
{"FX 36B","f",0.024,"P|6,1,8|-0.005,0.5,-0.121,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,5.347,6.837|0.005,2.655,0.121,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;A|0|0,-0.2,0;A|1|0.185,-1.193,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|570|||;E|2|571|||;E|2|572|||;E|2|573|||;E|0|574|||;E|0|575|||;E|0|576|||;E|3|577|||;E|3|578|||;E|3|579|||"},
{"FX 36C","f",0.233,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.161,0;A|1|0.149,-0.96,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|580|||;E|0|581|||;E|2|582|||;E|2|583|||;E|2|584|||;E|0|585|||;E|0|586|||;E|3|587|||;E|3|588|||;E|3|589|||"},
{"FX 37","f",0,"P|4.203,0.53,4.502|0,0.72,-0.039,0,0,-1,0,1,0,1,0,0;P|7.553,1.051,7.463|0,0.525,0.039,0,0,-1,0,1,0,1,0,0;A|1|0,-0.459,0;E|0|590|||;E|0|591|||;E|0|592|||;E|0|593|||;E|0|594|||;E|2|595|||;E|2|596|||;E|2|597|||;E|2|598|||;E|2|599|||;E|2|600|||"},
{"FX 38","f",0,"P|0.94,0.94,0.94|0,0.47,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|601|||;E|1|602|||;E|1|603|||;E|1|604|||;E|1|605|||;E|1|606|||;E|1|607|||;E|1|608|||;E|1|609|||;E|1|610|||;E|1|611|||"},
{"FX 39A","f",0.319,"P|7.033,9.396,6.863|-0.017,4.68,-0.192,-0.7661,-0.0025,-0.6428,-0.0008,1,-0.0029,0.6428,-0.0018,-0.7661;P|6,1,8|0.017,0.5,0.192,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;A|0|0.161,-2.039,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|612|||;E|2|613|||;E|2|614|||;E|0|615|||;E|1|616|||;E|1|617|||;E|1|618|||;E|1|619|||;E|3|620|||;E|3|621|||;E|3|622|||;E|1|623|||"},
{"FX 39B","f",0.024,"P|6,1,8|-0.077,0.5,-0.095,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,4.347,6.837|0.077,2.155,0.095,0.0871,-0.0007,-0.9962,-0.0007,1,-0.0008,0.9962,0.0008,0.0871;A|0|0,0,0;A|1|0.114,-1.444,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|624|||;E|0|625|||;E|2|626|||;E|2|627|||;E|2|628|||;E|0|629|||;E|0|630|||;E|0|631|||;E|3|632|||;E|3|633|||;E|3|634|||;E|1|635|||"},
{"FX 39C","f",0.024,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.097,-1.231,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|636|||;E|0|637|||;E|0|638|||;E|0|639|||;E|2|640|||;E|2|641|||;E|2|642|||;E|0|643|||;E|3|644|||;E|3|645|||;E|3|646|||;E|1|647|||"},
{"FX 40A","f",2.887,"P|8.709,7.72,7.76|0,1,0;E|0|648|||;E|0|649|||"},
{"FX 40B","f",1.579,"P|8.872,5.105,7.594|0,1,0;E|0|649|||;E|0|648|||"},
{"FX 40C","f",0.62,"P|8.872,3.239,7.594|0,1,0;E|0|650|||;E|0|651|||"},
{"FX 41A","f",0.908,"P|6.533,7.896,8.363|0.083,3.931,0.044,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,6.74,5.62|0.034,2.462,-0.088;P|6,1,8|-0.118,0.5,0.044,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|1|652|||;E|1|653|||;E|2|654|||;E|2|655|||;E|2|656|||;E|2|657|||;E|2|658|||"},
{"FX 41B","f",0.928,"P|4.757,5.214,6.777|0.041,2.588,-0.073,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,4.94,5.62|-0.131,2.072,0.146;P|6,1,8|0.09,0.5,-0.073,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|1|659|||;E|1|660|||;E|2|661|||;E|2|662|||;E|2|663|||;E|2|664|||;E|2|665|||"},
{"FX 41C","f",0.908,"P|4.757,3.214,6.777|0.078,1.588,-0.12,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.77,2.59,4.85|0.045,1.264,0.242;P|6,1,8|-0.124,0.5,-0.122,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|1|666|||;E|1|667|||;E|2|668|||;E|2|669|||;E|2|670|||;E|2|671|||;E|2|672|||"},
{"FX 42","f",5.423,"P|2.53,12.845,7.375|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|-0.47,-1.43,0;E|0|673|||;E|1|674|||;E|1|675|||;E|0|676|||;E|0|677|||"},
{"FX 43","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|678|||;E|1|679|||;E|1|680|||;E|1|681|||;E|1|682|||"},
{"FX 44","f",0.238,"P|3.664,3.641,6.028|-2.738,8.781,-0.306,0,0,-1,0,1,0,1,0,0;P|9.742,4.798,7.907|2.898,2.161,-0.609,0,0,-1,0,1,0,1,0,0;P|4.577,3.166,7.343|-6.837,9.466,-0.306,0,0,-1,0,1,0,1,0,0;P|4.059,7.02,4.582|1.662,5.568,-0.306,0,0,-1,0,1,0,1,0,0;P|7.082,2.288,7.214|1.502,1.211,-0.306,0,0,-1,0,1,0,1,0,0;P|9.7,0.04,8.064|0.748,0.282,-0.379;P|2.535,3.541,4.917|-0.795,8.504,-0.306,0,0,-1,0,1,0,1,0,0;P|1.755,2.822,5.882|1.997,2.471,3.133,0,0,-1,0,1,0,1,0,0;P|8.104,1.905,9.698|0.765,0.952,-0.306,0,0,-1,0,1,0,1,0,0;P|9,8,9|0.798,4.012,-0.306,0,0,1,0,1,0,-1,0,0;A|1|3.62,0,-1.88,0.9397,0.3407,-0.0298,-0.2418,0.7236,0.6465,0.2418,-0.6003,0.7623;A|1|-2.69,0.035,-1.683,1,0,0,0,0.9848,0.1736,0,-0.1736,0.9848;A|6|0,1.24,0.87,1,0,0,0,0.9659,0.2588,0,-0.2588,0.9659;A|7|-0.03,0.035,2.707,0,0.342,0.9397,0,0.9397,-0.342,-1,0,0;E|0|683|||;E|0|684|||;E|0|685|||;E|10|686|||;E|11|687|||;E|2|683|||;E|2|684|||;E|2|685|||;E|3|685|||;E|3|688|||;E|3|684|||;E|5|689|||;E|12|690|||;E|13|691|||;E|8|692|||;E|8|693|||;E|8|685|||;E|9|694|||;E|9|695|||;E|9|696|||;E|9|697|||;E|9|698|||"},
{"FX 45","f",1.165,"P|9.808,7.15,10.278|-0.196,2.41,0.06,0,0,1,0,1,0,-1,0,0;P|8.38,0.02,8.92|0.315,0.01,-0.063;P|6.235,10.827,1.083|-0.553,7.371,-0.267,0,0,1,0,1,0,-1,0,0;P|3.665,11.53,0.445|0.478,7.466,0.489,0,0,1,0,1,0,-1,0,0;P|7.645,3.71,9.148|0.228,1.731,-0.073,0,0,1,0,1,0,-1,0,0;P|6.681,2.85,6.806|-0.467,1.364,-0.073,0,0,1,0,1,0,-1,0,0;P|9,8,9|0.195,3.895,-0.073,0,0,1,0,1,0,-1,0,0;A|0|3.323,-0.88,-3.071,0.7623,0.6003,0.2418,-0.6465,0.7236,0.2418,-0.0298,-0.3407,0.9397;A|0|-3.53,-1.03,-2.68,0.5736,-0.7913,-0.212,0.8192,0.554,0.1484,0,-0.2588,0.9659;A|0|3.25,-0.952,4.243,0.9659,0.2578,0.0225,-0.1983,0.7932,-0.5758,-0.1663,0.5517,0.8173;A|0|3.5,0,3.63,0.9063,0.421,-0.0369,-0.4226,0.9029,-0.079,0,0.0872,0.9962;A|0|-2.4,-1.23,-3.27,1,0,0,0,0.5,0.866,0,-0.866,0.5;A|0|-2.66,0,-3.27,0,-0.0871,-0.9962,0.5,0.8627,-0.0755,0.866,-0.4981,0.0435;A|0|2.912,-0.785,-3.435,0,0.1737,-0.9848,0.7071,0.6964,0.1228,0.7071,-0.6963,-0.1228;A|0|3.323,1.3,-3.701,0.9848,0.173,0.0151,-0.1574,0.8523,0.4988,0.0734,-0.4936,0.8666;A|0|1.92,0,4.62,0.9659,-0.2588,0,0.2241,0.8365,-0.5,0.1294,0.4829,0.866;A|2|-2.43,5.86,1.1,0,1,0,0,0,-1,-1,0,0;A|2|1.6,5.48,-0.3;A|3|0.49,-4.54,0,0,1,0,0,0,-1,-1,0,0;A|4|0,10.21,0;A|4|0,-1.86,0;E|7|699|||;E|8|700|||;E|9|700|||;E|10|701|||;E|11|700|||;E|12|702|||;E|13|703|||;E|14|702|||;E|15|704|||;E|1|705|||;E|16|706|||;E|17|707|||;E|4|708|||;E|5|709|||;E|6|710|||;E|6|697|||;E|6|711|||;E|6|712|||;B|16|18|115;B|20|19|116"},
{"FX 46","f",0.7,"P|3.86,4.76,7.4|5.016,1.68,-0.185;P|3.86,4.78,7.4|-5.024,1.69,-0.185;P|8.702,2.045,14.043|-0.004,1,0.084,0,0,-1,0,1,0,1,0,0;P|7.563,4.974,10.006|-0.004,5.367,0.084,0,0,-1,0,1,0,1,0,0;P|1.38,3.751,11.496|-0.004,3.878,0.084,0,0,-1,0,1,0,1,0,0;P|3.99,0.309,1|0.022,1.891,0.116;A|4|0,2.21,0,1,0,0,0,0,1,0,-1,0;A|4|0,-2.077,0,1,0,0,0,0,1,0,-1,0;E|0|713|||;E|0|714|||;E|0|715|||;E|0|710|||;E|1|714|||;E|1|713|||;E|1|710|||;E|1|715|||;E|2|716|||;E|2|717|||;E|2|718|||;E|3|714|||;E|3|713|||;E|3|715|||;E|5|719|||;E|5|720|||;E|5|721|||;E|5|722|||;B|6|7|117;B|6|7|118;B|6|7|119;B|6|7|120;B|6|7|121"},
{"FX 47","f",27.865,"P|57.731,57.731,57.731|0,1,0;E|0|723|||"},
{"FX 48A","f",0.023,"P|7.043,9.41,6.873|0.014,4.687,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6.009,1.001,8.012|-0.014,0.501,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.247,-1.723,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|724|||;E|2|725|||;E|2|726|||;E|1|727|||;E|1|728|||;E|3|729|||;E|3|730|||;E|3|731|||;E|1|732|||;E|1|733|||;E|1|734|||"},
{"FX 48B","f",0.024,"P|6,1,8|-0.077,0.5,-0.095,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,4.347,6.837|0.077,2.155,0.095,0.0871,-0.0007,-0.9962,-0.0007,1,-0.0008,0.9962,0.0008,0.0871;A|0|0,0,0;A|1|-0.371,-0.247,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|735|||;E|2|736|||;E|2|737|||;E|2|738|||;E|0|739|||;E|0|740|||;E|0|741|||;E|0|742|||;E|3|743|||;E|3|744|||;E|3|745|||"},
{"FX 48C","f",0.024,"P|7.406,1.727,6.277|0.15,1.081,-0.018,-0.6428,-0.001,-0.7661,-0.0007,1,-0.0008,0.7661,0,-0.6428;P|6,1,8|-0.15,0.5,0.018,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-0.035,0.622,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|746|||;E|2|747|||;E|2|748|||;E|1|749|||;E|1|750|||;E|1|751|||;E|3|752|||;E|3|753|||;E|3|754|||;E|1|755|||;E|1|756|||"},
{"FX 49","f",0.001,"P|1.41,1.41,1.41|0,0.705,0,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;A|0|0,0,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|0|0,0.197,0;E|1|757|||;E|1|758|||;E|1|759|||;E|1|760|||;E|1|761|||;E|1|762|||;E|1|763|||;E|1|764|||;E|1|765|||;E|1|766|||;E|1|767|||;E|1|768|||;E|1|769|||;E|1|770|||;E|1|771|||;E|1|772|||;E|1|773|||;E|1|774|||;E|2|775|||;E|2|776|||"},
{"FX 50","f",8.569,"P|6.245,6.587,6.245|-0.017,11.102,0.007,0,0,1,0,1,0,-1,0,0;P|10,1,13|-0.057,15.298,-0.007,0,0,1,0,1,0,-1,0,0;P|7.09,19.139,2.465|-5.445,1,0.007,0,0,1,0,1,0,-1,0,0;P|5.454,10.419,5.454|-0.017,2.804,0.007,0,0,1,0,1,0,-1,0,0;P|7.09,19.139,2.465|5.536,1,-0.014,0,0,-1,0,1,0,1,0,0;A|0|2.072,-14.129,1.716,0,0.6428,-0.7661,1,0,0,0,-0.7661,-0.6428;A|0|-0.431,-19.329,0.033,0,-0.7661,-0.6428,1,0,0,0,-0.6428,0.7661;A|0|-1.555,-14.129,2.006,0,0.7661,0.6428,1,0,0,0,0.6428,-0.7661;A|0|-0.204,-19.329,-0.056,0,1,0,1,0,0,0,0,-1;A|0|-3.031,-14.129,0.198,0,0.0872,0.9962,1,0,0,0,0.9962,-0.0872;A|0|1.35,-14.129,-2.09,0,-0.7661,-0.6428,1,0,0,0,-0.6428,0.7661;A|0|-0.27,-19.329,-0.043,0,0.0872,0.9962,1,0,0,0,0.9962,-0.0872;A|0|-0.153,-19.329,-0.019,0,-0.6428,0.7661,1,0,0,0,0.7661,0.6428;A|0|2.827,-14.129,-0.283,0,-0.0872,-0.9962,1,0,0,0,-0.9962,0.0872;A|0|0.066,-19.329,-0.041,0,-0.0872,-0.9962,1,0,0,0,-0.9962,0.0872;A|0|0.227,-19.329,-0.117,0,0.7661,0.6428,1,0,0,0,0.6428,-0.7661;A|0|-0.204,-14.129,2.716,0,1,0,1,0,0,0,0,-1;A|0|0,-18.829,-0.028,0,-1,0,1,0,0,0,0,1;A|0|0,-14.129,-2.8,0,-1,0,1,0,0,0,0,1;A|0|-0.052,-19.329,-0.066,0,0.6428,-0.7661,1,0,0,0,-0.7661,-0.6428;A|0|-2.276,-14.129,-1.8,0,-0.6428,0.7661,1,0,0,0,0.7661,0.6428;E|0|777|||;E|0|778|||;E|17|779|||;E|17|780|||;E|17|781|||;E|0|782|||;E|0|783|||;E|1|784|||;E|1|785|||;E|2|786|||;E|2|777|||;E|2|787|||;E|2|782|||;E|3|782|||;E|3|783|||;E|3|777|||;E|3|778|||;E|4|787|||;E|4|777|||;E|4|788|||;E|4|782|||;B|6|10|122;B|8|16|122;B|11|9|122;B|12|20|122;B|14|13|122;B|15|7|122;B|17|18|122;B|19|5|122"},
{"FX 51","f",0,"P|6.996,4.542,6.996|-0.112,13.623,0,0,0,1,0,1,0,-1,0,0;P|12.33,1,16.8|0.112,0.5,0,0,0,1,0,1,0,-1,0,0;E|1|789|||;E|1|790|||"},
{"FX 52","f",19.822,"P|19.766,41.643,8.032|8.865,1,-0.125,0,0,1,0,1,0,-1,0,0;P|10.178,1.406,10.178|-0.027,8.556,0.125,0,0,-1,0,1,0,1,0,0;P|14.181,11.32,14.181|-0.027,20.374,0.125,0,0,-1,0,1,0,1,0,0;P|19.766,41.643,8.032|-8.81,1,-0.125,0,0,-1,0,1,0,1,0,0;A|1|0,-0.455,0;A|1|0,-27.5,0;E|0|791|||;E|0|792|||;E|0|793|||;E|0|794|||;E|0|795|||;E|4|796|||;E|5|797|||;E|5|798|||;E|5|799|||;E|5|800|||;E|5|801|||;E|5|802|||;E|5|803|||;E|5|804|||;E|5|805|||;E|5|806|||;E|5|807|||;E|5|808|||;E|2|809|||;E|2|810|||;E|2|811|||;E|2|812|||;E|2|813|||;E|2|814|||;E|3|795|||;E|3|815|||;E|3|816|||;E|3|793|||;E|3|794|||;B|4|5|123;B|4|5|124;B|4|5|125"},
{"FX 53","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,11.66,0;E|1|817|||"},
{"FX 54","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,-0.521,0;E|1|817|||"},
{"FX 55","f",1.5,"P|5.552,1.293,2.792|1.285,2.428,0.507,0,0,-1,0,1,0,1,0,0;P|9.33,5,10.34|-1.285,1,-0.507,0,0,-1,0,1,0,1,0,0;E|1|818|||;E|1|819|||;E|1|820|||"},
{"FX 56","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|821|||;E|1|822|||;E|1|823|||"},
{"FX 57","f",0.011,"P|19.61,17.563,5.37|-0.052,8.782,-0.079,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;P|21.939,0.738,5.37|-0.046,0.369,-0.072,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;P|12.33,1,23.13|0.098,0.682,0.15;A|0|-7.69,8.347,0;A|0|-7.69,-10.15,0;A|0|7.55,-10.15,0;A|0|7.55,8.347,0;E|0|824|||;E|2|825|||;E|2|826|||;B|3|4|126;B|6|5|126"},
{"FX 58A","f",0.022,"P|6.533,8.146,5.363|0.1,4.056,0,0,-0.0008,-1,-0.0007,1,-0.0008,1,0.0007,0;P|6,1,8|-0.1,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.36,0;A|1|0,0,0;E|0|827|||;E|0|828|||;E|2|829|||;E|1|830|||;E|1|831|||;E|3|832|||;E|3|833|||;E|1|834|||;E|1|835|||"},
{"FX 58B","f",0.022,"P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,-0.36,0;E|0|836|||;E|2|837|||;E|2|838|||;E|0|839|||;E|0|840|||;E|0|841|||;E|3|842|||;E|1|843|||;E|1|844|||"},
{"FX 58C","f",0.022,"P|4.406,2.977,6.277|0.101,1.706,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.36,0;E|0|845|||;E|0|846|||;E|2|847|||;E|1|848|||;E|1|849|||;E|1|850|||;E|1|851|||"},
{"FX 59","f",0,"P|9,1,9|0,0.5,0;A|0|0,3.4,0;E|1|852|||;E|1|853|||;E|1|854|||"},
{"FX 60","f",0,"P|11.185,23.556,11.033|0,26.771,0.077,0,0,-1,0,1,0,1,0,0;P|22.965,30.742,10.577|0,15.371,-0.027,0,0,-1,0,1,0,1,0,0;P|22.965,1.846,10.577|0,0.923,-0.027,0,0,-1,0,1,0,1,0,0;P|13.825,1,27.25|0,1.062,-0.012;P|13.825,1,27.25|0,37.652,-0.012,1,0,0,0,-1,0,0,0,-1;A|0|0,-7.01,0;A|1|-9.19,-14.809,0;A|1|-9.19,16.711,0;A|1|9.21,-14.809,0;A|1|9.21,16.471,0;E|5|855|||;E|3|856|||;E|3|857|||;E|3|858|||;E|3|859|||;E|4|857|||;E|4|859|||;E|4|856|||;E|4|858|||;B|6|7|127;B|6|7|128;B|8|9|127;B|8|9|128"},
{"FX 61","f",0,"P|2,2,2|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|860|||;E|1|861|||;E|1|862|||;E|1|863|||"},
{"FX 62A","f",2.953,"P|5.87,7.896,8.363|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|864|||"},
{"FX 62B","f",0.299,"P|5.648,2.4,7.899|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|865|||"},
{"FX 62C","f",1.572,"P|5.648,5.052,8.328|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|866|||"},
{"FX 63","f",3.508,"P|14.649,9.016,2.329|0,1,0,0,0,-1,0,1,0,1,0,0;E|0|867|||"},
{"FX 64","f",0,"P|3.854,0.349,3.854|0,0.174,0,0,0,-1,0,1,0,1,0,0;A|0|0,-0.659,0;E|0|868|||;E|0|869|||;E|0|870|||;E|0|871|||;E|1|872|||;E|1|873|||;E|1|874|||;E|1|875|||;E|1|876|||;E|0|877|||;E|0|878|||"},
{"FX 65","f",1.88,"P|11.854,8.978,11.854|-0.384,29.097,-0.147;P|22.505,1,24.3|1.06,0.5,-0.063;P|17.805,1,20.7|-0.29,39.97,0.357,1,0,0,0,-1,0,0,0,-1;P|21,48,21|-0.385,22.12,-0.148;A|1|-1.51,44.56,0;A|1|-1.51,-2.12,0;E|1|879|||;E|1|880|||;E|1|881|||;E|1|882|||;E|2|883|||;E|2|884|||;E|2|885|||;E|3|886|||;E|3|887|||;B|5|4|129;B|5|4|130;B|5|4|131;B|5|4|132;B|5|4|133"},
{"FX 66","f",0.227,"P|7.274,2.106,9.701|3.089,1,-0.012,0,0,-1,0,1,0,1,0,0;P|9.445,0.04,8.444|2.961,0.146,-0.127;P|10.939,11.223,15.496|-1.66,5.385,0.19,0,0,-1,0,1,0,1,0,0;P|6.184,7.87,8.861|1.551,5.843,0,0,0,-1,0,1,0,1,0,0;P|1.087,11.164,16.396|-0.74,6.439,-0.013,0,0,-1,0,1,0,1,0,0;P|5.142,4.421,8.052|-5.709,9.016,-0.013,0,0,-1,0,1,0,1,0,0;P|6.868,3.143,3.056|-2.635,9.49,-0.013,0,0,-1,0,1,0,1,0,0;P|9,8,9|3.143,3.951,-0.013,0,0,1,0,1,0,-1,0,0;A|2|-3.8,0.69,-4.1;A|2|1.84,5.04,-0.05;A|4|-0.01,4.392,-4.252;A|4|-0.01,4.442,8.118;A|4|-0.01,-1.378,-5.912;A|6|-3.08,1.572,1.528;A|6|3.09,1.572,1.528;E|0|888|||;E|0|889|||;E|0|890|||;E|1|891|||;E|8|892|||;E|9|892|||;E|3|893|||;E|3|894|||;E|3|895|||;E|10|892|||;E|11|892|||;E|12|892|||;E|5|895|||;E|5|890|||;E|5|894|||;E|13|892|||;E|14|892|||;E|7|896|||;E|7|696|||;E|7|897|||;E|7|898|||"},
{"FX 67","f",0.24,"P|1.025,8.077,8.28|2.014,6.973,-0.127,0,0,1,0,1,0,-1,0,0;P|5.418,4.17,4.186|0.593,10.069,0.277,0,0,1,0,1,0,-1,0,0;P|6.369,5.705,8.915|-0.444,5.093,-0.127,0,0,1,0,1,0,-1,0,0;P|6.358,2.48,7.749|0.649,1,-0.127,0,0,1,0,1,0,-1,0,0;P|10.284,10.505,5.308|-2.812,5.659,0.103,0,0,1,0,1,0,-1,0,0;A|0|0,1.292,2.818;A|1|0.54,-0.13,0.08,1,0,0,0,0,-1,0,1,0;A|4|2.39,4.882,1.528;A|4|-3.08,1.632,2.588;E|5|892|||;E|6|899|||;E|6|900|||;E|6|901|||;E|6|902|||;E|6|903|||;E|2|895|||;E|2|894|||;E|2|893|||;E|3|893|||;E|3|895|||;E|3|894|||;E|7|892|||;E|8|892|||"},
{"FX 68","f",0,"P|4.06,0.09,7.4|5.07,0.045,-0.006;P|1.626,7.18,14.206|0.085,4.642,-0.095,0,0,1,0,1,0,-1,0,0;P|7.479,7.451,12.043|0.085,4.894,-0.095,0,0,1,0,1,0,-1,0,0;P|4.598,3.409,3.822|0.148,7.905,0.214,0,0,1,0,1,0,-1,0,0;P|3.86,4.76,7.4|4.79,2.98,-0.006;P|3.86,4.78,7.4|-5.25,2.99,-0.006;P|3.86,0.12,7.4|-4.93,0.29,-0.006;A|1|0,2.72,-2.53;A|1|0,2.72,2.58;A|2|0.94,3.13,-1.64;A|2|-1.19,2.85,1.72;A|2|0.94,3.13,1.7;A|2|-1.19,2.85,-1.7;A|3|0,0,0,1,0,0,0,0,-1,0,1,0;A|3|0,-5.86,0,1,0,0,0,0,-1,0,1,0;E|0|904|||;E|7|892|||;E|8|892|||;E|9|892|||;E|10|892|||;E|11|892|||;E|12|892|||;E|13|905|||;E|13|906|||;E|13|907|||;E|13|908|||;E|13|909|||;E|4|910|||;E|4|911|||;E|4|912|||;E|5|910|||;E|5|911|||;E|5|912|||;E|6|904|||;B|13|14|134;B|13|14|135;B|13|14|136"},
{"FX 69","f",0,"P|5.515,1.481,0.731|0,0.741,0,0,0,1,0,1,0,-1,0,0;E|0|913|||;E|0|914|||;E|0|915|||"},
{"FX 70","f",0,"P|12.5,0.349,12.334|0,0.425,0,-0.866,0,0.5,0,1,0,-0.5,0,-0.866;P|15,0.5,15|0,0.25,0,0,0,1,0,1,0,-1,0,0;A|0|5.714,4.538,2.335,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-5.147,-0.25,-0.264,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|7.68,0.006,-0.032,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-8.194,0.157,-2.836,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|7.76,-0.264,3.324,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-6.143,4.834,-2.023,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|5.256,4.027,-0.04,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|5.502,2.393,1.11,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-6.342,2.846,-2.282,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|5.664,-0.175,1.877,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|6.571,-0.174,4.045,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-5.788,0.151,1.014,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|8.619,2.564,2.924,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-5.774,0.075,-2.234,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-6.426,6.542,-5.581,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|6.594,2.859,3.978,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-8.727,4.326,-1.796,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|6.005,-0.25,2.045,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-9.501,1.697,-0.965,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|3.729,2.751,2.972,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|5.062,-0.051,0.86,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-6.679,2.65,-4.848,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|7.069,4.678,1.77,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-8.25,-0.182,-1.456,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|2.858,2.291,0.891,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-6.093,-0.195,-1.897,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|2.36,6.197,1.559,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;A|0|-7.176,2.738,0.032,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|7.372,-0.076,1.54,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-8.23,4.181,-3.177,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|-7.12,-0.197,-0.138,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|7.831,2.317,0.316,-0.3972,0.05,0.9164,-0.1445,0.9826,-0.1162,-0.9063,-0.1786,-0.3831;A|0|-6.599,-0.025,-0.709,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-9.119,1.836,-3.231,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-4.563,3.288,-4.203,-0.466,-0.0554,-0.883,0.5145,0.795,-0.3214,0.7198,-0.6041,-0.342;A|0|8.093,-0.2,1.659,0.758,-0.5708,0.3158,0.5526,0.8191,0.1541,-0.3466,0.0577,0.9362;E|16|916|||;E|18|916|||;E|24|916|||;E|28|916|||;E|1|917|||;E|1|918|||;E|1|919|||;B|2|8|137;B|2|37|137;B|2|28|137;B|3|27|137;B|4|22|137;B|5|25|137;B|6|30|137;B|7|36|137;B|7|16|137;B|7|13|137;B|8|26|137;B|8|4|137;B|8|28|137;B|9|17|137;B|9|11|137;B|9|24|137;B|10|35|137;B|10|18|137;B|10|15|137;B|11|12|137;B|12|6|137;B|13|3|137;B|14|6|137;B|14|33|137;B|14|24|137;B|15|5|137;B|17|14|137;B|17|12|137;B|17|24|137;B|19|37|137;B|20|18|137;B|20|25|137;B|20|29|137;B|21|19|137;B|21|2|137;B|21|28|137;B|22|19|137;B|23|31|137;B|23|27|137;B|23|16|137;B|25|34|137;B|26|21|137;B|26|22|137;B|26|28|137;B|27|32|137;B|29|10|137;B|29|18|137;B|29|34|137;B|30|11|137;B|31|7|137;B|31|32|137;B|31|16|137;B|32|13|137;B|33|9|137;B|33|30|137;B|33|24|137;B|34|15|137;B|35|18|137;B|35|5|137;B|35|20|137;B|36|16|137;B|36|3|137;B|36|23|137;B|37|4|137"},
{"FX 71","f",11.209,"P|4.996,24.418,4.996|14.694,1,-7.764,0,0,1,0,1,0,-1,0,0;P|0.734,19.046,2.955|-11.504,3.136,8.219,0,0,-1,0,1,0,1,0,0;P|11.498,2.912,11.498|1.75,14.797,-0.075,0,0,-1,0,1,0,1,0,0;P|4.996,24.418,4.996|14.694,1,7.013,0,0,-1,0,1,0,1,0,0;P|2.311,13.712,1.824|-11.57,8.298,-0.148,0,0,-1,0,1,0,1,0,0;P|4.996,24.418,4.996|-11.504,1,-7.096,0,0,1,0,1,0,-1,0,0;P|11.038,1.2,11.038|1.75,14.103,-0.075,0,0,-1,0,1,0,1,0,0;P|11.836,15.714,11.956|1.69,10.85,-0.075,0,0,-1,0,1,0,1,0,0;A|2|-1.751,10.346,0.484,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|-0.607,4.497,1.92,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|-1.324,5.243,-1.41,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|1.012,8.035,-3.507,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|-0.94,10.126,-1.242,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|1.787,12.716,-3.839,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|1.316,10.456,0.341,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|-1.669,4.79,0.255,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|1.349,4.642,-0.613,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|3.392,8.361,-2.558,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|0.113,4.624,1.248,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|0.953,8.104,-0.278,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|-3.031,7.289,1.111,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|0.896,4.364,-0.241,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|0.752,4.607,3.438,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|1.686,4.047,1.805,-0.466,0.0988,-0.8792,0.5144,0.8388,-0.1784,0.7199,-0.5354,-0.4417;A|2|-2.167,7.471,-1.678,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|2|-0.437,8.048,2.563,0.9125,-0.2239,-0.3423,0.1904,0.9732,-0.129,0.362,0.0525,0.9307;A|6|-7.6,-25.4,-12.846;A|6|-6.6,-0.739,-12.941;A|6|7.678,-25.312,13.559;A|6|7.3,-25.4,-12.846;A|6|-6.6,-25.312,13.559;A|6|7.678,-0.739,13.559;A|6|7.278,-25.312,-12.941;A|6|0,-25.3,0.086;A|6|-6.6,-0.739,13.559;A|6|7.278,-0.739,-12.941;A|6|7.8,-25.4,13.254;A|6|-6.6,-25.312,-12.941;A|6|-6.8,-25.4,13.254;E|0|920|||;E|0|921|||;E|0|922|||;E|0|923|||;E|0|924|||;E|1|924|||;E|1|920|||;E|1|921|||;E|1|922|||;E|1|923|||;E|8|925|||;E|13|925|||;E|3|920|||;E|3|921|||;E|3|922|||;E|3|923|||;E|3|924|||;E|4|926|||;E|4|927|||;E|4|928|||;E|4|929|||;E|4|930|||;E|5|924|||;E|5|922|||;E|5|921|||;E|5|920|||;E|5|923|||;E|26|931|||;E|27|932|||;E|29|933|||;E|31|932|||;E|33|934|||;E|33|935|||;E|33|936|||;E|33|937|||;E|33|938|||;E|33|939|||;E|33|940|||;E|33|941|||;E|33|942|||;E|33|943|||;E|34|932|||;E|35|932|||;E|36|944|||;E|38|945|||;E|7|946|||;E|7|947|||;E|7|948|||;E|7|949|||;E|7|950|||;B|9|22|137;B|10|15|137;B|11|12|137;B|11|21|137;B|11|13|137;B|12|14|137;B|12|13|137;B|12|9|137;B|14|13|137;B|14|17|137;B|14|22|137;B|15|18|137;B|16|10|137;B|17|13|137;B|17|23|137;B|17|11|137;B|18|16|137;B|19|16|137;B|19|8|137;B|19|24|137;B|20|25|137;B|20|15|137;B|20|8|137;B|21|9|137;B|22|23|137;B|23|21|137;B|24|8|137;B|24|10|137;B|24|20|137;B|25|19|137;B|25|8|137;B|25|18|137;B|27|37|138;B|27|37|139;B|31|28|138;B|31|28|139;B|34|30|139;B|34|30|138;B|35|32|139;B|35|32|138"},
{"FX 72","f",2.795,"P|1.426,1.654,1.559|3.737,5.248,0.019,0,0,-1,0,1,0,1,0,0;P|6.053,3.45,5.853|-6.755,5.205,-0.049,0,0,-1,0,1,0,1,0,0;P|9.887,7.591,12.258|0.731,1,-0.049,0,0,-1,0,1,0,1,0,0;P|9,8,9|2.286,1.227,0.079,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;E|4|951|||;E|1|952|||;E|1|953|||;E|1|954|||;E|1|955|||;E|1|956|||;E|1|957|||;E|2|958|||;E|2|959|||;E|2|960|||;E|2|961|||;E|2|962|||;E|2|963|||;E|2|964|||;E|2|965|||;E|2|966|||;E|2|967|||;E|3|968|||;E|3|969|||;E|3|970|||;E|3|971|||"},
{"FX 73","f",10.85,"P|4.421,3.73,4.421|0,1.097,0;P|6.411,23.7,6.411|0,1,0;A|0|0,-11.896,0;A|0|0,11.614,0;E|1|972|||;B|2|3|140;B|2|3|141;B|2|3|142"},
{"FX 74","f",4.5,"P|4,4,4|0,1.1,0;P|3.2,3.2,3.2|0,1.1,0,0.2075,-0.92,0.3326,-0.907,-0.3082,-0.2868,0.3664,-0.2421,-0.8984;P|9.6,11,9.6|0,1,0;A|0|-1.182,-0.446,-0.787,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|0.823,-0.402,1.487,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-0.345,3.333,-0.367,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-0.051,-1.253,-3.441,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|-0.161,-3.176,2.044,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|0.671,-3.566,3.7,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-1.118,1.03,0.262,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|1.524,-1.826,3.363,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|0.421,-0.518,-1.195,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|-0.266,-1.261,0.583,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-0.384,1.404,0.688,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-0.99,1.077,-0.633,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|0.779,-0.914,0.763,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-0.414,-2.185,3.148,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-0.993,-0.08,-3.488,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|0.099,1.473,-0.323,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-0.215,0.408,-1.27,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|-0.545,-0.542,1.402,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|1.596,-2.638,2.298,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|0|-1.627,4.144,0.005,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-1.616,-1.501,-4.479,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.276,2.667,-0.294,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|-0.946,-0.357,-0.63,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|0.658,-0.321,1.19,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-1.418,2.251,-0.703,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|-0.213,-1.009,0.467,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-1.986,-0.926,-2.197,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.129,-2.541,1.635,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-0.331,-1.748,2.518,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-0.382,-0.786,-0.579,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-1.21,-1.664,-2.121,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.687,2.602,0.922,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|-1.637,2.171,0.477,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|-0.436,-0.434,1.122,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-1.293,-1.201,-3.584,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-1.302,3.315,0.004,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|1.277,-2.11,1.838,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|0.537,-2.853,2.96,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-0.172,0.326,-1.016,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|0.079,1.178,-0.258,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|0.623,-0.731,0.61,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|-0.794,-0.064,-2.791,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.792,0.861,-0.507,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|-0.307,1.123,0.55,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|1|1.219,-1.461,2.69,-0.2478,0.1237,0.9609,0.6394,-0.7242,0.2582,0.7278,0.6784,0.1004;A|1|0.337,-0.414,-0.956,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.041,-1.002,-2.753,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|1|-0.895,0.824,0.21,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-2.047,2.714,0.597,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-1.512,-2.08,-2.651,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|-0.477,-0.983,-0.723,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;A|0|-0.859,3.253,1.152,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-1.773,2.814,-0.878,0.9077,-0.342,-0.2432,0.3304,0.9397,-0.0885,0.2588,0,0.9659;A|0|-2.482,-1.158,-2.747,-0.5653,-0.3204,-0.7601,0.8222,-0.2936,-0.4877,-0.0669,-0.9006,0.4294;E|8|973|||;E|22|974|||;E|23|975|||;E|37|975|||;E|38|974|||;E|2|976|||;E|2|977|||;E|2|978|||;E|2|979|||;E|2|980|||;E|40|973|||;B|3|19|143;B|4|20|144;B|5|18|145;B|5|22|145;B|5|55|145;B|6|52|143;B|6|11|143;B|6|23|143;B|7|8|144;B|7|12|144;B|7|21|144;B|9|13|145;B|10|8|144;B|10|4|144;B|10|16|144;B|11|53|143;B|12|15|144;B|13|18|145;B|14|9|145;B|15|4|144;B|16|8|144;B|16|20|144;B|16|7|144;B|17|23|143;B|17|6|143;B|17|19|143;B|18|14|145;B|19|11|143;B|20|12|144;B|21|8|144;B|21|15|144;B|21|10|144;B|24|38|145;B|24|42|145;B|24|27|145;B|25|41|143;B|26|36|144;B|27|38|145;B|27|45|145;B|27|35|145;B|28|43|144;B|29|44|143;B|29|25|143;B|29|37|143;B|30|39|144;B|30|28|144;B|30|40|144;B|31|40|144;B|31|30|144;B|31|36|144;B|32|25|143;B|33|32|143;B|33|37|143;B|33|29|143;B|34|38|145;B|34|46|145;B|34|24|145;B|35|50|145;B|35|38|145;B|35|34|145;B|36|28|144;B|39|47|144;B|39|43|144;B|39|40|144;B|41|48|143;B|42|45|145;B|43|26|144;B|44|49|143;B|44|41|143;B|44|37|143;B|45|50|145;B|46|42|145;B|47|40|144;B|47|31|144;B|47|26|144;B|48|32|143;B|49|48|143;B|49|37|143;B|49|33|143;B|50|46|145;B|51|54|145;B|51|9|145;B|51|22|145;B|52|56|143;B|52|53|143;B|52|23|143;B|53|3|143;B|54|13|145;B|54|22|145;B|54|5|145;B|55|22|145;B|55|51|145;B|55|14|145;B|56|23|143;B|56|17|143;B|56|3|143"},
{"FX 75A","f",0.022,"P|6,1,8|-0.1,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6.533,8.146,5.363|0.1,4.056,0,0,-0.0008,-1,-0.0007,1,-0.0008,1,0.0007,0;A|0|0,0,0;A|1|0,-0.36,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|981|||;E|0|982|||;E|0|983|||;E|2|984|||;E|0|985|||;E|3|986|||;E|3|987|||;E|3|988|||"},
{"FX 75B","f",0.022,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.279,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|989|||;E|2|990|||;E|2|991|||;E|1|992|||;E|1|993|||;E|3|994|||;E|1|995|||;E|1|996|||"},
{"FX 75C","f",0.022,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,2.977,6.277|0.101,1.706,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,-0.227,0,0.9998,0.0174,0.0018,-0.0175,0.9944,0.1045,0.0001,-0.1045,0.9945;E|0|997|||;E|0|998|||;E|0|999|||;E|0|1000|||;E|2|1001|||;E|3|1002|||;E|3|1003|||;E|3|1004|||"},
{"FX 76","f",0.03,"P|0.166,0.151,0.166|3.108,10.676,0.742,0,0,-1,0,1,0,1,0,0;P|8.92,2.854,8.158|1.935,1.908,-0.139,0,0,-1,0,1,0,1,0,0;P|8.33,0.04,7.74|1.838,0.02,-0.05;P|4.351,3.137,11.839|-3.347,8.403,-0.139,0,0,-1,0,1,0,1,0,0;P|4.163,7.613,7.327|-0.231,6.264,-0.139,0,0,-1,0,1,0,1,0,0;P|3.535,2.898,7.06|-5.406,9.635,-0.139,0,0,-1,0,1,0,1,0,0;P|9,8,9|2.103,3.97,-0.139,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;A|3|0,4.01,2.72;E|7|1005|||;E|1|1006|||;E|1|1007|||;E|1|1008|||;E|1|1009|||;E|1|1010|||;E|2|1011|||;E|8|1012|||;E|4|1013|||;E|4|1014|||;E|4|1006|||;E|4|1015|||;E|4|1008|||;E|5|1010|||;E|5|1007|||;E|5|1008|||;E|5|1006|||;E|5|1009|||;E|6|1016|||;E|6|1017|||;E|6|1018|||;E|6|1019|||"},
{"FX 77","f",0.89,"P|8.497,2.372,15.798|-0.019,1.2,0,0,0,1,0,1,0,-1,0,0;P|3.86,7.5,7.4|5.381,2.86,0;P|3.86,7.68,7.4|-5.289,2.95,0;P|3.86,0.09,7.4|4.932,0.045,0;P|3.86,0.12,7.4|-4.969,0.29,0;P|0.105,0.096,8.333|-0.019,9.082,0,0,0,1,0,1,0,-1,0,0;P|1.405,1.339,8.869|-0.019,3.566,0,0,0,1,0,1,0,-1,0,0;A|5|0,0,-4.112;A|5|0,0,4.108;A|6|0,0.97,4.59,0,0,1,0,1,0,-1,0,0;A|6|0,0.97,-0.48;A|6|0,0.97,0.4,-1,0,0,0,1,0,0,0,-1;A|6|0,0.97,-4.54,0,0,-1,0,1,0,1,0,0;A|6|0,1.11,0,0,-1,0,1,0,0,0,0,1;E|1|1020|||;E|1|1021|||;E|1|1022|||;E|2|1020|||;E|2|1021|||;E|2|1022|||;E|3|1023|||;E|4|1023|||;E|7|1024|||;E|8|1024|||;E|9|1025|||;E|12|1025|||;E|13|1026|||;B|9|10|146;B|12|11|146"},
{"FX 78","f",0,"P|8.897,2.809,9.643|-0.748,3.458,0.03,0,0,-1,0,1,0,1,0,0;P|9.379,2.06,1.707|3.728,4.202,0.03,0,0,-1,0,1,0,1,0,0;P|7.33,0.28,7.88|-1.181,0.14,-0.18;P|8.899,1.912,8.899|-1.126,1.458,0.03,0,0,-1,0,1,0,1,0,0;P|3.163,4.798,5.667|-0.824,7.261,0.03,0,0,-1,0,1,0,1,0,0;P|2.881,2.783,2.74|-1.126,19.81,0.03,0,0,-1,0,1,0,1,0,0;P|7.898,17.921,5.045|1.277,16.68,0.03,0,0,-1,0,1,0,1,0,0;A|1|-3.94,0.17,-0.04;A|1|3.87,0.17,-0.04;A|2|0,0,0;A|5|0,0,0;A|6|0,8.86,2.4;A|6|0,-2.46,0.03;A|6|-3.87,-8.86,-2.46;A|6|3.88,-8.86,-2.46;A|6|0,-7.85,2.4;E|0|1027|||;E|0|1028|||;E|0|1029|||;E|7|1030|||;E|8|1030|||;E|2|1031|||;E|9|1032|||;E|9|1033|||;E|9|1034|||;E|9|1035|||;E|3|1036|||;E|3|1037|||;E|3|1038|||;E|4|1036|||;E|4|1037|||;E|4|1038|||;E|10|1039|||;E|11|1040|||;E|12|1041|||;E|13|1042|||;E|14|1042|||;B|11|15|147"},
{"FX 79","f",6.05,"P|4,4,4|0,2.75,0;P|14.1,14.1,14.1|0,1,0;P|3,3,3|0,2.75,0;A|2|0,0,0;E|1|1043|||;E|1|1044|||;E|1|1045|||;E|3|1046|||;E|3|1047|||;E|3|1048|||;E|3|1049|||;E|3|1050|||;E|3|1051|||;E|3|1052|||;E|3|1053|||;E|3|1054|||;E|3|1055|||;E|3|1056|||;E|3|1057|||"},
{"FX 80A","f",2.464,"P|5.87,7.896,8.363|0.076,1.67,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,6.74,5.62|-0.076,1,0;A|0|0,0,0;E|1|1058|||;E|2|1059|||;E|0|1060|||"},
{"FX 80B","f",1.196,"P|4.61,4.36,5.62|0,1,0;E|0|1061|||"},
{"FX 80C","f",0.315,"P|5.648,2.4,7.899|0,1.157,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,2.63,5.62|0,1,0;A|0|0.002,0.019,0.002;E|1|1062|||;E|0|1063|||;E|2|1064|||"},
{"FX 81","f",3.454,"P|14.475,8.908,2.301|0,1,-0.072,0,0,-1,0,1,0,1,0,0;P|6.521,7.175,6.521|0,7.444,0.072,0,0,-1,0,1,0,1,0,0;A|1|0,-1.74,0;E|0|1065|||;E|2|1066|||"},
{"FX 82","f",5.284,"P|2.475,12.568,7.216|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|0.5,6.62,2.94;A|0|0.5,6.62,-2.89;A|0|-0.45,-6.09,0;E|1|1067|||;E|1|1068|||;E|0|1069|||;E|2|1068|||;E|2|1067|||;E|3|1070|||;E|3|1071|||"},
{"FX 83","f",11,"P|8,24,9|0,1,0;E|0|1072|||;E|0|1065|||"},
{"FX 84","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1073|||;E|1|1074|||;E|1|1075|||"},
{"FX 85","f",0,"P|14,23.5,18|-0.029,11.765,-0.1;P|16.061,1.584,12.177|-0.029,0.792,-0.1,0,0,-1,0,1,0,1,0,0;P|13.825,1,17.27|0.058,0.515,0.2;E|0|1076|||;E|2|1077|||;E|2|1078|||;E|2|1079|||"},
{"FX 86","f",0.227,"P|27.845,30.009,5.459|0,14.821,0.695,0,0,-1,0,1,0,1,0,0;P|16.115,1,26.77|0,36,1.014,1,0,0,0,-1,0,0,0,-1;P|16.115,1,27.53|0,0.5,0.694;P|1.664,24.604,1.664|0,12.075,-3.097,0,0,-1,0,1,0,1,0,0;P|10,38,30|0,18.87,0.694;A|0|-11.16,15.642,0;A|0|11.15,-14.759,0;A|0|11.15,15.642,0;A|0|-11.16,-14.759,0;A|3|-0.1,11.922,0;A|3|7.05,12.38,0;A|3|-0.1,-12.419,0;A|3|7.12,11.922,0;A|3|7.12,-12.419,0;A|3|0,12.38,0;E|1|1080|||;E|1|1081|||;E|1|1082|||;E|1|1083|||;E|2|1084|||;E|2|1085|||;E|2|1086|||;E|2|1087|||;E|2|1081|||;E|10|1088|||;E|14|1088|||;E|4|1089|||;E|4|1090|||;B|7|6|148;B|6|7|149;B|7|6|150;B|8|5|149;B|5|8|150;B|5|8|148;B|9|11|151;B|9|11|152;B|12|13|151;B|12|13|152"},
{"FX 87","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1091|||;E|1|1092|||;E|1|1093|||;E|1|1094|||;E|1|1095|||;E|1|1096|||;E|1|1097|||"},
{"FX 88","f",3.284,"P|8.995,8.472,8.995|0.001,1,-6.372,0,0,1,0,1,0,-1,0,0;P|4.561,2.372,2.372|0.001,1.897,-0.01,0,0,1,0,1,0,-1,0,0;P|7.641,1.911,7.641|0.002,1.838,6.379,0,0.0014,-1,-0.0016,1,0.0014,1,0.0016,0;P|10,9.5,23|-0.005,1.466,0.003;A|1|-5.9,-5.04,0;A|1|6.46,-5.04,0;E|0|1098|||;E|0|1099|||;E|4|1100|||;E|5|1100|||;E|2|1098|||;E|2|1099|||;E|3|1101|||"},
{"FX 89","f",2.155,"P|2.654,6.31,2.654|5.009,1,1.677,0,0,-1,0,1,0,1,0,0;P|2.712,7.959,2.712|5.009,5.101,1.677,0,0,-1,0,1,0,1,0,0;P|2.194,0.977,2.194|5.009,0.633,1.677,0,0,-1,0,1,0,1,0,0;P|2.654,6.31,2.654|-6.118,1,1.617,0,0,1,0,1,0,-1,0,0;P|11.939,11.639,7.54|-0.657,13.375,-0.768,0,0,1,0,1,0,-1,0,0;P|2.69,1.979,1.979|-6.174,12.782,1.689,0,0,1,0,1,0,-1,0,0;P|2.712,7.959,2.712|-6.118,5.101,1.617,0,0,1,0,1,0,-1,0,0;P|3.404,3.14,3.402|-0.494,10.649,-4.775,0,0,1,0,1,0,-1,0,0;P|4.534,13.619,1.437|-0.529,4.669,-6.016,0,0,1,0,1,0,-1,0,0;P|2.109,3.094,3.094|5.064,12.782,1.605,0,0,-1,0,1,0,1,0,0;A|0|0,12.2,11.2;A|0|0,-3.155,11.2;A|0|0,-3.155,0;A|0|0,11.4,0;A|2|0,-2.7,0;A|2|0,-2.7,11.1;A|4|0.497,6.1,0;A|7|1.054,0.712,-1.464,0.5417,0.7071,0.4545,-0.5417,0.7071,-0.4545,-0.6428,0,0.7661;A|7|1.013,0.754,1.462,0.5792,0.7071,-0.4056,-0.5792,0.7071,0.4056,0.5736,0,0.8191;A|8|1.7,-6.624,0;A|8|0,0.1,2.9,0,1,0,0,0,1,1,0,0;A|8|-1.1,4.996,0;A|8|-1.2,5.108,0.9,0,1,0,0,0,1,1,0,0;A|8|-1,0,-2.9,0,-1,0,0,0,1,-1,0,0;A|8|-0.9,5.108,-0.9,0,-1,0,0,0,1,-1,0,0;E|0|1102|||;E|0|1103|||;E|0|1104|||;E|0|1105|||;E|0|1106|||;E|1|1103|||;E|1|1105|||;E|1|1102|||;E|1|1104|||;E|1|1106|||;E|14|1107|||;E|15|1107|||;E|3|1102|||;E|3|1103|||;E|3|1105|||;E|3|1104|||;E|3|1106|||;E|16|1108|||;E|4|1109|||;E|4|1110|||;E|4|1111|||;E|4|1112|||;E|4|1113|||;E|5|1114|||;E|5|1115|||;E|5|1116|||;E|5|1117|||;E|5|1118|||;E|6|1106|||;E|6|1105|||;E|6|1103|||;E|6|1102|||;E|6|1104|||;E|17|1119|||;E|18|1119|||;E|19|1120|||;E|19|1121|||;E|19|1122|||;E|19|1123|||;E|19|1124|||;E|19|1125|||;E|19|1126|||;E|19|1127|||;E|9|1128|||;E|9|1115|||;E|9|1114|||;E|9|1117|||;E|9|1118|||;B|11|10|153;B|12|13|153;B|21|19|154;B|21|19|155;B|21|19|156;B|21|19|157;B|22|20|158;B|24|23|158"},
{"FX 90A","f",0.024,"P|6,1,8|0.187,0.5,0.054,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|10.12,7.146,9.613|-0.401,3.556,-0.487,0.6428,-0.0002,-0.7661,-0.0007,1,-0.0008,0.7661,0.001,0.6428;P|5.533,9.396,6.863|0.215,4.681,0.432,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,0.01,0;A|2|0.15,-0.77,-0.39;E|3|1129|||;E|3|1130|||;E|3|1131|||;E|0|1132|||;E|0|1133|||;E|0|1134|||;E|0|1135|||;E|1|1136|||;E|2|1137|||;E|4|1138|||;E|4|1139|||;E|4|1140|||;E|4|1141|||;E|4|1142|||;E|4|1143|||"},
{"FX 90B","f",0.025,"P|6,1,8|0.013,0.5,-0.081,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,5.347,6.837|0.023,2.655,0.161,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;P|3.757,5.714,3.777|-0.036,2.838,-0.08,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0.007,0;A|2|-0.281,-0.56,-0.284;E|0|1144|||;E|0|1145|||;E|0|1146|||;E|3|1147|||;E|3|1148|||;E|3|1149|||;E|0|1150|||;E|1|1151|||;E|4|1152|||;E|4|1153|||;E|4|1154|||;E|4|1155|||;E|4|1156|||;E|4|1157|||;E|2|1158|||"},
{"FX 90C","f",0.234,"P|6,1,8|-0.101,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0.006,0;A|1|0.086,-0.442,-0.224;E|2|1159|||;E|2|1160|||;E|2|1161|||;E|0|1162|||;E|0|1163|||;E|0|1164|||;E|0|1165|||;E|1|1166|||;E|1|1167|||;E|3|1168|||;E|3|1169|||;E|3|1170|||;E|3|1171|||;E|3|1172|||;E|3|1173|||"},
{"FX 91A","f",2.925,"P|8.822,7.82,7.86|0,1,0;E|0|1174|||;E|0|1175|||;E|0|1176|||;E|0|1177|||"},
{"FX 91B","f",1.585,"P|8.986,5.171,7.692|0,1,0;E|0|1174|||;E|0|1177|||;E|0|1176|||;E|0|1175|||"},
{"FX 91C","f",0.68,"P|8.986,3.281,7.692|0,1,0;E|0|1175|||;E|0|1174|||;E|0|1176|||;E|0|1177|||"},
{"FX 92","f",0,"P|0.7,0.7,0.7|0,0.35,0;A|0|0,0,0;E|1|1178|||;E|1|1179|||;E|1|1180|||;E|1|1181|||;E|1|1182|||"},
{"FX 93","f",12.511,"P|18.532,27.021,7.758|0.002,1,0.03,0,0,-1,0,1,0,1,0,0;P|10,30,20|-0.002,2.533,-0.03;A|0|4.79,-13.39,0,0,-1,0,1,0,0,0,0,1;A|0|-5.39,13.52,0,0.7071,-0.7071,0,0.7071,0.7071,0,0,0,1;A|0|5.37,13.521,-0.001;A|0|5.38,13.521,0,0.7071,0.7071,0,-0.7071,0.7071,0,0,0,1;A|0|-5.29,13.521,0;A|0|-5.39,-13.389,0,0,-1,0,1,0,0,0,0,1;E|3|1183|||;E|4|1183|||;E|1|1184|||;E|1|1184|||;E|1|1185|||;E|1|1185|||;B|2|4|159;B|2|4|160;B|2|4|161;B|3|5|162;B|3|5|163;B|7|6|161;B|7|6|159;B|7|6|160"},
{"FX 94","f",0,"P|17.625,4.733,19.11|-0.025,6.411,-0.044;P|15.3,9.311,16.736|-0.025,14.626,-0.044;P|19.396,1.075,20.881|-0.025,0.538,-0.044;P|20.588,0.843,24.148|0.074,0.833,0.131;E|0|1186|||;E|0|1187|||;E|0|1188|||;E|0|1189|||;E|1|1189|||;E|1|1188|||;E|1|1187|||;E|1|1186|||;E|3|1190|||;E|3|1191|||;E|3|1192|||;E|3|1193|||"},
{"FX 95","f",5.42,"P|2.529,12.839,7.372|0,1,0,-1,0,0,0,1,0,0,0,-1;E|0|1194|||;E|0|1195|||;E|0|1196|||;E|0|1197|||;E|0|1198|||"},
{"FX 96","f",16.613,"P|14,42,17|0.018,4.517,-0.059;P|10.179,35.226,16.416|-0.018,1,0.059;A|1|0.27,25.322,-0.12;A|1|0.17,-17.64,-0.12,0,-1,0,1,0,0,0,0,1;E|0|1199|||;E|0|1200|||;E|0|1201|||;E|0|1202|||;E|3|1203|||;E|3|1204|||;E|3|1205|||;E|3|1206|||;E|3|1207|||;E|3|1208|||;B|3|2|164;B|3|2|165;B|3|2|166;B|3|2|167;B|3|2|168"},
{"FX 97A","f",0.065,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|1209|||;E|0|1210|||;E|0|1211|||;E|0|1212|||;E|0|1213|||"},
{"FX 97B","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|1214|||;E|0|1215|||;E|0|1216|||;E|0|1217|||;E|0|1218|||"},
{"FX 97C","f",0.065,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|1219|||;E|0|1220|||;E|0|1221|||;E|0|1222|||;E|0|1223|||"},
{"FX 98A","f",2.951,"P|8.847,7.842,7.882|0,1,0;E|0|1224|||"},
{"FX 98B","f",1.593,"P|9.011,5.185,7.713|0,1,0;E|0|1224|||"},
{"FX 98C","f",0.675,"P|9.011,3.29,7.713|0,1,0;E|0|1224|||"},
{"FX 99","f",0,"P|3.943,0.982,3.943|0,0.491,0,0,0,-1,0,1,0,1,0,0;A|0|0,-0.47,0;E|1|1225|||;E|1|1226|||;E|0|1227|||"},
{"FX 100","f",0.5,"P|3,3,3|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0,-0.9003,0,0.4354,0,1,0,-0.4354,0,-0.9003;A|0|0,-1.5,-1.51,0,-1,0,-1,0,0,0,0,-1;A|0|0,1.5,-1.51,0,-1,0,-1,0,0,0,0,-1;E|1|1228|||;E|0|1229|||;E|0|1230|||;E|0|1231|||;B|3|2|169"},
{"FX 101","f",0,"P|0.1,0.1,0.1|0,0.05,0,0,0,1,0,1,0,-1,0,0;E|0|1232|||;E|0|1233|||;E|0|1234|||;E|0|1235|||;E|0|1236|||;E|0|1237|||;E|0|1238|||;E|0|1239|||;E|0|1240|||"},
{"FX 102","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1241|||;E|1|1242|||"},
{"FX 103","f",1,"P|4,4,4|0,1,0;P|3,3,3|0,1,0;A|1|0,0,0,0.0001,0,-1,0.7418,-0.6707,0,-0.6707,-0.7418,-0.0001;A|1|0,0,0;A|1|4.5,0,0,0,0,1,0.342,0.9397,0,-0.9397,0.342,0;A|1|-4.5,0,0,0,0,-1,-0.342,0.9397,0,0.9397,0.342,0;A|1|4.5,0,0,0,0,1,-0.342,0.9397,0,-0.9397,-0.342,0;A|1|4.5,0,0,0,0,1,-0.342,0.9397,0,-0.9397,-0.342,0;A|1|-4.5,0,0,0,0,-1,0.342,0.9397,0,0.9397,-0.342,0;A|1|-4.5,0,0,0,0,-1,0.342,0.9397,0,0.9397,-0.342,0;A|1|4.5,0,0,0,0,1,0.342,0.9397,0,-0.9397,0.342,0;A|1|-4.5,0,0,0,0,-1,-0.342,0.9397,0,0.9397,0.342,0;E|2|1243|||;E|2|1244|||;E|2|1245|||;E|2|1246|||;E|2|1247|||;E|2|1248|||;E|2|1249|||;E|2|1250|||;E|2|1246|||;E|2|1251|||;E|3|1252|||;E|3|1253|||;E|3|1254|||;E|3|1255|||;E|3|1256|||;E|3|1257|||;E|3|1258|||;E|3|1259|||;E|3|1260|||;E|3|1261|||;E|3|1262|||;B|9|7|170;B|5|4|171;B|11|10|172;B|5|4|173;B|9|7|174;B|8|6|175;B|11|10|176;B|8|6|177"},
{"FX 104A","f",0.024,"P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,0.01,0;E|2|1263|||;E|2|1264|||;E|2|1265|||;E|2|1266|||;E|2|1267|||;E|0|1268|||;E|1|1269|||;E|1|1270|||;E|1|1271|||;E|3|1272|||;E|3|1273|||;E|3|1274|||;E|1|1275|||"},
{"FX 104B","f",0.024,"P|6,1,8|-0.005,0.5,-0.121,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,5.347,6.837|0.005,2.655,0.121,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;A|0|0,0.007,0;A|1|0,0,0;E|0|1276|||;E|0|1277|||;E|2|1278|||;E|2|1279|||;E|2|1280|||;E|0|1281|||;E|0|1282|||;E|1|1283|||;E|3|1284|||;E|3|1285|||;E|3|1286|||;E|3|1287|||;E|3|1288|||"},
{"FX 104C","f",0.236,"P|4.406,3.477,5.277|0.101,1.706,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,0.006,0;E|0|1289|||;E|2|1290|||;E|2|1291|||;E|2|1292|||;E|2|1293|||;E|2|1294|||;E|1|1295|||;E|1|1296|||;E|3|1297|||;E|3|1298|||;E|3|1299|||;E|1|1300|||;E|1|1301|||"},
{"FX 105","f",12.164,"P|5.385,26.329,10.412|5.213,1,0.027;P|4.584,4.916,4.584|-0.02,5.883,-0.035,-1,0,0,0,1,0,0,0,-1;P|4.8,12.909,4.8|-0.02,9.88,-0.035,-1,0,0,0,1,0,0,0,-1;P|5.385,26.329,10.412|-5.127,1,0.027,-1,0,0,0,1,0,0,0,-1;P|3.038,3.051,3.025|-0.046,18.02,0.015,-1,0,0,0,1,0,0,0,-1;A|1|2.707,-5.298,0,-0.9659,-0.2588,0,0.2588,-0.9659,0,0,0,1;A|1|0,-19.8,0;A|1|0,-2.35,0;A|1|0,-19.999,0;A|1|-2.807,-5.677,0,-0.9659,0.2588,0,-0.2588,-0.9659,0,0,0,1;A|4|0,0,0;E|0|1302|||;E|0|1303|||;E|0|1304|||;E|0|1305|||;E|0|1306|||;E|0|1307|||;E|5|1308|||;E|5|1309|||;E|6|1310|||;E|6|1311|||;E|6|1312|||;E|6|1313|||;E|6|1314|||;E|6|1315|||;E|6|1316|||;E|6|1317|||;E|7|1309|||;E|9|1309|||;E|9|1308|||;E|2|1318|||;E|2|1319|||;E|2|1302|||;E|2|1320|||;E|2|1306|||;E|2|1321|||;E|3|1303|||;E|3|1304|||;E|3|1306|||;E|3|1305|||;E|3|1307|||;E|3|1302|||;E|10|1322|||;E|10|1323|||;E|10|1324|||;E|10|1325|||;E|10|1326|||;B|7|8|178;B|7|8|179;B|7|8|180"},
{"FX 106","f",0,"P|0.775,6.321,11.576|5.096,5.694,-0.065,-1,0,0,0,1,0,0,0,-1;P|4.874,4.517,4.874|-0.101,12.556,-0.049,-1,0,0,0,1,0,0,0,-1;P|15.2,0.8,13.3|0.555,0.4,0.418,0,0,1,0,1,0,-1,0,0;P|3.754,9.138,2.938|4.535,8.643,-0.141;P|3.754,9.138,2.938|-4.71,8.643,-0.049,-1,0,0,0,1,0,0,0,-1;P|4.692,8.322,4.692|-0.095,4.921,-0.049,-1,0,0,0,1,0,0,0,-1;P|0.775,6.321,11.576|-5.281,5.694,-0.065,-1,0,0,0,1,0,0,0,-1;A|1|0.1,-11.7,0;E|0|1327|||;E|0|1328|||;E|0|1329|||;E|0|1330|||;E|0|1331|||;E|1|1330|||;E|1|1331|||;E|1|1329|||;E|7|1332|||;E|1|1328|||;E|1|1327|||;E|2|1333|||;E|3|1328|||;E|3|1327|||;E|3|1329|||;E|3|1330|||;E|3|1331|||;E|4|1329|||;E|4|1330|||;E|4|1328|||;E|4|1331|||;E|4|1327|||;E|5|1330|||;E|5|1331|||;E|5|1329|||;E|5|1328|||;E|5|1327|||;E|6|1328|||;E|6|1329|||;E|6|1331|||;E|6|1330|||;E|6|1327|||"},
{"FX 107","f",3.253,"P|2.386,4.655,2.065|-0.261,10.576,-5.522,0,0,1,0,1,0,-1,0,0;P|6.754,8.922,6.754|3.802,9.151,0.487,0,0,1,0,1,0,-1,0,0;P|4.046,8.505,4.027|3.751,1,0.409,0,0,1,0,1,0,-1,0,0;P|3.818,7.759,2.788|-0.279,17.851,-5.693,0,0,-1,0,1,0,1,0,0;P|6.576,14.534,6.562|-4.493,11.956,0.483,0,0,-1,0,1,0,1,0,0;P|3.818,7.759,2.788|-0.279,17.851,6.379,0,0,1,0,1,0,-1,0,0;P|4.473,6.277,4.726|-0.036,2.334,-5.525,0,0,1,0,1,0,-1,0,0;P|4.473,6.277,4.726|-0.036,2.334,5.983,0,0,1,0,1,0,-1,0,0;P|2.222,2.697,2.739|-4.279,21.491,0.492,0,0,-1,0,1,0,1,0,0;P|2.79,4.147,3.912|3.453,20.906,0.481,0,0,1,0,1,0,-1,0,0;P|6.576,14.534,6.562|3.798,11.956,0.49,0,0,1,0,1,0,-1,0,0;P|4.046,8.505,4.027|-4.446,1,0.564,0,0,-1,0,1,0,1,0,0;P|7.279,12.365,7.279|3.802,13.04,0.487,0,0,1,0,1,0,-1,0,0;P|6.754,8.922,6.754|-4.497,9.151,0.487,0,0,-1,0,1,0,1,0,0;A|2|0,-4.153,0;A|2|0,-4.153,-8.25;E|0|1334|||;E|0|1335|||;E|0|1336|||;E|0|1337|||;E|0|1338|||;E|0|1339|||;E|0|1340|||;E|1|1341|||;E|1|1342|||;E|1|1343|||;E|1|1344|||;E|1|1345|||;E|1|1346|||;E|1|1347|||;E|2|1338|||;E|2|1337|||;E|2|1340|||;E|2|1339|||;E|14|1348|||;E|14|1349|||;E|2|1335|||;E|2|1334|||;E|15|1349|||;E|15|1348|||;E|2|1336|||;E|3|1337|||;E|3|1340|||;E|3|1335|||;E|3|1339|||;E|3|1334|||;E|3|1336|||;E|3|1338|||;E|4|1335|||;E|4|1334|||;E|4|1336|||;E|4|1338|||;E|4|1337|||;E|4|1340|||;E|4|1339|||;E|5|1336|||;E|5|1338|||;E|5|1334|||;E|5|1335|||;E|5|1339|||;E|5|1337|||;E|5|1340|||;E|6|1337|||;E|6|1340|||;E|6|1336|||;E|6|1338|||;E|6|1334|||;E|6|1339|||;E|6|1335|||;E|7|1338|||;E|7|1336|||;E|7|1340|||;E|7|1337|||;E|7|1335|||;E|7|1339|||;E|7|1334|||;E|8|1335|||;E|8|1334|||;E|8|1339|||;E|8|1340|||;E|8|1337|||;E|8|1338|||;E|8|1336|||;E|9|1335|||;E|9|1334|||;E|9|1340|||;E|9|1339|||;E|9|1338|||;E|9|1337|||;E|9|1336|||;E|10|1339|||;E|10|1340|||;E|10|1337|||;E|10|1338|||;E|10|1336|||;E|10|1334|||;E|10|1335|||;E|11|1336|||;E|11|1338|||;E|11|1337|||;E|11|1340|||;E|11|1335|||;E|11|1339|||;E|11|1334|||;E|12|1336|||;E|12|1338|||;E|12|1337|||;E|12|1340|||;E|12|1339|||;E|12|1335|||;E|12|1334|||;E|13|1338|||;E|13|1336|||;E|13|1334|||;E|13|1335|||;E|13|1339|||;E|13|1340|||;E|13|1337|||"},
{"FX 108","f",0.748,"P|0.585,5.692,3.316|-5.379,6.496,0.057,-1,0,0,0,1,0,0,0,-1;P|5.6,8.663,2.878|5.401,8.171,-0.073;P|2.182,3.495,9.678|7.447,1,-0.045;P|6.805,10.027,6.805|1.217,13.908,-0.024;P|2.182,3.495,9.678|-5.366,1,0.028,-1,0,0,0,1,0,0,0,-1;P|5.6,8.663,2.878|-3.32,8.171,0.057,-1,0,0,0,1,0,0,0,-1;A|3|0,7.4,0.1,0,0,-1,0,1,0,1,0,0;A|3|0,-15.086,0;A|3|-4.9,-4.2,0.1,0.5736,0.8191,0,-0.8191,0.5736,0,0,0,1;A|3|4.9,-4.2,0.1,0.5736,-0.8191,0,0.8191,0.5736,0,0,0,1;A|3|0,-6.385,0;E|0|1350|||;E|0|1351|||;E|0|1352|||;E|0|1353|||;E|1|1352|||;E|1|1353|||;E|1|1350|||;E|1|1351|||;E|2|1350|||;E|2|1351|||;E|2|1352|||;E|2|1353|||;E|3|1354|||;E|6|1355|||;E|6|1356|||;E|6|509|||;E|6|1357|||;E|6|1358|||;E|6|502|||;E|6|503|||;E|6|1359|||;E|6|1360|||;E|6|1361|||;E|6|1362|||;E|3|1363|||;E|7|1364|||;E|7|1365|||;E|7|1366|||;E|7|1367|||;E|7|1368|||;E|7|1369|||;E|8|1370|||;E|3|1371|||;E|3|1372|||;E|3|1373|||;E|9|1374|||;E|3|1375|||;E|4|1350|||;E|4|1351|||;E|4|1352|||;E|4|1353|||;E|5|1352|||;E|5|1353|||;E|5|1350|||;E|5|1351|||;B|10|7|181;B|10|7|182;B|10|7|183;B|10|7|184"},
{"FX 109","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1376|||;E|1|1377|||;E|1|1378|||;E|1|1379|||"},
{"FX 110","f",0,"P|2,2,2|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1380|||;E|1|1381|||;E|1|1382|||;E|1|1383|||;E|1|1384|||;E|1|1385|||;E|1|1386|||;E|1|1387|||;E|1|1388|||;E|1|1389|||"},
{"FX 111","f",2.6,"P|6,6,6|0,1,0,0,0,1,0,1,0,-1,0,0;P|7.2,7.2,7.2|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|-4.65,0,0;A|0|0,0,0;E|0|1390|||;L|0|2,15|1,0.5098,0.078431;E|0|1391|||;E|0|1392|||;E|0|1393|||;E|0|1394|||;E|0|1395|||;E|1|1396|||;E|1|1397|||;E|1|1398|||;E|1|1399|||;E|1|1400|||;E|1|1401|||;E|1|1402|||;E|1|1403|||;E|1|1404|||;T|3|2|1;T|3|2|2;T|3|2|3;T|3|2|4"},
{"FX 112","f",1,"P|4,4,4|0,1,0;P|3,3,3|0,1,0;A|1|0,0,0;E|2|1405|||;E|2|1406|||;E|2|1407|||;E|2|1408|||;E|2|1409|||;E|2|1410|||"},
{"FX 113","f",0,"P|21.709,1.905,7.053|0,0.952,0.001,0,0,-1,0,1,0,1,0,0;P|13.825,1,27.25|0,1.19,0;P|13.825,1,27.25|0,29.29,0,1,0,0,0,-1,0,0,0,-1;E|1|1411|||;E|1|1412|||;E|1|1413|||;E|1|1414|||;E|1|1415|||;E|2|1416|||;E|2|1411|||;E|2|1412|||;E|2|1417|||;E|2|1415|||"},
{"FX 114","f",8.011,"P|19.412,18.021,19.412|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|0,-8.59,0;E|0|1418|||;E|0|1419|||;E|0|1420|||;E|1|1421|||;E|0|1422|||;E|0|1423|||;E|0|1424|||"},
{"FX 115","f",0.823,"P|5.787,3.646,0.637|0,1,0,0,0,-1,0,1,0,1,0,0;E|0|1425|||;E|0|1426|||;E|0|1427|||"},
{"FX 116","f",0,"P|5.892,3.643,6.205|-0.037,5.481,0.007,0,0,1,0,1,0,-1,0,0;P|7.34,3.393,6.493|-0.027,5.307,-0.009,0,0,1,0,1,0,-1,0,0;P|10,1,11|0.064,0.5,0.003,0,0,1,0,1,0,-1,0,0;A|1|3.2,-0.1,0;A|1|0,-3.586,0;E|0|1428|||;E|0|1429|||;E|0|1430|||;E|2|1431|||;E|2|1432|||;E|2|1433|||;E|2|1434|||;E|3|1435|||;E|4|1436|||"},
{"FX 117","f",0,"P|18.323,16.41,5.017|-0.003,8.205,-0.003,0,0,1,0,1,0,-1,0,0;P|18.323,0.666,5.017|0.003,0.333,0.003,0,0,1,0,1,0,-1,0,0;E|0|1437|||;E|0|1438|||;E|0|1439|||;E|1|1440|||"},
{"FX 118","f",0.25,"P|1,1,1|0.025,1,0.025;P|2.5,2.5,2.5|-0.025,1,-0.025;A|0|0,0,0,0,1,0,-1,0,0,0,0,1;A|0|0,0,0;E|1|1441|||;E|1|1442|||;E|1|1443|||;E|1|1444|||;E|1|1445|||;E|1|1446|||;E|1|1447|||;E|1|1448|||;E|2|1449|||;E|2|1450|||;E|3|1451|||;E|3|1452|||;E|3|1453|||;E|3|1454|||;E|3|1455|||;E|3|1456|||"},
{"FX 119A","f",0.023,"P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.142,-0.719,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|1457|||;E|2|1458|||;E|2|1459|||;E|2|1460|||;E|2|1461|||;E|0|1462|||;E|1|1463|||;E|1|1464|||;E|1|1465|||;E|3|1466|||;E|3|1467|||;E|1|1468|||"},
{"FX 119B","f",0.023,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-0.191,-0.535,-0.5,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|1469|||;E|2|1470|||;E|2|1471|||;E|2|1472|||;E|0|1473|||;E|0|1474|||;E|1|1475|||;E|3|1476|||;E|3|1477|||;E|1|1478|||;E|1|1479|||;E|1|1480|||"},
{"FX 119C","f",0.023,"P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-0.001,-0.364,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|1481|||;E|0|1482|||;E|2|1483|||;E|2|1484|||;E|2|1485|||;E|2|1486|||;E|1|1487|||;E|1|1488|||;E|3|1489|||;E|3|1490|||;E|1|1491|||;E|1|1492|||"},
{"FX 120","f",0,"P|5.75,0.376,5.618|0,0.188,0,0,0,-1,0,1,0,1,0,0;A|0|0,-0.24,0;E|0|1493|||;E|1|1494|||;E|1|1495|||;E|1|1496|||;E|0|1497|||"},
{"FX 121","f",5.929,"P|4.432,13.857,5.601|2.048,1,0.065,0,0,-1,0,1,0,1,0,0;P|12.78,4.196,3.142|-5.353,1.118,-0.065,0,0,-1,0,1,0,1,0,0;P|4.432,13.857,5.601|-2.066,1,0.065,0,0,-1,0,1,0,1,0,0;P|12.78,4.196,3.142|5.371,1.118,-0.065,0,0,1,0,1,0,-1,0,0;A|0|0,-6.6,4.1;A|0|0,-6.6,0;A|1|-5,-7.159,0;A|1|5,-7.159,0;A|1|5,-7.159,-10.723;A|1|-5,-7.159,-10.723;E|0|1498|||;E|4|1499|||;E|4|1500|||;E|0|1501|||;E|5|1500|||;E|5|1499|||;E|0|1502|||;E|6|1503|||;E|1|1501|||;E|7|1503|||;E|1|1498|||;E|8|1503|||;E|1|1502|||;E|9|1503|||;E|2|1498|||;E|2|1501|||;E|2|1502|||;E|3|1501|||;E|3|1502|||;E|3|1498|||"},
{"FX 122","f",0,"P|2.75,0.25,15|3.625,0.248,0;P|1.25,0.25,15|-5.625,0.248,0;P|1.25,0.25,15|5.625,0.248,0;P|1.25,0.25,15|-6.875,0.248,0;P|1.25,0.25,15|6.875,0.248,0;P|5,0.433,1|0,0.248,0;P|3,0.495,15|0,0.248,0;P|2.75,0.25,15|-3.625,0.248,0;A|5|0,3.7,0,-0.8496,0,0.5275,0,1,0,-0.5275,0,-0.8496;A|5|0,0.6,0;E|0|1504|||;E|0|1505|||;E|1|1504|||;E|1|1505|||;E|2|1505|||;E|2|1504|||;E|3|1506|||;E|3|1505|||;E|4|1505|||;E|4|1504|||;E|9|1507|||;E|6|1505|||;E|6|1504|||;E|6|1508|||;E|7|1509|||;E|7|1505|||"},
{"FX 123","f",5.633,"P|10.968,13.266,10.541|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|4.01,-6.516,-3.813,0.7071,-0.7072,0,0,0,1,-0.7072,-0.7071,0;A|0|-2.02,6.5,-0.146,-1,0,0,0,0,1,0,1,0;A|0|-4.53,-6.516,3.667,-0.7071,0.7072,0,0,0,1,0.7072,0.7071,0;A|0|0.192,6.5,2.056,0.7071,0.7072,0,0,0,1,0.7072,-0.7071,0;A|0|-1.772,6.5,0.909,-0.7071,0.7072,0,0,0,1,0.7072,0.7071,0;A|0|2.949,-6.516,4.814,0.7071,0.7072,0,0,0,1,0.7072,-0.7071,0;A|0|-5.92,-6.516,-0.146,-1,0,0,0,0,1,0,1,0;A|0|1.5,6.5,0,1,0,0,0,0,1,0,-1,0;A|0|-0.712,6.5,-2.202,-0.7071,-0.7072,0,0,0,1,-0.7072,0.7071,0;A|0|1.252,6.5,-1.055,0.7071,-0.7072,0,0,0,1,-0.7072,-0.7071,0;A|0|5.4,-6.516,0,1,0,0,0,0,1,0,-1,0;A|0|-3.469,-6.516,-4.96,-0.7071,-0.7072,0,0,0,1,-0.7072,0.7071,0;E|0|1510|||;E|0|1511|||;B|2|7|185;B|4|6|185;B|5|3|185;B|8|11|185;B|9|12|185;B|10|1|185"},
{"FX 124","f",0.5,"P|3,3,3|0,1,0;A|0|0,0,0;L|0|3,15|0.57647,0.9098,1;E|1|1512|||;E|1|1513|||;E|1|1514|||;E|1|1515|||"},
{"FX 125","f",1,"P|4,4,4|0,1,0;P|3,3,3|0,1,0;A|1|0,0,0;E|2|1516|||;E|2|1517|||;E|2|1518|||;E|2|1519|||;E|2|1520|||;E|2|1521|||;E|2|1522|||;E|2|1523|||"},
{"FX 126","f",0.818,"P|6.955,1.495,7.77|0.026,0.748,-0.032;P|11,9,13|-0.026,3.682,0.032;E|0|1524|||;E|0|1525|||;E|1|1526|||"},
{"FX 127","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|0|1527|||;E|1|1528|||;E|0|1529|||"},
{"FX 128A","f",2.621,"P|5.87,7.896,8.363|0.056,1.511,-0.007,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,6.74,5.62|-0.056,1,0.007;E|0|1530|||;E|1|1531|||"},
{"FX 128B","f",1.173,"P|5.648,5.052,8.328|-0.059,1.572,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,4.14,5.62|0.059,1,0;E|0|1532|||;E|1|1533|||"},
{"FX 128C","f",0.145,"P|5.648,2.4,7.899|0,1.326,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.61,2.29,5.62|0,1,0;E|0|1534|||;E|1|1535|||"},
{"FX 129","f",3.674,"P|15.189,9.348,2.414|0,1,0,0,0,-1,0,1,0,1,0,0;E|0|1536|||;E|0|1537|||"},
{"FX 130","f",9.5,"P|5.5,21,6|0,1,0;E|0|1538|||"},
{"FX 131","f",0,"P|5,1,5|10.5,0.5,-14;P|5,1,5|10.5,0.5,-7;P|5,1,5|-3.5,0.5,-7;P|5,1,5|-3.5,0.5,-14;P|5,1,5|-10.5,0.5,-7;P|5,1,5|-10.5,0.5,-14;P|5,1,5|3.5,0.5,-14;P|5,1,5|3.5,0.5,-7;P|5,1,5|-10.5,0.5,14;P|5,1,5|3.5,0.5,14;P|5,1,5|-10.5,0.5,7;P|5,1,5|10.5,0.5,14;P|5,1,5|-10.5,0.5,0;P|5,1,5|-3.5,0.5,14;P|5,1,5|3.5,0.5,7;P|5,1,5|-3.5,0.5,7;P|5,1,5|-3.5,0.5,0;P|5,1,5|10.5,0.5,7;P|5,1,5|3.5,0.5,0;P|5,1,5|10.5,0.5,0;A|0|0,5,0;A|1|0,5,0;A|2|0,5,0;A|3|0,5,0;A|4|0,5,0;A|5|0,5,0;A|6|0,5,0;A|7|0,5,0;A|8|0,5,0;A|9|0,5,0;A|10|0,5,0;A|11|0,5,0;A|12|0,5,0;A|13|0,5,0;A|14|0,5,0;A|15|0,5,0;A|16|0,5,0;A|17|0,5,0;A|18|0,5,0;A|19|0,5,0;E|20|1539|||;E|21|1540|||;E|22|1541|||;E|23|1542|||;E|24|1543|||;E|25|1544|||;E|26|1545|||;E|27|1546|||;E|28|1547|||;E|29|1548|||;E|30|1549|||;E|31|1550|||;E|32|1551|||;E|33|1552|||;E|34|1553|||;E|35|1554|||;E|36|1555|||;E|37|1556|||;E|38|1557|||;E|39|1558|||"},
{"FX 132","f",2.885,"P|8.063,7.769,10.592|0,1,0;A|0|0,0,0;E|1|1559|||;E|0|1560|||"},
{"FX 133","f",0,"P|1,1,1|0,0.5,0,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.155,0.06,-2.825,-1,0,0,0,0,-1,0,-1,0;A|0|0.185,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,-0.05,-2.585,-1,0,0,0,0,-1,0,-1,0;A|0|0.265,-0.02,-3.385,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.08,2.385,0,0,1,-1,0,0,0,-1,0;A|0|0.265,0.06,-3.385,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.18,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|-0.055,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.425,-0.02,-2.495,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,0.09,-3.495,-1,0,0,0,0,-1,0,-1,0;A|0|0.125,0.06,-3.225,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,0.09,-2.585,-1,0,0,0,0,-1,0,-1,0;A|0|-0.055,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.185,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.125,-0.02,-3.225,-1,0,0,0,0,-1,0,-1,0;A|0|0.475,0.06,-3.665,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,-0.05,-3.495,-1,0,0,0,0,-1,0,-1,0;A|0|0.155,-0.02,-2.825,-1,0,0,0,0,-1,0,-1,0;A|0|0.475,-0.02,-3.665,-1,0,0,0,0,-1,0,-1,0;A|0|0.055,0.02,-3.915,-1,0,0,0,0,-1,0,-1,0;A|0|0.425,0.06,-2.495,-1,0,0,0,0,-1,0,-1,0;E|2|551|||;E|4|552|||;E|5|551|||;E|7|551|||;E|10|548|||;E|11|554|||;E|12|551|||;E|14|553|||;E|17|551|||;E|18|548|||;E|22|550|||;E|23|551|||;E|24|548|||;E|25|549|||;E|26|548|||;B|1|21|110;B|26|2|105;B|3|25|107;B|5|24|106;B|6|25|108;B|7|5|93;B|7|18|106;B|8|1|99;B|8|1|98;B|9|25|107;B|11|14|97;B|11|22|93;B|11|14|96;B|12|7|109;B|13|25|100;B|14|4|93;B|15|9|104;B|16|3|104;B|17|5|109;B|18|26|94;B|18|24|93;B|19|13|102;B|19|13|101;B|19|25|100;B|20|8|95;B|22|4|97;B|22|4|96;B|10|23|103;B|24|10|94;B|26|10|93"},
{"FX 134","f",0,"P|1,1,1|0,0.5,0,-1,0,0,0,0,-1,0,-1,0;A|0|0.125,-0.02,-3.225,-1,0,0,0,0,-1,0,-1,0;A|0|0.185,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.125,0.06,-3.225,-1,0,0,0,0,-1,0,-1,0;A|0|0.475,0.06,-3.665,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,0.09,-2.585,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.475,-0.02,-3.665,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,-0.05,-3.495,-1,0,0,0,0,-1,0,-1,0;A|0|0.425,0.06,-2.495,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,-0.12,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.055,0.02,-3.915,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,-0.05,-2.585,-1,0,0,0,0,-1,0,-1,0;A|0|0.185,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.18,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|0.155,-0.02,-2.825,-1,0,0,0,0,-1,0,-1,0;A|0|0.155,0.06,-2.825,-1,0,0,0,0,-1,0,-1,0;A|0|0.065,0.08,2.385,0,0,1,-1,0,0,0,-1,0;A|0|0.065,0.18,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|-0.055,0.01,-2.415,-1,0,0,0,0,-1,0,-1,0;A|0|-0.055,0.01,2.085,-1,0,0,0,0,-1,0,-1,0;A|0|0.265,0.06,-3.385,-1,0,0,0,0,-1,0,-1,0;A|0|0.265,-0.02,-3.385,-1,0,0,0,0,-1,0,-1,0;A|0|-0.375,0.09,-3.495,-1,0,0,0,0,-1,0,-1,0;A|0|0.425,-0.02,-2.495,-1,0,0,0,0,-1,0,-1,0;E|1|551|||;E|4|551|||;E|5|548|||;E|6|553|||;E|9|548|||;E|10|550|||;E|11|548|||;E|13|549|||;E|14|552|||;E|17|551|||;E|18|551|||;E|23|551|||;E|24|551|||;E|25|554|||;E|26|548|||;B|1|24|109;B|2|15|104;B|3|13|100;B|4|23|109;B|5|11|94;B|5|9|93;B|6|14|93;B|8|3|101;B|8|3|102;B|8|13|100;B|9|26|94;B|10|14|97;B|10|14|96;B|11|26|93;B|12|7|110;B|15|13|107;B|16|20|95;B|26|17|103;B|11|18|105;B|19|13|108;B|20|12|99;B|20|12|98;B|21|13|107;B|22|21|104;B|23|24|93;B|23|5|106;B|24|9|106;B|25|6|97;B|25|10|93;B|25|6|96"},
{"FX 135","f",1.694,"P|5.389,5.389,5.389|-0.026,1,-0.281;P|3.601,3.601,3.862|0.026,1.015,0.281;A|1|0,0,0;E|0|1561|||;E|0|1562|||;E|0|1563|||;E|0|1564|||;E|0|1565|||;E|2|1566|||;E|2|1567|||;E|2|1568|||"},
{"FX 136","f",0,"P|5.515,1.481,0.731|0,0.741,0,0,0,1,0,1,0,-1,0,0;E|0|1569|||;E|0|1570|||;E|0|1571|||"},
{"FX 137A","f",0.023,"P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,0,0;A|1|0.246,-1.72,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|1572|||;E|0|1573|||;E|2|1574|||;E|2|1575|||;E|0|1576|||;E|0|1577|||;E|0|1578|||;E|1|1579|||;E|3|1580|||;E|3|1581|||;E|3|1582|||;E|1|1583|||"},
{"FX 137B","f",0.023,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-0.182,-1.173,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|1584|||;E|2|1585|||;E|2|1586|||;E|0|1587|||;E|0|1588|||;E|1|1589|||;E|1|1590|||;E|1|1591|||;E|3|1592|||;E|3|1593|||;E|1|1594|||;E|1|1595|||"},
{"FX 137C","f",0.023,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.142,-0.99,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|1596|||;E|0|1597|||;E|0|1598|||;E|2|1599|||;E|2|1600|||;E|0|1601|||;E|0|1602|||;E|1|1603|||;E|3|1604|||;E|3|1605|||;E|3|1606|||;E|1|1607|||"},
{"FX 138","f",0.103,"P|17.254,2.206,14.551|0.001,1,-0.02,0,0,1,0,1,0,-1,0,0;P|13.825,1,17.27|-0.001,0.597,0.04;P|8.907,2.598,5.241|0.001,14.256,-0.02,0,0,1,0,1,0,-1,0,0;A|2|11.13,1.48,0,-1,0,0,0,0,-1,0,-1,0;A|2|0,5.22,0;A|2|-11.25,1.48,0,1,0,0,0,0,-1,0,1,0;E|1|1608|||;E|1|1609|||;E|1|1610|||;E|1|1611|||;E|3|1612|||;E|4|1613|||;E|5|1612|||"},
{"FX 139","f",0,"P|4,1,2|0,0.5,0;A|0|0,5.55,0;E|1|1614|||"},
{"FX 140","f",0,"P|9,1,9|0,0.5,0;A|0|0,3.4,0;E|1|1615|||;E|1|1616|||;E|1|1617|||;E|1|1618|||"},
{"FX 141","f",2.5,"P|7,7,7|0,1,0;P|5.2,5.2,5.2|0,1,0;A|1|0.257,-0.156,-0.27,-0.1661,0.952,-0.2571,0.0446,-0.2532,-0.9664,-0.9851,-0.1719,-0.0004;A|1|0,0,0;A|1|-0.289,-0.248,0.136,0.2929,-0.468,0.8338,0.8963,-0.1693,-0.4099,0.333,0.8673,0.3699;E|2|1619|||;E|2|1620|||;E|2|1621|||;E|2|1622|||;E|2|1623|||;E|2|1624|||;E|2|1625|||;E|2|1623|||;E|2|1625|||;E|2|1621|||;E|2|1624|||;E|2|1619|||;E|2|1622|||;E|2|1620|||;E|2|1625|||;E|2|1623|||;E|2|1620|||;E|2|1619|||;E|2|1622|||;E|2|1624|||;E|2|1621|||;E|3|1626|||;E|3|1627|||;E|3|1628|||;E|3|1629|||;E|3|1630|||;E|3|1631|||;E|4|1625|||;E|4|1623|||;E|4|1621|||;E|4|1622|||;E|4|1624|||;E|4|1619|||;E|4|1620|||;E|4|1622|||;E|4|1621|||;E|4|1623|||;E|4|1624|||;E|4|1625|||;E|4|1620|||;E|4|1619|||;E|4|1621|||;E|4|1622|||;E|4|1619|||;E|4|1620|||;E|4|1625|||;E|4|1624|||;E|4|1623|||"},
{"FX 142A","f",0.023,"P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.161,-2.039,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|0|0,-0.24,0;A|1|0,0,0;E|2|1632|||;E|2|1633|||;E|2|1634|||;E|3|1635|||;E|1|1636|||;E|1|1637|||;E|1|1638|||;E|4|1639|||;E|4|1640|||;E|4|1641|||;E|1|1642|||;E|1|1643|||"},
{"FX 142B","f",0.023,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-0.261,-0.098,0;A|0|-0.148,-1.36,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|1644|||;E|3|1645|||;E|3|1646|||;E|3|1647|||;E|1|1648|||;E|1|1649|||;E|1|1650|||;E|4|1651|||;E|4|1652|||;E|4|1653|||;E|1|1654|||;E|1|1655|||"},
{"FX 142C","f",0.023,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.093,-1.178,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,-0.139,0;E|0|1656|||;E|0|1657|||;E|0|1658|||;E|0|1659|||;E|2|1660|||;E|2|1661|||;E|2|1662|||;E|0|1663|||;E|3|1664|||;E|3|1665|||;E|3|1666|||;E|4|1667|||"},
{"FX 143","f",0,"P|3.005,0.183,3.005|0,0.092,0,0,0,1,0,1,0,-1,0,0;A|0|0,-0.255,0;E|1|1668|||;E|1|1669|||"},
{"FX 144","f",0,"P|4.157,0.806,4.174|0,0.403,0,0,0,1,0,1,0,-1,0,0;A|0|0,-0.385,0;E|1|1670|||;E|1|1671|||;E|1|1672|||;E|1|1673|||;E|0|1674|||"},
{"FX 145","f",0.701,"P|4.19,3.402,6.899|0,1,0,0,0,-1,0,1,0,1,0,0;E|0|1675|||;E|0|1676|||;E|0|1677|||;E|0|1678|||"},
{"FX 146","f",0,"P|0.88,0.88,0.88|0,0.44,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1679|||;E|1|1680|||;E|1|1681|||"},
{"FX 147","f",0,"P|0.88,0.88,0.88|0,0.44,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1682|||;E|1|1681|||;E|1|1683|||;E|1|1684|||;E|1|1685|||"},
{"FX 148","f",0,"P|0.88,0.88,0.88|0,0.44,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1686|||;E|1|1687|||;E|1|1688|||;E|1|1689|||;E|1|1690|||;E|1|1691|||"},
{"FX 149","f",0,"P|1.82,1.82,1.82|0,0.91,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1692|||;E|1|1693|||;E|1|1694|||;E|1|1695|||;E|1|1696|||;E|1|1697|||;E|1|1698|||;E|1|1699|||;E|1|1700|||;E|1|1701|||;E|1|1702|||;E|1|1703|||"},
{"FX 150","f",0,"P|6.987,1.921,6.987|0.008,1.853,0.001,0,0,1,0,1,0,-1,0,0;P|10.996,1.127,11.142|-0.008,0.564,-0.001,0,0,1,0,1,0,-1,0,0;A|0|0,2.623,0;A|1|0,-0.545,0;E|0|1704|||;E|0|1705|||;E|0|1706|||;E|2|1707|||;E|0|1708|||;E|0|1709|||;L|1|1,12|0.34902,0.44706,1;E|3|1710|||;E|3|1711|||;E|3|1712|||;E|3|1713|||;E|3|1714|||;E|3|1715|||;E|3|1716|||;E|3|1717|||;E|3|1718|||"},
{"FX 151","f",0,"P|21.82,1.81,7.451|-0.004,0.905,0.108,0,0,-1,0,1,0,1,0,0;P|13.825,1,27.25|0.004,37.545,-0.04,1,0,0,0,-1,0,0,0,-1;P|13.825,1,27.25|0.004,0.955,-0.04;P|8.646,20.79,8.204|-0.004,24.579,-0.028,0,0,-1,0,1,0,1,0,0;E|1|1719|||;E|1|1720|||;E|1|1721|||;E|1|1722|||;E|2|1720|||;E|2|1722|||;E|2|1721|||;E|2|1719|||;E|3|1723|||"},
{"FX 152","f",1.074,"P|5.31,4.148,5.31|0,1,0;A|0|0,7.064,0;A|0|-0.47,8.71,-0.15;A|0|0,-19.636,0;E|2|1724|||;E|2|1725|||;E|2|1726|||;E|2|1727|||;B|3|1|186;B|3|1|187;B|3|1|188"},
{"FX 153","f",2.952,"P|8.916,7.903,7.944|0,1,0;E|0|1728|||;E|0|1729|||;E|0|1730|||"},
{"FX 154","f",1,"P|4,4,4|0,1,0;P|2.8,2.8,2.8|0,1,0;A|1|0,0,0;E|2|1731|||;E|2|1732|||;E|2|1733|||;E|2|1734|||;E|2|1735|||;E|0|1736|||"},
{"FX 155","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1737|||;E|1|1738|||;E|1|1739|||;E|1|1740|||"},
{"FX 156","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|3.115,2.437,0;E|1|817|||"},
{"FX 157","f",0.609,"P|34.651,4.994,6.831|0.253,1.888,0.333,0,0,-1,0,1,0,1,0,0;P|16.115,1,38.02|-0.253,40.95,-0.333,1,0,0,0,-1,0,0,0,-1;P|16.115,1,38.02|-0.253,0.5,-0.333;P|34.629,3.139,6.467|0.253,17.191,0.333,0,0,-1,0,1,0,1,0,0;A|3|-14.19,-18.119,0;A|3|13.87,22.501,0;A|3|-14.19,22.501,0;A|3|13.87,-18.119,0;E|1|1741|||;E|1|1742|||;E|1|1743|||;E|1|1744|||;E|2|1745|||;E|2|1741|||;E|2|1744|||;E|2|1746|||;E|2|1747|||;E|2|1742|||;B|6|4|189;B|6|4|190;B|5|7|190;B|5|7|189"},
{"FX 158","f",1.195,"P|6.245,1.314,11.743|0.084,0.657,0;P|10,7,12|-0.084,2.305,0;E|0|1748|||;E|1|1749|||"},
{"FX 159","f",2.806,"P|0.001,0.748,1.224|-0.709,0.374,0;P|9,8,9|0.709,1.194,0,0,0,1,0,1,0,-1,0,0;A|0|0,0.3,0;E|2|1750|||;E|1|1751|||"},
{"FX 160","f",1.393,"P|1.707,2.158,1.707|-8.217,5.734,-0.33,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|3.699,2.313,3.985|6.767,9.143,-0.39,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|7.385,7.793,7.59|0.013,10.79,-0.409,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|14.613,18,14.5|-0.098,7.607,-0.488,-0.7071,0,-0.7071,0,1,0,0.7071,0,-0.7071;P|1.74,2.158,1.74|8.036,5.734,-0.479,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|3.699,2.313,3.98|-6.951,9.143,-0.429,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|2.842,3.642,2.842|8.036,1,-0.479,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|2.829,3.642,2.829|-8.217,1,-0.33,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|3.816,1.323,4.447|0.08,12.218,1.282,-0.7071,0,0.7071,0,1,0,-0.7071,0,-0.7071;P|1.5,1,1.997|0.553,11.036,2.051,-0.9848,-0.0395,-0.1691,0,0.9738,-0.2273,0.1736,-0.2239,-0.959;A|8|0.4,0,-1.9;A|8|-2,0,0.7;A|8|0.8,4.082,0.7;A|9|0.2,-5.13,3.651,1,0,0.0001,0,0.9659,0.2588,-0.0001,-0.2588,0.9659;A|9|0.2,-11.022,5.231,1,0,0,0,0.9659,0.2588,0,-0.2588,0.9659;E|0|1752|||;E|1|1752|||;E|2|1753|||;E|2|1754|||;E|3|1755|||;E|4|1752|||;E|5|1752|||;E|6|1756|||;E|6|1757|||;E|6|1752|||;E|7|1756|||;E|7|1757|||;E|7|1752|||;E|10|1758|||;E|11|1758|||;E|12|1759|||;E|14|1760|||;E|14|1761|||;E|14|1762|||;E|14|1763|||;E|14|1764|||;E|14|1765|||;B|13|14|191;B|13|14|192;B|13|14|193;B|13|14|194;B|13|14|195;B|13|14|196"},
{"FX 161","f",4.955,"P|2.375,2.742,9.421|0,5.029,-0.024,-1,0,0,0,1,0,0,0,-1;P|1.916,11.91,8.096|0,1,0.024,-1,0,0,0,1,0,0,0,-1;A|0|0,2.09,3.45;A|0|-0.994,-3.46,0.248,0,0,1,0,1,0,-1,0,0;A|0|1.051,-8.7,0.225,-0.0175,0,-0.9998,0,1,0,0.9998,0,-0.0175;A|0|1.006,-6.48,0.248,0,0,1,0,1,0,-1,0,0;A|0|-0.994,-4.57,0.248,0,0,1,0,1,0,-1,0,0;A|0|0,4.04,-3.89;A|0|-1.08,-8.75,0.248,0,0,1,0,1,0,-1,0,0;A|0|1.006,-5.58,0.248,0,0,1,0,1,0,-1,0,0;A|0|0,1.76,-3.58;A|0|-0.974,-5.58,0.248,0,0,1,0,1,0,-1,0,0;A|0|0.986,-4.57,0.248,0,0,1,0,1,0,-1,0,0;A|0|0,-8.81,-0.812;A|0|0,4.37,3.97;A|0|-0.974,-6.48,0.248,0,0,1,0,1,0,-1,0,0;A|0|0.003,-8.76,1.267,-0.9998,0,0.0174,0,1,0,-0.0174,0,-0.9998;A|0|0.986,-3.46,0.248,0,0,1,0,1,0,-1,0,0;E|3|1766|||;E|4|1767|||;E|5|1767|||;E|6|1768|||;E|8|1767|||;E|9|1769|||;E|11|1769|||;E|12|1768|||;E|13|1767|||;E|15|1767|||;E|16|1767|||;E|17|1766|||;E|1|1770|||;E|1|1771|||;E|1|1772|||;E|1|1773|||;E|1|1774|||;E|1|1775|||;E|1|1776|||;E|1|1777|||;E|1|1778|||;E|1|1779|||;B|2|14|197;B|2|14|198;B|2|14|199;B|2|14|200;B|2|14|201;B|2|14|202;B|10|7|201;B|10|7|202;B|10|7|197;B|10|7|198;B|10|7|199;B|10|7|200"},
{"FX 162","f",0,"P|0.409,1.436,5.115|-0.162,3.357,0.005,0,0,-1,0,1,0,1,0,0;P|4.64,0.28,0.12|-0.145,3.361,0.009;P|4.64,0.28,0.12|-0.145,2.841,0.009;P|4.64,0.28,0.12|-0.145,3.871,0.009;P|12.1,0.01,3.18|-0.155,0.005,-0.051;P|1.343,3.356,7.698|0.751,6.033,0.019,0,0,-1,0,1,0,1,0,0;A|1|-2.32,0,0;A|1|2.335,0,0;A|2|2.335,0,0;A|2|-2.32,0,0;A|3|-2.32,0,0;A|3|2.335,0,0;A|5|-0.6,-1.532,-3.78;A|5|0.58,1.658,3.76;E|4|1780|||;E|12|1781|||;E|13|1781|||;B|7|6|203;B|8|9|204;B|11|10|205"},
{"FX 163","f",0,"P|4.427,1.895,4.427|0,0.948,0,0,0,-1,0,1,0,1,0,0;P|4.12,0.046,4.12|0,0.494,0,0,0,-1,0,1,0,1,0,0;A|1|0,-0.459,0;E|0|1782|||;E|0|1783|||;E|0|1784|||;E|2|1785|||;E|2|1786|||;E|2|1787|||;E|2|1788|||"},
{"FX 164","f",0,"P|0.7,0.7,0.7|0,0.35,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|1789|||;E|1|1790|||;E|1|1791|||;E|1|1792|||;E|1|1793|||;E|1|1794|||;E|1|1795|||;E|1|1796|||;E|1|1797|||;E|1|1798|||;E|1|1799|||"},
{"FX 165","f",1.146,"P|1.811,13.886,1.811|-0.022,6.161,0.023,0,0,-1,0,1,0,1,0,0;P|27.455,2.694,7.163|-0.022,4.554,-0.005,0,0,-1,0,1,0,1,0,0;P|13.588,0.843,32.058|0.033,0.422,-0.006;P|13.588,0.843,32.058|0.033,34.528,-0.006,1,0,0,0,-1,0,0,0,-1;P|26.406,29.888,12.653|-0.022,13.798,-0.005,0,0,-1,0,1,0,1,0,0;A|0|0.08,-7.209,0;A|0|0,6.77,0;A|0|0.08,9.011,0;A|1|-9.7,-5.219,0;A|1|10.43,-5.219,0;A|1|10.43,29.132,0;A|1|-9.7,29.132,0;E|6|1800|||;E|2|1193|||;E|2|1190|||;E|2|1191|||;E|2|1192|||;E|3|1801|||;E|3|1802|||;E|3|1802|||;E|3|1803|||;E|4|1804|||;E|4|1805|||;E|4|1806|||;E|4|1807|||;B|7|5|206;B|7|5|207;B|11|8|208;B|11|8|209;B|11|8|210;B|10|9|210;B|10|9|208;B|10|9|209"},
{"FX 166","f",13.5,"P|8,29,8|0,1,0;P|3.514,1.883,3.514|0,11.995,0;A|1|0,-24.586,0;A|1|0,2.114,0;E|0|1808|||;B|2|3|211;B|2|3|212;B|2|3|213"},
{"FX 167","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1809|||;E|1|1810|||;E|1|1811|||"},
{"FX 168","f",0,"P|8.625,0.859,15.831|0,0.43,0;P|6.889,5.671,13.494|0,4.238,0;E|0|1812|||;E|0|1813|||;E|1|1814|||"},
{"FX 169","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1815|||;E|1|1816|||;E|1|1817|||;E|1|1818|||;E|1|1819|||;E|1|1820|||;E|1|1821|||;E|1|1822|||;E|1|1823|||;E|1|1824|||;E|1|1816|||"},
{"FX 170","f",0.596,"P|3.191,3.191,3.191|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|0,-13.404,0;A|0|0,0,0;E|1|1825|||;E|1|1826|||;E|1|1827|||;E|1|1828|||;E|1|1829|||;E|1|1830|||;E|1|1831|||;E|1|1832|||;E|1|1833|||;E|1|1834|||;E|2|1835|||;E|2|1836|||;E|2|1837|||;E|2|1838|||"},
{"FX 172","f",0,"P|5.515,1.481,0.731|0,0.741,0,0,0,1,0,1,0,-1,0,0;E|0|1839|||;E|0|1840|||;E|0|1841|||"},
{"FX 173","f",2.071,"P|6.142,6.142,6.142|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|0,3.164,0;A|0|0,0,0;E|0|1842|||;E|1|1843|||;E|0|1844|||;E|0|1845|||;E|2|1846|||"},
{"FX 174","f",2.009,"P|7.156,6.018,7.219|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|0|1847|||;E|0|1848|||;E|0|1849|||;E|1|1850|||;E|1|1851|||;E|1|1852|||;E|0|1853|||"},
{"FX 175","f",3.385,"P|9.674,8.77,9.652|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|0,-4,0;A|0|0,5.5,0,-0.9291,0,0.3699,0,1,0,-0.3699,0,-0.9291;A|0|0,0,0;E|0|1854|||;E|1|1855|||;E|0|1856|||;E|2|1857|||;E|2|1858|||;E|2|1859|||;E|2|1860|||;E|2|1859|||;E|2|1860|||;E|2|1857|||;E|2|1858|||;E|3|1861|||;E|3|1862|||;E|0|1863|||;E|0|1864|||;E|0|1865|||"},
{"FX 176","f",0.6,"P|0.7,0.7,0.7|0,1.02,0.015;P|3.2,3.2,3.2|0,1,-0.015;A|0|0,0,0;E|1|1866|||;E|0|1867|||;E|2|1868|||;E|2|1869|||;E|2|1870|||;E|2|1871|||;E|0|1872|||"},
{"FX 177","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1873|||;E|1|1874|||;E|1|1875|||;E|1|1876|||;E|1|1877|||;E|1|1878|||;E|1|1879|||"},
{"FX 178","f",1,"P|4,4,4|0,1,0;P|3.2,3.2,3.2|0,1,0;A|1|0,0,0,-0.6707,0,0.7417,0,1,0,-0.7417,0,-0.6707;E|2|1880|||;E|2|1881|||;E|2|1882|||;E|2|1883|||;E|2|1884|||;E|2|1885|||;E|2|1886|||;E|2|1887|||;E|2|1888|||;E|2|1889|||;E|2|1885|||;E|2|1886|||;E|2|1887|||"},
{"FX 179","f",1.5,"P|5,5,5|0,1,0;A|0|0,0.1,0;E|0|1890|||;E|1|1891|||;E|1|1892|||;E|1|1893|||;E|1|1894|||;E|1|1895|||;E|1|1896|||;E|1|1897|||;E|1|1898|||;E|1|1899|||;E|1|1900|||;E|1|1901|||;E|0|1902|||;E|0|1903|||"},
{"FX 180","f",2.746,"P|16.992,7.493,16.593|0,1,0,0,0,1,0,1,0,-1,0,0;E|0|1904|||;E|0|1905|||;E|0|1906|||;E|0|1907|||"},
{"FX 181","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|0|1908|||;E|0|1909|||;E|1|1910|||;E|1|1911|||;E|1|1912|||;E|1|1913|||;E|1|1914|||;E|0|1915|||;E|0|1916|||;E|0|1917|||"},
{"FX 182","f",5.435,"P|14.342,12.87,14.161|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|0,-6.3,0;E|1|1918|||;E|0|1919|||;E|0|1920|||;E|0|1921|||"},
{"FX 183","f",0,"P|11,24,30|0,12.007,-0.135;P|29.409,1.027,9.725|0,0.513,-0.135,0,0,-1,0,1,0,1,0,0;P|13.825,1,29.24|0,1.077,0.27;E|0|1922|||;E|2|1923|||;E|2|1924|||;E|2|1925|||;E|2|1610|||"},
{"FX 184","f",1.334,"P|8.358,4.91,12.515|0,1.128,0,-1,0.0015,0,0.0015,1,0.0001,0,0.0001,-1;P|7.563,1.471,11.325|0,0.736,0,-1,0.0015,0,0.0015,1,0.0001,0,0.0001,-1;E|0|1926|||;E|0|1927|||;E|1|1928|||;E|1|1929|||"},
{"FX 185","f",1,"P|4,4,4|0,1,0;A|0|0,0,0;E|1|1930|||;E|1|1931|||;E|1|1932|||;E|1|1933|||;E|1|1934|||;E|1|1935|||;E|1|1936|||;E|1|1937|||;E|1|1938|||;E|1|1939|||;E|1|1940|||"},
{"FX 186","f",5.584,"P|12.762,13.148,13.28|0,1,0,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;A|0|0,0,0;A|0|0,-8.56,0;A|0|0,7.44,0;E|0|1941|||;E|1|1942|||;T|2|3|5;T|2|3|6;T|2|3|7;T|2|3|8"},
{"FX 187","f",0,"P|5.402,0.412,5.198|0,0.79,0,0,0,-1,0,1,0,1,0,0;P|5.811,0.584,5.811|0,0.292,0,0,0,-1,0,1,0,1,0,0;A|1|0,-0.27,0;E|0|1943|||;E|0|1944|||;E|2|1945|||;E|2|1946|||;E|2|1947|||;E|2|1948|||"},
{"FX 188","f",0,"P|4.112,1.028,2.056|0,0.514,0;A|0|-2.776,9.561,0.206;A|0|5.963,9.561,-6.169;A|0|5.963,9.561,5.86;A|0|2.57,17.786,0;B|2|4|214;B|1|3|214;B|3|4|214;B|1|2|214;B|1|4|214;B|2|3|214"},
{"FX 190","f",0.131,"P|9.205,2.263,8.561|0.403,1,0.018,0,0,-1,0,1,0,1,0,0;P|9.505,0.04,8.594|0.953,0.48,-0.097;P|5.458,5.308,0.507|4.97,3.719,0.044,0,0,-1,0,1,0,1,0,0;P|6.318,2.659,8.408|-7.336,7.992,0.018,0,0,-1,0,1,0,1,0,0;P|9,8,9|1.011,4.208,0.018,0,0,1,0,1,0,-1,0,0;A|2|0,0.14,0,1,0,0,0,0,1,0,-1,0;E|1|1949|||;E|5|1950|||;E|5|1951|||;E|5|1952|||;E|5|1953|||;E|5|1954|||;E|5|1955|||;E|5|1956|||;E|3|1957|||;E|3|1958|||;E|3|1959|||;E|3|1960|||;E|3|1961|||;E|4|1962|||;E|4|1963|||;E|4|1964|||;E|4|1965|||;E|4|1966|||;E|4|1967|||;E|4|1968|||;E|4|696|||;E|4|1969|||"},
{"FX 191","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1970|||;E|1|1971|||;E|1|1972|||;E|1|1973|||;E|1|1974|||"},
{"FX 192","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|1975|||;E|1|1976|||;E|1|1977|||;E|1|1978|||;E|1|1979|||;E|1|1980|||;E|1|1981|||;E|1|1982|||;E|1|1983|||;E|1|1984|||;E|1|1985|||"},
{"FX 193","f",0,"P|2.863,0.076,2.863|0,0.794,0,0,0,1,0,1,0,-1,0,0;P|5.096,0.322,7.637|0,0.161,0,0,0,1,0,1,0,-1,0,0;A|1|0,-0.459,0;E|0|1986|||;E|0|1987|||;E|0|1988|||;E|0|1989|||;E|2|1990|||;E|2|1991|||;E|2|1992|||;E|2|1993|||"},
{"FX 194","f",7.603,"P|17.51,17.177,19.103|0,1,0,1,0.0001,0,-0.0001,1,0.0015,0,-0.0015,1;E|0|1994|||;E|0|1995|||;E|0|1996|||;E|0|1997|||;E|0|1998|||;E|0|1999|||;E|0|2000|||"},
{"FX 195","f",0.005,"P|7.82,1,6.92|0,0.5,0,1,-0.0007,0,0.0007,1,0.0007,0,-0.0007,1;A|0|0,0,0;E|0|2001|||;E|1|2002|||;E|1|2003|||;E|1|2004|||;E|1|2005|||;E|1|2006|||;E|1|2007|||;E|1|2008|||;E|1|2009|||"},
{"FX 196","f",0.199,"P|3.325,8.365,15.988|-8.617,21.593,-0.131,0,0,-1,0,1,0,1,0,0;P|6.696,5.507,10.98|-8.617,16.737,-0.131,0,0,-1,0,1,0,1,0,0;P|3.866,3.066,3.307|-8.634,10.031,-0.147,0,0,-1,0,1,0,1,0,0;P|4.947,11.792,12.868|-8.617,7.669,-0.131,0,0,-1,0,1,0,1,0,0;P|7.732,1.937,12.529|-8.617,13.499,-0.131,0,0,-1,0,1,0,1,0,0;P|8.045,2.398,14.628|-8.617,1,-0.131,0,0,-1,0,1,0,1,0,0;P|4.943,4.545,5.045|12.929,6.644,0.2;P|3.484,3.045,3.847|12.929,10.938,0.2;P|2.259,2.045,2.473|12.929,13.983,0.2;P|7.43,3.96,7.43|12.929,1.781,0.2;A|1|0,-1.5,5.1;A|1|0,-16.936,5.1;A|1|0,-1.5,-4.8;A|1|0,-16.903,0;A|1|0,-16.936,-4.8;A|9|0,-2.2,0;E|0|2010|||;E|0|2011|||;E|1|2010|||;E|13|2012|||;E|13|2013|||;E|13|2014|||;E|13|2015|||;E|2|2010|||;E|2|2011|||;E|3|2010|||;E|3|2011|||;E|4|2010|||;E|4|2011|||;E|5|2010|||;E|5|2010|||;E|6|2016|||;E|6|2017|||;E|7|2018|||;E|7|2016|||;E|7|2019|||;E|8|2016|||;E|9|2019|||;E|9|2020|||;E|9|2016|||;B|10|11|215;B|12|14|215"},
{"FX 197A","f",0.008,"P|0.761,1.522,0.761|0,4.731,0,0,0,1,0,1,0,-1,0,0;P|2.944,0.973,2.944|0,0.486,0,0,0,1,0,1,0,-1,0,0;P|4,6.5,4|0,3.259,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;A|0|0,4.46,0;A|1|0,-0.456,0;E|3|2021|||;E|3|2022|||;E|3|2023|||;E|3|2024|||;E|3|2025|||;E|5|2026|||;E|5|2027|||;E|5|2028|||;E|2|2029|||;B|3|5|216;B|3|5|217;B|3|5|218;B|3|4|219;B|3|4|220;B|3|4|221"},
{"FX 197B","f",0,"P|4,6,4|0,3.008,0,0,0,1,0,1,0,-1,0,0;P|3.233,0.581,3.233|0,0.29,0,0,0,1,0,1,0,-1,0,0;P|0.803,1.649,0.803|0,4.037,0,0,0,1,0,1,0,-1,0,0;A|1|0,-0.193,0;A|2|0,4.46,0;A|2|0,0,0;E|0|2030|||;E|1|2031|||;E|3|2032|||;E|5|2033|||;E|5|2034|||;E|5|2035|||;B|5|4|222;B|5|4|223;B|5|3|224;B|5|3|225"},
{"FX 197C","f",0,"P|0.66,1.356,0.66|0,2.391,0,0,0,1,0,1,0,-1,0,0;P|2.904,0.914,2.904|0,0.457,0,0,0,1,0,1,0,-1,0,0;P|4,4.5,4|0,2.252,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;E|3|2036|||;E|1|2037|||;E|2|2038|||"},
{"FX 197D","f",0.192,"P|0.686,1.408,0.686|0,2.591,0,0,0,1,0,1,0,-1,0,0;P|2.905,1.156,3.427|0,0.578,0,0,0,1,0,1,0,-1,0,0;P|4,4.5,4|0,2.067,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;E|3|2039|||;E|3|2040|||;E|1|2037|||;E|2|2041|||"},
{"FX 198","f",1.069,"P|4.039,0.25,4.782|0.022,1.192,0.001,0,0,1,0,1,0,-1,0,0;P|3.76,0.1,0.12|-0.692,0.096,-0.94,-0.8192,-0.5736,0,0.5736,-0.8192,0,0,0,1;P|3.76,0.1,0.12|-0.722,0.109,1.88,-0.8192,-0.5736,0,0.5736,-0.8192,0,0,0,1;P|3.76,0.1,0.12|-0.697,0.09,0,-0.8192,-0.5736,0,0.5736,-0.8192,0,0,0,1;P|3.76,0.1,0.12|-0.717,0.115,0.94,-0.8192,-0.5736,0,0.5736,-0.8192,0,0,0,1;P|3.76,0.1,0.12|0.692,0.05,-0.94,0.8192,-0.5736,0,0.5736,0.8192,0,0,0,1;P|3.76,0.1,0.12|0.718,0.067,0.94,0.8192,-0.5736,0,0.5736,0.8192,0,0,0,1;P|3.76,0.1,0.12|0.715,0.072,-1.88,0.8192,-0.5736,0,0.5736,0.8192,0,0,0,1;P|3.76,0.1,0.12|0.688,0.057,0,0.8192,-0.5736,0,0.5736,0.8192,0,0,0,1;P|3.76,0.1,0.12|-0.721,0.11,-1.88,-0.8192,-0.5736,0,0.5736,-0.8192,0,0,0,1;P|3.76,0.1,0.12|0.714,0.074,1.88,0.8192,-0.5736,0,0.5736,0.8192,0,0,0,1;A|0|-1.88,-0.069,2.21,0,1,0,0.6428,0,0.7661,0.7661,0,-0.6428;A|0|-0.95,-0.069,2.21,0,1,0,0.6428,0,0.7661,0.7661,0,-0.6428;A|0|1.91,-0.08,-2.19,0,1,0,0.5736,0,-0.8192,-0.8192,0,-0.5736;A|0|1.91,-0.069,2.21,0,1,0,0.6428,0,0.7661,0.7661,0,-0.6428;A|0|-1.88,-0.08,-2.19,0,1,0,0.5736,0,-0.8192,-0.8192,0,-0.5736;A|0|0.95,-0.08,-2.19,0,1,0,0.5736,0,-0.8192,-0.8192,0,-0.5736;A|1|1.893,0,0;A|1|-1.88,0,0;A|0|0.95,-0.069,2.21,0,1,0,0.6428,0,0.7661,0.7661,0,-0.6428;A|0|-0.95,-0.08,-2.19,0,1,0,0.5736,0,-0.8192,-0.8192,0,-0.5736;A|0|-0.01,-0.08,-2.19,0,1,0,0.5736,0,-0.8192,-0.8192,0,-0.5736;A|0|-0.01,-0.069,2.21,0,1,0,0.6428,0,0.7661,0.7661,0,-0.6428;A|2|-1.88,0,0;A|2|1.893,0,0;A|3|1.893,0,0;A|3|-1.88,0,0;A|4|1.893,0,0;A|4|-1.88,0,0;A|5|1.893,0,0;A|5|-1.88,0,0;A|6|-1.88,0,0;A|6|1.893,0,0;A|7|-1.88,0,0;A|7|1.893,0,0;A|8|-1.88,0,0;A|8|1.893,0,0;A|9|-1.88,0,0;A|9|1.893,0,0;A|10|1.893,0,0;A|10|-1.88,0,0;E|11|2042|||;E|12|2042|||;E|13|2042|||;E|14|2042|||;E|15|2042|||;E|16|2042|||;E|19|2042|||;E|20|2042|||;E|21|2042|||;E|22|2042|||;B|17|18|226;B|24|23|226;B|25|26|226;B|27|28|226;B|29|30|226;B|32|31|226;B|34|33|226;B|36|35|226;B|38|37|226;B|39|40|226"},
{"FX 199","f",3.036,"P|9.106,8.072,8.113|0,1,0;E|0|2043|||;E|0|2044|||;E|0|2045|||;E|0|2046|||"},
{"FX 200","f",0.694,"P|9.276,3.387,7.94|0,1,0;E|0|2047|||;E|0|2048|||;E|0|2049|||;E|0|2050|||"},
{"FX 201","f",0.637,"P|8.965,3.273,7.673|0,1,0;E|0|2051|||;E|0|2052|||;E|0|2053|||;E|0|2054|||"},
{"FX 202","f",1.579,"P|8.965,5.158,7.673|0,1,0;E|0|2051|||;E|0|2053|||;E|0|2054|||;E|0|2052|||"},
{"FX 203","f",1.669,"P|9.276,5.337,7.94|0,1,0;E|0|2046|||;E|0|2044|||;E|0|2045|||;E|0|2043|||"},
{"FX 204","f",2.901,"P|8.801,7.801,7.841|0,1,0;E|0|2052|||;E|0|2055|||;E|0|2056|||;E|0|2057|||"},
{"FX 205","f",2.952,"P|8.916,7.903,7.944|0,1,0;E|0|2058|||;E|0|2059|||;E|0|2060|||;E|0|2061|||;E|0|2062|||"},
{"FX 206","f",0,"P|3.548,0.343,3.548|0,0.172,0,-1,0,0,0,1,0,0,0,-1;A|0|0,-0.38,0;E|1|2063|||;E|1|2064|||;E|1|2065|||;E|1|2066|||;E|1|2067|||;E|1|2068|||"},
{"FX 207A","f",0.022,"P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,0.01,0;E|2|2069|||;E|2|2070|||;E|2|2071|||;E|2|2072|||;E|2|2073|||;E|1|2074|||;E|1|2075|||;E|3|2076|||;E|3|2077|||;E|3|2078|||;E|1|2079|||;E|1|2080|||;E|1|2081|||"},
{"FX 207B","f",0.022,"P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0.008,0;A|1|-0.26,0,-0.32;E|0|2082|||;E|0|2083|||;E|2|2084|||;E|2|2085|||;E|2|2086|||;E|0|2087|||;E|0|2088|||;E|0|2089|||;E|3|2090|||;E|3|2091|||;E|3|2092|||;E|3|2093|||;E|3|2094|||"},
{"FX 207C","f",0.022,"P|4.406,3.477,5.277|0.101,1.956,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,0.006,0;E|2|2095|||;E|2|2096|||;E|2|2097|||;E|2|2098|||;E|2|2099|||;E|1|2100|||;E|3|2101|||;E|3|2102|||;E|3|2103|||;E|1|2104|||;E|1|2105|||;E|1|2106|||;E|1|2107|||"},
{"FX 208","f",0.75,"P|3.5,3.5,3.5|0,1,0;P|2.7,2.7,2.7|0,1,0;A|1|0,0,0;A|1|0,0,0;E|2|2108|||;E|3|2109|||;E|3|2110|||;E|3|2111|||;E|3|2112|||;E|3|2113|||;E|3|2114|||;E|3|2115|||;E|3|2116|||;E|3|2117|||;E|3|2118|||;E|3|2119|||;E|3|2120|||;E|3|2121|||;E|3|2122|||;E|0|2123|||"},
{"FX 209A","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;E|0|2124|||;E|0|2125|||;E|1|2126|||;E|1|2127|||;E|0|2128|||;E|0|2129|||"},
{"FX 209B","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;E|0|2130|||;E|0|2131|||;E|0|2132|||;E|1|2133|||;E|1|2134|||;E|0|2135|||"},
{"FX 209C","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;E|0|2136|||;E|0|2137|||;E|0|2138|||;E|0|2139|||;E|1|2140|||;E|1|2141|||"},
{"FX 210","f",0.044,"P|21.513,2.089,5.832|0,1,-0.128,0,0,-1,0,1,0,1,0,0;P|16.115,1,26.77|0,42.367,0.416,1,0,0,0,-1,0,0,0,-1;P|16.115,1,27.53|0,1.917,0.096;P|1.959,24.964,1.959|0,12.501,-0.128,0,0,-1,0,1,0,1,0,0;P|21.914,41.123,6.238|0,20.517,-0.128,0,0,-1,0,1,0,1,0,0;P|9,44.3,23|0,22.187,-0.129;A|3|-0.1,12.402,0;A|3|-0.1,-12.659,0;A|3|0,12.38,0;A|4|-7.86,21.732,0;A|4|-7.86,-19.509,0;A|4|7.79,-19.509,0;A|4|7.79,21.732,0;E|1|2142|||;E|1|2143|||;E|1|2144|||;E|1|2145|||;E|2|2146|||;E|2|2147|||;E|2|2148|||;E|2|2149|||;E|2|2150|||;E|2|2151|||;E|8|2152|||;E|5|2153|||;E|5|2154|||;B|6|7|227;B|6|7|228;B|9|10|229;B|9|10|230;B|9|10|231;B|12|11|230;B|12|11|229;B|12|11|231"},
{"FX 211A","f",0.023,"P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,-0.28,0;A|1|0,0,0;E|0|2155|||;E|2|2156|||;E|2|2157|||;E|2|2158|||;E|0|2159|||;E|0|2160|||;E|0|2161|||;E|0|2162|||;E|1|2163|||;E|1|2164|||;E|3|2165|||;E|3|2166|||"},
{"FX 211B","f",0.023,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,-0.13;A|1|0,-0.203,0;E|2|2167|||;E|2|2168|||;E|0|2169|||;E|0|2170|||;E|1|2171|||;E|1|2172|||;E|1|2173|||;E|1|2174|||;E|3|2175|||;E|3|2176|||;E|3|2177|||;E|1|2178|||"},
{"FX 211C","f",0.023,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.166,0;A|1|0,0,0;E|2|2179|||;E|2|2180|||;E|2|2181|||;E|0|2182|||;E|0|2183|||;E|0|2184|||;E|0|2185|||;E|0|2186|||;E|1|2187|||;E|1|2188|||;E|3|2189|||;E|3|2190|||"},
{"FX 212","f",1.357,"P|18.139,4.714,18.061|0,1,-0.001,0,0,1,0,1,0,-1,0,0;P|12.195,15.837,12.161|0,7.626,0.001,0,0,1,0,1,0,-1,0,0;E|0|2191|||;E|0|2192|||;E|0|2193|||;E|0|2194|||;E|1|1806|||;E|1|1807|||;E|1|1804|||;E|1|1805|||"},
{"FX 213","f",2,"P|6,6,6|0,1,0;P|4.792,4.792,4.792|0,1,0;A|0|0,0,0;A|1|0,0,0;E|2|2195|||;E|2|2196|||;E|2|2197|||;E|2|2198|||;E|2|2199|||;E|2|2200|||;E|2|2201|||;E|2|2202|||;E|2|2203|||;E|3|2204|||;E|3|2205|||;E|3|2206|||;E|3|2207|||"},
{"FX 214","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|2208|||"},
{"FX 215","f",0,"P|7.636,1.245,7.379|0,0.623,0,0,0,1,0,1,0,-1,0,0;A|0|0,-0.575,0;E|0|2209|||;E|0|2210|||;E|0|2211|||;E|1|2212|||;E|1|2213|||;E|1|2214|||;E|1|2215|||"},
{"FX 216","f",1.023,"P|0.553,4.045,0.553|0,1,3.65;P|0.278,1.279,3.147|0,2.109,3.65;P|0.553,4.045,0.553|0,1,-1.15;P|0.553,4.045,0.553|0,1,-6.15;A|0|0,1.96,0;A|0|0,-2.02,0;A|2|0,1.96,0;A|2|0,-2.02,0;E|0|2216|||;E|0|2217|||;E|0|2218|||;E|0|2219|||;E|1|2219|||;E|1|2217|||;E|2|2220|||;E|6|2221|||;E|2|2222|||;E|3|2223|||;B|5|4|232;B|7|6|233"},
{"FX 217","f",0,"P|1.493,1.493,1.493|0,0.747,0,-1,0,0,0,1,0,0,0,-1;A|0|0,0,0;E|1|2224|||;E|1|2225|||;E|1|2226|||;E|1|2227|||;E|1|2228|||;E|1|2229|||;E|1|2230|||;E|1|2231|||"},
{"FX 218","f",0,"P|9,1,9|0,0.5,0;A|0|0,3.4,0;E|1|2232|||;E|1|2233|||;E|1|2234|||"},
{"FX 219A","f",0.022,"P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.34,0,-0.14;A|1|0,0.01,0;E|0|2235|||;E|2|2236|||;E|2|2237|||;E|2|2238|||;E|2|2239|||;E|1|2240|||;E|1|2241|||;E|1|2242|||;E|3|2243|||;E|3|2244|||;E|1|2245|||"},
{"FX 219B","f",0.022,"P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0.007,0;A|1|-0.251,-0.47,-0.349;E|0|2246|||;E|0|2247|||;E|0|2248|||;E|0|2249|||;E|2|2250|||;E|2|2251|||;E|3|2252|||;E|3|2253|||;E|3|2254|||;E|3|2255|||;E|1|2256|||"},
{"FX 219C","f",0.022,"P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.052,-0.13,-0.075;A|1|0,0.005,0;E|0|2257|||;E|2|2258|||;E|2|2259|||;E|2|2260|||;E|2|2261|||;E|1|2262|||;E|1|2263|||;E|1|2264|||;E|3|2265|||;E|3|2266|||;E|1|2267|||"},
{"FX 220","f",0.676,"P|22.808,26.182,7.055|0.005,12.446,0.029,0,0,-1,0,1,0,1,0,0;P|13.588,0.843,32.058|-0.01,0.422,0.028;P|13.588,0.843,32.058|-0.01,34.528,0.028,1,0,0,0,-1,0,0,0,-1;P|22.808,26.182,7.055|0.005,12.446,0.029,0,0,-1,0,1,0,1,0,0;P|7.192,6.729,7.194|0.005,21.793,-0.057,0,0,-1,0,1,0,1,0,0;P|1.142,19.494,1.142|0.005,9.071,-0.057,0,0,-1,0,1,0,1,0,0;A|4|8.87,-23.149,0;A|4|8.87,7.751,0;A|4|-8.44,-23.149,0;A|4|-8.44,7.751,0;A|5|0,9.25,0;A|5|-0.1,-9.779,0;A|5|-0.1,9.011,0;E|1|2268|||;E|1|2269|||;E|1|2270|||;E|1|2271|||;E|2|2272|||;E|2|2273|||;E|2|2274|||;E|2|2275|||;E|3|2276|||;E|3|2277|||;E|3|2278|||;E|3|2279|||;E|3|2280|||;E|3|2281|||;E|10|2282|||;B|7|6|234;B|7|6|235;B|7|6|236;B|7|6|237;B|9|8|234;B|9|8|235;B|9|8|236;B|9|8|237;B|12|11|238;B|12|11|239"},
{"FX 221","f",17.339,"P|12.758,36.66,12.943|0,1,0,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;A|0|0.27,21.942,-0.12;A|0|0.17,-17.64,-0.12,0,-1,0,1,0,0,0,0,1;E|0|2283|||;E|0|2284|||;E|0|2285|||;E|0|2286|||;E|2|2287|||;E|2|2288|||;B|2|1|240;B|2|1|241;B|2|1|242"},
{"FX 222","f",1,"P|4,4,4|0,1,0;A|0|0,0,0;E|1|2289|||;E|1|2290|||;E|1|2291|||;E|1|2292|||;E|1|2293|||;E|1|2294|||;E|1|2295|||;E|1|2296|||;E|1|2297|||;E|1|2298|||;E|1|2299|||;E|1|2300|||;E|1|2301|||;E|1|2302|||;E|1|2303|||;E|1|2304|||;E|1|2305|||"},
{"FX 223","f",0,"P|3,0.615,15|0,0.307,0;P|4.5,0.5,15|0,0.25,0;P|15,0.25,5.25|0,0.125,-4.875;P|15,0.25,5.25|0,0.125,4.875;A|1|0,0.6,0;E|0|2306|||;E|0|2307|||;E|1|2308|||;E|4|2309|||;E|4|2310|||;E|2|2307|||;E|2|2308|||;E|2|2306|||;E|3|2306|||;E|3|2307|||;E|3|2308|||"},
{"FX 224","f",2.354,"P|7.206,6.707,7.195|0.067,1,-0.11,0,0,1,0,1,0,-1,0,0;P|3.4,3.184,3.403|-0.044,10.214,0.051,0,0,1,0,1,0,-1,0,0;P|5.371,5.003,5.375|-0.023,6.274,0.06,0,0,1,0,1,0,-1,0,0;A|0|-3.18,0.6,1.5;A|0|-3.18,0.4,-1.332;A|2|-2.3,0.5,0.768;A|2|-2.3,0.6,-1;E|0|2311|||;E|0|2312|||;E|3|2313|||;E|4|2314|||;E|1|2315|||;E|5|2316|||;E|2|2317|||;E|6|2318|||;E|2|2319|||"},
{"FX 225","f",2.123,"P|6.61,6.226,6.61|-0.001,1.012,-7.438,0,0,1,0,1,0,-1,0,0;P|6.61,6.226,6.61|0.002,1,7.441,0,0.0014,-1,-0.0016,1,0.0014,1,0.0016,0;P|6.61,6.226,6.61|7.44,1.001,-0.003,1,0.0015,0,-0.0015,1,-0.0001,0,0.0001,1;P|6.61,6.226,6.61|-7.44,1.011,0,-1,-0.0001,0,-0.0001,1,0.0015,0,0.0015,-1;E|0|2320|||;E|0|2321|||;E|0|2322|||;E|0|2323|||;E|1|2320|||;E|1|2323|||;E|1|2322|||;E|1|2321|||;E|2|2323|||;E|2|2320|||;E|2|2321|||;E|2|2322|||;E|3|2320|||;E|3|2322|||;E|3|2321|||;E|3|2323|||"},
{"FX 226A","f",0.233,"P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.098,-0.469,-0.148;A|0|-0.085,2.495,0.595;A|0|0.092,-2.327,0.138;A|1|0,0.006,0;E|2|2324|||;E|2|2325|||;E|2|2326|||;E|0|2327|||;E|0|2328|||;E|1|2329|||;E|5|2330|||;E|5|2331|||;E|5|2332|||;E|1|2333|||;E|1|2334|||;E|1|2335|||;B|4|3|243;B|4|3|244"},
{"FX 226B","f",0.024,"P|8.361,5.347,6.837|0.005,2.655,0.121,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;P|6,1,8|-0.005,0.5,-0.121,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.148,-2.822,0.013;A|0|0.155,-0.569,-0.335;A|0|-0.066,3.79,0.567;A|1|0,0.007,0;E|0|2336|||;E|3|2337|||;E|3|2338|||;E|3|2339|||;E|0|2340|||;E|1|2341|||;E|1|2342|||;E|5|2343|||;E|5|2344|||;E|5|2345|||;E|1|2346|||;E|1|2347|||;B|2|4|245;B|2|4|246"},
{"FX 226C","f",0.024,"P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,0.01,0;A|1|0.21,-0.77,-0.9;A|1|0.2,-3.82,-0.43;A|1|-0.09,5.13,0.32;E|0|2348|||;E|0|2349|||;E|0|2350|||;E|2|2351|||;E|2|2352|||;E|2|2353|||;E|0|2354|||;E|3|2355|||;E|3|2356|||;E|3|2357|||;E|1|2358|||;E|1|2359|||;B|4|5|247;B|4|5|248"},
{"FX 227","f",2.73,"P|13.265,7.372,13.265|-0.001,1.019,-0.032,-1,0.0015,0,0.0015,1,0.0001,0,0.0001,-1;P|11.26,3.09,11.26|-0.001,1,-0.032,-1,0.0015,0,0.0015,1,0.0001,0,0.0001,-1;P|15,10.5,19|0.002,2.52,0.063;E|0|2360|||;E|1|2361|||;E|2|2362|||;E|2|2363|||"},
{"FX 228","f",28.313,"P|58.626,58.626,58.626|0,1,0;E|0|2364|||"},
{"FX 229","f",0,"P|1,1,1|-10,0.5,0,0,0,1,0,1,0,-1,0,0;P|1,1,1|10,0.5,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0,0,1,0,-1,0,0,0,0,1;A|1|0,0,0,0,1,0,-1,0,0,0,0,1;B|2|3|249"},
{"FX 230","f",0,"P|1,1,1|-10,0.5,0,0,0,1,0,1,0,-1,0,0;P|1,1,1|10,0.5,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0,0,1,0,-1,0,0,0,0,1;A|1|0,0,0,0,1,0,-1,0,0,0,0,1;B|2|3|250"},
{"FX 231","f",0,"P|1,1,1|-10,0.5,0,0,0,1,0,1,0,-1,0,0;P|1,1,1|10,0.5,0,0,0,1,0,1,0,-1,0,0;A|0|0,0,0,0,1,0,-1,0,0,0,0,1;A|1|0,0,0,0,1,0,-1,0,0,0,0,1;B|2|3|251"},
{"FX 232","f",0,"P|1,1,1|0,0.5,0;E|0|2365|||;E|0|2366|||;E|0|2367|||"},
{"FX 233","f",0.555,"P|3.11,3.11,3.11|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|-2.645,-4.8,0.031,-1,0,0,0,0,1,0,1,0;A|0|1.355,-1.5,0,0,0,1,-1,0,0,0,-1,0;A|0|-1.3,-1.5,0.031,0,0,-1,-1,0,0,0,1,0;A|0|0,0,0;A|0|2.7,-4.8,0,1,0,0,0,0,1,0,-1,0;A|0|0.027,-4.8,2.691,0,1,0,0,0,1,1,0,0;A|0|0.027,-4.8,-2.673,0,-1,0,0,0,1,-1,0,0;A|0|0.027,-1.5,1.346,0,1,0,-1,0,0,0,0,1;A|0|0.027,-1.5,-1.327,0,-1,0,-1,0,0,0,0,-1;E|4|2368|||;E|4|2369|||;E|4|2370|||;E|4|2371|||;E|4|2372|||;E|0|2373|||;E|0|2374|||;B|5|2|252;B|5|2|253;B|1|3|253;B|1|3|252;B|6|8|253;B|6|8|252;B|7|9|253;B|7|9|252"},
{"FX 234","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|0|2375|||;E|1|2376|||;E|1|2377|||;E|1|2378|||;E|1|2379|||;E|1|2380|||;E|1|2381|||;E|1|2382|||;E|1|2383|||;E|1|2384|||;E|0|2385|||"},
{"FX 235","f",3,"P|8,8,8|0,1,0;A|0|0,0,0;E|0|2386|||;E|1|2387|||;E|1|2388|||;E|1|2389|||;E|1|2390|||;E|1|2391|||;E|1|2392|||;E|1|2393|||;E|1|2394|||;E|1|2395|||;E|0|2396|||"},
{"FX 236","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0,-0.9003,0,0.4354,0,1,0,-0.4354,0,-0.9003;E|1|817|||;E|1|817|||"},
{"FX 237A","f",0.023,"P|5.87,7.896,8.363|0.1,3.931,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.1,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2397|||;E|1|2398|||;E|1|2399|||"},
{"FX 237B","f",0.023,"P|4.757,5.714,6.777|-0.025,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.025,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2400|||;E|1|2401|||;E|1|2402|||"},
{"FX 237C","f",0.023,"P|4.757,3.214,6.777|0.101,1.588,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2403|||;E|1|2404|||;E|1|2405|||"},
{"FX 238","f",0.009,"P|18.023,16.142,4.935|-0.003,8.071,-0.003,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;P|18.023,0.655,4.935|0.003,0.327,0.003,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;A|0|6.72,-8.03,0;A|0|6.72,7.427,0;E|0|2406|||;E|1|2407|||;B|3|2|254"},
{"FX 239","f",5.374,"P|2.511,12.749,7.32|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|-0.45,-6.09,0;E|1|2408|||;E|1|2409|||;E|0|2410|||;E|0|2411|||;E|0|2412|||"},
{"FX 240A","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2413|||;E|0|2414|||;E|0|2415|||;E|0|2416|||"},
{"FX 240B","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2417|||;E|0|2418|||;E|0|2413|||;E|0|2419|||"},
{"FX 240C","f",0.005,"P|6,1,8|0,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2420|||;E|0|2421|||;E|0|2422|||;E|0|2423|||"},
{"FX 241A","f",2.908,"P|8.761,7.766,7.806|0,1,0;E|0|2424|||;E|0|2425|||;E|0|2426|||"},
{"FX 241B","f",1.568,"P|8.925,5.135,7.639|0,1,0;E|0|2427|||;E|0|2428|||;E|0|2426|||"},
{"FX 241C","f",0.663,"P|8.925,3.259,7.639|0,1,0;E|0|2428|||;E|0|2426|||;E|0|2427|||"},
{"FX 243","f",0,"P|5.631,0.723,5.631|0,0.361,0,0,0,-1,0,1,0,1,0,0;P|4.75,1.107,4.75|0,1.276,0,0,0,-1,0,1,0,1,0,0;A|0|0,-0.309,0;E|0|2429|||;E|0|2430|||;E|2|2431|||;E|2|2432|||;E|2|2433|||;E|2|2434|||;E|2|2435|||;E|2|2436|||;E|2|2437|||;E|2|2438|||;E|1|2439|||;E|1|2440|||;E|1|2441|||;E|1|2442|||"},
{"FX 244","f",0,"P|1.07,1.07,1.07|0,0.535,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;E|1|2443|||;E|1|2444|||;E|1|2445|||;E|1|2446|||;E|1|2447|||;E|1|2448|||;E|1|2449|||;E|1|2450|||;E|1|2451|||;E|1|2452|||;E|1|2453|||"},
{"FX 245","f",0.5,"P|3,3,3|0,1,0,0,0,-1,0,1,0,1,0,0;A|0|-0.339,0.177,-0.136;E|1|817|||"},
{"FX 246A","f",2.953,"P|5.87,7.896,8.363|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2454|||;E|0|2455|||"},
{"FX 246B","f",1.566,"P|5.648,5.052,8.328|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2456|||;E|0|2457|||"},
{"FX 246C","f",0.292,"P|5.648,2.4,7.899|0,1,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;E|0|2458|||;E|0|2459|||"},
{"FX 247","f",5.482,"P|2.553,12.963,7.443|0,1,0,-1,0,0,0,1,0,0,0,-1;E|0|2460|||;E|0|2461|||;E|0|2462|||;E|0|2463|||;E|0|2464|||"},
{"FX 248","f",27.865,"P|57.731,57.731,57.731|0,1,0;E|0|2465|||;E|0|2466|||;E|0|2467|||"},
{"FX 249","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|2468|||;E|1|2469|||;E|1|2470|||;E|1|2471|||;E|1|2472|||;E|1|2473|||;E|1|2474|||;E|1|2475|||;E|1|2476|||;E|1|2477|||"},
{"FX 250","f",2.6,"P|6,6,6|0,1,0;P|7.2,7.2,7.2|0,1,0;E|0|1390|||;E|0|1392|||;E|0|1393|||;E|1|1402|||;E|1|1399|||;E|1|1400|||;E|1|1396|||;E|1|1397|||;E|1|1398|||;E|1|1403|||;E|1|1404|||;E|1|1401|||;E|0|1395|||"},
{"FX 251","f",0,"P|8.031,1.837,13.859|0.008,1.091,0.245,0,0,-1,0,1,0,1,0,0;P|3.86,0.12,7.4|-4.958,0.29,-0.252;P|3.86,4.21,7.4|-4.958,2.379,-0.252;P|3.86,4.21,7.4|4.942,2.419,-0.252;P|3.86,0.09,7.4|4.942,0.045,-0.252;P|4.489,5.218,14.02|0.008,3.193,0.275,0,0,-1,0,1,0,1,0,0;P|1.866,1.846,12.083|0.008,2.901,0.245,0,0,-1,0,1,0,1,0,0;P|1.365,3,11.318|0.008,5.324,0.245,0,0,-1,0,1,0,1,0,0;A|0|0,3.25,0,0,-1,0,1,0,0,0,0,1;A|5|-0.707,2.51,-3.63;A|5|1.94,-1.79,6.41,-1,0,0,0,1,0,0,0,-1;A|5|1.94,-1.72,-6.42;A|5|-1.98,-1.72,6.41,-1,0,0,0,1,0,0,0,-1;A|5|0.653,2.58,-3.63;A|5|-0.693,2.58,3.62,-1,0,0,0,1,0,0,0,-1;A|5|-1.98,-1.79,-6.42;A|5|0.667,2.51,3.62,-1,0,0,0,1,0,0,0,-1;A|6|0,1.87,-3.91,1,0,0,0,0.9397,-0.342,0,0.342,0.9397;A|6|0,1.899,3.859,1,0,0,0,0.9397,0.342,0,-0.342,0.9397;A|7|0,0,1.74;A|7|0,0,-1.73;E|8|2478|||;E|8|2479|||;E|8|2480|||;E|8|2481|||;E|1|2482|||;E|2|2483|||;E|2|2484|||;E|2|2485|||;E|3|2486|||;E|3|2484|||;E|3|2485|||;E|4|2482|||;E|17|2487|||;E|17|2488|||;E|18|2489|||;E|18|2490|||;E|19|2491|||;E|20|2491|||;B|10|16|255;B|11|13|255;B|12|14|255;B|15|9|255"},
{"FX 252","f",14.778,"P|9.773,9.773,9.773|0.484,1,0.65;P|2.684,2.684,2.684|0.483,1.614,0.55;P|44.9,35.9,38.7|-0.966,3.172,-1.2;A|1|13.422,13.422,13.422;A|1|-13.422,13.422,-13.422;A|1|-8.295,0,-21.716;A|1|21.716,-8.295,0;A|1|0,21.716,-8.295;A|1|13.422,13.422,-13.422;A|1|-13.422,-13.422,13.422;A|1|21.716,8.295,0;A|1|0,-21.716,-8.295;A|1|8.295,0,-21.716;A|1|-13.422,-13.422,-13.422;A|1|8.295,0,21.716;A|1|-21.716,8.295,0;A|1|13.422,-13.422,-13.422;A|1|0,-21.716,8.295;A|1|-8.295,0,21.716;A|1|-13.422,13.422,13.422;A|1|13.422,-13.422,13.422;A|1|-21.716,-8.295,0;A|1|0,21.716,8.295;A|0|-9.1,-8.3,9.5;A|0|-9.1,9.8,-9.8;A|0|9.2,-8.3,-9.8;A|0|4.868,-4.28,7.96;A|0|9.2,9.8,9.5;A|2|1.5,-2.2,2;A|0|-0.156,10.145,-0.141;A|0|9.2,-8.3,9.5;A|0|4.868,-4.28,-8.669;A|0|-9.1,9.8,9.5;A|0|-9.1,-8.3,-9.8;A|0|9.2,9.8,-9.8;A|0|-8.071,-4.28,0.143;E|28|2492|||;E|28|2493|||;E|28|2494|||;E|28|2495|||;E|28|2496|||;E|28|2497|||;E|28|2498|||;E|28|2499|||;E|28|2500|||;B|22|7|256;B|10|6|256;B|13|11|256;B|6|20|256;B|18|9|256;B|8|12|256;B|13|21|256;B|22|19|256;B|10|8|256;B|16|11|256;B|17|11|256;B|20|14|256;B|3|14|256;B|12|5|256;B|21|15|256;B|10|3|256;B|16|12|256;B|17|9|256;B|18|14|256;B|15|19|256;B|18|19|256;B|7|8|256;B|5|4|256;B|15|4|256;B|22|3|256;B|16|6|256;B|21|9|256;B|17|20|256;B|18|15|256;B|4|7|256;B|5|13|256;B|33|24|257;B|30|27|257;B|23|30|257;B|35|26|214;B|31|29|214;B|27|32|257;B|25|34|257;B|32|23|257;B|31|26|214;B|23|33|257;B|27|34|257;B|25|30|257;B|35|31|214;B|24|32|257;B|24|34|257;B|25|33|257;B|35|29|214;B|26|29|214"},
{"FX 253A","f",0.024,"P|6,1,8|0.294,0.5,0.271,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.62,3.896,9.613|-0.294,1.931,-0.271,0.6428,-0.0002,-0.7661,-0.0007,1,-0.0008,0.7661,0.001,0.6428;A|0|0,0,0;A|1|0,0,0,-0.9492,0,-0.3146,0,1,0,0.3146,0,-0.9492;A|1|0,3.97,0,0.7178,0,0.6962,0,1,0,-0.6962,0,0.7178;A|1|0,-0.36,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|2501|||;E|2|2502|||;E|2|2503|||;E|0|2504|||;E|0|2505|||;E|0|2506|||;E|5|2507|||"},
{"FX 253B","f",0.024,"P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0,2.81,0,0.7482,0,0.6635,0,1,0,-0.6635,0,0.7482;A|1|0,0,0,-0.9379,0,-0.3469,0,1,0,0.3469,0,-0.9379;A|1|0,-0.255,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|2508|||;E|0|2509|||;E|0|2510|||;E|0|2511|||;E|2|2512|||;E|2|2513|||;E|5|2514|||"},
{"FX 253C","f",0.024,"P|4.406,2.977,6.277|0.101,1.706,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0,-0.9379,0,-0.3469,0,1,0,0.3469,0,-0.9379;A|0|0,-0.193,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|3|2515|||;E|1|2516|||;E|1|2517|||;E|1|2518|||;E|4|2519|||;E|4|2520|||;E|1|2521|||"},
{"FX 254","f",3.5,"P|18,9,18|0,1,0;E|0|2522|||;E|0|2523|||;E|0|2524|||;E|0|2525|||;E|0|2526|||"},
{"FX 255","f",0.468,"P|20.708,23.779,6.079|0.012,11.431,-0.187,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;P|13.588,0.843,24.758|-0.006,34.529,0.051,1,0,0,0,-1,0,0,0,-1;P|13.588,0.843,26.628|-0.006,0.422,0.136;E|1|2527|||;E|1|2528|||;E|1|2529|||;E|1|2530|||;E|1|2531|||;E|2|2532|||;E|2|2533|||;E|2|2534|||;E|2|2535|||"},
{"FX 256","f",17.65,"P|8.5,8.5,8.5|0.05,1,0;P|37.4,37.4,37.4|-0.05,1.05,0;A|0|0,1.745,0,0.867,0,-0.4983,0,1,0,0.4983,0,0.867;A|0|0,1.107,0,0.9815,0,-0.1917,0,1,0,0.1917,0,0.9815;A|0|0,2.137,0,-0.9968,0,0.0805,0,1,0,-0.0805,0,-0.9968;E|2|2536|||;E|2|2537|||;E|2|2538|||;E|0|2539|||;E|3|2540|||;E|3|2541|||;E|3|2542|||;E|0|2543|||;E|0|2544|||;E|0|2545|||;E|4|2546|||;E|4|2547|||;E|4|2548|||;E|0|2549|||;E|0|2550|||;E|1|2551|||;E|1|2552|||;E|1|2553|||;E|1|2554|||;E|1|2555|||;E|1|2556|||"},
{"FX 257","f",0.5,"P|3,3,3|0,1,0,-0.2572,0,0.9664,0,1,0,-0.9664,0,-0.2572;A|0|7,0,0;A|0|-7,0,0;E|1|817|||;E|2|817|||"},
{"FX 258A","f",0.024,"P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.36,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|2557|||;E|0|2558|||;E|2|2559|||;E|2|2560|||;E|1|2561|||;E|3|2562|||;E|1|2563|||;E|1|2564|||;E|1|2565|||"},
{"FX 258B","f",0.024,"P|8.361,5.347,6.837|0.005,2.655,0.121,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;P|6,1,8|-0.005,0.5,-0.121,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.257,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|2566|||;E|2|2567|||;E|2|2568|||;E|0|2569|||;E|1|2570|||;E|3|2571|||;E|1|2572|||;E|1|2573|||;E|1|2574|||"},
{"FX 258C","f",0.233,"P|4.406,3.477,5.277|0.101,1.956,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,-0.213,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|2575|||;E|2|2576|||;E|0|2577|||;E|0|2578|||;E|1|2579|||;E|1|2580|||;E|1|2581|||;E|3|2582|||;E|1|2583|||"},
{"FX 259","f",0.852,"P|6.592,4.136,3.833|0.091,8.978,0.233;P|4.956,8.712,3.62|1.656,4.723,0.233;P|5.657,3.586,6.484|1.277,1,-0.532;P|3.703,2.33,2.712|-4.844,8.158,0.233;P|9,8,9|1.819,3.148,-0.167,0,0,1,0,1,0,-1,0,0;A|0|0.2,2.068,0;E|5|2584|||;E|1|2585|||;E|1|2586|||;E|1|2587|||;E|2|2588|||;E|2|2589|||;E|2|2587|||;E|3|2590|||;E|3|2585|||;E|3|2587|||;E|4|2591|||;E|4|2592|||;E|4|2593|||;E|4|2594|||"},
{"FX 260","f",0,"P|0.547,0.547,0.547|0,6.312,0,0,0,1,0,1,0,-1,0,0;P|8.239,1.442,8.239|0,0.721,0,0,0,1,0,1,0,-1,0,0;P|0.562,0.999,0.562|0,9.68,0,0,0,1,0,1,0,-1,0,0;P|9,8,9|0,4.017,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0;A|2|0,1.94,0;E|4|2595|||;E|4|2596|||;E|1|2597|||;E|1|2598|||;E|1|2599|||;E|5|2600|||;E|3|2592|||;E|3|2594|||;E|3|2601|||;E|3|2602|||"},
{"FX 261","f",0,"P|2.14,0.09,3.85|4.287,0.045,0.056;P|2.65,0.12,4.38|-4.148,0.29,0.001;P|3.045,5.9,7.4|-3.891,3.44,-0.019;P|2.173,1.67,11.816|-0.365,3.349,-0.019,0,0,-1,0,1,0,1,0,0;P|2.47,4.97,7.4|4.117,2.975,-0.019;A|3|0,0.13,2.62;A|3|0,0.13,-3.48;E|0|2603|||;E|1|2603|||;E|2|2604|||;E|2|2605|||;E|2|2606|||;E|4|2606|||;E|4|2604|||;E|4|2605|||;B|5|6|258;B|5|6|259;B|5|6|260"},
{"FX 262","f",1.923,"P|0.024,1.188,1.071|3.218,1.287,2.068;P|7.03,2.946,3.113|-1.036,1.401,-0.325;P|2.691,1.209,0.25|-1.678,0.605,-2.09;P|9,8,9|-0.503,2.077,0.348,0,0,1,0,1,0,-1,0,0;A|1|3.2,0.4,1.3;A|1|-2.2,1.3,-1.4;E|0|2607|||;E|0|2608|||;E|4|2609|||;E|5|2609|||;E|2|2610|||;E|2|2611|||;E|3|2612|||"},
{"FX 263","f",3,"P|9,8,9|0,1,0,0,0,-1,0,1,0,1,0,0;E|0|2613|||;E|0|2614|||"},
{"FX 264","f",0,"P|5.515,1.481,0.731|0,0.741,0,0,0,1,0,1,0,-1,0,0;E|0|2615|||;E|0|2616|||;E|0|2617|||"},
{"FX 265A","f",0.023,"P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.259,-1.672,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|2|2618|||;E|3|2619|||;E|3|2620|||;E|1|2621|||;E|1|2622|||;E|1|2623|||;E|1|2624|||;E|1|2625|||"},
{"FX 265B","f",0.023,"P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.171,-1.106,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|2626|||;E|0|2627|||;E|2|2628|||;E|2|2629|||;E|0|2630|||;E|0|2631|||;E|0|2632|||;E|3|2633|||"},
{"FX 265C","f",0.023,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.14,-0.903,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|2634|||;E|0|2635|||;E|0|2636|||;E|2|2637|||;E|2|2638|||;E|0|2639|||;E|0|2640|||;E|3|2641|||"},
{"FX 266","f",1.6,"P|5.2,5.2,5.2|0,1,0;P|4,4,4|0,1,0;A|0|-1.456,-3.665,1.657,-0.4457,-0.0999,-0.8896,0.481,0.8114,-0.3321,0.7549,-0.576,-0.3136;A|0|-0.921,2.134,4.456,0.0773,0.9968,0.0203,0.4732,-0.0546,0.8793,0.8776,-0.0584,-0.4759;A|0|-2.4,3.6,1.7;A|0|-2.3,0.3,-4.4,0.604,0.7199,0.342,-0.766,0.6428,0,-0.2198,-0.262,0.9397;A|0|3.501,-3.328,1.053,0.5231,-0.7818,0.3393,0.6513,0.6235,0.4325,-0.5497,-0.0052,0.8354;A|0|0,0,0,0.9923,0,-0.1242,0,1,0,0.1242,0,0.9923;A|0|1.216,-0.018,-4.468,0.7412,-0.6413,-0.1983,-0.5411,-0.7457,0.3889,-0.3972,-0.1809,-0.8997;A|1|0,0,0;E|7|2642|||;E|7|2643|||;E|9|2644|||;E|9|2645|||;E|9|2646|||;E|9|2647|||;E|9|2648|||;B|2|3|261;B|5|4|262;B|6|8|262"},
{"FX 267","f",5.058,"P|8.926,12.117,3.149|0,1,0,0,0,1,0,1,0,-1,0,0;A|0|-3.43,8.61,-1.13;A|0|3.35,8.61,-1.13;A|0|3.47,6.68,-0.73;A|0|-3.43,6.68,-0.73;E|0|2649|||;E|1|2650|||;E|2|2650|||;E|0|2651|||;E|0|2652|||;E|0|2653|||;B|1|4|263;B|1|4|264;B|2|3|264;B|2|3|263"},
{"FX 268","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|2654|||;E|1|2655|||;E|1|2656|||;E|1|2657|||;E|1|2658|||;E|1|2659|||;E|1|2660|||;E|1|2661|||"},
{"FX 269","f",0,"P|1,1,1|0,0.5,0,0,0,1,0,1,0,-1,0,0;E|0|2662|||;E|0|2663|||;E|0|2664|||"},
{"FX 270","f",2.817,"P|16.32,7.634,16.32|0,1,0,0,0,1,0,1,0,-1,0,0;E|0|2665|||;E|0|2666|||;E|0|2667|||;E|0|2668|||"},
{"FX 271","f",18,"P|18,38,18|0,1,-0.001;P|0.199,3.775,0.199|0,17.179,0.001;A|1|0,1.881,0;A|1|0.49,-34.57,-0.41,0,-1,0,1,0,0,0,0,1;A|1|0.59,2.301,0.09;E|0|2669|||;E|0|2670|||;E|2|2671|||;B|3|4|265;B|3|4|266;B|3|4|267"},
{"FX 272","f",0,"P|11.848,5.824,4.208|-0.063,10.18,-1.323,-1,0,0,0,1,0,0,0,-1;P|14.584,1.42,6.018|0.033,0.71,0.073,-1,0,0,0,1,0,0,0,-1;P|13.906,11.115,2.047|0.033,8.19,0.073,-1,0,0,0,1,0,0,0,-1;P|14.077,3.627,2.379|0.033,8.073,0.073,-1,0,0,0,1,0,0,0,-1;P|4.831,3.947,4.394|-0.035,11.103,1.104,-1,0,0,0,1,0,0,0,-1;A|2|-6.5,-8.648,0;A|2|-6.5,4.952,0;A|2|6.5,-8.648,0;A|2|6.5,4.952,0;A|4|0,-11.357,-3.3;A|4|0,0,-2.3,0,-1,0,0,0,1,-1,0,0;A|4|0,-11.4,-3.791,0,-1,0,0,0,1,-1,0,0;E|0|2672|||;E|1|2672|||;E|3|2672|||;E|4|2673|||;E|9|2674|||;E|9|2675|||;E|9|2676|||;E|4|2677|||;E|4|2678|||;E|4|2679|||;B|6|5|268;B|6|5|269;B|8|7|269;B|8|7|268;B|10|11|270;B|10|11|271;B|10|11|272;B|10|11|273"},
{"FX 273","f",1.645,"P|23.777,9.307,5.446|0.066,3.009,0.096,-1,0,0,0,1,0,0,0,-1;P|12.33,1,24.93|-0.13,0.5,-0.048,0,0,1,0,1,0,-1,0,0;P|7,24,26|0.065,10.4,-0.048,0,0,1,0,1,0,-1,0,0;E|1|2680|||;E|1|2681|||;E|1|2682|||;E|2|2683|||;E|2|2684|||;E|2|2685|||;E|2|2686|||"},
{"FX 274","f",0,"P|6.113,1.313,6.908|-0.332,0.656,0.031;P|6.17,0.04,6.97|-0.387,0.07,0.03,-1,0,0,0,1,0,0,0,-1;P|1.651,3.117,1.525|3.118,10.448,-0.065;P|6.621,8.531,4.757|0.149,5.289,0.522;P|2.435,2.661,2.435|1.765,5.185,-0.065;P|9.834,3.224,3.202|-4.211,8.431,-0.067;P|9,8,9|-0.103,4,-0.385,0,0,1,0,1,0,-1,0,0;A|2|0,2.558,0;E|0|2687|||;E|0|2688|||;E|0|2689|||;E|1|2690|||;E|7|2691|||;E|3|2692|||;E|3|2693|||;E|3|2694|||;E|4|2695|||;E|5|2687|||;E|5|2696|||;E|5|2688|||;E|6|2697|||;E|6|2698|||"},
{"FX 275","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|2699|||;E|1|2700|||;E|1|2701|||"},
{"FX 276","f",0.775,"P|8.676,2.52,11.072|0.039,1.55,-0.002,0,0,1,0,1,0,-1,0,0;P|2.516,3.55,7.4|-4.239,1,-0.002;P|2.13,3.7,7.4|4.124,1.115,-0.002;P|7.407,5.264,7.21|0.039,4.557,0.004,0,0,1,0,1,0,-1,0,0;P|6.671,4.924,6.259|0.039,4.879,0.004,0,0,1,0,1,0,-1,0,0;A|3|0,-3.152,0,0,0,1,-1,0,0,0,-1,0;A|3|-3.216,1.792,0,0,0,1,-1,0,0,0,-1,0;A|3|3.232,-3.152,0,0,0,1,-1,0,0,0,-1,0;A|3|3.232,1.792,0,0,0,1,-1,0,0,0,-1,0;A|3|0,1.792,0,0,0,1,-1,0,0,0,-1,0;A|3|-3.216,-3.152,0,0,0,1,-1,0,0,0,-1,0;A|4|-3.22,2.4,0;A|4|3.23,-1.97,-2.95,0,-1,0,-1,0,0,0,0,-1;A|4|-3.22,2.35,0.09,0,1,0,-1,0,0,0,0,1;A|4|-3.22,-1.97,-2.95,0,-1,0,-1,0,0,0,0,-1;A|4|0,2.35,0.09,0,1,0,-1,0,0,0,0,1;A|4|3.22,2.4,0;A|4|3.23,2.35,-0.03,0,-1,0,-1,0,0,0,0,-1;A|4|0,-1.97,3.01,0,1,0,-1,0,0,0,0,1;A|4|-3.22,2.35,-0.03,0,-1,0,-1,0,0,0,0,-1;A|4|0,-1.97,-2.95,0,-1,0,-1,0,0,0,0,-1;A|4|0,2.4,0;A|4|3.23,2.35,0.09,0,1,0,-1,0,0,0,0,1;A|4|0,2.35,-0.03,0,-1,0,-1,0,0,0,0,-1;A|4|-3.22,-1.97,3.01,0,1,0,-1,0,0,0,0,1;A|4|3.23,-1.97,3.01,0,1,0,-1,0,0,0,0,1;E|1|2702|||;E|1|2703|||;E|1|2704|||;E|1|2705|||;E|2|2702|||;E|2|2703|||;E|2|2704|||;E|2|2705|||;E|11|2706|||;E|16|2706|||;E|21|2706|||;B|8|7|274;B|9|5|274;B|6|10|275;B|9|5|275;B|6|10|274;B|8|7|275;B|12|17|276;B|14|19|276;B|18|15|276;B|20|23|276;B|24|13|276;B|25|22|276"},
{"FX 277","f",0.266,"P|1.594,4.004,3.849|0.01,30.936,-5.442,0,-0.0014,1,-0.0016,1,0.0014,-1,-0.0016,0;P|16.115,1,27.53|-0.003,0.5,1.452;P|16.115,1,26.77|-0.003,37.79,1.342,1,0,0,0,-1,0,0,0,-1;P|26.978,27.246,6.457|-0.002,13.357,1.333,0,0,-1,0,1,0,1,0,0;P|3.334,15.451,3.334|-0.002,7.546,1.316,0,0,-1,0,1,0,1,0,0;A|0|3.38,-30.83,0;A|0|3.38,-0.428,0;A|0|-17.11,-30.83,0;A|0|-17.11,-0.428,0.001;A|4|0,8.72,0;A|4|0,14.39,0;A|4|0.08,-7.689,0;A|4|0.04,9.012,0;E|1|2707|||;E|1|879|||;E|1|880|||;E|1|881|||;E|1|882|||;E|2|884|||;E|2|883|||;E|2|885|||;E|2|2707|||;E|3|887|||;E|3|2708|||;E|9|2709|||;E|10|2710|||;E|10|2711|||;E|10|2712|||;B|6|5|277;B|6|5|278;B|5|6|279;B|5|6|280;B|8|7|277;B|8|7|278;B|7|8|279;B|7|8|280;B|12|11|281;B|12|11|282"},
{"FX 278","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|2713|||"},
{"FX 279A","f",0.024,"P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|5.533,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,0.01,0;A|1|0,1.28,4.19,0.8901,0.2055,-0.4068,-0.0125,0.9033,0.4289,0.4556,-0.3766,0.8066;A|1|1.494,1.384,-5.114,0.8593,0.1449,-0.4905,-0.3189,0.9016,-0.2924,0.3999,0.4077,0.8209;A|1|0.21,-0.77,-0.9;E|0|2714|||;E|0|2715|||;E|0|2716|||;E|0|2717|||;E|2|2718|||;E|2|2719|||;E|2|2720|||;E|3|2721|||;E|3|2722|||;E|3|2723|||;E|4|2721|||;E|4|2722|||;E|4|2723|||;E|5|2724|||;E|5|2725|||;E|5|2726|||;E|5|2727|||;E|5|2728|||;E|5|2729|||"},
{"FX 279B","f",0.024,"P|8.361,5.347,6.837|0.005,2.655,0.121,0.5736,-0.0002,-0.8191,-0.0007,1,-0.0008,0.8191,0.001,0.5736;P|6,1,8|-0.005,0.5,-0.121,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|-1.155,2.162,-4.693,0.8142,0.58,-0.0271,-0.5513,0.7575,-0.3496,-0.1822,0.2996,0.9365;A|0|2.648,0.502,3.769,0.9519,0.2055,0.2275,-0.2739,0.9033,0.3302,-0.1376,-0.3767,0.9161;A|0|-0.488,-0.498,-0.627,0.797,0.2712,0.5397,-0.1925,0.961,-0.1986,-0.5725,0.0544,0.8181;A|1|0,0.007,0;E|2|2723|||;E|2|2730|||;E|2|2731|||;E|3|2730|||;E|3|2731|||;E|3|2723|||;E|4|2732|||;E|4|2733|||;E|4|2734|||;E|4|2735|||;E|4|2726|||;E|4|2736|||;E|1|2737|||;E|1|2738|||;E|1|2739|||;E|1|2740|||;E|5|2741|||;E|5|2742|||;E|5|2743|||"},
{"FX 279C","f",0.233,"P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.316,-0.468,-0.484,0.9582,-0.102,-0.2674,0.1182,0.992,0.0452,0.2607,-0.075,0.9625;A|0|1.511,0.706,-2.656,0.7489,-0.0622,-0.6597,-0.1966,0.9299,-0.3109,0.6328,0.3625,0.6842;A|0|-0.676,0.784,2.139,0.7323,0.2055,-0.6492,0.1134,0.9033,0.4138,0.6715,-0.3766,0.6382;A|1|0,0.006,0;E|2|2744|||;E|2|2745|||;E|2|2746|||;E|2|2747|||;E|2|2748|||;E|2|2749|||;E|3|2750|||;E|3|2751|||;E|3|2752|||;E|4|2750|||;E|4|2751|||;E|4|2752|||;E|1|2753|||;E|5|2754|||;E|5|2755|||;E|5|2756|||;E|1|2757|||;E|1|2758|||;E|1|2759|||"},
{"FX 280","f",1.5,"P|5,5,5|0,1,0;A|0|0,0,0;E|1|2760|||;E|1|2761|||;E|1|2762|||;E|1|2763|||;E|1|2764|||;E|1|2765|||;E|1|2766|||;E|1|2767|||;E|1|2768|||;E|1|2769|||;E|1|2770|||;E|1|2771|||;E|1|2772|||;E|1|2773|||"},
{"FX 281","f",1.14,"P|13.996,0.469,13.784|-0.583,0.825,-0.039,-0.9829,0,0.1844,0,1,0,-0.1844,0,-0.9829;P|1.936,2.941,1.787|5.018,5.476,-9.29,0,0,-1,0,1,0,1,0,0;P|1.936,2.941,1.787|-3.072,5.476,-12.169,0,0,-1,0,1,0,1,0,0;P|1.936,2.941,1.787|5.018,5.476,9.323,0,0,-1,0,1,0,1,0,0;P|1.936,2.941,1.787|-3.072,5.476,12.213,0,0,-1,0,1,0,1,0,0;P|26.723,4.281,26.554|-3.309,1,-0.039,0,0,-1,0,1,0,1,0,0;A|0|-6.998,0.235,1.02;A|0|2.431,0.235,-6.891;A|0|0,20.1,0;A|0|-2.431,0.234,-6.891;A|0|6.998,0.235,1.02;A|0|0,0.235,6.892;A|0|6.154,0.235,-3.766;A|0|-4.568,0.235,5.228;A|0|4.568,0.235,5.228;A|0|0,0,0;A|0|-6.154,0.235,-3.766;A|1|0,-1.86,0;A|1|0,1.453,0;A|2|0,1.453,0;A|2|0,-1.86,0;A|3|0,-1.86,0;A|3|0,1.453,0;A|4|0,1.453,0;A|4|0,-1.86,0;E|8|2774|||;E|17|2775|||;E|18|2776|||;E|19|2776|||;E|20|2775|||;E|21|2775|||;E|22|2776|||;E|23|2776|||;E|24|2775|||;E|5|2777|||;E|5|2778|||;B|11|14|283;B|8|15|284;B|8|15|285;B|8|15|286;B|8|15|287;B|14|10|283;B|13|6|283;B|11|13|283;B|7|9|283;B|6|16|283;B|7|12|283;B|16|9|283;B|10|12|283;B|17|18|288;B|17|18|289;B|20|19|289;B|20|19|288;B|21|22|289;B|21|22|288;B|24|23|288;B|24|23|289"},
{"FX 282A","f",0.023,"P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.246,-1.72,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|2779|||;E|2|2780|||;E|2|2781|||;E|2|2782|||;E|2|2783|||;E|1|2784|||;E|1|2785|||;E|1|2786|||;E|1|2787|||;E|3|2788|||;E|3|2789|||"},
{"FX 282B","f",0.023,"P|3.757,5.714,3.777|-0.024,2.838,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|6,1,8|0.024,0.5,0,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0.184,-1.282,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;A|1|0,0,0;E|0|2790|||;E|2|2791|||;E|2|2792|||;E|2|2793|||;E|2|2794|||;E|1|2795|||;E|3|2796|||;E|3|2797|||;E|1|2798|||;E|1|2799|||;E|1|2800|||"},
{"FX 282C","f",0.023,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;A|1|0.184,-1.282,0,0.9659,0.2588,0,-0.2588,0.9659,0,0,0,1;E|0|2801|||;E|0|2802|||;E|0|2803|||;E|2|2804|||;E|2|2805|||;E|0|2806|||;E|1|2807|||;E|3|2808|||;E|3|2809|||;E|3|2810|||;E|3|2791|||"},
{"FX 283","f",0,"P|1,1,1|0.01,0.96,0.005;P|2,2,2|-0.01,1,-0.005;A|0|0,0,0;E|0|2811|||;E|0|2812|||;E|0|2813|||;E|2|2814|||;E|2|2815|||;E|2|2816|||;E|2|2817|||;E|2|2818|||;E|2|2819|||;E|2|2820|||;E|2|2821|||;E|2|2822|||;E|2|2823|||;E|2|2824|||;E|2|2825|||;E|0|2826|||;E|0|2827|||;E|0|2828|||;E|1|2829|||;E|1|2830|||"},
{"FX 284","f",0,"P|3.636,3.636,3.636|0.015,3.091,0;P|2.727,2.727,2.727|0.015,3.091,0;P|9.091,0.909,9.182|-0.03,0.455,0,0,0,1,0,1,0,-1,0,0;A|1|0,0,0;A|2|0,6.182,0;A|2|0,-0.818,0;E|3|2831|||;E|3|2832|||;E|3|2833|||;E|3|2834|||;E|2|2835|||;E|2|2836|||;E|2|2837|||;B|5|4|290;B|5|4|291;B|5|4|292"},
{"FX 285","f",0.144,"P|11.964,11.935,12.545|-0.044,5.833,0.038,0,-0.0007,1,-0.0008,1,0.0007,-1,-0.0008,0;P|12.33,1,13.65|0.022,0.5,-0.109;P|14,23.75,14|0.022,11.775,0.071;E|1|2838|||;E|1|2839|||;E|1|2840|||;E|2|2841|||"},
{"FX 286","f",0.44,"P|2.534,1.438,12.485|0.037,15.469,-0.133,0,0,1,0,1,0,-1,0,0;P|12.33,1,16.8|-0.018,0.5,0.07,0,0,1,0,1,0,-1,0,0;P|6,21,17|-0.018,10.06,0.063,0,0,1,0,1,0,-1,0,0;E|1|2842|||;E|1|2843|||;E|2|2844|||"},
{"FX 287","f",5.315,"P|2.488,12.629,7.251|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|-0.51,1.77,0;A|0|0,-6.25,0;E|0|2845|||;E|1|2846|||;E|1|2847|||;E|1|2848|||;E|0|2849|||;E|0|2850|||;B|1|2|293;B|1|2|294;B|1|2|295"},
{"FX 288","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|0|2851|||;E|1|2852|||;E|1|2853|||;E|1|2854|||;E|1|2855|||;E|1|2856|||;E|1|2857|||"},
{"FX 289A","f",0.024,"P|6,1,8|-0.014,0.5,-0.189,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|7.033,9.396,6.863|0.014,4.681,0.189,0.7661,0.0011,0.6428,-0.0007,1,-0.0008,-0.6428,0.0002,0.7661;A|0|0,0,0;E|2|2858|||;E|2|2503|||;E|0|2859|||;E|0|2860|||;E|0|2861|||;E|0|2862|||;E|1|2863|||;E|1|2864|||"},
{"FX 289B","f",0.024,"P|6,1,8|-0.077,0.5,-0.094,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|8.361,4.347,6.837|0.077,2.155,0.094,0.0871,-0.0007,-0.9962,-0.0007,1,-0.0008,0.9962,0.0008,0.0871;A|0|0,0,0;E|0|2865|||;E|2|2866|||;E|2|2867|||;E|0|2868|||;E|0|2869|||;E|0|2870|||;E|1|2871|||;E|1|2872|||"},
{"FX 289C","f",0.024,"P|6,1,8|-0.101,0.5,-0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;P|4.406,3.477,5.277|0.101,1.956,0.001,-1,-0.0007,0,-0.0007,1,-0.0008,0,-0.0008,-1;A|0|0,0,0;E|0|2873|||;E|0|2874|||;E|2|2875|||;E|2|2876|||;E|0|2877|||;E|0|2878|||;E|1|2879|||;E|1|2880|||"},
{"FX 290","f",0.335,"P|5.299,3.639,6.188|-6.291,9.095,0.016,0,0,-1,0,1,0,1,0,0;P|1.663,1.664,1.65|-0.3,5.828,0.021,0,0,-1,0,1,0,1,0,0;P|9.842,2.669,10.765|3.465,1,0.016,0,0,-1,0,1,0,1,0,0;P|4.967,4.612,7.641|1.663,3.023,0.016,0,0,-1,0,1,0,1,0,0;P|4.173,4.43,7.338|-0.969,8.04,0.053,0,0,-1,0,1,0,1,0,0;P|9,8,9|2.432,3.67,-0.123,0,0,1,0,1,0,-1,0,0;A|0|0,3.11,-9.052,1,0,0,0,0.9397,-0.342,0,0.342,0.9397;A|1|0,0,0,1,0,0,0,0.9397,-0.342,0,0.342,0.9397;A|2|0,-1.08,0.6;E|0|2881|||;E|0|2882|||;E|6|2883|||;E|6|2884|||;E|6|2885|||;E|6|2886|||;E|6|2887|||;E|6|2888|||;E|6|2889|||;E|6|2890|||;E|0|2891|||;E|0|2892|||;E|7|2893|||;E|7|2894|||;E|7|2895|||;E|7|2896|||;E|2|2897|||;E|2|2898|||;E|2|2899|||;E|8|2900|||;E|8|2901|||;E|2|2902|||;E|3|2898|||;E|3|2903|||;E|3|2904|||;E|3|2905|||;E|4|2882|||;E|4|2892|||;E|4|2891|||;E|4|2881|||;E|5|2906|||;E|5|969|||"},
{"FX 291","f",5.373,"P|2.51,12.746,7.318|0,1,0,-1,0,0,0,1,0,0,0,-1;A|0|-1.58,2.21,5.84;A|0|-2.07,4.94,-2.1;A|0|-0.07,1.91,0;A|0|2.8,1.74,4.39;A|0|0.29,1,5.87;A|0|-2.08,3.68,-4.37;A|0|1.46,1.87,-3.59;A|0|1.21,4.95,-6.06;A|0|3.32,3.25,-4.27;A|0|1.7,4.88,6.12;A|0|-0.62,6.98,-4.39;E|0|2907|||;E|1|2908|||;E|2|2909|||;E|3|2910|||;E|3|2911|||;E|0|2912|||;E|4|2908|||;E|0|2913|||;E|5|2914|||;E|6|2908|||;E|0|2915|||;E|7|2909|||;E|8|2916|||;E|0|2917|||;E|9|2908|||;E|10|2916|||;E|11|2918|||"},
{"FX 292","f",0,"P|12.321,7.447,2.445|0.684,4.779,-0.068,0,0,1,0,1,0,-1,0,0;P|8.38,0.02,8.92|-0.449,0.01,-0.158;P|2.385,2.384,2.379|-0.115,10.657,0.079,0,0,1,0,1,0,-1,0,0;P|1.684,6.436,14.233|0.05,4.165,-0.008,0,0,1,0,1,0,-1,0,0;P|9,8,9|-0.17,4.135,0.154,0,0,1,0,1,0,-1,0,0;A|0|2.3,3.3,-0.24;A|0|-2.34,2.48,-0.24;A|2|0,0,0;A|2|0,-11.09,0;A|3|0.13,1.45,-2.44;A|3|-0.07,2.31,2.67;E|5|2919|||;E|6|2919|||;E|1|2920|||;E|7|2921|||;E|7|2922|||;E|9|2919|||;E|10|2919|||;E|4|2923|||;E|4|2924|||;B|7|8|296;B|7|8|297;B|7|8|298"},
{"FX 293","f",0.03,"P|3.86,5.56,7.4|4.95,3.183,0;P|9.011,2.061,15.757|0,1,0,0,0,1,0,1,0,-1,0,0;P|3.082,2.75,17.758|0,3.37,0,0,0,1,0,1,0,-1,0,0;P|3.86,5.41,7.4|-4.95,3.068,0;P|1.354,1.252,15.139|0,6.366,0,0,0,1,0,1,0,-1,0,0;A|1|0,3.37,0,0,-1,0,1,0,0,0,0,1;A|2|0,2.31,-1.95;A|2|0,2.31,1.92;A|4|0,0,-6.92;A|4|0,0,6.97;E|0|2925|||;E|0|2926|||;E|0|2927|||;E|5|2928|||;E|5|2929|||;E|5|2930|||;E|6|2931|||;E|2|2932|||;E|7|2931|||;E|3|2927|||;E|3|2925|||;E|3|2926|||;E|8|2933|||;E|8|2934|||;E|9|2935|||;E|9|2933|||"},
{"FX 294","f",9.915,"P|9.625,36.068,6.157|-13.04,8.49,0.059,0,0,1,0,1,0,-1,0,0;P|7.378,18.077,2.524|-13.065,1.867,7.458,0,0,1,0,1,0,-1,0,0;P|7.921,19.702,4.738|-13.065,1,-7.621,0,0,-1,0,1,0,1,0,0;P|7.921,19.702,4.738|13.003,1,7.729,0,0,1,0,1,0,-1,0,0;P|9.625,36.068,6.157|12.978,8.49,0.049,0,0,-1,0,1,0,1,0,0;P|7.921,19.702,4.738|13.003,1,-7.621,0,0,-1,0,1,0,1,0,0;P|3.768,30.324,11.814|0.031,5.247,-0.288,0,0,1,0,1,0,-1,0,0;P|8.784,18.726,20.274|0.157,24.857,0.236,0,0,1,0,1,0,-1,0,0;A|6|0,-14.812,1.1;A|6|0,-14.812,-1.9;A|6|0,-14.7,-0.268;A|6|0,16.694,4.339,1,0,0,0,-0.9962,0.0872,0,-0.0872,-0.9962;A|6|0,16.644,-4.468,1,0,0,0,-0.9962,-0.0872,0,0.0872,-0.9962;E|0|2936|||;E|0|2937|||;E|0|2938|||;E|0|2939|||;E|0|2940|||;E|0|2941|||;E|1|2942|||;E|1|2943|||;E|1|2944|||;E|1|2945|||;E|1|2946|||;E|1|2947|||;E|2|2943|||;E|2|2945|||;E|2|2944|||;E|2|2947|||;E|2|2946|||;E|2|2942|||;E|3|2947|||;E|3|2946|||;E|3|2945|||;E|3|2944|||;E|3|2943|||;E|3|2942|||;E|4|2938|||;E|4|2940|||;E|4|2939|||;E|4|2941|||;E|4|2937|||;E|4|2936|||;E|5|2944|||;E|5|2945|||;E|5|2943|||;E|5|2942|||;E|5|2947|||;E|5|2946|||;E|10|2948|||;E|10|2949|||;E|10|2950|||;E|10|2951|||;E|10|2952|||;E|10|2953|||;E|10|2954|||;E|10|2955|||;E|10|2956|||;E|11|2957|||;E|11|2958|||;E|12|2957|||;E|12|2958|||;E|7|2959|||;E|7|2960|||;E|7|2961|||;E|7|2962|||;E|7|2963|||;E|7|2964|||;E|7|2965|||;E|7|2966|||;B|11|8|299;B|11|8|300;B|11|8|301;B|12|9|302;B|12|9|299;B|12|9|300"},
{"FX 295","f",9.015,"P|20,20,20|0,1,0,1,-0.0007,0,0.0007,1,0.0008,0,-0.0008,1;E|0|2967|||;E|0|2968|||"},
{"FX 296","f",0,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|2969|||;E|1|2970|||;E|1|2971|||;E|1|2972|||;E|1|2973|||;E|1|2974|||;E|1|2975|||"},
{"FX 297","f",1,"P|4,4,4|0,1,0;P|3,3,3|0,1,0;A|1|3.758,-4.166,1.18,-0.1589,0.1574,-0.9747,0.9028,0.4226,-0.079,0.3995,-0.8925,-0.2092;A|1|-0.012,0.46,0.363,-0.1762,0.021,-0.9841,0.8524,0.5033,-0.1419,0.4923,-0.8639,-0.1066;A|1|0,0,0;A|1|-2.67,-5.434,-1.086,0.2057,0.2279,0.9517,-0.4276,0.8957,-0.122,-0.8803,-0.3819,0.2816;A|1|-0.294,0.26,0.311,-0.729,-0.4638,-0.5035,0.4545,-0.8779,0.1506,-0.5119,-0.1191,0.8508;A|1|0.822,3.416,-1.926,0.6745,0.0183,-0.738,0.0542,-0.9982,0.0247,-0.7362,-0.0566,-0.6743;A|1|0,-0.1,0;A|1|-2.815,4.203,-0.651,0.051,0.3793,-0.9239,0.7219,-0.6532,-0.2283,-0.6901,-0.6553,-0.3072;A|1|1.258,-0.1,-0.22,-1,0,0,0,1,0,0,0,-1;A|1|0.864,-0.548,1.091,-0.9555,0.1724,-0.2394,0.1017,-0.5691,-0.816,-0.2769,-0.804,0.5262;A|1|0.038,1.134,0.093,-0.9924,-0.0316,0.1188,-0.0517,-0.7693,-0.6368,0.1116,-0.6381,0.7618;A|1|-1.716,3.283,4.269,0.9209,-0.3323,-0.2039,-0.3559,-0.93,-0.0921,-0.159,0.1574,-0.9747;A|1|4.534,3.009,1.445,0.6746,-0.0825,0.7336,0.0541,0.9966,0.0624,-0.7362,-0.0024,0.6767;A|1|0.038,1.134,0.093,-0.9924,-0.0316,0.1188,-0.0517,-0.7693,-0.6368,0.1116,-0.6381,0.7618;A|1|1.122,-0.027,-4.456,0.3017,-0.6037,-0.738,-0.8818,-0.4709,0.0247,-0.3624,0.6433,-0.6744;A|1|0.326,-0.427,0.511,0,0.7072,0.7071,0,-0.7071,0.7072,1,0,0;E|4|2976|||;E|4|2977|||;E|4|2978|||;E|4|2979|||;E|4|2980|||;E|4|2981|||;E|4|2982|||;E|4|2983|||;E|4|2984|||;E|4|2985|||;E|4|2986|||;B|3|14|303;B|6|16|303;B|8|2|303;B|10|5|303;B|11|7|303;B|12|9|304;B|15|9|304;B|17|13|303"},
{"FX 298","f",60.5,"P|550,123,483.75|0,1,0;E|0|2987|||;E|0|2988|||;E|0|2989|||;E|0|2990|||;E|0|2991|||"},
{"FX 299","f",60.5,"P|550,123,483.75|0,1,0;E|0|2992|||;E|0|2993|||;E|0|2994|||;E|0|2995|||;E|0|2996|||"},
{"FX 300","f",0,"P|4.373,0.05,222.3|0,0.025,0;A|0|0,0,-124.822,0,1,0,0,0,-1,-1,0,0;A|0|0,0,111.598,0,1,0,0,0,-1,-1,0,0;B|2|1|305"},
{"FX 301","f",60.5,"P|550,123,483.75|0,1,0;E|0|2997|||;E|0|2998|||;E|0|2999|||;E|0|3000|||;E|0|3001|||;E|0|3002|||;E|0|3003|||;E|0|3004|||;E|0|3005|||;E|0|3006|||"},
{"FX 302","f",0,"P|4.373,0.05,100.3|0,0.025,0;A|0|0,0,-56.318,0,1,0,0,0,-1,-1,0,0;A|0|0,0,50.352,0,1,0,0,0,-1,-1,0,0;B|2|1|305"},
{"Loose VFX 5","f",4.8,"P|17,11.8,15.4|-4.05,1.1,0.625;P|1.4,1,1.8|-3.25,1.9,0.225;P|4,1,2|-13.95,0.5,0.125;P|4,1,2|-2.95,0.5,-16.475;P|4,1,2|-2.95,0.5,14.925;P|0.2,0.2,0.2|2.75,1.3,0.025,0,1,0,-1,0,0,0,0,1;P|4,1,2|-2.95,0.5,0.525;P|59.4,3.2,8.2|27.35,1.2,0.025;A|0|0,0,0;A|2|8,8.5,6.5,0,-1,0,1,0,0,0,0,1;A|3|8,8.5,6.5,0,-1,0,1,0,0,0,0,1;A|4|8,8.5,6.5,0,-1,0,1,0,0,0,0,1;A|6|8,8.5,6.5,0,-1,0,1,0,0,0,0,1;E|0|3007|||;E|0|3008|||;E|1|3009|||;E|1|3010|||;E|1|3011|||;E|1|3012|||;E|1|3013|||;E|1|3014|||;E|0|3015|||;E|0|3016|2||;E|0|3017|||;E|0|3018|2||;E|2|3019|||;E|9|3020|||;E|3|3019|||;E|10|3020|||;E|4|3019|||;E|11|3020|||;E|5|3021|||;E|5|3022|||;E|5|3023|||;E|5|3024|||;E|6|3025|||;E|12|3026|||;E|7|3027|2||;E|7|3028|2||"},
{"Loose Part","f",0,"P|68.313,2,2|0,1,0,1,0,0,0,0,-1,0,1,0;A|0|0,0,0;A|0|-34.36,0,0,0,0,-1,0,1,0,1,0,0;A|0|34.39,0,0.084,0,0,1,0,1,0,-1,0,0;A|0|0,0,0;E|0|3029|||;E|0|3030|10|1.875|;E|0|3031|||;E|0|3032|||;E|0|3033|||;E|0|3034|||;E|1|3035|||;E|0|3036|||;E|0|3037|||;E|0|3029|||;E|0|3038|||;E|0|3039|25||;E|0|3040|10|1.875|;E|0|3041|||;E|0|3042|20|1.813|;E|0|3043|0||;E|0|3044|||;E|0|3045|10||;E|0|3046|||;E|0|3047|10|1.875|;E|0|3048|10|1.813|;E|0|3049|10||;E|0|3050|2|1.825|;E|0|3051|||;E|0|3052|3||;E|0|3053|||;E|0|3054|||;E|0|3055|20||;E|0|3056|15|1.813|;E|0|3057|2|1.825|;E|0|3058|||;E|0|3059|10|1.813|;E|0|3060|||;E|0|3061|||;E|0|3062|||;E|0|3063|20|1.813|;E|0|3064|10|1.875|;E|0|3065|||;E|0|3066|||;E|0|3067|0||;E|0|3068|||;E|0|3069|||;E|0|3031|||;E|0|3070|5||;E|2|3071|5||;E|2|3072|6||;E|2|3073|4||;E|2|3071|5||;E|2|3074|1.8125||;E|2|3075|5||;E|2|3075|5||;E|2|3076|5||;E|2|3077|20||;E|2|3078|15||;E|2|3079|5||;E|2|3080|3||;E|2|3081|5||;E|2|3082|1.8125||;E|2|3083|4||;E|2|3081|5||;E|2|3084|1.8125||;E|2|3085|4||;E|2|3086|50||;E|2|3079|5||;E|2|3087|1.8125||;E|0|3088|1.8125|1.825|;E|0|3089|10|1.813|;E|0|3065|||;E|0|3090|||;E|0|3091|10|1.813|;E|0|3092|10||;E|3|3093|25||;E|3|3094|7||;E|3|3095|||;E|3|3096|15||;E|3|3097|||;E|3|3098|||;E|3|3099|||;E|3|3100|||;E|3|3101|||;E|3|3102|4||;E|3|3103|5||;E|3|3104|||;E|3|3105|10||;E|3|3106|||;E|3|3107|||;E|3|3108|||;E|3|3109|||;E|3|3110|10||;E|3|3111|||;E|3|3112|||;E|3|3113|||;E|3|3114|25||;E|3|3115|||;E|3|3116|25||;E|3|3117|7||;E|3|3118|||;E|3|3119|||;E|3|3120|1.8125||;E|3|3121|||;E|3|3122|2||;E|3|3123|9||;E|3|3124|12||;E|3|3125|25||;E|3|3126|9||;E|3|3127|15||;E|3|3128|6||;E|3|3129|18||;E|3|3130|3||;E|3|3131|1.8125||;E|3|3132|6||;E|3|3133|5||;E|3|3134|1.8125||;E|3|3135|1.8125||;E|3|3136|1.8125||;E|3|3137|1.8125||;E|3|3138|4||;E|3|3139|1.8125||;E|3|3140|15||;E|3|3141|5||;E|3|3142|20||;E|3|3143|6||;E|3|3144|12||;E|3|3145|35.9765625||;E|3|3146|4||;E|0|3147|45.9765625||;E|0|3148|10|1.813|;E|0|3034|||;E|0|3149|||;E|0|3150|10||;E|0|3151|1.8125||;E|4|3152|25|1.835|2;E|4|3153|25|1.835|;E|4|3154|25|1.835|;L|4|1,12|1,0,0;E|4|3155|25|1.835|2;E|4|3156|25|1.835|;E|4|3157|25|1.835|;E|4|3158|25|1.835|;E|4|3159|25|1.835|2;E|4|3160|25|1.835|2;E|4|3161|25|1.835|;E|4|3162|25|1.835|2;E|4|3163|25|1.835|2;E|4|3164|25|1.835|2;E|4|3165|25|1.835|;E|4|3166|25|1.835|2;E|4|3167|25|1.835|2;E|4|3168|25|1.835|2;E|4|3169|25|1.835|2;E|4|3170|25|1.835|;E|4|3171|25|1.835|;E|4|3172|25|1.835|;E|4|3173|25|1.835|;E|4|3174|25|1.835|;E|4|3175|25|1.835|;E|0|3176|||"},
{"Loose VFX 1","f",1.671,"P|4,5,3|0,1,0;A|0|-0.51,-2.61,0,-1,0,0,0,1,0,0,0,-1;A|0|0.33,9.89,5.99,0,-1,0,1,0,0,0,0,1;A|0|3.08,8.59,4.11,0,-1,0,1,0,0,0,0,1;A|0|-0.08,1.72,0,-1,0,0,0,1,0,0,0,-1;A|0|-1.5,-0.44,0,-1,0,0,0,1,0,0,0,-1;A|0|-0.08,-0.01,0,-1,0,0,0,1,0,0,0,-1;A|0|0.33,11.62,3.32,0,-1,0,1,0,0,0,0,1;A|0|1.41,-0.44,0,-1,0,0,0,1,0,0,0,-1;A|0|-2.76,8.68,4.11,0,-1,0,1,0,0,0,0,1;A|0|-4.54,6.9,1.63,0,-1,0,1,0,0,0,0,1;A|0|0.434,-2.4,0,-1,0,0,0,1,0,0,0,-1;A|0|5.2,6.9,1.9,0,-1,0,1,0,0,0,0,1;E|2|3177|||;E|3|3178|||;E|3|3177|||;E|3|3179|||;E|4|3179|||;E|4|3178|||;E|5|3178|||;E|5|3179|||;E|6|3178|||;E|6|3179|||;E|7|3177|||;E|8|3178|||;E|8|3179|||;E|9|3177|||;E|10|3178|||;E|10|3177|||;E|10|3179|||;E|12|3178|||;E|12|3177|||;E|12|3179|||;B|1|10|306;B|4|7|306;B|5|9|306;B|6|2|306;B|8|3|306;B|11|12|306"},
{"Loose VFX 3","f",0,"P|4,1,2|42.316,0.5,10.549;P|4,1,2|-6.729,3.3,-1.112,-1,0,0,0,0,-1,0,-1,0;P|1.6,1,1.4|-10.529,0.5,-2.412;P|4,1,2|-10.529,7.9,-4.112;P|4,1,2|-14.529,3.3,-2.912,1,0,0,0,0,-1,0,1,0;E|1|3180|||;E|2|3181|||;E|3|3182|||;E|4|3180|||"},
{"Loose VFX 4","f",10.074,"P|1,1,1|0,0.5,0;A|0|0,0,0;E|1|3183|||;E|1|3184|||;E|1|3185|||;E|1|3186|||;E|1|3187|||;E|1|3188|||;E|1|3189|||;E|1|3190|||;E|1|3191|||;E|1|3192|||;L|1|0,0|0.66667,0,1;E|1|3193|||;E|1|3194|||;E|1|3195|1.8125||2;E|1|3196|1.8125||;L|1|4,25|0.73725,0.39216,0.96471;E|1|3197|||;E|1|3198|10||;E|1|3199|||;L|1|1,16|0.61176,0.43137,1;E|1|3200|||;E|1|3201|||;E|1|3202|1.8125||;E|1|3203|||;E|1|3204|||;E|1|3205|1.8125||2;E|1|3206|||;E|1|3207|||;E|1|3208|||;E|1|3202|1.8125||;E|1|3209|||;E|1|3210|||;E|1|3211|||;E|1|3212|1.8125||;E|1|3213|1.8125||;E|1|3214|||;E|1|3215|||;E|1|3216|||;E|1|3217|||;E|1|3218|||;E|1|3219|||;E|1|3220|||;E|1|3213|1.8125||;E|1|3198|10||;E|1|3221|||;E|1|3222|||;E|1|3223|||;E|1|3224|||;E|1|3212|1.8125||;E|1|3225|||;E|1|3226|||;E|1|3227|||;E|1|3228|||;E|1|3229|||;E|1|3196|1.8125||;E|1|3230|1.8125||2;E|1|3231|2||;E|1|3232|||;E|1|3233|||;E|1|3234|||;E|1|3235|||;E|1|3236|||;E|1|3237|2||;E|1|3238|||;E|1|3239|||;E|1|3240|||"},
{"Loose VFX 2","f",5.426,"P|3.5,3.5,3.5|0,1,0;A|0|4.004,0,-0.008,0,0,-1,-1,0,0,0,1,0;A|0|-17,0,0,0,0,-1,0,1,0,1,0,0;A|0|4.004,0,-0.008,0,0,-1,1,0,0,0,-1,0;A|0|0,0,0,0,0,-1,0,1,0,1,0,0;A|0|-6.717,0,-0.008,0,0,-1,-1,0,0,0,1,0;A|0|0,0,0,0,0,-1,0,1,0,1,0,0;A|0|-6.564,0.284,0.099,0.9998,-0.0211,0,-0.0211,-0.9998,0.0009,0,-0.0009,-1;A|0|-6.717,0,-0.008,0,0,-1,0,1,0,1,0,0;A|0|2.735,-0.063,3.189,0.9998,-0.0211,0,-0.0211,-0.9998,0.0009,0,-0.0009,-1;A|0|-22,0,0,0,0,-1,0,1,0,1,0,0;A|0|0,0,0,0,0,-1,0,1,0,1,0,0;A|0|4.004,0,-0.008,0,0,-1,0,-1,0,-1,0,0;A|0|4.004,0,-0.008,0,0,-1,0,1,0,1,0,0;A|0|-26,0,0,0,0,-1,0,1,0,1,0,0;A|0|-6.717,0,-0.008,0,0,-1,1,0,0,0,-1,0;A|0|0,0,0,0,0,-1,0,1,0,1,0,0;A|0|-6.567,0.136,-0.198,0.9998,0.0211,0,-0.0211,0.9998,-0.0004,0,0.0004,1;A|0|-6.717,0,-0.008,0,0,-1,0,-1,0,-1,0,0;A|0|2.738,0.088,-3.216,0.9998,0.0211,0,-0.0211,0.9998,-0.0004,0,0.0004,1;E|0|3241|1.8125||2;E|0|3242|1.8125||2;E|4|3243|||;E|4|3244|||;E|4|3245|||;E|4|3245|||;E|4|3246|||;E|4|3247|||;E|4|3248|||;E|4|3249|||;E|4|3250|||;E|0|3251|||;E|0|3252|1.8125||2;E|6|3253|||;E|0|3254|||;E|11|3255|15||;L|0|2,21|0.32157,0.58039,1;E|0|3245|||;E|16|3256|||;E|0|3245|||;B|7|9|307;B|17|19|307;B|13|8|308;B|12|18|309;B|1|5|309;B|3|15|309;B|16|10|310;B|16|2|311;B|16|14|312;B|13|8|309"},
{"Loose electricity","f",1.2,"P|5.4,4.4,5.4|0,1,0;E|0|3257|||"},
{"Loose explosion animation","f",-0.005,"P|2.8,1.8,2.4|0,0.9,0;E|0|3258|10||;E|0|3259|||;E|0|3260|||;E|0|3261|4||;E|0|3262|||;E|0|3263|1.8125||"},
{"Loose Fusion","f",4.3,"P|3.5,3.5,3.5|0,1,0;A|0|0,0,0;A|0|1.046,0.198,-14.344,0,0,-1,-0.0212,0.9998,0,0.9998,0.0212,0;A|0|0.768,0,-14.563,0,-1,0,-1,0,0,0,0,-1;A|0|0.768,0,3.083,1,0,0,0,-1,0,0,0,-1;A|0|5.451,0.128,-0.765,0,0,-1,-0.0212,0.9998,0,0.9998,0.0212,0;A|0|-3.897,-0.093,-0.769,0,0,1,-0.0212,-0.9998,0,0.9998,-0.0212,0;A|0|0.613,0.414,-14.339,0,0,1,-0.0212,-0.9998,0,0.9998,-0.0212,0;A|0|0.768,0,-14.563,-1,0,0,0,1,0,0,0,-1;A|0|0.768,0,3.083,-1,0,0,0,1,0,0,0,-1;A|0|0.768,0,3.083,0,1,0,1,0,0,0,0,-1;A|0|0.768,0,3.083,0,-1,0,-1,0,0,0,0,-1;A|0|0.768,0,-14.563,0,1,0,1,0,0,0,0,-1;A|0|0.768,0,-14.563,1,0,0,0,-1,0,0,0,-1;E|1|3264|||;E|1|3265|||;E|1|3266|||;E|1|3267|||;E|1|3268|||;E|1|3269|||;E|1|3270|||;E|1|3271|||;E|1|3272|||;E|1|3273|||;E|1|3274|||;E|0|3275|1.8125||2;E|0|3276|1.8125||2;L|0|0,0|0.66667,0,1;E|0|3277|1.8125||2;E|0|3211|||;B|10|12|313;B|11|3|313;B|4|13|313;B|7|6|314;B|9|8|313;B|2|5|314;B|9|8|315"},
{"Rig W1","r",0,"R|LLeg|1,2,1;R|Torso|2,2,1;R|LArm|1,2,1;R|RLeg|1,2,1;R|RArm|1,2,1;R|HRP|2,2,1;R|Head|2,1,1;A|0|0,-1,0;A|1|1,1,0;A|1|0,0,-0.5;A|1|-1,1,0;A|1|0,-1,-0.5;A|1|0,1,0;A|1|0,-1,0;A|1|0,-3.41,2.01,0.9973,0.0714,0.0153,-0.072,0.9276,0.3665,0.0119,-0.3666,0.9303;A|1|0,0,0.5;A|1|0,-2.85,0.75;A|1|0,0.49,0.65;A|1|0,-1,0.5;A|2|0,1,0;A|2|0,-1,0;A|3|0,-1,0;A|4|0,1,0;A|4|0,-1,0;A|5|0,0,0;A|6|0,0,0;A|6|0,0,-0.6;A|6|0,0.6,0;A|6|0,0.6,0;E|1|3278|||;E|14|3279|35.9765625||;E|14|3280|35.9765625||;E|14|3281|15||;E|14|3282|15||;E|14|3283|35.9765625||;E|14|3284|15||;E|14|3285|25||;E|1|3286|||;E|1|3287|||;T|17|16|9;T|17|16|10"},
{"Rig W2","r",0,"R|Torso|2,2,1;P|4,13.5,4|-0.045,3.048,-0.12,-1,0,0,0,-1,0,0,0,1;R|RArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|LArm|1,2,1;R|Head|2,1,1;R|HRP|2,2,1;A|0|2.854,4.269,0.543,0.8808,-0.3641,-0.3027,0.4292,0.884,0.1853,0.2002,-0.2931,0.9349;A|0|0.004,1.897,-0.786,0.8925,0.4162,-0.1736,-0.4226,0.9063,0,0.1573,0.0734,0.9848;A|0|1.168,1.013,0.062,-0.5397,-0.3086,0.7832,-0.5268,0.8495,-0.0282,-0.6567,-0.4278,-0.6211;A|0|-1,1,0;A|0|-0.165,-0.9,-0.075,0,0,-1,0,1,0,1,0,0;A|0|0,-1,0;A|0|-0.983,2.708,0.279,0.4166,0.4678,-0.7795,0.3258,0.7236,0.6084,0.8487,-0.5075,0.149;A|0|0,0,0.5;A|0|0,-0.33,0;A|0|1,1,0;A|0|0,-1,0.5;A|1|0.004,6.004,0,0,1,0,-1,0,0,0,0,1;A|1|0,-1.374,0;A|1|-0.004,4.122,0.185,1,0,0,0,-1,0,0,0,-1;A|1|0.004,-17.246,0,0,1,0,-1,0,0,0,0,1;A|0|-1.106,1.156,-0.012,0.8925,0.4162,-0.1736,-0.4226,0.9063,0,0.1573,0.0734,0.9848;A|0|0,1,0;A|0|0,0,0;A|0|-2.944,4.251,0.546,-0.8365,0.3653,-0.4084,0.3584,0.9286,0.0965,0.4145,-0.0657,-0.9077;A|0|0,-1,-0.5;A|0|0,0,-0.5;A|2|0,-1,0;A|2|0,1,0;A|3|0,-1,0;A|4|0,-1,0;A|5|0,1,0;A|5|0,-1,0;A|6|0,0.6,0;A|6|0,0.6,0;A|6|0,0,-0.6;A|6|0,0,0;A|7|0,-2.341,0;A|7|0,0,0;E|12|3288|||;L|0|1,8|0.043137,0.92157,1;E|16|3289|0||;E|16|3290|||2;E|16|3291|||2;E|16|3292|||;E|16|3293|0||;E|1|3294|10||;E|1|3295|15||;E|19|3296|3||;E|19|3296|3||;E|1|3297|10||;E|20|3298|0||;E|20|3299|0||;E|1|3300|15||;E|21|3301|2||;E|21|3301|2||;E|25|3302|0||;E|25|3303|0||;E|6|3304|||;E|39|3305|0||;E|39|3306|0||;B|9|14|316;B|10|8|317;B|22|19|318;B|22|19|319;B|22|19|320;B|22|19|321;B|23|26|317"},
{"Rig W3","r",0,"R|LArm|1,2,1;R|Head|2,1,1;R|HRP|2,2,1;R|RArm|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LLeg|1,2,1;A|0|0.05,-0.95,0;A|0|0,1,0;A|0|0,-1,0;A|1|0,0.6,0;A|1|0,0,-0.6;A|1|-0.115,0.411,-0.6;A|1|0,0.6,0;A|1|0,0,0;A|1|0.103,0.411,-0.6;A|2|0,0,0;A|3|0,1,0;A|3|0,-1,0;A|4|0,0,0;A|4|-1,1,0;A|4|0,-1.737,0.027,1,0,0,0,0,1,0,-1,0;A|4|0,0,0.5;A|4|1,1,0;A|4|0,-1,0;A|4|0,-1,-0.5;A|4|0,-1,0.5;A|4|0,-2.983,0.027,1,0,0,0,0,1,0,-1,0;A|4|0,0,-0.5;A|4|0,1,0;A|5|0,-1,0;A|6|0,-1,0;E|7|3307|25||;E|7|3308|25||;E|7|3309|5||;E|7|3310|25||;E|12|3311|||;E|12|3312|2||;E|15|3312|2||;E|15|3311|||;E|19|3313|||;E|19|3314|||;E|19|3315|||;E|19|3316|||;E|19|3317|||;E|4|3318|||;E|21|3319|||;E|21|3320|||;E|27|3321|||"},
{"Rig W4","r",0,"R|LArm|1,2,1;R|RLeg|1,2,1;R|Head|2,1,1;R|LLeg|1,2,1;R|RArm|1,2,1;R|HRP|2,2,1;R|Torso|2,2,1;A|0|0,1,0;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0.6,0;A|2|0,0.6,0;A|2|0.103,0.411,-0.6;A|2|0,0,-0.6;A|2|0,0,0;A|2|-0.115,0.411,-0.6;A|3|0,-1,0;A|4|0,1,0;A|4|0,-1,0;A|5|0,0,0;A|6|0,-1,0;A|6|0,-1,-0.5;A|6|1,1,0;A|6|0,0,0;A|6|0,-0.93,0;A|6|0,0,-0.5;A|6|-1,1,0;A|6|0,-3.45,0,1,0,0,0,0,1,0,-1,0;A|6|0,-1,0.5;A|6|0,1,0;A|6|0,0,0.5;E|12|3322|2||;E|15|3322|2||;E|6|3323|25||;E|6|3324|||;E|6|3325|||;E|23|3326|2|1.875|;E|24|3327|25||;E|24|3328|15||;E|24|3329|20|1.813|;E|24|3330|3||;E|24|3331|25||;E|24|3332|2|1.875|;E|6|3333|2||;E|6|3322|2||;E|6|3334|||;E|27|3285|25||;E|27|3282|15||;E|27|3284|15||;E|27|3279|35.9765625||;E|27|3281|15||;E|27|3283|35.9765625||;E|27|3280|35.9765625||;E|6|3335|||"},
{"Rig W5","r",0,"R|HRP|2,2,1;R|Head|2,1,1;R|LArm|1,2,1;R|RArm|1,2,1;R|Torso|2,2,1;R|RLeg|1,2,1;R|LLeg|1,2,1;A|0|0,0,0;A|1|0,0.6,0;A|1|0,0,-0.6;A|1|-0.13,0.28,-0.5;A|1|0,0.6,0;A|1|0.11,0.28,-0.5;A|1|0,0,0;A|2|0,-1,0;A|2|0,1,0;A|3|0,1,0;A|3|0,-1,0;A|3|5.298,-2.469,4.56,0.8121,0.4107,-0.4145,-0.5806,0.639,-0.5045,0.0577,0.6504,0.7574;A|3|5.327,3.014,4.689,0.96,0.0901,-0.2652,-0.1643,0.948,-0.2727,0.2269,0.3053,0.9248;A|3|-0.437,-0.697,-0.303,-0.4806,0.4736,0.738,0.7111,0.703,0.012,-0.5131,0.5306,-0.6747;A|3|0,-0.82,0;A|3|-0.212,0.436,-0.037,-0.6611,0.1354,0.738,0.2135,0.9769,0.012,-0.7193,0.1655,-0.6747;A|4|0,-1,0.5;A|4|1,1,0;A|4|0,0,0.5;A|4|0,-1,0;A|4|0,1,0;A|4|0,-1,-0.5;A|4|-1,1,0;A|4|0,0,-0.5;A|5|0,-1,0;A|6|0,-1,0;L|10|1,3|0.28627,1,0.97647;E|10|3336|||;E|10|3322|2||;E|12|3336|||;L|12|1,3|0.28627,1,0.97647;E|12|3322|2||;E|3|3337|||;E|3|3338|30||;E|3|3339|||;E|3|3333|2||;E|3|3322|2||;E|3|3334|||;E|21|3332|2|1.875|;E|21|3340|||;E|21|3331|25||;E|21|3327|25||;E|21|3329|20|1.813|;E|21|3330|3||;E|21|3335|||;E|21|3341|||;E|21|3328|15||;E|21|3342|15||;E|3|3343|30||;E|3|3344|30||;E|4|3345|||2;E|4|3346|||2;B|20|18|322;B|22|19|322"},
{"Rig W6","r",0,"R|RLeg|1,2,1;R|LLeg|1,2,1;R|LArm|1,2,1;R|RArm|1,2,1;R|Torso|2,2,1;P|4,1,2|0,2.482,-0.027;R|HRP|2,2,1;R|Head|2,1,1;A|0|0,0,0;A|1|0,0,0;A|2|0,0,0;A|2|0,1,0;A|3|0,1,0;A|3|0,0,0;A|4|0,-1,-0.5;A|4|2,2.6,0;A|4|0,0,-0.5;A|4|-1,1,0;A|4|-4,-0.4,0;A|4|0,-0.4,0;A|4|0,1,0;A|4|1,1,0;A|4|0,0,0.5;A|4|4,-0.4,0;A|4|0,-1,0.5;A|4|-2,2.6,0;A|4|0,0,0;A|4|0,-1,0;A|4|0,0,0;A|6|0,0,0;A|7|0,0,-0.6;A|7|0,0,0;A|7|0,0,0;A|7|0,0.6,0;A|7|0,0.6,0;E|8|3347|0||;E|8|3348|0||;E|0|3349|||;E|1|3349|||;E|9|3347|0||;E|9|3348|0||;E|10|3347|0||;E|10|3348|0||;E|2|3349|||;E|13|3347|0||;E|13|3348|0||;E|3|3349|||;E|5|3350|0||;E|15|3351|||;E|18|3352|||;E|19|3347|0||;E|19|3348|0||;E|23|3353|||;E|4|3349|||;E|25|3354|||;E|26|3355|0||;E|26|3356|0||;E|26|3357|0||;E|26|3358|0||;E|26|3359|0||;E|26|3360|0||;E|26|3361|0||;E|28|3348|0||;E|28|3347|0||;E|29|3347|0||;E|29|3348|0||;E|6|3349|||;E|31|3348|0||;E|31|3347|0||;E|7|3349|||"},
{"Rig W7","r",0,"R|RLeg|1,2,1;R|LLeg|1,2,1;R|Head|2,1,1;R|HRP|2,2,1;R|Torso|2,2,1;R|RArm|1,2,1;R|LArm|1,2,1;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0.6,0;A|2|0,0,0;A|2|0,0.6,0;A|2|0,0,-0.6;A|3|0,0,0;A|4|-1,1,0;A|4|-5.77,5.94,-0.98;A|4|0.03,3.21,2.38;A|4|1,1,0;A|4|0,-1,0.5;A|4|0,0,0.5;A|4|-3.02,5.94,6.06;A|4|3.63,0,0.76;A|4|0.09,5.94,-5.5;A|4|-3.56,0,0.76;A|4|0,-1,-0.5;A|4|-2.412,2.357,1.401;A|4|0,0,-0.5;A|4|6.13,5.94,-0.33;A|4|0,-1,0;A|4|0,1,0;A|4|3.97,5.94,6.03;A|4|2.03,2.23,1.38;A|5|0,1,0;A|5|0,-1,0;A|6|0,-1,0;A|6|0,1,0;E|15|3362|1.8125||;E|16|3363|||;E|16|3364|1.8125||;E|16|3365|2||;E|16|3366|2||;E|16|3367|2||;E|20|3362|1.8125||;E|21|3367|2||;E|21|3366|2||;E|21|3364|1.8125||;E|21|3365|2||;E|21|3363|||;E|22|3362|1.8125||;E|23|3367|2||;E|23|3363|||;E|23|3365|2||;E|23|3366|2||;E|23|3364|1.8125||;E|25|3365|2||;E|25|3366|2||;E|25|3367|2||;E|25|3364|1.8125||;E|25|3363|||;E|27|3362|1.8125||;E|30|3362|1.8125||;E|31|3366|2||;E|31|3365|2||;E|31|3367|2||;E|31|3363|||;E|31|3364|1.8125||"},
{"Rig W8","r",0,"R|LArm|1,2,1;R|Head|2,1,1;R|RArm|1,2,1;R|LLeg|1,2,1;R|RLeg|1,2,1;R|Torso|2,2,1;R|HRP|2,2,1;A|0|0,-1,0;A|0|0,1,0;A|1|0,0,-0.6;A|1|0,0.6,0;A|1|0,0,0;A|1|0,0.6,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,-1,0;A|4|0,-1,0;A|5|1,1,0;A|5|0,0,-0.5;A|5|-1,1,0;A|5|0,1,0;A|5|0,-1,0.5;A|5|0,-1,-0.5;A|5|0,0,0.5;A|5|0,-1,0;A|5|0,-0.33,0;A|6|0,0,0;A|6|0,-2.341,0;E|1|3368|||;E|5|3369|||2;E|5|3370|||2;E|25|3371|||;E|25|3372|0||;E|25|3373|0||;E|27|3374|0||;E|27|3375|0||"},
{"Rig W9","r",0,"R|LArm|1,2,1;R|LLeg|1,2,1;R|RArm|1,2,1;R|HRP|2,2,1;R|Head|2,1,1;R|RLeg|1,2,1;R|Torso|2,2,1;A|0|0,-1,0;A|0|0,1,0;A|1|0,-1,0;A|2|0,1,0;A|2|0,-1,0;A|3|0,-2.341,0;A|3|0,0,0;A|4|0,0,-0.6;A|4|0,0.6,0;A|4|0,0.6,0;A|4|0,0,0;A|5|0,-1,0;A|6|1,1,0;A|6|-1,1,0;A|6|0,0,-0.5;A|6|0,-0.33,0;A|6|0,-1,0;A|6|0,0,0.5;A|6|0,1,0;A|6|0,-1,-0.5;A|6|0,-1,0.5;E|12|3376|0||;E|12|3377|0||;E|4|3378|||;E|22|3379|||;E|22|3380|||2;E|22|3381|0||;E|22|3382|0||;E|22|3383|||2"},
{"Rig W10","r",0,"R|LLeg|1,2,1;R|RLeg|1,2,1;R|HRP|2,2,1;R|Head|2,1,1;R|RArm|1,2,1;R|Torso|2,2,1;R|LArm|1,2,1;A|0|0,-1,0;A|1|0,-1,0;A|2|0,0,0;A|2|0,-2.341,0;A|3|0,0.6,0;A|3|0,0,-0.6;A|3|0,0,0;A|3|0,0.6,0;A|4|0,1,0;A|4|0,-1,0;A|5|-1,1,0;A|5|0,1,0;A|5|0,0,-0.5;A|5|0.004,1.897,-0.786,0.8925,0.4162,-0.1736,-0.4226,0.9063,0,0.1573,0.0734,0.9848;A|5|2.854,4.269,0.543,0.8808,-0.3641,-0.3027,0.4292,0.884,0.1853,0.2002,-0.2931,0.9349;A|5|0,-1,0;A|5|0,-1,0.5;A|5|-0.165,-0.9,-0.075,0,0,-1,0,1,0,1,0,0;A|5|0,-0.33,0;A|5|-2.944,4.251,0.546,-0.8365,0.3653,-0.4084,0.3584,0.9286,0.0965,0.4145,-0.0657,-0.9077;A|5|-1.106,1.156,-0.012,0.8925,0.4162,-0.1736,-0.4226,0.9063,0,0.1573,0.0734,0.9848;A|5|1.168,1.013,0.062,-0.5397,-0.3086,0.7832,-0.5268,0.8495,-0.0282,-0.6567,-0.4278,-0.6211;A|5|-0.983,2.708,0.279,0.4166,0.4678,-0.7795,0.3258,0.7236,0.6084,0.8487,-0.5075,0.149;A|5|1,1,0;A|5|0,-1,-0.5;A|5|0,0,0.5;A|6|0,-1,0;A|6|0,1,0;E|10|3384|0||;E|10|3385|0||;E|3|3386|||;L|5|1,8|0.047059,1,0.44314;E|24|3387|||;E|25|3388|0||;E|25|3389|||2;E|25|3390|||;E|25|3391|||2;E|25|3392|0||;B|20|29|323;B|27|26|324;B|28|21|324"}
},
}
end

function Pl.vfx.install()
    local DATA = Pl.vfx.data()
    local ContentProvider = game:GetService("ContentProvider")
    local FAV = {}
    local S = { want = {}, wantTrail = nil, recs = {}, trail = nil, prev = nil, prevToken = 0, sel = 1, list = {}, page = 1, status = nil }
    -- ---------------------------------------------------------------------------------------------------
    -- small helpers
    -- ---------------------------------------------------------------------------------------------------
    local function split(s, sep)
        local out, n = {}, 0
        if s == nil or s == "" then return out end
        local start = 1
        while true do
            local i, j = string.find(s, sep, start, true)
            if not i then
                n = n + 1
                out[n] = string.sub(s, start)
                break
            end
            n = n + 1
            out[n] = string.sub(s, start, i - 1)
            start = j + 1
        end
        return out
    end

    local function num(s) return tonumber(s) or 0 end

    local function setp(obj, prop, value)
        pcall(function() obj[prop] = value end)
    end

    local function say(text)
        if S.status then S.status.Text = text end
    end

    local LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

    -- a sparse tuple is the list of fields that differ from the most common value ("modes")
    local function fieldsFrom(modes, tuple)
        local f = {}
        for i = 1, #modes do f[i] = modes[i] end
        if tuple ~= nil and tuple ~= "" then
            for _, part in ipairs(split(tuple, ".")) do
                local idx = string.find(LETTERS, string.sub(part, 1, 1), 1, true)
                local vi = tonumber(string.sub(part, 2), 36)
                if idx and vi then f[idx] = DATA.V[vi] or "" end
            end
        end
        return f
    end

    local cacheE, cacheB, cacheT = {}, {}, {}
    local function emitterFields(i)
        local c = cacheE[i]
        if not c then c = fieldsFrom(DATA.ME, DATA.E[i]); cacheE[i] = c end
        return c
    end
    local function beamFields(i)
        local c = cacheB[i]
        if not c then c = fieldsFrom(DATA.MB, DATA.B[i]); cacheB[i] = c end
        return c
    end
    local function trailFields(i)
        local c = cacheT[i]
        if not c then c = fieldsFrom(DATA.MT, DATA.T[i]); cacheT[i] = c end
        return c
    end

    local function parseNR(s)
        local c = split(s, ",")
        if #c < 2 then return nil end
        return NumberRange.new(num(c[1]), num(c[2]))
    end
    local function parseV3(s)
        local c = split(s, ",")
        return Vector3.new(num(c[1]), num(c[2]), num(c[3]))
    end
    local function parseV2(s)
        local c = split(s, ",")
        return Vector2.new(num(c[1]), num(c[2]))
    end

    local function nsPoints(s)
        local pts = {}
        for _, k in ipairs(split(s, ";")) do
            local c = split(k, ",")
            pts[#pts + 1] = { num(c[1]), num(c[2]), num(c[3]) }
        end
        return pts
    end
    local function csPoints(s)
        local pts = {}
        for _, k in ipairs(split(s, ";")) do
            local c = split(k, ",")
            pts[#pts + 1] = { num(c[1]), num(c[2]), num(c[3]), num(c[4]) }
        end
        return pts
    end

    local function buildNS(pts, mul)
        if #pts == 0 then return NumberSequence.new(0) end
        local kp = {}
        for i, p in ipairs(pts) do
            local t = p[1]
            if i == 1 then t = 0 end
            if i == #pts then t = 1 end
            kp[i] = NumberSequenceKeypoint.new(t, p[2] * mul, math.abs(p[3] * mul))
        end
        if #kp == 1 then kp[2] = NumberSequenceKeypoint.new(1, pts[1][2] * mul, 0) end
        return NumberSequence.new(kp)
    end

    local function buildCS(pts, hue)
        if #pts == 0 then return ColorSequence.new(Color3.new(1, 1, 1)) end
        local kp = {}
        for i, p in ipairs(pts) do
            local t = p[1]
            if i == 1 then t = 0 end
            if i == #pts then t = 1 end
            local c = Color3.new(math.clamp(p[2], 0, 1), math.clamp(p[3], 0, 1), math.clamp(p[4], 0, 1))
            if hue ~= 0 then
                local h, s, v = Color3.toHSV(c)
                c = Color3.fromHSV((h + hue) % 1, s, v)
            end
            kp[i] = ColorSequenceKeypoint.new(t, c)
        end
        if #kp == 1 then kp[2] = ColorSequenceKeypoint.new(1, kp[1].Value) end
        return ColorSequence.new(kp)
    end

    local function enumOf(enumType, v)
        local ok, r = pcall(function() return enumType:FromValue(math.floor(num(v))) end)
        if ok then return r end
        return nil
    end
    local function enumPut(obj, prop, enumName, v)
        local ok, et = pcall(function() return Enum[enumName] end)
        if not (ok and et) then return end
        local item = enumOf(et, v)
        if item then setp(obj, prop, item) end
    end

    local function clampSize(v) return math.clamp(v, 0.05, 512) end

    local function cfFrom(csv, scale)
        local c = split(csv, ",")
        local x, y, z = num(c[1]) * scale, num(c[2]) * scale, num(c[3]) * scale
        if #c >= 12 then
            return CFrame.new(x, y, z, num(c[4]), num(c[5]), num(c[6]), num(c[7]), num(c[8]), num(c[9]), num(c[10]), num(c[11]), num(c[12]))
        end
        return CFrame.new(x, y, z)
    end

    local function tex(id)
        if id == nil or id == "" then return "" end
        return "rbxassetid://" .. id
    end

    local function currentHue(extra)
        local h = (extra or 0) / 360
        if F.vxRainbow then h = h + (os.clock() * 0.15) % 1 end
        return h
    end

    -- ---------------------------------------------------------------------------------------------------
    -- character access
    -- ---------------------------------------------------------------------------------------------------
    local ROLE = {
        HRP = { "HumanoidRootPart" }, Torso = { "UpperTorso", "Torso" }, Head = { "Head" },
        RArm = { "RightUpperArm", "Right Arm" }, LArm = { "LeftUpperArm", "Left Arm" },
        RLeg = { "RightUpperLeg", "Right Leg" }, LLeg = { "LeftUpperLeg", "Left Leg" },
    }
    local function limb(char, names)
        for _, n in ipairs(names) do
            local p = char:FindFirstChild(n)
            if p and p:IsA("BasePart") then return p end
        end
        return nil
    end
    local function getChar()
        local char = lp.Character
        if not char then return nil end
        local root = char:FindFirstChild("HumanoidRootPart")
        local hum = char:FindFirstChildOfClass("Humanoid")
        if not (root and root:IsA("BasePart")) then return nil end
        return char, root, hum
    end

    -- ---------------------------------------------------------------------------------------------------
    -- property writers (every write is pcall'd, so one bad property never aborts an effect)
    -- ---------------------------------------------------------------------------------------------------
    local function registerColor(rec, obj, pts)
        rec.cols[#rec.cols + 1] = { obj, pts }
    end

    local function paintEmitter(em, f, rec, hueDeg)
        local scale, rateMul = F.vxScale, F.vxRate
        setp(em, "Texture", tex(f[32]))
        setp(em, "Acceleration", parseV3(f[1]) * scale)
        setp(em, "Brightness", num(f[2]))
        local cpts = csPoints(f[3])
        setp(em, "Color", buildCS(cpts, currentHue(hueDeg)))
        registerColor(rec, em, cpts)
        setp(em, "Drag", num(f[4]))
        enumPut(em, "EmissionDirection", "NormalId", f[5])
        setp(em, "Enabled", f[6] == "1")
        local fr = parseNR(f[7]); if fr then setp(em, "FlipbookFramerate", fr) end
        enumPut(em, "FlipbookLayout", "ParticleFlipbookLayout", f[8])
        enumPut(em, "FlipbookMode", "ParticleFlipbookMode", f[9])
        setp(em, "FlipbookStartRandom", f[10] == "1")
        local lt = parseNR(f[11]); if lt then setp(em, "Lifetime", lt) end
        setp(em, "LightEmission", num(f[12]))
        setp(em, "LightInfluence", num(f[13]))
        setp(em, "LockedToPart", f[14] == "1")
        enumPut(em, "Orientation", "ParticleOrientation", f[15])
        setp(em, "Rate", num(f[16]) * rateMul)
        local rs = parseNR(f[17]); if rs then setp(em, "RotSpeed", rs) end
        local ro = parseNR(f[18]); if ro then setp(em, "Rotation", ro) end
        enumPut(em, "Shape", "ParticleEmitterShape", f[19])
        enumPut(em, "ShapeInOut", "ParticleEmitterShapeInOut", f[20])
        setp(em, "ShapePartial", num(f[21]))
        enumPut(em, "ShapeStyle", "ParticleEmitterShapeStyle", f[22])
        setp(em, "Size", buildNS(nsPoints(f[23]), scale))
        local sp = parseNR(f[24]); if sp then setp(em, "Speed", NumberRange.new(sp.Min * scale, sp.Max * scale)) end
        setp(em, "SpreadAngle", parseV2(f[25]))
        setp(em, "Squash", buildNS(nsPoints(f[26]), 1))
        setp(em, "TimeScale", num(f[27]))
        setp(em, "Transparency", buildNS(nsPoints(f[28]), 1))
        setp(em, "VelocityInheritance", num(f[29]))
        setp(em, "WindAffectsDrag", f[30] == "1")
        setp(em, "ZOffset", num(f[31]))
    end

    local function paintBeam(b, f, rec, hueDeg)
        local scale = F.vxScale
        setp(b, "Brightness", num(f[1]))
        local cpts = csPoints(f[2])
        setp(b, "Color", buildCS(cpts, currentHue(hueDeg)))
        registerColor(rec, b, cpts)
        setp(b, "CurveSize0", num(f[3]) * scale)
        setp(b, "CurveSize1", num(f[4]) * scale)
        setp(b, "Enabled", f[5] == "1")
        setp(b, "FaceCamera", f[6] == "1")
        setp(b, "LightEmission", num(f[7]))
        setp(b, "LightInfluence", num(f[8]))
        setp(b, "Segments", math.max(1, math.floor(num(f[9]))))
        setp(b, "Texture", tex(f[10]))
        setp(b, "TextureLength", num(f[11]))
        enumPut(b, "TextureMode", "TextureMode", f[12])
        setp(b, "TextureSpeed", num(f[13]))
        setp(b, "Transparency", buildNS(nsPoints(f[14]), 1))
        setp(b, "Width0", num(f[15]) * scale)
        setp(b, "Width1", num(f[16]) * scale)
        setp(b, "ZOffset", num(f[17]))
    end

    local function paintTrail(t, f, rec, hueDeg, lifeMul, widthMul)
        setp(t, "Brightness", num(f[1]))
        local cpts = csPoints(f[2])
        setp(t, "Color", buildCS(cpts, currentHue(hueDeg)))
        registerColor(rec, t, cpts)
        setp(t, "Enabled", f[3] == "1")
        setp(t, "FaceCamera", f[4] == "1")
        setp(t, "Lifetime", math.max(0.05, num(f[5]) * lifeMul))
        setp(t, "LightEmission", num(f[6]))
        setp(t, "LightInfluence", num(f[7]))
        setp(t, "MaxLength", num(f[8]))
        setp(t, "MinLength", num(f[9]))
        setp(t, "Texture", tex(f[10]))
        setp(t, "TextureLength", num(f[11]))
        enumPut(t, "TextureMode", "TextureMode", f[12])
        setp(t, "Transparency", buildNS(nsPoints(f[13]), 1))
        setp(t, "WidthScale", buildNS(nsPoints(f[14]), widthMul))
    end

    -- ---------------------------------------------------------------------------------------------------
    -- records: everything one aura / trail created, so it can be removed cleanly
    -- ---------------------------------------------------------------------------------------------------
    local function newRec(name)
        return { name = name, objs = {}, cols = {}, pulses = {}, textures = {}, alive = true, folder = nil }
    end

    local function track(rec, obj)
        rec.objs[#rec.objs + 1] = obj
        return obj
    end

    local function destroyRec(rec)
        if not rec then return end
        rec.alive = false
        for _, o in ipairs(rec.objs) do pcall(function() o:Destroy() end) end
        if rec.folder then pcall(function() rec.folder:Destroy() end) end
        rec.objs, rec.cols, rec.pulses = {}, {}, {}
    end

    -- texture report: counts assets that fail to load (a private or removed asset simply will not render)
    local function reportTextures(rec, label)
        local list, n = {}, 0
        for url in pairs(rec.textures) do
            n = n + 1
            list[n] = url
        end
        if n == 0 then return end
        task.spawn(function()
            local failed, total = 0, 0
            local ok = pcall(function()
                ContentProvider:PreloadAsync(list, function(_, status)
                    total = total + 1
                    if status ~= Enum.AssetFetchStatus.Success then failed = failed + 1 end
                end)
            end)
            if not ok then return end
            if failed > 0 then
                say(string.format("%s: %d of %d textures failed to load (not public / removed). Those parts will not show.", label, failed, total))
            else
                say(string.format("%s: all %d textures loaded.", label, total))
            end
        end)
    end

    -- ---------------------------------------------------------------------------------------------------
    -- auras
    -- ---------------------------------------------------------------------------------------------------
    local function emitCount(pr)
        local _, n = string.gsub(";" .. pr[4], ";E|", "")
        return n
    end

    local function buildAura(pi)
        local pr = DATA.P[pi]
        if not pr then return nil end
        local char, root, hum = getChar()
        if not root then say("No character yet.") return nil end
        local name, kind, nodeStr = pr[1], pr[2], pr[4]
        local scale = F.vxScale
        local rec = newRec(name)
        rec.pi = pi
        local folder = Instance.new("Folder")
        folder.Name = "VFXAT_" .. name
        folder.Parent = Workspace
        rec.folder = folder

        local feet = 0
        if kind == "f" then -- effect was authored on the ground: lower it to the character's feet
            if hum and hum.RigType == Enum.HumanoidRigType.R15 then feet = hum.HipHeight + root.Size.Y / 2
            elseif hum then feet = hum.HipHeight + 3
            else feet = 3 end
        end

        local inst = {}
        local recs = split(nodeStr, ";")
        for i, r in ipairs(recs) do
            local f = split(r, "|")
            local t = f[1]
            if t == "P" then
                local sz = split(f[2], ",")
                local part = Instance.new("Part")
                part.Name = "VFXHolder"
                part.Transparency = 1
                part.CanCollide = false
                part.CanQuery = false
                part.CanTouch = false
                part.Massless = true
                part.Anchored = false
                part.CastShadow = false
                part.Size = Vector3.new(clampSize(num(sz[1]) * scale), clampSize(num(sz[2]) * scale), clampSize(num(sz[3]) * scale))
                local c0 = CFrame.new(0, -feet, 0) * cfFrom(f[3], scale)
                part.CFrame = root.CFrame * c0
                part.Parent = folder
                local w = Instance.new("Weld")
                w.Part0 = root
                w.Part1 = part
                w.C0 = c0
                w.Parent = part
                inst[i] = part
            elseif t == "R" then
                local names = ROLE[f[2]]
                inst[i] = names and limb(char, names) or false
            elseif t == "A" then
                local parent = inst[(tonumber(f[2]) or -1) + 1]
                if parent then
                    local a = Instance.new("Attachment")
                    a.Name = "VFXAttach"
                    a.CFrame = cfFrom(f[3], scale)
                    a.Parent = parent
                    track(rec, a)
                    inst[i] = a
                else
                    inst[i] = false
                end
            elseif t == "E" then
                local parent = inst[(tonumber(f[2]) or -1) + 1]
                if parent then
                    local ef = emitterFields(tonumber(f[3]) or 0)
                    local em = Instance.new("ParticleEmitter")
                    paintEmitter(em, ef, rec, F.vxHue)
                    local ec = tonumber(f[4])
                    if F.vxPulse and ec then
                        em.Enabled = false
                        rec.pulses[#rec.pulses + 1] = { em = em, ec = ec, ed = tonumber(f[5]) or 0, du = tonumber(f[6]) or 0 }
                    end
                    em.Parent = parent
                    track(rec, em)
                    if ef[32] ~= "" then rec.textures["rbxassetid://" .. ef[32]] = true end
                end
            elseif t == "L" then
                local parent = inst[(tonumber(f[2]) or -1) + 1]
                if parent then
                    local bl = split(f[3], ",")
                    local col = split(f[4], ",")
                    local pl = Instance.new("PointLight")
                    pl.Brightness = num(bl[1])
                    pl.Range = math.clamp(num(bl[2]) * scale, 0, 60)
                    pl.Color = Color3.new(math.clamp(num(col[1]), 0, 1), math.clamp(num(col[2]), 0, 1), math.clamp(num(col[3]), 0, 1))
                    pl.Parent = parent
                    track(rec, pl)
                end
            elseif t == "B" or t == "T" then
                local a0 = inst[(tonumber(f[2]) or -1) + 1]
                local a1 = inst[(tonumber(f[3]) or -1) + 1]
                if a0 and a1 then
                    local idx = tonumber(f[4]) or 0
                    if t == "B" then
                        local bf = beamFields(idx)
                        local b = Instance.new("Beam")
                        paintBeam(b, bf, rec, F.vxHue)
                        b.Attachment0 = a0
                        b.Attachment1 = a1
                        b.Parent = folder
                        if bf[10] ~= "" then rec.textures["rbxassetid://" .. bf[10]] = true end
                    else
                        local tf = trailFields(idx)
                        local tr = Instance.new("Trail")
                        paintTrail(tr, tf, rec, F.vxHue, 1, 1)
                        tr.Attachment0 = a0
                        tr.Attachment1 = a1
                        tr.Parent = folder
                        if tf[10] ~= "" then rec.textures["rbxassetid://" .. tf[10]] = true end
                    end
                end
            end
        end

        -- pulse mode: replay the pack's burst emitters (EmitCount / EmitDelay / EmitDuration attributes)
        if #rec.pulses > 0 then
            task.spawn(function()
                while rec.alive do
                    for _, pu in ipairs(rec.pulses) do
                        task.delay(pu.ed, function()
                            if not rec.alive then return end
                            if pu.du > 0 then
                                pcall(function() pu.em.Enabled = true end)
                                task.delay(pu.du, function()
                                    if rec.alive then pcall(function() pu.em.Enabled = false end) end
                                end)
                            else
                                pcall(function() pu.em:Emit(math.max(1, math.floor(pu.ec * F.vxRate + 0.5))) end)
                            end
                        end)
                    end
                    task.wait(math.max(F.vxInterval, 0.5))
                end
            end)
        end
        reportTextures(rec, name)
        return rec
    end

    -- ---------------------------------------------------------------------------------------------------
    -- trails
    -- ---------------------------------------------------------------------------------------------------
    local PLACES = { "Body", "Back", "Hands", "Feet", "Hands + Feet" }

    local function anchorsFor(char, place, spread)
        local out = {}
        local root = char:FindFirstChild("HumanoidRootPart")
        local function add(part, c0, c1)
            if part then out[#out + 1] = { part, c0, c1 } end
        end
        local function across(part, hw) -- ribbon across the free end of a limb
            if part then
                local y = -part.Size.Y / 2 + 0.1
                add(part, CFrame.new(-hw, y, 0), CFrame.new(hw, y, 0))
            end
        end
        if place == "Body" then
            add(root, CFrame.new(0, spread, 0), CFrame.new(0, -spread, 0))
        elseif place == "Back" then
            add(limb(char, { "UpperTorso", "Torso" }), CFrame.new(0, spread * 0.8, 0.55), CFrame.new(0, -spread * 0.8, 0.55))
        else
            if place == "Hands" or place == "Hands + Feet" then
                across(limb(char, { "RightHand", "Right Arm" }), spread * 0.4)
                across(limb(char, { "LeftHand", "Left Arm" }), spread * 0.4)
            end
            if place == "Feet" or place == "Hands + Feet" then
                across(limb(char, { "RightFoot", "Right Leg" }), spread * 0.4)
                across(limb(char, { "LeftFoot", "Left Leg" }), spread * 0.4)
            end
        end
        return out
    end

    local function buildTrail(si)
        local ti = DATA.TS[si]
        if not ti then return nil end
        local char = getChar()
        if not char then say("No character yet.") return nil end
        local rec = newRec("Trail " .. si)
        rec.si = si
        local f = trailFields(ti)
        for _, a in ipairs(anchorsFor(char, F.vxTrailPlace, F.vxTrailSpread)) do
            local part = a[1]
            local a0 = track(rec, Instance.new("Attachment"))
            a0.Name = "VFXT0"
            a0.CFrame = a[2]
            a0.Parent = part
            local a1 = track(rec, Instance.new("Attachment"))
            a1.Name = "VFXT1"
            a1.CFrame = a[3]
            a1.Parent = part
            local tr = track(rec, Instance.new("Trail"))
            paintTrail(tr, f, rec, F.vxTrailHue, F.vxTrailLife, F.vxTrailWidth)
            tr.Attachment0 = a0
            tr.Attachment1 = a1
            tr.Parent = part
        end
        if f[10] ~= "" then rec.textures["rbxassetid://" .. f[10]] = true end
        if #rec.objs == 0 then say("Nothing to attach a trail to on this character.") end
        reportTextures(rec, "Trail " .. si)
        return rec
    end

    -- ---------------------------------------------------------------------------------------------------
    -- state: want-lists survive respawns; records are what exists right now
    -- ---------------------------------------------------------------------------------------------------
    local function clearAll()
        for _, r in ipairs(S.recs) do destroyRec(r) end
        S.recs = {}
        if S.prev then destroyRec(S.prev) S.prev = nil end
        if S.trail then destroyRec(S.trail) end
        S.trail = nil
    end

    local function rebuildAll()
        clearAll()
        for _, pi in ipairs(S.want) do
            local r = buildAura(pi)
            if r then S.recs[#S.recs + 1] = r end
        end
        if S.wantTrail then S.trail = buildTrail(S.wantTrail) end
    end

    local rebuildToken = 0
    local function rebuildSoon()
        rebuildToken = rebuildToken + 1
        local mine = rebuildToken
        task.delay(0.45, function()
            if mine == rebuildToken then rebuildAll() end
        end)
    end

    local function recolorAll()
        local function paint(rec, hueDeg)
            local h = currentHue(hueDeg)
            for _, c in ipairs(rec.cols) do
                local obj, pts = c[1], c[2]
                setp(obj, "Color", buildCS(pts, h))
            end
        end
        for _, r in ipairs(S.recs) do paint(r, F.vxHue) end
        if S.prev then paint(S.prev, F.vxHue) end
        if S.trail then paint(S.trail, F.vxTrailHue) end
    end

    local recolorTok = 0
    local function recolorSoon()
        recolorTok = recolorTok + 1
        local mine = recolorTok
        task.delay(0.08, function() if mine == recolorTok then recolorAll() end end)
    end

    -- ------------------------------------------------------------------------------------------------
    -- saved state: which auras / trail are wanted, and favorites (strings, so a config file stays readable)
    -- ------------------------------------------------------------------------------------------------
    local NAME2I = {}
    for i, pr in ipairs(DATA.P) do NAME2I[pr[1]] = i end

    local function syncSaved()
        local names = {}
        for _, pi in ipairs(S.want) do names[#names + 1] = DATA.P[pi][1] end
        F.vxAuras = table.concat(names, ",")
        F.vxTrail = S.wantTrail or 0
    end
    local function syncFavs()
        local names = {}
        for n in pairs(FAV) do names[#names + 1] = n end
        table.sort(names)
        F.vxFavs = table.concat(names, ",")
    end

    local function applyAura(pi)
        if not F.vxStack then
            for _, r in ipairs(S.recs) do destroyRec(r) end
            S.recs, S.want = {}, {}
        end
        for _, w in ipairs(S.want) do if w == pi then return end end
        local r = buildAura(pi)
        if r then
            S.recs[#S.recs + 1] = r
            S.want[#S.want + 1] = pi
            say("Aura on: " .. DATA.P[pi][1] .. "  (" .. emitCount(DATA.P[pi]) .. " emitters)")
        end
        syncSaved()
    end
    local function removeAuras()
        for _, r in ipairs(S.recs) do destroyRec(r) end
        S.recs, S.want = {}, {}
        syncSaved()
        say("Auras removed.")
    end
    local function applyTrail(si)
        if S.trail then destroyRec(S.trail) end
        S.wantTrail = si
        S.trail = buildTrail(si)
        syncSaved()
    end
    local function removeTrail()
        if S.trail then destroyRec(S.trail) end
        S.trail, S.wantTrail = nil, nil
        syncSaved()
        say("Trail removed.")
    end

    -- preview: the aura plays on your character for a few seconds on top of whatever is active, then goes away
    local function stopPreview()
        S.prevToken = S.prevToken + 1
        if S.prev then destroyRec(S.prev) S.prev = nil end
    end
    local function startPreview(pi)
        stopPreview()
        local r = buildAura(pi)
        if not r then return end
        S.prev = r
        local mine, secs = S.prevToken, F.vxPreviewSec
        say(string.format("Previewing %s for %d s.", DATA.P[pi][1], math.floor(secs + 0.5)))
        task.delay(secs, function()
            if mine == S.prevToken then
                stopPreview()
                say("Preview ended.")
            end
        end)
    end

    -- ------------------------------------------------------------------------------------------------
    -- what an aura looks like in the 2D preview card (colours, density, speed read from its own emitters)
    -- ------------------------------------------------------------------------------------------------
    local infoCache = {}
    local function auraInfo(pi)
        local c = infoCache[pi]
        if c then return c end
        local pr = DATA.P[pi]
        c = { emit = 0, beams = 0, lights = 0, tex = false, cols = {}, rate = 0, speed = 0, size = 1, rig = (pr[2] == "r") }
        local cand, nSpeed = {}, 0
        for _, rec in ipairs(split(pr[4], ";")) do
            local f = split(rec, "|")
            local t = f[1]
            if t == "E" then
                c.emit = c.emit + 1
                local ef = emitterFields(tonumber(f[3]) or 0)
                if ef[32] ~= "" then c.tex = true end
                local rate = num(ef[16])
                c.rate = c.rate + rate
                local sp = parseNR(ef[24])
                if sp then c.speed = c.speed + (sp.Min + sp.Max) / 2 nSpeed = nSpeed + 1 end
                local pts = csPoints(ef[3])
                local p = pts[math.ceil(#pts / 2)] or pts[1]
                local szPts = nsPoints(ef[23])
                local sz = szPts[math.ceil(#szPts / 2)] and szPts[math.ceil(#szPts / 2)][2] or 1
                if p then
                    cand[#cand + 1] = { col = Color3.new(math.clamp(p[2], 0, 1), math.clamp(p[3], 0, 1), math.clamp(p[4], 0, 1)), w = rate + (tonumber(f[4]) or 0) * 0.5 + 1 }
                end
                c.size = math.max(c.size, math.min(sz, 8))
            elseif t == "B" then
                c.beams = c.beams + 1
            elseif t == "L" then
                c.lights = c.lights + 1
            end
        end
        table.sort(cand, function(a, b) return a.w > b.w end)
        for i = 1, math.min(6, #cand) do c.cols[i] = cand[i].col end
        if #c.cols == 0 then c.cols[1] = Color3.fromRGB(180, 140, 255) end
        c.speed = nSpeed > 0 and c.speed / nSpeed or 6
        infoCache[pi] = c
        return c
    end

    local function shiftColor(c, deg, rainbow)
        local h = deg / 360
        if rainbow then h = h + (os.clock() * 0.15) % 1 end
        if h == 0 then return c end
        local hh, s, v = Color3.toHSV(c)
        return Color3.fromHSV((hh + h) % 1, s, v)
    end

    -- ------------------------------------------------------------------------------------------------
    -- Aura tab
    -- ------------------------------------------------------------------------------------------------
    local aura = addTab("Aura")
    local PAGE = 8
    local refreshList, refreshCard

    local function flashRow(r)
        tween(r, 0.08, { BackgroundColor3 = accent })
        task.delay(0.1, function() tween(r, 0.25, { BackgroundColor3 = T.elev }) end)
    end
    local function dualRow(tab, a, b)
        local r = tab:_row(ROW)
        local function half(text, x, w, cb)
            local btn = create("TextButton", {
                Position = UDim2.new(x, x > 0 and 2 or 0, 0, 0), Size = UDim2.new(w, -2, 1, 0), BackgroundTransparency = 1,
                Text = text, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = T.text, Parent = r,
            })
            btn.MouseButton1Click:Connect(function() flashRow(r) pcall(cb) end)
            return btn
        end
        return half(a[1], 0, 0.5, a[2]), half(b[1], 0.5, 0.5, b[2])
    end

    aura:Section("Preview")
    local cardHolder = aura:Holder()
    local card = create("Frame", { Size = UDim2.new(1, 0, 0, 210), BackgroundColor3 = T.elev2, BorderSizePixel = 0, ClipsDescendants = true, Parent = cardHolder })
    corner(card, 10)
    local glow = create("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -6), Size = UDim2.fromOffset(120, 14), BackgroundColor3 = accent, BackgroundTransparency = 0.7, BorderSizePixel = 0, Parent = card })
    corner(glow, 7)
    local body = create("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -14), Size = UDim2.fromOffset(34, 84), BackgroundColor3 = T.stroke, BorderSizePixel = 0, ZIndex = 2, Parent = card })
    corner(body, 12)
    local head = create("Frame", { AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -102), Size = UDim2.fromOffset(24, 24), BackgroundColor3 = T.stroke, BorderSizePixel = 0, ZIndex = 2, Parent = card })
    corner(head, 12)
    local cardTitle = mkText(card, "", 15, T.text, Enum.Font.GothamBold)
    cardTitle.Position = UDim2.fromOffset(12, 8); cardTitle.Size = UDim2.new(1, -24, 0, 20); cardTitle.ZIndex = 5
    local cardSub = mkText(card, "", 11, T.sub)
    cardSub.Position = UDim2.fromOffset(12, 28); cardSub.Size = UDim2.new(1, -24, 0, 16); cardSub.ZIndex = 5
    local cardNote = mkText(card, "approximate 2D preview - use the button below to see it on your character", 10, T.sub)
    cardNote.AnchorPoint = Vector2.new(0, 1); cardNote.Position = UDim2.new(0, 12, 1, -4); cardNote.Size = UDim2.new(1, -24, 0, 12); cardNote.ZIndex = 5
    cardNote.TextTransparency = 0.35; cardNote.TextTruncate = Enum.TextTruncate.AtEnd
    local dots = {}
    for i = 1, 30 do
        local f = create("Frame", { BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Visible = false, ZIndex = 3, Parent = card })
        corner(f, 8)
        dots[i] = { f = f, age = 0, life = 0, x = 0, y = 0, vx = 0, vy = 0, sz = 6, col = Color3.new(1, 1, 1) }
    end
    bindAccent(function(c) glow.BackgroundColor3 = c end)

    S.status = nil
    local lastT = os.clock()
    local function stepPreview()
        local now = os.clock()
        local dt = math.min(now - lastT, 0.1)
        lastT = now
        if not aura.page.Visible then return end
        local w, h = card.AbsoluteSize.X, card.AbsoluteSize.Y
        if w < 20 or h < 20 then return end
        local ai = auraInfo(S.sel)
        local use = math.clamp(ai.rate * F.vxRate / 30, 0.2, 1)
        local active = math.max(5, math.floor(#dots * use))
        local sc = math.clamp(F.vxScale, 0.3, 4)
        for i, d in ipairs(dots) do
            if i > active then
                d.f.Visible = false
            else
                d.age = d.age + dt
                if d.age >= d.life then
                    d.age = 0
                    d.life = 0.9 + math.random() * 1.4
                    d.x = w * 0.5 + (math.random() * 2 - 1) * (ai.rig and 20 or 26) * math.sqrt(sc)
                    d.y = h - 24 - math.random() * 80
                    d.vx = (math.random() * 2 - 1) * 14
                    d.vy = -(30 + math.min(ai.speed, 14) * 4 + math.random() * 30)
                    d.sz = (3 + math.random() * 4 + math.min(ai.size, 6)) * math.min(sc, 2.2)
                    d.col = ai.cols[math.random(1, #ai.cols)]
                end
                d.x = d.x + d.vx * dt
                d.y = d.y + d.vy * dt
                local a = d.age / d.life
                d.f.Visible = true
                d.f.Size = UDim2.fromOffset(d.sz, d.sz)
                d.f.Position = UDim2.fromOffset(d.x - d.sz / 2, d.y - d.sz / 2)
                d.f.BackgroundColor3 = shiftColor(d.col, F.vxHue, F.vxRainbow)
                d.f.BackgroundTransparency = 0.05 + 0.95 * a * a
            end
        end
    end
    Janitor.add(RunService.Heartbeat:Connect(guard("aura preview", stepPreview)))

    local function isFav(pi) return FAV[DATA.P[pi][1]] == true end

    refreshCard = function()
        local pr = DATA.P[S.sel]
        local ai = auraInfo(S.sel)
        cardTitle.Text = pr[1] .. (isFav(S.sel) and "  *" or "")
        local bits = { ai.emit .. " emitters" }
        if ai.beams > 0 then bits[#bits + 1] = ai.beams .. " beams" end
        if ai.lights > 0 then bits[#bits + 1] = ai.lights .. " lights" end
        bits[#bits + 1] = ai.tex and "textured" or "no textures"
        bits[#bits + 1] = ai.rig and "full-body rig" or "ground effect"
        cardSub.Text = table.concat(bits, "  -  ")
    end

    local function selectAura(pi)
        S.sel = pi
        refreshCard()
        if refreshList then refreshList() end
    end

    local function buildFiltered()
        local out = {}
        local q = string.lower(F.vxSearch or "")
        for i, pr in ipairs(DATA.P) do
            local okName = (q == "") or (string.find(string.lower(pr[1]), q, 1, true) ~= nil)
            if okName and (not F.vxFavOnly or FAV[pr[1]]) then out[#out + 1] = i end
        end
        S.list = out
    end
    local function stepSel(d)
        buildFiltered()
        if #S.list == 0 then return end
        local pos = 0
        for p, i in ipairs(S.list) do if i == S.sel then pos = p end end
        pos = pos + d
        if pos < 1 then pos = #S.list end
        if pos > #S.list then pos = 1 end
        S.page = math.ceil(pos / PAGE)
        selectAura(S.list[pos])
    end

    dualRow(aura, { "< Previous aura", function() stepSel(-1) end }, { "Next aura >", function() stepSel(1) end })
    dualRow(aura, { "Preview on me", function() startPreview(S.sel) end }, { "Stop preview", function() stopPreview() say("Preview stopped.") end })
    dualRow(aura, { "Wear this aura", function() applyAura(S.sel) end }, { "Remove all auras", function() removeAuras() end })
    dualRow(aura, { "Favorite on / off", function()
        local n = DATA.P[S.sel][1]
        FAV[n] = (not FAV[n]) or nil
        syncFavs()
        refreshCard()
        refreshList()
    end }, { "Random aura", function()
        buildFiltered()
        if #S.list > 0 then
            local pi = S.list[math.random(1, #S.list)]
            local pos = 1
            for p, i in ipairs(S.list) do if i == pi then pos = p end end
            S.page = math.ceil(pos / PAGE)
            selectAura(pi)
            applyAura(pi)
        end
    end })
    local statusRow = aura:_row(46)
    S.status = mkText(statusRow, "Pick an aura. Preview shows it on you for a few seconds.", 12, T.sub)
    S.status.Position = UDim2.fromOffset(12, 0); S.status.Size = UDim2.new(1, -24, 1, 0); S.status.TextWrapped = true

    aura:Section("Find an aura")
    aura:Input({ name = "Search", flag = "vxSearch", placeholder = "Rig 4, FX 58 ...", callback = function() S.page = 1 refreshList() end })
    aura:Toggle({ name = "Favorites only", flag = "vxFavOnly", callback = function() S.page = 1 refreshList() end })
    local listHolder = aura:Holder()
    local rows = {}
    for i = 1, PAGE do
        local b = create("TextButton", { Size = UDim2.new(1, 0, 0, ITEM + 6), BackgroundColor3 = T.elev, AutoButtonColor = false, Text = "", LayoutOrder = i, Parent = listHolder })
        corner(b, 8)
        local sw = create("Frame", { Size = UDim2.fromOffset(16, 16), Position = UDim2.new(0, 10, 0.5, -8), BorderSizePixel = 0, Parent = b })
        corner(sw, 8)
        local lb = mkText(b, "", 13, T.text)
        lb.Position = UDim2.fromOffset(34, 0); lb.Size = UDim2.new(1, -44, 1, 0); lb.TextTruncate = Enum.TextTruncate.AtEnd
        rows[i] = { b = b, sw = sw, lb = lb, pi = nil }
        b.MouseButton1Click:Connect(function() if rows[i].pi then selectAura(rows[i].pi) end end)
    end
    local pageRow = aura:_row(30)
    local pageLbl = mkText(pageRow, "", 12, T.sub, Enum.Font.GothamMedium, Enum.TextXAlignment.Center)
    pageLbl.Size = UDim2.fromScale(1, 1)
    refreshList = function()
        buildFiltered()
        local pages = math.max(1, math.ceil(#S.list / PAGE))
        S.page = math.clamp(S.page, 1, pages)
        for i = 1, PAGE do
            local pi = S.list[(S.page - 1) * PAGE + i]
            local r = rows[i]
            r.pi = pi
            r.b.Visible = pi ~= nil
            if pi then
                local pr = DATA.P[pi]
                local ai = auraInfo(pi)
                r.lb.Text = (isFav(pi) and "* " or "") .. pr[1] .. "   -   " .. ai.emit .. " emit" .. (ai.rig and "   (rig)" or "")
                r.sw.BackgroundColor3 = ai.cols[1]
                r.b.BackgroundColor3 = (pi == S.sel) and accent or T.elev
            end
        end
        pageLbl.Text = string.format("Page %d / %d   -   %d auras", S.page, pages, #S.list)
    end
    dualRow(aura, { "< Page", function() S.page = S.page - 1 if S.page < 1 then S.page = 9999 end refreshList() end },
        { "Page >", function() S.page = S.page + 1 if S.page > math.ceil(#S.list / PAGE) then S.page = 1 end refreshList() end })
    bindAccent(function() refreshList() end)

    aura:Section("Look")
    aura:Slider({ name = "Scale", flag = "vxScale", min = 0.3, max = 4, step = 0.1, suffix = "x", callback = function() rebuildSoon() end })
    aura:Slider({ name = "Intensity (emit rate)", flag = "vxRate", min = 0.1, max = 3, step = 0.1, suffix = "x", callback = function() rebuildSoon() end })
    aura:Slider({ name = "Hue shift", flag = "vxHue", min = 0, max = 360, step = 5, suffix = " deg", callback = function() recolorSoon() end })
    aura:Toggle({ name = "Rainbow cycle", flag = "vxRainbow", callback = function() recolorAll() end })
    aura:Section("Behaviour")
    aura:Toggle({ name = "Pulse mode (replay burst effects)", flag = "vxPulse", callback = function() rebuildSoon() end })
    aura:Slider({ name = "Pulse every", flag = "vxInterval", min = 1, max = 12, step = 0.5, suffix = " s" })
    aura:Toggle({ name = "Stack several auras", flag = "vxStack" })
    aura:Toggle({ name = "Re-apply after respawn", flag = "vxReapply" })
    aura:Slider({ name = "Preview length", flag = "vxPreviewSec", min = 3, max = 30, step = 1, suffix = " s" })
    aura:Section("Tools")
    aura:Button({ name = "Re-check textures of what is active", callback = function()
        for _, r in ipairs(S.recs) do reportTextures(r, r.name) end
        if S.trail then reportTextures(S.trail, S.trail.name) end
    end })
    aura:Button({ name = "Remove all auras and trail", callback = function()
        stopPreview()
        S.want, S.wantTrail = {}, nil
        clearAll()
        syncSaved()
        say("Everything removed.")
    end })
    aura:Label("Local only: other players do not see it. Textures use the pack's asset ids; one that is not public will not render.")

    -- ------------------------------------------------------------------------------------------------
    -- Trail tab
    -- ------------------------------------------------------------------------------------------------
    local trail = addTab("Trail")
    trail:Section("Pick a trail")
    trail:Dropdown({ name = "Attach to", flag = "vxTrailPlace", options = PLACES, callback = function() rebuildSoon() end })
    dualRow(trail, { "Random trail", function() applyTrail(math.random(1, #DATA.TS)) end }, { "Remove trail", function() removeTrail() end })
    local trailHolder = trail:Holder()
    local trailRows = {}
    local function refreshTrails()
        for si, r in ipairs(trailRows) do r.BackgroundColor3 = (S.wantTrail == si) and accent or T.elev end
    end
    for si, ti in ipairs(DATA.TS) do
        local f = trailFields(ti)
        local pts = csPoints(f[2])
        local first = pts[1] and Color3.new(math.clamp(pts[1][2], 0, 1), math.clamp(pts[1][3], 0, 1), math.clamp(pts[1][4], 0, 1)) or T.elev2
        local b = create("TextButton", { Size = UDim2.new(1, 0, 0, ITEM + 6), BackgroundColor3 = T.elev, AutoButtonColor = false, Text = "", LayoutOrder = si, Parent = trailHolder })
        corner(b, 8)
        local sw = create("Frame", { Size = UDim2.fromOffset(16, 16), Position = UDim2.new(0, 10, 0.5, -8), BackgroundColor3 = first, BorderSizePixel = 0, Parent = b })
        corner(sw, 8)
        local lb = mkText(b, string.format("Trail %02d   -   life %.1f s%s", si, num(f[5]), f[10] ~= "" and "   -   textured" or ""), 13, T.text)
        lb.Position = UDim2.fromOffset(34, 0); lb.Size = UDim2.new(1, -44, 1, 0)
        trailRows[si] = b
        b.MouseButton1Click:Connect(function() applyTrail(si) refreshTrails() end)
    end
    bindAccent(function() refreshTrails() end)
    trail:Section("Look")
    trail:Slider({ name = "Lifetime", flag = "vxTrailLife", min = 0.2, max = 4, step = 0.1, suffix = "x", callback = function() rebuildSoon() end })
    trail:Slider({ name = "Width", flag = "vxTrailWidth", min = 0.2, max = 4, step = 0.1, suffix = "x", callback = function() rebuildSoon() end })
    trail:Slider({ name = "Spread between the two anchor points", flag = "vxTrailSpread", min = 0.2, max = 3, step = 0.1, suffix = " studs", callback = function() rebuildSoon() end })
    trail:Slider({ name = "Hue shift", flag = "vxTrailHue", min = 0, max = 360, step = 5, suffix = " deg", callback = function() recolorSoon() end })

    -- ------------------------------------------------------------------------------------------------
    -- saved configs: the lists are plain strings in F, so a config slot restores them through these setters
    -- ------------------------------------------------------------------------------------------------
    Setters.vxAuras = function(v)
        if type(v) ~= "string" then return end
        local want = {}
        for name in string.gmatch(v, "[^,]+") do
            local pi = NAME2I[name]
            if pi then want[#want + 1] = pi end
        end
        S.want = want
        syncSaved()
        rebuildSoon()
    end
    Setters.vxTrail = function(v)
        if type(v) ~= "number" then return end
        v = math.floor(v)
        S.wantTrail = DATA.TS[v] and v or nil
        syncSaved()
        refreshTrails()
        rebuildSoon()
    end
    Setters.vxFavs = function(v)
        if type(v) ~= "string" then return end
        FAV = {}
        for name in string.gmatch(v, "[^,]+") do if NAME2I[name] then FAV[name] = true end end
        syncFavs()
        refreshCard()
        refreshList()
    end

    -- rainbow, respawn, cleanup
    local lastRainbow = 0
    Janitor.add(RunService.Heartbeat:Connect(guard("aura rainbow", function()
        if not F.vxRainbow then return end
        local now = os.clock()
        if now - lastRainbow < 0.1 then return end
        lastRainbow = now
        recolorAll()
    end)))
    Janitor.add(lp.CharacterAdded:Connect(guard("aura respawn", function()
        task.wait(1)
        if F.vxReapply then rebuildAll() end
    end)))
    Janitor.add(lp.CharacterRemoving:Connect(guard("aura removing", function()
        stopPreview()
        clearAll() -- the want-lists stay, so the look comes back after respawn
    end)))
    Janitor.add(function()
        S.want, S.wantTrail = {}, nil
        stopPreview()
        clearAll()
    end)

    refreshCard()
    refreshList()
    refreshTrails()
end
Pl.vfx.install()


------------------------------------------------------------------------------------------------
-- Sky tab. EDIT THIS TABLE to add your own skies: give each one a name, then either one "id" used
-- on every face, or the six face ids "up"/"dn"/"ft"/"bk"/"lf"/"rt" (Roblox asset ids, numbers only,
-- no "rbxassetid://"). A missing face is left blank. Atmosphere below needs no asset id.
-- Example:
--   { name = "Night Sky", id = 123456789 },
--   { name = "Six Face Sky", up = 111, dn = 222, ft = 333, bk = 444, lf = 555, rt = 666 },
------------------------------------------------------------------------------------------------
-- these six are the skyboxes from the "Are Visuals" script you sent over, carried across face by face
local SKY_DEFS = {
    { name = "Sky 1", bk = 144933338, dn = 144931530, ft = 144933262, lf = 144933244, rt = 144933299, up = 144931564 },
    { name = "Sky 2", bk = 2570432999, dn = 2570433005, ft = 2570432998, lf = 2570433000, rt = 2570432997, up = 2570432996 },
    { name = "Night", bk = 151165214, dn = 151165197, ft = 151165224, lf = 151165191, rt = 151165206, up = 151165227 },
    { name = "Sky 4", bk = 225469345, dn = 225469349, ft = 225469359, lf = 225469364, rt = 225469372, up = 225469380 },
    { name = "Red", bk = 1012890, dn = 1012891, ft = 1012887, lf = 1012889, rt = 1012888, up = 1014449 },
    { name = "Sunset", bk = 323494035, dn = 323494368, ft = 323494130, lf = 323494252, rt = 323494067, up = 323493360 },
}

local Sky = {}
function Sky.install()
    local origSky = Lighting:FindFirstChildOfClass("Sky")
    local origAtmo = Lighting:FindFirstChildOfClass("Atmosphere")
    local customSky, customAtmo, prevTok = nil, nil, 0

    local function faceUrl(def, face)
        local v = def[face]
        if v == nil then v = def.id end
        if v == nil or v == 0 or v == "" then return "" end
        return "rbxassetid://" .. tostring(v)
    end
    local function buildSky(def)
        local s = Instance.new("Sky")
        s.Name = "JiionSky"
        s.SkyboxUp, s.SkyboxDn = faceUrl(def, "up"), faceUrl(def, "dn")
        s.SkyboxFt, s.SkyboxBk = faceUrl(def, "ft"), faceUrl(def, "bk")
        s.SkyboxLf, s.SkyboxRt = faceUrl(def, "lf"), faceUrl(def, "rt")
        return s
    end
    -- some ids (e.g. from the Creator Store "Environment" category) are not texture ids at all: they are
    -- whole packages that contain their own Sky instance. Those have to be downloaded and unpacked first.
    local function tryLoadPack(id)
        local InsertService
        local ok1 = pcall(function() InsertService = game:GetService("InsertService") end)
        if not ok1 or not InsertService then return nil end
        local ok2, model = pcall(function() return InsertService:LoadAsset(id) end)
        if not ok2 or not model then return nil end
        local sky
        for _, d in ipairs(model:GetDescendants()) do
            if d:IsA("Sky") and not sky then sky = d:Clone() end
        end
        model:Destroy() -- never parent the rest of a downloaded package (terrain, baseplates, etc.) into the game
        return sky
    end
    local function clearSky()
        if customSky then customSky:Destroy() customSky = nil end
        if origSky then origSky.Parent = Lighting end
    end
    local function applySky(idx)
        clearSky()
        local def = SKY_DEFS[idx]
        if not def then return end
        if origSky then origSky.Parent = nil end
        customSky = (def.id and tryLoadPack(def.id)) or buildSky(def)
        customSky.Name = "JiionSky"
        customSky.Parent = Lighting
    end

    local function clearAtmo()
        if customAtmo then customAtmo:Destroy() customAtmo = nil end
        if origAtmo then origAtmo.Parent = Lighting end
    end
    local function applyAtmo()
        clearAtmo()
        if not F.atmoOn then return end
        if origAtmo then origAtmo.Parent = nil end
        customAtmo = Instance.new("Atmosphere")
        customAtmo.Name = "JiionAtmosphere"
        customAtmo.Density = F.atmoDensity
        customAtmo.Offset = F.atmoOffset
        customAtmo.Glare = F.atmoGlare
        customAtmo.Haze = F.atmoHaze
        customAtmo.Color = pal(F.atmoColor)
        customAtmo.Decay = pal(F.atmoDecay)
        customAtmo.Parent = Lighting
    end

    local function stopPreview()
        prevTok = prevTok + 1
        applySky(F.skyIndex)
    end
    local function previewSky(idx)
        prevTok = prevTok + 1
        local mine = prevTok
        applySky(idx)
        task.delay(6, function()
            if mine == prevTok then applySky(F.skyIndex) end
        end)
    end

    Setters.skyIndex = function(v)
        if type(v) ~= "number" then return end
        v = math.floor(v)
        F.skyIndex = (v >= 1 and v <= #SKY_DEFS) and v or 0
        applySky(F.skyIndex)
    end
    local sky = addTab("Sky")
    sky:Section("Sky box")
    if #SKY_DEFS == 0 then
        sky:Label("No skies added yet. Open the script and fill in SKY_DEFS near \"Sky tab\" with your asset ids, then reload.")
    end
    local r0 = sky:_row(ROW)
    local b0 = create("TextButton", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "None (my original sky)", Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = T.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = r0 })
    b0.MouseButton1Click:Connect(function() Setters.skyIndex(0); notify("Sky", "Original sky restored.", 2) end)
    for i, d in ipairs(SKY_DEFS) do
        local r = sky:_row(ROW)
        local b1 = create("TextButton", { Position = UDim2.new(0, 0, 0, 0), Size = UDim2.new(0.7, -2, 1, 0), BackgroundTransparency = 1, Text = d.name, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = T.text, TextXAlignment = Enum.TextXAlignment.Left, Parent = r })
        b1.MouseButton1Click:Connect(function() Setters.skyIndex(i); notify("Sky", "Applied: " .. d.name, 2) end)
        local b2 = create("TextButton", { Position = UDim2.new(0.72, 0, 0, 0), Size = UDim2.new(0.28, -2, 1, 0), BackgroundTransparency = 1, Text = "Preview", Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = T.sub, Parent = r })
        b2.MouseButton1Click:Connect(function() previewSky(i); notify("Sky", "Previewing " .. d.name .. " for 6s", 2) end)
    end
    sky:Button({ name = "Restore my original sky", callback = function() Setters.skyIndex(0); notify("Sky", "Original sky restored.", 2) end })
    sky:Label("Edit SKY_DEFS in the script to add your own asset ids. Local only: other players do not see your sky.")

    sky:Section("Atmosphere")
    sky:Toggle({ name = "Custom atmosphere", flag = "atmoOn", callback = function() applyAtmo() end })
    sky:Slider({ name = "Density", flag = "atmoDensity", min = 0, max = 1, step = 0.01, callback = function() applyAtmo() end })
    sky:Slider({ name = "Offset", flag = "atmoOffset", min = 0, max = 1, step = 0.01, callback = function() applyAtmo() end })
    sky:Slider({ name = "Glare", flag = "atmoGlare", min = 0, max = 1, step = 0.01, callback = function() applyAtmo() end })
    sky:Slider({ name = "Haze", flag = "atmoHaze", min = 0, max = 10, step = 0.1, callback = function() applyAtmo() end })
    sky:Dropdown({ name = "Fog color", flag = "atmoColor", options = PALETTE_ORDER, callback = function() applyAtmo() end })
    sky:Dropdown({ name = "Distant color", flag = "atmoDecay", options = PALETTE_ORDER, callback = function() applyAtmo() end })
    sky:Label("No asset id needed for Atmosphere; it is plain fog, so these sliders are already real settings, not placeholders.")

    Janitor.add(function() clearSky() clearAtmo() end)
    applySky(F.skyIndex)
    applyAtmo()
end
Sky.install()

-- Configs tab: named saves per game (core logic is Pl.lib, defined in the Config section)
Pl.buildConfigsTab = function()
    local L = Pl.lib
    local tab = addTab("Configs")
    tab:Section("This game")
    L.gameLbl = tab:Label("Game: looking it up...")
    tab:Label("PlaceId " .. L.placeId .. "    GameId " .. L.gameId)
    tab:Input({ name = "Game label (saved with it)", flag = "cfgGame", placeholder = "name this game" })
    tab:Section("Save")
    tab:Input({ name = "Config name", flag = "cfgName", placeholder = "e.g. legit, rage, pvp" })
    tab:Button({ name = "Save / overwrite under this name", callback = function() L.save(F.cfgName) end })
    tab:Toggle({ name = "Auto-load last used config in this game", flag = "cfgAutoHere", callback = L.onAuto })
    L.curLbl = tab:Label("Last used here: none")
    tab:Section("Saved configs")
    tab:Toggle({ name = "Only show this game", flag = "cfgOnlyHere", callback = function() L.refresh() end })
    L.info = tab:Label("No saved configs yet.")
    L.holder = tab:Holder()

    L.refresh = function()
        local holder = L.holder
        if not (holder and holder.Parent) then return end
        for _, c in ipairs(holder:GetChildren()) do
            if c:IsA("Frame") then c:Destroy() end
        end
        local list, total = {}, 0
        for id, it in pairs(L.items) do
            total = total + 1
            if (not F.cfgOnlyHere) or it.placeId == L.placeId then list[#list + 1] = { id = id, it = it } end
        end
        table.sort(list, function(a, b)
            local ah, bh = a.it.placeId == L.placeId, b.it.placeId == L.placeId
            if ah ~= bh then return ah end
            if a.it.saved ~= b.it.saved then return a.it.saved > b.it.saved end
            return a.id < b.id
        end)
        L.info.Text = (total == 0) and "No saved configs yet." or string.format("%d shown, %d saved in total.  * = this game", #list, total)
        local cur = L.current and L.items[L.current]
        L.curLbl.Text = "Last used here: " .. (cur and cur.name or "none")

        for i, e in ipairs(list) do
            local it = e.it
            local here = (it.placeId == L.placeId)
            local rowH = TOUCH and 52 or 46
            local r = create("Frame", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = i, Parent = holder })
            corner(r, 8)
            local nameL = mkText(r, (here and "* " or "") .. it.name, 13, here and T.text or T.sub)
            nameL.Position = UDim2.fromOffset(12, 5); nameL.Size = UDim2.new(1, -140, 0, 18)
            nameL.TextTruncate = Enum.TextTruncate.AtEnd
            local stamp = ""
            pcall(function() stamp = os.date("%d %b %Y", it.saved) end)
            local sub = it.game
            if stamp ~= "" then sub = sub .. "  -  " .. stamp end
            local subL = mkText(r, sub, 11, T.sub)
            subL.Position = UDim2.fromOffset(12, rowH - 20); subL.Size = UDim2.new(1, -140, 0, 14)
            subL.TextTruncate = Enum.TextTruncate.AtEnd
            local function pill(label, xRight, cb)
                local b = create("TextButton", {
                    AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -xRight, 0.5, 0), Size = UDim2.fromOffset(56, rowH - 16),
                    BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = label, Font = Enum.Font.GothamBold,
                    TextSize = 12, TextColor3 = T.text, Parent = r,
                })
                corner(b, 6)
                b.MouseButton1Click:Connect(function() cb(b) end)
                return b
            end
            pill("Load", 72, function() L.load(e.id) end)
            local armed = false
            pill("Del", 10, function(b)
                if not armed then
                    armed = true
                    b.Text = "Sure?"
                    task.delay(3, function()
                        if armed and b.Parent then
                            armed = false
                            b.Text = "Del"
                        end
                    end)
                    return
                end
                L.delete(e.id)
            end)
        end
    end
    L.refresh()
end
Pl.buildConfigsTab()

-- startup: read the index, look the game's name up, and auto-load this game's config if one was marked
Pl.libStart = function()
    local L = Pl.lib
    L.readIndex()
    L.refresh()
    task.spawn(function()
        local ok, info = pcall(function() return game:GetService("MarketplaceService"):GetProductInfo(game.PlaceId) end)
        local nm = (ok and type(info) == "table" and type(info.Name) == "string" and info.Name ~= "") and info.Name or ("Place " .. L.placeId)
        L.gameName = nm
        if F.cfgGame == "" and Setters.cfgGame then Setters.cfgGame(nm) end
        if L.gameLbl then L.gameLbl.Text = "Game: " .. nm end
    end)
    local id = L.auto[L.placeId]
    if id and L.items[id] and L.load(id, true) then
        if Setters.cfgAutoHere then Setters.cfgAutoHere(true) end
        notify("Configs", "Auto-loaded " .. L.items[id].name, 3)
    end
end

-- =====================================================================================================
-- Graphic: post-processing presets (bloom, sun rays, color correction, depth of field, reflections).
-- Values below are carried over as-is from the Are Visuals script you sent; "RTX" here means Roblox's
-- own post-effect stack, not real ray tracing.
-- =====================================================================================================
Pl.GFX_PRESETS = {
    RTX = { bloom = { 0.55, 32, 0.85 }, rays = { 0.18, 0.75 }, exposure = 0.1, softShadow = 0.15,
        cc = { b = 0.02, c = 0.18, s = 0.2, tint = Color3.fromRGB(255, 248, 240) }, dof = { 0.12, 150, 90 } },
    Cinematic = { bloom = { 0.4, 28, 0.9 }, rays = { 0.1, 0.6 }, exposure = -0.1, softShadow = 0.25,
        cc = { b = -0.02, c = 0.25, s = -0.05, tint = Color3.fromRGB(240, 246, 255) }, dof = { 0.18, 100, 60 } },
    Vibrant = { bloom = { 0.45, 26, 0.9 }, rays = { 0.15, 0.7 }, exposure = 0.05, softShadow = 0.15,
        cc = { b = 0, c = 0.12, s = 0.45, tint = Color3.new(1, 1, 1) }, dof = { 0.05, 150, 90 } },
    Realistic = { bloom = { 0.25, 20, 0.95 }, rays = { 0.08, 0.5 }, exposure = 0, softShadow = 0.2,
        cc = { b = 0, c = 0.1, s = -0.08, tint = Color3.fromRGB(255, 252, 246) }, dof = { 0.1, 200, 120 } },
    ["Soft Glow"] = { bloom = { 1.0, 44, 0.7 }, rays = { 0.25, 0.9 }, exposure = 0.15, softShadow = 0.3,
        cc = { b = 0.04, c = 0.05, s = 0.15, tint = Color3.fromRGB(255, 238, 245) }, dof = { 0.06, 150, 90 } },
}
Pl.GFX_ORDER = { "RTX", "Cinematic", "Vibrant", "Realistic", "Soft Glow" }
Pl.gfx = { snap = nil, cc = nil, bloom = nil, rays = nil, dof = nil, motion = nil, tweens = {}, token = 0, lastLook = nil, mblur = 0 }

Pl.gfxCancel = function()
    for _, t in ipairs(Pl.gfx.tweens) do pcall(function() t:Cancel() end) end
    Pl.gfx.tweens = {}
end

Pl.gfxApply = function(smooth)
    local gx = Pl.gfx
    if not gx.cc then return end
    local p = Pl.GFX_PRESETS[F.gfxPreset] or Pl.GFX_PRESETS.RTX
    local I = F.gfxIntensity
    local lighting = { ExposureCompensation = p.exposure * I }
    if F.gfxReflections then
        lighting.EnvironmentSpecularScale = 1
        lighting.EnvironmentDiffuseScale = 1
    elseif gx.snap then
        lighting.EnvironmentSpecularScale = gx.snap.EnvironmentSpecularScale
        lighting.EnvironmentDiffuseScale = gx.snap.EnvironmentDiffuseScale
    end
    if F.gfxSoftShadows then
        lighting.ShadowSoftness = p.softShadow
    elseif gx.snap then
        lighting.ShadowSoftness = gx.snap.ShadowSoftness
    end
    local white = Color3.new(1, 1, 1)
    local targets = {
        { Lighting, lighting },
        { gx.bloom, { Intensity = p.bloom[1] * I, Size = p.bloom[2], Threshold = p.bloom[3] } },
        { gx.rays, { Intensity = p.rays[1] * I, Spread = p.rays[2] } },
        { gx.cc, { Brightness = p.cc.b * I, Contrast = p.cc.c * I, Saturation = p.cc.s * I, TintColor = white:Lerp(p.cc.tint, I) } },
        { gx.dof, { FarIntensity = F.gfxDoF and p.dof[1] * I or 0, FocusDistance = p.dof[2], InFocusRadius = p.dof[3], NearIntensity = 0 } },
    }
    Pl.gfxCancel()
    for _, pair in ipairs(targets) do
        if smooth then
            local okT, t = pcall(function() return TweenService:Create(pair[1], TweenInfo.new(1.2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), pair[2]) end)
            if okT and t then t:Play(); Pl.gfx.tweens[#Pl.gfx.tweens + 1] = t end
        else
            for k, v in pairs(pair[2]) do pcall(function() pair[1][k] = v end) end
        end
    end
end

Pl.gfxToggle = function(on)
    local gx = Pl.gfx
    gx.token = gx.token + 1
    local my = gx.token
    if on then
        gx.snap = {}
        for _, k in ipairs({ "ExposureCompensation", "EnvironmentDiffuseScale", "EnvironmentSpecularScale", "ShadowSoftness" }) do
            pcall(function() gx.snap[k] = Lighting[k] end)
        end
        gx.cc = Instance.new("ColorCorrectionEffect"); gx.cc.Name = "JiionGfxCC"; gx.cc.Parent = Lighting
        gx.bloom = Instance.new("BloomEffect"); gx.bloom.Name = "JiionGfxBloom"; gx.bloom.Intensity = 0; gx.bloom.Size = 24; gx.bloom.Threshold = 1; gx.bloom.Parent = Lighting
        gx.rays = Instance.new("SunRaysEffect"); gx.rays.Name = "JiionGfxRays"; gx.rays.Intensity = 0; gx.rays.Spread = 0.5; gx.rays.Parent = Lighting
        gx.dof = Instance.new("DepthOfFieldEffect"); gx.dof.Name = "JiionGfxDoF"; gx.dof.FarIntensity = 0; gx.dof.NearIntensity = 0; gx.dof.FocusDistance = 100; gx.dof.InFocusRadius = 50; gx.dof.Parent = Lighting
        gx.motion = Instance.new("BlurEffect"); gx.motion.Name = "JiionGfxMotion"; gx.motion.Size = 0; gx.motion.Parent = Lighting
        gx.mblur = 0
        Pl.gfxApply(true)
    else
        Pl.gfxCancel()
        local cc, bloom, rays, dof, motion = gx.cc, gx.bloom, gx.rays, gx.dof, gx.motion
        if cc then
            local info = TweenInfo.new(1.2, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
            if gx.snap then
                local restore = {}
                for k, v in pairs(gx.snap) do restore[k] = v end
                pcall(function() TweenService:Create(Lighting, info, restore):Play() end)
            end
            local white = Color3.new(1, 1, 1)
            pcall(function() TweenService:Create(cc, info, { Brightness = 0, Contrast = 0, Saturation = 0, TintColor = white }):Play() end)
            pcall(function() TweenService:Create(bloom, info, { Intensity = 0 }):Play() end)
            pcall(function() TweenService:Create(rays, info, { Intensity = 0 }):Play() end)
            pcall(function() TweenService:Create(dof, info, { FarIntensity = 0 }):Play() end)
            if motion then motion.Size = 0 end
            task.delay(1.3, function()
                if gx.token ~= my then return end
                for _, o in ipairs({ cc, bloom, rays, dof, motion }) do pcall(function() o:Destroy() end) end
                gx.cc, gx.bloom, gx.rays, gx.dof, gx.motion = nil, nil, nil, nil, nil
            end)
        end
    end
end

-- motion blur: how hard the camera is turning, not how fast it's moving
Janitor.add(RunService.RenderStepped:Connect(guard("gfx motion blur", function(dt)
    local gx = Pl.gfx
    if not (F.gfxOn and gx.motion) then gx.lastLook = nil return end
    local look = camera.CFrame.LookVector
    local target = 0
    if F.gfxMotionBlur and gx.lastLook and dt > 0 then
        local ang = math.acos(clamp(look:Dot(gx.lastLook), -1, 1))
        target = clamp(ang / dt * 2.5, 0, 12)
    end
    gx.lastLook = look
    gx.mblur = gx.mblur + (target - gx.mblur) * (1 - math.exp(-dt * 12))
    gx.motion.Size = gx.mblur
end)))

Pl.buildGraphicTab = function()
    local tab = addTab("Graphic")
    tab:Section("Post-processing")
    tab:Label("\"RTX\" here is Roblox's own bloom / rays / color grading stack, not real ray tracing.")
    tab:Toggle({ name = "Enabled", flag = "gfxOn", callback = Pl.gfxToggle })
    tab:Dropdown({ name = "Preset", flag = "gfxPreset", options = Pl.GFX_ORDER, callback = function() Pl.gfxApply(true) end })
    tab:Slider({ name = "Intensity", flag = "gfxIntensity", min = 0, max = 1, step = 0.05, callback = function() Pl.gfxApply(false) end })
    tab:Section("Extras")
    tab:Toggle({ name = "Reflections", flag = "gfxReflections", callback = function() Pl.gfxApply(true) end })
    tab:Toggle({ name = "Soft shadows", flag = "gfxSoftShadows", callback = function() Pl.gfxApply(true) end })
    tab:Toggle({ name = "Depth of field", flag = "gfxDoF", callback = function() Pl.gfxApply(true) end })
    tab:Toggle({ name = "Motion blur (camera turn speed)", flag = "gfxMotionBlur" })
end
Pl.buildGraphicTab()

-- =====================================================================================================
-- Weather Moods: tints Lighting + Atmosphere + a ColorCorrectionEffect, with a lightning flash loop for
-- Storm and a simple 3D rain effect around the camera. Values carried over from the Are Visuals script.
-- =====================================================================================================
Pl.WEATHERS = {
    Clear  = { clock = 14,   bright = 2.2, exposure = 0,    dens = 0.25, offset = 0,    haze = 0, glare = 0, atmo = Color3.fromRGB(199, 215, 235), sat = 0.05,  rain = 0 },
    Rain   = { clock = 16,   bright = 1.2, exposure = -0.3, dens = 0.45, offset = 0.15, haze = 2, glare = 0, atmo = Color3.fromRGB(140, 150, 165), sat = -0.2,  rain = 90 },
    Storm  = { clock = 17.5, bright = 0.6, exposure = -0.6, dens = 0.55, offset = 0.2,  haze = 3, glare = 0, atmo = Color3.fromRGB(90, 95, 110),   sat = -0.3,  rain = 220, storm = true },
    Fog    = { clock = 12,   bright = 1.5, exposure = -0.2, dens = 0.8,  offset = 0.3,  haze = 4, glare = 0, atmo = Color3.fromRGB(200, 205, 210), sat = -0.35, rain = 0 },
    Sunset = { clock = 18.1, bright = 2,   exposure = 0,    dens = 0.35, offset = 0.1,  haze = 2, glare = 1, atmo = Color3.fromRGB(255, 170, 120), sat = 0.2,   rain = 0 },
}
Pl.WEATHER_ORDER = { "Clear", "Rain", "Storm", "Fog", "Sunset" }
Pl.weather = { atmo = nil, atmoCreated = false, atmoSnap = nil, cc = nil, snap = nil, tweens = {}, token = 0, flashToken = 0, rainTarget = 0 }

Pl.weatherCancelTweens = function()
    for _, t in ipairs(Pl.weather.tweens) do pcall(function() t:Cancel() end) end
    Pl.weather.tweens = {}
end

Pl.weatherProps = function()
    local w = Pl.WEATHERS[F.wxMood] or Pl.WEATHERS.Clear
    local c = pal(F.wxColor)
    return w,
        { ClockTime = w.clock, Brightness = w.bright, ExposureCompensation = w.exposure },
        { Density = w.dens, Offset = w.offset, Haze = w.haze, Glare = w.glare, Color = Color3.new(w.atmo.R * c.R, w.atmo.G * c.G, w.atmo.B * c.B) },
        { TintColor = c, Saturation = w.sat }
end

Pl.weatherFlashLoop = function()
    Pl.weather.flashToken = Pl.weather.flashToken + 1
    local my = Pl.weather.flashToken
    local w = Pl.WEATHERS[F.wxMood]
    if not (w and w.storm and Pl.weather.cc) then return end
    task.spawn(function()
        while Pl.weather.flashToken == my do
            task.wait(math.random(40, 90) / 10)
            if Pl.weather.flashToken ~= my or not Pl.weather.cc then break end
            for _ = 1, math.random(1, 2) do
                Pl.weather.cc.Brightness = 0.45
                pcall(function() TweenService:Create(Pl.weather.cc, TweenInfo.new(0.5, Enum.EasingStyle.Sine), { Brightness = 0 }):Play() end)
                task.wait(0.22)
            end
        end
    end)
end

Pl.weatherApply = function(smooth)
    local wt = Pl.weather
    if not wt.cc then return end
    local w, lp, ap, cp = Pl.weatherProps()
    Pl.weatherCancelTweens()
    wt.rainTarget = w.rain
    if smooth then
        local info = TweenInfo.new(2.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
        for _, pair in ipairs({ { Lighting, lp }, { wt.atmo, ap }, { wt.cc, cp } }) do
            local okT, t = pcall(function() return TweenService:Create(pair[1], info, pair[2]) end)
            if okT and t then t:Play(); wt.tweens[#wt.tweens + 1] = t end
        end
    else
        for k, v in pairs(lp) do pcall(function() Lighting[k] = v end) end
        for k, v in pairs(ap) do pcall(function() wt.atmo[k] = v end) end
        for k, v in pairs(cp) do pcall(function() wt.cc[k] = v end) end
    end
    Pl.weatherFlashLoop()
end

Pl.weatherToggle = function(on)
    local wt = Pl.weather
    wt.token = wt.token + 1
    local my = wt.token
    if on then
        wt.snap = { ClockTime = Lighting.ClockTime, Brightness = Lighting.Brightness, ExposureCompensation = Lighting.ExposureCompensation }
        local atmo = Lighting:FindFirstChildOfClass("Atmosphere")
        wt.atmoCreated = false
        if atmo then
            wt.atmoSnap = { Density = atmo.Density, Offset = atmo.Offset, Haze = atmo.Haze, Glare = atmo.Glare, Color = atmo.Color }
        else
            atmo = Instance.new("Atmosphere"); atmo.Name = "JiionWeatherAtmo"; atmo.Density = 0; atmo.Offset = 0; atmo.Haze = 0; atmo.Glare = 0; atmo.Parent = Lighting
            wt.atmoCreated = true
            wt.atmoSnap = nil
        end
        wt.atmo = atmo
        wt.cc = Instance.new("ColorCorrectionEffect"); wt.cc.Name = "JiionWeatherCC"; wt.cc.Parent = Lighting
        Pl.weatherApply(true)
    else
        wt.flashToken = wt.flashToken + 1
        Pl.weatherCancelTweens()
        wt.rainTarget = 0
        local cc, atmo = wt.cc, wt.atmo
        if cc then
            local info = TweenInfo.new(1.4, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
            local white = Color3.new(1, 1, 1)
            pcall(function() TweenService:Create(Lighting, info, wt.snap):Play() end)
            pcall(function() TweenService:Create(cc, info, { TintColor = white, Saturation = 0, Brightness = 0 }):Play() end)
            if atmo then
                if wt.atmoCreated then
                    pcall(function() TweenService:Create(atmo, info, { Density = 0, Haze = 0, Glare = 0, Offset = 0 }):Play() end)
                elseif wt.atmoSnap then
                    pcall(function() TweenService:Create(atmo, info, wt.atmoSnap):Play() end)
                end
            end
            local created = wt.atmoCreated
            task.delay(1.5, function()
                if wt.token ~= my then return end
                pcall(function() cc:Destroy() end)
                if created and atmo then pcall(function() atmo:Destroy() end) end
                wt.cc, wt.atmo = nil, nil
            end)
        end
    end
end

-- 3D rain: capsule-shaped parts around the camera, recycled rather than re-created every frame
Pl.rain = { folder = nil, parts = {}, pos = {}, count = 0 }
do
    local RAIN_MAX, RAIN_R, RAIN_H = 220, 34, 30
    local tilt = CFrame.Angles(0, 0, math.rad(8))
    Janitor.add(RunService.RenderStepped:Connect(guard("weather rain", function(dt)
        local rn = Pl.rain
        rn.count = rn.count + (Pl.weather.rainTarget - rn.count) * (1 - math.exp(-dt * 2))
        local n = math.floor(rn.count + 0.5)
        if n == 0 and not rn.folder then return end
        if not camera then return end
        if not rn.folder then
            rn.folder = Instance.new("Folder"); rn.folder.Name = "JiionWeatherRain"; rn.folder.Parent = Workspace
            for i = 1, RAIN_MAX do
                local p = Instance.new("Part")
                p.Anchored = true; p.CanCollide = false; p.CanQuery = false; p.CanTouch = false; p.CastShadow = false
                p.Material = Enum.Material.Neon; p.Color = Color3.fromRGB(190, 210, 235); p.Transparency = 0.45
                p.Size = Vector3.new(0.06, 1.6, 0.06); p.CFrame = CFrame.new(0, -1e4, 0); p.Parent = rn.folder
                rn.parts[i] = p
            end
        end
        local c = camera.CFrame.Position
        local w = Pl.WEATHERS[F.wxMood]
        local speed = (w and w.storm) and 85 or 65
        local list, cfs = {}, {}
        for i = 1, RAIN_MAX do
            local p = rn.pos[i]
            if i <= n then
                if not p then
                    p = Vector3.new(c.X + (math.random() * 2 - 1) * RAIN_R, c.Y + math.random() * RAIN_H - 8, c.Z + (math.random() * 2 - 1) * RAIN_R)
                else
                    p = p + Vector3.new(speed * 0.14 * dt, -speed * dt, 0)
                    local dx, dz = p.X - c.X, p.Z - c.Z
                    if dx > RAIN_R then p = p - Vector3.new(2 * RAIN_R, 0, 0) elseif dx < -RAIN_R then p = p + Vector3.new(2 * RAIN_R, 0, 0) end
                    if dz > RAIN_R then p = p - Vector3.new(0, 0, 2 * RAIN_R) elseif dz < -RAIN_R then p = p + Vector3.new(0, 0, 2 * RAIN_R) end
                    if p.Y < c.Y - 10 then
                        p = Vector3.new(c.X + (math.random() * 2 - 1) * RAIN_R, c.Y + RAIN_H * (0.5 + math.random() * 0.5), c.Z + (math.random() * 2 - 1) * RAIN_R)
                    end
                end
                rn.pos[i] = p
                list[#list + 1] = rn.parts[i]
                cfs[#cfs + 1] = CFrame.new(p) * tilt
            elseif p then
                rn.pos[i] = nil
                rn.parts[i].CFrame = CFrame.new(0, -1e4, 0)
            end
        end
        if #list > 0 then pcall(function() Workspace:BulkMoveTo(list, cfs, Enum.BulkMoveMode.FireCFrameChanged) end) end
        if n == 0 then
            pcall(function() rn.folder:Destroy() end)
            rn.folder, rn.parts, rn.pos = nil, {}, {}
        end
    end)))
end

Pl.buildWeatherTab = function()
    local tab = addTab("Weather")
    tab:Section("Mood")
    tab:Label("Tints lighting, atmosphere and adds a 3D rain effect around the camera. Storm flashes the screen.")
    tab:Toggle({ name = "Enabled", flag = "wxOn", callback = Pl.weatherToggle })
    tab:Dropdown({ name = "Mood", flag = "wxMood", options = Pl.WEATHER_ORDER, callback = function() Pl.weatherApply(true) end })
    tab:Dropdown({ name = "Tint", flag = "wxColor", options = PALETTE_ORDER, swatch = true, callback = function() Pl.weatherApply(false) end })
end
Pl.buildWeatherTab()

-- =====================================================================================================
-- Screen: a name / fps / time watermark, and the aspect-ratio stretch from the Are Visuals script.
-- =====================================================================================================
Pl.aspect = { cur = 1 }
Janitor.add(RunService.RenderStepped:Connect(guard("aspect ratio", function(dt)
    if not camera then return end
    local want = F.scAspectOn and math.max(F.scAspectRatio, 0.05) or 1
    Pl.aspect.cur = Pl.aspect.cur + (want - Pl.aspect.cur) * (1 - math.exp(-dt * 9))
    if math.abs(Pl.aspect.cur - 1) > 0.002 then
        camera.CFrame = camera.CFrame * CFrame.new(0, 0, 0, 1, 0, 0, 0, Pl.aspect.cur, 0, 0, 0, 1)
    end
end)))

Pl.wm = {}
do
    local wm = create("Frame", {
        Name = "JiionWatermark", AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8),
        Size = UDim2.fromOffset(180, 32), BackgroundColor3 = T.elev, BackgroundTransparency = 0.38, BorderSizePixel = 0, Visible = false, Parent = gui,
    })
    corner(wm, 12)
    local wmLabel = mkText(wm, "", 13, Color3.new(1, 1, 1), Enum.Font.GothamBold, Enum.TextXAlignment.Center)
    wmLabel.Size = UDim2.fromScale(1, 1)
    wmLabel:GetPropertyChangedSignal("TextBounds"):Connect(function()
        wm.Size = UDim2.fromOffset(math.ceil(wmLabel.TextBounds.X) + 40, 32)
    end)
    Pl.wm.frame, Pl.wm.label = wm, wmLabel
    local fps, acc = 60, 1
    Janitor.add(RunService.RenderStepped:Connect(guard("watermark", function(dt)
        fps = fps + (1 / math.max(dt, 1e-4) - fps) * 0.08
        acc = acc + dt
        wm.Visible = F.scWatermarkOn
        if acc < 0.25 or not F.scWatermarkOn then return end
        acc = 0
        local parts = { "Jiion" }
        if F.scWmNick then parts[#parts + 1] = lp.Name end
        if F.scWmFps then parts[#parts + 1] = math.floor(fps + 0.5) .. " fps" end
        if F.scWmTime then parts[#parts + 1] = os.date("%H:%M") end
        wmLabel.Text = table.concat(parts, "  \xe2\x80\xa2  ")
    end)))
end

Pl.buildScreenTab = function()
    local tab = addTab("Screen")
    tab:Section("Watermark")
    tab:Toggle({ name = "Enabled", flag = "scWatermarkOn" })
    tab:Toggle({ name = "Show name", flag = "scWmNick" })
    tab:Toggle({ name = "Show FPS", flag = "scWmFps" })
    tab:Toggle({ name = "Show time", flag = "scWmTime" })
    tab:Section("Aspect ratio")
    tab:Label("Stretches the camera vertically, like a cheap ultrawide look. 1 = normal.")
    tab:Toggle({ name = "Enabled", flag = "scAspectOn" })
    tab:Slider({ name = "Ratio", flag = "scAspectRatio", min = 0.05, max = 1, step = 0.01 })
end
Pl.buildScreenTab()

local set = addTab("Settings")
set:Section("Interface")
set:Keybind({ name = "Toggle panel (keyboard)", flag = "uiKey", callback = function(b)
    hint.Text = ((b.kind == "None") and "no key" or b.name) .. "  toggles panel"
end })
set:Toggle({ name = "Floating J* button", flag = "uiButton" })
set:Slider({ name = "Panel scale", flag = "uiScale", min = 0.6, max = 1.5, step = 0.05, suffix = "x", callback = function(v)
    if panelVisible then mainScale.Scale = v end
end })
set:Slider({ name = "Panel transparency", flag = "uiTransp", min = 0, max = 0.6, step = 0.05, callback = function(v)
    if panelVisible then main.GroupTransparency = v end
end })
set:Section("Theme")
set:Dropdown({ name = "Theme", flag = "uiTheme", options = THEME_ORDER, callback = applyTheme })
set:Dropdown({ name = "Accent", flag = "uiAccent", options = ACCENT_ORDER, swatch = true, callback = function(v) setAccent(pal(v)) end })
set:Slider({ name = "Custom accent  R", flag = "uiCustomR", min = 0, max = 255, step = 1, callback = refreshCustom })
set:Slider({ name = "Custom accent  G", flag = "uiCustomG", min = 0, max = 255, step = 1, callback = refreshCustom })
set:Slider({ name = "Custom accent  B", flag = "uiCustomB", min = 0, max = 255, step = 1, callback = refreshCustom })
set:Section("Animated background")
set:Dropdown({ name = "Style", flag = "bgStyle", options = { "Off", "Snow", "Float", "Stars", "Embers", "Rain", "Petals" }, callback = function() Fx.apply(true) end })
set:Dropdown({ name = "Particle color", flag = "bgColor", options = { "Auto", "Accent", "White", "Ice", "Pink", "Gold", "Mint", "Violet", "Red", "Rainbow" }, callback = function() Fx.recolor() end })
set:Slider({ name = "Amount", flag = "bgDensity", min = 5, max = 120, step = 5, callback = function() Fx.apply(false) end })
set:Slider({ name = "Speed", flag = "bgSpeed", min = 0.2, max = 3, step = 0.1, suffix = "x" })
set:Slider({ name = "Brightness", flag = "bgAlpha", min = 0.2, max = 1, step = 0.05 })
set:Dropdown({ name = "Layer", flag = "bgLayer", options = { "Behind", "In front" }, callback = function() Fx.apply(false) end })
set:Dropdown({ name = "Glow", flag = "bgGradient", options = { "Off", "Accent glow", "Aurora", "Sunset", "Ocean" }, callback = function() Fx.apply(false) end })
set:Section("Touch controls")
set:Toggle({ name = "Move buttons (drag, then turn off)", flag = "uiMoveButtons" })
set:Toggle({ name = "Quick bar (FLY / NC buttons)", flag = "quickBar" })
set:Toggle({ name = "Panic button (unloads at once)", flag = "panicBtn" })
set:Button({ name = "Reset button positions", callback = function() applyButtonPositions({}) end })
set:Section("Config")
set:Label("Named saves tagged with the game: see the Configs tab.")
set:Dropdown({ name = "Slot", flag = "cfgSlot", options = SLOTS, callback = function() if F.cfgAutoLoad then writeAutoload() end end })
set:Button({ name = "Save to slot", callback = function() saveSlot(F.cfgSlot) end })
set:Button({ name = "Load from slot", callback = function() loadSlot(F.cfgSlot) end })
set:Button({ name = "Delete slot file", callback = function() deleteSlot(F.cfgSlot) end })
set:Toggle({ name = "Auto-load this slot on start", flag = "cfgAutoLoad", callback = writeAutoload })
set:Button({ name = "Copy config to clipboard", callback = exportConfig })
set:Button({ name = "Import config from clipboard", callback = importConfig })
set:Button({ name = "Reset everything to defaults", callback = resetAll })
set:Section("This executor")
set:Label("Drawing library: " .. (CAP.drawing and "available" or "MISSING (boxes/text/FOV off, chams still work)"))
set:Label("File functions: " .. (CAP.files and "available" or "missing (no config save)"))
set:Label("gethui: " .. (CAP.gethui and "available" or "missing (using CoreGui / PlayerGui)"))
set:Label("Clipboard: " .. (CAP.setclip and "copy" or "no copy") .. " / " .. (CAP.getclip and "paste" or "no paste"))
set:Section("Session")
set:Button({ name = "Unload Jiion npc zen", callback = function() if env.JiionNpcZenUnload then env.JiionNpcZenUnload() end end })

-- floating touch buttons: each one can be dragged (Settings > Touch controls) and remembers its place
local floatButtons = {}
local FLOAT_DEFAULTS = { -- viewport fractions
    menu = Vector2.new(0.62, 0.07), panic = Vector2.new(0.50, 0.07), aim = Vector2.new(0.92, 0.60),
    up = Vector2.new(0.92, 0.38), down = Vector2.new(0.92, 0.49),
    fly = Vector2.new(0.08, 0.30), noclip = Vector2.new(0.08, 0.42),
    typeOnly = Vector2.new(0.82, 0.38), typeSkip = Vector2.new(0.82, 0.49), typeAll = Vector2.new(0.82, 0.60),
    tpGo = Vector2.new(0.72, 0.38), tpBack = Vector2.new(0.72, 0.49),
}
local moving = nil -- { fb, input, start, from } while a button is being dragged
local aimBtnActive = false
local updateFloatButtons

aimBtnRender = function(active) aimBtnActive = active end

local function posFor(id)
    local p = F.btnPos[id]
    if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
        return Vector2.new(clamp(p.x, 0.02, 0.98), clamp(p.y, 0.02, 0.98))
    end
    return FLOAT_DEFAULTS[id] or Vector2.new(0.5, 0.5)
end

local function makeFloatButton(o)
    local size = o.size or (TOUCH and 54 or 46)
    local btn = create("TextButton", {
        Name = "btn_" .. tostring(o.id), AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(size, size),
        BackgroundColor3 = T.elev, BackgroundTransparency = 0.15, AutoButtonColor = false, Text = o.text,
        Font = Enum.Font.GothamBlack, TextSize = 14, TextColor3 = T.text, Visible = false, Parent = gui,
    })
    create("UICorner", { CornerRadius = UDim.new(0.5, 0), Parent = btn })
    local st = stroke(btn, accent, 2)
    local fb = { id = o.id, btn = btn, o = o, down = false }
    bindAccent(function(c)
        st.Color = c
        if fb.lastOn then btn.BackgroundColor3 = c end
    end)
    function fb.reposition()
        local p = posFor(o.id)
        btn.Position = UDim2.fromScale(p.X, p.Y)
    end
    fb.reposition()
    btn.InputBegan:Connect(function(input)
        local ut = input.UserInputType
        if ut ~= Enum.UserInputType.Touch and ut ~= Enum.UserInputType.MouseButton1 then return end
        if F.uiMoveButtons then
            local m = { fb = fb, input = input, start = input.Position, from = Vector2.new(btn.Position.X.Scale, btn.Position.Y.Scale) }
            moving = m
            local c
            c = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    c:Disconnect()
                    if moving == m then moving = nil end
                    F.btnPos[o.id] = { x = btn.Position.X.Scale, y = btn.Position.Y.Scale }
                end
            end)
            return
        end
        if o.onDown then o.onDown() end
        if o.onUp then
            fb.down = true
            local c
            c = input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then
                    c:Disconnect()
                    if fb.down then
                        fb.down = false
                        o.onUp()
                    end
                end
            end)
        end
    end)
    floatButtons[#floatButtons + 1] = fb
    return fb
end

Janitor.add(UserInputService.InputChanged:Connect(function(input)
    if not moving then return end
    if input ~= moving.input and input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
    local vp = (camera and camera.ViewportSize) or Vector2.new(1280, 720)
    local d = input.Position - moving.start
    local p = moving.from + Vector2.new(d.X / math.max(vp.X, 1), d.Y / math.max(vp.Y, 1))
    moving.fb.btn.Position = UDim2.fromScale(clamp(p.X, 0.02, 0.98), clamp(p.Y, 0.02, 0.98))
end))

applyButtonPositions = function(t)
    F.btnPos = cloneTable(t)
    for _, fb in ipairs(floatButtons) do fb.reposition() end
end

updateFloatButtons = function()
    for _, fb in ipairs(floatButtons) do
        local o, btn = fb.o, fb.btn
        local show = F.uiMoveButtons or o.visible()
        if btn.Visible ~= show then btn.Visible = show end
        if not show and fb.down then
            fb.down = false
            if o.onUp then o.onUp() end
        end
        if show then
            local text = o.label and o.label() or o.text
            if text ~= fb.lastText then
                fb.lastText = text
                btn.Text = text
            end
            local on = (not F.uiMoveButtons) and o.active ~= nil and (o.active() and true or false)
            if on ~= fb.lastOn then
                fb.lastOn = on
                tween(btn, 0.12, { BackgroundColor3 = on and accent or T.elev })
            end
        end
    end
end

makeFloatButton({ id = "menu", text = "J*", size = TOUCH and 50 or 42,
    visible = function() return F.uiButton or (TOUCH and not UserInputService.KeyboardEnabled) end, -- touch-only devices always keep a way back in
    onDown = function() setVisible(not panelVisible) end })

local aimFb = makeFloatButton({ id = "aim", text = "AIM", size = F.aimBtnSize,
    visible = function() return F.aimBtnShow and (F.aimEnabled or F.pAimEnabled) and F.aimMode ~= "Always" end,
    label = function() return (aimBtnActive and lockEnt) and "LOCK" or "AIM" end,
    active = function() return aimBtnActive end,
    onDown = function() if F.aimMode == "Toggle" then aimToggled = not aimToggled else aimHeld = true end end,
    onUp = function() if F.aimMode ~= "Toggle" then aimHeld = false end end })
aimBtn = aimFb.btn

makeFloatButton({ id = "up", text = "UP", size = TOUCH and 60 or 50,
    visible = function() return F.flyEnabled and F.flyButtons end,
    active = function() return Mv.flyUp end,
    onDown = function() Mv.flyUp = true end, onUp = function() Mv.flyUp = false end })
makeFloatButton({ id = "down", text = "DOWN", size = TOUCH and 60 or 50,
    visible = function() return F.flyEnabled and F.flyButtons end,
    active = function() return Mv.flyDown end,
    onDown = function() Mv.flyDown = true end, onUp = function() Mv.flyDown = false end })
makeFloatButton({ id = "fly", text = "FLY",
    visible = function() return F.quickBar end,
    active = function() return F.flyEnabled end,
    onDown = function() if Setters.flyEnabled then Setters.flyEnabled(not F.flyEnabled) end end })
makeFloatButton({ id = "noclip", text = "NC",
    visible = function() return F.quickBar end,
    active = function() return F.noclip end,
    onDown = function() if Setters.noclip then Setters.noclip(not F.noclip) end end })
makeFloatButton({ id = "typeOnly", text = "ONLY", size = TOUCH and 56 or 48,
    visible = function() return F.typeButtons end,
    onDown = function() Types.onlyAtCrosshair() end })
makeFloatButton({ id = "typeSkip", text = "SKIP", size = TOUCH and 56 or 48,
    visible = function() return F.typeButtons end,
    onDown = function() Types.skipAtCrosshair() end })
makeFloatButton({ id = "typeAll", text = "ALL", size = TOUCH and 56 or 48,
    visible = function() return F.typeButtons end,
    onDown = function() Types.reset() end })
makeFloatButton({ id = "tpGo", text = "TP", size = TOUCH and 56 or 48,
    visible = function() return F.tpButtons end,
    onDown = function() Social.teleportSelected() end })
makeFloatButton({ id = "tpBack", text = "BACK", size = TOUCH and 56 or 48,
    visible = function() return F.tpButtons end,
    onDown = function() Social.back() end })
makeFloatButton({ id = "panic", text = "X",
    visible = function() return F.panicBtn end,
    onDown = function() if env.JiionNpcZenUnload then env.JiionNpcZenUnload() end end })

hint.Text = TOUCH and "tap J* to open" or (F.uiKey.name .. "  toggles panel")

-- Input + loops + lifecycle
------------------------------------------------------------------------------------------------
Janitor.add(UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if UserInputService:GetFocusedTextBox() then return end
    if bindMatches(F.uiKey, input) then setVisible(not panelVisible) end
    for _, k in ipairs(Social.keys) do
        if bindMatches(F[k.flag], input) then pcall(k.fn) end
    end
end))

Janitor.add(Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function() camera = Workspace.CurrentCamera end))

for _, p in ipairs(Players:GetPlayers()) do hookPlayer(p) end
Janitor.add(Players.PlayerAdded:Connect(hookPlayer))
Janitor.add(Players.PlayerRemoving:Connect(function(p)
    if p.Character then removeEntity(p.Character) end
end))

scanWorkspace() -- one pass now, then incremental via DescendantAdded
Janitor.add(Workspace.DescendantAdded:Connect(function(d)
    if d:IsA("Humanoid") then considerHumanoid(d) end
end))

local lblT = 0
local function viewStep(dt) -- after the camera script, so the FOV override is not overwritten before it is drawn
    if camera then
        local o = Mv.orig
        if F.camFovEnabled then
            if o.fov == nil then o.fov = camera.FieldOfView end
            setIf(camera, "FieldOfView", F.camFov)
        elseif o.fov ~= nil then
            camera.FieldOfView = o.fov
            o.fov = nil
        end
    end
    updateFloatButtons()
    Social.step(dt)
    if Fx.step then Fx.step(dt) end
    local nowT = os.clock()
    if nowT - lblT > 0.5 then
        lblT = nowT
        Types.refreshRows()
        Pl.liveStep()
        npcLbl.count.Text = string.format("Tracked: %d   Bosses: %d", Stats.count, Stats.bosses)
        local n = Stats.nearest
        if n and n.hum.Parent then
            npcLbl.nearest.Text = string.format("Nearest: %s  %d studs  %d/%d hp", n.label, math.floor(n.dist), math.floor(n.hum.Health), math.floor(n.hum.MaxHealth))
        else
            npcLbl.nearest.Text = "Nearest: none"
        end
    end
end

local PRIORITY = Enum.RenderPriority.Camera.Value
local BIND = { aim = "JiionNpcZenAim", esp = "JiionNpcZenEsp", view = "JiionNpcZenView" }
RunService:BindToRenderStep(BIND.aim, PRIORITY + 1, guard("aim", aimStep))    -- after the camera script
RunService:BindToRenderStep(BIND.esp, PRIORITY + 2, guard("esp", espStep))    -- after aim, sees the final camera
RunService:BindToRenderStep(BIND.view, PRIORITY + 3, guard("view", viewStep))
Janitor.add(function()
    for _, name in pairs(BIND) do
        pcall(function() RunService:UnbindFromRenderStep(name) end)
    end
end)

Janitor.add(RunService.Stepped:Connect(guard("noclip", noclipStep)))
Janitor.add(RunService.Heartbeat:Connect(guard("move", moveStep)))
Janitor.add(RunService.Heartbeat:Connect(guard("bring", function(dt) Pl.bringStep(dt) end)))
Janitor.add(UserInputService.JumpRequest:Connect(guard("infJump", function()
    if not F.infJump then return end
    local _, hum = charParts()
    if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
end)))
Janitor.add(lp.Idled:Connect(guard("antiAfk", function()
    if not F.antiAfk then return end
    local vu = game:GetService("VirtualUser")
    vu:CaptureController()
    vu:ClickButton2(Vector2.new())
end)))
Janitor.add(movementRestore)
Janitor.add(function()
    local all = {}
    for m in pairs(entities) do all[#all + 1] = m end
    for _, m in ipairs(all) do removeEntity(m) end
end)

local function unload()
    Janitor.clean()
    if env.JiionNpcZenUnload == unload then env.JiionNpcZenUnload = nil end
end
env.JiionNpcZenUnload = unload

-- optional auto-load of the chosen config slot
if CAP.files then
    local okA, hasA = pcall(isfile, AUTOLOAD_PATH)
    if okA and hasA then
        local okR, slot = pcall(readfile, AUTOLOAD_PATH)
        if okR and type(slot) == "string" then
            slot = slot:gsub("%s+$", "")
            if table.find(SLOTS, slot) and loadSlot(slot, true) then
                Setters.cfgSlot(slot)
                Setters.cfgAutoLoad(true)
                notify("Config", "Auto-loaded " .. slot, 3)
            end
        end
    end
end

Pl.libStart()
selectTab(tabs[1])
setVisible(true)
notify("Jiion npc zen", TOUCH and "Loaded. Tap J* to open or close the panel." or ("Loaded. " .. F.uiKey.name .. " toggles the panel."), 4)
if not CAP.drawing then
    notify("Drawing library missing", "ESP boxes, text and the FOV circle are disabled on this executor. Chams still work.", 6)
end
