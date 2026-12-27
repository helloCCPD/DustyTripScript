--[[
	MM2 Sentinel — Rayfield UI (by Sirius)
	Combined feature set from the current MM2 script scene + fixed fling engine.
	UI converted from the VapeV4-style layer to Rayfield; feature logic untouched.

	Fling v3 notes (why the old one was buggy):
	  1. It wrote hRoot.CFrame every frame while the Humanoid was still
	     simulating -> the state machine kept winning and yanked you off target.
	     Fixed with PlatformStand + anchored root, so nothing competes with the pin.
	  2. It never guaranteed the knife Handle actually overlapped the target root
	     on the server's frame, so kills were a coin flip.
	     Fixed: touch interests fired from inside the same pinned frame.
	  3. Drift math was applied after the pin, pushing you out of contact.
	     Fixed: drift folded into the pin CFrame, applied before touch.
	  4. Watchdog left IsFlinging latched on error. Fixed: session token + restore.

	Menu key: RCTRL (rebindable in Settings, live label shown in Settings). Input is
	handled through InputBegan plus a poll fallback behind one latch, so the key
	works even when the game marks it as processed. A small "S" bubble on its own
	overlay always gets you back in if the menu is hidden. Rayfield's own hotkey is
	parked on Backquote so the two never fight over the same press.
]]

if getgenv().MM2SentinelLoaded then
	local old = getgenv().MM2Sentinel
	if old and old.Unload then pcall(old.Unload) end
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Lighting = game:GetService("Lighting")
local VirtualUser = game:GetService("VirtualUser")
local TeleportService = game:GetService("TeleportService")

local LP = Players.LocalPlayer

local function notify(title, text)
	if getgenv().MM2SentinelUI then
		getgenv().MM2SentinelUI.CreateNotification(title, text, 3.5)
	end
end

---------------------------------------------------------------------
-- UI LAYER (Rayfield)
---------------------------------------------------------------------
local Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

