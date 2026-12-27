ARG KOPIA_VERSION=unknown
FROM kopia/kopia:${KOPIA_VERSION}

RUN apt-get update && apt-get install -y --no-install-recommends openssl \
    && rm -rf /var/lib/apt/lists/*

COPY docker/entrypoint.sh docker/healthcheck.sh /app/
RUN chmod +x /app/entrypoint.sh /app/healthcheck.sh
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD ["/app/healthcheck.sh"]
ENTRYPOINT ["/app/entrypoint.sh"]

# Last: a new BUILD_DATE must not invalidate the layers above.
ARG BUILD_DATE=unknown
ENV BASE_IMAGE=kopia/kopia \
    BUILD_DATE=${BUILD_DATE}
