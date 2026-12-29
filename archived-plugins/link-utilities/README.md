# Link Utilities

`link-utilities.tidy`, in the menu of a game only when it would change something, puts its links in order:

- repairs the ones that do not open: spaces inside the address, or Steam's own `steam://openurl/` in front of it;
- takes away what is added to follow him (`utm_…`, `fbclid`, `gclid`);
- leaves one of two links to the same page, the first;
- uses `https` on the sites that are known to have it;
- adds the page of his own copy in Steam if it is not there.

Names and order stay. If a game has a link that the plugin does not understand, it changes none, so that none is lost. Links that he
wrote by hand stay as they are. Nothing is opened or looked up on the web.

## Limits
One game at a time.

## Tests
`scripts/test.sh --plugins` runs `tests/`, with `tests/plugins/app.lua` as a stand-in for the app. What is common to the plugins is in
the kit: `docs/contracts/plugin-v1.md`, section 5.
