param(
    [Parameter(Mandatory = $true)]
    [string]$InviteUrl
)

$serverDir = Resolve-Path "$PSScriptRoot\..\..\server"
$dataDir = Join-Path $PSScriptRoot "data"

Push-Location $serverDir
try {
    go run ./cmd/storage-agent `
        -id "mock-node-2gb" `
        -addr ":9091" `
        -region "cn-east" `
        -role "STORAGE_ONLY" `
        -disk-type "HDD" `
        -max-gb 2 `
        -bw-mbps 200 `
        -data-dir $dataDir `
        -invite $InviteUrl
} finally {
    Pop-Location
}
