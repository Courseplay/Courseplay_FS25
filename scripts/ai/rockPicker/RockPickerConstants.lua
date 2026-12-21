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
--- spec (feat-courseplay-rock-picker v2 with the review 2 edits E1..E14) and are listed in the
--- PR as such. Engine values (capacity, fill type heap angle, discharge speed, work width,
--- turning radius, rig geometry) are never kept here: they are read from the vehicle and the
--- game at run time.
---@class RockPickerConstants
RockPickerConstants = {
    --- Dump line distance from the field edge, m (spec F14).
    DUMP_RING_INSET = 8,
    --- End a pass at once when the free capacity is at or below this share of the capacity (D10).
    FULL_FREE_SHARE = 0.01,
    --- Before a lane: shorten it when at least this share is free, else dump first (E7).
    SHORTEN_MIN_FREE_SHARE = 0.10,
    --- No-progress time at a dump point, ms of accumulated update dt (E8).
    NO_PROGRESS_MS = 5000,
    --- Longest wait for the tip animation to open or close, ms of accumulated update dt.
    --- Bounds the two tip state waits of E8 (an engine animation that never finishes).
    TIP_STATE_TIMEOUT_MS = 30000,
    --- Longest wait for a dump site that another picker uses, ms of accumulated update dt (E5).
    DUMP_SITE_WAIT_MS = 60000,
    --- Waits of DUMP_SITE_WAIT_MS for one dump before the job stops full. A wait that runs out skips the line
    --- for this dump only, it is not given up for the job.
    DUMP_SITE_MAX_WAITS = 5,
    --- Dumps in a row that discharge nothing (the tip does not open, the engine refuses the ground) before the
    --- job stops full. Without it every point of every dump line is tried, each with a pathfinder run.
    MAX_EMPTY_DUMPS_IN_ROW = 3,
    --- Minimum lead-in length before the first stone, m (C8, E6).
    MIN_LEAD_IN = 4,
    --- Lead-in = this factor x the hitch to axle distance of the picker (E6).
    LEAD_IN_HITCH_FACTOR = 2.5,
    --- Lower the picker this far before the first stone cell, m (F18).
    LOWER_BEFORE_FIRST_CELL = 1,
    --- Completed passes after which a cell that still holds stones is blacklisted (D10).
    BLACKLIST_PASSES = 2,
    --- Lane spacing = work width minus this, m (E6).
    LANE_SPACING_REDUCTION = 0.2,
    --- A cell counts as occupied only while more than this share of its area holds stones (E6).
    OCCUPIED_SHARE = 0.2,
    --- Pathfinder failures in a row before a rescan, and again after it (E5).
    MAX_PATH_FAILURES_IN_ROW = 3,
    --- Proximity blocks in a row without a completed lane before the job stops (E5).
    MAX_BLOCKS_IN_ROW = 3,
    --- A block counts at most once in this time, ms of accumulated update dt. The ProximityController reports a
    --- blocking vehicle on every update once it has blocked for 7 s (ProximityController.lua:193-203), so
    --- without this one parked vehicle used up MAX_BLOCKS_IN_ROW in three updates. Same 7 s as there.
    BLOCK_COOLDOWN_MS = 7000,
    --- A lane is split where it crosses more than this many empty cells (E3).
    MAX_EMPTY_CELLS_IN_LANE = 2,
    --- Below this ratio of the two patch axes, the lane heading follows the field's longest edge (E3).
    MIN_AXIS_RATIO = 1.5,
    --- Heading retry step for a single lane patch, degrees (C7, E3).
    HEADING_RETRY_STEP_DEG = 45,
    --- Extra distance in the dump spacing and heap clearance, m (E2, E9).
    HEAP_BUFFER = 1,
    --- Lateral margin of the exit turn past a heap, m (review 2, N2).
    EXIT_LATERAL_BUFFER = 0.5,
    --- Buffer around the rig boxes for the geometry and collision checks, m.
    RIG_BOX_BUFFER = 0.5,
    --- Land access sample step along the used part of a dump line, m (E14).
    LAND_CHECK_STEP = 2,
    --- Cells scanned in one update loop (time slicing, B5).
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
    --- Forward move when the pathfinder finds an obstacle at start, m (E12).
    START_FORWARD_MOVE = 6,
    --- Dump candidates validated per update loop (lazy validation, F15).
    DUMP_CANDIDATES_PER_UPDATE = 4,
    --- Rows of dump points per dump line, the first row on the inset ring (E2 needs a finite number for E9).
    MAX_DUMP_ROWS = 3,
    --- Longest wait for the picker to unfold and turn on, and to fold at the end, ms of update time.
    PREPARE_TIMEOUT_MS = 60000,
    --- Longest wait for the field boundary detection, ms of update time. The detection runs over several
    --- update loops (FieldBoundaryDetector); this only bounds a detection that never ends.
    FIELD_BOUNDARY_TIMEOUT_MS = 60000,
    --- A field boundary detection that is not running and gave no boundary is given this long before the job
    --- stops, ms of update time (it ended without a polygon, for instance with the start position off the field).
    FIELD_BOUNDARY_GRACE_MS = 1000,
    --- The path to a lane, to a dump point and to the finish position keeps the rig boxes in the field and off
    --- the job's own heaps (pathfinder node validator). A heap counts as a disc of the heap radius plus this, m.
    PATH_HEAP_CLEARANCE = 0.5,
    --- A node articulation (tractor heading minus picker heading) larger than this is not a real picker heading
    --- (the pathfinder's goal nodes carry 0): the rig is checked straight then, degrees.
    MAX_TRUSTED_ARTICULATION_DEG = 75,
    --- A cell belongs to a lane when the lane's work width covers at least this share of its width.
    MIN_CELL_COVER_SHARE = 0.1,
    --- A cell counts as covered by the plan when the lanes cover at least this share of it (summed).
    CELL_COVERED_SHARE = 0.95,
    --- Sample step when looking for an existing STONE heap along a dump line, m (F15).
    HEAP_PROBE_STEP = 2,
}
