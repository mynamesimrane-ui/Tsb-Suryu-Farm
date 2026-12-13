local Players         = game:GetService("Players")
local RunService      = game:GetService("RunService")
local UIS             = game:GetService("UserInputService")
local VIM             = game:GetService("VirtualInputManager")
local GuiService      = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local HttpService     = game:GetService("HttpService")

local lp = Players.LocalPlayer

local State = { Running = false }
local Hopping = false
local Kills, Elapsed = 0, 0
local currentTarget, targetHP, lastDamageAt = nil, 0, 0
local Blacklist = setmetatable({}, { __mode = "k" })   -- targets skipped for a while after getting stuck
local guiFrame
local UI = {}

local CFG = {
    Range       = 500,          -- only used when picking a NEW target; a locked target is never dropped for range
    Speed       = 0,            -- seconds between cycles; any number, 0 = every frame
    Burst       = 5,            -- full press rounds (M1 + keys) sent every cycle
    Mode        = "Behind",     -- Behind / Top / Below
    TargetMode  = "Auto",       -- Auto (low HP first, else nearest) / Nearest / Lowest HP
    LowPct      = 0.5,          -- Auto: a player at or below this fraction of max health counts as "low"
    StuckTime   = 8,            -- drop a target that takes no damage for this many seconds (0 = never drop)
    Humanize    = false,        -- small random timing jitter on presses
    Invisible   = true,         -- local-only avatar hide (others still see you)
    Press = {                   -- any character: these are just hotbar slots + M1 + ult key
        M1 = true, One = true, Two = true, Three = true, Four = true, G = true,
    },

    AutoHopLow  = false,        -- hop when the server has fewer than MinPlayers (off by default)
    MinPlayers  = 5,
    HopOnStaff  = true,

    Staff = {
        GroupId = 0,            -- FILL: TSB's group id (number in the group page URL)
        MinRank = 1,            -- FILL: lowest group rank that counts as staff
        UserIds = {},           -- FILL: extra user ids to treat as staff, e.g. { 12345, 67890 }
    },

    LoaderURL   = "",           -- FILL: your raw script URL, so the hub reloads + restarts after a hop
}

local KeyMap = {
    One = Enum.KeyCode.One, Two = Enum.KeyCode.Two, Three = Enum.KeyCode.Three,
    Four = Enum.KeyCode.Four, G = Enum.KeyCode.G,
}
local KeyOrder = { "One", "Two", "Three", "Four", "G" }

local Modes = {
    Behind = CFrame.new(0, 0, 3.2),
    Top    = CFrame.new(0, 6, 0) * CFrame.Angles(math.rad(-90), 0, 0),  -- above, facing down
    Below  = CFrame.new(0, -6, 0) * CFrame.Angles(math.rad(90), 0, 0),  -- under, facing up
}

-- ui hooks (filled when the UI is built)
local function setStatus(t) if UI.status then UI.status.Text = "Status: " .. t end end
local function updateKills()
    if UI.kills then UI.kills.Text = "Kills: " .. Kills end
    if UI.killsTop then UI.killsTop.Text = "Kills: " .. Kills end
end

-- core helpers
local function getRoot()
    local c = lp.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

-- alive = still a living character in the world (used to decide when the kill is done)
local function alive(c)
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    return hum ~= nil and hrp ~= nil and hum.Health > 0 and c.Parent ~= nil
end

-- canPick = allowed to become a NEW target
local function canPick(c)
    return alive(c)
        and not c:FindFirstChildOfClass("ForceField")
        and (Blacklist[c] or 0) < os.clock()
end

