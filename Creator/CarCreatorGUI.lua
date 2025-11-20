-- CarCreatorLogic.lua (Grid-first builder: all items place via ghost-to-cursor; chassis click-to-swap removed)

local RunService        = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local Workspace         = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players           = game:GetService("Players")

local TempInventory     = require(ReplicatedStorage:WaitForChild("TempInventory"))
local CarStore          = require(ReplicatedStorage.Scripts.CarCreator.Core.CarCreatorStore)
-- CarActions is still required elsewhere by the experience, but we don't call swap/unequip here anymore.
local CarActions        = require(ReplicatedStorage.Scripts.CarCreator.Core.CarActions)
local PlacementPreview  = require(ReplicatedStorage.Scripts.CarCreator.Core.PlacementPreview)

-- These modules are optional in the new flow. We DO NOT initialize them during start(),
-- but we still attempt graceful shutdown later so nothing leaks if another system spins them up.
local TransformHandles  = require(ReplicatedStorage.Scripts.CarCreator.Core.TransformHandles)
local SelectController  = require(ReplicatedStorage.Scripts.CarCreator.Core.SelectController)

local Events  = ReplicatedStorage:WaitForChild("Events")
local BE      = Events:FindFirstChild("BindableEvents")
local SetSnap = BE and BE:FindFirstChild("CarCreatorSetGridSnap")
if SetSnap then
	SetSnap:Fire(1) -- Global grid size for preview. Adjust if you want finer snaps (e.g., 0.5 or 0.25).
end

-- Optional: auto-wire BE/Remotes if present
pcall(function()
	require(ReplicatedStorage.Scripts.CarCreator.Bridge.Events)
end)

-- ====== RESILIENT REMOTE HOOKUP (Spawn lifecycle) ============================
local function waitForRemote(path: {string}, timeout: number?): RemoteEvent?
	timeout = timeout or 10
	local t0 = os.clock()
	local cur: Instance = ReplicatedStorage
	for _, seg in ipairs(path) do
		local remain = timeout - (os.clock() - t0)
		if remain <= 0 then return nil end
		cur = cur:WaitForChild(seg, remain)
		if not cur then return nil end
	end
	if cur and cur:IsA("RemoteEvent") then return cur end
	return nil
end

local _spawnedRE_conn: RBXScriptConnection? = nil
local function hookSpawnedRemote(onFired: (container: Instance, spawner: Instance) -> ())
	-- Always (re)bind once, even if Remote is created late by the server bootstrap.
	if _spawnedRE_conn then return end
	task.spawn(function()
		local re = waitForRemote({ "Events", "RemoteEvents", "CarCreatorSpawned" }, 20)
		if not re then
			warn("[CarCreatorLogic] Could not bind CarCreatorSpawned (timeout).")
			return
		end
		if _spawnedRE_conn then return end
		_spawnedRE_conn = re.OnClientEvent:Connect(onFired)
	end)
end

-- ====== CLIENT → SERVER SPAWN REQUEST =======================================
local _spawnRE: RemoteEvent? = nil
local function findSpawnRemote(timeout: number?): RemoteEvent?
	timeout = timeout or 5
	local t0 = os.clock()

	local okE, Ev = pcall(function() return ReplicatedStorage:WaitForChild("Events", 1) end)
	if not okE or not Ev then return nil end

	while (os.clock() - t0) < timeout do
		local REs = Ev:FindFirstChild("RemoteEvents")
		if REs then
			local r = REs:FindFirstChild("CarCreatorSpawnRequest")
			if r and r:IsA("RemoteEvent") then return r end
		end
		RunService.Heartbeat:Wait()
	end
	return nil
end

-- ====== UI REFS ==============================================================
local CarCreatorLogic = {}

local UI  = script.Parent
local CBM = UI:WaitForChild("CarBuildingMenu")

local Edit         = CBM:WaitForChild("EditingControls")
local ContentFrame = Edit:WaitForChild("Content")
local Move         = ContentFrame:FindFirstChild("MoveButton")
local PlayBt       = ContentFrame:FindFirstChild("PlayButton")
local Rotate       = ContentFrame:FindFirstChild("RotateButton")
local SaveBt       = ContentFrame:FindFirstChild("SaveButton")
local ScaleB       = ContentFrame:FindFirstChild("ScaleButton")
local RedoB        = ContentFrame:FindFirstChild("RedoButton")
local UndoBt       = ContentFrame:FindFirstChild("UndoButton")

