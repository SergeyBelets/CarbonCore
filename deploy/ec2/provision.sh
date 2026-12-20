#!/usr/bin/env bash
# One-time AWS setup of the CarbonCore server, run in AWS CloudShell from a clone of the repository:
#   node deploy/ec2/render.mjs && bash deploy/ec2/provision.sh
# Creates (or reuses, when it already exists) every resource it names:
#   - Secrets Manager secret per network (asks for the RPC URL, the indexer RPC URL and the relayer key, hidden input)
#   - S3 documents bucket: public read under the public prefix only, CORS for the frontends
#   - IAM role + instance profile: read its secrets, write/read the bucket, SSM Session Manager
#   - security group: 80/tcp, 443/tcp, 443/udp (no SSH; shell access goes through Session Manager)
#   - EC2 instance (Ubuntu, Docker, the repository cloned) with an Elastic IP
#   - Route 53 A records of every public hostname
# All names and sizes come from config/config.js through deploy/ec2/out/provision.env.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
source "$here/out/provision.env"
export AWS_DEFAULT_REGION="$AWS_REGION"
account="$(aws sts get-caller-identity --query Account --output text)"
echo "Account $account, region $AWS_REGION"

# --- Secrets ---------------------------------------------------------------------------------
for network in $NETWORKS; do
  id="${SECRET_PREFIX}${network}"
  if aws secretsmanager describe-secret --secret-id "$id" >/dev/null 2>&1; then
    echo "Secret $id exists (kept)"
    continue
  fi
  read -rsp "RPC URL for $network: " rpc; echo
  read -rsp "Indexer RPC URL for $network (separate provider key): " indexer_rpc; echo
  read -rsp "Relayer private key for $network (0x...): " key; echo
  [[ "$rpc" =~ ^https:// ]] || { echo "RPC URL must start with https://" >&2; exit 1; }
  [[ "$indexer_rpc" =~ ^https:// ]] || { echo "Indexer RPC URL must start with https://" >&2; exit 1; }
  [[ "$key" =~ ^0x[0-9a-fA-F]{64}$ ]] || { echo "Relayer key must be 0x + 64 hex characters" >&2; exit 1; }
  aws secretsmanager create-secret --name "$id" \
    --secret-string "$(jq -n --arg r "$rpc" --arg i "$indexer_rpc" --arg k "$key" '{rpcUrl: $r, indexerRpcUrl: $i, relayerPrivateKey: $k}')" >/dev/null
  unset rpc indexer_rpc key
  echo "Secret $id created"
done

# --- Documents bucket ------------------------------------------------------------------------
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  echo "Bucket $BUCKET exists (kept, policy and CORS are applied again)"
else
  aws s3api create-bucket --bucket "$BUCKET" --region "$BUCKET_REGION" \
    --create-bucket-configuration "LocationConstraint=$BUCKET_REGION" >/dev/null
  echo "Bucket $BUCKET created"
fi
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=false,RestrictPublicBuckets=false
aws s3api put-bucket-policy --bucket "$BUCKET" --policy "$(jq -n --arg b "$BUCKET" --arg p "$DOCS_PREFIX" '{
  Version: "2012-10-17",
  Statement: [{ Sid: "PublicDocuments", Effect: "Allow", Principal: "*", Action: "s3:GetObject",
                Resource: "arn:aws:s3:::\($b)/\($p)*" }]
}')"
origins_json="$(printf '%s\n' $APP_ORIGINS | jq -R . | jq -s .)"
aws s3api put-bucket-cors --bucket "$BUCKET" --cors-configuration "$(jq -n --argjson o "$origins_json" '{
  CORSRules: [{ AllowedOrigins: $o, AllowedMethods: ["GET", "PUT"],
                AllowedHeaders: ["content-type", "x-amz-checksum-sha256"], MaxAgeSeconds: 3600 }]
}')"
echo "Bucket policy (public read of $DOCS_PREFIX only) and CORS ($APP_ORIGINS) applied"

# --- IAM role --------------------------------------------------------------------------------
if ! aws iam get-role --role-name "$RESOURCE_NAME" >/dev/null 2>&1; then
  aws iam create-role --role-name "$RESOURCE_NAME" --assume-role-policy-document '{
    "Version": "2012-10-17",
    "Statement": [{ "Effect": "Allow", "Principal": { "Service": "ec2.amazonaws.com" }, "Action": "sts:AssumeRole" }]
  }' >/dev/null
  aws iam attach-role-policy --role-name "$RESOURCE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
  echo "Role $RESOURCE_NAME created"
fi
aws iam put-role-policy --role-name "$RESOURCE_NAME" --policy-name "$RESOURCE_NAME" --policy-document "$(jq -n \
  --arg secrets "arn:aws:secretsmanager:$AWS_REGION:$account:secret:${SECRET_PREFIX}*" \
  --arg bucket "arn:aws:s3:::$BUCKET" --arg pub "$DOCS_PREFIX" --arg kyc "$KYC_PREFIX" '{
  Version: "2012-10-17",
  Statement: [
    { Effect: "Allow", Action: "secretsmanager:GetSecretValue", Resource: $secrets },
    { Effect: "Allow", Action: ["s3:PutObject", "s3:GetObject"], Resource: ["\($bucket)/\($pub)*", "\($bucket)/\($kyc)*"] }
  ]
}')"
if ! aws iam get-instance-profile --instance-profile-name "$RESOURCE_NAME" >/dev/null 2>&1; then
  aws iam create-instance-profile --instance-profile-name "$RESOURCE_NAME" >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name "$RESOURCE_NAME" --role-name "$RESOURCE_NAME"
  echo "Instance profile $RESOURCE_NAME created; waiting for IAM to propagate"
  sleep 15
