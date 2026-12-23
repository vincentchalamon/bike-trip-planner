.DEFAULT_GOAL := help
.PHONY: help start build start-dev stop install qa test test-pwa php-shell pwa-shell ensure-keypairs-recette keypairs-test provision provision-override provision-recette events-refresh routing-build routing-up routing-publish backup-now backup-restore-test coverage coverage-ci migration migrate db-create fixtures

# Dev loads the iso-prod base + dev overrides automatically. Prod targets pass an
# explicit `-f compose.yaml`, which takes precedence over COMPOSE_FILE, so the dev
# layer never leaks into prod.
export COMPOSE_FILE ?= compose.yaml:compose.dev.yaml

# Forward extra CLI words after the goal (e.g. `make link-check -- --external`,
# `make phpunit -- --filter=Foo`) into $(ARGS) and stub them as no-op goals so
# Make does not try to build them. Only triggers for targets that read $(ARGS).
#
# A word containing `=` (`--filter=Foo`, `--zone=bretagne`) never reaches MAKECMDGOALS:
# Make reads it as a command-line variable assignment. CLI_FLAGS rebuilds those words from
# the command-line variables whose name starts with `-`. Positional words stay first so
# `$(word 1,$(ARGS))` (routing-publish) and the zone of `provision` keep their place.
ARGS_TARGETS := link-check phpunit test-php php-cs-fixer phpstan rector prettier test-e2e test-e2e-browsers playwright test-recette test-recette-browsers visual-test visual-update screenshots routing-build routing-publish provision provision-recette provision-override events-refresh
ifneq (,$(filter $(ARGS_TARGETS),$(firstword $(MAKECMDGOALS))))
  POS_ARGS := $(filter-out --,$(wordlist 2,$(words $(MAKECMDGOALS)),$(MAKECMDGOALS)))
  CLI_FLAGS := $(foreach v,$(filter -%,$(.VARIABLES)),$(if $(filter command line,$(origin $v)),$v=$(value $v)))
  ARGS := $(strip $(POS_ARGS) $(CLI_FLAGS))
  $(eval $(POS_ARGS):;@:)
endif

# The PHP legs run from api/ and provisioner/: repo-relative paths are rewritten for their
# stack, and a leg is skipped only when paths were given and none of them targets it.
API_PATHS := $(patsubst api/%,%,$(filter api/%,$(ARGS)))
PROV_PATHS := $(patsubst provisioner/%,%,$(filter provisioner/%,$(ARGS)))
PHP_FLAGS := $(filter-out api/% provisioner/%,$(ARGS))
RUN_API := $(if $(API_PATHS)$(PROV_PATHS),$(API_PATHS),1)
RUN_PROV := $(if $(API_PATHS)$(PROV_PATHS),$(PROV_PATHS),1)

# Prettier runs from pwa/, the other workspaces are one level up.
PRETTIER_ARGS := $(foreach w,$(ARGS),$(if $(filter pwa/%,$w),$(w:pwa/%=%),$(if $(filter core/% mobile/%,$w),../$w,$w)))

help: ## Show this help message
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n\nTargets:\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

## --- 🐳 Dependencies ---
install: ## Install dependencies
	@docker compose run --rm --no-deps php composer install --prefer-dist --no-progress --no-interaction
	@docker compose run --rm --no-deps pwa npm install

## --- 🐳 Docker Infrastructure ---
# Two keypairs, and they must differ: the prod entrypoint refuses to boot when they match,
# because sharing them would let a PWA session token open /mcp (ADR-079). One script knows
# both, here and in CI (#1309).
ensure-keypairs-recette:
	@./scripts/generate-keypairs.sh --jwt .docker/jwt-recette --oauth .docker/oauth-recette --passphrase recette
	@./scripts/generate-recette-secrets.sh .env.recette

# The recette secrets live in the untracked .env.recette (SEC-22); .env must be named too,
# since an explicit --env-file replaces the implicit one.
RECETTE_COMPOSE := docker compose --env-file .env --env-file .env.recette -f compose.yaml -f compose.recette.yaml

