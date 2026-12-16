--- Transport-only strategy: no fieldwork startup, lowering or turn-on events.
AIDriveStrategyStreet=CpObject(AIDriveStrategyCourse)
AIDriveStrategyStreet.MAX_SPEED=15
function AIDriveStrategyStreet:init(task,job)
    AIDriveStrategyCourse.init(self,task,job)
    -- Base setup/startCourse can log before the first update or waypoint.
    self.state=self.states.INITIAL
end
function AIDriveStrategyStreet:isGeneratedCourseNeeded() return false end
function AIDriveStrategyStreet:startWithoutCourse()
    self.state=self.states.INITIAL
    self:startCourse(Course(self.vehicle,self.routePoints,true),1)
    self.vehicle:prepareForAIDriving()
    self.preparing=true;self.preparingAt=g_time
    self.destination=self.routePoints[#self.routePoints]
end
function AIDriveStrategyStreet:getDriveData(dt)
    local gx,_,gz=self.ppc:getGoalPointPosition()
    -- Initial testing is deliberately slow. Tight curves need densely placed
    -- network points; junction smoothing is a later milestone.
    self:setMaxSpeed(self.MAX_SPEED)
    if self.preparing then
        self:setMaxSpeed(0)
        if self.vehicle:getIsAIReadyToDrive() then self.preparing=false
        elseif g_time-self.preparingAt>30000 then
            self.vehicle:stopCurrentAIJob(AIMessageErrorUnknown.new())
        end
        return gx,gz,true,0,100
    end
    local x,_,z=getWorldTranslation(self.vehicle:getAIDirectionNode())
    local distance=math.sqrt((x-self.destination.x)^2+(z-self.destination.z)^2)
    self:setMaxSpeed(math.max(2,math.min(self.MAX_SPEED,distance*2)))
    if self.course:isCloseToLastWaypoint(15) then
        self:setMaxSpeed(5)
        if distance<1.5 then self.arrived=true end
    end
    if self.arrived then
        self:setMaxSpeed(0)
        if (self.vehicle.lastSpeedReal or 0)*3600<0.5 then self:setCurrentTaskFinished() end
    end
    self:checkProximitySensors(true)
    return gx,gz,true,self:getMaxSpeed(),100
end
function AIDriveStrategyStreet:onWaypointPassed(ix,course)
    if ix>=course:getNumberOfWaypoints() then self.arrived=true end
end
