test_store({
    plugin = 'gog-library', store = 'gog', name = 'GOG', launcher = 'GOG Galaxy', play = 'Abrir en GOG Galaxy', always = true,
    id = '42', other = '43', address = 'goggalaxy://openGameView/42',
    file = { path = 'C:/Demo/goggame-42.info', content = [[{"gameId":"42","rootGameId":"42","name":"Demo"}]] },
    web = [[{"items":[{"platform_id":"gog","external_id":"42","title":"Online"},
                     {"platform_id":"gog","external_id":43,"title":"Online"}]}]],
})

local RELEASES = 'https://galaxy-library.gog.com/users/me/releases'
local PARTIAL = 'Puede faltar algún juego: no se pudo completar la sincronización de GOG'

test('follow encoded cursors through linked accounts and enrich each missing GOG title once', function()
    local urls = {}
    local replies = {
        [RELEASES] = [[{"items":[null,{"platform_id":"steam","external_id":"1"},
            {"platform_id":"epic","external_id":"2"},{"platform_id":"psn","external_id":"3"}],
            "next_page_token":"a+/=&"}]],
        [RELEASES .. '?page_token=a%2B%2F%3D%26'] = [[{"items":[{"id":"7","platform_id":"gog","external_id":"42"},
            {"platform_id":"gog","external_id":"0"},{"platform_id":"gog","external_id":"bad/1"},
            {"external_id":"5"}],"next_page_token":"last"}]],
        [RELEASES .. '?page_token=last'] = [[{"items":[{"platform_id":"gog","external_id":42},
            {"platform_id":"gog","external_id":"43","title":"Given"}],"next_page_token":null}]],
        ['https://api.gog.com/products/42?locale=en-US'] = '{"title":"From product"}',
    }
    store_with({}, function(url)
        urls[#urls + 1] = url
        return replies[url] or 'unexpected'
    end)
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['42'].name, found['43'].name }, { 2, 'From product', 'Given' })
    same({ #urls, urls[1], urls[4] }, { 4, RELEASES, 'https://api.gog.com/products/42?locale=en-US' })
    sent = {}
    same(sync().ok, true)
    same({ #urls, proposed()['42'].name }, { 7, 'From product' })
end)

test('a repeated cursor, refusal or oversized page keeps earlier games without recording success', function()
    local first = [[{"items":[{"platform_id":"gog","external_id":"1","title":"One"}],"next_page_token":"again"}]]
    for _, last in ipairs({ first, 404, 503, '{"items":[]}' .. (' '):rep(900000), '{"items":{}}' }) do
        local requests = 0
        store_with({}, function(url)
            requests = requests + 1
            if url == RELEASES then return first end
            if type(last) == 'number' then return 'refused', last end
            return last
        end)
        fails(sync(), PARTIAL)
        local found, count = proposed()
        same({ requests, count, found['1'].name }, { 2, 1, 'One' })
        same(found['1'].is_installed, nil)
        same(kv.last, nil)
    end
end)

test('a delisted product is omitted from both proposals and achievement jobs', function()
    store_with({}, function(url)
        if url == RELEASES then
            return [[{"items":[{"platform_id":"gog","external_id":"1","client_id":"101"},{"platform_id":"gog","external_id":"2"}]}]]
        end
        if url == 'https://api.gog.com/products/1?locale=en-US' then return 'missing', 404 end
        return '{"id":2,"title":"Two","client_id":"102"}'
    end)
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['2'].name }, { 1, 'Two' })
    assert(kv.last)
    same(#queue, 1)
    same(queue[1].kind, 'Logros de GOG')
    same(queue[1].payload.titles, { { id = '2', client = '102' } })
end)

test('product errors still warn and preserve named games', function()
    for _, status in ipairs({ 500, 'offline', 200 }) do
        store_with({}, function(url)
            if url == RELEASES then
                return [[{"items":[{"platform_id":"gog","external_id":"1"},
                    {"platform_id":"gog","external_id":"2","title":"Two","client_id":"102"}]}]]
            end
            if status == 'offline' then error('offline', 0) end
            if status == 500 then return '{"id":1,"title":"Ignored"}', status end
            return 'invalid JSON', status
        end)
        fails(sync(), PARTIAL)
        local found, count = proposed()
        same({ count, found['2'].name }, { 1, 'Two' })
        same(kv.last, nil)
        same(#queue, 0)
    end
end)

test('pages and product titles share a request budget; the next sync can finish', function()
    local items, requests = json_array(), 0
    for id = 1, 100 do items[id] = { platform_id = 'gog', external_id = id } end
    store_with({}, function(url)
        requests = requests + 1
        if url == RELEASES then return json_encode({ items = items }) end
        return '{"title":"Game"}'
    end)
    fails(sync(), PARTIAL)
    same(requests, 100)
    same(kv.last, nil)
    same(select(2, proposed()), 99)
    sent = {}
    same(sync().ok, true)
    same(requests, 102)
    same(select(2, proposed()), 100)
end)

test('an extra is not a game, and a file must be about the game of its name', function()
    store_with({ { path = 'goggame-5.info', content = '{"gameId":"5","rootGameId":"42","name":"Extra"}' } })
    same(sync().ok, true)
    store_with({ { path = 'goggame-5.info', content = '{"gameId":"42","name":"Demo"}' } })
    fails(sync(), 'No se entendieron los archivos de GOG Galaxy en este PC')
    same(#sent, 0)
end)

test('only GOG clients qualify, including after a linked page; failures keep the library', function()
    for _, status in ipairs({ 200, 503 }) do
        local calls = 0
        store_with({}, function(url)
            if url == RELEASES then return [[{"items":[{"platform_id":"steam","client_id":"23","external_id":"42"}],"next_page_token":"more"}]] end
            if url == RELEASES .. '?page_token=more' then
                return [[{"items":[{"platform_id":"gog","external_id":"42","client_id":"101","title":"A"},
                    {"platform_id":"gog","external_id":"43","title":"B"}]}]]
            end
            calls = calls + 1
            if url == 'https://gameplay.gog.com/clients/101/users/me/achievements' then
                return [[{"items":[{"achievement_key":"win","name":"Won","visible":false,"rarity":2.5,
                    "date_unlocked":"2025-01-02T03:04:05Z"}]}]], status
            end
        end)
        shelf[1].sources = { { plugin_id = 'gog-library', store_game_id = '42' } }
        same(sync().ok, true)
        run_queue()
        same({ calls, select(2, proposed()) }, { 1, 2 })
        if status == 200 then
            same(written.achievements.game_id, 7)
            same(written.achievements.achievements[1], { key = 'win', name = 'Won', hidden = true,
                rarity_percent = 2.5, unlocked = true, unlocked_at = '2025-01-02T03:04:05Z' })
        else
            same(written.achievements, nil)
        end
    end
end)

test('client metadata from the product survives the title cache and does not cross stores', function()
    local products = 0
    store_with({}, function(url)
        if url == RELEASES then return [[{"items":[{"platform_id":"gog","external_id":"42"}]}]] end
        if url == 'https://api.gog.com/products/42?locale=en-US' then
            products = products + 1
            return [[{"id":42,"client_id":"998","title":"Demo"}]]
        end
        if url == 'https://gameplay.gog.com/clients/998/users/me/achievements' then
            return [=[[{"AchievementKey":"key","Visible":true,"Name":"Demo"}]]=]
        end
    end)
    shelf[1].sources = { { plugin_id = 'steam-library', store_game_id = '42' } }
    same(sync().ok, true)
    run_queue()
    same(written.achievements, nil)
    shelf[1].sources[1].plugin_id = 'gog-library'
    same(sync().ok, true)
    run_queue()
    same({ products, written.achievements.achievements[1].key }, { 1, 'key' })
end)

test('installation capabilities only describe the selected store copy and never launch a client', function()
    store_with()
    on_copy('gog-library', '42', false)
    local reply = press('gog.manage')
    same({ reply.ok, reply.store_game_id, reply.fallback }, { true, '42', 'Abrir en GOG' })
    same(reply.capabilities, { manage_installation = true, dlc = true, cloud_saves = false })
    on_copy('steam-library', '42', true)
    same(press('gog.manage').ok, false)
    same(sent.launched, nil)
end)

finish_tests()
