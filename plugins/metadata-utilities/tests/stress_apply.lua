-- Run after src/main.lua in a separate 500,000-step VM call.
local games, keys, proposed = {}, {}, 0
for i = 1, 80 do
    games[i] = string.format('{"id":%d,"genres":["RPG"],"tags":["Steam Cloud"]}', i)
end
function host_call(method, raw)
    assert(method == 'games.propose')
    local digest = raw:match('"idempotency_key":"metadata%-utilities:propose:%d+:(%x+)"')
    assert(digest and #digest == 16 and not keys[digest])
    keys[digest] = true
    -- Check the full batch on the wire without a second in-sandbox JSON parse.
    local expected = {}
    for i = 1, 8 do
        proposed = proposed + 1
        expected[i] = string.format('{"genres":["Role-Playing"],"id":%d,"tags":[]}', proposed)
    end
    assert(raw:find('"games":[' .. table.concat(expected, ',') .. ']', 1, true))
    return '{"ok":true}'
end
local raw = '{"action":"metadata-utilities.apply","rules":{},"games":[' .. table.concat(games, ',') .. ']}'
local r = decode(action_invoke(raw))
assert(r.ok and r.proposed == 80 and proposed == 80)
