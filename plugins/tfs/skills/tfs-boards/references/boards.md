# Boards reference: work items, queries, links, sprints

Prerequisite: import Boards.psm1 (SKILL.md). For raw REST set the project and base first: `$ctx = Get-TfsContext; $Proj = $ctx.Proj; $Base = $ctx.Base`. API version 6.0 unless stated (tfs-core SKILL.md has the version table).

## 1. Concepts
- A work item has an integer id, a type (`System.WorkItemType`), a state (`System.State`), fields and relations (links).
- The process template decides types and states (Agile: User Story; Scrum: Product Backlog Item; CMMI: Requirement; Basic: Issue). The organization may customize it: ALWAYS discover (section 2), never assume.
- Common fields: `System.Title` (required), `System.Description` (HTML), `System.State`, `System.Reason`, `System.AssignedTo`, `System.AreaPath`, `System.IterationPath`, `System.Tags` (semicolon-separated string), `Microsoft.VSTS.Common.Priority` (1-4), `Microsoft.VSTS.Common.Severity` (bugs), `Microsoft.VSTS.Scheduling.StoryPoints` / `Effort`, `OriginalEstimate`, `RemainingWork`, `CompletedWork`, `Microsoft.VSTS.Common.AcceptanceCriteria`, `Microsoft.VSTS.TCM.ReproSteps` (Bug).
- Read-only: Id, Rev, CreatedDate, CreatedBy, ChangedDate, ChangedBy.

