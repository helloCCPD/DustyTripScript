--[[
	════════════════════════════════════════════════════════════
	  A DUSTY TRIP — UTILITY SUITE · RAYFIELD EDITION (v6)
	  Fly · Kill Aura · Item Bringer · Spawner · ESP · Console
	────────────────────────────────────────────────────────────
	  NEW IN v6
	  · Aura fires the damage remote with no gun equipped.
	  · Interface shadow repair: missing Main.Shadow / template
	    Shadow nodes are injected before CreateWindow, fixing
	    "Shadow is not a valid member of Frame 'Main'".
	════════════════════════════════════════════════════════════
]]

if _G.__DUSTY_SUITE then pcall(_G.__DUSTY_SUITE.unload) end

local Players    = game:GetService("Players")
local RunService = game:GetService("RunService")
local UIS        = game:GetService("UserInputService")
local RS         = game:GetService("ReplicatedStorage")
local LP         = Players.LocalPlayer
local ScriptContext = game:GetService("ScriptContext")
local LogService    = game:GetService("LogService")

-------------------------------------------------------------------------
-- CONFIG
-------------------------------------------------------------------------
local CFG = {
	Fly = { Speed = 10000, MaxSpeed = 10000, Boost = 2.5, Noclip = true },
	KillAura = {
		Radius = 45, Rate = 0.15, Mode = "Remote", RemoteName = "Hit", Damage = 25,
		IgnoreRadius = false, SkipPlayers = true, UseEquippedGun = true,
	},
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
	Spawner = {
		Distance = 14, Spread = 6, Count = 1,
		ServerSpawn = true, AnchorClones = true,
		FillToMax = true, FillLiters = 0, RemoteName = "",
	},
	Log = { Max = 200, CaptureScript = true, CaptureOutput = false },
}

local FILL_CAP = { gas = 9, gasoline = 9, fuel = 9, petrol = 9 }

local function getChar() return LP.Character end
local function getHum()
	local c = getChar()
	return c and c:FindFirstChildOfClass("Humanoid")
end
local function getHRP()
	local c = getChar()
	return c and (c:FindFirstChild("HumanoidRootPart") or c.PrimaryPart)
end

local connections = {}
local function track(conn) table.insert(connections, conn); return conn end

-------------------------------------------------------------------------
-- LOG CORE (buffer only — the UI is wired up further down)
-------------------------------------------------------------------------
local LOG = {
	lines = {}, errCount = 0, warnCount = 0,
	captureScript = CFG.Log.CaptureScript,
	captureOutput = CFG.Log.CaptureOutput,
	ignoreNoise = true,
}
local logHooks = {}

-- Known-benign chatter that would otherwise bury real errors.
local LOG_IGNORE = {
	"Unable to find '.-' in the save file",
	"Rayfield | ",
	"Lucide Icons: Failed to find icon",
}

local lastErr, lastErrAt = nil, 0

local function log(level, msg)
	local ok = pcall(function()
		level = tostring(level or "INFO")
		msg = tostring(msg)

		if LOG.ignoreNoise then
			for _, pat in ipairs(LOG_IGNORE) do
				if msg:find(pat) then return end
			end
		end

		-- the same error arrives twice: once raw, once with a traceback
		local now = os.clock()
		if level == "ERR" and msg == lastErr and (now - lastErrAt) < 1 then
			lastErrAt = now
			return
		end
		if level == "ERR" then lastErr, lastErrAt = msg, now end

		local stamp = os.date("%H:%M:%S")
		table.insert(LOG.lines, string.format("[%s] %-4s %s", stamp, level, msg))
		while #LOG.lines > CFG.Log.Max do table.remove(LOG.lines, 1) end
		if level == "ERR" then LOG.errCount += 1
		elseif level == "WARN" then LOG.warnCount += 1 end
		for _, cb in ipairs(logHooks) do pcall(cb) end
	end)
	return ok
end

-- works for RemoteEvent and RemoteFunction without leaking varargs
local function callRemote(rem, ...)
	local args = table.pack(...)
	local n = args.n
	if rem:IsA("RemoteFunction") then
		return (pcall(function()
			return rem:InvokeServer(table.unpack(args, 1, n))
		end))
	end
	return (pcall(function()
		rem:FireServer(table.unpack(args, 1, n))
	end))
end

