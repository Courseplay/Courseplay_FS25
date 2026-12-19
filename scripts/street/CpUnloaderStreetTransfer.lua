--- Optional SP-only street unloading within the original combine-unloader job.
--- Four separate tasks hand control between field pathfinder and street driver.
CpUnloaderStreetTransfer={}
function CpUnloaderStreetTransfer.fail(job,reason)
    local vehicle=job:getVehicle()
    CpStreetDiagnostics.log(vehicle,'unloader street transfer stopped: %s',reason)
    vehicle:stopCurrentAIJob(AIMessageCpErrorNoPathFound.new())
    return false
end
function CpUnloaderStreetTransfer.chooseEntry(vehicle)
    local network=g_cpStreetNetwork
    local x,y,z=getWorldTranslation(vehicle:getAIDirectionNode())
    local best,chosen=math.huge,nil
    -- Choose a directed road pose, not just an isolated or terminal waypoint.
    for from,targets in pairs(network.edges) do
        local a=network.nodes[from]
        for to in pairs(targets) do
            local b=network.nodes[to]
            if a and b then
                local dx,dz=b.x-a.x,b.z-a.z
                local length=math.sqrt(dx*dx+dz*dz)
                local d=(a.x-x)^2+(a.z-z)^2
                if length>0.1 and d<best then
                    best=d;chosen={id=from,x=a.x,y=a.y or y,z=a.z,
                        angle=MathUtil.getYRotationFromDirection(dx,dz)}
                end
            end
        end
    end
    return chosen
end

function CpAIJobCombineUnloader:prepareStreetUnloadCycle()
    if not CpStreetNetwork.isAvailable() then return CpUnloaderStreetTransfer.fail(self,'street mode unavailable') end
    local vehicle=self:getVehicle();local parameters=self.cpJobParameters
    local target=parameters.streetUnloadTarget:getValue()
    local node=g_cpStreetNetwork.nodes[target]
    if not node or not node.name then return CpUnloaderStreetTransfer.fail(self,'unload target deleted') end
    if parameters:hasPipe() then return CpUnloaderStreetTransfer.fail(self,'auger wagons use their existing unloading mode') end
    local entry=CpUnloaderStreetTransfer.chooseEntry(vehicle)
    if not entry then return CpUnloaderStreetTransfer.fail(self,'no directed street entry') end
    local plan=CpStreetCargoPlan.forUnloading(vehicle)
    if #plan==0 then return CpUnloaderStreetTransfer.fail(self,'no cargo that can be unloaded') end
    local x,y,z=getWorldTranslation(vehicle:getAIDirectionNode())
    local dx,_,dz=localDirectionToWorld(vehicle:getAIDirectionNode(),0,0,1)
    self.streetUnloadCycle={revision=g_cpStreetNetwork.revision,target=target,entry=entry,
        field={x=x,y=y,z=z,angle=MathUtil.getYRotationFromDirection(dx,dz)}}
    CpStreetDiagnostics.log(vehicle,'unloader street cycle: target #%d, entry #%d, field return %.1f / %.1f',target,entry.id,x,z)
    return true
end
function CpAIJobCombineUnloader:getStreetRouteRequest()
    local cycle=self.streetUnloadCycle
    if not cycle or cycle.revision~=g_cpStreetNetwork.revision then return nil,'CP_street_invalid' end
    local outbound=self.currentTaskIndex==self.streetUnloadDriveTask.taskIndex
    local goal=outbound and cycle.target or cycle.entry.id
    if outbound and (not g_cpStreetNetwork.nodes[goal] or not g_cpStreetNetwork.nodes[goal].name) then return nil,'CP_street_noTarget' end
    -- Reuse route validation without changing the player's separate street job.
    local facade={cpJobParameters={mode={getValue=function() return 1 end},target={getValue=function() return goal end}},
        getVehicle=function() return self:getVehicle() end}
    local request,error,details=CpAIJobStreet.getStreetRouteRequest(facade,goal,true)
    if not request then return nil,error,details end
    request.unloaderTransfer=true
    if outbound then
        local plan=CpStreetCargoPlan.forUnloading(self:getVehicle())
        if #plan==0 then return nil,'CP_street_transportCargo' end
        request.transport={mode=4,unload=goal,cargo=plan[1].fillType,method=1,phase='unload',plan=plan,trips=1}
    end
    if request.startId==goal and request.distance<=3 then request.atTarget=true end
    return request
