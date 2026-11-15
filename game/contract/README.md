# Runtime contract payload

The JSON files below are the small runtime payload the exported game needs to
validate floors, resolve shipped motifs and backlash, offer the First Loan, and
carry the verb marks without a repository checkout.
The canonical contract remains the sibling `contract/` directory. Keep this
payload synchronized with:

```sh
./scripts/sync-game-contract.sh
```

CI checks that the committed copies are byte-for-byte identical before running
the game tests.
