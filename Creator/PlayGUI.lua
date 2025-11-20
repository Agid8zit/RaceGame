-- PlayLogic.module.lua
-- Main menu: orbit camera around Workspace.CameraMain, show blur + sepia, set LangKey, Play → CarSelectMenu.

local Players        = game:GetService("Players")
local RunService     = game:GetService("RunService")
local TweenService   = game:GetService("TweenService")
local Lighting       = game:GetService("Lighting")
local Workspace      = game:GetService("Workspace")

local PlayLogic = {}

-- === CONFIG ===
local CAMERA_ORBIT_RADIUS  = 120
local CAMERA_PITCH_DEG     = 45
local CAMERA_Y_OFFSET      = 6
local ORBIT_DEG_PER_SEC    = 10
local CAR_SELECT_GUI_NAME  = "CarSelectMenu"
local CAMERA_PART_NAME     = "CameraMain"      -- searched case-insensitively among all descendants
local BLUR_NAME            = "MainMenuBlur"
local TARGET_WAIT_SECS     = 30                -- how long to wait for CameraMain before giving up (client time)

-- === INTERNAL STATE ===
local _maid = {}
local _running = false
local _angle = 0
local _origCamType
local _origCFrame

-- === UI refs (ModuleScript is under MainMenu ScreenGui) ===
local UI        = script.Parent
local UI_Sink   = UI:WaitForChild("Sink")
local Frame     = UI:WaitForChild("Frame")
local PlayButton= Frame:WaitForChild("PlayButton")
local TF        = PlayButton:WaitForChild("TopFrame")
local TextLabel = TF:WaitForChild("TextLabel")

-- ========== utils ==========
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
	local player = Players.LocalPlayer
	return player and player:FindFirstChildOfClass("PlayerGui")
end

local function normalize(s) return string.lower(string.gsub(s, "^%s*(.-)%s*$", "%1")) end

local function coalesceTarget(inst)
	if not inst then return nil end
	if inst:IsA("BasePart") then return inst end
	if inst:IsA("Model") then
		if inst.PrimaryPart then return inst.PrimaryPart end
		return inst:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

-- Case-insensitive search among descendants
local function findTargetNow(name)
	local needle = normalize(name)
	for _, d in ipairs(Workspace:GetDescendants()) do
		if normalize(d.Name) == needle then
			return coalesceTarget(d)
		end
	end
	return nil
end

-- Waits (up to timeoutSec) for a descendant named `name` to exist (case-insensitive)
local function waitForTarget(name, timeoutSec)
	local t0 = os.clock()
	local target = findTargetNow(name)
	if target then return target end

	local done = false
	local found
	local conn
	conn = Workspace.DescendantAdded:Connect(function(d)
		if done then return end
		if normalize(d.Name) == normalize(name) then
			found = coalesceTarget(d)
			if found then
				done = true
			end
		end
	end)

	while not done do
		if timeoutSec and (os.clock() - t0) >= timeoutSec then break end
		RunService.Heartbeat:Wait()
		-- Also poll occasionally in case we missed the event due to ancestry changes
		found = found or findTargetNow(name)
		if found then
			done = true
		end
	end

	if conn then conn:Disconnect() end
	return found
end

local function getOrCreateCurrentCamera()
	local cam = Workspace.CurrentCamera
	if cam then return cam end
	local newCam = Instance.new("Camera")
	newCam.Name = "MainMenuCamera"
	newCam.Parent = Workspace
	Workspace.CurrentCamera = newCam
	return newCam
end

-- ========== Public API ==========
function PlayLogic.start()
	if _running then return end
	_running = true

	-- 1) Localization
	pcall(function() TextLabel:SetAttribute("LangKey", "Play") end)

	-- 2) Show sepia + frame
	UI_Sink.Visible = true
	Frame.Visible = true

	-- 3) Enable blur
	do
		local blur = Lighting:FindFirstChild(BLUR_NAME)
		if blur and blur:IsA("BlurEffect") then
			blur.Enabled = true
		end
	end

	-- 4) Prep camera and wait for target if needed
	local cam = getOrCreateCurrentCamera()
	_origCamType = cam.CameraType
	_origCFrame  = cam.CFrame
	cam.CameraType = Enum.CameraType.Scriptable

	local camTarget = waitForTarget(CAMERA_PART_NAME, TARGET_WAIT_SECS)
	if not camTarget then
		warn(("[PlayLogic] Timed out waiting (%ds) for '%s' under Workspace."):format(TARGET_WAIT_SECS, CAMERA_PART_NAME))
	else
		-- Orbit math with pitch
		local pitchRad = math.rad(CAMERA_PITCH_DEG)
		local horizR   = CAMERA_ORBIT_RADIUS * math.cos(pitchRad)
		local height   = CAMERA_Y_OFFSET + CAMERA_ORBIT_RADIUS * math.sin(pitchRad)

		local function setCameraAtAngle(a)
			local center = camTarget.Position
			local theta  = math.rad(a)
			local pos = Vector3.new(
				center.X + math.cos(theta) * horizR,
				center.Y + height,
				center.Z + math.sin(theta) * horizR
			)
			cam.CFrame = CFrame.lookAt(pos, center + Vector3.new(0, CAMERA_Y_OFFSET, 0))
		end

		_angle = 0
		setCameraAtAngle(_angle)

		addConn(RunService.RenderStepped:Connect(function(dt)
			_angle += ORBIT_DEG_PER_SEC * dt
			setCameraAtAngle(_angle)
		end))
	end

	-- 5) Play → hide Frame, enable CarSelectMenu
	addConn(PlayButton.Activated:Connect(function()
		Frame.Visible = false

		local pg = getPlayerGui()
		if pg then
			local csm = pg:FindFirstChild(CAR_SELECT_GUI_NAME)
			if csm and csm:IsA("ScreenGui") then
				csm.Enabled = true
			else
				warn(("[PlayLogic] Could not find ScreenGui '%s' in PlayerGui"):format(CAR_SELECT_GUI_NAME))
			end
		end

		-- Uncomment if you want to drop the VFX on click:
		-- UI_Sink.Visible = false
		-- local blur = Lighting:FindFirstChild(BLUR_NAME); if blur then blur.Enabled = false end
	end))

	-- Cleanup if UI is removed
	addConn(UI.AncestryChanged:Connect(function(_, parent)
		if not parent then PlayLogic.stop() end
	end))
end

function PlayLogic.stop()
	if not _running then return end
	_running = false
	cleanup()

	local cam = Workspace.CurrentCamera
	if cam then
		if _origCamType then cam.CameraType = _origCamType end
		if _origCFrame then cam.CFrame = _origCFrame end
	end
end

return PlayLogic
