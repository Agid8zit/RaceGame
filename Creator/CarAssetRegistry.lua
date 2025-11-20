-- CarAssetRegistry.lua (enhanced: attributes + tags for spawner/queries)

local RS               = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

local TempInventory    = require(RS:WaitForChild("TempInventory"))

-- (Optional) static assets if you add them later:
local Assets   = RS:FindFirstChild("Assets")
local CarParts = Assets and Assets:FindFirstChild("CarParts")
local Chassis  = CarParts and CarParts:FindFirstChild("Chassis")

local Registry = {}

-- ---------- Utilities --------------------------------------------------------

local function ensurePrimaryPart(m: Model)
	if m.PrimaryPart then return end
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("BasePart") then m.PrimaryPart = d; return end
	end
end

local function templateKeyFromItem(item)
	if item and item.templateId and item.templateId ~= "" then
		return tostring(item.templateId)
	end
	local k = { item and (item.kind or "cube") or "cube" }
	if item then
		if item.kind == "cylinder" then
			local r = math.floor(((item.radius or 1) * 100) + 0.5) / 100
			local h = math.floor(((item.height or 1) * 100) + 0.5) / 100
			table.insert(k, ("r%.2f"):format(r))
			table.insert(k, ("h%.2f"):format(h))
		elseif item.kind == "sphere" then
			local r = math.floor(((item.radius or 1) * 100) + 0.5) / 100
			table.insert(k, ("r%.2f"):format(r))
		else
			local s  = item.size or Vector3.new(1,1,1)
			local sx = math.floor((s.X * 100) + 0.5) / 100
			local sy = math.floor((s.Y * 100) + 0.5) / 100
			local sz = math.floor((s.Z * 100) + 0.5) / 100
			table.insert(k, ("sx%.2f"):format(sx))
			table.insert(k, ("sy%.2f"):format(sy))
			table.insert(k, ("sz%.2f"):format(sz))
		end
	end
	return table.concat(k, "|")
end

local function addTag(inst: Instance, tag: string)
	pcall(function() CollectionService:AddTag(inst, tag) end)
end

local function setAttr(inst: Instance, k: string, v: any)
	pcall(function() inst:SetAttribute(k, v) end)
end

-- Apply attributes/tags to root (and PrimaryPart if Model)
local function applyTagsAndAttributes(root: Instance, slot: string, id: string, item)
	-- Core attributes
	setAttr(root, "PartCategory", slot)
	setAttr(root, "Category",     slot) -- kept for legacy checks
	setAttr(root, "ItemId",       id)
	setAttr(root, "Kind",         item and item.kind or nil)
	setAttr(root, "TemplateId",   item and item.templateId or nil)
	setAttr(root, "TemplateKey",  templateKeyFromItem(item or {}))

	-- Dim hints (useful for validators / UI)
	if item then
		if item.size then
			setAttr(root, "SizeX", item.size.X)
			setAttr(root, "SizeY", item.size.Y)
			setAttr(root, "SizeZ", item.size.Z)
		end
		if item.radius then setAttr(root, "Radius", item.radius) end
		if item.height then setAttr(root, "Height", item.height) end
		if item.stats then
			setAttr(root, "StatsHealth",   item.stats.health   or 0)
			setAttr(root, "StatsHandling", item.stats.handling or 0)
			setAttr(root, "StatsSpeed",    item.stats.speed    or 0)
		end
	end

	-- Tags on root
	addTag(root, "CarPart")
	addTag(root, "CarPart:" .. tostring(slot))
	if slot == "Chassis" then
		addTag(root, "CarChassis")
	end

	-- Mirror key attrs/tags on PrimaryPart if it's a Model (for quick lookups)
	if root:IsA("Model") then
		ensurePrimaryPart(root)
		local pp = root.PrimaryPart
		if pp then
			setAttr(pp, "PartCategory", slot)
			setAttr(pp, "Category",     slot)
			setAttr(pp, "ItemId",       id)
			addTag(pp, "CarPart")
			addTag(pp, "CarPart:" .. tostring(slot))
			if slot == "Chassis" then addTag(pp, "CarChassis") end
		end
	end
end

-- ---------- Primitive builders ---------------------------------------------

local function buildPrimitiveFromItem(item, slot: string, id: string)
	-- Returns a Model or BasePart ready to be cloned & pivoted, with metadata applied.
	if item.kind == "cylinder" then
		local m = Instance.new("Model")
		m.Name = item.name or item.id or "Cylinder"
		local radius = item.radius or 1
		local height = item.height or 2

		local tire = Instance.new("Part")
		tire.Shape = Enum.PartType.Cylinder
		tire.Name = "Tire"
		tire.Size = Vector3.new(height, radius*2, radius*2)
		tire.Anchored = true
		tire.CFrame = CFrame.new(0, radius, 0) * CFrame.Angles(0, 0, math.rad(90))
		tire.Parent = m

		local rim = Instance.new("Part")
		rim.Shape = Enum.PartType.Cylinder
		rim.Name = "Rim"
		rim.Size = Vector3.new(height*0.8, radius*1.2, radius*1.2)
		rim.Anchored = true
		rim.CFrame = CFrame.new(0, radius, 0) * CFrame.Angles(0, 0, math.rad(90))
		rim.Parent = m

		m.PrimaryPart = tire

		applyTagsAndAttributes(m, slot, id, item)
		return m

	elseif item.kind == "sphere" then
		local p = Instance.new("Part")
		p.Name = item.name or item.id or "Sphere"
		p.Shape = Enum.PartType.Ball
		local r = item.radius or 1
		local d = r * 2
		p.Size = Vector3.new(d, d, d)
		p.Anchored = true
		p.CFrame = CFrame.new(0, r, 0)

		applyTagsAndAttributes(p, slot, id, item)
		return p

	else
		-- default to box / rectangle / cube
		local p = Instance.new("Part")
		p.Name = item.name or item.id or "Box"
		local size = item.size or Vector3.new(1,1,1)
		p.Size = size
		p.Anchored = true
		p.CFrame = CFrame.new(0, size.Y * 0.5, 0)

		applyTagsAndAttributes(p, slot, id, item)
		return p
	end
end

-- ---------- TempInventory path ---------------------------------------------

local function fromTempInventory(slot, id)
	local list = TempInventory.getParts(slot) or {}
	for _, item in ipairs(list) do
		if item.id == id then
			return buildPrimitiveFromItem(item, slot, id)
		end
	end
	return nil
end

-- ---------- Public API ------------------------------------------------------

function Registry.get(slot, id)
	-- 1) Optional static assets: annotate prototype so clones inherit metadata
	if slot == "Chassis" and Chassis then
		local a = Chassis:FindFirstChild(id)
		if a then
			-- Apply metadata to the prototype (idempotent / harmless) so any clone carries it.
			applyTagsAndAttributes(a, slot, id, nil)
			return a
		end
	end
	-- 2) Fallback to TempInventory primitives
	return fromTempInventory(slot, id)
end

-- Expose the annotator for external use if you ever need it
function Registry.applyTagsAndAttributes(inst: Instance, slot: string, id: string, item: any?)
	applyTagsAndAttributes(inst, slot, id, item)
end

function Registry.templateKeyFromItem(item)
	return templateKeyFromItem(item)
end

return Registry
