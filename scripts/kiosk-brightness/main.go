package main

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

func main() {
	token := os.Getenv("BRIGHTNESS_SERVER_TOKEN")
	if token == "" {
		log.Fatal("BRIGHTNESS_SERVER_TOKEN is required")
	}
	if err := os.Unsetenv("BRIGHTNESS_SERVER_TOKEN"); err != nil {
		log.Fatal(err)
	}
	listener, err := net.Listen("tcp4", ":8080")
	if err != nil {
		log.Fatal(err)
	}
	server := http.Server{
		Handler:           newHandler(token, setDisplay),
		ReadHeaderTimeout: 3 * time.Second,
		ReadTimeout:       5 * time.Second,
		WriteTimeout:      20 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    8 << 10,
	}
	log.Fatal(server.Serve(listener))
}

func newHandler(token string, display func(context.Context, bool, *int) error) http.HandlerFunc {
	expected := []byte("Bearer " + token)
	busy := make(chan struct{}, 1)
	apply := func(ctx context.Context, on bool, brightness *int) error {
		ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		select {
		case busy <- struct{}{}:
			defer func() { <-busy }()
			err := display(ctx, on, brightness)
			if err != nil {
				log.Printf("display: %v", err)
			}
			return err
		case <-ctx.Done():
			return ctx.Err()
		}
	}

	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		reply := func(status int, body any) {
			w.WriteHeader(status)
			_ = json.NewEncoder(w).Encode(body)
		}
		fail := func(status int, message string) {
			reply(status, map[string]string{"error": message})
		}

		auth := r.Header.Values("Authorization")
		if len(auth) != 1 || subtle.ConstantTimeCompare([]byte(auth[0]), expected) != 1 {
			fail(401, "Unauthorized")
			return
		}
		path := r.URL.RequestURI()
		if r.Method != http.MethodPost || (path != "/brightness" && path != "/screen") {
			fail(404, "Not found")
			return
		}

		body, readErr := io.ReadAll(http.MaxBytesReader(w, r.Body, 32))
		value := strings.TrimSpace(string(body))
		if path == "/screen" {
			state := strings.ToLower(value)
			if readErr != nil || (state != "on" && state != "off") {
				fail(400, "Invalid screen state (must be 'on' or 'off')")
			} else if apply(r.Context(), state == "on", nil) != nil {
				fail(500, "Failed to set screen "+state)
			} else {
				reply(200, map[string]any{"success": true, "screen": state})
			}
			return
		}

		level, err := strconv.Atoi(value)
		if readErr != nil || err != nil || level < 0 || level > 100 {
			fail(400, "Invalid brightness value")
		} else if apply(r.Context(), true, &level) != nil {
			fail(500, "Failed to set brightness")
		} else {
			reply(200, map[string]any{"success": true, "brightness": level})
		}
	}
}
