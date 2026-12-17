--- Native selection dialog instead of cycling through the entire destination
--- list. Values are applied only after confirmation, never on cancel.
CpStreetDestinationMenu={}
function CpStreetDestinationMenu.show(vehicle,setting,targets)
    if not CpStreetNetwork.isAvailable() or vehicle:getIsAIActive() or g_gui:getIsDialogVisible() then return end
    setting:refresh()
    local entries={}
    for i,id in ipairs(setting.values) do entries[#entries+1]={id=id,text=setting.texts[i],order=i} end
    local current=setting:getValue()
    -- Native dialogs initially select the first item. Keep the current value
    -- there so simply confirming an opened dialog cannot clear a destination.
    table.sort(entries,function(a,b)
        if a.id==current or b.id==current then return a.id==current and b.id~=current end
        if not targets then return a.order<b.order end
        if a.id==0 or b.id==0 then return a.id==0 and b.id~=0 end
        if a.text==b.text then return a.id<b.id end
        return a.text:lower()<b.text:lower()
    end)
    local texts={};for i,entry in ipairs(entries) do texts[i]=entry.text end
    OptionDialog.show(function(index)
        local entry=entries[index or 0]
        if entry and not vehicle.isDeleted and not vehicle:getIsAIActive() and CpStreetNetwork.isAvailable() then
            if not targets or entry.id==0 or (g_cpStreetNetwork.nodes[entry.id] and g_cpStreetNetwork.nodes[entry.id].name) then
                setting:setValue(entry.id)
            end
        end
    end,setting:getTitle(),setting:getString(),texts)
end
