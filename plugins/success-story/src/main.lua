-- The owner's achievements in his Steam games. The app adds his key and his Steam number to each request.
local SERVICE = 'Steam'

-- ==== Shared lines: the metadata plugins carry these same ones, because no plugin may
-- ==== read another's files. Change them in all of them, or in none.

local find, match, sub, byte, char = string.find, string.match, string.sub, string.byte, string.char
local floor, concat = math.floor, table.concat

-- Lua 5.1 has no array type: decoded arrays carry a marker, so [] stays an array.
local JSON_NULL, ARRAY = {}, {}

local function json_array(items)
    return setmetatable(items or {}, ARRAY)
end

local function is_json_array(value)
    return getmetatable(value) == ARRAY
end

local function utf8(code)
    if code < 128 then
        return char(code)
    elseif code < 2048 then
        return char(192 + floor(code / 64), 128 + code % 64)
    elseif code < 65536 then
        return char(224 + floor(code / 4096), 128 + floor(code / 64) % 64, 128 + code % 64)
    end
    return char(240 + floor(code / 262144), 128 + floor(code / 4096) % 64,
        128 + floor(code / 64) % 64, 128 + code % 64)
end

local UNESCAPE = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
setmetatable(UNESCAPE, { __index = function() error('bad escape') end })

