-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/scrapdealer/sh_scrapdealer.lua
-- Scrap dealer module, shared realm. Cars spawn on their own on a timer
-- near a wks-sw_crane crane the scrapdealer job alone may drive. The job
-- dismantles them, or a stolen player car bought from its thief, into a
-- darkrp_scrap_wreck for the crusher plus loose parts for the buyer NPC.
-- Grades (config/sh_jobs.lua) speed the work up and raise the yield.

DarkRP.ScrapDealer = DarkRP.ScrapDealer or {}

DarkRP.ScrapDealer.JobId = "scrapdealer"

-- Loose parts picked up with E, carried until sold (library job bag).
DarkRP.ScrapDealer.BagId = "scrapdealer"
DarkRP.JobBag.Register(DarkRP.ScrapDealer.BagId, {
	["label"] = "Sac de pièces",
	["icon"] = "toolbox",
	["capacity"] = DarkRP.Config["scrapdealer"]["bagCapacity"],
	["order"] = 30,
})

-- The wreck spawn zone {mins, maxs, z} for the current map, or nil.
function DarkRP.ScrapDealer.GetSpawnZone()
	return DarkRP.Config["scrapdealer"]["spawnZone"][game.GetMap()]
end

-- The whole scrapyard box {mins, maxs} for the current map, or nil.
function DarkRP.ScrapDealer.GetYardZone()
	return DarkRP.Config["scrapdealer"]["yardZone"][game.GetMap()]
end

-- The crane spawn {pos, ang} for the current map, or nil.
function DarkRP.ScrapDealer.GetCranePos()
	return DarkRP.Config["scrapdealer"]["cranePos"][game.GetMap()]
end

-- The crusher spawn {pos, ang} for the current map, or nil.
function DarkRP.ScrapDealer.GetCrusherPos()
	return DarkRP.Config["scrapdealer"]["crusherPos"][game.GetMap()]
end

-- The parts buyer NPC spawn {pos, ang} for the current map, or nil.
function DarkRP.ScrapDealer.GetBuyerPos()
	return DarkRP.Config["scrapdealer"]["buyerPos"][game.GetMap()]
end

-- Whether a player current job may operate the scrapyard.
function DarkRP.ScrapDealer.IsScrapDealer(pPlayer)
	return DarkRP.Jobs ~= nil and DarkRP.Jobs.Is(pPlayer, DarkRP.ScrapDealer.JobId)
end

-- Grade index, ladder entry, xp floor, next threshold and max flag for
-- an xp total on the scrapdealer ladder.
function DarkRP.ScrapDealer.Grade(iXp)
	return DarkRP.Ranks.Resolve(DarkRP.ScrapDealer.JobId, iXp)
end

