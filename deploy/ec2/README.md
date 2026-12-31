# deploy/ec2

> The follow-up build uses a controlled AddressBook, new ABIs, a locked initial deployment and an operator-approved release. See the [current operating guide](../../docs/remediation/README.md) before applying the older instructions below. Existing network manifests are historical.


One EC2 server runs every network listed in `config.hosting.networks`:

- **web**: Caddy. It handles TLS (Let's Encrypt), serves the frontend build of each network on its `appUrl` host and reverse-proxies the services and the public documents.
- **postgres**: one database. Each network's indexer writes to its own schema.
- **indexer-, backend-, relayer-`<network>`**: the images from `deploy/Dockerfile`.

All names, hosts, ports and sizes come from `config/config.js` (`hosting`, `networks`, `documents`). `render.mjs` turns them into `out/` (git-ignored): `compose.json`, `Caddyfile`, `secrets.tsv`, `server.env` and `provision.env`. It stops on a missing or inconsistent value.

Secrets never enter the repository. Each network has a Secrets Manager secret `hosting.secretPrefix + <network>` holding JSON keys `rpcUrl` (backend and relayer), `indexerRpcUrl` (indexer only, a separate provider key so the backfill does not share the per-second limit) and `relayerPrivateKey`. At each start, `start.sh` writes them to env files on a tmpfs. The server reads them through its instance role. The Postgres password is generated on the server.

## First setup (AWS CloudShell, region of `hosting.awsRegion`)

Before you start, have these ready:
- the network's RPC URL;
- a second RPC URL for the indexer (another provider or another key);
- a relayer wallet funded with ETH on that network. Create it with `cast wallet new`. It must not be the Admin wallet.

```
git clone https://github.com/SergeyBelets/CarbonCore.git && cd CarbonCore
node deploy/ec2/render.mjs
bash deploy/ec2/provision.sh        # asks the RPC URL and the relayer key (hidden), creates everything
```

`provision.sh` creates or reuses the following:
- the secrets;
- the documents bucket (public read under `documents.publicPrefix` only, CORS for the frontends);
- the IAM role;
- the security group (80/443 only, no SSH);
- the instance with its Elastic IP;
- the Route 53 A records.

It ends by printing the instance id.

Start the stacks: in the EC2 console use **Connect → Session Manager** (or `aws ssm start-session --target <instance id>`), then:

```
sudo /opt/carboncore/deploy/ec2/start.sh
```

Wait 2–3 minutes after launch so the instance can finish installing Docker. Caddy obtains certificates once the DNS records resolve.

After the first start:
- The relayer stops with `Relayer 0x… is not allowed in SponsorshipPolicy` until the Admin calls `SponsorshipPolicy.setRelayer(<relayer address>, true)` (Admin page of the frontend). Docker restarts it automatically.
- Add every `appUrl` host to the allowed domains of the Reown (WalletConnect) project.

## Update

```
cd /opt/carboncore && sudo git pull && sudo deploy/ec2/start.sh
```

A new secret key (for example `indexerRpcUrl` after an update that introduced it) is added in CloudShell before the update: `node deploy/ec2/render.mjs && bash deploy/ec2/set-secret.sh <network> indexerRpcUrl`. `start.sh` stops when a key is missing.

## Logs

```
sudo docker compose -f /opt/carboncore/deploy/ec2/out/compose.json logs -f --tail 100 relayer-sepolia
```

## Add mainnet later

1. Deploy the contracts.
2. Add `"mainnet"` to `hosting.networks` and commit.
3. Run `node deploy/ec2/render.mjs && bash deploy/ec2/provision.sh` again in CloudShell. It asks only for the new secret and adds the new DNS records.
4. Run the update on the server.
