# PostgreSQL + PostGIS for the app and the reference database (ADR-040, ADR-060).
#
# Ours because postgis/postgis only publishes amd64, and production runs on arm64.
# Published by .github/workflows/postgis-image.yml.
FROM postgres:19-trixie@sha256:a3b48114862b375a73475637947e96ac529f8833eb805f85e9b3c7257e5f03e8

# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends postgresql-19-postgis-3 \
    && rm -rf /var/lib/apt/lists/*

# PostgreSQL's own collation rather than glibc's: a glibc upgrade in the base image could
# otherwise change the sort order under existing text indexes and corrupt them.
ENV POSTGRES_INITDB_ARGS="--locale-provider=builtin --builtin-locale=C.UTF-8"

COPY .docker/postgis/10-postgis.sql /docker-entrypoint-initdb.d/
