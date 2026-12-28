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

    KrunVsockDevice vsock = krun_vsock_device_new(3, KRUN_TSI_FLAGS_HIJACK_INET, &err);
    if (err) {
        fputs("libkrun could not create the control channel\n", stderr);
        return 1;
    }
    krun_init_builder_control_socket(init, KRUN_PATH("/dev/.krun/control.sock"));
    KrunInitConfig config = krun_init_builder_build(init);
    KrunFsOverlay overlay = krun_fs_overlay_new();
    krun_init_config_apply_with_vsock(config, overlay, payload, vsock, &init_err);
    if (init_err) {
        fputs("krun-init could not apply the guest filesystem overlay\n", stderr);
        return 1;
    }

    krun_fs_overlay_destroy(overlay);
    krun_vsock_device_destroy(vsock);
    krun_payload_destroy(payload);
    krun_init_config_destroy(config);
    return 0;
}
