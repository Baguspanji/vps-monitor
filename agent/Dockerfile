# Agent monitoring VPS + Docker (Firebase RTDB + FCM, tanpa server).
# Catatan: agent butuh akses ke /var/run/docker.sock host (mount
# read-only; itu tidak membatasi API Docker — agent memakai GET
# untuk metrik dan POST restart container saja, bisa dimatikan
# dengan ALLOW_CONTAINER_RESTART=false) dan root filesystem host
# untuk metrik disk (mount read-only ke /host, DISK_PATH=/host).
# Untuk push FCM, mount file
# service account Firebase read-only dan isi
# FCM_SERVICE_ACCOUNT_FILE. Lihat docker-compose.example.yml.
# User non-root di image ini mungkin tidak bisa membaca docker.sock
# host (biasanya milik root:docker); sesuaikan dengan `user:` /
# `group_add:` di compose, atau jalankan sebagai root. Akses socket
# Docker pada praktiknya setara root di host, jadi perlakukan
# container ini tepercaya. File .env/password agent dan service
# account adalah secret: jangan pernah di-bake ke image.
FROM golang:1.23-alpine AS build
WORKDIR /src
COPY go.mod ./
COPY *.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/vps-monitor-agent .

FROM alpine:3.20
RUN apk add --no-cache ca-certificates \
 && addgroup -S agent && adduser -S -G agent agent
COPY --from=build /out/vps-monitor-agent /usr/local/bin/vps-monitor-agent
USER agent
ENTRYPOINT ["/usr/local/bin/vps-monitor-agent"]
