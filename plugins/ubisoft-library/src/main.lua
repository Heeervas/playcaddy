-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null, empty_array = {}, {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

-- Build the substitution table once, not once per escaped byte.
local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t', [string.char(127)] = '\\u007f'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end

local function utf8(n)
    local function tail(x) return 128 + math.floor(x) % 64 end
    if n < 128 then return string.char(n) end
    if n < 2048 then return string.char(192 + math.floor(n / 64), tail(n)) end
    if n < 65536 then return string.char(224 + math.floor(n / 4096), tail(n / 64), tail(n)) end
    return string.char(240 + math.floor(n / 262144), tail(n / 4096), tail(n / 64), tail(n))
end

local function decode(s)
    assert(type(s) == 'string' and #s <= 65536)
    local pos = 1
    local function peek()
        pos = s:find('[^ \r\n\t]', pos) or #s + 1
        return s:sub(pos, pos)
    end
    local function hex()
        local h = s:match('^%x%x%x%x', pos)
        pos = pos + 4
        return tonumber(assert(h), 16)
    end
    local function quoted()
        local parts = {}
        pos = pos + 1
        while true do
            local stop = assert(s:find('["\\%c]', pos))
            parts[#parts + 1] = s:sub(pos, stop - 1)
            pos = stop + 1
            local c = s:sub(stop, stop)
            if c == '"' then return table.concat(parts) end
            assert(c == '\\')
            local esc = s:sub(pos, pos)
            pos = pos + 1
            if esc == 'u' then
                local n = hex()
                if n >= 55296 and n <= 56319 then
                    assert(s:sub(pos, pos + 1) == '\\u')
                    pos = pos + 2
                    local low = hex()
                    assert(low >= 56320 and low <= 57343)
                    n = 65536 + (n - 55296) * 1024 + low - 56320
                end
                assert(n < 55296 or n > 57343)
                parts[#parts + 1] = utf8(n)
            else
                parts[#parts + 1] = assert(escapes[esc])
            end
        end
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
            -- Preserve [] versus {} for both JSON text and embedded records.
            if c == '[' and #result == 0 then return empty_array end
            return result
        end
        local token = assert(s:match('^[%w%.%+%-]+', pos))
        pos = pos + #token
        if token == 'null' then return null end
        if token == 'true' then return true end
        if token == 'false' then return false end
        local mantissa = token:gsub('[eE][+-]?%d+$', '')
        assert(not mantissa:match('^%-?0%d'))
        assert(mantissa:match('^%-?%d+$') or mantissa:match('^%-?%d+%.%d+$'))
        local number = assert(tonumber(token))
        assert(math.abs(number) < math.huge)
        return number
    end
    local result = value(0)
    assert(peek() == '')
    return result
end

-- Only encode locally built objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        if not v:find('["\\%c]') then return '"' .. v .. '"' end
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    for k, item in pairs(v) do out[#out + 1] = encode(k) .. ':' .. encode(item) end
    return '{' .. table.concat(out, ',') .. '}'
end

local function rpc(method, args)
    local ok, raw = pcall(host_call, method, encode(args))
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or result == null then return nil end
    if result ~= true and type(result) ~= 'table' then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

local store, plugin, label = 'ubisoft', 'ubisoft-library', 'Ubisoft Connect'

local function record(v)
    return type(v) == 'table' and v ~= null
end

local function text(v)
    if type(v) == 'string' and #v <= 1024 and v:find('%S') and not v:find('%c') then return v end
end

local function document(v)
    if type(v) ~= 'string' then return v end
    local ok, parsed = pcall(decode, v)
    if ok then return parsed end
end

-- The broker binds an opaque account session to the provider, never to a URL parameter.
local function fetch(url)
    local reply = rpc('http.request', {url = url, method = 'GET', provider = plugin})
    if not record(reply) or (reply.status_code or reply.status) ~= 200 then return nil end
    local body = reply.body
    if record(body) and type(body[1]) == 'number' then
        local bytes = {}
        for i, b in ipairs(body) do
            if type(b) ~= 'number' or b < 0 or b > 255 or b % 1 ~= 0 then return nil end
            bytes[i] = string.char(b)
        end
        body = table.concat(bytes)
    end
    return document(body)
end

local function game(id)
    return {plugin_id = plugin, source = store, store_game_id = id}
end

-- Only an exact source on the game is evidence. A routing plugin_id on the
-- envelope is not. Fail closed if any supplied provenance contradicts it.
local function owned(p)
    if p.game ~= nil and not record(p.game) then return nil end
    local g = p.game or p
    local seen = p.game ~= nil and g.plugin_id == plugin
    for _, field in ipairs({'source', 'primary_source', 'source_plugin'}) do
        if p[field] ~= nil and p[field] ~= store and p[field] ~= plugin then return nil end
        if g[field] ~= nil then
            if g[field] ~= store and g[field] ~= plugin then return nil end
            seen = true
        end
    end
    if not seen or (p.plugin_id ~= nil and p.plugin_id ~= plugin) then return nil end
    if g.plugin_id ~= nil and g.plugin_id ~= plugin then return nil end
    if p.store_game_id ~= nil and p.store_game_id ~= g.store_game_id then return nil end
    return g
end

local function progress(p, percent, status)
    local job = valid_id(p.job_id) and p.job_id or text(p.job_id)
    rpc('jobs.progress', {job_id = job, percent = percent, status = status})
end

local patterns = {'cache/configurations', 'cache/configurations/*', 'installs/*.json'}
local endpoint = 'https://public-ubiservices.ubi.com/v1/profiles/me/games'
local local_groups = {'configurations', 'installs', 'installations', 'manifests', 'games'}
local web_groups = {'games', 'ownedGames', 'products'}
local local_document = document

local function store_id(v)
    if valid_id(v) then return encode(v) end
    if type(v) ~= 'string' or #v > 64 then return nil end
    if v:match('^[1-9]%d*$') then return v end
    if v:match('^[A-Za-z0-9][A-Za-z0-9_%-]*$') and not v:match('^%d+$') then return v:lower() end
end

-- A configuration can link an account space to a numeric Connect launch ID.
-- Never join two products merely because their names are the same.
local function identity(item, aliases)
    local space = store_id(item.spaceId or item.space_id)
    local launch = store_id(item.launchId or item.launch_id or item.uplayId or item.launchGameId)
    if space and launch then
        if aliases[space] and aliases[space] ~= launch then return nil end
        aliases[space] = launch
    end
    return launch or space or store_id(item.gameId or item.id)
end

local function play_uri(id) return 'uplay://launch/' .. id .. '/0' end

local function directory(item)
    local install = record(item.install) and item.install or {}
    return item.installDirectory or item.installDir or item.installPath or item.install_path
        or item.path or install.directory or install.path
end

local function add_records(doc, groups, items, aliases)
    if not record(doc) then return false end
    local function add(item)
        if not record(item) then return false end
        local id = identity(item, aliases)
        if not id then return false end
        items[#items + 1] = {id = id, data = item}
        return true
    end
    local function list(rows)
        if not record(rows) or (#rows == 0 and next(rows)) then return false end
        for _, item in ipairs(rows) do
            if item ~= null and not add(item) then return false end
        end
        return true
    end
    if doc == empty_array or #doc > 0 then return list(doc) end
    local found = false
    for _, key in ipairs(groups) do
        if doc[key] ~= nil then
            if not list(doc[key]) then return false end
            found = true
        end
    end
    return found or add(doc)
end

local function scan(p)
    local files = p.files
    if files == nil then
        local reply = rpc('fs.read', {scope = store, patterns = patterns})
        if record(reply) and not reply.partial and reply.complete ~= false then files = reply.files end
    end
    if not record(files) or (#files == 0 and next(files)) then return nil end
    local items, aliases = {}, {}
    for _, file in ipairs(files) do
        if not record(file) or file.error or file.ok == false then return nil end
        if not add_records(local_document(file.content), local_groups, items, aliases) then
            return nil
        end
    end
    return items, aliases
end

local function web_page(p, aliases)
    local page
    if p.web_json ~= nil then
        page = document(p.web_json)
    else
        page = fetch(endpoint)
    end
    local items, links = {}, {}
    if not add_records(page, web_groups, items, links) then return nil end
    for space, id in pairs(links) do
        if aliases[space] and aliases[space] ~= id then return nil end
    end
    for space, id in pairs(links) do aliases[space] = id end
    return items
end

local function merge(rows, items, aliases, is_local)
    for _, entry in ipairs(items) do
        local id = aliases[entry.id] or entry.id
        local item = entry.data
        local row = rows[id] or game(id)
        row.name = row.name or text(item.name) or text(item.title) or text(item.displayName)
            or text(item.productName)
        -- No negative install inference, even on a successful but partial scan.
        if is_local and item.installed ~= false and item.isInstalled ~= false then
            local path = text(directory(item))
            if path or item.installed == true or item.isInstalled == true then
                row.is_installed = true
                row.install_directory = path or row.install_directory
                if valid_id(item.installSize) then row.install_size = item.installSize end
            end
        end
        rows[id] = row
    end
end

local context_id, context_label = store .. '.play', 'Play on ' .. label

local function proposal(row)
    row.actions = {{ordinal = 0, name = context_label, action_type = 'url',
        path = play_uri(row.store_game_id), arguments = '', working_dir = '', is_play_action = true}}
    return row
end

function metadata_resolve(raw)
    local p = decode(raw)
    local id = store_id(p.store_game_id)
    if not id or p.web_json == nil then return 'null' end
    local rows, aliases = {}, {}
    local items = web_page(p, aliases)
    if not items then return 'null' end
    merge(rows, items, aliases, false)
    local row = rows[aliases[id] or id]
    if row then return encode(proposal(row)) end
    return 'null'
end

-- Frame arbitrary text by its byte count: delimiters in a title or a path
-- are data. The remaining fields are restricted tokens or decimal integers.
local function game_key(row)
    local name, path = row.name or '', row.install_directory or ''
    return table.concat({plugin, 'game', 'v1', row.store_game_id, #name, name, #path, path,
        tostring(row.is_installed), encode(row.install_size)}, ':')
end

local function sync(p)
    progress(p, 0, 'scanning')
    local items, aliases = {}, {}
    if p.scan_local ~= false then items, aliases = scan(p) end
    local local_failed = not items
    if local_failed then items, aliases = {}, {} end
    local web = {}
    if p.web_json ~= nil or p.sync_web_api == true then web = web_page(p, aliases) end
    local rows = {}
    merge(rows, items, aliases, true)
    if web then merge(rows, web, aliases, false) end
    local total = 0
    for _ in pairs(rows) do total = total + 1 end
    if total > 16 then
        progress(p, 100, 'page_too_large')
        return failure('page_too_large')
    end
    local proposed, rejected = 0, 0
    for _, row in pairs(rows) do
        row.idempotency_key = game_key(row)
        if rpc('games.propose', proposal(row)) then
            proposed = proposed + 1
        else
            rejected = rejected + 1
        end
    end
    local ok = not local_failed and web ~= nil and rejected == 0
    progress(p, 100, ok and 'succeeded' or 'failed')
    return encode({ok = ok, proposed = proposed, rejected = rejected,
        local_failed = local_failed, web_failed = web == nil})
end

local function invoke_context(p, id)
    local request = valid_id(p.request_id) and p.request_id or text(p.request_id) or text(p.idempotency_key)
    if not request then return failure('missing_request_id') end
    local uri = play_uri(id)
    local token = type(request) == 'number' and string.format('%.0f', request) or request
    local key = table.concat({plugin, 'play', type(request), #token, token, uri}, ':')
    if not rpc('launch.request', {plugin_id = plugin, action_type = 'url', path = uri,
        idempotency_key = key}) then return failure('launch_failed') end
    return '{"ok":true}'
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync(raw) return sync(decode(raw)) end

function job_run(raw)
    local p = decode(raw)
    local kind = p.kind or p.job
    if kind and kind ~= store .. '.sync' then return failure('unknown_job') end
    return sync(p)
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id
    if action == store .. '.sync' then return sync(p) end
    if action == store .. '.auth' then
        local reply = rpc('auth.request', {provider = plugin, flow = 'system_browser',
            redirect_uri = 'playcaddy://auth/' .. plugin})
        if not reply then return failure('auth_failed') end
        return '{"ok":true}'
    end
    if action ~= context_id then return failure('unknown_action') end
    local g = owned(p)
    local id = g and store_id(g.store_game_id)
    if not id then return failure('invalid_game') end
    return invoke_context(p, id)
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'settings.' .. plugin then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Provider', value = label},
            {label = 'Sign in', value = 'System browser'}}}
    else
        local g = owned(p)
        if not g then return 'null' end
        if p.slot == 'game.badges' then
            component = 'badges'
            payload = {badges = {{id = store .. '-store', label = label}}}
        elseif p.slot == 'game.context_actions' then
            local id = store_id(g.store_game_id)
            if not id then return 'null' end
            component = 'actions'
            payload = {actions = {{id = context_id, label = context_label,
                params = {source = store, store_game_id = id}}}}
        end
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
