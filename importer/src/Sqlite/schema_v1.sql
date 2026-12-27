-- PlayCaddy SQLite schema v1.
-- Timestamps are ISO-8601 UTC text. `origin` says who owns a row: a rerun of the importer only
-- replaces child rows it created itself.

CREATE TABLE games (
    id                   INTEGER PRIMARY KEY,
    legacy_guid          TEXT UNIQUE,
    name                 TEXT NOT NULL,
    sorting_name         TEXT,
    description          TEXT,
    notes                TEXT,
    install_directory    TEXT,
    is_installed         INTEGER NOT NULL DEFAULT 0,
    is_hidden            INTEGER NOT NULL DEFAULT 0,
    is_favorite          INTEGER NOT NULL DEFAULT 0,
    -- Lifetime baseline from Playnite. It already covers imported sessions: never add them to it.
    imported_playtime_s  INTEGER NOT NULL DEFAULT 0,
    imported_play_count  INTEGER NOT NULL DEFAULT 0,
    last_activity        TEXT,
    added                TEXT,
    modified             TEXT,
    release_date         TEXT, -- yyyy, yyyy-MM or yyyy-MM-dd
    user_score           INTEGER,
    critic_score         INTEGER,
    community_score      INTEGER,
    install_size         INTEGER,
    roms_json            TEXT,
    links_json           TEXT
);

-- Title search (rowid = games.id). Rebuilt from games by every import.
CREATE VIRTUAL TABLE IF NOT EXISTS game_fts USING fts5(title, sort_title);

CREATE TABLE game_sources (
    game_id        INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    plugin_id      TEXT NOT NULL,
    store_game_id  TEXT NOT NULL,
    origin         TEXT NOT NULL,
    PRIMARY KEY (game_id, plugin_id, store_game_id)
);
CREATE INDEX game_sources_by_store ON game_sources(plugin_id, store_game_id);

CREATE TABLE game_actions (
    game_id         INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    origin          TEXT NOT NULL,
    ordinal         INTEGER NOT NULL,
    name            TEXT,
    type            TEXT,
    path            TEXT,
    arguments       TEXT,
    working_dir     TEXT,
    is_play_action  INTEGER NOT NULL DEFAULT 0,
    raw_json        TEXT NOT NULL,
    PRIMARY KEY (game_id, origin, ordinal)
);

CREATE TABLE terms (
    id           INTEGER PRIMARY KEY,
    kind         TEXT NOT NULL,
    legacy_guid  TEXT,
    name         TEXT NOT NULL,
    raw_json     TEXT,
    UNIQUE (kind, legacy_guid)
);

CREATE TABLE game_terms (
    game_id  INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    term_id  INTEGER NOT NULL REFERENCES terms(id) ON DELETE CASCADE,
    role     TEXT NOT NULL, -- equals the term kind, except developer/publisher for companies
    ordinal  INTEGER NOT NULL,
    origin   TEXT NOT NULL,
    PRIMARY KEY (game_id, term_id, role)
);
CREATE INDEX game_terms_by_term ON game_terms(term_id, role);

CREATE TABLE collections (
    id            INTEGER PRIMARY KEY,
    kind          TEXT NOT NULL, -- playlist, listicle, filter_preset
    external_key  TEXT,
    name          TEXT NOT NULL,
    rules_json    TEXT,
    origin        TEXT NOT NULL,
    UNIQUE (kind, external_key)
);

CREATE TABLE collection_items (
    collection_id  INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
    ordinal        INTEGER NOT NULL,
    game_id        INTEGER REFERENCES games(id) ON DELETE SET NULL,
    legacy_guid    TEXT,
    PRIMARY KEY (collection_id, ordinal)
);
CREATE INDEX collection_items_by_game ON collection_items(game_id);