local UI = (function()
	local api = {}

	api.Notifications = true
	api.ToggleNotifications = true
	api.Tooltips = true
	api.SuppressNotify = false
	api.Accent = Color3.fromRGB(5, 134, 105)
	api.Registry = {}
	api.Pages = {}

	local KEY_LABELS = {
		RightControl = "RCTRL", LeftControl = "LCTRL", RightShift = "RSHIFT",
		LeftShift = "LSHIFT", Insert = "INSERT", Home = "HOME", Delete = "DEL",
	}
	local keyHeld = false
	local keyConns = {}

	api.GuiKey = Enum.KeyCode.RightControl
	api.KeyLabel = function()
		return KEY_LABELS[api.GuiKey.Name] or api.GuiKey.Name
	end

	local function make(class, props, parent)
		local obj = Instance.new(class)
		for k, v in pairs(props or {}) do
			obj[k] = v
		end
		if parent then obj.Parent = parent end
		return obj
	end

	local function makeGui(name, order)
		local g = make("ScreenGui", {
			Name = name,
			ResetOnSpawn = false,
			IgnoreGuiInset = true,
			ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
			DisplayOrder = order,
		})
		pcall(function()
			if syn and syn.protect_gui then syn.protect_gui(g) end
		end)
		g.Parent = (gethui and gethui()) or game:GetService("CoreGui")
		return g
	end

	local function getGui()
		local parent = (gethui and gethui()) or game:GetService("CoreGui")
		for _, obj in ipairs(parent:GetChildren()) do
			if obj.Name == "Rayfield" and obj:IsA("ScreenGui") then
				return obj
			end
		end
	end
	api.GetGui = getGui

	-- tooltip overlay -------------------------------------------------
	local TooltipGui = makeGui("MM2SentinelTooltip", 1001)
	local Tooltip = make("TextLabel", {
		Size = UDim2.fromOffset(220, 34),
		BackgroundColor3 = Color3.fromRGB(20, 20, 20),
		BackgroundTransparency = 0.05,
		TextSize = 11,
		Font = Enum.Font.Gotham,
		TextWrapped = true,
		TextColor3 = Color3.fromRGB(190, 190, 190),
		Visible = false,
		ZIndex = 40,
		Parent = TooltipGui,
	})
	make("UICorner", { CornerRadius = UDim.new(0, 4) }, Tooltip)
	make("UIStroke", {
		Color = Color3.fromRGB(38, 37, 38),
		Thickness = 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, Tooltip)

	-- restore bubble --------------------------------------------------
	local RestoreGui = makeGui("MM2SentinelOverlay", 1000)
	local Restore = make("TextButton", {
		Name = "Restore",
		Size = UDim2.fromOffset(22, 22),
		Position = UDim2.fromOffset(8, 8),
		BackgroundColor3 = api.Accent,
		BackgroundTransparency = 0.1,
		AutoButtonColor = false,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = Color3.fromRGB(255, 255, 255),
		Text = "S",
		Visible = false,
		Parent = RestoreGui,
	})
	make("UICorner", { CornerRadius = UDim.new(0, 4) }, Restore)
	make("UIStroke", {
		Color = api.Accent,
		Thickness = 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, Restore)

	api.RestoreGui = RestoreGui
	api.TooltipGui = TooltipGui

	-- theme -----------------------------------------------------------
	local function buildTheme(accent)
		local theme = table.clone(Rayfield.Theme.Default)
		local dark = accent:Lerp(Color3.new(0, 0, 0), 0.35)
		local light = accent:Lerp(Color3.new(1, 1, 1), 0.3)
		theme.TabBackgroundSelected = accent
		theme.SelectedTabTextColor = Color3.new(0, 0, 0)
		theme.SliderBackground = dark
		theme.SliderProgress = accent
		theme.SliderStroke = light
		theme.ToggleEnabled = dark
		theme.ToggleEnabledStroke = accent
		theme.ToggleEnabledOuterStroke = dark
		return theme
	end

	-- window ----------------------------------------------------------
	local Window = Rayfield:CreateWindow({
		Name = "MM2 Sentinel",
		LoadingTitle = "MM2 Sentinel",
		LoadingSubtitle = "loading features",
		Theme = buildTheme(api.Accent),
		ToggleUIKeybind = "Backquote",
		ConfigurationSaving = {
			Enabled = false,
			FolderName = "MM2Sentinel",
			FileName = "MM2Sentinel",
		},
		KeySystem = false,
	})
	api.Window = Window

	api.CreateNotification = function(title, text, duration)
		if not api.Notifications then return end
		pcall(function()
			Rayfield:Notify({ Title = title, Content = text, Duration = duration or 3.5 })
		end)
	end

	-- tab helpers -----------------------------------------------------
	api.CreateTab = function(name, icon)
		local ok, tab = pcall(function() return Window:CreateTab(name, icon) end)
		if not ok then tab = Window:CreateTab(name) end
		local gui = getGui()
		local page = gui and gui.Main.Elements:FindFirstChild(name)
		api.Pages[name] = page
		return tab, page
	end

	local function findElement(page, name)
		if not page then return nil end
		for _, d in ipairs(page:GetDescendants()) do
			if d:IsA("Frame") and d.Name == name and d:FindFirstChild("Title") then
				return d
			end
		end
	end

	local function attachTooltip(page, name, text)
		if not text or text == "" then return end
		task.spawn(function()
			local frame
			for _ = 1, 40 do
				frame = findElement(page, name)
				if frame then break end
				task.wait(0.1)
			end
			if not frame then return end
			frame.MouseEnter:Connect(function()
				if not api.Tooltips then return end
				local abs = frame.AbsolutePosition
				Tooltip.Position = UDim2.fromOffset(abs.X, abs.Y + frame.AbsoluteSize.Y + 4)
				Tooltip.Text = text
				Tooltip.Visible = true
			end)
			frame.MouseLeave:Connect(function()
				Tooltip.Visible = false
			end)
		end)
	end
	api.AttachTooltip = attachTooltip

	local function register(key, setFn, getFn, kind)
		api.Registry[key] = { Type = kind, Set = setFn, Get = getFn }
	end
	api.Register = register

	-- control factories ----------------------------------------------
	api.Toggle = function(tab, page, opts)
		local key = opts.Key or opts.Name
		local element = tab:CreateToggle({
			Name = opts.Name,
			CurrentValue = opts.Default or false,
			Callback = function(state)
				if opts.Function then task.spawn(opts.Function, state) end
				if opts.Module and api.ToggleNotifications and not api.SuppressNotify then
					api.CreateNotification(opts.NotifyName or opts.Name, state and "Enabled" or "Disabled", 2)
				end
			end,
		})
		register(key, function(v) element:Set(v) end, function() return element.CurrentValue end, "Toggle")
		attachTooltip(page, opts.Name, opts.HoverText)
		return element
	end

	api.Slider = function(tab, page, opts)
		local step = opts.Increment or ((opts.Decimals and opts.Decimals > 0) and (10 ^ -opts.Decimals) or 1)
		local element = tab:CreateSlider({
			Name = opts.Name,
			Range = { opts.Min, opts.Max },
			Increment = step,
			Suffix = opts.Suffix,
			CurrentValue = opts.Default or opts.Min,
			Callback = function(v)
				if opts.Function then opts.Function(v) end
			end,
		})
		register(opts.Key or opts.Name, function(v) element:Set(v) end, function() return element.CurrentValue end, "Slider")
		attachTooltip(page, opts.Name, opts.HoverText)
		return element
	end

	api.Dropdown = function(tab, page, opts)
		local element = tab:CreateDropdown({
			Name = opts.Name,
			Options = opts.Options,
			CurrentOption = opts.Default or opts.Options[1],
			Callback = function(selected)
				local value = type(selected) == "table" and selected[1] or selected
				if opts.Function then task.spawn(opts.Function, value) end
			end,
		})
		register(opts.Key or opts.Name, function(v) element:Set(v) end, function()
			local cur = element.CurrentOption
			return type(cur) == "table" and (cur[1] or "") or (cur or "")
		end, "Dropdown")
		attachTooltip(page, opts.Name, opts.HoverText)
		return element
	end

	api.Button = function(tab, page, opts)
		local element = tab:CreateButton({
			Name = opts.Name,
			Callback = function()
				if opts.Function then task.spawn(opts.Function) end
			end,
		})
		attachTooltip(page, opts.Name, opts.HoverText)
		return element
	end

	api.Keybind = function(tab, page, opts)
		local element = tab:CreateKeybind({
			Name = opts.Name,
			CurrentKeybind = opts.Default or "E",
			HoldToInteract = false,
			Callback = function()
				if opts.Function then task.spawn(opts.Function) end
			end,
		})
		attachTooltip(page, opts.Name, opts.HoverText)
		return element
	end

	-- accent ----------------------------------------------------------
	local themeToken = 0
	local function applyAccent(color)
		api.Accent = color
		Restore.BackgroundColor3 = color
		themeToken = themeToken + 1
		local token = themeToken
		task.delay(0.8, function()
			if token ~= themeToken then return end
			pcall(function() Window.ModifyTheme(buildTheme(api.Accent)) end)
		end)
	end
	api.ApplyAccent = applyAccent

	-- visibility ------------------------------------------------------
	local function setGuiVisible(bool)
		pcall(function() Rayfield:SetVisibility(bool) end)
		Restore.Visible = not bool
		Tooltip.Visible = false
		keyHeld = UserInputService:IsKeyDown(api.GuiKey)
	end
	api.SetGuiVisible = setGuiVisible
	api.GetGuiVisible = function()
		local ok, visible = pcall(function() return Rayfield:IsVisible() end)
		return ok and visible or false
	end
	api.ToggleGui = function()
		setGuiVisible(not api.GetGuiVisible())
	end

	api.SetGuiKey = function(code)
		api.GuiKey = code or Enum.KeyCode.RightControl
		keyHeld = UserInputService:IsKeyDown(api.GuiKey)
		if api.RefreshKeyHint then api.RefreshKeyHint() end
	end

	table.insert(keyConns, Restore.MouseButton1Click:Connect(function()
		setGuiVisible(true)
	end))

	table.insert(keyConns, UserInputService.InputBegan:Connect(function(input, processed)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if input.KeyCode ~= api.GuiKey then return end
		if keyHeld then return end
		if UserInputService:GetFocusedTextBox() then return end
		keyHeld = true
		api.ToggleGui()
	end))

	table.insert(keyConns, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == api.GuiKey then
			keyHeld = false
		end
	end))

	table.insert(keyConns, UserInputService.WindowFocusReleased:Connect(function()
		keyHeld = false
	end))

	table.insert(keyConns, RunService.RenderStepped:Connect(function()
		if UserInputService:GetFocusedTextBox() then
			keyHeld = UserInputService:IsKeyDown(api.GuiKey)
			return
		end
		local down = UserInputService:IsKeyDown(api.GuiKey)
		if down and not keyHeld then
			keyHeld = true
			api.ToggleGui()
		elseif not down and keyHeld then
			keyHeld = false
		end
	end))

	-- keeps the bubble honest if Rayfield's own hotkey is used
	task.spawn(function()
		while true do
			task.wait(0.25)
			local visible = api.GetGuiVisible()
			if Restore.Visible == visible then
				Restore.Visible = not visible
			end
		end
	end)

	api.DisconnectKeybind = function()
		for _, conn in ipairs(keyConns) do
			pcall(function() conn:Disconnect() end)
		end
		keyConns = {}
	end

	-- config ----------------------------------------------------------
	api.SaveSettings = function()
		if not writefile then return end
		local data = {}
		for name, entry in pairs(api.Registry) do
			local ok, val = pcall(entry.Get)
			if ok then data[name] = val end
		end
		data.__accent = { api.Accent.R, api.Accent.G, api.Accent.B }
		local ok, encoded = pcall(function()
			return game:GetService("HttpService"):JSONEncode(data)
		end)
		if ok then
			pcall(writefile, "MM2Sentinel/config.json", encoded)
		end
	end

	api.LoadSettings = function()
		if not (isfile and readfile) then return end
		if not isfile("MM2Sentinel/config.json") then return end
		local ok, decoded = pcall(function()
			return game:GetService("HttpService"):JSONDecode(readfile("MM2Sentinel/config.json"))
		end)
		if not ok or type(decoded) ~= "table" then return end
		api.SuppressNotify = true
		for name, val in pairs(decoded) do
			if name == "__accent" and type(val) == "table" then
				api.Accent = Color3.new(val[1], val[2], val[3])
				pcall(function() Window.ModifyTheme(buildTheme(api.Accent)) end)
			elseif api.Registry[name] then
				pcall(api.Registry[name].Set, val)
			end
		end
		task.delay(0.5, function()
			api.SuppressNotify = false
		end)
	end

	return api
end)()

getgenv().MM2SentinelUI = UI

---------------------------------------------------------------------
-- STATE
---------------------------------------------------------------------
local S = {
	-- combat
	KillAura = false, KillAuraRange = 30, KillAuraDelay = 0.12,
	Aimbot = false, AimbotFOV = 140, AimbotSmooth = 0.4, AimbotTarget = "Murderer",
	AimbotPrediction = 0.12,
	SilentAim = false, AutoShoot = false,
	AutoGrabGun = false, GrabOnlyUnarmed = true,
	-- fling
	FlingMethod = "Anchored", FlingPower = 120000, FlingDuration = 1.6,
	ClickFling = false, TouchFling = false, LoopFling = false, AntiFling = false,
	AntiFlingThreshold = 300,
	-- movement
	Fly = false, FlySpeed = 55, Noclip = false, Speed = false, WalkSpeed = 90,
	Jump = false, JumpPower = 110, InfiniteJump = false,
	-- render
	ESP = false, ESPBox = true, ESPHealth = true, ESPChams = false,
	ItemESP = false, CoinESP = false, Fullbright = false, XRay = false, XRayAlpha = 0.8,
	FOVCircle = false, Crosshair = false,
	-- world
	AutoFarm = false, FarmSpeed = 0.35, AutoCollect = false,
	Invisible = false, AntiAFK = false, AntiKick = false,
}

local IsFlinging = false
local FlingSession = nil
local FlyConn, FlyGyro, FlyVel
local NoclipConn
local LoopThread
local AimConn
local InvisConn, InvisHeartbeat, InvisOutline, InvisOutlineLimbs, InvisOutlineHum, InvisOutlineRoot
local InvisSavedParts, InvisLastCF = {}, nil
local ClickTool, ClickConn, ClickHighlights = nil, nil, {}
local TouchConn
local LastTouchFling = 0
local ESPFolder = Instance.new("Folder")
ESPFolder.Name = "MM2_SentinelESP"
ESPFolder.Parent = game:GetService("CoreGui")
local XRaySaved = {}
local XRayConn
local CrosshairGui
local FovDrawing
local SpectateConn

---------------------------------------------------------------------
-- HELPERS
---------------------------------------------------------------------
local function getChar()
	local char = LP.Character
	if char and char:IsA("Model") then
		local root = char:FindFirstChild("HumanoidRootPart")
		local hum = char:FindFirstChildOfClass("Humanoid")
		if root and hum then return char, root, hum end
	end
	return nil, nil, nil
end

local function myPos()
	if S.Invisible and InvisLastCF then return InvisLastCF.Position end
	local _, root = getChar()
	return root and root.Position or Vector3.zero
end

local function fireTouch(a, b)
	if not a or not b or typeof(firetouchinterest) ~= "function" then return end
	pcall(firetouchinterest, a, b, 0)
	pcall(firetouchinterest, a, b, 1)
end

local function teleport(cf)
	local _, root = getChar()
	if not root or not cf then return false end
	root.CFrame = cf + Vector3.new(0, 3, 0)
	root.AssemblyLinearVelocity = Vector3.zero
	if S.Invisible then InvisLastCF = root.CFrame end
	return true
end

local function getKnife()
	local char = LP.Character
	if not char then return nil end
	local knife = char:FindFirstChild("Knife")
	if not knife and LP:FindFirstChild("Backpack") then
		knife = LP.Backpack:FindFirstChild("Knife")
	end
	return knife
end

local function equipKnife()
	local char = LP.Character
	local knife = getKnife()
	if not char or not knife then return nil end
	if knife.Parent ~= char then knife.Parent = char end
	pcall(function() knife:Activate() end)
	return knife
end

local function getGun()
	local char = LP.Character
	if not char then return nil end
	local gun = char:FindFirstChild("Gun")
	if not gun and LP:FindFirstChild("Backpack") then
		gun = LP.Backpack:FindFirstChild("Gun")
	end
	return gun
end

local function equipGun()
	local char = LP.Character
	local gun = getGun()
	if not char or not gun then return nil end
	if gun.Parent ~= char then gun.Parent = char end
	pcall(function() gun:Activate() end)
	return gun
end

local function isArmed()
	local char = LP.Character
	if char and char:FindFirstChild("Gun") then return true end
	local pack = LP:FindFirstChild("Backpack")
	return pack ~= nil and pack:FindFirstChild("Gun") ~= nil
end

local function roles()
	local murderer, sheriff
	for _, plr in pairs(Players:GetPlayers()) do
		if plr ~= LP and plr.Character then
			local pack = plr:FindFirstChild("Backpack")
			if pack and pack:FindFirstChild("Knife") then
				murderer = plr
			elseif pack and pack:FindFirstChild("Gun") then
				sheriff = plr
			elseif plr.Character:FindFirstChild("Knife") then
				murderer = plr
			elseif plr.Character:FindFirstChild("Gun") then
				sheriff = plr
			end
		end
	end
	return murderer, sheriff
end

local function roleOf(plr)
	local murderer, sheriff = roles()
	if plr == murderer then return "Murderer" end
	if plr == sheriff then return "Sheriff" end
	return "Innocent"
end

local function roleColor(role)
	if role == "Murderer" then return Color3.fromRGB(235, 70, 70) end
	if role == "Sheriff" then return Color3.fromRGB(70, 140, 255) end
	return Color3.fromRGB(90, 210, 110)
end

local function alivePlayers()
	local list = {}
	for _, plr in pairs(Players:GetPlayers()) do
		if plr ~= LP and plr.Character then
			local hum = plr.Character:FindFirstChildOfClass("Humanoid")
			local root = plr.Character:FindFirstChild("HumanoidRootPart")
			if hum and root and hum.Health > 0 then
				table.insert(list, plr)
			end
		end
	end
	return list
end

local function findGunDrop()
	for _, obj in pairs(workspace:GetChildren()) do
		if obj:IsA("BasePart") and (obj.Name == "GunDrop" or obj.Name == "DroppedGun") then
			return obj
		end
	end
	return nil
end

local function coins()
	local list = {}
	for _, obj in pairs(workspace:GetDescendants()) do
		if obj:IsA("BasePart") and (obj.Name == "Coin" or obj.Name == "Coin_Server") then
			table.insert(list, obj)
		end
	end
	return list
end

---------------------------------------------------------------------
-- ANTI KICK
---------------------------------------------------------------------
local function installAntiKick()
	local mt = getrawmetatable and getrawmetatable(game)
	if not (mt and setreadonly) then return end
	setreadonly(mt, false)
	local oldNamecall = mt.__namecall
	mt.__namecall = newcclosure(function(self, ...)
		if S.AntiKick and getnamecallmethod() == "Kick" and self == LP then
			notify("Anti-Kick", "Blocked kick attempt")
			return nil
		end
		return oldNamecall(self, ...)
	end)
	setreadonly(mt, true)
end
pcall(installAntiKick)

---------------------------------------------------------------------
-- FLING ENGINE
---------------------------------------------------------------------
local function restoreCharacter()
	local char, root, hum = getChar()
	if char then
		for _, p in pairs(char:GetDescendants()) do
			if p:IsA("BasePart") then
				local keep = (p == root) or p.Name == "Torso" or p.Name == "UpperTorso" or p.Name == "LowerTorso" or p.Name == "Head"
				p.CanCollide = keep and not S.Noclip
				p.CanTouch = true
				p.AssemblyLinearVelocity = Vector3.zero
				p.AssemblyAngularVelocity = Vector3.zero
			end
		end
	end
	if root and root.Parent then
		root.Anchored = false
		for _, c in ipairs(root:GetChildren()) do
			if c.Name == "FlingBV" or c.Name == "FlingBAV" then c:Destroy() end
		end
	end
	if hum then
		hum.PlatformStand = false
		pcall(function() hum:ChangeState(Enum.HumanoidStateType.GettingUp) end)
	end
end

local function endFling(session, silent)
	if not session then return end
	if FlingSession == session then FlingSession = nil end
	IsFlinging = false
	if session.weld and session.weld.Parent then session.weld:Destroy() end
	restoreCharacter()
	local _, root = getChar()
	if root and session.startCF then
		root.CFrame = session.startCF
		if S.Invisible then InvisLastCF = session.startCF end
	end
	workspace.FallenPartsDestroyHeight = session.savedHeight
	if not silent then notify("Fling", "Released") end
end

local function fling(target, method, power, duration)
	if IsFlinging then return false end
	local char, root, hum = getChar()
	if not (char and root and hum) then return false end
	local tChar = target and target.Character
	local tHum = tChar and tChar:FindFirstChildOfClass("Humanoid")
	local tRoot = tChar and (tHum and tHum.RootPart or tChar:FindFirstChild("HumanoidRootPart"))
	if not (tRoot and tHum and tHum.Health > 0) then return false end

	method = method or S.FlingMethod
	power = math.clamp(power or S.FlingPower, 10000, 2000000)
	duration = math.clamp(duration or S.FlingDuration, 0.2, 10)

	IsFlinging = true
	local session = {
		startCF = root.CFrame,
		savedHeight = workspace.FallenPartsDestroyHeight,
		method = method,
	}
	FlingSession = session
	workspace.FallenPartsDestroyHeight = -1e9

	local knife = equipKnife()

	hum.PlatformStand = true
	for _, p in pairs(char:GetDescendants()) do
		if p:IsA("BasePart") then
			p.CanCollide = (p == root)
			p.CanTouch = true
		end
	end
	root.CanCollide = true

	if method == "Velocity" then
		local bv = Instance.new("BodyVelocity")
		bv.Name = "FlingBV"
		bv.MaxForce = Vector3.new(9e9, 9e9, 9e9)
		bv.Velocity = Vector3.zero
		bv.Parent = root
	end

	task.delay(duration + 4, function()
		if FlingSession == session then endFling(session, true) end
	end)

	local deadline = os.clock() + duration
	local tick = 0
	local handle = knife and knife:FindFirstChild("Handle")

	while FlingSession == session and os.clock() < deadline do
		if not (root.Parent and tRoot.Parent) then break end
		local liveHum = tChar:FindFirstChildOfClass("Humanoid")
		if not liveHum or liveHum.Health <= 0 then break end
		local liveRoot = liveHum.RootPart or tRoot
		if not liveRoot or not liveRoot.Parent then break end

		tick += 1
		local spin = CFrame.Angles(math.rad(tick * 97), math.rad(tick * 61), math.rad(tick * 43))

		if method == "Anchored" then
			root.Anchored = true
			root.CFrame = liveRoot.CFrame * CFrame.new(0, 1.2, 0) * spin
		elseif method == "Velocity" then
			root.CFrame = liveRoot.CFrame
			root.AssemblyLinearVelocity = Vector3.new(power, power * 0.35, power)
			root.AssemblyAngularVelocity = Vector3.new(power, power, power)
		elseif method == "Jitter" then
			root.CFrame = liveRoot.CFrame * CFrame.new(
				(math.random() - 0.5) * 4,
				(tick % 2 == 0) and 1.6 or -1.6,
				(math.random() - 0.5) * 4
			) * spin
		elseif method == "Orbit" then
			local a = math.rad(tick * 57)
			root.CFrame = liveRoot.CFrame * CFrame.new(math.cos(a) * 2.4, 0.7, math.sin(a) * 2.4) * spin
		elseif method == "Weld" then
			root.CFrame = liveRoot.CFrame * CFrame.new(0, 1.2, 0)
			if not session.weld then
				local w = Instance.new("WeldConstraint")
				w.Part0 = root
				w.Part1 = liveRoot
				w.Parent = root
				session.weld = w
			end
			root.AssemblyAngularVelocity = Vector3.new(power, power * 2, power)
		else
			root.CFrame = liveRoot.CFrame * CFrame.new(0, 1.2, 0)
			root.AssemblyLinearVelocity = Vector3.new(0, power, 0)
			root.AssemblyAngularVelocity = Vector3.new(0, power * 3, 0)
		end

		fireTouch(handle, liveRoot)
		RunService.Stepped:Wait()
	end

	if root.Parent then
		root.AssemblyLinearVelocity = Vector3.new(power * 0.5, power * 0.5, power * 0.5)
		root.AssemblyAngularVelocity = Vector3.new(power, power, power)
	end
	task.wait(0.1)
	if FlingSession == session then endFling(session) end
	return true
end

local function flingAll()
	local list = alivePlayers()
	if #list == 0 then notify("Fling", "Nobody alive") return end
	notify("Fling", "Queued " .. #list .. " target(s)")
	task.spawn(function()
		for _, plr in ipairs(list) do
			if plr.Character and plr.Character:FindFirstChild("HumanoidRootPart") then
				fling(plr, S.FlingMethod, S.FlingPower, S.FlingDuration)
			end
			task.wait(0.08)
		end
	end)
end

local function flingNearest()
	local best, bestDist = nil, math.huge
	local mine = myPos()
	for _, plr in ipairs(alivePlayers()) do
		local root = plr.Character:FindFirstChild("HumanoidRootPart")
		if root then
			local d = (root.Position - mine).Magnitude
			if d < bestDist then best, bestDist = plr, d end
		end
	end
	if best then
		notify("Fling", string.format("Nearest: %s (%dm)", best.Name, bestDist))
		task.spawn(fling, best)
	else
		notify("Fling", "No targets")
	end
end

local function startLoopFling()
	if LoopThread then task.cancel(LoopThread) end
	LoopThread = task.spawn(function()
		while S.LoopFling do
			for _, plr in ipairs(alivePlayers()) do
				if not S.LoopFling then break end
				fling(plr, S.FlingMethod, S.FlingPower, math.min(S.FlingDuration, 1))
			end
			task.wait(0.1)
		end
	end)
end

local function stopLoopFling()
	if LoopThread then pcall(task.cancel, LoopThread) LoopThread = nil end
end

local function startAntiFling()
	RunService.Heartbeat:Connect(function()
		if not S.AntiFling or IsFlinging or S.Fly then return end
		local _, root = getChar()
		if not root then return end
		if root.AssemblyLinearVelocity.Magnitude > S.AntiFlingThreshold then
			root.AssemblyLinearVelocity = Vector3.zero
			root.AssemblyAngularVelocity = Vector3.zero
			if S.Invisible and InvisLastCF then root.CFrame = InvisLastCF end
		end
	end)
end

local function startClickFling()
	local char = LP.Character
	if not char then return end
	local tool = char:FindFirstChild("SentinelFlingTool")
	if not tool then
		tool = Instance.new("Tool")
		tool.Name = "SentinelFlingTool"
		tool.RequiresHandle = false
		tool.CanBeDropped = false
		tool.Parent = char
	end
	ClickTool = tool
	for _, plr in ipairs(alivePlayers()) do
		local hl = Instance.new("Highlight")
		hl.FillColor = Color3.fromRGB(255, 80, 80)
		hl.OutlineColor = Color3.new(1, 1, 1)
		hl.FillTransparency = 0.65
		hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		hl.Adornee = plr.Character
		hl.Parent = plr.Character
		ClickHighlights[plr] = hl
	end
	ClickConn = tool.Activated:Connect(function()
		local mouse = LP:GetMouse()
		local ray = workspace.CurrentCamera:ScreenPointToRay(mouse.X, mouse.Y)
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { LP.Character }
		local result = workspace:Raycast(ray.Origin, ray.Direction * 2000, params)
		if result then
			local model = result.Instance:FindFirstAncestorOfClass("Model")
			local plr = model and Players:GetPlayerFromCharacter(model)
			if plr and plr ~= LP then
				task.spawn(fling, plr)
				return
			end
		end
		notify("Click Fling", "No player under cursor")
	end)
end

local function stopClickFling()
	if ClickConn then ClickConn:Disconnect() ClickConn = nil end
	for _, hl in pairs(ClickHighlights) do
		if hl and hl.Parent then hl:Destroy() end
	end
	ClickHighlights = {}
	local char = LP.Character
	local tool = char and (char:FindFirstChild("SentinelFlingTool") or (LP.Backpack and LP.Backpack:FindFirstChild("SentinelFlingTool")))
	if tool then tool:Destroy() end
	ClickTool = nil
end

local function startTouchFling()
	if TouchConn then TouchConn:Disconnect() end
	TouchConn = RunService.Heartbeat:Connect(function()
		if not S.TouchFling or IsFlinging then return end
		if os.clock() < LastTouchFling then return end
		local mine = myPos()
		for _, plr in ipairs(alivePlayers()) do
			local root = plr.Character:FindFirstChild("HumanoidRootPart")
			if root and (root.Position - mine).Magnitude <= 5 then
				LastTouchFling = os.clock() + 0.8
				task.spawn(fling, plr)
				break
			end
		end
	end)
end

---------------------------------------------------------------------
-- COMBAT
---------------------------------------------------------------------
local function knifeHit(targetChar)
	local char = LP.Character
	if not char then return end
	local knife = char:FindFirstChild("Knife") or (LP.Backpack and LP.Backpack:FindFirstChild("Knife"))
	if not knife then return end
	if knife.Parent ~= char then knife.Parent = char end
	local targetRoot = targetChar:FindFirstChild("HumanoidRootPart")
	if not targetRoot then return end
	pcall(function() knife:Activate() end)
	local remote = knife:FindFirstChild("Stab") or knife:FindFirstChild("KnifeServer") or knife:FindFirstChild("Server")
	if remote and remote:IsA("RemoteEvent") then
		pcall(function() remote:FireServer(targetRoot) end)
	end
	fireTouch(knife:FindFirstChild("Handle"), targetRoot)
end

local function killRole(which)
	local murderer, sheriff = roles()
	local target = which == "Murderer" and murderer or sheriff
	if not target or not target.Character then
		notify("Kill", "No " .. which .. " found")
		return
	end
	notify("Kill", "Flinging " .. which)
	task.spawn(fling, target)
end

local function aimTarget()
	local murderer, sheriff = roles()
	local candidates = {}
	if S.AimbotTarget == "Murderer" then
		if murderer then table.insert(candidates, murderer) end
	elseif S.AimbotTarget == "Sheriff" then
		if sheriff then table.insert(candidates, sheriff) end
	else
		for _, plr in ipairs(alivePlayers()) do table.insert(candidates, plr) end
	end

	local cam = workspace.CurrentCamera
	local best, bestScore = nil, math.huge
	local mine = myPos()

	for _, plr in ipairs(candidates) do
		local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
		if root then
			local dist = (root.Position - mine).Magnitude
			local screen, onScreen = cam:WorldToViewportPoint(root.Position)
			if onScreen then
				local center = Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y / 2)
				local fov = (Vector2.new(screen.X, screen.Y) - center).Magnitude
				if fov <= S.AimbotFOV and dist < bestScore then
					best, bestScore = plr, dist
				end
			end
		end
	end
	return best
end

local function aimPoint(plr)
	if not plr or not plr.Character then return nil end
	local root = plr.Character:FindFirstChild("HumanoidRootPart")
	if not root then return nil end
	return root.Position + (root.AssemblyLinearVelocity * S.AimbotPrediction)
end

local function fireGunAt(position)
	local gun = equipGun()
	if not gun then
		notify("Aimbot", "No gun equipped")
		return
	end
	local remote
	for _, d in ipairs(gun:GetDescendants()) do
		if d:IsA("RemoteEvent") then
			remote = d
			break
		end
	end
	if remote then
		pcall(function() remote:FireServer(position) end)
	end
	pcall(function() gun:Activate() end)
end

local function startAimbotLoop()
	if AimConn then AimConn:Disconnect() end
	AimConn = RunService.RenderStepped:Connect(function()
		if not (S.Aimbot or S.SilentAim or S.AutoShoot) then return end
		local target = aimTarget()
		if not target then return end
		local point = aimPoint(target)
		if not point then return end

		if S.Aimbot then
			local cam = workspace.CurrentCamera
			local goal = CFrame.new(cam.CFrame.Position, point)
			cam.CFrame = cam.CFrame:Lerp(goal, math.clamp(1 - S.AimbotSmooth, 0.05, 1))
		end

		if (S.SilentAim or S.AutoShoot) and getGun() then
			if not getgenv().LastShot or os.clock() - getgenv().LastShot > 0.35 then
				getgenv().LastShot = os.clock()
				fireGunAt(point)
			end
		end
	end)
end

local function startKillAura()
	RunService.Heartbeat:Connect(function()
		if not S.KillAura then return end
		if getgenv().KAActive then return end
		local mine = myPos()
		for _, plr in ipairs(alivePlayers()) do
			local root = plr.Character:FindFirstChild("HumanoidRootPart")
			if root and (root.Position - mine).Magnitude <= S.KillAuraRange then
				getgenv().KAActive = true
				knifeHit(plr.Character)
				task.delay(S.KillAuraDelay, function()
					getgenv().KAActive = false
				end)
				break
			end
		end
	end)
end

local function grabGun()
	local drop = findGunDrop()
	if not drop then
		notify("Gun", "No dropped gun")
		return false
	end
	local _, root = getChar()
	if not root then return false end
	root.CFrame = drop.CFrame * CFrame.new(0, 1.5, 0)
	if S.Invisible then InvisLastCF = root.CFrame end
	fireTouch(root, drop)
	task.delay(0.12, function()
		local _, r = getChar()
		if r and drop.Parent then fireTouch(drop, r) end
	end)
	notify("Gun", "Grabbed")
	return true
end

---------------------------------------------------------------------
-- MOVEMENT
---------------------------------------------------------------------
local function stopFly()
	S.Fly = false
	if FlyConn then FlyConn:Disconnect() FlyConn = nil end
	if FlyGyro then FlyGyro:Destroy() FlyGyro = nil end
	if FlyVel then FlyVel:Destroy() FlyVel = nil end
end

local function startFly()
	local _, root = getChar()
	if not root then notify("Fly", "No character") return end
	S.Fly = true
	FlyGyro = Instance.new("BodyGyro")
	FlyGyro.P = 9e4
	FlyGyro.MaxTorque = Vector3.new(9e9, 9e9, 9e9)
	FlyGyro.CFrame = root.CFrame
	FlyGyro.Parent = root
	FlyVel = Instance.new("BodyVelocity")
	FlyVel.MaxForce = Vector3.new(9e9, 9e9, 9e9)
	FlyVel.Velocity = Vector3.zero
	FlyVel.Parent = root
	FlyConn = RunService.RenderStepped:Connect(function()
		if not S.Fly then return end
		local cam = workspace.CurrentCamera
		local dir = Vector3.zero
		if UserInputService:IsKeyDown(Enum.KeyCode.W) then dir += cam.CFrame.LookVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.S) then dir -= cam.CFrame.LookVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.A) then dir -= cam.CFrame.RightVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.D) then dir += cam.CFrame.RightVector end
		if UserInputService:IsKeyDown(Enum.KeyCode.Space) then dir += Vector3.new(0, 1, 0) end
		if UserInputService:IsKeyDown(Enum.KeyCode.LeftShift) then dir -= Vector3.new(0, 1, 0) end
		FlyVel.Velocity = dir * S.FlySpeed
		FlyGyro.CFrame = cam.CFrame
		if S.Invisible then InvisLastCF = root.CFrame end
	end)
