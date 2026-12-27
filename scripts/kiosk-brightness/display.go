package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func run(ctx context.Context, name string, args ...string) error {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

func setDisplay(ctx context.Context, on bool, brightness *int) error {
	if !on {
		return run(ctx, "kanshictl", "switch", "off")
	}
	if brightness == nil {
		return run(ctx, "kanshictl", "reload")
	}

	// Wake by rematching the connected displays, not the one used before sleep.
	// Avoid a modeset for each light sensor update while already awake.
	output := activeOutput()
	if output == "" {
		if err := run(ctx, "kanshictl", "reload"); err != nil {
			return err
		}
		output = activeOutput()
		if strings.Contains(output, "-HDMI-") {
			// This panel reports an active HDMI link before it accepts DDC/CI writes.
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(3 * time.Second):
			}
			output = activeOutput()
		}
	}

	level := strconv.Itoa(*brightness)
	switch {
	case output == "":
		profile, err := exec.CommandContext(ctx, "kanshictl", "status").Output()
		if err != nil || strings.TrimSpace(string(profile)) != "Current profile: closed" {
			return errors.New("no active display")
		}
		// Store the level for reopening without enabling the covered panel.
		fallthrough
	case strings.Contains(output, "-eDP-"):
		return run(ctx, "brightnessctl", "--device=intel_backlight", "set", level+"%")
	}

	// The HDMI connector's DDC bus number can change between boots.
	ddc, err := os.Readlink(filepath.Join(output, "ddc"))
	if err != nil {
		return err
	}
	bus := strings.TrimPrefix(filepath.Base(ddc), "i2c-")
	return run(ctx, "ddcutil", "--bus", bus, "setvcp", "10", level)
}

func activeOutput() string {
	files, _ := filepath.Glob("/sys/class/drm/card*-*/enabled")
	for _, file := range files {
		if state, err := os.ReadFile(file); err == nil && strings.TrimSpace(string(state)) == "enabled" {
			return filepath.Dir(file)
		}
	}
	return ""
}
