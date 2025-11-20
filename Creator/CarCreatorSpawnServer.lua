-- CarCreatorSpawnServer.server.lua (DEBUG-INSTRUMENTED)
-- Authoritative grid placement + spawn-and-seat flow (legacy path removed).

-- Services
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local Workspace          = game:GetService("Workspace")
local Players            = game:GetService("Players")
local TeleportService    = game:GetService("TeleportService")
local RunService         = game:GetService("RunService")

-- ===== DEBUG SWITCH ==========================================================
local DEBUG_SPAWN = true
local function dbg(fmt, ...)
	if not DEBUG_SPAWN then return end
	warn(("[CarCreatorSpawnServer][DBG] " .. fmt):format(...))
end

local function fullName(inst: Instance?): string
	if not inst then return "<nil>" end
	local ok, path = pcall(function() return inst:GetFullName() end)
	return ok and path or (inst.Name or "<unnamed>")
end

local function getAttr(inst: Instance, key: string)
	local ok, v = pcall(function() return inst:GetAttribute(key) end)
	return ok and v or nil
end

dbg("Loaded DEBUG build (v-2025-11-03)")

-- Config
local GamePlaces         = require(ReplicatedStorage:WaitForChild("GamePlaces"))
local RACING_PLACE_ID    = tonumber(GamePlaces.RACING_PLACE_ID) or 0

-- Asset registry for server-side cloning
local Registry           = require(ReplicatedStorage.Scripts.CarCreator.Core.CarAssetRegistry)

-- ========= Folders / Remotes bootstrap ======================================
local function getOrCreateFolder(parent: Instance, name: string): Instance
	local f = parent:FindFirstChild(name)
	if not f then
		f = Instance.new("Folder")
		f.Name = name
		f.Parent = parent
	end
	return f
end

local function getOrCreateRemote(name: string): RemoteEvent
	local Events = getOrCreateFolder(ReplicatedStorage, "Events")
	local RE     = getOrCreateFolder(Events, "RemoteEvents")
	local ev     = RE:FindFirstChild(name)
	if not ev then
		ev = Instance.new("RemoteEvent")
		ev.Name = name
		ev.Parent = RE
	end
	return ev :: RemoteEvent
end

-- Remotes
local SpawnRE     = getOrCreateRemote("CarCreatorSpawnRequest")
local SpawnedRE   = getOrCreateRemote("CarCreatorSpawned")
local PlaceGridRE = getOrCreateRemote("RequestPlacePart") -- the only placement path

-- ========= Constants / names ================================================
local CREATOR_ROOT_NAME = "Car Creator"
local HOLDER_NAMES      = { "HolderChasis", "HolderChassis" } -- tolerate both
local ORIGIN_NAME       = "origin"
local GRID_SNAP         = 1
local EPS               = 0.001
local BASEPLATE         = "CCBaseplate"

-- Exclusions: never gather these into the spawned car
local EXCLUDE_BY_NAME = {
	CreateACarWorkspace       = true,
	CreateACarWorkshop        = true,
	["Create A Car Workshop"] = true,
	origin                    = true,
	CCBaseplate               = true,
	Baseplate                 = true,
	SPAWN                     = true,
	Spawns                    = true,
}

local function isExcludedByName(name: string): boolean
	if EXCLUDE_BY_NAME[name] then return true end
	local lower = string.lower(name)
	-- Defensive: anything with 'workshop' or 'workspace' in the name is not a build piece
	if string.find(lower, "workshop", 1, true) then return true end
	if string.find(lower, "workspace", 1, true) then return true end
	return false
end

-- ========= Utilities =========================================================
local function ensurePrimaryPart(m: Model)
	if m.PrimaryPart then return end
	for _, d in ipairs(m:GetDescendants()) do
		if d:IsA("BasePart") then m.PrimaryPart = d; return end
	end
end

local function collectParts(root: Instance): {BasePart}
	local t = {}
	if root:IsA("BasePart") then table.insert(t, root) end
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("BasePart") then table.insert(t, d) end
	end
	return t
