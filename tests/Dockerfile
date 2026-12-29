# Test image: Debian + the tools the tests need. Used by tests/run.sh
FROM debian:stable-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends curl ca-certificates whiptail tmux jq git gnupg sudo python3 procps iproute2 >/dev/null \
    && rm -rf /var/lib/apt/lists/*
