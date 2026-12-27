--[[
	MM2 Sentinel — VapeV4 UI
	Combined feature set from the current MM2 script scene + fixed fling engine.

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

	Menu key: RCTRL (rebindable in Settings, live label in the header). Input is
	handled through InputBegan plus a poll fallback behind one latch, so the key
	works even when the game marks it as processed. Notifications live on their
	own ScreenGui so they still fire while the menu is hidden, and a small "S"
	bubble on that overlay always gets you back in if the menu is hidden.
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
-- UI LIBRARY (VapeV4 shape)
---------------------------------------------------------------------
local UI = (function()
	local TweenService = game:GetService("TweenService")
	local UIS = UserInputService
	local RunService = game:GetService("RunService")

	local api = {}
	api.Objects = {}
	api.Registry = {}
	api.Notifications = true
	api.Tooltips = true
	api.Accent = Color3.fromRGB(5, 134, 105)
	api.Windows = {}
	api.Profiles = {}

	-- menu key state (declared up here so SetGuiKey and the poll share one upvalue)
	local KEY_LABELS = {
		RightControl = "RCTRL", LeftControl = "LCTRL", RightShift = "RSHIFT",
		LeftShift = "LSHIFT", Insert = "INSERT", Home = "HOME", Delete = "DEL",
	}
	local keyHeld, guiVisible = false, true
	local keyConns = {}
	local hintLabel

	api.GuiKey = Enum.KeyCode.RightControl
	api.KeyLabel = function()
		return KEY_LABELS[api.GuiKey.Name] or api.GuiKey.Name
	end
	api.SetGuiKey = function(code)
		api.GuiKey = code or Enum.KeyCode.RightControl
		keyHeld = UIS:IsKeyDown(api.GuiKey)
		if api.RefreshKeyHint then api.RefreshKeyHint() end
	end

	local function make(class, props, parent)
		local obj = Instance.new(class)
		for k, v in pairs(props or {}) do
			obj[k] = v
		end
		if parent then obj.Parent = parent end
		return obj
	end

	local function round(obj, n)
		make("UICorner", { CornerRadius = UDim.new(0, n or 4) }, obj)
	end

	local function stroke(obj, col, th)
		make("UIStroke", {
			Color = col or Color3.fromRGB(38, 37, 38),
			Thickness = th or 1,
			ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		}, obj)
	end

	local function draggable(frame, handle)
		local dragging, startPos, startFrame
		handle.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = true
				startPos = input.Position
				startFrame = frame.Position
			end
		end)
		UIS.InputChanged:Connect(function(input)
			if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
				local delta = input.Position - startPos
				frame.Position = UDim2.new(
					startFrame.X.Scale,
					startFrame.X.Offset + delta.X,
					startFrame.Y.Scale,
					startFrame.Y.Offset + delta.Y
				)
			end
		end)
		UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = false
			end
		end)
	end

	local MainGui = make("ScreenGui", {
		Name = "MM2Sentinel",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 999,
	})
	pcall(function()
		if syn and syn.protect_gui then
			syn.protect_gui(MainGui)
		end
	end)
	MainGui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
	api.MainGui = MainGui

	local NotifGui = make("ScreenGui", {
		Name = "MM2SentinelOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = 1000,
	})
	pcall(function()
		if syn and syn.protect_gui then
			syn.protect_gui(NotifGui)
		end
	end)
	NotifGui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
	api.NotifGui = NotifGui

	local NotifHolder = make("Frame", {
		Name = "Notifications",
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, -12, 0, 12),
		Size = UDim2.fromOffset(260, 400),
		BackgroundTransparency = 1,
		Parent = NotifGui,
	})
	make("UIListLayout", {
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
	}, NotifHolder)

	api.CreateNotification = function(title, text, duration)
		if not api.Notifications then return end
		local card = make("Frame", {
			Size = UDim2.new(1, 0, 0, 54),
			BackgroundColor3 = Color3.fromRGB(26, 25, 26),
			BackgroundTransparency = 0.06,
			Parent = NotifHolder,
		})
		round(card, 4)
		stroke(card)
		make("Frame", {
			Size = UDim2.new(0, 2, 1, 0),
			BackgroundColor3 = api.Accent,
			BorderSizePixel = 0,
			Parent = card,
		})
		make("TextLabel", {
			Size = UDim2.new(1, -16, 0, 18),
			Position = UDim2.fromOffset(10, 8),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(235, 235, 235),
			Text = title,
			Parent = card,
		})
		make("TextLabel", {
			Size = UDim2.new(1, -16, 0, 22),
			Position = UDim2.fromOffset(10, 26),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 11,
			TextWrapped = true,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(160, 160, 160),
			Text = text,
			Parent = card,
		})
		card.BackgroundTransparency = 1
		TweenService:Create(card, TweenInfo.new(0.15), { BackgroundTransparency = 0.06 }):Play()
		task.delay(duration or 3.5, function()
			if card and card.Parent then
				local fade = TweenService:Create(card, TweenInfo.new(0.25), { BackgroundTransparency = 1 })
				fade:Play()
				fade.Completed:Wait()
				card:Destroy()
			end
		end)
	end

	-- tooltip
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
		Parent = NotifGui,
	})
	round(Tooltip, 4)
	stroke(Tooltip)

	local function attachTooltip(object, text)
		if not text or text == "" then return end
		object.MouseEnter:Connect(function()
			if not api.Tooltips then return end
			local abs = object.AbsolutePosition
			Tooltip.Position = UDim2.fromOffset(abs.X, abs.Y + object.AbsoluteSize.Y + 4)
			Tooltip.Text = text
			Tooltip.Visible = true
		end)
		object.MouseLeave:Connect(function()
			Tooltip.Visible = false
		end)
	end

	-- main window
	local MainWindow = make("Frame", {
		Name = "MainWindow",
		Position = UDim2.fromOffset(8, 8),
		Size = UDim2.fromOffset(132, 40),
		BackgroundColor3 = Color3.fromRGB(26, 25, 26),
		BackgroundTransparency = 0.04,
		Parent = MainGui,
	})
	round(MainWindow, 4)
	stroke(MainWindow)
	local MainLayout = make("UIListLayout", {
		Padding = UDim.new(0, 2),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, MainWindow)

	local Header = make("Frame", {
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundTransparency = 1,
		LayoutOrder = 0,
		Parent = MainWindow,
	})
	draggable(MainWindow, Header)
	make("TextLabel", {
		Size = UDim2.new(1, -20, 0, 16),
		Position = UDim2.fromOffset(10, 6),
		BackgroundTransparency = 1,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = api.Accent,
		Text = "MM2 SENTINEL",
		Parent = Header,
	})
	hintLabel = make("TextLabel", {
		Size = UDim2.new(1, -20, 0, 12),
		Position = UDim2.fromOffset(10, 21),
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 10,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextColor3 = Color3.fromRGB(110, 110, 110),
		Text = "",
		Parent = Header,
	})
	api.RefreshKeyHint = function()
		hintLabel.Text = api.KeyLabel() .. " toggles"
	end
	api.RefreshKeyHint()
	make("Frame", {
		Size = UDim2.new(1, -16, 0, 1),
		Position = UDim2.fromOffset(8, 0),
		BackgroundColor3 = Color3.fromRGB(38, 37, 38),
		BorderSizePixel = 0,
		Parent = Header,
	}).Position = UDim2.new(0, 8, 1, -1)

	local order = 0
	api.CreateButton = function(argstable)
		order = order + 1
		local row = make("TextButton", {
			Size = UDim2.new(1, -8, 0, 26),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			AutoButtonColor = false,
			Text = "",
			LayoutOrder = order,
			Parent = MainWindow,
		})
		round(row, 3)
		local label = make("TextLabel", {
			Size = UDim2.new(1, -20, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(199, 199, 199),
			Text = argstable.Name,
			Parent = row,
		})
		local buttonapi = { Enabled = false }
		buttonapi.ToggleButton = function(bool, silent)
			buttonapi.Enabled = bool
			label.TextColor3 = bool and api.Accent or Color3.fromRGB(199, 199, 199)
			row.BackgroundTransparency = bool and 0.55 or 0.3
			if not silent and argstable.Function then
				task.spawn(argstable.Function, bool)
			end
		end
		row.MouseButton1Click:Connect(function()
			buttonapi.ToggleButton(not buttonapi.Enabled)
		end)
		attachTooltip(row, argstable.HoverText)
		api.Objects[argstable.Name] = buttonapi
		return buttonapi
	end

	-- color slider
	api.CreateColorSlider = function(name, callback)
		local row = make("Frame", {
			Size = UDim2.new(1, -8, 0, 46),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			LayoutOrder = 1000 + order,
			Parent = MainWindow,
		})
		round(row, 3)
		make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 14),
			Position = UDim2.fromOffset(10, 5),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(199, 199, 199),
			Text = name,
			Parent = row,
		})
		local swatch = make("Frame", {
			Size = UDim2.new(1, -20, 0, 8),
			Position = UDim2.fromOffset(10, 24),
			BackgroundColor3 = api.Accent,
			BorderSizePixel = 0,
			Parent = row,
		})
		round(swatch, 4)
		make("UIGradient", {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
				ColorSequenceKeypoint.new(0.17, Color3.fromRGB(255, 255, 0)),
				ColorSequenceKeypoint.new(0.33, Color3.fromRGB(0, 255, 0)),
				ColorSequenceKeypoint.new(0.5, Color3.fromRGB(0, 255, 255)),
				ColorSequenceKeypoint.new(0.66, Color3.fromRGB(0, 0, 255)),
				ColorSequenceKeypoint.new(0.83, Color3.fromRGB(255, 0, 255)),
				ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
			}),
		}, swatch)
		local dragging = false
		local function apply(x)
			local rel = math.clamp((x - swatch.AbsolutePosition.X) / swatch.AbsoluteSize.X, 0, 1)
			local color = Color3.fromHSV(rel, 0.9, 1)
			api.Accent = color
			swatch.BackgroundColor3 = color
			api.UpdateTheme()
			if callback then callback(color) end
		end
		swatch.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				dragging = true
				apply(input.Position.X)
			end
		end)
		UIS.InputChanged:Connect(function(input)
			if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
				apply(input.Position.X)
			end
		end)
		UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				dragging = false
			end
		end)
		return { SetValue = function() end }
	end

	-- settings dividers
	api.CreateDivider = function(text)
		local row = make("Frame", {
			Size = UDim2.new(1, -8, 0, 22),
			Position = UDim2.fromOffset(4, 0),
			BackgroundTransparency = 1,
			LayoutOrder = 900 + order,
			Parent = MainWindow,
		})
		make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 12),
			Position = UDim2.fromOffset(10, 6),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 10,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(95, 94, 95),
			Text = string.upper(text),
			Parent = row,
		})
	end

	api.CreateToggle = function(argstable)
		local row = make("TextButton", {
			Size = UDim2.new(1, -8, 0, 26),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			AutoButtonColor = false,
			Text = "",
			LayoutOrder = 800 + order,
			Parent = MainWindow,
		})
		round(row, 3)
		make("TextLabel", {
			Size = UDim2.new(1, -50, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(199, 199, 199),
			Text = argstable.Name,
			Parent = row,
		})
		local track = make("Frame", {
			Size = UDim2.fromOffset(28, 14),
			Position = UDim2.new(1, -36, 0.5, -7),
			BackgroundColor3 = Color3.fromRGB(54, 54, 54),
			Parent = row,
		})
		round(track, 8)
		local knob = make("Frame", {
			Size = UDim2.fromOffset(10, 10),
			Position = UDim2.fromOffset(2, 2),
			BackgroundColor3 = Color3.fromRGB(200, 200, 200),
			Parent = track,
		})
		round(knob, 8)
		local toggleapi = { Enabled = false }
		toggleapi.ToggleButton = function(bool, first)
			toggleapi.Enabled = bool
			local info = TweenInfo.new(first and 0 or 0.12)
			TweenService:Create(knob, info, { Position = UDim2.fromOffset(bool and 16 or 2, 2) }):Play()
			TweenService:Create(track, info, { BackgroundColor3 = bool and api.Accent or Color3.fromRGB(54, 54, 54) }):Play()
			if argstable.Function then
				task.spawn(argstable.Function, bool)
			end
		end
		row.MouseButton1Click:Connect(function()
			toggleapi.ToggleButton(not toggleapi.Enabled, false)
		end)
		attachTooltip(row, argstable.HoverText)
		api.Registry[argstable.Name] = {
			Type = "Toggle",
			Set = function(v) toggleapi.ToggleButton(v, true) end,
			Get = function() return toggleapi.Enabled end,
		}
		if argstable.Default ~= nil then
			toggleapi.ToggleButton(argstable.Default, true)
		end
		return toggleapi
	end

	api.CreateSlider = function(argstable)
		local row = make("Frame", {
			Size = UDim2.new(1, -8, 0, 38),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			LayoutOrder = 700 + order,
			Parent = MainWindow,
		})
		round(row, 3)
		make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 14),
			Position = UDim2.fromOffset(10, 5),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(199, 199, 199),
			Text = argstable.Name,
			Parent = row,
		})
		local valueLabel = make("TextLabel", {
			Size = UDim2.new(0, 60, 0, 14),
			Position = UDim2.new(1, -70, 0, 5),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Right,
			TextColor3 = api.Accent,
			Text = "",
			Parent = row,
		})
		local bar = make("Frame", {
			Size = UDim2.new(1, -20, 0, 5),
			Position = UDim2.fromOffset(10, 24),
			BackgroundColor3 = Color3.fromRGB(54, 54, 54),
			Parent = row,
		})
		round(bar, 4)
		local fill = make("Frame", {
			Size = UDim2.new(0, 0, 1, 0),
			BackgroundColor3 = api.Accent,
			BorderSizePixel = 0,
			Parent = bar,
		})
		round(fill, 4)
		local value = argstable.Default or argstable.Min
		local decimals = argstable.Decimals or 0
		local sliderapi = {}
		local function setValue(val, silent)
			val = math.clamp(val, argstable.Min, argstable.Max)
			if decimals == 0 then val = math.floor(val + 0.5) end
			value = val
			local alpha = (val - argstable.Min) / (argstable.Max - argstable.Min)
			fill.Size = UDim2.new(alpha, 0, 1, 0)
			valueLabel.Text = tostring(val) .. (argstable.Suffix or "")
			if not silent and argstable.Function then argstable.Function(val) end
		end
		sliderapi.SetValue = setValue
		sliderapi.GetValue = function() return value end
		local dragging = false
		bar.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then
				dragging = true
				local rel = math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
				setValue(argstable.Min + (argstable.Max - argstable.Min) * rel)
			end
		end)
		UIS.InputChanged:Connect(function(input)
			if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
				local rel = math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
				setValue(argstable.Min + (argstable.Max - argstable.Min) * rel)
			end
		end)
		UIS.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
		end)
		attachTooltip(row, argstable.HoverText)
		api.Registry[argstable.Name] = {
			Type = "Slider",
			Set = function(v) setValue(v, true) end,
			Get = function() return value end,
		}
		setValue(value, true)
		if argstable.Function then task.spawn(argstable.Function, value) end
		return sliderapi
	end

	api.CreateDropdown = function(argstable)
		local row = make("TextButton", {
			Size = UDim2.new(1, -8, 0, 26),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			AutoButtonColor = false,
			Text = "",
			LayoutOrder = 600 + order,
			Parent = MainWindow,
		})
		round(row, 3)
		make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 14),
			Position = UDim2.fromOffset(10, 6),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(120, 120, 120),
			Text = argstable.Name,
			Parent = row,
		})
		local current = argstable.Default or (argstable.Options and argstable.Options[1]) or ""
		local currentLabel = make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 14),
			Position = UDim2.fromOffset(10, 20),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = api.Accent,
			Text = tostring(current),
			Parent = row,
		})
		row.Size = UDim2.new(1, -8, 0, 36)
		local list = make("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			Position = UDim2.fromOffset(0, 38),
			BackgroundColor3 = Color3.fromRGB(24, 23, 24),
			Visible = false,
			Parent = row,
		})
		make("UIListLayout", { Padding = UDim.new(0, 1) }, list)
		local dropdownapi = {}
		local function rebuild(options)
			for _, c in ipairs(list:GetChildren()) do
				if c:IsA("TextButton") then c:Destroy() end
			end
			for i, opt in ipairs(options) do
				local optBtn = make("TextButton", {
					Size = UDim2.new(1, 0, 0, 22),
					BackgroundColor3 = Color3.fromRGB(31, 30, 31),
					BackgroundTransparency = 0.2,
					AutoButtonColor = false,
					Font = Enum.Font.Gotham,
					TextSize = 11,
					TextColor3 = Color3.fromRGB(190, 190, 190),
					Text = tostring(opt),
					LayoutOrder = i,
					Parent = list,
				})
				optBtn.MouseButton1Click:Connect(function()
					current = opt
					currentLabel.Text = tostring(opt)
					list.Visible = false
					list.Size = UDim2.new(1, 0, 0, 0)
					if argstable.Function then task.spawn(argstable.Function, opt) end
				end)
			end
			list.Size = UDim2.new(1, 0, 0, #options * 23)
		end
		row.MouseButton1Click:Connect(function()
			list.Visible = not list.Visible
		end)
		dropdownapi.Refresh = rebuild
		dropdownapi.GetValue = function() return current end
		rebuild(argstable.Options or {})
		if argstable.Function then task.spawn(argstable.Function, current) end
		return dropdownapi
	end
    	api.CreateTextBox = function(argstable)
		local row = make("Frame", {
			Size = UDim2.new(1, -8, 0, 30),
			Position = UDim2.fromOffset(4, 0),
			BackgroundColor3 = Color3.fromRGB(31, 30, 31),
			BackgroundTransparency = 0.3,
			LayoutOrder = 500 + order,
			Parent = MainWindow,
		})
		round(row, 3)
		local box = make("TextBox", {
			Size = UDim2.new(1, -12, 1, -8),
			Position = UDim2.fromOffset(6, 4),
			BackgroundTransparency = 1,
			Font = Enum.Font.Gotham,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(210, 210, 210),
			PlaceholderText = argstable.Placeholder or argstable.Name,
			PlaceholderColor3 = Color3.fromRGB(110, 110, 110),
			Text = "",
			ClearTextOnFocus = false,
			Parent = row,
		})
		box.FocusLost:Connect(function()
			if argstable.Function then task.spawn(argstable.Function, box.Text) end
		end)
		return { GetValue = function() return box.Text end }
	end

	-- window
	api.CreateMainWindow = function()
		return MainWindow
	end
	api.CreateWindow = function(argstable)
		local frame = make("Frame", {
			Name = argstable.Name,
			Position = UDim2.fromOffset(150, 8),
			Size = UDim2.fromOffset(212, 120),
			BackgroundColor3 = Color3.fromRGB(26, 25, 26),
			BackgroundTransparency = 0.04,
			Visible = false,
			Parent = MainGui,
		})
		round(frame, 4)
		stroke(frame)
		local titleBar = make("Frame", {
			Size = UDim2.new(1, 0, 0, 34),
			BackgroundTransparency = 1,
			Parent = frame,
		})
		draggable(frame, titleBar)
		make("TextLabel", {
			Size = UDim2.new(1, -20, 0, 14),
			Position = UDim2.fromOffset(10, 10),
			BackgroundTransparency = 1,
			Font = Enum.Font.GothamBold,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextColor3 = Color3.fromRGB(220, 220, 220),
			Text = string.upper(argstable.Name),
			Parent = titleBar,
		})
		local line = make("Frame", {
			Size = UDim2.new(1, -16, 0, 1),
			Position = UDim2.new(0, 8, 1, -1),
			BackgroundColor3 = Color3.fromRGB(38, 37, 38),
			BorderSizePixel = 0,
			Parent = titleBar,
		})
		local list = make("ScrollingFrame", {
			Size = UDim2.new(1, 0, 1, -38),
			Position = UDim2.fromOffset(0, 36),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			ScrollBarImageColor3 = Color3.fromRGB(60, 60, 60),
			CanvasSize = UDim2.new(),
			Parent = frame,
		})
		local layout = make("UIListLayout", {
			Padding = UDim.new(0, 2),
			SortOrder = Enum.SortOrder.LayoutOrder,
		}, list)
		layout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
			list.CanvasSize = UDim2.new(0, 0, 0, layout.AbsoluteContentSize.Y + 8)
			frame.Size = UDim2.new(0, 212, 0, math.clamp(layout.AbsoluteContentSize.Y + 46, 90, 460))
		end)

		local windowapi = { Name = argstable.Name, Frame = frame, Visible = false }
		local sortIndex = 0

		windowapi.SetVisible = function(bool)
			windowapi.Visible = bool
			frame.Visible = bool
			local btn = api.Objects[argstable.Name]
			if btn then
				-- silent: the nav button's own callback calls back into SetVisible
				btn.ToggleButton(bool, true)
			end
		end

		local function panel(parent, orderValue)
			local container = make("Frame", {
				Size = UDim2.new(1, 0, 0, 0),
				BackgroundTransparency = 1,
				LayoutOrder = orderValue,
				Parent = parent,
			})
			local pLayout = make("UIListLayout", {
				Padding = UDim.new(0, 2),
				SortOrder = Enum.SortOrder.LayoutOrder,
			}, container)
			container.AutomaticSize = Enum.AutomaticSize.Y
			return container, pLayout
		end

		local function buildControls(target, parentContainer, orderBase)
			local ctrl = {}
			local idx = orderBase

			local function nextOrder()
				idx = idx + 1
				return idx
			end

			local function miniToggle(argstable2)
				local row = make("TextButton", {
					Size = UDim2.new(1, -12, 0, 24),
					Position = UDim2.fromOffset(12, 0),
					BackgroundColor3 = Color3.fromRGB(31, 30, 31),
					BackgroundTransparency = 0.45,
					AutoButtonColor = false,
					Text = "",
					LayoutOrder = nextOrder(),
					Parent = parentContainer,
				})
				round(row, 3)
				make("TextLabel", {
					Size = UDim2.new(1, -50, 1, 0),
					Position = UDim2.fromOffset(8, 0),
					BackgroundTransparency = 1,
					Font = Enum.Font.Gotham,
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = Color3.fromRGB(185, 185, 185),
					Text = argstable2.Name,
					Parent = row,
				})
				local track = make("Frame", {
					Size = UDim2.fromOffset(26, 13),
					Position = UDim2.new(1, -33, 0.5, -6),
					BackgroundColor3 = Color3.fromRGB(54, 54, 54),
					Parent = row,
				})
				round(track, 8)
				local knob = make("Frame", {
					Size = UDim2.fromOffset(9, 9),
					Position = UDim2.fromOffset(2, 2),
					BackgroundColor3 = Color3.fromRGB(200, 200, 200),
					Parent = track,
				})
				round(knob, 8)
				local t = { Enabled = false }
				t.ToggleButton = function(bool, first)
					t.Enabled = bool
					local info = TweenInfo.new(first and 0 or 0.12)
					TweenService:Create(knob, info, { Position = UDim2.fromOffset(bool and 15 or 2, 2) }):Play()
					TweenService:Create(track, info, { BackgroundColor3 = bool and api.Accent or Color3.fromRGB(54, 54, 54) }):Play()
					if argstable2.Function then task.spawn(argstable2.Function, bool) end
				end
				row.MouseButton1Click:Connect(function() t.ToggleButton(not t.Enabled, false) end)
				attachTooltip(row, argstable2.HoverText)
				api.Registry[target.Name .. "_" .. argstable2.Name] = {
					Type = "Toggle",
					Set = function(v) t.ToggleButton(v, true) end,
					Get = function() return t.Enabled end,
				}
				if argstable2.Default ~= nil then t.ToggleButton(argstable2.Default, true) end
				return t
			end

			local function miniSlider(argstable2)
				local row = make("Frame", {
					Size = UDim2.new(1, -12, 0, 34),
					Position = UDim2.fromOffset(12, 0),
					BackgroundColor3 = Color3.fromRGB(31, 30, 31),
					BackgroundTransparency = 0.45,
					LayoutOrder = nextOrder(),
					Parent = parentContainer,
				})
				round(row, 3)
				make("TextLabel", {
					Size = UDim2.new(1, -20, 0, 13),
					Position = UDim2.fromOffset(8, 4),
					BackgroundTransparency = 1,
					Font = Enum.Font.Gotham,
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = Color3.fromRGB(185, 185, 185),
					Text = argstable2.Name,
					Parent = row,
				})
				local valueLabel = make("TextLabel", {
					Size = UDim2.new(0, 60, 0, 13),
					Position = UDim2.new(1, -68, 0, 4),
					BackgroundTransparency = 1,
					Font = Enum.Font.Gotham,
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Right,
					TextColor3 = api.Accent,
					Text = "",
					Parent = row,
				})
				local bar = make("Frame", {
					Size = UDim2.new(1, -16, 0, 4),
					Position = UDim2.fromOffset(8, 22),
					BackgroundColor3 = Color3.fromRGB(54, 54, 54),
					Parent = row,
				})
				round(bar, 3)
				local fill = make("Frame", {
					Size = UDim2.new(0, 0, 1, 0),
					BackgroundColor3 = api.Accent,
					BorderSizePixel = 0,
					Parent = bar,
				})
				round(fill, 3)
				local value = argstable2.Default or argstable2.Min
				local decimals = argstable2.Decimals or 0
				local sapi = {}
				local function setValue(val, silent)
					val = math.clamp(val, argstable2.Min, argstable2.Max)
					if decimals == 0 then val = math.floor(val + 0.5) end
					value = val
					fill.Size = UDim2.new((val - argstable2.Min) / (argstable2.Max - argstable2.Min), 0, 1, 0)
					valueLabel.Text = tostring(val) .. (argstable2.Suffix or "")
					if not silent and argstable2.Function then argstable2.Function(val) end
				end
				sapi.SetValue = setValue
				sapi.GetValue = function() return value end
				local dragging = false
				bar.InputBegan:Connect(function(input)
					if input.UserInputType == Enum.UserInputType.MouseButton1 then
						dragging = true
						setValue(argstable2.Min + (argstable2.Max - argstable2.Min) * math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1))
					end
				end)
				UIS.InputChanged:Connect(function(input)
					if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
						setValue(argstable2.Min + (argstable2.Max - argstable2.Min) * math.clamp((input.Position.X - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1))
					end
				end)
				UIS.InputEnded:Connect(function(input)
					if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
				end)
				attachTooltip(row, argstable2.HoverText)
				api.Registry[target.Name .. "_" .. argstable2.Name] = {
					Type = "Slider",
					Set = function(v) setValue(v, true) end,
					Get = function() return value end,
				}
				setValue(value, true)
				if argstable2.Function then task.spawn(argstable2.Function, value) end
				return sapi
			end

			local function miniDropdown(argstable2)
				local row = make("TextButton", {
					Size = UDim2.new(1, -12, 0, 30),
					Position = UDim2.fromOffset(12, 0),
					BackgroundColor3 = Color3.fromRGB(31, 30, 31),
					BackgroundTransparency = 0.45,
					AutoButtonColor = false,
					Text = "",
					LayoutOrder = nextOrder(),
					Parent = parentContainer,
				})
				round(row, 3)
				make("TextLabel", {
					Size = UDim2.new(1, -16, 0, 12),
					Position = UDim2.fromOffset(8, 3),
					BackgroundTransparency = 1,
					Font = Enum.Font.Gotham,
					TextSize = 10,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = Color3.fromRGB(120, 120, 120),
					Text = argstable2.Name,
					Parent = row,
				})
				local current = argstable2.Default or argstable2.Options[1]
				local currentLabel = make("TextLabel", {
					Size = UDim2.new(1, -16, 0, 14),
					Position = UDim2.fromOffset(8, 14),
					BackgroundTransparency = 1,
					Font = Enum.Font.GothamBold,
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextColor3 = api.Accent,
					Text = tostring(current),
					Parent = row,
				})
				local listFrame = make("Frame", {
					Size = UDim2.new(1, 0, 0, 0),
					Position = UDim2.fromOffset(0, 31),
					BackgroundColor3 = Color3.fromRGB(24, 23, 24),
					Visible = false,
					Parent = row,
				})
				make("UIListLayout", { Padding = UDim.new(0, 1) }, listFrame)
				local dapi = {}
				local function selectOption(opt)
					current = opt
					currentLabel.Text = tostring(opt)
					listFrame.Visible = false
					listFrame.Size = UDim2.new(1, 0, 0, 0)
					if argstable2.Function then task.spawn(argstable2.Function, opt) end
				end
				local function rebuild(options)
					for _, c in ipairs(listFrame:GetChildren()) do
						if c:IsA("TextButton") then c:Destroy() end
					end
					for i, opt in ipairs(options) do
						local b = make("TextButton", {
							Size = UDim2.new(1, 0, 0, 21),
							BackgroundColor3 = Color3.fromRGB(31, 30, 31),
							BackgroundTransparency = 0.2,
							AutoButtonColor = false,
							Font = Enum.Font.Gotham,
							TextSize = 11,
							TextColor3 = Color3.fromRGB(190, 190, 190),
							Text = tostring(opt),
							LayoutOrder = i,
							Parent = listFrame,
						})
						b.MouseButton1Click:Connect(function()
							selectOption(opt)
						end)
					end
					listFrame.Size = UDim2.new(1, 0, 0, #options * 22)
				end
				row.MouseButton1Click:Connect(function() listFrame.Visible = not listFrame.Visible end)
				dapi.Refresh = rebuild
				dapi.GetValue = function() return current end
				dapi.Select = selectOption
				rebuild(argstable2.Options)
				api.Registry[target.Name .. "_" .. argstable2.Name] = {
					Type = "Dropdown",
					Set = function(v)
						for _, opt in ipairs(argstable2.Options or {}) do
							if opt == v then
								selectOption(opt)
								return
							end
						end
					end,
					Get = function() return current end,
				}
				if argstable2.Function then task.spawn(argstable2.Function, current) end
				return dapi
			end

			local function miniButton(argstable2)
				local row = make("TextButton", {
					Size = UDim2.new(1, -12, 0, 24),
					Position = UDim2.fromOffset(12, 0),
					BackgroundColor3 = Color3.fromRGB(31, 30, 31),
					BackgroundTransparency = 0.45,
					AutoButtonColor = false,
					Font = Enum.Font.Gotham,
					TextSize = 11,
					TextColor3 = Color3.fromRGB(199, 199, 199),
					Text = argstable2.Name,
					LayoutOrder = nextOrder(),
					Parent = parentContainer,
				})
				round(row, 3)
				row.MouseButton1Click:Connect(function()
					if argstable2.Function then task.spawn(argstable2.Function) end
				end)
				attachTooltip(row, argstable2.HoverText)
				return row
			end

			ctrl.CreateToggle = miniToggle
			ctrl.CreateSlider = miniSlider
			ctrl.CreateDropdown = miniDropdown
			ctrl.CreateButton = miniButton
			return ctrl
		end

		windowapi.CreateOptionsButton = function(argstable)
			sortIndex = sortIndex + 1
			local myOrder = sortIndex
			local wrapper = make("Frame", {
				Size = UDim2.new(1, -6, 0, 24),
				Position = UDim2.fromOffset(3, 0),
				BackgroundTransparency = 1,
				LayoutOrder = myOrder,
				Parent = list,
			})
			make("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, wrapper)
			wrapper.AutomaticSize = Enum.AutomaticSize.Y

			local row = make("TextButton", {
				Size = UDim2.new(1, 0, 0, 24),
				BackgroundColor3 = Color3.fromRGB(31, 30, 31),
				BackgroundTransparency = 0.15,
				AutoButtonColor = false,
				Text = "",
				LayoutOrder = 0,
				Parent = wrapper,
			})
			round(row, 3)
			local label = make("TextLabel", {
				Size = UDim2.new(1, -84, 1, 0),
				Position = UDim2.fromOffset(8, 0),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Color3.fromRGB(199, 199, 199),
				Text = argstable.Name,
				Parent = row,
			})
			local arrow = make("TextButton", {
				Size = UDim2.fromOffset(14, 14),
				Position = UDim2.new(1, -56, 0.5, -7),
				BackgroundTransparency = 1,
				Font = Enum.Font.GothamBold,
				TextSize = 12,
				TextColor3 = Color3.fromRGB(110, 110, 110),
				Text = "+",
				Parent = row,
			})
			local keybindBtn = make("TextButton", {
				Size = UDim2.fromOffset(30, 14),
				Position = UDim2.new(1, -40, 0.5, -7),
				BackgroundColor3 = Color3.fromRGB(45, 44, 45),
				BackgroundTransparency = 0.2,
				AutoButtonColor = false,
				Font = Enum.Font.Gotham,
				TextSize = 10,
				TextColor3 = Color3.fromRGB(150, 150, 150),
				Text = "",
				Parent = row,
			})
			round(keybindBtn, 3)
			local track = make("Frame", {
				Size = UDim2.new(0, 26, 0, 13),
				Position = UDim2.new(1, -14, 0.5, -6),
				BackgroundColor3 = Color3.fromRGB(54, 54, 54),
				Parent = row,
			})
			round(track, 8)
			local knob = make("Frame", {
				Size = UDim2.fromOffset(9, 9),
				Position = UDim2.fromOffset(2, 2),
				BackgroundColor3 = Color3.fromRGB(200, 200, 200),
				Parent = track,
			})
			round(knob, 8)

			local buttonapi = { Name = argstable.Name, Enabled = false, Keybind = "" }
			local panelOpen = false
			local container = panel(wrapper, 1)
			container.Visible = false
			local controls = buildControls(buttonapi, container, 0)
			buttonapi.CreateToggle = controls.CreateToggle
			buttonapi.CreateSlider = controls.CreateSlider
			buttonapi.CreateDropdown = controls.CreateDropdown
			buttonapi.CreateButton = controls.CreateButton

			buttonapi.ToggleButton = function(bool, first)
				buttonapi.Enabled = bool
				local info = TweenInfo.new(first and 0 or 0.12)
				TweenService:Create(knob, info, { Position = UDim2.fromOffset(bool and 15 or 2, 2) }):Play()
				TweenService:Create(track, info, { BackgroundColor3 = bool and api.Accent or Color3.fromRGB(54, 54, 54) }):Play()
				label.TextColor3 = bool and Color3.fromRGB(255, 255, 255) or Color3.fromRGB(199, 199, 199)
				if bool then
					row.BackgroundColor3 = api.Accent
					row.BackgroundTransparency = 0.78
				else
					row.BackgroundColor3 = Color3.fromRGB(31, 30, 31)
					row.BackgroundTransparency = 0.15
				end
				if api.ToggleNotifications and not first then
					api.CreateNotification(argstable.Name, bool and "Enabled" or "Disabled", 2)
				end
				if argstable.Function then
					task.spawn(argstable.Function, bool)
				end
			end

			buttonapi.SetKeybind = function(key)
				buttonapi.Keybind = key or ""
				keybindBtn.Text = buttonapi.Keybind
				keybindBtn.Visible = buttonapi.Keybind ~= ""
			end

			local capturing = false
			keybindBtn.MouseButton1Click:Connect(function()
				capturing = true
				keybindBtn.Text = "..."
			end)

			UIS.InputBegan:Connect(function(input, processed)
				if capturing and input.UserInputType == Enum.UserInputType.Keyboard then
					capturing = false
					if input.KeyCode == Enum.KeyCode.Backspace then
						buttonapi.SetKeybind("")
					else
						buttonapi.SetKeybind(input.KeyCode.Name)
					end
					return
				end
				if not processed and buttonapi.Keybind ~= "" and input.KeyCode.Name == buttonapi.Keybind then
					buttonapi.ToggleButton(not buttonapi.Enabled, false)
				end
			end)

			row.MouseButton1Click:Connect(function()
				buttonapi.ToggleButton(not buttonapi.Enabled, false)
			end)
			arrow.MouseButton1Click:Connect(function()
				panelOpen = not panelOpen
				container.Visible = panelOpen
				arrow.Text = panelOpen and "-" or "+"
			end)

			attachTooltip(row, argstable.HoverText)
			api.Registry["MOD_" .. argstable.Name] = {
				Type = "Toggle",
				Set = function(v) buttonapi.ToggleButton(v, true) end,
				Get = function() return buttonapi.Enabled end,
			}
			if argstable.Default ~= nil then
				buttonapi.ToggleButton(argstable.Default, true)
			end
			return buttonapi
		end

		windowapi.CreateToggle = function(argstable)
			return buildControls(windowapi, list, 0).CreateToggle(argstable)
		end
		windowapi.CreateSlider = function(argstable)
			return buildControls(windowapi, list, 0).CreateSlider(argstable)
		end
		windowapi.CreateDropdown = function(argstable)
			return buildControls(windowapi, list, 0).CreateDropdown(argstable)
		end
		windowapi.CreateButton = function(argstable)
			return buildControls(windowapi, list, 0).CreateButton(argstable)
		end

		-- window-level accent picker (lives inside the window's scrolling list)
		windowapi.CreateColorSlider = function(name, callback)
			local row = make("Frame", {
				Size = UDim2.new(1, -12, 0, 40),
				Position = UDim2.fromOffset(12, 0),
				BackgroundColor3 = Color3.fromRGB(31, 30, 31),
				BackgroundTransparency = 0.45,
				LayoutOrder = 0,
				Parent = list,
			})
			round(row, 3)
			make("TextLabel", {
				Size = UDim2.new(1, -16, 0, 12),
				Position = UDim2.fromOffset(8, 4),
				BackgroundTransparency = 1,
				Font = Enum.Font.Gotham,
				TextSize = 10,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextColor3 = Color3.fromRGB(120, 120, 120),
				Text = name,
				Parent = row,
			})
			local swatch = make("Frame", {
				Size = UDim2.new(1, -16, 0, 12),
				Position = UDim2.fromOffset(8, 21),
				BackgroundColor3 = api.Accent,
				BorderSizePixel = 0,
				Parent = row,
			})
			round(swatch, 3)
			make("UIGradient", {
				Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
					ColorSequenceKeypoint.new(0.17, Color3.fromRGB(255, 255, 0)),
					ColorSequenceKeypoint.new(0.33, Color3.fromRGB(0, 255, 0)),
					ColorSequenceKeypoint.new(0.5, Color3.fromRGB(0, 255, 255)),
					ColorSequenceKeypoint.new(0.66, Color3.fromRGB(0, 0, 255)),
					ColorSequenceKeypoint.new(0.83, Color3.fromRGB(255, 0, 255)),
					ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
				}),
			}, swatch)
			local dragging = false
			local function apply(x)
				local rel = math.clamp((x - swatch.AbsolutePosition.X) / swatch.AbsoluteSize.X, 0, 1)
				local color = Color3.fromHSV(rel, 0.9, 1)
				api.Accent = color
				swatch.BackgroundColor3 = color
				api.UpdateTheme()
				if callback then task.spawn(callback, color) end
			end
			swatch.InputBegan:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then
					dragging = true
					apply(input.Position.X)
				end
			end)
			UIS.InputChanged:Connect(function(input)
				if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
					apply(input.Position.X)
				end
			end)
			UIS.InputEnded:Connect(function(input)
				if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
			end)
			attachTooltip(row, "Drag to change the accent colour.")
			return { SetValue = function() end }
		end

		api.Windows[argstable.Name] = windowapi
		return windowapi
	end

	api.UpdateTheme = function()
		for _, btn in pairs(api.Objects) do
			if btn.Enabled then
				-- refreshed through toggle callbacks
			end
		end
	end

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
		for name, val in pairs(decoded) do
			if name == "__accent" and type(val) == "table" then
				api.Accent = Color3.new(val[1], val[2], val[3])
			elseif api.Registry[name] then
				pcall(api.Registry[name].Set, val)
			end
		end
	end

	-- GUI toggle keybind -------------------------------------------------
	-- Two paths feed one latch so a press toggles exactly once:
	--   1) InputBegan, which still fires when the game marks RCTRL as
	--      processed (gameProcessedEvent = true) -- why the old build looked dead.
	--   2) RenderStepped polling as a fallback for executors that never deliver
	--      modifier keys, with a latch reset so a held key can't wedge the toggle.
	-- keyHeld is the latch: whichever path sees the press first wins and the
	-- other one returns early. No time-based debounce, so fast double-taps work.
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
		Parent = NotifGui,
	})
	round(Restore, 4)
	stroke(Restore, api.Accent, 1)

	local function setGuiVisible(bool)
		guiVisible = bool
		MainGui.Enabled = bool
		NotifGui.Enabled = true
		Restore.Visible = not bool
		Tooltip.Visible = false
		keyHeld = UIS:IsKeyDown(api.GuiKey)
	end
	api.SetGuiVisible = setGuiVisible
	api.GetGuiVisible = function() return guiVisible end

	api.ToggleGui = function()
		setGuiVisible(not guiVisible)
	end

	table.insert(keyConns, Restore.MouseButton1Click:Connect(function()
		setGuiVisible(true)
	end))

	table.insert(keyConns, UIS.InputBegan:Connect(function(input, processed)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if input.KeyCode ~= api.GuiKey then return end
		if keyHeld then return end -- the poll already handled this press
		if UIS:GetFocusedTextBox() then return end
		keyHeld = true
		api.ToggleGui()
	end))

	table.insert(keyConns, UIS.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == api.GuiKey then
			keyHeld = false
		end
	end))

	table.insert(keyConns, UIS.WindowFocusReleased:Connect(function()
		keyHeld = false
	end))

	table.insert(keyConns, RunService.RenderStepped:Connect(function()
		if UIS:GetFocusedTextBox() then
			keyHeld = UIS:IsKeyDown(api.GuiKey)
			return
		end
		local down = UIS:IsKeyDown(api.GuiKey)
		if down and not keyHeld then
			keyHeld = true
			api.ToggleGui()
		elseif not down and keyHeld then
			keyHeld = false
		end
	end))

	api.DisconnectKeybind = function()
		for _, conn in ipairs(keyConns) do
			pcall(function() conn:Disconnect() end)
		end
		keyConns = {}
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
-- WINDOWS
---------------------------------------------------------------------
local GUI = UI.CreateMainWindow()

