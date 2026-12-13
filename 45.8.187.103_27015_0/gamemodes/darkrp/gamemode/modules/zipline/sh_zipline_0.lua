-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/zipline/sh_zipline.lua
DarkRP.Zipline = DarkRP.Zipline or {}
DarkRP.Zipline.tCables = DarkRP.Zipline.tCables or {}

local BLOCKED_KEYS = bit.bor(
	IN_ATTACK,
	IN_ATTACK2,
	IN_RELOAD,
	IN_USE,
	IN_DUCK,
	IN_JUMP
)

function DarkRP.Zipline.GetCable(pPlayer)
	return pPlayer:GetNWEntity("DarkRP:Zipline")
end

function DarkRP.Zipline.IsRiding(pPlayer)
	return IsValid(DarkRP.Zipline.GetCable(pPlayer))
end

function DarkRP.Zipline.GetLine(eCable)
	local vecStart = eCable:GetPos()
	local vecDelta = eCable:GetEndPos() - vecStart
	return vecStart, vecDelta:GetNormalized(), vecDelta:Length()
end

-- A pole stands on vecFoot, its arm turned poleYaw away from vecTarget.
-- bMirrored negates it: seen from opposite ends, both arms share a side.
function DarkRP.Zipline.GetPolePlacement(vecFoot, vecTarget, bMirrored)
	local tConfig = DarkRP.Config["zipline"]
	local tAnchor = tConfig["anchor"]
	local fScale = tConfig["poleScale"]
	local vecFlat = vecTarget - vecFoot
	vecFlat.z = 0
	vecFlat:Normalize()

	local angPole = vecFlat:Angle()
	local fYaw = tConfig["poleYaw"]
	angPole.y = angPole.y + (bMirrored and -fYaw or fYaw)

	local vecArm = angPole:Forward()
	local vecOrigin = vecFoot - vecArm * tAnchor["foot"] * fScale
	local vecAnchor = vecOrigin + vecArm * tAnchor["forward"] * fScale
	vecAnchor.z = vecAnchor.z + tAnchor["up"] * fScale
	return vecOrigin, angPole, vecAnchor
end

function DarkRP.Zipline.GetAnchors(vecFootStart, vecFootEnd)
	local fcPlacement = DarkRP.Zipline.GetPolePlacement
	local _, _, vecStart = fcPlacement(vecFootStart, vecFootEnd)
	local _, _, vecEnd = fcPlacement(vecFootEnd, vecFootStart, true)
	return vecStart, vecEnd
end

-- Returns an error message when a pole cannot stand on this trace.
function DarkRP.Zipline.GetGroundError(tTrace)
	local fMinNormal = DarkRP.Config["zipline"]["minGroundNormal"]
	if tTrace.HitNormal.z < fMinNormal then
		return "Posez le poteau sur le sol."
	end
end

local function IsPathClear(pPlayer, vecStart, vecEnd)
	local tConfig = DarkRP.Config["zipline"]
	local vecAxis = (vecEnd - vecStart):GetNormalized()
	local vecInset = vecAxis * tConfig["margin"]
	local vecHang = Vector(0, 0, tConfig["hangHeight"])
	local vecMins, vecMaxs = pPlayer:GetHull()

	local tTrace = util.TraceHull({
		start = vecStart + vecInset - vecHang,
		endpos = vecEnd - vecInset - vecHang,
		mins = vecMins,
		maxs = vecMaxs,
		mask = MASK_PLAYERSOLID_BRUSHONLY,
	})
	return not tTrace.Hit
end

-- Shared with the tool preview, which must refuse what the server refuses.
function DarkRP.Zipline.GetPlacementError(pPlayer, vecFootStart, vecFootEnd)
	local tConfig = DarkRP.Config["zipline"]
	local fcAnchors = DarkRP.Zipline.GetAnchors
	local vecStart, vecEnd = fcAnchors(vecFootStart, vecFootEnd)
	local vecCable = vecEnd - vecStart
	if vecCable:Length2D() < tConfig["minLength"] then
		return "Les deux poteaux sont trop proches."
	end
	if vecCable:Length() > tConfig["maxLength"] then
		return "Les deux poteaux sont trop éloignés."
	end
	if not IsPathClear(pPlayer, vecStart, vecEnd) then
		return "Un obstacle coupe le trajet de la tyrolienne."
	end
end

-- Returns the closest rideable point of any cable within fMaxDistance.
-- bAnyCable also finds the cables too short to ride, for the removal tool.
function DarkRP.Zipline.FindNearest(vecFrom, fMaxDistance, bAnyCable)
	local tConfig = DarkRP.Config["zipline"]
	local fMargin = bAnyCable and 0 or tConfig["margin"]
	local fMinLength = bAnyCable and 0 or tConfig["minLength"]
	local fBestSqr = fMaxDistance * fMaxDistance
	local eBest, vecBest

	for eCable in pairs(DarkRP.Zipline.tCables) do
		if not IsValid(eCable) then continue end

		local vecStart, vecAxis, fLength = DarkRP.Zipline.GetLine(eCable)
		if fLength < fMinLength then continue end

		local fAlong = (vecFrom - vecStart):Dot(vecAxis)
		fAlong = math.Clamp(fAlong, fMargin, fLength - fMargin)
		local vecPoint = vecStart + vecAxis * fAlong
		local fDistanceSqr = vecFrom:DistToSqr(vecPoint)
		if fDistanceSqr < fBestSqr then
			fBestSqr = fDistanceSqr
			eBest = eCable
			vecBest = vecPoint
		end
	end

	return eBest, vecBest
end

local function IsNotPlayer(eEnt)
	return not eEnt:IsPlayer()
end

