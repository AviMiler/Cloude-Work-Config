# Wiki page writes (only when the user asks)

Writes need the user's explicit request and approval of the exact text first (tfs-core rules 2-3). Searching and reading use `Search-Wiki` / `Get-WikiPage` instead.

```powershell
(Invoke-Tfs "$Proj/_apis/wiki/wikis").'value' | Select-Object 'id', 'name', 'type'
Invoke-Tfs "$Proj/_apis/wiki/wikis/<wikiId>/pages?path=/&recursionLevel=OneLevel"
Invoke-Tfs "$Proj/_apis/wiki/wikis/<wikiId>/pages?path=/PageName&includeContent=true"
```
- Page content is markdown in `.'content'`.
- Creating or updating a page is a PUT with `@{ content = "..." }`, plus an `If-Match` ETag header for updates. `Invoke-Tfs` has no custom headers, so use `Invoke-RestMethod` directly (same Windows auth, see the tfs-core skill).
