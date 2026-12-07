<#
.SYNOPSIS
    Export the phone:AT:RT token string from a locally installed WorkBuddy desktop client.

.DESCRIPTION
    Supports WorkBuddy 5.6+ encrypted credentials ($wbEncrypted / suite 1 / sym-v1).
    Reads the auth file, then decrypts encrypted fields using the real Electron
    app located via activation.record. Read-only: it never modifies the client
    login state and never sends network requests. Works in Windows Sandbox.

.PARAMETER Phone
    Phone number of the currently signed-in WorkBuddy account.
    Prompts interactively when omitted.

.PARAMETER WorkbuddyExe
    Full path to WorkBuddy.exe (launcher) or WorkBuddy-app.exe. Optional.

.PARAMETER OutFile
    Optional. Write the result to this file (useful with Sandbox shared folders).

.EXAMPLE
    .\extract-token.ps1

.EXAMPLE
    .\extract-token.ps1 -Phone 13800138000 -OutFile C:\share\token.txt

.EXAMPLE
    .\extract-token.ps1 -WorkbuddyExe "D:\WorkBuddy\WorkBuddy.exe"
#>
[CmdletBinding()]
param(
    [string]$Phone,
    [string]$WorkbuddyExe,
    [string]$OutFile
)

$ErrorActionPreference = "Stop"

function Fail([string]$message) {
    throw $message
}

# 1. Phone number
if ($Phone) {
    $Phone = $Phone.Trim()
} else {
    $Phone = (Read-Host "Enter the WorkBuddy account phone number").Trim()
}
if ($Phone -notmatch '^\+?[0-9]{5,20}$') {
    Fail "Invalid phone number format."
}

# 2. Auth file
$authPath = Join-Path $env:LOCALAPPDATA "CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info"
Write-Host "Auth file: $authPath" -ForegroundColor DarkGray
if (-not (Test-Path -LiteralPath $authPath)) {
    Fail "Auth file not found. Sign in to WorkBuddy desktop first."
}
try {
    $data = Get-Content -LiteralPath $authPath -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    Fail "Auth file is not valid JSON: $($_.Exception.Message)"
}

$atRaw = $data.accessToken
if (-not $atRaw) { $atRaw = $data.auth.accessToken }
$rtRaw = $data.refreshToken
if (-not $rtRaw) { $rtRaw = $data.auth.refreshToken }
if ($null -eq $atRaw) { Fail "Auth file is missing accessToken." }
if ($null -eq $rtRaw) { Fail "Auth file is missing refreshToken." }

# 3. Determine if decryption is needed
function Is-Encrypted($v) {
    return ($v -isnot [string] -and $null -ne $v -and $v.'$wbEncrypted' -eq 1)
}
$atEncrypted = Is-Encrypted $atRaw
$rtEncrypted = Is-Encrypted $rtRaw
$needDecrypt = $atEncrypted -or $rtEncrypted

