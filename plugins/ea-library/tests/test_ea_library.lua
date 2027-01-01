test_store({
    plugin = 'ea-library', store = 'ea', name = 'EA', launcher = 'EA App', play = 'Jugar en EA App',
    id = 'OFFER:42', other = 'B', address = 'origin2://game/launch?offerIds=OFFER:42',
    file = { path = 'C:/Demo/__Installer/installerdata.xml', content = '<?xml version="1.0"?><game><offerId>OFFER:42</offerId>'
        .. '<gameTitle locale="en">Demo</gameTitle><installLocation>C:/Demo</installLocation></game>' },
    web = [[{"entitlements":[null,{"offerId":"OFFER:42","displayName":"Online","status":"ACTIVE"},{"offerId":"B","displayName":"Online"}]}]],
})

local function on_pc(name, content)
    store_with({ { path = 'D:/More/' .. name, content = content } })
    sync()
    return (proposed())
end

test('installer files: comments, half files, foreign tags and repeated ids', function()
    local found = on_pc('installerdata.xml', '\239\187\191<?xml version="1.0"?><game><!-- <offerId>wrong</offerId> --><offerId> O:1 </offerId>'
        .. '<gameTitle>First &amp; last</gameTitle><gameTitle locale="es"> </gameTitle></game>')
    same({ found['O:1'].name, found['O:1'].install_directory }, { 'First & last', 'D:/More' })
    for _, xml in ipairs({ '<a><offerId>A</offerId>', '<!DOCTYPE a><a><offerId>A</offerId></a>', 'junk<a><offerId>A</offerId></a>',
        '<a><offerId>A</offerId><offerId>B</offerId></a>', '<a x=<bad><offerId>A</offerId></a>', '<?xmlbad?><a><offerId>A</offerId></a>' }) do
        assert(not next(on_pc('installerdata.xml', xml)), xml)
    end
    found = on_pc('install.json', '{"offerID":"O:2","gameTitle":"More","installLocation":0}')
    same({ found['O:2'].name, found['O:2'].install_directory }, { 'More', 'D:/More' })
    assert(not next(on_pc('install.json', '{"contents":5}')))
end)

test('the file that EA leaves in each game says its offer and where it is', function()
    local function real(ids)
        store_with({ { path = 'D:\\EA Games\\Demo\\__Installer\\installerdata.xml', content = '<?xml version="1.0" encoding="utf-8"?><DiPManifest version="3.0"><contentIDs>'
            .. ids .. '</contentIDs><gameTitles><gameTitle locale="en_US">Demo</gameTitle></gameTitles></DiPManifest>' } })
        same(sync().ok, true, ids)
        return (proposed())
    end
    local game = real('<contentID>71470</contentID><contentID>Origin.OFR.50.0000001</contentID>')['Origin.OFR.50.0000001']
    same({ game.name, game.install_directory }, { 'Demo', 'D:\\EA Games\\Demo' })
    assert(not next(real('<contentID>71470</contentID>')), 'that number is not one of the library')
    for first, other in pairs({ ['DR:1'] = 'DR:2', ['OFB-EAST:109552299'] = 'Origin.OFR.50.0000002', ['Origin.OFR.50.0000003'] = 'DR:3' }) do
        local found = real('<contentID>71470</contentID><contentID>' .. first .. '</contentID><contentID>' .. other .. '</contentID>')
        assert(found[first] and not found[other], 'the first offer is the game, the others its editions')
    end
end)

test('an installer file of up to 256 KB is read', function()
    local function of_size(size)
        local start, rest = '<game><offerId>O:1</offerId><gameTitle>Large</gameTitle><!--', '--></game>'
        return on_pc('installerdata.xml', start .. (' '):rep(size - #start - #rest) .. rest)['O:1']
    end
    same(of_size(262144).name, 'Large')
    assert(not of_size(262145))
end)

-- The same text that the app is tested to write: core/app/plugin_files_tests.blood.
test('the games that the app tells, all in one file', function()
    store_with({ { path = 'installed.json', content = '[{"contentIDs":["71470","Origin.OFR.50.0000001","Origin.OFR.50.0000002"],"displayName":"Nova & Co","path":"D:\\\\Games\\\\Nova"},'
        .. '{"offerId":"OFB-EAST:42","contentIDs":[],"displayName":"Faro","installLocation":"E:\\\\Games\\\\Faro","path":"D:\\\\Games\\\\Faro"},'
        .. '{"contentIDs":["71471"],"displayName":"No offer","path":"D:\\\\Games\\\\Other"}]' } })
    same(sync().ok, true, 'one without an offer is no error')
    local found, count = proposed()
    same(count, 2)
    same({ found['Origin.OFR.50.0000001'].name, found['Origin.OFR.50.0000001'].install_directory }, { 'Nova & Co', 'D:\\Games\\Nova' })
    same({ found['OFB-EAST:42'].name, found['OFB-EAST:42'].install_directory }, { 'Faro', 'E:\\Games\\Faro' })
    store_with({ { path = 'installed.json', content = '{"offerId":"O:3","gameTitle":"Alone","installDir":"D:/Games/Alone"}' } })
    same(sync().ok, true)
    same({ proposed()['O:3'].name, proposed()['O:3'].install_directory }, { 'Alone', 'D:/Games/Alone' })
    for _, content in ipairs({ '5', '[5]', '[{"displayName":"No ids"}]', '<game/>' }) do
        store_with({ { path = 'installed.json', content = content } })
        fails(sync(), 'No se entendieron los archivos de EA App en este PC')
    end
    store_with({ { path = 'installed.json', content = '[]' } })
    same(sync().ok, true)
end)

test('a purchase that is not active is not a game of his', function()
    store_with({}, says([[{"entitlements":[{"offerId":"A","displayName":"A","status":"DISABLED"},{"productId":"B","displayName":"B"}]}]]))
    same(sync().ok, true)
    same(#sent, 0)
end)

test('unsafe folders stay out', function()
    for path, good in pairs({ ['\\\\server\\share'] = false, ['C:/a/../b'] = false, ['C:a'] = false, ['bad|dir'] = false, ['a:b'] = false,
        ['D:\\Juegos\\Demo'] = true, ['/opt/demo'] = false, ['Demo'] = false, ['D:Juegos'] = false }) do
        same(caddy.library.folder(path), good and path or nil, path)
    end
end)

finish_tests()
