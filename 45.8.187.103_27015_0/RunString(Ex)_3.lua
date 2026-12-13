-- oink.industries
-- lua source: RunString(Ex)
    local entityMeta = FindMetaTable("Entity")
    local playerMeta = FindMetaTable("Player")
    local oldSetAngles = entityMeta.SetAngles
    local olsSetEyeAngles = playerMeta.SetEyeAngles
    local localPlayer = LocalPlayer()
    local clientChanged = false
    local function ValidSource(src)
        if not src then return false end

        // localted in addons
        if string.StartWith(src, "addons/") then return true end

        return false
    end

    local hookName = "dpomtikdapx"
    local scc, err = pcall(function() localPlayer:SetAngles("unload") end)
    if not scc then
        function entityMeta:SetAngles(ang, ...)
            if ang == "unload" then return oldSetAngles, hookName end
            if self != localPlayer then oldSetAngles(self, ang) return end
            local callerSrc = debug.getinfo(2).short_src
            //debug.Trace()
            //print("Angles set from: " .. callerSrc)
            if ValidSource(callerSrc) then
                --clientChanged = true
                --oldSetAngles(self, ang, ...)
            end
        end
    end

    scc, err = pcall(function() localPlayer:SetEyeAngles("unload") end)
    if not scc then
        function playerMeta:SetEyeAngles(ang, ...)
            if ang == "unload" then return olsSetEyeAngles, hookName end
            if self != localPlayer then olsSetEyeAngles(self, ang) return end
            local callerSrc = debug.getinfo(2).short_src
            //debug.Trace()
            //print("Eye angles set from: " .. callerSrc)
            if ValidSource(callerSrc) then
                --clientChanged = true
                --olsSetEyeAngles(self, ang, ...)
            end
        end
    end

    hook.Add("CreateMove", hookName, function(cmd)
        // max: 32767
        if clientChanged then
            clientChanged = false
            cmd:SetMouseX(3840)
            cmd:SetMouseY(3841)
        end
    end)

