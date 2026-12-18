# Changelog
- 2026-12-17: outlook-access send-mail prints `DRAFT LINK: outlook:<EntryID>` after saving a draft; SKILL.md tells the agent to hand that link to the user first. Unverified on the work machine.
- 2026-12-17: outlook-access send-mail: sending blocked by default. Everything is a draft; `-Send` works only for the user himself (tagged `[Claude]`), never for others; `user/settings.json` asks permission for any `send-mail.ps1 ... -Send` call. Replaces the earlier same-day behaviour (self mail sent at once). Unverified on the work machine.
- 2026-12-17: outlook-access send-mail: to the user himself it sends at once with subject prefix `[Claude]` and category `Claude`; to anyone else it only saves a draft, with names (people/groups) resolved like Ctrl+K. Unverified on the work machine.
- 2026-12-16: tfs-git: `Get-TfsCommits -Author` (display name only) and new `Get-TfsCommitChanges` (real files, folders skipped); reference notes for commit-level pitfalls (file at a commit, `$format=text`, merge commit diff); tfs-core: PowerShell 5.1 index-in-method-call rule and `-Raw` note. Found by a work-machine run; Pester tests added, not run here (no pwsh).
- 2026-12-15: TFS skills split: `tfs-access` removed; new `tfs-core` (shared `Tfs.psm1`, safety rules, troubleshooting), `tfs-boards` (`Boards.psm1`), `tfs-git` (`Git.psm1`), `tfs-builds` (`Builds.psm1`: builds, releases, Library/pools, test plans, feeds); tfs-wiki, tfs-wiki-index and tfs-code-search now import tfs-core; `Get-TfsDailySummary` dropped. Tests unverified on the server.
- 2026-12-15: sql-access: removed the step that asked the user to paste a procedure's text (AskUserQuestion); the source is read with `Get-SqlDefinition`.
- 2026-12-14: All shipped scripts (Tfs, Code, Wiki, Sql, send-mail): no text that mail turns into links (quoted member names, `System.Id` built by concatenation, SQL `[name]`, Code.psm1 temp names `download.zip.tmp` / `src_new`). 269 Pester tests pass; PSSA unchanged.
- 2026-12-14: TFS skills: one shared config file `%USERPROFILE%\.claude\tfs-config.psd1` for tfs-access, tfs-wiki, tfs-wiki-index and tfs-code-search, outside the skill folders (a skill update no longer overwrites the server values). New keys `WikiIndexRoot`, `CodeCacheRoot`; new `Get-TfsSetting`; repo holds only `user/tfs-config.template.psd1`; the old `scripts\tfs-config.psd1` is still read with a warning. 269 Pester tests pass (pwsh 7 on Linux; 5.1 on the work machine unverified).
- 2026-12-14: Project rule (repo CLAUDE.md, spec SR12): skills and instructions split work into as many small parallel sub-agent tasks as possible; token cost does not matter, only time and the small context window.
- 2026-12-14: Added tfs-code-search: give a repo name and a question; `Sync-CodeRepo` downloads the branch as a zip (only on a new commit) to `%LOCALAPPDATA%\ClaudeCodeSearch`, the agent searches it with Grep/Glob/Read and answers in Hebrew with file:line. `Get-CodeCache`, `Get-CodeLink`, `Remove-CodeCache`. tfs-access: `Invoke-Tfs -TimeoutSec`. 16 Pester tests; unverified on the server.
- 2026-12-14: tfs-wiki: pages read live from the server (index = search map, local copy only as fallback); attachments listed and downloaded live (`Get-WikiAttachment`, `Remove-WikiDownload`; docx/pptx/xlsx/text as text, PDF via Read); shared index folder via `CLAUDE_WIKI_INDEX` with an update lock. tfs-access: `Invoke-Tfs -OutFile`. Tests: wiki 42, tfs 198 pass; unverified on the server.
- 2026-12-14: tfs-wiki reads candidate pages in parallel agents (one per page, up to 6, section 4a); tfs-wiki-index catalog uses about one agent per 50 pages (2-10) with retry rounds.
- 2026-12-14: tfs-wiki: answers end with a clickable link per source page (`$Base/<project>/_wiki/wikis/<wiki>?pagePath=...`); URL form unverified on the server.

- 2026-12-14: Wiki.psm1: member names that look like web domains are quoted, so mailing the file as text does not turn them into links.

- 2026-12-14: tfs-access and tfs-wiki wrapper: `-ExecutionPolicy Bypass` and silent progress (import failed with "running scripts is disabled" on the work machine).

- 2026-12-14: Added tfs-wiki (search and read the Hebrew TFS wiki from a local index: prefixes, final letters, endings, niqqud, several phrasings per call, read by section) and tfs-wiki-index (incremental build/refresh from the wiki git repo, optional per-page catalog written by parallel agents). Module Wiki.psm1, 31 Pester tests; unverified on the real server.

