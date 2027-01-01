FROM php:8.4-apache
ENV PORT=8080
# Apache reads ${PORT} when it starts.
RUN a2enmod rewrite \
 && sed -i 's/80/${PORT}/g' /etc/apache2/ports.conf /etc/apache2/sites-available/000-default.conf
COPY --chown=www-data:www-data . /var/www/html/
EXPOSE 8080