end

local setupTasks=CpAIJobCombineUnloader.setupTasks
function CpAIJobCombineUnloader:setupTasks(isServer)
    setupTasks(self,isServer)
    self.streetFieldExitTask=CpAITaskUnloaderFieldTransfer(isServer,self);self.streetFieldExitTask.returnToField=false
    self.streetUnloadDriveTask=CpAITaskStreetDrive(isServer,self)
    self.streetReturnDriveTask=CpAITaskStreetDrive(isServer,self)
    self.streetFieldReturnTask=CpAITaskUnloaderFieldTransfer(isServer,self);self.streetFieldReturnTask.returnToField=true
    self:addTask(self.streetFieldExitTask);self:addTask(self.streetUnloadDriveTask)
    self:addTask(self.streetReturnDriveTask);self:addTask(self.streetFieldReturnTask)
end
local setValues=CpAIJobCombineUnloader.setValues
function CpAIJobCombineUnloader:setValues()
    setValues(self);self.streetUnloadCycle=nil
    for _,task in ipairs({self.streetFieldExitTask,self.streetUnloadDriveTask,self.streetReturnDriveTask,self.streetFieldReturnTask}) do
        task:setVehicle(self:getVehicle())
    end
end
local getNextTaskIndex=CpAIJobCombineUnloader.getNextTaskIndex
function CpAIJobCombineUnloader:getNextTaskIndex(isSkipTask)
    if self.streetUnloadCycle then
        local index=self.currentTaskIndex
        if index==self.combineUnloaderTask.taskIndex then return self.streetFieldExitTask.taskIndex end
        if index==self.streetFieldExitTask.taskIndex then return self.streetUnloadDriveTask.taskIndex end
        if index==self.streetUnloadDriveTask.taskIndex then return self.streetReturnDriveTask.taskIndex end
        if index==self.streetReturnDriveTask.taskIndex then return self.streetFieldReturnTask.taskIndex end
        if index==self.streetFieldReturnTask.taskIndex then
            CpStreetDiagnostics.log(self:getVehicle(),'street unloading finished; resuming combine unloader on the field')
            self.streetUnloadCycle=nil
            return self.combineUnloaderTask.taskIndex
        end
    end
    local index=getNextTaskIndex(self,isSkipTask)
    -- Appended optional tasks must not alter the previous GIANTS unload loop.
    if index==self.streetFieldExitTask.taskIndex then return self:getStartTaskIndex() end
    return index
end

CpAITaskUnloaderFieldTransfer=CpObject(CpAITask)
function CpAITaskUnloaderFieldTransfer:start()
    CpAITask.start(self)
    if not self.isServer then return end
    local cycle=self.job.streetUnloadCycle
    if not cycle or not CpStreetNetwork.isAvailable() or cycle.revision~=g_cpStreetNetwork.revision then
        CpUnloaderStreetTransfer.fail(self.job,'street network changed');return
    end
    local strategy=AIDriveStrategyUnloaderFieldTransfer(self,self.job)
    strategy.transferTarget=self.returnToField and cycle.field or cycle.entry
    CpStreetDiagnostics.log(self.vehicle,'field transfer: %s to %.1f / %.1f',
        self.returnToField and 'return to field' or 'drive to street entry',strategy.transferTarget.x,strategy.transferTarget.z)
    strategy:setAIVehicle(self.vehicle,self.job:getCpJobParameters())
    self.vehicle:startCpWithStrategy(strategy)
