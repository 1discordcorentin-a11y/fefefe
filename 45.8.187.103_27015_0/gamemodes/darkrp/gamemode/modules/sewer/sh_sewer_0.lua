-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/sewer/sh_sewer.lua
-- Sewer module, shared realm. The network of the current map, the
-- shrink of the players inside it (applied on both realms, the client
-- predicts its own movement) and their movement: ladders, jumps, falls
-- and the friction the engine gets wrong at a small size.

DarkRP.Sewer = DarkRP.Sewer or {}
DarkRP.Sewer.PlayerScale = DarkRP.Sewer.PlayerScale or {}
DarkRP.Sewer.PlayerBase = DarkRP.Sewer.PlayerBase or {}
-- Regard number of the ladder a player holds.
DarkRP.Sewer.tClimbing = DarkRP.Sewer.tClimbing or {}
-- Emptied on every load: a road origin edited in the config applies.
DarkRP.Sewer.tRoadCache = {}

-- Air speed cap of the engine's AirAccelerate, full size.
local AIR_SPEED_CAP = 30
-- Speed the base gamemode switches from the walk to the run activity.
local RUN_ACTIVITY_SPEED = 150
-- Looked up once: the move hooks read them every tick per shrunk player.
local oAirAccelerate = GetConVar("sv_airaccelerate")
local oGravity = GetConVar("sv_gravity")
local oStopSpeed = GetConVar("sv_stopspeed")
local oFriction = GetConVar("sv_friction")
-- Street surface search above a regard: start height over the road
-- origin and trace length down.
local ROAD_TRACE_UP = 512
local ROAD_TRACE_LENGTH = 2048

function DarkRP.Sewer.MapConfig()
	return DarkRP.Config["sewer"]["maps"][game.GetMap()]
end

function DarkRP.Sewer.Network()
	local tMap = DarkRP.Sewer.MapConfig()
	if not tMap then return end
	return DarkRP.Config["sewernetwork_" .. tMap["network"]]
end

function DarkRP.Sewer.GetScale(pPlayer)
	return DarkRP.Sewer.PlayerScale[pPlayer] or 1
end

function DarkRP.Sewer.IsInside(pPlayer)
	return DarkRP.Sewer.GetScale(pPlayer) < 1
end

-- Whether a world point is inside the box around the network.
function DarkRP.Sewer.InZone(vecPos)
	local tMap = DarkRP.Sewer.MapConfig()
	if not tMap then return false end
	local tZone = tMap["zone"]
	return vecPos:WithinAABox(tZone["mins"], tZone["maxs"])
end

-- Sound level and pitch of a shrunk player's footsteps, nil at full size.
function DarkRP.Sewer.FootstepSound(pPlayer)
	if not DarkRP.Sewer.IsInside(pPlayer) then return end
	local tConfig = DarkRP.Config["sewer"]
	return tConfig["footstepLevel"], tConfig["footstepPitch"]
end

-- Full size network coordinates to the world, and back.
function DarkRP.Sewer.ToWorld(vecLocal)
	local tMap = DarkRP.Sewer.MapConfig()
	local fScale = DarkRP.Sewer.Network()["scale"]
	return LocalToWorld(vecLocal * fScale, angle_zero,
		tMap["pos"], tMap["ang"])
end

function DarkRP.Sewer.ToLocal(vecWorld)
	local tMap = DarkRP.Sewer.MapConfig()
	local fScale = DarkRP.Sewer.Network()["scale"]
	local vecLocal = WorldToLocal(vecWorld, angle_zero,
		tMap["pos"], tMap["ang"])
	return vecLocal / fScale
end

-- Street point right above a world point of the tunnels.
function DarkRP.Sewer.ToRoad(vecWorld)
	local vecOrigin = DarkRP.Sewer.MapConfig()["roadOrigin"]
	return vecOrigin + DarkRP.Sewer.ToLocal(vecWorld)
end

