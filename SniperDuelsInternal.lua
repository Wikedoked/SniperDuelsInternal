--[[
    SNIPER DUELS — script interne complet (menu + toutes les fonctions)
    A charger via un executeur Lua (Synapse X, Script-Ware, Krnl, etc.) avec :
        loadstring(game:HttpGet("https://raw.githubusercontent.com/<user>/<repo>/main/SniperDuelsInternal.lua"))()

    Hypothese d'architecture (a signaler une fois) : ecrit contre l'API "UNC" commune aux
    executeurs modernes (Drawing, writefile/readfile/isfile/delfile/listfiles/makefolder,
    gethui). Si ton executeur ne fournit pas l'une de ces fonctions, la fonctionnalite qui
    en depend se desactive proprement (voir chaque pcall/condition ci-dessous) plutot que
    de planter le reste du script.

    Avantage d'etre interne plutot qu'externe : plus d'offsets a deviner, plus de lecture
    memoire. Mouse.Hit est en lecture seule en Lua moderne (calcule depuis la camera), donc
    le "silent aim" ici pose reellement la camera sur la cible au moment du tir (equivalent
    du mode "Snap" qui marchait deja cote externe) ; les Chams sont de vrais Highlight du
    moteur (forme exacte du perso) ; le troisieme personne et le FOV sont des proprietes
    normales, plus un offset incertain.
]]

local Players           = game:GetService("Players")
local RunService         = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local HttpService        = game:GetService("HttpService")
local Workspace           = game:GetService("Workspace")
local TweenService       = game:GetService("TweenService")

local LocalPlayer = Players.LocalPlayer
local function Camera() return Workspace.CurrentCamera end

--============================================================= utilitaires executeur
local function safeCall(fn, ...)
    local ok, res = pcall(fn, ...)
    if ok then return res end
    return nil
end

local HAS_DRAWING   = typeof(Drawing) == "table" or typeof(Drawing) == "userdata"
local HAS_FILES     = typeof(writefile) == "function" and typeof(readfile) == "function"
                       and typeof(isfile) == "function" and typeof(makefolder) == "function"
local HAS_LISTFILES = typeof(listfiles) == "function"
local HAS_DELFILE   = typeof(delfile) == "function"
local GUI_PARENT     = (typeof(gethui) == "function" and safeCall(gethui)) or game:GetService("CoreGui")

--============================================================= configuration
local Config = {
    -- Player
    walkEnabled = false, walkSpeed = 16,
    jumpEnabled = false, jumpPower = 50,
    camFovEnabled = false, camFov = 70,
    thirdPersonEnabled = false, thirdPersonMaxZoom = 16,
    -- Combat / Aimbot
    aimEnabled = false, aimFov = 300, aimBone = "Head", aimKeyName = "MouseButton2",
    aimSmooth = 0.22,           -- 0..1 : fraction de l'ecart comblee par frame
    aimShowFov = true,
    -- Combat / Silent aim
    silentEnabled = false, silentFov = 400, silentKeyName = "MouseButton1",
    silentHoldFrames = 2,       -- nb de frames la camera reste posee sur la cible
    -- Combat / Instant lock
    autoLockEnabled = false, autoShotCooldown = 0.6,
    -- Combat / Spin
    spinEnabled = false, spinSpeed = 540, spinRainbow = true,
    -- Combat / Wallbang
    wallbangEnabled = false,
    -- ESP
    espEnabled = true, espBoxes = true, espHealth = true, espNames = true, espTeam = true, espDist = 5000,
    -- Chams
    chamsEnabled = false, chamsColor = { 190, 60, 255 }, chamsFillTransparency = 0.55,
    -- Perso fluo (local)
    localFluoEnabled = false, localFluoTransparency = 50,
    -- Divers
    menuKeyName = "Insert",
}

local AIM_KEYS    = { "MouseButton1", "MouseButton2", "MouseButton3" }
local AIM_BONES   = { "Head", "UpperTorso", "LowerLeg" }

--============================================================= profils (JSON sur disque)
local CFG_FOLDER = "SniperDuelsInternal"

local function cfgEnsureFolder()
    if not HAS_FILES then return end
    if not (typeof(isfolder) == "function" and safeCall(isfolder, CFG_FOLDER)) then
        safeCall(makefolder, CFG_FOLDER)
    end
end

local function cfgSave(name)
    if not HAS_FILES then return false end
    cfgEnsureFolder()
    local ok, encoded = pcall(HttpService.JSONEncode, HttpService, Config)
    if not ok then return false end
    safeCall(writefile, CFG_FOLDER .. "/" .. name .. ".json", encoded)
    return true
end

local function cfgLoad(name)
    if not HAS_FILES then return false end
    local path = CFG_FOLDER .. "/" .. name .. ".json"
    if not safeCall(isfile, path) then return false end
    local raw = safeCall(readfile, path)
    if not raw then return false end
    local ok, decoded = pcall(HttpService.JSONDecode, HttpService, raw)
    if not ok or typeof(decoded) ~= "table" then return false end
    for k, v in pairs(decoded) do Config[k] = v end
    return true
end

