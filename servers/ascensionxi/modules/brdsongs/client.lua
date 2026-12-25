-- One queued mutation at a time, server-authoritative values and shared gate.
local wire = require('dlac\\servers\\ascensionxi\\modules\\brdsongs\\wire')
local c = { state = nil, error = nil, ready = false, sequence = 0, queue = {} }
c._clock = os.clock
c._send = function() return false end
c._received = function() end
c._abandon = function() end
c._notePush = function() end
c._direct = function() end

function c.shutdown()
    local subscribed = c.ready
    c.reset()
    if subscribed then
        c.sequence = c.sequence % 255 + 1
        c._direct(wire.request(c.sequence, 3))
    end
end

function c.reset()
    c.plan, c.power, c.subscribe, c.page = nil, nil, 9, 1
    c.melodies, c.notice = nil, nil
    if c.pending then c._abandon(wire.REQUEST, c.pending.seq) end
    c.state, c.detail, c.pending, c.queue, c.ready, c.error = nil, nil, nil, {}, false, nil
    c.after = c._clock() + 2
end

-- Legacy requests replace a pair. Shared edits are independent per singer,
-- listener and slot, even while the other slot is in flight.
local function matches(request, command, target, singer, slot)
    if command == 8 then
        return request and request[1] == 8 and request[2] == target and request[3] == singer and request[4] == slot
    end
    return request and request[1] == command and ((command ~= 2 and command ~= 6) or request[2] == target)
end

function c.preview(command, target, singer, slot)
    for i = #c.queue, 1, -1 do
        if matches(c.queue[i], command, target, singer, slot) then return c.queue[i] end
    end
    if c.pending and matches(c.pending.request, command, target, singer, slot) then return c.pending.request end
end

-- A template is one ordered operation. Never coalesce a manual edit
-- across it or allow a later editor change to alter a queued request.
function c.applyTemplate(scope, target, rules)
    local templates = require('dlac\\servers\\ascensionxi\\modules\\brdsongs\\templates')
    if not c.ready or not c.plan or not c.power or not templates.valid(rules) then
        c.error = 'Waiting for the shared Bard planner.'
        return false
    end
    if c.pending or #c.queue > 0 then
        c.error = 'Wait for the current song changes, then try again.'
        return false
    end
    c.notice, c.error = nil, nil
    c.queue[1] = { 10, target, scope, templates.copy(rules) }
    return true
end

function c.enqueue(command, target, first, second, family)
    if command == 6 and (not c.ready or not wire.validTake(first) or (target ~= 0 and not c.melodies)) then return false end
    if command == 5 and not c.detail then return false end
    local request = { command, target, first, second, family }
    for i, queued in ipairs(c.queue) do
        if matches(queued, command, target, first, second) then
            c.queue[i] = request
            return true
        end
    end
    if #c.queue >= 22 + #wire.songbook then
        c.error = 'Too many changes. Please try that pick again.'
        return false
    end
    c.queue[#c.queue + 1] = request
    return true
end

function c.pump(wanted)
    if not wanted then
        if c.ready or c.pending then c.reset() end
        return
    end
    local now = c._clock()
    if now < (c.after or 0) then return end
    if not c.pending then
        local request
        if not c.ready then request = { c.subscribe or 9 } else request = table.remove(c.queue, 1) end
        if not request then return end
        c.sequence = c.sequence % 255 + 1
        c.pending = { seq = c.sequence, command = request[1], request = request,
            packet = wire.request(c.sequence, request[1], request[2], request[3], request[4], request[5]), tries = 0 }
    end
    local pending = c.pending
    if pending.sent and now - pending.sent < 3 then return end
    if pending.tries >= 3 then
        c.reset()
        c.error, c.after = 'Bard server did not respond. Retrying shortly.', now + 15
        return
    end
    if c._send(pending.packet) then pending.sent, pending.tries = now, pending.tries + 1 end
end

function c.receive(data)
    if type(data) ~= 'string' or #data < 8 then return false end
    local op, seq, status = data:byte(5, 7)
    if op ~= wire.REQUEST and op ~= wire.STATE then return false end
    local focusReply, melodyReply, planReply = false, false, false
    if op == wire.REQUEST then
        c._received(op, seq)
        if not c.pending or c.pending.seq ~= seq then return true end
        local request = c.pending.request
        focusReply = c.pending.command == 5
        melodyReply = c.pending.command == 6
        planReply = c.pending.command == 8
        c.pending = nil
        if request and request[1] == 10 then
            local body = status == 0 and wire.payload(data)
            if not body or #body ~= 4 or body:byte(1) ~= 0x46 or body:byte(2) > body:byte(3) or body:byte(3) > 18 then
                c.error = 'Template refused. Check the server version and current roster.'
            else
                local changed, matched = body:byte(2, 3)
                c.notice = matched == 0 and 'No matching rows.' or
                    matched == 1 and (changed == 1 and '1 row updated.' or 'No change needed.') or
                    ('%d of %d matching rows changed.'):format(changed, matched)
                c.noticeUntil = c._clock() + 4
                c.error = nil
            end
            return true
        end
        if status ~= 0 then
            if request and (request[1] == 9 or request[1] == 7) and status == 2 then
                c.subscribe = request[1] == 9 and 7 or 0
                return true
            end
            -- A newer edit of this row may include the refused value.
            if request then
                for i = #c.queue, 1, -1 do
                    if matches(c.queue[i], request[1], request[2], request[3], request[4]) then table.remove(c.queue, i) end
                end
            end
            if planReply and status == 2 then
                -- A concurrent claim or party move can invalidate one cell.
                -- Re-read the plan without stalling unrelated queued edits.
                table.insert(c.queue, 1, { c.subscribe or 9 })
                return true
            end
            c.error = 'Bard request refused (' .. status .. ').'
            c.after = c._clock() + 5
            return true
        end
    else
        c._notePush(op, 'bard songs')
        if not c.ready then return true end
    end
    local payload = status == 0 and wire.payload(data) or nil
    if (op == wire.STATE or planReply) and payload and payload:byte(1) == wire.POWER then
        local power = wire.decodePower(payload)
        if power and wire.newer(power.revision, c.power and c.power.revision) then
            c.power, c.error = power, nil
        elseif planReply and not power then
            c.error = 'Invalid Bard power data.'
        end
        return true
    end
    if planReply or (op == wire.STATE and payload and payload:byte(1) == wire.PLAN) then
        local plan = wire.decodePlan(payload)
        if plan and wire.newer(plan.revision, c.plan and c.plan.revision) then
            c.plan, c.error = plan, nil
        elseif planReply and not plan then
            c.error = 'Invalid Bard plan.'
        end
        return true
    end
    if melodyReply then
        c.melodies = wire.decodeMelodies(payload)
        c.error = nil
        if not c.melodies then c.error = 'Invalid melody reply.' end
        return true
    end
    if focusReply or (op == wire.STATE and payload and payload:byte(1) == wire.DETAIL) then
        local detail = wire.decodeDetail(payload)
        local previous = c.detail and c.detail.revision
        if detail and detail.revision ~= previous and wire.newer(detail.revision, previous) then
            detail.received = c._clock()
            c.detail = detail
            c.error = nil
        elseif focusReply and not detail then
            c.detail, c.error = nil, 'Invalid Bard selection reply.'
        end
        return true
    end
    local state = wire.decode(payload)
    if not state then
        c.error, c.after = 'Invalid Bard state.', c._clock() + 5
        return true
    end
    if wire.newer(state.revision, c.state and c.state.revision) then
        c.state, c.ready, c.error = state, true, nil
    end
    return true
end

return c
