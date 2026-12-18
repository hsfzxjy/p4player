//go:build linux && cgo

package main

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/hsfzxjy/p4player/server/vps/internal/storage"
	"github.com/hsfzxjy/p4player/server/vps/internal/vps"
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
func run(args []string) error {
	if len(args) == 0 {
		return errors.New("usage: p4player-vps serve|invite|operator-bootstrap|legacy-export|legacy-import [flags]")
	}
	cmd := args[0]
	fs := flag.NewFlagSet(cmd, flag.ContinueOnError)
	dir := fs.String("data-dir", "", "private database directory")
	origin := fs.String("origin", "", "canonical HTTPS public origin")
	wrapping := fs.String("wrapping-key", "", "path to raw 32-byte wrapping key")
	node := fs.String("node-key", "", "path to raw 32-byte node seed")
	var listen, cert, tlsKey, purpose, tenant, peerOrigins *string
	var private, disabled, consoleDisabled, recovery *bool
	var library, approval, bundle *string
	switch cmd {
	case "serve":
		listen = fs.String("listen", "127.0.0.1:8443", "listen address")
		cert = fs.String("tls-cert", "", "PEM TLS certificate")
		tlsKey = fs.String("tls-key", "", "PEM TLS key")
		peerOrigins = fs.String("peer-origins", "", "comma-separated operator-approved HTTPS origins")
		private = fs.Bool("allow-private-peers", false, "permit private addresses at approved origins (test mode also allows loopback origins)")
		disabled = fs.Bool("disable-background-replication", false, "disable automatic catch-up offers")
		consoleDisabled = fs.Bool("disable-operator-console", false, "disable the web operator console; required for a non-loopback IP origin")
	case "operator-bootstrap":
		recovery = fs.Bool("recover", false, "replace a lost local operator passkey")
	case "legacy-export", "legacy-import":
		tenant = fs.String("tenant-id", "", "tenant ID")
		library = fs.String("library-id", "", "library ID")
		approval = fs.String("approval", "", "owner-signed authorization JSON path, or - for stdin")
		bundle = fs.String("bundle", "", "legacy JSON bundle path, or - for stdin")
	case "invite":
		purpose = fs.String("purpose", "new_tenant", "new_tenant or existing_tenant")
		tenant = fs.String("tenant-id", "", "optional tenant ID binding")
	default:
		return errors.New("usage: p4player-vps serve|invite|operator-bootstrap|legacy-export|legacy-import [flags]")
	}
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	if fs.NArg() != 0 || *dir == "" || *origin == "" || *wrapping == "" || *node == "" {
		return errors.New("data-dir, origin, wrapping-key and node-key are required")
	}
	wk, e := os.ReadFile(*wrapping)
	if e != nil {
		return e
	}
	defer clear(wk)
	seed, e := os.ReadFile(*node)
	if e != nil {
		return e
	}
	defer clear(seed)
	if len(seed) != ed25519.SeedSize {
		return errors.New("node seed must contain exactly 32 raw bytes")
	}
	st, e := storage.New(*dir, wk)
	if e != nil {
		return e
	}
	if e = st.Preflight(context.Background()); e != nil {
		return e
	}
	opt := vps.Options{
		Origin:                 *origin,
		NodeKey:                ed25519.NewKeyFromSeed(seed),
		DisableOperatorConsole: cmd != "serve" && cmd != "operator-bootstrap",
	}
	if cmd == "serve" {
		opt.AllowPrivatePeers = *private
		opt.DisableReplication = *disabled
		opt.DisableOperatorConsole = *consoleDisabled
		opt.AllowedPeerOrigins = strings.Split(*peerOrigins, ",")
	}
	service, e := vps.New(st, opt)
	if e != nil {
		return e
	}
	if cmd == "operator-bootstrap" {
		token, e := service.OperatorBootstrap(context.Background(), *recovery)
		if e != nil {
			return e
		}
		return json.NewEncoder(os.Stdout).Encode(map[string]string{"setup_token": token, "admin_url": *origin + "/admin"})
	}
	if cmd == "invite" {
		x, e := service.Invitation(context.Background(), *purpose, *tenant)
		if e != nil {
			return e
		}
		return json.NewEncoder(os.Stdout).Encode(x)
	}
	if cmd == "legacy-export" || cmd == "legacy-import" {
		return runLegacy(service, cmd, *tenant, *library, *approval, *bundle)
	}
	if *cert == "" || *tlsKey == "" {
		return errors.New("tls-cert and tls-key are required; plaintext HTTP is not supported")
	}
	server := &http.Server{Addr: *listen, Handler: service, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 12 * time.Second, WriteTimeout: 15 * time.Second, IdleTimeout: 30 * time.Second, MaxHeaderBytes: 32 << 10}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		d, c := context.WithTimeout(context.Background(), 5*time.Second)
		defer c()
		_ = server.Shutdown(d)
	}()
	service.ResumeJobs(ctx)
	slog.Info("VPS listener", "address", *listen, "node_id", service.NodeID())
	e = server.ListenAndServeTLS(*cert, *tlsKey)
	if errors.Is(e, http.ErrServerClosed) {
		return nil
	}
	return e
}
