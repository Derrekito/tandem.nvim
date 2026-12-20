# Contributing

Bug reports and pull requests are welcome. For anything large, open an issue first.

## Setup

You need Neovim 0.12+, [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) and curl.
The tests look for plenary where lazy.nvim puts it; set `PLENARY_DIR` if yours is
elsewhere.

```bash
make hooks   # once: check syntax on commit, run the tests on push
make test    # no agent or login needed
```

[ARCHITECTURE.md](ARCHITECTURE.md) explains how the code is organised, and which parts may
depend on which. A test enforces the latter.

## Changes

- Add a test for what you fix or add.
- Update the README, and `cheatsheet.txt` if a key changes.
- If you borrow code, check that its license allows it, keep its notice in `licenses/`,
  and add it to [CREDITS.md](CREDITS.md).

## Adding a harness

1. **Write the adapter.** If the agent speaks the
   [Agent Client Protocol](https://agentclientprotocol.com), add a profile in
   `lua/tandem/backends/acp/`; the top of `backends/acp.lua` says what goes in it.
   Otherwise write a driver in `lua/tandem/backends/`, such as `claude.lua`; the top of
   `core/backend.lua` describes the interface.
2. **Register it** in `lua/tandem/init.lua`, with an entry in `backends`.
3. **Run it through the shared tests.** Add it to `tests/backends_spec.lua`. ACP agents
   share a stand-in, `tests/support/fake_acp.lua`; others need their own.
4. **Test the real agent.** Add `tests/<name>_live_spec.lua` and the name to `LIVE` in the
   Makefile, then run `make test-live-<name>`. This uses your login and costs tokens.

The live tests check that the agent cannot write files, run commands or use other MCP
servers, even when the project's own config tries to allow it. A harness has to pass them
to be added. Include the output, and the agent's version, in your pull request.
