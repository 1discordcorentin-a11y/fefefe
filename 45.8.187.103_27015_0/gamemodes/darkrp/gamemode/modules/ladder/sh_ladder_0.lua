-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/ladder/sh_ladder.lua
DarkRP.Ladder = DarkRP.Ladder or {}
DarkRP.Ladder.tLadders = DarkRP.Ladder.tLadders or {}
-- Bumped when a ladder appears or goes: drops every clearance cache.
DarkRP.Ladder.iVersion = DarkRP.Ladder.iVersion or 0

local FOOT_MARGIN = 8
local WALL_PROBE = 8
local FLOOR_PROBE = 16
local MIN_WALL_DOT = 0.9
local MIN_FLOOR_NORMAL = 0.7
local SWIM_WATER_LEVEL = 2
local STICK_GAIN = 10
-- World and props, never players or NPCs standing in front of the wall.
local MASK_WALL = bit.band(MASK_SOLID, bit.bnot(CONTENTS_MONSTER))

local function GetWallFoot(vecHit, vecNormal)
	local vecFace = Vector(vecNormal.x, vecNormal.y, 0)
	vecFace:Normalize()
	local tWall = util.TraceLine({
		start = vecHit + vecFace * WALL_PROBE,
		endpos = vecHit - vecFace * WALL_PROBE,
		mask = MASK_WALL,
	})
	if not tWall.Hit or tWall.StartSolid then
		return nil, nil, "Visez une paroi verticale."
	end
	if tWall.HitNormal:Dot(vecFace) < MIN_WALL_DOT then
		return nil, nil, "Visez une paroi verticale."
	end

	local vecWall = tWall.HitPos
	local vecProbe = vecWall + vecFace * FLOOR_PROBE
	local fDrop = DarkRP.Config["ladder"]["footDrop"]
	local tFloor = util.TraceLine({
		start = vecProbe,
		endpos = vecProbe - Vector(0, 0, fDrop),
		mask = MASK_WALL,
	})
	local fFootZ = tFloor.Hit and tFloor.HitPos.z or vecWall.z
	local vecBase = Vector(vecWall.x, vecWall.y, fFootZ)
	return vecBase, vecFace, nil, tWall.Entity
end

-- Thin rungs sit close to other parts: the probe starts nearer the surface
-- when a farther start lands inside a solid.
local FREE_PROBES = {
	16,
	8,
	2,
	0.5,
}
-- A probe stopped farther than this from the aim met something else first.
local FREE_TOLERANCE_SQR = 4 * 4

local function GetFreeFoot(vecHit, vecNormal)
	local tSurface
	for _, fProbe in ipairs(FREE_PROBES) do
		tSurface = util.TraceLine({
			start = vecHit + vecNormal * fProbe,
			endpos = vecHit - vecNormal * WALL_PROBE,
			mask = MASK_WALL,
		})
		local bNear = tSurface.HitPos:DistToSqr(vecHit) <= FREE_TOLERANCE_SQR
		if tSurface.Hit and not tSurface.StartSolid and bNear then
			return tSurface.HitPos, nil, nil, tSurface.Entity
		end
	end
	-- Some prop collision models never answer the probe: the aimed point
	-- from the superadmin's own trace is kept as is.
	return vecHit
end

-- Foot of the first click and the entity it stands on. On a wall it snaps
-- down to the floor and keeps the flat normal facing out of the wall.
-- Anywhere else (floor, slope, rungs of a decorative ladder) it stays where
-- aimed and the top decides the facing. Shared with the tool preview.
function DarkRP.Ladder.GetFoot(vecHit, vecNormal)
	local fMaxWallNormal = DarkRP.Config["ladder"]["maxWallNormal"]
	if math.abs(vecNormal.z) <= fMaxWallNormal then
		return GetWallFoot(vecHit, vecNormal)
	end
	return GetFreeFoot(vecHit, vecNormal)
end

