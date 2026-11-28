# Builds a fully static Unbound on Alpine and copies it into an otherwise empty image.
FROM alpine:3.24 AS build

SHELL ["/bin/ash", "-eo", "pipefail", "-c"]

# Also scan this stage for the SBOM, so scanners see the libraries linked into the binaries.
ARG BUILDKIT_SBOM_SCAN_STAGE=true

# The packages whose contents end up in the image are also listed in `just build-inputs`,
# so their updates trigger a rebuild.
# Keep both lists in sync.
# The versions are not pinned, the daily check rebuilds the image when they change.
# hadolint ignore=DL3018
RUN apk add --no-cache \
        build-base \
        ca-certificates-bundle \
        expat-dev \
        expat-static \
        gpg \
        gpgv \
        libevent-dev \
        libevent-static \
        openssl-dev \
        openssl-libs-static

# Exact Unbound version to build, e.g. 1.26.2.
ARG UNBOUND_VERSION

WORKDIR /src

# Only release tarballs signed with the NLnet Labs releases signing key are built.
COPY nlnetlabs-releases-g2.asc /tmp/
RUN set -eu; \
    [ -n "${UNBOUND_VERSION:-}" ] || { echo "error: build arg UNBOUND_VERSION is required" >&2; exit 1; }; \
    url="https://nlnetlabs.nl/downloads/unbound/unbound-${UNBOUND_VERSION}.tar.gz"; \
    wget -q -O /tmp/unbound.tar.gz "$url"; \
    wget -q -O /tmp/unbound.tar.gz.asc "$url.asc"; \
    gpg --dearmor < /tmp/nlnetlabs-releases-g2.asc > /tmp/nlnetlabs.gpg; \
    gpgv --keyring /tmp/nlnetlabs.gpg /tmp/unbound.tar.gz.asc /tmp/unbound.tar.gz; \
    tar -xzf /tmp/unbound.tar.gz --strip-components=1

# https://unbound.docs.nlnetlabs.nl/en/latest/getting-started/installation.html
RUN ./configure \
        --prefix=/usr \
        --sysconfdir=/etc \
        --with-conf-file=/etc/unbound/unbound.conf \
        --with-run-dir=/var/unbound \
        --with-rootkey-file=/var/unbound/root.key \
        --enable-fully-static \
        --disable-flto \
        --with-libevent \
        --with-pthreads \
        --with-ssl \
    && make -j"$(nproc)" \
    && make install DESTDIR=/out \
    && strip /out/usr/sbin/unbound /out/usr/sbin/unbound-checkconf /out/usr/sbin/unbound-control

# The initial DNSSEC trust anchor for the root zone.
# Unbound keeps it up to date at runtime (RFC 5011).
# unbound-anchor exits with 1 if it had to create or update the anchor, so check its output instead.
# The directory is writable for everyone, so the image also runs with another user (e.g. `user: 1000:1000`).
RUN mkdir -p /out/var/unbound \
    && { /out/usr/sbin/unbound-anchor -v -a /out/var/unbound/root.key || true; } | tee /dev/stderr \
        | grep -q "success: the anchor is ok" \
    && chmod 0777 /out/var/unbound

# Licenses of everything linked into the binaries.
COPY licenses/ /out/usr/share/licenses/
RUN mkdir -p /out/usr/share/licenses/unbound && cp LICENSE /out/usr/share/licenses/unbound/

FROM scratch

COPY --from=build /out/usr/sbin/unbound /out/usr/sbin/unbound-checkconf /out/usr/sbin/unbound-control /usr/sbin/
COPY --from=build /out/usr/share/licenses/ /usr/share/licenses/
# For DNS over TLS to upstream servers (tls-cert-bundle).
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
COPY config/ /etc/unbound/
# Unbound writes the trust anchor and its control socket to /var/unbound.
# Copied as a directory, so it stays writable for everyone.
COPY --from=build /out/var/ /var/

# A high, unnamed ID that no user on the host has (the "nonroot" user of distroless images).
# Docker lets unprivileged users bind to port 53 inside a container's network namespace.
USER 65532:65532

EXPOSE 53/udp 53/tcp

# Checked every 2s while starting, so containers that depend on it being healthy don't wait for the 30s interval.
HEALTHCHECK --start-period=30s --start-interval=2s CMD ["unbound-control", "status"]

ENTRYPOINT ["unbound", "-d"]