local function cfgDelete(name)
    if not HAS_DELFILE then return end
    safeCall(delfile, CFG_FOLDER .. "/" .. name .. ".json")
end

local function cfgRename(oldName, newName)
    if not (HAS_FILES and HAS_DELFILE) then return false end
    local raw = safeCall(readfile, CFG_FOLDER .. "/" .. oldName .. ".json")
    if not raw then return false end
    safeCall(writefile, CFG_FOLDER .. "/" .. newName .. ".json", raw)
    safeCall(delfile, CFG_FOLDER .. "/" .. oldName .. ".json")
    return true
end

local function cfgList()
    local out = {}
    if not HAS_LISTFILES then return out end
    cfgEnsureFolder()
    local files = safeCall(listfiles, CFG_FOLDER) or {}
    for _, full in ipairs(files) do
        local name = full:match("([^/\\]+)%.json$")
        if name then table.insert(out, name) end
    end
    table.sort(out)
    return out
end

--============================================================= aides joueurs / projection
local function isEnemy(plr)
    if plr == LocalPlayer then return false end
    if Config.espTeam and plr.Team and LocalPlayer.Team and plr.Team == LocalPlayer.Team then return false end
    return true
end

local function getCharacterParts(plr)
    local char = plr.Character
    if not char then return nil end
    local hum = char:FindFirstChildOfClass("Humanoid")
    local root = char:FindFirstChild("HumanoidRootPart")
    local head = char:FindFirstChild("Head")
    if not (hum and root) then return nil end
    return char, hum, root, head
end

local function worldToScreen(pos)
    local cam = Camera()
    if not cam then return nil end
    local screen, onScreen = cam:WorldToViewportPoint(pos)
    if not onScreen or screen.Z <= 0 then return nil end
    return Vector2.new(screen.X, screen.Y)
end

