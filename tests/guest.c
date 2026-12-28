#include <libkrun.h>
#include <libkrun_init.h>
#include <stdio.h>

int main(void)
{
    KrunError err = NULL;
    KrunPayload payload = krun_payload_load_krunfw(&err);
    if (err) {
        fputs("libkrun could not load the packaged kernel or verify its ABI\n", stderr);
        return 1;
    }

    KrunInitError init_err = NULL;
    KrunInitBuilder init = krun_init_builder_from_oci_json(
        KRUN_STR("{\"process\":{\"args\":[\"/bin/true\"]}}"), &init_err);
    if (init_err) {
        fputs("krun-init could not parse OCI process arguments\n", stderr);
        return 1;
    }

    KrunInitConfig config = krun_init_builder_build(init);
    KrunFsOverlay overlay = krun_fs_overlay_new();
    krun_init_config_apply(config, overlay, payload, &init_err);
    if (init_err) {
        fputs("krun-init could not apply the guest filesystem overlay\n", stderr);
        return 1;
    }

    krun_fs_overlay_destroy(overlay);
    krun_payload_destroy(payload);
    krun_init_config_destroy(config);
    return 0;
}
