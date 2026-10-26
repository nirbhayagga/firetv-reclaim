# Build context is the repo root: docker build -f watchdog/Dockerfile .

# The dex is architecture-independent, so it's built once on the build host's platform.
FROM --platform=$BUILDPLATFORM alpine:3.24 AS dex
RUN apk add --no-cache bash curl unzip openjdk21-jdk
ENV PATH="/usr/lib/jvm/default-jvm/bin:$PATH"
WORKDIR /src
COPY homeredirect/build.sh homeredirect/
COPY homeredirect/src/ homeredirect/src/
COPY homeredirect/stubs/ homeredirect/stubs/
RUN homeredirect/build.sh

# The scripts keep the repo layout under /app, so setup.sh works the same as from a clone.
FROM alpine:3.24
RUN apk add --no-cache android-tools bash python3
COPY setup.sh apps.sh firetv-debloat.sh screensaver.sh lib.sh firetv.conf apps.conf fetch_apks.py /app/
COPY presets/ /app/presets/
COPY homeredirect/homeredirect.sh homeredirect/rules.conf /app/homeredirect/
COPY --from=dex /src/homeredirect/homeredirect.dex /app/homeredirect/
COPY watchdog/watchdog.sh watchdog/remote.py /app/watchdog/
COPY watchdog/icons/*.png /app/watchdog/icons/
ENV ADB=/usr/bin/adb CONFIG_DIR=/config MEDIA=/media DATA=/data
ENTRYPOINT ["/bin/sh", "/app/watchdog/watchdog.sh"]
