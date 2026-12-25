// Package call owns the life of a call: matched -> active -> ended/failed.
// Server timestamps are the source of truth for duration, stats and billing.
package call

import (
	"context"
	"fmt"
	"github.com/pavanyewale/manmokale/backend/internal/live"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/billing"
)

type Repo struct {
	Pool    *pgxpool.Pool
	Billing *live.Value[billing.Config]
}

// Create records a new call; payer is "" for a free call.
func (r *Repo) Create(ctx context.Context, id, callerID, calleeID, lang string, at time.Time, rate int64, payer string, video bool) error {
	var payerID *string
	if payer != "" {
		payerID = &payer
	}
	_, err := r.Pool.Exec(ctx, `INSERT INTO calls (id, caller_id, callee_id, language, matched_at, rate_per_minute, payer_id, video)
		VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`, id, callerID, calleeID, lang, at, rate, payerID, video)
	return err
}

// SetVideo records that a call was switched to video, and its rate from now
// (so a restart keeps charging the video rate).
func (r *Repo) SetVideo(ctx context.Context, id string, rate int64) error {
	_, err := r.Pool.Exec(ctx, `UPDATE calls SET video=true, rate_per_minute=$2 WHERE id=$1`, id, rate)
	return err
}

func (r *Repo) MarkStarted(ctx context.Context, id string, at time.Time) error {
	_, err := r.Pool.Exec(ctx, `UPDATE calls SET status='active', started_at=$2 WHERE id=$1 AND status='matched'`, id, at)
	return err
}

// FailOrphans closes calls a previous process left still connecting
// (crash/restart). Connected calls are not touched: Manager.Restore picks
// them up, since their audio is peer-to-peer and survives a restart.
func (r *Repo) FailOrphans(ctx context.Context) (int64, error) {
	tag, err := r.Pool.Exec(ctx, `UPDATE calls SET status='failed', ended_at=now(), end_reason='server_restart'
		WHERE status = 'matched'`)
	return tag.RowsAffected(), err
}

// ActiveCall is a connected call left open by a previous process.
type ActiveCall struct {
	ID        string
	A, B      Participant
	StartedAt time.Time
	Rate      int64
	Payer     string // "" = free call
}

func (r *Repo) ActiveCalls(ctx context.Context) ([]ActiveCall, error) {
	rows, err := r.Pool.Query(ctx, `
		SELECT c.id, c.caller_id, COALESCE(ua.gender, ''), c.callee_id, COALESCE(ub.gender, ''), c.started_at,
		       c.rate_per_minute, COALESCE(c.payer_id::text, '')
		FROM calls c JOIN users ua ON ua.id = c.caller_id JOIN users ub ON ub.id = c.callee_id
		WHERE c.status = 'active' AND c.started_at IS NOT NULL`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []ActiveCall
	for rows.Next() {
		var c ActiveCall
		if err := rows.Scan(&c.ID, &c.A.UserID, &c.A.Gender, &c.B.UserID, &c.B.Gender, &c.StartedAt,
			&c.Rate, &c.Payer); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

type Participant struct {
	UserID string
	Gender string
}

type EndParams struct {
	CallID          string
	A, B            Participant
	EndedAt         time.Time
	DurationSeconds int64 // 0 if audio never connected
	Reason          string
	EndedBy         *string
	LongCallSeconds int
	// A paid call was charged minute by minute already: no per-gender billing.
	Paid bool
}

// End closes the call and, in the same transaction, updates both users' talk
// stats, marks newly eligible earners, and posts billing entries (if enabled).
// Ending an already-ended call is a no-op.
func (r *Repo) End(ctx context.Context, p EndParams) error {
	return pgx.BeginFunc(ctx, r.Pool, func(tx pgx.Tx) error {
		status := "ended"
		if p.DurationSeconds <= 0 {
			status = "failed"
		}
		tag, err := tx.Exec(ctx, `UPDATE calls SET status=$2, ended_at=$3, duration_seconds=$4, end_reason=$5, ended_by=$6
			WHERE id=$1 AND status IN ('matched','active')`, p.CallID, status, p.EndedAt, p.DurationSeconds, p.Reason, p.EndedBy)
		if err != nil {
			return err
		}
		if tag.RowsAffected() == 0 || p.DurationSeconds <= 0 {
			return nil
		}

		long := 0
		if p.DurationSeconds >= int64(p.LongCallSeconds) {
			long = 1
		}
		parties := [2]billing.Party{}
		for i, u := range []Participant{p.A, p.B} {
			var s billing.Stats
			var eligibleAt *time.Time
			err := tx.QueryRow(ctx, `
				INSERT INTO user_talk_stats (user_id, total_seconds, calls_count, long_calls_count, longest_call_seconds)
				VALUES ($1, $2::bigint, 1, $3::int, $2::int)
				ON CONFLICT (user_id) DO UPDATE SET
					total_seconds = user_talk_stats.total_seconds + EXCLUDED.total_seconds,
					calls_count = user_talk_stats.calls_count + 1,
					long_calls_count = user_talk_stats.long_calls_count + EXCLUDED.long_calls_count,
					longest_call_seconds = GREATEST(user_talk_stats.longest_call_seconds, EXCLUDED.longest_call_seconds),
					updated_at = now()
				RETURNING total_seconds, long_calls_count, earner_eligible_at`,
				u.UserID, p.DurationSeconds, long).Scan(&s.TotalSeconds, &s.LongCallsCount, &eligibleAt)
			if err != nil {
				return fmt.Errorf("update stats: %w", err)
			}
			eligible := eligibleAt != nil
			if !eligible && r.Billing.Get().Eligible(u.Gender, s) {
				if _, err := tx.Exec(ctx, `UPDATE user_talk_stats SET earner_eligible_at=now() WHERE user_id=$1`, u.UserID); err != nil {
					return err
				}
				eligible = true
			}
			parties[i] = billing.Party{UserID: u.UserID, Gender: u.Gender, Eligible: eligible}
		}

		if !r.Billing.Get().Enabled || p.Paid {
			return nil
		}
		for i := range parties {
			if r.Billing.Get().IsPayer(parties[i].Gender) {
				if parties[i].Balance, err = billing.BalanceTx(ctx, tx, parties[i].UserID); err != nil {
					return err
				}
			}
		}
		callID := p.CallID
		for _, e := range r.Billing.Get().Settle(p.DurationSeconds, parties[0], parties[1]) {
			key := fmt.Sprintf("call:%s:%s:%s", p.CallID, e.Kind, e.UserID)
			meta := map[string]any{"duration_seconds": p.DurationSeconds, "rate_per_minute": r.Billing.Get().RatePerMinute}
			if err := billing.Post(ctx, tx, e.UserID, &callID, e.Kind, e.Amount, key, meta); err != nil {
				return err
			}
		}
		return nil
	})
}
