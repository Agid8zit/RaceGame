local RunService        = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local Workspace         = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local PlacementPreview  = require(ReplicatedStorage.Scripts.CarCreator.Core.PlacementPreview)

local TransformHandles = {}

-- ===== Configuration =========================================================
local CREATOR_FOLDER  = "Car Creator"
local MOVE_FOLDER_PATH = { "TransformationMarkers", "MoveTools" } -- ReplicatedStorage children

-- Base fallback spacing (used if no target size available)
local ARROW_DIST   = 2.445

-- Proportional spacing controls (scale with target AABB)
local ARROW_DIST_MULT = 0.70   -- fraction of max(target size)
local ARROW_DIST_MIN  = 1.50   -- clamp lower bound
local ARROW_DIST_MAX  = 32.0   -- clamp upper bound
local NUDGE_FACTOR    = 0.0125 -- nudge as fraction of computed distance

-- ===== State =================================================================
local _maid: {any} = {}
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

local _moveUIPersist = false  -- toggled by Move button
local _moveKeyHeld   = false  -- held by "M" key
local _dragging      = false

local _gizmoModel: Model? = nil
local _parts = {} :: { [string]: BasePart } -- by name (ArrowXPos, ArrowXNeg, ...)

local _dragAxis: Vector3? = nil     -- world-space unit axis being dragged
local _dragStartPivot: CFrame? = nil
local _dragPlaneN: Vector3? = nil   -- plane normal for ray-plane intersection
local _dragHit0: Vector3? = nil     -- initial hit on the drag plane

-- External providers
local _getTargetCF: (() -> CFrame?)? = nil           -- where to place gizmo (ghost OR selection)
local _getRaycastIgnore: (() -> {Instance})? = nil   -- extra ignores (optional)
local _getTargetInstance: (() -> Instance?)? = nil   -- actual target instance for size calc (ghost OR selection)

-- ===== Utilities ==============================================================
local function getCreatorFolder() return Workspace:FindFirstChild(CREATOR_FOLDER) end

local function getGhost(): Instance?
	if PlacementPreview and PlacementPreview.getGhost then
		return PlacementPreview.getGhost()
	end
	local folder = getCreatorFolder()
	if not folder then return nil end
	return folder:FindFirstChild("GhostPreview", true)
end

local function ghostPivotCF(): CFrame?
	if PlacementPreview and PlacementPreview.getGhostPivotCF then
		return PlacementPreview.getGhostPivotCF()
	end
	local g = getGhost()
	if not g then return nil end
	if g:IsA("Model") then
		local ok, cf = pcall(function() return g:GetPivot() end)
		return ok and cf or nil
	elseif g:IsA("BasePart") then
		return g.CFrame
	end
	return nil
end

-- Unified target pivot (ghost preferred, else provider)
local function targetPivotCF(): CFrame?
	if _getTargetCF then
		local ok, cf = pcall(_getTargetCF)
		if ok and typeof(cf) == "CFrame" then return cf end
	end
	return ghostPivotCF()
end

-- Prefer external target instance; else fall back to the active ghost
local function getTargetInstance(): Instance?
	if _getTargetInstance then
		local ok, inst = pcall(_getTargetInstance)
		if ok and typeof(inst) == "Instance" then return inst end
	end
	return getGhost()
end

-- AABB size for spacing
local function getAABBSize(inst: Instance): Vector3?
	if not inst then return nil end
	if inst:IsA("Model") then
		local ok, size = pcall(function() return inst:GetExtentsSize() end)
		return ok and size or nil
	elseif inst:IsA("BasePart") then
		return inst.Size
	end
	return nil
end

local function computeArrowDist(): number
	local inst = getTargetInstance()
	if inst then
		local size = getAABBSize(inst)
		if size then
			local maxDim = math.max(size.X, size.Y, size.Z)
			return math.clamp(maxDim * ARROW_DIST_MULT, ARROW_DIST_MIN, ARROW_DIST_MAX)
		end
	end
	return ARROW_DIST
end

-- Public: expose gizmo instances to be ignored by selection raycasts
function TransformHandles.getRaycastIgnore(): {Instance}
	local list: {Instance} = {}
	if _gizmoModel then table.insert(list, _gizmoModel) end
	for _, p in pairs(_parts) do table.insert(list, p) end
	if _getRaycastIgnore then
		for _, inst in ipairs(_getRaycastIgnore()) do
			table.insert(list, inst)
		end
	end
	return list
end

local function roundTo(n: number, g: number): number
	if g <= 0 then return n end
	return math.floor(n / g + 0.5) * g
end

local function getCursorRay(): Ray
	local cam = Workspace.CurrentCamera
	local p = UserInputService:GetMouseLocation()
	local unit = cam:ViewportPointToRay(p.X, p.Y)
	return Ray.new(unit.Origin, unit.Direction)
end

