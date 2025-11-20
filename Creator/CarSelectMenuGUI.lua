-- CSMLogic.module.lua
local Players    = game:GetService("Players")
local Lighting   = game:GetService("Lighting")
local Workspace  = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local CSMLogic = {}

-- === CONFIG ===
local PLAY_GUI_NAME        = "Play"
local CAR_CREATOR_GUI_NAME = "CarCreator"
local BLUR_NAME            = "MainMenuBlur"
local CAR_CREATOR_FOLDER   = "Car Creator"
local ORIGIN_PART_NAME     = "origin"
local CREATE_CAM_DISTANCE  = 32
local CREATE_CAM_HEIGHT    = 12
local CREATE_CAM_YAW_DEG   = 35

-- Storage panel motion (scale-based so it’s responsive)
local STORAGE_START_POS = UDim2.new(0.714, 0, 0.5, 0)
local STORAGE_OPEN_POS  = UDim2.new(-0.003, 0, 0.5, 0)
local STORAGE_TWEEN_TIME = 0.35
local STORAGE_TWEEN_STYLE = Enum.EasingStyle.Quad
local STORAGE_TWEEN_DIR   = Enum.EasingDirection.Out

-- === UI refs ===
local UI   = script.Parent
local CSM  = UI:WaitForChild("CarSelectMenu")
local CStM = UI:WaitForChild("CarStorageMenu")

-- SelectMenu
local Exit        = CSM:WaitForChild("CloseButton")
local ExitFrame   = Exit:WaitForChild("TopFrame")
local ExitLabel   = ExitFrame:WaitForChild("TextLabel") -- LangKey: Exit

local Cars        = CSM:WaitForChild("Cars")
local CreateNew   = Cars:WaitForChild("CreateNew")
local CreateButton = CreateNew:WaitForChild("GreenButton")
local Stored      = Cars:WaitForChild("Stored")

local StoreButton = Stored:WaitForChild("StoreButton")
local StoreFrame  = StoreButton:WaitForChild("TopFrame")
local StoreLabel  = StoreFrame:WaitForChild("TextLabel") -- LangKey: >Storage

-- Storage menu
local StorageContainer = CStM:WaitForChild("StorageContainer")
local CStMSink         = CStM:WaitForChild("Sink")
local CStmBtn          = StorageContainer:WaitForChild("ImageButton")
local ContentFrame     = StorageContainer:WaitForChild("Content")
local ContentScroll    = ContentFrame:WaitForChild("ScrollingFrame")
local Template         = ContentScroll:WaitForChild("Template")
local TemplateContent  = Template:WaitForChild("Content")
local TemplateVP       = TemplateContent:WaitForChild("ViewportFrame")
local TemplateName     = TemplateContent:WaitForChild("CarName")
local TemplateEdit     = TemplateContent:WaitForChild("SwapButton") -- LangKey: Edit

-- === internals ===
local _maid = {}
local _storageOpen = false

local function addConn(conn) table.insert(_maid, conn); return conn end
local function cleanup()
	for i = #_maid, 1, -1 do
		local c = _maid[i]; _maid[i] = nil
		pcall(function()
			if typeof(c) == "RBXScriptConnection" then c:Disconnect()
			elseif typeof(c) == "function" then c() end
		end)
	end
end

local function getPlayerGui()
	local p = Players.LocalPlayer
	return p and p:FindFirstChildOfClass("PlayerGui")
end

local function setLangKey(obj, key)
	if obj and key then pcall(function() obj:SetAttribute("LangKey", key) end) end
end

-- ===== Cameras =====
local function ensureCurrentCamera(opts)
	opts = opts or {}
	local forceNew = opts.forceNew == true
	if not forceNew then
		local cam = Workspace.CurrentCamera
		if cam then return cam end
	end
	local newCam = Instance.new("Camera")
	newCam.Name = opts.name or "UICamera"
	newCam.Parent = Workspace
	Workspace.CurrentCamera = newCam
	return newCam
end

local function waitForCreatorOrigin(timeout)
	local t0 = os.clock()
	timeout = timeout or 10
	local function findNow()
		local container = Workspace:FindFirstChild(CAR_CREATOR_FOLDER)
		if not container then return nil end
		local p = container:FindFirstChild(ORIGIN_PART_NAME, true)
		return (p and p:IsA("BasePart")) and p or nil
	end
	local originPart = findNow()
	while not originPart and (os.clock() - t0) <= timeout do
		RunService.Heartbeat:Wait()
		originPart = findNow()
	end
	return originPart
end

local function attachCreateCamera()
	local cam = ensureCurrentCamera({ forceNew = true, name = "CarCreatorCamera" })
	cam.CameraType = Enum.CameraType.Scriptable
	cam.CameraSubject = nil

	local originPart = waitForCreatorOrigin(10)
	if not originPart then
		warn(("[CSMLogic] Could not find '%s' inside Workspace.%s in time."):format(ORIGIN_PART_NAME, CAR_CREATOR_FOLDER))
		return
	end

	local center = originPart.Position
	local yaw = math.rad(CREATE_CAM_YAW_DEG)
	local pos = Vector3.new(
		center.X + math.cos(yaw) * CREATE_CAM_DISTANCE,
		center.Y + CREATE_CAM_HEIGHT,
		center.Z + math.sin(yaw) * CREATE_CAM_DISTANCE
	)

	Workspace.CurrentCamera = cam
	cam.CFrame = CFrame.lookAt(pos, center)
end

-- ===== Storage panel motion =====
local _activeTween

local function killTween()
	if _activeTween then
		_activeTween:Cancel()
		_activeTween = nil
	end
