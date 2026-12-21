# tandem.nvim

Ask an AI agent about your code, or have it change your code, right at the cursor.
Answers appear below the line. Changes land in your buffer, highlighted and unsaved, and
one `u` undoes them.

It drives the agent programs you already use, each with its own login:
[Pi](https://pi.dev), [Claude Code](https://code.claude.com), [Grok](https://x.ai/cli),
[opencode](https://opencode.ai) and [Antigravity's `agy`](https://antigravity.google).

Watch the [demo](https://www.youtube.com/watch?v=lgxz02PWSwg).

## Install

You need Neovim 0.12+, and at least one of those programs installed and logged in. With
[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "Derrekito/tandem.nvim",
  lazy = false,
  opts = {
    keys = {
      compose = "<M-i>", -- M is Alt
      chat = "<M-c>",
      stop = "<M-s>",
      model = "<M-m>",
      harness = "<M-h>",
      files = "<M-f>",
    },
  },
}
```

No key is set unless you set it. They work in normal, visual and insert mode, so pick ones
that do not type anything.

## Use

Put the cursor on some code, or select some, and press `Alt+i`. Type a question or a
change, then Enter.

| Key | Does |
|---|---|
| `Alt+i` | Ask, or say what to change. On an answered line: reply |
| `Alt+c` | Open a chat below the buffer; again to hide it |
| `Alt+s` | Stop the agent |
| `Alt+h` | Choose the agent |
| `Alt+m` | Choose the model |
| `Alt+f` | Go to a file the agent opened, and back |

### Answers

Only the latest answer is shown below the code; a reply replaces it. The whole
conversation, your questions included, is kept in a buffer. To go back to it, press Enter
on the answered line and then `s` for the conversation in a split, or `Alt+c` for the
split with a place to type below it. While it is open, the answer is shown there and not
below the code; close it and the answer is back.

On an answered line, press Enter to step into the answer. In there:

| Key | Does |
|---|---|
| `c` | Copy the whole code block |
| `k` | Go up, to your question and what was said before |
| `s` | Open the conversation in a split |
| `Alt+c` | The same, with a place to type below it |
| Esc | Leave; the answer stays |
| `:q` | Remove the answer and its conversation |

Answers are never saved in your file.

### Chat

For planning, or thinking something through. The agent changes your buffer only when you
ask. It is told what you edited since your last message. Each buffer has its own chat,
until nvim quits. The chat stays open when you go to another file in that window.

In the chat and in the split, the conversation is text you can edit. What you delete or
rewrite there, the agent forgets. Its changes to your code stay.

#### Finding your way

The chat can also take you around the project. Ask for what you want to see, and say how:

- "where is login implemented?" It tells you, and asks whether to open it.
- "yes, in a vertical split". Or a horizontal one, a tab, or right here.
- "show me everywhere it is used" puts the places in the quickfix list.
- "close that split", "go back".
- "make sure this file is in harpoon", if you use harpoon.

You stay in the chat meanwhile, and "this file" is the one you were in last.

For anything else it can suggest a command, for Neovim or for the shell: "run the tests",
"sort these lines". You see exactly what would run. Type `y` and Enter to run it; `n`, or
any other message, and it does not run. Each command is asked for separately. `Alt+s`
stops one that is running. The agent gets to see the output.

### Other files

Ask for a change in another file and the agent opens it in the background, unsaved. With
[harpoon 2](https://github.com/ThePrimeagen/harpoon/tree/harpoon2) installed, that file and
the one you were in are added to its list.

## What the agent can do

It can read files and edit buffers. It cannot write files: you do the saving. It cannot run
commands either, except those you say yes to in the chat. Such a command can do whatever
you can. It can open files of the project for editing, but not `.env` files or anything in
`.git`, unless you have them open yourself.

## The agents

Choices made with `Alt+h` and `Alt+m` last until nvim quits. To keep them, set `backend`
and `backends.<name>.model`.

- **Pi** is the default, and the only one that takes in a message while it is answering.
  With the others, your message waits until they finish.
- **Claude Code** uses your plan, or `ANTHROPIC_API_KEY` if that is set. It reads only
  files under nvim's working directory. Your Claude Code settings do not apply.
- **Grok** keeps your prompts in its own prompt history. Nothing else stays behind, with
  any of them, once nvim quits.
- **opencode** starts with a free model if you have not set one up, and some of those
  [train on what you send](https://opencode.ai/docs/zen#privacy). The project's opencode
  config does not apply.
- **agy** searches the project with tandem's own search, as its own needs a shell. Your agy
  settings do not apply.

## All options

These are the defaults:

```lua
{
  backend = "pi", -- the agent to start with
  backends = { -- for each: model, args (extra flags), cmd (the program)
    pi = {},
    grok = {},
    opencode = {},
    agy = {},
    claude = {},
  },
  keys = {}, -- see Install
  bookmark = nil, -- function(bufnr) for files the agent opens; nil: harpoon, false: nothing
}
```

## Development

See [CONTRIBUTING.md](CONTRIBUTING.md) for the setup, the tests and how to add a harness,
[ARCHITECTURE.md](ARCHITECTURE.md) for the design, and [CREDITS.md](CREDITS.md) for what
it borrows.
