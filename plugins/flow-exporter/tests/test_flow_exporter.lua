-- Run after src/main.lua in the same chunk (no file access in the sandbox).
local passed = 0
local library, kv, files, jobs, keys, calls, denied, crash, has_more
local STAMP = '2026-12-27T16:00:00Z'

local function game(id, fields)
    local g = {id = id, legacy_guid = 'guid-' .. id, name = 'Game ' .. id, sorting_name = '', primary_source = 'Steam',
        is_installed = true, is_favorite = false, is_hidden = false, effective_playtime_s = id, last_activity = '',
        cover_path = 'C:\\covers\\' .. id .. '.jpg', hltb_main_s = 3600, hltb_extra_s = null, hltb_completionist_s = null}
    for k, v in pairs(fields or {}) do g[k] = v end
    return g
end

local function fill(n)
    library = {}
    for id = 1, n do library[id] = game(id) end
end

-- A broker with the semantics README.md asks of the host.
local broker = {}
broker['games.query'] = function(p)
    assert(p.include_hidden == false and p.hide_secondary_duplicates == true)
    local page, more = {}, false
    for _, g in ipairs(library) do
        if g.id > p.after_id and not g.is_hidden then
            if #page == p.limit then more = true break end
            page[#page + 1] = encode(g)
        end
    end
    return '{"games":[' .. table.concat(page, ',') .. ']' .. (has_more and ',"has_more":' .. tostring(more) or '') .. '}'
end
broker['kv.get'] = function(p) return '{"value":' .. (kv[p.key] or 'null') .. '}' end
broker['kv.set'] = function(p) kv[p.key] = encode(p.value) end
broker['jobs.enqueue'] = function(p)
    if not keys[p.idempotency_key] then jobs[#jobs + 1] = p end
    keys[p.idempotency_key] = true
end
broker['fs.write'] = function(p)
    assert(p.scope == 'flow' and p.atomic == true and p.path:find('^flow%.json'))
    assert((p.content == nil) ~= (p.parts == nil))
    local out = {}
    for i, part in ipairs(p.parts or {{text = p.content}}) do out[i] = part.text or assert(files[part.path]) end
    files[p.path] = table.concat(out)
end
broker['jobs.progress'] = function() end

function host_call(method, raw)
    assert(#raw <= 1048576 and not raw:find('[\r\n]'))
    local p = decode(raw)
    calls[#calls + 1] = method
    if method == denied then error('broker rejected request') end
    if method:find('%.set$') or method:find('write') or method:find('enqueue') then assert(p.idempotency_key:find('%S')) end
    if crash and crash == #calls then crash = nil error({crash = true}) end
    return assert(broker[method])(p) or '{"ok":true}'
end

local function rebuild_index()
    return decode(action_invoke('{"action":"flow.rebuild_index","generated_at":"' .. STAMP .. '"}'))
end

local function run(job)
    return decode(job_run('{"job_id":9,"kind":"' .. job.kind .. '","payload":' .. encode(job.payload) .. '}'))
end

local function drain()
    local count = 0
    while #jobs > 0 do
        assert(run(table.remove(jobs, 1)).ok)
        count = count + 1
        assert(count < 1000)
    end
    return count
end

local function event(name, id)
    return decode(job_run('{"event":"' .. name .. '","game_id":' .. id .. ',"generated_at":"' .. STAMP .. '"}'))
end

-- The published file must list exactly the visible library, once each.
local function projection()
    local doc, expected = decode(files['flow.json']), 0
    assert(doc.version == 1)
    for _, g in ipairs(library) do
        if not g.is_hidden then
            expected = expected + 1
            local row = doc.games[expected]
            assert(row.is_hidden == nil)
            for k, v in pairs(g) do assert(k == 'is_hidden' or row[k] == v or (v == null and row[k] == nil), k) end
        end
    end
    assert(#doc.games == expected)
    return doc
end

local function test(name, fn)
    library, kv, files, jobs, keys, calls, denied, crash, has_more = {}, {}, {}, {}, {}, {}, nil, nil, true
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('handshake, inert providers and shutdown', function()
    assert(decode(initialize('{"protocol":1}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(library_sync('{}') == 'null' and metadata_resolve('{}') == 'null' and #calls == 0)
end)

test('an empty library publishes an empty list, not an object', function()
    assert(rebuild_index().published)
    assert(files['flow.json'] == '{"version":1,"generated_at":"' .. STAMP .. '","games":[]}')
end)

test('a row has the exact field names, order and null durations of Core', function()
    library = {game(7, {name = 'Portal', cover_path = 'a\\b.jpg'})}
    rebuild_index()
    assert(files['flow.json'] == '{"version":1,"generated_at":"' .. STAMP .. '","games":[{"id":7,"legacy_guid":"guid-7",'
        .. '"name":"Portal","sorting_name":"","primary_source":"Steam","is_installed":true,"is_favorite":false,'
        .. '"effective_playtime_s":7,"last_activity":"","cover_path":"a\\\\b.jpg","hltb_main_s":3600,'
        .. '"hltb_extra_s":null,"hltb_completionist_s":null}]}')
end)

test('quotes, backslashes, controls and non-ASCII text survive', function()
    library = {game(1, {name = 'L\195\169t\195\169 "special" \\', sorting_name = 'a\tb\\"', cover_path = '\\\\'}),
        game(2, {name = '\\"\\\\"', legacy_guid = '\1'})}
    rebuild_index()
    projection()
    assert(decode('"\\ud83c\\udfae \\u6771 \\/"') == '\240\159\142\174 \230\157\177 /')
end)

test('hidden games are left out and rows Core would reject are counted', function()
    library = {game(1), game(2, {is_hidden = true}), game(3, {name = ' \t'}), game(4, {effective_playtime_s = -1}),
        game(5, {hltb_main_s = -5}), game(6, {effective_playtime_s = 1.5})}
    broker['games.query'], broker.original = function()
        local rows = {}
        for i, g in ipairs(library) do rows[i] = encode(g):gsub('"effective_playtime_s":2', '"effective_playtime_s":1.5') end
        return '{"has_more":false,"games":[' .. table.concat(rows, ',') .. ']}'
    end, broker['games.query']
    local result = rebuild_index()
    broker['games.query'], broker.original = broker.original, nil
    assert(result.games == 1 and result.skipped == 4 and #decode(files['flow.json']).games == 1)
end)

test('a large library is staged by page and published once, at the end', function()
    for _, flag in ipairs({true, false}) do
        has_more = flag
        for _, n in ipairs({PAGE_SIZE - 1, PAGE_SIZE, PAGE_SIZE + 1, PAGE_SIZE * 3, PAGE_SIZE * 3 + 5}) do
            fill(n)
            files, jobs, kv, keys = {['flow.json'] = 'previous'}, {}, {}, {}
            local first = rebuild_index()
            assert(first.ok and first.published == (n <= PAGE_SIZE))
            if n > PAGE_SIZE then assert(files['flow.json'] == 'previous') end
            assert(drain() == math.ceil(n / PAGE_SIZE) - 1)
            assert(projection().generated_at == STAMP)
        end
    end
end)

test('one changed game rewrites one page', function()
    fill(PAGE_SIZE * 3)
    rebuild_index()
    drain()
    local id = PAGE_SIZE + 3
    library[id].is_favorite, calls = true, {}
    assert(event('game.favorite_changed', id).published)
    assert(table.concat(calls, ' ') == 'kv.get games.query fs.write fs.write kv.set')
    assert(projection().games[id].is_favorite)
    library[id].is_hidden = true
    assert(event('game.metadata_changed', id).games == PAGE_SIZE * 3 - 1)
    projection()
    for i = PAGE_SIZE + 1, PAGE_SIZE * 2 do library[i].is_hidden = true end
    event('game.metadata_changed', id)
    projection()
    library[#library + 1] = game(#library + 1)
    event('game.imported', #library)
    drain()
    projection()
end)

test('changes during an export coalesce into one more pass', function()
    fill(PAGE_SIZE * 2 + 1)
    rebuild_index()
    library[1].is_favorite = true
    for _ = 1, 5 do assert(event('game.favorite_changed', 1).coalesced) end
    assert(#jobs == 1 and drain() == 5)
    assert(projection().games[1].is_favorite and #jobs == 0)
end)

test('events restart an export whose job failed for good', function()
    fill(PAGE_SIZE * 2)
    rebuild_index()
    jobs = {}
    for _ = 1, MAX_WAITING do assert(event('game.played', 1).coalesced and #jobs == 0) end
    assert(event('game.played', 1).ok and #jobs == 1)
    drain()
    projection()
end)

test('a manual rebuild supersedes a running one', function()
    fill(PAGE_SIZE * 2)
    rebuild_index()
    rebuild_index()
    assert(#jobs == 2)
    drain()
    projection()
end)

test('a crash at any host call recovers by running the job again', function()
    fill(PAGE_SIZE * 2 + 1)
    rebuild_index()
    drain()
    local real, total = pcall, #calls
    for at = 1, total do
        files, jobs, kv, keys, calls = {['flow.json'] = 'previous'}, {}, {}, {}, {}
        -- Instruction and memory limits cannot be caught in the host, so pcall must not catch this either.
        pcall = function(fn, ...)
            local r = {real(fn, ...)}
            if not r[1] and type(r[2]) == 'table' and r[2].crash then error(r[2]) end
            return r[1], r[2]
        end
        crash = at
        local function attempt(fn, ...)
            local ok, result = real(fn, ...)
            if not ok then
                assert(result.crash, result)
                result = fn(...)
            end
            assert(result.ok)
        end
        attempt(event, 'game.imported', 1)
        while #jobs > 0 do attempt(run, table.remove(jobs, 1)) end
        pcall = real
        assert(crash == nil)
        projection()
    end
end)

test('broker failures report, keep the last projection and allow a fresh start', function()
    fill(PAGE_SIZE + 1)
    for method, reason in pairs({['games.query'] = 'query_failed', ['fs.write'] = 'write_failed',
        ['jobs.enqueue'] = 'enqueue_failed', ['kv.get'] = 'state_unavailable', ['kv.set'] = 'state_failed'}) do
        files, jobs, kv, keys = {['flow.json'] = 'previous'}, {}, {}, {}
        denied = method
        local result = rebuild_index()
        assert(not result.ok and result.error == reason and files['flow.json'] == 'previous')
        denied = nil
        jobs = {}
        assert(rebuild_index().ok)
        drain()
        projection()
    end
end)

test('a broker that ignores the cursor cannot publish duplicates', function()
    fill(PAGE_SIZE + 1)
    local query = broker['games.query']
    broker['games.query'] = function(p) p.after_id = 0 return query(p) end
    rebuild_index()
    local result = run(table.remove(jobs, 1))
    broker['games.query'] = query
    assert(result.error == 'unordered_page' and not files['flow.json'])
end)

test('actions, parameters and timestamps are validated', function()
    assert(decode(action_invoke('{"action":"other"}')).error == 'unknown_action')
    assert(decode(action_invoke('[')).error == 'invalid_params' and decode(job_run('7')).error == 'invalid_params')
    decode(action_invoke('{"action":"flow.rebuild_index","generated_at":"now\\""}'))
    assert(decode(files['flow.json']).generated_at == '')
end)

test('null fields count as absent', function()
    fill(2)
    local result = decode(job_run('{"event":"game.imported","payload":null,"generation":null,"after":null,'
        .. '"game_id":null,"job_id":null,"generated_at":null}'))
    assert(result.published and not table.concat(calls, ' '):find('progress'))
    projection()
end)

test('settings are declarative rows', function()
    fill(3)
    rebuild_index()
    local ui = decode(ui_resolve('{"slot":"settings.flow-exporter"}'))
    assert(ui.slot == 'settings.flow-exporter' and ui.component == 'metadata-rows')
    assert(ui.payload.rows[2].value == 'ready' and ui.payload.rows[3].value == '3')
    assert(ui_resolve('{"slot":"settings.other"}') == 'null')
end)

print(passed .. ' tests passed')
