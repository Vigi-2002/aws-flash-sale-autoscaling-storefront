<#
.SYNOPSIS
  Generates sustained request load against the storefront to trigger the
  `surprise-traffic` target tracking policy (ALB request count per target).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\load-test.ps1 -Endpoint storefront-alb-1234567890.ap-south-1.elb.amazonaws.com

.NOTES
  Pass the bare ALB DNS name (no http://, no trailing slash).
  Requests are sent sequentially from a single machine (1,200 by default).
  Scale-out is not instant: CloudWatch needs 3 consecutive high datapoints
  before the alarm fires.
#>
param(
    [Parameter(Mandatory = $true)][string]$Endpoint,
    [int]$Count = 1200
)

$Url = "http://$Endpoint"

1..$Count | ForEach-Object {
    $null = Invoke-WebRequest -Uri $Url -UseBasicParsing -DisableKeepAlive
}
