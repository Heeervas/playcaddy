test_store({
    plugin = 'ubisoft-library', store = 'ubisoft', name = 'Ubisoft Connect', launcher = 'Ubisoft Connect', play = 'Jugar en Ubisoft Connect',
    id = '42', other = '43', address = 'uplay://launch/42/0',
    file = { path = 'installs/42.json', content = [[{"gameId":42,"name":"Demo","installDir":"C:/Demo","installSize":700}]] },
    web = [[{"games":[null,{"launchId":"42","name":"Online","installPath":"C:/Wrong"},{"launchId":43,"name":"Online"}]}]],
})

-- Added under its space it would be there twice: the imported games carry the number.
test('a space of the account becomes a game only when this PC knows its number', function()
    store_with({ { path = 'cache/configurations/a', content = [[{"configurations":[{"spaceId":"space-one","launchId":42}]}]] } },
        says([[{"ownedGames":[{"spaceId":"SPACE-ONE","name":"Known"},{"spaceId":"space-two","name":"Unknown"}]}]]))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found['42'].name }, { 1, 'Known' })
end)

test('the card says that nothing is read from this PC for now', function()
    store_with()
    local rows = view('settings.ubisoft-library').payload.rows
    same({ #rows, rows[5].value }, { 5, 'Por ahora PlayCaddy no puede leerlos' })
end)

finish_tests()