fi

# --- Security group --------------------------------------------------------------------------
vpc="$(aws ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)"
[ "$vpc" != "None" ] || { echo "No default VPC in $AWS_REGION" >&2; exit 1; }
sg="$(aws ec2 describe-security-groups --filters Name=group-name,Values="$RESOURCE_NAME" Name=vpc-id,Values="$vpc" \
  --query 'SecurityGroups[0].GroupId' --output text)"
if [ "$sg" = "None" ]; then
  sg="$(aws ec2 create-security-group --group-name "$RESOURCE_NAME" --description "CarbonCore web" --vpc-id "$vpc" \
    --query GroupId --output text)"
  aws ec2 authorize-security-group-ingress --group-id "$sg" --ip-permissions \
    'IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges=[{CidrIp=0.0.0.0/0}],Ipv6Ranges=[{CidrIpv6=::/0}]' \
    'IpProtocol=tcp,FromPort=443,ToPort=443,IpRanges=[{CidrIp=0.0.0.0/0}],Ipv6Ranges=[{CidrIpv6=::/0}]' \
    'IpProtocol=udp,FromPort=443,ToPort=443,IpRanges=[{CidrIp=0.0.0.0/0}],Ipv6Ranges=[{CidrIpv6=::/0}]' >/dev/null
  echo "Security group $sg created"
fi

# --- Instance --------------------------------------------------------------------------------
instance="$(aws ec2 describe-instances --filters Name=tag:Name,Values="$RESOURCE_NAME" \
  Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[0].Instances[0].InstanceId' --output text)"
if [ "$instance" = "None" ]; then
  ami="$(aws ssm get-parameter --name "$AMI_PARAMETER" --query Parameter.Value --output text)"
  user_data="$(cat <<EOF
#!/bin/bash
set -euxo pipefail
fallocate -l ${SWAP_GB}G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
apt-get update
apt-get install -y jq git openssl unzip
curl -fsSL https://get.docker.com | sh
snap install aws-cli --classic
git clone --branch '$REPO_BRANCH' '$REPO_URL' '$SERVER_DIR'
EOF
)"
  instance="$(aws ec2 run-instances --image-id "$ami" --instance-type "$INSTANCE_TYPE" \
    --iam-instance-profile Name="$RESOURCE_NAME" --security-group-ids "$sg" \
    --metadata-options HttpTokens=required,HttpPutResponseHopLimit=2 \
    --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeSize=$DISK_GB,VolumeType=gp3}" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$RESOURCE_NAME}]" \
    --user-data "$user_data" --query 'Instances[0].InstanceId' --output text)"
  echo "Instance $instance launched"
fi
aws ec2 wait instance-running --instance-ids "$instance"

# --- Elastic IP ------------------------------------------------------------------------------
alloc="$(aws ec2 describe-addresses --filters Name=tag:Name,Values="$RESOURCE_NAME" --query 'Addresses[0].AllocationId' --output text)"
if [ "$alloc" = "None" ]; then
  alloc="$(aws ec2 allocate-address --domain vpc \
    --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=$RESOURCE_NAME}]" --query AllocationId --output text)"
fi
aws ec2 associate-address --instance-id "$instance" --allocation-id "$alloc" >/dev/null
ip="$(aws ec2 describe-addresses --allocation-ids "$alloc" --query 'Addresses[0].PublicIp' --output text)"
echo "Elastic IP $ip on $instance"

# --- DNS -------------------------------------------------------------------------------------
zone="$(aws route53 list-hosted-zones-by-name --dns-name "$DNS_ZONE." --max-items 1 \
  --query "HostedZones[?Name=='$DNS_ZONE.'].Id | [0]" --output text)"
[ "$zone" != "None" ] || { echo "No Route 53 hosted zone $DNS_ZONE" >&2; exit 1; }
changes="$(for h in $HOSTS; do
  jq -n --arg h "$h" --arg ip "$ip" '{Action: "UPSERT", ResourceRecordSet: {Name: $h, Type: "A", TTL: 300, ResourceRecords: [{Value: $ip}]}}'
done | jq -s '{Changes: .}')"
aws route53 change-resource-record-sets --hosted-zone-id "$zone" --change-batch "$changes" >/dev/null
echo "DNS A records -> $ip: $HOSTS"

echo
echo "Done. Open a shell on the server and start the stacks:"
echo "  aws ssm start-session --target $instance"
echo "  sudo $SERVER_DIR/deploy/ec2/start.sh"
