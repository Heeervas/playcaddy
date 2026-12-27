-- Evaluate separately after src/main.lua. Only the cached KV document is available.
local cached
function host_call(method, raw)
    assert(method == 'kv.get' and decode(raw).key == 'review:2026')
    return encode({value = cached})
end

local function view(slot)
    local result = decode(ui_resolve(encode({slot = slot, year = 2026})))
    if result ~= null then return result.payload end
end

local tags_in, tags_out = '<spoiler>x</spoiler><Esc>', '(spoiler)x(/spoiler)(Esc)'
local uri_in, uri_out = 'javascript:alert(1)vbscript:xdata:text/html,x', 'javascript_alert(1)vbscript_xdata_text_html,x'

-- Year cards and rows sanitize cached store, genre and game text.
do
    local label = tags_in .. uri_in
    cached = {year = 2026, played = 1, total_s = 90, completions = 0, favorites_added = 0,
        top = {{title = label, score = 90}}, genres = {{name = label, seconds = 90}},
        store = 'Data:Text/HTML\n', monthly_s = {0, 0, 90, 0, 0, 0, 0, 0, 0, 0, 0, 0}}
    local rows = view('settings.year-in-review').rows
    assert(rows[5].value == 'data_text_html' and rows[6].label == '#1 ' .. tags_out .. uri_out)
    assert(rows[7].label == tags_out .. uri_out and view('fullscreen.home').cards[1].badge == tags_out .. uri_out)
    cached.top[1].title = false
    assert(not view('fullscreen.home'))
end

-- A favorite-only year has a meaningful badge. Corrupt counts hide the card.
do
    cached = decode([[{"year":2026,"played":0,"total_s":0,"completions":0,"favorites_added":1,
        "top":[],"genres":[],"monthly_s":[0,0,0,0,0,0,0,0,0,0,0,0]}]])
    assert(view('fullscreen.home').cards[1].badge == '1 favorite added')
    cached.completions = -1
    assert(not view('fullscreen.home'))
    cached.completions, cached.favorites_added = 0, '1'
    assert(not view('fullscreen.home'))
end

return '2'
