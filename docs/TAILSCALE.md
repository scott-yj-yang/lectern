# Tailscale (private access from your other devices)

## Current configuration (Mac Studio)
```
$ tailscale serve status
https://<mac-studio>.<tailnet>.ts.net (tailnet only)
|-- / proxy http://127.0.0.1:8000
```
* **HTTPS** (since 2026-11-30): `tailscale serve --bg --https=443 http://127.0.0.1:8000` after HTTPS
  certificates were enabled for the tailnet in the admin console (DNS → HTTPS Certificates).
  Certificate from Let's Encrypt for the MagicDNS name, renewed automatically by Tailscale. The
  very first HTTPS request after enabling took ~30 s while the certificate was issued.
* The earlier plain-HTTP route (port 80) was removed on 2026-11-30 (`tailscale serve --http=80 off`);
  `http://…ts.net` no longer answers. Use the https URL everywhere.
* `--bg` routes persist across reboots and Tailscale restarts.
* **Tailnet only.** No Funnel, nothing reachable from the internet, no router ports. The gateway
  listens on 127.0.0.1 only, so it is not reachable on the LAN either.
* Enabling HTTPS certificates publishes the machine's MagicDNS name in public Certificate
  Transparency logs (the name only; the service stays tailnet-only).

## Who can use it
Your tailnet contains a device owned by another user. With the
default ACL policy that device can reach the Mac Studio, so the gateway enforces two checks:
* a **bearer token** (OpenReader's *API key* field), and
* an **identity allowlist**: Serve adds `Tailscale-User-Login` to every proxied request (and
  strips any copy a client sends); `config/local.toml` allows only your login.
This also keeps the deployment within the Fish Audio Community License, which does not cover
offering Drama 3 to third parties as a hosted service.

Optional, tailnet-wide (not changed): an ACL grant that lets only your own devices reach port
80/443 of this machine. Example policy fragment, for your review:
```jsonc
{"grants": [{"src": ["autogroup:member"], "dst": ["autogroup:self"], "ip": ["*"]}]}
```
(only meaningful if you also remove the default allow-all rule; review your other devices first).

## The Studio from another Mac
The Lectern app on another Mac (your MacBook) can use this Mac's Studio over Tailscale Serve. It
needs a second key, the **remote key**, which is not the Zotero API token.
* `lectern remote-key` creates the key (shown once, with the Studio's `https://…ts.net` address);
  `lectern remote-key --show` prints it again (no trailing newline when piped, e.g. into `pbcopy`);
  `lectern remote-key --rotate` replaces it, and the old key stops working at its next request (an open
  status stream ends within 2 s).
  The key lives in `~/Library/Application Support/lectern/remote.token` (0600). On the other Mac,
  paste the address and the key into Lectern › Settings › Connection › Another Mac.
* While a remote key exists the service refuses to start with a non-loopback `[server] host`, even
  with `LECTERN_ALLOW_NONLOCAL=1`: keep it on 127.0.0.1, so other Macs reach it only through
  Tailscale Serve.
* `allowed_tailscale_logins` must be non-empty: an empty list means remote Studio access is off.
  Only a request through Serve from a listed login with the remote key reaches `/studio/*`; the API
  token (the Zotero key) is refused there (403 `remote_key_required`). Importing by path and changing
  the Studio's folders work only on this Mac. Error codes: [AUDIOBOOKS.md](AUDIOBOOKS.md#remote-access-and-error-codes).
* Tagged devices (no user login) are refused.

## Install the app on the other Mac
The other Mac runs only the app (and its login agent), never the service.
* With the repo there: `uv sync`, install Xcode's command line tools (`xcode-select --install`), then
  `uv run lectern menubar --client`. It builds `~/Applications/Lectern.app` and starts the menu bar agent; it does not
  install the service.
* Or build the app once on the Studio and carry it over: `scripts/package-app.sh` writes `dist/Lectern-app.zip`.
  Copy it with `scp` over Tailscale or AirDrop, unzip it into `~/Applications`, then clear the download flag:
  `xattr -dr com.apple.quarantine ~/Applications/Lectern.app`.
* Then paste the address and the remote key into Settings › Connection › Another Mac. The key is kept in a file
  (`remote.key`), not the Keychain, so updating the app never prompts for it.

## Removing the route
```bash
tailscale serve --http=80 off
```
(and `tailscale serve --https=443 off` if you enabled HTTPS). This removes only this route.

## Sleep
`pmset -g` shows `sleep 0` on the Mac Studio (system sleep already disabled; display sleep
10 min does not affect serving). Nothing was changed.