--============================================================= UI (bibliotheque maison, theme violet)
local UI = {}
do
    local ACCENT   = Color3.fromRGB(232, 125, 250)
    local BG       = Color3.fromRGB(17, 14, 18)
    local PANEL    = Color3.fromRGB(24, 20, 26)
    local TEXT     = Color3.fromRGB(241, 237, 243)
    local MUTED    = Color3.fromRGB(165, 155, 168)
    local EDGE     = Color3.fromRGB(60, 50, 64)

    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "SniperDuelsInternal"
    screenGui.ResetOnSpawn = false
    screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    screenGui.DisplayOrder = 999
    screenGui.Parent = GUI_PARENT

    local main = Instance.new("Frame")
    main.Name = "Main"
    main.Size = UDim2.fromOffset(600, 420)
    main.Position = UDim2.new(0.5, -300, 0.5, -210)
    main.BackgroundColor3 = BG
    main.BorderSizePixel = 0
    main.Visible = false
    main.Parent = screenGui
    Instance.new("UICorner", main).CornerRadius = UDim.new(0, 8)

    -- deplacement de la fenetre (barre du haut)
    local topBar = Instance.new("Frame")
    topBar.Size = UDim2.new(1, 0, 0, 34)
    topBar.BackgroundColor3 = PANEL
    topBar.BorderSizePixel = 0
    topBar.Parent = main
    Instance.new("UICorner", topBar).CornerRadius = UDim.new(0, 8)
    do
        local title = Instance.new("TextLabel")
        title.BackgroundTransparency = 1
        title.Position = UDim2.fromOffset(12, 0)
        title.Size = UDim2.new(1, -24, 1, 0)
        title.Font = Enum.Font.GothamBold
        title.TextSize = 14
        title.TextColor3 = TEXT
        title.TextXAlignment = Enum.TextXAlignment.Left
        title.Text = "SNIPER DUELS"
        title.Parent = topBar
    end
    do
        local dragging, dragStart, startPos = false, nil, nil
        topBar.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                dragStart = input.Position
                startPos = main.Position
                input.Changed:Connect(function()
                    if input.UserInputState == Enum.UserInputState.End then dragging = false end
                end)
            end
        end)
        UserInputService.InputChanged:Connect(function(input)
            if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                local delta = input.Position - dragStart
                main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                                           startPos.Y.Scale, startPos.Y.Offset + delta.Y)
            end
        end)
    end

    local sidebar = Instance.new("Frame")
    sidebar.Size = UDim2.new(0, 130, 1, -34)
    sidebar.Position = UDim2.fromOffset(0, 34)
    sidebar.BackgroundColor3 = PANEL
    sidebar.BorderSizePixel = 0
    sidebar.Parent = main
    local sideLayout = Instance.new("UIListLayout", sidebar)
    sideLayout.Padding = UDim.new(0, 4)
    sideLayout.SortOrder = Enum.SortOrder.LayoutOrder

    local content = Instance.new("Frame")
    content.Size = UDim2.new(1, -130, 1, -34)
    content.Position = UDim2.fromOffset(130, 34)
    content.BackgroundTransparency = 1
    content.Parent = main

    local pages, buttons = {}, {}
    local activePage = nil

    local function selectPage(name)
        if activePage == name then return end
        activePage = name
        for n, pg in pairs(pages) do pg.Visible = (n == name) end
        for n, b in pairs(buttons) do
            b.BackgroundTransparency = (n == name) and 0.75 or 1
            b.TextColor3 = (n == name) and TEXT or MUTED
        end
    end

    function UI.addPage(name)
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.new(1, -12, 0, 32)
        btn.Position = UDim2.fromOffset(6, 0)
        btn.BackgroundColor3 = ACCENT
        btn.BackgroundTransparency = 1
        btn.AutoButtonColor = false
        btn.Font = Enum.Font.GothamSemibold
        btn.TextSize = 13
        btn.Text = name
        btn.TextColor3 = MUTED
        btn.Parent = sidebar
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
        buttons[name] = btn

        local page = Instance.new("ScrollingFrame")
        page.Size = UDim2.fromScale(1, 1)
        page.BackgroundTransparency = 1
        page.BorderSizePixel = 0
        page.ScrollBarThickness = 4
        page.ScrollBarImageColor3 = ACCENT
        page.CanvasSize = UDim2.new(0, 0, 0, 0)
        page.AutomaticCanvasSize = Enum.AutomaticSize.Y
        page.Visible = false
        page.Parent = content
        local layout = Instance.new("UIListLayout", page)
        layout.Padding = UDim.new(0, 6)
        layout.SortOrder = Enum.SortOrder.LayoutOrder
        Instance.new("UIPadding", page).PaddingLeft = UDim.new(0, 10)
        page.UIPadding.PaddingTop = UDim.new(0, 10)
        page.UIPadding.PaddingRight = UDim.new(0, 10)

        pages[name] = page
        btn.MouseButton1Click:Connect(function() selectPage(name) end)
        if not activePage then selectPage(name) end
        return page
    end

    local function rowBase(parent, height)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -4, 0, height or 30)
        row.BackgroundColor3 = PANEL
        row.BorderSizePixel = 0
        row.Parent = parent
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)
        local label = Instance.new("TextLabel")
        label.BackgroundTransparency = 1
        label.Position = UDim2.fromOffset(10, 0)
        label.Size = UDim2.new(1, -20, 1, 0)
        label.Font = Enum.Font.Gotham
        label.TextSize = 12.5
        label.TextColor3 = TEXT
        label.TextXAlignment = Enum.TextXAlignment.Left
        label.Parent = row
        return row, label
    end

    function UI.section(parent, text)
        local lbl = Instance.new("TextLabel")
        lbl.BackgroundTransparency = 1
        lbl.Size = UDim2.new(1, -4, 0, 20)
        lbl.Font = Enum.Font.GothamBold
        lbl.TextSize = 12
        lbl.TextColor3 = ACCENT
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Text = text
        lbl.Parent = parent
    end

    function UI.toggle(parent, text, default, onChange)
        local row, label = rowBase(parent)
        label.Text = text
        local state = default and true or false
        local dot = Instance.new("Frame")
        dot.Size = UDim2.fromOffset(34, 16)
        dot.Position = UDim2.new(1, -44, 0.5, -8)
        dot.BackgroundColor3 = state and ACCENT or Color3.fromRGB(66, 58, 70)
        dot.BorderSizePixel = 0
        dot.Parent = row
        Instance.new("UICorner", dot).CornerRadius = UDim.new(1, 0)
        local knob = Instance.new("Frame")
        knob.Size = UDim2.fromOffset(12, 12)
        knob.Position = state and UDim2.new(1, -14, 0.5, -6) or UDim2.new(0, 2, 0.5, -6)
        knob.BackgroundColor3 = Color3.new(1, 1, 1)
        knob.BorderSizePixel = 0
        knob.Parent = dot
        Instance.new("UICorner", knob).CornerRadius = UDim.new(1, 0)
        local btn = Instance.new("TextButton")
        btn.BackgroundTransparency = 1
        btn.Size = UDim2.fromScale(1, 1)
        btn.Text = ""
        btn.Parent = row
        btn.MouseButton1Click:Connect(function()
            state = not state
            dot.BackgroundColor3 = state and ACCENT or Color3.fromRGB(66, 58, 70)
            knob.Position = state and UDim2.new(1, -14, 0.5, -6) or UDim2.new(0, 2, 0.5, -6)
            if onChange then onChange(state) end
        end)
        return row
    end

    function UI.slider(parent, text, min, max, default, fmt, onChange)
        local row, label = rowBase(parent)
        fmt = fmt or "%d"
        local value = default
        local valLbl = Instance.new("TextLabel")
        valLbl.BackgroundTransparency = 1
        valLbl.Position = UDim2.new(1, -60, 0, 0)
        valLbl.Size = UDim2.fromOffset(52, 30)
        valLbl.Font = Enum.Font.Gotham
        valLbl.TextSize = 11.5
        valLbl.TextColor3 = MUTED
        valLbl.TextXAlignment = Enum.TextXAlignment.Right
        valLbl.Text = string.format(fmt, value)
        valLbl.Parent = row
        label.Size = UDim2.new(1, -70, 1, 0)
        label.Text = text

        local track = Instance.new("Frame")
        track.Size = UDim2.new(1, -20, 0, 3)
        track.Position = UDim2.new(0, 10, 1, -8)
        track.BackgroundColor3 = EDGE
        track.BorderSizePixel = 0
        track.Parent = row
        local fill = Instance.new("Frame")
        fill.BackgroundColor3 = ACCENT
        fill.BorderSizePixel = 0
        fill.Size = UDim2.new((value - min) / (max - min), 0, 1, 0)
        fill.Parent = track

        local dragging = false
        local wantsInt = fmt:find("%%d") ~= nil
        local function setFromX(x)
            local rel = math.clamp((x - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
            value = min + rel * (max - min)
            if wantsInt then value = math.floor(value + 0.5) end
            fill.Size = UDim2.new(rel, 0, 1, 0)
            valLbl.Text = string.format(fmt, value)
            if onChange then onChange(value) end
        end
        track.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = true
                setFromX(input.Position.X)
            end
        end)
        UserInputService.InputChanged:Connect(function(input)
            if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
                setFromX(input.Position.X)
            end
        end)
        UserInputService.InputEnded:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                dragging = false
            end
        end)
        return row
    end

    function UI.dropdown(parent, text, options, default, onChange)
        local row, label = rowBase(parent)
        label.Size = UDim2.new(1, -110, 1, 0)
        label.Text = text
        local idx = 1
        for i, v in ipairs(options) do if v == default then idx = i end end
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.fromOffset(92, 22)
        btn.Position = UDim2.new(1, -100, 0.5, -11)
        btn.BackgroundColor3 = EDGE
        btn.AutoButtonColor = false
        btn.Font = Enum.Font.Gotham
        btn.TextSize = 11.5
        btn.TextColor3 = TEXT
        btn.Text = tostring(options[idx])
        btn.Parent = row
        Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 5)
        btn.MouseButton1Click:Connect(function()
            idx = (idx % #options) + 1
            btn.Text = tostring(options[idx])
            if onChange then onChange(options[idx], idx) end
        end)
        return row
    end

    function UI.button(parent, text, onClick)
        local row = Instance.new("TextButton")
        row.Size = UDim2.new(1, -4, 0, 30)
        row.BackgroundColor3 = PANEL
        row.AutoButtonColor = false
        row.BorderSizePixel = 0
        row.Font = Enum.Font.GothamSemibold
        row.TextSize = 12.5
        row.TextColor3 = ACCENT
        row.Text = text
        row.Parent = parent
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)
        row.MouseButton1Click:Connect(function() if onClick then onClick() end end)
        return row
    end

    function UI.label(parent, text)
        local lbl = Instance.new("TextLabel")
        lbl.BackgroundTransparency = 1
        lbl.Size = UDim2.new(1, -4, 0, 20)
        lbl.Font = Enum.Font.Gotham
        lbl.TextSize = 11.5
        lbl.TextColor3 = MUTED
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Text = text
        lbl.Parent = parent
        return lbl
    end

    function UI.textbox(parent, placeholder)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -4, 0, 30)
        row.BackgroundColor3 = PANEL
        row.BorderSizePixel = 0
        row.Parent = parent
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)
        local box = Instance.new("TextBox")
        box.BackgroundTransparency = 1
        box.Position = UDim2.fromOffset(10, 0)
        box.Size = UDim2.new(1, -20, 1, 0)
        box.Font = Enum.Font.Gotham
        box.TextSize = 12.5
        box.TextColor3 = TEXT
        box.PlaceholderText = placeholder or ""
        box.Text = ""
        box.ClearTextOnFocus = false
        box.TextXAlignment = Enum.TextXAlignment.Left
        box.Parent = row
        return box
    end

    UI.root = main
    UI.toggleVisible = function() main.Visible = not main.Visible end
