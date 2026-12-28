local library, is_list, is_object = caddy.library, caddy.is_list, caddy.is_object
local text, folder = library.text, library.folder

local ea = {
    plugin = 'ea-library', store = 'ea', name = 'EA', launcher = 'EA App', play = 'Jugar en EA App',
    files = { 'installerdata.xml', 'install.json' }, -- the first is in the folder `__Installer` of each game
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
    if #xml > 65536 then return nil end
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
                stack[#stack + 1] = {name = name, key = FIELDS[name:lower()]}
            end
        end
        pos = close + 1
    end
    if root and #stack == 0 and not xml:find('%S', pos) then return data end
end

-- What EA writes in `contentIDs`: the offers of a game, or numbers of another kind. With several offers, nothing says
-- which one is his.
local function only_offer(contents)
    local offer
    for _, id in ipairs(contents) do
        if id:find('^Origin%.OFR%.%d') or id:find('^OFB%-EAST:%d') or id:find('^DR:%d') then
            if offer and offer ~= id then return nil end
            offer = id
        end
    end
    return ea.id(offer)
end

function ea.read(file, found)
    local name, info = library.file_name(file.path), nil
    if name == 'installerdata.xml' then
        info = installer(file.content)
    elseif name == 'install.json' then
        info = caddy.decode(file.content)
    end
    if not is_object(info) then return false end
    local contents = name == 'installerdata.xml' and info.contents
    local id = ea.id(info.offerId) or ea.id(info.offerID) or contents and only_offer(contents)
    if not id then return contents and true or false end
    local place = folder(info.installLocation) or folder(info.installDir)
        or file.path:match('^(.*)[/\\]__[Ii]nstaller[/\\]') or file.path:match('^(.*)[/\\]')
    found[id] = library.installed(text(info.displayName) or info.gameTitle, place, info.installSize)
    return true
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