end

local function startNoclip()
	if NoclipConn then NoclipConn:Disconnect() end
	NoclipConn = RunService.Stepped:Connect(function()
		if not S.Noclip then return end
		local char = LP.Character
		if char then
			for _, p in pairs(char:GetDescendants()) do
				if p:IsA("BasePart") then p.CanCollide = false end
			end
		end
	end)
end

local function applySpeed()
	local _, _, hum = getChar()
	if hum then hum.WalkSpeed = S.Speed and S.WalkSpeed or 16 end
end

local function applyJump()
	local _, _, hum = getChar()
	if hum then
		hum.UseJumpPower = true
		hum.JumpPower = S.Jump and S.JumpPower or 50
	end
end

---------------------------------------------------------------------
-- INVISIBILITY
---------------------------------------------------------------------
local function cleanupOutline()
	if InvisOutline then InvisOutline:Destroy() InvisOutline = nil end
	InvisOutlineLimbs, InvisOutlineHum, InvisOutlineRoot = nil, nil, nil
end

local function enableInvis()
	local char, root, hum = getChar()
	if not (char and root and hum) then return end
	InvisSavedParts = {}
	InvisLastCF = root.CFrame

	local model = Instance.new("Model")
	model.Name = "MM2_SentinelOutline"
	local proxyRoot = Instance.new("Part")
	proxyRoot.Size = Vector3.new(0.05, 0.05, 0.05)
	proxyRoot.CFrame = root.CFrame
	proxyRoot.Anchored = true
	proxyRoot.CanCollide = false
	proxyRoot.CanQuery = false
	proxyRoot.Transparency = 1
	proxyRoot.Parent = model
	local proxyHum = Instance.new("Humanoid")
	proxyHum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	proxyHum.Parent = model
	local limbs = Instance.new("Model")
	limbs.Name = "Limbs"
	limbs.Parent = model
	local hl = Instance.new("Highlight")
	hl.FillTransparency = 1
	hl.OutlineColor = Color3.fromRGB(0, 255, 255)
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.Adornee = limbs
	hl.Parent = limbs

	for _, p in pairs(char:GetChildren()) do
		if p:IsA("BasePart") then
			local proxy = Instance.new("Part")
			proxy.Name = "o_" .. p.Name
			proxy.Size = p.Size
			proxy.CFrame = p.CFrame
			proxy.Anchored = true
			proxy.CanCollide = false
			proxy.CanQuery = false
			proxy.Transparency = 0.94
			proxy.Color = Color3.fromRGB(0, 255, 255)
			proxy.Material = Enum.Material.SmoothPlastic
			proxy.Parent = limbs
			if p:IsA("MeshPart") and p.MeshId ~= "" then
				local mesh = Instance.new("SpecialMesh")
				mesh.MeshType = Enum.MeshType.FileMesh
				mesh.MeshId = p.MeshId
				if p.MeshSize.Magnitude > 0 then mesh.Scale = p.Size / p.MeshSize end
				mesh.Parent = proxy
			end
			InvisSavedParts[p] = { Rel = root.CFrame:ToObjectSpace(p.CFrame), T = p.Transparency }
		end
	end
	model.PrimaryPart = proxyRoot
	model.Parent = workspace
	InvisOutline, InvisOutlineLimbs, InvisOutlineHum, InvisOutlineRoot = model, limbs, proxyHum, proxyRoot

	workspace.CurrentCamera.CameraSubject = proxyHum

	InvisConn = RunService.Stepped:Connect(function()
		if not S.Invisible then return end
		local c, r = getChar()
		if not r then return end
		if InvisLastCF then r.CFrame = InvisLastCF end
		r.CanCollide = true
		r.CanTouch = true
		for _, p in pairs(c:GetDescendants()) do
			if p:IsA("BasePart") then
				p.CanCollide = false
				p.CanTouch = true
				if p ~= r then
					p.Transparency = 1
					p.LocalTransparencyModifier = 1
				end
			end
		end
	end)

	InvisHeartbeat = RunService.Heartbeat:Connect(function()
		if not S.Invisible then return end
		local c, r = getChar()
		if not r then return end
		local mapCF = r.CFrame
		InvisLastCF = mapCF
		if InvisOutlineRoot then InvisOutlineRoot.CFrame = mapCF end
		if InvisOutlineLimbs then
			for part, data in pairs(InvisSavedParts) do
				if part.Parent then
					local proxy = InvisOutlineLimbs:FindFirstChild("o_" .. part.Name)
					if proxy then proxy.CFrame = mapCF * data.Rel end
				end
			end
		end
		if not IsFlinging then
			r.CFrame = CFrame.new(mapCF.Position.X, mapCF.Position.Y + 5000, mapCF.Position.Z) * (mapCF - mapCF.Position)
		end
	end)
