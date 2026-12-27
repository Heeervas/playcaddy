local PLUGIN = 'media-tools'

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
    elseif method == 'media.transform' then
        return positive_id(res.handle)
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
function library_sync() return 'null' end

-- `from` lists the stored roles that can feed a preset, best first.
local presets = {
    cover = {role = 'cover', width = 600, height = 900, from = {'cover'}, label = 'Optimize cover (600×900)'},
    hero = {role = 'hero', width = 1920, height = 620, from = {'background', 'hero'}, label = 'Create hero (1920×620)'},
    icon = {role = 'icon', width = 256, height = 256, from = {'icon'}, format = 'png', label = 'Optimize icon (256×256)'},
    splash = {role = 'splash', width = 1920, height = 1080, from = {'background', 'hero'}, overlay = 'logo',
        label = 'Prepare splash frame (1920×1080)'}}
local order = {'cover', 'hero', 'icon', 'splash'}
local mimes = {webp = 'image/webp', png = 'image/png'}
local readable = {['image/webp'] = true, ['image/png'] = true, ['image/jpeg'] = true, ['image/bmp'] = true}
local artwork_roles = {background = true, cover = true, hero = true, screenshot = true, logo = true, icon = true}
local non_artwork_roles = {trailer = true, microtrailer = true, soundtrack = true, video = true, audio = true}
local rotation_mimes = {['image/png'] = true, ['image/jpeg'] = true, ['image/webp'] = true}
local MAX_ROTATION = 50

local function dimension(n) return valid_id(n) and n <= 16384 end

-- Compare with whole numbers. Fitting crops the longer side: refuse to lose more
-- than half of the picture or to enlarge it more than twice.
local function check_source(media, preset)
    if media.mime and not readable[media.mime] then return 'unsupported_format' end
    if media.width == nil and media.height == nil then return nil end
    if not dimension(media.width) or not dimension(media.height) then return 'invalid_dimensions' end
    local across, down = media.width * preset.height, media.height * preset.width
    if math.min(across, down) * 2 < math.max(across, down) then return 'aspect_mismatch' end
    if media.width * 2 < preset.width or media.height * 2 < preset.height then return 'too_small' end
end

-- Rotation entries must be artwork (known artwork role OR positively verified
-- image MIME), never videos/audio/unknown MIME, and suitable for 1920x1080.
local function rotation_eligible(media)
    if type(media) ~= 'table' or not valid_id(media.id) then return false end
    if media.role ~= nil and non_artwork_roles[media.role] then return false end
    if media.mime ~= nil and not rotation_mimes[media.mime] then return false end
    if not artwork_roles[media.role] and not rotation_mimes[media.mime] then return false end
    return check_source(media, presets.splash) == nil
end

