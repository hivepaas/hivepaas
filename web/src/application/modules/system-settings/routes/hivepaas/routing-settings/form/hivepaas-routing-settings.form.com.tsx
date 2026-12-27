import type React from "react";
import { type PropsWithChildren, useEffect, useImperativeHandle, useRef, useState } from "react";

import { zodResolver } from "@hookform/resolvers/zod";
import { dashedBorderBox } from "@lib/styles";
import { cn } from "@lib/utils";
import { type FieldPath, FormProvider, useForm, useWatch } from "react-hook-form";
import { useUpdateEffect } from "react-use";
import type { HivePaaSRoutingSettings } from "~/system-settings/domain";

import type { ValidationException } from "@infrastructure/exceptions/validation";

import { ClientConfigSection, DomainSelector } from "../building-blocks";
import { SslCert } from "../form-components/ssl-cert";
import {
    type HivePaaSRoutingSettingsFormInput,
    type HivePaaSRoutingSettingsFormOutput,
    HivePaaSRoutingSettingsFormSchema,
    emptyHivePaaSRoutingSettingsFormDefaults,
} from "../schemas";
import type { HivePaaSRoutingSettingsFormRef } from "../types";

import { mapHivePaaSRoutingSettingsToFormInput } from "./hivepaas-routing-settings.form-mappers";

type SchemaInput = HivePaaSRoutingSettingsFormInput;
type SchemaOutput = HivePaaSRoutingSettingsFormOutput;

function NoteBox({ children }: PropsWithChildren) {
    return <div className={cn(dashedBorderBox)}>{children}</div>;
}

function ConditionalDomainDetailSections({
    activeDomainIndex,
    setActiveDomainIndex,
    readOnly,
}: {
    activeDomainIndex: number;
    setActiveDomainIndex: React.Dispatch<React.SetStateAction<number>>;
    readOnly: boolean;
}) {
    const domains = useWatch<SchemaInput, "domains">({ name: "domains" });
    const hasDomains = domains.length > 0;
    const activeDomain = activeDomainIndex >= 0 ? domains[activeDomainIndex] : undefined;

    useEffect(() => {
        const len = domains.length;
        if (len === 0) {
            if (activeDomainIndex !== -1) {
                setActiveDomainIndex(-1);
            }
            return;
        }

        if (activeDomainIndex >= len) {
            setActiveDomainIndex(len - 1);
        }
    }, [activeDomainIndex, domains.length, setActiveDomainIndex]);

    if (!hasDomains || !activeDomain) {
        return null;
    }

    const domainName = activeDomain.domain.trim();

    return (
        <div className="flex flex-col gap-6">
            <div className="sticky top-0 z-20 rounded-lg bg-accent px-3 py-2 font-medium shadow-xs">
                <span className="text-red-400">Selected domain: {domainName || "—"}</span>
            </div>

            <div className="flex flex-col gap-6 px-2">
                <NoteBox>
                    <div>
                        <span className="font-semibold text-orange-500">Note:</span> To use a global SSL certificate
                        here, make sure it has <span className="font-medium">Available in Projects</span> turned on.
                    </div>
                </NoteBox>
                <SslCert
                    domainIndex={activeDomainIndex}
                    readOnly={readOnly}
                />
                <ClientConfigSection
                    prefix={`domains.${activeDomainIndex}.clientConfig`}
                    readOnly={readOnly}
                />
            </div>
        </div>
    );
}

export function HivePaaSRoutingSettingsForm({ ref, defaultValues, onSubmit, readOnly = false, children }: Props) {
    const [activeDomainIndex, setActiveDomainIndex] = useState(0);

    const methods = useForm<SchemaInput, unknown, SchemaOutput>({
        defaultValues: defaultValues
            ? mapHivePaaSRoutingSettingsToFormInput(defaultValues)
            : emptyHivePaaSRoutingSettingsFormDefaults,
        resolver: zodResolver(HivePaaSRoutingSettingsFormSchema),
        mode: "onSubmit",
    });

    const activeDomainIndexRef = useRef(activeDomainIndex);
    useEffect(() => {
        activeDomainIndexRef.current = activeDomainIndex;
    }, [activeDomainIndex]);

    useUpdateEffect(() => {
        const prevName = methods.getValues().domains[activeDomainIndexRef.current]?.domain;
        methods.reset(
            defaultValues
                ? mapHivePaaSRoutingSettingsToFormInput(defaultValues)
                : emptyHivePaaSRoutingSettingsFormDefaults,
        );
        const newDomains = defaultValues?.domains ?? [];
        if (newDomains.length === 0) {
            setActiveDomainIndex(-1);
            return;
        }
        const trimmedPrev = prevName?.trim() ?? "";
        const idx = trimmedPrev ? newDomains.findIndex(d => d.domain.trim() === trimmedPrev) : -1;
        setActiveDomainIndex(idx >= 0 ? idx : 0);
    }, [defaultValues]);

    useImperativeHandle(
        ref,
        () => ({
            setValues: (values: Partial<SchemaInput>) => {
                methods.reset({
                    ...methods.getValues(),
                    ...values,
                });
            },
            onError(error: ValidationException) {
                if (error.errors.length === 0) {
                    return;
                }

                error.errors.forEach(({ path, message }, index) => {
                    methods.setError(
                        path as FieldPath<SchemaInput>,
                        { message, type: "manual" },
                        { shouldFocus: index === 0 },
                    );
                });
            },
        }),
        [methods],
    );

    return (
        <FormProvider {...methods}>
            <form
                onSubmit={event => {
                    event.preventDefault();
                    if (readOnly) {
                        return;
                    }

                    void methods.handleSubmit(onSubmit)(event);
                }}
                className="flex flex-col gap-6"
            >
                <fieldset
                    disabled={readOnly}
                    className="contents"
                >
                    <NoteBox>
                        <div>
                            <span className="font-semibold text-orange-500">Note:</span> If you want to change the
                            app&apos;s domain, please add a new domain, set it as default, and verify that it works as
                            expected before deleting the old one.
                        </div>
                        <div className="mt-2">
                            <span className="font-semibold text-orange-500">Warning:</span> Incorrect configuration may
                            cause you to lose access to the dashboard. These changes may cause the application to
                            restart, and you may lose access to the dashboard for approximately 30 seconds.
                        </div>
                    </NoteBox>

                    <DomainSelector
                        activeDomainIndex={activeDomainIndex}
                        setActiveDomainIndex={setActiveDomainIndex}
                        readOnly={readOnly}
                    />

                    <ConditionalDomainDetailSections
                        activeDomainIndex={activeDomainIndex}
                        setActiveDomainIndex={setActiveDomainIndex}
                        readOnly={readOnly}
                    />
                </fieldset>

                {children}
            </form>
        </FormProvider>
    );
}

interface Props extends PropsWithChildren {
    ref?: React.Ref<HivePaaSRoutingSettingsFormRef>;
    defaultValues?: HivePaaSRoutingSettings;
    onSubmit: (values: SchemaOutput) => void;
    readOnly?: boolean;
}

export { HivePaaSRoutingSettingsForm as HivePaaSHttpSettingsForm };
