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

------------------------------------------------------------------------------------------------------------------------
--- Session: what a job leaves for the next one in the same game session (server only, never saved, F16)
------------------------------------------------------------------------------------------------------------------------
---@class RockPickerSession
RockPickerSession = {}

--- The session for a mission. A new mission (a savegame loaded) gets an empty session.
---@param mission table the current mission object (g_currentMission)
function RockPickerSession.get(mission)
    if RockPickerSession.current == nil or RockPickerSession.current.mission ~= mission then
        RockPickerSession.current = {
            mission = mission,
            --- field key -> last dump point (see RockPickerDumpSites)
            dumpSites = {},
        }
    end
    return RockPickerSession.current
end
