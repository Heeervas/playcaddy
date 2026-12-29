local FILE = { path = 'Manifests/A.item', content = [[{"CatalogItemId":"c1","AppName":"Example","DisplayName":"Demo","InstallLocation":"C:/Demo","InstallSize":512}]] }

test_store({
    plugin = 'epic-library', store = 'epic', name = 'Epic Games', launcher = 'Epic Games Launcher', play = 'Jugar en Epic Games',
    id = 'Example', other = 'Second', address = 'com.epicgames.launcher://apps/Example?action=launch&silent=true', file = FILE,
    web = [[{"records":[null,{"catalogItemId":"c1","appName":"Example","title":"Online"},{"catalogItemId":"c2","appName":"Second","metadata":{"title":"Online"}},{"catalogItemId":"c3"}]}]],
})

test('the id is the AppName, extras and half installs are not games, and the .item file wins', function()
    store_with({ { path = 'LauncherInstalled.dat', content = [[{"InstallationList":[{"AppName":"Example","InstallLocation":"D:/Other"},{"ArtifactId":"Solo","InstallLocation":"D:/Solo"}]}]] }, FILE,
        { path = 'B.item', content = '{"AppName":"Extra","MainGameAppName":"Example","DisplayName":"Extra","InstallLocation":"C:/Demo"}' },
        { path = 'C.item', content = '{"AppName":"Half","DisplayName":"Half","bIsIncompleteInstall":true}' } })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    same({ found.Example.install_directory, found.Example.install_size, found.Solo.install_directory }, { 'C:/Demo', 512, 'D:/Solo' })
end)

