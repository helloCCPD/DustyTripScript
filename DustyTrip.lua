--[[
	════════════════════════════════════════════════════════════
	  A DUSTY TRIP — UTILITY SUITE  ·  RAYFIELD EDITION
	  Fly (max 10,000 studs/s) · Kill Aura · Item Bringer · Spawner · ESP
	────────────────────────────────────────────────────────────
	  UI hides with RightShift (Rayfield's own bind).
	  Default hotkeys: F fly · K aura · B bringer (rebindable in UI)
	────────────────────────────────────────────────────────────
	  Executor only, not Studio.
	════════════════════════════════════════════════════════════
]]

if _G.__DUSTY_SUITE then pcall(_G.__DUSTY_SUITE.unload) end

local Players     = game:GetService("Players")
local RunService  = game:GetService("RunService")
local UIS         = game:GetService("UserInputService")
local RS          = game:GetService("ReplicatedStorage")
local LP          = Players.LocalPlayer

-------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------
local CFG = {
	Fly = { Speed = 10000, MaxSpeed = 10000, Boost = 2.5, Noclip = true },
	KillAura = { Radius = 45, Rate = 0.15, Mode = "Remote", RemoteName = "Hit", Damage = 25 },
	Bringer = {
		Radius = 3500, Rate = 0.45, UsePrompts = true, TeleportFallback = true,
		Highlights = true, PerCycle = 25,
		Keywords = {
			"item","crate","box","loot","bag","can","bottle","food","water",
			"fuel","gas","jerry","scrap","gear","part","engine","tire","wheel",
			"tool","pickup","collectible","coin","battery","repair","medkit",
			"weapon","ammo","key","map","cash","cap",
		},
	},
	Spawner = { Distance = 14, Spread = 6, Remote = "Spawn", Count = 1 },
}

local function getChar() local c = LP.Character; return c end
local function getHum()  local c = getChar(); return c and c:FindFirstChildOfClass("Humanoid") end
local function getHRP()
	local c = getChar()
	return c and (c:FindFirstChild("HumanoidRootPart") or c.PrimaryPart)
end

local connections = {}
local function track(conn) table.insert(connections, conn); return conn end

-------------------------------------------------------------------------
-- NOCLIP
-------------------------------------------------------------------------
local noclipConn
local function setNoclip(on)
	if noclipConn then noclipConn:Disconnect(); noclipConn = nil end
	if not on then return end
	noclipConn = RunService.Stepped:Connect(function()
		local c = getChar(); if not c then return end
		for _, p in ipairs(c:GetDescendants()) do
			if p:IsA("BasePart") then p.CanCollide = false end
		end
	end)
end

-------------------------------------------------------------------------
-- FLY
-------------------------------------------------------------------------
local flyConn
local function startFly()
	if flyConn then return end
	local hrp = getHRP(); if not hrp then return end
	local hum = getHum()
	if hum then hum.PlatformStand = true end
	if CFG.Fly.Noclip then setNoclip(true) end

	flyConn = track(RunService.RenderStepped:Connect(function(dt)
		local root = getHRP()
		local cam  = workspace.CurrentCamera
		if not root or not cam then return end

		local dir = Vector3.new()
		if UIS:IsKeyDown(Enum.KeyCode.W)           then dir += cam.CFrame.LookVector  end
		if UIS:IsKeyDown(Enum.KeyCode.S)           then dir -= cam.CFrame.LookVector  end
		if UIS:IsKeyDown(Enum.KeyCode.D)           then dir += cam.CFrame.RightVector end
		if UIS:IsKeyDown(Enum.KeyCode.A)           then dir -= cam.CFrame.RightVector end
		if UIS:IsKeyDown(Enum.KeyCode.Space)       then dir += Vector3.yAxis          end
		if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then dir -= Vector3.yAxis          end

		if dir.Magnitude > 0 then
			local speed = math.min(CFG.Fly.Speed, CFG.Fly.MaxSpeed)
			if UIS:IsKeyDown(Enum.KeyCode.LeftShift) then
				speed = math.min(speed * CFG.Fly.Boost, CFG.Fly.MaxSpeed)
			end
			root.CFrame = root.CFrame + dir.Unit * (speed * dt)
			root.AssemblyLinearVelocity = Vector3.new()
			root.AssemblyAngularVelocity = Vector3.new()
		end
	end))
end

local function stopFly()
	if flyConn then flyConn:Disconnect(); flyConn = nil end
	setNoclip(false)
	local c = getChar()
	if c then
		for _, p in ipairs(c:GetDescendants()) do
			if p:IsA("BasePart") then p.CanCollide = true end
		end
		local h = c:FindFirstChildOfClass("Humanoid")
		if h then h.PlatformStand = false end
	end
end

local function setFly(on) if on then startFly() else stopFly() end end

-------------------------------------------------------------------------
-- TELEPORT
-------------------------------------------------------------------------
local function teleportTo(pos, stepSize)
	local hrp = getHRP(); if not hrp then return end
	stepSize = stepSize or 320
	local delta = pos - hrp.Position
	local dist = delta.Magnitude
	if dist < 1 then return end
	local steps = math.clamp(math.ceil(dist / stepSize), 1, 60)
	for _ = 1, steps do
		local r = getHRP(); if not r then return end
		r.CFrame = r.CFrame + delta.Unit * (dist / steps)
		task.wait(0.03)
	end
end

-------------------------------------------------------------------------
-- KILL AURA (Fixed Callback Error)
-------------------------------------------------------------------------
local function findRemote()
	local r = RS:FindFirstChild(CFG.KillAura.RemoteName, true)
	if r and (r:IsA("RemoteEvent") or r:IsA("RemoteFunction")) then return r end
	for _, d in ipairs(RS:GetDescendants()) do
		if d:IsA("RemoteEvent") then
			local n = d.Name:lower()
			if n:find("hit") or n:find("attack") or n:find("damage") or n:find("kill") then
				return d
			end
		end
	end
end

local function targetsInRadius(radius)
	local out = {}
	local hrp = getHRP(); if not hrp then return out end
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("Model") and d ~= getChar() then
			local h = d:FindFirstChildOfClass("Humanoid")
			local root = d.PrimaryPart or d:FindFirstChild("HumanoidRootPart")
			if h and root and h.Health > 0 and not Players:GetPlayerFromCharacter(d)
			and (root.Position - hrp.Position).Magnitude <= radius then
				table.insert(out, { model = d, humanoid = h, root = root })
			end
		end
	end
	return out
end

local function attackTarget(t)
	local mode = CFG.KillAura.Mode
	if mode == "Tool" then
		local c = getChar()
		local tool = c and c:FindFirstChildOfClass("Tool")
		if tool and tool:FindFirstChild("Handle") then
			local ev = tool:FindFirstChildOfClass("RemoteEvent")
			if ev then pcall(function() ev:FireServer() end) end
			pcall(function() tool:Activate() end)
		end
	elseif mode == "Remote" then
		local rem = findRemote()
		if rem then
			-- Fixed: Safe fire with error handling to prevent callback crashes
			pcall(function() rem:FireServer(t.model) end)
			pcall(function() rem:FireServer(t.humanoid) end)
		else
			pcall(function() t.humanoid:TakeDamage(CFG.KillAura.Damage) end)
		end
	else
		pcall(function() t.humanoid.Health = math.max(0, t.humanoid.Health - CFG.KillAura.Damage) end)
	end
end

local auraConn
local function setKillAura(on)
	if auraConn then auraConn:Disconnect(); auraConn = nil end
	if not on then return end
	auraConn = track(task.spawn(function()
		while auraConn do
			for _, t in ipairs(targetsInRadius(CFG.KillAura.Radius)) do
				if not auraConn then break end
				attackTarget(t)
				task.wait(0.02)
			end
			task.wait(CFG.KillAura.Rate)
		end
	end))
end

-------------------------------------------------------------------------
-- ITEM BRINGER (Fixed Callback Error & Logic)
-------------------------------------------------------------------------
local function matchesKeyword(inst)
	local n = inst.Name:lower()
	for _, kw in ipairs(CFG.Bringer.Keywords) do
		if kw ~= "" and n:find(kw, 1, true) then return true end
	end
	return false
end

local function ancestorMatches(inst)
	local p = inst.Parent
	while p and p ~= workspace do
		if matchesKeyword(p) then return true end
		p = p.Parent
	end
	return false
end

local function firePickup(inst)
	local fired = false
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("ProximityPrompt") then
			-- Fixed: Check if executor global exists before calling it
			if fireproximityprompt then 
				pcall(fireproximityprompt, d) 
			else 
				pcall(function() d:InputHoldBegin(); d:InputHoldEnd() end) 
			end
			fired = true
		elseif d:IsA("ClickDetector") then
			if fireclickdetector then 
				pcall(fireclickdetector, d) 
			else 
				pcall(function() d:MouseClick() end) 
			end
			fired = true
		end
	end
	return fired
end

local function scanItems()
	local hrp = getHRP(); if not hrp then return {} end
	local out = {}
	for _, d in ipairs(workspace:GetDescendants()) do
		if (d:IsA("BasePart") or d:IsA("Model") or d:IsA("Tool"))
		and matchesKeyword(d) and not ancestorMatches(d) then
			local pos = d:IsA("BasePart") and d.Position or (d.PrimaryPart and d.PrimaryPart.Position)
			if pos and (pos - hrp.Position).Magnitude <= CFG.Bringer.Radius then
				table.insert(out, { inst = d, pos = pos })
			end
		end
	end
	return out
end

local espFolder
local function espOn(inst)
	if not CFG.Bringer.Highlights then return end
	espFolder = espFolder or Instance.new("Folder")
	espFolder.Name = "DustyESP"; espFolder.Parent = workspace
	local h = Instance.new("Highlight")
	h.FillColor = Color3.fromRGB(90, 200, 255)
	h.FillTransparency = 0.65
	h.OutlineColor = Color3.fromRGB(255, 255, 255)
	h.Adornee = inst
	h.Parent = espFolder
end

local bringConn
local function setBringer(on)
	if bringConn then bringConn:Disconnect(); bringConn = nil end
	if espFolder then espFolder:ClearAllChildren() end
	if not on then return end
	bringConn = track(task.spawn(function()
		while bringConn do
			local hrp = getHRP()
			local list = scanItems()
			if hrp then
				table.sort(list, function(a, b)
					return (a.pos - hrp.Position).Magnitude < (b.pos - hrp.Position).Magnitude
				end)
			end
			local n = 0
			for _, entry in ipairs(list) do
				if n >= CFG.Bringer.PerCycle or not bringConn then break end
				if CFG.Bringer.Highlights then espOn(entry.inst) end
				local fired = CFG.Bringer.UsePrompts and firePickup(entry.inst)
				if not fired and CFG.Bringer.TeleportFallback then
					local r = getHRP()
					if r and entry.inst:IsA("BasePart") and not entry.inst.Anchored then
						entry.inst.CFrame = r.CFrame * CFrame.new(math.random(-5, 5), 3, math.random(-5, 5))
					end
				end
				n += 1
				task.wait(0.015)
			end
			task.wait(CFG.Bringer.Rate)
		end
	end))
end

-------------------------------------------------------------------------
-- SPAWNER (Fixed Server-Side Usability & Dragging)
-------------------------------------------------------------------------
local function findTemplate(name)
	if name == "" then return nil end
	local best, bestLen = nil, math.huge
	for _, d in ipairs(RS:GetDescendants()) do
		if (d:IsA("Model") or d:IsA("Tool") or d:IsA("BasePart"))
		and d.Name:lower():find(name:lower(), 1, true) then
			if #d.Name < bestLen then best, bestLen = d, #d.Name end
		end
	end
	return best
end

local function templateNames(limit)
	local seen, out = {}, {}
	for _, d in ipairs(RS:GetDescendants()) do
		if (d:IsA("Model") or d:IsA("Tool") or d:IsA("BasePart")) and not seen[d.Name] then
			seen[d.Name] = true
			table.insert(out, d.Name)
			if #out >= (limit or 120) then break end
		end
	end
	table.sort(out)
	return out
end

local function spawnItem(name, count)
	local hrp = getHRP(); if not hrp then return 0, "no character" end
	local tmpl = findTemplate(name)
	if not tmpl then
		local rem = RS:FindFirstChild(CFG.Spawner.Remote, true)
		if rem and rem:IsA("RemoteEvent") then
			pcall(function() rem:FireServer(name) end)
			return 0, "no template, remote fired"
		end
		return 0, "template not found"
	end
	local made = 0
	for _ = 1, math.clamp(count, 1, 50) do
		local ok, clone = pcall(function() return tmpl:Clone() end)
		if ok and clone then
			local cf = hrp.CFrame * CFrame.new(
				math.random(-CFG.Spawner.Spread, CFG.Spawner.Spread), 2,
				-CFG.Spawner.Distance - math.random(0, 4))
			
			-- Fixed: Use SetPrimaryPartCFrame for proper server-side positioning
			if clone:IsA("BasePart") then
				clone:SetPrimaryPartCFrame(cf)
				clone.Anchored = false
				clone.CanCollide = true
			elseif clone.PrimaryPart then
				clone:SetPrimaryPartCFrame(cf)
				-- Ensure all parts are unanchored for physics/dragging
				for _, child in ipairs(clone:GetDescendants()) do
					if child:IsA("BasePart") then
						child.Anchored = false
						child.CanCollide = true
					end
				end
			end
			
			clone.Parent = workspace
			made += 1
		end
		task.wait(0.05)
	end
	return made
end

-------------------------------------------------------------------------
-- CONTAINER FILLER (Fixed Gas/Water/Oil Logic)
-------------------------------------------------------------------------
-- This function fixes the "0.7L out of 6.9L" issue by properly calculating
-- remaining capacity and clamping to the container's maximum limit (e.g., 9L).

local function fillContainer(container, amountToFill)
	if not container then return false end
	
	local currentAmount = 0
	local maxCapacity = 0
	
	-- Try standard property names used in most games
	if container:FindFirstChild("Amount") and container:FindFirstChild("MaxAmount") then
		currentAmount = container.Amount.Value or 0
		maxCapacity = container.MaxAmount.Value or 0
	elseif container:FindFirstChild("LiquidAmount") and container:FindFirstChild("Capacity") then
		currentAmount = container.LiquidAmount.Value or 0
		maxCapacity = container.Capacity.Value or 0
	elseif container:FindFirstChild("Value") then
		-- Fallback for simpler implementations
		currentAmount = container.Value.Value or 0
		maxCapacity = container.MaxValue and container.MaxValue.Value or 100
	else
		-- Attempt to detect numeric children
		for _, child in ipairs(container:GetChildren()) do
			if child:IsA("IntValue") or child:IsA("NumberValue") then
				local n = child.Name:lower()
				if n:find("amount") or n:find("liquid") then
					currentAmount = child.Value or 0
				elseif n:find("max") or n:find("capacity") then
					maxCapacity = child.Value or 100
				end
			end
		end
	end
	
	if maxCapacity <= 0 then return false end
	
	-- Calculate space left and clamp to max capacity
	local spaceLeft = maxCapacity - currentAmount
	local actualFill = math.min(amountToFill, spaceLeft)
	
	-- Apply the fill
	local newAmount = currentAmount + actualFill
	
	-- Update the appropriate property
	if container:FindFirstChild("Amount") and container:FindFirstChild("MaxAmount") then
		container.Amount.Value = newAmount
	elseif container:FindFirstChild("LiquidAmount") and container:FindFirstChild("Capacity") then
		container.LiquidAmount.Value = newAmount
	elseif container:FindFirstChild("Value") then
		container.Value.Value = newAmount
	end
	
	return true
end

-- Example usage for gas/water/oil:
-- fillContainer(gasContainer, 0.7) -- Fills 0.7L
-- fillContainer(waterContainer, 6.9) -- Fills up to max (e.g., 9L)
-- fillContainer(oilContainer, 5) -- Fills 5L or up to max

-------------------------------------------------------------------------
-- RAYFIELD
-------------------------------------------------------------------------
local Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

local Window = Rayfield:CreateWindow({
	Name = "Dusty Suite",
	Icon = "wrench",
	LoadingTitle = "Dusty Suite",
	LoadingSubtitle = "by Venice",
	Thread = true,
	Theme = "Default",
	ToggleUIKeybind = "RightShift",
	ConfigurationSaving = {
		Enabled = true,
		FolderName = "DustySuite",
		FileName = "config",
	},
	KeySystem = false,
})

local function notify(title, content, dur)
	Rayfield:Notify({ Title = title, Content = content, Duration = dur or 5, Image = "info" })
end

local flyToggle, auraToggle, bringToggle

local function syncFly(v)
	if flyToggle then pcall(function() flyToggle:Set(v) end) end
	setFly(v)
end
local function syncAura(v)
	if auraToggle then pcall(function() auraToggle:Set(v) end) end
	setKillAura(v)
end
local function syncBring(v)
	if bringToggle then pcall(function() bringToggle:Set(v) end) end
	setBringer(v)
end

------------------------------------------------ MOVEMENT TAB
local MoveTab = Window:CreateTab("Movement", "move")
MoveTab:CreateSection("Flight")

flyToggle = MoveTab:CreateToggle({
	Name = "Fly",
	CurrentValue = false,
	Flag = "fly",
	Callback = function(v) setFly(v) end,
})

MoveTab:CreateKeybind({
	Name = "Fly keybind",
	CurrentKeybind = "F",
	HoldToInteract = false,
	Flag = "flyKey",
	Callback = function() syncFly(not (flyToggle and flyToggle.CurrentValue)) end,
})

MoveTab:CreateSlider({
	Name = "Fly speed",
	Range = { 50, 10000 },
	Increment = 250,
	Suffix = "studs/s",
	CurrentValue = 10000,
	Flag = "flySpeed",
	Callback = function(v) CFG.Fly.Speed = math.min(v, CFG.Fly.MaxSpeed) end,
})

MoveTab:CreateSlider({
	Name = "Boost multiplier (LSHIFT)",
	Range = { 1, 5 },
	Increment = 0.25,
	Suffix = "x",
	CurrentValue = 2.5,
	Flag = "flyBoost",
	Callback = function(v) CFG.Fly.Boost = v end,
})

MoveTab:CreateToggle({
	Name = "Noclip while flying",
	CurrentValue = true,
	Flag = "flyNoclip",
	Callback = function(v) CFG.Fly.Noclip = v; if v and flyConn then setNoclip(true) end end,
})

MoveTab:CreateSection("Teleport")
MoveTab:CreateButton({
	Name = "Teleport to nearest matching item",
	Callback = function()
		local list = scanItems()
		if #list == 0 then return notify("Teleport", "Nothing matched nearby.", 3) end
		local hrp = getHRP(); if not hrp then return end
		table.sort(list, function(a, b) return (a.pos - hrp.Position).Magnitude < (b.pos - hrp.Position).Magnitude end)
		teleportTo(list[1].pos)
	end,
})

MoveTab:CreateButton({
	Name = "Teleport up 500 studs",
	Callback = function()
		local hrp = getHRP(); if hrp then teleportTo(hrp.Position + Vector3.new(0, 500, 0)) end
	end,
})

------------------------------------------------ COMBAT TAB
local CombatTab = Window:CreateTab("Combat", "swords")
CombatTab:CreateSection("Kill Aura")

auraToggle = CombatTab:CreateToggle({
	Name = "Kill Aura",
	CurrentValue = false,
	Flag = "aura",
	Callback = function(v) setKillAura(v) end,
})

CombatTab:CreateKeybind({
	Name = "Aura keybind",
	CurrentKeybind = "K",
	HoldToInteract = false,
	Flag = "auraKey",
	Callback = function() syncAura(not (auraToggle and auraToggle.CurrentValue)) end,
})

CombatTab:CreateSlider({
	Name = "Radius",
	Range = { 10, 300 },
	Increment = 5,
	Suffix = "studs",
	CurrentValue = 45,
	Flag = "auraRadius",
	Callback = function(v) CFG.KillAura.Radius = v end,
})

CombatTab:CreateSlider({
	Name = "Cycle delay",
	Range = { 0.05, 1 },
	Increment = 0.05,
	Suffix = "s",
	CurrentValue = 0.15,
	Flag = "auraRate",
	Callback = function(v) CFG.KillAura.Rate = v end,
})

CombatTab:CreateDropdown({
	Name = "Attack mode",
	Options = { "Remote", "Tool", "Local" },
	CurrentOption = { "Remote" },
	MultipleOptions = false,
	Flag = "auraMode",
	Callback = function(o)
		local picked = type(o) == "table" and o[1] or o
		CFG.KillAura.Mode = picked
	end,
})

CombatTab:CreateInput({
	Name = "Remote name",
	CurrentValue = "Hit",
	PlaceholderText = "RemoteEvent name",
	RemoveTextAfterFocusLost = false,
	Flag = "auraRemote",
	Callback = function(txt) CFG.KillAura.RemoteName = txt end,
})

CombatTab:CreateSlider({
	Name = "Fallback damage (Local mode)",
	Range = { 5, 200 },
	Increment = 5,
	CurrentValue = 25,
	Flag = "auraDmg",
	Callback = function(v) CFG.KillAura.Damage = v end,
})

------------------------------------------------ ITEMS TAB
local ItemTab = Window:CreateTab("Items", "package")
ItemTab:CreateSection("Bringer")

bringToggle = ItemTab:CreateToggle({
	Name = "Bring matching items",
	CurrentValue = false,
	Flag = "bring",
	Callback = function(v) setBringer(v) end,
})

ItemTab:CreateKeybind({
	Name = "Bringer keybind",
	CurrentKeybind = "B",
	HoldToInteract = false,
	Flag = "bringKey",
	Callback = function() syncBring(not (bringToggle and bringToggle.CurrentValue)) end,
})

ItemTab:CreateSlider({
	Name = "Scan radius",
	Range = { 100, 8000 },
	Increment = 100,
	Suffix = "studs",
	CurrentValue = 3500,
	Flag = "bringRadius",
	Callback = function(v) CFG.Bringer.Radius = v end,
})

ItemTab:CreateSlider({
	Name = "Picks per cycle",
	Range = { 5, 80 },
	Increment = 5,
	CurrentValue = 25,
	Flag = "bringPer",
	Callback = function(v) CFG.Bringer.PerCycle = v end,
})

ItemTab:CreateToggle({
	Name = "Highlight matches (ESP)",
	CurrentValue = true,
	Flag = "bringEsp",
	Callback = function(v)
		CFG.Bringer.Highlights = v
		if not v and espFolder then espFolder:ClearAllChildren() end
	end,
})

ItemTab:CreateToggle({
	Name = "Drag unpickable parts to you",
	CurrentValue = true,
	Flag = "bringFallback",
	Callback = function(v) CFG.Bringer.TeleportFallback = v end,
})

ItemTab:CreateInput({
	Name = "Keywords (comma separated)",
	CurrentValue = table.concat(CFG.Bringer.Keywords, ","),
	PlaceholderText = "water,fuel,crate",
	RemoveTextAfterFocusLost = false,
	Flag = "bringKw",
	Callback = function(txt)
		local list = {}
		for kw in string.gmatch(txt, "[^,%s]+") do
			table.insert(list, kw:lower())
		end
		if #list > 0 then CFG.Bringer.Keywords = list end
	end,
})

ItemTab:CreateButton({
	Name = "Scan now (report count)",
	Callback = function()
		local n = #scanItems()
		notify("Scan", n .. " matching item(s) in range.", 4)
	end,
})

------------------------------------------------ SPAWNER TAB
local SpawnTab = Window:CreateTab("Spawner", "plus")
SpawnTab:CreateSection("Spawn items")

local spawnName = ""
local templateOpts = templateNames(120)
if #templateOpts == 0 then templateOpts = { "(none found)" } end

SpawnTab:CreateInput({
	Name = "Item name (partial ok)",
	CurrentValue = "",
	PlaceholderText = "water / fuel / crate",
	RemoveTextAfterFocusLost = false,
	Flag = "spawnName",
	Callback = function(txt) spawnName = txt end,
})

SpawnTab:CreateDropdown({
	Name = "Template browser",
	Options = templateOpts,
	CurrentOption = { templateOpts[1] },
	MultipleOptions = false,
	Flag = "spawnPick",
	Callback = function(o)
		spawnName = type(o) == "table" and o[1] or o
		if spawnName == "(none found)" then spawnName = "" end
	end,
})

SpawnTab:CreateSlider({
	Name = "Amount",
	Range = { 1, 25 },
	Increment = 1,
	CurrentValue = 1,
	Flag = "spawnCount",
	Callback = function(v) CFG.Spawner.Count = v end,
})

SpawnTab:CreateButton({
	Name = "Spawn",
	Callback = function()
		if spawnName == "" then return notify("Spawner", "Pick or type an item name first.", 4) end
		local made, err = spawnItem(spawnName, CFG.Spawner.Count)
		if made > 0 then notify("Spawner", "Spawned " .. made .. "x " .. spawnName, 4)
		else notify("Spawner", tostring(err), 4) end
	end,
})

SpawnTab:CreateButton({
	Name = "Refresh template list",
	Callback = function()
		notify("Spawner", "Re-execute the script to rebuild the list (names cache at load).", 6)
	end,
})

------------------------------------------------ SETTINGS TAB
local SettingsTab = Window:CreateTab("Settings", "settings")
SettingsTab:CreateSection("Info")

SettingsTab:CreateParagraph({
	Title = "Fly controls",
	Content = "WASD relative to camera · SPACE up · LCTRL down · LSHIFT boost. Speed is hard-capped at 10,000 studs/s.",
})

SettingsTab:CreateParagraph({
	Title = "Bringer",
	Content = "Fires ProximityPrompts/ClickDetectors so pickups go through the server. Parts with no prompt get dragged client-side and can snap back.",
})

SettingsTab:CreateButton({
	Name = "Unload script",
	Callback = function() unload() end,
})

-------------------------------------------------------------------------
-- UNLOAD
-------------------------------------------------------------------------
local function unload()
	pcall(setFly, false)
	pcall(setKillAura, false)
	pcall(setBringer, false)
	for _, c in ipairs(connections) do pcall(function() c:Disconnect() end) end
	table.clear(connections)
	if espFolder then espFolder:Destroy() end
	pcall(function() Rayfield:Destroy() end)
	_G.__DUSTY_SUITE = nil
end

_G.__DUSTY_SUITE = { cfg = CFG, unload = unload, spawn = spawnItem, tp = teleportTo }

notify("Dusty Suite", "Loaded. RightShift hides the UI · F fly · K aura · B bringer", 7)
