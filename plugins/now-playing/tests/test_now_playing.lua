-- Now Playing, against a stand-in for the app: tests/plugins/app.lua.
test('it says that it cannot work yet, and only there', function()
    library({ id = 7, name = 'Faro' })
    assert(view('settings.now-playing').payload.text:find('^Todavía no hace nada'))
    same(view('details.details'), nil)
end)

finish_tests()
