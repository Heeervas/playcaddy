local PLUGIN = 'extra-metadata'

-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 1048576 -- one message of the host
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

-- A refused call raises an error; every answer is an object, and a write says `ok`.
local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok or type(raw) ~= 'string' then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.ok == false then return nil end
    return result
end

local function rpc_write(method, args)
    local reply = rpc(method, args)
    if reply and reply.ok == true then return reply end
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

-- What he reads when something fails. `code` is for the tests and whoever looks at the job.
local said = {
    no_folder = 'PlayCaddy no pudo leer la carpeta de Extra Metadata',
    partial_listing = 'Hay demasiados archivos en la carpeta para leerlos de una vez',
    no_guid = 'Este juego no viene de Playnite, así que no tiene carpeta propia',
    import_failed = 'Los archivos están en la carpeta, pero PlayCaddy no pudo añadirlos',
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_saved = 'No se pudo guardar lo que se encontró',
    not_queued = 'El repaso se quedó a medias, vuelve a intentarlo',
    unknown_action = 'Extra Metadata no conoce esa acción',
}
local function failure(code)
    return encode({ok = false, code = code, error = said[code]})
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
    return rpc_write('kv.set', {key = key, value = value, idempotency_key = operation('kv', key, value.rev)})
end

-- `status` is what he reads while the job runs.
local function progress(job, status, current, total)
    if job then rpc('jobs.progress', {job_id = job, status = status, current = current, total = total}) end
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

local PAGE = 1000        -- games looked at by one job
local PAGE_FILES = 600   -- or as soon as it has found this many files
local PAGE_FOLDERS = 150 -- or read this many folders
local MAX_TRACKS = 25
local MIB = 1048576
-- Fixed names, compared without case like the Windows folder they live in.
local known = {['logo.png'] = {role = 'logo', mime = 'image/png', max = 32 * MIB},
    ['videotrailer.mp4'] = {role = 'trailer', mime = 'video/mp4', max = 4096 * MIB},
    ['videomicrotrailer.mp4'] = {role = 'microtrailer', mime = 'video/mp4', max = 512 * MIB}}
local audio = {mp3 = 'audio/mpeg', ogg = 'audio/ogg', flac = 'audio/flac', wav = 'audio/wav', m4a = 'audio/mp4'}
local track_names = {soundtrack = true, music = true, theme = true}
local badges = {{'logo', 'Logotipo'}, {'trailer', 'Tráiler'}, {'microtrailer', 'Microtráiler'}, {'soundtrack', 'Música'}}
local GUID = '^' .. ('%x'):rep(8) .. ('%-' .. ('%x'):rep(4)):rep(3) .. '%-' .. ('%x'):rep(12) .. '$'
local reserved_devices = {con = true, prn = true, aux = true, nul = true, ['conin$'] = true, ['conout$'] = true, ['clock$'] = true}

local function is_reserved_device(name)
    local base = name:lower()
    local tail = #base
    while tail > 0 do
        local b = base:byte(tail)
        if b ~= 46 and b ~= 32 then break end
        tail = tail - 1
    end
    base = base:sub(1, tail)
    local dot = base:find('.', 1, true)
    local stem = dot and base:sub(1, dot - 1) or base
    local s_end = #stem
    while s_end > 0 and stem:byte(s_end) == 32 do s_end = s_end - 1 end
    stem = stem:sub(1, s_end)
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

