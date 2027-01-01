library({})
local games = json_array()
for i = 1, 25 do games[i] = { id = i, name = 'Harbor', external_ids = { steam = tostring(i) } } end
local request = json_encode({ games = games, batch_id = 'b', generation = 2, fields = {'developers', 'description'}, roles = {'logo'} })
local url = 'https://api.steampowered.com/IStoreBrowseService/GetItems/v1/?input_json='
on(url, '{"response":{"store_items":[{"appid":25,"name":"Harbor","basic_info":{"short_description":"Short","developers":[{"name":"Faro"}]},"release":{"steam_release_date":1609459200}}]}}')
local reply = json_decode(metadata_resolve_batch(request))
same(#asked, 1)
assert(asked[1].url:find('appid%22%3A25', 1, true))
same(reply.results[1].status, 'skip')
local item = reply.results[25]
same(item.reason, 'needs_individual')
same(item.facts.description, nil)
same(item.facts.developers[1], 'Faro')
same(item.facts.release_date, '2021-01-01')
-- The number of a link may have another title; one that only the app remembers may not.
for _, case in ipairs({ { 'https://store.steampowered.com/app/25', 'ok' }, { 'https://faro.test/25', 'skip' } }) do
    local asks = { games = { { id = 1, name = 'Mar', external_ids = { steam = '25' }, links = json_array({ { url = case[1] } }) } },
        batch_id = 'b', generation = 2, fields = json_array({ 'developers' }), roles = json_array() }
    same(json_decode(metadata_resolve_batch(json_encode(asks))).results[1].status, case[2], case[1])
end
same(item.pictures.logo, 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/25/logo.png')
library({})
on(url, '', 429, { retry_after_ms = 9000 })
same(json_decode(metadata_resolve_batch(request)).retry_after_s, 9)
