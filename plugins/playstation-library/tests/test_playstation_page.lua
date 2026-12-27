-- Run after src/main.lua in a fresh VM: one full sync gets one step budget.
local games, writes, covers = {}, {}, {}
local quoted = string.rep('\\"', 50)
for i = 1, 16 do
    games[i] = '{"titleId":"CUSA' .. i .. '","name":"' .. quoted .. '","category":"ps4_game",'
        .. '"playDuration":"P1DT2H","imageUrl":"https://image.api.playstation.com/' .. i .. '.png"}'
end

function host_call(method, raw)
    if method == 'games.propose' then
        writes[#writes + 1] = raw
        return '{"game_id":' .. #writes .. '}'
    end
    if method == 'media.import' then covers[#covers + 1] = raw end
    return 'true'
end

local result = decode(library_sync('{"played_json":[' .. table.concat(games, ',') .. ']}'))
assert(result.ok and result.proposed == 16 and #writes == 16 and #covers == 16)
for _, raw in ipairs(writes) do
    assert(raw:find('"name":"' .. quoted .. '"', 1, true))
end
-- Inspect a decoded key without charging the plugin for a second full page parse.
local row = decode(writes[1])
assert(row.idempotency_key:find(string.rep('"', 50), 1, true))
local cover_request = decode(covers[1])
assert(cover_request.url == row.cover_url and cover_request.idempotency_key:find(row.cover_url, 1, true))
return '1'
