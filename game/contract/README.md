# Runtime contract payload

The two JSON files below are the small runtime payload the exported game needs
to validate floors and resolve shipped motifs without a repository checkout.
The canonical contract remains the sibling `contract/` directory. Keep this
payload synchronized with:

```sh
./scripts/sync-game-contract.sh
```

CI checks that the committed copies are byte-for-byte identical before running
the game tests.
