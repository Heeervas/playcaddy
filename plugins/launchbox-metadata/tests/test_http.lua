-- Run separately after src/main.lua under the host's per-call limits.
local prefix = '{"status_code":200,"body":['
local reply = http_reply(prefix .. string.rep('120,', 8189) .. '0,37,255]}')
assert(reply.status_code == 200 and reply.body == string.rep('x', 8189) .. string.char(0, 37, 255))
local empty = http_reply(prefix .. ']}')
assert(empty.status_code == 200 and empty.body == '')
for _, bytes in ipairs({',1', '1,', '1,,2', '01', '256'}) do
    assert(not pcall(http_reply, prefix .. bytes .. ']}'))
end
return 1
