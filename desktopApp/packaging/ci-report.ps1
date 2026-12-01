# CI helper (dot-sourced by .github/workflows/windows.yml): the last lines of a failed step's log become an annotation
# of the run, readable on the run page without opening the logs.
function Report-Failure([string]$Title, [string]$Log) {
  $lines = Get-Content $Log -Tail 40 | Where-Object { $_ -match '\S' }
  $text = ($lines -join "`n").Replace('%', '%25').Replace("`r", '%0D').Replace("`n", '%0A')
  Write-Host "::error title=$Title::$text"
  exit 1
}
