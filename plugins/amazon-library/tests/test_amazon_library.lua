local FUEL = {
    path = 'D:/Games/Amazon/Nova/Fuel.json',
    content = [[{
        "SchemaVersion": "1.0",
        "ProductId": "amzn1.adg.product.11111111-2222-3333-4444-555555555555",
        "ProductTitle": "Nova Drift",
        "Main": {
            "Command": "Bin/NovaDrift.exe",
            "Args": ["-fullscreen", "--profile", "Main Save"],
            "WorkingSubdirOverride": "Bin"
        }
    }]],
}

local NILE = {
    path = 'C:/ProgramData/nile/installed.json',
    content = [[
    [
        {
            "id": "amzn1.adg.product.11111111-2222-3333-4444-555555555555",
            "title": "Nova Drift",
            "path": "D:/Games/Amazon/Nova",
            "size": 734003200
        },
        {
            "id": "amzn1.adg.product.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            "title": "Control Ultimate Edition",
            "path": "D:\\Games\\Amazon\\Control",
            "size": 45000000000
        }
    ]
    ]],
}

test('parses Fuel.json and nile installed.json, deduplicating by canonical ProductId and preferring direct exe', function()
    store_with({ NILE, FUEL })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)

    local nova = found['amzn1.adg.product.11111111-2222-3333-4444-555555555555']
    same({ nova.name, nova.is_installed, nova.install_directory, nova.install_size },
        { 'Nova Drift', true, 'D:/Games/Amazon/Nova', 734003200 })
    same(nova.actions, { {
        name = 'Jugar',
        action_type = 'file',
        path = 'D:/Games/Amazon/Nova/Bin/NovaDrift.exe',
        working_dir = 'D:/Games/Amazon/Nova/Bin',
        arguments = '-fullscreen --profile "Main Save"',
        is_play_action = true,
    } })

    local control = found['amzn1.adg.product.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee']
    same({ control.name, control.is_installed, control.install_directory, control.install_size },
        { 'Control Ultimate Edition', true, 'D:\\Games\\Amazon\\Control', 45000000000 })
    same(control.actions, { {
        name = 'Jugar en Amazon Games',
        action_type = 'url',
        path = 'amazon-games://play/amzn1.adg.product.aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
        is_play_action = true,
    } })
end)

test('preserves direct Fuel.json action even when Fuel.json is read before installed.json', function()
    store_with({ FUEL, NILE })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    local nova = found['amzn1.adg.product.11111111-2222-3333-4444-555555555555']
    same(nova.install_size, 734003200)
    same(nova.actions[1].action_type, 'file')
    same(nova.actions[1].path, 'D:/Games/Amazon/Nova/Bin/NovaDrift.exe')
end)

test('parses wrapped GameInstallInfo manifests and ignores uninstalled entries', function()
    store_with({ {
        path = 'C:/ProgramData/Amazon/GameInstallInfo.json',
        content = [[{
            "GameInstallInfo": [
                {"Id": "amzn1.adg.product.999", "ProductTitle": "Installed Game", "InstallDirectory": "E:/Amazon/Game", "Installed": true, "InstallSize": 1024},
                {"Id": "amzn1.adg.product.888", "ProductTitle": "Removed Game", "InstallDirectory": "E:/Amazon/Old", "Installed": false}
            ]
        }]],
    } })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 1)
    same(found['amzn1.adg.product.999'].name, 'Installed Game')
    same(found['amzn1.adg.product.888'], nil)
end)

