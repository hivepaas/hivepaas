// Package appleid is what Sign in with Apple asks of HivePaaS beyond OAuth: the client secret, a JWT
// HivePaaS signs with the private key Apple gave for it, and the shape of Apple's IDs.
package appleid

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"regexp"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

const (
	// audience is Apple's, in the client secret.
	audience = "https://appleid.apple.com"
	// ClientSecretLifetime is how long a client secret holds: long enough for a sign-in to come back and be
	// completed with it, far below the six months Apple allows.
	ClientSecretLifetime = time.Hour
)

// IDRegex is a team ID or a key ID as Apple shows them: ten capital letters and digits.
var IDRegex = regexp.MustCompile(`^[A-Z0-9]{10}$`)

var ErrPrivateKeyInvalid = errors.New("not the private key of a Sign in with Apple key: a .p8 file's PEM, " +
	"an EC P-256 key in PKCS #8")

// ParsePrivateKey reads a Sign in with Apple key's private half, the content of the .p8 file Apple gave.
func ParsePrivateKey(pemText string) (*ecdsa.PrivateKey, error) {
	block, rest := pem.Decode([]byte(strings.TrimSpace(pemText)))
	if block == nil || block.Type != "PRIVATE KEY" || len(strings.TrimSpace(string(rest))) > 0 {
		return nil, ErrPrivateKeyInvalid
	}
	key, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, errors.Join(ErrPrivateKeyInvalid, err)
	}
	ecKey, ok := key.(*ecdsa.PrivateKey)
	if !ok || ecKey.Curve != elliptic.P256() {
		return nil, ErrPrivateKeyInvalid
	}
	return ecKey, nil
}

// ClientSecret is the client secret Apple's token endpoint takes from the client clientID (the Services ID): an
// ES256 JWT the team teamID signs with its key keyID, from now for ClientSecretLifetime.
func ClientSecret(privateKeyPEM, teamID, keyID, clientID string, now time.Time) (string, error) {
	key, err := ParsePrivateKey(privateKeyPEM)
	if err != nil {
		return "", err
	}
	// Map claims, not jwt.RegisteredClaims: those write the audience as a list, and Apple's is one string.
	token := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.MapClaims{
		"iss": teamID,
		"sub": clientID,
		"aud": audience,
		"iat": now.Unix(),
		"exp": now.Add(ClientSecretLifetime).Unix(),
	})
	token.Header["kid"] = keyID
	secret, err := token.SignedString(key)
	if err != nil {
		return "", fmt.Errorf("signing the client secret: %w", err)
	}
	return secret, nil
}
