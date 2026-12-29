FROM elixir:1.20.5-otp-28-slim AS build
WORKDIR /src
ENV MIX_ENV=prod
RUN apt-get update -qq && apt-get install -y -qq git ca-certificates >/dev/null
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock* ./
RUN mix deps.get && mix deps.compile
COPY lib lib
RUN mix compile --warnings-as-errors && mix release

FROM node:26.15.1-trixie-slim AS node

FROM python:3.14-slim-trixie AS sandbox
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends git curl build-essential libncurses6 >/dev/null && rm -rf /var/lib/apt/lists/*
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
COPY --from=build /src/_build/prod/rel/spike /opt/spike
RUN useradd -u 10001 -m work && mkdir -p /home/work && chown work /home/work
ENV SPIKE_ROLE=sandbox RELEASE_TMP=/tmp/release RELEASE_DISTRIBUTION=none LANG=C.UTF-8 HOME=/home/work
USER 10001
CMD ["/opt/spike/bin/spike", "start"]

FROM debian:trixie-slim AS runner
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends git ca-certificates libssl3t64 libncurses6 libstdc++6 >/dev/null && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/_build/prod/rel/spike /opt/spike
RUN useradd -u 10001 -m work
ENV SPIKE_ROLE=runner RELEASE_TMP=/tmp/release RELEASE_DISTRIBUTION=none LANG=C.UTF-8 HOME=/home/work
USER 10001
CMD ["/opt/spike/bin/spike", "start"]
