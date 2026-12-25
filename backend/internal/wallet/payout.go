package wallet

import (
	"context"
	"errors"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

var (
	ErrBadUPI          = errors.New("bad_upi_id")
	ErrPayoutNotFound  = errors.New("payout_not_found")
	ErrPayoutFinalized = errors.New("payout_finalized")
	ErrBadStatus       = errors.New("bad_status")
)

// A UPI id (VPA): handle@bank.
var upiRe = regexp.MustCompile(`^[a-zA-Z0-9._-]{2,256}@[a-zA-Z][a-zA-Z0-9.-]{1,63}$`)

// Payout is one withdrawal from the earnings wallet.
type Payout struct {
	ID          int64      `json:"id"`
	Amount      int64      `json:"amount"`
	Status      string     `json:"status"` // requested, processing, paid, failed, cancelled
	UPI         string     `json:"upi_id"`
	Reference   string     `json:"reference,omitempty"` // the transfer's reference once paid
	Note        string     `json:"note,omitempty"`      // why it failed
	RequestedAt time.Time  `json:"requested_at"`
	ProcessedAt *time.Time `json:"processed_at,omitempty"`
	// Admin list only.
	UserID string `json:"user_id,omitempty"`
	Name   string `json:"display_name,omitempty"`
	Phone  string `json:"phone,omitempty"`
}

// open: the money is held and not yet paid out.
func open(status string) bool { return status == "requested" || status == "processing" }

// RequestPayout takes amount out of the earnings wallet at once and records a
// withdrawal to upi, to be paid by hand. Returns it and the earnings left.
func (s *Service) RequestPayout(ctx context.Context, userID string, amount int64, upi string) (*Payout, int64, error) {
	if !s.Cfg().Enabled || !s.Cfg().Payouts.Enabled {
		return nil, 0, ErrDisabled
	}
	upi = strings.TrimSpace(upi)
	if !upiRe.MatchString(upi) {
		return nil, 0, ErrBadUPI
	}
	if amount < s.Cfg().Payouts.MinAmount || amount%PaisePerCoin != 0 {
		return nil, 0, ErrBadAmount
	}
	var p *Payout
	var left int64
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		bal, err := billing.EarningsTx(ctx, tx, userID)
		if err != nil {
			return err
		}
		if bal < amount {
			return ErrInsufficientFunds
		}
		p = &Payout{Amount: amount, Status: "requested", UPI: upi}
		if err := tx.QueryRow(ctx, `
			INSERT INTO payouts (user_id, amount, method, upi_id) VALUES ($1, $2, 'upi', $3)
			RETURNING id, requested_at`, userID, amount, upi).Scan(&p.ID, &p.RequestedAt); err != nil {
			return err
		}
		left = bal - amount
		return billing.Post(ctx, tx, userID, nil, "payout", -amount, payoutKey(p.ID, ""),
			map[string]any{"payout_id": p.ID, "upi_id": upi})
	})
	if err != nil {
		return nil, 0, err
	}
	return p, left, nil
}

// Payouts lists a user's withdrawals, newest first.
func (s *Service) Payouts(ctx context.Context, userID string, limit int) ([]Payout, error) {
	return s.payouts(ctx, `p.user_id = $1`, "DESC", limit, userID)
}

// OpenPayouts lists withdrawals of a status for the admin ("" = all still
// to be paid), oldest first (first asked, first paid), with who asked.
func (s *Service) OpenPayouts(ctx context.Context, status string, limit int) ([]Payout, error) {
	if status == "" {
		return s.payouts(ctx, `p.status IN ('requested','processing')`, "ASC", limit)
	}
	return s.payouts(ctx, `p.status = $1`, "ASC", limit, status)
}

