#!/usr/bin/env bash
# Builds and (re)starts the CarbonCore stacks on the EC2 server. Run from the repository root as root:
#   sudo deploy/ec2/start.sh
# Every setting comes from config/config.js (rendered by deploy/ec2/render.mjs); secrets come from
# AWS Secrets Manager through the instance role and are written only to a tmpfs.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

# Render with the Node image named in config.hosting.nodeImage (the host needs no Node.js).
node_image="$(grep -oP 'nodeImage: "\K[^"]+' config/config.js)"
test -n "$node_image" || { echo "config.hosting.nodeImage not found" >&2; exit 1; }
docker run --rm -v "$repo":/app -w /app -u "$(stat -c %u:%g "$repo")" "$node_image" node deploy/ec2/render.mjs

out="$repo/deploy/ec2/out"
# shellcheck source=/dev/null
source "$out/server.env"

# Postgres password: generated once, kept in STATE_DIR.
install -d -m 700 "$STATE_DIR"
if [ ! -f "$STATE_DIR/postgres.env" ]; then
  umask 077
  echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > "$STATE_DIR/postgres.env"
fi
pg_password="$(sed -n 's/^POSTGRES_PASSWORD=//p' "$STATE_DIR/postgres.env")"
test -n "$pg_password" || { echo "$STATE_DIR/postgres.env has no POSTGRES_PASSWORD" >&2; exit 1; }

# Secrets live in memory only.
install -d -m 700 "$SECRETS_DIR"
mountpoint -q "$SECRETS_DIR" || mount -t tmpfs -o size=1m,mode=0700 tmpfs "$SECRETS_DIR"
umask 077
declare -A secret_cache=()
while IFS=$'\t' read -r secret_id key file env_name; do
  [ -z "$secret_id" ] && continue
  if [ "$secret_id" = "-" ]; then
    value="postgres://${POSTGRES_USER}:${pg_password}@postgres:5432/${POSTGRES_DB}"
  else
    if [ -z "${secret_cache[$secret_id]+x}" ]; then
      secret_cache[$secret_id]="$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$secret_id" --query SecretString --output text)"
    fi
    value="$(jq -er --arg k "$key" '.[$k] | select(type == "string" and length > 0)' <<<"${secret_cache[$secret_id]}")" \
      || { echo "Secret $secret_id has no non-empty string key \"$key\"" >&2; exit 1; }
    case "$key" in
      rpcUrl|indexerRpcUrl) [[ "$value" =~ ^https://[^[:space:]\$]+$ ]] \
        || { echo "Secret $secret_id: $key must be an https URL without spaces or \$" >&2; exit 1; } ;;
      relayerPrivateKey) [[ "$value" =~ ^0x[0-9a-fA-F]{64}$ ]] \
        || { echo "Secret $secret_id: relayerPrivateKey must be 0x + 64 hex characters" >&2; exit 1; } ;;
    esac
  fi
  printf '%s=%s\n' "$env_name" "$value" > "$file"
done < "$out/secrets.tsv"

docker compose -f "$out/compose.json" up -d --build --remove-orphans
docker compose -f "$out/compose.json" ps
