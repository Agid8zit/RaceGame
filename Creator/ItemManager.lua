local ReplicatedStorage = game:GetService("ReplicatedStorage")
local CollectionService = game:GetService("CollectionService")

-- Define the types of items
local ITEM_TYPES = {
	CHASSIS = "Chassis",
	WHEELS = "Wheels",
	WEAPONS = "Weapons",
	PARTS = "Parts"
}

-- Store all items in the game
local ALL_ITEMS = {}

ALL_ITEMS["Metal Body"] = {
	id = 1,
	itemType = ITEM_TYPES.PARTS,
	description = "A durable metal chassis.",
	weight = 10,
	durability = 100,
	model = ReplicatedStorage:WaitForChild("Cubes"):WaitForChild("MetalBody"),
}

ALL_ITEMS["Wood Body"] = {
	id = 2,
	itemType = ITEM_TYPES.PARTS,
	description = "A lighter, less durable wooden chassis.",
	weight = 5,
	durability = 50,
	model = ReplicatedStorage:WaitForChild("Cubes"):WaitForChild("WoodBody"),
}

-- Example Wheels
ALL_ITEMS["Basic Wheel"] = {
	id = 3,
	itemType = ITEM_TYPES.WHEELS,
	description = "A standard wheel for basic vehicles.",
	durability = 30,
	weight = 3,
	model = ReplicatedStorage:WaitForChild("Wheels"):WaitForChild("BasicWheel"),
}

-- Example Weapon
ALL_ITEMS["Cannon"] = {
	id = 4,
	itemType = ITEM_TYPES.WEAPONS,
	description = "A heavy-duty cannon for attack vehicles.",
	damage = 100,
	weight = 15,
	model = ReplicatedStorage:WaitForChild("Weapons"):WaitForChild("Cannon"),
}

-- Example Part
ALL_ITEMS["Turbo Engine"] = {
	id = 5,
	itemType = ITEM_TYPES.PARTS,
	description = "A high-powered engine for fast acceleration.",
	boost = 50,
	weight = 8,
	model = ReplicatedStorage:WaitForChild("Parts"):WaitForChild("TurboEngine"),
}

-- Function to retrieve item data by item name
local function getItemData(itemName)
	return ALL_ITEMS[itemName]
end

-- Function to retrieve all items of a certain type (e.g., all Wheels)
local function getItemsByType(itemType)
	local itemsOfType = {}
	for itemName, itemData in pairs(ALL_ITEMS) do
		if itemData.itemType == itemType then
			table.insert(itemsOfType, {name = itemName, data = itemData})
		end
	end
	return itemsOfType
end

-- Function to check if an item exists
local function itemExists(itemName)
	return ALL_ITEMS[itemName] ~= nil
end

-- Function to add new items (supporting custom items)
local function addItem(itemName, itemData)
	if not itemExists(itemName) then
		ALL_ITEMS[itemName] = itemData
	else
		warn("Item already exists!")
	end
end

-- Function to manage item models (example function to clone and place item models in the workspace)
local function spawnItemModel(itemName, position)
	local itemData = getItemData(itemName)
	if itemData and itemData.model then
		local itemModel = itemData.model:Clone()
		itemModel.Parent = workspace
		itemModel:SetPrimaryPartCFrame(CFrame.new(position))
		return itemModel
	else
		warn("Item model not found for item: " .. itemName)
		return nil
	end
end

-- Example of extending the functionality further (can be used for advanced behavior management)
local function isWeapon(itemName)
	local itemData = getItemData(itemName)
	return itemData and itemData.itemType == ITEM_TYPES.WEAPONS
end

-- Check for item data integrity
for itemName, itemData in pairs(ALL_ITEMS) do
	if not itemData.model then
		warn(itemName .. " is missing a model reference!")
	end
end

-- Return the module's functions and data
return {
	ITEM_TYPES = ITEM_TYPES,
	getItemData = getItemData,
	getItemsByType = getItemsByType,
	addItem = addItem,
	itemExists = itemExists,
	spawnItemModel = spawnItemModel,
	isWeapon = isWeapon
}
