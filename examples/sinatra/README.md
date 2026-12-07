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
# => {"agent":"coder","response":"…"}

curl -s -X POST localhost:4567/conversations/6f1c…/messages \
  -H 'Content-Type: application/json' \
  -d '{"message": "What is the capital of France?"}'
# => {"agent":"research","response":"…"}

# Read the whole conversation
curl -s localhost:4567/conversations/6f1c…
```

Errors come back as JSON, as `{"error": "..."}`:

| Status | When |
|--------|------|
| 400 | The body isn't JSON like `{"message": "..."}` |
| 404 | No conversation with that id |
| 422 | The model declined or was cut off (`stop_reason` says which). Nothing was recorded, so the message can be rephrased or retried. |
| 503 | Still rate limited, overloaded or unreachable after the retries. Try again later. |
| 502 | Any other API error |

## How it's put together

- [config.ru](config.ru) sets app-wide defaults with `Chorus.configure` and
  starts the app.
- [app.rb](app.rb) creates **one `Chorus::Client`** for the whole process,
  shared by every thread, and **one `Chorus::Orchestrator` per
  conversation**, kept in memory behind a lock. Two requests on the same
  conversation can run at the same time: both are answered, and their
  exchanges are recorded without getting mixed up. Neither sees the other,
  though. See "Using Chorus from several threads" in the main README.

Conversations are lost when the server restarts, and they aren't shared
between Puma workers (`puma -w`): each worker process has its own memory.
Persistent storage is tracked in issue #18.

## The same thing in Rails

- `Chorus.configure` goes in `config/initializers/chorus.rb`, along with
  the shared client (e.g. `CHORUS_CLIENT = Chorus::Client.new`).
- The `Conversations` store from `app.rb` works as is. Create one per
  process in the initializer. `Rails.cache` and the session can't hold an
  orchestrator, because it isn't serializable.
- A controller action does what the `/messages` route does: look up the
  conversation, call `handle`, and render the result or the error as JSON.