-- One plain Windows-safe file name: no separators, traversal, streams, wildcards,
-- control chars, shell metacharacters, reserved device names or trailing dot/space.
local function safe_name(name)
    if type(name) ~= 'string' or #name == 0 or #name > 255 then return false end
    if name:find('[%c/\\:<>"|%?%*&;`$^]') then return false end
    if name:find('..', 1, true) then return false end
    local last = name:byte(#name)
    if last == 46 or last == 32 then return false end
    return not is_reserved_device(name)
end

-- List one folder of the extra-metadata scope. Never read media bytes here.
local function list(path)
    local reply = rpc('fs.read', {scope = 'extra-metadata', op = 'list_dir', path = path})
    if type(reply) ~= 'table' then return nil, 'no_folder' end
    if reply.exists == false or reply.found == false then return {} end
    if type(reply.entries) ~= 'table' then return nil, 'no_folder' end
    -- A partial list would look as if the missing files had been deleted.
    if reply.has_more or reply.truncated then return nil, 'partial_listing' end
    return reply.entries
end

local function describe(entry)
    if type(entry) == 'string' then return {name = entry} end
    if type(entry) == 'table' and type(entry.name) == 'string' then return entry end
end

-- Core still checks the bytes. This rejects what the listing already rules out.
local function accept(files, entry, path, kind)
    local size = entry.size_bytes or entry.size
    if entry.is_reparse == true or entry.is_symlink == true or (size and (not valid_id(size) or size > kind.max)) then
        return false
    end
    local modified = entry.modified or entry.modified_at
    files[#files + 1] = {role = kind.role, mime = kind.mime, path = path, size = size,
        stamp = size and modified and operation(size, modified) or nil}
    return true
end

local function by_name(a, b) return a.name < b.name end

local function discover(guid)
    local folder = 'games/' .. guid
    local entries, reason = list(folder)
    if not entries then return nil, reason end
    local files, tracks, rejected, music = {}, {}, 0, nil
    local function track(entry, path)
        local mime = audio[entry.name:lower():match('%.(%w+)$')]
        if mime then tracks[#tracks + 1] = {name = path, entry = entry, mime = mime} end
    end
    for _, item in ipairs(entries) do
        local entry = describe(item)
        if entry and safe_name(entry.name) then
            local lower = entry.name:lower()
            if lower == 'music files' then
                if entry.is_reparse == true or entry.is_symlink == true then
                    rejected = rejected + 1
                elseif entry.is_dir == true then
                    music = folder .. '/' .. entry.name
                end
            elseif entry.is_dir ~= true and known[lower] then
                if not accept(files, entry, folder .. '/' .. entry.name, known[lower]) then rejected = rejected + 1 end
            elseif entry.is_dir ~= true and track_names[lower:match('^(.*)%.%w+$')] then
                track(entry, folder .. '/' .. entry.name)
            end
        end
    end
    if music then
        entries, reason = list(music)
        if not entries then return nil, reason end
        for _, item in ipairs(entries) do
            local entry = describe(item)
            if entry and entry.is_dir ~= true and safe_name(entry.name) then
                track(entry, music .. '/' .. entry.name)
            end
        end
    end
    table.sort(tracks, by_name)
    for i, item in ipairs(tracks) do
        local kind = {role = 'soundtrack', mime = item.mime, max = 512 * MIB}
        if i > MAX_TRACKS or not accept(files, item.entry, item.name, kind) then rejected = rejected + 1 end
    end
    return files, rejected
end

local function import(id, file)
    return rpc_write('media.import', {game_id = id, role = file.role, scope = 'extra-metadata', path = file.path,
        mime = file.mime, size_bytes = file.size, source = PLUGIN, replace_policy = 'atomic_new_file',
        idempotency_key = operation('media', id, file.role, file.path, file.stamp or file.size or '')}) ~= nil
end

local function guid_of(game)
    local guid = type(game) == 'table' and game.legacy_guid
    if type(guid) == 'string' and guid:match(GUID) then return guid:lower() end
end

local function index_key(id) return 'index:' .. encode(id) end

-- Import what changed, then record what is on disk. Refused files stay in the
-- index without an import mark, so the next scan tries them again.
local function scan_game(id, guid, force)
    local previous = load(index_key(id))
    if not previous then return nil, 'not_saved' end
    local files, rejected = discover(guid)
    if not files then return nil, rejected end
    local before = {}
    for _, file in ipairs(type(previous.files) == 'table' and previous.files or {}) do
        if file.imported and file.stamp then before[file.path] = file.stamp end
    end
    local result = {found = #files, imported = 0, unchanged = 0, failed = 0, rejected = rejected}
    local index, changed = {}, #files ~= (previous.files and #previous.files or 0)
    for i, file in ipairs(files) do
        local done = not force and file.stamp and before[file.path] == file.stamp
        if done then
            if file.role ~= 'soundtrack' then result.unchanged = result.unchanged + 1 end
        elseif file.role == 'soundtrack' then
            -- The app has no place for music yet: it is only known to be there.
            changed, done = true, true
        else
            changed, done = true, import(id, file)
            local field = done and 'imported' or 'failed'
            result[field] = result[field] + 1
        end
        index[i] = {role = file.role, path = file.path, stamp = file.stamp, imported = done}
    end
    if changed and not save(index_key(id), {files = #index > 0 and index or nil}, previous) then
        return nil, 'not_saved'
    end
    return result
end

local function scan(p, force)
    local guid = guid_of(p.game)
    if not guid or not valid_id(p.game_id) then return failure('no_guid') end
    local result, reason = scan_game(p.game_id, guid, force)
    if not result then return failure(reason) end
    if result.failed > 0 then return failure('import_failed') end
    result.ok = true
    return encode(result)
end

-- A library scan is a chain of jobs. The list of folders is read once: only the games that have one are
-- looked at, and when it cannot be read nothing else could be either.
local totals = {'games', 'found', 'imported', 'unchanged', 'failed', 'rejected'}

local function save_last(value)
    local last = load('last_scan')
    return last and save('last_scan', value, last)
end

local function fail_scan(code, at)
    save_last({code = code, at = at})
    return failure(code)
end

local function enqueue_page(page)
    return rpc_write('jobs.enqueue', {kind = 'extra-metadata.scan_page', priority = 'background', payload = page,
        idempotency_key = operation('scan', page.run, page.after)})
end

local function start_scan(p)
    local at = p.generated_at
    local entries, reason = list('games')
    if not entries then return fail_scan(reason, at) end
    local folders = {}
    for _, item in ipairs(entries) do
        local entry = describe(item)
        if entry and entry.name:match(GUID) then folders[#folders + 1] = entry.name:lower() end
    end
    local page = {run = p.job_id or 0, after = 0, seen = 0, at = at}
    for _, name in ipairs(totals) do page[name] = 0 end
    local known = load('folders')
    if not known or not save('folders', {run = page.run, list = table.concat(folders, ' ')}, known) then
        return fail_scan('not_saved', at)
    end
    if not enqueue_page(page) then return fail_scan('not_queued', at) end
    return encode({ok = true, pending = true, folders = #folders})
end

local function scan_page(page, job)
    local folders, wanted = load('folders'), {}
    if not folders or folders.run ~= page.run then return '{"ok":true,"superseded":true}' end
    for guid in folders.list:gmatch('%S+') do wanted[guid] = true end
    local reply = rpc('games.query', {after_id = page.after, limit = PAGE, fields = {'legacy_guid'}, include_hidden = true,
        hide_secondary_duplicates = false})
    if not reply or type(reply.games) ~= 'table' or (reply.has_more and #reply.games == 0) then
        return fail_scan('library_unavailable', page.at)
    end
    progress(job, 'Buscando logotipos, tráileres y música', page.seen, reply.total)
    local more, handled, read = reply.has_more, 0, 0
    for i, game in ipairs(reply.games) do
        if not valid_id(game.id) or game.id <= page.after then return fail_scan('library_unavailable', page.at) end
        page.after, page.seen = game.id, page.seen + 1
        local guid = guid_of(game)
        if guid and wanted[guid] then
            local result, reason = scan_game(game.id, guid)
            if not result then return fail_scan(reason, page.at) end
            page.games = page.games + 1
            for _, name in ipairs({'found', 'imported', 'unchanged', 'failed', 'rejected'}) do page[name] = page[name] + result[name] end
            handled, read = handled + result.found, read + 1
        end
        if (handled >= PAGE_FILES or read >= PAGE_FOLDERS) and i < #reply.games then
            more = true
            break
        end
    end
    -- When not one file could be added, the rest would only fail too.
    if page.failed > 0 and page.imported + page.unchanged == 0 then return fail_scan('import_failed', page.at) end
    if more then
        if not enqueue_page(page) then return fail_scan('not_queued', page.at) end
        return encode({ok = true, pending = true, after = page.after})
    end
    if not save_last({games = page.games, found = page.found, failed = page.failed, at = page.at}) then return failure('not_saved') end
    if page.failed > 0 then return failure('import_failed') end
    return encode({ok = true, games = page.games, found = page.found, imported = page.imported})
end

function library_sync(raw) return start_scan(decode(raw)) end
function metadata_resolve(raw)
    local p = decode(raw)
    return guid_of(p.game) and scan(p) or 'null'
end

function job_run(raw)
    local p = decode(raw)
    if p.kind == 'extra-metadata.scan_page' then return scan_page(p.payload, p.job_id) end
    return failure('unknown_action')
end

function action_invoke(raw)
    local p = decode(raw)
    if p.action_id == 'extra-metadata.scan' then return scan(p, true) end
    if p.action_id == 'extra-metadata.scan_library' then return start_scan(p) end
    return failure('unknown_action')
end

local function badge_items(p)
    local index = valid_id(p.game_id) and load(index_key(p.game_id))
    local present, items = {}, {}
    for _, file in ipairs(index and type(index.files) == 'table' and index.files or {}) do present[file.role] = true end
    for _, badge in ipairs(badges) do
        if present[badge[1]] then items[#items + 1] = {label = badge[2], tone = 'muted'} end
    end
    if #items > 0 then return {badges = items} end
end

local function day(at)
    local year, month, date = tostring(at):match('^(%d+)%-(%d+)%-(%d+)')
    return year and date .. '/' .. month .. '/' .. year or 'Nunca'
end

local function last_rows()
    local last = load('last_scan') or {}
    local rows = {{label = 'Último repaso de la biblioteca', value = day(last.at)}}
    if last.code then
        rows[2] = {label = 'Resultado', value = said[last.code]}
    elseif last.at then
        rows[2] = {label = 'Juegos con carpeta', value = encode(last.games)}
        rows[3] = {label = 'Archivos encontrados', value = encode(last.found)}
        if last.failed > 0 then rows[4] = {label = 'Archivos que no se pudieron añadir', value = encode(last.failed)} end
    end
    return {rows = rows}
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        local actions = {{id = 'extra-metadata.scan_library', label = 'Buscar logotipos, tráileres y música de toda la biblioteca'}}
        if guid_of(p.game) then
            table.insert(actions, 1, {id = 'extra-metadata.scan', label = 'Buscar el logotipo, el tráiler y la música de este juego'})
        end
        component, payload = 'actions', {actions = actions}
    elseif p.slot == 'game.badges' then
        component, payload = 'badges', badge_items(p)
    elseif p.slot == 'settings.extra-metadata' then
        component, payload = 'metadata-rows', last_rows()
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
