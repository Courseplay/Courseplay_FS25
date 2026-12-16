# Street driving — milestone 1

Based on the published Courseplay 8.2.0.1 checkout (6d71c389).
This implementation is developed separately from the legacy StreetJob experiment.

## Included

- Singleplayer-only, explicitly selected street mode in the CP HUD.
- 3D editor: place/move points, connect existing points, name destinations, delete points.
- New points connect to the previous selection; Q/right click starts a disconnected section.
- New connections follow click order. Direction tool cycles forward, reverse and bidirectional edges; arrows display actual routing direction.
- Stable point IDs, explicit graph routing and a separate temporary driving course.
- Server-side route rebuilding, transport preparation, proximity braking and stopping at the destination.
- Confirmed network saved in CourseplayStreetNetwork.xml in the savegame directory.
- Version/map validation; incompatible files are not silently replaced during normal saves.

## Spline import and direction extension

Use Global Settings > General > Import map road network. This native menu
button imports and confirms the network without deleting existing work.
The operation is blocked while a street driver or network editor is active.
Import is remembered in the savegame to prevent duplicate imports. The model
now allows 20,000 nodes, caches IDs, uses heap-based shortest paths and draws
handles locally to the camera. Junction filtering is a heuristic, not a
complete or guaranteed classification of every map intersection.

## Deliberate first-milestone limits

- No multiplayer network editing/driving yet. Existing CP modes remain available in MP.
- Begin within 20 m of a graph point, aligned with the first route section.
- Maximum 15 km/h. GraphPathfinder rounds junction transitions using the actual vehicle turning radius.
- GIANTS AI road spline import creates separate one-way chains at approximately 6 m spacing. Short junction connectors are filtered geometrically; maps differ and the result needs review. No persistent cross-spline joining or opposing-lane merging; the live planner may bridge suitable endpoint gaps up to 30 m.
- No recording, traffic priority/reservations or overtaking.
- No loading, unloading, transport loops, refill jobs or automatic connection to fieldwork.
- Do not use the legacy experiment's graph files as this new format.
- Network changes are blocked while a street driver is active.

## Architecture

All new runtime classes live in scripts/street. Small integration points exist in
Courseplay.lua, modDesc.xml, HUD mode selection/layout and job registration.
Existing fieldwork strategies and PathfinderController are unchanged. GraphPathfinder has optional metadata, logging and entry-candidate hooks; legacy defaults are retained.
The graph is not assigned to a vehicle's fieldwork course manager.

Future work: verify junction driving in game, add trailer swept paths and vehicle-length-aware junction corridors,
then authoritative MP graph revisions/synchronization and transport operations.

Tests and build scripts stay outside the mod, in the Codex work folder.
