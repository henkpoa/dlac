-- AXI-289. Exercise the real Settings popup and all six floating windows.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);

local base = 'dlac\\servers\\ascensionxi\\modules\\';
local sp = require('dlac\\gear\\serverpack');
local handlers = {};
ashita = { events = { register = function(_, name, fn) handlers[name] = fn; end } };
local saved, writes, dir = {}, 0, 'char-A-';
local oldLoad = loadfile;
loadfile = function(path)
    if saved[path] then return (loadstring or load)(saved[path]); end
    return oldLoad(path);
end;
package.loaded['dlac\\lib\\statefile'] = { charDir = function() return dir; end };
package.loaded['dlac\\lib\\safewrite'] = { replaceLua = function(path,text)
    writes = writes+1; saved[path] = text; return true;
end };
package.loaded['dlac\\feature\\gamehud'] = { hidden = function() return false; end };
package.loaded['dlac\\ui\\filetex'] = {};
saved['char-A-bstgauge.lua'] = 'return { shown=false, locked=true, x=42, y=57, scale=1.5 }';

local request, dragging, size, sliders, tabs, draws, errors;
local function nop() end
local dl = setmetatable({}, { __index = function() return function() draws=draws+1; end; end });
local ui = {
    BeginPopup = function(id) return id == '##dlac_settings'; end, EndPopup = nop,
    BeginTabBar = function() return true; end, EndTabBar = nop, EndTabItem = nop,
    BeginTabItem = function(id)
        tabs[#tabs+1] = id:match('^([^#]+)');
        return tabs[#tabs] == 'Gauges';
    end,
    Checkbox = function(id,b)
        if request[id] then b[1] = not b[1]; return true; end
        return false;
    end,
    SliderInt = function(id,n,lo,hi)
        assert(lo == 60 and hi == 300);
        sliders[id] = n[1];
        if request[id] then n[1] = request[id]; return true; end
        return false;
    end,
    Button = function(id) return request[id]; end,
    SameLine = nop, Spacing = nop, SetNextItemWidth = nop, AlignTextToFramePadding = nop,
    IsMouseDown = function() return dragging; end,
    GetFontSize = function() return 16; end,
    IsMouseClicked = nop, IsMouseDragging = nop, IsMouseReleased = nop,
    GetCursorScreenPos = function() return 0,0; end,
    CalcTextSize = function(t) return #t*8,16; end,
    SetNextWindowPos = nop, GetWindowPos = function() return 42,57; end,
    PushStyleVar = nop, PopStyleVar = nop, PushStyleColor = nop, PopStyleColor = nop,
    Begin = function() return true; end, End = nop, IsItemHovered = function() return false; end,
    Dummy = function(s) size = s; end,
    GetWindowDrawList = function() return dl; end, GetColorU32 = function() return 1; end,
    TextColored = function(_,msg) if msg:match('^gauge:') then errors = msg; end end,
};
package.loaded.imgui = ui;
local menu = require('dlac\\ui\\menuui');
menu.configure({ui={}, COL={}, sf={flags={}}});
local function settings(changes)
    request, tabs, sliders = changes or {}, {}, {};
    menu.renderPopups();
    return sliders;
end
settings();
assert(#tabs==5 and not sp.service('jobGauges'), 'no extra tab outside AXI');

local jobs = { 'BST','PLD','WHM','RNG','RDM' };
local windows = {};
local states = {
    BST={ charges=2, nextSeconds=20, periodSeconds=30, time=10 },
    PLD={ stance=1, points=2, maxPoints=5, progress=.7, palisade=30, palisadeMax=30, synced=true, now=0 },
    WHM={ stance=1, flowers={1,2,3}, seal={ready=true}, synced=true, tier=3, progress=1, burst={}, now=0 },
    RNG={ phase=2, progress=.6, remaining=1.2, now=0 },
    RDM={ blade={chain=12,level=2,armed=true,left=60,fraction=.5}, now=0 },
};
local bst = require(base..'stable\\draw');
bst.attach({ _clock=function() return 10; end },function() return states.BST; end,function() return true; end);
windows.BST = bst.render;
for i=2,#jobs do
    local job = jobs[i];
    local prefix = base..job:lower()..'gauge\\';
    windows[job] = require(prefix..'init')._render;
    require(prefix..'gauge').view = function() return states[job]; end;
end
AshitaCore = { GetMemoryManager = function() return { GetPlayer = function()
    return { GetMainJob = function() return 10; end }
end } end };
windows.BRD = require(base..'brdsongs\\init')._render;
jobs[#jobs+1] = 'BRD';
local cmd = { command = '/dl gauge compact' };
handlers.dlac_axi_whmgauge_cmd(cmd);
assert(not cmd.blocked, 'WHM must yield the gauge command on Bard');
local function render(job)
    draws,size,errors = 0,nil,nil;
    windows[job]();
    assert(not errors,errors);
    assert(size and draws>0,job..' must draw');
    return size[1],size[2];
end
settings();
assert(tabs[6]=='Gauges' and sliders['##axi_gauge_BST_size']==150);
assert(not bst._settings().compact and not bst._settings().shown);
local widths = {};
bst.command('show');
for _,job in ipairs(jobs) do
    widths[job] = render(job);
    local id = '##axi_gauge_'..job;
    assert(sliders[id..'_size'],job..' slider');
    settings({ ['Compact'..id]=true });
    assert(render(job)<widths[job],job..' compact must be smaller');
end
local cfg = bst._settings();
assert(cfg.locked and cfg.x==42 and cfg.y==57 and cfg.scale==1.5);
local before = writes;
dragging = true;
for n=110,160 do
    settings({ ['##axi_gauge_RNG_size']=n });
    handlers.dlac_axi_gauge_save();
end
assert(writes==before,'slider drags must not spam disk');
dragging=false; handlers.dlac_axi_gauge_save();
assert(writes==before+1);
settings();
assert(sliders['##axi_gauge_RNG_size']==160 and sliders['##axi_gauge_PLD_size']==100);
dir='char-B-'; handlers.dlac_axi_gauge_character({id=10}); settings();
assert(sliders['##axi_gauge_RNG_size']==100 and not cfg.compact and not cfg.locked and cfg.x==nil);
assert(render('BRD') == widths.BRD, 'second character uses Standard');
dir='char-A-'; handlers.dlac_axi_gauge_character({id=10}); settings();
assert(render('BRD') < widths.BRD, 'first character retained Compact');
assert(sliders['##axi_gauge_RNG_size']==160 and cfg.compact and cfg.locked);
for _,job in ipairs(jobs) do
    local id = '##axi_gauge_'..job;
    settings({[id..'_size']=60});
    local w,h = render(job);
    settings({[id..'_size']=300});
    local bigW,bigH = render(job);
    assert(bigW>w and bigH>h,job..' slider reaches the renderer');
    settings({['Reset'..id]=true});
    local normal = render(job);
    assert(normal == (job == 'BST' and 250 or widths[job]),job..' reset restores Standard at 100%');
end
assert(cfg.locked and cfg.shown and not cfg.compact and cfg.scale==1);
bst.command('compact'); assert(render('BST')==58);
bst.command('standard'); assert(render('BST')>200);
-- Exercise stance changes and fixed-font labels without a live client.
local layouts = require('dlac\\servers\\ascensionxi\\compact');
local function measure(s) return #s*9,18; end
local function checkPanel(job,v)
    local draw = require(base..job:lower()..'gauge\\draw');
    local panel = layouts.forJob(job,draw);
    for _,scale in ipairs({.6,.84,.85,1,3}) do
        local w,h = panel.size(scale,measure);
        local lastY,edge;
        local recorder = setmetatable({
            AddText = function(_,pos,_,text)
                local tw,th = measure(text);
                assert(pos[1]>=0 and pos[2]>=0 and pos[1]+tw<=w and pos[2]+th<=h,job..' clipped '..text);
                if lastY == pos[2] then assert(pos[1]>edge,'overlap: '..text); end
                lastY,edge = pos[2],pos[1]+tw;
            end,
        },{__index=function() return nop; end});
        panel.panel(recorder,ui.GetColorU32,0,0,scale,v,measure);
    end
end
checkPanel('PLD',states.PLD);
checkPanel('PLD',{stance=2,points=3,maxPoints=3,progress=.5,overflow=true});
checkPanel('WHM',{stance=2,flowers={3,1,0},boosting=true,boost=3,dark=true,synced=true,progress=.9});
checkPanel('RNG',{phase=1,now=3});
checkPanel('RNG',{phase=0,now=4,progress=1});
checkPanel('RDM',{});
local mini = require(base..'brdsongs\\mini');
for _, s in ipairs({.6,.8,1,1.5,3}) do
    for _, compact in ipairs({false,true}) do
        local w,h,countWidth = mini.size(s,18,compact,measure);
        for playing=0,5 do
            local edge = 0;
            local recorder = setmetatable({
                AddText = function(_,pos,_,text)
                    local tw,th = measure(text);
                    assert(pos[1]>=edge and pos[1]+tw<=w and pos[2]>=0 and pos[2]+th<=h,'BRD clipped '..text);
                    edge = pos[1]+tw;
                end,
            },{__index=function() return nop; end});
            mini.panel(recorder,ui.GetColorU32,0,0,w,h,18,{active=playing>=3, momentum=150, cap=150},
                {playing=playing, phrase=playing==3 and 0 or playing==2 and 6 or 20},false,false,compact,countWidth);
        end
    end
end
for i=1,16 do
    local chain = { chain=i,level=4,left=600,fraction=1,armed=true };
    checkPanel('RDM',{blade=chain,gather=chain});
end
for i=1,6 do
    local element = { element=i,level=3,left=600,fraction=.9 };
    checkPanel('RDM',{blade=element,enspell=element});
end
loadfile=oldLoad;
print('AXI gauges passed: settings, 6 renderers, 2 characters, existing preferences, slider writes and reset.');
