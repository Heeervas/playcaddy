-- Append to src/main.lua in a separate sandbox chunk.
local passed, writes, calls = 0
function host_call(method, raw)
    calls = calls + 1
    if method == 'fs.write' then writes[#writes + 1] = decode(raw) end
    return '{"ok":true}'
end

local function test(name, fn)
    writes, calls = {}, 0
    fn()
    print('ok - ' .. name)
    passed = passed + 1
end

test('CSV guards carriage returns and repeated UTF-8 BOMs', function()
    assert(decode(job_run([[{"path":"library.csv","games":[
        {"id":1,"name":"\rSUM(A1)","source":"  \rfoo"},
        {"id":2,"name":"\ufeff\ufeff=1+1"}]}]])).ok)
    assert(writes[1].content:find('1,"\'\rSUM(A1)","\'  \rfoo",false,0\r\n2,"\'=1+1"', 1, true))
end)

test('only the fixed format filename is allowed before any broker calls', function()
    for _, path in ipairs({false, 1, '', '  ', '..', 'a/b', 'a\\b', '\\\\host\\share', 'C:x', 'a:b', 'a\0b',
        'library.csv.', 'library.csv ', 'con.csv', 'prn', 'AUX', 'NUL', 'CONIN$', 'CONOUT$', 'COM0', 'Lpt9',
        'COM¹.csv', 'LPT²', 'com³', 'other.csv', 'library.json'}) do
        assert(decode(job_run(encode({path = path}))).error == 'invalid_path')
    end
    assert(decode(action_invoke('{"action":"library-exporter.export","path":"library.csv","filename":"../x"}')).error == 'invalid_path')
    assert(decode(job_run('{"filename":null}')).error == 'invalid_path')
    assert(decode(job_run('{"offset":1,"handle":"staged","filename":"CON"}')).error == 'invalid_path')
    assert(calls == 0)
end)

return passed
