-- Run from the addon root with lua tests/mode_menu.lua. Real editor, serializer,
-- engine, command handler and renderer. Fake player, file storage and ImGui.
table.insert(package.searchers or package.loaders, 1, function(name)
    local rel = name:match('^dlac\\(.+)$');
    if rel then return loadfile((rel:gsub('\\', '/')) .. '.lua'); end
end);
local checks = 0;
local function check(name, got, expected)
    checks = checks + 1;
    assert(got == expected, string.format('%s: got %s, expected %s', name, tostring(got), tostring(expected)));
end

local player, handlers, files = { MainJob = 'WHM' }, {}, {};
local base = 'test-profile\\';
local function path(job) return base .. 'triggers\\' .. job .. '.lua'; end
local function dir() return base; end
local origOpen, origLoad = io.open, loadfile;
io.open = function(p, mode)
    if p:sub(1, #base) ~= base then
        assert(mode ~= 'w', 'unexpected write ' .. p);
        return origOpen(p, mode);
    end
    if mode:sub(1, 1) == 'r' and not files[p] then return nil; end
    return { read = function() return files[p]; end, close = function() return true; end,
             write = function(_, text) files[p] = text; return true; end };
end;
loadfile = function(p, ...)
    if p:sub(1, #base) ~= base then return origLoad(p, ...); end
    if files[p] then return (loadstring or load)(files[p]); end
end;
ashita = { events = { register = function(ev, id, f) if id == 'dlac-dispatch' or id == 'dlac-mode-session' then handlers[ev] = f; end end } };
gData = { GetPlayer = function() return player; end };
local function command(line) handlers.command({ command = line }); end
AshitaCore = { GetMemoryManager = function()
    return { GetPlayer = function() return { GetMainJob = function() return player.MainJob == 'WHM' and 3 or 5; end }; end };
end, GetChatManager = function() return { QueueCommand = function(_, _, line) command(line); end }; end };
package.loaded['dlac\\profiles'] = { dataDir = dir, triggersPath = path, storageExists = function() return false; end };
package.loaded['dlac\\feature\\equipengine'] = { nativeOn = function() return true; end };

local click, popup, want, seen, labels, joins, draws;
local imgui = setmetatable({}, { __index = function() return function() return false; end; end });
package.loaded.imgui = imgui;
imgui.GetWindowPos = function() return 20, 45; end;
imgui.CalcTextSize = function() return 60, 12; end;
imgui.GetContentRegionAvail = function() return 650, 400; end;
imgui.GetCursorPosX = function() return 0; end;
imgui.GetWindowWidth = function() return 700; end;
imgui.Begin = function(id) if id == '##dlac_modefloat' then draws = draws + 1; return true; end end;
imgui.BeginPopup = function(id) return popup == id; end;
imgui.OpenPopup = function(id) popup = id; end;
imgui.CloseCurrentPopup = function() popup = nil; end;
imgui.SameLine = function() joins = joins + 1; end;
imgui.Checkbox = function(id, t)
    if id:find('##modefloat', 1, true) then
        seen[id] = t[1];
        if want[id] ~= nil then t[1] = want[id]; return true; end
    end
end;
imgui.BeginCombo = function(id, preview)
    if id == 'Default state##modestart' or id == 'Floating menu layout##modelayout' then seen[id] = preview; return true; end
    return false;
end;
imgui.Selectable = function(id) return id == click; end;
imgui.InputText = function(id, t)
    if want[id] then t[1] = want[id]; return true; end
end;
imgui.Button = function(id)
    if id:find('###modefloat_', 1, true) then labels[#labels + 1] = id:match('^(.-)###'); end
    return id == click;
end;
imgui.SmallButton = imgui.Button;

local D = require('dlac\\dispatch');
local T = require('dlac\\ui\\triggersui');
local ui = {};
T.init({ ui = ui, dataDir = dir, jobFile = function() return 'WHM.lua', 'WHM'; end,
    dynamicSetNames = function() return {}; end, staticSetNames = function() return {}; end });
local function edit(button, values)
    click, want, seen, joins = button, values or {}, {}, 0;
    T.render(3, 75);
end
local function draw(button)
    click, labels, joins, draws = button, {}, 0, 0;
    T.renderModeMenu(ui);
    return table.concat(labels, ' | ');
end
local function reload()
    D.reloadTriggers();
    D.dispatch('Default');
end
local floating = 'Show in floating menu##modefloat';
local layout = 'Floating menu layout##modelayout';
files[path('WHM')] = [[return { Modes = {
    ['Idle Gear'] = { values = { 'Refresh', 'Defense', 'Rest' }, bind = '^F3',
        locks = { ['Idle Gear:Refresh'] = { Main = 'Staff' }, ['Idle Gear:Rest'] = { Head = 'Hat' } } },
    DT = { locks = { DT = { Head = 'Tank' } } }, Hidden = {},
} }]];
reload();
check('old files have no menu', draw(), '');
check('no empty window', draws, 0);
edit('edit##trgmedit_Idle Gear');
check('edit starts hidden', seen[floating], false);
edit('Save mode###modego', { [floating] = true });
check('draft only', draw(), '');
check('default layout in editor', seen[layout], 'Vertical');
edit('Commit##trgcommit');
reload();
check('first cycle value on commit', draw(), 'Idle Gear: Refresh');
local modes = D.readTriggersRaw(path('WHM')).Modes;
check('keybind survives edit', modes['Idle Gear'].bind, '^F3');
check('cycle lock survives edit', modes['Idle Gear'].locks['Idle Gear:Refresh'].Main, 'Staff');
edit('edit##trgmedit_DT');
check('separate toggle starts hidden', seen[floating], false);
edit('Save mode###modego', { [floating] = true });
edit('Commit##trgcommit');
reload();
check('toggle lock survives', D.readTriggersRaw(path('WHM')).Modes.DT.locks.DT.Head, 'Tank');
check('sorted and shows off', draw(), 'DT: off | Idle Gear: Refresh');
check('vertical', joins, 0);
edit('Horizontal##modehorizontal');
check('horizontal selection', ui._modeVertical, false);
check('layout change scheduled for save', ui._flagsDirty, true);
edit(nil);
check('horizontal preview', seen[layout], 'Horizontal');
local dispatch, refreshes = D.dispatch, 0;
D.dispatch = function(event, ...)
    if event == 'Default' then refreshes = refreshes + 1; end
    return dispatch(event, ...);
end;
draw('Idle Gear: Refresh###modefloat_idle gear');
check('single gear refresh', refreshes, 1);
check('click advances one', draw(), 'DT: off | Idle Gear: Defense');
check('horizontal', joins, 1);
edit('Vertical##modevertical');
check('vertical selection', ui._modeVertical, true);
draw();
check('vertical again without a commit', joins, 0);
command('/dl mode Idle Gear Rest');
check('external macro updates button', draw(), 'DT: off | Idle Gear: Rest');
draw('Idle Gear: Rest###modefloat_idle gear');
check('wrap', D.modes['idle gear'], 'Refresh');
draw('DT: off###modefloat_dt');
check('toggle on', D.modes.dt, true);
draw('DT: ON###modefloat_dt');
check('off stays clickable', draw(), 'DT: off | Idle Gear: Refresh');
player.MainJob = 'BRD';
check('hide stale job before reload', draw(), '');
reload();
check('job without triggers', draw(), '');
player.MainJob = 'WHM';
reload();
check('return to opted-in job', draw(), 'DT: off | Idle Gear: Refresh');
edit('edit##trgmedit_Idle Gear');
check('edit restores checkbox', seen[floating], true);
edit('x##modevx3');
edit('Save mode###modego', { [floating] = false });
reload();
modes = D.readTriggersRaw(path('WHM')).Modes;
check('removed lock gone', modes['Idle Gear'].locks['Idle Gear:Rest'], nil);
check('other lock intact', modes['Idle Gear'].locks['Idle Gear:Refresh'].Main, 'Staff');
check('unchecked mode omitted', draw(), 'DT: off');
local stamped = require('dlac\\gear\\modeslibrary').applyStamp({ name = 'DT' }, modes, 'overwrite');
check('library keeps job visibility', stamped.DT.floating, true);
edit('edit##trgmedit_DT');
edit('Save mode###modego', { [floating] = false });
edit('Commit##trgcommit');
reload();
check('last unchecked removes menu', draw(), '');
check('window removed', draws, 0);

edit('+ Mode...##trgaddmode');
check('new mode starts hidden', seen[floating], false);
edit('Cycle (list of values)##modekc', { ['##modenm'] = 'Nuking' });
edit('+ value##modevadd', { ['##modevin'] = 'MB' });
edit('+ value##modevadd', { ['##modevin'] = 'Free' });
edit('Create mode###modego', { [floating] = true });
check('uncommitted new mode hidden', draw(), '');
edit('Commit##trgcommit');
reload();
check('opt in when creating', draw(), 'Nuking: MB');
edit('+ Mode...##trgaddmode');
check('reset next new mode', seen[floating], false);
files[path('WHM')] = 'return { Modes = { __internal = { floating = true }, Old = {} } }';
reload();
check('internal fields excluded', draw(), '');
check('no empty window after reload', draws, 0);

local function roundTrip(settings)
    local flags = dofile('gear/syncflags.lua');
    if settings then
        flags.configure({ ui = settings, dataDir = dir, writeFileText = function(p, text) files[p] = text; end });
        flags.saveUiFlags();
        flags = dofile('gear/syncflags.lua');
    end
    local restored = {};
    flags.configure({ ui = restored, dataDir = dir, refreshGear = function() end });
    flags.loadUiFlags();
    return restored;
end
local restored = roundTrip(ui);
check('orientation restored', restored._modeVertical, true);
check('position restored', restored._modePos[2], 45);
check('horizontal survives reload', roundTrip({ _modeVertical = false })._modeVertical, false);
check('first save defaults to vertical', roundTrip({})._modeVertical, true);
files[base .. 'uiflags.lua'] = 'return { debug = false }';
check('older settings default to vertical', roundTrip()._modeVertical, true);
-- AXI-426. Exercise the real popup, including false vs absent on disk.
files[path('WHM')] = 'return { Modes = { LockTP = {}, Weapon = { values = { "A", "B" } } } }';
edit('Revert##trgrevert');
edit('edit##trgmedit_LockTP');
check('legacy shared', seen['Default state##modestart'], 'Shared');
edit('Start OFF##moff');
edit('Save mode###modego');
edit('Commit##trgcommit');
local whm = D.readTriggersRaw(path('WHM')).Modes;
check('explicit false saved', whm.LockTP.startOn, false);
check('cycle no default', whm.Weapon.startOn, nil);
local library = require('dlac\\gear\\modeslibrary');
for _, how in ipairs({ 'append', 'overwrite' }) do
    check('stamp retains start off ' .. how, library.applyStamp({name='LockTP'}, whm, how).LockTP.startOn, false);
end
files[path('RDM')] = [[return { Modes = { LOCKTP = { startOn = true, floating = true },
    Alpha = { startOn = true }, Weapon = { values = { 'A', 'B' }, startOn = false } } }]];
player.MainJob = 'RDM';
reload();
check('RDM starts on', D.modes.locktp, true);
check('sorted default activations', D.modeSeq.alpha < D.modeSeq.locktp, true);
check('cycle ignores toggle setting', D.modes.weapon, 'A');
command('/dl mode LockTP off');
check('manual off', draw(), 'LOCKTP: off');
handlers.packet_in({ id = 0x00B, data = string.char(0,0,0,0,2) });
player.MainJob = 'NON';
reload();
player.MainJob = 'RDM';
handlers.packet_in({id = 0x00A});
reload();
check('zone keeps off', D.modes.locktp, nil);
local beforeSeq = D.modeSeq.alpha;
local restoredEngine = dofile('dispatch.lua');
restoredEngine.dispatch('Default');
check('reload preserves explicit off', restoredEngine.modes.locktp, nil);
check('reload retains activation order', restoredEngine.modeSeq.alpha, beforeSeq);
D = restoredEngine;
player.MainJob = 'WHM';
D.dispatch('Default');
check('WHM starts off', D.modes.locktp, nil);
command('/dl mode LockTP');
check('WHM can toggle', D.modes.locktp, true);
player.MainJob = 'BRD';
reload();
check('missing job releases local value', D.modes.locktp, nil);
command('/dl mode LockTP on');
local sharedSeq = D.modeSeq.locktp;
player.MainJob = 'WHM';
reload();
check('local off overrides shared on', D.modes.locktp, nil);
player.MainJob = 'BRD';
reload();
check('shared on restored', D.modes.locktp, true);
check('shared order restored', D.modeSeq.locktp, sharedSeq);
player.MainJob = 'RDM';
reload();
check('RDM re-entry starts on', D.modes.locktp, true);
command('/dl mode LockTP off');
handlers.packet_in({ id = 0x00B, data = string.char(0,0,0,0,1) });
D.dispatch('Default');
check('no defaults on character select', D.modes.alpha, nil);
handlers.packet_in({id = 0x00A});
reload();
check('fresh login starts on', D.modes.locktp, true);
print('OK -- ' .. checks .. ' mode menu and toggle checks passed');
