-- AXI floating gauges only. Inputs are the same snapshots and clocks the
-- full panels use. Reserve a stable footprint even when the last pip fills.
local M = {};
local gold, white = { 1, .80, .35 }, { .96, .98, 1 };
local amber, blue, red = { 1, .47, .06 }, { .23, .72, 1 }, { 1, .33, .18 };
local mint, grey, well = { .39, .93, .69 }, { .52, .57, .66 }, { .17, .20, .27 };
local bg = { .045, .055, .09 };

local function clamp(n) return math.max(0, math.min(1, n or 0)); end
local function mix(a, b, t)
    return { a[1]+(b[1]-a[1])*t, a[2]+(b[2]-a[2])*t, a[3]+(b[3]-a[3])*t };
end

-- Coordinates below are in design pixels. Native text has a fixed pixel
-- size, so reserve its measured width and height at small scales too.
local function canvas(dl, u32, x, y, s, measure)
    local p = {};
    local function pos(a,b) return { x+a*s, y+b*s }; end
    local function color(c,a) return u32({ c[1], c[2], c[3], a or 1 }); end
    function p.rect(l,t,r,b,c,radius,a)
        dl:AddRectFilled(pos(l,t),pos(r,b),color(c,a),(radius or 0)*s);
    end
    function p.dot(cx,cy,r,c,a)
        dl:AddCircleFilled(pos(cx,cy),r*s,color(c,a),20);
    end
    function p.line(l,t,r,b,c,thickness,a)
        dl:AddLine(pos(l,t),pos(r,b),color(c,a),math.max(1,(thickness or 1)*s));
    end
    function p.arc(cx,cy,r,value,c)
        local n = math.ceil(clamp(value)*24);
        local last = pos(cx,cy-r);
        for i=1,n do
            local angle = math.min(i/24,value)*2*math.pi;
            local to = pos(cx+math.sin(angle)*r,cy-math.cos(angle)*r);
            dl:AddLine(last,to,color(c),math.max(1,1.6*s));
            last = to;
        end
    end
    function p.text(cx,cy,label,c,align)
        local w,h = measure(label);
        dl:AddText({x+cx*s-w*(align or .5),y+cy*s-h/2},color(c),label);
    end
    function p.track(l,r,cy,value,c)
        p.rect(l,cy-1.5,r,cy+1.5,well,1.5);
        if value > 0 then p.rect(l,cy-1.5,l+(r-l)*clamp(value),cy+1.5,c,1.5); end
    end
    function p.orb(cx,cy,c,held,progress)
        p.dot(cx,cy,6.6,held and mix(c,white,.48) or grey,held and 1 or .6);
        p.dot(cx,cy,5.7,held and c or well);
        if held then
            p.dot(cx,cy,4.4,mix(c,gold,.4),.84);
            p.dot(cx-1,cy-1,3,mix(c,white,.55),.66);
            p.dot(cx-2,cy-2,1.3,white,.86);
        elseif progress then
            p.arc(cx,cy,5.8,progress,c);
        end
    end
    return p;
end

local function bst(p,v)
    p.rect(0,0,58,22,bg,6,.86);
    for i=1,3 do
        local progress = i == v.charges+1 and 1-v.nextSeconds/v.periodSeconds;
        p.orb(12+17*(i-1),11,amber,i<=v.charges,progress);
    end
end

local function pld(p,v,w,h)
    local guard = v.stance ~= 2;
    local c = guard and blue or red;
    local n = math.max(1,math.min(5,v.maxPoints or 5));
    local cy, x = h/2, w-h/2;
    p.rect(0,0,w,h,bg,7,.88);
    local right = w-h-2;
    for i=1,n do
        p.orb(4+(right-4)*(i-.5)/n,cy-3,c,i<=v.points);
    end
    p.track(6,right-2,cy+7,v.progress,v.overflow and blue or c);
    if v.overflow then p.line(6,cy+10,right-2,cy+10,blue,1,.65); end
    local r = cy-3;
    p.dot(x,cy,r,c,.24);
    if guard then
        p.arc(x,cy,r,v.palisade/math.max(1,v.palisadeMax),gold);
        p.text(x,cy,v.synced and tostring(v.palisade) or '?',white);
    else
        p.orb(x,cy,red,true);
        p.arc(x,cy,r,1,gold);
    end
end

local function whm(p,v,draw)
    local pal = draw.PALETTE[v.stance];
    p.rect(0,0,95,32,bg,7,.88);
    for i=1,3 do
        local tier, x = v.flowers[i], 14+(i-1)*21;
        if tier == 0 then
            p.orb(x,13,pal.bar,false);
        else
            local n, r = draw.TIER[tier].petals, 2.4+tier;
            for k=1,n do
                local angle = k*math.pi*2/n;
                local a,b = math.sin(angle)*r,math.cos(angle)*r;
                p.dot(x+a,13+b,r*.62,pal.outer);
                p.dot(x+a*.7,13+b*.7,r*.48,pal.inner);
            end
            p.dot(x,13,r*.54,gold);
        end
    end
    p.track(6,64,26,v.capped and 1 or v.progress,v.capped and grey or pal.bar);
    local seal = v.seal;
    if v.stance == 2 then
        p.dot(80,14,7,v.dark and pal.bar or white);
        if v.dark then p.dot(83,12,5.8,bg); end
    elseif seal then
        local c = seal.active and gold or (seal.ready and pal.bar or grey);
        p.dot(80,14,9,c,.18);
        p.line(75,14,85,14,c,3);
        p.line(80,9,80,19,c,3);
        if seal.active or seal.ready then p.arc(80,14,9,1,c);
        elseif seal.remaining then p.arc(80,14,9,1-seal.remaining/math.max(120,seal.total or seal.remaining),pal.bar); end
    end
    if v.boosting then
        for i=1,v.boost do p.dot(80+(i-(v.boost+1)/2)*5,26,1.6,gold); end
    end
    if not v.synced then p.line(6,26,64,26,grey,1); end
