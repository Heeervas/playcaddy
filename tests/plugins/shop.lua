-- More of the stand-in, for the plugins that bring the games of a store: his account, the files of its program on this
-- PC, and what every one of them must do. Read after shelf.lua, before the plugin's own test.
local files, answers, account, sent

-- A PC with these files and a store that answers to `url` what `web(url)` gives: a body and a status. Without `web`
-- he has no account.
local function store_with(on_this_pc, web)
    games({ { id = 7, name = 'Demo' } })
    files, answers, account, sent = on_this_pc or {}, web, web ~= nil, {}
    refused = {}

    METHODS['fs.read'] = function(p)
        return { files = #files > 0 and files or json_array(), scope = p.scope }
    end
    METHODS['auth.request'] = function(p)
        assert(p.interactive == false, 'nothing may open a window')
        if not account then
            error('unsupported', 0)
        end
        return { ok = true, handle = 'word' }
    end
    METHODS['http.request'] = function(p)
        assert(p.auth_handle == 'word' and p.timeout_ms <= 10000 and p.max_response_bytes <= 900000, 'his session goes with it')
        local body, status = answers(p.url)
        if #body > p.max_response_bytes then
            error('too_large', 0)
        end
        return { status_code = status or 200, body = body }
    end
    METHODS['games.propose'] = function(p)
        sent[#sent + 1] = p
        return { ok = true, accepted = true, game_id = 7 }
    end
    METHODS['launch.request'] = function(p)
        sent.launched = p
        return { ok = true, accepted = true }
    end
end

local function says(body)
    return function()
        return body
    end
end

-- Every game that was proposed, by its id in the store, and how many.
local function proposed()
    local found, count = {}, 0
    for _, p in ipairs(sent) do
        for _, game in ipairs(p.games or { p }) do
            assert(not found[game.store_game_id], 'proposed twice')
            found[game.store_game_id], count = game, count + 1
        end
    end
    return found, count
end

local function sync()
    return json_decode(library_sync('{"kind":"library.sync","job_id":4,"now_s":1798452000,"generated_at":"2026-12-28T10:00:00Z"}'))
end

-- He is on the game that `plugin` brought with this id; without `id`, on one of another store.
local function on_copy(plugin, id, installed)
    row = { id = 7, name = 'Demo', is_installed = installed, sources = json_array({ { plugin_id = 'steam-library', store_game_id = 'other' } }) }
    row.sources[2] = id and { plugin_id = plugin, store_game_id = id } or nil
end

-- `shop`: plugin, store, name, launcher, play, always, as in the plugin; `file` of a game on this PC in C:/Demo with
-- the id `id` and the name Demo, or none when nothing is read there; `web`, an answer with that game and `other`, both called Online; and `address`.
local function test_store(shop)
    local function pressed(action)
        return press(shop.store .. '.' .. action)
    end
    local function settings()
        local values = {}
        for _, line in ipairs(view('settings.' .. shop.plugin).payload.rows) do
            values[line.label] = line.value
        end
        return values
    end
    local ACCOUNT, LAST = 'Cuenta de ' .. shop.name, 'Última actualización'
    local HERE, INSTALLED = 'Juegos en tu biblioteca, con los ocultos', 'De ellos, instalados en este PC'

    test('without an account a sync does nothing, and the button says what to do', function()
        store_with()
        refused['fs.read'] = 'unsupported'
        if shop.file then
            fails(sync(), 'No se pudieron leer los archivos de ' .. shop.launcher)
        else
            same(sync().ok, true)
        end
        same(#sent, 0)
        same(kv.last, nil)
        fails(pressed('sync'), shop.file and 'No se pudieron leer los archivos de ' .. shop.launcher or 'Entrar con tu cuenta de ' .. shop.name .. ' todavía no se puede')
        fails(pressed('auth'), shop.name .. ' no conoce esa acción')
        same(settings()[ACCOUNT], nil, 'nothing promises an account')
        if shop.file then
            store_with()
            fails(pressed('sync'), 'No hay juegos de ' .. shop.name .. ' instalados en este PC')
        end
    end)

    _ = shop.file and test('the games on this PC are proposed as installed', function()
        store_with({ shop.file })
        same(pressed('sync').ok, true)
        local game = proposed()[shop.id]
        same({ game.name, game.is_installed, game.install_directory }, { 'Demo', true, 'C:/Demo' })
        same(game.actions, nil, 'the app knows how to start it')
        same(kv.last.account, false)
    end)

    test('the account adds the rest and never says that a game is not installed', function()
        store_with({ shop.file }, says(shop.web))
        same(sync().ok, true)
        local found, count = proposed()
        same(count, 2)
        same({ found[shop.id].name, found[shop.id].is_installed == true }, shop.file and { 'Demo', true } or { 'Online', false })
        same({ found[shop.other].name, found[shop.other].is_installed == nil }, { 'Online', true })
        same({ settings()[ACCOUNT], settings()[LAST] }, { 'Conectada', '28/12/2026' })
        sent, refused['fs.read'] = {}, 'unsupported'
        same(sync().ok, not shop.file)
        same(select(2, proposed()), 2)
        for _, game in pairs(proposed()) do
            assert(game.is_installed == nil and game.install_directory == nil)
        end
        account, refused = false, {}
        same(sync().ok, true)
        same(settings()[ACCOUNT], nil, 'an account that is gone')
    end)

    test('what the store does not say well is a failure in plain words, and what came is kept', function()
        local bad = shop.name .. ' no dio la lista de tus juegos, inténtalo más tarde'
        store_with({ shop.file }, function()
            return 'slow down', 429
        end)
        fails(sync(), bad)
        assert(not shop.file or proposed()[shop.id])
        answers, kv.last = says('<html>'), nil
        fails(sync(), bad)
        same(kv.last, nil)
        refused['games.propose'], answers = 'failed', says(shop.web)
        fails(pressed('sync'), 'No se pudieron guardar tus juegos de ' .. shop.name)
        if shop.file then
            store_with({ { path = 'x/unknown.txt', content = '?' } })
            fails(pressed('sync'), 'No se entendieron los archivos de ' .. shop.launcher .. ' en este PC')
            for _, reply in ipairs({ { has_more = true }, { unreadable = 1 }, { extra = { path = 'x/unknown.txt', content = '?' } } }) do
                store_with({ shop.file, reply.extra })
                local whole = METHODS['fs.read']
                METHODS['fs.read'] = function(p)
                    local out = whole(p)
                    out.has_more, out.unreadable = reply.has_more, reply.unreadable
                    return out
                end
                fails(sync(), 'Puede faltar algún juego: no se pudieron leer todos los archivos de ' .. shop.launcher)
                assert(proposed()[shop.id] and kv.last)
            end
        end
    end)

    test('the button opens exactly the game of the row, under the id of this store', function()
        store_with()
        on_copy(shop.plugin, shop.id, true)
        same(view('game.context_actions').payload.actions, { { id = shop.store .. '.play', label = shop.play } })
        same(view('game.badges').payload.badges, { { label = shop.name, tone = 'muted' } })
        same(pressed('play').ok, true)
        same({ sent.launched.path, sent.launched.game_id }, { shop.address, 7 })
        refused['launch.request'] = 'unsupported'
        fails(pressed('play'), 'No se pudo abrir ' .. shop.launcher)
    end)

    test('no button for a game it cannot open', function()
        store_with()
        on_copy(shop.plugin, shop.id, false)
        same(view('game.context_actions') ~= nil, shop.always == true)
        same(pressed('play').ok, shop.always == true)
        on_copy(shop.plugin, 'bad id&x=1', true)
        assert(not view('game.context_actions') and not pressed('play').ok)
        on_copy()
        assert(not view('game.context_actions') and not view('game.badges'))
        fails(pressed('play'), 'Este juego no es de ' .. shop.name)
        fails(pressed('other'), shop.name .. ' no conoce esa acción')
    end)

    test('the settings say how many games there are', function()
        games({ { id = 1, store = shop.store, is_installed = true }, { id = 2, store = shop.store }, { id = 3, store = 'steam', is_installed = true }, { id = 4 } }, 2)
        kv.last = { account = true, at = '2026-12-28T10:00:00Z' }
        local rows = settings()
        same({ rows[LAST], rows[HERE] }, { '28/12/2026', '2' })
        same(rows[INSTALLED], shop.file and '1' or nil)
        kv.last = nil
        same(settings()[LAST], shop.file and 'Nunca' or nil)
    end)
end
