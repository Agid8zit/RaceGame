local Store = {}

local _state = {
	activeCategory = "Chassis",
	equipped = {
		Body = nil, Tires = nil, Chassis = nil, Weapons = nil,
	},
	mode = "Select", -- Select | Move | Rotate | Scale | Place
}

local _subs = {}

function Store.get() return _state end

function Store.set(partial)
	for k,v in pairs(partial) do _state[k] = v end
	for _,fn in ipairs(_subs) do fn(_state) end
end

function Store.updateEquipped(slot, id)
	_state.equipped[slot] = id
	for _,fn in ipairs(_subs) do fn(_state) end
end

function Store.subscribe(fn)
	table.insert(_subs, fn)
	return function()
		for i=#_subs,1,-1 do if _subs[i]==fn then table.remove(_subs,i) break end end
	end
end

return Store
