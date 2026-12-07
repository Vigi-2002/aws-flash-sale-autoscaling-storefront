<#
.SYNOPSIS
  Sends repeated requests to the storefront and shows which EC2 instance / AZ answered each one.

.EXAMPLE
  .\Test-Storefront.ps1 -Endpoint storefront-alb-1234567890.ap-south-1.elb.amazonaws.com

.NOTES
  Pass the bare ALB DNS name (no http://, no trailing slash).
  Used to prove: load balancing across AZs, availability during an instance
  failure, and fleet growth/shrink during scaling events.
#>
param(
    [Parameter(Mandatory = $true)][string]$Endpoint,
    [int]$Count = 12,
    [int]$DelayMs = 300
)

$Url = "http://$Endpoint"

$results = 1..$Count | ForEach-Object {
    $i = $_
    try {
        $content = (Invoke-WebRequest -Uri $Url -UseBasicParsing -DisableKeepAlive).Content
        $id = [regex]::Match($content, '"instanceId" : "([^"]+)"').Groups[1].Value
        $az = [regex]::Match($content, '"availabilityZone" : "([^"]+)"').Groups[1].Value
        [pscustomobject]@{ Request = $i; InstanceId = $id; AZ = $az; Status = 'OK' }
    }
    catch {
        [pscustomobject]@{ Request = $i; InstanceId = '-'; AZ = '-'; Status = $_.Exception.Message }
    }
    Start-Sleep -Milliseconds $DelayMs
}

$results | Format-Table -AutoSize

Write-Host "Responses per instance:"
$results | Group-Object InstanceId | Select-Object @{n = 'InstanceId'; e = { $_.Name } }, Count | Format-Table -AutoSize
