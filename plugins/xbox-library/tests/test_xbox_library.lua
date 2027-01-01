-- The same text that the app is tested to write: core/app/plugin_files_tests.blood.
local HERE = { path = 'installed.json', content = '[{"family":"Studio.Nova_8wekyb3d8bbwe","title":"Nova & Co","path":"D:/XboxGames/Nova/Content"}]' }
local OTHER = 'Studio.Faro_0123456789abc'

local function history(rows)
    return says('{"titles":[' .. rows .. ']}')
end

test('the games on this PC are proposed by their package family, without an account', function()
    store_with({ HERE })
    same(press('xbox.sync').ok, true)
    local found, count = proposed()
    same(count, 1)
    same(found['Studio.Nova_8wekyb3d8bbwe'], { store_game_id = 'Studio.Nova_8wekyb3d8bbwe', name = 'Nova & Co', is_installed = true,
        install_directory = 'D:/XboxGames/Nova/Content' })
    same(kv.last.account, false)
end)

test('without games or files nothing is added and the button says why', function()
    store_with()
    same(sync().ok, true)
    same(#sent, 0)
    fails(press('xbox.sync'), 'No hay juegos de Xbox instalados en este PC')
    refused['fs.read'] = 'unsupported'
    fails(sync(), 'No se pudieron leer los archivos de Xbox')
    refused = {}
    for _, content in ipairs({ '?', '{}', '[{"family":"no family","title":"A","path":"D:/A"}]', '[5]' }) do
        store_with({ { path = 'installed.json', content = content } })
        fails(sync(), 'No se entendieron los archivos de Xbox en este PC')
        same(#sent, 0)
    end
    store_with({ { path = 'installed.json', content = '[{"family":"Studio.Nova_8wekyb3d8bbwe","title":"ms-resource:Name","path":"D:/A"}]' } })
    same(sync().ok, true)
    same(proposed()['Studio.Nova_8wekyb3d8bbwe'].name, nil, 'that is not a name')
end)

test('his history adds the games of PC, when he played and Game Pass, and never that they are installed', function()
    store_with({ HERE }, history([[null,
        {"type":"Game","name":"Nova Online","pfn":"studio.nova_8wekyb3d8bbwe","devices":["PC","XboxOne"],
         "titleHistory":{"lastTimePlayed":"2026-05-01T12:34:56.1234567Z"},"gamePass":{"isGamePass":true}},
        {"name":"Faro","pfn":"]] .. OTHER .. [[","titleHistory":{"lastTimePlayed":"2026-04-01T00:00:00Z"},"gamePass":{"isGamePass":false}},
        {"name":"Faro 2","pfn":"]] .. OTHER .. [[","titleHistory":{"lastTimePlayed":"2026-04-02T00:00:00Z"}},
        {"name":"Never","pfn":"Studio.Never_0123456789abc","titleHistory":{"lastTimePlayed":"0001-01-01T00:00:00Z"}},
        {"name":"Console","pfn":"Studio.Console_0123456789abc","devices":["XboxOne"]},
        {"name":"App","type":"Application","pfn":"Studio.App_0123456789abc"},
        {"name":"No family","pfn":"CONSOLE_1993685552"},
        {"name":" ","pfn":"Studio.Blank_0123456789abc"}]]))
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 3)
    local nova = found['Studio.Nova_8wekyb3d8bbwe']
    same({ nova.name, nova.is_installed, nova.last_activity, nova.more_features }, { 'Nova & Co', true, '2026-05-01T12:34:56Z', { 'Game Pass' } })
    same(found[OTHER], { store_game_id = OTHER, name = 'Faro', last_activity = '2026-04-02T00:00:00Z' })
    same(found['Studio.Never_0123456789abc'], { store_game_id = 'Studio.Never_0123456789abc', name = 'Never' })
    same(kv.last.account, true)
end)

test('when Xbox refuses the larger answer it is asked for the plain one, and a failure keeps what is here', function()
    local asked_for = {}
    store_with({ HERE }, function(url)
        asked_for[#asked_for + 1] = url
        if url:find('gamepass', 1, true) then return '', 400 end
        return '{"titles":[{"name":"Faro","pfn":"' .. OTHER .. '"}]}'
    end)
    same(sync().ok, true)
    same(#asked_for, 2)
    same(asked_for[2], 'https://titlehub.xboxlive.com/users/me/titles/titlehistory/decoration/detail')
    assert(proposed()[OTHER])
    for _, body in ipairs({ '<html>', '{}', '[]', '{"titles":{}}' }) do
        store_with({ HERE }, says(body))
        fails(sync(), 'Xbox no dio la lista de tus juegos, inténtalo más tarde')
        assert(proposed()['Studio.Nova_8wekyb3d8bbwe'])
        same(kv.last, nil)
    end
end)

test('it shows its store on its games and how many there are, and leaves opening them to the app', function()
    store_with()
    on_copy('xbox-library', OTHER, true)
    same(view('game.badges').payload.badges, { { label = 'Xbox', tone = 'muted' } })
    assert(not view('game.context_actions'))
    fails(press('xbox.play'), 'Xbox no conoce esa acción')
    on_copy()
    assert(not view('game.badges'))
    games({ { id = 1, store = 'xbox', is_installed = true }, { id = 2, store = 'xbox' }, { id = 3, store = 'steam' } }, 2)
    kv.last = { account = true, at = '2026-12-28T10:00:00Z' }
    local rows = {}
    for _, line in ipairs(view('settings.xbox-library').payload.rows) do rows[line.label] = line.value end
    same(rows, { ['Cuenta de Xbox'] = 'Conectada', ['Última actualización'] = '28/12/2026',
        ['Juegos en tu biblioteca, con los ocultos'] = '2', ['De ellos, instalados en este PC'] = '1' })
end)

finish_tests()
