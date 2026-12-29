local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local rockstar = {
    plugin = 'rockstar-library', store = 'rockstar', name = 'Rockstar Games',
    launcher = 'Rockstar Games Launcher', play = 'Jugar en Rockstar Games',
    files = { 'titles.dat', 'launcher_config.json', 'launcher_config.dat', '*.json' },
}

local KNOWN_TITLES = {
    gta5 = 'Grand Theft Auto V',
    gtav_enhanced = 'Grand Theft Auto V Enhanced',
    rdr2 = 'Red Dead Redemption 2',
    rdr = 'Red Dead Redemption',
    rdr1 = 'Red Dead Redemption',
    lanoire = 'L.A. Noire',
    lanoirevr = 'L.A. Noire: The VR Case Files',
    bully = 'Bully: Scholarship Edition',
    mp3 = 'Max Payne 3',
    gta3 = 'Grand Theft Auto III',
    gta3_unreal = 'Grand Theft Auto III – The Definitive Edition',
    gtavc = 'Grand Theft Auto: Vice City',
    gtavc_unreal = 'Grand Theft Auto: Vice City – The Definitive Edition',
    gtasa = 'Grand Theft Auto: San Andreas',
    gtasa_unreal = 'Grand Theft Auto: San Andreas – The Definitive Edition',
}

local sync_state = { launcher_exe = nil }

local function reset_sync_state()
    sync_state = { launcher_exe = nil }
end

function rockstar.id(value)
    if type(value) ~= 'string' or #value > 64 then return nil end
    local low = value:lower()
    if low:match('^[a-z0-9][a-z0-9_.%-]*$') then return low end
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