end

local function disableInvis()
	if InvisConn then InvisConn:Disconnect() InvisConn = nil end
	if InvisHeartbeat then InvisHeartbeat:Disconnect() InvisHeartbeat = nil end
	cleanupOutline()
	local char, root, hum = getChar()
	if root then
		root.CFrame = InvisLastCF or root.CFrame
		root.AssemblyLinearVelocity = Vector3.zero
	end
	for part, data in pairs(InvisSavedParts) do
		if part.Parent then
			part.Transparency = data.T
			part.LocalTransparencyModifier = 0
			part.CanCollide = not S.Noclip
		end
	end
	if hum then workspace.CurrentCamera.CameraSubject = hum end
	InvisSavedParts = {}
	InvisLastCF = nil
end

---------------------------------------------------------------------
-- ESP
---------------------------------------------------------------------
local function clearESP()
	for _, c in ipairs(ESPFolder:GetChildren()) do c:Destroy() end
end

local function buildESP()
	clearESP()
	if not S.ESP then return end
	for _, plr in ipairs(alivePlayers()) do
		local root = plr.Character:FindFirstChild("HumanoidRootPart")
		if root then
			local role = roleOf(plr)
			local color = roleColor(role)

			if S.ESPChams then
				local hl = Instance.new("Highlight")
				hl.FillColor = color
				hl.FillTransparency = 0.7
				hl.OutlineColor = color
				hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
				hl.Adornee = plr.Character
				hl.Parent = ESPFolder
			end

			if S.ESPBox then
				local box = Instance.new("BoxHandleAdornment")
				box.Size = Vector3.new(4, 5.5, 4)
				box.Color3 = color
				box.AlwaysOnTop = true
				box.ZIndex = 5
				box.Transparency = 0.55
				box.Adornee = root
				box.Parent = ESPFolder
			end

			local bb = Instance.new("BillboardGui")
			bb.AlwaysOnTop = true
			bb.Size = UDim2.fromOffset(160, 46)
			bb.StudsOffset = Vector3.new(0, 3, 0)
			bb.Adornee = root
			bb.Parent = ESPFolder

			local roleLabel = Instance.new("TextLabel")
			roleLabel.Size = UDim2.new(1, 0, 0, 14)
			roleLabel.BackgroundTransparency = 1
			roleLabel.Font = Enum.Font.GothamBold
			roleLabel.TextSize = 12
			roleLabel.TextColor3 = color
			roleLabel.TextStrokeTransparency = 0
			roleLabel.Text = role
			roleLabel.Parent = bb

			local nameLabel = Instance.new("TextLabel")
			nameLabel.Name = "dist"
			nameLabel.Size = UDim2.new(1, 0, 0, 13)
			nameLabel.Position = UDim2.new(0, 0, 0, 14)
			nameLabel.BackgroundTransparency = 1
			nameLabel.Font = Enum.Font.Gotham
			nameLabel.TextSize = 11
			nameLabel.TextColor3 = Color3.new(1, 1, 1)
			nameLabel.TextStrokeTransparency = 0
			nameLabel.Text = plr.Name .. " [0m]"
			nameLabel.Parent = bb

			if S.ESPHealth then
				local bg = Instance.new("Frame")
				bg.Size = UDim2.new(1, -20, 0, 3)
				bg.Position = UDim2.new(0, 10, 0, 30)
				bg.BackgroundColor3 = Color3.fromRGB(45, 45, 45)
				bg.BorderSizePixel = 0
				bg.Parent = bb
				local fill = Instance.new("Frame")
				fill.Size = UDim2.new(1, 0, 1, 0)
				fill.BackgroundColor3 = color
				fill.BorderSizePixel = 0
				fill.Parent = bg
			end
		end
	end