local Combat = UI.CreateWindow({ Name = "Combat" })
local Blatant = UI.CreateWindow({ Name = "Blatant" })
local Render = UI.CreateWindow({ Name = "Render" })
local Utility = UI.CreateWindow({ Name = "Utility" })
local World = UI.CreateWindow({ Name = "World" })
local Settings = UI.CreateWindow({ Name = "Settings" })

UI.CreateButton({ Name = "Combat", Function = function(v) Combat.SetVisible(v) end })
UI.CreateButton({ Name = "Blatant", Function = function(v) Blatant.SetVisible(v) end })
UI.CreateButton({ Name = "Render", Function = function(v) Render.SetVisible(v) end })
UI.CreateButton({ Name = "Utility", Function = function(v) Utility.SetVisible(v) end })
UI.CreateButton({ Name = "World", Function = function(v) World.SetVisible(v) end })
UI.CreateDivider("Config")
UI.CreateButton({ Name = "Settings", Function = function(v) Settings.SetVisible(v) end })

Combat.SetVisible(true)

---------------------------------------------------------------------
-- COMBAT UI
---------------------------------------------------------------------
local KillAuraBtn = Combat.CreateOptionsButton({
	Name = "Kill Aura",
	Function = function(v) S.KillAura = v end,
	HoverText = "Swing the knife at anyone in range, through walls.",
})
KillAuraBtn.CreateSlider({ Name = "Range", Min = 5, Max = 300, Default = 30, Suffix = "m", Function = function(v) S.KillAuraRange = v end })
KillAuraBtn.CreateSlider({ Name = "Hit Delay", Min = 0.05, Max = 0.5, Default = 0.12, Decimals = 2, Suffix = "s", Function = function(v) S.KillAuraDelay = v end })

