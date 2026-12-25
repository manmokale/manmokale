# Preetoo admin

A separate Flutter web app for running Preetoo: dashboard, users and reports
(suspend, ban, reactivate), payouts (mark paid with the UPI reference, or
failed) and live rooms (end one).

It is served at **https://preetoo.com/admin/**, from the same web image as
the app (CI builds it with `--base-href /admin/`). Being on the same site, it
uses the Preetoo app's own sign-in: sign in to Preetoo with an admin account,
then open /admin.

## Making someone an admin

Admins are accounts with `users.is_admin = true`, set by hand in Postgres:

```sql
UPDATE users SET is_admin = true WHERE phone = '+91XXXXXXXXXX';
-- or: WHERE email = 'someone@example.com';
```

Every admin API call checks the flag, so removing it takes effect at once.
Everyone else gets 404 from `/v1/admin/*`. Scripts can still use the bearer
token `PAYOUT_ADMIN_TOKEN` (empty in production unless you set one).

## Run locally

```bash
make admin    # local backend + this app in Chrome on http://localhost:5060
```

It runs on its own port there, so it can't see the app's sign-in: on its
sign-in page choose "Use a token instead" and paste the local token
`dev-payout-admin` (or a real admin's token).
