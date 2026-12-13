-- oink.industries
-- lua source: gamemodes/darkrp/gamemode/modules/drive/shared/sh_player.lua
local PlayerMeta = FindMetaTable( "Player" )
local EntityMeta = FindMetaTable( "Entity" )

function PlayerMeta:DriveGetVehicle()
    local seat = self:GetVehicle()
    if not IsValid( seat ) then return end

    local parent = seat:GetParent()

    if IsValid( parent ) and parent.IsDriveVehicle then
        return parent
    end
end

do
    local GetNWInt = EntityMeta.GetNWInt

    function PlayerMeta:DriveGetSeatIndex()
        return GetNWInt( self, "DriveSeatIndex", 0 )
    end
end

if SERVER then
    function PlayerMeta:DriveGetAimAngles()
        return self.DriveCameraAngles or Angle()
    end

    function PlayerMeta:DriveGetAimPos()
        return self.DriveCameraAimPos or Vector()
    end

    --- This function is deprecated, it has been
    --- replaced by Player:DriveGetAimAngles.
    function PlayerMeta:DriveGetCameraAngles()
        return self.DriveCameraAngles or Angle()
    end

    do
        DarkRP.Drive._OriginalEnterVehicle = DarkRP.Drive._OriginalEnterVehicle or PlayerMeta.EnterVehicle
        local EnterVehicle = DarkRP.Drive._OriginalEnterVehicle

        function PlayerMeta:EnterVehicle( vehicle )
            if vehicle.IsDriveVehicle and isfunction( vehicle.GetFreeSeat ) then
                local seat = vehicle:GetFreeSeat()
                if not IsValid( seat ) then
                    return
                end

                return EnterVehicle( self, seat )
            end

            return EnterVehicle( self, vehicle )
        end
    end

    --- Utility function to get the entity creator
    --- or CPPI owner from a entity.
    function DarkRP.Drive.GetEntityCreator( source )
        local ply

        if source.CPPIGetOwner then
            ply = source:CPPIGetOwner()
        end

        if type( ply ) == "number" then
            ply = nil
        end

        if not IsValid( ply ) then
            ply = source:GetCreator()
        end

        return ply
    end

    --- Utility function to set the entity creator
    --- or CPPI owner for a entity.
    function DarkRP.Drive.SetEntityCreator( target, ply )
        target:SetCreator( ply or NULL )

        if target.CPPISetOwner then
            target:CPPISetOwner( ply )
        end
    end

    --- Utility function to copy the entity creator
    --- or CPPI owner from one entity to another.
    function DarkRP.Drive.CopyEntityCreator( source, target )
        local ply = DarkRP.Drive.GetEntityCreator( source )
        DarkRP.Drive.SetEntityCreator( target, ply )
    end

    local IsValid = IsValid
    local EntEyePos = EntityMeta.EyePos

    hook.Add( "SetupMove", "DarkRP.Drive.CacheCameraLocation", function( ply, _, cmd )
        local vehicle = ply:DriveGetVehicle()
        if not IsValid( vehicle ) then return end

        local angles = cmd:GetViewAngles()

        ply.DriveCameraAngles = angles
        ply.DriveCameraAimPos = EntEyePos( ply ) + angles:Forward() * cmd:GetUpMove()
    end, HOOK_HIGH )
end

