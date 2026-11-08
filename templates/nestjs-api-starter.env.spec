# Secrets and settings for component __C__ (nestjs-api), generated ONCE by
# `katap secrets`. The application validates its environment at boot and refuses to
# start in production with anything missing; the full list, with what each value
# means, is nestjs-api's docs/deployment/README.md. Fill every `required` value on
# the host before the first deploy: `katap deploy` refuses while one is empty.
# `frontend:url` and `frontend:origins` come from the project's one frontend (a spa,
# a node-ssr, or a service with "frontend": true) with domains; with none or several they are `required` too.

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
NODE_ENV=literal:production
PORT=literal:3000
API_BASE_URL=literal:https://{domain}/api
WEB_BASE_URL=frontend:url
CORS_ORIGIN=frontend:origins
# The project's name: namespaces the application's Redis keys, and the issuer
# and audience of its tokens.
SERVICE_NAME=literal:{project}
# The connection DATABASE_URL names, piece by piece: the application validates both.
DB_USER=same:APP_DB_USER
DB_PASSWORD=same:APP_DB_PASSWORD
DB_HOST=literal:__C__-db
DB_PORT=literal:5432
DB_NAME=same:APP_DB_NAME
DATABASE_URL=literal:postgresql://{secret:APP_DB_USER}:{secret:APP_DB_PASSWORD}@__C__-db:5432/{secret:APP_DB_NAME}?schema=public
REDIS_HOST=literal:__C__-redis
REDIS_PORT=literal:6379
REDIS_PASSWORD=same:REDIS_PASSWORD
REDIS_URL=literal:redis://default:{secret:REDIS_PASSWORD}@__C__-redis:6379
JWT_SECRET=hex:48
# The proxy hops whose X-Forwarded-For is believed: the edge's address on this
# project's network, and the fixed addresses of the project's server-rendered web
# apps. Kept current by every `katap apply` (docs/reference.md, "Trusted proxies").
TRUST_PROXY=literal:{trusted_proxies}
# Cloudflare's headers are trustworthy only when the edge admits nothing else.
TRUST_CLOUDFLARE_HEADERS=literal:{cloudflare}
EMAIL_PROVIDER=required
EMAIL_FROM=required
SMS_PROVIDER=required
STORAGE_PROVIDER=required
TURNSTILE_WEB_SECRET=required
TURNSTILE_MOBILE_SECRET=required
SEED_ADMIN_EMAIL=required
SEED_ADMIN_PASSWORD=hex:24
SEED_USER_EMAIL=required
SEED_USER_PASSWORD=hex:24
