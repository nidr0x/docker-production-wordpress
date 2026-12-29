#!/usr/bin/env bash

set -euo pipefail

image="${1:?usage: $0 IMAGE [PORT] [DB_IMAGE]}"
port="${2:-18080}"
db_image="${3:-mariadb:11.8.9}"
run_id="${GITHUB_RUN_ID:-local-$$}"
network="wordpress-smoke-network-${run_id}"
db_container="wordpress-smoke-db-${run_id}"
app_container="wordpress-smoke-app-${run_id}"
secondary_app_container="wordpress-smoke-app-secondary-${run_id}"
tmp_dir="$(mktemp -d)"

cleanup() {
    docker rm -f "$app_container" "$secondary_app_container" "$db_container" >/dev/null 2>&1 || true
    docker network rm "$network" >/dev/null 2>&1 || true
    rm -rf "$tmp_dir"
}

show_logs() {
    docker logs "$db_container" 2>&1 || true
    docker logs "$app_container" 2>&1 || true
    docker logs "$secondary_app_container" 2>&1 || true
}

handle_exit() {
    local status=$?
    if [ "$status" -ne 0 ]; then
        show_logs
    fi
    cleanup
    exit "$status"
}

wait_for_db() {
    local attempt

    for attempt in $(seq 1 240); do
        if docker exec "$db_container" healthcheck.sh --connect --innodb_initialized >/dev/null 2>&1; then
            return 0
        fi

        if [ "$attempt" -eq 240 ]; then
            echo "MariaDB did not become ready" >&2
            return 1
        fi

        sleep 0.5
    done
}

wait_for_ping() {
    local container="$1"
    local error_message="$2"
    local ping_out=""
    local attempt

    for attempt in $(seq 1 180); do
        ping_out="$(docker exec "$container" sh -c 'wget -qO- http://127.0.0.1:8080/ping' 2>/dev/null || true)"
        if [[ "$ping_out" == "pong" ]]; then
            return 0
        fi

        if [ "$attempt" -eq 180 ]; then
            echo "$error_message" >&2
            return 1
        fi

        sleep 0.5
    done
}

trap handle_exit EXIT

rootfs_gitkeep_dir="$tmp_dir/rootfs-gitkeep"
rootfs_files_dir="$tmp_dir/rootfs-files"
mkdir -p "$rootfs_gitkeep_dir" "$rootfs_files_dir/.well-known"
touch "$rootfs_gitkeep_dir/.gitkeep"
touch "$rootfs_files_dir/.gitkeep"
printf 'custom-rootfs\n' > "$rootfs_files_dir/smoke-custom.txt"
printf 'hidden-rootfs\n' > "$rootfs_files_dir/.smoke-hidden"
printf 'well-known-rootfs\n' > "$rootfs_files_dir/.well-known/smoke.txt"
printf 'User-agent: custom\nDisallow:\n' > "$rootfs_files_dir/robots.txt"
printf '<?php echo "pwned";\n' > "$rootfs_files_dir/evil.php"
chmod 755 "$tmp_dir" "$rootfs_gitkeep_dir" "$rootfs_files_dir" "$rootfs_files_dir/.well-known"
chmod 644 "$rootfs_gitkeep_dir/.gitkeep" "$rootfs_files_dir/.gitkeep" \
    "$rootfs_files_dir/smoke-custom.txt" "$rootfs_files_dir/.smoke-hidden" \
    "$rootfs_files_dir/.well-known/smoke.txt" "$rootfs_files_dir/robots.txt" \
    "$rootfs_files_dir/evil.php"

docker network create "$network" >/dev/null

docker run --detach \
    --name "$db_container" \
    --network "$network" \
    --env MARIADB_ROOT_PASSWORD=smoke-root-password \
    --env MARIADB_DATABASE=wordpress \
    --env MARIADB_USER=wordpress \
    --env MARIADB_PASSWORD=smoke-wordpress-password \
    "$db_image" >/dev/null

