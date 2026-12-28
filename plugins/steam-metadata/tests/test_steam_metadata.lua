-- Tests: cat src/main.lua tests/test_steam_metadata.lua | lua5.1 -
-- ==== A stand-in for the app, with the shapes of docs/contracts/plugin-v1.md. The metadata plugins carry these
-- ==== same lines. Every answer below is invented.

local NOW_S = 1767225600 -- 1 January 2026
local WRITES = { ['games.propose'] = true, ['media.import'] = true, ['kv.set'] = true, ['achievements.upsert'] = true,
    ['media.transform'] = true, ['hltb.upsert'] = true, ['jobs.enqueue'] = true }
local row, media, kv, web, keys, by_hand, asked, imported, written, said_line

-- A game as `games.query` gives it, and what the app knows around it.
local function library(game, pictures)
    row, media, kv, web, keys, by_hand = game, pictures or {}, {}, {}, {}, {}
    asked, imported, written, said_line = {}, {}, {}, nil
end

-- The recorded answer to every address that starts so.
local function on(start, body, status, extra)
    web[#web + 1] = { start = start, body = body, status = status or 200, extra = extra }
end

local function copy(value)
    return json_decode(json_encode(value))
end

-- What the app does with a proposal in `metadata`: names are added, texts replaced, his own fields kept.
local function apply(fields)
    for name, value in pairs(fields) do
        if by_hand[name] then
            written.refused = name
        elseif type(value) == 'table' then
            local list, known = row[name] or json_array(), {}
            for _, item in ipairs(list) do
                known[type(item) == 'table' and item.url or item:lower()] = true
            end
            for _, item in ipairs(value) do
                if not known[type(item) == 'table' and item.url or item:lower()] then
                    list[#list + 1] = item
                end
            end
            row[name] = list
        else
            row[name] = value
        end
    end
end

local METHODS = {
    ['games.query'] = function(p)
        local found = copy(row)
        for _, name in ipairs(p.fields or {}) do
            if name == 'media' then
                found = { id = row.id, media = json_array(copy(media)) }
            end
        end
        return { games = json_array(p.game_id == row.id and { found } or {}), has_more = false, total = 1 }
    end,
    ['games.propose'] = function(p)
        assert(p.game_id == row.id and type(p.metadata) == 'table', 'a proposal needs game_id and metadata')
        apply(p.metadata)
        return { ok = true, accepted = true, game_id = row.id }
    end,
    ['media.import'] = function(p)
        assert(({ cover = 1, background = 1, logo = 1, icon = 1, trailer = 1 })[p.role], 'unknown role')
        assert(tostring(p.url):find('^https://[%w%.%-]+/[^/]'), 'a picture needs its address')
        imported[p.role] = p.url
        media[#media + 1] = { id = #media + 1, role = p.role }
        return { ok = true, accepted = true, imported = true, media_id = #media }
    end,
    ['achievements.upsert'] = function(p)
        written.achievements = p
        return { ok = true, accepted = true }
    end,
    ['kv.get'] = function(p)
        return { value = kv[p.key] }
    end,
    ['kv.set'] = function(p)
        kv[p.key] = p.value
        return { ok = true, accepted = true, stored = true }
    end,
    ['jobs.progress'] = function(p)
        said_line = p.status
        return { ok = true, accepted = true }
    end,
    ['auth.request'] = function(p)
        assert(p.interactive == false, 'nothing may open a window')
        if keys[p.provider] then
            return { ok = true, handle = 'handle-' .. p.provider }
        end
        return { ok = false, missing = true }
    end,
    ['http.request'] = function(p)
        assert(p.url:find('^https://[%w%.%-]+/[%w%p]*$') and not p.url:find('[#\\]'), 'the app refuses this address: ' .. p.url)
        assert(not p.url:find('key=', 1, true) and not p.headers, 'a plugin never sends a key itself')
        assert((p.method or 'GET') == 'GET' or p.method == 'POST' and #p.body <= 8192, 'only GET or a short POST')
        assert(p.timeout_ms <= 10000 and p.max_response_bytes <= 900000, 'over the app\'s limits')
        asked[#asked + 1] = p
        for _, reply in ipairs(web) do
            if p.url:sub(1, #reply.start) == reply.start then
                local out = { status_code = reply.status, body = reply.body }
                for name, value in pairs(reply.extra or {}) do
                    out[name] = value
                end
                return out
            end
        end
        error('the server did not answer')
    end,
}

function host_call(method, params)
    assert(not params:find('[\r\n]'), 'one line')
    local p = assert(json_decode(params))
    assert(not WRITES[method] or type(p.idempotency_key) == 'string' and #p.idempotency_key <= 512, 'a write needs its key')
    return json_encode((METHODS[method] or error('not supported: ' .. method))(p))
end

-- He presses an action on the game's page.
local function press(action)
    return json_decode(action_invoke(json_encode({
        job_id = 7, request_id = 'r7', kind = 'action.invoke', now_s = NOW_S, generated_at = '2026-01-01T00:00:00Z',
        action_id = action, game_id = row.id, game = copy(row),
    })))
end

-- A job that the plugin queued: only its own kind and payload.
local function queued(kind)
    return json_decode(job_run(json_encode({
        job_id = 8, request_id = 'r8', kind = kind, now_s = NOW_S, generated_at = '2026-01-01T00:00:00Z',
        game_id = row.id, payload = { game_id = row.id },
    })))
end

local function view(slot)
    return json_decode(ui_resolve(json_encode({ slot = slot, now_s = NOW_S, game_id = row.id, game = copy(row) })))
end

local function same(got, wanted, what)
    got = type(got) == 'table' and json_encode(got) or tostring(got)
    wanted = type(wanted) == 'table' and json_encode(wanted) or tostring(wanted)
    if got ~= wanted then
        error((what or 'different') .. ': expected ' .. wanted .. ', got ' .. got, 2)
    end
end

local function fails(result, sentence)
    same(result.ok, false, 'it had to fail')
    same(result.error, sentence)
end

local failures = {}
local function test(name, body)
    local ok, err = pcall(body)
    if not ok then
        failures[#failures + 1] = name .. ': ' .. tostring(err)
    end
end

-- A provider that is busy is left alone until the time it asked for.
local function test_pause(action, prepare, service)
    test('waits when the provider asks for it', function()
        prepare()
        web = {}
        on('https://', 'busy', 429, { retry_after_ms = 600000 })
        fails(press(action), service .. ' ha pedido una pausa; prueba dentro de 10 minutos')
        local before = #asked
        fails(press(action), service .. ' ha pedido una pausa; prueba dentro de 10 minutos')
        same(#asked, before, 'no request while it waits')
    end)
end

local function test_silence(action, prepare, service)
    test('says that there is no answer', function()
        prepare()
        web = {}
        fails(press(action), 'no se ha podido hablar con ' .. service .. '; prueba más tarde')
    end)
end

local function test_key(action, prepare, service)
    test('asks for the key it needs', function()
        prepare()
        keys = {}
        fails(press(action), 'falta la clave de ' .. service .. '; se pone en los ajustes de este complemento')
        same(#asked, 0, 'no request without a key')
    end)
    test('says that the key was refused', function()
        prepare()
        web = {}
        on('https://', '{}', 401)
        fails(press(action), service .. ' no ha aceptado la clave que hay en los ajustes')
    end)
end

local function finish_tests()
    if #failures > 0 then
        error(#failures .. ' failed\n' .. table.concat(failures, '\n'), 0)
    end
end

-- ==== End of the shared lines

local ACTION = 'steam-metadata.refresh'
local DETAILS = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=990001'
local RECORD = '{"990001":{"success":true,"data":{"type":"game","name":"Moonlit Harbor 2","steam_appid":990001,"dlc":[990002],'
    .. '"about_the_game":"<h1>Sail<\\/h1><p>Two harbors &amp; one moon.<\\/p>","developers":["Studio Faro"],"publishers":["Casa Faro"],'
    .. '"metacritic":{"score":88,"url":"https:\\/\\/example.test"},"categories":[{"id":2,"description":"Single-player"}],'
    .. '"genres":[{"id":"1","description":"Action"},{"id":"4","description":"Casual"}],'
    .. '"screenshots":[{"id":0,"path_full":"https:\\/\\/example.test\\/s.jpg"}],"release_date":{"coming_soon":false,"date":"Apr 8, 2021"},'
    .. '"background_raw":"https:\\/\\/store.akamai.steamstatic.com\\/images\\/bg.jpg?t=1"}}}'

local function bought()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({
        { game_id = 7, plugin_id = 'epic-library', store_game_id = 'abc' },
        { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' },
    }) })
    on(DETAILS, RECORD)
end

test('fills an empty Steam game from its own number', function()
    bought()
    same(press(ACTION).ok, true)
    same(#asked, 1, 'one request')
    same(row.description, '<h1>Sail</h1><p>Two harbors &amp; one moon.</p>')
    same(row.release_date, '2021-04-08')
    same(row.critic_score, 88)
    same(row.genres, json_array({ 'Action', 'Casual' }))
    same(row.features, json_array({ 'Single-player' }))
    same(row.developers, json_array({ 'Studio Faro' }))
    same(row.publishers, json_array({ 'Casa Faro' }))
    same(row.links[1].url, 'https://store.steampowered.com/app/990001')
    same(imported.background, 'https://store.akamai.steamstatic.com/images/bg.jpg?t=1')
    same(said_line, 'Steam ha puesto la descripción, la fecha, la nota de la crítica, los géneros, el estudio, la editora, '
        .. 'las características, un enlace y el fondo')
end)

test('a second time changes nothing', function()
    bought()
    press(ACTION)
    local before = json_encode(row)
    imported = {}
    same(press(ACTION).message, 'Steam: no había nada nuevo para este juego')
    same(json_encode(row), before)
    same(next(imported), nil)
end)

test('his lists, pictures and own words stay', function()
    bought()
    row.genres, row.description, by_hand.description = json_array({ '🎯 Acción' }), 'Lo mío', true
    media = { { id = 1, role = 'background' } }
    press(ACTION)
    same(row.genres, json_array({ '🎯 Acción' }))
    same(row.description, 'Lo mío')
    same(imported.background, nil)
    same(said_line:find('descripción', 1, true), nil)
end)

test('finds by name only the same title of the same year', function()
    library({ id = 7, name = 'Moonlit Harbor™ 2', release_date = '2021-04-08' })
    on('https://store.steampowered.com/api/storesearch/', '{"total":2,"items":[{"type":"app","name":"Moonlit Harbor","id":990000},'
        .. '{"type":"app","name":"Moonlit Harbor 2","id":990001}]}')
    on(DETAILS, RECORD)
    same(press(ACTION).ok, true)
    same(row.critic_score, 88)
    library({ id = 7, name = 'Moonlit Harbor 2', release_date = '1994-01-01' })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"Moonlit Harbor 2","id":990001}]}')
    on(DETAILS, RECORD)
    fails(press(ACTION), 'Steam tiene un juego con ese nombre, pero de otro año')
    same(row.critic_score, nil)
end)

test('does not choose between two games of one name', function()
    library({ id = 7, name = 'Moonlit Harbor 2' })
    on('https://store.steampowered.com/api/storesearch/', '{"items":[{"type":"app","name":"Moonlit Harbor 2","id":1},'
        .. '{"type":"app","name":"Moonlit Harbor 2","id":2}]}')
    fails(press(ACTION), 'Steam tiene 2 juegos con ese nombre y no está claro cuál es el tuyo')
end)

test('a link to another game changes nothing', function()
    library({ id = 7, name = 'Desierto', links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/990001/x' } }) })
    on(DETAILS, RECORD)
    fails(press(ACTION), 'el enlace a Steam de este juego lleva a otro que se llama «Moonlit Harbor 2»')
    same(row.description, nil)
end)

test('a game that is no longer sold', function()
    bought()
    web = {}
    on(DETAILS, '{"990001":{"success":false}}')
    fails(press(ACTION), 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
end)

test('an answer that is not the data', function()
    bought()
    web = {}
    on(DETAILS, '<!DOCTYPE html><p>Hola</p>')
    fails(press(ACTION), 'Steam ha contestado algo que no se entiende')
    web = {}
    on(DETAILS, 'x', 503)
    fails(press(ACTION), 'Steam tiene un problema en este momento (respuesta 503); prueba más tarde')
end)

test('a queued job finds the game by itself', function()
    bought()
    same(queued('steam-metadata.refresh').ok, true)
    same(row.critic_score, 88)
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de Steam')
    same(view('settings.steam-metadata').payload.rows, json_array({ { label = 'Última consulta', value = 'Todavía ninguna' } }))
    press(ACTION)
    same(view('settings.steam-metadata').payload.rows, json_array({ { label = 'Última consulta', value = '1/1/2026' },
        { label = 'Juegos consultados', value = '1' } }))
    same(view('home.sections'), nil)
end)

test('a game of a console only is not looked for by its name', function()
    row.sources, row.links, row.platforms = nil, nil, json_array({ 'Nintendo Switch' })
    same(view('game.context_actions'), nil)
    fails(press(ACTION), 'Steam solo tiene juegos de PC, y este es de otra plataforma')
    row.platforms = json_array({ 'Nintendo Switch', 'PC (Windows)' })
    same(view('game.context_actions').payload.actions[1].label, 'Traer los datos de Steam')
end)

test_pause(ACTION, bought, 'Steam')
test_silence(ACTION, bought, 'Steam')
finish_tests()
