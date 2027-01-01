# Verification

The CI and release maintainer owns `verify.yml`. It runs `npm run verify` on pushes and pull requests with read-only repository access. Use the same command in a fresh checkout with submodules initialized, Node 24, Foundry and Chrome. Set CHROME_BIN if Chrome is outside the default path. No deployment key is required.

The size report covers the 15 deployed contracts including the reference data store. It checks EIP-170 runtime code and EIP-3860 initcode with encoded constructor arguments. The warning starts at 80% of each limit. The limit itself passes with a warning and a larger value fails. The uploaded JSON identifies the commit and the hashes of build templates. Compare the actual deployment and immutable addresses separately before admitting writes.

The form tests use an isolated browser fixture. See the release checklist in `docs/pr5-fixes.md`.
