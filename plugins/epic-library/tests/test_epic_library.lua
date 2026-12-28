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

finish_tests()
