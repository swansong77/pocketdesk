ARG BUILD_FROM=ghcr.io/home-assistant/aarch64-base-debian:bookworm
FROM rust:1.84-bookworm AS builder

ARG POCKETDESK_REF=main
ARG POCKETDESK_REPO=https://github.com/swansong77/pocketdesk.git

RUN apt-get update && apt-get install -y --no-install-recommends \
      build-essential \
      ca-certificates \
      cmake \
      git \
      nasm \
      pkg-config \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src/pocketdesk
RUN git init \
    && git remote add origin "${POCKETDESK_REPO}" \
    && git fetch --depth 1 origin "${POCKETDESK_REF}" \
    && git checkout --detach FETCH_HEAD
WORKDIR /src/pocketdesk/host
RUN cargo build --release -p pd-agent

FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates \
      jq \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /src/pocketdesk/host/target/release/pd-agent /usr/local/bin/pd-agent
COPY run.sh /run.sh
RUN chmod 755 /usr/local/bin/pd-agent /run.sh

CMD ["/run.sh"]
