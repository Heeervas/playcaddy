-- The game that shows what he likes comes last, on another page than the ones it decides about.
local SHELF = {{id = 2, name = 'Match', genres = {'rpg'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 30},
    {id = 3, name = 'Done', completed = true, critic_score = 100, community_score = 100},
    {id = 4, name = 'Popular', critic_score = 100, community_score = 100},
    {id = 8, name = 'Other', genres = {'Sports'}, effective_playtime_s = 7200},
    {id = 9, name = 'Played', genres = {'RPG', 'RPG'}, developers = {'Studio'}, tags = {'Co-op'}, effective_playtime_s = 72000}}

local function refresh()
    assert(press('play-next.refresh').pending)
    return run_queue()
end

local function summary()
    return json_encode(kv.live.summary)
end

local function cards()
    local shown = view('fullscreen.home')
    return shown and shown.payload.cards
end

local function settings()
    local shown = view('settings.play-next')
    local rows = json_decode(json_encode(shown.payload.rows))
    for _, row in ipairs(shown.more[1].payload.rows or {}) do
        rows[#rows + 1] = row
    end
    return rows
end

test('taste is taken from the whole library before any game is scored', function()
    games(copy(SHELF), 2)
    same(refresh().ok, true)
    same(kv.live.summary.games, 5)
    same(kv.live.summary.picks, { { game_id = 2, score = 600 }, { game_id = 4, score = 450 } })
    local paged = summary()
    page_size = 1000
    refresh()
    same(summary(), paged)
end)

test('equal scores keep the older game first and only ten are kept', function()
    local all = {}
    for id = 1, 14 do
        all[id] = { id = id, name = 'Game ' .. id, critic_score = id == 14 and 90 or 50 }
    end
    games(all)
    refresh()
    local shown = cards()
    same({ #shown, shown[1].game_id, shown[2].game_id, shown[10].game_id }, { 10, 14, 1, 9 })
end)

test('one series or one studio does not take every place, unless there is nothing else', function()
    local all = {}
    for id = 1, 14 do
        all[id] = { id = id, name = 'Game ' .. id, critic_score = 100 - id, developers = { id < 7 and 'Big' or 'Studio ' .. id }, series = { id < 4 and 'Saga' or 'Saga ' .. id } }
    end
    games(all)
    refresh()
    local ids = {}
    for i, card in ipairs(cards()) do ids[i] = card.game_id end
    same(ids, { 1, 4, 7, 8, 9, 10, 11, 12, 13, 14 })
    for id = 9, 14 do shelf[id].is_hidden = true end
    refresh()
    ids = {}
    for i, card in ipairs(cards()) do ids[i] = card.game_id end
    same(ids, { 1, 2, 3, 4, 5, 6, 7, 8 })
end)

test('a failure keeps the last picks and says so in plain words', function()
    games(copy(SHELF), 2)
    refresh()
    local before = json_encode(kv.live)
    refused['games.query'] = 'failed'
    fails(refresh(), 'no se ha podido leer tu biblioteca')
    same(json_encode(kv.live), before)
    fails(press('other'), 'Play Next no conoce esa acción')
end)

test('a cut at any point ends in the same result, and he always sees a whole one', function()
    games(copy(SHELF), 2)
    cut_everywhere('play-next.refresh', summary, function() shelf[3].critic_score = 1 end)
end)

test('a game he has hidden, removed, finished or played since is not offered any more', function()
    games(copy(SHELF))
    for id = 10, 14 do
        shelf[#shelf + 1] = { id = id, name = 'Game ' .. id, critic_score = 50 }
    end
    refresh()
    same(#cards(), 7)
    shelf[6].is_hidden, shelf[7].completed, shelf[8].effective_playtime_s = true, true, 7200
    shelf[9].name = 'Renamed'
    table.remove(shelf, 10)
    same({ #cards(), cards()[3].title, #settings() }, { 3, 'Renamed', 4 })
    for _, game in ipairs(shelf) do
        game.is_hidden = true
    end
    same(cards(), nil)
end)

test('the shelf and the settings show plain titles in Spanish', function()
    games(copy(SHELF))
    same({ cards() == nil, settings()[1].value }, { true, 'Nunca' })
    shelf[1].name = '<b>x</b>javascript:alert(1)'
    refresh()
    same({ cards()[1].title, cards()[1].subtitle }, { '(b)x(/b)javascript_alert(1)', 'Empezado' })
    local rows = settings()
    same({ rows[1].value, rows[3].label, rows[3].value }, { '1/1/2026', '2', 'Popular · Sin empezar' })
    local more = view('settings.play-next').more
    same(more[#more].payload.actions[1].id, 'play-next.refresh')
    same(library_sync('{}'), 'null')
end)

finish_tests()
