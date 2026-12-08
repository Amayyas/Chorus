# 0014. Summarize long conversations in layers, saving finished summaries in the store

- **Status:** Accepted
- **Date:** 2026-12-08
- **Issues:** #19
- **Supersedes:** [ADR 0013](0013-keep-a-running-summary-written-by-a-model.md)

## Context

With `config.summaries = :llm` ([ADR 0013](0013-keep-a-running-summary-written-by-a-model.md)),
every slice opens with one running summary of the whole conversation.
Each update rewrites it from the summary so far and the new exchanges.
This has two costs on a long conversation:

- **Drift.** After 200 exchanges the summary has been rewritten about 200
  times. Anything said early survives only if every one of those rewrites
  kept it. The prompt also asks the model to shorten older points to make
  room, so early decisions fade first, whatever their weight.
- **Lost after a restart.** The summary lives only in memory. A `Context`
  loaded from a store rebuilds it from the last 30 exchanges, and
  everything older is gone for good.

#19 asks for layered summaries that keep recent detail and compress older
parts in stages, behind an interface that can change without touching
`Context`.

## Decision

- **`:llm` becomes layered.** `config.summaries = :llm` keeps its name and
  stays opt-in; `:subjects` stays the default and is unchanged. These
  parts of ADR 0013 still hold:
  - the `[Conversation so far]` message and who receives it;
  - Claude Haiku 5.5 at low effort, with no fallbacks, 1 retry and a
    30-second timeout;
  - updating only when a slice is built and new exchanges were recorded;
  - falling back to subject lines when a summary call fails;
  - the locking.
- **Blocks.**
  - The conversation is summarized in blocks of consecutive exchanges.
  - The newest block, the *open block*, keeps a running summary as in ADR
    0013. When a slice needs it, one call folds the newly recorded
    exchanges into it.
  - Once the open block covers at least **10 exchanges**, its summary is
    *sealed*: it's never rewritten again, and a new, empty open block
    starts.
  - A block usually holds exactly 10 exchanges. It holds more when more
    were recorded between two slices, because one call still folds them
    all in.
- **Levels.**
  - A sealed block's summary is level 1.
  - When **5 summaries** of the same level have built up, one call merges
    them into a single summary one level up, which takes their place. If
    that fills the next level, it is merged in turn.
  - There is no top level. Between merges, each level holds at most 4
    summaries.
- **The view.**
  - The `[Conversation so far]` message lists the sealed and merged
    summaries, oldest first, then the open block's.
  - Each summary is labeled with the exchanges it covers, for example
    `Exchanges 1–50:`, then `Exchanges 51–60:`, then `Exchanges 61–64:`.
  - Every summary aims for about 200 words, whatever its level.
  - The view holds at most 4 summaries per level, plus the open block's.
- **Merging.**
  - `Chorus::Summarizer#merge(summaries)` makes the merge call, with the
    same model and settings as `summarize`. The model is given
    consecutive summaries, each labeled with its range, and asked for one
    summary of about 200 words. It keeps decisions, facts and open
    questions, and names who said what.
  - A failed merge leaves its 5 summaries as they are, and the next update
    tries again. The view shows all of them in the meantime.
  - A summarizer passed as `summaries:` must now answer both `summarize`
    and `merge`. Anything else raises `ArgumentError`.
- **Saved in the store, when the store supports it.**
  - Two optional store methods:
    - `append_summary(conversation_id, summary)`;
    - `load_summaries(conversation_id)`.
  - A summary is a Hash with `level`, `from`, `to` and `text`. `from` and
    `to` are exchange numbers, counted from 1, and both are included.
  - Each sealed or merged summary is saved as soon as it's made, before
    it's used. If the save raises, the summary isn't used and the error
    propagates, as it does when saving a message fails. The store and
    memory then never disagree. A failed summary *call* never fails a
    message; a failed *save* does.
  - A merge doesn't delete its parts. When summaries are loaded, any
    summary whose range lies inside another's is dropped.
  - The open block isn't saved: it changes with every message. After a
    restart its exchanges are summarized again, in one call.
  - `FileStore` implements both methods. It writes the summaries to
    `<directory>/<id>.summaries.jsonl`, next to the messages, one JSON
    object per line, locked the same way as the messages file. `delete`
    removes both files.
  - A store without these methods works as in 0.15.0. Summaries live only
    in memory, and a `Context` loaded from that store starts from the last
    30 exchanges. The view then begins with `(N earlier exchanges not
    summarized)`.
- **Where the code goes.**
  - `Chorus::LayeredSummary` replaces `Chorus::RunningSummary`. It has the
    same entry point, `text_for(exchanges)`, and handles the blocks,
    levels, ranges and locking.
  - It takes the saved summaries and a callable to save new ones, so it
    knows nothing about stores.
  - `Context` connects it to the store, if the store supports it.

## Alternatives considered

- **A new `:layered` setting**, keeping ADR 0013's single summary as
  `:llm`. Both would cost the same per message, so this would only keep
  a mode whose drift is known, and add a second one to document and test.
- **Subject lines for the open block**, with a call only when a block is
  full. That costs about 10 times fewer calls. But no agent would see
  what was concluded in the latest exchanges, other than its own, and a
  slice would mix two kinds of context. ADR 0013 rejected that mix.
- **Summarize a full block from scratch when it's sealed**, instead of
  freezing its running summary. That removes drift entirely, at the cost
  of one more call every 10 exchanges. Worth revisiting if sealed
  summaries turn out to lose details on real conversations.
- **A fixed number of levels, with a top summary that keeps being
  rewritten.** That bounds the view's size, but the top summary would
  drift as ADR 0013's does, only more slowly.
- **Make the summary methods required in every store.** The code would be
  simpler, but every store already written for 0.15.0 or earlier would
  break.
- **Also save the open block.** That would avoid one call after a
  restart, but at the cost of a write per message for text that is
  replaced at the next message.

## Consequences

- **Less drift.**
  - A sealed summary is never rewritten. It was rewritten at most about 10
    times before it was sealed.
  - A summary of exchange 1, 500 exchanges later, has been through 2
    merges, not 500 rewrites.
- **Cost.**
  - Per message, the same as ADR 0013: at most one Haiku 5.5 call.
  - On top of that, one merge call every 50 exchanges, another every 250,
    and so on.
  - After a restart:
    - with `FileStore` or another store that saves summaries, one call for
      the open block;
    - otherwise, one call over the last 30 exchanges, as before.
- **A longer view.**
  - ADR 0013's view was one summary of about 200 words. This one grows
    with the logarithm of the conversation's length.
  - The worst case below 250 exchanges, at 249, is 4 summaries at each of
    two levels plus the open block's: 9 summaries, about 1,800 words.
- **Breaking for custom summarizers.** A summarizer that someone passes in
  must now also answer `merge`. This only affects code written for 0.15.0,
  released on the same day.
- **Storage.** `FileStore` writes a second file per conversation, but only
  when summaries are on. Older versions of Chorus ignore that file.
- **Lost detail.** A summary can still drop or distort something an agent
  needed. Within a block that risk is the same as before. Across blocks it
  is now limited by the number of levels, not the number of exchanges.