# Routing is opt-in since #881: `valhalla` only serves a graph built out of band
# by `make routing-build`, so booting it on a machine without a graph would fail.
# Add it once you have one with `make routing-up` (or COMPOSE_PROFILES=routing).
start-dev: ## Start the Docker environment (Detached) in development mode
	@docker compose up --wait

build: ## Build the Docker environment in production mode
	@docker compose -f compose.yaml build

# compose.yaml keeps the iso-prod fail-closed defaults (read as-is by CI/Coolify):
# the prod entrypoint refuses to boot on a default/unset Mercure key (SEC-004) or
# refresh-token-encryption key (SEC-003), and reads the JWT keypair from Docker secrets.
# So `make start` supplies non-default local placeholders + the generated keypair to
# boot, mirroring the CI env and the compose.recette.yaml overlay.
start: ensure-keypairs-recette ## Start the Docker environment (Detached) in production mode
	@MERCURE_JWT_KEY=local-iso-prod-mercure-key-min-32-bytes \
		ALLOW_LOCAL_DEFAULT_CREDENTIALS=true \
		REFRESH_TOKEN_ENC_KEY=local-iso-prod-refresh-enc-key \
		APP_SECRET=local-iso-prod-app-secret \
		JWT_PASSPHRASE=recette \
		JWT_PRIVATE_KEY_PATH=.docker/jwt-recette/private.pem \
		JWT_PUBLIC_KEY_PATH=.docker/jwt-recette/public.pem \
		OAUTH_PASSPHRASE=recette \
		OAUTH_ENCRYPTION_KEY=local-iso-prod-oauth-encryption-key \
		OAUTH_PRIVATE_KEY_PATH=.docker/oauth-recette/private.pem \
		OAUTH_PUBLIC_KEY_PATH=.docker/oauth-recette/public.pem \
		docker compose -f compose.yaml up --wait

start-recette: ensure-keypairs-recette ## Boot iso-prod + Mailcatcher for the recette. Re-routing needs `make routing-build <slug>` + `make routing-up`.
	@$(RECETTE_COMPOSE) up --wait

stop: ## Stop the Docker environment
	@docker compose stop

clean: ## Clean the Docker environment
	@docker compose down --volumes --remove-orphans

## --- 🛡️ Quality Assurance & Linting ---
php-cs-fixer: ## Run PHP CS Fixer
	$(if $(RUN_API),@docker compose run --rm --no-deps php vendor/bin/php-cs-fixer fix --allow-risky=yes $(PHP_FLAGS) $(API_PATHS))
	$(if $(RUN_PROV),@docker compose --profile provisioning run --rm --no-deps --entrypoint "" provisioner vendor/bin/php-cs-fixer fix --allow-risky=yes $(PHP_FLAGS) $(PROV_PATHS))

rector: ## Run Rector
	$(if $(RUN_API),@docker compose run --rm --no-deps php vendor/bin/rector process $(PHP_FLAGS) $(API_PATHS))
	$(if $(RUN_PROV),@docker compose --profile provisioning run --rm --no-deps --entrypoint "" provisioner vendor/bin/rector process $(PHP_FLAGS) $(PROV_PATHS))

phpstan: ## Run PHPStan
	$(if $(RUN_API),@docker compose run --rm --no-deps php sh -c "bin/console cache:warmup -e dev && vendor/bin/phpstan analyse -c phpstan.dist.neon $(PHP_FLAGS) $(API_PATHS)")
	$(if $(RUN_PROV),@docker compose --profile provisioning run --rm --no-deps --entrypoint "" provisioner vendor/bin/phpstan analyse -c phpstan.dist.neon --memory-limit=256M $(PHP_FLAGS) $(PROV_PATHS))

