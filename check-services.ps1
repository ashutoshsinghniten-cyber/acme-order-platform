<#
.SYNOPSIS
  One-shot check that the ACME services are running correctly.

.DESCRIPTION
  Checks, in order:
    1. MySQL is reachable.
    2. Each service's /actuator/health is UP. This includes its database connection and its
       API contracts: if another service changed an endpoint or field this one uses, it is DOWN
       and the exact change is listed.
    3. The calls between services work:
         - notification-service -> customer-service  (notification history of a customer)
         - order-service        -> customer-service  (invoice of an order)
  Works no matter how the services were started (IntelliJ, run-all.ps1, mvn, docker).
  Exit code 0 = everything passed, 1 = something failed.

.EXAMPLE
  .\check-services.ps1
#>
$ErrorActionPreference = 'Stop'

$dbHost = if ($env:DB_HOST) { $env:DB_HOST } else { 'localhost' }
$dbPort = if ($env:DB_PORT) { [int]$env:DB_PORT } else { 3306 }

$services = @(
    @{ Name = 'customer-service';     Port = 8081 },
    @{ Name = 'order-service';        Port = 8082 },
    @{ Name = 'notification-service'; Port = 8083 }
)

$results = New-Object System.Collections.Generic.List[object]
function Add-Result($check, $status, $detail) {
    $results.Add([PSCustomObject]@{ Check = $check; Result = $status; Detail = $detail })
}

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

function Invoke-Get($url) {
    try {
        return @{ Ok = $true; Body = (Invoke-RestMethod -Uri $url -TimeoutSec 10) }
    } catch {
        $code = $null
        if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode }
        if ($code) { $msg = "HTTP $code" } else { $msg = 'no response (service not running?)' }
        $body = $null
        $text = Read-ErrorBody $_
        if ($text) { try { $body = $text | ConvertFrom-Json } catch { } }
        return @{ Ok = $false; Error = $msg; Body = $body }
    }
}

# 1. MySQL
if (Test-TcpPort $dbHost $dbPort) {
    Add-Result 'MySQL' 'PASS' "$($dbHost):$dbPort reachable"
} else {
    Add-Result 'MySQL' 'FAIL' "$($dbHost):$dbPort not reachable - start MySQL"
}

# 2. Health of each service
$up = @{}
foreach ($svc in $services) {
    $r = Invoke-Get "http://localhost:$($svc.Port)/actuator/health"
    if ($r.Ok -and $r.Body.status -eq 'UP') {
        $up[$svc.Name] = $true
        Add-Result "$($svc.Name) health" 'PASS' "UP on port $($svc.Port), db $($r.Body.components.db.status)"
    } elseif ($r.Body -and $r.Body.components) {
        # Running but DOWN: list each failing part (database, or a broken contract with another service)
        Add-Result "$($svc.Name) health" 'FAIL' "status $($r.Body.status) on port $($svc.Port)"
        foreach ($c in $r.Body.components.PSObject.Properties) {
            if ($c.Value.status -ne 'UP') {
                $problems = @($c.Value.details.problems | Where-Object { $_ })
                if ($problems.Count -eq 0) { $problems = @("status $($c.Value.status)") }
                foreach ($p in $problems) { Add-Result "  $($svc.Name): $($c.Name)" 'FAIL' $p }
            }
        }
    } else {
        Add-Result "$($svc.Name) health" 'FAIL' "port $($svc.Port): $($r.Error)"
    }
}

# 3. Calls between services
if ($up['customer-service'] -and $up['notification-service']) {
    $customers = Invoke-Get 'http://localhost:8081/api/v1/customers'
    if (-not $customers.Ok) {
        Add-Result 'notification -> customer' 'FAIL' "GET customers: $($customers.Error)"
    } elseif (@($customers.Body).Count -eq 0) {
        Add-Result 'notification -> customer' 'SKIP' 'no customers yet - create one first'
    } else {
        $cid = @($customers.Body)[0].id
        $r = Invoke-Get "http://localhost:8083/api/v1/notifications/customer/$cid"
        if ($r.Ok -and $r.Body.currentEmail) {
            Add-Result 'notification -> customer' 'PASS' "customer $cid email $($r.Body.currentEmail)"
        } elseif ($r.Ok) {
            Add-Result 'notification -> customer' 'FAIL' "customer $cid returned an empty email"
        } else {
            Add-Result 'notification -> customer' 'FAIL' "customer $($cid): $($r.Error)"
        }
    }
} else {
    Add-Result 'notification -> customer' 'SKIP' 'a service it needs is not UP'
}

if ($up['customer-service'] -and $up['order-service']) {
    $orders = Invoke-Get 'http://localhost:8082/api/v1/orders'
    if (-not $orders.Ok) {
        Add-Result 'order -> customer' 'FAIL' "GET orders: $($orders.Error)"
    } elseif (@($orders.Body).Count -eq 0) {
        Add-Result 'order -> customer' 'SKIP' 'no orders yet - create one first'
    } else {
        $oid = @($orders.Body)[-1].id
        $r = Invoke-Get "http://localhost:8082/api/v1/orders/$oid/invoice"
        if ($r.Ok -and $r.Body.billedToEmail) {
            Add-Result 'order -> customer' 'PASS' "invoice of order $oid billed to $($r.Body.billedToEmail)"
        } elseif ($r.Ok) {
            Add-Result 'order -> customer' 'FAIL' "invoice of order $oid has an empty email"
        } else {
            Add-Result 'order -> customer' 'FAIL' "invoice of order $($oid): $($r.Error)"
        }
    }
} else {
    Add-Result 'order -> customer' 'SKIP' 'a service it needs is not UP'
}

$results | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

$failed = @($results | Where-Object { $_.Result -eq 'FAIL' }).Count
if ($failed -gt 0) {
    Write-Host "$failed check(s) FAILED" -ForegroundColor Red
    exit 1
}
Write-Host 'All checks passed' -ForegroundColor Green
exit 0
