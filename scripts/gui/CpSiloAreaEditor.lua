--- First-stage local 3D editor. Drafts belong to the silo wrapper, never a vehicle.
CpSiloAreaEditor = {CONTEXT='CP_SILO_AREA_EDITOR', CONTROLS={STATUS='statusText', STATE='areaStateText', TOGGLE='toggleAreaButton', RESET='resetAreaButton'}}
local CpSiloAreaEditor_mt=Class(CpSiloAreaEditor,ScreenElement)

function CpSiloAreaEditor.new()
    local self=ScreenElement.new(nil,CpSiloAreaEditor_mt)
    self:exposeControlsAsFields(CpSiloAreaEditor.CONTROLS)
    self.noBackgroundNeeded=true
    self.camera=GuiTopDownCamera.new()
    self.cursor=GuiTopDownCursor.new()
    self.actions={}
    return self
end

function CpSiloAreaEditor.getSilo(vehicle)
    if not vehicle or vehicle.isDeleted or vehicle:getIsCpActive() then return nil end
    local parameters=vehicle:getCpBunkerSiloWorkerJobParameters()
    local x,z=parameters.siloPosition:getPosition()
    local _,silo=g_bunkerSiloManager:getBunkerSiloAtPosition(x,z)
    if not silo then
        x,_,z=getWorldTranslation(vehicle.rootNode)
        _,silo=g_bunkerSiloManager:getBunkerSiloAtPosition(x,z)
    end
    return silo
end

function CpSiloAreaEditor.openForVehicle(vehicle)
    if not vehicle or vehicle.isDeleted or vehicle:getIsCpActive() or g_gui:getIsGuiVisible() then return end
    local silo=CpSiloAreaEditor.getSilo(vehicle)
    if not CpSiloAreaEditor.screen then
        CpSiloAreaEditor.screen=CpSiloAreaEditor.new()
        g_gui:loadGui(Courseplay.BASE_DIRECTORY..'config/gui/SiloAreaEditor.xml','CpSiloAreaEditor',CpSiloAreaEditor.screen)
    end
    CpSiloAreaEditor.screen.model=silo and SiloAreaEditorModel(silo) or nil
    local x,_,z=getWorldTranslation(vehicle.rootNode)
    CpSiloAreaEditor.screen.startPosition={x=x,z=z}
    g_gui:showGui('CpSiloAreaEditor')
end

