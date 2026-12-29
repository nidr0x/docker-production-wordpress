FROM curlimages/curl:8.23.0 AS download
ENTRYPOINT []

ENV WPCLI_DOWNLOAD_SHA256=ce34ddd838f7351d6759068d09793f26755463b4a4610a5a5c0a97b68220d85c

ENV WPCLI_VERSION=2.12.0

RUN curl -sfo /tmp/wp -L "https://github.com/wp-cli/wp-cli/releases/download/v${WPCLI_VERSION}/wp-cli-${WPCLI_VERSION}.phar" \
  && printf '%s  /tmp/wp\n' "$WPCLI_DOWNLOAD_SHA256" > /tmp/wp.sha256 \
  && sha256sum -c /tmp/wp.sha256 \
  && rm -f /tmp/wp.sha256 \
  && chmod +x /tmp/wp

FROM public.ecr.aws/docker/library/alpine:3.24 AS runtime

LABEL org.opencontainers.image.authors="Carlos R <nidr0x@gmail.com>" \
  org.opencontainers.image.description="Slim rootless WordPress image using Alpine Linux" \
  org.opencontainers.image.source="https://github.com/nidr0x/docker-production-wordpress" \
  org.opencontainers.image.licenses="MIT"

ARG UID=82
ARG GID=82

RUN adduser -u "$UID" -D -S -G www-data www-data \
  && apk add --no-cache \
  php85 \
  php85-fpm \
  php85-mysqli \
  php85-openssl \
  php85-curl \
  php85-simplexml \
  php85-ctype \
  php85-mbstring \
  php85-gd \
  php85-exif \
  nginx \
  s6-overlay \
  php85-zlib \
  php85-xml \
  php85-phar \
  php85-intl \
  php85-dom \
  php85-session \
  php85-xmlreader \
  php85-zip \
  php85-fileinfo \
  php85-iconv \
  && apk upgrade --no-cache \
  && { \
    echo 'opcache.enable=1'; \
    echo 'opcache.enable_cli=0'; \
    echo 'opcache.memory_consumption=192'; \
    echo 'opcache.interned_strings_buffer=16'; \
    echo 'opcache.max_accelerated_files=20000'; \
    echo 'opcache.validate_timestamps=0'; \
    echo 'opcache.revalidate_freq=0'; \
    echo 'opcache.save_comments=1'; \
  } > /etc/php85/conf.d/opcache-recommended.ini \
  && mkdir -p /var/www/wp-content /usr/src/wordpress \
  && chown -R "$UID:$GID" /var/www/wp-content /var/lib/nginx \
  && chmod 1777 /run \
  && rm -f /etc/php85/php-fpm.d/www.conf \
  && ln -s /usr/sbin/php-fpm85 /usr/sbin/php-fpm \
  && ln -sf /dev/stderr /var/lib/nginx/logs/error.log \
  && deluser nginx \
  && rm -rf /var/www/localhost

COPY --from=download --chmod=0555 /tmp/wp /usr/local/bin/wp

WORKDIR /usr/src

ARG WP_VERSION=7.1.2
ARG WP_LOCALE=en_US

RUN set -x \
  && wp core download --allow-root --path=/usr/src/wordpress --version="${WP_VERSION}" --skip-content --locale="${WP_LOCALE}" \
  && chown -R root:root /usr/src/wordpress \
  && chmod -R a-w /usr/src/wordpress \
  && rm -rf /root/.wp-cli /tmp/*

COPY config/nginx.conf /etc/nginx/nginx.conf
COPY config/nginx_security_headers.conf /etc/nginx/security-headers.conf
COPY config/nginx_includes/* /etc/nginx/includes/
COPY config/fpm-pool.conf /etc/php85/php-fpm.d/zzz_custom_fpm_pool.conf
COPY config/php.ini /etc/php85/conf.d/zzz_custom_php.ini
COPY --chmod=0755 config/s6-overlay/services.d/ /etc/services.d/
COPY --chmod=0444 wp-config.php /usr/src/wordpress/wp-config.php

RUN chown -R root:root /etc/nginx \
  && chmod -R a-w /etc/nginx

USER ${UID}

VOLUME /var/www/wp-content

WORKDIR /var/www/wp-content

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["sh", "-c", "wget -qO- http://127.0.0.1:8080/ping | grep -qx pong"]

STOPSIGNAL SIGQUIT

ENTRYPOINT ["/init"]
