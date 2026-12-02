# syntax=docker/dockerfile:1

# Multi-stage production Dockerfile for the ghp example application.
#
# In this monorepo, build with the repository root as context (see docker-compose.yml):
#   docker build -f example/Dockerfile -t ghp-example:latest .
#
# In a standalone business repository copied from example/ that requires a
# tagged release of github.com/sunnywoon/ghp in go.mod:
#   - Use build context "." (the business repo root)
#   - Remove the go.work and framework COPY lines below
#   - Run `go mod download` and `go build` directly in /src.

ARG GO_VERSION=1.27
ARG PHP_VERSION=8.6
ARG GHP_VERSION=dev

FROM golang:${GO_VERSION}-bookworm AS go-toolchain

FROM php:${PHP_VERSION}-zts-bookworm AS php-runtime
# Enable pdo_pgsql for the PHP PostgreSQL connection example.
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		ca-certificates \
		libpq5 \
		libpq-dev; \
	docker-php-ext-install -j"$(nproc)" pdo_pgsql; \
	apt-get purge -y --auto-remove libpq-dev; \
	rm -rf /var/lib/apt/lists/*

FROM php:${PHP_VERSION}-zts-bookworm AS builder
ARG GHP_VERSION

COPY --from=go-toolchain /usr/local/go /usr/local/go
ENV PATH=/usr/local/go/bin:${PATH}
ENV GOTOOLCHAIN=local

# Development headers and libraries needed to link CGO against libphp.so.
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		gcc \
		libc6-dev \
		libargon2-dev \
		libcurl4-openssl-dev \
		libonig-dev \
		libreadline-dev \
		libsodium-dev \
		libsqlite3-dev \
		libssl-dev \
		libxml2-dev \
		pkg-config \
		zlib1g-dev; \
	rm -rf /var/lib/apt/lists/*

WORKDIR /src

# Download dependencies for the workspace (framework + example).
COPY go.work go.mod go.sum ./
COPY example/go.mod ./example/
RUN cd /src/example && go mod download

# Copy framework module and example application sources.
COPY *.go ./
COPY db ./db
COPY internal ./internal
COPY phpcall ./phpcall
COPY phpext ./phpext
COPY example ./example

WORKDIR /src/example
RUN set -eux; \
	PHP_LIB_DIR="$(php-config --prefix)/lib"; \
	export CGO_ENABLED=1; \
	export CGO_CFLAGS="$(php-config --includes)"; \
	export CGO_LDFLAGS="-L${PHP_LIB_DIR} $(php-config --ldflags) $(php-config --libs)"; \
	go build \
		-tags=embedphp,nomercure,nowatcher \
		-ldflags="-s -w -X github.com/sunnywoon/ghp/example/app/phpext.Version=${GHP_VERSION}" \
		-o /out/ghp \
		./cmd/server

FROM php-runtime AS runner

WORKDIR /app

COPY --from=builder /out/ghp /usr/local/bin/ghp
COPY --from=builder /src/example/ghp.yaml /app/ghp.yaml

# embedphp extracts embedded public/ and php/ files to TMPDIR on startup.
RUN mkdir -p /tmp/ghp && chown -R www-data:www-data /app /tmp/ghp

ENV GHP_ADDR=:8080
ENV TMPDIR=/tmp/ghp
ENV GODEBUG=cgocheck=0

USER www-data
EXPOSE 8080

HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
	CMD php -r 'exit(@file_get_contents("http://127.0.0.1:8080/api/health") === false ? 1 : 0);'

ENTRYPOINT ["/usr/local/bin/ghp"]