docker run --detach \
    --name "$app_container" \
    --network "$network" \
    --publish "127.0.0.1:${port}:8080" \
    --env DB_HOST="$db_container" \
    --env DB_NAME=wordpress \
    --env DB_USER=wordpress \
    --env DB_PASSWORD=smoke-wordpress-password \
    --env TABLE_PREFIX=wp_ \
    --env DISABLE_WP_CRON=true \
    --env WP_CRON_INTERVAL=2 \
    --env WP_DEBUG=false \
    --volume "${rootfs_gitkeep_dir}:/data:ro" \
    "$image" >/dev/null

docker run --detach \
    --name "$secondary_app_container" \
    --network "$network" \
    --env DB_HOST="$db_container" \
    --env DB_NAME=wordpress \
    --env DB_USER=wordpress \
    --env DB_PASSWORD=smoke-wordpress-password \
    --env TABLE_PREFIX=wp_secondary_ \
    --env DISABLE_WP_CRON=true \
    --env WP_DEBUG=false \
    --volume "${rootfs_files_dir}:/data:ro" \
    "$image" >/dev/null

wait_for_db &
db_pid=$!
wait_for_ping "$app_container" "WordPress container did not expose the PHP-FPM ping endpoint" &
app_pid=$!
wait_for_ping "$secondary_app_container" "Secondary WordPress container did not become ready" &
secondary_pid=$!
wait "$db_pid" "$app_pid" "$secondary_pid"

docker exec "$app_container" sh -c 'test ! -w /usr/src/wordpress && test ! -w /usr/src/wordpress/index.php && test ! -w /usr/src/wordpress/wp-config.php && test ! -w /usr/local/bin/wp && test -w /var/www/wp-content && test ! -e "/usr/src/wordpress/*" && test ! -e /usr/src/wordpress/.gitkeep'

docker exec "$app_container" wp core install \
    --path=/usr/src/wordpress \
    --url="http://127.0.0.1:${port}" \
    --title="Smoke Test" \
    --admin_user=smokeadmin \
    --admin_password=smoke-admin-password \
    --admin_email=smoke@example.invalid \
    --skip-email >/dev/null 2>&1 &
install_primary_pid=$!

docker exec "$secondary_app_container" wp core install \
    --path=/usr/src/wordpress \
    --url="http://127.0.0.1:${port}/secondary" \
    --title="Secondary Smoke Test" \
    --admin_user=smokeadmin \
    --admin_password=smoke-admin-password \
    --admin_email=smoke@example.invalid \
    --skip-email >/dev/null 2>&1 &
install_secondary_pid=$!

wait "$install_primary_pid" "$install_secondary_pid"

secret_hash="$(docker exec "$app_container" wp eval 'echo hash("sha256", wp_salt("auth"));' --path=/usr/src/wordpress)"
secondary_secret_hash="$(docker exec "$secondary_app_container" wp eval 'echo hash("sha256", wp_salt("auth"));' --path=/usr/src/wordpress)"
test -n "$secret_hash"
test "$secret_hash" != "$secondary_secret_hash"

docker restart "$app_container" >/dev/null
wait_for_ping "$app_container" "WordPress container did not recover after restart"

test "$secret_hash" = "$(docker exec "$app_container" wp eval 'echo hash("sha256", wp_salt("auth"));' --path=/usr/src/wordpress)"

docker exec "$app_container" wp cron event schedule smoke_test_cron_hook now --path=/usr/src/wordpress >/dev/null
cron_hooks="$(docker exec "$app_container" wp cron event list --fields=hook --format=csv --path=/usr/src/wordpress)"
grep -qx 'smoke_test_cron_hook' <<<"$cron_hooks"

