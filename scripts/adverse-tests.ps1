<#
  Adverse tests - Project 14 Library Overdue Notification System (Week 14, SA8 / IA5)

  What it does: attacks the running API the way a hostile or careless client would,
  and checks that the API refuses safely (right status code, no internal details).
  It uses only the fictional demo accounts. It changes no loan data.

  Run from anywhere:
      powershell -ExecutionPolicy Bypass -File .\scripts\adverse-tests.ps1

  Needs running: MySQL, Apache (port 8443) and "php artisan serve".
  Results are also saved to evidence\sa8\22-adverse-test-results.txt
#>
param(
    [string]$BaseUrl = 'https://localhost:8443/api/v1',
    [string]$AllowedOrigin = 'https://localhost:5000',
    [string]$DemoPassword = 'DemoPass#2026',
    [string]$OutFile = 'evidence\sa8\22-adverse-test-results.txt'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$work = Join-Path $env:TEMP 'p14-adverse'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$script:results = @()

# ---------- helpers ----------

function Invoke-Api {
    param(
        [string]$Method,
        [string]$Path,
        [string]$Token = '',
        [string]$Body = '',
        [string[]]$Extra = @()
    )
    $bodyFile = Join-Path $work 'body.json'
    $outFile  = Join-Path $work 'out.txt'
    $hdrFile  = Join-Path $work 'hdr.txt'
    Remove-Item $outFile, $hdrFile -ErrorAction SilentlyContinue

    $curlArgs = @('-s', '--ssl-no-revoke', '-m', '30', '-X', $Method, ($BaseUrl + $Path),
                  '-o', $outFile, '-D', $hdrFile, '-w', '%{http_code}', '-H', 'Accept: application/json')
    if ($Token) { $curlArgs += @('-H', ('Authorization: Bearer ' + $Token)) }
    foreach ($h in $Extra) { $curlArgs += @('-H', $h) }
    if ($Body) {
        [System.IO.File]::WriteAllText($bodyFile, $Body, (New-Object System.Text.UTF8Encoding($false)))
        $curlArgs += @('-H', 'Content-Type: application/json', '--data-binary', ('@' + $bodyFile))
    }
    elseif ($Method -eq 'POST') {
        $curlArgs += @('-H', 'Content-Length: 0')
    }

    $code = & curl.exe @curlArgs
    $status = 0
    [void][int]::TryParse((($code | Out-String).Trim()), [ref]$status)

    $text = ''
    if (Test-Path $outFile) { $raw = Get-Content $outFile -Raw; if ($raw) { $text = $raw } }
    $hdrs = ''
    if (Test-Path $hdrFile) { $raw = Get-Content $hdrFile -Raw; if ($raw) { $hdrs = $raw } }

    [pscustomobject]@{ Status = $status; Body = $text; Headers = $hdrs }
}

function Get-Login([string]$email, [string]$pw) {
    Invoke-Api -Method POST -Path '/auth/login' -Body (@{ email = $email; password = $pw } | ConvertTo-Json -Compress)
}

function Get-TokenFrom($response) {
    try { return ($response.Body | ConvertFrom-Json).token } catch { return '' }
}

function Get-ErrCode($response) {
    try { return ($response.Body | ConvertFrom-Json).error.code } catch { return '' }
}

function Get-ErrMessage($response) {
    try { return ($response.Body | ConvertFrom-Json).error.message } catch { return '' }
}

function Get-HeaderValue([string]$headers, [string]$name) {
    $m = [regex]::Match($headers, ('(?im)^' + [regex]::Escape($name) + ':\s*(.*?)\s*$'))
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Check([string]$id, [string]$name, [string]$expected, [string]$actual, [bool]$pass) {
    $label = 'FAIL'
    $color = 'Red'
    if ($pass) { $label = 'PASS'; $color = 'Green' }
    $script:results += [pscustomobject]@{ Id = $id; Test = $name; Expected = $expected; Actual = $actual; Result = $label }
    Write-Host ('{0}  {1}  {2}   (expected {3}; got {4})' -f $label, $id, $name, $expected, $actual) -ForegroundColor $color
}

function No-Leak([string]$text) {
    return ($text -notmatch 'SQLSTATE|vendor[\\/]|Stack trace|#0 |\.php')
}

# ---------- set up demo sessions ----------

Write-Host ''
Write-Host ('Adverse tests against ' + $BaseUrl) -ForegroundColor Cyan
Write-Host ''

$lib = Get-Login 'librarian@example.test' $DemoPassword
if ($lib.Status -eq 429) {
    Write-Host 'Login is still rate limited from a previous run. Wait 60 seconds and run again.' -ForegroundColor Yellow
    exit 1
}
if ($lib.Status -ne 200) {
    Write-Host ('Cannot sign in as the librarian (HTTP ' + $lib.Status + '). Check that MySQL, Apache and php artisan serve are running.') -ForegroundColor Yellow
    exit 1
}
$libToken = Get-TokenFrom $lib

$sup = Get-Login 'supervisor@example.test' $DemoPassword
$supToken = Get-TokenFrom $sup

# Find two borrowers that own at least one loan.
$emailText = (& php artisan tinker --execute="echo App\Models\User::where('role','borrower')->orderBy('id')->pluck('email')->implode(',');") | Out-String
$emails = $emailText.Trim().Split(',')
$borrowers = @()
foreach ($e in $emails) {
    $e = $e.Trim()
    if (-not $e) { continue }
    $l = Get-Login $e $DemoPassword
    if ($l.Status -ne 200) { continue }
    $t = Get-TokenFrom $l
    $m = Invoke-Api -Method GET -Path '/me/loans' -Token $t
    $loans = @(($m.Body | ConvertFrom-Json).data)
    if ($loans.Count -gt 0) {
        $borrowers += [pscustomobject]@{ Email = $e; Token = $t; LoanId = $loans[0].id }
    }
    if ($borrowers.Count -ge 2) { break }
}
if ($borrowers.Count -lt 2) {
    Write-Host 'Could not find two borrowers with loans. The borrower tests will be skipped.' -ForegroundColor Yellow
}

# ---------- A. authentication ----------
Write-Host '--- A. Authentication ---' -ForegroundColor Cyan

$r = Invoke-Api -Method GET -Path '/auth/me'
$noTokenResponse = $r
Check 'A1' 'No token is refused' '401 UNAUTHENTICATED' ("$($r.Status) $(Get-ErrCode $r)") (($r.Status -eq 401) -and ((Get-ErrCode $r) -eq 'UNAUTHENTICATED'))

$r = Invoke-Api -Method GET -Path '/auth/me' -Token 'not-a-real-token'
Check 'A2' 'Garbage token is refused' '401' "$($r.Status)" ($r.Status -eq 401)

$last = $libToken.Substring($libToken.Length - 1)
$swap = 'a'
if ($last -eq 'a') { $swap = 'b' }
$tampered = $libToken.Substring(0, $libToken.Length - 1) + $swap
$r = Invoke-Api -Method GET -Path '/auth/me' -Token $tampered
Check 'A3' 'Tampered token is refused' '401' "$($r.Status)" ($r.Status -eq 401)

$lib2 = Get-Login 'librarian@example.test' $DemoPassword
$tok2 = Get-TokenFrom $lib2
$before = Invoke-Api -Method GET -Path '/auth/me' -Token $tok2
$out = Invoke-Api -Method POST -Path '/auth/logout' -Token $tok2
$after = Invoke-Api -Method GET -Path '/auth/me' -Token $tok2
Check 'A4' 'Logout revokes the token' '200 then 204 then 401' ("$($before.Status), $($out.Status), $($after.Status)") (($before.Status -eq 200) -and ($out.Status -eq 204) -and ($after.Status -eq 401))

$wrong = Get-Login 'librarian@example.test' 'definitely-wrong'
Check 'A5' 'Wrong password is refused' '401 INVALID_CREDENTIALS' ("$($wrong.Status) $(Get-ErrCode $wrong)") (($wrong.Status -eq 401) -and ((Get-ErrCode $wrong) -eq 'INVALID_CREDENTIALS'))

$nobody = Get-Login 'nobody-here@example.test' 'definitely-wrong'
$same = ((Get-ErrCode $nobody) -eq (Get-ErrCode $wrong)) -and ((Get-ErrMessage $nobody) -eq (Get-ErrMessage $wrong)) -and ($nobody.Status -eq $wrong.Status)
Check 'A6' 'Unknown email and wrong password look identical' 'same status, code, message' ("$($nobody.Status) / $($wrong.Status)") $same

$statuses = @()
$lastResp = $null
for ($i = 1; $i -le 6; $i++) {
    $lastResp = Get-Login 'lockout-test@example.test' 'wrong-password'
    $statuses += $lastResp.Status
}
$retryAfter = Get-HeaderValue $lastResp.Headers 'Retry-After'
$okLock = (@($statuses[0..4] | Where-Object { $_ -ne 401 }).Count -eq 0) -and ($statuses[5] -eq 429) -and ((Get-ErrCode $lastResp) -eq 'TOO_MANY_REQUESTS') -and ($null -ne $retryAfter)
Check 'A7' 'Brute force is rate limited (6th attempt)' '401 x5 then 429 + Retry-After' (($statuses -join ',') + " retry-after=$retryAfter") $okLock

# ---------- B. access control ----------
Write-Host '--- B. Access control ---' -ForegroundColor Cyan

if ($borrowers.Count -ge 1) {
    $a = $borrowers[0]
    $r = Invoke-Api -Method GET -Path '/loans' -Token $a.Token
    Check 'B1' 'Borrower cannot list all loans' '403 FORBIDDEN' ("$($r.Status) $(Get-ErrCode $r)") (($r.Status -eq 403) -and ((Get-ErrCode $r) -eq 'FORBIDDEN'))
    $r = Invoke-Api -Method GET -Path '/summary' -Token $a.Token
    Check 'B2' 'Borrower cannot read the supervisor summary' '403' "$($r.Status)" ($r.Status -eq 403)
}
$r = Invoke-Api -Method GET -Path '/summary' -Token $libToken
Check 'B3' 'Librarian cannot read the supervisor summary' '403' "$($r.Status)" ($r.Status -eq 403)
$r = Invoke-Api -Method GET -Path '/me/loans' -Token $libToken
Check 'B4' 'Librarian cannot use borrower-only endpoints' '403' "$($r.Status)" ($r.Status -eq 403)
if ($supToken) {
    $r = Invoke-Api -Method GET -Path '/summary' -Token $supToken
    Check 'B5' 'Supervisor CAN read the summary (control)' '200' "$($r.Status)" ($r.Status -eq 200)
}
if ($borrowers.Count -ge 2) {
    $a = $borrowers[0]
    $b = $borrowers[1]
    $r = Invoke-Api -Method POST -Path ('/loans/' + $b.LoanId + '/renewals') -Token $a.Token
    Check 'B6' "Borrower cannot renew another borrower's loan" '403 or 404' "$($r.Status)" (($r.Status -eq 403) -or ($r.Status -eq 404))
    $r = Invoke-Api -Method POST -Path ('/loans/' + $b.LoanId + '/disputes') -Token $a.Token -Body '{"reason":"This is not my loan, I want to dispute it."}'
    Check 'B7' "Borrower cannot dispute another borrower's loan" '403 or 404' "$($r.Status)" (($r.Status -eq 403) -or ($r.Status -eq 404))
}

# ---------- C. hostile input ----------
Write-Host '--- C. Hostile and malformed input ---' -ForegroundColor Cyan

$r = Get-Login "' OR '1'='1" 'x'
Check 'C1' 'SQL injection in the login email' '401 or 422, no SQL error' "$($r.Status)" ((($r.Status -eq 401) -or ($r.Status -eq 422)) -and (No-Leak $r.Body))

$inj = [uri]::EscapeDataString("' OR 1=1 --")
$r = Invoke-Api -Method GET -Path ('/loans?status=' + $inj) -Token $libToken
Check 'C2' 'SQL injection in a query parameter' '422, no SQL error' "$($r.Status)" (($r.Status -eq 422) -and (No-Leak $r.Body))

if ($borrowers.Count -ge 1) {
    $a = $borrowers[0]
    $big = '{"reason":"' + ('A' * 100000) + '"}'
    $r = Invoke-Api -Method POST -Path ('/loans/' + $a.LoanId + '/disputes') -Token $a.Token -Body $big
    Check 'C3' 'Oversized input (100,000 characters)' '422 or 413' "$($r.Status)" (($r.Status -eq 422) -or ($r.Status -eq 413))
    $r = Invoke-Api -Method POST -Path ('/loans/' + $a.LoanId + '/disputes') -Token $a.Token -Body '{"reason":"short"}'
    Check 'C4' 'Too-short input' '422 VALIDATION_FAILED' ("$($r.Status) $(Get-ErrCode $r)") (($r.Status -eq 422) -and ((Get-ErrCode $r) -eq 'VALIDATION_FAILED'))
}

$r = Invoke-Api -Method POST -Path '/auth/login' -Body '{bad json'
Check 'C5' 'Malformed JSON body' '400 or 422, no 500' "$($r.Status)" ((($r.Status -eq 400) -or ($r.Status -eq 422)) -and (No-Leak $r.Body))

$r = Invoke-Api -Method GET -Path '/loans/abc' -Token $libToken
Check 'C6' 'Non-numeric id' '404' "$($r.Status)" ($r.Status -eq 404)

$r = Invoke-Api -Method GET -Path '/loans/999999' -Token $libToken
Check 'C7' 'Unknown loan id' '404 NOT_FOUND' ("$($r.Status) $(Get-ErrCode $r)") (($r.Status -eq 404) -and ((Get-ErrCode $r) -eq 'NOT_FOUND'))

$r = Invoke-Api -Method DELETE -Path '/loans/1' -Token $libToken
Check 'C8' 'Unsupported method (DELETE)' '404 or 405' "$($r.Status)" (($r.Status -eq 404) -or ($r.Status -eq 405))

# ---------- D. information leakage ----------
Write-Host '--- D. Information leakage and headers ---' -ForegroundColor Cyan

$r = Invoke-Api -Method GET -Path '/no-such-route' -Token $libToken
Check 'D1' 'Error body shows no internals' 'no SQL, paths or stack trace' "$($r.Status)" ($r.Status -eq 404 -and (No-Leak $r.Body))

$h = $noTokenResponse.Headers
$serverHdr = Get-HeaderValue $h 'Server'
$hdrOk = ((Get-HeaderValue $h 'X-Content-Type-Options') -eq 'nosniff') -and
         ((Get-HeaderValue $h 'X-Frame-Options') -eq 'DENY') -and
         ($null -ne (Get-HeaderValue $h 'Referrer-Policy')) -and
         ($null -ne (Get-HeaderValue $h 'Content-Security-Policy'))
Check 'D2' 'Security headers present' 'nosniff, DENY, Referrer-Policy, CSP' ($(if ($hdrOk) { 'all present' } else { 'missing' })) $hdrOk
Check 'D3' 'No software versions disclosed' 'Server: Apache, no X-Powered-By' ("Server=$serverHdr; X-Powered-By=" + $(if ($null -eq (Get-HeaderValue $h 'X-Powered-By')) { 'absent' } else { 'PRESENT' })) (($serverHdr -eq 'Apache') -and ($null -eq (Get-HeaderValue $h 'X-Powered-By')))

$noPii = ($lib.Body -notmatch 'password') -and ($lib.Body -notmatch '@')
Check 'D4' 'Login response has no email or password data' 'token + id/name/role only' ($(if ($noPii) { 'clean' } else { 'LEAK' })) $noPii

# ---------- E. CORS ----------
Write-Host '--- E. CORS ---' -ForegroundColor Cyan

$r = Invoke-Api -Method OPTIONS -Path '/auth/login' -Extra @(('Origin: ' + $AllowedOrigin), 'Access-Control-Request-Method: POST')
$acao = Get-HeaderValue $r.Headers 'Access-Control-Allow-Origin'
Check 'E1' 'Own front end origin is allowed' ('Allow-Origin: ' + $AllowedOrigin) ("$acao") ($acao -eq $AllowedOrigin)

$r = Invoke-Api -Method OPTIONS -Path '/auth/login' -Extra @('Origin: https://evil.example', 'Access-Control-Request-Method: POST')
$acao = Get-HeaderValue $r.Headers 'Access-Control-Allow-Origin'
Check 'E2' 'Other website origin is NOT allowed' 'never * and never evil.example' ($(if ($null -eq $acao) { 'no header' } else { $acao })) (($null -eq $acao) -or (($acao -ne 'https://evil.example') -and ($acao -ne '*')))
# ---------- clean up the tokens this script created ----------
foreach ($t in @($libToken, $supToken) + @($borrowers | ForEach-Object { $_.Token })) {
    if ($t) { [void](Invoke-Api -Method POST -Path '/auth/logout' -Token $t) }
}

# ---------- summary ----------
$passed = @($script:results | Where-Object { $_.Result -eq 'PASS' }).Count
$failed = @($script:results | Where-Object { $_.Result -eq 'FAIL' }).Count
Write-Host ''
$color = 'Green'
if ($failed -gt 0) { $color = 'Red' }
Write-Host ("Result: $passed passed, $failed failed, " + $script:results.Count + ' tests') -ForegroundColor $color

$dir = Split-Path -Parent $OutFile
if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
$report = @()
$report += 'Adverse test results - Project 14 Library Overdue Notification System (fictional demo data)'
$report += ('Run: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '   API: ' + $BaseUrl)
$report += ''
$report += ($script:results | Format-Table -AutoSize -Wrap | Out-String -Width 220)
$report += ("Result: $passed passed, $failed failed")
$report | Out-File -FilePath $OutFile -Encoding utf8
Write-Host ('Saved: ' + $OutFile)

Write-Host ''
Write-Host 'Manual tests still to do (not automated):' -ForegroundColor Cyan
Write-Host '  1. Token expiry: set SANCTUM_TOKEN_EXPIRATION=1 in .env, php artisan config:clear, log in, wait 2 minutes, call /auth/me (expect 401). Then set it back to 480.'
Write-Host '  2. Database outage: stop MySQL in XAMPP, call /auth/login (expect 503 SERVICE_UNAVAILABLE), then start MySQL again.'