library({})
local games = json_array()
for i = 1, 11 do games[i] = { id = i, name = 'Harbor ' .. i } end
games[1].release_date = '1999'
games[1].links = { { url = 'https://www.pcgamingwiki.com/wiki/Harbor_1' } }
games[2].name, games[2].release_date = 'Harbor 1', '1999'
local text = '{{Infobox game\n{{Infobox game/row/date|Windows|April 8, 2021}}\n{{Infobox game/row/developer|Faro}}\n|hdr = true\n|ultrawidescreen = true\n|120 fps = true\n|steam cloud = true\n|gog galaxy = true\n}}'
on('https://www.pcgamingwiki.com/w/api.php?format=json&action=query&prop=revisions', json_encode({ query = { pages = {
    ['7'] = { title = 'Harbor 1', revisions = { { slots = { main = { ['*'] = text } } } } },
} } }))
local reply = json_decode(metadata_resolve_batch(json_encode({ games = games, batch_id = 'b', generation = 1, fields = {'developers', 'features'}, roles = json_array() })))
same(#asked, 2)
same(asked[1].pace_ms, 2000)
assert(asked[1].url:find('Harbor%2010', 1, true) and not asked[1].url:find('Harbor%2011', 1, true))
same(reply.results[1].status, 'ok', 'saved page identifies the release')
same(reply.results[2].reason, 'no_match', 'title alone still requires a close date')
same(reply.results[1].facts.developers[1], 'Faro')
same(reply.results[1].facts.more_features[1], 'HDR')
same(reply.results[1].external_ids.pcgw_page, 'Harbor 1')
same(reply.results[11].reason, 'needs_individual')

-- Batch resolution cannot write a page to the plugin cache.
library({ id = 1, features = reply.results[1].facts.more_features })
same(view('game.badges').payload.badges, json_array({ { label = 'HDR' }, { label = 'Ultrapanorámico' },
    { label = '120 FPS' }, { label = 'Guarda en la nube' } }))
