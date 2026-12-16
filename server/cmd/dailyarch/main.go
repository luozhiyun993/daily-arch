// dailyarch 是 Daily Arch（日拱）的服务端。
//
//	dailyarch serve                      启动 HTTP 服务（默认）
//	dailyarch migrate                    只执行数据库迁移
//	dailyarch admin-token -name NAME     创建管理员令牌，用来推广播内容
//	dailyarch revoke-token TOKEN_ID      吊销任意令牌
//	dailyarch disable-user USER_ID       禁用用户（加 -undo 恢复）
//	dailyarch users                      列出用户和他们的等级
//	dailyarch set-tier USER_ID TIER      把用户设成免费（free）或付费（paid）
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
	case "serve", "migrate", "admin-token", "revoke-token", "disable-user", "import-dict", "users", "set-tier":
	case "help", "-h", "--help":
		fmt.Println("usage: dailyarch [serve | migrate | admin-token -name NAME | revoke-token TOKEN_ID | disable-user [-undo] USER_ID | users | set-tier USER_ID free|paid | import-dict FILE]")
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
	case "users":
		users, err := st.AdminListUsers(ctx)
		if err != nil {
			return err
		}
		fmt.Printf("%-36s  %-4s  %-10s  %-16s  %s\n", "USER_ID", "TIER", "CREATED", "LAST ACTIVE", "DEVICES")
		for _, u := range users {
			last := "-"
			if u.LastActiveAt != nil {
				last = u.LastActiveAt.In(cfg.Location).Format("2006-01-02 15:04")
			}
			note := ""
			if u.Disabled {
				note = "  (disabled)"
			}
			fmt.Printf("%-36s  %-4s  %-10s  %-16s  %d%s\n", u.ID, u.Tier,
				u.CreatedAt.In(cfg.Location).Format(time.DateOnly), last, u.Devices, note)
		}
		return nil
	case "set-tier":
		if len(args) != 2 || (args[1] != config.TierFree && args[1] != config.TierPaid) {
			return errors.New("usage: dailyarch set-tier USER_ID free|paid")
		}
		if err := st.AdminSetUserTier(ctx, args[0], args[1]); err != nil {
			return err
		}
		fmt.Printf("user %s is now %s\n", args[0], args[1])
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
	switch {
	case cfg.OpenRegistration && cfg.DefaultTier == config.TierPaid:
		log.Warn("registration is open and new users are PAID accounts: anyone can sign up and use AI at your cost; set DA_DEFAULT_TIER=free unless this is intended")
	case cfg.OpenRegistration:
		log.Info("registration is open: anyone can create a user", "default_tier", cfg.DefaultTier)
	case cfg.RegistrationCode == "":
		log.Warn("DA_REGISTRATION_CODE is empty: new users cannot register")
	}
	app := api.New(cfg, st, log)
	// 运营者在后台保存过的设置（AI 的地址、密钥、模型）盖过环境变量里的
	if err := app.LoadSettings(ctx); err != nil {
		return fmt.Errorf("load settings: %w", err)
	}
	srv := &http.Server{
		Addr:              cfg.Listen,
		Handler:           app.Handler(),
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
