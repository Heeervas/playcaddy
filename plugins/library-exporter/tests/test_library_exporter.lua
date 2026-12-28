-- Append to src/main.lua as a single sandbox chunk. The app is a stand-in with the messages of plugin-v1.md, and an
-- `fs.write` that keeps an unfinished file under a handle until its last part.
local passed, kv, jobs, staged, files, library, refused = 0
PAGE = 2

function host_call(method, raw)
    local p = decode(raw)
    if method == refused then error('broker rejected request') end
    if method == 'games.query' then
        assert(p.include_hidden == true and #p.fields == 4)
        local games, more = list(), false
        for _, game in ipairs(library) do
            if game.id > p.after_id then
                if #games == p.limit then more = true break end
                games[#games + 1] = game
            end
        end
        return encode({games = games, has_more = more, total = #library, revision = '3-9'})
    elseif method == 'fs.write' then
        assert(p.scope == 'exports' and p.atomic and #p.idempotency_key > 0)
        assert((p.handle == nil) == (p.row_offset == 0) and (p.handle == nil or p.handle == 'staged-1'))
        staged = (p.handle and staged or '') .. p.content
        if p.final then files[p.path] = staged end
        return '{"ok":true,"handle":"staged-1"}'
    elseif method == 'jobs.enqueue' then
        assert(#p.idempotency_key > 0)
        jobs[#jobs + 1] = p
    elseif method == 'kv.set' then
        kv[p.key] = encode(p.value)
    elseif method == 'kv.get' then
        return '{"value":' .. (kv[p.key] or 'null') .. '}'
    else
        assert(method == 'jobs.progress' and p.status:find(' '))
    end
    return '{"ok":true,"accepted":true}'
end

local function press(action)
    return decode(action_invoke('{"action_id":"' .. action .. '","request_id":"job-4","job_id":4,"kind":"action.invoke",'
        .. '"game_id":1,"game":{"id":1,"name":"One"},"generated_at":"2026-12-28T10:00:00Z"}'))
end
local function drain()
    local reply
    while #jobs > 0 do
        local job = table.remove(jobs, 1)
        reply = decode(job_run(encode({kind = job.kind, payload = job.payload, job_id = 5, request_id = 'job-5',
            generated_at = '2026-12-28T10:00:00Z'})))
        assert(reply.ok)
    end
    return reply
end
local function resolve(slot) return decode(ui_resolve('{"slot":"' .. slot .. '"}')) end

local function test(name, fn)
    kv, jobs, staged, files, refused = {}, {}, '', {}, nil
    library = {{id = 1, name = 'One', primary_source = 'epic-library', is_installed = true, effective_playtime_s = 90},
        {id = 4, name = 'Two', is_installed = false}, {id = 9, name = 'Three', primary_source = 'gog-library'}}
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('the button exports the whole library, not only the game he is on', function()
    assert(press('library-exporter.export').ok and not files['library.csv'] and #jobs == 1)
    assert(drain().count == 3)
    assert(files['library.csv'] == 'Id,Nombre,Tienda,Instalado,Segundos jugados\r\n1,"One","Epic",Sí,90\r\n'
        .. '4,"Two","",No,0\r\n9,"Three","GOG",No,0\r\n')
    local rows = resolve('settings.library-exporter').payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == 'library.csv' and rows[3].value == '3')
end)

test('Markdown and JSON are whole documents too', function()
    press('library-exporter.markdown')
    drain()
    local _, lines = files['library.md']:gsub('\n', '')
    assert(lines == 5)
    press('library-exporter.json')
    drain()
    local games = decode(files['library.json'])
    assert(#games == 3 and games[1].source == 'Epic' and games[3].name == 'Three')
    library = {}
    press('library-exporter.json')
    assert(files['library.json'] == '[]')
end)

test('a title cannot become a formula, a line or a column', function()
    assert(csv('=x,"y"\r\nz') == '"\'=x,""y""\r\nz"' and csv(' +cmd') == '"\' +cmd"' and csv('-2') == '"\'-2"')
    assert(csv('\rSUM(A1)') == '"\'\rSUM(A1)"' and csv('\239\187\191\239\187\191=1+1') == '"\'=1+1"')
    assert(markdown('a|b\n<c>[x]') == 'a\\|b &lt;c&gt;\\[x\\]' and markdown('A\0\t\11\31\127B') == 'A     B')
end)

test('a failure is said in plain words and leaves the last file as it was', function()
    for method, code in pairs({['games.query'] = 'not_read', ['fs.write'] = 'not_written', ['jobs.enqueue'] = 'not_queued'}) do
        files, refused = {['library.csv'] = 'before'}, method
        local reply = press('library-exporter.export')
        assert(not reply.ok and reply.code == code and reply.error == said[code] and files['library.csv'] == 'before')
    end
    assert(press('other').error == said.unknown_action)
    library, refused = {library[1]}, 'kv.set'
    assert(press('library-exporter.export').ok and files['library.csv'] ~= 'before')
end)

test('one button, and nothing to say before the first export', function()
    local actions = resolve('game.context_actions').payload.actions
    assert(#actions == 1 and actions[1].id == 'library-exporter.export' and actions[1].label:find('toda la biblioteca'))
    assert(resolve('settings.library-exporter').payload.rows[1].value == 'Nunca')
    assert(ui_resolve('{"slot":"details.library-exporter"}') == 'null' and decode(library_sync('{}')).ok)
end)

return passed