local AimbotBtn = Combat.CreateOptionsButton({
	Name = "Aimbot",
	Function = function(v) S.Aimbot = v end,
	HoverText = "Camera locks onto the selected role.",
})
AimbotBtn.SetKeybind("E")
AimbotBtn.CreateDropdown({ Name = "Target", Options = { "Murderer", "Sheriff", "Nearest" }, Default = "Murderer", Function = function(v) S.AimbotTarget = v end })
AimbotBtn.CreateSlider({ Name = "FOV", Min = 20, Max = 400, Default = 140, Function = function(v) S.AimbotFOV = v end })
AimbotBtn.CreateSlider({ Name = "Smoothing", Min = 0, Max = 0.95, Default = 0.4, Decimals = 2, Function = function(v) S.AimbotSmooth = v end })
AimbotBtn.CreateSlider({ Name = "Prediction", Min = 0, Max = 0.5, Default = 0.12, Decimals = 2, Suffix = "s", Function = function(v) S.AimbotPrediction = v end })

Combat.CreateOptionsButton({
	Name = "Silent Aim",
	Function = function(v) S.SilentAim = v end,
	HoverText = "Bullets hit the target without moving the camera.",
})
Combat.CreateOptionsButton({
	Name = "Auto Shoot",
	Function = function(v) S.AutoShoot = v end,
	HoverText = "Fires automatically when a target enters FOV.",
})
Combat.CreateOptionsButton({
	Name = "Auto Grab Gun",
	Function = function(v) S.AutoGrabGun = v end,
	HoverText = "Teleports onto a dropped gun the instant it spawns.",
}).CreateToggle({ Name = "Only when unarmed", Default = true, Function = function(v) S.GrabOnlyUnarmed = v end })
Combat.CreateButton({ Name = "Grab Gun Now", Function = grabGun })
Combat.CreateButton({ Name = "Kill Murderer", Function = function() killRole("Murderer") end, HoverText = "Fling-kills the murderer from anywhere." })
Combat.CreateButton({ Name = "Kill Sheriff", Function = function() killRole("Sheriff") end })

