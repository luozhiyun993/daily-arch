// Package secret 生成各种凭证，并提供入库用的哈希。
//
// 所有凭证都是高熵随机串，库里只存 SHA-256，明文只在创建时返回一次。
package secret

import (
	"crypto/rand"
	"crypto/sha256"
	"math/big"
	"strings"
)

const (
	base62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
	// 给人抄写的码：去掉了容易看混的 i l o 0 1。
	codeAlphabet = "abcdefghjkmnpqrstuvwxyz23456789"
)

// 各类凭证的前缀，用来在入口处区分它们。
const (
	APITokenPrefix = "da_"
	DevicePrefix   = "dadev_"
	SessionPrefix  = "dasess_"
	LinkPrefix     = "da-link-"
	RecoveryPrefix = "da-rec-"
)

func random(n int, alphabet string) string {
	max := big.NewInt(int64(len(alphabet)))
	b := make([]byte, n)
	for i := range b {
		v, err := rand.Int(rand.Reader, max)
		if err != nil {
			panic("secret: crypto/rand failed: " + err.Error())
		}
		b[i] = alphabet[v.Int64()]
	}
	return string(b)
}

func grouped(groups int) string {
	parts := make([]string, groups)
	for i := range parts {
		parts[i] = random(4, codeAlphabet)
	}
	return strings.Join(parts, "-")
}

// NewAPIToken 生成 Agent 用的访问令牌。
func NewAPIToken() string { return APITokenPrefix + random(40, base62) }

// NewDeviceCredential 生成设备凭证，长期有效，存在设备的钥匙串里。
func NewDeviceCredential() string { return DevicePrefix + random(43, base62) }

// NewSessionToken 生成短期会话令牌。
func NewSessionToken() string { return SessionPrefix + random(43, base62) }

// NewLinkCode 生成一次性关联码，形如 da-link-7k2m-9xqp-4tnc。
func NewLinkCode() string { return LinkPrefix + grouped(3) }

// NewRecoveryCode 生成恢复码，比关联码长，因为它长期有效。
func NewRecoveryCode() string { return RecoveryPrefix + grouped(6) }

// NormalizeCode 让手动输入的关联码 / 恢复码不受大小写和空格影响。
func NormalizeCode(s string) string {
	return strings.ToLower(strings.Join(strings.Fields(s), ""))
}

// Hash 返回入库用的哈希。
func Hash(s string) []byte {
	sum := sha256.Sum256([]byte(s))
	return sum[:]
}
