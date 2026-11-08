-- The application's database, owned by its role and closed to every other role.
-- Run by postgres-init.sh at first start (db = APP_DB_NAME) and by `katap restore`,
-- which builds the restored copy beside the live one (db = <APP_DB_NAME>_restore).
CREATE DATABASE :"db" OWNER :"owner" ENCODING 'UTF8';
REVOKE CONNECT ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT ON DATABASE :"db" TO :"owner";
