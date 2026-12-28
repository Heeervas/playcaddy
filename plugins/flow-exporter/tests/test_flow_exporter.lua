local STAMP = '2026-12-28T10:00:00Z' -- of every job of the stand-in
local files, written

-- The file that Flow Launcher reads is one text or parts put together. The same key again is the same write.
METHODS['fs.write'] = function(p)
    assert(p.scope == 'flow' and p.atomic == true and p.path:find('^flow%.json') and (p.content == nil) ~= (p.parts == nil))
    if not written[p.idempotency_key] then
        local out = {}
        for i, part in ipairs(p.parts or { { text = p.content } }) do
            out[i] = part.text or assert(files[part.path], 'a part that was not written')
        end
        files[p.path] = table.concat(out)
        written[p.idempotency_key] = true
    end
    return { ok = true }
end

local function game(id, fields)
    local g = { id = id, legacy_guid = 'guid-' .. id, name = 'Game ' .. id, sorting_name = '', primary_source = 'Steam', is_installed = true,
        is_favorite = false, effective_playtime_s = id, last_activity = '', cover_path = 'C:\\covers\\' .. id .. '.jpg', hltb_main_s = 3600 }
    for name, value in pairs(fields or {}) do
        g[name] = value
    end
    return g
end

-- `n` games, which the app gives 20 at a time.
local function fill(n, size)
    local all = {}
    for id = 1, n do
        all[id] = game(id)
    end
    games(all, size or 20)
    files, written = { ['flow.json'] = 'previous' }, {}
end

local function only(...)
    fill(0)
    shelf = { ... }
end

local function rebuild_index()
    return json_decode(action_invoke('{"action_id":"flow.rebuild_index","now_s":1798452000,"generated_at":"' .. STAMP .. '"}'))
end

local function next_job()
    return run_job(table.remove(queue, 1))
end

local function drain()
    local last, count = run_queue()
    assert(count == 0 or last.ok, last and last.error)
    return count
end

local function event(id)
    return json_decode(job_run('{"event":"game.metadata_changed","game_id":' .. id .. ',"generated_at":"' .. STAMP .. '"}'))
end

local function shown()
    return json_decode(files['flow.json'])
end