# The pwa container mounts the npm workspace root at /srv/app (compose.dev), so the
# QA legs run with -w .../pwa to keep their pwa-scoped behaviour while core/ and the
# hoisted node_modules stay resolvable one level up.
eslint: ## Run Eslint
	@docker compose run --rm --no-deps -w /srv/app/pwa pwa npm run lint

i18n-check: ## Run i18n catalog completeness check
	@docker compose run --rm --no-deps -w /srv/app/pwa pwa npm run i18n:check

prettier: ## Run Prettier
	@docker compose run --rm --no-deps -w /srv/app/pwa pwa npx prettier $(or $(PRETTIER_ARGS),--check .)

typescript-check: ## Run TypeScript Check
	@docker compose run --rm --no-deps -w /srv/app/pwa pwa npm run test:ts

hadolint: ## Run Hadolint on Dockerfiles
	@status=0; for f in $$(find .docker -name Dockerfile); do \
		echo "=> $$f"; \
		docker run --rm -i hadolint/hadolint:v2.17.0 < "$$f" || status=1; \
	done; exit $$status

markdownlint: ## Run Markdownlint
	@docker run --rm -v $$(pwd):/app -w /app davidanson/markdownlint-cli2:v0.25.0 "**/*.md" "!.claude/**" "!api/vendor/**" "!api/vendor-bin/**" "!provisioner/vendor/**" "!provisioner/vendor-bin/**" "!**/node_modules/**" "!pwa/.next/**"

link-check: ## Check Markdown links & anchors (internal fatal; use `make link-check -- --external` to gate on external URLs)
	@docker run --rm -v $(CURDIR):/app -w /app node:26-slim node scripts/check-md-links.mjs $(ARGS)

tsc: typescript-check ## Alias for "typescript-check"

qa-php: php-cs-fixer rector phpstan ## Run PHP-CS-Fixer, Rector, and PHPStan

qa-pwa: eslint i18n-check prettier typescript-check ## Run ESLint, i18n check, Prettier, and TypeScript Check

qa-doc: markdownlint ## Run Markdownlint

qa: qa-php qa-pwa qa-doc ## Run all QA tools across both stacks

## --- 🧪 Testing ---
test-php: ## Run PHPUnit tests
	$(if $(RUN_API),@docker compose exec -e XDEBUG_MODE=off php vendor/bin/phpunit --no-coverage $(PHP_FLAGS) $(API_PATHS))
	$(if $(RUN_PROV),@docker compose --profile provisioning run -e XDEBUG_MODE=off --entrypoint "" provisioner vendor/bin/phpunit --no-coverage $(PHP_FLAGS) $(PROV_PATHS))

phpunit: test-php ## Alias for "test-php"

openapi-lint: ## Run OpenAPI lint
	@docker compose run --rm --no-deps -T php bin/console api:openapi:export > api/var/openapi.json
	@docker run --rm -v $$(pwd)/api:/spec redocly/cli:2.98.0 lint var/openapi.json

redocly: openapi-lint ## Alias for "openapi-lint"

security-check: ## Run Security Check
	@docker compose run --rm --no-deps php composer audit --locked
	@docker compose --profile provisioning run --rm --entrypoint "" provisioner composer audit --locked

test-pwa: ## Run Vitest unit tests (frontend)
	@docker compose exec -w /srv/app/pwa pwa npm run test:unit

test-e2e: ## Run Playwright End-to-End tests
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host -e E2E_JWT \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm install; cd pwa && npx playwright test $(ARGS)'

playwright: test-e2e ## Alias for "test-e2e"

test-e2e-browsers: ## Run Playwright End-to-End tests on Chromium, Firefox and WebKit (local only, not in CI)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host -e E2E_JWT -e PLAYWRIGHT_ALL_BROWSERS=1 \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm install; cd pwa && xvfb-run -a -s "-screen 0 3840x2160x24" npx playwright test $(ARGS)'

