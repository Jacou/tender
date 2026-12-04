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
temporary `https://….trycloudflare.com` address. The app has the relay's address built in
(`PushManager.relayURL` in `ios/Frigate/App/Push.swift`): point it there for a debug build only,
and turn notifications off in the app before stopping the script. Frigate stops sending at the
first subscription it cannot reach, so one at a dead address blocks the rest.

Node 20 or later, no dependencies. Settings are in the header of `server.mjs`.

## Running it on a server with RunCloud

The relay is one Node process behind the server's NGINX, which gives it https on port 443.
It listens on 127.0.0.1 only; no extra port is opened.

1. **Address.** An A record for the relay's host name (e.g. `push.example.com`) pointing to the
   server.
2. **Node.** Node 20.6 or later on the server, e.g. the LTS from NodeSource (as root over SSH).
   Check with `node --version`; note the path from `which node` for step 5.
3. **Files**, as the `runcloud` user:

   ```bash
   mkdir -p ~/relay/data ~/relay/keys
   ```

   From the Mac:

   ```bash
   scp relay/server.mjs relay/relay.env.example runcloud@<server>:relay/
   scp ~/.appstoreconnect/private_keys/AuthKey_<key id>.p8 runcloud@<server>:relay/keys/
   ```

   On the server: `chmod 600 ~/relay/keys/*.p8`, copy `relay.env.example` to `relay.env` and
   fill in `PUBLIC_URL`, `APNS_KEY_ID`, `APNS_KEY_PATH` and `DATA_DIR`.
4. **Web application** in RunCloud for the host name, with the NGINX stack that takes a custom
   config (no PHP needed). Turn on SSL (Let's Encrypt) and force https. Paste
   `nginx-location.conf` as its NGINX config for the root location.
5. **Supervisor job** in RunCloud, so the relay starts with the server and restarts when it stops:
   - user `runcloud`, directory `/home/runcloud/relay`
   - command `/usr/bin/node --env-file=relay.env server.mjs` (the path from step 2)
   - auto start and auto restart on, one process
6. **Check:** `curl https://push.example.com/health` answers
   `{"ok":true,"apns":true,"subscriptions":0}`. The app has the address built in
   (`PushManager.relayURL`); the live relay is `https://tender.wiebenieuwenhuis.nl`.
7. **Backup:** `data/subscriptions.json` is all the state there is. A daily cron job in RunCloud
   that copies it elsewhere is enough.

Updating: copy the new `server.mjs` over and restart the Supervisor job. The relay's log is the
Supervisor job's log.

One key serves both of Apple's environments: Xcode builds register as `sandbox`, TestFlight and
App Store builds as `production`, and the relay sends each to the right one.
