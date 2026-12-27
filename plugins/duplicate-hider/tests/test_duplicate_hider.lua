-- Run after src/main.lua in the same chunk (no file access in the sandbox).
local passed, calls, settings, denied = 0
local library = [=[{"games":[
    {"id":9,"name":"  Quest™: II! ","primary_source":"steam","is_installed":false},
    {"id":2,"name":"QUEST   2","primary_source":"epic-library","is_installed":true},
    {"id":5,"name":"Quest-2","primary_source":"GOG","is_installed":true},
    {"id":6,"name":"Quest III","primary_source":"steam"}
]}]=]

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    local list = calls[method]
    list[#list + 1] = p
    if method == denied then error('rejected') end
    if method == 'games.query' then return library end
    if method == 'kv.get' and p.key == 'store_priority' then return settings end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, settings, denied = {}, '{"value":null}', nil
    fn()
    assert(not calls['games.propose'] and not calls['http.request'] and not calls['kv.set'])
    passed = passed + 1
    print('ok - ' .. name)
end

local function proposal()
    return calls['duplicates.propose'][1]
end

test('protocol lifecycle', function()
    assert(decode(initialize('{}')).protocol == 1 and metadata_resolve('{}') == 'null')
    assert(decode(shutdown('{}')).ok)
end)

test('null games query the library and null mode promotes the selected copy', function()
    local ui = decode(ui_resolve('{"slot":"game.badges","game_id":5,"games":null}'))
    assert(calls['games.query'][1].game_id == 5 and #ui.payload.badges == 3)
    local raw = '{"action":"duplicates.switch_copy","game_id":5,"target_game_id":9,"mode":null}'
    assert(decode(action_invoke(raw)).ok and proposal().primary_game_id == 9)
    assert(not calls['launch.request'])
end)

test('Roman numerals, punctuation, escaped trademarks and standalone titles', function()
    local result = decode(library_sync([=[{"games":[
        {"id":1,"name":"Witcher\u00ae III: Wild Hunt"},{"id":2,"name":"witcher 3 – wild hunt"},
        {"id":3,"name":"I Am Alive"},{"id":4,"name":"1 am alive"},
        {"id":5,"name":"Victor"},{"id":6,"name":"5ictor"},
        {"id":7,"name":"Mega Man X"},{"id":8,"name":"Mega Man 10"}]}]=]))
    assert(result.proposed == 1 and proposal().group_key == 'witcher 3 wild hunt')
end)

test('installed beats uninstalled then GOG beats Epic', function()
    local result = decode(job_run('{}'))
    local query = calls['games.query'][1]
    assert(query.include_hidden and query.hide_secondary_duplicates == false)
    assert(result.proposed == 1 and proposal().primary_game_id == 5)
    assert(encode(proposal().member_game_ids) == '[2,5,9]')
end)

test('a single game event only recomputes that game’s group', function()
    local result = decode(job_run('{"game_id":6}'))
    assert(calls['games.query'][1].game_id == 6 and calls['games.query'][1].include_duplicates)
    assert(result.proposed == 0 and not calls['duplicates.propose'])
end)

test('custom priority can favor Epic but cannot override installation', function()
    settings = '{"value":["steam","epic"]}'
    assert(decode(action_invoke('{"action":"duplicates.recompute"}')).ok)
    assert(proposal().primary_game_id == 2)
end)

test('Other is a case-insensitive priority even after a null list entry', function()
    settings = '{"value":[null,"Other","Steam"]}'
    library_sync('{"games":[{"id":1,"name":"A","store":"steam"},{"id":2,"name":"A","store":"local"}]}')
    assert(proposal().primary_game_id == 2)
end)

test('playtime then favorite then numeric ID break store ties', function()
    library_sync([=[{"games":[
        {"id":1,"name":"A","effective_playtime_s":1,"is_favorite":true},
        {"id":2,"name":"A","effective_playtime_s":2},
        {"id":4,"name":"B","is_favorite":true},{"id":3,"name":"B"},
        {"id":10,"name":"C"},{"id":9,"name":"C"}]}]=])
    local proposals = calls['duplicates.propose']
    assert(proposals[1].primary_game_id == 2 and proposals[2].primary_game_id == 4)
    assert(proposals[3].primary_game_id == 9)
end)

test('exclude singletons, blank names and distinct sequels', function()
    local result = decode(library_sync([=[{"games":[{"id":1,"name":"Alpha II"},{"id":2,"name":"Alpha III"},
        {"id":3,"name":"!!!"},{"id":4,"name":""}]}]=]))
    assert(result.proposed == 0 and not calls['duplicates.propose'])
    assert(ui_resolve('{"slot":"game.badges","game_id":6}') == 'null')
end)

test('stable write keys across permutations, changed for a new primary or membership', function()
    library_sync(library)
    local input = decode(library)
    input.games[1], input.games[3] = input.games[3], input.games[1]
    library_sync(encode(input))
    settings = '{"value":["epic"]}'
    library_sync(encode(input))
    table.remove(input.games, 3)
    library_sync(encode(input))
    local list = calls['duplicates.propose']
    local key = list[1].idempotency_key
    assert(#key > 0 and key == list[2].idempotency_key and key ~= list[3].idempotency_key)
    assert(list[3].idempotency_key ~= list[4].idempotency_key)
end)

test('punctuation-only names count as present but never form a group', function()
    local result = decode(job_run('{"game_id":5,"games":[{"id":5,"name":"!!!"}],"has_more":null}'))
    assert(result.ok and result.proposed == 0 and not calls['duplicates.propose'])
    assert(decode(job_run('{"game_id":5,"games":[]}')).error == 'missing_game')
end)

test('reject duplicate IDs, null rows and partial snapshots before proposing', function()
    assert(not decode(library_sync('{"games":[{"id":2,"name":"A"},{"id":2,"name":"A"}]}')).ok)
    local repeated = '{"games":[{"id":2,"name":"!"},{"id":2,"name":"A"}]}'
    assert(decode(library_sync(repeated)).error == 'invalid_snapshot')
    assert(decode(library_sync('{"games":[null,{"id":2,"name":"A"}]}')).error == 'invalid_snapshot')
    assert(not pcall(library_sync, '{"games":null,"games":[]}'))
    assert(not decode(library_sync('{"has_more":true,"games":[]}')).ok)
    assert(not calls['duplicates.propose'])
end)

test('show every store, the ranked primary and installed status', function()
    local badges = decode(ui_resolve('{"slot":"game.badges","game_id":9}')).payload.badges
    assert(#badges == 3 and badges[1].label == 'Epic' and badges[3].label == 'Steam')
    assert(badges[2].label == 'GOG' and badges[2].tone == 'accent')
    local details = decode(ui_resolve('{"slot":"details.game-relations","game_id":9}'))
    assert(details.payload.rows[3].value == 'Not installed')
    assert(not calls['duplicates.propose'] and not calls['launch.request'])
end)

test('respect a Core-confirmed promotion in subsequent UI reads', function()
    local data = decode(library)
    data.slot, data.game_id, data.primary_game_id = 'game.badges', 5, 9
    local badges = decode(ui_resolve(encode(data))).payload.badges
    assert(badges[3].tone == 'accent' and badges[2].tone == 'body')
end)

test('round-trip renderer action IDs for a launch and a promotion', function()
    local actions = decode(ui_resolve('{"slot":"game.context_actions","game_id":5}')).payload.actions
    assert(#actions == 6 and actions[1].label == 'Launch Epic (#2)')
    local click = {game_id = 5, action = actions[1].id, idempotency_key = null, request_id = 'click1'}
    assert(decode(action_invoke(encode(click))).ok)
    local launch = calls['launch.request'][1]
    assert(launch.game_id == 2 and #launch.idempotency_key > 0 and not calls['duplicates.propose'])
    click.action = actions[6].id
    assert(decode(action_invoke(encode(click))).ok)
    assert(proposal().primary_game_id == 9 and #calls['launch.request'] == 1)
end)

test('a forged group or unrelated target cannot launch or promote another game', function()
    local click = {game_id = 5, action = 'duplicates.switch_copy', mode = 'launch', request_id = 'click',
        games = {{id = 5, name = 'x'}, {id = 6, name = 'x'}}, target_game_id = 6}
    assert(decode(action_invoke(encode(click))).error == 'invalid_copy')
    click.mode = 'promote'
    assert(decode(action_invoke(encode(click))).error == 'invalid_copy')
    assert(not calls['launch.request'] and not calls['duplicates.propose'])
end)

test('launch requires a fresh host request identity', function()
    local raw = '{"action":"duplicates.switch_copy.launch.2","game_id":5}'
    assert(decode(action_invoke(raw)).error == 'missing_request_id' and not calls['launch.request'])
end)

test('broker rejection is surfaced and never counted as a proposal', function()
    denied = 'kv.get'
    assert(not decode(job_run('{}')).ok and not calls['duplicates.propose'])
    denied = 'duplicates.propose'
    local result = decode(job_run('{}'))
    assert(result.error == 'proposal_failed' and result.proposed == 0)
end)

print('duplicate-hider: ' .. passed .. ' passed')