function DarkRP.Zipline.TraceRider(pPlayer, vecFrom, vecTo)
	local vecMins, vecMaxs = pPlayer:GetHull()
	return util.TraceHull({
		start = vecFrom,
		endpos = vecTo,
		mins = vecMins,
		maxs = vecMaxs,
		mask = MASK_PLAYERSOLID,
		filter = IsNotPlayer,
	})
end

function DarkRP.Zipline.TraceSight(vecFrom, vecTo)
	return util.TraceLine({
		start = vecFrom,
		endpos = vecTo,
		mask = MASK_PLAYERSOLID,
		filter = IsNotPlayer,
	})
end

-- Shared with the occlusion, which must see what the chase camera sees.
-- fSpeed is the share of maxSpeed. Returns the pivot and the wanted position.
function DarkRP.Zipline.GetCameraTarget(pPlayer, angEyes, fSpeed)
	local tView = DarkRP.Config["zipline"]["camera"]
	local vecPivot = pPlayer:GetPos()
	vecPivot.z = vecPivot.z + tView["pivotUp"]

	local fBack = tView["back"] * (1 + fSpeed * tView["stretch"])
	local vecTarget = vecPivot - angEyes:Forward() * fBack
		+ angEyes:Right() * tView["side"]
		+ angEyes:Up() * tView["up"]
	return vecPivot, vecTarget
end

-- The direction is read from the speed, not stored: prediction replays it.
-- Forward steers toward the aim, which also turns the rider around.
local function GetDirection(oMove, fSpeed, vecAxis)
	if oMove:KeyDown(IN_FORWARD) or math.abs(fSpeed) < 1 then
		local vecAim = oMove:GetMoveAngles():Forward()
		return vecAim:Dot(vecAxis) >= 0 and 1 or -1
	end
	return fSpeed >= 0 and 1 or -1
end

local function StepSpeed(oMove, fSpeed, vecAxis, fDelta)
	local tConfig = DarkRP.Config["zipline"]
	fSpeed = fSpeed - tConfig["gravity"] * vecAxis.z * fDelta
	fSpeed = fSpeed - fSpeed * math.abs(fSpeed) * tConfig["drag"] * fDelta

	if oMove:KeyDown(IN_BACK) then
		return math.Approach(fSpeed, 0, tConfig["brakeAccel"] * fDelta)
	end

	local iDirection = GetDirection(oMove, fSpeed, vecAxis)
	if fSpeed * iDirection >= tConfig["cruiseSpeed"] then return fSpeed end
	return fSpeed + iDirection * tConfig["motorAccel"] * fDelta
end

-- Position and speed come from the move data, which prediction restores:
-- a Lua field here would drift on every replayed tick.
hook.Add("Move", "DarkRP:Zipline:Move", function(pPlayer, oMove)
	local eCable = DarkRP.Zipline.GetCable(pPlayer)
	if not IsValid(eCable) then return end

	local tConfig = DarkRP.Config["zipline"]
	local vecStart, vecAxis, fLength = DarkRP.Zipline.GetLine(eCable)

	local vecOrigin = oMove:GetOrigin()
	local vecHang = Vector(0, 0, tConfig["hangHeight"])
	local vecOnCable = vecOrigin + vecHang
	local fAlong = (vecOnCable - vecStart):Dot(vecAxis)
	if SERVER then
		local vecLine = vecStart + vecAxis * fAlong
		local fDrift = vecOnCable:Distance(vecLine)
		if DarkRP.Zipline.CheckRider(pPlayer, fDrift) then return end
	end

	local fDelta = FrameTime()
	local fMaxSpeed = tConfig["maxSpeed"]
	local fSpeed = oMove:GetVelocity():Dot(vecAxis)
	fSpeed = StepSpeed(oMove, fSpeed, vecAxis, fDelta)
	fSpeed = math.Clamp(fSpeed, -fMaxSpeed, fMaxSpeed)

	local fLow = tConfig["margin"]
	local fHigh = fLength - fLow
	local fNext = math.Clamp(fAlong + fSpeed * fDelta, fLow, fHigh)
	local bAtEnd = fNext <= fLow and fSpeed < 0
		or fNext >= fHigh and fSpeed > 0

	local vecTarget = vecStart + vecAxis * fNext - vecHang
	local tTrace = DarkRP.Zipline.TraceRider(pPlayer, vecOrigin, vecTarget)
	-- An obstacle holds the rider on the cable: only an end releases.
	if tTrace.Hit and not tTrace.StartSolid then
		vecTarget = tTrace.HitPos
		fSpeed = 0
	end

	if bAtEnd then
		local fExit = tConfig["exitSpeed"]
		fSpeed = math.Clamp(fSpeed, -fExit, fExit)
	end

	oMove:SetVelocity(vecAxis * fSpeed)
	oMove:SetOrigin(vecTarget)

	if SERVER and bAtEnd then
		DarkRP.Zipline.ReachEnd(pPlayer)
	end
	return true
end)

hook.Add("StartCommand", "DarkRP:Zipline:StartCommand", function(pPlayer, oCmd)
	if not DarkRP.Zipline.IsRiding(pPlayer) then return end
	oCmd:RemoveKey(BLOCKED_KEYS)
end)

hook.Add("PlayerSwitchWeapon", "DarkRP:Zipline:PlayerSwitchWeapon", function(pPlayer)
	if DarkRP.Zipline.IsRiding(pPlayer) then return true end
end)

hook.Add("CalcMainActivity", "DarkRP:Zipline:CalcMainActivity", function(pPlayer)
	if not DarkRP.Zipline.IsRiding(pPlayer) then return end
	return ACT_MP_JUMP, -1
end)

