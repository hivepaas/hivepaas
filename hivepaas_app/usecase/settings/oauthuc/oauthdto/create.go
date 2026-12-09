package oauthdto

import (
	"strings"
	"unicode"

	vld "github.com/tiendc/go-validator"
	"github.com/tiendc/gofn"

	"github.com/hivepaas/hivepaas/hivepaas_app/base"
	"github.com/hivepaas/hivepaas/hivepaas_app/basedto"
	"github.com/hivepaas/hivepaas/hivepaas_app/entity"
	"github.com/hivepaas/hivepaas/hivepaas_app/hperrors"
	"github.com/hivepaas/hivepaas/hivepaas_app/pkg/appleid"
	"github.com/hivepaas/hivepaas/hivepaas_app/usecase/settings"
)

type CreateOAuthReq struct {
	settings.CreateSettingReq
	*OAuthBaseReq
}

type OAuthBaseReq struct {
	Kind             base.OAuthKind `json:"kind"`
	Name             string         `json:"name"`
	ClientID         string         `json:"clientId"`
	ClientSecret     string         `json:"clientSecret"`
	Organization     string         `json:"organization"`
	AuthURL          string         `json:"authURL"`
	TokenURL         string         `json:"tokenURL"`
	ProfileURL       string         `json:"profileURL"`
	AutoDiscoveryURL string         `json:"autoDiscoveryURL"`
	Scopes           []string       `json:"scopes"`
	// TrustEmail, for an OpenID Connect provider only, takes the email it gives as verified without email_verified.
	TrustEmail bool `json:"trustEmail"`
	// TeamID and KeyID, for Sign in with Apple only: the Apple developer team, and the key whose private half
	// (the .p8 file's content) is ClientSecret.
	TeamID string `json:"teamId"`
	KeyID  string `json:"keyId"`
}

func (req *OAuthBaseReq) ToEntity() *entity.OAuth {
	return &entity.OAuth{
		ClientID:         req.ClientID,
		ClientSecret:     entity.NewEncryptedField(req.ClientSecret),
		Organization:     req.Organization,
		AuthURL:          req.AuthURL,
		TokenURL:         req.TokenURL,
		ProfileURL:       req.ProfileURL,
		AutoDiscoveryURL: req.AutoDiscoveryURL,
		Scopes:           req.Scopes,
		TrustEmail:       req.TrustEmail,
		TeamID:           req.TeamID,
		KeyID:            req.KeyID,
	}
}

// SecretFields lists the request's secret values in one place, so the paths that
// care about them do not each restate the list.
func (req *OAuthBaseReq) SecretFields() []basedto.SecretField {
	return []basedto.SecretField{
		{Path: "clientSecret", Value: &req.ClientSecret},
	}
}

// KeepMaskedSecrets restores the stored values for the secrets the request only
// carries as the masked placeholder the GET response substitutes for them.
func (req *OAuthBaseReq) KeepMaskedSecrets(oauth, current *entity.OAuth) {
	if current == nil {
		return
	}
	if basedto.IsMaskedSecret(req.ClientSecret) {
		oauth.ClientSecret = current.ClientSecret
	}
}

func (req *OAuthBaseReq) modifyRequest() error {
	req.ClientID = strings.TrimSpace(req.ClientID)
	req.Organization = strings.TrimSpace(req.Organization)
	req.AuthURL = strings.TrimSpace(req.AuthURL)
	req.TokenURL = strings.TrimSpace(req.TokenURL)
	req.ProfileURL = strings.TrimSpace(req.ProfileURL)
	req.AutoDiscoveryURL = strings.TrimSpace(req.AutoDiscoveryURL)
	// Only an OpenID Connect provider's emails can be trusted by the setting: every other kind tells verified ones
	// apart by itself (see sessionuc.verifiedOAuthEmail).
	req.TrustEmail = req.TrustEmail && req.Kind == base.OAuthKindOpenIDConnect
	req.TeamID = strings.ToUpper(strings.TrimSpace(req.TeamID))
	req.KeyID = strings.ToUpper(strings.TrimSpace(req.KeyID))
	if req.Kind == base.OAuthKindApple {
		req.ClientSecret = strings.TrimSpace(req.ClientSecret)
		// Apple takes these two scopes and no other, and the email is what the person is signed in by.
		req.Scopes = strings.Fields(base.OAuthScopeApple)
	} else {
		req.TeamID, req.KeyID = "", ""
	}
	req.Scopes = strings.FieldsFunc(strings.Join(req.Scopes, ","), func(r rune) bool {
		return r == ',' || unicode.IsSpace(r)
	})
	if len(req.Scopes) == 0 {
		switch req.Kind {
		case base.OAuthKindGitea:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultGitea)
		case base.OAuthKindGithub:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultGithub)
		case base.OAuthKindGithubApp:
		case base.OAuthKindGitlab:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultGitlab)
		case base.OAuthKindGoogle:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultGoogle)
		case base.OAuthKindMicrosoftOnline:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultMicrosoftOnline)
		case base.OAuthKindOpenIDConnect:
			req.Scopes = strings.Fields(base.OAuthScopeDefaultOpenIDConnect)
		case base.OAuthKindApple: // set above, whatever was asked
		}
	}
	return nil
}