local function parts(index)
    local found = {}
    for path in pairs(files) do
        if path:find('%-p' .. index .. '%-s%d+%-%x+%.json$') then
            found[#found + 1] = path
        end
    end
    return found
end

-- The published file must list exactly the visible library, once each.
local function check()
    local doc, count = shown(), 0
    same(doc.version, 1)
    for _, g in ipairs(shelf) do
        if not g.is_hidden then
            count = count + 1
            for name, value in pairs(g) do
                same(doc.games[count][name], value, name .. ' of game ' .. g.id)
            end
        end
    end
    same(#doc.games, count)
    return doc
end

local WRITE_FAILED = 'No se pudo escribir el índice de Flow Launcher'
local NOT_KEPT = 'No se pudo guardar por dónde iba el índice de Flow Launcher'
local NOT_READ = 'No se pudo leer tu biblioteca'

-- Refuses the state that says that the export is whole, and only that one.
local function not_committed(p)
    return p.key == 'projection' and p.value.status == 'ready' and 'failed'
end

test('an empty library publishes an empty list, not an object', function()
    only()
    same(rebuild_index().published, true)
    same(files['flow.json'], '{"version":1,"generated_at":"' .. STAMP .. '","games":[]}')
end)

test('a row has the exact field names, order and null durations of Core', function()
    only(game(7, { name = 'Portal', cover_path = 'a\\b.jpg' }))
    rebuild_index()
    same(files['flow.json'], '{"version":1,"generated_at":"' .. STAMP .. '","games":[{"id":7,"legacy_guid":"guid-7",'
        .. '"name":"Portal","sorting_name":"","primary_source":"Steam","is_installed":true,"is_favorite":false,'
        .. '"effective_playtime_s":7,"last_activity":"","cover_path":"a\\\\b.jpg","hltb_main_s":3600,'
        .. '"hltb_extra_s":null,"hltb_completionist_s":null}]}')
end)

test('quotes, backslashes, controls and non-ASCII text survive', function()
    only(game(1, { name = 'L\195\169t\195\169 "special" \\', sorting_name = 'a\tb\\"', cover_path = '\\\\' }), game(2, { name = '\\"\\\\"', legacy_guid = '\1' }))
    rebuild_index()
    check()
end)

test('hidden games are left out, rows that Core would reject are counted, and a store has its name', function()
    only(game(1, { primary_source = 'epic-library' }), game(2, { is_hidden = true }), game(3, { name = ' \t' }), game(4, { effective_playtime_s = -1 }),
        game(5, { hltb_main_s = -5 }), game(6, { effective_playtime_s = 1.5 }), { id = 7, name = 'Bare' })
    local result = rebuild_index()
    same({ result.games, result.skipped }, { 2, 4 })
    local rows = shown().games
    same({ rows[1].primary_source, rows[2].primary_source, rows[2].effective_playtime_s }, { 'Epic', '', 0 })
end)

test('a library is staged by page and published once, at the end', function()
    for _, n in ipairs({ 19, 20, 21, 65 }) do
        fill(n)
        local first = rebuild_index()
        same({ first.ok, first.published }, { true, n <= 20 })
        if n > 20 then
            same(files['flow.json'], 'previous')
            same(queue[1].kind, 'Escribir el índice de Flow Launcher')
        end
        same(drain(), math.ceil(n / 20) - 1)
        same(check().generated_at, STAMP)
    end
end)

test('one changed game writes a part of its own and touches no other', function()
    fill(60)
    rebuild_index()
    drain()
    local old = parts(2)[1]
    local content = files[old]
    shelf[23].is_favorite, calls = true, 0
    same(event(23).published, true)
    same(calls, 6, 'state, page, reserve, part, file and state')
    same({ files[old] == content, #parts(1), #parts(2) }, { true, 1, 2 })
    same(check().games[23].is_favorite, true)
    shelf[23].is_hidden = true
    same(event(23).games, 59)
    check()
    for i = 21, 40 do
        shelf[i].is_hidden = true
    end
    event(23)
    check()
    shelf[61] = game(61)
    event(61)
    drain()
    check()
end)

test('changes during an export are taken together, and what was read before them is never published', function()
    fill(81)
    rebuild_index()
    shelf[1].is_hidden = true
    for _ = 1, 5 do
        same(event(1).coalesced, true)
    end
    same(#queue, 1)
    while queue[1] do
        same(next_job().ok, true)
        assert(files['flow.json'] == 'previous' or #shown().games == 80)
    end
    check()
end)

test('a change whose correction fails leaves the last good file', function()
    fill(81)
    rebuild_index()
    drain()
    local good = files['flow.json']
    rebuild_index()
    shelf[1].is_hidden = true
    event(1)
    refused['fs.write'] = 'failed'
    run_queue()
    same(files['flow.json'], good)
end)

test('a change that could not be noted down still stops the export at work, and asks for a new one', function()
    fill(81)
    rebuild_index()
    drain()
    local good = files['flow.json']
    rebuild_index()
    shelf[1].is_hidden = true
    refused['kv.set'] = 'failed'
    fails(event(1), NOT_KEPT)
    same({ #queue, queue[2].payload.rebuild }, { 2, true })
    same(run_job(queue[1]).ok, false)
    same(files['flow.json'], good)
    refused = {}
    drain()
    same(#check().games, 80)
end)

-- Another process of the plugin saw the change: only what it stored can say so.
test('either of the two notes of a change is enough for a process that has just started', function()
    for _, only_one in ipairs({ 'dirty_gen', 'projection' }) do
        fill(41)
        rebuild_index()
        shelf[1].is_hidden = true
        if only_one == 'dirty_gen' then
            kv.dirty_gen = { gen = kv.projection.active.gen, stamp = STAMP }
        else
            kv.projection.active.dirty = true
        end
        while queue[1] do
            next_job()
            assert(files['flow.json'] == 'previous' or #shown().games == 40)
        end
        check()
    end
end)

test('a last piece that is done again publishes what the library has by then', function()
    fill(41)
    shelf[41].name = 'Game 1Game 2Game 2Game 1'
    rebuild_index()
    next_job()
    local last = table.remove(queue, 1)
    refused['kv.set'] = not_committed
    fails(run_job(last), NOT_KEPT)
    same(shown().games[41].name, 'Game 1Game 2Game 2Game 1')
    shelf[41].name = 'Game 2Game 1Game 1Game 2'
    run_job(last)
    same(shown().games[41].name, 'Game 2Game 1Game 1Game 2', 'the same letters in another order')
    shelf[41].is_hidden = true
    run_job(last)
    same(#shown().games, 40)
    shelf[41].is_hidden = nil
    refused = {}
    local result = run_job(last)
    same({ result.published, result.games }, { true, 41 })
    check()
    same(view('settings.flow-exporter').payload.rows[3].value, '41')
end)

test('a manifest that cannot be trusted makes the whole file again', function()
    fill(41)
    rebuild_index()
    drain()
    -- As an older version wrote it, without the digest.
    kv.projection.committed.shards = '0:1:1:20:0:4000 ' .. kv.projection.committed.shards:match('^%S+%s+(.*)$')
    shelf[41].is_favorite = true
    local result = event(41)
    same({ result.ok, result.published }, { true, false })
    drain()
    check()
    rebuild_index()
    kv.projection.active.count = nil
    drain()
    check()
end)

test('a rebuild that failed cannot damage the next one', function()
    fill(81)
    rebuild_index()
    drain()
    local old = parts(1)[1]
    local content = files[old]
    shelf[1].is_hidden = true
    refused['kv.set'] = function(p)
        return p.value.active and p.value.active.count > 0 and 'failed'
    end
    fails(rebuild_index(), NOT_KEPT)
    same(files[old], content)
    refused = {}
    shelf[81].is_favorite = true
    event(81)
    drain()
    check()
end)

test('a piece that is done again writes another part and leaves the first', function()
    fill(61)
    rebuild_index()
    local second = table.remove(queue, 1)
    refused['kv.set'] = function(p)
        return (p.value.status == 'failed' or p.value.active.count == 2) and 'failed'
    end
    fails(run_job(second), NOT_KEPT)
    refused = {}
    local first = parts(2)[1]
    local content = files[first]
    shelf[25].is_favorite = true
    same(run_job(second).ok, true)
    drain()
    same({ files[first] == content, #parts(2) }, { true, 2 })
    check()
end)

test('one game with too much text, or too many games, is refused and the file stays', function()
    only(game(1, { name = ('Z'):rep(300000) }))
    fails(rebuild_index(), 'Hay un juego con textos demasiado largos para el índice de Flow Launcher')
    fill(41)
    rebuild_index()
    kv.projection.active.bytes = 33554000 -- The real limit takes more than a hundred jobs to reach.
    fails(next_job(), 'Tu biblioteca es demasiado grande para el índice de Flow Launcher')
    same(files['flow.json'], 'previous')
end)

test('a page with very long titles is asked for again with fewer games', function()
    fill(0)
    for id = 1, 6 do
        shelf[id] = game(id, { name = (id % 3 == 0 and '   ' or '') .. ('\228\184\173'):rep(27000) .. id })
    end
    local limits, whole = {}, METHODS['games.query']
    METHODS['games.query'] = function(p)
        limits[#limits + 1] = p.limit
        page_size = p.limit
        return whole(p)
    end
    rebuild_index()
    drain()
    METHODS['games.query'] = whole
    assert(#limits > 2 and limits[2] < limits[1])
    for path, content in pairs(files) do
        assert(path == 'flow.json' or #content <= 262144)
    end
    check()
end)

test('pages that make no sense keep the last good index', function()
    fill(5)
    rebuild_index()
    local good, whole = files['flow.json'], METHODS['games.query']
    for _, bad in ipairs({ { games = { unexpected = 1 } }, { games = json_array(), has_more = true }, { games = json_array(), has_more = 'yes' },
        { games = json_array({ caddy.null }), has_more = false }, { games = json_array({ game(2), game(1) }), has_more = false },
        { games = json_array({ game(1), game(1) }), has_more = false } }) do
        METHODS['games.query'] = function()
            return bad
        end
        fails(rebuild_index(), NOT_READ)
        same(files['flow.json'], good)
    end
    METHODS['games.query'] = whole
end)

test('events restart an export whose job failed for good, and pressing twice does no harm', function()
    fill(40)
    rebuild_index()
    queue = {}
    for _ = 1, 25 do
        same(event(1).coalesced, true)
    end
    queue = {}
    same(event(1).ok, true)
    drain()
    check()
    rebuild_index()
    rebuild_index()
    drain()
    check()
end)

-- Closing the app: nothing is answered from that call on, and the job is done again.
test('a cut at any point is recovered by doing the job again', function()
    fill(5, 2)
    rebuild_index()
    drain()
    local total = calls
    for at = 1, total do
        fill(5, 2)
        local pending = function()
            return event(1)
        end
        calls, cut = 0, at
        while pending do
            local result = pending()
            if cut and calls >= cut then
                cut = nil
                result = pending()
            end
            same(result.ok, true, 'cut at ' .. at)
            local waiting = table.remove(queue, 1)
            pending = waiting and function()
                return run_job(waiting)
            end
        end
        cut = nil
        check()
    end
end)

test('what the app refuses is said, keeps the last file and allows a fresh start', function()
    for method, sentence in pairs({ ['games.query'] = NOT_READ, ['fs.write'] = WRITE_FAILED, ['kv.get'] = NOT_KEPT, ['kv.set'] = NOT_KEPT,
        ['jobs.enqueue'] = 'El índice de Flow Launcher se quedó a medias, vuelve a intentarlo' }) do
        fill(21)
        refused[method] = 'failed'
        fails(rebuild_index(), sentence)
        same(files['flow.json'], 'previous')
        refused, queue = {}, {}
        rebuild_index()
        drain()
        check()
    end
end)

test('actions, times and empty fields', function()
    fill(2)
    fails(press('other'), 'Flow Launcher Exporter no conoce esa acción')
    json_decode(action_invoke('{"action_id":"flow.rebuild_index","generated_at":"now\\""}'))
    same(shown().generated_at, '')
    same(json_decode(job_run('{"event":"game.imported","payload":null,"generation":null,"after":null,"game_id":null,"job_id":null}')).published, true)
    check()
    same(library_sync('{}'), '{"ok":true}')
end)

test('the settings say how it is, since when and how many', function()
    fill(3)
    same(view('settings.flow-exporter').payload.rows[1].value, 'Sin escribir')
    rebuild_index()
    local rows = view('settings.flow-exporter').payload.rows
    same({ rows[1].value, rows[2].value, rows[3].value }, { 'Al día', '28/12/2026', '3' })
end)

finish_tests()
