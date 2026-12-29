local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local amazon = {
    plugin = 'amazon-library', store = 'amazon', name = 'Amazon Games',
    launcher = 'Amazon Games', play = 'Jugar en Amazon Games',
    files = { 'Fuel.json', 'installed.json', '*.json' },
}

-- Canonical Amazon product id (e.g. "amzn1.adg.product.<uuid>"), matching Playnite and nile.
function amazon.id(value)
    if type(value) == 'string' and #value <= 128 and value:match('^[a-zA-Z0-9][a-zA-Z0-9_.%-]*$') then
        return value
    end
end

function amazon.address(id)
    return 'amazon-games://play/' .. id
end

local function trim(value)
    if type(value) ~= 'string' then return nil end
    local s = value:match('^%s*(.-)%s*$')
    return text(s)
end

local function parent_dir(path)
    if type(path) ~= 'string' then return nil end
    local dir = path:match('^(.*)[/\\][^/\\]+$')
    return folder(dir)
end

local function safe_rel_path(value)
    local s = trim(value)
    if not s or #s > 512 or s:find('[|&;`$<>^"%c]') or s:find(':', 1, true) then return nil end
    if s:sub(1, 1) == '/' or s:sub(1, 1) == '\\' then return nil end
    local norm = s:gsub('\\', '/')
    if ('/' .. norm .. '/'):find('/../', 1, true) or ('/' .. norm .. '/'):find('/./', 1, true)
        or ('/' .. norm .. '/'):find('/%.%. */') then return nil end
    return norm
end

local function join_path(base, rel)
    local clean_base = folder(base)
    if not clean_base then return nil end
    local sep = clean_base:find('\\', 1, true) and '\\' or '/'
    clean_base = clean_base:gsub('[/\\]+$', '')
    local clean_rel = safe_rel_path(rel)
    if not clean_rel then return nil end
    if sep == '\\' then clean_rel = clean_rel:gsub('/', '\\') end
    return clean_base .. sep .. clean_rel
end

local function resolve_exe(install_dir, command)
    local raw = trim(command)
    if not raw or raw:find('[|&;`$<>^"%c]') then return nil end
    local direct = folder(raw)
    if direct then return direct end
    return join_path(install_dir, raw)
end

local function format_args(args)
    if is_list(args) then
        local parts = {}
        for _, item in ipairs(args) do
            local s = trim(item)
            if s and not s:find('[%c]') then
                parts[#parts + 1] = s:find('%s') and ('"' .. s:gsub('"', '') .. '"') or s
            end
        end
        return #parts > 0 and table.concat(parts, ' ') or nil
    end
    return trim(args)
end

local function build_actions(id, install_dir, command, args, work_subdir)
    local exe = install_dir and command and resolve_exe(install_dir, command)
    if exe then
        local work_dir = (work_subdir and join_path(install_dir, work_subdir)) or install_dir
        local action = {
            name = 'Jugar',
            action_type = 'file',
            path = exe,
            working_dir = work_dir,
            is_play_action = true,
        }
        local formatted = format_args(args)
        if formatted then action.arguments = formatted end
        return caddy.list({ action }), true
    end
    return caddy.list({ {
        name = amazon.play,
        action_type = 'url',
        path = amazon.address(id),
        is_play_action = true,
    } }), false
end

local function has_file_action(game)
    return game and is_list(game.actions) and game.actions[1] and game.actions[1].action_type == 'file'
end

local function record_game(found, id, name, dir, size, command, args, work_subdir)
    local clean_dir = folder(dir)
    if not id or not clean_dir then return false end
    local entry = library.installed(name, clean_dir, size)
    local actions, is_direct = build_actions(id, clean_dir, command, args, work_subdir)
    entry.actions = actions

    local existing = found[id]
    if existing then
        existing.name = existing.name or entry.name
        existing.install_directory = existing.install_directory or entry.install_directory
        existing.install_size = existing.install_size or entry.install_size
        if is_direct or not has_file_action(existing) then
            existing.actions = entry.actions
        end
    else
        found[id] = entry
    end
    return true
end

local function parse_manifest_entry(item, fallback_dir, found)
    if not is_object(item) then return false, false end
    if item.Installed == false or item.installed == false then return true, false end
    local id = amazon.id(item.ProductId or item.productId or item.Id or item.id or item.ProductSku)
    if not id then return false, false end
    local dir = folder(item.InstallDirectory or item.installDirectory or item.InstallPath
        or item.install_directory or item.path) or fallback_dir
    if not dir then return false, false end
    local title = trim(item.ProductTitle or item.productTitle or item.DisplayName
        or item.displayName or item.Title or item.title or item.name)
    local size = item.InstallSize or item.installSize or item.install_size or item.size
    local main = is_object(item.Main) and item.Main or (is_object(item.main) and item.main) or nil
    local command = (main and (main.Command or main.command))
        or item.Executable or item.executable or item.LaunchExecutable or item.command
    local args = (main and (main.Args or main.args)) or item.Args or item.args or item.arguments
    local work_subdir = main and (main.WorkingSubdirOverride or main.workingSubdirOverride)
    return record_game(found, id, title, dir, size, command, args, work_subdir), true
end

function amazon.read(file, found)
    local doc, fname = caddy.decode(file.content), library.file_name(file.path)
    if not doc then return false end

    -- nile `installed.json` (JSON array) or wrapped `{ installed = [...] }` / `{ games = [...] }`
    if is_list(doc) then
        if #doc == 0 then return true end
        local any_ok = false
        for _, item in ipairs(doc) do
            local ok = parse_manifest_entry(item, nil, found)
            if ok then any_ok = true end
        end
        return any_ok
    end

    if not is_object(doc) then return false end

    local list = is_list(doc.installed) and doc.installed
        or is_list(doc.games) and doc.games
        or is_list(doc.GameInstallInfo) and doc.GameInstallInfo
    if list then
        if #list == 0 then return true end
        local any_ok = false
        for _, item in ipairs(list) do
            local ok = parse_manifest_entry(item, nil, found)
            if ok then any_ok = true end
        end
        return any_ok
    end

    -- Fuel.json or single-game Amazon manifest JSON
    local fallback_dir = (fname == 'fuel.json' or fname:sub(-5) == '.json') and parent_dir(file.path) or nil
    local ok = parse_manifest_entry(doc, fallback_dir, found)
    return ok
end

function amazon.games()
    return nil
end

library_sync, action_invoke, ui_resolve = library.plugin(amazon)
