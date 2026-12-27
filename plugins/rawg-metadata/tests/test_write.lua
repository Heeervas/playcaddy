-- Capture wire bytes without charging the plugin for a second JSON parser.
local wire
function host_call(method, raw)
    assert(method == 'games.propose')
    wire = raw
    return '{"ok":true}'
end
local function proposal_key(description)
    assert(decode(propose(7, '42', {description = description}, {})).ok)
    return assert(wire:match('"idempotency_key":"([^"]+)"'))
end
local original = proposal_key('ab')
assert(original == proposal_key('ab') and original ~= proposal_key('ba'))
local key = proposal_key(string.rep('"', 8192))
assert(wire:find('"description":"' .. string.rep('\\"', 8192) .. '"', 1, true))
local prefix = provider .. ':games.propose:'
assert(key:sub(1, #prefix) == prefix)
local length, first, second = key:sub(#prefix + 1):match('^(%d+):(%x+):(%x+)$')
assert(tonumber(length) == #wire - #key - #',"idempotency_key":""')
assert(#first == 8 and #second == 8)
return 1
