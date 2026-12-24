// Package reactions is the emojis people can send each other, in calls and
// in rooms. Only these are relayed, so the channel can't carry free text
// between strangers. The app has the same list (reactionEmojis).
package reactions

var Allowed = map[string]bool{
	"❤️": true, "😘": true, "😍": true, "😂": true,
	"🌹": true, "👏": true, "🔥": true, "😮": true,
}
