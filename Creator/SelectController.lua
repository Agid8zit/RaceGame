--!strict
-- ReplicatedStorage/Scripts/CarCreator/Core/SelectController.lua
-- Click/tap selection with SelectionBox highlight (PC + Mobile), using a strict whitelist.
-- Enhanced: chassis-follow with short retry (handles spawn timing), programmatic selection.

local Workspace         = game:GetService("Workspace")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")

local SelectController = {}

-- ===== Config ================================================================
local CREATOR_FOLDER = "Car Creator" -- root we care about; change via init(opts)

-- Names that should never be selectable anywhere in the ancestry under root
local EXCLUDED_NAMES = {
	CreateACarWorkspace = true,
	CCBaseplate        = true,
	origin             = true,
}

-- ===== State =================================================================
local _enabled = false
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

local _selection: Instance? = nil
local _selBox: SelectionBox? = nil

-- Dynamic whitelist of selectable parts
local _wlParts: {Instance} = {}          -- array for RaycastParams whitelist
local _wlSet: {[Instance]: boolean} = {} -- quick contains

-- Root we watch for changes
local _root: Instance? = nil

-- Optional: provider that returns gizmo instances to ignore (e.g., TransformHandles.getRaycastIgnore)
local _getIgnore: (() -> {Instance})? = nil
local _ignoreSet: {[Instance]: boolean} = {} -- cached set of instances to ignore

-- Chassis helpers (optional; provided by caller)
local _isChassisModel: ((Instance) -> boolean)? = nil
local _getCurrentChassis: (() -> Instance?)? = nil

local _selConnAncestry: RBXScriptConnection? = nil
local _selConnDestroy: RBXScriptConnection? = nil
local _debug = false -- set true if you want prints

-- ===== Utils =================================================================
local function getCreatorFolder(): Instance?
	return Workspace:FindFirstChild(CREATOR_FOLDER)
end

local function makeSelectionBox(): SelectionBox
	if _selBox and _selBox.Parent then return _selBox end
	local sb = Instance.new("SelectionBox")
	sb.Name = "CarCreatorSelectionBox"
	sb.LineThickness = 0.04
	sb.SurfaceTransparency = 1 -- outline only
	sb.Color3 = Color3.fromRGB(255, 230, 120)
	sb.Adornee = nil
	sb.Parent = Workspace
	_selBox = sb
	return sb
end

local function clearSelection()
	_selection = nil
	if _selBox then _selBox.Adornee = nil end
end

local function topModelUnderRoot(hit: Instance, root: Instance): Instance
	-- Find highest ancestor within 'root' that is a Model containing 'hit'
	local cur: Instance? = hit
	local highest: Instance = hit
	while cur and cur ~= root do
		if cur:IsA("Model") then highest = cur end
		cur = cur.Parent
	end
	return highest
end

local function getCursorRay()
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local p = UserInputService:GetMouseLocation()
	return cam:ViewportPointToRay(p.X, p.Y)
end

-- ===== Whitelist building / maintenance ======================================
local function isExcludedByName(inst: Instance): boolean
	return EXCLUDED_NAMES[inst.Name] == true
end

local function isHelperOrIgnored(inst: Instance): boolean
	-- True if inst is (or is descendant of) any ignored instance (gizmo, etc.)
	if next(_ignoreSet) == nil then return false end
	local cur: Instance? = inst
	while cur do
		if _ignoreSet[cur] then return true end
		cur = cur.Parent
	end
	return false
end

local function isSelectable(inst: Instance): boolean
	if not _root then return false end
	if not inst:IsA("BasePart") then return false end
	if not inst:IsDescendantOf(_root) then return false end

	-- Reject helpers by name anywhere up the chain
	local cur: Instance? = inst
	while cur and cur ~= _root do
		if isExcludedByName(cur) then return false end
		cur = cur.Parent
	end

	-- Reject gizmo/ignored trees
	if isHelperOrIgnored(inst) then return false end

	-- Optional per-item opt-out via attribute: Selectable=false
	local ok, selectableAttr = pcall(function() return inst:GetAttribute("Selectable") end)
	if ok and selectableAttr == false then return false end

	return true
end

local function addToWhitelist(p: BasePart)
	if _wlSet[p] then return end
	if not isSelectable(p) then return end
	_wlSet[p] = true
	table.insert(_wlParts, p)
end

local function removeFromWhitelist(inst: Instance)
	if not _wlSet[inst] then return end
	_wlSet[inst] = nil
	for i = #_wlParts, 1, -1 do
		if _wlParts[i] == inst then table.remove(_wlParts, i) end
	end
