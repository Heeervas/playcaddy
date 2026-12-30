local SHELF = {{id = 1, name = 'Quest: II'}, {id = 2, name = 'QUEST II™'}, {id = 3, name = 'Quest 2 GOTY'},
    {id = 4, name = 'Mega Man X'}, {id = 5}, {id = 6, name = 'Mega Man 10'}, {id = 9, name = "Quest 2 Director's Cut"},
    {id = 12, name = 'Solo'}}

local function scan()
    return press('duplicate-finder.scan')
end

local function report()
    local live = kv.live
    return json_encode({ live.summary, kv[live.run .. '/clusters'], kv[live.run .. '/undecided'] })
end

local function settings()
    return view('settings.duplicate-finder').payload.rows
end

test('a library of several pages gives the same groups as one page', function()
    games(SHELF, 2)
    assert(scan().pending)
    same(queue[1].kind, 'Buscar copias parecidas en la biblioteca')
    same(run_queue().ok, true)
    local paged = report()
    page_size = 1000
    scan()
    run_queue()
    same(report(), paged)
    local clusters = kv[kv.live.run .. '/clusters']
    same(#clusters, 1)
    same(clusters[1], { title = 'quest 2', game_ids = { 1, 2, 3, 9 }, exact = true, edition = true, numeral = true })
end)

test('a failure keeps the last report and says so in plain words', function()
    games(SHELF, 2)
    scan()
    run_queue()
    local before = json_encode(kv.live)
    refused['games.query'] = 'failed'
    scan()
    fails(run_queue(), 'no se ha podido leer tu biblioteca')
    same(json_encode(kv.live), before)
    fails(press('other'), 'Duplicate Finder no conoce esa acción')
end)

test('the settings show when, how many and the names as they are now', function()
    games(SHELF, 2)
    same(settings()[1].value, 'Nunca')
    scan()
    run_queue()
    shelf[1] = { id = 1, name = 'Quest II, <renombrado>' }
    local rows = settings()
    same({ rows[1].value, rows[2].value, rows[3].value, rows[4].value }, { '1/1/2026', '8', '0', '1' })
    same(rows[5], { label = 'Quest II, (renombrado)', value = '4 copias: mismo título, otra edición, otra forma de escribir el número' })
    same(view('settings.duplicate-finder').more[1].payload.actions[1].id, 'duplicate-finder.scan')
end)

test('a cut at any point ends in the same result, and he always sees a whole one', function()
    games(copy(SHELF), 2)
    cut_everywhere('duplicate-finder.scan', report, function() shelf[8].name = 'Quest 2' end)
end)

test('games with one title and years apart have a section of their own that says why', function()
    games({{id = 1, name = 'Void', release_date = '1993-12-10'}, {id = 2, name = 'Void', release_date = '2016'},
        {id = 3, name = 'Near II', release_date = '2009-12-31'}, {id = 4, name = 'Near 2', release_date = '2010-01-01'},
        {id = 5, name = 'Later', release_date = '2010'}, {id = 6, name = 'Later', release_date = '9998-01-01'}, {id = 7, name = 'Later'},
        {id = 8, name = 'Old', release_date = '2001'}, {id = 9, name = 'Old Remastered', release_date = '2015'}}, 2)
    scan()
    run_queue()
    local rows = settings()
    same(rows[3], { label = 'Mismo título con años distintos, no se juntan solos', value = '1' })
    same(rows[4], { label = 'Void', value = 'Uno es de 1993 y otro de 2016, puede que no sean el mismo juego' })
    same({ rows[5].value, rows[6].value }, { '4', '2 copias: mismo título, años distintos' })
    for _, field in ipairs({ 'is_hidden', 'is_secondary' }) do
        shelf[2][field] = true
        same(settings()[3].value, '0')
        shelf[2][field] = nil
    end
end)

finish_tests()
