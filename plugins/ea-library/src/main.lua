-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null, array = {}, {}
local escapes = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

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
            if c == '[' then setmetatable(result, array) end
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

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', [string.char(127)] = '\\u007f'}
for i = 0, 31 do ESC_MAP[string.char(i)] = string.format('\\u%04x', i) end

-- Only encode locally built objects, nonempty lists, strings, booleans and integers.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'number' then return string.format('%.0f', v) end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'string' then
        return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"'
    end
    local out = {}
    if #v > 0 or getmetatable(v) == array then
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
    if not parsed or result == null or result == false then return nil end
    if type(result) == 'table' and (result.error or result.ok == false) then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

local store, plugin, label = 'ea', 'ea-library', 'EA App'
local patterns = {'installerdata.xml', 'install.json'}
local endpoint = 'https://api1.origin.com/ecommerce2/user/me/entitlements'

local function record(v)
    return type(v) == 'table' and v ~= null and not getmetatable(v)
end

local function text(v)
    if type(v) == 'string' and #v <= 1024 and v:find('%S') and not v:find('%c') then return v end
end

local function document(v)
    if type(v) == 'string' then
        local ok, parsed = pcall(decode, (v:gsub('^\239\187\191', '')))
        if ok then return parsed end
    else
        return v
    end
end

local function game(id, name)
    return {plugin_id = plugin, source = store, store_game_id = id, name = text(name)}
end

local function installed(row, directory, size)
    row.install_directory = directory
    row.is_installed = true
    if valid_id(size) then row.install_size = size end
    return row
end

local function filename(path)
    local name = path:match('^.*[/\\](.*)$') or path
    return name:lower()
end

-- Allow local install roots, but never UNC/device paths or parent segments.
local function safe_install_dir(v)
    if not text(v) or v:find('[|&;`$<>^"]') or v:find('^ ') or v:find('^[/\\][/\\]') then return nil end
    -- A colon is valid only in a rooted drive prefix.
    local start = v:match('^[a-zA-Z]:[/\\]') and 3 or 1
    if v:find(':', start, true) or ('/' .. v .. '/'):find('[/\\]%.%. *[/\\]') then return nil end
    return v
end

local function safe_working_dir(v)
    if safe_install_dir(v) and not v:find('^[/\\]') and not v:find('^[a-zA-Z]:') then return v end
end

local interpreters = {cmd = true, powershell = true, pwsh = true, wscript = true,
    cscript = true, mshta = true, bash = true, sh = true}
local extensions = {exe = true, bat = true, cmd = true, ps1 = true, vbs = true, com = true}

local function safe_executable(v)
    if not safe_working_dir(v) then return nil end
    -- Win32 ignores trailing dots and spaces. Strip from the reverse to avoid backtracking.
    local base = filename(v):reverse():gsub('^[. ]+', ''):reverse()
    local stem, ext = base:match('^(%a+)%.(%w+)$')
    if base == '' or interpreters[base] or (extensions[ext] and interpreters[stem]) then return nil end
    return v
end

local function parent(path)
    if not text(path) then return nil end
    local dir = path:match('^(.*)[/\\]')
    return text(dir)
end

local function get_page(p)
    if p.web_json ~= nil then return document(p.web_json) end
    local response = rpc('http.request', {url = endpoint, provider = plugin, method = 'GET'})
    if not record(response) or (response.status_code or response.status) ~= 200 then return nil end
    local body = response.body
    if getmetatable(body) == array and type(body[1]) == 'number' then
        local bytes = {}
        for i, b in ipairs(body) do
            if type(b) ~= 'number' or b < 0 or b > 255 or b % 1 ~= 0 then return nil end
            bytes[i] = string.char(b)
        end
        body = table.concat(bytes)
    end
    return document(body)
end

local function store_id(v)
    if type(v) == 'string' and #v <= 128 and v:match('^[a-zA-Z0-9][a-zA-Z0-9_.:%-]*$') then return v end
end

local function play_uri(g)
    local id = store_id(g.store_game_id)
    if id and g.launch_scheme == 'ea' then return 'ea://launchgame/' .. id end
    if id then return 'origin2://game/launch/?offerIds=' .. id end
end

local fields = {offerid = 'offerId', displayname = 'displayName', gametitle = 'gameTitle',
    installlocation = 'installLocation', installdir = 'installDir', executable = 'executable'}

local function xml_text(value)
    local start = value:find('%S')
    if not start then return nil end
    local last = #value - value:reverse():find('%S') + 1
    value = value:sub(start, last)
    if value:find('&', 1, true) then
        value = value:gsub('&lt;', '<'):gsub('&gt;', '>'):gsub('&quot;', '"')
        value = value:gsub('&apos;', "'"):gsub('&amp;', '&')
    end
    return text(value)
