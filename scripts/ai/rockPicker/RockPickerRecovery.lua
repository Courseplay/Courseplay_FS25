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

--- Pure retry budget of the rock picker job (spec E5, E12). No engine calls.
---
--- Pathfinder failure: another lane, at most 3 failures in a row, then one rescan, then at most 3 more, then
--- stop with the no-path message. A completed lane resets the budget.
--- Proximity block: raise, mark the rest of the lane not covered, plan another lane. After 3 blocks in a row
--- without a completed lane, stop with the blocked message.
---@class RockPickerRecovery
RockPickerRecovery = CpObject()

RockPickerRecovery.TRY_ANOTHER_LANE = 'TRY_ANOTHER_LANE'
RockPickerRecovery.RESCAN = 'RESCAN'
RockPickerRecovery.STOP = 'STOP'

function RockPickerRecovery:init()
    self.pathFailuresInRow = 0
    self.rescanDone = false
    self.blocksInRow = 0
end

--- A pathfinder run failed.
---@return string TRY_ANOTHER_LANE, RESCAN or STOP
function RockPickerRecovery:onPathfinderFailed()
    self.pathFailuresInRow = self.pathFailuresInRow + 1
    if self.pathFailuresInRow < RockPickerConstants.MAX_PATH_FAILURES_IN_ROW then
        return RockPickerRecovery.TRY_ANOTHER_LANE
    end
    if not self.rescanDone then
        self.rescanDone = true
        self.pathFailuresInRow = 0
        return RockPickerRecovery.RESCAN
    end
    return RockPickerRecovery.STOP
end

--- The proximity controller reported a blocking vehicle or object.
---@return string TRY_ANOTHER_LANE or STOP
function RockPickerRecovery:onBlocked()
    self.blocksInRow = self.blocksInRow + 1
    if self.blocksInRow >= RockPickerConstants.MAX_BLOCKS_IN_ROW then
        return RockPickerRecovery.STOP
    end
    return RockPickerRecovery.TRY_ANOTHER_LANE
end

--- A pathfinder run succeeded.
function RockPickerRecovery:onPathFound()
    self.pathFailuresInRow = 0
end

--- A lane was completed: everything starts over.
function RockPickerRecovery:onLaneCompleted()
    self.pathFailuresInRow = 0
    self.rescanDone = false
    self.blocksInRow = 0
end

function RockPickerRecovery:getPathFailuresInRow()
    return self.pathFailuresInRow
end

function RockPickerRecovery:getBlocksInRow()
    return self.blocksInRow
end
