# syntax=docker/dockerfile:1

# Same Postgres major as the database, so pg_dump never mismatches the server.
# Both stages use the same digest. Dependabot moves this file, and
# scripts/check-pins.sh fails CI when another copy of the digest differs.
FROM postgres:18.7@sha256:5bf055c7e002b432aea71501b03b09c53097f68e4456a87529efb48637fae579 AS fetch

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG TARGETARCH
ARG SUPERCRONIC_VERSION=v0.2.52
ARG AGE_VERSION=v1.4.0
ARG RCLONE_VERSION=v1.76.1

# Exact versions keep the build reproducible. When Debian drops one of them,
# the build fails here: bump it on purpose from the trixie archive.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates=20250419+deb13u1 \
      curl=8.14.1-2+deb13u7 \
      unzip=6.0-29+deb13u1 \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /fetch

# rclone comes from rclone.org because the Debian package lags behind.
# Each license text ships next to its binary. The rclone zip and the
# supercronic binary carry none, so they come from the release tag.
# --retry: one 503 from a download host failed a whole CI run. The checksums
# still decide what gets in.
RUN case "$TARGETARCH" in \
      amd64) sc=e618162b8c48b42027460defcfebf68349011c99c65e263a9965623a035be48f; \
             ag=63d2f666efd5456eff86c956449ecb322f2b6eb6c5a5af4714ebb318650867cd; \
             rc=76e009a1d5d9325eeec3f9e0f6140c48f7b06a8cc66cec4d8ce8f1024ffa6c31 ;; \
      arm64) sc=24b5a952bd025cb4d49f900b9c68e3d7c525e155296b08457cb9bc6514be2a1d; \
             ag=2d6f8a8c3eb30f365103993601a71fce71e57eeccf6a4c43c42192f899eab436; \
             rc=3eef4b7ed3f71f9d8c37ab63939caafb35f61441819bb91c53b4ce5c1181c698 ;; \
      *) echo "unsupported arch $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && curl -fsSL --retry 5 --retry-all-errors -o supercronic "https://github.com/aptible/supercronic/releases/download/${SUPERCRONIC_VERSION}/supercronic-linux-${TARGETARCH}" \
 && echo "$sc  supercronic" | sha256sum -c - \
 && curl -fsSL --retry 5 --retry-all-errors -o supercronic-LICENSE "https://raw.githubusercontent.com/aptible/supercronic/${SUPERCRONIC_VERSION}/LICENSE.md" \
 && echo "f61b5a0800deae2cca667eaf6429e92613db156226eaa7cdb139dbc803001ae3  supercronic-LICENSE" | sha256sum -c - \
 && curl -fsSL --retry 5 --retry-all-errors -o age.tgz "https://github.com/FiloSottile/age/releases/download/${AGE_VERSION}/age-${AGE_VERSION}-linux-${TARGETARCH}.tar.gz" \
 && echo "$ag  age.tgz" | sha256sum -c - \
 && curl -fsSL --retry 5 --retry-all-errors -o rclone.zip "https://downloads.rclone.org/${RCLONE_VERSION}/rclone-${RCLONE_VERSION}-linux-${TARGETARCH}.zip" \
 && echo "$rc  rclone.zip" | sha256sum -c - \
 && curl -fsSL --retry 5 --retry-all-errors -o rclone-COPYING "https://raw.githubusercontent.com/rclone/rclone/${RCLONE_VERSION}/COPYING" \
 && echo "8cd2e9e750b90a04b7d82dbbca3930c696ae0309d7c10464f90a44f45754cd04  rclone-COPYING" | sha256sum -c - \
 && tar -xzf age.tgz \
 && unzip -q rclone.zip \
 && install -D -m 0755 supercronic /out/bin/supercronic \
 && install -D -m 0755 age/age /out/bin/age \
 && install -D -m 0755 age/age-keygen /out/bin/age-keygen \
 && install -D -m 0755 "rclone-${RCLONE_VERSION}-linux-${TARGETARCH}/rclone" /out/bin/rclone \
 && install -D -m 0644 supercronic-LICENSE /out/doc/supercronic/LICENSE \
 && install -D -m 0644 age/LICENSE /out/doc/age/LICENSE \
 && install -D -m 0644 rclone-COPYING /out/doc/rclone/COPYING

FROM postgres:18.7@sha256:5bf055c7e002b432aea71501b03b09c53097f68e4456a87529efb48637fae579

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# curl pings Healthchecks.io. Nothing else is added to the Postgres image.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates=20250419+deb13u1 \
      curl=8.14.1-2+deb13u7 \
 && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /out/bin/ /usr/local/bin/
COPY --from=fetch /out/doc/ /usr/share/doc/
COPY --chmod=0755 backup.sh drill.sh schema-version.sh /
COPY --chmod=0644 receipt.sql migration.sql /
COPY --chmod=0644 crontab /etc/crontab.backup

# The postgres user of the base image. Numeric, so a runtime can prove it is not root.
USER 999:999

# supercronic keeps running when a backup fails, so liveness says nothing.
# This marks the container unhealthy when no backup succeeded for 26 hours,
# which kamal accessory details shows. Healthchecks.io stays the alarm.
HEALTHCHECK --interval=15m --timeout=10s --start-period=26h --retries=1 \
  CMD ["bash", "-c", "[ $(( $(date +%s) - $(cat /tmp/slipway-last-backup 2>/dev/null || echo 0) )) -lt 93600 ]"]

ENTRYPOINT ["supercronic", "-passthrough-logs", "/etc/crontab.backup"]