-- Parts inventory
local Parts        = CBM:WaitForChild("Parts")
local PartSink     = Parts:WaitForChild("Sink")
local SC           = Parts:WaitForChild("StorageContainer")
local SCBtn        = SC:WaitForChild("ImageButton")
local PCf          = SC:WaitForChild("Content")
local PSf          = PCf:WaitForChild("ScrollingFrame")
local PSfT         = PSf:WaitForChild("Template")

local PSbF         = PCf:WaitForChild("SearchBar")
local SB           = PSbF:WaitForChild("TextBox")
local SBTl         = PSbF:WaitForChild("TextLabel")

local BodyButton   = PCf:WaitForChild("BodyButton")
local BodyBtnFrame = BodyButton:WaitForChild("TopFrame")
local BodyBtFrame  = BodyButton:WaitForChild("BottomFrame")
local BodyBtnLabel = BodyBtnFrame:WaitForChild("TextLabel")

local ChassisBtn      = PCf:WaitForChild("ChassisButton")
local ChassisBtnFrame = ChassisBtn:WaitForChild("TopFrame")
local ChassisBtnLabel = ChassisBtnFrame:WaitForChild("TextLabel")
local ChassisBtFrame  = ChassisBtn:WaitForChild("BottomFrame")

local TiresButton    = PCf:WaitForChild("TiresButton")
local TiresBtnFrame  = TiresButton:WaitForChild("TopFrame")
local TiresBtnlabel  = TiresBtnFrame:WaitForChild("TextLabel")
local TiresBtFrame   = TiresButton:WaitForChild("BottomFrame")

local WeaponButton   = PCf:WaitForChild("WeaponButton")
local WeaponBtnFrame = WeaponButton:WaitForChild("TopFrame")
local WeaponBtnLabel = WeaponBtnFrame:WaitForChild("TextLabel")
local WeaponBtFrame  = WeaponButton:WaitForChild("BottomFrame")

-- Stats (kept minimal; pulls from store if exposed)
local StatsCon     = CBM:WaitForChild("StatsContainer")
local StatsCont    = StatsCon:WaitForChild("Content")
local StatsFrame   = StatsCont:WaitForChild("Stats")
local StatTemplate = StatsFrame:WaitForChild("Stat")
local StatVal      = StatTemplate:WaitForChild("Stat")
local StatName     = StatTemplate:WaitForChild("Title")
local StatsTitle   = StatsCon:WaitForChild("Title")

-- ====== CAMERA CONFIG ========================================================
local CREATOR_FOLDER   = "Car Creator"
local ORIGIN_NAME      = "origin"

local ORBIT_START_DIST = 40
local ORBIT_MIN_DIST   = 10
local ORBIT_MAX_DIST   = 250

local START_YAW_DEG    = 35
local START_PITCH_DEG  = 20
local MIN_PITCH_DEG    = -5
local MAX_PITCH_DEG    = 80

-- sensitivity
local MOUSE_SENS_YAW   = 0.25
local MOUSE_SENS_PITCH = 0.20
local TOUCH_SENS_YAW   = 0.18
local TOUCH_SENS_PITCH = 0.16
local WHEEL_ZOOM_STEP  = 0.10

-- smoothing
local LERP_ALPHA        = 0.18

-- ====== STATE / LIFECYCLE ====================================================
local _maid = {}
local function addConn(c) table.insert(_maid, c); return c end
local function cleanup()
	for i = #_maid, 1, -1 do
		local c = _maid[i]; _maid[i] = nil
		pcall(function()
			if typeof(c) == "RBXScriptConnection" then c:Disconnect()
			elseif typeof(c) == "function" then c() end
		end)
	end
end

local _running = false
local _exiting = false

local originPart = nil
local center          = Vector3.zero
local distTarget      = ORBIT_START_DIST
local distCurrent     = ORBIT_START_DIST
local yawTargetDeg    = START_YAW_DEG
local yawCurrentDeg   = START_YAW_DEG
local pitchTargetDeg  = START_PITCH_DEG
local pitchCurrentDeg = START_PITCH_DEG

local draggingMMB  = false
local lastMousePos = nil

-- touch
local activeTouches  = {}
local pinchStartDist = nil
local pinchStartZoom = nil

-- ==== CATEGORY ALIASING ======================================================
local CAT_ALIAS = {
	Body    = "Body",
	Tires   = "Tires",
	Chassis = "Chassis",
	Weapons = "Weapons",
}
local _activeCategory = "Chassis"