end

local function rebuildWhitelist()
	_wlParts = {}
	_wlSet = {}
	if not _root then return end
	for _, d in ipairs(_root:GetDescendants()) do
		if d:IsA("BasePart") then addToWhitelist(d) end
	end
end

local function startWatchingRoot()
	_root = getCreatorFolder()
	if not _root then return end

	rebuildWhitelist()

	table.insert(_maid, _root.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") then addToWhitelist(d) end
	end))
	table.insert(_maid, _root.DescendantRemoving:Connect(function(d)
		removeFromWhitelist(d)
	end))
end

-- ===== Raycast (Whitelist only) ==============================================
local function raycastUnderCreator(): RaycastResult?
	local cam = Workspace.CurrentCamera
	if not cam or not _root then return nil end
	if #_wlParts == 0 then return nil end

	local p = UserInputService:GetMouseLocation()
	local ray = cam:ViewportPointToRay(p.X, p.Y)

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Whitelist
	params.FilterDescendantsInstances = _wlParts
	params.IgnoreWater = true

	return Workspace:Raycast(ray.Origin, ray.Direction.Unit * 1000, params)
end

-- ===== Selection driver ======================================================

local function _watchSelection(target: Instance?)
	if _selConnAncestry then _selConnAncestry:Disconnect(); _selConnAncestry = nil end
	if _selConnDestroy then _selConnDestroy:Disconnect(); _selConnDestroy = nil end
	if not target then return end

	_selConnAncestry = target.AncestryChanged:Connect(function(_, newParent)
		if newParent == nil then
			if _debug then print("[SelectController] Selected instance removed; attempting chassis follow") end
			SelectController.onChassisChanged(nil)
		end
	end)
	if target.Destroying then
		_selConnDestroy = target.Destroying:Connect(function()
			if _debug then print("[SelectController] Selected instance destroying; attempting chassis follow") end
			SelectController.onChassisChanged(nil)
		end)
	end
end

local function setSelection(inst: Instance)
	_selection = inst
	local sb = makeSelectionBox()
	sb.Adornee = inst
	_watchSelection(inst) -- NEW
end

local function handlePointerSelect()
	local creator = _root or getCreatorFolder()
	if not creator then clearSelection(); return end

	local res = raycastUnderCreator()
	if not res or not res.Instance then
		-- Clicked empty space → clear
		clearSelection()
		return
	end

	local hit = res.Instance
	if not hit:IsDescendantOf(creator) then
		clearSelection()
		return
	end

	-- Prefer top-most Model under the root; fall back to the BasePart
	local pick = topModelUnderRoot(hit, creator)
	setSelection(pick)
end

-- ===== Chassis-follow helpers ===============================================
-- Default heuristic: treat as chassis if model/part or its ancestors (to root)
-- have PartCategory == "Chassis" OR Category == "Chassis". Also checks PrimaryPart.
local function defaultIsChassis(inst: Instance): boolean
	local root = getCreatorFolder()
	if not root then return false end

	local function hasChassisAttrs(node: Instance?): boolean
		if not node then return false end
		local ok1, v1 = pcall(function() return node:GetAttribute("PartCategory") end)
		local ok2, v2 = pcall(function() return node:GetAttribute("Category") end)
		if (ok1 and v1 == "Chassis") or (ok2 and v2 == "Chassis") then
			return true
		end
		if node:IsA("Model") and node.PrimaryPart then
			local ok3, v3 = pcall(function() return node.PrimaryPart:GetAttribute("PartCategory") end)
			local ok4, v4 = pcall(function() return node.PrimaryPart:GetAttribute("Category") end)
			if (ok3 and v3 == "Chassis") or (ok4 and v4 == "Chassis") then
				return true
			end
		end
		return false
	end

	local cur: Instance? = inst
	while cur and cur ~= root do
		if hasChassisAttrs(cur) then return true end
		cur = cur.Parent
	end
	return false
end

local function fallbackFindCurrentChassis(): Instance?
	local root = getCreatorFolder()
	if not root then return nil end
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("Model") or d:IsA("BasePart") then
			if defaultIsChassis(d) then
				return d:IsA("Model") and d or topModelUnderRoot(d, root)
			end
		end
	end
	return nil
end

-- ===== Public API ============================================================
export type InitOpts = {
	rootFolderName: string?,                 -- override "Car Creator"
	getRaycastIgnore: (() -> {Instance})?,   -- e.g., TransformHandles.getRaycastIgnore
	color: Color3?,                          -- selection color
	lineThickness: number?,                  -- outline thickness
	isChassisModel: ((Instance) -> boolean)?,-- override chassis predicate
	getCurrentChassis: (() -> Instance?)?,   -- provider returning current chassis model
}

