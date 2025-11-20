-- StarterPlayerScripts/MainMenuInit.client.lua
local Players = game:GetService("Players")
local player  = Players.LocalPlayer
local PlayerGui = player:WaitForChild("PlayerGui")

-- Wait for the two GUIs we care about
local PlaySG  = PlayerGui:WaitForChild("Play")
local CSM_SG  = PlayerGui:WaitForChild("CarSelectMenu")
local CC_SG	  =	PlayerGui:WaitForChild("CarCreator")

-- 1) Disable EVERYTHING first, then enable only Play
for _, child in ipairs(PlayerGui:GetChildren()) do
	if child:IsA("ScreenGui") then
		child.Enabled = false
	end
end

PlaySG.Enabled = true                  -- show main menu
CSM_SG.Enabled = false                 -- keep car select hidden at boot
CC_SG.Enabled = false
local CarCreator = PlayerGui:FindFirstChild("CarCreator")
if CarCreator and CarCreator:IsA("ScreenGui") then
	CarCreator.Enabled = false
end

-- 2) Require logic modules
local playLogic = require(PlaySG:WaitForChild("Logic"))
local csmLogic  = require(CSM_SG:WaitForChild("Logic"))
local cLogic	= require(CC_SG:WaitForChild("Logic"))

-- 3) Start them (Play shows blur + sink + orbit; CSM wires handlers while hidden)
playLogic.start()
csmLogic.start()
