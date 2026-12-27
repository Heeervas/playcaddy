-- Protocol v1 passes JSON strings. Keep the codec local: the sandbox has no modules.
local null = {}
local ARRAY = {}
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
        local b = s:byte(pos)
        if b and b > 32 then return s:sub(pos, pos) end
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
            local result = c == '[' and setmetatable({}, ARRAY) or {}
            local close = c == '{' and '}' or ']'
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
                        -- An explicit null destination is not an omitted filename.
                        if v ~= null or (depth == 0 and (key == 'path' or key == 'filename')) then
                            result[key] = v
                        end
                    else
                        -- Keep null array slots so ipairs reaches later elements.
                        result[#result + 1] = value(depth + 1)
                    end
                    local delimiter = peek()
                    if delimiter == close then break end
                    assert(delimiter == ',')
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
        if token:match('^[1-9]%d*$') or token == '0' then
            local integer = assert(tonumber(token))
            assert(integer < math.huge)
            return integer
        end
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

local ESC_MAP = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
for i = 0, 31 do
    local c = string.char(i)
    ESC_MAP[c] = ESC_MAP[c] or string.format('\\u%04x', i)
end
ESC_MAP[string.char(127)] = '\\u007f'

local function is_list(v)
    return type(v) == 'table' and (#v > 0 or getmetatable(v) == ARRAY)
end

-- Object keys are fixed schema fields. Stable order also makes retries deterministic.
local function encode(v)
    if v == null or v == nil then return 'null' end
    if type(v) == 'boolean' then return tostring(v) end
    if type(v) == 'number' then return string.format(v % 1 == 0 and '%.0f' or '%.15g', v) end
    if type(v) == 'string' then return '"' .. v:gsub('["\\%c]', ESC_MAP) .. '"' end
    local out = {}
    if is_list(v) then
        for i, item in ipairs(v) do out[i] = encode(item) end
        return '[' .. table.concat(out, ',') .. ']'
    end
    local keys = {}
    for key in pairs(v) do keys[#keys + 1] = key end
    table.sort(keys)
    for i, key in ipairs(keys) do out[i] = encode(key) .. ':' .. encode(v[key]) end
    return '{' .. table.concat(out, ',') .. '}'
end

-- Two rolling checksums, with products below Lua's exact integer limit.
local function digest(s)
    local a, b = 5381, 17
    for i = 1, #s, 4 do
        local x, y, z, w = s:byte(i, i + 3)
        local word = ((x * 256 + (y or 0)) * 256 + (z or 0)) * 256 + (w or 0)
        a = (a * 65537 + word) % 4294967291
        b = (b * 65599 + word) % 4294967279
    end
    return string.format('%08x%08x', a, b)
end

local function rpc(method, args, write)
    local params = encode(args)
    if write then
        local key = digest(method .. ':' .. params)
        params = '{"idempotency_key":"' .. key .. '",' .. params:sub(2)
    end
    local ok, raw = pcall(host_call, method, params)
    if not ok then return nil end
    local parsed, result = pcall(decode, raw)
    if not parsed or type(result) ~= 'table' or result == null or result.error or result.ok == false then return nil end
    if write and result.ok ~= true then return nil end
    return result
end

local function valid_id(id)
    return type(id) == 'number' and id > 0 and id <= 9007199254740991 and id % 1 == 0
end

local function failure(reason)
    return encode({ok = false, error = reason})
end

function initialize() return '{"protocol":1}' end
function shutdown() return '{"ok":true}' end

local ACTION = 'library-exporter.export'

local PAGE = 12
local headers = {
    csv = 'id,name,source,installed,playtime_s\r\n',
    md = '| ID | Name | Source | Installed | Playtime (s) |\n| --- | --- | --- | --- | --- |\n',
    json = '['
}

local CONTROLS = '[%z\1-\9\11\12\14-\31\127]'

local function csv(text)
    -- Quoting alone does not stop spreadsheets from executing formulas.
    while text:sub(1, 3) == '\239\187\191' do text = text:sub(4) end
    text = text:gsub(CONTROLS, ' ')
    if text:find('^[%s%c]*[=+@%-\r]') then text = "'" .. text end
    return '"' .. text:gsub('"', '""') .. '"'
end

local function markdown(text)
    text = text:gsub(CONTROLS, ' '):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')
    return (text:gsub('([\\|%[%]_*`~])', '\\%1'):gsub('[\r\n]+', ' '))
end

local function row(game, format)
    if type(game) ~= 'table' or not valid_id(game.id) then return nil end
    local name, source = game.name or game.title, game.primary_source or game.source or ''
    local installed = game.is_installed
    if installed == nil then installed = game.installed end
    local seconds = game.effective_playtime_s or game.playtime_s or 0
    if type(name) ~= 'string' or type(source) ~= 'string' or #name + #source > 256
        or (installed ~= nil and type(installed) ~= 'boolean')
        or (seconds ~= 0 and not valid_id(seconds)) then return nil end
    installed = installed == true
    if format == 'json' then
        return encode({id = game.id, name = name, source = source, installed = installed, playtime_s = seconds})
    end
    local escape = format == 'csv' and csv or markdown
    local fields = {encode(game.id), escape(name), escape(source), tostring(installed), encode(seconds)}
    if format == 'csv' then return table.concat(fields, ',') .. '\r\n' end
    return '| ' .. table.concat(fields, ' | ') .. ' |\n'
end

local function selection(ids)
    if not is_list(ids) or #ids == 0 or #ids > 128 then return nil end
    local wanted = {}
    for _, id in ipairs(ids) do
        if not valid_id(id) or wanted[id] then return nil end
        wanted[id] = true
    end
    return wanted
end

local function read_page(p, offset, ids)
    -- Selected continuations query only the unconsumed IDs, so a repeated
    -- game on a later page cannot silently displace another selection.
    local start = ids and 0 or offset
    local page = p
    if p.games == nil then
        page = rpc('games.query', {game_ids = ids, limit = PAGE, offset = start, revision = p.revision,
            include_hidden = true, hide_secondary_duplicates = false})
    end
    if not page or not is_list(page.games) or #page.games > PAGE or page.truncated then
        return nil, failure('invalid_page')
    end
    if p.revision ~= nil and p.revision ~= page.revision then return nil, failure('revision_changed') end
    local more = page.has_more
    if more ~= nil and type(more) ~= 'boolean' then return nil, failure('invalid_page') end
    if page.total ~= nil then
        local n = start + #page.games
        if (page.total ~= 0 and not valid_id(page.total)) or n > page.total then return nil, failure('invalid_total') end
        if more ~= nil and more ~= (n < page.total) then return nil, failure('invalid_total') end
        more = n < page.total
    end
    if more == nil then more = p.games == nil and #page.games == PAGE end
    if ids then
        if #page.games > #ids or (#page.games < #ids and not more) then return nil, failure('incomplete_selection') end
        more = #page.games < #ids
    end
    if more and (#page.games == 0 or p.games ~= nil) then return nil, failure('partial_page') end
    return {games = page.games, revision = page.revision, more = more}
end

-- A page is a single VM invocation. Only the broker owns the staging file;
-- a continuation carries its opaque handle, never the accumulated catalog.
local function export_page(p, offset, handle)
    if p.request_id ~= nil and not valid_id(p.request_id)
        and (type(p.request_id) ~= 'string' or #p.request_id > 128) then return failure('invalid_request') end
    local format = p.format or 'csv'
    if format == 'markdown' then format = 'md' end
    if not headers[format] then return failure('invalid_format') end
    -- Allow only the fixed basename for this format, including on continuations.
    local path = 'library.' .. format
    if (p.path ~= nil and p.path ~= path) or (p.filename ~= nil and p.filename ~= path) then
        return failure('invalid_path')
    end
    if p.full ~= nil and type(p.full) ~= 'boolean' then return failure('invalid_selection') end
    local ids = p.game_ids
    if ids == nil then ids = p.selected_ids end
    if ids == nil and p.game_id ~= nil and not p.full then ids = {p.game_id} end
    local wanted = selection(ids)
    if ids ~= nil and not wanted then return failure('invalid_selection') end
    local page, err = read_page(p, offset, ids)
    if not page then return err end
    local more = page.more
    local count = offset + #page.games
    local parts, seen = {}, {}
    if offset == 0 then parts[1] = headers[format] end
    for i, game in ipairs(page.games) do
        local line = row(game, format)
        if not line or seen[game.id] or (wanted and not wanted[game.id]) then return failure('invalid_game') end
        seen[game.id] = true
        if format == 'json' and offset + i > 1 then parts[#parts + 1] = ',' end
        parts[#parts + 1] = line
    end
    if not more and format == 'json' then parts[#parts + 1] = ']' end
    local write = rpc('fs.write', {scope = 'exports', path = path, atomic = true, content = table.concat(parts),
        handle = handle, row_offset = offset, final = not more, request_id = p.request_id, revision = page.revision}, true)
    if not write then return failure('write_failed') end
    if more then
        local token = write.handle or handle
        if type(token) ~= 'string' or #token > 256 or not token:find('%S') then return failure('missing_handle') end
        local remaining
        if wanted then
            remaining = {}
            for _, id in ipairs(ids) do
                if not seen[id] then remaining[#remaining + 1] = id end
            end
        end
        local payload = {format = format, game_ids = remaining, offset = count, handle = token,
            request_id = p.request_id, revision = page.revision}
        if not rpc('jobs.enqueue', {kind = ACTION, payload = payload}, true) then return failure('enqueue_failed') end
        return encode({ok = true, pending = true, count = count})
    end
    local summary = {path = path, format = format, count = count}
    local saved = rpc('kv.set', {key = 'last_export', value = summary, request_id = p.request_id}, true)
    return encode({ok = true, cached = saved ~= nil, summary = summary})
end

local function run(p) return export_page(p, 0) end

function library_sync() return 'null' end
function metadata_resolve() return 'null' end
function job_run(raw)
    local p = decode(raw)
    if p.offset == nil and p.handle == nil then return run(p) end
    if not valid_id(p.offset) or type(p.handle) ~= 'string' or #p.handle > 256 or not p.handle:find('%S')
        or p.games ~= nil then return failure('invalid_continuation') end
    return export_page(p, p.offset, p.handle)
end

function action_invoke(raw)
    local p = decode(raw)
    if (p.action or p.action_id or p.id) ~= ACTION then return failure('unknown_action') end
    return run(p)
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        component = 'actions'
        payload = {actions = {{id = ACTION, label = 'Export library'}}}
    elseif p.slot == 'settings.library-exporter' then
        component = 'metadata-rows'
        payload = {rows = {{label = 'Library Exporter', value = 'CSV · Markdown · JSON'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
