// Renders the server files of the single-EC2 hosting from config/config.js:
//   deploy/ec2/out/compose.json  Docker Compose project (Postgres, Caddy, and indexer/backend/relayer per network)
//   deploy/ec2/out/Caddyfile     TLS, static frontends and reverse proxy, hostnames taken from the network URLs
//   deploy/ec2/out/secrets.tsv   which Secrets Manager key goes into which env file (read by start.sh)
//   deploy/ec2/out/server.env    directories and region for start.sh
//   deploy/ec2/out/provision.env AWS resources for provision.sh (run once in AWS CloudShell)
// Usage: node deploy/ec2/render.mjs

import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { config, required, selectNetwork } from "../../config/config.js";

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, "out");
const hosting = config.hosting;

/// Host of an https URL from the config; anything else stops the render.
function httpsHost(url, path) {
  const u = new URL(required(url, path));
  if (u.protocol !== "https:") throw new Error(`config: ${path} must be an https URL, got ${url}`);
  return u.host;
}

if (hosting.networks.length === 0) throw new Error("config: hosting.networks is empty");

const services = {
  postgres: {
    image: hosting.postgresImage,
    restart: "unless-stopped",
    environment: { POSTGRES_USER: hosting.postgresUser, POSTGRES_DB: hosting.postgresDatabase },
    env_file: [`${hosting.stateDir}/postgres.env`],
    volumes: ["pgdata:/var/lib/postgresql/data"],
    healthcheck: { test: ["CMD", "pg_isready", "-U", hosting.postgresUser], interval: "5s", timeout: "5s", retries: 20 },
  },
};
const caddy = [];
const appOrigins = [];
const secrets = [];
const hostsSeen = new Map();

function claimHost(host, owner) {
  const previous = hostsSeen.get(host);
  if (previous && previous !== owner) throw new Error(`config: host ${host} is used by both ${previous} and ${owner}`);
  hostsSeen.set(host, owner);
}

for (const name of hosting.networks) {
  const network = selectNetwork(name);
  const p = `networks.${name}`;
  const appHost = httpsHost(network.appUrl, `${p}.appUrl`);
  const apiHost = httpsHost(network.backendUrl, `${p}.backendUrl`);
  const rpcHost = httpsHost(network.rpcProxyUrl, `${p}.rpcProxyUrl`);
  const relayerHost = httpsHost(network.relayerUrl, `${p}.relayerUrl`);
  const indexerHost = httpsHost(network.indexerUrl, `${p}.indexerUrl`);
  const statusHost = httpsHost(network.indexerStatusUrl, `${p}.indexerStatusUrl`);
  if (rpcHost !== apiHost) throw new Error(`config: ${p}.rpcProxyUrl must be on the backend host ${apiHost}`);
  if (statusHost !== indexerHost) throw new Error(`config: ${p}.indexerStatusUrl must be on the indexer host ${indexerHost}`);
  if (network.indexerDatabase !== "postgres") throw new Error(`config: ${p}.indexerDatabase must be "postgres" on the server`);
  if (!(config.relayer.allowedOrigins[name] ?? []).includes(new URL(network.appUrl).origin)) {
    throw new Error(`config: relayer.allowedOrigins.${name} must include ${new URL(network.appUrl).origin}`);
  }
  if (!(config.indexer.wakeOrigins[name] ?? []).includes(new URL(network.appUrl).origin)) {
    throw new Error(`config: indexer.wakeOrigins.${name} must include ${new URL(network.appUrl).origin}`);
  }
  if (!(config.backend.allowedOrigins[name] ?? []).includes(new URL(network.appUrl).origin)) {
    throw new Error(`config: backend.allowedOrigins.${name} must include ${new URL(network.appUrl).origin}`);
  }
  for (const [host, role] of [[appHost, "app"], [apiHost, "backend"], [relayerHost, "relayer"], [indexerHost, "indexer"]]) {
    claimHost(host, `${name} ${role}`);
  }

  appOrigins.push(new URL(network.appUrl).origin);
  const secretId = `${hosting.secretPrefix}${name}`;
  const rpcEnv = `${hosting.secretsDir}/${name}.rpc.env`;
  const indexerRpcEnv = `${hosting.secretsDir}/${name}.indexer-rpc.env`;
  const relayerEnv = `${hosting.secretsDir}/${name}.relayer.env`;
  const dbEnv = `${hosting.secretsDir}/${name}.db.env`;
  secrets.push([secretId, "rpcUrl", rpcEnv, network.rpcUrlEnv]);
  secrets.push([secretId, "indexerRpcUrl", indexerRpcEnv, required(network.indexerRpcUrlEnv, `${p}.indexerRpcUrlEnv`)]);
  secrets.push([secretId, "relayerPrivateKey", relayerEnv, config.relayer.privateKeyEnv]);
  secrets.push(["-", "postgres", dbEnv, config.indexer.databaseUrlEnv]);

  const build = (workspace) => ({
    context: "../../..",
    dockerfile: "deploy/Dockerfile",
    target: "service",
    // BuildKit resolves every FROM of the Dockerfile, so both base images are passed to every target.
    args: { NODE_IMAGE: hosting.nodeImage, CADDY_IMAGE: hosting.caddyImage, WORKSPACE: workspace },
  });
  services[`indexer-${name}`] = {
    build: build("indexer"),
    image: `carboncore-indexer-${name}`,
    restart: "unless-stopped",
    // On-demand mode: the supervisor runs Ponder only while the site is used (config.indexer).
    entrypoint: ["npm", "run", "supervise", "--"],
    command: ["--schema", name, "--port", String(hosting.ports.indexer)],
    environment: { CARBONCORE_NETWORK: name },
    // Own RPC URL (secret key indexerRpcUrl): the backfill must not share the provider limit with backend and relayer.
    env_file: [indexerRpcEnv, dbEnv],
    depends_on: { postgres: { condition: "service_healthy" } },
  };
  services[`backend-${name}`] = {
    build: build("backend"),
    image: `carboncore-backend-${name}`,
    restart: "unless-stopped",
    environment: { CARBONCORE_NETWORK: name, [config.backend.portEnv]: String(hosting.ports.backend) },
    env_file: [rpcEnv],
  };
  services[`relayer-${name}`] = {
    build: build("relayer"),
    image: `carboncore-relayer-${name}`,
    restart: "unless-stopped",
    environment: { CARBONCORE_NETWORK: name, [config.relayer.portEnv]: String(hosting.ports.relayer),
      CARBONCORE_LEDGER: "/app/relay-state/usage.sqlite", CARBONCORE_RELAY_POLICY: "/app/relay-policy.json" },
    env_file: [rpcEnv, relayerEnv],
    volumes: [`relay-state-${name}:/app/relay-state`,
      { type: "bind", source: `${hosting.stateDir}/${name}.relay-policy.json`, target: "/app/relay-policy.json",
        read_only: true, bind: { create_host_path: false } }],
  };

  caddy.push(
    `# ${network.name} (${name})`,
    `${appHost} {\n\troot * /srv/${name}\n\tfile_server\n}`,
    `${apiHost} {\n\treverse_proxy backend-${name}:${hosting.ports.backend}\n}`,
    `${relayerHost} {\n\treverse_proxy relayer-${name}:${hosting.ports.relayer}\n}`,
    `${indexerHost} {\n\treverse_proxy indexer-${name}:${hosting.ports.indexer}\n}`,
    "",
  );
}

