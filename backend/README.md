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
| `npm run migrate` | Run the SQL migrations |
| `npm run lint` | Type-check |
| `npm run build` | Compile to `dist/` |
| `npm start` | Run the compiled build |

## Endpoints

All paths start with `/api`. All except `/health`, `/auth/register`, `/auth/login` and `/auth/demo-session` need an `Authorization: Bearer <token>` header.

| Method | Path | Purpose |
| --- | --- | --- |
| GET | `/health` | Health check |
| POST | `/auth/register` | Create an account |
| POST | `/auth/login` | Log in |
| POST | `/auth/demo-session` | Password-free demo session |
| POST | `/auth/register-key` | Save the device's public key |
| GET | `/wallet/balance` | Online and offline balances |
| POST | `/wallet/mint-offline-tokens` | Move online balance to offline |
| GET | `/wallet/offline-tokens` | List offline tokens |
| POST | `/wallet/sync-offline-token-spent` | Mark a token as spent |
| POST | `/wallet/redeem-offline-token` | Redeem a token |
| GET | `/transactions` | Transaction history |
| POST | `/transactions` | Online transfer |
| POST | `/sync` | Settle signed offline payments |

Sample requests: [rest-client/stage1.http](rest-client/stage1.http), for the VS Code REST Client extension.