## 2. Discovery
```powershell
# types: large response (about 700 KB); always select only the names
(Invoke-Tfs "$Proj/_apis/wit/workitemtypes").value | Select-Object name
# if that returns nothing: (Invoke-Tfs "$Proj/_apis/wit/workitemtypecategories").value | Select-Object name
$t = Invoke-Tfs "$Proj/_apis/wit/workitemtypes/Task"
$t.states | Select-Object name, category                                      # valid states
$t.fields | Where-Object alwaysRequired | Select-Object referenceName, name   # required fields
Invoke-Tfs "$Proj/_apis/wit/classificationnodes?`$depth=4"                    # area and iteration trees
(Invoke-Tfs "_apis/wit/fields").value | Select-Object referenceName, name, type | Select-Object -First 60
(Invoke-Tfs "_apis/projects/$Proj/teams").value | Select-Object name, id      # 100+ teams: use `$top`, never loop over all
```
- A state the user names (e.g. "Done") must exist in `$t.states`; use the exact spelling.
- Field `type` gives the value format: string, integer, double, dateTime, html, identity, treePath.

## 3. WIQL queries
My open items: `Get-TfsMyItems`. Everything else: two steps, WIQL returns ids only, then fetch fields in batches of at most 200 ids.
```powershell
$q = @{ query = "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = @project AND [System.AssignedTo] = @Me AND [System.State] NOT IN ('Closed','Done','Removed') ORDER BY [System.ChangedDate] DESC" }
$ids = (Invoke-Tfs "$Proj/_apis/wit/wiql?`$top=100" -Method POST -Body $q).workItems | ForEach-Object { $_.'id' }
$body = @{ ids = @($ids | Select-Object -First 100); fields = @("System.Title","System.State","System.WorkItemType") }
(Invoke-Tfs "_apis/wit/workitemsbatch" -Method POST -Body $body).value | ForEach-Object { $_.fields } | Select-Object 'System.Title','System.State'
```
- Operators: `= <> > < >= <=`, `IN`, `NOT IN`, `CONTAINS`, `UNDER` (area/iteration trees), `EVER`, `IS EMPTY`, `IS NOT EMPTY`. Macros: `@Me`, `@Project`, `@Today - 7`, `@StartOfWeek`, `@CurrentIteration` (needs the team in the URL: `$Proj/<team>/_apis/wit/wiql`).
- Filter by `[System.TeamProject] = @project` on a project-level URL. The SELECT list is ignored for flat queries (ids only). A quote in a value is doubled (`''`).
- Examples (append to a WHERE): bugs `[System.WorkItemType] = 'Bug' AND [System.State] <> 'Closed'`; last week `[System.ChangedDate] >= @Today - 7`; title `[System.Title] CONTAINS 'login'`; tag `[System.Tags] CONTAINS 'urgent'`; sprint `[System.IterationPath] UNDER '$Proj\Sprint 12'`; area `[System.AreaPath] UNDER '$Proj\TeamA'`.
- Tree: `Get-TfsTree -Id N [-Depth N] [-Top N] [-Summary]`. Raw: `SELECT [System.Id] FROM WorkItemLinks WHERE ([Source].[System.Id] = 1234) AND ([System.Links.LinkType] = 'System.LinkTypes.Hierarchy-Forward') MODE (Recursive)`. A link query MUST use `FROM WorkItemLinks` and a MODE; the id is an integer literal; the result is in `workItemRelations` (first entry has no source = root), not `workItems`.
- More than 20,000 results fails (400): narrow the query. Batch answers are unordered: restore your own order.

## 4. Reading
`Get-TfsItem -Id N [-Fields 'System.AssignedTo'] [-Links]`; parent = `System.LinkTypes.Hierarchy-Reverse`. Raw:
```powershell
Invoke-Tfs "_apis/wit/workitems/1234"                      # fields only
Invoke-Tfs "_apis/wit/workitems/1234?`$expand=relations"   # plus links
(Invoke-Tfs "_apis/wit/workItems/1234/revisions").value | Select-Object rev
(Invoke-Tfs "_apis/wit/workItems/1234/updates").value      # field-level history
```
- `fields=` and `$expand=` cannot be combined. With a variable id write `"..._apis/wit/workitems/${id}?..."` (without braces PowerShell reads `$id?` as one variable and the call returns 404).
- `System.AssignedTo` is an object: use its `displayName`. The id of a relation target is the last segment of its url.

## 5. Creating (New-TfsItem)
```powershell
New-TfsItem -Type Task -Title "Task title" -ParentId 1234 -Fields @{ 'Microsoft.VSTS.Common.Priority' = 2; 'System.Description' = '<p>Description</p>' }   # dry run
New-TfsItem -Type Task -Title "Task title" -ParentId 1234 -Fields @{ 'Microsoft.VSTS.Common.Priority' = 2 } -Commit                                     # real, after approval
```
- A type with a space (`User Story`) is fine. `-ParentId` adds the parent link in the same call (one parent only).
- Area/iteration: `'System.AreaPath' = $Proj`, `'System.IterationPath' = "$Proj\Sprint 12"` in `-Fields`; omitted means the project default.
- Assign: copy the exact `AssignedTo` format (display or unique name) from an existing item.
- Description and repro steps are HTML. Tags: `"tag1; tag2"`. Never use `bypassRules`.

## 6. Updating (Set-TfsItem, ONE item per call)
```powershell
Set-TfsItem -Id 1234 -Fields @{ 'System.State' = 'Active'; 'System.Title' = 'New title' }   # dry run
Set-TfsItem -Id 1234 -Fields @{ 'System.State' = 'Active' } -ExpectedRev 7 -Commit           # optimistic lock
Set-TfsItem -Id 1234 -Fields @{ 'Microsoft.VSTS.Common.Priority' = $null }                   # removes the field
Set-TfsItem -Id 1234 -AddTag 'reviewed', 'urgent' -Commit                                    # merges tags
```
- `System.Tags` inside `-Fields` REPLACES the whole string; `-AddTag` adds. State changes must follow the workflow; if rejected, move through intermediate states.
- Bulk: recipes.md section 3.

## 7. Links
Not covered by the functions; use a PATCH with `application/json-patch+json` (dry run with `?validateOnly=true` first, then the tfs-core write rules):
```powershell
$ops = @( @{ op="add"; path="/relations/-"; value=@{ rel="System.LinkTypes.Related"; url="$Base/_apis/wit/workItems/<id>"; attributes=@{ comment="optional" } } } )
Invoke-Tfs "_apis/wit/workitems/1234?validateOnly=true" -Method PATCH -Body $ops -ContentType "application/json-patch+json"
# remove: @{ op="remove"; path="/relations/<index>" }   (index from $expand=relations)
```
| Meaning | rel |
|---|---|
| parent / child | `System.LinkTypes.Hierarchy-Reverse` / `System.LinkTypes.Hierarchy-Forward` |
| related | `System.LinkTypes.Related` |
| predecessor / successor | `System.LinkTypes.Dependency-Reverse` / `System.LinkTypes.Dependency-Forward` |
| duplicate of / duplicates | `System.LinkTypes.Duplicate-Forward` / `System.LinkTypes.Duplicate-Reverse` |
| hyperlink / attachment | `Hyperlink` / `AttachedFile` |
| commit, PR, build, branch | `ArtifactLink` (see the tfs-git skill) |
- One parent only (a second parent link fails); the hierarchy must respect backlog levels.

## 8. Comments
```powershell
Invoke-Tfs "$Proj/_apis/wit/workItems/1234/comments" -Method POST -Body @{ text = "Comment text (HTML allowed)" } -Ver "6.0-preview.3"
(Invoke-Tfs "$Proj/_apis/wit/workItems/1234/comments" -Ver "6.0-preview.3").comments | Select-Object text
```
- On 404/400 fall back to a PATCH op `add /fields/System.History`. Avoid @mentions unless asked. A comment is a write: tfs-core rules 2 and 6.

## 9. Attachments
Upload the bytes, then link them with an `AttachedFile` relation (section 7):
```powershell
$bytes = [IO.File]::ReadAllBytes("C:\path\file.pdf")
$u = Invoke-RestMethod -Uri "$Base/_apis/wit/attachments?fileName=file.pdf&api-version=6.0" -Method POST -Body $bytes -ContentType "application/octet-stream" -UseDefaultCredentials
```
Then PATCH `value=@{ rel="AttachedFile"; url=$u.url; attributes=@{ comment="file" } }`. Server size limit is often 4 MB. Upload only what the user asked for.

## 10. Deleting
`Invoke-Tfs "_apis/wit/workitems/1234" -Method DELETE` moves to the recycle bin (recoverable). NEVER use `destroy=true`. Needs explicit confirmation naming the id and title (tfs-core rule 3).

## 11. Teams, sprints, boards
Team paths: `$Proj/<team>/_apis/work/...`
```powershell
$team = "<team name>"
Invoke-Tfs "$Proj/$team/_apis/work/teamsettings"
(Invoke-Tfs "$Proj/$team/_apis/work/teamsettings/iterations").value | Select-Object name, path
(Invoke-Tfs "$Proj/$team/_apis/work/teamsettings/iterations?`$timeframe=current").value
Invoke-Tfs "$Proj/$team/_apis/work/teamsettings/iterations/<iterationId>/workitems" -Ver "6.0-preview.1"   # 6.0 gives 400
Invoke-Tfs "$Proj/$team/_apis/work/teamsettings/iterations/<iterationId>/capacities" -Ver "6.0-preview.2"
(Invoke-Tfs "$Proj/$team/_apis/work/backlogs" -Ver "6.0-preview.1").value | Select-Object name        # 6.0 gives 400
(Invoke-Tfs "$Proj/$team/_apis/work/boards").value | Select-Object name
```
- Moving an item to a sprint = update `System.IterationPath`. Board columns (`System.BoardColumn`) are mostly read-only: change `System.State`.
- A team with no iterations configured gives an empty list and 404/500 for current iteration and `@CurrentIteration`: a team setup issue, not permissions (tfs-core: never conclude "no access" from 400/404). Try another team.

## 12. Saved queries
```powershell
Invoke-Tfs "$Proj/_apis/wit/queries?`$depth=2"
Invoke-Tfs "$Proj/_apis/wit/queries/My Queries/Open Bugs?`$expand=wiql"
Invoke-Tfs "$Proj/_apis/wit/wiql/<queryId>"          # run a saved query
```

## 13. Specification to work items
1. Read the whole spec: goals, features, requirements, acceptance criteria.
2. Discover types, required fields, area and iteration (section 2); use only types that exist.
3. Propose the hierarchy as a numbered tree (type, title, short description, estimate, priority); wait for approval.
4. Dry run `New-TfsItem` for the first item of each type.
5. `-Commit` parents first, saving each returned Id in `$map`; then children with `-ParentId`.
6. Verify (WIQL or `Get-TfsTree`) and print ID, type, title, parent. On a midway failure stop, report what exists, ask.
Style: short action-like titles; description = goal and scope; acceptance criteria as a bulleted list; one task is about a day at most.

## 14. Pitfalls
- 400 on create: missing required field, or a state/area/iteration that does not exist. Read the dry-run error.
- `$Task` in double quotes expands to empty: write `` `$Task ``. A one-element ops list must stay an array: `@( ... )`.
- `"...$id?..."` must be `"...${id}?..."`.
