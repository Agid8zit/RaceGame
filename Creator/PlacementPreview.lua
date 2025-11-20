-- PlacementPreview.lua (face-aware + grid; CCBaseplate-first)
-- Enhanced: server-only by default, explicit path control, robust debug, broader read-only remote discovery.
-- Adds deep tracing prints to diagnose GRID vs LEGACY mismatches.
-- Adds click-time PROMOTION: if you click the base, prefer the nearest player-placed part instead.
-- NOTE: This module never creates remotes. It only *finds* ones that already exist.

local RunService         = game:GetService("RunService")
local Workspace          = game:GetService("Workspace")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local UserInputService   = game:GetService("UserInputService")

local Registry = require(ReplicatedStorage.Scripts.CarCreator.Core.CarAssetRegistry)

-- === Config =================================================================
local CREATOR_FOLDER = "Car Creator"
local ORIGIN_NAME    = "origin"
local HOLDER_NAMES   = { "HolderChasis", "HolderChassis" }
local BASEPLATE_NAMES= { "CCBaseplate", "CC Baseplate", "Baseplate", "baseplate" }

local RAY_DIST       = 1024
local FLUSH_EPS      = 0.001

-- Visual style for ghost
local _style: "HIGHLIGHT" | "NEON" | "OPAQUE" = "HIGHLIGHT"
local SLOT_COLORS = {
	Body    = Color3.fromRGB( 64, 172, 255),
	Tires   = Color3.fromRGB(255, 196,  64),
	Weapons = Color3.fromRGB(255,  96,  96),
	Chassis = Color3.fromRGB( 65, 154, 115),
}
local HIGHLIGHT_FILL_T = 0.15
local HIGHLIGHT_OUT_T  = 0.05

-- Placement policy toggles (runtime adjustable via API/BindableEvents)
local _serverOnly: boolean = true
local _gridTopFaceOnly: boolean = true
local _forcePath: "AUTO" | "GRID" | "LEGACY" = "AUTO"

-- Click-time promotion (prefer placed parts over base hits)
local _preferPlacedOnBaseHit: boolean = true
local _promoteRadius: number = 1.25
local _promoteHeightTolerance: number = 2.0
local _promoteCarCreatorOnly: boolean = true

-- === Rotation system (future-ready) =========================================
local _rotMode: "WORLD" | "FACE" = "WORLD"
local _rotDeg: Vector3 = Vector3.new(0, 0, 0)
local _rotStepDeg: Vector3 = Vector3.new(15, 90, 15)
local _allowPitchRollOnGrid: boolean = true

-- === Module state ============================================================
local Preview = {}

local _ghost: Instance?        = nil
local _slot: string?           = nil
local _id: string?             = nil
local _connUpdate: RBXScriptConnection? = nil
local _connClick:  RBXScriptConnection? = nil

local _gridSnap: number = 1
local _debug: boolean   = false
local _trace: boolean   = false

local _yawStepDeg: number = 90

-- Cached results from update
local _lastTargetCF: CFrame? = nil
local _lastHitPart: BasePart? = nil
local _lastHitNormal: Vector3? = nil

-- Snapshot latched at click-time
local _snapCF: CFrame? = nil
local _snapHitPart: BasePart? = nil
local _snapHitNormal: Vector3? = nil

-- Basis continuity (avoid 180° flips)
local _lastTR: Vector3? = nil
local _lastTU: Vector3? = nil

-- Remotes (read-only discovery; never created here)
local _wiredRemotes: boolean = false
local _placeRE_grid: RemoteEvent? = nil    -- RequestPlacePart(slot,id,gx,gz,rot)
local _placeRE_legacy: RemoteEvent? = nil  -- CarCreatorPlaceRequest(slot,id,cf,holder)

-- === Debug helpers ===========================================================
local function dprint(fmt: string, ...)
	if not _debug then return end
	print(string.format(fmt, ...))
end

local function warnf(fmt: string, ...)
	warn(string.format(fmt, ...))
end

local function tprint(cond: boolean, fmt: string, ...)
	if not _trace then return end
	if cond == nil or cond then
		print(string.format(fmt, ...))
	end
end

local function fmtV(v: Vector3?): string
	if not v then return "nil" end
	return string.format("(%.3f,%.3f,%.3f)", v.X, v.Y, v.Z)
end

local function fmtCF(cf: CFrame?): string
	if not cf then return "nil" end
	local p = cf.Position
	local r,u,l = cf.RightVector, cf.UpVector, cf.LookVector
	return string.format("pos=(%.3f,%.3f,%.3f) R=%s U=%s L=%s",
		p.X, p.Y, p.Z, fmtV(r), fmtV(u), fmtV(l))
end

-- === Helpers ================================================================
local function getCreatorFolder() return Workspace:FindFirstChild(CREATOR_FOLDER) end

local function ensurePrimaryPart(m: Model)
	if not m.PrimaryPart then
		for _, d in ipairs(m:GetDescendants()) do
			if d:IsA("BasePart") then m.PrimaryPart = d; break end
		end
	end
end

local function weldModelRigid(model: Model, target: BasePart)
	ensurePrimaryPart(model)
	local root = model.PrimaryPart
	for _, p in ipairs(model:GetDescendants()) do
		if p:IsA("BasePart") and p ~= root then
			local wc = Instance.new("WeldConstraint")
			wc.Part0 = p
			wc.Part1 = root
			wc.Parent = p
			p.Anchored = false
		end
	end
	local wc = Instance.new("WeldConstraint")
	wc.Part0 = root
	wc.Part1 = target
	wc.Parent = root
	root.Anchored = false
end

local function getOriginBasePart(): BasePart?
	local root = getCreatorFolder()
	if not root then return nil end
	local p = root:FindFirstChild(ORIGIN_NAME, true)
	return (p and p:IsA("BasePart")) and p or nil
end

local function getHolderBasePart(): BasePart?
	local root = getCreatorFolder()
	if not root then return nil end
	for _, n in ipairs(HOLDER_NAMES) do
		local h = root:FindFirstChild(n, true)
		if h then
			if h:IsA("BasePart") then return h end
			if h:IsA("Model") then
				local m = h :: Model
				ensurePrimaryPart(m)
				if m.PrimaryPart then return m.PrimaryPart end
			end
		end
	end
	return nil
