--[[
This file is part of Courseplay (https://github.com/Courseplay/Courseplay_FS25)
Copyright (C) 2026 Courseplay Dev Team

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <http://www.gnu.org/licenses/>.
]]

--- All tuning constants of the rock picker job, in one table.
---
--- NONE of these values has an external source. They are design choices of the rock picker
--- and are listed in the PR as such. Engine values (capacity, fill type heap angle, discharge speed, work width,
--- turning radius, rig geometry) are never kept here: they are read from the vehicle and the
--- game at run time.
---@class RockPickerConstants
RockPickerConstants = {
    --- Heaps go next to the field: their near edge at least this far outside the boundary, m (design choice: at
    --- least 2 m).
    DUMP_OUTSIDE_CLEARANCE = 2,
    --- Stones spread further than the computed heap radius: added to it for the distance of an outside dump point,
    --- m. In a test run (six heaps of the Degelman) the farthest stone lay 3.2 m from the point with
    --- a computed radius of 2.0 m.
    HEAP_SPREAD_ALLOWANCE = 1.5,
    --- Dump line distance inside the field edge, m. Used only where no point next to the field passes.
    DUMP_RING_INSET = 8,
    --- End a pass at once when the free capacity is at or below this share of the capacity.
    FULL_FREE_SHARE = 0.01,
    --- Before a lane: shorten it when at least this share is free, else dump first.
    SHORTEN_MIN_FREE_SHARE = 0.10,
    --- No-progress time at a dump point, ms of accumulated update dt.
    NO_PROGRESS_MS = 5000,
    --- Longest wait for the tip animation to open or close, ms of accumulated update dt.
    --- Bounds the two tip state waits of the dump (an engine animation that never finishes).
    TIP_STATE_TIMEOUT_MS = 30000,
    --- Dumps in a row that discharge nothing (the tip does not open, the engine refuses the ground) before the
    --- job stops full. Without it every point of every dump line is tried, each with a pathfinder run.
    MAX_EMPTY_DUMPS_IN_ROW = 3,
    --- Minimum lead-in length before the first stone, m.
    MIN_LEAD_IN = 4,
    --- The rig may leave the field to turn and to reach a lane, never to pick (design choice: driving off the
    --- side of the field is fine when there are no obstructions): up to OUTSIDE_FIELD_MARGIN
    --- beyond the boundary, where the ground is the farm's own land, no other field, no water and no steeper than
    --- OUTSIDE_MAX_SLOPE; trees, fences, buildings and vehicles there are found by the physics checks
    --- (isSweepClear, the pathfinder's collision check). The margin is a
    --- conservative cap; no source for any of these values.
    ALLOW_OUTSIDE_FIELD = true,
    --- m. 11: after a dump DUMP_OUTSIDE_CLEARANCE out of the field the offset picker swings out to 9.9 m on the U-turn
    --- back (the Degelman, computed by G.getUTurnExtents in testHeapsGoNextToTheFieldFirst's set up); it was 8.
    OUTSIDE_FIELD_MARGIN = 11,
    --- m between the checked points of a rig box edge outside the field
    OUTSIDE_SAMPLE_SPACING = 1,
    --- rise over run between terrain points OUTSIDE_SLOPE_BASE apart (0.25: 14 degrees)
    OUTSIDE_MAX_SLOPE = 0.25,
    --- m
    OUTSIDE_SLOPE_BASE = 2,
    --- m, the ground check is cached on squares of this size (terrain, land and fields do not change in a job)
    OUTSIDE_GROUND_CELL = 1,
    --- m beyond the checked ground cell that must be free of objects (trees, buildings, fences, static objects,
    --- vehicles, placeables: the pathfinder's own collision flags, CpUtil.getDefaultCollisionFlags). The rig box edges
    --- are checked every OUTSIDE_SAMPLE_SPACING; half a cell plus this covers the box between two samples and up to
    --- 1.5 m inside its edges, so all of a box up to 3 m wide. A wider one (unfolded rakes, 5.5 m) has its middle
    --- covered by its front and back edges as they pass over the ground, not at a single standing pose. In a test run
    --- the test's 0.3 m probe touched an object 1.2 to 1.8 m outside the field under the rig while the ground check said clear.
    --- No source for the value.
    OUTSIDE_OBJECT_CLEARANCE = 1,
    --- ms a ground check result is kept: vehicles move, the ground is read again after this; no source
    OUTSIDE_GROUND_CACHE_MS = 30000,
    --- m; a cell out of reach is reported as blocked by an object next to the field when such an object was found
    --- this close to it: a U-turn of the 8 m turning radius with the picker about 4 m to the side reaches about
    --- 12 m from the work area. For the report only, it changes no plan. No source.
    OBJECT_REPORT_REACH = 12,
    --- the most objects next to the field kept for the report (each found ground cell once)
    OBJECT_REPORT_MAX = 500,
    --- Lead-in = this factor x the hitch to axle distance of the picker.
    LEAD_IN_HITCH_FACTOR = 2.5,
    --- Lower the picker this far before the first stone cell, m, on top of the distance the rig drives while
    --- the picker lowers (getLoweringDistance).
    LOWER_BEFORE_FIRST_CELL = 1,
    --- s; the lowering time of a picker with no fold-middle animation to read it from. The Degelman rockPicker.xml
    --- (FS25_degelmanPack): foldMiddleAnimTime 0.3125 of the 3.2 s "folding" animation is 1.0 s (its stoneCatcher
    --- part runs from 0 to 1 s); the strategy reads the same figure from the picker (getPickerLoweringTime).
    DEFAULT_LOWERING_TIME = 1.0,
    --- s added to the lowering time: the ground reference node check, physics and the network. No source; a design
    --- value.
    LOWERING_TIME_MARGIN = 0.5,
    --- Less than this on the ground in a checked box is spillage, not a heap, l. No source.
    HEAP_MIN_LITRES = 50,
    --- m; the ground squares of a path search's goods heap check. No source.
    HEAP_CHECK_CELL = 2,
    --- the most squares of the heap under the start of a search that are let through. No source.
    HEAP_CHECK_MAX_CELLS = 200,
    --- Approaches to a lane blocked before the picker was lowered, after which its cells are left over. Counted
    --- apart from failed passes, as someone crossing is not one. Below MAX_BLOCKS_IN_ROW, so one shut way alone
    --- gives up its lane first; MAX_BLOCKS_IN_ROW blocks with no lane completed still stop the job. No source.
    BLACKLIST_BLOCKED_APPROACHES = 2,
    --- Completed passes after which a cell that still holds stones is blacklisted.
    BLACKLIST_PASSES = 2,
    --- Lane spacing = work width minus this, m.
    LANE_SPACING_REDUCTION = 0.2,
    --- A cell is a target when more than this share of its area holds pickable stones. 0: any pickable stone
    --- pixel (real fields have scattered stones; in a test run field 42 was cultivated
    --- to 138 m2 of stone on 9960 m2, 1.4 percent, and the old 0.2 left 0 lanes).
    OCCUPIED_SHARE = 0,
    --- Pathfinder failures in a row before a rescan, and again after it.
    MAX_PATH_FAILURES_IN_ROW = 3,
    --- Proximity blocks in a row without a completed lane before the job stops.
    MAX_BLOCKS_IN_ROW = 3,
    --- A block counts at most once in this time, ms of accumulated update dt. The ProximityController reports a
    --- blocking vehicle on every update once it has blocked for 7 s (ProximityController.lua:193-203), so
    --- without this one parked vehicle used up MAX_BLOCKS_IN_ROW in three updates. Same 7 s as there.
    BLOCK_COOLDOWN_MS = 7000,
    --- A lane is split where it crosses more than this many empty cells.
    MAX_EMPTY_CELLS_IN_LANE = 2,
    --- Below this ratio of the two patch axes, the lane heading follows the field's longest edge.
    MIN_AXIS_RATIO = 1.5,
    --- Heading retry step for a single lane patch, degrees.
    HEADING_RETRY_STEP_DEG = 45,
    --- Extra distance in the dump spacing and heap clearance, m.
    HEAP_BUFFER = 1,
    --- Lateral margin of the exit turn past a heap, m.
    EXIT_LATERAL_BUFFER = 0.5,
    --- Buffer around the rig boxes for the geometry and collision checks, m.
    RIG_BOX_BUFFER = 0.5,
    --- Land access sample step along the used part of a dump line, m.
    LAND_CHECK_STEP = 2,
    --- Cells scanned in one update loop (time slicing).
    SCAN_CELLS_PER_UPDATE = 200,
    --- Planner work units (lanes fitted) in one update loop.
    PLAN_LANES_PER_UPDATE = 20,
    --- Collision sweep step along a lane, its lead-in and its exit, m.
    SWEEP_STEP = 2,
    --- A boundary vertex further than this from the chord ends a straight section, m.
    STRAIGHT_SECTION_TOLERANCE = 0.5,
    --- A turn of more than this at a section junction counts as a field corner, degrees.
    CORNER_ANGLE_DEG = 30,
    --- Shortest dump line that is considered, m.
    MIN_DUMP_LINE_LENGTH = 10,
    --- Step used to place the first dump point of a line, m.
    DUMP_POINT_STEP = 1,
    --- Forward move when the pathfinder finds an obstacle at start, m.
    START_FORWARD_MOVE = 6,
    --- Dump candidates validated per update loop (lazy validation).
    DUMP_CANDIDATES_PER_UPDATE = 4,
    --- Geometry checks of dump points per update at most, shared by all candidates of the update; no source.
    DUMP_SEARCH_POINTS_PER_UPDATE = 5,
    --- Cheap checks of the dump search (a ring point, a heap probe) that count as one geometry check; no source.
    DUMP_SEARCH_CHEAP_CHECKS_PER_POINT = 10,
    --- Rows of dump points per dump line, the first row on the inset ring (the spacing needs a finite number).
    MAX_DUMP_ROWS = 3,
    --- Longest wait for the picker to unfold and turn on, and to fold at the end, ms of update time.
    PREPARE_TIMEOUT_MS = 60000,
    --- Longest wait for the field boundary detection, ms of update time. The detection runs over several
    --- update loops (FieldBoundaryDetector); this only bounds a detection that never ends.
    FIELD_BOUNDARY_TIMEOUT_MS = 60000,
    --- A field boundary detection that is not running and gave no boundary is given this long before the job
    --- stops, ms of update time (it ended without a polygon, for instance with the start position off the field).
    FIELD_BOUNDARY_GRACE_MS = 1000,
    --- A node articulation (tractor heading minus picker heading) larger than this is not a real picker heading
    --- (the pathfinder's goal nodes carry 0): the rig is checked straight then, degrees.
    MAX_TRUSTED_ARTICULATION_DEG = 75,
    --- A cell belongs to a lane when the lane's work width covers at least this share of its width.
    MIN_CELL_COVER_SHARE = 0.1,
    --- A cell counts as covered by the plan when the lanes cover at least this share of it (summed).
    CELL_COVERED_SHARE = 0.95,
    --- Sample step when looking for an existing STONE heap along a dump line, m.
    HEAP_PROBE_STEP = 2,
    --- Scattered stones. Patches of at most this many cells are planned as scatter: stone clusters
    --- picked one by one (CLUSTER_RADIUS) instead of a lane set per patch.
    SCATTER_PATCH_MAX_CELLS = 4,
    --- A patch of more cells is a rock field with its own lane set only when its cells hold stones on at least
    --- this share of their area on average; thinner patches are scatter (in a test run: 330 lanes for 726 thin
    --- cells when every cluster of more than 4 cells had its own lanes).
    DENSE_PATCH_MIN_SHARE = 0.5,
    --- Scattered stones are picked cluster by cluster (a tractor drives around to different rocks, not
    --- along straight lines across the field; in a test run 27 of 33 logged goal headings were 0 or -180):
    --- a cluster grows from a seed cell over scatter cells at most CLUSTER_LINK_DISTANCE from one of its cells, up to
    --- CLUSTER_RADIUS from the seed (centre to centre), m; cells one sweep can not hold go back to form clusters of
    --- their own. No source: a few cell widths.
    CLUSTER_LINK_DISTANCE = 6,
    CLUSTER_RADIUS = 12,
    --- Headings tried for the sweep through a cluster (evenly spaced, from east). No source.
    CLUSTER_HEADINGS = 16,
    --- Sweeps of a cluster whose exact approach (a manoeuvre without a search) is tried in one lane choice, the
    --- cheapest by the cheap cost first. No source.
    CLUSTER_EXACT_SWEEPS = 3,
    --- Sub-squares per side of a scanned cell for the stone footprint (RockPickerScanner:getFootprint). With 2 a
    --- stone in one sub-square is 1 m across for a 1.97 m work width: a sweep at any heading covers it.
    FOOTPRINT_SUBCELLS = 2,
    --- The stone clusters left for the HUD are counted again at most this often, ms (real time). No source.
    STATUS_CLUSTER_COUNT_MS = 2000,
    --- A cluster sweep is planned only when the rig, driving straight, fits this many turning radii behind its
    --- lead-in start: it can arrive there from inside the field. In a test run every failed search on
    --- field 42 went to a goal at a field end facing back into the field (x -7.7 to -13.7 heading -180 by the east
    --- edge, -252 heading 0 by the west edge), reachable only by turning in its last few metres. No source for the
    --- factor: one turning radius is the shortest arc that ends in the goal heading.
    SWEEP_APPROACH_ROOM_RADII = 1,
    --- A cluster sweep with no room for a U-turn at its end (toward a field end of a narrow field: on field 42, 39 m
    --- wide, no forward sweep fits a stone 6 to 10 m from a long edge and 15 m from an end) is planned when the rig
    --- has a reverser node and a U-turn fits after reversing straight back along its own track this far, m. The
    --- picker is raised first (the reverse guard). No source; the first MAX_REVERSE_SEGMENT.
    REVERSE_OUT_LENGTH = 12,
    --- A search failed where the rig can not turn back (no U-turn fits to either side): the rig backs straight out,
    --- the picker raised, to the first pose up to BACK_OUT_MAX_LENGTH back, in BACK_OUT_STEP steps, where a U-turn
    --- fits, and the lanes are searched again from there (in a test run on field 42: 492 cells given up 13 m from the
    --- west end). At most MAX_BACK_OUTS_IN_ROW without a lane driven in between. No source; design values.
    BACK_OUT_STEP = 2,
    BACK_OUT_MAX_LENGTH = 30,
    MAX_BACK_OUTS_IN_ROW = 2,
    --- Added to the cheap cost of such a sweep, so the choice takes it only when no other sweep is near, m. No source.
    REVERSE_OUT_PENALTY = 30,
    --- Lanes whose exact approach length (Dubins) is computed when the next lane is chosen; the others are
    --- ranked by the cheap cost only (straight distance + turning radius x heading change), so a choice costs
    --- O(lanes) cheap and this many Dubins solutions.
    LANE_CANDIDATES = 6,
    --- Failed tries (no path, or the sweep blocked) of a lane's cells before they are left over (from a test run):
    --- one from each end.
    MAX_TRIES_PER_CELL = 2,
    --- The same for a stone cluster, whose sweeps of other headings each start from another goal (a failed search
    --- or a blocked sweep marks its heading): the first priority is that every reachable stone is picked.
    --- No source; still a bound on the searches per cluster.
    MAX_TRIES_PER_CLUSTER = 4,
    --- Failed lane searches in a row (no lane reached in between) after which the rest of the field counts as out
    --- of reach and the job finishes with the leftover report. About 8 s of searches at 2000 iterations.
    MAX_FAILED_SEARCHES_IN_ROW = 20,
    --- Iteration budget of one pathfinder search to a lane. The FS25 pathfinder is time sliced:
    --- HybridAStarWithAStarInTheMiddle runs 100 iterations (or 20 ms) per update and the rig waits meanwhile
    --- (PathfinderUtil.lua:428-431, HybridAStar.lua:630-637, PathfinderController.lua:127-135). In a test run the
    --- failed searches with the default 40000 iterations (HybridAStar.lua:491) took 11.0 to 13.3 s, 400 updates
    --- at 30 to 36 frames a second. 2000 iterations end a failed phase after about 20 updates, 0.7 s at 30 fps;
    --- a search has up to three phases with this budget each. No in-game source yet for the iterations a lane
    --- approach that succeeds needs: the scatter runs log the search durations (job log line).
    PATH_MAX_ITERATIONS = 2000,
    --- The same for the long paths (to a dump line, to the finish position): they cross the field, the budget is
    --- larger, about 2.7 s per failed phase at 30 fps.
    PATH_MAX_ITERATIONS_LONG = 8000,
    --- A lane approach whose goal is farther than this gets PATH_MAX_ITERATIONS_LONG, m (in a test run on field 42:
    --- a 226 m search to a 41 cell lane failed at 2000 iterations; HybridAStarWithAStarInTheMiddle runs its A*
    --- middle part and both hybrid ends with the same budget, PathfinderUtil.lua:450).
    PATH_LONG_SEARCH_DISTANCE = 50,
    --- A rig with a larger turning radius, m, gets the long budget for every search: it needs a long loop even to a
    --- near goal. In a test run the Degelman rockKing (15 m) failed 4 of 8 forward lane searches, to goals 8 to 11 m
    --- away, at 2000 iterations; that the budget was the cause is not shown. The Degelman rockPicker turns 8 m. No
    --- source for the value.
    PATH_SHORT_SEARCH_MAX_RADIUS = 10,
    --- Forward only manoeuvres tried before a search (in a test run 31 of 33 searches failed, nearly all to a goal
    --- 6 to 11 m away with the heading reversed, next to the field edge): Dubins paths of every word, direct and
    --- through a via pose (a U-turn to either side, after a straight of 0, 8 or 16 m; a goal pulled back by 10 or
    --- 20 m), checked in order of length, at most this many with the node check.
    MANEUVER_MAX_CHECKS = 40,
    --- Candidates longer than this times the straight distance plus 6 turning radii are not checked.
    MANEUVER_MAX_STRETCH = 3,
    --- Manoeuvre checks for one lane choice over all its candidates (the exact cost of a candidate is the length of
    --- its manoeuvre, LANE_CANDIDATES lanes at most), and for one candidate (all its sweeps and lead-ins): with one
    --- budget for all, the near cluster sweeps that need a search used it up and the open lane beyond was never
    --- checked (testLaneChoiceAvoidsApproachesThatNeedAReversal). No in-game timing yet: no source.
    MANEUVER_CHECKS_PER_CHOICE = 160,
    MANEUVER_CHECKS_PER_CANDIDATE = 40,
    --- Added to the Dubins length of a candidate lane that has no clear manoeuvre (it needs a search), m: a lane
    --- reached by a clear manoeuvre up to this much longer is chosen first. No source; a design value.
    NO_MANEUVER_PENALTY = 150,
    --- Lead-ins tried for an approach, as shares of the full lead-in (1 first), never shorter than MIN_LEAD_IN. A shorter one is used when the
    --- trailer model puts the work-area centre within PICKER_ALIGN_LATERAL of the lane line and the picker within
    --- PICKER_ALIGN_DEG of the lane heading at the first cell: the full straight is not needed when the
    --- manoeuvre already lines up the picker (design choice: line up the implement with the next rock).
    LEAD_IN_SHARES = { 1, 0.5, 0.25 },
    --- m; a cell is 2 m wide and the work area 1.97 m (Rig: log line), so 0.3 m leaves most of the cell covered.
    PICKER_ALIGN_LATERAL = 0.3,
    --- m kept free on each side of the stones of a cluster sweep for the steering error (without it
    --- a sweep used the whole 1.97 m): the same as PICKER_ALIGN_LATERAL, the lateral error the short lead-in
    --- accepts at the first cell. A cluster that fits only without it is split; a single cell whose stones need
    --- the whole width keeps it.
    SWEEP_STEER_MARGIN = 0.3,
    --- m: the longest forward-only approach from a lane end to the next lane on which the picker stays lowered (in a
    --- test run the job made 73 passes of about 4 s each, every one with a raise and a lowering).
    --- The engine picks while lowered and moving forward, in curves too (WorkArea:getIsWorkAreaActive). No source
    --- for the value: about two such passes at the picking speed. 0 turns it off.
    KEEP_LOWERED_MAX_HOP = 15,
    --- m: a lane ends this far past the far edge of its last cell, and the picker is raised there. The engine stops
    --- picking at once when the raise starts (Foldable:getIsLowered is false while it moves up, Foldable.lua
    --- 1105-1108), so there is no raise lag to add for the picking; the margin is for the work strip (0.37 m deep,
    --- rockPicker.i3d), the end waypoint counted as passed before the rig is on it, and the trailer model error.
    --- It was 0.5 m before; design choice: raise once the rig is well clear of the work
    --- area. No source for the value.
    LANE_END_PAST_LAST_CELL = 1.5,
    --- The pick cycle (design choice: lower the machine while stationary, then move forward through the work
    --- area to pick up rocks and then raise once well clear of the work area; a test run had 14 passes
    --- whose work area was active 0.4 to 1.8 m after the first stone cell). The rig stops at the lead-in point,
    --- lowers, and moves on only when RockPickerController:isWorkAreaReady holds.
    --- m: the lowering starts when the tractor is this close before the lead-in point; no source.
    LOWER_STOP_TOLERANCE = 0.5,
    --- ms real time (g_time) to wait for the ready work area; then the picker is raised and lowered once more, and
    --- after a second wait the lane is given up for now (a failed pass, BLACKLIST_PASSES). The Degelman lowers in
    --- 1.0 s (rockPicker.xml fold animation); no source for 5 times that.
    STATIONARY_LOWER_TIMEOUT_MS = 5000,
    --- km/h at most while the picker rises after a pass, until it is up (RockPickerController:isRaised), so a lowered
    --- picker is never swung through a turn; no source.
    RAISE_CRAWL_SPEED = 2,
    --- ms real time at most for that crawl; no source (the raise takes about 1 s on the Degelman).
    RAISE_WAIT_MAX_MS = 4000,
    --- A reverse move waits for the raised picker twice (RAISE_WAIT_MAX_MS each, the raise repeated in between) and
    --- is then dropped. Dropped moves in a row before the job stops; no source.
    MAX_RAISE_FAILURES_IN_ROW = 3,
    --- degrees: a lowered approach (KEEP_LOWERED_MAX_HOP) only on the same line, every point within this of the
    --- lane heading; no source.
    KEEP_LOWERED_MAX_HEADING_CHANGE = 5,
    --- The job's "Rocks to pick" values (RockPickerJobParameterSetup.xml rockSize). The stone layer has three
    --- sizes: value minValue (2) small, 3 medium, 4 big (FieldStateDialog.lua:96 "Small", "Medium", "Big" for stone
    --- levels 1 to 3, level = value - maskValue, StoneSystem.lua:162-172). A roller presses only the small ones
    --- into the ground: it subtracts 1 where the value equals minValue (FSDensityMapUtil.lua:292-313 and :383-448),
    --- the others stay. LARGE: the stones a roller leaves, values above minValue.
    ROCK_SIZE_ALL = 1,
    ROCK_SIZE_LARGE = 2,
    --- m: the lowered work strip on such an approach stays this far inside the field (the
    --- trailer model of the picker in the curve, its error); no source.
    KEEP_LOWERED_BUFFER = 0.5,
    --- ms: the picker is raised when the next pass has not started this long after the lane end (a bound on the
    --- lowered approach, whatever holds it); no source, about three times a 15 m approach at the picking speed.
    KEEP_LOWERED_MAX_MS = 20000,
    --- degrees
    PICKER_ALIGN_DEG = 4,
    --- Fallback search that may reverse, in transit only (picker raised, tip closed), when the forward search
    --- failed. The Degelman rockPicker.xml has allowTurnBackward false (no reversing in field-work turns) but also
    --- a toolReverserDirectionNode (aiReverserNode), the node Courseplay's AIReverseDriver steers a trailed tool
    --- by. Courseplay's own strategies turn reverse pathfinding off with a towed tool
    --- (AIDriveStrategyCourse.lua:134); this fallback is the only reverse search with one.
    ALLOW_REVERSE_FALLBACK = true,
    --- Longest reverse segment of a fallback path, m; a longer one is a failed search. No source: 12 m rejected
    --- 21 reverse paths in one test run and 22 in another (every one found), 25 m is a design value that a
    --- straight reverse of the Degelman rig (hitch to axle 3.9 m) still keeps in line; not measured in game.
    MAX_REVERSE_SEGMENT = 25,
    --- The last forward part of a fallback path before the goal, at least this many rig lengths: the picker lines
    --- up again before the lead-in. No source.
    MIN_FORWARD_AFTER_REVERSE_RIG_LENGTHS = 1,
    --- Reverse speed of the fallback, km/h. No source.
    REVERSE_SPEED = 4,
    --- Job parameter defaults (RockPickerJobParameterSetup.xml) when the job has none, km/h. Picking 8: no source,
    --- Courseplay's turn speed default (VehicleSettingsSetup.xml:173). Field transit 12: no source. Design
    --- choice: 20 km/h is fast for picking up rocks (in a test run the job drove at the field
    --- speed, default 20, and on the passes at the field work speed, default 25).
    DEFAULT_PICKING_SPEED = 8,
    DEFAULT_FIELD_TRANSIT_SPEED = 12,
    --- The last part of a long approach to a lane, along the path to the lead-in start, is driven at the picking
    --- speed, m. No source.
    PICKING_SPEED_APPROACH_DISTANCE = 20,
    --- An approach to a lane at most this long (path to the lead-in start) is a short manoeuvre between stones and
    --- driven at the picking speed all the way, m. No source; about a U-turn with an 8 m radius plus its straights.
    SHORT_MANEUVER_LENGTH = 60,
    --- A lane end can be left by a U-turn after driving straight on this far, m (0 is the U-turn at once). In a test run the
    --- dense square left 89 m2 "blocked" with one picker: a heap or the field edge to one side of the
    --- lane end blocks the U-turn at once, not one a few metres on.
    EXIT_STRAIGHTS = { 0, 8, 16 },
    --- Lanes ahead whose approach is prepared while a pass is driven: 1, the next lane; 0 turns it
    --- off. A second level is not built: a prepared approach is discarded by any covered cell, heap or dump trip,
    --- the one after it twice as often.
    LOOKAHEAD_LANES = 1,
    --- A prepared approach is used only when the rig starts within this of the pose it was planned from, m.
    PREPARED_POSE_TOLERANCE = 1.5,
    --- and within this heading difference, degrees.
    PREPARED_HEADING_TOLERANCE_DEG = 10,
    --- Ground check results next to the field older than OUTSIDE_GROUND_CACHE_MS are removed from the cache at most
    --- this often, ms (real time). No source; it bounds the cache to the cells checked in about this long.
    OUTSIDE_GROUND_PRUNE_MS = 30000,
    --- m the planned rig outline is grown by for the ground and object check next to the field (not in the field):
    --- seen in a U-turn in a test run: the real picker 12 degrees less behind the turn than the trailer model, about 1.2 m
    --- at its corners. No source for the value; it covers that one measured gap.
    OUTSIDE_PLAN_MARGIN = 1.5,
}
--- A design bound, asserted by a test (testLaneSelectionIsSpreadOverUpdates), not a cap the code applies at run
--- time: the most path checks (makeCheckedCourse: the node check on every point and the obstacle sweep) one update
--- should run. Lane selection makes one lane choice per update (MANEUVER_CHECKS_PER_CHOICE manoeuvre checks, plus
--- the direct course of each candidate and its cluster sweeps), then the approach to the chosen lane (one direct
--- course and MANEUVER_MAX_CHECKS manoeuvres). Derived from those values, no source of its own.
RockPickerConstants.PATH_CHECKS_PER_UPDATE = RockPickerConstants.MANEUVER_CHECKS_PER_CHOICE +
        RockPickerConstants.LANE_CANDIDATES * RockPickerConstants.CLUSTER_EXACT_SWEEPS +
        RockPickerConstants.MANEUVER_MAX_CHECKS + 1