- 2026-12-14: microservices-logging-placement: error is logged once at the highest point in our code that catches it (controller catch+log+rethrow when the global handler does not log or is missing); the mapping step must report whether a global handler exists and logs.

- 2026-12-14: microservices-logging-placement: a try/catch not needed at its level (log-and-rethrow, or handled the same way by a higher boundary) may be removed; ask only when removal would change behavior.

- 2026-12-13: microservices-logging-placement: never remove an existing try/catch except log-and-rethrow; a catch that handles the error is itself the boundary (log inside it); ask the user before removing one.

- 2026-12-13: Removed the big-work skill at the user's request (skill folder, README row, spec WF6, agent-orchestration reference). Earlier entries are unchanged.

- 2026-12-13: project-map: Stage 2 and Refresh now run with the maximum number of parallel sub-agents (one per dir section or ~10-file group, plus Overview and Flows/Conventions, all in one message); sub-agents return text only and the main agent merges; sequential fallback.

- 2026-12-13: microservices-logging-placement: switched from minimal to detailed logging for reconstructing production incidents (detail at Info, not Debug; start/end and steps per operation, per-item lines for failures in loops, context added to exceptions).

- 2026-12-13: microservices-logging-placement: removed security-event logging, OWASP references, "Data to exclude" and the security-only rules (injection, truncation, trusted sources, flooding); the skill no longer handles log security.

- 2026-12-13: microservices-logging-placement: added a Scope section (only try/catch, good logs and log cleanup using the existing setup; no other settings; ask the user if a change outside this is unavoidable).

- 2026-12-13: microservices-logging-placement: added a mapping step (one read-only agent maps boundaries first; dependent files go to one agent as a process).

- 2026-12-13: microservices-logging-placement: added a "Parallel agents" section (split the work across as many parallel agents as possible; one file per agent, or a separate process when one file is not possible).


- 2026-12-06: Added the mandatory agent-orchestration skill (main session only orchestrates; every step is a separate subagent; independent agents run in parallel waves; fresh verifier per change) and section 5 in user/CLAUDE.md that requires it for every task.

- 2026-12-03: sql-access: when only a procedure's source is needed, Claude asks the user to paste it via AskUserQuestion instead of connecting to the database.

- 2026-12-03: Added the user-invoked big-work skill (explore, architecture with user approval, build, independent verify; built-in agents only).

- 2026-12-03: Removed the plan-task and next-step skills at the user's request (README, spec section 4 and AGENT_CONTEXT updated). The project CLAUDE.md template and the Stop hook stay.

- 2026-12-01: sql-access: appsettings.Development.json is now only a suggestion of where to look for the connection string. The agent searches the project subfolders, then stops and asks the user, and never creates or edits a settings file (SKILL.md, Sql.psm1 error text, spec.md SQL2, README, DECISIONS.md). Done outside the coding workflow at the user's request; never run.

- 2026-11-29: sql-access cut down to a small read-only skill (6 functions, short SKILL.md): list tables, columns and procedures, read procedure source, run one SELECT; the connection string comes from appsettings.Development.json or the user is asked. Removed writes, procedure calls, diagnostics, Test-SqlSetup, the registration line and the 338 tests. Done outside the coding workflow at the user's request; never run.
- 2026-11-26: Added "Hebrew content" rules to tfs-access and outlook-access SKILL.md (display is not corruption, bidi/niqqud, HTML fields, reply chains), since TFS and mail are in Hebrew. Deviation: read-mail.ps1 dates are month/day/year, not day/month.
- 2026-11-26: tfs-access recipe 13 "my open items -> email" (one EncodedCommand block, in-process send-mail.ps1) plus an outlook-access rule for generated bodies; cuts a many-call field run to one. Docs only, unverified at work.

- 2026-11-26: Added workflow tools for a small-context agent: /plan-task and /next-step skills (PLAN.md, one step per run), project CLAUDE.md template, and a Stop hook that builds/lints changed .NET/React files (CRLF-proof command). Hook unverified on Windows Git Bash.

- 2026-11-26: Added sql-access skill (Sql.psm1, 14 exports): SELECT, schema, performance, INSERT/UPDATE/proc with rolled-back dry run; connection from appsettings.Development.json via a CLAUDE.md registration line. Real behavior unverified until the work smoke test.

- 2026-11-26: tfs-access ships module Tfs.psm1 + tfs-config.psd1; docs point to it; spec.md created. Write endpoints and 5.1-only paths unverified until the work smoke test. Deviation: Get-TfsTree and Git Bash EncodedCommand rule added from a field report.

- 2026-11-25: Added outlook-access (latest of 3 duplicates; sends without approval); its scripts and project-map's script now ship as files. All skills: avoid creating files, run commands directly.

- 2026-11-25: Imported skills tfs-access, project-map, microservices-logging-placement; org-specific details replaced with placeholders (filled on the work machine).
- 2026-11-25: Work on `main` only, via enforcing-coding-workflow.
- 2026-11-25: Initial config for the work computer: internal network only, avoid installing packages.
