# Git and pull requests: raw REST

Start each block with the imports from SKILL.md and `$Proj = (Get-TfsContext).Proj`. `<repo>` = repository name or id. Branch names in URLs are WITHOUT `refs/heads/`; in ref fields they are WITH it. Limit every list (`Select-Object -First 20`). Writes: see the rules in SKILL.md.

## Contents
1. Repositories and branches
2. Commits, files, diffs
3. Pull requests: read
4. Pull requests: write
5. Linking to work items
6. Pitfalls

## 1. Repositories and branches
```powershell
Invoke-Tfs "$Proj/_apis/git/repositories/<repo>"
Invoke-Tfs "$Proj/_apis/git/repositories/<repo>/stats/branches" | Select-Object -First 20 name, aheadCount, behindCount
(Invoke-Tfs "$Proj/_apis/git/repositories/<repo>/refs?filter=heads/feature").value | Select-Object name, objectId   # prefix filter
(Invoke-Tfs "$Proj/_apis/git/repositories/<repo>/refs?filter=tags/").value | Select-Object name
```
Create a branch (WRITE): POST `$Proj/_apis/git/repositories/<repo>/refs` with `@( @{ name="refs/heads/feature/x"; oldObjectId="0000000000000000000000000000000000000000"; newObjectId="<sourceCommitSha>" } )`. The sha is the `objectId` of the source ref. Check `success` in the response. Deleting a branch: same POST with the current sha as `oldObjectId` and zeros as `newObjectId`; confirm first, never for develop, main, master, production. Creating or deleting repos needs explicit confirmation. Prefer local `git` for normal branch work.

## 2. Commits, files, diffs
```powershell
$q = "$Proj/_apis/git/repositories/<repo>"
Invoke-Tfs "$q/commits/<sha>"                       # one commit (author, committer, parents)
Get-TfsCommitChanges -Repo <repo> -Sha <sha>        # real files only: ChangeType, Path
(Invoke-Tfs "$q/items?scopePath=/src&recursionLevel=OneLevel&versionDescriptor.version=<branch>").value | Select-Object path, isFolder
Invoke-Tfs "$q/items?path=/src/file.cs&versionDescriptor.version=<branch>&includeContent=true&`$format=text" -Raw   # plain text, NOT JSON: do not ConvertFrom-Json
Invoke-Tfs "$q/items/src/file.cs?versionType=commit&version=<sha>&`$format=text" -Raw   # file at a commit: path IN the url
Invoke-Tfs "$q/diffs/commits?baseVersion=<a>&targetVersion=<b>&baseVersionType=branch&targetVersionType=branch"
```
- Commit filters (add to `Get-TfsCommits`-style URL `$q/commits?`): `searchCriteria.author=`, `searchCriteria.fromDate=2026-11-01`, `searchCriteria.toDate=`, `searchCriteria.itemPath=/src/file.cs`, `searchCriteria.$skip=20`. In a double-quoted string write `searchCriteria.`$top`.
- `recursionLevel`: None, OneLevel, Full (Full on a large repo is slow). Add `&versionDescriptor.versionType=branch|tag|commit`. Binary files: `-OutFile`.
- Diff result: `aheadCount`, `behindCount`, `changes` (changeType add, edit, delete, rename). For a file content diff, read both versions and compare locally.
- Raw `/commits/<sha>/changes`: each `changes[].item` is an OBJECT (`path`, `objectId`, `gitObjectType`, `isFolder`), not a string, and folders (`tree`) are listed too; the file is the `blob` entry. Use `Get-TfsCommitChanges`.
- A file at a commit: `items?path=..&versionDescriptor.version=<sha>` gives 404 (TF401175, version descriptor not resolved) unless `&versionDescriptor.versionType=commit` is added. The working form is the path in the url: `items/<encoded path>?versionType=commit&version=<sha>`.
- `-Raw` with `$format=text` returns the file content as a string (can be 10,000+ characters). Never pipe it to `ConvertFrom-Json`.
- Merge commit: a "Merged PR" commit is often byte-identical to its parent (empty diff, no changes). Take the real diff between the base (the develop commit before the PR) and the head: `diffs/commits?baseVersion=<base>&targetVersion=<head>&baseVersionType=commit&targetVersionType=commit`; `aheadCount` = commits on the branch, `behindCount` 0 means the branch was cut at the base.
- Author, committer and `changeCounts` are in the raw `commits` JSON. `Get-TfsCommits` hides them unless `-Author`. If a property of a parsed commit comes back empty, re-fetch with `-Raw`, run `ConvertFrom-Json` yourself and read the member with quotes (`$c.'author'.'name'`).
- Work items of a commit: `.../commits/<sha>/workitems` returns 404 on this server, do not use it; read the PR work items instead (section 3) or the work item with relations.
- Changing files through the API is error-prone: use local `git`.

