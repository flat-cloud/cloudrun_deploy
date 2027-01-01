FROM php:8.4-apache
ENV PORT=8080
RUN apt-get update \
 && apt-get install -y --no-install-recommends git unzip libzip-dev libicu-dev \
 && docker-php-ext-install pdo_mysql zip intl bcmath opcache \
 && a2enmod rewrite \
 && rm -rf /var/lib/apt/lists/* \
 && sed -ri 's!/var/www/html!/var/www/html/public!g' /etc/apache2/sites-available/000-default.conf /etc/apache2/apache2.conf \
 && sed -i 's/80/${PORT}/g' /etc/apache2/ports.conf /etc/apache2/sites-available/000-default.conf
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer
WORKDIR /var/www/html
COPY composer.json composer.lock ./
RUN composer install --no-dev --no-interaction --prefer-dist --no-scripts --no-autoloader
COPY . .
RUN composer dump-autoload --no-dev --optimize \
 && chown -R www-data:www-data storage bootstrap/cache
EXPOSE 8080
# Config is cached at start, not at build: Cloud Run supplies env vars and
# secrets only at run time, and a cached config ignores later values.
CMD php artisan config:cache && php artisan route:cache && chown -R www-data:www-data storage bootstrap/cache && exec apache2-foreground
