---
name: project-map
description: Generate or refresh a compact PROJECT_MAP.md (React/JS/TS and .NET/C#) so a small-context AI agent knows what is in the project and in each file. Use when asked to map, index or summarize a codebase for an agent.
---

# Project Map

Produces `PROJECT_MAP.md` at the project root: a dense, token-cheap index an agent with a small context window reads FIRST, instead of opening files blindly.

Two stages: a script extracts structure (deterministic, offline, stdlib only), then the agent adds short human descriptions.

## Files rule
If possible, do not create files: run commands directly. The only files this skill writes are `PROJECT_MAP.md` itself (and the temporary `PROJECT_MAP.new.md` during a refresh, which replaces it). No helper scripts, no scratch files.

## Stage 1 — Run the script

1. The script ships ready-made at `scripts/map_project.py` (next to this SKILL.md). Do not write or recreate it.
2. Run: `python scripts/map_project.py <project-root>` (options: `--out FILE`, `--max-symbols N`, default 8).
3. It prints the size in chars/~tokens. Target: under ~4k tokens for the whole map. If larger, rerun with `--max-symbols 4`, and/or add generated/irrelevant folders to `SKIP_DIRS`.

What it captures per file:
- JS/TS/JSX/TSX: `cmp` React components, `exp` exports, `hooks` custom hooks used, `api` HTTP URLs (fetch/axios/api.x), `routes` <Route path>, `uses` local imports.
- C#: `C/I/R/E/S` types with `<base`, `ep` endpoints ([Route]/[HttpX]), `m` public methods, `di` injected interfaces, `db` DbSet entities.
- Config: package.json (deps, scripts), .csproj (framework, packages, project refs), appsettings (top-level keys).

Skipped: node_modules, bin, obj, dist, build, .git, Migrations, lib, *.min.js, *.d.ts, *.Designer.cs, generated files.

## Stage 2 — Fill descriptions with MAX parallel sub-agents

The main agent only orchestrates: it never reads source files itself. Replace every `⟨?⟩` marker like this:

1. Parse the map: list each `### dir/` section (its text), plus `## Overview`.
2. Launch ALL sub-agents in ONE message (several Agent calls in the same reply) so they run concurrently. Never one per message. Agents:
   - one per `### dir/` section;
   - for a big dir, one per group of ~10 non-obvious files (plus one for the dir line itself);
   - one for `## Overview`: purpose, stack, entry points (Program.cs, main.tsx/index.js), how to run/build, where config lives (3–6 lines);
   - one for `## Flows` (2–5 one-line key flows, e.g. `UI EmployeeList → GET /api/employees → EmployeesController.GetAll → IEmployeeService → AppDb.Employees`) and `## Conventions` (≤5 lines, only if clear patterns): reads the script output only, plus key entry files.
3. Brief each agent with: its section text, the rules below, and "return ONLY the filled section text, no commentary; do not write or edit any file".
4. Merge the returned sections into `PROJECT_MAP.md` (the main agent writes it). Keep the legend lines intact.

Rules given to every sub-agent:
- Each `### dir/ ⟨?⟩`: ≤10 words on the folder's role.
- Only non-obvious files: append ` — <≤8 words>`. Do NOT describe files whose name + symbols already say it.
- Read only what is needed (heads of files, signatures). Never paste code into the map.
- Keep the line format of the section unchanged; only replace `⟨?⟩` and append descriptions.

Fallback: if no sub-agent tool is available, do all of the above sequentially yourself.

## Refresh

When the map exists and code changed: rerun the script to `PROJECT_MAP.new.md`, diff old vs new, and carry over existing descriptions for unchanged dirs/files. Launch parallel sub-agents (all in one message, same rules as Stage 2) only for new/changed dirs, new files, and Overview/Flows if entry points or routes changed. Merge, then replace the old map with the new one. Same fallback as Stage 2.

## Using the map (tell the consuming agent)

Add to the agent's instructions / CLAUDE.md: "Read PROJECT_MAP.md before exploring. Use it to pick the exact files to open; do not scan directories."
