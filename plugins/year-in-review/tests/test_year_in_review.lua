-- Year in Review, against a stand-in for the app: tests/plugins/app.lua and shelf.lua. Today is 1 January 2026.
local PLAYED

METHODS['sessions.query'] = function(p)
    local found = json_array()
    for _, one in ipairs(PLAYED) do
        if not p.year or one[1] == p.year then
            found[#found + 1] = { game_id = one[2], year = one[1], month = 1, duration_s = one[3] }
        end
    end
    return { sessions = found, has_more = false }
end

local function start()
    games({
        { id = 1, name = 'Faro', genres = json_array({ '🏰 Aventura', 'Puzle' }), store = 'steam', effective_playtime_s = 999999 },
        { id = 2, name = 'Mar', genres = json_array({ 'Aventura' }), store = 'xbox' }, { id = 3, name = 'SteamVR', store = 'steam' },
        { id = 4, name = 'Isla', is_hidden = true, genres = json_array({ 'Puzle' }) }, { id = 5, name = 'Nada', effective_playtime_s = 7200 },
    })
    PLAYED = { { 2025, 1, 3600 }, { 2025, 1, 1800 }, { 2025, 2, 7200 }, { 2025, 3, 90000 }, { 2025, 4, 80000 }, { 2023, 1, 60 }, { 2023, 4, 60 } }
end

test('the page of a game has its hours of each year and its place, by sessions alone', function()
    start()
    about(1)
    same(view('details.details').payload.rows, { { label = '2025', value = '1 h 30 min, el 2.º que más jugaste' },
        { label = '2023', value = '1 min, tu juego del año' } })
    for _, id in ipairs({ 3, 5 }) do
        about(id)
        same(view('details.details'), nil, 'a program, or a game without sessions')
    end
    about(4)
    same(view('details.details').payload.rows[1].value, '22 h 13 min', 'a hidden game has no place')
end)

test('the card has what the lounge does not, without programs or hidden games', function()
    start()
    same(view('settings.year-in-review').payload.rows, {
        { label = 'Géneros de 2025', value = 'Aventura 3 h 30 min, Puzle 1 h 30 min' }, { label = 'Tiendas de 2025', value = 'Xbox 2 h, Steam 1 h 30 min' },
        { label = 'Con su primera sesión en 2025', value = 'Mar' }, { label = 'Géneros de 2023', value = 'Aventura 1 min, Puzle 1 min' },
        { label = 'Tiendas de 2023', value = 'Steam 1 min' }, { label = 'Con su primera sesión en 2023', value = '' },
    })
    PLAYED = {}
    same(view('settings.year-in-review').payload.rows[1].value, 'Aparecerán cuando tengas sesiones con fecha')
    refused['sessions.query'] = 'failed'
    same(view('settings.year-in-review'), nil)
end)

finish_tests()
