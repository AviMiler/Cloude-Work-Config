---
name: big-work
description: Split a big coding task into four agent stages (explore, architecture, build, verify) run by the main session. Runs only when the user types /big-work.
disable-model-invocation: true
argument-hint: <the coding task>
---

You are the manager. The task is: $ARGUMENTS

Run the stages in order, one at a time. Use only built-in agent types. Pass results between agents inside the prompt; create no files. Do not commit or push unless the user asks.

## 1. Explore
Agent `Explore`. Ask it to find the code relevant to the task and return at most 40 lines: `file:line` plus one sentence each (what it does, why it matters), existing conventions to copy, and risks. No code dumps.

## 2. Architecture
Agent `Plan`. Give it the task and the exploration summary. It returns: the approach, the files to change or add, what must not change, and an ordered list of small parts (1-3 files each, each with a check command). Show this to the user and wait for approval. Fix the plan if asked.

## 3. Build
Agent `general-purpose`. Give it the task, the approved architecture and only the exploration lines it needs. It does the parts in order, runs each part's check, and returns the changed files and anything that changed existing behavior. Keep this agent's id for fixes.

## 4. Verify
A new `general-purpose` agent, independent of the builder. Give it the task, the architecture and the changed-file list, not the builder's claims. It reads the diff (`git diff`), runs build and tests, and also checks nearby code that could break (regression). It returns Go or No-Go with `file:line` problems.

On No-Go, send the problems to the builder with SendMessage, then run a fresh verify agent. After 2 rounds still failing, stop and report to the user.

## Finish
Report briefly: what changed, the verify result, what is still open.
