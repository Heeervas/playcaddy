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
    if once then args.idempotency_key = 'library-exporter:' .. once end
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.ok == false then return nil end
    return result
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    not_read = 'No se pudo leer tu biblioteca para exportarla',
    not_written = 'No se pudo escribir el archivo con tu biblioteca',
    not_queued = 'La exportación se quedó a medias, vuelve a intentarlo',
    unknown_action = 'Library Exporter no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return '{"ok":true}' end
function metadata_resolve() return 'null' end

-- Each button writes one file with one fixed name.
local FORMATS = {['library-exporter.export'] = 'csv', ['library-exporter.markdown'] = 'md', ['library-exporter.json'] = 'json'}
local HEADERS = {
    csv = 'Id,Nombre,Tienda,Instalado,Segundos jugados\r\n',
    md = '| Id | Nombre | Tienda | Instalado | Segundos jugados |\n| --- | --- | --- | --- | --- |\n',
    json = '['
}
local STORES = {['steam-library'] = 'Steam', ['epic-library'] = 'Epic', ['gog-library'] = 'GOG', ['ea-library'] = 'EA',
    ['ubisoft-library'] = 'Ubisoft', ['battlenet-library'] = 'Battle.net', ['xbox-library'] = 'Xbox',
    ['xbox-cloud'] = 'Xbox Cloud', ['playstation-library'] = 'PlayStation', amazon = 'Amazon', oculus = 'Oculus'}

-- Games of one job: about a third of its 10 million steps, so his 3,423 games take five jobs.
local PAGE = 700
local FIELDS = {'name', 'primary_source', 'is_installed', 'effective_playtime_s'}

local CONTROLS = '[%z\1-\9\11\12\14-\31\127]'

local function csv(text)
    -- Quoting alone does not stop spreadsheets from executing formulas.
    while text:sub(1, 3) == '\239\187\191' do text = text:sub(4) end
    text = text:gsub(CONTROLS, ' ')
    if text:find('^[%s%c]*[=+@%-\r]') then text = "'" .. text end
    return '"' .. text:gsub('"', '""') .. '"'
end

local function markdown(text)
    text = text:gsub(CONTROLS, ' '):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')
    return (text:gsub('([\\|%[%]_*`~])', '\\%1'):gsub('[\r\n]+', ' '))
end

local function row(game, format)
    local name, store = game.name or '', STORES[game.primary_source] or game.primary_source or ''
    local installed, seconds = game.is_installed == true, game.effective_playtime_s or 0
    if format == 'json' then
        return encode({id = game.id, name = name, source = store, installed = installed, playtime_s = seconds})
    end
    local escape = format == 'csv' and csv or markdown
    local fields = {encode(game.id), escape(name), escape(store), installed and 'Sí' or 'No', encode(seconds)}
    if format == 'csv' then return table.concat(fields, ',') .. '\r\n' end
    return '| ' .. table.concat(fields, ' | ') .. ' |\n'
end

-- `at` is where the export goes: {run, format, after, count, handle}. Hidden games and copies are exported too.
-- Only the app has the unfinished file; the next job carries the handle the app gave for it.
local function export_page(at, job_id, generated_at)
    local page = rpc('games.query', {after_id = at.after, limit = PAGE, fields = FIELDS, include_hidden = true})
    if not page or not is_list(page.games) then return failure('not_read') end
    local more, last = page.has_more == true, page.games[#page.games]
    if more and (not last or last.id <= at.after) then return failure('not_read') end

    local parts = {}
    if at.count == 0 then parts[1] = HEADERS[at.format] end
    for i, game in ipairs(page.games) do
        if at.format == 'json' and at.count + i > 1 then parts[#parts + 1] = ',' end
        parts[#parts + 1] = row(game, at.format)
    end
    if at.format == 'json' and not more then parts[#parts + 1] = ']' end

    local path, step = 'library.' .. at.format, at.run .. ':' .. encode(at.after)
    local written = rpc('fs.write', {scope = 'exports', path = path, atomic = true, content = table.concat(parts),
        handle = at.handle, row_offset = at.count, final = not more}, 'write:' .. step)
    if not written or (more and type(written.handle) ~= 'string') then return failure('not_written') end

    local count = at.count + #page.games
    if more then
        rpc('jobs.progress', {job_id = job_id, current = count, total = page.total, status = 'Exportando tu biblioteca'})
        local following = {run = at.run, format = at.format, after = last.id, count = count, handle = written.handle}
        if not rpc('jobs.enqueue', {kind = 'export-page', payload = following}, 'page:' .. step) then
            return failure('not_queued')
        end
        return encode({ok = true, count = count})
    end
    -- The file is already there: not being able to note it down is not a failure.
    rpc('kv.set', {key = 'last_export', value = {path = path, count = count, at = generated_at}}, 'last:' .. at.run)
    return encode({ok = true, count = count, path = path})
end

function action_invoke(raw)
    local p = decode(raw)
    local format = FORMATS[p.action_id]
    if not format then return failure('unknown_action') end
    return export_page({run = tostring(p.request_id), format = format, after = 0, count = 0}, p.job_id, p.generated_at)
end

function job_run(raw)
    local p = decode(raw)
    if p.kind ~= 'export-page' then return failure('unknown_action') end
    return export_page(p.payload, p.job_id, p.generated_at)
end

local function settings()
    local reply = rpc('kv.get', {key = 'last_export'})
    local last = reply and reply.value
    if type(last) ~= 'table' or last == null then
        return {rows = {{label = 'Última exportación', value = 'Nunca'}}}
    end
    local year, month, date = tostring(last.at):match('^(%d+)%-(%d+)%-(%d+)')
    return {rows = {
        {label = 'Última exportación', value = year and date .. '/' .. month .. '/' .. year or 'Sin fecha'},
        {label = 'Archivo', value = last.path},
        {label = 'Juegos exportados', value = encode(last.count)},
    }}
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = 'library-exporter.export', label = 'Exportar toda la biblioteca a CSV'}}}
    elseif p.slot == 'settings.library-exporter' then
        component, payload = 'metadata-rows', settings()
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
