caddy.service('Simple Game Import')

local PLUGIN = 'simple-game-import'
local KIND = 'Importar una lista de juegos'

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function nonneg_int(n, limit)
    return type(n) == 'number' and n >= 0 and n <= limit and n % 1 == 0
end

-- What he reads when something fails. The last import is stored with its code.
local NOT_READABLE, NOT_KEPT = 'No se pudo leer la lista de juegos', 'No se pudo guardar por dónde iba la importación'
local said = {
    missing_list = 'No hay ninguna lista en su carpeta: ábrela desde aquí y pon un archivo CSV, de texto o JSON',
    too_many_lists = 'Hay más de 10 listas en su carpeta, deja solo las que quieras importar',
    folder_failed = 'No se pudo mirar en su carpeta',
    invalid_path = 'El archivo de la lista tiene que estar en la carpeta de importación',
    unknown_format = 'La lista de juegos tiene que ser un archivo CSV, de texto o JSON',
    file_too_large = 'La lista de juegos es demasiado grande, divídela en varias de 1.000 juegos como mucho',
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
}
said.content_too_large, said.too_many_rows = said.file_too_large, said.file_too_large
said.expected_json_array, said.missing_request_id = said.malformed_json, said.invalid_job

-- Ends the request with that sentence.
local function fail(code) caddy.stop(said[code]) end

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
local function identity(...)
    local parts = {'id', ...}
    for i, text in ipairs(parts) do parts[i] = #text .. ':' .. text end
    return digest16(PLUGIN .. '/' .. table.concat(parts, '/'))
end

-- Returns {} for an unset key and nil when the store cannot be read.
local function load(key)
    local value, why = caddy.load(key)
    if not why then return value or {} end
end

-- Without a value the key goes.
local function save(key, value) return caddy.write('kv.set', {key = key, value = value or caddy.null}) ~= nil end

local function progress(job, percent, status)
    caddy.call('jobs.progress', {job_id = job, percent = percent, current = percent, total = 100, status = status})
end

local PAGE, MAX_SCAN, MAX_INLINE, MAX_FILE, MAX_ROWS, MAX_NOTES, MAX_LISTS = 25, 200, 8192, 65536, 1000, 10, 10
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
    if not caddy.is_object(row) then return nil, 'invalid_row' end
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
    local id_hash = identity(fold(title), fold(platform or ''), fold(source or ''))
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
    return caddy.write('games.propose', {source = PLUGIN, store_game_id = game.identity, name = game.title,
        platform = game.platform, source_name = game.source, tags = game.tags[1] and game.tags or nil,
        install_directory = game.directory, is_installed = game.directory and true or nil,
        preserve_local_install_state = game.directory == nil, playtime_baseline_s = game.minutes * 60,
        playtime_merge_policy = 'baseline_only_preserve_native', actions = actions[1] and actions or nil}) ~= nil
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
        local row = caddy.decode(line)
        if not row then return nil, next_pos, 'malformed_json' end
        return row, next_pos
    end, start
end

-- A list is short enough to be read whole for each page: a position in it is the number of the row.
local function open_json(s, start)
    local rows = caddy.decode(s:sub(start))
    if not rows then return nil, 'malformed_json' end
    if not caddy.is_list(rows) then return nil, 'expected_json_array' end
    return function(at)
        local after = at < #rows and at + 1 or #s + 1
        if at > #rows then return false, after end
        return rows[at] or caddy.null, after
    end, 1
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
    if not caddy.is_object(p) then return nil, 'invalid_job' end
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
            if not caddy.is_list(p.notes) or #p.notes > MAX_NOTES then return nil, 'invalid_job' end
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
    local reply, why = caddy.call('fs.read', {scope = PLUGIN, op = 'read_file', path = p.path})
    if why == 'too_large' then return nil, 'file_too_large' end
    if type(reply) ~= 'table' or type(reply.content) ~= 'string' then return nil, 'read_failed' end
    if reply.truncated or reply.has_more then return nil, 'partial_file' end
    if #reply.content > MAX_FILE then return nil, 'file_too_large' end
    return reply.content
end

local function enqueue(job)
    if not caddy.write('jobs.enqueue', {kind = KIND, priority = 'background', payload = job}) then fail('enqueue_failed') end
end