end

local function getCCBaseplate(): BasePart?
	local root = getCreatorFolder()
	if root then
		for _, n in ipairs(BASEPLATE_NAMES) do
			local b = root:FindFirstChild(n, true)
			if b and b:IsA("BasePart") then return b end
		end
	end
	for _, n in ipairs(BASEPLATE_NAMES) do
		local b = Workspace:FindFirstChild(n, true)
		if b and b:IsA("BasePart") then return b end
	end
	return nil
end

-- Base build plane = CCBaseplate > Holder > Origin > world origin
local function getBuildPlanePart(): BasePart?
	return getCCBaseplate() or getHolderBasePart() or getOriginBasePart()
end

local function getBuildPlaneCF(): CFrame
	local p = getBuildPlanePart()
	return p and p.CFrame or CFrame.new()
end

local function isBasePlane(part: BasePart?): boolean
	if not part then return false end
	local base = getBuildPlanePart()
	if not base then return false end
	if part == base then return true end
	local ancModel = part:FindFirstAncestorOfClass("Model")
	return (ancModel and ancModel.PrimaryPart == base) and true or false
end

local function stripVisuals(inst: Instance)
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("Decal") or d:IsA("SurfaceAppearance") or d:IsA("Texture") then
			d:Destroy()
		end
	end
end

local function applyGhostAppearance(inst: Instance, slot: string?)
	local clr = SLOT_COLORS[slot or "Body"] or Color3.fromRGB(200,200,200)
	if inst:IsA("Model") then ensurePrimaryPart(inst) end
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery   = false
			d.CanTouch   = false
			d.CastShadow = false
			d.Transparency = 1
			pcall(function() (d :: any).LocalTransparencyModifier = 1 end)
		end
	end
	stripVisuals(inst)

	if _style == "HIGHLIGHT" then
		local h = inst:FindFirstChild("GhostHighlight") or Instance.new("Highlight")
		h.Name = "GhostHighlight"
		h.FillColor = clr
		h.FillTransparency = HIGHLIGHT_FILL_T
		h.OutlineColor = clr
		h.OutlineTransparency = HIGHLIGHT_OUT_T
		h.DepthMode = Enum.HighlightDepthMode.Occluded
		h.Adornee = inst
		h.Parent = inst
	else
		for _, d in ipairs(inst:GetDescendants()) do
			if d:IsA("BasePart") then
				d.Transparency = (_style == "NEON") and 0.2 or 0
				d.Material     = (_style == "NEON") and Enum.Material.Neon or Enum.Material.SmoothPlastic
				d.Color        = clr
			end
		end
	end
end

local function cloneAsGhost(src: Instance): Instance
	local clone = src:Clone()
	if clone:IsA("Model") then ensurePrimaryPart(clone) end
	applyGhostAppearance(clone, _slot)
	clone.Name = "GhostPreview"
	clone.Parent = getCreatorFolder() or Workspace
	return clone
end

-- Cursor ray
local function getCursorRay()
	local cam = Workspace.CurrentCamera
	if not cam then return nil end
	local p = UserInputService:GetMouseLocation()
	return cam:ViewportPointToRay(p.X, p.Y)
end

local function buildRayParams()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Blacklist
	local ignore: { Instance } = {}
	if _ghost then table.insert(ignore, _ghost) end
	if _ghost then
		local hi = (_ghost :: any):FindFirstChild("GhostHighlight")
		if hi then table.insert(ignore, hi) end
	end
	params.FilterDescendantsInstances = ignore
	params.IgnoreWater = true
	return params
end

-- Deep reason logging for base-top decision
local function hitIsBuildPlaneTop(hitPart: BasePart?, hitN: Vector3?): boolean
	if not hitPart or not hitN then
		tprint(true, "[PlaceDBG] topCheck: hit=nil -> true (empty click uses grid plane)")
		return true
	end
	local onBase = isBasePlane(hitPart)
	if not onBase then
		tprint(true, "[PlaceDBG] topCheck: hit=%s onBase=false", hitPart:GetFullName())
		return false
	end
	if not _gridTopFaceOnly then
		tprint(true, "[PlaceDBG] topCheck: hit=%s onBase=true (any face allowed) -> true", hitPart:GetFullName())
		return true
	end
	local base = getBuildPlanePart()
	if not base then
		tprint(true, "[PlaceDBG] topCheck: base=nil -> false")
		return false
	end
	local align = hitN.Unit:Dot(base.CFrame.UpVector.Unit)
	local ok = align > 0.99
	tprint(true, "[PlaceDBG] topCheck: hit=%s onBase=true align=%.4f thr=0.99 -> %s",
		hitPart:GetFullName(), align, tostring(ok))
	return ok
end

-- Stable in‑plane basis
local function makeStablePlaneBasis(n: Vector3, ref: CFrame): (Vector3, Vector3)
	n = n.Unit
	local upCand = ref.UpVector - n * ref.UpVector:Dot(n)
	if upCand.Magnitude < 1e-4 then
		upCand = ref.RightVector - n * ref.RightVector:Dot(n)
		if upCand.Magnitude < 1e-4 then
			upCand = Vector3.new(1,0,0) - n * n.X
			if upCand.Magnitude < 1e-4 then upCand = Vector3.new(0,0,1) - n * n.Z end
		end
	end
	local tU = upCand.Unit
	local tR = (tU:Cross(n)).Unit
	tU = (n:Cross(tR)).Unit
	return tR, tU
end

local function stabilizeBasis(tR: Vector3, tU: Vector3): (Vector3, Vector3)
	if _lastTR and _lastTU then
		if tR:Dot(_lastTR) < 0 then tR = -tR; tU = -tU end
	end
	_lastTR, _lastTU = tR, tU
	return tR, tU
end

-- Positive modulus (0..g)
local function posMod(x: number, g: number): number
	if g <= 0 then return 0 end
	return x - math.floor(x / g) * g
end

-- === Orientation helpers =====================================================
local function degToRad3(v: Vector3): Vector3
	return Vector3.new(math.rad(v.X), math.rad(v.Y), math.rad(v.Z))
end

