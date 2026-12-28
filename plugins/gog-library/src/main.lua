local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object

local gog = {
    plugin = 'gog-library', store = 'gog', name = 'GOG', launcher = 'GOG Galaxy', play = 'Abrir en GOG Galaxy',
    files = { 'goggame-*.info' },
    always = true, -- the page of a game opens whether it is on this PC or not
}

local ENDPOINT = 'https://embed.gog.com/account/getFilteredProducts?mediaType=1&page='
local KEEP = { products = true, id = true, title = true, totalPages = true, totalProducts = true }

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

local function count(value) return type(value) == 'number' and value > 0 and value % 1 == 0 and value end

-- Reading an answer and proposing its games costs steps, and one call has them for some 600 games: about this many bytes.
local READABLE = 550000

-- The list of his games, `whole` only when every page came and has as many different games as GOG announced. A page
-- without a new game, or another total than before, ends it: pages that move while they are read leave games out.
local function web_games(handle)
    local found, room = { items = {}, total = 0 }, READABLE
    local number, pages, seen, unreadable = 0, nil, {}, 0
    while number < (pages or 1) do
        local page, size = library.fetch(ENDPOINT .. caddy.encode(number + 1), handle, KEEP, room)
        if not is_object(page) or not is_list(page.products) then return found end
        number, room = number + 1, math.max(room - size, 1)
        local last, total = count(page.totalPages) or 1, count(page.totalProducts) or 0
        local moved, before = pages and (last ~= pages or total ~= found.total), #found.items
        pages, found.total = pages or last, math.max(total, found.total)
        for _, item in ipairs(page.products) do
            local id = is_object(item) and gog.id(item.id)
            if not id then
                unreadable = unreadable + 1
            elseif not seen[id] then
                seen[id] = true
                found.items[#found.items + 1] = { id = id, name = library.text(item.title) }
            end
        end
        if moved or pages > 1 and #found.items == before then return found end
    end
    found.whole = #found.items + unreadable >= found.total
    return found
end

-- What came, and the sentence about what did not.
function gog.games(handle)
    local online, found = web_games(handle), {}
    if not online.whole and #online.items == 0 then return nil end
    for _, item in ipairs(online.items) do found[item.id] = { name = item.name } end
    if online.whole then return found end
    local total = online.total > #online.items and caddy.encode(online.total) .. ' ' or ''
    return found, 'Se trajeron ' .. #online.items .. ' de tus ' .. total .. 'juegos de GOG, el resto sigue como estaba'
end

library_sync, action_invoke, ui_resolve = library.plugin(gog)