-- Every list in the plugin's own folder, each with jobs and a result of its own.
local function import_folder(request)
    local folder = caddy.call('fs.read', {scope = PLUGIN, op = 'list_dir', path = ''}) or fail('folder_failed')
    local names = caddy.list()
    for _, entry in ipairs(folder.entries or {}) do
        local path, format = list_path(entry.name)
        if path and format and not entry.is_dir then names[#names + 1] = path end
    end
    if not names[1] then fail('missing_list') end
    if #names > MAX_LISTS then fail('too_many_lists') end
    table.sort(names)
    if not save('lists', {run = request.request_id, at = request.generated_at, names = names}) then fail('state_failed') end
    for i, name in ipairs(names) do
        local _, format = list_path(name)
        enqueue({request = request.request_id .. '/' .. i, path = name, format = format})
    end
    return {ok = true, queued = #names}
end

local function import(request)
    if request.action_id ~= 'simple-game-import.import' then caddy.stop('Simple Game Import no conoce esa acción') end
    if request.path == nil and request.content == nil and type(request.request_id) == 'string' then return import_folder(request) end
    local job, reason = validate_request(request, false)
    if not job then fail(reason) end
    enqueue(job)
    return {ok = true, queued = true}
end

local function finish(state, job, reason, ckpt_key, ckpt, src_key)
    local summary = {status = reason or 'done', at = state.at, request = state.request}
    for _, name in ipairs(counters) do summary[name] = state[name] end
    local saved = save(state.path and 'list:' .. digest16(state.path) or 'last_import', summary)
    if not saved and not reason then reason = 'state_failed' end
    -- Clear the resumable checkpoint (and any cached inline source) ONLY AFTER final summary kv.set succeeds.
    if saved and ckpt_key and ckpt and ckpt.offset ~= nil then
        save(ckpt_key)
    end
    if saved and src_key and (state.inline or ckpt and ckpt.has_src) then
        save(src_key)
    end
    local code = reason or (state.failed > 0 and 'proposal_failed') or nil
    progress(job, 100, code and said[code] or 'Lista de juegos importada')
    summary.ok, summary.error = code == nil, said[code]
    summary.notes = state.notes[1] and state.notes or nil
    return summary
end

local function import_page(p, job, at)
    local state, bad = validate_request(p, true)
    if not state then fail(bad) end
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
    if not ckpt then fail('state_failed') end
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
    local function reject(reason)
        state.rejected = state.rejected + 1
        if #state.notes < MAX_NOTES then state.notes[#state.notes + 1] = 'row ' .. state.rows .. ': ' .. reason end
    end
    while pos <= #source and handled < PAGE and scanned < MAX_SCAN do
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
        progress(job, 100, said.proposal_failed)
        fail('proposal_failed')
    end
    if pos > #source then return finish(state, job, nil, ckpt_key, ckpt, src_key) end
    if seen_added[1] then seen_blob = seen_blob .. table.concat(seen_added) end
    -- For inline content imports, store the source ONCE in KV so continuations
    -- never re-encode/re-decode 8 KiB payloads on every page.
    local has_src = ckpt.has_src == true or state.inline == true
    if state.content ~= nil and not has_src then
        if not save(src_key, {content = source}) then fail('state_failed') end
        has_src = true
    end
    -- Persist coherent checkpoint BEFORE enqueuing continuation so a retry
    -- after enqueue failure resumes at `pos` with exact counts and dedup state.
    local next_ckpt = {offset = pos, size = #source, digest = digest, has_src = has_src or nil,
        notes = state.notes[1] and state.notes or nil, seen = seen_blob}
    for _, name in ipairs(counters) do next_ckpt[name] = state[name] end
    if not save(ckpt_key, next_ckpt) then fail('state_failed') end
    local next_job = {request = state.request, format = state.format, offset = pos, size = #source, digest = digest,
        path = state.path, inline = has_src or nil, notes = state.notes[1] and state.notes or nil}
    for _, name in ipairs(counters) do next_job[name] = state[name] end
    progress(job, math.floor(pos * 100 / #source), 'Importando la lista de juegos')
    enqueue(next_job)
    return {ok = true, continued = true, rows = state.rows, next_offset = pos}
end

function library_sync() return '{"ok":true}' end -- Nothing to do when a store is brought up to date.
function action_invoke(raw) return caddy.answer(raw, import) end
function job_run(raw)
    return caddy.answer(raw, function(request) return import_page(request.payload, request.job_id, request.generated_at) end)
end

-- How one list went, in a few words.
local function outcome(result)
    if result.status ~= 'done' and result.status ~= 'too_many_rows' then return said[result.status] end
    local parts = {result.proposed == 1 and '1 juego' or caddy.thousands(result.proposed) .. ' juegos'}
    for _, count in ipairs({{result.duplicates, 'repetido', 'repetidos'}, {result.rejected, 'fila con datos no válidos', 'filas con datos no válidos'},
        {result.failed, 'que no se pudo añadir', 'que no se pudieron añadir'}}) do
        if count[1] > 0 then parts[#parts + 1] = caddy.thousands(count[1]) .. ' ' .. (count[1] == 1 and count[2] or count[3]) end
    end
    if result.status ~= 'done' then parts[#parts + 1] = 'el resto no cabe: ' .. caddy.thousands(MAX_ROWS) .. ' como mucho en cada lista' end
    return table.concat(parts, ', ')
end

local function settings()
    local lists = load('lists') or {}
    local kind, buttons = caddy.button('simple-game-import.import', 'Importar las listas de su carpeta')
    if not lists.names then
        return 'text', {text = 'Pon en su carpeta un archivo de texto con un juego en cada línea, un CSV o un JSON. '
            .. 'Importar otra vez la misma lista no repite los juegos.'}, kind, buttons
    end
    local rows = {{label = 'Última importación', value = lists.at and caddy.day(lists.at) or 'Sin fecha'}}
    for i, name in ipairs(lists.names) do
        local result = load('list:' .. digest16(name)) or {}
        -- One of an import before this one is not its result.
        rows[#rows + 1] = {label = name, value = result.request == lists.run .. '/' .. i and outcome(result) or 'Esperando'}
    end
    return 'metadata-rows', {rows = rows}, kind, buttons
end

-- No slot of a game: a list has no game.
function ui_resolve(raw)
    return caddy.show(raw, {['settings.simple-game-import'] = settings})
end
