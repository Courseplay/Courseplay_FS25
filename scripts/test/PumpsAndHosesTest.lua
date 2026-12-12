-- Run from the repository root. Actual DLC work-area values still need a game test.
dofile('scripts/CpObject.lua')
CpTemporaryObject = function() return {} end
CpDebug = {DBG_IMPLEMENTS=1}
CpUtil = {getName=function() return 'tool' end, debugImplement=function() end}
FillType = {UNKNOWN=0, LIQUIDMANURE=1, DIGESTATE=2}
InfoTextManager = {WAITING_FOR_HOSE_SUPPLY='HOSE'}
Utils = {overwrittenFunction=function(original, fn)
    return function(self, ...) return fn(self, original, ...) end
end}
local sprayed, cultivated = 0, 0
Sprayer = {processSprayerArea=function() sprayed=sprayed+1 return 1,1 end}
FertilizingCultivator = {processCultivatorArea=function() cultivated=cultivated+1 return 1,1 end}
dofile('scripts/ai/util/ImplementUtil.lua')
dofile('scripts/ai/controllers/ImplementController.lua')
dofile('scripts/ai/controllers/PumpsAndHosesController.lua')
dofile('scripts/ai/controllers/SprayerController.lua')
dofile('scripts/ai/controllers/FertilizingCultivatorController.lua')
local count = 0
local function check(value) assert(value); count=count+1 end
local enabled = true
local settings = {sowingMachineFertilizerEnabled={getValue=function() return enabled end}}
local tool = {customEnvironment='pdlc_pumpsAndHosesPack', capacity=0,
    spec_sprayer={supportedSprayTypes={FillType.LIQUIDMANURE}, workAreaParameters={}}}
function tool:getSprayerFillUnitIndex() return 1 end
function tool:getFillUnitCapacity() return self.capacity end
function tool:getFillUnitFillLevel() return 0 end
function tool:getIsSprayerExternallyFilled() return false end
local normal = {capacity=100, spec_sprayer=tool.spec_sprayer}
for _, name in ipairs({'getSprayerFillUnitIndex','getFillUnitCapacity','getFillUnitFillLevel','getIsSprayerExternallyFilled'}) do
    normal[name]=tool[name]
end
normal.customEnvironment=''
local root = {isServer=true, getCpSettings=function() return settings end,
    getChildVehicles=function() return {tool, normal} end,
    getIsCpActive=function() return true end, getLastSpeed=function() return 0 end,
    stopCurrentAIJob=function() error('Unexpected job abort') end}
tool.rootVehicle=root
local events={}
root.actionController={actions={}}
for _, name in ipairs({'lowerToolCarrier','plow','fold'}) do
    table.insert(root.actionController.actions,{name=name,getSourceVehicle=function() return tool end,
        onAIEvent=function(_, event) table.insert(events,name..':'..event) end})
end
g_time=0
local c=PumpsAndHosesController(root)
c.driveStrategy={setInfoText=function() end,clearInfoText=function() end}
check(tool.cpHoseSupplyController==c)
check(rawget(normal,'cpHoseSupplyController')==nil)
check(not ImplementUtil.isSprayerEmpty(tool,settings))
check(ImplementUtil.isSprayerEmpty(normal,settings))
check(select(4,c:getDriveData())==nil)
c:onLowering()
c:onLowering()
check(#events==1 and events[1]=='lowerToolCarrier:onAIImplementEndTurn')
check(select(4,c:getDriveData())==0)
local params=tool.spec_sprayer.workAreaParameters
params.sprayFillLevel=0; params.sprayFillType=FillType.UNKNOWN
Sprayer.processSprayerArea(tool)
check(sprayed==0)
tool.spec_fertilizingCultivator={}
FertilizingCultivator.processCultivatorArea(tool)
check(cultivated==0)
-- Fresh samples continue at standstill, without requiring consumption.
for t=100,1100,100 do
    g_time=t
    params.sprayFillLevel=20; params.sprayFillType=FillType.DIGESTATE
    Sprayer.processSprayerArea(tool)
end
check(select(4,c:getDriveData())==nil)
check(params.sprayFillLevel==0) -- original CP standstill suppression still applies
-- Second work area must not mistake CP's suppression for supply loss.
Sprayer.processSprayerArea(tool)
check(select(4,c:getDriveData())==nil)
g_time=1200
params.sprayFillLevel=0; params.sprayFillType=FillType.UNKNOWN
Sprayer.processSprayerArea(tool)
check(select(4,c:getDriveData())==0)
check(not c:isFuelSaveAllowed())
-- Brief recovery is insufficient, and stale data cannot release the hold.
g_time=1300; params.sprayFillLevel=10; params.sprayFillType=FillType.LIQUIDMANURE
Sprayer.processSprayerArea(tool)
g_time=1400; check(select(4,c:getDriveData())==0)
g_time=2400; check(select(4,c:getDriveData())==0)
c:onRaising()
check(select(4,c:getDriveData())==nil)
check(events[#events]=='lowerToolCarrier:onAIImplementStartTurn')
check(c:isFuelSaveAllowed())
c:onLowering(); check(select(4,c:getDriveData())==0)
c.driveStrategy.states={WORKING={},WAITING_FOR_LOWER={},WAITING_FOR_LOWER_DELAYED={},TURNING={}}
c.driveStrategy.state=c.driveStrategy.states.TURNING
check(select(4,c:getDriveData())==nil)
c.driveStrategy.state=c.driveStrategy.states.WORKING
check(select(4,c:getDriveData())==0)
enabled=false; check(select(4,c:getDriveData())==nil)
enabled=true
c:delete(); check(tool.cpHoseSupplyController==nil)
check(ImplementUtil.isSprayerEmpty(tool,settings))
root.isServer=false
local client=PumpsAndHosesController(root)
client.driveStrategy=c.driveStrategy
client:onLowering()
check(next(client.tools)==nil and tool.cpHoseSupplyController==nil)
check(select(4,client:getDriveData())==nil)
root.isServer=true
root.getChildVehicles=function() return {normal} end
local ordinary=PumpsAndHosesController(root)
check(next(ordinary.tools)==nil and ordinary:isFuelSaveAllowed())
print('PumpsAndHosesTest: '..count..' assertions passed')
