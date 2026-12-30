library({})
keys.twitch = true
on('https://api.igdb.com/v4/games', '[{"id":22,"slug":"two","name":"Two","summary":"Second"},{"id":11,"slug":"one","name":"One","cover":{"image_id":"co11"}}]')
local request = '{"batch_id":"b","generation":1,"fields":["description"],"roles":["cover"],"games":[{"id":1,"name":"One","external_ids":{"igdb_slug":"one"}},{"id":2,"name":"Two","external_ids":{"igdb_id":"22"}},{"id":3,"name":"Unknown"}]}'
local result = json_decode(metadata_resolve_batch(request))
same(#asked, 1)
same(asked[1].pace_ms, 250)
assert(asked[1].body:find('slug = ("one") | id = (22)', 1, true))
same(result.results[1].external_ids.igdb, '11')
assert(result.results[1].pictures.cover:find('co11.jpg', 1, true))
same(result.results[2].facts.description, 'Second')
same(result.results[3].reason, 'needs_individual')
library({})
same(json_decode(metadata_resolve_batch(request)).ok, false)
same(#asked, 0)
keys.twitch = true
on('https://api.igdb.com/', '', 401)
same(json_decode(metadata_resolve_batch(request)).ok, false)
