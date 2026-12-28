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

test_key(ACTION, bought, 'Steam')
test_pause(ACTION, bought, 'Steam')
test_silence(ACTION, bought, 'Steam')
finish_tests()
