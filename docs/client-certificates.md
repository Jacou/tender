# Client certificates (mutual TLS)

Some people put Frigate behind a proxy that only lets a device in when it presents a client
certificate: Cloudflare's mTLS, nginx with `ssl_verify_client`, Traefik, Caddy or HAProxy. Nothing
without the certificate reaches Frigate, so its login page is not exposed to the internet. Tender
can present such a certificate, per server.

## In the app

Settings > Servers > a server > **Client certificate** > Add.

- **iOS, iPadOS, Mac:** pick a `.p12` (PKCS #12) file and type its password. The app keeps the
  file and the password in the Keychain, on this device only: they are not in backups or moved to
  a new device, so add the certificate again there. A wrong password asks again; the file stays
  picked.
- **Android:** the system picker lists certificates installed on the device, or installs one from
  a file (on a Pixel also in Settings > Security > Encryption & credentials > Install a
  certificate > VPN & app user certificate; other phones name it similarly). The app stores only
  the certificate's name (its alias); the key stays in the Android key store.

Remove asks first. Removing it from a server does not delete the file (iOS) or uninstall the
certificate from the device (Android).

The certificate is offered only to that server's addresses (its address and its remote address),
and only when they ask for one. Other servers never see it, and the server's own TLS certificate
is checked as usual: a client certificate does not loosen anything.

Everything the app loads from the server presents it: the API, snapshots and thumbnails, the live
websocket and live players, recordings and clips, downloads and Frigate's web interface. On iOS
and the Mac, recordings go through the app's local playback proxy, because AVPlayer cannot present
a certificate itself.

When the proxy turns the app away, the server shows "The proxy in front of Frigate refused the
connection. If it asks for a client certificate, add one." The app recognises Cloudflare's block
page (an HTML 403) and nginx's "No required SSL certificate was sent" (400), only from a host that
asked for a client certificate in the TLS handshake (Cloudflare's other blocks, such as WAF, country
or bot rules, show the same page; they get the usual error). A proxy that ends the
TLS handshake instead (Traefik, Caddy and HAProxy with verification required) looks like an
unreachable server.

## Making a .p12

From a certificate and its private key in PEM files:

```sh
openssl pkcs12 -export -inkey client.key -in client.crt -name "My phone" -out client.p12
```

OpenSSL 3 protects the file with AES-256 and PBKDF2 (SHA-256). Prefer that: the file and its
password are what guard the private key while the file is passed around. If an older device
refuses the file (the app says it does not hold a certificate with its private key, or Android's
installer says the password is wrong), export it again with `-legacy`, which uses the older 3DES
and SHA-1 that every version imports. Add `-certfile ca.crt` when the proxy needs the issuing CA
in the chain.

Use one certificate per device, so a lost phone can be revoked on its own.

## Proxy examples

**Cloudflare.** SSL/TLS > Client Certificates: create a certificate (Cloudflare can generate the
key and CSR) and enable mTLS for the Frigate hostname. Then a WAF custom rule with the expression
`(http.host eq "frigate.example.com" and (not cf.tls_client_auth.cert_verified or cf.tls_client_auth.cert_revoked))`
and the action Block. Cloudflare asks every client for a certificate on hosts with mTLS on; the
rule decides who gets in. A revoked certificate still counts as verified, so the rule checks
`cert_revoked` as well.

Turn off HTTP/3 for the zone (Speed > Settings > Protocol Optimization). Cloudflare does not carry
client certificates over HTTP/3, so a client that switches to it is blocked even with the
certificate. The app's own connections use HTTP/2, but its web views (Frigate's web interface, the
web live player) take up HTTP/3 when Cloudflare offers it. The setting is per zone.

**nginx.**

```nginx
ssl_client_certificate /etc/nginx/frigate-clients-ca.crt;
ssl_verify_client on;
```

With `ssl_verify_client optional;` and a check on `$ssl_client_verify` nginx can let the local
network in without a certificate.

## Local address without a certificate

A common setup: the local address goes straight to Frigate (or to a proxy without mTLS), only the
remote address asks for the certificate. That works as is: the certificate is offered only when a
host asks for one.
