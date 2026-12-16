// Package config 从环境变量读取服务端配置。
package config

import (
	"errors"
	"fmt"
	"os"
	"strconv"
	"time"
	_ "time/tzdata" // 容器里没有系统时区数据时也能加载时区
)

// Limits 是设计文档第 8 节的防滥用数值，都可以用环境变量覆盖。
type Limits struct {
	IPRatePerMinute   int // 每个 IP 每分钟的总请求数
	RatePerMinute     int // 每个令牌每分钟的请求数
	RegisterPerHour   int // 每个 IP 每小时的注册尝试次数
	SessionsPerMinute int // 每个 IP 每分钟换会话令牌的次数
	LinkFailures      int // 每个 IP 10 分钟内允许输错关联码 / 恢复码的次数

	// 下面三项只对免费用户生效，付费用户没有每日配额
	QuotaBrief   int // 每天新建的一卒
	QuotaArticle int // 每天新建的日读
	QuotaScene   int // 每天新建的实战项目

	MaxTokensPerUser int
	MaxPersonalItems int
	MaxSyncRecords   int // 每用户的学习数据条数（记忆本、复习日志、进度、足迹）
	SceneMaxBytes    int // 一个实战项目的 JSON 上限

	MaxBodyBytes    int64
	BriefMaxChars   int
	ArticleMaxChars int

	SessionTTL  time.Duration
	LinkCodeTTL time.Duration

	AIPerDay    int // 每用户每天向 AI 提问的次数
	AIPerMinute int // 每用户每分钟向 AI 提问的次数
	// 选中文字时的翻译，和提问分开算
	AITranslatePerDay    int
	AITranslatePerMinute int
}

// FreePlan 是免费用户受的限制。付费用户没有每日推送配额，可以用 AI（仍受 AIPerDay 这类防滥用上限约束）。
type FreePlan struct {
	PushPerDay int  // 每天新建的内容总数（一卒、日读、实战加在一起），<= 0 表示不限
	AI         bool // 能不能提问、让 AI 改写
	Translate  bool // 能不能用选中翻译
}

// 用户的两个等级。
const (
	TierFree = "free"
	TierPaid = "paid"
)

// AI 是「划词提问」用的对话接口，OpenAI 兼容格式，默认接 DeepSeek。
type AI struct {
	BaseURL   string
	APIKey    string // 为空时提问功能关闭
	Model     string
	Thinking  string // enabled / disabled 原样传给上游；omit 表示不带这个参数
	MaxTokens int    // 一次回答的上限
	// 让上游报每次回答用了多少 token（看板上的用量靠它）。个别兼容服务不认识这个参数时关掉。
	ReportUsage bool
}

// Enabled 表示配了密钥，可以提问。
func (a AI) Enabled() bool { return a.APIKey != "" }

// DefaultLimits 返回设计文档里的初始值。
func DefaultLimits() Limits {
	return Limits{
		IPRatePerMinute:   300,
		RatePerMinute:     30,
		RegisterPerHour:   5,
		SessionsPerMinute: 30,
		LinkFailures:      5,
		QuotaBrief:        20,
		QuotaArticle:      20,
		QuotaScene:        5,
		MaxTokensPerUser:  5,
		MaxPersonalItems:  2000,
		MaxSyncRecords:    200000,
		SceneMaxBytes:     200 << 10,
		MaxBodyBytes:      256 << 10,
		BriefMaxChars:     500,
		ArticleMaxChars:   20000,
		SessionTTL:        24 * time.Hour,
		LinkCodeTTL:       10 * time.Minute,
		AIPerDay:          200,
		AIPerMinute:       20,

		AITranslatePerDay:    1000,
		AITranslatePerMinute: 60,
	}
}

// DefaultFreePlan 是免费用户的初始限制：每天 20 条，不能用 AI。
func DefaultFreePlan() FreePlan { return FreePlan{PushPerDay: 20} }

// Quota 返回某类内容的每日配额，未知类型返回 0（不限）。
func (l Limits) Quota(kind string) int {
	switch kind {
	case "brief":
		return l.QuotaBrief
	case "article":
		return l.QuotaArticle
	case "scene":
		return l.QuotaScene
	}
	return 0
}

// Config 是服务端的全部配置。
type Config struct {
	DatabaseURL      string
	Listen           string
	RegistrationCode string // 为空时不允许新建用户（除非 OpenRegistration）
	OpenRegistration bool   // 不用注册口令也能新建用户
	DefaultTier      string // 新用户的等级：free 或 paid
	Free             FreePlan
	TZ               string // 「哪一天」按这个时区算
	Location         *time.Location
	WritesEnabled    bool // 全局写入开关，关掉后所有推送接口返回 503
	TrustProxy       bool // 在反向代理后面时，从 X-Forwarded-For 取客户端 IP
	// 两个都设了就直接提供 HTTPS（证书文件由外部工具签发和续期），都不设是明文 HTTP。
	TLSCertFile, TLSKeyFile string
	Limits                  Limits
	AI                      AI
}