function CpSiloAreaEditor:onOpen()
    CpSiloAreaEditor:superClass().onOpen(self)
    self:toggleCustomInputContext(true,self.CONTEXT)
    -- MENU_EXTRA_2 shares C with the native construction camera. Override the
    -- profile after loading so both the shortcut and its glyph use menu Q.
    self.resetAreaButton:setInputAction('MENU_PAGE_PREV')
    -- X (MENU_EXTRA_1) is also construction-camera zoom out. E is free
    -- in the native camera controls; keep its glyph and action consistent.
    self.toggleAreaButton:setInputAction('MENU_PAGE_NEXT')
    self.camera:setTerrainRootNode(g_currentMission.terrainRootNode)
    self.camera:setEdgeScrollingOffset(0,0.12,1,0.9)
    self.camera:activate()
    local x,z
    if self.model then x,z=self.model.silo:getCenter()
    else x,z=self.startPosition.x,self.startPosition.z end
    self.camera:setCameraPosition(x,z)
    self.cursor:activate()
    self.cursor:setShape(GuiTopDownCursor.SHAPES.CIRCLE)
    self.cursor:setShapeSize(1)
    self.dragIndex=nil;self.primaryValue=0
    local _,id=g_inputBinding:registerActionEvent(InputAction.CONSTRUCTION_ACTION_PRIMARY,self,self.onPrimary,true,true,true,true)
    self.actions[#self.actions+1]=id
    g_inputBinding:setActionEventText(id,g_i18n:getText('CP_siloAreaEditor_primary'))
    _,id=g_inputBinding:registerActionEvent(InputAction.CONSTRUCTION_ACTION_SECONDARY,self,self.onRemove,false,true,false,true)
    self.actions[#self.actions+1]=id
    g_inputBinding:setActionEventText(id,g_i18n:getText('CP_siloAreaEditor_remove'))
    -- The camera editor has its own input context. A button's inputAction
    -- glyph alone does not register its shortcut in that context.
    _,id=g_inputBinding:registerActionEvent(InputAction.MENU_PAGE_NEXT,self,self.onToggleArea,false,true,false,true)
    self.actions[#self.actions+1]=id
    g_inputBinding:setActionEventTextVisibility(id,false)
    self.helpWasVisible=g_currentMission.hud.inputHelp:getVisible()
    g_currentMission.hud:setInputHelpVisible(true,true)
    self:updateStatus()
end

function CpSiloAreaEditor:inputEvent(action,value,eventUsed)
    -- Handled by the explicit context action above. Do not dispatch it to the
    -- GUI button as well, which would toggle twice and appear to do nothing.
    if action==InputAction.MENU_PAGE_NEXT then return true end
    return CpSiloAreaEditor:superClass().inputEvent(self,action,value,eventUsed)
end

function CpSiloAreaEditor:onClose()
    for _,id in ipairs(self.actions) do g_inputBinding:removeActionEvent(id) end
    self.actions={}
    self.cursor:deactivate()
    self.camera:deactivate()
    self:toggleCustomInputContext(false,self.CONTEXT)
    g_currentMission.hud:setInputHelpVisible(self.helpWasVisible)
    self.model=nil;self.dragIndex=nil;self.primaryValue=0
    CpSiloAreaEditor:superClass().onClose(self)
end

function CpSiloAreaEditor:delete()
    if self.isOpen then self:onClose() end
    self.cursor:delete();self.camera:delete()
    if CpSiloAreaEditor.screen==self then CpSiloAreaEditor.screen=nil end
    CpSiloAreaEditor:superClass().delete(self)
end

function CpSiloAreaEditor:updateStatus()
    local enabled=self.model and self.model.enabled[self.model.side]
    self.toggleAreaButton:setText(g_i18n:getText(enabled and 'CP_siloAreaEditor_disable' or 'CP_siloAreaEditor_enable'))
    self.toggleAreaButton:setDisabled(self.model==nil)
    self.areaStateText:setText('')
    if self.model then
        local states={}
        for _,side in ipairs({'front','back'}) do
            local label=g_i18n:getText('CP_siloAreaEditor_'..side)
            local state=g_i18n:getText(self.model.enabled[side] and 'CP_siloAreaEditor_active' or 'CP_siloAreaEditor_inactive')
            states[#states+1]=string.format('%s: %s',label,state)
        end
        self.areaStateText:setText(table.concat(states,'   |   '))
    end
    if not self.model then
        self.statusText:setText(g_i18n:getText('CP_siloAreaEditor_pickSilo'))
        return
    end
    local side=g_i18n:getText(self.model.side=='front' and 'CP_siloAreaEditor_front' or 'CP_siloAreaEditor_back')
    local status=g_i18n:getText(self.model:isValid() and 'CP_siloAreaEditor_draft' or 'CP_siloAreaEditor_invalid')
    if not enabled then status=g_i18n:getText('CP_siloAreaEditor_disabled') end
    self.statusText:setText(string.format('%s (%d/32) — %s',side,#self.model:getPoints(),status))
end

function CpSiloAreaEditor:onPrimary(_,value)
    if value==0 then self.dragIndex=nil;self.primaryValue=0;return end
    if self.inMenu then self.primaryValue=value;return end
    local x,_,z=self.cursor:getPosition()
    if x==nil or z==nil then return end
    if not self.model then
        if self.primaryValue~=1 then
            local _,silo=g_bunkerSiloManager:getBunkerSiloAtPosition(x,z)
            if silo then self.model=SiloAreaEditorModel(silo);self:updateStatus() end
        end
        self.primaryValue=1
        return
    end
    if self.primaryValue~=1 then
        self.dragIndex=self.model:nearest(x,z)
        if not self.dragIndex then self.model:add(x,z) end
    end
    self.primaryValue=1
    self:updateStatus()
end

function CpSiloAreaEditor:onRemove()
    if self.inMenu or not self.model then return end
    local x,_,z=self.cursor:getPosition()
    if x==nil or z==nil then return end
    local index=self.model:nearest(x,z)
    if index then table.remove(self.model:getPoints(),index);self.dragIndex=nil;self:updateStatus() end
end

function CpSiloAreaEditor:onSide()
    if not self.model then return end
    self.model.side=self.model.side=='front' and 'back' or 'front'
    self.dragIndex=nil;self:updateStatus()
end
function CpSiloAreaEditor:onToggleArea()
    if not self.model then return end
    self.model.enabled[self.model.side]=not self.model.enabled[self.model.side]
    self.dragIndex=nil;self:updateStatus()
end
function CpSiloAreaEditor:onReset()
    if not self.model then return end
    self.model:reset();self.dragIndex=nil;self:updateStatus()
end
function CpSiloAreaEditor:onConfirm()
    if not self.model then return end
    if self.model:confirm() then g_gui:showGui('') else self:updateStatus() end
end
function CpSiloAreaEditor:onClickBack() g_gui:showGui('');return true end

function CpSiloAreaEditor:update(dt)
    CpSiloAreaEditor:superClass().update(self,dt)
    self.camera:setCursorLocked(self.cursor.isCatchingCursor)
    self.camera:update(dt)
    -- Preserve all six return values (origin and direction). A Lua and/or
    -- expression collapses getPickRay() to one value and breaks the raycast.
    if self.inMenu then
        self.cursor:setCameraRay(nil)
    else
        self.cursor:setCameraRay(self.camera:getPickRay())
    end
    self.cursor:update(dt)
    if self.dragIndex and not self.inMenu then
        local x,_,z=self.cursor:getPosition()
        if x and z then
            self.model:getPoints()[self.dragIndex]={x=x,z=z}
            self:updateStatus()
        end
    end
end

function CpSiloAreaEditor:mouseEvent(x,y,isDown,isUp,button,eventUsed)
    self.inMenu=y<0.12 or y>0.9
    self.camera.mouseDisabled=self.inMenu;self.cursor.mouseDisabled=self.inMenu
    self.camera:setMouseEdgeScrollingActive(not self.inMenu)
    self.camera:mouseEvent(x,y,isDown,isUp,button)
    self.cursor:mouseEvent(x,y,isDown,isUp,button)
    return CpSiloAreaEditor:superClass().mouseEvent(self,x,y,isDown,isUp,button,eventUsed)
end

function CpSiloAreaEditor:draw()
    CpSiloAreaEditor:superClass().draw(self)
    g_currentMission.hud:drawInputHelp(0.02,0.14)
    self.cursor:draw()
    if not self.model then return end
    local hover
    if not self.inMenu then
        local x,_,z=self.cursor:getPosition()
        if x and z then hover=self.model:nearest(x,z) end
    end
    for side,points in pairs(self.model.areas) do
        local selected=side==self.model.side
        local r,g,b=0.4,0.4,0.4
        local enabled=self.model.enabled[side]
        if selected and enabled then
            if SiloAreaEditorModel.valid(points) then r,g,b=1,0.8,0 else r,g,b=1,0.1,0.1 end
        end
        for i,p in ipairs(points) do
            local q=points[i%#points+1]
            local py=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,p.x,0,p.z)+0.15
            local qy=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,q.x,0,q.z)+0.15
            DebugUtil.drawDebugLine(p.x,py,p.z,q.x,qy,q.z,r,g,b)
            if selected and enabled then
                local highlighted=i==self.dragIndex or i==hover
                local hr,hg,hb=r,g,b
                local size=0.5
                if highlighted then hr,hg,hb=0,1,1;size=0.8 end
                -- Ground diamond plus a raised cross make each drag handle
                -- visible from above and from a low camera angle.
                DebugUtil.drawDebugLine(p.x-size,py,p.z,p.x,py,p.z+size,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x,py,p.z+size,p.x+size,py,p.z,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x+size,py,p.z,p.x,py,p.z-size,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x,py,p.z-size,p.x-size,py,p.z,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x,py,p.z,p.x,py+1.5,p.z,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x-size,py+1.5,p.z,p.x+size,py+1.5,p.z,hr,hg,hb)
                DebugUtil.drawDebugLine(p.x,py+1.5,p.z-size,p.x,py+1.5,p.z+size,hr,hg,hb)
            end
        end
    end
end