screenshots: ## Regenerate README + landing screenshots (run after UI changes; requires make start-dev)
	@docker run --network host \
		-w /repo/pwa -v $(CURDIR):/repo \
		--mount type=volume,src=playwright_node_modules,dst=/repo/node_modules \
		--rm --ipc=host \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm install; npx playwright test --config playwright.screenshots.config.ts'

test-recette: ## Run Playwright BDD recette scenarios (Gherkin)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host -e E2E_JWT \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && npx bddgen --config playwright.bdd.config.ts && npx playwright test --config playwright.bdd.config.ts $(ARGS)'

test-recette-browsers: ## Run the BDD recette scenarios on Chromium, Firefox and WebKit (local only, not in CI)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host -e E2E_JWT -e PLAYWRIGHT_ALL_BROWSERS=1 \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && npx bddgen --config playwright.bdd.config.ts && xvfb-run -a -s "-screen 0 3840x2160x24" npx playwright test --config playwright.bdd.config.ts $(ARGS)'

lighthouse: ## Run Lighthouse CI on public pages (requires the prod stack up: make start)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && CHROME_PATH=$$(node -e "process.stdout.write(require(\"playwright\").chromium.executablePath())") npx lhci autorun --config=lighthouserc.json'

lighthouse-authed: ## Run Lighthouse on authenticated pages (requires recette stack + RECETTE_COOKIE=refresh_token=...). Collect-only (warnings, no gate).
	@test -n "$(RECETTE_COOKIE)" || { echo "Set RECETTE_COOKIE=refresh_token=<value> (from scripts/recette-seed.sh)"; exit 1; }
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host \
		-e RECETTE_COOKIE="$(RECETTE_COOKIE)" \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && sed "s|__RECETTE_COOKIE__|$$RECETTE_COOKIE|" lighthouserc.authed.json > /tmp/lhci-authed.json; CHROME_PATH=$$(node -e "process.stdout.write(require(\"playwright\").chromium.executablePath())") npx lhci autorun --config=/tmp/lhci-authed.json'

visual-test: ## Run visual-regression assertions (requires prod stack + committed baselines)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && npx playwright test --config playwright.visual.config.ts $(ARGS)'

visual-update: ## (Re)generate visual-regression baselines in the container (requires prod stack: make start)
	@docker run --network host \
		-w /app -v $(CURDIR):/app \
		--mount type=volume,src=playwright_node_modules,dst=/app/node_modules \
		--rm --ipc=host \
		mcr.microsoft.com/playwright:v1.66.1-noble \
		/bin/sh -c 'npm ci; cd pwa && npx playwright test --config playwright.visual.config.ts --update-snapshots'

# Both pairs at once, matching the test passphrase (run before coverage/test-php locally).
# On the HOST rather than through `docker compose exec`: the php container mounts ./api, not
# the repository root, so the script is not visible from inside it — and it runs as root, so
# a key written here by uid 1000 is readable there.
keypairs-test: ## (Re)generate the JWT and MCP authorization-server keys for the test suite. Two DIFFERENT pairs, on purpose (ADR-079).
	@./scripts/generate-keypairs.sh --jwt api/config/jwt --oauth api/config/oauth --passphrase test --force

coverage: ## Run PHPUnit with coverage (HTML report)
	@docker compose exec -e XDEBUG_MODE=coverage php vendor/bin/phpunit --coverage-html coverage/api
	@docker compose --profile provisioning run -e XDEBUG_MODE=coverage --entrypoint "" provisioner vendor/bin/phpunit --coverage-html coverage/provisioner

coverage-ci: ## Run PHPUnit with coverage (Clover XML for CI)
	@docker compose exec -e XDEBUG_MODE=coverage php vendor/bin/phpunit --coverage-clover coverage/api/clover.xml
	@docker compose --profile provisioning run -e XDEBUG_MODE=coverage --entrypoint "" provisioner vendor/bin/phpunit --coverage-clover coverage/provisioner/clover.xml

test: qa test-php test-e2e openapi-lint security-check ## Run full test suite (Requires QA to pass first)

