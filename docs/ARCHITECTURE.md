# Manmokale architecture

Anonymous voice calls between strangers, matched by gender preference, language and distance.
One Go monolith + Postgres on the backend, a Flutter app on Android.

```
 Flutter app ──REST (login, profile, stats)──▶ ┌──────────────── Go monolith ────────────────┐
     │                                         │ auth · user · i18n · safety · billing       │
     └──WebSocket /v1/ws (match + signaling)─▶ │ ws hub ─▶ matching engine ─▶ call manager   │──▶ Postgres
                                               └─────────────────────────────────────────────┘
 Phone A ◀════════ WebRTC audio (peer-to-peer, or relayed through coturn) ════════▶ Phone B
```

Audio never goes through the Go server. The server only matches people, relays WebRTC
signaling (offer/answer/ICE), and keeps the clock: the call duration in the database is measured
by the server, which is what makes it safe to bill and pay on.

## Backend packages (`backend/internal`)

| Package    | Responsibility |
|------------|----------------|
| `config`   | `config/config.yaml` + env overrides (`DATABASE_URL`, `JWT_SECRET`, `TURN_*`, `BILLING_ENABLED`, …) |
| `db`       | pgx pool, embedded SQL migrations run on startup |
| `auth`     | phone OTP (pluggable `SMSSender`), JWT access tokens |
| `user`     | profile, spoken languages, coarse location, profile photo, stats endpoint |
| `storage`  | profile photos in an S3-compatible bucket (MinIO); disabled when not configured |
| `i18n`     | languages + UI strings from `config/strings.yaml`, served with ETags |
| `matching` | in-memory queue and matching algorithm (pure Go, unit tested) |
| `call`     | call session lifecycle; on hang-up, updates stats and billing in one transaction |
| `billing`  | pricing / revenue share / earner eligibility rules + append-only ledger |
| `safety`   | block and report |
| `ws`       | WebSocket hub: one connection per user, message routing |

## Data kept in Postgres (minimum needed)

- `users`: phone (login), display name, gender, birth year, UI language, **rounded** lat/lng (~1 km), status,
  `avatar_key` (object key of the profile photo; the image itself lives in the bucket)
- `user_languages`: languages a person talks in (ordered by preference)
- `calls`: who, language, server timestamps, duration, end reason
- `user_talk_stats`: running totals (total seconds, calls, long calls, `earner_eligible_at`)
- `blocks`, `reports`
- Money (future): `wallets`, `ledger_entries` (append-only, idempotency key per entry), `payouts`

No call audio, no exact location, no contacts. The matching queue and live call sessions are in memory.

## Profile photos

`POST /v1/me/avatar` (multipart field `file`) → the backend checks the bytes are JPEG/PNG/WebP and
≤ 5 MB, stores them in the bucket under `avatars/<user>/<random>.<ext>`, records the key, deletes the
previous photo and returns the profile with `avatar_url`. `DELETE /v1/me/avatar` removes it. The app
resizes to 640 px before uploading. The bucket allows anonymous **GET** of objects (no listing), so
photos load straight from storage (`<S3_PUBLIC_URL>/<bucket>/<key>`); keys are unguessable and a new
photo gets a new key, so objects are cached as immutable. The call partner's photo comes in
`match.found` → `peer.avatar_url`. Production: bucket `manmokale-avatars` on the zshala MinIO
(`192.168.1.100:9900`, public at `https://media.zshala.com`), with its own MinIO user limited to that bucket.

## Matching

A user sends `match.request {want, languages, max_distance_km}`. The server builds a ticket from
its own copy of the profile (gender, location, blocks) plus those choices, then pairs two tickets when:

1. **Gender is mutual**: A wants B's gender and B wants A's (`any` matches all).
2. **They share a language** from the languages each picked for this session.
3. **Distance fits**: "Anywhere" searches have no distance limit, so they match immediately and
   closer people are simply preferred. "Nearby" searches start at 25 km and widen with wait time
   (`matching.radius_steps`) up to the user's cap (50 km). A user without a location can't satisfy
   a "Nearby" search but matches "Anywhere" searches right away.
