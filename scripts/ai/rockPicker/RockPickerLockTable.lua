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

--- Pure server-side lock table of the rock picker job (spec E11, F16, E5). No engine calls.
---
--- * cell locks: a picker locks the cells of the lane it drives, another picker skips lanes that overlap
---   them. Pickers may have different work widths, so a lock is a square around the cell centre and two
---   cells conflict when their squares overlap.
--- * dump site occupancy: one picker at a time on the dump line of a field.
--- Everything an owner holds is released by release(owner): on finish, failure, cancel and delete.
---@class RockPickerLockTable
RockPickerLockTable = CpObject()

function RockPickerLockTable:init()
    --- owner -> array of {cells, minX, maxX, minY, maxY}
    self.cellLocks = {}
    --- field key -> owner
    self.dumpSiteOwners = {}
end

local function getBounds(cells)
    local minX, maxX, minY, maxY = math.huge, -math.huge, math.huge, -math.huge
    for _, c in ipairs(cells) do
        local h = c.size / 2
        minX, maxX = math.min(minX, c.x - h), math.max(maxX, c.x + h)
        minY, maxY = math.min(minY, c.y - h), math.max(maxY, c.y + h)
    end
    return minX, maxX, minY, maxY
end

local function cellsOverlap(a, b)
    local d = (a.size + b.size) / 2 - 1e-6
    return math.abs(a.x - b.x) < d and math.abs(a.y - b.y) < d
end

--- Owner of a lock that overlaps any of the cells, other than the given owner.
---@return table|nil owner
function RockPickerLockTable:getOtherOwner(owner, cells)
    if #cells == 0 then
        return nil
    end
    local minX, maxX, minY, maxY = getBounds(cells)
    for otherOwner, groups in pairs(self.cellLocks) do
        if otherOwner ~= owner then
            for _, g in ipairs(groups) do
                if not (g.maxX <= minX or g.minX >= maxX or g.maxY <= minY or g.minY >= maxY) then
                    for _, a in ipairs(cells) do
                        for _, b in ipairs(g.cells) do
                            if cellsOverlap(a, b) then
                                return otherOwner
                            end
                        end
                    end
                end
            end
        end
    end
    return nil
end

function RockPickerLockTable:isLockedByOther(owner, cells)
    return self:getOtherOwner(owner, cells) ~= nil
end

--- Locks the cells for the owner if no other owner holds an overlapping lock.
---@return boolean true when locked
function RockPickerLockTable:tryLock(owner, cells)
    if self:isLockedByOther(owner, cells) then
        return false
    end
    local minX, maxX, minY, maxY = getBounds(cells)
    self.cellLocks[owner] = self.cellLocks[owner] or {}
    table.insert(self.cellLocks[owner], { cells = cells, minX = minX, maxX = maxX, minY = minY, maxY = maxY })
    return true
end

--- Releases the cell locks of the owner (all lanes).
function RockPickerLockTable:releaseCells(owner)
    self.cellLocks[owner] = nil
end

function RockPickerLockTable:getNumberOfLockedCells(owner)
    local n = 0
    for _, g in ipairs(self.cellLocks[owner] or {}) do
        n = n + #g.cells
    end
    return n
end

--- Takes the dump site of a field.
---@return boolean true if the owner holds the site now
function RockPickerLockTable:tryOccupyDumpSite(owner, fieldKey)
    local current = self.dumpSiteOwners[fieldKey]
    if current == nil or current == owner then
        self.dumpSiteOwners[fieldKey] = owner
        return true
    end
    return false
end

function RockPickerLockTable:getDumpSiteOwner(fieldKey)
    return self.dumpSiteOwners[fieldKey]
end

--- Leaves the dump site (also when the occupant leaves the line, E5).
function RockPickerLockTable:releaseDumpSite(owner)
    for fieldKey, o in pairs(self.dumpSiteOwners) do
        if o == owner then
            self.dumpSiteOwners[fieldKey] = nil
        end
    end
end

--- Releases everything the owner holds.
function RockPickerLockTable:release(owner)
    self:releaseCells(owner)
    self:releaseDumpSite(owner)
end

function RockPickerLockTable:holdsAnything(owner)
    if self.cellLocks[owner] then
        return true
    end
    for _, o in pairs(self.dumpSiteOwners) do
        if o == owner then
            return true
        end
    end
    return false
end

------------------------------------------------------------------------------------------------------------------------
--- Session: the lock table and the dump sites of the current game session (server only, never saved, F16)
------------------------------------------------------------------------------------------------------------------------
---@class RockPickerSession
RockPickerSession = {}

--- The session for a mission. A new mission (a savegame loaded) gets an empty session.
---@param mission table the current mission object (g_currentMission)
function RockPickerSession.get(mission)
    if RockPickerSession.current == nil or RockPickerSession.current.mission ~= mission then
        RockPickerSession.current = {
            mission = mission,
            lockTable = RockPickerLockTable(),
            --- field key -> shared dump site state (see RockPickerDumpSites)
            dumpSites = {},
        }
    end
    return RockPickerSession.current
end
