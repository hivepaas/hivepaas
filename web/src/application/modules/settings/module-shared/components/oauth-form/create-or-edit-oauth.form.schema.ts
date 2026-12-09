import { z } from "zod";

import { EOAuthKind } from "@application/shared/enums";

/** A team ID or a key ID as Apple shows them: ten letters and digits. */
const APPLE_ID = /^[A-Za-z0-9]{10}$/;

export const CreateOrEditOAuthFormSchema = z
    .object({
        name: z.string(),
        kind: z.nativeEnum(EOAuthKind),
        organization: z.string().min(1, "Organization is required"),
        clientId: z.string().min(1, "Client ID is required"),
        clientSecret: z.string().min(1, "Client Secret is required"),
        authURL: z.string(),
        tokenURL: z.string(),
        profileURL: z.string(),
        autoDiscoveryURL: z.string(),
        scopes: z.string(),
        trustEmail: z.boolean(),
        teamId: z.string(),
        keyId: z.string(),
        default: z.boolean(),
    })
    .superRefine((values, ctx) => {
        if (values.kind !== EOAuthKind.Apple) {
            return;
        }
        for (const [path, label] of [
            ["teamId", "Team ID"],
            ["keyId", "Key ID"],
        ] as const) {
            if (!APPLE_ID.test(values[path].trim())) {
                ctx.addIssue({
                    code: "custom",
                    path: [path],
                    message: `${label} is the 10 letters and digits Apple shows`,
                });
            }
        }
    });

/** A GitLab or a Gitea of one's own is signed in with by its URLs; every other kind has its provider's own. */
export function hasCustomURLs(kind: EOAuthKind): boolean {
    return kind === EOAuthKind.Gitlab || kind === EOAuthKind.Gitea;
}

export type CreateOrEditOAuthFormInput = z.input<typeof CreateOrEditOAuthFormSchema>;
export type CreateOrEditOAuthFormOutput = z.output<typeof CreateOrEditOAuthFormSchema>;
