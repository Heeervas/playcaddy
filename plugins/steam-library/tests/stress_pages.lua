-- Step-budget proof. Evaluate src/main.lua and then this file in one VM with the
-- host's 500,000-step limit; use Vm.call, so every call gets a fresh budget:
--   stress_prepare(titles, resync)   builds the broker reply
--   stress_page(offset, spare)       burns `spare` steps, then syncs one page
-- A page that passes with `spare` therefore costs at most 500,000 - spare.
local reply, stored, titles, proposed

-- Many titles, 200-character names.
local ITEM = '{"appid":%d,"name":"Compact Steam Title %d ' .. string.rep('A', 176) .. '","playtime_forever":%d,'
    .. '"img_icon_url":"abcdef0123456789abcdef0123456789abcdef01","has_community_visible_stats":true,'
    .. '"playtime_windows_forever":%d}'
-- Few, long titles: escaped text, spaces after colons, no rtime_last_played.
local LONG_ITEM = '{"appid": %d, "name": "Tom Clancy\'s \\"Splinter\\" \\\\ Edition %d", "playtime_forever": %d, "notes": "'
    .. string.rep('Notes with \\"quotes\\", {braces} and C:\\\\Steam\\\\apps. ', 18) .. '"}'

-- Escape the templates once; escaping a whole body would exhaust the budget.
local function escaped(text)
    return (text:gsub('["\\]', '\\%0'))
end
ITEM, LONG_ITEM = escaped(ITEM), escaped(LONG_ITEM)

function stress_prepare(count, resync)
    titles, stored = count, {}
    local items = {}
    for i = 1, count do
        items[i] = string.format(count > 60 and ITEM or LONG_ITEM, 200000 + i, i, i, i)
    end
    reply = '{"status":200,"body":"' .. escaped('{"response":{"game_count":' .. count .. ',"games":[')
        .. table.concat(items, ',') .. ']}}"}'
    assert(#reply >= 65536 and #reply <= 84000, #reply)
    for page = 0, resync and 4 or -1 do
        local stale = {}
        for i = 1, 40 do
            stale[i] = '"' .. 200000 + page * 40 + i .. '":"0123456789abcdef"'
        end
        stored['sync_fingerprints_p' .. page] = '{"found":true,"value":{' .. table.concat(stale, ',') .. '}}'
    end
    return #reply
end

function host_call(method, params)
    if method == 'http.request' then
        return reply
    elseif method == 'kv.get' then
        return stored[params:match('"key":"([^"]*)"')] or '{"found":false}'
    elseif method == 'games.propose' then
        proposed = proposed + 1
    end
    return '{"ok":true}'
end

function stress_page(offset, spare)
    for _ = 1, spare do end
    proposed = 0
    local result = library_sync('{"scan_local":false,"steam_id":"76561198000000001",'
        .. '"api_key":"0123456789abcdef0123456789abcdef","offset":' .. offset .. '}')
    local size = titles > 100 and 40 or 60
    assert(proposed == size, result)
    assert(result:find('"ok":true', 1, true) and result:find('"total_discovered":' .. titles, 1, true), result)
    local next_offset = result:match('"next_offset":(%d+)')
    assert(tonumber(next_offset or titles) == offset + size, result)
    return next_offset or 'done'
end
