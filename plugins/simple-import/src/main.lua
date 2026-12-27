local PLUGIN = 'simple-import'

-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 131072
local null = {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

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
    local find, sub = string.find, string.sub
    mark = mark or {slash = 0}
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
    local function closing_quote(from)
        local quote = from - 1
        while true do
            quote = assert(find(s, '"', quote + 1, true))
            local first = quote
            while first > from and sub(s, first - 1, first - 1) == '\\' do first = first - 1 end
            if (quote - first) % 2 == 0 then return quote end
        end
    end
    local function quoted()
        local start = pos + 1
        if mark.slash < start then mark.slash = find(s, '\\', start, true) or math.huge end
        local stop = find(s, '"', start, true)
        if stop and stop < mark.slash then
            pos = stop + 1
            return sub(s, start, stop - 1)
        end
        stop = closing_quote(start)
        local text = sub(s, start, stop - 1)
        if not find(text, '\\u', 1, true) then
            pos = stop + 1
            return (text:gsub('\\(.)', simple_escape))
        end
        local parts = {}
        pos = start
        while true do
            local slash = find(s, '\\', pos, true)
            if not slash or slash > stop then break end
            parts[#parts + 1] = sub(s, pos, slash - 1)
            local escape = sub(s, slash + 1, slash + 1)
            pos = slash + 2
            parts[#parts + 1] = escapes[escape] or (assert(escape == 'u') and unicode())
        end
        parts[#parts + 1] = sub(s, pos, stop - 1)
        pos = stop + 1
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

-- Only encode locally built objects with literal keys, nonempty lists, strings,
-- booleans and integers.
local function encode(v)
    local kind = type(v)
    if kind == 'string' then
        -- Without control characters %q escapes exactly what JSON needs, almost for free.
        if not v:find('%c') then return string.format('%q', v) end
        return '"' .. v:gsub('["\\%c]', function(c)
            return string.format('\\u%04x', c:byte())
        end) .. '"'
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

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == false then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

-- Length prefixes keep ("a:b", "c") and ("a", "b:c") from sharing a key.
local function operation(...)
    local parts = {...}
    for i, part in ipairs(parts) do
        local text = type(part) == 'string' and part or encode(part)
        parts[i] = #text .. ':' .. text
    end
    return PLUGIN .. '/' .. table.concat(parts, '/')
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
    return rpc('kv.set', {key = key, value = value, idempotency_key = operation('kv', key, value.rev)})
end

-- A queued job may arrive with its body nested under `payload`.
local function job_body(raw)
    local p = decode(raw)
    local body = p.payload or p
    assert(type(body) == 'table')
    return body, p.job_id, p.kind
end

local function progress(job, id, percent, status)
    if job == nil then return end
    rpc('jobs.progress', {job_id = job, game_id = id, percent = percent, current = percent, total = 100, status = status})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync() return 'null' end
function metadata_resolve() return 'null' end

-- Sized so that a full page of the largest list stays inside the step budget.
local PAGE, MAX_INLINE, MAX_FILE, MAX_ROWS, MAX_NOTES = 10, 8192, 24576, 500, 10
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

local function trim(s) return s:match('^%s*(.*%S)') or '' end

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
    if type(value) ~= 'string' or #value > 1024 or value:find('[%c|&;`$<>^"%*%?{}]') then return nil end
    local path = trim(value):gsub('/', '\\')
    if path:sub(1, 1) == '\\' or path:find(':', 3, true) or path:find('^[^%a]:') or path:find('^%a:[^\\]') then return nil end
    if path:find(':', 1, true) == 1 or #path == 2 and path:sub(2) == ':' then return nil end
    for part in path:gmatch('[^\\]+') do
        if part:find('[%. ]$') then return nil end
    end
    return path, path:find('^%a:\\') ~= nil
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
    return {title = title, platform = platform, source = source, tags = tags, minutes = played,
        directory = directory, program = program, uri = uri,
        identity = operation(fold(title), fold(platform or ''), fold(source or ''))}
end

local function propose(game)
    local actions = {}
    local function add(name, kind, path, folder)
        actions[#actions + 1] = {ordinal = #actions, name = name, action_type = kind, path = path, arguments = '',
            working_dir = folder, is_play_action = true}
    end
    if game.uri then add('Play', 'url', game.uri, '') end
    if game.program then add('Play', 'file', game.program, game.directory and '{InstallDir}' or '') end
    -- The key covers every field: an edited row is a new write, a retry is not.
    return rpc('games.propose', {source = PLUGIN, store_game_id = game.identity, name = game.title,
        platform = game.platform, source_name = game.source, tags = game.tags[1] and game.tags or nil,
        install_directory = game.directory, is_installed = game.directory and true or nil,
        preserve_local_install_state = game.directory == nil, playtime_baseline_s = game.minutes * 60,
        playtime_merge_policy = 'baseline_only_preserve_native', actions = actions[1] and actions or nil,
        idempotency_key = operation('game', game.identity, game.title, game.platform or '', game.source or '',
            game.directory or '', game.program or '', game.uri or '', game.minutes, unpack(game.tags))}) ~= nil
end

-- One RFC 4180 record. Each step jumps to the next delimiter or quote, so a
-- record is read once however long its fields are.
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
    return function(pos)
        local fields, after = csv_record(s, pos, delimiter)
        if not fields then return nil, nil, 'malformed_csv' end
        if #fields == 1 and trim(fields[1]) == '' then return false, after end
        if #fields > width then return nil, after, 'extra_columns' end
        local row = {}
        for i, column in pairs(map) do row[column] = fields[i] end
        return row, after
    end, first
end

local function open_lines(s, start)
    return function(pos)
        local stop = s:find('[\r\n]', pos) or #s + 1
        local line = trim(s:sub(pos, stop - 1))
        if line == '' then return false, stop + 1 end
        if line:sub(1, 1) ~= '{' then return {title = line}, stop + 1 end
        local ok, row = pcall(decode, line)
        if not ok then return nil, stop + 1, 'malformed_json' end
        return row, stop + 1
    end, start
end

local function open_json(s, start)
    local first = s:match('^%s*%[%s*()', start)
    if not first then return nil, 'expected_json_array' end
    local mark = {slash = 0}
    return function(pos)
        if s:sub(pos, pos) == ']' then
            if s:find('%S', pos + 1) then return nil, nil, 'malformed_json' end
            return false, #s + 1
        end
        local ok, row, after = pcall(decode_at, s, pos, mark)
        if not ok then return nil, nil, 'malformed_json' end
        local comma = s:match('^%s*,%s*()', after)
        after = comma or s:match('^%s*()%]', after)
        if not after or comma and s:sub(comma, comma) == ']' then return nil, nil, 'malformed_json' end
        return row == false and null or row, after
    end, first
end

local openers = {csv = open_csv, lines = open_lines, json = open_json}

-- Only list files inside the folder the host maps to this plugin's scope.
local function list_path(path)
    local clean, absolute = clean_path(path)
    if not clean or absolute then return nil end
    return clean:gsub('\\', '/') .. '', extensions[clean:lower():match('%.(%w+)$')]
end

local function load_text(p)
    if p.content then return p.content end
    local reply = rpc('fs.read', {scope = PLUGIN, op = 'read_file', path = p.path})
    if type(reply) ~= 'table' or type(reply.content) ~= 'string' then return nil, 'read_failed' end
    if reply.truncated or reply.has_more then return nil, 'partial_file' end
    if #reply.content > MAX_FILE then return nil, 'file_too_large' end
    return reply.content
end

local function enqueue(p)
    return rpc('jobs.enqueue', {kind = 'simple-import.import', priority = 'background', payload = p,
        idempotency_key = operation('import', p.request, p.offset or 0)})
end

function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= 'simple-import.import' then return failure('unknown_action') end
    -- One id per click separates a retry from a deliberate second import.
    local request = p.request_id or p.idempotency_key
    if type(request) ~= 'string' or not request:find('%S') or #request > 256 then return failure('missing_request_id') end
    local job, format = {request = request}, p.format
    if type(p.path) == 'string' and p.content == nil then
        local path, guessed = list_path(p.path)
        if not path then return failure('invalid_path') end
        job.path, format = path, format or guessed
    elseif type(p.content) == 'string' and p.path == nil then
        if #p.content > MAX_INLINE then return failure('content_too_large') end
        job.content = p.content
    else
        return failure('missing_list')
    end
    if not openers[format] then return failure('unknown_format') end
    job.format = format
    if not enqueue(job) then return failure('enqueue_failed') end
    return encode({ok = true, queued = true})
end

local counters = {'rows', 'proposed', 'duplicates', 'rejected', 'failed'}

local function finish(state, job, reason)
    local previous = load('last_import')
    local summary = {status = reason or 'done'}
    for _, name in ipairs(counters) do summary[name] = state[name] end
    if previous then save('last_import', summary, previous) end
    progress(job, nil, 100, reason or (state.failed > 0 and 'partial') or 'imported')
    summary.ok = reason == nil and state.failed == 0
    summary.error = reason or (state.failed > 0 and 'proposal_failed') or nil
    summary.notes = state.notes[1] and state.notes or nil
    return encode(summary)
end

local function import_page(p, job)
    if type(p.request) ~= 'string' or not openers[p.format] then return failure('invalid_job') end
    local state = {request = p.request, path = p.path, content = p.content, format = p.format,
        notes = p.notes or {}, seen = p.seen or {}}
    for _, name in ipairs(counters) do state[name] = p[name] or 0 end
    local source, problem = load_text(p)
    if not source then return finish(state, job, problem) end
    if p.size and p.size ~= #source then return finish(state, job, 'file_changed') end
    local read, first = openers[p.format](source, source:sub(1, 3) == '\239\187\191' and 4 or 1)
    if not read then return finish(state, job, first) end
    local seen, pos, handled, accepted, failed = {}, p.offset or first, 0, 0, 0
    for _, identity in ipairs(state.seen) do seen[identity] = true end
    local function reject(reason)
        state.rejected = state.rejected + 1
        if #state.notes < MAX_NOTES then state.notes[#state.notes + 1] = 'row ' .. encode(state.rows) .. ': ' .. reason end
    end
    while pos <= #source and handled < PAGE do
        local row, after, broken = read(pos)
        if row ~= false then
            handled, state.rows = handled + 1, state.rows + 1
            if state.rows > MAX_ROWS then return finish(state, job, 'too_many_rows') end
            local game, reason
            if not broken then game, reason = normalize(row) end
            if not game then
                reject(broken or reason)
            elseif seen[game.identity] then
                state.duplicates = state.duplicates + 1
            elseif propose(game) then
                accepted, state.proposed = accepted + 1, state.proposed + 1
                seen[game.identity] = true
                state.seen[#state.seen + 1] = game.identity
            else
                failed, state.failed = failed + 1, state.failed + 1
            end
            if not after then return finish(state, job, broken) end
        end
        pos = after
    end
    -- Nothing accepted usually means Core is unavailable. Fail without moving on,
    -- so a retry repeats this page with the same keys.
    if failed > 0 and accepted == 0 then
        progress(job, nil, 100, 'proposal_failed')
        return failure('proposal_failed')
    end
    if pos > #source then return finish(state, job) end
    state.offset, state.size = pos, #source
    if not state.notes[1] then state.notes = nil end
    if not state.seen[1] then state.seen = nil end
    progress(job, nil, math.floor(pos * 100 / #source), 'importing')
    if not enqueue(state) then return failure('enqueue_failed') end
    return encode({ok = true, continued = true, rows = state.rows, next_offset = pos})
end

function job_run(raw)
    local p, job, kind = job_body(raw)
    if kind and kind ~= 'simple-import.import' then return failure('unknown_job') end
    return import_page(p, job)
end

function ui_resolve(raw)
    local p = decode(raw)
    if p.slot ~= 'settings.simple-import' then return 'null' end
    local last = load('last_import') or {}
    local summary = 'Never'
    if last.status then
        summary = string.format('%.0f added or updated, %.0f duplicates, %.0f rejected, %.0f failed',
            last.proposed, last.duplicates, last.rejected, last.failed)
        if last.status ~= 'done' then summary = summary .. ' (stopped: ' .. last.status:gsub('_', ' ') .. ')' end
    end
    return encode({slot = p.slot, component = 'metadata-rows', payload = {rows = {
        {label = 'Formats', value = 'CSV, one title or JSON object per line, JSON array'},
        {label = 'Columns', value = 'title, platform, source, install_dir, executable, play_uri, tags, playtime_minutes'},
        {label = 'Last import', value = summary}}}})
end
