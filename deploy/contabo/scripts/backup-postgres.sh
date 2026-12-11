#!/usr/bin/env bash
set -Eeuo pipefail

deploy_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
compose_file="${deploy_dir}/compose.production.yml"
env_file="${deploy_dir}/.env"
backup_dir="${BACKUP_DIR:-${deploy_dir}/backups}"
timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
dump_file="${backup_dir}/personal-blog-${timestamp}.dump"
tmp_file="${dump_file}.partial"

if [[ ! -f "${env_file}" ]]; then
  echo "Missing ${env_file}" >&2
  exit 1
fi

umask 077
mkdir -p "${backup_dir}"
trap 'rm -f "${tmp_file}"' EXIT

compose=(docker compose --env-file "${env_file}" -f "${compose_file}")
"${compose[@]}" exec -T postgres sh -ceu \
  'pg_dump --format=custom --compress=9 --no-owner --no-acl --username="$POSTGRES_USER" --dbname="$POSTGRES_DB"' \
  > "${tmp_file}"

if [[ ! -s "${tmp_file}" ]]; then
  echo "PostgreSQL produced an empty backup" >&2
  exit 1
fi

"${compose[@]}" exec -T postgres pg_restore --list < "${tmp_file}" > /dev/null
mv "${tmp_file}" "${dump_file}"
sha256sum "${dump_file}" > "${dump_file}.sha256"
trap - EXIT

if grep -q '^RESTIC_REPOSITORY=.' "${env_file}"; then
  set -a
  # The production .env is owner-readable only and uses shell-compatible values.
  source "${env_file}"
  set +a

  for required_name in RESTIC_REPOSITORY RESTIC_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY; do
    required_value="${!required_name:-}"
    if [[ -z "${required_value}" || "${required_value}" == *REPLACE* ]]; then
      echo "${required_name} is not configured" >&2
      exit 1
    fi
  done

  restic backup "${dump_file}" "${dump_file}.sha256"
  restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6
  rm -f "${dump_file}" "${dump_file}.sha256"
  echo "Created, verified, and uploaded ${dump_file}"
else
  echo "Created and verified ${dump_file}"
fi
