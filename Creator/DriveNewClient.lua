--local DebugL = require(game.ReplicatedStorage.Scripts.DebugLocal.PrintLocal)
-- MOVE THIS OUT OF LOCAL

local player = game.Players.LocalPlayer
local character = player.Character or player.CharacterAdded:Wait()  -- Get the player's character or wait for it to load
local humanoid = character:WaitForChild("Humanoid")  -- Wait for the humanoid to exist in the character
local connection = nil  -- Store connection to event listeners


local function setCharacterTransparency(transparency)
	for _, part in pairs(character:GetDescendants()) do
		if part:IsA("BasePart") or part:IsA("Decal") or part:IsA("MeshPart") then
			part.Transparency = transparency
		end
	end
end

humanoid.Seated:Connect(function(active, seatPart)
	-- Disconnect the previous connection if it exists
	if connection ~= nil then 
		connection:Disconnect() 
		connection = nil 
	end

	-- Ensure seatPart exists and is a VehicleSeat
	if seatPart == nil then 
		print("Seat part is nil. Exiting.")
		return 
	end

	if seatPart.Name ~= "VehicleSeat" then 
		print("Not a VehicleSeat. Exiting.")
		return 
	end

	print("Seated in a VehicleSeat")  -- Debugging message to ensure it gets this far
	
setCharacterTransparency(1)
	
	local attachmentFL = seatPart.Parent.Part.AttachmentFL
	local attachmentFR = seatPart.Parent.Part.AttachmentFR
	
	local cylindricalBL = seatPart.Parent.WheelBL.CylindricalConstraint
	local cylindricalBR = seatPart.Parent.WheelBR.CylindricalConstraint
	
	local maxAngularVelocity = seatPart.MaxSpeed/(seatPart.Parent.WheelBR.Size.Y/2) --seat maxspeed/(tire size/2) iot radius

	-- Connect to the seatPart's changed event
	connection = seatPart.Changed:Connect(function(property)
		--connection = DebugL.Connect(seatPart, "Changed", function(property)
		print("Property Changed: " .. property)  -- Debugging message to ensure prop change

		if property == "SteerFloat" then
			local orientation = Vector3.new(0, -(seatPart.SteerFloat * seatPart.TurnSpeed)-90, 90) --(z,-1*(y = steerfloat * turnspeed)-offset, 90 (offset))
			attachmentFL.Orientation = orientation
			attachmentFR.Orientation = orientation
			
			print("SteerFloat: " .. seatPart.SteerFloat)  -- Print the SteerFloat

		elseif property == "ThrottleFloat" then
			local torque = math.abs(seatPart.ThrottleFloat) * seatPart.Torque
			if torque == 0 then torque = 10000
				
			end
			cylindricalBL.MotorMaxTorque = torque
			cylindricalBR.MotorMaxTorque = torque
			
			local angularVelocity = math.sign(seatPart.ThrottleFloat) * maxAngularVelocity
			
			cylindricalBL.AngularVelocity = angularVelocity
			cylindricalBR.AngularVelocity = angularVelocity
			
			print("ThrottleFloat: " .. seatPart.ThrottleFloat)  -- Print the ThrottleFloat
			
		else
		end
	end)
end)