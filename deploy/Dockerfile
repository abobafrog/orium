FROM rust:1.95.0-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY crates ./crates
ARG CARGO_BUILD_JOBS=2
RUN cargo build --locked --release -p zvyaz-relay --jobs "${CARGO_BUILD_JOBS}"

FROM ubuntu:24.04 AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libgcc-s1 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 zvyaz \
    && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin zvyaz \
    && install -d -m 0700 -o 10001 -g 10001 /var/lib/zvyaz
COPY --from=build /src/target/release/zvyaz-relay /usr/local/bin/zvyaz-relay
USER 10001:10001
WORKDIR /var/lib/zvyaz
VOLUME ["/var/lib/zvyaz"]
ENTRYPOINT ["/usr/local/bin/zvyaz-relay"]
CMD ["serve", "/var/lib/zvyaz/relay.sqlite", "127.0.0.1:9230"]