end

--============================================================= pages
local pagePlayer  = UI.addPage("Player")
local pageCombat  = UI.addPage("Combat")
local pageEsp     = UI.addPage("ESP")
local pageConfig  = UI.addPage("Config")

-- Player -------------------------------------------------------------------
UI.section(pagePlayer, "Movement")
UI.toggle(pagePlayer, "WalkSpeed", Config.walkEnabled, function(v) Config.walkEnabled = v end)
UI.slider(pagePlayer, "Vitesse", 16, 500, Config.walkSpeed, "%d", function(v) Config.walkSpeed = v end)
UI.toggle(pagePlayer, "JumpPower", Config.jumpEnabled, function(v) Config.jumpEnabled = v end)
UI.slider(pagePlayer, "Puissance", 50, 500, Config.jumpPower, "%d", function(v) Config.jumpPower = v end)
UI.toggle(pagePlayer, "FOV camera", Config.camFovEnabled, function(v) Config.camFovEnabled = v end)
UI.slider(pagePlayer, "FOV", 30, 120, Config.camFov, "%d", function(v) Config.camFov = v end)
UI.toggle(pagePlayer, "Debloquer la vue 3e personne", Config.thirdPersonEnabled, function(v) Config.thirdPersonEnabled = v end)
UI.slider(pagePlayer, "Distance de zoom", 4, 60, Config.thirdPersonMaxZoom, "%d", function(v) Config.thirdPersonMaxZoom = v end)

