-- Run after src/main.lua in a separate 500,000-step VM call.
local games, write = {}
for i = 1, 160 do
    games[i] = string.format('{"id":%d,"name":"Duplicate Game %d"}', i, math.ceil(i / 2))
end
function host_call(method, raw)
    assert(method == 'kv.set')
    write = raw
    return '{"ok":true}'
end
local r = decode(job_run('{"games":[' .. table.concat(games, ',') .. ']}'))
assert(r.ok and r.scanned == 160 and r.clusters == 80)
assert(write:find('"game_ids":[159,160]', 1, true))
local digest = write:match('"idempotency_key":"duplicate%-finder:kv:%d+:(%x+)"')
assert(digest and #digest == 16)
