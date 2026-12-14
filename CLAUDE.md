# Cloude-Work-Config

Repo for Claude Code settings used on the work computer (see README.md).
The files under `user/` are copied into `~/.claude/` on that machine.

## Workflow
- Usually do NOT use the `coding-workflow:enforcing-coding-workflow` skill: make small and medium changes directly and record non-obvious decisions in `DECISIONS.md`. Use the workflow only for a very, very large change, or when the user asks for it.
- Git: see `git-instructions.md` — work on `main` only, no branches, no PRs.

## Sending files to the user ("שלח לשבס")
- "שבס" = the user's work email: AvrahamM@ips.gov.il
- When the user says "שלח לשבס" (or "למייל"): send the requested file(s) with the Gmail connector (`mcp__Gmail__send_message`) to that address.
- Format: every file renamed to a `.txt` extension (e.g. `SKILL.md` -> `SKILL.txt`), all packed in one `.zip`, attached to the mail (build the zip in the scratchpad, attach by `sha256:<hash>:<path>`). The body says in Hebrew how to restore the original names and where to install.
- TFS skills (`tfs-access`, `tfs-wiki`, `tfs-wiki-index`): every such mail must say in Hebrew, at the top of the body, to back up the TFS URLs before overwriting anything: copy `%USERPROFILE%\.claude\skills\tfs-access\scripts\tfs-config.psd1` aside (it holds the real server, collection and project; the repo copy has only placeholders), and restore it after the files are replaced. Prefer not to send `tfs-config.psd1` at all; if it must be sent, say clearly that it will overwrite the real values.
