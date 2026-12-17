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
- Maximum 30 km/h; tight bends are capped at 15 km/h and final approach at 5 km/h. GraphPathfinder rounds junction transitions using the actual vehicle turning radius.
- GIANTS AI road spline import creates separate one-way chains at approximately 6 m spacing. Short junction connectors are filtered geometrically; maps differ and the result needs review. No persistent cross-spline joining or opposing-lane merging; the live planner may bridge suitable endpoint gaps up to 30 m.
- No recording, traffic priority/reservations or overtaking.
- No refill jobs or automatic connection to fieldwork. Initial commodity transport is described below.
- Do not use the legacy experiment's graph files as this new format.
- Network changes are blocked while a street driver is active.

## Architecture

All new runtime classes live in scripts/street. Small integration points exist in
Courseplay.lua, modDesc.xml, HUD mode selection/layout and job registration.
Existing fieldwork strategies and PathfinderController are unchanged. GraphPathfinder has optional metadata, logging and entry-candidate hooks; legacy defaults are retained.
The graph is not assigned to a vehicle's fieldwork course manager.

Future work: verify junction driving in game, add trailer swept paths and vehicle-length-aware junction corridors,
then authoritative MP graph revisions/synchronization and further transport operations.

Tests and build scripts stay outside the mod, in the Codex work folder.

## Commodity transport prototype

The street HUD offers drive only, unload only and transport.
Click a destination or the operation row to open the common native destination
dialog. Loading/unloading lists are shown together. Switch to the cargo view to
configure up to three entries, each with a minimum, maximum and trip limit.
HUD cargo opens that view directly. Both views share one private draft; only OK
applies it. Back cancels the draft. Copy/paste uses a value snapshot rather than
retaining references to a source vehicle. Choices are saved; cargo uses its fill
type name rather than a save-dependent numeric ID.

Station loading uses native LoadTrigger APIs and native source/farm checks.
External loading waits at the waypoint until every assigned compartment reaches
its configured minimum (default 0%). Station loading targets the maximum; it
accepts the minimum if the source is exhausted. A configured 100% maximum uses
99% as a fill reserve. Unloading uses native AI discharge at registered unloading
triggers, one compartment after another, until all compatible compartments are
empty. No ground unloading or transfer into another vehicle is attempted.
Native cover/discharge animations finish before departing. Empty sources and
full receivers cause waiting at the compartment currently inside the trigger.

With multiple cargo off, entries run in slot order until their trip limits are
used. Zero means unlimited, so an unlimited first entry deliberately keeps running.
With multiple cargo on, every active entry gets at least one separate compatible
compartment. A bounded three-entry matching search avoids consuming the only
specialised compartment with a general-purpose assignment. Incompatible, duplicate
or overcommitted configurations are rejected. Loaded unselected cargo is rejected.
The assignment remains fixed inside each service phase. Each completed unloading
increments a slot once, regardless of trailer count; slots at their limit are
omitted on the next trip. If all slots are complete, transport ends. Counters
reset at helper start and are not persistent in-progress job resumption state.
Unload only snapshots all currently loaded discharge compartments of any cargo;
it needs no loading waypoint or cargo selection and ends after delivery.

Trigger handling starts on the last approach, within two estimated train lengths
(at least 15 m). Place each station destination far enough AFTER its trigger
that the last trailer can reach it before the tractor stops at the waypoint.
There is deliberately no unchecked extension beyond the accepted route. External
loading instead stops the tractor at the chosen loading waypoint. Build a forward
continuation between both destinations; reversing or automatic dead-end U-turns
are not part of this milestone. Partial loads continue loading; a fully loaded
start heads directly to the unloading destination.

The same strategy plans each leg with the existing graph cache, vehicle-specific
curves, height resolution and local collision fallback. It does not restart the
helper between legs. Stopping releases only its own loading/discharge operation.
These operations remain singleplayer-only, like street driving itself. Existing
fieldwork and multiplayer modes are unchanged. Test actual native station and
cover behavior in game before relying on unattended repeat transport.

## Flexible junctions, step 1

GraphPathfinder still selects the road sequence using existing endpoint topology.
The street-only local planner tries the last/first waypoint pair, then pairs ordered
by total distance trimmed off the two road ends. Dubins transitions use the actual
vehicle turning radius; loops and excessive detours are rejected. Surface-aware
collision checks run incrementally before a pair is accepted, and the complete
course is validated again after the existing radius smoothing of road bends.

Each side is limited to 30 m, three turning radii and 45% of that section's length,
with at most 33 waypoint choices per side. The middle-section reserve prevents
adjacent transitions from consuming the same road section. Search updates allow
at most 12 candidate solves / 40 candidate collision checks. Failure remains a
safe stop; there is no global alternate-road search after a failed local junction.

Step 1 itself makes no new mid-segment connections, graph/save edits or traffic priorities;
trailer swept paths and length-aware swing-out maneuvers remain later work. The previous
road-height resolver and map-traffic filter remain in use. Debug logs identify the
selected exit/entry waypoint IDs and the distance trimmed at each side.

## Virtual junctions, step 2

