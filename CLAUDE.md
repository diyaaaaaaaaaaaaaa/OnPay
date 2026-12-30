# OnPay

Offline-first wallet: Flutter app in `mobile/`, Express + TypeScript + PostgreSQL API in `backend/`.
The developer is on Windows with PowerShell. Keep this file updated as bugs get fixed.

## Context

- How it works: the receiver shows a request QR. The sender signs a payment with an Ed25519 key and shows a confirmation QR. The receiver verifies it. Both phones store it as PENDING_SYNC. `POST /api/sync` settles it when either phone is online.
- Signed string: `transaction_id|from_user_id|to_user_id|amount|currency|timestamp`. The app and server must build it identically.
- Amounts are whole paise. New wallets start with 500000 online and 500000 offline.
- Settling takes money from the sender's `offline_balance` and adds it to the receiver's `online_balance`.
- `POST /api/wallet/convert-to-offline { amount }` moves online money to offline. The app never retries it.
- App balances: the local wallet holds server balances as received. Spendable offline = that minus unsynced outgoing payments (`mobile/lib/db/ledger.dart`). Never add or subtract balances on the phone.
- All loading and changing of server balances goes through the one queue in `services/sync_service.dart`: sync pending, then history, then wallet.
- Local payments are keyed by id, sender, receiver, amount and time (database version 4).
- `POST /api/transactions` accepts an optional `requestId` (UUID), unique per sender (migration 004). A repeat returns the original; other details get 409; a refused payment does not use the ID. Only the sender is sent the ID back (reply `requestId`, history `request_id`). The app does not send it yet.
- Errors are `{ message, code }` (`backend/src/utils/app-error.ts`, table in backend/README.md). Unexpected ones are 500 `SERVER_ERROR`. The app still matches some messages word for word and reads 401 as "session expired", so wrong password stays 400.
- App: an online payment in doubt is a row with status `CHECKING`, its id being the request ID. It holds online money (`availableOnline`), is never sent by offline sync, and only one is allowed at a time. `SyncService.payOnline` saves before sending. A payment in doubt is resent (same ID) only via `syncIfOnline(checkPayments: true)`: app open or resume, connection back, Sync, logout, login. The 30 s timer only reads history, which settles it by `request_id`, never by receiver and amount. A request ID conflict becomes a row with status `CONFLICT`: hidden from history, shown as a banner until dismissed. A refresh looks at history a second time if the payment is missing, so it is not subtracted twice.
- The backend needs Node 22.12+ because `@noble/ed25519` is ESM-only.
- Login: `screens/auth_screen.dart` and `providers/auth_controller_provider.dart`. A session with an empty token means "expired".
- Every server reply that writes account data goes through `providers/session_guard.dart` (`authorized` for the request, `apply` for the write), so late replies are dropped after logout.

## Setup

- Flutter 3.24.5 in `C:\src\flutter`. Never run `flutter upgrade`.
- Android SDK: `%LOCALAPPDATA%\Android\Sdk`. `sdkmanager` is retired; use `cmdline-tools\latest\bin\android sdk install`, with `/` in package names.
- `flutter doctor` may say "Android license status unknown". Ignore it if builds work.
- PostgreSQL uses a separate `onpay` account.
- Phone over USB: `adb reverse tcp:4000 tcp:4000`, then `flutter run --dart-define=API_BASE_URL=http://127.0.0.1:4000/api`.

## Decisions

- Android only for now. Delete `mobile/windows`, `linux`, `macos` and `web`, and their entries in `mobile/.metadata`. Keep `ios`.
- Real phone + password login. Remove demo accounts from both app and server.

## Rules

- The user makes every commit and push. Never run `git add`, `commit`, `push`, `merge`, `rebase` or switch branches, including commands that stage files (`git mv`, `git rm`).
- Leave changes uncommitted. Stop after each small working change, list the files that belong to it, and wait for the user to say continue.
- Never commit, print or overwrite `backend/.env`.
- Every backend bug fix needs an automated test.
- Don't refactor or restyle unrelated code or add dependencies without asking.
- Never say something works unless you ran it. State clearly what could not be tested.

## Bugs

Bugs 1-5 were reproduced against a running server. Bugs 6-10 were found by reading the code.

1. [x] Offline sync always fails with "hashes.sha512Sync not set". `transaction.repository.ts` uses noble's sync `verify`; use `verifyAsync`. It throws on keys or signatures of the wrong length, so treat that as an invalid signature.
2. [x] Account takeover: `/auth/demo-session` returns a token without a password, including for registered users whose phone starts with 9. Remove it. (Removed from server and app.) Leftover demo accounts had passwords derivable from the phone number, so the server rejects any password starting with `demo_`. Their rows are still in the database.
3. [x] The sender can cheat the receiver:
   - a. Syncing the same transaction id with a bad signature first stores a REJECTED row that blocks the real payment. Store nothing until the signature is verified.
   - b. Reusing the id for a different recipient makes the receiver see CONFIRMED with no money. Identify offline payments by id + a SHA-256 of the signed string (new column, primary key on both).
   - c. Changing keys after paying causes KEY_MISMATCH. Keep every key a user has registered in a `user_keys` table and accept any of that user's keys.

   Put this in a new migration, 003. It must be safe to run repeatedly, because the runner re-runs every file.
