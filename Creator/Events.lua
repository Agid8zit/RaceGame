local RS = game:GetService("ReplicatedStorage")
local Actions = require(script.Parent.Parent.Core.CarActions)

local Events = {}
local ok, E = pcall(function() return RS:WaitForChild("Events", 2) end)
if ok and E then
	local BE = E:FindFirstChild("BindableEvents")
	if BE then
		local pick = BE:FindFirstChild("CarCreatorSelectChassis")
		if pick then
			pick.Event:Connect(function(chassisId: string)
				Actions.swapChassis(chassisId)
			end)
		end
	end
end

return Events