// Load 读取环境变量。
func Load() (Config, error) {
	c := Config{
		DatabaseURL:      os.Getenv("DA_DATABASE_URL"),
		Listen:           envStr("DA_LISTEN", ":8080"),
		RegistrationCode: os.Getenv("DA_REGISTRATION_CODE"),
		TZ:               envStr("DA_TIMEZONE", "Asia/Shanghai"),
		TLSCertFile:      os.Getenv("DA_TLS_CERT"),
		TLSKeyFile:       os.Getenv("DA_TLS_KEY"),
		DefaultTier:      envStr("DA_DEFAULT_TIER", TierPaid),
		Free:             DefaultFreePlan(),
		Limits:           DefaultLimits(),
		AI: AI{
			BaseURL:  envStr("DA_AI_BASE_URL", "https://api.deepseek.com"),
			APIKey:   os.Getenv("DA_AI_API_KEY"),
			Model:    envStr("DA_AI_MODEL", "deepseek-flash"),
			Thinking: envStr("DA_AI_THINKING", "disabled"),
		},
	}
	if c.DatabaseURL == "" {
		return c, errors.New("DA_DATABASE_URL is required")
	}
	if (c.TLSCertFile == "") != (c.TLSKeyFile == "") {
		return c, errors.New("DA_TLS_CERT and DA_TLS_KEY must be set together")
	}
	loc, err := time.LoadLocation(c.TZ)
	if err != nil {
		return c, fmt.Errorf("DA_TIMEZONE: %w", err)
	}
	c.Location = loc

	var errs []error
	c.WritesEnabled = envBool("DA_WRITES_ENABLED", true, &errs)
	c.TrustProxy = envBool("DA_TRUST_PROXY", false, &errs)
	c.OpenRegistration = envBool("DA_OPEN_REGISTRATION", false, &errs)
	if c.DefaultTier != TierFree && c.DefaultTier != TierPaid {
		errs = append(errs, fmt.Errorf("DA_DEFAULT_TIER: %q is not free or paid", c.DefaultTier))
	}
	c.Free.PushPerDay = envInt("DA_FREE_PUSH_PER_DAY", c.Free.PushPerDay, &errs)
	c.Free.AI = envBool("DA_FREE_AI", c.Free.AI, &errs)
	c.Free.Translate = envBool("DA_FREE_TRANSLATE", c.Free.Translate, &errs)
	l := &c.Limits
	l.IPRatePerMinute = envInt("DA_IP_RATE_PER_MIN", l.IPRatePerMinute, &errs)
	l.RatePerMinute = envInt("DA_RATE_PER_MIN", l.RatePerMinute, &errs)
	l.RegisterPerHour = envInt("DA_REGISTER_PER_HOUR", l.RegisterPerHour, &errs)
	l.MaxSyncRecords = envInt("DA_MAX_SYNC_RECORDS", l.MaxSyncRecords, &errs)
	l.QuotaBrief = envInt("DA_QUOTA_BRIEF", l.QuotaBrief, &errs)
	l.QuotaArticle = envInt("DA_QUOTA_ARTICLE", l.QuotaArticle, &errs)
	l.QuotaScene = envInt("DA_QUOTA_SCENE", l.QuotaScene, &errs)
	l.MaxTokensPerUser = envInt("DA_MAX_TOKENS", l.MaxTokensPerUser, &errs)
	l.MaxPersonalItems = envInt("DA_MAX_PERSONAL_ITEMS", l.MaxPersonalItems, &errs)
	l.AIPerDay = envInt("DA_AI_PER_DAY", l.AIPerDay, &errs)
	l.AIPerMinute = envInt("DA_AI_PER_MIN", l.AIPerMinute, &errs)
	l.AITranslatePerDay = envInt("DA_AI_TRANSLATE_PER_DAY", l.AITranslatePerDay, &errs)
	l.AITranslatePerMinute = envInt("DA_AI_TRANSLATE_PER_MIN", l.AITranslatePerMinute, &errs)
	c.AI.MaxTokens = envInt("DA_AI_MAX_TOKENS", 1500, &errs)
	c.AI.ReportUsage = envBool("DA_AI_REPORT_USAGE", true, &errs)
	switch c.AI.Thinking {
	case "enabled", "disabled", "omit":
	default:
		errs = append(errs, fmt.Errorf("DA_AI_THINKING: %q is not enabled, disabled or omit", c.AI.Thinking))
	}
	return c, errors.Join(errs...)
}

func envStr(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func envInt(key string, def int, errs *[]error) int {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		*errs = append(*errs, fmt.Errorf("%s: %q is not a number", key, v))
		return def
	}
	return n
}

func envBool(key string, def bool, errs *[]error) bool {
	v := os.Getenv(key)
	if v == "" {
		return def
	}
	b, err := strconv.ParseBool(v)
	if err != nil {
		*errs = append(*errs, fmt.Errorf("%s: %q is not true/false", key, v))
		return def
	}
	return b
}
