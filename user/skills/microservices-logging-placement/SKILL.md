---
name: microservices-logging-placement
description: Where to place log statements in microservice code, at what level, and with which fields, so that an incident in production can be reconstructed from the logs alone. Use this skill whenever writing or reviewing service code, controllers, middleware, message consumers, background jobs, outbound calls to other services or databases, authentication/authorization code, or error handling, even if the user does not mention logging explicitly. Assumes the logging infrastructure (logger, sinks, format, shipping) already exists; this skill covers only what to log, where, and how much.
---

# Log placement, levels and content

## Core principle
The goal is to reconstruct what actually happened on the production server, after the fact, from the logs alone. Debug is off in production and cannot be turned on retroactively, so everything needed for reconstruction is logged at Info (or higher), not Debug.
Log the full path of every operation: what came in, which path was taken and why, what each step and each external call returned, what changed, and where and why it failed.
Every log entry must answer: when, where, who, and what (including the outcome).

Reconstruction test: from the Info logs alone, can someone tell what input arrived, which branch was taken and with which values, what every call returned, what was changed (before and after), and where it failed? If not, add the missing lines.

## Scope (what this skill may change)
Only three things, using the existing logging setup as it is:
1. try/catch handling: add a missing one, fix an existing one, or remove one that is not needed at its level, following the cross-cutting rules below. A catch is not needed when it only logs and rethrows, or when a higher boundary (global exception handler, consumer) already does the same handling. Keep a catch that does something the higher boundary does not do (returns a specific response, maps the error to a status code, cleans up, retries, converts the exception), and add the log inside it. If removing a catch would change the response or the behavior, ask the user first (AskUserQuestion).
2. Good log statements (placement, level, fields).
3. Cleanup of existing logs (duplicates, wrong levels, log-then-throw, noise).

Do not touch anything beyond that: logger configuration, sinks, format, levels in config files, middleware registration, dependencies, or any other setting.
If a problem makes a change outside this scope unavoidable (for example the logger is not registered, or the global exception handler is missing), stop and ask the user (AskUserQuestion) whether to change it. Do not change it on your own.

## Placement table

| Location | Level | Include |
|---|---|---|
| Inbound request (middleware / controller / handler) | Info at start and at end, including 4xx and 5xx (the exception itself is logged by the exception handler) | Start: method, route, key input values (IDs, filters, amounts, statuses), caller identity. End: status, duration, result summary (counts, created or changed IDs) |
| Business logic / service layer | Info for every significant step | Operation entry with its key inputs; each decision branch taken and the values that decided it; state changes with before and after; result of the step |
| Outbound call (HTTP to another service, DB, message publish) | Info before and after; Warn on slow, retry or timeout; do NOT log the final failure here, throw it up (with context) | Before: target, operation, key arguments. After: status, duration, result summary (row count, IDs, response status), attempt number |
| Data access (repository) | Info for writes and for reads that drive a decision; Warn on slow query | Operation name, key parameters, row count or affected rows, duration, before and after values of changed fields |
| Global exception handler | Error for unexpected exceptions (with stack); Info for expected failures (not found, business rule rejection) without stack | Full exception, operation, key inputs, entity IDs, the last step reached |
| Consumer / background job | Info at start, at each step and at end; Warn on retry or DLQ; Error on final failure (this is the boundary) | messageId, event type, key message fields, attempt number, step, outcome, duration |
| Loops | Info summary line; Info per item only when the item failed, was skipped or changed state | Count, successes, failures; for per-item lines: item ID and reason (bounded list of IDs, not the whole collection) |
| Startup / shutdown | Info once; Critical if startup fails | Version, environment, effective settings (non-secret), dependencies checked, shutdown or failure reason |
| Health checks | Nothing; log only on state change | Previous state -> new state |
| Helpers, mappers, pure logic | Nothing inside; the caller logs the result when it affects the flow (a calculated amount, a chosen branch) | |

