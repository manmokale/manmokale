// Package admin is the API behind the admin app (admin.preetoo.com):
// dashboard figures, users and reports, live rooms. Payouts reuse the
// wallet's admin handlers. Every route needs an admin account (users.is_admin)
// or, for scripts, the payouts admin token.
package admin

import (
	"context"
	"crypto/subtle"
	"errors"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/pavanyewale/manmokale/backend/internal/auth"
	"github.com/pavanyewale/manmokale/backend/internal/httpx"
	"github.com/pavanyewale/manmokale/backend/internal/rooms"
	"github.com/pavanyewale/manmokale/backend/internal/storage"
)

// Live is what the server knows only in memory.
type Live struct {
	IsOnline    func(userID string) bool
	Online      func() int
	ActiveCalls func() int
	Searching   func() int
}

type Handler struct {
	Pool    *pgxpool.Pool
	Tokens  auth.Tokens
	Blocked *auth.Blocklist
	Kick    func(userID string)
	Rooms   *rooms.Service
	Store   *storage.Store // photos and media to remove with an account (nil = none)
	Live    Live
	// ScriptToken (the payouts admin token) also opens the API; "" = off.
	ScriptToken string
	AvatarBase  string
	// Accounts that are always admins (config): emails (any case) and phones.
	Emails []string
	Phones []string
}

// listed reports whether the account is one config names as an admin.
func (h *Handler) listed(email, phone string) bool {
	for _, e := range h.Emails {
		if email != "" && strings.EqualFold(e, email) {
			return true
		}
	}
	for _, p := range h.Phones {
		if phone != "" && p == phone {
			return true
		}
	}
	return false
}

// Guard lets in admins (and the script token) and answers 404 to anyone
// else, so the admin API doesn't show it exists.
func (h *Handler) Guard(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got := auth.TokenFromRequest(r)
		if h.ScriptToken != "" && subtle.ConstantTimeCompare([]byte(got), []byte(h.ScriptToken)) == 1 {
			next.ServeHTTP(w, r)
			return
		}
		uid, err := h.Tokens.Verify(got)
		if err != nil {
			httpx.Error(w, http.StatusNotFound, "not_found", "not found")
			return
		}
		var isAdmin, active bool
		var email, phone string
		err = h.Pool.QueryRow(r.Context(), `
			SELECT is_admin, status='active', COALESCE(email,''), COALESCE(phone,'')
			FROM users WHERE id=$1`, uid).Scan(&isAdmin, &active, &email, &phone)
		if err != nil || !active {
			httpx.Error(w, http.StatusNotFound, "not_found", "not found")
			return
		}
		if !isAdmin && h.listed(email, phone) {
			// A first admin named in config: record it, so lists show it.
			if _, err := h.Pool.Exec(r.Context(), `UPDATE users SET is_admin=true WHERE id=$1`, uid); err != nil {
				httpx.Internal(w, r, err)
				return
			}
			isAdmin = true
		}
		if !isAdmin {
			httpx.Error(w, http.StatusNotFound, "not_found", "not found")
			return
		}
		next.ServeHTTP(w, r.WithContext(httpx.WithUserID(r.Context(), uid)))
	})
}

// Me: GET /v1/admin/me: who is signed in to the admin app.
func (h *Handler) Me(w http.ResponseWriter, r *http.Request) {
	uid := httpx.UserID(r.Context())
	var name string
	if uid != "" {
		_ = h.Pool.QueryRow(r.Context(), `SELECT display_name FROM users WHERE id=$1`, uid).Scan(&name)
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"id": uid, "display_name": name})
}

