<#
.SYNOPSIS
Offline tests of chocolatey/publish.ps1 -Mode Retry and the staged rollout
of the desktop app (2.4.0): the helper moves with the app, so a version
staged on Windows below 100 (the app's windows/ROLLOUT), a halted one
included, is held, never pushed to every Chocolatey user by the daily retry.

.DESCRIPTION
No network, no key: Invoke-WebRequest (the package page, windows/ROLLOUT),
gh (the releases, the runs in progress) and Start-Sleep are replaced by
functions answering from the scenario. Without CHOCOLATEY_API_KEY a push
stops at once on "CHOCOLATEY_API_KEY is not available" (exit 1): that line
is how a test sees that the retry would have pushed.

  pwsh -NoProfile -File tests/release/chocolatey_retry_tests.ps1
  pwsh -NoProfile -File tests/release/chocolatey_retry_tests.ps1 -Script <other copy>

Run by tests/release/chocolatey_retry_test.sh (release_scripts.yml). Kept in
step with edamame_app tools/release_tests/chocolatey_retry_tests.ps1.
#>
param(
  [string] $Script = (Join-Path $PSScriptRoot '../../chocolatey/publish.ps1')
)

$ErrorActionPreference = 'Stop'
$Script = (Resolve-Path -LiteralPath $Script).Path
$PackageId = 'edamame-helper'
$AssetFormat = 'edamame-helper-windows-{0}.msi'
$RolloutUrl = 'https://edamame.s3.eu-west-1.amazonaws.com/windows/ROLLOUT'

# The scenario the replaced commands answer from.
$global:Scenario = $null

function global:Start-Sleep { param([int] $Seconds, [int] $Milliseconds) }

function global:Invoke-WebRequest {
  param([string] $Uri, [string] $OutFile, [string] $Method, [switch] $UseBasicParsing, $ErrorAction)
  $s = $global:Scenario
  if ($Uri -like 'https://community.chocolatey.org/packages/*') {
    $rows = ($s.Feed | ForEach-Object { "<tr><td class=""version""><a><span>$($_.Version)</span></a></td><td>$($_.Status)</td></tr>" }) -join ''
    return [pscustomobject]@{ Content = "<html><table id=""versionhistory"">$rows</table></html>"; Headers = @{} }
  }
  if ($Uri -eq $RolloutUrl) {
    $s.RolloutReads++
    if ($s.RolloutStatus -ne 200) {
      $msg = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$s.RolloutStatus)
      throw [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $($s.RolloutStatus).", $msg)
    }
    $content = $s.Rollout
    if ($s.RolloutBytes) { $content = [System.Text.Encoding]::UTF8.GetBytes($s.Rollout) }
    $headers = @{}
    if ($s.RolloutModified) { $headers['Last-Modified'] = @($s.RolloutModified.ToString('r')) }
    return [pscustomobject]@{ Content = $content; Headers = $headers }
  }
  throw "unexpected request in the test: $Uri"
}

function global:gh {
  $global:LASTEXITCODE = 0
  $s = $global:Scenario
  $a = $args -join ' '
  if ($a -like 'api repos/*/releases*') {
    $list = @($s.Releases | ForEach-Object {
        [ordered]@{ tag = "v$($_.Version)"; published = $_.Published.ToUnixTimeSeconds(); assets = @($AssetFormat -f $_.Version) }
      })
    return (ConvertTo-Json -InputObject $list -Depth 4 -Compress)
  }
  if ($a -like 'run list *') { return [string]$s.Running }
  throw "unexpected gh call in the test: $a"
}

function New-Scenario {
  param([string] $Rollout = '', [int] $RolloutStatus = 200, [switch] $RolloutBytes, $RolloutModified = $null,
        [int] $PublishedDaysAgo = 1, $Feed = @(@{ Version = '9.9.8'; Status = 'Approved' }), [int] $Running = 0)
  $now = [DateTimeOffset]::UtcNow
  [pscustomobject]@{
    Rollout         = $Rollout
    RolloutStatus   = $RolloutStatus
    RolloutBytes    = [bool]$RolloutBytes
    RolloutModified = $RolloutModified
    RolloutReads    = 0
    Releases        = @([pscustomobject]@{ Version = '9.9.9'; Published = $now.AddDays(-$PublishedDaysAgo) },
                        [pscustomobject]@{ Version = '9.9.8'; Published = $now.AddDays(-$PublishedDaysAgo - 30) })
    Feed            = @($Feed | ForEach-Object { [pscustomobject]$_ })
    Running         = $Running
  }
}

# Runs the retry in a scratch directory. Sets $Out (every stream), $Rc and $Result (the step output).
function Invoke-Retry([int] $MaxDeferredDays = 7) {
  $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("choco-retry-" + [guid]::NewGuid())
  New-Item -ItemType Directory -Path $dir | Out-Null
  $env:GITHUB_OUTPUT = Join-Path $dir 'output.txt'
  $env:GITHUB_STEP_SUMMARY = Join-Path $dir 'summary.md'
  $env:GITHUB_REPOSITORY = 'edamametechnologies/edamame_helper'
  Remove-Item Env:CHOCOLATEY_API_KEY -ErrorAction SilentlyContinue
  Push-Location $dir
  try {
    $global:LASTEXITCODE = 0
    $script:Out = & $Script -Mode Retry -MaxDeferredDays $MaxDeferredDays -MarkerDir $dir *>&1 | Out-String
    $script:Rc = $LASTEXITCODE
  } catch {
    $script:Out = "THROWN: $($_.Exception.Message)"
    $script:Rc = 99
  } finally {
    Pop-Location
  }
  $script:Result = ''
  if (Test-Path $env:GITHUB_OUTPUT) {
    $line = Get-Content $env:GITHUB_OUTPUT | Where-Object { $_ -like 'result=*' } | Select-Object -Last 1
    if ($line) { $script:Result = $line.Substring(7) }
  }
  Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
}

$Pushed = 'CHOCOLATEY_API_KEY is not available'
$Failures = @()
function Check([string] $name, [bool] $ok) {
  if (-not $ok) {
    $script:Failures += $name
    Write-Host "    FAILED: $name"
    Write-Host ($script:Out -split "`n" | ForEach-Object { "    | $_" } | Out-String)
  }
}
function Test-Case([string] $name, [scriptblock] $body) {
  $before = $script:Failures.Count
  & $body
  if ($script:Failures.Count -eq $before) { Write-Host "ok    $name" } else { Write-Host "FAIL  $name" }
}

Test-Case 'a halted version is held, not pushed' {
  $global:Scenario = New-Scenario -Rollout "9.9.9 0`n"
  Invoke-Retry
  Check 'halted: exit 0' ($Rc -eq 0)
  Check 'halted: result held' ($Result -eq 'held')
  Check 'halted: said' ($Out -like "*$PackageId v9.9.9 is not pushed: the staged rollout of v9.9.9 is halted on Windows*")
  Check 'halted: no push' ($Out -notlike "*$Pushed*")
}

Test-Case 'a version staged below 100 is held' {
  $global:Scenario = New-Scenario -Rollout '9.9.9 20'
  Invoke-Retry
  Check 'staged: exit 0' ($Rc -eq 0)
  Check 'staged: result held' ($Result -eq 'held')
  Check 'staged: said' ($Out -like '*is staged at 20% on Windows*')
  Check 'staged: no push' ($Out -notlike "*$Pushed*")
}

Test-Case 'ROLLOUT as bytes (an octet-stream object) is read' {
  $global:Scenario = New-Scenario -Rollout "9.9.9 0`n" -RolloutBytes
  Invoke-Retry
  Check 'bytes: result held' ($Result -eq 'held')
  Check 'bytes: no push' ($Out -notlike "*$Pushed*")
}

Test-Case 'held days never fail the run' {
  # Published 30 days ago, still halted: held, not "deferred too long".
  $global:Scenario = New-Scenario -Rollout '9.9.9 0' -PublishedDaysAgo 30
  Invoke-Retry
  Check 'long hold: exit 0' ($Rc -eq 0)
  Check 'long hold: result held' ($Result -eq 'held')
  Check 'long hold: no limit error' ($Out -notlike '*deferred too long*')
}

Test-Case 'a completed rollout is pushed' {
  $global:Scenario = New-Scenario -Rollout '9.9.9 100' -RolloutModified ([DateTimeOffset]::UtcNow.AddHours(-2))
  Invoke-Retry
  Check 'complete: pushed' ($Out -like "*$Pushed*")
}

Test-Case 'the days held before the completion do not count' {
  # Published 30 days ago, completed a day ago, a push in progress elsewhere
  # (no push from here): 1 day of deferral, under the limit.
  $global:Scenario = New-Scenario -Rollout '9.9.9 100' -PublishedDaysAgo 30 -RolloutModified ([DateTimeOffset]::UtcNow.AddDays(-1)) -Running 1
  Invoke-Retry
  Check 'counted from the completion: exit 0' ($Rc -eq 0)
  Check 'counted from the completion: 1 day' ($Out -like '*, 1 days (not counting 29 days held by the staged rollout)*')
  Check 'counted from the completion: no limit error' ($Out -notlike '*deferred too long*')
  # Without the completion's date: counted from the publication.
  $global:Scenario = New-Scenario -Rollout '9.9.9 100' -PublishedDaysAgo 30 -Running 1
  Invoke-Retry
  Check 'no date: the limit' ($Rc -eq 1 -and $Out -like '*deferred too long*')
}

Test-Case 'nothing staged, or another version: pushed' {
  $global:Scenario = New-Scenario -RolloutStatus 403
  Invoke-Retry
  Check 'absent: pushed' ($Out -like "*$Pushed*")
  $global:Scenario = New-Scenario -Rollout '9.9.8 0'
  Invoke-Retry
  Check 'another version: pushed' ($Out -like "*$Pushed*")
  $global:Scenario = New-Scenario -Rollout 'garbage'
  Invoke-Retry
  Check 'not a staged version: pushed' ($Out -like "*$Pushed*")
}

Test-Case 'ROLLOUT unread: nothing pushed, the run fails' {
  $global:Scenario = New-Scenario -RolloutStatus 500
  Invoke-Retry
  Check 'unread: exit 1' ($Rc -eq 1)
  Check 'unread: result unknown' ($Result -eq 'unknown')
  Check 'unread: said' ($Out -like '*staged rollout unread*')
  Check 'unread: no push' ($Out -notlike "*$Pushed*")
  Check 'unread: read three times' ($global:Scenario.RolloutReads -eq 3)
}

Test-Case 'on the feed already: ROLLOUT not read' {
  $global:Scenario = New-Scenario -Rollout '9.9.9 0' -Feed @(@{ Version = '9.9.9'; Status = 'Approved' })
  Invoke-Retry
  Check 'current: result' ($Result -eq 'current')
  Check 'current: ROLLOUT not read' ($global:Scenario.RolloutReads -eq 0)
}

Write-Host ''
if ($Failures.Count -gt 0) {
  Write-Host "$($Failures.Count) check(s) failed (script under test: $Script)"
  exit 1
}
Write-Host "all passed (script under test: $Script)"
exit 0
