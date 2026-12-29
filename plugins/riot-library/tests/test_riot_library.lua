local INSTALLS = {
    path = 'C:/ProgramData/Riot Games/RiotClientInstalls.json',
    content = [[{
        "associated_client": {
            "C:/Riot Games/VALORANT/live/": "C:/Riot Games/Riot Client/RiotClientServices.exe",
            "C:/Riot Games/League of Legends/": "C:/Riot Games/Riot Client/RiotClientServices.exe",
            "C:/Riot Games/Riot Client/": "C:/Riot Games/Riot Client/RiotClientServices.exe"
        },
        "rc_default": "C:/Riot Games/Riot Client/RiotClientServices.exe",
        "rc_live": "C:/Riot Games/Riot Client/RiotClientServices.exe"
    }]],
}

local VALORANT_YAML = {
    path = 'C:/ProgramData/Riot Games/Metadata/valorant.live/valorant.live.product_settings.yaml',
    content = [[
# Riot product settings
product_install_full_path: "C:/Riot Games/VALORANT/live"
product_install_root: "C:/Riot Games"
]],
}

local LOL_YAML = {
    path = 'C:/ProgramData/Riot Games/Metadata/league_of_legends.live/league_of_legends.live.product_install_settings.yaml',
    content = [[
product_id: "league_of_legends"
patchline: "live"
product_install_full_path: "C:/Riot Games/League of Legends"
product_install_root: "C:/Riot Games"
]],
}

local TWOXKO_YAML = {
    path = 'C:/ProgramData/Riot Games/Metadata/lion.live/product_settings.yaml',
    content = [[
product_id: "lion"
patchline: "live"
product_install_full_path: "D:/Games/Riot/2XKO/live"
]],
}

test('parses RiotClientInstalls.json and product YAML files regardless of file order', function()
    store_with({ VALORANT_YAML, TWOXKO_YAML, LOL_YAML, INSTALLS })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 3)

    local val = found.valorant
    same({ val.name, val.is_installed, val.install_directory }, { 'VALORANT', true, 'C:/Riot Games/VALORANT/live' })
    same(val.actions, { {
        name = 'Jugar en Riot Client',
        action_type = 'file',
        path = 'C:/Riot Games/Riot Client/RiotClientServices.exe',
        arguments = '--launch-product=valorant --launch-patchline=live',
        working_dir = 'C:/Riot Games/Riot Client',
        is_play_action = true,
    } })

    local lol = found.league_of_legends
    same({ lol.name, lol.install_directory }, { 'League of Legends', 'C:/Riot Games/League of Legends' })
    same(lol.actions[1].arguments, '--launch-product=league_of_legends --launch-patchline=live')

    local lion = found.lion
    same({ lion.name, lion.install_directory }, { '2XKO', 'D:/Games/Riot/2XKO/live' })
    -- Backfilled from RiotClientInstalls.json even though YAML appeared earlier.
    same(lion.actions[1].path, 'C:/Riot Games/Riot Client/RiotClientServices.exe')
    same(lion.actions[1].arguments, '--launch-product=lion --launch-patchline=live')
end)

test('deduplicates associated_client and YAML entries and excludes Riot Client itself', function()
    store_with({ INSTALLS, VALORANT_YAML })
    same(sync().ok, true)
    local found, count = proposed()
    same(count, 2)
    same(found.valorant.name, 'VALORANT')
    same(found.league_of_legends.name, 'League of Legends')
    same(found.riot_client, nil)
    same(found.keystone, nil)
end)

test('ignores riot_client YAML cleanly and rejects malformed files', function()
    store_with({ {
        path = 'C:/ProgramData/Riot Games/Metadata/riot_client.live/product_settings.yaml',
        content = 'product_id: "riot_client"\nproduct_install_full_path: "C:/Riot Games/Riot Client"\n',
    } })
    same(sync().ok, true)
    same(#sent, 0)

    store_with({ { path = 'C:/ProgramData/Riot Games/RiotClientInstalls.json', content = '{bad' } })
    fails(sync(), 'No se entendieron los archivos de Riot Client en este PC')

    store_with({ { path = 'C:/ProgramData/Riot Games/Metadata/bad.yaml', content = 'not valid yaml line without colon' } })
    fails(sync(), 'No se entendieron los archivos de Riot Client en este PC')
end)

test('context action, badge and riot.play launch request work for installed Riot games', function()
    store_with()
    on_copy('riot-library', 'valorant', true)
    same(view('game.badges').payload.badges, { { label = 'Riot Games', tone = 'muted' } })
    same(view('game.context_actions').payload.actions, { { id = 'riot.play', label = 'Jugar en Riot Client' } })
    same(press('riot.play').ok, true)
    same(sent.launched.game_id, 7)

    on_copy('riot-library', 'valorant', false)
    same(view('game.context_actions'), nil)
    fails(press('riot.play'), 'Este juego no está instalado en este PC')

    on_copy()
    same(view('game.context_actions'), nil)
    fails(press('riot.play'), 'Este juego no es de Riot Games')
end)

finish_tests()