-- Facing the climber, flat. A free foot faces away from the top.
local function GetFace(vecDelta, vecWallFace)
	if vecWallFace then return vecWallFace end

	local vecFace = Vector(-vecDelta.x, -vecDelta.y, 0)
	if vecFace:IsZero() then return end
	vecFace:Normalize()
	return vecFace
end

local function GetLeanError(fLean, vecFace)
	local tConfig = DarkRP.Config["ladder"]
	if not vecFace then
		return "Décalez le sommet du pied ou posez le pied contre un mur."
	end
	if math.abs(fLean) > tConfig["maxLean"] then
		return "L'échelle est trop inclinée."
	end
end

local function GetLengthError(fLength)
	local tConfig = DarkRP.Config["ladder"]
	if fLength < tConfig["minLength"] then
		return "L'échelle est trop courte."
	end
	if fLength > tConfig["maxLength"] then
		return "L'échelle est trop longue."
	end
end

-- Angles and length from the foot to the aimed top, or nil and an error.
-- Forward faces the climber, Up runs along the rungs. The top is kept in
-- the plane of the facing so the ladder never twists sideways.
function DarkRP.Ladder.GetPlacement(vecBase, vecWallFace, vecTop)
	local vecDelta = vecTop - vecBase
	if vecDelta.z <= 0 then
		return nil, nil, "Visez le sommet plus haut que le pied."
	end

	local vecFace = GetFace(vecDelta, vecWallFace)
	local fOut = vecFace and vecDelta:Dot(vecFace) or 0
	local fLean = math.deg(math.atan2(fOut, vecDelta.z))
	local fLength = math.sqrt(fOut * fOut + vecDelta.z * vecDelta.z)
	-- Only a wall knows which way a straight ladder faces.
	local fSnapLean = DarkRP.Config["ladder"]["snapLean"]
	if vecWallFace and math.abs(fLean) < fSnapLean then
		fLean = 0
		fLength = vecDelta.z
	end

	local sError = GetLeanError(fLean, vecFace)
	sError = sError or GetLengthError(fLength)
	if sError then return nil, nil, sError end
	return Angle(fLean, vecFace:Angle().y, 0), fLength
end

-- Origin distance off the rungs where the hull just touches them.
local function GetTouchOffset(pPlayer, angLadder)
	local _, vecMaxs = pPlayer:GetHull()
	local fLean = math.rad(angLadder.p)
	local fOverhang = math.max(vecMaxs.z * math.sin(fLean), 0)
	return vecMaxs.x * math.cos(fLean) + fOverhang
end

-- Ladders never move once spawned: their frame is copied into plain
-- numbers, rebuilt only when a ladder appears, goes or is resized.
local tFrames = {}
local iFramesVersion = -1

local function BuildFrame(eLadder)
	local angLadder = eLadder:GetAngles()
	local vecPos = eLadder:GetPos()
	local vecForward = angLadder:Forward()
	local vecRight = angLadder:Right()
	local vecUp = angLadder:Up()
	local fLean = math.rad(angLadder.p)
	return {
		eLadder = eLadder,
		fLength = eLadder:GetLength(),
		fCosLean = math.cos(fLean),
		fSinLean = math.sin(fLean),
		px = vecPos.x, py = vecPos.y, pz = vecPos.z,
		fx = vecForward.x, fy = vecForward.y, fz = vecForward.z,
		rx = vecRight.x, ry = vecRight.y, rz = vecRight.z,
		ux = vecUp.x, uy = vecUp.y, uz = vecUp.z,
	}
end

