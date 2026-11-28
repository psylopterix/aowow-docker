#!/bin/sh
set -e

# Sync updated AoWoW application files from image into persistent volume without clobbering user data
if [ -d /usr/src/aowow ] && [ ! -f /var/www/html/.dev-mount ]; then
    tar -C /usr/src/aowow \
        --exclude='./config/config.php' \
        --exclude='./cache/*' \
        --exclude='./datasets/*' \
        --exclude='./setup/mpqdata/*' \
        --exclude='./static/uploads/*' \
        --exclude='./static/images/wow/*' \
        --exclude='./static/js/*' \
        --exclude='./static/widgets/*' \
        --exclude='./static/download/*' \
        -cf - . | tar -C /var/www/html -xf -
fi

for dir in cache config datasets static/download static/widgets static/js static/uploads static/images/wow; do
    mkdir -p "/var/www/html/$dir"
done

chown -R www-data:www-data \
    /var/www/html/cache \
    /var/www/html/config \
    /var/www/html/datasets \
    /var/www/html/static/download \
    /var/www/html/static/widgets \
    /var/www/html/static/js \
    /var/www/html/static/uploads \
    /var/www/html/static/images/wow 2>/dev/null || true

chmod -R ug+rwX,o=rX \
    /var/www/html/cache \
    /var/www/html/datasets \
    /var/www/html/static/download \
    /var/www/html/static/widgets \
    /var/www/html/static/js \
    /var/www/html/static/uploads \
    /var/www/html/static/images/wow 2>/dev/null || true

chmod -R ug+rwX,o= /var/www/html/config 2>/dev/null || true

exec docker-php-entrypoint "$@"
