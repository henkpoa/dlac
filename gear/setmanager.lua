-- setmanager.lua — read/edit LuAshitacast dynamic sets inside <JOB>.lua files.
-- Used by the gearui Sets tab to COMMIT (write/replace) or DELETE a dynamic set,
-- preserving the rest of the file (comments, other sets, handlers) untouched.
--
-- A dynamic set lives in `sets.Dynamic.<SetName>` and is a map of slot -> ordered
-- list of gear refs; LuAshitacast's BuildDynamicSets picks the best-by-level and
-- flattens it to `sets.<SetName>`. We rewrite only the target set's block.
--
-- The GUI passes an ORDERED `slots` structure it already knows the paths for:
--   slots = {
--     { name = 'Main', items = {
--         { path = 'gear.Main.Club.MapleWand_1' },
--         { path = 'gear.Main.Club.YewWand_1', minLevel = 18 },
--         { path = 'gear.Body.IllusionistsGarb', minLevel = 61, maxLevel = 75 },
--     }},
--     { name = 'Head', items = { { path = 'gear.Head.PoetsCirclet' } }},
--     ...
--   }
-- `path` is rendered verbatim (the GUI builds it from the item's slot/category/key;
-- for Ring1/Ring2 -> gear.Ring.X, Ear1/Ear2 -> gear.Ear.X). min/maxLevel optional.
-- Type automations ride the same wrapper: autoType = 'AutoAcc' plus its
-- removePrio (release order) and acc (the piece's baked ACC for the engine).
-- The Dual Wield gear rule rides it too: dw = true (a candidate only while
-- the trait is up -- gated at flatten time by utils.slotLadder). So does a
-- stance gate: stance = 'Composure', or a list = any of them (AscensionXI).

local M = {};

local loadstring = loadstring or load;   -- LuaJIT / Lua 5.5 compat

----------------------------------------------------------------------
-- file io
----------------------------------------------------------------------
local function readFile(p)
    local f = io.open(p, 'r'); if f == nil then return nil; end
    local t = f:read('*a'); f:close(); return t;
end
local function writeFile(p, t)
    local f = io.open(p, 'w'); if f == nil then return false; end
    f:write(t); f:close(); return true;
end

-- LuaAshitacast's gState inside a profile, else the party manager (dlac addon context).
-- Returns the character's config dir, or nil if not logged in.
local function profileDir()
    local name, id;
    if gState ~= nil and gState.PlayerName ~= nil and gState.PlayerId ~= nil then
        name, id = gState.PlayerName, gState.PlayerId;
    else
        pcall(function()
            local party = AshitaCore:GetMemoryManager():GetParty();
            name = party:GetMemberName(0);
            id   = party:GetMemberServerId(0);
            if name == '' then name = nil; end
        end);
    end
    if name == nil or id == nil then return nil; end
    return string.format('%sconfig\\addons\\luashitacast\\%s_%u\\', AshitaCore:GetInstallPath(), name, id);
end
M.jobPath = function(job) local d = profileDir(); return d and (d .. job .. '.lua') or nil; end

----------------------------------------------------------------------
-- pure text helpers (offline-testable; no globals)
----------------------------------------------------------------------
local function splitLines(text)
    local nl = text:find('\r\n', 1, true) and '\r\n' or '\n';
    local lines, start = {}, 1;
    while true do
        local s, e = text:find(nl, start, true);
        if not s then lines[#lines + 1] = text:sub(start); break; end
        lines[#lines + 1] = text:sub(start, s - 1);
        start = e + 1;
    end
    return lines, nl;
end

local function renderItem(it)
    if it.minLevel == nil and it.maxLevel == nil and it.mode == nil and it.stance == nil
       and it.dw == nil and it.autoType == nil then
        return string.rep(' ', 16) .. it.path .. ',';   -- no rules -> bare gear ref
    end
    local parts = { 'gear = ' .. it.path };
    if it.minLevel ~= nil then parts[#parts + 1] = 'minLevel = ' .. tostring(it.minLevel); end
    if it.maxLevel ~= nil then parts[#parts + 1] = 'maxLevel = ' .. tostring(it.maxLevel); end
    if it.dw ~= nil then parts[#parts + 1] = 'dw = true'; end   -- Dual Wield gear rule
    -- mode and stance gates: a string, or a list = OR (any one active)
    for _, field in ipairs({ 'mode', 'stance' }) do
        local g = it[field];
        if type(g) == 'table' then
            local qs = {};
            for _, m in ipairs(g) do qs[#qs + 1] = string.format('%q', tostring(m)); end
            parts[#parts + 1] = field .. ' = { ' .. table.concat(qs, ', ') .. ' }';
        elseif g ~= nil then
            parts[#parts + 1] = string.format('%s = %q', field, tostring(g));
        end
    end
    if it.autoType ~= nil then                           -- Type automation (AutoAcc)
        parts[#parts + 1] = string.format('autoType = %q', tostring(it.autoType));
        if it.removePrio ~= nil then parts[#parts + 1] = 'removePrio = ' .. tostring(it.removePrio); end
        if it.acc ~= nil then parts[#parts + 1] = 'acc = ' .. tostring(it.acc); end
    end
    return string.rep(' ', 16) .. '{' .. table.concat(parts, ', ') .. '},';
end

-- A set name only serializes as a BARE key when it is a legal Lua identifier;
-- anything else ("Midcast_STR-VIT", a name with a space, a keyword) must be
-- bracket-quoted or commitSet's parse check rejects the whole edit. The field
-- bug: a dashed name rendered bare -> 'edit would not parse' on every commit.
local LUA_KEYWORD = {
    ['and'] = true, ['break'] = true, ['do'] = true, ['else'] = true, ['elseif'] = true,
    ['end'] = true, ['false'] = true, ['for'] = true, ['function'] = true, ['goto'] = true,
    ['if'] = true, ['in'] = true, ['local'] = true, ['nil'] = true, ['not'] = true,
    ['or'] = true, ['repeat'] = true, ['return'] = true, ['then'] = true, ['true'] = true,
    ['until'] = true, ['while'] = true,
};
local function renderKey(name)
    name = tostring(name);
    if name:match('^[%a_][%w_]*$') ~= nil and not LUA_KEYWORD[name] then return name; end
    return string.format('[%q]', name);
end
M.renderKey = renderKey;

-- A Dynamic example in a comment must neither receive a helper field nor
-- satisfy a reference check. Use the same skip rule for finding keys and
-- walking the braces (including Lua's long strings and block comments).
local function skipLiteral(text, i)
    local c = text:sub(i, i);
    if c == '"' or c == "'" then
        i = i + 1;
        while i <= #text do
            local d = text:sub(i, i);
            if d == '\\' then i = i + 2;
            elseif d == c then return i + 1;
            else i = i + 1; end
        end
        return i;
    end
    local comment = c == '-' and text:sub(i + 1, i + 1) == '-';
    if comment then i = i + 2; elseif c ~= '[' then return nil; end
    local eq = text:match('^%[(=*)%[', i);
    if eq then
        local _, last = text:find(']' .. eq .. ']', i + 2 + #eq, true);
        return (last or #text) + 1;
    end
    if comment then return text:find('\n', i, true) or #text + 1; end
end

local function findCode(text, pat, start)
    local i = start or 1;
    local s, e = text:find(pat, i);
    while s do
        local q = text:find("[\"'%[%-]", i);
        if not q or q >= s then return s, e; end
        i = skipLiteral(text, q) or q + 1;
        if i > s then s, e = text:find(pat, i); end
    end
end

local function findDynamic(text)
    return findCode(text, '%f[%w_]Dynamic%s*=%s*{');
end

-- Find `setName`'s assignment at/after byte `init`: the bare form (Name = {)
-- OR the bracket-quoted form (['Name'] = { / ["Name"] = {), whichever occurs
-- FIRST. Both forms must be sought -- a pre-fix file holds bare keys, a
-- post-fix commit of a dashed name writes the bracket form. Returns ss, se
-- (match start, byte index of the '{') or nil.
local function findSetKey(text, setName, init)
    local esc = setName:gsub('(%W)', '%%%1');
    local ss, se = findCode(text, '%f[%w_]' .. esc .. '%s*=%s*{', init);
    local bs, be = findCode(text, '%[%s*[\'"]' .. esc .. '[\'"]%s*%]%s*=%s*{', init);
    if ss == nil then return bs, be; end
    if bs == nil then return ss, se; end
    if bs < ss then return bs, be; end
    return ss, se;
end

-- returns an array of lines (no newline chars) for the whole set block at indent 8.
M.renderSetLines = function(setName, slots)
    local L = {};
    L[#L + 1] = string.rep(' ', 8) .. renderKey(setName) .. ' = {';
    for _, slot in ipairs(slots) do
        if slot.items and #slot.items > 0 then
            L[#L + 1] = string.rep(' ', 12) .. slot.name .. ' = {';
            for _, it in ipairs(slot.items) do L[#L + 1] = renderItem(it); end
            L[#L + 1] = string.rep(' ', 12) .. '},';
        end
    end
    L[#L + 1] = string.rep(' ', 8) .. '},';
    return L;
end

-- brace-aware scanner: from the '{' at byte index i, return the matching '}' byte
-- index, skipping Lua line/block comments and quoted strings. Robust to any
-- indentation or tabs (the line-indent heuristic broke on tab-indented files).
local function matchBrace(text, i)
    local n = #text; local depth = 0;
    while i <= n do
        local c = text:sub(i, i);
        if c == '-' or c == '"' or c == "'" or c == '[' then
            i = skipLiteral(text, i) or i + 1;
        elseif c == '{' then depth = depth + 1; i = i + 1;
        elseif c == '}' then
            depth = depth - 1;
            if depth == 0 then return i; end
            i = i + 1;
        else i = i + 1; end
    end
    return nil;
end

-- A Planner import replaces a few slot VALUES in an existing Dynamic Set.
-- Work only at the two named table levels. A nested Head must not count as a
-- set named Head. Keep untouched candidates, wrappers, comments and unknown
-- slot names verbatim. Decline computed keys and other shapes we cannot edit.
local function fields(text, open)
    local i, out = open + 1, {};
    local function spaces()
        repeat
            i = text:match('^%s*()', i);
            if text:sub(i, i + 1) ~= '--' then break; end
            i = skipLiteral(text, i);
        until i > #text;
    end
    while i <= #text do
        spaces();
        if text:sub(i, i) == '}' then return out; end
        local key, after = text:match('^([%a_][%w_]*)()', i);
        if key then i = after;
        elseif text:sub(i, i) == '[' then
            i = i + 1;
            spaces();
            if not text:sub(i, i):match('["\']') then break; end
            local finish = skipLiteral(text, i);
            -- Only decode the single quoted token, never run the sets file.
            local literal = loadstring('return ' .. text:sub(i, finish - 1));
            if not literal then break; end
            key, i = literal(), finish;
            spaces();
            if text:sub(i, i) ~= ']' then break; end
            i = i + 1;
        else break; end
        if out[key] then return nil, 'duplicate key in sets file: ' .. key; end
        spaces();
        if text:sub(i, i) ~= '=' then break; end
        i = i + 1;
        spaces();
        local start = i;
        if text:sub(i, i) == '{' then
            local last = matchBrace(text, i);
            if not last then break; end
            i = last + 1;
        else
            -- A simple non-table field can be preserved, never overwritten.
            i = skipLiteral(text, i) or text:match('^[%w_%.]+()', i);
            if not i then break; end
        end
        out[key] = { start = start, finish = i - 1 };
        spaces();
        local c = text:sub(i, i);
        if c == '}' then return out; end
        if c ~= ',' and c ~= ';' then break; end
        i = i + 1;
    end
    return nil, 'cannot safely edit this Dynamic table. Use literal field names and slot tables.';
end

local function locatePlan(text, name)
    local _, open = findDynamic(text);
    if not open then return nil, 'no Dynamic table in sets file'; end
    local all, err = fields(text, open);
    if not all then return nil, err; end
    if not all[name] then return { open = open }; end
    local set = all[name].start;
    if text:sub(set, set) ~= '{' then return nil, 'the existing set is not a literal table'; end
    local slots, serr = fields(text, set);
    if not slots then return nil, serr; end
    return { open = set, slots = slots };
end

function M.splicePlannedSlots(text, name, slots)
    local at, err = locatePlan(text, name);
    if not at then return nil, err; end
    local nl = text:find('\r\n', 1, true) and '\r\n' or '\n';
    local insert = {};
    if not at.slots then
        insert = M.renderSetLines(name, slots);
    else
        local changes = {};
        for _, slot in ipairs(slots) do
            local field = at.slots[slot.name];
            local lines = M.renderSetLines(name, { slot });
            local block = table.concat(lines, nl, 2, #lines - 1);
            if not field then
                insert[#insert + 1] = block;
            else
                if text:sub(field.start, field.start) ~= '{' then
                    return nil, 'cannot replace non-table slot ' .. slot.name;
                end
                changes[#changes + 1] = { field = field, value = block:sub(block:find('{', 1, true), -2) };
            end
        end
        table.sort(changes, function(a, b) return a.field.start > b.field.start; end);
        for _, c in ipairs(changes) do
            text = text:sub(1, c.field.start - 1) .. c.value .. text:sub(c.field.finish + 1);
        end
    end
    if #insert > 0 then
        text = text:sub(1, at.open) .. nl .. table.concat(insert, nl) .. text:sub(at.open + 1);
    end
    return text, at.slots and 'updated planned slots' or 'created set';
end

local function byteToLine(text, idx)
    local _, n = text:sub(1, idx):gsub('\n', '');
    return n + 1;
end

-- Replace or insert a set. returns newText, 'replaced'|'inserted' | nil, errmsg
M.spliceSet = function(fileText, setName, slots)
    local lines, nl = splitLines(fileText);
    local ds, de = findDynamic(fileText);
    if not ds then return nil, 'could not locate sets.Dynamic block'; end
    local dynClose = matchBrace(fileText, de);
    if not dynClose then return nil, 'sets.Dynamic block is not closed'; end
    local block = M.renderSetLines(setName, slots);
    local ss, se = findSetKey(fileText, setName, ds);
    local out = {};
    if ss and ss < dynClose then
        local setClose = matchBrace(fileText, se);
        if not setClose then return nil, 'set block not closed: ' .. setName; end
        local setOpenLine = byteToLine(fileText, se);
        local setCloseLine = byteToLine(fileText, setClose);
        for i = 1, setOpenLine - 1 do out[#out + 1] = lines[i]; end
        for _, b in ipairs(block) do out[#out + 1] = b; end
        for i = setCloseLine + 1, #lines do out[#out + 1] = lines[i]; end
        return table.concat(out, nl), 'replaced';
    else
        -- Insert as the FIRST set (right after the `Dynamic = {` line). The block's own
        -- trailing `},` then separates it from the next set. Appending at the end could
        -- instead follow a set whose final `}` lacks a comma -> parse error.
        local dynOpenLine = byteToLine(fileText, de);
        for i = 1, dynOpenLine do out[#out + 1] = lines[i]; end
        for _, b in ipairs(block) do out[#out + 1] = b; end
        for i = dynOpenLine + 1, #lines do out[#out + 1] = lines[i]; end
        return table.concat(out, nl), 'inserted';
    end
end

-- Copy one set's block from one sets file's text into another's -- the "include
-- the set if it isn't there" half of the Triggers tab's rule copy (2026-08-02).
--
-- VERBATIM, and that is the design: re-rendering through renderSetLines would
-- round-trip every entry through the WRITER's vocabulary, so an entry shape it
-- does not know (or a comment the player wrote inside the block) would be quietly
-- rewritten on the way. A copy must move what is actually there.
--
-- Refuses when the destination already holds that name -- "if not present" is the
-- whole contract and this never overwrites -- and refuses a name the source does
-- not hold. Returns newText, 'copied' | nil, errmsg ('already there' for the
-- collision, which the caller reads as "nothing to do", not as a failure).
M.copySetText = function(srcText, dstText, setName)
    if type(srcText) ~= 'string' or type(dstText) ~= 'string'
       or type(setName) ~= 'string' or setName == '' then return nil, 'bad args'; end
    local sds, sde = findDynamic(srcText);
    if not sds then return nil, 'the source file has no sets.Dynamic block'; end
    local srcDynClose = matchBrace(srcText, sde);
    if not srcDynClose then return nil, 'the source sets.Dynamic block is not closed'; end
    local ss, se = findSetKey(srcText, setName, sds);
    if not ss or ss > srcDynClose then return nil, 'this job has no set named ' .. setName; end
    local setClose = matchBrace(srcText, se);
    if not setClose then return nil, 'source set block not closed: ' .. setName; end

    local dds, dde = findDynamic(dstText);
    if not dds then return nil, 'the destination file has no sets.Dynamic block'; end
    local dstDynClose = matchBrace(dstText, dde);
    if not dstDynClose then return nil, 'the destination sets.Dynamic block is not closed'; end
    local dss = findSetKey(dstText, setName, dds);
    if dss ~= nil and dss < dstDynClose then return nil, 'already there'; end

    -- The block, whole lines, exactly as written. A set sharing its line with the
    -- Dynamic opener would take that line with it -- refuse instead of mangling
    -- (the canonical writer always gives a set its own lines).
    local sLines = splitLines(srcText);
    local openLine, closeLine = byteToLine(srcText, se), byteToLine(srcText, setClose);
    if openLine <= byteToLine(srcText, sde) then
        return nil, setName .. ' shares a line with the Dynamic block -- copy it by hand';
    end
    local block = {};
    for i = openLine, closeLine do block[#block + 1] = sLines[i]; end
    -- ...and it must end in a comma, or the key after it runs straight into it.
    if block[#block]:match(',%s*$') == nil then block[#block] = block[#block] .. ','; end

    -- Insert as the FIRST set, spliceSet's rule: appending at the end could follow
    -- a final `}` that carries no comma -> parse error.
    local dLines, nl = splitLines(dstText);
    local dynOpenLine = byteToLine(dstText, dde);
    local out = {};
    for i = 1, dynOpenLine do out[#out + 1] = dLines[i]; end
    for _, b in ipairs(block) do out[#out + 1] = b; end
    for i = dynOpenLine + 1, #dLines do out[#out + 1] = dLines[i]; end
    return table.concat(out, nl), 'copied';
end

-- Does this sets file's Dynamic block hold `setName`? The Sets tab's "Copy to"
-- job list asks it once per job, to mark the jobs a copy would REPLACE rather
-- than add to. The writers' own key rule (findSetKey: bare or bracket-quoted),
-- so it answers exactly what spliceSet will do. Pure; false on anything unreadable.
M.hasSetText = function(fileText, setName)
    if type(fileText) ~= 'string' or type(setName) ~= 'string' or setName == '' then return false; end
    local ds, de = findDynamic(fileText);
    if not ds then return false; end
    local dynClose = matchBrace(fileText, de);
    if not dynClose then return false; end
    local ss = findSetKey(fileText, setName, ds);
    return ss ~= nil and ss < dynClose;
end

-- One optional field beside Dynamic, in this job's own profile file. The
-- helper stores names, never a second copy of the gear. An equipment export,
-- a profile clone and a job swap therefore have no extra file to coordinate.
local function helperField(plan, nl)
    if plan == nil then return ''; end
    if type(plan) ~= 'table' or type(plan.source) ~= 'string' or type(plan.enabled) ~= 'table' then return nil; end
    local names = {};
    for name, enabled in pairs(plan.enabled) do
        if type(name) ~= 'string' or enabled ~= true or name == plan.source then return nil; end
        names[#names + 1] = string.format('[%q] = true', name);
    end
    table.sort(names);
    return ',' .. nl .. string.format('    SharedAutoAcc = { source = %q, enabled = { %s } }',
        plan.source, table.concat(names, ', '));
end

function M.sharedAutoAccText(text, previous, plan)
    local _, de = findDynamic(text);
    local last = de and matchBrace(text, de);
    if not last then return nil, 'could not locate the Dynamic table'; end
    local nl = text:find('\r\n', 1, true) and '\r\n' or '\n';
    local old, new = helperField(previous, nl), helperField(plan, nl);
    if not old or not new then return nil, 'invalid shared AutoAcc choices'; end
    -- Replace only the exact field this editor read. Leave hand-edited or
    -- concurrently changed data intact and let the player reload.
    local tail = text:sub(last + 1);
    if tail:sub(1, #old) ~= old or findCode(tail, '%f[%w_]SharedAutoAcc%s*=', #old + 1)
        or findCode(text:sub(1, de), '%f[%w_]SharedAutoAcc%s*=') then
        return nil, 'shared AutoAcc data changed or was hand-edited. Reload sets and check the file.';
    end
    if plan then
        if not M.hasSetText(text, plan.source) then return nil, 'save the source set first'; end
        for name in pairs(plan.enabled) do
            if not M.hasSetText(text, name) then return nil, 'save the receiving set first: ' .. name; end
        end
    end
    return text:sub(1, last) .. new .. tail:sub(#old + 1);
end

-- A rename or deletion edits references in the SAME backup and write.
local function relinkHelper(text, plan, old, new)
    if not plan then return text; end
    if plan.source == old and new == nil then return M.sharedAutoAccText(text, plan, nil); end
    local nextPlan = { source = plan.source == old and new or plan.source, enabled = {} };
    for name in pairs(plan.enabled) do
        if name ~= old then nextPlan.enabled[name] = true;
        elseif new then nextPlan.enabled[new] = true; end
    end
    return M.sharedAutoAccText(text, plan, nextPlan);
end

-- Rename a set IN TEXT: re-key its block (bare or bracket-quoted, whichever
-- the file holds), content and indentation untouched -- the new key renders
-- through renderKey so a dashed/keyword name bracket-quotes itself. Refuses
-- when the new name already keys a set in Dynamic. Returns newText,
-- 'renamed' | nil, errmsg.
M.renameSetText = function(fileText, oldName, newName, plan)
    local ds, de = findDynamic(fileText);
    if not ds then return nil, 'could not locate sets.Dynamic block'; end
    local dynClose = matchBrace(fileText, de);
    if not dynClose then return nil, 'sets.Dynamic block is not closed'; end
    local ns = findSetKey(fileText, newName, ds);
    if ns ~= nil and ns < dynClose then
        return nil, string.format('a set named %q already exists', tostring(newName));
    end
    local ss, se = findSetKey(fileText, oldName, ds);
    if not ss or ss > dynClose then return nil, 'set not found: ' .. tostring(oldName); end
    -- ss..se spans `Old = {` (or the bracket form) -- swap just the key part.
    local text = fileText:sub(1, ss - 1) .. renderKey(newName) .. ' = {' .. fileText:sub(se + 1);
    local updated, err = relinkHelper(text, plan, oldName, newName);
    return updated, err or 'renamed';
end

-- Delete a named set. returns newText, 'deleted' | nil, errmsg
M.deleteSetText = function(fileText, setName, plan)
    local lines, nl = splitLines(fileText);
    local ds, de = findDynamic(fileText);
    if not ds then return nil, 'could not locate sets.Dynamic block'; end
    local dynClose = matchBrace(fileText, de);
    if not dynClose then return nil, 'sets.Dynamic block is not closed'; end
    local ss, se = findSetKey(fileText, setName, ds);
    if not ss or ss > dynClose then return nil, 'set not found: ' .. tostring(setName); end
    local setClose = matchBrace(fileText, se);
    if not setClose then return nil, 'set block not closed: ' .. setName; end
    local setOpenLine = byteToLine(fileText, se);
    local setCloseLine = byteToLine(fileText, setClose);
    local out = {};
    for i = 1, setOpenLine - 1 do out[#out + 1] = lines[i]; end
    for i = setCloseLine + 1, #lines do out[#out + 1] = lines[i]; end
    local updated, err = relinkHelper(table.concat(out, nl), plan, setName, nil);
    return updated, err or 'deleted';
end

----------------------------------------------------------------------
-- Handler shims (trigger dispatch, ADR 0002): analyze & repair <JOB>.lua.
-- Pure text functions (offline-testable) + a safe file wrapper below.
--
-- Setup uses these to CONVERT any player's existing profile in place:
--   * detect the profile table (`return <var>`) and the dlac utils require var
--   * for each handler: exists? has utils.dispatch('<H>')? is it the LAST statement?
--   * repair: insert the require if absent, APPEND the dispatch call at the end of
--     an existing handler (the player's own logic always runs first -- never edited,
--     never removed), create missing handlers whole, move only OUR standalone
--     dispatch line when it isn't last. Idempotent: a healthy file is untouched.
----------------------------------------------------------------------
M.HANDLERS = { 'Default', 'Precast', 'Midcast', 'Ability', 'Item', 'Weaponskill', 'Preshot', 'Midshot' };

-- From byte index i inside a function body (depth 1), return the byte index of the
-- matching `end` keyword. Token-walks the source, skipping comments and strings, and
-- counting block keywords: function/if/do/repeat open; end/until close. (for/while
-- don't open -- their `do` does; elseif/else/then are neutral.)
local function findFunctionEnd(text, i)
    local n = #text;
    local depth = 1;
    while i <= n do
        local c = text:sub(i, i);
        if c == '-' and text:sub(i + 1, i + 1) == '-' then
            local eq = text:match('^%[(=*)%[', i + 2);
            if eq ~= nil then                                   -- block comment --[[ / --[==[
                local close = ']' .. eq .. ']';
                local e = text:find(close, i + 4 + #eq, true);
                i = e and (e + #close) or (n + 1);
            else                                                -- line comment
                local e = text:find('\n', i + 2, true);
                i = e or (n + 1);
            end
        elseif c == '"' or c == "'" then
            local q = c; i = i + 1;
            while i <= n do
                local d = text:sub(i, i);
                if d == '\\' then i = i + 2;
                elseif d == q then i = i + 1; break;
                else i = i + 1; end
            end
        elseif c == '[' and text:match('^%[(=*)%[', i) ~= nil then   -- long string
            local eq = text:match('^%[(=*)%[', i);
            local close = ']' .. eq .. ']';
            local e = text:find(close, i + 2 + #eq, true);
            i = e and (e + #close) or (n + 1);
        elseif c:match('[%a_]') then
            local word = text:match('^[%w_]+', i);
            if word == 'function' or word == 'if' or word == 'do' or word == 'repeat' then
                depth = depth + 1;
            elseif word == 'end' or word == 'until' then
                depth = depth - 1;
                if depth == 0 then return i; end
            end
            i = i + #word;
        else
            i = i + 1;
        end
    end
    return nil;
end

-- Find pat, skipping matches that sit inside a line comment. A commented-out
-- definition ("-- profile.HandleX = function()") is dead code: matching it made
-- findFunctionEnd start inside the comment and walk to EOF -> 'unparsable',
-- which blocked Setup on profiles with old handlers commented out.
local function findUncommented(text, pat, init)
    local s, e = text:find(pat, init);
    while s ~= nil do
        local ls = s;
        while ls > 1 and text:sub(ls - 1, ls - 1) ~= '\n' do ls = ls - 1; end
        if text:sub(ls, s - 1):find('%-%-') == nil then return s, e; end
        s, e = text:find(pat, e + 1);
    end
    return nil;
end

-- Locate a handler definition. Handles both styles:
--   <p>.Handle<h> = function (...)      and      function <p>.Handle<h>(...)
-- Returns defStart, bodyStart (byte after the parameter list's ')'), or nil.
local function findHandler(text, pVar, h)
    local pat = '%f[%w_]' .. pVar .. '%.Handle' .. h .. '%s*=%s*function%s*%(';
    local s, e = findUncommented(text, pat);
    if s == nil then
        pat = 'function%s+' .. pVar .. '%.Handle' .. h .. '%s*%(';
        s, e = findUncommented(text, pat);
    end
    if s == nil then return nil; end
    local pe = text:find(')', e - 1, true);
    if pe == nil then return nil; end
    return s, pe + 1;
end

-- The dispatch-call pattern for handler h with utils var U (used for find/verify).
local function dispatchPat(U, h)
    return '%f[%w_]' .. U .. '%.dispatch%s*%(%s*[\'"]' .. h .. '[\'"]%s*%)%s*;?';
end

-- Analyze the shim state of a profile text. Returns:
--   { profileVar, utilsVar, handlers = { [h] = 'ok'|'missing'|'noshim'|'notlast'|'unparsable' },
--     healthy = bool, warnings = { ... } }
M.analyzeShims = function(text)
    local res = { handlers = {}, healthy = true, warnings = {} };
    res.profileVar = text:match('return%s+([%a_][%w_]*)%s*;?%s*$') or 'profile';
    res.utilsVar   = text:match('local%s+([%a_][%w_]*)%s*=%s*require%s*%(?%s*[\'"]dlac\\\\utils[\'"]');
    local U = res.utilsVar or 'utils';
    for _, h in ipairs(M.HANDLERS) do
        local defS, bodyS = findHandler(text, res.profileVar, h);
        local st;
        if defS == nil then
            st = 'missing';
        else
            local endPos = findFunctionEnd(text, bodyS);
            if endPos == nil then
                st = 'unparsable';
            else
                local body = text:sub(bodyS, endPos - 1);
                local ds, de = body:find(dispatchPat(U, h));
                if ds == nil then
                    st = 'noshim';
                else
                    local lastE = de;                         -- find the LAST occurrence
                    while true do
                        local _, e2 = body:find(dispatchPat(U, h), lastE + 1);
                        if e2 == nil then break; end
                        lastE = e2;
                    end
                    -- "last statement": nothing but whitespace/comments/semicolons after it
                    local tail = body:sub(lastE + 1);
                    tail = tail:gsub('%-%-%[%[.-%]%]', ''):gsub('%-%-[^\n]*', ''):gsub('[%s;]+', '');
                    st = (tail == '') and 'ok' or 'notlast';
                end
                if h == 'Default' and st ~= 'missing' and not body:find('rebuildSets', 1, true) then
                    res.warnings[#res.warnings + 1] =
                        'HandleDefault does not call utils.rebuildSets(sets) -- Dynamic sets will not level-scale';
                end
            end
        end
        res.handlers[h] = st;
        if st ~= 'ok' then res.healthy = false; end
    end
    return res;
end

-- Indentation of the line that byte position p sits on.
local function lineIndentAt(text, p)
    local ls = p;
    while ls > 1 and text:sub(ls - 1, ls - 1) ~= '\n' do ls = ls - 1; end
    local indent = text:sub(ls, p - 1):match('^%s*') or '';
    local aloneOnLine = (text:sub(ls, p - 1):match('^%s*$') ~= nil);
    return ls, indent, aloneOnLine;
end

-- Repair a profile text. Returns newText, report{ requireAdded, created={h}, appended={h},
-- moved={h}, warnings={..} }. newText == text when nothing needed doing.
M.repairShimsText = function(text)
    local report = { requireAdded = false, created = {}, appended = {}, moved = {}, warnings = {} };

    local pVar = text:match('return%s+([%a_][%w_]*)%s*;?%s*$');
    if pVar == nil then
        report.warnings[#report.warnings + 1] = 'no trailing `return <profile>` found -- cannot wire this file';
        return text, report;
    end

    -- Ensure the dlac utils require exists; insert one (with a collision-safe var) if not.
    local U = text:match('local%s+([%a_][%w_]*)%s*=%s*require%s*%(?%s*[\'"]dlac\\\\utils[\'"]');
    if U == nil then
        U = 'dlacUtils';
        local boot = 'local ' .. U .. ' = require("dlac\\\\utils");  -- dlac: trigger dispatch library\n';
        -- after the package.path bootstrap if present, else at the very top
        local bs, be = text:find('package%.path[^\n]*\n');
        if bs ~= nil then
            text = text:sub(1, be) .. boot .. text:sub(be + 1);
        else
            text = boot .. text;
        end
        report.requireAdded = true;
    end

    for _, h in ipairs(M.HANDLERS) do
        local defS, bodyS = findHandler(text, pVar, h);
        local stmt = U .. ".dispatch('" .. h .. "');";
        if defS == nil then
            -- create the whole handler right before the trailing `return <p>`
            local rs = text:find('return%s+' .. pVar .. '%s*;?%s*$');
            if rs == nil then
                report.warnings[#report.warnings + 1] = 'could not find `return ' .. pVar .. '` to add Handle' .. h;
            else
                local shim = pVar .. '.Handle' .. h .. ' = function() ' .. stmt .. ' end  -- dlac: added by Setup\n\n';
                text = text:sub(1, rs - 1) .. shim .. text:sub(rs);
                report.created[#report.created + 1] = h;
            end
        else
            local endPos = findFunctionEnd(text, bodyS);
            if endPos == nil then
                report.warnings[#report.warnings + 1] = 'Handle' .. h .. ' could not be parsed -- left untouched';
            else
                local body = text:sub(bodyS, endPos - 1);
                local ds, de = body:find(dispatchPat(U, h));
                local needAppend = false;
                if ds == nil then
                    needAppend = true;
                else
                    local lastS, lastE = ds, de;
                    while true do
                        local s2, e2 = body:find(dispatchPat(U, h), lastE + 1);
                        if s2 == nil then break; end
                        lastS, lastE = s2, e2;
                    end
                    local tail = body:sub(lastE + 1);
                    tail = tail:gsub('%-%-%[%[.-%]%]', ''):gsub('%-%-[^\n]*', ''):gsub('[%s;]+', '');
                    if tail ~= '' then
                        -- not last: relocate only if OUR call sits alone on its line
                        -- (never touch a dispatch embedded in the player's own logic)
                        local als, ale = bodyS + lastS - 1, bodyS + lastE - 1;
                        local ls, _, alone = lineIndentAt(text, als);
                        local restOfLine = text:sub(ale + 1, (text:find('\n', ale, true) or #text));
                        if alone and restOfLine:gsub('%-%-[^\n]*', ''):gsub('[%s;\n]+', '') == '' then
                            local le = text:find('\n', ale, true);
                            text = text:sub(1, ls - 1) .. text:sub((le or ale) + 1);
                            needAppend = true;
                            report.moved[#report.moved + 1] = h;
                        else
                            report.warnings[#report.warnings + 1] =
                                'Handle' .. h .. ": dispatch('" .. h .. "') is not the last statement -- move it to the end by hand";
                        end
                    end
                end
                if needAppend then
                    -- re-find (positions may have shifted if we removed a line above)
                    defS, bodyS = findHandler(text, pVar, h);
                    endPos = bodyS and findFunctionEnd(text, bodyS) or nil;
                    if endPos ~= nil then
                        local ls, indent, alone = lineIndentAt(text, endPos);
                        if alone then
                            text = text:sub(1, ls - 1) .. indent .. '    ' .. stmt .. '  -- dlac: added by Setup\n' .. text:sub(ls);
                        else       -- one-liner: `... end` on a shared line
                            text = text:sub(1, endPos - 1) .. stmt .. ' ' .. text:sub(endPos);
                        end
                        if ds == nil then report.appended[#report.appended + 1] = h; end
                    end
                end
            end
        end
    end
    return text, report;
end

----------------------------------------------------------------------
-- backup with rotation (keep newest maxN; default 20)
----------------------------------------------------------------------
local function backupWithRotation(srcText, job, maxN, tag)
    maxN = maxN or 20;
    local dir = profileDir() .. 'backups\\';
    if ashita and ashita.fs and ashita.fs.create_directory then ashita.fs.create_directory(dir); end
    local prefix = job .. '_' .. (tag or 'set') .. '_';
    local base = dir .. prefix .. os.date('%Y%m%d_%H%M%S');
    local path, i = base .. '.lua', 0;
    -- Several immediate opt-ins can land in the same second.
    while readFile(path) ~= nil do
        i = i + 1;
        path = string.format('%s_%04d.lua', base, i);
    end
    if not writeFile(path, srcText) then return nil, 'could not write backup'; end
    if ashita and ashita.fs and ashita.fs.get_dir then
        -- get_dir's mask is a REGEX, not a Lua pattern (field-verified in the
        -- profiles menu, 2026-07-13): '.*%.lua' matched NOTHING, so rotation
        -- silently never pruned. List everything, filter here.
        local ok, files = pcall(ashita.fs.get_dir, dir, '.*', false);
        if ok and type(files) == 'table' then
            local mine = {};
            for _, f in ipairs(files) do
                if type(f) == 'string' and f:sub(1, #prefix) == prefix and f:match('%.lua$') ~= nil then mine[#mine + 1] = f; end
            end
            table.sort(mine);                       -- timestamped -> chronological
            while #mine > maxN do
                os.remove(dir .. mine[1]); table.remove(mine, 1);
            end
        end
    end
    return path;
end
M._backupWithRotation = backupWithRotation;

-- Shim-repair file wrapper: analyze -> repair -> parse-check -> backup -> write (same
-- rails as commitSet). Returns ok, report|errmsg, backupPath|nil. No-op when healthy.
-- (Lives below backupWithRotation on purpose -- it closes over that local.)
M.repairShims = function(job)
    local path = M.jobPath(job);
    if path == nil then return false, 'not logged in (no profile path)'; end
    local text = readFile(path);
    if text == nil then return false, 'could not read ' .. path; end
    local newText, report = M.repairShimsText(text);
    if newText == text then return true, report, nil; end   -- healthy already (or only warnings)
    local chunk, cerr = loadstring(newText, '@' .. path);
    if chunk == nil then return false, 'repair would not parse: ' .. tostring(cerr) .. ' (file untouched)'; end
    local bpath, berr = backupWithRotation(text, job, 20, 'shim');
    if bpath == nil then return false, berr; end
    if not writeFile(path, newText) then return false, 'write failed (backup: ' .. bpath .. ')'; end
    return true, report, bpath;
end

----------------------------------------------------------------------
-- in-game commit / delete (backup -> splice -> syntax-check -> write)
--
-- Since the profile storage layer (profiles.lua), commits land in the ACTIVE
-- profile's sets\<JOB>.lua -- <JOB>.lua itself is never written again. The
-- profile file keeps the exact `sets = { Dynamic = {...} }` shape, so the
-- splice/delete scanners above work on it unchanged. The FIRST commit for a
-- job creates the file by importing the job file's whole Dynamic block
-- verbatim: sets never split across two sources.
----------------------------------------------------------------------
local _pok, _prof = pcall(require, 'dlac\\profiles');
_pok = _pok and type(_prof) == 'table';

-- Resolve where a commit edits sets for `job`: the profile sets file (created
-- and seeded on first use), else -- only when profiles.lua is unavailable --
-- the legacy <JOB>.lua. Returns path, text, note|nil  or  nil, errmsg.
local function commitTarget(job, inspect)
    local jpath = M.jobPath(job);
    if jpath == nil then return nil, 'not logged in (no profile path)'; end
    if _pok then
        local ppath = _prof.setsPath(job);
        if ppath ~= nil then
            local ptext = readFile(ppath);
            if ptext ~= nil then return ppath, ptext, nil; end
            local jtext = readFile(jpath);
            local dyn = jtext ~= nil and _prof.extractDynamicText(jtext) or nil;
            -- Nothing to import (a job dlac has never seen): start it the way
            -- Setup and the profile migration do, with the four EMPTY base sets
            -- the starter triggers target. Without them this file reads as user
            -- data, Setup's seedSetsFile never writes over it, and the job's
            -- first visit seeds triggers that point at four missing sets. In
            -- practice only an off-job write gets here -- the Sets tab's "Copy
            -- to", or a commit while browsing -- since Setup seeds the job you
            -- are on first.
            local starter = (dyn == nil) and _prof.starterDynText or nil;
            local framed = _prof.frameSetsText(dyn or starter);
            if loadstring(framed) == nil then
                -- a mangled Dynamic block must not poison the new store: start
                -- empty instead (the block stays untouched in <JOB>.lua).
                framed = _prof.frameSetsText(nil);
                dyn, starter = nil, nil;
            end
            if not inspect then
                _prof.ensureStorage();
                if not writeFile(ppath, framed) then return nil, 'could not create ' .. ppath; end
            end
            local note = string.format('  NOTE: sets now live in dlac\\profiles\\%s\\sets\\%s.lua (%s)%s',
                _prof.activeName(), job,
                dyn ~= nil and 'existing Dynamic block imported'
                    or (starter ~= nil and 'started with the four empty base sets' or 'started empty'),
                '; ' .. job .. '.lua is no longer written -- /dl profile migrate cleans it up fully');
            return ppath, framed, note;
        end
    end
    local text = readFile(jpath);
    if text == nil then return nil, 'could not read ' .. jpath; end
    return jpath, text, nil;
end
M._commitTarget = commitTarget;   -- headless seam (SCT: the first-commit seed)

-- Inspecting a never-played job must not seed it until Confirm.
function M.previewPlan(job, name)
    local path, text, note = commitTarget(job, true);
    if not path then return nil, text; end
    local chunk, err = loadstring(text, '@' .. path);
    if not chunk then return nil, 'cannot parse sets file: ' .. tostring(err); end
    local at, locateErr = locatePlan(text, name);
    if not at then return nil, locateErr; end
    return { path = path, text = text, name = name, job = job, seed = note ~= nil, slots = at.slots };
end

M.commitSet = function(job, setName, slots, preview)
    local path, text, note = commitTarget(job, preview ~= nil);
    if path == nil then return false, text; end
    if preview and (preview.job ~= job or preview.name ~= setName or preview.path ~= path
            or preview.text ~= text or preview.seed ~= (note ~= nil)) then
        return false, 'sets or profile changed. Preview the plan again.';
    end
    local splice = preview and M.splicePlannedSlots or M.spliceSet;
    local newText, action = splice(text, setName, slots);
    if not newText then return false, action; end
    local chunk, cerr = loadstring(newText, '@' .. path);
    if not chunk then return false, 'edit would not parse: ' .. tostring(cerr) .. ' (file untouched)'; end
    if preview and preview.seed then _prof.ensureStorage(); end
    local ok, err, backup = M._saveSetsEdit(job, path, text, newText, preview and preview.seed);
    if not ok then return false, err; end
    return true, action .. (note or ''), backup, newText;
end

-- One backup and one write for a cross-set edit; a failed splice leaves every
-- set untouched rather than committing half of a remove-from-all operation.
M.commitSets = function(job, edits)
    if #edits == 0 then return true; end
    local path, text = commitTarget(job);
    if path == nil then return false, text; end
    local updated = text;
    for _, edit in ipairs(edits) do
        local nextText, err = M.spliceSet(updated, edit.name, edit.slots);
        if not nextText then return false, err; end
        updated = nextText;
    end
    return M._saveSetsEdit(job, path, text, updated);
end

function M._saveSetsEdit(job, path, text, updated, seed)
    if not seed and updated == text then return true, nil, 'unchanged'; end
    local chunk, err = loadstring(updated, '@' .. path);
    if not chunk then return false, 'edit would not parse: ' .. tostring(err); end
    local backup, berr = M._backupWithRotation(text, job, 20);
    if not backup then return false, berr; end
    if readFile(backup) ~= text then return false, 'backup verification failed'; end
    local expected;
    if not seed then expected = text; end
    if readFile(path) ~= expected then return false, 'sets changed during save. Reload sets and try again.'; end
    local safe = require('dlac\\lib\\safewrite');
    local saved, serr = safe.replaceLua(path, updated, { origText = expected,
        validate = function(_, tmp)
            return readFile(tmp) == updated, 'temporary file differs from requested set changes';
        end });
    if not saved then return false, tostring(serr) .. ' (backup: ' .. backup .. ')'; end
    return true, nil, backup;
end

function M.commitSharedAutoAcc(job, previous, plan)
    local path, text = commitTarget(job);
    if not path then return false, text; end
    local updated, err = M.sharedAutoAccText(text, previous, plan);
    if not updated then return false, err; end
    return M._saveSetsEdit(job, path, text, updated);
end

-- Only a profile file can carry the helper. Normal jobs and legacy files
-- keep the original text-only rename/delete path.
local function helperForEdit(job, path, text)
    if not _pok or path ~= _prof.setsPath(job) or not findCode(text, '%f[%w_]SharedAutoAcc%s*=') then return nil; end
    local _, err, plan = _prof.readSetsFile(job);
    if err then return nil, err; end
    if plan ~= nil and not helperField(plan, '\n') then return nil, 'invalid shared AutoAcc choices'; end
    return plan;
end

-- Validate a resolved editor model against its source before removing a copy.
-- An unavailable augment pin must never fall back to another roll on save.
function M.removeItemCandidates(working, source, itemId, augKey, canWrite)
    local removals = {};
    for slot, entries in pairs(source) do
        if type(entries) ~= 'table' or entries.Name or entries.gear
            or #(working[slot] or {}) ~= #entries then
            return nil, 'entries cannot be safely rewritten';
        end
    end
    for slot, list in pairs(working) do
        for i, entry in ipairs(list) do
            local r, ref = entry.rec, source[slot][i];
            if not r or not canWrite(r) then return nil, 'unresolved gear reference'; end
            if type(ref) == 'table' then ref = ref.gear or ref[1] or ref; end
            local key = type(ref) == 'table' and ref.AugKey or nil;
            if key and key ~= '' and r.AugKey ~= key then return nil, 'unavailable augmented copy'; end
            if r.Id == itemId and (not key or key == '' or key == augKey) then
                removals[#removals + 1] = { list = list, index = i };
            end
        end
    end
    for i = #removals, 1, -1 do table.remove(removals[i].list, removals[i].index); end
    return #removals > 0;
end

M.deleteSet = function(job, setName)
    -- Delete edits whichever file currently HOLDS the sets (profile-first read
    -- rule); it never creates the profile store by itself.
    local path = _pok and _prof.setsPath(job) or nil;
    local text = path ~= nil and readFile(path) or nil;
    if text == nil then
        path = M.jobPath(job);
        if path == nil then return false, 'not logged in (no profile path)'; end
        text = readFile(path);
    end
    if not text then return false, 'could not read ' .. path; end
    local plan, err = helperForEdit(job, path, text);
    if err then return false, err; end
    local newText, action = M.deleteSetText(text, setName, plan);
    if not newText then return false, action; end
    if plan then
        local saved, why, backup = M._saveSetsEdit(job, path, text, newText);
        return saved, why or action, backup;
    end
    local chunk, cerr = loadstring(newText, '@' .. path);
    if not chunk then return false, 'delete would not parse: ' .. tostring(cerr) .. ' (file untouched)'; end
    local bpath, berr = backupWithRotation(text, job, 20);
    if not bpath then return false, berr; end
    if not writeFile(path, newText) then return false, 'write failed (backup: ' .. bpath .. ')'; end
    return true, action, bpath;
end

-- Rename a set on disk (the Sets tab's rename-everywhere entry point owns the
-- trigger/weights halves): same read-where-the-sets-live rule as deleteSet,
-- same backup -> splice -> parse-check -> write rails as commitSet.
M.renameSet = function(job, oldName, newName)
    local path = _pok and _prof.setsPath(job) or nil;
    local text = path ~= nil and readFile(path) or nil;
    if text == nil then
        path = M.jobPath(job);
        if path == nil then return false, 'not logged in (no profile path)'; end
        text = readFile(path);
    end
    if not text then return false, 'could not read ' .. tostring(path); end
    local plan, err = helperForEdit(job, path, text);
    if err then return false, err; end
    local newText, action = M.renameSetText(text, oldName, newName, plan);
    if not newText then return false, action; end
    if plan then
        local saved, why, backup = M._saveSetsEdit(job, path, text, newText);
        return saved, why or action, backup;
    end
    local chunk, cerr = loadstring(newText, '@' .. path);
    if not chunk then return false, 'rename would not parse: ' .. tostring(cerr) .. ' (file untouched)'; end
    local bpath, berr = backupWithRotation(text, job, 20);
    if not bpath then return false, berr; end
    if not writeFile(path, newText) then return false, 'write failed (backup: ' .. bpath .. ')'; end
    return true, action, bpath;
end

-- Delete a STATIC set: a direct child of the sets ROOT table (the one holding
-- Dynamic) -- Idle/Precast blocks migrated from ffxi-lac, pre-dlac experiments.
-- The root is found structurally: the innermost `= {` whose braces CONTAIN the
-- Dynamic block; its children are walked brace-aware (each child's whole body
-- is skipped), so a slot table or gear ref inside another set can never
-- false-match. Returns newText, 'deleted static' | nil, errmsg.
M.deleteStaticSetText = function(fileText, setName)
    if setName == 'Dynamic' then return nil, 'refusing to delete the Dynamic block'; end
    local ds, de = findDynamic(fileText);
    if not ds then return nil, 'could not locate sets.Dynamic block'; end
    local dynClose = matchBrace(fileText, de);
    if not dynClose then return nil, 'sets.Dynamic block is not closed'; end
    local rootOpen, rootClose = nil, nil;
    local searchFrom = 1;
    while true do
        local s, e = fileText:find('=%s*{', searchFrom);
        if s == nil or e >= ds then break; end
        local close = matchBrace(fileText, e);
        if close ~= nil and close > dynClose then rootOpen, rootClose = e, close; end
        searchFrom = e + 1;
    end
    if rootOpen == nil then return nil, 'could not locate the sets root table'; end
    local lines, nl = splitLines(fileText);
    local i = rootOpen + 1;
    while i < rootClose do
        local s, e, name = fileText:find('([%w_]+)%s*=%s*{', i);
        if s == nil or s > rootClose then break; end
        local close = matchBrace(fileText, e);
        if close == nil then return nil, 'unclosed block near ' .. tostring(name); end
        if name == setName then
            local fromLine = byteToLine(fileText, s);
            local toLine = byteToLine(fileText, close);
            local out = {};
            for li = 1, fromLine - 1 do out[#out + 1] = lines[li]; end
            for li = toLine + 1, #lines do out[#out + 1] = lines[li]; end
            return table.concat(out, nl), 'deleted static';
        end
        i = close + 1;
    end
    return nil, string.format('no static set named %q at the sets root', tostring(setName));
end

M.deleteStaticSet = function(job, setName)
    local path = M.jobPath(job);
    if path == nil then return false, 'not logged in (no profile path)'; end
    local text = readFile(path);
    if not text then return false, 'could not read ' .. path; end
    local newText, action = M.deleteStaticSetText(text, setName);
    if not newText then return false, action; end
    local chunk, cerr = loadstring(newText, '@' .. path);
    if not chunk then return false, 'delete would not parse: ' .. tostring(cerr) .. ' (file untouched)'; end
    local bpath, berr = backupWithRotation(text, job, 20, 'static');
    if not bpath then return false, berr; end
    if not writeFile(path, newText) then return false, 'write failed (backup: ' .. bpath .. ')'; end
    return true, action, bpath;
end

return M;