local function valid_launcher_exe(path)
    local s = trim(path)
    if not s or s:match('[/\\]$') then return nil end
    local p = folder(s)
    if not p then return nil end
    local _, segs = canonical_parts(p)
    if not segs or #segs == 0 then return nil end
    local base = segs[#segs]:lower()
    if base == 'launcher.exe' or base == 'launcherpatcher.exe' then return p end
end

local function make_actions(id, install_dir, exe_path, args, launcher_exe)
    local list = {}
    if exe_path then
        local action = {
            name = 'Jugar',
            action_type = 'file',
            path = exe_path,
            working_dir = parent_dir(exe_path) or install_dir,
            is_play_action = true,
        }
        local clean_args = trim(args)
        if clean_args then action.arguments = clean_args end
        list[#list + 1] = action
    end
    local launcher = launcher_exe or sync_state.launcher_exe
    if launcher then
        list[#list + 1] = {
            name = rockstar.play,
            action_type = 'file',
            path = launcher,
            arguments = '-minmodeApp=' .. id,
            working_dir = parent_dir(launcher),
            is_play_action = #list == 0,
        }
    end
    return #list > 0 and caddy.list(list) or nil
end

local function backfill_launcher(found)
    if not sync_state.launcher_exe then return end
    for id, game in pairs(found) do
        if not game.actions then
            game.actions = make_actions(id, game.install_directory, nil, nil, sync_state.launcher_exe)
        end
    end
end

local function has_direct_exe(game)
    return game and is_list(game.actions) and game.actions[1] and game.actions[1].name == 'Jugar'
end

local function parse_title_object(item, found)
    if not is_object(item) then return false end
    if item.installed == false or item.Installed == false or item.isInstalled == false then return true end
    local id = rockstar.id(item.titleName or item.TitleName or item.id or item.Id or item.productId or item.slug)
    local dir = clean_dir(item.installFolder or item.InstallFolder or item.installDirectory
        or item.install_directory or item.installPath or item.path)
    if not id or not dir then return false end
    local name = trim(item.friendlyName or item.FriendlyName or item.displayName
        or item.DisplayName or item.name or item.title) or KNOWN_TITLES[id]
    local size = item.installSize or item.InstallSize or item.install_size or item.size
    local exe = resolve_exe(dir, item.launchExe or item.LaunchExe or item.executable or item.exe)
    local args = item.launchArgs or item.LaunchArgs or item.arguments
    local entry = library.installed(name, dir, size)
    entry.actions = make_actions(id, dir, exe, args, sync_state.launcher_exe)

    local existing = found[id]
    if existing then
        existing.name = existing.name or entry.name
        existing.install_size = existing.install_size or entry.install_size
        if exe or not has_direct_exe(existing) then
            existing.actions = entry.actions or existing.actions
        end
    else
        found[id] = entry
    end
    return true
end

-- INI / section key-value fallback parser for plain-text titles.dat / launcher_config.dat.
local function parse_dat_sections(content, found)
    if type(content) ~= 'string' or #content > 65536 then return false end
    local sections, current, pairs_seen = {}, nil, 0
    for line in (content .. '\n'):gmatch('([^\r\n]*)\r?\n') do
        local s = line:match('^%s*(.-)%s*$')
        if s ~= '' and s:sub(1, 1) ~= '#' and s:sub(1, 1) ~= ';' then
            local header = s:match('^%[([^%]]+)%]$')
            if header then
                current = { _section = header:match('^%s*(.-)%s*$') }
                sections[#sections + 1] = current
            else
                local k, v = s:match('^([%w_%-]+)%s*[=:]%s*(.*)$')
                if not k then return false end
                local clean_v = v:match('^%s*(.-)%s*$')
                local quoted = clean_v:match('^"(.*)"$') or clean_v:match("^'(.*)'$")
                if quoted then clean_v = quoted end
                if not current then
                    current = {}
                    sections[#sections + 1] = current
                end
                current[k:lower()] = clean_v
                pairs_seen = pairs_seen + 1
            end
        end
    end
    if pairs_seen == 0 then return false end

    local understood = false
    for _, sec in ipairs(sections) do
        local lex = valid_launcher_exe(sec.launcherexe or sec.launcherpath or sec.launcher)
        if lex then
            sync_state.launcher_exe = lex
            backfill_launcher(found)
            understood = true
        end
        local id = sec.titlename or sec.id or (sec._section and sec._section:lower() ~= 'launcher' and sec._section)
        local dir = sec.installfolder or sec.installdirectory or sec.installpath or sec.path
        if id and dir then
            local obj = {
                titleName = id,
                friendlyName = sec.friendlyname or sec.displayname or sec.name,
                installFolder = dir,
                launchExe = sec.launchexe or sec.executable or sec.exe,
                launchArgs = sec.launchargs or sec.arguments,
                installSize = tonumber(sec.installsize or sec.size),
                installed = sec.installed ~= 'false' and sec.installed ~= '0',
            }
            if parse_title_object(obj, found) then understood = true end
        end
    end
    return understood
end

local function is_known_manifest_file(fname)
    return fname == 'titles.dat' or fname == 'launcher_config.json' or fname == 'launcher_config.dat'
end

local function looks_like_rockstar_obj(item)
    if not is_object(item) then return false end
    if item.titleName ~= nil or item.TitleName ~= nil or item.installFolder ~= nil or item.InstallFolder ~= nil
        or item.installDirectory ~= nil or item.install_directory ~= nil or item.installPath ~= nil
        or item.launcherExe ~= nil or item.launcherPath ~= nil or item.LauncherExe ~= nil or item.LauncherPath ~= nil
        or item.titles ~= nil or item.Titles ~= nil or item.games ~= nil then
        return true
    end
    return (item.id ~= nil or item.Id ~= nil)
        and (item.path ~= nil or item.launchExe ~= nil or item.LaunchExe ~= nil)
end

function rockstar.read(file, found)
    local fname = library.file_name(file.path)
    local known_file = is_known_manifest_file(fname)
    local doc = caddy.decode(file.content)
    if doc then
        if is_list(doc) then
            if #doc == 0 then return true end
            local any_ok, any_manifest = false, false
            for _, item in ipairs(doc) do
                if looks_like_rockstar_obj(item) then any_manifest = true end
                if parse_title_object(item, found) then any_ok = true end
            end
            if any_ok then return true end
            return not known_file and not any_manifest
        end
        if not is_object(doc) then return not known_file end

        local understood = false
        local lex = valid_launcher_exe(doc.launcherExe or doc.launcherPath or doc.LauncherExe or doc.LauncherPath)
        if lex then
            sync_state.launcher_exe = lex
            backfill_launcher(found)
            understood = true
        end

        local list = is_list(doc.titles) and doc.titles
            or is_list(doc.Titles) and doc.Titles
            or is_list(doc.games) and doc.games
        if list then
            if #list == 0 then return true end
            for _, item in ipairs(list) do
                if parse_title_object(item, found) then understood = true end
            end
            return understood
        end

        if is_object(doc.titles) then
            for key, item in pairs(doc.titles) do
                if is_object(item) then
                    if not item.titleName and not item.id then item.titleName = key end
                    if parse_title_object(item, found) then understood = true end
                end
            end
            return understood
        end

        if parse_title_object(doc, found) then understood = true end
        if understood then return true end
        return not known_file and not looks_like_rockstar_obj(doc)
    end

    -- Non-JSON text `titles.dat` / `launcher_config.dat`
    if fname:match('%.dat$') or fname:match('%.ini$') or fname:match('%.cfg$') then
        return parse_dat_sections(file.content, found)
    end
    return false
end

function rockstar.games()
    return nil
end

rockstar.actions = {
    play = function(request)
        local id = library.own_id(rockstar, request.game)
        if not id then
            caddy.stop('Este juego no es de ' .. rockstar.name)
        elseif not request.game.is_installed then
            caddy.stop('Este juego no está instalado en este PC')
        end
        local done, reason = caddy.write('launch.request', { game_id = request.game_id })
        if not done then
            caddy.stop('No se pudo abrir ' .. rockstar.launcher, reason)
        end
        return { ok = true }
    end,
}

local base_sync, base_action, base_ui = library.plugin(rockstar)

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
        if library.own_id(rockstar, game) and game.is_installed then
            return caddy.encode({
                slot = 'game.context_actions',
                component = 'actions',
                payload = { actions = { { id = 'rockstar.play', label = rockstar.play } } },
            })
        end
        return 'null'
    end
    return base_ui(raw)
end
