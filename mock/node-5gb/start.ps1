param(
    [Parameter(Mandatory = $true)]
    [string]$InviteUrl
)

$serverDir = Resolve-Path "$PSScriptRoot\..\..\server"
$dataDir = Join-Path $PSScriptRoot "data"

Push-Location $serverDir
try {
    go run ./cmd/storage-agent `
        -id "mock-node-5gb" `
        -addr ":9094" `
        -region "cn-north" `
        -role "STORAGE_ONLY" `
        -disk-type "SSD" `
        -max-gb 5 `
        -bw-mbps 800 `
        -data-dir $dataDir `
        -invite $InviteUrl
} finally {
    Pop-Location
}
