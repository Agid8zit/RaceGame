-- CarCreatorBuildValidator.lua  (ModuleScript)
-- Validator that mirrors the server’s gather-time exclusions:
--  - Ignores build helpers like 'origin', 'GhostPreview', Highlight adorners, etc.
--  - Counts only parts that would actually be spawned.
--  - Optional reject list for truly banned items (kept separate from ignore list).

local M = {}

-- ===== Rules =================================================================
M.Rules = {
	-- Only parts that PASS filters are counted against MaxParts.
	MaxParts = 3000,

	-- Names to ignore entirely (helpers, previews, adorners). These will NOT cause rejection.
	IgnoreNames = {
		["origin"]       = true,
		["GhostPreview"] = true,
		["GhostHighlight"] = true,
	},

	-- Classes to ignore (they are not game geometry to spawn)
	IgnoreClasses = {
		["Highlight"]        = true,
		["SelectionBox"]     = true,
		["SurfaceAppearance"]= true,
		["Texture"]          = true,
		["Decal"]            = true,
		["Beam"]             = true,
		["Attachment"]       = true,
		["WeldConstraint"]   = true,
		["BallSocketConstraint"] = true,
		["HingeConstraint"]  = true,
		["Motor6D"]          = true,
		["Motor"]            = true,
		["BodyMover"]        = true, -- legacy group catch
	},

	-- Truly banned names (rare). If present (and not ignored), we reject.
	RejectNames = {
		-- Put real bans here if needed, e.g. ["ExploitPart"] = true,
	},
}

-- ===== Helpers ===============================================================
local function isIgnored(inst: Instance): boolean
	-- ignore by class
	if M.Rules.IgnoreClasses[inst.ClassName] then return true end
	-- ignore by helper name
	if M.Rules.IgnoreNames[inst.Name] then return true end
	return false
end

local function isRejectedByName(inst: Instance): boolean
	return M.Rules.RejectNames[inst.Name] == true
end

-- ===== Validation ============================================================
-- Note: We treat the given buildFolder as the *editor* root (e.g., Workspace/"Car Creator").
-- We only count instances that would actually be spawned (i.e., not ignored by gather step).
function M.validate(buildFolder: Instance, player: Player): (boolean, string?)
	if not buildFolder or not buildFolder.Parent then
		return false, "no build root"
	end

	local partCount = 0

	for _, d in ipairs(buildFolder:GetDescendants()) do
		-- Skip helpers / non-geometry
		if isIgnored(d) then
			continue
		end

		-- Hard reject only for truly banned names
		if isRejectedByName(d) then
			return false, ("contains banned item named '%s'"):format(d.Name)
		end

		-- Count only geometry that would spawn
		if d:IsA("BasePart") then
			partCount += 1
		end
	end

	if partCount > M.Rules.MaxParts then
		return false, ("too many parts (%d > %d)"):format(partCount, M.Rules.MaxParts)
	end

	return true, nil
end

return M
