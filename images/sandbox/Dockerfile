# syntax=docker/dockerfile:1
FROM elixir:1.20.5-otp-28-slim AS build
WORKDIR /src
ENV MIX_ENV=prod
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends git ca-certificates  >/dev/null
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
COPY config config
COPY apps/protocol/mix.exs apps/protocol/mix.exs
COPY apps/command_server/mix.exs apps/command_server/mix.exs
RUN mix deps.get --only prod && mix deps.compile
COPY apps/protocol apps/protocol
COPY apps/command_server apps/command_server
RUN mix compile --warnings-as-errors && mix release command_server

FROM node:26.15.1-trixie-slim AS node

FROM python:3.14-slim-trixie
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends git curl ca-certificates build-essential perl procps libncurses6 >/dev/null && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir --root-user-action=ignore pip-tools==7.7.0
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx
COPY --from=build /src/_build/prod/rel/command_server /opt/command_server
RUN useradd -u 10001 -m work
ENV RELEASE_DISTRIBUTION=none RELEASE_TMP=/tmp/release LANG=C.UTF-8 HOME=/home/work
ENV ERL_FLAGS="+sbwt none +sbwtdcpu none +sbwtdio none"
USER 10001
CMD ["/opt/command_server/bin/command_server", "start"]
