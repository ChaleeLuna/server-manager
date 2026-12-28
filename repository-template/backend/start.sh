#!/bin/sh
# Migrate the database (when there is one), then serve. A failed migration stops the
# container, so server-manager puts the version before it back.
set -e
if [ -n "$DATABASE_URL" ]; then alembic upgrade head; fi
# Only nginx talks to this port; its X-Forwarded-* headers give the real scheme.
exec uvicorn app.main:app --host 0.0.0.0 --port 8000 --proxy-headers --forwarded-allow-ips='*' "$@"