4. **Not blocked** in either direction (never). **Recent partners** (last 10 calls) are skipped so people
   meet someone new: a fresh person always wins over a recent partner, but if a recent partner is
   the only one who fits they are matched right away (`recent_peer_grace` > 0 holds them back instead).

Among compatible candidates the best score wins: more common languages, same preferred language,
closer, and waited longer (fairness). The person who waited longer becomes the WebRTC caller.
Tickets expire after `max_wait` (120 s) → `match.timeout`.

**People ready to receive calls** (public profile + "take calls" on, online, not searching or busy) are
the fallback (`ws/search.go`): searchers are always paired first, and whenever a ticket finds no searcher
(on request and every tick) the best-fitting receiver is tried, by the searcher's gender preference, a
common language, their radius, blocks and recent partners; free receivers rank first, and paid ones
only if the searcher can afford a minute. The ticket is taken out of the queue (`Engine.Take`):

- free: rung at once, an ordinary direct call (`ring.outgoing/incoming` with `matched: true`);
- paid: the searcher is asked first, `match.offer {offer_id, peer, rate_per_minute}` →
  `match.offer_accept` / `match.offer_decline` (30 s, else as declined), then rung at that rate.

The receiver accepts or declines as for any direct call. Declined, missed, skipped or busy, the ticket
goes back (`Engine.Requeue`, keeping its start time) with that person in `Ticket.Skip`, and the
searcher gets `match.searching` again; `match.cancel` (or cancelling the ring) ends it all.

Scaling path: one Go process handles thousands of concurrent searchers with this O(n) scan. When needed,
shard the queue by preferred language first. If you go multi-instance, move the queue to Redis behind the
same `Engine` API and route WebSocket messages through Redis pub/sub.

## WebSocket protocol (`GET /v1/ws?token=JWT`)

Client → server: `match.request`, `match.cancel`, `signal {call_id, data}`, `call.connected {call_id}`,
`call.end {call_id}`, `ping`.

Server → client: `match.searching`, `match.found {call_id, role, peer, common_languages, ice_servers, max_seconds}`,
`match.timeout`, `match.error {code}`, `match.retry`, `signal`, `call.started`, `call.ended {duration_seconds, reason, ended_by_me}`,
`call.resumed`, `presence {online, talking, searching}` (sent on connect and whenever the numbers change; checked every 5 s), `pong`.

`GET /v1/presence` returns the same numbers without login, for the login screen.

Call flow: `match.found` → caller sends an SDP offer via `signal` → callee answers → ICE candidates both ways →
the first client to report `call.connected` starts the server clock → `call.end` (or a disconnect not followed by a
reconnect within 15 s, or running out of balance) → `call.ended` goes to both users.

## Languages (two separate concepts)

- **UI language**: the app's text. All strings live in `backend/config/strings.yaml`, keyed by language, with
  fallback to English. The app downloads and caches them, so you can edit translations or add a UI language by
  changing config and restarting. No app release needed.
- **Talk languages**: what people speak, used for matching and stored per user. Listed in the same file
  (`talk: true`). Adding one is a single config line.

## Monetization: designed in now, switched on later

Always on (from day one):
- Every finished call updates both users' `user_talk_stats` in the same transaction that closes the call.
- When an earner-gender user first reaches **≥ 10 h total talk and ≥ 1 call of ≥ 10 min**, `earner_eligible_at`
  is set. The app shows their progress on the Stats screen.

Off until `billing.enabled: true` (or `BILLING_ENABLED=true`):
- **Pre-call check**: payers (`payer_genders`, default male) need balance for `min_balance_minutes`. Their balance
  sets `max_seconds`, and the server cuts the call when it runs out.
- **Settlement** on hang-up: payer is charged `ceil(minutes) × rate_per_minute` (never more than their balance).
  If the other person is an eligible earner, they are credited `revenue_share_bps` of that charge (default 30%).
- Every money movement is a `ledger_entries` row with a unique idempotency key
  (`call:<id>:<kind>:<user>`), and `wallets.balance` is updated in the same transaction.

