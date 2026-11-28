param(
    [Parameter(Mandatory = $true)]
    [string]$InviteUrl
)

$serverDir = Resolve-Path "$PSScriptRoot\..\..\server"
$dataDir = Join-Path $PSScriptRoot "data"

Push-Location $serverDir
try {
    go run ./cmd/storage-agent `
        -id "mock-node-4gb" `
        -addr ":9093" `
        -region "cn-west" `
        -role "HYBRID" `
        -disk-type "NVME" `
        -max-gb 4 `
        -bw-mbps 1000 `
        -data-dir $dataDir `
        -invite $InviteUrl
} finally {
    Pop-Location
}
