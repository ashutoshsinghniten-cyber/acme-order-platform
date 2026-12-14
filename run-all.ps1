<#
.SYNOPSIS
  Start customer-, order- and notification-service together: all three run, or none do.

.DESCRIPTION
  1. Checks first, before starting anything: MySQL is reachable and ports 8081-8083 are free.
  2. Builds each service (skip with -SkipBuild).
  3. Starts them one by one in dependency order (customer -> notification -> order) and waits
     for each /actuator/health to be UP. If any fails to start, the ones already started are stopped.
  4. Then keeps watching. If any service stops, or its health is not UP for
     -FailAfterChecks checks in a row, all three are stopped.

  Health includes the API contracts: if a service changes an endpoint or field that another
  one uses, the dependent service's health turns DOWN, so all three are stopped and the
  exact contract problem is printed.
  Ctrl+C stops all three. Each service's output goes to logs\<service>.log.

  The service folders are looked up next to this script, or one folder up
  (C:\React-Project\customer-service etc.). Each service runs from its own folder,
  so its local config\application.yml (DB password) is picked up.

.EXAMPLE
  .\run-all.ps1
  .\run-all.ps1 -SkipBuild
#>
param(
    [switch]$SkipBuild,
    [int]$StartTimeoutSec = 180,
    [int]$CheckEverySec = 5,
    [int]$FailAfterChecks = 3
)
$ErrorActionPreference = 'Stop'

$services = @(
    # dependency order: order-service calls both others, notification-service calls customer-service
    @{ Name = 'customer-service';     Port = 8081 },
    @{ Name = 'notification-service'; Port = 8083 },
    @{ Name = 'order-service';        Port = 8082 }
)
$dbHost = if ($env:DB_HOST) { $env:DB_HOST } else { 'localhost' }
$dbPort = if ($env:DB_PORT) { [int]$env:DB_PORT } else { 3306 }
$logDir = Join-Path $PSScriptRoot 'logs'
$started = New-Object System.Collections.Generic.List[object]

function Write-Step($msg) { Write-Host "==> $msg" -ForegroundColor Cyan }
function Write-Fail($msg) { Write-Host "XX  $msg" -ForegroundColor Red }

# Body of an HTTP error response. Windows PowerShell 5.1 often leaves ErrorDetails empty
# (e.g. for a 503 from /actuator/health), so fall back to reading the response stream.
function Read-ErrorBody($err) {
    if ($err.ErrorDetails -and $err.ErrorDetails.Message) { return $err.ErrorDetails.Message }
    $response = $err.Exception.Response
    if ($response) {
        try {
            $reader = New-Object System.IO.StreamReader($response.GetResponseStream())
            return $reader.ReadToEnd()
        } catch { }
    }
    return $null
}

function Test-TcpPort($hostName, $port) {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $async = $client.BeginConnect($hostName, $port, $null, $null)
        if (-not $async.AsyncWaitHandle.WaitOne(2000)) { return $false }
        $client.EndConnect($async)
        return $true
    } catch { return $false } finally { $client.Close() }
}

function Get-HealthStatus($port) {
    try {
        return (Invoke-RestMethod -Uri "http://localhost:$port/actuator/health" -TimeoutSec 3).status
    } catch {
        if ($_.Exception.Response) { return 'DOWN' }
        return 'NO RESPONSE'
    }
}

# Why a service is DOWN: each failing health component, with contract problems if any.
function Show-HealthProblems($port) {
    $body = $null
    try {
        $body = Invoke-RestMethod -Uri "http://localhost:$port/actuator/health" -TimeoutSec 5
    } catch {
        $text = Read-ErrorBody $_
        if ($text) { try { $body = $text | ConvertFrom-Json } catch { } }
    }
    if (-not $body -or -not $body.components) { return }
    foreach ($c in $body.components.PSObject.Properties) {
        if ($c.Value.status -ne 'UP') {
            Write-Fail "health '$($c.Name)' is $($c.Value.status)"
            foreach ($p in @($c.Value.details.problems)) { if ($p) { Write-Fail "    - $p" } }
        }
    }
}

function Show-LogTail($svc) {
    foreach ($f in @($svc.OutLog, $svc.ErrLog)) {
        if ($f -and (Test-Path $f)) {
            $tail = Get-Content $f -Tail 25
            if ($tail) {
                Write-Host "----- last lines of $f -----" -ForegroundColor Yellow
                $tail | ForEach-Object { Write-Host "    $_" }
            }
        }
    }
}

function Stop-AllServices {
    foreach ($svc in $started) {
        if (-not $svc.Process.HasExited) {
            Write-Host "    stopping $($svc.Name) (PID $($svc.Process.Id))"
            Stop-Process -Id $svc.Process.Id -Force -ErrorAction SilentlyContinue
        }
    }
    $started.Clear()
}

function Exit-WithFailure($svc, $reason) {
    Write-Fail "$($svc.Name): $reason"
    if (-not $svc.Process.HasExited) { Show-HealthProblems $svc.Port }
    Show-LogTail $svc
    Write-Fail 'Stopping all services so none run alone.'
    Stop-AllServices
    exit 1
}

# ---------- locate folders, java and maven ----------
foreach ($svc in $services) {
    $candidates = @((Join-Path $PSScriptRoot $svc.Name), (Join-Path (Split-Path $PSScriptRoot -Parent) $svc.Name))
    $svc.Dir = $candidates | Where-Object { Test-Path (Join-Path $_ 'pom.xml') } | Select-Object -First 1
    if (-not $svc.Dir) { Write-Fail "Cannot find the $($svc.Name) folder (looked in: $($candidates -join ', '))"; exit 1 }
}

