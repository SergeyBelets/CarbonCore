# Images of the CarbonCore services, built from the repository root:
#   docker build -f deploy/Dockerfile --target service --build-arg WORKSPACE=relayer -t carboncore-relayer .
#   docker build -f deploy/Dockerfile --target web --build-arg NETWORKS="sepolia mainnet" -t carboncore-web .
# Configuration comes from config/config.js and config/deployments.json baked into the image;
# secrets and the network name come from the environment at run time.

# Base images come from config.hosting (deploy/ec2/render.mjs passes them).
ARG NODE_IMAGE
ARG CADDY_IMAGE

FROM ${NODE_IMAGE} AS manifests
WORKDIR /app
COPY package.json package-lock.json ./
COPY config/package.json config/
COPY relayer/package.json relayer/
COPY backend/package.json backend/
COPY indexer/package.json indexer/
COPY frontend/package.json frontend/

# Node service (relayer, backend or indexer). TypeScript runs directly (Node type stripping).
FROM manifests AS service
ARG WORKSPACE
RUN test -n "${WORKSPACE}" && npm ci --omit=dev --workspace "@carboncore/${WORKSPACE}" && npm cache clean --force
COPY config config
COPY abi abi
COPY shared shared
COPY ${WORKSPACE} ${WORKSPACE}
# Ponder regenerates files (ponder-env.d.ts, generated/, .ponder/) in its folder at start.
RUN mkdir -p /app/relay-state && chown -R node:node /app/${WORKSPACE} /app/relay-state
WORKDIR /app/${WORKSPACE}
USER node
ENTRYPOINT ["npm", "start", "--"]

# Frontend builds, one per network (the Vite mode is the network name), into /out/<network>.
FROM manifests AS web-build
ARG NETWORKS
RUN npm ci --workspace @carboncore/frontend
COPY config config
COPY abi abi
COPY shared shared
COPY frontend frontend
WORKDIR /app/frontend
RUN test -n "${NETWORKS}" && npx tsc --noEmit && for n in ${NETWORKS}; do npx vite build --mode "$n" --outDir "/out/$n" || exit 1; done

# Static frontend served by Caddy, which also terminates TLS and proxies the services.
FROM ${CADDY_IMAGE} AS web
COPY --from=web-build /out /srv
