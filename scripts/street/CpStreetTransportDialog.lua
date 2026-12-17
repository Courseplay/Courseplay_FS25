--- Private draft with vehicle-bound compartments, native numeric text inputs
--- and three cards per page. Back never applies the user's pending changes.
CpStreetTransportDialog={}
local mt=Class(CpStreetTransportDialog,MessageDialog)
local C=CpStreetLoadConfiguration
function CpStreetTransportDialog.new()
    local self=MessageDialog.new(nil,mt)
    self.lists={};self.headers={};self.minimum={};self.maximum={};self.capacities={}
    self.entries={};self.cardRecords={};return self
end
function CpStreetTransportDialog.show(vehicle,cargo)
    if not CpStreetNetwork.isAvailable() or vehicle:getIsAIActive() or g_gui:getIsDialogVisible() then return end
    if not CpStreetTransportDialog.instance then
        local dialog=CpStreetTransportDialog.new()
        g_gui:loadGui(Courseplay.BASE_DIRECTORY..'config/gui/StreetTransportDialog.xml','CpStreetTransportDialog',dialog)
        CpStreetTransportDialog.instance=dialog
    end
    local d=CpStreetTransportDialog.instance
    d.vehicle=vehicle;d.cargoView=cargo;d.page=1
    d.original=vehicle:getCpStreetWorkerJobParameters()
    d.original:validateSettings();d.original:getLoadConfiguration(vehicle)
    d.draft={}
    for _,setting in ipairs(d.original.settings) do
        local clone=setting:clone(nil,d.original);clone:refresh();clone:copy(setting);d.draft[setting.name]=clone
    end
    d.records=C.capture(vehicle,d.draft.loadConfiguration.config)
    g_gui:showDialog('CpStreetTransportDialog')
end
function CpStreetTransportDialog:onCreate()
    for i=1,3 do self.lists[i]:setDataSource(self) end
end
function CpStreetTransportDialog:bind(element,setting)
    local option=element:getDescendantByName('option');option:setDataSource(setting);option.aiParameter=setting
    element:getDescendantByName('title'):setText(setting:getTitle())
end
function CpStreetTransportDialog:onOpen()
    MessageDialog.onOpen(self)
    self:bind(self.mode,self.draft.mode);self:bind(self.method,self.draft.loadMethod)
    self.tripsInput:setText(tostring(self.draft.loadConfiguration.config.trips))
    self:refreshLists()
