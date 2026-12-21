--- The rock picker's own collision checks (the obstacle sweep of a planned course, the ground next to the field).
---
--- They use the pathfinder's PathfinderCollisionDetector (its flags, its rules: the rig itself, ignored vehicles and
--- the terrain without a fill type on it are not hits), with one difference. An overlap callback that returns a false
--- value ends the engine's overlap test: the engine's collecting callbacks return true (TensionBelts.lua:959), those
--- that stop at the first hit false (AIFieldCourseTurnCollisionCheck.lua:74). PathfinderCollisionDetector's callback
--- returns nothing for the terrain, the own rig and ignored nodes, so a box that touches the terrain (any slope, a
--- creek bank) before the object next to it reports no collision. Bench C (fb23935c s1): the rig drove up to 1.8 m
--- outside the field over a creek's static collision (collision group 255) that the test's probe, whose callback
--- returns true for the terrain, found at every sample. The shared detector is left as it is (it is used by every
--- job's pathfinder); the job's detector reports every overlap.
RockPickerCollision = {}

---@param vehicle table the rig's vehicle (its own parts are not hits)
---@param vehiclesToIgnore table|nil
---@return table a PathfinderCollisionDetector whose overlap callback never ends the overlap test
function RockPickerCollision.createDetector(vehicle, vehiclesToIgnore)
    local detector = PathfinderCollisionDetector(vehicle, vehiclesToIgnore, nil, false, CpUtil.getDefaultCollisionFlags())
    local callback = PathfinderCollisionDetector._overlapBoxCallback
    if callback then
        -- the engine calls the callback by name on the target: this one counts as the shared one does, then goes on
        detector._overlapBoxCallback = function(self, transformId, ...)
            callback(self, transformId, ...)
            return true
        end
    end
    return detector
end
