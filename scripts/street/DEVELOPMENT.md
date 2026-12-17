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

## Vehicle-bound litre transport configuration

Street operation offers drive, unload only and transport. One trip limit controls
the complete transport job: zero is unlimited; a completed unloading counts once,
regardless of compartment count. Counts reset at helper start. Native destination
lists and compartment configuration share one private dialog draft. OK applies;
Back cancels. The compartment view pages three cards at a time without a fixed
three-cargo limit. Cards show actual vehicle names, fill-unit indices and capacities.

Each card filters materials through that specific unit's supported fill types.
Minimum and target litres use native fs25_dialogTextInput elements, digit filtering,
whole-number validation and capacity clamping. Minimum defaults to zero. A material
target must be positive and minimum cannot exceed target. NONE explicitly excludes
an empty unit. An unconfigured new unit blocks transport; excluded loaded units
are rejected. Same cargo in several units is allowed. Literal targets, including
full capacity, use litre comparisons with 0.01-litre numerical tolerance, not the
old percentage reserve. Actual flow can overshoot a threshold by one engine update.

Configuration binds to saved vehicle unique IDs, config filenames and fill indices.
Changing order keeps each vehicle's cargo. Replacing/adding a trailer does not
inherit the previous vehicle's settings. Consist/capacity changes while editing
require reopening the menu. Validation runs before each leg, and the active service
checks a consist/capacity signature. User-initiated cross-vehicle paste maps by
position but retains destination IDs, clamps litres and clears unsupported cargo.
The clipboard contains values only, never source vehicle references.

CpStreetLoadConfigurationParameter serializes a bounded versioned plain-text
representation into the existing currentValue STRING field and streams that same
representation. Material names remain stable across fill-type index changes.
Malformed data is treated as unconfigured. Old percentage parameters live only in
StreetLegacyImportSetup.xml for importing; they are not saved or streamed again.
Unambiguous old configurations with a shared trip limit convert to litres. Old
sequential multi-cargo setups or conflicting per-cargo limits require manual review.
No saved configuration is assigned to another vehicle merely because its name matches.

Station loading aims for the target; a source-exhausted compartment may pass once
its minimum is met. Every unfinished unit must actually have reached a source
before zero minimum can accept a partial load at the final waypoint. Monitoring
starts using both native AI-agent length and physical consist length so leading
trailers are not missed. External loading waits at the waypoint for each minimum;
zero minimum deliberately permits empty departure. Native GIANTS loading/discharge
APIs handle storage and transfer; no fill levels are written directly. Native cover
and discharge animations finish before departing. Stop releases own transfers only.

Place station destinations far enough AFTER the trigger for the last trailer to
reach it before the tractor stops. No unchecked extension beyond the planned route
or automatic reversing is added. Every leg retains graph caching, height resolution,
vehicle curves and collision fallback. Unload only snapshots all currently loaded
discharge compartments and needs no cargo selection. Ground unloading is not part
of this prototype. Street operations remain singleplayer-only.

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

The selected street sequence and 30% factor remain fixed. On a final corrected-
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

Legacy saved mode 2 (once) migrates to transport mode 3 with one complete trip. Saved fill limits convert to litres where unambiguous; new minimums default to 0 litres. Mode IDs 1/3/4 remain stable.

Current outward-offset tuning: below 30 degrees no offset, a smooth 30-to-60-degree
transition, and a 30% maximum at/above 60 degrees. This scales previous 50%-factor
displacements by 0.6, including the transition, while retaining the existing
vehicle turning-radius constraints and lead-in/out. The compartment dialog shows
only existing cards: 1 -> 1, 2 -> 2, 5 -> 3 plus 2 on the next horizontal page.

Transfer-position refinement: native fill-root to loading-trigger node on loading;
actual selected discharge node to the receiver's exact fill-root on unloading.
Only longitudinal positioning on the accepted route is added, capped at half the
body length (at most 6m), never past the destination. A 5s timeout or missing
geometry retains the previous stop. Lost source contact is not accepted as a zero-
minimum partial load. Native filling is discrete: the observed 12000/9000-litre
targets produced 12031/9023 litres, so exact litre delivery cannot be guaranteed
without changing native material transfer. No direct fill-level corrections occur.

Street InfoTexts are localOnly and have negative local IDs. They remain visible
through the existing info panel, but do not enter the unchanged 32-bit network
mask. Existing network flags retain their IDs. The network registration limit is
checked before calling bitShiftLeft, preventing startup errors from excess texts.

