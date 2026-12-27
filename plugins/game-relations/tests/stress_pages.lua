-- Append to src/main.lua. Call test_page(size, offset) with a fresh step budget
-- for each page, starting at zero; feed back its result until it returns size.
local written, dense
function host_call(method, raw)
    assert(method == 'kv.set')
    local p = decode(raw)
    written = written + 1
    assert(p.key == 'related:' .. written and p.value.game_id == written)
    local ids = p.value.related_ids
    assert(is_list(ids) and #ids == (dense and 5 or 0))
    for i, id in ipairs(ids) do assert(id == (i >= written and i + 1 or i)) end
    return '{"ok":true}'
end
function test_page(size, offset)
    written, dense = offset, size ~= 250
    local games = {}
    local row = dense and '{"id":%d,"tags":["shared"]}' or '{"id":%d,"tags":[]}'
    for i = 1, size do games[i] = string.format(row, i) end
    local raw = '{"offset":' .. offset .. ',"games":[' .. table.concat(games, ',') .. ']}'
    local r = decode(job_run(raw))
    assert(r.ok and r.saved > 0 and written == offset + r.saved)
    if written < size then assert(r.next_offset == written)
    else assert(offset > 0 and written == size and not r.next_offset) end
    return written
end
