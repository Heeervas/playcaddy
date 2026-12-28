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
    assert(not next(real('<contentID>DR:1</contentID><contentID>DR:2</contentID>')), 'it is not clear which is his')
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
