param(
    [string]$ControlPlaneUrl = "http://127.0.0.1:8080",
    [string]$Region = "",
    [int]$MaxUses = 1,
    [int]$ExpiresInMinutes = 60
)

$payload = @{
    region             = $Region
    max_uses           = $MaxUses
    expires_in_minutes = $ExpiresInMinutes
} | ConvertTo-Json

$resp = Invoke-RestMethod -Method Post -Uri "$ControlPlaneUrl/api/v1/nodes/invites" -ContentType "application/json" -Body $payload
Write-Host "Invite URL (expires $($resp.expires_at), max_uses=$($resp.max_uses)):" -ForegroundColor Green
Write-Output $resp.invite_url
