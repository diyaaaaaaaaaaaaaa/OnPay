# TEST ONLY: lose a payment's reply

A small proxy for checking on a phone that a lost reply never pays twice. It is not part of the app or the server.

```powershell
node tools/test-only-lose-reply/proxy.js
adb reverse tcp:4000 tcp:4001     # send the phone through the proxy
```

Type `normal`, `lose`, `block` or `offline` in its window.

To remove: press Ctrl+C, run `adb reverse tcp:4000 tcp:4000`, and delete this folder.