end

local function flushOffsetFromPivot(inst: Instance, n: Vector3): number
	n = n.Unit
	local pivotCF: CFrame
	if inst:IsA("Model") then pivotCF = inst:GetPivot()
	elseif inst:IsA("BasePart") then pivotCF = inst.CFrame
	else return 0 end
	local pivotPos = pivotCF.Position

	local minAlongN = math.huge
	for _, p in ipairs(collectParts(inst)) do
		local cf = p.CFrame
		local a = n
		local halfN = 0.5 * (
			math.abs(a:Dot(cf.RightVector)) * p.Size.X +
				math.abs(a:Dot(cf.UpVector))    * p.Size.Y +
				math.abs(a:Dot(cf.LookVector))  * p.Size.Z
		)
		local centerProj = (cf.Position - pivotPos):Dot(n)
		local minFace = centerProj - halfN
		if minFace < minAlongN then
			minAlongN = minFace
		end
	end
	if minAlongN == math.huge then return 0 end
	return -minAlongN
end

local function yawBasis(tR: Vector3, tU: Vector3, n: Vector3, yawDeg: number): (Vector3, Vector3)
	local rad = math.rad(yawDeg or 0)
	local c, s = math.cos(rad), math.sin(rad)
	local r2 = (tR * c) + (tU * s)
	local u2 = (tR * -s) + (tU * c)
	r2 = r2.Unit
	u2 = (n:Cross(r2)).Unit
	return r2, u2
end

local function findCreatorRoot(): Instance?
	local root = Workspace:FindFirstChild(CREATOR_ROOT_NAME)
	dbg("findCreatorRoot -> %s", fullName(root))
	return root
end

local function getOriginBasePart(): BasePart?
	local root = findCreatorRoot()
	if not root then return nil end
	local p = root:FindFirstChild(ORIGIN_NAME, true)
	dbg("getOriginBasePart -> %s", fullName(p))
	if p and p:IsA("BasePart") then return p end
	return nil
end

local function getHolderBasePart(): BasePart?
	local root = findCreatorRoot()
	if not root then return nil end
	for _, name in ipairs(HOLDER_NAMES) do
		local inst = root:FindFirstChild(name, true)
		if inst then
			if inst:IsA("BasePart") then
				dbg("getHolderBasePart -> BasePart %s", fullName(inst))
				return inst
			end
			if inst:IsA("Model") then
				local mdl = inst :: Model
				ensurePrimaryPart(mdl)
				dbg("getHolderBasePart -> Model.PrimaryPart %s", fullName(mdl.PrimaryPart))
				return mdl.PrimaryPart
			end
		end
	end
	dbg("getHolderBasePart -> <nil>")
	return nil
end

-- Prefer a Model container for parenting
local function getHolderModel(): Model?
	local root = findCreatorRoot()
	if not root then return nil end
	for _, name in ipairs(HOLDER_NAMES) do
		local inst = root:FindFirstChild(name, true)
		if inst then
			if inst:IsA("Model") then
				dbg("getHolderModel -> Model %s", fullName(inst))
				return inst
			elseif inst:IsA("BasePart") and inst.Parent and inst.Parent:IsA("Model") then
				dbg("getHolderModel -> via parent Model %s", fullName(inst.Parent))
				return inst.Parent
			end
		end
	end
	dbg("getHolderModel -> <nil>")
	return nil
end

local function getCCBaseplate(): BasePart?
	local root = findCreatorRoot()
	if root then
		local inst = root:FindFirstChild(BASEPLATE, true)
		if inst then
			if inst:IsA("BasePart") then dbg("getCCBaseplate -> %s", fullName(inst)); return inst end
			if inst:IsA("Model") then
				local mdl = inst :: Model
				ensurePrimaryPart(mdl)
				dbg("getCCBaseplate -> Model.PrimaryPart %s", fullName(mdl.PrimaryPart))
				if mdl.PrimaryPart then return mdl.PrimaryPart end
			end
		end
	end
	local inst = Workspace:FindFirstChild(BASEPLATE, true)
	if inst then
		if inst:IsA("BasePart") then dbg("getCCBaseplate (global) -> %s", fullName(inst)); return inst end
		if inst:IsA("Model") then
			local mdl = inst :: Model
			ensurePrimaryPart(mdl)
			dbg("getCCBaseplate (global) -> Model.PrimaryPart %s", fullName(mdl.PrimaryPart))
			if mdl.PrimaryPart then return mdl.PrimaryPart end
		end
	end
	dbg("getCCBaseplate -> <nil>")
	return nil
