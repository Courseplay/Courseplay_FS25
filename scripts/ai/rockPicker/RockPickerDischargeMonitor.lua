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

--- Pure state machine of one ground dump (spec F18 as replaced by E8). No engine calls: the caller passes in
--- what the engine reports and executes the requests.
---
--- * the no-progress clock starts only when the discharge state is GROUND and the tip animation has passed its
---   start tip time; it counts accumulated update dt (real time, a paused game does not count)
--- * no fall of the fill level for NO_PROGRESS_MS: request discharge OFF (the Degelman does not stop by itself,
---   Dischargeable.lua:579,1225-1237), wait for the tip state CLOSED, then report NO_PROGRESS
--- * empty: the engine switches off by itself (stopDischargeOnEmpty), still wait for CLOSED
--- * every wait is bounded by TIP_STATE_TIMEOUT_MS
--- * isSafeToMove() is true only while the discharge state is OFF and the tip is CLOSED: the picker is never
---   lowered and never leaves the dump line otherwise
---@class RockPickerDischargeMonitor
RockPickerDischargeMonitor = CpObject()

RockPickerDischargeMonitor.IDLE = 'IDLE'
RockPickerDischargeMonitor.STARTING = 'STARTING'
RockPickerDischargeMonitor.DISCHARGING = 'DISCHARGING'
RockPickerDischargeMonitor.STOPPING = 'STOPPING'
RockPickerDischargeMonitor.DONE = 'DONE'

--- results
RockPickerDischargeMonitor.EMPTY = 'EMPTY'
RockPickerDischargeMonitor.NO_PROGRESS = 'NO_PROGRESS'
RockPickerDischargeMonitor.START_TIMEOUT = 'START_TIMEOUT'
RockPickerDischargeMonitor.CLOSE_TIMEOUT = 'CLOSE_TIMEOUT'

function RockPickerDischargeMonitor:init()
    self.state = RockPickerDischargeMonitor.IDLE
    self.result = nil
    self.noProgressMs = 0
    self.waitMs = 0
    self.lastFillLevel = nil
    self.litresDischarged = 0
end

--- Starts a dump.
function RockPickerDischargeMonitor:start(fillLevel)
    self.state = RockPickerDischargeMonitor.STARTING
    self.result = nil
    self.noProgressMs = 0
    self.waitMs = 0
    self.lastFillLevel = fillLevel
    self.startFillLevel = fillLevel
end

function RockPickerDischargeMonitor:getState()
    return self.state
end

function RockPickerDischargeMonitor:getResult()
    return self.result
end

function RockPickerDischargeMonitor:isDone()
    return self.state == RockPickerDischargeMonitor.DONE
end

function RockPickerDischargeMonitor:isActive()
    return self.state ~= RockPickerDischargeMonitor.IDLE and self.state ~= RockPickerDischargeMonitor.DONE
end

function RockPickerDischargeMonitor:getNoProgressMs()
    return self.noProgressMs
end

--- Litres that left the hopper during this dump.
function RockPickerDischargeMonitor:getDischargedLitres()
    if self.startFillLevel and self.lastFillLevel then
        return math.max(0, self.startFillLevel - self.lastFillLevel)
    end
    return 0
end

local function stop(self, result)
    self.state = RockPickerDischargeMonitor.STOPPING
    self.result = result
    self.waitMs = 0
end

--- One update.
---@param dt number ms since the last update (accumulated update time, not g_time)
---@param obs table what the engine reports:
---   fillLevel number, isGround boolean (discharge state GROUND), isOff boolean (discharge state OFF),
---   isTipPastStart boolean (tip animation past its start tip time), isTipClosed boolean (TIPSTATE_CLOSED)
---@return table requests {setGround = boolean, setOff = boolean}
function RockPickerDischargeMonitor:update(dt, obs)
    local requests = { setGround = false, setOff = false }
    local M = RockPickerDischargeMonitor
    if self.state == M.STARTING then
        if obs.fillLevel <= 0 then
            stop(self, M.EMPTY)
        elseif obs.isGround and obs.isTipPastStart then
            self.state = M.DISCHARGING
            self.noProgressMs = 0
            self.lastFillLevel = obs.fillLevel
        else
            if not obs.isGround then
                requests.setGround = true
            end
            self.waitMs = self.waitMs + dt
            if self.waitMs >= RockPickerConstants.TIP_STATE_TIMEOUT_MS then
                stop(self, M.START_TIMEOUT)
                requests.setOff = not obs.isOff
            end
        end
    elseif self.state == M.DISCHARGING then
        if obs.fillLevel <= 0 then
            stop(self, M.EMPTY)
            requests.setOff = not obs.isOff
        elseif self.lastFillLevel == nil or obs.fillLevel < self.lastFillLevel - 1e-3 then
            -- progress, the clock starts over
            self.noProgressMs = 0
        else
            self.noProgressMs = self.noProgressMs + dt
            if self.noProgressMs >= RockPickerConstants.NO_PROGRESS_MS then
                stop(self, M.NO_PROGRESS)
                requests.setOff = not obs.isOff
            end
        end
        self.lastFillLevel = math.min(self.lastFillLevel or obs.fillLevel, obs.fillLevel)
        if self.state == M.DISCHARGING and not obs.isGround then
            -- the engine switched off (for instance empty or the land was refused), wait for the tip to close
            if obs.fillLevel <= 0 then
                stop(self, M.EMPTY)
            else
                stop(self, M.NO_PROGRESS)
            end
        end
    elseif self.state == M.STOPPING then
        if not obs.isOff then
            requests.setOff = true
        end
        if obs.isOff and obs.isTipClosed then
            self.state = M.DONE
        else
            self.waitMs = self.waitMs + dt
            if self.waitMs >= RockPickerConstants.TIP_STATE_TIMEOUT_MS then
                self.state = M.DONE
                self.result = M.CLOSE_TIMEOUT
            end
        end
    end
    if obs.fillLevel ~= nil and self.state ~= M.IDLE then
        self.lastFillLevel = math.min(self.lastFillLevel or obs.fillLevel, obs.fillLevel)
    end
    return requests
end

--- The rig may lower the picker or leave the dump line only now (E8).
---@param obs table see update()
function RockPickerDischargeMonitor.isSafeToMove(obs)
    return obs.isOff and obs.isTipClosed
end
