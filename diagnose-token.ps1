<#
.SYNOPSIS
    Probe the real WorkBuddy Electron app for the token decryption binding.

.DESCRIPTION
    WorkBuddy 5.x uses a launcher (WorkBuddy.exe) and a real Electron app
    (WorkBuddy-app.exe under versions\*). This script finds that app and
    probes its internal bindings. Prints structure only. No token value,
    secret key or credential is ever printed.

.PARAMETER AppExe
    Full path to WorkBuddy-app.exe. Optional.

.EXAMPLE
    .\diagnose-token.ps1
#>
[CmdletBinding()]
param(
    [string]$AppExe
)

$ErrorActionPreference = "Continue"
Write-Host "=== WorkBuddy Binding Probe v3 ===" -ForegroundColor Cyan

# 1. Find WorkBuddy-app.exe
$appExes = @()
if ($AppExe) {
    $appExes += $AppExe
} else {
    $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like "*WorkBuddy*" -and $_.Path })
    foreach ($p in $running) {
        if ([IO.Path]::GetFileName($p.Path) -ieq "WorkBuddy-app.exe") {
            $appExes += $p.Path
        }
    }
    $installRoot = Join-Path $env:LOCALAPPDATA "Programs\WorkBuddy"
    if (Test-Path -LiteralPath $installRoot) {
        $appExes += @(Get-ChildItem -LiteralPath $installRoot -Recurse -Filter "WorkBuddy-app.exe" -File -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    }
}
$appExes = @($appExes | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -Unique)

Write-Host ""
Write-Host "[1] WorkBuddy-app.exe candidates: $($appExes.Count)" -ForegroundColor Yellow
foreach ($exe in $appExes) {
    $vi = (Get-Item -LiteralPath $exe).VersionInfo
    Write-Host "  PATH    : $exe"
    Write-Host "  VERSION : $($vi.FileVersion)"
}
if ($appExes.Count -eq 0) {
    Write-Host "  NONE. Start WorkBuddy and sign in first, or use -AppExe."
    Write-Host "=== End ==="
    exit 1
}

# 2. Probe JS
$probeJs = @'
process.stdin.setEncoding('utf8');
let input = '';
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  const out = {
    node: process.version,
    electron: process.versions.electron || null,
    nodeMode: !process.versions.electron
  };
  const names = [
    'electron_browser_workbuddy_storage',
    'electron_browser_wb_storage',
    'workbuddy_storage',
    'electron_browser_storage',
    'electron_browser_app',
    'electron_browser_utils'
  ];
  const methods = ['loggerGet', 'getLogger', 'getStorageKey', 'getAtRestSecretKey', 'getConfig', 'getInfo', 'getAuthStorageKey'];
  out.bindings = {};
  for (const n of names) {
    try {
      const b = process._linkedBinding(n);
      const info = {ok: true, methods: Object.keys(b)};
      for (const m of methods) {
        if (typeof b[m] === 'function') {
          try {
            const r = b[m]();
            const item = {type: typeof r};
            if (typeof r === 'string') {
              item.preview = r.slice(0, 300);
              try {
                const p = JSON.parse(r);
                item.parsedKeys = Object.keys(p);
                item.version = p.version;
                item.hasAtRestSecretKey = (typeof p.atRestSecretKey === 'string');
                item.atRestSecretKeyLength = item.hasAtRestSecretKey ? p.atRestSecretKey.length : 0;
              } catch (e) {
                item.parseError = e.message;
              }
            } else {
              item.preview = JSON.stringify(r).slice(0, 300);
            }
            info[m] = item;
          } catch (e) {
            info[m] = {error: e.message};
          }
        }
      }
      out.bindings[n] = info;
    } catch (e) {
      out.bindings[n] = {ok: false, error: e.message};
    }
  }
  process.stdout.write('PROBE_RESULT:' + JSON.stringify(out, null, 2) + '\n');
});
'@

Write-Host ""
Write-Host "[2] Binding probe" -ForegroundColor Yellow
$encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($probeJs))
foreach ($exe in $appExes) {
    Write-Host "  EXE: $exe"
    $process = New-Object System.Diagnostics.Process
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $exe
        $info.Arguments = '-e "eval(Buffer.from(''' + $encoded + ''',''base64'').toString(''utf8''))"'
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables["ELECTRON_RUN_AS_NODE"] = "1"
        $process.StartInfo = $info
        [void]$process.Start()
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Write('{}')
        $process.StandardInput.Close()
        if (-not $process.WaitForExit(20000)) {
            $process.Kill()
            Write-Host "  TIMEOUT"
            continue
        }
        $out = $outTask.GetAwaiter().GetResult()
        $err = $errTask.GetAwaiter().GetResult()
        if ($out) {
            $out.Trim() -split "`n" | ForEach-Object {
                if ($_ -match '^PROBE_RESULT:') {
                    Write-Host "  $_"
                } else {
                    Write-Host "  OTHER_OUT: $_"
                }
            }
        }
        if ($err) {
            Write-Host "  STDERR (first 500 chars): $($err.Substring(0, [Math]::Min(500, $err.Length)))"
        }
    } catch {
        Write-Host "  PROBE ERROR: $($_.Exception.Message)"
    } finally {
        $process.Dispose()
    }
}

Write-Host ""
Write-Host "=== End of diagnostics ===" -ForegroundColor Cyan