-- Combat ---------------------------------------------------------------------
UI.section(pageCombat, "Aimbot")
UI.toggle(pageCombat, "Aimbot actif", Config.aimEnabled, function(v) Config.aimEnabled = v end)
UI.dropdown(pageCombat, "Touche d'activation", AIM_KEYS, Config.aimKeyName, function(v) Config.aimKeyName = v end)
UI.dropdown(pageCombat, "Point d'impact", AIM_BONES, Config.aimBone, function(v) Config.aimBone = v end)
UI.slider(pageCombat, "FOV", 50, 1500, Config.aimFov, "%d px", function(v) Config.aimFov = v end)
UI.slider(pageCombat, "Smoothness", 5, 90, math.floor(Config.aimSmooth * 100), "%d%%", function(v) Config.aimSmooth = v / 100 end)
UI.toggle(pageCombat, "Cercle FOV", Config.aimShowFov, function(v) Config.aimShowFov = v end)

UI.section(pageCombat, "Silent Aim")
UI.toggle(pageCombat, "Silent aim actif", Config.silentEnabled, function(v) Config.silentEnabled = v end)
UI.dropdown(pageCombat, "Touche de tir", AIM_KEYS, Config.silentKeyName, function(v) Config.silentKeyName = v end)
UI.slider(pageCombat, "FOV silent", 50, 1500, Config.silentFov, "%d px", function(v) Config.silentFov = v end)
UI.slider(pageCombat, "Maintien camera", 1, 10, Config.silentHoldFrames, "%d frames", function(v) Config.silentHoldFrames = v end)

UI.section(pageCombat, "Instant lock")
UI.toggle(pageCombat, "Instant lock + tir", Config.autoLockEnabled, function(v) Config.autoLockEnabled = v end)
UI.slider(pageCombat, "Cooldown", 100, 3000, math.floor(Config.autoShotCooldown * 1000), "%d ms",
    function(v) Config.autoShotCooldown = v / 1000 end)

UI.section(pageCombat, "Divers")
UI.toggle(pageCombat, "Spinbot", Config.spinEnabled, function(v) Config.spinEnabled = v end)
UI.slider(pageCombat, "Vitesse rotation", 60, 3000, Config.spinSpeed, "%d deg/s", function(v) Config.spinSpeed = v end)
UI.toggle(pageCombat, "Balles traversantes (CanQuery)", Config.wallbangEnabled, function(v) Config.wallbangEnabled = v end)

-- ESP --------------------------------------------------------------------
UI.section(pageEsp, "ESP")
UI.toggle(pageEsp, "ESP actif", Config.espEnabled, function(v) Config.espEnabled = v end)
UI.toggle(pageEsp, "Boxes", Config.espBoxes, function(v) Config.espBoxes = v end)
UI.toggle(pageEsp, "Barre de vie", Config.espHealth, function(v) Config.espHealth = v end)
UI.toggle(pageEsp, "Noms", Config.espNames, function(v) Config.espNames = v end)
UI.toggle(pageEsp, "Ignorer mon equipe", Config.espTeam, function(v) Config.espTeam = v end)
UI.slider(pageEsp, "Distance max", 100, 10000, Config.espDist, "%d", function(v) Config.espDist = v end)

UI.section(pageEsp, "Chams")
UI.toggle(pageEsp, "Chams actifs (Highlight natif)", Config.chamsEnabled, function(v) Config.chamsEnabled = v end)
UI.slider(pageEsp, "Transparence du remplissage", 0, 100, math.floor(Config.chamsFillTransparency * 100), "%d%%",
    function(v) Config.chamsFillTransparency = v / 100 end)

UI.section(pageEsp, "Perso fluo (local)")
UI.toggle(pageEsp, "Perso fluo", Config.localFluoEnabled, function(v) Config.localFluoEnabled = v end)
UI.slider(pageEsp, "Transparence", 0, 90, Config.localFluoTransparency, "%d%%", function(v) Config.localFluoTransparency = v end)

-- Config -----------------------------------------------------------------
UI.section(pageConfig, "Creer un profil")
local newNameBox = UI.textbox(pageConfig, "ex: Duels-FFA")
local activeLabel = UI.label(pageConfig, "Profil actif : aucun")
local listHolder

local function makeSmallButton(parent, text, posX)
    local b = Instance.new("TextButton")
    b.Size = UDim2.fromOffset(60, 22)
    b.Position = UDim2.new(0, posX, 0, 24)
    b.BackgroundColor3 = Color3.fromRGB(60, 50, 64)
    b.Text = text
    b.TextSize = 11
    b.TextColor3 = Color3.fromRGB(241, 237, 243)
    b.Font = Enum.Font.Gotham
    b.AutoButtonColor = false
    b.Parent = parent
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    return b
end

