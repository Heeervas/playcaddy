-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 1048576 -- one message of the host
local null, array = {}, {}
local function list() return setmetatable({}, array) end
local function is_list(v) return getmetatable(v) == array end
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function decode(s)
    assert(type(s) == 'string' and #s <= MAX_JSON)
    local pos, sub, find = 1, string.sub, string.find
    local function peek()
        local c = sub(s, pos, pos)
        if c > ' ' then return c end
        pos = find(s, '[^ \r\n\t]', pos) or #s + 1
        return sub(s, pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts
        pos = pos + 1
        while true do
            local stop = assert(find(s, '["\\%c]', pos))
            local text, c = sub(s, pos, stop - 1), sub(s, stop, stop)
            pos = stop + 1
            if not parts and c == '"' then return text end
            parts = parts or {}
            parts[#parts + 1] = text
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
                    local delimiter = peek()
                    if delimiter == close then break end
                    assert(delimiter == ',')
                    pos = pos + 1
                end
            end
            pos = pos + 1
            if c == '[' then setmetatable(result, array) end
            return result
        end
        local token = assert(s:match('^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        if #token <= 16 and token:match('^[1-9]%d*$') then return tonumber(token) end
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

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', [string.char(127)] = '\\u007f'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end

-- Only encode locally built objects, lists, strings, booleans and integers.
local encoded_fields = {}
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 or is_list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do
        -- Object keys are the plugin's fixed vocabulary, not user data.
        encoded_fields[k] = encoded_fields[k] or encode(k) .. ':'
        out[#out + 1] = encoded_fields[k] .. encode(item)
    end
    table.sort(out) -- Stable field order for write identities (fixed-size objects).
    return '{' .. table.concat(out, ',') .. '}'
end

-- `once` names a write, so that the same one repeated by a job changes nothing.
local function rpc(method, args, once)
    if once then args.idempotency_key = 'gamepass-catalog:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.ok == false then return nil end
    return result
end

local function record(v)
    return type(v) == 'table' and v ~= null and not is_list(v)
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    not_read = 'No se pudo leer el catálogo de Game Pass',
    wait = 'Microsoft pide esperar un poco antes de volver a mirar el catálogo de Game Pass',
    not_understood = 'El catálogo de Game Pass llegó con un formato que no se entiende',
    not_saved = 'No se pudo guardar el catálogo de Game Pass',
    unknown_action = 'Game Pass no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

local function document(v)
    if type(v) ~= 'string' then return nil end
    local ok, parsed = pcall(decode, v)
    if ok then return parsed end
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function metadata_resolve() return 'null' end
function job_run() return failure('unknown_action') end

-- Microsoft's lists for PC: the first says what is included, the other two add to it.
local URL = 'https://catalog.gamepass.com/sigls/v2?language=es-ES&market=ES&id='
local PC = '609d944c-d395-4c0a-9ea4-e9f39b52c1ad'
local LEAVING = 'cc7fc951-d00f-410e-9e02-5e4628e04163'
local EA = '1d33fbb9-b895-4732-a8ca-a55c8b99fa2c'

local function valid_product(id)
    return type(id) == 'string' and #id == 12 and not id:find('[^A-Z0-9]')
end

local function catalog(id)
    local reply = rpc('http.request', {url = URL .. id, timeout_ms = 10000, max_response_bytes = 900000})
    if not reply then return nil, 'not_read' end
    if reply.status_code == 429 then return nil, 'wait' end
    if reply.status_code ~= 200 then return nil, 'not_read' end
    local rows, ids = document(reply.body), {}
    if not is_list(rows) then return nil, 'not_understood' end
    for i, row in ipairs(rows) do
        if record(row) and valid_product(row.id) then
            ids[#ids + 1] = row.id
        elseif i ~= 1 or not record(row) or row.siglId ~= id then
            -- Only the first row may be something else: it describes the list.
            return nil, 'not_understood'
        end
    end
    return ids
end

local function pack(ids) return ',' .. table.concat(ids, ',') .. ',' end
local function contains(ids, id) return type(ids) == 'string' and ids:find(',' .. id .. ',', 1, true) ~= nil end

-- One value takes the place of the whole catalog, and only when all three lists were read.
local function refresh(p)
    local lists = {}
    for i, id in ipairs({PC, LEAVING, EA}) do
        local ids, code = catalog(id)
        if not ids then return failure(code) end
        lists[i] = ids
    end
    if #lists[1] == 0 then return failure('not_understood') end
    local value = {at = p.generated_at, count = #lists[1], leaving_count = #lists[2],
        included = pack(lists[1]), leaving = pack(lists[2]), ea = pack(lists[3])}
    if not rpc('kv.set', {key = 'catalog', value = value}, 'catalog:' .. encode(p.job_id or 0)) then return failure('not_saved') end
    return encode({ok = true, count = #lists[1]})
end

function library_sync(raw) return refresh(decode(raw)) end
function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'gamepass-catalog.refresh' then return failure('unknown_action') end
    return refresh(p)
end

local function load()
    local reply = rpc('kv.get', {key = 'catalog'})
    return reply and record(reply.value) and reply.value or nil
end

-- The catalog knows a game by its product. Playnite wrote it only in the games of the cloud library, as
-- "XCloudGame__9NBLGGH4R315"; the ones of a PC carry their package name, and titles are never compared.
local function product(game)
    for _, source in ipairs(record(game) and is_list(game.sources) and game.sources or {}) do
        local id = tostring(source.store_game_id):upper():gsub('^XCLOUDGAME__', '')
        if source.plugin_id:find('^xbox%-') and valid_product(id) then return id end
    end
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

local function settings()
    local stored = load()
    local rows = {{label = 'Última actualización del catálogo', value = day(stored and stored.at)}}
    if stored then
        rows[2] = {label = 'Juegos incluidos en PC Game Pass', value = encode(stored.count)}
        rows[3] = {label = 'Se van pronto', value = encode(stored.leaving_count)}
    end
    return {rows = rows}
end

local function badges(stored, id)
    local out = {{label = 'Game Pass', tone = 'accent'}}
    if contains(stored.leaving, id) then out[2] = {label = 'Se va pronto de Game Pass', tone = 'warning'} end
    return {badges = out}
end

local function details(stored, id)
    local rows = {{label = 'PC Game Pass', value = contains(stored.leaving, id) and 'Incluido, pero se va pronto' or 'Incluido'}}
    if contains(stored.ea, id) then rows[2] = {label = 'Llega con', value = 'EA Play'} end
    return {rows = rows}
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'settings.gamepass-catalog' then
        component, payload = 'metadata-rows', settings()
    elseif p.slot == 'game.context_actions' then
        component, payload = 'actions', {actions = {{id = 'gamepass-catalog.refresh', label = 'Actualizar el catálogo de Game Pass'}}}
    elseif p.slot == 'game.badges' or p.slot == 'details.details' then
        local id = product(p.game)
        local stored = id and load()
        if stored and contains(stored.included, id) then
            if p.slot == 'game.badges' then
                component, payload = 'badges', badges(stored, id)
            else
                component, payload = 'metadata-rows', details(stored, id)
            end
        end
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
