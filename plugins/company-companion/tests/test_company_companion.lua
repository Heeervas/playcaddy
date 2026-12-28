local SHELF = {
    {id = 1, name = 'One', developers = {'Ñandú  Soft'}, publishers = {'Big'}, is_installed = true, effective_playtime_s = 7200, user_score = 80},
    {id = 2, name = 'Two', developers = {'Ñandú Soft', 'ñandú soft'}, publishers = {'BIG'}, completed = true, effective_playtime_s = 1800, user_score = 91},
    {id = 3, name = 'Three', developers = {'Big'}}, {id = 4, name = 'Four'}, {id = 5, name = 'Five', publishers = {'big'}}}

local function refresh()
    assert(press('company-companion.refresh').pending)
    return run_queue()
end

local function shown(id)
    about(id)
    local reply = view('details.game-relations')
    return reply and reply.payload.items
end

local function companies()
    local out = { json_encode(kv.live.summary) }
    for place = 0, 31 do
        out[#out + 1] = json_encode(kv[kv.live.run .. '/companies:' .. place])
    end
    return table.concat(out)
end

test('totals and games are put together over every page and role', function()
    games(copy(SHELF), 2)
    same(refresh().ok, true)
    same({ kv.live.summary.games, kv.live.summary.companies }, { 5, 4 })
    for name in pairs(kv) do
        assert(not name:find('part:'), name)
    end
    local items = shown(1)
    same(#items, 2)
    same({ items[1].title, items[1].subtitle }, { 'Two', 'Ñandú Soft · estudio' })
    same({ items[2].title, items[2].subtitle }, { 'Five', 'Big · editora' })
    same(items[2].meta, '3 juegos, 1 instalado, 1 terminado, 2 h jugadas, nota media 86')
    assert(not shown(3) and not shown(4))
end)

-- The run on his library ended here: a page of six games with 25 companies was refused.
test('a page with many companies in few games is read like any other', function()
    local all = {}
    for id = 1, 6 do
        all[id] = {id = id, name = 'Game ' .. id, developers = {'Shared'}, publishers = {}}
        for n = 1, 12 do all[id].publishers[n] = 'Publisher ' .. id .. '-' .. n end
    end
    games(all)
    same(refresh().ok, true)
    same({ kv.live.summary.companies, #shown(1) }, { 73, 5 })
end)

test('a cut at any point ends in the same result, and he always sees a whole one', function()
    games(copy(SHELF))
    cut_everywhere('company-companion.refresh', companies, function() shelf[5].publishers = {'New'} end, nil, 11)
end)

test('a part that cannot be read stops the work, and what he sees stays', function()
    games(copy(SHELF), 2)
    refresh()
    local before = companies()
    press('company-companion.refresh')
    for _ = 1, 3 do
        run_job(table.remove(queue, 1))
    end
    kv[kv.names.run .. '/part:2:0'] = nil
    same(run_queue().ok, false)
    same(companies(), before)
    refused['games.query'] = 'failed'
    fails(refresh(), 'no se ha podido leer tu biblioteca')
    fails(press('other'), 'Company Companion no conoce esa acción')
end)

test('names are shown as they are now and as plain text', function()
    games(copy(SHELF))
    same(view('settings.company-companion').payload.rows[1].value, 'Nunca')
    refresh()
    shelf[2].name = '<b>x</b>javascript:alert(1)'
    same(shown(1)[1].title, '(b)x(/b)javascript_alert(1)')
    shelf[2] = { id = 2 }
    same(#shown(1), 1)
    local rows = view('settings.company-companion').payload.rows
    same({ rows[1].value, rows[2].value, rows[3].value }, { '1/1/2026', '5', '4' })
    same(view('settings.company-companion').more[1].payload.actions[1].id, 'company-companion.refresh')
end)

finish_tests()
