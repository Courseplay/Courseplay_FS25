--- Raises/lowers the additional cutters, like the straw/grass pickup for harvesters.
--- Also disables the cutter, while it's waiting for unloading.
---@class CutterController : ImplementController
CutterController = CpObject(ImplementController)

function CutterController:init(vehicle, implement)
    ImplementController.init(self, vehicle, implement)
    self.cutterSpec = self.implement.spec_cutter
end

--- Drop the previous manually harvested crop before the first CP work tick.
--- CP disables Cutter's automatic AI fruit binding, including its normal start
--- reset. A stale single requirement is nevertheless used by GIANTS to calculate
--- harvested litres. Use the public API so the field-crops query is updated too.
function CutterController:onStart()
    local implement = self.implement
    if not implement.isServer or implement.spec_fruitPreparer ~= nil or
            implement.spec_pickup ~= nil or self.cutterSpec.useWindrow or
            type(implement.getAIFruitRequirements) ~= "function" or
            type(implement.clearAIFruitRequirements) ~= "function" then
        -- Preparers have persistent requirements installed at load; pickups
        -- collect material from the ground rather than harvesting a new crop.
        return
    end
    local requirements = implement:getAIFruitRequirements()
    if requirements ~= nil and #requirements > 0 then
        implement:clearAIFruitRequirements()
        self:debug('Cleared previous cutter AI fruit requirements at CP start')
    end
end

function CutterController:cancelDelayedTurnOff()
    if self.delayedTurnOff then
        self.delayedTurnOff:delete()
        self.delayedTurnOff = nil
    end
end

function CutterController:delete()
    self:cancelDelayedTurnOff()
end

function CutterController:onFinished()
    self:cancelDelayedTurnOff()
end

function CutterController:getDriveData()
    --- Turns off the cutter, while the driver is waiting for unloading.
    if self.driveStrategy.getCanCutterBeTurnedOff and self.driveStrategy:getCanCutterBeTurnedOff() then
        if self.implement:getIsTurnedOn() then
            -- Do not immediately turn off the cutter. This is just a safety measure for the case when
            -- the combine forgets to check if it is stopped before getCanCutterBeTurnedOff() returns true
            -- also, a little bit of hysteresis won't hurt...
            if not self.delayedTurnOff then
                self:debug('Cutter can be turned off, wait a little bit before turning off...')
                local timer
                timer = Timer.createOneshot(2000, function()
                    -- Ignore callbacks belonging to a cancelled or replaced timer.
                    if self.delayedTurnOff ~= timer then
                        return
                    end
                    self.delayedTurnOff = nil
                    if self.driveStrategy.getCanCutterBeTurnedOff and
                        self.driveStrategy:getCanCutterBeTurnedOff() and self.implement:getIsTurnedOn() then
                        self:debug('Turning off cutter now')
                        self.implement:setIsTurnedOn(false)
                    end
                end)
                self.delayedTurnOff = timer
            end
        end
    else
        self:cancelDelayedTurnOff()
        --- Turns it back on, when the unloading finished and the cutter is lowered.
        if not self.implement:getIsTurnedOn() and self.implement:getIsLowered() and
            self.implement:getCanBeTurnedOn() then
            self.implement:setIsTurnedOn(true)
        end
    end
    return nil, nil, nil, nil
end

function CutterController:onLowering()
    self.implement:aiImplementStartLine()
end

function CutterController:onRaising()
    self.implement:aiImplementEndLine()
end

--- Some pickup cutters (e.g. MacDon PW8) have no fruitTypeIndices table.
--- GIANTS onAIImplementStart iterates that table when AI fruit binding is allowed.
--- Keep the compatibility exception only for these cutters. Regular cutters must
--- retain GIANTS' start reset so a previously harvested crop cannot affect yield.
local allowAIFruitRequirements = function (implement, superFunc)
    local rootVehicle = implement.rootVehicle
    local cutterSpec = implement.spec_cutter
    if rootVehicle and rootVehicle.getIsCpActive and rootVehicle:getIsCpActive() and
            cutterSpec and type(cutterSpec.fruitTypeIndices) ~= "table" then
        return false
    end
    return superFunc(implement)
end
Cutter.getAllowCutterAIFruitRequirements = Utils.overwrittenFunction(
    Cutter.getAllowCutterAIFruitRequirements,
    allowAIFruitRequirements)