// Stats: GET /v1/admin/stats: the dashboard. Money is in paise.
func (h *Handler) Stats(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	now := time.Now()
	periods := map[string]time.Time{
		"24h": now.Add(-24 * time.Hour),
		"7d":  now.Add(-7 * 24 * time.Hour),
		"30d": now.Add(-30 * 24 * time.Hour),
	}
	signups, topups, revenue := map[string]int64{}, map[string]int64{}, map[string]int64{}
	for name, since := range periods {
		var s, t, rev int64
		err := h.Pool.QueryRow(ctx, `
			SELECT
			  (SELECT count(*) FROM users WHERE created_at > $1),
			  (SELECT COALESCE(sum(amount), 0) FROM payment_orders WHERE status='paid' AND paid_at > $1),
			  -- What people spent on each other minus what the receivers got:
			  -- the platform's cut. Top-ups, payouts and corrections aren't spending.
			  (SELECT COALESCE(-sum(amount), 0) FROM ledger_entries
			    WHERE created_at > $1 AND kind NOT IN ('topup','payout','refund','adjustment'))`, since).
			Scan(&s, &t, &rev)
		if err != nil {
			httpx.Internal(w, r, err)
			return
		}
		signups[name], topups[name], revenue[name] = s, t, rev
	}
	var users, banned, liveRooms, inRooms, openReports, payoutCount, payoutSum int64
	err := h.Pool.QueryRow(ctx, `
		SELECT
		  (SELECT count(*) FROM users WHERE display_name <> ''),
		  (SELECT count(*) FROM users WHERE status <> 'active'),
		  (SELECT count(*) FROM rooms WHERE status='live'),
		  (SELECT count(*) FROM room_members m JOIN rooms r ON r.id=m.room_id WHERE r.status='live' AND m.present),
		  (SELECT count(*) FROM reports WHERE status='open'),
		  (SELECT count(*) FROM payouts WHERE status IN ('requested','processing')),
		  (SELECT COALESCE(sum(amount), 0) FROM payouts WHERE status IN ('requested','processing'))`).
		Scan(&users, &banned, &liveRooms, &inRooms, &openReports, &payoutCount, &payoutSum)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	call := func(f func() int) int {
		if f == nil {
			return 0
		}
		return f()
	}
	httpx.JSON(w, http.StatusOK, map[string]any{
		"users":             users,
		"suspended":         banned,
		"signups":           signups,
		"topups":            topups,
		"revenue":           revenue,
		"online":            call(h.Live.Online),
		"in_calls":          call(h.Live.ActiveCalls) * 2,
		"searching":         call(h.Live.Searching),
		"live_rooms":        liveRooms,
		"in_rooms":          inRooms,
		"open_reports":      openReports,
		"payouts_pending":   payoutCount,
		"payouts_pending_n": payoutSum,
	})
}

// User is one row of the users list.
type User struct {
	ID          string    `json:"id"`
	DisplayName string    `json:"display_name"`
	Phone       string    `json:"phone"`
	Email       string    `json:"email"`
	Gender      string    `json:"gender"`
	Age         int       `json:"age"`
	Status      string    `json:"status"`
	Admin       bool      `json:"is_admin"`
	Public      bool      `json:"public_profile"`
	AvatarURL   string    `json:"avatar_url,omitempty"`
	CreatedAt   time.Time `json:"created_at"`
	OpenReports int       `json:"open_reports"`
	Balance     int64     `json:"balance"`
	Earnings    int64     `json:"earnings"`
	Online      bool      `json:"online"`
}

const userCols = `u.id, u.display_name, COALESCE(u.phone,''), COALESCE(u.email,''), COALESCE(u.gender,''),
	COALESCE(u.birth_year,0), u.status, u.is_admin, u.public_profile, u.avatar_key, u.created_at,
	(SELECT count(*) FROM reports rp WHERE rp.reported_id=u.id AND rp.status='open'),
	COALESCE(w.balance,0), COALESCE(w.earnings,0)`