-- ====== PLAY / SPAWN REMOTE WIRING ===========================================
local _playInFlight: boolean = false

local function fireSpawnRequest()
	if _playInFlight then return end
	_playInFlight = true

	local prevActive: boolean? = nil
	if PlayBt and PlayBt:IsA("GuiButton") then
		prevActive = PlayBt.Active
		PlayBt.Active = false
	end

	-- Always exit preview before asking server to spawn the build
	pcall(function() PlacementPreview.cancel() end)
	_spawnRE = _spawnRE or findSpawnRemote(3)

	if _spawnRE then
		_spawnRE:FireServer()
	else
		warn("[CarCreatorLogic] RemoteEvent 'Events/RemoteEvents/CarCreatorSpawnRequest' not found. Ensure the server spawn script created it.")
	end

	task.delay(0.35, function()
		_playInFlight = false
		if PlayBt and prevActive ~= nil then PlayBt.Active = prevActive end
	end)
end

-- ====== UTILS ================================================================
local function setLangKey(obj, key)
	if obj and key then pcall(function() obj:SetAttribute("LangKey", key) end) end
end

local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi else return v end end
local function lerp(a, b, t) return a + (b - a) * t end

local function getOriginPart(timeout)
	timeout = timeout or 10
	local t0 = os.clock()
	local function findNow()
		local folder = Workspace:FindFirstChild(CREATOR_FOLDER)
		if not folder then return nil end
		local p = folder:FindFirstChild(ORIGIN_NAME, true)
		if p and p:IsA("BasePart") then return p end
		return nil
	end
	local p = findNow()
	while not p and (os.clock() - t0) < timeout do
		RunService.Heartbeat:Wait()
		p = findNow()
	end
	return p
end

local function ensureScriptableCamera()
	local cam = Workspace.CurrentCamera
	if not cam then
		cam = Instance.new("Camera")
		cam.Name = "CarCreatorCamera"
		cam.Parent = Workspace
		Workspace.CurrentCamera = cam
	end
	cam.CameraType = Enum.CameraType.Scriptable
	cam.CameraSubject = nil
	return cam
end

local function polarToWorld(yawDeg, pitchDeg, radius, centerPos)
	local yaw   = math.rad(yawDeg)
	local pitch = math.rad(pitchDeg)
	local x = radius * math.cos(pitch) * math.cos(yaw)
	local y = radius * math.sin(pitch)
	local z = radius * math.cos(pitch) * math.sin(yaw)
	return centerPos + Vector3.new(x, y, z)
end

local function applyCamera()
	if not _running then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end
	yawCurrentDeg   = lerp(yawCurrentDeg,   yawTargetDeg,   LERP_ALPHA)
	pitchCurrentDeg = lerp(pitchCurrentDeg, pitchTargetDeg, LERP_ALPHA)
	distCurrent     = lerp(distCurrent,     distTarget,     LERP_ALPHA)
	local pos = polarToWorld(yawCurrentDeg, pitchCurrentDeg, distCurrent, center)
	cam.CFrame = CFrame.lookAt(pos, center)
end

-- ====== CATEGORY STYLING =====================================================
local ACTIVE_BOTTOM   = Color3.fromRGB(33, 95, 74)
local ACTIVE_TOP      = Color3.fromRGB(65, 154, 115)
local INACTIVE_BOTTOM = Color3.fromRGB(15, 68, 182)
local INACTIVE_TOP    = Color3.fromRGB(14, 130, 255)

local function styleCategory(btnTop, btnBottom, isActive)
	if not (btnTop and btnBottom) then return end
	btnTop.BackgroundColor3    = isActive and ACTIVE_TOP     or INACTIVE_TOP
	btnBottom.BackgroundColor3 = isActive and ACTIVE_BOTTOM  or INACTIVE_BOTTOM
end

local function applyCategoryStyles()
	styleCategory(BodyBtnFrame,     BodyBtFrame,     _activeCategory == "Body")
	styleCategory(TiresBtnFrame,    TiresBtFrame,    _activeCategory == "Tires")
	styleCategory(ChassisBtnFrame,  ChassisBtFrame,  _activeCategory == "Chassis")
	styleCategory(WeaponBtnFrame,   WeaponBtFrame,   _activeCategory == "Weapons")
end

