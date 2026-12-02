# Secure Architecture and Secure Data Exchange

Project 14: Library Overdue Notification System (PFEBSIT 002). Week 14, SA8 and IA5.
All data is fictional. No real borrower records, real email, or production systems are used.

This document covers the six required elements: protected configuration, HTTPS, access control, appropriate cryptography, adverse tests, and residual risk. Section 7 maps each claim to its evidence.

## 1. Architecture

```
Flutter Web (https://localhost:5000)
        |  HTTPS (TLS), bearer token in the Authorization header
        v
Apache on XAMPP, port 8443  (TLS ends here, security headers added here)
        |  plain HTTP on the loopback address only (127.0.0.1)
        v
Laravel API: php artisan serve, 127.0.0.1:8000
        |
        v
MySQL (MariaDB) on localhost
```

Why Apache sits in front: the PHP that ships with XAMPP (8.2) is too old for Laravel 13, so Laravel runs on its own PHP and Apache acts as the secure front door. The browser and the app only ever talk to Apache over HTTPS. The plain HTTP hop never leaves the machine.

## 2. Protected configuration

| Control | How it is done |
|---|---|
| Secrets are not in the repository | `.env` is listed in `.gitignore` and was never committed. `.env.example` holds names and safe placeholders only. A `git grep` for secrets found nothing |
| Safe production defaults | `.env.example` sets `APP_ENV=production` and `APP_DEBUG=false` so a fresh copy never shows debug pages |
| Certificate private key kept out of the repository | The key lives in `C:\certs\`, outside the project folder |
| No database password in code | Database settings are read from `.env` only |
| Token lifetime is configuration | `SANCTUM_TOKEN_EXPIRATION` (480 minutes). Changed to 1 for the expiry test, then restored |
| Allowed browser origin is configuration | `CORS_ALLOWED_ORIGINS=https://localhost:5000` |
| Version hiding | Apache `ServerTokens Prod` and `ServerSignature Off`. `X-Powered-By` removed in `AppServiceProvider` |
| Proxy trust | `trustProxies(at: '127.0.0.1')` so Laravel trusts forwarded headers only from the local Apache |

## 3. HTTPS

| Item | Detail |
|---|---|
| Certificate | Local certificate authority made with mkcert. Names: localhost, 127.0.0.1, ::1. Valid to 24 Feb 2029 |
| Listener | Apache on port 8443 with TLS (`SSLEngine on`) |
| App to API | Flutter Web runs over HTTPS (port 5000) and calls `https://localhost:8443/api/v1` |
| Headers added | `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Content-Security-Policy: default-src 'none'; frame-ancestors 'none'` |
| CORS | Only `https://localhost:5000` is ever returned. Credentials are not allowed. Methods and headers are limited to what the app uses |
| Config copy | `docs/apache-https-proxy.conf` (contains no keys) |

HSTS is deliberately not set in Apache. Browsers apply HSTS to a whole host name regardless of port, so it would also force HTTPS on `http://localhost/phpmyadmin` and break it. See risk R3.

## 4. Access control

| Control | How it works |
|---|---|
| Authentication | Sanctum bearer tokens. Every route except login needs a valid token |
| Roles | Borrower, librarian, supervisor. Checked on the server for every request in `EnsureRole`. Hiding a button in the app is never the protection |
| Object ownership | A borrower can only act on their own loans. Another borrower's loan returns 403 |
| Token lifetime | 480 minutes by default. After that the token is refused (401) |
| Logout | Deletes the token server-side. The same token then returns 401 |
| Brute force | Login is limited to 5 attempts per minute per email and address. The 6th gets 429 with `Retry-After` |
| General rate limit | 60 requests per minute for signed-in users |
| Same answer for unknown email and wrong password | Prevents discovering which emails exist |
| Audit trail | Every state change writes an append-only `audit_logs` row with the real actor |

## 5. Cryptography

| Need | What is used | Why it is appropriate |
|---|---|---|
| Password storage | bcrypt, cost 12 (`BCRYPT_ROUNDS=12`), confirmed with `Hash::info` | Slow, salted, purpose-built for passwords |
| API tokens | Random token. Only a SHA-256 hash (64 characters) is stored in the database | A leaked database does not reveal usable tokens |
| Data in transit | TLS via the mkcert certificate | Protects tokens and data between browser, app and API |
| Application key | `APP_KEY` in `.env` | Used by Laravel for signing and encryption. Never committed |
| Custom cryptography | None | Written-by-hand crypto is a risk. Only framework and platform primitives are used |

## 6. Adverse tests

Script: `scripts/adverse-tests.ps1`. It attacks the running API through the HTTPS front door using only the fictional demo accounts and changes no loan data. Latest run: **28 passed, 0 failed**. Full output: `evidence/sa8/22-adverse-test-results.txt`.

| Group | Tests | What is proved |
|---|---|---|
| A. Authentication | A1 to A7 | No token, garbage token and tampered token give 401. Logout revokes the token. Wrong password gives 401. Unknown email looks the same as a wrong password. The 6th wrong login gives 429 with `Retry-After` |
| B. Access control | B1 to B7 | Borrowers cannot list all loans or read the summary. A librarian cannot read the supervisor summary or use borrower-only routes. The supervisor can (control). A borrower cannot renew or dispute another borrower's loan |
| C. Hostile input | C1 to C8 | SQL injection in the login email and in a query parameter is refused with no SQL error. A 100,000-character body gives 422. Too-short input gives 422. Malformed JSON, a non-numeric id, an unknown id and DELETE are refused cleanly |
| D. Leakage | D1 to D4 | Error bodies show no SQL, paths or stack traces. Security headers are present. No software versions are disclosed. The login response has no email or password data |
| E. CORS | E1, E2 | The app's own origin is allowed. For another site's origin the API never answers `*` and never echoes that origin back |