local function shortTrace()
	local ok, t = pcall(function() return debug.traceback("", 2) end)
	if not ok or not t then return "" end
	local out = {}
	for line in t:gmatch("[^\n]+") do
		if not line:find("shortTrace", 1, true) then
			table.insert(out, (line:gsub("^%s+", "")))
		end
		if #out >= 3 then break end
	end
	return table.concat(out, " | ")
end

local function safe(label, fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		log("ERR", label .. " -> " .. tostring(err))
		local t = shortTrace()
		if t ~= "" then log("TRACE", t) end
	end
	return ok, err
end

track(ScriptContext.Error:Connect(function(message, _stack, scriptInst)
	if not LOG.captureScript then return end
	local src = "client"
	if scriptInst then
		pcall(function() src = scriptInst:GetFullName() end)
	end
	log("ERR", src .. ": " .. tostring(message))
end))

track(LogService.MessageOut:Connect(function(message, mtype)
	local text = tostring(message)
	if mtype == Enum.MessageType.MessageError then
		local last = LOG.lines[#LOG.lines]
		if last and last:find(text, 1, true) then return end
		log("ERR", text)
	elseif mtype == Enum.MessageType.MessageWarning then
		log("WARN", text)
	elseif LOG.captureOutput then
		log("INFO", text)
	end
end))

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

local function setFly(on)
	if on then startFly() else stopFly() end
end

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
-- KILL AURA
-------------------------------------------------------------------------
-- The game's real damage path: Network.GunFramework_RequestDamage(gun, target)
local Network = RS:FindFirstChild("Network")
local DamageRemote
if Network then
	local ok, r = pcall(function() return Network:WaitForChild("GunFramework_RequestDamage", 10) end)
	DamageRemote = ok and r or nil
end
if DamageRemote then
	log("INFO", "damage remote: " .. DamageRemote:GetFullName())
else
	log("WARN", "Network.GunFramework_RequestDamage not found — aura will fall back")
end

local function getGun()
	if CFG.KillAura.UseEquippedGun then
		local c = getChar()
		if c then
			for _, d in ipairs(c:GetChildren()) do
				if d:IsA("Tool") then return d end
			end
		end
	end
	local w = workspace:FindFirstChild("Pistol")
	if w then return w end
	local c = getChar()
	if c then
		for _, d in ipairs(c:GetChildren()) do
			if d:IsA("Tool") then return d end
		end
	end
	return nil
end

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
	local me = getChar()
	local limit = CFG.KillAura.IgnoreRadius and math.huge or radius
	for _, d in ipairs(workspace:GetDescendants()) do
		if d:IsA("Model") and d ~= me then
			local h = d:FindFirstChildOfClass("Humanoid")
			local root = d.PrimaryPart or d:FindFirstChild("HumanoidRootPart")
			local isPlayer = Players:GetPlayerFromCharacter(d) ~= nil
			if h and root and h.Health > 0
			and (not isPlayer or not CFG.KillAura.SkipPlayers)
			and (root.Position - hrp.Position).Magnitude <= limit then
				table.insert(out, { model = d, humanoid = h, root = root })
			end
		end
	end
	return out
end

local warnedNoGun = false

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
		local gun = getGun()
		if DamageRemote then
			if gun then
				if callRemote(DamageRemote, gun, t.model) then return end
			else
				if not warnedNoGun then
					warnedNoGun = true
					log("WARN", "aura: no gun equipped, firing the damage remote without one")
				end
				if callRemote(DamageRemote, t.model) then return end
			end
		end
		local rem = findRemote()
		if rem and callRemote(rem, t.model) then return end
		pcall(function() t.humanoid:TakeDamage(CFG.KillAura.Damage) end)
	else
		pcall(function() t.humanoid.Health = math.max(0, t.humanoid.Health - CFG.KillAura.Damage) end)
	end
end

local auraRunning = false
local function setKillAura(on)
	if on == auraRunning then return end
	auraRunning = on
	if not on then return end
	warnedNoGun = false
	track(task.spawn(function()
		while auraRunning do
			safe("aura cycle", function()
				for _, t in ipairs(targetsInRadius(CFG.KillAura.Radius)) do
					if not auraRunning then break end
					attackTarget(t)
					task.wait(0.02)
				end
			end)
			task.wait(CFG.KillAura.Rate)
		end
	end))
end

-------------------------------------------------------------------------
-- ITEM BRINGER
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
				pcall(function() d.MouseClick() end)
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
	if not espFolder then
		espFolder = Instance.new("Folder")
		espFolder.Name = "DustyESP"
		espFolder.Parent = workspace
	end
	local h = Instance.new("Highlight")
	h.FillColor = Color3.fromRGB(90, 200, 255)
	h.FillTransparency = 0.65
	h.OutlineColor = Color3.fromRGB(255, 255, 255)
	h.Adornee = inst
	h.Parent = espFolder
end

local bringRunning = false
local function setBringer(on)
	if on == bringRunning then return end
	bringRunning = on
	if espFolder then espFolder:ClearAllChildren() end
	if not on then return end
	track(task.spawn(function()
		while bringRunning do
			safe("bringer cycle", function()
				local hrp = getHRP()
				local list = scanItems()
				if hrp then
					table.sort(list, function(a, b)
						return (a.pos - hrp.Position).Magnitude < (b.pos - hrp.Position).Magnitude
					end)
				end
				local n = 0
				for _, entry in ipairs(list) do
					if n >= CFG.Bringer.PerCycle or not bringRunning then break end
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
			end)
			task.wait(CFG.Bringer.Rate)
		end
	end))
end

-------------------------------------------------------------------------
-- CONTAINER SLOTS (amount / capacity discovery)
-------------------------------------------------------------------------
local AMT_HINT = {
	"amount","current","fuel","gas","water","oil","diesel","liquid",
	"liter","litre","quantity","qty","fill","content","stored","charge",
}
local MAX_HINT = { "max","capacity","cap","limit","full" }

local function collectSlots(root)
	local amtSlots, maxSlots = {}, {}

	local function consider(name, get, set)
		local n = name:lower()
		local isMax = false
		for _, h in ipairs(MAX_HINT) do
			if n:find(h, 1, true) then isMax = true; break end
		end
		local isAmt = false
		for _, h in ipairs(AMT_HINT) do
			if n:find(h, 1, true) then isAmt = true; break end
		end
		if isMax then
			local base = n:gsub("max", ""):gsub("capacity", ""):gsub("cap", ""):gsub("limit", ""):gsub("full", "")
			table.insert(maxSlots, { base = base, get = get, set = set })
		elseif isAmt then
			table.insert(amtSlots, { base = n, get = get, set = set })
		end
	end

	local nodes = { root }
	for _, d in ipairs(root:GetDescendants()) do table.insert(nodes, d) end

	for _, node in ipairs(nodes) do
		local okA, attrs = pcall(function() return node:GetAttributes() end)
		if okA and attrs then
			for k, v in pairs(attrs) do
				if type(v) == "number" then
					consider(k,
						function() return node:GetAttribute(k) end,
						function(x) pcall(function() node:SetAttribute(k, x) end) end)
				end
			end
		end
		if node:IsA("NumberValue") or node:IsA("IntValue") then
			local nm = node.Name
			if nm:lower() == "value" and node.Parent then nm = node.Parent.Name end
			consider(nm,
				function() return node.Value end,
				function(x) pcall(function() node.Value = x end) end)
		end
	end

	return amtSlots, maxSlots
end

local function updateLabels(root, amt, max)
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("TextLabel") and d.Text:find("%d") and d.Text:lower():find("l", 1, true) then
			local first = true
			local ok, newText = pcall(function()
				return (d.Text:gsub("%d+%.?%d*", function()
					if first then first = false; return ("%.1f"):format(amt) end
					return ("%.1f"):format(max)
				end))
			end)
			if ok and newText then pcall(function() d.Text = newText end) end
		end
	end
end

local function fillItem(inst, itemName)
	local amtSlots, maxSlots = collectSlots(inst)
	if #amtSlots == 0 then
		log("WARN", "fill: no amount slot found on " .. inst:GetFullName())
		return false
	end

	local override
	local lowName = (itemName or inst.Name):lower()
	for k, v in pairs(FILL_CAP) do
		if lowName:find(k, 1, true) then override = v; break end
	end

	local touched = 0
	for _, slot in ipairs(amtSlots) do
		local paired
		for _, m in ipairs(maxSlots) do
			if m.base == slot.base or m.base:find(slot.base, 1, true) or slot.base:find(m.base, 1, true) then
				paired = m; break
			end
		end
		paired = paired or maxSlots[1]

		local max = paired and (tonumber(paired.get()) or 0) or 0
		if override and max < override then
			max = override
			if paired then paired.set(override) end
		end
		if max <= 0 then
			max = override or CFG.Spawner.FillLiters or 0
		end
		if max <= 0 then continue end

		local target
		if CFG.Spawner.FillToMax then
			target = max
		elseif (CFG.Spawner.FillLiters or 0) > 0 then
			target = math.min(CFG.Spawner.FillLiters, max)
		else
			target = max
		end
		if target <= 0 then continue end

		slot.set(target)
		pcall(updateLabels, inst, target, max)
		touched += 1
		log("INFO", string.format("fill: %s -> %.1f / %.1f", slot.base, target, max))
	end

	return touched > 0
end

-------------------------------------------------------------------------
-- SPAWNER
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

local function pickSpawnRemote()
	if CFG.Spawner.RemoteName ~= "" then
		local r = RS:FindFirstChild(CFG.Spawner.RemoteName, true)
		if r and (r:IsA("RemoteEvent") or r:IsA("RemoteFunction")) then return r end
		log("WARN", "spawn: named remote '" .. CFG.Spawner.RemoteName .. "' not found, auto-detecting")
	end
	for _, d in ipairs(RS:GetDescendants()) do
		if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") then
			local n = d.Name:lower()
			if n:find("spawn") or (n:find("item") and (n:find("give") or n:find("add") or n:find("request") or n:find("create"))) then
				return d
			end
		end
	end
end

local function spawnThroughServer(name, count)
	local rem = pickSpawnRemote()
	if not rem then
		log("WARN", "spawn: no spawn remote in ReplicatedStorage")
		return 0, "no spawn remote"
	end
	log("INFO", "spawn: using " .. rem.ClassName .. " " .. rem:GetFullName())

	local before = {}
	for _, d in ipairs(workspace:GetDescendants()) do before[d] = true end

	local fired = 0
	for _ = 1, math.clamp(count, 1, 50) do
		if callRemote(rem, name) then fired += 1 end
		task.wait(0.05)
	end
	if fired == 0 then
		log("ERR", "spawn: " .. rem.Name .. " rejected the call")
		return 0, "remote rejected"
	end

	task.wait(0.6)

	local made = 0
	local wanted = name:lower()
	for _, d in ipairs(workspace:GetDescendants()) do
		if not before[d] and (d:IsA("Model") or d:IsA("Tool") or d:IsA("BasePart"))
		and d.Name:lower():find(wanted, 1, true) then
			fillItem(d, name)
			made += 1
		end
	end

	if made == 0 then
		log("WARN", "spawn: fired " .. fired .. "x but no new instance replicated")
		return 0, "fired, but nothing appeared"
	end
	log("INFO", "spawn: server created " .. made .. "x " .. name)
	return made
end

local function spawnLocal(tmpl, name, count)
	local made = 0
	for _ = 1, math.clamp(count, 1, 50) do
		local ok, clone = pcall(function() return tmpl:Clone() end)
		if ok and clone then
			local hrp = getHRP()
			if hrp then
				local look = hrp.CFrame.LookVector * Vector3.new(1, 0, 1)
				if look.Magnitude < 0.01 then look = Vector3.new(0, 0, -1) end
				look = look.Unit
				local pos = hrp.Position
					+ look * (CFG.Spawner.Distance + math.random(0, 4))
					+ hrp.CFrame.RightVector * math.random(-CFG.Spawner.Spread, CFG.Spawner.Spread)
					+ Vector3.new(0, 2, 0)
				local cf = CFrame.new(pos) * (hrp.CFrame - hrp.CFrame.Position)
				pcall(function()
					if clone.PrimaryPart then
						clone:PivotTo(cf)
					elseif clone:IsA("BasePart") then
						clone.CFrame = cf
					else
						local part = clone:FindFirstChildWhichIsA("BasePart", true)
						if part then part.CFrame = cf end
					end
				end)
			end

			clone.Parent = workspace
			fillItem(clone, name)

			for _, d in ipairs(clone:GetDescendants()) do
				if d:IsA("BasePart") then
					d.Anchored = CFG.Spawner.AnchorClones
					d.CanCollide = true
				end
			end

			made += 1
		else
			log("ERR", "spawn: clone failed -> " .. tostring(clone))
		end
		task.wait(0.05)
	end
	if made > 0 then log("INFO", "spawn: cloned " .. made .. "x " .. name .. " locally") end
	return made
end

local function spawnItem(name, count)
	if not getHRP() then return 0, "no character" end
	if CFG.Spawner.ServerSpawn then
		local made, err = spawnThroughServer(name, count)
		if made > 0 then return made end
		local tmpl = findTemplate(name)
		if not tmpl then
			log("ERR", "spawn: no template matching '" .. name .. "'")
			return 0, tostring(err)
		end
		log("WARN", "spawn: falling back to a client clone of " .. tmpl:GetFullName())
		local localMade = spawnLocal(tmpl, name, count)
		if localMade > 0 then return localMade end
		return 0, tostring(err)
	end
	local tmpl = findTemplate(name)
	if not tmpl then return 0, "template not found" end
	return spawnLocal(tmpl, name, count)
end

-------------------------------------------------------------------------
-- UI
-------------------------------------------------------------------------
local unload

local Rayfield = loadstring(game:HttpGet("https://sirius.menu/rayfield"))()

-------------------------------------------------------------------------
-- INTERFACE REPAIR
-- Some interface builds ship without the Shadow nodes Rayfield's own code
-- assumes. Main.Shadow is a frame holding an ImageLabel named "Image";
-- everywhere else Shadow is a bare ImageLabel.
-------------------------------------------------------------------------
local function findInterface()
	local roots = {}
	if gethui then pcall(function() table.insert(roots, gethui()) end) end
	pcall(function() table.insert(roots, game:GetService("CoreGui")) end)
	for _, root in ipairs(roots) do
		local ok, found = pcall(function()
			for _, d in ipairs(root:GetDescendants()) do
				if d:IsA("ScreenGui") and d.Name == "Rayfield" and d:FindFirstChild("Main") then
					return d
				end
			end
		end)
		if ok and found then return found end
	end
	return nil
end

local function newShadowImage()
	local img = Instance.new("ImageLabel")
	img.Name = "Image"
	img.BackgroundTransparency = 1
	img.ImageTransparency = 1
	img.ImageColor3 = Color3.fromRGB(20, 20, 20)
	img.Image = "rbxassetid://5587865193"
	img.ScaleType = Enum.ScaleType.Slice
	img.SliceCenter = Rect.new(20, 20, 180, 180)
	img.Size = UDim2.new(1, 0, 1, 0)
	img.ZIndex = 0
	return img
end

local repaired = 0

local function ensureShadowFrame(parent)
	if not parent then return end
	local shadow = parent:FindFirstChild("Shadow")
	if not shadow then
		shadow = Instance.new("Frame")
		shadow.Name = "Shadow"
		shadow.BackgroundTransparency = 1
		shadow.Size = UDim2.new(1, 40, 1, 40)
		shadow.Position = UDim2.new(0, -20, 0, -20)
		shadow.ZIndex = 0
		shadow.Parent = parent
		repaired += 1
	end
	if not shadow:FindFirstChild("Image") then
		newShadowImage().Parent = shadow
		repaired += 1
	end
end

local function ensureShadowImage(parent)
	if not parent then return end
	if parent:FindFirstChild("Shadow") then return end
	local img = newShadowImage()
	img.Name = "Shadow"
	img.Size = UDim2.new(1, 40, 1, 40)
	img.Position = UDim2.new(0, -20, 0, -20)
	img.Parent = parent
	repaired += 1
end

do
	local gui = findInterface()
	if gui then
		local main = gui:FindFirstChild("Main")
		ensureShadowFrame(main)
		if main then
			ensureShadowImage(main:FindFirstChild("Search"))
			local elements = main:FindFirstChild("Elements")
			local template = elements and elements:FindFirstChild("Template")
			if template then
				local toggle = template:FindFirstChild("Toggle")
				if toggle then ensureShadowImage(toggle:FindFirstChild("Switch")) end
				local slider = template:FindFirstChild("Slider")
				if slider then ensureShadowImage(slider:FindFirstChild("Main")) end
			end
		end
		local notes = gui:FindFirstChild("Notifications")
		if notes then ensureShadowImage(notes:FindFirstChild("Template")) end
		if repaired > 0 then
			log("WARN", "interface repair: added " .. repaired .. " missing shadow node(s)")
		else
			log("INFO", "interface check: shadow nodes intact")
		end
	else
		log("WARN", "interface repair: Rayfield GUI not found, skipping")
	end
end

local Window = Rayfield:CreateWindow({
	Name = "Dusty Suite",
	Icon = "wrench",
	LoadingTitle = "Dusty Suite",
	LoadingSubtitle = "by Venice",
	Thread = true,
	Theme = "Default",
	ToggleUIKeybind = "RightShift",
	ConfigurationSaving = { Enabled = true, FolderName = "DustySuite", FileName = "config" },
	KeySystem = false,
})

local function notify(title, content, dur)
	pcall(function()
		Rayfield:Notify({
			Title = title,
			Content = content,
			Duration = dur or 5,
			Image = "info",
		})
	end)
end

-- forward-declared so the sync helpers can reach the switches
local flyToggle, auraToggle, bringToggle

local function syncFly(v)
	if flyToggle then pcall(function() flyToggle:Set(v) end) end
	safe("fly", setFly, v)
end
local function syncAura(v)
	if auraToggle then pcall(function() auraToggle:Set(v) end) end
	safe("aura", setKillAura, v)
end
local function syncBring(v)
	if bringToggle then pcall(function() bringToggle:Set(v) end) end
	safe("bringer", setBringer, v)
end

------------------------------------------------ CONSOLE TAB
local ConsoleTab = Window:CreateTab("Console", "terminal")
ConsoleTab:CreateSection("Live log")

local logPara = ConsoleTab:CreateParagraph({ Title = "Log", Content = "(nothing logged yet)" })

local function renderLog()
	local header = string.format("%d error(s) · %d warning(s) · %d buffered",
		LOG.errCount, LOG.warnCount, #LOG.lines)
	local start = math.max(1, #LOG.lines - 17)
	local shown = {}
	for i = start, #LOG.lines do table.insert(shown, LOG.lines[i]) end
	if #shown == 0 then shown = { "(nothing logged yet)" } end
	logPara:Set({ Title = header, Content = table.concat(shown, "\n") })
end

local renderQueued = false
table.insert(logHooks, function()
	if renderQueued then return end
	renderQueued = true
	task.delay(0.25, function()
		renderQueued = false
		pcall(renderLog)
	end)
end)

ConsoleTab:CreateButton({
	Name = "Copy log to clipboard",
	Callback = function()
		safe("copy log", function()
			if not setclipboard then return log("WARN", "executor has no setclipboard") end
			setclipboard(table.concat(LOG.lines, "\n"))
			log("INFO", "log copied (" .. #LOG.lines .. " lines)")
		end)
	end,
})

ConsoleTab:CreateButton({
	Name = "Clear log",
	Callback = function()
		LOG.lines, LOG.errCount, LOG.warnCount = {}, 0, 0
		pcall(renderLog)
	end,
})

ConsoleTab:CreateButton({
	Name = "Throw a test error",
	Callback = function()
		safe("test error", function() error("test error from console") end)
		notify("Console", "Test error logged.", 3)
	end,
})

ConsoleTab:CreateSection("Capture")

ConsoleTab:CreateToggle({
	Name = "Capture client script errors",
	CurrentValue = true,
	Flag = "logScript",
	Callback = function(v) LOG.captureScript = v end,
})

ConsoleTab:CreateToggle({
	Name = "Capture print output",
	CurrentValue = false,
	Flag = "logOutput",
	Callback = function(v) LOG.captureOutput = v end,
})

ConsoleTab:CreateToggle({
	Name = "Hide known-benign warnings",
	CurrentValue = true,
	Flag = "logIgnore",
	Callback = function(v) LOG.ignoreNoise = v end,
})

ConsoleTab:CreateSection("Inspection")

ConsoleTab:CreateButton({
	Name = "Log environment snapshot",
	Callback = function()
		safe("snapshot", function()
			log("INFO", "executor: fireproximityprompt=" .. tostring(fireproximityprompt ~= nil)
				.. " fireclickdetector=" .. tostring(fireclickdetector ~= nil)
				.. " setclipboard=" .. tostring(setclipboard ~= nil))
			log("INFO", "character=" .. tostring(getChar() ~= nil) .. " hrp=" .. tostring(getHRP() ~= nil))
			local rem = pickSpawnRemote()
			log("INFO", "spawn remote=" .. (rem and rem:GetFullName() or "none"))
			log("INFO", "damage remote=" .. (DamageRemote and DamageRemote:GetFullName() or "none"))
			log("INFO", "equipped gun=" .. tostring(getGun() ~= nil))
			log("INFO", "templates=" .. tostring(#templateNames(1000)))
		end)
	end,
})

ConsoleTab:CreateButton({
	Name = "List spawn/item remotes",
	Callback = function()
		safe("remote dump", function()
			local n = 0
			for _, d in ipairs(RS:GetDescendants()) do
				if d:IsA("RemoteEvent") or d:IsA("RemoteFunction") then
					local low = d.Name:lower()
					if low:find("spawn") or low:find("item") or low:find("give") or low:find("add") then
						log("INFO", d.ClassName .. " " .. d:GetFullName())
						n += 1
					end
				end
			end
			log(n > 0 and "INFO" or "WARN", "found " .. n .. " candidate remote(s)")
		end)
	end,
})

------------------------------------------------ MOVEMENT TAB
local MoveTab = Window:CreateTab("Movement", "move")
MoveTab:CreateSection("Flight")

flyToggle = MoveTab:CreateToggle({
	Name = "Fly",
	CurrentValue = false,
	Flag = "fly",
	Callback = function(v) safe("fly", setFly, v) end,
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
	Callback = function(v)
		CFG.Fly.Noclip = v
		if v and flyConn then setNoclip(true) end
	end,
})

MoveTab:CreateSection("Teleport")
MoveTab:CreateButton({
	Name = "Teleport to nearest matching item",
	Callback = function()
		safe("teleport nearest", function()
			local list = scanItems()
			if #list == 0 then return notify("Teleport", "Nothing matched nearby.", 3) end
			local hrp = getHRP(); if not hrp then return end
			table.sort(list, function(a, b)
				return (a.pos - hrp.Position).Magnitude < (b.pos - hrp.Position).Magnitude
			end)
			teleportTo(list[1].pos)
		end)
	end,
})

MoveTab:CreateButton({
	Name = "Teleport up 500 studs",
	Callback = function()
		safe("teleport up", function()
			local hrp = getHRP()
			if hrp then teleportTo(hrp.Position + Vector3.new(0, 500, 0)) end
		end)
	end,
})

------------------------------------------------ COMBAT TAB
local CombatTab = Window:CreateTab("Combat", "swords")
CombatTab:CreateSection("Kill Aura")

auraToggle = CombatTab:CreateToggle({
	Name = "Kill Aura",
	CurrentValue = false,
	Flag = "aura",
	Callback = function(v) safe("aura", setKillAura, v) end,
})

CombatTab:CreateToggle({
	Name = "Hit the whole map (ignore radius)",
	CurrentValue = false,
	Flag = "auraAll",
	Callback = function(v) CFG.KillAura.IgnoreRadius = v end,
})

CombatTab:CreateToggle({
	Name = "Skip other players",
	CurrentValue = true,
	Flag = "auraSkipPlayers",
	Callback = function(v) CFG.KillAura.SkipPlayers = v end,
})

CombatTab:CreateToggle({
	Name = "Use equipped gun if there is one",
	CurrentValue = true,
	Flag = "auraGun",
	Callback = function(v) CFG.KillAura.UseEquippedGun = v end,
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
		CFG.KillAura.Mode = type(o) == "table" and o[1] or o
	end,
})

CombatTab:CreateInput({
	Name = "Fallback remote name",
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
	Callback = function(v) safe("bringer", setBringer, v) end,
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
		for kw in string.gmatch(txt, "[^,%s]+") do table.insert(list, kw:lower()) end
		if #list > 0 then CFG.Bringer.Keywords = list end
	end,
})

ItemTab:CreateButton({
	Name = "Scan now (report count)",
	Callback = function()
		safe("scan", function()
			notify("Scan", #scanItems() .. " matching item(s) in range.", 4)
		end)
	end,
})

ItemTab:CreateSection("Containers")
ItemTab:CreateButton({
	Name = "Fill nearest container to max",
	Callback = function()
		safe("fill nearest", function()
			local hrp = getHRP(); if not hrp then return end
			local best, bestDist = nil, math.huge
			for _, d in ipairs(workspace:GetDescendants()) do
				if (d:IsA("Model") or d:IsA("Tool") or d:IsA("BasePart")) and not ancestorMatches(d) then
					local pos = d:IsA("BasePart") and d.Position or (d.PrimaryPart and d.PrimaryPart.Position)
					if pos then
						local dist = (pos - hrp.Position).Magnitude
						if dist < 250 and dist < bestDist then
							local slots = collectSlots(d)
							if #slots > 0 then best, bestDist = d, dist end
						end
					end
				end
			end
			if not best then return notify("Fill", "No container with a readable amount nearby.", 4) end
			if fillItem(best, best.Name) then
				notify("Fill", "Filled " .. best.Name .. " to capacity.", 4)
			else
				notify("Fill", "Could not read a capacity on " .. best.Name .. ".", 4)
			end
		end)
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
	PlaceholderText = "gas / water / crate",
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

SpawnTab:CreateToggle({
	Name = "Fill to capacity",
	CurrentValue = true,
	Flag = "spawnFillMax",
	Callback = function(v) CFG.Spawner.FillToMax = v end,
})

SpawnTab:CreateSlider({
	Name = "Fill amount (used when 'fill to capacity' is off)",
	Range = { 0, 50 },
	Increment = 0.5,
	Suffix = "L",
	CurrentValue = 0,
	Flag = "spawnFillL",
	Callback = function(v) CFG.Spawner.FillLiters = v end,
})

SpawnTab:CreateToggle({
	Name = "Spawn through the server (draggable + usable)",
	CurrentValue = true,
	Flag = "spawnServer",
	Callback = function(v) CFG.Spawner.ServerSpawn = v end,
})

SpawnTab:CreateToggle({
	Name = "Anchor client-side clones",
	CurrentValue = true,
	Flag = "spawnAnchor",
	Callback = function(v) CFG.Spawner.AnchorClones = v end,
})

SpawnTab:CreateInput({
	Name = "Spawn remote name (blank = auto-detect)",
	CurrentValue = "",
	PlaceholderText = "SpawnItem",
	RemoveTextAfterFocusLost = false,
	Flag = "spawnRemote",
	Callback = function(txt) CFG.Spawner.RemoteName = txt end,
})

SpawnTab:CreateButton({
	Name = "Spawn",
	Callback = function()
		if spawnName == "" then return notify("Spawner", "Pick or type an item name first.", 4) end
		safe("spawn", function()
			local made, err = spawnItem(spawnName, CFG.Spawner.Count)
			if made > 0 then
				notify("Spawner", "Spawned " .. made .. "x " .. spawnName, 4)
			else
				log("ERR", "spawn failed: " .. tostring(err))
				notify("Spawner", tostring(err), 4)
			end
		end)
	end,
})

SpawnTab:CreateButton({
	Name = "Refresh template list",
	Callback = function()
		notify("Spawner", "Re-execute the script to rebuild the cached list.", 6)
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
	Title = "Toggles",
	Content = "Fly, Kill Aura and Bringer are switches in their own tabs. syncFly / syncAura / syncBring are exposed on the suite table if you want to bind keys yourself.",
})

SettingsTab:CreateParagraph({
	Title = "Console",
	Content = "Captures script errors, warnings and failed calls with a traceback. Copy the log before unloading if you want to report something.",
})

SettingsTab:CreateButton({
	Name = "Unload script",
	Callback = function() safe("unload", function() unload() end) end,
})

-------------------------------------------------------------------------
-- UNLOAD
-------------------------------------------------------------------------
unload = function()
	pcall(setFly, false)
	pcall(setKillAura, false)
	pcall(setBringer, false)
	for _, c in ipairs(connections) do
		if typeof(c) == "RBXScriptConnection" then pcall(function() c:Disconnect() end) end
	end
	table.clear(connections)
	if espFolder then espFolder:Destroy() end
	pcall(function() Rayfield:Destroy() end)
	_G.__DUSTY_SUITE = nil
end

_G.__DUSTY_SUITE = {
	cfg = CFG, unload = unload, spawn = spawnItem, tp = teleportTo, fill = fillItem, log = log,
	setFly = syncFly, setAura = syncAura, setBringer = syncBring,
}

log("INFO", "suite loaded")
notify("Dusty Suite", "Loaded. RightShift hides the UI · toggles in each tab", 7)