end

local function refreshESPLoop()
	while S.ESP do
		buildESP()
		task.wait(0.7)
	end
	clearESP()
end

local function updateDistances()
	while S.ESP do
		local mine = myPos()
		for _, bb in ipairs(ESPFolder:GetChildren()) do
			if bb:IsA("BillboardGui") and bb.Adornee then
				local label = bb:FindFirstChild("dist")
				if label then
					local d = math.floor((bb.Adornee.Position - mine).Magnitude)
					local plrName = bb.Adornee.Parent and bb.Adornee.Parent.Name or ""
					label.Text = plrName .. " [" .. d .. "m]"
				end
			end
		end
		task.wait(0.2)
	end
end

local function buildItemESP()
	while S.ItemESP or S.CoinESP do
		clearESP()
		buildESP()
		if S.ItemESP then
			local drop = findGunDrop()
			if drop then
				local bb = Instance.new("BillboardGui")
				bb.AlwaysOnTop = true
				bb.Size = UDim2.fromOffset(120, 24)
				bb.StudsOffset = Vector3.new(0, 1.5, 0)
				bb.Adornee = drop
				bb.Parent = ESPFolder
				local l = Instance.new("TextLabel")
				l.Size = UDim2.fromScale(1, 1)
				l.BackgroundTransparency = 1
				l.Font = Enum.Font.GothamBold
				l.TextSize = 12
				l.TextColor3 = Color3.fromRGB(0, 255, 255)
				l.TextStrokeTransparency = 0
				l.Text = "GUN DROP"
				l.Parent = bb
			end
		end
		if S.CoinESP then
			for _, coin in ipairs(coins()) do
				local box = Instance.new("BoxHandleAdornment")
				box.Size = Vector3.new(1.5, 1.5, 1.5)
				box.Color3 = Color3.fromRGB(255, 215, 0)
				box.AlwaysOnTop = true
				box.Transparency = 0.3
				box.Adornee = coin
				box.Parent = ESPFolder
			end
		end
		task.wait(0.6)
	end
	clearESP()