CREATE TABLE media (
    id          INTEGER PRIMARY KEY,
    game_id     INTEGER REFERENCES games(id) ON DELETE CASCADE,
    owner_guid  TEXT NOT NULL,
    role        TEXT NOT NULL,
    storage     TEXT NOT NULL CHECK (storage IN ('file', 'remote', 'external')),
    location    TEXT NOT NULL,
    byte_size   INTEGER,
    origin      TEXT NOT NULL,
    UNIQUE (owner_guid, role, location)
);
CREATE INDEX media_by_game ON media(game_id, role);

CREATE TABLE sessions (
    id            INTEGER PRIMARY KEY,
    game_id       INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    external_key  TEXT UNIQUE,
    started_at    TEXT NOT NULL,
    duration_s    INTEGER NOT NULL,
    origin        TEXT NOT NULL
);
CREATE INDEX sessions_by_game ON sessions(game_id, started_at);

CREATE TABLE playtime_adjustments (
    id          INTEGER PRIMARY KEY,
    game_id     INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    delta_s     INTEGER NOT NULL,
    reason      TEXT,
    created_at  TEXT NOT NULL
);

CREATE TABLE achievements (
    game_id          INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    provider         TEXT NOT NULL,
    achievement_key  TEXT NOT NULL,
    name             TEXT NOT NULL,
    description      TEXT,
    unlocked_icon    TEXT,
    locked_icon      TEXT,
    is_unlocked      INTEGER NOT NULL DEFAULT 0,
    unlocked_at      TEXT, -- null while unlocked means the date is unknown
    is_hidden        INTEGER NOT NULL DEFAULT 0,
    rarity_percent   REAL,
    PRIMARY KEY (game_id, provider, achievement_key)
);

CREATE TABLE hltb (
    game_id          INTEGER PRIMARY KEY REFERENCES games(id) ON DELETE CASCADE,
    hltb_id          TEXT,
    url              TEXT,
    main_story_s     INTEGER,
    main_extra_s     INTEGER,
    completionist_s  INTEGER
);

CREATE TABLE duplicate_groups (
    id          INTEGER PRIMARY KEY,
    group_key   TEXT NOT NULL UNIQUE,
    created_at  TEXT NOT NULL
);

CREATE TABLE duplicate_members (
    group_id    INTEGER NOT NULL REFERENCES duplicate_groups(id) ON DELETE CASCADE,
    game_id     INTEGER NOT NULL REFERENCES games(id) ON DELETE CASCADE,
    is_primary  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (group_id, game_id)
);

CREATE TABLE jobs (
    id               INTEGER PRIMARY KEY,
    kind             TEXT NOT NULL,
    idempotency_key  TEXT UNIQUE,
    payload_json     TEXT NOT NULL,
    status           TEXT NOT NULL,
    attempts         INTEGER NOT NULL DEFAULT 0,
    run_after        TEXT,
    last_error       TEXT,
    created_at       TEXT NOT NULL,
    updated_at       TEXT NOT NULL
);
CREATE INDEX jobs_by_status ON jobs(status, run_after);

CREATE TABLE plugin_kv (
    plugin_id   TEXT NOT NULL,
    key         TEXT NOT NULL,
    value_json  TEXT NOT NULL,
    updated_at  TEXT NOT NULL,
    PRIMARY KEY (plugin_id, key)
);

-- One row per run; the only table that grows when the importer runs again.
CREATE TABLE import_runs (
    id           INTEGER PRIMARY KEY,
    started_at   TEXT NOT NULL,
    finished_at  TEXT,
    source_path  TEXT NOT NULL,
    mode         TEXT NOT NULL,
    status       TEXT NOT NULL -- written, then reconciled; a failed run is never published
);

-- Every source record with all of its fields, including those PlayCaddy does not map yet.
CREATE TABLE import_items (
    source_db    TEXT NOT NULL,
    legacy_id    TEXT NOT NULL,
    name         TEXT NOT NULL,
    raw_json     TEXT NOT NULL,
    last_run_id  INTEGER NOT NULL REFERENCES import_runs(id),
    PRIMARY KEY (source_db, legacy_id)
);

CREATE TABLE settings (
    key         TEXT PRIMARY KEY,
    value_json  TEXT NOT NULL
);
