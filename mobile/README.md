# Mobile app

Flutter app for the offline wallet. The lockfile needs Flutter 3.24 or newer.

```bash
flutter pub get
flutter test
flutter run
```

## Connecting to the backend

The default API address is `http://10.0.2.2:4000/api`, which reaches your computer from the Android emulator.

On a phone connected by USB:

```powershell
adb reverse tcp:4000 tcp:4000
flutter run --dart-define=API_BASE_URL=http://127.0.0.1:4000/api
```

Or use your computer's address on the same Wi-Fi network:

```bash
flutter run --dart-define=API_BASE_URL=http://192.168.1.10:4000/api
```

The QR payment flow needs two devices with cameras.
