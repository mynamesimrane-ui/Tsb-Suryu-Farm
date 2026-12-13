local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS        = game:GetService("UserInputService")
local VIM        = game:GetService("VirtualInputManager")
local RS         = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")

local lp      = Players.LocalPlayer
local State   = { Running = false, Ult = false, UltActive = false }
local Hopping = false
local guiFrame -- assigned when the GUI is built

local CFG = {
    Range          = 500,
    Offset         = CFrame.new(0, -6, 0) * CFrame.Angles(math.rad(90), 0, 0), -- under the target, facing up
    ClicksPerFrame = 3,        -- M1s per Heartbeat; lower if you lag or get kicked
    Moves = {                  -- FILL: cooldowns (seconds) per slot, current patch
        [Enum.KeyCode.One]   = 6,
        [Enum.KeyCode.Three] = 10,
        [Enum.KeyCode.Four]  = 12,
    },
}

local Ult = {
    Key        = Enum.KeyCode.G,   -- FILL: confirm ult key
    PressDelay = 0.4,              -- wait after G before pressing 2
    HopDelay   = 0.12,
    Behind     = CFrame.new(0, 0, 3),
    VoidY      = workspace.FallenPartsDestroyHeight + 20,
}

-- helpers
local function getRoot()
    local c = lp.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function getTarget(root)
    local best, bestDist = nil, CFG.Range
    for _, p in ipairs(Players:GetPlayers()) do
        local c = p.Character
        local hum = c and c:FindFirstChildOfClass("Humanoid")
        local hrp = c and c:FindFirstChild("HumanoidRootPart")
        if p ~= lp and hum and hrp and hum.Health > 0
           and not c:FindFirstChildOfClass("ForceField") then
            local d = (hrp.Position - root.Position).Magnitude
            if d < bestDist then best, bestDist = c, d end
        end
    end
    return best
end

local function livePlayers()
    local list = {}
    for _, p in ipairs(Players:GetPlayers()) do
        local c = p.Character
        local h = c and c:FindFirstChildOfClass("Humanoid")
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if p ~= lp and h and r and h.Health > 0 then table.insert(list, r) end
    end
    return list
end

local function mouseOverGui()
    if not guiFrame then return false end
    local m = UIS:GetMouseLocation() - GuiService:GetGuiInset()
    local p, s = guiFrame.AbsolutePosition, guiFrame.AbsoluteSize
    return m.X >= p.X and m.X <= p.X + s.X and m.Y >= p.Y and m.Y <= p.Y + s.Y
end

local function click()
    if mouseOverGui() then return end          -- never click the GUI itself
    local m = UIS:GetMouseLocation()
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, true, game, 0)
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, false, game, 0)
end

local function tap(key)
    VIM:SendKeyEvent(true, key, false, game)
    VIM:SendKeyEvent(false, key, false, game)
end

-- FILL: ult meter. Return true when full.
local function ultReady()
    local gui = lp:FindFirstChild("PlayerGui")
    local meter = gui and gui:FindFirstChild("UltimateBar", true)   -- FILL: real name/path
    return meter ~= nil and meter.Size.X.Scale >= 0.99               -- FILL: match how it fills
end

-- FILL: auto switch to Suiryu (needs your spy output)
local function isSuiryu()
    return lp:GetAttribute("Character") == "Suiryu"                 -- FILL: real attribute/value
end

local function ensureSuiryu()
    if isSuiryu() then return end
    local remote = RS:FindFirstChild("SelectCharacter", true)       -- FILL: real remote path
    if remote then remote:FireServer("Suiryu") end                  -- FILL: real args
    task.wait(1)
end

-- ult: hop behind every player one by one, then void
local function hopAndVoid()
    if Hopping then return end
    Hopping = true
    State.Ult = true

    for _, hrp in ipairs(livePlayers()) do
        local root = getRoot()
        if not root or not State.Running then break end
        if hrp.Parent then
            root.CFrame = hrp.CFrame * Ult.Behind
            root.AssemblyLinearVelocity = Vector3.zero
            task.wait(Ult.HopDelay)
        end
    end

    local root = getRoot()
    if root and State.Running then
        root.CFrame = CFrame.new(root.Position.X, Ult.VoidY, root.Position.Z)
    end

    -- respawn or STOP releases the lock; timeout is a safety net
    local t0 = os.clock()
    while Hopping and os.clock() - t0 < 10 do task.wait(0.1) end
    State.Ult, State.UltActive, Hopping = false, false, false
    if State.Running then ensureSuiryu() end
end

-- meter full: G, then 2, then hop
local function runUlt()
    State.Ult = true
    tap(Ult.Key)
    State.UltActive = true
    task.wait(Ult.PressDelay)
    if not State.Running then State.Ult, State.UltActive = false, false return end
    tap(Enum.KeyCode.Two)
    hopAndVoid()
end

