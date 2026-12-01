# Tender push relay

Passes Frigate's own notifications on to Apple, so they arrive as native notifications in
Tender. Still a test: the app shows it only after tapping the version in Settings seven times.

- Frigate sends its notifications as Web Push, encrypted for a key that only the device has.
  The relay cannot read them; it only forwards the encrypted message to APNs.
- Each subscription pins the Frigate server's VAPID key: only that server can push to it.
- Turning a server off in the app deletes the subscription here; Frigate's next push gets 410
  and Frigate drops it.

Frigate 0.18 only sends to a public https address on port 443, needs an email address in its
notification settings, and reads new subscriptions when it starts (the app offers the restart).

## Running it on a Mac for testing

```bash
brew install cloudflared
APNS_KEY_ID=<key id> ./relay/run-local.sh
```

The key is read from `~/.appstoreconnect/private_keys/AuthKey_<key id>.p8`. The script prints a
temporary `https://….trycloudflare.com` address: paste it into the app's push screen. The
address changes on every start, so turn notifications off and on again in the app after that.

Node 20 or later, no dependencies. Settings are in the header of `server.mjs`.
