-- oink.industries
-- lua source: lua/autorun/darkrp_hotfix_vehicle.lua
-- Temporary prod hotfix until the build from main is deployed.
if SERVER then AddCSLuaFile() end

hook.Add("Initialize", "DarkRP:HotfixVehicle:Initialize", function()
	local tMeta = FindMetaTable("Entity")
	local fcGetTable = tMeta.GetTable
	local fcOriginal = DarkRP and DarkRP.Drive and DarkRP.Drive._OriginalEntityIsVehicle or function() return false end
	function tMeta:IsVehicle()
		local tEnt = fcGetTable(self)
		return tEnt and tEnt.IsDriveVehicle or fcOriginal(self)
	end
	print("[hotfix] Entity:IsVehicle restored for darkrp_car")
end)

