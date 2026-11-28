#!/bin/sh
set -e

for dir in cache config datasets static/download static/widgets static/js static/uploads static/images/wow; do
    mkdir -p "/var/www/html/$dir"
done

chown -R www-data:www-data /var/www/html/cache /var/www/html/config /var/www/html/datasets 2>/dev/null || true
chmod -R ug+rwX,o=rX /var/www/html/cache /var/www/html/config /var/www/html/datasets 2>/dev/null || true

exec docker-php-entrypoint "$@"