func (h *Handler) scanUser(row pgx.Row, online func(string) bool) (User, error) {
	var u User
	var birth int
	var avatar *string
	err := row.Scan(&u.ID, &u.DisplayName, &u.Phone, &u.Email, &u.Gender, &birth, &u.Status, &u.Admin,
		&u.Public, &avatar, &u.CreatedAt, &u.OpenReports, &u.Balance, &u.Earnings)
	if err != nil {
		return u, err
	}
	if birth > 0 {
		u.Age = time.Now().Year() - birth
	}
	if avatar != nil && *avatar != "" && h.AvatarBase != "" {
		u.AvatarURL = h.AvatarBase + *avatar
	}
	if online != nil {
		u.Online = online(u.ID)
	}
	return u, nil
}

// Users: GET /v1/admin/users?q=<name, phone, email or id>&status=&reported=1
// Newest first, at most 100.
func (h *Handler) Users(w http.ResponseWriter, r *http.Request) {
	q := strings.TrimSpace(r.URL.Query().Get("q"))
	status := r.URL.Query().Get("status")
	reported := r.URL.Query().Get("reported") == "1"
	rows, err := h.Pool.Query(r.Context(), `
		SELECT `+userCols+`
		FROM users u LEFT JOIN wallets w ON w.user_id = u.id
		WHERE ($1 = '' OR u.display_name ILIKE '%' || $1 || '%' OR u.phone LIKE '%' || $1 || '%'
		       OR u.email ILIKE '%' || $1 || '%' OR u.id::text = $1)
		  AND ($2 = '' OR u.status = $2)
		  AND (NOT $3 OR EXISTS (SELECT 1 FROM reports rp WHERE rp.reported_id=u.id AND rp.status='open'))
		ORDER BY u.created_at DESC
		LIMIT 100`, q, status, reported)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	defer rows.Close()
	out := []User{}
	for rows.Next() {
		u, err := h.scanUser(rows, h.online)
		if err != nil {
			httpx.Internal(w, r, err)
			return
		}
		out = append(out, u)
	}
	if err := rows.Err(); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"users": out})
}

func (h *Handler) online(id string) bool {
	return h.Live.IsOnline != nil && h.Live.IsOnline(id)
}

// Report is one report, with both people's names.
type Report struct {
	ID           int64     `json:"id"`
	Reason       string    `json:"reason"`
	Details      string    `json:"details"`
	Status       string    `json:"status"`
	CreatedAt    time.Time `json:"created_at"`
	ReporterID   string    `json:"reporter_id"`
	ReporterName string    `json:"reporter_name"`
	ReportedID   string    `json:"reported_id"`
	ReportedName string    `json:"reported_name"`
	CallID       string    `json:"call_id,omitempty"`
}

