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
                        result[#result + 1] = value(depth + 1)
                    end
                    if peek() == close then break end
                    assert(peek() == ',')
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
for i = 0, 255 do byte_chars[tostring(i)] = string.char(i) end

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
        local text, count = bytes:gsub('(%d%d?%d?),', byte_chars)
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
    if p.plugin_id == 'steam-reviews' then p.plugin_id = nil end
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

local TTL_SECONDS = 86400
local SECTION = 'details.review-viewer'

-- A local game ID, unqualified appid, title or another store's numeric key is
-- never a Steam AppID. Reject conflicting claims rather than picking the first.
local function steam_id(p, id)
    local app, invalid
    local function accept(raw)
        if raw == nil then return end
        local value = decimal(raw)
        if not value or tonumber(value) > 4294967295 or (app and value ~= app) then
            invalid = true
        else
            app = value
        end
    end
    local function source(row)
        local store = row.plugin_id or row.source_plugin or row.store or row.source or row.primary_source or row.provider
        if type(store) == 'string' then store = store:lower() end
        if store == 'steam' or store == 'steam-library' then
            if row.game_id ~= nil and row.game_id ~= id then invalid = true end
            accept(row.store_game_id)
            accept(row.appid)
            accept(row.app_id)
        end
    end
    local function inspect(row)
        accept(row.steam_appid)
        accept(row.steam_app_id)
        source(row)
        if object(row.sources) then
            for _, item in ipairs(row.sources) do
                if object(item) then source(item) end
            end
        end
    end
    inspect(p)
    if p.game then inspect(p.game) end
    if not app and not invalid and not p.game and not (p.sources or p.store or p.source or p.provider
        or p.plugin_id or p.primary_source or p.source_plugin) then
        local row = lookup(id)
        if row then inspect(row) end
    end
    if not invalid then return app end
end

-- Consume markup once, never retry an unterminated tag from each opener.
local function plain(text, limit)
    if type(text) ~= 'string' then return '' end
    text = prefix(text, limit * 4)
    local parts, pos = {}, 1
    while pos <= #text do
        local start = text:find('[<%[]', pos)
        if not start then
            parts[#parts + 1] = text:sub(pos)
            break
        end
        parts[#parts + 1] = text:sub(pos, start - 1)
        local close = text:sub(start, start) == '<' and '>' or ']'
        local stop = text:find(close, start + 1, true)
        if not stop then break end
        parts[#parts + 1] = ' '
        pos = stop + 1
    end
    text = strip_schemes(table.concat(parts)):gsub('[>%c]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    return prefix(text, limit)
end

local function score(q)
    if not object(q) then return nil end
    local yes, no = q.total_positive, q.total_negative
    if not integer(yes) or not integer(no) or not integer(yes + no) then return nil end
    if q.total_reviews ~= nil and q.total_reviews ~= yes + no then return nil end
    local desc = plain(q.review_score_desc, 80)
    if yes + no > 0 and desc == '' then return nil end
    local pct = 0
    if yes + no > 0 then pct = math.floor(100 * yes / (yes + no) + 0.5) end
    return {review_score_desc = desc, total_positive = yes, total_negative = no, percentage = pct}
end

-- Stable top three by helpful votes. Do not retain authors, links or full reviews.
local function excerpts(reviews)
    local top = {}
    if not object(reviews) then return top end
    for _, row in ipairs(reviews) do
        if object(row) then
            local votes = integer(row.votes_up) and row.votes_up or 0
            local pos = 1
            while top[pos] and top[pos].votes_up >= votes do pos = pos + 1 end
            if pos <= 3 then
                local text = plain(row.review, 240)
                if text ~= '' then
                    table.insert(top, pos, {review = text, votes_up = votes})
                    top[4] = nil
                end
            end
        end
    end
    return top
end

local function now(p)
    if integer(p.now_ms) then return math.floor(p.now_ms / 1000) end
    if integer(p.now_s) then return p.now_s end
end

local function cached(key, app, time)
    local result = rpc('kv.get', {key = key})
    local data = result and result.value
    if not object(data) or data.appid ~= app or result.expired then return nil end
    -- With no sandbox clock the broker must enforce ttl_seconds. Never mix a
    -- timestamped lookup with an undated record or trust a future timestamp.
    if time and (not integer(data.fetched_at) or time < data.fetched_at or time - data.fetched_at >= TTL_SECONDS) then
        return nil
    end
    local summary = score(data)
    if summary then summary.reviews = excerpts(data.reviews) end
    return summary
end

local function refresh(p, force)
    local id = game_id(p)
    if not id then return '{"ok":false,"error":"invalid_game"}' end
    local app = steam_id(p, id)
    if not app then return '{"ok":true,"skipped":true}' end
    local key, time = 'steam-reviews:' .. app, now(p)
    if not force and cached(key, app, time) then return '{"ok":true,"cached":true}' end
    local body, reason = get('https://store.steampowered.com/appreviews/' .. app .. '?json=1&num_per_page=5')
    if not body then return finish(p, id, reason) end
    local data = score(body.query_summary)
    if not data or (body.success ~= 1 and body.success ~= true) then return finish(p, id, 'invalid_response') end
    data.appid, data.fetched_at = app, time
    if data.total_positive + data.total_negative > 0 then
        local top = excerpts(body.reviews)
        if #top > 0 then data.reviews = top end
    end
    local saved = rpc('kv.set', {key = key, value = data, ttl_seconds = TTL_SECONDS,
        idempotency_key = key .. ':' .. digest(data)})
    if not saved then return finish(p, id, 'cache_failed') end
    return finish(p, id)
end

function metadata_resolve(raw) return refresh(params(raw), false) end
function job_run(raw) return refresh(params(raw), false) end
function action_invoke(raw)
    local p = params(raw)
    if (p.action or p.action_id or p.id) ~= 'steam-reviews.refresh' then
        return '{"ok":false,"error":"unknown_action"}'
    end
    return refresh(p, true)
end

function ui_resolve(raw)
    local p = params(raw)
    local slot = p.slot
    if slot == 'settings.steam-reviews' then
        return ui(slot, 'metadata-rows', {rows = {{label = 'Source', value = 'Steam AppID only'},
            {label = 'Review cache', value = '24 hours; manual refresh bypasses cache'}}})
    end
    if slot == 'game.section' then slot = SECTION end
    if slot ~= SECTION and slot ~= 'game.badges' and slot ~= 'game.context_actions' then return 'null' end
    local id = game_id(p)
    local app = id and steam_id(p, id)
    if not app then return 'null' end
    if slot == 'game.context_actions' then
        return ui(slot, 'actions', {actions = {{id = 'steam-reviews.refresh', label = 'Refresh Steam reviews'}}})
    end
    local data = cached('steam-reviews:' .. app, app, now(p))
    if not data or data.total_positive + data.total_negative == 0 then return 'null' end
    local label = data.review_score_desc .. ' · ' .. encode(data.percentage) .. '%'
    if slot == 'game.badges' then return ui(slot, 'badges', {badges = {{label = label}}}) end
    local items = {{title = label, subtitle = encode(data.total_positive) .. ' positive · '
        .. encode(data.total_negative) .. ' negative'}}
    for _, review in ipairs(data.reviews) do
        items[#items + 1] = {title = review.review, meta = encode(review.votes_up) .. ' helpful'}
    end
    return ui(slot, 'list', {items = items})
end