-- ====== PLACEHOLDER ITEM FACTORY (viewport previews) ========================
local function representativeItemFor(catUI)
	if catUI == "Body" then
		return { id = "body_panel_01", name = "Body Panel", kind = "cube", size = Vector3.new(1,1,0.2) }
	elseif catUI == "Tires" then
		return { id = "tire_01", name = "Tire", kind = "cylinder", radius = 1, height = 2 }
	elseif catUI == "Chassis" then
		return { id = "Chassis_placeholder", name = "Chassis", kind = "cube", size = Vector3.new(1.5,1,1) }
	elseif catUI == "Weapons" then
		return { id = "weapon_placeholder", name = "Weapon", kind = "cube", size = Vector3.new(1,0.5,2) }
	end
	return { id = "item", name = "Item", kind = "cube", size = Vector3.new(1,1,1) }
end

-- Utility: find a specific inventory item by id within a category
local function findItemById(catUI, id)
	if not id then return nil end
	local invCat = CAT_ALIAS[catUI] or catUI
	local ok, list = pcall(function() return TempInventory.getParts(invCat) end)
	if not ok or not list then return nil end
	for _, it in ipairs(list) do
		if it.id == id then return it end
	end
	return nil
end

-- ====== STATS (kept simple; reads from store if available) ===================
local function renderStatsForSelection(state)
	-- Clear
	for _, child in ipairs(StatsFrame:GetChildren()) do
		if child:IsA("GuiObject") and child ~= StatTemplate then
			child:Destroy()
		end
	end
	StatTemplate.Visible = false

	-- Use aggregated stats if your store exposes them; otherwise zeros.
	local stats = (state and state.stats)
		or { health = 0, handling = 0, speed = 0 }

	local order = {
		{ key = "health",   title = "Health"   },
		{ key = "handling", title = "Handling" },
		{ key = "speed",    title = "Speed"    },
	}

	for _, row in ipairs(order) do
		local clone = StatTemplate:Clone()
		clone.Visible = true
		clone.Parent  = StatsFrame

		local nameLbl = clone:FindFirstChild("Title")
		local valLbl  = clone:FindFirstChild("Stat")

		if nameLbl and nameLbl:IsA("TextLabel") then
			nameLbl.Text = row.title
		end
		if valLbl and valLbl:IsA("TextLabel") then
			valLbl.Text = tostring(math.floor( (stats[row.key] or 0) + 0.5 ))
		end
	end
end