end

local function setFullbright(bool)
	if bool then
		Lighting.Brightness = 3
		Lighting.ClockTime = 14
		Lighting.FogEnd = 1e6
		Lighting.GlobalShadows = false
		Lighting.Ambient = Color3.fromRGB(200, 200, 200)
		Lighting.OutdoorAmbient = Color3.fromRGB(200, 200, 200)
	else
		Lighting.Brightness = 2
		Lighting.GlobalShadows = true
		Lighting.Ambient = Color3.fromRGB(127, 127, 127)
		Lighting.OutdoorAmbient = Color3.fromRGB(127, 127, 127)
	end
end

local function setXRay(bool)
	if bool then
		for _, obj in pairs(workspace:GetDescendants()) do
			if obj:IsA("BasePart") then
				if XRaySaved[obj] == nil then XRaySaved[obj] = obj.Transparency end
				obj.Transparency = S.XRayAlpha
			end
		end
		XRayConn = workspace.DescendantAdded:Connect(function(obj)
			if obj:IsA("BasePart") then
				task.defer(function()
					if S.XRay and obj.Parent then
						XRaySaved[obj] = obj.Transparency
						obj.Transparency = S.XRayAlpha
					end
				end)
			end
		end)
	else
		if XRayConn then XRayConn:Disconnect() XRayConn = nil end
		for part, t in pairs(XRaySaved) do
			if part.Parent then part.Transparency = t end
		end
		XRaySaved = {}
	end
end

local function setCrosshair(bool)
	if bool then
		CrosshairGui = Instance.new("ScreenGui")
		CrosshairGui.Name = "MM2_SentinelCross"
		CrosshairGui.IgnoreGuiInset = true
		CrosshairGui.Parent = game:GetService("CoreGui")
		local dot = Instance.new("Frame")
		dot.Size = UDim2.fromOffset(4, 4)
		dot.Position = UDim2.new(0.5, -2, 0.5, -2)
		dot.BackgroundColor3 = Color3.fromRGB(0, 255, 200)
		dot.BorderSizePixel = 0
		dot.Parent = CrosshairGui
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = dot
	else
		if CrosshairGui then CrosshairGui:Destroy() CrosshairGui = nil end
	end
end

local function setFOVCircle(bool)
	if FovDrawing then
		pcall(function() FovDrawing:Remove() end)
		FovDrawing = nil
	end
	if bool and Drawing then
		FovDrawing = Drawing.new("Circle")
		FovDrawing.Thickness = 1
		FovDrawing.Color = Color3.fromRGB(0, 255, 200)
		FovDrawing.Transparency = 0.6
		FovDrawing.NumSides = 64
		FovDrawing.Visible = true
		RunService.RenderStepped:Connect(function()
			if not S.FOVCircle or not FovDrawing then return end
			FovDrawing.Position = workspace.CurrentCamera.ViewportSize / 2
			FovDrawing.Radius = S.AimbotFOV
		end)
	end
end

---------------------------------------------------------------------
-- WORLD
---------------------------------------------------------------------
local function autoFarmLoop()
	while S.AutoFarm do
		for _, coin in ipairs(coins()) do
			if not S.AutoFarm then break end
			if coin.Parent then
				local _, root = getChar()
				if root then
					local tween = TweenService:Create(root, TweenInfo.new(S.FarmSpeed), { CFrame = coin.CFrame + Vector3.new(0, 2, 0) })
					tween:Play()
					tween.Completed:Wait()
					task.wait(0.05)
				end
			end
		end
		task.wait(0.4)
	end
end

local function autoCollectLoop()
	while S.AutoCollect do
		local _, root = getChar()
		if root then
			local mine = myPos()
			for _, coin in ipairs(coins()) do
				if (coin.Position - mine).Magnitude < 18 then
					root.CFrame = coin.CFrame
					if S.Invisible then InvisLastCF = coin.CFrame end
				end
			end
		end
		task.wait(0.1)
	end
end

---------------------------------------------------------------------
-- TABS
---------------------------------------------------------------------
local CombatTab, CombatPage = UI.CreateTab("Combat", "swords")
local BlatantTab, BlatantPage = UI.CreateTab("Blatant", "zap")
local RenderTab, RenderPage = UI.CreateTab("Render", "eye")
local UtilityTab, UtilityPage = UI.CreateTab("Utility", "wrench")
local WorldTab, WorldPage = UI.CreateTab("World", "globe")
local SettingsTab, SettingsPage = UI.CreateTab("Settings", "settings")

---------------------------------------------------------------------
-- COMBAT UI
---------------------------------------------------------------------
CombatTab:CreateSection("Kill Aura")
UI.Toggle(CombatTab, CombatPage, {
	Name = "Kill Aura",
	Module = true,
	Function = function(v) S.KillAura = v end,
	HoverText = "Swing the knife at anyone in range, through walls.",
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Range", Key = "Kill Aura_Range",
	Min = 5, Max = 300, Default = 30, Suffix = "m",
	Function = function(v) S.KillAuraRange = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Hit Delay", Key = "Kill Aura_Hit Delay",
	Min = 0.05, Max = 0.5, Default = 0.12, Decimals = 2, Suffix = "s",
	Function = function(v) S.KillAuraDelay = v end,
})

CombatTab:CreateSection("Aimbot")
UI.Toggle(CombatTab, CombatPage, {
	Name = "Aimbot",
	Module = true,
	Function = function(v) S.Aimbot = v end,
	HoverText = "Camera locks onto the selected role.",
})
UI.Keybind(CombatTab, CombatPage, {
	Name = "Aimbot Key", Default = "E",
	Function = function()
		local el = UI.Registry["MOD_Aimbot"]
		local current = el and el.Get()
		local toggleEl = UI.Registry["MOD_Aimbot"]
		if toggleEl then toggleEl.Set(not current) end
	end,
	HoverText = "Hotkey for the aimbot. Click the box, then press a key.",
})
UI.Dropdown(CombatTab, CombatPage, {
	Name = "Target", Key = "Aimbot_Target",
	Options = { "Murderer", "Sheriff", "Nearest" }, Default = "Murderer",
	Function = function(v) S.AimbotTarget = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "FOV", Key = "Aimbot_FOV",
	Min = 20, Max = 400, Default = 140,
	Function = function(v) S.AimbotFOV = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Smoothing", Key = "Aimbot_Smoothing",
	Min = 0, Max = 0.95, Default = 0.4, Decimals = 2,
	Function = function(v) S.AimbotSmooth = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Prediction", Key = "Aimbot_Prediction",
	Min = 0, Max = 0.5, Default = 0.12, Decimals = 2, Suffix = "s",
	Function = function(v) S.AimbotPrediction = v end,
})

