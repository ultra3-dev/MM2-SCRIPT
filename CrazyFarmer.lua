--[[
=====================================================================
                      CRAZY FARMER  v4.0.0
=====================================================================

  INSTALACION:  StarterPlayer > StarterPlayerScripts > LocalScript
  (un solo script, no necesita nada más)

  NOVEDADES v4
  - Elige monedas por RUTA REAL (no por linea recta) y prefiere los
    RACIMOS: va donde hay mas monedas juntas. Descarta las inalcanzables
    y las de su misma zona (ya no se queda atascado en el mismo sitio).
  - Calcula la SIGUIENTE moneda mientras llega a la actual: al recoger
    una sigue sin dar vueltas ni frenar.
  - Barrido con el cuerpo entero (Blockcast): detecta vallas, barrotes y
    paredes largas que un rayo fino no veia. Sin camino verificado no
    camina recto.
  - Patrulla inteligente: recuerda donde hay/hubo monedas y va a los
    sitios con mas racimo que llevan mas tiempo sin visitarse.
  - Evasion de paredes mas suave: con ruta confia en la ruta.

  NOVEDADES v3 (hecha con el reporte real de tu juego)
  - Moneda real detectada: "Coin_Server" (dentro de CoinContainer).
    Viene preconfigurada. Antes contaba Coin_Server + CoinVisual +
    MeshPart como 3 monedas distintas; ahora es UNA sola.
  - Anti-paredes: rayos de proximidad que hacen que se DESLICE por la
    pared en vez de empujarla, y se aparta de las esquinas.
  - Vigilantes: si una ruta no avanza, si una moneda tarda demasiado o si
    la distancia no mejora, se descarta y sigue con otra.
  - Detecta teletransportes (inicio de ronda / mapa nuevo) y reinicia la
    ruta sola.
  - Al llegar a la meta se pausa y SE REANUDA solo en la ronda nueva.
  - Ruta con mas margen (AgentRadius 2.5) y sin desvios laterales.

  NOVEDADES RESPECTO A v1.5
  - Movimiento continuo: NUNCA se queda parado. Si no hay monedas
    patrulla el mapa (primero los sitios donde ya recogió monedas,
    luego puntos aleatorios).
  - Se mueve con Humanoid:Move() cada frame (más fiable que MoveTo,
    no se corta a los 8 segundos ni se frena en cada waypoint).
  - Comportamiento humano: curvas suaves, ligera oscilación, saltos
    ocasionales, elige entre las monedas más cercanas (no siempre la
    primera), cambia de objetivo si aparece otra mucho más cerca.
  - Si no hay ruta, camina directo en vez de descartar la moneda.
  - Detección nueva por puntuación: palabras exactas (no confunde
    "Starter" con "star"), padres/carpetas, tags, atributos,
    TouchInterest / ProximityPrompt, tamaño y colisión.
  - Botón "Detectar" que te dice qué encontró y qué nombres
    sospechosos hay cerca. Campo "Nombre de moneda" para forzarlo.
  - Anti-atascos por niveles (salto, paso lateral, nueva ruta,
    descartar), protección contra bordes/vacío.
  - GUI móvil: burbuja flotante, botones grandes, con scroll.
=====================================================================
]]

