-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/drive/shared/sh_pain.lua
-- Shared so client prediction and the server agree on the speed.
hook.Add("SetupMove", "DarkRP:Drive:SetupMove", function(pPlayer, mMove)
	local tConfig = DarkRP.Config["drive"]

	if pPlayer:Health() >= tConfig["painHealth"] then return end

	if mMove:GetMaxClientSpeed() > tConfig["painSpeed"] then
		mMove:SetMaxClientSpeed(tConfig["painSpeed"])
	end
end)

if CLIENT then
	-- The slow above leaves no other sign: says why the player cannot run.
	DarkRP.Library.AddStatusBanner("drive_pain", {
		iOrder = 15,
		sIcon = "heart",
		tIconColor = { "ui", "warn" },
		fnContent = function(pLocal)
			if not pLocal:Alive() then return end
			local iPainHealth = DarkRP.Config["drive"]["painHealth"]
			if pLocal:Health() >= iPainHealth then return end
			return "Blessé", "Vous ne pouvez plus courir, faites-vous soigner"
		end,
	})
end