func (req *OAuthBaseReq) validate(field string) (res []vld.Validator) {
	if field != "" {
		field += "."
	}
	res = append(res, basedto.ValidateStr(&req.Name, true, base.SettingNameMinLen,
		base.SettingNameMaxLen, field+"name")...)
	res = append(res, basedto.ValidateStr(&req.ClientID, true, base.IDMinLen,
		base.IDMaxLen, field+"clientId")...)
	res = append(res, basedto.ValidateStr(&req.ClientSecret, true, base.SecretMinLen,
		gofn.If(req.Kind == base.OAuthKindApple, applePrivateKeyMaxLen, base.SecretMaxLen), field+"clientSecret")...)
	res = append(res, basedto.ValidatePlainSecret(&req.ClientSecret, field+"clientSecret")...)
	if req.Kind == base.OAuthKindApple {
		res = append(res, req.validateApple(field)...)
	}
	res = append(res, basedto.ValidateStr(&req.Organization, false, base.IDMinLen,
		base.IDMaxLen, field+"organization")...)
	// A GitLab or Gitea of one's own is signed in with by its three URLs together: one alone would be ignored.
	customURLs := (req.Kind == base.OAuthKindGitlab || req.Kind == base.OAuthKindGitea) &&
		(req.AuthURL != "" || req.TokenURL != "" || req.ProfileURL != "")
	res = append(res, basedto.ValidateStr(&req.AuthURL, customURLs, base.URLMinLen,
		base.URLMaxLen, field+"authURL")...)
	res = append(res, basedto.ValidateStr(&req.TokenURL, customURLs, base.URLMinLen,
		base.URLMaxLen, field+"tokenURL")...)
	res = append(res, basedto.ValidateStr(&req.ProfileURL, customURLs, base.URLMinLen,
		base.URLMaxLen, field+"profileURL")...)
	res = append(res, basedto.ValidateStr(&req.AutoDiscoveryURL, false, base.URLMinLen,
		base.URLMaxLen, field+"autoDiscoveryURL")...)
	return res
}

// applePrivateKeyMaxLen bounds a Sign in with Apple key's private half: a .p8 file is about 250 characters.
const applePrivateKeyMaxLen = 1000

// validateApple checks what Sign in with Apple needs besides the Services ID: the team ID, the key ID and the
// key's private half. On an update the key may be the masked placeholder of the one stored, which is kept.
func (req *OAuthBaseReq) validateApple(field string) (res []vld.Validator) {
	for _, id := range []struct{ name, value string }{{"teamId", req.TeamID}, {"keyId", req.KeyID}} {
		res = append(res, vld.Must(appleid.IDRegex.MatchString(id.value)).OnError(
			vld.SetField(field+id.name, nil),
			vld.SetCustomKey("ERR_VLD_APPLE_ID_INVALID"),
		))
	}
	if req.ClientSecret != "" && !basedto.IsMaskedSecret(req.ClientSecret) {
		_, err := appleid.ParsePrivateKey(req.ClientSecret)
		res = append(res, vld.Must(err == nil).OnError(
			vld.SetField(field+"clientSecret", nil),
			vld.SetCustomKey("ERR_VLD_APPLE_PRIVATE_KEY_INVALID"),
		))
	}
	return res
}

func NewCreateOAuthReq() *CreateOAuthReq {
	return &CreateOAuthReq{}
}

func (req *CreateOAuthReq) ModifyRequest() error {
	return req.modifyRequest()
}

// Validate implements interface basedto.ReqValidator
func (req *CreateOAuthReq) Validate() hperrors.ValidationErrors {
	validators := make([]vld.Validator, 0, 10) //nolint:mnd
	validators = append(validators, req.CreateSettingReq.Validate()...)
	validators = append(validators, req.validate("")...)
	// Creation has no stored value to fall back on, so the placeholder is not a
	// meaningful input here the way it is on update.
	validators = append(validators, basedto.ValidateNoMaskedSecrets(req.SecretFields())...)
	return hperrors.NewValidationErrors(vld.Validate(validators...))
}

type CreateOAuthResp struct {
	Meta *basedto.Meta      `json:"meta"`
	Data *OAuthCreationResp `json:"data"`
}

type OAuthCreationResp struct {
	ID          string `json:"id"`
	CallbackURL string `json:"callbackURL"`
}
