# Xuat DU LIEU (khong xuat cau truc bang) tu Supabase ra file, de nap vao RDS cua ban AWS.
# CHU DU AN tu chay script nay; chuoi ket noi chi go vao day, khong luu, khong in ra.
# Chi doc Supabase (pg_dump + 1 cau SELECT), khong ghi gi len Supabase.
#
# Bo qua: bang lich su migration (RDS da co) va identity."CloudDataProtectionKeys"
# (khoa cookie nhan vien cua Vercel, ma hoa bang chung chi Vercel; AWS dung khoa rieng).
$ErrorActionPreference = 'Stop'
$outDir = Join-Path $env:USERPROFILE 'Documents\AWS'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

Write-Host 'Dan chuoi ket noi Supabase (Session pooler, tai khoan postgres), dang:'
Write-Host '  postgresql://postgres.<ref>:<mat-khau>@aws-0-<vung>.pooler.supabase.com:5432/postgres'
$uri = Read-Host -Prompt 'Chuoi ket noi' -MaskInput
if ($uri -notmatch '^postgres(ql)?://') { throw 'Chuoi ket noi phai bat dau bang postgresql://' }

# Lenh chay trong container (viet ra file de khoi lo dau nhay khi qua docker.exe).
$sh = @'
set -eu
pg_dump "$PGURI" --data-only --no-owner --no-privileges -Fc -f /out/supabase-data.dump \
  -n catalog -n orders -n customers -n identity -n billing \
  --exclude-table-data='*."__EFMigrationsHistory"' \
  --exclude-table-data='identity."CloudDataProtectionKeys"'
psql "$PGURI" -At -F ' ' > /out/supabase-migrations.txt <<'SQL'
select 'catalog', "MigrationId" from catalog."__EFMigrationsHistory"
union all select 'orders', "MigrationId" from orders."__EFMigrationsHistory"
union all select 'customers', "MigrationId" from customers."__EFMigrationsHistory"
union all select 'identity', "MigrationId" from identity."__EFMigrationsHistory"
union all select 'billing', "MigrationId" from billing."__EFMigrationsHistory"
order by 1, 2;
SQL
'@
$shFile = Join-Path $outDir '_export.sh'
[IO.File]::WriteAllText($shFile, $sh.Replace("`r`n", "`n"))

$env:PGURI = $uri
try {
    docker run --rm -e PGURI -v "${outDir}:/out" public.ecr.aws/docker/library/postgres:17-alpine sh /out/_export.sh
    if ($LASTEXITCODE -ne 0) { throw "Xuat du lieu loi (exit $LASTEXITCODE)" }
}
finally {
    Remove-Item Env:PGURI -ErrorAction SilentlyContinue
    Remove-Item $shFile -ErrorAction SilentlyContinue
}

$f = Get-Item (Join-Path $outDir 'supabase-data.dump')
Write-Host ("XONG: {0} ({1:N0} KB) va supabase-migrations.txt trong {2}" -f $f.Name, ($f.Length / 1KB), $outDir)
