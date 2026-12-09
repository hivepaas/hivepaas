package cors

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/assert"

	"github.com/hivepaas/hivepaas/hivepaas_app/config"
)

func serve(t *testing.T, method, path, origin string) *httptest.ResponseRecorder {
	t.Helper()
	gin.SetMode(gin.TestMode)
	cfg := &config.Config{}
	cfg.HTTPServer.BasePath = "/api"
	cfg.HTTPServer.CORSAllowOrigins = []string{"https://portal.example.com"}

	engine := gin.New()
	engine.Use(CORS(cfg))
	engine.Any("/api/*path", func(ctx *gin.Context) { ctx.Status(http.StatusNoContent) })

	req := httptest.NewRequestWithContext(t.Context(), method, "http://api.example.com"+path, nil)
	req.Header.Set("Origin", origin)
	rec := httptest.NewRecorder()
	engine.ServeHTTP(rec, req)
	return rec
}

// Sign in with Apple posts its answer from Apple's page: the callback must take it.
func TestCORS_TheProviderPostsToTheSSOCallback(t *testing.T) {
	rec := serve(t, http.MethodPost, "/api/auth/sso/callback/abc123", "https://appleid.apple.com")

	assert.Equal(t, http.StatusNoContent, rec.Code)
	assert.Empty(t, rec.Header().Get("Access-Control-Allow-Origin"))
}

func TestCORS_AnOriginNotAllowedIsRefusedElsewhere(t *testing.T) {
	cases := map[string]struct{ method, path string }{
		"another POST":               {http.MethodPost, "/api/sessions/refresh"},
		"the callback, not posted":   {http.MethodGet, "/api/auth/sso/callback/abc123"},
		"a path that only begins so": {http.MethodPost, "/api/auth/sso/callbackx/abc123"},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			rec := serve(t, c.method, c.path, "https://appleid.apple.com")
			assert.Equal(t, http.StatusForbidden, rec.Code)
		})
	}
}

func TestCORS_AnAllowedOriginIsAnswered(t *testing.T) {
	rec := serve(t, http.MethodPost, "/api/sessions/refresh", "https://portal.example.com")

	assert.Equal(t, http.StatusNoContent, rec.Code)
	assert.Equal(t, "https://portal.example.com", rec.Header().Get("Access-Control-Allow-Origin"))
}
