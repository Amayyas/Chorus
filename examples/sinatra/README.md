# Chorus in a web app (Sinatra)

A small JSON chat API: each conversation gets its own Chorus orchestrator,
and every request on it is routed to the right agent. It runs on Puma, which
serves requests on several threads at once.

## Run it

You need Anthropic credentials: run `ant auth login`, or export
`ANTHROPIC_API_KEY`. Then, from this directory:

```bash
bundle install
bundle exec rackup -p 4567
```

## Talk to it

```bash
# Start a conversation
curl -s -X POST localhost:4567/conversations
# => {"id":"6f1c…"}

# Send messages to it
curl -s -X POST localhost:4567/conversations/6f1c…/messages \
  -H 'Content-Type: application/json' \
  -d '{"message": "There is a bug in my sort function"}'
# => {"agent":"coder","response":"…","usage":{"input_tokens":…,"output_tokens":…,"calls":[…],…}}

curl -s -X POST localhost:4567/conversations/6f1c…/messages \
  -H 'Content-Type: application/json' \
  -d '{"message": "What is the capital of France?"}'
# => {"agent":"research","response":"…","usage":{…}}

# Read the whole conversation
curl -s localhost:4567/conversations/6f1c…

# Stream the answer as it's written, as server-sent events
curl -sN -X POST localhost:4567/conversations/6f1c…/messages/stream \
  -H 'Content-Type: application/json' \
  -d '{"message": "Explain how merge sort works"}'
# event: text
# data: {"text":"Merge sort splits"}
#
# event: text
# data: {"text":" the list in two…"}
# …
# event: done
# data: {"agent":"research","response":"Merge sort splits the list in two…","usage":{…}}
```

The stream sends one event per Chorus event, named after its type (`text`,
`handoff`, `search`), then `done` with the same JSON as `/messages`. If
the answer fails partway through, it ends with `error` instead, as
`{"error": "...", "status": 503}`, where `status` is what `/messages` would
have answered with. Nothing was recorded then, so drop the text shown so
far. A request that is wrong from the start (a 400) is answered as JSON,
before any stream.

Errors come back as JSON, as `{"error": "..."}`:

| Status | When |
|--------|------|
| 400 | The body isn't JSON like `{"message": "..."}`, or the conversation id isn't 1–128 letters, digits, `_` or `-` |
| 422 | The model declined or was cut off (`stop_reason` says which). Nothing was recorded, so the message can be rephrased or retried. |
| 503 | Still rate limited, overloaded or unreachable after the retries. Try again later. |
| 502 | Any other API error |

## How it's put together

- [config.ru](config.ru) sets app-wide defaults with `Chorus.configure`,
  including a `FileStore` that saves conversations as JSON Lines files in
  `conversations/` (`CHORUS_CONVERSATIONS_DIR` to change it), and starts
  the app.
- [app.rb](app.rb) creates **one `Chorus::Client`** for the whole process,
  shared by every thread. Each request builds its own
  `Chorus::Orchestrator` for its conversation: it loads what has been saved
  so far, with one small file read, and saves the new exchange once the
  agent has answered.

Conversations therefore survive restarts and are shared by every Puma
worker (`puma -w`) on the machine. `POST /conversations` just hands out a
fresh id: nothing is saved until the first message, and reading a
conversation that has no messages returns an empty list. Two requests on
the same conversation at the same time are both answered and both saved
whole, but neither sees the other. See "Using Chorus from several threads"
and "Saving conversations" in the main README.

## The same thing in Rails

- `Chorus.configure`, including `config.store`, goes in
  `config/initializers/chorus.rb`, along with the shared client (e.g.
  `CHORUS_CLIENT = Chorus::Client.new`). On more than one app server, use
  `Chorus::Stores::ActiveRecordStore`, which saves conversations in your
  database (see "In a database" in the main README for its migration). On
  one server, a `FileStore` in `Rails.root.join("storage", "conversations")`
  also works.
- A controller action does what the `/messages` route does: build
  `Chorus::Orchestrator.new(client: CHORUS_CLIENT, conversation_id: params[:id])`,
  call `handle`, and render the result or the error as JSON.
- To stream, include `ActionController::Live` in the controller, set the
  `Content-Type` to `text/event-stream`, and write each event to
  `response.stream` from the block given to `handle`, closing the stream
  in an `ensure`.