-- ====== VIEWPORT PREVIEW BUILDER =============================================
local function setupViewport(viewport: Instance, item)
	if not (viewport and viewport:IsA("ViewportFrame")) then return end

	local cam = viewport.CurrentCamera
	if not cam then
		cam = Instance.new("Camera")
		cam.Name = "VP_Camera"
		cam.Parent = viewport
		viewport.CurrentCamera = cam
	end

	local wm = viewport:FindFirstChildOfClass("WorldModel")
	if not wm then
		wm = Instance.new("WorldModel")
		wm.Name = "WM"
		wm.Parent = viewport
	end

	for _, c in ipairs(wm:GetChildren()) do c:Destroy() end

	local model = Instance.new("Model")
	model.Name = item.name or item.id or "Item"
	model.Parent = wm

	local function addPart(props)
		local p = Instance.new("Part")
		if props.shape == "Cylinder" then
			p.Shape = Enum.PartType.Cylinder
		elseif props.shape == "Ball" then
			p.Shape = Enum.PartType.Ball
		end
		p.Size      = props.size
		p.Color     = props.color or Color3.fromRGB(200,200,200)
		p.Material  = props.material or Enum.Material.SmoothPlastic
		p.Anchored  = true
		p.CFrame    = props.cframe or CFrame.new()
		p.Name      = props.name or "Part"
		p.Parent    = model
		return p
	end

	if item.kind == "cylinder" then
		local radius = item.radius or 1
		local height = item.height or 2
		addPart({
			shape = "Cylinder",
			size  = Vector3.new(height, radius*2, radius*2),
			color = Color3.fromRGB(30,30,30),
			material = Enum.Material.SmoothPlastic,
			cframe = CFrame.new(0, radius, 0) * CFrame.Angles(0, 0, math.rad(90)),
			name = "Tire",
		})
		addPart({
			shape = "Cylinder",
			size  = Vector3.new(height*0.8, radius*1.2, radius*1.2),
			color = Color3.fromRGB(180,180,180),
			material = Enum.Material.Metal,
			cframe = CFrame.new(0, radius, 0) * CFrame.Angles(0, 0, math.rad(90)),
			name = "Rim",
		})
	elseif item.kind == "sphere" then
		local r = item.radius or 1
		local d = r * 2
		addPart({
			shape = "Ball",
			size  = Vector3.new(d, d, d),
			color = Color3.fromRGB(200,200,200),
			material = Enum.Material.Metal,
			cframe = CFrame.new(0, r, 0),
			name = "Preview",
		})
	else
		local sz = item.size or Vector3.new(1,1,1)
		addPart({
			size  = sz,
			color = Color3.fromRGB(200,200,200),
			material = Enum.Material.Metal,
			cframe = CFrame.new(0, sz.Y*0.5, 0),
			name = "Preview",
		})
	end

	-- Fit camera to model
	local minV, maxV
	for _, p in ipairs(model:GetDescendants()) do
		if p:IsA("BasePart") then
			local cf, sz = p.CFrame, p.Size * 0.5
			local corners = {
				cf * Vector3.new( sz.X,  sz.Y,  sz.Z),
				cf * Vector3.new( sz.X,  sz.Y, -sz.Z),
				cf * Vector3.new( sz.X, -sz.Y,  sz.Z),
				cf * Vector3.new( sz.X, -sz.Y, -sz.Z),
				cf * Vector3.new(-sz.X,  sz.Y,  sz.Z),
				cf * Vector3.new(-sz.X,  sz.Y, -sz.Z),
				cf * Vector3.new(-sz.X, -sz.Y,  sz.Z),
				cf * Vector3.new(-sz.X, -sz.Y, -sz.Z),
			}
			for _, c in ipairs(corners) do
				if not minV then minV, maxV = c, c
				else
					minV = Vector3.new(math.min(minV.X,c.X), math.min(minV.Y,c.Y), math.min(minV.Z,c.Z))
					maxV = Vector3.new(math.max(maxV.X,c.X), math.max(maxV.Y,c.Y), math.max(maxV.Z,c.Z))
				end
			end
		end
	end
	local ctr     = (minV and maxV) and (minV + maxV) * 0.5 or Vector3.new(0,0.5,0)
	local extents = (minV and maxV) and (maxV - minV) * 0.5 or Vector3.new(1,1,1)
	local radius  = math.max(extents.X, extents.Y, extents.Z)
	local dist    = math.max(3, radius * 3)

	cam.CFrame = CFrame.lookAt(ctr + Vector3.new(dist, dist, dist), ctr)
end

-- ====== GROUPING (tiles) =====================================================
local function templateKey(item)
	if item.templateId and item.templateId ~= "" then
		return tostring(item.templateId)
	end
	local k = { item.kind or "cube" }
	if item.kind == "cylinder" then
		local r = math.floor(((item.radius or 1) * 100) + 0.5) / 100
		local h = math.floor(((item.height or 1) * 100) + 0.5) / 100
		table.insert(k, ("r%.2f"):format(r))
		table.insert(k, ("h%.2f"):format(h))
	elseif item.kind == "sphere" then
		local r = math.floor(((item.radius or 1) * 100) + 0.5) / 100
		table.insert(k, ("r%.2f"):format(r))
	else
		local s = item.size or Vector3.new(1,1,1)
		local sx = math.floor((s.X * 100) + 0.5) / 100
		local sy = math.floor((s.Y * 100) + 0.5) / 100
		local sz = math.floor((s.Z * 100) + 0.5) / 100
		table.insert(k, ("sx%.2f"):format(sx))
		table.insert(k, ("sy%.2f"):format(sy))
		table.insert(k, ("sz%.2f"):format(sz))
	end
	return table.concat(k, "|")
end

