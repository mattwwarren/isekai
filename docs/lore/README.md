# Lore

World material, kept as prose rather than as data.

Nothing here is a contract. The contract is `contract/`, and the standing
design decisions are [ARCHITECTURE.md](../../ARCHITECTURE.md). These documents
exist for two readers:

- **A person writing a screen, a persona, or a room name**, who needs the world
  to stay one world across floors nobody authored.
- **The oracle's prompts**, which draw vocabulary and register from here so an
  invented skill name reads like it came from the same place as the last one.
  A prompt may quote this material; it may never treat it as a rule the model
  must satisfy, because a model that fails lore fails nothing — only the Effect
  grammar can fail validation (D-GEN).

The split matters because isekai generates most of its own content. Generated
content needs a register to imitate, not a canon to obey. Lore here is written
to be *imitable*: concrete nouns, a small vocabulary, and a stated reason for
every word, so a floor the model names for the first time still sounds like the
floor before it.

## Documents

- [0001 — The One Truth](0001-the-one-truth.md) — the cosmology, the vocabulary,
  the line-by-line reading of the opening interstitial, and the reserved ground a
  future shared world may assume. Also says RFC 0004's mechanics — mana, the
  red, exhaustion, meditation, backlashes, the curve — in the world's voice.
- [0002 — The prompt register](0002-the-prompt-register.md) — which sentences in
  an oracle prompt are the world's voice and which are engineering, the reserved
  words, the persona register, and a dated check of the prompts against them.
  Read it before editing `oracle/isekai_oracle/invention/prompt.py`.
- [0003 — The account from above](0003-the-account-from-above.md) — the
  operator's baseline for the world, in the voice of the living above: the
  institutions that fell first, the endless stair, the gifts, the record at
  floor five. Each claim is set against the mechanic that already carries it
  and marked where the Descent knows better, since a surface belief is what a
  run can prove false. Reserves ground for more than one stair and for the
  world writing itself back.

The decisions this material is held to are in
[ARCHITECTURE.md](../../ARCHITECTURE.md) under `## World and voice`, most of
them from [RFC 0003](../rfcs/0003-origin-and-the-first-loan.md).