# 4. Helper JS (structure only; prints one JSON line prefixed with WB_RESULT:)
$helperJs = @'
'use strict';
const crypto = require('crypto');
function fail(reason) { throw { reason: reason }; }
function decodeField(field) {
  if (!field || field.$wbEncrypted !== 1 || typeof field.envelope !== 'string') fail('FORMAT');
  let env;
  try { env = JSON.parse(Buffer.from(field.envelope, 'base64').toString('utf8')); }
  catch (e) { fail('FORMAT'); }
  if (!env || env.suite !== 1) fail('SUITE');
  if (typeof env.keyId !== 'string' || !/^[0-9a-f]{16}$/.test(env.keyId)) fail('FORMAT');
  return env;
}
function nativeStorage() {
  try {
    const s = process._linkedBinding('electron_browser_workbuddy_storage');
    if (!s || typeof s.loggerGet !== 'function') fail('RUNTIME');
    return s;
  } catch (e) { fail('RUNTIME'); }
}
let payload;
try { payload = JSON.parse(nativeStorage().loggerGet()); }
catch (e) { fail('RUNTIME'); }
if (!payload || payload.version !== 1 || typeof payload.atRestSecretKey !== 'string') fail('RUNTIME');
const rawSecret = Buffer.from(payload.atRestSecretKey, 'base64');
if (rawSecret.length !== 32 || rawSecret.toString('base64') !== payload.atRestSecretKey) fail('RUNTIME');
const key = crypto.createHash('sha256').update(payload.atRestSecretKey, 'utf8').digest();
function lp(s) {
  const b = Buffer.from(s, 'utf8');
  const n = Buffer.alloc(4); n.writeUInt32BE(b.length);
  return Buffer.concat([n, b]);
}
function open(env) {
  const derived = crypto.createHash('sha256').update(key).digest('hex').slice(0, 16);
  if (derived !== env.keyId) fail('KEYID');
  const aad = Buffer.concat([
    Buffer.from('WB-AAD\0', 'ascii'), Buffer.from([1]),
    lp('WBEV1'), lp('sym-v1'), Buffer.from([0, 0, 0, 1]),
    lp(env.keyId), Buffer.from([2, 0, 0])
  ]);
  try {
    const d = crypto.createDecipheriv('aes-256-gcm', key, Buffer.from(env.nonce, 'base64'), { authTagLength: 16 });
    d.setAAD(aad);
    d.setAuthTag(Buffer.from(env.authTag, 'base64'));
    const plain = Buffer.concat([d.update(Buffer.from(env.ciphertext, 'base64')), d.final()]);
    const token = plain.toString('utf8');
    if (!/^[A-Za-z0-9._~+/-]+=*$/.test(token)) fail('PLAIN');
    return token;
  } catch (e) { fail('DECRYPT'); }
}
process.stdin.setEncoding('utf8');
let input = '';
process.stdin.on('data', s => input += s);
process.stdin.on('end', () => {
  try {
    const req = JSON.parse(input);
    const out = { ok: true };
    if (req.at) out.at = open(decodeField(req.at));
    if (req.rt) out.rt = open(decodeField(req.rt));
    process.stdout.write('\nWB_RESULT:' + JSON.stringify(out) + '\n');
  } catch (e) {
    process.stdout.write('\nWB_RESULT:' + JSON.stringify({ ok: false, reason: (e && e.reason) || 'ERROR' }) + '\n');
  }
  process.exit(0);
});
'@

# 5. Locate the real Electron app
function Find-AppExe([string]$override) {
    if ($override) {
        $p = [IO.Path]::GetFullPath($override)
        if (Test-Path -LiteralPath $p -PathType Leaf) { return ,@($p) }
    }
    $launcher = Join-Path $env:LOCALAPPDATA "Programs\WorkBuddy\WorkBuddy.exe"
    $roots = @()
    if (Test-Path -LiteralPath $launcher -PathType Leaf) { $roots += (Split-Path -Path $launcher -Parent) }

    $candidates = @()
    foreach ($root in $roots) {
        $versionsDir = Join-Path $root "versions"
        $version = $null
        $record = Join-Path $root "activation.record"
        if (Test-Path -LiteralPath $record) {
            $lines = @(Get-Content -LiteralPath $record -ErrorAction SilentlyContinue)
            if ($lines.Count -ge 4 -and $lines[0] -eq "WB-ACTIVATION-1" -and $lines[3] -match '^\d+(\.\d+){1,3}$') {
                $version = $lines[3]
            }
        }
        if ($version -and (Test-Path -LiteralPath (Join-Path $versionsDir $version) -PathType Container)) {
            $candidates += (Join-Path (Join-Path $versionsDir $version) "WorkBuddy-app.exe")
        }
        if (Test-Path -LiteralPath $versionsDir -PathType Container) {
            $dirs = @(Get-ChildItem -LiteralPath $versionsDir -Directory -ErrorAction SilentlyContinue |
                      Where-Object { $_.Name -match '^\d+(\.\d+){1,3}$' } |
                      Sort-Object { [version]$_.Name } -Descending)
            foreach ($d in $dirs) {
                $candidates += (Join-Path $d.FullName "WorkBuddy-app.exe")
            }
        }
    }
    $candidates += $launcher
    return @($candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -Unique)
}

