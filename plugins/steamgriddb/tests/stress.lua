-- Largest artwork replies under the host's real limits. Evaluate src/main.lua and
-- then this file in one VM, and use Vm.call, so every call gets a fresh budget:
--   stress_prepare(games)   builds the broker replies: three lists of 50
--   stress_run()            fetches every game, with the key in the request
local list, heroes, games, imported

local ASSET = '{"id":%d,"score":%d,"style":"alternate","width":600,"height":900,"nsfw":false,"humor":false,"notes":null,'
    .. '"mime":"image/png","language":"en","url":"https://cdn2.steamgriddb.com/grid/0123456789abcdef0123456789abcdef.png",'
    .. '"thumb":"https://cdn2.steamgriddb.com/thumb/0123456789abcdef0123456789abcdef.jpg","lock":false,"epilepsy":false,'
    .. '"upvotes":3,"downvotes":0,"author":{"name":"someone","steam64":"76561198000000001",'
    .. '"avatar":"https://avatars.steamstatic.com/abcdef.jpg"}}'

function stress_prepare(count)
    local items = {}
    for i = 1, 50 do
        items[i] = string.format(ASSET, i, i % 7)
    end
    list = '{"status":200,"body":"' .. ('{"success":true,"page":0,"total":50,"limit":50,"data":['
        .. table.concat(items, ',') .. ']}'):gsub('"', '\\"') .. '"}'
    heroes = list:gsub('600', '1920'):gsub('900', '620')
    games = {}
    for i = 1, count do
        games[i] = '{"id":' .. i .. ',"steam_appid":"620"}'
    end
    return #list
end

function host_call(method, params)
    if method == 'http.request' then
        if params:find('/games/steam/', 1, true) then
            return '{"status":200,"body":"{\\"success\\":true,\\"data\\":{\\"id\\":5242,\\"name\\":\\"Portal 2\\"}}"}'
        end
        return params:find('/heroes/', 1, true) and heroes or list
    elseif method == 'auth.request' then
        return '{"ok":true,"handle":"key-0"}'
    elseif method == 'kv.get' then
        return '{"found":false}'
    elseif method == 'media.import' then
        imported = imported + 1
    end
    return '{"ok":true}'
end

function stress_run()
    imported = 0
    local result = job_run('{"kind":"steamgriddb.fetch_batch","games":[' .. table.concat(games, ',') .. ']}')
    assert(imported == 3 * #games and result:find('"ok":true', 1, true), result:sub(1, 300))
end
