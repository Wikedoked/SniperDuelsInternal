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
    menuKeyName = "Home",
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

--============================================================= UI (Canvas maison via Drawing, meme rendu que l'external)
-- Fenetre fixe (non deplacee) centree a l'ouverture : evite un systeme de drag complet pour un gain
-- visuel mineur. Tout le reste (bannieres, lueurs, icones dessinees, interrupteurs) est porte depuis
-- SD_Canvas.hpp (le Canvas ImGui de la version C++), transpose sur la librairie Drawing.
local UI = { open = false }
local Canvas
do
    local violet = Color3.fromRGB(232, 125, 250)
    local text   = Color3.fromRGB(241, 237, 243)
    local muted  = Color3.fromRGB(193, 184, 194)
    local bg     = Color3.fromRGB(17, 14, 18)
    local panel  = Color3.fromRGB(26, 20, 28)
    local edge   = Color3.fromRGB(70, 58, 74)
    local ink    = Color3.fromRGB(10, 8, 11)
    local white  = Color3.fromRGB(255, 255, 255)

    local vp = Camera() and Camera().ViewportSize or Vector2.new(1280, 720)
    local WIN = { w = 600, h = 460 }
    WIN.x = math.max(20, (vp.X - WIN.w) / 2)
    WIN.y = math.max(20, (vp.Y - WIN.h) / 2)
    local LEFT, RIGHT, COLW = 122, 362, 226

    local function P(lx, ly) return Vector2.new(WIN.x + lx, WIN.y + ly) end

    --------------------------------------------------------------- construction des objets Drawing
    local allDrawings = {}
    local function newD(kind, props)
        if not HAS_DRAWING then return nil end
        local ok, obj = pcall(function()
            local d = Drawing.new(kind)
            for k, v in pairs(props) do d[k] = v end
            return d
        end)
        if not ok then return nil end
        table.insert(allDrawings, obj)
        return obj
    end

    local function setVisible(obj, v) if obj then obj.Visible = v end end

    --------------------------------------------------------------- Canvas primitives (equivalent SD_Canvas.hpp)
    Canvas = {}

    function Canvas.rect(lx, ly, w, h, color, transparency)
        return newD("Square", { Position = P(lx, ly), Size = Vector2.new(w, h), Color = color,
            Filled = true, Transparency = transparency or 1, Visible = true })
    end
    function Canvas.outline(lx, ly, w, h, color, thickness)
        return newD("Square", { Position = P(lx, ly), Size = Vector2.new(w, h), Color = color,
            Filled = false, Thickness = thickness or 1, Visible = true })
    end
    function Canvas.line(x1, y1, x2, y2, color, thickness)
        return newD("Line", { From = P(x1, y1), To = P(x2, y2), Color = color,
            Thickness = thickness or 1, Visible = true })
    end
    function Canvas.disk(lx, ly, r, color)
        return newD("Circle", { Position = P(lx, ly), Radius = r, Color = color, Filled = true, Visible = true })
    end
    function Canvas.ring(lx, ly, r, color, thickness)
        return newD("Circle", { Position = P(lx, ly), Radius = r, Color = color, Filled = false,
            Thickness = thickness or 1, Visible = true })
    end
    -- lueur : plusieurs cercles superposes a alpha decroissant (equivalent circulaire du glow elliptique)
    function Canvas.glow(lx, ly, r, color, intensity)
        local layers = {}
        for i = 3, 1, -1 do
            local f = i / 3
            layers[#layers + 1] = newD("Circle", { Position = P(lx, ly), Radius = r * f, Color = color,
                Filled = true, Transparency = (intensity or 60) / 255 * (1.1 - f), Visible = true })
        end
        return layers
    end
    function Canvas.label(lx, ly, str, color, size, center)
        return newD("Text", { Text = str, Position = P(lx, ly), Color = color, Size = size or 13,
            Center = center or false, Outline = false, Visible = true })
    end
    -- rendu d'une courbe de Bezier cubique comme une polyligne (Drawing n'a pas de bezier natif)
    local function bezierSegments(p0, p1, p2, p3, n, color, thickness)
        local prev = p0
        local segs = {}
        for i = 1, n do
            local t = i / n
            local u = 1 - t
            local x = u * u * u * p0.X + 3 * u * u * t * p1.X + 3 * u * t * t * p2.X + t * t * t * p3.X
            local y = u * u * u * p0.Y + 3 * u * u * t * p1.Y + 3 * u * t * t * p2.Y + t * t * t * p3.Y
            local cur = Vector2.new(x, y)
            segs[#segs + 1] = newD("Line", { From = P(prev.X, prev.Y), To = P(cur.X, cur.Y),
                Color = color, Thickness = thickness, Visible = true })
            prev = cur
        end
        return segs
    end

    -- icones vectorielles (meme geometrie que icon() cote C++)
    function Canvas.icon(kind, lx, ly, color)
        if kind == "reticle" then
            Canvas.ring(lx, ly, 5.4, color, 1.4)
            Canvas.line(lx - 8.1, ly, lx - 3.6, ly, color, 1.4)
            Canvas.line(lx + 3.6, ly, lx + 8.1, ly, color, 1.4)
            Canvas.line(lx, ly - 8.1, lx, ly - 3.6, color, 1.4)
            Canvas.line(lx, ly + 3.6, lx, ly + 8.1, color, 1.4)
            Canvas.disk(lx, ly, 1.3, white)
        elseif kind == "eye" then
            bezierSegments(Vector2.new(lx - 7.6, ly), Vector2.new(lx - 3.2, ly - 5.6),
                Vector2.new(lx + 3.2, ly - 5.6), Vector2.new(lx + 7.6, ly), 10, color, 1.3)
            bezierSegments(Vector2.new(lx - 7.6, ly), Vector2.new(lx - 3.2, ly + 5.6),
                Vector2.new(lx + 3.2, ly + 5.6), Vector2.new(lx + 7.6, ly), 10, color, 1.3)
            Canvas.disk(lx, ly, 3, color)
            Canvas.disk(lx, ly, 1.4, ink)
        elseif kind == "sliders" then
            for j = 0, 2 do
                local yy = ly + 4.6 * (j - 1)
                local xx = lx + (j == 1 and 2.6 or -2.6)
                Canvas.line(lx - 6.7, yy, lx + 6.7, yy, color, 1.2)
                Canvas.disk(xx, yy, 2, color)
                Canvas.disk(xx, yy, 0.9, ink)
            end
        elseif kind == "gear" then
            Canvas.ring(lx, ly, 5.6, color, 1.3)
            for k = 0, 7 do
                local ang = k * (math.pi / 4)
                Canvas.disk(lx + math.cos(ang) * 7.4, ly + math.sin(ang) * 7.4, 1.1, color)
            end
            Canvas.disk(lx, ly, 2.1, color)
            Canvas.disk(lx, ly, 1.0, ink)
        end
    end

    --------------------------------------------------------------- entree souris (pas de clic natif sur Drawing)
    local Mouse = { x = 0, y = 0, down = false, pressed = false, released = false }
    UserInputService.InputBegan:Connect(function(input, processed)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            Mouse.down = true
            Mouse.pressed = true
        end
    end)
    UserInputService.InputEnded:Connect(function(input, processed)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            Mouse.down = false
            Mouse.released = true
        end
    end)
    local function hovered(lx, ly, w, h)
        local m = UserInputService:GetMouseLocation()
        Mouse.x, Mouse.y = m.X, m.Y
        return Mouse.x >= WIN.x + lx and Mouse.x <= WIN.x + lx + w
           and Mouse.y >= WIN.y + ly and Mouse.y <= WIN.y + ly + h
    end

    --------------------------------------------------------------- pages / cartes
    local Pages = {}       -- [name] = { tick = function() end }
    local navItems = {}    -- liste ordonnee { name=, icon=, bannerObjs={} }
    local activePage = nil

    local function selectPage(name) activePage = name end

    function UI.addPage(name, iconKind)
        Pages[name] = { widgets = {} }
        table.insert(navItems, { name = name, icon = iconKind })
        if not activePage then activePage = name end
        return Pages[name]
    end

    -- fond general + sidebar, construits une fois
    Canvas.rect(0, 0, WIN.w, WIN.h, bg)
    Canvas.outline(0, 0, WIN.w, WIN.h, edge, 1)
    Canvas.rect(0, 0, 112, WIN.h, panel)
    Canvas.line(112, 0, 112, WIN.h, edge, 1)
    Canvas.label(56, 24, "SD", violet, 20, true)

    local navHit = {}
    for i, item in ipairs(navItems) do
        local yy = 60 + 38 * (i - 1)
        local bannerBg = Canvas.rect(6, yy - 14, 100, 28, violet, 0.82)
        local accentBar = Canvas.rect(6, yy - 14, 3, 28, violet)
        Canvas.icon(item.icon, 26, yy, muted)
        local lbl = Canvas.label(42, yy, item.name, muted, 13, false)
        navHit[item.name] = { y = yy - 14, bannerBg = bannerBg, accentBar = accentBar, label = lbl, iconColor = violet }
    end
    -- pied de sidebar : vrai pseudo local
    Canvas.disk(26, WIN.h - 24, 10, panel)
    Canvas.ring(26, WIN.h - 24, 10, violet, 1.2)
    local footerName = Canvas.label(44, WIN.h - 28, "...", text, 12, false)
    local footerStatus = Canvas.label(44, WIN.h - 14, "En attente", muted, 10, false)

    --------------------------------------------------------------- widgets generiques (ancres sur une carte)
    local function cardHeader(page, colX, iconKind, title, subtitle, getBool, setBool)
        Canvas.rect(colX, 54, COLW, WIN.h - 74, panel)
        Canvas.outline(colX, 54, COLW, WIN.h - 74, edge, 1)
        local bannerBg = Canvas.rect(colX, 54, COLW, 34, Color3.fromRGB(42, 26, 40))
        Canvas.glow(colX + COLW * 0.4, 70, 30, violet, 40)
        Canvas.icon(iconKind, colX + 20, 71, violet)
        Canvas.label(colX + 36, 64, title, text, 13.5, false)
        Canvas.label(colX + 36, 78, subtitle, muted, 10, false)
        if getBool and setBool then
            local onX = colX + COLW - 22
            local track = Canvas.rect(onX - 16, 65, 32, 14, getBool() and violet or edge)
            local knob = Canvas.disk(getBool() and (onX + 8) or (onX - 8), 71, 5, white)
            table.insert(page.widgets, function()
                local hov = hovered(colX + COLW - 40, 56, 40, 30)
                if hov and UI._pressed() then setBool(not getBool()) end
                local st = getBool()
                track.Color = st and violet or edge
                knob.Position = P(st and (onX + 8) or (onX - 8), 71)
            end)
        end
    end

    local rowY = {}
    local function nextRow(colX)
        rowY[colX] = (rowY[colX] or 92) + 29
        return rowY[colX]
    end
    local function resetRows() rowY = {} end

    local function rowBg(colX, y, highlight)
        return Canvas.rect(colX + 5, y - 13, COLW - 10, 26, highlight and Color3.fromRGB(58, 38, 60) or Color3.fromRGB(32, 25, 34))
    end

    local function addToggle(page, colX, label, getFn, setFn)
        local y = nextRow(colX)
        local bg = rowBg(colX, y, getFn())
        local lbl = Canvas.label(colX + 13, y, label, text, 11.6, false)
        local onX = colX + COLW - 23
        local track = Canvas.rect(onX - 14, y - 7, 28, 14, getFn() and violet or edge)
        local knob = Canvas.disk(getFn() and (onX + 7) or (onX - 7), y, 5, white)
        table.insert(page.widgets, function()
            local hov = hovered(colX + 5, y - 13, COLW - 10, 26)
            bg.Color = hov and Color3.fromRGB(58, 38, 60) or Color3.fromRGB(32, 25, 34)
            if hov and UI._pressed() then
                setFn(not getFn())
            end
            local st = getFn()
            track.Color = st and violet or edge
            knob.Position = P(st and (onX + 7) or (onX - 7), y)
        end)
    end

    local function addSlider(page, colX, label, min, max, getFn, setFn, fmt)
        local y = nextRow(colX)
        fmt = fmt or "%d"
        local wantsInt = fmt:find("%%d") ~= nil
        local bg = rowBg(colX, y, false)
        local lbl = Canvas.label(colX + 13, y - 5, label, text, 11.2, false)
        local valLbl = Canvas.label(colX + COLW - 13, y - 5, string.format(fmt, getFn()), muted, 10.5, false)
        local trackX, trackW = colX + 13, COLW - 26
        local trackBg = Canvas.line(trackX, y + 9, trackX + trackW, y + 9, edge, 2)
        local fill = Canvas.line(trackX, y + 9, trackX + trackW * (getFn() - min) / (max - min), y + 9, violet, 2)
        table.insert(page.widgets, function()
            local hov = hovered(colX + 5, y - 13, COLW - 10, 26)
            if hov and UI._pressed() then UI._draggingSlider = { trackX = trackX, trackW = trackW, min = min, max = max, setFn = setFn, wantsInt = wantsInt } end
            if UI._draggingSlider and UI._draggingSlider.setFn == setFn and UI._draggingSlider.wantsInt == wantsInt and not UI._mouseDown() then
                UI._draggingSlider = nil
            end
            local v = getFn()
            valLbl.Text = string.format(fmt, v)
            fill.To = P(trackX + trackW * math.clamp((v - min) / (max - min), 0, 1), y + 9)
        end)
    end

    local function addDropdown(page, colX, label, options, getFn, setFn)
        local y = nextRow(colX)
        local bg = rowBg(colX, y, false)
        Canvas.label(colX + 13, y, label, text, 11.2, false)
        local valLbl = Canvas.label(colX + COLW - 13, y, tostring(getFn()), muted, 10.8, false)
        table.insert(page.widgets, function()
            local hov = hovered(colX + 5, y - 13, COLW - 10, 26)
            if hov and UI._pressed() then
                local cur = getFn()
                local idx = 1
                for i, v in ipairs(options) do if v == cur then idx = i end end
                idx = (idx % #options) + 1
                setFn(options[idx])
            end
            valLbl.Text = tostring(getFn())
        end)
    end

    local function addAction(page, colX, label, onClick)
        local y = nextRow(colX)
        local bg = Canvas.rect(colX + 7, y - 12, COLW - 14, 24, Color3.fromRGB(40, 32, 42))
        local outl = Canvas.outline(colX + 7, y - 12, COLW - 14, 24, edge, 1)
        local lbl = Canvas.label(colX + COLW / 2, y, label, muted, 11.2, true)
        table.insert(page.widgets, function()
            local hov = hovered(colX + 7, y - 12, COLW - 14, 24)
            lbl.Color = hov and violet or muted
            if hov and UI._pressed() then onClick() end
        end)
    end

    local function addInfo(page, colX, label, getText)
        local y = nextRow(colX)
        rowBg(colX, y, false)
        Canvas.label(colX + 13, y, label, text, 11.2, false)
        local valLbl = Canvas.label(colX + COLW - 13, y, getText(), muted, 10.5, false)
        table.insert(page.widgets, function() valLbl.Text = getText() end)
    end

    local function addSection(page, colX, label)
        local y = nextRow(colX) + 2
        Canvas.label(colX + 13, y, label, violet, 11, false)
        rowY[colX] = y + 8
    end

    --------------------------------------------------------------- etat partage du clic (edge-triggered)
    UI._pressedThisTick = false
    function UI._pressed() return UI._pressedThisTick end
    function UI._mouseDown() return Mouse.down end

    --------------------------------------------------------------- boucle de mise a jour
    for _, obj in ipairs(allDrawings) do obj.Visible = false end -- caches tant que le menu n'est pas ouvert

    function UI.tick()
        if not UI.open then return end
        UI._pressedThisTick = Mouse.pressed
        Mouse.pressed = false
        Mouse.released = false

        -- barre laterale : selection + clic
        for _, item in ipairs(navItems) do
            local h = navHit[item.name]
            local hov = hovered(6, h.y, 100, 28)
            local sel = activePage == item.name
            h.bannerBg.Transparency = sel and 0.82 or (hov and 0.9 or 1)
            h.accentBar.Transparency = sel and 0 or 1
            h.label.Color = sel and text or muted
            if hov and UI._pressed() then selectPage(item.name) end
        end
        footerName.Text = (LocalPlayer.Name or "...")
        footerStatus.Text = LocalPlayer.Character and "Connecte" or "En attente"

        if UI._draggingSlider and Mouse.down then
            local d = UI._draggingSlider
            local rel = math.clamp((Mouse.x - WIN.x - d.trackX) / d.trackW, 0, 1)
            local v = d.min + rel * (d.max - d.min)
            if d.wantsInt then v = math.floor(v + 0.5) end
            d.setFn(v)
        end

        for name, page in pairs(Pages) do
            if name == activePage then
                for _, fn in ipairs(page.widgets) do fn() end
            end
        end
        -- visibilite des cartes/pages : chaque page garde ses propres objets dans page.ownObjs
        for name, page in pairs(Pages) do
            local visible = (name == activePage)
            if page.ownObjs then
                for _, obj in ipairs(page.ownObjs) do
                    if typeof(obj) == "table" then
                        for _, o in ipairs(obj) do setVisible(o, visible) end
                    else
                        setVisible(obj, visible)
                    end
                end
            end
        end
    end

    function UI.toggleVisible()
        UI.open = not UI.open
        for _, obj in ipairs(allDrawings) do obj.Visible = UI.open end
        if UI.open then
            for name, page in pairs(Pages) do
                if page.ownObjs then
                    for _, obj in ipairs(page.ownObjs) do
                        if typeof(obj) == "table" then
                            for _, o in ipairs(obj) do setVisible(o, name == activePage) end
                        else
                            setVisible(obj, name == activePage)
                        end
                    end
                end
            end
        end
    end

    --------------------------------------------------------------- API exposee pour construire les pages
    -- Chaque appel ci-dessous track les Drawing crees entre son debut et sa fin pour les rattacher a la page
    -- (permet de cacher/montrer par page malgre un seul pool global d'objets Drawing).
    local function trackPage(page, fn)
        local before = #allDrawings
        fn()
        page.ownObjs = page.ownObjs or {}
        for i = before + 1, #allDrawings do table.insert(page.ownObjs, allDrawings[i]) end
    end

    function UI.card(page, colX, iconKind, title, subtitle, getBool, setBool)
        resetRows()
        trackPage(page, function() cardHeader(page, colX, iconKind, title, subtitle, getBool, setBool) end)
    end
    function UI.toggle(page, colX, label, getFn, setFn) trackPage(page, function() addToggle(page, colX, label, getFn, setFn) end) end
    function UI.slider(page, colX, label, min, max, getFn, setFn, fmt) trackPage(page, function() addSlider(page, colX, label, min, max, getFn, setFn, fmt) end) end
    function UI.dropdown(page, colX, label, options, getFn, setFn) trackPage(page, function() addDropdown(page, colX, label, options, getFn, setFn) end) end
    function UI.action(page, colX, label, onClick) trackPage(page, function() addAction(page, colX, label, onClick) end) end
    function UI.info(page, colX, label, getText) trackPage(page, function() addInfo(page, colX, label, getText) end) end
    function UI.section(page, colX, label) trackPage(page, function() addSection(page, colX, label) end) end
    UI.LEFT, UI.RIGHT = LEFT, RIGHT
end

--============================================================= pages
local pagePlayer  = UI.addPage("Player", "sliders")
local pageCombat  = UI.addPage("Combat", "reticle")
local pageEsp     = UI.addPage("ESP", "eye")
local pageConfig  = UI.addPage("Config", "gear")

-- Player -------------------------------------------------------------------
UI.card(pagePlayer, UI.LEFT, "sliders", "Player", "Vitesse, saut, FOV camera")
UI.toggle(pagePlayer, UI.LEFT, "WalkSpeed", function() return Config.walkEnabled end, function(v) Config.walkEnabled = v end)
UI.slider(pagePlayer, UI.LEFT, "Vitesse", 16, 500, function() return Config.walkSpeed end, function(v) Config.walkSpeed = v end, "%d")
UI.toggle(pagePlayer, UI.LEFT, "JumpPower", function() return Config.jumpEnabled end, function(v) Config.jumpEnabled = v end)
UI.slider(pagePlayer, UI.LEFT, "Puissance", 50, 500, function() return Config.jumpPower end, function(v) Config.jumpPower = v end, "%d")
UI.toggle(pagePlayer, UI.LEFT, "FOV camera", function() return Config.camFovEnabled end, function(v) Config.camFovEnabled = v end)
UI.slider(pagePlayer, UI.LEFT, "FOV", 30, 120, function() return Config.camFov end, function(v) Config.camFov = v end, "%d")
UI.toggle(pagePlayer, UI.LEFT, "Vue 3e personne", function() return Config.thirdPersonEnabled end, function(v) Config.thirdPersonEnabled = v end)
UI.slider(pagePlayer, UI.LEFT, "Distance de zoom", 4, 60, function() return Config.thirdPersonMaxZoom end, function(v) Config.thirdPersonMaxZoom = v end, "%d")

UI.card(pagePlayer, UI.RIGHT, "gear", "Etat", "Diagnostic en direct")
UI.info(pagePlayer, UI.RIGHT, "Joueur", function() return LocalPlayer.Name end)
UI.info(pagePlayer, UI.RIGHT, "Personnage", function() return LocalPlayer.Character and "present" or "absent" end)
UI.info(pagePlayer, UI.RIGHT, "Joueurs en jeu", function() return tostring(#Players:GetPlayers()) end)

-- Combat ---------------------------------------------------------------------
UI.card(pageCombat, UI.LEFT, "reticle", "Aimbot", "Verrouillage camera", function() return Config.aimEnabled end, function(v) Config.aimEnabled = v end)
UI.dropdown(pageCombat, UI.LEFT, "Touche", AIM_KEYS, function() return Config.aimKeyName end, function(v) Config.aimKeyName = v end)
UI.dropdown(pageCombat, UI.LEFT, "Point d'impact", AIM_BONES, function() return Config.aimBone end, function(v) Config.aimBone = v end)
UI.slider(pageCombat, UI.LEFT, "FOV", 50, 1500, function() return Config.aimFov end, function(v) Config.aimFov = v end, "%d px")
UI.slider(pageCombat, UI.LEFT, "Smoothness", 5, 90, function() return math.floor(Config.aimSmooth * 100) end, function(v) Config.aimSmooth = v / 100 end, "%d%%")
UI.toggle(pageCombat, UI.LEFT, "Cercle FOV", function() return Config.aimShowFov end, function(v) Config.aimShowFov = v end)
UI.section(pageCombat, UI.LEFT, "Divers")
UI.toggle(pageCombat, UI.LEFT, "Instant lock + tir", function() return Config.autoLockEnabled end, function(v) Config.autoLockEnabled = v end)
UI.slider(pageCombat, UI.LEFT, "Cooldown", 100, 3000, function() return math.floor(Config.autoShotCooldown * 1000) end, function(v) Config.autoShotCooldown = v / 1000 end, "%d ms")
UI.toggle(pageCombat, UI.LEFT, "Spinbot", function() return Config.spinEnabled end, function(v) Config.spinEnabled = v end)
UI.slider(pageCombat, UI.LEFT, "Vitesse rotation", 60, 3000, function() return Config.spinSpeed end, function(v) Config.spinSpeed = v end, "%d deg/s")
UI.toggle(pageCombat, UI.LEFT, "Balles traversantes", function() return Config.wallbangEnabled end, function(v) Config.wallbangEnabled = v end)

UI.card(pageCombat, UI.RIGHT, "gear", "Silent Aim", "Snap camera au tir", function() return Config.silentEnabled end, function(v) Config.silentEnabled = v end)
UI.dropdown(pageCombat, UI.RIGHT, "Touche de tir", AIM_KEYS, function() return Config.silentKeyName end, function(v) Config.silentKeyName = v end)
UI.slider(pageCombat, UI.RIGHT, "FOV silent", 50, 1500, function() return Config.silentFov end, function(v) Config.silentFov = v end, "%d px")
UI.slider(pageCombat, UI.RIGHT, "Maintien camera", 1, 10, function() return Config.silentHoldFrames end, function(v) Config.silentHoldFrames = v end, "%d frames")

-- ESP --------------------------------------------------------------------
UI.card(pageEsp, UI.LEFT, "eye", "ESP", "Visibilite des joueurs", function() return Config.espEnabled end, function(v) Config.espEnabled = v end)
UI.toggle(pageEsp, UI.LEFT, "Boxes", function() return Config.espBoxes end, function(v) Config.espBoxes = v end)
UI.toggle(pageEsp, UI.LEFT, "Barre de vie", function() return Config.espHealth end, function(v) Config.espHealth = v end)
UI.toggle(pageEsp, UI.LEFT, "Noms", function() return Config.espNames end, function(v) Config.espNames = v end)
UI.toggle(pageEsp, UI.LEFT, "Ignorer mon equipe", function() return Config.espTeam end, function(v) Config.espTeam = v end)
UI.slider(pageEsp, UI.LEFT, "Distance max", 100, 10000, function() return Config.espDist end, function(v) Config.espDist = v end, "%d")

UI.card(pageEsp, UI.RIGHT, "gear", "Chams / Fluo", "Highlight natif", function() return Config.chamsEnabled end, function(v) Config.chamsEnabled = v end)
UI.slider(pageEsp, UI.RIGHT, "Transparence chams", 0, 100, function() return math.floor(Config.chamsFillTransparency * 100) end, function(v) Config.chamsFillTransparency = v / 100 end, "%d%%")
UI.toggle(pageEsp, UI.RIGHT, "Perso fluo (local)", function() return Config.localFluoEnabled end, function(v) Config.localFluoEnabled = v end)
UI.slider(pageEsp, UI.RIGHT, "Transparence fluo", 0, 90, function() return Config.localFluoTransparency end, function(v) Config.localFluoTransparency = v end, "%d%%")

-- Config -----------------------------------------------------------------
local s_cfgActive = "aucun"
UI.card(pageConfig, UI.LEFT, "gear", "Config", "Creer un profil de reglages")
UI.action(pageConfig, UI.LEFT, "Creer / enregistrer (reglages actuels)", function()
    local name = "profil_" .. tostring(math.floor(tick()))
    cfgSave(name)
    s_cfgActive = name
end)
UI.info(pageConfig, UI.LEFT, "Profil actif", function() return s_cfgActive end)
if not HAS_FILES then
    UI.info(pageConfig, UI.LEFT, "Fichiers", function() return "indisponibles sur cet executeur" end)
end

UI.card(pageConfig, UI.RIGHT, "gear", "Profils enregistres", "Cliquer pour charger / supprimer")
-- Limite connue : cette liste est figee au chargement du script (les Drawing sont crees une fois,
-- pas de reconstruction dynamique) ; un profil cree pendant la session apparait apres un rechargement.
local existingProfiles = cfgList()
if #existingProfiles == 0 then
    UI.info(pageConfig, UI.RIGHT, "Profils", function() return "aucun pour l'instant" end)
else
    for _, pname in ipairs(existingProfiles) do
        UI.action(pageConfig, UI.RIGHT, "Charger : " .. pname, function()
            if cfgLoad(pname) then s_cfgActive = pname end
        end)
        UI.action(pageConfig, UI.RIGHT, "Supprimer : " .. pname, function()
            cfgDelete(pname)
        end)
    end
end

--============================================================= toggle du menu
UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.Home then UI.toggleVisible() end
end)
RunService.RenderStepped:Connect(function() UI.tick() end)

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

print("[SNIPER DUELS] script interne charge — HOME pour ouvrir le menu.")