function SelectController.init(opts: InitOpts?)
	if opts then
		if opts.rootFolderName and opts.rootFolderName ~= "" then
			CREATOR_FOLDER = opts.rootFolderName
		end
		_getIgnore = opts.getRaycastIgnore
		_isChassisModel = opts.isChassisModel
		_getCurrentChassis = opts.getCurrentChassis
	end

	-- Seed ignore set from provider (if any)
	_ignoreSet = {}
	if _getIgnore then
		for _, inst in ipairs(_getIgnore()) do _ignoreSet[inst] = true end
	end

	local sb = makeSelectionBox()
	if opts and opts.color then sb.Color3 = opts.color end
	if opts and opts.lineThickness then sb.LineThickness = opts.lineThickness end

	if _enabled then return end
	_enabled = true

	startWatchingRoot()
	
	do
		local root = Workspace:FindFirstChild("Car Creator")
		if root then
			addConn(root.DescendantAdded:Connect(function(d: Instance)
				-- fast filter
				if (not d:IsA("Model")) and (not d:IsA("BasePart")) then return end
				-- chassis tag on the instance or its PrimaryPart
				local isChassis =
					(d:GetAttribute("PartCategory") == "Chassis") or
					(d:GetAttribute("Category") == "Chassis") or
					(d:IsA("Model") and d.PrimaryPart and (
						d.PrimaryPart:GetAttribute("PartCategory") == "Chassis" or
						d.PrimaryPart:GetAttribute("Category") == "Chassis"
						))

				if not isChassis then return end

				-- only retarget if the user currently has a chassis selected;
				-- our onChassisChanged() already checks that + resolves top model
				SelectController.onChassisChanged(d)
			end))
		end
	end

	addConn(UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			handlePointerSelect()
		end
	end))
end

function SelectController.refreshIgnore()
	_ignoreSet = {}
	if _getIgnore then
		for _, inst in ipairs(_getIgnore()) do _ignoreSet[inst] = true end
	end
	rebuildWhitelist()
end

function SelectController.shutdown()
	_enabled = false
	cleanup()
	clearSelection()
	if _selBox then _selBox:Destroy() end
	_selBox = nil
	_wlParts = {}
	_wlSet = {}
	_root = nil
end

function SelectController.getSelection(): Instance?
	return _selection
end

function SelectController.clear()
	clearSelection()
end

function SelectController.setColor(c: Color3)
	local sb = makeSelectionBox()
	sb.Color3 = c
end

function SelectController.setThickness(t: number)
	local sb = makeSelectionBox()
	sb.LineThickness = t
end

-- Programmatic selection. If you pass a descendant part, the top model is selected.
function SelectController.setSelectionInstance(inst: Instance?)
	if not inst then
		clearSelection()
		return
	end
	local creator = getCreatorFolder()
	if not creator then return end
	local pick = topModelUnderRoot(inst, creator)
	setSelection(pick)
end

-- Notify that the chassis has changed. If the current selection is a chassis,
-- the SelectionBox will move to the new chassis model. Includes a short retry
-- window to handle spawn timing (e.g., model appears a few frames later).
function SelectController.onChassisChanged(newChassisModel: Instance?)
	local sel = _selection
	if sel == nil then return end

	-- Assert non-nil predicate type for strict mode
	local pred = (_isChassisModel or defaultIsChassis) :: (Instance) -> boolean
	if not pred(sel) then return end

	-- Prefer explicit new model
	if newChassisModel ~= nil then
		SelectController.setSelectionInstance(newChassisModel :: Instance)
		return
	end

	-- Use provider or fallback finder
	local function resolve(): Instance?
		if _getCurrentChassis ~= nil then
			local ok, got = pcall(function()
				return (_getCurrentChassis :: () -> Instance?)()
			end)
			if ok then
				return (got :: Instance?)
			end
		end
		return fallbackFindCurrentChassis()
	end

	-- Try immediately
	local inst = resolve()
	if inst ~= nil then
		SelectController.setSelectionInstance(inst)
		return
	end

	-- Retry briefly across a few frames (fast, non-blocking)
	task.spawn(function()
		for _ = 1, 30 do -- ~0.5s at 60Hz
			RunService.Heartbeat:Wait()
			local later = resolve()
			if later ~= nil then
				SelectController.setSelectionInstance(later)
				return
			end
		end
	end)
end

return SelectController
