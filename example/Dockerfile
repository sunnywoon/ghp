# syntax=docker/dockerfile:1

# Build the application with its directory as the context (see docker-compose.yml).
# Provide the github_token BuildKit secret to fetch the private Go dependency.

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
ENV GOPRIVATE=github.com/sunnywoon/ghp

# Development headers and libraries needed to link CGO against libphp.so.
RUN set -eux; \
	apt-get update; \
	apt-get install -y --no-install-recommends \
		gcc \
		git \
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

COPY . .

RUN --mount=type=secret,id=github_token,required=true set -eu; \
	export GIT_CONFIG_COUNT=1; \
	export GIT_CONFIG_KEY_0=http.https://github.com/.extraHeader; \
	github_auth="$(printf 'x-access-token:%s' "$(cat /run/secrets/github_token)" | base64 -w0)"; \
	export GIT_CONFIG_VALUE_0="Authorization: Basic ${github_auth}"; \
	PHP_LIB_DIR="$(php-config --prefix)/lib"; \
	export CGO_ENABLED=1; \
	export CGO_CFLAGS="$(php-config --includes)"; \
	export CGO_LDFLAGS="-L${PHP_LIB_DIR} $(php-config --ldflags) $(php-config --libs)"; \
	go build -mod=mod \
		-tags=embedphp,nomercure,nowatcher \
		-ldflags="-s -w -X github.com/sunnywoon/ghp/example/app/phpext.Version=${GHP_VERSION}" \
		-o /out/ghp-example \
		./cmd/server

FROM php-runtime AS runner

WORKDIR /app

COPY --from=builder /out/ghp-example /usr/local/bin/ghp-example
COPY --from=builder /src/ghp.yaml /app/ghp.yaml

# embedphp extracts embedded public/ and php/ files to TMPDIR on startup.
RUN mkdir -p /tmp/ghp && chown -R www-data:www-data /app /tmp/ghp

ENV GHP_ADDR=:8080
ENV TMPDIR=/tmp/ghp
ENV GODEBUG=cgocheck=0

USER www-data
EXPOSE 8080

HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
	CMD php -r 'exit(@file_get_contents("http://127.0.0.1:8080/api/health") === false ? 1 : 0);'

ENTRYPOINT ["/usr/local/bin/ghp-example"]
