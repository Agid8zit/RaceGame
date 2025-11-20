--!strict
-- Server-only module: per-player undo/redo for Car Creator actions.
-- v0 (place-only); scaffolding included for translate/rotate/scale.

local Players            = game:GetService("Players")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local HttpService        = game:GetService("HttpService")

-- Registry for reconstructing placed assets on redo
local Registry = require(ReplicatedStorage.Scripts.CarCreator.Core.CarAssetRegistry)

-- === Config ================================================================
local CREATOR_FOLDER = "Car Creator"
local MAX_UNDO = 50

-- === Types =================================================================
export type PlaceAction = {
	kind: "Place",
	userId: number,
	slot: string?,
	id: string?,
	parent: Instance?,
	cf: CFrame,
	guid: string,
	inst: Instance?, -- last live instance (nil after undo)
}

export type Action = PlaceAction -- (will expand with Translate/Rotate/Scale)

-- === Module state ===========================================================
local UndoRedo = {}

-- Per-player stacks
local _hist: {[Player]: {undo: {Action}, redo: {Action}}} = {}

-- === Utility ================================================================
local function getCreatorFolder(): Instance
	local folder = workspace:FindFirstChild(CREATOR_FOLDER)
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = CREATOR_FOLDER
		folder.Parent = workspace
	end
	return folder
end

local function ensurePrimaryPart(m: Model)
	if not m.PrimaryPart then
		for _, d in ipairs(m:GetDescendants()) do
			if d:IsA("BasePart") then m.PrimaryPart = d; break end
		end
	end
end

local function getPivotCF(inst: Instance): CFrame
	if inst:IsA("Model") then
		ensurePrimaryPart(inst)
		return inst:GetPivot()
	elseif inst:IsA("BasePart") then
		return inst.CFrame
	else
		-- Fallback: identity
		return CFrame.new()
	end
end

local function markPlacedBy(inst: Instance, player: Player, guid: string)
	local target: Instance = inst
	if inst:IsA("Model") then
		target = inst
	elseif inst:IsA("BasePart") then
		target = inst
	end
	pcall(function()
		target:SetAttribute("CC_PlacedBy", player.UserId)
		target:SetAttribute("CC_ActionGuid", guid)
		target:SetAttribute("CC_ActionKind", "Place")
	end)
end

local function pushUndo(p: Player, action: Action)
	local st = _hist[p]
	if not st then
		st = {undo = {}, redo = {}}
		_hist[p] = st
	end
	table.insert(st.undo, action)
	-- Trim oldest if exceeding cap
	while #st.undo > MAX_UNDO do
		table.remove(st.undo, 1)
	end
	-- Clear redo on new action
	table.clear(st.redo)
end

-- === Core apply/revert for Place ===========================================
local function undoPlace(action: PlaceAction): boolean
	-- If instance still exists, remember its final CF before deletion (so redo reproduces what player actually sees)
	if action.inst and action.inst.Parent then
		action.cf = getPivotCF(action.inst)
		action.inst:Destroy()
		action.inst = nil
		return true
	end
	-- Already gone; treat as success so stacks remain consistent
	return true
end

local function redoPlace(action: PlaceAction): boolean
	if not action.slot or not action.id then return false end

	local src = Registry.get(action.slot, action.id)
	if not src then
		warn(("[UndoRedo] Redo failed; missing asset slot=%s id=%s"):format(tostring(action.slot), tostring(action.id)))
		return false
	end

	local parent = action.parent
	if not parent or not parent.Parent then
		parent = getCreatorFolder()
	end

	local clone = src:Clone()
	if clone:IsA("Model") then
		ensurePrimaryPart(clone)
		clone:PivotTo(action.cf)
	elseif clone:IsA("BasePart") then
		clone.CFrame = action.cf
	end
	-- Ensure common placement defaults; keep collisions per your server placement policy
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = true
		end
	end

	clone.Parent = parent
	-- Re-mark metadata for observability
	local player = Players:GetPlayerByUserId(action.userId)
	if player then
		markPlacedBy(clone, player, action.guid)
	end

	action.inst = clone
	return true
end

-- === Public API =============================================================

function UndoRedo.init()
	-- no-op for now; kept for parity if you want to lazy-init/wire other events later
end

function UndoRedo.resetPlayer(p: Player)
	_hist[p] = {undo = {}, redo = {}}
end

function UndoRedo.recordPlace(p: Player, placedInstance: Instance, slot: string?, id: string?)
	assert(p and placedInstance, "recordPlace requires player and instance")
	local guid = HttpService:GenerateGUID(false)

	local action: PlaceAction = {
		kind = "Place",
		userId = p.UserId,
		slot = slot,
		id = id,
		parent = placedInstance.Parent,
		cf = getPivotCF(placedInstance),
		guid = guid,
		inst = placedInstance,
	}
	-- Tag the instance for audit/debug
	markPlacedBy(placedInstance, p, guid)

	pushUndo(p, action)
end

function UndoRedo.undo(p: Player): boolean
	local st = _hist[p]
	if not st or #st.undo == 0 then return false end
	local action = table.remove(st.undo)
	local ok = false
	if action.kind == "Place" then
		ok = undoPlace(action :: PlaceAction)
	else
		-- Future: translate/rotate/scale handlers
	end
	if ok then table.insert(st.redo, action) end
	return ok
end

function UndoRedo.redo(p: Player): boolean
	local st = _hist[p]
	if not st or #st.redo == 0 then return false end
	local action = table.remove(st.redo)
	local ok = false
	if action.kind == "Place" then
		ok = redoPlace(action :: PlaceAction)
	else
		-- Future: translate/rotate/scale handlers
	end
	if ok then table.insert(st.undo, action) end
	return ok
end

function UndoRedo.counts(p: Player): (number, number)
	local st = _hist[p]
	if not st then return 0, 0 end
	return #st.undo, #st.redo
end

-- Cleanup when players leave
Players.PlayerRemoving:Connect(function(p)
	_hist[p] = nil
end)

return UndoRedo