for attempt in $(seq 1 20); do
    cron_hooks="$(docker exec "$app_container" wp cron event list --fields=hook --format=csv --path=/usr/src/wordpress)"
    if ! grep -qx 'smoke_test_cron_hook' <<<"$cron_hooks"; then
        break
    fi

    if [ "$attempt" -eq 20 ]; then
        echo "Rootless wp-cron service did not execute due cron event" >&2
        exit 1
    fi

    sleep 1
done

app_logs="$(docker logs "$app_container" 2>&1)"
if grep -Eq 'crond:|Permission denied|the "user" directive makes sense only|directive is ignored when FPM is not running as root' <<<"$app_logs"; then
    echo "Unexpected cron, nginx, php-fpm, or permission errors in container logs" >&2
    exit 1
fi

docker exec "$app_container" php-fpm -t >/dev/null 2>&1
fpm_ini="$(docker exec "$app_container" php-fpm -i)"
grep -q '^cgi\.fix_pathinfo => Off => Off$' <<<"$fpm_ini"
grep -q '^expose_php => Off => Off$' <<<"$fpm_ini"
grep -q '^display_errors => Off => Off$' <<<"$fpm_ini"
grep -q '^max_execution_time => 60 => 60$' <<<"$fpm_ini"
grep -q '^session\.cookie_httponly => On => On$' <<<"$fpm_ini"
grep -q '^session\.use_strict_mode => On => On$' <<<"$fpm_ini"

docker exec "$app_container" wp theme install twentytwentyfive \
    --path=/usr/src/wordpress \
    --activate \
    --force >/dev/null 2>&1

status_body="$(docker exec "$app_container" sh -c 'wget -qO- http://127.0.0.1:8080/status')"
grep -q '^pool:.*www' <<<"$status_body"

curl --fail --silent --show-error \
    --dump-header "$tmp_dir/first.headers" \
    --output "$tmp_dir/first.body" \
    "http://127.0.0.1:${port}/"

curl --fail --silent --show-error \
    --dump-header "$tmp_dir/second.headers" \
    --output "$tmp_dir/second.body" \
    "http://127.0.0.1:${port}/"

grep -Eiq '^HTTP/[^ ]+ 200 ' "$tmp_dir/first.headers"
grep -Eiq '^HTTP/[^ ]+ 200 ' "$tmp_dir/second.headers"
grep -Eiq '^X-FastCGI-Cache:[[:space:]]*MISS' "$tmp_dir/first.headers"
grep -Eiq '^X-FastCGI-Cache:[[:space:]]*HIT' "$tmp_dir/second.headers"
test -s "$tmp_dir/first.body"
test -s "$tmp_dir/second.body"

for header_file in "$tmp_dir/first.headers" "$tmp_dir/second.headers"; do
    grep -Eiq '^X-Frame-Options:[[:space:]]*SAMEORIGIN' "$header_file"
    grep -Eiq '^X-Content-Type-Options:[[:space:]]*nosniff' "$header_file"
    grep -Eiq '^Referrer-Policy:[[:space:]]*strict-origin-when-cross-origin' "$header_file"
    grep -Eiq '^Permissions-Policy:[[:space:]]*camera=\(\), geolocation=\(\), microphone=\(\)' "$header_file"
done

curl --fail --silent --show-error \
    --dump-header "$tmp_dir/asset.headers" \
    --output "$tmp_dir/asset.body" \
    "http://127.0.0.1:${port}/wp-content/themes/twentytwentyfive/style.css"

grep -Eiq '^HTTP/[^ ]+ 200 ' "$tmp_dir/asset.headers"
grep -Eiq '^Cache-Control:.*public, max-age=2592000, immutable' "$tmp_dir/asset.headers"
grep -Eiq '^X-Content-Type-Options:[[:space:]]*nosniff' "$tmp_dir/asset.headers"
test -s "$tmp_dir/asset.body"

docker exec "$app_container" wp rewrite structure '/%postname%/' \
    --path=/usr/src/wordpress >/dev/null 2>&1