-- pick a new target. Auto: lowest-health "low" player first, otherwise nearest.
local function pickTarget(root)
    local nearest, nearestD = nil, math.huge
    local low, lowHP = nil, math.huge
    local lowest, lowestHP = nil, math.huge
    for _, p in ipairs(Players:GetPlayers()) do
        local c = p.Character
        if p ~= lp and canPick(c) then
            local d = (c.HumanoidRootPart.Position - root.Position).Magnitude
            if d <= CFG.Range then
                local hum = c:FindFirstChildOfClass("Humanoid")
                if d < nearestD then nearest, nearestD = c, d end
                if hum.Health < lowestHP then lowest, lowestHP = c, hum.Health end
                local pct = hum.Health / math.max(hum.MaxHealth, 1)
                if pct <= CFG.LowPct and hum.Health < lowHP then low, lowHP = c, hum.Health end
            end
        end
    end
    if CFG.TargetMode == "Nearest" then return nearest end
    if CFG.TargetMode == "Lowest HP" then return lowest end
    return low or nearest
end

local function tap(key)
    VIM:SendKeyEvent(true, key, false, game)
    VIM:SendKeyEvent(false, key, false, game)
end

-- M1 at the real cursor; skipped while the mouse is over the hub so its buttons stay clickable
local function click()
    local m = UIS:GetMouseLocation()
    if guiFrame and guiFrame.Visible then
        local g = m - GuiService:GetGuiInset()
        local p, s = guiFrame.AbsolutePosition, guiFrame.AbsoluteSize
        if g.X >= p.X and g.X <= p.X + s.X and g.Y >= p.Y and g.Y <= p.Y + s.Y then return end
    end
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, true, game, 0)
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, false, game, 0)
end

-- kill counter: counts the death of the target you're locked on to while farming
local watched = setmetatable({}, { __mode = "k" })
local function watch(char)
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum or watched[hum] then return end
    watched[hum] = true
    hum.Died:Connect(function()
        if State.Running and currentTarget == char then
            Kills = Kills + 1
            updateKills()
        end
    end)
end

local function lock(c)
    currentTarget = c
    local hum = c:FindFirstChildOfClass("Humanoid")
    targetHP = hum and hum.Health or 0
    lastDamageAt = os.clock()
    watch(c)
end

