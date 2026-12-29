local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local oculus = {
    plugin = 'oculus-library', store = 'oculus', name = 'Oculus',
    launcher = 'Meta Quest Link', play = 'Jugar en VR',
    files = { '*.json', '*.json.mini' },
}

-- Canonical Oculus package name (`canonicalName`), matching Playnite's Oculus library extension.
function oculus.id(value)
    if type(value) == 'string' and #value <= 128 and value:match('^[a-zA-Z0-9][a-zA-Z0-9_.%-]*$') then
        return value
    end
end

local function valid_app_id(value)
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then
        return ('%.0f'):format(value)
    end
    if type(value) == 'string' and #value <= 32 and value:match('^[1-9]%d*$') then
        return value
    end
end

local function trim(value)
    if type(value) ~= 'string' then return nil end
    local s = value:match('^%s*(.-)%s*$')
    return text(s)
end

local function clean_dir(path)
    local d = folder(trim(path))
    if not d then return nil end
    if #d > 3 then d = d:gsub('[/\\]+$', '') end
    return d
end

local function parent_dir(path)
    if type(path) ~= 'string' then return nil end
    return clean_dir(path:match('^(.*)[/\\][^/\\]+$'))
end

local sync_state = { explicit_names = {} }

local function reset_sync_state()
    sync_state = { explicit_names = {} }
end