local function groupItems(items)
	local groups = {}
	local order  = {}
	for _, it in ipairs(items) do
		local key = templateKey(it)
		if not groups[key] then
			groups[key] = { item = it, count = 0, ids = {} }
			table.insert(order, key)
		end
		local qty = tonumber(it.qty) or 1
		groups[key].count += qty
		if it.id then
			groups[key].ids[it.id] = (groups[key].ids[it.id] or 0) + qty
		end
	end
	local out = {}
	for _, key in ipairs(order) do
		local g = groups[key]
		out[#out+1] = { key = key, item = g.item, count = g.count, ids = g.ids }
	end
	return out
end

-- ====== INVENTORY RENDER (tiles → PREVIEW begin) =============================
local function clearTilesKeepTemplate()
	PSfT.Visible = false
	for _, child in ipairs(PSf:GetChildren()) do
		if child:IsA("GuiObject") and child ~= PSfT then
			child:Destroy()
		end
	end
end

local function renderCategory(catUI)
	clearTilesKeepTemplate()

	local invCat = CAT_ALIAS[catUI] or catUI
	local ok, items = pcall(function() return TempInventory.getParts(invCat) end)
	items = (ok and items) or {}

	if #items == 0 then
		local tile = PSfT
		tile.Visible = true
		local content = tile:FindFirstChild("Content")
		if content then
			local vp      = content:FindFirstChild("ViewportFrame")
			local equipGO = content:FindFirstChild("Equipped") -- repurposed: we keep it hidden
			local nameLBL = content:FindFirstChild("CarName")
			local countLBL= content:FindFirstChild("Count")
			if nameLBL and nameLBL:IsA("TextLabel") then nameLBL.Text = "No items" end
			if countLBL and countLBL:IsA("TextLabel") then countLBL.Text = "" end
			if vp and vp:IsA("ViewportFrame") then
				setupViewport(vp, representativeItemFor(catUI))
			end
			if equipGO and equipGO:IsA("GuiObject") then equipGO.Visible = false end
		end
		return
	end

	local grouped = groupItems(items)

	for _, g in ipairs(grouped) do
		local item  = g.item
		local count = g.count
		local ids   = g.ids

		local tile = PSfT:Clone()
		tile.Name   = ("Tile_%s"):format(item.id or "item")
		tile.Visible= true
		tile.Parent = PSf

		local content = tile:FindFirstChild("Content")
		local vp      = content and content:FindFirstChild("ViewportFrame")
		local equipGO = content and content:FindFirstChild("Equipped")
		local nameLBL = content and content:FindFirstChild("CarName")
		local countLBL= content and content:FindFirstChild("Count")

		if nameLBL and nameLBL:IsA("TextLabel") then
			nameLBL.Text = item.name or item.id or invCat
		end
		if countLBL and countLBL:IsA("TextLabel") then
			countLBL.Text = (count > 1) and ("x"..tostring(count)) or ""
		end
		if vp and vp:IsA("ViewportFrame") then
			setupViewport(vp, item)
		end
		if equipGO and equipGO:IsA("GuiObject") then
			-- In the new flow, "equipped" is not a concept for tiles. Keep the badge hidden.
			equipGO.Visible = false
		end

		-- choose a representative id from the grouped set
		local firstId
		for id,_ in pairs(ids) do firstId = id break end

		-- Clicking a tile ALWAYS enters placement preview for that item.
		if not tile:GetAttribute("Hooked") then
			tile:SetAttribute("Hooked", true)
			tile.InputBegan:Connect(function(input)
				if input.UserInputType ~= Enum.UserInputType.MouseButton1
					and input.UserInputType ~= Enum.UserInputType.Touch then
					return
				end
				-- Begin placement preview for this category/item
				pcall(function()
					PlacementPreview.begin(invCat, firstId or item.id)
				end)
			end)
		end
	end
end

-- ====== EXIT BUILDER / RESTORE CAMERA =======================================
local function exitBuilderAndRestoreCamera(container: Instance?, spawner: Instance?)
	if _exiting then return end
	_exiting = true
	_running = false

	-- Shut down tools / highlights / ghost
	pcall(function() TransformHandles.shutdown() end)
	pcall(function() SelectController.shutdown() end)
	pcall(function() PlacementPreview.cancel() end)

	-- Disconnect ALL connections (stops the orbit loop from writing camera)
	cleanup()

	-- Hide UI
	if CBM and CBM:IsA("GuiObject") then
		CBM.Visible = false
	end

	-- Restore default Roblox camera following the local player
	local cam = Workspace.CurrentCamera
	if cam then
		cam.CameraType = Enum.CameraType.Custom
		local player = Players.LocalPlayer
		local subject = nil
		if player and player.Character then
			local hum = player.Character:FindFirstChildOfClass("Humanoid")
			if hum then subject = hum end
		end
		cam.CameraSubject = subject
	end
end

-- ====== PUBLIC API ===========================================================
function CarCreatorLogic.start()
	_running = true
	_exiting = false

	-- Default preview settings
	pcall(function() PlacementPreview.setDebug(true) end)
	pcall(function() PlacementPreview.setSnap(1) end)

	-- NOTE: We DO NOT initialize SelectController or TransformHandles here.
	-- The edit/move gizmo should be enabled only in a dedicated edit mode after placement.

	-- LangKeys
	local function setLangKeySafe(obj, key) if obj then setLangKey(obj, key) end end
	setLangKeySafe(SBTl,            "Search...")
	setLangKeySafe(BodyBtnLabel,    "Body")
	setLangKeySafe(ChassisBtnLabel, "Chassis")
	setLangKeySafe(TiresBtnlabel,   "Tires")
	setLangKeySafe(WeaponBtnLabel,  "Weapons")
	setLangKeySafe(StatsTitle,      "Stats")

	-- Seed from store
	local state = CarStore.get()
	_activeCategory = state.activeCategory or "Chassis"
	applyCategoryStyles()
	renderCategory(_activeCategory)
	renderStatsForSelection(state)

	-- Subscribe store (update category switch, refresh tiles and stats)
	local unsubscribe = CarStore.subscribe(function(newState)
		_activeCategory = newState.activeCategory or _activeCategory
		applyCategoryStyles()
		renderCategory(_activeCategory)
		renderStatsForSelection(newState)
	end)
	table.insert(_maid, function() unsubscribe() end)

	-- Category buttons (just set activeCategory; tiles trigger preview on click)
	if BodyButton   then addConn(BodyButton.Activated:Connect(function()  CarStore.set({ activeCategory = "Body"    }) end)) end
	if TiresButton  then addConn(TiresButton.Activated:Connect(function() CarStore.set({ activeCategory = "Tires"   }) end)) end
	if ChassisBtn   then addConn(ChassisBtn.Activated:Connect(function()  CarStore.set({ activeCategory = "Chassis" }) end)) end
	if WeaponButton then addConn(WeaponButton.Activated:Connect(function() CarStore.set({ activeCategory = "Weapons" }) end)) end

	-- Optional BE: selecting a chassis from elsewhere should also enter preview (NOT equip)
	do
		local okE, Ev = pcall(function() return ReplicatedStorage:WaitForChild("Events", 2) end)
		if okE and Ev then
			local BEv = Ev:FindFirstChild("BindableEvents")
			if BEv then
				local pick = BEv:FindFirstChild("CarCreatorSelectChassis")
				if pick then
					addConn(pick.Event:Connect(function(chassisId: string)
						if chassisId and chassisId ~= "" then
							pcall(function() PlacementPreview.begin("Chassis", chassisId) end)
						end
					end))
				end
			end
		end
	end

	-- Hook "Play" button
	if PlayBt then
		addConn(PlayBt.Activated:Connect(function()
			fireSpawnRequest()
		end))
	end

	-- Keyboard shortcuts (best-effort delegation to PlacementPreview)
	addConn(UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		if input.KeyCode == Enum.KeyCode.P then
			fireSpawnRequest()
			return
		end
		if input.KeyCode == Enum.KeyCode.Escape then
			pcall(function() PlacementPreview.cancel() end)
			return
		end
		-- Rotate helpers (Q/E/R). PlacementPreview should implement rotate(deltaDeg) if desired.
		if input.KeyCode == Enum.KeyCode.Q then pcall(function() PlacementPreview.rotate(-90) end) end
		if input.KeyCode == Enum.KeyCode.E then pcall(function() PlacementPreview.rotate( 90) end) end
		if input.KeyCode == Enum.KeyCode.R then pcall(function() PlacementPreview.rotate( 90) end) end

		-- RMB cancels preview (consistent with Esc)
		if input.UserInputType == Enum.UserInputType.MouseButton2 then
			pcall(function() PlacementPreview.cancel() end)
		end
	end))

	-- Bind to server "Spawned" ack; ALWAYS connects even if the RemoteEvent appears late.
	hookSpawnedRemote(function(container: Instance, spawner: Instance)
		-- Fully exit builder and return camera to player follow
		exitBuilderAndRestoreCamera(container, spawner)
	end)

	-- Camera target
	originPart = originPart or (function()
		local folder = Workspace:FindFirstChild(CREATOR_FOLDER)
		return folder and folder:FindFirstChild(ORIGIN_NAME, true)
	end)()
	if not (originPart and originPart:IsA("BasePart")) then
		originPart = getOriginPart(10)
	end
	if not originPart then
		warn("[CarCreatorLogic] No origin BasePart found at Workspace.", CREATOR_FOLDER, "/", ORIGIN_NAME)
		return
	end
	center = originPart.Position

	local cam = ensureScriptableCamera()
	local seedPos = polarToWorld(START_YAW_DEG, START_PITCH_DEG, ORBIT_START_DIST, center)
	cam.CFrame = CFrame.lookAt(seedPos, center)

	-- Render loop
	addConn(RunService.RenderStepped:Connect(function()
		applyCamera()
	end))

	-- Desktop + Touch inputs (camera orbit + pinch zoom)
	addConn(UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		if UserInputService:GetFocusedTextBox() then return end

		if input.UserInputType == Enum.UserInputType.MouseButton3 then
			lastMousePos = Vector2.new(input.Position.X, input.Position.Y)
			draggingMMB = true
		elseif input.UserInputType == Enum.UserInputType.Touch then
			activeTouches[input] = Vector2.new(input.Position.X, input.Position.Y)
			if not pinchStartDist then
				local pts = {}
				for _, v in pairs(activeTouches) do table.insert(pts, v) end
				if #pts >= 2 then
					pinchStartDist = (pts[1] - pts[2]).Magnitude
					pinchStartZoom = distTarget
				end
			end
		end
	end))

	addConn(UserInputService.InputChanged:Connect(function(input, gpe)
		if gpe then return end

		if input.UserInputType == Enum.UserInputType.MouseMovement then
			if draggingMMB then
				local pos = Vector2.new(input.Position.X, input.Position.Y)
				local delta = pos - (lastMousePos or pos)
				lastMousePos = pos
				yawTargetDeg   = (yawTargetDeg - delta.X * MOUSE_SENS_YAW)
				pitchTargetDeg = clamp(pitchTargetDeg - delta.Y * MOUSE_SENS_PITCH, MIN_PITCH_DEG, MAX_PITCH_DEG)
			end
		elseif input.UserInputType == Enum.UserInputType.MouseWheel then
			local delta = math.sign(input.Position.Z)
			if delta ~= 0 then
				if delta > 0 then
					distTarget = clamp(distTarget * (1 - WHEEL_ZOOM_STEP), ORBIT_MIN_DIST, ORBIT_MAX_DIST)
				else
					distTarget = clamp(distTarget * (1 + WHEEL_ZOOM_STEP), ORBIT_MIN_DIST, ORBIT_MAX_DIST)
				end
			end
		elseif input.UserInputType == Enum.UserInputType.Touch then
			if activeTouches[input] then
				activeTouches[input] = Vector2.new(input.Position.X, input.Position.Y)
			end
			local pts = {}
			for _, v in pairs(activeTouches) do table.insert(pts, v) end
			if #pts == 1 then
				local only = pts[1]
				if not lastMousePos then lastMousePos = only end
				local delta = only - lastMousePos
				lastMousePos = only
				yawTargetDeg   = (yawTargetDeg - delta.X * TOUCH_SENS_YAW)
				pitchTargetDeg = clamp(pitchTargetDeg - delta.Y * TOUCH_SENS_PITCH, MIN_PITCH_DEG, MAX_PITCH_DEG)
			elseif #pts >= 2 then
				if pinchStartDist and pinchStartZoom then
					local d = (pts[1] - pts[2]).Magnitude
					local ratio = pinchStartDist / math.max(1, d)
					distTarget = clamp(pinchStartZoom * ratio, ORBIT_MIN_DIST, ORBIT_MAX_DIST)
				end
			end
		end
	end))

	addConn(UserInputService.InputEnded:Connect(function(input, gpe)
		if input.UserInputType == Enum.UserInputType.MouseButton3 then
			draggingMMB = false
			lastMousePos = nil
		elseif input.UserInputType == Enum.UserInputType.Touch then
			activeTouches[input] = nil
			local count = 0; for _ in pairs(activeTouches) do count += 1 end
			if count < 2 then
				pinchStartDist = nil
				pinchStartZoom = nil
			end
			lastMousePos = nil
		end
	end))
end

function CarCreatorLogic.stop()
	_running = false
	-- shut down sub-systems first so they stop adding connections
	pcall(function() TransformHandles.shutdown() end)
	pcall(function() SelectController.shutdown() end)
	pcall(function() PlacementPreview.cancel() end)
	-- then disconnect everything (render loop, inputs, etc.)
	cleanup()
end

return CarCreatorLogic
