-- Keep the COM owner with the numeric ImGui handle. A draw can still use
-- the handle after eviction, including when our frame callback runs last.
local function release(tex)
    pcall(function()
        require('ffi').gc(tex, nil)
        tex:Release()
    end)
end

return function()
    local cache = {}
    local entries, oldest, newest, size = {}, nil, nil, 0
    local pending = { {}, {}, {} }
    local bucket = 1

    local function unlink(entry)
        local prev, nextEntry = entry.prev, entry.next
        if prev then prev.next = nextEntry else oldest = nextEntry end
        if nextEntry then nextEntry.prev = prev else newest = prev end
    end

    local function touch(entry)
        entry.prev, entry.next = newest, nil
        if newest then newest.next = entry else oldest = entry end
        newest = entry
    end

    -- A cached miss is also an entry, so broken images cost one lookup.
    function cache.get(key)
        local entry = entries[key]
        if entry and entry ~= newest then
            unlink(entry)
            touch(entry)
        end
        return entry
    end

    function cache.insert(key, texture, handle)
        if size == 512 then
            local victim = oldest
            unlink(victim)
            entries[victim.key] = nil
            if victim.texture then
                local queue = pending[bucket]
                queue[#queue + 1] = victim.texture
            end
        else
            size = size + 1
        end
        local entry = { key = key, texture = texture, handle = handle }
        entries[key] = entry
        touch(entry)
        return handle
    end

    local function drain(queue)
        for i = #queue, 1, -1 do
            release(queue[i])
            queue[i] = nil
        end
    end

    function cache.advance()
        bucket = bucket % #pending + 1
        drain(pending[bucket])
    end

    function cache.release()
        for _, entry in pairs(entries) do
            if entry.texture then release(entry.texture) end
        end
        for _, queue in ipairs(pending) do drain(queue) end
        entries, oldest, newest, size = {}, nil, nil, 0
    end

    return cache
end
