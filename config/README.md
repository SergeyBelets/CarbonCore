# config

Single source of configuration for the whole platform (`config.js`): networks, chainId, RPC env-variable names (never keys), contract addresses (written by deploy scripts), documents bucket (documents.carboncore.earth), relayer endpoint, role identifiers.

Rules: no hardcoded addresses/URLs/keys elsewhere, no fallbacks, no mocks. Secrets come only from environment / AWS Secrets Manager.