local function humanize_canonical(canonical)
    local words = {}
    for w in canonical:gmatch('[^_%-%.]+') do
        if w:lower() == 'vr' then
            words[#words + 1] = 'VR'
        else
            words[#words + 1] = w:sub(1, 1):upper() .. w:sub(2)
        end
    end
    return #words > 0 and table.concat(words, ' ') or canonical
end

local function canonical_parts(path)
    local s = trim(path)
    if not s or #s > 1024 or s:find('[|&;`$<>^"%c]') then return nil end
    local drive, rest = s:match('^([a-zA-Z]):[/\\](.*)$')
    if not drive or rest:find(':', 1, true) then return nil end
    local segs = {}
    for seg in rest:gmatch('[^/\\]+') do
        if seg == '.' or seg == '..' or seg:match('^%.+%s*$') then return nil end
        segs[#segs + 1] = seg
    end
    return drive:lower(), segs
end

local function is_strictly_inside(base_dir, candidate_path)
    local bd, bsegs = canonical_parts(base_dir)
    local cd, csegs = canonical_parts(candidate_path)
    if not bd or not cd or bd ~= cd or #csegs <= #bsegs then return false end
    for i = 1, #bsegs do
        if csegs[i]:lower() ~= bsegs[i]:lower() then return false end
    end
    return true
end

local function safe_rel_path(value)
    local s = trim(value)
    if not s or #s > 512 or s:find('[|&;`$<>^"%c]') or s:find(':', 1, true) then return nil end
    if s:sub(1, 1) == '/' or s:sub(1, 1) == '\\' then return nil end
    local segs = {}
    for seg in s:gmatch('[^/\\]+') do
        if seg == '.' or seg == '..' or seg:match('^%.+%s*$') then return nil end
        segs[#segs + 1] = seg
    end
    if #segs == 0 then return nil end
    return table.concat(segs, '/')
end

local function join_path(base, rel)
    local clean_base = clean_dir(base)
    if not clean_base then return nil end
    local sep = clean_base:find('\\', 1, true) and '\\' or '/'
    local clean_rel = safe_rel_path(rel)
    if not clean_rel then return nil end
    if sep == '\\' then clean_rel = clean_rel:gsub('/', '\\') end
    local joined = clean_base .. sep .. clean_rel
    if not is_strictly_inside(clean_base, joined) then return nil end
    return joined
end

local function resolve_exe(install_dir, raw_exe)
    local s = trim(raw_exe)
    if not s or #s > 1024 or s:find('[|&;`$<>^"%c]') or s:match('[/\\]$') then return nil end
    local candidate
    if s:match('^[a-zA-Z]:[/\\]') then
        candidate = folder(s)
    elseif s:sub(1, 1) == '/' or s:sub(1, 1) == '\\' or s:find(':', 1, true) then
        return nil
    else
        candidate = join_path(install_dir, s)
    end
    if not candidate or not is_strictly_inside(install_dir, candidate) then return nil end
    return candidate
end

local function infer_software_dir(manifest_path, canonical_name)
    if type(manifest_path) ~= 'string' then return nil end
    local root = manifest_path:match('^(.*)[/\\][Mm]anifests[/\\][^/\\]+$')
    if not root then return nil end
    return join_path(root, 'Software/' .. canonical_name)
end

local function files_total_size(files_map)
    if not is_object(files_map) then return nil end
    local total = 0
    for _, meta in pairs(files_map) do
        if is_list(meta) then
            -- Oculus manifest file tuple: [sha256, chunk_type, byte_size] (or [sha256, byte_size])
            local sz = type(meta[3]) == 'number' and meta[3] or (type(meta[2]) == 'number' and meta[2]) or 0
            if sz > 0 and sz % 1 == 0 then total = total + sz end
        elseif is_object(meta) and type(meta.size) == 'number' and meta.size > 0 and meta.size % 1 == 0 then
            total = total + meta.size
        elseif type(meta) == 'number' and meta > 0 and meta % 1 == 0 then
            total = total + meta
        end
    end
    return total > 0 and total or nil
end

local function resolve_launch_action(install_dir, launch_file, launch_params)
    local exe = resolve_exe(install_dir, launch_file)
    if not exe then return nil end
    local action = {
        name = oculus.play,
        action_type = 'file',
        path = exe,
        working_dir = parent_dir(exe) or install_dir,
        is_play_action = true,
    }
    local params = trim(launch_params)
    if params and not params:find('[%c]') then
        action.arguments = params
    end
    return caddy.list({ action })
end

function oculus.read(file, found)
    local fname = library.file_name(file.path)
    if not (fname:match('%.json$') or fname:match('%.json%.mini$')) then return false end
    local doc = caddy.decode(file.content)
    if not is_object(doc) then return false end

    local canonical = oculus.id(doc.canonicalName)
    if not canonical then return false end

    -- Skip Oculus core runtime packages, redistributables and DLC asset bundles.
    if doc.isCore == true or doc.isAssetBundle == true then return true end
    local pkg_type = type(doc.packageType) == 'string' and doc.packageType:upper() or nil
    if pkg_type and pkg_type ~= 'APP' then return true end
    if canonical:lower():match('_assets$') or fname:match('_assets%.json') then return true end

    local dir = clean_dir(doc.installDirectory or doc.installPath) or infer_software_dir(file.path, canonical)
    if not dir then return false end

    local explicit_name = trim(doc.displayName or doc.name)
    local display_name = explicit_name or humanize_canonical(canonical)
    local size = (type(doc.installSize) == 'number' and doc.installSize > 0 and doc.installSize)
        or (type(doc.size) == 'number' and doc.size > 0 and doc.size)
        or files_total_size(doc.files)
    local launch_file = trim(doc.launchFile) or trim(doc.launchFile2D)
    local actions = resolve_launch_action(dir, launch_file, doc.launchParameters)
    local app_id = valid_app_id(doc.appId)

    local entry = library.installed(display_name, dir, size)
    if app_id and app_id ~= canonical then entry.product_id = app_id end
    if actions then entry.actions = actions end

    local existing = found[canonical]
    if existing then
        if explicit_name then
            existing.name = explicit_name
            sync_state.explicit_names[canonical] = true
        elseif not existing.name then
            existing.name = entry.name
        end
        existing.install_size = existing.install_size or entry.install_size
        existing.product_id = existing.product_id or entry.product_id
        if entry.actions then
            -- Prefer the action that carries launchParameters (full .json over .json.mini).
            if not existing.actions or (entry.actions[1].arguments and not existing.actions[1].arguments) then
                existing.actions = entry.actions
            end
        end
    else
        if explicit_name then sync_state.explicit_names[canonical] = true end
        found[canonical] = entry
    end
    return true
end

function oculus.games()
    return nil
end

oculus.actions = {
    play = function(request)
        local id = library.own_id(oculus, request.game)
        if not id then
            caddy.stop('Este juego no es de ' .. oculus.name)
        elseif not request.game.is_installed then
            caddy.stop('Este juego no está instalado en este PC')
        end
        local done, reason = caddy.write('launch.request', { game_id = request.game_id })
        if not done then
            caddy.stop('No se pudo abrir ' .. oculus.launcher, reason)
        end
        return { ok = true }
    end,
}

local base_sync, base_action, base_ui = library.plugin(oculus)

function library_sync(raw)
    reset_sync_state()
    return base_sync(raw)
end

function action_invoke(raw)
    reset_sync_state()
    return base_action(raw)
end

function ui_resolve(raw)
    local req = caddy.decode(raw)
    if is_object(req) and req.slot == 'game.context_actions' then
        local game = is_object(req.game) and req.game or {}
        if library.own_id(oculus, game) and game.is_installed then
            return caddy.encode({
                slot = 'game.context_actions',
                component = 'actions',
                payload = { actions = { { id = 'oculus.play', label = oculus.play } } },
            })
        end
        return 'null'
    end
    return base_ui(raw)
end
