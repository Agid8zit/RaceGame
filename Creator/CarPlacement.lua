local Workspace = game:GetService("Workspace")

local CarPlacement = {}

local CREATOR_FOLDER = "Car Creator"
local ORIGIN_NAME    = "origin"
local HOLDER_NAMES   = { "HolderChasis", "HolderChassis" } -- accept both spellings

local function getOrigin()
	local folder = Workspace:FindFirstChild(CREATOR_FOLDER)
	if not folder then return nil, nil end
	local origin = folder:FindFirstChild(ORIGIN_NAME, true)
	return folder, origin
end

local function findExistingHolder(folder: Instance)
	for _, n in ipairs(HOLDER_NAMES) do
		local h = folder:FindFirstChild(n)
		if h then return h end
	end
	return nil
end

function CarPlacement.replaceAtOrigin(src: Instance)
	local folder, origin = getOrigin()
	if not (folder and origin and origin:IsA("BasePart")) then
		warn("[CarPlacement] Missing 'Car Creator/origin' BasePart"); return
	end

	-- Only remove the current holder, leave origin and any other helpers intact
	local old = findExistingHolder(folder)
	if old then old:Destroy() end

	local clone = src:Clone()
	clone.Name = HOLDER_NAMES[1] -- "HolderChasis"
	clone.Parent = folder

	if clone:IsA("Model") then
		if not clone.PrimaryPart then
			for _, d in ipairs(clone:GetDescendants()) do
				if d:IsA("BasePart") then clone.PrimaryPart = d break end
			end
		end
		clone:PivotTo(origin.CFrame)
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CFrame   = origin.CFrame
	end
end

return CarPlacement
