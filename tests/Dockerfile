# Test image: Debian + curl. Used by tests/run.sh
FROM debian:stable-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates >/dev/null \
    && rm -rf /var/lib/apt/lists/*
