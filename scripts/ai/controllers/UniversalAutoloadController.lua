--[[
This file is part of Courseplay (https://github.com/Courseplay/courseplay)
Copyright (C) 2019-2022 Peter Vaiko

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
]]

--- Controller for the auto loader script: https://github.com/loki79uk/FS25_UniversalAutoload

---@class UniversalAutoloadController : BaleLoaderController
UniversalAutoloadController = CpObject(BaleLoaderController)
-- Per-loader and server-owned: other UAL vehicles/manual loading are unchanged.
UniversalAutoloadController.fieldUnloadBalesByLoader=setmetatable({}, {__mode='k'})
UniversalAutoloadController.filteredAPIs=setmetatable({}, {__mode='k'})

function UniversalAutoloadController:init(vehicle, implement)
    ImplementController.init(self, vehicle, implement)
    
    self.autoLoader = implement
    self.autoLoaderSpec = implement.spec_universalAutoload

    self.balesToIgnoreOnStart = {}
end

--- Is at least one bale loaded?
function UniversalAutoloadController:hasBales()
    return self.autoLoader.ualHasLoadedBales and self.autoLoader:ualHasLoadedBales()
end

function UniversalAutoloadController:isFull()
    -- UAL learns capacity by trying to place the next object. Do not invent a
    -- percentage/count fallback: different bale sizes have different capacities.
    return self.autoLoader.ualIsFull ~= nil and self.autoLoader:ualIsFull() == true
end

function UniversalAutoloadController:canBeFolded()
    return true
end

function UniversalAutoloadController:isFuelSaveAllowed()
    return true
end

function UniversalAutoloadController:onStart()
    -- turning the autoloader on when CP starts
    self.vehicle:raiseAIEvent("onAIFieldWorkerStart", "onAIImplementStart")
end

function UniversalAutoloadController:onFinished()
    self:restoreFieldUnloadSide()
    -- turning the autoloader on when CP starts
    self.vehicle:raiseAIEvent("onAIFieldWorkerEnd", "onAIImplementEnd")
    self:clearFieldUnloadBales()
end

--- Ignore all already loaded bales when pathfinding
function UniversalAutoloadController:getBalesToIgnore()    
    local bales = self.autoLoader.ualGetLoadedBales and self.autoLoader:ualGetLoadedBales()
    local result={}
    -- UAL 1.1.1.0 returns object -> load-area index, not an array of bales.
    for object in pairs(bales or {}) do
        local node=type(object)=='table' and (object.nodeId or object.rootNode)
        if node and node~=0 and entityExists(node) then
            result[#result+1]=object
        end
    end
    return result
end

function UniversalAutoloadController:getDriveData()
    local maxSpeed 
    return nil, nil, nil, maxSpeed
end

function UniversalAutoloadController:update()
    local full=self:isFull()
    if full~=self.lastFullState then
        self:debug('UAL capacity state: full=%s, loaded objects=%d',tostring(full),#self:getBalesToIgnore())
        self.lastFullState=full
    end
    if full then 
        if not self:isBaleFinderMode() then 
            --- In the fieldwork mode the driver has to stop once full
            --- The bale finder mode controls this in the strategy.
            --- TODO: Breaks multiple trailers in fieldwork (on one tractor)!
            self.vehicle:stopCurrentAIJob(AIMessageErrorIsFull.new())
        end
    end
end

function UniversalAutoloadController:isChangingBaleSize()
    return false
end

function UniversalAutoloadController:onStartDrivingToBale()
    self.balesToIgnoreOnStart = self:getBalesToIgnore()
end

function UniversalAutoloadController:isReadyToLoadNextBale()
    return #self:getBalesToIgnore() > #self.balesToIgnoreOnStart
end
--- Access the installed specialization, not a hard-coded mod environment.
--- Only the documented UAL object queries are vehicle methods; its normal,
--- non-forced unload command lives on the specialization itself.
function UniversalAutoloadController.getAPI()
    -- Mod specializations are registered with their mod-qualified name.
    -- spec_universalAutoload is only UAL's vehicle alias, not its registry key.
    -- getSpecializationByName returns metadata; only ObjectByName resolves the class.
    local api=g_specializationManager and
        g_specializationManager:getSpecializationObjectByName('FS25_UniversalAutoload.universalAutoload')
    if api and api.setAutoCollectionMode and api.stopLoading and api.setCurrentTipside and
            api.buildObjectsToUnloadTable and api.startUnloading and api.getIsUnloadingKeyAllowed and
            api.isValidForLoading and api.onAIImplementStart and api.onAIImplementEnd then
        return api
    end
end

function UniversalAutoloadController.supportsFieldUnload(loader)
    local spec=loader and loader.spec_universalAutoload
    local volume=spec and spec.loadVolume
    local joint=loader and loader.getActiveInputAttacherJoint and loader:getActiveInputAttacherJoint()
    -- This flow places a row at the side. Rear/front-only trailers cannot use
    -- that receiving geometry; do not silently unload them in another direction.
    return spec ~= nil and spec.isAutoloadAvailable == true and not spec.autoloadDisabled and
        not spec.rearUnloadingOnly and not spec.frontUnloadingOnly and
        volume ~= nil and volume.rootNode ~= nil and entityExists(volume.rootNode) and
        (volume.width or 0)>0 and (volume.length or 0)>0 and
        joint ~= nil and joint.node ~= nil and entityExists(joint.node) and
        loader.ualGetLoadedBales ~= nil and loader.ualHasLoadedBales ~= nil and
        loader.ualIsFull ~= nil and loader.ualIsObjectLoadable ~= nil and
        UniversalAutoloadController.getAPI() ~= nil
end

function UniversalAutoloadController:getStraightLoadVolumePosition()
    local root=self.autoLoader.rootNode
    local joint=self.autoLoader:getActiveInputAttacherJoint()
    local x,_,z=localToLocal(self.autoLoaderSpec.loadVolume.rootNode,root,0,0,0)
    local jx,_,jz=localToLocal(joint.node,root,0,0,0)
    local hx,_,hz=localToLocal(joint.node,self.vehicle:getAIDirectionNode(),0,0,0)
    return hx+x-jx,hz+z-jz
end

function UniversalAutoloadController:isReadyForFieldUnloadTravel()
    local spec=self.autoLoaderSpec
    -- Let UAL return the load to physics and secure it while stationary before
    -- driving off. Its collection-deactivation event may take another update.
    return not spec.isLoading and not spec.isUnloading and not spec.doPostLoadDelay and
        not spec.baleCollectionModeDeactivated and not spec.baleCollectionActive
end

function UniversalAutoloadController:isBaleLoadable(bale)
    return self.autoLoader.ualIsObjectLoadable ~= nil and self.autoLoader:ualIsObjectLoadable(bale) == true
end

function UniversalAutoloadController:hasOnlyBalesLoaded()
    for _,object in ipairs(self:getBalesToIgnore()) do
        if not (object.isa and object:isa(Bale)) then return false end
    end
    return true
end

function UniversalAutoloadController:pauseForFieldUnload()
    local api=UniversalAutoloadController.getAPI()
    if not api then return false end
    if self.fieldUnloadOldSide==nil then self.fieldUnloadOldSide=self.autoLoaderSpec.currentTipside end
    -- UAL's update also starts loading when aiLoadingActive is true, even if
    -- autoCollectionMode is false. Use its own AI end handler to suspend BOTH.
    api.onAIImplementEnd(self.autoLoader)
    if self.autoLoaderSpec.autoCollectionMode then api.setAutoCollectionMode(self.autoLoader,false) end
    -- Force here only stops active loading; it does NOT force an unload.
    api.stopLoading(self.autoLoader,true)
    return true
end

function UniversalAutoloadController:restoreFieldUnloadSide()
    if self.fieldUnloadOldSide~=nil then
        local api=UniversalAutoloadController.getAPI()
        if api then api.setCurrentTipside(self.autoLoader,self.fieldUnloadOldSide) end
        self.fieldUnloadOldSide=nil
    end
end

function UniversalAutoloadController:resumeAfterFieldUnload()
    self:restoreFieldUnloadSide()
    local api=UniversalAutoloadController.getAPI()
    if api then api.onAIImplementStart(self.autoLoader) end
end

--- Native space/cover/filter checks remain authoritative. Never use ualUnload:
--- in UAL 1.1.1.0 that wrapper calls startUnloading(force=true).
function UniversalAutoloadController:tryFieldUnloading(side)
    local api=UniversalAutoloadController.getAPI()
    local spec=self.autoLoaderSpec
    if not api or not UniversalAutoloadController.supportsFieldUnload(self.autoLoader) then
        return false,'unsupported UAL unloading configuration'
    end
    if side~='left' and side~='right' then return false,'invalid UAL unloading side' end
    -- On curtain trailers UAL selects the accessible side from the curtain
    -- state. Do not override that safety choice and unload through a closed side.
    if spec.isCurtainTrailer and spec.currentTipside~=side then
        return false,'open the curtain on the requested UAL unloading side'
    end
    if spec.currentTipside~=side then api.setCurrentTipside(self.autoLoader,side) end
    if not api.getIsUnloadingKeyAllowed(self.autoLoader) then
        return false,'UAL is not ready to unload (loading, cover, filter or post-load delay)'
    end
    local loaded=self:getBalesToIgnore()
    if #loaded==0 then return false,'no loaded objects' end
    if not self:hasOnlyBalesLoaded() then return false,'load contains objects other than bales' end
    api.buildObjectsToUnloadTable(self.autoLoader)
    if spec.unloadingAreaClear~=true then return false,'UAL unloading area blocked' end
    for _,object in ipairs(loaded) do
        if not spec.objectsToUnload or not spec.objectsToUnload[object] then
            return false,'UAL unloading filter excludes part of the load'
        end
    end
    -- UAL rechecks the area and broadcasts its own unload/move events.
    api.startUnloading(self.autoLoader,false)
    return true,nil,loaded
end

--- CP target filtering alone cannot stop UAL from picking up any nearby bale.
--- UAL 1.1.1.0 uses this same predicate for its queue AND its final loadObject
--- check, so a bale already queued before unloading is rejected as well.
function UniversalAutoloadController:setFieldUnloadBales(bales)
    local api=UniversalAutoloadController.getAPI()
    if not api then return false end
    if not UniversalAutoloadController.filteredAPIs[api] then
        local original=api.isValidForLoading
        api.isValidForLoading=function(loader,object)
            local excluded=UniversalAutoloadController.fieldUnloadBalesByLoader[loader]
            if excluded and excluded[object] then return false end
            return original(loader,object)
        end
        UniversalAutoloadController.filteredAPIs[api]=true
    end
    self.fieldUnloadBales=bales
    UniversalAutoloadController.fieldUnloadBalesByLoader[self.autoLoader]=bales
    return true
end

function UniversalAutoloadController:clearFieldUnloadBales()
    UniversalAutoloadController.fieldUnloadBalesByLoader[self.autoLoader]=nil
    self.fieldUnloadBales=nil
end

function UniversalAutoloadController:delete()
    -- Also clean up when a strategy is deleted without its normal finish hook.
    if self.fieldUnloadBales then
        local api=UniversalAutoloadController.getAPI()
        if api then
            api.onAIImplementEnd(self.autoLoader)
            api.stopLoading(self.autoLoader,true)
        end
        self:restoreFieldUnloadSide()
        self:clearFieldUnloadBales()
    end
    ImplementController.delete(self)
end