## --- 🗺️ OSM Reference Provisioning (PostGIS) ---
# Reference data only: one zone per run, promoted into the `osm` / `tourism` PostGIS
# schemas (ADR-049). These targets never touch the Valhalla routing graph (#881) —
# see the "Routing graph" section below — but the provisioner does refuse a zone the
# graph does not cover, so `make routing-build <country>` comes first.
#
# Opening a second zone keeps the first: promotion is an INSERT restricted to keys the
# live tables do not already hold, so re-opening an unchanged zone inserts 0 rows.
provision: ## Open one OSM reference zone (e.g. make provision bretagne)
	@test -n "$(ARGS)" || { echo "Usage: make provision <zone> (e.g. make provision bretagne). Zones: see GeofabrikRegionRegistry"; exit 1; }
	@docker compose --profile provisioning run --rm provisioner $(ARGS)

# Opening a zone writes .docker/osm/data/zones/<zone>/rejected.tsv, ranked by distance to
# the nearest signed cycle route. Correct the rows worth fixing into an override.tsv next to
# it and import them with this target (#886). Nothing stores that file — keep it, or a
# rebuilt database loses the corrections. See docs/runbooks/zone-opening-corrections.md.
provision-override: ## Import operator corrections for a zone (e.g. make provision-override bretagne)
	@test -n "$(ARGS)" || { echo "Usage: make provision-override <zone> [file] (defaults to /data/zones/<zone>/override.tsv)"; exit 1; }
	@docker compose --profile provisioning run --rm --entrypoint php provisioner -d memory_limit=512M bin/provision-override $(ARGS)

provision-recette: ensure-keypairs-recette ## Open one reference zone on the iso-prod recette stack (e.g. make provision-recette nord-pas-de-calais)
	@test -n "$(ARGS)" || { echo "Usage: make provision-recette <zone> (e.g. make provision-recette nord-pas-de-calais)"; exit 1; }
	@$(RECETTE_COMPOSE) --profile provisioning run --rm -T provisioner $(ARGS)

# Events are perishable, so unlike reference data they are refreshed on a schedule: this
# re-imports the feeds (DataTourisme + OpenAgenda) for every open zone and purges events
# whose end_date has passed (ADR-051 §4). Writes only tourism.events — no schema swap, no
# Valhalla restart. Runs in prod from the Ansible systemd timer (btp-events-refresh); see
# docs/runbooks/events-refresh.md. Restrict to one zone with `make events-refresh -- --zone=bretagne`.
events-refresh: ## Refresh events for every open zone and purge past ones (e.g. make events-refresh)
	@docker compose --profile provisioning run --rm --entrypoint php provisioner -d memory_limit=512M bin/events-refresh $(ARGS)

## --- 🧭 Routing graph (Valhalla) ---
# Country-grained and on its own calendar, independent of reference provisioning
# (#881). The graph cannot be built incrementally, so every run rebuilds it from
# all the national extracts held in the `valhalla-tiles` volume: adding a country
# is `make routing-build france belgium`. Hours for France, uncapped memory —
# see docs/runbooks/valhalla-routing-graph.md.
routing-build: ## Build the Valhalla routing graph for the given country slugs (e.g. make routing-build france)
	@test -n "$(ARGS)" || { echo "Usage: make routing-build <slug> [slug...] (e.g. make routing-build france)"; exit 1; }
	@ROUTING_SLUGS="$(ARGS)" docker compose --profile routing-build run --rm --no-deps valhalla-builder

routing-up: ## Start the Valhalla routing service (requires a graph built by `make routing-build`)
	@COMPOSE_PROFILES=routing docker compose up --wait valhalla