$atValue = if ($atEncrypted) { $null } else { [string]$atRaw }
$rtValue = if ($rtEncrypted) { $null } else { [string]$rtRaw }

if ($needDecrypt) {
    Write-Host "Encrypted fields detected. Locating WorkBuddy Electron app..." -ForegroundColor DarkGray
    $appExes = @(Find-AppExe $WorkbuddyExe)
    if ($appExes.Count -eq 0) {
        Fail "WorkBuddy Electron app not found. Use -WorkbuddyExe to specify its path."
    }

    $payload = @{ version = 1; operation = 'decrypt' } | ConvertTo-Json -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($helperJs))
    $req = @{
        at = if ($atEncrypted) { $atRaw } else { $null }
        rt = if ($rtEncrypted) { $rtRaw } else { $null }
    } | ConvertTo-Json -Depth 10 -Compress

    $done = $false
    $lastReason = ""
    foreach ($exe in $appExes) {
        Write-Host "  Trying: $exe" -ForegroundColor DarkGray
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
            # Drop inherited Electron/Node/WorkBuddy variables. Leftovers here can
            # make the child attach to the running instance or crash at startup.
            foreach ($k in @($info.EnvironmentVariables.Keys)) {
                if ($k -imatch '^(NODE_|ELECTRON_|WORKBUDDY_)') {
                    $info.EnvironmentVariables.Remove($k)
                }
            }
            $info.EnvironmentVariables["ELECTRON_RUN_AS_NODE"] = "1"
            $process.StartInfo = $info
            [void]$process.Start()
            $outTask = $process.StandardOutput.ReadToEndAsync()
            $errTask = $process.StandardError.ReadToEndAsync()
            $process.StandardInput.Write($req)
            $process.StandardInput.Close()
            if (-not $process.WaitForExit(30000)) {
                $process.Kill()
                $lastReason = "TIMEOUT"
                continue
            }
            $out = $outTask.GetAwaiter().GetResult()
            [void]$errTask.GetAwaiter().GetResult()
            $result = $null
            foreach ($line in ($out -split "`r?`n")) {
                if ($line -match 'WB_RESULT:(.*)$') {
                    try { $result = $Matches[1] | ConvertFrom-Json } catch {}
                }
            }
            if ($result -and $result.ok) {
                if ($atEncrypted) { $atValue = [string]$result.at }
                if ($rtEncrypted) { $rtValue = [string]$result.rt }
                $done = $true
                break
            }
            if ($result -and $result.reason) { $lastReason = [string]$result.reason }
            else { $lastReason = "NO_RESULT" }
        } catch {
            $lastReason = "RUNTIME_ERROR"
        } finally {
            $process.Dispose()
        }
    }
    if (-not $done) {
        Fail "Decryption failed: $lastReason. Use -WorkbuddyExe to point at the correct client."
    }
}

# 6. Normalize and validate
foreach ($pair in @(@("AT", $atValue), @("RT", $rtValue))) {
    $name = $pair[0]
    $v = [string]$pair[1]
    $v = $v.Trim()
    for ($i = 0; $i -lt 2; $i++) {
        try {
            $decoded = ConvertFrom-Json -InputObject $v -ErrorAction Stop
            if ($decoded -isnot [string]) { break }
            $v = $decoded.Trim()
        } catch { break }
    }
    if (-not $v -or $v -cnotmatch '^[A-Za-z0-9._~+/-]+=*$') {
        Fail "$name is empty or malformed."
    }
    if ($name -eq "AT") { $atValue = $v } else { $rtValue = $v }
}

# 7. Output
$text = "{0}:{1}:{2}" -f $Phone, $atValue, $rtValue
Write-Output $text

if ($OutFile) {
    try {
        [IO.File]::WriteAllText($OutFile, $text, (New-Object Text.UTF8Encoding($false)))
        Write-Host "Written to file: $OutFile" -ForegroundColor Green
    } catch {
        Write-Host "Failed to write file: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

try {
    Set-Clipboard -Value $text -ErrorAction Stop
    Write-Host "Copied to clipboard." -ForegroundColor Green
} catch {
    Write-Host "Clipboard unavailable. Copy the output above manually." -ForegroundColor Yellow
}
