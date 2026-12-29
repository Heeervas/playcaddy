local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local itch = {
    plugin = 'itch-library', store = 'itch', name = 'itch.io',
    launcher = 'la app de itch.io', play = 'Jugar desde itch.io',
    files = { 'receipt.json', '*.receipt.json', 'installed.json', '*.json' },
}

-- Canonical itch.io numeric game id, matching butler receipts and Playnite's itch plugin.
function itch.id(value)
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then
        return ('%.0f'):format(value)
    end
    if type(value) == 'string' and #value <= 20 and value:match('^[1-9]%d*$') then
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

local function install_dir_from_receipt_path(path)
    if type(path) ~= 'string' then return nil end
    -- `<install_dir>/.itch/receipt.json` -> `<install_dir>`
    local stripped = path:match('^(.*)[/\\]%.itch[/\\][^/\\]+$')
    if stripped then return clean_dir(stripped) end
    return clean_dir(path:match('^(.*)[/\\][^/\\]+$'))
end

local function is_ignored_exe(rel_path)
    local name = library.file_name(rel_path)
    if not name:match('%.exe$') then return true end
    local stem = name:sub(1, -5)
    for _, pat in ipairs({ '^unins', '^uninstall', '^setup', 'unitycrashhandler', 'crashreporter', 'crashpad',
        'vcredist', 'vc_redist', 'dxsetup', '^updater', '^config', '^settings' }) do
        if stem:match(pat) then return true end
    end
    return false
end

local function pick_candidate_exe(install_dir, explicit, verdict, file_list)
    if explicit then
        local direct = resolve_exe(install_dir, explicit)
        if direct then return direct end
    end
    if is_object(verdict) and is_list(verdict.candidates) then
        local best_path, best_depth, best_size = nil, 999, -1
        for _, cand in ipairs(verdict.candidates) do
            if is_object(cand) and type(cand.path) == 'string' then
                local flavor = type(cand.flavor) == 'string' and cand.flavor:lower() or nil
                local is_win = (not flavor or flavor == 'windows' or flavor == 'exe')
                    and not is_ignored_exe(cand.path)
                if is_win then
                    local joined = resolve_exe(install_dir, cand.path)
                    local depth = type(cand.depth) == 'number' and cand.depth or 10
                    local size = type(cand.size) == 'number' and cand.size or 0
                    if joined and (depth < best_depth or (depth == best_depth and size > best_size)) then
                        best_path, best_depth, best_size = joined, depth, size
                    end
                end
            end
        end
        if best_path then return best_path end
    end
    if is_list(file_list) then
        local exes = {}
        for _, rel in ipairs(file_list) do
            if type(rel) == 'string' and not rel:find('[/\\]') and not is_ignored_exe(rel) then
                local joined = join_path(install_dir, rel)
                if joined then exes[#exes + 1] = joined end
            end
        end
        if #exes == 1 then return exes[1] end
    end
    return nil
end

local function parse_receipt_entry(item, fallback_dir, found)
    if not is_object(item) then return false end
    local game = is_object(item.game) and item.game or item
    local info = is_object(item.installInfo) and item.installInfo or item
    local id = itch.id(game.id or item.gameId or item.game_id)
    if not id then return false end

    -- Skip non-game itch items (tools, assets, soundtracks, comics, books).
    local class = type(game.classification) == 'string' and game.classification:lower() or nil
    if class and class ~= 'game' then return true end

    local verdict = is_object(info.verdict) and info.verdict or (is_object(item.verdict) and item.verdict) or nil
    local dir = clean_dir(info.installFolder or info.installDirectory or info.install_directory
        or (verdict and verdict.basePath) or item.path) or fallback_dir
    if not dir then return false end

    local title = trim(game.title or game.name or item.title or item.name)
    local size = (verdict and verdict.totalSize) or info.installedSize or info.installSize or item.size
    local exe = pick_candidate_exe(dir, info.executable or item.executable or item.launchExe, verdict, info.files or item.files)

    local entry = library.installed(title, dir, size)
    if exe then
        entry.actions = caddy.list({ {
            name = 'Jugar',
            action_type = 'file',
            path = exe,
            working_dir = dir,
            is_play_action = true,
        } })
    end

    local existing = found[id]
    if existing then
        existing.name = existing.name or entry.name
        existing.install_size = existing.install_size or entry.install_size
        if entry.actions and not existing.actions then
            existing.actions = entry.actions
        end
    else
        found[id] = entry
    end
    return true
end

local function is_known_manifest_file(fname)
    return fname == 'receipt.json' or fname:match('%.receipt%.json$') ~= nil or fname == 'installed.json'
end

local function looks_like_itch_obj(item)
    if not is_object(item) then return false end
    return item.game ~= nil or item.gameId ~= nil or item.game_id ~= nil
        or item.installInfo ~= nil or item.verdict ~= nil
        or item.caves ~= nil or item.installs ~= nil or item.receipts ~= nil or item.games ~= nil
        or item.installFolder ~= nil or item.installDirectory ~= nil or item.install_directory ~= nil
end

function itch.read(file, found)
    local fname = library.file_name(file.path)
    local known_file = is_known_manifest_file(fname)
    local doc = caddy.decode(file.content)
    if not doc then return false end

    if is_list(doc) then
        if #doc == 0 then return true end
        local any_ok, any_manifest = false, false
        for _, item in ipairs(doc) do
            if looks_like_itch_obj(item) then any_manifest = true end
            if parse_receipt_entry(item, nil, found) then any_ok = true end
        end
        if any_ok then return true end
        return not known_file and not any_manifest
    end

    if not is_object(doc) then return not known_file end

    local list = is_list(doc.caves) and doc.caves
        or is_list(doc.installs) and doc.installs
        or is_list(doc.receipts) and doc.receipts
        or is_list(doc.games) and doc.games
    if list then
        if #list == 0 then return true end
        local any_ok = false
        for _, item in ipairs(list) do
            if parse_receipt_entry(item, nil, found) then any_ok = true end
        end
        return any_ok
    end

    local fallback_dir = install_dir_from_receipt_path(file.path)
    if parse_receipt_entry(doc, fallback_dir, found) then return true end
    return not known_file and not looks_like_itch_obj(doc)
end

function itch.games()
    return nil
end

itch.actions = {
    play = function(request)
        local id = library.own_id(itch, request.game)
        if not id then
            caddy.stop('Este juego no es de ' .. itch.name)
        elseif not request.game.is_installed then
            caddy.stop('Este juego no está instalado en este PC')
        end
        local done, reason = caddy.write('launch.request', { game_id = request.game_id })
        if not done then
            caddy.stop('No se pudo abrir ' .. itch.launcher, reason)
        end
        return { ok = true }
    end,
}

local base_sync, base_action, base_ui = library.plugin(itch)
library_sync, action_invoke = base_sync, base_action

function ui_resolve(raw)
    local req = caddy.decode(raw)
    if is_object(req) and req.slot == 'game.context_actions' then
        local game = is_object(req.game) and req.game or {}
        if library.own_id(itch, game) and game.is_installed then
            return caddy.encode({
                slot = 'game.context_actions',
                component = 'actions',
                payload = { actions = { { id = 'itch.play', label = itch.play } } },
            })
        end
        return 'null'
    end
    return base_ui(raw)
end
