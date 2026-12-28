local staged, files

-- An unfinished file waits under a handle until its last part.
METHODS['fs.write'] = function(p)
    assert(p.scope == 'exports' and p.atomic and #p.idempotency_key > 0)
    assert((p.handle == nil) == (p.row_offset == 0) and (p.handle == nil or p.handle == 'staged-1'))
    staged = (p.handle and staged or '') .. p.content
    if p.final then
        files[p.path] = staged
    end
    return { ok = true, handle = 'staged-1' }
end

local function shelve(rows)
    games(rows, 2)
    staged, files = '', {}
end

local function export(kind)
    local first = press('library-exporter.' .. (kind or 'export'))
    return queue[1] and run_queue() or first
end

local SHELF = { { id = 1, name = 'One', primary_source = 'epic-library', is_installed = true, effective_playtime_s = 90 },
    { id = 4, name = 'Two', is_installed = false }, { id = 9, name = 'Three', primary_source = 'gog-library', is_hidden = true } }

test('the button exports the whole library, not only the game he is on', function()
    shelve(SHELF)
    same(press('library-exporter.export').ok, true)
    same({ next(files) == nil, #queue }, { true, 1 })
    same(run_queue().count, 3)
    same(files['library.csv'], 'Id,Nombre,Tienda,Instalado,Segundos jugados\r\n1,"One","Epic",Sí,90\r\n'
        .. '4,"Two","",No,0\r\n9,"Three","GOG",No,0\r\n')
    local rows = view('settings.library-exporter').payload.rows
    same({ rows[1].value, rows[2].value, rows[3].value }, { '28/12/2026', 'library.csv', '3' })
end)

test('Markdown and JSON are whole documents too', function()
    shelve(SHELF)
    export('markdown')
    same(select(2, files['library.md']:gsub('\n', '')), 5)
    export('json')
    local rows = json_decode(files['library.json'])
    same({ #rows, rows[1].source, rows[3].name }, { 3, 'Epic', 'Three' })
    shelve({})
    export('json')
    same(files['library.json'], '[]')
end)

test('a title cannot become a formula, a line or a column', function()
    for name, cell in pairs({ ['=x,"y"\r\nz'] = '"\'=x,""y""\r\nz"', [' +cmd'] = '"\' +cmd"', ['-2'] = '"\'-2"', ['\rSUM(A1)'] = '"\'\rSUM(A1)"',
        ['\239\187\191\239\187\191=1+1'] = '"\'=1+1"' }) do
        shelve({ { id = 1, name = name } })
        export()
        assert(files['library.csv']:find('1,' .. cell .. ',"",No,0', 1, true), cell)
    end
    for name, cell in pairs({ ['a|b\n<c>[x]'] = 'a\\|b &lt;c&gt;\\[x\\]', ['A\0\t\11\31\127B'] = 'A     B' }) do
        shelve({ { id = 1, name = name } })
        export('markdown')
        assert(files['library.md']:find('| 1 | ' .. cell .. ' |', 1, true), cell)
    end
end)

test('a failure is said in plain words and leaves the last file as it was', function()
    for method, sentence in pairs({ ['games.query'] = 'no se ha podido leer tu biblioteca', ['fs.write'] = 'No se pudo escribir el archivo con tu biblioteca',
        ['jobs.enqueue'] = 'La exportación se quedó a medias, vuelve a intentarlo' }) do
        shelve(SHELF)
        files['library.csv'], refused[method] = 'before', 'failed'
        fails(export(), sentence)
        same(files['library.csv'], 'before')
    end
    fails(press('other'), 'Library Exporter no conoce esa acción')
    shelve({ SHELF[1] })
    refused['kv.set'] = 'failed'
    same(export().ok, true, 'the file is there')
end)

test('one button, and nothing to say before the first export', function()
    shelve(SHELF)
    same(view('settings.library-exporter').more[1].payload.actions, { { id = 'library-exporter.export', label = 'Exportar toda la biblioteca a CSV' } })
    same(view('settings.library-exporter').payload.rows[1].value, 'Nunca')
    same(library_sync('{}'), '{"ok":true}')
end)

finish_tests()
