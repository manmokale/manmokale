-- Two wallets per user. The deposit wallet (wallets.balance) holds money
-- added through the payment gateway and pays for calls, gifts and paid
-- media. The earnings wallet (wallets.earnings) holds what others paid you,
-- minus the platform cut; it can't be spent, only withdrawn.
--
-- Every ledger entry names the wallet it moved, and each wallet's balance is
-- the sum of its entries.

ALTER TABLE wallets ADD COLUMN IF NOT EXISTS earnings bigint NOT NULL DEFAULT 0;

ALTER TABLE ledger_entries ADD COLUMN IF NOT EXISTS wallet text NOT NULL DEFAULT 'deposit';
ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_wallet_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_wallet_check CHECK (wallet IN ('deposit','earnings'));

-- A withdrawal that fails or is cancelled returns to the earnings wallet.
ALTER TABLE ledger_entries DROP CONSTRAINT IF EXISTS ledger_entries_kind_check;
ALTER TABLE ledger_entries ADD CONSTRAINT ledger_entries_kind_check CHECK (kind IN
    ('topup','call_charge','call_earning','payout','payout_reversal','refund','adjustment',
     'gift_sent','gift_earning','talk_charge','talk_earning','media_purchase','media_earning'));

UPDATE ledger_entries SET wallet = 'earnings'
WHERE kind IN ('call_earning','gift_earning','talk_earning','media_earning','payout');

-- Split the balances held so far, which mixed both. What someone earned
-- moves to the earnings wallet, up to their balance; if they had already
-- spent some of it, that part stays spent and an adjustment pair moves it
-- across in the ledger, so each wallet still sums to its entries.
CREATE TEMP TABLE wallet_split ON COMMIT DROP AS
SELECT user_id, balance, earned, LEAST(GREATEST(balance, 0), GREATEST(earned, 0)) AS moved
FROM (
    SELECT w.user_id, w.balance,
           COALESCE((SELECT sum(l.amount) FROM ledger_entries l
                     WHERE l.user_id = w.user_id AND l.wallet = 'earnings'), 0) AS earned
    FROM wallets w
) s;

UPDATE wallets w SET earnings = s.moved, balance = w.balance - s.moved
FROM wallet_split s WHERE s.user_id = w.user_id AND s.moved <> 0;

INSERT INTO ledger_entries (user_id, kind, wallet, amount, balance_after, idempotency_key, metadata)
SELECT user_id, 'adjustment', 'earnings', moved - earned, moved,
       'split014:' || user_id || ':earnings', '{"reason":"wallet_split"}'
FROM wallet_split WHERE earned <> moved;

INSERT INTO ledger_entries (user_id, kind, wallet, amount, balance_after, idempotency_key, metadata)
SELECT user_id, 'adjustment', 'deposit', earned - moved, balance - moved,
       'split014:' || user_id || ':deposit', '{"reason":"wallet_split"}'
FROM wallet_split WHERE earned <> moved;

ALTER TABLE wallets DROP CONSTRAINT IF EXISTS wallets_earnings_check;
ALTER TABLE wallets ADD CONSTRAINT wallets_earnings_check CHECK (earnings >= 0);

-- Withdrawals: the money leaves the earnings wallet when requested, and is
-- paid out by hand to the UPI id given (status paid, with the transfer's
-- reference), or returned (failed / cancelled).
ALTER TABLE payouts ADD COLUMN IF NOT EXISTS upi_id text NOT NULL DEFAULT '';
ALTER TABLE payouts ADD COLUMN IF NOT EXISTS note text NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS payouts_open_idx ON payouts(requested_at) WHERE status IN ('requested','processing');
