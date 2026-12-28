test_store({
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    id = 'Pro', other = 'D3', address = 'battlenet://Pro',
    file = { path = 'Agent/a.json', content = [[{"products":[{"productCode":"pro","name":"Demo","settings":{"installPath":"C:/Demo"}}]}]] },
    web = [[{"games":[null,{"productCode":"PRO","name":"Online"},{"productCode":"d3","name":"Online"}]}]],
})

test('a code that Battle.net cannot open is neither added nor offered', function()
    store_with({ { path = 'Agent/a.json', content = '{"products":[{"productCode":"unknown_beta","name":"Beta","installPath":"C:/Beta"}]}' } })
    same(sync().ok, true)
    same(#sent, 0)
    on_copy('battlenet-library', 'PRO', true)
    assert(view('game.context_actions'))
    on_copy('battlenet-library', 'unknown', true)
    assert(not view('game.context_actions') and view('game.badges'))
end)

test('the summary in text is read too', function()
    store_with({ { path = 'product.db', content = 'pro|Demo|C:/Demo\nfen=D:/Four' } })
    same(sync().ok, true)
    local found = proposed()
    same({ found.Pro.name, found.Fen.install_directory }, { 'Demo', 'D:/Four' })
end)

test('the card says that nothing is read from this PC for now', function()
    store_with()
    local rows = view('settings.battlenet-library').payload.rows
    same({ #rows, rows[5].value }, { 5, 'Por ahora PlayCaddy no puede leerlos' })
end)

finish_tests()
