-- Tests: cat src/main.lua tests/test_twitch_links.lua | lua5.1 -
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

local ACTION = 'twitch-links.add'

local function played()
    library({ id = 7, name = "Capitán's Harbor: 2", links = json_array({ { name = 'Steam', url = 'https://store.steampowered.com/app/1' } }) })
    keys.twitch = true
    on("https://api.twitch.tv/helix/games?name=Capit%C3%A1n%27s%20Harbor%3A%202", '{"data":[{"id":"5","name":"Capitan\'s Harbor 2","box_art_url":"x","igdb_id":""}]}')
end

test('adds the link once Twitch confirms the page', function()
    played()
    same(press(ACTION).message, 'Twitch: enlace añadido')
    same(asked[1].auth_handle, 'handle-twitch')
    same(#row.links, 2)
    same(row.links[2].url, 'https://www.twitch.tv/directory/category/capitans-harbor-2')
    same(view('game.context_actions'), nil, 'no button once it is there')
    asked = {}
    same(press(ACTION).message, 'Este juego ya tiene su enlace a Twitch')
    same(#asked, 0)
    same(#row.links, 2)
end)

test('never makes up a page', function()
    played()
    web = {}
    on('https://api.twitch.tv/', '{"data":[]}')
    fails(press(ACTION), 'Twitch no tiene ninguna página que se llame exactamente así')
    same(#row.links, 1)
end)

test('says that his own links stay', function()
    played()
    by_hand.links = true
    same(press(ACTION).message, 'Los enlaces de este juego los pusiste tú, así que no se han tocado')
    same(#row.links, 1)
end)

test('what he sees', function()
    played()
    same(view('game.context_actions').payload.actions[1].label, 'Añadir el enlace a Twitch')
    same(view('settings.twitch-links').payload.rows[1].value, 'Todavía ninguna')
end)

test_key(ACTION, played, 'Twitch')
test_pause(ACTION, played, 'Twitch')
test_silence(ACTION, played, 'Twitch')
finish_tests()