-- What the app tells of an Amazon Games that is installed and has no games, or not even its table yet.
test('no games in the database of Amazon Games is no error', function()
    store_with({ { path = 'installed.json', content = '[]' } })
    same(sync().ok, true)
    same(#sent, 0)
    fails(press('amazon.sync'), 'No hay juegos de Amazon Games instalados en este PC')
end)

test('rejects malformed JSON, traversal commands and unsafe directories', function()
    store_with({ { path = 'D:/Games/Amazon/Bad/Fuel.json', content = '{not json' } })
    fails(sync(), 'No se entendieron los archivos de Amazon Games en este PC')
    same(#sent, 0)

    store_with({ {
        path = 'D:/Games/Amazon/Evil/Fuel.json',
        content = [[{
            "ProductId": "amzn1.adg.product.safe",
            "ProductTitle": "Traversal Test",
            "Main": { "Command": "..\\..\\Windows\\System32\\cmd.exe" }
        }]],
    } })
    same(sync().ok, true)
    local game = proposed()['amzn1.adg.product.safe']
    -- Traversal executable is rejected; falls back safely to store URI.
    same(game.actions[1].action_type, 'url')
    same(game.actions[1].path, 'amazon-games://play/amzn1.adg.product.safe')

    store_with({ {
        path = 'C:/ProgramData/nile/installed.json',
        content = [[{"id":"bad id with spaces","path":"D:/Games/X"}]],
    } })
    fails(sync(), 'No se entendieron los archivos de Amazon Games en este PC')
end)

test('rejects absolute external, UNC, drive-relative, batch and shell-metachar commands and skips unrelated JSON', function()
    local cases = {
        { id = 'amzn1.adg.product.ext', cmd = 'C:/Windows/System32/rundll32.exe' },
        { id = 'amzn1.adg.product.unc', cmd = '\\\\server\\share\\evil.exe' },
        { id = 'amzn1.adg.product.drv', cmd = 'D:relative.exe' },
        { id = 'amzn1.adg.product.bat', cmd = 'Bin/Launch.bat' },
        { id = 'amzn1.adg.product.cmd', cmd = 'Run.CMD' },
        { id = 'amzn1.adg.product.semi', cmd = 'Game.exe; calc.exe' },
        { id = 'amzn1.adg.product.amp', cmd = 'Game.exe & whoami' },
        { id = 'amzn1.adg.product.pipe', cmd = 'Game.exe | findstr x' },
    }
    local files = {
        { path = 'C:/ProgramData/Amazon/user_settings.json', content = '{"theme":"dark","telemetry":false}' },
        {
            path = 'D:/Games/Amazon/InsideAbs/Fuel.json',
            content = [[{"ProductId":"amzn1.adg.product.inside","ProductTitle":"Inside Abs","Main":{"Command":"d:\\games\\amazon\\insideabs\\Bin\\Game.exe"}}]],
        },
    }
    for _, c in ipairs(cases) do
        files[#files + 1] = {
            path = 'D:/Games/Amazon/' .. c.id .. '/Fuel.json',
            content = '{"ProductId":"' .. c.id .. '","ProductTitle":"Test","Main":{"Command":"' .. c.cmd:gsub('\\', '\\\\') .. '"}}',
        }
    end
    store_with(files)
    same(sync().ok, true)
    local found = proposed()
    for _, c in ipairs(cases) do
        same(found[c.id].actions[1].action_type, 'url')
        same(found[c.id].actions[1].path, 'amazon-games://play/' .. c.id)
    end
    same(found['amzn1.adg.product.inside'].actions[1].action_type, 'file')
    same(found['amzn1.adg.product.inside'].actions[1].path, 'd:\\games\\amazon\\insideabs\\Bin\\Game.exe')
end)

test('context action, badge, settings and amazon.play launch URI work', function()
    store_with()
    on_copy('amazon-library', 'amzn1.adg.product.111', true)
    same(view('game.badges').payload.badges, { { label = 'Amazon Games', tone = 'muted' } })
    same(view('game.context_actions').payload.actions, { { id = 'amazon.play', label = 'Jugar en Amazon Games' } })
    same(press('amazon.play').ok, true)
    same({ sent.launched.action_type, sent.launched.path, sent.launched.game_id },
        { 'url', 'amazon-games://play/amzn1.adg.product.111', 7 })

    on_copy('amazon-library', 'amzn1.adg.product.111', false)
    same(view('game.context_actions'), nil)
    fails(press('amazon.play'), 'Este juego no está instalado en este PC')

    games({ { id = 1, store = 'amazon', is_installed = true }, { id = 2, store = 'amazon' }, { id = 3, store = 'steam', is_installed = true } }, 2)
    kv.last = { account = false, at = '2026-12-28T10:00:00Z' }
    local rows = {}
    for _, r in ipairs(view('settings.amazon-library').payload.rows) do rows[r.label] = r.value end
    same(rows['Juegos en tu biblioteca, con los ocultos'], '2')
    same(rows['De ellos, instalados en este PC'], '1')
end)

finish_tests()
