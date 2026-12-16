# Segment backend and GraphPathfinder preparation

This change does not activate a new editor or driving behavior. The current
street editor, importer, network format and Dijkstra driving route remain
unchanged while they are being tested in game.

## Ready for the next integration step

- CpStreetSegmentModel builds detached segments from the existing point graph.
- Splits at topology branches, named destinations, permission changes and optional
  explicit boundaries (e.g. original spline boundaries supplied by a future importer).
- Closed rings become two segments with distinct endpoints.
- Point insertion/movement, splitting, compatible merging, removal and direction changes.
- Point IDs and target names survive conversion back to the existing network.
- Segment IDs stay stable within edits to the model; removed IDs are not reused.
- CpStreetGraphAdapter translates segments to actual GraphPathfinder.GraphEdge objects.
- The adapter only permits transitions through identical shared point IDs. Nearby
  or coincident roads do not become connected implicitly.
- Search states also retain the incoming segment, so separate approaches to one
  junction do not overwrite each other in the closed list.
- Existing radius-aware GraphPathfinder transition geometry is reused.
- Smoothed intermediate path points are passed to supplied geometry constraints.

## Shared GraphPathfinder changes

Only optional street point/segment metadata, an optional entry/exit filter and a
safe missing-entry/exit return were added. Legacy graph callers do not set these
fields. Their existing ten regression tests pass unchanged.

## Not integrated yet

The editor does not yet expose segment selection/split/merge actions. Savegames
still store the point graph; persistent segment records need a versioned save
migration when the new editor becomes active. Original spline segment boundaries
were not recorded by the current importer, so they cannot all be recovered from
geometry alone; optional explicit boundary IDs are supported by the model.

The active street driver has not been switched to the adapter. Vehicle-specific
radius must be supplied by that future integration. Tests use actual 6 m and 15 m
radii and real GraphPathfinder/Polyline/Dubins geometry.

Validation is not a full swept-area or trailer simulation. The adapter checks
intermediate geometry against the supplied constraints with trailer checks
omitted. Replanning alternate routes after an invalid rounded path, junction
corridor limits and implement/trailer offtracking remain later work.

All test/build scripts remain outside the mod.
