-- The kit alone, with the largest answers that the app lets through and the limits of one real call.
-- Run by `scripts/test.sh --plugins`. What does not need this size is in core/plugins/kit_tests.blood.

-- A body of almost 900 KB inside a line of almost 1 MB: 6,100 games with a long text each that nobody asked for.
local rows = {}
for i = 1, 6100 do
    rows[i] = '{\\"id\\":' .. i .. ',\\"skipped\\":{\\"text\\":\\"' .. string.rep('a', 100) .. '\\\\n\\"},\\"name\\":\\"Game ' .. i .. '\\"}'
end
local line = '{"status_code":200,"body":"[' .. table.concat(rows, ',') .. ']"}'
assert(#line > 900000 and #line < 1048576, 'the line is not of the size it should be: ' .. #line)

function app_host_call(method)
    if method == 'http.request' then
        return line
    end
    return '{"ok":true}'
end

rows = nil

function whole()
    local seen
    local reply = caddy.answer('{"now_s":1767225600}', function()
        seen = caddy.fetch({ url = 'https://example.test/' }, { id = true, name = true })
        return { ok = true }
    end)
    assert(reply == '{"ok":true}', reply)
    assert(#seen == 6100 and seen[6100].id == 6100 and seen[6100].name == 'Game 6100' and seen[1].skipped == nil)
end

-- The same line cut anywhere is refused, not half read.
function cut()
    line = line:sub(1, 900000)
    local reply = caddy.answer('{}', function()
        return caddy.fetch({ url = 'https://example.test/' }, { id = true })
    end)
    assert(reply == '{"error":"este complemento ha contestado algo que no se entiende","ok":false}', reply)
end