-- What a grade unlocks, as a short line for the menu.
function DarkRP.ScrapDealer.UnlocksText(tUnlocks)
	local tParts = {
		("démontage %d s"):format(tUnlocks["dismantleTime"]),
		("%d à %d pièces"):format(tUnlocks["minParts"], tUnlocks["maxParts"]),
	}
	if tUnlocks["rareChance"] > 0 then
		tParts[#tParts + 1] = ("pièces rares %d %%"):format(math.Round(tUnlocks["rareChance"] * 100))
	end
	if tUnlocks["stolenCars"] then
		tParts[#tParts + 1] = "rachat de voitures volées"
	end
	return table.concat(tParts, " · ")
end

-- Crane ladders

-- The live crane ladder props, found by model on both realms.
DarkRP.ScrapDealer.Ladders = DarkRP.ScrapDealer.Ladders or {}

hook.Add("OnEntityCreated", "DarkRP:ScrapDealer:OnEntityCreated", function(eEnt)
	-- The model is set after creation.
	timer.Simple(0, function()
		if not IsValid(eEnt) then return end
		if eEnt:GetModel() ~= DarkRP.Config["scrapdealer"]["craneLadderModel"] then return end
		DarkRP.ScrapDealer.Ladders[eEnt] = true
	end)
end)

hook.Add("EntityRemoved", "DarkRP:ScrapDealer:EntityRemoved", function(eEnt)
	DarkRP.ScrapDealer.Ladders[eEnt] = nil
	if DarkRP.ScrapDealer.tClimbing then DarkRP.ScrapDealer.tClimbing[eEnt] = nil end
end)

-- Reach around a ladder box, on the sides and past both ends.
local LADDER_REACH = 40
local LADDER_END_REACH = 48
-- Past the corner of the two reaches: no need for the exact box test.
local LADDER_FAR_REACH = 76
-- Forward push near the top so the climber steps onto the platform.
local LADDER_TOP_ZONE = 40
local LADDER_STEP_OFF_SPEED = 90
-- Gap kept between the player hull and the ladder face, and how fast a
-- climber is pulled back onto the ladder center line.
local LADDER_FACE_GAP = 2
local LADDER_PULL_RATE = 10
local PLAYER_HALF_WIDTH = 16

local oGravity = GetConVar("sv_gravity")

-- The ladder pPlayer stands against and pPlayer's position in its local
-- frame, or nil.
local function TouchedLadder(pPlayer)
	local vCenter = pPlayer:GetPos()
	vCenter.z = vCenter.z + 36
	for eLadder in pairs(DarkRP.ScrapDealer.Ladders) do
		if not IsValid(eLadder) then continue end
		local fReach = eLadder:BoundingRadius() + LADDER_FAR_REACH
		if eLadder:GetPos():DistToSqr(vCenter) > fReach * fReach then
			continue
		end
		local vLocal = eLadder:WorldToLocal(vCenter)
		local vMins, vMaxs = eLadder:OBBMins(), eLadder:OBBMaxs()
		if vLocal.x >= vMins.x - LADDER_REACH and vLocal.x <= vMaxs.x + LADDER_REACH
			and vLocal.y >= vMins.y - LADDER_REACH and vLocal.y <= vMaxs.y + LADDER_REACH
			and vLocal.z >= vMins.z - LADDER_END_REACH and vLocal.z <= vMaxs.z + LADDER_END_REACH then
			return eLadder, eLadder:WorldToLocal(pPlayer:GetPos())
		end
	end
end

-- Where pPlayer belongs on eLadder, in world space: centered across the
-- ladder, against the face on its side (the other side with bOpposite),
-- fExtraGap farther out, at its own height. Also returns the world
-- direction from that spot into the ladder.
local function LadderSpot(eLadder, vLocal, bOpposite, fExtraGap)
	local vMins, vMaxs = eLadder:OBBMins(), eLadder:OBBMaxs()
	local vMid = (vMins + vMaxs) * 0.5
	local vSpot = Vector(vMid.x, vMid.y, vLocal.z)
	local vInto = Vector()

	-- The face is across the thin side of the box.
	local sDepth = (vMaxs.x - vMins.x) < (vMaxs.y - vMins.y) and "x" or "y"
	local fOff = (vMaxs[sDepth] - vMins[sDepth]) * 0.5 + PLAYER_HALF_WIDTH
		+ LADDER_FACE_GAP + (fExtraGap or 0)
	local fSide = vLocal[sDepth] >= vMid[sDepth] and 1 or -1
	if bOpposite then fSide = -fSide end
	vSpot[sDepth] = vMid[sDepth] + fOff * fSide
	vInto[sDepth] = -fSide

	local vIntoWorld = eLadder:LocalToWorld(vInto) - eLadder:GetPos()
	vIntoWorld.z = 0
	return eLadder:LocalToWorld(vSpot), vIntoWorld:GetNormalized()
end

-- Whether angAim, seen from vPos, faces eLadder.
local function FacesLadder(vPos, angAim, eLadder)
	local vTo = eLadder:WorldSpaceCenter() - vPos
	vTo.z = 0
	local vAim = angAim:Forward()
	vAim.z = 0
	return vTo:GetNormalized():Dot(vAim:GetNormalized()) > 0.3
end

-- Climbers holding a crane ladder after Use, the ladder by player. Set by
-- the move code on both realms, so the client predicts it.
DarkRP.ScrapDealer.tClimbing = DarkRP.ScrapDealer.tClimbing or {}

-- Feet this far over or under a ladder top still reach down onto it.
local LADDER_TOP_ABOVE = 64
local LADDER_TOP_BELOW = 24
-- Feet heights under the top tried in turn when getting on from the
-- platform: the first spot free of the crane structure wins.
local LADDER_MOUNT_DROPS = { 72, 88, 104, 120, 144, 168 }
-- The player hull stays axis aligned: on a crane turned off the world
-- axes its corners reach farther, the spot is tried farther out too.
local LADDER_MOUNT_GAPS = { 0, 7, 14 }

-- The ladder whose top vFeet stands by, on the platform, and vFeet in its
-- local frame, or nil.
local function TopLadder(vFeet)
	for eLadder in pairs(DarkRP.ScrapDealer.Ladders) do
		if not IsValid(eLadder) then continue end
		local vLocal = eLadder:WorldToLocal(vFeet)
		local vMins, vMaxs = eLadder:OBBMins(), eLadder:OBBMaxs()
		if vLocal.x >= vMins.x - LADDER_REACH and vLocal.x <= vMaxs.x + LADDER_REACH
			and vLocal.y >= vMins.y - LADDER_REACH and vLocal.y <= vMaxs.y + LADDER_REACH
			and vLocal.z >= vMaxs.z - LADDER_TOP_BELOW and vLocal.z <= vMaxs.z + LADDER_TOP_ABOVE then
			return eLadder, vLocal
		end
	end
end

-- Looking down, toward the ladder or standing right over it.
local function LooksDownAt(vFeet, angAim, eLadder)
	local fPitch = DarkRP.Config["scrapdealer"]["ladderTopLookDownPitch"]
	if angAim.p < fPitch then return false end
	local vFlat = eLadder:WorldSpaceCenter() - vFeet
	vFlat.z = 0
	return vFlat:Length() <= LADDER_REACH or FacesLadder(vFeet, angAim, eLadder)
end

local function IsHullFree(pPlayer, vPos)
	local tTrace = util.TraceHull({
		start = vPos,
		endpos = vPos,
		mins = pPlayer:OBBMins(),
		maxs = pPlayer:OBBMaxs(),
		mask = MASK_PLAYERSOLID,
		filter = pPlayer,
	})
	return not tTrace.StartSolid
end

-- Free spot on the rungs under the top for a player on the platform: the
-- climbing side first (away from the platform), then the other one.
local function FindMountSpot(pPlayer, eLadder, vLocal)
	local vMins, vMaxs = eLadder:OBBMins(), eLadder:OBBMaxs()
	for _, bOpposite in ipairs({ true, false }) do
		for _, fDrop in ipairs(LADDER_MOUNT_DROPS) do
			local fZ = math.max(vMaxs.z - fDrop, vMins.z)
			local vMount = Vector(vLocal.x, vLocal.y, fZ)
			for _, fGap in ipairs(LADDER_MOUNT_GAPS) do
				local vSpot = LadderSpot(eLadder, vMount, bOpposite, fGap)
				if IsHullFree(pPlayer, vSpot) then return vSpot end
			end
		end
	end
end

-- The ladder top pPlayer looks down at from the platform and the spot on
-- its rungs, or nil.
local function MountTarget(pPlayer, vFeet, angAim)
	local eLadder, vLocal = TopLadder(vFeet)
	if not eLadder or not LooksDownAt(vFeet, angAim, eLadder) then return end
	local vSpot = FindMountSpot(pPlayer, eLadder, vLocal)
	if vSpot then return eLadder, vSpot end
end

local function CanClimb(pPlayer)
	return DarkRP.ScrapDealer.IsScrapDealer(pPlayer)
		and pPlayer:Alive() and pPlayer:GetMoveType() == MOVETYPE_WALK
		and not pPlayer:InVehicle()
end

-- The ladder pPlayer may grab from the ground (faced, under its top zone).
local function GrabbableLadder(pPlayer, vPos, angAim)
	local eLadder, vLocal = TouchedLadder(pPlayer)
	if not eLadder or eLadder:OBBMaxs().z - vLocal.z < LADDER_TOP_ZONE then return end
	if FacesLadder(vPos, angAim, eLadder) then return eLadder end
end

-- Ladder state of a scrap dealer for the Use hint: "climb" holding the
-- rungs, "descend" on the platform looking down at a ladder top, "grab"
-- on the ground facing a ladder, nil elsewhere.
function DarkRP.ScrapDealer.LadderState(pPlayer)
	if IsValid(DarkRP.ScrapDealer.tClimbing[pPlayer]) then return "climb" end
	if next(DarkRP.ScrapDealer.Ladders) == nil then return end
	if not pPlayer:OnGround() or not CanClimb(pPlayer) then return end

	local vFeet, angAim = pPlayer:GetPos(), pPlayer:EyeAngles()
	if MountTarget(pPlayer, vFeet, angAim) then return "descend" end
	if GrabbableLadder(pPlayer, vFeet, angAim) then return "grab" end
end

-- From the platform onto the rungs under the top. False when no ladder
-- top is looked down at or every spot is blocked.
local function MountFromTop(pPlayer, mMove)
	local eLadder, vSpot = MountTarget(pPlayer, mMove:GetOrigin(), mMove:GetMoveAngles())
	if not eLadder then return false end

	DarkRP.ScrapDealer.tClimbing[pPlayer] = eLadder
	pPlayer:SetGroundEntity(NULL)
	mMove:SetOrigin(vSpot)
	mMove:SetVelocity(Vector())
	return true
end

-- Use on the ground grabs the ladder faced, or the one under the platform
-- edge looked down at. There is no letting go mid climb: only the foot or
-- the platform ends it. True when this tick already placed the player.
local function HandleUse(pPlayer, mMove)
	if not mMove:KeyPressed(IN_USE) then return false end

	local tClimbing = DarkRP.ScrapDealer.tClimbing
	if tClimbing[pPlayer] or not pPlayer:OnGround() then return false end
	if MountFromTop(pPlayer, mMove) then return true end

	local eLadder = GrabbableLadder(pPlayer, mMove:GetOrigin(), mMove:GetMoveAngles())
	if not eLadder then return false end
	tClimbing[pPlayer] = eLadder
	pPlayer:SetGroundEntity(NULL)
	return false
end

-- A scrap dealer climbs a crane ladder only once grabbed with Use (from
-- the ground, or from the platform at the top): forward goes up, back
-- goes down, straight on the ladder center line, no strafe, jump nor
-- crouch, no falling. Walking into a ladder no longer grabs it, but one
-- falling past the rungs under the top is caught.
hook.Add("SetupMove", "DarkRP:ScrapDealer:SetupMove", function(pPlayer, mMove)
	local tClimbing = DarkRP.ScrapDealer.tClimbing
	if next(DarkRP.ScrapDealer.Ladders) == nil or not CanClimb(pPlayer) then
		tClimbing[pPlayer] = nil
		return
	end
	if HandleUse(pPlayer, mMove) then return end
	-- On the ground without holding a ladder: nothing to catch.
	if not tClimbing[pPlayer] and pPlayer:OnGround() then return end

	local eLadder, vLocal = TouchedLadder(pPlayer)
	if not eLadder then
		tClimbing[pPlayer] = nil
		return
	end

	local fToTop = eLadder:OBBMaxs().z - vLocal.z
	if not tClimbing[pPlayer] then
		-- Over the top zone a jump on the platform must not stick to it.
		if fToTop < LADDER_TOP_ZONE then return end
		tClimbing[pPlayer] = eLadder
	end
	local bUp = mMove:KeyDown(IN_FORWARD)
	local bDown = mMove:KeyDown(IN_BACK)
	-- Back at the foot or up on the platform: the climb is over.
	if pPlayer:OnGround() and (bDown or fToTop < LADDER_TOP_ZONE) then
		tClimbing[pPlayer] = nil
		return
	end

	mMove:SetButtons(bit.band(mMove:GetButtons(), bit.bnot(bit.bor(IN_JUMP, IN_DUCK, IN_MOVELEFT, IN_MOVERIGHT))))
	mMove:SetForwardSpeed(0)
	mMove:SetSideSpeed(0)

	local fSpeed = DarkRP.Config["scrapdealer"]["ladderClimbSpeed"]
	local fClimb = ((bUp and 1 or 0) - (bDown and 1 or 0)) * fSpeed
	-- Cancels the half of this tick's gravity the engine applies before
	-- moving (the other half comes after): a full tick drifted upward.
	local fGravity = oGravity:GetFloat() * FrameTime() * 0.5

	local vSpot, vInto = LadderSpot(eLadder, vLocal)
	local vVelocity

	if bUp and fToTop < LADDER_TOP_ZONE then
		vVelocity = vInto * LADDER_STEP_OFF_SPEED
	else
		vVelocity = (vSpot - mMove:GetOrigin()) * LADDER_PULL_RATE
	end
	vVelocity.z = fClimb + fGravity
	mMove:SetVelocity(vVelocity)
end)

-- The Use that grabs a ladder, or pressed while climbing, opens nothing
-- else.
if SERVER then
	hook.Add("PlayerUse", "DarkRP:ScrapDealer:PlayerUse", function(pPlayer)
		if DarkRP.ScrapDealer.LadderState(pPlayer) then return false end
	end)
end

