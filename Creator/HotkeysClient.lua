local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService  = game:GetService("UserInputService")

local Events     = ReplicatedStorage:WaitForChild("Events")
local RemoteEvents = Events:WaitForChild("RemoteEvents")
local UndoRE = RemoteEvents:WaitForChild("CarCreatorUndoRequest") :: RemoteEvent
local RedoRE = RemoteEvents:WaitForChild("CarCreatorRedoRequest") :: RemoteEvent

UserInputService.InputBegan:Connect(function(input: InputObject, processed: boolean)
	if processed then return end
	local ctrl = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
	if not ctrl then return end

	if input.KeyCode == Enum.KeyCode.Z then
		UndoRE:FireServer()
	elseif input.KeyCode == Enum.KeyCode.Y then
		RedoRE:FireServer()
	end
end)
