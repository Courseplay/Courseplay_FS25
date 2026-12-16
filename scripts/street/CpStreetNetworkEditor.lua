--- Local edit session: the live graph changes only on Apply, while no street
--- driver is running. Camera/input lifecycle follows the silo area editor.
CpStreetNetworkEditor={CONTEXT='CP_STREET_NETWORK_EDITOR',CONTROLS={STATUS='statusText',MODE='modeButton',BREAK='breakButton'}}
local mt=Class(CpStreetNetworkEditor,ScreenElement)
function CpStreetNetworkEditor.new()
    local self=ScreenElement.new(nil,mt)
    self:exposeControlsAsFields(CpStreetNetworkEditor.CONTROLS)
    self.noBackgroundNeeded=true
    self.camera=GuiTopDownCamera.new();self.cursor=GuiTopDownCursor.new();self.actions={}
    return self
end
function CpStreetNetworkEditor.openForVehicle(vehicle)
    if not CpStreetNetwork.isAvailable() or not vehicle or vehicle.isDeleted or vehicle:getIsAIActive() or
        g_cpStreetNetwork:hasActiveDriver() or g_gui:getIsGuiVisible() then return end
    if not CpStreetNetworkEditor.screen then
        CpStreetNetworkEditor.screen=CpStreetNetworkEditor.new()
        g_gui:loadGui(Courseplay.BASE_DIRECTORY..'config/gui/StreetNetworkEditor.xml','CpStreetNetworkEditor',CpStreetNetworkEditor.screen)
    end
    local screen=CpStreetNetworkEditor.screen
    screen.vehicle=vehicle;screen.draft=g_cpStreetNetwork:copy();screen.baseRevision=g_cpStreetNetwork.revision
    g_gui:showGui('CpStreetNetworkEditor')
