local PLUGIN = 'simple-game-import'

-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 131072
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }
local valid_escapes = { ['\\"'] = '"', ['\\\\'] = '\\', ['\\/'] = '/', ['\\b'] = '\b',
    ['\\f'] = '\f', ['\\n'] = '\n', ['\\r'] = '\r', ['\\t'] = '\t' }

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function simple_escape(c) return assert(escapes[c]) end

-- Decode one value starting at `pos`; return it with the position after it.
-- The VM charges about 9 steps per byte for a set like ["\\%c] but 1 for a plain
-- find. `mark` remembers the next backslash, so no byte is searched for it twice.
local function decode_at(s, pos, mark)
    local find, sub, byte = string.find, string.sub, string.byte
    mark = mark or {slash = 0, ctrl = 0}
    local function peek()
        local c = sub(s, pos, pos)
        if c > ' ' then return c end
        pos = find(s, '[^ \r\n\t]', pos) or #s + 1
        return sub(s, pos, pos)
    end
    local function check_ctrl(start, stop)
        if mark.ctrl < start then mark.ctrl = find(s, '%c', start) or math.huge end
        while mark.ctrl < stop do
            assert(byte(s, mark.ctrl) >= 32)
            mark.ctrl = find(s, '%c', mark.ctrl + 1) or math.huge
        end
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function unicode()
        local n = hex()
        if n >= 55296 and n <= 56319 then
            assert(sub(s, pos, pos + 1) == '\\u')
            pos = pos + 2
            local low = hex()
            assert(low >= 56320 and low <= 57343)
            n = 65536 + (n - 55296) * 1024 + low - 56320
        end
        assert(n < 55296 or n > 57343)
        return utf8(n)
    end
    -- A quote ends the string unless an odd run of backslashes precedes it.
    local function closing_quote(from, quote)
        while true do
            if not quote then quote = assert(find(s, '"', from, true)) end
            if quote == from or byte(s, quote - 1) ~= 92 then return quote end
            local first = quote - 1
            while first > from and byte(s, first - 1) == 92 do first = first - 1 end
            if (quote - first) % 2 == 0 then return quote end
            quote = assert(find(s, '"', quote + 1, true))
        end
    end
    local function quoted()
        local start = pos + 1
        if mark.slash < start then mark.slash = find(s, '\\', start, true) or math.huge end
        local stop = find(s, '"', start, true)
        if stop and stop < mark.slash then
            check_ctrl(start, stop)
            pos = stop + 1
            return sub(s, start, stop - 1)
        end
        stop = closing_quote(start, stop)
        check_ctrl(start, stop)
        local text = sub(s, start, stop - 1)
        if not find(text, '\\u', 1, true) then
            pos = stop + 1
            local out, hits = text:gsub('\\.', valid_escapes)
            assert(#text - #out == hits)
            return out
        end
        local parts, n = {}, 0
        pos = start
        local slash = mark.slash
        while slash and slash < stop do
            if slash > pos then
                n = n + 1
                parts[n] = sub(s, pos, slash - 1)
            end
            local escape = sub(s, slash + 1, slash + 1)
            pos = slash + 2
            n = n + 1
            parts[n] = escapes[escape] or (assert(escape == 'u') and unicode())
            slash = find(s, '\\', pos, true)
        end
        if pos < stop then
            n = n + 1
            parts[n] = sub(s, pos, stop - 1)
        end
        pos = stop + 1
        mark.slash = slash or math.huge
        return table.concat(parts)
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
        if #token < 16 and token:find('^[1-9]%d*$') then return tonumber(token) end
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local number = assert(tonumber(token))
        assert(math.abs(number) < math.huge)
        return number
    end
    return value(0), pos
end

local function decode(s)
    assert(type(s) == 'string' and #s <= MAX_JSON)
    local result, pos = decode_at(s, 1)
    assert(not s:find('[^ \r\n\t]', pos))
    return result
end

local json_escape = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
for b = 0, 31 do
    local c = string.char(b)
    if not json_escape[c] then json_escape[c] = string.format('\\u%04x', b) end
end

-- Only encode locally built objects with literal keys, nonempty lists, strings,
-- booleans and integers.
local function encode(v)
    local kind = type(v)
    if kind == 'string' then
        -- Without control characters %q escapes exactly what JSON needs, almost for free.
        if not v:find('%c') then return string.format('%q', v) end
        return '"' .. v:gsub('["\\%c]', json_escape) .. '"'
    end
    if kind == 'number' then return string.format('%.0f', v) end
    if kind == 'boolean' then return tostring(v) end
    if v == null or v == nil then return 'null' end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = '"' .. k .. '":' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function positive_id(v)
    return (type(v) == 'number' and v > 0 and v <= 9007199254740991 and v == math.floor(v))
        or (type(v) == 'string' and #v > 0)
end

local function write_ok(method, res)
    if res == true then return true end
    if type(res) ~= 'table' or res == null or #res > 0 then return false end
    if res.error ~= nil or res.ok == false or res.success == false or res.accepted == false
        or res.imported == false or res.saved == false or res.stored == false or res.queued == false then
        return false
    end
    if res.status_code ~= nil and (type(res.status_code) ~= 'number' or res.status_code < 200 or res.status_code >= 300) then
        return false
    end
    if type(res.status) == 'number' and (res.status < 200 or res.status >= 300) then
        return false
    end
    if res.status_code ~= nil or type(res.status) == 'number' then return true end
    if res.ok == true or res.success == true then return true end
    if method == 'games.propose' then
        return res.accepted == true or positive_id(res.game_id) or positive_id(res.id)
    elseif method == 'jobs.enqueue' then
        return res.queued == true or res.accepted == true or positive_id(res.job_id) or positive_id(res.id)
    elseif method == 'kv.set' then
        return res.stored == true or res.saved == true
    end
    return false
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok or type(raw) ~= 'string' then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or #result > 0 then return nil end
    if result.error ~= nil or result.ok == false then return nil end
    if result.status_code ~= nil and (type(result.status_code) ~= 'number' or result.status_code < 200 or result.status_code >= 300) then
        return nil
    end
    if type(result.status) == 'number' and (result.status < 200 or result.status >= 300) then
        return nil
    end
    return result
end

local function rpc_write(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok or type(raw) ~= 'string' then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or not write_ok(method, result) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function nonneg_int(n, limit)
    return type(n) == 'number' and n >= 0 and n <= limit and n % 1 == 0
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local NOT_READABLE, NOT_KEPT = 'No se pudo leer la lista de juegos', 'No se pudo guardar por dónde iba la importación'
local said = {
    missing_list = 'Todavía no hay forma de elegir desde aquí el archivo con la lista de juegos',
    invalid_path = 'El archivo de la lista tiene que estar en la carpeta de importación',
    unknown_format = 'La lista de juegos tiene que ser un archivo CSV, de texto o JSON',
    file_too_large = 'La lista de juegos es demasiado grande, divídela en varias de 200 juegos como mucho',
    malformed_csv = 'La lista de juegos tiene unas comillas sin cerrar o mal puestas',
    malformed_json = 'La lista de juegos no es un JSON correcto',
    missing_title_column = 'A la lista de juegos le falta la columna con el título',
    duplicate_column = 'La lista de juegos tiene una columna repetida',
    file_changed = 'La lista de juegos cambió mientras se importaba, vuelve a empezar',
    proposal_failed = 'Hay juegos de la lista que no se pudieron añadir',
    enqueue_failed = 'La importación se quedó a medias, vuelve a intentarlo',
    read_failed = NOT_READABLE,
    partial_file = NOT_READABLE,
    invalid_header = NOT_READABLE,
    state_failed = NOT_KEPT,
    invalid_job = 'Simple Game Import no entendió lo que se le pidió',
    unknown_action = 'Simple Game Import no conoce esa acción',
}
said.content_too_large, said.too_many_rows = said.file_too_large, said.file_too_large
said.expected_json_array, said.missing_request_id = said.malformed_json, said.invalid_job
said.unknown_job = said.unknown_action

local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
end

local function hex8(n)
    local hi = math.floor(n / 65536)
    return string.format('%04x%04x', hi, n - hi * 65536)
end

-- Deterministic byte-order-sensitive 64-bit hex digest (exact 53-bit f64 math,
-- 12-byte unrolled with one modulo per accumulator per block).
local function digest16(s)
    local byte, len = string.byte, #s
    local h1 = (2166136261 + len * 2654435761) % 2147483647
    local h2 = (1735928559 + len * 2246822519) % 2147483629
    local i, limit = 1, len - 11
    while i <= limit do
        local a, b, c, d, e, f, g, h, j, k, l, m = byte(s, i, i + 11)
        local w1 = a + b * 256 + c * 65536 + d * 16777216
        local w2 = e + f * 256 + g * 65536 + h * 16777216
        local w3 = j + k * 256 + l * 65536 + m * 16777216
        h1 = (((h1 * 131 + w1) * 131 + w2) * 131 + w3) % 2147483647
        h2 = (((h2 * 137 + w3) * 137 + w2) * 137 + w1) % 2147483629
        i = i + 12
    end
    while i <= len do
        local x = byte(s, i)
        h1 = (h1 * 131 + x + 1) % 2147483647
        h2 = (h2 * 137 + x + 3) % 2147483629
        i = i + 1
    end
    h1 = (h1 * 65521 + h2 + len) % 2147483647
    h2 = (h2 * 65519 + h1 + len * 17) % 2147483629
    return hex8(h1) .. hex8(h2)
end

-- Length prefixes keep ("a:b", "c") and ("a", "b:c") from sharing a digest.
local function operation(...)
    local parts = {...}
    for i, part in ipairs(parts) do
        local text = type(part) == 'string' and part or encode(part)
        parts[i] = #text .. ':' .. text
    end
    return PLUGIN .. '/' .. table.concat(parts, '/')
end

local function compact_key(kind, ...)
    return PLUGIN .. '/' .. kind .. '/' .. digest16(operation(kind, ...))
end

-- Returns {} for an unset key and nil when the store cannot be read.
local function load(key)
    local reply = rpc('kv.get', {key = key})
    if type(reply) ~= 'table' then return nil end
    return type(reply.value) == 'table' and reply.value or {}
end

-- `previous` is the value just loaded. Its revision makes every write a new
-- operation, so changing a setting from A to B and back to A is never dropped.
local function save(key, value, previous)
    value.rev = (previous.rev or 0) + 1
    return rpc_write('kv.set', {key = key, value = value, idempotency_key = compact_key('kv', key, value.rev)})
end

local function progress(job, id, percent, status)
    if job == nil then return end
    rpc('jobs.progress', {job_id = job, game_id = id, percent = percent, current = percent, total = 100, status = status})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return '{"ok":true}' end
function metadata_resolve() return 'null' end

-- Sized so that every full multi-page import stays comfortably inside the
-- 10-million-step and 16 MiB persistent-VM sandbox limits across all 20 pages.
local PAGE, MAX_SCAN, MAX_INLINE, MAX_FILE, MAX_ROWS, MAX_NOTES = 10, 200, 8192, 8192, 200, 10
local extensions = {csv = 'csv', tsv = 'csv', txt = 'lines', ndjson = 'lines', jsonl = 'lines', json = 'json'}
local columns = {title = 'title', name = 'title', platform = 'platform', source = 'source',
    install_dir = 'install_dir', install_directory = 'install_dir', executable = 'executable', exe = 'executable',
    play_uri = 'play_uri', uri = 'play_uri', tags = 'tags', playtime_minutes = 'playtime_minutes',
    playtime = 'playtime_minutes'}

local function set(words)
    local result = {}
    for word in words:gmatch('%S+') do result[word] = true end
    return result
end

-- Core refuses these at launch too. Refusing them here keeps an unlaunchable or
-- hostile entry out of the library.
local interpreters = set('cmd command powershell powershell_ise pwsh wscript cscript mshta bash sh zsh wsl wslhost '
    .. 'conhost wt rundll32 regsvr32 msiexec msbuild installutil certutil bitsadmin forfiles schtasks reg wmic '
    .. 'python pythonw py perl ruby node deno java javaw')
local schemes = set('steam com.epicgames.launcher uplay origin origin2 ea battlenet goggalaxy xbox ms-windows-store')
local reserved_devices = set('con prn aux nul conin$ conout$ clock$')

-- Linear O(n) front+back trim without backtracking (safe on 1,024+ space runs).
local function trim(s)
    local first = s:find('%S')
    if not first then return '' end
    local last = #s
    while last > first do
        local b = s:byte(last)
        if b > 32 then break end
        if b ~= 32 and b ~= 9 and b ~= 10 and b ~= 13 and b ~= 11 and b ~= 12 then break end
        last = last - 1
    end
    return s:sub(first, last)
end

-- Strict RFC 8259 JSON whitespace only (space, HT, LF, CR — never \f or \v).
local function skip_ws(s, pos)
    return s:find('[^ \r\n\t]', pos) or #s + 1
end

local function is_reserved_device(part)
    local base = part:lower()
    local tail = #base
    while tail > 0 do
        local b = base:byte(tail)
        if b ~= 46 and b ~= 32 then break end
        tail = tail - 1
    end
    base = base:sub(1, tail)
    local dot = base:find('.', 1, true)
    local stem = dot and base:sub(1, dot - 1) or base
    stem = trim(stem)
    if reserved_devices[stem] then return true end
    local prefix = stem:sub(1, 3)
    if prefix == 'com' or prefix == 'lpt' then
        local rest = stem:sub(4)
        if rest:match('^[0-9]$') or rest == '\194\185' or rest == '\194\178' or rest == '\194\179' then
            return true
        end
    end
    return false
end

-- Absent and blank fields are both nil. Anything but clean text is refused.
local function text(value, limit)
    if value == nil then return nil, true end
    if type(value) ~= 'string' or #value > limit or value:find('%c') then return nil, false end
    value = trim(value)
    if value:find('  ', 1, true) then value = value:gsub('  +', ' ') end
    return value ~= '' and value or nil, true
end

-- A plain Windows path without streams, devices, parent folders or shell syntax.
local function clean_path(value)
    if type(value) ~= 'string' or #value == 0 or #value > 1024 or value:find('[%c|&;`$<>^"%*%?{}]') then return nil end
    local path = trim(value):gsub('/', '\\')
    if path == '' or path:sub(1, 1) == '\\' or path:find('\\\\', 1, true) then return nil end
    local absolute = path:find('^%a:\\') ~= nil
    if absolute then
        if path:find(':', 3, true) then return nil end
    else
        if path:find(':', 1, true) then return nil end
    end
    local body = absolute and path:sub(4) or path
    if body == '' then return nil end
    for part in body:gmatch('[^\\]+') do
        local last = part:byte(#part)
        if part == '.' or part == '..' or last == 46 or last == 32 or is_reserved_device(part) then return nil end
    end
    return path, absolute
end

local function play_action(row)
    local directory, absolute
    if row.install_dir ~= nil and row.install_dir ~= '' then
        directory, absolute = clean_path(row.install_dir)
        if not directory or not absolute then return nil, 'unsafe_install_dir' end
        directory = directory:gsub('\\+$', '')
        if directory:find(':$') then return nil, 'unsafe_install_dir' end
    end
    if row.executable == nil or row.executable == '' then return directory end
    local program
    program, absolute = clean_path(row.executable)
    local stem = program and program:lower():match('([^\\]+)%.exe$')
    if not stem or interpreters[trim(stem)] then return nil, 'unsafe_executable' end
    if not absolute and not directory then return nil, 'missing_install_dir' end
    return directory, nil, absolute and program or '{InstallDir}\\' .. program
end

-- The same rules as Core's launcher: known schemes, no shell characters and `&`
-- only between query parameters.
local function valid_uri(uri)
    if type(uri) ~= 'string' or #uri > 2048 or uri:find('[^\33-\126]') or uri:find('[|;`$<>^\\"\']') then return false end
    local scheme, rest = uri:match('^(%a[%w%+%-%.]+):(.+)$')
    if not scheme or not schemes[scheme:lower()] then return false end
    local query = rest:find('?', 1, true) or #rest
    return not rest:sub(1, query):find('&', 1, true) and not rest:find('&&', 1, true)
end

local function tag_list(value)
    if value == nil or value == '' then return {} end
    if type(value) == 'string' then
        local list = {}
        for tag in value:gmatch('[^;|,]+') do list[#list + 1] = tag end
        value = list
    end
    if type(value) ~= 'table' or value[1] == nil and next(value) then return nil end
    local tags, seen = {}, {}
    for _, item in ipairs(value) do
        local tag, ok = text(item, 64)
        if not ok or #tags == 32 then return nil end
        if tag and not seen[tag:lower()] then
            seen[tag:lower()] = true
            tags[#tags + 1] = tag
        end
    end
    return tags
end

local function minutes(value)
    if value == nil or value == '' then return 0 end
    if type(value) == 'string' then value = trim(value):match('^%d+$') and tonumber(value) end
    if value == 0 or valid_id(value) and value <= 52560000 then return value end
end

-- Titles match without case, trademark signs or spacing. Punctuation counts, so
-- "C" and "C++" stay separate games.
local function fold(value)
    value = value:lower()
    if value:find('™', 1, true) or value:find('®', 1, true) then
        value = trim(value:gsub('™', ''):gsub('®', ''):gsub('  +', ' '))
    end
    return value
end

local function normalize(row)
    if type(row) ~= 'table' or row == null then return nil, 'invalid_row' end
    local title, ok = text(row.title or row.name, 256)
    if not ok or not title then return nil, 'invalid_title' end
    local platform, platform_ok = text(row.platform, 64)
    local source, source_ok = text(row.source, 64)
    if not platform_ok or not source_ok then return nil, 'invalid_text' end
    local tags = tag_list(row.tags)
    if not tags then return nil, 'invalid_tags' end
    local played = minutes(row.playtime_minutes)
    if not played then return nil, 'invalid_playtime' end
    local directory, reason, program = play_action(row)
    if reason then return nil, reason end
    local uri = row.play_uri ~= '' and row.play_uri or nil
    if uri and not valid_uri(uri) then return nil, 'unsafe_uri' end
    local id_hash = digest16(operation('id', fold(title), fold(platform or ''), fold(source or '')))
    return {title = title, platform = platform, source = source, tags = tags, minutes = played,
        directory = directory, program = program, uri = uri,
        id_hash = id_hash, identity = 'sgi:' .. id_hash}
end

local function propose(game)
    local actions = {}
    local function add(name, kind, path, folder)
        actions[#actions + 1] = {ordinal = #actions, name = name, action_type = kind, path = path, arguments = '',
            working_dir = folder, is_play_action = true}
    end
    if game.uri then add('Jugar', 'url', game.uri, '') end
    if game.program then add('Jugar', 'file', game.program, game.directory and '{InstallDir}' or '') end
    -- Compact digest covers every field: an edited row is a new write, a retry is not.
    return rpc_write('games.propose', {source = PLUGIN, store_game_id = game.identity, name = game.title,
        platform = game.platform, source_name = game.source, tags = game.tags[1] and game.tags or nil,
        install_directory = game.directory, is_installed = game.directory and true or nil,
        preserve_local_install_state = game.directory == nil, playtime_baseline_s = game.minutes * 60,
        playtime_merge_policy = 'baseline_only_preserve_native', actions = actions[1] and actions or nil,
        idempotency_key = compact_key('game', game.identity, game.title, game.platform or '', game.source or '',
            game.directory or '', game.program or '', game.uri or '', game.minutes, unpack(game.tags))}) ~= nil
end

-- One RFC 4180 record. Rejects unescaped quotes inside unquoted fields.
local function csv_record(s, pos, delimiter)
    local fields = {}
    while true do
        local field
        if s:sub(pos, pos) == '"' then
            local parts, start = {}, pos + 1
            while true do
                local stop = s:find('"', start, true)
                if not stop then return nil end
                parts[#parts + 1] = s:sub(start, stop - 1)
                pos = stop + 1
                if s:sub(pos, pos) ~= '"' then break end
                parts[#parts + 1] = '"'
                start = pos + 1
            end
            field = table.concat(parts)
        else
            local stop = s:find('[' .. delimiter .. '\r\n]', pos) or #s + 1
            field, pos = s:sub(pos, stop - 1), stop
            if field:find('"', 1, true) then return nil end
        end
        fields[#fields + 1] = field
        local c = s:sub(pos, pos)
        if c == delimiter then
            pos = pos + 1
        elseif c == '' then
            return fields, pos
        elseif c == '\n' then
            return fields, pos + 1
        elseif c == '\r' then
            return fields, pos + (s:sub(pos + 1, pos + 1) == '\n' and 2 or 1)
        else
            return nil
        end
    end
end

local function csv_header(s, start)
    local line = s:match('^[^\r\n]*', start)
    local delimiter = line:find('\t', 1, true) and '\t' or (line:find(';', 1, true) and not line:find(',', 1, true)) and ';' or ','
    local names, pos = csv_record(s, start, delimiter)
    if not names then return nil, 'invalid_header' end
    local map, seen = {}, {}
    for i, name in ipairs(names) do
        local column = columns[trim(name):lower():gsub('[ %-]', '_') .. '']
        if column then
            if seen[column] then return nil, 'duplicate_column' end
            map[i], seen[column] = column, true
        end
    end
    if not seen.title then return nil, 'missing_title_column' end
    return map, pos, delimiter, #names
end

-- Readers return row, next position and problem. A nil position ends the import
-- because nothing after a broken quote or bracket can be trusted.
local function open_csv(s, start)
    local map, first, delimiter, width = csv_header(s, start)
    if not map then return nil, first end
    local find = string.find
    return function(pos)
        local nxt = find(s, '[^\r\n]', pos)
        if not nxt then return false, #s + 1 end
        local fields, after = csv_record(s, nxt, delimiter)
        if not fields then return nil, nil, 'malformed_csv' end
        if #fields == 1 and trim(fields[1]) == '' then return false, after end
        if #fields > width then return nil, after, 'extra_columns' end
        local row = {}
        for i, column in pairs(map) do row[column] = fields[i] end
        return row, after
    end, first
end

local function open_lines(s, start)
    local find, sub, byte = string.find, string.sub, string.byte
    return function(pos)
        pos = find(s, '%S', pos)
        if not pos then return false, #s + 1 end
        local stop = find(s, '[\r\n]', pos)
        local line_end, next_pos
        if stop then
            line_end = stop - 1
            next_pos = stop + ((byte(s, stop) == 13 and byte(s, stop + 1) == 10) and 2 or 1)
        else
            line_end = #s
            next_pos = #s + 1
        end
        local line = trim(sub(s, pos, line_end))
        if line == '' then return false, next_pos end
        if sub(line, 1, 1) ~= '{' then return {title = line}, next_pos end
        local ok, row = pcall(decode, line)
        if not ok then return nil, next_pos, 'malformed_json' end
        return row, next_pos
    end, start
end

local function open_json(s, start)
    local open = skip_ws(s, start)
    if s:sub(open, open) ~= '[' then return nil, 'expected_json_array' end
    local first = skip_ws(s, open + 1)
    if first > #s then return nil, 'malformed_json' end
    local mark = {slash = 0, ctrl = 0}
    return function(pos)
        pos = skip_ws(s, pos)
        if pos > #s then return nil, nil, 'malformed_json' end
        if s:sub(pos, pos) == ']' then
            if skip_ws(s, pos + 1) <= #s then return nil, nil, 'malformed_json' end
            return false, #s + 1
        end
        local ok, row, after = pcall(decode_at, s, pos, mark)
        if not ok then return nil, nil, 'malformed_json' end
        after = skip_ws(s, after)
        local sep = s:sub(after, after)
        if sep == ',' then
            local next_pos = skip_ws(s, after + 1)
            if next_pos > #s or s:sub(next_pos, next_pos) == ']' then return nil, nil, 'malformed_json' end
            return row == false and null or row, next_pos
        elseif sep == ']' then
            if skip_ws(s, after + 1) <= #s then return nil, nil, 'malformed_json' end
            return row == false and null or row, #s + 1
        else
            return nil, nil, 'malformed_json'
        end
    end, first
end

local openers = {csv = open_csv, lines = open_lines, json = open_json}
local counters = {'rows', 'proposed', 'duplicates', 'rejected', 'failed'}

-- Only list files inside the folder the host maps to this plugin's scope.
local function list_path(path)
    if type(path) ~= 'string' or path:find('[/\\]$') then return nil end
    local clean, absolute = clean_path(path)
    if not clean or absolute then return nil end
    return clean:gsub('\\', '/') .. '', extensions[clean:lower():match('%.(%w+)$')]
end

local function is_hex16(v)
    return type(v) == 'string' and #v == 16 and v:find('^%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x$') ~= nil
end

-- Shared strict validator used by both action_invoke and job_run before any read.
local function validate_request(p, is_job)
    if type(p) ~= 'table' or p == null then return nil, 'invalid_job' end
    local request = is_job and p.request or (p.request_id or p.idempotency_key)
    if type(request) ~= 'string' or #request > 256 or request:find('%c') or trim(request) == '' then
        return nil, is_job and 'invalid_job' or 'missing_request_id'
    end
    local out = {request = request}
    local format = p.format
    if p.path ~= nil and p.content == nil and p.inline == nil then
        local path, guessed = list_path(p.path)
        if not path then return nil, 'invalid_path' end
        out.path = path
        if not is_job then format = format or guessed end
    elseif type(p.content) == 'string' and p.path == nil and p.inline == nil then
        if #p.content > MAX_INLINE then return nil, 'content_too_large' end
        out.content = p.content
    elseif is_job and p.inline == true and p.path == nil and p.content == nil and p.offset ~= nil then
        out.inline = true
    else
        return nil, 'missing_list'
    end
    if type(format) ~= 'string' or not openers[format] then return nil, 'unknown_format' end
    out.format = format
    if is_job then
        local has_cont = p.offset ~= nil or p.size ~= nil or p.digest ~= nil
        if has_cont then
            if not valid_id(p.offset) or not nonneg_int(p.size, MAX_FILE) or not is_hex16(p.digest) then
                return nil, 'invalid_job'
            end
            out.offset, out.size, out.digest = p.offset, p.size, p.digest
        end
        for _, name in ipairs(counters) do
            local v = p[name]
            if v ~= nil and not nonneg_int(v, MAX_ROWS) then return nil, 'invalid_job' end
            out[name] = v or 0
        end
        out.notes = {}
        if p.notes ~= nil then
            if type(p.notes) ~= 'table' or p.notes == null or #p.notes > MAX_NOTES then return nil, 'invalid_job' end
            for i, note in ipairs(p.notes) do
                if type(note) ~= 'string' or #note > 256 or note:find('%c') then return nil, 'invalid_job' end
                out.notes[i] = note
            end
        end
    end
    return out
end

local function load_text(p, src_key)
    if p.content then return p.content end
    if p.inline then
        local rec = src_key and load(src_key)
        if type(rec) ~= 'table' or type(rec.content) ~= 'string' then return nil, 'state_failed' end
        if #rec.content > MAX_INLINE then return nil, 'content_too_large' end
        return rec.content
    end
    local reply = rpc('fs.read', {scope = PLUGIN, op = 'read_file', path = p.path})
    if type(reply) ~= 'table' or type(reply.content) ~= 'string' then return nil, 'read_failed' end
    if reply.truncated or reply.has_more then return nil, 'partial_file' end
    if #reply.content > MAX_FILE then return nil, 'file_too_large' end
    return reply.content
end

local function enqueue(p)
    return rpc_write('jobs.enqueue', {kind = 'simple-game-import.import', priority = 'background', payload = p,
        idempotency_key = compact_key('import', p.request, p.offset or 0)})
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id ~= 'simple-game-import.import' then return failure('unknown_action') end
    local job, reason = validate_request(p, false)
    if not job then return failure(reason) end
    if not enqueue(job) then return failure('enqueue_failed') end
    return encode({ok = true, queued = true})
end

local function finish(state, job, reason, ckpt_key, ckpt, src_key)
    local previous = load('last_import')
    local summary = {status = reason or 'done', at = state.at}
    for _, name in ipairs(counters) do summary[name] = state[name] end
    local saved = previous ~= nil and save('last_import', summary, previous) ~= nil
    if not saved and not reason then reason = 'state_failed' end
    -- Clear the resumable checkpoint (and any cached inline source) ONLY AFTER final summary kv.set succeeds.
    if saved and ckpt_key and ckpt and ckpt.offset ~= nil then
        save(ckpt_key, {}, ckpt)
    end
    if saved and src_key and (state.inline or ckpt and ckpt.has_src) then
        save(src_key, {}, {rev = (ckpt and ckpt.src_rev) or 1})
    end
    local code = reason or (state.failed > 0 and 'proposal_failed') or nil
    progress(job, nil, 100, code and said[code] or 'Lista de juegos importada')
    summary.ok, summary.code, summary.error = code == nil, code, said[code]
    summary.notes = state.notes[1] and state.notes or nil
    return encode(summary)
end

local function import_page(p, job, at)
    local state, bad = validate_request(p, true)
    if not state then return failure(bad) end
    state.at = at
    local req_hash = digest16(state.request)
    local ckpt_key, src_key = 'ckpt:' .. req_hash, 'src:' .. req_hash
    local source, problem = load_text(state, src_key)
    if not source then return finish(state, job, problem) end
    local digest = digest16(source)
    if state.offset ~= nil and (state.size ~= #source or state.digest ~= digest) then
        return finish(state, job, 'file_changed')
    end
    local ckpt = load(ckpt_key)
    if not ckpt then return failure('state_failed') end
    local read, first = openers[state.format](source, source:sub(1, 3) == '\239\187\191' and 4 or 1)
    if not read then return finish(state, job, first, ckpt_key, ckpt, src_key) end
    local pos, seen_blob = state.offset or first, '|'
    if ckpt.offset ~= nil then
        if ckpt.size ~= #source or ckpt.digest ~= digest then
            return finish(state, job, 'file_changed', ckpt_key, ckpt, src_key)
        end
        if state.offset == nil or state.offset < ckpt.offset then
            -- Retry after a failed continuation enqueue: resume cleanly from the
            -- persisted checkpoint without re-reading or double-counting rows.
            pos = ckpt.offset
            for _, name in ipairs(counters) do state[name] = ckpt[name] or 0 end
            state.notes = {}
            if type(ckpt.notes) == 'table' then
                for i, note in ipairs(ckpt.notes) do state.notes[i] = note end
            end
            seen_blob = type(ckpt.seen) == 'string' and ckpt.seen or '|'
        elseif state.offset == ckpt.offset then
            seen_blob = type(ckpt.seen) == 'string' and ckpt.seen or '|'
        else
            if state.proposed > 0 then
                return finish(state, job, 'state_failed', ckpt_key, ckpt, src_key)
            end
        end
    elseif state.offset ~= nil and state.proposed > 0 then
        return finish(state, job, 'state_failed', ckpt_key, ckpt, src_key)
    end
    -- Build an O(1) hash table from the compact 16-hex seen string once per page.
    local seen_set, seen_added = {}, {}
    for i = 2, #seen_blob - 16, 17 do
        seen_set[seen_blob:sub(i, i + 15)] = true
    end
    local handled, scanned, accepted, failed = 0, 0, 0, 0
    -- Page 1 of a large inline import also encodes+saves `src:` to KV; cap page 1
    -- at 4 rows so even 8 KiB escaped-quote multiline inline JSON keeps huge step headroom.
    local page_limit = (state.content ~= nil and #source > 2048 and not ckpt.has_src) and 4 or PAGE
    local function reject(reason)
        state.rejected = state.rejected + 1
        if #state.notes < MAX_NOTES then state.notes[#state.notes + 1] = 'row ' .. encode(state.rows) .. ': ' .. reason end
    end
    while pos <= #source and handled < page_limit and scanned < MAX_SCAN do
        local row, after, broken = read(pos)
        scanned = scanned + 1
        if row ~= false then
            handled, state.rows = handled + 1, state.rows + 1
            if state.rows > MAX_ROWS then return finish(state, job, 'too_many_rows', ckpt_key, ckpt, src_key) end
            local game, reason
            if not broken then game, reason = normalize(row) end
            if not game then
                reject(broken or reason)
            elseif seen_set[game.id_hash] then
                state.duplicates = state.duplicates + 1
            elseif propose(game) then
                accepted, state.proposed = accepted + 1, state.proposed + 1
                seen_set[game.id_hash] = true
                seen_added[#seen_added + 1] = game.id_hash .. '|'
            else
                failed, state.failed = failed + 1, state.failed + 1
            end
            if not after then return finish(state, job, broken, ckpt_key, ckpt, src_key) end
        end
        pos = after
    end
    -- Nothing accepted usually means Core is unavailable. Fail without moving on,
    -- so a retry repeats this page with the same keys.
    if failed > 0 and accepted == 0 then
        progress(job, nil, 100, said.proposal_failed)
        return failure('proposal_failed')
    end
    if pos > #source then return finish(state, job, nil, ckpt_key, ckpt, src_key) end
    if seen_added[1] then seen_blob = seen_blob .. table.concat(seen_added) end
    -- For inline content imports, store the source ONCE in KV so continuations
    -- never re-encode/re-decode 8 KiB payloads on every page.
    local has_src = ckpt.has_src == true or state.inline == true
    local src_rev = ckpt.src_rev
    if state.content ~= nil and not has_src then
        local src_rec = load(src_key)
        local src_val = {content = source}
        if not src_rec or not save(src_key, src_val, src_rec) then
            return failure('state_failed')
        end
        has_src, src_rev = true, src_val.rev
    end
    -- Persist coherent checkpoint BEFORE enqueuing continuation so a retry
    -- after enqueue failure resumes at `pos` with exact counts and dedup state.
    local next_ckpt = {offset = pos, size = #source, digest = digest, has_src = has_src or nil,
        src_rev = src_rev, notes = state.notes[1] and state.notes or nil, seen = seen_blob}
    for _, name in ipairs(counters) do next_ckpt[name] = state[name] end
    if not save(ckpt_key, next_ckpt, ckpt) then
        return failure('state_failed')
    end
    local next_job = {request = state.request, format = state.format, offset = pos, size = #source, digest = digest,
        path = state.path, inline = has_src or nil, notes = state.notes[1] and state.notes or nil}
    for _, name in ipairs(counters) do next_job[name] = state[name] end
    progress(job, nil, math.floor(pos * 100 / #source), 'Importando la lista de juegos')
    if not enqueue(next_job) then return failure('enqueue_failed') end
    return encode({ok = true, continued = true, rows = state.rows, next_offset = pos})
end

function job_run(raw)
    local p = decode(raw)
    if p.kind ~= 'simple-game-import.import' then return failure('unknown_job') end
    return import_page(p.payload, p.job_id, p.generated_at)
end

-- No slot of a game: a list has no game, and a press cannot carry the file yet.
function ui_resolve(raw)
    local p = decode(raw)
    if p.slot ~= 'settings.simple-game-import' then return 'null' end
    local last = load('last_import') or {}
    local rows = {{label = 'Última importación', value = 'Nunca'}}
    if last.status then
        local year, month, date = tostring(last.at):match('^(%d+)%-(%d+)%-(%d+)')
        rows[1].value = year and date .. '/' .. month .. '/' .. year or 'Sin fecha'
        rows[2] = {label = 'Juegos añadidos o puestos al día', value = encode(last.proposed)}
        for _, count in ipairs({{'Repetidos en la lista', last.duplicates}, {'Filas con datos no válidos', last.rejected},
            {'Juegos que no se pudieron añadir', last.failed}}) do
            if count[2] > 0 then rows[#rows + 1] = {label = count[1], value = encode(count[2])} end
        end
        if last.status ~= 'done' then rows[#rows + 1] = {label = 'Se paró porque', value = said[last.status]} end
    end
    return encode({slot = p.slot, component = 'metadata-rows', payload = {rows = rows}})
end
