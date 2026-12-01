# Changelog

- 2026-12-01: sql-access: appsettings.Development.json is now only a suggestion of where to look for the connection string. The agent searches the project subfolders, then stops and asks the user, and never creates or edits a settings file (SKILL.md, Sql.psm1 error text, spec.md SQL2, README, DECISIONS.md). Done outside the coding workflow at the user's request; never run.

- 2026-11-29: sql-access cut down to a small read-only skill (6 functions, short SKILL.md): list tables, columns and procedures, read procedure source, run one SELECT; the connection string comes from appsettings.Development.json or the user is asked. Removed writes, procedure calls, diagnostics, Test-SqlSetup, the registration line and the 338 tests. Done outside the coding workflow at the user's request; never run.

- 2026-11-26: Added workflow tools for a small-context agent: /plan-task and /next-step skills (PLAN.md, one step per run), project CLAUDE.md template, and a Stop hook that builds/lints changed .NET/React files (CRLF-proof command). Hook unverified on Windows Git Bash.

- 2026-11-26: Added sql-access skill (Sql.psm1, 14 exports): SELECT, schema, performance, INSERT/UPDATE/proc with rolled-back dry run; connection from appsettings.Development.json via a CLAUDE.md registration line. Real behavior unverified until the work smoke test.

- 2026-11-26: tfs-access ships module Tfs.psm1 + tfs-config.psd1; docs point to it; spec.md created. Write endpoints and 5.1-only paths unverified until the work smoke test. Deviation: Get-TfsTree and Git Bash EncodedCommand rule added from a field report.

- 2026-11-25: Added outlook-access (latest of 3 duplicates; sends without approval); its scripts and project-map's script now ship as files. All skills: avoid creating files, run commands directly.

- 2026-11-25: Imported skills tfs-access, project-map, microservices-logging-placement; org-specific details replaced with placeholders (filled on the work machine).
- 2026-11-25: Work on `main` only, via enforcing-coding-workflow.
- 2026-11-25: Initial config for the work computer: internal network only, avoid installing packages.