-- World point of a ladder top on the street. The regard height is the
-- sewer floor, the street surface is found by a trace down on the map
-- brushes only, cached since the map never moves.
function DarkRP.Sewer.RoadPos(iRegard)
	local vecCached = DarkRP.Sewer.tRoadCache[iRegard]
	if vecCached then return vecCached end

	local tRegard = DarkRP.Sewer.Network()["regards"][iRegard]
	local vecOrigin = DarkRP.Sewer.MapConfig()["roadOrigin"]
	local vecTop = Vector(vecOrigin.x + tRegard["pos"].x,
		vecOrigin.y + tRegard["pos"].y, vecOrigin.z + ROAD_TRACE_UP)
	local tTrace = util.TraceLine({
		start = vecTop,
		endpos = vecTop - Vector(0, 0, ROAD_TRACE_LENGTH),
		mask = MASK_SOLID_BRUSHONLY,
	})
	local vecPos = tTrace.Hit and not tTrace.StartSolid and tTrace.HitPos
		or vecOrigin + tRegard["pos"]
	DarkRP.Sewer.tRoadCache[iRegard] = vecPos
	return vecPos
end

-- Regard whose ladder top is nearest to a world point of the street.
function DarkRP.Sewer.NearestRegard(vecWorld)
	local vecRoad = vecWorld - DarkRP.Sewer.MapConfig()["roadOrigin"]
	local iBest, fBest
	for iRegard, tRegard in pairs(DarkRP.Sewer.Network()["regards"]) do
		local vecPos = tRegard["pos"]
		local fDist = (vecPos.x - vecRoad.x) ^ 2 + (vecPos.y - vecRoad.y) ^ 2
		if not fBest or fDist < fBest then
			iBest, fBest = iRegard, fDist
		end
	end
	return iBest, fBest and math.sqrt(fBest)
end

local function SaveBase(pPlayer)
	local vecMins, vecMaxs = pPlayer:GetHull()
	local vecDuckMins, vecDuckMaxs = pPlayer:GetHullDuck()
	local fGravity = pPlayer:GetGravity()
	return {
		vecMins = vecMins,
		vecMaxs = vecMaxs,
		vecDuckMins = vecDuckMins,
		vecDuckMaxs = vecDuckMaxs,
		vecView = pPlayer:GetViewOffset(),
		vecViewDucked = pPlayer:GetViewOffsetDucked(),
		fStep = pPlayer:GetStepSize(),
		fWalk = pPlayer:GetWalkSpeed(),
		fRun = pPlayer:GetRunSpeed(),
		fSlow = pPlayer:GetSlowWalkSpeed(),
		fMax = pPlayer:GetMaxSpeed(),
		fJump = pPlayer:GetJumpPower(),
		fGravity = fGravity == 0 and 1 or fGravity,
	}
end

-- Shrinks the hull, the eyes, the step, the speeds and the jump. Gravity
-- shrinks with the jump so a jump keeps its duration. bKeepSpeeds: the
-- spawn already set fresh speeds, only the body goes back to normal.
function DarkRP.Sewer.ApplyScale(pPlayer, fScale, bKeepSpeeds)
	local tBase = DarkRP.Sewer.PlayerBase[pPlayer]
	if fScale < 1 and not tBase then
		tBase = SaveBase(pPlayer)
		DarkRP.Sewer.PlayerBase[pPlayer] = tBase
	end
	DarkRP.Sewer.PlayerScale[pPlayer] = fScale < 1 and fScale or nil
	DarkRP.Sewer.tClimbing[pPlayer] = nil
	if not tBase then return end

	pPlayer:SetHull(tBase.vecMins * fScale, tBase.vecMaxs * fScale)
	pPlayer:SetHullDuck(tBase.vecDuckMins * fScale,
		tBase.vecDuckMaxs * fScale)
	pPlayer:SetViewOffset(tBase.vecView * fScale)
	pPlayer:SetViewOffsetDucked(tBase.vecViewDucked * fScale)
	pPlayer:SetStepSize(tBase.fStep * fScale)
	pPlayer:SetGravity(tBase.fGravity * fScale)
	if not bKeepSpeeds then
		pPlayer:SetWalkSpeed(tBase.fWalk * fScale)
		pPlayer:SetRunSpeed(tBase.fRun * fScale)
		pPlayer:SetSlowWalkSpeed(tBase.fSlow * fScale)
		pPlayer:SetMaxSpeed(tBase.fMax * fScale)
		pPlayer:SetJumpPower(tBase.fJump * fScale)
	end
	if SERVER then pPlayer:SetModelScale(fScale, 0) end
	if fScale >= 1 then DarkRP.Sewer.PlayerBase[pPlayer] = nil end
end

-- Share of a full stride at a full size speed: 1 at the walk or run
-- speed of the matching activity.
function DarkRP.Sewer.StrideShare(fFullSpeed)
	local bRun = fFullSpeed > RUN_ACTIVITY_SPEED
	local sKey = bRun and "runSpeed" or "walkSpeed"
	return fFullSpeed / DarkRP.Config[sKey]
