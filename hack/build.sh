#!/usr/bin/env bash

set -eu
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export CGO_ENABLED="${CGO_ENABLED:-1}"

build_operator() {
    local version="${VERSION_OVERRIDE-$(git describe --abbrev=8 --dirty --always 2>/dev/null || echo unknown)}"
    local ldflags="${GLDFLAGS:+$GLDFLAGS }-X github.com/k8snetworkplumbingwg/ptp-operator/version.Version=$version"
    echo "Building ptp-operator ($version)"
    go build -ldflags "$ldflags -s -w" -o build/_output/bin/ptp-operator ./cmd/ptp-operator
}

build_daemon_component() {
    local component="$1" output="$2"
    local revision="${GIT_COMMIT:-$(git rev-list -1 HEAD 2>/dev/null || echo unknown)}"
    local flags=()
    if [[ -n "${GO_BUILD_TAGS:-}" ]]; then
        flags=(-tags "$GO_BUILD_TAGS")
    fi
    go build -ldflags "-X main.GitCommit=$revision" -mod=vendor "${flags[@]}" -o "$output" "./cmd/$component"
}

if (( $# == 0 )); then
    set -- ptp-operator linuxptp-daemon cloud-event-proxy
fi

for component in "$@"; do
    case "$component" in
        ptp-operator) build_operator ;;
        linuxptp-daemon) build_daemon_component "$component" bin/ptp ;;
        cloud-event-proxy) build_daemon_component "$component" bin/cloud-event-proxy ;;
        *)
            echo "Unknown component: $component" >&2
            exit 2
            ;;
    esac
done
