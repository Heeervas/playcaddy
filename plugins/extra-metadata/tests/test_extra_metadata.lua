-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, folders, denied, library = {}, 0
local GAME = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
local ROOT = 'games/' .. GAME

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if method == denied then error('rejected') end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'games.query' then return library(p) end
    if method == 'fs.read' then
        assert(p.scope == 'extra-metadata' and p.op == 'list_dir')
        return folders[p.path] or '{"exists":false}'
    end
    return '{"ok":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, denied = {}, {}, nil
    folders = {[ROOT] = [=[{"entries":[
        {"name":"logo.png","size":900,"modified":1},{"name":"VideoTrailer.mp4","size":5000,"modified":1},
        {"name":"VideoMicrotrailer.mp4","size":400,"modified":1},{"name":"Music Files","is_dir":true},
        {"name":"notes.txt","size":3},{"name":"SplashScreen.mp4","size":3}]}]=],
        [ROOT .. '/Music Files'] = '{"entries":[{"name":"b.mp3","size":8,"modified":1},{"name":"a.ogg","size":8,"modified":1}]}'}
    library = function() return '{"games":[{"id":7,"legacy_guid":"' .. GAME .. '"}]}' end
    tests[n][2]()
    assert(not calls['http.request'] and not calls['fs.write'] and not calls['launch.request'])
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local function scan() return decode(job_run('{"kind":"extra-metadata.scan","job_id":4,"payload":{"game_id":7}}')) end
local function imports() return calls['media.import'] or {} end

test('index and import every recognised file', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    local result = decode(action_invoke('{"action":"extra-metadata.scan","game_id":7}'))
    assert(result.ok and result.found == 5 and result.imported == 5 and result.rejected == 0)
    local roles, keys = {}, {}
    for i, item in ipairs(imports()) do
        roles[i] = item.role
        assert(item.replace_policy == 'atomic_new_file' and item.scope == 'extra-metadata' and not item.url)
        assert(not keys[item.idempotency_key])
        keys[item.idempotency_key] = true
    end
    assert(table.concat(roles, ' ') == 'logo trailer microtrailer soundtrack soundtrack')
    assert(imports()[1].path == ROOT .. '/logo.png' and imports()[4].path == ROOT .. '/Music Files/a.ogg')
end)

test('an unchanged folder costs no imports, a changed file is imported again', function()
    scan()
    assert(scan().unchanged == 5 and #imports() == 5)
    folders[ROOT] = folders[ROOT]:gsub('"size":900,"modified":1', '"size":900,"modified":2')
    assert(scan().imported == 1 and #imports() == 6)
    assert(imports()[1].idempotency_key ~= imports()[6].idempotency_key)
    action_invoke('{"action":"extra-metadata.scan","game_id":7}')
    assert(#imports() == 11)
end)

test('badges show what the last scan found and drop deleted files', function()
    local request = '{"slot":"game.badges","game_id":7}'
    assert(ui_resolve(request) == 'null')
    scan()
    local badges = decode(ui_resolve(request)).payload.badges
    assert(#badges == 4 and badges[1].label == 'Logo' and badges[4].label == 'Soundtrack')
    folders[ROOT] = '{"entries":["Logo.png"]}'
    scan()
    assert(#decode(ui_resolve(request)).payload.badges == 1)
    folders = {}
    assert(scan().found == 0 and ui_resolve(request) == 'null')
end)

test('a refused import is reported and retried by the next scan', function()
    denied = 'media.import'
    local result = scan()
    assert(not result.ok and result.error == 'import_failed' and result.failed == 5)
    denied = nil
    assert(scan().imported == 5)
end)

test('an unreadable or partial folder never erases the index', function()
    scan()
    folders[ROOT] = '{"entries":[],"truncated":true}'
    assert(scan().error == 'partial_listing')
    denied = 'fs.read'
    assert(scan().error == 'read_failed' and #store['index:7'].files == 5)
end)

test('links, empty, oversized and misnamed files are not imported', function()
    folders[ROOT] = [=[{"entries":[{"name":"Logo.png","size":0},{"name":"VideoTrailer.mp4","size":9,"is_reparse":true},
        {"name":"VideoMicrotrailer.mp4","size":999999999999},{"name":"../Logo.png","size":5},
        {"name":"theme.mp3:x","size":5},null,"theme.exe"]}]=]
    local result = scan()
    assert(result.found == 0 and result.rejected == 3 and not calls['media.import'])
    assert(decode(action_invoke('{"action":"extra-metadata.scan","game_id":7,"legacy_guid":"../../x"}')).error == 'missing_guid')
end)

test('a library scan pages forward in background jobs', function()
    library = function(p)
        if p.after_id == 0 then return '{"games":[{"id":3,"legacy_guid":null},{"id":7,"legacy_guid":"' .. GAME .. '"}],"has_more":true}' end
        return '{"games":[],"has_more":false}'
    end
    assert(decode(library_sync('{}')).queued and not calls['fs.read'])
    local queue = calls['jobs.enqueue']
    assert(decode(job_run(encode(queue[1]))).after == 7 and #queue == 2)
    local result = decode(job_run(encode(queue[2])))
    assert(result.ok and result.games == 1 and result.skipped == 1 and result.found == 5 and #queue == 2)
    assert(queue[1].idempotency_key ~= queue[2].idempotency_key and queue[1].priority == 'background')
    library_sync('{}')
    assert(queue[3].idempotency_key ~= queue[1].idempotency_key)
    library = function() return '{"games":[{"id":1,"legacy_guid":"' .. GAME .. '"},{"id":2,"legacy_guid":"' .. GAME .. '"}],"has_more":false}' end
    PAGE_FILES = 5
    assert(decode(job_run(encode(queue[3]))).after == 1 and queue[4].payload.found == 5)
    PAGE_FILES = 20
    library = function() return '{"games":[{"id":9},{"id":9}]}' end
    assert(decode(job_run(encode(queue[3]))).error == 'unordered_page')
end)

test('settings and context action are declarative', function()
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].label == 'Scan Extra Metadata')
    assert(decode(ui_resolve('{"slot":"settings.extra-metadata"}')).payload.rows[3].value == 'Never')
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('extra-metadata: ' .. passed .. ' passed')
end
