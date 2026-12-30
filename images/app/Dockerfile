# syntax=docker/dockerfile:1
FROM elixir:1.20.5-otp-28-slim AS build
WORKDIR /src
ENV MIX_ENV=prod
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends git ca-certificates build-essential >/dev/null
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
COPY config config
COPY apps/protocol/mix.exs apps/protocol/mix.exs
COPY apps/pumphouse/mix.exs apps/pumphouse/mix.exs
RUN mix deps.get --only prod && mix deps.compile
COPY starter starter
COPY images/sandbox/dependency_files.yaml images/sandbox/dependency_files.yaml
COPY apps/protocol apps/protocol
COPY apps/pumphouse apps/pumphouse
RUN mix compile --warnings-as-errors && mix release pumphouse

FROM debian:trixie-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates libssl3t64 libncurses6 libstdc++6 >/dev/null && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/_build/prod/rel/pumphouse /opt/pumphouse
RUN useradd -u 10001 -m work
ENV RELEASE_DISTRIBUTION=none RELEASE_TMP=/tmp/release LANG=C.UTF-8 HOME=/tmp
# An idle program should use no processor time.
ENV ERL_FLAGS="+sbwt none +sbwtdcpu none +sbwtdio none"
USER 10001
CMD ["/opt/pumphouse/bin/pumphouse", "start"]