local function refreshConfigList()
    for _, c in ipairs(listHolder:GetChildren()) do
        if not c:IsA("UIListLayout") then c:Destroy() end
    end
    for _, name in ipairs(cfgList()) do
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -4, 0, 50)
        row.BackgroundColor3 = Color3.fromRGB(24, 20, 26)
        row.BorderSizePixel = 0
        row.Parent = listHolder
        Instance.new("UICorner", row).CornerRadius = UDim.new(0, 6)

        local lbl = Instance.new("TextLabel")
        lbl.BackgroundTransparency = 1
        lbl.Position = UDim2.fromOffset(8, 2)
        lbl.Size = UDim2.new(1, -16, 0, 18)
        lbl.Font = Enum.Font.GothamSemibold
        lbl.TextSize = 12
        lbl.TextColor3 = Color3.fromRGB(241, 237, 243)
        lbl.TextXAlignment = Enum.TextXAlignment.Left
        lbl.Text = name
        lbl.Parent = row

        local renameBox = Instance.new("TextBox")
        renameBox.Position = UDim2.fromOffset(8, 24)
        renameBox.Size = UDim2.fromOffset(150, 22)
        renameBox.BackgroundColor3 = Color3.fromRGB(17, 14, 18)
        renameBox.Font = Enum.Font.Gotham
        renameBox.TextSize = 11.5
        renameBox.TextColor3 = Color3.fromRGB(241, 237, 243)
        renameBox.Text = name
        renameBox.ClearTextOnFocus = false
        renameBox.Visible = false
        renameBox.Parent = row
        Instance.new("UICorner", renameBox).CornerRadius = UDim.new(0, 5)

        local loadBtn = makeSmallButton(row, "Charger", 166)
        local renBtn = makeSmallButton(row, "Renommer", 230)
        local delBtn = makeSmallButton(row, "Suppr", 296)

        loadBtn.MouseButton1Click:Connect(function()
            if cfgLoad(name) then activeLabel.Text = "Profil actif : " .. name end
        end)
        renBtn.MouseButton1Click:Connect(function()
            if renameBox.Visible then
                local newName = renameBox.Text:gsub("[^%w _-]", "")
                if newName ~= "" and newName ~= name and cfgRename(name, newName) then
                    if activeLabel.Text == "Profil actif : " .. name then
                        activeLabel.Text = "Profil actif : " .. newName
                    end
                    refreshConfigList()
                    return
                end
                renameBox.Visible = false
                renBtn.Text = "Renommer"
            else
                renameBox.Visible = true
                renBtn.Text = "OK"
            end
        end)
        delBtn.MouseButton1Click:Connect(function()
            cfgDelete(name)
            refreshConfigList()
        end)
    end
end

UI.button(pageConfig, "Creer / enregistrer", function()
    local name = newNameBox.Text:gsub("[^%w _-]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name ~= "" then
        cfgSave(name)
        activeLabel.Text = "Profil actif : " .. name
        newNameBox.Text = ""
        refreshConfigList()
    end
end)

UI.section(pageConfig, "Profils enregistres")
listHolder = Instance.new("Frame")
listHolder.Size = UDim2.new(1, -4, 0, 0)
listHolder.AutomaticSize = Enum.AutomaticSize.Y
listHolder.BackgroundTransparency = 1
listHolder.Parent = pageConfig
local listLayout = Instance.new("UIListLayout", listHolder)
listLayout.Padding = UDim.new(0, 4)
refreshConfigList()

if not HAS_FILES then
    UI.label(pageConfig, "(executeur sans ecriture de fichiers : profils indisponibles)")
end

--============================================================= toggle du menu
UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.Insert then UI.toggleVisible() end
end)

--============================================================= ESP (Drawing)
local espObjects = {} -- [player] = { box=, healthBg=, health=, name=, dist= }

local function newDrawing(kind, props)
    if not HAS_DRAWING then return nil end
    local ok, obj = pcall(function()
        local d = Drawing.new(kind)
        for k, v in pairs(props) do d[k] = v end
        return d
    end)
    if ok then return obj end
    return nil
end

local function ensureEspObjects(plr)
    if espObjects[plr] then return espObjects[plr] end
    if not HAS_DRAWING then return nil end
    local set = {
        box = newDrawing("Square", { Thickness = 1.6, Color = Color3.fromRGB(220, 70, 255), Filled = false, Visible = false }),
        healthBg = newDrawing("Line", { Thickness = 3, Color = Color3.fromRGB(0, 0, 0), Visible = false }),
        health = newDrawing("Line", { Thickness = 2, Color = Color3.fromRGB(90, 255, 90), Visible = false }),
        name = newDrawing("Text", { Size = 13, Center = true, Color = Color3.fromRGB(241, 237, 243), Outline = true, Visible = false }),
    }
    espObjects[plr] = set
    return set
end

local function hideEsp(set)
    if not set then return end
    for _, d in pairs(set) do d.Visible = false end
end

