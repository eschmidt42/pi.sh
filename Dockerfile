# This image runs as root intentionally because workspace and agent-home are volumes owned by root, e.g. /root/.pi/agent.
FROM ghcr.io/astral-sh/uv:0.11.19@sha256:3d868e555f8f1dbc324afa005066cd11e1053fc4743b9808ca8025283e65efa5 as uv

FROM node:24-bookworm-slim@sha256:53c0a90ba2b3b390c30ebc07cdf29d460efafb0edc685c6e7c0f25a5b9ba3a5f

RUN apt-get update \
  && apt-get install -y --no-install-recommends bash ca-certificates git ripgrep fd-find \
  && ln -s "$(which fdfind)" /usr/local/bin/fd \
  && rm -rf /var/lib/apt/lists/*
ARG PI_AGENT_VERSION=0.80.2
RUN npm install -g --ignore-scripts @earendil-works/pi-coding-agent@${PI_AGENT_VERSION}

COPY --from=uv /uv /uvx /usr/local/bin/

WORKDIR /workspace
ENTRYPOINT ["pi"]