local function anglesAboutBasis(bR: Vector3, bU: Vector3, bN: Vector3, deg: Vector3): CFrame
	local rad = degToRad3(deg)
	local Rx = CFrame.fromAxisAngle(bR, rad.X)
	local Ry = CFrame.fromAxisAngle(bU, rad.Y)
	local Rz = CFrame.fromAxisAngle(bN, rad.Z)
	return Rx * Ry * Rz
end

local function desiredOrientationCF(pos: Vector3, tR: Vector3, tU: Vector3, n: Vector3): CFrame
	if _rotMode == "FACE" then
		local base = CFrame.fromMatrix(pos, tR, tU) -- L = U x R
		return base * anglesAboutBasis(tR, tU, n, _rotDeg)
	else
		return CFrame.new(pos) * CFrame.Angles(math.rad(_rotDeg.X), math.rad(_rotDeg.Y), math.rad(_rotDeg.Z))
	end
end

local function applyOrientationOnly(inst: Instance, oriCF: CFrame, posOverride: Vector3?)
	local pos: Vector3
	if inst:IsA("Model") then
		pos = posOverride or inst:GetPivot().Position
	elseif inst:IsA("BasePart") then
		pos = posOverride or inst.Position
	else
		pos = posOverride or oriCF.Position
	end
	local rotOnly = CFrame.fromMatrix(pos, oriCF.RightVector, oriCF.UpVector)
	if inst:IsA("Model") then inst:PivotTo(rotOnly) else (inst :: BasePart).CFrame = rotOnly end
end

local function yawDegAbout(up: Vector3, right: Vector3, orientCF: CFrame): number
	local look = up:Cross(right).Unit
	local gR = orientCF.RightVector
	local proj = gR - up * gR:Dot(up)
	local mag = proj.Magnitude
	if mag < 1e-6 then return 0 end
	proj = proj / mag
	local x = proj:Dot(right)
	local y = proj:Dot(look)
	local deg = math.deg(math.atan2(y, x))
	deg = (deg % 360 + 360) % 360
	return deg
end

local function safeYawDegAbout(up: Vector3, right: Vector3, orientCF: CFrame): number
	if math.abs(up:Dot(right)) > 0.999 then
		local ortho = orientCF.RightVector - up * orientCF.RightVector:Dot(up)
		if ortho.Magnitude < 1e-6 then
			ortho = orientCF.LookVector - up * orientCF.LookVector:Dot(up)
		end
		if ortho.Magnitude < 1e-6 then
			return 0
		end
		right = ortho.Unit
	end
	return yawDegAbout(up, right, orientCF)
end

local function setGhostCF(cf: CFrame)
	if not _ghost then return end
	if _ghost:IsA("Model") then _ghost:PivotTo(cf) else (_ghost :: BasePart).CFrame = cf end
end

-- Geometry helpers
local function collectParts(root: Instance): { BasePart }
	local parts: { BasePart } = {}
	if root:IsA("BasePart") then table.insert(parts, root) end
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("BasePart") then table.insert(parts, d) end
	end
	return parts
end

local function getVisualSizeAndWorldOffset(p: BasePart): (Vector3, Vector3)
	if p:IsA("MeshPart") then
		return p.Size, Vector3.zero
	end
	local size = p.Size
	local offsetLocal = Vector3.zero
	local mesh: Instance? = p:FindFirstChildWhichIsA("SpecialMesh") or p:FindFirstChildWhichIsA("DataModelMesh")
	if mesh then
		local m = mesh :: any
		if typeof(m.Scale) == "Vector3" then
			local s = m.Scale
			size = Vector3.new(
				math.max(1e-6, size.X * s.X),
				math.max(1e-6, size.Y * s.Y),
				math.max(1e-6, size.Z * s.Z)
			)
		end
		if typeof(m.Offset) == "Vector3" then
			offsetLocal = m.Offset
		end
	end
	local offsetWorld = p.CFrame:VectorToWorldSpace(offsetLocal)
	return size, offsetWorld
end

local function halfExtentAlongAxis(p: BasePart, axis: Vector3): number
	local cf = p.CFrame
	local sz = ({getVisualSizeAndWorldOffset(p)})[1]
	local a = axis.Unit
	return 0.5 * (
		math.abs(a:Dot(cf.RightVector)) * sz.X +
			math.abs(a:Dot(cf.UpVector))    * sz.Y +
			math.abs(a:Dot(cf.LookVector))  * sz.Z
	)
end

local function flushOffsetFromPivot(inst: Instance, n: Vector3): number
	n = n.Unit
	local pivotCF: CFrame
	if inst:IsA("Model") then
		pivotCF = inst:GetPivot()
	elseif inst:IsA("BasePart") then
		pivotCF = inst.CFrame
	else
		return 0
	end
	local pivotPos = pivotCF.Position

	local minAlongN = math.huge
	for _, p in ipairs(collectParts(inst)) do
		local cf = p.CFrame
		local _, worldOffset = getVisualSizeAndWorldOffset(p)
		local halfN = halfExtentAlongAxis(p, n)
		local centerProj = ((cf.Position + worldOffset) - pivotPos):Dot(n)
		local minFace = centerProj - halfN
		if minFace < minAlongN then minAlongN = minFace end
	end
	if minAlongN == math.huge then return 0 end
	return -minAlongN
end

local function faceMinCorner(part: BasePart, n: Vector3, tR: Vector3, tU: Vector3): Vector3
	local center = part.Position
	local _, worldOffset = getVisualSizeAndWorldOffset(part)
	center = center + worldOffset -- (avoid '+=' for Luau)
	local halfR = halfExtentAlongAxis(part, tR)
	local halfU = halfExtentAlongAxis(part, tU)
	local halfN = halfExtentAlongAxis(part, n)
	return center - tR * halfR - tU * halfU + n * halfN
end

