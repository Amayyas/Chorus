# 0008. Persist conversations through a pluggable store, starting with JSON Lines files

- **Status:** Accepted
- **Date:** 2026-12-07
- **Issues:** #18

## Context

A `Chorus::Context` keeps its history in an Array in the Ruby process's
memory. When the process restarts, every conversation is lost. A
multi-process server, such as Puma with several workers, has one copy of
each conversation per worker, and none of them share. The Sinatra example
(#35) names this as its main limitation.

ADR 0005 already defines the unit of history: an exchange, meaning a user
message and its reply, is recorded in one step, and readers only ever see
whole exchanges. Storage has to keep that guarantee, across processes as
well as threads.

## Decision

- **A store interface.** A store is any object with two methods:
  - `load(conversation_id)` returns the saved messages, oldest first, as
    Hashes (`role`, `content`, `agent`, `timestamp`), or `[]` for an
    unknown id.
  - `append(conversation_id, messages)` saves one or more messages
    together. It is atomic: after a crash, either all of them were saved
    or none were.
- **`Context` saves through it.** `Context.new(store:, conversation_id:)`
  loads the history **once, when the context is created**, then writes
  every new message through the store as it is recorded:
  - `record_turn` appends both messages of an exchange in a single
    `append`.
  - The write happens inside the context's lock, and **before** the
    in-memory history changes. If the store raises, nothing is recorded
    anywhere, and the error reaches the caller, as with any failed turn
    since #55.
  - With no store, which stays the default, nothing changes.
- **First backend: `Chorus::Stores::FileStore`.** It writes JSON Lines
  files, one file per conversation (`<directory>/<id>.jsonl`):
  - Each `append` writes one line, `{"messages": [...]}`, in a single
    write, holding an exclusive `flock`. Threads and processes on the same
    disk can't interleave their writes, and an exchange is never split.
  - `load` reads under a shared lock. It ignores a final line with no
    newline, which is only possible after a crash mid-write.
  - Conversation ids are limited to letters, digits, `_` and `-` (1–128
    characters), so an id can't point outside the directory.
  - `delete(conversation_id)` removes a conversation.
  - It needs no dependency.
- **Turning it on.** Set `Chorus.configure { |c| c.store = FileStore.new(dir) }`
  once (default `nil`), then call `Orchestrator.new(conversation_id: id)`.
  `Context.new(store:, conversation_id:)` also works directly. Passing a
  `conversation_id:` with no store configured raises `ArgumentError`, as
  does passing both `context:` and `conversation_id:`.
- **Multi-process servers.** Because the history is read once, an app
  builds an `Orchestrator` for each request (cheap: one file read), so
  every request sees what every worker has saved. The Sinatra example
  switches to this and drops its in-memory registry.

## Alternatives considered

- **SQLite (or Redis) first.** These give transactions and queries, but
  need a native or networked dependency and more test setup. The store
  interface is small enough that they can be added later as separate
  backends, without changing `Context`.
- **Read the store before every message.** A long-lived `Orchestrator`
  would then also see exchanges saved by other processes. But every message
  would re-read the whole conversation, and the same freshness comes from
  building an orchestrator per request. Worth revisiting if a store with
  cheap incremental reads (SQL, Redis) arrives.
- **Save in batches, or on a `save` call.** Fewer writes, but an exchange
  could be answered and then lost in a crash, and callers would have to
  remember to save. One small append per exchange is cheap.
- **A single file for all conversations.** Fewer files, but loading one
  conversation would mean scanning everyone's, and deleting one would mean
  rewriting the file.
- **Configure the store only explicitly** (`Context.new(store:)` passed to
  `Orchestrator.new(context:)`). This avoids a new global setting, but
  every request handler then wires the store by hand. `config.store` follows
  #7's pattern for app-wide settings.

## Consequences

- Conversations survive restarts and are shared by every process that
  reads the same directory. This removes the Sinatra example's main caveat
  and gives a future Memory agent (#10) a history to draw on.
- Each recorded exchange costs one small file write, inside the context's
  lock. That is negligible next to the API call that produced it.
- **A store error now fails `handle`** after the agent has answered: the
  answer is lost, and nothing is recorded. This matches #55's rule that a
  turn is recorded whole or not at all.
- A long-lived `Orchestrator` doesn't see exchanges other processes save
  after it was created. This is documented: build one per request.
- `FileStore` needs a disk shared by every process that serves a
  conversation, so it doesn't fit servers spread over several machines.
  That is the case for a networked backend later.
- Files grow without limit, and nothing ever compacts them. The context
  slice stays bounded (ADR 0003), but `load` reads every line.
  Long-running apps may need a retention policy. `delete` is the building
  block for one.
- New public API: the store interface, `Chorus::Stores::FileStore`,
  `config.store`, `Context.new(store:, conversation_id:)` with a
  `conversation_id` reader, and `Orchestrator.new(conversation_id:)`.
