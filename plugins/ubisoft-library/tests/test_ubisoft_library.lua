test_store({
    plugin = 'ubisoft-library', store = 'ubisoft', name = 'Ubisoft Connect', launcher = 'Ubisoft Connect', play = 'Jugar en Ubisoft Connect',
    id = '42', other = '43', address = 'uplay://launch/42/0',
    web = [[{"games":[null,{"launchId":"42","name":"Online","installPath":"C:/Wrong"},{"launchId":43,"name":"Online"}]}]],
})

-- Added under its space it would be there twice: the imported games carry the number.
test('a game that the account names only by its space is left out', function()
    store_with({}, says([[{"ownedGames":[{"spaceId":"space-one","launchId":42,"name":"Known"},{"spaceId":"space-two","name":"Unknown"}]}]]))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['42'].name }, { 1, 'Known' })
end)

finish_tests()
