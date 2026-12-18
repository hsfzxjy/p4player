//go:build linux && cgo

package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"

	"github.com/hsfzxjy/p4player/server/vps/internal/vps"
)

func readBounded(path string, limit int64) ([]byte, error) {
	var r io.Reader = os.Stdin
	if path != "-" {
		f, err := os.Open(path)
		if err != nil {
			return nil, err
		}
		defer f.Close()
		r = f
	}
	raw, err := io.ReadAll(io.LimitReader(r, limit+1))
	if err != nil {
		return nil, err
	}
	if len(raw) == 0 || int64(len(raw)) > limit {
		return nil, fmt.Errorf("offline input must contain 1 to %d bytes", limit)
	}
	return raw, nil
}

func runLegacy(service *vps.Server, command, tenant, library, approval, bundle string) error {
	if tenant == "" || library == "" || approval == "" || command == "legacy-import" && (bundle == "" || approval == "-" && bundle == "-") {
		return fmt.Errorf("tenant-id, library-id, approval and (for import) bundle are required; at most one input can be stdin")
	}
	grant, err := readBounded(approval, 8192)
	if err != nil {
		return err
	}
	ctx := context.Background()
	if command == "legacy-export" {
		raw, err := service.LegacyExport(ctx, tenant, library, grant)
		if err != nil {
			return err
		}
		_, err = os.Stdout.Write(append(raw, '\n'))
		return err
	}
	data, err := readBounded(bundle, vps.LegacyBundleLimit)
	if err != nil {
		return err
	}
	result, err := service.LegacyImport(ctx, tenant, library, grant, data)
	if err != nil {
		return err
	}
	return json.NewEncoder(os.Stdout).Encode(result)
}
