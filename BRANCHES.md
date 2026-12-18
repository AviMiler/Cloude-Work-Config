# Remote branch review (2026-12-18)

Reviewed every branch on `origin` against `origin/main` (`0e531fa`).
Deleting remote branches is not possible from the cloud session (git push --delete is refused),
so delete them by hand in GitHub (Branches page) or from a full-access machine.

## Delete: nothing unique left (the 3 branches under "Handled" can be deleted too: 17 in total)

| Branch | Why |
|---|---|
| `claude/jolly-ride-flgdve` | 2 commits (outlook self-send change + its revert); net diff vs main is empty |
| `claude/laughing-hamilton-woph3v` | Fully merged into main (0 commits ahead) |
| `claude/stoic-archimedes-5welco` | Fully merged into main (0 ahead) |
| `claude/tender-cerf-ta387n` | Fully merged into main (0 ahead) |
| `claude/ecstatic-meitner-kidve6` | Fully merged into main (0 ahead) |
| `claude/festive-dijkstra-uga7ai` | Fully merged into main (0 ahead) |
| `claude/cool-mccarthy-pbd0gk` | Its only commit (Gmail send_message allowed in settings) is already in main under another SHA |
| `ccr-68404904-lmmi6m` | 0 commits ahead of main |
| `ccr-7461d169-02nsfe` | 0 commits ahead of main |
| `ccr-3557f512-64yqj5` | Old November history (tfs-access, sql-access first version, workflow tools); all superseded by main |
| `ccr-480dccf6-l6lni1` | Same old November history, superseded |
| `ccr-58be6d3d-yjawph` | Same old November history, superseded |
| `ccr-b073ec15-0c8ws9` | Same old history; the "simplified sql-access" it adds is already in main |
| `ccr-bf060d6a-es032i` | Same as above |

## Handled: ported into this repo, now safe to delete

| Branch | What was done |
|---|---|
| `claude/fervent-meitner-btq2wg` | tfs-git `-Author`, `Get-TfsCommitChanges`, commit pitfalls and tfs-core PS5.1 index rule ported to `plugins/tfs` (commit 58cd6d5). Its speed-test prompts commits were dropped on purpose. |
| `claude/charming-pasteur-o0pbcr` | The two explainer pages were copied to `explainer/` (commit 221606e). |
| `ccr-5f641c4a-vv0w08` | Nothing taken: the sql-access "only reading a procedure" paragraph was removed from main on purpose (CHANGELOG 2026-12-15), and big-work was removed on purpose (DECISIONS.md, 2026-12-13). |

## Not checked
Only branches of this repository are visible from here. Branches in other environments or repos were not checked.
