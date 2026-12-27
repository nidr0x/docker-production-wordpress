#!/usr/bin/env bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

run_smoke=false
if [[ "${1:-}" == "--smoke" ]]; then
    run_smoke=true
fi

tmp_dir="$(mktemp -d)"
cleanup() {
    rm -rf "$tmp_dir"
}
trap cleanup EXIT

names=()
pids=()

start_check() {
    local name="$1"
    shift
    local log_file="${tmp_dir}/${name}.log"
    names+=("$name")
    (
        "$@"
    ) >"$log_file" 2>&1 &
    pids+=("$!")
}

run_shellcheck() {
    shellcheck scripts/*.sh
    shellcheck --shell=sh config/s6-overlay/services.d/*/run
}

run_yaml_parse() {
    ruby -ryaml -e 'ARGV.each { |f| YAML.load_file(f) }' \
        .github/workflows/ci.yml \
        .github/workflows/release.yml \
        .github/actions/validate-repo/action.yml \
        docker-compose.yml \
        container-compose.yml \
        .trivyignore.yaml \
        .hadolint.yaml \
        lefthook.yml
}

run_trivy_config() {
    if trivy config --ignorefile .trivyignore.yaml --severity CRITICAL,HIGH --exit-code 1 . 2>"${tmp_dir}/trivy_err.log"; then
        cat "${tmp_dir}/trivy_err.log"
        return 0
    fi

    if grep -Eqi '403|network|connection|dial|resolve|policy' "${tmp_dir}/trivy_err.log"; then
        trivy config --skip-check-update --ignorefile .trivyignore.yaml --severity CRITICAL,HIGH --exit-code 1 .
    else
        cat "${tmp_dir}/trivy_err.log" >&2
        return 1
    fi
}

start_check "wp-version" scripts/read-wp-version.sh Dockerfile

if command -v shellcheck >/dev/null 2>&1; then
    start_check "shellcheck" run_shellcheck
else
    echo "SKIP: shellcheck (not installed)"
fi

if command -v hadolint >/dev/null 2>&1; then
    start_check "hadolint" hadolint Dockerfile mariadb.Dockerfile
else
    echo "SKIP: hadolint (not installed)"
fi

if command -v ruby >/dev/null 2>&1; then
    start_check "yaml-parse" run_yaml_parse
else
    echo "SKIP: yaml-parse (ruby not installed)"
fi

if command -v actionlint >/dev/null 2>&1; then
    start_check "actionlint" actionlint
else
    echo "SKIP: actionlint (not installed)"
fi

if command -v trivy >/dev/null 2>&1; then
    start_check "trivy-config" run_trivy_config
else
    echo "SKIP: trivy-config (not installed)"
fi

failed=0
for i in "${!pids[@]}"; do
    name="${names[$i]}"
    pid="${pids[$i]}"
    log_file="${tmp_dir}/${name}.log"
    if wait "$pid"; then
        echo "PASS: ${name}"
        if [[ "$name" == "wp-version" ]]; then
            echo "      version=$(cat "$log_file")"
        fi
    else
        echo "FAIL: ${name}" >&2
        sed 's/^/      /' "$log_file" >&2
        failed=1
    fi
done

if [[ "$failed" -ne 0 ]]; then
    exit 1
fi

if [[ "$run_smoke" == "true" ]]; then
    if ! command -v docker >/dev/null 2>&1; then
        echo "FAIL: --smoke requires docker" >&2
        exit 1
    fi
    image_tag="wordpress:local-ci-$$"
    echo "Building ${image_tag} for smoke tests..."
    docker build -t "$image_tag" .
    scripts/smoke-wordpress-container.sh "$image_tag"
fi

echo "All local CI checks passed."
