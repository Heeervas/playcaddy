local library, is_object = caddy.library, caddy.is_object
local text, folder = library.text, library.folder

local riot = {
    plugin = 'riot-library', store = 'riot', name = 'Riot Games',
    launcher = 'Riot Client', play = 'Jugar en Riot Client',
    files = { 'RiotClientInstalls.json', 'product_settings.yaml', '*.product_install_settings.yaml' },
}

local KNOWN_PRODUCTS = {
    valorant = 'VALORANT',
    league_of_legends = 'League of Legends',
    tft = 'Teamfight Tactics',
    bacon = 'Legends of Runeterra',
    lion = '2XKO',
}

local IGNORED_PRODUCTS = {
    riot_client = true,
    keystone = true,
    keystonefoundation = true,
}

-- Per-sync scratch state so RiotClientInstalls.json and YAML files can arrive in any order.
local sync_state = { client_exe = nil, patchlines = {} }

local function reset_sync_state()
    sync_state = { client_exe = nil, patchlines = {} }
end

function riot.id(value)
    if type(value) ~= 'string' or #value > 64 then return nil end
    local low = value:lower()
    if low:match('^[a-z0-9][a-z0-9_%-]*$') and not IGNORED_PRODUCTS[low] then
        return low
    end
end

local function valid_patchline(value)
    if type(value) ~= 'string' or #value > 32 then return nil end
    local low = value:lower()
    if low:match('^[a-z0-9][a-z0-9_%-]*$') then return low end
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

local function valid_client_exe(path)
    local p = folder(trim(path))
    if not p then return nil end
    if p:lower():match('riotclientservices%.exe$') then return p end
end

