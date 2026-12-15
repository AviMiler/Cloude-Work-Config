# Shared config for ALL the TFS skills (tfs-core, tfs-boards, tfs-git, tfs-builds, tfs-wiki, tfs-wiki-index, tfs-code-search).
# This file is only a TEMPLATE. Copy it ONCE to %USERPROFILE%\.claude\tfs-config.psd1 and fill in the real values there.
# The real file lives outside the skill folders, so replacing or updating a skill never overwrites it.
# Keep the real file UTF-8 with BOM (needed if the project name is Hebrew).
# Only CollectionUrl and Project are required; every other key has a default and may be removed.
@{
    # ---- Server (read by tfs-core; used by every TFS skill) ----
    CollectionUrl              = 'https://<TFS_HOST>/tfs/<COLLECTION>'
    Project                    = '<PROJECT>'

    # Web request timeout (seconds).
    TimeoutSec                 = 100

    # ---- tfs-core / tfs-boards / tfs-git / tfs-builds ----
    # List sizes: 0 or omitted -Top means DefaultTop; larger values are capped at MaxTop.
    DefaultTop                 = 20
    MaxTop                     = 200

    # Build failure log tail (lines).
    LogTailLines               = 40
    MaxLogTailLines            = 200

    # Work item states treated as closed by Get-TfsMyItems.
    ClosedStates               = @('Closed', 'Done', 'Removed')

    # Look-back window (hours); Get-TfsDailySummary was dropped, key kept for compatibility.
    SummaryHours               = 24

    # Get-TfsDeployed: release definitions inspected per call.
    DeployedDefaultDefinitions = 3
    DeployedMaxDefinitions     = 10

    # ---- tfs-wiki / tfs-wiki-index ----
    # The team's shared wiki index folder.
    WikiIndexRoot              = 'M:\ClaudeWikiIndex'

    # ---- tfs-code-search ----
    # Local folder for code snapshots; empty means %LOCALAPPDATA%\ClaudeCodeSearch.
    CodeCacheRoot              = ''
}
