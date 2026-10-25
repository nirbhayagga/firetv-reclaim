FROM alpine:3.22
RUN apk add --no-cache android-tools
COPY watchdog.sh /watchdog.sh
ENTRYPOINT ["/bin/sh", "/watchdog.sh"]
