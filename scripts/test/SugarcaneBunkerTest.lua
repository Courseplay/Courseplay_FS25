-- Standalone tests: lua scripts/test/SugarcaneBunkerTest.lua
-- GIANTS engine stand-ins exercise the real controller and unloading-state functions.
dofile('scripts/CpObject.lua')
ImplementController=CpObject()
AIDriveStrategyFieldWorkCourse=CpObject()
AIDriveStrategyFieldWorkCourse.normalFillLevelFullPercentage=99.5
AIDriveStrategyFieldWorkCourse.getDriveData=function(self)
    self:setMaxSpeed(10)
    return nil,nil,true,self.maxSpeed
end
FillType={SUGARCANE=1}
Markers={refreshMarkerNodes=function() end}
AIUtil={isStopped=function(v) return v.stopped end}
FSBaseMission={INGAME_NOTIFICATION_CRITICAL=1}
g_i18n={getText=function() return 'Full: %s' end}
g_currentMission={addIngameNotification=function() end}
dofile('scripts/ai/controllers/CombineController.lua')
dofile('scripts/ai/strategies/AIDriveStrategyCombineCourse.lua')
local count=0
local function test(name,fn)
    g_updateLoopIndex=5
    fn();count=count+1;print('PASS '..name)
end
local function setting(value) return {getValue=function() return value end} end
local function controller(capacity,raw,free,typeName)
    local implement={typeName=typeName or 'FS25_DLC.combineCutterFruitPreparer',capacity=capacity,raw=raw,free=free,sugar=true}
    implement.getFillUnitCapacity=function(self) return self.capacity end
    implement.getFillUnitFillLevel=function(self) return self.raw end
    implement.getFillUnitFreeCapacity=function(self) return self.free end
    implement.getFillUnitSupportsFillType=function(self,index,fillType) assert(index==1 and fillType==1);return self.sugar end
    return setmetatable({implement=implement,vehicle={typeName='tractor'},combineSpec={fillUnitIndex=1,loadingDelay=0,loadingDelaySlots={}}},
        {__index=CombineController}),implement
end
local function fixture(capacity,raw,free,typeName)
    local c,i=controller(capacity or 1000,raw or 0,free or 1000,typeName)
    local states={WORKING={},WAITING_FOR_LOWER={},TURNING={}}
    for name,value in pairs(AIDriveStrategyCombineCourse.myStates) do states[name]=value end
    local s=setmetatable({combineController=c,states=states,state=states.WORKING,maxSpeed=math.huge,
        fillLevelFullPercentage=99.5,fieldWorkCourse={},resumes=0,calls=0,trailer=false,pauseUnload=false,
        temporaryHold={get=function() return false end},stopDisabledAfterEmpty={set=function() end},
        settings={selfUnload=setting(false),avoidFruit=setting(false)},
        vehicle={stopped=true,cpIsFieldBoundaryDetectionRunning=function() return false end,
            cpGetFieldPolygon=function() return {} end,getSpeedLimit=function() return 10 end,
            getCurrentHelper=function() return {name='Test'} end}}, {__index=AIDriveStrategyCombineCourse})
    s.pipeController={isInAllowedState=function() return true end,isFillableTrailerUnderPipe=function() return s.trailer end}
    s.setMaxSpeed=function(self,speed) self.maxSpeed=math.min(self.maxSpeed,speed) end
    s.debug=function() end;s.debugSparse=function() end
    s.updateAIWorkStart=function() return true end;s.handlePipe=function() end;s.measureBackDistance=function() end
    s.checkRendezvous=function() end;s.checkBlockingUnloader=function() end;s.checkFruit=function() end
    s.shouldStopForUnloading=function(self) return self.pauseUnload end
    s.shouldWaitAtEndOfRow=function() return false end
    s.isTurning=function(self) return self.state==self.states.TURNING end
    s.isFinishingRow=function() return true end
    s.getBestWaypointToContinueFieldWork=function() return 5 end
    s.rememberCourse=function(self,course,ix) self.rememberedCourse,self.rememberedIx=course,ix end
    s.raiseImplements=function(self) self.raised=true end
    s.changeToFieldWork=function(self) self.resumes=self.resumes+1;self.state=self.states.WAITING_FOR_LOWER end
    s.isWaitingForUnload=function(self) return self.unloadState==self.states.WAITING_FOR_UNLOAD_ON_FIELD end
    s.callUnloaderWhenNeeded=function(self) self.calls=self.calls+1 end
    return s,c,i
