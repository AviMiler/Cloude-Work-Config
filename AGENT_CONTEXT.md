# Agent Context

## Project
Claude Code config for the user's work computer. `user/` is copied to `~/.claude/` there. Structure and install steps: README.md. Requirements: spec.md. Decisions: DECISIONS.md.
No org-specific details in this repo (also no user name, drive letter or real project name; exception: the wiki index root `M:\ClaudeWikiIndex`, at the user's request): use placeholders (`<TFS_HOST>`, `<COLLECTION>`, `<PROJECT>`, `<N>`, `<WORK_EMAIL>`), listed in README.
Skills and instructions: split work into as many small parallel sub-agent tasks as possible (small 64k context; token cost does not matter, only time and context; repo CLAUDE.md, spec SR12).
Skills must not create files if possible (run commands directly); needed scripts ship in the skill's `scripts/` folder.

- TFS skills share ONE config file `%USERPROFILE%\.claude\tfs-config.psd1` (outside the skill folders; template `user/tfs-config.template.psd1`); other modules read it through `Get-TfsSetting`. New TFS settings go there, never as a constant or env variable in a module.

## Work machine (standing facts)
- Internal network only; no package installs unless unavoidable (ask first).
- One-way: nothing can be copied out; the user retypes short codes/results in words, so keep output short.
- Windows PowerShell 5.1, sqlcmd v15, SqlClient, ODBC 17, SQL Server 2016.
- Work-side Claude Code runs commands via Git Bash: PowerShell only with `-EncodedCommand` from a quoted heredoc + `-OutputFormat Text`, no temp .ps1, no `$HOME`.
- Tests (Pester, PSScriptAnalyzer) run only here in the container (`tests/`, never shipped); real behavior is confirmed only on the work machine.
- Container: pwsh 7.4 + Pester + PSScriptAnalyzer must be installed each session (not preinstalled); the full suite takes more than 5 minutes.

## Last Changes
- tfs-code-search (2026-12-14): Code.psm1 zip snapshot per repo/branch in `CodeCacheRoot` (default %LOCALAPPDATA%\ClaudeCodeSearch), search by the agent's Grep/Glob/Read; spec section 6; `Invoke-Tfs -TimeoutSec`; never run on the real server.
- tfs-wiki live reading + attachments + shared index folder (2026-12-14): spec WIKI5/8/9; `Invoke-Tfs -OutFile`; never run on the real server.
- tfs-wiki + tfs-wiki-index (2026-12-14): Wiki.psm1 (index under `WikiIndexRoot`, default M:\ClaudeWikiIndex, Hebrew-aware Search-Wiki, catalog); spec section 5; tests/tfs-wiki; never run on the real server.
- agent-orchestration skill (2026-12-06): mandatory for every task via user/CLAUDE.md section 5; spec WF7; never run.
- Hebrew content sections in tfs-core/tfs-boards and outlook-access SKILL.md (docs only); spec SR11/TFS12; unverified at work.
- tfs-boards recipe 13 (was tfs-access) (my items -> email, in-process send-mail.ps1) + outlook-access rule 6; spec SR9 extended; docs only.
- big-work skill removed (2026-12-13) at the user's request.
- Workflow tools: user/templates (plan-task/next-step skills removed 2026-12-03)/project-CLAUDE.md, Stop hook user/hooks/check-build.sh (settings.json hooks.Stop); spec section 4.
- sql-access simplified (2026-11-29, outside the workflow at the user's request) to a read-only skill: 6 functions, ~35-line SKILL.md, no tests, no writes; spec section 3 and README updated; never run.
- TFS module (Tfs.psm1 + config; since 2026-12-15 split into tfs-core, tfs-boards, tfs-git, tfs-builds, old tfs-access removed) shipped; spec.md created; 197 Pester tests, PSSA clean, write paths unverified.
- Added outlook-access; skills ship their scripts; all skills: no file creation if possible.

## Next Steps
- User: at work, try tfs-code-search on one small and one big repo ("תחפש בריפו X איך ..."); report whether the zip download works, its time, Files/Skipped, and whether the answer cited the right files.
- User: at work, build the wiki index once ("תבנה אינדקס לוויקי") and report Pages/Pending/Failed and the time; then try 2-3 real Hebrew questions.
- User: at work, confirm the Stop hook runs under Git Bash (build error -> Claude fixes; `CLAUDE_SKIP_CHECK=1` disables) and its timing on dotnet/tsc.
- User: run `Test-TfsSetup` at work and report PASS/FAIL per area (write paths, 5.1-only paths unverified); run Pester once on Windows 5.1.
- tfs follow-ups: masking gaps (AccountKey=, `--password x`, PEM, short host/IP, titles); truncate-before-mask straddle; empty 200 body -> null; `[` `]` in `-Definition`; batch dropped-ids/encoding warnings; Deployed outer catch drops release name.
- User: try the sql-access functions once at work (tables, columns, procedures, one SELECT) and report what fails; the module has never run and no tests exist.
- User: at work, check that Hebrew display/matching and the read-mail Date line (month/day/year) behave as the skills now say.
- User: at work, run recipe 13 once: a successful send must not print "send failed", and its `-ge 200` cap check must stay equal to `MaxTop` in the shared `~\.claude\tfs-config.psd1`.
- Next features: 2 outlook `-AttachAsTxt` + global EncodedCommand rule in user/CLAUDE.md (the multi-line mail body rule is already done: SR9, outlook rule 6), 3 project-map `--check`, 4 logging lint, 5 install.ps1.
