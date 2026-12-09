package appleid

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// p8 is a key's private half as Apple's .p8 file has it: PKCS #8, in PEM.
func p8(t *testing.T, key any) string {
	t.Helper()
	der, err := x509.MarshalPKCS8PrivateKey(key)
	require.NoError(t, err)
	return string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
}

func newP256Key(t *testing.T) *ecdsa.PrivateKey {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	return key
}

func TestParsePrivateKey(t *testing.T) {
	key := newP256Key(t)
	parsed, err := ParsePrivateKey("\n  " + p8(t, key) + "\n")
	require.NoError(t, err)
	assert.True(t, parsed.Equal(key))

	p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	require.NoError(t, err)
	rsaKey, err := rsa.GenerateKey(rand.Reader, 2048)
	require.NoError(t, err)
	sec1, err := x509.MarshalECPrivateKey(key)
	require.NoError(t, err)
	for name, text := range map[string]string{
		"another curve":      p8(t, p384),
		"an RSA key":         p8(t, rsaKey),
		"not PKCS #8":        string(pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: sec1})),
		"two keys":           p8(t, key) + p8(t, key),
		"no PEM":             "MIGTAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBHkwdwIBAQQg",
		"empty":              "",
		"a PEM of something": string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: []byte("junk")})),
	} {
		_, err := ParsePrivateKey(text)
		assert.ErrorIs(t, err, ErrPrivateKeyInvalid, name)
	}
}

func TestClientSecret(t *testing.T) {
	key := newP256Key(t)
	now := time.Unix(1_800_000_000, 0)

	secret, err := ClientSecret(p8(t, key), "TEAM123456", "KEY1234567", "com.example.signin", now)
	require.NoError(t, err)

	claims := jwt.MapClaims{}
	token, err := jwt.ParseWithClaims(secret, claims, func(*jwt.Token) (any, error) { return &key.PublicKey, nil },
		jwt.WithValidMethods([]string{"ES256"}), jwt.WithTimeFunc(func() time.Time { return now }))
	require.NoError(t, err)
	assert.Equal(t, "KEY1234567", token.Header["kid"])
	assert.Equal(t, "TEAM123456", claims["iss"])
	assert.Equal(t, "com.example.signin", claims["sub"])
	assert.Equal(t, "https://appleid.apple.com", claims["aud"], "one string, not a list")
	assert.InDelta(t, now.Unix(), claims["iat"], 0)
	assert.InDelta(t, now.Add(time.Hour).Unix(), claims["exp"], 0)

	_, err = ClientSecret("not a key", "TEAM123456", "KEY1234567", "com.example.signin", now)
	assert.ErrorIs(t, err, ErrPrivateKeyInvalid)
}

func TestIDRegex(t *testing.T) {
	assert.True(t, IDRegex.MatchString("A1B2C3D4E5"))
	for _, id := range []string{"a1b2c3d4e5", "A1B2C3D4E", "A1B2C3D4E5F", "A1B2C3-4E5", ""} {
		assert.False(t, IDRegex.MatchString(id), id)
	}
}