-- manual play: G marks the ult as active, 2 while active starts the hop
UIS.InputBegan:Connect(function(input)
    if not State.Running then return end
    if input.KeyCode == Ult.Key and ultReady() then
        State.UltActive = true
    elseif input.KeyCode == Enum.KeyCode.Two and State.UltActive and not Hopping then
        task.spawn(hopAndVoid)
    end
end)

lp.CharacterAdded:Connect(function()
    State.Ult, State.UltActive, Hopping = false, false, false
end)

-- follow target (under it)
RunService.Heartbeat:Connect(function()
    if not State.Running or State.Ult then return end
    local root = getRoot()
    if not root then return end
    local t = getTarget(root)
    local thrp = t and t:FindFirstChild("HumanoidRootPart")
    if thrp then
        root.CFrame = thrp.CFrame * CFG.Offset
        root.AssemblyLinearVelocity = Vector3.zero
    end
end)

-- M1 spam + moves on cooldown
local nextUse = {}
RunService.Heartbeat:Connect(function()
    if not State.Running or State.Ult then return end
    for _ = 1, CFG.ClicksPerFrame do click() end
    local now = os.clock()
    for key, cd in pairs(CFG.Moves) do
        if now >= (nextUse[key] or 0) then
            tap(key)
            nextUse[key] = now + cd
        end
    end
end)

-- auto Suiryu + auto ult
task.spawn(function()
    while true do
        if State.Running and not State.Ult then
            ensureSuiryu()
            if State.Running and ultReady() then runUlt() end
        end
        task.wait(0.25)
    end
end)

-- avatar invisibility (client side only)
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
    if State.Running and lp.Character then applyInvisible(lp.Character) end
end)

-- GUI
local gui = Instance.new("ScreenGui")
gui.Name = "SuiryuFarm"
gui.ResetOnSpawn = false
gui.DisplayOrder = 999
gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(190, 92)
frame.Position = UDim2.new(0, 20, 0.5, -46)
frame.BackgroundColor3 = Color3.fromRGB(24, 24, 28)
frame.BorderSizePixel = 0
frame.Parent = gui
guiFrame = frame
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 8)

local bar = Instance.new("Frame")
bar.Size = UDim2.new(1, 0, 0, 28)
bar.BackgroundColor3 = Color3.fromRGB(34, 34, 40)
bar.BorderSizePixel = 0
bar.Active = true
bar.Parent = frame
Instance.new("UICorner", bar).CornerRadius = UDim.new(0, 8)

local title = Instance.new("TextLabel")
title.Size = UDim2.fromScale(1, 1)
title.BackgroundTransparency = 1
title.Text = "Suiryu Farm  (drag)"
title.TextColor3 = Color3.fromRGB(235, 235, 240)
title.Font = Enum.Font.GothamBold
title.TextSize = 13
title.Parent = bar

local btn = Instance.new("TextButton")
btn.Size = UDim2.new(1, -20, 0, 32)
btn.Position = UDim2.fromOffset(10, 36)
btn.BackgroundColor3 = Color3.fromRGB(46, 160, 90)
btn.TextColor3 = Color3.new(1, 1, 1)
btn.Font = Enum.Font.GothamBold
btn.TextSize = 14
btn.Text = "START"
btn.Parent = frame
Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)

local status = Instance.new("TextLabel")
status.Size = UDim2.new(1, 0, 0, 16)
status.Position = UDim2.fromOffset(0, 72)
status.BackgroundTransparency = 1
status.Text = "idle"
status.TextColor3 = Color3.fromRGB(150, 150, 160)
status.Font = Enum.Font.Gotham
status.TextSize = 11
status.Parent = frame

-- drag (mouse + touch)
local dragging, dragStart, startPos
bar.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
       or input.UserInputType == Enum.UserInputType.Touch then
        dragging, dragStart, startPos = true, input.Position, frame.Position
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then dragging = false end
        end)
    end
end)

UIS.InputChanged:Connect(function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
                  or input.UserInputType == Enum.UserInputType.Touch) then
        local d = input.Position - dragStart
        frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                                   startPos.Y.Scale, startPos.Y.Offset + d.Y)
    end
end)

local function setRunning(on)
    State.Running = on
    if not on then
        State.Ult, State.UltActive, Hopping = false, false, false
    end
    btn.Text = on and "STOP" or "START"
    btn.BackgroundColor3 = on and Color3.fromRGB(190, 60, 60) or Color3.fromRGB(46, 160, 90)
end

btn.MouseButton1Click:Connect(function() setRunning(not State.Running) end)
UIS.InputBegan:Connect(function(i, gp)
    if not gp and i.KeyCode == Enum.KeyCode.RightControl then setRunning(not State.Running) end
end)

RunService.Heartbeat:Connect(function()
    status.Text = not State.Running and "idle" or (State.Ult and "ult" or "farming")
end)