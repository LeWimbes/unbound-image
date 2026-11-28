default:
    @just --list

# Alpine packages whose contents end up in the image:
# musl (libc), gcc (libgcc), the static libraries linked into Unbound and the CA certificates.
# Keep in sync with the Dockerfile.
image_packages := "musl-dev gcc openssl-libs-static libevent-static ca-certificates-bundle"

# Run code linting tools without modifying files.
lint:
    GH_TOKEN="$(gh auth token)" zizmor --persona auditor .

# Run all prek hooks on all files.
prek:
    prek run --all-files

# Print the latest Unbound release, e.g. 1.26.2.
latest-version:
    #!/usr/bin/env bash
    set -euo pipefail
    # NLnet Labs tags releases as release-X.Y.Z. "latest" skips release candidates.
    tag=$(curl -fsSL https://api.github.com/repos/NLnetLabs/unbound/releases/latest | jq -r '.tag_name')
    version="${tag#release-}"
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "error: unexpected Unbound release tag '$tag'" >&2
        exit 1
    fi
    echo "$version"

# Build an image, e.g. `just build 1.26.2`. Defaults to the latest Unbound release.
build $unbound_version="" $tag="unbound-image:dev":
    #!/usr/bin/env bash
    set -euo pipefail
    version="${unbound_version:-$(just latest-version)}"
    docker build --pull --build-arg UNBOUND_VERSION="$version" --tag "$tag" .

# Check that a built image runs the given Unbound version and resolves with DNSSEC, e.g. `just test 1.26.2`.
test $unbound_version="" $tag="unbound-image:dev":
    #!/usr/bin/env bash
    set -euo pipefail
    version="${unbound_version:-$(just latest-version)}"
    container=$(docker run --detach "$tag")
    trap 'docker rm --force "$container" > /dev/null' EXIT
    # Runs dig in a throwaway container that shares the network of the Unbound container.
    dig() {
        docker run --rm --network "container:$container" alpine:latest \
            sh -c 'apk add --quiet --no-cache bind-tools > /dev/null && dig +dnssec +tries=3 @127.0.0.1 "$@"' dig "$@"
    }
    fail() {
        echo "error: $*" >&2
        docker logs "$container" >&2
        exit 1
    }

    for _ in $(seq 10); do
        docker exec "$container" unbound-control status > /dev/null 2>&1 && break
        sleep 1
    done
    status=$(docker exec "$container" unbound-control status) || fail "unbound is not running"
    echo "$status"
    grep -qx "version: $version" <<< "$status" || fail "expected Unbound $version"
    docker exec "$container" unbound-checkconf || fail "the config is invalid"

    # A correctly signed zone must validate (ad flag) ...
    answer=$(dig dnssec.works)
    grep -q 'status: NOERROR' <<< "$answer" && grep -qE '^;; flags:[a-z ]* ad[ ;]' <<< "$answer" ||
        fail "dnssec.works did not validate: $answer"
    echo "ok: dnssec.works validates"
    # ... and a zone with a broken signature must fail.
    answer=$(dig fail01.dnssec.works)
    grep -q 'status: SERVFAIL' <<< "$answer" || fail "fail01.dnssec.works did not fail validation: $answer"
    echo "ok: fail01.dnssec.works fails validation"

# Print everything the image is built from, for an exact Unbound version.
build-inputs $unbound_version:
    #!/usr/bin/env bash
    set -euo pipefail
    alpine=$(sed -n 's/^FROM alpine:\([0-9.]*\) AS build$/\1/p' Dockerfile)
    [ -n "$alpine" ] || { echo "error: no 'FROM alpine:<version> AS build' in the Dockerfile" >&2; exit 1; }
    inputs=("unbound=$unbound_version" "alpine=$alpine")
    # The current package versions for each platform we publish, as apk would install them.
    # The same version on both platforms is listed once, so a platform that lags behind shows up as an extra entry.
    packages=$(
        for arch in x86_64 aarch64; do
            curl -fsSL "https://dl-cdn.alpinelinux.org/alpine/v$alpine/main/$arch/APKINDEX.tar.gz" |
                tar -xzO APKINDEX |
                awk -v want=" {{ image_packages }} " '/^P:/ { p = substr($0, 3) } /^V:/ && index(want, " " p " ") { print p "=" substr($0, 3) }'
        done | sort -u
    )
    for package in {{ image_packages }}; do
        grep -q "^$package=" <<< "$packages" || { echo "error: package $package not found in Alpine $alpine" >&2; exit 1; }
    done
    inputs+=($packages)
    echo "${inputs[*]}"
