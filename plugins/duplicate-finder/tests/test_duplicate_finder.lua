-- Append to src/main.lua as a single sandbox chunk. The app is a stand-in with the messages of plugin-v1.md.
local passed, kv, queue, refused, library = 0

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden and not p.hide_secondary_duplicates and encode(p.fields) == '["name"]')
        local rows, wanted, more = {}, {}, false
        for _, id in ipairs(p.game_ids or {}) do wanted[id] = true end
        for _, game in ipairs(library) do
            if p.game_ids and wanted[game.id] then rows[#rows + 1] = encode(game) end
            if not p.game_ids and game.id > p.after_id then
                if #rows == p.limit then
                    more = true
                    break
                end
                rows[#rows + 1] = encode(game)
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more) .. ',"total":' .. #library .. '}'
    end
    assert(p.idempotency_key ~= '')
    if method == 'kv.set' then
        kv[p.key] = p.value and encode(p.value) or nil
        return '{"ok":true,"accepted":true,"stored":true}'
    end
    assert(method == 'jobs.enqueue', method)
    queue[#queue + 1] = {kind = p.kind, payload = p.payload}
    return '{"ok":true,"accepted":true,"queued":true,"job_id":9}'
end

local function press(job)
    return decode(action_invoke('{"action_id":"duplicate-finder.scan","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end

local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end

local function test(name, fn)
    kv, queue, refused, PAGE = {}, {}, nil, 2
    library = {{id = 1, name = 'Quest: II'}, {id = 2, name = 'QUEST II™'}, {id = 3, name = 'Quest 2 GOTY'},
        {id = 4, name = 'Mega Man X'}, {id = 5}, {id = 6, name = 'Mega Man 10'}, {id = 9, name = "Quest 2 Director's Cut"},
        {id = 12, name = 'Solo'}}
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('a library of several pages gives the same groups as one page', function()
    assert(press(1).pending)
    assert(run_queue().clusters == 1)
    local paged = kv.report
    PAGE = 100
    assert(press(2).scanned == 8 and #queue == 0 and kv.report == paged and kv.scan == nil)
    local cluster = decode(paged).clusters[1]
    assert(encode(cluster.game_ids) == '[1,2,3,9]' and cluster.exact and cluster.edition and cluster.numeral)
end)

test('a new search replaces one that is half done', function()
    press(1)
    local old = table.remove(queue)
    press(2)
    assert(decode(job_run(encode(old))).superseded and #queue == 1)
    assert(run_queue().scanned == 8)
end)

test('a failure keeps the last report and says so in plain words', function()
    press(1)
    run_queue()
    local before = kv.report
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        local r = press(3)
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_') and kv.report == before)
    end
end)

test('the settings show when, how many and the names as they are now', function()
    local ask = '{"slot":"settings.duplicate-finder","now_s":1}'
    assert(decode(ui_resolve(ask)).payload.rows[1].value == 'Nunca')
    press(1)
    run_queue()
    library[1].name = 'Quest II, <renombrado>'
    local rows = decode(ui_resolve(ask)).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '8' and rows[3].value == '1')
    assert(rows[4].label == 'Quest II, (renombrado)' and rows[4].value == '4 copias: mismo título, otra edición, otra forma de escribir el número')
    assert(decode(ui_resolve('{"slot":"game.context_actions","game_id":1}')).payload.actions[1].id == 'duplicate-finder.scan')
end)

test('JSON escapes quotes, backslashes, controls and DEL without altering UTF-8', function()
    local text = '"\\é' .. string.char(127)
    for i = 0, 31 do text = text .. string.char(i) end
    local json = encode(text)
    assert(not json:find('%c') and decode(json) == text)
end)

return passed
