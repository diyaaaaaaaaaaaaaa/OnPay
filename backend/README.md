# Backend

Express + TypeScript API backed by PostgreSQL. Use Node.js 22.12 or newer.

## Setup

```bash
npm ci
cp .env.example .env        # Windows cmd: copy .env.example .env
```

Create the database in `psql`:

```sql
CREATE DATABASE offline_wallet;
```

Set your PostgreSQL username and password in `DATABASE_URL`, and a long random `JWT_SECRET`, in `.env`. Then:

```bash
npm run migrate
npm run dev
```

Check that it is running: <http://localhost:4000/api/health>

## Scripts

| Command | What it does |
| --- | --- |
| `npm run dev` | Start with auto-reload |
| `npm run migrate` | Run the SQL migrations (safe to repeat) |
| `npm test` | Run the tests against PostgreSQL |
| `npm run lint` | Type-check |
| `npm run build` | Compile to `dist/` |
| `npm start` | Run the compiled build |

## Tests

`npm test` needs PostgreSQL running. It uses your `DATABASE_URL` with `_test` added to the database name (for example `offline_wallet_test`), creates that database if missing, and never touches the main one. The database user needs permission to create databases.

## Endpoints

All paths start with `/api`. All except `/health`, `/auth/register` and `/auth/login` need an `Authorization: Bearer <token>` header.

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Health check |
| POST | `/auth/register` | Create an account |
| POST | `/auth/login` | Log in |
| POST | `/auth/register-key` | Save the device's public key |
| GET | `/wallet/balance` | Online and offline balances |
| POST | `/wallet/convert-to-offline` | Move online balance to offline (`{ "amount": paise }`) |
| GET | `/transactions` | Transaction history |
| POST | `/transactions` | Online transfer |
| POST | `/sync` | Settle signed offline payments |

`/sync` settles each payment on its own. A payment is `CONFIRMED` or `REJECTED` with one of `INSUFFICIENT_FUNDS`, `EXPIRED`, `KEY_MISMATCH`, `INVALID_SIGNATURE` or `INVALID_TRANSACTION`. A payment missing from the results hit a server error and should be sent again.

`POST /transactions` takes `{ "receiverUserId", "amount", "requestId" }`. `requestId` is a UUID made once per payment (optional for now). Repeating a request with the same ID returns the original payment and moves no money; the same ID with another receiver or amount gets `409`. A refused payment does not use up its ID. The reply (`requestId`) and `GET /transactions` (`request_id`) include the ID for the sender only.

## Errors

Errors are `{ "message", "code" }`. Decide what to do from `code`.

| Status | Code | Meaning |
| --- | --- | --- |
| 400 | `INVALID_REQUEST` | The request was not valid (also 413 when too large) |
| 400 | `INVALID_LOGIN` | Wrong phone or password |
| 400 | `INSUFFICIENT_BALANCE` | Not enough online balance |
| 400 | `SELF_PAYMENT` | Sender and receiver are the same |
| 401 | `UNAUTHORIZED` | Missing or expired token |
| 404 | `RECEIVER_NOT_FOUND` | No such receiver |
| 404 | `NOT_FOUND` | No such route, user or wallet |
| 409 | `REQUEST_ID_CONFLICT` | Request ID already used for another payment |
| 409 | `PHONE_TAKEN` | Phone already registered |
| 500 | `SERVER_ERROR` | Unexpected error; details are only in the server log |

Sample requests: [rest-client/stage1.http](rest-client/stage1.http), for the VS Code REST Client extension.
