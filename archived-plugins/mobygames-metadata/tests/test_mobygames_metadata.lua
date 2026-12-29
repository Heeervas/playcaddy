local ACTION = 'mobygames-metadata.refresh'
local function record(id, year)
    return '{"game_id":' .. id .. ',"title":"Moonlit Harbor 2","description":"Two <a href=\\"https://www.mobygames.com/x\\">harbors</a>.","moby_score":8.1,'
        .. '"moby_url":"https://www.mobygames.com/game/' .. id .. '/moonlit-harbor-2/","genres":[{"genre_category":"Basic Genres","genre_name":"Adventure"},'
        .. '{"genre_category":"Perspective","genre_name":"Side view"}],"platforms":[{"platform_id":3,"platform_name":"Windows","first_release_date":"'
        .. year .. '-04-08"},{"platform_id":4,"platform_name":"Nintendo Switch","first_release_date":"' .. year .. '-12-01"}],'
        .. '"sample_cover":{"height":900,"image":"https://cdn.mobygames.com/covers/' .. id .. '.jpg","width":600}}'
end

local function linked_game()
    library({ id = 7, name = 'Moonlit Harbor 2', links = json_array({ { name = 'MobyGames', url = 'https://www.mobygames.com/game/90001' } }) })
    keys.mobygames = true
    on('https://api.mobygames.com/v1/games?format=normal&id=90001', '{"games":[' .. record(90001, 2021) .. ']}')
end

test('fills the game its link names, with a key it never sees', function()
    linked_game()
    same(press(ACTION).ok, true)
    same(asked[1].auth_handle, 'handle-mobygames')
    same(row.release_date, '2021-04-08')
    same(row.genres, json_array({ 'Adventure' }))
    same(row.community_score, 81)
    same(imported.cover, 'https://cdn.mobygames.com/covers/90001.jpg')
    local before = json_encode(row)
    same(press(ACTION).message, 'MobyGames: no había nada nuevo para este juego')
    same(json_encode(row), before)
end)

test('uses the year between two games of one name, or says that it is not clear', function()
    local function by_name(year)
        library({ id = 7, name = 'Moonlit Harbor 2', release_date = year })
        keys.mobygames = true
        on('https://api.mobygames.com/v1/games?format=normal&limit=10&title=Moonlit%20Harbor%202',
            '{"games":[' .. record(1, 1999) .. ',' .. record(2, 2021) .. ']}')
    end
    by_name('2021')
    same(press(ACTION).ok, true)
    same(imported.cover, 'https://cdn.mobygames.com/covers/2.jpg')
    by_name(nil)
    skips(press(ACTION), 'ambiguous', 'MobyGames tiene 2 juegos con ese nombre y no está claro cuál es el tuyo')
    same(row.description, nil)
end)

test('looks up an expanded franchise after a miss', function()
    library({ id = 7, name = 'GTA VI' })
    keys.mobygames = true
    local search = 'https://api.mobygames.com/v1/games?format=normal&limit=10&title='
    on(search .. 'GTA%20VI', '{"games":[]}')
    on(search .. 'Grand%20Theft%20Auto%20VI', '{"games":[{"title":"Grand Theft Auto VI","description":"Six"}]}')
    same(press(ACTION).ok, true)
    same(row.description, 'Six')
    same(#asked, 2)
end)

test('what he sees', function()
    linked_game()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de MobyGames')
    same(view('settings.mobygames-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link to the game before it, or a record of another game, changes nothing', function()
    linked_game()
    row.name = 'Moonlit Harbor'
    same(press(ACTION).ok, false)
    same(row.description, nil)
    linked_game()
    web = {}
    on('https://api.mobygames.com/', '{"games":[' .. record(90007, 2021) .. ']}')
    same(press(ACTION).ok, false)
    same(row.description, nil)
end)

test('leaves time between two games', function()
    linked_game()
    press(ACTION)
    local reply = press(ACTION, 1)
    same(#asked, 1, 'one request')
    same(reply.ok, false)
    same(reply.retry_after_s, 9)
    same(press(ACTION, 9).ok, true)
end)

test_link(ACTION, linked_game, 'MobyGames', true)
test_key(ACTION, linked_game, 'MobyGames')
finish_tests()
