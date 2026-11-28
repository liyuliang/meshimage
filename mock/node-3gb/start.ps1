param(
    [Parameter(Mandatory = $true)]
    [string]$InviteUrl
)

$serverDir = Resolve-Path "$PSScriptRoot\..\..\server"
$dataDir = Join-Path $PSScriptRoot "data"

Push-Location $serverDir
try {
    go run ./cmd/storage-agent `
        -id "mock-node-3gb" `
        -addr ":9092" `
        -region "cn-south" `
        -role "STORAGE_ONLY" `
        -disk-type "SSD" `
        -max-gb 3 `
        -bw-mbps 500 `
        -data-dir $dataDir `
        -invite $InviteUrl
} finally {
    Pop-Location
}
