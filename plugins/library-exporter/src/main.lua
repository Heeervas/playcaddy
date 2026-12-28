caddy.service('Library Exporter')

local KIND = 'Exportar la biblioteca'

-- Each button writes one file with one fixed name.
local FORMATS = {['library-exporter.export'] = 'csv', ['library-exporter.markdown'] = 'md', ['library-exporter.json'] = 'json'}
local HEADERS = {
    csv = 'Id,Nombre,Tienda,Instalado,Segundos jugados\r\n',
    md = '| Id | Nombre | Tienda | Instalado | Segundos jugados |\n| --- | --- | --- | --- | --- |\n',
    json = '['
}
local STORES = {['steam-library'] = 'Steam', ['epic-library'] = 'Epic', ['gog-library'] = 'GOG', ['ea-library'] = 'EA',
    ['ubisoft-library'] = 'Ubisoft', ['battlenet-library'] = 'Battle.net', ['xbox-library'] = 'Xbox',
    ['xbox-cloud'] = 'Xbox Cloud', ['playstation-library'] = 'PlayStation', amazon = 'Amazon', oculus = 'Oculus'}

-- Games of one job: about a third of its 10 million steps, so his 3,423 games take five jobs.
local PAGE = 700
local FIELDS = {'name', 'primary_source', 'is_installed', 'effective_playtime_s'}

local CONTROLS = '[%z\1-\9\11\12\14-\31\127]'

local function csv(text)
    -- Quoting alone does not stop spreadsheets from executing formulas.
    while text:sub(1, 3) == '\239\187\191' do text = text:sub(4) end
    text = text:gsub(CONTROLS, ' ')
    if text:find('^[%s%c]*[=+@%-\r]') then text = "'" .. text end
    return '"' .. text:gsub('"', '""') .. '"'
end

local function markdown(text)
    text = text:gsub(CONTROLS, ' '):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;')
    return (text:gsub('([\\|%[%]_*`~])', '\\%1'):gsub('[\r\n]+', ' '))
end

local function row(game, format)
    local name, store = game.name or '', STORES[game.primary_source] or game.primary_source or ''
    local installed, seconds = game.is_installed == true, game.effective_playtime_s or 0
    if format == 'json' then
        return caddy.encode({id = game.id, name = name, source = store, installed = installed, playtime_s = seconds})
    end
    local escape = format == 'csv' and csv or markdown
    local fields = {game.id, escape(name), escape(store), installed and 'Sí' or 'No', seconds}
    if format == 'csv' then return table.concat(fields, ',') .. '\r\n' end
    return '| ' .. table.concat(fields, ' | ') .. ' |\n'
end

-- `at` is where the export goes: {run, format, after, count, handle}. Hidden games and copies are exported too.
-- Only the app has the unfinished file; the next job carries the handle the app gave for it.
local function export_page(at, request)
    local games, after, total = caddy.page({after_id = at.after, limit = PAGE, fields = FIELDS, include_hidden = true})
    local parts = {}
    if at.count == 0 then parts[1] = HEADERS[at.format] end
    for i, game in ipairs(games) do
        if at.format == 'json' and at.count + i > 1 then parts[#parts + 1] = ',' end
        parts[#parts + 1] = row(game, at.format)
    end
    if at.format == 'json' and not after then parts[#parts + 1] = ']' end

    local path, count = 'library.' .. at.format, at.count + #games
    local written, why = caddy.write('fs.write', {scope = 'exports', path = path, atomic = true, content = table.concat(parts),
        handle = at.handle, row_offset = at.count, final = not after})
    if not written or after and type(written.handle) ~= 'string' then
        caddy.stop('No se pudo escribir el archivo con tu biblioteca', why)
    end
    if after then
        caddy.call('jobs.progress', {job_id = request.job_id, current = count, total = total, status = 'Exportando tu biblioteca'})
        local queued, refusal = caddy.write('jobs.enqueue', {kind = KIND,
            payload = {run = at.run, format = at.format, after = after, count = count, handle = written.handle}})
        if not queued then caddy.stop('La exportación se quedó a medias, vuelve a intentarlo', refusal) end
        return {ok = true, count = count}
    end
    -- The file is already there: not being able to note it down is not a failure.
    caddy.write('kv.set', {key = 'last_export', value = {path = path, count = count, at = request.generated_at}})
    return {ok = true, count = count, path = path}
end

function library_sync() return '{"ok":true}' end -- Nothing to do when a store is brought up to date.
function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local format = FORMATS[request.action_id] or caddy.stop('Library Exporter no conoce esa acción')
        return export_page({run = tostring(request.request_id), format = format, after = 0, count = 0}, request)
    end)
end
function job_run(raw)
    return caddy.answer(raw, function(request) return export_page(request.payload, request) end)
end

local function again() return caddy.button('library-exporter.export', 'Exportar toda la biblioteca a CSV') end

local function settings()
    local last = caddy.load('last_export')
    if not last then return 'metadata-rows', {rows = {{label = 'Última exportación', value = 'Nunca'}}}, again() end
    return 'metadata-rows', {rows = {
        {label = 'Última exportación', value = caddy.day(last.at) or 'Sin fecha'},
        {label = 'Archivo', value = last.path},
        {label = 'Juegos exportados', value = caddy.thousands(last.count)},
    }}, again()
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.library-exporter'] = settings,
    })
end
