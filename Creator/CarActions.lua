-- CarActions.lua (grid-first)
-- Purpose: drive placement preview; remove click-to-swap chassis behavior.

local Store    = require(script.Parent.CarCreatorStore)
local Registry = require(script.Parent.CarAssetRegistry)
local Preview  = require(script.Parent.PlacementPreview)

local Actions = {}

-- ===== Grid-first placement API =============================================

function Actions.beginPlacement(slot: "Body"|"Tires"|"Chassis"|"Weapons", id: string)
	if not slot or not id or id == "" then return end
	Preview.begin(slot :: any, id)
end

function Actions.commitPlacement()
	Preview.commit()
end

function Actions.cancelPlacement()
	Preview.cancel()
end

function Actions.rotate(deltaDeg: number?)
	Preview.rotate(deltaDeg)
end

function Actions.setSnap(studs: number)
	Preview.setSnap(studs)
end

-- ===== Legacy UI helpers (kept for compatibility; no-op equip semantics) ====
-- These let existing UI continue to function, but they DO NOT swap chassis.
-- They only open the preview for that item on the grid.

function Actions.setEquipped(slot: "Body"|"Tires"|"Chassis"|"Weapons", id: string?)
	-- Optional: keep Store in sync for UI that still reads it (stats panes, etc.)
	Store.updateEquipped(slot, id or false)
end

function Actions.unequip(slot: "Body"|"Tires"|"Chassis"|"Weapons")
	Store.updateEquipped(slot, false)
end

function Actions.swapChassis(id: string)
	-- Redirect legacy chassis selection into placement preview (no instant swap).
	if not id or id == "" then return end
	Preview.begin("Chassis" :: any, id)
end

return Actions