// Public documents: only objects under documents.publicPrefix, read path-style from S3
// (the bucket name contains dots, so its virtual-hosted name has no valid TLS certificate).
const docs = config.documents;
const docsHost = httpsHost(docs.publicBaseUrl, "documents.publicBaseUrl");
claimHost(docsHost, "documents");
const s3Host = `s3.${docs.region}.amazonaws.com`;
caddy.push(
  "# Public documents",
  `${docsHost} {\n\thandle /${docs.publicPrefix}* {\n\t\trewrite * /${docs.bucket}{uri}\n\t\treverse_proxy https://${s3Host} {\n\t\t\theader_up Host ${s3Host}\n\t\t}\n\t}\n\thandle {\n\t\trespond 404\n\t}\n}`,
  "",
);

services.web = {
  build: {
    context: "../../..",
    dockerfile: "deploy/Dockerfile",
    target: "web",
    args: { NODE_IMAGE: hosting.nodeImage, CADDY_IMAGE: hosting.caddyImage, NETWORKS: hosting.networks.join(" ") },
  },
  image: "carboncore-web",
  restart: "unless-stopped",
  ports: ["80:80", "443:443", "443:443/udp"],
  volumes: ["./Caddyfile:/etc/caddy/Caddyfile:ro", "caddy_data:/data", "caddy_config:/config"],
  depends_on: Object.keys(services).filter((s) => s !== "postgres"),
};

const compose = { name: "carboncore", services, volumes: { pgdata: {}, caddy_data: {}, caddy_config: {},
  ...Object.fromEntries(hosting.networks.map(n => ["relay-state-" + n, {}])) } };

mkdirSync(out, { recursive: true });
writeFileSync(join(out, "compose.json"), JSON.stringify(compose, null, 2) + "\n");
writeFileSync(join(out, "Caddyfile"), caddy.join("\n"));
writeFileSync(join(out, "secrets.tsv"), secrets.map((r) => r.join("\t")).join("\n") + "\n");
writeFileSync(
  join(out, "server.env"),
  [
    `AWS_REGION=${hosting.awsRegion}`,
    `SECRETS_DIR=${hosting.secretsDir}`,
    `STATE_DIR=${hosting.stateDir}`,
    `POSTGRES_USER=${hosting.postgresUser}`,
    `POSTGRES_DB=${hosting.postgresDatabase}`,
  ].join("\n") + "\n",
);
/// Single-quoted shell value.
const sh = (v) => `'${String(v).replaceAll("'", "'\\''")}'`;
const provision = {
  AWS_REGION: hosting.awsRegion,
  RESOURCE_NAME: hosting.resourceName,
  AMI_PARAMETER: hosting.amiParameter,
  INSTANCE_TYPE: hosting.instanceType,
  DISK_GB: hosting.diskGb,
  SWAP_GB: hosting.swapGb,
  DNS_ZONE: hosting.dnsZone,
  REPO_URL: hosting.repoUrl,
  REPO_BRANCH: hosting.repoBranch,
  SERVER_DIR: hosting.serverDir,
  SECRET_PREFIX: hosting.secretPrefix,
  NETWORKS: hosting.networks.join(" "),
  HOSTS: [...hostsSeen.keys()].join(" "),
  APP_ORIGINS: appOrigins.join(" "),
  BUCKET: docs.bucket,
  BUCKET_REGION: docs.region,
  DOCS_PREFIX: docs.publicPrefix,
  KYC_PREFIX: docs.kycPrefix,
};
writeFileSync(join(out, "provision.env"), Object.entries(provision).map(([k, v]) => `${k}=${sh(v)}`).join("\n") + "\n");
console.log(`Rendered ${out} for networks: ${hosting.networks.join(", ")}`);
console.log(`DNS records (A, to the server's Elastic IP): ${[...hostsSeen.keys()].join(", ")}`);
