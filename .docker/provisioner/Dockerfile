# Stage 1: Composer dependencies
FROM php:8.6-cli-bookworm@sha256:3afec3b5a1050347a82a9eeaafe48c707a1e877c4413f6d2867120e58b209df8 AS deps

# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
    	git \
    	osmium-tool \
    	unzip \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2@sha256:e9b7acaf51666397cca0df2e570b7e1bf01a3bb8154737244025b6e215baaa0e /usr/bin/composer /usr/bin/composer

WORKDIR /app
COPY provisioner/composer.json provisioner/composer.lock ./
RUN composer install --no-cache --prefer-dist --no-dev --no-autoloader --no-scripts
COPY provisioner/ ./
RUN composer dump-autoload --classmap-authoritative --no-dev

# Stage 2: Dev (sources bind-mounted via compose.yaml)
# On PHP 8.5 while prod is on 8.6: Xdebug 3.5.3 refuses PHP 8.6 at configure time, and
# `make coverage` needs it. Move to 8.6 once Xdebug supports it (ADR-071).
FROM php:8.5-cli-bookworm@sha256:a46a30aa1caf32c10565e24aba8c311842c48befea929bfe8881f4aaa6dd056d AS dev

# osm2pgsql + postgresql-client (psql) drive the Tier-1 PostGIS import (ADR-040).
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
    	osmium-tool \
    	osm2pgsql \
    	postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# zip drives the DataTourisme flux import (ext-zip → ZipArchive). xdebug enables
# `make coverage`/`coverage-ci` on the provisioner leg (same driver as the php dev
# image), off by default so normal `make test-php` is unaffected; the coverage
# targets set XDEBUG_MODE=coverage per run.
ADD --checksum=sha256:2f9a863fcf606b8180893334724f6bd5cb1581fbbe168d433432334d250b3161 \
    --chmod=0755 https://github.com/mlocati/docker-php-extension-installer/releases/download/2.13.4/install-php-extensions /usr/local/bin/
RUN install-php-extensions xdebug zip
ENV XDEBUG_MODE=off
# CI runs in this image as root, where Composer disables plugins by default.
ENV COMPOSER_ALLOW_SUPERUSER=1

COPY --from=composer:2@sha256:e9b7acaf51666397cca0df2e570b7e1bf01a3bb8154737244025b6e215baaa0e /usr/bin/composer /usr/bin/composer

WORKDIR /app

# Reference schema + entrypoint (ADR-060). Baked under /opt/btp so the dev bind
# mount of ./provisioner over /app cannot shadow it. The entrypoint applies the
# schema to PG-référence before running bin/provision.
COPY api/migrations/schema/reference_schema.sql /opt/btp/reference_schema.sql
COPY .docker/provisioner/docker-entrypoint.sh /usr/local/bin/provisioner-entrypoint.sh
RUN chmod +x /usr/local/bin/provisioner-entrypoint.sh

# Cap PHP memory so a regression in the streaming/enrichment paths fails with a
# clean PHP fatal instead of a silent container OOM-kill (ADR-041 R4). osm2pgsql
# and psql run as separate processes, bounded by --cache and the DB config.
ENTRYPOINT ["/usr/local/bin/provisioner-entrypoint.sh"]

# Stage 3: Production
FROM php:8.6-cli-bookworm@sha256:3afec3b5a1050347a82a9eeaafe48c707a1e877c4413f6d2867120e58b209df8 AS prod

# osm2pgsql + postgresql-client (psql) drive the Tier-1 PostGIS import (ADR-040).
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
    	osmium-tool \
    	osm2pgsql \
    	postgresql-client \
    && rm -rf /var/lib/apt/lists/*

# zip drives the DataTourisme flux import (ext-zip → ZipArchive).
ADD --checksum=sha256:2f9a863fcf606b8180893334724f6bd5cb1581fbbe168d433432334d250b3161 \
    --chmod=0755 https://github.com/mlocati/docker-php-extension-installer/releases/download/2.13.4/install-php-extensions /usr/local/bin/
RUN install-php-extensions zip

WORKDIR /app
COPY --from=deps /app/ ./

# Reference schema + entrypoint (ADR-060): applied to PG-référence before the first
# import so the osm/tourism live tables exist. Same file the API reference migration
# runs in test/CI.
COPY api/migrations/schema/reference_schema.sql /opt/btp/reference_schema.sql
COPY .docker/provisioner/docker-entrypoint.sh /usr/local/bin/provisioner-entrypoint.sh
RUN chmod +x /usr/local/bin/provisioner-entrypoint.sh

# Cap PHP memory so a regression in the streaming/enrichment paths fails with a
# clean PHP fatal instead of a silent container OOM-kill (ADR-041 R4). osm2pgsql
# and psql run as separate processes, bounded by --cache and the DB config.
ENTRYPOINT ["/usr/local/bin/provisioner-entrypoint.sh"]
