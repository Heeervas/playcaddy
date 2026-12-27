-- Append to src/main.lua and evaluate as one sandbox chunk.
local passed, proposal, denied, queries = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == 'games.query' then
        queries = queries + 1
        return [[{"games":[{"id":2,"links":[]},{"id":1,"links_json":"[{\"Url\":\"https://igdb.com/games/a\"}]"}]}]]
    end
    assert(method == 'games.propose')
    proposal = p
    if denied then error('denied') end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    proposal, denied, queries = nil, false, 0
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

test('lifecycle and declared slots only', function()
    assert(decode(initialize()).protocol == 1 and decode(shutdown()).ok)
    assert(library_sync('{}') == 'null' and metadata_resolve('{}') == 'null')
    assert(ui_resolve('{"slot":"details.link-utilities"}') == 'null')
    assert(decode(ui_resolve('{"slot":"settings.link-utilities"}')).component == 'metadata-rows')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'link-utilities.normalize')
end)

test('canonical providers sorted and deduplicated after tracking removal', function()
    local result = decode(action_invoke([[{"action":"link-utilities.normalize","game_id":1,"links":[
        "https://youtube.com/watch?v=42&gclid=y#start", "https://www.youtube.com/watch?UTM_Source=1&v=42#start",
        "https://en.wikipedia.org/wiki/A", "https://Twitch.tv/a", "https://steamdb.info/app/1",
        "https://www.protondb.com/app/1", "https://www.pcgamingwiki.com/wiki/A", "https://igdb.com/games/a",
        "https://howlongtobeat.com/game/1", "HTTPS://GOG.COM:443/game/a?fbclid=z", null,
        {"url":"https://store.steampowered.com/app/1?%75tm_medium=a&key=1"}
    ]}]]))
    assert(result.proposed == 10 and result.removed == 2)
    assert(proposal.game_id == 1 and proposal.mode == 'replace')
    local links = proposal.links
    assert(links[1].url == 'https://www.gog.com/game/a')
    assert(links[6].url == 'https://store.steampowered.com/app/1?key=1')
    assert(links[10].url == 'https://www.youtube.com/watch?v=42#start')
end)

test('drop schemes, credentials, malformed hosts, backslashes and controls without clearing all links', function()
    local result = decode(job_run([[{"game_id":1,"links":["javascript:foo","file:///x","data:x","http://example.org",
        "https://gog.com@evil.org/a","https://a..org/","https://gog.com\\@evil.org/","https://gog.com/x\u000a",
        "https://gog.com/%0Dx","https://gog.com/%5c","https://gog.com/x\u0000"]}]]))
    assert(result.error == 'no_safe_links' and not proposal)
end)

test('unknown HTTPS hosts remain distinct and meaningful parameters survive', function()
    assert(decode(job_run('{"game_id":1,"links":["https://gog.com.other.org/a?x=1&x=2","data:x"]}')).ok)
    assert(proposal.links[1].name == 'gog.com.other.org' and proposal.links[1].url:find('x=1&x=2', 1, true))
end)

test('null fallback queries exact ID; stable content-bound keys', function()
    assert(decode(job_run('{"game_id":1,"links":null}')).ok and queries == 1)
    local key = proposal.idempotency_key
    assert(#key == 16 and proposal.links[1].name == 'IGDB')
    job_run('{"game_id":1,"links":["https://www.igdb.com/games/a"]}')
    assert(proposal.idempotency_key == key)
    job_run('{"game_id":1,"links":["https://www.igdb.com/games/b"]}')
    assert(proposal.idempotency_key ~= key)
end)

test('wrong action or conflicting identity never proposes; denied proposal is visible', function()
    assert(not decode(action_invoke('{"action":"other"}')).ok)
    assert(not decode(job_run('{"game_id":1,"game":{"id":2}}')).ok and not proposal and queries == 0)
    denied = true
    assert(decode(job_run('{"game_id":1}')).error == 'proposal_failed')
end)

test('decoded arrays are independent and retain their JSON type', function()
    local a = decode('[]')
    a[1] = 7
    assert(encode(decode('[]')) == '[]' and encode(a) == '[7]' and encode(decode('{}')) == '{}')
end)

return passed
