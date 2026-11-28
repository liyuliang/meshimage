param(
    [Parameter(Mandatory = $true)]
    [string]$InviteUrl
)

$serverDir = Resolve-Path "$PSScriptRoot\..\..\server"
$dataDir = Join-Path $PSScriptRoot "data"

Push-Location $serverDir
try {
    go run ./cmd/storage-agent `
        -id "mock-node-6gb" `
        -addr ":9095" `
        -region "ap-east" `
        -role "STORAGE_ONLY" `
        -disk-type "NVME" `
        -max-gb 6 `
        -bw-mbps 1000 `
        -data-dir $dataDir `
        -invite $InviteUrl
} finally {
    Pop-Location
}
