--- Shared HUD entry point for destination and cargo configuration.
CpStreetDestinationMenu={}
function CpStreetDestinationMenu.show(vehicle,setting)
    CpStreetTransportDialog.show(vehicle,setting==vehicle:getCpStreetWorkerJobParameters().loadConfiguration)
end
