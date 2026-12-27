-- Evaluate after src/main.lua in a separate 500,000-step Blood VM call.
local games, saved = {}
for i = 1, 200 do
    games[i] = string.format('{"id":%d,"name":"Game %d","effective_playtime_s":%d}', i, i, i % 200)
end
function host_call(method, raw)
    if method == 'games.query' then return '{"games":[' .. table.concat(games, ',') .. ']}' end
    assert(method == 'kv.set')
    saved = decode(raw).value.picks
    return '{"ok":true}'
end
assert(decode(job_run('{}')).ok)
assert(#saved == 10 and saved[1].game_id == 200 and saved[10].game_id == 9)
return '1'
