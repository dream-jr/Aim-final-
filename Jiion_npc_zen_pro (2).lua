--[[
  Jiion npc zen  -  Roblox executor panel for NPC hunting (touch-first)
  NPC aimbot + NPC ESP + radar + movement + world tools, built on the Jiion mobile script.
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
    tgtNPCs = true, npcOnlyNames = "", npcIgnoreNames = "", npcMinMaxHp = 0, npcMaxMaxHp = 0,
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
    -- players: own aimbot, FOV circle and ESP (separate from the NPC tabs)
    pAimOn = false, pAimMode = "Hold", pAimNeedTool = false, pAimBtnShow = true,
    pAimHitbox = "Head > Torso", pAimPriority = "Closest to Origin",
    pAimWall = true, pAimTeam = true, pAimFriends = false, pAimFF = true, pAimSticky = true, pAimLeash = 1.5, pAimMaxDist = 1000,
    pAimStrength = 35, pAimCurve = "Linear", pAimMaxTurn = 0, pAimDeadzone = 0, pAimHumanize = 0, pAimReaction = 0,
    pAimPredict = false, pAimPredictMode = "Fixed time", pAimPredictTime = 0.1, pAimBulletSpeed = 300, pAimDropComp = false,
    pTrigOn = false, pTrigOnlyAiming = true, pTrigRadius = 25, pTrigDelay = 0.15,
    pFovShow = true, pFovOrigin = "Screen Center", pFovOffX = 0, pFovOffY = 0, pFovRadius = 150, pFovSides = 64, pFovThick = 1.5,
    pFovFilled = false, pFovColor = "Violet", pFovLockColor = "Rose", pFovRainbow = false, pAimSnapline = false, pAimHud = true,
    pEspOn = false, pEspTeamCheck = false, pEspMaxDist = 2000, pEspLimit = 40, pEspTextSize = 13, pEspColorMode = "Team / enemy",
    pEspVisCheck = false, pEspFade = false,
    pEspBox = "Corners", pEspBoxMode = "Rig", pEspBoxWidth = 0.6, pEspBoxOutline = true, pEspBoxThick = 1.5, pEspBoxFill = false, pEspFillOpacity = 0.15,
    pEspName = "Display", pEspDist = true, pEspDistUnit = "Studs", pEspHealth = "Bar", pEspHealthSide = "Left", pEspTool = false, pEspFlags = false,
    pEspTracer = false, pEspTracerFrom = "Bottom", pEspTracerTo = "Feet", pEspTracerThick = 1, pEspLook = false, pEspLookLen = 12,
    pEspSkeleton = false, pEspSkelThick = 1, pEspHeadDot = false, pEspArrows = false, pEspArrowRadius = 200,
    pEspChams = false, pEspChamsWalls = true, pEspChamsFill = 0.6,
    pColEnemy = "Rose", pColAlly = "Emerald", pColVisible = "Amber", pColFriend = "Cyan", pColTarget = "Gold",
    keyPAim = { kind = "None", name = "None" }, keyPEsp = { kind = "None", name = "None" },
    -- teams: detection, and how teammates look in the player ESP
    pTeamDetect = "Auto", pTeamInvert = false,
    pTeamBox = "Dashed", pTeamColorFrom = "Game team color", pTeamOpacity = 0.75, pTeamBadge = true, pTeamName = "Display", pTeamDist = true,
    pTeamHealth = "Bar", pTeamTracer = false, pTeamSkeleton = false, pTeamHeadDot = false, pTeamChams = false,
    -- bring NPCs to me
    bringOn = false, bringMode = "Front line", bringDist = 12, bringHover = 0, bringMax = 15, bringRange = 300, bringFace = true, bringFreeze = true,
    keyBring = { kind = "None", name = "None" },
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
    uiTheme = "Midnight", uiScale = 1, uiTransp = 0, uiCustomR = 255, uiCustomG = 120, uiCustomB = 200,
    -- configs tab (session flags, never written into a config)
    cfgScope = "This game", cfgFilter = "This game", cfgSort = "Recent", cfgQuery = "",
}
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

local function newDrawing(class, props)
    local ok, d = pcall(Drawing.new, class)
    if not ok or not d then return nil end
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

------------------------------------------------------------------------------------------------
-- Players (ESP + aimbot) and Configs: state and pure helpers here, the tabs and per-frame work in
-- Pl.install() / Cfg.install() further down. Two tables keep the main chunk under the 200-local limit.
------------------------------------------------------------------------------------------------
local Pl = { held = false, toggled = false, btnActive = false }
local Cfg = { max = 100, nameMax = 32, gameMax = 48 }
-- BEGIN player pure helpers
Pl.BOX3D = { w = 3.4, d = 2.0 } -- studs, width and depth of the 3D box (uncalibrated; the height comes from the rig)

Pl.rainbow = function(t) return Color3.fromHSV((t * 0.25) % 1, 0.85, 1) end

-- near = red, far = green
Pl.distColor = function(d, maxD) return healthColor(clamp(d / math.max(maxD, 1), 0, 1)) end

Pl.fmtDist = function(d, unit)
    if unit == "Meters" then return string.format("[%d m]", math.floor(d * 0.28 + 0.5)) end -- 1 stud = 0.28 m
    return string.format("[%d studs]", math.floor(d + 0.5))
end

-- colour of one player: aimed target > friend > visible > the chosen colour mode
Pl.pickColor = function(o)
    local c = o.cols
    if o.target then return c.target end
    if o.friend then return c.friend end
    if o.visCheck and o.visible then return c.visible end
    if o.mode == "Health" then return healthColor(o.frac) end
    if o.mode == "Distance" then return Pl.distColor(o.dist, o.maxDist) end
    if o.mode == "Rainbow" then return Pl.rainbow(o.now + o.phase) end
    return o.enemy and c.enemy or c.ally
end

-- lower score = better target
Pl.score = function(mode, d2, dist, hp)
    if mode == "Closest Distance" then return dist + d2 * 0.001 end
    if mode == "Lowest Health" then return hp + d2 * 0.001 end
    if mode == "Highest Health" then return -hp + d2 * 0.001 end
    return d2
end

-- scales the per-frame turn fraction by how far off the aim still is (degrees)
Pl.curveAlpha = function(curve, alpha, angDeg)
    if curve == "Ease out" then return alpha * clamp(math.sqrt(math.max(angDeg, 0) / 30), 0.08, 1) end
    if curve == "Human" then return alpha * (0.35 + 0.65 * clamp(angDeg / 25, 0, 1)) end
    return alpha
end

-- slow wobble (degrees) around the aim point, never larger than ampDeg
Pl.jitter = function(t, ampDeg)
    if ampDeg <= 0 then return 0, 0 end
    return ampDeg * 0.5 * (math.sin(t * 7.3) + math.sin(t * 3.1 + 1.7)),
        ampDeg * 0.5 * (math.sin(t * 5.9 + 0.4) + math.sin(t * 2.3 + 2.9))
end

Pl.tracerFrom = function(kind, vp, mouse, aim)
    if kind == "Center" then return vp.X / 2, vp.Y / 2 end
    if kind == "Top" then return vp.X / 2, 0 end
    if kind == "Cursor" then return mouse.X, mouse.Y end
    if kind == "Aim origin" then return aim.X, aim.Y end
    return vp.X / 2, vp.Y
end

-- corner i of a box: i = 1 + (x > 0 and 4 or 0) + (y > 0 and 2 or 0) + (z > 0 and 1 or 0)
Pl.cubeCorners = function(cf, w, h, d)
    local out = {}
    for ix = -1, 1, 2 do
        for iy = -1, 1, 2 do
            for iz = -1, 1, 2 do
                out[#out + 1] = cf:PointToWorldSpace(Vector3.new(ix * w * 0.5, iy * h * 0.5, iz * d * 0.5))
            end
        end
    end
    return out
end

-- the 12 edges: every pair of corners that differ in exactly one axis
Pl.CUBE_EDGES = (function()
    local e = {}
    for a = 0, 7 do
        for _, bit in ipairs({ 1, 2, 4 }) do
            if math.floor(a / bit) % 2 == 0 then e[#e + 1] = { a + 1, a + bit + 1 } end
        end
    end
    return e
end)()

-- upright orientation facing the flat part of `look`
Pl.yawCF = function(pos, look)
    local l = Vector3.new(look.X, 0, look.Z)
    if l.Magnitude < 1e-3 then return CFrame.new(pos) end
    return CFrame.lookAt(pos, pos + l)
end

-- ---- config manager: file-name safe ids, names, index validation, filtering, sorting ----
Cfg.cleanName = function(s, max)
    if type(s) ~= "string" then return nil end
    s = string.gsub(s, "%c", " ")
    s = string.gsub(s, "%s+", " ")
    s = string.match(s, "^%s*(.-)%s*$")
    local n = utf8.len(s)
    if not n then
        s = string.gsub(s, "[\128-\255]", "?")
        n = #s
    end
    if n > max then s = string.sub(s, 1, utf8.offset(s, max + 1) - 1) end
    if s == "" then return nil end
    return s
end

-- "Name", then "Name 2", "Name 3" ... when other configs already use it (case-insensitive)
Cfg.uniqueName = function(entries, base)
    local used = {}
    for _, e in ipairs(entries) do used[string.lower(e.name)] = true end
    if not used[string.lower(base)] then return base end
    for i = 2, #entries + 2 do
        local suffix = " " .. i
        local name = (Cfg.cleanName(base, Cfg.nameMax - #suffix) or base) .. suffix
        if not used[string.lower(name)] then return name end
    end
    return base
end

Cfg.newId = function(used)
    for _ = 1, 50 do
        local id = string.format("%08x%04x", os.time() % 0x100000000, math.random(0, 0xFFFF))
        if not used[id] then return id end
    end
    return nil
end

-- key of the per-game auto-load table: "any" for configs that work everywhere
Cfg.autoKey = function(placeId)
    if placeId == 0 then return "any" end
    return string.format("%d", placeId)
end

Cfg.int = function(v, lim) return type(v) == "number" and v == v and v >= 0 and v < lim and v == math.floor(v) end

-- index file -> { entries, auto } or nil and a reason. Every field is checked before it is trusted.
Cfg.decodeIndex = function(data)
    if type(data) ~= "table" or type(data.entries) ~= "table" then return nil, "not a config index" end
    local entries, ids = {}, {}
    for _, e in ipairs(data.entries) do
        if #entries >= Cfg.max then break end
        if type(e) == "table" and type(e.id) == "string" and #e.id >= 4 and #e.id <= 24
            and string.match(e.id, "^[%w_]+$") and not ids[e.id] and Cfg.int(e.placeId, 1e15) then
            ids[e.id] = true
            local stamp = function(v) return (type(v) == "number" and v == v and v >= 0 and v < 1e11) and v or 0 end
            entries[#entries + 1] = {
                id = e.id,
                name = Cfg.cleanName(e.name, Cfg.nameMax) or "Config",
                placeId = e.placeId,
                gameId = Cfg.int(e.gameId, 1e15) and e.gameId or 0,
                game = Cfg.cleanName(e.game, Cfg.gameMax) or "Unknown game",
                created = stamp(e.created), updated = stamp(e.updated),
            }
        end
    end
    local auto = {}
    if type(data.auto) == "table" then
        for k, v in pairs(data.auto) do
            if type(k) == "string" and (k == "any" or string.match(k, "^%d+$")) and type(v) == "string" and ids[v] then auto[k] = v end
        end
    end
    return { entries = entries, auto = auto }
end

Cfg.encodeIndex = function(idx)
    local entries, auto = {}, {}
    for i, e in ipairs(idx.entries) do
        entries[i] = { id = e.id, name = e.name, placeId = e.placeId, gameId = e.gameId, game = e.game, created = e.created, updated = e.updated }
    end
    for k, v in pairs(idx.auto) do auto[k] = v end
    return { v = 1, entries = entries, auto = auto }
end

-- "This game" shows configs saved for this place plus the ones for any game; "All games" shows everything
Cfg.visible = function(entries, placeId, filter, query)
    local out, q = {}, string.lower(query or "")
    for _, e in ipairs(entries) do
        local ok = filter == "All games" or e.placeId == 0 or e.placeId == placeId
        if ok and q ~= "" then
            ok = string.find(string.lower(e.name), q, 1, true) ~= nil or string.find(string.lower(e.game), q, 1, true) ~= nil
        end
        if ok then out[#out + 1] = e end
    end
    return out
end

Cfg.sort = function(list, mode, placeId)
    local out = {}
    for i, e in ipairs(list) do out[i] = e end
    table.sort(out, function(a, b)
        local la, lb = string.lower(a.name), string.lower(b.name)
        if mode == "Name" then
            if la ~= lb then return la < lb end
        elseif mode == "Game" then
            local ga, gb = (a.placeId == placeId) and 0 or 1, (b.placeId == placeId) and 0 or 1
            if ga ~= gb then return ga < gb end
            local na, nb = string.lower(a.game), string.lower(b.game)
            if na ~= nb then return na < nb end
            if la ~= lb then return la < lb end
        else
            if a.updated ~= b.updated then return a.updated > b.updated end
            if la ~= lb then return la < lb end
        end
        return a.id < b.id
    end)
    return out
end

-- which config to load on start: this game's own default, else the "any game" one
Cfg.pickAuto = function(idx, placeId)
    local id = idx.auto[Cfg.autoKey(placeId)] or idx.auto.any
    if not id then return nil end
    for _, e in ipairs(idx.entries) do
        if e.id == id then return e end
    end
    return nil
end
-- teams: a comparable identity per player, from Roblox Teams first, then the attributes / value objects many games use instead
function Pl.teamAttr(o)
    if not o then return nil end
    for _, n in ipairs({ "Team", "TeamName", "team", "TeamId", "TeamColor" }) do
        local ok, v = pcall(o.GetAttribute, o, n)
        if ok and v ~= nil and v ~= "" then return tostring(v) end
    end
    return nil
end

function Pl.teamValue(o)
    if not o then return nil end
    local holders = { o }
    local ok, ls = pcall(o.FindFirstChild, o, "leaderstats")
    if ok and ls then holders[2] = ls end
    for _, h in ipairs(holders) do
        local okV, v = pcall(function() return h:FindFirstChild("Team") or h:FindFirstChild("TeamName") end)
        if okV and v then
            local okVal, val = pcall(function() return v.Value end)
            if okVal and val ~= nil and val ~= "" then return tostring(val) end
        end
    end
    return nil
end

-- key (equal for teammates), the team's colour if known, and where it came from; key is nil when no team is found
function Pl.teamInfo(plr, mode)
    mode = mode or "Auto"
    if mode ~= "Attributes / values only" then
        local team = plr.Team
        if team ~= nil and not plr.Neutral then
            local nm = type(team) == "string" and team or team.Name
            local color
            pcall(function() color = team.TeamColor.Color end)
            return "t:" .. tostring(nm), color, "Roblox team " .. tostring(nm)
        end
        if mode == "Roblox teams only" then return nil end
    end
    local ch = plr.Character
    local v = Pl.teamAttr(plr) or Pl.teamAttr(ch) or Pl.teamValue(plr) or Pl.teamValue(ch)
    if v then return "a:" .. v, nil, "attribute / value " .. v end
    return nil
end

Pl.teamCache = setmetatable({}, { __mode = "k" })
function Pl.teamOf(plr, now)
    now = now or os.clock()
    local c = Pl.teamCache[plr]
    if c and now - c.t < 1 then return c end
    local key, color, src = Pl.teamInfo(plr, F.pTeamDetect)
    c = { t = now, key = key, color = color, src = src }
    Pl.teamCache[plr] = c
    return c
end

-- unknown teams are never allies, so a game without teams treats everybody as an enemy
function Pl.isAlly(plr, now)
    local mine, theirs = Pl.teamOf(lp, now).key, Pl.teamOf(plr, now).key
    if mine == nil or theirs == nil then return false end
    local same = mine == theirs
    if F.pTeamInvert then same = not same end
    return same
end

-- slot offsets (x = right, z = forward) for n NPCs standing around the player
function Pl.bringSlots(n, mode, dist, spacing)
    local out = {}
    if n <= 0 then return out end
    if mode == "Ring" then
        for k = 1, n do
            local th = (k - 1) / n * 2 * math.pi
            out[k] = { x = math.sin(th) * dist, z = math.cos(th) * dist }
        end
    elseif mode == "Cluster" then
        local cols = math.ceil(math.sqrt(n))
        for k = 1, n do
            local i = k - 1
            out[k] = { x = (i % cols - (cols - 1) / 2) * spacing, z = dist + math.floor(i / cols) * spacing }
        end
    else
        for k = 1, n do out[k] = { x = (k - (n + 1) / 2) * spacing, z = dist } end
    end
    return out
end

Pl.finiteV3 = function(v) return v.X == v.X and v.Y == v.Y and v.Z == v.Z and math.abs(v.X) < 1e6 and math.abs(v.Y) < 1e6 and math.abs(v.Z) < 1e6 end
-- END player pure helpers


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

local function isEnemy(ent)
    local p = ent.player
    if not p then return true end
    return not Pl.isAlly(p)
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
    if ent.player then return false end -- real players have their own tabs (Pl)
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
    local c = camera.ViewportSize / 2
    if F.fovOrigin == "Custom" then return c + Vector2.new(F.fovOffX, F.fovOffY) end
    return c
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

local function aimValid(ent)
    if not (ent.hum and ent.hum.Parent and ent.root and ent.root.Parent and ent.head and ent.head.Parent) then return false end
    if ent.hum.Health <= 0 then return false end
    if not entityKindAllowed(ent) then return false end
    if ent.typeKey and not typeEnabled(F.typeAim, F.typeAimDefault, ent.typeKey) then return false end
    if F.aimTeamCheck and not isEnemy(ent) then return false end
    if F.aimIgnoreFF and ent.model:FindFirstChildOfClass("ForceField") then return false end
    if F.aimIgnoreFriends and ent.player and isFriend(ent.player) then return false end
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
    local hb = F.aimHitbox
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

local function predictedPos(part, camPos)
    local pos = part.Position
    if not F.aimPredict then return pos end
    local t = F.aimPredictTime
    if F.aimPredictMode == "Projectile speed" then
        t = (pos - camPos).Magnitude / math.max(F.aimBulletSpeed, 1) -- uncalibrated, see slider
    end
    pos = pos + part.AssemblyLinearVelocity * t
    if F.aimDropComp and F.aimPredictMode == "Projectile speed" then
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
    if not F.aimEnabled then return false end
    if UserInputService:GetFocusedTextBox() then return false end
    if F.aimNeedTool and not (lp.Character and lp.Character:FindFirstChildOfClass("Tool")) then return false end
    if F.aimMode == "Always" then return true end
    if F.aimMode == "Toggle" then return aimToggled end
    return aimHeld
end

local function pickTarget(origin, radius)
    radius = radius or F.fovRadius
    local camPos = camera.CFrame.Position
    local bestEnt, bestPart, bestScore
    for _, ent in pairs(entities) do
        if aimValid(ent) then
            local dist = (ent.root.Position - camPos).Magnitude
            if dist <= F.aimMaxDist then
                for pi, part in ipairs(aimParts(ent)) do
                    if part.Parent then
                        local v = camera:WorldToViewportPoint(predictedPos(part, camPos))
                        if v.Z > 0 then
                            local d2 = (Vector2.new(v.X, v.Y) - origin).Magnitude
                            if d2 <= radius and ((not F.aimWallCheck) or aimVisible(part.Position, ent.model)) then
                                local score
                                if F.aimPriority == "Closest Distance" then
                                    score = dist + d2 * 0.001
                                elseif F.aimPriority == "Lowest Health" then
                                    score = ent.hum.Health + d2 * 0.001
                                elseif F.aimPriority == "Highest Health" then
                                    score = -ent.hum.Health + d2 * 0.001
                                elseif F.aimPriority == "Highest Max Health" then
                                    score = -ent.hum.MaxHealth + d2 * 0.001
                                else
                                    score = d2
                                end
                                if F.aimBossFirst and isBoss(ent) then score = score - 1e7 end
                                if F.aimHitbox == "Head > Torso" then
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
    local camPos = camera.CFrame.Position
    local pos = predictedPos(part, camPos)
    if (pos - camPos).Magnitude > F.aimMaxDist then return false end
    if camera:WorldToViewportPoint(pos).Z <= 0 then return false end
    if F.aimWallCheck and not aimVisible(part.Position, ent.model) then return false end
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
    if not pickTarget(origin, F.trigRadius) then return end
    lastFire = now
    pcall(function() tool:Activate() end)
end

local fovCircle, snapLine
if CAP.drawing then
    fovCircle = newDrawing("Circle", { Thickness = 1.5, NumSides = 64, Filled = false, Transparency = 1 })
    snapLine = newDrawing("Line", { Thickness = 1 })
    Janitor.add(function()
        for _, o in ipairs({ fovCircle, snapLine }) do
            pcall(function() if o.Remove then o:Remove() else o:Destroy() end end)
        end
    end)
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

    local plLock = Pl.aimStep and Pl.aimStep(dt, now) -- the player aimbot goes first; the NPC aimbot only runs when it is not locked
    local active = aimActive() and not Social.target -- no aim lock or auto-fire while the camera is on another player
    aimBtnRender(active)
    if F.trigEnabled and not Social.target then triggerStep(origin, now, active) end

    if not active or plLock then
        lockEnt, lockPart = nil, nil
        return
    end

    if not (F.aimSticky and lockEnt and targetStillValid(lockEnt, lockPart)) then
        lockEnt, lockPart = pickTarget(origin)
    end
    if not (lockEnt and lockPart) then return end

    local pos = predictedPos(lockPart, camera.CFrame.Position)
    local v = camera:WorldToViewportPoint(pos)
    if snapLine and F.aimSnapline then
        snapLine.From = origin
        snapLine.To = Vector2.new(v.X, v.Y)
        snapLine.Color = pal(F.fovColor)
        snapLine.Visible = true
    end

    local alpha = smoothAlpha(F.aimStrength, dt)
    camera.CFrame = stepToward(camera.CFrame, pos, alpha, F.aimMaxTurn, F.aimDeadzone, dt)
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

local function renderEntity(ent, now, vp, mouse)
    if ent.player then
        if Pl.render then Pl.render(ent, now, vp, mouse) end
        return
    end
    local want = F.espEnabled and entityKindAllowed(ent)
        and (ent.typeKey == nil or typeEnabled(F.typeEsp, F.typeEspDefault, ent.typeKey))
    local enemy = isEnemy(ent)
    if want and F.espTeamCheck and not enemy then want = false end
    local hum, root, head = ent.hum, ent.root, ent.head
    if want and (hum.Health <= 0 or not root.Parent or not head.Parent) then want = false end
    local dist = 0
    if want then
        dist = (root.Position - camera.CFrame.Position).Magnitude
        if dist > F.espMaxDist then want = false end
        if want and ent.rank > F.npcMaxTracked then want = false end -- only the nearest N are drawn
    end
    if not want then
        if ent.shown then hideEntity(ent); ent.shown = false end
        return
    end
    ent.shown = true

    if F.espVisCheck and now - ent.visT > 0.1 then
        ent.visT = now
        refreshRay(now)
        ent.vis = isVisible(head.Position, ent.model)
    end

    local color
    if F.espNearestHi and ent.rank == 1 and not ent.player then
        color = pal(F.colNearest)
    elseif isBoss(ent) then
        color = pal(F.colBoss)
    elseif F.espVisCheck and ent.vis then
        color = pal(F.colVisible)
    elseif F.espTeamColors and ent.player and ent.player.Team then
        color = ent.player.TeamColor.Color
    else
        color = enemy and pal(F.colEnemy) or pal(F.colAlly)
    end

    -- chams (Highlight): works without the Drawing library
    if F.espChams then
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
            hl.FillTransparency = F.espChamsFill
            hl.OutlineTransparency = 0
            hl.DepthMode = F.espChamsWalls and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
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

    local rv = camera:WorldToViewportPoint(root.Position)
    local front = rv.Z > 0
    local rootOnScreen = front and rv.X >= 0 and rv.X <= vp.X and rv.Y >= 0 and rv.Y <= vp.Y

    -- off-screen arrow (camera space, also covers targets behind the camera)
    if F.espArrows and not rootOnScreen and d.arrow then
        local rel = camera.CFrame:PointToObjectSpace(root.Position)
        local dir = Vector2.new(rel.X, -rel.Y)
        if dir.Magnitude < 1e-4 then dir = Vector2.new(0, 1) end
        dir = dir.Unit
        local perp = Vector2.new(-dir.Y, dir.X)
        local c = vp / 2 + dir * F.espArrowRadius
        d.arrow.PointA = c + dir * 12
        d.arrow.PointB = c - dir * 6 + perp * 8
        d.arrow.PointC = c - dir * 6 - perp * 8
        d.arrow.Color = color
        d.arrow.Visible = true
    else
        vis(d.arrow, false)
    end

    local x, y, w, h, cx
    if F.npcBoxMode == "Bounding box" then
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
            w = h * F.espBoxWidth
            cx = rv.X
            x, y = cx - w * 0.5, topV.Y
        end
    end
    if not (x and h > 2 and w > 2 and h < vp.Y * 6) then
        for _, o in ipairs(d.body) do vis(o, false) end
        return
    end
    local size = F.espTextSize

    -- box
    if F.espBox then
        if F.espBoxStyle == "Box" then
            for _, l in ipairs(d.corners) do vis(l, false) end
            setSq(d.boxOutline, x, y, w, h)
            setSq(d.box, x, y, w, h, color)
        else
            vis(d.boxOutline, false)
            vis(d.box, false)
            local cl = math.max(math.min(w, h) * 0.28, 3)
            local c = d.corners
            setLine(c[1], x, y, x + cl, y, color)
            setLine(c[2], x, y, x, y + cl, color)
            setLine(c[3], x + w, y, x + w - cl, y, color)
            setLine(c[4], x + w, y, x + w, y + cl, color)
            setLine(c[5], x, y + h, x + cl, y + h, color)
            setLine(c[6], x, y + h, x, y + h - cl, color)
            setLine(c[7], x + w, y + h, x + w - cl, y + h, color)
            setLine(c[8], x + w, y + h, x + w, y + h - cl, color)
        end
        if F.espBoxFill then setSq(d.boxFill, x, y, w, h, color) else vis(d.boxFill, false) end
    else
        vis(d.boxOutline, false); vis(d.box, false); vis(d.boxFill, false)
        for _, l in ipairs(d.corners) do vis(l, false) end
    end

    -- health
    local frac = clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
    if F.espHealthBar then
        setSq(d.hpBg, x - 7, y - 1, 5, h + 2)
        setSq(d.hpFill, x - 6, y + h * (1 - frac), 3, h * frac, healthColor(frac))
    else
        vis(d.hpBg, false); vis(d.hpFill, false)
    end
    if F.espHealthText then
        setText(d.hpText, string.format("%d/%d", math.floor(hum.Health), math.floor(hum.MaxHealth)), x - 30, y + h * (1 - frac) - size * 0.5, Color3.new(1, 1, 1), size)
    else
        vis(d.hpText, false)
    end

    -- labels
    if F.espName then
        local nm = ent.player and ent.player.Name or ent.label
        if F.espBossTag and isBoss(ent) then nm = nm .. " [BOSS]" end
        setText(d.name, nm, cx, y - size - 3, Color3.new(1, 1, 1), size)
    else
        vis(d.name, false)
    end
    local lineY = y + h + 2
    if F.espDist then
        setText(d.dist, string.format("[%d studs]", math.floor(dist)), cx, lineY, color, size)
        lineY = lineY + size + 1
    else
        vis(d.dist, false)
    end
    local tool = F.espTool and ent.model:FindFirstChildOfClass("Tool")
    if tool then
        setText(d.tool, tool.Name, cx, lineY, Color3.fromRGB(200, 200, 215), size)
    else
        vis(d.tool, false)
    end

    -- tracer
    if F.espTracer then
        local ox, oy
        if F.espTracerOrigin == "Center" then
            ox, oy = vp.X / 2, vp.Y / 2
        elseif F.espTracerOrigin == "Cursor" then
            ox, oy = mouse.X, mouse.Y
        else
            ox, oy = vp.X / 2, vp.Y
        end
        setLine(d.tracer, ox, oy, cx, y + h, color)
    else
        vis(d.tracer, false)
    end

    -- head dot
    if F.espHeadDot then
        local hv = camera:WorldToViewportPoint(head.Position)
        if hv.Z > 0 and d.dot then
            d.dot.Position = Vector2.new(hv.X, hv.Y)
            d.dot.Radius = clamp(h * 0.07, 2, 14)
            d.dot.Color = color
            d.dot.Visible = true
        else
            vis(d.dot, false)
        end
    else
        vis(d.dot, false)
    end

    -- skeleton
    if F.espSkeleton then
        local list = ent.r15 and R15_PAIRS or R6_PAIRS
        for i, pr in ipairs(list) do
            local line = d.skel[i]
            local a, b = partOf(ent, pr[1]), partOf(ent, pr[2])
            if line and a and b then
                local av = camera:WorldToViewportPoint(a.Position)
                local bv = camera:WorldToViewportPoint(b.Position)
                if av.Z > 0 and bv.Z > 0 then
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
    if Pl.espFrame then Pl.espFrame(now) end
    local vp = camera.ViewportSize
    local mouse = UserInputService:GetMouseLocation()
    local dead
    for model, ent in pairs(entities) do
        if (not model.Parent) or (not ent.hum.Parent) then
            dead = dead or {}
            dead[#dead + 1] = model
        else
            renderEntity(ent, now, vp, mouse)
        end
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
                Brightness = Lighting.Brightness, ClockTime = Lighting.ClockTime, FogEnd = Lighting.FogEnd,
                GlobalShadows = Lighting.GlobalShadows, Ambient = Lighting.Ambient, OutdoorAmbient = Lighting.OutdoorAmbient,
            }
        end
        setIf(Lighting, "Brightness", 2)
        setIf(Lighting, "ClockTime", 14)
        setIf(Lighting, "FogEnd", 1e6)
        setIf(Lighting, "GlobalShadows", false)
        setIf(Lighting, "Ambient", Color3.fromRGB(190, 190, 190))
        setIf(Lighting, "OutdoorAmbient", Color3.fromRGB(190, 190, 190))
    elseif o.light then
        for k, v in pairs(o.light) do pcall(function() Lighting[k] = v end) end
        o.light = nil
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
local THEME_ORDER = { "Midnight", "Graphite", "AMOLED", "Ocean", "Sakura", "Aurora", "Crimson", "Forest", "Dusk", "Winter", "Light" }
local THEME_KEYS = { "bg", "side", "elev", "elev2", "hover", "stroke", "text", "sub" }
local T = {}
for _, k in ipairs(THEME_KEYS) do T[k] = THEMES.Midnight[k] end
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
local WIN_W = math.min(620, math.floor(vpNow.X - 40))
local WIN_H = math.min(420, math.floor(vpNow.Y - 40))
local SIDE_W = 150

local main = create("CanvasGroup", {
    Name = "Window", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(WIN_W, WIN_H), BackgroundColor3 = T.bg, BorderSizePixel = 0,
    GroupTransparency = 1, Visible = false, Parent = gui,
})
corner(main, 12)
stroke(main, T.stroke, 1)
local mainScale = create("UIScale", { Scale = 0.94, Parent = main })

-- animated background layers (created before the sidebar and pages, so by default they draw behind them)
Fx.grad = create("Frame", { Name = "FxGradient", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Visible = false, Parent = main })
Fx.gradient = create("UIGradient", { Rotation = 35, Parent = Fx.grad })
Fx.layer = create("Frame", { Name = "FxParticles", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ClipsDescendants = true, Visible = false, Parent = main })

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
        task.delay(0.22, function() if not panelVisible then main.Visible = false end end)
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
local NOSAVE = { cfgScope = true, cfgFilter = true, cfgSort = true, cfgQuery = true, uiMoveButtons = true } -- session flags, never written to a config
local applyButtonPositions -- assigned in the floating-button section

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
    -- configs from before the Players tabs: "Also target real players" meant players were drawn and aimed like NPCs
    if data.tgtPlayers == true and data.pEspOn == nil and data.pAimOn == nil then
        if Setters.pEspOn then pcall(Setters.pEspOn, data.espEnabled ~= false) end
        if Setters.pAimOn then pcall(Setters.pAimOn, data.aimEnabled == true) end
    end
end

local function ensureDir()
    pcall(function()
        if type(makefolder) == "function" and type(isfolder) == "function" and not isfolder(CONFIG_DIR) then makefolder(CONFIG_DIR) end
    end)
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

------------------------------------------------------------------------------------------------
-- Pages
------------------------------------------------------------------------------------------------
local ONOFF_ORIGIN = { "Screen Center", "Custom" }

local npc = addTab("NPC")
local npcLbl = {}
npc:Section("Targets")
npc:Toggle({ name = "Target NPCs (Humanoid models)", flag = "tgtNPCs" })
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

local aim = addTab("Aimbot")
local aimBtn
aim:Section("General")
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
aim:Slider({ name = "Custom origin X offset", flag = "fovOffX", min = -400, max = 400, step = 5, suffix = " px" })
aim:Slider({ name = "Custom origin Y offset", flag = "fovOffY", min = -400, max = 400, step = 5, suffix = " px" })
aim:Slider({ name = "FOV radius", flag = "fovRadius", min = 10, max = 800, step = 5, suffix = " px" })
aim:Toggle({ name = "Filled circle", flag = "fovFilled" })
aim:Toggle({ name = "Snapline to target", flag = "aimSnapline" })
aim:Dropdown({ name = "FOV / snapline color", flag = "fovColor", options = PALETTE_ORDER, swatch = true })

local esp = addTab("ESP")
esp:Section("Detection")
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
esp:Dropdown({ name = "NPC", flag = "colEnemy", options = PALETTE_ORDER, swatch = true })
esp:Dropdown({ name = "Visible", flag = "colVisible", options = PALETTE_ORDER, swatch = true })


------------------------------------------------------------------------------------------------
-- Players: advanced ESP and aimbot, with their own settings (the NPC tabs never touch real players).
-- Runs inside its own function so its locals do not count against the main chunk's 200-local limit.
------------------------------------------------------------------------------------------------
function Pl.install()
local lock, lastFire = nil, 0 -- lock = { ent, part, since }
local function pick(ally, a, e) if ally then return a end return e end -- the teammate setting or the enemy one
local espCols, colArgs, plList = {}, {}, {}
local circ, snap, hudT
if CAP.drawing then
    circ = newDrawing("Circle", { Thickness = 1.5, NumSides = 64, Filled = false, Transparency = 1 })
    snap = newDrawing("Line", { Thickness = 1 })
    hudT = newDrawing("Text", { Center = true, Outline = true, Size = 14, Color = Color3.new(1, 1, 1) })
    Janitor.add(function()
        for _, o in pairs({ circ, snap, hudT }) do
            pcall(function() if o.Remove then o:Remove() else o:Destroy() end end)
        end
    end)
end

------------------------------------------------------------------------------------------------
-- Aimbot
------------------------------------------------------------------------------------------------
local function pOrigin()
    local vp = camera.ViewportSize
    if F.pFovOrigin == "Cursor" then return UserInputService:GetMouseLocation() end
    if F.pFovOrigin == "Custom" then return vp / 2 + Vector2.new(F.pFovOffX, F.pFovOffY) end
    return vp / 2
end

local function pActive()
    if not F.pAimOn then return false end
    if UserInputService:GetFocusedTextBox() then return false end
    if F.pAimNeedTool and not (lp.Character and lp.Character:FindFirstChildOfClass("Tool")) then return false end
    if F.pAimMode == "Always" then return true end
    if F.pAimMode == "Toggle" then return Pl.toggled end
    return Pl.held
end

local function pValid(ent)
    if not ent.player then return false end
    if not (ent.hum and ent.hum.Parent and ent.root and ent.root.Parent and ent.head and ent.head.Parent) then return false end
    if ent.hum.Health <= 0 then return false end
    if F.pAimTeam and not isEnemy(ent) then return false end
    if F.pAimFF and ent.model:FindFirstChildOfClass("ForceField") then return false end
    if F.pAimFriends and isFriend(ent.player) then return false end
    return true
end

-- reused one- and two-part lists, so aiming does not allocate every frame
local function pSet(ent, key, a, b)
    local c = ent.pc
    if not c then c = {}; ent.pc = c end
    local s = c[key]
    if not s or s[1] ~= a or s[2] ~= b then s = { a, b }; c[key] = s end
    return s
end

local function pParts(ent, now)
    local hb = F.pAimHitbox
    if hb == "Head" then return pSet(ent, "h", ent.head) end
    if hb == "Center" then return pSet(ent, "c", ent.root) end
    local torso = ent.model:FindFirstChild("UpperTorso") or ent.model:FindFirstChild("Torso") or ent.root
    if hb == "Torso" then return pSet(ent, "t", torso) end
    if hb == "Head > Torso" then return pSet(ent, "ht", ent.head, torso) end
    if not ent.parts or now - ent.partsT > 1 then -- Closest Part: every visible body part, cached for a second
        local list = {}
        for _, d in ipairs(ent.model:GetDescendants()) do
            if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" and d.Transparency < 0.95 then
                list[#list + 1] = d
                if #list >= 40 then break end
            end
        end
        if #list == 0 then list[1] = ent.root end
        ent.parts, ent.partsT = list, now
    end
    return ent.parts
end

local function pPredicted(part, camPos)
    local pos = part.Position
    if not F.pAimPredict then return pos end
    local t = F.pAimPredictTime
    if F.pAimPredictMode == "Projectile speed" then
        t = (pos - camPos).Magnitude / math.max(F.pAimBulletSpeed, 1) -- uncalibrated, see slider
    end
    pos = pos + part.AssemblyLinearVelocity * t
    if F.pAimDropComp and F.pAimPredictMode == "Projectile speed" then
        pos = pos + Vector3.new(0, 0.5 * Workspace.Gravity * t * t, 0) -- assumes the shot falls at workspace gravity
    end
    return pos
end

local function pPick(origin, radius, now)
    local camPos = camera.CFrame.Position
    local bestEnt, bestPart, bestScore
    for _, ent in pairs(entities) do
        if pValid(ent) then
            local dist = (ent.root.Position - camPos).Magnitude
            if dist <= F.pAimMaxDist then
                for pi, part in ipairs(pParts(ent, now)) do
                    if part.Parent then
                        local v = camera:WorldToViewportPoint(pPredicted(part, camPos))
                        if v.Z > 0 then
                            local d2 = (Vector2.new(v.X, v.Y) - origin).Magnitude
                            if d2 <= radius and ((not F.pAimWall) or aimVisible(part.Position, ent.model)) then
                                local score = Pl.score(F.pAimPriority, d2, dist, ent.hum.Health)
                                if F.pAimHitbox == "Head > Torso" then score = score + (pi - 1) * 100000 end -- head wins whenever it is eligible
                                if not bestScore or score < bestScore then bestEnt, bestPart, bestScore = ent, part, score end
                            end
                        end
                    end
                end
            end
        end
    end
    return bestEnt, bestPart
end

-- a locked target is kept while valid, in range, in front, visible and no farther than leash x FOV radius from the origin
local function pStillValid(ent, part, origin)
    if not (ent and entities[ent.model] and part and part.Parent) then return false end
    if not pValid(ent) then return false end
    local camPos = camera.CFrame.Position
    local pos = pPredicted(part, camPos)
    if (pos - camPos).Magnitude > F.pAimMaxDist then return false end
    local v = camera:WorldToViewportPoint(pos)
    if v.Z <= 0 then return false end
    if (Vector2.new(v.X, v.Y) - origin).Magnitude > F.pFovRadius * F.pAimLeash then return false end
    if F.pAimWall and not aimVisible(part.Position, ent.model) then return false end
    return true
end

local function pTrigger(origin, now, aiming)
    if F.pTrigOnlyAiming and not aiming then return end
    if now - lastFire < F.pTrigDelay then return end
    local tool = lp.Character and lp.Character:FindFirstChildOfClass("Tool")
    if not tool then return end
    if not pPick(origin, F.pTrigRadius, now) then return end
    lastFire = now
    pcall(function() tool:Activate() end)
end

local function drive(dt, now, origin)
    local camCF = camera.CFrame
    local pos = pPredicted(lock.part, camCF.Position)
    if snap and F.pAimSnapline then
        local v = camera:WorldToViewportPoint(pos)
        snap.From = origin
        snap.To = Vector2.new(v.X, v.Y)
        snap.Color = pal(F.pFovLockColor)
        snap.Visible = true
    end
    if F.pAimReaction > 0 and now - lock.since < F.pAimReaction / 1000 then return end -- reaction delay after acquiring a target
    if F.pAimHumanize > 0 then
        local jx, jy = Pl.jitter(now, F.pAimHumanize)
        local dist = (pos - camCF.Position).Magnitude
        pos = pos + camCF.RightVector * (dist * math.tan(math.rad(jx))) + camCF.UpVector * (dist * math.tan(math.rad(jy)))
    end
    local dir = pos - camCF.Position
    local ang = 0
    if dir.Magnitude > 1e-3 then ang = math.deg(math.acos(clamp(camCF.LookVector:Dot(dir.Unit), -1, 1))) end
    local alpha = Pl.curveAlpha(F.pAimCurve, smoothAlpha(F.pAimStrength, dt), ang)
    camera.CFrame = stepToward(camCF, pos, alpha, F.pAimMaxTurn, F.pAimDeadzone, dt)
end

-- called by aimStep every frame; true = the player aimbot is driving the camera this frame (the NPC aimbot then stands down)
Pl.aimStep = function(dt, now)
    local origin = pOrigin()
    local active = pActive() and not Social.target
    Pl.btnActive = active
    if circ then
        local show = F.pAimOn and F.pFovShow
        if show then
            circ.Position = origin
            circ.Radius = F.pFovRadius
            circ.NumSides = F.pFovSides
            circ.Thickness = F.pFovThick
            circ.Filled = F.pFovFilled
            circ.Transparency = F.pFovFilled and 0.25 or 1
            circ.Color = (lock and active) and pal(F.pFovLockColor) or (F.pFovRainbow and Pl.rainbow(now) or pal(F.pFovColor))
        end
        if circ.Visible ~= show then circ.Visible = show end
    end
    if snap and snap.Visible then snap.Visible = false end
    if hudT and hudT.Visible then hudT.Visible = false end

    if F.pTrigOn and not Social.target then pTrigger(origin, now, active) end
    if not active then lock = nil return false end
    if not (lock and F.pAimSticky and pStillValid(lock.ent, lock.part, origin)) then
        local e, p = pPick(origin, F.pFovRadius, now)
        if e then
            if lock and lock.ent == e then lock.part = p else lock = { ent = e, part = p, since = now } end
        else
            lock = nil
        end
    end
    if not lock then return false end
    drive(dt, now, origin)
    if hudT and F.pAimHud and F.pAimOn then
        local e = lock.ent
        hudT.Text = string.format("%s  %s  %d/%d hp", e.player.DisplayName, Pl.fmtDist((e.root.Position - camera.CFrame.Position).Magnitude, F.pEspDistUnit), math.floor(e.hum.Health), math.floor(e.hum.MaxHealth))
        hudT.Position = Vector2.new(origin.X, origin.Y + F.pFovRadius + 14)
        hudT.Visible = true
    end
    return true
end
Pl.hasLock = function() return lock ~= nil end

local function pressAim()
    if F.pAimMode == "Toggle" then Pl.toggled = not Pl.toggled else Pl.held = true end
end
local function releaseAim()
    if F.pAimMode ~= "Toggle" then Pl.held = false end
end
Pl.press, Pl.release = pressAim, releaseAim
Janitor.add(UserInputService.InputBegan:Connect(function(input, processed)
    if processed or UserInputService:GetFocusedTextBox() then return end
    if bindMatches(F.keyPAim, input) then pressAim() end
    if bindMatches(F.keyPEsp, input) and Setters.pEspOn then Setters.pEspOn(not F.pEspOn) end
    if bindMatches(F.keyBring, input) and Setters.bringOn then Setters.bringOn(not F.bringOn) end
end))
Janitor.add(UserInputService.InputEnded:Connect(function(input)
    if bindMatches(F.keyPAim, input) then releaseAim() end
end))

------------------------------------------------------------------------------------------------
-- ESP
------------------------------------------------------------------------------------------------
-- every 0.2 s: colours of the palette entries and the distance ranking (only the nearest N players are drawn)
Pl.espFrame = function(now)
    if now - (Pl.espT or -1) < 0.2 then return end
    Pl.espT = now
    espCols.enemy, espCols.ally, espCols.visible = pal(F.pColEnemy), pal(F.pColAlly), pal(F.pColVisible)
    espCols.friend, espCols.target = pal(F.pColFriend), pal(F.pColTarget)
    local camPos = camera.CFrame.Position
    table.clear(plList)
    for _, ent in pairs(entities) do
        ent.prank = math.huge
        if ent.player and ent.hum.Parent and ent.root.Parent and ent.hum.Health > 0 then
            ent.pdist = (ent.root.Position - camPos).Magnitude
            plList[#plList + 1] = ent
        end
    end
    table.sort(plList, function(a, b) return a.pdist < b.pdist end)
    for i, ent in ipairs(plList) do ent.prank = i end
end

local function mk(d, class, props, isBody)
    local o = newDrawing(class, props)
    if o then
        d.all[#d.all + 1] = o
        if isBody ~= false then d.body[#d.body + 1] = o end
    end
    return o
end

-- groups of drawing objects are only created the first time a feature needs them
local function group(d, key, count, class, props)
    local g = d[key]
    if not g then
        g = {}
        for i = 1, count do g[i] = mk(d, class, props) end
        d[key] = g
    end
    return g
end

local function sq(o, x, y, w, h, color, a)
    if not o then return end
    o.Position = Vector2.new(x, y)
    o.Size = Vector2.new(w, h)
    if color then o.Color = color end
    if a then o.Transparency = a end
    o.Visible = true
end
local function ln(o, x1, y1, x2, y2, color, a, th)
    if not o then return end
    o.From = Vector2.new(x1, y1)
    o.To = Vector2.new(x2, y2)
    if color then o.Color = color end
    if a then o.Transparency = a end
    if th then o.Thickness = th end
    o.Visible = true
end
local function tx(o, text, x, y, color, size, a, left)
    if not o then return end
    o.Text = text
    o.Position = Vector2.new(x, y)
    o.Color = color
    o.Size = size
    o.Center = not left
    if a then o.Transparency = a end
    o.Visible = true
end
local function hideAll(list) for _, o in ipairs(list) do vis(o, false) end end
local BLACK = Color3.new(0, 0, 0)

-- screen rectangle of a player: x, y, w, h, centre x (nil when behind the camera or degenerate)
local function rectOf(ent, vp, rv)
    local head, root = ent.head, ent.root
    if F.pEspBoxMode == "Bounding box" then
        local okB, bcf, bsz = pcall(function() return ent.model:GetBoundingBox() end)
        if not (okB and bcf) then return nil end
        local minX, minY, maxX, maxY = math.huge, math.huge, -math.huge, -math.huge
        for ix = -1, 1, 2 do
            for iy = -1, 1, 2 do
                for iz = -1, 1, 2 do
                    local sv = camera:WorldToViewportPoint(bcf:PointToWorldSpace(Vector3.new(ix * bsz.X * 0.5, iy * bsz.Y * 0.5, iz * bsz.Z * 0.5)))
                    if sv.Z <= 0 then return nil end
                    if sv.X < minX then minX = sv.X end
                    if sv.X > maxX then maxX = sv.X end
                    if sv.Y < minY then minY = sv.Y end
                    if sv.Y > maxY then maxY = sv.Y end
                end
            end
        end
        return minX, minY, maxX - minX, maxY - minY, (minX + maxX) * 0.5
    end
    local topV = camera:WorldToViewportPoint(head.Position + Vector3.new(0, head.Size.Y * 0.5 + 0.15, 0))
    local botV = camera:WorldToViewportPoint(Vector3.new(root.Position.X, feetY(ent), root.Position.Z))
    local hh = botV.Y - topV.Y
    if rv.Z > 0 and topV.Z > 0 and botV.Z > 0 and hh > 2 then
        local w = hh * F.pEspBoxWidth
        return rv.X - w * 0.5, topV.Y, w, hh, rv.X
    end
    return nil
end

local function drawCube(d, ent, color, a)
    local lines = group(d, "cube", 12, "Line", { Thickness = 1.5 })
    local outl = F.pEspBoxOutline and group(d, "cubeO", 12, "Line", { Color = BLACK }) or nil
    local head = ent.head
    local topY = head.Position.Y + head.Size.Y * 0.5
    local botY = feetY(ent)
    local h = topY - botY
    if h < 0.5 or h > 60 then hideAll(lines); if outl then hideAll(outl) end return end
    local center = Vector3.new(ent.root.Position.X, (topY + botY) * 0.5, ent.root.Position.Z)
    local pts = Pl.cubeCorners(Pl.yawCF(center, ent.root.CFrame.LookVector), Pl.BOX3D.w, h, Pl.BOX3D.d)
    local sp = {}
    for i, p in ipairs(pts) do sp[i] = camera:WorldToViewportPoint(p) end
    local th = F.pEspBoxThick
    for i, e in ipairs(Pl.CUBE_EDGES) do
        local p, q = sp[e[1]], sp[e[2]]
        if p.Z > 0 and q.Z > 0 then
            if outl then ln(outl[i], p.X, p.Y, q.X, q.Y, BLACK, a, th + 2) end
            ln(lines[i], p.X, p.Y, q.X, q.Y, color, a, th)
        else
            vis(lines[i], false)
            if outl then vis(outl[i], false) end
        end
    end
end

local function drawDashed(d, x, y, w, h, color, a)
    local N = 7
    local g = group(d, "dash", 4 * N, "Line", { Thickness = 1.5 })
    local th, steps = F.pEspBoxThick, N * 2 - 1
    local sides = { x, y, x + w, y, x + w, y, x + w, y + h, x + w, y + h, x, y + h, x, y + h, x, y }
    local k = 0
    for s = 0, 3 do
        local x1, y1, x2, y2 = sides[s * 4 + 1], sides[s * 4 + 2], sides[s * 4 + 3], sides[s * 4 + 4]
        for i = 0, N - 1 do
            local t0, t1 = (i * 2) / steps, (i * 2 + 1) / steps
            k = k + 1
            ln(g[k], x1 + (x2 - x1) * t0, y1 + (y2 - y1) * t0, x1 + (x2 - x1) * t1, y1 + (y2 - y1) * t1, color, a, th)
        end
    end
end

local function drawCorners(d, x, y, w, h, color, a)
    local c = group(d, "corners", 8, "Line", { Thickness = 1.5 })
    local o = F.pEspBoxOutline and group(d, "cornersO", 8, "Line", { Color = BLACK }) or nil
    local cl = math.max(math.min(w, h) * 0.28, 3)
    local th = F.pEspBoxThick
    local segs = {
        { x, y, x + cl, y }, { x, y, x, y + cl }, { x + w, y, x + w - cl, y }, { x + w, y, x + w, y + cl },
        { x, y + h, x + cl, y + h }, { x, y + h, x, y + h - cl }, { x + w, y + h, x + w - cl, y + h }, { x + w, y + h, x + w, y + h - cl },
    }
    for i, s in ipairs(segs) do
        if o then ln(o[i], s[1], s[2], s[3], s[4], BLACK, a, th + 2) end
        ln(c[i], s[1], s[2], s[3], s[4], color, a, th)
    end
end

-- off-screen arrow in camera space (also covers players behind the camera)
local function drawArrow(d, ent, vp, color, a)
    d.arrow = d.arrow or mk(d, "Triangle", { Filled = true, Thickness = 1 }, false)
    local rel = camera.CFrame:PointToObjectSpace(ent.root.Position)
    local dir = Vector2.new(rel.X, -rel.Y)
    if dir.Magnitude < 1e-4 then dir = Vector2.new(0, 1) end
    dir = dir.Unit
    local perp = Vector2.new(-dir.Y, dir.X)
    local c = vp / 2 + dir * F.pEspArrowRadius
    local t = d.arrow
    if not t then return end
    t.PointA = c + dir * 12
    t.PointB = c - dir * 6 + perp * 8
    t.PointC = c - dir * 6 - perp * 8
    t.Color = color
    t.Transparency = a
    t.Visible = true
end

local function flagList(ent, friend, enemy, isTarget, frac)
    local out = {}
    if isTarget then out[#out + 1] = "TARGET" end
    if friend then out[#out + 1] = "FRIEND" end
    if not enemy then out[#out + 1] = "TEAM" end
    if ent.vis and F.pEspVisCheck then out[#out + 1] = "VISIBLE" end
    if frac < 0.25 then out[#out + 1] = "LOW HP" end
    return out
end

Pl.renderBody = function(ent, now, vp, mouse)
    local hum, root, head = ent.hum, ent.root, ent.head
    local want = F.pEspOn
    local enemy = isEnemy(ent)
    local ally = not enemy
    if want and F.pEspTeamCheck and not enemy then want = false end
    if want and (hum.Health <= 0 or not root.Parent or not head.Parent) then want = false end
    local dist = 0
    if want then
        dist = (root.Position - camera.CFrame.Position).Magnitude
        if dist > F.pEspMaxDist then want = false end
        if want and (ent.prank or math.huge) > F.pEspLimit then want = false end
    end
    if not want then
        if ent.shown then hideEntity(ent); ent.shown = false end
        return
    end
    ent.shown = true

    if (F.pEspVisCheck or F.pEspFlags) and now - ent.visT > 0.1 then
        ent.visT = now
        refreshRay(now)
        ent.vis = isVisible(head.Position, ent.model)
    end

    local isTarget = lock ~= nil and lock.ent == ent
    local friend = isFriend(ent.player)
    local frac = clamp(hum.Health / math.max(hum.MaxHealth, 1), 0, 1)
    local ca = colArgs
    ca.cols, ca.target, ca.friend, ca.visCheck, ca.visible, ca.mode = espCols, isTarget, friend, F.pEspVisCheck, ent.vis, F.pEspColorMode
    ca.enemy, ca.dist, ca.maxDist, ca.frac, ca.now, ca.phase = enemy, dist, F.pEspMaxDist, frac, now, (ent.player.UserId % 7) * 0.4
    local color = Pl.pickColor(ca)
    if ally and F.pTeamColorFrom == "Game team color" and color == espCols.ally then
        local tc = Pl.teamOf(ent.player).color
        if tc then color = tc end
    end

    -- chams (Highlight): works without the Drawing library
    if pick(ally, F.pTeamChams, F.pEspChams) then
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
            hl.FillTransparency = F.pEspChamsFill
            hl.OutlineTransparency = 0
            hl.DepthMode = F.pEspChamsWalls and Enum.HighlightDepthMode.AlwaysOnTop or Enum.HighlightDepthMode.Occluded
        end
    elseif ent.hl then
        ent.hl.Enabled = false
    end

    if not CAP.drawing then return end
    local d = ent.draw
    if not d then
        d = { all = {}, body = {} }
        ent.draw = d
    end
    local a = F.pEspFade and (1 - 0.65 * clamp(dist / math.max(F.pEspMaxDist, 1), 0, 1)) or 1
    if ally then a = a * F.pTeamOpacity end
    local rv = camera:WorldToViewportPoint(root.Position)
    local onScreen = rv.Z > 0 and rv.X >= 0 and rv.X <= vp.X and rv.Y >= 0 and rv.Y <= vp.Y
    if F.pEspArrows and not ally and not onScreen then drawArrow(d, ent, vp, color, a) else vis(d.arrow, false) end

    local x, y, w, h, cx = rectOf(ent, vp, rv)
    if not (x and h > 2 and w > 2 and h < vp.Y * 6) then
        hideAll(d.body)
        return
    end
    local size = F.pEspTextSize
    local style = pick(ally, F.pTeamBox, F.pEspBox)

    -- boxes
    local box2d = style == "2D Box"
    if box2d then
        if F.pEspBoxOutline then sq(group(d, "boxO", 1, "Square", { Filled = false, Color = BLACK })[1], x, y, w, h, BLACK, a) end
        local b = group(d, "box", 1, "Square", { Filled = false })[1]
        if b then b.Thickness = F.pEspBoxThick end
        sq(b, x, y, w, h, color, a)
    else
        if d.boxO then hideAll(d.boxO) end
        if d.box then hideAll(d.box) end
    end
    if style == "Corners" then drawCorners(d, x, y, w, h, color, a) else
        if d.corners then hideAll(d.corners) end
        if d.cornersO then hideAll(d.cornersO) end
    end
    if style == "3D Box" then drawCube(d, ent, color, a) else
        if d.cube then hideAll(d.cube) end
        if d.cubeO then hideAll(d.cubeO) end
    end
    if style == "Dashed" then drawDashed(d, x, y, w, h, color, a) elseif d.dash then hideAll(d.dash) end
    if not F.pEspBoxOutline then -- outlines that were drawn before the option was turned off
        if d.boxO then hideAll(d.boxO) end
        if d.cornersO then hideAll(d.cornersO) end
        if d.cubeO then hideAll(d.cubeO) end
    end
    if style ~= "Off" and F.pEspBoxFill then
        sq(group(d, "fill", 1, "Square", { Filled = true })[1], x, y, w, h, color, F.pEspFillOpacity * a)
    elseif d.fill then
        hideAll(d.fill)
    end

    -- health
    local hmode = pick(ally, F.pTeamHealth, F.pEspHealth)
    local showBar = hmode == "Bar" or hmode == "Bar + number"
    local showNum = hmode == "Bar + number" or hmode == "Number"
    local side = F.pEspHealthSide
    local lineY = y + h + 2
    local hpCol = healthColor(frac)
    if showBar then
        local bg, fill = group(d, "hpBg", 1, "Square", { Filled = true, Color = BLACK, Transparency = 0.6 })[1], group(d, "hpFill", 1, "Square", { Filled = true })[1]
        if side == "Bottom" then
            sq(bg, x - 1, y + h + 2, w + 2, 5, nil, nil)
            sq(fill, x, y + h + 3, w * frac, 3, hpCol, a)
            lineY = y + h + 9
        else
            local bx = (side == "Right") and (x + w + 2) or (x - 7)
            sq(bg, bx, y - 1, 5, h + 2, nil, nil)
            sq(fill, bx + 1, y + h * (1 - frac), 3, h * frac, hpCol, a)
        end
    else
        if d.hpBg then hideAll(d.hpBg) end
        if d.hpFill then hideAll(d.hpFill) end
    end
    if showNum then
        local t = group(d, "hpText", 1, "Text", { Outline = true })[1]
        if side == "Bottom" then
            tx(t, tostring(math.floor(hum.Health)), cx, y + h + 8, Color3.new(1, 1, 1), size, a)
            lineY = lineY + size
        elseif side == "Right" then
            tx(t, tostring(math.floor(hum.Health)), x + w + 14, y + h * (1 - frac) - size * 0.5, Color3.new(1, 1, 1), size, a)
        else
            tx(t, tostring(math.floor(hum.Health)), x - 16, y + h * (1 - frac) - size * 0.5, Color3.new(1, 1, 1), size, a)
        end
    elseif d.hpText then
        hideAll(d.hpText)
    end

    -- labels
    local nmode = pick(ally, F.pTeamName, F.pEspName)
    if nmode ~= "Off" then
        local p = ent.player
        local nm = (nmode == "Username") and p.Name or ((nmode == "Display") and p.DisplayName or Social.line(p.Name, p.DisplayName))
        tx(group(d, "name", 1, "Text", { Outline = true })[1], nm, cx, y - size - 3, Color3.new(1, 1, 1), size, a)
    elseif d.name then
        hideAll(d.name)
    end
    if ally and F.pTeamBadge then
        tx(group(d, "badge", 1, "Text", { Outline = true })[1], "[ ALLY ]", cx, (nmode ~= "Off") and (y - size * 2 - 5) or (y - size - 3), color, size - 2, a)
    elseif d.badge then
        hideAll(d.badge)
    end
    if pick(ally, F.pTeamDist, F.pEspDist) then
        tx(group(d, "dist", 1, "Text", { Outline = true })[1], Pl.fmtDist(dist, F.pEspDistUnit), cx, lineY, color, size, a)
        lineY = lineY + size + 1
    elseif d.dist then
        hideAll(d.dist)
    end
    local tool = (not ally) and F.pEspTool and ent.model:FindFirstChildOfClass("Tool")
    if tool then
        tx(group(d, "tool", 1, "Text", { Outline = true })[1], tool.Name, cx, lineY, Color3.fromRGB(200, 200, 215), size, a)
    elseif d.tool then
        hideAll(d.tool)
    end
    if F.pEspFlags then
        local flags = group(d, "flags", 4, "Text", { Outline = true })
        local list = flagList(ent, friend, enemy, isTarget, frac)
        for i = 1, 4 do
            if list[i] then tx(flags[i], list[i], x + w + ((side == "Right" and showBar) and 12 or 4), y + (i - 1) * (size + 1), color, size - 2, a, true) else vis(flags[i], false) end
        end
    elseif d.flags then
        hideAll(d.flags)
    end

    -- tracer
    if pick(ally, F.pTeamTracer, F.pEspTracer) then
        local aim = pOrigin()
        local ox, oy = Pl.tracerFrom(F.pEspTracerFrom, vp, mouse, aim)
        local ex, ey = cx, y + h
        if F.pEspTracerTo == "Center" then ey = y + h * 0.5 elseif F.pEspTracerTo == "Head" then ey = y end
        ln(group(d, "tracer", 1, "Line", { Thickness = 1 })[1], ox, oy, ex, ey, color, a, F.pEspTracerThick)
    elseif d.tracer then
        hideAll(d.tracer)
    end

    -- head dot
    if pick(ally, F.pTeamHeadDot, F.pEspHeadDot) then
        local hv = camera:WorldToViewportPoint(head.Position)
        local dot = group(d, "dot", 1, "Circle", { Filled = false, Thickness = 1, NumSides = 16 })[1]
        if hv.Z > 0 and dot then
            dot.Position = Vector2.new(hv.X, hv.Y)
            dot.Radius = clamp(h * 0.07, 2, 14)
            dot.Color = color
            dot.Transparency = a
            dot.Visible = true
        else
            vis(dot, false)
        end
    elseif d.dot then
        hideAll(d.dot)
    end

    -- look direction (where the head faces)
    if F.pEspLook and not ally then
        local hv = camera:WorldToViewportPoint(head.Position)
        local ev = camera:WorldToViewportPoint(head.Position + head.CFrame.LookVector * F.pEspLookLen)
        local l = group(d, "look", 1, "Line", { Thickness = 1 })[1]
        if hv.Z > 0 and ev.Z > 0 then ln(l, hv.X, hv.Y, ev.X, ev.Y, color, a, 1.5) else vis(l, false) end
    elseif d.look then
        hideAll(d.look)
    end

    -- skeleton
    if pick(ally, F.pTeamSkeleton, F.pEspSkeleton) then
        local skel = group(d, "skel", 14, "Line", { Thickness = 1 })
        local list = ent.r15 and R15_PAIRS or R6_PAIRS
        for i, pr in ipairs(list) do
            local line = skel[i]
            local pa, pb = partOf(ent, pr[1]), partOf(ent, pr[2])
            if line and pa and pb then
                local av = camera:WorldToViewportPoint(pa.Position)
                local bv = camera:WorldToViewportPoint(pb.Position)
                if av.Z > 0 and bv.Z > 0 then ln(line, av.X, av.Y, bv.X, bv.Y, color, a, F.pEspSkelThick) else vis(line, false) end
            else
                vis(line, false)
            end
        end
        for i = #list + 1, #skel do vis(skel[i], false) end
    elseif d.skel then
        hideAll(d.skel)
    end
end

-- an error in one player's drawing is shown once on screen and hides that player, instead of stopping the whole ESP loop
Pl.render = function(ent, now, vp, mouse)
    local ok, err = pcall(Pl.renderBody, ent, now, vp, mouse)
    if ok then return end
    local msg = tostring(err)
    if msg ~= Pl.lastErr then
        Pl.lastErr = msg
        warn("[Jiion npc zen] player esp: " .. msg)
        notify("Player ESP", "Error: " .. msg, 8)
    end
    pcall(hideEntity, ent)
    ent.shown = false
end

function Pl.teamReport()
    local now = os.clock() + 2 -- forces a fresh read
    local me = Pl.teamOf(lp, now)
    local msg = "You: " .. (me.key and me.src or "no team found")
    local best, bd
    local camPos = camera and camera.CFrame.Position
    for _, ent in pairs(entities) do
        if ent.player and ent.root and ent.root.Parent and camPos then
            local d = (ent.root.Position - camPos).Magnitude
            if not bd or d < bd then best, bd = ent, d end
        end
    end
    if best then
        local t = Pl.teamOf(best.player, now)
        msg = msg .. "  |  Nearest, " .. best.player.DisplayName .. ": " .. (t.key and t.src or "no team found") .. " = " .. (Pl.isAlly(best.player, now) and "ALLY" or "ENEMY")
    end
    notify("Teams", msg, 8)
end

------------------------------------------------------------------------------------------------
-- Bring NPCs to me (client side: the game decides whether other players see it or moves them back)
------------------------------------------------------------------------------------------------
local Br = { orig = setmetatable({}, { __mode = "k" }), n = 0 }
local function bringTargets(myPos)
    local list = {}
    for _, ent in pairs(entities) do
        if not ent.player and ent.hum.Parent and ent.root.Parent and ent.hum.Health > 0 and entityKindAllowed(ent)
            and not (ent.typeKey and not typeEnabled(F.typeAim, F.typeAimDefault, ent.typeKey)) then
            local d = (ent.root.Position - myPos).Magnitude
            if d <= F.bringRange then
                ent.bdist = d
                list[#list + 1] = ent
            end
        end
    end
    table.sort(list, function(a, b) return a.bdist < b.bdist end)
    for i = #list, F.bringMax + 1, -1 do list[i] = nil end
    return list
end

function Pl.bringNow()
    local char = lp.Character
    local myRoot = char and char:FindFirstChild("HumanoidRootPart")
    if not (myRoot and camera) then return 0 end
    local pos = myRoot.Position
    local base = Pl.yawCF(pos, camera.CFrame.LookVector) -- upright, at my position, facing where the camera looks
    local list = bringTargets(pos)
    local slots = Pl.bringSlots(#list, F.bringMode, F.bringDist, 4)
    local moved = 0
    for i, ent in ipairs(list) do
        local s = slots[i]
        local target = base:PointToWorldSpace(Vector3.new(s.x, F.bringHover, -s.z)) -- forward is -Z in a CFrame
        if Pl.finiteV3(target) then
            if not Br.orig[ent] then Br.orig[ent] = ent.root.CFrame end
            local flat = Vector3.new(pos.X, target.Y, pos.Z)
            if F.bringFace and (flat - target).Magnitude > 0.1 then
                ent.root.CFrame = CFrame.lookAt(target, flat)
            else
                ent.root.CFrame = CFrame.new(target)
            end
            if F.bringFreeze then
                ent.root.AssemblyLinearVelocity = Vector3.zero
                ent.root.AssemblyAngularVelocity = Vector3.zero
            end
            moved = moved + 1
        end
    end
    Br.n = moved
    return moved
end

function Pl.sendBack()
    local n = 0
    for ent, cf in pairs(Br.orig) do
        if ent.root and ent.root.Parent then
            ent.root.CFrame = cf
            ent.root.AssemblyLinearVelocity = Vector3.zero
            n = n + 1
        end
        Br.orig[ent] = nil
    end
    Br.n = 0
    return n
end

Janitor.add(RunService.Heartbeat:Connect(guard("bring", function()
    if F.bringOn then Pl.bringNow() end
end)))

npc:Section("Bring NPCs to me")
npc:Toggle({ name = "Keep bringing NPCs to me", flag = "bringOn" })
npc:Keybind({ name = "Toggle key", flag = "keyBring" })
npc:Button({ name = "Bring NPCs now (once)", callback = function()
    local n = Pl.bringNow()
    notify("Bring NPCs", n > 0 and ("Moved " .. n .. " NPC(s) to you.") or "No NPCs in range (check Grab range and the NPC type switches).", 3)
end })
npc:Button({ name = "Send them back", callback = function()
    local n = Pl.sendBack()
    notify("Bring NPCs", n > 0 and ("Sent " .. n .. " NPC(s) back.") or "Nobody to send back.", 3)
end })
npc:Dropdown({ name = "Layout", flag = "bringMode", options = { "Front line", "Ring", "Cluster" } })
npc:Slider({ name = "Distance from you", flag = "bringDist", min = 3, max = 60, step = 1, suffix = " studs" })
npc:Slider({ name = "Height offset", flag = "bringHover", min = -5, max = 10, step = 0.5, suffix = " studs" })
npc:Slider({ name = "Max NPCs", flag = "bringMax", min = 1, max = 60, step = 1 })
npc:Slider({ name = "Grab range", flag = "bringRange", min = 20, max = 5000, step = 10, suffix = " studs" })
npc:Toggle({ name = "Face me", flag = "bringFace" })
npc:Toggle({ name = "Stop their movement", flag = "bringFreeze" })
npc:Label("Uses the NPC filters and the AIM switches of the NPC types above. Local only: other players may not see it, and the game may move them back.")

------------------------------------------------------------------------------------------------
-- Tabs
------------------------------------------------------------------------------------------------
local PL_ORIGIN = { "Screen Center", "Cursor", "Custom" }
local BOX_STYLES = { "Off", "2D Box", "Corners", "3D Box", "Dashed" }

local pa = addTab("Player Aim")
pa:Section("General")
pa:Toggle({ name = "Enabled", flag = "pAimOn" })
pa:Dropdown({ name = "Activation", flag = "pAimMode", options = { "Hold", "Toggle", "Always" } })
pa:Keybind({ name = "Aim key (also works with a mouse button)", flag = "keyPAim" })
pa:Toggle({ name = "Only with a Tool equipped", flag = "pAimNeedTool" })
pa:Toggle({ name = "Show PAIM button (touch)", flag = "pAimBtnShow" })
pa:Dropdown({ name = "Hitbox", flag = "pAimHitbox", options = { "Head", "Torso", "Center", "Closest Part", "Head > Torso" } })
pa:Dropdown({ name = "Priority", flag = "pAimPriority", options = { "Closest to Origin", "Closest Distance", "Lowest Health", "Highest Health" } })
pa:Section("Targeting")
pa:Toggle({ name = "Wall check (sees through glass)", flag = "pAimWall" })
pa:Toggle({ name = "Team check (skip teammates, see Player ESP > Teams)", flag = "pAimTeam" })
pa:Toggle({ name = "Ignore friends", flag = "pAimFriends" })
pa:Toggle({ name = "Ignore ForceField targets", flag = "pAimFF" })
pa:Toggle({ name = "Sticky target (stay until it is lost)", flag = "pAimSticky" })
pa:Slider({ name = "Lock leash (x FOV radius)", flag = "pAimLeash", min = 1, max = 10, step = 0.1, suffix = "x" })
pa:Slider({ name = "Max distance", flag = "pAimMaxDist", min = 50, max = 5000, step = 50, suffix = " studs" })
pa:Section("Smoothing")
pa:Slider({ name = "Strength (100 = instant)", flag = "pAimStrength", min = 1, max = 100, step = 1, suffix = "%" })
pa:Dropdown({ name = "Curve", flag = "pAimCurve", options = { "Linear", "Ease out", "Human" } })
pa:Slider({ name = "Max turn speed (0 = off)", flag = "pAimMaxTurn", min = 0, max = 1440, step = 30, suffix = " deg/s" })
pa:Slider({ name = "Deadzone", flag = "pAimDeadzone", min = 0, max = 5, step = 0.1, suffix = " deg" })
pa:Slider({ name = "Humanize wobble", flag = "pAimHumanize", min = 0, max = 3, step = 0.1, suffix = " deg" })
pa:Slider({ name = "Reaction delay", flag = "pAimReaction", min = 0, max = 500, step = 10, suffix = " ms" })
pa:Section("Prediction")
pa:Toggle({ name = "Velocity prediction", flag = "pAimPredict" })
pa:Dropdown({ name = "Prediction mode", flag = "pAimPredictMode", options = { "Fixed time", "Projectile speed" } })
pa:Slider({ name = "Fixed lead time (uncalibrated)", flag = "pAimPredictTime", min = 0, max = 0.5, step = 0.01, suffix = " s" })
pa:Slider({ name = "Projectile speed (uncalibrated)", flag = "pAimBulletSpeed", min = 50, max = 2000, step = 10, suffix = " studs/s" })
pa:Toggle({ name = "Drop compensation (Projectile mode)", flag = "pAimDropComp" })
pa:Section("Auto-fire")
pa:Toggle({ name = "Auto-fire equipped Tool", flag = "pTrigOn" })
pa:Toggle({ name = "Only while aiming", flag = "pTrigOnlyAiming" })
pa:Slider({ name = "Trigger radius", flag = "pTrigRadius", min = 5, max = 150, step = 1, suffix = " px" })
pa:Slider({ name = "Fire delay", flag = "pTrigDelay", min = 0.03, max = 1, step = 0.01, suffix = " s" })
pa:Section("FOV circle")
pa:Toggle({ name = "Show FOV circle", flag = "pFovShow" })
pa:Dropdown({ name = "FOV origin", flag = "pFovOrigin", options = PL_ORIGIN })
pa:Slider({ name = "Custom origin X offset", flag = "pFovOffX", min = -400, max = 400, step = 5, suffix = " px" })
pa:Slider({ name = "Custom origin Y offset", flag = "pFovOffY", min = -400, max = 400, step = 5, suffix = " px" })
pa:Slider({ name = "FOV radius", flag = "pFovRadius", min = 10, max = 800, step = 5, suffix = " px" })
pa:Slider({ name = "Circle smoothness (sides)", flag = "pFovSides", min = 12, max = 100, step = 4 })
pa:Slider({ name = "Line thickness", flag = "pFovThick", min = 1, max = 4, step = 0.5 })
pa:Toggle({ name = "Filled circle", flag = "pFovFilled" })
pa:Dropdown({ name = "Circle color", flag = "pFovColor", options = PALETTE_ORDER, swatch = true })
pa:Dropdown({ name = "Color while locked", flag = "pFovLockColor", options = PALETTE_ORDER, swatch = true })
pa:Toggle({ name = "Rainbow circle", flag = "pFovRainbow" })
pa:Toggle({ name = "Snapline to target", flag = "pAimSnapline" })
pa:Toggle({ name = "Target info under the circle", flag = "pAimHud" })

local pe = addTab("Player ESP")
pe:Section("Detection")
pe:Toggle({ name = "Enabled", flag = "pEspOn" })
pe:Keybind({ name = "Toggle key", flag = "keyPEsp" })
pe:Slider({ name = "Max distance", flag = "pEspMaxDist", min = 100, max = 10000, step = 100, suffix = " studs" })
pe:Slider({ name = "Draw only the nearest", flag = "pEspLimit", min = 1, max = 100, step = 1, suffix = " players" })
pe:Slider({ name = "Text size", flag = "pEspTextSize", min = 9, max = 22, step = 1 })
pe:Dropdown({ name = "Color mode", flag = "pEspColorMode", options = { "Team / enemy", "Health", "Distance", "Rainbow" } })
pe:Toggle({ name = "Visibility check (recolor)", flag = "pEspVisCheck" })
pe:Toggle({ name = "Fade with distance", flag = "pEspFade" })
pe:Section("Boxes")
pe:Dropdown({ name = "Box style", flag = "pEspBox", options = BOX_STYLES })
pe:Dropdown({ name = "Box fit", flag = "pEspBoxMode", options = { "Rig", "Bounding box" } })
pe:Slider({ name = "Rig box width ratio (uncalibrated)", flag = "pEspBoxWidth", min = 0.3, max = 1, step = 0.05 })
pe:Toggle({ name = "Black outline", flag = "pEspBoxOutline" })
pe:Slider({ name = "Line thickness", flag = "pEspBoxThick", min = 1, max = 4, step = 0.5 })
pe:Toggle({ name = "Filled box", flag = "pEspBoxFill" })
pe:Slider({ name = "Fill opacity", flag = "pEspFillOpacity", min = 0.05, max = 0.6, step = 0.05 })
pe:Section("Information")
pe:Dropdown({ name = "Name", flag = "pEspName", options = { "Off", "Display", "Username", "Display + user" } })
pe:Toggle({ name = "Distance", flag = "pEspDist" })
pe:Dropdown({ name = "Distance unit", flag = "pEspDistUnit", options = { "Studs", "Meters" } })
pe:Dropdown({ name = "Health", flag = "pEspHealth", options = { "Off", "Bar", "Bar + number", "Number" } })
pe:Dropdown({ name = "Health bar side", flag = "pEspHealthSide", options = { "Left", "Right", "Bottom" } })
pe:Toggle({ name = "Held tool", flag = "pEspTool" })
pe:Toggle({ name = "Tags (TARGET, FRIEND, TEAM, VISIBLE, LOW HP)", flag = "pEspFlags" })
pe:Section("Lines")
pe:Toggle({ name = "Tracers", flag = "pEspTracer" })
pe:Dropdown({ name = "Tracer starts at", flag = "pEspTracerFrom", options = { "Bottom", "Center", "Top", "Cursor", "Aim origin" } })
pe:Dropdown({ name = "Tracer ends at", flag = "pEspTracerTo", options = { "Feet", "Center", "Head" } })
pe:Slider({ name = "Tracer thickness", flag = "pEspTracerThick", min = 1, max = 4, step = 0.5 })
pe:Toggle({ name = "Look direction line", flag = "pEspLook" })
pe:Slider({ name = "Look line length", flag = "pEspLookLen", min = 4, max = 40, step = 1, suffix = " studs" })
pe:Section("Body")
pe:Toggle({ name = "Skeleton (R6 / R15 rigs)", flag = "pEspSkeleton" })
pe:Slider({ name = "Skeleton thickness", flag = "pEspSkelThick", min = 1, max = 4, step = 0.5 })
pe:Toggle({ name = "Head dot", flag = "pEspHeadDot" })
pe:Section("Off-screen")
pe:Toggle({ name = "Arrows to players off screen", flag = "pEspArrows" })
pe:Slider({ name = "Arrow radius", flag = "pEspArrowRadius", min = 60, max = 500, step = 10, suffix = " px" })
pe:Section("Chams")
pe:Toggle({ name = "Chams (Highlight)", flag = "pEspChams" })
pe:Toggle({ name = "Through walls", flag = "pEspChamsWalls" })
pe:Slider({ name = "Fill transparency", flag = "pEspChamsFill", min = 0, max = 1, step = 0.05 })
pe:Section("Teams")
pe:Dropdown({ name = "Team detection", flag = "pTeamDetect", options = { "Auto", "Roblox teams only", "Attributes / values only" } })
pe:Toggle({ name = "Swap teams (if enemies show as allies)", flag = "pTeamInvert" })
pe:Toggle({ name = "Hide teammates completely", flag = "pEspTeamCheck" })
pe:Button({ name = "Which team am I? (shows what was detected)", callback = function() Pl.teamReport() end })
pe:Section("Teammate look")
pe:Dropdown({ name = "Box style", flag = "pTeamBox", options = BOX_STYLES })
pe:Dropdown({ name = "Color from", flag = "pTeamColorFrom", options = { "Game team color", "Palette" } })
pe:Slider({ name = "Opacity", flag = "pTeamOpacity", min = 0.2, max = 1, step = 0.05 })
pe:Toggle({ name = "[ ALLY ] badge", flag = "pTeamBadge" })
pe:Dropdown({ name = "Name", flag = "pTeamName", options = { "Off", "Display", "Username", "Display + user" } })
pe:Toggle({ name = "Distance", flag = "pTeamDist" })
pe:Dropdown({ name = "Health", flag = "pTeamHealth", options = { "Off", "Bar", "Bar + number", "Number" } })
pe:Toggle({ name = "Tracers", flag = "pTeamTracer" })
pe:Toggle({ name = "Skeleton", flag = "pTeamSkeleton" })
pe:Toggle({ name = "Head dot", flag = "pTeamHeadDot" })
pe:Toggle({ name = "Chams", flag = "pTeamChams" })
pe:Section("Colors")
pe:Dropdown({ name = "Enemy", flag = "pColEnemy", options = PALETTE_ORDER, swatch = true })
pe:Dropdown({ name = "Teammate", flag = "pColAlly", options = PALETTE_ORDER, swatch = true })
pe:Dropdown({ name = "Visible", flag = "pColVisible", options = PALETTE_ORDER, swatch = true })
pe:Dropdown({ name = "Friend", flag = "pColFriend", options = PALETTE_ORDER, swatch = true })
pe:Dropdown({ name = "Aimed target", flag = "pColTarget", options = PALETTE_ORDER, swatch = true })
end

Pl.install()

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
-- Configs: named settings profiles, each tagged with the game it was saved in (or "Any game").
-- Files: JiionNpcZen/configs/index.json (list + per-game auto-load) and one <id>.json per config.
-- Without file functions the configs live in memory for this session only.
------------------------------------------------------------------------------------------------
function Cfg.install()
local PLACE = game.PlaceId
local idx = { entries = {}, auto = {} }
local mem, Io = {}, {}
local armed -- { key, t } for the two-press confirms
local V = { kind = "cfg", rows = {} }
Cfg.idx, Cfg.io, Cfg.placeId = idx, Io, PLACE
Cfg.dir = CONFIG_DIR .. "/configs"
Cfg.indexPath = Cfg.dir .. "/index.json"
Cfg.gameName = (type(game.Name) == "string" and Cfg.cleanName(game.Name, Cfg.gameMax)) or ("Place " .. tostring(PLACE))

------------------------------------------------------------------------------------------------
-- File access (falls back to memory when the executor has no file functions)
------------------------------------------------------------------------------------------------
function Io.ensureDir()
    if not CAP.files then return end
    pcall(function()
        if type(makefolder) == "function" and type(isfolder) == "function" then
            if not isfolder(CONFIG_DIR) then makefolder(CONFIG_DIR) end
            if not isfolder(Cfg.dir) then makefolder(Cfg.dir) end
        end
    end)
end

function Io.write(path, text)
    if not CAP.files then mem[path] = text return true end
    Io.ensureDir()
    return (pcall(writefile, path, text))
end

-- text, or nil when the file does not exist, or nil and "unreadable" when it exists but cannot be read
function Io.read(path)
    if not CAP.files then return mem[path] end
    local okE, exists = pcall(isfile, path)
    if not (okE and exists) then return nil end
    local ok, raw = pcall(readfile, path)
    if ok and type(raw) == "string" then return raw end
    return nil, "unreadable"
end

function Io.del(path)
    if not CAP.files then mem[path] = nil return true end
    if CAP.delfile then return (pcall(delfile, path)) end
    return (pcall(writefile, path, "")) -- no delfile: leave an empty file that no reader accepts
end

local function decode(raw)
    local ok, d = pcall(function() return HttpService:JSONDecode(raw) end)
    if ok and type(d) == "table" then return d end
    return nil
end

local function encode(t)
    local ok, s = pcall(function() return HttpService:JSONEncode(t) end)
    if ok and type(s) == "string" then return s end
    return nil
end

local function fileOf(e) return Cfg.dir .. "/" .. e.id .. ".json" end

local function byId(id)
    for i, e in ipairs(idx.entries) do
        if e.id == id then return e, i end
    end
end

local function saveIndex()
    local s = encode(Cfg.encodeIndex(idx))
    return s ~= nil and Io.write(Cfg.indexPath, s)
end

-- only keys this version knows, with the right type, and never the session flags
function Cfg.filter(data)
    local out = {}
    for k, v in pairs(data) do
        if type(k) == "string" and not NOSAVE[k] and F[k] ~= nil and type(F[k]) == type(v) then out[k] = v end
    end
    if type(data.tgtPlayers) == "boolean" then out.tgtPlayers = data.tgtPlayers end -- old switch, translated by applyData on load
    return out
end

-- file text -> settings table: the current wrapper, or a bare settings table from an older export
function Cfg.settingsOf(d)
    if type(d) ~= "table" then return nil end
    if type(d.settings) == "table" then return Cfg.filter(d.settings) end
    if d.v == nil then return Cfg.filter(d) end
    return nil
end

local function writeConfig(e, settings)
    local s = encode({ v = 1, name = e.name, game = e.game, placeId = e.placeId, saved = os.time(), settings = settings })
    return s ~= nil and Io.write(fileOf(e), s)
end

local function usedIds()
    local u = {}
    for _, e in ipairs(idx.entries) do u[e.id] = true end
    return u
end

-- the second press within 3 seconds confirms; the first press only arms
local function confirm(key)
    local now = os.clock()
    if armed and armed.key == key and now - armed.t < 3 then armed = nil return true end
    armed = { key = key, t = now }
    return false
end
local function isArmed(key) return armed ~= nil and armed.key == key and os.clock() - armed.t < 3 end

------------------------------------------------------------------------------------------------
-- Old slot files (Default, Slot 1-4) become "Any game" configs the first time the new index is created
------------------------------------------------------------------------------------------------
local function migrate()
    if not CAP.files then return end
    local old = {
        { "Default", CONFIG_DIR .. "/config.json" }, { "Slot 1", CONFIG_DIR .. "/slot_1.json" }, { "Slot 2", CONFIG_DIR .. "/slot_2.json" },
        { "Slot 3", CONFIG_DIR .. "/slot_3.json" }, { "Slot 4", CONFIG_DIR .. "/slot_4.json" },
    }
    local byName = {}
    for _, o in ipairs(old) do
        local raw = Io.read(o[2])
        local settings = raw and Cfg.settingsOf(decode(raw))
        if settings and #idx.entries < Cfg.max then
            local id = Cfg.newId(usedIds())
            if id then
                local now = os.time()
                local e = { id = id, name = o[1], placeId = 0, gameId = 0, game = "Any game", created = now, updated = now }
                if writeConfig(e, settings) then
                    idx.entries[#idx.entries + 1] = e
                    byName[o[1]] = e
                end
            end
        end
    end
    local slot = Io.read(CONFIG_DIR .. "/autoload.txt")
    if slot then
        slot = string.gsub(slot, "%s+$", "")
        if byName[slot] then idx.auto.any = byName[slot].id end
    end
    if #idx.entries > 0 then notify("Configs", "Moved " .. #idx.entries .. " old slot(s) into Any game configs.", 4) end
end

function Cfg.loadIndex()
    idx.entries, idx.auto = {}, {}
    local raw, why = Io.read(Cfg.indexPath)
    if raw == nil then
        if why == nil then
            migrate()
            if CAP.files then saveIndex() end -- marks the migration as done
        else
            notify("Configs", "The config list could not be read.", 4)
        end
        return
    end
    local r, reason = Cfg.decodeIndex(decode(raw))
    if not r then
        Io.write(Cfg.indexPath .. ".bad", raw)
        notify("Configs", "The config list is unreadable (" .. tostring(reason) .. "). Starting empty; a copy was kept as index.json.bad", 5)
        return
    end
    idx.entries, idx.auto = r.entries, r.auto
end

------------------------------------------------------------------------------------------------
-- Actions
------------------------------------------------------------------------------------------------
local function refresh() Social.refreshAll() end

-- scope "This game" tags the config with the current place; place 0 (unpublished) can only be "Any game"
local function scopeFields(scope)
    if scope == "This game" and PLACE ~= 0 and Cfg.int(PLACE, 1e15) then
        local gid = game.GameId
        return PLACE, Cfg.int(gid, 1e15) and gid or 0, Cfg.gameName
    end
    return 0, 0, "Any game"
end

function Cfg.saveNew(text, scope, forced)
    if #idx.entries >= Cfg.max then notify("Configs", "The list is full (" .. Cfg.max .. "). Delete one first.", 3) return false end
    local placeId, gameId, gname = scopeFields(scope or F.cfgScope)
    if forced then placeId, gameId, gname = forced.placeId, forced.gameId, forced.game end
    local id = Cfg.newId(usedIds())
    if not id then notify("Configs", "Could not make an id, try again.", 3) return false end
    local base = Cfg.cleanName(text, Cfg.nameMax) or ((placeId ~= 0 and Cfg.cleanName(gname, Cfg.nameMax)) or "Config")
    local now = os.time()
    local e = { id = id, name = Cfg.uniqueName(idx.entries, base), placeId = placeId, gameId = gameId, game = gname, created = now, updated = now }
    local settings = (forced and forced.settings) or snapshot()
    if not writeConfig(e, settings) then notify("Configs", "Could not write the config file.", 4) return false end
    idx.entries[#idx.entries + 1] = e
    if not saveIndex() then
        table.remove(idx.entries) -- the list must never point at a config that is not recorded
        Io.del(fileOf(e))
        notify("Configs", "Could not write the config list, nothing was saved.", 4)
        return false
    end
    notify("Configs", 'Saved "' .. e.name .. '"  (' .. gname .. ")" .. (CAP.files and "" or "  (session only)"), 3)
    refresh()
    return true
end

function Cfg.load(e, quiet)
    if not e then return false end
    local raw, why = Io.read(fileOf(e))
    local settings = raw and Cfg.settingsOf(decode(raw))
    if not settings then
        if not quiet or why then notify("Configs", '"' .. e.name .. '" could not be read.', 3) end
        return false
    end
    applyData(settings)
    if not quiet then notify("Configs", 'Loaded "' .. e.name .. '"', 2.5) end
    refresh()
    return true
end

function Cfg.overwrite(e)
    if not e then return false end
    if not confirm("ow" .. e.id) then
        notify("Configs", 'Press SAVE again to replace "' .. e.name .. '" with your current settings.', 3)
        refresh()
        return false
    end
    local prevUpdated = e.updated
    e.updated = os.time()
    if not (writeConfig(e, snapshot()) and saveIndex()) then
        e.updated = prevUpdated
        notify("Configs", "Could not write the config.", 4)
        return false
    end
    notify("Configs", 'Updated "' .. e.name .. '"', 2.5)
    refresh()
    return true
end

function Cfg.rename(e, text)
    local name = Cfg.cleanName(text, Cfg.nameMax)
    if not (e and name) or name == e.name then return false end
    local others = {}
    for _, o in ipairs(idx.entries) do
        if o ~= e then others[#others + 1] = o end
    end
    local old = e.name
    e.name = Cfg.uniqueName(others, name)
    if not saveIndex() then
        e.name = old
        notify("Configs", "Could not write the config list.", 4)
        return false
    end
    notify("Configs", 'Renamed to "' .. e.name .. '"', 2)
    refresh()
    return true
end

function Cfg.delete(e)
    local _, i = byId(e and e.id)
    if not i then return false end
    if not confirm("del" .. e.id) then
        notify("Configs", 'Press DEL again to delete "' .. e.name .. '".', 3)
        refresh()
        return false
    end
    table.remove(idx.entries, i)
    for k, v in pairs(idx.auto) do
        if v == e.id then idx.auto[k] = nil end
    end
    Io.del(fileOf(e))
    saveIndex()
    notify("Configs", 'Deleted "' .. e.name .. '"', 2)
    refresh()
    return true
end

function Cfg.isAuto(e) return idx.auto[Cfg.autoKey(e.placeId)] == e.id end

-- one auto-load config per game (and one for Any game); pressing AUTO again turns it off
function Cfg.toggleAuto(e)
    local key = Cfg.autoKey(e.placeId)
    local had = idx.auto[key]
    if had == e.id then idx.auto[key] = nil else idx.auto[key] = e.id end
    if not saveIndex() then
        idx.auto[key] = had
        notify("Configs", "Could not write the config list.", 4)
        return false
    end
    notify("Configs", Cfg.isAuto(e) and ('"' .. e.name .. '" loads by itself ' .. (e.placeId == 0 and "in games without their own default." or "in this game.")) or "Auto-load turned off.", 3)
    refresh()
    return true
end

function Cfg.copy(e)
    local raw = Io.read(fileOf(e))
    local d = raw and decode(raw)
    local settings = d and Cfg.settingsOf(d)
    if not settings then notify("Configs", "That config could not be read.", 3) return end
    local text = encode({ v = 1, name = e.name, game = e.game, placeId = e.placeId, gameId = e.gameId, settings = settings })
    if text then Social.copy(text, 'config "' .. e.name .. '"') end
end

function Cfg.importClipboard()
    if not CAP.getclip then notify("Configs", "getclipboard is not available in this executor.", 4) return end
    local ok, txt = pcall(getclipboard)
    local d = ok and type(txt) == "string" and decode(txt)
    local settings = d and Cfg.settingsOf(d)
    if not settings or next(settings) == nil then notify("Configs", "The clipboard does not hold a config.", 3) return end
    local forced
    if Cfg.int(d.placeId, 1e15) and d.placeId ~= 0 then
        forced = { placeId = d.placeId, gameId = Cfg.int(d.gameId, 1e15) and d.gameId or 0, game = Cfg.cleanName(d.game, Cfg.gameMax) or ("Place " .. d.placeId), settings = settings }
    else
        local placeId, gameId, gname = scopeFields(F.cfgScope)
        forced = { placeId = placeId, gameId = gameId, game = gname, settings = settings }
    end
    Cfg.saveNew(type(d.name) == "string" and d.name or "Imported", F.cfgScope, forced)
end

-- load this game's default (else the Any game one) once everything else is built
function Cfg.autoStart()
    local e = Cfg.pickAuto(idx, PLACE)
    if e and Cfg.load(e, true) then notify("Configs", 'Auto-loaded "' .. e.name .. '"', 3) end
end

Cfg.loadIndex()

-- the experience name from the catalogue (game.Name can be a placeholder while the place loads)
task.spawn(function()
    if PLACE == 0 then return end
    local ok, info = pcall(function() return game:GetService("MarketplaceService"):GetProductInfo(PLACE) end)
    local name = ok and type(info) == "table" and Cfg.cleanName(info.Name, Cfg.gameMax)
    if name then
        Cfg.gameName = name
        refresh()
    end
end)

------------------------------------------------------------------------------------------------
-- Tab
------------------------------------------------------------------------------------------------
local tab = addTab("Configs")
tab:Section("Current game")
local gameLbl = tab:Label("")
tab:Section("Save")
tab:Dropdown({ name = "Save new configs for", flag = "cfgScope", options = { "This game", "Any game" } })
do
    tab.order = tab.order + 1
    local nr = create("Frame", { Size = UDim2.new(1, 0, 0, ROW + 4), BackgroundColor3 = T.elev, BorderSizePixel = 0, LayoutOrder = tab.order, Parent = tab.scroll })
    corner(nr, 8)
    local box = create("TextBox", {
        Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -124, 1, 0), BackgroundTransparency = 1, Text = "",
        PlaceholderText = "Config name (optional)", PlaceholderColor3 = T.sub, TextColor3 = T.text,
        Font = Enum.Font.GothamMedium, TextSize = 13, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = nr,
    })
    local go = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(100, ROW - 6),
        BackgroundColor3 = accent, AutoButtonColor = false, Text = "SAVE NEW", Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = Color3.new(1, 1, 1), Parent = nr,
    })
    corner(go, 7)
    bindAccent(function(c) go.BackgroundColor3 = c end)
    local function run()
        if Cfg.saveNew(box.Text) then box.Text = "" end
    end
    go.MouseButton1Click:Connect(run)
    box.FocusLost:Connect(function(enter) if enter then run() end end)
end
tab:Button({ name = "Import clipboard as a new config", callback = function() Cfg.importClipboard() end })
tab:Button({ name = "Copy current settings to clipboard", callback = function() exportConfig() end })
tab:Label("Tap a config's name to rename it. SAVE and DEL ask twice. AUTO loads it by itself when you join that game.")
tab:Section("Saved configs")
local listLbl = tab:Label("")

do
    V.tab = tab
    V.holder = tab:Holder()
    local rowH = TOUCH and 82 or 76

    local function makeRow(e)
        local id = e.id
        local r = create("Frame", { Size = UDim2.new(1, 0, 0, rowH), BackgroundColor3 = T.elev, BorderSizePixel = 0, Parent = V.holder })
        corner(r, 8)
        local badge = create("TextLabel", {
            Position = UDim2.fromOffset(8, 8), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = T.elev2, BorderSizePixel = 0,
            Text = "", Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = accent, Parent = r,
        })
        corner(badge, 8)
        local nameBox = create("TextBox", {
            Position = UDim2.fromOffset(44, 6), Size = UDim2.new(1, -52, 0, 20), BackgroundTransparency = 1, Text = e.name,
            Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = T.text, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd, Parent = r,
        })
        corner(nameBox, 5)
        local underline = create("UIStroke", { Color = accent, Thickness = 1.5, Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Parent = nameBox })
        local subL = mkText(r, "", 11, T.sub)
        subL.Position = UDim2.fromOffset(44, 28); subL.Size = UDim2.new(1, -52, 0, 14); subL.TextTruncate = Enum.TextTruncate.AtEnd
        local strip = create("Frame", { Position = UDim2.new(0, 8, 1, -32), Size = UDim2.new(1, -16, 0, 26), BackgroundTransparency = 1, Parent = r })
        create("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 5), SortOrder = Enum.SortOrder.LayoutOrder, Parent = strip })
        local function pill(text, order, cb)
            local b = create("TextButton", {
                Size = UDim2.new(0.2, -4, 1, 0), LayoutOrder = order, BackgroundColor3 = T.elev2, AutoButtonColor = false, Text = text,
                Font = Enum.Font.GothamBold, TextSize = 11, TextColor3 = T.sub, Parent = strip,
            })
            corner(b, 6)
            b.MouseButton1Click:Connect(function()
                local cur = byId(id)
                if cur then pcall(cb, cur) end
            end)
            return b
        end
        local ld = pill("LOAD", 1, function(c) Cfg.load(c) end)
        local sv = pill("SAVE", 2, Cfg.overwrite)
        local au = pill("AUTO", 3, Cfg.toggleAuto)
        local cp = pill("COPY", 4, Cfg.copy)
        local dl = pill("DEL", 5, Cfg.delete)
        nameBox.Focused:Connect(function() underline.Transparency = 0 end)
        nameBox.FocusLost:Connect(function()
            underline.Transparency = 1
            local cur = byId(id)
            if cur then
                Cfg.rename(cur, nameBox.Text)
                nameBox.Text = cur.name
            end
        end)
        return { frame = r, badge = badge, nameBox = nameBox, underline = underline, subL = subL, ld = ld, sv = sv, au = au, cp = cp, dl = dl, shown = {} }
    end

    function V.refresh()
        local alive = {}
        for _, e in ipairs(idx.entries) do alive[e.id] = true end
        for id, row in pairs(V.rows) do
            if not alive[id] then row.frame:Destroy(); V.rows[id] = nil end
        end
        for _, e in ipairs(idx.entries) do
            if not V.rows[e.id] then V.rows[e.id] = makeRow(e) end
        end
        local list = Cfg.sort(Cfg.visible(idx.entries, PLACE, F.cfgFilter, F.cfgQuery), F.cfgSort, PLACE)
        local inList = {}
        local now = os.time()
        for i, e in ipairs(list) do
            inList[e.id] = true
            local row = V.rows[e.id]
            local sh = row.shown
            if not row.frame.Visible then row.frame.Visible = true end
            if row.frame.LayoutOrder ~= i then row.frame.LayoutOrder = i end
            local badge = (e.placeId == 0) and "ANY" or ((e.placeId == PLACE) and "HERE" or "...")
            if sh.badge ~= badge then sh.badge = badge; row.badge.Text = (e.placeId == 0) and "*" or ((e.placeId == PLACE) and "G" or "~") end
            if not row.nameBox:IsFocused() and row.nameBox.Text ~= e.name then row.nameBox.Text = e.name end
            local gtxt = (e.placeId == 0) and "Any game" or e.game
            local sub = gtxt .. "  |  " .. Social.fmtStamp(e.updated > 0 and e.updated or e.created) .. "  |  " .. Social.fmtAgo(now, e.updated > 0 and e.updated or e.created)
            if sh.sub ~= sub then sh.sub = sub; row.subL.Text = sub end
            local auto, ow, dl = Cfg.isAuto(e), isArmed("ow" .. e.id), isArmed("del" .. e.id)
            local st, dt = ow and "SURE?" or "SAVE", dl and "SURE?" or "DEL"
            if row.sv.Text ~= st then row.sv.Text = st end
            if row.dl.Text ~= dt then row.dl.Text = dt end
            if sh.acc ~= accent or sh.auto ~= auto or sh.ow ~= ow or sh.dl ~= dl then
                sh.acc, sh.auto, sh.ow, sh.dl = accent, auto, ow, dl
                row.badge.TextColor3 = accent
                row.underline.Color = accent
                row.ld.BackgroundColor3, row.ld.TextColor3 = accent, Color3.new(1, 1, 1)
                row.au.BackgroundColor3 = auto and accent or T.elev2
                row.au.TextColor3 = auto and Color3.new(1, 1, 1) or T.sub
                row.sv.BackgroundColor3 = ow and accent or T.elev2
                row.sv.TextColor3 = ow and Color3.new(1, 1, 1) or T.sub
                row.dl.BackgroundColor3 = dl and Color3.fromRGB(200, 60, 60) or T.elev2
                row.dl.TextColor3 = dl and Color3.new(1, 1, 1) or T.sub
            end
        end
        for id, row in pairs(V.rows) do
            if not inList[id] and row.frame.Visible then row.frame.Visible = false end
        end
        local g
        if PLACE == 0 then
            g = "Not a published place (PlaceId 0). New configs are saved as Any game."
        else
            g = Cfg.gameName .. "  |  PlaceId " .. string.format("%d", PLACE)
        end
        if gameLbl.Text ~= g then gameLbl.Text = g end
        local s
        if #idx.entries == 0 then
            s = "Nothing saved yet. Set things up, then press SAVE NEW."
        else
            s = #list .. " shown of " .. #idx.entries .. " / " .. Cfg.max .. "  |  " .. (CAP.files and "kept in files" or "this session only, no file access")
        end
        if listLbl.Text ~= s then listLbl.Text = s end
    end
    V.safeRefresh = guard("configs", V.refresh)
    Social.views[#Social.views + 1] = V
end

tab:Section("List options")
tab:Dropdown({ name = "Show", flag = "cfgFilter", options = { "This game", "All games" }, callback = function() refresh() end })
tab:Dropdown({ name = "Sort by", flag = "cfgSort", options = { "Recent", "Name", "Game" }, callback = function() refresh() end })
tab:Input({ name = "Search name or game", flag = "cfgQuery", placeholder = "type to filter", callback = function() refresh() end })
tab:Label("This game shows configs saved here plus the Any game ones.")
end

Cfg.install()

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
set:Label("Named per-game configs live in the Configs tab.")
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
    tpGo = Vector2.new(0.72, 0.38), tpBack = Vector2.new(0.72, 0.49), pAim = Vector2.new(0.92, 0.72),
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
    visible = function() return F.aimBtnShow and F.aimEnabled and F.aimMode ~= "Always" end,
    label = function() return (aimBtnActive and lockEnt) and "LOCK" or "AIM" end,
    active = function() return aimBtnActive end,
    onDown = function() if F.aimMode == "Toggle" then aimToggled = not aimToggled else aimHeld = true end end,
    onUp = function() if F.aimMode ~= "Toggle" then aimHeld = false end end })
aimBtn = aimFb.btn

makeFloatButton({ id = "pAim", text = "PAIM", size = F.aimBtnSize,
    visible = function() return F.pAimBtnShow and F.pAimOn and F.pAimMode ~= "Always" end,
    label = function() return (Pl.btnActive and Pl.hasLock()) and "LOCK" or "PAIM" end,
    active = function() return Pl.btnActive end,
    onDown = function() Pl.press() end, onUp = function() Pl.release() end })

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

-- per-game auto-load: this game's default config, else the Any game one
Cfg.autoStart()

selectTab(tabs[1])
setVisible(true)
notify("Jiion npc zen", TOUCH and "Loaded. Tap J* to open or close the panel." or ("Loaded. " .. F.uiKey.name .. " toggles the panel."), 4)
if not CAP.drawing then
    notify("Drawing library missing", "ESP boxes, text and the FOV circle are disabled on this executor. Chams still work.", 6)
end
