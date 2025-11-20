-- ReplicatedStorage/TempInventory.lua
-- Temporary, client-side inventory while DataStore isn't implemented.

local TempInventory = {}

-- Categories we support for now:
--   "Body"   → your "chassis" (20 cubes, 1x1x1)
--   "Tires"  → 4 cylinders (radius=1, height=2)
-- Chassis/Weapon included as empty placeholders for now.

local function makeChassis()
	return {
		{
			id    = "chassis_cube",
			name  = "Chassis Cube",
			kind  = "cube",
			size  = Vector3.new(2, 2, 2),
			stats = { health = 120, handling = 60, speed = 55 },
		},
		{
			id    = "chassis_rect",
			name  = "Chassis Rectangle",
			kind  = "cube",
			size  = Vector3.new(3, 1, 2),
			stats = { health = 100, handling = 75, speed = 65 },
		},
		{
			id     = "chassis_sphere",
			name   = "Chassis Sphere",
			kind   = "sphere",
			radius = 1.2,
			stats  = { health = 80, handling = 90, speed = 80 },
		},
	}
end

local function makeBody()
	local items = {}
	for i = 1, 20 do
		table.insert(items, {
			id   = ("body_cube_%02d"):format(i),
			name = ("Cube %02d"):format(i),
			kind = "cube",
			size = Vector3.new(1,1,1),
		})
	end
	return items
end

local function makeTires()
	local items = {}
	for i = 1, 4 do
		table.insert(items, {
			id   = ("tire_%02d"):format(i),
			name = ("Tire %02d"):format(i),
			kind = "cylinder",
			radius = 1,   -- studs
			height = 2,   -- studs (length of cylinder)
		})
	end
	return items
end

local DATA = {
	Body    = makeBody(),
	Tires   = makeTires(),
	Chassis = makeChassis(),
	Weapons = {},
}

function TempInventory.getParts(categoryName)
	return DATA[categoryName] or {}
end

return TempInventory
