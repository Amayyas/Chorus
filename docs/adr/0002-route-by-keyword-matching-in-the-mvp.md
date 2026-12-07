# 0002. Route messages by keyword matching in the MVP

- **Status:** Accepted
- **Date:** 2026-07-09 (recorded retroactively on 2026-12-07)
- **Issues:** #3, #15

## Context

Each incoming message has to go to exactly one agent (`:coder` or
`:research` in the MVP). The router runs on every message, before any
agent does, so whatever it costs is added to every call.

## Decision

`Chorus::Router#route` uses keyword matching: if the message contains any
word from `CODER_KEYWORDS`, it goes to `:coder`; otherwise to `:research`
(the default). Matching is on whole words, not substrings (fixed in #3:
"classical" no longer matches "class").

The router exposes a single public method, `route(message) -> Symbol`, so
it can be replaced without touching `Orchestrator`.

## Alternatives considered

- **LLM-based classifier.** Understands intent ("how does this function
  work?" vs. "how does the economy function?"), but adds a full API
  round-trip to every message and makes routing nondeterministic in tests.
  Not worth it before the slicing concept itself was proven. Tracked as
  #15.
- **Embedding similarity against agent descriptions.** Better than keywords
  for paraphrases, but needs an embeddings provider and a threshold to
  tune — more moving parts than an MVP needed.

## Consequences

- Routing is free, instant and deterministic, which keeps specs simple.
- Some messages will be misrouted, and #3 didn't change that: words like
  "function" are genuinely ambiguous, and whole-word matching can't
  resolve intent. That is an inherent limit of this approach, not a bug to
  keep patching with more keywords.
- Adding an agent means hand-curating its keyword list, which won't scale
  past a handful of agents. Both of these are the case for #15.
