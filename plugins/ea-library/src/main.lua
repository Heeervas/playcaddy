local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local ea = {
    plugin = 'ea-library', store = 'ea', name = 'EA', launcher = 'EA App', play = 'Jugar en EA App',
    -- The app reads the installer file of each game and tells them together in the first one.
    files = { 'installed.json', 'installerdata.xml', 'install.json' },
}

local ENDPOINT = 'https://api1.origin.com/ecommerce2/user/me/entitlements'
local KEEP = { entitlements = true, entitlement = true, status = true, offerId = true, offerID = true,
    displayName = true, title = true, name = true }

function ea.id(value)
    if type(value) == 'string' and #value <= 128 and value:match('^[a-zA-Z0-9][a-zA-Z0-9_.:%-]*$') then return value end
end

function ea.address(id) return 'origin2://game/launch?offerIds=' .. id end

local FIELDS = { offerid = 'offerId', contentid = 'contentId', displayname = 'displayName', gametitle = 'gameTitle',
    installlocation = 'installLocation', installdir = 'installDir', executable = 'executable' }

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
    if #xml > 262144 then return nil end
    local pos = 1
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
                if key == 'contentId' then
                    data.contents = data.contents or {}
                    data.contents[#data.contents + 1] = val
                elseif val then
                    if key == 'offerId' and data[key] then return nil end
                    data[key] = data[key] or val -- the title comes again in each language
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
                stack[#stack + 1] = {name = name, key = FIELDS[name:lower()]}
            end
        end
        pos = close + 1
    end
    if root and #stack == 0 and not xml:find('%S', pos) then return data end
end

-- What EA writes in `contentIDs`: the offers of a game, or numbers of another kind. With several offers, the first is
-- the game; the others are its editions.
local function first_offer(contents)
    for _, id in ipairs(contents) do
        if type(id) == 'string' and (id:find('^Origin%.OFR%.%d') or id:find('^OFB%-EAST:%d') or id:find('^DR:%d')) and ea.id(id) then
            return id
        end
    end
end

-- One game as the app or the store writes it. `place` is where its file was. Whether it says what game it is.
local function add(found, info, contents, place)
    local id = ea.id(info.offerId) or ea.id(info.offerID) or contents and first_offer(contents)
    if not id then return contents and true or false end
    local game = library.installed(text(info.displayName) or info.gameTitle,
        folder(info.installLocation) or folder(info.installDir) or place, info.installSize)
    found[id] = found[id] or game
    return true
end

-- The games that the app found: a list, or only one.
local function told_by_app(document, found)
    local rows, understood = is_object(document) and { document } or document, true
    if not is_list(rows) and rows == document then return false end
    for _, row in ipairs(rows) do
        understood = is_object(row) and add(found, row, is_list(row.contentIDs) and row.contentIDs, folder(row.path)) and understood
    end
    return understood
end

function ea.read(file, found)
    local name, info = library.file_name(file.path), nil
    if name == 'installed.json' then
        return told_by_app(caddy.decode(file.content), found)
    elseif name == 'installerdata.xml' then
        info = installer(file.content)
    elseif name == 'install.json' then
        info = caddy.decode(file.content)
    end
    if not is_object(info) then return false end
    return add(found, info, name == 'installerdata.xml' and info.contents,
        file.path:match('^(.*)[/\\]__[Ii]nstaller[/\\]') or file.path:match('^(.*)[/\\]'))
end

function ea.games(handle)
    local page = library.fetch(ENDPOINT, handle, KEEP)
    local items = is_object(page) and (page.entitlements or page.entitlement) or page
    if not is_list(items) then return nil end
    local found = {}
    for _, item in ipairs(items) do
        local id = is_object(item) and (not item.status or item.status == 'ACTIVE') and (ea.id(item.offerId) or ea.id(item.offerID))
        if id then found[id] = { name = text(item.displayName) or text(item.title) or text(item.name) } end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(ea)
