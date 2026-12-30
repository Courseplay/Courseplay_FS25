--- Open/close combine and auger wagon pipes
--- Controls moveable pipes and raises the base pipe rod to the maximum.
---@class PipeController : ImplementController
PipeController = CpObject(ImplementController)
PipeController.MAX_ROT_SPEED = 0.6
PipeController.MIN_ROT_SPEED = 0.1
-- chopper: 0= pipe folded (really? isn't this 1?), 2,= autoaiming;  combine: 1 = closed  2= open
PipeController.PIPE_STATE_MOVING = 0
PipeController.PIPE_STATE_CLOSED = 1
PipeController.PIPE_STATE_OPEN = 2
PipeController.moveablePipeHeightOffset = 1 --- Offset to the calculated pipe height.
PipeController.unloadingToGroundSpeed = 3


---@param doMeasure boolean true if the controller should measure the pipe by unfolding/opening. In FS25,
--- this messes up the vehicle, turns off the harvester and messes up the folded state, etc., so the strategy
--- should not do this when instantiating the pipe controller.
function PipeController:init(vehicle, implement, doMeasure)
    self.isConsoleCommand = isConsoleCommand
    ImplementController.init(self, vehicle, implement)
    self.pipeSpec = self.implement.spec_pipe
    self.cylinderedSpec = self.implement.spec_cylindered
    self.dischargeSpec = self.implement.spec_dischargeable
    self.foldableSpec = self.implement.spec_foldable

    self:setupMoveablePipe()

    self.pipeOffsetX, self.pipeOffsetZ = 0, 0
    self.pipeOnLeftSide = true
    if doMeasure then
        self:measurePipeProperties()
    else
        -- the vehicle settings should have measured this automatically on load and changes
        self:readPipeOffsets()
    end

    self.isDischargingToGroundTimer = CpTemporaryObject(false)
    self.isDischargingToGround = false
    self.dischargeData = {}

    self.stoppedDischarging = CpTemporaryObject()

    local ix = g_vehicleConfigurations:get(self.implement, "tipSideIndex")
    if ix and self.implement.setPreferedTipSide then 
        self.implement:setPreferedTipSide(ix)
    end
    self.oldAutomaticDischarge = self.pipeSpec.automaticDischarge
    self.pipeSpec.automaticDischarge = true
end

function PipeController:readPipeOffsets()
    self.pipeOffsetX = self.vehicle:getCpSettings().pipeOffsetX:getValue()
    self.pipeOffsetZ = self.vehicle:getCpSettings().pipeOffsetZ:getValue()
    self.pipeOnLeftSide = self.pipeOffsetX >= 0
end

function PipeController:onStart()
    -- A load/attach measurement may have finished after this controller was created.
    self:readPipeOffsets()
end

function PipeController:getDriveData()
    local maxSpeed
    if self.isDischargingToGround then
        if self.isDischargingToGroundTimer:get() then
            --- Slows down the driver while unloading
            maxSpeed = self.unloadingToGroundSpeed
            self:debugSparse("Waiting for unloading!")
        end
        if self.implement:getIsAIPreparingToDrive() or self:isPipeMoving() then
            --- Pipe is unfolding/moving.
            maxSpeed = 0
            self:debugSparse("Waiting for pipe unfolding!")
        end
    end
    return nil, nil, nil, maxSpeed
end

--- @see PipeController.isInAllowedState()
function PipeController:canContinueWork()
    if self:isInAllowedState() then
        return true
    else
        self:debugSparse("Pipe is not in allowed state, can't continue work")
        return false
    end
end

function PipeController:canWorkWhenOpen()
    return self:isInAllowedState(PipeController.PIPE_STATE_OPEN)
end

function PipeController:update(dt)
    if self.isDischargingToGround then
        if self:isEmpty() and self.implement:getAIHasFinishedDischarge(self.dischargeData.dischargeNode) then 
            self:finishedDischargeToGround()
            return
        end
        if self.implement:getCanDischargeToGround(self.dischargeData.dischargeNode) then 
            --- Update discharge timer
            self.isDischargingToGroundTimer:set(true, 500)
            if not self:isDischarging() then
                self.implement:setDischargeState(Dischargeable.DISCHARGE_STATE_GROUND)
            end
        else 
            self.implement:setDischargeState(Dischargeable.DISCHARGE_STATE_OFF)
        end
    end
    self:updateDischargeMonitor()
    self:updateMoveablePipe(dt)
end

--- Keep track of the time when the discharging stopped
function PipeController:updateDischargeMonitor()
    local dischargingNow = self:isDischarging() and not self:isEmpty()
    if not dischargingNow then
        if self.wasDischarging then
            self.stoppedDischarging:set(true, 1000, 500)
        end
    else
        self.stoppedDischarging:reset()
    end
    self.wasDischarging = dischargingNow
end

---@return boolean true if the pipe just stopped discharging (in less than a second)
function PipeController:justStoppedDischarging()
    return not self:isDischarging() and self.stoppedDischarging:get()
end

function PipeController:needToOpenPipe()
    -- some pipes are not movable (like potato harvesters)
    return self.pipeSpec.numStates > 1
end

function PipeController:openPipe(reason)
    if self:needToOpenPipe() and self.implement:getIsPipeStateChangeAllowed(PipeController.PIPE_STATE_OPEN) and
            self.pipeSpec.currentState ~= PipeController.PIPE_STATE_MOVING and
            self.pipeSpec.currentState ~= PipeController.PIPE_STATE_OPEN then
        self:debug('Opening pipe, reason=%s', reason or 'unspecified caller')
        if reason == 'normal combine trailer in range' and CpDebug:isChannelActive(CpDebug.DBG_IMPLEMENTS,self.vehicle) then
            local _,trailer=self:isFillableTrailerInRange()
            self:debug('Pipe open receiver: %s, fillType=%s',trailer and CpUtil.getName(trailer) or 'none',tostring(self:getFillType()))
        end
        self.implement:setPipeState(PipeController.PIPE_STATE_OPEN)
    end
end

---@param checkForObjectsUnderPipe boolean check if there is a trigger object (like a trailer) under the pipe and
---                                        only close if there aren't any
function PipeController:closePipe(checkForObjectsUnderPipe)
    local okToClose = self.pipeSpec.numObjectsInTriggers <= 0 or not checkForObjectsUnderPipe
    if self:needToOpenPipe() and okToClose and self.implement:getIsPipeStateChangeAllowed(PipeController.PIPE_STATE_CLOSED) and -- only close when there are nothing under the pipe
            self.pipeSpec.currentState ~= PipeController.PIPE_STATE_MOVING and
            self.pipeSpec.currentState ~= PipeController.PIPE_STATE_CLOSED then
        self:debug('Closing pipe')
        self.implement:setPipeState(PipeController.PIPE_STATE_CLOSED)
    end
end

function PipeController:isPipeMoving()
    if not self:needToOpenPipe() then 
        return false
    end
    return self.pipeSpec.currentState == PipeController.PIPE_STATE_MOVING 
end

function PipeController:isPipeOpen()
    return self:needToOpenPipe() and self.pipeSpec.currentState == PipeController.PIPE_STATE_OPEN
end

function PipeController:getFillType()
    local dischargeNode = self.implement:getDischargeNodeByIndex(self.implement:getPipeDischargeNodeIndex())
    if dischargeNode then
        return self.implement:getFillUnitFillType(dischargeNode.fillUnitIndex)
    end
    return nil
end

---@return boolean true if some object is in the range
function PipeController:isSomethingInRange()
    return self.pipeSpec.numObjectsInTriggers > 0
end

---@return boolean true if there is a fillable trailer under the pipe
---@return table|nil the trailer vehicle, if there is one
function PipeController:isFillableTrailerInRange()
    local myFillType = self:getFillType()
    for trailer, value in pairs(self.pipeSpec.objectsInTriggers) do
        if value > 0 then
            if myFillType == FillType.UNKNOWN or FillLevelUtil.canLoadTrailer(trailer, myFillType) then
                return true, trailer
            end
        end
    end
    return false
end

--- Is there a trailer under the pipe? This returns true only when the pipe can actually discharge into the trailer
--- (as opposed to just being in the range, which turns the threshing on/opens the pipe)
function PipeController:isFillableTrailerUnderPipe()
    return self.implement:getDischargeTargetObject(self.implement:getCurrentDischargeNode())
end

function PipeController:getPipeOffset()
    return self.pipeOffsetX, self.pipeOffsetZ
end

function PipeController:getPipeOffsetX()
    return self.pipeOffsetX
end

function PipeController:getPipeOffsetZ()
    return self.pipeOffsetZ
end

function PipeController:isPipeOnTheLeftSide()
    return self.pipeOnLeftSide
end

function PipeController:isDischarging()
    return self.implement:getDischargeState() ~= Dischargeable.DISCHARGE_STATE_OFF
end

function PipeController:isDischargingToObject()
    return self.implement:getDischargeState() == Dischargeable.DISCHARGE_STATE_OBJECT
end

function PipeController:canDischargeToObject()
    return nil ~= self.implement:getDischargeTargetObject(self:getDischargeNode())
end

function PipeController:getDischargeNode()
    local ix = self.implement:getPipeDischargeNodeIndex()
	local dischargeNode = self.implement:getDischargeNodeByIndex(ix)
    return dischargeNode
end

function PipeController:getDischargeObject()
    local dischargeNode = self:getDischargeNode()
    if dischargeNode then
        local targetObject, fillUnitIndex = self.implement:getDischargeTargetObject(dischargeNode)
        return targetObject, fillUnitIndex
    end
    return false
end

function PipeController:getClosestExactFillRootNode()
    local objectId = self.pipeSpec.nearestObjectInTriggers.objectId 
	local fillUnitIndex = self.pipeSpec.nearestObjectInTriggers.fillUnitIndex
    if objectId and fillUnitIndex then 
        local object = NetworkUtil.getObject(objectId)
        if object then 
            return object:getFillUnitExactFillRootNode(fillUnitIndex), object:getFillUnitAutoAimTargetNode(fillUnitIndex)
        end
    end
end

function PipeController:getClosestObject()
    local id = self.pipeSpec.nearestObjectInTriggers.objectId
    return id and NetworkUtil.getObject(id)
end

function PipeController:isAutoAimPipe()
     return self.pipeSpec.numAutoAimingStates > 0
end

function PipeController:handleChopperPipe()
    local currentPipeTargetState = self.pipeSpec.targetState
    if currentPipeTargetState ~= 2 then
        self.implement:setPipeState(2)
    end
end

--- Gets the dischargeNode and offset from a selected tip side.
---@param tipSideID number
---@return table dischargeNodeIndex
---@return table dischargeNode
---@return number xOffset 
function PipeController:getDischargeNodeAndOffsetForTipSide(tipSideID)
    local dischargeNode = self:getDischargeNode()
    return self.implement:getPipeDischargeNodeIndex(), dischargeNode, self:getPipeOffsetX()
end

--- Gets the x offset of the discharge node relative to the implement root.
function PipeController:getDischargeXOffset(dischargeNode)
    local node = dischargeNode.node
    local xOffset, _ ,_ = localToLocal(node, self.implement.rootNode, 0, 0, 0)
    return xOffset
end

function PipeController:startDischargeToGround(dischargeNode)
    if not dischargeNode.canDischargeToGround and not dischargeNode.canDischargeToGroundAnywhere then 
        self:debug("Implement doesn't support unload to the ground!")
        return false
    end
    self.isDischargingToGround = true
    self.dischargeData = {
        dischargeNode = dischargeNode,
    }
    return true
end

--- Unfolds the pipe and makes sure that everything is ready for unload.
---@param tipToGround boolean
---@return boolean unfolded pipe
function PipeController:prepareForUnload(tipToGround)
    self:openPipe()  
    if not self:isPipeOpen() then 
        return false
    end
    if self.implement:getIsAIPreparingToDrive() then 
        return false
    end
    return true
end

--- Callback for the drive strategy, when the unloading to ground finished.
function PipeController:setFinishDischargeToGroundCallback(finishDischargeToGroundCallback)
    self.finishDischargeToGroundCallback = finishDischargeToGroundCallback
end

--- Callback for ai discharge.
function PipeController:finishedDischargeToGround()
    self:debug("Finished unloading.")
    if self.finishDischargeToGroundCallback then 
        self.finishDischargeToGroundCallback(self.driveStrategy, self)
    end
    self.isDischargingToGround = false
    self.dischargeData = {}
    self:closePipe(false)
end

function PipeController:isEmpty()
    local dischargeNode = self:getDischargeNode()
    return dischargeNode ~= nil and dischargeNode.fillUnitIndex ~= nil
            and self.implement:getFillUnitFillLevelPercentage(dischargeNode.fillUnitIndex) <= 0
end

--- Gets the pipe z offset relative to the root vehicles direction node.
function PipeController:getUnloadOffsetZ(dischargeNode)
    return self.pipeOffsetZ
end

--- Measures pipe properties: xOffset, zOffset, pipeOnLeftSide
function PipeController:measurePipeProperties()
    -- Finish a previous measurement before taking another snapshot (for example
    -- when several implements are attached in the same frame).
    if self.implement.cpPipeMeasurementRestore then
        self.implement.cpPipeMeasurementRestore()
    end
    --- Old fold and pipe states.
    local foldable = self.foldableSpec
    local isFolded = foldable ~= nil and not (
        (foldable.turnOnFoldDirection == -1 and foldable.foldAnimTime == 0) or
        (foldable.turnOnFoldDirection == 1 and foldable.foldAnimTime == 1))
    local foldAnimTime = foldable and foldable.foldAnimTime
    local currentFoldDirection = foldable and foldable.foldMoveDirection
    local moveToMiddle = foldable and foldable.moveToMiddle == true
    -- Older measurements could leave a stopped middle position displaced by the
    -- small offset added by GIANTS setFoldState. Repair only a nearby, stationary
    -- middle position; moving animations and arbitrary stopped positions stay intact.
    if foldable and currentFoldDirection == 0 and foldable.foldMiddleAnimTime ~= nil and
            math.abs(foldAnimTime - foldable.foldMiddleAnimTime) < 0.001 then
        foldAnimTime = foldable.foldMiddleAnimTime
    end
    local wasTurnedOn = self.implement.getIsTurnedOn and self.implement:getIsTurnedOn()
    local pipeAnimTime = self.pipeSpec.animation.name and self.implement:getAnimationTime(self.pipeSpec.animation.name)
    local targetPipeState = self.pipeSpec.targetState
    local currentPipeState = self.pipeSpec.currentState
    
    self:printFoldableDebug()
    self:printPipeDebug()

    self:instantUnfold(isFolded, currentPipeState, targetPipeState)
    
    local _
    local dischargeNode = self:getDischargeNode()
    if self.implement.getAIDirectionNode then 
        self:debug("The pipe is installed at the root vehicle.")
        self.pipeOffsetX, _, self.pipeOffsetZ = localToLocal(dischargeNode.node, 
            self.implement:getAIDirectionNode(), 0, 0, 0)
    else 
        --- Pipe is installed on an implement.
        self:debug("The pipe is installed on an implement.")
        local pipeOffsetZ
        self.pipeOffsetX, _, pipeOffsetZ = localToLocal(dischargeNode.node, 
            self.implement.rootNode, 0, 0, 0)
        local dist = ImplementUtil.getDistanceToImplementNode(self.vehicle:getAIDirectionNode(),
            self.implement, self.implement.rootNode)
        self.pipeOffsetZ = pipeOffsetZ + dist
    end
    self.pipeOnLeftSide = self.pipeOffsetX >= 0
    self:debug("Measuring pipe properties => pipeOffsetX: %.2f, pipeOffsetZ: %.2f, pipeOnLeftSide: %s", 
        self.pipeOffsetX, self.pipeOffsetZ, tostring(self.pipeOnLeftSide))

    --- Restoring old states.
    self:resetFold(isFolded, currentFoldDirection, foldAnimTime, 
        currentPipeState, targetPipeState, pipeAnimTime, wasTurnedOn, moveToMiddle)
    self:printFoldableDebug()
    self:printPipeDebug()
    local configOffsetX = g_vehicleConfigurations:get(self.implement, "unloadOffsetX" )
    if configOffsetX ~= nil then 
        self:debug("Setting pipe x offset to configured %.2f x offset", configOffsetX)
        self.pipeOffsetX = configOffsetX
    end
    self.pipeOnLeftSide = self.pipeOffsetX >= 0
    self.implement.cpPipeMeasurementFinishedAt = g_time
end

--- Unfolds the pipe completely to measure the pipe properties.
function PipeController:instantUnfold(isFolded, currentPipeState, targetPipeState)
    if currentPipeState == targetPipeState and currentPipeState == PipeController.PIPE_STATE_OPEN then 
        --- Pipe was already extended before measurement
        self:debug("Pipe was already open and extended!")
        return
    end
    if isFolded then 
        --- First we need to unfold the implement and then open the pipe
        if self.foldableSpec.turnOnFoldDirection == -1 then
            Foldable.setAnimTime(self.implement, 0, false)
        else
            Foldable.setAnimTime(self.implement, 1, false)
        end
        AnimatedVehicle.updateAnimations(self.implement, 99999999, true)
        self:debug("Implement is folded and needs to be unfolded.")
    end
    --- After unfolding the implement, make sure the pipe also gets unfolded.
    if self.pipeSpec.animation.name ~= nil then
        self.implement:setAnimationTime(self.pipeSpec.animation.name, 1, true, false)
        self:debug("Opening Pipe with animation.")
    else 
        self:debug("Opening Pipe without animation.")
    end
    self.implement:setPipeState(PipeController.PIPE_STATE_OPEN, true)
    self.implement:updatePipeNodes(99999999, nil)
end

--- Instantly folds the pipe and the implement.
function PipeController:instantFold()
    if self.pipeSpec.currentState ~= self.pipeSpec.targetState or self.pipeSpec.currentState ~= PipeController.PIPE_STATE_CLOSED then
        if self.pipeSpec.animation.name ~= nil then
            self.implement:setAnimationTime( self.pipeSpec.animation.name, 0, true, false )
        end
        self.implement:setPipeState(PipeController.PIPE_STATE_CLOSED, true)
        self.implement:updatePipeNodes(99999999, nil)
    end
    self.implement:setFoldDirection(-self.foldableSpec.turnOnFoldDirection, true)
    if self.foldableSpec.turnOnFoldDirection == -1 then
        Foldable.setAnimTime(self.implement, 1, false)
    else
        Foldable.setAnimTime(self.implement, 0, false)
    end
    self.implement:setFoldDirection(0, true)
    AnimatedVehicle.updateAnimations(self.implement, 99999999, true)
    self.implement:setFoldDirection(-self.foldableSpec.turnOnFoldDirection, true)
end

--- Restores the folding and pipe states/positions.
---@param isFolded boolean
---@param currentFoldDirection number
---@param foldAnimTime number
---@param currentPipeState number
---@param targetPipeState number
---@param pipeAnimTime number|nil
---@param wasTurnedOn boolean|nil
---@param moveToMiddle boolean|nil original intermediate-position target; do not turn it into a full fold movement
function PipeController:resetFold(isFolded, currentFoldDirection, foldAnimTime, currentPipeState, targetPipeState, pipeAnimTime, wasTurnedOn, moveToMiddle)
    local function restoreTurnOn()
        if wasTurnedOn ~= nil and self.implement:getIsTurnedOn() ~= wasTurnedOn then
            self.implement:setIsTurnedOn(wasTurnedOn, true)
        end
    end
    if currentPipeState == targetPipeState and currentPipeState == PipeController.PIPE_STATE_OPEN then 
        --- Pipe was already extended before measurement, 
        --- so the everything can be left as it is.
        self:debug("Pipe was already open, before the measurement started.")
        return
    end
    if isFolded then 
        self:debug("Implement was folded before, so implement and pipe needs to be folded.")
        if self.pipeSpec.animation.name ~= nil then
            self.implement:setAnimationTime( self.pipeSpec.animation.name, 0, true, false )
            self:debug("Closing Pipe with animation.")
        else 
            self:debug("Closing Pipe without animation.")
        end
        self.implement:setPipeState(PipeController.PIPE_STATE_CLOSED, true)
        self.implement:updatePipeNodes(99999999, nil)
        -- - Implement was not unfolded, so we restore the old state.
        self.implement:setFoldDirection(0, true)
        Foldable.setAnimTime(self.implement, foldAnimTime, false)
        AnimatedVehicle.updateAnimations(self.implement, 99999999, true)
        local implement = self.implement
        local restore
        local timer
        restore = function()
            if implement.cpPipeMeasurementRestore ~= restore then
                return
            end
            if timer then
                timer:delete()
                timer = nil
            end
            -- A vehicle can be sold, returned or removed by an MP event before
            -- this deferred callback runs. Never restore animations on dead nodes.
            if not implement.rootNode or not entityExists(implement.rootNode) then
                implement.cpPipeMeasurementRestore = nil
                return
            end
            implement:setFoldState(currentFoldDirection, moveToMiddle == true, true)
            if currentFoldDirection == 0 then
                -- Restore the exact position after state callbacks. In particular,
                -- getIsAIPreparingToDrive compares the middle position exactly.
                Foldable.setAnimTime(implement, foldAnimTime, false)
            end
            -- Folding can affect the pipe again. Restore its original target and
            -- animation only after the fold animation has been processed.
            implement:setPipeState(targetPipeState, true)
            if self.pipeSpec.animation.name ~= nil then
                implement:setAnimationTime(self.pipeSpec.animation.name, pipeAnimTime, true, false)
            end
            implement:updatePipeNodes(99999999, nil)
            restoreTurnOn()
            implement.cpPipeMeasurementFinishedAt = g_time
            implement.cpPipeMeasurementRestore = nil
        end
        implement.cpPipeMeasurementRestore = restore
        timer = Timer.createOneshot(1, restore)
    else 
        self:debug("Implement was unfolded before, but pipe was not unfolded.")
        if self.pipeSpec.animation.name ~= nil then
            self.implement:setAnimationTime( self.pipeSpec.animation.name, pipeAnimTime, true, false )
            self:debug("Resetting pipe fold state with animation.")
        else 
            self:debug("Resetting pipe fold state without animation.")
        end
        if targetPipeState == PipeController.PIPE_STATE_OPEN then 
            --- Pipe was opening, before the measurement started
            self.implement:setPipeState(PipeController.PIPE_STATE_OPEN, true)
            self:debug("Pipe was opening before measurement.")
        else 
            self.implement:setPipeState(PipeController.PIPE_STATE_CLOSED, true)
            self:debug("Pipe was closing before measurement.")
        end
        self.implement:updatePipeNodes(99999999, nil)
        restoreTurnOn()
    end
end

--------------------------------------------------------------------
--- Moveable pipe 
--------------------------------------------------------------------

--- Checks if the pipe has moving tools and applies the correct setup for those.
--- TODO: Reevaluate the complete logic for the next Farming simulator, 
---       as correctly this logic mostly works... 
function PipeController:setupMoveablePipe()
    self.validMovingTools = {}
    self.hasPipeMovingTools = false
    self.tempBaseNode = CpUtil.createNode("tempBaseNode", 0, 0, 0)
    self.tempDependedNode = CpUtil.createNode("tempDependedNode", 0, 0, 0)
    if g_vehicleConfigurations:get(self.implement, "disablePipeMovingToolCorrection") then 
        --- Moveable pipe will not be adjusted based on a nearby trailer.
        return
    end
    if self.cylinderedSpec and self.pipeSpec.numAutoAimingStates <= 0 then
        for i, m in ipairs(self.cylinderedSpec.movingTools) do
            --- Makes sure the moving tool can be used.
            if i ~= g_vehicleConfigurations:get(self.implement, "ignorePipeMovingToolIndex") then
                -- Gets only the pipe moving tools.
                if m.freezingPipeStates ~= nil and next(m.freezingPipeStates) ~= nil then
                    --- Only control pipe elements, that are controlled with the rot speed for now.
                    if m.rotSpeed ~= nil then 
                        table.insert(self.validMovingTools, m)
                    end
                end
            end
        end
        self.hasPipeMovingTools = #self.validMovingTools > 0
        self.baseMovingToolIndex = g_vehicleConfigurations:get(self.implement, "basePipeMovingToolIndex")
        if self.baseMovingToolIndex then 
            self.baseMovingTool = self.cylinderedSpec.movingTools[self.baseMovingToolIndex]
            self.hasPipeMovingTools = true
        end
        self.baseMovingToolChildIndex = g_vehicleConfigurations:get(self.implement, "childPipeMovingToolIndex")
        if self.baseMovingToolChildIndex then 
            self.baseMovingToolChild = self.cylinderedSpec.movingTools[self.baseMovingToolChildIndex]
            self.hasPipeMovingTools = true
        end
    end
   
    if self.dischargeSpec then
        self.dischargeNodeIndex = self.implement:getPipeDischargeNodeIndex()
        self.dischargeNode = self.dischargeSpec.dischargeNodes[self.dischargeNodeIndex]
    end
    if not self.baseMovingTool then
        for i, m in ipairs(self.validMovingTools) do
            local validBaseTool = true
            for i, mm in ipairs(self.validMovingTools) do
                if m ~= mm and getParent(m.node) == mm.node then 
                    -- The moving tool has a valid parent moving tool, 
                    -- so it can't be the base moving tool.
                    validBaseTool = false
                end
            end
            if validBaseTool then 
                self.baseMovingTool = m
                self.baseMovingToolIndex = i
                break
            end
        end
    end
    if not self.baseMovingToolChild then
        for i, m in ipairs(self.validMovingTools) do 
            if m ~= self.baseMovingTool then 
                self.baseMovingToolChild = m
                self.baseMovingToolChildIndex = i
            end
        end
    end

    self:debug("Number of moveable pipe elements found: %d", #self.validMovingTools)
end

function PipeController:updateMoveablePipe(dt)
    if self.hasPipeMovingTools and not self:isPipeMoving() then
        if self.pipeSpec.unloadingStates[self.pipeSpec.currentState] == true then
            if self.baseMovingTool and self.baseMovingToolChild then 
                self:movePipeUp( self.baseMovingTool, self.baseMovingToolChild.node, dt)
                self:moveDependedPipePart(self.baseMovingToolChild, dt)
            elseif self.baseMovingTool then
                if self.isConsoleCommand then 
                    self:debugSparse("Only a base moving tool was found!")
                end
                local _, y, _ = localToWorld(self.baseMovingTool.node, 0, 0, 0)
                local _, ny, _ = localToWorld(self.implement.rootNode, 0, 0, 0)
                if math.abs(y-ny) < 2 then 
                    self:movePipeUp( self.baseMovingTool, self.dischargeNode.node, dt)
                else 
                    self:moveDependedPipePart( self.baseMovingTool, dt)
                end
            end
        end
    end
end

function PipeController:moveDependedPipePart(tool, dt)

    if self.driveStrategy and self.driveStrategy.isMoveablePipeDisabled and self.driveStrategy:isMoveablePipeDisabled() then 
        ImplementUtil.stopMovingTool(self.implement, tool)
        return
    end

    local toolNode = tool.node   
    local dischargeNode = self.dischargeNode.node
    local toolDischargeDist = calcDistanceFrom(toolNode, dischargeNode)
    local exactFillRootNode, autoAimNode = self:getClosestExactFillRootNode()

    local tx, ty, tz = localToWorld(dischargeNode, 0, 0, 0)
    local _, gy, _ = localToWorld(toolNode, 0, 0, 0)
    setTranslation(self.tempDependedNode, tx, gy, tz)

    local toolTempDist = calcDistanceFrom(toolNode, self.tempDependedNode)
    --- Absolute angle difference needed to be adjustment.
    local alpha = math.acos(toolTempDist/toolDischargeDist)

    local curRot = {}
    curRot[1], curRot[2], curRot[3] = getRotation(toolNode)
    local oldRot = curRot[tool.rotationAxis]
    local targetRot = 0
    if ty < gy then 
        --- Discharge node is below the tool node
        if self.pipeOnLeftSide then
            targetRot = oldRot + alpha
        else
            targetRot = oldRot - alpha
        end
    else 
        if self.pipeOnLeftSide then
            targetRot = oldRot - alpha
        else
            targetRot = oldRot + alpha
        end
    end

    if exactFillRootNode then 
        local _, gyT, _ = localToWorld(exactFillRootNode, 0, 0, 0)
        if autoAimNode then 
            --- For some reason the exactFillRootNode might be at the bottom of the trailer ...
            --- So we make sure to check an additional auto aim node 
            local _, agyT, _ = localToWorld(autoAimNode, 0, 0, 0)
            gyT = math.max(gyT, agyT) + self.moveablePipeHeightOffset
        else 
            gyT = gyT + self.moveablePipeHeightOffset
        end
        if gyT > gy then
            local d = gyT - gy
            local beta = math.asin(d/toolDischargeDist)
            if self.pipeOnLeftSide then
                targetRot  = targetRot + beta
            else 
                targetRot  = targetRot - beta
            end
        end
        local lDirX, _, lDirZ = localDirectionToWorld(self.implement.rootNode, self.pipeOnLeftSide and -1 or 1, 0, 0)
        local lX1, _, lZ1 = localToLocal(toolNode, self.implement.rootNode, 0, 0, 0)
        local x1, _, z1 = localToWorld(self.implement.rootNode, lX1, 0, lZ1)
        if CpDebug:isChannelActive(CpDebug.DBG_FIELDWORK, self.vehicle) then
            DebugUtil.drawDebugLine(x1, gyT, z1, 
                x1 + lDirX * 5, gyT, z1 + lDirZ * 5, 
                1, 0, 0, 0, false)
        end
    end
    ImplementUtil.moveMovingToolToRotation(self.implement, tool, dt, CpMathUtil.clamp(targetRot, tool.rotMin, tool.rotMax))
end

function PipeController:movePipeUp(tool, childToolNode, dt)

    if self.implement:getDischargeState() == Dischargeable.DISCHARGE_STATE_OBJECT or 
        self.driveStrategy and self.driveStrategy.isMoveablePipeDisabled and self.driveStrategy:isMoveablePipeDisabled() then 
        --- Stops this moving tool, while discharging.
        ImplementUtil.stopMovingTool(self.implement, tool)
        return
    end
    
    local toolNode = tool.node   
    local toolChildToolDist = calcDistanceFrom(toolNode, childToolNode)
  
    local exactFillRootNode, autoAimNode = self:getClosestExactFillRootNode()
   
    local tx, ty, tz = localToWorld(childToolNode, 0, 0, 0)
    local gx, gy, gz = localToWorld(toolNode, 0, 0, 0)
    setTranslation(self.tempBaseNode, gx, ty, gz)

    local toolTempDist = calcDistanceFrom(toolNode, self.tempBaseNode)
    --- Absolute angle difference needed to be adjustment.
    local alpha = math.asin(toolTempDist/toolChildToolDist)
    local curRot = {}
    curRot[1], curRot[2], curRot[3] = getRotation(toolNode)
    local oldRot = curRot[tool.rotationAxis]
    local targetRot = 0
    if ty > gy then 
        --- Discharge node is below the tool node
        if self.pipeOnLeftSide then
            targetRot = oldRot + alpha
        else 
            targetRot = oldRot - alpha
        end
    else 
        if self.pipeOnLeftSide then
            targetRot = oldRot - alpha
        else
            targetRot = oldRot + alpha
        end
    end

    if exactFillRootNode then 
        local gxT, gyT, gzT = localToWorld(exactFillRootNode, 0, 0, 0)
        if autoAimNode then 
            --- For some reason the exactFillRootNode might be at the bottom of the trailer ...
            --- So we make sure to check an additional auto aim node 
            local _, agyT, _ = localToWorld(autoAimNode, 0, 0, 0)
            gyT = math.max(gyT, agyT)
        end
        local terrainHeight = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, gxT, 0, gzT) + 4
        gyT = math.max(gyT + 1 + self.moveablePipeHeightOffset, terrainHeight)
        local offset = gyT - gy
        if gyT < ty then
            local d = math.abs(gyT - gy + offset)
            local beta = math.asin(d/toolChildToolDist)
            if self.pipeOnLeftSide then
                targetRot = oldRot - beta
            else
                targetRot = oldRot + beta
            end
        end
    end
    ImplementUtil.moveMovingToolToRotation(self.implement, tool, dt, CpMathUtil.clamp(targetRot, tool.rotMin, tool.rotMax))
end

---@param state number|nil the pipe state to check. If nil, the current pipe state will be used.
---@return boolean true if the pipe is in a state which allows turning on the harvester. This is to prevent some
--- harvesters like the OXBO MKB-4TR driving with the bunker up right after unloading, as with the bunker up they
--- are not able to harvest
function PipeController:isInAllowedState(state)
    if self.pipeSpec.hasMovablePipe then
        if next(self.pipeSpec.turnOnAllowedStates) ~= nil then
            local isAllowed = false
            for pipeState,_ in pairs(self.pipeSpec.turnOnAllowedStates) do
                if pipeState == (state or self.pipeSpec.currentState) then
                    isAllowed = true
                    break
                end
            end
            return isAllowed
        end
    end
    return true
end

function PipeController:delete()
    CpUtil.destroyNode(self.tempBaseNode)
    CpUtil.destroyNode(self.tempDependedNode)
    self.pipeSpec.automaticDischarge = self.oldAutomaticDischarge
end

--------------------------------------------------------------------
--- Debug functions
--------------------------------------------------------------------

function PipeController:debugSetFoldTime(timeStr, place)
    if timeStr ~= nil then 
        local time = tonumber(timeStr)
        if time ~= nil and time >= 0 and time <= 1 then  
            Foldable.setAnimTime(self.implement, time, place ~= nil)
            self:debug("Fold time set to %.2f with placeComponents: %s", time, tostring(place))
            return
        end
    end
    self:debug("Failed to set time: %s", tostring(timeStr))
end

function PipeController:printPipeDebug()
    self:debug("--Pipe Debug--")
    self:debug("Current pipe state: %s, Target pipe state: %s, numStates: %s", 
        tostring(self.pipeSpec.currentState), tostring(self.pipeSpec.targetState), tostring(self.pipeSpec.numStates))   
    self:debug("Is pipe state change allowed (open): %s", self.implement:getIsPipeStateChangeAllowed(PipeController.PIPE_STATE_OPEN))
    self:debug("Is pipe state change allowed (closed): %s", self.implement:getIsPipeStateChangeAllowed(PipeController.PIPE_STATE_CLOSED))
    self:debug("Fold => minTime: %s, maxTime : %s, minState: %s, maxState: %s",
        tostring(self.pipeSpec.foldMinTime), tostring(self.pipeSpec.foldMaxTime), 
        tostring(self.pipeSpec.foldMinState), tostring(self.pipeSpec.foldMaxState))
    self:debug("aiFoldedPipeUsesTrailerSpace: %s", tostring(self.pipeSpec.aiFoldedPipeUsesTrailerSpace))
    self:debug("Pipe offset x: %.2f, offset z: %.2f", self.pipeOffsetX, self.pipeOffsetZ)
    if self.pipeSpec.animation.name ~= nil then
        local pipeAnimTime = self.implement:getAnimationTime(self.pipeSpec.animation.name)
        self:debug("Animation name: %s value: %.2f", self.pipeSpec.animation.name, pipeAnimTime)
    end
    self:debug("--Pipe Debug finished--")
end

function PipeController:printFoldableDebug()
    if not self.foldableSpec then
        return
    end
    self:debug("--Foldable Debug--")
    self:debug("Foldable => startAnimTime: %.2f, foldAnimTime: %.2f", 
        self.foldableSpec.startAnimTime, self.foldableSpec.foldAnimTime)
    self:debug("Foldable => foldMoveDirection: %d, turnOnFoldDirection: %d", 
        self.foldableSpec.foldMoveDirection, self.foldableSpec.turnOnFoldDirection)
    self:debug("Foldable => allowUnfoldingByAI: %s, maxFoldAnimDuration: %.2f", 
        tostring(self.foldableSpec.allowUnfoldingByAI), self.foldableSpec.maxFoldAnimDuration)
    self:debug("Foldable => turnOnFoldMaxLimit: %.2f, turnOnFoldMinLimit: %.2f", 
        self.foldableSpec.turnOnFoldMaxLimit, self.foldableSpec.turnOnFoldMinLimit)
    self:debug("--Foldable Debug finished--")
end

function PipeController:printMoveablePipeDebug()
    self:debug("--Moveable Pipe Debug--")
    self:debug("Num of moveable tools: %d", #self.validMovingTools)
    self:debug("Base moving tool")
    self:printMovingToolDebug(self.baseMovingToolIndex, self.baseMovingTool)
    self:debug("Base moving tool child")
    self:printMovingToolDebug(self.baseMovingToolChildIndex, self.baseMovingToolChild)
    self:debug("--Moveable Pipe Debug finished--")
end

function PipeController:printMovingToolDebug(index, tool)
    if tool == nil then 
        self:debug("Tool not found.")
        return
    end
    self:debug("Index: %d, RotMin: %s, RotMax: %s, RotSpeed", 
        index, tostring(tool.rotMin), 
        tostring(tool.rotMax), tostring(tool.rotSpeed))
end


function PipeController:printDischargeableDebug()
    self:debug("--Dischargeable Debug--")
    local dischargeNode = self:getDischargeNode()
    self:debug("Discharge node fill unit index: %d, emptySpeed: %s", 
        dischargeNode.fillUnitIndex, self.implement:getDischargeNodeEmptyFactor(dischargeNode))
    self:debug("canDischargeToGround %s, canDischargeToObject: %s",
        dischargeNode.canDischargeToGround, dischargeNode.canDischargeToObject)
    self:debug("canStartDischargeAutomatically %s, canStartGroundDischargeAutomatically: %s",
        dischargeNode.canStartDischargeAutomatically, dischargeNode.canStartGroundDischargeAutomatically)
    self:debug("stopDischargeIfNotPossible %s, canDischargeToGroundAnywhere: %s",
        dischargeNode.stopDischargeIfNotPossible, dischargeNode.canDischargeToGroundAnywhere)
    self:debug("getCanDischargeToObject() %s, getCanDischargeToGround(): %s",
        self.implement:getCanDischargeToObject(dischargeNode), self.implement:getCanDischargeToGround(dischargeNode))
    self:debug("Discharge node offset => x: %.2f, z: %.2f", 
        self:getDischargeXOffset(dischargeNode), self:getUnloadOffsetZ(dischargeNode))
    self:debug("--Dischargeable Debug finished--")
end

function PipeController:debug(...)
    if self.isConsoleCommand then
        --- Ignore vehicle debug, if the pipe controller was created by a console command.
        self:info(...)
        return
    end
    ImplementController.debug(self, ...)    
end
