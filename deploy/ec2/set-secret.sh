#!/usr/bin/env bash
# Replaces one value in the Secrets Manager secret of a network, asking for it with hidden input.
# Run in AWS CloudShell from the repository root (after `node deploy/ec2/render.mjs`):
#   bash deploy/ec2/set-secret.sh <network> rpcUrl
#   bash deploy/ec2/set-secret.sh <network> indexerRpcUrl
#   bash deploy/ec2/set-secret.sh <network> relayerPrivateKey
# The value is validated before it is stored; the previous version is pushed out of AWSPREVIOUS.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
source "$here/out/provision.env"
network="${1:?usage: set-secret.sh <network> rpcUrl|indexerRpcUrl|relayerPrivateKey}"
key="${2:?usage: set-secret.sh <network> rpcUrl|indexerRpcUrl|relayerPrivateKey}"
[[ " $NETWORKS " == *" $network "* ]] || { echo "Network $network is not in hosting.networks ($NETWORKS)" >&2; exit 1; }
id="${SECRET_PREFIX}${network}"

read -rsp "New $key for $network: " value; echo
case "$key" in
  rpcUrl|indexerRpcUrl) [[ "$value" =~ ^https://[^[:space:]\$]+$ ]] || { echo "$key must be an https URL without spaces or \$" >&2; exit 1; } ;;
  relayerPrivateKey) [[ "$value" =~ ^0x[0-9a-fA-F]{64}$ ]] || { echo "relayerPrivateKey must be 0x + 64 hex characters" >&2; exit 1; } ;;
  *) echo "Unknown key $key (rpcUrl, indexerRpcUrl or relayerPrivateKey)" >&2; exit 1 ;;
esac

current="$(aws secretsmanager get-secret-value --region "$AWS_REGION" --secret-id "$id" --query SecretString --output text)"
updated="$(jq -c --arg k "$key" --arg v "$value" '.[$k] = $v' <<<"$current")"
unset value
# Twice, so the old value no longer stays as AWSPREVIOUS.
for _ in 1 2; do
  aws secretsmanager put-secret-value --region "$AWS_REGION" --secret-id "$id" --secret-string "$updated" >/dev/null
done
echo "$id: $key updated. Restart on the server: sudo /opt/carboncore/deploy/ec2/start.sh"
