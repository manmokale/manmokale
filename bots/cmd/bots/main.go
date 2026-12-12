// Command bots runs AI voice companions on a Manmokale server: every account
// in the accounts file stays online, takes calls and talks using a local
// speech-to-text, LLM and text-to-speech pipeline.
//
//	go run ./cmd/bots -config config.yaml           # run all bots
//	go run ./cmd/bots -config config.yaml -check    # test STT/LLM/TTS only
package main

import (
	"context"
	"flag"
	"fmt"
	"log/slog"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/pavanyewale/manmokale/bots/internal/audio"
	"github.com/pavanyewale/manmokale/bots/internal/bot"
	"github.com/pavanyewale/manmokale/bots/internal/brain"
	"github.com/pavanyewale/manmokale/bots/internal/config"
)

func main() {
	cfgPath := flag.String("config", "config.yaml", "settings file")
	only := flag.String("only", "", "run only the account with this name")
	check := flag.Bool("check", false, "test the STT → LLM → TTS pipeline and exit")
	lang := flag.String("lang", "mr", "language for -check (mr, hi, en)")
	debug := flag.Bool("debug", false, "log conversation text (what was heard and said)")
	flag.Parse()

	level := slog.LevelInfo
	if *debug {
		level = slog.LevelDebug
	}
	slog.SetDefault(slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: level})))

	cfg, err := config.Load(*cfgPath)
	if err != nil {
		fatal("config", err)
	}
	b := brain.New(cfg)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	if *check {
		if err := pipelineCheck(ctx, cfg, b, *lang); err != nil {
			fatal("check", err)
		}
		return
	}

	accounts, err := config.LoadAccounts(cfg.AccountsFile)
	if err != nil {
		fatal("accounts", err)
	}
	tokens := bot.OpenTokens(cfg.TokenCache)
	var wg sync.WaitGroup
	n := 0
	for _, a := range accounts {
		if *only != "" && a.Name != *only {
			continue
		}
		n++
		wg.Add(1)
		go func() {
			defer wg.Done()
			bot.New(cfg, a, b, tokens).Run(ctx)
		}()
		time.Sleep(300 * time.Millisecond) // don't log everyone in at once
	}
	slog.Info("bots running", "count", n, "server", cfg.Server)
	wg.Wait()
}

// pipelineCheck speaks a sentence, transcribes it back and asks the LLM.
var checkLines = map[string]string{
	"en": "Hello, how is your day going?",
	"hi": "नमस्ते, आपका दिन कैसा जा रहा है?",
	"mr": "नमस्कार, तुमचा दिवस कसा गेला?",
}

func pipelineCheck(ctx context.Context, cfg *config.Config, b *brain.Brain, lang string) error {
	line, ok := checkLines[lang]
	if !ok {
		return fmt.Errorf("no check sentence for %q", lang)
	}
	t0 := time.Now()
	pcm, err := b.Speak(ctx, line, cfg.TTS.Voices[lang])
	if err != nil {
		return err
	}
	fmt.Printf("tts  ok  %.1fs of audio in %s\n", float64(len(pcm))/audio.Rate, time.Since(t0).Round(time.Millisecond))
	t0 = time.Now()
	text, err := b.Transcribe(ctx, audio.Resample(pcm, audio.Rate, 16000), lang)
	if err != nil {
		return err
	}
	fmt.Printf("stt  ok  %q in %s\n", text, time.Since(t0).Round(time.Millisecond))
	t0 = time.Now()
	reply, err := b.Reply(ctx, []brain.Message{
		{Role: "system", Content: bot.CheckPrompt(lang)},
		{Role: "user", Content: text},
	})
	if err != nil {
		return err
	}
	fmt.Printf("llm  ok  %q in %s\n", reply, time.Since(t0).Round(time.Millisecond))
	return nil
}

func fatal(what string, err error) {
	fmt.Fprintf(os.Stderr, "%s: %v\n", what, err)
	os.Exit(1)
}
