# 0017. Save conversations in a database through ActiveRecord, one row per exchange

- **Status:** Accepted
- **Date:** 2026-12-09
- **Issues:** #103

## Context

[ADR 0008](0008-persist-conversations-through-a-store.md) made
storage pluggable. A store is any object with `load` and `append`, plus the
optional `load_summaries` and `append_summary`
([ADR 0014](0014-summarize-long-conversations-in-layers.md)) and `delete`.
`Chorus::Stores::FileStore` is still the only store. It needs a disk that
every process serving a conversation can reach, so it doesn't fit an app
spread over several machines. ADR 0008 named that as the case for a
networked backend.

Most Ruby web apps already keep their state in a database through
ActiveRecord, and the Rails notes in `examples/sinatra/README.md` point
them at a shared directory for `FileStore` for want of anything else.

Any backend has to keep the guarantee
[ADR 0005](0005-record-each-exchange-atomically.md) and ADR 0008 set: an
exchange (a message and its reply) is saved whole or not at all, and
readers never see half of one, even with several writers at once.
Messages load in the order they were saved.

## Decision

- **A new store, `Chorus::Stores::ActiveRecordStore`,** in
  `lib/chorus/stores/active_record_store.rb`.
  - It answers the whole store interface: `load`, `append`,
    `load_summaries`, `append_summary` and `delete`, with the same Hashes
    as `FileStore`. `Context` doesn't change.
  - It ships in the gem but is opt-in: `require "chorus"` doesn't load it.
    An app loads it with `require "chorus/stores/active_record_store"`.
  - ActiveRecord isn't a dependency of the gem, since an app that uses
    this store already has it. Loading the file without ActiveRecord 7.1
    or later raises a `LoadError` that says so.
- **Two tables, one row per saved item:**

  | Table | Columns | Index |
  | --- | --- | --- |
  | `chorus_exchanges` | `id`, `conversation_id` (string, 255), `messages` (text), `created_at` | `conversation_id, id` |
  | `chorus_summaries` | `id`, `conversation_id` (string, 255), `summary` (text), `created_at` | `conversation_id, id` |

  - Every column is `NOT NULL`.
  - `messages` holds the JSON array `append` was given, and `summary` the
    JSON object `append_summary` was given. They're `text` rather than
    `json` or `jsonb`, so the same migration works on SQLite, MySQL and
    PostgreSQL. Chorus never queries inside them.
  - `created_at` isn't used by Chorus. It's there so an app can delete old
    conversations.
- **The guarantees:**
  - `append` inserts one row, so an exchange is saved whole or not at all
    without a transaction or a lock. Writers on any number of machines
    can't interleave their messages.
  - `load` reads the conversation's rows in `id` order and joins their
    messages. Two exchanges saved at the same moment come back in the
    order of their ids, each one whole, as with `FileStore`'s lock order.
  - `delete` removes a conversation's exchanges and summaries in one
    transaction.
  - When the caller is inside a transaction, the insert joins it, and a
    rollback removes the exchange. Chorus's in-memory history isn't rolled
    back, so the README tells apps not to wrap `handle` in a transaction.
- **Conversation ids** are any non-empty String of up to 255 characters,
  since no file path is built from them. Anything else raises
  `ArgumentError`.
- **Which database:** `ActiveRecordStore.new(base: ActiveRecord::Base)`.
  - `base` is the abstract class whose database the tables are in, such as
    a class with `connects_to` in an app with several databases.
  - The store defines its two model classes on `base`. They're private,
    not public API.
- **Connections:** every call runs in `base.connection_pool.with_connection`.
  A thread that already holds a connection keeps using it. A thread Chorus
  started, such as a plan step
  ([ADR 0016](0016-run-independent-plan-steps-in-parallel.md)), gives its
  connection back when the call returns, so Chorus never holds one from
  the pool.
- **Creating the tables:**
  - The README shows a migration to copy into the app.
  - `ActiveRecordStore.create_tables(base: ActiveRecord::Base)` creates the
    same tables in `base`'s database, unless they exist, for apps without
    migrations and for the specs.
  - A spec runs the README's migration and checks that it creates the
    same columns and indexes as `create_tables`.
  - A later change to the tables comes with a new migration in the README
    and the CHANGELOG. The first migration stays as it is.
- **Testing:**
  - `activerecord` and `sqlite3` are added to the `Gemfile`, for
    development only.
  - The specs run against a SQLite file in a temporary directory, and
    include concurrent appends from several threads.
  - Shared examples pin the store contract, and run against both
    `FileStore` and `ActiveRecordStore`.
  - A spec checks that `require "chorus"` doesn't load ActiveRecord.
- **Docs:** the README's "Saving conversations" section shows the store
  and its migration. The Rails notes in `examples/sinatra/README.md`
  recommend it for apps on more than one machine.

## Alternatives considered

- **One row per message**, with `role`, `content`, `agent` and `timestamp`
  as columns. That would make messages easy to query in SQL. But the ids
  of two transactions running at once can interleave, so an exchange's
  messages could end up split around another's. Keeping them together
  needs a lock per conversation and a `position` column. Worth revisiting
  if apps need to report on messages in SQL. Until then, the database's
  JSON functions can read the `messages` column.
- **`json` or `jsonb` columns.** They're checked and queryable in
  PostgreSQL and MySQL, but SQLite has no such type, so the migration would
  differ by database.
- **Sequel**, which works without Rails, or **Redis**, where appending to a
  list is atomic. Fewer Chorus users are likely to have Sequel. Redis
  isn't the app's main database, and keeps data only when persistence is
  configured. Either could be added later as another store.
- **A separate gem** (`chorus-llm-activerecord`) with a real dependency on
  ActiveRecord. It would have cleaner dependencies, but a second gem to
  version, release and keep in step with this one.
- **A runtime dependency on ActiveRecord.** RubyGems has no optional
  dependencies, so every Chorus user would install ActiveRecord.
- **An example in `examples/` only.** Nothing to maintain as public API,
  but users would copy it into their app and miss fixes.
- **A Rails generator** (`rails generate chorus:install`). It's more
  convenient in Rails, but needs a Railtie and Rails-only code and specs
  in the gem.
- **Creating the tables on first use.** It's the easiest start, but it
  bypasses the app's migrations and needs schema rights at runtime.
- **Loading only the recent part of a conversation.** `Context` loads the
  whole history once (ADR 0008), so there's nothing to gain yet. Worth
  revisiting with ADR 0008's idea of reading the store before every
  message.

## Consequences

- An app on several machines can share conversations through the
  database it already has, with its backups and tooling.
- **New public API:**
  - `Chorus::Stores::ActiveRecordStore` with `base:`;
  - `ActiveRecordStore.create_tables` with `base:`;
  - the two tables. Apps create them with their own migrations, so
    changing the tables means a new migration for every app.
- **Development:** working on Chorus now needs `activerecord` and
  `sqlite3`, a native extension, so `bundle install` and CI take a little
  longer. The gem still has one runtime dependency, `anthropic`.
- **Databases tested:** CI runs SQLite only. The tables use only portable
  types, but PostgreSQL and MySQL aren't tested. If a bug shows up there,
  that's the case for a CI job with a database service.
- **ActiveRecord versions tested:** only the latest. 7.1 and later should
  work, since the store uses only long-standing ActiveRecord APIs.
- **JSON in text:** querying messages in SQL needs the database's JSON
  functions.
- As with `FileStore`, a store error fails the turn and records nothing,
  `load` reads every row of the conversation, and the tables grow until
  the app deletes conversations, with `delete` or by `created_at`.