All rules (who pays, who earns, rate, share, thresholds) are config, not code. Still to build before charging
real money: a top-up flow (Google Play Billing for digital goods, or a payment gateway webhook that posts a `topup`
ledger entry), earner KYC and UPI details, a payout request/approval flow over the `payouts` table, and an admin panel.

## Wallet and gifts (`internal/wallet`, config `wallet:`)

- **Add money** goes through a payment `Gateway` (Razorpay-shaped): `POST /v1/wallet/orders` creates an
  order, the app opens the provider's checkout, the provider returns `payment_id` + an HMAC `signature`,
  and `POST /v1/wallet/orders/{id}/verify` checks it before crediting. A provider webhook takes the same
  path (`Service.Complete`); the ledger key `topup:<order>` makes the second one a no-op.
- The built-in **dummy** provider (`payments.provider: dummy`) is for testing: no real money. Its
  "user paid" step is `POST /v1/payments/dummy/charge`, routed only while dummy is configured; the app's
  DummyPay screen stands in for the provider's checkout. A real provider implements `Gateway` and
  replaces that screen; nothing else changes.
- **Gifts**: catalog with prices in config (name = i18n key `gift_<id>`). WS `gift.send {call_id, gift_id}`
  only during a connected call. The sender is charged at once (`gift_sent`, row in `gifts` status
  pending); both sides get `gift.sent` / `gift.received` and the app animates it. When the call ends
  the pending gifts are credited to the receiver minus `platform_cut_bps` (`gift_earning`), and the
  totals ride on `call.ended`. Gifts left pending by a crash are settled at the next start.
- **Two wallets** per user (migration 014). The deposit wallet (`wallets.balance`) holds money added
  and pays for calls, gifts and paid media. The earnings wallet (`wallets.earnings`) holds what others
  paid, minus the cut; it can't be spent, only withdrawn. `billing.WalletOf(kind)` picks the wallet
  from the entry kind (`*_earning`, `payout`, `payout_reversal` → earnings), and every ledger row
  records it in `ledger_entries.wallet`, so each wallet sums to its own entries.
- **Withdrawals** (`wallet/payout.go`, config `wallet.payouts`): `POST /v1/wallet/payouts {amount, upi_id}`
  takes the money out of the earnings wallet at once (`payout`, row in `payouts` status requested).
  The person can cancel it while still requested. The transfer is made by hand: the admin API
  (`GET /v1/admin/payouts`, `POST /v1/admin/payouts/{id} {status: processing|paid|failed, reference, note}`,
  bearer `PAYOUT_ADMIN_TOKEN`; off without one) marks it paid with the transfer's reference, or
  failed, which returns the money (`payout_reversal`). Still to come: KYC/TDS and a payout provider.

## Friends and chat (`internal/social`)

- Made during a call, and both must agree: WS `friend.request {call_id}` (the other person is whoever
  you are talking to). The first ask is `pending`; the other person gets `friend.request` and accepts by
  asking back (or `POST /v1/friends/{id}/accept` later). Both get `friend.accepted`.
- `GET /v1/friends` (friends with online, last message, unread; pending in/out), `DELETE /v1/friends/{id}`
  (decline, withdraw, unfriend), `GET|POST /v1/chats/{id}/messages`, `POST /v1/chats/{id}/read`.
  Live delivery over WS: `chat.message`, `chat.read` (read ticks), `friend.removed`.
- Text only, 1000 characters, friends only. A block deletes the friendship, which closes the chat.
- **Friend calls** (`internal/ws/ring.go`): someone who switches on "friends can call me"
  (`PUT /v1/friends/calls {open}`, `users.friend_calls`, off by default; friends get `friend.calls`) can be
  called directly. WS `friend.call {user_id}` checks friendship, the switch, online and not busy, and the
  caller's balance, then sends `ring.outgoing` / `ring.incoming`. The callee sends `ring.accept` or
  `ring.decline`, the caller `ring.cancel`; nobody answering in 30 s, or either side disconnecting, ends it
  (`ring.ended {reason}`). On accept the ring becomes an ordinary call through `call.Manager.OnMatch`
  (`match.found`, the caller sends the offer), so billing, gifts and minimizing work the same. Rings are in
  memory, like the queue.

