# Local QA & test recipes

Operational recipes for running QA and tests on a dev machine (and in `/sprint` worktrees).
Loaded on demand by the `check` and `sprint` skills — kept out of `CLAUDE.md` so it is not
re-prefilled into every session. Read this only when you actually run QA/tests locally.

## Local QA: `make qa` cannot complete on a dev machine

**`make qa` dies at the `rector` leg with `Child process error: Killed` (exit 137). This is not your diff.** The `php` service is capped at `deploy.resources.limits.memory: 768M` in `compose.yaml`, Rector spawns ~13 parallel workers, and it has no `--no-parallel` flag. Same root cause for `make phpstan`. In a worktree, `make qa-pwa` additionally fails with `eslint: not found` because each compose project gets its own **empty** `pwa_node_modules` named volume.

Do not spend turns diagnosing this, and do not conclude the branch is broken. Run the legs individually instead, and paste **their** output as the evidence:

**In a fresh worktree, two setup steps come before the first PHP leg.** (1) `mkdir -p api/var` before the first `docker run`: the image declares `VOLUME /app/var`, so Docker creates the missing mount point as **root** and every later `-u 1000:1000` container dies with `Unable to create the "cache" directory` (if it already happened, `docker run --rm -v "$PWD/api:/work" --entrypoint chown bike-trip-planner-php:dev -R 1000:1000 /work/var`, never sudo). (2) Generate the keypairs (`./scripts/generate-keypairs.sh ...`, below) **before PHPStan too**, not only before PHPUnit: phpstan-symfony boots the container, and without `api/config/oauth` it stops on `Internal error: Invalid key supplied` (`CryptKey.php`), which reads as a PHPStan bug on some unrelated command file.

```bash
# Rector + PHPStan: one-off container outside the compose memory cap.
#
# `-v "$PWD/api/var:/app/var"` is NOT optional for PHPStan. The image declares
# `VOLUME /app/var`, so without it Docker mounts an anonymous volume over that path and the
# warmup writes the container XML into a volume the next container never sees — PHPStan then
# dies with `Container /app/var/cache/dev/App_KernelDevDebugContainer.xml does not exist`,
# which reads as a broken branch rather than a missing mount.
docker run --rm -m 4g -v "$PWD/api:/app" -w /app --entrypoint vendor/bin/rector \
  bike-trip-planner-php:dev process --dry-run
docker run --rm -m 4g -v "$PWD/api:/app" -v "$PWD/api/var:/app/var" -w /app -e APP_ENV=dev \
  --entrypoint bin/console bike-trip-planner-php:dev cache:warmup -e dev
docker run --rm -m 4g -v "$PWD/api:/app" -v "$PWD/api/var:/app/var" -w /app -e APP_ENV=dev \
  --entrypoint vendor/bin/phpstan bike-trip-planner-php:dev \
  analyse -c phpstan.dist.neon --memory-limit=3G --no-progress

# PHP-CS-Fixer (fine inside compose)
docker run --rm -v "$PWD/api:/app" -w /app -e PHP_CS_FIXER_IGNORE_ENV=1 --entrypoint php \
  bike-trip-planner-php:dev vendor/bin/php-cs-fixer fix --config=.php-cs-fixer.dist.php

# Frontend legs: run the binaries directly (needs a populated pwa/node_modules)
# NB: the npm script is `i18n:check` with a COLON. The hyphen belongs to the Makefile
# target (`make i18n-check`) and to the .mjs filename; `npm run i18n-check` fails with
# `Missing script`. In a worktree the Make target is unusable anyway — it goes through
# `docker compose run --no-deps pwa`, i.e. the empty node_modules volume.
cd pwa && node_modules/.bin/tsc --noEmit && node_modules/.bin/eslint <files> \
  && npx --yes prettier@3.10.3 --check <files> && npm run i18n:check
```