if (-not $env:JAVA_HOME) {
    $javaCmd = Get-Command java -ErrorAction SilentlyContinue
    if (-not $javaCmd) { Write-Fail 'Java not found: set JAVA_HOME to a JDK 21.'; exit 1 }
    $env:JAVA_HOME = Split-Path (Split-Path $javaCmd.Source -Parent) -Parent
}
$java = Join-Path $env:JAVA_HOME 'bin\java.exe'
Write-Step "Using Java from $env:JAVA_HOME"

# ---------- pre-checks: start nothing if these fail ----------
Write-Step "Checking MySQL at $($dbHost):$dbPort"
if (-not (Test-TcpPort $dbHost $dbPort)) { Write-Fail "MySQL is not reachable at $($dbHost):$dbPort. Start MySQL first. Nothing was started."; exit 1 }

Write-Step 'Checking ports 8081-8083 are free'
$busy = $false
foreach ($svc in $services) {
    if (Test-TcpPort 'localhost' $svc.Port) {
        $owner = Get-NetTCPConnection -LocalPort $svc.Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        Write-Fail "Port $($svc.Port) ($($svc.Name)) is already in use by PID $($owner.OwningProcess). Stop it first (e.g. the IntelliJ run)."
        $busy = $true
    }
}
if ($busy) { Write-Fail 'Nothing was started.'; exit 1 }

# ---------- build ----------
if (-not $SkipBuild) {
    $mvn = Get-Command mvn.cmd, mvn -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
    if (-not $mvn) {
        $mvn = Get-ChildItem (Join-Path $HOME '.m2\wrapper\dists') -Recurse -Filter mvn.cmd -ErrorAction SilentlyContinue |
               Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if (-not $mvn) { Write-Fail 'Maven not found. Build the jars in IntelliJ (Maven > package) and run with -SkipBuild.'; exit 1 }
    foreach ($svc in $services) {
        Write-Step "Building $($svc.Name)"
        Push-Location $svc.Dir
        try {
            & $mvn -q -B -DskipTests package
            if ($LASTEXITCODE -ne 0) { Write-Fail "Build of $($svc.Name) failed. Nothing was started."; exit 1 }
        } finally { Pop-Location }
    }
}

foreach ($svc in $services) {
    $jar = Get-ChildItem (Join-Path $svc.Dir 'target') -Filter *.jar -ErrorAction SilentlyContinue |
           Where-Object { $_.Name -notlike '*.original' } | Select-Object -First 1
    if (-not $jar) { Write-Fail "No jar in $($svc.Dir)\target. Run without -SkipBuild. Nothing was started."; exit 1 }
    $svc.Jar = $jar.FullName
}

# ---------- start, one by one ----------
New-Item -ItemType Directory -Force $logDir | Out-Null
try {
    foreach ($svc in $services) {
        Write-Step "Starting $($svc.Name) on port $($svc.Port)"
        $svc.OutLog = Join-Path $logDir "$($svc.Name).log"
        $svc.ErrLog = Join-Path $logDir "$($svc.Name).err.log"
        $svc.Process = Start-Process -FilePath $java -ArgumentList '-jar', "`"$($svc.Jar)`"" `
            -WorkingDirectory $svc.Dir -RedirectStandardOutput $svc.OutLog -RedirectStandardError $svc.ErrLog `
            -NoNewWindow -PassThru
        $null = $svc.Process.Handle   # keep a handle so ExitCode is available later
        $started.Add($svc)

        $deadline = (Get-Date).AddSeconds($StartTimeoutSec)
        $downCount = 0
        while ($true) {
            if ($svc.Process.HasExited) { Exit-WithFailure $svc "failed to start (exit code $($svc.Process.ExitCode))" }
            $status = Get-HealthStatus $svc.Port
            if ($status -eq 'UP') { break }
            # Running but reporting DOWN: the services it needs are already up, so this is a real problem
            if ($status -eq 'DOWN') { $downCount++ } else { $downCount = 0 }
            if ($downCount -ge 3) { Exit-WithFailure $svc 'started but its health is DOWN' }
            if ((Get-Date) -gt $deadline) { Exit-WithFailure $svc "not UP after $StartTimeoutSec seconds" }
            Start-Sleep -Seconds 2
        }
        Write-Host "    $($svc.Name) is UP" -ForegroundColor Green
    }

    Write-Host ''
    Write-Host 'All 3 services are UP:' -ForegroundColor Green
    foreach ($svc in $services) { Write-Host "    $($svc.Name)  http://localhost:$($svc.Port)/actuator/health  (PID $($svc.Process.Id))" }
    Write-Host "Logs: $logDir"
    Write-Host 'Watching... if any service stops or turns unhealthy, all 3 are stopped. Press Ctrl+C to stop all.' -ForegroundColor Cyan

    # ---------- watch ----------
    foreach ($svc in $services) { $svc.BadChecks = 0 }
    while ($true) {
        Start-Sleep -Seconds $CheckEverySec
        foreach ($svc in $services) {
            if ($svc.Process.HasExited) { Exit-WithFailure $svc "stopped (exit code $($svc.Process.ExitCode))" }
            $status = Get-HealthStatus $svc.Port
            if ($status -eq 'UP') {
                $svc.BadChecks = 0
            } else {
                $svc.BadChecks++
                Write-Host "    $($svc.Name) health: $status ($($svc.BadChecks)/$FailAfterChecks)" -ForegroundColor Yellow
                if ($svc.BadChecks -ge $FailAfterChecks) { Exit-WithFailure $svc "health $status for $FailAfterChecks checks in a row" }
            }
        }
    }
} finally {
    # Runs on Ctrl+C and on any unexpected error, so no service is left running alone.
    if ($started.Count -gt 0) {
        Write-Step 'Stopping all services'
        Stop-AllServices
    }
}
