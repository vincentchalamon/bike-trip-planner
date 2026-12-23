#syntax=docker/dockerfile:1

# Adapted from https://github.com/dunglas/symfony-docker


# Versions
# FrankenPHP v1.14.2 / PHP 8.5.14 / Caddy v2.11.9. The upstream binary already embeds
# dunglas/mercure/caddy v1.1.x (Mercure protocol 1.0), so the custom xcaddy build that
# pinned mercure v1.0.0 and Caddy v2.11.4 (caddyserver/caddy#8101, fixed in v2.11.7)
# is gone.
FROM docker.io/dunglas/frankenphp:1-php8.5@sha256:b4d48156eddb8f24b56b27f19d046745d2b27c7a576f2d762c31d02937361e93 AS frankenphp_upstream


# The different stages of this Dockerfile are meant to be built into separate images
# https://docs.docker.com/develop/develop-images/multistage-build/#stop-at-a-specific-build-stage
# https://docs.docker.com/compose/compose-file/#target


# Base FrankenPHP image
FROM frankenphp_upstream AS frankenphp_base

WORKDIR /app

# persistent / runtime deps
# hadolint ignore=DL3008
RUN apt-get update && apt-get install --no-install-recommends -y \
	acl \
	file \
	gettext \
	procps \
	zip \
	&& rm -rf /var/lib/apt/lists/*

RUN set -eux; \
	install-php-extensions \
		apcu \
		bcmath \
		intl \
		opcache \
		zip \
	;

###> recipes ###
###> doctrine/doctrine-bundle ###
# redis is pinned: unpinned, install-php-extensions 2.13.4 answers PECL's 6.4.0 prompts as
# if it were 6.3.0 and the build fails (mlocati/docker-php-extension-installer#1414).
RUN set -eux; \
	install-php-extensions pdo_pgsql redis-6.4.0 xmlreader
###< doctrine/doctrine-bundle ###
###< recipes ###

COPY --link .docker/php/conf.d/10-app.ini $PHP_INI_DIR/conf.d/zz-app.ini
COPY --link --chmod=755 .docker/php/docker-entrypoint.sh /usr/local/bin/docker-entrypoint
COPY --link .docker/php/Caddyfile /etc/frankenphp/Caddyfile

ENTRYPOINT ["docker-entrypoint"]

# The Caddy admin API (and its :2019/metrics) is off (Caddyfile, SEC-19). Every
# service running this image defines its own healthcheck in compose.yaml
# (php: /api/healthz, worker: the consumer process).
HEALTHCHECK NONE
CMD [ "frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile" ]

# Dev FrankenPHP image: development tools belong here, never in frankenphp_base, which
# prod is built from.
FROM frankenphp_base AS frankenphp_dev

# https://getcomposer.org/doc/03-cli.md#composer-allow-superuser
ENV COMPOSER_ALLOW_SUPERUSER=1

ENV APP_ENV=dev
ENV XDEBUG_MODE=off
ENV FRANKENPHP_WORKER_CONFIG=watch
VOLUME /app/var/

# hadolint ignore=DL3008
RUN apt-get update && apt-get install --no-install-recommends -y git \
	&& rm -rf /var/lib/apt/lists/*

RUN mv "$PHP_INI_DIR/php.ini-development" "$PHP_INI_DIR/php.ini"

RUN set -eux; \
	install-php-extensions \
		@composer \
		xdebug \
	;

COPY --link .docker/php/conf.d/20-app.dev.ini $PHP_INI_DIR/conf.d/zz-app.dev.ini

CMD [ "frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile", "--watch" ]

# Builds the prod application, so that Composer stays out of the prod image
FROM frankenphp_base AS frankenphp_prod_builder

ENV APP_ENV=prod
ENV COMPOSER_ALLOW_SUPERUSER=1

RUN install-php-extensions @composer \
	&& mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

COPY --link .docker/php/conf.d/20-app.prod.ini $PHP_INI_DIR/conf.d/zz-app.prod.ini

# prevent the reinstallation of vendors at every changes in the source code
COPY --link api/composer.* api/symfony.* ./
RUN set -eux; \
	composer install --no-cache --prefer-dist --no-dev --no-autoloader --no-scripts --no-progress

# copy sources
COPY --link api/. ./
RUN rm -Rf .docker/php/

RUN set -eux; \
	mkdir -p var/cache var/log; \
	composer dump-autoload --classmap-authoritative --no-dev; \
	composer dump-env prod; \
	composer run-script --no-dev post-install-cmd; \
	chmod +x bin/console; sync

# Prod FrankenPHP image
FROM frankenphp_base AS frankenphp_prod

ENV APP_ENV=prod
# Default to running Doctrine migrations at boot in prod (see ADR-032).
ENV MIGRATIONS_ON_BOOT=true

RUN mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini"

COPY --link .docker/php/conf.d/20-app.prod.ini $PHP_INI_DIR/conf.d/zz-app.prod.ini
COPY --link --chmod=755 .docker/php/entrypoint.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["entrypoint.sh"]
CMD [ "frankenphp", "run", "--config", "/etc/frankenphp/Caddyfile" ]

COPY --from=frankenphp_prod_builder --link /app/. ./