end

local function rng(p,v,w,h)
    local cy, right = h/2, 98;
    local aim, ready = v.phase == 1, v.phase == 0;
    local c = aim and gold or mint;
    p.rect(0,0,w,h,bg,6,.88);
    p.rect(12,cy-2.5,right,cy+2.5,well,2);
    for i=0,1 do
        p.line(5+i*4,cy-4,9+i*4,cy,c,1.5);
        p.line(5+i*4,cy+4,9+i*4,cy,c,1.5);
    end
    if aim then
        local x = 14+(v.now%1.3)/1.3*67;
        p.rect(x,cy-2,x+15,cy+2,c,2);
    elseif v.progress > 0 then
        p.rect(12,cy-2.5,12+(right-12)*clamp(v.progress),cy+2.5,c,2);
    end
    p.line(right-5,cy-5,right+1,cy,c,2);
    p.line(right-5,cy+5,right+1,cy,c,2);
    if (v.flash or 0)>0 then p.line(14,cy,right-3,cy,white,2,v.flash); end
    local label = aim and 'Aim' or ready and 'OK' or string.format('%.1f',math.ceil(v.remaining*10)/10);
    p.text((right+w)/2,cy,label,ready and mint or white);
end

local keys = { 'blade', 'enspell', 'gather' };
local short = { 'Blade', 'Enspell', 'Gather' };
-- Keep the full names on hover. At small sizes, shorten only the names
-- that would otherwise force the panel wider than the player's slider.
local abbreviations = {
    Transfixion='Trans', Compression='Comp', Liquefaction='Liq', Scission='Sciss',
    Reverberation='Reverb', Detonation='Det', Induration='Indur', Impaction='Imp',
    Gravitation='Grav', Distortion='Dist', Fragmentation='Frag', Darkness='Dark',
    Enblizzard='Enbliz', Enstone='Ensto', Enthunder='Enthun', Enwater='Enwat',
    Thunder='Thun',
};
local function rdm(p,v,w,h,draw,small)
    local rows = draw.text(v);
    p.rect(0,0,w,h,bg,6,.89);
    for i,key in ipairs(keys) do
        local row, state = rows[key], v[key];
        local y = (h-4)/3*(i-.5)+2;
        local a,b = grey,grey;
        local label = short[i];
        if state then
            local chain = draw.CHAIN[state.chain];
            local first = draw.ELEMENT[chain and chain.a or state.element];
            local second = chain and draw.ELEMENT[chain.b] or first;
            a,b = first.colour,second.colour;
            local name = chain and chain.name or (i == 2 and draw.ENSPELL[state.element] or first.name);
            if small then name = abbreviations[name] or name; end
            label = name .. ' ' .. state.level;
        end
        -- Rows retain separate identities even when all three colours match.
        if i == 1 then
            p.line(6,y+4,14,y-4,a,2.5);
            p.line(6,y,10,y+4,b,2);
        elseif i == 2 then
            p.dot(10,y,4,a); p.dot(10,y,2,bg);
        else
            p.line(6,y,10,y-4,a,2); p.line(10,y-4,14,y,a,2);
            p.line(6,y,10,y+4,b,2); p.line(10,y+4,14,y,b,2);
        end
        p.text(20,y-1,label,row.gold and gold or (row.lit and white or grey),0);
        if state then
            p.text(w-6,y-1,row.right,row.gold and gold or a,1);
            p.track(20,w-6,y+(h-4)/6-1.5,state.fraction or 0,row.gold and gold or b);
        end
    end
end

-- Constant dimensions for a given font and scale. The full layouts still
-- own the detailed tooltips and all gameplay calculations.
function M.forJob(job,draw)
    local function size(s,measure)
        if job == 'BST' then return 58*s,22*s; end
        if job == 'WHM' then return 95*s,32*s; end
        if job == 'PLD' then
            local w,h = measure('30');
            local side = math.max(32*s,math.sqrt(w*w+h*h)+10*s);
            return 98*s+side,side;
        end
        if job == 'RNG' then
            local w,h = measure('88.8');
            w = math.max(w,(measure('Aim')));
            return 98*s+math.max(36*s,w+10*s),math.max(20*s,h+4*s);
        end
        local small = s < .85;
        local w,h = measure(small and 'Enthun 4' or 'Fragmentation 4');
        return math.max(156*s,w+measure('10:00')+36*s),3*math.max(18*s,h+5*s)+4*s;
    end
    local function panel(dl,u32,x,y,s,v,measure)
        local p = canvas(dl,u32,x,y,s,measure);
        local w,h = size(s,measure);
        if job == 'BST' then bst(p,v);
        elseif job == 'PLD' then pld(p,v,w/s,h/s);
        elseif job == 'WHM' then whm(p,v,draw);
        elseif job == 'RNG' then rng(p,v,w/s,h/s);
        elseif job == 'RDM' then rdm(p,v,w/s,h/s,draw,s<.85); end
    end
    return { size = size, panel = panel };
end
return M;