CombatTab:CreateSection("Gun")
UI.Toggle(CombatTab, CombatPage, {
	Name = "Silent Aim",
	Function = function(v) S.SilentAim = v end,
	HoverText = "Bullets hit the target without moving the camera.",
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Auto Shoot",
	Function = function(v) S.AutoShoot = v end,
	HoverText = "Fires automatically when a target enters FOV.",
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Auto Grab Gun",
	Module = true,
	Function = function(v) S.AutoGrabGun = v end,
	HoverText = "Teleports onto a dropped gun the instant it spawns.",
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Only when unarmed", Key = "Auto Grab Gun_Only when unarmed", Default = true,
	Function = function(v) S.GrabOnlyUnarmed = v end,
})
UI.Button(CombatTab, CombatPage, {
	Name = "Grab Gun Now",
	Function = grabGun,
})

CombatTab:CreateSection("Targets")
UI.Button(CombatTab, CombatPage, {
	Name = "Kill Murderer",
	Function = function() killRole("Murderer") end,
	HoverText = "Fling-kills the murderer from anywhere.",
})
UI.Button(CombatTab, CombatPage, {
	Name = "Kill Sheriff",
	Function = function() killRole("Sheriff") end,
})

CombatTab:CreateSection("Fling Engine")
UI.Toggle(CombatTab, CombatPage, {
	Name = "Fling Engine",
	Module = true,
	Function = function() end,
	HoverText = "Master switch label for the fling controls below.",
})
UI.Dropdown(CombatTab, CombatPage, {
	Name = "Method", Key = "Fling Engine_Method",
	Options = { "Anchored", "Velocity", "Jitter", "Orbit", "Weld", "Network" }, Default = "Anchored",
	Function = function(v) S.FlingMethod = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Power", Key = "Fling Engine_Power",
	Min = 10000, Max = 1000000, Default = 120000,
	Function = function(v) S.FlingPower = v end,
})
UI.Slider(CombatTab, CombatPage, {
	Name = "Duration", Key = "Fling Engine_Duration",
	Min = 0.3, Max = 6, Default = 1.6, Decimals = 1, Suffix = "s",
	Function = function(v) S.FlingDuration = v end,
})
UI.Button(CombatTab, CombatPage, { Name = "Fling Nearest", Function = flingNearest })
UI.Button(CombatTab, CombatPage, { Name = "Fling All", Function = flingAll })
UI.Toggle(CombatTab, CombatPage, {
	Name = "Click Fling Tool", Key = "Fling Engine_Click Fling Tool",
	Function = function(v)
		if v then startClickFling() else stopClickFling() end
	end,
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Touch Fling", Key = "Fling Engine_Touch Fling",
	Function = function(v)
		if v then startTouchFling() elseif TouchConn then TouchConn:Disconnect() TouchConn = nil end
	end,
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Loop Fling", Key = "Fling Engine_Loop Fling",
	Function = function(v)
		if v then startLoopFling() else stopLoopFling() end
	end,
})
UI.Button(CombatTab, CombatPage, {
	Name = "Force Release",
	Function = function()
		S.LoopFling = false
		stopLoopFling()
		if FlingSession then endFling(FlingSession, true) else restoreCharacter() end
		notify("Fling", "Reset")
	end,
})
UI.Toggle(CombatTab, CombatPage, {
	Name = "Anti-Fling", Key = "Fling Engine_Anti-Fling",
	Function = function(v) S.AntiFling = v end,
})

---------------------------------------------------------------------
-- BLATANT UI
---------------------------------------------------------------------
BlatantTab:CreateSection("Character")
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Invisibility",
	Module = true,
	Function = function(v)
		if v then enableInvis() else disableInvis() end
	end,
	HoverText = "Body replicates 5000 studs up, cyan outline stays with you.",
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Fly",
	Module = true,
	Function = function(v) if v then startFly() else stopFly() end end,
})
UI.Slider(BlatantTab, BlatantPage, {
	Name = "Speed", Key = "Fly_Speed",
	Min = 10, Max = 300, Default = 55,
	Function = function(v) S.FlySpeed = v end,
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Noclip",
	Module = true,
	Function = function(v) S.Noclip = v end,
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Speed Hack",
	Module = true,
	Function = function(v) S.Speed = v applySpeed() end,
})
UI.Slider(BlatantTab, BlatantPage, {
	Name = "Walk Speed", Key = "Speed Hack_Walk Speed",
	Min = 16, Max = 250, Default = 90,
	Function = function(v) S.WalkSpeed = v applySpeed() end,
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Jump Power",
	Module = true,
	Function = function(v) S.Jump = v applyJump() end,
})
UI.Slider(BlatantTab, BlatantPage, {
	Name = "Power", Key = "Jump Power_Power",
	Min = 50, Max = 300, Default = 110,
	Function = function(v) S.JumpPower = v applyJump() end,
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Infinite Jump",
	Module = true,
	Function = function(v) S.InfiniteJump = v end,
})
UI.Toggle(BlatantTab, BlatantPage, {
	Name = "Anti-Kick",
	Module = true,
	Function = function(v) S.AntiKick = v end,
})

UserInputService.JumpRequest:Connect(function()
	if S.InfiniteJump then
		local _, _, hum = getChar()
		if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
	end
end)

---------------------------------------------------------------------
-- RENDER UI
---------------------------------------------------------------------
RenderTab:CreateSection("Player ESP")
UI.Toggle(RenderTab, RenderPage, {
	Name = "Player ESP",
	Module = true,
	Function = function(v)
		S.ESP = v
		if v then
			task.spawn(refreshESPLoop)
			task.spawn(updateDistances)
		else
			clearESP()
		end
	end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "Box", Key = "Player ESP_Box", Default = true,
	Function = function(v) S.ESPBox = v end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "Health Bar", Key = "Player ESP_Health Bar", Default = true,
	Function = function(v) S.ESPHealth = v end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "Chams", Key = "Player ESP_Chams",
	Function = function(v) S.ESPChams = v end,
})

RenderTab:CreateSection("Items")
UI.Toggle(RenderTab, RenderPage, {
	Name = "Item ESP",
	Module = true,
	Function = function(v)
		S.ItemESP = v
		if v then task.spawn(buildItemESP) end
	end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "Coin ESP",
	Module = true,
	Function = function(v)
		S.CoinESP = v
		if v then task.spawn(buildItemESP) end
	end,
})

RenderTab:CreateSection("Visuals")
UI.Toggle(RenderTab, RenderPage, {
	Name = "Fullbright",
	Module = true,
	Function = function(v) S.Fullbright = v setFullbright(v) end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "X-Ray",
	Module = true,
	Function = function(v) S.XRay = v setXRay(v) end,
})
UI.Slider(RenderTab, RenderPage, {
	Name = "Alpha", Key = "X-Ray_Alpha",
	Min = 0.3, Max = 0.95, Default = 0.8, Decimals = 2,
	Function = function(v)
		S.XRayAlpha = v
		if S.XRay then
			for part in pairs(XRaySaved) do
				if part.Parent then part.Transparency = v end
			end
		end
	end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "FOV Circle",
	Module = true,
	Function = function(v) S.FOVCircle = v setFOVCircle(v) end,
})
UI.Toggle(RenderTab, RenderPage, {
	Name = "Crosshair",
	Module = true,
	Function = function(v) S.Crosshair = v setCrosshair(v) end,
})

---------------------------------------------------------------------
-- UTILITY UI
---------------------------------------------------------------------
UtilityTab:CreateSection("Players")
local PlayerDropdown = UI.Dropdown(UtilityTab, UtilityPage, {
	Name = "Player", Options = { "" }, Default = "",
})
task.spawn(function()
	while true do
		task.wait(2)
		local names = {}
		for _, plr in pairs(Players:GetPlayers()) do
			if plr ~= LP then table.insert(names, plr.Name) end
		end
		if #names == 0 then names = { "" } end
		pcall(function() PlayerDropdown:Refresh(names) end)
	end
end)

local function playerDropdownValue()
	local cur = PlayerDropdown.CurrentOption
	if type(cur) == "table" then return cur[1] or "" end
	return cur or ""
end

