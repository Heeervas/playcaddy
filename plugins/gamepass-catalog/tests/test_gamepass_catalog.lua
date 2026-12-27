-- Append to src/main.lua and run as a single sandbox chunk.
local target = '{"product_id":"9ABCDEF12345","propose":true}'
local details = '{"product_id":"9ABCDEF12345","slot":"details.details"}'
local all = [[{"status_code":200,"body":[{"siglId":"609d944c-d395-4c0a-9ea4-e9f39b52c1ad"},{"id":"9ABCDEF12345"},{"id":"9ABCDEF12346"}]}]]
local overlay = [[{"status_code":200,"body":[{"id":"9ABCDEF12345"}]}]]
local title = [[{"status_code":200,"body":{"Products":[{"ProductId":"9ABCDEF12345","LocalizedProperties":[{"ProductTitle":"Test \"Game\" \u2605"}]}]}}]]
local passed, cache, requests, writes, proposals, reply, reject, library = 0
function host_call(method, raw)
    if method == reject then error('denied') end
    local p = decode(raw)
    if method == 'http.request' then
        requests[#requests + 1] = p.url
        if p.url:find('https://displaycatalog.mp.microsoft.com/', 1, true) == 1 then return reply.product end
        if p.url:find('609d944c', 1, true) then return reply.pc end
        if p.url:find('cc7fc951', 1, true) then return reply.leaving end
        if p.url:find('1d33fbb9', 1, true) then return reply.ea end
        error('unexpected URL')
    elseif method == 'kv.set' then
        writes[#writes + 1] = p
        cache[p.key] = p.value
    elseif method == 'kv.get' then
        return encode({value = cache[p.key]})
    elseif method == 'games.query' then
        return library
    elseif method == 'games.propose' then
        proposals[#proposals + 1] = p
    else
        error(method)
    end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    cache, requests, writes, proposals = {}, {}, {}, {}
    reply, reject, library = {pc = all, leaving = overlay, ea = overlay, product = title}, nil, '{"games":[]}'
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('lifecycle and collapsed slots before sync', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    assert(ui_resolve(details) == 'null' and ui_resolve('{"slot":"game.badges"}') == 'null')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'gamepass-catalog.refresh')
    assert(decode(ui_resolve('{"slot":"settings.gamepass-catalog"}')).component == 'metadata-rows')
    assert(not decode(action_invoke('{"action":"other"}')).ok and #requests == 0)
end)

test('catalog and both overlays resolve by product and exact library ID', function()
    local res = decode(library_sync('{}'))
    assert(res.count == 2 and res.product_ids[2] == '9ABCDEF12346' and #proposals == 0)
    assert(requests[1] == 'https://catalog.gamepass.com/sigls/v2?id=609d944c-d395-4c0a-9ea4-e9f39b52c1ad&language=en-US&market=US')
    library = '{"games":[{"id":7,"product_id":"9ABCDEF12345"}]}'
    local data = decode(metadata_resolve('{"game_id":7,"product_id":null}'))
    assert(data.included and data.ea_play and data.leaving_soon)
    local badges = decode(ui_resolve('{"slot":"game.badges","game_id":7}')).payload.badges
    assert(badges[1].label == 'Game Pass' and badges[2].label == 'Leaving Soon')
    assert(decode(ui_resolve(details)).payload.rows[2].value == 'EA Play via Game Pass')
    assert(not decode(metadata_resolve('{"product_id":"9ABCDEF12346"}')).ea_play and #requests == 3)
    assert(metadata_resolve('{"product_id":"9ABCDEF12346","market":"ES"}') == 'null')
end)

test('opt-in proposals check current membership, verified title and insert-only writes', function()
    assert(decode(job_run(target)).error == 'sync_required')
    library_sync('{}')
    assert(decode(job_run(target)).proposed and #proposals == 1)
    assert(requests[4]:find('bigIds=9ABCDEF12345&market=US', 1, true))
    local game = proposals[1].games[1]
    assert(proposals[1].insert_only and game.is_installed == false and game.name == 'Test "Game" ★')
    assert(game.source == 'gamepass-catalog' and game.tags[1] == game.source and #proposals[1].idempotency_key == 16)
    reply.product = title:gsub('9ABCDEF12345', '9ABCDEF12346')
    assert(decode(job_run(target)).error == 'invalid_product' and #proposals == 1)
end)

test('unsafe title schemes never reach games.propose', function()
    cache['catalog:US'] = {included = ',9ABCDEF12345,'}
    for _, scheme in ipairs({'JavaScript:', 'vBsCrIpT:', 'DATA:Text/HTML'}) do
        reply.product = title:gsub('Test', 'Game ' .. scheme)
        assert(decode(job_run(target)).error == 'invalid_product' and #proposals == 0)
    end
end)

test('installed, hidden and unknown games are never overwritten', function()
    cache['catalog:US'] = {included = ',9ABCDEF12345,'}
    local installed = '{"game":{"product_id":"9ABCDEF12345","is_installed":true},"propose":true}'
    assert(decode(job_run(installed)).proposed == false)
    library = '{"games":[{"is_installed":true,"is_hidden":true}]}'
    assert(decode(job_run(target)).reason == 'already_in_library')
    reject = 'games.query'
    assert(decode(job_run(target)).error == 'query_failed' and #proposals == 0 and #requests == 0)
end)

test('same snapshot same key, removed membership collapses on refresh', function()
    library_sync('{}')
    library_sync('{}')
    reply.pc = '{"status_code":200,"body":[{"id":"9ABCDEF12346"}]}'
    assert(decode(action_invoke('{"action":"gamepass-catalog.refresh"}')).ok)
    assert(#writes[1].idempotency_key == 16 and writes[1].idempotency_key == writes[2].idempotency_key)
    assert(writes[1].idempotency_key ~= writes[3].idempotency_key and ui_resolve(details) == 'null')
    assert(decode(job_run(target)).error == 'not_in_catalog')
end)

test('failed overlay cannot replace good data; 429 and 5xx are distinct', function()
    library_sync('{}')
    reply.leaving = '{"status_code":429}'
    assert(decode(library_sync('{}')).error == 'rate_limited')
    reply.pc = '{"status_code":502}'
    assert(decode(library_sync('{}')).status_code == 502 and #requests == 6)
    assert(#writes == 1 and ui_resolve(details) ~= 'null')
end)

test('invalid market, corrupt catalog and denied cache are not successes', function()
    assert(not decode(job_run('{"market":"US#x"}')).ok and #requests == 0)
    reply.pc = '{"status_code":200,"body":[{"id":"../bad"}]}'
    assert(decode(job_run('{}')).error == 'invalid_catalog')
    reply.pc, reject = all, 'kv.set'
    assert(decode(job_run('{}')).error == 'cache_failed' and #writes == 0)
end)

return passed
