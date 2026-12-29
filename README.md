# Offline-First Digital Wallet

A wallet that can pay without internet. Payments are signed on the phone, exchanged by QR code, and settled by the backend once either phone is back online.

## Structure

```text
backend/                Node.js + TypeScript API (Express, PostgreSQL)
  rest-client/          Sample HTTP requests
  src/
    config/             Environment validation
    controllers/        Request validation and response shapes
    db/                 Connection pool and SQL migrations
    middleware/         JWT authentication
    models/             Shared types
    repositories/       SQL and money movement
    routes/             URL to controller mapping
    scripts/            Migration runner
    services/           Business logic
    types/              Express type extensions
    utils/              JWT, password hashing, async handler
mobile/                 Flutter app (Riverpod, sqflite)
  lib/
    crypto/             Ed25519 keys and signing
    db/                 Local SQLite storage
    models/             Data classes
    providers/          App state
    screens/            UI
    services/           API, connectivity and sync
    utils/              Money and time helpers
  test/                 Unit tests
```

## Getting started

1. Start the API: [backend/README.md](backend/README.md)
2. Run the app: [mobile/README.md](mobile/README.md)

## How an offline payment works

1. The receiver shows a payment request QR.
2. The sender scans it, signs the payment with their Ed25519 key, and shows a confirmation QR.
3. The receiver scans the confirmation and verifies the signature.
4. Both phones store the payment as `PENDING_SYNC`.
5. When either phone is online, `POST /api/sync` settles it as `CONFIRMED` or `REJECTED`.

Balances and payments are stored as whole paise: `25000` means Rs. 250.00.

- `online_balance`: spent through the server
- `offline_balance`: can be spent without a connection, minus payments not yet synced

Money received offline is pending until it syncs, then appears in the online balance.
