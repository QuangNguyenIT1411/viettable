# Runs verify-multi-instance.mjs inside the compose network after run-local.ps1.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$backend = Resolve-Path (Join-Path $PSScriptRoot '..\..\SelfRestaurant-master')
$q = 'select "QRCode" from catalog."DiningTables" where "BranchID"=1 order by "TableID" limit 1'
$qr = (docker compose exec -T postgres psql -U viettable -d viettable -tAc $q).Trim()
$dish = (docker compose exec -T postgres psql -U viettable -d viettable -tAc 'select "DishID" from catalog."Dishes" order by 1 limit 1').Trim()
docker run --rm --network viettable-awslocal_default `
    -e TABLE_QR=$qr -e DISH_ID=$dish `
    -v "${PSScriptRoot}:/t/app:ro" `
    -v "$backend\src\Frontend\selfrestaurant-cashier-web\node_modules:/t/node_modules:ro" `
    -v "${PSScriptRoot}\.secrets:/secrets:ro" `
    -v "$backend\src\Gateway\SelfRestaurant.Gateway.Api\wwwroot\images:/images:ro" `
    -w /t/app node:24-bookworm-slim node verify-multi-instance.mjs
$code = $LASTEXITCODE
# Where did the admin upload go? (object key = dishes/<name>-<guid>.jpg in the shared bucket)
$image = (docker compose exec -T postgres psql -U viettable -d viettable -tAc 'select "Image" from catalog."Dishes" order by "DishID" desc limit 1').Trim()
Write-Output "Newest dish image URL: $image"
$status = 0
if ($image -like 'https://media.viettable.invalid/dishes/*') {
    $key = ([Uri]$image).AbsolutePath.TrimStart('/')
    $status = (Invoke-WebRequest -Method Head -Uri "http://127.0.0.1:9090/viettable-media/$key" -SkipHttpErrorCheck).StatusCode
}
Write-Output ("{0}  Uploaded image stored in shared S3 bucket (HTTP {1})" -f ($(if ($status -eq 200) { 'PASS' } else { 'FAIL' }), $status))
if ($status -ne 200) { $code = 1 }
exit $code
