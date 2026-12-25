package main

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"os"
	"syscall"
)

// Bound each read to the size of the opened file, even while the daemon writes.
type logFile struct {
	*os.File
	info os.FileInfo
}

func openLog(path string) (logFile, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return logFile{}, err
	}
	info, err := f.Stat()
	if err == nil && !info.Mode().IsRegular() {
		err = errors.New("expected a regular log file")
	}
	if err != nil {
		f.Close()
		return logFile{}, err
	}
	return logFile{f, info}, nil
}

type logCursor struct {
	info   os.FileInfo
	offset int64 // start of the next record, possibly still incomplete
	tail   [sha256.Size]byte
}

func (c logCursor) unchanged(f logFile) bool {
	if c.info == nil || f.info == nil {
		return c.info == f.info
	}
	return os.SameFile(c.info, f.info) && c.info.Size() == f.info.Size() && c.info.ModTime().Equal(f.info.ModTime())
}

// Catch copy-truncate followed by growth past the previous size between polls.
// Retain a fingerprint, not the raw contents of an event or lease.
func (f logFile) fingerprint(end int64) ([sha256.Size]byte, error) {
	var buf [256]byte
	p := buf[:min(end, int64(len(buf)))]
	_, err := f.ReadAt(p, end-int64(len(p)))
	return sha256.Sum256(p), err
}

func (c logCursor) canAppend(f logFile) bool {
	if c.info == nil || f.info == nil || !os.SameFile(c.info, f.info) || f.info.Size() <= c.info.Size() {
		return false
	}
	tail, err := f.fingerprint(c.info.Size())
	return err == nil && tail == c.tail
}

// A caller that cannot resume must reset both its cursor and its derived state.
func (c *logCursor) scan(f logFile, floor int64, visit func(int64, []byte) error) error {
	if c.unchanged(f) {
		return nil
	}
	start := c.offset
	if start < floor {
		// Include the preceding byte to distinguish a record boundary from
		// a split event at the start of the EVE tail window.
		start = floor - 1
	}
	data := make([]byte, f.info.Size()-start)
	if _, err := f.ReadAt(data, start); err != nil {
		return err
	}
	for {
		line, rest, complete := bytes.Cut(data, []byte{'\n'})
		if !complete {
			break
		}
		if start >= floor {
			if err := visit(start, bytes.TrimSuffix(line, []byte{'\r'})); err != nil {
				return err
			}
		}
		start += int64(len(line)) + 1
		data = rest
	}
	tail, err := f.fingerprint(f.info.Size())
	if err != nil {
		return err
	}
	*c = logCursor{f.info, start, tail}
	return nil
}
