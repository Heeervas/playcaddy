-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own.
local tests, passed = {}, 0
-- Small pages, so that a few games are already several jobs.
PAGE_SIZE, MAX_PARTITION_BYTES, MAX_PAGE_BYTES, MAX_PAGE_INPUT_BYTES = 20, 32768, 32768, 65536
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
    return decode(action_invoke('{"action_id":"flow.rebuild_index","generated_at":"' .. STAMP .. '"}'))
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

local function find_part(pattern)
    for path, content in pairs(files) do
        if path:find(pattern) then return path, content end
    end
    return nil, nil
end

-- The published file must list exactly the visible library, once each.
local function projection()
    local doc, expected = decode(files['flow.json']), 0
    assert(doc.version == 1)
    assert(is_array(doc.games))
    local seen = {}
    for _, g in ipairs(library) do
        if not g.is_hidden then
            expected = expected + 1
            local row = doc.games[expected]
            assert(row and not seen[row.id])
            seen[row.id] = true
            assert(row.is_hidden == nil)
            for k, v in pairs(g) do assert(k == 'is_hidden' or row[k] == v or (v == null and row[k] == nil), k) end
        end
    end
    assert(#doc.games == expected)
    return doc
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    library, kv, files, jobs, keys, calls, denied, crash, has_more = {}, {}, {}, {}, {}, {}, nil, nil, true
    INVALIDATED_GEN = 0
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('handshake, inert providers and shutdown', function()
    assert(decode(initialize('{"protocol":1}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(decode(library_sync('{}')).ok and metadata_resolve('{}') == 'null' and #calls == 0)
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
    local orig_query = broker['games.query']
    broker['games.query'] = function()
        local rows = {}
        for i, g in ipairs(library) do rows[i] = encode(g):gsub('"effective_playtime_s":2', '"effective_playtime_s":1.5') end
        return '{"has_more":false,"games":[' .. table.concat(rows, ',') .. ']}'
    end
    local result = rebuild_index()
    broker['games.query'] = orig_query
    assert(result.games == 1 and result.skipped == 4 and #decode(files['flow.json']).games == 1)
end)

for _, flag in ipairs({true, false}) do
    for _, n in ipairs({PAGE_SIZE - 1, PAGE_SIZE, PAGE_SIZE + 1, PAGE_SIZE * 3, PAGE_SIZE * 3 + 5}) do
        test('a library of ' .. n .. ' games is staged by page and published once, at the end', function()
            has_more = flag
            fill(n)
            files['flow.json'] = 'previous'
            local first = rebuild_index()
            assert(first.ok and first.published == (n <= PAGE_SIZE))
            if n > PAGE_SIZE then assert(files['flow.json'] == 'previous') end
            assert(drain() == math.ceil(n / PAGE_SIZE) - 1)
            assert(projection().generated_at == STAMP)
        end)
    end
end

test('one changed game writes a new content-addressed generation partition without overwriting committed ones', function()
    fill(PAGE_SIZE * 3)
    rebuild_index()
    drain()
    local old_path, old_part2 = find_part('^flow%.json%.part%-g1%-p2%-s%d+%-%x+%.json$')
    assert(old_path and type(old_part2) == 'string' and #old_part2 > 0)
    local id = PAGE_SIZE + 3
    library[id].is_favorite, calls = true, {}
    assert(event('game.favorite_changed', id).published)
    assert(table.concat(calls, ' ') == 'kv.get games.query kv.set fs.write fs.write kv.set')
    -- Committed partition from gen 1 must stay untouched; gen 2 wrote its own content-addressed path.
    assert(files[old_path] == old_part2)
    local new_path, new_part2 = find_part('^flow%.json%.part%-g2%-p2%-s%d+%-%x+%.json$')
    assert(new_path and new_path ~= old_path and new_part2 ~= old_part2)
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

test('changes during an export coalesce and never publish the stale snapshot', function()
    fill(81)
    files['flow.json'] = 'previous'
    rebuild_index()
    library[1].is_hidden = true
    for _ = 1, 5 do assert(event('game.metadata_changed', 1).coalesced) end
    assert(#jobs == 1)
    local writes_to_target = {}
    local orig_write = broker['fs.write']
    broker['fs.write'] = function(p)
        orig_write(p)
        if p.path == 'flow.json' then writes_to_target[#writes_to_target + 1] = files['flow.json'] end
    end
    assert(drain() >= 1)
    broker['fs.write'] = orig_write
    assert(#writes_to_target == 1)
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2 and #jobs == 0)
end)

test('dirty rebuild discarded without replacing last good projection even if corrective pass fails', function()
    fill(81)
    rebuild_index()
    drain()
    local last_good = files['flow.json']
    rebuild_index()
    library[1].is_hidden = true
    assert(event('game.metadata_changed', 1).coalesced)
    denied = 'fs.write'
    local res = run(table.remove(jobs, 1))
    denied = nil
    assert(not res.ok and files['flow.json'] == last_good)
end)

test('failed dirty-state persistence still blocks stale publication via in-memory invalidation and schedules rebuild', function()
    fill(81)
    rebuild_index()
    drain()
    local last_good = files['flow.json']

    -- Start gen 2 rebuild (page 1 staged, continuation queued).
    assert(rebuild_index().ok)
    assert(#jobs == 1)

    -- Hide game 1, send change event while ALL kv.set calls FAIL:
    -- must report dirty_persist_failed AND enqueue a fallback clean rebuild job!
    library[1].is_hidden = true
    denied = 'kv.set'
    local evt = event('game.metadata_changed', 1)
    assert(not evt.ok and evt.code == 'dirty_persist_failed')
    assert(#jobs == 2 and jobs[2].kind == 'flow.rebuild_index')
    -- Even if the continuation runs while kv.set is still broken, it must NEVER publish gen 2.
    local blocked = run(jobs[1])
    assert(not blocked.ok and files['flow.json'] == last_good)
    denied = nil

    -- Once kv.set recovers, running queued jobs discards gen 2 without publishing stale rows.
    local writes_to_target = 0
    local orig_write = broker['fs.write']
    broker['fs.write'] = function(p)
        orig_write(p)
        if p.path == 'flow.json' then writes_to_target = writes_to_target + 1 end
    end
    assert(drain() >= 1)
    broker['fs.write'] = orig_write
    assert(writes_to_target >= 1)
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2)
end)

test('single kv.set failure during changed survives a fresh worker restart via redundant dirty_gen marker', function()
    fill(81)
    rebuild_index()
    drain()
    local last_good = files['flow.json']

    -- Start gen 2 rebuild (page 1 staged).
    assert(rebuild_index().ok)
    assert(#jobs == 1)

    -- Hide game 1 and fail kv.set ONLY on STATE_KEY ('projection') while DIRTY_KEY ('dirty_gen') succeeds!
    library[1].is_hidden = true
    local orig_kv_set = broker['kv.set']
    broker['kv.set'] = function(p)
        if p.key == STATE_KEY then error('simulated projection state kv.set failure') end
        return orig_kv_set(p)
    end
    local evt = event('game.metadata_changed', 1)
    broker['kv.set'] = orig_kv_set
    assert(evt.ok and evt.coalesced)

    -- Simulate a FRESH restarted worker instance: wipe in-memory INVALIDATED_GEN!
    INVALIDATED_GEN = 0

    local stale_published = false
    local orig_write = broker['fs.write']
    broker['fs.write'] = function(p)
        orig_write(p)
        if p.path == 'flow.json' then
            local d = decode(files['flow.json'])
            if #d.games == 81 then stale_published = true end
        end
    end
    assert(drain() >= 1)
    broker['fs.write'] = orig_write
    assert(not stale_published)
    assert(files['flow.json'] ~= last_good)
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2)
end)

test('digest16 is strictly non-commutative and Game 1/2 palindrome or Game 16/61 never collide on retry', function()
    assert(digest16('Game 16') ~= digest16('Game 61'))
    assert(digest16('ab') ~= digest16('ba'))
    assert(digest16('0123456789ab') ~= digest16('0123456789ba'))
    assert(digest16('0123456789abGame 16') ~= digest16('0123456789abGame 61'))
    assert(digest16('Game 1Game 2Game 2Game 1') ~= digest16('Game 2Game 1Game 1Game 2'))

    -- Final-commit retry changing 'Game 1Game 2Game 2Game 1' -> 'Game 2Game 1Game 1Game 2' under a deduplicating broker!
    fill(61)
    library[61].name = 'Game 1Game 2Game 2Game 1'
    local orig_write, orig_kv_set = broker['fs.write'], broker['kv.set']
    local write_keys = {}
    broker['fs.write'] = function(p)
        if write_keys[p.idempotency_key] then return '{"ok":true}' end
        write_keys[p.idempotency_key] = true
        return orig_write(p)
    end
    assert(rebuild_index().ok)
    assert(run(table.remove(jobs, 1)).ok)
    assert(run(table.remove(jobs, 1)).ok)
    local final_job = table.remove(jobs, 1)

    -- Allow part_seq/pub_seq reserves, fail only the final commit kv.set.
    broker['kv.set'] = function(p)
        if p.idempotency_key:find(':commit:') then error('commit kv.set failure') end
        return orig_kv_set(p)
    end
    assert(not run(final_job).ok)
    broker['kv.set'] = orig_kv_set
    assert(decode(files['flow.json']).games[61].name == 'Game 1Game 2Game 2Game 1')

    library[61].name = 'Game 2Game 1Game 1Game 2'
    local retried = run(final_job)
    broker['fs.write'] = orig_write
    assert(retried.ok and retried.published)
    assert(decode(files['flow.json']).games[61].name == 'Game 2Game 1Game 1Game 2')
end)

test('monotonic pub_seq prevents key reuse across 61 -> 60 -> 61 repeated failed final commits', function()
    fill(61)
    local orig_write, orig_kv_set = broker['fs.write'], broker['kv.set']
    local write_keys = {}
    broker['fs.write'] = function(p)
        if write_keys[p.idempotency_key] then return '{"ok":true}' end
        write_keys[p.idempotency_key] = true
        return orig_write(p)
    end
    assert(rebuild_index().ok)
    assert(run(table.remove(jobs, 1)).ok)
    assert(run(table.remove(jobs, 1)).ok)
    local final_job = table.remove(jobs, 1)

    local fail_commit = function(p)
        if p.idempotency_key:find(':commit:') then error('commit kv.set failure') end
        return orig_kv_set(p)
    end

    -- Attempt 1 (61 games): publishes 61, fails final commit.
    broker['kv.set'] = fail_commit
    assert(not run(final_job).ok)
    assert(#decode(files['flow.json']).games == 61)

    -- Attempt 2 (60 games): hides game 61, publishes 60, fails final commit.
    library[61].is_hidden = true
    assert(not run(final_job).ok)
    assert(#decode(files['flow.json']).games == 60)

    -- Attempt 3 (61 games again!): unhides game 61, commit succeeds -> MUST publish 61 (not stay at 60)!
    library[61].is_hidden = false
    broker['kv.set'] = orig_kv_set
    local ok3 = run(final_job)
    broker['fs.write'] = orig_write
    assert(ok3.ok and ok3.published and ok3.games == 61)
    assert(#decode(files['flow.json']).games == 61)
end)

test('legacy 6-field shard manifest fails closed and triggers clean full rebuild without dropping games', function()
    fill(41)
    rebuild_index()
    drain()
    local state = decode(kv[STATE_KEY])
    -- Inject a legacy 6-field shard (missing digest16) into the committed manifest!
    state.committed.shards = '0:1:1:20:0:4000 ' .. state.committed.shards:match('^%S+%s+(.*)$')
    kv[STATE_KEY] = encode(state)

    -- Mutating game 41 must NOT silently drop the first 20 games; it must trigger a clean full rebuild!
    library[41].is_favorite = true
    local res = event('game.favorite_changed', 41)
    assert(res.ok and not res.published)
    drain()
    local doc = projection()
    assert(#doc.games == 41 and doc.games[1].id == 1 and doc.games[41].is_favorite)
end)

test('missing active.count fails closed in shard_list and triggers a clean rebuild without Lua error', function()
    fill(41)
    assert(rebuild_index().ok)
    assert(#jobs == 1)
    local state = decode(kv[STATE_KEY])
    state.active.count = nil
    kv[STATE_KEY] = encode(state)

    local res = run(table.remove(jobs, 1))
    assert(res.ok)
    drain()
    local doc = projection()
    assert(#doc.games == 41 and doc.games[1].id == 1 and doc.games[41].id == 41)
end)

test('failed rebuild cannot corrupt next published projection or reuse idempotency keys', function()
    fill(81)
    rebuild_index()
    drain()
    local g1_path, g1_part1 = find_part('^flow%.json%.part%-g1%-p1%-s%d+%-%x+%.json$')
    assert(g1_path and g1_part1 ~= nil)

    library[1].is_hidden = true
    local orig_kv_set = broker['kv.set']
    broker['kv.set'] = function(p)
        if p.idempotency_key:find(':page:') then error('simulated kv.set failure after staging page 1') end
        return orig_kv_set(p)
    end
    local failed = rebuild_index()
    broker['kv.set'] = orig_kv_set
    assert(not failed.ok and failed.code == 'state_failed')
    assert(files[g1_path] == g1_part1)

    library[81].is_favorite = true
    local res = event('game.favorite_changed', 81)
    assert(res.ok)
    drain()
    local doc = projection()
    assert(#doc.games == 80 and doc.games[1].id == 2 and doc.games[80].id == 81 and doc.games[80].is_favorite)
end)

test('61-game continuation retry after failed kv.set uses distinct monotonic part_seq paths and keys', function()
    fill(61)
    local orig_write, orig_kv_set = broker['fs.write'], broker['kv.set']
    local write_keys = {}
    broker['fs.write'] = function(p)
        if write_keys[p.idempotency_key] then return '{"ok":true}' end
        write_keys[p.idempotency_key] = p.path
        return orig_write(p)
    end

    -- Start rebuild: page 1 succeeds, page 2 allows part_seq reserve + stage, then fails page save & abandon
    -- so KV still holds active = { gen = 1, after = 20, count = 1 } while part_seq advanced!
    assert(rebuild_index().ok)
    local page2_job = table.remove(jobs, 1)
    broker['kv.set'] = function(p)
        if p.idempotency_key:find(':page:') or p.idempotency_key:find(':abandon:') then
            error('kv.set unavailable during page 2 save and abandon')
        end
        return orig_kv_set(p)
    end
    local res = run(page2_job)
    broker['kv.set'] = orig_kv_set
    assert(not res.ok and res.code == 'state_failed')

    local first_p2_path, first_p2_content = find_part('^flow%.json%.part%-g1%-p2%-s%d+%-%x+%.json$')
    assert(first_p2_path ~= nil)

    -- Mutate game 25 (in page 2) without changing generation, then retry the SAME continuation job!
    library[25].is_favorite = true
    assert(run(page2_job).ok)
    drain()
    broker['fs.write'] = orig_write

    -- Original staged file is untouched AND a second monotonic part_seq file exists for the mutated page 2.
    assert(files[first_p2_path] == first_p2_content)
    local p2_count = 0
    for path in pairs(files) do
        if path:find('^flow%.json%.part%-g1%-p2%-s%d+%-%x+%.json$') then p2_count = p2_count + 1 end
    end
    assert(p2_count == 2)
    local doc = projection()
    assert(#doc.games == 61 and doc.games[25].is_favorite)
end)

test('failed final commit retry under deduplicating broker republishes with new manifest key and matching counts', function()
    fill(61)
    local orig_write, orig_kv_set = broker['fs.write'], broker['kv.set']
    local write_keys = {}
    broker['fs.write'] = function(p)
        if write_keys[p.idempotency_key] then return '{"ok":true}' end
        write_keys[p.idempotency_key] = true
        return orig_write(p)
    end

    -- Run pages 1..3 so only the final page (game 61) remains queued.
    assert(rebuild_index().ok)
    assert(run(table.remove(jobs, 1)).ok)
    assert(run(table.remove(jobs, 1)).ok)
    assert(#jobs == 1)
    local final_job = table.remove(jobs, 1)

    -- Allow pub_seq reserve + final stage + publish (61 games), then fail final commit kv.set!
    broker['kv.set'] = function(p)
        if p.idempotency_key:find(':commit:') then error('kv.set failed on final commit') end
        return orig_kv_set(p)
    end
    local failed_commit = run(final_job)
    broker['kv.set'] = orig_kv_set
    assert(not failed_commit.ok and failed_commit.code == 'state_failed')
    assert(#decode(files['flow.json']).games == 61)

    -- Now hide game 61 and retry the SAME final continuation job:
    -- Content-addressed publish key must differ so deduplicating broker publishes 60 games matching manifest!
    library[61].is_hidden = true
    local retried = run(final_job)
    broker['fs.write'] = orig_write
    assert(retried.ok and retried.published and retried.games == 60)
    local doc = projection()
    assert(#doc.games == 60)
    local ui = decode(ui_resolve('{"slot":"settings.flow-exporter"}'))
    assert(ui.payload.rows[3].value == '60')
end)

test('oversized single row exceeding MAX_PARTITION_BYTES is rejected cleanly with row_too_large', function()
    files['flow.json'] = 'previous'
    local huge = string.rep('Z', 60000)
    library = {game(1, {name = huge}), game(2, {name = huge})}
    local res = rebuild_index()
    assert(not res.ok and res.code == 'row_too_large')
    assert(files['flow.json'] == 'previous')
    for path, content in pairs(files) do
        if path ~= 'flow.json' then assert(#content <= MAX_PARTITION_BYTES) end
    end
end)

test('oversized projection above the limit of Core with valid rows is rejected without replacing flow.json', function()
    files['flow.json'] = 'previous'
    -- The real limit takes a thousand jobs to reach, so this one is lowered: 15 rows of ~3,200 bytes pass it.
    assert(MAX_PROJECTION_BYTES == 33554432)
    MAX_PROJECTION_BYTES = 40000
    local big_name = string.rep('X', 3000)
    local orig_query = broker['games.query']
    broker['games.query'] = function(p)
        local page, more = {}, false
        local total = 15
        for id = p.after_id + 1, total do
            if #page == p.limit then more = true break end
            page[#page + 1] = encode(game(id, {name = big_name}))
        end
        return '{"games":[' .. table.concat(page, ',') .. '],"has_more":' .. tostring(more) .. '}'
    end
    local res = rebuild_index()
    while res.ok and #jobs > 0 do
        res = run(table.remove(jobs, 1))
    end
    broker['games.query'], MAX_PROJECTION_BYTES = orig_query, 33554432
    assert(not res.ok and res.code == 'projection_too_large')
    assert(files['flow.json'] == 'previous')
end)

test('large CJK and emoji rows shrink query batch before decode and keep every partition within MAX_PARTITION_BYTES', function()
    -- 6,000 CJK chars (18,000 UTF-8 bytes) and 6,000 emoji (24,000 UTF-8 bytes): six rows exceed MAX_PAGE_INPUT_BYTES!
    local cjk = string.rep('\228\184\173', 6000)
    local emoji = string.rep('\240\159\142\174', 6000)
    library = {}
    for id = 1, 6 do
        local prefix = (id % 3 == 0) and '   ' or ''
        library[id] = game(id, {name = prefix .. ((id % 2 == 0) and emoji or cjk) .. id})
    end
    local observed_limits = {}
    local orig_query = broker['games.query']
    broker['games.query'] = function(p)
        observed_limits[#observed_limits + 1] = p.limit
        return orig_query(p)
    end
    assert(rebuild_index().ok)
    drain()
    broker['games.query'] = orig_query
    -- Page 1 had to shrink limit below PAGE_SIZE before decoding the oversized raw response.
    assert(#observed_limits > 2 and observed_limits[2] < PAGE_SIZE)
    for path, content in pairs(files) do
        if path ~= 'flow.json' then assert(#content <= MAX_PARTITION_BYTES) end
    end
    projection()
end)

test('malformed broker pages fail cleanly and preserve the last good index', function()
    fill(5)
    rebuild_index()
    local good = files['flow.json']
    assert(#decode(good).games == 5)

    local bad_payloads = {
        '{"games":{"unexpected":1}}',
        '{"games":{}}',
        '{"games":[],"has_more":true}',
        '{"games":[],"has_more":"yes"}',
        '{"games":[null],"has_more":false}',
        '{"games":[' .. encode(game(2)) .. ',' .. encode(game(1)) .. '],"has_more":false}',
        '{"games":[' .. encode(game(1)) .. ',' .. encode(game(1)) .. '],"has_more":false}',
    }
    local orig_query = broker['games.query']
    for _, payload in ipairs(bad_payloads) do
        broker['games.query'] = function() return payload end
        local res = rebuild_index()
        assert(not res.ok, 'expected failure for ' .. payload)
        assert(files['flow.json'] == good, 'last good projection must stay intact for ' .. payload)
    end
    broker['games.query'] = orig_query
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

-- In six parts, because all the crashes together pass the steps of a call.
for part = 1, 6 do
    test('a crash at any host call recovers by running the job again, part ' .. part, function()
        PAGE_SIZE = 2
        fill(PAGE_SIZE * 2 + 1)
        rebuild_index()
        drain()
        local real, total = pcall, #calls
        for at = part, total, 6 do
            files, jobs, kv, keys, calls = {['flow.json'] = 'previous'}, {}, {}, {}, {}
            INVALIDATED_GEN = 0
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
        PAGE_SIZE = 20
    end)
end

test('broker failures report, keep the last projection and allow a fresh start', function()
    fill(PAGE_SIZE + 1)
    for method, reason in pairs({['games.query'] = 'query_failed', ['fs.write'] = 'write_failed',
        ['jobs.enqueue'] = 'enqueue_failed', ['kv.get'] = 'state_unavailable', ['kv.set'] = 'state_failed'}) do
        files, jobs, kv, keys = {['flow.json'] = 'previous'}, {}, {}, {}
        INVALIDATED_GEN = 0
        denied = method
        local result = rebuild_index()
        assert(not result.ok and result.code == reason and files['flow.json'] == 'previous')
        denied = nil
        jobs = {}
        assert(rebuild_index().ok)
        drain()
        projection()
    end
end)

test('a broker that ignores the cursor cannot publish duplicates', function()
    fill(PAGE_SIZE + 1)
    local orig_query = broker['games.query']
    broker['games.query'] = function(p) p.after_id = 0 return orig_query(p) end
    rebuild_index()
    local result = run(table.remove(jobs, 1))
    broker['games.query'] = orig_query
    assert(result.code == 'unordered_page' and not files['flow.json'])
end)

test('actions, parameters and timestamps are validated', function()
    assert(decode(action_invoke('{"action_id":"other"}')).code == 'unknown_action')
    assert(decode(action_invoke('[')).code == 'invalid_params' and decode(job_run('7')).code == 'invalid_params')
    assert(decode(action_invoke('[]')).code == 'invalid_params')
    decode(action_invoke('{"action_id":"flow.rebuild_index","generated_at":"now\\""}'))
    assert(decode(files['flow.json']).generated_at == '')
end)

test('null fields count as absent', function()
    fill(2)
    local result = decode(job_run('{"event":"game.imported","payload":null,"generation":null,"after":null,'
        .. '"game_id":null,"job_id":null,"generated_at":null}'))
    assert(result.published and not table.concat(calls, ' '):find('progress'))
    projection()
end)

test('every failure has a sentence of its own and the store its name', function()
    for code, sentence in pairs(said) do
        local reply = decode(failure(code))
        assert(reply.code == code and reply.error == sentence and sentence:find('^%u') and not sentence:find('_'))
    end
    library = {game(1, {primary_source = 'epic-library'}), game(2, {primary_source = null, effective_playtime_s = null})}
    rebuild_index()
    local rows = decode(files['flow.json']).games
    assert(rows[1].primary_source == 'Epic' and rows[2].primary_source == '' and rows[2].effective_playtime_s == 0)
end)

test('settings are declarative rows', function()
    fill(3)
    rebuild_index()
    local ui = decode(ui_resolve('{"slot":"settings.flow-exporter"}'))
    assert(ui.slot == 'settings.flow-exporter' and ui.component == 'metadata-rows')
    assert(ui.payload.rows[1].value == 'Al día' and ui.payload.rows[2].value == '27/12/2026' and ui.payload.rows[3].value == '3')
    assert(ui_resolve('{"slot":"settings.other"}') == 'null')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
