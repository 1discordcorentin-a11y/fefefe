-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/firefighter/water/sh_water.lua
-- Flood water depth, shared so prediction and the server agree.

local ENTITY = FindMetaTable("Entity")

-- Kept on the module table so a Lua refresh never wraps the patch twice.
DarkRP.Water.fcEngineWaterLevel = DarkRP.Water.fcEngineWaterLevel
	or ENTITY.WaterLevel

local fcEngineWaterLevel = DarkRP.Water.fcEngineWaterLevel

-- Cached bounds of eWater when the point (fX, fY) sits in its column.
local function GetColumn(eWater, fX, fY)
	if not IsValid(eWater) then return nil end

	local tWater = eWater:GetTable()
	if fX < tWater.fMinX or fX > tWater.fMaxX then return nil end
	if fY < tWater.fMinY or fY > tWater.fMaxY then return nil end

	return tWater
end

local function IsInAnyColumn(fX, fY)
	for _, eWater in ipairs(DarkRP.Water.Active) do
		if GetColumn(eWater, fX, fY) then return true end
	end

	return false
end

-- Nested like the engine: feet, then waist, then eyes under the surface.
local function VolumeLevel(eWater, fX, fY, fFeetZ, fWaistZ, fEyesZ)
	local tWater = GetColumn(eWater, fX, fY)
	if not tWater then return 0 end

	-- Feet may sink past the floor, a hand measured zone is never exact.
	local fFloorZ = tWater.fFloorZ
	if math.max(fWaistZ, fEyesZ) < fFloorZ then return 0 end

	local fSurfaceZ = eWater:GetSurfaceZ()
	if fSurfaceZ <= fFloorZ then return 0 end
	if fFeetZ > fSurfaceZ then return 0 end
	if fWaistZ > fSurfaceZ then return 1 end
	if fEyesZ > fSurfaceZ then return 2 end

	return 3
end

local function ColumnLevel(fX, fY, fFeetZ, fWaistZ, fEyesZ)
	local iLevel = 0

	for _, eWater in ipairs(DarkRP.Water.Active) do
		local iVolume = VolumeLevel(eWater, fX, fY, fFeetZ, fWaistZ, fEyesZ)
		if iVolume == 3 then return 3 end
		if iVolume > iLevel then iLevel = iVolume end
	end

	return iLevel
end

-- Same points as CGameMovement::CheckWater, from vOrigin during a move.
local function PlayerLevel(pPlayer, vOrigin)
	vOrigin = vOrigin or pPlayer:GetPos()

	local fX, fY = vOrigin.x, vOrigin.y
	if not IsInAnyColumn(fX, fY) then return 0 end

	local vMins, vMaxs
	if pPlayer:Crouching() then
		vMins, vMaxs = pPlayer:GetHullDuck()
	else
		vMins, vMaxs = pPlayer:GetHull()
	end

	local fZ = vOrigin.z
	local fFeetZ = fZ + vMins.z + 1
	local fWaistZ = fZ + (vMins.z + vMaxs.z) * 0.5
	local fEyesZ = fZ + pPlayer:GetCurrentViewOffset().z

	return ColumnLevel(fX, fY, fFeetZ, fWaistZ, fEyesZ)
end

-- Bottom, center and eyes, like the engine's own entity check.
local function EntityLevel(eEnt)
	local vCenter = eEnt:WorldSpaceCenter()

	local fX, fY = vCenter.x, vCenter.y
	if not IsInAnyColumn(fX, fY) then return 0 end

	local vMins = eEnt:WorldSpaceAABB()
	local fEyesZ = eEnt:EyePos().z

	return ColumnLevel(fX, fY, vMins.z, vCenter.z, fEyesZ)
end

-- 0 to 3 like WaterLevel(), vOrigin overrides a player's position.
function DarkRP.Water.GetLevel(eEnt, vOrigin)
	if DarkRP.Water.Active[1] == nil then return 0 end
	if eEnt:IsPlayer() then return PlayerLevel(eEnt, vOrigin) end

	return EntityLevel(eEnt)
end

function DarkRP.Water.IsPositionWet(vPos)
	local fZ = vPos.z
	return ColumnLevel(vPos.x, vPos.y, fZ, fZ, fZ) == 3
end

-- Only Lua callers see flood water here, the engine keeps its own level.
function ENTITY:WaterLevel()
	local iLevel = fcEngineWaterLevel(self)
	if iLevel == 3 then return 3 end
	if DarkRP.Water.Active[1] == nil then return iLevel end

	return math.max(iLevel, DarkRP.Water.GetLevel(self))
end

-- Swim control, shared so the client predicts the same move. Move sets the
-- wanted velocity, FinishMove reimposes its Z after the engine's gravity.
DarkRP.Water.tSwimVelocity = DarkRP.Water.tSwimVelocity or {}

hook.Add("Move", "DarkRP:Water:Move", function(pPlayer, mMove)
	-- Water first: it returns at once on the usual map with no flood.
	if DarkRP.Water.GetLevel(pPlayer, mMove:GetOrigin()) < 2
		or DarkRP.Zipline.IsRiding(pPlayer) then
		DarkRP.Water.tSwimVelocity[pPlayer] = nil
		return
	end

	local tCfgSwim = DarkRP.Config["firefighter"]["floodWater"]["swim"]
	local fSpeed = pPlayer:GetMaxSpeed() * tCfgSwim["speedScale"]

	local angMove = mMove:GetMoveAngles()
	local vWish = angMove:Forward() * mMove:GetForwardSpeed()
		+ angMove:Right() * mMove:GetSideSpeed()

	if vWish:Length() > 0 then
		vWish:Normalize()
		vWish = vWish * fSpeed
	end

	if mMove:KeyDown(IN_JUMP) then
		vWish.z = fSpeed
	elseif mMove:KeyDown(IN_DUCK) then
		vWish.z = -fSpeed
	else
		vWish.z = -tCfgSwim["sinkSpeed"]
	end

	local vVel = mMove:GetVelocity() * (1 - tCfgSwim["drag"])
		+ vWish * FrameTime() * 5
	mMove:SetVelocity(vVel)
	DarkRP.Water.tSwimVelocity[pPlayer] = vVel
end)

hook.Add("FinishMove", "DarkRP:Water:FinishMove", function(pPlayer, mMove)
	local vSwimVel = DarkRP.Water.tSwimVelocity[pPlayer]
	if not vSwimVel then return end

	local vVel = mMove:GetVelocity()
	vVel.z = vSwimVel.z
	mMove:SetVelocity(vVel)
end)

hook.Add("PlayerDisconnected", "DarkRP:Water:PlayerDisconnected",
	function(pPlayer)
		DarkRP.Water.tSwimVelocity[pPlayer] = nil
	end)

