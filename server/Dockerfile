FROM golang:1.25-alpine AS build
# 国内构建时可以传 --build-arg GOPROXY=https://goproxy.cn,direct
ARG GOPROXY
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/dailyarch ./cmd/dailyarch

FROM alpine:3.22
RUN apk add --no-cache ca-certificates && adduser -D -u 10001 dailyarch
USER dailyarch
COPY --from=build /out/dailyarch /usr/local/bin/dailyarch
EXPOSE 8080
ENTRYPOINT ["dailyarch"]
CMD ["serve"]