Manual tests (cannot be automated safely):

| Test | Result | Evidence |
|---|---|---|
| Token expiry | With the lifetime set to 1 minute, a token worked immediately (200) and was refused after waiting (401 UNAUTHENTICATED). Setting restored to 480 | `23-token-expiry.png` |
| Database outage | With MySQL stopped, login returned 503 SERVICE_UNAVAILABLE with `Retry-After: 30` and no internals. After MySQL was restarted, the API worked again without a restart | `13-db-outage-503.png` |

Defects found and fixed while testing:

| Finding | Fix |
|---|---|
| An unauthenticated browser request without an `Accept: application/json` header caused a 500 (the app tried to redirect to a login route that does not exist) | `redirectGuestsTo(fn () => null)` so the API always answers 401 |
| Server and PHP version numbers were visible in response headers | `ServerTokens Prod`, `ServerSignature Off`, and `header_remove('X-Powered-By')` |
| Database outage returned a generic 500 | A specific handler returns 503 with `Retry-After` and logs only the event name |
| CORS test E2 failed because it demanded no header at all | The test was wrong, not the API. Laravel returns the one configured origin to everyone, and the browser blocks every other site. The test now checks for `*` and for the attacker's origin being echoed |

## 7. Residual risk register

Residual risk is what remains after the controls above. Each item has a decision.

Scale: Likelihood and Impact are Low, Medium or High. "Accept" means acceptable for a fictional local prototype. "Fix before production" means it must be closed before any real use.

| ID | Risk | L | I | What reduces it today | Decision |
|---|---|---|---|---|---|
| R1 | The HTTPS certificate comes from a local mkcert authority. It is trusted only on this computer | Low | Low | Used only on localhost. Private key kept outside the repository | Accept. Fix before production: certificate from a public or organisation authority |
| R2 | The hop from Apache to Laravel is plain HTTP | Low | Medium | It uses the loopback address 127.0.0.1 only, so traffic never leaves the machine | Accept. Fix before production: PHP-FPM or FastCGI behind the web server, or TLS on the internal hop |
| R3 | HSTS is not enabled | Medium | Medium | HTTPS front door works. HSTS would break other localhost sites | Fix before production: send HSTS from Laravel only when `APP_ENV=production` |
| R4 | `APP_DEBUG` is on in the local `.env`, which shows detailed error pages | Medium | High | `.env.example` defaults to `APP_DEBUG=false`. API errors use a fixed envelope with no internals | Accept locally. Fix before production: debug off, checked by a deployment checklist |
| R5 | The log mail driver writes whole emails, including addresses, to the log | Low | Low | All addresses are fictional `@example.test` | Accept for fictional data. Fix before production: real mail channel and masked logs |
| R6 | A stolen token works until it expires or the user logs out | Medium | Medium | 480-minute lifetime, token hash stored, logout revokes. Token is kept in memory in the app | Accept. Improve: shorter lifetime and a "sign out everywhere" action |
| R7 | Rate limiting counts per email and address, so a distributed attack from many addresses is not covered | Low | Medium | 5 per minute per email and address, 60 per minute general, `trustProxies` set so the real address is used | Accept. Fix before production: shared cache store and monitoring |
| R8 | Demo accounts share a known password | High (if left in place) | High | Seeded only for the fictional demo, `@example.test` addresses | Accept for the demo. Fix before production: never run the demo seeder, enforce a password policy |
| R9 | Apache settings live outside the repository and can drift from the documented copy | Medium | Low | Copy kept in `docs/apache-https-proxy.conf` | Accept. Improve: deployment script that installs it |
| R10 | The Flutter Web server sends no security headers of its own | Medium | Low | The API has a strict policy. No secrets are stored in the web app | Fix before production: serve the built app from a web server with CSP and the same headers |
| R11 | The database is not encrypted at rest, and the local database account may have broad rights | Low | Medium | Passwords and tokens are stored hashed. Data is fictional. Database only listens on localhost | Accept. Fix before production: least-privilege database user, disk or column encryption where needed |
| R12 | No multi-factor sign-in and no account lock beyond the rate limit | Medium | Medium | Rate limit, bcrypt, token expiry | Accept for the prototype. Improve for production |
| R13 | Dependencies may contain known vulnerabilities | Medium | Medium | Packages come from the standard registries | Open. Run `composer audit` and `flutter pub outdated` in Week 15 and record the results |
| R14 | A notice stuck by a worker crash goes to manual review one recovery cycle later than ideal | Low | Low | Recovery job runs every 5 minutes. See `docs/retry-recovery-policy.md` section 7 | Accept. Test in Week 15 |

## 8. Evidence map

Screenshot names are the recommended names under `evidence/sa8/`.

| Element | Evidence |
|---|---|
| Protected configuration | `.gitignore` and `.env.example` in the repository, `git grep` result, `AppServiceProvider.php`, `config/cors.php`, `config/sanctum.php` |
| HTTPS | `14-https-padlock.png`, `15-certificate-details.png`, `16-tls-curl.png`, `17-security-headers.png`, `18-flutter-https.png`, `19-network-https.png`, `docs/apache-https-proxy.conf` |
| Access control | `22-adverse-tests-console.png` groups A and B, `23-token-expiry.png`, `routes/api.php` |
| Cryptography | `12-cryptography.png` (bcrypt and token hash length) |
| CORS | `20-cors-allowed.png`, `21-cors-blocked.png`, tests E1 and E2 |
| Adverse tests | `22-adverse-tests-console.png`, `22-adverse-test-results.txt`, `scripts/adverse-tests.ps1`, `13-db-outage-503.png`, `23-token-expiry.png` |
| Residual risk | Section 7 of this document |