end

local function getBuildPlaneCF(): CFrame
	local base = getCCBaseplate()
	if base then dbg("getBuildPlaneCF -> baseplate"); return base.CFrame end
	local holder = getHolderBasePart()
	if holder then dbg("getBuildPlaneCF -> holder"); return holder.CFrame end
	local origin = getOriginBasePart()
	if origin then dbg("getBuildPlaneCF -> origin"); return origin.CFrame end
	dbg("getBuildPlaneCF -> identity")
	return CFrame.new()
end

-- ========= "Play" spawn helpers =============================================
local function dropContainerOntoSpawner(container: Model, spawner: BasePart)
	ensurePrimaryPart(container)
	local up      = spawner.CFrame.UpVector
	local topPt   = spawner.CFrame.Position + up * (spawner.Size.Y * 0.5)
	local buildCF = container:GetPivot()
	local bRight  = buildCF.RightVector
	local bUp     = buildCF.UpVector
	local flush   = flushOffsetFromPivot(container, up)
	local targetCF= CFrame.fromMatrix(topPt + up * (flush + 0.02), bRight, bUp)
	dbg("dropContainerOntoSpawner: flush=%.3f, spawner=%s", flush, fullName(spawner))
	container:PivotTo(targetCF)
end

local function clearPrevious(player: Player)
	for _, m in ipairs(Workspace:GetChildren()) do
		if m:IsA("Model") and m.Name == ("PlayerCar_%d"):format(player.UserId) then
			dbg("clearPrevious: removed %s", fullName(m))
			m:Destroy()
		end
	end
end

local function seatOrTeleportPlayer(player: Player, container: Model, spawner: BasePart)
	local character = player.Character or player.CharacterAdded:Wait(10)
	if not character then dbg("seatOrTeleportPlayer: no character"); return end
	local hum = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 2)
	if not hum then dbg("seatOrTeleportPlayer: no humanoid"); return end

	local seat: Seat? = container:FindFirstChildWhichIsA("Seat", true)
	if seat then
		dbg("seatOrTeleportPlayer: sitting in %s", fullName(seat))
		pcall(function() seat:Sit(hum) end)
		return
	end

	local up, right, fwd = spawner.CFrame.UpVector, spawner.CFrame.RightVector, spawner.CFrame.LookVector
	local padTop = spawner.Position + up * (spawner.Size.Y * 0.5)
	local tpPos  = padTop + right * 4 + up * 2
	dbg("seatOrTeleportPlayer: teleport to pad near %s", fullName(spawner))
	character:PivotTo(CFrame.new(tpPos, tpPos + fwd))
end

local function findDeepPath(start: Instance, segments: {string}): Instance?
	local cur: Instance? = start
	for _, seg in ipairs(segments) do
		if not cur then return nil end
		cur = cur:FindFirstChild(seg)
	end
	return cur
end