## Paid talk (config `wallet.talk`)

- **Settings**: anyone can set a per-minute rate from `wallet.talk.rates` (or free), list themselves on
  People, and write a short intro. These are stored in `users.rate_per_minute`, `users.public_profile` and
  `users.bio`, and set with `PUT /v1/me/talk`. "Take calls" (`users.friend_calls`) is the one availability
  switch for both friends and People.
- **People** (`GET /v1/people`, `internal/social/people.go`): lists public, active profiles that aren't
  blocked either way. Each entry has `online` and `available` (online and taking calls); the ones you can
  call now come first.
- **Who can ring**: `friend.call` reaches a friend, or anyone with a public profile.
- **The rate is fixed when ringing starts**: the callee's rate goes into the ring (`rate_per_minute` on
  `ring.outgoing` / `ring.incoming`). The caller must already have one minute's worth.
- **Payment**: on accept, `matching.Match{Rate, Payer}` makes it a paid call. `calls.rate_per_minute` and
  `calls.payer_id` are stored, so a restored call keeps billing.
- **Per-minute billing** (`call.Manager.bill` → `wallet.ChargeMinute`):
  - Minute 1 is charged when audio connects, and each later minute as it starts.
  - The payer gets `talk_charge -rate`. The callee gets `talk_earning`, which is the rate minus
    `platform_cut_bps`.
  - The idempotency key `talk:<call>:<n>` makes a retry, or a catch-up after a restart, a no-op.
  - Both sides get `call.billing`: the payer's message carries `balance` and `paid_until`, the callee's
    carries `earned`.
  - If the payer can't pay the next minute, the call ends with `balance_exhausted`.
  - Topping up or sending gifts during the call takes effect at the next minute.
- **Exclusions and display**:
  - Paid calls skip the per-gender `billing:` settlement.
  - Stranger calls from "Find someone" are always free.
  - `call.ended` adds `talk_minutes`, `talk_spent` and `talk_earned`.
  - Wallet history groups a call's minutes into one line.

## Profiles and stories (`internal/social/people.go`, `stories.go`)

- **Profile page**: `GET /v1/users/{id}/profile` returns the profile and live stories. It's open to anyone
  when the profile is public, and to friends always; otherwise `403 profile_private` (blocked users too).
  People cards and a chat's header open it.
- **Stories** are photos, gone after `StoryTTL` (24 h). There are at most `MaxStories` (20) live per person.
  - `POST /v1/me/stories` uploads a photo (multipart `file`). The bucket and limits match profile photos;
    the key is `stories/<user>/<random>`.
  - `GET /v1/me/stories` returns my stories with a view count on each; `DELETE /v1/me/stories/{id}`
    removes one.
  - `POST /v1/stories/{id}/seen` records a view in `story_views`. That drives the unseen ring
    (`unseen_stories` on People and the profile) and the owner's count.
  - `RunStoryExpiry` deletes expired rows and their photos every 5 minutes.

## Safety and compliance (do before public launch)

- **18+ only**: a self-declared birth year is not enough at scale. Add stronger age checks, act fast on
  `underage` reports, and auto-suspend after repeated reports (`users.status`).
- **Moderation**: a review queue for `reports`; `users.status = suspended|banned` already blocks matching.
- **Paid-companionship apps get scrutiny** from Google Play and regulators. Write clear content rules, ban sexual
  content, and keep the reporting flow prominent.
- **Payments in India**: Play Billing policy for in-app purchases, KYC and TDS on payouts to earners, and the DPDP
  Act for personal data (consent screen, data deletion endpoint).
- **OTP**: replace `LogSender` with a real SMS provider and set `OTP_DEV_MODE=false` (the server refuses to start
  in `prod` with dev OTP on). Add per-IP rate limits at the reverse proxy.

## Known limitations of this first version

- Single instance: the queue, live calls and OTPs are in memory. A restart drops searches and marks open calls
  `failed` (users just search again).
- No push notifications or background calling: calls happen while the app is open.
- No TLS in the app config by default. Put the backend behind HTTPS (Caddy/Nginx) and build the app with an
  `https://` URL.