end

-- The animations read the real speed: a shrunk player never reached the
-- run activity and moved his legs in slow motion, his feet slid. They
-- get the full size speed. Gamemode functions, not hooks: a module that
-- answers these hooks (sit, drive, emotes) keeps the last word. The
-- model scale is networked, so every client animates him the same way.
function GM:CalcMainActivity(pPlayer, vecVelocity)
	local fScale = pPlayer:GetModelScale()
	if fScale < 1 then vecVelocity = vecVelocity / fScale end
	return self.BaseClass.CalcMainActivity(self, pPlayer, vecVelocity)
end

-- The legs cycle as at full size: full size speed over the ground speed
-- of the sequence, which the shrunk model covers shrunk too.
function GM:UpdateAnimation(pPlayer, vecVelocity, fMaxGroundSpeed)
	local fScale = pPlayer:GetModelScale()
	if fScale < 1 and not pPlayer:InVehicle() then
		vecVelocity = vecVelocity / fScale
	end
	self.BaseClass.UpdateAnimation(self, pPlayer, vecVelocity, fMaxGroundSpeed)
end

-- Ladder of the shaft a player stands in, in full size network space.
local function FindLadder(vecWorld)
	local tNetwork = DarkRP.Sewer.Network()
	local fMargin = DarkRP.Config["sewer"]["ladderMargin"]
	local vecLocal = DarkRP.Sewer.ToLocal(vecWorld)
	for iRegard, tRegard in pairs(tNetwork["regards"]) do
		local vecDelta = vecLocal - tRegard["pos"]
		local vecWall = tRegard["wall"]
		local fAlong = vecDelta.x * vecWall.x + vecDelta.y * vecWall.y
		local fAcross = vecDelta.y * vecWall.x - vecDelta.x * vecWall.y
		local fHalf = tRegard["half"] + fMargin
		if math.abs(fAlong) <= fHalf
			and math.abs(fAcross) <= fHalf
			and vecLocal.z >= tRegard["zmin"] - 2
			and vecLocal.z <= tRegard["zexit"] + 4 then
			return iRegard, tRegard, vecLocal
		end
	end
end

-- Wall of a regard's ladder as a flat world direction, from the shaft
-- axis toward the rungs.
local function LadderWall(tRegard)
	local vecWall = Vector(tRegard["wall"].x, tRegard["wall"].y, 0)
	vecWall:Rotate(DarkRP.Sewer.MapConfig()["ang"])
	return vecWall
end

local function FacesLadder(angAim, tRegard)
	local vecAim = angAim:Forward()
	vecAim.z = 0
	vecAim:Normalize()
	local fMinDot = DarkRP.Config["sewer"]["ladderGrabDot"]
	return vecAim:Dot(LadderWall(tRegard)) >= fMinDot
end

-- Ladder state of a shrunk player for the hints: "climb" holding the
-- rungs, "grab" in reach of them, nil elsewhere.
function DarkRP.Sewer.LadderState(pPlayer)
	if DarkRP.Sewer.tClimbing[pPlayer] then return "climb" end
	if not DarkRP.Sewer.IsInside(pPlayer) then return end
	local iRegard, tRegard = FindLadder(pPlayer:GetPos())
	if not iRegard then return end
	if not FacesLadder(pPlayer:EyeAngles(), tRegard) then return end
	return "grab"
end

-- Forward climbs toward where the player looks, back the other way.
local function ClimbDirection(mvData)
	local iClimb = 0
	if mvData:KeyDown(IN_FORWARD) then
		iClimb = 1
	elseif mvData:KeyDown(IN_BACK) then
		iClimb = -1
	end
	local fLookDown = DarkRP.Config["sewer"]["ladderLookDownPitch"]
	if mvData:GetMoveAngles().p > fLookDown then iClimb = -iClimb end
	return iClimb
end

