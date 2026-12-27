-- Concatenate after src/main.lua. The fixture crosses the JSON-string boundary.
local passed, db, writes, denied, games = 0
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
    if method == 'games.query' then return games end
    error('unexpected call')
end

local function test(name, fn)
    db, writes, denied, games = {}, {}, nil, nil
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
    assert(view('game.context_actions').actions[1].id == 'lootlog.record')
    assert(invoke({action = 'unknown'}).error == 'unknown_action' and #writes == 0)
    assert(decode(shutdown('{}')).ok)
end)

local purchase = [[{"action":"lootlog.record","game_id":7,"price_paid":4.2,"currency":"EUR","store":"GOG","purchase_date":"2024-02-29","tag":null}]]

test('purchase, retry and live effective time', function()
    assert(not view('details.details', 7) and not view('game.badges', 7))
    assert(decode(action_invoke(purchase)).ok and decode(action_invoke(purchase)).ok)
    assert(writes[1].idempotency_key == writes[2].idempotency_key)
    games = '{"games":[{"id":7,"effective_playtime_s":36000}]}'
    assert(view('game.badges', 7).badges[1].label == '€0.42/h')
    local rows = view('details.details', 7).rows
    assert(rows[1].value == '€4.20' and rows[2].value == 'GOG' and rows[3].value == '2024-02-29 · purchase')
    assert(rows[4].value == '€0.42/h')
    assert(not view('details.details', 2))
end)

test('edits replace, currencies stay separate, zero hours never divide', function()
    assert(decode(action_invoke(purchase)).ok)
    local p = decode(purchase)
    p.price_paid, p.tag = 5, 'bundle'
    assert(invoke(p).ok and writes[2].idempotency_key ~= writes[1].idempotency_key)
    p.game_id, p.price_paid, p.tag = 8, 1, 'subscription'
    assert(invoke(p).ok)
    p.game_id, p.currency, p.price_paid, p.tag = 9, 'USD', 0, 'free'
    assert(invoke(p).ok and view('game.badges', 9).badges[1].label == 'Free')
    games = '{"games":[{"id":7,"effective_playtime_s":7200},{"id":8,"effective_playtime_s":3600},{"id":9,"effective_playtime_s":0}]}'
    local rows = view('settings.lootlog').rows
    assert(#rows == 2 and rows[1].label == 'EUR' and rows[1].value == '€6.00 spent · €2.00/h')
    assert(rows[2].value == '$0.00 spent · Cost/hour unavailable')
    for key in pairs(rows[1]) do assert(key == 'label' or key == 'value') end
    games = '{"games":[]}'
    local missing = view('settings.lootlog').rows[1]
    assert(missing.incomplete == nil and missing.value == '€6.00 spent · Cost/hour unavailable')
end)

test('invalid purchases and unavailable storage never report success', function()
    local p = decode(purchase)
    for _, price in ipairs({'-0.000000001', '-1', '1000000.000000001'}) do
        local raw = purchase:gsub('4%.2', price)
        assert(decode(action_invoke(raw)).error == 'invalid_price' and #writes == 0)
    end
    p.price_paid, p.purchase_date = 1, '2025-02-29'
    assert(not invoke(p).ok)
    denied = 'kv.get'
    assert(decode(action_invoke(purchase)).error == 'ledger_unavailable')
    denied = 'kv.set'
    assert(decode(action_invoke(purchase)).error == 'write_failed' and #writes == 0)
end)

local tags_in, tags_out = '<spoiler>x</spoiler><Esc>', '(spoiler)x(/spoiler)(Esc)'
local uri_in, uri_out = 'javascript:alert(1)vbscript:xdata:text/html,x', 'javascript_alert(1)vbscript_xdata_text_html,x'

test('store labels are plain text without changing the ledger', function()
    local p = decode(purchase)
    for _, pair in ipairs({{tags_in, tags_out}, {uri_in, uri_out}, {'JaVa\tScRiPt:\127', 'javascript_'}}) do
        p.store = pair[1]
        assert(invoke(p).ok and db.ledger[1][4] == p.store)
        assert(view('details.details', 7).rows[2].value == pair[2])
    end
end)

test('JSON numbers must have a decimal integer part and complete fraction and exponent', function()
    assert(ui_resolve('{"slot":"other","n":-0.25E+2,"positive":1.25e-2}') == 'null')
    for _, token in ipairs({'0x10', '+1', '01', '-01', '.5', '1.', '1e', '1e+'}) do
        assert(not pcall(ui_resolve, '{"slot":"other","n":' .. token .. '}'), token)
    end
end)

return tostring(passed)
