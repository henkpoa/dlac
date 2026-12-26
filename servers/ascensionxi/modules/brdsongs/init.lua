-- AscensionXI Bard selector. /dl bard toggles the helper window.
local base = 'dlac\\servers\\ascensionxi\\modules\\brdsongs\\'
local client = require(base .. 'client')
local editor = require(base .. 'editor')
local mini = require(base .. 'mini')
local gauges = require('dlac\\servers\\ascensionxi\\gauges')
local cfg, loadSettings, saveSettings = gauges.bind('BRD')
require('dlac\\gear\\serverpack').provide('brdGauge', cfg)
local transport = require('dlac\\servers\\ascensionxi\\transport')
local imgui = require('imgui')
local hud = require('dlac\\feature\\gamehud')
client._clock, client._received = transport._clock, transport.received
client._abandon, client._notePush = transport.abandon, transport.notePush
client._send = function(packet) return transport.send(packet, 'bard songs') end
client._direct = function(packet) AshitaCore:GetPacketManager():AddOutgoingPacket(0x1E0, packet) end
local shown = { true }
local expanded, pressed = false, false
local demo

-- Only the new Bard server supplies native MP. In the era race table,
-- Elvaan and Galka change slope at 31 as well as 61.
require('dlac\\gear\\serverpack').provide('mainMP', function(race, job, level)
    if job ~= 10 or not client.detail then return end
    local early = math.min(level - 1, 29)
    local late = math.max(0, level - 60)
    if race == 8 then return 6, 4 + early + late end
    if race == 3 or race == 4 then
        local middle = math.max(0, math.min(level, 60) - 30)
        return 6, 8 + early * 2 + middle * 3 + late
    end
    return 6 -- Paladin's F grade
end)

local function try(name)
    local ok, m = pcall(require, name)
    return (ok and type(m) == 'table') and m or nil
end

-- This window draws from its own present hook, outside gearui's frame, so it
-- opens the same theme and UI-scale brackets gearui puts around dlac's windows.
local style, scale = try('dlac\\ui\\uistyle'), try('dlac\\ui\\uiscale')
local function px(n) return scale and scale.px(n) or n end

local function isBard()
    local ok, job = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer():GetMainJob() end)
    return ok and job == 10
end
local function tip(text)
    if imgui.IsItemHovered() then imgui.SetTooltip((text:gsub('%%', '%%%%'))) end
end
local function drawBody()
    local player = AshitaCore:GetMemoryManager():GetPlayer()
    local level = player.GetMainJobLevel and player:GetMainJobLevel() or 0
    local s = math.max(px(100) / 100, imgui.GetFontSize() / 18)
    if demo and demo.advance then demo.advance(client._clock()) end
    if not demo and cfg.path and client.bookPath ~= cfg.path then
        local dir = require('dlac\\lib\\statefile').charDir()
        if dir then
            client.book = require(base .. 'templates').load(dir .. 'brdtemplates.lua')
            client.bookPath = cfg.path
        end
    end
    if editor.draw(imgui, demo or client, s, level) then
        expanded, pressed = false, false
    end
end
local function drawMini()
    local x, y = imgui.GetCursorScreenPos()
    if type(x) == 'table' then y = x[2] or x.y; x = x[1] or x.x end
    local font = imgui.GetFontSize()
    local s = math.max(px(100) / 100, font / 18) * cfg.scale
    local w, h, countWidth = mini.size(s, font, cfg.compact, imgui.CalcTextSize)
    -- Dummy leaves the background draggable. Only a stationary release opens it.
    imgui.Dummy({ w, h })
    local hovered = imgui.IsItemHovered()
    if imgui.IsMouseClicked(0) then pressed = hovered end
    if pressed and imgui.IsMouseDragging(0) then pressed = false end
    if imgui.IsMouseReleased(0) then
        expanded, pressed = pressed and hovered, false
    end
    local source = demo or client
    local state, detail = source.state, source.detail
    mini.panel(imgui.GetWindowDrawList(), imgui.GetColorU32, x, y, w, h, font,
        state, detail, hovered, source.error ~= nil, cfg.compact, countWidth)
    if hovered then
        local hint = source.error or (state and state.active and mini.hint(state, detail) or 'Bard songs')
        tip((demo and 'Demo\n' or '') .. hint .. '\nClick to open.' .. (cfg.locked and not demo and '' or ' Drag to move.'))
    end
