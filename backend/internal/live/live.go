// Package live holds settings that admins can change while the server runs.
package live

import "sync/atomic"

// Value is one setting section, read by many goroutines and replaced as a
// whole when an admin saves it. What Get returns must not be modified.
type Value[T any] struct{ p atomic.Pointer[T] }

// New starts a Value at v.
func New[T any](v T) *Value[T] {
	l := &Value[T]{}
	l.Set(v)
	return l
}

// Get is the current value.
func (l *Value[T]) Get() *T { return l.p.Load() }

// Set replaces the value; readers see the new one from their next Get.
func (l *Value[T]) Set(v T) { l.p.Store(&v) }
