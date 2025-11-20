-- CarCreatorPlacementServer.server.lua  (Script, ServerScriptService)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local CREATOR_FOLDER = "Car Creator"
local HOLDER_NAMES = { "HolderChasis", "HolderChassis" }

local Registry = require(ReplicatedStorage.Scripts.CarCreator.Core.CarAssetRegistry)

-- ---- Ensure RemoteEvent exists --------------------------------------------
local function getOrCreateFolder(parent: Instance, name: string): Instance
	local f = parent:FindFirstChild(name)
	if not f then
		f = Instance.new("Folder")
		f.Name = name
		f.Parent = parent
	end
	return f
end

local function getOrCreateRemote(): RemoteEvent
	local Events = getOrCreateFolder(ReplicatedStorage, "Events")
	local RE = getOrCreateFolder(Events, "RemoteEvents")
	local ev = RE:FindFirstChild("CarCreatorPlaceRequest")
	if not ev then
		ev = Instance.new("RemoteEvent")
		ev.Name = "CarCreatorPlaceRequest"
		ev.Parent = RE
	end
	return ev :: RemoteEvent
end

local PlaceRE = getOrCreateRemote()

-- ---- Helpers ---------------------------------------------------------------
local function getCreatorFolder()
	return Workspace:FindFirstChild(CREATOR_FOLDER)
end

local function ensurePrimaryPart(m: Model)
	if m.PrimaryPart then return end
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("BasePart") then m.PrimaryPart = d; return end
	end
end

local function collectParts(root: Instance): {BasePart}
	local parts: {BasePart} = {}
	if root:IsA("BasePart") then table.insert(parts, root) end
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("BasePart") then table.insert(parts, d) end
	end
	return parts
end

local function rigidWeldModelToPrimary(model: Model)
	ensurePrimaryPart(model)
	local pp = model.PrimaryPart
	if not pp then return end
	for _, p in ipairs(collectParts(model)) do
		if p ~= pp then
			p.Anchored = false
			local w = Instance.new("WeldConstraint")
			w.Part0 = pp
			w.Part1 = p
			w.Parent = pp
		end
	end
	pp.Anchored = false
end

local function weldModelToTarget(model: Model, target: BasePart)
	ensurePrimaryPart(model)
	local pp = model.PrimaryPart
	if not pp then return end
	local w = Instance.new("WeldConstraint")
	w.Part0 = pp
	w.Part1 = target
	w.Parent = pp
end

local function placeClone(slot: string, id: string, targetCF: CFrame, hitPart: BasePart)
	local src = Registry.get(slot, id)
	if not src then
		warn(("[CarCreatorPlacementServer] unknown asset slot=%s id=%s"):format(tostring(slot), tostring(id)))
		return
	end

	local clone = src:Clone()
	if clone:IsA("Model") then
		ensurePrimaryPart(clone)
		clone:PivotTo(targetCF)
		rigidWeldModelToPrimary(clone)
		weldModelToTarget(clone, hitPart)
	else
		local part = clone :: BasePart
		part.CFrame = targetCF
		part.Anchored = false
		local w = Instance.new("WeldConstraint")
		w.Part0 = part
		w.Part1 = hitPart
		w.Parent = part
	end

	clone.Name = ("%s_%s"):format(tostring(slot), tostring(id))
	clone.Parent = getCreatorFolder() or Workspace
end

-- ---- Remote handler --------------------------------------------------------
PlaceRE.OnServerEvent:Connect(function(player: Player, slot: string, id: string, targetCF: CFrame, hitPart: BasePart)
	-- Basic validation
	if typeof(slot) ~= "string" or typeof(id) ~= "string" then return end
	if typeof(targetCF) ~= "CFrame" then return end
	if not hitPart or not hitPart:IsA("BasePart") or not hitPart:IsDescendantOf(Workspace) then return end

	-- Optionally: enforce distance / ownership rules here if needed

	local ok, err = pcall(function()
		placeClone(slot, id, targetCF, hitPart)
	end)
	if not ok then
		warn("[CarCreatorPlacementServer] placement failed: ", err)
	end
end)
