package oauthdto

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/pem"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	vld "github.com/tiendc/go-validator"

	"github.com/hivepaas/hivepaas/hivepaas_app/base"
	"github.com/hivepaas/hivepaas/hivepaas_app/basedto"
)

// baseErrors are the fields the request's own validation refuses.
func baseErrors(req *OAuthBaseReq) []string {
	var fields []string
	for _, err := range vld.Validate(req.validate("")...) {
		fields = append(fields, err.Field().Name)
	}
	return fields
}

func oauthReq(kind base.OAuthKind) *OAuthBaseReq {
	return &OAuthBaseReq{Kind: kind, Name: "Sign-in", ClientID: "client-id", ClientSecret: "client-secret-value"}
}

// Only an OpenID Connect provider's emails can be trusted by its setting; every other kind keeps the flag off.
func TestTrustEmailIsForOpenIDConnectOnly(t *testing.T) {
	oidc := oauthReq(base.OAuthKindOpenIDConnect)
	oidc.TrustEmail = true
	require.NoError(t, oidc.modifyRequest())
	assert.True(t, oidc.ToEntity().TrustEmail)

	for _, kind := range []base.OAuthKind{base.OAuthKindGoogle, base.OAuthKindGithub, base.OAuthKindGitlab,
		base.OAuthKindGitea, base.OAuthKindMicrosoftOnline} {
		req := oauthReq(kind)
		req.TrustEmail = true
		require.NoError(t, req.modifyRequest())
		assert.False(t, req.ToEntity().TrustEmail, kind)
	}
}

// A GitLab or Gitea of one's own takes its three URLs together: one alone would be ignored at sign-in.
func TestCustomURLsComeTogether(t *testing.T) {
	const host = "https://git.acme.example"
	for _, kind := range []base.OAuthKind{base.OAuthKindGitlab, base.OAuthKindGitea} {
		partial := oauthReq(kind)
		partial.AuthURL = host + "/oauth/authorize"
		assert.Len(t, baseErrors(partial), 2, kind)

		full := oauthReq(kind)
		full.AuthURL, full.TokenURL, full.ProfileURL = host+"/oauth/authorize", host+"/oauth/token", host+"/api/v4/user"
		assert.Empty(t, baseErrors(full), kind)

		assert.Empty(t, baseErrors(oauthReq(kind)), "gitlab.com or gitea.com")
	}
}

func appleP8(t *testing.T) string {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(key)
	require.NoError(t, err)
	return string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
}

func appleReq(t *testing.T) *OAuthBaseReq {
	t.Helper()
	req := oauthReq(base.OAuthKindApple)
	req.ClientID = "com.example.signin"
	req.ClientSecret = "\n" + appleP8(t) + "\n"
	req.TeamID, req.KeyID = " team123456 ", "KEY1234567"
	return req
}

// Sign in with Apple takes its team ID, its key ID and the key's private half, longer than other secrets, and its
// own two scopes whatever was asked.
func TestApple(t *testing.T) {
	req := appleReq(t)
	req.Scopes = []string{"openid"}
	require.NoError(t, req.modifyRequest())
	assert.Empty(t, baseErrors(req))
	oauth := req.ToEntity()
	assert.Equal(t, "TEAM123456", oauth.TeamID)
	assert.Equal(t, "KEY1234567", oauth.KeyID)
	assert.Equal(t, []string{"name", "email"}, oauth.Scopes)
	assert.Greater(t, len(req.ClientSecret), base.SecretMaxLen)

	for name, spoil := range map[string]func(*OAuthBaseReq){
		"teamId":       func(r *OAuthBaseReq) { r.TeamID = "TEAM12345" },
		"keyId":        func(r *OAuthBaseReq) { r.KeyID = "" },
		"clientSecret": func(r *OAuthBaseReq) { r.ClientSecret = "client-secret-value" },
	} {
		req := appleReq(t)
		spoil(req)
		require.NoError(t, req.modifyRequest())
		assert.Equal(t, []string{name}, baseErrors(req), name)
	}
}

// An update may keep the stored key by sending its masked placeholder back.
func TestAppleKeepsTheStoredKey(t *testing.T) {
	req := appleReq(t)
	req.ClientSecret = basedto.MaskedSecret
	require.NoError(t, req.modifyRequest())
	assert.Empty(t, baseErrors(req))
}

// Another kind keeps no Apple IDs.
func TestAppleIDsAreForAppleOnly(t *testing.T) {
	req := oauthReq(base.OAuthKindGoogle)
	req.TeamID, req.KeyID = "TEAM123456", "KEY1234567"
	require.NoError(t, req.modifyRequest())
	assert.Empty(t, baseErrors(req))
	assert.Empty(t, req.ToEntity().TeamID)
	assert.Empty(t, req.ToEntity().KeyID)
}