local FlingBtn = Combat.CreateOptionsButton({
	Name = "Fling Engine",
	Function = function() end,
	HoverText = "Expand for the fling controls.",
})
FlingBtn.CreateDropdown({ Name = "Method", Options = { "Anchored", "Velocity", "Jitter", "Orbit", "Weld", "Network" }, Default = "Anchored", Function = function(v) S.FlingMethod = v end })
FlingBtn.CreateSlider({ Name = "Power", Min = 10000, Max = 1000000, Default = 120000, Function = function(v) S.FlingPower = v end })
FlingBtn.CreateSlider({ Name = "Duration", Min = 0.3, Max = 6, Default = 1.6, Decimals = 1, Suffix = "s", Function = function(v) S.FlingDuration = v end })
FlingBtn.CreateButton({ Name = "Fling Nearest", Function = flingNearest })
FlingBtn.CreateButton({ Name = "Fling All", Function = flingAll })
FlingBtn.CreateToggle({ Name = "Click Fling Tool", Function = function(v)
	if v then startClickFling() else stopClickFling() end
end })
FlingBtn.CreateToggle({ Name = "Touch Fling", Function = function(v)
	if v then startTouchFling() elseif TouchConn then TouchConn:Disconnect() TouchConn = nil end
end })
FlingBtn.CreateToggle({ Name = "Loop Fling", Function = function(v)
	if v then startLoopFling() else stopLoopFling() end
end })
FlingBtn.CreateButton({ Name = "Force Release", Function = function()
	S.LoopFling = false
	stopLoopFling()
	if FlingSession then endFling(FlingSession, true) else restoreCharacter() end
	notify("Fling", "Reset")
end })
FlingBtn.CreateToggle({ Name = "Anti-Fling", Function = function(v) S.AntiFling = v end })

