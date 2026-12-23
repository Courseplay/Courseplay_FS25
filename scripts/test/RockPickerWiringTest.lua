--- Wiring of the rock picker job: savegame keys, multiplayer sync, HUD mode, job start, info texts, mod
--- description and translations. Engine classes are stand-ins; the Courseplay files under test are the real ones.
--- Run from scripts/test: lua RockPickerWiringTest.lua
lu = require("luaunit")
package.path = package.path .. ";../?.lua"
require('CpObject')

local ROOT = '../../'

local function readFile(path)
    local f = assert(io.open(ROOT .. path, 'r'), 'missing file ' .. path)
    local s = f:read('*a')
    f:close()
    return s
end

local function fileExists(path)
    local f = io.open(ROOT .. path, 'r')
    if f then
        f:close()
        return true
    end
    return false
end

------------------------------------------------------------------------------------------------------------------------
--- Stand-ins
------------------------------------------------------------------------------------------------------------------------
local schemaKeys = {}
Vehicle = { xmlSchemaSavegame = {} }
CpJobParameters = {
    registerXmlSchema = function(schema, key)
        table.insert(schemaKeys, key)
    end
}
CpAIWorker = {}
StonePicker = {}
FarmManager = { SPECTATOR_FARM_ID = 0 }
AIJobType = { ROCK_PICKER_CP = 42 }
SpecializationUtil = {
    hasSpecialization = function(spec, specs)
        for _, s in ipairs(specs) do
            if s == spec then
                return true
            end
        end
        return false
    end,
}
CpAIFieldWorker = { KEY = '.FS25_Courseplay.cpAIFieldWorker' }
g_currentModName = 'FS25_Courseplay'

--- A job with stream and xml calls recorded in order.
local function newJob(log, name)
    local job = { name = name }
    local params = {
        loadFromXMLFile = function(_, xmlFile, key)
            table.insert(log, 'load ' .. name .. ' ' .. key)
        end,
        saveToXMLFile = function(_, xmlFile, key)
            table.insert(log, 'save ' .. name .. ' ' .. key)
        end,
        validateSettings = function() end,
    }
    function job:getCpJobParameters()
        return params
    end
    function job:setVehicle(v)
        self.vehicle = v
    end
    function job:readStream()
        table.insert(log, 'read ' .. name)
    end
    function job:writeStream()
        table.insert(log, 'write ' .. name)
    end
    function job:applyCurrentState(vehicle, mission, farmId, isDirectStart, reset)
        table.insert(log, 'apply ' .. name .. ' farm ' .. tostring(farmId) .. (reset and ' here' or ''))
    end
    function job:setValues()
    end
    function job:validate()
        return true
    end
    function job:copyFrom()
    end
    return job
end

dofile('../specializations/CpAIRockPicker.lua')

