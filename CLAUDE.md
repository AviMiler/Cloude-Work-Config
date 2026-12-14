# Cloude-Work-Config

Repo for Claude Code settings used on the work computer (see README.md).
The files under `user/` are copied into `~/.claude/` on that machine.

## Workflow
- Usually do NOT use the `coding-workflow:enforcing-coding-workflow` skill: make small and medium changes directly and record non-obvious decisions in `DECISIONS.md`. Use the workflow only for a very, very large change, or when the user asks for it.
- Git: see `git-instructions.md` — work on `main` only, no branches, no PRs.

## Designing skills and instructions: as many parallel agents as possible
Applies to every skill, reference and instruction written in this repo (the work-side Claude Code runs them).
- The work machine has a very small context window (about 64k). Token cost does NOT matter; only elapsed time and the main context window matter.
- So wherever possible, split the work into as many small sub-agent tasks as possible, run in parallel (all launched in ONE message), each small enough to succeed inside its own small context.
- The main session only plans, launches and merges; each agent returns a short result (a few lines), never raw file or page text.
- Do not avoid agents to save tokens, and do not keep work in the main session because "an agent costs more". Sequential work only where a step needs the previous step's result, or where parallel writers would collide (one writer per file).

## Sending files to the user ("שלח לשבס")
- "שבס" = the user's work email: AvrahamM@ips.gov.il
- When the user says "שלח לשבס" (or "למייל"): send the requested file(s) with the Gmail connector (`mcp__Gmail__send_message`) to that address.
- Format: every file renamed to a `.txt` extension (e.g. `SKILL.md` -> `SKILL.txt`), all packed in one `.zip`, attached to the mail (build the zip in the scratchpad, attach by `sha256:<hash>:<path>`). The body says in Hebrew how to restore the original names and where to install.
- TFS skills (`tfs-access`, `tfs-wiki`, `tfs-wiki-index`, `tfs-code-search`): the real settings live in ONE shared file, `%USERPROFILE%\.claude\tfs-config.psd1`, outside the skill folders, so replacing skill files never touches it. Never send a file named `tfs-config.psd1`; send only `tfs-config.template.psd1` when the template changed, and say it is a template (not to be copied over the real file). Until the user confirms the move, every such mail must say in Hebrew, at the top of the body: if `%USERPROFILE%\.claude\skills\tfs-access\scripts\tfs-config.psd1` still exists, move it once to `%USERPROFILE%\.claude\tfs-config.psd1` (copy it aside before replacing the skill folder, just in case).
