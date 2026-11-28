# Unbound image

[![Build status](https://github.com/lewimbes/unbound-image/actions/workflows/auto-build-on-change.yml/badge.svg)](https://github.com/lewimbes/unbound-image/actions/workflows/auto-build-on-change.yml)

Automatically builds and publishes a **multi‑architecture Docker image** for [Unbound](https://nlnetlabs.nl/projects/unbound/about/),
a validating, recursive DNS resolver, e.g. as the upstream of [Pi-hole](https://pi-hole.net).

---

## ✨ Why use this image?

- **Nothing but Unbound** – a fully static build in an otherwise empty (`scratch`) image: no shell, no package manager.
- **Runs as non-root** (UID 65532, or any UID you choose) with a healthcheck built in.
- **Verified sources** – only builds release tarballs signed with the [NLnet Labs releases signing key](https://nlnetlabs.nl/signing-keys).
- **Multi‑arch** – runs on `linux/amd64` and `linux/arm64`.
- **Automatic rebuilds** – whenever Unbound or a library built into it (OpenSSL, libevent, musl) has an update.
- Available from **Docker Hub** (`lewimbes/unbound`) and **GHCR** (`ghcr.io/lewimbes/unbound`).

---

## 📦 Quick start

```bash
docker run -d --name unbound lewimbes/unbound:latest
```

With Pi-hole, both containers share a network and Pi-hole uses Unbound as its only upstream.
Only Pi-hole publishes port 53 to your network, Unbound's port 53 is only reachable inside the Docker network:

```yaml
services:
  pihole:
    image: pihole/pihole:latest
    ports:
      - "53:53/tcp"
      - "53:53/udp"
      - "80:80/tcp"
    environment:
      FTLCONF_dns_upstreams: unbound
      FTLCONF_dns_listeningMode: all
      TZ: Europe/Berlin
    volumes:
      - pihole:/etc/pihole
    depends_on:
      unbound:
        condition: service_healthy
    restart: unless-stopped

  unbound:
    image: lewimbes/unbound:latest
    # Optional hardening: Unbound needs no capabilities and only writes to /var/unbound.
    cap_drop:
      - ALL
    security_opt:
      - no-new-privileges:true
    read_only: true
    volumes:
      - unbound:/var/unbound
    restart: unless-stopped

volumes:
  pihole:
  unbound:
```

---

## ⚙️ Configuration

The [default config](./config/unbound.conf) resolves recursively, validates DNSSEC and answers queries from private networks.
Add your own settings as `*.conf` files in `/etc/unbound/custom.conf.d/`, e.g. by mounting a directory:

```yaml
  unbound:
    image: lewimbes/unbound:latest
    volumes:
      - ./unbound:/etc/unbound/custom.conf.d:ro
```

Each file starts with the section it belongs to, e.g. `server:` or `forward-zone:`.

| Example                                                                       | What it does                                                                     |
| ----------------------------------------------------------------------------- | -------------------------------------------------------------------------------- |
| [`forward-tls.conf.example`](./config/custom.conf.d/forward-tls.conf.example) | Forward all queries over DNS over TLS (Quad9) instead of resolving them yourself |
| [`prefer-ip6.conf.example`](./config/custom.conf.d/prefer-ip6.conf.example)   | Prefer IPv6 to reach authoritative servers, e.g. behind CGNAT or DS-Lite         |

Some things to know:

- **IPv6** is used if the container has it, which Docker networks only have with `enable_ipv6: true`.
  Without it, Unbound simply uses IPv4.
- **Don't publish Unbound's port 53 to the internet.** It answers every query that reaches it from a private address,
  and depending on the Docker setup, outside connections can appear to come from one.
- **DNS rebinding protection**: public names may not resolve to private addresses.
  Allow exceptions with `private-domain: "example.com"` under `server:`.
- **Another user**: run it with any UID and GID (`user: 1000:1000`), for example to read config files only your user can read.
- **Host networking**: the image runs as non-root, which can only bind to port 53 in its own network namespace.
  With `network_mode: host`, use another port (`port: 5335` under `server:`).
- **Trust anchor**: Unbound keeps the DNSSEC root key in `/var/unbound/root.key` up to date.
  Each image comes with a current one, so it needs no volume, unless the container is `read_only`.
  If you add one, use a named volume, which Docker fills with the image's root key.
  From then on, Unbound keeps the key in the volume up to date, and newer images don't replace it.
  If the container was stopped for months and DNSSEC validation fails, remove the volume to start over with the image's key.
  Unbound doesn't start with an empty bind mount, since it has no root key.
- **Debugging**: the image has no shell.
  Use `unbound-control`, or run tools in a container that shares its network:

  ```bash
  docker exec unbound unbound-control status
  docker run --rm --network container:unbound alpine sh -c 'apk add -q bind-tools && dig @127.0.0.1 dnssec.works'
  ```

---

## 🏷️ Tags

| Tags                                                | Example                         | Points to                          |
| --------------------------------------------------- | ------------------------------- | ---------------------------------- |
| `latest`, `<major>`, `<major>.<minor>`, `<version>` | `latest`, `1`, `1.26`, `1.26.2` | The newest build, moves on rebuild |
| `<version>-<YYYYMMDD>.<HHMM>` (UTC)                 | `1.26.2-20261126.0440`          | One build, never moves             |

Images are also rebuilt without a new Unbound version, e.g. for an OpenSSL security fix.
To stay on a known-good build or roll back to one, use its date-suffixed tag:

```bash
docker pull lewimbes/unbound:1.26.2-20261126.0440
```

To see what a build contains, read its `build-inputs` label:

```bash
docker buildx imagetools inspect lewimbes/unbound:latest --format '{{json .Image}}' \
  | jq -r '."linux/amd64".config.Labels["io.github.lewimbes.unbound-image.build-inputs"]'
```

---

## 🛠️ Build it yourself

With [just](https://github.com/casey/just), this builds an image of the latest (or a given) Unbound release for your platform and tests it, like the workflow does:

```bash
just build          # or: just build 1.26.2
just test
```

Without just, the build is a plain Docker build:

```bash
docker build --build-arg UNBOUND_VERSION=1.26.2 --tag unbound-image:dev .
```

---

## 🤖 How the workflow works

[`auto-build-on-change.yml`](./.github/workflows/auto-build-on-change.yml) builds and publishes the image:

- **Triggers**
  - Any push to the `main` branch that changes the Dockerfile, the justfile, the config, the licenses, the signing key or the workflow
  - A daily scheduled run that checks whether the latest Unbound release or one of the Alpine packages built into the image has changed since the published image was built (recorded in its `io.github.lewimbes.unbound-image.build-inputs` label)
  - A manual run
  - Pull requests with such changes, which only build and test the image

- **If an update is needed**, the workflow:
  - builds the image natively on linux/amd64 and linux/arm64 and checks that it runs the expected Unbound version and validates DNSSEC (`just build` and `just test`, which also work locally),
  - builds the image for linux/amd64 and linux/arm64,
  - tags the result (latest, full semver, major‑minor, major, date-suffixed),
  - pushes to **Docker Hub** and **GHCR**, with an SBOM and a build provenance attestation.

[Dependabot](./.github/dependabot.yml) opens pull requests for new GitHub Actions versions and Alpine releases.

---

## 📝 License

This repository is licensed under the **BSD 3-Clause License**.
The image contains [Unbound](https://github.com/NLnetLabs/unbound) (BSD-3-Clause), statically linked against [OpenSSL](https://www.openssl.org) (Apache-2.0), [libevent](https://libevent.org) (BSD-3-Clause) and [musl](https://musl.libc.org) (MIT).
Their licenses are included in the image under `/usr/share/licenses/`.

---

### Official resources

- Upstream project – <https://nlnetlabs.nl/projects/unbound/about/>
- Documentation – <https://unbound.docs.nlnetlabs.nl>
