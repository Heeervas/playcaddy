-- Link Utilities, against a stand-in for the app: tests/plugins/app.lua. A proposal without `metadata` replaces the links.
local function start(...)
    local links = json_array()
    for i, url in ipairs({ ... }) do
        links[i] = { name = 'Enlace ' .. i, url = url }
    end
    library({ id = 7, name = 'Faro', links = links })
end

METHODS['games.propose'] = function(p)
    written.links = p
    if not by_hand.links then
        row.links = p.links
    end
    return { ok = true, accepted = true, game_id = p.game_id }
end

local function urls()
    local found = {}
    for i, link in ipairs(row.links) do
        found[i] = link.url
    end
    return table.concat(found, ' ')
end

test('it repairs, joins and cleans, and says nothing when all is well', function()
    start('http://www.pcgamingwiki.com/w/?search=El Faro', 'steam://openurl/https://store.steampowered.com/app/9',
        'https://faro.example/?utm_source=a&b=1&FBCLID=2#c', 'https://store.steampowered.com/app/9/', 'http://viejo.example/a?b=c&amp;d')
    same(view('game.context_actions').payload.actions[1].id, 'link-utilities.tidy')
    same(press('link-utilities.tidy').message, 'Enlaces de Faro en orden')
    same(urls(), 'https://www.pcgamingwiki.com/w/?search=El%20Faro https://store.steampowered.com/app/9 https://faro.example/?b=1#c '
        .. 'http://viejo.example/a?b=c&amp;d')
    same(row.links[1].name, 'Enlace 1')
    same(view('game.context_actions'), nil)
    written.links = nil
    same(press('link-utilities.tidy').message, 'Los enlaces de Faro ya estaban en orden')
    same(written.links, nil)
end)

test('two addresses that ask for different things are two links', function()
    start('https://faro.example/ver?ruta=a', 'https://faro.example/ver?ruta=a/', 'https://faro.example/#mapa', 'https://faro.example/#mapa/')
    same(view('game.context_actions'), nil)
end)

test('it adds the page of his own copy in Steam', function()
    start('https://faro.example/', 'http://b.example', 'https://www.b.example/', 'https://store.steampowered.com/app/420/Otro')
    row.sources = json_array({ { plugin_id = 'steam-library', store_game_id = '42' } })
    press('link-utilities.tidy')
    same(urls(), 'https://faro.example/ https://www.b.example/ https://store.steampowered.com/app/420/Otro https://store.steampowered.com/app/42')
    same(view('game.context_actions'), nil)
end)

test('no link is lost: with one it does not understand it changes nothing', function()
    for _, odd in ipairs({ '/wiki', 'ftp://faro.example', 'https://yo@faro.example/', 'https://faro.example/' .. string.rep('a', 2048) }) do
        start('https://a.example/?utm_source=x', odd)
        same(view('game.context_actions'), nil)
        press('link-utilities.tidy')
        same(written.links, nil)
    end
end)

test('links that he wrote stay, and he is told', function()
    start('https://a.example/?utm_source=x')
    by_hand.links = true
    same(press('link-utilities.tidy').message, 'Los enlaces de Faro se quedan como están, porque los cambiaste tú')
end)

finish_tests()
