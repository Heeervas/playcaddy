test_store({
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    id = 'Pro', other = 'D3', address = 'battlenet://Pro',
    web = [[{"games":[null,{"productCode":"PRO","name":"Online"},{"productCode":"d3","name":"Online"}]}]],
})

test('a code that Battle.net cannot open is neither added nor offered', function()
    store_with({}, says('{"products":[{"productCode":"unknown_beta","name":"Beta"}]}'))
    same(sync().ok, true)
    same(#sent, 0)
    on_copy('battlenet-library', 'PRO', true)
    assert(view('game.context_actions'))
    on_copy('battlenet-library', 'unknown', true)
    assert(not view('game.context_actions') and view('game.badges'))
end)

finish_tests()
