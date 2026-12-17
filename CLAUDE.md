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
- Format (standing rule from the user, replaces the earlier "everything in the body" rule):
  - Script files (`.ps1`, `.psm1`, `.psd1`, any code): embed the full text in the mail body (plain `body`, no Markdown), one block per file, each preceded by a header line with the install path and the exact file name (e.g. `=== scripts\send-mail.ps1 ===`) and closed by an end line, so it can be copied straight from the mail into a new file. The body says in Hebrew where to install and that each block is the whole file.
  - Markdown files (`.md`, including `SKILL.md`): never in the body. Attach each one as a copy with `.txt` added on top of the existing name (`SKILL.md` -> `SKILL.md.txt`, `README.md` -> `README.md.txt`), made in the scratchpad, attached by `sha256:<hash>:<path>` with that filename. Say in the body that the `.txt` must be dropped when saving (back to `.md`). No zip.
  - With every change to a skill or plugin, always also send its `README.md` (as `README.md.txt`), even if the README itself did not change.
- TFS skills (`tfs-core`, `tfs-boards`, `tfs-git`, `tfs-builds`, `tfs-wiki`, `tfs-wiki-index`, `tfs-code-search`): the real settings live in ONE shared file, `%USERPROFILE%\.claude\tfs-config.psd1`, outside the skill folders, so replacing skill files never touches it. Never send a file named `tfs-config.psd1`; send only `tfs-config.template.psd1` when the template changed, and say it is a template (not to be copied over the real file). Until the user confirms the move, every such mail must say in Hebrew, at the top of the body: if `%USERPROFILE%\.claude\skills\tfs-access\scripts\tfs-config.psd1` still exists, move it once to `%USERPROFILE%\.claude\tfs-config.psd1` (copy it aside before replacing the skill folder, just in case).

## Scripts that travel by mail: nothing that looks like a web address
Files reach the work machine as mail text, and Gmail turns anything that looks like a domain into a link, which breaks the code (it broke `Wiki.psm1`, and `Code.psm1` repeated the mistake).
- Applies to every script in this repo (`.ps1`, `.psm1`, `.psd1`, and code blocks in `SKILL.md` / references).
- A domain-like word is `<word>.<real top-level domain>`, e.g. `.name`, `.id`, `.page`, `.zip`, `.new`, `.app`, `.dev`, `.io`, `.md`, `.sh`, `.to`, `.is`, `.in`, `.me`, `.co`, `.info`, `.net`, `.com`, `.org`. When unsure, treat it as a domain.
- Member access: quote the member name: `$r.'name'`, `$r.'id'`, `$x.'wiki'.'name'` (same PowerShell, not seen as a domain).
- File and folder names the script creates or reads: never end them in a top-level domain: `download.zip.tmp` or `download_zip`, not `download.zip`; `src_new`, not `src.new`. `.txt`, `.tsv`, `.lock`, `.json`, `.psm1` are fine.
- Before finishing any change to a script, grep it for `\w\.(name|id|page|zip|new|app|dev|io|md|sh|to|is|in|me|co|info|net|com|org)\b` outside comments and fix every hit.
