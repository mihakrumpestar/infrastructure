package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
)

func TestHTTP(t *testing.T) {
	const auth = "Bearer test"
	type change struct {
		on         bool
		brightness *int
	}
	type response map[string]any
	badLevel := response{"error": "Invalid brightness value"}
	badScreen := response{"error": "Invalid screen state (must be 'on' or 'off')"}
	unauthed := response{"error": "Unauthorized"}
	for _, tt := range []struct {
		name, method, path, auth, body string
		status                         int
		want                           response
		display                        *change
	}{
		{"wake at zero", "POST", "/brightness", auth, " 0\n", 200, response{"success": true, "brightness": 0.0}, &change{true, new(0)}},
		{"maximum", "POST", "/brightness", auth, "100", 200, response{"success": true, "brightness": 100.0}, &change{true, new(100)}},
		{"screen on", "POST", "/screen", auth, "on", 200, response{"success": true, "screen": "on"}, &change{true, nil}},
		{"screen off", "POST", "/screen", auth, " OFF\n", 200, response{"success": true, "screen": "off"}, &change{false, nil}},
		{"no auth", "POST", "/screen", "", "off", 401, unauthed, nil},
		{"wrong token", "POST", "/brightness", "Bearer nope", "50", 401, unauthed, nil},
		{"wrong scheme", "POST", "/screen", "Basic test", "off", 401, unauthed, nil},
		{"get", "GET", "/screen", auth, "on", 404, response{"error": "Not found"}, nil},
		{"unknown path", "POST", "/other", auth, "on", 404, response{"error": "Not found"}, nil},
		{"too low", "POST", "/brightness", auth, "-1", 400, badLevel, nil},
		{"too high", "POST", "/brightness", auth, "101", 400, badLevel, nil},
		{"fraction", "POST", "/brightness", auth, "4.5", 400, badLevel, nil},
		{"invalid state", "POST", "/screen", auth, "toggle", 400, badScreen, nil},
		{"oversized", "POST", "/screen", auth, "on" + strings.Repeat(" ", 1024), 400, badScreen, nil},
		{"brightness failure", "POST", "/brightness", auth, "50", 500, response{"error": "Failed to set brightness"}, &change{true, new(50)}},
		{"screen failure", "POST", "/screen", auth, "off", 500, response{"error": "Failed to set screen off"}, &change{false, nil}},
	} {
		t.Run(tt.name, func(t *testing.T) {
			var got *change
			handler := newHandler("test", func(_ context.Context, on bool, brightness *int) error {
				if got != nil {
					t.Fatal("called display more than once")
				}
				got = &change{on, brightness}
				if tt.status == 500 {
					return errors.New("internal details")
				}
				return nil
			})
			req := httptest.NewRequest(tt.method, tt.path, strings.NewReader(tt.body))
			if tt.auth != "" {
				req.Header.Set("Authorization", tt.auth)
			}
			w := httptest.NewRecorder()
			handler.ServeHTTP(w, req)

			var body response
			if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
				t.Fatal(err)
			}
			if w.Code != tt.status || w.Header().Get("Content-Type") != "application/json" || !reflect.DeepEqual(body, tt.want) {
				t.Errorf("got %d %v %s, want %d JSON %v", w.Code, w.Header(), w.Body, tt.status, tt.want)
			}
			if !reflect.DeepEqual(got, tt.display) {
				t.Errorf("display got %v, want %v", got, tt.display)
			}
		})
	}
}