local function newVehicle(log, options)
    options = options or {}
    local jobs = {}
    g_currentMission = {
        aiJobTypeManager = {
            createJob = function(_, jobType)
                assert(jobType == AIJobType.ROCK_PICKER_CP)
                local job = newJob(log, #jobs == 0 and 'cpJob' or 'cpJobStartAtLastWp')
                table.insert(jobs, job)
                return job
            end
        },
        playerSystem = { getLocalPlayer = function() return options.player end },
    }
    local vehicle = {
        ['spec_' .. CpAIRockPicker.SPEC_NAME] = {},
        hasPicker = options.hasPicker ~= false,
        hudRockPicker = options.hudRockPicker,
        cpIsHudRockPickerJobSelected = function(self) return self.hudRockPicker end,
        getCanStartCpRockPicker = function(self) return self.hasPicker end,
        getIsCpCourseRecorderActive = function() return false end,
        getOwnerFarmId = function() return 5 end,
    }
    CpAIRockPicker.onLoad(vehicle, nil)
    return vehicle
end

AIUtil = { hasImplementWithSpecialization = function(vehicle, spec) return vehicle.hasPicker end }
local sentEvents = {}
g_client = { getServerConnection = function()
    return { sendEvent = function(_, e) table.insert(sentEvents, e) end }
end }
AIJobStartRequestEvent = { new = function(job, farmId) return { job = job, farmId = farmId } end }

------------------------------------------------------------------------------------------------------------------------
--- Tests
------------------------------------------------------------------------------------------------------------------------
TestRockPickerSpec = {}

function TestRockPickerSpec:testSchemaUsesOwnKey()
    schemaKeys = {}
    CpAIRockPicker.initSpecialization()
    lu.assertEquals(schemaKeys, {
        'vehicles.vehicle(?).FS25_Courseplay.cpAIRockPicker.cpJob',
        'vehicles.vehicle(?).FS25_Courseplay.cpAIRockPicker.cpJobStartAtLastWp' })
end

--- Both jobs load from the rock picker key (the bale finder loads its second job from the field worker key).
function TestRockPickerSpec:testSaveAndLoadUseTheSameKeys()
    local log = {}
    local vehicle = newVehicle(log)
    CpAIRockPicker.saveToXMLFile(vehicle, {}, 'vehicles.vehicle(3).FS25_Courseplay.cpAIRockPicker', {})
    CpAIRockPicker.onLoadFinished(vehicle, { xmlFile = {}, key = 'vehicles.vehicle(3)' })
    lu.assertEquals(log, {
        'save cpJob vehicles.vehicle(3).FS25_Courseplay.cpAIRockPicker.cpJob',
        'save cpJobStartAtLastWp vehicles.vehicle(3).FS25_Courseplay.cpAIRockPicker.cpJobStartAtLastWp',
        'load cpJob vehicles.vehicle(3).FS25_Courseplay.cpAIRockPicker.cpJob',
        'load cpJobStartAtLastWp vehicles.vehicle(3).FS25_Courseplay.cpAIRockPicker.cpJobStartAtLastWp',
    })
end

function TestRockPickerSpec:testStreamsTheJob()
    local log = {}
    local vehicle = newVehicle(log)
    CpAIRockPicker.onWriteStream(vehicle, 1, {})
    CpAIRockPicker.onReadStream(vehicle, 1, {})
    lu.assertEquals(log, { 'write cpJob', 'read cpJob' })
end

--- The rock picker job is only handed out when it is the job selected in the HUD.
function TestRockPickerSpec:testStartableOnlyWhenSelectedInHud()
    local log = {}
    local other = { name = 'other' }
    local super = function() return other end
    local vehicle = newVehicle(log, { hudRockPicker = false })
    lu.assertEquals(CpAIRockPicker.getCpStartableJob(vehicle, super, true), other)
    lu.assertEquals(CpAIRockPicker.getCpStartableJob(vehicle, super, false), other)
    vehicle.hudRockPicker = true
    lu.assertEquals(CpAIRockPicker.getCpStartableJob(vehicle, super, true).name, 'cpJob')
    vehicle.hasPicker = false
    lu.assertFalse(CpAIRockPicker.getCpStartableJob(vehicle, super, true))
end

--- Key bind and AutoDrive start: the owner's farm (5) as the HUD start and the other CP jobs, never the local
--- player's farm (2).
function TestRockPickerSpec:testStartFarm()
    local log = {}
    sentEvents = {}
    local vehicle = newVehicle(log, { hudRockPicker = true, player = { farmId = 2 } })
    lu.assertTrue(CpAIRockPicker.startCpAtFirstWp(vehicle, function() return false end))
    lu.assertEquals(sentEvents[1].farmId, 5)
    lu.assertEquals(log[#log], 'apply cpJob farm 5 here')
    vehicle = newVehicle(log, { hudRockPicker = true, player = nil })
    lu.assertTrue(CpAIRockPicker.startCpAtLastWp(vehicle, function() return false end))
    lu.assertEquals(sentEvents[2].farmId, 5)
    lu.assertEquals(sentEvents[2].job.name, 'cpJobStartAtLastWp')
    -- not selected: the other jobs
    vehicle = newVehicle(log, { hudRockPicker = false })
    lu.assertEquals(CpAIRockPicker.startCpAtFirstWp(vehicle, function() return 'super' end), 'super')
    lu.assertEquals(#sentEvents, 2)
end

------------------------------------------------------------------------------------------------------------------------
--- Sync events: every job of a vehicle is written and read in the same order
------------------------------------------------------------------------------------------------------------------------
TestRockPickerSync = {}

local function loadEvent(file)
    Event = { new = function(mt) return setmetatable({}, mt) end }
    Class = function(class, base)
        return { __index = class }
    end
    InitEventClass = function() end
    NetworkUtil = { readNodeObject = function() return TestRockPickerSync.vehicle end, writeNodeObject = function() end }
    dofile(file)
end

local function streamSpec(log, name)
    return {
        onReadStream = function(vehicle) table.insert(log, 'read ' .. name) end,
        onWriteStream = function(vehicle) table.insert(log, 'write ' .. name) end,
    }
end

function TestRockPickerSync:testSyncOnLeave()
    loadEvent('../events/CpJobSyncOnLeaveEvent.lua')
    local log = {}
    local savedRockPicker = CpAIRockPicker
    CpAIBunkerSiloWorker = streamSpec(log, 'bunkerSilo')
    CpAICombineUnloader = streamSpec(log, 'unloader')
    CpAIBaleFinder = streamSpec(log, 'baleFinder')
    CpAISiloLoaderWorker = streamSpec(log, 'siloLoader')
    CpAIRockPicker = streamSpec(log, 'rockPicker')
    local e = CpJobSyncOnLeaveEvent.new({})
    e:writeStream(1, {})
    local written = log
    log = {}
    CpAIBunkerSiloWorker = streamSpec(log, 'bunkerSilo')
    CpAICombineUnloader = streamSpec(log, 'unloader')
    CpAIBaleFinder = streamSpec(log, 'baleFinder')
    CpAISiloLoaderWorker = streamSpec(log, 'siloLoader')
    CpAIRockPicker = streamSpec(log, 'rockPicker')
    e:readStream(1, {})
    CpAIRockPicker = savedRockPicker
    lu.assertEquals(written[#written], 'write rockPicker')
    lu.assertEquals(log[#log], 'read rockPicker')
    lu.assertEquals(#written, #log)
end

function TestRockPickerSync:testStartAtLastWpSync()
    loadEvent('../events/CpJobStartAtLastWpSyncEvent.lua')
    local log = {}
    local function job(name)
        return {
            readStream = function() table.insert(log, 'read ' .. name) end,
            writeStream = function() table.insert(log, 'write ' .. name) end,
        }
    end
    local vehicle = {
        spec_cpAIFieldWorker = { cpJobStartAtLastWp = job('fieldWork') },
        spec_cpAIBaleFinder = { cpJobStartAtLastWp = job('baleFinder') },
        spec_cpAIRockPicker = { cpJobStartAtLastWp = job('rockPicker') },
    }
    TestRockPickerSync.vehicle = vehicle
    local e = CpJobStartAtLastWpSyncEvent.new(vehicle)
    e:writeStream(1, {})
    e:readStream(1, {})
    lu.assertEquals(log, { 'write fieldWork', 'write baleFinder', 'write rockPicker',
                           'read fieldWork', 'read baleFinder', 'read rockPicker' })
end

------------------------------------------------------------------------------------------------------------------------
--- Configuration files
------------------------------------------------------------------------------------------------------------------------
TestRockPickerConfig = {}

--- Saved HUD values 1 to 5 keep their meaning; the rock picker is value 7 with its own text at the end.
function TestRockPickerConfig:testHudModeValue()
    local xml = readFile('config/HudSettingsSetup.xml'):gsub('<!%-%-.-%-%->', '')
    local values, texts = {}, {}
    for name, value in xml:gmatch('<Value name="([%w_]+)"[^>]*>(%d+)</Value>') do
        table.insert(values, { name = name, value = tonumber(value) })
    end
    for text in xml:gmatch('<Text prefix="false">([%w_]+)</Text>') do
        table.insert(texts, text)
    end
    lu.assertEquals(#values, #texts)
    for i = 1, 5 do
        lu.assertEquals(values[i].value, i)
    end
    lu.assertEquals(values[#values].name, 'ROCK_PICKER_SELECTED')
    lu.assertEquals(values[#values].value, 7)
    lu.assertEquals(texts[#texts], 'CP_job_rockPicker')
    lu.assertStrContains(xml, 'isDisabled="isRockPickerModeDisabled"')
    local hud = readFile('scripts/specializations/CpHud.lua')
    lu.assertStrContains(hud, 'function CpHud:isRockPickerModeDisabled()')
    lu.assertStrContains(hud, '"cpIsHudRockPickerJobSelected", CpHud.cpIsHudRockPickerJobSelected')
end

--- A HUD or key start (the fifth argument) takes the tractor's place, not the field of an earlier job.
function TestRockPickerConfig:testAHudStartTakesTheTractorsField()
    local saved = { CpAIJob, FieldPlot, getWorldTranslation, localDirectionToWorld, MathUtil, CpAIJobRockPicker,
                    CpFieldUtil }
    local onField = true
    CpFieldUtil = { isOnField = function() return onField end }
    CpAIJob = CpObject()
    -- as CpAIJob.applyCurrentState: an empty start position is filled with the tractor's pose
    function CpAIJob:applyCurrentState()
        local p = self.cpJobParameters.startPosition
        if p:getPosition() == nil then
            p.x, p.z, p.angle = 500, 600, 0
        end
    end
    FieldPlot = CpObject()
    getWorldTranslation = function() return 500, 0, 600 end
    localDirectionToWorld = function() return 0, 0, 1 end
    MathUtil = { getYRotationFromDirection = function() return 0 end }
    dofile('../ai/jobs/CpAIJobRockPicker.lua')
    local function position()
        local p = { x = 10, z = 20 }
        p.setPosition = function(self, x, z) self.x, self.z = x, z end
        p.getPosition = function(self) return self.x, self.z end
        p.setAngle = function(self, a) self.angle = a end
        return p
    end
    local function start(reset, noMarker)
        local job = { cpJobParameters = { validateSettings = function() end, fieldPosition = position(),
                                          startPosition = position() }, copyFrom = function() end }
        if noMarker then
            job.cpJobParameters.startPosition.x, job.cpJobParameters.startPosition.z = nil, nil
        end
        -- a HUD start runs on the vehicle's own saved job
        CpAIJobRockPicker.applyCurrentState(job, { rootNode = 1, getCpRockPickerJob = function() return job end },
                nil, 1, true, reset)
        return job.cpJobParameters
    end
    local hud, script = start(true), start(nil)
    local unmarked = start(true, true)
    -- beside the field (at a dump line): the field of the last job is kept
    onField = false
    local beside = start(true)
    CpAIJob, FieldPlot, getWorldTranslation, localDirectionToWorld, MathUtil, CpAIJobRockPicker, CpFieldUtil =
            saved[1], saved[2], saved[3], saved[4], saved[5], saved[6], saved[7]
    -- the finish marker of the AI menu is never moved
    lu.assertEquals({ hud.fieldPosition.x, hud.fieldPosition.z, hud.startPosition.x }, { 500, 600, 10 })
    lu.assertEquals({ beside.fieldPosition.x, beside.fieldPosition.z }, { 10, 20 })
    -- no marker set: none is made from where the tractor stands
    lu.assertNil(unmarked.startPosition.x)
    lu.assertEquals({ script.fieldPosition.x, script.fieldPosition.z }, { 10, 20 })
end

--- The MP sync of info texts has 31 bits, all used upstream: the rock picker adds none and its stop messages use the
--- game's notification.
function TestRockPickerConfig:testInfoTexts()
    local xml = readFile('config/InfoTexts.xml'):gsub('<!%-%-.-%-%->', '')
    local n = 0
    for _ in xml:gmatch('<InfoText ') do
        n = n + 1
    end
    local limit = tonumber(readFile('scripts/ai/InfoTextsManager.lua'):match('InfoTextManager.NUM_BITS = (%d+)'))
    lu.assertTrue(n <= limit, string.format('%d info texts, %d allowed', n, limit))
    lu.assertNil(xml:find('ROCK_PICKER'))
end

local newFiles = {
    'scripts/ai/rockPicker/RockPickerConstants.lua',
    'scripts/ai/rockPicker/RockPickerGeometry.lua',
    'scripts/ai/rockPicker/RockPickerPlanner.lua',
    'scripts/ai/rockPicker/RockPickerHopper.lua',
    'scripts/ai/rockPicker/RockPickerLedger.lua',
    'scripts/ai/rockPicker/RockPickerRecovery.lua',
    'scripts/ai/rockPicker/RockPickerSession.lua',
    'scripts/ai/rockPicker/RockPickerDischargeMonitor.lua',
    'scripts/ai/rockPicker/RockPickerDumpSites.lua',
    'scripts/ai/rockPicker/RockPickerScanner.lua',
    'scripts/ai/rockPicker/RockPickerController.lua',
    'scripts/ai/strategies/AIDriveStrategyRockPicker.lua',
    'scripts/ai/jobs/CpAIJobRockPicker.lua',
    'scripts/ai/tasks/CpAITaskRockPicker.lua',
    'scripts/gui/hud/CpRockPickerHudPage.lua',
}

function TestRockPickerConfig:testModDesc()
    local modDesc = readFile('modDesc.xml')
    local position = {}
    local ix = 0
    for file in modDesc:gmatch('<sourceFile filename="([^"]+)"') do
        ix = ix + 1
        position[file] = ix
    end
    for _, file in ipairs(newFiles) do
        lu.assertNotNil(position[file], file .. ' not in modDesc')
        lu.assertTrue(fileExists(file), file .. ' missing')
    end
    -- load order: the pure modules before their users, the controller after its base class
    lu.assertTrue(position['scripts/ai/rockPicker/RockPickerConstants.lua'] <
            position['scripts/ai/rockPicker/RockPickerGeometry.lua'])
    lu.assertTrue(position['scripts/ai/rockPicker/RockPickerGeometry.lua'] <
            position['scripts/ai/rockPicker/RockPickerPlanner.lua'])
    lu.assertTrue(position['scripts/ai/controllers/ImplementController.lua'] <
            position['scripts/ai/rockPicker/RockPickerController.lua'])
    lu.assertTrue(position['scripts/ai/strategies/AIDriveStrategyCourse.lua'] <
            position['scripts/ai/strategies/AIDriveStrategyRockPicker.lua'])
    lu.assertTrue(position['scripts/ai/rockPicker/RockPickerDumpSites.lua'] <
            position['scripts/ai/strategies/AIDriveStrategyRockPicker.lua'])
    lu.assertStrContains(modDesc, '<specialization name="cpAIRockPicker" className="CpAIRockPicker" ' ..
            'filename="scripts/specializations/CpAIRockPicker.lua"/>')
    lu.assertStrContains(readFile('Courseplay.lua'),
            'CpAIRockPicker.register(typeManager, typeName, typeEntry.specializations)')
    lu.assertStrContains(readFile('scripts/ai/jobs/CpAIJob.lua'), 'register(CpAIJobRockPicker)')
    lu.assertStrContains(readFile('scripts/ai/AIMessages.lua'), 'register(AIMessageErrorRockPickerFull)')
    lu.assertTrue(fileExists('config/jobParameters/RockPickerJobParameterSetup.xml'))
    lu.assertTrue(fileExists('config/gamePadHud/RockPickerGamePadHudPage.xml'))
end

--- Every text key the rock picker code reads has an English text in both translation files.
function TestRockPickerConfig:testTranslations()
    local en = readFile('translations/translation_en.xml')
    local master = readFile('config/MasterTranslations.xml')
    local keys = {}
    local sources = {}
    for _, f in ipairs(newFiles) do
        table.insert(sources, readFile(f))
    end
    table.insert(sources, readFile('scripts/ai/AIMessages.lua'))
    for _, s in ipairs(sources) do
        for key in s:gmatch('"(CP_[%w_]+)"') do
            keys[key] = true
        end
        for key in s:gmatch("'(CP_[%w_]+)'") do
            keys[key] = true
        end
    end
    keys['CP_job_rockPicker'] = true
    local n = 0
    for key in pairs(keys) do
        if key:find('[Rr]ockPicker') or key:find('PicksRocks') then
            n = n + 1
            lu.assertStrContains(en, 'name="' .. key .. '"', false)
            local entry = master:match('<Translation name="' .. key .. '">(.-)</Translation>')
            lu.assertNotNil(entry, key .. ' not in MasterTranslations.xml')
            lu.assertStrContains(entry, '<Text language="en">')
        end
    end
    -- 13 with the large rocks report (CP_rockPicker_finishReportLarge; the HUD label is checked in
    -- testJobParameterSetup, CpStatus is not a new file)
    lu.assertEquals(n, 13, 'rock picker keys')
end

--- The job parameters: drive-to start position and field position, nothing else.
-- a quarter of a square metre (one stone pixel) left over must not be reported as nothing left
function testFinishReportShowsASmallAreaLeft()
    for _, file in ipairs({ 'translations/translation_en.xml', 'config/MasterTranslations.xml' }) do
        local xml = readFile(file)
        local found = 0
        for text in xml:gmatch('(Large rocks left: [^"<\n]*)') do
            found = found + 1
            lu.assertStrContains(string.format(text, 0.25, 0, 0.25, 0, 0, 0, 0), 'left: 0.2 m2')
        end
        for text in xml:gmatch('([Rr]ocks left: %%[^"<\n]*not pickable[^"<\n]*)') do
            found = found + 1
            lu.assertStrContains(string.format(text, 0.25, 0, 0.25, 0, 0, 0, 0), 'left: 0.2 m2')
        end
        lu.assertTrue(found >= 2, file)
    end
end

function TestRockPickerConfig:testJobParameterSetup()
    local xml = readFile('config/jobParameters/RockPickerJobParameterSetup.xml')
    lu.assertStrContains(xml, 'prefixText="CP_rockPickerJobParameters_"')
    lu.assertStrContains(xml, 'classType="CpAIParameterPositionAngle" name="startPosition" positionParameterType="DRIVE_TO"')
    lu.assertStrContains(xml, 'classType="CpAIParameterPosition" name="fieldPosition" positionParameterType="FIELD_OR_SILO"')
    lu.assertStrContains(readFile('scripts/ai/jobs/CpJobParameters.lua'),
            'CpRockPickerJobParameters, "RockPickerJobParameterSetup.xml"')
    -- the speeds (20 km/h is fast for picking up rocks), with their texts
    lu.assertStrContains(xml, 'name="pickingSpeed" min="2" max="25" default="8"')
    lu.assertStrContains(xml, 'name="fieldTransitSpeed" min="4" max="30" default="12"')
    local en = readFile('translations/translation_en.xml')
    local master = readFile('config/MasterTranslations.xml')
    -- rocks to pick (large rocks only or all rocks), values as RockPickerConstants
    lu.assertStrContains(xml, 'name="rockSize" default="1"')
    lu.assertStrContains(xml, '<Value name="ALL_ROCKS">1</Value>')
    lu.assertStrContains(xml, '<Value name="LARGE_ROCKS_ONLY">2</Value>')
    local constants = readFile('scripts/ai/rockPicker/RockPickerConstants.lua')
    lu.assertStrContains(constants, 'ROCK_SIZE_ALL = 1,')
    lu.assertStrContains(constants, 'ROCK_SIZE_LARGE = 2,')
    for _, key in ipairs({ 'subTitle_rockSize', 'rockSize_title', 'rockSize_tooltip', 'rockSize_all_rocks',
                           'rockSize_large_rocks_only' }) do
        lu.assertStrContains(en, 'name="CP_rockPickerJobParameters_' .. key .. '"')
        lu.assertStrContains(master, '<Translation name="CP_rockPickerJobParameters_' .. key .. '">')
    end
    for _, key in ipairs({ 'CP_rockPicker_largeRocksLeft', 'CP_rockPicker_finishReportLarge' }) do
        lu.assertStrContains(en, 'name="' .. key .. '"')
        lu.assertStrContains(master, '<Translation name="' .. key .. '">')
    end
    -- the HUD label goes to the clients: written and read in the same place of the status stream
    local status = readFile('scripts/gui/CpStatus.lua')
    lu.assertStrContains(status, 'streamWriteInt32(streamId, self.rockClearedPercent or -1)\n        streamWriteBool(streamId, self.rockLargeOnly == true)')
    lu.assertStrContains(status, 'self.rockClearedPercent = cleared >= 0 and cleared or nil\n        self.rockLargeOnly = streamReadBool(streamId)')
    for _, key in ipairs({ 'subTitle_speed', 'pickingSpeed_title', 'pickingSpeed_tooltip', 'fieldTransitSpeed_title',
                           'fieldTransitSpeed_tooltip' }) do
        lu.assertStrContains(en, 'name="CP_rockPickerJobParameters_' .. key .. '"')
        lu.assertStrContains(master, '<Translation name="CP_rockPickerJobParameters_' .. key .. '">')
    end
end

--- Rules that must hold in the shipped code.
function TestRockPickerConfig:testForbiddenPatterns()
    local files = { 'scripts/specializations/CpAIRockPicker.lua' }
    for _, f in ipairs(newFiles) do
        table.insert(files, f)
    end
    for _, f in ipairs(files) do
        local s = readFile(f):gsub('%-%-[^\n]*', '')
        lu.assertNil(s:find('ignoreFruitHeaps%('), f .. ' sets ignoreFruitHeaps')
        lu.assertNil(s:find('toolOffsetX'), f .. ' touches the tool offset')
        lu.assertNil(s:find('AIMessageErrorIsFull'), f .. ' uses the AutoDrive full message')
        lu.assertNil(s:find('StonePickerController'), f .. ' uses the StonePickerController')
        lu.assertNil(s:find('getLocalPlayer'), f .. ' uses the local player in server code')
        lu.assertNil(s:find('getEnvironment') or s:find('dayTime'), f .. ' uses game time')
    end
end

------------------------------------------------------------------------------------------------------------------------
--- Shared pathfinder code the rock picker relies on (fixes from the first in-game run)
------------------------------------------------------------------------------------------------------------------------
TestRockPickerPathfinder = {}

--- Runs fn with the given globals set, then puts the old values back.
local function withGlobals(globals, fn)
    local saved = {}
    for k, v in pairs(globals) do
        saved[k] = { v = _G[k] }
        _G[k] = v
    end
    local ok, err = pcall(fn)
    for k, s in pairs(saved) do
        _G[k] = s.v
    end
    if not ok then
        error(err, 0)
    end
end

local function quietLogger()
    local L = CpObject()
    L.level = { error = 1, info = 3, debug = 4, trace = 5 }
    function L:init() end
    function L:debug() end
    function L:info() end
    return L
end

--- PathfinderUtil.VehicleData for a towed implement whose hitch is 2.58 m to the left of its root (the Degelman
--- with the drawbar swung, in-game Rig: line).
local function towedImplementBox(shift)
    local implement = {
        rootNode = 'pickerRoot',
        getActiveInputAttacherJoint = function() return { node = 'hitch' } end,
        getName = function() return 'picker' end,
    }
    local vehicle = { rootNode = 'tractorRoot', getRootVehicle = function(self) return self end,
                      getName = function() return 'tractor' end }
    local Scanner = CpObject()
    function Scanner:init() end
    -- a 3.3 m wide, 5.45 m long implement around its root
    function Scanner:scan() return 2.7, -2.75, 1.65, -1.65 end
    function Scanner:getLength() return 5.45 end
    local towed, tractor, hitchOffset
    withGlobals({
        Logger = quietLogger(), CpDebug = { DBG_PATHFINDER = 1 },
        DubinsSolver = CpObject(), ReedsSheppSolver = CpObject(),
        VehicleSizeScanner = Scanner,
        AIUtil = {
            getFirstReversingImplementWithWheels = function() return implement end,
            getDirectionNode = function() return 'direction' end,
            getWidth = function() return 2.5 end,
        },
        ImplementUtil = { getDistanceToImplementNode = function() return 0 end },
        WorkWidthUtil = { getAIMarkers = function() return nil end },
        localToLocal = function(node, ref)
            if node == 'hitch' and ref == 'direction' then
                return 0, 0, -1.5
            elseif node == 'hitch' and ref == 'pickerRoot' then
                return 2.58, 0, 3.4
            end
            return 0, 0, 0
        end,
    }, function()
        vehicle.size = { length = 4.9, lengthOffset = 0, width = 2.5 }
        dofile('../pathfinder/PathfinderUtil.lua')
        local data = PathfinderUtil.VehicleData(vehicle, false, 0, shift)
        towed, tractor, hitchOffset = data:getTowedImplementOverlapBoxParams(), data:getVehicleOverlapBoxParams(),
                data:getHitchOffset()
    end)
    return towed, tractor, hitchOffset
end

--- VehicleData of one geometry from the given PathfinderUtil.lua file: every field the pathfinder reads.
local function vehicleDataFields(file, geometry, shift)
    local g = geometry
    local implement = g.towed and {
        rootNode = 'pickerRoot',
        getActiveInputAttacherJoint = function() return { node = 'hitch' } end,
        getName = function() return 'picker' end,
    } or nil
    local vehicle = { rootNode = 'tractorRoot', getRootVehicle = function(self) return self end,
                      getName = function() return 'tractor' end }
    local Scanner = CpObject()
    function Scanner:init() end
    function Scanner:scan() return g.front, g.rear, g.left, g.right end
    function Scanner:getLength() return g.front - g.rear end
    local result
    withGlobals({
        Logger = quietLogger(), CpDebug = { DBG_PATHFINDER = 1 },
        DubinsSolver = CpObject(), ReedsSheppSolver = CpObject(),
        VehicleSizeScanner = Scanner,
        AIUtil = {
            getFirstReversingImplementWithWheels = function() return implement end,
            getDirectionNode = function() return 'direction' end,
            getWidth = function() return g.width end,
        },
        ImplementUtil = { getDistanceToImplementNode = function() return 0 end },
        WorkWidthUtil = { getAIMarkers = function() return nil end },
        localToLocal = function(node, ref)
            if node == 'hitch' and ref == 'direction' then
                return 0, 0, g.hitchZ
            elseif node == 'hitch' and ref == 'pickerRoot' then
                return g.side, 0, 3.4
            end
            return 0, 0, 0
        end,
    }, function()
        vehicle.size = { length = g.length, lengthOffset = g.lengthOffset, width = g.width }
        dofile(file)
        local data = PathfinderUtil.VehicleData(vehicle, false, g.buffer, shift)
        result = { towed = data:getTowedImplementOverlapBoxParams(), tractor = data:getVehicleOverlapBoxParams(),
                   hitch = data:getHitchOffset(), dFront = data.dFront, dRear = data.dRear, dLeft = data.dLeft,
                   dRight = data.dRight }
    end)
    return result
end

local function vehicleDataGeometries()
    local list = {}
    for _, towed in ipairs({ false, true }) do
        for _, side in ipairs({ -2.58, -1, 0, 0.4, 2.58 }) do
            for _, buffer in ipairs({ 0, 0.25 }) do
                table.insert(list, { towed = towed, side = side, buffer = buffer, front = 2.7, rear = -2.75, left = 1.65,
                                     right = -1.65, width = 2.5, length = 4.9, lengthOffset = 0.3, hitchZ = -1.5 })
            end
        end
    end
    return list
end

--- Every job but the rock picker: VehicleData without the flag (nil, as PathfinderConstraints passes it when the
--- context does not set it, or false) is the same, value for value, for towed and not towed rigs, any side offset.
--- With UPSTREAM_PATHFINDER_UTIL set to a copy of upstream's PathfinderUtil.lua (git show
--- origin/beta-testing:scripts/pathfinder/PathfinderUtil.lua) it is also compared with upstream's file, bit for bit.
function TestRockPickerPathfinder:testVehicleDataWithoutTheFlagIsUpstreams()
    local upstream = os.getenv('UPSTREAM_PATHFINDER_UTIL')
    local n = 0
    for _, g in ipairs(vehicleDataGeometries()) do
        local a = vehicleDataFields('../pathfinder/PathfinderUtil.lua', g, nil)
        local b = vehicleDataFields('../pathfinder/PathfinderUtil.lua', g, false)
        lu.assertEquals(b, a)
        if upstream then
            lu.assertEquals(vehicleDataFields(upstream, g, nil), a)
            n = n + 1
        end
    end
    if upstream then
        print(string.format('VehicleData: %d geometries equal to %s', n, upstream))
    end
end

--- Without the rock picker's flag the box is upstream's (bf1b610a, "Might fix #1179", the bale wrapper case):
--- dLeft - offset, dRight + offset, half width (|dRight| + |dLeft|) / 2. The branch had changed that for every job.
function TestRockPickerPathfinder:testTowedImplementBoxIsUpstreamsWithoutTheFlag()
    local p, t = towedImplementBox(nil)
    -- dLeft = 1.65 - 2.58 = -0.93, dRight = -1.65 + 2.58 = 0.93
    lu.assertAlmostEquals(p.width, 0.93, 1e-9)
    lu.assertAlmostEquals(p.xOffset, -1.86, 1e-9)
    lu.assertAlmostEquals(t.width, 1.25, 1e-9)
    lu.assertAlmostEquals(t.xOffset, 0, 1e-9)
end

--- With the flag (only the rock picker sets it) the box moves 2.58 m to the right of the hitch line, as wide as the
--- implement: narrowed, it covered -2.79..-0.93 m of the real -4.23..-0.93 m and the pathfinder drove the picker side
--- over heaps (seen in a test run).
function TestRockPickerPathfinder:testTowedImplementSideOffsetMovesTheBoxWithTheFlag()
    local p, t, hitchOffset = towedImplementBox(true)
    lu.assertAlmostEquals(p.width, 1.65, 1e-9)
    lu.assertAlmostEquals(p.xOffset, -2.58, 1e-9)
    lu.assertAlmostEquals(hitchOffset, -1.5, 1e-9)
    lu.assertAlmostEquals(t.width, 1.25, 1e-9)
    lu.assertAlmostEquals(t.xOffset, 0, 1e-9)
end

--- PathfinderConstraints:isValidNode asks the context's node validator (the rock picker keeps its rig in the
--- field and off its heaps with it), after the collision check, with the ignoreTrailer flag. Without a
--- validator nothing changes.
function TestRockPickerPathfinder:testConstraintsAskTheNodeValidator()
    local calls = {}
    local vehicleData = {
        getVehicle = function() return 'tractor' end,
        getVehicleOverlapBoxParams = function() return {} end,
        getTowedImplement = function() return nil end,
    }
    local Detector = CpObject()
    function Detector:init() end
    function Detector:findCollidingShapes() return calls.collide and 1 or 0 end
    withGlobals({
        Logger = quietLogger(), CpDebug = { DBG_PATHFINDER = 1 },
        PathfinderConstraintInterface = CpObject(),
        AIUtil = { getTurningRadius = function() return 8 end, getTowBarLength = function() return 3.9 end },
        PathfinderUtil = { VehicleData = function(_, _, _, shift)
            calls.shift = shift
            return vehicleData
        end,
                           setWorldPositionAndRotationOnTerrain = function() end },
        PathfinderCollisionDetector = Detector,
        PathfinderContext = { preferredPathAffinity = 10 },
        CpUtil = { createNode = function() return 'helper' end },
        CpMathUtil = { angleToGame = function(t) return t end },
        CpFieldUtil = { isOnField = function() return true end },
    }, function()
        dofile('../pathfinder/PathfinderConstraints.lua')
        local function context(validator)
            return { _vehicle = { getCpSettings = function() return { penaltyFactor = { getValue = function() return 1 end } } end },
                     _nodeValidator = validator, _maxFruitPercent = 50, _offFieldPenalty = 7.5, _useFieldNum = 0 }
        end
        local node = { x = 1, y = 2, t = 0, d = 5 }
        -- no validator: valid
        lu.assertTrue(PathfinderConstraints(context(nil)):isValidNode(node))
        -- the box flag reaches VehicleData only when the context sets it (the rock picker)
        lu.assertNil(calls.shift)
        local flagged = context(nil)
        flagged._shiftTowedImplementBox = true
        PathfinderConstraints(flagged)
        lu.assertTrue(calls.shift)
        local constraints = PathfinderConstraints(context(function(n, ignoreTrailer)
            table.insert(calls, { n = n, ignoreTrailer = ignoreTrailer })
            return n.x < 10
        end))
        lu.assertTrue(constraints:isValidNode(node, true))
        lu.assertEquals(calls[1].n, node)
        lu.assertTrue(calls[1].ignoreTrailer)
        lu.assertFalse(constraints:isValidNode({ x = 20, y = 2, t = 0, d = 5 }), 'the validator rejects it')
        lu.assertEquals(constraints.nodeValidatorRejectCount, 1)
        -- the analytic solution nodes go through it too (isValidAnalyticSolutionNode -> isValidNode)
        PathfinderUtil.hasFruit = function() return false end
        lu.assertFalse(constraints:isValidAnalyticSolutionNode({ x = 20, y = 2, t = 0, d = 0 }))
        -- a colliding node is invalid without asking
        calls.collide = true
        local n = #calls
        lu.assertFalse(constraints:isValidNode({ x = 1, y = 2, t = 0, d = 5 }))
        lu.assertEquals(#calls, n)
    end)
end

--- A context built the normal way (every job but the rock picker) has no node validator and the box flag false,
--- so the constraints pass false to VehicleData: upstream's box (testVehicleDataWithoutTheFlagIsUpstreams).
function TestRockPickerPathfinder:testContextDefaultsLeaveOtherJobsAsBefore()
    local context
    withGlobals({
        HybridAStar = { defaultMaxIterations = 40000 },
        CpUtil = { getDefaultCollisionFlags = function() return 1 end },
        CollisionFlag = { TERRAIN_DELTA = 2 },
    }, function()
        dofile('../pathfinder/PathfinderContext.lua')
        context = PathfinderContext({ name = 'any vehicle' })
    end)
    lu.assertIsFalse(context._shiftTowedImplementBox)
    lu.assertNil(context._nodeValidator)
    -- the rock picker sets both
    local validator = function() return true end
    context:shiftTowedImplementBox(true):nodeValidator(validator)
    lu.assertTrue(context._shiftTowedImplementBox)
    lu.assertEquals(context._nodeValidator, validator)
end

--- An overlap callback that returns a false value stops the overlap test: the engine's collecting callbacks return
--- true (TensionBelts:objectOverlapCallback, TensionBelts.lua:959), the stopping ones false
--- (AIFieldCourseTurnCollisionCheck.lua:74). PathfinderCollisionDetector:_overlapBoxCallback returns nothing for the
--- terrain (no fill type), the own rig and ignored nodes, so a box that touches the terrain first never sees the object
--- next to it. In a test run the rig drove 1.8 m outside the field over a creek's collision (group 255) that
--- the test's probe, which returns true for the terrain, found. The rock picker's detector sees every overlap.
local function creekBoxHits(makeDetector)
    local hits
    withGlobals({
        Logger = quietLogger(), CpDebug = { DBG_PATHFINDER = 1 },
        g_currentMission = { nodeToObject = {} },
        ClassIds = { TERRAIN_TRANSFORM_GROUP = 'terrain', SHAPE = 'shape' },
        getHasClassId = function(id, class) return id == 'terrain' and class == 'terrain' or class == 'shape' end,
        DensityMapHeightUtil = { getFillTypeAtLine = function() return nil end },
        FillType = { UNKNOWN = 0 },
        -- the game's Lua has unpack; Lua 5.2+ only table.unpack
        unpack = unpack or table.unpack,
        getWorldRotation = function() return 0, 0, 0 end,
        localToWorld = function() return 10, 1, 20 end,
        MathUtil = { getDirectionFromYRotation = function() return 0, 1 end },
        CpUtil = { getDefaultCollisionFlags = function() return 1 end, getName = function() return 'x' end },
        PathfinderUtil = { addOverlapBox = function() end, elementOf = function() return false end },
        -- the terrain first, then the creek's collision; a false value from the callback ends the test
        overlapBox = function(_, _, _, _, _, _, _, _, _, callback, target)
            for _, id in ipairs({ 'terrain', 'creek' }) do
                if not target[callback](target, id) then
                    return
                end
            end
        end,
    }, function()
        dofile('../pathfinder/PathfinderCollisionDetector.lua')
        dofile('../ai/rockPicker/RockPickerCollision.lua')
        local vehicle = { getRootVehicle = function(v) return v end }
        hits = makeDetector(vehicle):findCollidingShapes('node', vehicle, { width = 1.5, length = 1.5, xOffset = 0, zOffset = 0 })
    end)
    return hits
end

function TestRockPickerPathfinder:testTheJobsDetectorSeesAnObjectBehindTheTerrain()
    -- upstream's detector stops at the terrain (kept as it is, it is shared code)
    lu.assertEquals(creekBoxHits(function(v) return PathfinderCollisionDetector(v, nil, nil, false, 1) end), 0)
    lu.assertEquals(creekBoxHits(function(v) return RockPickerCollision.createDetector(v) end), 1)
end

TestRockPickerRigMeasure = {}

--- The tractor box takes everything attached but the picker, also a loader's tool.
function TestRockPickerRigMeasure:testTheTractorBoxTakesEverythingAttachedButThePicker()
    local measured = {}
    local saved = { PathfinderUtil = PathfinderUtil, ImplementController = ImplementController,
                    RockPickerController = RockPickerController, localToLocal = localToLocal }
    ImplementController = CpObject()
    PathfinderUtil = { VehicleData = function()
        return { calculateSizeOfObjectList = function(_, _, parts)
            for _, part in ipairs(parts) do
                table.insert(measured, part.object.name)
            end
            error('measured')
        end }
    end }
    localToLocal = function() return 0, 0, 0 end
    dofile('../ai/rockPicker/RockPickerController.lua')
    local area = { start = {}, width = {}, height = {} }
    local function object(name, ...)
        local attached = {}
        for _, o in ipairs({ ... }) do
            table.insert(attached, { object = o })
        end
        return { name = name, rootNode = {}, getAttachedImplements = function() return attached end }
    end
    local picker = object('picker')
    local tractor = object('tractor', object('loader', object('fork')), picker)
    tractor.getAIDirectionNode = function() return {} end
    local ok = pcall(RockPickerController.measureRig, {
        vehicle = tractor, implement = picker,
        createPickerToTractorTransform = function() return function(x, z) return x, z end end,
        getWorkAreas = function() return { area } end,
    })
    PathfinderUtil, ImplementController = saved.PathfinderUtil, saved.ImplementController
    RockPickerController, localToLocal = saved.RockPickerController, saved.localToLocal
    lu.assertFalse(ok)
    table.sort(measured)
    lu.assertEquals(measured, { 'fork', 'loader', 'tractor' })
end

os.exit(lu.LuaUnit.run())
