-- Evaluate after src/main.lua in a separate 500,000-step Blood VM call.
local games, sessions, report = {}, {}
for i = 1, 150 do
    games[i] = string.format('{"id":%d,"name":"Game %d","genres":["RPG"]}', i, i)
    sessions[i] = string.format('{"game_id":%d,"year":2026,"month":1,"duration_s":%d}', i, i)
end
function host_call(method, raw)
    if method == 'games.query' then return '{"games":[' .. table.concat(games, ',') .. ']}' end
    if method == 'sessions.query' then return '{"sessions":[' .. table.concat(sessions, ',') .. ']}' end
    assert(method == 'kv.set')
    report = decode(raw).value
    return '{"ok":true}'
end
assert(decode(job_run('{"year":2026}')).ok)
assert(report.played == 150 and report.total_s == 11325 and report.top[1].game_id == 150)
assert(report.monthly_s[1] == 11325 and report.genres[1].seconds == 11325)
return '1'
