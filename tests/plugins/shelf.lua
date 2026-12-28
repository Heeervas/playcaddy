-- More of the stand-in, for the plugins that go through his whole library: many games, given a page at a time, and
-- the jobs that a plugin queues. Read after app.lua, before the plugin's own test.
local shelf, queue, page_size, calls, cut

-- His library has these games. The app may end a page before the `limit` it was asked for; `size` is where.
local function games(rows, size)
    library(rows[1] or {})
    shelf, queue, page_size, calls, cut = rows, {}, size or 1000, 0, nil
end

-- The next presses and views are about this one.
local function about(id)
    for _, game in ipairs(shelf) do
        if game.id == id then
            row = game
        end
    end
end

local one_game = METHODS['games.query']
METHODS['games.query'] = function(p)
    if not shelf then
        return one_game(p)
    end
    local wanted, rows, more = nil, json_array(), false
    if p.game_ids or p.game_id then
        wanted = {}
        for _, id in ipairs(p.game_ids or { p.game_id }) do
            wanted[id] = true
        end
    end
    for _, game in ipairs(shelf) do
        local seen = (p.include_hidden or not game.is_hidden) and not (p.hide_secondary_duplicates and game.is_secondary)
        if seen and (wanted and wanted[game.id] or not wanted and game.id > (p.after_id or 0)) then
            more = #rows == math.min(p.limit or 1000, page_size)
            if more then
                break
            end
            local found = { id = game.id }
            for _, name in ipairs(p.fields or {}) do
                found[name] = game[name]
            end
            rows[#rows + 1] = p.fields and found or game
        end
    end
    return { games = rows, has_more = more, total = #shelf }
end

-- The same key again is the same job.
METHODS['jobs.enqueue'] = function(p)
    assert(p.kind ~= '' and not p.kind:find('^library%.sync') and not p.kind:find('^action%.invoke'), 'a job needs a kind of its own')
    for _, waiting in ipairs(queue) do
        if waiting.key == p.idempotency_key then
            return { ok = true, accepted = true, queued = true, job_id = 8 }
        end
    end
    queue[#queue + 1] = { key = p.idempotency_key, kind = p.kind, payload = p.payload }
    return { ok = true, accepted = true, queued = true, job_id = 8 }
end

-- With `cut`, the app closes at that call: nothing is answered from there on.
local answered = app_host_call
function app_host_call(method, params)
    calls = (calls or 0) + 1
    if cut and calls >= cut then
        error('failed', 0)
    end
    return answered(method, params)
end

local function run_job(waiting)
    return json_decode(job_run(json_encode({
        job_id = 8, request_id = 'job-8', kind = waiting.kind, now_s = clock, generated_at = '2026-12-28T10:00:00Z', payload = waiting.payload,
    })))
end

-- Does everything that is queued, one after another. Gives the last answer and how many there were.
local function run_queue()
    local last, count = nil, 0
    while queue[1] do
        last, count = run_job(table.remove(queue, 1)), count + 1
    end
    return last, count
end

-- `action` and everything it queues, cut at every call to the app in turn, as when the app closes: that job is then
-- done again. `shown` gives as text what he sees, which must always be one of the two results, whole. `own` has the
-- keys that the plugin keeps outside its chain. `every`, for work with very many calls, cuts only at one of so many.
local function cut_everywhere(action, shown, change, own, every)
    press(action)
    run_queue()
    local before, first = shown(), {}
    for name, value in pairs(kv) do
        first[name] = value
    end
    change()
    press(action)
    calls = 0
    run_queue()
    local after, total = shown(), calls
    assert(before ~= after and total > 5, 'nothing to cut')
    for at = 1, total, every or 1 do
        kv, queue = {}, {}
        for name, value in pairs(first) do
            kv[name] = value
        end
        press(action)
        calls, cut = 0, at
        while queue[1] do
            local answer = run_job(queue[1])
            if not cut or calls < cut then
                assert(answer.ok and not answer.superseded, 'failed after the cut at ' .. at)
                table.remove(queue, 1)
            end
            if cut and calls >= cut then
                cut = nil
            end
            -- He looks between two jobs; the cut is for the jobs.
            local made, at_call = calls, cut
            cut = nil
            local now = shown()
            calls, cut = made, at_call
            assert(now == before or now == after, 'half a result at ' .. at)
        end
        cut = nil
        same(shown(), after, 'after the cut at ' .. at)
        for name in pairs(kv) do
            assert(name == 'live' or name:find(kv.live.run .. '/', 1, true) == 1 or own and own[name], name .. ' left by the cut at ' .. at)
        end
    end
end
