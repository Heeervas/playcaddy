local ACTION = 'pcgamingwiki-metadata.refresh'
local PAGE = [[{{Infobox game
|cover        = Moonlit Harbor 2 cover.jpg
|developers   =
{{Infobox game/row/developer|Studio Faro}}
|publishers   =
{{Infobox game/row/publisher|Casa Faro}}
{{Infobox game/row/publisher|Otra Casa|Russia|ref=<ref>{{Refurl|url=https://example.test/a?id=1|title=x|date=2020-01-01}}</ref>}}
|engines      =
{{Infobox game/row/engine|Faro Engine}}
|release dates=
{{Infobox game/row/date|OS X|May 2, 2022}}
{{Infobox game/row/date|Windows|April 8, 2021}}
|reception    =
{{Infobox game/row/reception|Metacritic|moonlit-harbor-2|88}}
|taxonomy     =
{{Infobox game/row/taxonomy/genres            | Platform, Puzzle}}
{{Infobox game/row/taxonomy/series            | Moonlit Harbor}}
|steam appid  = 990001
|steam appid side = 990002, 990003
}}

==Game data==
{{Save game cloud syncing
|steam cloud               = true
|steam cloud notes         = 1 GiB
}}
==Video==
{{Video
|ultrawidescreen            = true
|ultrawidescreen notes      = {{Term|Hor+}}
|120 fps                    = hackable
|hdr                        = unknown
}}
==Input==
{{Input
|controller support        = true
|full controller           = false
}}
]]

local function parsed(title, text)
    return json_encode({ parse = { title = title, pageid = 5, wikitext = { ['*'] = text } } })
end

local function linked_game()
    library({ id = 7, name = 'Moonlit Harbor 2', platforms = json_array({ '1. PC (Windows)' }), features = json_array({ 'cloud saves' }),
        sources = json_array({ { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' } }),
        links = json_array({ { name = 'PCGamingWiki', url = 'https://www.pcgamingwiki.com/wiki/Moonlit_Harbor_2' } }) })
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=parse&prop=wikitext&redirects=1&page=Moonlit_Harbor_2', parsed('Moonlit Harbor 2', PAGE))
end

test('reads what the page says of the game', function()
    linked_game()
    same(press(ACTION).ok, true)
    same(row.features, json_array({ 'cloud saves', 'Ultra-widescreen', 'Controller Support' }))
    same(row.release_date, '2021-04-08')
    same(row.critic_score, 88)
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.publishers, json_array({ 'Casa Faro', 'Otra Casa' }))
    same(row.genres, json_array({ 'Platform', 'Puzzle' }))
    same(row.series, json_array({ 'Moonlit Harbor' }))
    same(#row.links, 1, 'the link it already had')
    same(view('game.badges').payload.badges, json_array({ { label = 'Ultrapanorámico' }, { label = 'Guarda en la nube' } }))
    same(press(ACTION).message, 'PCGamingWiki: no había nada nuevo para este juego')
end)

test('a page about another Steam game changes nothing', function()
    linked_game()
    row.sources[1].store_game_id = '123'
    fails(press(ACTION), 'la página «Moonlit Harbor 2» de PCGamingWiki es de otro juego de Steam')
    same(row.critic_score, nil)
    row.sources[1].store_game_id = '990003'
    same(press(ACTION).ok, true, 'a side edition is the same page')
end)

test('finds the page by its exact title and year', function()
    local function by_name(year)
        library({ id = 7, name = 'Moonlit Harbor 2', release_date = year })
        on('https://www.pcgamingwiki.com/w/api.php?format=json&action=query', '{"query":{"search":[{"ns":0,"title":"Moonlit Harbor 2: Extra","pageid":1},'
            .. '{"ns":0,"title":"Moonlit Harbor 2","pageid":2}]}}')
        on('https://www.pcgamingwiki.com/w/api.php?format=json&action=parse&prop=wikitext&redirects=1&page=Moonlit%20Harbor%202', parsed('Moonlit Harbor 2', PAGE))
    end
    by_name('2021')
    same(press(ACTION).ok, true)
    same(row.links[1].url, 'https://www.pcgamingwiki.com/wiki/Moonlit_Harbor_2')
    by_name('1999')
    skips(press(ACTION), 'no_match', 'PCGamingWiki tiene un juego con ese nombre, pero de otro año o de otra plataforma')
end)

test('search by initials, follow the expanded redirect, and reject a different sequel', function()
    local api = 'https://www.pcgamingwiki.com/w/api.php?format=json&action='
    local search = api .. 'query&list=search&srnamespace=0&srlimit=10&srprop=&srsearch='
    local function refresh(title)
        library({ id = 7, name = 'GTA VI' })
        on(search .. 'GTA%20VI', '{"query":{"search":[{"title":"Grand Theft Auto V"}]}}')
        on(search .. 'Grand%20Theft%20Auto%20VI', '{"query":{"search":[{"title":"Grand Theft Auto 6"}]}}')
        on(api .. 'parse&prop=wikitext&redirects=1&page=Grand%20Theft%20Auto%206', parsed(title, PAGE))
        return press(ACTION)
    end
    same(refresh('Grand Theft Auto VI').ok, true)
    same(#asked, 3)
    same(row.links[1].url, 'https://www.pcgamingwiki.com/wiki/Grand_Theft_Auto_VI')
    for _, wrong in ipairs({ 'Grand Theft Auto IV', 'Grand Theft Auto', 'GTA V Mod' }) do
        skips(refresh(wrong), 'no_match', 'PCGamingWiki ha contestado con otro juego que se llama «' .. wrong .. '»')
        same(row.links, nil)
    end
end)

test('a link with escaped letters stays one page', function()
    linked_game()
    row.links[1].url = 'https://www.pcgamingwiki.com/wiki/Faro_%26_Mar'
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=parse&prop=wikitext&redirects=1&page=Faro_%26_Mar', parsed('Faro & Mar', PAGE))
    same(press(ACTION).ok, true)
end)

test('no page', function()
    linked_game()
    web = {}
    on('https://www.pcgamingwiki.com/', '{"error":{"code":"missingtitle","info":"x"}}')
    skips(press(ACTION), 'no_match', 'PCGamingWiki no tiene página de este juego')
end)

test('only a PC game has the button', function()
    linked_game()
    same(view('game.context_actions').payload.actions[1].label, 'Ver qué admite en PC según PCGamingWiki')
    row.platforms = json_array({ 'Nintendo Switch' })
    same(view('game.context_actions'), nil)
    skips(press(ACTION), 'not_applicable', 'PCGamingWiki solo tiene juegos de PC, y este es de otra plataforma')
    same(view('settings.pcgamingwiki-metadata').payload.rows[1].value, 'Todavía ninguna')
end)

test('a link to the game before it, or a page moved to another, changes nothing', function()
    linked_game()
    row.sources, row.name = nil, 'Moonlit Harbor'
    skips(press(ACTION), 'no_match', 'el enlace a PCGamingWiki de este juego lleva a otro que se llama «Moonlit Harbor 2»')
    same(row.critic_score, nil)
    library({ id = 7, name = 'Moonlit Harbor' })
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=query', '{"query":{"search":[{"title":"Moonlit Harbor"}]}}')
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=parse', parsed('Moonlit Harbor 2', PAGE))
    skips(press(ACTION), 'no_match', 'PCGamingWiki ha contestado con otro juego que se llama «Moonlit Harbor 2»')
    same(row.critic_score, nil)
end)

test('a page that is not of a game gives nothing, and never a link', function()
    linked_game()
    row.links, web = nil, {}
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=query', '{"query":{"search":[{"title":"Moonlit Harbor 2"}]}}')
    on('https://www.pcgamingwiki.com/w/api.php?format=json&action=parse', parsed('Moonlit Harbor 2', "'''Moonlit Harbor 2''' may refer to:\n* [[A]]\n"))
    skips(press(ACTION), 'no_match', 'PCGamingWiki no tiene página de este juego')
    same(row.links, nil)
end)

test_link(ACTION, function()
    linked_game()
    row.sources = nil
end, 'PCGamingWiki')

finish_tests()
