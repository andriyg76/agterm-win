//go:build !windows

package main

import (
	"errors"
	"os"
)

func dial(string) (*os.File, error) { return nil, errors.New("agterm-askpass runs on Windows only") }
