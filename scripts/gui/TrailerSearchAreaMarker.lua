--- Client-only ground marks for the exact polygon used by trailer selection.
TrailerSearchAreaMarker = CpObject()

function TrailerSearchAreaMarker:init()
    self.nodes = {}
    local scene = g_i3DManager:loadSharedI3DFile(Courseplay.BASE_DIRECTORY .. 'img/trailerSearchCorner.i3d')
    if scene == nil or scene == 0 then return end
    self.root = createTransformGroup('cpTrailerSearchArea')
    link(getRootNode(), self.root)
    local corner = getChildAt(scene, 0)
    for i = 1, 4 do
        local node = i == 1 and corner or clone(corner, true, false, false)
        link(self.root, node)
        self.nodes[i] = node
    end
    delete(scene)
    self:setVisible(false)
end

function TrailerSearchAreaMarker:setVisible(visible)
    if self.root then setVisibility(self.root, visible) end
end

function TrailerSearchAreaMarker:setArea(area)
    if not self.root or not area or #area < 4 then
        self:setVisible(false)
        return
    end
    for i, node in ipairs(self.nodes) do
        local point, nextPoint = area[i], area[i % 4 + 1]
        local y = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, point.x, 0, point.z)
        -- Flat paint, just above the terrain to avoid depth flicker.
        setTranslation(node, point.x, y + 0.005, point.z)
        -- The asset extends along local +X/+Z. Polygon winding makes these
        -- arms point toward the previous/next corner, into the search area.
        setRotation(node, 0, MathUtil.getYRotationFromDirection(nextPoint.x-point.x, nextPoint.z-point.z), 0)
    end
    self:setVisible(true)
end

function TrailerSearchAreaMarker:delete()
    if self.root then delete(self.root);self.root = nil end
    self.nodes = {}
end