// payouts runs the shared query; where and order (ASC/DESC by request time)
// are constants from the callers, never user input.
func (s *Service) payouts(ctx context.Context, where, order string, limit int, args ...any) ([]Payout, error) {
	rows, err := s.Pool.Query(ctx, `
		SELECT p.id, p.amount, p.status, p.upi_id, COALESCE(p.reference, ''), p.note, p.requested_at, p.processed_at,
		       p.user_id, u.display_name, COALESCE(u.phone, '')
		FROM payouts p JOIN users u ON u.id = p.user_id
		WHERE `+where+`
		ORDER BY p.requested_at `+order+`, p.id `+order+`
		LIMIT `+strconv.Itoa(limit), args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Payout{}
	for rows.Next() {
		var p Payout
		if err := rows.Scan(&p.ID, &p.Amount, &p.Status, &p.UPI, &p.Reference, &p.Note, &p.RequestedAt, &p.ProcessedAt,
			&p.UserID, &p.Name, &p.Phone); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

// CancelPayout lets someone take back a withdrawal nobody has started on;
// the money returns to their earnings wallet. Returns the earnings after.
func (s *Service) CancelPayout(ctx context.Context, userID string, id int64) (int64, error) {
	var left int64
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		var amount int64
		var status string
		err := tx.QueryRow(ctx, `SELECT amount, status FROM payouts WHERE id=$1 AND user_id=$2 FOR UPDATE`, id, userID).
			Scan(&amount, &status)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrPayoutNotFound
		} else if err != nil {
			return err
		}
		if status != "requested" {
			return ErrPayoutFinalized
		}
		if err := s.finish(ctx, tx, userID, id, amount, "cancelled", "", ""); err != nil {
			return err
		}
		left, err = billing.EarningsTx(ctx, tx, userID)
		return err
	})
	return left, err
}

// SetPayoutStatus is the admin's: processing (being transferred), paid (with
// the transfer's reference) or failed (with a note; the money returns to the
// earnings wallet). Paid, failed and cancelled are final.
func (s *Service) SetPayoutStatus(ctx context.Context, id int64, status, reference, note string) (*Payout, error) {
	switch status {
	case "processing", "paid", "failed":
	default:
		return nil, ErrBadStatus
	}
	err := pgx.BeginFunc(ctx, s.Pool, func(tx pgx.Tx) error {
		var userID, cur string
		var amount int64
		err := tx.QueryRow(ctx, `SELECT user_id, amount, status FROM payouts WHERE id=$1 FOR UPDATE`, id).
			Scan(&userID, &amount, &cur)
		if errors.Is(err, pgx.ErrNoRows) {
			return ErrPayoutNotFound
		} else if err != nil {
			return err
		}
		if !open(cur) {
			return ErrPayoutFinalized
		}
		if status == "processing" {
			_, err := tx.Exec(ctx, `UPDATE payouts SET status='processing' WHERE id=$1`, id)
			return err
		}
		return s.finish(ctx, tx, userID, id, amount, status, reference, note)
	})
	if err != nil {
		return nil, err
	}
	ps, err := s.payouts(ctx, `p.id = $1`, "ASC", 1, id)
	if err != nil || len(ps) == 0 {
		return nil, err
	}
	return &ps[0], nil
}

// finish closes an open withdrawal; failed and cancelled ones return the
// money to the earnings wallet.
func (s *Service) finish(ctx context.Context, tx pgx.Tx, userID string, id, amount int64, status, reference, note string) error {
	if _, err := tx.Exec(ctx, `
		UPDATE payouts SET status=$2, reference=NULLIF($3, ''), note=$4, processed_at=now() WHERE id=$1`,
		id, status, strings.TrimSpace(reference), strings.TrimSpace(note)); err != nil {
		return err
	}
	if status == "paid" {
		return nil
	}
	return billing.Post(ctx, tx, userID, nil, "payout_reversal", amount, payoutKey(id, "reversal"),
		map[string]any{"payout_id": id, "status": status})
}

func payoutKey(id int64, suffix string) string {
	k := "payout:" + strconv.FormatInt(id, 10)
	if suffix != "" {
		k += ":" + suffix
	}
	return k
}
