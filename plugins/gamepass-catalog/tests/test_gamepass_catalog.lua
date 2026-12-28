-- Append to src/main.lua as a single sandbox chunk. The app is a stand-in with the messages of plugin-v1.md.
local passed, kv, requests, refused, web = 0

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'http.request' then
        assert(p.timeout_ms <= 10000 and p.max_response_bytes <= 900000)
        requests = requests + 1
        return web(p.url)
    end
    if method == 'kv.get' then return '{"value":' .. (kv[p.key] or 'null') .. '}' end
    assert(method == 'kv.set' and #p.idempotency_key > 0)
    kv[p.key] = encode(p.value)
    return '{"ok":true,"accepted":true,"stored":true}'
end

local function answer(body, status) return encode({status_code = status or 200, body = body}) end
-- As the service answers: the first row describes the list.
local function sigl(id, ids)
    local rows = {'{"siglId":"' .. id .. '","title":"Lista","description":"","requiresShuffling":"False","imageUrl":""}'}
    for _, product_id in ipairs(ids) do rows[#rows + 1] = '{"id":"' .. product_id .. '"}' end
    return answer('[' .. table.concat(rows, ',') .. ']')
end
local lists = {[PC] = {'9ABCDEF12345', '9ABCDEF12346'}, [LEAVING] = {'9ABCDEF12345'}, [EA] = {'9ABCDEF12345'}}
local function good(url)
    for id, ids in pairs(lists) do
        if url == URL .. id then return sigl(id, ids) end
    end
    error('unexpected URL')
end

local function press() return decode(action_invoke('{"action_id":"gamepass-catalog.refresh","job_id":4,"game_id":7,"generated_at":"2026-12-28T10:00:00Z"}')) end
local function resolve(slot, plugin, id)
    local about = plugin and ',"game_id":7,"game":{"id":7,"sources":[{"game_id":7,"plugin_id":"' .. plugin .. '","store_game_id":"' .. id .. '"}]}' or ''
    local reply = decode(ui_resolve('{"slot":"' .. slot .. '"' .. about .. '}'))
    return reply ~= null and reply.payload or nil
end
local function said_well(reply, code)
    return reply.ok == false and reply.code == code and reply.error == said[code]
end

local function test(name, fn)
    kv, requests, refused, web = {}, 0, nil, good
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('the catalog is kept whole and marks the games that carry its product', function()
    assert(not resolve('game.badges', 'xbox-cloud', 'XCloudGame__9ABCDEF12345'))
    assert(press().count == 2 and requests == 3)
    local badges = resolve('game.badges', 'xbox-cloud', 'XCloudGame__9ABCDEF12345').badges
    assert(#badges == 2 and badges[1].label == 'Game Pass' and badges[2].tone == 'warning')
    local rows = resolve('details.details', 'xbox-library', '9abcdef12345').rows
    assert(rows[1].value == 'Incluido, pero se va pronto' and rows[2].value == 'EA Play')
    assert(#resolve('game.badges', 'xbox-cloud', 'XCloudGame__9ABCDEF12346').badges == 1)
end)

test('no mark for a package name, another product or another store', function()
    press()
    for _, about in ipairs({{'xbox-library', 'Studio.Sky_123456789abcd'}, {'xbox-cloud', 'XCloudGame__9ABCDEF99999'}, {'epic-library', '9ABCDEF12345'}}) do
        assert(not resolve('game.badges', about[1], about[2]) and not resolve('details.details', about[1], about[2]))
    end
    assert(not resolve('game.badges'))
end)

test('a failure is said in plain words and leaves the catalog as it was', function()
    press()
    local before = kv.catalog
    for code, reply in pairs({wait = answer('', 429), not_read = answer('', 502), not_understood = answer('[{"id":"../bad"}]')}) do
        web = function(url) return url == URL .. LEAVING and reply or good(url) end
        assert(said_well(press(), code) and kv.catalog == before, code)
    end
    web = function(url) return answer('[]') end
    assert(said_well(press(), 'not_understood'))
    refused = 'http.request'
    assert(said_well(press(), 'not_read'))
    refused, web = 'kv.set', good
    assert(said_well(press(), 'not_saved') and kv.catalog == before)
    assert(said_well(decode(action_invoke('{"action_id":"other"}')), 'unknown_action'))
end)

test('the settings say when and how many', function()
    assert(resolve('settings.gamepass-catalog').rows[1].value == 'Nunca')
    library_sync('{"kind":"library.sync","job_id":5,"generated_at":"2026-12-28T10:00:00Z"}')
    local rows = resolve('settings.gamepass-catalog').rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '2' and rows[3].value == '1')
end)

return passed