end
local function tick(s)
    s.maxSpeed=math.huge
    s:getDriveData(16,0,0)
end

test('finite sugarcane bunker is not classified as an endless chopper',function()
    local c=controller(1000,0,1000)
    assert(c:isSugarcaneHarvesterWithBunker() and not c:alwaysNeedsUnloader() and not c:isChopper())
end)
test('sugarcane detection uses the implement rather than its tractor',function()
    local c=controller(1000,0,1000)
    assert(c:isSugarcaneHarvester())
    c.implement.typeName='combine'
    c.vehicle.typeName='combineCutterFruitPreparer'
    assert(not c:isSugarcaneHarvester())
end)
test('similar vehicle type for a different crop remains unchanged',function()
    local c,i=controller(1000,100,0)
    i.sugar=false
    assert(not c:isSugarcaneHarvesterWithBunker() and c:getFillLevel()==100)
end)
test('reserved DLC capacity is reflected in the effective fill level',function()
    local c=controller(1000,100,0)
    assert(c:getFillLevel()==1000 and c:getFillLevelPercentage()==100)
end)
test('incoming fruit is included without adding reserved capacity twice',function()
    local c=controller(1000,100,850)
    c.combineSpec.loadingDelay=1
    c.combineSpec.loadingDelaySlots={{valid=true,fillLevelDelta=50},{valid=false,fillLevelDelta=900}}
    assert(c:getFillLevel()==150)
end)
test('pending fruit is retained if free capacity does not include it',function()
    local c=controller(1000,100,900)
    c.combineSpec.loadingDelay=1;c.combineSpec.loadingDelaySlots={{valid=true,fillLevelDelta=50}}
    assert(c:getFillLevel()==150)
end)
test('ordinary combine retains its existing raw plus pending calculation',function()
    local c=controller(1000,100,0,'combine')
    c.combineSpec.loadingDelay=1;c.combineSpec.loadingDelaySlots={{valid=true,fillLevelDelta=50}}
    assert(c:getFillLevel()==150)
end)
test('invalid free-capacity readings fall back to the original calculation',function()
    local c,i=controller(1000,100,1000)
    for _,value in ipairs({-1,1001,math.huge,0/0,'bad'}) do i.free=value;assert(c:getFillLevel()==100) end
    i.free=nil;assert(c:getFillLevel()==100)
end)
test('unbuffered infinite harvesters keep their existing continuous-unloader rule',function()
    local c=controller(math.huge,0,math.huge)
    assert(not c:isSugarcaneHarvesterWithBunker() and c:alwaysNeedsUnloader() and c:isChopper())
end)
test('zero capacity does not get the buffered-bunker treatment',function()
    local c=controller(0,0,0)
    assert(not c:isSugarcaneHarvesterWithBunker())
end)
test('sugarcane with free buffer can work without a trailer',function()
    local s=fixture(1000,100,900)
    tick(s)
    assert(s.state==s.states.WORKING and s.maxSpeed==10)
end)
test('full reserved capacity stops the harvester in the same update',function()
    local s=fixture(1000,100,0)
    tick(s)
    assert(s.state==s.states.UNLOADING_ON_FIELD and s.unloadState==s.states.STOPPING_FOR_UNLOAD and s.maxSpeed==0)
    assert(s.rememberedCourse==s.fieldWorkCourse and s.rememberedIx==5)
end)
test('buffered sugarcane waits on its course instead of making a grain-combine pocket',function()
    local s=fixture(1000,1000,0)
    s.settings.avoidFruit=setting(true)
    s.shouldMakePocket=function() error('buffered sugarcane must not make a pocket') end
    s.shouldPullBack=function() error('buffered sugarcane must not pull back') end
    tick(s)
    assert(s.unloadState==s.states.STOPPING_FOR_UNLOAD)
end)
test('waiting transition raises implements only after the vehicle has stopped',function()
    local s=fixture(1000,1000,0)
    s.vehicle.stopped=false;tick(s);tick(s)
    assert(s.unloadState==s.states.STOPPING_FOR_UNLOAD and not s.raised)
    s.vehicle.stopped=true;tick(s)
    assert(s.unloadState==s.states.WAITING_FOR_UNLOAD_ON_FIELD and s.raised)
end)
test('a trailer under the pipe never bypasses a still-full bunker',function()
    local s=fixture(1000,1000,0)
    tick(s);tick(s);s.trailer=true;tick(s)
    assert(s.resumes==0 and s.maxSpeed==0)
end)
test('small discharge below the full threshold does not cause stop-start oscillation',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=990,10;tick(s)
    assert(not s:isFull() and s.resumes==0 and s.maxSpeed==0)
end)
test('at five percent free space work resumes even without a receiver',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=950,50;tick(s)
    assert(s.resumes==1 and s.state==s.states.WAITING_FOR_LOWER)
end)
test('pending reserved fruit prevents premature restart',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=900,10;tick(s)
    assert(s.resumes==0)
end)
test('existing stop-for-unloading preference remains authoritative',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=900,100;s.pauseUnload=true;tick(s)
    assert(s.resumes==0)
    s.pauseUnload=false;tick(s);assert(s.resumes==1)
end)
test('the existing five-loop delay before checking restart is retained',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=900,100
    g_updateLoopIndex=6;tick(s);assert(s.resumes==0)
    g_updateLoopIndex=10;tick(s);assert(s.resumes==1)
end)
test('ordinary combines keep their original restart threshold',function()
    local s,c,i=fixture(1000,1000,0,'combine')
    tick(s);tick(s);i.raw,i.free=990,10;tick(s)
    assert(s.resumes==1)
end)
test('infinite-capacity harvester still waits without a receiver and resumes with one',function()
    local s=fixture(math.huge,0,math.huge)
    tick(s);tick(s);tick(s);assert(s.resumes==0)
    s.trailer=true;tick(s);assert(s.resumes==1)
end)
test('explicit self-unloading retains its existing precedence',function()
    local s=fixture(1000,1000,0)
    s.settings.selfUnload=setting(true)
    s.startSelfUnload=function(self,state) self.selfUnloadRequested=state;return true end
    tick(s)
    assert(s.selfUnloadRequested==s.states.DRIVING_TO_SELF_UNLOAD)
end)
test('complete buffered cycle keeps the course and can fill and wait again',function()
    local s,c,i=fixture(1000,200,800)
    tick(s);assert(s.state==s.states.WORKING)
    i.raw,i.free=900,0
    tick(s);assert(s.unloadState==s.states.STOPPING_FOR_UNLOAD)
    tick(s);assert(s.unloadState==s.states.WAITING_FOR_UNLOAD_ON_FIELD)
    tick(s);assert(s.resumes==0 and s.calls>0)
    i.raw,i.free=940,60;tick(s)
    assert(s.resumes==1 and s.state==s.states.WAITING_FOR_LOWER and s.rememberedIx==5)
    -- The existing fieldwork lowering/startup machinery owns this transition.
    s.state=s.states.WORKING
    tick(s);assert(s.maxSpeed>0)
    i.raw,i.free=1000,0;tick(s)
    assert(s.unloadState==s.states.STOPPING_FOR_UNLOAD and s.maxSpeed==0)
end)

