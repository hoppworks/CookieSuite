# syntax=docker/dockerfile:1
ARG PHP_VERSION=8.4
FROM php:${PHP_VERSION}-apache-bookworm AS php-base
WORKDIR /app
RUN apt-get update \
    && apt-get install -y --no-install-recommends libpq-dev libpq5 \
    && docker-php-ext-install -j"$(nproc)" pdo_pgsql opcache \
    && apt-get purge -y --auto-remove libpq-dev \
    && rm -rf /var/lib/apt/lists/*

FROM node:22-bookworm-slim AS assets
WORKDIR /build
# A source edit can rebuild assets without reinstalling the locked packages.
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --no-audit --no-fund
COPY vite.config.js ./
COPY resources ./resources
COPY public ./public
RUN npm run build

FROM composer:2 AS composer-bin
FROM php-base AS composer-base
COPY --from=composer-bin /usr/bin/composer /usr/local/bin/composer
RUN apt-get update \
    && apt-get install -y --no-install-recommends unzip \
    && rm -rf /var/lib/apt/lists/*
COPY composer.json composer.lock ./
ENV COMPOSER_ALLOW_SUPERUSER=1 COMPOSER_CACHE_DIR=/composer-cache

FROM composer-base AS vendor-test
RUN --mount=type=cache,target=/composer-cache \
    composer install --prefer-dist --no-interaction --no-progress --no-scripts

FROM composer-base AS vendor-production
RUN --mount=type=cache,target=/composer-cache \
    composer install --no-dev --prefer-dist --no-interaction --no-progress --no-scripts

FROM php-base AS app-files
COPY artisan ./
COPY app ./app
COPY bootstrap ./bootstrap
COPY config ./config
COPY database ./database
COPY public ./public
COPY resources ./resources
COPY routes ./routes
COPY --from=assets /build/public/build ./public/build
COPY docker/apache.conf /etc/apache2/sites-available/000-default.conf
COPY docker/entrypoint.sh /usr/local/bin/cookiecraft-entrypoint
RUN a2enmod rewrite \
    && install -d -o www-data -g www-data -m 0770 \
        bootstrap/cache storage/app/private storage/app/public \
        storage/framework/cache/data storage/framework/sessions \
        storage/framework/testing storage/framework/views storage/logs \
    && mv "$PHP_INI_DIR/php.ini-production" "$PHP_INI_DIR/php.ini" \
    && printf 'opcache.validate_timestamps=0\n' > "$PHP_INI_DIR/conf.d/app-opcache.ini"

# /up measures Laravel startup. GET / separately checks whether Laravel can read cookies.
HEALTHCHECK --interval=3s --timeout=2s --start-period=10s --retries=8 \
    CMD curl --fail --silent --max-time 1 --output /dev/null http://127.0.0.1/up
ENTRYPOINT ["cookiecraft-entrypoint"]
CMD ["apache2-foreground"]

FROM app-files AS test
COPY --from=vendor-test /app/vendor ./vendor
COPY phpunit.xml ./
COPY tests ./tests

FROM app-files AS production
COPY --from=vendor-production /app/vendor ./vendor