# Off-VM shipping recipe for docs/runbooks/valhalla-routing-graph.md §3-6: package
# the valhalla_tiles.tar built locally by `make routing-build`, ship it to a
# server over SSH/rsync, and repopulate its valhalla-tiles volume. ARGS =
# <user@host> <slug> [slug...] — the host is the SSH/rsync target, the slugs only
# name the artifact (must match what `make routing-build` already produced) and
# do not touch what gets rebuilt. Only valhalla_tiles.tar is packaged (not the
# unpacked valhalla_tiles/ dir, nor the *.osm.pbf extracts), matching runbook §3.
# The shared Valhalla on the server is its own compose project, deployed
# standalone by Ansible outside the app stack (see deploy/valhalla/compose.yaml,
# "Deploy: docker compose -p valhalla-shared -f deploy/valhalla/compose.yaml up
# -d"): `docker compose -p valhalla-shared -f $(ROUTING_REMOTE_COMPOSE)` targets
# it. Override ROUTING_REMOTE_COMPOSE if the repo clone on the host (W5/ansible)
# lands somewhere other than the default.
# Every step is &&-chained so a failed tar/rsync/volume-lookup aborts before the
# remote stop + wipe ever runs.
ROUTING_HOST := $(word 1,$(ARGS))
ROUTING_PUBLISH_SLUGS := $(wordlist 2,$(words $(ARGS)),$(ARGS))
ROUTING_REMOTE_COMPOSE ?= /opt/bike-trip-planner/deploy/valhalla/compose.yaml
# Exact volume names, never a pattern: the remote step wipes the graph in it.
ROUTING_REMOTE_VOLUME ?= valhalla-shared_valhalla-tiles

routing-publish: ## Ship the built routing graph to a server (e.g. make routing-publish deploy@prod-host france belgium)
	@test -n "$(ARGS)" || { echo "Usage: make routing-publish <user@host> <slug> [slug...] (e.g. make routing-publish deploy@prod-host france belgium)"; exit 1; }
	@ARTIFACT="valhalla-$$(echo $(ROUTING_PUBLISH_SLUGS) | tr ' ' '-')-$$(date +%Y%m).tar.gz" && \
	VOL="$$(docker compose config | sed -n 's/^name: //p')_valhalla-tiles" && \
	docker volume inspect "$$VOL" >/dev/null && \
	docker run --rm -v "$$VOL":/src -v "$(CURDIR)":/out alpine:3.24 tar czf /out/$$ARTIFACT -C /src valhalla_tiles.tar && \
	REMOTE_TMP=$$(ssh "$(ROUTING_HOST)" mktemp -d) && test -n "$$REMOTE_TMP" && \
	rsync -avP --partial "$$ARTIFACT" "$(ROUTING_HOST):$$REMOTE_TMP/valhalla-tiles.tar.gz" && \
	rm -f "$$ARTIFACT" && \
	ssh "$(ROUTING_HOST)" 'docker volume inspect $(ROUTING_REMOTE_VOLUME) >/dev/null' && \
	ssh "$(ROUTING_HOST)" 'docker compose -p valhalla-shared -f $(ROUTING_REMOTE_COMPOSE) stop valhalla' && \
	ssh "$(ROUTING_HOST)" 'set -e; docker run --rm -v $(ROUTING_REMOTE_VOLUME):/dst alpine:3.24 sh -c "rm -rf /dst/valhalla_tiles /dst/valhalla_tiles.tar /dst/tiles" && docker run --rm -v $(ROUTING_REMOTE_VOLUME):/dst -v '"$$REMOTE_TMP"':/in:ro alpine:3.24 tar xzf /in/valhalla-tiles.tar.gz -C /dst && rm -f '"$$REMOTE_TMP"'/valhalla-tiles.tar.gz && rmdir '"$$REMOTE_TMP" && \
	ssh "$(ROUTING_HOST)" 'docker compose -p valhalla-shared -f $(ROUTING_REMOTE_COMPOSE) restart valhalla'