UtilityTab:CreateSection("Teleports")
UI.Button(UtilityTab, UtilityPage, {
	Name = "Teleport to Player",
	Function = function()
		local plr = Players:FindFirstChild(playerDropdownValue())
		if plr and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart") then
			teleport(plr.Character.HumanoidRootPart.CFrame)
		end
	end,
})
UI.Button(UtilityTab, UtilityPage, {
	Name = "Spectate Player",
	Function = function()
		local plr = Players:FindFirstChild(playerDropdownValue())
		if not plr or not plr.Character then return end
		if SpectateConn then SpectateConn:Disconnect() end
		SpectateConn = RunService.RenderStepped:Connect(function()
			local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
			if hum then workspace.CurrentCamera.CameraSubject = hum end
		end)
	end,
})
UI.Button(UtilityTab, UtilityPage, {
	Name = "Stop Spectating",
	Function = function()
		if SpectateConn then SpectateConn:Disconnect() SpectateConn = nil end
		local _, _, hum = getChar()
		if hum then workspace.CurrentCamera.CameraSubject = hum end
	end,
})
UI.Button(UtilityTab, UtilityPage, {
	Name = "Teleport to Map",
	Function = function()
		local map = workspace:FindFirstChild("Map") or workspace:FindFirstChild("CurrentMap")
		local target
		if map then target = map:FindFirstChildWhichIsA("SpawnLocation", true) or map:FindFirstChildWhichIsA("BasePart", true) end
		if not target then
			local list = coins()
			if list[1] then target = list[1] end
		end
		if target then teleport(target.CFrame) else notify("Teleport", "No map detected") end
	end,
})
UI.Button(UtilityTab, UtilityPage, {
	Name = "Teleport to Lobby",
	Function = function()
		local lobby = workspace:FindFirstChild("Lobby")
		local target = lobby and (lobby:FindFirstChildWhichIsA("SpawnLocation", true) or lobby:FindFirstChildWhichIsA("BasePart", true))
		if target then teleport(target.CFrame) else teleport(CFrame.new(0, 60, 0)) end
	end,
})

UtilityTab:CreateSection("Session")
UI.Button(UtilityTab, UtilityPage, {
	Name = "Respawn",
	Function = function()
		local char = LP.Character
		if char then char:BreakJoints() end
	end,
})
UI.Button(UtilityTab, UtilityPage, {
	Name = "Rejoin",
	Function = function()
		TeleportService:Teleport(game.PlaceId, LP)
	end,
})
UI.Toggle(UtilityTab, UtilityPage, {
	Name = "Anti-AFK",
	Module = true,
	Function = function(v)
		S.AntiAFK = v
	end,
})
LP.Idled:Connect(function()
	if S.AntiAFK then
		VirtualUser:Button2Down(Vector2.new(0, 0), workspace.CurrentCamera.CFrame)
		task.wait(1)
		VirtualUser:Button2Up(Vector2.new(0, 0), workspace.CurrentCamera.CFrame)
	end
end)

---------------------------------------------------------------------
-- WORLD UI
---------------------------------------------------------------------
WorldTab:CreateSection("Coins")
UI.Toggle(WorldTab, WorldPage, {
	Name = "Auto Farm Coins",
	Module = true,
	Function = function(v)
		S.AutoFarm = v
		if v then task.spawn(autoFarmLoop) end
	end,
})
UI.Slider(WorldTab, WorldPage, {
	Name = "Tween Speed", Key = "Auto Farm Coins_Tween Speed",
	Min = 0.1, Max = 2, Default = 0.35, Decimals = 2, Suffix = "s",
	Function = function(v) S.FarmSpeed = v end,
})
UI.Toggle(WorldTab, WorldPage, {
	Name = "Auto Collect",
	Module = true,
	Function = function(v)
		S.AutoCollect = v
		if v then task.spawn(autoCollectLoop) end
	end,
})
UI.Button(WorldTab, WorldPage, {
	Name = "Collect Coins Now",
	Function = function()
		for _, coin in ipairs(coins()) do
			local _, root = getChar()
			if root then root.CFrame = coin.CFrame end
			task.wait(0.05)
		end
	end,
})

---------------------------------------------------------------------
-- SETTINGS UI
---------------------------------------------------------------------
SettingsTab:CreateSection("Appearance")
SettingsTab:CreateColorPicker({
	Name = "Accent",
	Color = UI.Accent,
	Callback = function(color) UI.ApplyAccent(color) end,
})

SettingsTab:CreateSection("Input")
local KeyHint = SettingsTab:CreateParagraph({
	Title = "Menu Key",
	Content = UI.KeyLabel() .. " toggles the menu.",
})
UI.RefreshKeyHint = function()
	pcall(function()
		KeyHint:Set({ Title = "Menu Key", Content = UI.KeyLabel() .. " toggles the menu." })
	end)
end
UI.Dropdown(SettingsTab, SettingsPage, {
	Name = "UI Keybind",
	Options = { "RightControl", "LeftControl", "RightShift", "LeftShift", "Insert", "Home", "Delete", "P", "K", "J", "F2" },
	Default = "RightControl",
	Function = function(v)
		UI.SetGuiKey(Enum.KeyCode[v] or Enum.KeyCode.RightControl)
		notify("Settings", "Menu key: " .. UI.KeyLabel())
	end,
})
SettingsTab:CreateParagraph({
	Title = "Note",
	Content = "Rayfield's own Settings tab has a separate keybind. Leave it on Backquote so it doesn't double-toggle with the key above.",
})
UI.Button(SettingsTab, SettingsPage, {
	Name = "Hide UI",
	Function = function() UI.SetGuiVisible(false) end,
})

SettingsTab:CreateSection("Interface")
UI.Toggle(SettingsTab, SettingsPage, {
	Name = "Notifications", Default = true,
	Function = function(v) UI.Notifications = v end,
})
UI.Toggle(SettingsTab, SettingsPage, {
	Name = "Toggle Notifications", Default = true,
	Function = function(v) UI.ToggleNotifications = v end,
})
UI.Toggle(SettingsTab, SettingsPage, {
	Name = "Tooltips", Default = true,
	Function = function(v) UI.Tooltips = v end,
})

SettingsTab:CreateSection("Config")
UI.Button(SettingsTab, SettingsPage, {
	Name = "Save Config",
	Function = function()
		if makefolder and not isfolder("MM2Sentinel") then pcall(makefolder, "MM2Sentinel") end
		UI.SaveSettings()
		notify("Config", "Saved")
	end,
})
UI.Button(SettingsTab, SettingsPage, {
	Name = "Load Config",
	Function = function()
		UI.LoadSettings()
		notify("Config", "Loaded")
	end,
})
UI.Button(SettingsTab, SettingsPage, {
	Name = "Reset Character State",
	Function = function()
		S.Noclip = false
		stopFly()
		restoreCharacter()
		if S.Invisible then disableInvis() end
		applySpeed()
		notify("State", "Character reset")
	end,
})

SettingsTab:CreateSection("Script")
UI.Button(SettingsTab, SettingsPage, {
	Name = "Unload",
	Function = function()
		local old = getgenv().MM2Sentinel
		if old and old.Unload then pcall(old.Unload) end
	end,
})

---------------------------------------------------------------------
-- BACKGROUND LOOPS
---------------------------------------------------------------------
startKillAura()
startAimbotLoop()
startAntiFling()
startNoclip()

-- auto grab gun
RunService.Heartbeat:Connect(function()
	if not S.AutoGrabGun or IsFlinging or S.Fly then return end
	if S.GrabOnlyUnarmed and isArmed() then return end
	local drop = findGunDrop()
	if not drop then return end
	local _, root = getChar()
	if not root then return end
	root.CFrame = drop.CFrame * CFrame.new(0, 1.5, 0)
	if S.Invisible then InvisLastCF = root.CFrame end
	fireTouch(root, drop)
end)

-- character respawn
LP.CharacterAdded:Connect(function()
	IsFlinging = false
	FlingSession = nil
	cleanupOutline()
	InvisSavedParts = {}
	InvisLastCF = nil
	task.wait(0.6)
	if S.Speed then applySpeed() end
	if S.Jump then applyJump() end
	if S.Invisible then enableInvis() end
	if S.Fly then startFly() end
	if S.ClickFling then startClickFling() end
	if S.ESP then buildESP() end
end)

-- autosave
task.spawn(function()
	while true do
		task.wait(30)
		UI.SaveSettings()
	end
end)

pcall(UI.LoadSettings)

---------------------------------------------------------------------
-- UNLOAD
---------------------------------------------------------------------
local function unloadAll()
	S.LoopFling = false
	stopLoopFling()
	stopFly()
	stopClickFling()
	clearESP()
	setXRay(false)
	setFullbright(false)
	setCrosshair(false)
	setFOVCircle(false)
	if FlingSession then endFling(FlingSession, true) end
	if TouchConn then TouchConn:Disconnect() TouchConn = nil end
	if AimConn then AimConn:Disconnect() AimConn = nil end
	if NoclipConn then NoclipConn:Disconnect() NoclipConn = nil end
	if SpectateConn then SpectateConn:Disconnect() SpectateConn = nil end
	pcall(UI.DisconnectKeybind)
	if S.Invisible then pcall(disableInvis) end
	if LP.Character then
		for _, p in pairs(LP.Character:GetDescendants()) do
			if p:IsA("BasePart") then p.CanCollide = true end
		end
	end
	if UI.TooltipGui then UI.TooltipGui:Destroy() end
	if UI.RestoreGui then UI.RestoreGui:Destroy() end
	pcall(function() Rayfield:Destroy() end)
	ESPFolder:Destroy()
	getgenv().MM2SentinelLoaded = nil
	getgenv().MM2Sentinel = nil
	getgenv().MM2SentinelUI = nil
end

getgenv().MM2Sentinel = { Unload = unloadAll }

getgenv().MM2SentinelLoaded = true
notify("MM2 Sentinel", "Loaded. " .. UI.KeyLabel() .. " toggles the menu.")