Run each leg so you actually see its output. Piping through `| tail` hides an `npm error Missing script` behind the pipe's zero exit status, which reads as a silent pass — that trap produced two unfounded "i18n green" claims during Sprint 44.

**PHPUnit including the Functional and Integration suites** needs Postgres + Redis + a JWT keypair. Point a throwaway container at the *main* stack's network (`make start-dev` in the main checkout) rather than booting a second stack:

Every command below runs **from the worktree root** — the `docker run` resolves `$PWD/api` and `$PWD/docs`, so a stray `cd` into `api/` silently points the mounts at `api/api` and `api/docs`. The keypair step is wrapped in a subshell for that reason.

```bash
# One-time, inside the worktree: TWO keypairs, and they must differ.
# Lexik signs the PWA session JWT; the OAuth authorization server signs the tokens that open
# /mcp (ADR-079). The separation is cryptographic, so the anti-passthrough tests — a session
# token must not open /mcp, an agent token must not open the REST API — only mean anything if
# these are genuinely two keys. The prod entrypoint compares the bytes and refuses to boot if
# they coincide. One script writes both, here and in CI (#1309), so the two cannot drift apart.
./scripts/generate-keypairs.sh --jwt api/config/jwt --oauth api/config/oauth --passphrase test --force
# (or `make keypairs-test`, which is this exact line)

docker run --rm --network bike-trip-planner_backend -u 1000:1000 -e APP_ENV=test -e XDEBUG_MODE=off \
  -e JWT_PASSPHRASE=test -e OAUTH_PASSPHRASE=test \
  -e DATABASE_URL="postgresql://app:!ChangeMe!@database:5432/app?serverVersion=18&charset=utf8" \
  -e REDIS_URL="redis://:ChangeMeRedis@redis:6379" -e LOCK_DSN="redis://:ChangeMeRedis@redis:6379" -e FRONTEND_URL="https://localhost" \
  -v "$PWD/api:/app" -v "$PWD/api/var:/app/var" -v "$PWD/docs:/docs:ro" -v "$PWD/core:/core:ro" \
  -w /app --entrypoint vendor/bin/phpunit bike-trip-planner-php:dev --no-coverage tests/Unit tests/Integration
```

Database and Redis sit on the stack's `backend` network (pwa is kept off it), and Redis requires the password (`ChangeMeRedis` in dev, `REDIS_PASSWORD` elsewhere).

Three traps in that command:

- **`-e LOCK_DSN` is required**, and its absence does not fail — it **hangs**. `compose.yaml`
  sets it on both `php` and `worker`; a throwaway container that omits it falls back to a
  store that never returns, and the run sits there producing no output at all (not even the
  PHPUnit banner), which reads as a frozen machine rather than a missing variable. Stage
  writes go through the Symfony lock (ADR-066), so this now affects the repository suites.

- **`-v "$PWD/docs:/docs:ro"` is required.** `AlertDocumentationTest` reads the alert-engine table at `docs/alert-engine.md` relative to the project root, i.e. `/app/../docs/alert-engine.md`. Mounting only `api/` makes it fail with `docs/alert-engine.md not found at project root` — a false alarm that looks like a real regression.
- **`-v "$PWD/core:/core:ro"` is required for the same reason.** `MercureEventContractTest` reads `core/mercure.ts` at the project root to diff the published event list against the shared TypeScript contract. Both mounts exist only because the command mounts `api/` as `/app`; CI checks the whole repository out, so neither is needed there.
- The test database is auto-suffixed `_test` (`doctrine.php dbname_suffix`), so this never touches the dev data. **When several agents run PHPUnit in parallel, give each its own database** (`.../app_<name>?...`, created with `bin/console doctrine:database:create --if-not-exists -e test`) and its own Redis index (`redis://:ChangeMeRedis@redis:6379/<n>` for both `REDIS_URL` and `LOCK_DSN`): suites such as `StageSnapshotInvariantTest` drop and recreate schemas, so a shared `app_test` fails mid-run with `ConnectionLost` in whichever agent is not the one dropping. Drop those databases when the work is merged.
- **API Platform's metadata cache survives `cache:clear`, so a resource or DTO you just edited can be read from the previous run.** The pools live in Redis, which `cache:clear` does not touch — it only empties `var/cache`. This bites hardest on the contract guards (`McpToolContractTest`, `PreconditionCoverageTest`, `IdempotencyCoverageTest`): they read property and operation metadata, so after adding or removing a property they can report the *old* shape, and a sabotage check comes back green when it should have failed. Run `bin/console cache:pool:clear --all -e test` in the throwaway container before trusting a metadata-driven assertion. CI checks out fresh and never sees this.

