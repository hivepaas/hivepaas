package sessionhandler

import (
	"crypto/hkdf"
	"crypto/sha256"
	"errors"
	"net/http"
	"strings"
	"sync"

	"github.com/gorilla/sessions"
	"github.com/markbates/goth/gothic"

	"github.com/hivepaas/hivepaas/hivepaas_app/config"
	"github.com/hivepaas/hivepaas/hivepaas_app/hperrors"
)

// gothic keeps what a sign-in with a provider carries from its start to the provider's callback - the state the
// callback is checked against, then the provider's tokens - in a cookie. Its own store signs that cookie with a key
// from SESSION_SECRET, which nothing sets: the key was empty, and anybody could write a cookie gothic took as its
// own, with the tokens and the identity a provider would have given.
func init() {
	gothic.Store = &ssoStore{}
}

const (
	ssoCookieSigningInfo    = "hivepaas sso cookie signing"
	ssoCookieEncryptionInfo = "hivepaas sso cookie encryption"
	ssoCookieKeyLen         = 32
)

var errSSOStoreNoSecret = errors.New("the app secret is not set: a sign-in with a provider cannot be kept")

// ssoStore is gothic's store: a cookie signed and encrypted with keys drawn from the app secret, to the SSO
// endpoints only, for as long as a sign-in may take. The keys follow the secret when it is rotated; a sign-in
// started before the rotation is refused at its callback, and is started again.
type ssoStore struct {
	mu    sync.Mutex
	made  ssoStoreFor
	store *sessions.CookieStore
}

// ssoStoreFor is what the store is made from: a change to any of it makes it again.
type ssoStoreFor struct {
	secret, path string
	secure       bool
	sameSite     http.SameSite
}

func (s *ssoStore) current() (*sessions.CookieStore, error) {
	cfg := config.Current()
	secret := cfg.Secret
	if secret == "" {
		return nil, errSSOStoreNoSecret
	}
	wanted := ssoStoreFor{secret: secret, path: ssoCookiePath(cfg)}
	wanted.secure, wanted.sameSite = ssoCookieSecurity(cfg)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.store != nil && s.made == wanted {
		return s.store, nil
	}
	signingKey, err := hkdf.Key(sha256.New, []byte(secret), nil, ssoCookieSigningInfo, ssoCookieKeyLen)
	if err != nil {
		return nil, hperrors.Wrap(err)
	}
	encryptionKey, err := hkdf.Key(sha256.New, []byte(secret), nil, ssoCookieEncryptionInfo, ssoCookieKeyLen)
	if err != nil {
		return nil, hperrors.Wrap(err)
	}
	store := sessions.NewCookieStore(signingKey, encryptionKey)
	store.MaxAge(ssoRoundTripMaxAge)
	store.Options.Path = wanted.path
	store.Options.HttpOnly = true
	store.Options.Secure, store.Options.SameSite = wanted.secure, wanted.sameSite
	s.store, s.made = store, wanted
	return store, nil
}

// Get, New and Save are sessions.Store's. gothic uses the session Get and New give even with an error, so there is
// always one: without a store, an empty one that cannot be saved.

func (s *ssoStore) Get(r *http.Request, name string) (*sessions.Session, error) {
	store, err := s.current()
	if err != nil {
		return sessions.NewSession(s, name), err
	}
	session, err := store.Get(r, name)
	return session, hperrors.Wrap(err)
}

func (s *ssoStore) New(r *http.Request, name string) (*sessions.Session, error) {
	store, err := s.current()
	if err != nil {
		return sessions.NewSession(s, name), err
	}
	session, err := store.New(r, name)
	return session, hperrors.Wrap(err)
}

func (s *ssoStore) Save(r *http.Request, w http.ResponseWriter, session *sessions.Session) error {
	store, err := s.current()
	if err != nil {
		return err
	}
	return hperrors.Wrap(store.Save(r, w, session))
}

// ssoCookieSecurity is how the cookies of a sign-in with a provider are sent. A provider that answers with a form
// post (Apple) sends the browser back with a cross-site POST, which a SameSite=Lax cookie does not come with: they are
// SameSite=None, which a browser takes only with Secure, so only where the app is served over HTTPS. Over plain HTTP
// (the local platform) they stay Lax, and a provider that posts its answer cannot be signed in with.
func ssoCookieSecurity(cfg *config.Config) (secure bool, sameSite http.SameSite) {
	if strings.HasPrefix(cfg.BaseURL(), "https://") {
		return true, http.SameSiteNoneMode
	}
	return false, http.SameSiteLaxMode
}