local function updateEsp()
    if not (HAS_DRAWING and Config.espEnabled) then
        for _, set in pairs(espObjects) do hideEsp(set) end
        return
    end
    local cam = Camera()
    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local set = ensureEspObjects(plr)
            local char, hum, root, head = getCharacterParts(plr)
            if set and char and hum.Health > 0 then
                local dist = cam and (cam.CFrame.Position - root.Position).Magnitude or math.huge
                local top = worldToScreen((head or root).Position + Vector3.new(0, head and 0.6 or 3, 0))
                local bot = worldToScreen(root.Position - Vector3.new(0, 3, 0))
                if top and bot and dist <= Config.espDist then
                    local h = bot.Y - top.Y
                    local w = h * 0.55
                    local cx = (top.X + bot.X) * 0.5
                    if Config.espBoxes then
                        set.box.Size = Vector2.new(w, h)
                        set.box.Position = Vector2.new(cx - w / 2, top.Y)
                        set.box.Visible = true
                    else
                        set.box.Visible = false
                    end
                    if Config.espHealth then
                        local frac = math.clamp(hum.Health / hum.MaxHealth, 0, 1)
                        local bx = cx - w / 2 - 6
                        set.healthBg.From = Vector2.new(bx, top.Y)
                        set.healthBg.To = Vector2.new(bx, bot.Y)
                        set.healthBg.Visible = true
                        set.health.From = Vector2.new(bx, bot.Y)
                        set.health.To = Vector2.new(bx, bot.Y - h * frac)
                        set.health.Color = frac > 0.5 and Color3.fromRGB(90, 255, 90)
                            or frac > 0.25 and Color3.fromRGB(255, 220, 60) or Color3.fromRGB(255, 60, 60)
                        set.health.Visible = true
                    else
                        set.healthBg.Visible = false
                        set.health.Visible = false
                    end
                    if Config.espNames then
                        set.name.Text = plr.Name
                        set.name.Position = Vector2.new(cx, top.Y - 16)
                        set.name.Visible = true
                    else
                        set.name.Visible = false
                    end
                else
                    hideEsp(set)
                end
            elseif set then
                hideEsp(set)
            end
        end
    end
    for plr, set in pairs(espObjects) do
        if not plr.Parent then hideEsp(set) end
    end
end

--============================================================= Chams (Highlight natif)
local chamsHighlights = {}

local function applyChams()
    if not Config.chamsEnabled then
        for plr, hl in pairs(chamsHighlights) do
            hl:Destroy()
            chamsHighlights[plr] = nil
        end
        return
    end
    local col = Color3.fromRGB(Config.chamsColor[1], Config.chamsColor[2], Config.chamsColor[3])
    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local char = plr.Character
            if char then
                local hl = chamsHighlights[plr]
                if not (hl and hl.Parent) then
                    hl = Instance.new("Highlight")
                    hl.Name = "SD_Chams"
                    hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                    hl.Parent = char
                    chamsHighlights[plr] = hl
                end
                hl.FillColor = col
                hl.OutlineColor = col
                hl.FillTransparency = Config.chamsFillTransparency
                hl.OutlineTransparency = 0
            end
        end
    end
    for plr, hl in pairs(chamsHighlights) do
        if not isEnemy(plr) or not plr.Character then
            hl:Destroy()
            chamsHighlights[plr] = nil
        end
    end
end

--============================================================= Perso fluo (local, Highlight sur soi)
local localFluoHighlight = nil

local function applyLocalFluo()
    local char = LocalPlayer.Character
    if not (Config.localFluoEnabled and char) then
        if localFluoHighlight then localFluoHighlight:Destroy(); localFluoHighlight = nil end
        return
    end
    if not (localFluoHighlight and localFluoHighlight.Parent == char) then
        if localFluoHighlight then localFluoHighlight:Destroy() end
        localFluoHighlight = Instance.new("Highlight")
        localFluoHighlight.Name = "SD_LocalFluo"
        localFluoHighlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        localFluoHighlight.Parent = char
    end
    localFluoHighlight.FillColor = Color3.fromRGB(20, 255, 180)
    localFluoHighlight.OutlineColor = Color3.fromRGB(20, 255, 180)
    localFluoHighlight.FillTransparency = Config.localFluoTransparency / 100
end

--============================================================= cible commune (aimbot / silent / instant lock)
-- compatible R6 (Torso/Left Leg/Right Leg) et R15 (UpperTorso/LeftLowerLeg/RightLowerLeg)
local BONE_ALIASES = {
    Head = { "Head" },
    UpperTorso = { "UpperTorso", "Torso" },
    LowerLeg = { "LeftLowerLeg", "Left Leg", "RightLowerLeg", "Right Leg" },
}
local function getBonePart(char, boneName)
    for _, candidate in ipairs(BONE_ALIASES[boneName] or {}) do
        local p = char:FindFirstChild(candidate)
        if p then return p end
    end
    return char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart")
end

local function findTarget(fovPx, boneName)
    local cam = Camera()
    if not cam then return nil end
    local center = cam.ViewportSize / 2
    local best, bestDist = nil, math.huge
    for _, plr in ipairs(Players:GetPlayers()) do
        if isEnemy(plr) then
            local char, hum = getCharacterParts(plr)
            if char and hum and hum.Health > 0 then
                local part = getBonePart(char, boneName)
                if part then
                    local scr = worldToScreen(part.Position)
                    if scr then
                        local d = (scr - center).Magnitude
                        if d <= fovPx and d < bestDist then
                            bestDist = d
                            best = part
                        end
                    end
                end
            end
        end
    end
    return best
