package main

import (
	"encoding/json"
	"net/netip"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode"
)

type Inspection struct {
	Active bool    `json:"active"`
	Mode   string  `json:"mode"`
	Alerts []Alert `json:"alerts"`
}

type Alert struct {
	Timestamp   string `json:"timestamp"`
	Source      string `json:"source"`
	Destination string `json:"destination"`
	Signature   string `json:"signature"`
	Action      string `json:"action"`
	Severity    int    `json:"severity"`
}

type loggedAlert struct {
	offset int64
	alert  Alert
}

type alertReader struct {
	cursor logCursor
	recent []loggedAlert
}

func (r *alertReader) read(path string) ([]Alert, error) {
	f, err := openLog(path)
	if err != nil {
		*r = alertReader{}
		return nil, err
	}
	defer f.Close()
	const window = 512 << 10
	floor := max(0, f.info.Size()-window)
	if !r.cursor.unchanged(f) && !r.cursor.canAppend(f) {
		*r = alertReader{}
	}
	// A burst of non-alert events can age alerts out of the byte window.
	for len(r.recent) > 0 && r.recent[0].offset < floor {
		r.recent = r.recent[1:]
	}
	if err := r.cursor.scan(f, floor, r.apply); err != nil {
		*r = alertReader{}
		return nil, err
	}
	alerts := make([]Alert, len(r.recent))
	for i, entry := range r.recent {
		alerts[len(alerts)-1-i] = entry.alert
	}
	// Preserve reverse log order for events with the same timestamp.
	slices.SortStableFunc(alerts, func(a, b Alert) int { return strings.Compare(b.Timestamp, a.Timestamp) })
	return alerts, nil
}

var eveTimestamp = regexp.MustCompile(`^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,9})?(Z|[+-]([01]\d|2[0-3]):?[0-5]\d)$`)

func (r *alertReader) apply(offset int64, line []byte) error {
	var event struct {
		Type        string `json:"event_type"`
		Timestamp   string `json:"timestamp"`
		Source      string `json:"src_ip"`
		Destination string `json:"dest_ip"`
		Alert       struct {
			Signature *string `json:"signature"`
			Action    string  `json:"action"`
			Severity  *uint8  `json:"severity"`
		} `json:"alert"`
	}
	if json.Unmarshal(line, &event) != nil || event.Type != "alert" || !eveTimestamp.MatchString(event.Timestamp) {
		return nil
	}
	stamp, err := time.Parse("2006-01-02T15:04:05Z0700", event.Timestamp)
	if err != nil {
		stamp, err = time.Parse(time.RFC3339, event.Timestamp)
		if err != nil {
			return nil
		}
	}
	for _, address := range []string{event.Source, event.Destination} {
		if ip, err := netip.ParseAddr(address); err != nil || ip.Zone() != "" {
			return nil
		}
	}
	a := event.Alert
	if a.Signature == nil || a.Severity == nil || (a.Action != "allowed" && a.Action != "blocked") {
		return nil
	}
	signature := []rune(*a.Signature)
	signature = signature[:min(len(signature), 200)]
	for i, ch := range signature {
		if unicode.IsControl(ch) || ch == '<' || ch == '>' {
			signature[i] = ' '
		}
	}
	alert := Alert{
		Timestamp: stamp.UTC().Format("2006-01-02T15:04:05.000000000Z"),
		Source:    event.Source, Destination: event.Destination,
		Signature: string(signature), Action: a.Action, Severity: int(*a.Severity),
	}
	if len(r.recent) == 20 {
		r.recent = r.recent[1:]
	}
	r.recent = append(r.recent, loggedAlert{offset, alert})
	return nil
}
