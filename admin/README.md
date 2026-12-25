# Preetoo admin

A separate Flutter web app for running Preetoo: dashboard, users and reports
(suspend, ban, reactivate, make or remove admins), payouts (mark paid with
the UPI reference, or failed) and live rooms (end one).

It is served at **https://admin.preetoo.com**, from the same web image as the
app (see `app/nginx.conf`); the ingress sends `/v1` on that host to the
backend, so the admin app calls the API on its own host.

## Signing in

"Sign in with Preetoo" opens `https://preetoo.com/admin-signin`. Once signed
in there, the Preetoo web app sends you back to admin.preetoo.com with the
sign-in in the URL fragment (never sent to a server), which the admin app
stores and removes from the address bar at once. Every admin API call checks
that the account is an admin; anyone else gets 404 from `/v1/admin/*`.

## Who is an admin

- **First admins:** the emails and phones in the backend's `ADMIN_EMAILS` /
  `ADMIN_PHONES` (comma separated, set in the private prod config). Such an
  account becomes an admin when it first opens the admin app, and can't be
  removed from the app.
- **Everyone else:** made or removed by an admin on the user's page
  ("Make admin" / "Remove admin"). Nobody can change their own account.

Scripts can still use the bearer token `PAYOUT_ADMIN_TOKEN` (empty in
production unless you set one).

## Run locally

```bash
make dev      # the Preetoo app on http://localhost:5050
make admin    # the admin app on http://localhost:5060
```

Sign in through the local app, as in production; or choose "Use a token
instead" and paste the local token `dev-payout-admin`. Locally the first
admins come from `admin.emails` / `admin.phones` in backend/config/config.yaml
or the same env vars.
