local BEAT_SABER_FULL = {
    path = 'D:/Oculus/Manifests/beat-games-beat-saber.json',
    content = [[{
        "canonicalName": "beat-games-beat-saber",
        "displayName": "Beat Saber",
        "appId": "1304877726278670",
        "isCore": false,
        "packageType": "APP",
        "launchFile": "Beat Saber.exe",
        "launchParameters": "-vrmode oculus",
        "files": {
            "Beat Saber.exe": ["aaa111", 1, 655360],
            "Beat Saber_Data/level0": ["bbb222", 1, 4000000]
        }
    }]],
}

local BEAT_SABER_MINI = {
    path = 'D:/Oculus/Manifests/beat-games-beat-saber.json.mini',
    content = [[{
        "canonicalName": "beat-games-beat-saber",
        "displayName": "Beat Saber",
        "appId": "1304877726278670",
        "isCore": false,
        "packageType": "APP",
        "launchFile": "Beat Saber.exe"
    }]],
}

local LONE_ECHO = {
    path = 'D:\\Oculus\\Manifests\\ready-at-dawn-lone-echo.json',
    content = [[{
        "canonicalName": "ready-at-dawn-lone-echo",
        "displayName": "Lone Echo",
        "packageType": "APP",
        "launchFile": "bin\\win10\\loneecho.exe",
        "installDirectory": "D:\\Oculus\\Software\\ready-at-dawn-lone-echo",
        "installSize": 18000000000
    }]],
}

local CORE_PKG = {
    path = 'D:/Oculus/Manifests/oculus-dash.json',
    content = [[{"canonicalName":"oculus-dash","displayName":"Oculus Dash","isCore":true,"packageType":"APP","launchFile":"Dash.exe"}]],
}

local ASSETS_PKG = {
    path = 'D:/Oculus/Manifests/beat-games-beat-saber_assets.json',
    content = [[{"canonicalName":"beat-games-beat-saber_assets","displayName":"Beat Saber Assets","packageType":"ASSET_BUNDLE"}]],
}

test('parses Oculus Manifests/*.json, sums file sizes, infers Software dir and skips core/assets', function()
    store_with({ BEAT_SABER_MINI, BEAT_SABER_FULL, LONE_ECHO, CORE_PKG, ASSETS_PKG })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)

    local bs = found['beat-games-beat-saber']
    same({ bs.name, bs.is_installed, bs.install_directory, bs.install_size, bs.product_id },
        { 'Beat Saber', true, 'D:/Oculus/Software/beat-games-beat-saber', 4655360, '1304877726278670' })
    same(bs.actions, { {
        name = 'Jugar en VR',
        action_type = 'file',
        path = 'D:/Oculus/Software/beat-games-beat-saber/Beat Saber.exe',
        arguments = '-vrmode oculus',
        working_dir = 'D:/Oculus/Software/beat-games-beat-saber',
        is_play_action = true,
    } })

    local le = found['ready-at-dawn-lone-echo']
    same({ le.name, le.install_directory, le.install_size },
        { 'Lone Echo', 'D:\\Oculus\\Software\\ready-at-dawn-lone-echo', 18000000000 })
    same(le.actions[1].path, 'D:\\Oculus\\Software\\ready-at-dawn-lone-echo\\bin\\win10\\loneecho.exe')
    same(le.actions[1].working_dir, 'D:\\Oculus\\Software\\ready-at-dawn-lone-echo\\bin\\win10')

    same(found['oculus-dash'], nil)
    same(found['beat-games-beat-saber_assets'], nil)
end)

test('rejects malformed manifests and traversal launchFile paths', function()
    store_with({ { path = 'D:/Oculus/Manifests/broken.json', content = '{bad' } })
    fails(sync(), 'No se entendieron los archivos de Meta Quest Link en este PC')
    same(#sent, 0)

    store_with({ {
        path = 'D:/Oculus/Manifests/evil-app.json',
        content = [[{"canonicalName":"evil-app","displayName":"Evil VR","launchFile":"../../Windows/cmd.exe"}]],
    } })
    same(sync().ok, true)
    local app = proposed()['evil-app']
    same(app.name, 'Evil VR')
    same(app.actions, nil)
end)

test('rejects absolute external/UNC launchFile and synthesizes readable title when displayName is missing', function()
    store_with({
        {
            path = 'D:/Oculus/Manifests/superhot-team-superhot-vr.json.mini',
            content = [[{"canonicalName":"superhot-team-superhot-vr","packageType":"APP","launchFile":"C:/Windows/System32/rundll32.exe"}]],
        },
        {
            path = 'D:/Oculus/Manifests/unc-vr-app.json',
            content = [[{"canonicalName":"unc-vr-app","packageType":"APP","launchFile":"\\\\server\\share\\evil.exe"}]],
        },
        {
            path = 'D:/Oculus/Manifests/beat-games-beat-saber.json.mini',
            content = [[{"canonicalName":"beat-games-beat-saber","packageType":"APP","launchFile":"D:/Oculus/Software/beat-games-beat-saber/Beat Saber.exe"}]],
        },
        BEAT_SABER_FULL,
    })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 3)

    local sh = found['superhot-team-superhot-vr']
    same(sh.name, 'Superhot Team Superhot VR')
    same(sh.actions, nil)

    local unc = found['unc-vr-app']
    same(unc.name, 'Unc VR App')
    same(unc.actions, nil)

    -- Explicit displayName from full .json upgrades synthesized name from .json.mini.
    local bs = found['beat-games-beat-saber']
    same(bs.name, 'Beat Saber')
    same(bs.actions[1].path, 'D:/Oculus/Software/beat-games-beat-saber/Beat Saber.exe')
end)

test('context action, badge, settings and oculus.play work for installed VR games', function()
    store_with()
    on_copy('oculus-library', 'beat-games-beat-saber', true)
    same(view('game.badges').payload.badges, { { label = 'Oculus', tone = 'muted' } })
    same(view('game.context_actions').payload.actions, { { id = 'oculus.play', label = 'Jugar en VR' } })
    same(press('oculus.play').ok, true)
    same(sent.launched.game_id, 7)

    on_copy('oculus-library', 'beat-games-beat-saber', false)
    same(view('game.context_actions'), nil)
    fails(press('oculus.play'), 'Este juego no está instalado en este PC')

    games({ { id = 1, store = 'oculus', is_installed = true }, { id = 2, store = 'oculus' } }, 2)
    kv.last = { account = false, at = '2026-12-28T10:00:00Z' }
    local rows = {}
    for _, r in ipairs(view('settings.oculus-library').payload.rows) do rows[r.label] = r.value end
    same(rows['Juegos en tu biblioteca, con los ocultos'], '2')
    same(rows['De ellos, instalados en este PC'], '1')
end)

finish_tests()
