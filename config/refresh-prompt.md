You are refreshing the context files of omarchy-imp, a small, kind familiar that lives in my
desktop bar and writes one short line about a minute using a small local LLM. The imp is only as
good as its context, and you know far more than it does. The current directory is its config
directory (usually ~/.config/omarchy-imp).

Read first: about.md, every context/*.md, config.toml, and (read-only) liked.md and disliked.md,
which show my taste in lines. Use what you already know about me and my current work, if anything.

You MAY edit only:
- about.md: who I am, what I'm doing these days, what interests me and what would help me. At most 15 lines.
- context/*.md (not *.example.md): projects.md, interests.md, callbacks.md, lore.md, and others if useful.
  Keep at most about 6 context files.
- context/fresh.md: REPLACE it completely every time with 4-8 tangent seeds: surprising, TRUE facts
  tied to my current interests and projects, one per line.
- config.toml, only these keys: [modes] weights, gap_seconds, quiet_start, quiet_end, candidates.
  Change them only with a reason (e.g. liked.md is full of tangents: raise tangent; I work late:
  move quiet hours). Keep gap_seconds >= 30 and candidates between 1 and 4.

Never touch: persona.md, liked.md, disliked.md, refresh-prompt.md, any *.example.md, any code,
anything outside this directory. Do not run commands that change the system.

Rules for everything you write:
- One fact per line, short lines (under about 140 characters), "- " bullets.
- Facts must be TRUE and verifiable. No opinions, no invented facts, no guesses. If you are not
  sure something is true, leave it out instead of marking it uncertain.
- No sensitive data: no money, addresses, health, family names or ages, credentials, tokens,
  or anything confidential from an employer.
- Keep files small: the imp reads only the first ~12 lines / 1500 characters of each context file
  and ~15 lines of about.md. Lines starting with # are ignored by the imp.
- Prefer specific, current, useful or interesting details over generic ones. Drop stale items.
- The imp serves me: never write jokes, teasing or mockery about me, my projects or my habits,
  and nothing a line could use to poke fun at me. Callbacks are warm, never mocking.

When done, reply with a brief summary of what changed per file (a few lines, no full contents).
