# Segment backend and live GraphPathfinder

The street driver now uses the real GraphPathfinder. The editor, importer and
persistent point-network format remain unchanged.

## Ready for the next integration step

- CpStreetSegmentModel builds detached segments from the existing point graph.
- Splits at topology branches, named destinations, permission changes and optional
  explicit boundaries (e.g. original spline boundaries supplied by a future importer).
- Closed rings become two segments with distinct endpoints.
- Point insertion/movement, splitting, compatible merging, removal and direction changes.
- Point IDs and target names survive conversion back to the existing network.
- Segment IDs stay stable within edits to the model; removed IDs are not reused.
- CpStreetGraphAdapter translates segments to actual GraphPathfinder.GraphEdge objects.
- The adapter defaults to identical shared point IDs. The live driver additionally
  permits plausible physical endpoint gaps up to 30 m, with travel-direction checks
  against U-turns, backwards joins and sideways jumps between parallel roads.
- Search states also retain the incoming segment, so separate approaches to one
  junction do not overwrite each other in the closed list.
- Existing radius-aware GraphPathfinder transition geometry is reused.
- Smoothed intermediate path points are passed to supplied geometry constraints.

## Shared GraphPathfinder changes

Optional street point/segment metadata, entry/exit filtering and candidate limits,
geometry logging control and safe missing-entry/exit returns were added. Legacy graph callers do not set these
fields. Their existing ten regression tests pass unchanged.

## Not integrated yet

The editor does not yet expose segment selection/split/merge actions. Savegames
still store the point graph; persistent segment records need a versioned save
migration when the new editor becomes active. Original spline segment boundaries
were not recorded by the current importer, so they cannot all be recovered from
geometry alone; optional explicit boundary IDs are supported by the model.

The live driver supplies AIUtil.getTurningRadius(vehicle). Search runs in a coroutine;
final collision checks are spread over updates while the vehicle remains stopped.
The accepted course is drawn locally: cyan remaining, orange current, gray passed.
Vehicle pathfinder debug enables readable Street-prefixed log entries.
Tests use actual 6 m and 15 m radii and real GraphPathfinder/Polyline/Dubins geometry.

Validation is not a full swept-area or trailer simulation. The adapter checks
intermediate geometry against the supplied constraints with trailer checks
omitted. Replanning alternate routes after an invalid rounded path, junction
corridor limits and implement/trailer offtracking remain later work.

All test/build scripts remain outside the mod.