local function PlayLadderStep(pPlayer, fZ, fScale)
	if not IsFirstTimePredicted() then return end
	local fDistance = DarkRP.Config["sewer"]["ladderStepDistance"] * fScale
	local fLastZ = pPlayer.fSewerLadderStepZ
	if fLastZ and math.abs(fZ - fLastZ) < fDistance then return end
	pPlayer.fSewerLadderStepZ = fZ

	local tSteps = DarkRP.Constants.Sounds["ladderStep"]
	local iLevel, iPitch = DarkRP.Sewer.FootstepSound(pPlayer)
	pPlayer:EmitSound(tSteps[math.random(#tSteps)], iLevel, iPitch)
end

-- Use while facing the rungs grabs the ladder, use or jump lets go, like
-- a Source ladder. The climbing state lives on both realms, set by the
-- move code, so the client predicts it.
local function HoldsLadder(pPlayer, mvData, iRegard, tRegard, fScale)
	local tClimbing = DarkRP.Sewer.tClimbing
	if tClimbing[pPlayer] ~= iRegard then tClimbing[pPlayer] = nil end
	if not iRegard then return false end

	local bUse = mvData:KeyPressed(IN_USE)
	if not tClimbing[pPlayer] then
		if not bUse then return false end
		if not FacesLadder(mvData:GetMoveAngles(), tRegard) then return false end
		tClimbing[pPlayer] = iRegard
		pPlayer:SetGroundEntity(NULL)
		return true
	end
	if not bUse and not mvData:KeyPressed(IN_JUMP) then return true end

	tClimbing[pPlayer] = nil
	if not bUse then
		local fPush = DarkRP.Config["sewer"]["ladderJumpOffSpeed"] * fScale
		mvData:SetVelocity(LadderWall(tRegard) * -fPush)
	end
	return false
end

-- Under the lid the server takes the player out. The player is pulled
-- onto the shaft axis, else the head catches the slab at the hole edge.
local function LadderMove(pPlayer, mvData, fScale)
	local iRegard, tRegard, vecLocal = FindLadder(mvData:GetOrigin())
	-- Only the ladder reaches the top of a shaft: pushing on there goes
	-- out whatever the climbing state, the lid may stop the head early.
	local fTopReach = DarkRP.Config["sewer"]["ladderTopReach"]
	if SERVER and iRegard and mvData:KeyDown(IN_FORWARD)
		and vecLocal.z >= tRegard["zexit"] - fTopReach then
		DarkRP.Sewer.Exit(pPlayer, iRegard)
	end
	local bHolds = HoldsLadder(pPlayer, mvData, iRegard, tRegard, fScale)
	if not bHolds then return end

	local fUp = ClimbDirection(mvData) * DarkRP.Config["sewer"]["climbSpeed"]
	if fUp > 0 and vecLocal.z >= tRegard["zexit"] - 1 then
		fUp = 0
		if SERVER then DarkRP.Sewer.Exit(pPlayer, iRegard) end
	end

	local vecAxisLocal = Vector(tRegard["pos"].x, tRegard["pos"].y, vecLocal.z)
	local vecAxis = DarkRP.Sewer.ToWorld(vecAxisLocal)
	local vecOrigin = mvData:GetOrigin()
	local fDelta = FrameTime()
	local vecPull = Vector(vecAxis.x - vecOrigin.x, vecAxis.y - vecOrigin.y, 0)
	local fPull = vecPull:Length()
	if fPull > 0.01 then
		vecPull:Mul(math.min(fPull / fDelta, 90 * fScale) / fPull)
	end
	local vecVelocity = vecPull + Vector(0, 0, fUp * fScale)
	local tTrace = util.TraceHull({
		start = vecOrigin,
		endpos = vecOrigin + vecVelocity * fDelta,
		mins = pPlayer:OBBMins(),
		maxs = pPlayer:OBBMaxs(),
		filter = pPlayer,
		mask = MASK_PLAYERSOLID,
	})
	mvData:SetOrigin(tTrace.HitPos)
	mvData:SetVelocity(vecVelocity)

	-- Reaching the floor going down ends the climb.
	if fUp < 0 and tTrace.Hit and tTrace.HitNormal.z > 0.7 then
		DarkRP.Sewer.tClimbing[pPlayer] = nil
		pPlayer:SetGroundEntity(tTrace.Entity)
	elseif fUp ~= 0 then
		PlayLadderStep(pPlayer, tTrace.HitPos.z, fScale)
	end
	return true
end

-- Air control of the engine (AirAccelerate), with its cap shrunk.
local function AirControl(mvData, vecVelocity, fScale, fDelta)
	local angMove = mvData:GetMoveAngles()
	angMove.p = 0
	local vecWish = angMove:Forward() * mvData:GetForwardSpeed()
		+ angMove:Right() * mvData:GetSideSpeed()
	vecWish.z = 0
	local fWish = math.min(vecWish:Length(), mvData:GetMaxSpeed())
	if fWish <= 0.001 then return vecVelocity end

	vecWish:Normalize()
	local fCurrent = Vector(vecVelocity.x, vecVelocity.y, 0):Dot(vecWish)
	local fAdd = math.min(fWish, AIR_SPEED_CAP * fScale) - fCurrent
	if fAdd <= 0 then return vecVelocity end

	local fAccel = oAirAccelerate:GetFloat() * fWish * fDelta
	return vecVelocity + vecWish * math.min(fAccel, fAdd)
end

-- The engine lifts a player off the ground only above 140 upward: a
-- shrunk jump (200 x 0.25) was glued back to the ground. The whole air
-- phase of a shrunk player is moved here instead: jump, gravity, air
-- control, sliding, landing.
local function AirMove(pPlayer, mvData, fScale)
	local vecVelocity = mvData:GetVelocity()
	if pPlayer:OnGround() then
		if not mvData:KeyPressed(IN_JUMP) then return end
		vecVelocity.z = pPlayer:GetJumpPower()
		pPlayer:SetGroundEntity(NULL)
	end

	local fDelta = FrameTime()
	local fMultiplier = pPlayer:GetGravity()
	if fMultiplier == 0 then fMultiplier = 1 end
	local fGravity = oGravity:GetFloat() * fMultiplier
	vecVelocity = AirControl(mvData, vecVelocity, fScale, fDelta)
	vecVelocity.z = vecVelocity.z - fGravity * fDelta

	local vecOrigin = mvData:GetOrigin()
	local fLeft = fDelta
	for _ = 1, 3 do
		local tTrace = util.TraceHull({
			start = vecOrigin,
			endpos = vecOrigin + vecVelocity * fLeft,
			mins = pPlayer:OBBMins(),
			maxs = pPlayer:OBBMaxs(),
			filter = pPlayer,
			mask = MASK_PLAYERSOLID,
		})
		vecOrigin = tTrace.HitPos
		if not tTrace.Hit then break end
		fLeft = fLeft * (1 - tTrace.Fraction)
		if tTrace.HitNormal.z > 0.7 and vecVelocity.z <= 0 then
			-- The engine never sees a fall this slow: judged at full size.
			if SERVER then
				DarkRP.Sewer.Land(pPlayer, -vecVelocity.z / fScale)
			end
			vecVelocity.z = 0
			pPlayer:SetGroundEntity(tTrace.Entity)
			break
		end
		local vecNormal = tTrace.HitNormal
		vecVelocity = vecVelocity - vecNormal * vecVelocity:Dot(vecNormal)
	end
	mvData:SetOrigin(vecOrigin)
	mvData:SetVelocity(vecVelocity)
	return true
end

hook.Add("Move", "DarkRP:Sewer:Move", function(pPlayer, mvData)
	local fScale = DarkRP.Sewer.PlayerScale[pPlayer]
	if not fScale then return end
	if pPlayer:GetMoveType() ~= MOVETYPE_WALK then return end
	if LadderMove(pPlayer, mvData, fScale) then return true end
	return AirMove(pPlayer, mvData, fScale)
end)

-- sv_stopspeed is absolute: a shrunk player would brake as if he walked
-- at 100. The extra loss is given back before the engine moves.
hook.Add("SetupMove", "DarkRP:Sewer:SetupMove", function(pPlayer, mvData)
	local fScale = DarkRP.Sewer.PlayerScale[pPlayer]
	if not fScale then return end
	if not pPlayer:OnGround() then return end
	if pPlayer:GetMoveType() ~= MOVETYPE_WALK then return end

	local vecVelocity = mvData:GetVelocity()
	local fSpeed = math.sqrt(vecVelocity.x ^ 2 + vecVelocity.y ^ 2)
	if fSpeed < 0.01 then return end
	local fStop = oStopSpeed:GetFloat()
	local fFriction = oFriction:GetFloat()
	local fEngine = math.max(fSpeed, fStop)
	local fWanted = math.max(fSpeed, fScale * fStop)
	local fAdd = (fEngine - fWanted) * fFriction * FrameTime()
	if fAdd <= 0 then return end

	local fRatio = (fSpeed + fAdd) / fSpeed
	vecVelocity.x = vecVelocity.x * fRatio
	vecVelocity.y = vecVelocity.y * fRatio
	mvData:SetVelocity(vecVelocity)
end)

