--- Shared native dialog for destination pairs and three cargo configurations.
--- All controls bind to private parameter clones; cancel has no side effects.
CpStreetTransportDialog={}
local mt=Class(CpStreetTransportDialog,MessageDialog)
function CpStreetTransportDialog.new()
    local self=MessageDialog.new(nil,mt)
    self.lists={};self.headers={};self.minimum={};self.maximum={};self.runs={}
    self.entries={};self.listSettings={}
    return self
end
function CpStreetTransportDialog.show(vehicle,cargo)
    if not CpStreetNetwork.isAvailable() or vehicle:getIsAIActive() or g_gui:getIsDialogVisible() then return end
    if not CpStreetTransportDialog.instance then
        local dialog=CpStreetTransportDialog.new()
        g_gui:loadGui(Courseplay.BASE_DIRECTORY..'config/gui/StreetTransportDialog.xml','CpStreetTransportDialog',dialog)
        CpStreetTransportDialog.instance=dialog
    end
    local dialog=CpStreetTransportDialog.instance
    dialog.vehicle=vehicle;dialog.cargoView=cargo
    dialog.original=vehicle:getCpStreetWorkerJobParameters()
    dialog.original:validateSettings()
    dialog.draft={}
    for _,setting in ipairs(dialog.original.settings) do
        local clone=setting:clone(nil,dialog.original)
        clone:refresh();clone:copy(setting);dialog.draft[setting.name]=clone
    end
    g_gui:showDialog('CpStreetTransportDialog')
end
function CpStreetTransportDialog:onCreate()
    for i=1,3 do self.lists[i]:setDataSource(self) end
end
function CpStreetTransportDialog:bind(element,setting)
    local option=element:getDescendantByName('option')
    option:setDataSource(setting);option.aiParameter=setting
    element:getDescendantByName('title'):setText(setting:getTitle())
end
function CpStreetTransportDialog:onOpen()
    MessageDialog.onOpen(self)
    self.titleText:setText(g_i18n:getText(self.cargoView and 'CP_street_cargoMenu' or 'CP_street_targetMenu'))
    self:bind(self.mode,self.draft.mode)
    self:bind(self.method,self.draft.loadMethod)
    self:bind(self.multiple,self.draft.multipleCargo)
    self:refreshLists()
end
function CpStreetTransportDialog:refreshLists()
    self.listSettings={};self.entries={};self.opening=true
    for i=1,3 do
        local setting=self.draft[self.cargoView and (i==1 and 'cargo' or 'cargo'..i) or (i==1 and 'loadTarget' or i==2 and 'target' or '')]
        self.listSettings[i]=setting
        local visible=setting~=nil
        self.lists[i]:setVisible(visible);self.headers[i]:setVisible(visible)
        self.minimum[i]:setVisible(self.cargoView);self.maximum[i]:setVisible(self.cargoView);self.runs[i]:setVisible(self.cargoView)
        if self.cargoView then
            self:bind(self.minimum[i],self.draft['min'..i]);self:bind(self.maximum[i],self.draft['max'..i]);self:bind(self.runs[i],self.draft['runs'..i])
        end
        if setting then
            self.headers[i]:setText(self.cargoView and string.format('%s %d',g_i18n:getText('CP_street_cargo_title'),i) or setting:getTitle())
            local entries={}
            for n,id in ipairs(setting.values) do entries[#entries+1]={id=id,text=setting.texts[n]} end
            table.sort(entries,function(a,b)
                if a.id==0 or b.id==0 then return a.id==0 and b.id~=0 end
                return a.text==b.text and a.id<b.id or a.text<b.text
            end)
            self.entries[i]=entries;self.lists[i]:reloadData()
            local current=1
            for n,e in ipairs(entries) do if e.id==setting:getValue() then current=n end end
            self.lists[i]:setSelectedIndex(current)
        end
    end
    self.opening=false
end
function CpStreetTransportDialog:getNumberOfSections() return 1 end
function CpStreetTransportDialog:getTitleForSectionHeader() return nil end
function CpStreetTransportDialog:listIndex(list)
    for i=1,3 do if self.lists[i]==list then return i end end
end
function CpStreetTransportDialog:getNumberOfItemsInSection(list)
    return #(self.entries[self:listIndex(list)] or {})
end
function CpStreetTransportDialog:populateCellForItemInSection(list,section,index,cell)
    local entry=self.entries[self:listIndex(list)][index]
    cell:getAttribute('title'):setText(entry.text)
end
function CpStreetTransportDialog:onListSelectionChanged(list,section,index)
    if self.opening then return end
    local i=self:listIndex(list);local entry=self.entries[i] and self.entries[i][index]
    if entry then
        self.listSettings[i].pendingCargo=nil -- An explicit selection also clears deferred cargo from an old save.
        self.listSettings[i]:setValue(entry.id,true)
    end
end
function CpStreetTransportDialog:onClickList(list,section,index)
    self:onListSelectionChanged(list,section,index)
end
function CpStreetTransportDialog:onOptionChanged() end -- OptionToggle's data source updates only the draft.
function CpStreetTransportDialog:onCargo()
    self.cargoView=not self.cargoView
    self.titleText:setText(g_i18n:getText(self.cargoView and 'CP_street_cargoMenu' or 'CP_street_targetMenu'))
    self:refreshLists()
end
function CpStreetTransportDialog:onCopy()
    local snapshot={}
    for name,setting in pairs(self.draft) do snapshot[name]=setting:getValue() end
    CpStreetTransportDialog.clipboard=snapshot
end
function CpStreetTransportDialog:onPaste()
    for name,value in pairs(CpStreetTransportDialog.clipboard or {}) do
        local setting=self.draft[name]
        if setting then
            for _,candidate in ipairs(setting.values) do
                if candidate==value then setting.pendingCargo=nil;setting:setValue(value,true);break end
            end
        end
    end
    self:bind(self.mode,self.draft.mode);self:bind(self.method,self.draft.loadMethod);self:bind(self.multiple,self.draft.multipleCargo)
    self:refreshLists()
end
function CpStreetTransportDialog:onClickOk()
    if self.vehicle.isDeleted or self.vehicle:getIsAIActive() or not CpStreetNetwork.isAvailable() then self:close();return end
    for i=1,3 do
        if self.draft['min'..i]:getValue()>self.draft['max'..i]:getValue() then
            self.titleText:setText(g_i18n:getText('CP_street_invalidLimits'));return
        end
    end
    for _,name in ipairs({'loadTarget','target'}) do
        local id=self.draft[name]:getValue()
        if id~=0 and (not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name) then
            self.titleText:setText(g_i18n:getText('CP_street_noTarget'));return
        end
    end
    for _,setting in ipairs(self.original.settings) do setting:copy(self.draft[setting.name]) end
    self:close()
end
function CpStreetTransportDialog:onClickDiscard() self:close() end
function CpStreetTransportDialog:onClose()
    MessageDialog.onClose(self)
    self.vehicle=nil;self.original=nil;self.draft=nil
end