--======================================================
-- SERVICIOS
--======================================================

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local PathfindingService = game:GetService("PathfindingService")
local UserInputService = game:GetService("UserInputService")
local CollectionService = game:GetService("CollectionService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

-- Si ejecutas el script dos veces, limpia la copia anterior.
if _G.__CrazyFarmerCleanup then
    pcall(_G.__CrazyFarmerCleanup)
end

--======================================================
-- CONFIGURACION
--======================================================

local CONFIG = {
    Version = "4.0.0",

    Goal = 50,           -- 0 = infinito
    ScanRadius = 0,      -- 0 = todo el mapa
    WalkSpeed = 0,       -- 0 = no tocar la velocidad del juego
    CustomName = "Coin_Server", -- nombre exacto de la moneda (vacio = deteccion automatica)
    CustomNameLower = "coin_server",

    Jump = true,         -- saltar obstaculos
    Humanize = true,     -- comportamiento humano
    Roam = true,         -- patrullar si no hay monedas

    BrainInterval = 0.08,
    ScanInterval = 0.30,
    RetargetInterval = 1.2,

    AgentRadius = 2.5,
    AgentHeight = 5,
    AgentCanJump = true,
    AgentMaxSlope = 45,

    WaypointRadius = 2.4,
    CollectDistance = 14,
    MinScore = 5,
    MaxCoinSize = 20,

    PlanCandidates = 6,   -- monedas que evalua por ruta real
    ClusterWeight = 4.5,  -- cuanto prefiere los racimos (studs por moneda vecina)
}

--======================================================
-- TABLAS PRINCIPALES (se declaran antes de usarlas)
--======================================================

local Names, Blacklist, Index, Farm, Nav, UI = {}, {}, {}, {}, {}, {}

local function flatDist(a, b)
    local dx, dz = a.X - b.X, a.Z - b.Z
    return math.sqrt(dx * dx + dz * dz)
end

local function validVec(v)
    return typeof(v) == "Vector3" and v.X == v.X and v.Y == v.Y and v.Z == v.Z
end

--======================================================
-- PALABRAS CLAVE
--======================================================

-- FUERTES: con una sola coincidencia basta.
local STRONG_LIST = {
    "coin", "money", "cash", "gold", "token", "gem", "crystal",
    "collectible", "collect", "pickup", "reward", "dollar", "currency",
    "diamond", "treasure", "shard", "snowflake", "loot", "moneybag",
    "cashdrop", "ruby", "emerald", "gift", "candy", "bill",
}

-- DEBILES: solo cuentan si el objeto es interactivo
-- (TouchInterest / ProximityPrompt / ClickDetector).
local WEAK_LIST = {
    "snow", "star", "egg", "seed", "carrot", "corn", "wheat", "harvest",
    "crop", "apple", "pumpkin", "potato", "tomato", "berry", "fruit",
    "ticket", "medal", "orb", "drop", "ornament", "present",
}

-- Palabras que, pegadas a otra (goldcoin, coinpart), siguen contando.
local PREFIX_OK = {
    "coin", "money", "token", "treasure", "diamond", "crystal",
    "pickup", "collectible", "currency", "reward", "snowflake",
}

-- Nombres que NUNCA son monedas (coincidencia exacta de palabra).
local EXCLUDE_EXACT_LIST = {
    "ui", "gui", "npc", "sign", "door", "wall", "floor", "base", "tree",
    "bush", "fence", "bank", "sell", "button", "board", "stand", "icon",
    "label", "text", "display", "house", "barn", "machine", "spawner",
    "spawn", "spawns", "baseplate", "road", "path", "bridge", "grass",
}

-- Nombres que contienen estas palabras tampoco lo son.
local EXCLUDE_SUB_LIST = {
    "spawn", "shop", "kill", "lava", "damage", "trap", "spike",
    "teleport", "portal", "platform", "deposit", "decor", "particle",
    "trail", "tractor", "cashier",
}

local function toSet(list)
    local set = {}
    for _, v in ipairs(list) do
        set[v] = true
    end
    return set
end

local STRONG_SET = toSet(STRONG_LIST)
local WEAK_SET = toSet(WEAK_LIST)
local EXCLUDE_EXACT = toSet(EXCLUDE_EXACT_LIST)

--======================================================
-- ANALISIS DE NOMBRES
--======================================================

Names.cache = {}

-- "GoldCoin_2" -> {"gold", "coin"}
function Names.tokenize(name)
    local spaced = string.gsub(name, "(%l)(%u)", "%1 %2")
    spaced = string.gsub(spaced, "(%u)(%u%l)", "%1 %2")
    spaced = string.lower(spaced)

    local tokens = {}
    for word in string.gmatch(spaced, "%a+") do
        tokens[#tokens + 1] = word
    end
    return tokens
end

local function matchToken(token)
    if STRONG_SET[token] then
        return 2
    end

    local base = nil
    if string.sub(token, -1) == "s" then
        base = string.sub(token, 1, -2)
    end

    if base and STRONG_SET[base] then
        return 2
    end

    if WEAK_SET[token] or (base and WEAK_SET[base]) then
        return 1
    end

    if #token >= 6 then
        for _, kw in ipairs(PREFIX_OK) do
            if string.sub(token, 1, #kw) == kw
                or string.sub(token, -#kw) == kw then
                return 2
            end
        end
    end

    return 0
end

local function isExcludedToken(token)
    if EXCLUDE_EXACT[token] then
        return true
    end

    for _, sub in ipairs(EXCLUDE_SUB_LIST) do
        if string.find(token, sub, 1, true) then
            return true
        end
    end

    return false
end

-- Devuelve: fuerza (0 nada, 1 debil, 2 fuerte), excluido (bool)
function Names.strength(name)
    local cached = Names.cache[name]
    if cached then
        return cached[1], cached[2]
    end

    local best, excluded = 0, false

    for _, token in ipairs(Names.tokenize(name)) do
        if isExcludedToken(token) then
            excluded = true
        end

        local s = matchToken(token)
        if s > best then
            best = s
        end
    end

    Names.cache[name] = { best, excluded }
    return best, excluded
end

--======================================================
-- LISTA NEGRA (temporal, nunca permanente)
--======================================================

Blacklist.untilTime = setmetatable({}, { __mode = "k" })
Blacklist.fails = setmetatable({}, { __mode = "k" })

function Blacklist.is(unit, now)
    local t = Blacklist.untilTime[unit]
    return t ~= nil and now < t
end

function Blacklist.add(unit, seconds)
    Blacklist.untilTime[unit] = os.clock() + seconds
end

function Blacklist.fail(unit)
    local n = (Blacklist.fails[unit] or 0) + 1
    Blacklist.fails[unit] = n
    Blacklist.add(unit, math.min(12 * n, 90))
end

function Blacklist.clear()
    Blacklist.untilTime = setmetatable({}, { __mode = "k" })
    Blacklist.fails = setmetatable({}, { __mode = "k" })
end

--======================================================
-- INDICE DE MONEDAS
--======================================================

Index.units = {}
Index.count = 0
Index.buildToken = 0
Index.building = false

function Index.isInteractive(part)
    return part:FindFirstChildOfClass("TouchInterest") ~= nil
        or part:FindFirstChildOfClass("ProximityPrompt") ~= nil
        or part:FindFirstChildOfClass("ClickDetector") ~= nil
end

function Index.hasCoinTag(part)
    local okTags, tags = pcall(CollectionService.GetTags, CollectionService, part)
    if okTags then
        for _, tag in ipairs(tags) do
            if (Names.strength(tag)) > 0 then
                return true
            end
        end
    end

    local okAttr, attrs = pcall(part.GetAttributes, part)
    if okAttr then
        for key in pairs(attrs) do
            if (Names.strength(key)) == 2 then
                return true
            end
        end
    end

    return false
end

-- Devuelve la "unidad" que se debe recoger (pieza o modelo pequeño),
-- o nil si la pieza no parece una moneda.
function Index.evaluate(part)
    if part:IsA("Terrain") then
        return nil
    end

    local size = part.Size
    local maxDim = math.max(size.X, size.Y, size.Z)

    if maxDim > CONFIG.MaxCoinSize then
        return nil
    end

    local selfStrength, selfExcluded = Names.strength(part.Name)
    if selfExcluded and CONFIG.CustomNameLower == "" then
        return nil
    end

    local matchObj, strength, level = nil, 0, 0
    local custom = CONFIG.CustomNameLower

    if custom ~= "" then
        -- Modo manual: solo cuenta el nombre que escribió el usuario.
        local cur, depth = part, 0
        while cur and cur ~= workspace and depth <= 3 do
            if string.find(string.lower(cur.Name), custom, 1, true) then
                matchObj = cur
                break
            end
            cur = cur.Parent
            depth = depth + 1
        end

        if not matchObj then
            return nil
        end

        strength, level = 2, depth
    else
        if selfStrength > 0 then
            matchObj, strength, level = part, selfStrength, 0
        else
            local cur, depth = part.Parent, 1

            while cur and cur ~= workspace and depth <= 3 do
                local s, ex = Names.strength(cur.Name)

                if ex then
                    break
                end

                if s > 0 then
                    matchObj, strength, level = cur, s, depth
                    break
                end

                cur = cur.Parent
                depth = depth + 1
            end
        end

        if not matchObj and maxDim <= 8 and Index.isInteractive(part) then
            if Index.hasCoinTag(part) then
                matchObj, strength, level = part, 2, 0
            end
        end
    end

    if not matchObj then
        return nil
    end

    local interactive = Index.isInteractive(part)

    -- Las palabras debiles exigen que el objeto sea interactivo.
    if custom == "" and strength == 1 and not interactive then
        return nil
    end

    local score
    if strength == 2 then
        score = (level == 0) and 7 or 5
    else
        score = (level == 0) and 4 or 2
    end

    if interactive then
        score = score + 2
    end

    if maxDim <= 6 then
        score = score + 1
    elseif maxDim > 12 then
        score = score - 3
    end

    if not part.CanCollide then
        score = score + 1
    end

    if custom ~= "" then
        score = 10
    end

    if score < CONFIG.MinScore then
        return nil
    end

    -- Descartar jugadores y NPCs.
    local ownerModel = part:FindFirstAncestorOfClass("Model")
    if ownerModel and ownerModel:FindFirstChildOfClass("Humanoid") then
        return nil
    end

    local function smallModel(m)
        if not m:IsA("Model") or m:FindFirstChildOfClass("Humanoid") then
            return false
        end

        local ok, ext = pcall(function()
            return m:GetExtentsSize()
        end)

        return ok and math.max(ext.X, ext.Y, ext.Z) <= 16
    end

    local function nameMatches(obj)
        if custom ~= "" then
            return string.find(string.lower(obj.Name), custom, 1, true) ~= nil
        end

        local s, ex = Names.strength(obj.Name)
        return s > 0 and not ex
    end

    -- La unidad es la pieza/modelo que coincide por nombre...
    local unit = part

    if matchObj:IsA("BasePart") or smallModel(matchObj) then
        unit = matchObj
    end

    -- ...y subimos hasta la "raiz" de la moneda (Coin_Server > CoinVisual >
    -- MeshPart cuenta como UNA moneda, no como tres).
    for _ = 1, 4 do
        local p = unit.Parent

        if not p or p == workspace then
            break
        end

        if (p:IsA("BasePart") or smallModel(p)) and nameMatches(p) then
            unit = p
        else
            break
        end
    end

    return unit
end

function Index.positionOf(unit, info)
    local pos

    if info.isModel then
        local ok, cf = pcall(unit.GetPivot, unit)
        if ok then
            pos = cf.Position
        end
    else
        pos = info.main.Position
    end

    if validVec(pos) then
        info.pos = pos
        return pos
    end

    return nil
end

function Index.isAvailable(info)
    local main = info.main

    if not main.Parent then
        return false
    end

    -- Si el juego oculta la moneda al recogerla (Transparency alta).
    if info.baseTransparency < 0.95 and main.Transparency >= 0.95 then
        return false
    end

    return true
end

function Index.registerPart(part)
    if not part.Parent or not part:IsDescendantOf(workspace) then
        return
    end

    local unit = Index.evaluate(part)

    if not unit or Index.units[unit] then
        return
    end

    local main = unit:IsA("BasePart") and unit or part

    local info = {
        main = main,
        isModel = unit:IsA("Model"),
        name = unit.Name,
        baseTransparency = main.Transparency,
        pos = main.Position,
    }

    if not Index.positionOf(unit, info) then
        return
    end

    Index.units[unit] = info
    Index.count = Index.count + 1

    if Farm.paused then
        Farm.pausedAdds = (Farm.pausedAdds or 0) + 1
    end

    Farm.noteSpot(info.pos)
end

function Index.remove(unit)
    if Index.units[unit] then
        Index.units[unit] = nil
        Index.count = Index.count - 1
    end
end

function Index.onRemoving(obj)
    local info = Index.units[obj]

    if info then
        Index.remove(obj)
        Farm.onCoinGone(obj, info, info.pos)
    end
end

function Index.onAdded(obj)
    if obj:IsA("BasePart") then
        task.delay(0.4, function()
            pcall(Index.registerPart, obj)
        end)
    end
end

-- Indexa todo Workspace por tandas para no congelar el juego.
function Index.rebuild()
    Index.units = {}
    Index.count = 0
    Index.buildToken = Index.buildToken + 1

    local token = Index.buildToken
    Index.building = true

    task.spawn(function()
        local ok, descendants = pcall(function()
            return workspace:GetDescendants()
        end)

        if not ok then
            Index.building = false
            return
        end

        for i = 1, #descendants do
            if token ~= Index.buildToken then
                return
            end

            local obj = descendants[i]

            if obj:IsA("BasePart") then
                pcall(Index.registerPart, obj)
            end

            if i % 300 == 0 then
                task.wait()
            end
        end

        if token == Index.buildToken then
            Index.building = false
        end
    end)
end

-- Devuelve hasta 3 mejores candidatas ordenadas por coste.
function Index.findBest(excludeUnit)
    local root = Farm.root
    local result, blacklisted = {}, 0

    if not root then
        return result, blacklisted
    end

    local origin = root.Position
    local radius = CONFIG.ScanRadius
    local now = os.clock()

    for unit, info in pairs(Index.units) do
        if not unit.Parent then
            Index.remove(unit)
        elseif Index.isAvailable(info) and unit ~= excludeUnit then
            if Blacklist.is(unit, now) then
                blacklisted = blacklisted + 1
            else
                local pos = Index.positionOf(unit, info)

                if pos then
                    local dx, dy, dz = pos.X - origin.X, pos.Y - origin.Y, pos.Z - origin.Z
                    local flat = math.sqrt(dx * dx + dz * dz)
                    local dist3 = math.sqrt(flat * flat + dy * dy)

                    if radius <= 0 or dist3 <= radius then
                        local cost = flat + math.abs(dy) * 1.6

                        if #result < 3 or cost < result[#result].cost then
                            result[#result + 1] = { unit = unit, info = info, cost = cost }

                            table.sort(result, function(a, b)
                                return a.cost < b.cost
                            end)

                            if #result > 3 then
                                result[#result] = nil
                            end
                        end
                    end
                end
            end
        end
    end

    return result, blacklisted
end

-- Ordena las monedas disponibles por coste = distancia - bonus de racimo.
-- Devuelve (lista, cantidad en lista negra). Cada item: unit, info, flat, cost, density.
function Index.rank(limit, exclude, origin)
    local root = Farm.root
    local list, blacklisted = {}, 0

    if not root then
        return list, blacklisted
    end

    origin = origin or root.Position

    local radius = CONFIG.ScanRadius
    local now = os.clock()

    for unit, info in pairs(Index.units) do
        if not unit.Parent then
            Index.remove(unit)
        elseif unit ~= exclude and Index.isAvailable(info) then
            if Blacklist.is(unit, now) then
                blacklisted = blacklisted + 1
            else
                local pos = Index.positionOf(unit, info)

                if pos then
                    local dx, dy, dz = pos.X - origin.X, pos.Y - origin.Y, pos.Z - origin.Z
                    local flat = math.sqrt(dx * dx + dz * dz)
                    local dist3 = math.sqrt(flat * flat + dy * dy)

                    if radius <= 0 or dist3 <= radius then
                        list[#list + 1] = {
                            unit = unit,
                            info = info,
                            flat = flat,
                            base = flat + math.abs(dy) * 1.6,
                        }
                    end
                end
            end
        end
    end

    -- Densidad con rejilla espacial (rapido aunque haya cientos de monedas).
    local cell = 22
    local grid = {}

    for _, c in ipairs(list) do
        local p = c.info.pos
        c.cx = math.floor(p.X / cell)
        c.cz = math.floor(p.Z / cell)

        local key = (c.cx + 4096) * 8192 + (c.cz + 4096)
        local bucket = grid[key]

        if not bucket then
            bucket = {}
            grid[key] = bucket
        end

        bucket[#bucket + 1] = c
    end

    for _, c in ipairs(list) do
        local n = 0

        for ox = -1, 1 do
            for oz = -1, 1 do
                local bucket = grid[(c.cx + ox + 4096) * 8192 + (c.cz + oz + 4096)]

                if bucket then
                    for _, o in ipairs(bucket) do
                        if o ~= c and flatDist(o.info.pos, c.info.pos) <= cell then
                            n = n + 1
                        end
                    end
                end
            end
        end

        c.density = n
        c.cost = c.base - CONFIG.ClusterWeight * math.min(n, 8)
    end

    table.sort(list, function(a, b)
        return a.cost < b.cost
    end)

    while #list > limit do
        list[#list] = nil
    end

    return list, blacklisted
end

-- Diagnostico para el boton "Detectar".
function Index.diagnose(callback)
    task.spawn(function()
        local root = Farm.root
        local origin = root and root.Position

        local detected, detectedOrder = {}, {}
        local suspects, suspectOrder = {}, {}
        local total = 0

        local ok, descendants = pcall(function()
            return workspace:GetDescendants()
        end)

        if not ok then
            callback("No pude leer Workspace.")
            return
        end

        for i = 1, #descendants do
            local obj = descendants[i]

            if obj:IsA("BasePart") then
                local okEval, unit = pcall(Index.evaluate, obj)

                if okEval and unit then
                    total = total + 1
                    local n = unit.Name

                    if not detected[n] then
                        detected[n] = 0
                        detectedOrder[#detectedOrder + 1] = n
                    end

                    detected[n] = detected[n] + 1
                elseif origin and obj.Parent then
                    local size = obj.Size
                    local maxDim = math.max(size.X, size.Y, size.Z)

                    if maxDim <= 8
                        and (obj.Position - origin).Magnitude <= 90
                        and Index.isInteractive(obj)
                        and not obj.CanCollide then

                        local _, excluded = Names.strength(obj.Name)
                        local model = obj:FindFirstAncestorOfClass("Model")
                        local isChar = model and model:FindFirstChildOfClass("Humanoid")

                        if not excluded and not isChar then
                            local n = obj.Name

                            if not suspects[n] then
                                suspects[n] = 0
                                suspectOrder[#suspectOrder + 1] = n
                            end

                            suspects[n] = suspects[n] + 1
                        end
                    end
                end
            end

            if i % 400 == 0 then
                task.wait()
            end
        end

        local function summarize(map, order)
            table.sort(order, function(a, b)
                return map[a] > map[b]
            end)

            local parts = {}
            for i = 1, math.min(5, #order) do
                parts[#parts + 1] = order[i] .. " x" .. map[order[i]]
            end

            return table.concat(parts, ", ")
        end

        local lines = {}

        if total > 0 then
            lines[#lines + 1] = "Detectadas (" .. total .. "): " .. summarize(detected, detectedOrder)
        else
            lines[#lines + 1] = "No detecté ninguna moneda."
        end

        if #suspectOrder > 0 then
            lines[#lines + 1] = "Tocables cerca: " .. summarize(suspects, suspectOrder)
            lines[#lines + 1] = "Si una es tu moneda, escribe su nombre en 'Nombre de moneda'."
        elseif total == 0 then
            lines[#lines + 1] = "Acércate a una moneda y pulsa Detectar otra vez."
        end

        callback(table.concat(lines, "\n"))
    end)
end


--======================================================
-- ESTADO DEL FARM
--======================================================

Farm.enabled = false
Farm.dead = true
Farm.coins = 0
Farm.status = "Inactivo"
Farm.conns = {}
Farm.session = 0
Farm.spots = {}
Farm.spotCells = {}
Farm.uiTimer = 0
Farm.brainAcc = 0
Farm.visitTimer = 0
Farm.speedChanged = false
Farm.originalSpeed = 16
Farm.paused = false
Farm.pausedAdds = 0

function Farm.setStatus(text)
    Farm.status = text
end

function Farm.isAlive()
    local hum, root = Farm.humanoid, Farm.root

    return hum ~= nil
        and root ~= nil
        and hum.Parent ~= nil
        and root.Parent ~= nil
        and hum.Health > 0
        and not Farm.dead
end

-- Puntos donde HAY o HUBO monedas (para patrullar a los mejores sitios).
function Farm.noteSpot(pos)
    local key = math.floor(pos.X / 8) .. ":" .. math.floor(pos.Z / 8)

    if Farm.spotCells[key] or #Farm.spots >= 400 then
        return
    end

    Farm.spotCells[key] = true

    local spot = { pos = pos, t = -1000, n = 0 }

    for _, other in ipairs(Farm.spots) do
        if flatDist(other.pos, pos) <= 30 then
            other.n = other.n + 1
            spot.n = spot.n + 1
        end
    end

    Farm.spots[#Farm.spots + 1] = spot
end

function Farm.clearSpots()
    Farm.spots = {}
    Farm.spotCells = {}
end

-- Meta alcanzada: quedarse quieto y reanudar en la ronda nueva.
function Farm.pause()
    Farm.paused = true
    Farm.pausedAdds = 0

    Nav.clearTarget()
    Nav.idle = true
    Nav.goal = nil

    Farm.setStatus("Meta alcanzada · esperando nueva ronda")

    if Farm.humanoid and Farm.humanoid.Parent then
        pcall(function()
            Farm.humanoid:Move(Vector3.zero, false)
        end)
    end

    Farm.refreshUI(true)
end

function Farm.resume()
    Farm.paused = false
    Farm.pausedAdds = 0
    Farm.coins = 0

    Farm.clearSpots()
    Blacklist.clear()
    Nav.fullReset()

    -- Las monedas ya indexadas siguen siendo validas: registrar sus puntos.
    for _, info in pairs(Index.units) do
        Farm.noteSpot(info.pos)
    end

    Farm.setStatus("Buscando")
    Farm.refreshUI(true)
end

--======================================================
-- NAVEGACION: ESTADO
--======================================================

Nav.pathToken = 0
Nav.planToken = 0
Nav.roamToken = 0
Nav.blockedConn = nil
Nav.lastJump = 0

function Nav.resetRoute()
    Nav.pathToken = Nav.pathToken + 1
    Nav.computing = false
    Nav.waypoints = nil
    Nav.wpIndex = 1
    Nav.needRepath = false

    if Nav.blockedConn then
        pcall(function()
            Nav.blockedConn:Disconnect()
        end)
        Nav.blockedConn = nil
    end
end

function Nav.invalidatePlans()
    Nav.planToken = Nav.planToken + 1
    Nav.roamToken = Nav.roamToken + 1
    Nav.planning = false
    Nav.roamPlanning = false
    Nav.nextPlan = nil
end

function Nav.fullReset()
    Nav.resetRoute()
    Nav.invalidatePlans()

    Nav.target = nil
    Nav.info = nil
    Nav.phase = "none"       -- none | path | direct | orbit | wander
    Nav.goal = nil
    Nav.idle = false
    Nav.needSelect = true

    Nav.wobble = math.random() * 10
    Nav.sideDir = nil
    Nav.sideUntil = 0
    Nav.slideNormal = nil
    Nav.slideUntil = 0
    Nav.bias = nil
    Nav.biasUntil = 0

    Nav.scanTimer = 0
    Nav.lastObstacleCheck = 0
    Nav.stuckTimer = 0
    Nav.stuckAccum = 0
    Nav.stuckLevel = 0
    Nav.travel = 0
    Nav.lastSamplePos = nil
    Nav.nextRandomJump = os.clock() + 6 + math.random() * 10

    Nav.targetSince = 0
    Nav.lastPrefetch = -10
    Nav.lastSweep = 0
    Nav.lastOpportunity = 0
    Nav.sweepFails = 0
    Nav.replans = 0
    Nav.lastWpIndex = 0
    Nav.wpSince = 0
    Nav.edgeHits = 0
    Nav.watchPhase = nil
    Nav.bestDist = 0
    Nav.bestTime = 0
    Nav.lastBlClear = -10

    Nav.roamDest = nil
    Nav.wanderUntil = 0
    Nav.busySince = nil
    Nav.lastTickPos = nil

    Nav.orbitStart = 0
    Nav.orbitAxis = Vector3.new(1, 0, 0)
    Nav.orbitSign = 1
    Nav.orbitJumped = false

    local root = Farm.root

    if root then
        local look = root.CFrame.LookVector
        local flat = Vector3.new(look.X, 0, look.Z)

        if flat.Magnitude > 0.1 then
            Nav.dir = flat.Unit
        else
            Nav.dir = Vector3.new(0, 0, -1)
        end
    else
        Nav.dir = Vector3.new(0, 0, -1)
    end
end

Nav.fullReset()

function Nav.clearTarget()
    Nav.target = nil
    Nav.info = nil
    Nav.resetRoute()
    Nav.phase = "none"
    Nav.goal = nil
end

--======================================================
-- NAVEGACION: UTILIDADES (raycast, saltos, barridos)
--======================================================

local function rayParams(extra)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude

    local list = {}

    if Farm.character then
        list[#list + 1] = Farm.character
    end

    for _, other in ipairs(Players:GetPlayers()) do
        if other ~= player and other.Character then
            list[#list + 1] = other.Character
        end
    end

    if extra then
        for _, e in ipairs(extra) do
            list[#list + 1] = e
        end
    end

    params.FilterDescendantsInstances = list
    params.IgnoreWater = true

    pcall(function()
        params.RespectCanCollide = true
    end)

    return params
end

local function groundYAt(pos, params)
    local hit = workspace:Raycast(
        pos + Vector3.new(0, 3, 0),
        Vector3.new(0, -16, 0),
        params
    )

    if hit then
        return hit.Position.Y
    end

    return pos.Y - 3
end

function Nav.jump()
    if not CONFIG.Jump or not Farm.isAlive() then
        return
    end

    local now = os.clock()

    if now - Nav.lastJump < 0.55 then
        return
    end

    local state = Farm.humanoid:GetState()

    if state == Enum.HumanoidStateType.Jumping
        or state == Enum.HumanoidStateType.Freefall then
        return
    end

    Nav.lastJump = now
    Farm.humanoid.Jump = true
end

function Nav.sidestep(duration)
    local d = Nav.dir
    local sign = (math.random() < 0.5) and 1 or -1
    local perp = Vector3.new(-d.Z, 0, d.X) * sign
    local side = perp + d * -0.35

    if side.Magnitude < 0.1 then
        side = perp
    end

    Nav.sideDir = side.Unit
    Nav.sideUntil = os.clock() + duration
end

-- Distancia que se puede avanzar con el cuerpo ENTERO (caja del tamaño del
-- personaje). Detecta vallas, barrotes y paredes largas que un rayo fino no ve.
function Nav.sweepDistance(from, dir, maxDist, ignore)
    local params = rayParams({ ignore })
    local gy = groundYAt(from, params)
    local vec = dir * maxDist

    local ok, hit = pcall(function()
        return workspace:Blockcast(
            CFrame.new(from.X, gy + 2.5, from.Z),
            Vector3.new(2.6, 4, 2.6),
            vec,
            params
        )
    end)

    if ok then
        if hit then
            return hit.Distance
        end

        return maxDist
    end

    -- Plan B si Blockcast no existe: dos rayos.
    local best = maxDist

    for _, h in ipairs({ 1, 3.5 }) do
        local r = workspace:Raycast(Vector3.new(from.X, gy + h, from.Z), vec, params)

        if r and r.Distance < best then
            best = r.Distance
        end
    end

    return best
end

-- Camino directo: cuerpo libre de obstaculos y suelo continuo (sin huecos).
function Nav.sweepClear(from, to, ignore)
    local flat = Vector3.new(to.X - from.X, 0, to.Z - from.Z)
    local dist = flat.Magnitude

    if dist < 0.6 then
        return true
    end

    local dir = flat.Unit

    if Nav.sweepDistance(from, dir, dist, ignore) < dist - 0.4 then
        return false
    end

    local params = rayParams({ ignore })
    local g0 = groundYAt(from, params)

    for _, f in ipairs({ 0.25, 0.5, 0.75 }) do
        local p = from:Lerp(to, f)

        local hit = workspace:Raycast(
            Vector3.new(p.X, from.Y + 3, p.Z),
            Vector3.new(0, -40, 0),
            params
        )

        if not hit or math.abs(hit.Position.Y - g0) > 5 then
            return false
        end
    end

    return true
end

function Nav.canWalkDirect(to, ignore)
    local root = Farm.root

    if not root then
        return false
    end

    return Nav.sweepClear(root.Position, to, ignore)
end

--======================================================
-- NAVEGACION: RUTAS (PathfindingService, asincrono)
--======================================================

local function newPath(radius)
    return PathfindingService:CreatePath({
        AgentRadius = radius or CONFIG.AgentRadius,
        AgentHeight = CONFIG.AgentHeight,
        AgentCanJump = CONFIG.AgentCanJump,
        AgentMaxSlope = CONFIG.AgentMaxSlope,
        Costs = { Water = 20 },
    })
end

function Nav.snapDestinations(dest, unit)
    local list = {}
    local params = rayParams({ unit })

    local hit = workspace:Raycast(
        dest + Vector3.new(0, 2, 0),
        Vector3.new(0, -25, 0),
        params
    )

    if hit then
        list[#list + 1] = hit.Position + Vector3.new(0, 0.5, 0)
    end

    list[#list + 1] = dest
    return list
end

-- Calcula una ruta (puede tardar). Devuelve {waypoints, path, length} o nil.
function Nav.computeRoute(startPos, dest, unit, allowSmall)
    local dests = Nav.snapDestinations(dest, unit)
    local radii = { CONFIG.AgentRadius }

    if allowSmall then
        radii[#radii + 1] = 1.5
    end

    for _, radius in ipairs(radii) do
        for _, d in ipairs(dests) do
            local ok, path = pcall(function()
                local p = newPath(radius)
                p:ComputeAsync(startPos, d)
                return p
            end)

            if ok and path and path.Status == Enum.PathStatus.Success then
                local wps = path:GetWaypoints()

                if #wps >= 2 then
                    local length = 0

                    for i = 2, #wps do
                        length = length + (wps[i].Position - wps[i - 1].Position).Magnitude
                    end

                    return { waypoints = wps, path = path, length = length }
                end
            end
        end
    end

    return nil
end

function Nav.applyRoute(wps, path)
    Nav.waypoints = wps
    Nav.wpIndex = 2
    Nav.lastWpIndex = 0
    Nav.wpSince = os.clock()
    Nav.phase = "path"
    Nav.edgeHits = 0

    if Nav.blockedConn then
        pcall(function()
            Nav.blockedConn:Disconnect()
        end)
        Nav.blockedConn = nil
    end

    if path then
        Nav.blockedConn = path.Blocked:Connect(function(blockedIndex)
            if blockedIndex >= Nav.wpIndex then
                Nav.needRepath = true
            end
        end)
    end
end

-- Recalcular la ruta desde donde estamos.
function Nav.requestRepath(small)
    local root = Farm.root

    if Nav.computing or not root then
        return
    end

    local dest = Nav.target and Nav.info.pos or Nav.roamDest

    if not dest then
        return
    end

    Nav.computing = true
    Nav.pathToken = Nav.pathToken + 1

    local token = Nav.pathToken
    local startPos = root.Position
    local unit = Nav.target

    task.spawn(function()
        local route = Nav.computeRoute(startPos, dest, unit, small)

        if token ~= Nav.pathToken or not Farm.enabled then
            return
        end

        Nav.computing = false

        if route then
            Nav.applyRoute(route.waypoints, route.path)
        elseif unit and Nav.target == unit then
            Nav.failTarget(true)
        elseif not unit then
            Nav.endRoam()
        end
    end)
end

--======================================================
-- ELECCION DE MONEDAS (por ruta real y por racimos)
--======================================================

function Nav.blacklistArea(unit, pos, seconds)
    Blacklist.add(unit, seconds)

    for other, info in pairs(Index.units) do
        if other ~= unit and flatDist(info.pos, pos) < 8 then
            Blacklist.add(other, seconds)
        end
    end
end

function Nav.commit(unit, info, route)
    Nav.resetRoute()

    Nav.roamToken = Nav.roamToken + 1
    Nav.roamPlanning = false
    Nav.roamDest = nil

    Nav.target = unit
    Nav.info = info
    Nav.targetSince = os.clock()
    Nav.idle = false
    Nav.edgeHits = 0
    Nav.sweepFails = 0
    Nav.replans = 0
    Nav.watchPhase = nil
    Nav.needSelect = false
    Nav.phase = "direct"
    Nav.goal = info.pos

    if route and route.waypoints then
        Nav.applyRoute(route.waypoints, route.path)
    end
end

function Nav.takeNextPlan()
    local np = Nav.nextPlan
    Nav.nextPlan = nil

    local root = Farm.root

    if not np or not root then
        return false
    end

    local now = os.clock()

    if Index.units[np.unit]
        and np.unit.Parent
        and Index.isAvailable(np.info)
        and not Blacklist.is(np.unit, now)
        and now - np.t < 12
        and flatDist(root.Position, np.startPos) < 14 then

        Nav.commit(np.unit, np.info, np.route)
        return true
    end

    return false
end

function Nav.failTarget(unreachable)
    local unit, info = Nav.target, Nav.info

    if unit then
        Blacklist.fail(unit)

        if unreachable and info then
            Nav.blacklistArea(unit, info.pos, 25)
        end
    end

    Nav.nextPlan = nil
    Nav.clearTarget()
    Nav.needSelect = true
end

-- Evalua varias candidatas por ruta real y elige la mejor (con bonus de racimo).
-- prefetch = true: se calcula desde la moneda actual y se guarda para despues.
function Nav.planAsync(ranked, startPos, prefetch)
    local root = Farm.root

    if Nav.planning or not root then
        return
    end

    startPos = startPos or root.Position

    Nav.planning = true
    Nav.planToken = Nav.planToken + 1

    local token = Nav.planToken

    task.spawn(function()
        local t0 = os.clock()
        local best, evaluated = nil, 0

        for _, c in ipairs(ranked) do
            if token ~= Nav.planToken or not Farm.enabled then
                return
            end

            if Index.units[c.unit] and Index.isAvailable(c.info) then
                local route

                if c.flat <= 18 and Nav.sweepClear(startPos, c.info.pos, c.unit) then
                    route = { direct = true, length = c.flat }
                else
                    route = Nav.computeRoute(startPos, c.info.pos, c.unit, evaluated == 0)

                    if token ~= Nav.planToken or not Farm.enabled then
                        return
                    end
                end

                evaluated = evaluated + 1

                if route then
                    local score = route.length - CONFIG.ClusterWeight * math.min(c.density, 8)

                    if not best or score < best.score then
                        best = { c = c, route = route, score = score }
                    end

                    -- Ruta casi recta: ya es buena, no seguir calculando.
                    if route.length <= c.flat * 1.3 + 6 then
                        break
                    end
                elseif not prefetch then
                    Nav.blacklistArea(c.unit, c.info.pos, 25)
                end

                local elapsed = os.clock() - t0

                if evaluated >= 4 or elapsed > 1.5 or (best and elapsed > 0.8) then
                    break
                end
            end
        end

        Nav.planning = false

        if token ~= Nav.planToken or not Farm.enabled then
            return
        end

        if prefetch then
            if best then
                Nav.nextPlan = {
                    unit = best.c.unit,
                    info = best.c.info,
                    route = best.route.direct and nil or best.route,
                    t = os.clock(),
                    startPos = startPos,
                }
            end
        elseif best and not Nav.target then
            local route = best.route.direct and nil or best.route
            Nav.commit(best.c.unit, best.c.info, route)
        else
            Nav.needSelect = true
        end
    end)
end

function Nav.prefetch()
    local info, unit = Nav.info, Nav.target
    Nav.lastPrefetch = os.clock()

    local ranked = Index.rank(CONFIG.PlanCandidates, unit, info.pos)

    if #ranked > 0 then
        Nav.planAsync(ranked, info.pos, true)
    end
end

function Farm.selectTarget()
    if Nav.planning then
        return false
    end

    local ranked, blacklisted = Index.rank(CONFIG.PlanCandidates, nil, nil)

    if #ranked == 0 then
        -- Todo en lista negra: vaciarla, nunca nos quedamos sin objetivos.
        if blacklisted > 0 and os.clock() - Nav.lastBlClear > 6 then
            Nav.lastBlClear = os.clock()
            Blacklist.clear()
            Nav.needSelect = true
        end

        return false
    end

    local best = ranked[1]

    -- Moneda cercana y libre de obstaculos: ir directo, sin calcular ruta.
    for i, c in ipairs(ranked) do
        if i > 4 or c.cost > best.cost + 12 then
            break
        end

        if c.flat <= 20 and Nav.canWalkDirect(c.info.pos, c.unit) then
            Nav.commit(c.unit, c.info, nil)
            return true
        end
    end

    Nav.planAsync(ranked, nil, false)
    return true
end

--======================================================
-- NAVEGACION: SEGUIR RUTA
--======================================================

-- Devuelve true cuando la ruta termino.
function Nav.followPath(pos, now)
    local wps = Nav.waypoints

    if not wps then
        return true
    end

    local idx = Nav.wpIndex

    while true do
        local wp = wps[idx]

        if not wp then
            break
        end

        local wpos = wp.Position
        local flat = flatDist(pos, wpos)
        local sameLevel = math.abs((wpos.Y + 3) - pos.Y) < 7
        local advance = sameLevel and flat < CONFIG.WaypointRadius

        -- Ya lo sobrepasamos (muy cerca): no volver atras.
        if not advance and sameLevel and flat < 3.5 and idx > 1 then
            local prev = wps[idx - 1].Position
            local seg = Vector3.new(wpos.X - prev.X, 0, wpos.Z - prev.Z)

            if seg.Magnitude > 0.1 then
                local rel = Vector3.new(pos.X - wpos.X, 0, pos.Z - wpos.Z)

                if rel:Dot(seg.Unit) > 0 then
                    advance = true
                end
            end
        end

        if not advance then
            break
        end

        idx = idx + 1
    end

    Nav.wpIndex = idx

    local wp = wps[idx]

    -- Vigilante: si llevamos 7 s en el mismo waypoint, recalcular o descartar.
    if idx ~= Nav.lastWpIndex then
        Nav.lastWpIndex = idx
        Nav.wpSince = now
    elseif wp and now - Nav.wpSince > 7 then
        Nav.wpSince = now
        Nav.replans = Nav.replans + 1

        if Nav.replans >= 3 then
            Nav.replans = 0

            if Nav.target then
                Nav.failTarget(true)
            else
                Nav.endRoam()
            end

            return false
        end

        Nav.requestRepath(Nav.replans >= 2)
    end

    if Nav.needRepath and not Nav.computing then
        Nav.needRepath = false
        Nav.requestRepath(false)
    end

    if not wp then
        Nav.waypoints = nil
        return true
    end

    if wp.Action == Enum.PathWaypointAction.Jump and flatDist(pos, wp.Position) < 6 then
        Nav.jump()
    end

    Nav.goal = wp.Position
    return false
end

--======================================================
-- NAVEGACION: RECOLECCION
--======================================================

function Nav.validateTarget()
    local unit, info = Nav.target, Nav.info

    if not Index.units[unit] or not unit.Parent then
        Nav.clearTarget()
        Nav.needSelect = true
        return
    end

    if not Index.isAvailable(info) then
        Farm.onCoinGone(unit, info, info.pos)
        return
    end

    local old = info.pos
    local pos = Index.positionOf(unit, info)

    if not pos then
        Nav.clearTarget()
        Nav.needSelect = true
        return
    end

    -- La moneda "salto" lejos: la recogieron o se reubico.
    if (pos - old).Magnitude > 25 then
        Farm.onCoinGone(unit, info, old)
    end
end

-- Una moneda desaparecio (recogida, destruida o fuera de streaming).
function Farm.onCoinGone(unit, info, lastPos)
    local root = Farm.root
    local collected = false

    if root and Farm.isAlive() and lastPos then
        collected = (root.Position - lastPos).Magnitude <= CONFIG.CollectDistance
    end

    if collected and Farm.enabled then
        Farm.coins = Farm.coins + 1
    end

    if Nav.nextPlan and Nav.nextPlan.unit == unit then
        Nav.nextPlan = nil
    end

    if Nav.target == unit then
        Nav.clearTarget()

        -- Seguir sin pausa con la siguiente (ya calculada mientras llegabamos).
        if not (collected and Nav.takeNextPlan()) then
            Nav.needSelect = true
        end
    end

    if Farm.enabled then
        Farm.refreshUI(true)

        if collected and CONFIG.Goal > 0 and Farm.coins >= CONFIG.Goal then
            Farm.pause()
        end
    end
end

function Nav.updateCollect(now, pos)
    local unit, info = Nav.target, Nav.info
    local tpos = info.pos
    local flat = flatDist(pos, tpos)
    local dy = tpos.Y - pos.Y

    Farm.setStatus("Recolectando " .. info.name)

    -- Vigilante: una moneda no puede costar mas de 45 s.
    if now - Nav.targetSince > 45 then
        Nav.failTarget(false)
        return
    end

    if flat < 7 and dy > 1.5 then
        Nav.jump()
    end

    -- Ya cerca: calcular la siguiente para encadenar sin frenar.
    if flat <= 16 and not Nav.nextPlan and not Nav.planning
        and now - Nav.lastPrefetch > 1.2 then
        Nav.prefetch()
    end

    if Nav.phase == "path" then
        local done = Nav.followPath(pos, now)

        if not Nav.target then
            return
        end

        if done then
            Nav.phase = "direct"
        elseif flat <= 10 and now - Nav.lastSweep > 0.25 then
            Nav.lastSweep = now

            if Nav.sweepClear(pos, tpos, unit) then
                Nav.resetRoute()
                Nav.phase = "direct"
            end
        end

    elseif Nav.phase == "direct" then
        Nav.goal = tpos

        if flat <= 1.7 and math.abs(dy) < 6 then
            -- En el centro y sigue ahi (latencia): cruzar de lado a lado.
            Nav.phase = "orbit"
            Nav.orbitStart = now
            Nav.orbitJumped = false

            local a = math.random() * math.pi * 2
            Nav.orbitAxis = Vector3.new(math.cos(a), 0, math.sin(a))
            Nav.orbitSign = 1
            return
        end

        -- Vigilante de progreso: si en 5 s no nos acercamos, descartar.
        if Nav.phase ~= Nav.watchPhase then
            Nav.watchPhase = Nav.phase
            Nav.bestDist = flat
            Nav.bestTime = now
        elseif flat < Nav.bestDist - 1.5 then
            Nav.bestDist = flat
            Nav.bestTime = now
        elseif now - Nav.bestTime > 5 then
            Nav.failTarget(true)
            return
        end

        -- El camino directo se vuelve a comprobar: si aparece pared, ruta.
        if flat > 3 and now - Nav.lastSweep > 0.3 then
            Nav.lastSweep = now

            if Nav.sweepClear(pos, tpos, unit) then
                Nav.sweepFails = 0
            else
                Nav.sweepFails = Nav.sweepFails + 1

                if Nav.sweepFails >= 2 then
                    Nav.sweepFails = 0
                    Nav.requestRepath(false)
                end
            end
        end

    else
        -- ORBIT
        local t = now - Nav.orbitStart

        if flat > 7 then
            Nav.phase = "direct"
            return
        end

        local g = Vector3.new(
            tpos.X + Nav.orbitAxis.X * 2.5 * Nav.orbitSign,
            tpos.Y,
            tpos.Z + Nav.orbitAxis.Z * 2.5 * Nav.orbitSign
        )

        Nav.goal = g

        if flatDist(pos, g) < 1.2 then
            Nav.orbitSign = -Nav.orbitSign
        end

        if t > 1.2 and not Nav.orbitJumped then
            Nav.orbitJumped = true
            Nav.jump()
        end

        if t > 3.5 then
            Nav.failTarget(false)
        end
    end
end

-- Si aparece una moneda pegada a nosotros mientras vamos lejos: cogerla.
function Nav.opportunity(now, pos)
    Nav.lastOpportunity = now

    local ranked = Index.rank(3, Nav.target, nil)
    local c = ranked[1]

    if c and c.flat < 9 and Nav.canWalkDirect(c.info.pos, c.unit) then
        Nav.nextPlan = nil
        Nav.commit(c.unit, c.info, nil)
    end
end

--======================================================
-- PATRULLA (cuando no hay monedas alcanzables)
--======================================================

function Nav.endRoam()
    Nav.resetRoute()
    Nav.phase = "none"
    Nav.roamDest = nil
    Nav.goal = nil
end

function Nav.randomGroundPoint(origin)
    local params = rayParams()

    for _ = 1, 6 do
        local ang = math.random() * math.pi * 2
        local dist = 35 + math.random() * 75
        local p = origin + Vector3.new(math.cos(ang) * dist, 0, math.sin(ang) * dist)

        local hit = workspace:Raycast(
            Vector3.new(p.X, origin.Y + 80, p.Z),
            Vector3.new(0, -200, 0),
            params
        )

        if hit
            and hit.Normal.Y > 0.6
            and hit.Position.Y - origin.Y < 25
            and hit.Material ~= Enum.Material.Water then
            return hit.Position + Vector3.new(0, 1, 0)
        end
    end

    return nil
end

function Nav.roamCandidates(origin)
    local now = os.clock()
    local scored = {}

    for _, s in ipairs(Farm.spots) do
        local d = flatDist(origin, s.pos)

        if d > 25 then
            -- Un sitio recien visitado vale poco aunque tenga muchas monedas.
            local age = now - s.t
            local fresh = math.max(0, math.min(age / 70, 1))

            scored[#scored + 1] = {
                pos = s.pos,
                spot = s,
                score = s.n * 3 * fresh + math.min(age / 6, 12) - d / 30,
            }
        end
    end

    table.sort(scored, function(a, b)
        return a.score > b.score
    end)

    local list = {}

    for i = 1, math.min(3, #scored) do
        list[#list + 1] = scored[i]
    end

    while #list < 3 do
        local p = Nav.randomGroundPoint(origin)

        if not p then
            break
        end

        list[#list + 1] = { pos = p }
    end

    return list
end

function Nav.startWander()
    local root = Farm.root

    if not root then
        return
    end

    local pos = root.Position
    local base = math.random() * math.pi * 2
    local bestDir, bestLen = nil, -1

    for i = 0, 7 do
        local a = base + i * math.pi / 4
        local d = Vector3.new(math.cos(a), 0, math.sin(a))
        local len = Nav.sweepDistance(pos, d, 24, nil)

        if len > bestLen then
            bestDir, bestLen = d, len
        end
    end

    if bestDir and bestLen > 4 then
        Nav.goal = pos + bestDir * math.max(bestLen - 2, 4)
        Nav.phase = "wander"
        Nav.wanderUntil = os.clock() + 3
    end
end

function Nav.planRoam()
    local root = Farm.root

    if Nav.roamPlanning or not root then
        return
    end

    Nav.roamPlanning = true
    Nav.roamToken = Nav.roamToken + 1

    local token = Nav.roamToken
    local startPos = root.Position

    task.spawn(function()
        local candidates = Nav.roamCandidates(startPos)
        local now = os.clock()

        for _, c in ipairs(candidates) do
            if c.spot then
                c.spot.t = now
            end

            local route = Nav.computeRoute(startPos, c.pos, nil, true)

            if token ~= Nav.roamToken or not Farm.enabled then
                return
            end

            if route then
                Nav.roamPlanning = false
                Nav.roamDest = c.pos
                Nav.applyRoute(route.waypoints, route.path)
                return
            end

            -- Sitio inalcanzable: no volver a intentarlo en un buen rato.
            if c.spot then
                c.spot.t = now + 90
            end
        end

        Nav.roamPlanning = false

        if Farm.isAlive() and not Nav.target then
            Nav.startWander()
        end
    end)
end

function Nav.updateRoam(now, pos)
    if not CONFIG.Roam then
        Nav.idle = true
        Nav.goal = nil
        Farm.setStatus("Buscando (patrulla apagada)")
        return
    end

    Nav.idle = false
    Farm.setStatus(Index.building and "Indexando mapa..." or "Patrullando")

    if Nav.phase == "path" and Nav.waypoints then
        if Nav.followPath(pos, now) then
            Nav.endRoam()
        end

    elseif Nav.phase == "wander" then
        if now > Nav.wanderUntil or (Nav.goal and flatDist(pos, Nav.goal) < 2) then
            Nav.endRoam()
        end

    elseif not Nav.roamPlanning and not Nav.computing then
        Nav.planRoam()
    end
end

--======================================================
-- NAVEGACION: OBSTACULOS, BORDES Y ATASCOS
--======================================================

function Nav.checkObstacle(now, pos)
    if Nav.idle then
        return
    end

    if now - Nav.lastObstacleCheck < 0.08 then
        return
    end

    Nav.lastObstacleCheck = now

    local dir = Nav.dir
    local params = rayParams({ Nav.target })
    local jumpable = false

    local function cast(vec, height)
        return workspace:Raycast(
            Vector3.new(pos.X, pos.Y + height, pos.Z), vec, params
        )
    end

    -- 1) Obstaculo bajo: saltarlo.
    if CONFIG.Jump then
        local low = cast(dir * 3.6, -2.3)

        if low and math.abs(low.Normal.Y) < 0.65 then
            local high = cast(dir * 3.6, 1.2)

            if not high then
                jumpable = true
                Nav.jump()
            end
        end
    end

    -- 2) Pared: deslizarse por ella (con ruta, solo si esta muy cerca).
    if not jumpable then
        local reach = (Nav.phase == "path") and 2.2 or 4.2
        local fwd = cast(dir * reach, 0.3)

        if fwd and math.abs(fwd.Normal.Y) < 0.65 then
            local n = Vector3.new(fwd.Normal.X, 0, fwd.Normal.Z)

            if n.Magnitude > 0.1 then
                Nav.slideNormal = n.Unit
                Nav.slideUntil = now + 0.3
            end
        end

        if Nav.phase ~= "path" then
            local leftDir = CFrame.Angles(0, math.rad(40), 0):VectorToWorldSpace(dir)
            local rightDir = CFrame.Angles(0, math.rad(-40), 0):VectorToWorldSpace(dir)

            local l = cast(leftDir * 3, 0.3)
            local r = cast(rightDir * 3, 0.3)

            if l and not r then
                Nav.bias = rightDir * 0.7
                Nav.biasUntil = now + 0.2
            elseif r and not l then
                Nav.bias = leftDir * 0.7
                Nav.biasUntil = now + 0.2
            end
        end
    end

    -- 3) Bordes: solo en tramos sin ruta calculada.
    if Nav.phase == "direct" or Nav.phase == "orbit" or Nav.phase == "wander" then
        local ahead = pos + dir * 5

        local ground = workspace:Raycast(
            Vector3.new(ahead.X, pos.Y, ahead.Z),
            Vector3.new(0, -18, 0),
            params
        )

        if not ground then
            Nav.edgeHits = Nav.edgeHits + 1
            Nav.sidestep(0.8)

            if Nav.edgeHits >= 3 then
                Nav.edgeHits = 0

                if Nav.target then
                    Nav.failTarget(true)
                else
                    Nav.endRoam()
                end
            end
        end
    end
end

function Nav.onStuck(level)
    if level == 1 then
        Nav.jump()

    elseif level == 2 then
        Nav.sidestep(0.7)
        Nav.jump()

    elseif level == 3 then
        Nav.requestRepath(true)

    elseif level == 4 then
        Nav.sidestep(1.0)
        Nav.jump()

    else
        Nav.stuckLevel = 0

        if Nav.target then
            Nav.failTarget(true)
        else
            Nav.endRoam()
        end
    end
end

function Nav.checkStuck(dt, pos)
    Nav.stuckTimer = Nav.stuckTimer + dt

    if Nav.stuckTimer < 0.35 then
        return
    end

    local elapsed = Nav.stuckTimer
    Nav.stuckTimer = 0

    local last = Nav.lastSamplePos
    Nav.lastSamplePos = pos

    if not last or Nav.idle then
        return
    end

    local moved = flatDist(pos, last)
    local speed = Farm.humanoid.WalkSpeed
    local threshold = math.max(0.5, speed * elapsed * 0.18)

    if moved >= threshold then
        Nav.stuckAccum = 0
        Nav.travel = Nav.travel + moved

        if Nav.travel > 8 then
            Nav.stuckLevel = 0
        end

        return
    end

    Nav.stuckAccum = Nav.stuckAccum + elapsed

    if Nav.stuckAccum >= 0.7 then
        Nav.stuckAccum = 0
        Nav.travel = 0
        Nav.stuckLevel = Nav.stuckLevel + 1
        Nav.onStuck(Nav.stuckLevel)
    end
end

function Nav.randomJump(now)
    if not (CONFIG.Humanize and CONFIG.Jump) or now < Nav.nextRandomJump then
        return
    end

    Nav.nextRandomJump = now + 8 + math.random() * 14
    Nav.jump()
end

--======================================================
-- MOVIMIENTO (cada frame, despues del control del jugador)
--======================================================

function Nav.steer(dt)
    if not Farm.enabled or not Farm.isAlive() then
        return
    end

    local hum, root = Farm.humanoid, Farm.root

    if Nav.idle or Farm.paused then
        hum:Move(Vector3.zero, false)
        return
    end

    local now = os.clock()
    local pos = root.Position
    local desired

    if Nav.sideDir and now < Nav.sideUntil then
        desired = Nav.sideDir
    elseif Nav.goal then
        local d = Vector3.new(Nav.goal.X - pos.X, 0, Nav.goal.Z - pos.Z)

        if d.Magnitude > 0.35 then
            desired = d.Unit
        end
    end

    -- Sin meta clara: seguir avanzando, nunca frenar en seco.
    if not desired then
        desired = Nav.dir
    end

    -- Pared delante: quitar la componente que empuja contra ella.
    if Nav.slideNormal and now < Nav.slideUntil then
        local n = Nav.slideNormal
        local dn = desired:Dot(n)

        if dn < 0 then
            local tangent = desired - n * dn

            if tangent.Magnitude < 0.25 then
                local side = Vector3.new(-n.Z, 0, n.X)

                if Nav.goal then
                    local toGoal = Vector3.new(Nav.goal.X - pos.X, 0, Nav.goal.Z - pos.Z)

                    if toGoal:Dot(side) < 0 then
                        side = -side
                    end
                end

                tangent = side
            end

            desired = (tangent.Unit + n * 0.25).Unit
        end
    end

    -- Esquina cerca de un costado: apartarse un poco.
    if Nav.bias and now < Nav.biasUntil then
        local mixed = desired + Nav.bias

        if mixed.Magnitude > 0.1 then
            desired = mixed.Unit
        end
    end

    if CONFIG.Humanize then
        Nav.wobble = Nav.wobble + dt * 1.3

        local ang = math.sin(Nav.wobble) * 0.03
            + math.sin(Nav.wobble * 0.37 + 1.3) * 0.02

        desired = CFrame.Angles(0, ang, 0):VectorToWorldSpace(desired)
    end

    local rate = CONFIG.Humanize and 12 or 20
    local smooth = Nav.dir:Lerp(desired, 1 - math.exp(-dt * rate))

    if smooth.Magnitude < 0.35 then
        smooth = desired
    end

    Nav.dir = smooth.Unit
    hum:Move(Nav.dir, false)
end

--======================================================
-- CEREBRO (decisiones, ~12 veces por segundo)
--======================================================

function Farm.tick(dt)
    if not Farm.enabled then
        return
    end

    if not Farm.isAlive() then
        Farm.setStatus("Esperando respawn")
        return
    end

    local hum, root = Farm.humanoid, Farm.root
    local now = os.clock()
    local pos = root.Position

    -- Pausa por meta: esperar a que empiece una ronda nueva.
    if Farm.paused then
        Nav.idle = true

        if (Farm.pausedAdds or 0) >= 8 then
            Farm.resume()
        else
            Farm.setStatus("Meta alcanzada · esperando nueva ronda")
            Farm.refreshUI(false)
            return
        end
    end

    -- Teletransporte (ronda nueva / otro mapa): descartar ruta y objetivo.
    if Nav.lastTickPos and (pos - Nav.lastTickPos).Magnitude > 40 then
        Blacklist.clear()
        Nav.fullReset()
    end

    Nav.lastTickPos = pos

    -- Seguro: si algun calculo asincrono se cuelga mas de 6 s, liberarlo.
    if Nav.computing or Nav.planning or Nav.roamPlanning then
        if not Nav.busySince then
            Nav.busySince = now
        elseif now - Nav.busySince > 6 then
            Nav.resetRoute()
            Nav.invalidatePlans()
            Nav.busySince = nil
        end
    else
        Nav.busySince = nil
    end

    if hum.Sit then
        hum.Sit = false
        hum.Jump = true
    end

    if CONFIG.WalkSpeed > 0 and hum.WalkSpeed ~= CONFIG.WalkSpeed then
        hum.WalkSpeed = CONFIG.WalkSpeed
        Farm.speedChanged = true
    end

    -- Marcar sitios visitados (para patrullar a los que llevan mas tiempo sin verse).
    Farm.visitTimer = Farm.visitTimer + dt

    if Farm.visitTimer >= 0.5 then
        Farm.visitTimer = 0

        for _, s in ipairs(Farm.spots) do
            if flatDist(pos, s.pos) < 14 then
                s.t = now
            end
        end
    end

    if Nav.target then
        Nav.validateTarget()
    end

    if not Nav.target then
        Nav.scanTimer = Nav.scanTimer + dt

        if Nav.needSelect or Nav.scanTimer >= CONFIG.ScanInterval then
            Nav.scanTimer = 0
            Nav.needSelect = false
            Farm.selectTarget()
        end
    elseif Nav.phase == "path"
        and now - Nav.lastOpportunity > 1.0
        and now - Nav.targetSince > 2 then
        Nav.opportunity(now, pos)
    end

    if Nav.target then
        Nav.updateCollect(now, pos)
    else
        Nav.updateRoam(now, pos)
    end

    Nav.checkObstacle(now, pos)
    Nav.checkStuck(dt, pos)
    Nav.randomJump(now)

    Farm.uiTimer = Farm.uiTimer + dt

    if Farm.uiTimer >= 0.25 then
        Farm.uiTimer = 0
        Farm.refreshUI(false)
    end
end

function Farm.refreshUI(force)
    if UI.update then
        UI.update(force)
    end
end

--======================================================
-- ACTIVAR / DESACTIVAR
--======================================================

function Farm.connect(signal, callback)
    local c = signal:Connect(callback)
    Farm.conns[#Farm.conns + 1] = c
    return c
end

function Farm.start()
    if Farm.enabled then
        return
    end

    Farm.enabled = true
    Farm.paused = false
    Farm.session = Farm.session + 1

    -- Si ya habia llegado a la meta, empezar de cero.
    if CONFIG.Goal > 0 and Farm.coins >= CONFIG.Goal then
        Farm.coins = 0
    end

    Nav.fullReset()
    Farm.clearSpots()

    if Farm.humanoid then
        Farm.originalSpeed = Farm.humanoid.WalkSpeed
    end

    Index.rebuild()

    Farm.connect(workspace.DescendantAdded, Index.onAdded)
    Farm.connect(workspace.DescendantRemoving, Index.onRemoving)

    Farm.connect(RunService.Heartbeat, function(dt)
        Farm.brainAcc = Farm.brainAcc + dt

        if Farm.brainAcc >= CONFIG.BrainInterval then
            local elapsed = Farm.brainAcc
            Farm.brainAcc = 0

            local ok, err = pcall(Farm.tick, elapsed)
            if not ok then
                warn("[Crazy Farmer] " .. tostring(err))
            end
        end
    end)

    -- Prioridad "Last": nuestro Move() gana al control del jugador.
    RunService:BindToRenderStep(
        "CrazyFarmerSteer",
        Enum.RenderPriority.Last.Value,
        function(dt)
            local ok, err = pcall(Nav.steer, dt)
            if not ok then
                warn("[Crazy Farmer] " .. tostring(err))
            end
        end
    )

    Farm.setStatus("Buscando")
    Farm.refreshUI(true)
end

function Farm.stop(reason)
    local wasEnabled = Farm.enabled

    Farm.enabled = false
    Farm.paused = false
    Farm.session = Farm.session + 1
    Index.buildToken = Index.buildToken + 1
    Index.building = false

    for _, c in ipairs(Farm.conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    Farm.conns = {}

    pcall(function()
        RunService:UnbindFromRenderStep("CrazyFarmerSteer")
    end)

    Nav.fullReset()

    if Farm.humanoid and Farm.humanoid.Parent then
        pcall(function()
            Farm.humanoid:Move(Vector3.zero, false)

            -- Solo restauramos la velocidad si nosotros la cambiamos.
            if Farm.speedChanged then
                Farm.humanoid.WalkSpeed = Farm.originalSpeed
            end
        end)
    end

    Farm.speedChanged = false

    if wasEnabled then
        Farm.setStatus(reason or "Inactivo")
    end

    Farm.refreshUI(true)
end

function Farm.toggle()
    if Farm.enabled then
        Farm.stop("Inactivo")
    else
        Farm.start()
    end
end

--======================================================
-- PERSONAJE / RESPAWN
--======================================================

function Farm.bindCharacter(char)
    Farm.character = char
    Farm.humanoid = nil
    Farm.root = nil
    Farm.dead = true

    local hum = char:WaitForChild("Humanoid", 10)
    local root = char:WaitForChild("HumanoidRootPart", 10)

    if not hum or not root or Farm.character ~= char then
        return
    end

    task.wait(0.4)

    if Farm.character ~= char then
        return
    end

    Farm.humanoid = hum
    Farm.root = root
    Farm.dead = hum.Health <= 0
    Farm.speedChanged = false
    Farm.originalSpeed = hum.WalkSpeed

    Nav.fullReset()

    if Farm.paused then
        Farm.resume()
    end

    hum.Died:Connect(function()
        Farm.dead = true
        Nav.fullReset()
    end)

    if Farm.enabled then
        Farm.setStatus("Buscando")
    end
end

--======================================================
-- GUI (pensada para movil: botones grandes, burbuja, scroll)
--======================================================

local COLORS = {
    bg = Color3.fromRGB(18, 22, 29),
    card = Color3.fromRGB(28, 34, 44),
    header = Color3.fromRGB(24, 29, 38),
    line = Color3.fromRGB(58, 70, 86),
    text = Color3.fromRGB(233, 239, 245),
    subtle = Color3.fromRGB(138, 152, 168),
    green = Color3.fromRGB(46, 189, 115),
    greenDim = Color3.fromRGB(32, 118, 82),
    red = Color3.fromRGB(214, 70, 70),
    off = Color3.fromRGB(48, 57, 70),
    input = Color3.fromRGB(38, 47, 60),
}

local PANEL_W = 296

local function new(class, props, parent)
    local inst = Instance.new(class)

    for k, v in pairs(props) do
        inst[k] = v
    end

    if parent then
        inst.Parent = parent
    end

    return inst
end

local function round(inst, radius)
    new("UICorner", { CornerRadius = UDim.new(0, radius) }, inst)
end

local function setText(label, text)
    if label.Text ~= text then
        label.Text = text
    end
end

UI.conns = {}

local function onGui(signal, callback)
    local c = signal:Connect(callback)
    UI.conns[#UI.conns + 1] = c
    return c
end

function UI.build()
    local gui = new("ScreenGui", {
        Name = "CrazyFarmerGUI",
        ResetOnSpawn = false,
        ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        DisplayOrder = 999,
    }, playerGui)

    UI.gui = gui

    -- Ventana principal -------------------------------------------------
    local window = new("Frame", {
        Name = "Panel",
        Size = UDim2.fromOffset(PANEL_W, 420),
        Position = UDim2.fromOffset(10, 10),
        BackgroundColor3 = COLORS.bg,
        BorderSizePixel = 0,
        ClipsDescendants = true,
    }, gui)
    round(window, 14)
    new("UIStroke", { Color = COLORS.line, Thickness = 1.2 }, window)
    UI.window = window

    -- Burbuja minimizada ------------------------------------------------
    local bubble = new("TextButton", {
        Name = "Bubble",
        Size = UDim2.fromOffset(54, 54),
        Position = UDim2.fromOffset(10, 10),
        BackgroundColor3 = COLORS.bg,
        Text = "CF",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 17,
        AutoButtonColor = false,
        Visible = false,
    }, gui)
    round(bubble, 27)
    UI.bubbleStroke = new("UIStroke", { Color = COLORS.line, Thickness = 2.5 }, bubble)
    UI.bubble = bubble

    -- Encabezado --------------------------------------------------------
    local header = new("Frame", {
        Size = UDim2.new(1, 0, 0, 46),
        BackgroundColor3 = COLORS.header,
        BorderSizePixel = 0,
    }, window)

    local dragHandle = new("TextButton", {
        Name = "DragHandle",
        Size = UDim2.new(1, -92, 1, 0),
        BackgroundTransparency = 1,
        Text = "",
        AutoButtonColor = false,
    }, header)

    new("TextLabel", {
        Size = UDim2.new(1, -92, 1, 0),
        Position = UDim2.fromOffset(14, 0),
        BackgroundTransparency = 1,
        Text = "CRAZY FARMER  v4",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 15,
        TextXAlignment = Enum.TextXAlignment.Left,
        Active = false,
    }, header)

    local minButton = new("TextButton", {
        Size = UDim2.fromOffset(38, 34),
        Position = UDim2.new(1, -86, 0, 6),
        BackgroundColor3 = COLORS.off,
        Text = "—",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 16,
    }, header)
    round(minButton, 8)

    local closeButton = new("TextButton", {
        Size = UDim2.fromOffset(38, 34),
        Position = UDim2.new(1, -44, 0, 6),
        BackgroundColor3 = COLORS.red,
        Text = "X",
        TextColor3 = Color3.new(1, 1, 1),
        Font = Enum.Font.GothamBold,
        TextSize = 14,
    }, header)
    round(closeButton, 8)

    -- Cuerpo con scroll -------------------------------------------------
    local body = new("ScrollingFrame", {
        Position = UDim2.fromOffset(0, 46),
        Size = UDim2.new(1, 0, 1, -46),
        BackgroundTransparency = 1,
        BorderSizePixel = 0,
        ScrollBarThickness = 3,
        ScrollBarImageColor3 = COLORS.line,
        CanvasSize = UDim2.new(0, 0, 0, 0),
        AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
    }, window)

    new("UIPadding", {
        PaddingTop = UDim.new(0, 10),
        PaddingBottom = UDim.new(0, 12),
        PaddingLeft = UDim.new(0, 10),
        PaddingRight = UDim.new(0, 10),
    }, body)

    new("UIListLayout", {
        Padding = UDim.new(0, 8),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, body)

    local order = 0
    local function nextOrder()
        order = order + 1
        return order
    end

    -- Tarjeta de estado -------------------------------------------------
    local card = new("Frame", {
        Size = UDim2.new(1, 0, 0, 92),
        BackgroundColor3 = COLORS.card,
        BorderSizePixel = 0,
        LayoutOrder = nextOrder(),
    }, body)
    round(card, 10)

    UI.dot = new("Frame", {
        Size = UDim2.fromOffset(10, 10),
        Position = UDim2.fromOffset(12, 13),
        BackgroundColor3 = COLORS.off,
        BorderSizePixel = 0,
    }, card)
    round(UI.dot, 5)

    UI.statusLabel = new("TextLabel", {
        Size = UDim2.new(1, -40, 0, 20),
        Position = UDim2.fromOffset(30, 8),
        BackgroundTransparency = 1,
        Text = "Inactivo",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 14,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, card)

    UI.coinsLabel = new("TextLabel", {
        Size = UDim2.new(1, -24, 0, 18),
        Position = UDim2.fromOffset(12, 34),
        BackgroundTransparency = 1,
        Text = "Monedas: 0 / 50",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamMedium,
        TextSize = 13,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, card)

    local barBg = new("Frame", {
        Size = UDim2.new(1, -24, 0, 8),
        Position = UDim2.fromOffset(12, 57),
        BackgroundColor3 = COLORS.off,
        BorderSizePixel = 0,
    }, card)
    round(barBg, 4)

    UI.barFill = new("Frame", {
        Size = UDim2.fromScale(0, 1),
        BackgroundColor3 = COLORS.green,
        BorderSizePixel = 0,
    }, barBg)
    round(UI.barFill, 4)

    UI.infoLabel = new("TextLabel", {
        Size = UDim2.new(1, -24, 0, 16),
        Position = UDim2.fromOffset(12, 71),
        BackgroundTransparency = 1,
        Text = "Detectadas: 0",
        TextColor3 = COLORS.subtle,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }, card)

    -- Boton principal ---------------------------------------------------
    UI.toggleButton = new("TextButton", {
        Size = UDim2.new(1, 0, 0, 52),
        BackgroundColor3 = COLORS.green,
        Text = "ACTIVAR",
        TextColor3 = Color3.new(1, 1, 1),
        Font = Enum.Font.GothamBold,
        TextSize = 16,
        LayoutOrder = nextOrder(),
    }, body)
    round(UI.toggleButton, 12)

    -- Interruptores -----------------------------------------------------
    local chipRow = new("Frame", {
        Size = UDim2.new(1, 0, 0, 40),
        BackgroundTransparency = 1,
        LayoutOrder = nextOrder(),
    }, body)

    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        Padding = UDim.new(0, 6),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, chipRow)

    local function makeChip(text, key, layoutOrder)
        local chip = new("TextButton", {
            Size = UDim2.new(0.3333, -4, 1, 0),
            Text = text,
            TextColor3 = Color3.new(1, 1, 1),
            Font = Enum.Font.GothamBold,
            TextSize = 12,
            LayoutOrder = layoutOrder,
        }, chipRow)
        round(chip, 9)

        local function paint()
            chip.BackgroundColor3 = CONFIG[key] and COLORS.greenDim or COLORS.off
            chip.TextTransparency = CONFIG[key] and 0 or 0.35
        end

        paint()

        onGui(chip.Activated, function()
            CONFIG[key] = not CONFIG[key]
            paint()
        end)
    end

    makeChip("Saltos", "Jump", 1)
    makeChip("Humano", "Humanize", 2)
    makeChip("Patrullar", "Roam", 3)

    -- Campos numericos --------------------------------------------------
    local function makeInput(labelText, value, placeholder)
        local row = new("Frame", {
            Size = UDim2.new(1, 0, 0, 42),
            BackgroundColor3 = COLORS.card,
            BorderSizePixel = 0,
            LayoutOrder = nextOrder(),
        }, body)
        round(row, 10)

        new("TextLabel", {
            Size = UDim2.new(0.5, -10, 1, 0),
            Position = UDim2.fromOffset(12, 0),
            BackgroundTransparency = 1,
            Text = labelText,
            TextColor3 = COLORS.text,
            Font = Enum.Font.Gotham,
            TextSize = 12,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextWrapped = true,
        }, row)

        local box = new("TextBox", {
            Size = UDim2.new(0.46, -8, 0, 32),
            Position = UDim2.new(0.54, 0, 0, 5),
            BackgroundColor3 = COLORS.input,
            Text = tostring(value),
            PlaceholderText = placeholder or "",
            PlaceholderColor3 = COLORS.subtle,
            TextColor3 = Color3.new(1, 1, 1),
            Font = Enum.Font.GothamBold,
            TextSize = 13,
            ClearTextOnFocus = false,
            TextTruncate = Enum.TextTruncate.AtEnd,
        }, row)
        round(box, 8)

        return box
    end

    local goalBox = makeInput("Meta (0 = infinita)", CONFIG.Goal)
    local speedBox = makeInput("Velocidad (0 = original)", CONFIG.WalkSpeed)
    local radiusBox = makeInput("Radio (0 = todo el mapa)", CONFIG.ScanRadius)
    local nameBox = makeInput("Nombre de moneda", CONFIG.CustomName, "opcional")

    onGui(goalBox.FocusLost, function()
        local v = tonumber(goalBox.Text)
        if v and v >= 0 then
            CONFIG.Goal = math.floor(math.clamp(v, 0, 100000))
        end
        goalBox.Text = tostring(CONFIG.Goal)
        Farm.refreshUI(true)
    end)

    onGui(speedBox.FocusLost, function()
        local v = tonumber(speedBox.Text)
        if v and v >= 0 then
            CONFIG.WalkSpeed = math.clamp(v, 0, 100)
        end
        speedBox.Text = tostring(CONFIG.WalkSpeed)
    end)

    onGui(radiusBox.FocusLost, function()
        local v = tonumber(radiusBox.Text)
        if v and v >= 0 then
            CONFIG.ScanRadius = math.clamp(v, 0, 100000)
        end
        radiusBox.Text = tostring(CONFIG.ScanRadius)
    end)

    onGui(nameBox.FocusLost, function()
        local text = string.gsub(nameBox.Text, "^%s*(.-)%s*$", "%1")

        if text ~= CONFIG.CustomName then
            CONFIG.CustomName = text
            CONFIG.CustomNameLower = string.lower(text)
            Blacklist.clear()

            if Farm.enabled then
                Index.rebuild()
                Nav.clearTarget()
                Nav.needSelect = true
            end
        end

        nameBox.Text = CONFIG.CustomName
    end)

    -- Botones de accion -------------------------------------------------
    local actionRow = new("Frame", {
        Size = UDim2.new(1, 0, 0, 42),
        BackgroundTransparency = 1,
        LayoutOrder = nextOrder(),
    }, body)

    new("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal,
        Padding = UDim.new(0, 6),
        SortOrder = Enum.SortOrder.LayoutOrder,
    }, actionRow)

    local detectButton = new("TextButton", {
        Size = UDim2.new(0.5, -3, 1, 0),
        BackgroundColor3 = COLORS.off,
        Text = "Detectar",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 13,
        LayoutOrder = 1,
    }, actionRow)
    round(detectButton, 9)

    local resetButton = new("TextButton", {
        Size = UDim2.new(0.5, -3, 1, 0),
        BackgroundColor3 = COLORS.off,
        Text = "Reiniciar contador",
        TextColor3 = COLORS.text,
        Font = Enum.Font.GothamBold,
        TextSize = 12,
        LayoutOrder = 2,
    }, actionRow)
    round(resetButton, 9)

    UI.detectLabel = new("TextLabel", {
        Size = UDim2.new(1, 0, 0, 0),
        AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundTransparency = 1,
        Text = "Si no detecta tus monedas, pulsa Detectar y escribe su nombre exacto.",
        TextColor3 = COLORS.subtle,
        Font = Enum.Font.Gotham,
        TextSize = 11,
        TextWrapped = true,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextYAlignment = Enum.TextYAlignment.Top,
        LayoutOrder = nextOrder(),
    }, body)

    new("TextLabel", {
        Size = UDim2.new(1, 0, 0, 14),
        BackgroundTransparency = 1,
        Text = "CRAZY FARMER v" .. CONFIG.Version,
        TextColor3 = COLORS.line,
        Font = Enum.Font.Gotham,
        TextSize = 10,
        LayoutOrder = nextOrder(),
    }, body)

    -- Eventos -----------------------------------------------------------
    onGui(UI.toggleButton.Activated, function()
        Farm.toggle()
    end)

    onGui(resetButton.Activated, function()
        Farm.coins = 0
        Blacklist.clear()
        Farm.refreshUI(true)
    end)

    local detecting = false

    onGui(detectButton.Activated, function()
        if detecting then
            return
        end

        detecting = true
        detectButton.Text = "Buscando..."
        UI.detectLabel.Text = "Analizando Workspace..."

        Index.diagnose(function(result)
            detecting = false
            detectButton.Text = "Detectar"
            UI.detectLabel.Text = result
        end)
    end)

    -- Minimizar / restaurar --------------------------------------------
    local function clampPosition(pos, w, h)
        local vp = gui.AbsoluteSize
        local x = math.clamp(pos.X.Offset, 0, math.max(0, vp.X - w))
        local y = math.clamp(pos.Y.Offset, 0, math.max(0, vp.Y - h))
        return UDim2.fromOffset(x, y)
    end

    local function fitWindow()
        local vp = gui.AbsoluteSize
        local w = math.min(PANEL_W, vp.X - 16)
        local h = math.min(430, vp.Y - 16)

        window.Size = UDim2.fromOffset(w, math.max(160, h))
        window.Position = clampPosition(window.Position, w, 46)
    end

    UI.minimized = false

    local function setMinimized(min)
        UI.minimized = min

        if min then
            bubble.Position = clampPosition(window.Position, 54, 54)
            window.Visible = false
            bubble.Visible = true
        else
            window.Position = clampPosition(bubble.Position, window.AbsoluteSize.X, 46)
            bubble.Visible = false
            window.Visible = true
        end
    end

    onGui(minButton.Activated, function()
        setMinimized(true)
    end)

    onGui(gui:GetPropertyChangedSignal("AbsoluteSize"), fitWindow)
    fitWindow()

    -- Arrastre tactil y raton ------------------------------------------
    local function makeDraggable(handle, target, onTap)
        local dragging, moved = false, false
        local dragInput, startPointer, startPos

        onGui(handle.InputBegan, function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1
                or input.UserInputType == Enum.UserInputType.Touch then

                dragging = true
                moved = false
                dragInput = input
                startPointer = input.Position
                startPos = target.Position

                input.Changed:Connect(function()
                    if input.UserInputState == Enum.UserInputState.End then
                        local wasTap = dragging and not moved
                        dragging = false

                        if wasTap and onTap then
                            onTap()
                        end
                    end
                end)
            end
        end)

        onGui(UserInputService.InputChanged, function(input)
            if not dragging then
                return
            end

            if input == dragInput
                or input.UserInputType == Enum.UserInputType.MouseMovement then

                local delta = input.Position - startPointer

                if delta.Magnitude > 6 then
                    moved = true
                end

                if moved then
                    local size = target.AbsoluteSize
                    target.Position = clampPosition(
                        UDim2.fromOffset(
                            startPos.X.Offset + delta.X,
                            startPos.Y.Offset + delta.Y
                        ),
                        size.X,
                        math.min(size.Y, 46)
                    )
                end
            end
        end)
    end

    makeDraggable(dragHandle, window, nil)
    makeDraggable(bubble, bubble, function()
        setMinimized(false)
    end)

    -- Cerrar ------------------------------------------------------------
    onGui(closeButton.Activated, function()
        UI.destroy()
    end)
end

function UI.update(force)
    if not UI.gui or not UI.statusLabel then
        return
    end

    local enabled = Farm.enabled
    local goal = CONFIG.Goal

    setText(UI.statusLabel, Farm.status)

    if goal > 0 then
        setText(UI.coinsLabel, string.format("Monedas: %d / %d", Farm.coins, goal))
        UI.barFill.Size = UDim2.fromScale(math.clamp(Farm.coins / goal, 0, 1), 1)
    else
        setText(UI.coinsLabel, string.format("Monedas: %d", Farm.coins))
        UI.barFill.Size = UDim2.fromScale(0, 1)
    end

    local info = "Detectadas: " .. Index.count

    if Nav.target and Nav.info and Farm.root then
        info = info .. "  ·  " .. Nav.info.name .. " a "
            .. math.floor((Farm.root.Position - Nav.info.pos).Magnitude) .. " studs"
    end

    setText(UI.infoLabel, info)

    local activeColor = enabled and COLORS.green or COLORS.off
    UI.dot.BackgroundColor3 = activeColor
    UI.bubbleStroke.Color = enabled and COLORS.green or COLORS.line

    if enabled then
        setText(UI.toggleButton, "DESACTIVAR")
        UI.toggleButton.BackgroundColor3 = COLORS.red
    else
        setText(UI.toggleButton, "ACTIVAR")
        UI.toggleButton.BackgroundColor3 = COLORS.green
    end
end

function UI.destroy()
    pcall(Farm.stop, "Inactivo")

    for _, c in ipairs(UI.conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    UI.conns = {}

    if UI.charConn then
        pcall(function()
            UI.charConn:Disconnect()
        end)
    end

    if UI.gui then
        UI.gui:Destroy()
        UI.gui = nil
    end

    _G.__CrazyFarmerCleanup = nil
end

--======================================================
-- INICIALIZACION
--======================================================

local oldGui = playerGui:FindFirstChild("CrazyFarmerGUI")
if oldGui then
    oldGui:Destroy()
end

_G.__CrazyFarmerCleanup = UI.destroy

UI.charConn = player.CharacterAdded:Connect(function(char)
    task.spawn(Farm.bindCharacter, char)
end)

if player.Character then
    task.spawn(Farm.bindCharacter, player.Character)
end

UI.build()
Farm.refreshUI(true)

print("[Crazy Farmer] v" .. CONFIG.Version .. " cargado.")
