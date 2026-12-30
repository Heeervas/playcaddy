caddy.service('Extra Metadata')

local PLUGIN = 'extra-metadata'
local KIND = 'Buscar logotipos, tráileres y música'

-- What he reads when something fails. The last library scan is stored with its code.
local said = {
    no_folder = 'PlayCaddy no pudo leer la carpeta de Extra Metadata',
    partial_listing = 'Hay demasiados archivos en la carpeta para leerlos de una vez',
    no_guid = 'Este juego no viene de Playnite, así que no tiene carpeta propia',
    import_failed = 'Los archivos están en la carpeta, pero PlayCaddy no pudo añadirlos',
    library_unavailable = 'No se pudo leer tu biblioteca',
    not_saved = 'No se pudo guardar lo que se encontró',
    not_queued = 'El repaso se quedó a medias, vuelve a intentarlo',
}

-- Returns {} for an unset key and nil when the store cannot be read.
local function load(key)
    local value, why = caddy.load(key)
    if not why then return value or {} end
end

local function save(key, value) return caddy.write('kv.set', {key = key, value = value}) ~= nil end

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
    local reply = caddy.call('fs.read', {scope = 'extra-metadata', op = 'list_dir', path = path})
    if not reply then return nil, 'no_folder' end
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

-- What says that a file is still the same one. The parts have their length: ("1:2", "3") is not ("1", "2:3").
local function stamp(size, modified)
    local parts = {}
    for i, part in ipairs({size, modified}) do
        local text = type(part) == 'string' and part or caddy.encode(part)
        parts[i] = #text .. ':' .. text
    end
    return PLUGIN .. '/' .. table.concat(parts, '/')
end

-- Core still checks the bytes. This rejects what the listing already rules out.
local function accept(files, entry, path, kind)
    local size = entry.size_bytes or entry.size
    if entry.is_reparse == true or entry.is_symlink == true or (size and (type(size) ~= 'number' or size <= 0 or size % 1 ~= 0 or size > kind.max)) then
        return false
    end
    local modified = entry.modified or entry.modified_at
    files[#files + 1] = {role = kind.role, mime = kind.mime, path = path, size = size,
        stamp = size and modified and stamp(size, modified) or nil}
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
    return caddy.write('media.import', {game_id = id, role = file.role, scope = 'extra-metadata', path = file.path,
        mime = file.mime, size_bytes = file.size, source = PLUGIN, replace_policy = 'atomic_new_file'})
end

local function guid_of(game)
    local guid = game and game.legacy_guid
    if type(guid) == 'string' and guid:match(GUID) then return guid:lower() end
end

