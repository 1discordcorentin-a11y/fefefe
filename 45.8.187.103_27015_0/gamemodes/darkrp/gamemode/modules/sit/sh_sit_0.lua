-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/sit/sh_sit.lua
-- Ported from "The Sit Anywhere Script" by Xerasin (workshop 108176967).
DarkRP.Sit = DarkRP.Sit or {}

local vecDown = Vector(0, 0, -15000)
local vecLift = Vector(0, 0, 5)

-- Samples floor and walls in a ring around vecPos. bSimple returns true
-- on the first open direction, otherwise the full profile.
function DarkRP.Sit.GetAreaProfile(vecPos, iResolution, bSimple)
	local tFilter = player.GetAll()
	local tOpen = {}
	local tByAngle = {}
	local fSmallestHorizontal = 90000
	local fWallAngle = nil
	local fAngleStep = 360 / iResolution

	for fAngle = 0, 360 - fAngleStep, fAngleStep do
		local fRad = math.rad(fAngle)
		local vecDir = Vector(math.cos(fRad), math.sin(fRad), 0)

		local vecStart = vecPos + vecDir * 20 + vecLift
		local tTrace = util.QuickTrace(vecStart, vecDown, tFilter)
		local tHorizontal = util.QuickTrace(vecPos + vecLift, vecDir * 1000,
			tFilter)
		local fDown = tTrace.StartPos:Distance(tTrace.HitPos)
		local fSide = tHorizontal.StartPos:Distance(tHorizontal.HitPos)
		tTrace.HorizontalTrace = tHorizontal
		tTrace.ang = fAngle

		local bFloorOpen = not tTrace.Hit or fDown > 14
		local bSideOpen = not tHorizontal.Hit or fSide > 20
		if bFloorOpen and bSideOpen then
			if bSimple then return true end
			tOpen[#tOpen + 1] = tTrace
		end

		if fSide < fSmallestHorizontal
			and (not tHorizontal.Hit or fSide > 3) then
			fSmallestHorizontal = fSide
			fWallAngle = fAngle
		end

		tByAngle[fAngle] = tTrace
	end

	if bSimple then return false end
	return tOpen, tByAngle, fWallAngle, fSmallestHorizontal
end

-- Whether a seated body fits at yaw fAngle: clear behind and to the side.
function DarkRP.Sit.CheckValidAngForSit(vecPos, angSurface, fAngle)
	local fRad = math.rad(fAngle)
	local vecDir = Vector(math.cos(fRad), math.sin(fRad), 0)
	local vecBack = vecPos - vecDir * 19.5
	local vecForward = angSurface:Forward()
	local tFilter = player.GetAll()

	local tBack = util.TraceLine({
		start = vecBack + vecForward * 5,
		endpos = vecBack + vecForward * -160,
		filter = tFilter,
	})

	local vecSide = vecPos + vecLift
	local tSide = util.TraceLine({
		start = vecSide,
		endpos = vecSide - vecDir * 1600,
		filter = tFilter,
	})

	return tSide.StartPos:Distance(tSide.HitPos) > 20
		and tBack.StartPos:Distance(tBack.HitPos) > 14
end

-- Same tilt rule on both realms so the client never offers a refused sit.
function DarkRP.Sit.IsFlatEnough(vecNormal)
	local angSurface = vecNormal:Angle() + Angle(-270, 0, 0)
	local fMaxTilt = DarkRP.Config["sit"]["maxSurfaceTilt"]
	return math.abs(angSurface.pitch) <= fMaxTilt
end

-- Whether the trace hits the world or a physics prop. Returns a bool and
-- the seat parent (the world for a world hit).
function DarkRP.Sit.IsValidSurface(pPlayer, tTrace)
	if not IsValid(pPlayer) or not istable(tTrace) then return false end
	if not tTrace.Hit then return false end

	local tConfig = DarkRP.Config["sit"]
	local fDistance = tTrace.HitPos:Distance(tTrace.StartPos)
	if fDistance > tConfig["maxTraceDistance"] then return false end

	if tTrace.HitWorld then
		return true, game.GetWorld()
	end

	local eHit = tTrace.Entity
	if not IsValid(eHit) then return false end
	if not tConfig["classWhitelist"][eHit:GetClass()] then return false end

	return true, eHit
end

-- Poses come from the ActMod/DynaBase animation models, missing ones
-- fall back to the default vehicle or crouch pose.
local SEQUENCES = {
	["sit"] = "Amod_Mixamo_sit",
	["sitDown"] = "Amod_Mixamo_sit_to_stand_reversed",
	["standUp"] = "Amod_Mixamo_sit_to_stand",
	["ground"] = "amod_laydown_sit",
	["groundFallback"] = "pose_ducking_02",
}

-- Per model cache: a lookup per frame per player is too costly.
DarkRP.Sit.Sequences = {}

-- Returns the sequence index (-1 when missing) and its duration.
function DarkRP.Sit.GetSequence(pPlayer, sKey)
	local sModel = pPlayer:GetModel()
	local tCache = DarkRP.Sit.Sequences[sModel]
	if not tCache then
		tCache = {}
		DarkRP.Sit.Sequences[sModel] = tCache
	end

	local tSequence = tCache[sKey]
	if not tSequence then
		local iSequence = pPlayer:LookupSequence(SEQUENCES[sKey]) or -1
		local fDuration = 0
		if iSequence >= 0 then
			fDuration = pPlayer:SequenceDuration(iSequence)
		end
		tSequence = {
			iSequence = iSequence,
			fDuration = fDuration,
		}
		tCache[sKey] = tSequence
	end
	return tSequence.iSequence, tSequence.fDuration
end

-- The Ground NWBool and the SeatedAt, StandAt NWFloats are read by every
-- client to draw the same sit pose and frame.
function DarkRP.Sit.IsPodSeated(pPlayer)
	if not pPlayer:InVehicle() then return false end
	return pPlayer:GetNWFloat("DarkRP:Sit:SeatedAt", 0) > 0
end

-- Out of the pod before the stand up NWFloats arrive on this client.
function DarkRP.Sit.IsLeavingSeat(pPlayer)
	if pPlayer:InVehicle() then return false end
	return pPlayer:GetNWFloat("DarkRP:Sit:SeatedAt", 0) > 0
end

function DarkRP.Sit.IsStandingUp(pPlayer)
	local fStart = pPlayer:GetNWFloat("DarkRP:Sit:StandAt", 0)
	if fStart <= 0 then return false end

	local _, fDuration = DarkRP.Sit.GetSequence(pPlayer, "standUp")
	return CurTime() < fStart + fDuration
end

local function FreezeMove(oMove)
	oMove:SetSideSpeed(0)
	oMove:SetForwardSpeed(0)
	oMove:SetUpSpeed(0)
end

-- Ground sit: jump stripped, duck forced, no move unless duck is held to
-- crawl. Jumping, leaving walk, a vehicle or death stands up.
hook.Add("SetupMove", "DarkRP:Sit:SetupMove", function(pPlayer, oMove)
	if DarkRP.Sit.IsStandingUp(pPlayer) then
		local iBlocked = bit.bor(IN_JUMP, IN_DUCK)
		oMove:SetButtons(bit.band(oMove:GetButtons(), bit.bnot(iBlocked)))
		FreezeMove(oMove)
		return
	end

	if not pPlayer:GetNWBool("DarkRP:Sit:Ground", false) then return end

	local iButtons = oMove:GetButtons()

	local bStandUp = bit.band(iButtons, IN_JUMP) == IN_JUMP
		or pPlayer:GetMoveType() ~= MOVETYPE_WALK
		or pPlayer:InVehicle()
		or not pPlayer:Alive()

	if bStandUp then
		if SERVER then
			pPlayer:SetNWBool("DarkRP:Sit:Ground", false)
		end
		return
	end

	local bCrawl = bit.band(iButtons, IN_DUCK) == IN_DUCK

	iButtons = bit.band(bit.bor(iButtons, IN_DUCK), bit.bnot(IN_JUMP))

	if bCrawl then
		iButtons = bit.band(bit.bor(iButtons, IN_WALK), bit.bnot(IN_SPEED))
		oMove:SetButtons(iButtons)
		return
	end

	oMove:SetButtons(iButtons)
	FreezeMove(oMove)
end)

-- Sets the cycle from a shared start time so every client shows the
-- same frame.
local function PlayAt(pPlayer, iSequence, fCycle)
	pPlayer:SetCycle(fCycle)
	return ACT_MP_SWIM, iSequence
end

local function GroundActivity(pPlayer, vecVelocity)
	if vecVelocity:Length2DSqr() >= 1 then return end

	local iSequence = DarkRP.Sit.GetSequence(pPlayer, "ground")
	if iSequence < 0 then
		iSequence = DarkRP.Sit.GetSequence(pPlayer, "groundFallback")
	end
	if iSequence >= 0 then
		return ACT_MP_SWIM, iSequence
	end
end

local function SeatActivity(pPlayer, fNow)
	local fSeatedAt = pPlayer:GetNWFloat("DarkRP:Sit:SeatedAt", 0)
	local fElapsed = fNow - fSeatedAt

	local iDown, fDown = DarkRP.Sit.GetSequence(pPlayer, "sitDown")
	if iDown >= 0 and fDown > 0 and fElapsed < fDown then
		return PlayAt(pPlayer, iDown, math.max(fElapsed, 0) / fDown)
	end

	local iSit, fSit = DarkRP.Sit.GetSequence(pPlayer, "sit")
	if iSit < 0 or fSit <= 0 then return end
	return PlayAt(pPlayer, iSit, ((fElapsed - fDown) / fSit) % 1)
end

local function StandActivity(pPlayer, fNow, fStandAt)
	local iSequence, fDuration = DarkRP.Sit.GetSequence(pPlayer, "standUp")
	local fElapsed = fNow - fStandAt
	if iSequence < 0 or fDuration <= 0 or fElapsed >= fDuration then
		return
	end
	return PlayAt(pPlayer, iSequence, math.max(fElapsed, 0) / fDuration)
end

local function CalcMainActivity(pPlayer, vecVelocity)
	local fNow = CurTime()

	local fStandAt = pPlayer:GetNWFloat("DarkRP:Sit:StandAt", 0)
	if fStandAt > 0 then
		local iActivity, iSequence = StandActivity(pPlayer, fNow, fStandAt)
		if iActivity then return iActivity, iSequence end
	end

	-- Holds the first stand up frame instead of a standing idle flash.
	if DarkRP.Sit.IsLeavingSeat(pPlayer) then
		local iSequence = DarkRP.Sit.GetSequence(pPlayer, "standUp")
		if iSequence >= 0 then return PlayAt(pPlayer, iSequence, 0) end
	end

	if pPlayer:GetNWBool("DarkRP:Sit:Ground", false) then
		return GroundActivity(pPlayer, vecVelocity)
	end

	if DarkRP.Sit.IsPodSeated(pPlayer) then
		return SeatActivity(pPlayer, fNow)
	end
end

hook.Add("CalcMainActivity", "DarkRP:Sit:CalcMainActivity",
	CalcMainActivity)