local function intersectRayWithPlane(rayOrigin: Vector3, rayDir: Vector3, planePoint: Vector3, planeNormal: Vector3): Vector3?
	local n = planeNormal.Unit
	local denom = rayDir:Dot(n)
	if math.abs(denom) < 1e-5 then return nil end
	local t = (planePoint - rayOrigin):Dot(n) / denom
	if t < 0 then return nil end
	return rayOrigin + rayDir * t
end

local function ensureMoveGizmo()
	if _gizmoModel and _gizmoModel.Parent then return end
	local folder: Instance = ReplicatedStorage
	for _, name in ipairs(MOVE_FOLDER_PATH) do
		folder = folder:WaitForChild(name)
	end
	local moveSrc = folder :: Folder
	local creator = getCreatorFolder() or Workspace

	local model = Instance.new("Model")
	model.Name = "MoveGizmo"
	model.Parent = creator
	_gizmoModel = model

	local want = { "ArrowXNeg","ArrowXPos","ArrowYNeg","ArrowYPos","ArrowZNeg","ArrowZPos" }
	table.clear(_parts)
	for _, n in ipairs(want) do
		local src = moveSrc:FindFirstChild(n)
		if src and src:IsA("BasePart") then
			local clone = src:Clone()
			clone.Anchored = true
			clone.CanCollide = false
			clone.CanQuery = true
			clone.CanTouch = false
			clone.CastShadow = false
			clone.Transparency = 0
			clone.Name = n
			clone.Parent = model
			_parts[n] = clone
		else
			warn("[TransformHandles] Missing MoveTools arrow:", n)
		end
	end
	model.Archivable = false
end

local function setGizmoVisible(on: boolean)
	if not _gizmoModel then return end
	_gizmoModel.Parent = on and (getCreatorFolder() or Workspace) or nil
end

local function gizmoShouldBeVisible(): boolean
	if _dragging then return true end
	if not (_moveUIPersist or _moveKeyHeld) then return false end
	return targetPivotCF() ~= nil
end

-- Position + orient each arrow relative to target pivot in LOCAL basis.
local function placeArrows()
	if not _gizmoModel then return end
	local pivot = targetPivotCF()
	if not pivot then return end

	local C = pivot.Position
	local R = pivot.RightVector
	local U = pivot.UpVector
	local L = pivot.LookVector

	-- Dynamic spacing + nudge
	local dist  = computeArrowDist()
	local nudge = dist * NUDGE_FACTOR

	local function set(part: BasePart?, axis: Vector3, up: Vector3, d: number, nudgeAlong: Vector3, sign: number)
		if not part then return end
		local pos = C + axis * (d * sign) + nudgeAlong * nudge
		local cf = CFrame.fromMatrix(pos, axis * sign, up)
		part.CFrame = cf
	end

	set(_parts["ArrowXPos"], R, U, dist, L, 1)
	set(_parts["ArrowXNeg"], R, U, dist, L, -1)
	set(_parts["ArrowYPos"], U, R, dist, L, 1)
	set(_parts["ArrowYNeg"], U, R, dist, L, -1)
	set(_parts["ArrowZPos"], L, U, dist, U, 1)
	set(_parts["ArrowZNeg"], L, U, dist, U, -1)
end

-- Whitelist raycast against only the gizmo parts
local function hitArrowFromCursor(): BasePart?
	if not _gizmoModel then return nil end
	local cam = Workspace.CurrentCamera
	if not cam then return nil end

	local ray = getCursorRay()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Whitelist

	local list: {Instance} = {}
	for _, p in pairs(_parts) do table.insert(list, p) end
	params.FilterDescendantsInstances = list
	params.IgnoreWater = true

	local res = Workspace:Raycast(ray.Origin, ray.Direction.Unit * 1000, params)
	return (res and res.Instance and res.Instance:IsA("BasePart")) and (res.Instance :: BasePart) or nil
end

local function axisForArrowName(name: string): (Vector3?, number?)
	local pivot = targetPivotCF()
	if not pivot then return nil, nil end

	local R, U, L = pivot.RightVector, pivot.UpVector, pivot.LookVector
	if name == "ArrowXPos" then return R, 1 end
	if name == "ArrowXNeg" then return R, -1 end
	if name == "ArrowYPos" then return U, 1 end
	if name == "ArrowYNeg" then return U, -1 end
	if name == "ArrowZPos" then return L, 1 end
	if name == "ArrowZNeg" then return L, -1 end
	return nil, nil
end

