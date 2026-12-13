---
name: microservices-logging-placement
description: Where to place log statements in microservice code, at what level, and with which fields. Use this skill whenever writing or reviewing service code, controllers, middleware, message consumers, background jobs, outbound calls to other services or databases, authentication/authorization code, or error handling, even if the user does not mention logging explicitly. Assumes the logging infrastructure (logger, sinks, format, shipping) already exists; this skill covers only what to log, where, and how much.
---

# Log placement, levels and content

## Core principle
Log at boundaries (request in, call out, business event, error), not inside internal logic.
Every log entry must answer: when, where, who, and what (including the outcome).

## Scope (what this skill may change)
Only three things, using the existing logging setup as it is:
1. try/catch handling (add, fix or remove, following the cross-cutting rules below).
2. Good log statements (placement, level, fields).
3. Cleanup of existing logs (duplicates, wrong levels, log-then-throw, noise).

Do not touch anything beyond that: logger configuration, sinks, format, levels in config files, middleware registration, dependencies, or any other setting.
If a problem makes a change outside this scope unavoidable (for example the logger is not registered, or the global exception handler is missing), stop and ask the user (AskUserQuestion) whether to change it. Do not change it on your own.

## Placement table

| Location | Level | Include | Never include |
|---|---|---|---|
| Inbound request (middleware / controller / handler) | Info always, including 4xx and 5xx (the exception itself is logged by the exception handler) | One line per request: method, route, status, duration, caller identity | Body, sensitive headers |
| Outbound call (HTTP to another service, DB, message publish) | Debug on success; Warn when duration exceeds a threshold; Warn on retry or timeout; do NOT log the final failure here, throw it up | Target, operation, duration, status, attempt number | Full payload |
| Business logic / service layer | Info only for significant business events (create, status transition, cancel); Debug for decision branches | Entity IDs, status field before and after | A line per statement, logs inside loops, full entity objects |
| Data access (repository) | Usually nothing; Warn on slow query above threshold | Operation name, duration, row count | Query text with values, record data |
| Global exception handler | Error for unexpected exceptions (with stack); Info for expected failures (not found, business rule rejection) without stack | Full exception, business context (entity IDs) | Logging the same error twice |
| Consumer / background job | Info at start and end; Warn on retry or DLQ; Error on final failure (this is the boundary) | messageId, event type, attempt number, duration | Full message body |
| Startup / shutdown | Info once; Critical if startup fails | Version, environment, dependencies checked, shutdown or failure reason | Secrets, connection strings |
| Health checks | Nothing; log only on state change | Previous state -> new state | A line per check |
| Helpers, mappers, pure logic | Nothing | | |

## Required attributes
Most of these should come from the logging infrastructure and scopes, not be added manually per call:
- **When:** UTC timestamp from a synchronized clock; correlationId/traceId linking all events of one interaction.
- **Where:** service name and version, host/instance, route or entry point.
- **Who:** authenticated user or service identity; source address where relevant.
- **What:** event type, severity, action, target object, result (success/fail), reason.

## Cross-cutting rules
1. correlationId is injected automatically via logging scope / middleware and propagated across services. Do not add it manually to each call.
2. An error is logged once, at the boundary (global exception handler or consumer). Inner layers, including outbound calls, throw or wrap without logging.
3. No log-then-throw in the same place.
4. In loops: one summary line (count, successes, failures), not a line per iteration.
5. Structured logging only (key=value / JSON) with constant message templates, not string concatenation.
6. Production default level is Info.
7. A failure in the logging pipeline must never crash the request.
8. If tracing (e.g. OpenTelemetry) already measures outbound call duration, do not add a duplicate Debug log for it.

## Level guide
- **Critical:** the service cannot run (startup failure, critical dependency unavailable).
- **Error:** the current operation failed and needs attention.
- **Warn:** abnormal event the system recovered from, threshold exceeded.
- **Info:** significant normal event at a boundary or in the business, including expected failures and successful authentication.
- **Debug:** diagnostic detail, off in production.

## Before adding a log line
- Is this a boundary, or a business event? If not, it probably does not need a log.
- Would someone act on this during an incident or investigation? If not, demote to Debug or remove.
- Is the same event already logged in another layer? If so, remove it.

## Parallel agents
Split the logging work across as many parallel agents as possible (launch them in the same message).
- Each agent works on a single file only, when possible.
- When a change cannot be limited to one file, give that agent one separate, self-contained process (for example one flow or one endpoint end to end), so that no two agents edit the same file.
- Tell each agent exactly which file or process it owns, and that it must not touch anything else.

Mapping step (before the parallel agents):
1. Run one read-only agent first to map the boundaries and return a short summary: where the middleware and the global exception handler are, where the consumers/background jobs are (and who does retry and DLQ), whether correlationId and tracing are already injected, and which files already log.
2. Give that summary to every file agent, so no one adds a duplicate log or skips one that no other layer will write.
3. Files that depend on each other for the "log an error once, at the boundary" rule (for example a consumer with its retry/DLQ, or a controller with the service it calls) go to one agent as one process, not to separate file agents.

## Files rule
If possible, do not create new files: add log statements inside the existing code files and use the existing logger. Do not create helper or wrapper files for logging unless there is no other way.
