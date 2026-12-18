# Remote branch review (2026-12-18)

Reviewed every branch on `origin` against `origin/main` (`0e531fa`).
Deleting remote branches is not possible from the cloud session (git push --delete is refused),
so delete them by hand in GitHub (Branches page) or from a full-access machine.

## Delete: nothing unique left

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

## Keep: has content that main does not

| Branch | What is missing from main |
|---|---|
| `claude/fervent-meitner-btq2wg` | tfs-git: `-Author`, `Get-TfsCommitChanges` (short sha), commit pitfalls, tfs-core PS5.1 index rule. Main moved TFS skills into `plugins/tfs`, so this needs porting by hand (do not merge). Drop its speed-test prompts commits. |
| `claude/charming-pasteur-o0pbcr` | `explainer/skills-explained.html` and `explainer/skills-access-systems.html` (interactive explainers). Decide whether they belong in the repo. |
| `ccr-5f641c4a-vv0w08` | One small item: sql-access section "Only reading a procedure" (ask the user to paste it instead of connecting). The big-work skill on this branch was removed from main on purpose (DECISIONS.md, 2026-12-13): do not restore it. After porting the sql-access paragraph, delete the branch. |

## Not checked
Only branches of this repository are visible from here. Branches in other environments or repos were not checked.