func (h *Handler) reports(ctx context.Context, where string, args ...any) ([]Report, error) {
	rows, err := h.Pool.Query(ctx, `
		SELECT rp.id, rp.reason, rp.details, rp.status, rp.created_at,
		       a.id, a.display_name, b.id, b.display_name, COALESCE(rp.call_id::text, '')
		FROM reports rp JOIN users a ON a.id = rp.reporter_id JOIN users b ON b.id = rp.reported_id
		WHERE `+where+`
		ORDER BY rp.created_at DESC
		LIMIT 200`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Report{}
	for rows.Next() {
		var rp Report
		if err := rows.Scan(&rp.ID, &rp.Reason, &rp.Details, &rp.Status, &rp.CreatedAt,
			&rp.ReporterID, &rp.ReporterName, &rp.ReportedID, &rp.ReportedName, &rp.CallID); err != nil {
			return nil, err
		}
		out = append(out, rp)
	}
	return out, rows.Err()
}

// UserDetail: GET /v1/admin/users/{id}: the account, its numbers, the
// reports against it and its latest money movements.
func (h *Handler) UserDetail(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	id := chi.URLParam(r, "id")
	u, err := h.scanUser(h.Pool.QueryRow(ctx, `
		SELECT `+userCols+` FROM users u LEFT JOIN wallets w ON w.user_id = u.id
		WHERE u.id::text = $1`, id), h.online)
	if errors.Is(err, pgx.ErrNoRows) {
		httpx.Error(w, http.StatusNotFound, "user_not_found", "no such user")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	var bio string
	var langs, topics []string
	var rate, videoRate int64
	var talkSeconds, calls, reportsMade int64
	err = h.Pool.QueryRow(ctx, `
		SELECT u.bio, u.rate_per_minute, u.video_rate_per_minute, u.topics,
		       COALESCE((SELECT array_agg(lang_code ORDER BY position) FROM user_languages WHERE user_id=u.id), '{}'),
		       COALESCE((SELECT total_seconds FROM user_talk_stats WHERE user_id=u.id), 0),
		       COALESCE((SELECT calls_count FROM user_talk_stats WHERE user_id=u.id), 0),
		       (SELECT count(*) FROM reports WHERE reporter_id=u.id)
		FROM users u WHERE u.id=$1`, u.ID).
		Scan(&bio, &rate, &videoRate, &topics, &langs, &talkSeconds, &calls, &reportsMade)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	against, err := h.reports(ctx, "rp.reported_id = $1", u.ID)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	type entry struct {
		Kind      string    `json:"kind"`
		Wallet    string    `json:"wallet"`
		Amount    int64     `json:"amount"`
		CreatedAt time.Time `json:"created_at"`
	}
	ledger := []entry{}
	rows, err := h.Pool.Query(ctx, `
		SELECT kind, wallet, amount, created_at FROM ledger_entries
		WHERE user_id=$1 ORDER BY created_at DESC LIMIT 30`, u.ID)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	for rows.Next() {
		var e entry
		if err := rows.Scan(&e.Kind, &e.Wallet, &e.Amount, &e.CreatedAt); err != nil {
			rows.Close()
			httpx.Internal(w, r, err)
			return
		}
		ledger = append(ledger, e)
	}
	rows.Close()
	httpx.JSON(w, http.StatusOK, map[string]any{
		"user": u, "bio": bio, "languages": langs, "topics": topics,
		"rate_per_minute": rate, "video_rate_per_minute": videoRate,
		"talk_seconds": talkSeconds, "calls": calls, "reports_made": reportsMade,
		"reports": against, "ledger": ledger,
	})
}

// SetStatus: POST /v1/admin/users/{id}/status {status: active|suspended|banned}.
// A suspended or banned account is signed out and can't sign in again.
func (h *Handler) SetStatus(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Status string `json:"status"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if req.Status != "active" && req.Status != "suspended" && req.Status != "banned" {
		httpx.Error(w, http.StatusBadRequest, "bad_status", "status must be active, suspended or banned")
		return
	}
	id := chi.URLParam(r, "id")
	if id == httpx.UserID(r.Context()) {
		httpx.Error(w, http.StatusBadRequest, "not_yourself", "you can't change your own account")
		return
	}
	var uid string
	err := h.Pool.QueryRow(r.Context(),
		`UPDATE users SET status=$2, updated_at=now() WHERE id::text=$1 AND status <> 'deleted' RETURNING id`, id, req.Status).Scan(&uid)
	if errors.Is(err, pgx.ErrNoRows) {
		httpx.Error(w, http.StatusNotFound, "user_not_found", "no such user")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	h.Blocked.Set(uid, req.Status != "active")
	if req.Status != "active" && h.Kick != nil {
		h.Kick(uid)
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"id": uid, "status": req.Status})
}

// SetAdmin: POST /v1/admin/users/{id}/admin {admin: bool}: make someone an
// admin or take it away. Not for yourself, nor for an admin config names.
func (h *Handler) SetAdmin(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Admin bool `json:"admin"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	id := chi.URLParam(r, "id")
	if id == httpx.UserID(r.Context()) {
		httpx.Error(w, http.StatusBadRequest, "not_yourself", "you can't change your own account")
		return
	}
	var email, phone, status string
	err := h.Pool.QueryRow(r.Context(),
		`SELECT COALESCE(email,''), COALESCE(phone,''), status FROM users WHERE id::text=$1`, id).Scan(&email, &phone, &status)
	if errors.Is(err, pgx.ErrNoRows) {
		httpx.Error(w, http.StatusNotFound, "user_not_found", "no such user")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	if !req.Admin && h.listed(email, phone) {
		httpx.Error(w, http.StatusBadRequest, "admin_in_config", "this admin is set in the server config")
		return
	}
	if req.Admin && status != "active" {
		httpx.Error(w, http.StatusBadRequest, "not_active", "reactivate the account first")
		return
	}
	if _, err := h.Pool.Exec(r.Context(), `UPDATE users SET is_admin=$2 WHERE id::text=$1`, id, req.Admin); err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"id": id, "is_admin": req.Admin})
}

// DeleteUser: POST /v1/admin/users/{id}/delete {confirm: "DELETE"}.
//
// Erases the person: their details (name, phone, email, Google link, photo,
// intro, gender, birth year, location, languages, topics, city), stories,
// chats with them (and their media), friendships, blocks, reports, room
// memberships and talk stats. The account row stays as "Deleted user"
// (status deleted) so calls, gifts, payments, the ledger and withdrawals
// still add up; it can never sign in again, and the same phone or Google
// account signs up as someone new. Can't be undone.
func (h *Handler) DeleteUser(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Confirm string `json:"confirm"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	if req.Confirm != "DELETE" {
		httpx.Error(w, http.StatusBadRequest, "confirm_needed", `send {"confirm":"DELETE"}`)
		return
	}
	ctx := r.Context()
	id := chi.URLParam(r, "id")
	if id == httpx.UserID(ctx) {
		httpx.Error(w, http.StatusBadRequest, "not_yourself", "you can't delete your own account")
		return
	}
	var uid, status string
	var admin bool
	var avatar *string
	err := h.Pool.QueryRow(ctx, `SELECT id, status, is_admin, avatar_key FROM users WHERE id::text=$1`, id).
		Scan(&uid, &status, &admin, &avatar)
	if errors.Is(err, pgx.ErrNoRows) {
		httpx.Error(w, http.StatusNotFound, "user_not_found", "no such user")
		return
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	switch {
	case status == "deleted":
		httpx.Error(w, http.StatusBadRequest, "already_deleted", "this account is already deleted")
		return
	case admin:
		httpx.Error(w, http.StatusBadRequest, "is_admin", "remove their admin rights first")
		return
	}
	// Sign them out everywhere first, and close any room they host.
	h.Blocked.Set(uid, true)
	if h.Kick != nil {
		h.Kick(uid)
	}
	if rows, err := h.Pool.Query(ctx, `SELECT id FROM rooms WHERE host_id=$1 AND status='live'`, uid); err == nil {
		var live []string
		for rows.Next() {
			var rid string
			if rows.Scan(&rid) == nil {
				live = append(live, rid)
			}
		}
		rows.Close()
		for _, rid := range live {
			_ = h.Rooms.AdminEnd(ctx, rid)
		}
	}

	var files []string
	if avatar != nil {
		files = append(files, *avatar)
	}
	err = pgx.BeginFunc(ctx, h.Pool, func(tx pgx.Tx) error {
		collect := func(q string) error {
			rows, err := tx.Query(ctx, q, uid)
			if err != nil {
				return err
			}
			defer rows.Close()
			for rows.Next() {
				var k *string
				if err := rows.Scan(&k); err != nil {
					return err
				}
				if k != nil && *k != "" {
					files = append(files, *k)
				}
			}
			return rows.Err()
		}
		if err := collect(`DELETE FROM stories WHERE user_id=$1 RETURNING image_key`); err != nil {
			return err
		}
		// Whole conversations with them, both sides, with their photos,
		// videos and voice notes.
		if err := collect(`DELETE FROM messages WHERE user_a=$1 OR user_b=$1 RETURNING media->>'key'`); err != nil {
			return err
		}
		for _, q := range []string{
			`DELETE FROM friendships WHERE user_a=$1 OR user_b=$1 OR requested_by=$1`,
			`DELETE FROM blocks WHERE blocker_id=$1 OR blocked_id=$1`,
			`DELETE FROM reports WHERE reporter_id=$1 OR reported_id=$1`,
			`DELETE FROM story_views WHERE viewer_id=$1`,
			`DELETE FROM story_unlocks WHERE user_id=$1`,
			`DELETE FROM media_unlocks WHERE user_id=$1`,
			`DELETE FROM room_requests WHERE user_id=$1`,
			`DELETE FROM room_members WHERE user_id=$1`,
			`DELETE FROM user_languages WHERE user_id=$1`,
			`DELETE FROM user_talk_stats WHERE user_id=$1`,
			`UPDATE users SET status='deleted', deleted_at=now(), updated_at=now(),
			        display_name='Deleted user', phone=NULL, email=NULL, google_sub=NULL, avatar_key=NULL,
			        bio='', gender=NULL, birth_year=NULL, lat=NULL, lng=NULL, location_updated_at=NULL,
			        topics='{}', city_id=NULL, public_profile=false, friend_calls=false,
			        rate_per_minute=0, video_calls=false, video_rate_per_minute=0, is_admin=false
			 WHERE id=$1`,
		} {
			if _, err := tx.Exec(ctx, q, uid); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	for _, k := range files {
		if err := h.Store.Remove(ctx, k); err != nil {
			slog.Warn("admin delete: remove file", "key", k, "err", err) // orphaned object
		}
	}
	slog.Info("admin deleted an account", "user", uid, "by", httpx.UserID(ctx), "files", len(files))
	httpx.JSON(w, http.StatusOK, map[string]any{"id": uid, "status": "deleted"})
}

// Reports: GET /v1/admin/reports?status=open (default) | reviewed | actioned | dismissed | all
func (h *Handler) Reports(w http.ResponseWriter, r *http.Request) {
	status := r.URL.Query().Get("status")
	if status == "" {
		status = "open"
	}
	var out []Report
	var err error
	if status == "all" {
		out, err = h.reports(r.Context(), "true")
	} else {
		out, err = h.reports(r.Context(), "rp.status = $1", status)
	}
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"reports": out})
}

// SetReport: POST /v1/admin/reports/{id} {status: open|reviewed|actioned|dismissed}
func (h *Handler) SetReport(w http.ResponseWriter, r *http.Request) {
	id, err := strconv.ParseInt(chi.URLParam(r, "id"), 10, 64)
	if err != nil {
		httpx.Error(w, http.StatusNotFound, "report_not_found", "no such report")
		return
	}
	var req struct {
		Status string `json:"status"`
	}
	if !httpx.Decode(w, r, &req) {
		return
	}
	switch req.Status {
	case "open", "reviewed", "actioned", "dismissed":
	default:
		httpx.Error(w, http.StatusBadRequest, "bad_status", "unknown report status")
		return
	}
	tag, err := h.Pool.Exec(r.Context(), `UPDATE reports SET status=$2 WHERE id=$1`, id, req.Status)
	if err != nil {
		httpx.Internal(w, r, err)
		return
	}
	if tag.RowsAffected() == 0 {
		httpx.Error(w, http.StatusNotFound, "report_not_found", "no such report")
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"id": id, "status": req.Status})
}

// LiveRooms: GET /v1/admin/rooms: the live rooms (none when rooms are off).
func (h *Handler) LiveRooms(w http.ResponseWriter, r *http.Request) {
	list, err := h.Rooms.List(r.Context())
	if err != nil {
		list = []rooms.Room{}
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"rooms": list})
}

// EndRoom: POST /v1/admin/rooms/{id}/end
func (h *Handler) EndRoom(w http.ResponseWriter, r *http.Request) {
	if err := h.Rooms.AdminEnd(r.Context(), chi.URLParam(r, "id")); err != nil {
		httpx.Error(w, http.StatusBadRequest, "room_end_failed", err.Error())
		return
	}
	httpx.JSON(w, http.StatusOK, map[string]any{"ok": true})
}
