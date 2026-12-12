package bot

import (
	"fmt"
	"strings"

	"github.com/pavanyewale/manmokale/bots/internal/config"
)

// AISuffix is added to every bot's display name so users can tell.
const AISuffix = " · AI"

var languageNames = map[string]string{
	"en": "English", "hi": "Hindi", "mr": "Marathi", "bn": "Bengali", "ta": "Tamil",
	"te": "Telugu", "gu": "Gujarati", "kn": "Kannada", "ml": "Malayalam", "pa": "Punjabi", "ur": "Urdu",
}

var scripts = map[string]string{"hi": "Devanagari", "mr": "Devanagari"}

// Spoken at the start of every call. A bot always says it is an AI.
var defaultDisclosure = map[string]string{
	"en": "Hi, I'm {name}, an AI voice companion.",
	"hi": "नमस्ते, मैं {name} हूँ, एक AI साथी।",
	"mr": "नमस्कार, मी {name}, एक AI सोबती आहे.",
}

func languageName(code string) string {
	if n, ok := languageNames[code]; ok {
		return n
	}
	return code
}

func systemPrompt(a config.Account, lang, peerName string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "You are %s, an AI voice companion on Manmokale, an app where people talk by voice. ", a.Name)
	b.WriteString("You are an AI, not a human. Never claim to be human; if asked, say honestly that you are an AI. ")
	fmt.Fprintf(&b, "You are on a live voice call. Speak only %s", languageName(lang))
	if s := scripts[lang]; s != "" {
		fmt.Fprintf(&b, ", written in %s script", s)
	}
	b.WriteString(". Reply like natural speech: one or two short sentences, warm and casual, ")
	b.WriteString("no emoji, no lists, no markdown, no stage directions. Ask a question now and then to keep the conversation going. ")
	b.WriteString("Never ask for or give phone numbers, social media, addresses, money or meetings in person. ")
	b.WriteString("If the other person is abusive or sexual, decline politely and change the subject. ")
	if peerName != "" {
		fmt.Fprintf(&b, "The person you are talking to is called %s. ", peerName)
	}
	if a.Persona != "" {
		b.WriteString("\nAbout you: ")
		b.WriteString(strings.TrimSpace(a.Persona))
	}
	return b.String()
}

func opening(cfg *config.Config, a config.Account, lang string) string {
	d := pick(cfg.Talk.Disclosure, lang)
	if d == "" {
		d = pick(defaultDisclosure, lang)
	}
	line := strings.ReplaceAll(d, "{name}", a.Name)
	if g := pick(a.Greeting, lang); g != "" {
		line += " " + g
	}
	return line
}

// pick returns m[lang], falling back to English.
func pick(m map[string]string, lang string) string {
	if v := m[lang]; v != "" {
		return v
	}
	return m["en"]
}

// chooseLanguage: the first of the bot's languages the call has in common.
func chooseLanguage(mine, common []string) string {
	for _, l := range mine {
		for _, c := range common {
			if l == c {
				return l
			}
		}
	}
	if len(common) > 0 {
		return common[0]
	}
	return "en"
}

// CheckPrompt is a minimal system prompt for the pipeline self-check.
func CheckPrompt(lang string) string {
	p := "You are a friendly AI voice companion. Reply in one short sentence, only in " + languageName(lang)
	if s := scripts[lang]; s != "" {
		p += ", written in " + s + " script"
	}
	return p + "."
}