-- server hop
local function serverHop(reason)
    if Hopping then return end
    Hopping = true
    setStatus("hopping (" .. reason .. ")")

    local picked
    local ok, res = pcall(function()
        local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Desc&limit=100"):format(game.PlaceId)
        return HttpService:JSONDecode(game:HttpGet(url))
    end)
    if ok and res and res.data then
        local good, any = {}, {}
        for _, s in ipairs(res.data) do
            if s.id ~= game.JobId and s.playing and s.maxPlayers and s.playing < s.maxPlayers - 1 then
                table.insert(any, s)
                if s.playing >= CFG.MinPlayers then table.insert(good, s) end
            end
        end
        local pool = (#good > 0) and good or any
        if #pool > 0 then picked = pool[math.random(1, #pool)] end
    end

    if not picked then
        setStatus("no server found, retrying")
        task.delay(8, function() Hopping = false end)
        return
    end

    local q = queue_on_teleport or (syn and syn.queue_on_teleport) or (fluxus and fluxus.queue_on_teleport)
    if q and CFG.LoaderURL ~= "" then
        q(('(getgenv and getgenv() or _G).HubAutoStart = true loadstring(game:HttpGet("%s"))()'):format(CFG.LoaderURL))
    end

    TeleportService:TeleportToPlaceInstance(game.PlaceId, picked.id, lp)
    task.delay(15, function() Hopping = false end)   -- if the teleport failed, allow another try
end

-- staff detection
local function isStaff(p)
    if p == lp then return false end
    if table.find(CFG.Staff.UserIds, p.UserId) then return true end
    if CFG.Staff.GroupId ~= 0 then
        local ok, rank = pcall(function() return p:GetRankInGroup(CFG.Staff.GroupId) end)
        if ok and rank >= CFG.Staff.MinRank then return true end
    end
    return false
end

local function checkStaff(p)
    if isStaff(p) then
        if UI.staff then UI.staff.Text = "Staff seen: " .. p.Name end
        if CFG.HopOnStaff then serverHop("staff: " .. p.Name) end
    end
end

Players.PlayerAdded:Connect(function(p) task.spawn(checkStaff, p) end)
task.spawn(function()
    for _, p in ipairs(Players:GetPlayers()) do checkStaff(p) end
end)

-- follow loop: lock one target and stay on it until it is DEAD (or it leaves / gets stuck), then pick the next
RunService.Heartbeat:Connect(function()
    if not State.Running or Hopping then return end
    local root = getRoot()
    if not root then return end

    if currentTarget and not alive(currentTarget) then currentTarget = nil end   -- kill finished (or they left)

    if currentTarget then
        -- progress check: drop a target that takes no damage for StuckTime seconds
        local hum = currentTarget:FindFirstChildOfClass("Humanoid")
        if hum then
            if hum.Health < targetHP then
                targetHP, lastDamageAt = hum.Health, os.clock()
            elseif hum.Health > targetHP then
                targetHP = hum.Health                 -- they healed; keep going
            end
        end
        if CFG.StuckTime > 0 and os.clock() - lastDamageAt > CFG.StuckTime then
            Blacklist[currentTarget] = os.clock() + 15
            currentTarget = nil
        end
    end

    if not currentTarget then
        local t = pickTarget(root)
        if t then lock(t) end
    end

    local thrp = currentTarget and currentTarget:FindFirstChild("HumanoidRootPart")
    if thrp then
        root.CFrame = thrp.CFrame * Modes[CFG.Mode]
        root.AssemblyLinearVelocity = Vector3.zero
    end
end)

-- spam loop
task.spawn(function()
    while true do
        if State.Running and not Hopping then
            for _ = 1, CFG.Burst do
                if CFG.Press.M1 then click() end
                for _, name in ipairs(KeyOrder) do
                    if CFG.Press[name] then tap(KeyMap[name]) end
                end
            end
        end
        task.wait(CFG.Speed + (CFG.Humanize and math.random() * 0.03 or 0))
    end
end)

-- hop when the server is too empty (only if enabled)
task.spawn(function()
    task.wait(10)
    while true do
        if State.Running and CFG.AutoHopLow and not Hopping and #Players:GetPlayers() < CFG.MinPlayers then
            serverHop("server under " .. CFG.MinPlayers)
        end
        task.wait(5)
    end
end)

-- local-only avatar hide
local function applyInvisible(char)
    for _, d in ipairs(char:GetDescendants()) do
        if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" then
            d.LocalTransparencyModifier = 1
        elseif d:IsA("Decal") or d:IsA("Texture") then
            d.Transparency = 1
        end
    end
    local hum = char:FindFirstChildOfClass("Humanoid")
    if hum then hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None end
end

RunService.RenderStepped:Connect(function()
    if State.Running and CFG.Invisible and lp.Character then applyInvisible(lp.Character) end
end)

-- ===================== UI =====================
local theme = {
    bg = Color3.fromRGB(18, 18, 24), side = Color3.fromRGB(24, 24, 32), row = Color3.fromRGB(32, 32, 42),
    accent = Color3.fromRGB(88, 112, 255), text = Color3.fromRGB(235, 235, 242), dim = Color3.fromRGB(150, 150, 165),
    on = Color3.fromRGB(46, 160, 90), off = Color3.fromRGB(70, 70, 82),
}

local function make(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end
local function round(o, r) make("UICorner", { CornerRadius = UDim.new(0, r or 6) }, o) end

local gui = make("ScreenGui", { Name = "TSBHub", ResetOnSpawn = false, DisplayOrder = 999 },
    (gethui and gethui()) or game:GetService("CoreGui"))

local main = make("Frame", {
    Size = UDim2.fromOffset(500, 320), Position = UDim2.new(0.5, -250, 0.5, -160),
    BackgroundColor3 = theme.bg, BorderSizePixel = 0,
}, gui)
round(main, 10)
guiFrame = main

local top = make("Frame", {
    Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = theme.side, BorderSizePixel = 0, Active = true,
}, main)
round(top, 10)
make("TextLabel", {
    Size = UDim2.new(0.5, 0, 1, 0), Position = UDim2.fromOffset(12, 0), BackgroundTransparency = 1,
    Text = "TSB Hub", TextColor3 = theme.text, Font = Enum.Font.GothamBold, TextSize = 14,
    TextXAlignment = Enum.TextXAlignment.Left,
}, top)
UI.killsTop = make("TextLabel", {
    Size = UDim2.fromOffset(100, 34), Position = UDim2.new(1, -150, 0, 0), BackgroundTransparency = 1,
    Text = "Kills: 0", TextColor3 = theme.accent, Font = Enum.Font.GothamBold, TextSize = 12,
    TextXAlignment = Enum.TextXAlignment.Right,
}, top)
local minBtn = make("TextButton", {
    Size = UDim2.fromOffset(28, 22), Position = UDim2.new(1, -36, 0, 6), BackgroundColor3 = theme.row,
    Text = "-", TextColor3 = theme.text, Font = Enum.Font.GothamBold, TextSize = 14, AutoButtonColor = false,
}, top)
round(minBtn, 5)

local body = make("Frame", {
    Size = UDim2.new(1, 0, 1, -34), Position = UDim2.fromOffset(0, 34), BackgroundTransparency = 1,
}, main)
local side = make("Frame", {
    Size = UDim2.new(0, 110, 1, 0), BackgroundColor3 = theme.side, BorderSizePixel = 0,
}, body)
make("UIListLayout", { Padding = UDim.new(0, 4) }, side)
make("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, side)
local content = make("Frame", {
    Size = UDim2.new(1, -110, 1, 0), Position = UDim2.fromOffset(110, 0), BackgroundTransparency = 1,
}, body)

minBtn.MouseButton1Click:Connect(function()
    body.Visible = not body.Visible
    main.Size = body.Visible and UDim2.fromOffset(500, 320) or UDim2.fromOffset(500, 34)
end)

local pages, tabBtns = {}, {}
local function showPage(name)
    for n, p in pairs(pages) do p.Visible = (n == name) end
    for n, b in pairs(tabBtns) do b.BackgroundColor3 = (n == name) and theme.accent or theme.row end
end

local function newPage(name)
    local b = make("TextButton", {
        Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = theme.row, Text = name, TextColor3 = theme.text,
        Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = false,
    }, side)
    round(b, 6)
    local p = make("ScrollingFrame", {
        Size = UDim2.new(1, -16, 1, -16), Position = UDim2.fromOffset(8, 8), BackgroundTransparency = 1,
        BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(),
        AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false,
    }, content)
    make("UIListLayout", { Padding = UDim.new(0, 6) }, p)
    pages[name], tabBtns[name] = p, b
    b.MouseButton1Click:Connect(function() showPage(name) end)
    return p
end

local function row(page, h)
    local r = make("Frame", { Size = UDim2.new(1, -6, 0, h or 34), BackgroundColor3 = theme.row, BorderSizePixel = 0 }, page)
    round(r, 6)
    return r
end

local function rowLabel(r, text, reserve)
    return make("TextLabel", {
        Size = UDim2.new(1, -(reserve or 120), 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
        Text = text, TextColor3 = theme.text, Font = Enum.Font.Gotham, TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, r)
end

local function addToggle(page, text, default, cb)
    local r = row(page)
    rowLabel(r, text)
    local sw = make("TextButton", {
        Size = UDim2.fromOffset(40, 20), Position = UDim2.new(1, -50, 0.5, -10), Text = "", AutoButtonColor = false,
    }, r)
    round(sw, 10)
    local knob = make("Frame", { Size = UDim2.fromOffset(16, 16), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, sw)
    round(knob, 8)
    local state = default
    local function set(v, silent)
        state = v
        sw.BackgroundColor3 = v and theme.on or theme.off
        knob.Position = v and UDim2.fromOffset(22, 2) or UDim2.fromOffset(2, 2)
        if not silent then cb(v) end
    end
    sw.MouseButton1Click:Connect(function() set(not state) end)
    set(default, true)
    return set
end

local function addBox(page, text, default, cb)
    local r = row(page)
    rowLabel(r, text)
    local tb = make("TextBox", {
        Size = UDim2.fromOffset(100, 22), Position = UDim2.new(1, -110, 0.5, -11), BackgroundColor3 = theme.bg,
        TextColor3 = theme.text, Text = tostring(default), ClearTextOnFocus = false, Font = Enum.Font.Gotham, TextSize = 12,
    }, r)
    round(tb, 5)
    tb.FocusLost:Connect(function() tb.Text = tostring(cb(tb.Text)) end)
end

local function addSelect(page, text, opts, default, cb)
    local r = row(page)
    rowLabel(r, text, 200)
    local holder = make("Frame", {
        Size = UDim2.fromOffset(186, 22), Position = UDim2.new(1, -192, 0.5, -11), BackgroundTransparency = 1,
    }, r)
    make("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4) }, holder)
    local btns = {}
    local w = math.floor((186 - 4 * (#opts - 1)) / #opts)
    local function refresh(sel)
        for n, b in pairs(btns) do b.BackgroundColor3 = (n == sel) and theme.accent or theme.bg end
    end
    for _, o in ipairs(opts) do
        local b = make("TextButton", {
            Size = UDim2.fromOffset(w, 22), BackgroundColor3 = theme.bg, Text = o, TextColor3 = theme.text,
            Font = Enum.Font.GothamBold, TextSize = 11, AutoButtonColor = false,
        }, holder)
        round(b, 5)
        b.MouseButton1Click:Connect(function() refresh(o) cb(o) end)
        btns[o] = b
    end
    refresh(default)
end

local function addButton(page, text, cb)
    local b = make("TextButton", {
        Size = UDim2.new(1, -6, 0, 32), BackgroundColor3 = theme.accent, Text = text, TextColor3 = Color3.new(1, 1, 1),
        Font = Enum.Font.GothamBold, TextSize = 13, AutoButtonColor = false,
    }, page)
    round(b, 6)
    b.MouseButton1Click:Connect(cb)
end

local function addLabel(page, text)
    local r = row(page, 26)
    return make("TextLabel", {
        Size = UDim2.new(1, -20, 1, 0), Position = UDim2.fromOffset(10, 0), BackgroundTransparency = 1,
        Text = text, TextColor3 = theme.dim, Font = Enum.Font.Gotham, TextSize = 12,
        TextXAlignment = Enum.TextXAlignment.Left,
    }, r)
end

local function num(text, fallback, minV)
    local n = tonumber(text)
    if n and n == n then return math.max(n, minV or -math.huge) end
    return fallback
end

-- pages
local pFarm   = newPage("Farm")
local pCombat = newPage("Combat")
local pServer = newPage("Server")
local pInfo   = newPage("Info")

local farmSet
local function setRunning(on, fromUI)
    State.Running = on
    if not on then currentTarget = nil end
    setStatus(on and "farming" or "idle")
    if not fromUI and farmSet then farmSet(on, true) end
end

-- Farm
farmSet = addToggle(pFarm, "Auto Farm", false, function(v) setRunning(v, true) end)
addSelect(pFarm, "Position", { "Behind", "Top", "Below" }, CFG.Mode, function(v) CFG.Mode = v end)
addSelect(pFarm, "Target", { "Auto", "Nearest", "Lowest HP" }, CFG.TargetMode, function(v)
    CFG.TargetMode = v
    currentTarget = nil          -- re-pick under the new rule
end)
addBox(pFarm, "Low HP below (%)", math.floor(CFG.LowPct * 100), function(t)
    local p = num(t, CFG.LowPct * 100, 1)
    CFG.LowPct = math.min(p, 100) / 100
    return math.floor(CFG.LowPct * 100)
end)
addBox(pFarm, "Drop if no dmg (sec)", CFG.StuckTime, function(t) CFG.StuckTime = num(t, CFG.StuckTime, 0) return CFG.StuckTime end)
addBox(pFarm, "Range (studs)", CFG.Range, function(t) CFG.Range = num(t, CFG.Range, 1) return CFG.Range end)
addBox(pFarm, "Speed (sec)", CFG.Speed, function(t) CFG.Speed = num(t, CFG.Speed, 0) return CFG.Speed end)
addBox(pFarm, "Burst (rounds/cycle)", CFG.Burst, function(t)
    CFG.Burst = math.clamp(math.floor(num(t, CFG.Burst, 1)), 1, 50)   -- capped so the client doesn't freeze
    return CFG.Burst
end)
UI.target = addLabel(pFarm, "Target: none")
UI.kills  = addLabel(pFarm, "Kills: 0")
UI.time   = addLabel(pFarm, "Time: 00:00   |   Kills/hr: 0")
UI.status = addLabel(pFarm, "Status: idle")

-- Combat (works with any character: these are just slots and keys)
addToggle(pCombat, "M1", CFG.Press.M1, function(v) CFG.Press.M1 = v end)
addToggle(pCombat, "Move 1", CFG.Press.One, function(v) CFG.Press.One = v end)
addToggle(pCombat, "Move 2", CFG.Press.Two, function(v) CFG.Press.Two = v end)
addToggle(pCombat, "Move 3", CFG.Press.Three, function(v) CFG.Press.Three = v end)
addToggle(pCombat, "Move 4", CFG.Press.Four, function(v) CFG.Press.Four = v end)
addToggle(pCombat, "Spam G (ult)", CFG.Press.G, function(v) CFG.Press.G = v end)
addToggle(pCombat, "Humanize timing", CFG.Humanize, function(v) CFG.Humanize = v end)
addToggle(pCombat, "Hide my avatar (local only)", CFG.Invisible, function(v) CFG.Invisible = v end)

-- Server
addToggle(pServer, "Hop when staff joins", CFG.HopOnStaff, function(v) CFG.HopOnStaff = v end)
addToggle(pServer, "Hop if server is small", CFG.AutoHopLow, function(v) CFG.AutoHopLow = v end)
addBox(pServer, "Min players", CFG.MinPlayers, function(t)
    CFG.MinPlayers = math.floor(num(t, CFG.MinPlayers, 1))
    return CFG.MinPlayers
end)
UI.players = addLabel(pServer, "Players: " .. #Players:GetPlayers())
UI.staff   = addLabel(pServer, "Staff seen: none")
addButton(pServer, "Hop to another server now", function() serverHop("manual") end)

-- Info
addLabel(pInfo, "RightControl: start / stop farm")
addLabel(pInfo, "RightShift: hide / show hub")
addLabel(pInfo, "Works with any TSB character")
addLabel(pInfo, "Finishes each target before the next one")
addLabel(pInfo, "Kills = deaths of your locked target")

showPage("Farm")

-- drag (mouse + touch)
local dragging, dragStart, startPos
top.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        dragging, dragStart, startPos = true, input.Position, main.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)
UIS.InputChanged:Connect(function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
                  or input.UserInputType == Enum.UserInputType.Touch) then
        local d = input.Position - dragStart
        main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
    end
end)

-- hotkeys
UIS.InputBegan:Connect(function(i, gp)
    if gp then return end
    if i.KeyCode == Enum.KeyCode.RightControl then setRunning(not State.Running)
    elseif i.KeyCode == Enum.KeyCode.RightShift then main.Visible = not main.Visible end
end)

-- stats refresh
task.spawn(function()
    while true do
        if State.Running then Elapsed = Elapsed + 1 end
        local m, s = math.floor(Elapsed / 60), Elapsed % 60
        local perHr = Elapsed > 0 and math.floor(Kills / (Elapsed / 3600)) or 0
        if UI.time then UI.time.Text = ("Time: %02d:%02d   |   Kills/hr: %d"):format(m, s, perHr) end
        if UI.players then UI.players.Text = "Players: " .. #Players:GetPlayers() end
        if UI.target then
            local hum = currentTarget and currentTarget:FindFirstChildOfClass("Humanoid")
            UI.target.Text = hum
                and ("Target: %s  (%d/%d HP)"):format(currentTarget.Name, math.floor(hum.Health), math.floor(hum.MaxHealth))
                or "Target: none"
        end
        task.wait(1)
    end
end)

-- resume after a server hop
local env = (getgenv and getgenv()) or _G
if env.HubAutoStart then
    env.HubAutoStart = nil
    task.delay(6, function()
        setRunning(true)
    end)
end
