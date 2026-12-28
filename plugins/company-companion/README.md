# Company Companion

Offline. On the page of a game it lists others of the same developer or publisher, with what he has of that
company: how many games, installed, finished, hours and average of his own scores.
**Volver a repasar los estudios y editoras** (`company-companion.refresh`) goes over the library again.

A game counts once for each company **and role**: publishing a title is not a development credit. Names
compare without ASCII case and repeated spaces. Hidden and secondary games are left out. Each company keeps
its first six games by id; a game appears once, under the first company it shares.

## How it works

About ten jobs for 2,600 games:

1. **Read.** 500 games per job through `games.query`. What a page adds to each company goes to
   `part:<page>:<bucket>`; a company always falls in the same one of 32 buckets.
2. **Merge.** Eight buckets per job become `companies:<bucket>`. A part that cannot be read stops the work.
   The last job shows the new result and deletes the parts.

The page of a game reads only the buckets of its companies. What it shows stays whole until the new result is complete.
See the block `chain` in the source.

## Tests

Evaluate `src/main.lua` and `tests/test_company_companion.lua` as one Lua 5.1 chunk:

```sh
cat src/main.lua tests/test_company_companion.lua | lua5.1 -
```

MIT; see [LICENSE](LICENSE).
