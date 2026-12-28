local URL = 'https://catalog.gamepass.com/sigls/v2?language=es-ES&market=ES&id='
local PC = '609d944c-d395-4c0a-9ea4-e9f39b52c1ad'
local LEAVING = 'cc7fc951-d00f-410e-9e02-5e4628e04163'
local EA = '1d33fbb9-b895-4732-a8ca-a55c8b99fa2c'

-- As the service answers: the first row describes the list.
local function sigl(id, ids)
    local rows = json_array({ { siglId = id, title = 'Lista', description = '', requiresShuffling = 'False', imageUrl = '' } })
    for _, product in ipairs(ids) do
        rows[#rows + 1] = { id = product }
    end
    return json_encode(rows)
end

-- With `bad`, that is what comes for the games that are leaving.
local function catalog(bad, status)
    web = {}
    on(URL .. PC, sigl(PC, { '9ABCDEF12345', '9ABCDEF12346' }))
    on(URL .. LEAVING, bad or sigl(LEAVING, { '9ABCDEF12345' }), status)
    on(URL .. EA, sigl(EA, { '9ABCDEF12345' }))
end

local function on_game(plugin, id)
    row = { id = 7, name = 'Demo', sources = json_array({ { game_id = 7, plugin_id = plugin, store_game_id = id } }) }
end

local function refresh()
    return press('gamepass-catalog.refresh')
end

test('the catalog is kept whole and marks the games that carry its product', function()
    library({ id = 7 })
    catalog()
    on_game('xbox-cloud', 'XCloudGame__9ABCDEF12345')
    same(view('game.badges'), nil)
    same(refresh().count, 2)
    same(#asked, 3)
    same(view('game.badges').payload.badges, { { label = 'Game Pass', tone = 'accent' }, { label = 'Se va pronto de Game Pass', tone = 'warning' } })
    on_game('xbox-library', '9abcdef12345')
    local rows = view('details.details').payload.rows
    same({ rows[1].value, rows[2].value }, { 'Incluido, pero se va pronto', 'EA Play' })
    on_game('xbox-cloud', 'XCloudGame__9ABCDEF12346')
    same(#view('game.badges').payload.badges, 1)
end)

test('no mark for a package name, another product or another store', function()
    library({ id = 7 })
    catalog()
    refresh()
    for id, plugin in pairs({ ['Studio.Sky_123456789abcd'] = 'xbox-library', XCloudGame__9ABCDEF99999 = 'xbox-cloud', ['9ABCDEF12345'] = 'epic-library' }) do
        on_game(plugin, id)
        assert(not view('game.badges') and not view('details.details'), id)
    end
end)

test('a failure leaves the catalog as it was', function()
    library({ id = 7 })
    catalog()
    refresh()
    local before = json_encode(kv.catalog)
    catalog('[{"id":"../bad"}]')
    fails(refresh(), 'El catálogo de Game Pass llegó con un formato que no se entiende')
    catalog('{}')
    fails(refresh(), 'El catálogo de Game Pass llegó con un formato que no se entiende')
    catalog('', 502)
    same(refresh().ok, false)
    catalog('', 429)
    same(refresh().retry_after_s, 60)
    same(json_encode(kv.catalog), before)
    fails(press('other'), 'Game Pass no conoce esa acción')
end)

test('the settings say when and how many', function()
    library({ id = 7 })
    same(view('settings.gamepass-catalog').payload.rows[1].value, 'Nunca')
    catalog()
    library_sync('{"kind":"library.sync","job_id":5,"generated_at":"2026-12-28T10:00:00Z"}')
    local rows = view('settings.gamepass-catalog').payload.rows
    same({ rows[1].value, rows[2].value, rows[3].value }, { '28/12/2026', '2', '1' })
end)

finish_tests()