## --- 💾 Backup & DR ---
# On-demand off-VM backup of PG-app (users/trips — the only irreplaceable data;
# PG-reference is reproducible via `make provision`). Fires the same path the
# nightly systemd timer runs: pg_dump -> age -> rclone to B2/OCI, GFS-pruned
# (ADR-062). Runtime lives on the Ansible-managed VM (no Coolify), so this SSHes
# in as the deploy user and runs the backup script with its EnvironmentFile.
# Set the SSH target: make backup-now BACKUP_SSH=deploy@vm
backup-now: ## Trigger an on-demand PG-app backup on the VM (needs BACKUP_SSH=user@host)
	@test -n "$(BACKUP_SSH)" || { echo "Usage: make backup-now BACKUP_SSH=user@host"; exit 1; }
	@ssh $(BACKUP_SSH) 'set -a && . /etc/bike-trip-planner/backup/backup.env && /usr/local/bin/btp-backup.sh'

# Restore test (docs/runbooks/backup-restore.md): fetch a dump, decrypt it, restore it
# into a throwaway PostGIS container, check it holds users. Runs HERE, not on the VM:
# it needs the age private key, which never goes to the VM. Needs age, rclone, docker.
backup-restore-test: ## Restore the newest (or OBJECT=<tier>/<name>) backup into a throwaway container (needs AGE_IDENTITY=<key file>)
	@test -n "$(AGE_IDENTITY)" || { echo "Usage: make backup-restore-test AGE_IDENTITY=<age key file> [BACKUP_REMOTE=b2:btp-backups] [OBJECT=daily/<name>]"; exit 1; }
	@AGE_IDENTITY="$(AGE_IDENTITY)" BACKUP_REMOTE="$(BACKUP_REMOTE)" ./scripts/backup-restore-test.sh $(OBJECT)

## --- 🗄️ Database ---
migration: ## Generate a Doctrine migration
	@docker compose exec php bin/console doctrine:migrations:diff

migrate: ## Run Doctrine migrations
	@docker compose exec php bin/console doctrine:migrations:migrate --no-interaction

db-create: ## Create the database
	@docker compose exec php bin/console doctrine:database:create --if-not-exists

fixtures: ## Load Foundry dev fixtures
	@docker compose exec php bin/console foundry:load-stories --no-interaction

perf-db-report: ## Show the slowest Postgres statements and Redis commands
	@echo "── Postgres: top 20 statements by total time ──"
	@docker compose exec -T database psql -U "$${DATABASE_USERNAME:-app}" -d "$${DATABASE_NAME:-bike_trip_planner}" -P pager=off -c \
		"SELECT round(total_exec_time::numeric, 1) AS total_ms, calls, round(mean_exec_time::numeric, 2) AS mean_ms, left(query, 110) AS query \
		 FROM pg_stat_statements ORDER BY total_exec_time DESC LIMIT 20;"
	@echo "── Redis: last 25 slow commands (>10 ms) ──"
	@docker compose exec -T redis redis-cli --no-raw SLOWLOG GET 25

## --- 💻 Interactive Shells ---
php-shell: ## Open a bash shell inside the PHP container
	@docker compose exec php bash

pwa-shell: ## Open a bash shell inside the Next.js container
	@docker compose exec pwa ash

## --- 💻 Tooling ---
openapigen: ## Generate OpenAPI
	@docker compose run --rm --no-deps php bin/console api:openapi:export > pwa/openapi.json
	@docker compose run --rm --no-deps php bin/console api:openapi:export --yaml > pwa/openapi.yaml

typegen: openapigen ## Run Typegen
	@docker compose run --rm --no-deps -w /srv/app/pwa pwa npm run typegen

cache-pool-clear: ## Clear API cache pool
	@docker compose exec php bin/console cache:pool:clear --all

cache-clear: cache-pool-clear ## Alias for cache-pool-clear

flush-queue: ## Stop workers, clear all Messenger queues, and purge trip state cache
	@docker compose exec php bin/console messenger:stop-workers
	@# Workers receive a stop signal and finish their current message before exiting.
	@# Redis visibility timeouts prevent double-processing of in-flight messages.
	@docker compose exec php bin/console app:messenger:clear --all
	@docker compose exec php bin/console cache:pool:clear cache.trip_state