4. [x] One bad payment fails the whole sync batch. Validate and settle each payment separately, in its own DB transaction. Return REJECTED with INVALID_TRANSACTION for malformed items, self-payments, unknown receivers, non-INR, or payments the user isn't part of. On an unexpected DB error, leave that payment out of the results so the phone retries it. Lock wallets before the duplicate check so both phones can sync at once.
5. [x] `redeem-offline-token` trusts the amount sent by the client: a 1000-paise token was redeemed for 300000. Use the amount in the database and reject mismatches. Mint and redeem amounts must be whole numbers.
6. [x] The app replaces local balances and history with the server's every 30 seconds (`app_mode_provider`, `wallet_provider`, `transactions_provider`, `sync_service`). This restores money already spent offline, hides pending payments, and undoes "Convert to Offline", which only changes local state and never calls `/wallet/mint-offline-tokens`.
7. [x] Online transfers return an empty timestamp, which probably crashes the History screen (`DateTime.parse('')`). Fall back to `created_at` on the server.
8. [x] `AndroidManifest.xml` in `main` lacks the INTERNET permission; only debug and profile have it.
9. [x] The app invents a Rs. 5000 + 5000 balance whenever both balances are 0. Remove those defaults and backfills.
10. [x] Received offline payments are added to the receiver's local offline balance, but the server credits their online balance. The receiver could spend money that hasn't settled. Show it as pending and not spendable.

Also:

- [x] `npm run migrate` can hang because `ts-node-dev` is a watcher. Use: `node -r ts-node/register/transpile-only src/scripts/migrate.ts`
- [ ] `mobile/lib/app.dart` uses `CardTheme` inside `ThemeData`. Newer Flutter versions may require `CardThemeData`.
- [ ] Before real users (not now): HTTPS (cleartext traffic is currently allowed) and limits on login attempts.

## Testing

- `cd backend; npm test` uses real PostgreSQL, in the DATABASE_URL database name plus `_test`. `npm run lint` also type-checks the tests.
- In `mobile/`: `flutter analyze`, `flutter test`, `flutter build apk --debug`.
- Baseline before Phase 2: analyze 5 issues (2 warnings, 3 infos), 2 tests passing. After: 3 infos, 15 tests passing. After Phase 3: 3 infos, 27 tests passing.
- Flutter tests use the fakes in `mobile/test/fakes.dart`. `mobile/test/database_test.dart` runs the real `DatabaseHelper` (SQL and upgrades) on temporary databases with `sqflite_common_ffi`, a dev dependency. Secure storage is not covered.

## Noticed, not fixed

- The fake database in `mobile/test/fakes.dart` repeats the real database's logic; change both together.
- An online transfer whose reply is lost shows "failed" although it may have gone through; retrying sends twice.
- The server returns device timestamps as `...00.000Z`; the app signs `...00Z`. Don't rebuild the signed string from server history.
- Payments dated in the future never expire.
- `POST /transactions` answers in camelCase (other endpoints use snake_case) and accepts your own id in upper case as receiver.
- `npm audit` reports 2: `zod` (high, the fix is a major upgrade) and `qs` (moderate, pinned by express 4).

## Phases

- All three phases are merged into `main` and pushed. The old `fix/*` branches are no longer needed.
- **Phase 1 (done):** setup check and backend (bugs 1-5, 7).
- **Phase 2 (done; the user ran the checklist on their phone and it passed):** app login (rest of 2, 8, 9):
  - Open `auth_screen` when there is no session, and add a logout button.
  - Refuse logout while payments are unsynced, because it would lose them.
  - Tokens last one day. When one expires, keep offline payments working and ask the user to log in again before syncing. Only the same account may log back in until logout.
  - Bump the local database version to clear old demo data.
  - Ignore server responses that arrive after logout.
- **Phase 3 (done; the two-phone test passed):** app balances (6, 10).
  - Decided: remove all offline token endpoints and code; keep the `offline_tokens` table (no data-deleting migration).
  - Login screen text: "OnPay" / "Pay online or offline".
- **Online payments sent twice:** server done (A, A2). App: B1 (saving) and B2a (sending, checking, logout block) done; B2b done (screens, conflict notice, `tools/test-only-lose-reply`); phone check next. The plan from here is BUILD_MAP.md.
- **Next step after B2 passes on the phone, not before:** cancel a payment being checked. The server decides in one step whether the ID was already paid or is now cancelled, and refuses a late copy of a cancelled ID. Test cancelling at the same moment as the payment arrives.
- **Separate later task:** upgrade `zod` (major version).
