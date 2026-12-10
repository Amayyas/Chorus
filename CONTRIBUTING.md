# Contributing to Chorus

Thanks for considering a contribution. This document covers everything you
need to get set up and send a good pull request.

## Development setup

```bash
git clone https://github.com/Amayyas/Chorus.git
cd Chorus
bundle install
```

Real API calls (only made by `examples/demo.rb`, never by the test suite)
need a key:

```bash
export ANTHROPIC_API_KEY="sk-ant-..."
```

## Running checks locally

```bash
bundle exec rspec       # tests
bundle exec rubocop     # lint
bundle exec rake        # both (Rakefile default task)
```

All three run in CI on every pull request — a green PR locally should stay
green there.

`bundle exec rake live` makes real, billed calls to the Anthropic API, to
check a change against it (see the README's
[Against the real API](README.md#against-the-real-api)). Neither CI nor
`rake` runs it. Run it after changing what Chorus sends to the API or
reads back from it.

### The database store on PostgreSQL, MySQL or ActiveRecord 7.1

The `ActiveRecordStore` specs use a SQLite file by default. CI also runs the
suite against PostgreSQL and MySQL, and on ActiveRecord 7.1, the oldest
version the store supports. To do the same locally, install the drivers
once, start a server, and name it in `CHORUS_TEST_DATABASE_URL`:

```bash
bundle config set --local with databases   # adds pg and trilogy
docker run -d --name chorus-test-pg -e POSTGRES_PASSWORD=postgres \
  -e POSTGRES_DB=chorus_test -p 127.0.0.1:5432:5432 postgres:17
CHORUS_TEST_DATABASE_URL="postgres://postgres:postgres@127.0.0.1:5432/chorus_test?pool=10" bundle exec rspec
```

For MySQL, start `mysql:8.4` with `MYSQL_ROOT_PASSWORD=root` and
`MYSQL_DATABASE=chorus_test`, and use
`trilogy://root:root@127.0.0.1:3306/chorus_test?pool=10`.

- **Use a database only for tests:** the specs empty and drop the
  `chorus_exchanges` and `chorus_summaries` tables in it.
- **Not `DATABASE_URL`:** ActiveRecord reads that variable itself, into
  every connection, the specs' SQLite ones included.
- **ActiveRecord 7.1:** run `ACTIVE_RECORD_VERSION=7.1 bundle install`,
  then `ACTIVE_RECORD_VERSION=7.1 bundle exec rspec`. Run `bundle install`
  again without it to go back to the latest version.

### Mutation testing (optional, informational)

```bash
bundle exec mutant run --usage opensource
```

Runs [mutant](https://github.com/mbj/mutant) against the classes with real
conditional logic (`Chorus::Router`, `Chorus::Context`, `Chorus::Orchestrator`,
`Chorus::Client`, `Chorus::Client::Completion`, `Chorus::LLMRouter`,
`Chorus::Stores::FileStore`, `Chorus::Stores::ActiveRecordStore`, `Chorus::Agents::PlannerAgent`,
`Chorus::Handoff`, `Chorus::LayeredSummary`, `Chorus::Summarizer`,
`Chorus::Transcript`, `Chorus::Usage`, `Chorus::StepRunner` — see `.mutant.yml`) to check whether the specs would actually catch a
regression, not just that they pass. Free for public open-source use, but
requires registering this repo once under mutant's Free Project License —
see the project's own account setup at
[github.com/mbj/mutant](https://github.com/mbj/mutant). Not required to
contribute; the CI job is informational and non-blocking.

## Commit messages: Conventional Commits

This project uses [Conventional Commits](https://www.conventionalcommits.org/),
because [release-please](https://github.com/googleapis/release-please) parses
commit prefixes to decide the next version and generate the changelog.

| Prefix | Use for | Version bump |
|---|---|---|
| `feat:` | A new feature | minor |
| `fix:` | A bug fix | patch |
| `feat!:` or `BREAKING CHANGE:` in the body | A breaking change | major |
| `chore:` | Tooling, dependencies, infra with no runtime effect | none |
| `docs:` | Documentation only | none |
| `test:` | Tests only | none |
| `ci:` | CI/CD configuration | none |
| `refactor:` | Code change with no behavior change | none |

Keep the type honest — a `fix:` on something that isn't a user-facing bug
fix (e.g. a CI tweak) will trigger a release nobody asked for.

**Every commit counts.** PRs are merged by rebasing: each commit lands on
`main` as-is, and release-please lists each `feat:`/`fix:` commit in the
changelog. Before merge, fold "wip", "fix typo" or "address review" commits
into the commit they belong to, so each one that remains is a meaningful
Conventional Commit. The PR title isn't used for versioning — only the
commits are. (Merge commits and squash merging are disabled: a merge commit
repeats the PR title, which release-please would count as a second entry.)

## Pull request process

1. Fork or branch, make your change.
2. Make sure `bundle exec rake` passes locally.
3. Open a PR against `main`. The template will prompt you for a summary and
   test plan.
4. CI runs the full matrix (tests across Ruby 3.2/3.3/3.4, RuboCop,
   bundler-audit, gem build). All checks must pass before merge.
5. If your change affects the public API, update the README's usage
   examples too — README code should always be copy-pasteable and correct.
6. If your change alters how Chorus works (context slicing, routing,
   handoff, where state lives), write an
   [Architecture Decision Record](docs/adr/README.md) first, in its own PR.

## Code style

- RuboCop config (`.rubocop.yml`) is the source of truth; if a rule feels
  wrong for a specific line, prefer a targeted `# rubocop:disable` with a
  comment explaining *why*, over broadly loosening the config.
- YARD-style comments (`@param`, `@return`) on public classes and methods.
- No secrets, API keys, or credentials committed — ever, including in
  examples or specs. Use `ENV` and mocks.

## Reporting bugs / requesting features

Use the issue templates — they ask for exactly what's needed to act on a
report without a round trip. For security vulnerabilities, see
[SECURITY.md](SECURITY.md) instead of a public issue.
