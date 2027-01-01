FROM ruby:3.4-alpine
WORKDIR /app
RUN apk add --no-cache build-base
ENV RACK_ENV=production PORT=8080
COPY Gemfile Gemfile.lock ./
RUN bundle config set --local without 'development test' && bundle install
COPY . .
RUN adduser -S app && chown -R app /app
USER app
EXPOSE 8080
CMD if [ -f config.ru ]; then exec bundle exec rackup -o 0.0.0.0 -p $PORT; else exec bundle exec ruby app.rb -o 0.0.0.0 -p $PORT; fi
