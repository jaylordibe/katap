# Secrets and settings for component __C__ (laravel-api), generated ONCE by
# `katap secrets`. Each line is KEY=GENERATOR; see the generator list in bin/katap.
# [app] is the API's environment (<component>.env); [db] is read only by the
# database container (<component>.db.env) and [redis] only by Redis
# (<component>.redis.env).
#
# Everything marked `required` must be filled in on the host before the first
# deploy: `katap deploy` refuses while one is empty. `frontend:url` and
# `frontend:origins` come from the project's one frontend component (frontend=true in its .conf) with
# domains (https://<its first domain>, and every domain); with none or several
# they are `required` too. Anything else the application
# reads (mail credentials, storage, HORIZON_DASHBOARD_EMAILS, ...) is added to the
# generated file by hand; see the application's DEPLOYMENT.md §4.

[db]
POSTGRES_PASSWORD=hex:32
# The application's database and role, made once at the database's first start;
# backup and restore read them. Never change them after the first deploy.
APP_DB_NAME=literal:app
APP_DB_USER=literal:app
APP_DB_PASSWORD=hex:32

[redis]
REDIS_PASSWORD=hex:32
REDISCLI_AUTH=same:REDIS_PASSWORD

[app]
APP_NAME=literal:{project}
APP_ENV=literal:production
APP_DEBUG=literal:false
APP_KEY=laravel-key
APP_URL=literal:https://{domain}
APP_DOMAIN=literal:{domain}
APP_FRONTEND_URL=frontend:url
CORS_ALLOWED_ORIGINS=frontend:origins
LOG_CHANNEL=literal:stderr
DB_CONNECTION=literal:pgsql
DB_HOST=literal:__C__-db
DB_PORT=literal:5432
DB_DATABASE=same:APP_DB_NAME
DB_USERNAME=same:APP_DB_USER
DB_PASSWORD=same:APP_DB_PASSWORD
# Encrypted on the project network. `require` does not verify the self-signed
# server certificate; the link never leaves this host.
DB_SSLMODE=literal:require
REDIS_HOST=literal:__C__-redis
REDIS_PORT=literal:6379
REDIS_PASSWORD=same:REDIS_PASSWORD
CACHE_STORE=literal:redis
QUEUE_CONNECTION=literal:redis
SESSION_DRIVER=literal:redis
# The proxy hops whose X-Forwarded-For is believed: the edge's address on this
# project's network, and the fixed addresses of the project's server-rendered web
# apps, comma-separated, kept current by every `katap apply` (docs/reference.md,
# "Trusted proxies"). The base image's nginx takes the client address from
# X-Forwarded-For only when the request comes from one of them, and refuses a /0
# network at start.
TRUSTED_PROXIES=literal:{trusted_proxies}
PASSPORT_PRIVATE_KEY=rsa-private:passport
PASSPORT_PUBLIC_KEY=rsa-public:passport
MAIL_MAILER=required
MAIL_FROM_ADDRESS=required
