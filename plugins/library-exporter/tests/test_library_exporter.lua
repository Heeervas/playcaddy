-- Append to src/main.lua and evaluate as one sandbox chunk.
local passed, writes, summary, queued, pages, denied, query = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == denied then return '{"ok":false}' end
    if method == 'games.query' then
        query = p
        return pages[p.offset]
    end
    if method == 'fs.write' then
        writes[#writes + 1] = p
        return '{"ok":true,"handle":"staged"}'
    elseif method == 'kv.set' and p.key == 'last_export' then
        summary = p.value
    elseif method == 'jobs.enqueue' then
        queued = p.payload
    else
        error('unexpected call')
    end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    writes, summary, queued, pages, denied, query = {}, nil, nil, {}, nil, nil
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

local first = '{"games":[{"id":1,"name":"One"}],"has_more":true}'
local request = '{"action":"library-exporter.export","games":[{"id":1,"name":"One"}]}'

test('lifecycle and non-export events are passive', function()
    assert(decode(initialize()).protocol == 1 and decode(shutdown()).ok)
    assert(library_sync('{}') == 'null' and metadata_resolve('{}') == 'null')
    assert(decode(ui_resolve('{"slot":"game.context_actions"}')).payload.actions[1].label == 'Export library')
    assert(decode(ui_resolve('{"slot":"settings.library-exporter"}')).component == 'metadata-rows')
    assert(ui_resolve('{"slot":"details.library-exporter"}') == 'null' and #writes == 0)
end)

test('exact CSV quoting, CRLF, embedded lines and formula neutralization in all text columns', function()
    local result = decode(action_invoke([[{"action":"library-exporter.export","format":"csv","games":[
        {"id":1,"name":"=x,\"y\"\r\nz","primary_source":" +cmd","is_installed":true,"effective_playtime_s":9},
        {"id":2,"name":"-2","source":"@evil"}]}]]))
    assert(result.cached and summary.count == 2 and summary.format == 'csv')
    local write = writes[1]
    assert(write.scope == 'exports' and write.atomic and write.final and write.path == 'library.csv')
    assert(write.content == 'id,name,source,installed,playtime_s\r\n1,"\'=x,""y""\r\nz","\' +cmd",true,9\r\n2,"\'-2","\'@evil",false,0\r\n')
end)

test('Markdown cannot add columns, lines, raw elements or links', function()
    assert(decode(job_run([[{"format":"markdown","filename":"library.md","games":[
        {"id":1,"name":"a|b\n<c>[x]","source":"A\u0000\t\u000b\u001f\u007fB"}]}]])).ok)
    assert(writes[1].content:find('A     B', 1, true))
    assert(writes[1].path == 'library.md' and writes[1].content:find('a\\|b &lt;c&gt;\\[x\\]', 1, true))
end)

test('paged JSON uses broker handle, a single array and no premature summary', function()
    pages[0], pages[1] = first, '{"games":[{"id":2,"name":"Two","source":null}],"has_more":false}'
    local result = decode(action_invoke('{"action":"library-exporter.export","format":"json"}'))
    assert(result.pending and queued.offset == 1 and not writes[1].final and not summary)
    assert(query.include_hidden and not query.hide_secondary_duplicates)
    local final = decode(job_run(encode(queued)))
    assert(final.cached and summary.count == 2 and query.offset == 1)
    assert(writes[2].final and writes[2].handle == 'staged' and writes[2].row_offset == 1)
    local games = decode(writes[1].content .. writes[2].content)
    assert(#games == 2 and games[1].name == 'One' and games[2].name == 'Two')
end)

test('only selected games can be written; invalid selections never expand to full library', function()
    pages[0] = '{"games":[{"id":1,"name":"One"}]}'
    assert(not decode(job_run('{"game_ids":[]}')).ok and not query)
    assert(not decode(job_run('{"game_ids":false}')).ok and not query)
    assert(not decode(job_run('{"game_ids":[2]}')).ok and #writes == 0)
    assert(decode(job_run('{"game_id":1}')).ok and query.game_ids[1] == 1)
end)

test('failed staging or enqueue never publishes success; cache failure preserves export status', function()
    denied = 'fs.write'
    assert(decode(action_invoke(request)).error == 'write_failed' and not summary)
    pages[0], denied = first, 'jobs.enqueue'
    assert(decode(job_run('{}')).error == 'enqueue_failed' and not summary and not writes[1].final)
    denied = 'kv.set'
    local result = decode(action_invoke(request))
    assert(result.ok and not result.cached)
end)

test('retries use compact keys; changed exports use different keys', function()
    action_invoke(request)
    action_invoke(request)
    action_invoke(request:gsub('One', 'Two'))
    local key = writes[1].idempotency_key
    assert(#key == 16 and key == writes[2].idempotency_key and key ~= writes[3].idempotency_key)
end)

test('invalid action, format or page cannot overwrite; empty JSON is an array', function()
    assert(not decode(action_invoke('{"action":"other"}')).ok)
    assert(not decode(job_run('{"format":"../exe"}')).ok)
    assert(not decode(job_run('{"games":{},"format":"json"}')).ok and #writes == 0)
    assert(decode(job_run('{"games":[],"format":"json"}')).ok and writes[1].content == '[]')
end)

test('a later page cannot repeat a selected ID or change the snapshot', function()
    pages[0] = '{"games":[{"id":1,"name":"One"}],"revision":9,"has_more":true}'
    assert(decode(job_run('{"game_ids":[1,2]}')).pending)
    pages[0] = '{"games":[{"id":1,"name":"One"}],"revision":9}'
    assert(decode(job_run(encode(queued))).error == 'invalid_game')
    pages[0] = '{"games":[{"id":2,"name":"Two"}],"revision":10}'
    assert(decode(job_run(encode(queued))).error == 'revision_changed')
    assert(#writes == 1 and not writes[1].final and not summary)
end)

test('decoded arrays are independent and retain their JSON type', function()
    local a = decode('[]')
    a[1] = 7
    assert(encode(decode('[]')) == '[]' and encode(a) == '[7]' and encode(decode('{}')) == '{}')
end)

return passed