## Required attributes
Most of these should come from the logging infrastructure and scopes, not be added manually per call:
- **When:** UTC timestamp from a synchronized clock; correlationId/traceId linking all events of one interaction.
- **Where:** service name and version, host/instance, route or entry point.
- **Who:** authenticated user or service identity; source address where relevant.
- **What:** event type, severity, action, target object, result (success/fail), reason.

## Cross-cutting rules
1. correlationId is injected automatically via logging scope / middleware and propagated across services. Do not add it manually to each call.
2. An error is logged once, at the highest point in our code that catches it. If the global exception handler logs the error, that is the place. If it does not log, or there is none, the controller (or consumer) is that point: catch, log Error with the stack and context, then rethrow so the behavior does not change. Never let an error go unlogged. Inner layers, including outbound calls, throw or wrap without logging. When they wrap or throw, they add context to the exception (operation, entity IDs, key inputs), so the single Error line can be used to reconstruct the failure.
3. No log-then-throw in inner layers. Log-then-throw is allowed only at the highest point from rule 2, when nothing above it logs the error.
   A catch that handles the error itself (returns a response, maps it, does not rethrow) is the boundary for that error: log it there, once, with the context. Do not delete it unless a higher boundary already does the same handling.
4. Log the key input values and the result of every step, not just that the step ran ("order 123 status Open -> Closed, 3 lines", not "closing order").
5. Structured logging only (key=value / JSON) with constant message templates, not string concatenation.
6. Production default level is Info; do not rely on Debug for anything needed to reconstruct an incident.
7. A failure in the logging pipeline must never crash the request.
8. If tracing (e.g. OpenTelemetry) already records an outbound call with the same details, do not add a duplicate log for it.

## Level guide
- **Critical:** the service cannot run (startup failure, critical dependency unavailable).
- **Error:** the current operation failed and needs attention.
- **Warn:** abnormal event the system recovered from, threshold exceeded.
- **Info:** the path of the operation: inputs, steps, branches, results, changes, including expected failures. This is where reconstruction detail lives.
- **Debug:** extra diagnostics that are not needed to reconstruct what happened, off in production.

## Before adding a log line
- Does the log help reconstruct what happened (input, branch, result, change, failure)? If yes, log it at Info.
- Is the same event already logged in another layer? If so, remove the duplicate.
- Is it a line per trivial statement or per iteration of a loop with no outcome? If so, replace it with a summary.

## Parallel agents
Split the logging work across as many parallel agents as possible (launch them in the same message).
- Each agent works on a single file only, when possible.
- When a change cannot be limited to one file, give that agent one separate, self-contained process (for example one flow or one endpoint end to end), so that no two agents edit the same file.
- Tell each agent exactly which file or process it owns, and that it must not touch anything else.

Mapping step (before the parallel agents):
1. Run one read-only agent first to map the boundaries and return a short summary.
   It must answer explicitly whether a global exception handler exists and whether it logs. In ASP.NET Core, search Program.cs / Startup.cs and the code for: `UseExceptionHandler`, `AddExceptionHandler` / `IExceptionHandler`, `UseMiddleware<...>` or a middleware class with `try { await _next(context) } catch`, `IExceptionFilter` / `ExceptionFilterAttribute` / `Filters.Add(` (`UseDeveloperExceptionPage` is development only and does not count). Then open the handler and check that its catch calls the logger (`LogError(ex, ...)` or similar); a handler that only returns 500 / ProblemDetails does not log. The built-in `UseExceptionHandler` logs a generic Error without business context. Report: "handler at <file>: logs / does not log / none".
   The summary also covers: where the consumers/background jobs are (and who does retry and DLQ), whether correlationId and tracing are already injected, and which files already log.
2. Give that summary to every file agent, so no one adds a duplicate log or skips one that no other layer will write.
3. Files that depend on each other for the "log an error once, at the boundary" rule (for example a consumer with its retry/DLQ, or a controller with the service it calls) go to one agent as one process, not to separate file agents.

## Files rule
If possible, do not create new files: add log statements inside the existing code files and use the existing logger. Do not create helper or wrapper files for logging unless there is no other way.
