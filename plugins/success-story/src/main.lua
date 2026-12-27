-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function decode(s)
    assert(type(s) == 'string' and #s <= 65536)
    local pos = 1
    local function peek()
        pos = s:find('[^ \r\n\t]', pos) or #s + 1
        return s:sub(pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts = {}
        pos = pos + 1
        while true do
            local stop = assert(s:find('["\\%c]', pos))
            parts[#parts + 1] = s:sub(pos, stop - 1)
            pos = stop + 1
            local c = s:sub(stop, stop)
            if c == '"' then return table.concat(parts) end
            assert(c == '\\')
            local esc = s:sub(pos, pos)
            pos = pos + 1
            if esc == 'u' then
                local n = hex()
                if n >= 55296 and n <= 56319 then
                    assert(s:sub(pos, pos + 1) == '\\u')
                    pos = pos + 2
                    local low = hex()
                    assert(low >= 56320 and low <= 57343)
                    n = 65536 + (n - 55296) * 1024 + low - 56320
                end
                assert(n < 55296 or n > 57343)
                parts[#parts + 1] = utf8(n)
            else
                parts[#parts + 1] = assert(escapes[esc])
            end
        end
    end
    -- The player and global lists share one VM budget. Match only complete
    -- compact rows; other field orders, escapes and extra fields fall back to
    -- the normal JSON parser without advancing pos.
    local function steam_row()
        local api, flag, time, after = s:match('^{"apiname":"([^"\\%c]+)","achieved":([01]),"unlocktime":(%d+)()', pos)
        local row
        if api and #time <= 15 and not time:match('^0%d') then
            row = {apiname = api, achieved = tonumber(flag), unlocktime = tonumber(time)}
            if s:sub(after, after) == '}' then
                pos = after + 1
                return row
            end
            local name, desc, stop = s:match('^,"name":"([^"\\%c]*)","description":"([^"\\%c]*)"}()', after)
            if name then
                row.name, row.description, pos = name, desc, stop
                return row
            end
        else
            local name, next_pos = s:match('^{"name":"([^"\\%c]+)"()', pos)
            if not name then return nil end
            row, after = {name = name}, next_pos
        end
        local pct, stop = s:match('^,"percent":([%d%.]+)}()', after)
        if pct and #pct <= 24 and not pct:match('^0%d') and (pct:match('^%d+$') or pct:match('^%d+%.%d+$')) then
            row.percent, pos = tonumber(pct), stop
            return row
        end
    end
    local function value(depth)
        assert(depth <= 16)
        local c = peek()
        if c == '"' then return quoted() end
        if c == '{' or c == '[' then
            local result, close = {}, c == '{' and '}' or ']'
            pos = pos + 1
            if peek() ~= close then
                local seen = c == '{' and {}
                while true do
                    if seen then
                        assert(peek() == '"')
                        local key = quoted()
                        assert(not seen[key] and peek() == ':')
                        seen[key] = true
                        pos = pos + 1
                        local v = value(depth + 1)
                        if v ~= null then result[key] = v end
                    else
                        -- Keep null array slots so ipairs reaches later elements.
                        local row = depth <= 14 and steam_row()
                        result[#result + 1] = row or value(depth + 1)
                    end
                    local delimiter = s:sub(pos, pos)
                    if delimiter <= ' ' then delimiter = peek() end
                    if delimiter == close then break end
                    assert(delimiter == ',')
                    pos = pos + 1
                end
            end
            pos = pos + 1
            return result
        end
        local token = assert(s:match('^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local number = assert(tonumber(token))
        assert(math.abs(number) < math.huge)
        return number
    end
    local result = value(0)
    assert(peek() == '')
    return result
end

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', [string.char(127)] = '\\u007f'}
for i = 0, 31 do ESC_MAP[string.char(i)] = string.format('\\u%04x', i) end

-- Only encode locally built objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    table.sort(out) -- Canonical order for bounded local records used as write identities.
    return '{' .. table.concat(out, ',') .. '}'
end

-- Non-cryptographic fingerprint of the complete canonical value. Both
-- rolling products stay below Lua's exact integer limit (2^53).
local function digest(data)
    local text = encode(data)
    local a, b = 0, 0
    for i = 1, #text do
        local byte = text:byte(i)
        a = (a * 257 + byte) % 2147483647
        b = (b * 65599 + byte) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

local function object(value)
    return type(value) == 'table' and value ~= null
end

-- Blood serializes HttpsResponse.body as a compact byte vector. Decoding a
-- full JSON number per byte exhausts the VM budget even on ordinary replies.
-- Only fast-path that exact envelope; use the audited decoder for the JSON.
local byte_chars = {}
for i = 0, 255 do byte_chars[tostring(i) .. ','] = string.char(i) end

-- Dense batches can exhaust the VM before the byte ceiling. Include commas
-- inside strings in this conservative bound, never save a partial batch.
local function dense(raw)
    local pos = 0
    for i = 1, 769 do
        pos = raw:find(',', pos + 1, true)
        if not pos then return false end
    end
    return true
end

local function http_reply(raw)
    local status = raw:match('^{"status_code":(%d%d%d),') or raw:match('^{"status":(%d%d%d),')
    if status and status ~= '200' then return {status_code = tonumber(status)} end
    local start = raw:match('^{"status_code":200,"body":%[()')
    if start and raw:sub(-2) == ']}' then
        if #raw > 32768 then return {too_large = true} end
        if start == #raw - 1 then return {status_code = 200, body = ''} end
        local bytes = raw:sub(start, -3) .. ','
        local text, count = bytes:gsub('%d%d?%d?,', byte_chars)
        -- Unmatched separators, noncanonical numbers and out-of-range bytes
        -- leave extra characters instead of producing one byte per token.
        assert(#text == count)
        if dense(text) then return {too_large = true} end
        return {status_code = 200, body = text}
    end
    if #raw > 65536 then return {too_large = true} end
    if dense(raw) then return {too_large = true} end
    return decode(raw)
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(method == 'http.request' and http_reply or decode, raw)
    if not parsed or not object(result) then return nil end
    if method ~= 'http.request' and (result.error or result.ok == false) then return nil end
    return result
end

local function get(url, provider)
    local reply = rpc('http.request', {url = url, provider = provider, max_response_bytes = 65536})
    if not reply then return nil, 'request_failed' end
    if reply.too_large then return nil, 'response_too_large' end
    local status = reply.status_code or reply.status
    if status == 429 then return nil, 'rate_limited' end
    if status ~= 200 or reply.error or reply.ok == false then return nil, 'http_error' end
    local body = reply.body
    if object(body) and type(body[1]) == 'number' then
        local bytes = {}
        for i, byte in ipairs(body) do
            if type(byte) ~= 'number' or byte % 1 ~= 0 or byte < 0 or byte > 255 then
                return nil, 'invalid_response'
            end
            bytes[i] = string.char(byte)
        end
        body = table.concat(bytes)
    end
    if type(body) == 'string' then
        local ok, parsed = pcall(decode, body)
        if not ok then return nil, 'invalid_response' end
        body = parsed
    end
    if not object(body) or body.error or body.success == false or body.success == 0 then
        return nil, 'invalid_response'
    end
    return body
end

local function integer(n)
    return type(n) == 'number' and n >= 0 and n <= 9007199254740991 and n % 1 == 0
end

local function decimal(id)
    if integer(id) and id > 0 then return encode(id) end
    if type(id) == 'string' and #id <= 20 and id:match('^[1-9]%d*$') then return id end
end

-- The host may name the destination plugin on the event envelope. Only
-- nested source records always use plugin_id as store provenance.
local function params(raw)
    local p = decode(raw)
    if p.plugin_id == 'success-story' then p.plugin_id = nil end
    return p
end

local function game_id(p)
    if p.game ~= nil and not object(p.game) then return nil end
    local nested = p.game and p.game.id
    if nested ~= nil and p.game_id ~= nil and nested ~= p.game_id then return nil end
    local id = p.game_id or nested
    if integer(id) and id > 0 then return id end
end

local function lookup(id)
    local result = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
    if result and object(result.games) then
        for _, row in ipairs(result.games) do
            if object(row) and row.id == id then return row end
        end
    end
end

-- Cut only at a UTF-8 boundary. The byte limit also bounds escaping and storage.
local function prefix(text, limit)
    if #text <= limit then return text end
    while limit > 0 and text:byte(limit + 1) >= 128 and text:byte(limit + 1) < 192 do
        limit = limit - 1
    end
    return text:sub(1, limit)
end

-- Match the slot guard even when a scheme occurs inside otherwise plain text.
local function strip_schemes(text)
    if not text:find(':', 1, true) then return text end
    return text:gsub('[Jj][Aa][Vv][Aa][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
        :gsub('[Vv][Bb][Ss][Cc][Rr][Ii][Pp][Tt]:', ' ')
        :gsub('[Dd][Aa][Tt][Aa]:[Tt][Ee][Xx][Tt]/[Hh][Tt][Mm][Ll]', ' ')
end

local function finish(p, id, reason)
    rpc('jobs.progress', {job_id = p.job_id, game_id = id, percent = 100, status = reason or 'updated'})
    return encode({ok = not reason, cached = not reason, error = reason})
end

local function ui(slot, component, payload)
    return encode({slot = slot, component = component, payload = payload})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return '{"ok":true,"skipped":true}' end

local SECTION = 'details.success-story'
local routes = {
    steam = function(game, user)
        return 'https://api.steampowered.com/ISteamUserStats/GetPlayerAchievements/v1/?appid='
            .. game .. '&steamid=' .. user .. '&l=english'
    end,
    gog = function(game, user)
        return 'https://gameplay.gog.com/clients/' .. game .. '/users/' .. user .. '/achievements'
    end,
    epic = function(game, user)
        return 'https://api.epicgames.dev/achievements/v1/' .. game .. '/users/' .. user .. '/achievements'
    end,
    retroachievements = function(game, user)
        return 'https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php?g=' .. game .. '&u=' .. user
    end
}

local function segment(value)
    if integer(value) then return decimal(value) end
    if type(value) == 'string' and #value <= 128 and value:match('^[%w_%-]+$') then return value end
end

local function source(row, wanted)
    if type(wanted) == 'string' then wanted = wanted:lower():gsub('%-library$', '') end
    local name = row.provider or row.plugin_id or row.source_plugin or row.store or row.source or row.primary_source
    if type(name) == 'string' then name = name:lower():gsub('%-library$', '') end
    if not name and (row.steam_appid or row.steam_app_id) then name = 'steam' end
    name = name or wanted
    if not routes[name] or (wanted and name ~= wanted) then return nil end
    local game = row.store_game_id or row.external_id
    if name == 'steam' then game = row.steam_appid or row.steam_app_id or game or row.appid end
    if name == 'epic' then game = row.deployment_id or game end
    if name == 'gog' then game = row.client_id or game end
    if name == 'retroachievements' then game = row.ra_game_id or game end
    if name == 'steam' or name == 'retroachievements' then game = decimal(game) end
    game = segment(game)
    if game then return name, game end
end

local function target(p, id)
    local provider, game = source(p)
    if provider then return provider, game end
    -- An explicit claim that failed validation must not select another game.
    if p.store_game_id ~= nil or p.external_id ~= nil or p.steam_appid ~= nil or p.steam_app_id ~= nil
        or p.client_id ~= nil or p.deployment_id ~= nil or p.ra_game_id ~= nil or p.appid ~= nil then
        return nil
    end
    local row = p.game or p
    if row == p and not p.sources then
        row = lookup(id)
    end
    if not row then return nil end
    provider, game = source(row, p.provider)
    if provider then return provider, game end
    if object(row.sources) then
        for _, entry in ipairs(row.sources) do
            if object(entry) and (not entry.game_id or entry.game_id == id) then
                provider, game = source(entry, p.provider)
                if provider then return provider, game end
            end
        end
    end
end

local function title(value)
    if type(value) ~= 'string' then return nil end
    local text = prefix(value, 96)
    if text == '' then return nil end
    if text:match('^[%w_]+$') then return text end
    if not text:find('[<>%c:]') and not text:find('  ', 1, true)
        and text:sub(1, 1) ~= ' ' and text:sub(-1) ~= ' ' then return text end
    text = strip_schemes(text):gsub('[<>%c]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if text ~= '' then return text end
end

local function timestamp(value)
    if value == nil then return nil end
    if type(value) == 'string' and value:match('^%d+$') then value = tonumber(value) end
    if integer(value) and value > 0 then return value end
    if type(value) == 'string' and #value <= 35 and value:match('^%d%d%d%d%-%d%d%-%d%d[ T]%d%d:%d%d:%d%d[%d%.Z:+%-]*$') then
        return value
    end
end

local function rate(n)
    if n == nil then return nil end
    if type(n) == 'string' then n = tonumber(n) end
    if type(n) == 'number' and n >= 0 and n <= 100 then return n end
end

local function local_rate(row)
    return rate(row.percent) or rate(row.rarity) or rate(row.unlockPercentage) or rate(row.rarity_percent)
end

local function rarity(row, players, global)
    local pct = local_rate(row) or rate(global[row.apiname])
    if not pct and players and players > 0 and integer(row.NumAwarded) then
        pct = rate(100 * row.NumAwarded / players)
    end
    if not pct then return 'unknown' end
    if pct <= 3 then return 'ultra-rare', pct end
    if pct <= 10 then return 'rare', pct end
    return 'common', pct
end

local function unlock(provider, row)
    local when = timestamp(row.unlocktime) or timestamp(row.date_unlocked) or timestamp(row.unlockTime)
        or timestamp(row.unlockTimestamp) or timestamp(row.DateEarned) or timestamp(row.DateEarnedHardcore)
        or timestamp(row.unlocked_at) or timestamp(row.unlockedAt)
    local flag = row.achieved
    if flag == nil then flag = row.unlocked end
    if flag == nil then flag = row.isUnlocked end
    if flag == true or flag == 1 then return true, when end
    if flag == false or flag == 0 then return false end
    if flag ~= nil or provider == 'steam' then return nil end
    if when or (provider == 'epic' and row.progress == 100) then return true, when end
    return false
end

-- Constant-width insertion keeps the two leaderboards linear in achievement count.
local function rank(list, entry, field, ascending)
    local pos = 1
    while list[pos] do
        local a, b = entry[field], list[pos][field]
        if a ~= b and type(a) == type(b) then
            if (a < b) == ascending then break end
        elseif entry.title < list[pos].title then
            break
        end
        pos = pos + 1
    end
    if pos <= 3 then
        table.insert(list, pos, entry)
        list[4] = nil
    end
end

local function summarize(provider, body, rows, global)
    local data = {total = 0, unlocked = 0, tiers = {common = 0, rare = 0, ['ultra-rare'] = 0, unknown = 0}}
    local recent, rarest, seen = {}, {}, {}
    local players = body.NumDistinctPlayersCasual or body.NumDistinctPlayers
    if not integer(players) then players = nil end
    for key, row in pairs(rows) do
        if not object(row) then return nil end
        local code = row.apiname or row.achievement_id or row.achievementId or row.ID or row.id
        if provider == 'retroachievements' then code = code or key end
        local name = title(row.displayName or row.name or row.Title or row.title) or title(code) or decimal(code)
        if code ~= nil then
            if seen[code] or (type(code) ~= 'string' and not integer(code)) then return nil end
            seen[code] = true
        end
        local earned, when = unlock(provider, row)
        if not name or earned == nil then return nil end
        data.total = data.total + 1
        if earned then
            data.unlocked = data.unlocked + 1
            local tier, pct = rarity(row, players, global)
            data.tiers[tier] = data.tiers[tier] + 1
            local item = {title = name, tier = tier, unlocked_at = when}
            if pct then
                item.rarity_bp = math.floor(pct * 100 + 0.5)
                rank(rarest, item, 'rarity_bp', true)
            end
            if when then rank(recent, item, 'unlocked_at', false) end
        end
    end
    local expected = body.NumAchievements or body.total_count or body.totalCount
    if expected and expected ~= data.total then return nil end
    data.platinum = data.total > 0 and data.unlocked == data.total
    data.percentage = math.floor(100 * data.unlocked / math.max(1, data.total))
    if #recent > 0 then data.recent = recent end
    if #rarest > 0 then data.rarest = rarest end
    return data
end

local function steam_rates(game, rows)
    local rates = {}
    for _, row in ipairs(rows) do
        if object(row) and (row.achieved == 1 or row.achieved == true) and not local_rate(row) then
            local body, reason = get('https://api.steampowered.com/ISteamUserStats/GetGlobalAchievementPercentagesForApp/v2/?gameid=' .. game)
            if not body then return nil, reason end
            local stats = body.achievementpercentages
            if not object(stats) or not object(stats.achievements) then return nil, 'invalid_response' end
            for _, item in ipairs(stats.achievements) do
                if object(item) and type(item.name) == 'string' then rates[item.name] = rate(item.percent) end
            end
            break
        end
    end
    return rates
end

local function fetch(provider, game)
    -- Account identifiers only; the parent owns credentials and signs the GET.
    local auth = rpc('auth.request', {provider = provider, interactive = false})
    if not auth or auth.authenticated == false then return nil, 'auth_required' end
    local user = segment(auth.user_id or auth.steamid or auth.product_user_id or auth.username)
    if not user then return nil, 'auth_required' end
    local body, reason = get(routes[provider](game, user), provider)
    if not body then return nil, reason end
    local rows, rates = body.achievements or body.items or body.Achievements or body.playerAchievements, {}
    if provider == 'steam' then
        local stats = body.playerstats
        if not object(stats) or stats.success == false or (stats.steamID and stats.steamID ~= user) then
            return nil, 'invalid_response'
        end
        rows = stats.achievements
        if object(rows) then
            rates, reason = steam_rates(game, rows)
            if not rates then return nil, reason end
        end
    end
    if not object(rows) or body.has_more or body.truncated then return nil, 'invalid_response' end
    local data = summarize(provider, body, rows, rates)
    if not data then return nil, 'invalid_response' end
    return data
end

local function refresh(p)
    local id = game_id(p)
    if not id then return '{"ok":false,"error":"invalid_game"}' end
    local provider, game = target(p, id)
    if not provider then return '{"ok":true,"skipped":true}' end
    local data, reason = fetch(provider, game)
    if not data then return finish(p, id, reason) end
    data.game_id, data.provider, data.store_game_id = id, provider, game
    local key = 'success-story:' .. encode(id)
    local saved = rpc('kv.set', {key = key, value = data, idempotency_key = key .. ':' .. digest(data)})
    if not saved then return finish(p, id, 'cache_failed') end
    return finish(p, id)
end

function metadata_resolve(raw) return refresh(params(raw)) end
function job_run(raw) return refresh(params(raw)) end
function action_invoke(raw)
    local p = params(raw)
    if (p.action or p.action_id or p.id) ~= 'success-story.refresh' then
        return '{"ok":false,"error":"unknown_action"}'
    end
    return refresh(p)
end

local function highlights(data)
    local items = {}
    local function add(rows, label)
        if not object(rows) then return end
        for i, row in ipairs(rows) do
            if i > 3 then break end
            if object(row) and title(row.title) then
                local when = timestamp(row.unlocked_at)
                local date = type(when) == 'number' and encode(when) or when
                items[#items + 1] = {title = title(row.title), subtitle = label .. ' · ' .. (title(row.tier) or 'unknown'), meta = date}
            end
        end
    end
    add(data.recent, 'Recent')
    add(data.rarest, 'Rarest')
    if #items > 0 then return items end
end

function ui_resolve(raw)
    local p = params(raw)
    local slot = p.slot
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'success-story.refresh', label = 'Refresh achievements'}}})
    end
    if slot == 'settings.success-story' then
        return ui(slot, 'metadata-rows', {rows = {{label = 'Sources', value = 'Steam, GOG, Epic, RetroAchievements'},
            {label = 'Rarity', value = 'Rare ≤10% · Ultra-rare ≤3%'}}})
    end
    if slot == 'game.section' then slot = SECTION end
    if slot ~= SECTION and slot ~= 'game.badges' and slot ~= 'fullscreen.game' then return 'null' end
    local id = game_id(p)
    if not id then return 'null' end
    local result = rpc('kv.get', {key = 'success-story:' .. encode(id)})
    local data = result and result.value
    if not object(data) or data.game_id ~= id or not integer(data.total) or data.total == 0
        or not integer(data.unlocked) or data.unlocked > data.total then return 'null' end
    local provider, game = source(p.game or p)
    if provider and (provider ~= data.provider or game ~= data.store_game_id) then return 'null' end
    local counts = encode(data.unlocked) .. '/' .. encode(data.total)
    local pct = encode(math.floor(100 * data.unlocked / data.total)) .. '%'
    if slot == 'game.badges' then
        local label = data.unlocked == data.total and '100%' or counts
        return ui(slot, 'badges', {badges = {{label = label}}})
    end
    if slot == 'fullscreen.game' then
        return ui(slot, 'cards', {cards = {{title = 'Achievements', subtitle = counts .. ' unlocked', badge = pct}}})
    end
    local items = highlights(data)
    if p.component == 'list' then
        if not items then return 'null' end
        return ui(slot, 'list', {items = items})
    end
    return ui(slot, 'progress', {label = 'Achievements · ' .. pct, current = data.unlocked,
        total = data.total, unit = 'achievements', items = items})
end
