#!/usr/bin/env bash
set -Eeuo pipefail

deploy_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_file="${deploy_dir}/compose.production.yml"
env_file="${deploy_dir}/.env"

if [[ ! -f "${env_file}" ]]; then
  echo "Missing ${env_file}" >&2
  exit 1
fi

compose=(docker compose --env-file "${env_file}" -f "${compose_file}")
previous_frontend="$("${compose[@]}" ps -q frontend | xargs -r docker inspect --format '{{.Config.Image}}' 2>/dev/null || true)"
previous_backend="$("${compose[@]}" ps -q backend | xargs -r docker inspect --format '{{.Config.Image}}' 2>/dev/null || true)"

rollback() {
  if [[ -n "${previous_frontend}" && -n "${previous_backend}" ]]; then
    echo "Verification failed; restoring previous application images" >&2
    FRONTEND_IMAGE="${previous_frontend}" BACKEND_IMAGE="${previous_backend}" \
      "${compose[@]}" up -d --wait frontend backend caddy
  fi
}
trap rollback ERR

"${compose[@]}" pull
"${compose[@]}" up -d --wait --remove-orphans

set -a
source "${env_file}"
set +a
curl --fail --silent --show-error --retry 12 --retry-delay 5 \
  "${HEALTHCHECK_URL:?Set HEALTHCHECK_URL in .env}" > /dev/null

trap - ERR
"${compose[@]}" ps
echo "Deployment verified at ${HEALTHCHECK_URL}"
