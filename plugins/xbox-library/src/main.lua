local library, is_list, is_object, text = caddy.library, caddy.is_list, caddy.is_object, caddy.library.text

-- Without an address: the app itself opens a game of Xbox by its package family.
local xbox = {
    plugin = 'xbox-library', store = 'xbox', name = 'Xbox', launcher = 'Xbox',
    files = { 'installed.json' }, -- the app makes it from the packages in the Xbox folders of each drive
}

local HISTORY = 'https://titlehub.xboxlive.com/users/me/titles/titlehistory/decoration/detail'
local KEEP = { titles = true, type = true, devices = true, pfn = true, name = true, titleHistory = true, lastTimePlayed = true,
    gamePass = true, isGamePass = true }

-- The package family (`Studio.Game_8wekyb3d8bbwe`), under which Playnite filed the same games.
function xbox.id(value)
    if type(value) ~= 'string' then return nil end
    local name, publisher = value:match('^(%w[%w.%-]+)_(%w+)$')
    if name and #name >= 3 and #name <= 50 and #publisher == 13 and not name:find('..', 1, true) then return value end
end

-- A name that is only a reference to the resources of the package is no name.
local function title(value)
    return text(value) and not value:lower():find('^%s*ms%-resource:') and value or nil
end

-- The games on this PC, and how each family is written here: his history may write it in another case.
local here, written = {}, {}

function xbox.read(file, found)
    local rows = caddy.decode(file.content)
    if not is_list(rows) then return false end
    here, written = found, {}
    local understood = true
    for _, row in ipairs(rows) do
        local id = is_object(row) and xbox.id(row.family)
        if not id then
            understood = false
        elseif not written[id:lower()] then
            written[id:lower()] = id
            found[id] = library.installed(title(row.title), row.path)
        end
    end
    return understood
end

-- To the second and only in UTC, as Xbox gives it. It writes the year 1 for a game that was never opened.
local function moment(value)
    local at, rest = tostring(value):match('^([2-9]%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d)(.*)$')
    return at and (rest:find('^%.?%d*Z$') or rest:find('^%.?%d*%+00:00$')) and at .. 'Z' or nil
end

-- What he played on a PC. It never says what is installed nor what he bought.
function xbox.games(handle)
    -- With the mark of Game Pass the answer is larger, and Xbox may refuse it.
    local page = library.fetch(HISTORY .. ',gamepass', handle, KEEP) or library.fetch(HISTORY, handle, KEEP)
    if not is_object(page) or not is_list(page.titles) then return nil end
    local found = {}
    for _, row in ipairs(page.titles) do
        local id = is_object(row) and (row.type == nil or row.type == 'Game') and xbox.id(row.pfn)
        local on_pc = id and row.devices == nil
        for _, device in ipairs(id and is_list(row.devices) and row.devices or {}) do on_pc = on_pc or device == 'PC' end
        if on_pc and title(row.name) then
            id = written[id:lower()] or id
            written[id:lower()] = id
            local game = found[id] or { name = title(row.name) }
            found[id] = game
            -- Several titles can be one family: the last time is that of any of them.
            local played = is_object(row.titleHistory) and moment(row.titleHistory.lastTimePlayed)
            if played and played > (game.last_activity or '') then game.last_activity = played end
            if is_object(row.gamePass) and row.gamePass.isGamePass == true then game.more_features = caddy.list({ 'Game Pass' }) end
            -- Of a game that is also here, the kit only takes the name.
            if here[id] then here[id].last_activity, here[id].more_features = game.last_activity, game.more_features end
        end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(xbox)
