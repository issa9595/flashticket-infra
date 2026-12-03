# Image minimale : binaire statique, utilisateur non privilégié.
FROM golang:1.22 AS build
WORKDIR /src
COPY go.mod main.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o /orders-probe .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /orders-probe /orders-probe
EXPOSE 9100
USER nonroot:nonroot
ENTRYPOINT ["/orders-probe"]
