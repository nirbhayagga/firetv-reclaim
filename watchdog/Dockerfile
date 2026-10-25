# Build context is the repo root: docker build -f watchdog/Dockerfile .

# The dex is architecture-independent, so it's built once on the build host's platform.
FROM --platform=$BUILDPLATFORM alpine:3.22 AS dex
RUN apk add --no-cache bash curl unzip openjdk21-jdk
ENV PATH="/usr/lib/jvm/default-jvm/bin:$PATH"
WORKDIR /src
COPY homeredirect/ homeredirect/
RUN homeredirect/build.sh

FROM alpine:3.22
RUN apk add --no-cache android-tools
COPY --from=dex /src/homeredirect/homeredirect.dex /app/homeredirect.dex
COPY homeredirect/rules.conf /app/rules.conf
COPY watchdog/watchdog.sh /watchdog.sh
ENTRYPOINT ["/bin/sh", "/watchdog.sh"]
