# The nginx image fills in ${PORT} when it starts, and runs without root.
FROM nginxinc/nginx-unprivileged:stable-alpine
ENV PORT=8080
USER root
RUN mkdir -p /etc/nginx/templates \
 && printf 'server {\n  listen ${PORT};\n  root /usr/share/nginx/html;\n}\n' > /etc/nginx/templates/default.conf.template
USER 101
COPY . /usr/share/nginx/html
EXPOSE 8080
