library({})
local games = json_array()
for i = 1, 11 do games[i] = { id = i, name = 'Harbor ' .. i } end
local text = '{{Infobox game\n{{Infobox game/row/developer|Faro}}\n|hdr = true\n}}'
on('https://www.pcgamingwiki.com/w/api.php?format=json&action=query&prop=revisions', json_encode({ query = { pages = {
    ['7'] = { title = 'Harbor 1', revisions = { { slots = { main = { ['*'] = text } } } } },
} } }))
local reply = json_decode(metadata_resolve_batch(json_encode({ games = games, batch_id = 'b', generation = 1, fields = {'developers'}, roles = json_array() })))
same(#asked, 2)
same(asked[1].pace_ms, 2000)
assert(asked[1].url:find('Harbor%2010', 1, true) and not asked[1].url:find('Harbor%2011', 1, true))
same(reply.results[1].facts.developers[1], 'Faro')
same(reply.results[1].facts.more_features[1], 'HDR')
same(reply.results[1].external_ids.pcgw_page, 'Harbor 1')
same(reply.results[11].reason, 'needs_individual')
