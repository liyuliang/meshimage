FROM golang:1.25-alpine AS builder
RUN apk add --no-cache git
WORKDIR /src
COPY server/go.mod server/go.sum ./server/
RUN cd server && go mod download
COPY server/ ./server/
RUN cd server && CGO_ENABLED=0 go build -o /bin/control-plane ./cmd/control-plane

FROM alpine:3.20
RUN apk add --no-cache ca-certificates tzdata
COPY --from=builder /bin/control-plane /usr/local/bin/control-plane
COPY clients/web/ /app/web/
WORKDIR /app
EXPOSE 8080 8081
ENTRYPOINT ["control-plane"]