end

-- Restricted installer XML: consume each tag once. No DTD, external entities,
-- or searches for a closing tag across an unbounded suffix.
local function installer(xml)
    if #xml > 65536 then return nil end
    local pos = xml:sub(1, 3) == '\239\187\191' and 4 or 1
    local stack, data, root, declared = {}, {}, false, false
    while true do
        local open = xml:find('<', pos, true)
        if not open then break end
        if #stack == 0 and xml:sub(pos, open - 1):find('%S') then return nil end
        local close = xml:find('>', open + 1, true)
        if not close then return nil end
        local tag = xml:sub(open + 1, close - 1)
        local top = stack[#stack]
        if top and top.key and tag:sub(1, 1) ~= '/' then return nil end
        if tag:sub(1, 3) == '!--' then
            local stop = xml:find('-->', open + 4, true)
            if not stop then return nil end
            close = stop + 2
        elseif tag:find('<', 1, true) then
            return nil
        elseif tag:sub(1, 1) == '?' then
            if declared or root or #stack ~= 0 or not tag:match('^%?xml%s+version%s*=')
                or tag:sub(-1) ~= '?' then return nil end
            declared = true
        elseif tag:sub(1, 1) == '/' then
            local name = tag:sub(2)
            if not top or name ~= top.name then return nil end
            stack[#stack] = nil
            local key = top.key
            if key then
                local val = xml_text(xml:sub(pos, open - 1))
                if val then
                    if key == 'offerId' and data[key] then return nil end
                    data[key] = val
                elseif key == 'offerId' and not data[key] then
                    return nil
                end
            end
        else
            local stop = tag:find('[%s/]') or #tag + 1
            local name = tag:sub(1, stop - 1)
            if name == '' or name:find('[^%w_.:%-]') or #stack >= 32 or (#stack == 0 and root) then return nil end
            root = true
            if tag:sub(-1) ~= '/' then
                stack[#stack + 1] = {name = name, key = fields[name:lower()]}
            end
        end
        pos = close + 1
    end
    if root and #stack == 0 and not xml:find('%S', pos) then return data end
end

local function scan(files, rows)
    for _, file in ipairs(files) do
        if not record(file) or not text(file.path) then return false end
        local info
        local name = filename(file.path)
        if name == 'installerdata.xml' then
            if type(file.content) ~= 'string' then return false end
            info = installer(file.content)
        elseif name == 'install.json' then
            info = document(file.content)
        end
        if not record(info) then return false end
        local id = store_id(info.offerId) or store_id(info.offerID)
        if not id then return false end
        local directory = safe_install_dir(info.installLocation) or safe_install_dir(info.installDir)
            or safe_install_dir(parent(file.path))
        local title = text(info.displayName) or text(info.gameTitle)
        local row = installed(game(id, title), directory, info.installSize)
        row.launch_executable = safe_executable(info.executable)
        rows[id] = row
    end
    return true
end

local function web_games(page)
    if type(page) ~= 'table' then return nil end
    local items = page.entitlements or page.entitlement or page
    if getmetatable(items) ~= array then return nil end
    local rows = {}
    for _, item in ipairs(items) do
        if record(item) and (not item.status or item.status == 'ACTIVE') then
            local id = store_id(item.offerId) or store_id(item.offerID) or store_id(item.productId)
            if id then rows[id] = game(id, text(item.displayName) or text(item.title) or text(item.name)) end
        end
    end
    return rows
end

local function proposal(row)
    local uri = play_uri(row)
    if uri then
        row.actions = {{ordinal = 0, name = 'Play on ' .. label, action_type = 'url',
            path = uri, arguments = '', working_dir = '', is_play_action = true}}
    end
    return row
end

-- Two rolling checksums over framed bytes, for retry identity only. Products
-- stay below 2^53 so Lua numbers represent each intermediate exactly.
local function digest(s)
    local a, b = 1, 1
    for i = 1, #s do
        local byte = s:byte(i)
        a = (a * 65599 + byte) % 2147483647
        b = (b * 257 + byte) % 2147483629
    end
    return string.format('%08x%08x', a, b)
end

-- Frame each variable field by its byte count: colons, quotes and path
-- separators are data, not delimiters. Empty strings are never valid fields.
local function game_key(row)
    local parts = {}
    for _, field in ipairs({'store_game_id', 'name', 'is_installed', 'install_directory',
        'install_size', 'launch_executable'}) do
        local value = row[field]
        if type(value) == 'number' then value = encode(value) end
        value = tostring(value or '')
        parts[#parts + 1] = #value .. ':' .. value
    end
    return plugin .. ':game:v2:' .. digest(table.concat(parts))
end

-- A page is additive. Absence, partial reads and HTTP ownership are never
-- evidence of uninstall. Merge by store ID before making any proposals.
local function sync(p)
    local job = valid_id(p.job_id) and p.job_id or text(p.job_id)
    local function progress(percent, status)
        rpc('jobs.progress', {job_id = job, percent = percent, status = status})
    end
    progress(0, 'scanning')
    local rows, local_failed, web_failed = {}, false, false
    if p.scan_local ~= false then
        local files = p.files
        if files == nil then
            local reply = rpc('fs.read', {scope = store, patterns = patterns})
            if record(reply) then files = reply.files end
        end
        if getmetatable(files) ~= array or not scan(files, rows) then
            rows, local_failed = {}, true
        end
    end
    if p.sync_web_api == true or p.web_json ~= nil then
        local page = web_games(get_page(p), p)
        if page then
            for id, row in pairs(page) do
                local existing = rows[id]
                if existing then
                    existing.name = existing.name or row.name
                else
                    rows[id] = row
                end
            end
        else
            web_failed = true
        end
    end
    -- Reject oversized pages before the first write, not midway through a sync.
    local total = 0
    for _ in pairs(rows) do total = total + 1 end
    if total > 16 then
        progress(100, 'page_too_large')
        return failure('page_too_large')
    end
    local count, rejected = 0, 0
    for _, row in pairs(rows) do
        proposal(row)
        row.idempotency_key = game_key(row)
        if rpc('games.propose', row) then
            count = count + 1
        else
            rejected = rejected + 1
        end
    end
    local ok = not local_failed and not web_failed and rejected == 0
    progress(100, ok and 'succeeded' or 'failed')
    return encode({ok = ok, proposed = count, rejected = rejected,
        local_failed = local_failed, web_failed = web_failed})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end
function library_sync(raw)
    -- An oversized inline installer also exceeds the enclosing JSON budget.
    if #raw > 65536 then
        return encode({ok = false, error = 'page_too_large', local_failed = true, proposed = 0, rejected = 0})
    end
    return sync(decode(raw))
end

function job_run(raw)
    local p = decode(raw)
    if (p.kind or p.job) and (p.kind or p.job) ~= store .. '.sync' then return failure('unknown_job') end
    return sync(p)
end

function metadata_resolve(raw)
    local p = decode(raw)
    local id = store_id(p.store_game_id)
    if not id or p.web_json == nil then return 'null' end
    local rows = web_games(document(p.web_json), p)
    if not rows or not rows[id] then return 'null' end
    return encode(proposal(rows[id]))
end

-- Never infer a provider from a generic ID, the target plugin or a substring.
local function owned(p)
    if p.game ~= nil and not record(p.game) then return nil end
    local g = p.game or p
    if not record(g) then return nil end
    local seen = p.game ~= nil and g.plugin_id == plugin
    for _, field in ipairs({'primary_source', 'source', 'source_plugin'}) do
        local value = g[field]
        if p[field] ~= nil and p[field] ~= store and p[field] ~= plugin then return nil end
        if value ~= nil then
            if value ~= store and value ~= plugin then return nil end
            seen = true
        end
    end
    if not seen or (g.plugin_id ~= nil and g.plugin_id ~= plugin) then return nil end
    if p.plugin_id ~= nil and p.plugin_id ~= plugin then return nil end
    if p.game and p.store_game_id and p.store_game_id ~= g.store_game_id then return nil end
    return g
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
    if action ~= store .. '.play' then return failure('unknown_action') end
    local g = owned(p)
    local uri = g and play_uri(g)
    local request = text(p.request_id) or text(p.idempotency_key)
    if valid_id(p.request_id) then request = p.request_id end
    if not uri or not request then return failure('invalid_launch') end
    local key = plugin .. ':play:v2:' .. digest(encode({request, g.store_game_id, uri}))
    if not rpc('launch.request', {plugin_id = plugin, action_type = 'url', path = uri,
        idempotency_key = key}) then return failure('launch_failed') end
    return '{"ok":true}'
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
        elseif p.slot == 'game.context_actions' and play_uri(g) then
            component = 'actions'
            payload = {actions = {{id = store .. '.play', label = 'Play on ' .. label,
                params = {source = store, store_game_id = g.store_game_id,
                    launch_scheme = g.launch_scheme == 'ea' and 'ea' or nil}}}}
        end
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