-- The game's stored media, always read back from Core: a click or a queued job
-- carries ids, not trusted dimensions or ownership.
local function library_media(id)
    local reply = rpc('games.query', {game_id = id, include_media = true, include_hidden = true,
        hide_secondary_duplicates = false})
    if type(reply) ~= 'table' or type(reply.games) ~= 'table' then return nil end
    for _, game in ipairs(reply.games) do
        if type(game) == 'table' and game.id == id then
            local list = {}
            for _, media in ipairs(type(game.media) == 'table' and game.media or {}) do
                if type(media) == 'table' and valid_id(media.id) then list[#list + 1] = media end
            end
            return list
        end
    end
end

local function pick(list, roles, wanted)
    for _, role in ipairs(roles) do
        for _, media in ipairs(list) do
            if media.role == role and (wanted == nil or media.id == wanted) then return media end
        end
    end
end

local function settings()
    local value = load('settings')
    if not value then return nil end
    return {format = mimes[value.format] and value.format or 'webp', quality = value.quality or 85, rev = value.rev}
end

local function enqueue(kind, payload, ...)
    if not rpc_write('jobs.enqueue', {kind = kind, priority = 'background', payload = payload,
        idempotency_key = operation(kind, payload.game_id, ...)}) then return failure('enqueue_failed') end
    return encode({ok = true, queued = true})
end

local function schedule(p, name)
    local id, preset = game_id(p), presets[name]
    if not id then return failure('invalid_game') end
    if not preset then return failure('unknown_preset') end
    local list = library_media(id)
    if not list then return failure('query_failed') end
    local media = pick(list, preset.from, p.media_id)
    if not media then return failure('missing_source') end
    local problem = check_source(media, preset)
    if problem then return failure(problem) end
    return enqueue('media-tools.optimize', {game_id = id, preset = name, media_id = media.id}, name, media.id)
end

local function import(id, role, fields, ...)
    fields.game_id, fields.role, fields.source = id, role, PLUGIN
    fields.replace_policy = 'atomic_new_file'
    fields.idempotency_key = operation('import', id, role, ...)
    return rpc_write('media.import', fields)
end

local function optimize(p, job)
    local id, preset = game_id(p), presets[p.preset]
    if not id then return failure('invalid_game') end
    if not preset then return failure('unknown_preset') end
    local function finish(reason)
        progress(job, id, 100, reason)
        return failure(reason)
    end
    local list, config = library_media(id), settings()
    if not list then return finish('query_failed') end
    if not config then return finish('state_failed') end
    local media = pick(list, preset.from, p.media_id)
    if not media then return finish('missing_source') end
    local problem = check_source(media, preset)
    if problem then return finish(problem) end
    local format = preset.format or config.format
    local overlay = preset.overlay and pick(list, {preset.overlay})
    if media.role == preset.role and media.width == preset.width and media.height == preset.height
        and media.mime == mimes[format] then
        progress(job, id, 100, 'already_optimal')
        return encode({ok = true, status = 'already_optimal'})
    end
    progress(job, id, 0, 'converting')
    local quality = format == 'webp' and config.quality or nil
    local made = rpc_write('media.transform', {game_id = id, media_id = media.id, fit = 'cover', width = preset.width,
        height = preset.height, format = format, quality = quality, overlay_media_id = overlay and overlay.id,
        idempotency_key = operation('transform', id, p.preset, media.id, media.size_bytes or '', format,
            quality or '', overlay and overlay.id or '')})
    if type(made) ~= 'table' or type(made.handle) ~= 'string' or made.handle == '' then return finish('transform_failed') end
    -- Never replace artwork with a result Core cannot confirm.
    if made.width ~= preset.width or made.height ~= preset.height then return finish('unverified_result') end
    if not import(id, preset.role, {handle = made.handle, mime = mimes[format], width = made.width,
        height = made.height}, made.handle) then return finish('import_failed') end
    progress(job, id, 100, 'imported')
    return encode({ok = true, status = 'imported', role = preset.role})
end

local function rotation_key(id) return 'rotation:' .. encode(id) end

local function common_factor(a, b)
    while b > 0 do a, b = b, a % b end
    return a
end

-- A step that shares no factor with the length visits every image once per cycle.
local function stride(rule)
    local count = #rule.media_ids
    if rule.order ~= 'shuffle' or count < 4 then return 1 end
    local step = math.floor(count * 0.62)
    while common_factor(step, count) ~= 1 do step = step + 1 end
    return step
end

local function set_rotation(p)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local previous = load(rotation_key(id))
    if not previous then return failure('state_failed') end
    if p.clear == true then
        if not save(rotation_key(id), {}, previous) then return failure('state_failed') end
        return '{"ok":true,"images":0}'
    end
    local rule = {media_ids = p.media_ids, order = p.order or 'sequential', trigger = p.trigger or 'played', cursor = 0}
    if (rule.order ~= 'sequential' and rule.order ~= 'shuffle') or (rule.trigger ~= 'played' and rule.trigger ~= 'manual') then
        return failure('invalid_rule')
    end
    if type(rule.media_ids) ~= 'table' or #rule.media_ids < 2 or #rule.media_ids > MAX_ROTATION then
        return failure('invalid_playlist')
    end
    local list, usable, seen = library_media(id), {}, {}
    if not list then return failure('query_failed') end
    for _, media in ipairs(list) do
        if rotation_eligible(media) then usable[media.id] = true end
    end
    for _, item in ipairs(rule.media_ids) do
        if not usable[item] or seen[item] then return failure('invalid_playlist') end
        seen[item] = true
    end
    if not save(rotation_key(id), rule, previous) then return failure('state_failed') end
    return encode({ok = true, images = #rule.media_ids})
end

local function schedule_rotation(p, event)
    local id = game_id(p)
    local rule = id and load(rotation_key(id))
    if not id then return failure('invalid_game') end
    if not rule then return failure('state_failed') end
    if not rule.media_ids or (event and rule.trigger ~= 'played') then
        return event and 'null' or failure('no_rotation')
    end
    return enqueue('media-tools.rotate', {game_id = id, revision = rule.rev}, rule.rev)
end

local function rotate(p, job)
    local id = game_id(p)
    if not id then return failure('invalid_game') end
    local rule = load(rotation_key(id))
    if not rule then return failure('state_failed') end
    -- A retry or a job queued before an edit must not advance the new playlist.
    if not rule.media_ids or rule.rev ~= p.revision then return '{"ok":true,"status":"superseded"}' end
    local list = library_media(id)
    if not list then
        progress(job, id, 100, 'query_failed')
        return failure('query_failed')
    end
    local usable = {}
    for _, media in ipairs(list) do
        if rotation_eligible(media) then usable[media.id] = true end
    end
    local count, step = #rule.media_ids, stride(rule)
    for skipped = 0, count - 1 do
        local cursor = (rule.cursor + step * skipped) % count
        local media = rule.media_ids[cursor + 1]
        if usable[media] and import(id, 'background', {media_id = media}, rule.rev, media) then
            local saved = save(rotation_key(id), {media_ids = rule.media_ids, order = rule.order, trigger = rule.trigger,
                cursor = (cursor + step) % count}, rule)
            progress(job, id, 100, saved and 'rotated' or 'state_failed')
            if not saved then return failure('state_failed') end
            return encode({ok = true, status = 'rotated', media_id = media, skipped = skipped})
        end
    end
    progress(job, id, 100, 'import_failed')
    return failure('import_failed')
end

local function configure(p)
    local previous = load('settings')
    if not previous then return failure('state_failed') end
    local format, quality = p.format or previous.format or 'webp', p.quality or previous.quality or 85
    if not mimes[format] or not valid_id(quality) or quality > 100 then return failure('invalid_setting') end
    if not save('settings', {format = format, quality = quality}, previous) then return failure('state_failed') end
    return encode({ok = true, format = format, quality = quality})
end

-- game.played arrives as an event. Other metadata requests are not ours.
function metadata_resolve(raw)
    local p = decode(raw)
    if p.event ~= 'game.played' then return 'null' end
    return schedule_rotation(p, true)
end

function job_run(raw)
    local p, job, kind = job_body(raw)
    if kind == 'media-tools.rotate' then return rotate(p, job) end
    if kind == 'media-tools.optimize' then return optimize(p, job) end
    return failure('unknown_job')
end

function action_invoke(raw)
    local p = decode(raw)
    local action = p.action or p.action_id or p.id
    if action == 'media-tools.rotate' then return schedule_rotation(p) end
    if action == 'media-tools.set_rotation' then return set_rotation(p) end
    if action == 'media-tools.configure' then return configure(p) end
    local preset = type(action) == 'string' and action:match('^media%-tools%.optimize_(%l+)$')
    if preset then return schedule(p, preset) end
    return failure('unknown_action')
end

function ui_resolve(raw)
    local p = decode(raw)
    local component, payload
    if p.slot == 'game.context_actions' then
        local actions = {}
        for i, name in ipairs(order) do actions[i] = {id = 'media-tools.optimize_' .. name, label = presets[name].label} end
        local id = game_id(p)
        local rule = id and load(rotation_key(id))
        if rule and rule.media_ids then
            actions[#actions + 1] = {id = 'media-tools.rotate', label = 'Next background'}
        end
        component, payload = 'actions', {actions = actions}
    elseif p.slot == 'settings.media-tools' then
        local config = settings() or {format = 'webp', quality = 85}
        component = 'metadata-rows'
        payload = {rows = {{label = 'Artwork format', value = config.format == 'png' and 'PNG'
            or 'WebP, quality ' .. encode(config.quality)}, {label = 'Icon format', value = 'PNG'},
            {label = 'Sizes', value = 'Cover 600×900, hero 1920×620, icon 256×256, splash 1920×1080'}}}
    end
    if not payload then return 'null' end
    return encode({slot = p.slot, component = component, payload = payload})
end
