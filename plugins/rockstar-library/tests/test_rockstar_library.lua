local TITLES_JSON = {
    path = 'C:/ProgramData/Rockstar Games/Launcher/titles.dat',
    content = [[{
        "titles": [
            {
                "titleName": "gta5",
                "friendlyName": "Grand Theft Auto V",
                "installFolder": "D:/Games/Rockstar/Grand Theft Auto V",
                "launchExe": "PlayGTAV.exe",
                "installSize": 115000000000,
                "installed": true
            },
            {
                "titleName": "rdr2",
                "installFolder": "D:/Games/Rockstar/Red Dead Redemption 2",
                "installed": true
            },
            {
                "titleName": "bully",
                "installFolder": "D:/Games/Rockstar/Bully",
                "installed": false
            }
        ]
    }]],
}

local LAUNCHER_CFG = {
    path = 'C:/ProgramData/Rockstar Games/Launcher/launcher_config.json',
    content = [[{
        "launcherExe": "C:/Program Files/Rockstar Games/Launcher/Launcher.exe"
    }]],
}

test('parses JSON titles.dat and launcher_config.json, backfilling launcher actions and skipping uninstalled titles', function()
    store_with({ TITLES_JSON, LAUNCHER_CFG })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)

    local gta = found.gta5
    same({ gta.name, gta.is_installed, gta.install_directory, gta.install_size },
        { 'Grand Theft Auto V', true, 'D:/Games/Rockstar/Grand Theft Auto V', 115000000000 })
    same(gta.actions, { {
        name = 'Jugar',
        action_type = 'file',
        path = 'D:/Games/Rockstar/Grand Theft Auto V/PlayGTAV.exe',
        working_dir = 'D:/Games/Rockstar/Grand Theft Auto V',
        is_play_action = true,
    } })

    local rdr = found.rdr2
    -- Friendly name falls back to known catalog; launcher action backfilled from launcher_config.json.
    same({ rdr.name, rdr.install_directory }, { 'Red Dead Redemption 2', 'D:/Games/Rockstar/Red Dead Redemption 2' })
    same(rdr.actions, { {
        name = 'Jugar en Rockstar Games',
        action_type = 'file',
        path = 'C:/Program Files/Rockstar Games/Launcher/Launcher.exe',
        arguments = '-minmodeApp=rdr2',
        working_dir = 'C:/Program Files/Rockstar Games/Launcher',
        is_play_action = true,
    } })
    same(found.bully, nil)
end)

test('parses section-style text titles.dat and deduplicates case-variant title ids', function()
    store_with({
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/titles.dat',
            content = [[
[launcher]
launcherExe=C:/Program Files/Rockstar Games/Launcher/Launcher.exe

[GTA5]
installFolder=E:/Rockstar/GTAV
launchExe=PlayGTAV.exe
installSize=112000000000

[mp3]
friendlyName=Max Payne 3
installFolder=E:/Rockstar/MaxPayne3
launchExe=MaxPayne3.exe
]],
        },
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/gta5.json',
            content = [[{"titleName":"gta5","friendlyName":"Grand Theft Auto V","installFolder":"E:/Rockstar/GTAV"}]],
        },
    })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    same(found.gta5.name, 'Grand Theft Auto V')
    same(found.gta5.actions[1].path, 'E:/Rockstar/GTAV/PlayGTAV.exe')
    same(found.mp3.name, 'Max Payne 3')
    same(found.mp3.actions[1].path, 'E:/Rockstar/MaxPayne3/MaxPayne3.exe')
end)

test('rejects malformed input and blocks path traversal executables', function()
    store_with({ { path = 'C:/ProgramData/Rockstar Games/Launcher/titles.dat', content = '???broken???' } })
    fails(sync(), 'No se entendieron los archivos de Rockstar Games Launcher en este PC')
    same(#sent, 0)

    store_with({ {
        path = 'C:/ProgramData/Rockstar Games/Launcher/bad.json',
        content = [[{"titleName":"lanoire","installFolder":"D:/Games/LANoire","launchExe":"../../evil.exe"}]],
    } })
    same(sync().ok, true)
    local found = proposed()
    same(found.lanoire.name, 'L.A. Noire')
    same(found.lanoire.actions, nil)
end)

test('rejects external absolute/UNC launchExe, lookalike evillauncher.exe, and skips unrelated JSON', function()
    store_with({
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/launcher_config.json',
            content = [[{"launcherExe":"C:/Program Files/Rockstar Games/Launcher/evillauncher.exe"}]],
        },
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/socialclub_prefs.json',
            content = [[{"language":"en","autoSignIn":true}]],
        },
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/titles.dat',
            content = [[{
                "titles": [
                    {"titleName":"gta5","installFolder":"D:/Games/Rockstar/GTAV","launchExe":"C:/Windows/System32/rundll32.exe","installed":true},
                    {"titleName":"rdr2","installFolder":"D:/Games/Rockstar/RDR2","launchExe":"\\\\server\\share\\evil.exe","installed":true},
                    {"titleName":"mp3","installFolder":"D:/Games/Rockstar/MP3","launchExe":"d:/games/rockstar/mp3/MaxPayne3.exe","installed":true}
                ]
            }]],
        },
    })
    -- Rejects evillauncher.exe in launcher_config.json (returns false -> partial warning if invalid known config),
    -- so test separately: first verify standalone evil launcher_config.json fails cleanly.
    fails(sync(), 'Puede faltar algún juego: no se pudieron leer todos los archivos de Rockstar Games Launcher')

    -- Now verify with valid games + unrelated JSON + external/UNC/inside launchExe + evil launcher in titles.dat.
    store_with({
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/socialclub_prefs.json',
            content = [[{"language":"en","autoSignIn":true}]],
        },
        {
            path = 'C:/ProgramData/Rockstar Games/Launcher/titles.dat',
            content = [[{
                "launcherExe": "C:/Program Files/Rockstar Games/Launcher/evillauncher.exe",
                "titles": [
                    {"titleName":"gta5","installFolder":"D:/Games/Rockstar/GTAV","launchExe":"C:/Windows/System32/rundll32.exe","installed":true},
                    {"titleName":"rdr2","installFolder":"D:/Games/Rockstar/RDR2","launchExe":"\\\\server\\share\\evil.exe","installed":true},
                    {"titleName":"mp3","installFolder":"D:/Games/Rockstar/MP3","launchExe":"d:/games/rockstar/mp3/MaxPayne3.exe","installed":true}
                ]
            }]],
        },
    })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 3)
    same(found.gta5.actions, nil)
    same(found.rdr2.actions, nil)
    same(found.mp3.actions[1].path, 'd:/games/rockstar/mp3/MaxPayne3.exe')
end)

test('context action, badge and rockstar.play work cleanly', function()
    store_with()
    on_copy('rockstar-library', 'gta5', true)
    same(view('game.badges').payload.badges, { { label = 'Rockstar Games', tone = 'muted' } })
    same(view('game.context_actions').payload.actions, { { id = 'rockstar.play', label = 'Jugar en Rockstar Games' } })
    same(press('rockstar.play').ok, true)
    same(sent.launched.game_id, 7)

    on_copy('rockstar-library', 'gta5', false)
    same(view('game.context_actions'), nil)
    fails(press('rockstar.play'), 'Este juego no está instalado en este PC')
end)

finish_tests()
