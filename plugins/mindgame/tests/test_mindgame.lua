-- Concatenate after src/main.lua. The fixture crosses the JSON-string boundary.
local passed, db, writes, denied = 0
function host_call(method, raw)
    local p = decode(raw)
    if method == denied then return '{"ok":false}' end
    if method == 'kv.get' then return encode({value = db[p.key]}) end
    if method == 'kv.set' then
        assert(#p.idempotency_key == 16 and p.idempotency_key:match('^%x+$'))
        writes[#writes + 1] = p
        db[p.key] = p.value
        return '{"ok":true,"error":null}'
    end
    error('unexpected call')
end

local function test(name, fn)
    db, writes, denied = {}, {}, nil
    local ok, err = pcall(fn)
    if not ok then error(name .. ': ' .. tostring(err)) end
    passed = passed + 1
    print('ok - ' .. name)
end

local function invoke(p) return decode(action_invoke(encode(p))) end
local function view(slot, id)
    local result = decode(ui_resolve(encode({slot = slot, game_id = id})))
    if result ~= null then return result.payload end
end

test('lifecycle and dispatch', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null')
    assert(metadata_resolve('{}') == 'null' and ui_resolve('{"slot":"other"}') == 'null')
    assert(view('game.context_actions').actions[1].id == 'mindgame.save')
    assert(invoke({action = 'unknown'}).error == 'unknown_action' and #writes == 0)
    assert(decode(shutdown('{}')).ok)
end)

local edit = [[{"action":"mindgame.save","game_id":7,"score":9,"note":"A \"quote\"\n\uD83C\uDFAE","moods":["Cozy","Calm"]}]]

test('note escapes, mood and review survive a journal-only update', function()
    assert(not view('details.notes', 7) and view('settings.mindgame').actions[1].id == 'mindgame.save')
    assert(decode(action_invoke(edit)).ok)
    assert(decode(action_invoke([[{"action":"mindgame.save","game":{"id":7},"score":null,"entry":{"id":"a","date":"Jan 2","text":"Act II"}}]])).ok)
    local rows = view('details.notes', 7).rows
    assert(rows[1].value == 'A "quote"\n🎮' and rows[2].value == '9/10')
    assert(rows[3].value == 'Cozy · Calm' and rows[4].value == 'Act II')
    assert(not view('details.notes', 8) and rows[4].label == 'Jan 2')
end)

test('journal IDs prevent duplicate appends and conflicting rewrites', function()
    local p = {action = 'mindgame.save', game_id = 7, entry = {id = 'a', text = 'Start'}}
    assert(invoke(p).ok and invoke(p).ok and #writes == 1)
    p.entry.text = 'Later'
    assert(invoke(p).error == 'entry_conflict')
    p.entry.id = 'b'
    assert(invoke(p).ok)
    local rows = view('details.notes', 7).rows
    assert(#rows == 2 and rows[1].value == 'Later' and rows[2].value == 'Start')
end)

test('invalid score, null tag, read failure and denied save preserve notes', function()
    assert(decode(action_invoke(edit)).ok)
    local p = decode(edit)
    p.score = 11
    assert(invoke(p).error == 'invalid_score')
    p.score, p.moods = 10, {null}
    assert(invoke(p).error == 'invalid_moods')
    denied = 'kv.get'
    assert(decode(action_invoke(edit)).error == 'notes_unavailable')
    denied = 'kv.set'
    assert(decode(action_invoke(edit)).error == 'write_failed' and #writes == 1)
end)

local tags_in, tags_out = '<spoiler>x</spoiler><Esc>', '(spoiler)x(/spoiler)(Esc)'
local uri_in, uri_out = 'javascript:alert(1)vbscript:xdata:text/html,x', 'javascript_alert(1)vbscript_xdata_text_html,x'

test('note, moods and journal render plain text but preserve original contents', function()
    local p = {action = 'mindgame.save', game_id = 7, note = tags_in .. uri_in,
        moods = {'<Esc>\r', 'vBsCrIpT:x'}, entry = {id = 'x', date = 'DATA:TEXT/HTML\t', text = tags_in .. uri_in}}
    assert(invoke(p).ok and db['notes:7'].note == p.note)
    local rows = view('details.notes', 7).rows
    assert(rows[1].value == tags_out .. uri_out and rows[2].value == '(Esc) · vbscript_x')
    assert(rows[3].label == 'data_text_html' and rows[3].value == tags_out .. uri_out)
end)

test('JSON numbers must have a decimal integer part and complete fraction and exponent', function()
    assert(ui_resolve('{"slot":"other","n":-0.25E+2,"positive":1.25e-2}') == 'null')
    for _, token in ipairs({'0x10', '+1', '01', '-01', '.5', '1.', '1e', '1e+'}) do
        assert(not pcall(ui_resolve, '{"slot":"other","n":' .. token .. '}'), token)
    end
end)

return tostring(passed)