local function getSpawner(): BasePart?
	local try = {
		{ "Workshop", "Test Track", "Spawns", "SPAWN" },
		{ "Test Track", "Spawns", "SPAWN" },
		{ "Workshop", "Spawns", "SPAWN" },
	}
	for _, path in ipairs(try) do
		local exact = findDeepPath(Workspace, path)
		if exact then
			if exact:IsA("BasePart") then dbg("getSpawner -> %s", fullName(exact)); return exact end
			if exact:IsA("Model") then
				local mdl = exact :: Model
				ensurePrimaryPart(mdl)
				dbg("getSpawner -> Model.PrimaryPart %s", fullName(mdl.PrimaryPart))
				return mdl.PrimaryPart
			end
		end
	end
	local any = Workspace:FindFirstChild("SPAWN", true)
	if any then
		if any:IsA("BasePart") then dbg("getSpawner (global) -> %s", fullName(any)); return any end
		if any:IsA("Model") then
			local mdl = any :: Model
			ensurePrimaryPart(mdl)
			dbg("getSpawner (global) -> Model.PrimaryPart %s", fullName(mdl.PrimaryPart))
			return mdl.PrimaryPart
		end
	end
	dbg("getSpawner -> <nil>")
	return nil
end

-- ========= Build markers =====================================================
local function markAsPlaced(inst: Instance)
	pcall(function()
		inst:SetAttribute("PlacedByCarCreator", true)
	end)
end

local function hasBuildMarker(inst: Instance): boolean
	local ok1, v1 = pcall(function() return inst:GetAttribute("ItemId") end)
	local ok2, v2 = pcall(function() return inst:GetAttribute("GridX") end)
	local ok3, v3 = pcall(function() return inst:GetAttribute("PlacedByCarCreator") end)
	return (ok1 and v1 ~= nil) or (ok2 and v2 ~= nil) or (ok3 and v3 == true)
end

-- ========= Build root gathering (restricted + excludes + marker) ============
local function gatherAllChassis(player: Player): Model?
	local root = findCreatorRoot()
	if not root then
		warn("[CarCreatorSpawnServer] No 'Car Creator' folder in Workspace.")
		return nil
	end

	local function isChassis(inst: Instance): boolean
		local ok1, v1 = pcall(function() return inst:GetAttribute("PartCategory") end)
		local ok2, v2 = pcall(function() return inst:GetAttribute("Category") end)
		return (ok1 and v1 == "Chassis") or (ok2 and v2 == "Chassis")
	end

	local holderModel  = getHolderModel()
	local sourceParent : Instance = holderModel or root
	dbg("gatherAllChassis: sourceParent=%s", fullName(sourceParent))

	-- Print a table of candidates with reasons
	for _, child in ipairs(sourceParent:GetChildren()) do
		if child:IsA("Model") or child:IsA("BasePart") then
			local name      = child.Name
			local excluded  = isExcludedByName(name)
			local chassis   = isChassis(child)
			local marker    = hasBuildMarker(child)
			dbg(" scan child: %s [%s] | excluded=%s chassis=%s marker=%s | PartCategory=%s Category=%s ItemId=%s Grid=(%s,%s)",
				fullName(child), child.ClassName,
				tostring(excluded), tostring(chassis), tostring(marker),
				tostring(getAttr(child,"PartCategory")), tostring(getAttr(child,"Category")),
				tostring(getAttr(child,"ItemId")), tostring(getAttr(child,"GridX")), tostring(getAttr(child,"GridZ")))
		end
	end

	-- Pass 1: strict (must be marked + chassis + not excluded)
	local roots : {Instance} = {}
	for _, child in ipairs(sourceParent:GetChildren()) do
		if (child:IsA("Model") or child:IsA("BasePart")) then
			local excluded  = isExcludedByName(child.Name)
			local chassis   = isChassis(child)
			local marker    = hasBuildMarker(child)
			if (not excluded) and chassis and marker then
				table.insert(roots, child)
				dbg("  -> included STRICT: %s", fullName(child))
			else
				local reasons = {}
				if excluded then table.insert(reasons, "excludedByName") end
				if not chassis then table.insert(reasons, "notChassis") end
				if not marker then table.insert(reasons, "noMarker") end
				dbg("  -> skipped STRICT: %s (%s)", fullName(child), table.concat(reasons, ","))
			end
		end
	end

	-- Pass 2 (fallback): chassis + not excluded (for old content without markers)
	if #roots == 0 then
		dbg("STRICT pass empty; running FALLBACK pass...")
		for _, child in ipairs(sourceParent:GetChildren()) do
			if (child:IsA("Model") or child:IsA("BasePart")) then
				local excluded  = isExcludedByName(child.Name)
				local chassis   = isChassis(child)
				if (not excluded) and chassis then
					table.insert(roots, child)
					dbg("  -> included FALLBACK: %s", fullName(child))
				else
					local reasons = {}
					if excluded then table.insert(reasons, "excludedByName") end
					if not chassis then table.insert(reasons, "notChassis") end
					dbg("  -> skipped FALLBACK: %s (%s)", fullName(child), table.concat(reasons, ","))
				end
			end
		end
	end

	if #roots == 0 then
		warn("[CarCreatorSpawnServer] No chassis found directly under HolderChassis/Car Creator.")
		return nil
	end

	local container = Instance.new("Model")
	container.Name  = ("PlayerCar_%d"):format(player.UserId)
	container.Parent= Workspace

	for _, r in ipairs(roots) do
		dbg("container add: %s", fullName(r))
		r.Parent = container
	end

	ensurePrimaryPart(container)
	if not container.PrimaryPart then
		for _, p in ipairs(collectParts(container)) do
			container.PrimaryPart = p
			break
		end
	end
	dbg("container.PrimaryPart=%s", fullName(container.PrimaryPart))

	local pp = container.PrimaryPart
	if pp then
		for _, p in ipairs(collectParts(container)) do
			p.Anchored = false
			if p ~= pp then
				local w = Instance.new("WeldConstraint")
				w.Part0, w.Part1 = pp, p
				w.Parent = pp
			end
		end
		pp.Anchored = false
	end

	return container
