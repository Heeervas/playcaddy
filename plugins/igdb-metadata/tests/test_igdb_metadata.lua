local ACTION = 'igdb-metadata.refresh'
local function record(name, year, platform)
    return '{"id":1,"name":"' .. name .. '","slug":"moonlit-harbor-2","url":"https://www.igdb.com/games/moonlit-harbor-2","summary":"Two harbors.",'
        .. '"first_release_date":' .. (year == 2021 and 1617840000 or 915235200) .. ',"aggregated_rating":87.6,"rating":80.2,"total_rating":84,'
        .. '"cover":{"id":5,"image_id":"co1abc"},"artworks":[{"id":6,"image_id":"ar2def"}],"genres":[{"id":8,"name":"Adventure"}],'
        .. '"franchises":[{"id":9,"name":"Moonlit Harbor"}],"platforms":[{"id":6,"name":"' .. platform .. '"}],"release_dates":[{"id":3,"y":' .. year .. '}],'
        .. '"involved_companies":[{"id":1,"company":{"id":2,"name":"Studio Faro"},"developer":true,"publisher":false},'
        .. '{"id":2,"company":{"id":3,"name":"Casa Faro"},"developer":false,"publisher":true}]}'
end

local function linked_game()
    library({ id = 7, name = 'Moonlit Harbor 2', links = json_array({ { name = 'IGDB', url = 'https://www.igdb.com/games/moonlit-harbor-2' } }) })
    keys.twitch = true
    on('https://api.igdb.com/v4/games', '[' .. record('Moonlit Harbor 2', 2021, 'PC (Microsoft Windows)') .. ']')
end

test('fills the game its link names, with a key it never sees', function()
    linked_game()
    same(press(ACTION).ok, true)
    same(asked[1].method, 'POST')
    same(asked[1].auth_handle, 'handle-twitch')
    same(asked[1].body:find('where slug = "moonlit-harbor-2";', 1, true) ~= nil, true)
    same(row.description, 'Two harbors.')
    same(row.release_date, '2021-04-08')
    same(row.critic_score, 88)
    same(row.community_score, 80)
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.publishers, json_array({ 'Casa Faro' }))
    same(row.series, json_array({ 'Moonlit Harbor' }))
    same(imported.cover, 'https://images.igdb.com/igdb/image/upload/t_cover_big_2x/co1abc.jpg')
    same(imported.background, 'https://images.igdb.com/igdb/image/upload/t_1080p/ar2def.jpg')
    same(press(ACTION).message, 'IGDB: no había nada nuevo para este juego')
end)

test('uses the platform and the year between games of one name', function()
    library({ id = 7, name = 'Moonlit "Harbor" 2', platforms = json_array({ '1. PC (Windows)' }), release_date = '2021-04-08' })
    keys.twitch = true
    on('https://api.igdb.com/v4/games', '[' .. record('Moonlit Harbor 2', 1999, 'PC (Microsoft Windows)') .. ','
        .. record('Moonlit Harbor 2', 2021, 'PC (Microsoft Windows)') .. ',' .. record('Moonlit Harbor 2', 2021, 'Nintendo Switch') .. ']')
    same(press(ACTION).ok, true)
    same(asked[1].body:find('search "Moonlit  Harbor  2";', 1, true) ~= nil, true)
    same(row.release_date, '2021-04-08')
end)

test('tries the expanded name and chooses a wide HD artwork near 16:9', function()
    library({ id = 7, name = 'GTA VI' })
    keys.twitch = true
    on('https://api.igdb.com/v4/games', '[]')
    refused['http.request'] = function(p)
        if p.body:find('search "Grand Theft Auto VI";', 1, true) then
            web[1].body = '[{"name":"Grand Theft Auto VI","artworks":['
                .. '{"image_id":"portrait","width":1600,"height":2400},{"image_id":"low","width":640,"height":360},'
                .. '{"image_id":"wide","width":3000,"height":1000},{"image_id":"hd","width":1920,"height":1080}]}]'
        end
    end
    same(press(ACTION).ok, true)
    same(#asked, 2)
    assert(asked[1].body:find('artworks.width,artworks.height', 1, true))
    same(imported.background, 'https://images.igdb.com/igdb/image/upload/t_1080p/hd.jpg')
end)

test('nothing found', function()
    linked_game()
    row.links, web = nil, {}
    on('https://api.igdb.com/', '[]')
    skips(press(ACTION), 'no_match', 'IGDB no tiene ningún juego que se llame exactamente así')
end)

test('what he sees', function()
    linked_game()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de IGDB')
    same(view('settings.igdb-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link may have another title, but a record of another page changes nothing', function()
    linked_game()
    row.name = 'Moonlit Harbor'
    same(press(ACTION).ok, true)
    assert(row.description)
    linked_game()
    row.links[1].url = 'https://www.igdb.com/games/moonlit-harbor-2--1'
    same(press(ACTION).ok, false)
    same(row.description, nil)
end)

test_link(ACTION, linked_game, 'IGDB', true)
test_key(ACTION, linked_game, 'IGDB')

test('search separates renditions, bounds each role and skips non-HD or unsafe art', function()
    linked_game()
    local data = json_decode(web[1].body)
    local arts = data[1].artworks
    for _, art in ipairs({ { image_id = 'small', width = 1200, height = 720 },
        { image_id = 'tall', width = 1920, height = 2400 }, { image_id = '../bad', width = 1920, height = 1080 } }) do
        arts[#arts + 1] = art
    end
    for i = 1, 21 do
        arts[#arts + 1] = { image_id = 'hd' .. i, width = 3840, height = 2160 }
    end
    web[1].body = json_encode(data)
    local found = search_art({ 'cover', 'background' }, 99).candidates
    same(#found, 19)
    local base = 'https://images.igdb.com/igdb/image/upload/'
    same(found[1].url, base .. 't_cover_big_2x/co1abc.jpg')
    same(found[1].thumb_url, base .. 't_cover_big/co1abc.jpg')
    same(found[2].url, base .. 't_1080p/hd1.jpg')
    same(found[2].thumb_url, base .. 't_screenshot_med/hd1.jpg')
    same(found[2].width, nil, 'source size is not rendition size')
    same(found[19].asset_id, 'hd18')
    same(asked[1].auth_handle, 'handle-twitch')
    same(#search_art({ 'background' }, 2).candidates, 2)
    row.name, row.links = 'Moonlit Harbor 3', nil
    data[1].slug = 'moonlit-harbor-2'
    web[1].body = json_encode(data)
    local missed = search_art({ 'cover' })
    same(#missed.candidates, 0)
    same(missed.suggestions[1].url, 'https://www.igdb.com/games/moonlit-harbor-2')
end)

test('exposes the first IGDB video as a canonical YouTube link exactly once', function()
    for _, id in ipairs({ 'aB_23-67890', 'bad', '1234567890!', 'abcdefghijk&list=1' }) do
        linked_game()
        local data = json_decode(web[1].body)
        data[1].videos = json_array({ { video_id = id } })
        web[1].body = json_encode(data)
        same(press(ACTION).ok, true)
        assert(asked[1].body:find('videos.video_id', 1, true))
        same(press(ACTION).ok, true)
        if id == 'aB_23-67890' then
            same(#row.links, 2)
            same(row.links[2].url, 'https://www.youtube.com/watch?v=' .. id)
        else same(#row.links, 1) end
    end
end)

finish_tests()
