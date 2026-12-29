local RECEIPT = {
    path = 'D:/Games/itch/celeste-classic/.itch/receipt.json',
    content = [[{
        "game": {
            "id": 123456,
            "title": "Celeste Classic",
            "classification": "game"
        },
        "files": ["UnityCrashHandler64.exe", "Celeste.exe", "data/levels.dat"],
        "verdict": {
            "totalSize": 45000000,
            "candidates": [
                { "path": "UnityCrashHandler64.exe", "flavor": "windows", "depth": 1, "size": 500000 },
                { "path": "bin/helper.exe", "flavor": "windows", "depth": 2, "size": 100000 },
                { "path": "Celeste.exe", "flavor": "windows", "depth": 1, "size": 12000000 }
            ]
        }
    }]],
}

local CAVES_EXPORT = {
    path = 'C:/ProgramData/itch/caves.json',
    content = [[{
        "caves": [
            {
                "id": "cave-1",
                "game": { "id": 123456, "title": "Celeste Classic", "classification": "game" },
                "installInfo": {
                    "installFolder": "D:/Games/itch/celeste-classic",
                    "installedSize": 45000000
                }
            },
            {
                "id": "cave-2",
                "game": { "id": 654321, "title": "A Short Hike", "classification": "game" },
                "installInfo": {
                    "installFolder": "D:/Games/itch/a-short-hike",
                    "installedSize": 250000000,
                    "verdict": {
                        "candidates": [
                            { "path": "AShortHike.exe", "flavor": "windows", "depth": 1, "size": 24000000 }
                        ]
                    }
                }
            },
            {
                "id": "cave-tool",
                "game": { "id": 777777, "title": "Pixel Editor", "classification": "tool" },
                "installInfo": {
                    "installFolder": "D:/Games/itch/pixel-editor"
                }
            }
        ]
    }]],
}

test('parses .itch/receipt.json and butler caves export, skips tools and deduplicates by numeric game id', function()
    store_with({ RECEIPT, CAVES_EXPORT })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)

    local celeste = found['123456']
    same({ celeste.name, celeste.is_installed, celeste.install_directory, celeste.install_size },
        { 'Celeste Classic', true, 'D:/Games/itch/celeste-classic', 45000000 })
    same(celeste.actions, { {
        name = 'Jugar',
        action_type = 'file',
        path = 'D:/Games/itch/celeste-classic/Celeste.exe',
        working_dir = 'D:/Games/itch/celeste-classic',
        is_play_action = true,
    } })

    local hike = found['654321']
    same({ hike.name, hike.install_directory, hike.install_size },
        { 'A Short Hike', 'D:/Games/itch/a-short-hike', 250000000 })
    same(hike.actions[1].path, 'D:/Games/itch/a-short-hike/AShortHike.exe')

    same(found['777777'], nil)
end)

test('falls back to sole top-level exe in receipt files when verdict is absent', function()
    store_with({ {
        path = 'E:/Itch/Micro/.itch/receipt.json',
        content = [[{
            "game": { "id": 42, "title": "Micro Game" },
            "files": ["unins000.exe", "MicroGame.exe", "readme.txt"]
        }]],
    } })
    same(sync().ok, true)
    local g = proposed()['42']
    same({ g.name, g.install_directory }, { 'Micro Game', 'E:/Itch/Micro' })
    same(g.actions[1].path, 'E:/Itch/Micro/MicroGame.exe')
end)

test('rejects malformed receipts and traversal candidate paths', function()
    store_with({ { path = 'D:/Games/itch/bad/.itch/receipt.json', content = '{bad json' } })
    fails(sync(), 'No se entendieron los archivos de la app de itch.io en este PC')
    same(#sent, 0)

    store_with({ {
        path = 'D:/Games/itch/evil/.itch/receipt.json',
        content = [[{
            "game": { "id": 99, "title": "Sneaky" },
            "verdict": {
                "candidates": [
                    { "path": "../../Windows/notepad.exe", "flavor": "windows", "depth": 1 }
                ]
            }
        }]],
    } })
    same(sync().ok, true)
    local g = proposed()['99']
    same(g.name, 'Sneaky')
    same(g.actions, nil)
end)

test('rejects absolute external, UNC and drive-relative executables and skips unrelated JSON', function()
    store_with({
        { path = 'C:/ProgramData/itch/preferences.json', content = '{"lang":"en","closeToTray":true}' },
        {
            path = 'D:/Games/itch/ext/.itch/receipt.json',
            content = [[{"game":{"id":101,"title":"Ext Abs"},"executable":"C:/Windows/System32/rundll32.exe"}]],
        },
        {
            path = 'D:/Games/itch/unc/.itch/receipt.json',
            content = [[{"game":{"id":102,"title":"Unc Path"},"executable":"\\\\server\\share\\evil.exe"}]],
        },
        {
            path = 'D:/Games/itch/cand/.itch/receipt.json',
            content = [[{"game":{"id":103,"title":"Ext Cand"},"verdict":{"candidates":[{"path":"C:/Windows/System32/rundll32.exe","flavor":"windows","depth":1}]}}]],
        },
        {
            path = 'D:/Games/itch/inside/.itch/receipt.json',
            content = [[{"game":{"id":104,"title":"Inside Abs"},"executable":"d:/games/itch/inside/bin/Play.exe"}]],
        },
    })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 4)
    same(found['101'].actions, nil)
    same(found['102'].actions, nil)
    same(found['103'].actions, nil)
    same(found['104'].actions[1].path, 'd:/games/itch/inside/bin/Play.exe')
end)

test('context action, badge and itch.play work for installed games only', function()
    store_with()
    on_copy('itch-library', '123456', true)
    same(view('game.badges').payload.badges, { { label = 'itch.io', tone = 'muted' } })
    same(view('game.context_actions').payload.actions, { { id = 'itch.play', label = 'Jugar desde itch.io' } })
    same(press('itch.play').ok, true)
    same(sent.launched.game_id, 7)

    on_copy('itch-library', '123456', false)
    same(view('game.context_actions'), nil)
    fails(press('itch.play'), 'Este juego no está instalado en este PC')
end)

finish_tests()
