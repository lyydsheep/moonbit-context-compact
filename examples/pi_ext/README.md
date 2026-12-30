# `pi-agent` Extension Example (`pi-coding-agent` v1.10+)

This thin TypeScript extension wires `moonbit-context-compact` into `pi-agent` via its 3 native hooks while keeping **all compaction logic, pin guardrails, artifact ledger tracking, and structured summarization inside the compiled MoonBit native binary**.

## 1. Build the MoonBit native binary

```bash
moon build --target native --release
```

The native executable is written to:
`_build/native/release/build/cmd/compact/compact.exe`

## 2. Enable in `pi-agent`

Copy `context-compact.ts` into your project's `.pi/extensions/` directory (or `~/.pi/agent/extensions/`) and point `MOONBIT_COMPACT_BIN` at the built executable:

```bash
export MOONBIT_COMPACT_BIN="/abs/path/to/_build/native/release/build/cmd/compact/compact.exe"
export MOONBIT_COMPACT_MAX_TOKENS="32000"
```

Then run `/reload` inside `pi` to activate:
- **`context` hook**: projects pinned constraints, deterministic `ArtifactLedger`, folded branches, and Yellow-zone budget hints.
- **`registerTool`**: exposes `fold_branch`, `compress_checkpoint`, and `read_offloaded` to the model.
- **`session_before_compact` hook**: replaces default free-text compaction with pinned constraints + artifact ledger + structured summary.
- **`/pin <rule>` command**: pins a standing rule directly into the MoonBit engine mid-session.
