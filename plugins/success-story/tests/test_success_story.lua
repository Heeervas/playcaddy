local ACTION = 'success-story.refresh'
local API = 'https://api.steampowered.com/ISteamUserStats/'

local function bought()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' } }) })
    keys.steam = true
    on(API .. 'GetSchemaForGame/v2/?l=spanish&appid=990001', '{"game":{"gameName":"x","availableGameStats":{"stats":[{"name":"s"}],"achievements":['
        .. '{"name":"FIRST","defaultvalue":0,"displayName":"Primer puerto","hidden":0,"description":"Llega","icon":"https://i.test/a.jpg","icongray":"https://i.test/b.jpg"},'
        .. '{"name":"LAST","displayName":"Última luna","hidden":1,"icon":"https://i.test/c.jpg","icongray":"https://i.test/d.jpg"}]}}}')
    on(API .. 'GetPlayerAchievements/v1/?appid=990001', '{"playerstats":{"steamID":"1","success":true,"achievements":['
        .. '{"apiname":"FIRST","achieved":1,"unlocktime":1617883384},{"apiname":"LAST","achieved":0,"unlocktime":0}]}}')
    on(API .. 'GetGlobalAchievementPercentagesForApp/v2/?gameid=990001',
        '{"achievementpercentages":{"achievements":[{"name":"FIRST","percent":"54.5"},{"name":"LAST","percent":2.1}]}}')
end

test('writes the achievements into the game, under the name the others have', function()
    bought()
    same(press(ACTION).message, 'Steam: 1 de 2 logros conseguidos')
    same(asked[1].auth_handle, 'handle-steam')
    same(written.achievements.provider, 'successstory')
    same(written.achievements.achievements, json_array({
        { key = 'FIRST', name = 'Primer puerto', description = 'Llega', unlocked_icon = 'https://i.test/a.jpg', locked_icon = 'https://i.test/b.jpg',
            unlocked = true, unlocked_at = '2021-04-08T12:03:04Z', hidden = false, rarity_percent = 54.5 },
        { key = 'LAST', name = 'Última luna', unlocked_icon = 'https://i.test/c.jpg', locked_icon = 'https://i.test/d.jpg',
            unlocked = false, hidden = true, rarity_percent = 2.1 },
    }))
    same(view('game.badges').payload.badges, json_array({ { label = '1 de 2 logros' } }))
    same(view('details.success-story').payload, { label = 'Logros a 1/1/2026', current = 1, total = 2, unit = 'logros' })
    same(view('fullscreen.game').payload.cards, json_array({ { title = 'Logros', subtitle = '1 de 2', badge = '50 %' } }))
end)

test('a private profile changes nothing', function()
    bought()
    table.remove(web, 2)
    on(API .. 'GetPlayerAchievements/', '{"playerstats":{"error":"Profile is not public","success":false}}')
    fails(press(ACTION), 'Steam no enseña tus logros de este juego; mira si tu perfil es público')
    same(written.achievements, nil)
end)

test('a game without achievements, and one of another store', function()
    bought()
    web = {}
    on(API .. 'GetSchemaForGame/', '{"game":{}}')
    fails(press(ACTION), 'este juego no tiene logros en Steam')
    row.sources[1].plugin_id = 'gog-library'
    fails(press(ACTION), 'este juego no es de tu biblioteca de Steam')
    same(view('game.context_actions'), nil)
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Actualizar los logros de Steam')
    same(view('game.badges'), nil)
    same(view('settings.success-story').payload.rows[1].value, 'Todavía ninguna')
end)

local function answers(list)
    bought()
    table.remove(web, 2)
    on(API .. 'GetPlayerAchievements/', '{"playerstats":{"success":true,"achievements":[' .. list .. ']}}')
end

test('what Steam leaves out is never locked again', function()
    answers('')
    same(press(ACTION).ok, false)
    same(written.achievements, nil)
    answers('{"apiname":"FIRST","achieved":1,"unlocktime":1617883384}')
    same(press(ACTION).ok, true)
    same(#written.achievements.achievements, 1, 'only the one in the answer')
    same(said_line, 'Steam solo ha contestado con 1 de 2 logros; los demás se quedan como estaban')
    same(view('game.badges'), nil, 'a part is not a count')
    answers('{"apiname":"FIRST","achieved":1,"unlocktime":1617883384},{"apiname":"LAST","achieved":0},{"apiname":"LAST","achieved":1}')
    same(press(ACTION).ok, true)
    same(#written.achievements.achievements, 1, 'two answers about one say nothing')
end)

test('a date or a rarity that cannot be is left out', function()
    for _, moment in ipairs({ '0', '1', '1617883384000', '"x"' }) do
        answers('{"apiname":"FIRST","achieved":1,"unlocktime":' .. moment .. '},{"apiname":"LAST","achieved":0,"unlocktime":0}')
        table.remove(web, 2)
        on(API .. 'GetGlobal', '{"achievementpercentages":{"achievements":[{"name":"FIRST","percent":"154.5"}]}}')
        same(press(ACTION).ok, true)
        local first = written.achievements.achievements[1]
        same(first.unlocked, true)
        same(first.unlocked_at, nil, moment)
    end
    same(written.achievements.achievements[1].rarity_percent, nil)
end)

local function session_ended(duration_s)
    clock = clock + 60
    return json_decode(job_run(json_encode({
        job_id = 9, request_id = 'r9', kind = 'game.session_ended', event = 'game.session_ended',
        now_s = clock, generated_at = '2026-01-01T00:00:00Z',
        game_id = row.id, game = copy(row), duration_s = duration_s, session_id = 'sess-1',
    })))
end

test('session_ended refreshes achievements for a Steam game with valid duration', function()
    for _, duration in ipairs({ 30, 120 }) do
        bought()
        local result = session_ended(duration)
        same(result.ok, true)
        same(result.status, nil)
        same(result.message, 'Steam: 1 de 2 logros conseguidos')
        same(#asked, 3)
        same(written.achievements.provider, 'successstory')
        same(#written.achievements.achievements, 2)
    end
end)

test('session_ended silently skips non-Steam games while manual refresh still fails', function()
    bought()
    row.sources[1].plugin_id = 'gog-library'
    skips(session_ended(180), 'not_applicable', 'este juego no es de tu biblioteca de Steam')
    same(#asked, 0, 'no network call for non-Steam game')
    same(written.achievements, nil)
    fails(press(ACTION), 'este juego no es de tu biblioteca de Steam')
end)

test('session_ended silently skips very short sessions without network calls', function()
    for _, duration in ipairs({ 0, 29 }) do
        bought()
        skips(session_ended(duration), 'short_session', 'sesión demasiado corta')
        same(#asked, 0, 'no network call for short session')
        same(written.achievements, nil)
    end
end)

test('session_ended silently skips when Steam credentials are missing or game has no achievements', function()
    bought()
    keys = {}
    skips(session_ended(120), 'missing_credentials', 'faltan las credenciales de Steam')
    same(#asked, 0, 'no network call without credentials')
    same(written.achievements, nil)

    bought()
    web = {}
    on(API .. 'GetSchemaForGame/', '{"game":{}}')
    skips(session_ended(120), 'no_achievements', 'este juego no tiene logros en Steam')
    same(written.achievements, nil)
end)

test_key(ACTION, bought, 'Steam')
finish_tests()