end

local function openStorage()
	_storageOpen = true
	StorageContainer.Visible = true
	CStMSink.Visible = true

	killTween()
	_activeTween = TweenService:Create(
		StorageContainer,
		TweenInfo.new(STORAGE_TWEEN_TIME, STORAGE_TWEEN_STYLE, STORAGE_TWEEN_DIR),
		{ Position = STORAGE_OPEN_POS }
	)
	_activeTween:Play()
end

local function closeStorage()
	_storageOpen = false
	killTween()
	_activeTween = TweenService:Create(
		StorageContainer,
		TweenInfo.new(STORAGE_TWEEN_TIME, STORAGE_TWEEN_STYLE, STORAGE_TWEEN_DIR),
		{ Position = STORAGE_START_POS }
	)
	_activeTween:Play()
	_activeTween.Completed:Connect(function()
		CStMSink.Visible = false
	end)
end

local function toggleStorage()
	if _storageOpen then closeStorage() else openStorage() end
end

-- ===== Play resume/stop =====
local function setBlurEnabled(on)
	local blur = Lighting:FindFirstChild(BLUR_NAME)
	if blur and blur:IsA("BlurEffect") then blur.Enabled = on and true or false end
end

local function setPlaySinkVisible(visible)
	local pg = getPlayerGui(); if not pg then return end
	local playGui = pg:FindFirstChild(PLAY_GUI_NAME); if not playGui then return end
	local sink = playGui:FindFirstChild("Sink", true)
	if sink and sink:IsA("GuiObject") then sink.Visible = visible and true or false end
end

local function resumePlayMenu()
	local pg = getPlayerGui(); if not pg then return end
	local playGui = pg:FindFirstChild(PLAY_GUI_NAME)
	if not (playGui and playGui:IsA("ScreenGui")) then return end
	playGui.Enabled = true
	local sink = playGui:FindFirstChild("Sink", true); if sink and sink:IsA("GuiObject") then sink.Visible = true end
	local frame = playGui:FindFirstChild("Frame", true); if frame and frame:IsA("GuiObject") then frame.Visible = true end
	setBlurEnabled(true)
	local playLogicModule = playGui:FindFirstChild("PlayLogic")
	if playLogicModule and playLogicModule:IsA("ModuleScript") then
		local ok, mod = pcall(require, playLogicModule)
		if ok and type(mod) == "table" and typeof(mod.start) == "function" then pcall(mod.start) end
	end
end

local function stopPlayOrbit()
	local pg = getPlayerGui(); if not pg then return end
	local playGui = pg:FindFirstChild(PLAY_GUI_NAME); if not playGui then return end
	local playLogic = playGui:FindFirstChild("PlayLogic")
	if playLogic and playLogic:IsA("ModuleScript") then
		local ok, mod = pcall(require, playLogic)
		if ok and type(mod) == "table" and typeof(mod.stop) == "function" then pcall(mod.stop) end
	end
end

-- ===== Visibility boot =====
local function setInitialVisibility()
	CSM.Visible = true
	CStM.Visible = true -- visible so tab/button is clickable
	StorageContainer.AnchorPoint = Vector2.new(0, 0.5) -- align with given scale Y=0.5
	StorageContainer.Position = STORAGE_START_POS
	CStMSink.Visible = false

	CreateNew.Visible = true
	Stored.Visible    = false
	StoreButton.Visible = false
end

-- ===== Public API =====
function CSMLogic.start()
	-- LangKeys
	setLangKey(ExitLabel,    "Exit")
	setLangKey(StoreLabel,   ">Storage")
	setLangKey(TemplateEdit, "Edit")

	setInitialVisibility()

	-- Exit: disable this UI, restore Play; also make sure storage panel is closed
	addConn(Exit.Activated:Connect(function()
		closeStorage()
		UI.Enabled = false
		resumePlayMenu()
	end))

	-- Create New: kill Play orbit, hide VFX, swap UIs, attach creator cam; also close storage if open
	local _creating = false

	addConn(CreateButton.Activated:Connect(function()
		if _creating then return end
		_creating = true

		closeStorage()
		stopPlayOrbit()
		setBlurEnabled(false)
		setPlaySinkVisible(false)
		enableGuiByName(PLAY_GUI_NAME, false)

		UI.Enabled = false
		enableGuiByName(CAR_CREATOR_GUI_NAME, true)

		-- start CarCreator logic now
		local pg = getPlayerGui()
		local cc = pg and pg:FindFirstChild(CAR_CREATOR_GUI_NAME)
		if cc and cc:FindFirstChild("Logic") then
			local ok, mod = pcall(require, cc.Logic)
			if ok and mod and typeof(mod.start) == "function" then
				pcall(mod.start)
			end
		end

		attachCreateCamera()
		_creating = false
	end))

	-- Storage tab toggle
	addConn(CStmBtn.Activated:Connect(toggleStorage))

	-- Allow clicking the sink to close the panel
	if CStMSink:IsA("GuiButton") then
		addConn(CStMSink.Activated:Connect(function() if _storageOpen then closeStorage() end end))
	else
		addConn(CStMSink.InputBegan:Connect(function(input)
			if _storageOpen and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
				closeStorage()
			end
		end))
	end
end

function CSMLogic.stop()
	cleanup()
end

-- small helper used above
function enableGuiByName(name, enabled)
	local pg = getPlayerGui(); if not pg then return end
	local sg = pg:FindFirstChild(name)
	if sg and sg:IsA("ScreenGui") then sg.Enabled = enabled and true or false end
end

return CSMLogic
