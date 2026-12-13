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
    Range = 500,
    Speed = 0.01,              -- seconds between press cycles (editable in the GUI)
    Mode  = "Behind",          -- Behind / Top / Below (selectable in the GUI)
    M1    = true,              -- M1 click every cycle
    Moves = {                  -- slot = cooldown in seconds. FILL: real cooldowns for the current patch
        [Enum.KeyCode.One]   = 6,
        [Enum.KeyCode.Two]   = 8,
        [Enum.KeyCode.Three] = 10,
        [Enum.KeyCode.Four]  = 12,
    },
}

-- where you sit relative to the target for each mode
local Modes = {
    Behind = CFrame.new(0, 0, 3.2),
    Top    = CFrame.new(0, 6, 0) * CFrame.Angles(math.rad(-90), 0, 0),  -- above, facing down
    Below  = CFrame.new(0, -6, 0) * CFrame.Angles(math.rad(90), 0, 0),  -- under, facing up
}

local Ult = {
    Key        = Enum.KeyCode.G,   -- ult key
    AutoTwo    = true,             -- script presses 2 itself after G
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

local function tap(key)
    VIM:SendKeyEvent(true, key, false, game)
    VIM:SendKeyEvent(false, key, false, game)
end

-- M1 at the real cursor; skipped while the mouse is over the GUI so STOP stays clickable
local function click()
    local m = UIS:GetMouseLocation()
    if guiFrame then
        local g = m - GuiService:GetGuiInset()
        local p, s = guiFrame.AbsolutePosition, guiFrame.AbsoluteSize
        if g.X >= p.X and g.X <= p.X + s.X and g.Y >= p.Y and g.Y <= p.Y + s.Y then return end
    end
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, true, game, 0)
    VIM:SendMouseButtonEvent(m.X, m.Y, 0, false, game, 0)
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

-- meter full: press G, then 2, then hop
local function runUlt()
    State.Ult = true
    tap(Ult.Key)
    State.UltActive = true
    if Ult.AutoTwo then
        task.wait(Ult.PressDelay)
        if not State.Running then State.Ult, State.UltActive = false, false return end
        tap(Enum.KeyCode.Two)
        hopAndVoid()
    end
    -- AutoTwo off: the input hook below starts the hop when you press 2 yourself
end

-- manual play: G arms the ult, 2 while armed starts the hop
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

-- follow target using the selected mode
RunService.Heartbeat:Connect(function()
    if not State.Running or State.Ult then return end
    local root = getRoot()
    if not root then return end
    local t = getTarget(root)
    local thrp = t and t:FindFirstChild("HumanoidRootPart")
    if thrp then
        root.CFrame = thrp.CFrame * Modes[CFG.Mode]
        root.AssemblyLinearVelocity = Vector3.zero
    end
end)

-- M1 + moves 1/2/3/4, paced by CFG.Speed
task.spawn(function()
    local nextUse = {}
    while true do
        if State.Running and not State.Ult then
            if CFG.M1 then click() end
            local now = os.clock()
            for key, cd in pairs(CFG.Moves) do
                if now >= (nextUse[key] or 0) then
                    tap(key)
                    nextUse[key] = now + cd
                end
            end
        end
        task.wait(CFG.Speed)
    end
end)

-- auto Suiryu + auto ult (G)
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
frame.Size = UDim2.fromOffset(210, 156)
frame.Position = UDim2.new(0, 20, 0.5, -78)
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

-- mode selector: Behind / Top / Below
local modeNames = { "Behind", "Top", "Below" }
local modeButtons = {}
local function refreshModes()
    for name, b in pairs(modeButtons) do
        b.BackgroundColor3 = (CFG.Mode == name) and Color3.fromRGB(70, 110, 220) or Color3.fromRGB(44, 44, 52)
    end
end

for i, name in ipairs(modeNames) do
    local b = Instance.new("TextButton")
    b.Size = UDim2.fromOffset(60, 24)
    b.Position = UDim2.fromOffset(10 + (i - 1) * 64, 36)
    b.TextColor3 = Color3.new(1, 1, 1)
    b.Font = Enum.Font.GothamBold
    b.TextSize = 12
    b.Text = name
    b.Parent = frame
    Instance.new("UICorner", b).CornerRadius = UDim.new(0, 5)
    b.MouseButton1Click:Connect(function()
        CFG.Mode = name
        refreshModes()
    end)
    modeButtons[name] = b
end
refreshModes()

-- speed textbox
local speedLabel = Instance.new("TextLabel")
speedLabel.Size = UDim2.fromOffset(80, 24)
speedLabel.Position = UDim2.fromOffset(10, 68)
speedLabel.BackgroundTransparency = 1
speedLabel.Text = "Speed (sec)"
speedLabel.TextColor3 = Color3.fromRGB(200, 200, 210)
speedLabel.Font = Enum.Font.Gotham
speedLabel.TextSize = 12
speedLabel.TextXAlignment = Enum.TextXAlignment.Left
speedLabel.Parent = frame

local speedBox = Instance.new("TextBox")
speedBox.Size = UDim2.fromOffset(100, 24)
speedBox.Position = UDim2.fromOffset(100, 68)
speedBox.BackgroundColor3 = Color3.fromRGB(44, 44, 52)
speedBox.TextColor3 = Color3.new(1, 1, 1)
speedBox.PlaceholderText = "0.01"
speedBox.Text = tostring(CFG.Speed)
speedBox.ClearTextOnFocus = false
speedBox.Font = Enum.Font.Gotham
speedBox.TextSize = 12
speedBox.Parent = frame
Instance.new("UICorner", speedBox).CornerRadius = UDim.new(0, 5)

speedBox.FocusLost:Connect(function()
    local n = tonumber(speedBox.Text)
    if n then CFG.Speed = math.clamp(n, 0.001, 5) end
    speedBox.Text = tostring(CFG.Speed)
end)

local btn = Instance.new("TextButton")
btn.Size = UDim2.new(1, -20, 0, 32)
btn.Position = UDim2.fromOffset(10, 100)
btn.BackgroundColor3 = Color3.fromRGB(46, 160, 90)
btn.TextColor3 = Color3.new(1, 1, 1)
btn.Font = Enum.Font.GothamBold
btn.TextSize = 14
btn.Text = "START"
btn.Parent = frame
Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)

local status = Instance.new("TextLabel")
status.Size = UDim2.new(1, 0, 0, 16)
status.Position = UDim2.fromOffset(0, 136)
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
    status.Text = not State.Running and "idle"
        or (State.Ult and "ult" or ("farming - " .. CFG.Mode))
end)
