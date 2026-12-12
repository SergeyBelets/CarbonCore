# relayer

Meta-transaction relayer service. Accepts EIP-712 signed requests from the frontend, checks SponsorshipPolicy on-chain, submits via Forwarder. Relayer key only from environment / AWS Secrets Manager.
