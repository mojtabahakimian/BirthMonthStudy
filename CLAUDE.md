# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A web app for a double-blind "birth month vs. personality" study. Participants arrive by a one-time invite link, answer 50 statements (0–10) plus 3 open questions in a per-participant random order, and then give birth details. The README is in Persian, and so is all user-facing text: UI strings, API error messages and question text. The UI is RTL. Keep new user-facing strings in Persian. Code, comments and logs are in English.

There are three roles. Participants use `wwwroot/index.html`. The **third party** (neutral supervisor) uses `/admin/` and the offline `tools/*.html`. The **manager** (the server owner) must stay blind to birth data. Most design decisions exist to protect that blindness. Preserve them.

## Commands

The solution is `BirthMonthStudy.sln` and has a single project, `src/BirthMonthStudy.Web` (ASP.NET Core 8 Minimal API). There is no test project and no linter.

```powershell
dotnet build BirthMonthStudy.sln
dotnet run --project src/BirthMonthStudy.Web   # https://localhost:7180, http://localhost:5180
```

**Local run without SQL Server:** in `appsettings.Development.json`, set `Study:Storage = "Memory"`, `RequireInviteToken = false`, a `PublicKeyPem` (generate it with `tools/keygen.html`) and an `AdminKey` of at least 12 characters. Without a valid public key the study stays closed: `/api/start` returns 403. In Memory mode, data is lost on restart.

**Database:** `database/BirthMonthStudy.sql` creates the DB (Persian_100_CI_AI collation), tables, sequence, question seed (a MERGE) and views. It is idempotent. `database/ResetTestData.sql` wipes pilot participants and refuses to run if there are more than 10. Real config goes in `appsettings.Production.json`, which is gitignored.

## Architecture

- `Program.cs` picks the `IStudyStore` implementation from `Study:Storage`: `SqlStudyStore` (raw parameterized `Microsoft.Data.SqlClient`; the EF Core packages are referenced but unused) or `MemoryStudyStore` (reads `Data/questions.json`). It also sets up per-IP rate limit policies (`start`, `submit`, `admin`), a strict CSP and other security headers, and startup warnings about config.
- `Endpoints/ParticipantEndpoints.cs` has `/api/config`, `/api/start` and `/api/submit`. The server shuffles the question order with `RandomNumberGenerator` and stores it with the participant as JSON (`OrderJson`), so a resumed session keeps the same order. `Validate` re-checks everything the browser checks.
- `Endpoints/AdminEndpoints.cs` is under `/api/admin/*` and is guarded by the `X-Admin-Key` header (constant-time compare). It provides stats, invite-token hash upload, and two CSV exports: `responses.csv` (anonymous; columns match sheet 3 of the Excel workbook) and `full.csv` (includes the ciphertext; third party only).
- `Services/StudyServices.cs` holds hashing, the shuffle, `PublicKeyInfo` (key fingerprint and expected ciphertext length), the CSV writer (UTF-8 BOM, every field quoted) and the export layouts.
- The frontend is plain JS with no build step and no CDN. All DOM is built with `textContent` (the CSP forbids inline script and inline style).

## Invariants that span files (break one and the study's guarantees fail)

- **Birth data never reaches the server in plaintext.** `wwwroot/js/survey.js` encrypts the profile (month, day, certainty, belief, age, gender, plus the invite token `t` and an answers hash `h`) with RSA-OAEP-SHA256 using the third party's public key. The server checks only the base64 length against the key size. Never add plaintext birth fields to the API, DB or logs.
- **Integrity hash format.** `canonicalAnswers()` in `survey.js` must produce exactly what `tools/decrypt.html` rebuilds from the full export: `JSON.stringify({a: [...values by sorted code], o: [...texts by sorted code]})`. If you change it in one place, change it in both.
- **Key fingerprint format.** It is the first 16 bytes of SHA-256(SPKI), colon-separated and uppercase. It appears in `PublicKeyInfo.FormatFingerprint` and in `tools/keygen.html`. Both must match.
- **Invite tokens.** The server stores only SHA-256 hashes, uploaded by the third party. A token is single-use: completing a session marks it used, and a unique filtered index enforces this.
- **Question text lives in two places:** the MERGE seed in `database/BirthMonthStudy.sql` and `Data/questions.json` (Memory mode). Keep them in sync. Section `B` holds the 50 statements; Q12 and Q29 are attention checks with an `ExpectedValue`. Section `C` holds the 3 open questions. Questions never carry any month mapping.
- **Export column order** (Code, Q01…Q50, O1…O3; codes `P01`, `P02`, …) must match the Excel workbook. Don't reorder it.
- **Raw IPs are never stored**, only `SHA256(IpHashSalt|ip)`. The `Referrer-Policy: no-referrer` header exists because the token is in the URL.
- **Two questionnaire variants.** `Study:Variant` = `Main` (50 statements + 3 open questions) or `OneQuestion` (Q01 + attention check Q02, no open questions), exposed as `variant` in `/api/config`. Each runs as its own site, database (`database/BirthMonthOneQuestion.sql`, generated from the main script: keep the schema parts in sync) and key pair. The one-question question text lives in `Data/questions-one.json` and that SQL seed; keep them in sync. Its encrypted profile is `v: 2` (adds exact year `y`, required gender 1/2, statement count `n`, no age band); `tools/decrypt.html` accepts v1 and v2 and must keep v1 output unchanged. The study protocol and scoring workbook is `study2/OneQuestion-Protocol.xlsx`.
- The `tools/*.html` files run offline from disk on the third party's machine. Keep them self-contained, with no network calls.

The `.gitignore` excludes study data and secrets (`*.pem`, `invite-links*.csv`, `token-hashes*.txt`, export CSVs, `key.csv`, `appsettings.Production.json`). Never commit such files.
