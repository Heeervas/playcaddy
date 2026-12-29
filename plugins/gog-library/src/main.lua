local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object

local gog = {
    plugin = 'gog-library', store = 'gog', name = 'GOG', launcher = 'GOG Galaxy', play = 'Abrir en GOG Galaxy',
    files = { 'goggame-*.info' },
    always = true, -- the page of a game opens whether it is on this PC or not
}

local RELEASES = 'https://galaxy-library.gog.com/users/me/releases'
local PRODUCTS = 'https://api.gog.com/products/'
local KEEP = { items = true, platform_id = true, external_id = true, title = true, next_page_token = true }

function gog.id(value)
    if type(value) == 'number' and value > 0 and value <= 9007199254740991 and value % 1 == 0 then return ('%.0f'):format(value) end
    if type(value) == 'string' and #value <= 20 and value:match('^[1-9]%d*$') then return value end
end

-- Galaxy has no address that starts a game, only the one of its page.
function gog.address(id) return 'goggalaxy://openGameView/' .. id end

function gog.read(file, found)
    local id, info = library.file_name(file.path):match('^goggame%-(%d+)%.info$'), caddy.decode(file.content)
    if not id or not is_object(info) or gog.id(info.gameId) ~= id then return false end
    -- An extra has its own file beside the one of its game.
    local root = gog.id(info.rootGameId)
    if not root or root == id then found[id] = library.installed(info.name, file.path:match('^(.*)[/\\]'), info.installSize) end
    return true
end

-- Count both release pages and product lookups against one Lua call's limits.
local function fetch(job, url, keep)
    if job.calls <= 0 or job.room <= 0 then return nil end
    job.calls = job.calls - 1
    -- Unlike library.fetch, keep the status: a delisted product must not block later titles.
    local reply = caddy.call('http.request', { url = url, auth_handle = job.handle,
        timeout_ms = 10000, max_response_bytes = job.room })
    if not reply or type(reply.body) ~= 'string' then
        job.room = 0
        return nil
    end
    job.room = job.room - #reply.body
    if reply.status_code == 404 then return nil end
    if reply.status_code ~= 200 then
        job.calls = 0
        return nil
    end
    local page = caddy.decode(reply.body, keep)
    if is_object(page) then return page end
end

-- A page can contain only games from linked accounts. Only the cursor decides whether to continue.
local function releases(job, found, ids)
    local url, seen = RELEASES, {}
    while true do
        local page = fetch(job, url, KEEP)
        if not page or not is_list(page.items) then return false end
        for _, item in ipairs(page.items) do
            local id = is_object(item) and item.platform_id == 'gog' and gog.id(item.external_id)
            if id then
                if not found[id] then
                    ids[#ids + 1] = id
                    found[id] = {}
                end
                found[id].name = found[id].name or library.text(item.title)
            end
        end
        local token = page.next_page_token
        if token == nil or token == '' then return true end
        if not library.text(token) or seen[token] then return false end
        seen[token] = true
        url = RELEASES .. '?page_token=' .. caddy.url_encode(token)
    end
end

-- Cache only public product titles, not ownership or cursors. The next sync can spend its budget on new IDs.
local function product_title(job, id)
    local key = 'title.en-US.' .. id
    local cached = library.text(caddy.load(key))
    if cached then return cached end
    local product = fetch(job, PRODUCTS .. id .. '?locale=en-US', { title = true, id = true })
    if not product or (product.id ~= nil and gog.id(product.id) ~= id) then return nil end
    local title = library.text(product.title)
    if title then caddy.write('kv.set', { key = key, value = title }) end
    return title
end

function gog.games(handle)
    local job = { handle = handle, room = 550000, calls = 100 }
    local found, ids = {}, {}
    local complete = releases(job, found, ids)
    if not complete and #ids == 0 then return nil end
    for _, id in ipairs(ids) do
        local game = found[id]
        game.name = game.name or product_title(job, id)
        if not game.name then
            -- No metadata to add, and a new game cannot be created without a name.
            found[id] = nil
            complete = false
        end
    end
    if not complete then return found, 'Puede faltar algún juego: no se pudo completar la sincronización de GOG' end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(gog)
