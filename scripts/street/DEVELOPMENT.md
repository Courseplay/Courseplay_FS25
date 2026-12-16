# Street driving — milestone 1

Based on the published Courseplay 8.2.0.1 checkout (6d71c389).
This implementation is developed separately from the legacy StreetJob experiment.

## Included

- Singleplayer-only, explicitly selected street mode in the CP HUD.
- 3D editor: place/move points, connect existing points, name destinations, delete points.
- New points connect to the previous selection; Q/right click starts a disconnected section.
- Editor-created connections are bidirectional. The data model supports directed edges.
- Stable point IDs, explicit graph routing and a separate temporary driving course.
- Server-side route rebuilding, transport preparation, proximity braking and stopping at the destination.
- Confirmed network saved in CourseplayStreetNetwork.xml in the savegame directory.
- Version/map validation; incompatible files are not silently replaced during normal saves.

## Deliberate first-milestone limits

- No multiplayer network editing/driving yet. Existing CP modes remain available in MP.
- Begin within 6 m of a graph point, aligned with the first route section.
- Maximum 15 km/h. Place several points around wide bends; no automatic junction smoothing yet.
- No automatic road-spline import, recording, traffic priority/reservations or overtaking.
- No loading, unloading, transport loops, refill jobs or automatic connection to fieldwork.
- Do not use the legacy experiment's graph files as this new format.
- Network changes are blocked while a street driver is active.

## Architecture

All new runtime classes live in scripts/street. Small integration points exist in
Courseplay.lua, modDesc.xml, HUD mode selection/layout and job registration.
The existing fieldwork strategies, PathfinderController and GraphPathfinder are unchanged.
The graph is not assigned to a vehicle's fieldwork course manager.

Future work: verify startup/arrival in game, improve curve geometry and entry paths,
then authoritative MP graph revisions/synchronization and transport operations.

Tests and build scripts stay outside the mod, in the Codex work folder.