local function beginDrag(hit: BasePart)
	local axis, sign = axisForArrowName(hit.Name)
	if not axis or not sign then return end
	local pivot = targetPivotCF()
	if not pivot then return end

	-- Choose a drag plane perpendicular to the axis, but as "front-facing" as possible.
	local cam = Workspace.CurrentCamera
	local view = cam and cam.CFrame.LookVector or Vector3.new(0,0,-1)
	local n = (view - axis * view:Dot(axis))
	if n.Magnitude < 1e-3 then
		n = axis:Cross(Vector3.new(0,1,0))
		if n.Magnitude < 1e-3 then n = axis:Cross(Vector3.new(1,0,0)) end
	end
	n = n.Unit

	local ray = getCursorRay()
	local hit0 = intersectRayWithPlane(ray.Origin, ray.Direction, pivot.Position, n)
	if not hit0 then return end

	_dragging = true
	_dragAxis = axis * sign
	_dragPlaneN = n
	_dragStartPivot = pivot
	_dragHit0 = hit0

	-- Pause placement loop while we drag; we'll drive ghost CFrame manually.
	if PlacementPreview and PlacementPreview.setPaused then
		PlacementPreview.setPaused(true)
	end
end

local function updateDrag()
	if not _dragging or not (_dragAxis and _dragPlaneN and _dragStartPivot and _dragHit0) then return end
	local ray = getCursorRay()
	local nowHit = intersectRayWithPlane(ray.Origin, ray.Direction, _dragStartPivot.Position, _dragPlaneN)
	if not nowHit then return end

	local deltaV = nowHit - _dragHit0
	local along  = deltaV:Dot(_dragAxis.Unit) -- signed distance along axis
	local snap   = (PlacementPreview and PlacementPreview.getSnap and PlacementPreview.getSnap()) or 0
	local alongS = (snap > 0) and roundTo(along, snap) or along

	local newPos = _dragStartPivot.Position + _dragAxis.Unit * alongS
	local newCF  = CFrame.fromMatrix(newPos, _dragStartPivot.RightVector, _dragStartPivot.UpVector)

	-- Move placement ghost if active. (Hook here if you also want to move selection.)
	if PlacementPreview and PlacementPreview.setGhostCFrame then
		PlacementPreview.setGhostCFrame(newCF)
	end
end

local function endDrag()
	if not _dragging then return end
	_dragging, _dragAxis, _dragPlaneN, _dragStartPivot, _dragHit0 = false, nil, nil, nil, nil
	if PlacementPreview and PlacementPreview.setPaused then
		PlacementPreview.setPaused(false)
	end
end

-- ===== Public API ============================================================
-- Call once from your scene logic.
-- opts.moveButton         : GuiButton?                     -- persistent toggle
-- opts.getTargetCF        : () -> CFrame?                  -- ghost OR selection pivot
-- opts.getRaycastIgnore   : () -> { Instance }             -- optional extra ignores
-- opts.getTargetInstance  : () -> Instance?                -- ghost OR selection instance (for size)
function TransformHandles.init(opts: {
	moveButton: Instance?,
	getTargetCF: (() -> CFrame?)?,
	getRaycastIgnore: (() -> {Instance})?,
	getTargetInstance: (() -> Instance?)?,
	}?)
	ensureMoveGizmo()
	setGizmoVisible(false)

	if opts then
		_getTargetCF        = opts.getTargetCF or _getTargetCF
		_getRaycastIgnore   = opts.getRaycastIgnore or _getRaycastIgnore
		_getTargetInstance  = opts.getTargetInstance or _getTargetInstance
	end

	-- Follow the target every frame (only when visible)
	addConn(RunService.RenderStepped:Connect(function()
		if gizmoShouldBeVisible() then
			if not _gizmoModel or not _gizmoModel.Parent then setGizmoVisible(true) end
			placeArrows()
		else
			setGizmoVisible(false)
			if _dragging then endDrag() end
		end
	end))

	-- UI button (persistent toggle)
	if opts and opts.moveButton and opts.moveButton:IsA("GuiButton") then
		addConn((opts.moveButton :: GuiButton).Activated:Connect(function()
			_moveUIPersist = not _moveUIPersist
			if not _moveUIPersist and _dragging then endDrag() end
		end))
	end

	-- Pointer / touch select for dragging
	addConn(UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		-- Hold M → temporary show
		if input.KeyCode == Enum.KeyCode.M then
			_moveKeyHeld = true
			return
		end

		if not gizmoShouldBeVisible() then return end

		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local hit = hitArrowFromCursor()
			if hit then beginDrag(hit) end
		end
	end))

	addConn(UserInputService.InputChanged:Connect(function(input, gpe)
		if gpe then return end
		if not _dragging then return end
		if input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch then
			updateDrag()
		end
	end))

	addConn(UserInputService.InputEnded:Connect(function(input, gpe)
		if input.KeyCode == Enum.KeyCode.M then
			_moveKeyHeld = false
		end
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			if _dragging then endDrag() end
		end
	end))
end

function TransformHandles.shutdown()
	endDrag()
	setGizmoVisible(false)
	if _gizmoModel then _gizmoModel:Destroy() end
	_gizmoModel = nil
	_parts = {}
	cleanup()
end

-- Placeholders for rotation/scale toggles so callers can be consistent.
function TransformHandles.setRotateKeyHeld(_on: boolean) end
function TransformHandles.setScaleKeyHeld(_on: boolean)  end

return TransformHandles
