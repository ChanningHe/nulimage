# syntax=docker/dockerfile:1@sha256:4edf897a3ffa55b89f906fc8cc78afdb3f1834cc9c7083565e611a8a7d5fe99e

# VERSION (upstream Tailscale release) and FLAVOR are supplied by `nimgctl bake`.
# FLAVOR selects the runtime base (release = distroless, debug = distroless + busybox).
ARG VERSION
ARG FLAVOR=release

# Source: the module zip of the release, verified against sum.golang.org. This stage must not
# depend on the target platform, so BuildKit runs it once per build: two concurrent `go get` runs
# on the shared module cache can leave go.sum without a module's h1: line.
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine@sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1 AS src
SHELL ["/bin/ash", "-eo", "pipefail", "-c"]
ARG VERSION
ENV GOTOOLCHAIN=local
RUN --mount=type=cache,target=/go/pkg/mod \
    src="$(go mod download -json "tailscale.com@v${VERSION}" | grep '"Dir"' | cut -d'"' -f4)" \
 && [ -n "$src" ] \
 && cp -R "$src" /src \
 && chmod -R u+w /src

# Tailscale's stable branch pins golang.org/x/net below the GO-2026-7051 fix, so raise it to the
# fixed release. Once upstream requires at least this version the build fails instead, so the
# override is deleted rather than left to pin x/net below what upstream ships.
ARG XNET_FLOOR=v0.64.0
RUN --mount=type=cache,target=/go/pkg/mod \
    cur="$(go -C /src list -m -f '{{.Version}}' golang.org/x/net)" \
 && if [ "$(printf '%s\n' "$cur" "$XNET_FLOOR" | sort -V | head -n1)" = "$XNET_FLOOR" ]; then \
      echo "upstream requires golang.org/x/net $cur >= $XNET_FLOOR: delete the XNET_FLOOR override" >&2; \
      exit 1; \
    fi \
 && go -C /src get "golang.org/x/net@${XNET_FLOOR}"

# Build on the native platform and cross-compile: no QEMU, no RUN in the final stage.
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine@sha256:116c17d8c68fa18fe4d06e6701246279c4640780f2b45d91282fa33b3bc8e3b1 AS build

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

ARG VERSION
ARG TARGETOS
ARG TARGETARCH

# GOTOOLCHAIN=local: fail loudly if upstream needs a newer Go than this image.
ENV CGO_ENABLED=0 \
    GOTOOLCHAIN=local \
    GOFLAGS=-trimpath

COPY --from=src /src /src

RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    GOOS="$TARGETOS" GOARCH="$TARGETARCH" \
      go -C /src build \
        -ldflags="-s -w -X tailscale.com/version.longStamp=${VERSION} -X tailscale.com/version.shortStamp=${VERSION}" \
        -o /out/derper ./cmd/derper \
 && install -d -m 0700 /out/state

# Ship the license/notice files of every module linked into the binary (BSD/Apache redistribution terms).
# The dependency list comes from the binary's own buildinfo, so it always matches what was compiled;
# the main module is built from a source copy (buildinfo says "(devel)"), so it is named by its release.
RUN --mount=type=cache,target=/go/pkg/mod \
    install -D -m 0644 "$(go env GOROOT)/LICENSE" /out/licenses/go/LICENSE \
 && { echo "tailscale.com@v${VERSION}"; go version -m /out/derper | awk '$1 == "dep" { print $2 "@" $3 }'; } \
  | while read -r mod; do \
      dir="$(go mod download -json "$mod" | grep '"Dir"' | cut -d'"' -f4)"; \
      dest="/out/licenses/${mod%@*}"; \
      mkdir -p "$dest"; \
      find "$dir" -maxdepth 1 -type f \
        \( -iname 'LICEN[CS]E*' -o -iname 'COPYING*' -o -iname 'NOTICE*' -o -iname 'PATENTS*' \) \
        -exec cp {} "$dest/" \; ; \
      [ -n "$(ls -A "$dest")" ] || { echo "no license file found for $mod" >&2; exit 1; }; \
    done

# CI-only target (nimgctl scan): reachability-based vulnerability scan of the shipped command.
FROM build AS vulncheck
COPY vulncheck/go.mod vulncheck/go.sum /vulncheck/
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    go -C /vulncheck tool govulncheck -C /src ./cmd/derper

FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5 AS base-release
FROM gcr.io/distroless/static-debian13:debug-nonroot@sha256:3e7f48d714a3298b4df1a69fbc8809dd6fadd16c306838862fffc2895b168158 AS base-debug

# Final stage: no RUN.
FROM base-${FLAVOR}

COPY --from=build /out/derper /usr/local/bin/derper
COPY --from=build /out/licenses /usr/share/licenses/derper
COPY --from=build --chown=65532:65532 --chmod=0700 /out/state /var/lib/derper

USER 65532:65532
EXPOSE 31478/tcp 3478/udp

# Plain HTTP on :31478 (TLS is terminated by the reverse proxy).
# Overriding CMD replaces ALL flags: keep -a and -c when you do.
ENTRYPOINT ["/usr/local/bin/derper"]
CMD ["-a", ":31478", "-stun-port", "3478", "-c", "/var/lib/derper/derper.key"]