local function humanize_product(id)
    if KNOWN_PRODUCTS[id] then return KNOWN_PRODUCTS[id] end
    local words = {}
    for w in id:gmatch('[^_%-]+') do
        words[#words + 1] = w:sub(1, 1):upper() .. w:sub(2)
    end
    return #words > 0 and table.concat(words, ' ') or id
end

local function infer_product_from_dir(dir)
    local low = dir:lower():gsub('\\', '/')
    if low:find('/riot client', 1, true) or low:match('/riot client$') then return nil end
    if low:find('/valorant', 1, true) or low:match('/valorant$') then return 'valorant' end
    if low:find('/league of legends', 1, true) or low:match('/league of legends$') then return 'league_of_legends' end
    if low:find('/teamfight tactics', 1, true) then return 'tft' end
    if low:find('/legends of runeterra', 1, true) or low:find('/lor', 1, true) then return 'bacon' end
    if low:find('/2xko', 1, true) or low:find('/lion', 1, true) then return 'lion' end
    return nil
end

local function make_riot_action(client_exe, product_id, patchline)
    if not client_exe then return nil end
    local line = valid_patchline(patchline) or 'live'
    return caddy.list({ {
        name = riot.play,
        action_type = 'file',
        path = client_exe,
        arguments = '--launch-product=' .. product_id .. ' --launch-patchline=' .. line,
        working_dir = parent_dir(client_exe),
        is_play_action = true,
    } })
end

local function refresh_actions(found)
    if not sync_state.client_exe then return end
    for id, game in pairs(found) do
        local line = sync_state.patchlines[id] or 'live'
        game.actions = make_riot_action(sync_state.client_exe, id, line)
    end
end

local function upsert_game(found, product_id, install_dir, patchline, client_exe, display_name)
    local id = riot.id(product_id)
    local dir = clean_dir(install_dir)
    if not id or not dir then return false end
    local line = valid_patchline(patchline) or 'live'
    local exe = valid_client_exe(client_exe) or sync_state.client_exe
    sync_state.patchlines[id] = line

    local existing = found[id]
    if existing then
        existing.name = display_name or existing.name or humanize_product(id)
        existing.install_directory = dir
        if exe then existing.actions = make_riot_action(exe, id, line) end
    else
        local entry = library.installed(display_name or humanize_product(id), dir)
        if exe then entry.actions = make_riot_action(exe, id, line) end
        found[id] = entry
    end
    return true
end

-- Restricted YAML key-value parser for Riot `product_settings.yaml` and `*.product_install_settings.yaml`.
local function parse_yaml(content)
    if type(content) ~= 'string' or #content > 65536 then return nil end
    local fields, count = {}, 0
    for line in (content .. '\n'):gmatch('([^\r\n]*)\r?\n') do
        local stripped = line:match('^%s*(.-)%s*$')
        if stripped ~= '' and stripped:sub(1, 1) ~= '#' and stripped ~= '---' then
            local key, raw_val = stripped:match('^([%w_%-]+)%s*:%s*(.*)$')
            if not key then
                -- Ignore YAML list items (`- ...`) inside unrelated sections, reject garbage lines.
                if stripped:sub(1, 1) ~= '-' then return nil end
            else
                local val = raw_val:match('^%s*(.-)%s*$')
                if val ~= '' then
                    local quoted = val:match('^"(.*)"$') or val:match("^'(.*)'$")
                    if quoted then
                        val = quoted:gsub('\\\\', '\\'):gsub('\\"', '"')
                    else
                        val = val:gsub('%s+#.*$', '')
                    end
                    fields[key:lower()] = val
                    count = count + 1
                end
            end
        end
    end
    if count == 0 then return nil end
    return fields
end

local function product_from_path(path)
    local fname = library.file_name(path)
    local prod, line = fname:match('^([a-z0-9_%-]+)%.([a-z0-9_%-]+)%.product_install_settings%.ya?ml$')
    if prod then return prod, line end
    prod, line = fname:match('^([a-z0-9_%-]+)%.([a-z0-9_%-]+)%.product_settings%.ya?ml$')
    if prod then return prod, line end
    -- Check parent directory name like `.../Metadata/valorant.live/product_settings.yaml`
    local norm = path:lower():gsub('\\', '/')
    prod, line = norm:match('/([a-z0-9_%-]+)%.([a-z0-9_%-]+)/[^/]+$')
    if prod then return prod, line end
    return nil, nil
end

local function read_installs_json(content, found)
    local doc = caddy.decode(content)
    if not is_object(doc) then return false end
    local exe = valid_client_exe(doc.rc_live) or valid_client_exe(doc.rc_default)
    if not exe and is_object(doc.patchlines) then
        for _, candidate in pairs(doc.patchlines) do
            exe = valid_client_exe(candidate)
            if exe then break end
        end
    end
    if not exe and is_object(doc.associated_client) then
        for _, candidate in pairs(doc.associated_client) do
            exe = valid_client_exe(candidate)
            if exe then break end
        end
    end
    if not exe and not is_object(doc.associated_client) then return false end
    if exe then
        sync_state.client_exe = exe
        refresh_actions(found)
    end
    if is_object(doc.associated_client) then
        for raw_dir, raw_exe in pairs(doc.associated_client) do
            local dir = clean_dir(raw_dir)
            local client = valid_client_exe(raw_exe) or sync_state.client_exe
            local prod = dir and infer_product_from_dir(dir)
            if prod and not found[prod] then
                upsert_game(found, prod, dir, 'live', client)
            elseif prod and found[prod] and client and not found[prod].actions then
                found[prod].actions = make_riot_action(client, prod, sync_state.patchlines[prod] or 'live')
            end
        end
    end
    return true
end

function riot.read(file, found)
    local fname = library.file_name(file.path)
    if fname == 'riotclientinstalls.json' then
        return read_installs_json(file.content, found)
    end
    if fname:match('%.ya?ml$') then
        local fields = parse_yaml(file.content)
        if not fields then return false end
        local path_prod, path_line = product_from_path(file.path)
        local prod = fields.product_id or fields.product_name or path_prod
        local dir = fields.product_install_full_path or fields.install_path
        if not prod and dir then prod = infer_product_from_dir(dir) end
        if not prod then return false end
        local low = prod:lower()
        if IGNORED_PRODUCTS[low] then return true end
        local id = riot.id(low)
        if not id or not clean_dir(dir) then return false end
        local line = fields.patchline or path_line or 'live'
        local root_dir = clean_dir(fields.product_install_root)
        local fallback_exe = valid_client_exe(fields.riot_client_exe)
            or sync_state.client_exe
            or (root_dir and (root_dir .. '/Riot Client/RiotClientServices.exe'))
        return upsert_game(found, id, dir, line, fallback_exe, trim(fields.display_name))
    end
    return false
end

function riot.games()
    return nil
end

riot.actions = {
    play = function(request)
        local id = library.own_id(riot, request.game)
        if not id then
            caddy.stop('Este juego no es de ' .. riot.name)
        elseif not request.game.is_installed then
            caddy.stop('Este juego no está instalado en este PC')
        end
        local done, reason = caddy.write('launch.request', { game_id = request.game_id })
        if not done then
            caddy.stop('No se pudo abrir ' .. riot.launcher, reason)
        end
        return { ok = true }
    end,
}

local base_sync, base_action, base_ui = library.plugin(riot)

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
        if library.own_id(riot, game) and game.is_installed then
            return caddy.encode({
                slot = 'game.context_actions',
                component = 'actions',
                payload = { actions = { { id = 'riot.play', label = riot.play } } },
            })
        end
        return 'null'
    end
    return base_ui(raw)
end
