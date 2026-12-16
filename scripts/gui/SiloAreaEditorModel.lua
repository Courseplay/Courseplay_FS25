--- Detached editor draft. No changes to the live unloader polygons.
SiloAreaEditorModel = CpObject()

function SiloAreaEditorModel.copy(points)
    local result = {}
    for _, p in ipairs(points or {}) do result[#result+1] = {x=p.x,z=p.z} end
    if #result > 1 and result[1].x == result[#result].x and result[1].z == result[#result].z then
        table.remove(result)
    end
    return result
end

function SiloAreaEditorModel:init(silo)
    self.silo = silo
    local draft = silo.cpUnloaderAreaEditorDraft or {}
    self.areas = {
        front=self.copy(draft.front or silo:getFrontArea()),
        back=self.copy(draft.back or silo:getBackArea())
    }
    self.side = 'front'
end

function SiloAreaEditorModel:getPoints() return self.areas[self.side] end

function SiloAreaEditorModel:nearest(x,z)
    local index, distance = nil, 1
    for i,p in ipairs(self:getPoints()) do
        local d = (p.x-x)^2+(p.z-z)^2
        if d < distance then index,distance=i,d end
    end
    return index
end

function SiloAreaEditorModel:add(x,z)
    local points=self:getPoints()
    if #points >= 32 then return false end
    -- Clicking near an edge inserts a point there; otherwise append a point
    -- to the outline being drawn. Existing points are dragged by the screen.
    local after, distance = #points, 1
    for i,p in ipairs(points) do
        local q=points[i%#points+1]
        local dx,dz=q.x-p.x,q.z-p.z
        local length=dx*dx+dz*dz
        if length>0 then
            local t=math.max(0,math.min(1,((x-p.x)*dx+(z-p.z)*dz)/length))
            local d=(x-p.x-t*dx)^2+(z-p.z-t*dz)^2
            if d<distance then after,distance=i,d end
        end
    end
    table.insert(points,after+1,{x=x,z=z})
    return true
end

function SiloAreaEditorModel:reset()
    self.areas[self.side]=self.copy(self.side=='front' and self.silo:getFrontArea() or self.silo:getBackArea())
end

local function cross(a,b,c) return (b.x-a.x)*(c.z-a.z)-(b.z-a.z)*(c.x-a.x) end
local function onSegment(a,b,p)
    return math.abs(cross(a,b,p))<0.000001 and p.x>=math.min(a.x,b.x)-0.000001 and
        p.x<=math.max(a.x,b.x)+0.000001 and p.z>=math.min(a.z,b.z)-0.000001 and p.z<=math.max(a.z,b.z)+0.000001
end
local function intersects(a,b,c,d)
    return (cross(a,b,c)*cross(a,b,d)<0 and cross(c,d,a)*cross(c,d,b)<0) or
        onSegment(a,b,c) or onSegment(a,b,d) or onSegment(c,d,a) or onSegment(c,d,b)
end

function SiloAreaEditorModel.valid(points)
    if #points==0 then return true end -- allow disabling one outer side
    if #points<3 or #points>32 then return false end
    for _,p in ipairs(points) do
        if type(p.x)~='number' or type(p.z)~='number' or p.x~=p.x or p.z~=p.z or
            math.abs(p.x)==math.huge or math.abs(p.z)==math.huge then return false end
    end
    local area=0
    for i,p in ipairs(points) do
        local q=points[i%#points+1]
        if (p.x-q.x)^2+(p.z-q.z)^2<0.0625 then return false end
        area=area+p.x*q.z-q.x*p.z
        for j=i+1,#points do
            if j~=i+1 and not (i==1 and j==#points) then
                if intersects(p,q,points[j],points[j%#points+1]) then return false end
            end
        end
    end
    return math.abs(area)>=2
end

function SiloAreaEditorModel:isValid()
    return (#self.areas.front>0 or #self.areas.back>0) and self.valid(self.areas.front) and self.valid(self.areas.back)
end

function SiloAreaEditorModel:confirm()
    if not self:isValid() then return false end
    -- Deliberately separate from getFrontArea/getBackArea and nearbyUnloaders.
    self.silo.cpUnloaderAreaEditorDraft={front=self.copy(self.areas.front),back=self.copy(self.areas.back)}
    return true
end
