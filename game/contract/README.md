# Runtime contract payload

The three JSON files below are the small runtime payload the exported game
needs to validate floors, resolve shipped motifs, and offer the First Loan
without a repository checkout.
The canonical contract remains the sibling `contract/` directory. Keep this
payload synchronized with:

```sh
./scripts/sync-game-contract.sh
```

CI checks that the committed copies are byte-for-byte identical before running
the game tests.
