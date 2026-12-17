# Changelog

## [0.25.0](https://github.com/Amayyas/Chorus/compare/v0.24.0...v0.25.0) (2026-12-17)


### Features

* return the sources an answer cites ([a4ff8fd](https://github.com/Amayyas/Chorus/commit/a4ff8fd3b78fef1c0832f6dad74e5e199536e70c)), refs [#141](https://github.com/Amayyas/Chorus/issues/141)

## [0.24.0](https://github.com/Amayyas/Chorus/compare/v0.23.1...v0.24.0) (2026-12-17)


### Features

* retry a stream that fails before anything reached the caller ([7edfd99](https://github.com/Amayyas/Chorus/commit/7edfd99f933d487bf06a380a37e9469a7bbb3346)), refs [#140](https://github.com/Amayyas/Chorus/issues/140)

## [0.23.1](https://github.com/Amayyas/Chorus/compare/v0.23.0...v0.23.1) (2026-12-10)


### Bug Fixes

* give Usage::Call and the event classes real JSON outside Rails ([6b873f0](https://github.com/Amayyas/Chorus/commit/6b873f02fec0dab578dde1c5eeee57e7e319c0e8)), closes [#135](https://github.com/Amayyas/Chorus/issues/135)

## [0.23.0](https://github.com/Amayyas/Chorus/compare/v0.22.0...v0.23.0) (2026-12-10)


### Features

* report the usage of a stream that fails partway through ([3cd2608](https://github.com/Amayyas/Chorus/commit/3cd26081457b095516d40f3a2db1bed1ce411be1)), closes [#124](https://github.com/Amayyas/Chorus/issues/124)

## [0.22.0](https://github.com/Amayyas/Chorus/compare/v0.21.0...v0.22.0) (2026-12-10)


### Features

* stream a search event as any agent on the message searches the web ([ad64731](https://github.com/Amayyas/Chorus/commit/ad6473111bf20c43d7f0c1f3e4c73c47139aba01)), closes [#122](https://github.com/Amayyas/Chorus/issues/122)

## [0.21.0](https://github.com/Amayyas/Chorus/compare/v0.20.0...v0.21.0) (2026-12-09)


### Features

* give agent answers a 64,000-token ceiling, as a setting ([033bdf6](https://github.com/Amayyas/Chorus/commit/033bdf63a37aeeee84768ed01abd993f0948d945)), closes [#121](https://github.com/Amayyas/Chorus/issues/121)

## [0.20.0](https://github.com/Amayyas/Chorus/compare/v0.19.0...v0.20.0) (2026-12-09)


### Features

* stream answers as they're written ([a62ff1a](https://github.com/Amayyas/Chorus/commit/a62ff1af01d010f96f9d3342edc530e4a7ca9e98)), closes [#101](https://github.com/Amayyas/Chorus/issues/101)

## [0.19.0](https://github.com/Amayyas/Chorus/compare/v0.18.0...v0.19.0) (2026-12-09)


### Features

* save conversations in a database through ActiveRecord ([d7d6c8a](https://github.com/Amayyas/Chorus/commit/d7d6c8a3495365d946da4d0fdba4c527c22b4152)), closes [#103](https://github.com/Amayyas/Chorus/issues/103)


### Bug Fixes

* serialize usage as its totals when ActiveSupport is loaded ([338d927](https://github.com/Amayyas/Chorus/commit/338d92712a27c65a0a613f385fce4b385be816e9))

## [0.18.0](https://github.com/Amayyas/Chorus/compare/v0.17.0...v0.18.0) (2026-12-08)


### Features

* run independent plan steps in parallel ([d09de8b](https://github.com/Amayyas/Chorus/commit/d09de8bafde33d279954d613e3bfc2634be733f2)), closes [#104](https://github.com/Amayyas/Chorus/issues/104)

## [0.17.0](https://github.com/Amayyas/Chorus/compare/v0.16.0...v0.17.0) (2026-12-08)


### Features

* report the tokens each message used, per call and per model ([a11aac1](https://github.com/Amayyas/Chorus/commit/a11aac1c204087ba1d9cb00dd72a9aa788039a3d))

## [0.16.0](https://github.com/Amayyas/Chorus/compare/v0.15.0...v0.16.0) (2026-12-08)


### Features

* summarize long conversations in layers, saving finished summaries in the store ([cee2245](https://github.com/Amayyas/Chorus/commit/cee22458046e02581202e68a78139b5636dc2a55))

## [0.15.0](https://github.com/Amayyas/Chorus/compare/v0.14.0...v0.15.0) (2026-12-08)


### Features

* keep a running summary of the conversation with a small model (opt-in) ([dbffe6d](https://github.com/Amayyas/Chorus/commit/dbffe6d7d1f4c4de038e54c289a8681a193dd03b)), closes [#16](https://github.com/Amayyas/Chorus/issues/16)

## [0.14.0](https://github.com/Amayyas/Chorus/compare/v0.13.0...v0.14.0) (2026-12-08)


### Features

* let an agent consult another partway through its answer (opt-in) ([f2ffac3](https://github.com/Amayyas/Chorus/commit/f2ffac3d5492fc968bbe7b471cfd7e1ba278504c)), closes [#17](https://github.com/Amayyas/Chorus/issues/17)

## [0.13.0](https://github.com/Amayyas/Chorus/compare/v0.12.0...v0.13.0) (2026-12-08)


### Features

* add a writer agent for emails, essays, articles and rewrites ([ba9fec5](https://github.com/Amayyas/Chorus/commit/ba9fec509d3780c434d76fc5c83013fa1de70e17)), closes [#14](https://github.com/Amayyas/Chorus/issues/14)

## [0.12.0](https://github.com/Amayyas/Chorus/compare/v0.11.0...v0.12.0) (2026-12-08)


### Features

* add Orchestrator#plan, which splits a request across several agents ([e0b1c26](https://github.com/Amayyas/Chorus/commit/e0b1c26923cb7b2830abf9c4f04f2d101639d69f)), closes [#12](https://github.com/Amayyas/Chorus/issues/12)

## [0.11.0](https://github.com/Amayyas/Chorus/compare/v0.10.0...v0.11.0) (2026-12-08)


### Features

* add a reviewer agent that critiques the previous answer on request ([c457e2e](https://github.com/Amayyas/Chorus/commit/c457e2e991edf4cee3b1c7328a39f1617454fbee)), closes [#13](https://github.com/Amayyas/Chorus/issues/13)

## [0.10.0](https://github.com/Amayyas/Chorus/compare/v0.9.0...v0.10.0) (2026-12-07)


### Features

* add a memory agent that answers from a transcript of the conversation ([3025837](https://github.com/Amayyas/Chorus/commit/30258375f505fab6fa5215ce86a6a98eaf8f54e6)), closes [#10](https://github.com/Amayyas/Chorus/issues/10)

## [0.9.0](https://github.com/Amayyas/Chorus/compare/v0.8.0...v0.9.0) (2026-12-07)


### Features

* save conversations through a store, starting with JSON Lines files ([a0ebad4](https://github.com/Amayyas/Chorus/commit/a0ebad42ce590e15f56106f93ec27bd508cda984)), closes [#18](https://github.com/Amayyas/Chorus/issues/18)

## [0.8.0](https://github.com/Amayyas/Chorus/compare/v0.7.0...v0.8.0) (2026-12-07)


### Features

* add a web search agent, routed to by default ([2e81f91](https://github.com/Amayyas/Chorus/commit/2e81f919852065d53a6fcbeb96fde80a3bba9698)), closes [#11](https://github.com/Amayyas/Chorus/issues/11)
* let Client#chat send tools and resume paused server-tool turns ([7560528](https://github.com/Amayyas/Chorus/commit/75605283689964c1b8cac54ac9ce2898d0054ce9))

## [0.7.0](https://github.com/Amayyas/Chorus/compare/v0.6.0...v0.7.0) (2026-12-07)


### Features

* add an opt-in router that asks a small model which agent to use ([62c6e83](https://github.com/Amayyas/Chorus/commit/62c6e834f4c482d1f09e62b7790507511b6e8791)), closes [#15](https://github.com/Amayyas/Chorus/issues/15)
* let Client#chat request structured JSON output ([1d02348](https://github.com/Amayyas/Chorus/commit/1d02348c141ebdd0cc4dd33409202fea3a4ac932))

## [0.6.0](https://github.com/Amayyas/Chorus/compare/v0.5.1...v0.6.0) (2026-12-07)


### Features

* add Chorus.configure for app-wide defaults ([50974c6](https://github.com/Amayyas/Chorus/commit/50974c6823d90cc8886629aee07e7892abf432ac)), closes [#7](https://github.com/Amayyas/Chorus/issues/7)

## [0.5.1](https://github.com/Amayyas/Chorus/compare/v0.5.0...v0.5.1) (2026-12-07)


### Bug Fixes

* make Context and Orchestrator safe to share across threads ([fa410a4](https://github.com/Amayyas/Chorus/commit/fa410a46b1e8e83a9e2be7834f0975f6fbf3cba1)), closes [#5](https://github.com/Amayyas/Chorus/issues/5)

## [0.5.0](https://github.com/Amayyas/Chorus/compare/v0.4.0...v0.5.0) (2026-12-07)


### Features

* call the Anthropic API through the official Ruby SDK ([82f52b6](https://github.com/Amayyas/Chorus/commit/82f52b606fffc69cdae8afc63290c4a72930c5a6)), closes [#6](https://github.com/Amayyas/Chorus/issues/6) [#9](https://github.com/Amayyas/Chorus/issues/9)

## [0.4.0](https://github.com/Amayyas/Chorus/compare/v0.3.2...v0.4.0) (2026-12-07)


### Features

* default to Claude Opus 5.5 with an explicit effort setting ([398b67f](https://github.com/Amayyas/Chorus/commit/398b67f8f53760bece83b1b74da10139f708ab2e)), closes [#53](https://github.com/Amayyas/Chorus/issues/53)
* retry refused requests on a fallback model server-side ([b1fafe8](https://github.com/Amayyas/Chorus/commit/b1fafe8e0960bb1bd6b63d7789d53a11d8fbde7f))
* send Anthropic API version 2026-10-21 ([c99af65](https://github.com/Amayyas/Chorus/commit/c99af65cf0d3b8e6b7921e64e0e3546e2fc6e8a2)), closes [#54](https://github.com/Amayyas/Chorus/issues/54)


### Bug Fixes

* wait up to 10 minutes for a response instead of Net::HTTP's 60 s ([a084ba1](https://github.com/Amayyas/Chorus/commit/a084ba18bbba3cbfe4aedd179286b17864e1b69d))

## [0.3.2](https://github.com/Amayyas/Chorus/compare/v0.3.1...v0.3.2) (2026-12-07)


### Bug Fixes

* raise on refused or cut-off responses instead of returning them as answers ([5328e16](https://github.com/Amayyas/Chorus/commit/5328e16493eac134984b729c688746817964b311))
* record a turn in the context only after the agent answers ([42c9a77](https://github.com/Amayyas/Chorus/commit/42c9a7727512f5954b3730ed0bf1f20254edcaec)), closes [#55](https://github.com/Amayyas/Chorus/issues/55)

## [0.3.1](https://github.com/Amayyas/Chorus/compare/v0.3.0...v0.3.1) (2026-12-07)


### Bug Fixes

* return every text block of a response, not just the first ([3d7038b](https://github.com/Amayyas/Chorus/commit/3d7038bd78d68af835889dfb9403a2a61650127c)), closes [#8](https://github.com/Amayyas/Chorus/issues/8)

## [0.3.0](https://github.com/Amayyas/Chorus/compare/v0.2.1...v0.3.0) (2026-12-07)


### Features

* keep context slices bounded in long conversations ([db726e7](https://github.com/Amayyas/Chorus/commit/db726e73c953ca16100dd59f00f1940b630d427e)), closes [#4](https://github.com/Amayyas/Chorus/issues/4)

## [0.2.1](https://github.com/Amayyas/Chorus/compare/v0.2.0...v0.2.1) (2026-08-03)


### Bug Fixes

* match router keywords on whole words, not substrings ([3dc01ff](https://github.com/Amayyas/Chorus/commit/3dc01ff5a6b0d7550c60b256b2b06c4a507cade3)), closes [#3](https://github.com/Amayyas/Chorus/issues/3)
* router keyword matching now uses whole words, not substrings ([de1a455](https://github.com/Amayyas/Chorus/commit/de1a4554cb9c18f0951ed635f46fbbffe6dff014))

## [0.2.0](https://github.com/Amayyas/Chorus/compare/v0.1.0...v0.2.0) (2026-07-09)


### Features

* add Anthropic API client and base Agent class ([75df02c](https://github.com/Amayyas/Chorus/commit/75df02c0040602110b011e315effff848e9f0e60))
* add CoderAgent and ResearchAgent ([7d70aa7](https://github.com/Amayyas/Chorus/commit/7d70aa7233be1d83912d5e8a5426b3d01256d18e))
* add Context with per-agent context slicing ([fc85c0c](https://github.com/Amayyas/Chorus/commit/fc85c0c0781c48cf9b7028a1df4a7d832f018a93))
* add keyword-based Router ([691c5df](https://github.com/Amayyas/Chorus/commit/691c5df50db8f9c331f9fb9d33d7121e04999d2e))
* add Orchestrator and main entry point ([9a83c38](https://github.com/Amayyas/Chorus/commit/9a83c38a7730ad3310c1d59b275251f60198bdb2))


### Bug Fixes

* resolve RuboCop offenses in lib ([f6e7009](https://github.com/Amayyas/Chorus/commit/f6e700976aea92f552fcf4f68997f11533300c0c))
* resolve RuboCop offenses in specs ([9fdf8e3](https://github.com/Amayyas/Chorus/commit/9fdf8e348d859306cd848f29d0a1de3d72494c48))