end

--============================================================= Aimbot (camera)
local function isAimKeyHeld(keyName)
    local uit = Enum.UserInputType[keyName]
    return uit and UserInputService:IsMouseButtonPressed(uit)
end

local function runAimbot()
    if not Config.aimEnabled then return end
    if not isAimKeyHeld(Config.aimKeyName) then return end
    local part = findTarget(Config.aimFov, Config.aimBone)
    if not part then return end
    local cam = Camera()
    local camPos = cam.CFrame.Position
    local lookAt = CFrame.lookAt(camPos, part.Position)
    cam.CFrame = cam.CFrame:Lerp(lookAt, Config.aimSmooth)
end

--============================================================= Silent aim (snap camera au tir)
local silentHoldUntilFrame = 0
local currentFrame = 0

local function fireKeyPressed(input)
    if not Config.silentEnabled then return end
    local uit = Enum.UserInputType[Config.silentKeyName]
    if input.UserInputType ~= uit then return end
    local part = findTarget(Config.silentFov, Config.aimBone)
    if not part then return end
    local cam = Camera()
    cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position)
    silentHoldUntilFrame = currentFrame + Config.silentHoldFrames
end
UserInputService.InputBegan:Connect(function(input, processed)
    if not processed then fireKeyPressed(input) end
end)

local function holdSilentCamera()
    if currentFrame < silentHoldUntilFrame then
        local part = findTarget(Config.silentFov, Config.aimBone)
        if part then
            local cam = Camera()
            cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position)
        end
    end
end

--============================================================= Instant lock
local lastAutoShot = 0
local function runInstantLock()
    if not Config.autoLockEnabled then return end
    if isAimKeyHeld(Config.aimKeyName) then return end -- deja en train de viser manuellement
    local now = tick()
    if now - lastAutoShot < Config.autoShotCooldown then return end
    local part = findTarget(Config.silentFov, Config.aimBone)
    if not part then return end
    local cam = Camera()
    cam.CFrame = CFrame.lookAt(cam.CFrame.Position, part.Position)
    lastAutoShot = now
    -- clic synthetique : fonction fournie par certains executeurs, absente ailleurs (pas d'erreur si manquante)
    if typeof(mouse1click) == "function" then safeCall(mouse1click) end
end

--============================================================= Spinbot
local spinYaw = 0
local function runSpinbot(dt)
    if not Config.spinEnabled then return end
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not root then return end
    spinYaw = spinYaw + math.rad(Config.spinSpeed) * dt
    root.CFrame = CFrame.new(root.Position) * CFrame.Angles(0, spinYaw, 0)
end

--============================================================= Wallbang (CanQuery sur le decor)
local wallbangChanged = {}

local function applyWallbang()
    if not Config.wallbangEnabled then
        for part in pairs(wallbangChanged) do
            if part.Parent then part.CanQuery = true end
        end
        wallbangChanged = {}
        return
    end
    for _, inst in ipairs(Workspace:GetDescendants()) do
        if inst:IsA("BasePart") and inst.CanQuery then
            local model = inst:FindFirstAncestorOfClass("Model")
            local isChar = model and model:FindFirstChildOfClass("Humanoid")
            if not isChar then
                inst.CanQuery = false
                wallbangChanged[inst] = true
            end
        end
    end
end

--============================================================= Movement / Camera / 3e personne
local function applyMovement()
    local char = LocalPlayer.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if hum then
        if Config.walkEnabled then hum.WalkSpeed = Config.walkSpeed end
        if Config.jumpEnabled then hum.JumpPower = Config.jumpPower end
    end
    local cam = Camera()
    if cam and Config.camFovEnabled then cam.FieldOfView = Config.camFov end
    if Config.thirdPersonEnabled then
        LocalPlayer.CameraMinZoomDistance = 0.5
        LocalPlayer.CameraMaxZoomDistance = Config.thirdPersonMaxZoom
    end
end

--============================================================= cercle FOV (Drawing)
local fovCircle = newDrawing("Circle", { Thickness = 1.2, Color = Color3.fromRGB(255, 255, 255), Filled = false,
    NumSides = 64, Visible = false })

local function updateFovCircle()
    if not fovCircle then return end
    if Config.aimEnabled and Config.aimShowFov then
        local cam = Camera()
        fovCircle.Position = cam.ViewportSize / 2
        fovCircle.Radius = Config.aimFov
        fovCircle.Visible = true
    else
        fovCircle.Visible = false
    end
end

--============================================================= boucle principale
RunService.RenderStepped:Connect(function(dt)
    currentFrame = currentFrame + 1
    applyMovement()
    runAimbot()
    holdSilentCamera()
    runInstantLock()
    runSpinbot(dt)
    applyChams()
    applyLocalFluo()
    updateEsp()
    updateFovCircle()
end)

task.spawn(function()
    while task.wait(2) do
        if Config.wallbangEnabled then applyWallbang() end
    end
end)

print("[SNIPER DUELS] script interne charge — INSERT pour ouvrir le menu.")