test('restart diagnostic survives the actual two-stage Courseplay logging format',function()
    local s,c,i=fixture(1000,1000,0)
    tick(s);tick(s);i.raw,i.free=900,100
    local function loadFunction(file,declaration)
        local handle=assert(io.open(file,'r'));local source=handle:read('*a');handle:close()
        local start=assert(source:find(declaration,1,true))
        local finish=assert(source:find('\nend',start,true))
        assert(loadstring(source:sub(start,finish+3)))()
    end
    AIDriveStrategyCourse={}
    CpDebug={isChannelActive=function() return true end,getText=function() return 'test' end}
    CpUtil={debugEnabledForVehicle=function() return true end,getName=function() return 'CH950' end,
        try=function(fn,...) return fn(...) end}
    getDate=function() return ':00' end
    loadFunction('scripts/CpUtil.lua','function CpUtil.internalPrint(tag, ...)')
    loadFunction('scripts/CpUtil.lua','function CpUtil.internalPrintVehicle(vehicle, tag, str, ...)')
    loadFunction('scripts/CpUtil.lua','function CpUtil.debugVehicle(channel, vehicle, ...)')
    loadFunction('scripts/ai/strategies/AIDriveStrategyCourse.lua','function AIDriveStrategyCourse:debug(...)')
    s.debug=AIDriveStrategyCourse.debug
    s.getStateAsString=function() return 'WAITING_FOR_UNLOAD_ON_FIELD' end
    local originalPrint=print
    local message
    print=function(text) message=text end
    tick(s)
    print=originalPrint
    assert(s.resumes==1 and message and message:find('90.0 percent',1,true))
end)

print('Sugarcane bunker regression tests: '..count..' passed')