end

-- ========= Authoritative grid placement =====================================
local function placeItemOnGrid(player: Player, slot: string, id: string, gx: number, gz: number, rotDeg: number)
	local src = Registry.get(slot, id)
	if not src then
		warn(("[RequestPlacePart] asset not found: slot=%s id=%s"):format(tostring(slot), tostring(id)))
		return
	end

	local clone = src:Clone()
	if clone:IsA("Model") then ensurePrimaryPart(clone) end

	local planeCF = getBuildPlaneCF()
	local n  = planeCF.UpVector.Unit
	local tR = planeCF.RightVector.Unit
	local tU = planeCF.LookVector.Unit
	local r2, u2 = yawBasis(tR, tU, n, rotDeg or 0)
	local pos = planeCF.Position + tR * (gx * GRID_SNAP) + tU * (gz * GRID_SNAP)

	local tempCF = CFrame.fromMatrix(planeCF.Position, r2, u2)
	if clone:IsA("Model") then clone:PivotTo(tempCF) else (clone :: BasePart).CFrame = tempCF end
	local flush = flushOffsetFromPivot(clone, n)
	local targetCF = CFrame.fromMatrix(pos + n * (flush + EPS), r2, u2)

	if clone:IsA("Model") then
		clone:PivotTo(targetCF)
		for _, p in ipairs(collectParts(clone)) do
			p.Anchored = true
			p.CanCollide = true
		end
	else
		local part = clone :: BasePart
		part.CFrame     = targetCF
		part.Anchored   = true
		part.CanCollide = true
	end

	pcall(function()
		clone:SetAttribute("PartCategory", slot)
		clone:SetAttribute("ItemId", id)
		clone:SetAttribute("GridX", gx)
		clone:SetAttribute("GridZ", gz)
		clone:SetAttribute("Rot", (rotDeg or 0) % 360)
	end)
	markAsPlaced(clone)

	local parent = (function()
		local holderModel = getHolderModel()
		if holderModel then return holderModel end
		local root = findCreatorRoot()
		if root then return root end
		return Workspace
	end)()
	clone.Parent = parent

	dbg("placeItemOnGrid: slot=%s id=%s gx=%d gz=%d rot=%d parent=%s | marker=%s",
		tostring(slot), tostring(id), gx, gz, (rotDeg or 0) % 360, fullName(parent), tostring(getAttr(clone,"PlacedByCarCreator")))
end

