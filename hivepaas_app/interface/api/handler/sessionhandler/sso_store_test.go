package sessionhandler

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/gorilla/securecookie"
	"github.com/markbates/goth"
	"github.com/markbates/goth/gothic"
	"github.com/markbates/goth/providers/faux"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hivepaas/hivepaas/hivepaas_app/config"
)

// testSSOProvider is the faux provider's name, which it keeps whatever it is set to.
const testSSOProvider = "faux"

func useSSOConfig(t *testing.T, platform, secret string) {
	t.Helper()
	previous := config.Current()
	t.Cleanup(func() { config.SetCurrent(previous) })
	cfg := &config.Config{Env: config.EnvProd, Platform: platform, Secret: secret, AppDomain: "app.example.com"}
	cfg.HTTPServer.BasePath = "/api"
	config.SetCurrent(cfg)
}

// beginSSO starts a sign-in with the faux provider, as SSOOAuthBegin does: the cookie gothic keeps, and the state the
// provider is sent.
func beginSSO(t *testing.T) (*http.Cookie, string) {
	t.Helper()
	goth.UseProviders(&faux.Provider{})

	req := httptest.NewRequest(http.MethodGet, "/api/auth/sso/"+testSSOProvider+"?provider="+testSSOProvider, nil)
	rec := httptest.NewRecorder()
	gothic.BeginAuthHandler(rec, req)
	require.Equal(t, http.StatusTemporaryRedirect, rec.Code, rec.Body.String())
	location, err := url.Parse(rec.Header().Get("Location"))
	require.NoError(t, err)
	cookies := rec.Result().Cookies()
	require.Len(t, cookies, 1)
	return cookies[0], location.Query().Get("state")
}

func TestSSOStore_CookieIsTheSSOEndpointsOnly(t *testing.T) {
	useSSOConfig(t, config.PlatformRemote, strings.Repeat("a", 64))

	cookie, _ := beginSSO(t)
	assert.Equal(t, gothic.SessionName, cookie.Name)
	assert.Equal(t, "/api/auth/sso", cookie.Path)
	assert.True(t, cookie.HttpOnly)
	assert.True(t, cookie.Secure)
	assert.Equal(t, http.SameSiteNoneMode, cookie.SameSite, "a provider's cross-site form post must come with it")
	assert.Equal(t, ssoRoundTripMaxAge, cookie.MaxAge)
}

func TestSSOStore_PlainHTTPIsLax(t *testing.T) {
	useSSOConfig(t, config.PlatformLocal, strings.Repeat("a", 64))

	cookie, _ := beginSSO(t)
	assert.False(t, cookie.Secure)
	assert.Equal(t, http.SameSiteLaxMode, cookie.SameSite)
}

func TestSSOStore_RefusesACookieItDidNotWrite(t *testing.T) {
	secret := strings.Repeat("a", 64)
	useSSOConfig(t, config.PlatformRemote, secret)

	// A cookie signed with a key other than the store's: here the app secret itself, not the keys drawn from it.
	// (gothic's own store took one signed with the empty key SESSION_SECRET left it; securecookie no longer signs
	// with an empty key, so that one cannot be made here.)
	forged, err := securecookie.EncodeMulti(gothic.SessionName,
		map[any]any{testSSOProvider: "forged"}, securecookie.New([]byte(secret), nil))
	require.NoError(t, err)
	req := httptest.NewRequest(http.MethodGet, "/api/auth/sso/callback/"+testSSOProvider, nil)
	req.AddCookie(&http.Cookie{Name: gothic.SessionName, Value: forged})

	session, err := gothic.Store.Get(req, gothic.SessionName)
	assert.Error(t, err)
	assert.Empty(t, session.Values)
}

func TestSSOStore_ASecretRotatedRefusesTheSignInsStartedBefore(t *testing.T) {
	useSSOConfig(t, config.PlatformRemote, strings.Repeat("a", 64))
	cookie, state := beginSSO(t)

	useSSOConfig(t, config.PlatformRemote, strings.Repeat("b", 64))
	req := httptest.NewRequest(http.MethodGet,
		"/api/auth/sso/callback/"+testSSOProvider+"?state="+state+"&provider="+testSSOProvider, nil)
	req.AddCookie(cookie)
	_, err := gothic.CompleteUserAuth(httptest.NewRecorder(), req)
	assert.Error(t, err)
}

func TestSSOStore_RefusesWithoutTheAppSecret(t *testing.T) {
	useSSOConfig(t, config.PlatformRemote, "")

	_, err := gothic.Store.New(httptest.NewRequest(http.MethodGet, "/", nil), gothic.SessionName)
	assert.ErrorIs(t, err, errSSOStoreNoSecret)
}

// postedCallback is the provider's answer as a form post sends it back: the state and the code in the body.
func postedCallback(state string, cookie *http.Cookie) *http.Request {
	form := url.Values{"state": {state}, "code": {"the-code"}}
	req := httptest.NewRequest(http.MethodPost, "/api/auth/sso/callback/"+testSSOProvider,
		strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.AddCookie(cookie)
	return req
}

func TestProviderAnswerAsQuery_APostedAnswerCompletesTheSignIn(t *testing.T) {
	useSSOConfig(t, config.PlatformRemote, strings.Repeat("a", 64))
	cookie, state := beginSSO(t)

	req := postedCallback(state, cookie)
	require.NoError(t, providerAnswerAsQuery(req, testSSOProvider))
	assert.Equal(t, state, req.URL.Query().Get("state"))
	assert.Equal(t, "the-code", req.URL.Query().Get("code"))

	_, err := gothic.CompleteUserAuth(httptest.NewRecorder(), req)
	assert.NoError(t, err)
}

func TestProviderAnswerAsQuery_APostedAnswerWithAnotherStateIsRefused(t *testing.T) {
	useSSOConfig(t, config.PlatformRemote, strings.Repeat("a", 64))
	cookie, _ := beginSSO(t)

	req := postedCallback("another-state", cookie)
	require.NoError(t, providerAnswerAsQuery(req, testSSOProvider))
	_, err := gothic.CompleteUserAuth(httptest.NewRecorder(), req)
	assert.ErrorContains(t, err, "state token mismatch")
}

func TestProviderAnswerAsQuery_ThePathNamesTheProvider(t *testing.T) {
	req := httptest.NewRequest(http.MethodPost, "/api/auth/sso/callback/mine?provider=other",
		strings.NewReader(url.Values{"provider": {"another"}}.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")

	require.NoError(t, providerAnswerAsQuery(req, "mine"))
	assert.Equal(t, []string{"mine"}, req.URL.Query()["provider"])
}
