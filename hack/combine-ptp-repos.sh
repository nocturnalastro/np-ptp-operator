#!/usr/bin/env bash
# Import the two upstream main branches and build a single Go module.
set -euo pipefail


# Keep daemon assets alongside their operator counterparts and archive the
# original standalone CI configuration outside GitHub's workflow directory.
move_daemon_assets() {
    local daemon=linuxptp-daemon
    mkdir -p config/linuxptp-daemon docs/linuxptp-daemon/legacy
    git mv "$daemon"/deploy config/linuxptp-daemon/
    git mv "$daemon"/extra config/linuxptp-daemon/
    git mv "$daemon"/hack hack/linuxptp-daemon
    git mv "$daemon"/doc/* docs/linuxptp-daemon/
    git mv "$daemon"/docs/* docs/linuxptp-daemon/
    git mv "$daemon"/README.md docs/linuxptp-daemon/README.md
    git mv "$daemon"/test/README.md docs/linuxptp-daemon/testing.md
    git mv "$daemon"/test/* test/
    git mv "$daemon"/Dockerfile Dockerfile.daemon
    git mv "$daemon"/Dockerfile.cep Dockerfile.cep
    git mv "$daemon"/Makefile Makefile.daemon
    find "$daemon" -depth -type d -empty -delete
    git mv "$daemon"/* docs/linuxptp-daemon/legacy/

    sed -i 's| -f ./Dockerfile | -f ./Dockerfile.daemon |' hack/linuxptp-daemon/build-image.sh
    sed -i 's| && make)| \&\& make -f Makefile.daemon)|' test/cloud-event-proxy/e2e.sh
    sed -i '
        /^RUN .*go mod download$/d
        /^COPY deploy deploy$/d
        s|^COPY Makefile Makefile$|COPY Makefile.daemon Makefile.daemon|
        s|^RUN \(.*\) make GO_BUILD_TAGS=|RUN \1 make -f Makefile.daemon GO_BUILD_TAGS=|
        /^COPY pkg pkg$/a COPY api api
    ' Dockerfile.daemon Dockerfile.cep
    sed -i '
        s|`deploy/|`config/linuxptp-daemon/deploy/|g
        s|cd deploy |cd config/linuxptp-daemon/deploy |g
        s|-k deploy/|-k config/linuxptp-daemon/deploy/|g
        s|doc/hardwareconfig-v2-device-selection.md|hardwareconfig-v2-device-selection.md|g
        s|(pkg/parser/|(../../pkg/parser/|g
        s|make image push|make -f Makefile.daemon image push|g
        s|\./hack/gen-configmap-data-source.sh|./hack/linuxptp-daemon/gen-configmap-data-source.sh|g
    ' docs/linuxptp-daemon/README.md
    rmdir -- "$daemon"
}


merge_makefiles() {
    cat >> Makefile <<'MAKE'

##@ Linux PTP daemon and cloud event proxy

DAEMON_IMG ?= ghcr.io/k8snetworkplumbingwg/linuxptp-daemon-image:latest
# Set GO_BUILD_TAGS=pprof to enable profiling in both binaries.
GO_BUILD_TAGS ?=

.PHONY: daemon-build daemon-image daemon-push daemon-clean daemon-fmt daemon-test daemon-lint
daemon-build: ## Build the daemon and cloud event proxy binaries.
	./hack/linuxptp-daemon/build.sh $(if $(GO_BUILD_TAGS),-tags "$(GO_BUILD_TAGS)")

daemon-image: ## Build the daemon container image.
	CONTAINER_TOOL="$(CONTAINER_TOOL)" IMG="$(DAEMON_IMG)" GO_BUILD_TAGS="$(GO_BUILD_TAGS)" ./hack/linuxptp-daemon/build-image.sh

daemon-push: ## Push the daemon container image.
	$(CONTAINER_TOOL) push "$(DAEMON_IMG)"

daemon-clean: ## Remove the daemon and cloud event proxy binaries.
	rm -f bin/ptp bin/cloud-event-proxy

daemon-fmt: ## Run the daemon formatting check.
	./hack/linuxptp-daemon/gofmt.sh

daemon-test: ## Run the daemon unit test suite with coverage.
	./hack/linuxptp-daemon/unit-test.sh

daemon-lint: ## Run the daemon linter with its upstream configuration.
	./hack/linuxptp-daemon/linter.sh --config docs/linuxptp-daemon/legacy/.golangci.yaml
MAKE
    git rm -f Makefile.daemon hack/linuxptp-daemon/coverage-gate.sh
    sed -i 's/^go test $(go list/SKIP_GNSS_MONITORING=1 go test $(go list/' hack/unit-test.sh
    sed -i 's|COPY Makefile.daemon Makefile.daemon|COPY Makefile Makefile|; s|make -f Makefile.daemon GO_BUILD_TAGS=|make daemon-build GO_BUILD_TAGS=|' Dockerfile.daemon Dockerfile.cep
    sed -i 's|make -f Makefile.daemon)|make daemon-build)|' test/cloud-event-proxy/e2e.sh
    sed -i '
        s|make -f Makefile.daemon image push IMAGE_TAG_BASE=<registry>/linuxptp-daemon-image VERSION=<tag>|make daemon-image daemon-push DAEMON_IMG=<registry>/linuxptp-daemon-image:<tag>|
    ' docs/linuxptp-daemon/README.md
    sed -i '/^Run `make .*coverage-gate`/,$c\Use the shared gate to compare operator and daemon coverage against a monorepo base ref.\n\n```sh\nmake coverage-gate BASE_REF=origin/upstream-monorepo\n```' docs/linuxptp-daemon/README.md
    sed -i 's|^IMG=.*|IMG="${IMG:-${IMAGE_TAG_BASE}:${VERSION}}"|' hack/linuxptp-daemon/build-image.sh
}


consolidate_hack_scripts() {
    local daemon=hack/linuxptp-daemon

    git rm -f "$daemon"/{cleanup,gofmt,unit-test}.sh
    git mv "$daemon/build.sh" hack/daemon-build.sh
    git mv "$daemon/build-image.sh" hack/daemon-build-image.sh
    git mv "$daemon/linter.sh" hack/daemon-lint.sh
    git mv "$daemon/gen-configmap-data-source.sh" hack/daemon-gen-configmap-data-source.sh

    sed -i 's|/\.\./\.\."|/.."|' hack/daemon-build.sh
    sed -i '
        /^daemon-fmt:/,+2d
        /^daemon-test:/,+2d
        s| daemon-fmt daemon-test | |
        s|hack/linuxptp-daemon/build.sh|hack/daemon-build.sh|
        s|hack/linuxptp-daemon/build-image.sh|hack/daemon-build-image.sh|
        s|hack/linuxptp-daemon/linter.sh|hack/daemon-lint.sh|
    ' Makefile
    sed -i '
        s|hack/linuxptp-daemon/gen-configmap-data-source.sh|hack/daemon-gen-configmap-data-source.sh|
        s|Run the full unit suite without generating coverage files:|Run the shared unit suite and generate coverage for both components.|
        s|SKIP_GNSS_MONITORING=1 go test ./... --tags=unittests -count=1|make test|
    ' docs/linuxptp-daemon/README.md
    if [[ -d "$daemon" ]]; then
        rmdir -- "$daemon"
    fi
}


configure_shared_build_script() {
    git rm -f hack/daemon-build.sh
    sed -i '
        s/ daemon-build / /
        /^daemon-build:/,+2d
        s|^\thack/build.sh$|\tGO_BUILD_TAGS="$(GO_BUILD_TAGS)" hack/build.sh|
    ' Makefile
    sed -i 's|make daemon-build)|make bin)|' test/cloud-event-proxy/e2e.sh
}

select_image_components() {
    cat > hack/build.sh <<'BUILD'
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
BUILD

    sed -i 's|^RUN make$|RUN ./hack/build.sh ptp-operator|' Dockerfile Dockerfile.ci
    sed -i '
        /^COPY \(controllers\|version\|Makefile\) /d
        s#make \(bin\|daemon-build\) GO_BUILD_TAGS="\${GO_BUILD_TAGS}"#GO_BUILD_TAGS="${GO_BUILD_TAGS}" ./hack/build.sh linuxptp-daemon#
    ' Dockerfile.daemon
    sed -i '
        /^COPY \(controllers\|version\|Makefile\) /d
        s#make \(bin\|daemon-build\) GO_BUILD_TAGS="\${GO_BUILD_TAGS}"#GO_BUILD_TAGS="${GO_BUILD_TAGS}" ./hack/build.sh cloud-event-proxy#
    ' Dockerfile.cep
}


configure_shared_lint() {
    git mv docs/linuxptp-daemon/legacy/.golangci.yaml .golangci.yaml
    sed -i '/^issues:$/,+1d' .golangci.yaml
    git rm -f hack/daemon-lint.sh
    sed -i '
        s/ daemon-lint$//
        /^daemon-lint:/,+1c\.PHONY: lint\nlint: ## Lint all Go packages in the monorepo.\n\tgolangci-lint run ./...
    ' Makefile
}

configure_tool_images() {
    sed -i '
        /^RUN git clone /c COPY . .
        s|^RUN make clean && make -j 16$|RUN ./hack/build.sh linuxptp-daemon|
    ' ptp-tools/Dockerfile.lptpd
    sed -i '
        /^RUN git clone /c COPY . .
        s|^RUN make clean && make -j 16$|RUN ./hack/build.sh cloud-event-proxy|
    ' ptp-tools/Dockerfile.cep
    sed -i '
        /^RUN apt-get .*binutils-gold/d
        /^ENV GO111MODULE=off$/d
        s|^COPY \.\. \.$|COPY . .|
        s|^RUN make -j 16$|RUN ./hack/build.sh ptp-operator|
    ' ptp-tools/Dockerfile.ptpop

    python3 - <<'PYTHON'
from pathlib import Path

helper = Path("ptp-tools/scripts/build-push-deploy.sh")
source = helper.read_text()
for component, build in (
    ("LPTPD", "RUN make clean && make -j 16"),
    ("CEP", "RUN if [ -d cmd/cloud-event-proxy ]; then make -j 16; "
            "else make build-only && mkdir -p bin && "
            "cp build/cloud-event-proxy bin/cloud-event-proxy; fi"),
):
    original = (
        f'  sed "s|RUN git clone -b [^ ]* https://github.com/[^ ]*'
        f'  *${{{component}_DEST}}|${{{component}_CLONE_SED}}|"'
    )
    target = "linuxptp-daemon" if component == "LPTPD" else "cloud-event-proxy"
    replacement = (
        f'  sed -e "s|^COPY \\. \\.$|${{{component}_CLONE_SED}}|" \\\n'
        f"    -e '\\|^RUN \\./hack/build\\.sh {target}$|c {build}'"
    )
    if original not in source:
        raise SystemExit(f"Missing remote image recipe for {component}")
    source = source.replace(original, replacement)
source = source.replace(
    '  CEP_DEST="/go/src/github.com/redhat-cne/cloud-event-proxy"',
    '  CEP_DEST="/go/src/github.com/k8snetworkplumbingwg/linuxptp-daemon"',
)
helper.write_text(source)
PYTHON
}

if (( $# < 1 || $# > 5 )); then
    echo "Usage: $0 DEST [OPERATOR_REPO [DAEMON_REPO [OPERATOR_REF [DAEMON_REF]]]]" >&2
    exit 2
fi

upstream=https://github.com/k8snetworkplumbingwg
operator_source=${2:-$upstream/ptp-operator.git}
daemon_source=${3:-$upstream/linuxptp-daemon.git}
operator_ref=${4:-main}
daemon_ref=${5:-main}
# Resolve relative local sources before entering the destination.
[[ ! -d "$operator_source" ]] || operator_source=$(cd "$operator_source" && pwd -P)
[[ ! -d "$daemon_source" ]] || daemon_source=$(cd "$daemon_source" && pwd -P)

script_path=$(realpath -- "${BASH_SOURCE[0]}")
export GOWORK=off
mkdir -- "$1"
cd -- "$1"
git init -b main
git fetch "$operator_source" "$operator_ref"
git switch -C main FETCH_HEAD
git fetch "$daemon_source" "$daemon_ref"
daemon_tip=$(git rev-parse FETCH_HEAD)

# Record the daemon history as a second parent and stage its tree under the prefix.
git merge --no-ff --no-commit --allow-unrelated-histories -s ours "$daemon_tip"
git read-tree --prefix=linuxptp-daemon/ -u "$daemon_tip"
git commit -S -m "Merge linuxptp-daemon as a subtree" \
    -m "Preserve the daemon's upstream history and stage its files under linuxptp-daemon before consolidation."

shopt -s dotglob nullglob
mkdir -p cmd/ptp-operator cmd/linuxptp-daemon
git mv ./*.go cmd/ptp-operator/
git mv linuxptp-daemon/cmd/cloud-event-proxy cmd/
git mv linuxptp-daemon/cmd/* cmd/linuxptp-daemon/
git mv linuxptp-daemon/pkg/* pkg/
git mv linuxptp-daemon/addons .

module=$(go list -m)
daemon_module=github.com/k8snetworkplumbingwg/linuxptp-daemon
git grep -lz -F "$daemon_module/" -- '*.go' ':!vendor' ':!linuxptp-daemon/vendor' |
    xargs -0 -r sed -i "s|github\.com/k8snetworkplumbingwg/linuxptp-daemon/|$module/|g"

# Retain the operator's dependency pins. The daemon needs its newer event SDK.
daemon_requirements=$(cd linuxptp-daemon && go mod edit -json | python3 -c '
import json, sys
for requirement in json.load(sys.stdin)["Require"]:
    print(requirement["Path"], requirement["Version"])
')
operator_requirements=$(go mod edit -json | python3 -c '
import json, sys
for requirement in json.load(sys.stdin)["Require"]:
    print(requirement["Path"])
')
while read -r path version; do
    if [[ "$path" != "$module" ]] &&
        { [[ "$path" == github.com/redhat-cne/sdk-go ]] ||
          ! grep -Fxq -- "$path" <<< "$operator_requirements"; }; then
        go mod edit "-require=$path@$version"
    fi
done <<< "$daemon_requirements"

printf '\n' >> go.sum
cat linuxptp-daemon/go.sum >> go.sum
git rm -qr linuxptp-daemon/go.mod linuxptp-daemon/go.sum linuxptp-daemon/vendor
sed -i 's|bin/manager main\.go|bin/manager ./cmd/ptp-operator|; s|go run ./main\.go|go run ./cmd/ptp-operator|' Makefile
sed -i 's|\${REPO}$|\${REPO}/cmd/ptp-operator|' hack/build.sh
sed -i '
    /^ORG_PATH=/d
    /^REPO_PATH=/c\cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." || exit 1
    s|\${REPO_PATH}/cmd$|./cmd/linuxptp-daemon|
    s|\${REPO_PATH}/cmd/cloud-event-proxy$|./cmd/cloud-event-proxy|
' linuxptp-daemon/hack/build.sh

move_daemon_assets
merge_makefiles
consolidate_hack_scripts
configure_shared_build_script
select_image_components
configure_tool_images
configure_shared_lint

go mod tidy
go mod vendor
go build ./cmd/ptp-operator ./cmd/linuxptp-daemon ./cmd/cloud-event-proxy
install -m 0755 -- "$script_path" hack/combine-ptp-repos.sh
git add -A
git commit -S -m "Consolidate PTP commands and packages into one Go module" \
    -m "Build the operator, daemon and cloud event proxy together using shared packages and one dependency graph."

git verify-commit HEAD HEAD^
