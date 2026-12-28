-- Now Playing, against a stand-in for the app: tests/plugins/app.lua.
local files = {}

METHODS['fs.write'] = function(p)
    assert(p.scope == 'now-playing' and p.atomic)
    files[p.path] = p.content
    return { ok = true, accepted = true }
end

local function told(event, game)
    return json_decode(job_run(json_encode({ job_id = 8, request_id = 'job-8', kind = event, event = event, now_s = NOW_S, game_id = game.id, game = game })))
end

test('the file has the name of the game while he plays, and nothing after', function()
    library({ id = 7, name = 'Faro' })
    same(told('game.started', { id = 7, name = 'Faro' }).ok, true)
    same(files['now-playing.txt'], 'Faro')
    same(told('game.session_ended', { id = 7, name = 'Faro' }).ok, true)
    same(files['now-playing.txt'], '')
end)

test('a hidden game is never named, and takes the name of the one before away', function()
    library({ id = 7, name = 'Faro' })
    files['now-playing.txt'] = 'Otro'
    told('game.started', { id = 7, name = 'Faro', is_hidden = true })
    same(files['now-playing.txt'], '')
end)

test('a name is one plain line', function()
    library({ id = 7 })
    told('game.started', { id = 7, name = 'Faro\r\n<b>x</b>' })
    assert(not files['now-playing.txt']:find('[\r\n<>]'), files['now-playing.txt'])
end)

test('a refusal is said', function()
    library({ id = 7 })
    refused['fs.write'] = 'failed'
    fails(told('game.started', { id = 7, name = 'Faro' }), 'No se pudo escribir a qué estás jugando')
end)

test('its card says where the file is', function()
    library({ id = 7 })
    assert(view('settings.now-playing').payload.text:find('now-playing.txt', 1, true))
end)

finish_tests()
