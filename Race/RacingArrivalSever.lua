-- ServerScriptService/RacingArrival.server.lua  (in the Racing place)
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace         = game:GetService("Workspace")

local GamePlaces = ReplicatedStorage:FindFirstChild("GamePlaces")
local cfg = GamePlaces and require(GamePlaces) or {}
local TRACK_MODEL_NAME = cfg.TRACK_MODEL_NAME or "track"
local SPAWN_NAME       = cfg.SPAWN_NAME or "SPAWN"

local function collectSpawns()
	local spawns = {}
	-- Prefer inside the "track" model
	local track = Workspace:FindFirstChild(TRACK_MODEL_NAME)
	if track then
		for _, d in ipairs(track:GetDescendants()) do
			if d:IsA("BasePart") and d.Name == SPAWN_NAME then
				table.insert(spawns, d)
			end
		end
	end
	-- Fallback: anywhere in Workspace
	if #spawns == 0 then
		for _, d in ipairs(Workspace:GetDescendants()) do
			if d:IsA("BasePart") and d.Name == SPAWN_NAME then
				table.insert(spawns, d)
			end
		end
	end
	return spawns
end

local function chooseSpawn(joinData)
	local spawns = collectSpawns()
	if #spawns == 0 then return nil end

	-- Optional: honor data passed from the builder place
	local td = (joinData and joinData.TeleportData) or {}
	local wantedName = td and td.spawnName
	if typeof(wantedName) == "string" then
		for _, s in ipairs(spawns) do if s.Name == wantedName then return s end end
	end
	local idx = td and td.spawnIndex
	if typeof(idx) == "number" and idx >= 1 and idx <= #spawns then
		return spawns[idx]
	end

	-- Default: random pad
	return spawns[math.random(1, #spawns)]
end

Players.PlayerAdded:Connect(function(player)
	-- Read the TeleportData on the **server** from the arriving player.
	-- (Client equivalent would be TeleportService:GetLocalPlayerTeleportData()).
	-- Docs: Player:GetJoinData().TeleportData
	local joinData = nil
	pcall(function() joinData = player:GetJoinData() end)

	player.CharacterAdded:Connect(function(char)
		task.defer(function()
			local spawner = chooseSpawn(joinData)
			if not (spawner and spawner:IsA("BasePart")) then return end

			-- Place the character standing on the pad, facing the pad's look direction.
			local padCF  = spawner.CFrame
			local up     = padCF.UpVector
			local topPos = spawner.Position + up * (spawner.Size.Y * 0.5)
			local offset = up * 3 -- 3 studs above the top surface
			char:PivotTo(CFrame.new(topPos + offset, topPos + offset + padCF.LookVector))
		end)
	end)
end)