end
function CpAITaskUnloaderFieldTransfer:stop(wasJobStopped)
    if self.isServer then self.vehicle:stopCpDriver(wasJobStopped) end
    CpAITask.stop(self,wasJobStopped)
end

AIDriveStrategyUnloaderFieldTransfer=CpObject(AIDriveStrategyCourse)
function AIDriveStrategyUnloaderFieldTransfer:init(task,job)
    AIDriveStrategyCourse.init(self,task,job);self.state=self.states.INITIAL
end
function AIDriveStrategyUnloaderFieldTransfer:isGeneratedCourseNeeded() return false end
function AIDriveStrategyUnloaderFieldTransfer:isSwerveAllowed() return not self.waiting and not self.failed end
function AIDriveStrategyUnloaderFieldTransfer:startWithoutCourse()
    local target=self.transferTarget
    self:startCourse(Course.createStraightForwardCourse(self.vehicle,10),1)
    self.vehicle:prepareForAIDriving()
    self.readySince=g_time;self.waiting=true
    self.targetNode=CpUtil.createNode('cpUnloaderStreetTransfer',target.x,target.z,target.angle)
    setTranslation(self.targetNode,target.x,target.y,target.z)
    local context=PathfinderContext(self.vehicle):offFieldPenalty(0):allowReverse(self:getAllowReversePathfinding())
    context:ignoreFruit(not self.settings.avoidFruit:getValue())
    context:maxIterations(PathfinderUtil.getMaxIterationsForFieldPolygon(self.vehicle:cpGetFieldPolygon()))
    self.pathfinderController:registerListeners(self,self.onTransferPath,self.onTransferFailed)
    self.pathfinderController:findPathToNode(context,self.targetNode,0,0,0)
end
function AIDriveStrategyUnloaderFieldTransfer:onTransferPath(controller,success,course)
    self.waiting=false
    if not success or not course then self.failed=true;return end
    CpStreetDiagnostics.log(self.vehicle,'field transfer path accepted: %d waypoints',course:getNumberOfWaypoints())
    course.cpPathfinderTravel=true;self:startCourse(course,1)
end
function AIDriveStrategyUnloaderFieldTransfer:onTransferFailed() self.waiting=false;self.failed=true end
function AIDriveStrategyUnloaderFieldTransfer:onWaypointPassed(ix,course)
    if not self.waiting and ix>=course:getNumberOfWaypoints() then self.arrived=true end
end
function AIDriveStrategyUnloaderFieldTransfer:getDriveData(dt)
    local gx,_,gz=self.ppc:getGoalPointPosition()
    if self.failed or g_time-self.readySince>60000 and self.waiting then
        self:setMaxSpeed(0)
        if not self.stopRequested then self.stopRequested=true;CpUnloaderStreetTransfer.fail(self.job,'field transfer path failed') end
        return gx,gz,true,0,100
    end
    if not self.vehicle:getIsAIReadyToDrive() and g_time-self.readySince>30000 then
        self.failed=true;return gx,gz,true,0,100
    end
    if self.waiting or not self.vehicle:getIsAIReadyToDrive() then return gx,gz,true,0,100 end
    self:setMaxSpeed(self.settings.fieldSpeed:getValue())
    local forward=not self.ppc:isReversing()
    if not forward then local speed;gx,gz,speed=self:getReverseDriveData();self:setMaxSpeed(speed) end
    self:checkProximitySensors(forward)
    gx,gz=self:getSwerveDriveData(gx,gz,forward)
    if self.arrived then
        self:setMaxSpeed(0)
        if math.abs(self.vehicle.lastSpeedReal or 0)*3600<0.5 and not self.finished then
            self.finished=true;self:setCurrentTaskFinished()
        end
    end
    return gx,gz,forward,self:getMaxSpeed(),100
end
function AIDriveStrategyUnloaderFieldTransfer:delete()
    if self.targetNode then CpUtil.destroyNode(self.targetNode);self.targetNode=nil end
    AIDriveStrategyCourse.delete(self)
end
