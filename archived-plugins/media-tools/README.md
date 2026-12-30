# Media tools

Finds the games of the library that lack a cover, a background, a logo, an icon or any video.

- **Revisar las imágenes** counts them, 500 games a job. Hidden games do not count.
- **Mostrarlos en el filtro «Lista»** makes one list for each of the five and keeps them up to date with each review. They are in
  the filters of the library, under "Lista", so "Sin portada" goes together with a store or a genre. A list with nothing left goes
  away, and all of them do when he turns this off.

It changes no picture: what is missing can be brought with SteamGridDB, Steam Trailers or the metadata plugins, or put by hand in
the editor of the game (F3).

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` and `shelf.lua` as a stand-in for the app. What is common
to the plugins is in the kit: `docs/contracts/plugin-v1.md`, section 5.
