local PLUGIN = 'extra-metadata'

-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local MAX_JSON = 65536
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
    if method == 'media.import' then
        return res.imported == true or res.accepted == true or positive_id(res.media_id) or positive_id(res.id) or positive_id(res.handle)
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
    return rpc_write('kv.set', {key = key, value = value, idempotency_key = operation('kv', key, value.rev)})
end

local function game_id(p)
    if p.game and type(p.game) ~= 'table' then return nil end
    local nested = p.game and p.game.id
    if nested and p.game_id and nested ~= p.game_id then return nil end
    local id = p.game_id or nested
    if valid_id(id) then return id end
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

local PAGE, PAGE_FILES, MAX_TRACKS = 5, 20, 25
local MIB = 1048576
-- Fixed names, compared without case like the Windows folder they live in.
local known = {['logo.png'] = {role = 'logo', mime = 'image/png', max = 32 * MIB},
    ['videotrailer.mp4'] = {role = 'trailer', mime = 'video/mp4', max = 4096 * MIB},
    ['videomicrotrailer.mp4'] = {role = 'microtrailer', mime = 'video/mp4', max = 512 * MIB}}
local audio = {mp3 = 'audio/mpeg', ogg = 'audio/ogg', flac = 'audio/flac', wav = 'audio/wav', m4a = 'audio/mp4'}
local track_names = {soundtrack = true, music = true, theme = true}
local badges = {{'logo', 'Logo'}, {'trailer', 'Trailer'}, {'microtrailer', 'Microtrailer'}, {'soundtrack', 'Soundtrack'}}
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
    if type(reply) ~= 'table' then return nil, 'read_failed' end
    if reply.exists == false or reply.found == false then return {} end
    if type(reply.entries) ~= 'table' then return nil, 'read_failed' end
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

local function game_guid(p, id)
    local guid = p.legacy_guid or (p.game and p.game.legacy_guid)
    if not guid then
        local reply = rpc('games.query', {game_id = id, include_hidden = true, hide_secondary_duplicates = false})
        for _, game in ipairs(type(reply) == 'table' and type(reply.games) == 'table' and reply.games or {}) do
            if type(game) == 'table' and game.id == id then guid = game.legacy_guid end
        end
    end
    if type(guid) == 'string' and guid:match(GUID) then return guid:lower() end
end

local function index_key(id) return 'index:' .. encode(id) end

