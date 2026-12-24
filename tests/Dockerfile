# Test image: Debian + curl + whiptail + tmux. Used by tests/run.sh
FROM debian:stable-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates whiptail tmux >/dev/null \
    && rm -rf /var/lib/apt/lists/*
