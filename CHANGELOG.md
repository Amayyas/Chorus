# Changelog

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
