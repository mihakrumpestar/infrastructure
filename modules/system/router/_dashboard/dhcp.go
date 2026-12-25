package main

import (
	"bytes"
	"errors"
	"net/netip"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

type DHCP struct {
	Enabled      bool          `json:"enabled"`
	Active       bool          `json:"active"`
	Reservations []Reservation `json:"reservations"`
	Leases       []Lease       `json:"leases"`
}

type Reservation struct {
	Hostname string `json:"hostname"`
	IP       string `json:"ip"`
	MAC      string `json:"mac"`
	Zone     string `json:"zone"`
	Leased   bool   `json:"-"`
}

type Lease struct {
	IP       string `json:"ip"`
	MAC      string `json:"mac"`
	Hostname string `json:"hostname"`
	Expires  int64  `json:"expires"`
	Static   bool   `json:"-"`
}

type leaseReader struct {
	files  [3]logCursor
	active map[string]Lease
	now    int64
}

func (r *leaseReader) read(base string, now int64) ([]Lease, error) {
	if err := r.update(base, now); err != nil {
		*r = leaseReader{}
		return nil, err
	}
	leases := make([]Lease, 0, len(r.active))
	for _, l := range r.active {
		leases = append(leases, l)
	}
	slices.SortFunc(leases, func(a, b Lease) int { return strings.Compare(a.IP, b.IP) })
	return leases, nil
}

func (r *leaseReader) update(base string, now int64) error {
	// Only the last file is append-only. A change to either LFC generation
	// invalidates all later updates, as does rolling back the expiry clock.
	var files [3]logFile
	replay := r.active == nil || now < r.now
	const limit = 16 << 20
	var total int64
	for i, path := range []string{base + ".2", base + ".1", base} {
		f, err := openLog(path)
		if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if err == nil {
			defer f.Close()
			if f.info.Size() > limit-total {
				return errors.New("Kea lease files exceed 16 MiB")
			}
			total += f.info.Size()
			files[i] = f
		}
		c := r.files[i]
		if !c.unchanged(f) && (i != len(files)-1 || !c.canAppend(f)) {
			replay = true
		}
	}
	if total == 0 {
		return errors.New("no Kea lease data")
	}
	if replay {
		*r = leaseReader{active: make(map[string]Lease)}
	}
	r.now = now
	for ip, l := range r.active {
		if l.Expires <= now {
			delete(r.active, ip)
		}
	}
	for i, f := range files {
		if f.File == nil {
			continue
		}
		if err := r.files[i].scan(f, 0, r.apply); err != nil {
			return err
		}
		if f.info.Size() > 0 && r.files[i].offset == 0 {
			return errors.New("incomplete Kea lease header")
		}
	}
	return nil
}

var (
	leaseMAC  = regexp.MustCompile(`^[[:xdigit:]]{2}(:[[:xdigit:]]{2}){5}$`)
	leaseHost = regexp.MustCompile(`^[a-zA-Z0-9_.-]{1,253}$`)
)

func (r *leaseReader) apply(offset int64, line []byte) error {
	if offset != 0 && len(line) < len("0.0.0.0,,,,,,,,,") {
		return nil
	}
	// Kea escapes embedded commas as &#x2c. Do not retain client IDs or
	// user context, even indirectly via substrings of the original line.
	f := bytes.SplitN(line, []byte{','}, 11)
	if offset == 0 {
		if len(f) < 10 || string(f[0]) != "address" || string(f[1]) != "hwaddr" ||
			string(f[3]) != "valid_lifetime" || string(f[4]) != "expire" ||
			string(f[8]) != "hostname" || string(f[9]) != "state" {
			return errors.New("invalid Kea lease header")
		}
		return nil
	}
	if len(f) < 10 || len(f[0]) > 15 {
		return nil
	}
	ip := string(f[0])
	addr, err := netip.ParseAddr(ip)
	if err != nil || !addr.Is4() {
		return nil
	}
	// A later row supersedes the old one even when it is no longer active.
	delete(r.active, ip)
	lifetime, err := strconv.ParseUint(string(f[3]), 10, 32)
	if err != nil || lifetime == 0 || len(f[4]) > 10 || string(f[9]) != "0" || !leaseMAC.Match(f[1]) {
		return nil
	}
	expires, err := strconv.ParseUint(string(f[4]), 10, 64)
	if err != nil || int64(expires) <= r.now {
		return nil
	}
	if len(r.active) >= 1024 {
		return errors.New("too many active Kea leases")
	}
	l := Lease{IP: ip, MAC: string(f[1]), Expires: int64(expires)}
	if leaseHost.Match(f[8]) {
		l.Hostname = string(f[8])
	}
	r.active[ip] = l
	return nil
}