CpStreetUnloadTarget considers all trailer discharge nodes for the current fill
unit, respecting native side availability. Native trigger/activation overlaps can
identify a candidate even before the inactive node has dischargeObject populated.
Selecting a side uses setPreferedTipSide and waits 250ms for native updates; only
getCanDischargeToObject plus getAICanStartDischarge permits startAIDischarge.
Registered unloading receivers only: no ground or vehicle-to-vehicle discharge.
Uncommitted side probes restore the original when safe and still owned; a committed
native unload retains the chosen side, like the base-game AI. No shared native
function is patched. Debug includes trailer/node/side at start and remaining litres
on finish, plus a once-only diagnostic for each still-loaded unit at the destination.


## Road PPC speed profile
Road driving explicitly enables speed-dependent PPC lookahead (0.8 seconds,
capped at 12 m before cross-track correction). Temporary short previews and
reverse preserve existing handling. Other strategies do not enable this profile.
The PPC previews course curvature over braking distance and limits speed using
1.5 m/s² lateral acceleration and 1.5 m/s² nominal deceleration. These are initial
tuning values, not a physical guarantee for every vehicle/consist. The existing
vehicle/native speed limits and proximity stops still apply. The road vehicle
setting defaults to 30 km/h; destination/trigger positioning remains at 5 km/h.
The former fixed 15 km/h curve cap is removed. Geometric outward offset remains
30 percent, with unchanged 30–60 degree activation. Street mode remains SP only.


## Road speed curvature correction
The first speed profile took the minimum native waypoint radius. Short and
unequal segment lengths can produce spuriously tiny values at slight joins.
Road speed now estimates a circumcircle from polyline samples 3 m before/after
each point, using actual distances and independent of waypoint density. This
does not modify the steering path or its collision-checked geometry. Results
are cached for the immutable road course and invalidated by setCourse/profile.
The 1.5 m/s² speed tuning, lookahead and 30 percent geometric offset remain.
With pathfinder debug active, one speed diagnostic per two seconds distinguishes
road/approach/curve/service-goal/final caps, actual speed, spatial/raw radius,
limiting waypoint, distance ahead and steering lookahead. Radius -1 means no
curve imposed an additional cap. Final below service-goal indicates a sensor cap.


## Native ray-only outlet discovery
Street unloading now probes available closed tip sides even when none of the
inactive outlets reports trigger contact. The service holds the train while
the native side refresh runs (250 ms per side). Probing is limited to proximity
of a registered compatible unload trigger or the destination. Each available
side is tested once; unsuccessful cycles restore the original selection and
resume approach. Another approach cycle requires at least 2 m of movement;
stationary destination retries are limited to once per 3 seconds. Probing alone
never starts discharge: native object discharge permission and AI readiness
remain mandatory. Cleanup preserves later player selections and open trailers.
Only street service instantiates this selector. No PPC or translations changed.


## Tolerant direct road entry
With actual start coordinates, the street graph adapter projects onto directed
road lines within 3 m lateral distance, up to 60 degrees of heading difference.
Known waypoint heights reject another deck more than 3 m away. A per-search
directed suffix begins at that projection and retains the original segment
source ID. It replaces the artificial one-meter heading seed for these starts;
continuous source fragments can still merge normally in the junction planner.
Saved graph and virtual junction cache are untouched. No direct match retains
the previous start-seed approach. The job's entry gate also accepts proximity to
a directed line if the closest stored waypoint exceeds the ordinary entry range.
The PPC tracks the initial lateral error. Final road geometry validation and
driving proximity sensors remain enabled; this is not a new fully simulated
collision-free swept corridor for the lateral convergence of every trailer.


## Moving outlet discovery and named-target continuity
Supersedes the previous blind-probe hold: a closed trailer now checks sides at
the existing 5 km/h service approach speed without reporting a hold solely for
blind probing. Actual receiver contact still holds for native refresh/alignment,
and native discharge permission remains mandatory. Failed scans restore the
original side; successful native unloading supplies a first-choice side hint for
matching configFileName trailers within this service. Hints never override native
availability or permission. Stationary destination waits remain intentional.

Named targets split a saved physical road into different source sections. The
graph adapter now retains degree-two topology metadata in rolled-up street edges.
The local junction planner joins sections at the exact same saved point when
there are exactly two physical neighbours and no near-reversal (150 degrees).
Coincident coordinates alone, real branching intersections and reversals do not
qualify. This allows ordinary road radius smoothing and final collision validation
to operate across a named target rather than solving a tiny artificial junction.
Saved graph, targets, cache, PPC profiles and translations are unchanged.