CpStreetVirtualJunctions creates detached graph fragments when a physical road end
projects onto the interior of a different, transverse road within 30 m. It uses
spatial indexing, batches 16 physical ends per update, and caches height hints.
Only the nearest waypoint to each plausible projected crossing is considered.
The other road must be beyond the physical end (at most 2 m behind), the projected
crossing within 8 m of the candidate waypoint, and the tangents sufficiently
transverse (absolute dot product below 0.85). Different road decks are rejected
using optional saved heights or the street surface resolver.

Virtual endpoint/interior pairs are explicitly whitelisted; splitting a road does
not turn every new fragment boundary into a generally connectable road end.
Permissions and heights stay intact, same-road U-turns at artificial cuts are
rejected, and contiguous fragments are merged back to their source road before
local radius-aware transition planning. Neither editor data nor savegame graph
points, names, directions or IDs are modified. Unknown map junctions still need
in-game review; this is geometric inference, not authoritative map metadata.

## Street sensor profile and topology cache

Only the street strategy installs the optional ProximitySensor.streetHeightProvider
on its own forward/backward sensor packs. It interpolates the already validated
local course elevations for ray origins and endpoints, including ramps/bridges.
Stopping removes the provider. Other modes keep their terrain-based sensor rays.

Virtual connections are prepared lazily on the first job per network revision and
junction range. A transient cache on CpStreetNetwork retains the detached model,
whitelisted pairs, fragment source IDs and diagnostics only. It contains no vehicle,
surface resolver or collision result. Applying network changes invalidates it;
ordinary saving does not. Reloading starts with a cold cache. Every new job still
performs its radius-specific local transitions and native collision validation.

## Approximate consist curve allowance

CpStreetConsistEnvelope refreshes GIANTS AIDrivable attachment geometry once at
street-job start and reads attachmentsTrailerOffsetData in its native four-value
layout. The existing steering/implement radius remains the topology baseline.
Positive steady-circle losses max(0,L^2-h^2) are accumulated. The resulting
curve-size estimate guides the search span, speed and smooth offset lead-in/out.
The lateral correction below now determines the actual tractor path.
Zero-collision dollies are included. Empty or unavailable data preserves the base
radius; malformed/out-of-range links are omitted and counted in debug output.

This is deliberately a conservative approximation, not GIANTS' native planner,
not an articulated transient simulation and not a trailer collision proof. It can
overestimate separate attachment branches. Reverse maneuvering, steering axles,
rear overhang swing and exact lane corridors are not modeled. A failed enlarged
curve does not silently revert to a tighter tractor-only curve. Trailer geometry
is recalculated for each job and never stored in the network topology cache.

With vehicle pathfinder debug and Dev Helper enabled, magenta local inner-track
segments visualize the steady-circle cut-in estimate next to the accepted course.
They are not actual trailer positions or a collision-free corridor. The existing
native collision validation still covers the tractor/mounted-tool footprint.

## Outward course correction

Increasing a Dubins radius between fixed lane endpoints can move the arc further
inside the junction. For consists with positive estimated cut-in, first construct
a nominal route using the original vehicle radius. CpStreetCurveOffset then moves
the tractor curve outward by approximately sqrt((R_reference + reserve)^2 + loss)
minus R_reference. The reserve fades with curvature on gentle bends. Quintic
lead-in/out envelopes blend the lateral maneuver into adjacent route sections;
start and goal remain unchanged. Opposite bends blend instead of adding offsets.

The nominal candidate is not a driven pose and is not rejected for collisions;
the corrected complete course is radius-smoothed for legal tractor steering,
height-resolved and collision-validated before driving. A collision on the final
corrected path now triggers the bounded local fallback described below. No global
alternate-road search or global lateral-offset reduction is attempted. This remains an approximate offset method,
not full trailer swept-volume validation or a guarantee of lane availability.

Debug + Dev Helper: blue = unshifted nominal reference, cyan = accepted driven
course, magenta = estimated inner track computed from actual course curvature.
The reference height is resolved incrementally as well, preserving bridge levels.

## Bounded local fallback after a final collision

The selected street sequence and 50% factor remain fixed. On a final corrected-
course collision, CpStreetLocalFallback tries at most seven alternatives: shorter
lead-in, earlier return, earlier/later distribution of the swing, an earlier exit,
a later entry, and both waypoint changes. Timing changes affect the coherent bend
nearest the collision, not every road curve. Waypoint alternatives use the original
junction's selection as baseline. Source edge arrays are copied before fragment
merging so rebuilding a local plan cannot corrupt the selected street sequence.

Every resulting complete course is height-resolved and native collision-checked
again while the vehicle remains stopped. Valid candidates are compared by sampled
mean squared displacement from the failed original course; the least intrusive
checked candidate is selected. This is a bounded heuristic, not a global optimum.
No alternate street route is searched, no obstacle is ignored, and no global
reduction of the offset strength is used. Without an offset profile, only waypoint
alternatives apply. If all alternatives fail, the last actual collision snapshot
remains inspectable. Normal planning keeps its 30s budget; a collision fallback
has a 90s total budget, retaining an already fully checked valid solution if the
budget expires. Search/geometry work is spread over normal updates.

Logs identify attempted/valid/selected/exhausted local variants. There are no new
settings, translations, native helper agents or changes to other work modes.

Legacy saved mode 2 (once) migrates to transport mode 3 with one delivery per active cargo entry. Saved fill limits are preserved; new minimum settings default to 0%. Mode IDs 1/3/4 remain stable.