end
local function flag(name) return rawget(_G, 'ImGuiWindowFlags_' .. name) or 0 end
local function drawWindow()
    local flags = flag('AlwaysAutoResize') + flag('NoCollapse') + flag('NoFocusOnAppearing')
        + flag('NoTitleBar') + flag('NoBackground') + flag('NoResize')
    if not expanded then flags = flags + flag('NoScrollbar') end
    if cfg.locked and not demo then flags = flags + flag('NoMove') end
    local title = demo and 'dlac -- Bard Demo##dlac_bard_demo' or 'dlac -- Bard Songs##dlac_bard'
    if imgui.Begin(title, shown, flags) then
        local ok, err = pcall(expanded and drawBody or drawMini)
        if not ok then pcall(imgui.TextColored, { 1, .52, .41, 1 }, 'render error: ' .. tostring(err)) end
    end
    imgui.End()
    if not shown[1] then shown[1], expanded, pressed = true, false, false end
end
-- The style and font stacks are shared with every other addon, so both
-- brackets close on every path, an error in the draw included.
local function render()
    if not isBard() then
        if demo then demo, expanded, pressed = nil, false, false end
        return
    end
    -- Only explicit recording scenes stay visible with Scroll Lock.
    if hud.hidden() and not (demo and demo.capture) then return end
    loadSettings()
    if not cfg.shown and not demo then return end
    if scale then pcall(scale.frameBegin) end
    local themed = style ~= nil and style.push()
    pcall(drawWindow)
    if themed then style.pop() end
    if scale then pcall(scale.frameEnd) end
end
ashita.events.register('packet_in', 'dlac_axi_bard_packet', function(e)
    if e.id == 0x00A or e.id == 0x00B then
        client.reset()
        client.book, client.bookPath = nil, nil
        expanded, pressed, demo = false, false, false
        return
    end
    if e.id == 0x1E0 and client.receive(e.data_modified or e.data) then e.blocked = true end
end)
ashita.events.register('command', 'dlac_axi_bard_command', function(e)
    local command = tostring(e.command or ''):lower():match('^%s*(.-)%s*$')
    local args = command:match('^/dl%s+(.+)$') or command:match('^/dlac%s+(.+)$')
    if not args then return end
    if args ~= 'bard' then
        if args ~= 'gauge' and not args:match('^gauge%s') then return end
        if not isBard() then return end
    end
    e.blocked = true
    loadSettings()
    local word, rest = args:match('^gauge%s+(%S+)%s*(.*)$')
    if not word or word == 'toggle' or word == 'show' or word == 'hide' then
        cfg.shown = word == 'show' or (word ~= 'hide' and not cfg.shown)
        expanded, pressed, demo = false, false, false
    elseif word == 'compact' or word == 'standard' then
        cfg.compact = word == 'compact'
    elseif word == 'lock' or word == 'unlock' then
        cfg.locked = word == 'lock'
    elseif word == 'scale' and tonumber(rest) then
        cfg.scale = gauges.scale(tonumber(rest))
    elseif word == 'status' or word == 'scale' then
        print(string.format('[dlac] BRD gauge: %s, %s, %s, scale %.2f.',
            cfg.shown and 'shown' or 'hidden', cfg.locked and 'locked' or 'unlocked',
            cfg.compact and 'compact' or 'standard', cfg.scale))
        return
    elseif word == 'demo' then
        if rest == 'off' or (rest == '' and demo) then
            demo, expanded, pressed = nil, false, false
            return
        end
        local scene = require(base .. 'demo').make(rest, client._clock())
        if not scene then
            print('[dlac] /dl gauge demo [party|alliance|gap|power|afo|loop|off]')
            return
        end
        scene.capture = rest ~= ''
        if not demo then print('[dlac] Bard demo. Edits stay here. Use /dl gauge demo off to return.') end
        demo, expanded, pressed = scene, scene.capture, false
        return
    else
        print('[dlac] BRD gauge: /dl gauge [show|hide|lock|unlock|compact|standard|scale N|demo|status]')
        return
    end
    saveSettings()
end)
ashita.events.register('d3d_present', 'dlac_axi_bard_draw', render)
ashita.events.register('unload', 'dlac_axi_bard_unload', client.shutdown)
return { pump = function() client.pump(isBard()) end, _render = render }
