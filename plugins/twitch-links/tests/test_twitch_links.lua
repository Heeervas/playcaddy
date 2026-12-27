-- Append to src/main.lua and evaluate as one sandbox chunk.
local passed, calls, auth, response, denied = 0
function host_call(method, raw)
    calls[method] = decode(raw)
    if denied == method then return '{"ok":false}' end
    if method == 'games.query' then return '{"games":[{"id":3,"name":"An Archer’s Quest: II!"}]}' end
    if method == 'auth.request' then return auth end
    if method == 'http.request' then return response end
    assert(method == 'games.propose')
    return '{"ok":true}'
end

local function test(name, fn)
    calls, denied = {}, nil
    auth = '{"authenticated":true,"handle":"fixture"}'
    response = '{"status_code":200,"body":{"data":[{"name":"One & Two"}]}}'
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

local verify = '{"game_id":3,"title":"One & Two","verify":true}'
local root = 'https://www.twitch.tv/directory/category/'

test('lifecycle, manual action and settings', function()
    assert(decode(initialize()).protocol == 1 and decode(shutdown()).ok)
    assert(metadata_resolve('{}') == 'null' and library_sync('{}') == 'null')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].id == 'twitch-links.add')
    assert(decode(ui_resolve('{"slot":"settings.twitch-links"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"game.badges"}') == 'null' and not next(calls))
end)

test('default stays offline and proposes additive link for queried game', function()
    local result = decode(action_invoke('{"action":"twitch-links.add","game_id":3,"title":null}'))
    assert(result.ok and not result.category_verified and result.url == root .. 'an-archers-quest-ii')
    local proposal = calls['games.propose']
    assert(proposal.mode == 'merge' and proposal.links[1].url == result.url and proposal.game_id == 3)
    assert(not calls['auth.request'] and not calls['http.request'])
    local key = proposal.idempotency_key
    job_run(encode({game_id = 3, url = result.url}))
    assert(#key == 16 and key == calls['games.propose'].idempotency_key)
end)

test('reject lookalikes, alternate schemes, paths, controls and unsafe slugs before effects', function()
    for _, url in ipairs({'http://www.twitch.tv/directory/category/a', 'https://www.twitch.tv@evil.org/a',
        'https://www.twitch.tv.other.org/directory/category/a', root .. '../a', root .. 'x?y', root .. 'x\n',
        root .. '%2f', root .. 'one--two', 'javascript:alert(1)'}) do
        assert(decode(job_run(encode({game_id = 3, url = url}))).error == 'invalid_url')
    end
    assert(not decode(job_run('{"game_id":3,"slug":"x#evil"}')).ok and not next(calls))
end)

test('Helix uses passive broker handle, encoded query and exact match', function()
    local result = decode(job_run(verify))
    assert(result.category_verified and result.url == root .. 'one-two')
    assert(calls['auth.request'].provider == 'twitch' and not calls['auth.request'].interactive)
    local http = calls['http.request']
    assert(http.auth_handle == 'fixture' and http.url == 'https://api.twitch.tv/helix/games?name=One%20%26%20Two')
end)

test('Helix accepts a non-ASCII title and uses the returned safe slug', function()
    response = '{"status":200,"body":{"data":[{"name":"原神","slug":"genshin-impact"}]}}'
    local result = decode(job_run('{"game_id":3,"title":"原神","verify":true}'))
    assert(result.category_verified and result.url == root .. 'genshin-impact')
    assert(calls['http.request'].url == 'https://api.twitch.tv/helix/games?name=%E5%8E%9F%E7%A5%9E')
end)

test('invalid verification titles fail before authentication', function()
    for _, title in ipairs({false, 42, '  ', 'a\nb', string.rep('x', 257)}) do
        assert(decode(job_run(encode({game_id = 3, title = title, verify = true}))).error == 'invalid_title')
    end
    assert(not next(calls))
end)

test('unauthenticated verification never sends a title or silently downgrades', function()
    auth = '{"authenticated":false}'
    assert(decode(job_run(verify)).error == 'not_authenticated' and not calls['http.request'] and not calls['games.propose'])
end)

test('provider errors and mismatched or unsafe data never propose', function()
    for code, reason in pairs({[429] = 'rate_limited', [500] = 'provider_error', [503] = 'provider_error',
        [401] = 'not_authenticated', [404] = 'lookup_failed'}) do
        response = encode({status_code = code})
        assert(decode(job_run(verify)).error == reason, reason)
    end
    response = '{"status_code":200,"body":{"data":[{"name":"Another"}]}}'
    assert(decode(job_run(verify)).error == 'no_match')
    response = '{"status_code":200,"body":{"data":[{"name":"One & Two","slug":"../bad"}]}}'
    assert(decode(job_run(verify)).error == 'invalid_slug' and not calls['games.propose'])
end)

test('unknown action and unusable titles fail; broker refusal propagates', function()
    assert(not decode(action_invoke('{"action":"other"}')).ok)
    assert(not decode(job_run('{"game_id":3,"title":"---"}')).ok and not next(calls))
    denied = 'games.propose'
    assert(decode(job_run('{"game_id":3,"title":"Quest"}')).error == 'proposal_failed')
end)

test('decoded arrays are independent and retain their JSON type', function()
    local a = decode('[]')
    a[1] = 7
    assert(encode(decode('[]')) == '[]' and encode(a) == '[7]' and encode(decode('{}')) == '{}')
end)

return passed
