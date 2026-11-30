# syntax=docker/dockerfile:1
#
# FIM backend image for LOCAL DEVELOPMENT ONLY (docker compose up).
# The production server does not use Docker: FIM runs there as the systemd
# service installed by deploy/install.sh. Do not deploy this image.

FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/fim ./cmd/server \
 && CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /out/fim-verify ./cmd/verify

FROM alpine:3.22
RUN addgroup -S fim && adduser -S -G fim -H fim \
 && mkdir -p /data /watch \
 && chown fim:fim /data /watch
COPY --from=build /out/fim /out/fim-verify /usr/local/bin/
COPY --chmod=0755 docker/entrypoint.sh /usr/local/bin/fim-entrypoint
# The sample site becomes the content of the watch volume on first start.
COPY --chown=fim:fim scripts/demo-site/ /watch/
USER fim
ENV FIM_CONFIG_PATH=/data/config.json \
    FIM_SERVER_PORT=:8080 \
    FIM_COOKIE_SECURE=0
EXPOSE 8080
VOLUME ["/data", "/watch"]
ENTRYPOINT ["/usr/local/bin/fim-entrypoint"]
