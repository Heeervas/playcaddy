-- A stand-in for the app, with the shapes of docs/contracts/plugin-v1.md, for the plugins' own tests.
-- Run by scripts/test.sh --plugins: the kit, the plugin, this file and the plugin's test, in one Lua of the app.

local json_array, json_decode, json_encode = caddy.list, caddy.decode, caddy.encode

local NOW_S = 1767225600 -- 1 January 2026
local WRITES = { ['games.propose'] = true, ['media.import'] = true, ['kv.set'] = true, ['achievements.upsert'] = true,
    ['media.transform'] = true, ['hltb.upsert'] = true, ['jobs.enqueue'] = true }
local row, media, kv, web, keys, by_hand, refused, asked, imported, written, said_line, clock

-- A game as `games.query` gives it, and what the app knows around it.
local function library(game, pictures)
    row, media, kv, web, keys, by_hand, refused = game, pictures or {}, {}, {}, {}, {}, {}
    asked, imported, written, said_line, clock = {}, {}, {}, nil, NOW_S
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
        assert(({ cover = 1, background = 1, logo = 1, icon = 1, trailer = 1, microtrailer = 1 })[p.role], 'unknown role')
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
        error('offline', 0)
    end,
}

-- The kit already holds `host_call`; that one leads here. `refused` has the word for a method that the app will not
-- do, or a function that takes the question and answers it.
function app_host_call(method, params)
    assert(not params:find('[\r\n]'), 'one line')
    local p = assert(json_decode(params))
    assert(not WRITES[method] or type(p.idempotency_key) == 'string' and #p.idempotency_key <= 512, 'a write needs its key')
    local word = refused[method]
    if type(word) == 'function' then
        word = word(p)
    end
    if word or not METHODS[method] then
        error(word or 'unsupported', 0)
    end
    return json_encode(METHODS[method](p))
end

-- He presses an action on the game's page, a minute after the last one or `after` seconds.
local function press(action, after)
    clock = clock + (after or 60)
    return json_decode(action_invoke(json_encode({
        job_id = 7, request_id = 'r7', kind = 'action.invoke', now_s = clock, generated_at = '2026-01-01T00:00:00Z',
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

-- Search may account for the provider's pace, but must never even attempt a library write.
local function search_art(roles, limit)
    local attempted
    local broker = app_host_call
    function app_host_call(method, params)
        if method ~= 'http.request' and method ~= 'auth.request' and method ~= 'games.query'
            and not ((method == 'kv.get' or method == 'kv.set') and json_decode(params).key == 'next_request') then
            attempted = method
        end
        return broker(method, params)
    end
    clock = clock + 60
    local ok, raw = pcall(media_search, json_encode({ game_id = row.id, game = row, now_s = clock,
        roles = json_array(roles), limit_per_role = limit }))
    app_host_call = broker
    assert(ok, raw)
    same(attempted, nil, 'unexpected broker call')
    local result = assert(json_decode(raw))
    if result.ok and not result.status then
        assert(caddy.is_list(result.candidates), 'candidates must be a list')
    end
    return result
end

local function skips(result, reason, sentence)
    same(result, { ok = true, status = 'skipped', reason = reason, message = sentence })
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

local function test_key(action, prepare, service)
    test('asks for the key it needs', function()
        prepare()
        keys = {}
        fails(press(action), 'falta la clave de ' .. service .. '; se pone en los ajustes de este plugin')
        same(#asked, 0, 'no request without a key')
    end)
    test('says that the key was refused', function()
        prepare()
        web = {}
        on('https://', '{}', 401)
        fails(press(action), service .. ' no ha aceptado la clave que hay en los ajustes')
    end)
end

-- The link and the title are right, but the record is of another release: a remake, or the game of 1998.
-- `machines` when the provider says for which ones the game is. `prepare` gives a game found by its link alone.
local function test_link(action, prepare, service, machines)
    test('a link to a game with the same title of another release changes nothing', function()
        for name, value in pairs({ release_date = '1998-01-01', platforms = machines and json_array({ 'Nintendo 64' }) }) do
            prepare()
            row[name] = value
            local before = json_encode(row)
            fails(press(action), 'el enlace a ' .. service .. ' de este juego lleva a uno con el mismo nombre, pero de otro año o de otra plataforma')
            same(json_encode(row), before)
        end
    end)
end

local function finish_tests()
    if #failures > 0 then
        error(#failures .. ' failed\n' .. table.concat(failures, '\n'), 0)
    end
end
