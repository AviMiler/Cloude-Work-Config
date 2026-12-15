# Verified on this server (cross-area facts)

Source: a full read test of 528 probes on 2026-11-15 against Azure DevOps Server 2020, PowerShell 5.1, Windows authentication: 415 OK, 0 permission denials. Write permissions were NOT tested. Area details (endpoints per area) live in the topic skills.

## Versions that worked
- `6.0`: projects, teams, team members, Git (repos, branches, tags, commits, pushes, PRs, trees, items, policies), work items, WIQL, fields, types, classification nodes, recycle bin, team settings and iterations, boards, builds (definitions, builds, logs, timeline, artifacts), release definitions, releases, deployments, approvals, agent pools, agents, job requests, wiki (wikis, pages), TFVC, security namespaces, service hooks, notifications, legacy process templates.
- `6.0-preview.1`: connectionData (identity), tags, process configuration, delivery plans, team templates, build properties, release definition revisions and manual interventions, variable groups, task groups, service endpoints, secure files, deployment groups, library environments, feeds and packages, PR labels and policy evaluations, import requests, agent maintenance definitions, resource areas, installed extensions, favorites.
- `6.0-preview.2`: iteration capacities, team and project dashboards, release folders, inherited process templates.
- `6.0-preview.3`: work item comments, release environment templates.
- `6.0-preview.6`: release environment detail (GET only; the deploy PATCH is not verified).
- `5.0` only: test plans, suites, runs, results; `5.0-preview.1` attachments, summaries, coverage; `5.0-preview.2` test configurations.
- The highest accepted api-version is `6.0`; 7.0 fails.

## Endpoints that failed or are unavailable
| Area | Test | HTTP |
|---|---|---|
| Core | project details (capabilities), project properties | 404 / 400 |
| Boards | saved query detail, item relations, item expand all | 404 (URL broken by `$var?`, see below) |
| Boards | iteration items, backlogs | 400 with `6.0`; use `6.0-preview.1` |
| Git | commit work items | 404 |
| Git | PR statuses (completed) | 400 |
| Builds | definition yaml (404), folders, build options, build report (400) | |
| Releases | settings | 404 |
| Library | service endpoint types (project-level path) | 404 |
| Agents | project queues | 400 with `6.0`; use `6.0-preview.1` |
| Tests | test variables | 404 |
| TFVC | changeset changes, changeset work items | 404 |

## Notes
- `$expand` on a work item, saved query detail and project details with `includeCapabilities` failed only because PowerShell read `$var?` as one variable name. They work when written with `${var}?`. They are NOT unavailable.
- Genuinely unavailable on this version: commit work items, PR statuses, build folders, build options, build report, definition yaml, release settings, test variables, TFVC changeset changes and work items, project properties.
- A team without iterations configured gives 404 or 500 on iteration and board calls (expected).
- Feeds that are project-scoped do not show at collection level: use the project-level path.
- `workitemtypes` (about 700 KB) and `distributedtask/tasks` (about 1.4 MB) come back as a raw string in PowerShell 5.1; `Invoke-Tfs` converts them.
- Default and hard cap of list sizes come from the shared config (`DefaultTop`, `MaxTop`); always limit lists.