end
function CpStreetTransportDialog:refreshLists()
    self.opening=true;self.entries={};self.cardRecords={};self.listSettings={}
    self.titleText:setText(g_i18n:getText(self.cargoView and 'CP_street_compartmentMenu' or 'CP_street_targetMenu'))
    for i=1,3 do
        local record=self.cargoView and self.records[(self.page-1)*3+i] or nil
        local setting=not self.cargoView and self.draft[i==1 and 'loadTarget' or i==2 and 'target' or ''] or nil
        local visible=record~=nil or setting~=nil
        self.lists[i]:setVisible(visible);self.headers[i]:setVisible(visible)
        self.minimum[i]:setVisible(record~=nil);self.maximum[i]:setVisible(record~=nil);self.capacities[i]:setVisible(record~=nil)
        self.cardRecords[i]=record;self.listSettings[i]=setting
        if visible then
            local entries,current={},0
            if record then
                local u,e=record.unit,record.entry
                self.headers[i]:setText(string.format('%d. %s (%s %d)',(self.page-1)*3+i,
                    u.object.getName and u.object:getName() or g_i18n:getText('CP_street_compartments'),
                    g_i18n:getText('CP_street_fillCompartment'),u.index))
                self.capacities[i]:setText(string.format(g_i18n:getText('CP_street_capacityLitres'),record.capacity))
                e.maximum=math.min(e.maximum,record.capacity);e.minimum=math.min(e.minimum,e.maximum)
                self.minimum[i]:getDescendantByName('input'):setText(tostring(e.minimum))
                self.maximum[i]:getDescendantByName('input'):setText(tostring(e.maximum))
                entries={{id=0,text=g_i18n:getText('CP_street_selectCargo')},{id=-1,text=g_i18n:getText('CP_street_skipCompartment')}}
                for _,id in ipairs(C.supported(u)) do entries[#entries+1]={id=id,text=g_fillTypeManager:getFillTypeByIndex(id).title} end
                current=e.cargo=='NONE' and -1 or (g_fillTypeManager:getFillTypeIndexByName(e.cargo) or 0)
            else
                self.headers[i]:setText(i==2 and g_i18n:getText('CP_street_unloadTarget') or setting:getTitle())
                for n,id in ipairs(setting.values) do entries[#entries+1]={id=id,text=setting.texts[n]} end
                table.sort(entries,function(a,b)
                    if a.id==0 or b.id==0 then return a.id==0 and b.id~=0 end
                    return a.text==b.text and a.id<b.id or a.text<b.text
                end)
                current=setting:getValue()
            end
            self.entries[i]=entries;self.lists[i]:reloadData()
            local selected=1
            for n,e in ipairs(entries) do if e.id==current then selected=n end end
            self.lists[i]:setSelectedIndex(selected)
        end
    end
    local pages=math.max(1,math.ceil(#self.records/3))
    self.pageLabel:setText(string.format('%d / %d',self.page,pages))
    for _,element in ipairs({self.previousPage,self.nextPage,self.pageLabel}) do element:setVisible(self.cargoView and pages>1) end
    self.previousPage:setDisabled(self.page<=1);self.nextPage:setDisabled(self.page>=pages)
    self.opening=false
end
function CpStreetTransportDialog:getNumberOfSections() return 1 end
function CpStreetTransportDialog:getTitleForSectionHeader() return nil end
function CpStreetTransportDialog:listIndex(list) for i=1,3 do if self.lists[i]==list then return i end end end
function CpStreetTransportDialog:getNumberOfItemsInSection(list) return #(self.entries[self:listIndex(list)] or {}) end
function CpStreetTransportDialog:populateCellForItemInSection(list,section,index,cell)
    cell:getAttribute('title'):setText(self.entries[self:listIndex(list)][index].text)
end
function CpStreetTransportDialog:onListSelectionChanged(list,section,index)
    if self.opening or not self.draft then return end
    local i=self:listIndex(list);local entry=self.entries[i] and self.entries[i][index]
    if not entry then return end
    if self.cargoView then
        self.cardRecords[i].entry.cargo=entry.id==-1 and 'NONE' or entry.id==0 and '' or g_fillTypeManager:getFillTypeNameByIndex(entry.id)
    else self.listSettings[i]:setValue(entry.id,true) end
end
function CpStreetTransportDialog:onClickList(list,section,index) self:onListSelectionChanged(list,section,index) end
function CpStreetTransportDialog:onOptionChanged() end
function CpStreetTransportDialog:onIsNumberAllowed(unicode) return unicode>=48 and unicode<=57 end
function CpStreetTransportDialog:onNumberEntered() self:commitInputs() end
function CpStreetTransportDialog:onNumberEscape() end
function CpStreetTransportDialog:commitInputs()
    local trips=C.parseNumber(self.tripsInput:getText(),100000)
    if not trips then self.titleText:setText(g_i18n:getText('CP_street_invalidNumber'));return false end
    self.draft.loadConfiguration.config.trips=trips;self.tripsInput:setText(tostring(trips))
    if self.cargoView then
        for i,r in pairs(self.cardRecords) do
            local low=self.minimum[i]:getDescendantByName('input');local high=self.maximum[i]:getDescendantByName('input')
            local minimum=C.parseNumber(low:getText(),r.capacity);local maximum=C.parseNumber(high:getText(),r.capacity)
            if not minimum or not maximum then self.titleText:setText(g_i18n:getText('CP_street_invalidNumber'));return false end
            if minimum>maximum then self.titleText:setText(g_i18n:getText('CP_street_invalidLimits'));return false end
            r.entry.minimum=minimum;r.entry.maximum=maximum;low:setText(tostring(minimum));high:setText(tostring(maximum))
        end
    end
    return true
end
function CpStreetTransportDialog:onCargo()
    if not self:commitInputs() then return end
    self.cargoView=not self.cargoView;self:refreshLists()
end
function CpStreetTransportDialog:changePage(delta)
    if not self:commitInputs() then return end
    self.page=math.max(1,math.min(math.max(1,math.ceil(#self.records/3)),self.page+delta));self:refreshLists()
end
function CpStreetTransportDialog:onPreviousPage() self:changePage(-1) end
function CpStreetTransportDialog:onNextPage() self:changePage(1) end
function CpStreetTransportDialog:onCopy()
    if not self:commitInputs() then return end
    local clip={trips=self.draft.loadConfiguration.config.trips,entries={},settings={}}
    for _,name in ipairs({'mode','loadTarget','loadMethod','target'}) do clip.settings[name]=self.draft[name]:getValue() end
    for i,r in ipairs(self.records) do clip.entries[i]=C.copy({entries={r.entry}}).entries[1] end
    CpStreetTransportDialog.clipboard=clip
end
function CpStreetTransportDialog:onPaste()
    local clip=CpStreetTransportDialog.clipboard;if not clip then return end
    for name,value in pairs(clip.settings) do
        local setting=self.draft[name]
        for _,id in ipairs(setting.values) do if id==value then setting:setValue(value,true);break end end
    end
    self.draft.loadConfiguration.config.trips=clip.trips;self.tripsInput:setText(tostring(clip.trips))
    -- Explicit paste may map by position to a different vehicle, but identities
    -- always remain those of the destination; unsupported materials stay unset.
    for i,r in ipairs(self.records) do
        local e=clip.entries[i]
        if e then
            local fillType=g_fillTypeManager:getFillTypeIndexByName(e.cargo)
            r.entry.cargo=e.cargo=='NONE' and 'NONE' or
                (fillType and fillType>0 and r.unit.object:getFillUnitSupportsFillType(r.unit.index,fillType) and e.cargo or '')
            r.entry.maximum=math.min(e.maximum,r.capacity);r.entry.minimum=math.min(e.minimum,r.entry.maximum)
        end
    end
    self:bind(self.mode,self.draft.mode);self:bind(self.method,self.draft.loadMethod);self:refreshLists()
end
function CpStreetTransportDialog:onClickOk()
    if self.vehicle.isDeleted or self.vehicle:getIsAIActive() or not CpStreetNetwork.isAvailable() then self:close();return end
    if not self:commitInputs() then return end
    if not C.sameConsist(self.records,C.capture(self.vehicle,self.original.loadConfiguration.config)) then
        self.titleText:setText(g_i18n:getText('CP_street_changedConsist'));return
    end
    local config=self.draft.loadConfiguration.config;config.entries={};config.initialized=true
    for _,r in ipairs(self.records) do
        if not r.entry.id then self.titleText:setText(g_i18n:getText('CP_street_changedConsist'));return end
        config.entries[#config.entries+1]=r.entry
    end
    if self.draft.mode:getValue()==3 and not C.plan(self.vehicle,config) then
        self.titleText:setText(g_i18n:getText('CP_street_configureCompartments'));return
    end
    for _,name in ipairs({'loadTarget','target'}) do
        local id=self.draft[name]:getValue()
        if id~=0 and (not g_cpStreetNetwork.nodes[id] or not g_cpStreetNetwork.nodes[id].name) then self.titleText:setText(g_i18n:getText('CP_street_noTarget'));return end
    end
    for _,setting in ipairs(self.original.settings) do setting:copy(self.draft[setting.name]) end
    self:close()
end
function CpStreetTransportDialog:onClickDiscard() self:close() end
function CpStreetTransportDialog:onClose()
    MessageDialog.onClose(self);self.vehicle=nil;self.original=nil;self.draft=nil;self.records=nil
end
