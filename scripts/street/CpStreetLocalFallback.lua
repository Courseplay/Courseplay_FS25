--- Bounded local alternatives on the SAME street sequence. Collision checks
--- remain the authority; neither obstacles nor the 50% factor are relaxed.
CpStreetLocalFallback=CpObject()
function CpStreetLocalFallback:init(path,index,junctions,allowOffset)
    local p=path[index]
    self.focus={x=p.x,y=p.y}
    self.variants={};self.index=0;self.baseCells={}
    for _,point in ipairs(path) do
        local x,y=math.floor(point.x/5),math.floor(point.y/5)
        self.baseCells[x]=self.baseCells[x] or {};self.baseCells[x][y]=self.baseCells[x][y] or {}
        table.insert(self.baseCells[x][y],point)
    end
    local nearest,best=nil,60*60
    local entryCollision=false
    for _,junction in ipairs(junctions or {}) do
        local a,b=junction.from,junction.to
        local dx,dy=b.x-a.x,b.y-a.y;local length=dx*dx+dy*dy
        local t=length>0 and math.max(0,math.min(1,((p.x-a.x)*dx+(p.y-a.y)*dy)/length)) or 0
        local distance=(p.x-a.x-t*dx)^2+(p.y-a.y-t*dy)^2
        if distance<best then best=distance;nearest=junction;entryCollision=t<0.5 end
    end
    local function timing(name,leadIn,leadOut,bias)
        self.variants[#self.variants+1]={name=name,offsetOptions={focus=self.focus,
            leadIn=leadIn,leadOut=leadOut,bias=bias or 0}}
    end
    if allowOffset~=false then
        if entryCollision then
            timing('shorter lead-in',0.65,1);timing('earlier return',1,0.65)
        else
            timing('earlier return',1,0.65);timing('shorter lead-in',0.65,1)
        end
        timing('earlier swing',1.25,0.85,-6)
        timing('later swing',0.85,1.25,6)
    end
    if nearest then
        for _,mode in ipairs({'earlierExit','laterEntry','both'}) do
            self.variants[#self.variants+1]={name=mode,junction=nearest.index,
                candidateMode=mode,selection={exit=nearest.exit,entry=nearest.entry}}
        end
    end
end
function CpStreetLocalFallback:next()
    self.index=self.index+1
    return self.variants[self.index],self.index,#self.variants
end

--- All candidates have passed native validation before comparison. Approximate
--- integrated squared displacement from the failed original course, sampled at
--- the same ~1m density, favors the least intrusive valid local correction.
function CpStreetLocalFallback:consider(path,reference,junctions)
    local score=0
    for _,p in ipairs(path) do
        local x,y=math.floor(p.x/5),math.floor(p.y/5);local closest=225
        for ix=x-1,x+1 do for iy=y-1,y+1 do
            for _,q in ipairs(self.baseCells[ix] and self.baseCells[ix][iy] or {}) do
                closest=math.min(closest,(p.x-q.x)^2+(p.y-q.y)^2)
            end
        end end
        score=score+closest
    end
    score=score/math.max(1,#path)
    if not self.best or score<self.best.score-0.000001 then
        self.best={path=path,reference=reference,junctions=junctions,score=score,attempt=self.index,
            name=self.variants[self.index].name}
    end
    return score
end