end
function CpStreetNetworkEditor:onOpen()
    CpStreetNetworkEditor:superClass().onOpen(self)
    self:toggleCustomInputContext(true,self.CONTEXT)
    self.modeButton:setInputAction('MENU_PAGE_NEXT');self.breakButton:setInputAction('MENU_PAGE_PREV')
    self.camera:setTerrainRootNode(g_currentMission.terrainRootNode)
    self.camera:setEdgeScrollingOffset(0,0.12,1,0.86);self.camera:activate()
    local x,_,z=getWorldTranslation(self.vehicle.rootNode);self.camera:setCameraPosition(x,z)
    self.cursor:activate();self.cursor:setShape(GuiTopDownCursor.SHAPES.CIRCLE);self.cursor:setShapeSize(1)
    self.mode=1;self.selected=nil;self.dragIndex=nil;self.primaryValue=0
    self.inMenu=false
    local _,id=g_inputBinding:registerActionEvent(InputAction.CONSTRUCTION_ACTION_PRIMARY,self,self.onPrimary,true,true,true,true)
    self.actions[#self.actions+1]=id;g_inputBinding:setActionEventText(id,g_i18n:getText('CP_street_click'))
    _,id=g_inputBinding:registerActionEvent(InputAction.CONSTRUCTION_ACTION_SECONDARY,self,self.onBreak,false,true,false,true)
    self.actions[#self.actions+1]=id;g_inputBinding:setActionEventText(id,g_i18n:getText('CP_street_break'))
    self.helpWasVisible=g_currentMission.hud.inputHelp:getVisible();g_currentMission.hud:setInputHelpVisible(true,true)
    self:updateStatus()
end
function CpStreetNetworkEditor:onClose()
    for _,id in ipairs(self.actions) do g_inputBinding:removeActionEvent(id) end;self.actions={}
    self.cursor:deactivate();self.camera:deactivate();self:toggleCustomInputContext(false,self.CONTEXT)
    g_currentMission.hud:setInputHelpVisible(self.helpWasVisible)
    self.draft=nil;self.vehicle=nil;self.dragIndex=nil
    CpStreetNetworkEditor:superClass().onClose(self)
end
function CpStreetNetworkEditor:delete()
    if self.isOpen then self:onClose() end
    self.cursor:delete();self.camera:delete();CpStreetNetworkEditor.screen=nil
    CpStreetNetworkEditor:superClass().delete(self)
end
function CpStreetNetworkEditor:inputEvent(action,value,eventUsed)
    if action==InputAction.MENU_PAGE_NEXT or action==InputAction.MENU_PAGE_PREV then
        if not eventUsed and value==1 and not self:isInputDisabled() then
            if action==InputAction.MENU_PAGE_NEXT then self:onMode() else self:onBreak() end
        end
        return true
    end
    return CpStreetNetworkEditor:superClass().inputEvent(self,action,value,eventUsed)
end
function CpStreetNetworkEditor:updateStatus()
    local modes={'points','connect','target','delete','direction','import'}
    self.modeButton:setText(g_i18n:getText('CP_street_tool_'..modes[self.mode]))
    self.statusText:setText(string.format('%s | %d %s | %s',g_i18n:getText('CP_street_tool_'..modes[self.mode]),
        #self.draft:getIds(),g_i18n:getText('CP_street_nodes'),g_i18n:getText('CP_street_hint_'..modes[self.mode])))
end
function CpStreetNetworkEditor:onMode()
    self.mode=self.mode%6+1;self:onBreak()
end
function CpStreetNetworkEditor:onBreak()
    self.selected=nil;self.dragIndex=nil;self.primaryValue=0
    if self.draft then self:updateStatus() end
end
function CpStreetNetworkEditor:onPrimary(_,value)
    if value==0 then self.dragIndex=nil;self.primaryValue=0;return end
    if self.inMenu then self.primaryValue=value;return end
    if self.primaryValue==1 or not self.draft then return end
    self.primaryValue=1
    local x,_,z=self.cursor:getPosition();if not x or not z then return end
    local id=self.draft:nearest(x,z,1.5)
    if self.mode==1 then
        if id then self.dragIndex=id;self.selected=id
        else
            id=self.draft:add(x,z)
            if id and self.selected then self.draft:connect(self.selected,id,false) end
            self.selected=id
        end
    elseif self.mode==2 and id then
        if self.selected then self.draft:connect(self.selected,id,false) end
        self.selected=id
    elseif self.mode==3 and id then
        self.selected=id
        local node=self.draft.nodes[id]
        TextInputDialog.show(function(_,name,confirmed)
            if confirmed and self.draft and self.draft.nodes[id] then self.draft:setTarget(id,name);self:updateStatus() end
        end,self,node.name or '',g_i18n:getText('CP_street_targetName'),g_i18n:getText('CP_street_targetName'),40,g_i18n:getText('button_ok'))
    elseif self.mode==4 and id then self.draft:remove(id);self.selected=nil
    elseif self.mode==5 then
        local from,to=self.draft:nearestEdge(x,z,2)
        if from then self.draft:cycleDirection(from,to) end
    elseif self.mode==6 then
        local aiSystem=g_currentMission.aiSystem
        local splines=aiSystem and aiSystem.getRoadSplines and aiSystem:getRoadSplines()
        local success,errorKey,stats=CpStreetSplineImporter.import(self.draft,splines)
        self:updateStatus()
        if success then
            self.statusText:setText(string.format(g_i18n:getText('CP_street_importResult'),stats.splines,stats.points,stats.skipped))
        else self.statusText:setText(g_i18n:getText(errorKey)) end
        return
    end
    self:updateStatus()
end
function CpStreetNetworkEditor:onConfirm()
    if self.baseRevision==g_cpStreetNetwork.revision and g_cpStreetNetwork:apply(self.draft) then
        g_gui:showGui('')
    else self.statusText:setText(g_i18n:getText('CP_street_invalid')) end
end
function CpStreetNetworkEditor:onClickBack() g_gui:showGui('');return true end
function CpStreetNetworkEditor:update(dt)
    CpStreetNetworkEditor:superClass().update(self,dt)
    self.camera:setCursorLocked(self.cursor.isCatchingCursor);self.camera:update(dt)
    if self.inMenu then self.cursor:setCameraRay(nil) else self.cursor:setCameraRay(self.camera:getPickRay()) end
    self.cursor:update(dt)
    if self.dragIndex and not self.inMenu and self.draft.nodes[self.dragIndex] then
        local x,_,z=self.cursor:getPosition()
        if x and z then local n=self.draft.nodes[self.dragIndex];n.x=x;n.z=z end
    end
end
function CpStreetNetworkEditor:mouseEvent(x,y,isDown,isUp,button,eventUsed)
    self.inMenu=y<0.12 or y>0.86
    self.camera.mouseDisabled=self.inMenu;self.cursor.mouseDisabled=self.inMenu
    self.camera:setMouseEdgeScrollingActive(not self.inMenu)
    self.camera:mouseEvent(x,y,isDown,isUp,button);self.cursor:mouseEvent(x,y,isDown,isUp,button)
    return CpStreetNetworkEditor:superClass().mouseEvent(self,x,y,isDown,isUp,button,eventUsed)
end
--- Arrowheads follow exactly the same directed edges that routing uses.
function CpStreetNetworkEditor:drawArrow(a,b,t,r,g,blue)
    local dx,dz=b.x-a.x,b.z-a.z;local length=math.sqrt(dx*dx+dz*dz)
    if length<0.5 then return end
    dx,dz=dx/length,dz/length
    local x,z=a.x+(b.x-a.x)*t,a.z+(b.z-a.z)*t
    local y=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,x,0,z)+0.25
    local size=math.min(1,length*0.25)
    DebugUtil.drawDebugLine(x,y,z,x-dx*size+dz*size*0.5,y,z-dz*size-dx*size*0.5,r,g,blue)
    DebugUtil.drawDebugLine(x,y,z,x-dx*size-dz*size*0.5,y,z-dz*size+dx*size*0.5,r,g,blue)
end
function CpStreetNetworkEditor:draw()
    CpStreetNetworkEditor:superClass().draw(self)
    g_currentMission.hud:drawInputHelp(0.02,0.14);self.cursor:draw()
    if not self.draft then return end
    local cx,cz=self.camera.cameraX,self.camera.cameraZ
    if not cx then cx,_,cz=self.cursor:getPosition() end
    cx,cz=cx or 0,cz or 0
    for id,n in pairs(self.draft.nodes) do
        -- A map import contains thousands of points. Keep handles/text local to
        -- the camera; long connections are still drawn when either end is near.
        local visible=(n.x-cx)^2+(n.z-cz)^2<250*250
        local y
        if visible then y=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,n.x,0,n.z)+0.2 end
        for to in pairs(self.draft.edges[id]) do
            if to>id or not self.draft.edges[to][id] then
                local q=self.draft.nodes[to]
                if visible or (q.x-cx)^2+(q.z-cz)^2<250*250 then
                    local py=y or getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,n.x,0,n.z)+0.2
                    local qy=getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode,q.x,0,q.z)+0.2
                    local both=self.draft.edges[to][id]
                    local r,g,b=0.1,1,0.2
                    if both then r,g,b=0,0.8,1 end
                    DebugUtil.drawDebugLine(n.x,py,n.z,q.x,qy,q.z,r,g,b)
                    self:drawArrow(n,q,both and 0.7 or 0.6,r,g,b)
                    if both then self:drawArrow(q,n,0.7,r,g,b) end
                end
            end
        end
        if visible then
            local r,g,b=1,0.8,0;if id==self.selected then r,g,b=0,1,1 end
            DebugUtil.drawDebugLine(n.x-0.7,y,n.z,n.x+0.7,y,n.z,r,g,b)
            DebugUtil.drawDebugLine(n.x,y,n.z-0.7,n.x,y,n.z+0.7,r,g,b)
            if n.name or id==self.selected then
                DebugUtil.drawDebugLine(n.x,y,n.z,n.x,y+1.5,n.z,r,g,b)
                Utils.renderTextAtWorldPosition(n.x,y+1.7,n.z,n.name or tostring(id),getCorrectTextSize(0.012),0)
            end
        end
    end
end
