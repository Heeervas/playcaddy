local request = '{"game_id":7,"platform":"Windows"}'
local xml = [[<LaunchBox>
<Game><DatabaseID>1</DatabaseID><Name>A &amp; B</Name><Platform>Console</Platform></Game>
<GameImage><DatabaseID>2</DatabaseID><Type>Box - Front</Type><FileName>a.png</FileName></GameImage>
<Game><DatabaseID>2</DatabaseID><Name>A &amp; B</Name><Platform>Windows</Platform>
<Overview>Rock &amp; roll</Overview><ReleaseDate>1998-06-02</ReleaseDate><MaxPlayers>2</MaxPlayers>
<Developer>Dev</Developer><Publisher>Pub</Publisher><Cooperative>false</Cooperative>
<Genres> Arcade  ; Puzzle </Genres><ESRB>E</ESRB></Game>
<GameImage><DatabaseID>1</DatabaseID><Type>Clear Logo</Type><FileName>other.jpg</FileName></GameImage>
<GameImage><DatabaseID>2</DatabaseID><Type>Fanart - Background</Type><FileName>b.jpg</FileName></GameImage>
<GameImage><DatabaseID>2</DatabaseID><Type>Clear Logo</Type><FileName>c.png</FileName></GameImage>
<GameImage><DatabaseID>2</DatabaseID><Type>Clear Logo</Type><FileName>../x.png</FileName></GameImage>
</LaunchBox>]]
local fixture = encode({content = xml})
local online = '{"game_id":7,"title":"A & B","source":"online"}'
-- Concatenate after src/main.lua. The fixture peer uses only the v1 JSON boundary.
local passed = 0
local calls, response, denied
function host_call(method, raw)
    local args = decode(raw)
    local list = calls[method] or {}
    list[#list + 1] = args
    calls[method] = list
    if denied == method then return '{"ok":false,"error":"denied"}' end
    if method == 'http.request' then return response end
    if method == 'games.query' then return '{"games":[{"id":7,"name":"A & B"}]}' end
    if method == 'fs.read' then return response end
    return '{"ok":true,"error":null}'
end

local function test(name, fn)
    calls, denied = {}, nil
    response = fixture
    fn()
    passed = passed + 1
    print('ok - ' .. name)
end

test('v1 lifecycle, inert sync and declarative slots', function()
    assert(decode(initialize('{}')).protocol == 1)
    local sync = decode(library_sync('{}'))
    assert(sync.ok and sync.skipped and decode(shutdown('{}')).ok)
    local menu = decode(ui_resolve('{"slot":"game.context_actions"}'))
    assert(menu.component == 'actions' and menu.payload.actions[1].id == provider .. '.refresh')
    local panel = decode(ui_resolve(encode({slot = 'settings.' .. provider})))
    assert(panel.component == 'metadata-rows' and panel.payload.rows[1].value)
    assert(ui_resolve('{"slot":"settings.other"}') == 'null' and not next(calls))
end)

test('reject mismatched IDs and unknown actions before broker access', function()
    assert(decode(job_run('{"game_id":2,"game":{"id":3}}')).error == 'invalid_game')
    assert(decode(action_invoke('{"action":"other"}')).error == 'unknown_action')
    assert(not next(calls))
end)

test('local title query, platform disambiguation, entities and image join', function()
    local r = decode(metadata_resolve(request))
    assert(r.ok and r.media_count == 3 and not calls['http.request'])
    local fs = calls['fs.read'][1]
    assert(fs.scope == 'launchbox' and fs.path == 'Metadata.xml')
    local proposal = calls['games.propose'][1]
    local f = proposal.fields
    assert(proposal.game_id == 7 and proposal.external_id == '2')
    assert(f.description == 'Rock & roll' and f.release_year == 1998 and f.age_rating == 'E')
    assert(f.developer == 'Dev' and f.publisher == 'Pub' and f.genres[1] == 'Arcade' and f.genres[2] == 'Puzzle')
    assert(f.cooperative == false and f.max_players == 2)
    local media = calls['media.import']
    assert(media[1].url == 'https://images.launchbox-app.com/a.png' and media[1].kind == 'cover')
    assert(calls['media.import'][1].idempotency_key ~= calls['media.import'][2].idempotency_key)
    assert(media[2].kind == 'background' and media[3].kind == 'logo')
end)

test('empty XML records are skipped but stray closings reject the excerpt', function()
    local game = '<Game><Name>A &amp; B</Name><DatabaseID>2</DatabaseID><Overview>Valid</Overview></Game>'
    local p = '{"game_id":7,"title":"A & B"}'
    response = encode({content = '<Game/><GameImage />' .. game})
    assert(decode(job_run(p)).ok and calls['games.propose'][1].fields.description == 'Valid')
    response = encode({content = game:gsub('</Game>', '</Extra></Game>')})
    assert(decode(job_run(p)).error == 'no_match' and #calls['games.propose'] == 1)
end)

test('hexadecimal title and Unicode and decimal references', function()
    response = encode({content = '<Game><Name>Assassin&#x27;s Creed</Name><DatabaseID>3</DatabaseID>' ..
        '<Overview>It&#X2019;s here&#33;</Overview></Game>'})
    assert(decode(job_run(encode({game_id = 7, title = "Assassin's Creed"}))).ok)
    assert(calls['games.propose'][1].fields.description == 'It’s here!')
end)

test('ambiguous and truncated dumps do not write or go online', function()
    assert(decode(job_run('{"game_id":7}')).error == 'no_match')
    response = encode({content = xml, truncated = true})
    assert(decode(job_run(request)).error == 'read_failed')
    assert(not calls['http.request'] and not calls['games.propose'] and not calls['media.import'])
end)

test('online action only proposes an exact HTTPS card cover', function()
    local html = [[<a href="/games/details/12-test"><img src="https://images.launchbox-app.com/box.jpg"><h3>A &amp; B</h3><p>PC</p></a>]]
    response = encode({status = 200, body = html})
    local p = decode(online)
    p.action = 'launchbox-metadata.refresh'
    assert(decode(action_invoke(encode(p))).media_count == 1)
    assert(calls['http.request'][1].url == 'https://gamesdb.launchbox-app.com/games/results/?title=A%20%26%20B')
    response = encode({status = 200, body = html:gsub('%.com/', '.com.evil/')})
    assert(not decode(job_run(online)).ok and #calls['media.import'] == 1)
end)

test('rate limit and service failure never write', function()
    for _, code in ipairs({429, 503}) do
        response = encode({status_code = code, ok = false, retry_after_ms = 2500})
        local r = decode(metadata_resolve(online))
        assert(not r.ok and r.status_code == code)
        assert(r.retry_after_ms == (code == 429 and 2500 or nil))
    end
    assert(not calls['games.propose'] and not calls['media.import'])
end)

test('stable write keys distinguish changed content and media', function()
    local small = '<Game><Name>A &amp; B</Name><Platform>Windows</Platform><DatabaseID>2</DatabaseID><Overview>Rock</Overview></Game>'
    response = encode({content = small})
    assert(decode(job_run(request)).ok and decode(job_run(request)).ok)
    response = encode({content = small:gsub('Rock', 'Rkco')})
    assert(decode(job_run(request)).ok)
    local writes = calls['games.propose']
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
    assert(writes[1].idempotency_key ~= writes[3].idempotency_key)
end)

return passed
