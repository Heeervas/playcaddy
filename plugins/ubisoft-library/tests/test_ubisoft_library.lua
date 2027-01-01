test_store({
    plugin = 'ubisoft-library', store = 'ubisoft', name = 'Ubisoft Connect', launcher = 'Ubisoft Connect', play = 'Jugar en Ubisoft Connect',
    id = '42', other = '43', address = 'uplay://launch/42/0',
    file = { path = 'installed.json', content = '[{"id":"42","name":"Demo","path":"C:/Demo"}]' },
    web = [[{"games":[null,{"launchId":"42","name":"Online","installPath":"C:/Wrong"},{"launchId":43,"name":"Online"}]}]],
})

-- Added under its space it would be there twice: the imported games carry the number.
test('a game that the account names only by its space is left out', function()
    store_with({}, says([[{"ownedGames":[{"spaceId":"space-one","launchId":42,"name":"Known"},{"spaceId":"space-two","name":"Unknown"}]}]]))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['42'].name }, { 1, 'Known' })
end)

-- The same text that the app is tested to write: core/app/plugin_files_tests.blood.
test('the games that the app finds on this PC', function()
    store_with({ { path = 'installed.json', content = '[{"id":"635","name":"Nova","path":"D:\\\\Games\\\\Nova"},{"id":"720","name":"Faro","path":"D:\\\\Games\\\\Faro"}]' } })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    same(found['635'], { store_game_id = '635', name = 'Nova', is_installed = true, install_directory = 'D:\\Games\\Nova' })
    for _, id in ipairs({ '0', '12a', 'uplay' }) do
        store_with({ { path = 'installed.json', content = '[{"id":"' .. id .. '","name":"Not a game","path":"D:/Games/Nova"}]' } })
        same(sync().ok, true)
        same(#sent, 0)
    end
end)

finish_tests()