---------------------------------------------------------------------
-- BLATANT UI
---------------------------------------------------------------------
Blatant.CreateOptionsButton({
	Name = "Invisibility",
	Function = function(v)
		if v then enableInvis() else disableInvis() end
	end,
	HoverText = "Body replicates 5000 studs up, cyan outline stays with you.",
})
Blatant.CreateOptionsButton({
	Name = "Fly",
	Function = function(v) if v then startFly() else stopFly() end end,
}).CreateSlider({ Name = "Speed", Min = 10, Max = 300, Default = 55, Function = function(v) S.FlySpeed = v end })
Blatant.CreateOptionsButton({
	Name = "Noclip",
	Function = function(v) S.Noclip = v end,
})
Blatant.CreateOptionsButton({
	Name = "Speed Hack",
	Function = function(v) S.Speed = v applySpeed() end,
}).CreateSlider({ Name = "Walk Speed", Min = 16, Max = 250, Default = 90, Function = function(v) S.WalkSpeed = v applySpeed() end })
Blatant.CreateOptionsButton({
	Name = "Jump Power",
	Function = function(v) S.Jump = v applyJump() end,
}).CreateSlider({ Name = "Power", Min = 50, Max = 300, Default = 110, Function = function(v) S.JumpPower = v applyJump() end })
Blatant.CreateOptionsButton({
	Name = "Infinite Jump",
	Function = function(v) S.InfiniteJump = v end,
})
Blatant.CreateOptionsButton({
	Name = "Anti-Kick",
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
local ESPBtn = Render.CreateOptionsButton({
	Name = "Player ESP",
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
ESPBtn.CreateToggle({ Name = "Box", Default = true, Function = function(v) S.ESPBox = v end })
ESPBtn.CreateToggle({ Name = "Health Bar", Default = true, Function = function(v) S.ESPHealth = v end })
ESPBtn.CreateToggle({ Name = "Chams", Function = function(v) S.ESPChams = v end })

Render.CreateOptionsButton({
	Name = "Item ESP",
	Function = function(v)
		S.ItemESP = v
		if v then task.spawn(buildItemESP) end
	end,
})
Render.CreateOptionsButton({
	Name = "Coin ESP",
	Function = function(v)
		S.CoinESP = v
		if v then task.spawn(buildItemESP) end
	end,
})
Render.CreateOptionsButton({
	Name = "Fullbright",
	Function = function(v) S.Fullbright = v setFullbright(v) end,
})
Render.CreateOptionsButton({
	Name = "X-Ray",
	Function = function(v) S.XRay = v setXRay(v) end,
}).CreateSlider({ Name = "Alpha", Min = 0.3, Max = 0.95, Default = 0.8, Decimals = 2, Function = function(v)
	S.XRayAlpha = v
	if S.XRay then
		for part in pairs(XRaySaved) do
			if part.Parent then part.Transparency = v end
		end
	end
end })
Render.CreateOptionsButton({
	Name = "FOV Circle",
	Function = function(v) S.FOVCircle = v setFOVCircle(v) end,
})
Render.CreateOptionsButton({
	Name = "Crosshair",
	Function = function(v) S.Crosshair = v setCrosshair(v) end,
})

---------------------------------------------------------------------
-- UTILITY UI
---------------------------------------------------------------------
local PlayerDropdown = Utility.CreateDropdown({ Name = "Player", Options = { "" }, Default = "" })
task.spawn(function()
	while true do
		task.wait(2)
		local names = {}
		for _, plr in pairs(Players:GetPlayers()) do
			if plr ~= LP then table.insert(names, plr.Name) end
		end
		if #names == 0 then names = { "" } end
		pcall(PlayerDropdown.Refresh, names)
	end
end)

Utility.CreateButton({ Name = "Teleport to Player", Function = function()
	local plr = Players:FindFirstChild(PlayerDropdown.GetValue())
	if plr and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart") then
		teleport(plr.Character.HumanoidRootPart.CFrame)
	end
end })
Utility.CreateButton({ Name = "Spectate Player", Function = function()
	local plr = Players:FindFirstChild(PlayerDropdown.GetValue())
	if not plr or not plr.Character then return end
	if SpectateConn then SpectateConn:Disconnect() end
	SpectateConn = RunService.RenderStepped:Connect(function()
		local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
		if hum then workspace.CurrentCamera.CameraSubject = hum end
	end)
end })
Utility.CreateButton({ Name = "Stop Spectating", Function = function()
	if SpectateConn then SpectateConn:Disconnect() SpectateConn = nil end
	local _, _, hum = getChar()
	if hum then workspace.CurrentCamera.CameraSubject = hum end
end })
Utility.CreateButton({ Name = "Teleport to Map", Function = function()
	local map = workspace:FindFirstChild("Map") or workspace:FindFirstChild("CurrentMap")
	local target
	if map then target = map:FindFirstChildWhichIsA("SpawnLocation", true) or map:FindFirstChildWhichIsA("BasePart", true) end
	if not target then
		local list = coins()
		if list[1] then target = list[1] end
	end
	if target then teleport(target.CFrame) else notify("Teleport", "No map detected") end
end })
Utility.CreateButton({ Name = "Teleport to Lobby", Function = function()
	local lobby = workspace:FindFirstChild("Lobby")
	local target = lobby and (lobby:FindFirstChildWhichIsA("SpawnLocation", true) or lobby:FindFirstChildWhichIsA("BasePart", true))
	if target then teleport(target.CFrame) else teleport(CFrame.new(0, 60, 0)) end
end })
Utility.CreateButton({ Name = "Respawn", Function = function()
	local char = LP.Character
	if char then char:BreakJoints() end
end })
Utility.CreateButton({ Name = "Rejoin", Function = function()
	TeleportService:Teleport(game.PlaceId, LP)
end })
Utility.CreateOptionsButton({
	Name = "Anti-AFK",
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
World.CreateOptionsButton({
	Name = "Auto Farm Coins",
	Function = function(v)
		S.AutoFarm = v
		if v then task.spawn(autoFarmLoop) end
	end,
}).CreateSlider({ Name = "Tween Speed", Min = 0.1, Max = 2, Default = 0.35, Decimals = 2, Suffix = "s", Function = function(v) S.FarmSpeed = v end })
World.CreateOptionsButton({
	Name = "Auto Collect",
	Function = function(v)
		S.AutoCollect = v
		if v then task.spawn(autoCollectLoop) end
	end,
})
World.CreateButton({ Name = "Collect Coins Now", Function = function()
	for _, coin in ipairs(coins()) do
		local _, root = getChar()
		if root then root.CFrame = coin.CFrame end
		task.wait(0.05)
	end
end })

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
	if UI.NotifGui then UI.NotifGui:Destroy() end
	UI.MainGui:Destroy()
	ESPFolder:Destroy()
	getgenv().MM2SentinelLoaded = nil
	getgenv().MM2Sentinel = nil
	getgenv().MM2SentinelUI = nil
end

getgenv().MM2Sentinel = { Unload = unloadAll }

---------------------------------------------------------------------
-- SETTINGS UI
---------------------------------------------------------------------
Settings.CreateColorSlider("Accent", function(color) end)
Settings.CreateDropdown({
	Name = "UI Keybind",
	Options = { "RightControl", "LeftControl", "RightShift", "LeftShift", "Insert", "Home", "Delete", "P", "K", "J", "F2" },
	Default = "RightControl",
	Function = function(v)
		UI.SetGuiKey(Enum.KeyCode[v] or Enum.KeyCode.RightControl)
		notify("Settings", "Menu key: " .. UI.KeyLabel())
	end,
})
Settings.CreateButton({ Name = "Hide UI", Function = function() UI.SetGuiVisible(false) end })
Settings.CreateToggle({ Name = "Notifications", Default = true, Function = function(v) UI.Notifications = v end })
Settings.CreateToggle({ Name = "Toggle Notifications", Default = true, Function = function(v) UI.ToggleNotifications = v end })
Settings.CreateToggle({ Name = "Tooltips", Default = true, Function = function(v) UI.Tooltips = v end })
Settings.CreateButton({ Name = "Save Config", Function = function()
	if makefolder and not isfolder("MM2Sentinel") then pcall(makefolder, "MM2Sentinel") end
	UI.SaveSettings()
	notify("Config", "Saved")
end })
Settings.CreateButton({ Name = "Load Config", Function = function()
	UI.LoadSettings()
	notify("Config", "Loaded")
end })
Settings.CreateButton({ Name = "Reset Character State", Function = function()
	S.Noclip = false
	stopFly()
	restoreCharacter()
	if S.Invisible then disableInvis() end
	applySpeed()
	notify("State", "Character reset")
end })
Settings.CreateButton({ Name = "Unload", Function = unloadAll })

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

getgenv().MM2SentinelLoaded = true
notify("MM2 Sentinel", "Loaded. " .. UI.KeyLabel() .. " toggles the menu.")
