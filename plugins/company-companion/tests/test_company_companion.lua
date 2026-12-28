-- Append to src/main.lua as a single sandbox chunk, then call run_test(1), run_test(2)... until nil, so that
-- each test has the steps of a call of its own. The app is a stand-in with the messages of plugin-v1.md.
local tests, passed, kv, queue, refused, library = {}, 0

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    if method == 'games.query' then
        assert(p.include_hidden == false)
        local rows, wanted, more = {}, {}, false
        for _, id in ipairs(p.game_ids or {}) do wanted[id] = true end
        for _, game in ipairs(library) do
            local asked = p.game_ids and wanted[game.id] or not p.game_ids and game.id > p.after_id
            if asked and #rows == p.limit then more = true end
            if asked and #rows ~= p.limit then
                local row = {id = game.id}
                for _, field in ipairs(p.fields) do row[field] = game[field] end
                rows[#rows + 1] = encode(row)
            end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more) .. '}'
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
    return decode(action_invoke('{"action_id":"company-companion.refresh","job_id":' .. job .. ',"game_id":1,"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function run_queue()
    local last
    while queue[1] do last = decode(job_run(encode(table.remove(queue, 1)))) end
    return last
end
local function shown(id)
    for _, game in ipairs(library) do
        if game.id == id then
            local reply = decode(ui_resolve(encode({slot = 'details.game-relations', game_id = id, game = game})))
            return reply ~= null and reply.payload.items or nil
        end
    end
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    kv, queue, refused, PAGE = {}, {}, nil, 2
    library = {{id = 1, name = 'One', developers = {'Ñandú  Soft'}, publishers = {'Big'}, is_installed = true, effective_playtime_s = 7200, user_score = 80},
        {id = 2, name = 'Two', developers = {'Ñandú Soft', 'ñandú soft'}, publishers = {'BIG'}, completed = true, effective_playtime_s = 1800, user_score = 91},
        {id = 3, name = 'Three', developers = {'Big'}}, {id = 4, name = 'Four'}, {id = 5, name = 'Five', publishers = {'big'}}}
    tests[n][2]()
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

test('totals and games are put together over every page and role', function()
    assert(press(1).pending)
    local last = run_queue()
    assert(last.ok and last.games == 5 and last.companies == 4 and kv.work == nil)
    for key in pairs(kv) do assert(not key:find('^part:')) end
    local items = shown(1)
    assert(#items == 2 and items[1].title == 'Two' and items[1].subtitle == 'Ñandú Soft · estudio')
    assert(items[2].title == 'Five' and items[2].subtitle == 'Big · editora')
    assert(items[2].meta == '3 juegos, 1 instalado, 1 terminado, 2 h jugadas, nota media 86')
    assert(not shown(3) and not shown(4))
end)

-- The run on his library ended here: a page of six games with 25 companies was refused.
test('a page with many companies in few games is read like any other', function()
    PAGE = 6
    library = {}
    for id = 1, 6 do
        library[id] = {id = id, name = 'Game ' .. id, developers = {'Shared'}, publishers = {}}
        for n = 1, 12 do library[id].publishers[n] = 'Publisher ' .. id .. '-' .. n end
    end
    assert(press(1).pending and run_queue().companies == 73 and #shown(1) == 5)
end)

test('a new round replaces one that is half done', function()
    press(1)
    local old = table.remove(queue)
    kv['part:2:' .. encode(bucket('d:nobody'))] = '{"run":1,"found":{"d:nobody":{"games":[9]}}}'
    press(2)
    assert(decode(job_run(encode(old))).superseded and run_queue().companies == 4)
end)

test('a failure says so in plain words', function()
    for method, code in pairs({['games.query'] = 'library_unavailable', ['kv.set'] = 'not_saved', ['jobs.enqueue'] = 'not_queued'}) do
        refused = method
        local r = press(3)
        assert(not r.ok and r.code == code and r.error:find('^%u') and not r.error:find('_'))
    end
end)

test('names are shown as they are now and as plain text', function()
    press(1)
    run_queue()
    library[2].name = '<b>x</b>javascript:alert(1)'
    assert(shown(1)[1].title == '(b)x(/b)javascript_alert(1)')
    library[2] = {id = 2}
    assert(#shown(1) == 1)
    local rows = decode(ui_resolve('{"slot":"settings.company-companion"}')).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '5' and rows[3].value == '4')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'company-companion.refresh')
end)

-- Plain Lua has io and no step limit, so it can run them all at once.
if io then
    for n in ipairs(tests) do run_test(n) end
end