-- ========= Remote handlers ===================================================
PlaceGridRE.OnServerEvent:Connect(function(player, slot, id, gx, gz, rotDeg)
	dbg("OnServerEvent(RequestPlacePart) from %s | %s/%s @ (%s,%s) rot=%s",
		player and player.Name or "<nil>", tostring(slot), tostring(id), tostring(gx), tostring(gz), tostring(rotDeg))
	gx     = math.floor(tonumber(gx) or 0)
	gz     = math.floor(tonumber(gz) or 0)
	rotDeg = math.floor(tonumber(rotDeg) or 0) % 360
	local ok, err = pcall(function()
		placeItemOnGrid(player, slot, id, gx, gz, rotDeg)
	end)
	if not ok then
		warn("[RequestPlacePart] failed: ", err)
	end
end)

-- ========= Local spawn (used for Studio & fallback) =========================
local function performLocalSpawn(player: Player)
	dbg("performLocalSpawn for %s", player and player.Name or "<nil>")
	local spawner = getSpawner()
	if not spawner then
		warn("[CarCreatorSpawnServer] Spawner not found (checked several paths).")
		return
	end

	clearPrevious(player)

	local container = gatherAllChassis(player)
	if not container then
		warn("[CarCreatorSpawnServer] Nothing to spawn (no chassis found).")
		return
	end

	local okDrop, errDrop = pcall(function()
		dropContainerOntoSpawner(container, spawner)
	end)
	if not okDrop then
		warn("[CarCreatorSpawnServer] Failed to drop container: ", errDrop)
		container:Destroy()
		return
	end

	-- Log final children of container
	local count = 0
	for _, ch in ipairs(container:GetChildren()) do
		count += 1
		dbg("container child[%d]: %s", count, fullName(ch))
	end
	dbg("container total children: %d", count)

	seatOrTeleportPlayer(player, container, spawner)
	SpawnedRE:FireClient(player, container, spawner)
end

-- Track pending teleports (for fallback)
local pendingTeleports: {[Player]: boolean} = setmetatable({}, { __mode = "k" })

TeleportService.TeleportInitFailed:Connect(function(player, result, errMsg)
	if pendingTeleports[player] then
		pendingTeleports[player] = nil
		warn(("[Teleport] failed for %s (%s): %s → falling back to local spawn")
			:format(player.Name, tostring(result), tostring(errMsg)))
		performLocalSpawn(player)
	end
end)

-- ========= "Play" request ====================================================
SpawnRE.OnServerEvent:Connect(function(player: Player)
	dbg("Spawn request from %s", player and player.Name or "<nil>")

	-- In Studio, TeleportAsync cannot complete; just use local spawn so Play still works.
	if RunService:IsStudio() then
		dbg("Studio detected → using local spawn")
		return performLocalSpawn(player)
	end

	-- Live: try to teleport to Racing if configured
	if RACING_PLACE_ID > 0 then
		local options = Instance.new("TeleportOptions")
		options:SetTeleportData({
			toPlace        = "Racing",
			trackModelName = GamePlaces.TRACK_MODEL_NAME or "track",
			spawnName      = GamePlaces.SPAWN_NAME or "SPAWN",
		})

		pendingTeleports[player] = true

		local ok, err = pcall(function()
			TeleportService:TeleportAsync(RACING_PLACE_ID, { player }, options)
		end)
		if not ok then
			pendingTeleports[player] = nil
			warn("[CarCreatorSpawnServer] TeleportAsync threw: ", err, " → falling back")
			return performLocalSpawn(player)
		end

		-- Failsafe: if the teleport never starts, fall back after a short delay.
		task.delay(8, function()
			if pendingTeleports[player] and player.Parent == Players then
				pendingTeleports[player] = nil
				warn("[CarCreatorSpawnServer] Teleport did not start (timeout) → falling back")
				performLocalSpawn(player)
			end
		end)
		return
	end

	-- No racing PlaceId configured → local spawn
	dbg("RACING_PLACE_ID not set → using local spawn")
	performLocalSpawn(player)
end)
