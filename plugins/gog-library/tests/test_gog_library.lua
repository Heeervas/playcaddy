test_store({
    plugin = 'gog-library', store = 'gog', name = 'GOG', launcher = 'GOG Galaxy', play = 'Abrir en GOG Galaxy', always = true,
    id = '42', other = '43', address = 'goggalaxy://openGameView/42',
    file = { path = 'C:/Demo/goggame-42.info', content = [[{"gameId":"42","rootGameId":"42","name":"Demo"}]] },
    web = [[{"products":[null,{"id":42,"title":"Online"},{"id":43,"title":"Online"},{"id":0,"title":"X"}]}]],
})

local function page(total, ids, pages)
    local products = json_array()
    for id in ids:gmatch('%d+') do
        products[#products + 1] = { id = tonumber(id), title = 'G' }
    end
    return json_encode({ totalPages = pages or 3, totalProducts = total, products = products })
end

-- A store that answers these pages, `false` for one it refuses.
local function pages(bodies)
    return function(url)
        local body = bodies[tonumber(url:match('&page=(%d+)$'))]
        return body or 'refused', body and 200 or 503
    end
end

test('every page is read', function()
    store_with({}, pages({ page(3, '1'), page(3, '2'), page(3, '3') }))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['3'].name }, { 3, 'G' })
end)

test('a list that stops before its end is said as far as it got, and nothing goes missing', function()
    for _, last in ipairs({ false, page(3, ''), (' '):rep(890000), (' '):rep(900001) }) do
        store_with({}, pages({ page(3, '1'), page(3, '2'), last }))
        fails(sync(), 'Se trajeron 2 de tus 3 juegos de GOG, el resto sigue como estaba')
        local found, count = proposed()
        same({ count, found['1'].is_installed == nil, kv.last == nil }, { 2, true, true })
    end
end)

test('a page sent twice, half repeated or with another total is not the whole list', function()
    for bodies, count in pairs({
        [{ page(3, '1'), page(3, '1'), page(3, '3') }] = '1 de tus 3 juegos',
        [{ page(6, '1,2'), page(6, '2,3'), page(6, '4,5') }] = '5 de tus 6 juegos',
        [{ page(3, '1'), page(4, '2'), page(4, '3') }] = '2 de tus 4 juegos',
        [{ page(3, '1'), page(2, '2,3,4'), page(2, '5') }] = '4 de tus juegos' }) do
        store_with({}, pages(bodies))
        fails(sync(), 'Se trajeron ' .. count .. ' de GOG, el resto sigue como estaba')
        same(kv.last, nil)
    end
end)

test('an extra is not a game, and a file must be about the game of its name', function()
    store_with({ { path = 'goggame-5.info', content = '{"gameId":"5","rootGameId":"42","name":"Extra"}' } })
    same(sync().ok, true)
    store_with({ { path = 'goggame-5.info', content = '{"gameId":"42","name":"Demo"}' } })
    fails(sync(), 'No se entendieron los archivos de GOG Galaxy en este PC')
    same(#sent, 0)
end)

finish_tests()
