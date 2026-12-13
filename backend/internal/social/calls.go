package social

import "context"

// CallsOpen reports whether uid lets friends call them directly.
func (s *Service) CallsOpen(ctx context.Context, uid string) (bool, error) {
	var on bool
	err := s.Pool.QueryRow(ctx, `SELECT friend_calls FROM users WHERE id=$1`, uid).Scan(&on)
	return on, err
}

// SetCallsOpen turns direct friend calls on or off and tells online friends,
// so their call button follows at once.
func (s *Service) SetCallsOpen(ctx context.Context, uid string, on bool) error {
	if _, err := s.Pool.Exec(ctx, `UPDATE users SET friend_calls=$2 WHERE id=$1`, uid, on); err != nil {
		return err
	}
	rows, err := s.Pool.Query(ctx, `
		SELECT CASE WHEN user_a=$1 THEN user_b ELSE user_a END
		FROM friendships WHERE (user_a=$1 OR user_b=$1) AND status='accepted'`, uid)
	if err != nil {
		return nil // saved; the push is best effort
	}
	defer rows.Close()
	for rows.Next() {
		var f string
		if rows.Scan(&f) == nil {
			s.Notify.Send(f, map[string]any{"type": "friend.calls", "user_id": uid, "open": on})
		}
	}
	return nil
}
