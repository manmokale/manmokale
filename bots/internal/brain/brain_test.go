package brain

import "testing"

func TestNormalize(t *testing.T) {
	got := Normalize([]Message{
		{"system", "S"}, {"assistant", "Hi, I'm Ananya"}, {"user", "hello"}, {"user", "you there?"},
		{"assistant", "yes"}, {"assistant", "tell me"}, {"user", "ok"},
	})
	want := []Message{{"system", "S\nYou already said: \"Hi, I'm Ananya\""}, {"user", "hello you there?"}, {"assistant", "yes tell me"}, {"user", "ok"}}
	if len(got) != len(want) {
		t.Fatalf("got %+v", got)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("%d: got %+v want %+v", i, got[i], want[i])
		}
	}
}