-- Undo one level of JSON string escaping.
local function unescape(raw)
    local slash = find(raw, '\\', 1, true)
    if not slash then
        return raw
    end
    if not find(raw, '\\u', slash, true) then
        return (raw:gsub('\\(.)', UNESCAPE))
    end
    local parts, from = {}, 1
    while slash do
        parts[#parts + 1] = sub(raw, from, slash - 1)
        local kind = sub(raw, slash + 1, slash + 1)
        from = slash + 2
        if kind == 'u' then
            local code = tonumber(assert(raw:match('^%x%x%x%x', from), 'bad unicode escape'), 16)
            from = from + 4
            if code >= 55296 and code <= 57343 then
                local low = tonumber(raw:match('^\\u([dD][c-fC-F]%x%x)', from) or '0', 16)
                if code < 56320 and low > 0 then
                    code = 65536 + (code - 55296) * 1024 + low - 56320
                    from = from + 6
                else
                    code = 65533
                end
            end
            parts[#parts + 1] = utf8(code)
        else
            parts[#parts + 1] = UNESCAPE[kind]
        end
        slash = find(raw, '\\', from, true)
    end
    parts[#parts + 1] = sub(raw, from)
    return concat(parts)
end

local LITERALS = { [116] = { 'true', true }, [102] = { 'false', false }, [110] = { 'null', JSON_NULL } }

-- Parse one JSON value of `s` at `pos` in a single forward pass; return it and
-- the position after it. `embedded` reads JSON that is itself inside a JSON
-- string (a broker HTTP body): a quote is \" and a newline between tokens is \n,
-- so a large body needs no separate unescape pass. With `keep`, members under
-- other names are skipped, never copied. With `body_keep`, a string member
-- "body" of the outer object is itself parsed as embedded JSON.
local function parse(s, pos, embedded, keep, body_keep)
    local quote = embedded and 92 or 34
    local width = embedded and 2 or 1
    -- Sibling objects repeat their member names, so remember which member text
    -- followed which (the depth stands for an object's start) and try that first:
    -- comparing it is cheaper than parsing it.
    local follows, names = {}, {}
    local value

    -- Next token: its position and first byte.
    local function token(p)
        while true do
            local b = byte(s, p) or 0
            if b == 92 and embedded then
                local escape = byte(s, p + 1)
                if escape == 34 then
                    return p, b
                end
                assert(escape == 110 or escape == 114 or escape == 116, 'unexpected escape')
                p = p + 2
            elseif b > 32 or b == 0 then
                return p, b
            else
                p = assert(match(s, '^%s+()', p), 'control character')
            end
        end
    end

    -- Read or skip the string whose opening quote is at `p`.
    local function text(p, wanted)
        local from = p + width
        local stop = find(s, '"', from, true)
        while byte(s, stop - width) == 92 do
            -- The quote is escaped unless the backslashes before it pair up.
            if byte(s, stop - 2 * width) == 92 then
                local slash = stop - width
                while slash > from and byte(s, slash - 1) == 92 do
                    slash = slash - 1
                end
                if (stop - slash) % (2 * width) == width - 1 then
                    break
                end
            end
            stop = find(s, '"', stop + 1, true)
        end
        assert(not embedded or byte(s, stop - 1) == 92, 'unterminated string')
        if not wanted then
            return nil, stop + 1
        end
        local raw = sub(s, from, stop - width)
        if embedded then
            raw = unescape(raw)
        end
        return unescape(raw), stop + 1
    end

    local function object(p, depth)
        local result, last = {}, depth
        while true do
            local lead = follows[last]
            local after = p + (lead and #lead or 0)
            local key, nested
            if lead and sub(s, p, after - 1) == lead then
                key, p = names[lead], after
            else
                local from, b = p, nil
                p, b = token(p)
                if b == 125 then
                    return result, p + 1
                end
                if last ~= depth then
                    assert(b == 44, 'expected a comma')
                    p, b = token(p + 1)
                end
                assert(b == quote, 'expected a member name')
                key, p = text(p, true)
                p, b = token(p)
                assert(b == 58, 'expected a colon')
                p = match(s, '^ *()', p + 1)
                lead = sub(s, from, p - 1)
                nested = body_keep and depth == 1 and key == 'body' and byte(s, p) == 34
                key = (not keep or keep[key]) and key
                follows[last], names[lead] = lead, key
            end
            last = lead

            -- Most members are short; one pattern reads or skips them.
            local digits, stop
            if key then
                digits, stop = match(s, '^(%d+)()[,}]', p)
            else
                stop = match(s, '^%w+()[,}]', p) or match(s, '^%[[%w,]*%]()', p)
            end
            if stop then
                if key then
                    result[key] = tonumber(digits)
                end
                p = stop
            else
                local member
                member, p = value(p, key, depth, nested)
                if key and member ~= JSON_NULL then
                    result[key] = member
                end
            end
        end
    end

    local function list(p, wanted, depth)
        local result, n = json_array(), 0
        local start, b = token(p)
        if b == 93 then
            return result, start + 1
        end
        while true do
            n = n + 1
            result[n], p = value(p, wanted, depth)
            p, b = token(p)
            if b == 93 then
                return result, p + 1
            end
            assert(b == 44, 'expected a comma')
            p = p + 1
        end
    end

    -- `nested`: the string at `p` holds a JSON document of its own.
    function value(p, wanted, depth, nested)
        local b, after = byte(s, p, p + 1)
        if b == 92 and after == 34 and embedded then
            -- With no escape inside, the next backslash closes the string.
            local slash = find(s, '\\', p + 2, true)
            if byte(s, slash + 1) == 34 then
                return wanted and sub(s, p + 2, slash - 1), slash + 2
            end
            return text(p, wanted)
        elseif nested then
            local document, stop = parse(s, p + 1, true, body_keep)
            assert(byte(s, stop) == 34, 'trailing text in body')
            return document, stop + 1
        elseif b ~= 123 and b ~= 34 then
            p, b = token(p)
        end
        if b == quote then
            return text(p, wanted)
        elseif b == 123 or b == 91 then
            assert(depth < 32, 'json is nested too deeply')
            if b == 123 then
                return object(p + 1, depth + 1)
            end
            return list(p + 1, wanted, depth + 1)
        end
        local literal = LITERALS[b]
        if literal then
            local stop = p + #literal[1]
            assert(sub(s, p, stop - 1) == literal[1], 'bad literal')
            return literal[2], stop
        end
        local _, stop = find(s, '^-?%d+[,}]', p)
        if stop then
            stop = stop - 1
        else
            _, stop = find(s, '^-?%d+%.?%d*[eE]?[+-]?%d*', p)
            assert(stop, 'unexpected token')
        end
        return assert(tonumber(sub(s, p, stop)), 'bad number'), stop + 1
    end

    value, pos = value(pos, true, 0)
    return value, (token(pos))
end

-- Decode a whole document; return the value, or nil and an error.
local function json_decode(text, keep, body_keep)
    if type(text) ~= 'string' then
        return nil, 'json input must be a string'
    end
    local ok, value, pos = pcall(parse, text, 1, false, keep, body_keep)
    if not ok then
        return nil, tostring(value)
    elseif pos <= #text then
        return nil, 'trailing characters after json'
    elseif value == JSON_NULL then
        return nil
    end
    return value
end

local ESCAPE = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
setmetatable(ESCAPE, { __index = function(_, c) return string.format('\\u%04x', byte(c)) end })

local function json_string(text)
    if not find(text, '^[^"\\%c]*$') then
        text = text:gsub('["\\%c]', ESCAPE)
    end
    return '"' .. text .. '"'
end

-- Encode on one line with sorted keys, so equal values give equal text.
local function json_encode(value)
    local kind = type(value)
    if kind == 'string' then
        return json_string(value)
    elseif kind == 'number' then
        assert(value == value and value > -math.huge and value < math.huge, 'number is not finite')
        return value == floor(value) and string.format('%.0f', value) or tostring(value)
    elseif kind ~= 'table' or value == JSON_NULL then
        return kind == 'boolean' and tostring(value) or 'null'
    end
    local parts = {}
    if is_json_array(value) or value[1] ~= nil then
        for i = 1, #value do
            parts[i] = json_encode(value[i])
        end
        return '[' .. concat(parts, ',') .. ']'
    end
    for key in pairs(value) do
        parts[#parts + 1] = key
    end
    table.sort(parts)
    for i, key in ipairs(parts) do
        parts[i] = json_string(key) .. ':' .. json_encode(value[key])
    end
    return '{' .. concat(parts, ',') .. '}'
end


-- ---- Talking to the app ----

-- When this request was made, in seconds: Lua has no clock.
local NOW = 0
-- The sentence that ended the request, for the owner.
local said

local function stop(sentence)
    said = sentence
    error(sentence, 0)
end

local function call(method, params)
    local ok, raw = pcall(host_call, method, json_encode(params))
    local reply = ok and json_decode(raw)
    return type(reply) == 'table' and reply or nil
end

-- Names a write by its content, so that a repeated job is answered and not applied twice.
local function digest(text)
    local a, b = 5381, 52711
    local padded = text .. '\0\0\0'
    for i = 1, #text, 4 do
        local w, x, y, z = byte(padded, i, i + 3)
        local word = ((w * 256 + x) * 256 + y) * 256 + z
        a = (a * 65599 + word) % 2147483647
        b = (b * 65537 + word) % 2147483629
    end
    return string.format('%d-%08x%08x', #text, a, b)
end

local function write(method, params)
    params.idempotency_key = method .. ':' .. digest(json_encode(params))
    local reply = call(method, params)
    return reply and reply.ok == true and reply or nil
end

local function stored(key)
    local reply = call('kv.get', { key = key })
    return reply and reply.value
end

local function store(key, value)
    if not write('kv.set', { key = key, value = value }) then
        stop('PlayCaddy no ha podido guardar el resultado')
    end
end

-- The app adds the owner's key to a request that carries this word. The key itself never comes here.
local function key_handle(provider)
    local reply = call('auth.request', { provider = provider, interactive = false })
    if reply and reply.ok == true and type(reply.handle) == 'string' then
        return reply.handle
    end
    stop('falta la clave de ' .. SERVICE .. '; se pone en los ajustes de este complemento')
end

local function url_encode(text)
    return (tostring(text or ''):gsub('[^%w%-%._~]', function(c)
        return string.format('%%%02X', byte(c))
    end))
end

local function pause_text(seconds)
    if seconds <= 90 then
        return 'un minuto'
    elseif seconds < 5400 then
        return math.ceil(seconds / 60) .. ' minutos'
    end
    return math.ceil(seconds / 3600) .. ' horas'
end

-- One request to the provider. `keep` names the members of its JSON that are read; without it the body
-- comes as text. Nothing for "not found"; anything else that is not an answer ends the request.
local function ask(request, keep)
    local pause = stored('pause_until')
    if type(pause) == 'number' and pause > NOW then
        stop(SERVICE .. ' ha pedido una pausa; prueba dentro de ' .. pause_text(pause - NOW))
    end
    request.timeout_ms, request.max_response_bytes = 10000, 900000
    local ok, raw = pcall(host_call, 'http.request', json_encode(request))
    if not ok then
        stop('no se ha podido hablar con ' .. SERVICE .. '; prueba más tarde')
    end
    -- A page of HTML in place of the JSON still has its status.
    local reply = keep and json_decode(raw, nil, keep) or json_decode(raw)
    if type(reply) ~= 'table' then
        stop(SERVICE .. ' ha contestado algo que no se entiende')
    end
    local status = tonumber(reply.status_code) or 0
    if status == 429 then
        local wait = math.max(60, math.ceil((tonumber(reply.retry_after_ms) or 0) / 1000))
        write('kv.set', { key = 'pause_until', value = NOW + math.min(wait, 86400) })
        stop(SERVICE .. ' ha pedido una pausa; prueba dentro de ' .. pause_text(wait))
    elseif status == 401 or status == 403 then
        stop(request.auth_handle and SERVICE .. ' no ha aceptado la clave que hay en los ajustes'
            or SERVICE .. ' no deja que PlayCaddy le pregunte en este momento')
    elseif status == 404 then
        return nil
    elseif status ~= 200 then
        stop(SERVICE .. ' tiene un problema en este momento (respuesta ' .. floor(status) .. '); prueba más tarde')
    elseif type(reply.body) ~= (keep and 'table' or 'string') then
        stop(SERVICE .. ' ha contestado algo que no se entiende')
    end
    return reply.body
end

-- ---- Games ----

local function query_game(id, fields)
    local reply = call('games.query', { game_id = id, include_hidden = true, fields = fields })
    local games = reply and reply.games
    return type(games) == 'table' and type(games[1]) == 'table' and games[1].id == id and games[1] or nil
end

-- The app sends the row with the request; a queued job has only its id.
local function wanted_game(p)
    if type(p.game) == 'table' and p.game.id then
        return p.game
    elseif type(p.game_id) ~= 'number' then
        stop('hace falta un juego; ábrelo y pruébalo desde su ficha')
    end
    return query_game(p.game_id) or stop('ese juego ya no está en la biblioteca')
end

-- The game's id in a store, from the library plugin that brought it.
local function store_id(game, library, pattern)
    for _, source in ipairs(type(game.sources) == 'table' and game.sources or {}) do
        if source.plugin_id == library then
            return match(tostring(source.store_game_id or ''), pattern or '^%d+$')
        end
    end
    return nil
end

-- What the one link of the game that fits `pattern` captures. Two different ones say nothing.
local function linked(game, pattern)
    local found
    for _, link in ipairs(type(game.links) == 'table' and game.links or {}) do
        local id = match(tostring(link.url or ''), pattern)
        if id and found and found ~= id then
            return nil
        end
        found = found or id
    end
    return found
end

local FOLD = {}
for plain, letters in pairs({
    a = 'àáâãäåÀÁÂÃÄÅ', c = 'çÇ', e = 'èéêëÈÉÊË', i = 'ìíîïÌÍÎÏ',
    n = 'ñÑ', o = 'òóôõöøÒÓÔÕÖØ', u = 'ùúûüÙÚÛÜ', y = 'ýÿÝ',
}) do
    for letter in letters:gmatch('\195[\128-\191]') do
        FOLD[letter] = plain
    end
end

-- Letters and digits only: "Nova™: II" and "nova ii" are one title.
local function title_key(name)
    name = tostring(name or ''):gsub('\195[\128-\191]', FOLD):gsub('\226\132\162', ''):gsub('\194[\169\174]', '')
        :gsub('\226\128[\144-\191]', ''):gsub('&', ' and '):lower():gsub('[%s%p%c]+', '')
    return name
end

-- ---- What the owner sees ----

local function thousands(n)
    local text = string.format('%d', floor(n))
    return (text:reverse():gsub('(%d%d%d)', '%1.'):reverse():gsub('^%.', ''))
end

-- Days since 1970 to "28/12/2026".
local function day_text(seconds)
    local z = floor(seconds / 86400) + 719468
    local era = floor(z / 146097)
    local doe = z - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local month = mp < 10 and mp + 3 or mp - 9
    return string.format('%d/%d/%d', doy - floor((153 * mp + 2) / 5) + 1, month, yoe + era * 400 + (month <= 2 and 1 or 0))
end

-- Closes a request that went well: counts the game once and leaves a line in the activity list.
local function finish(p, game, line)
    local totals = stored('totals')
    totals = type(totals) == 'table' and totals or { games = 0 }
    local seen = 'seen:' .. json_encode(game.id)
    if not stored(seen) then
        store(seen, true)
        totals.games = (totals.games or 0) + 1
    end
    totals.at = NOW
    store('totals', totals)
    call('jobs.progress', { job_id = p.job_id, percent = 100, status = line })
    return { ok = true, message = line }
end

local function totals_rows()
    local totals = stored('totals')
    if type(totals) ~= 'table' or type(totals.at) ~= 'number' then
        return { { label = 'Última consulta', value = 'Todavía ninguna' } }
    end
    return {
        { label = 'Última consulta', value = day_text(totals.at) },
        { label = 'Juegos consultados', value = thousands(totals.games or 0) },
    }
end

-- Runs one request and turns whatever ended it into an answer.
local function answer(raw, work)
    said = nil
    local ok, result = pcall(function()
        local p = json_decode(raw)
        p = type(p) == 'table' and p or {}
        NOW = tonumber(p.now_s) or 0
        return work(p)
    end)
    if ok then
        return json_encode(result)
    elseif said then
        return json_encode({ ok = false, error = said })
    end
    return json_encode({ ok = false, error = 'el complemento ' .. SERVICE .. ' ha fallado por dentro', detail = tostring(result) })
end

-- `slots` has a function for each slot: it takes the game and answers a component and its payload, or nothing.
local function show(raw, slots)
    local shown = 'null'
    answer(raw, function(p)
        local slot = slots[p.slot]
        local component, payload
        if slot then
            component, payload = slot(type(p.game) == 'table' and p.game or {})
        end
        if component then
            shown = json_encode({ slot = p.slot, component = component, payload = payload })
        end
    end)
    return shown
end

local function button(id, label)
    return 'actions', { actions = { { id = id, label = label } } }
end

function initialize()
    return '{"protocol":1}'
end

function library_sync()
    return '{"ok":true,"skipped":true}'
end

function shutdown()
    return '{"ok":true}'
end

-- ==== End of the shared lines

local API = 'https://api.steampowered.com/ISteamUserStats/'
-- The achievements that came from Playnite are filed under this name, with the same keys that Steam gives.
local FILED_AS = 'successstory'

local function app_of(game)
    return store_id(game, 'steam-library')
end

local function moment(seconds)
    seconds = tonumber(seconds) or 0
    if seconds <= 0 then
        return nil
    end
    local day, month, year = match(day_text(seconds), '^(%d+)/(%d+)/(%d+)$')
    local rest = seconds % 86400
    return string.format('%s-%02d-%02dT%02d:%02d:%02dZ', year, tonumber(month), tonumber(day),
        floor(rest / 3600), floor(rest / 60) % 60, rest % 60)
end

-- Names, texts and pictures of every achievement of the game.
local function schema(app, handle)
    local body = ask({ url = API .. 'GetSchemaForGame/v2/?l=spanish&appid=' .. app, auth_handle = handle }, {
        game = true, availableGameStats = true, achievements = true, name = true, displayName = true, description = true,
        hidden = true, icon = true, icongray = true,
    })
    local game = body and body.game
    local stats = type(game) == 'table' and game.availableGameStats
    return type(stats) == 'table' and type(stats.achievements) == 'table' and stats.achievements or {}
end

local function unlocked(app, handle)
    local body = ask({ url = API .. 'GetPlayerAchievements/v1/?appid=' .. app, auth_handle = handle }, {
        playerstats = true, success = true, achievements = true, apiname = true, achieved = true, unlocktime = true,
    })
    local stats = body and body.playerstats
    if type(stats) ~= 'table' or stats.success ~= true or type(stats.achievements) ~= 'table' then
        stop('Steam no enseña tus logros de este juego; mira si tu perfil es público')
    end
    local out = {}
    for _, item in ipairs(stats.achievements) do
        out[item.apiname or ''] = item
    end
    return out
end

local function rarity(app)
    local body = ask({ url = API .. 'GetGlobalAchievementPercentagesForApp/v2/?gameid=' .. app },
        { achievementpercentages = true, achievements = true, name = true, percent = true })
    local rates = body and body.achievementpercentages
    local out = {}
    for _, item in ipairs(type(rates) == 'table' and type(rates.achievements) == 'table' and rates.achievements or {}) do
        out[item.name or ''] = tonumber(item.percent)
    end
    return out
end

local function refresh(p)
    local game = wanted_game(p)
    local app = app_of(game) or stop('este juego no es de tu biblioteca de Steam')
    local handle = key_handle('steam')
    local list = schema(app, handle)
    if #list == 0 then
        stop('este juego no tiene logros en Steam')
    end
    local mine, rates = unlocked(app, handle), rarity(app)
    local rows, count = json_array(), 0
    for _, item in ipairs(list) do
        local own = mine[item.name] or {}
        local done = own.achieved == 1
        count = count + (done and 1 or 0)
        rows[#rows + 1] = {
            key = item.name, name = item.displayName or item.name, description = item.description,
            unlocked_icon = item.icon, locked_icon = item.icongray, unlocked = done,
            unlocked_at = done and moment(own.unlocktime) or nil, hidden = item.hidden == 1, rarity_percent = rates[item.name],
        }
    end
    if not write('achievements.upsert', { game_id = game.id, provider = FILED_AS, achievements = rows }) then
        stop('PlayCaddy no ha podido guardar los logros')
    end
    store('achievements:' .. json_encode(game.id), { unlocked = count, total = #rows, at = NOW })
    return finish(p, game, 'Steam: ' .. count .. ' de ' .. #rows .. ' logros conseguidos')
end

function metadata_resolve(raw)
    return answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

local function known(game)
    local data = game.id and stored('achievements:' .. json_encode(game.id))
    return type(data) == 'table' and tonumber(data.total) and data.total > 0 and data or nil
end

function ui_resolve(raw)
    return show(raw, {
        ['game.context_actions'] = function(game)
            if app_of(game) then
                return button('success-story.refresh', 'Actualizar los logros de Steam')
            end
        end,
        ['game.badges'] = function(game)
            local data = known(game)
            if data then
                return 'badges', { badges = { { label = floor(data.unlocked) .. ' de ' .. floor(data.total) .. ' logros' } } }
            end
        end,
        ['details.success-story'] = function(game)
            local data = known(game)
            if data then
                return 'progress', {
                    label = 'Logros a ' .. day_text(data.at), current = data.unlocked, total = data.total, unit = 'logros',
                }
            end
        end,
        ['fullscreen.game'] = function(game)
            local data = known(game)
            if data then
                return 'cards', { cards = { { title = 'Logros', subtitle = floor(data.unlocked) .. ' de ' .. floor(data.total),
                    badge = floor(100 * data.unlocked / data.total) .. ' %' } } }
            end
        end,
        ['settings.success-story'] = function()
            return 'metadata-rows', { rows = totals_rows() }
        end,
    })
end
