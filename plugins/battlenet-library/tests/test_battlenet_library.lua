test_store({
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    id = 'Pro', other = 'D3', address = 'battlenet://Pro',
    web = [[{"gameAccounts":[null,{"titleId":5272175,"localizedGameName":"Online"},{"titleId":17459,"localizedGameName":"Online"}]}]],
})

test('a code that Battle.net cannot open is neither added nor offered', function()
    store_with({}, says('{"gameAccounts":[{"titleId":9999999,"productCode":"PRO","localizedGameName":"Beta"}]}'))
    same(sync().ok, true)
    same(#sent, 0)
    on_copy('battlenet-library', 'PRO', true)
    assert(view('game.context_actions'))
    on_copy('battlenet-library', 'unknown', true)
    assert(not view('game.context_actions') and view('game.badges'))
end)

test('games-and-subs keeps one product across accounts and no account data', function()
    local endpoint
    store_with({}, function(url)
        endpoint = url
        return [[{"gameAccounts":[
            {"titleId":5730135,"localizedGameName":"World of Warcraft","gameAccountName":"private-1",
             "gameAccountUniqueId":{"gameAccountId":123456},"gameAccountStatus":"ACTIVE","regionalGameFranchiseIconFilename":"wow"},
            {"titleId":5730135,"gameAccountName":"private-2","cdKeys":["private-key"]},
            {"titleId":5198665},{"titleId":4613486},{"titleId":22323},{"titleId":1464615513},
            {"titleId":1096108883,"localizedGameName":"Call of Duty: Modern Warfare III"}]}]]
    end)
    same(sync().ok, true)
    same(endpoint, 'https://account.battle.net/api/games-and-subs')
    local found, count = proposed()
    same(count, 6)
    same(found.WoW, { store_game_id = 'WoW', name = 'World of Warcraft' })
    same({ found.OSI.name, found.Fen.name, found.W3.name }, { 'Diablo II: Resurrected', 'Diablo IV', 'Warcraft III: Reforged' })
    assert(found.WLBY and found.PNTA and not found.AUKS)
    local saved = json_encode(kv) .. json_encode(sent)
    assert(not saved:find('private') and not saved:find('123456'))
    on_copy('battlenet-library', 'WLBY', true)
    same(press('battlenet.play').ok, true)
    same(sent.launched.path, 'battlenet://WLBY')
end)

test('only a gameAccounts array can be an empty library', function()
    for _, body in ipairs({ '<html>Sign in</html>', '{}', '[]', '{"games":[]}', '{"gameAccounts":{}}', '{"authenticated":false}' }) do
        store_with({}, says(body))
        fails(sync(), 'Battle.net no dio la lista de tus juegos, inténtalo más tarde')
        same(kv.last, nil)
        same(#sent, 0)
    end
    store_with({}, says('{"gameAccounts":[]}'))
    same(sync().proposed, 0)
end)

finish_tests()
