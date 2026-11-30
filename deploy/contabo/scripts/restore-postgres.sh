#!/usr/bin/env bash
set -Eeuo pipefail

deploy_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_file="${deploy_dir}/compose.production.yml"
env_file="${deploy_dir}/.env"
dump_file="${1:-}"

if [[ -z "${dump_file}" || ! -f "${dump_file}" ]]; then
  echo "Usage: CONFIRM_RESTORE=personal_blog $0 /absolute/path/to/backup.dump" >&2
  exit 1
fi
if [[ "${CONFIRM_RESTORE:-}" != "personal_blog" ]]; then
  echo "Refusing destructive restore: set CONFIRM_RESTORE=personal_blog" >&2
  exit 1
fi
if [[ ! -f "${env_file}" ]]; then
  echo "Missing ${env_file}" >&2
  exit 1
fi

compose=(docker compose --env-file "${env_file}" -f "${compose_file}")
"${compose[@]}" exec -T postgres pg_restore --list < "${dump_file}" > /dev/null

database_name="$("${compose[@]}" exec -T postgres printenv POSTGRES_DB | tr -d '\r')"
database_user="$("${compose[@]}" exec -T postgres printenv POSTGRES_USER | tr -d '\r')"
if [[ ! "${database_name}" =~ ^[a-zA-Z0-9_]+$ || ! "${database_user}" =~ ^[a-zA-Z0-9_]+$ ]]; then
  echo "Unsafe PostgreSQL identifier in container configuration" >&2
  exit 1
fi

"${compose[@]}" stop backend
restore_failed=true
trap 'if [[ "${restore_failed}" == true ]]; then "${compose[@]}" up -d backend; fi' EXIT

"${compose[@]}" exec -T postgres psql --username "${database_user}" --dbname postgres \
  --set ON_ERROR_STOP=1 --command \
  "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '${database_name}' AND pid <> pg_backend_pid();"
"${compose[@]}" exec -T postgres dropdb --if-exists --username "${database_user}" "${database_name}"
"${compose[@]}" exec -T postgres createdb --username "${database_user}" --owner "${database_user}" "${database_name}"
"${compose[@]}" exec -T postgres pg_restore --exit-on-error --no-owner --no-acl \
  --username "${database_user}" --dbname "${database_name}" < "${dump_file}"

"${compose[@]}" up -d --wait backend
restore_failed=false
trap - EXIT
echo "Restored ${dump_file} into ${database_name}"
