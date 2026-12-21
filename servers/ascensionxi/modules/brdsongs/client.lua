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
    c.melodies = nil
    if c.pending then c._abandon(wire.REQUEST, c.pending.seq) end
    c.state, c.detail, c.pending, c.queue, c.ready, c.error = nil, nil, nil, {}, false, nil
    c.after = c._clock() + 2
end

-- Each edit sends a complete pair or mask. Keep the latest unsent version
-- of each row so a fast second click retains the first choice.
local function matches(request, command, target)
    return request and request[1] == command and ((command ~= 2 and command ~= 6) or request[2] == target)
end

function c.preview(command, target)
    for i = #c.queue, 1, -1 do
        if matches(c.queue[i], command, target) then return c.queue[i] end
    end
    if c.pending and matches(c.pending.request, command, target) then return c.pending.request end
end

function c.enqueue(command, target, first, second)
    if command == 6 and (not c.ready or not wire.validTake(first) or (target ~= 0 and not c.melodies)) then return false end
    if command == 5 and not c.detail then return false end
    local request = { command, target, first, second }
    for i, queued in ipairs(c.queue) do
        if matches(queued, command, target) then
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
        if not c.ready then request = { 0 } else request = table.remove(c.queue, 1) end
        if not request then return end
        c.sequence = c.sequence % 255 + 1
        c.pending = { seq = c.sequence, command = request[1], request = request,
            packet = wire.request(c.sequence, request[1], request[2], request[3], request[4]), tries = 0 }
    end
    local pending = c.pending
    if pending.sent and now - pending.sent < 3 then return end
    if pending.tries >= 3 then
        c.melodies = nil
        c._abandon(wire.REQUEST, pending.seq)
        c.pending, c.ready, c.state, c.detail, c.queue = nil, false, nil, nil, {}
        c.error, c.after = 'Bard server did not respond. Retrying shortly.', now + 15
        return
    end
    if c._send(pending.packet) then pending.sent, pending.tries = now, pending.tries + 1 end
end

function c.receive(data)
    if type(data) ~= 'string' or #data < 8 then return false end
    local op, seq, status = data:byte(5, 7)
    if op ~= wire.REQUEST and op ~= wire.STATE then return false end
    local focusReply, melodyReply = false, false
    if op == wire.REQUEST then
        c._received(op, seq)
        if not c.pending or c.pending.seq ~= seq then return true end
        local request = c.pending.request
        focusReply = c.pending.command == 5
        melodyReply = c.pending.command == 6
        c.pending = nil
        if status ~= 0 then
            -- A newer edit of this row may include the refused value.
            if request then
                for i = #c.queue, 1, -1 do
                    if matches(c.queue[i], request[1], request[2]) then table.remove(c.queue, i) end
                end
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