local function index_key(id) return 'index:' .. id end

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
            local reply = import(id, file)
            -- A role outside this request is neither an import nor a failure.
            changed = true
            done = reply ~= nil and reply.kept ~= true and reply.skipped ~= true
            if done then
                result.imported = result.imported + 1
            elseif not reply then
                result.failed = result.failed + 1
            end
        end
        index[i] = {role = file.role, path = file.path, stamp = file.stamp, imported = done}
    end
    if changed and not save(index_key(id), {files = #index > 0 and index or nil}) then
        return nil, 'not_saved'
    end
    return result
end

local function scan(request, force)
    local guid = guid_of(request.game) or caddy.stop(said.no_guid)
    local result, reason = scan_game(request.game_id, guid, force)
    if not result then caddy.stop(said[reason]) end
    if result.failed > 0 then caddy.stop(said.import_failed) end
    result.ok = true
    return result
end

-- A library scan is a chain of jobs. The list of folders is read once: only the games that have one are
-- looked at, and when it cannot be read nothing else could be either.
local totals = {'games', 'found', 'imported', 'unchanged', 'failed', 'rejected'}

local function fail_scan(code, at)
    save('last_scan', {code = code, at = at})
    caddy.stop(said[code])
end

local function enqueue_page(page)
    return caddy.write('jobs.enqueue', {kind = KIND, priority = 'background', payload = page}) or fail_scan('not_queued', page.at)
end

local function start_scan(request)
    local at = request.generated_at
    local entries, reason = list('games')
    if not entries then fail_scan(reason, at) end
    local folders = {}
    for _, item in ipairs(entries) do
        local entry = describe(item)
        if entry and entry.name:match(GUID) then folders[#folders + 1] = entry.name:lower() end
    end
    local page = {run = request.job_id or 0, after = 0, seen = 0, at = at}
    for _, name in ipairs(totals) do page[name] = 0 end
    if not save('folders', {run = page.run, list = table.concat(folders, ' ')}) then fail_scan('not_saved', at) end
    enqueue_page(page)
    return {ok = true, pending = true, folders = #folders}
end

local function scan_page(page, job)
    local folders, wanted = load('folders'), {}
    if not folders then caddy.stop(said.not_queued) end
    if folders.run ~= page.run then return {ok = true, superseded = true} end
    for guid in folders.list:gmatch('%S+') do wanted[guid] = true end
    local known, games, after, total = pcall(caddy.page, {after_id = page.after, limit = PAGE, fields = {'legacy_guid'},
        include_hidden = true, hide_secondary_duplicates = false})
    if not known then fail_scan('library_unavailable', page.at) end
    caddy.call('jobs.progress', {job_id = job, status = 'Buscando logotipos, tráileres y música', current = page.seen, total = total})
    local more, handled, read = after, 0, 0
    for i, game in ipairs(games) do
        page.after, page.seen = game.id, page.seen + 1
        local guid = guid_of(game)
        if guid and wanted[guid] then
            local result, reason = scan_game(game.id, guid)
            if not result then fail_scan(reason, page.at) end
            page.games = page.games + 1
            for _, name in ipairs({'found', 'imported', 'unchanged', 'failed', 'rejected'}) do page[name] = page[name] + result[name] end
            handled, read = handled + result.found, read + 1
        end
        if (handled >= PAGE_FILES or read >= PAGE_FOLDERS) and i < #games then
            more = true
            break
        end
    end
    -- When not one file could be added, the rest would only fail too.
    if page.failed > 0 and page.imported + page.unchanged == 0 then fail_scan('import_failed', page.at) end
    if more then
        enqueue_page(page)
        return {ok = true, pending = true, after = page.after}
    end
    if not save('last_scan', {games = page.games, found = page.found, failed = page.failed, at = page.at}) then caddy.stop(said.not_saved) end
    if page.failed > 0 then caddy.stop(said.import_failed) end
    return {ok = true, games = page.games, found = page.found, imported = page.imported}
end

function library_sync(raw) return caddy.answer(raw, start_scan) end
function metadata_resolve(raw)
    return caddy.answer(raw, function(request) return guid_of(request.game) and scan(request) or nil end)
end
function job_run(raw)
    return caddy.answer(raw, function(request) return scan_page(request.payload, request.job_id) end)
end
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id == 'extra-metadata.scan' then return scan(request, true) end
        if request.action_id == 'extra-metadata.scan_library' then return start_scan(request) end
        caddy.stop('Extra Metadata no conoce esa acción')
    end)
end

local function badge_items(game)
    local index = load(index_key(game.id))
    local present, items = {}, {}
    for _, file in ipairs(index and index.files or {}) do present[file.role] = true end
    for _, badge in ipairs(badges) do
        if present[badge[1]] then items[#items + 1] = {label = badge[2], tone = 'muted'} end
    end
    if #items > 0 then return 'badges', {badges = items} end
end

local function buttons(game)
    if guid_of(game) then return caddy.button('extra-metadata.scan', 'Buscar logotipo, tráiler y música') end
end

local function settings()
    local last = load('last_scan') or {}
    local rows = {{label = 'Último repaso de la biblioteca', value = last.at and caddy.day(last.at) or 'Nunca'}}
    if last.code then
        rows[2] = {label = 'Resultado', value = said[last.code]}
    elseif last.at then
        rows[2] = {label = 'Juegos con carpeta', value = caddy.thousands(last.games)}
        rows[3] = {label = 'Archivos encontrados', value = caddy.thousands(last.found)}
        if last.failed > 0 then rows[4] = {label = 'Archivos que no se pudieron añadir', value = caddy.thousands(last.failed)} end
    end
    return 'metadata-rows', {rows = rows}, caddy.button('extra-metadata.scan_library', 'Buscar en toda la biblioteca')
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = buttons,
        ['game.badges'] = badge_items,
        ['settings.extra-metadata'] = settings,
    })
end
