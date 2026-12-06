// dailyarch 是 Daily Arch（日拱）的服务端。
//
//	dailyarch serve                      启动 HTTP 服务（默认）
//	dailyarch migrate                    只执行数据库迁移
//	dailyarch admin-token -name NAME     创建管理员令牌，用来推广播内容
//	dailyarch revoke-token TOKEN_ID      吊销任意令牌
//	dailyarch disable-user USER_ID       禁用用户（加 -undo 恢复）
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"dailyarch/internal/api"
	"dailyarch/internal/config"
	"dailyarch/internal/secret"
	"dailyarch/internal/store"
	"dailyarch/internal/tlsfile"
)

func main() {
	cmd, args := "serve", os.Args[1:]
	if len(args) > 0 {
		cmd, args = args[0], args[1:]
	}
	if err := run(cmd, args); err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func run(cmd string, args []string) error {
	switch cmd {
	case "serve", "migrate", "admin-token", "revoke-token", "disable-user", "import-dict":
	case "help", "-h", "--help":
		fmt.Println("usage: dailyarch [serve | migrate | admin-token -name NAME | revoke-token TOKEN_ID | disable-user [-undo] USER_ID | import-dict FILE]")
		return nil
	default:
		return fmt.Errorf("unknown command %q, try: dailyarch help", cmd)
	}

	cfg, err := config.Load()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	st, err := store.Open(ctx, cfg.DatabaseURL)
	if err != nil {
		return err
	}
	defer st.Close()
	if err := st.Migrate(ctx); err != nil {
		return fmt.Errorf("migrate: %w", err)
	}

	switch cmd {
	case "migrate":
		fmt.Println("database is up to date")
		return nil
	case "admin-token":
		return adminToken(ctx, st, args)
	case "import-dict":
		// 导入 ECDICT 的 ecdict.csv。FILE 写 - 表示从标准输入读。
		if len(args) != 1 {
			return errors.New("usage: dailyarch import-dict FILE   (use - to read from stdin)")
		}
		var in io.Reader = os.Stdin
		if args[0] != "-" {
			f, err := os.Open(args[0])
			if err != nil {
				return err
			}
			defer f.Close()
			in = f
		}
		n, err := st.ImportDict(ctx, bufio.NewReaderSize(in, 1<<20))
		if err != nil {
			return err
		}
		fmt.Printf("imported %d dictionary entries\n", n)
		return nil
	case "revoke-token":
		if len(args) != 1 {
			return errors.New("usage: dailyarch revoke-token TOKEN_ID")
		}
		if err := st.AdminRevokeToken(ctx, args[0]); err != nil {
			return err
		}
		fmt.Println("token revoked")
		return nil
	case "disable-user":
		fs := flag.NewFlagSet("disable-user", flag.ContinueOnError)
		undo := fs.Bool("undo", false, "re-enable the user")
		if err := fs.Parse(args); err != nil {
			return err
		}
		if fs.NArg() != 1 {
			return errors.New("usage: dailyarch disable-user [-undo] USER_ID")
		}
		if err := st.AdminSetUserDisabled(ctx, fs.Arg(0), !*undo); err != nil {
			return err
		}
		if *undo {
			fmt.Println("user enabled")
		} else {
			fmt.Println("user disabled")
		}
		return nil
	}
	return serve(ctx, cfg, st)
}

func adminToken(ctx context.Context, st *store.Store, args []string) error {
	fs := flag.NewFlagSet("admin-token", flag.ContinueOnError)
	name := fs.String("name", "broadcast", "a label for this token")
	if err := fs.Parse(args); err != nil {
		return err
	}
	userID, err := st.EnsureSystemUser(ctx)
	if err != nil {
		return err
	}
	token := secret.NewAPIToken()
	t, err := st.CreateToken(ctx, userID, *name, secret.Hash(token), token[len(token)-4:],
		[]string{"brief", "article", "scene"}, "admin", 0)
	if err != nil {
		return err
	}
	fmt.Fprintf(os.Stderr, "admin token %q created (id %s). It is shown only once:\n", t.Name, t.ID)
	fmt.Println(token)
	return nil
}

func serve(ctx context.Context, cfg config.Config, st *store.Store) error {
	log := slog.New(slog.NewTextHandler(os.Stderr, nil))
	if cfg.RegistrationCode == "" {
		log.Warn("DA_REGISTRATION_CODE is empty: new users cannot register")
	}
	srv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           api.New(cfg, st, log).Handler(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       90 * time.Second,
	}
	errc := make(chan error, 1)
	if cfg.TLSCertFile != "" {
		certs, err := tlsfile.New(cfg.TLSCertFile, cfg.TLSKeyFile)
		if err != nil {
			return err
		}
		srv.TLSConfig = certs.Config()
		go func() { errc <- srv.ListenAndServeTLS("", "") }()
	} else {
		go func() { errc <- srv.ListenAndServe() }()
	}
	log.Info("listening", "addr", cfg.Listen, "tls", cfg.TLSCertFile != "", "timezone", cfg.TZ)

	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}
	log.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	return srv.Shutdown(shutdownCtx)
}
