# nodus dev-tool build. `make build` / `make install` stamp the version from
# `git describe` so `nodus version` reports a real release (e.g. v0.1.0), not a
# bare commit hash. A plain `go build ./cmd/nodus` still works — it just falls
# back to the commit hash (no ldflags).

# Release string: nearest tag + commits-since + short hash, "-dirty" when the
# tree has uncommitted changes. Falls back to the bare commit before any tag.
VERSION := $(shell git describe --tags --always --dirty 2>/dev/null)
LDFLAGS := -X github.com/davidg238/nodus/tool/cli.version=$(VERSION)

.PHONY: build install test version

build:        ## Build ./nodus with the version stamped in
	go build -ldflags "$(LDFLAGS)" -o nodus ./cmd/nodus

install:      ## Install nodus to $(go env GOPATH)/bin with the version stamped in
	go install -ldflags "$(LDFLAGS)" ./cmd/nodus

test:         ## Run the Go test suite
	go test ./...

version:      ## Print the version string make would stamp
	@echo $(VERSION)
