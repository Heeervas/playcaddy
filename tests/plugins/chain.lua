-- `caddy.chain`, with a plugin that keeps the names of the games of each page and shows them all.
local KIND = 'Repasar los nombres'
local broken

local function names(state)
    local rows, after = caddy.page({ after_id = state.after, fields = { 'name' } })
    local found = caddy.list()
    for i, game in ipairs(rows) do
        found[i] = game.name
    end
    state.pages = state.pages + 1
    -- One value for the later pieces and another for the result.
    caddy.chain.put({ ['draft:' .. state.pages] = found })
    if after then
        state.after = after
        return caddy.chain.next(state)
    end
    local all = caddy.list()
    for page = 1, state.pages do
        for _, name in ipairs(caddy.chain.get('draft:' .. page)) do
            all[#all + 1] = name
        end
    end
    caddy.chain.put({ names = all }, true)
    if broken then
        caddy.chain.get('nothing')
    end
    return caddy.chain.publish({ pages = state.pages })
end

function action_invoke(raw)
    return caddy.answer(raw, function()
        return caddy.chain.start(KIND, { after = 0, pages = 0 })
    end)
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        return caddy.chain.run(request, names)
    end)
end

local function shown()
    local text = 'nothing'
    caddy.answer('{}', function()
        local summary, get = caddy.chain.live()
        text = summary and summary.pages .. ' ' .. table.concat(get('names'), ',') or text
    end)
    return text
end

local function start()
    games({ { id = 1, name = 'Faro' }, { id = 2, name = 'Mar' }, { id = 5, name = 'Isla' } }, 2)
    broken = false
end

test('a chain goes on from job to job and shows its result at the end', function()
    start()
    same(shown(), 'nothing')
    same(press('x'), { ok = true, pending = true })
    same(next(kv), nil, 'the button writes nothing')
    same(queue[1].kind, KIND)
    same(run_job(table.remove(queue, 1)), { ok = true, pending = true })
    same(queue[1].kind, KIND, 'the next piece has the same name')
    same(shown(), 'nothing', 'not before the end')
    same(run_queue(), { ok = true })
    same(shown(), '2 Faro,Mar,Isla')
    same(kv.work, nil)
    same(kv.names, nil)
end)

test('a chain that is cut at any point ends in the same result', function()
    start()
    cut_everywhere('x', shown, function()
        shelf[3].name = 'Playa'
    end)
end)

test('a new run takes the place of one that is half done', function()
    start()
    press('x')
    run_job(table.remove(queue, 1))
    local old = table.remove(queue, 1)
    press('x')
    run_job(table.remove(queue, 1))
    same(run_job(old), { ok = true, superseded = true })
    same(#queue, 1)
    same(run_queue().ok, true)
    same(shown(), '2 Faro,Mar,Isla')
end)

test('a late first piece of an older run leaves the newer one alone', function()
    start()
    press('x')
    local old = table.remove(queue, 1)
    press('x')
    run_job(table.remove(queue, 1))
    local work = kv.work
    same(run_job(old), { ok = true, superseded = true })
    assert(kv.work == work and kv.names.run == work.run, 'the newer run lost its work')
    same(run_queue().ok, true)
    same(run_job(old), { ok = true, superseded = true }, 'also when the newer one has ended')
    same(shown(), '2 Faro,Mar,Isla')
    -- What was stored with a clock that was wrong does not stop the work for ever.
    press('x')
    clock = clock - 100000
    press('x')
    queue = { queue[2] }
    same(run_queue(), { ok = true })
end)

test('the next run cleans what a cancelled one left', function()
    start()
    press('x')
    run_queue()
    local before = shown()
    press('x')
    run_job(table.remove(queue, 1))
    queue = {}
    local left = kv.work.run
    same(shown(), before)
    press('x')
    run_queue()
    for name in pairs(kv) do
        assert(not name:find(left, 1, true) and name ~= 'work' and name ~= 'names', name .. ' is left')
    end
end)

test('a late retry of a finished run leaves the newer one alone', function()
    start()
    press('x')
    run_job(table.remove(queue, 1))
    local last, before = queue[1], {}
    for name, value in pairs(kv) do
        before[name] = value
    end
    calls = 0
    run_queue()
    -- Again, cut before its last write: the result is on show and the work is still written down.
    kv, cut, calls = before, calls, 0
    run_job(last)
    cut = nil
    assert(shown() ~= 'nothing' and kv.work)
    press('x')
    run_job(table.remove(queue, 1))
    local work, written = kv.work, kv.names
    same(run_job(last), { ok = true })
    assert(kv.work == work and kv.names == written, 'the newer run lost its work')
    same(run_queue(), { ok = true })
    same(kv.work, nil)
end)

test('what the app refuses ends the piece and leaves the result', function()
    start()
    press('x')
    run_queue()
    local before = shown()
    for method, sentence in pairs({ ['kv.get'] = 'no se ha podido leer por dónde iba este trabajo; prueba otra vez',
        ['kv.set'] = 'no se ha podido guardar por dónde iba este trabajo; prueba otra vez',
        ['games.query'] = 'no se ha podido leer tu biblioteca', ['jobs.enqueue'] = 'este trabajo se ha quedado a medias; prueba otra vez' }) do
        queue = {}
        press('x')
        refused[method] = 'failed'
        fails(run_queue(), sentence)
        refused = {}
        same(shown(), before)
    end
    refused['jobs.enqueue'] = 'busy'
    fails(press('x'), caddy.explain('busy'))
    refused, broken = {}, true
    queue = {}
    press('x')
    fails(run_queue(), 'falta algo de lo que este trabajo había guardado; prueba otra vez')
end)

test('a page says where the next one starts, and one that goes nowhere ends the request', function()
    start()
    local seen
    local function ask(after)
        return json_decode(caddy.answer('{}', function()
            local rows, following, total = caddy.page({ after_id = after, fields = { 'name' } })
            seen = { #rows, following or 'end', total }
            return { ok = true }
        end))
    end
    ask(0)
    same(seen, { 2, 2, 3 })
    ask(2)
    same(seen, { 1, 'end', 3 })
    METHODS['games.query'], one_game = function()
        return { games = json_array({ { id = 2 } }), has_more = true }
    end, METHODS['games.query']
    fails(ask(2), 'no se ha podido leer tu biblioteca')
    METHODS['games.query'] = one_game
end)

test('reads some games by their ids, and a name as it may be shown', function()
    start()
    caddy.answer('{}', function()
        local found = caddy.games({ 5, 9 }, { fields = { 'name' } })
        assert(found[5].name == 'Isla' and not found[9] and not found[1])
        same(next(caddy.games({}, {})), nil)
    end)
    same(caddy.plain('<b>Faro\n</b> JavaScript:x data:text/html'), '(b)Faro(/b) javascript_x data_text_html')
    same(caddy.day('2026-02-08T10:00:00Z'), '8/2/2026')
    assert(caddy.is_list(caddy.decode('[]')) and not caddy.is_list({}) and not caddy.is_list(nil))
    assert(caddy.is_object(caddy.decode('{}')) and not caddy.is_object(caddy.null) and not caddy.is_object('x'))
end)

finish_tests()