local function footprintRU(inst: Instance, tR: Vector3, tU: Vector3): (number, number, number, number)
	local pivotCF: CFrame
	if inst:IsA("Model") then
		pivotCF = inst:GetPivot()
	elseif inst:IsA("BasePart") then
		pivotCF = inst.CFrame
	else
		return 0,0,0,0
	end
	local pivotPos = pivotCF.Position

	local minR, maxR = math.huge, -math.huge
	local minU, maxU = math.huge, -math.huge

	for _, p in ipairs(collectParts(inst)) do
		local cf = p.CFrame
		local sz, worldOffset = getVisualSizeAndWorldOffset(p)
		local center = cf.Position + worldOffset
		local rel    = center - pivotPos

		local rCenter = rel:Dot(tR)
		local uCenter = rel:Dot(tU)

		local halfR = 0.5 * (
			math.abs(tR:Dot(cf.RightVector)) * sz.X +
				math.abs(tR:Dot(cf.UpVector))    * sz.Y +
				math.abs(tR:Dot(cf.LookVector))  * sz.Z
		)
		local halfU = 0.5 * (
			math.abs(tU:Dot(cf.RightVector)) * sz.X +
				math.abs(tU:Dot(cf.UpVector))    * sz.Y +
				math.abs(tU:Dot(cf.LookVector))  * sz.Z
		)

		minR = math.min(minR, rCenter - halfR); maxR = math.max(maxR, rCenter + halfR)
		minU = math.min(minU, uCenter - halfU); maxU = math.max(maxU, uCenter + halfU)
	end

	if minR == math.huge then return 0,0,0,0 end
	return minR, maxR, minU, maxU
end

-- === Event wiring (read-only; never creates) ================================
local function findRemoteByNameAnywhere(name: string): RemoteEvent?
	local function scan(container: Instance): RemoteEvent?
		for _, child in ipairs(container:GetDescendants()) do
			if child:IsA("RemoteEvent") and child.Name == name then
				return child
			end
		end
		return nil
	end
	local rs = ReplicatedStorage
	local hit = rs:FindFirstChild(name, true)
	if hit and hit:IsA("RemoteEvent") then return hit end
	return scan(rs)
end

local function tryWireRemotes()
	if _wiredRemotes then return end

	-- Preferred location: ReplicatedStorage/Events/RemoteEvents
	local okE, Events = pcall(function() return ReplicatedStorage:WaitForChild("Events", 1) end)
	if okE and Events then
		local RE = Events:FindFirstChild("RemoteEvents")
		if RE then
			_placeRE_grid   = RE:FindFirstChild("RequestPlacePart")
				or RE:FindFirstChild("CarCreatorRequestPlacePart")
				or RE:FindFirstChild("PlacePartRequest")
			_placeRE_legacy = RE:FindFirstChild("CarCreatorPlaceRequest")
		end
	end

	-- Fallback discovery (read-only, no creation)
	if not _placeRE_grid then
		_placeRE_grid = findRemoteByNameAnywhere("RequestPlacePart")
			or findRemoteByNameAnywhere("CarCreatorRequestPlacePart")
			or findRemoteByNameAnywhere("PlacePartRequest")
	end
	if not _placeRE_legacy then
		_placeRE_legacy = findRemoteByNameAnywhere("CarCreatorPlaceRequest")
	end

	if _placeRE_grid or _placeRE_legacy then
		_wiredRemotes = true
	end

	if _debug then
		dprint("[PlaceDBG] WireRemotes grid=%s legacy=%s",
			_placeRE_grid and _placeRE_grid:GetFullName() or "nil",
			_placeRE_legacy and _placeRE_legacy:GetFullName() or "nil")
	end
end

-- === Promotion helpers (prefer placed parts on base hit) =====================
local function isPlacedPart(p: BasePart?): boolean
	if not p then return false end
	if isBasePlane(p) then return false end
	if _promoteCarCreatorOnly then
		local root = getCreatorFolder()
		if root then return root:IsAncestorOf(p) end
	end
	return true
end

local function computeFaceTargetCF(inst: Instance, hitPart: BasePart, hitPos: Vector3, n: Vector3, planeRefCF: CFrame): CFrame
	local tR, tU = makeStablePlaneBasis(n, planeRefCF)
	tR, tU = stabilizeBasis(tR, tU)
	local oriAtHit = desiredOrientationCF(hitPos, tR, tU, n)
	applyOrientationOnly(inst, oriAtHit, hitPos)

	local minR, maxR, minU, maxU = footprintRU(inst, tR, tU)
	local halfObjR = 0.5 * (maxR - minR)
	local halfObjU = 0.5 * (maxU - minU)
	local centerVec = tR * (0.5 * (minR + maxR)) + tU * (0.5 * (minU + maxU))

	local faceCorner = faceMinCorner(hitPart, n, tR, tU)
	local phaseR = posMod(halfObjR, _gridSnap)
	local phaseU = posMod(halfObjU, _gridSnap)

	local function snapRU(p: Vector3)
		local v = p - faceCorner
		local r = math.floor(v:Dot(tR) / _gridSnap + 0.5) * _gridSnap
		local u = math.floor(v:Dot(tU) / _gridSnap + 0.5) * _gridSnap
		return faceCorner + tR * r + tU * u
	end
	local snappedCenter = snapRU(hitPos - centerVec - tR * phaseR - tU * phaseU) + tR * phaseR + tU * phaseU

	local flush = flushOffsetFromPivot(inst, n)
	local tgtPos = snappedCenter + centerVec + n * (flush + FLUSH_EPS)
	return desiredOrientationCF(tgtPos, tR, tU, n)
end

