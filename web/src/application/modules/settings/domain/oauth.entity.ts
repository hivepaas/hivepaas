import type { SettingsBaseEntity } from "~/settings/domain";

import type { EOAuthKind } from "@application/shared/enums";

export interface SettingOAuth extends SettingsBaseEntity {
    kind?: EOAuthKind | (string & {});
    organization: string;
    clientId: string;
    clientSecret: string;
    callbackURL?: string;
    authURL?: string;
    tokenURL?: string;
    profileURL?: string;
    autoDiscoveryURL?: string;
    scopes?: string[];
    /** OpenID Connect only: the provider's emails are taken as verified, without its email_verified. */
    trustEmail?: boolean;
    secretMasked?: boolean;
    /** Sign in with Apple only: the Apple developer team, and the key whose private half is the client secret. */
    teamId?: string;
    keyId?: string;
}
