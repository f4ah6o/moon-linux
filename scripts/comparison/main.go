// Minimal file-backed image runner; argument 1 is unkernel's Alpine EROFS.
package main

import (
	"context"
	"errors"
	"fmt"
	linux "github.com/goccy/go-linux"
	"os"
	"strings"
	"time"
)

func run() error {
	if len(os.Args) < 3 {
		return errors.New("usage: run-go IMAGE COMMAND [ARG...]")
	}
	f, e := linux.OpenImageFile(os.Args[1])
	if e != nil {
		return e
	}
	defer f.Close()
	vm, e := linux.New(linux.Config{Image: f, Limits: linux.Limits{MemoryBytes: 2 << 30}})
	if e != nil {
		return e
	}
	defer vm.Close()
	if os.Args[2] == "--bench-hash" {
		ctx := context.Background()
		setup, e := vm.Exec(ctx, "/bin/sh", "-c", "dd if=/dev/zero of=/tmp/zeros bs=1048576 count=1")
		if e != nil || setup.ExitCode != 0 {
			return fmt.Errorf("setup %+v: %v", setup, e)
		}
		want := strings.Repeat("30e14955ebf1352266dc2ff8067e68104607e750abb9d3b36582b8af909fcb58  /tmp/zeros\n", 32)
		{
			t := time.Now()
			r, e := vm.Exec(ctx, "/bin/sh", "-c", `i=0; while [ "$i" -lt 32 ]; do sha256sum /tmp/zeros || exit; i=$((i+1)); done`)
			d := time.Since(t)
			if e != nil || r.ExitCode != 0 || r.Stdout != want || r.Stderr != "" {
				return fmt.Errorf("hash %+v: %v", r, e)
			}
			fmt.Printf("%.3f\n", float64(d)/float64(time.Millisecond))
		}
		return nil
	}
	cmd := vm.Command(os.Args[2], os.Args[3:]...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
	return cmd.Run(context.Background())
}
func main() {
	if err := run(); err != nil {
		var ex *linux.ExitError
		if errors.As(err, &ex) {
			os.Exit(ex.ExitCode())
		}
		fmt.Fprintln(os.Stderr, err)
		os.Exit(125)
	}
}
