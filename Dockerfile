FROM elixir:1.20.5-otp-29-slim AS toolchain
WORKDIR /build
ENV MIX_ENV=prod
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates build-essential git \
    && rm -rf /var/lib/apt/lists/*
RUN mix local.hex --force && mix local.rebar --force

FROM toolchain AS test
RUN DEBIAN_FRONTEND=noninteractive apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      postgresql imagemagick qrencode poppler-utils tesseract-ocr-eng tesseract-ocr util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && cp -r /root/.mix /var/lib/postgresql/ \
    && chown -R postgres:postgres /var/lib/postgresql/.mix /build
ENV MIX_ENV=test HOME=/var/lib/postgresql
USER postgres
COPY mix.exs mix.lock ./
COPY config/config.exs config/test.exs config/
RUN mix deps.get --only test --check-locked && mix deps.compile
COPY .formatter.exs ./
COPY config config
COPY bin bin
COPY priv priv
COPY lib lib
COPY test test
COPY --chmod=755 docker/test /usr/local/bin/square-test
CMD ["square-test"]

FROM toolchain AS build
COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod --check-locked && mix deps.compile
RUN mix assets.setup
COPY priv priv
COPY lib lib
COPY assets assets
RUN mix compile --warnings-as-errors && mix assets.deploy
COPY config/runtime.exs config/
RUN mix release

FROM debian:trixie-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl libstdc++6 libncurses6 libssl3t64 imagemagick qrencode \
    poppler-utils tesseract-ocr-eng tesseract-ocr util-linux \
    && rm -rf /var/lib/apt/lists/* \
    && command -v magick \
    && useradd --system --home-dir /data --uid 10001 square \
    && install -d -o square -g square /data /data/photos
WORKDIR /app
ENV LANG=C.UTF-8 HOME=/data SQUARE_PHOTO_DIR=/data/photos PHX_SERVER=true PORT=4000
COPY --from=build /build/_build/prod/rel/square/ ./
COPY --chmod=755 docker/entrypoint /app/bin/entrypoint
USER square
EXPOSE 4000
ENTRYPOINT ["/app/bin/entrypoint"]
CMD ["start"]
