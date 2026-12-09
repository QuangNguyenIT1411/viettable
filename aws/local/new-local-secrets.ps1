# Creates throwaway secrets for the LOCAL multi-instance rehearsal (docker-compose.yml).
# Nothing here is used on AWS: AWS gets its own values in Secrets Manager.
# Output: aws/local/.env (compose variables) and aws/local/.secrets/ (TLS cert, staff passwords).
[CmdletBinding()]
param([switch]$Force)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$envFile = Join-Path $root '.env'
$secretDir = Join-Path $root '.secrets'
if ((Test-Path $envFile) -and -not $Force) { Write-Output 'Secrets already exist (use -Force to recreate).'; return }
[void](New-Item -ItemType Directory -Force -Path $secretDir)

function New-Token([int]$bytes) {
    [Convert]::ToBase64String([Security.Cryptography.RandomNumberGenerator]::GetBytes($bytes)).TrimEnd('=').Replace('+', 'A').Replace('/', 'B')
}

# DataProtection certificate (RSA, private key) for staff cookies, base64 PFX without password.
$rsa = [Security.Cryptography.RSA]::Create(2048)
$req = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=VietTable local DataProtection', $rsa,
    [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
$dp = $req.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddYears(2))
$dpBase64 = [Convert]::ToBase64String($dp.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pfx))

# TLS certificate for nginx (https://localhost:8443): the staff Origin policy requires HTTPS.
$tlsKey = [Security.Cryptography.RSA]::Create(2048)
$tlsReq = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=localhost', $tlsKey,
    [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
$san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
$san.AddDnsName('localhost'); $tlsReq.CertificateExtensions.Add($san.Build())
$tls = $tlsReq.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(60))
Set-Content -NoNewline -Path (Join-Path $secretDir 'tls.crt') -Value $tls.ExportCertificatePem()
Set-Content -NoNewline -Path (Join-Path $secretDir 'tls.key') -Value $tlsKey.ExportPkcs8PrivateKeyPem()

$pg = New-Token 24
$values = [ordered]@{
    POSTGRES_PASSWORD = $pg
    MOBILE_JWT_SIGNING_KEY = New-Token 48
    DATAPROTECTION_CERT = $dpBase64
}
Set-Content -Path $envFile -Value (($values.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`n")

# Staff accounts for branch 1 (password hash format = Identity PasswordHashing: pbkdf2$iter$salt$hash).
function New-PasswordHash([string]$password) {
    $salt = [Security.Cryptography.RandomNumberGenerator]::GetBytes(16)
    $hash = [Security.Cryptography.Rfc2898DeriveBytes]::Pbkdf2($password, $salt, 100000, [Security.Cryptography.HashAlgorithmName]::SHA256, 32)
    'pbkdf2$100000$' + [Convert]::ToBase64String($salt) + '$' + [Convert]::ToBase64String($hash)
}
$staff = @(
    @{ User = 'aws_admin'; Name = 'Quan tri AWS'; Role = 'ADMIN' },
    @{ User = 'aws_chef'; Name = 'Bep AWS'; Role = 'CHEF' },
    @{ User = 'aws_cashier'; Name = 'Thu ngan AWS'; Role = 'CASHIER' })
$sql = @()
$lines = @()
foreach ($s in $staff) {
    $password = 'Vt-' + (New-Token 12)
    $lines += "$($s.User) $password"
    $sql += "INSERT INTO identity.""Employees"" (""Name"",""Username"",""Password"",""IsActive"",""BranchID"",""RoleID"") " +
        "SELECT '$($s.Name)','$($s.User)','$(New-PasswordHash $password)',true,1,""RoleID"" FROM identity.""EmployeeRoles"" WHERE ""RoleCode""='$($s.Role)' " +
        "ON CONFLICT (""Username"") DO NOTHING;"
}
Set-Content -Path (Join-Path $secretDir 'staff-passwords.txt') -Value ($lines -join "`n")
Set-Content -Path (Join-Path $secretDir 'staff.sql') -Value ($sql -join "`n")
Write-Output "Created $envFile and $secretDir (values not printed)."