-- Import what changed, then record what is on disk. Refused files stay in the
-- index without an import mark, so the next scan tries them again.
local function scan_game(id, guid, force)
    local previous = load(index_key(id))
    if not previous then return nil, 'state_failed' end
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
            result.unchanged = result.unchanged + 1
        else
            changed, done = true, import(id, file)
            local field = done and 'imported' or 'failed'
            result[field] = result[field] + 1
        end
        index[i] = {role = file.role, path = file.path, stamp = file.stamp, imported = done}
    end
    if changed and not save(index_key(id), {files = #index > 0 and index or nil}, previous) then
        return nil, 'index_failed'
    end
    return result
end

local function scan(p, job, force)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local guid = game_guid(p, id)
    if not guid then return failure('missing_guid') end
    progress(job, id, 0, 'scanning')
    local result, reason = scan_game(id, guid, force)
    if not result then
        progress(job, id, 100, reason)
        return failure(reason)
    end
    result.ok = result.failed == 0
    if not result.ok then result.error = 'import_failed' end
    progress(job, id, 100, result.error or 'indexed')
    return encode(result)
end

local totals = {'games', 'found', 'imported', 'failed', 'rejected', 'skipped'}

local function enqueue_page(page)
    return rpc_write('jobs.enqueue', {kind = 'extra-metadata.scan_page', priority = 'background', payload = page,
        idempotency_key = operation('scan', page.run, page.after)})
end

local function fail_scan(run, reason, page)
    local last = load('last_scan')
    if last and last.rev == run then
        save('last_scan', {status = 'failed', error = reason, games = page and page.games or 0,
            found = page and page.found or 0, failed = page and page.failed or 0,
            skipped = page and page.skipped or 0}, last)
    end
    return failure(reason)
end

-- A library scan is a chain of small jobs, so each stays inside the step budget
-- and Core can pause or cancel between pages.
local function start_scan()
    local last = load('last_scan')
    if not last then return failure('state_failed') end
    local running = {status = 'running'}
    if not save('last_scan', running, last) then return failure('state_failed') end
    if not enqueue_page({run = running.rev, after = 0}) then
        save('last_scan', {status = 'failed', error = 'enqueue_failed'}, running)
        return failure('enqueue_failed')
    end
    return encode({ok = true, queued = true})
end

local function scan_page(p, job)
    if not valid_id(p.run) or not (p.after == 0 or valid_id(p.after)) then return failure('invalid_page') end
    local page = {run = p.run, after = p.after}
    for _, name in ipairs(totals) do page[name] = p[name] or 0 end
    local reply = rpc('games.query', {after_id = p.after, limit = PAGE, include_hidden = true,
        hide_secondary_duplicates = false})
    if type(reply) ~= 'table' or type(reply.games) ~= 'table' then return fail_scan(p.run, 'query_failed', page) end
    local more = reply.has_more == true or (reply.has_more == nil and #reply.games == PAGE)
    local handled = 0
    for i, game in ipairs(reply.games) do
        -- Ascending ids prove the chain moves forward and never visits a game twice.
        if i > PAGE or type(game) ~= 'table' or not valid_id(game.id) or game.id <= page.after then
            return fail_scan(p.run, 'unordered_page', page)
        end
        page.after = game.id
        local guid = type(game.legacy_guid) == 'string' and game.legacy_guid:match(GUID)
        local result
        if not guid then
            page.skipped = page.skipped + 1
        else
            result = scan_game(game.id, guid:lower())
            if result then
                page.games = page.games + 1
                for _, name in ipairs({'found', 'imported', 'failed', 'rejected'}) do
                    page[name] = page[name] + result[name]
                end
            else
                page.failed = page.failed + 1
            end
        end
        -- Folders full of music would exhaust the step budget: leave the rest to the next job.
        handled = handled + (result and result.found or 0)
        if handled >= PAGE_FILES and i < #reply.games then
            more = true
            break
        end
    end
    if more then
        if page.after == p.after then return fail_scan(p.run, 'unordered_page', page) end
        progress(job, nil, 50, 'scanning')
        if not enqueue_page(page) then return fail_scan(p.run, 'enqueue_failed', page) end
        return encode({ok = true, continued = true, after = page.after})
    end
    local last = load('last_scan')
    if not last then
        progress(job, nil, 100, 'state_failed')
        return failure('state_failed')
    end
    local scan_ok = page.failed == 0
    -- A newer scan owns the summary now.
    if last.rev == p.run then
        local summary = {status = scan_ok and 'done' or 'failed', error = (not scan_ok) and 'scan_failed' or nil,
            games = page.games, found = page.found, failed = page.failed, skipped = page.skipped}
        if not save('last_scan', summary, last) then
            progress(job, nil, 100, 'state_failed')
            return failure('state_failed')
        end
    end
    progress(job, nil, 100, scan_ok and 'indexed' or 'scan_failed')
    page.ok, page.run, page.after = scan_ok, nil, nil
    if not page.ok then page.error = 'scan_failed' end
    return encode(page)
end

function library_sync() return start_scan() end
function metadata_resolve(raw) return scan(decode(raw)) end

function job_run(raw)
    local p, job, kind = job_body(raw)
    if kind == 'extra-metadata.scan_page' then return scan_page(p, job) end
    if kind and kind ~= 'extra-metadata.scan' then return failure('unknown_job') end
    return scan(p, job)
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action == 'extra-metadata.scan' then return scan(p, p.job_id, true) end
    if action == 'extra-metadata.scan_library' then return start_scan() end
    return failure('unknown_action')
end

local function badge_items(p)
    local id = game_id(p)
    local index = id and load(index_key(id))
    local present, items = {}, {}
    for _, file in ipairs(index and type(index.files) == 'table' and index.files or {}) do present[file.role] = true end
    for _, badge in ipairs(badges) do
        if present[badge[1]] then items[#items + 1] = {label = badge[2], tone = 'muted'} end
    end
    if #items > 0 then return {badges = items} end
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component, payload = 'actions', {actions = {{id = 'extra-metadata.scan', label = 'Scan Extra Metadata'}}}
    elseif p.slot == 'game.badges' then
        component, payload = 'badges', badge_items(p)
    elseif p.slot == 'settings.extra-metadata' then
        local last = load('last_scan') or {}
        local summary = last.status == 'running' and 'Running' or 'Never'
        if last.status == 'done' then
            summary = string.format('%.0f games, %.0f files, %.0f failed', last.games, last.found, last.failed)
        elseif last.status == 'failed' then
            local detail = type(last.error) == 'string' and (' (' .. last.error:gsub('_', ' ') .. ')') or ''
            summary = 'Failed' .. detail
        end
        component = 'metadata-rows'
        payload = {rows = {{label = 'Folder', value = 'games/(game GUID) in the extra-metadata folder'},
            {label = 'Files', value = 'Logo.png, VideoTrailer.mp4, VideoMicrotrailer.mp4, soundtracks'},
            {label = 'Last library scan', value = summary}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
