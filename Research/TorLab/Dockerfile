# Build only the isolated experiment. Do not copy any Atlas sources, profiles or keys.
FROM python:3.12-slim-trixie
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
# Deny package post-install service startup. Only Chutney should start Tor.
RUN printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates git tor \
    && command -v tor && command -v tor-gencert && rm -rf /var/lib/apt/lists/*

# Upstream snapshot of the no-exit hs-v3-min topology and matching CLI.
RUN set -eu; ref=379b689e3b6cea2b43cb451c116c3c7b79a0e5c8; \
    git init -q /tmp/chutney; \
    git -C /tmp/chutney fetch --depth=1 https://gitlab.torproject.org/tpo/core/chutney.git "$ref"; \
    git -C /tmp/chutney checkout -q --detach "$ref"; \
    python3 -m pip install --no-cache-dir /tmp/chutney; \
    rm -rf /tmp/chutney

WORKDIR /lab
COPY lab.py test_lab.py ./
USER nobody:nogroup
RUN --network=none python3 -m unittest -v && python3 lab.py --check
ENTRYPOINT ["python3", "/lab/lab.py"]
