test_store({
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    id = 'Pro', other = 'D3', address = 'battlenet://Pro',
    file = { path = 'installed.json', content = '[{"id":"prometheus","name":"Demo","path":"C:/Demo"}]' },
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

-- The same text that the app is tested to write: core/app/plugin_files_tests.blood.
test('what Battle.net installs gets the code that opens it', function()
    store_with({ { path = 'installed.json', content = '[{"id":"fenris","name":"","path":"D:\\\\Games\\\\Diablo IV"},{"id":"wow","name":"World of Warcraft","path":"D:\\\\Games\\\\WoW"}]' } })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    same(found.Fen, { store_game_id = 'Fen', name = 'Diablo IV', is_installed = true, install_directory = 'D:\\Games\\Diablo IV' })
    same(found.WoW.install_directory, 'D:\\Games\\WoW')
    local function code(uid)
        store_with({ { path = 'installed.json', content = json_encode(caddy.list({ { id = uid, name = '', path = 'D:/Games/One' } })) } })
        same(sync().ok, true, uid)
        local found = proposed()
        return (next(found))
    end
    local codes = { wow_classic = 'WoW_classic', s2_engb = 'S2', S1_enUS = 'S1', hs_beta = 'WTCG', heroes = 'Hero', osi = 'OSI', pinta = 'PNTA' }
    for uid, expected in pairs(codes) do same(code(uid), expected, uid) end
    for _, uid in ipairs({ 'wow_beta', 'prometheus_test', 'heroes_ptr', 'unknown', '' }) do same(code(uid), nil, uid) end
end)

test('a game on this PC and in his account is one', function()
    store_with({ { path = 'installed.json', content = '[{"id":"wow","name":"","path":"D:/Games/WoW"}]' } },
        says('{"gameAccounts":[{"titleId":5730135,"localizedGameName":"World of Warcraft®"},{"titleId":17459}]}'))
    same(sync().ok, true)
    local found, count = proposed()
    same({ count, found.WoW.is_installed, found.D3.is_installed }, { 2, true })
end)

finish_tests()