local function GetFrames()
	if iFramesVersion == DarkRP.Ladder.iVersion then return tFrames end
	iFramesVersion = DarkRP.Ladder.iVersion
	tFrames = {}
	for eLadder in pairs(DarkRP.Ladder.tLadders) do
		if IsValid(eLadder) then tFrames[#tFrames + 1] = BuildFrame(eLadder) end
	end
	return tFrames
end

-- Whether the origin stands on the rungs of a frame, relative position
-- given in numbers.
local function IsOnFrame(tFrame, dx, dy, dz, vecMaxs, tConfig)
	local fAlong = dx * tFrame.ux + dy * tFrame.uy + dz * tFrame.uz
	if fAlong < -FOOT_MARGIN then return end
	if fAlong > tFrame.fLength + FOOT_MARGIN then return end
	-- Any hull overlapping the rungs grabs them, like a Source ladder.
	local fAcross = dx * tFrame.rx + dy * tFrame.ry + dz * tFrame.rz
	local fHalfSpan = tConfig["width"] * 0.5 + vecMaxs.x
	if math.abs(fAcross) > fHalfSpan then return end

	local fOff = dx * tFrame.fx + dy * tFrame.fy + dz * tFrame.fz
	local fTouch = vecMaxs.x * tFrame.fCosLean
		+ math.max(vecMaxs.z * tFrame.fSinLean, 0)
	-- Near the top the rungs are also reached from the ledge behind them.
	local bTop = fAlong >= tFrame.fLength - tConfig["topExit"]
	local fBehind = bTop and -tConfig["topCatch"] or 0
	if fOff < fBehind or fOff > fTouch + tConfig["reach"] then return end
	return fOff, fAlong, fAcross
end

-- Runs per player per tick near a ladder: pure arithmetic, no engine
-- call per ladder. Far ones are cut by the distance to their rung line.
local function FindLadder(pPlayer, vecOrigin)
	local tConfig = DarkRP.Config["ladder"]
	local _, vecMaxs = pPlayer:GetHull()
	local fSlack = vecMaxs.x * 2 + vecMaxs.z + tConfig["reach"]
		+ tConfig["width"] * 0.5 + tConfig["topCatch"] + FOOT_MARGIN
	local ox, oy, oz = vecOrigin.x, vecOrigin.y, vecOrigin.z

	local fClearanceSqr = math.huge
	for _, tFrame in ipairs(GetFrames()) do
		local dx, dy, dz = ox - tFrame.px, oy - tFrame.py, oz - tFrame.pz
		local fAlong = dx * tFrame.ux + dy * tFrame.uy + dz * tFrame.uz
		fAlong = math.Clamp(fAlong, 0, tFrame.fLength)
		local cx = dx - tFrame.ux * fAlong
		local cy = dy - tFrame.uy * fAlong
		local cz = dz - tFrame.uz * fAlong
		local fDistance = math.sqrt(cx * cx + cy * cy + cz * cz) - fSlack
		if fDistance > 0 then
			fClearanceSqr = math.min(fClearanceSqr, fDistance * fDistance)
			continue
		end
		fClearanceSqr = 0

		local fOff, fRung, fAcross =
			IsOnFrame(tFrame, dx, dy, dz, vecMaxs, tConfig)
		if fOff and IsValid(tFrame.eLadder) then
			return tFrame.eLadder, fOff, fRung, fAcross
		end
	end
	return nil, fClearanceSqr
end

-- Far from every ladder the search is skipped until the player has
-- walked the clearance or a ladder appears, goes or is resized.
local tClearance = setmetatable({}, { __mode = "k" })

local function FindLadderCached(pPlayer, vecOrigin)
	local tCache = tClearance[pPlayer]
	if tCache and tCache.iVersion == DarkRP.Ladder.iVersion
		and vecOrigin:DistToSqr(tCache.vecOrigin) < tCache.fClearanceSqr then
		return
	end

	local eLadder, fOff, fAlong, fAcross = FindLadder(pPlayer, vecOrigin)
	if eLadder or fOff <= 0 then
		tClearance[pPlayer] = nil
		return eLadder, fOff, fAlong, fAcross
	end

	tCache = tCache or {}
	tCache.iVersion = DarkRP.Ladder.iVersion
	tCache.vecOrigin = vecOrigin
	tCache.fClearanceSqr = fOff
	tClearance[pPlayer] = tCache
end

-- Swimmers hold jump to stay up: in water it climbs instead of letting go.
local function IsSwimming(pPlayer)
	return pPlayer:WaterLevel() >= SWIM_WATER_LEVEL
end

-- Flat walking direction, zero when no key is held.
local function GetFlatWish(oMove)
	local angMove = oMove:GetMoveAngles()
	local vecWish = angMove:Forward() * oMove:GetForwardSpeed()
		+ angMove:Right() * oMove:GetSideSpeed()
	vecWish.z = 0
	vecWish:Normalize()
	return vecWish
end

local function IsAtTop(eLadder, fAlong)
	local fTopExit = DarkRP.Config["ladder"]["topExit"]
	return fAlong > eLadder:GetLength() - fTopExit
end

-- In the air the rungs catch the player like a Source ladder. On the
-- ground walking toward them grabs them, and walking off the ledge over
-- the top steps onto them instead of falling.
local function WantsLadder(pPlayer, oMove, eLadder, tGrab)
	if oMove:KeyDown(IN_JUMP) and not IsSwimming(pPlayer) then
		return false
	end

	local vecVelocity = oMove:GetVelocity()
	local fDetach = DarkRP.Config["ladder"]["detachSpeed"]
	local vecFace = eLadder:GetAngles():Forward()
	if vecVelocity:Dot(vecFace) > fDetach and vecVelocity.z > 0 then
		return false
	end
	if not pPlayer:IsOnGround() then return tGrab.fOff >= 0 end

	local fToward = GetFlatWish(oMove):Dot(tGrab.vecFlatFace)
	if fToward < -0.5 then return tGrab.fOff >= 0 end
	return fToward > 0.5 and IsAtTop(eLadder, tGrab.fAlong)
end

local function GetSign(fValue)
	if fValue > 0 then return 1 end
	if fValue < 0 then return -1 end
	return 0
end

local function GetClimbDirection(pPlayer, oMove, vecFlatFace)
	local iClimb = GetSign(oMove:GetForwardSpeed())
	-- Walking forward with the back to the rungs always climbs down.
	if iClimb > 0 and GetFlatWish(oMove):Dot(vecFlatFace) > 0.5 then
		return -1
	end
	local fLookDown = DarkRP.Config["ladder"]["lookDownPitch"]
	if oMove:GetMoveAngles().p > fLookDown then iClimb = -iClimb end
	if iClimb == 0 and oMove:KeyDown(IN_JUMP) and IsSwimming(pPlayer) then
		iClimb = 1
	end
	return iClimb
end

-- Along the rungs, then either over the ledge or back against the rungs,
-- centered on them.
local function GetClimbVelocity(pPlayer, oMove, eLadder, tGrab)
	local tConfig = DarkRP.Config["ladder"]
	local angLadder = eLadder:GetAngles()
	local iClimb = GetClimbDirection(pPlayer, oMove, tGrab.vecFlatFace)
	-- Another module may speed a climber up (a weapon card).
	local fBoost = hook.Run("DarkRP:Ladder:ClimbSpeedMultiplier", pPlayer)
	local fSpeed = tConfig["climbSpeed"] * (fBoost or 1)
	local vecVelocity = angLadder:Up() * iClimb * fSpeed

	local bTop = IsAtTop(eLadder, tGrab.fAlong)
	if iClimb > 0 and bTop then
		return vecVelocity - tGrab.vecFlatFace * fSpeed
	end

	-- Stepping down from the ledge clears it at climbing speed.
	local fStick = (bTop and iClimb < 0) and fSpeed or tConfig["stickSpeed"]
	local fTouch = GetTouchOffset(pPlayer, angLadder)
	local fCorrection = (fTouch - tGrab.fOff) * STICK_GAIN
	fCorrection = math.Clamp(fCorrection, -fStick, fStick)
	local fCenter = -tGrab.fAcross * STICK_GAIN
	fCenter = math.Clamp(fCenter, -fStick, fStick)
	return vecVelocity + angLadder:Forward() * fCorrection
		+ angLadder:Right() * fCenter
end

local function TraceClimber(pPlayer, vecFrom, vecTo)
	return util.TraceHull({
		start = vecFrom,
		endpos = vecTo,
		mins = pPlayer:OBBMins(),
		maxs = pPlayer:OBBMaxs(),
		mask = MASK_PLAYERSOLID,
		filter = pPlayer,
	})
end

-- Vertical then flat, so the ledge only lets the climber over once
-- the feet clear it. Returns the vertical trace.
local function MoveClimber(pPlayer, oMove, vecVelocity, fTopZ)
	local fDelta = FrameTime()
	local vecOrigin = oMove:GetOrigin()
	local fTargetZ = vecOrigin.z + vecVelocity.z * fDelta
	fTargetZ = math.min(fTargetZ, math.max(fTopZ, vecOrigin.z))

	local vecUp = Vector(vecOrigin.x, vecOrigin.y, fTargetZ)
	local tVertical = TraceClimber(pPlayer, vecOrigin, vecUp)
	local vecStep = tVertical.HitPos

	local vecFlat = Vector(vecVelocity.x, vecVelocity.y, 0) * fDelta
	local tFlat = TraceClimber(pPlayer, vecStep, vecStep + vecFlat)
	oMove:SetOrigin(tFlat.HitPos)
	oMove:SetVelocity(vecVelocity)
	return tVertical
end

local function PlayStep(pPlayer, fZ)
	if not IsFirstTimePredicted() then return end

	local fLastZ = pPlayer.fLadderStepZ
	local fDistance = DarkRP.Config["ladder"]["stepDistance"]
	if fLastZ and math.abs(fZ - fLastZ) < fDistance then return end
	pPlayer.fLadderStepZ = fZ

	local tSteps = DarkRP.Constants.Sounds["ladderStep"]
	pPlayer:EmitSound(tSteps[math.random(#tSteps)], 70)
end

local function GetTopZ(eLadder)
	local vecTop = eLadder:GetPos()
		+ eLadder:GetAngles():Up() * eLadder:GetLength()
	return vecTop.z + 2
end

-- Origin and velocity live in the move data so prediction replays them.
hook.Add("Move", "DarkRP:Ladder:Move", function(pPlayer, oMove)
	-- Runs per player per tick: no placed ladder costs a single lookup.
	if next(DarkRP.Ladder.tLadders) == nil then return end
	if pPlayer:GetMoveType() ~= MOVETYPE_WALK then return end
	local vecOrigin = oMove:GetOrigin()
	local eLadder, fOff, fAlong, fAcross = FindLadderCached(pPlayer, vecOrigin)
	if not eLadder then return end
	if not pPlayer:Alive() or pPlayer:InVehicle() then return end
	if DarkRP.Zipline.IsRiding(pPlayer) then return end

	local tConfig = DarkRP.Config["ladder"]
	local tGrab = {
		fOff = fOff,
		fAlong = fAlong,
		fAcross = fAcross,
		vecFlatFace = Angle(0, eLadder:GetAngles().y, 0):Forward(),
	}
	-- Behind the rungs (on the ledge) a jump stays a normal jump.
	local bJumpOff = oMove:KeyPressed(IN_JUMP) and not IsSwimming(pPlayer)
	if bJumpOff and fOff >= 0 and not pPlayer:IsOnGround() then
		local vecJump = tGrab.vecFlatFace * tConfig["jumpOffSpeed"]
		vecJump.z = tConfig["jumpUpSpeed"]
		oMove:SetVelocity(vecJump)
		return
	end
	if not WantsLadder(pPlayer, oMove, eLadder, tGrab) then return end

	pPlayer:SetGroundEntity(NULL)
	local vecVelocity = GetClimbVelocity(pPlayer, oMove, eLadder, tGrab)
	local fTopZ = GetTopZ(eLadder)
	local tVertical = MoveClimber(pPlayer, oMove, vecVelocity, fTopZ)

	-- Landing ends the climb: walking away then lets go of the rungs.
	local bLanded = vecVelocity.z < 0 and tVertical.Hit
		and tVertical.HitNormal.z > MIN_FLOOR_NORMAL
	if bLanded then
		pPlayer:SetGroundEntity(tVertical.Entity)
	end
	if vecVelocity.z ~= 0 and not bLanded then
		PlayStep(pPlayer, oMove:GetOrigin().z)
	end
	return true
end)

