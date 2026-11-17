# The app's checks on Linux (the tray and dialogs are pure Go there, so it builds without a desktop):
#   docker build -f app/build/test.Dockerfile app
FROM docker.io/library/golang:1.26
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN test -z "$(gofmt -l .)" || { gofmt -l .; exit 1; }
# (Not darwin: its tray needs cgo against macOS. release.sh checks that on a Mac.)
RUN go vet ./... && GOOS=windows go vet ./...
RUN go test -race -count=1 ./...