curl --fail --silent --show-error \
    --dump-header "$tmp_dir/robots.headers" \
    --output "$tmp_dir/robots.body" \
    "http://127.0.0.1:${port}/robots.txt"

grep -Eiq '^HTTP/[^ ]+ 200 ' "$tmp_dir/robots.headers"
grep -Eiq '^X-FastCGI-Cache:[[:space:]]*BYPASS' "$tmp_dir/robots.headers"
grep -Eiq '^X-Content-Type-Options:[[:space:]]*nosniff' "$tmp_dir/robots.headers"
grep -qi '^User-agent:' "$tmp_dir/robots.body"

for blocked_path in /wp-cron.php /wp-config.php /readme.html /wp-content/debug.log; do
    blocked_status="$(curl --silent --show-error --output /dev/null --write-out '%{http_code}' "http://127.0.0.1:${port}${blocked_path}")"
    test "$blocked_status" = "403"
done

for attempt in 1 2; do
    curl --fail --silent --show-error \
        --header 'Cookie: custom_private_session=smoke-test' \
        --dump-header "$tmp_dir/cookie-${attempt}.headers" \
        --output /dev/null \
        "http://127.0.0.1:${port}/"
    grep -Eiq '^X-FastCGI-Cache:[[:space:]]*BYPASS' "$tmp_dir/cookie-${attempt}.headers"
done

docker run --rm \
    --network "$network" \
    --env SECONDARY_HOST="$secondary_app_container" \
    --entrypoint /bin/sh \
    curlimages/curl:8.23.0 \
    -c '
      set -eu
      body="$(curl --fail --silent --show-error -D /tmp/custom.h "http://${SECONDARY_HOST}:8080/smoke-custom.txt")"
      test "$body" = "custom-rootfs"
      grep -Eiq "^X-Content-Type-Options:[[:space:]]*nosniff" /tmp/custom.h

      wk_body="$(curl --fail --silent --show-error -D /tmp/wk.h "http://${SECONDARY_HOST}:8080/.well-known/smoke.txt")"
      test "$wk_body" = "well-known-rootfs"
      grep -Eiq "^X-Content-Type-Options:[[:space:]]*nosniff" /tmp/wk.h

      robots_body="$(curl --fail --silent --show-error -D /tmp/robots.h "http://${SECONDARY_HOST}:8080/robots.txt")"
      printf "%s\n" "$robots_body" | grep -q "^User-agent: custom$"
      grep -Eiq "^Cache-Control:.*no-cache" /tmp/robots.h

      test "$(curl --silent --output /dev/null --write-out "%{http_code}" "http://${SECONDARY_HOST}:8080/.gitkeep")" = "403"
      test "$(curl --silent --output /dev/null --write-out "%{http_code}" "http://${SECONDARY_HOST}:8080/.smoke-hidden")" = "403"
      test "$(curl --silent --output /dev/null --write-out "%{http_code}" "http://${SECONDARY_HOST}:8080/evil.php")" = "404"
    '

docker run --rm \
    --network "$network" \
    --env APP_HOST="$app_container" \
    --entrypoint /bin/sh \
    curlimages/curl:8.23.0 \
    -c 'for client_ip in 198.51.100.10 203.0.113.10; do for attempt in $(seq 1 15); do status="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --header "CF-Connecting-IP: ${client_ip}" "http://${APP_HOST}:8080/wp-login.php")"; test "$status" != 429 || exit 1; done; done; rate_limited=0; for attempt in $(seq 1 10); do status="$(curl --silent --show-error --output /dev/null --write-out "%{http_code}" --header "CF-Connecting-IP: 198.51.100.10" "http://${APP_HOST}:8080/wp-login.php")"; if [ "$status" = "429" ]; then rate_limited=1; break; fi; done; test "$rate_limited" = 1'

echo "Generic WordPress container smoke tests passed"