## 3. Pull requests: read
```powershell
$p = "$Proj/_apis/git/repositories/<repo>/pullrequests"
Invoke-Tfs "$p/<prId>"                                # details, mergeStatus, reviewers
(Invoke-Tfs "$p/<prId>/commits").value | Select-Object commitId, comment
(Invoke-Tfs "$p/<prId>/workitems").value | Select-Object id, url
(Invoke-Tfs "$p/<prId>/threads").value | Select-Object id, status, @{n='first';e={$_.comments[0].content}}
(Invoke-Tfs "$p/<prId>/iterations").value | Select-Object id, description
```
Filters on lists: `searchCriteria.sourceRefName=refs/heads/..`, `searchCriteria.creatorId=<guid>`, `searchCriteria.reviewerId=<guid>`, `$top`, `$skip`. `mergeStatus`: succeeded, conflicts, queued, rejectedByPolicy, failure. Policies explain why a PR cannot complete (read only, never change): `(Invoke-Tfs "$Proj/_apis/policy/configurations").value`.

## 4. Pull requests: write (confirm each)
Create: POST `$p` with `@{ sourceRefName="refs/heads/<source>"; targetRefName="refs/heads/<target>"; title="..."; description="..."; workItemRefs=@(@{ id="1234" }); reviewers=@(@{ id="<identityGuid>" }); isDraft=$false }`. Show title, description, source, target and work items first; check both branches exist and source is ahead of target (diff above) or the PR is empty. Reviewer GUIDs come from an existing PR's `reviewers`, never guessed.
- Update: PATCH `$p/<prId>` with `@{ title=..; description=.. }`.
- Comment thread: POST `$p/<prId>/threads` with `@{ comments=@(@{ parentCommentId=0; content="Text"; commentType=1 }); status=1 }`. Status: 1 active, 2 fixed, 3 wontFix, 4 closed, 5 byDesign, 6 pending. Reply: POST `.../threads/<threadId>/comments` with `@{ content="Text"; parentCommentId=1 }`.
- Vote (explicit request only): PUT `$p/<prId>/reviewers/<myIdentityId>` with `@{ vote = 10 }`. 10 approved, 5 with suggestions, 0 none, -5 waiting, -10 rejected.
- Complete (SECOND confirmation): read the PR, then PATCH `$p/<prId>` with `@{ status="completed"; lastMergeSourceCommit=@{ commitId=<pr lastMergeSourceCommit commitId> }; completionOptions=@{ deleteSourceBranch=$false; mergeStrategy="squash"; bypassPolicy=$false } }`. Strategies: noFastForward, squash, rebase, rebaseMerge. May be async: re-read `status` and `mergeStatus`.
- Abandon (SECOND confirmation): PATCH `@{ status="abandoned" }`. Re-activate: `@{ status="active" }`.

## 5. Linking to work items
A. At commit time (preferred, no API write): put `#<workItemId>` in the message (`git commit -m "Fix validation #1234"`, several: `#1234 #1235`); after the push TFS links it. Find the user's open items with tfs-boards, ask when more than one, never guess the id.
B. Already pushed commit: PATCH `_apis/wit/workitems/<id>` with content type `application/json-patch+json` and `@( @{ op="add"; path="/relations/-"; value=@{ rel="ArtifactLink"; url=$art; attributes=@{ name="Fixed in Commit" } } } )`, where `$art = "vstfs:///Git/Commit/$projId%2F$repoId%2F<commitSha>"`. Ids: `$projId = (Invoke-Tfs "_apis/projects/$Proj").'id'`, `$repoId = (Invoke-Tfs "$Proj/_apis/git/repositories/<repo>").'id'`.
C. PR: pass `workItemRefs` on create, or ArtifactLink `vstfs:///Git/PullRequestId/<projectId>%2F<repoId>%2F<prId>` (name `Pull Request`).
D. Branch: `vstfs:///Git/Ref/<projectId>%2F<repoId>%2FGB<branchName>` (name `Branch`), slashes in the branch name encoded as `%2F`.
Verify by reading the work item with `$expand=relations`.

## 6. Pitfalls
- `$p?x=1` is read as the variable `$p?`: write `${p}?x=1`.
- PR statuses (`.../statuses`) return 400 on this server: skip.
- 404 on a repo: use the exact name (case can matter). `refs?filter=heads/x` is a prefix filter and may return several refs.
- Special characters in query values: `[uri]::EscapeDataString()` (a `/` inside `version=` is fine).
- PR create returns 409 if an active PR with the same source and target exists. An empty PR (no diff) is accepted but cannot be completed.