-- A game that is not here cannot be added without a name, and must not spoil the others.
test('a game without a name is sent alone', function()
    store_with({}, says([[{"records":[{"appName":"Unnamed"},{"appName":"A","title":"A"},{"appName":"B","title":"B"}]}]]))
    sync()
    same({ #sent, sent[1].store_game_id, #sent[2].games }, { 2, 'Unnamed', 2 })
end)

test('a large library goes in batches', function()
    local records = {}
    for i = 1, 101 do
        records[i] = { appName = 'Game' .. i, title = 'Game ' .. i }
    end
    store_with({}, says(json_encode({ records = records })))
    same(sync().proposed, 101)
    same({ #sent, #sent[1].games, #sent[3].games }, { 3, 50, 1 })
end)

local ITEMS = 'https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true&platform=Windows'
local BULK = 'https://catalog-public-service-prod06.ol.epicgames.com/catalog/api/shared/namespace/demo/bulk/items?'
local OPTIONS = '&country=US&locale=en-US&includeMainGameDetails=true'

test('two encoded cursors and one catalog lookup for the namespace, even for named extras', function()
    local replies = {
        [ITEMS] = [[{"records":[{"namespace":"demo","catalogItemId":"a1","appName":"LauncherId","buildVersion":"1"},
            {"namespace":"ue","catalogItemId":"asset","appName":"Engine"}],"responseMetadata":{"nextCursor":"a+/="}}]],
        [ITEMS .. '&cursor=a%2B%2F%3D'] = [[{"records":[{"namespace":"demo","catalogItemId":"b2","appName":"DLC","title":"Extra"},
            {"namespace":"demo","catalogItemId":"secret","appName":"Beta","sandboxType":"PRIVATE"}],"responseMetadata":{"nextCursor":"b&c"}}]],
        [ITEMS .. '&cursor=b%26c'] = [[{"records":[{"namespace":"demo","catalogItemId":"c3","appName":"Tool"},
            {"namespace":"demo","catalogItemId":"d4","appName":"Plugin"},{"appName":"Last","title":"Last"}]}]],
        [BULK .. 'id=a1&id=b2&id=c3&id=d4' .. OPTIONS] = [[{
            "b2":{"categories":[{"path":"applications"}],"mainGameItem":{"id":"a1"}},
            "a1":{"title":" A Game™® ","categories":[{"path":"games"}],"mainGameItem":null},
            "d4":{"categories":[{"path":"applications"},{"path":"plugins/engine"}]},"c3":{"categories":[{"path":"tools"}]}}]],
    }
    store_with({}, function(url) return replies[url] end)
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found.LauncherId.name, found.Last.name }, { 2, 'A Game', 'Last' })
end)

test('catalog chunks contain at most 25 ids and preserve app names', function()
    local records, sizes = {}, {}
    for i = 1, 26 do records[i] = { namespace = 'demo', catalogItemId = 'c' .. i, appName = 'App' .. i } end
    store_with({}, function(url)
        if url == ITEMS then return json_encode({ records = records }) end
        if not url:find(BULK, 1, true) then return 'missing', 404 end
        local catalog, count = {}, 0
        for id in url:gmatch('id=(c%d+)') do
            count = count + 1
            catalog[id] = { title = id, categories = { { path = 'applications' } } }
        end
        sizes[#sizes + 1] = count
        return json_encode(catalog)
    end)
    same(sync().proposed, 26)
    same(sizes, { 25, 1 })
    same(proposed().App26.name, 'c26')
end)

test('a failed catalog request preserves verified and local games but stops further requests', function()
    local calls = 0
    store_with({ FILE }, function(url)
        calls = calls + 1
        if url == ITEMS then
            return [[{"records":[{"namespace":"demo","catalogItemId":"id","appName":"Game"},
                {"namespace":"other","catalogItemId":"id","appName":"Other"},
                {"namespace":"third","catalogItemId":"id","appName":"Third"}]}]]
        end
        if url == BULK .. 'id=id' .. OPTIONS then return [[{"id":{"title":"Main","categories":[{"path":"games"}]}}]] end
        return 'refused', 429
    end)
    fails(sync(), 'Puede faltar algún juego: Epic Games no dio la lista completa')
    local found, count = proposed()
    same({ count, calls, found.Game.name, found.Example.is_installed }, { 2, 3, 'Main', true })
    same(kv.last, nil)
end)

test('a repeated cursor or an oversized next page keeps the first results but not a successful sync', function()
    local first = [[{"records":[{"appName":"One","title":"Game"}],"responseMetadata":{"nextCursor":"again"}}]]
    for _, second in ipairs({ first, (' '):rep(900000) }) do
        local calls = 0
        store_with({}, function(url)
            calls = calls + 1
            if calls == 1 then return first end
            return second
        end)
        same(sync().ok, false)
        same({ calls, proposed().One.name }, { 2, 'Game' })
        same(kv.last, nil)
    end
end)

test('one playtime request covers installed and online games by artifact, not catalog id', function()
    for _, status in ipairs({ 200, 401, 404, 503 }) do
        local calls = 0
        store_with({ FILE }, function(url)
            if url == ITEMS then return [[{"records":[{"appName":"Example"},{"appName":"A","title":"A"},{"appName":"B","title":"B"}]}]] end
            if url == 'https://library-service.live.use1a.on.epicgames.com/library/api/public/playtime/account/me/all' then
                calls = calls + 1
                return [=[[{"artifactId":"A","totalTime":99},{"artifactId":"Example","totalTime":321},
                    {"artifactId":"c1","totalTime":999},{"artifactId":"B","totalTime":0}]]=], status
            end
        end)
        same(sync().ok, true)
        local games, count = proposed()
        same({ count, calls, games.Example.is_installed }, { 3, 1, true })
        same(games.Example.playtime_baseline_s, status == 200 and 321 or nil)
        same(games.A.playtime_baseline_s, status == 200 and 99 or nil)
        same(games.B.playtime_baseline_s, nil)
    end
end)

test('installation capabilities only describe the selected store copy and never launch a client', function()
    store_with()
    on_copy('epic-library', 'Example', false)
    local reply = press('epic.manage')
    same({ reply.ok, reply.store_game_id, reply.fallback }, { true, 'Example', 'Abrir en Epic' })
    same(reply.capabilities, { manage_installation = true, dlc = false, cloud_saves = true })
    on_copy('steam-library', 'Example', true)
    same(press('epic.manage').ok, false)
    same(sent.launched, nil)
end)

finish_tests()
