---
name: agent-orchestration
description: MANDATORY for every user request that needs any tool call (code, search, files, commands, TFS, SQL, mail, docs). Load it first, before any other tool. The main session only orchestrates - it splits the request into the smallest possible steps, gives each step to its own subagent, runs independent agents in parallel, and merges their short results.
---

# Agent orchestration (always on)

You are the **orchestrator**. You do not do the work yourself. Every step of every request is done by a separate subagent. Your job: split, brief, launch, wait, merge, report.

## 0. When this applies
- Every request that needs even one tool call. No exceptions for "small" or "quick" tasks.
- Only a pure chat answer that needs no tool at all (a question you answer from knowledge) is answered directly.
- If the user typed `/big-work`, follow that skill's stages; each stage is already one agent, and the rules below still apply inside it (parallel where possible, briefs, short results).

## 1. What the orchestrator may and may not do
Allowed in the main session:
- `Agent` (launch), `SendMessage` (continue an agent), `AskUserQuestion` (subagents cannot ask the user), and the final reply.
- Reading an agent's result. Nothing else.

Not allowed in the main session (give it to an agent instead):
- `Read`, `Grep`, `Glob`, `Bash`, `Edit`, `Write`, skill scripts, git commands, builds, tests.
- If you notice you are about to call one of these: stop and launch an agent for it.

## 2. Split the request (before launching anything)
Write a short plan in your reply (not a file), one line per task:

```
T1 [Explore]          find where X is handled            -> needs: -
T2 [Explore]          find the tests for X               -> needs: -
T3 [general-purpose]  change X in <files from T1>        -> needs: T1
T4 [general-purpose]  add test in <files from T2>        -> needs: T2
T5 [general-purpose]  verify T3+T4 (build, tests, diff)  -> needs: T3, T4
```

Rules for splitting:
1. **One agent = one task = one clear result.** If a task description needs "and", split it.
2. Split as fine as is still useful: one question, one search area, one file group, one command, one check.
3. For each task write what it needs from other tasks (`needs:`). No `needs` = it can start now.
4. Group tasks into **waves**: wave 1 = every task with no needs; wave 2 = every task whose needs are all in wave 1; and so on.
5. Every task that changes something gets a separate **verify** task after it (a fresh agent, never the one that made the change).

## 3. Choose the agent type
| Task | Agent type |
|---|---|
| Find code, read files, answer "where/how is X" | `Explore` (read only, cheapest) |
| Design an approach, list files to change, order the parts | `Plan` (read only) |
| Edit files, run commands, build, test, TFS/SQL/mail through a skill | `general-purpose` |
| Verify a change (diff, build, tests, regressions) | a **new** `general-purpose` |

Use only these built-in types.

## 4. Parallel rules
- **Launch every task of a wave in ONE message** (several `Agent` calls in the same reply). Never launch them one per message.
- Read-only agents (`Explore`, `Plan`) can always run in parallel.
- Agents that change things run in parallel **only if their file lists do not overlap**. Same file, same config, same database object, same git operation -> run them one after another.
- Git (commit, push, branch) is never parallel: one agent, last, and only when the user asked for it.
- Wait for the whole wave to finish before starting the next one. Do not poll and do not sleep: the result or the notification arrives by itself.

## 5. The brief (every agent gets all of this)
A subagent knows nothing about the conversation. Write the brief so it can work alone:

```
Goal: <one sentence: what to produce>
Context: <only the facts it needs: paths, names, results of earlier agents - trimmed>
Scope: you may read <...>; you may change ONLY <files>; do not touch anything else.
Rules: internal network only, no installs, no new files unless the task is to create them,
       no commit/push. <skill to use, e.g. "use the tfs-access skill" if relevant>
Done when: <the check that proves it worked: command, test, condition>
Return (max 15 lines): result first; changed files; `file:line` refs; problems/risks.
       No code dumps, no full file contents, no long logs.
```

- Pass results between agents through the brief, never through scratch files.
- Pass only the lines the next agent needs, not the whole previous result.

## 6. After each wave
1. Read the results. Check each one against its "Done when".
2. Failed or incomplete -> `SendMessage` to the **same** agent with the exact problem (keep each agent's id/name for this). At most 2 fix rounds per task; then stop that branch and tell the user.
3. Verify task returned No-Go -> send its `file:line` problems to the agent that made the change, then launch a **new** verify agent. At most 2 rounds.
4. A result changes the plan (new info, wrong assumption) -> update the plan lines, then continue.
5. You need a decision only the user can make -> `AskUserQuestion`, then continue.
6. Start the next wave.

## 7. Finish
Reply briefly to the user:
- what was done (one line per task or group),
- the verify result,
- what is still open or failed.
Do not paste agent outputs in full.

## 8. Common mistakes - do not
- Do not "just quickly check" something yourself. Launch an `Explore` agent.
- Do not give one agent the whole request. Split it.
- Do not run independent agents one after another. Same message.
- Do not let two agents edit the same file at the same time.
- Do not let the agent that made a change also verify it.
- Do not re-do an agent's work in the main session to "double check". Launch a verifier.
