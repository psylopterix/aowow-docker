# ==========================================
# Stage 1: Clone AoWoW source
# ==========================================
FROM alpine:3.21 AS builder

ARG AOWOW_REPO=https://github.com/azerothcore/aowow.git
ARG AOWOW_BRANCH=master

RUN apk add --no-cache git \
    && git clone --depth 1 --branch "${AOWOW_BRANCH}" "${AOWOW_REPO}" /aowow-src \
    && rm -rf /aowow-src/.git

# ==========================================
# Stage 2: PHP 8.4 + Apache runtime
# ==========================================
FROM php:8.4-apache

RUN apt-get update && apt-get install -y --no-install-recommends \
    libpng-dev \
    libjpeg-dev \
    libfreetype6-dev \
    libxml2-dev \
    libicu-dev \
    libgmp-dev \
    default-mysql-client \
    unzip \
    && docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install mysqli gd simplexml xml intl gmp \
    && rm -rf /var/lib/apt/lists/*

COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

RUN a2enmod rewrite access_compat setenvif headers \
    && printf "SetEnvIf X-Forwarded-Proto \"https\" HTTPS=on\n" > /etc/apache2/conf-available/reverse-proxy-https.conf \
    && a2enconf reverse-proxy-https

COPY opcache.ini /usr/local/etc/php/conf.d/opcache-recommended.ini
COPY docker-entrypoint.sh /usr/local/bin/aowow-entrypoint.sh
COPY aowow-setup /usr/local/bin/aowow-setup
RUN chmod +x /usr/local/bin/aowow-entrypoint.sh /usr/local/bin/aowow-setup

COPY --from=builder /aowow-src /aowow-src
COPY patch-locale.php /tmp/patch-locale.php
RUN php /tmp/patch-locale.php && rm -f /tmp/patch-locale.php
RUN if [ -f /aowow-src/composer.json ]; then \
        cd /aowow-src \
        && composer install --no-dev --no-interaction --prefer-dist; \
    fi

RUN mkdir -p /usr/src/aowow \
    && cp -a /aowow-src/. /usr/src/aowow/ \
    && cp -a /aowow-src/. /var/www/html/ \
    && rm -rf /aowow-src \
    && chown -R www-data:www-data /usr/src/aowow /var/www/html

ENTRYPOINT ["aowow-entrypoint.sh"]
CMD ["apache2-foreground"]
