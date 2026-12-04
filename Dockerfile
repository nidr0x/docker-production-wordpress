FROM curlimages/curl:8.23.0 AS download
ENTRYPOINT []
USER root

ENV WPCLI_DOWNLOAD_SHA256=ce34ddd838f7351d6759068d09793f26755463b4a4610a5a5c0a97b68220d85c

ENV WPCLI_VERSION=2.12.0

RUN curl -sfo /tmp/wp -L https://github.com/wp-cli/wp-cli/releases/download/v${WPCLI_VERSION}/wp-cli-${WPCLI_VERSION}.phar \
  && echo "$WPCLI_DOWNLOAD_SHA256 /tmp/wp" | sha256sum -c - \
  && chmod +x /tmp/wp

FROM public.ecr.aws/docker/library/alpine:3.25 AS runtime

LABEL org.opencontainers.image.authors="Carlos R <nidr0x@gmail.com>" \
  org.opencontainers.image.description="Slim rootless WordPress image using Alpine Linux" \
  org.opencontainers.image.source="https://github.com/nidr0x/docker-production-wordpress" \
  org.opencontainers.image.licenses="MIT"

ARG UID=82
ARG GID=82

RUN adduser -u $UID -D -S -G www-data www-data \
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
  && apk upgrade --no-cache

RUN { \
  echo 'opcache.enable=1'; \
  echo 'opcache.enable_cli=0'; \
  echo 'opcache.memory_consumption=192'; \
  echo 'opcache.interned_strings_buffer=16'; \
  echo 'opcache.max_accelerated_files=20000'; \
  echo 'opcache.validate_timestamps=0'; \
  echo 'opcache.revalidate_freq=0'; \
  echo 'opcache.save_comments=1'; \
  } > /etc/php85/conf.d/opcache-recommended.ini

RUN mkdir -p /var/www/wp-content \
  && chown -R $UID:$GID /var/www/wp-content

VOLUME /var/www/wp-content

WORKDIR /usr/src

RUN set -x \
  && mkdir -p /usr/src/wordpress \
  && chmod 1777 /run \
  && rm -f /etc/php85/php-fpm.d/www.conf \
  && ln -s /usr/sbin/php-fpm85 /usr/sbin/php-fpm

COPY config/nginx.conf /etc/nginx/nginx.conf
COPY config/nginx_security_headers.conf /etc/nginx/security-headers.conf
COPY config/fpm-pool.conf /etc/php85/php-fpm.d/zzz_custom_fpm_pool.conf
COPY config/php.ini /etc/php85/conf.d/zzz_custom_php.ini
COPY config/nginx_includes/* /etc/nginx/includes/
COPY config/s6-overlay/services.d/ /etc/services.d/
COPY wp-config.php /usr/src/wordpress
COPY --from=download --chmod=0555 /tmp/wp /usr/local/bin/wp

RUN find /etc/services.d -type f -name run -exec chmod +x {} +

RUN set -x \
  && chown -R root:root /etc/nginx \
  && chown -R $UID:$GID /var/lib/nginx \
  && chmod -R a-w /etc/nginx \
  && ln -sf /dev/stderr /var/lib/nginx/logs/error.log \
  && deluser nginx \
  && rm -rf /var/www/localhost

ARG WP_VERSION=7.1.2
ARG WP_LOCALE=en_US

RUN set -x \
  && wp core download --allow-root --path=/usr/src/wordpress --version="${WP_VERSION}" --skip-content --locale="${WP_LOCALE}" \
  && chown -R root:root /usr/src/wordpress \
  && chmod -R a-w /usr/src/wordpress \
  && rm -rf /root/.wp-cli /tmp/*

USER ${UID}

WORKDIR /var/www/wp-content

EXPOSE 8080

STOPSIGNAL SIGQUIT

ENTRYPOINT ["/init"]
