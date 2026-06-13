// Copyright (c) 2026 Ekorau LLC

package main

import (
	"fmt"
	"os"

	"github.com/davidg238/nodus/tool/cli"
)

func main() {
	if err := cli.Execute(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
