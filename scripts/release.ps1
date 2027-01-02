#Requires -Version 7.6

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0

function Get-Switch([string] $Name, [string] $Value) {
	$text = $Value.Trim()
	if ($text -notin 'true', 'false') { throw "Invalid $Name input: '$text'. Use true or false." }
	return $text -eq 'true'
}

function Get-Lines([string] $Text) {
	return $Text -split '\r?\n' | ForEach-Object Trim | Where-Object { $_ }
}

function Resolve-File([string] $Pattern) {
	$path = [IO.Path]::GetFullPath($Pattern, $env:GITHUB_WORKSPACE)
	if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
	$found = @(Get-Item -Path $path -ErrorAction Ignore | Where-Object { -not $_.PSIsContainer })
	if ($found.Count -eq 0) { throw "No files match: $Pattern" }
	return $found.FullName
}

if (-not (Get-Switch 'release' $env:INPUT_RELEASE)) { return }
if (-not (Get-Command gh -ErrorAction Ignore)) { throw 'Creating a release requires GitHub CLI (gh).' }

$notesFile = ([string] $env:INPUT_NOTES_FILE).Trim()
$changelog = ([string] $env:INPUT_CHANGELOG).Trim()
if ($notesFile -and $changelog) { throw 'Use either release-changelog or release-notes-file, not both.' }

$tag = ([string] $env:INPUT_TAG).Trim()
$isPushedTag = $env:GITHUB_REF_TYPE -eq 'tag' -and $tag -cin '', $env:GITHUB_REF_NAME
if ($isPushedTag) { $tag = $env:GITHUB_REF_NAME }
if ($changelog) {
	$section = & (Join-Path $PSScriptRoot 'Get-ChangelogSection.ps1') -Path (Resolve-File $changelog) -Tag $tag
	if (-not $tag) { $tag = "v$($section.Version)" }
}
if (-not $tag) { throw 'Set release-tag or release-changelog when the workflow was not started by a tag.' }

$options = @('--repo', $env:GITHUB_REPOSITORY, '--generate-notes')
$options += ($isPushedTag ? '--verify-tag' : @('--target', $env:GITHUB_SHA))
if (Get-Switch 'release-draft' $env:INPUT_DRAFT) { $options += '--draft' }
$isPrerelease = [string]::IsNullOrWhiteSpace($env:INPUT_PRERELEASE) ? $tag -match '\d\.\d+-[0-9a-z]' : (Get-Switch 'release-prerelease' $env:INPUT_PRERELEASE)
if ($isPrerelease) { $options += '--prerelease' }

$title = ([string] $env:INPUT_TITLE).Trim()
if ($title) { $options += '--title', $title }

$files = @(@($env:ARCHIVE_PATH, $env:ARCHIVE_7Z_PATH) + @(Get-Lines $env:INPUT_FILES) | Where-Object { $_ } | ForEach-Object { Resolve-File $_ } | Select-Object -Unique)
$files = @([Linq.Enumerable]::OrderBy([string[]] $files, [Func[string, string]] { Split-Path $args[0] -Leaf }, [StringComparer]::OrdinalIgnoreCase))

$notes = @()
$banner = ([string] $env:INPUT_BANNER).Trim()
if ($banner) {
	$type = ([string] $env:INPUT_BANNER_TYPE).Trim().ToUpperInvariant()
	if ($type -notin 'NOTE', 'TIP', 'IMPORTANT', 'WARNING', 'CAUTION') { throw "Invalid release-banner-type input: '$type'. Use note, tip, important, warning or caution." }
	$notes += (@("[!$type]") + ($banner -split '\r?\n') | ForEach-Object { "> $_" }) -join "`n"
}
if ($notesFile) {
	$text = (@(Get-Content -LiteralPath (Resolve-File $notesFile)) -join "`n").Trim()
	if (-not $text) { throw "The release notes file is empty: $notesFile" }
	$notes += $text
}
if ($changelog) { $notes += $section.Notes }
if (Get-Switch 'release-checksums' $env:INPUT_CHECKSUMS) {
	$rows = $files | ForEach-Object { "| ``$(Split-Path $_ -Leaf)`` | ``$((Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash.ToLowerInvariant())`` |" }
	$notes += (@('### Checksums', '| File | SHA-256 |', '|------|---------|') + $rows) -join "`n"
}
if ($notes) {
	$path = Join-Path $env:RUNNER_TEMP 'release-notes.md'
	Set-Content -LiteralPath $path -Value ($notes -join "`n`n")
	$options += '--notes-file', $path
}

$url = & gh release create @options '--' $tag @files | Select-Object -Last 1
if ($LASTEXITCODE -ne 0) { throw "Failed to create the $tag release, exit code $LASTEXITCODE." }

"url=$url", "tag=$tag" | Add-Content -LiteralPath $env:GITHUB_OUTPUT
Write-Host "Created the $tag release: $url"