local function promoteBaseHitToPlaced(clickRay: Ray, baseHit: RaycastResult?, rayParams: RaycastParams): (BasePart?, Vector3?, CFrame?)
	if not _preferPlacedOnBaseHit then return nil, nil, nil end
	if not baseHit or not baseHit.Instance or not baseHit.Instance:IsA("BasePart") then return nil, nil, nil end
	local basePart = baseHit.Instance :: BasePart
	if not isBasePlane(basePart) then return nil, nil, nil end

	local center = baseHit.Position
	-- Exclude the ghost from overlap search
	local ov = OverlapParams.new()
	ov.FilterType = Enum.RaycastFilterType.Blacklist
	local bl: {Instance} = {}
	if _ghost then table.insert(bl, _ghost) end
	local hi = _ghost and (_ghost :: any):FindFirstChild("GhostHighlight")
	if hi then table.insert(bl, hi) end
	ov.FilterDescendantsInstances = bl

	local candidates = Workspace:GetPartBoundsInRadius(center, _promoteRadius, ov) or {}
	if #candidates == 0 then return nil, nil, nil end

	local o = clickRay.Origin
	local d = clickRay.Direction.Unit
	local best: BasePart? = nil
	local bestT: number? = nil

	for _, part in ipairs(candidates) do
		if part:IsA("BasePart") and part ~= basePart and isPlacedPart(part) then
			if math.abs(part.Position.Y - center.Y) <= _promoteHeightTolerance then
				local t = (part.Position - o):Dot(d)
				if t and t > 0 and (bestT == nil or t < bestT) then
					best, bestT = part, t
				end
			end
		end
	end
	if not best then return nil, nil, nil end

	-- Whitelist re-ray against chosen part to get exact normal/position
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Whitelist
	rp.FilterDescendantsInstances = { best }
	rp.IgnoreWater = true

	local rr = Workspace:Raycast(o, d * math.min(RAY_DIST, (bestT or 0) + 8), rp)
	local n: Vector3? = rr and rr.Normal and rr.Normal.Unit or nil
	local pos: Vector3 = rr and rr.Position or center

	-- Compute the face target CF for commit to match preview
	local planeRefCF = getBuildPlaneCF()
	local faceCF: CFrame? = nil
	if n then
		faceCF = computeFaceTargetCF(_ghost :: any, best, pos, n, planeRefCF)
	end

	if _debug or _trace then
		print(("[PlaceDBG] PROMOTE base→part picked=%s t=%.3f normal=%s radius=%.2f cand=%d")
			:format(best:GetFullName(), bestT or -1,
				(n and string.format("(%.3f,%.3f,%.3f)", n.X, n.Y, n.Z) or "nil"),
				_promoteRadius, #candidates))
	end

	return best, n, faceCF
end

-- === Update loop (HIT → face grid; else plane fallback) =====================
local _lastFacePrintName: string? = nil
local _lastFacePrintTime: number = 0
local _facePrintThrottle: number = 0.15

local function updateLoop()
	if not _ghost then return end
	local cam = Workspace.CurrentCamera
	if not cam then return end

	local ray = getCursorRay()
	if not ray then return end

	local params = buildRayParams()
	local result = Workspace:Raycast(ray.Origin, ray.Direction.Unit * RAY_DIST, params)

	local targetCF: CFrame? = nil
	local planeRefCF = getBuildPlaneCF()

	if result and result.Instance and result.Instance:IsA("BasePart") then
		-- FACE MODE
		local hitPart  = result.Instance :: BasePart
		local hitPos   = result.Position
		local n        = result.Normal.Unit

		local tR, tU = makeStablePlaneBasis(n, planeRefCF)
		tR, tU = stabilizeBasis(tR, tU)

		local oriAtHit = desiredOrientationCF(hitPos, tR, tU, n)
		applyOrientationOnly(_ghost :: Instance, oriAtHit, hitPos)

		local minR, maxR, minU, maxU = footprintRU(_ghost :: Instance, tR, tU)
		local halfObjR = 0.5 * (maxR - minR)
		local halfObjU = 0.5 * (maxU - minU)
		local centerVec = tR * (0.5 * (minR + maxR)) + tU * (0.5 * (minU + maxU))

		local faceCorner = faceMinCorner(hitPart, n, tR, tU)

		local phaseR = posMod(halfObjR, _gridSnap)
		local phaseU = posMod(halfObjU, _gridSnap)

		local function snapRU(p: Vector3)
			local v = p - faceCorner
			local r = math.floor(v:Dot(tR) / _gridSnap + 0.5) * _gridSnap
			local u = math.floor(v:Dot(tU) / _gridSnap + 0.5) * _gridSnap
			return faceCorner + tR * r + tU * u
		end
		local snappedCenter = snapRU(hitPos - centerVec - tR * phaseR - tU * phaseU) + tR * phaseR + tU * phaseU

		local flush = flushOffsetFromPivot(_ghost :: Instance, n)
		local tgtPos = snappedCenter + centerVec + n * (flush + FLUSH_EPS)
		targetCF = desiredOrientationCF(tgtPos, tR, tU, n)

		if _trace then
			local now = os.clock()
			if (hitPart.Name ~= _lastFacePrintName) or (now - _lastFacePrintTime > _facePrintThrottle) then
				print(string.format("[PreviewDBG] FACE '%s' n=%s pos=%s yaw=%.1f snap=%.2f",
					hitPart.Name, fmtV(n), fmtV(targetCF.Position), safeYawDegAbout(n, tR, targetCF), _gridSnap))
				_lastFacePrintName = hitPart.Name
				_lastFacePrintTime = now
			end
		end

		_lastHitPart   = hitPart
		_lastHitNormal = n
		_lastTargetCF  = targetCF

	else
		-- PLANE FALLBACK
		local planeCF = planeRefCF
		local n  = planeCF.UpVector.Unit
		local tR = planeCF.RightVector.Unit
		local tU = planeCF.LookVector.Unit

		local denom = ray.Direction:Dot(n)
		local hitPos: Vector3? = nil
		if math.abs(denom) > 1e-5 then
			local t = (planeCF.Position - ray.Origin):Dot(n) / denom
			if t >= 0 then hitPos = ray.Origin + ray.Direction * t end
		end
		if not hitPos then
			local ahead = cam.CFrame * CFrame.new(0, 0, -15)
			local v = ahead.Position - planeCF.Position
			hitPos = ahead.Position - n * v:Dot(n)
		end

		local oriAtHit = desiredOrientationCF(hitPos, tR, tU, n)
		applyOrientationOnly(_ghost :: Instance, oriAtHit, hitPos)

		local function snapOnPlane(pos: Vector3)
			local v = pos - planeCF.Position
			local r = math.floor(v:Dot(tR) / _gridSnap + 0.5) * _gridSnap
			local u = math.floor(v:Dot(tU) / _gridSnap + 0.5) * _gridSnap
			return planeCF.Position + tR * r + tU * u
		end

		local minR, maxR, minU, maxU = footprintRU(_ghost :: Instance, tR, tU)
		local halfR = 0.5 * (maxR - minR)
		local halfU = 0.5 * (maxU - minU)
		local centerVec = tR * (0.5 * (minR + maxR)) + tU * (0.5 * (minU + maxU))
		local phaseR = posMod(halfR, _gridSnap)
		local phaseU = posMod(halfU, _gridSnap)

		local snappedCenter = snapOnPlane(hitPos - centerVec - tR * phaseR - tU * phaseU) + tR * phaseR + tU * phaseU
		local flush = flushOffsetFromPivot(_ghost :: Instance, n)

		local tgtPos = snappedCenter + centerVec + n * (flush + FLUSH_EPS)
		targetCF = desiredOrientationCF(tgtPos, tR, tU, n)
		setGhostCF(targetCF)

		_lastHitPart   = nil
		_lastHitNormal = nil
		_lastTargetCF  = targetCF

		if _trace then
			local now = os.clock()
			if (os.clock() - _lastFacePrintTime > _facePrintThrottle) then
				print(string.format("[PreviewDBG] PLANE pos=%s yaw=%.1f snap=%.2f",
					fmtV(targetCF.Position), safeYawDegAbout(n, tR, targetCF), _gridSnap))
				_lastFacePrintTime = now
			end
		end
	end

	if targetCF then setGhostCF(targetCF) end
end

-- === Local (Studio) placement (optional) ====================================
local function localPlace(slot: string, id: string, cf: CFrame)
	local src = Registry.get(slot, id)
	if not src then
		warnf("[PlacementPreview] Studio local place failed: missing asset slot=%s id=%s", tostring(slot), tostring(id))
		return
	end
	local clone = src:Clone()
	if clone:IsA("Model") then
		ensurePrimaryPart(clone)
		clone:PivotTo(cf)
	else
		(clone :: BasePart).CFrame = cf
	end
	for _, p in ipairs(collectParts(clone)) do
		p.Anchored = true
		p.CanCollide = true
	end
	clone.Parent = getCreatorFolder() or Workspace
end

-- === Public API ==============================================================

-- Config setters / getters
function Preview.setStyle(s: "HIGHLIGHT" | "NEON" | "OPAQUE") _style = s end
function Preview.setSnap(studs: number) if typeof(studs) == "number" and studs >= 0 then _gridSnap = studs end end
function Preview.bumpSnap(delta: number) if typeof(delta) == "number" then _gridSnap = math.max(0, (_gridSnap or 0) + delta) end end
function Preview.getSnap(): number return _gridSnap end
function Preview.setDebug(on: boolean) _debug = not not on end
function Preview.setTrace(on: boolean) _trace = not not on end
function Preview.setServerOnly(on: boolean) _serverOnly = not not on end
function Preview.setGridTopFaceOnly(on: boolean) _gridTopFaceOnly = not not on end
function Preview.setAllowPitchRollOnGrid(on: boolean) _allowPitchRollOnGrid = not not on end
function Preview.setForcePath(path: "AUTO" | "GRID" | "LEGACY") _forcePath = path end

-- Promotion tuning
function Preview.setPreferPlacedOnBaseHit(on: boolean) _preferPlacedOnBaseHit = not not on end
function Preview.setPromoteRadius(studs: number) if typeof(studs) == "number" then _promoteRadius = math.max(0, studs) end end
function Preview.setPromoteHeightTolerance(studs: number) if typeof(studs) == "number" then _promoteHeightTolerance = math.max(0, studs) end end
function Preview.setPromoteCarCreatorOnly(on: boolean) _promoteCarCreatorOnly = not not on end

-- Rotation API
function Preview.setRotationMode(mode: "WORLD" | "FACE")
	if mode == "WORLD" or mode == "FACE" then _rotMode = mode end
end
function Preview.setRotationEuler(rx: number, ry: number, rz: number)
	if typeof(rx) == "number" and typeof(ry) == "number" and typeof(rz) == "number" then
		_rotDeg = Vector3.new(rx, ry, rz)
	end
end
function Preview.bumpRotation(axis: "x" | "y" | "z", deltaDeg: number)
	if typeof(deltaDeg) ~= "number" then return end
	if axis == "x" then _rotDeg = Vector3.new(_rotDeg.X + deltaDeg, _rotDeg.Y, _rotDeg.Z)
	elseif axis == "y" then _rotDeg = Vector3.new(_rotDeg.X, _rotDeg.Y + deltaDeg, _rotDeg.Z)
	elseif axis == "z" then _rotDeg = Vector3.new(_rotDeg.X, _rotDeg.Y, _rotDeg.Z + deltaDeg) end
end
function Preview.resetRotation() _rotDeg = Vector3.new(0,0,0) end
function Preview.getRotationEuler(): Vector3 return _rotDeg end

-- Manual remote injection (if your events live outside the usual tree)
function Preview.setRemoteEvents(gridRE: RemoteEvent?, legacyRE: RemoteEvent?)
	_placeRE_grid   = gridRE   or _placeRE_grid
	_placeRE_legacy = legacyRE or _placeRE_legacy
	_wiredRemotes = (_placeRE_grid ~= nil) or (_placeRE_legacy ~= nil)
	if _debug then
		dprint("[PlaceDBG] InjectRemotes grid=%s legacy=%s",
			_placeRE_grid and _placeRE_grid:GetFullName() or "nil",
			_placeRE_legacy and _placeRE_legacy:GetFullName() or "nil")
	end
end

-- Back-compat yaw-only rotate
function Preview.rotate(deltaDeg: number?)
	local d = tonumber(deltaDeg) or _yawStepDeg
	_rotDeg = Vector3.new(_rotDeg.X, _rotDeg.Y + d, _rotDeg.Z)
end

function Preview.begin(slot: "Body" | "Tires" | "Weapons" | "Chassis", id: string)
	Preview.cancel()
	tryWireRemotes()

	local src = Registry.get(slot, id)
	if not src then
		warnf("[PlacementPreview] asset not found for slot=%s id=%s", tostring(slot), tostring(id))
		return
	end

	_slot   = slot
	_id     = id
	_rotDeg = Vector3.new(0,0,0)

	_ghost = cloneAsGhost(src)
	_lastTargetCF  = nil
	_lastHitPart   = nil
	_lastHitNormal = nil
	_lastTR, _lastTU = nil, nil

	_connUpdate = RunService.RenderStepped:Connect(updateLoop)

	-- Latch a snapshot *then* commit so the server sees the same transform you previewed
	_connClick = UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
		if processed then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 then
			local rayParams = buildRayParams()
			local clickRay = getCursorRay()

			local reRes: RaycastResult? = nil
			local rePart: BasePart? = nil
			local reNorm: Vector3? = nil

			if clickRay then
				reRes = Workspace:Raycast(clickRay.Origin, clickRay.Direction.Unit * RAY_DIST, rayParams)
				if reRes and reRes.Instance and reRes.Instance:IsA("BasePart") then
					rePart = reRes.Instance :: BasePart
					reNorm = reRes.Normal and reRes.Normal.Unit or nil
				end
			end

			_snapCF, _snapHitPart, _snapHitNormal = _lastTargetCF, _lastHitPart, _lastHitNormal

			if rePart then
				_snapHitPart   = rePart
				_snapHitNormal = reNorm
			end

			if clickRay and reRes and rePart and isBasePlane(rePart) then
				local proPart, proNorm, proCF = promoteBaseHitToPlaced(clickRay, reRes, rayParams)
				if proPart then
					_snapHitPart   = proPart
					_snapHitNormal = proNorm
					if proCF then _snapCF = proCF end
				end
			end

			if _debug or _trace then
				local function partInfo(p: BasePart?): string
					if not p then return "nil" end
					local canQ = (typeof(p.CanQuery) == "boolean") and p.CanQuery or true
					local base = getBuildPlanePart()
					local isBase = (p == base)
					return string.format("%s [CanQuery=%s, Anchored=%s, isBase=%s]",
						p:GetFullName(), tostring(canQ), tostring(p.Anchored), tostring(isBase))
				end

				print(string.format(
					"[PlaceDBG] CLICK reRay=%s normal=%s | lastHit=%s | adopted snapHit=%s",
					rePart and partInfo(rePart) or "nil",
					reNorm and string.format("(%.3f,%.3f,%.3f)", reNorm.X, reNorm.Y, reNorm.Z) or "nil",
					partInfo(_lastHitPart),
					partInfo(_snapHitPart)
					))
			end

			Preview.commit(true)
		end
	end)

	if _debug then
		print(("[PreviewDBG] BEGIN slot=%s id=%s snap=%.2f style=%s rotMode=%s rot=(%.1f,%.1f,%.1f)")
			:format(tostring(_slot), tostring(_id), _gridSnap, tostring(_style), tostring(_rotMode), _rotDeg.X, _rotDeg.Y, _rotDeg.Z))
	end
end

function Preview.cancel()
	if _connUpdate then _connUpdate:Disconnect(); _connUpdate = nil end
	if _connClick  then _connClick:Disconnect();  _connClick  = nil end
	if _ghost then _ghost:Destroy(); _ghost = nil end
	_lastTargetCF  = nil
	_lastHitPart   = nil
	_lastHitNormal = nil
	_lastTR, _lastTU = nil, nil
	_snapCF, _snapHitPart, _snapHitNormal = nil, nil, nil
	_slot, _id = nil, nil
end

-- Decide path and fire. Returns true if a remote was fired, false otherwise.
function Preview.commit(useSnapshot: boolean?): boolean
	tryWireRemotes()

	local targetCF   = (useSnapshot and _snapCF) or _lastTargetCF
	local hitPart    = (useSnapshot and _snapHitPart) or _lastHitPart
	local hitNormal  = (useSnapshot and _snapHitNormal) or _lastHitNormal

	if _debug then
		print(string.format("[PlaceDBG] SNAP? %s | lastCF=%s | snapCF=%s | lastHit=%s | snapHit=%s",
			tostring(useSnapshot),
			fmtCF(_lastTargetCF),
			fmtCF(_snapCF),
			_lastHitPart and _lastHitPart:GetFullName() or "nil",
			_snapHitPart and _snapHitPart:GetFullName() or "nil"))
	end

	if not _ghost or not _slot or not _id then
		warn("[PlacementPreview] commit ignored: no active ghost/asset")
		return false
	end
	if not targetCF then
		warn("[PlacementPreview] commit ignored: no target transform")
		return false
	end

	local planeCF = getBuildPlaneCF()
	local n  = planeCF.UpVector.Unit
	local tR = planeCF.RightVector.Unit
	local tU = planeCF.LookVector.Unit

	local hitBaseTop = hitIsBuildPlaneTop(hitPart, hitNormal)
	local hasPitchOrRoll = (math.abs(_rotDeg.X) > 1e-4) or (math.abs(_rotDeg.Z) > 1e-4)

	local useGridAuto = (_forcePath == "GRID") or (_forcePath == "AUTO" and hitBaseTop)
	if _forcePath == "LEGACY" then useGridAuto = false end

	local willUseGrid = useGridAuto and (not hasPitchOrRoll or not _allowPitchRollOnGrid)

	local yawForGrid = math.floor(((safeYawDegAbout(n, tR, targetCF) % 360) + 0.5))
	local rel = targetCF.Position - planeCF.Position
	local gx  = math.floor(rel:Dot(tR) / math.max(_gridSnap, 1e-6) + 0.5)
	local gz  = math.floor(rel:Dot(tU) / math.max(_gridSnap, 1e-6) + 0.5)
	local rot = (yawForGrid) % 360

	local pathChosen: "GRID" | "LEGACY" = willUseGrid and "GRID" or "LEGACY"

	dprint("[PlaceDBG] COMMIT%s path=%s force=%s baseTop=%s pitchRoll=%s allowPRgrid=%s gx=%d gz=%d rot=%d hit=%s",
		useSnapshot and " SNAP" or "", pathChosen, _forcePath, tostring(hitBaseTop),
		tostring(hasPitchOrRoll), tostring(_allowPitchRollOnGrid),
		gx, gz, rot, hitPart and hitPart:GetFullName() or "nil")

	if _trace then
		print(string.format("[PlaceDBG] targetCF=%s | planeCF.pos=%s | rel=%s",
			fmtCF(targetCF), fmtV(planeCF.Position), fmtV(rel)))
	end

	if pathChosen == "GRID" then
		if _placeRE_grid then
			if _trace then
				print(string.format("[PlaceDBG] FireServer GRID -> %s :: (%s, %s, gx=%d, gz=%d, rot=%d)",
					_placeRE_grid:GetFullName(), tostring(_slot), tostring(_id), gx, gz, rot))
			end
			_placeRE_grid:FireServer(_slot :: any, _id :: any, gx, gz, rot)
			Preview.cancel()
			return true
		end
		if _serverOnly then
			warn("[PlacementPreview] GRID path selected but RequestPlacePart RemoteEvent not available. Aborting (serverOnly=true).")
			return false
		end
		-- fallthrough if serverOnly=false
	else -- LEGACY
		if _placeRE_legacy then
			if _trace then
				print(string.format("[PlaceDBG] FireServer LEGACY -> %s :: (%s, %s, cf=%s, hit=%s)",
					_placeRE_legacy:GetFullName(), tostring(_slot), tostring(_id),
					fmtCF(targetCF), hitPart and hitPart:GetFullName() or "nil"))
			end
			_placeRE_legacy:FireServer(_slot :: any, _id :: any, targetCF, hitPart)
			Preview.cancel()
			return true
		end
		if _serverOnly then
			warn("[PlacementPreview] LEGACY path selected but CarCreatorPlaceRequest RemoteEvent not available. Aborting (serverOnly=true).")
			return false
		end
	end

	if not _serverOnly and RunService:IsStudio() then
		warn("[PlacementPreview] No placement RemoteEvent available; placing locally for Studio preview (not replicated).")
		localPlace(_slot :: any, _id :: any, targetCF)
		Preview.cancel()
		return true
	end

	return false
end

-- Accessors
function Preview.getGhost(): Instance? return _ghost end
function Preview.getGhostPivotCF(): CFrame?
	if not _ghost then return nil end
	if _ghost:IsA("Model") then return _ghost:GetPivot() end
	if _ghost:IsA("BasePart") then return _ghost.CFrame end
	return nil
end
function Preview.setGhostCFrame(cf: CFrame)
	if not _ghost then return end
	if _ghost:IsA("Model") then _ghost:PivotTo(cf) else (_ghost :: BasePart).CFrame = cf end
	_lastTargetCF = cf
end

function Preview.getLastHitInfo(): (BasePart?, Vector3?)
	return _lastHitPart, _lastHitNormal
end

function Preview.getLastTargetCF(): CFrame?
	return _lastTargetCF
end

-- === BindableEvents (optional UI hooks) =====================================
local function wireOptionalUI()
	local Events = ReplicatedStorage:FindFirstChild("Events")
	if not Events then return end
	local BE = Events:FindFirstChild("BindableEvents")
	if not BE then return end

	local setSnap = BE:FindFirstChild("CarCreatorSetGridSnap")
	if setSnap and setSnap:IsA("BindableEvent") then
		setSnap.Event:Connect(function(studs: number)
			if typeof(studs) == "number" and studs >= 0 then _gridSnap = studs end
		end)
	end

	local setDbg  = BE:FindFirstChild("CarCreatorSetPreviewDebug")
	if setDbg and setDbg:IsA("BindableEvent") then
		setDbg.Event:Connect(function(on: boolean) _debug = not not on end)
	end

	local setTrace  = BE:FindFirstChild("CarCreatorSetPreviewTrace")
	if setTrace and setTrace:IsA("BindableEvent") then
		setTrace.Event:Connect(function(on: boolean) _trace = not not on end)
	end

	local setRotMode = BE:FindFirstChild("CarCreatorSetRotationMode")
	if setRotMode and setRotMode:IsA("BindableEvent") then
		setRotMode.Event:Connect(function(mode: string)
			if mode == "WORLD" or mode == "FACE" then _rotMode = mode end
		end)
	end

	local setRotEuler = BE:FindFirstChild("CarCreatorSetRotationEuler")
	if setRotEuler and setRotEuler:IsA("BindableEvent") then
		setRotEuler.Event:Connect(function(v: Vector3)
			if typeof(v) == "Vector3" then _rotDeg = Vector3.new(v.X, v.Y, v.Z) end
		end)
	end

	local bumpRot = BE:FindFirstChild("CarCreatorBumpRotation")
	if bumpRot and bumpRot:IsA("BindableEvent") then
		bumpRot.Event:Connect(function(axis: string, deltaDeg: number)
			if typeof(deltaDeg) ~= "number" then return end
			if axis == "x" or axis == "X" then _rotDeg = Vector3.new(_rotDeg.X + deltaDeg, _rotDeg.Y, _rotDeg.Z)
			elseif axis == "y" or axis == "Y" then _rotDeg = Vector3.new(_rotDeg.X, _rotDeg.Y + deltaDeg, _rotDeg.Z)
			elseif axis == "z" or axis == "Z" then _rotDeg = Vector3.new(_rotDeg.X, _rotDeg.Y, _rotDeg.Z + deltaDeg) end
		end)
	end

	local resetRot = BE:FindFirstChild("CarCreatorResetRotation")
	if resetRot and resetRot:IsA("BindableEvent") then
		resetRot.Event:Connect(function() _rotDeg = Vector3.new(0,0,0) end)
	end

	local setServerOnly = BE:FindFirstChild("CarCreatorSetServerOnly")
	if setServerOnly and setServerOnly:IsA("BindableEvent") then
		setServerOnly.Event:Connect(function(on: boolean) _serverOnly = not not on end)
	end

	local setGridTop = BE:FindFirstChild("CarCreatorSetGridTopFaceOnly")
	if setGridTop and setGridTop:IsA("BindableEvent") then
		setGridTop.Event:Connect(function(on: boolean) _gridTopFaceOnly = not not on end)
	end

	local setForce = BE:FindFirstChild("CarCreatorSetForcePath")
	if setForce and setForce:IsA("BindableEvent") then
		setForce.Event:Connect(function(path: string)
			if path == "GRID" or path == "LEGACY" or path == "AUTO" then _forcePath = path end
		end)
	end

	-- Promotion toggles
	local setPreferPlaced = BE:FindFirstChild("CarCreatorSetPreferPlacedOnBaseHit")
	if setPreferPlaced and setPreferPlaced:IsA("BindableEvent") then
		setPreferPlaced.Event:Connect(function(on: boolean) _preferPlacedOnBaseHit = not not on end)
	end

	local setPromoteRadius = BE:FindFirstChild("CarCreatorSetPromoteRadius")
	if setPromoteRadius and setPromoteRadius:IsA("BindableEvent") then
		setPromoteRadius.Event:Connect(function(studs: number)
			if typeof(studs) == "number" then _promoteRadius = math.max(0, studs) end
		end)
	end
end

wireOptionalUI()
return Preview