`make test-e2e` needs the PWA built and served on `https://localhost`; a worktree's changes are not in the main stack's bundle. **CI is the real gate for Playwright** — say so plainly rather than implying local coverage you did not have. Since the pre-commit hook replays `make qa`, commit with `git -c core.hooksPath=/dev/null commit` once the legs are individually green.

## Test & CI gotchas that pass locally but fail in CI

These bit Sprint 51 — each was green on a dev machine and red in CI, or vice-versa. Check them before writing the test, not after the round-trip.

- **Timezone-fragile PHPUnit.** CI runs PHP in **`Europe/Paris`**; a throwaway local container defaults to **UTC**. Any test asserting a formatted offset or RFC 3339 / ATOM string (e.g. `closesAt?->format(DateTimeInterface::ATOM)`) must build its `DateTimeImmutable` with an **explicit `new \DateTimeZone('UTC')`**, or pass `-e TZ=Europe/Paris` + `php -d date.timezone=Europe/Paris` when reproducing locally. A hard-coded `+00:00` expectation is green in UTC and red in CI. `closesAt`/interval times inherit the timezone of the `$now` you pass in — pin `$now`.
- **API error-contract codes are not what you'd guess.** Object-level authorization denials are **masked as 404, never 403** (ADR-038) — a non-owner hitting an item operation gets 404, so a test expecting 403 is wrong. A request body carrying an **unknown backed-enum value fails denormalization and surfaces as 422** (a validation violation), **not 400** — API Platform 4.3 collects the type error as a constraint violation. Assert 404 / 422 accordingly, and document 422 (not 400) in the operation's `openapi` responses.
- **French Gherkin needs a language header.** A `.fr.feature` using `Fonctionnalité:` / `Contexte:` / `Scénario:` / `Étant donné` **must** start with `# language: fr`; without it `bddgen` parses in English mode and dies at the first `Scénario:`. Validate with `npx bddgen --config playwright.bdd.config.ts` before pushing — it parses every feature and exits non-zero on a syntax error, which no unit leg catches.
- **Simulating a geolocation failure in Playwright.** `context().clearPermissions()` does **not** make `navigator.geolocation.getCurrentPosition()` reject in headless Chromium — the previously `setGeolocation()`'d fix is still returned, so `geo.error` never fires. To exercise a denial/timeout path, stub it in the page: `page.evaluate(() => { navigator.geolocation.getCurrentPosition = (_ok, err) => err?.({ code: 1, ... } as GeolocationPositionError); })` (toggle via a `window` flag to restore success for a retry assertion).
- **Asserting *absence* via a shared `data-testid` in Playwright.** A `data-testid` reused across sibling items (e.g. `accommodation-source-badge`, present on every scanned candidate) makes `getByTestId(id).toHaveCount(0)` wrong the moment any sibling is on screen — the assertion sees the neighbours, not the thing you removed. Scope to the specific instance with `.filter({ hasText: "<label>" })` (or a parent locator) before `toHaveCount(0)`. Sprint 60 burnt a full ~15 min CI cycle on exactly this (a manual-accommodation 422 test that a DataTourisme candidate's badge failed).
- **A stacked PR whose base you retarget may not re-trigger CI.** After a squash-merge of a parent, retargeting the child's base to `main` **and** force-pushing sometimes fires no workflow run at all (the head shows "no checks reported"). **Close and reopen the PR** to re-trigger — no noise commit needed.
- **Editing an `#[ApiResource]` class docblock drifts `core/schema.d.ts`.** The class-level PHPDoc becomes the resource `description` in the exported OpenAPI, so changing it — even just prose — fails the `OpenAPI → TS drift` CI job until you regenerate (same for any DTO shape change, e.g. a field becoming required → `enabled: boolean | null`). Regen: `bin/console api:openapi:export > pwa/openapi.json` (php container) then `npm run typegen --workspace pwa` (writes `../core/schema.d.ts`), and commit the result.
- **Bind a uuid-column parameter as `Uuid`, never a raw string.** A DQL comparison against a `uuid` FK (`IDENTITY(x.user) = :userId`) needs `->setParameter('userId', Uuid::fromString($userId))` — a raw string skips the `uuid` DBAL conversion and **silently matches nothing**, not a loud error. A unit test that stubs the `QueryBuilder` can't catch it (the value never round-trips); cover it with a `KernelTestCase` + `#[ResetDatabase]` integration test against real Postgres.
- **A worktree with no `node_modules` silently type-checks the *main* checkout's `core`.** Node
  resolution walks up from `.claude/worktrees/<name>/pwa` and finds the repository root's
  `node_modules`, where `@btp/core` symlinks to the **main checkout's** `core/`. So `tsc` runs
  green against code you did not write, an injected type error goes unnoticed, and a contract
  guard in `core/` appears inert. This is worse than the empty-volume failure below, which at
  least fails loudly. Run `npm install` **from the worktree root** (not from `pwa/`, which
  installs without workspace linking) and check `node_modules/@btp/core -> ../../core` before
  trusting any frontend check.
- **The full mobile `jest` suite is deterministic: a red run is a real failure.** The old "flakes on `notifications`/`ShareSheet`" note is obsolete: those first-test timeouts came from react-native's lazy exports being compiled inside the first test on a cold transform cache (a fresh worktree), now resolved in `mobile/jest.setup.js`. `mobile/jest.after-env.js` unmounts every `TestRenderer` after each test, so a test that relies on a tree surviving into the next one is broken. Never `mockRestore()` a `jest.spyOn` on a preset mock (`AppState.addEventListener`): it strips the default implementation for the rest of the file. `npx jest --randomize` (from `mobile/`) surfaces order dependence.
- **`landing-page.spec.ts:193` (#649) is a known Playwright flake.** The "stale cookie (refresh fails) falls back to the landing" test intermittently hits `strict mode violation: getByTestId('landing-page') resolved to 2 elements` (SSR + client `<main>` both briefly mounted during the fallback). Red then green across identical runs, unrelated to any diff — re-run rather than chase it.

## Passing `--flags` through a `make` target

A bare option is claimed by `make` itself and dies before the recipe runs:

```bash
$ make provision corse --allow-unrouted-zone
make : l'option « --allow-unrouted-zone » n'a pas été reconnue
```

Use a `--` separator: it stops `make`'s own option parsing, and the `$(ARGS)` targets
strip the `--` (`filter-out --`, see the top of the Makefile) so the flag reaches the
container intact. This is the intended mechanism for every `ARGS_TARGETS` entry (e.g.
`make phpunit -- --filter=Foo`):

```bash
make provision corse -- --allow-unrouted-zone
```

A word containing `:` (`make phpunit -- --filter Foo::bar`) breaks the no-op goal stub (`$(eval)`) and Make aborts (`le motif de cible ne contient pas « % »`); join it with `=` (`--filter=Foo::bar`) or pass it as a variable: `make phpunit ARGS='--filter Foo::bar'`.

Calling the container directly still works if you prefer:

```bash
docker compose --profile provisioning run --rm provisioner corse --allow-unrouted-zone
```
